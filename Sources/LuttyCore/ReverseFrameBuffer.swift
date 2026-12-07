import AVFoundation
import CoreVideo
import Dispatch
import Foundation

/// Reverse playback for items AVPlayer cannot play backwards. Each call decodes one window of
/// the timeline forwards with `AVAssetReader`, which starts from the sync sample before the window,
/// and returns the window newest first. A long-GOP clip therefore costs about one GOP decode per
/// window instead of one seek per displayed frame.
///
/// Memory is bounded: a window keeps at most `frameLimit` frames and `byteLimit` bytes, dropping
/// its oldest frames first. The next window then ends at the oldest kept frame, so no frame is
/// skipped or repeated, and the window length shrinks to fit the limits.
public actor ReverseFrameBuffer {
    public struct Frame: @unchecked Sendable {
        public let time: CMTime
        public let pixels: CVPixelBuffer
    }

    public struct Window: Sendable {
        /// Newest first, all earlier than the requested end.
        public let frames: [Frame]
        /// Where the next earlier window should end, or nil at the start of the timeline.
        public let nextEnd: CMTime?
        public let bytes: Int
    }

    public static let defaultByteLimit = 96 << 20
    public static let defaultFrameLimit = 90

    public let byteLimit: Int
    public let frameLimit: Int
    private let asset: AVAsset
    private let track: AVAssetTrack
    private let start: CMTime
    private let pixelSettings: [String: NSNumber]
    private var windowDuration: CMTime
    private let minimumWindow: CMTime
    private let readerQueue = DispatchSerialQueue(label: "lutty.reader.reverse", qos: .userInitiated)

    public nonisolated var unownedExecutor: UnownedSerialExecutor { readerQueue.asUnownedSerialExecutor() }

    /// Build a reader-owned asset from the same prepared media and edits as the player.
    public static func open(_ url: URL, timeline: TimelineEdits,
                            pixelSettings: sending [String: NSNumber]) async throws -> ReverseFrameBuffer {
        let asset = try await timeline.asset(from: url)
        return try await ReverseFrameBuffer(asset: asset, pixelSettings: pixelSettings)
    }

    /// `asset` is the player item's asset, including timeline edits, so frame times are timeline times.
    public init(asset: AVAsset, pixelSettings: sending [String: NSNumber], window: CMTime = CMTime(value: 1, timescale: 1),
                byteLimit: Int = defaultByteLimit, frameLimit: Int = defaultFrameLimit) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let (range, rate) = try await track.load(.timeRange, .nominalFrameRate)
        self.asset = asset
        self.track = track
        self.start = range.start.isNumeric ? range.start : .zero
        self.pixelSettings = pixelSettings
        self.byteLimit = max(1, byteLimit)
        self.frameLimit = max(1, frameLimit)
        let fps = rate.isFinite && rate > 0 ? Double(rate) : 30
        self.minimumWindow = CMTime(seconds: 2 / fps, preferredTimescale: 600)
        self.windowDuration = window.isNumeric && window > .zero ? window : CMTime(value: 1, timescale: 1)
    }

    /// Decodes the frames shown before `end`, newest first.
    public func window(endingAt end: CMTime) throws -> Window {
        guard end.isNumeric, end > start else { return Window(frames: [], nextEnd: nil, bytes: 0) }
        let windowStart = max(start, end - windowDuration)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pixelSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up reverse decoding.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: windowStart, end: end)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start reverse decoding.")
        }
        defer { reader.cancelReading() }

        // The ring drops its oldest frame, which is the first one unless the reader returned
        // frames out of presentation order.
        var kept: [Frame] = []
        var sizes: [Int] = []
        var bytes = 0
        var decoded = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let time = sample.presentationTimeStamp
            guard time.isNumeric, time >= windowStart, time < end, let pixels = sample.imageBuffer else { continue }
            decoded += 1
            let size = Self.byteCount(pixels)
            kept.append(Frame(time: time, pixels: pixels))
            sizes.append(size)
            bytes += size
            while kept.count > 1, kept.count > frameLimit || bytes > byteLimit {
                let oldest = kept.indices.min { kept[$0].time < kept[$1].time } ?? 0
                kept.remove(at: oldest)
                bytes -= sizes.remove(at: oldest)
            }
        }
        if reader.status == .failed { throw reader.error ?? LuttyError.message("Reverse decoding failed.") }
        kept.sort { $0.time < $1.time }

        let truncated = kept.count < decoded
        if truncated, decoded > 0 {
            // Shrink so the next window fits the limits without decoding frames it would drop.
            let fraction = Double(kept.count) / Double(decoded)
            let shorter = CMTime(seconds: windowDuration.seconds * max(0.1, fraction), preferredTimescale: 600)
            windowDuration = max(minimumWindow, shorter)
        }
        let earliest = truncated ? kept.first?.time ?? windowStart : windowStart
        let nextEnd: CMTime? = earliest > start ? earliest : nil
        return Window(frames: kept.reversed(), nextEnd: nextEnd, bytes: bytes)
    }

    static func byteCount(_ pixels: CVPixelBuffer) -> Int {
        let planes = CVPixelBufferGetPlaneCount(pixels)
        guard planes > 0 else { return CVPixelBufferGetBytesPerRow(pixels) * CVPixelBufferGetHeight(pixels) }
        return (0..<planes).reduce(0) {
            $0 + CVPixelBufferGetBytesPerRowOfPlane(pixels, $1) * CVPixelBufferGetHeightOfPlane(pixels, $1)
        }
    }
}
