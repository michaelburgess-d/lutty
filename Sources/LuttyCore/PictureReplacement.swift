@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import LuttyFoundation
import os

/// Replaces the picture of one passage on a clip's edited timeline with a chosen video file.
///
/// The range keeps its length and the clip keeps its original sound. A shorter replacement holds its last
/// frame until `end`; a longer replacement is trimmed at `end`. Proportions that differ from the clip are
/// letterboxed or pillarboxed with black bars, never stretched or cropped.
public struct PictureReplacement: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Shortest passage allowed, in seconds.
    public static let minimumDurationSeconds = 0.05
    /// Length differences smaller than this are treated as matching the range.
    public static let fitToleranceSeconds = 0.05
    /// Relative aspect-ratio differences above this add black bars and show a notice.
    public static let aspectTolerance = 0.01

    public var id: UUID
    /// Start of the replaced passage on the clip's edited timeline, in seconds.
    public var start: Double
    /// End of the replaced passage on the clip's edited timeline, in seconds.
    public var end: Double
    /// Normalised absolute path to the replacement video file.
    public var sourcePath: String
    /// Start offset inside the replacement video file, in seconds.
    public var sourceStart: Double

    public init(
        id: UUID = UUID(),
        start: Double,
        end: Double,
        sourcePath: String,
        sourceStart: Double = 0
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.sourcePath = sourcePath
        self.sourceStart = sourceStart
    }

    public var duration: Double { max(0, end - start) }

    public var sourceURL: URL { URL(fileURLWithPath: sourcePath) }

    public var sourceFileName: String { sourceURL.lastPathComponent }

    public var isValid: Bool {
        start.isFinite && end.isFinite && start >= 0 && end - start >= Self.minimumDurationSeconds
            && !sourcePath.isEmpty
            && sourceStart.isFinite && sourceStart >= 0
    }

    public func contains(editedTime: Double) -> Bool {
        editedTime.isFinite && editedTime >= start && editedTime < end
    }

    public func sourceTime(forEditedTime editedTime: Double) -> Double {
        max(0, sourceStart + max(0, editedTime - start))
    }

    /// Probed video facts for a replacement clip or target clip, oriented by its track transform.
    public struct SourceInfo: Equatable, Sendable {
        public let durationSeconds: Double
        public let size: CGSize
        public let fps: Double

        public init(durationSeconds: Double, size: CGSize, fps: Double) {
            self.durationSeconds = durationSeconds
            self.size = size
            self.fps = fps
        }
    }

    /// How the replacement's available length compares with the passage it replaces.
    public enum LengthFit: Equatable, Sendable {
        case exact
        case shorter(heldSeconds: Double)
        case longer(trimmedSeconds: Double)

        /// Signed difference (`available - range`): negative when shorter, positive when longer.
        public var differenceSeconds: Double {
            switch self {
            case .exact: 0
            case .shorter(let held): -held
            case .longer(let trimmed): trimmed
            }
        }

        public var notice: String? {
            switch self {
            case .exact:
                return nil
            case .shorter(let held):
                let text = Self.formatSeconds(held)
                return "This video is \(text) shorter than the selected range. Its last frame will be held."
            case .longer(let trimmed):
                let text = Self.formatSeconds(trimmed)
                return "This video is \(text) longer than the selected range. The extra end will be trimmed."
            }
        }

        public static func evaluate(sourceDuration: Double, sourceStart: Double = 0, rangeDuration: Double) -> LengthFit {
            let available = max(0, sourceDuration - max(0, sourceStart))
            let target = max(0, rangeDuration)
            let diff = available - target
            if diff < -PictureReplacement.fitToleranceSeconds {
                return .shorter(heldSeconds: -diff)
            }
            if diff > PictureReplacement.fitToleranceSeconds {
                return .longer(trimmedSeconds: diff)
            }
            return .exact
        }

        public static func formatSeconds(_ seconds: Double) -> String {
            max(0, seconds).formatted(.number.precision(.fractionLength(1))) + " s"
        }
    }

    /// How the replacement's oriented proportions compare with the clip's frame.
    public enum ShapeFit: Equatable, Sendable {
        case matches
        case barsAdded(sourceSize: CGSize, clipSize: CGSize)

        public var addsBlackBars: Bool {
            if case .barsAdded = self { return true }
            return false
        }

        public var notice: String? {
            switch self {
            case .matches:
                return nil
            case .barsAdded(let src, let clip):
                let srcText = "\(Int(src.width.rounded()))×\(Int(src.height.rounded()))"
                let clipText = "\(Int(clip.width.rounded()))×\(Int(clip.height.rounded()))"
                return "This video’s proportions (\(srcText)) differ from the clip’s (\(clipText)). Black bars will be added so it fits without stretching or cropping."
            }
        }

        public static func evaluate(sourceSize: CGSize, clipSize: CGSize) -> ShapeFit {
            guard sourceSize.width > 0, sourceSize.height > 0,
                  clipSize.width > 0, clipSize.height > 0 else { return .matches }
            let srcAspect = sourceSize.width / sourceSize.height
            let clipAspect = clipSize.width / clipSize.height
            let relDiff = abs(srcAspect - clipAspect) / max(srcAspect, clipAspect)
            return relDiff > PictureReplacement.aspectTolerance
                ? .barsAdded(sourceSize: sourceSize, clipSize: clipSize)
                : .matches
        }
    }

    /// Combined length and shape comparison shown before Keep and in CLI `--dry-run`.
    public struct Fit: Equatable, Sendable {
        public let length: LengthFit
        public let shape: ShapeFit

        public var differenceSeconds: Double { length.differenceSeconds }
        public var addsBlackBars: Bool { shape.addsBlackBars }
        public var notices: [String] { [length.notice, shape.notice].compactMap { $0 } }
        public var notice: String? { notices.isEmpty ? nil : notices.joined(separator: " ") }

        public static func evaluate(
            sourceDuration: Double,
            sourceStart: Double = 0,
            rangeDuration: Double,
            sourceSize: CGSize,
            clipSize: CGSize
        ) -> Fit {
            Fit(
                length: .evaluate(sourceDuration: sourceDuration, sourceStart: sourceStart, rangeDuration: rangeDuration),
                shape: .evaluate(sourceSize: sourceSize, clipSize: clipSize)
            )
        }
    }
}

