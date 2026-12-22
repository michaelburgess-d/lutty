import AVFoundation
import CoreMedia

/// Decodes one side of a transition for export, forwards and one frame at a time, with the same track settings as
/// `ExportPictureReader`. It holds the two frames around the last target. Use from one queue at a time.
///
/// The frame for a target is the nearest one in the 1.6 seconds that start 0.15 seconds before it. If none is close
/// enough (a long gap between frames), it is the last frame of that window.
final class TransitionBranchSampler {
    private typealias Frame = (time: CMTime, buffer: CVPixelBuffer)

    private static let lead = 0.15
    private static let span = 1.6
    private static let maximumWindowFrames = 180
    /// A target further ahead than this belongs to another transition, so seeking beats decoding up to it.
    private static let maximumSkip = 1.0

    private let asset: AVAsset
    private let track: AVAssetTrack
    private let decodeSettings: [String: Any]
    private let frameDuration: CMTime
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// The latest frame at or before the last target, and the first one after it.
    private var previous: Frame?
    private var next: Frame?

    init(asset: AVAsset, track: AVAssetTrack, decodeSettings: [String: Any], frameDuration: CMTime) {
        self.asset = asset
        self.track = track
        self.decodeSettings = decodeSettings
        self.frameDuration = frameDuration.isNumeric && frameDuration > .zero
            ? frameDuration
            : CMTime(value: 1, timescale: 30)
    }

    deinit { reader?.cancelReading() }

    func pixelBuffer(at target: CMTime) -> CVPixelBuffer? {
        guard target.isNumeric else { return nil }
        advance(to: target)
        return streamedFrame(for: target) ?? windowFrame(for: target)
    }

    /// Stops decoding and releases the held frames. The next lookup starts again.
    func stop() {
        reader?.cancelReading()
        reader = nil
        output = nil
        previous = nil
        next = nil
    }

    private func advance(to target: CMTime) {
        let position = next ?? previous
        if reader == nil || position == nil || target < (previous ?? next)!.time
            || (target - position!.time).seconds > Self.maximumSkip {
            stop()
            (reader, output) = open(from: target, duration: .positiveInfinity)
            next = readFrame()
        }
        while let candidate = next, candidate.time <= target {
            // A repeated timestamp keeps its first frame.
            if previous.map({ candidate.time > $0.time }) ?? true { previous = candidate }
            next = readFrame()
        }
    }

    /// The nearest streamed frame, or nil unless it is certain that the target's window holds the same answer.
    private func streamedFrame(for target: CMTime) -> CVPixelBuffer? {
        let frames = [previous, next].compactMap { $0 }
        guard let best = Self.nearest(to: target, in: frames) else { return nil }
        // Frames at the very start of a window can carry a trimmed time, so they don't count here.
        let inWindow = frames.filter {
            let offset = ($0.time - target).seconds
            return offset > 0.001 - Self.lead && offset < Self.span - Self.lead - 0.05
        }
        guard best.delta < Self.lead - 0.001, best.delta <= tolerance,
              inWindow.contains(where: { $0.time <= target + frameDuration }),
              inWindow.contains(where: { $0.time >= target - frameDuration }) else { return nil }
        return best.frame.buffer
    }

    /// Decodes the target's own window.
    private func windowFrame(for target: CMTime) -> CVPixelBuffer? {
        let span = CMTime(seconds: Self.span, preferredTimescale: TimelineEdits.timeScale)
        let (reader, output) = open(from: target, duration: span)
        guard let reader, let output else { return nil }
        defer { reader.cancelReading() }
        var first: CMTime?
        var last: Frame?
        var best: (delta: Double, frame: Frame)?
        var count = 0
        while count < Self.maximumWindowFrames, let frame = Self.readFrame(from: output) {
            count += 1
            first = first ?? frame.time
            last = frame
            let delta = abs((frame.time - target).seconds)
            if delta < (best?.delta ?? .infinity) { best = (delta, frame) }
        }
        guard let first, let last, let best,
              target >= first - frameDuration,
              target <= max(first, last.time) + frameDuration else { return nil }
        return best.delta <= tolerance ? best.frame.buffer : last.buffer
    }

    private var tolerance: Double { max(0.08, frameDuration.seconds * 2.5) }

    private static func nearest(to target: CMTime, in frames: [Frame]) -> (delta: Double, frame: Frame)? {
        var best: (delta: Double, frame: Frame)?
        for frame in frames {
            let delta = abs((frame.time - target).seconds)
            if delta < (best?.delta ?? .infinity) { best = (delta, frame) }
        }
        return best
    }

    private func open(from target: CMTime, duration: CMTime) -> (AVAssetReader?, AVAssetReaderTrackOutput?) {
        let start = CMTime(seconds: max(0, target.seconds - Self.lead), preferredTimescale: TimelineEdits.timeScale)
        guard let reader = try? AVAssetReader(asset: asset) else { return (nil, nil) }
        reader.timeRange = CMTimeRange(start: start, duration: duration)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return (nil, nil) }
        reader.add(output)
        guard reader.startReading() else { return (nil, nil) }
        return (reader, output)
    }

    private func readFrame() -> Frame? {
        guard let output, let reader else { return nil }
        if let frame = Self.readFrame(from: output) { return frame }
        // Without the frames that follow, the held ones can't answer for the window.
        if reader.status == .failed { previous = nil }
        return nil
    }

    private static func readFrame(from output: AVAssetReaderTrackOutput) -> Frame? {
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            if time.isNumeric { return (time, buffer) }
        }
        return nil
    }
}
