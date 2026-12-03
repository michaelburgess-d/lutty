import AVFoundation
import CoreImage
import Foundation

public actor VideoFrameTimeline {
    public let duration: Double
    public let fps: Double
    let preparedSource: URL
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let range: CMTimeRange
    private let edits: [CMTimeMapping]

    private init(source: URL) async throws {
        let prepared = try await MediaFormats.prepareVideo(source)
        let asset = AVURLAsset(url: prepared, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration).seconds
        let (nominalRate, range, segments) = try await track.load(.nominalFrameRate, .timeRange, .segments)
        guard duration.isFinite, duration > 0, range.isValid, !range.isEmpty,
              range.start.isNumeric, range.end.isNumeric else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        self.asset = asset
        self.preparedSource = prepared
        self.track = track
        self.range = range
        self.edits = segments.filter { !$0.isEmpty }.map(\.timeMapping)
        self.duration = duration
        self.fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
    }

    public static func load(from source: URL) async throws -> VideoFrameTimeline {
        try await VideoFrameTimeline(source: source)
    }

    /// Steps from the sample displayed at the supplied time, pinning at the first or last frame.
    /// Tracks without sample cursors use the nominal frame interval.
    public func steppedTime(from seconds: Double, by frames: Int) throws -> Double {
        try steppedTimestamp(from: seconds, by: frames).seconds
    }

    public func steppedTimestamp(from seconds: Double, by frames: Int) throws -> CMTime {
        try sampleTime(from: seconds, by: frames)
    }

    public func nearestCut(to editedTime: Double, edits: TimelineEdits, sourceDuration: Double) throws -> Double? {
        guard let sourceTime = edits.sourceTime(at: editedTime, sourceDuration: sourceDuration) else { return nil }
        let earlier = try steppedTime(from: sourceTime, by: 0)
        let later = try steppedTime(from: sourceTime, by: 1)
        let sample = abs(earlier - sourceTime) <= abs(later - sourceTime) ? earlier : later
        return edits.editedTime(forSourceTime: sample, sourceDuration: sourceDuration)
    }

    public func frame(at seconds: Double, input: InputProfile, longEdge: Int = .max) async throws -> VideoPreviewFrame {
        let time = try sampleTime(from: seconds, by: 0)
        return try await decodeFrame(at: time, input: input, longEdge: longEdge)
    }

    fileprivate func sampleTime(from seconds: Double, by frames: Int) throws -> CMTime {
        guard seconds.isFinite else { throw LuttyError.message("Video time must be finite.") }
        let first = range.start.seconds
        let end = range.end.seconds
        let target = min(max(seconds, first), end)
        // Round toward the next tick so a Double converted from a sample time stays on that sample.
        let time = CMTime(seconds: target, preferredTimescale: 1_000_000_000) + CMTime(value: 1, timescale: 1_000_000_000)
        if let exact = sampleInEdits(at: time, by: frames) { return exact }

        let last = max(first, end - 1 / fps)
        let stepped = min(max(target + Double(frames) / fps, first), last)
        return CMTime(seconds: stepped, preferredTimescale: 1_000_000_000)
    }

    private func sampleInEdits(at time: CMTime, by frames: Int) -> CMTime? {
        guard !edits.isEmpty else { return nil }
        // AVSampleCursor reads the media timeline. Edit lists move those samples onto the
        // asset timeline used by the player and image generator, including B-frame offsets.
        var index = edits.lastIndex { $0.target.start <= time } ?? 0
        var edit = edits[index]
        let clamped = min(max(time, edit.target.start), edit.target.end)
        let mediaTime = CMTimeMapTimeFromRangeToRange(clamped, fromRange: edit.target, toRange: edit.source)
        guard var cursor = cursor(at: mediaTime, in: edit.source) else { return nil }

        if edits.count == 1 {
            _ = cursor.stepInPresentationOrder(byCount: Int64(frames))
            var sample = cursor.presentationTimeStamp
            if !edit.source.containsTime(sample) {
                let edge = min(max(sample, edit.source.start), edit.source.end)
                guard let bounded = self.cursor(at: edge, in: edit.source) else { return nil }
                sample = bounded.presentationTimeStamp
            }
            return CMTimeMapTimeFromRangeToRange(sample, fromRange: edit.source, toRange: edit.target)
        }

        let direction = frames < 0 ? -1 : 1
        var previous = cursor.presentationTimeStamp
        for _ in 0..<frames.magnitude {
            if cursor.stepInPresentationOrder(byCount: Int64(direction)) == 0 ||
                !edit.source.containsTime(cursor.presentationTimeStamp) {
                let adjacent = index + direction
                guard edits.indices.contains(adjacent) else { break }
                index = adjacent
                edit = edits[index]
                let edge = direction > 0 ? edit.source.start : edit.source.end
                guard let next = self.cursor(at: edge, in: edit.source) else { return nil }
                cursor = next
            }
            previous = cursor.presentationTimeStamp
        }
        return CMTimeMapTimeFromRangeToRange(previous, fromRange: edit.source, toRange: edit.target)
    }

    private func cursor(at time: CMTime, in range: CMTimeRange) -> AVSampleCursor? {
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: time) else { return nil }
        if cursor.presentationTimeStamp < range.start {
            _ = cursor.stepInPresentationOrder(byCount: 1)
        } else if cursor.presentationTimeStamp >= range.end {
            _ = cursor.stepInPresentationOrder(byCount: -1)
        }
        return range.containsTime(cursor.presentationTimeStamp) ? cursor : nil
    }

    fileprivate func decodeFrame(at time: CMTime, input: InputProfile, longEdge: Int) async throws
        -> VideoPreviewFrame {
        let transform = try await track.load(.preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: GradeEngine.videoPixelSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        try Task.checkCancellation()
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start video decoding.")
        }
        defer { reader.cancelReading() }
        guard let sample = output.copyNextSampleBuffer(), let pixels = sample.imageBuffer,
              sample.presentationTimeStamp.isNumeric else {
            throw reader.error ?? LuttyError.message("Could not decode the requested frame.")
        }
        try Task.checkCancellation()
        let image = Self.engine.videoFrame(pixels, orientation: transform, input: input)
        return VideoPreviewFrame(image: PreviewMedia.scaled(image, longEdge: longEdge),
                                 time: sample.presentationTimeStamp.seconds)
    }

    private static let engine = GradeEngine()
}