/// Errors raised when a replacement video file is missing, unreadable, or invalid.
public enum PictureReplacementError: LocalizedError, Equatable, Sendable {
    case missingSource(path: String, fileName: String)
    case unreadableSource(path: String, fileName: String, detail: String)
    case invalidReplacement(String)

    public var errorDescription: String? {
        switch self {
        case .missingSource(_, let fileName):
            "The replacement video “\(fileName)” is missing. Relink or remove it before exporting."
        case .unreadableSource(_, let fileName, let detail):
            "Could not read the replacement video “\(fileName)”: \(detail)"
        case .invalidReplacement(let reason):
            reason
        }
    }
}

public extension Array where Element == PictureReplacement {
    /// Active replacement covering `editedTime`, preferring the latest entry if ranges overlap.
    func active(at editedTime: Double) -> PictureReplacement? {
        last { $0.contains(editedTime: editedTime) }
    }

    func movingReferences(_ newPath: (String) -> String?) -> [PictureReplacement] {
        map { item in
            guard let moved = newPath(item.sourcePath) else { return item }
            var copy = item
            copy.sourcePath = moved
            return copy
        }
    }

    /// Compact stable key for thumbnail and filmstrip caches.
    var cacheKeyFragment: String {
        guard !isEmpty else { return "" }
        return map {
            "\($0.id.uuidString):\(Int(($0.start * 1000).rounded()))-\(Int(($0.end * 1000).rounded())):\($0.sourcePath):\(Int(($0.sourceStart * 1000).rounded()))"
        }.joined(separator: ";")
    }
}

public extension Grade {
    var hasPictureReplacements: Bool { !pictureReplacements.isEmpty }

    /// Inserts or updates `replacement`, clearing any existing replacement with the same ID or overlapping range.
    mutating func setPictureReplacement(_ replacement: PictureReplacement) {
        pictureReplacements.removeAll { existing in
            existing.id == replacement.id || (existing.start < replacement.end && replacement.start < existing.end)
        }
        pictureReplacements.append(replacement)
        pictureReplacements.sort { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }
    }

    @discardableResult
    mutating func removePictureReplacement(id: UUID) -> Bool {
        let before = pictureReplacements.count
        pictureReplacements.removeAll { $0.id == id }
        return pictureReplacements.count != before
    }

    @discardableResult
    mutating func removePictureReplacements(overlapping start: Double, end: Double) -> Int {
        let before = pictureReplacements.count
        pictureReplacements.removeAll { $0.start < end && start < $0.end }
        return before - pictureReplacements.count
    }

