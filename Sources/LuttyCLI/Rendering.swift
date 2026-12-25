import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import LuttyCore

struct Render {
    let engine = GradeEngine(context: SharedCIContexts.working)

    func prepare(_ grade: Grade, source: String) async throws -> Grade {
        try await engine.preparedGrade(for: URL(fileURLWithPath: source), with: grade)
    }

    struct Frame {
        let image: CIImage
        let time: Double?
        var sourceTime: CMTime? = nil
        var isGap = false
        /// Owning timeline `Section.id` for per-shot Picture overrides, or nil for stills/gaps/unowned frames.
        var pictureOwner: UUID?
        /// For a still, the input it was developed for, which its rendering must use.
        var stillInput: InputProfile?
        /// True when the decoded video frame carries HDR highlights (`HDRTransform.working`).
        var sourceIsHDR = false
    }

    /// `rendersRepeatedly` keeps a still's decoded pixels in memory, for callers that grade one frame many times.
    func frame(_ path: String, at time: Double?, grade: Grade, scrub: Bool = false,
               rendersRepeatedly: Bool = false) async throws -> Frame {
        let source = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: VirtualCopyKey.sourcePath(of: path)) else {
            throw CLIError.failed("E_MEDIA", "Source file is missing.")
        }
        guard MediaFiles.isMedia(source) else { throw CLIError.failed("E_MEDIA", "Unsupported source file.") }
        if GradeEngine.isVideo(source) {
            if grade.timeline.changesPlayback || !grade.shotGrades.isEmpty || grade.stabilisation.enabled {
                let frame = try await engine.editedVideoFrameWithHDR(from: source, at: time ?? 0, with: grade)
                let sourceIsHDR = !frame.isGap && ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: frame.hasHDRTransfer,
                    input: grade.input
                )
                return Frame(image: frame.image, time: frame.time, sourceTime: frame.sourceTime,
                             isGap: frame.isGap, pictureOwner: frame.pictureOwner, sourceIsHDR: sourceIsHDR)
            }
            if let time {
                if scrub {
                    let result = try await VideoScrubber(source: source, input: grade.input).frameWithHDR(at: time, precision: .exact)
                    let sourceIsHDR = ViewerSurface.isHighDynamicRange(
                        sourceIsTaggedHDR: result.hasHDRTransfer,
                        input: grade.input
                    )
                    return Frame(image: result.image, time: result.time,
                                 sourceTime: CMTime(seconds: result.time, preferredTimescale: TimelineEdits.timeScale),
                                 sourceIsHDR: sourceIsHDR)
                }
                let timeline = try await VideoFrameTimeline.load(from: source)
                let result = try await timeline.frameWithTimestamp(at: time, input: grade.input)
                let hasHDRTransfer = await timeline.hasHDRTransfer
                let sourceIsHDR = ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: hasHDRTransfer,
                    input: grade.input
                )
                return Frame(image: result.image, time: result.time.seconds, sourceTime: result.time,
                             sourceIsHDR: sourceIsHDR)
            }
            let first = try await engine.videoFrameWithHDR(from: source, at: 0, input: grade.input)
            let sourceIsHDR = ViewerSurface.isHighDynamicRange(
                sourceIsTaggedHDR: first.hasHDRTransfer,
                input: grade.input
            )
            return Frame(image: first.image, time: first.time,
                         sourceTime: CMTime(seconds: first.time, preferredTimescale: TimelineEdits.timeScale),
                         sourceIsHDR: sourceIsHDR)
        }
        if time != nil { throw CLIError.usage("A frame time requires a video.") }
        let input = grade.input.supported(for: source)
        let lensCorrection = grade.geometry.rawLensCorrection
        let image = try rendersRepeatedly
            ? engine.openDecodedStill(source, lensCorrection: lensCorrection, input: input)
            : engine.openStill(source, lensCorrection: lensCorrection, input: input)
        return Frame(image: image, time: nil, stillInput: input)
    }

    func graded(_ frame: Frame, with grade: Grade, includeText: Bool = true) -> CIImage {
        var result = grade
        if let stillInput = frame.stillInput { result.input = stillInput }
        if frame.isGap {
            result = Grade()
            result.crop = grade.crop
            result.cropRectangle = grade.cropRectangle
            result.customCropRatio = grade.customCropRatio
            result.geometry = grade.geometry
            result.stabilisation.enabled = false
            result.stabilisationSolution = nil
            result.textOverlays = grade.textOverlays
            result.textTokenContext = grade.textTokenContext
        }
        return engine.render(frame.image, with: result, at: frame.time,
                             includeText: includeText,
                             pictureOwner: frame.isGap ? nil : frame.pictureOwner,
                             sourceTime: frame.isGap ? .invalid : frame.sourceTime,
                             sourceIsHDR: frame.isGap ? false : frame.sourceIsHDR)
    }

    @discardableResult
    func write(_ image: CIImage, to path: String) throws -> UnifyFileIdentity {
        let url = URL(fileURLWithPath: path)
        let extensionName = url.pathExtension.lowercased()
        try Self.requireNewFile(url)
        try Task.checkCancellation()
        let folder = try ExportStaging(beside: url)
        defer { folder.finish() }
        let staging = folder.url.appending(path: "output.\(extensionName)")
        try folder.requireUnused(staging)
        switch extensionName {
        case "jpg", "jpeg":
            try engine.context.writeJPEGRepresentation(of: image.withoutFileDetails, to: staging, colorSpace: GradeEngine.sRGB)
        case "png":
            try engine.context.writePNGRepresentation(of: image.withoutFileDetails, to: staging, format: .RGBA8,
                                                      colorSpace: GradeEngine.sRGB)
        default: throw CLIError.usage("Use a .jpg, .jpeg, or .png output path.")
        }
        try folder.recordWritten(staging)
        return try Self.withNewOutput(url) { try folder.publish(staging, to: url) }
    }

    static func requireNewFile(_ url: URL) throws {
        var info = stat()
        let exists = url.withUnsafeFileSystemRepresentation { path in
            path.map { lstat($0, &info) == 0 } ?? false
        }
        guard !exists else {
            throw CLIError.failed("E_EXISTS", "Output already exists at \(url.path).")
        }
    }

    @discardableResult
    static func withNewOutput<T>(_ destination: URL, _ write: () throws -> T) throws -> T {
        do {
            return try write()
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            throw CLIError.failed("E_EXISTS", "Output already exists at \(destination.path).")
        }
    }

    func stillResult(_ image: CIImage, file: String, time: Double?) -> [String: Any] {
        ["output": file, "width": Int(image.extent.width), "height": Int(image.extent.height),
         "time": time.map { $0 as Any } ?? NSNull()]
    }
}