public struct VideoPreviewFrame: Sendable {
    public let image: CIImage
    public let time: Double
}

public actor VideoScrubber {
    public enum Precision: Sendable {
        case exact
        case precise
        case fast
    }

    private let source: URL
    private let longEdge: Int
    private let input: InputProfile?
    private var timeline: VideoFrameTimeline?
    private var generators: [Precision: AVAssetImageGenerator] = [:]

    public init(source: URL, longEdge: Int = 2048, input: InputProfile? = nil) {
        self.source = source
        self.longEdge = longEdge
        self.input = input
    }

    /// Returns the decoded frame's presentation time alongside its preview pixels.
    public func frame(at seconds: Double, precision: Precision = .precise) async throws -> VideoPreviewFrame {
        guard longEdge > 0 else { throw LuttyError.message("Preview size must be positive.") }
        guard seconds.isFinite else { throw LuttyError.message("Video time must be finite.") }
        let timeline: VideoFrameTimeline
        if let loaded = self.timeline {
            timeline = loaded
        } else {
            timeline = try await VideoFrameTimeline.load(from: source)
            self.timeline = timeline
        }
        let target = try await timeline.sampleTime(from: seconds, by: 0)
        // Use the generator to pick frames for display previews. For camera log, keep the
        // original YCbCr-to-RGB path so Apple's display conversion cannot change the LUT input.
        if let input, input != .display {
            return try await timeline.decodeFrame(at: target, input: input, longEdge: longEdge)
        }
        let generator = generator(for: precision, fps: timeline.fps, source: timeline.preparedSource)
        try Task.checkCancellation()
        let frame = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<VideoPreviewFrame, Error>) in
            generator.generateCGImageAsynchronously(for: target) { image, time, error in
                guard let image, time.isNumeric else {
                    continuation.resume(throwing: error ?? LuttyError.message("Video frame is unavailable."))
                    return
                }
                continuation.resume(returning: VideoPreviewFrame(image: CIImage(cgImage: image), time: time.seconds))
            }
        }
        try Task.checkCancellation()
        return VideoPreviewFrame(image: PreviewMedia.scaled(frame.image, longEdge: longEdge), time: frame.time)
    }

    private func generator(for precision: Precision, fps: Double, source: URL) -> AVAssetImageGenerator {
        if let generator = generators[precision] { return generator }
        let asset = AVURLAsset(url: source)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Let Core Image finish very small thumbnails so AVFoundation cannot round an axis to zero.
        let decodeEdge = max(16, longEdge)
        generator.maximumSize = CGSize(width: decodeEdge, height: decodeEdge)
        let tolerance: Double
        switch precision {
        case .exact: tolerance = 0
        case .precise: tolerance = 0.5 / fps
        case .fast: tolerance = 0.25
        }
        let time = CMTime(seconds: tolerance, preferredTimescale: 60_000)
        generator.requestedTimeToleranceBefore = time
        generator.requestedTimeToleranceAfter = time
        generators[precision] = generator
        return generator
    }
}