    mutating func clearPictureReplacements() {
        pictureReplacements.removeAll()
    }

    func activePictureReplacement(at editedTime: Double) -> PictureReplacement? {
        pictureReplacements.active(at: editedTime)
    }
}

/// Shared video-frame substitution used by preview, frame export, and video export (`GradeEngine.renderPicture`).
public enum PictureReplacementRenderer {
    private struct FileIdentity: Hashable, Sendable {
        let path: String
        let device: Int64
        let inode: UInt64
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private struct CacheState {
        var decoders: [FileIdentity: VideoTrackDecoder] = [:]
        var order: [FileIdentity] = []
    }

    private static let maxCachedDecoders = 6
    private static let cache = OSAllocatedUnfairLock<CacheState>(initialState: CacheState())

    /// Returns any replacements whose source video file is missing or unreadable on disk.
    public static func missingFiles(in replacements: [PictureReplacement]) -> [PictureReplacement] {
        replacements.filter { fileIdentity(at: $0.sourceURL.mediaFile.path) == nil }
    }

    /// Validates timing and source file presence for every replacement.
    public static func validate(_ replacements: [PictureReplacement]) throws {
        for replacement in replacements {
            guard replacement.isValid else {
                throw PictureReplacementError.invalidReplacement("A screen replacement has an invalid range.")
            }
            guard fileIdentity(at: replacement.sourceURL.mediaFile.path) != nil else {
                throw PictureReplacementError.missingSource(path: replacement.sourcePath, fileName: replacement.sourceFileName)
            }
        }
    }

