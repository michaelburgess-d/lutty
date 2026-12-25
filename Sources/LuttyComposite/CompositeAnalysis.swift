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
           source.trimStartSeconds != nil || source.trimEndSeconds != nil {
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

    /// Scans the whole recording sequentially with `AVAssetReader` at roughly `defaultScanStepSeconds`
    /// intervals (with `sampleCount` acting as a minimum floor that cannot reduce coverage). Runs full Vision
    /// face/text and panel analysis on every sampled frame, skipping only when a frame is practically identical
    /// to the last analysed frame under a strict local 16×9 grid check (and never skipping past
    /// `periodicFullAnalysisIntervalSeconds` or at start/end). Records actual decoded frame timestamps, scans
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
                minStableSamples: 1,
                hasAudio: false,
                checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 0)],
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

        func analyzeSampleBuffer(_ sampleBuffer: CMSampleBuffer, at actualSec: Double, forceFull: Bool) -> Bool {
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

            let observation: CompositeRegionSampleObservation
            if canReuseLast, var reused = lastSampledObservation {
                reused.timeSeconds = actualSec
                observation = reused
            } else {
                observation = analyzeFrame(cgImage, at: actualSec)
                fullAnalysisCount += 1
                lastFullSec = actualSec
                lastFullRaster = compareRaster
            }

            if let prev = observations.last, abs(prev.timeSeconds - actualSec) < 1e-4 {
                observations[observations.count - 1] = observation
            } else {
                observations.append(observation)
            }
            decodedScanTimes.append(actualSec)
            lastSampledSec = actualSec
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
                    let actualSec = min(durationSeconds, max(0.0, pts.seconds))
                    let dur = CMSampleBufferGetDuration(sampleBuffer)
                    let frameDur = (dur.isNumeric && dur.seconds.isFinite && dur.seconds > 0) ? dur.seconds : 0.0
                    lastDecodedEndSec = max(lastDecodedEndSec, min(durationSeconds, actualSec + frameDur))

                    if lastSampledSec != nil && actualSec < nextTargetTime - 1e-4 {
                        // Only hold the final trailing buffer near EOF so normal scanning holds zero buffers.
                        if actualSec >= max(0.0, durationSeconds - effectiveStep) {
                            trailingBuffer = sampleBuffer
                        }
                        return
                    }

                    trailingBuffer = nil
                    if !sawDecodeFailureSinceLastSample,
                       let prevSec = lastSampledSec,
                       let prevObs = lastSampledObservation,
                       actualSec - prevSec > effectiveStep * 1.25 {
                        // Sequential VFR hold: no frames existed in the stream between prevSec and actualSec.
                        fillHeldFrames(from: prevSec, to: actualSec, using: prevObs, includeTarget: false)
                    }

                    let isFirst = (lastSampledSec == nil)
                    _ = analyzeSampleBuffer(sampleBuffer, at: actualSec, forceFull: isFirst)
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
                                _ = analyzeSampleBuffer(trailing, at: trailingSec, forceFull: true)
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
        )

        let result = CompositeRegions.analyze(
            samples: observations,
            frameSize: naturalSize,
            durationSeconds: durationSeconds,
            recordingPath: url.path,
            silenceTrimStart: silenceBounds.start,
            silenceTrimEnd: silenceBounds.end,
            minStableSamples: 1,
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

        return try await findSilenceBounds(
            for: asset,
            thresholdDB: thresholdDB,
            windowSeconds: windowSeconds,
            minimumTrimSeconds: minimumTrimSeconds
        )
    }

    private static func findSilenceBounds(
        for asset: AVURLAsset,
        thresholdDB: Double = -42.0,
        windowSeconds: Double = 0.05,
        minimumTrimSeconds: Double = 0.25
    ) async throws -> (start: Double?, end: Double?) {
        try Task.checkCancellation()
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else {
            return (nil, nil)
        }

        let duration = try await asset.load(.duration)
        let totalDuration = (duration.isNumeric && duration.seconds.isFinite && duration.seconds > 0)
            ? duration.seconds
            : 0
        guard totalDuration > minimumTrimSeconds * 1.5 else {
            return (nil, nil)
        }

        let sampleRate = 16_000.0
        let windowSamples = max(64, Int((windowSeconds * sampleRate).rounded()))
        let rmsThreshold = pow(10.0, thresholdDB / 20.0)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return (nil, nil)
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return (nil, nil) }
        reader.add(output)
        guard reader.startReading() else { return (nil, nil) }
        defer { reader.cancelReading() }

        var windowIndex = 0
        var sumSquares = 0.0
        var sampleCountInWindow = 0
        var firstActiveWindow: Int?
        var lastActiveWindow: Int?
        var scratchFloats: [Float] = []

        func finalizeWindow() {
            guard sampleCountInWindow > 0 else { return }
            let rms = sqrt(sumSquares / Double(sampleCountInWindow))
            if rms >= rmsThreshold {
                if firstActiveWindow == nil { firstActiveWindow = windowIndex }
                lastActiveWindow = windowIndex
            }
            windowIndex += 1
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
            guard status == kCMBlockBufferNoErr else { continue }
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

        guard let firstActive = firstActiveWindow, let lastActive = lastActiveWindow else {
            return (nil, nil)
        }

        let actualWindowDuration = Double(windowSamples) / sampleRate
        let activeStart = max(0, Double(firstActive) * actualWindowDuration - actualWindowDuration)
        let activeEnd = min(totalDuration, Double(lastActive + 1) * actualWindowDuration + actualWindowDuration)

        let trimStart: Double? = activeStart >= minimumTrimSeconds ? activeStart : nil
        let trimEnd: Double? = (totalDuration - activeEnd) >= minimumTrimSeconds ? activeEnd : nil

        if let s = trimStart, let e = trimEnd, s >= e - 0.1 {
            return (nil, nil)
        }
        return (trimStart, trimEnd)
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

    /// Extracts an 8×8 luma thumbnail for one panel so `CompositeRegions` can spot person changes even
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
        values.reserveCapacity(64)
        for gy in 0..<8 {
            let sy0 = y0 + (gy * ph) / 8
            let sy1 = max(sy0 + 1, y0 + ((gy + 1) * ph) / 8)
            for gx in 0..<8 {
                let sx0 = x0 + (gx * pw) / 8
                let sx1 = max(sx0 + 1, x0 + ((gx + 1) * pw) / 8)
                var sum: Float = 0
                var count = 0
                for y in sy0..<min(y1, sy1) {
                    let row = y * w
                    for x in sx0..<min(x1, sx1) {
                        sum += raster.luma[row + x]
                        count += 1
                    }
                }
                let mean = count > 0 ? (sum / Float(count)) : 0
                let byte = UInt8(max(0, min(255, Int((mean * 255.0).rounded()))))
                values.append(byte)
            }
        }
        return CompositeRegionTileThumbnail(rect: rect, luma: values)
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
        let refinedPanels = refinePanelsWithLocalGaps(globalPanels, raster: raster, faces: faces.map(\.rect))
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

    private static func computeEdgeAndFlatnessProfiles(
        _ raster: RasterBuffer
    ) -> (rowEdges: [Double], colEdges: [Double], rowFlat: [Double], colFlat: [Double]) {
        let w = raster.width
        let h = raster.height
        let luma = raster.luma
        let rgba = raster.rgba

        var rowEdges = [Double](repeating: 0, count: h)
        var colEdges = [Double](repeating: 0, count: w)
        var rowFlat = [Double](repeating: 0, count: h)
        var colFlat = [Double](repeating: 0, count: w)

        guard w >= 2, h >= 2 else {
            return (rowEdges, colEdges, rowFlat, colFlat)
        }

        let marginRGB = dominantMarginRGB(in: raster)
        var rowFlatCounts = [Int](repeating: 0, count: h)
        var colFlatCounts = [Int](repeating: 0, count: w)
        let flatRGBThreshold = 8
        let marginRGBThreshold = 18

        for y in 0..<h {
            let rowStart = y * w
            let nextRowStart = min(h - 1, y + 1) * w
            var rowGradSum: Float = 0
            var rowNonMarginCount = 0
            let refOff = (rowStart + w / 2) * 4
            let refR = Int(rgba[refOff])
            let refG = Int(rgba[refOff + 1])
            let refB = Int(rgba[refOff + 2])

            for x in 0..<w {
                let idx = rowStart + x
                let c = luma[idx]
                let right = luma[rowStart + min(w - 1, x + 1)]
                let down = luma[nextRowStart + x]
                let gx = abs(right - c)
                let gy = abs(down - c)
                let grad = min(1.0, gx + gy)

                rowGradSum += grad
                colEdges[x] += Double(grad)

                let off = idx * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])
                let rOff = (rowStart + min(w - 1, x + 1)) * 4
                let stepDiff = max(abs(Int(rgba[rOff]) - r), max(abs(Int(rgba[rOff + 1]) - g), abs(Int(rgba[rOff + 2]) - b)))
                let refDiff = max(abs(r - refR), max(abs(g - refG), abs(b - refB)))
                if refDiff <= flatRGBThreshold && stepDiff <= flatRGBThreshold {
                    rowFlatCounts[y] += 1
                }
                if let bg = marginRGB {
                    let bgDiff = max(abs(r - bg.r), max(abs(g - bg.g), abs(b - bg.b)))
                    if bgDiff > marginRGBThreshold {
                        rowNonMarginCount += 1
                    }
                }
            }
            var edgeScore = Double(rowGradSum) / Double(w)
            var flatFrac = Double(rowFlatCounts[y]) / Double(w)
            let nonMarginFrac = Double(rowNonMarginCount) / Double(w)
            // Solid-color panels whose rows differ from the uniform margin color stay active even with zero interior gradient.
            if marginRGB != nil && nonMarginFrac >= 0.08 {
                if flatFrac >= 0.94 {
                    flatFrac = 0.0
                }
                edgeScore = max(edgeScore, nonMarginFrac * 0.15)
            }
            rowEdges[y] = edgeScore
            rowFlat[y] = flatFrac
        }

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
        raster: RasterBuffer,
        faces: [CompositeRect]
    ) -> [CompositeRect] {
        guard panels.count >= 2 else { return panels }
        let w = raster.width
        let h = raster.height
        let luma = raster.luma
        let rgba = raster.rgba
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
                var localRowEdges = [Double](repeating: 0, count: ph)
                var localRowFlat = [Double](repeating: 0, count: ph)
                let flatRGBThr = 8
                let marginRGBThr = 18

                for dy in 0..<ph {
                    let y = y0 + dy
                    let nextY = min(h - 1, y + 1)
                    let refOff = (y * w + x0 + pw / 2) * 4
                    let refR = Int(rgba[refOff])
                    let refG = Int(rgba[refOff + 1])
                    let refB = Int(rgba[refOff + 2])
                    var gradSum: Float = 0
                    var flatCount = 0
                    var nonMarginCount = 0
                    for x in x0..<x1 {
                        let idx = y * w + x
                        let c = luma[idx]
                        let r = luma[y * w + min(x1 - 1, x + 1)]
                        let d = luma[nextY * w + x]
                        gradSum += min(1.0, abs(r - c) + abs(d - c))

                        let off = idx * 4
                        let pr = Int(rgba[off])
                        let pg = Int(rgba[off + 1])
                        let pb = Int(rgba[off + 2])
                        let rOff = (y * w + min(x1 - 1, x + 1)) * 4
                        let stepDiff = max(abs(Int(rgba[rOff]) - pr), max(abs(Int(rgba[rOff + 1]) - pg), abs(Int(rgba[rOff + 2]) - pb)))
                        let refDiff = max(abs(pr - refR), max(abs(pg - refG), abs(pb - refB)))
                        if refDiff <= flatRGBThr && stepDiff <= flatRGBThr {
                            flatCount += 1
                        }
                        if let bg = marginRGB {
                            let bgDiff = max(abs(pr - bg.r), max(abs(pg - bg.g), abs(pb - bg.b)))
                            if bgDiff > marginRGBThr {
                                nonMarginCount += 1
                            }
                        }
                    }
                    var edgeScore = Double(gradSum) / Double(pw)
                    var flatFrac = Double(flatCount) / Double(pw)
                    let nonMarginFrac = Double(nonMarginCount) / Double(pw)
                    if marginRGB != nil && nonMarginFrac >= 0.12 {
                        if flatFrac >= 0.94 {
                            flatFrac = 0.0
                        }
                        edgeScore = max(edgeScore, nonMarginFrac * 0.15)
                    }
                    localRowEdges[dy] = edgeScore
                    localRowFlat[dy] = flatFrac
                }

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
            _ = faces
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
