@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Vision
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Async AVFoundation + Vision analysis driver for Single-Recording Composite region detection
/// and leading/trailing silence measurement (Plan 81).
///
/// Virtual regions carved from a single recording share `offsetSeconds = 0` by definition and
/// never require audio cross-correlation sync against sibling regions from the same file.
public enum CompositeAnalysis {
    /// Returns `false` when `lhs` and `rhs` come from the same underlying recording file
    /// (zero sync offset by definition — audio sync must be skipped for sibling regions).
    public static func requiresAudioSync(
        between lhs: CompositeSource,
        and rhs: CompositeSource,
        baseDirectory: URL? = nil
    ) -> Bool {
        let lhsURL = lhs.resolvedURL(relativeTo: baseDirectory)
        let rhsURL = rhs.resolvedURL(relativeTo: baseDirectory)
        if lhsURL == rhsURL {
            return false
        }
        return true
    }

    /// Outcome of measuring speech ranges for the primary voice, distinguishing a completed
    /// measurement with no recognised speech from a read/analysis failure.
    package enum PrimaryVoiceSpeechResult: Equatable, Sendable {
        case measured([String: [SpeechActivityRange]])
        case failed
    }

    /// Measures speech activity ranges (in edited seconds) for the primary voice of `project`
    /// using Match Audio's speech classifier, cached through `AnalysisCache`.
    ///
    /// Returns `.measured([:])` when ducking is off, there is no music source, there is no primary
    /// voice, or the voice measured with no recognised speech; returns `.failed` when the file is
    /// missing or profiling fails.
    package static func measurePrimaryVoiceSpeech(
        for project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        baseDirectory: URL? = nil,
        cache: AnalysisCache? = .shared
    ) async throws -> PrimaryVoiceSpeechResult {
        try Task.checkCancellation()
        guard CompositePlanner.hasDuckableMusic(in: project),
              let primaryVoiceID = CompositePlanner.resolvePrimaryVoiceID(in: project),
              let source = project.source(forID: primaryVoiceID),
              !source.isStillImage else {
            return .measured([:])
        }

        let effectiveBase: URL?
        if let baseDirectory {
            effectiveBase = baseDirectory.standardizedFileURL
        } else if let sessionDir = project.sourceSessionDirectory,
                  !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveBase = URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        } else {
            effectiveBase = nil
        }