    /// Probes oriented size, duration, and frame rate of a video file.
    public static func probeVideo(of url: URL) async throws -> PictureReplacement.SourceInfo {
        let mediaURL = url.mediaFile
        let path = mediaURL.path
        let fileName = url.lastPathComponent
        guard fileIdentity(at: path) != nil else {
            throw PictureReplacementError.missingSource(path: path, fileName: fileName)
        }
        let asset = try await MediaFormats.prepareVideoAsset(mediaURL, preciseTiming: true)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw PictureReplacementError.unreadableSource(path: path, fileName: fileName, detail: "This file has no video track.")
        }
        let (naturalSize, preferredTransform, nominalRate, timeRange) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange
        )
        let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
        let trackDuration = timeRange.duration.seconds
        let duration = (trackDuration.isFinite && trackDuration > 0) ? trackDuration : assetDuration
        guard duration.isFinite, duration > 0 else {
            throw PictureReplacementError.unreadableSource(path: path, fileName: fileName, detail: "The video track is empty.")
        }
        let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
        guard geometry.bounds.width > 0, geometry.bounds.height > 0 else {
            throw PictureReplacementError.unreadableSource(path: path, fileName: fileName, detail: "Video dimensions are unavailable.")
        }
        let fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
        return PictureReplacement.SourceInfo(durationSeconds: duration, size: geometry.bounds.size, fps: fps)
    }

    /// Validates and asynchronously preloads decoders for export so missing or broken files fail upfront.
    public static func preload(_ replacements: [PictureReplacement]) async throws {
        guard !replacements.isEmpty else { return }
        try validate(replacements)
        for replacement in replacements {
            try Task.checkCancellation()
            let mediaURL = replacement.sourceURL.mediaFile
            guard let identity = fileIdentity(at: mediaURL.path) else {
                throw PictureReplacementError.missingSource(path: replacement.sourcePath, fileName: replacement.sourceFileName)
            }
            if cachedDecoder(for: identity) != nil { continue }
            let decoder = try await VideoTrackDecoder.load(url: mediaURL, fileName: replacement.sourceFileName)
            store(decoder, for: identity)
        }
    }

    /// Best-effort async preload for live preview; missing files are ignored so preview can show a notice instead.
    public static func preloadAvailable(_ replacements: [PictureReplacement]) async {
        for replacement in replacements {
            guard !Task.isCancelled else { return }
            let mediaURL = replacement.sourceURL.mediaFile
            guard let identity = fileIdentity(at: mediaURL.path), cachedDecoder(for: identity) == nil else { continue }
            if let decoder = try? await VideoTrackDecoder.load(url: mediaURL, fileName: replacement.sourceFileName) {
                store(decoder, for: identity)
            }
        }
    }

    /// Returns the replacement frame fitted into `targetExtent` with black bars if proportions differ.
    /// If the replacement file is missing or unreadable, returns black rather than silently showing the old frame.
    package static func frame(
        for replacement: PictureReplacement,
        at editedTime: Double,
        targetExtent: CGRect,
        engine: GradeEngine
    ) -> CIImage {
        let mediaURL = replacement.sourceURL.mediaFile
        guard let identity = fileIdentity(at: mediaURL.path) else {
            return CIImage(color: .black).cropped(to: targetExtent)
        }
        let decoder: VideoTrackDecoder
        if let cached = cachedDecoder(for: identity) {
            decoder = cached
        } else if let opened = VideoTrackDecoder.openSynchronously(url: mediaURL) {
            store(opened, for: identity)
            decoder = opened
        } else {
            return CIImage(color: .black).cropped(to: targetExtent)
        }
        let targetSeconds = replacement.sourceTime(forEditedTime: editedTime)
        guard let pixels = decoder.pixelBuffer(at: targetSeconds) else {
            return CIImage(color: .black).cropped(to: targetExtent)
        }
        let presented = decoder.geometry.present(pixels, using: engine, input: .display)
        return fit(presented, into: targetExtent)
    }

    /// Scales `image` uniformly to fit inside `target` and adds black bars when proportions differ.
    public static func fit(_ image: CIImage, into target: CGRect) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty,
              extent.width > 0, extent.height > 0,
              target.width > 0, target.height > 0 else {
            return CIImage(color: .black).cropped(to: target)
        }
        let scale = min(target.width / extent.width, target.height / extent.height)
        let scaledW = extent.width * scale
        let scaledH = extent.height * scale
        let originX = target.minX + (target.width - scaledW) * 0.5
        let originY = target.minY + (target.height - scaledH) * 0.5
        let clamped = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent()
        let scaled: CIImage = if scale < 1 {
            clamped.applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": Double(scale),
                "inputAspectRatio": 1.0,
            ])
        } else if abs(scale - 1) > 1e-6 {
            clamped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            clamped
        }
        let placed = scaled
            .transformed(by: CGAffineTransform(translationX: originX, y: originY))
            .cropped(to: CGRect(x: originX, y: originY, width: scaledW, height: scaledH))
        let backdrop = CIImage(color: .black).cropped(to: target)
        return placed.composited(over: backdrop).cropped(to: target)
    }

    private static func fileIdentity(at path: String) -> FileIdentity? {
        var info = stat()
        guard stat(path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              FileManager.default.isReadableFile(atPath: path) else {
            return nil
        }
        return FileIdentity(
            path: path,
            device: Int64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size),
            mtimeSec: Int(info.st_mtimespec.tv_sec),
            mtimeNsec: Int(info.st_mtimespec.tv_nsec)
        )
    }

    private static func cachedDecoder(for key: FileIdentity) -> VideoTrackDecoder? {
        cache.withLock { state in
            guard let decoder = state.decoders[key] else { return nil }
            if let idx = state.order.firstIndex(of: key) {
                state.order.remove(at: idx)
                state.order.append(key)
            }
            return decoder
        }
    }

    private static func store(_ decoder: VideoTrackDecoder, for key: FileIdentity) {
        cache.withLock { state in
            state.decoders[key] = decoder
            state.order.removeAll { $0 == key }
            state.order.append(key)
            while state.order.count > maxCachedDecoders {
                let evicted = state.order.removeFirst()
                state.decoders.removeValue(forKey: evicted)
            }
        }
    }

    private final class VideoTrackDecoder: @unchecked Sendable {
        private typealias Sample = (time: Double, buffer: CVPixelBuffer)

        private let asset: AVURLAsset
        private let track: AVAssetTrack
        let geometry: VideoFrameGeometry
        private let durationSeconds: Double
        private let decodeSettings: [String: Any]
        private let lock = OSAllocatedUnfairLock()

        private var reader: AVAssetReader?
        private var output: AVAssetReaderTrackOutput?
        private var previous: Sample?
        private var next: Sample?
        private var reachedEOF = false
        private var lastFrame: Sample?

        init(asset: AVURLAsset, track: AVAssetTrack, geometry: VideoFrameGeometry,
             durationSeconds: Double, decodeSettings: [String: Any]) {
            self.asset = asset
            self.track = track
            self.geometry = geometry
            self.durationSeconds = durationSeconds
            self.decodeSettings = decodeSettings
        }

        deinit { reader?.cancelReading() }

        static func load(url: URL, fileName: String) async throws -> VideoTrackDecoder {
            let asset = try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw PictureReplacementError.unreadableSource(path: url.path, fileName: fileName, detail: "This file has no video track.")
            }
            let (naturalSize, orientation, timeRange, descriptions) = try await track.load(
                .naturalSize, .preferredTransform, .timeRange, .formatDescriptions
            )
            let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
            let trackDuration = timeRange.duration.seconds
            let duration = (trackDuration.isFinite && trackDuration > 0) ? trackDuration : max(0, assetDuration)
            let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: orientation)
            let settings = GradeEngine.videoPixelSettings(for: descriptions)
            return VideoTrackDecoder(asset: asset, track: track, geometry: geometry,
                                     durationSeconds: duration, decodeSettings: settings)
        }

        static func openSynchronously(url: URL) -> VideoTrackDecoder? {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = asset.tracks(withMediaType: .video).first else { return nil }
            let trackDuration = track.timeRange.duration.seconds
            let assetDuration = asset.duration.seconds
            let duration = (trackDuration.isFinite && trackDuration > 0) ? trackDuration : max(0, assetDuration)
            let geometry = VideoFrameGeometry(naturalSize: track.naturalSize, orientation: track.preferredTransform)
            let descriptions: [CMFormatDescription] = track.formatDescriptions.compactMap { item in
                let ref = item as AnyObject
                guard CFGetTypeID(ref) == CMFormatDescriptionGetTypeID() else { return nil }
                return (ref as! CMFormatDescription)
            }
            let settings = GradeEngine.videoPixelSettings(for: descriptions)
            return VideoTrackDecoder(asset: asset, track: track, geometry: geometry,
                                     durationSeconds: duration, decodeSettings: settings)
        }

        func pixelBuffer(at targetSeconds: Double) -> CVPixelBuffer? {
            lock.withLock {
                let target = max(0, targetSeconds)
                if let last = lastFrame, target >= last.time {
                    return last.buffer
                }
                if let prev = previous, target >= prev.time {
                    if reachedEOF {
                        lastFrame = prev
                        return prev.buffer
                    }
                    if let nxt = next, target < nxt.time - 1e-4 {
                        return prev.buffer
                    }
                    if let nxt = next, target - nxt.time <= 1.5 {
                        advance(to: target)
                        return (previous ?? next)?.buffer
                    }
                }
                if durationSeconds > 0, target >= durationSeconds {
                    return decodeLastFrame()
                }
                seekAndAdvance(to: target)
                return (previous ?? next)?.buffer ?? decodeLastFrame()
            }
        }

        private func seekAndAdvance(to target: Double) {
            let leadStart = max(0, target - 0.15)
            openReader(from: leadStart)
            advance(to: target)
            if previous == nil && next == nil && leadStart > 0 {
                openReader(from: 0)
                advance(to: target)
            }
        }

        private func decodeLastFrame() -> CVPixelBuffer? {
            if let last = lastFrame { return last.buffer }
            let start = max(0, durationSeconds - 1.0)
            openReader(from: start)
            while let candidate = next {
                previous = candidate
                next = readSample()
            }
            if previous == nil && start > 0 {
                openReader(from: 0)
                while let candidate = next {
                    previous = candidate
                    next = readSample()
                }
            }
            reachedEOF = true
            lastFrame = previous
            return previous?.buffer
        }

        private func advance(to target: Double) {
            while let candidate = next, candidate.time <= target + 1e-4 {
                previous = candidate
                next = readSample()
            }
            if next == nil && reader?.status == .completed {
                reachedEOF = true
                if let prev = previous { lastFrame = prev }
            }
        }

        private func openReader(from startSeconds: Double) {
            reader?.cancelReading()
            reader = nil
            output = nil
            previous = nil
            next = nil
            reachedEOF = false
            guard let newReader = try? AVAssetReader(asset: asset) else { return }
            if startSeconds > 0 {
                let start = CMTime(seconds: startSeconds, preferredTimescale: TimelineEdits.timeScale)
                newReader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)
            }
            let newOutput = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
            newOutput.alwaysCopiesSampleData = false
            guard newReader.canAdd(newOutput) else { return }
            newReader.add(newOutput)
            guard newReader.startReading() else { return }
            reader = newReader
            output = newOutput
            next = readSample()
        }

        private func readSample() -> Sample? {
            guard let output else { return nil }
            while let sample = output.copyNextSampleBuffer() {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let pts = CMSampleBufferGetOutputPresentationTimeStamp(sample)
                if pts.isNumeric { return (pts.seconds, buffer) }
            }
            return nil
        }
    }
}