enum Playback {
    struct Result: Codable {
        let speed: Double
        let muted: Bool
        let times: [Double]
        let position: Double
    }

    @MainActor
    static func play(_ source: URL, from start: Double, rate: Double, seconds: Double,
                     timeline edits: TimelineEdits = TimelineEdits()) async throws -> Result {
        guard start.isFinite, rate.isFinite, rate != 0, seconds.isFinite, seconds > 0 else {
            throw CLIError.failed("E_PLAYBACK", "Playback needs a finite time, nonzero speed, and positive duration.")
        }
        if edits.changesPlayback {
            return try await playEdited(source, from: start, rate: rate, seconds: seconds, edits: edits)
        }
        var times: [Double] = []
        var position = start
        do {
            let timeline = try await VideoFrameTimeline.load(from: source)
            let first = try await timeline.steppedTime(from: 0, by: 0)
            let last = try await timeline.steppedTime(from: timeline.duration, by: 0)
            let start = min(max(start, first), last)
            position = start
            let boundary = rate < 0 ? first : last
            let remaining: Double
            if abs(rate) <= 3, start != boundary {
                remaining = try await native(source, from: start, rate: rate, seconds: seconds,
                                             boundary: boundary, timeline: timeline, times: &times, position: &position)
            } else {
                remaining = seconds
            }
            if remaining > 0 {
                position = try await stepped(source, from: position, rate: rate, seconds: remaining,
                                             fps: timeline.fps, boundary: boundary, times: &times)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.failed("E_PLAYBACK", error.localizedDescription)
        }
        guard !times.isEmpty else { throw CLIError.failed("E_PLAYBACK", "The player delivered no frames.") }
        return Result(speed: rate, muted: rate != 1, times: times, position: position)
    }

    private static func playEdited(_ source: URL, from start: Double, rate: Double, seconds: Double,
                                   edits: TimelineEdits) async throws -> Result {
        let frames = edits.hasRetimeEdits ? try await VideoFrameTimeline.load(from: source) : nil
        let resolved = try await frames?.retimedSegments(for: edits)
        let (duration, fps, sourceDuration): (Double, Double, Double)
        if let frames, let end = resolved?.last?.end {
            duration = end
            let nativeFPS = await frames.fps
            fps = min(30, edits.conformedFrameRate?.value ?? nativeFPS)
            sourceDuration = await frames.duration
        } else {
            let info = try await GradeEngine.videoInfo(source)
            duration = edits.duration(sourceDuration: info.duration)
            fps = min(30, info.fps)
            sourceDuration = info.duration
        }
        let origin = min(duration, max(0, start))
        let boundary = rate < 0 ? 0 : duration
        let scrubber = VideoScrubber(source: source, longEdge: 640)
        let began = ContinuousClock.now
        var times: [Double] = []
        var position = origin
        for frame in 0...Int(ceil(seconds * fps)) {
            let elapsed = min(seconds, Double(frame) / fps)
            try await Task.sleep(until: began.advanced(by: .seconds(elapsed)), clock: .continuous)
            position = min(duration, max(0, origin + rate * elapsed))
            if let frames, let resolved {
                _ = try await frames.retimedFrame(
                    at: position,
                    segments: resolved,
                    input: .display,
                    longEdge: 640,
                    conformedFrameRate: edits.conformedFrameRate
                )
            } else if let sourceTime = edits.sourceTime(at: position, sourceDuration: sourceDuration) {
                _ = try await scrubber.frame(at: sourceTime, precision: .exact)
            }
            _ = append(position, rate: rate, to: &times)
            if reached(position, boundary, rate: rate) { break }
        }
        return Result(speed: rate, muted: rate != 1, times: times, position: position)
    }

    @MainActor
    private static func native(_ source: URL, from start: Double, rate: Double, seconds: Double,
                               boundary: Double, timeline: VideoFrameTimeline, times: inout [Double],
                               position: inout Double) async throws -> Double {
        let asset = try await MediaFormats.prepareVideoAsset(source)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: try await GradeEngine.videoPixelSettings(for: asset))
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = rate != 1
        player.automaticallyWaitsToMinimizeStalling = false
        defer { player.pause() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while item.status != .failed && (item.status != .readyToPlay || player.status != .readyToPlay)
                && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        guard item.status == .readyToPlay, player.status == .readyToPlay else {
            if rate < 0 { return seconds }
            let reason = item.error ?? player.error
            throw CLIError.failed("E_PLAYBACK", reason?.localizedDescription ?? "Video did not become ready.")
        }
        if rate < 0, !(rate < -1 ? item.canPlayFastReverse : item.canPlayReverse) { return seconds }
        if start > 0 {
            let seeked = await player.seek(to: CMTime(seconds: start, preferredTimescale: 1_000_000_000),
                                           toleranceBefore: .zero, toleranceAfter: .zero)
            if !seeked {
                try Task.checkCancellation()
                if rate < 0 { return seconds }
                throw CLIError.failed("E_PLAYBACK", "Could not reach the requested time.")
            }
        }
        if rate > 0 {
            // Preroll is optional, but give video output a chance to prime before timing the sample.
            let timeout = Task {
                try await Task.sleep(for: .milliseconds(500))
                player.cancelPendingPrerolls()
            }
            _ = await player.preroll(atRate: Float(rate))
            timeout.cancel()
            try Task.checkCancellation()
        }
        player.playImmediately(atRate: Float(rate))
        defer {
            let cursor = player.currentTime().seconds
            if cursor.isFinite { position = min(max(start, boundary), max(min(start, boundary), cursor)) }
        }
        let started = ContinuousClock.now
        var firstFrame: ContinuousClock.Instant?
        var lastFrame = started
        while true {
            let now = ContinuousClock.now
            let when = output.itemTime(forHostTime: CACurrentMediaTime())
            let cursor = when.isNumeric ? when : player.currentTime()
            var time = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: cursor),
               output.copyPixelBuffer(forItemTime: cursor, itemTimeForDisplay: &time) != nil, time.isNumeric {
                let sample = try await timeline.steppedTime(from: time.seconds, by: 0)
                if append(sample, rate: rate, to: &times) {
                    if firstFrame == nil { firstFrame = now }
                    lastFrame = now
                    if reached(sample, boundary, rate: rate) { return 0 }
                }
            }
            if firstFrame != nil, player.rate == 0, reached(player.currentTime().seconds, boundary, rate: rate) {
                return 0
            }

            let elapsed = firstFrame.map { $0.duration(to: now) / .seconds(1) } ?? 0
            if rate < 0 && lastFrame.duration(to: now) >= .milliseconds(250) {
                return times.count < 2 ? seconds : max(0, seconds - elapsed)
            }
            if elapsed >= seconds {
                return rate < 0 && times.count == 1 ? seconds : 0
            }
            if firstFrame == nil && started.duration(to: now) >= .milliseconds(750) {
                return 0
            }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    private static func stepped(_ source: URL, from start: Double, rate: Double, seconds: Double,
                                fps: Double, boundary: Double, times: inout [Double]) async throws -> Double {
        let scrubber = VideoScrubber(source: source, longEdge: 640)
        let first = try await scrubber.frame(at: start, precision: .exact)
        _ = append(first.time, rate: rate, to: &times)
        if reached(first.time, boundary, rate: rate) { return boundary }

        var position = start
        let interval = 1 / min(fps, 30)
        let started = ContinuousClock.now
        while true {
            let elapsed = started.duration(to: .now) / .seconds(1)
            if elapsed >= seconds { return position }
            let tick = min(seconds, (floor(elapsed / interval) + 1) * interval)
            try await Task.sleep(until: started.advanced(by: .seconds(tick)), clock: .continuous)
            let target = start + rate * tick
            let clamped = rate < 0 ? max(boundary, target) : min(boundary, target)
            let frame = try await scrubber.frame(at: clamped, precision: .exact)
            _ = append(frame.time, rate: rate, to: &times)
            position = clamped
            if reached(frame.time, boundary, rate: rate) { return boundary }
            if tick == seconds { return position }
        }
    }

    @discardableResult
    private static func append(_ time: Double, rate: Double, to times: inout [Double]) -> Bool {
        if let previous = times.last, !reached(time, previous, rate: rate, strictly: true) { return false }
        times.append(time)
        return true
    }

    private static func reached(_ time: Double, _ boundary: Double, rate: Double, strictly: Bool = false) -> Bool {
        let difference = (time - boundary) * (rate < 0 ? -1 : 1)
        return strictly ? difference > 0 : difference >= 0
    }
}

struct Preset: Codable {
    let id: String
    let title: String
    let still: [String]
    let video: [String]
    let width: Int?
    let height: Int?
    let aspect: String
    let fps: [Int]?
    let audioKbps: Int?
    let location: String
    let status: String
    let category: String
    let mediaKinds: [String]
    let container: String
    let dpi: Int?
    let dimensions: ExportPresetDimensions
    let isUserPreset: Bool
    let basePreset: String?
    let aspectMode: String?
    let includeMetadata: Bool?
    let settings: [String: String]?

    init(definition: ExportPresetDefinition) {
        self.id = definition.id
        self.title = definition.title
        self.still = definition.stillExtensions
        self.video = definition.videoExtensions
        self.width = definition.dimensions.width
        self.height = definition.dimensions.height
        self.aspect = definition.aspect
        self.fps = definition.fps
        self.audioKbps = definition.audioKbps
        self.location = ExportSetMember.defaultLocation(
            forPreset: definition.id, following: ExportLocationDefault.choice) ? "include" : "omit"
        self.status = "ready"
        self.category = definition.category.rawValue
        self.mediaKinds = definition.supportedKinds.map(\.rawValue)
        self.container = definition.container
        self.dpi = definition.dpi
        self.dimensions = definition.dimensions
        self.isUserPreset = false
        self.basePreset = nil
        self.aspectMode = nil
        self.includeMetadata = nil
        self.settings = nil
    }

    init(userPreset: UserExportPreset) {
        let base = ExportPresetCatalog.definition(for: userPreset.basePreset)
        let resolvedStill: [String]
        let resolvedVideo: [String]
        let resolvedContainer: String
        if userPreset.mediaKind == .photo {
            let probeSource = URL(fileURLWithPath: "/preset-probe.png")
            let probed = (try? ProductionExport.outputExtensions(
                source: probeSource, preset: userPreset.basePreset, settings: userPreset.settings
            )) ?? []
            let fallback = base?.stillExtensions ?? []
            resolvedStill = !probed.isEmpty ? probed : (fallback.isEmpty ? ["jpg"] : fallback)
            resolvedVideo = []
            resolvedContainer = resolvedStill.joined(separator: " / ")
        } else {
            let probeSource = URL(fileURLWithPath: "/preset-probe.mp4")
            let probed = (try? ProductionExport.outputExtensions(
                source: probeSource, preset: userPreset.basePreset, settings: userPreset.settings
            )) ?? []
            let fallback = base?.videoExtensions ?? []
            resolvedStill = []
            resolvedVideo = !probed.isEmpty ? probed : (fallback.isEmpty ? ["mp4"] : fallback)
            resolvedContainer = resolvedVideo.joined(separator: " / ")
        }
        let resolvedDimensions: ExportPresetDimensions
        if let longEdge = userPreset.settings["longEdge"].flatMap(Int.init) {
            resolvedDimensions = ExportPresetDimensions(
                width: nil,
                height: nil,
                longEdge: longEdge,
                autoOrient: false,
                label: "\(longEdge) px long edge"
            )
        } else if let baseDims = base?.dimensions,
                  base?.category == .print,
                  let w = baseDims.width, let h = baseDims.height,
                  let rawOrientation = userPreset.settings["orientation"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  rawOrientation == "portrait" || rawOrientation == "landscape" {
            let longSide = max(w, h)
            let shortSide = min(w, h)
            let orientedW = rawOrientation == "portrait" ? shortSide : longSide
            let orientedH = rawOrientation == "portrait" ? longSide : shortSide
            resolvedDimensions = ExportPresetDimensions(
                width: orientedW,
                height: orientedH,
                longEdge: nil,
                autoOrient: false,
                label: "\(orientedW) × \(orientedH) (\(rawOrientation))"
            )
        } else if let baseDims = base?.dimensions {
            resolvedDimensions = baseDims
        } else {
            resolvedDimensions = ExportPresetDimensions(label: "User configurable")
        }

        self.id = userPreset.id
        self.title = userPreset.name
        self.still = resolvedStill
        self.video = resolvedVideo
        self.width = resolvedDimensions.width
        self.height = resolvedDimensions.height
        self.aspect = userPreset.settings["aspect"] ?? base?.aspect ?? userPreset.aspect
        self.fps = userPreset.mediaKind == .video ? base?.fps : nil
        self.audioKbps = userPreset.mediaKind == .video ? base?.audioKbps : nil
        self.location = userPreset.includeLocation ? "include" : "omit"
        self.status = "ready"
        self.category = ExportPresetCategory.custom.rawValue
        self.mediaKinds = [userPreset.mediaKind.rawValue]
        self.container = resolvedContainer
        self.dpi = userPreset.settings["dpi"].flatMap(Int.init) ?? base?.dpi
        self.dimensions = resolvedDimensions
        self.isUserPreset = true
        self.basePreset = userPreset.basePreset
        self.aspectMode = userPreset.aspect
        self.includeMetadata = userPreset.includeMetadata
        self.settings = userPreset.settings.isEmpty ? nil : userPreset.settings
    }

    static var all: [Preset] {
        list(kind: nil)
    }

    static func list(kind: String?, store: UserExportPresetStore = .shared) -> [Preset] {
        switch kind {
        case "photo":
            return ExportPresetCatalog.presets(for: .photo).map(Preset.init(definition:))
                + store.allPresets(kind: .photo).map(Preset.init(userPreset:))
        case "video":
            return ExportPresetCatalog.presets(for: .video).map(Preset.init(definition:))
                + store.allPresets(kind: .video).map(Preset.init(userPreset:))
        default:
            return ExportPresetCatalog.all.map(Preset.init(definition:))
                + store.allPresets().map(Preset.init(userPreset:))
        }
    }

    static func named(_ id: String?, store: UserExportPresetStore = .shared) throws -> Preset {
        let id = id ?? "prototype"
        if let definition = ExportPresetCatalog.definition(for: id) {
            return Preset(definition: definition)
        }
        do {
            try store.checkReadable()
        } catch {
            throw CLIError.failed("E_EXPORT", error.localizedDescription)
        }
        if id.hasPrefix(UserExportPreset.idPrefix) {
            guard let saved = store.preset(id: id) else {
                throw CLIError.usage("Unknown preset \(id).")
            }
            return Preset(userPreset: saved)
        }
        if let saved = store.preset(idOrName: id) {
            return Preset(userPreset: saved)
        }
        throw CLIError.usage("Unknown preset \(id).")
    }
}