        let url = source.resolvedURL(relativeTo: effectiveBase)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failed
        }

        var duration = sourceDurations[primaryVoiceID]
        if duration == nil, source.durationSeconds == nil,
           sourceEdits[primaryVoiceID]?.timeMap == nil,
           source.trimStartSeconds != nil || source.trimEndSeconds != nil || !source.removedRanges.isEmpty {
            let asset = try? await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
            if let probed = try? await asset?.load(.duration), probed.isNumeric, probed > .zero {
                duration = probed
            }
        }

        let timeMap = CompositePlanner.effectiveTimeMap(
            for: source,
            duration: duration,
            sourceEdits: sourceEdits
        )

        do {
            let result = try await AudioMatchProfiler.profile(
                url: url,
                timeMap: timeMap,
                cache: cache
            )
            // The project says this is a voice. If none is recognised, the music goes down for all of it.
            guard !result.profile.speechRanges.isEmpty else { return .measured([:]) }
            return .measured([primaryVoiceID: result.profile.speechRanges])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed
        }
    }

    /// Measures speech activity ranges (in edited seconds) for the primary voice of `project`
    /// using Match Audio's speech classifier, cached through `AnalysisCache`.
    ///
    /// Returns an empty dictionary when ducking is off, there is no music source, there is no primary
    /// voice, or the voice cannot be measured (in which case `CompositePlanner.plan` keeps clip-span ducking).
    package static func measurePrimaryVoiceSpeechRanges(
        for project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        baseDirectory: URL? = nil,
        cache: AnalysisCache? = .shared
    ) async throws -> [String: [SpeechActivityRange]] {
        switch try await measurePrimaryVoiceSpeech(
            for: project,
            sourceDurations: sourceDurations,
            sourceEdits: sourceEdits,
            baseDirectory: baseDirectory,
            cache: cache
        ) {
        case .measured(let ranges): return ranges
        case .failed: return [:]
        }
    }

    /// Target interval between sequential whole-recording scan frames (seconds).
    public static let defaultScanStepSeconds: Double = 2.0
    /// Modest regular interval at which full Vision face/text + panel analysis runs even when frames are static.
    public static let periodicFullAnalysisIntervalSeconds: Double = 60.0

    /// A frame's colours at 64 × 36 points, to notice between looks that something appeared.
    private struct FrameGlance {
        static let columns = 64, rows = 36
        let time: Double
        let colours: [UInt8]

        init?(_ pixels: CVPixelBuffer, at time: Double) {
            guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            self.time = time
            // Each point is the mean of four pixels around it, so compression noise doesn't look like a change.
            let columns = (0..<Self.columns * 2).map { ($0 * 2 + 1) * width / (Self.columns * 4) * 4 }
            colours = [UInt8](unsafeUninitializedCapacity: Self.columns * Self.rows * 3) { buffer, count in
                for row in 0..<Self.rows {
                    let upper = base + ((row * 4 + 1) * height / (Self.rows * 4)) * stride
                    let lower = base + ((row * 4 + 3) * height / (Self.rows * 4)) * stride
                    for column in 0..<Self.columns {
                        let left = columns[column * 2], right = columns[column * 2 + 1]
                        for channel in 0..<3 {
                            let sum = Int(upper[left + channel]) + Int(upper[right + channel])
                                + Int(lower[left + channel]) + Int(lower[right + channel])
                            buffer[count + channel] = UInt8(sum / 4)
                        }
                        count += 3
                    }
                }
            }
        }

        /// One connected area that changed.
        struct Area {
            let box: CompositeRect
            /// The share of the frame that changed here.
            let share: Double
            /// How much of the box changed.
            let fill: Double
            /// Whether it is a filled box with straight edges, as a person's tile is and movement in a picture isn't.
            let isTile: Bool
            let isRestless: Bool
            /// Whether movement goes on here that could hide a tile.
            let isMovement: Bool
        }

        /// The points where a colour differs by more than `threshold`.
        func changedPoints(since other: FrameGlance, threshold: Int) -> [Bool] {
            var isChanged = [Bool](repeating: false, count: Self.columns * Self.rows)
            colours.withUnsafeBufferPointer { new in
                other.colours.withUnsafeBufferPointer { old in
                    for point in 0..<(Self.columns * Self.rows) {
                        let i = point * 3
                        guard abs(Int(new[i]) - Int(old[i])) > threshold || abs(Int(new[i + 1]) - Int(old[i + 1])) > threshold
                            || abs(Int(new[i + 2]) - Int(old[i + 2])) > threshold else { continue }
                        isChanged[point] = true
                    }
                }
            }
            return isChanged
        }

        /// The changed areas, each on its own, so movement in one place doesn't hide a tile that appears in another.
        /// An area where at least half of the points are `restless` is movement that goes on, not a tile.
        static func areas(of changed: [Bool], restless: [Bool]) -> [Area] {
            guard changed.contains(true) else { return [] }
            let columns = Self.columns, rows = Self.rows
            var isChanged = changed
            var areas: [Area] = []
            var pending: [Int] = []
            for start in isChanged.indices where isChanged[start] {
                isChanged[start] = false
                pending = [start]
                var next = 0
                var left = columns, right = -1, top = rows, bottom = -1
                while next < pending.count {
                    let point = pending[next]
                    next += 1
                    let column = point % columns, row = point / columns
                    left = min(left, column); right = max(right, column)
                    top = min(top, row); bottom = max(bottom, row)
                    if column > 0, isChanged[point - 1] { isChanged[point - 1] = false; pending.append(point - 1) }
                    if column < columns - 1, isChanged[point + 1] { isChanged[point + 1] = false; pending.append(point + 1) }
                    if row > 0, isChanged[point - columns] { isChanged[point - columns] = false; pending.append(point - columns) }
                    if row < rows - 1, isChanged[point + columns] { isChanged[point + columns] = false; pending.append(point + columns) }
                }
                guard pending.count >= 6 else { continue }
                let width = right - left + 1, height = bottom - top + 1
                let fill = Double(pending.count) / Double(width * height)
                var isTile = width >= 4 && height >= 3 && pending.count >= 10 && width <= height * 3 && height * 2 <= width * 5
                    && fill >= (width * height < 40 ? 0.85 : 0.75)
                let restlessCount = pending.count { restless[$0] }
                let isRestless = restlessCount * 2 >= pending.count
                if isTile {
                    // Rounded corners may be missing.
                    func isEdge(_ count: Int, of length: Int) -> Bool { count >= min(length - 2, (length * 7 + 9) / 10) }
                    isTile = isEdge(pending.count { $0 / columns == top }, of: width)
                        && isEdge(pending.count { $0 / columns == bottom }, of: width)
                        && isEdge(pending.count { $0 % columns == left }, of: height)
                        && isEdge(pending.count { $0 % columns == right }, of: height)
                }
                areas.append(Area(
                    box: CompositeRect(x: Double(left) / Double(columns), y: Double(top) / Double(rows),
                                       width: Double(width) / Double(columns), height: Double(height) / Double(rows)),
                    share: Double(pending.count) / Double(columns * rows), fill: fill, isTile: isTile && !isRestless,
                    isRestless: isRestless,
                    isMovement: width >= 4 && height >= 3 && pending.count >= 10 && !(isTile && !isRestless)
                        && restlessCount * 4 >= pending.count))
            }
            return areas
        }
    }

    /// Scans the whole recording sequentially with `AVAssetReader` at roughly `defaultScanStepSeconds`
    /// intervals (with `sampleCount` acting as a minimum floor that cannot reduce coverage). Runs full Vision
    /// face/text and panel analysis on every sampled frame, skipping only when a frame is practically identical
    /// to the last analysed frame under a strict local 16×9 grid check (and never skipping past
    /// `periodicFullAnalysisIntervalSeconds` or at start/end). Every frame between those looks is compared with the one
    /// before it and the one last looked at, and a change that may be a person's tile gets its own look. Records actual decoded frame timestamps, scans
    /// audio silence bounds, and returns the analyzed `CompositeRegionDetectionResult`.
    public static func detectRegions(
        at recordingURL: URL,
        sampleCount: Int = 8,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> CompositeRegionDetectionResult {
        try Task.checkCancellation()
        let url = recordingURL.standardizedFileURL

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LuttyError.message("Recording file not found: \(url.path)")
        }

        // Read before the first frame, so a file replaced while it is being checked doesn't count as checked.
        let fileRevision = CompositeRegions.fileRevision(at: url.path)

        // Handle still-image inputs gracefully as a single 1-sample observation.
        if MediaFormats.isStill(url) {
            progress?(0.1)
            guard let cgImage = loadStillCGImage(at: url) else {
                throw LuttyError.message("Could not decode image at \(url.lastPathComponent).")
            }
            let frameSize = CGSize(width: cgImage.width, height: cgImage.height)
            let observation = analyzeFrame(cgImage, at: 0)
            progress?(1.0)
            return CompositeRegions.analyze(
                samples: [observation],
                frameSize: frameSize,
                durationSeconds: 0,
                recordingPath: url.path,
                silenceTrimStart: nil,
                silenceTrimEnd: nil,
                hasAudio: false,
                checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 0, fileRevision: fileRevision)],
                scannedFrameCount: 1,
                fullAnalysisCount: 1,
                boundaryPadSeconds: 0
            )
        }

        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isVideo(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset(preciseTiming: true)
        } else {
            prepared = nil
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }
        defer { _ = prepared }

        try Task.checkCancellation()
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let hasAudio = !audioTracks.isEmpty

        guard let videoTrack = videoTracks.first else {
            progress?(1.0)
            return CompositeRegionDetectionResult(
                recordingPath: url.path,
                frameWidth: 0,
                frameHeight: 0,
                durationSeconds: max(0, duration.isNumeric ? duration.seconds : 0),
                sampleCount: 0,
                stretches: [],
                hasAudio: hasAudio
            )
        }

        let (rawSize, preferredTransform) = try await videoTrack.load(.naturalSize, .preferredTransform)
        let geometry = VideoFrameGeometry(naturalSize: rawSize, orientation: preferredTransform)
        let naturalSize = geometry.bounds.size
        let durationSeconds = (duration.isNumeric && duration.seconds.isFinite && duration.seconds > 0)
            ? duration.seconds
            : 0.0

        guard durationSeconds > 0 else {
            progress?(1.0)
            return CompositeRegionDetectionResult(
                recordingPath: url.path,
                frameWidth: max(0, Int(naturalSize.width.rounded())),
                frameHeight: max(0, Int(naturalSize.height.rounded())),
                durationSeconds: 0,
                sampleCount: 0,
                stretches: [],
                hasAudio: hasAudio
            )
        }

        // `--samples` acts only as a minimum floor and never reduces full-recording coverage.
        let minSamples = max(1, sampleCount)
        let coverageSamples = Int(floor(durationSeconds / defaultScanStepSeconds)) + 1
        let scanCount = max(minSamples, coverageSamples)
        let effectiveStep: Double
        if scanCount <= 1 {
            effectiveStep = durationSeconds
        } else if scanCount == minSamples && coverageSamples < minSamples {
            effectiveStep = max(0.05, durationSeconds / Double(scanCount))
        } else {
            effectiveStep = min(defaultScanStepSeconds, max(0.05, durationSeconds / Double(scanCount - 1)))
        }

        var observations: [CompositeRegionSampleObservation] = []
        var decodedScanTimes: [Double] = []
        var failedSampleTimes: [Double] = []
        var scannedFrameCount = 0
        var fullAnalysisCount = 0
        decodedScanTimes.reserveCapacity(scanCount)
        observations.reserveCapacity(scanCount)

        let ciContext = CIContext(options: [
            .cacheIntermediates: false,
            .workingColorSpace: GradeEngine.sRGB,
        ])

        var lastSampledSec: Double?
        var lastSampledObservation: CompositeRegionSampleObservation?
        var lastFullSec: Double = -.infinity
        var lastFullRaster: RasterBuffer?
        var sawDecodeFailureSinceLastSample = false

        func recordMissingTail(after startSec: Double) {
            let step = max(0.1, effectiveStep)
            var t = max(0.0, startSec + step)
            while t <= durationSeconds + 1e-4 {
                failedSampleTimes.append(min(durationSeconds, t))
                t += step
            }
            if failedSampleTimes.isEmpty {
                failedSampleTimes.append(0.0)
            }
        }

        func fillHeldFrames(from prevSec: Double, to targetSec: Double, using observation: CompositeRegionSampleObservation, includeTarget: Bool) {
            let step = max(0.05, effectiveStep)
            var t = prevSec + step
            let limit = includeTarget ? targetSec + 1e-4 : targetSec - 0.15
            while t < limit {
                let clamped = min(durationSeconds, min(targetSec, t))
                var held = observation
                held.timeSeconds = clamped
                observations.append(held)
                decodedScanTimes.append(clamped)
                t += step
            }
            if includeTarget, let last = decodedScanTimes.last, targetSec - last > 0.05 {
                let clamped = min(durationSeconds, targetSec)
                var held = observation
                held.timeSeconds = clamped
                observations.append(held)
                decodedScanTimes.append(clamped)
            }
        }

        var previousFrame: (buffer: CMSampleBuffer, glance: FrameGlance)?
        /// The frame at the last regular look, or at the last tile that appeared. A tile that fades or slides in differs
        /// from it, however little each frame differs from the one before.
        var lookedGlance: FrameGlance?
        var lastExtraSec = -Double.infinity
        /// The points that changed in each half second, newest last.
        var recentChanges: [[Bool]] = []
        var recentStartSec = 0.0

        /// Points that moved again and again between about 0.5 and 2.5 seconds ago, as someone who gestures or a film does.
        /// One change alone may be someone who appeared and now leaves.
        func restlessPoints(adding changed: [Bool], at time: Double) -> [Bool] {
            if recentChanges.isEmpty || time - recentStartSec >= 0.5 {
                recentChanges.append(changed)
                recentStartSec = time
                if recentChanges.count > 6 { recentChanges.removeFirst() }
            } else {
                for point in changed.indices where changed[point] { recentChanges[recentChanges.count - 1][point] = true }
            }
            var moves = [Int](repeating: 0, count: changed.count)
            for moved in recentChanges.dropLast(2) {
                for point in moved.indices where moved[point] { moves[point] += 1 }
            }
            return moves.map { $0 >= 2 }
        }

        /// Movement since the last look, in a place where a tile could appear unnoticed.
        var movement: [CompositeRegionChangedArea] = []

        func noteMovement(in areas: [FrameGlance.Area]) {
            for area in areas where area.isMovement {
                let rect = Self.upright(area.box, frame: rawSize, orientation: preferredTransform)
                guard !movement.contains(where: { CompositeRegions.iou($0.rect, rect) > 0.7 }) else { continue }
                movement.append(CompositeRegionChangedArea(rect: rect, share: area.share, isTile: false, isMovement: true))
            }
        }

        func isAlreadyChanging(_ boxes: [CompositeRect], from old: FrameGlance, to new: FrameGlance) -> Bool {
            guard !boxes.isEmpty else { return false }
            let changed = new.changedPoints(since: old, threshold: 8)
            return boxes.contains { box in
                let columns = Int(box.x * Double(FrameGlance.columns))..<Int(((box.x + box.width) * Double(FrameGlance.columns)).rounded())
                let rows = Int(box.y * Double(FrameGlance.rows))..<Int(((box.y + box.height) * Double(FrameGlance.rows)).rounded())
                let count = rows.reduce(0) { total, row in total + columns.count { changed[row * FrameGlance.columns + $0] } }
                return count * 4 >= rows.count * columns.count
            }
        }

        /// Whether this frame needs its own look, after taking one at the last frame before a change in one step.
        /// `areas` is everything that changed, when a tile may have appeared or gone away.
        func change(at glance: FrameGlance) -> (needsLook: Bool, areas: [CompositeRegionChangedArea]) {
            guard let previous = previousFrame, let looked = lookedGlance else { return (false, []) }
            func listed(_ areas: [FrameGlance.Area], isTile: (FrameGlance.Area) -> Bool) -> [CompositeRegionChangedArea] {
                guard areas.contains(where: isTile) else { return [] }
                return areas.map { CompositeRegionChangedArea(rect: $0.box, share: $0.share, isTile: isTile($0)) }
            }
            let changed = glance.changedPoints(since: previous.glance, threshold: 16)
            let restless = restlessPoints(adding: changed, at: glance.time)
            let quick = FrameGlance.areas(of: changed, restless: restless)
            noteMovement(in: quick)
            var found = listed(quick) { $0.isTile }
            // Someone else in the same tile changes most of it at once, but not always all of it.
            let strong = FrameGlance.areas(of: glance.changedPoints(since: previous.glance, threshold: 40), restless: restless)
                .filter { $0.share >= 0.008 }
            if found.isEmpty { found = listed(strong) { $0.fill >= 0.6 && $0.share >= 0.03 && !$0.isRestless } }
            if !found.isEmpty || strong.contains(where: { $0.fill >= 0.35 && !$0.isRestless }) {
                // A tile that fades in may already show faintly in the frame before.
                if let last = observations.last, previous.glance.time > last.timeSeconds + 1e-4,
                   !isAlreadyChanging(found.filter(\.isTile).map(\.rect), from: looked, to: previous.glance) {
                    _ = analyzeSampleBuffer(previous.buffer, at: previous.glance.time, forceFull: false, isExtra: true)
                }
                lookedGlance = glance
                return (true, found)
            }
            let slow = FrameGlance.areas(of: glance.changedPoints(since: looked, threshold: 24), restless: restless)
            noteMovement(in: slow)
            found = listed(slow) { $0.isTile }
            if !found.isEmpty {
                lookedGlance = glance
                return (true, found)
            }
            let needsLook = slow.contains { $0.share >= 0.008 } && glance.time - max(looked.time, lastExtraSec) >= 0.5
            if needsLook { lastExtraSec = glance.time }
            return (needsLook, [])
        }

        /// `isExtra` looks fall between the regular ones and don't count towards how much was looked at.
        func analyzeSampleBuffer(_ sampleBuffer: CMSampleBuffer, at actualSec: Double, forceFull: Bool,
                                 changedAreas: [CompositeRegionChangedArea] = [], isExtra: Bool = false) -> Bool {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let cgImage = renderAnalysisCGImage(
                      from: pixelBuffer,
                      geometry: geometry,
                      ciContext: ciContext,
                      maxWidth: 640,
                      maxHeight: 360
                  ) else {
                failedSampleTimes.append(actualSec)
                lastFullRaster = nil
                sawDecodeFailureSinceLastSample = true
                return false
            }

            scannedFrameCount += 1
            let compareRaster = downsampleRGBA(cgImage, maxWidth: 160, maxHeight: 90)
            let periodicDue = (actualSec - lastFullSec) >= periodicFullAnalysisIntervalSeconds
            let canReuseLast: Bool
            if !forceFull,
               !periodicDue,
               !sawDecodeFailureSinceLastSample,
               let prevFullRaster = lastFullRaster,
               lastSampledObservation != nil,
               framesPracticallyIdentical(prevFullRaster, compareRaster) {
                canReuseLast = true
            } else {
                canReuseLast = false
            }

            var observation: CompositeRegionSampleObservation
            if canReuseLast, var reused = lastSampledObservation {
                reused.timeSeconds = actualSec
                observation = reused
            } else {
                observation = analyzeFrame(cgImage, at: actualSec)
                fullAnalysisCount += 1
                lastFullSec = actualSec
                lastFullRaster = compareRaster
            }
            observation.changedAreas = changedAreas + movement
            movement = []

            if let prev = observations.last, abs(prev.timeSeconds - actualSec) < 1e-4 {
                observations[observations.count - 1] = observation
            } else {
                observations.append(observation)
            }
            if !isExtra {
                decodedScanTimes.append(actualSec)
                lastSampledSec = actualSec
            }
            observation.changedAreas = []
            lastSampledObservation = observation
            sawDecodeFailureSinceLastSample = false
            return true
        }

        // Single sequential pass with AVAssetReader (no per-frame seeking), wrapped in autoreleasepool
        // so decoded buffers and Core Image / Vision temporaries stay bounded over multi-hour classes.
        do {
            let reader = try AVAssetReader(asset: asset)
            let decodeSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ]
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: decodeSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                recordMissingTail(after: -effectiveStep)
                throw LuttyError.message("Could not set up sequential reader.")
            }
            reader.add(output)
            guard reader.startReading() else {
                recordMissingTail(after: -effectiveStep)
                throw LuttyError.message("Could not start sequential reader.")
            }
            defer { reader.cancelReading() }

            var nextTargetTime = 0.0
            var lastDecodedEndSec = 0.0
            var trailingBuffer: CMSampleBuffer?

            while true {
                try Task.checkCancellation()
                var reachedEOF = false
                autoreleasepool {
                    guard let sampleBuffer = output.copyNextSampleBuffer() else {
                        reachedEOF = true
                        return
                    }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    guard pts.isNumeric, pts.seconds.isFinite else {
                        let fallback = min(durationSeconds, max(0.0, nextTargetTime))
                        failedSampleTimes.append(fallback)
                        lastFullRaster = nil
                        sawDecodeFailureSinceLastSample = true
                        return
                    }
                    // Skip negative pre-roll frames instead of clamping them to 0.0 and skipping the real 0.0s frame.
                    if pts.seconds < -0.05 {
                        return
                    }
                    let actualSec = min(durationSeconds, max(0.0, pts.seconds))
                    let dur = CMSampleBufferGetDuration(sampleBuffer)
                    let frameDur = (dur.isNumeric && dur.seconds.isFinite && dur.seconds > 0) ? dur.seconds : 0.0
                    lastDecodedEndSec = max(lastDecodedEndSec, min(durationSeconds, actualSec + frameDur))

                    let glance = CMSampleBufferGetImageBuffer(sampleBuffer).flatMap { FrameGlance($0, at: actualSec) }
                    let seen: (needsLook: Bool, areas: [CompositeRegionChangedArea]) = glance.map { change(at: $0) } ?? (false, [])
                    let changedAreas = seen.areas.map { area in
                        var area = area
                        area.rect = Self.upright(area.rect, frame: rawSize, orientation: preferredTransform)
                        return area
                    }
                    previousFrame = glance.map { (sampleBuffer, $0) }

                    if lastSampledSec != nil && actualSec < nextTargetTime - 1e-4 {
                        if seen.needsLook {
                            _ = analyzeSampleBuffer(sampleBuffer, at: actualSec, forceFull: false,
                                                    changedAreas: changedAreas, isExtra: true)
                        }
                        // Only hold the final trailing buffer near EOF so normal scanning holds zero buffers.
                        if actualSec >= max(0.0, durationSeconds - effectiveStep) {
                            trailingBuffer = sampleBuffer
                        }
                        return
                    }

                    trailingBuffer = nil
                    lookedGlance = glance
                    if !sawDecodeFailureSinceLastSample,
                       let prevSec = lastSampledSec,
                       let prevObs = lastSampledObservation,
                       actualSec - prevSec > effectiveStep * 1.25 {
                        // Sequential VFR hold: no frames existed in the stream between prevSec and actualSec.
                        fillHeldFrames(from: prevSec, to: actualSec, using: prevObs, includeTarget: false)
                    }

                    let isFirst = (lastSampledSec == nil)
                    _ = analyzeSampleBuffer(sampleBuffer, at: actualSec, forceFull: isFirst, changedAreas: changedAreas)
                    nextTargetTime = actualSec + effectiveStep
                    progress?(0.90 * min(1.0, actualSec / durationSeconds))
                }
                if reachedEOF { break }
            }

            if reader.status == .completed {
                if let trailing = trailingBuffer {
                    try Task.checkCancellation()
                    autoreleasepool {
                        let pts = CMSampleBufferGetPresentationTimeStamp(trailing)
                        if pts.isNumeric, pts.seconds.isFinite {
                            let trailingSec = min(durationSeconds, max(0.0, pts.seconds))
                            if lastSampledSec == nil || trailingSec > (lastSampledSec ?? -1.0) + 0.05 {
                                _ = analyzeSampleBuffer(trailing, at: trailingSec, forceFull: false)
                            }
                        }
                    }
                    trailingBuffer = nil
                }
                if !sawDecodeFailureSinceLastSample,
                   let prevSec = lastSampledSec,
                   let prevObs = lastSampledObservation,
                   lastDecodedEndSec - prevSec > effectiveStep * 0.5 {
                    fillHeldFrames(from: prevSec, to: lastDecodedEndSec, using: prevObs, includeTarget: true)
                }
            } else {
                trailingBuffer = nil
                recordMissingTail(after: lastSampledSec ?? -effectiveStep)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if failedSampleTimes.isEmpty {
                recordMissingTail(after: lastSampledSec ?? -effectiveStep)
            }
        }

        progress?(0.90)

        try Task.checkCancellation()
        let silenceBounds: (start: Double?, end: Double?)
        if hasAudio {
            do {
                silenceBounds = try await findSilenceBounds(for: asset)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                silenceBounds = (start: nil, end: nil)
            }
        } else {
            silenceBounds = (start: nil, end: nil)
        }
        try Task.checkCancellation()

        let checkedRanges = CompositeRegions.inferCheckedRanges(
            sampleTimes: decodedScanTimes,
            failedTimes: failedSampleTimes,
            durationSeconds: durationSeconds,
            nominalStepSeconds: effectiveStep
        ).map { CompositeCheckedTimeRange(startSeconds: $0.startSeconds, endSeconds: $0.endSeconds, fileRevision: fileRevision) }

        let result = CompositeRegions.analyze(
            samples: observations,
            frameSize: naturalSize,
            durationSeconds: durationSeconds,
            recordingPath: url.path,
            silenceTrimStart: silenceBounds.start,
            silenceTrimEnd: silenceBounds.end,
            hasAudio: hasAudio,
            failedSampleTimes: failedSampleTimes,
            checkedRanges: checkedRanges,
            scannedFrameCount: max(scannedFrameCount, decodedScanTimes.count),
            fullAnalysisCount: fullAnalysisCount,
            boundaryPadSeconds: nil
        )
        progress?(1.0)
        return result
    }

    /// Where a box in a frame as it was stored is once the frame is turned the right way up.
    static func upright(_ box: CompositeRect, frame: CGSize, orientation: CGAffineTransform) -> CompositeRect {
        guard !orientation.isIdentity, frame.width > 0, frame.height > 0 else { return box }
        let whole = CGRect(origin: .zero, size: frame).applying(orientation)
        guard whole.width > 0, whole.height > 0 else { return .full }
        let turned = CGRect(x: box.x * frame.width, y: box.y * frame.height,
                            width: box.width * frame.width, height: box.height * frame.height).applying(orientation)
        return CompositeRect(x: (turned.minX - whole.minX) / whole.width, y: (turned.minY - whole.minY) / whole.height,
                             width: turned.width / whole.width, height: turned.height / whole.height)
    }

    /// Scans the first audio track of `recordingURL` with a lightweight downmixed 16 kHz mono
    /// `AVAssetReader` RMS sweep to propose leading/trailing silence trim bounds for the `Tidy` preset.
    /// Returns `(nil, nil)` safely for recordings with no audio track, silent clips, or short clips.
    public static func findSilenceBounds(
        at recordingURL: URL,
        thresholdDB: Double = -42.0,
        windowSeconds: Double = 0.05,
        minimumTrimSeconds: Double = 0.25
    ) async throws -> (start: Double?, end: Double?) {
        try Task.checkCancellation()
        let url = recordingURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path), !MediaFormats.isStill(url) else {
            return (nil, nil)
        }
        let (asset, prepared) = try await soundAsset(at: url)
        defer { _ = prepared }

        return try await findSilenceBounds(
            for: asset,
            thresholdDB: thresholdDB,
            windowSeconds: windowSeconds,
            minimumTrimSeconds: minimumTrimSeconds
        )
    }

    /// From the first sound to the last in the recording's own seconds, with room for quiet words at each end,
    /// or `nil` when it is silent throughout. Throws when any of the sound can't be read.
    ///
    /// The level that counts as sound follows the recording, so a quiet speaker isn't taken for silence.
    static func findSound(at recordingURL: URL) async throws -> ClosedRange<Double>? {
        let (asset, prepared) = try await soundAsset(at: recordingURL.standardizedFileURL)
        defer { _ = prepared }
        guard let sound = try await soundLevels(of: asset, windowSeconds: 0.05), sound.isComplete else {
            throw LuttyError.message("Could not read the sound of \(recordingURL.lastPathComponent).")
        }
        func amplitude(_ decibels: Double) -> Double { pow(10, decibels / 20) }
        let loudest = sound.levels.max() ?? 0
        let threshold = max(amplitude(-60), min(amplitude(-42), loudest * amplitude(-30)))
        guard let first = sound.levels.firstIndex(where: { $0 >= threshold }),
              let last = sound.levels.lastIndex(where: { $0 >= threshold }) else { return nil }
        let room = 0.15
        let start = max(0, sound.startSeconds + Double(first) * sound.windowSeconds - room)
        let end = sound.startSeconds + Double(last + 1) * sound.windowSeconds + room
        return start...max(start, min(sound.durationSeconds, end))
    }

    private static func soundAsset(at url: URL) async throws -> (AVURLAsset, MediaFormats.PreparedVideo?) {
        guard MediaFormats.isVideo(url) else {
            return (AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]), nil)
        }
        let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
        return (prepared.makeAsset(preciseTiming: true), prepared)
    }

    private static func findSilenceBounds(
        for asset: AVURLAsset,
        thresholdDB: Double = -42.0,
        windowSeconds: Double = 0.05,
        minimumTrimSeconds: Double = 0.25
    ) async throws -> (start: Double?, end: Double?) {
        let threshold = pow(10.0, thresholdDB / 20.0)
        guard let sound = try await soundLevels(of: asset, windowSeconds: windowSeconds),
              sound.durationSeconds > minimumTrimSeconds * 1.5,
              let firstActive = sound.levels.firstIndex(where: { $0 >= threshold }),
              let lastActive = sound.levels.lastIndex(where: { $0 >= threshold }) else {
            return (nil, nil)
        }

        let activeStart = max(0, Double(firstActive) * sound.windowSeconds - sound.windowSeconds)
        let activeEnd = min(sound.durationSeconds, Double(lastActive + 1) * sound.windowSeconds + sound.windowSeconds)

        let trimStart: Double? = activeStart >= minimumTrimSeconds ? activeStart : nil
        let trimEnd: Double? = (sound.durationSeconds - activeEnd) >= minimumTrimSeconds ? activeEnd : nil

        if let s = trimStart, let e = trimEnd, s >= e - 0.1 {
            return (nil, nil)
        }
        return (trimStart, trimEnd)
    }

    private struct SoundLevels {
        /// The RMS level of each window, as an amplitude.
        var levels: [Double] = []
        var windowSeconds: Double
        /// How long the whole recording is.
        var durationSeconds: Double
        /// When the first window starts.
        var startSeconds = 0.0
        /// Whether every sample was read.
        var isComplete = false
    }

    /// The level of all the audio tracks together in short windows, or `nil` when there is none to read.
    private static func soundLevels(of asset: AVURLAsset, windowSeconds: Double) async throws -> SoundLevels? {
        try Task.checkCancellation()
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { return nil }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 else { return nil }

        let sampleRate = 16_000.0
        let windowSamples = max(64, Int((windowSeconds * sampleRate).rounded()))
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }

        var sound = SoundLevels(windowSeconds: Double(windowSamples) / sampleRate, durationSeconds: duration.seconds)
        var firstTime: CMTime?
        var skippedAny = false
        var sumSquares = 0.0
        var sampleCountInWindow = 0
        var scratchFloats: [Float] = []

        func finalizeWindow() {
            guard sampleCountInWindow > 0 else { return }
            sound.levels.append(sqrt(sumSquares / Double(sampleCountInWindow)))
            sumSquares = 0
            sampleCountInWindow = 0
        }

        while let sampleBuffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                throw CancellationError()
            }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let totalBytes = CMBlockBufferGetDataLength(blockBuffer)
            let floatCount = totalBytes / MemoryLayout<Float>.size
            guard floatCount > 0 else { continue }
            if firstTime == nil { firstTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer) }
            if scratchFloats.count < floatCount {
                scratchFloats = [Float](repeating: 0, count: floatCount)
            }
            let copyBytes = floatCount * MemoryLayout<Float>.size
            let status: OSStatus = scratchFloats.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return kCMBlockBufferBadPointerParameterErr
                }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: copyBytes,
                    destination: baseAddress
                )
            }
            guard status == kCMBlockBufferNoErr else {
                skippedAny = true
                continue
            }
            for i in 0..<floatCount {
                let s = Double(scratchFloats[i])
                if s.isFinite {
                    sumSquares += s * s
                }
                sampleCountInWindow += 1
                if sampleCountInWindow >= windowSamples {
                    finalizeWindow()
                }
            }
        }
        finalizeWindow()

        if let firstTime, firstTime.isNumeric { sound.startSeconds = firstTime.seconds }
        sound.isComplete = reader.status == .completed && !skippedAny
        return sound
    }

    // MARK: - Strict Local Practically-Identical Skip & Frame Rendering

    private static func renderAnalysisCGImage(
        from pixelBuffer: CVPixelBuffer,
        geometry: VideoFrameGeometry,
        ciContext: CIContext,
        maxWidth: Int,
        maxHeight: Int
    ) -> CGImage? {
        let raw = CIImage(cvPixelBuffer: pixelBuffer)
        let oriented = geometry.present(raw, cleanRect: CVImageBufferGetCleanRect(pixelBuffer))
        let extent = oriented.extent
        guard !extent.isEmpty, extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1.0, min(Double(maxWidth) / Double(extent.width), Double(maxHeight) / Double(extent.height)))
        var image = oriented
        if extent.origin != .zero {
            image = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        }
        if scale < 0.999 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let targetRect = CGRect(
            x: 0,
            y: 0,
            width: max(4, Int((Double(extent.width) * scale).rounded())),
            height: max(4, Int((Double(extent.height) * scale).rounded()))
        )
        return ciContext.createCGImage(image.cropped(to: targetRect), from: targetRect)
    }

    /// Strict local comparison on a 160×90 raster divided into a 16×9 grid (144 cells).
    /// Returns `true` only when no single cell changed meaningfully and overall changed pixels are < 0.5%,
    /// so even one small changed camera tile or chat badge triggers full Vision analysis.
    private static func framesPracticallyIdentical(_ a: RasterBuffer, _ b: RasterBuffer) -> Bool {
        guard a.width == b.width, a.height == b.height, a.rgba.count == b.rgba.count else {
            return false
        }
        let w = a.width
        let h = a.height
        let pixelCount = w * h
        guard pixelCount > 0 else { return false }

        let gridCols = 16
        let gridRows = 9
        let pixelDiffThreshold = 12
        var totalChangedPixels = 0

        for gy in 0..<gridRows {
            let y0 = (gy * h) / gridRows
            let y1 = max(y0 + 1, ((gy + 1) * h) / gridRows)
            for gx in 0..<gridCols {
                let x0 = (gx * w) / gridCols
                let x1 = max(x0 + 1, ((gx + 1) * w) / gridCols)
                var cellPixels = 0
                var cellChanged = 0
                var sumDiff = 0.0
                for y in y0..<min(h, y1) {
                    let row = y * w
                    for x in x0..<min(w, x1) {
                        let off = (row + x) * 4
                        let dr = abs(Int(a.rgba[off]) - Int(b.rgba[off]))
                        let dg = abs(Int(a.rgba[off + 1]) - Int(b.rgba[off + 1]))
                        let db = abs(Int(a.rgba[off + 2]) - Int(b.rgba[off + 2]))
                        sumDiff += Double(dr + dg + db) / 3.0
                        if max(dr, max(dg, db)) > pixelDiffThreshold {
                            cellChanged += 1
                            totalChangedPixels += 1
                        }
                        cellPixels += 1
                    }
                }
                guard cellPixels > 0 else { continue }
                let cellMeanDiff = sumDiff / Double(cellPixels)
                let cellChangedFrac = Double(cellChanged) / Double(cellPixels)
                if cellMeanDiff >= 5.0 || cellChangedFrac >= 0.10 {
                    return false
                }
            }
        }
        return Double(totalChangedPixels) / Double(pixelCount) < 0.005
    }

    /// Extracts an 8×8 colour thumbnail for one panel so `CompositeRegions` can spot person changes even
    /// when a name label disappears.
    private static func extractTileThumbnail(
        _ rect: CompositeRect,
        in raster: RasterBuffer
    ) -> CompositeRegionTileThumbnail {
        let w = raster.width
        let h = raster.height
        let x0 = max(0, min(w - 1, Int((rect.x * Double(w)).rounded(.down))))
        let x1 = max(x0 + 1, min(w, Int(((rect.x + rect.width) * Double(w)).rounded(.up))))
        let y0 = max(0, min(h - 1, Int((rect.y * Double(h)).rounded(.down))))
        let y1 = max(y0 + 1, min(h, Int(((rect.y + rect.height) * Double(h)).rounded(.up))))
        let pw = max(1, x1 - x0)
        let ph = max(1, y1 - y0)

        var values: [UInt8] = []
        values.reserveCapacity(64 * 3)
        for gy in 0..<8 {
            let sy0 = y0 + (gy * ph) / 8
            let sy1 = max(sy0 + 1, y0 + ((gy + 1) * ph) / 8)
            for gx in 0..<8 {
                let sx0 = x0 + (gx * pw) / 8
                let sx1 = max(sx0 + 1, x0 + ((gx + 1) * pw) / 8)
                var sums = [0, 0, 0]
                var count = 0
                for y in sy0..<min(y1, sy1) {
                    let row = y * w
                    for x in sx0..<min(x1, sx1) {
                        for channel in 0..<3 { sums[channel] += Int(raster.rgba[(row + x) * 4 + channel]) }
                        count += 1
                    }
                }
                for sum in sums { values.append(UInt8(count > 0 ? sum / count : 0)) }
            }
        }
        return CompositeRegionTileThumbnail(rect: rect, colours: values)
    }

    // MARK: - Per-Frame Pixel & Vision Analysis

    private struct RasterBuffer {
        let width: Int
        let height: Int
        let rgba: [UInt8]
        let luma: [Float]
    }

    private static func analyzeFrame(
        _ cgImage: CGImage,
        at timeSeconds: Double
    ) -> CompositeRegionSampleObservation {
        let raster = downsampleRGBA(cgImage, maxWidth: 320, maxHeight: 180)
        let (rowEdges, colEdges, rowFlat, colFlat) = computeEdgeAndFlatnessProfiles(raster)
        let faces = detectFaces(in: cgImage)
        let ocrTexts = detectText(in: cgImage)

        // Segment candidate panels using global profiles plus local per-strip gap scans.
        let globalPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: rowEdges,
            colEdgeProfile: colEdges,
            frameSize: CGSize(width: cgImage.width, height: cgImage.height),
            faceRects: faces.map(\.rect),
            rowFlatnessProfile: rowFlat,
            colFlatnessProfile: colFlat
        )
        let refinedPanels = refinePanelsWithLocalGaps(globalPanels, raster: raster)
        let metrics = refinedPanels.map { measurePanelMetrics($0, in: raster) }
        let thumbnails = refinedPanels.map { extractTileThumbnail($0, in: raster) }

        return CompositeRegionSampleObservation(
            timeSeconds: timeSeconds,
            rowEdgeProfile: rowEdges,
            colEdgeProfile: colEdges,
            rowFlatnessProfile: rowFlat,
            colFlatnessProfile: colFlat,
            faces: faces,
            ocrTexts: ocrTexts,
            panelMetrics: metrics,
            predetectedPanels: refinedPanels,
            tileThumbnails: thumbnails
        )
    }

    private static func downsampleRGBA(_ cgImage: CGImage, maxWidth: Int, maxHeight: Int) -> RasterBuffer {
        let srcW = max(1, cgImage.width)
        let srcH = max(1, cgImage.height)
        let scale = min(1.0, min(Double(maxWidth) / Double(srcW), Double(maxHeight) / Double(srcH)))
        let w = max(4, Int((Double(srcW) * scale).rounded()))
        let h = max(4, Int((Double(srcH) * scale).rounded()))

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: GradeEngine.sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }

        var luma = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Float(rgba[i * 4 + 0])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4 + 2])
            luma[i] = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
        }
        return RasterBuffer(width: w, height: h, rgba: rgba, luma: luma)
    }

    private static func dominantMarginRGB(in raster: RasterBuffer) -> (r: Int, g: Int, b: Int)? {
        let w = raster.width
        let h = raster.height
        guard w >= 2, h >= 2 else { return nil }
        let rgba = raster.rgba
        let corners = [
            0,
            (w - 1) * 4,
            ((h - 1) * w) * 4,
            ((h - 1) * w + (w - 1)) * 4,
        ].map { (r: Int(rgba[$0]), g: Int(rgba[$0 + 1]), b: Int(rgba[$0 + 2])) }

        for candidate in corners {
            let matches = corners.filter {
                abs($0.r - candidate.r) <= 14 && abs($0.g - candidate.g) <= 14 && abs($0.b - candidate.b) <= 14
            }
            if matches.count >= 3 {
                let r = matches.reduce(0) { $0 + $1.r } / matches.count
                let g = matches.reduce(0) { $0 + $1.g } / matches.count
                let b = matches.reduce(0) { $0 + $1.b } / matches.count
                return (r, g, b)
            }
        }
        return nil
    }

    private static func scanRowEdgesAndFlatness(
        in raster: RasterBuffer,
        xRange: Range<Int>,
        yRange: Range<Int>,
        marginRGB: (r: Int, g: Int, b: Int)?,
        nonMarginThreshold: Double,
        accumulateColEdges: inout [Double]?
    ) -> (rowEdges: [Double], rowFlat: [Double]) {
        let w = raster.width
        let h = raster.height
        let pw = xRange.count
        let ph = yRange.count
        let luma = raster.luma
        let rgba = raster.rgba
        let flatRGBThreshold = 8
        let marginRGBThreshold = 18

        var rowEdges = [Double](repeating: 0, count: ph)
        var rowFlat = [Double](repeating: 0, count: ph)
        guard pw >= 1, ph >= 1 else { return (rowEdges, rowFlat) }

        for dy in 0..<ph {
            let y = yRange.lowerBound + dy
            let rowStart = y * w
            let nextRowStart = min(h - 1, y + 1) * w
            let refOff = (rowStart + xRange.lowerBound + pw / 2) * 4
            let refR = Int(rgba[refOff])
            let refG = Int(rgba[refOff + 1])
            let refB = Int(rgba[refOff + 2])
            var rowGradSum: Float = 0
            var rowFlatCount = 0
            var rowNonMarginCount = 0

            for x in xRange {
                let idx = rowStart + x
                let c = luma[idx]
                let right = luma[rowStart + min(xRange.upperBound - 1, x + 1)]
                let down = luma[nextRowStart + x]
                let grad = min(1.0, abs(right - c) + abs(down - c))
                rowGradSum += grad
                if accumulateColEdges != nil {
                    accumulateColEdges![x] += Double(grad)
                }

                let off = idx * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])
                let rOff = (rowStart + min(xRange.upperBound - 1, x + 1)) * 4
                let stepDiff = max(abs(Int(rgba[rOff]) - r), max(abs(Int(rgba[rOff + 1]) - g), abs(Int(rgba[rOff + 2]) - b)))
                let refDiff = max(abs(r - refR), max(abs(g - refG), abs(b - refB)))
                if refDiff <= flatRGBThreshold && stepDiff <= flatRGBThreshold {
                    rowFlatCount += 1
                }
                if let bg = marginRGB {
                    let bgDiff = max(abs(r - bg.r), max(abs(g - bg.g), abs(b - bg.b)))
                    if bgDiff > marginRGBThreshold {
                        rowNonMarginCount += 1
                    }
                }
            }
            var edgeScore = Double(rowGradSum) / Double(pw)
            var flatFrac = Double(rowFlatCount) / Double(pw)
            let nonMarginFrac = Double(rowNonMarginCount) / Double(pw)
            if marginRGB != nil && nonMarginFrac >= nonMarginThreshold {
                if flatFrac >= 0.94 {
                    flatFrac = 0.0
                }
                edgeScore = max(edgeScore, nonMarginFrac * 0.15)
            }
            rowEdges[dy] = edgeScore
            rowFlat[dy] = flatFrac
        }
        return (rowEdges, rowFlat)
    }

    private static func computeEdgeAndFlatnessProfiles(
        _ raster: RasterBuffer
    ) -> (rowEdges: [Double], colEdges: [Double], rowFlat: [Double], colFlat: [Double]) {
        let w = raster.width
        let h = raster.height
        let rgba = raster.rgba

        var colEdges = [Double](repeating: 0, count: w)
        var colFlat = [Double](repeating: 0, count: w)

        guard w >= 2, h >= 2 else {
            return ([Double](repeating: 0, count: h), colEdges, [Double](repeating: 0, count: h), colFlat)
        }

        let marginRGB = dominantMarginRGB(in: raster)
        var colAccum: [Double]? = colEdges
        let (rowEdges, rowFlat) = scanRowEdgesAndFlatness(
            in: raster,
            xRange: 0..<w,
            yRange: 0..<h,
            marginRGB: marginRGB,
            nonMarginThreshold: 0.08,
            accumulateColEdges: &colAccum
        )
        colEdges = colAccum ?? colEdges

        var colFlatCounts = [Int](repeating: 0, count: w)
        let flatRGBThreshold = 8
        let marginRGBThreshold = 18

        for x in 0..<w {
            var edgeScore = colEdges[x] / Double(h)
            let refOff = ((h / 2) * w + x) * 4
            let refR = Int(rgba[refOff])
            let refG = Int(rgba[refOff + 1])
            let refB = Int(rgba[refOff + 2])
            var colNonMarginCount = 0

            for y in 0..<h {
                let off = (y * w + x) * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])
                let dOff = (min(h - 1, y + 1) * w + x) * 4
                let stepDiff = max(abs(Int(rgba[dOff]) - r), max(abs(Int(rgba[dOff + 1]) - g), abs(Int(rgba[dOff + 2]) - b)))
                let refDiff = max(abs(r - refR), max(abs(g - refG), abs(b - refB)))
                if refDiff <= flatRGBThreshold && stepDiff <= flatRGBThreshold {
                    colFlatCounts[x] += 1
                }
                if let bg = marginRGB {
                    let bgDiff = max(abs(r - bg.r), max(abs(g - bg.g), abs(b - bg.b)))
                    if bgDiff > marginRGBThreshold {
                        colNonMarginCount += 1
                    }
                }
            }
            var flatFrac = Double(colFlatCounts[x]) / Double(h)
            let nonMarginFrac = Double(colNonMarginCount) / Double(h)
            if marginRGB != nil && nonMarginFrac >= 0.08 {
                if flatFrac >= 0.94 {
                    flatFrac = 0.0
                }
                edgeScore = max(edgeScore, nonMarginFrac * 0.15)
            }
            colEdges[x] = edgeScore
            colFlat[x] = flatFrac
        }

        return (rowEdges, colEdges, rowFlat, colFlat)
    }

    /// Scans inside each multi-part strip (for example a right-hand gallery column beside a shared screen)
    /// for local row or column flat gaps that global profiles missed.
    private static func refinePanelsWithLocalGaps(
        _ panels: [CompositeRect],
        raster: RasterBuffer
    ) -> [CompositeRect] {
        guard panels.count >= 2 else { return panels }
        let w = raster.width
        let h = raster.height
        let marginRGB = dominantMarginRGB(in: raster)

        var refined: [CompositeRect] = []
        for panel in panels {
            let x0 = max(0, min(w - 1, Int((panel.x * Double(w)).rounded(.down))))
            let x1 = max(x0 + 1, min(w, Int(((panel.x + panel.width) * Double(w)).rounded(.up))))
            let y0 = max(0, min(h - 1, Int((panel.y * Double(h)).rounded(.down))))
            let y1 = max(y0 + 1, min(h, Int(((panel.y + panel.height) * Double(h)).rounded(.up))))
            let pw = x1 - x0
            let ph = y1 - y0

            // Only attempt local vertical split on tall narrow side strips (e.g. meeting participant strip).
            if panel.width <= 0.40 && panel.height >= 0.45 && pw >= 6 && ph >= 18 {
                var noColAccum: [Double]? = nil
                let (localRowEdges, localRowFlat) = scanRowEdgesAndFlatness(
                    in: raster,
                    xRange: x0..<x1,
                    yRange: y0..<y1,
                    marginRGB: marginRGB,
                    nonMarginThreshold: 0.12,
                    accumulateColEdges: &noColAccum
                )

                let subSpans = CompositeRegions.activeSpans(profile: localRowEdges, flatness: localRowFlat)
                if subSpans.count >= 2 {
                    for span in subSpans {
                        let subY = panel.y + span.start * panel.height
                        let subH = (span.end - span.start) * panel.height
                        if subH >= 0.04 {
                            refined.append(CompositeRect(x: panel.x, y: subY, width: panel.width, height: subH))
                        }
                    }
                    continue
                }
            }
            refined.append(panel)
        }
        return refined
    }

    private static func measurePanelMetrics(
        _ rect: CompositeRect,
        in raster: RasterBuffer
    ) -> CompositeRegionPanelMetrics {
        let w = raster.width
        let h = raster.height
        let x0 = max(0, min(w - 2, Int((rect.x * Double(w)).rounded(.down))))
        let x1 = max(x0 + 2, min(w, Int(((rect.x + rect.width) * Double(w)).rounded(.up))))
        let y0 = max(0, min(h - 2, Int((rect.y * Double(h)).rounded(.down))))
        let y1 = max(y0 + 2, min(h, Int(((rect.y + rect.height) * Double(h)).rounded(.up))))

        let luma = raster.luma

        var totalPixels = 0
        var flatPixels = 0
        var sharpPixels = 0
        var midTexturePixels = 0

        let flatThreshold: Float = 6.0 / 255.0
        let sharpThreshold: Float = 42.0 / 255.0

        for y in y0..<(y1 - 1) {
            let row = y * w
            let nextRow = (y + 1) * w
            for x in x0..<(x1 - 1) {
                let c = luma[row + x]
                let grad = abs(luma[row + x + 1] - c) + abs(luma[nextRow + x] - c)
                totalPixels += 1
                if grad < flatThreshold {
                    flatPixels += 1
                } else if grad >= sharpThreshold {
                    sharpPixels += 1
                } else {
                    midTexturePixels += 1
                }
            }
        }

        let invTotal = 1.0 / Double(max(1, totalPixels))
        let flatness = Double(flatPixels) * invTotal
        let edgeSharpness = min(1.0, Double(sharpPixels) * invTotal * 4.0)
        let textureEnergy = min(1.0, Double(midTexturePixels) * invTotal * 1.8)

        return CompositeRegionPanelMetrics(
            rect: rect,
            flatness: flatness,
            edgeSharpness: edgeSharpness,
            textureEnergy: textureEnergy
        )
    }

    private static func detectFaces(in cgImage: CGImage) -> [CompositeRegionFaceObservation] {
        let faceRequest = VNDetectFaceRectanglesRequest()
        faceRequest.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([faceRequest])
        } catch {
            return []
        }

        guard let faceResults = faceRequest.results, !faceResults.isEmpty else {
            return []
        }

        return faceResults.compactMap { face -> CompositeRegionFaceObservation? in
            let box = face.boundingBox
            guard box.width > 0.01, box.height > 0.01 else { return nil }
            let topLeft = CompositeRect(
                x: Double(box.minX),
                y: Double(1.0 - box.maxY),
                width: Double(box.width),
                height: Double(box.height)
            )
            return CompositeRegionFaceObservation(
                rect: topLeft,
                confidence: Double(face.confidence)
            )
        }
    }

    private static func detectText(in cgImage: CGImage) -> [CompositeRegionOCRText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let results = request.results, !results.isEmpty else {
            return []
        }

        return results.compactMap { obs -> CompositeRegionOCRText? in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let box = obs.boundingBox
            let topLeft = CompositeRect(
                x: Double(box.minX),
                y: Double(1.0 - box.maxY),
                width: Double(box.width),
                height: Double(box.height)
            )
            return CompositeRegionOCRText(
                text: text,
                rect: topLeft,
                confidence: Double(candidate.confidence)
            )
        }
    }

    private static func loadStillCGImage(at url: URL) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "svg" || ext == "pdf" {
            return RecordLayoutAssetStore.rasterizeVectorAsset(at: url)
        }
        if let ciImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
           !ciImage.extent.isEmpty, !ciImage.extent.isInfinite {
            let normalized = ciImage.extent.origin == .zero
                ? ciImage
                : ciImage.transformed(by: CGAffineTransform(translationX: -ciImage.extent.minX, y: -ciImage.extent.minY))
            if let cg = GradeEngine().context.createCGImage(normalized, from: normalized.extent) {
                return cg
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
