import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyFoundation
import os
import VideoToolbox

/// A constant-quality probe that measures how hard a clip is to compress, so target-size
/// planning can give busy footage more bits per pixel and simple footage fewer.
///
/// Three short windows (20%, 50% and 80% through the clip) are scaled to a 480-pixel long edge
/// and encoded once at a fixed constant quality. Their keyframe and inter-frame sizes are
/// combined for a 30-frame GOP and compared with the same measurement for typical footage.
public enum ContentComplexity {
    /// Probe frames per window, and windows per clip.
    static let windowFrames = 6
    static let windowPositions: [Double] = [0.2, 0.5, 0.8]
    static let probeLongEdge: CGFloat = 480
    static let quality: Double = 0.55
    static let probeBudget: Duration = .seconds(5)
    /// Typical-footage bits per pixel at `quality` and `probeLongEdge` for a 30-frame GOP, keyed by
    /// HEVC. The geometric mean of two real Rec.709 samples measured on Apple silicon (December 2026):
    /// Lavender-Rec709 0.241 (H.264) / 0.177 (HEVC) and Pacific-Arena-Cove 0.135 / 0.088. The flat
    /// S-Log3 Lavender measured 0.083 / 0.051 and the synthetic chart 0.008 / 0.006.
    static let referenceBitsPerPixel: [Bool: Double] = [false: 0.18, true: 0.125]
    public static let range: ClosedRange<Double> = 0.5...2.5

    // The export has finished building the asset before borrowing it to the read-only probe.
    // The worker creates and owns its own AVAssetReader and AVAssetWriter.
    private struct ProbeSource: @unchecked Sendable {
        let asset: AVAsset
    }

    private struct Key: Hashable, Sendable {
        let path: String
        let modified: Date?
        let size: Int?
        let timeline: String
        let efficient: Bool
    }

    private struct ComplexityCacheState: Sendable {
        static let capacity = 32
        var values: [Key: Double] = [:]
        var order: [Key] = []

        subscript(key: Key) -> Double? {
            values[key]
        }

        mutating func insert(_ value: Double, for key: Key) {
            if values[key] != nil {
                values[key] = value
                if let index = order.firstIndex(of: key) {
                    order.remove(at: index)
                    order.append(key)
                }
                return
            }
            values[key] = value
            order.append(key)
            while values.count > Self.capacity, !order.isEmpty {
                let oldest = order.removeFirst()
                values.removeValue(forKey: oldest)
            }
        }
    }

    private static let cache = OSAllocatedUnfairLock(initialState: ComplexityCacheState())
    private static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh.rawValue, .cacheIntermediates: false])

    /// The complexity multiplier for a clip, 1 for typical footage, or nil when the encoder cannot
    /// run a constant-quality probe (for example on a Mac without hardware constant-quality support).
    static func multiplier(source: URL, timeline: TimelineEdits, asset: AVAsset,
                           efficientCodec: Bool) async -> Double? {
        let values = try? source.mediaFile.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = Key(path: source.standardizedFileURL.path, modified: values?.contentModificationDate,
                      size: values?.fileSize, timeline: String(describing: timeline), efficient: efficientCodec)
        if let cached = cache.withLock({ $0[key] }) { return cached }
        let probe = ProbeSource(asset: asset)
        let bits = try? await withProbeStaging { output in
            await withinDeadline(probeBudget) {
                try? await measure(probe.asset, efficientCodec: efficientCodec, output: output)
            }
        }
        guard let bitsPerPixel = bits, let reference = referenceBitsPerPixel[efficientCodec] else { return nil }
        let value = min(range.upperBound, max(range.lowerBound, bitsPerPixel / reference))
        cache.withLock { cache in
            cache.insert(value, for: key)
        }
        return value
    }

    // A structured task group would wait for its cancelled child even if a codec call never returned.
    // The caller cleans the disposable staging while the worker unwinds its own reader and writer.
    static func withinDeadline(_ budget: Duration,
                               operation: @escaping @Sendable () async -> Double?) async -> Double? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: budget)
        let (results, continuation) = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task.detached(priority: .utility) {
            defer { continuation.finish() }
            guard !Task.isCancelled, clock.now < deadline,
                  let result = await operation(), clock.now < deadline else { return }
            continuation.yield(result)
        }
        let timer = Task {
            try await clock.sleep(until: deadline)
            continuation.finish()
        }
        defer {
            continuation.finish()
            worker.cancel()
            timer.cancel()
        }
        var iterator = results.makeAsyncIterator()
        let result = await iterator.next()
        return Task.isCancelled ? nil : result
    }

    static func withProbeStaging(in root: URL = FileManager.default.temporaryDirectory,
                                 _ operation: (URL) async throws -> Double?) async throws -> Double? {
        try Task.checkCancellation()
        let directory = root.appending(path: "lutty-complexity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory.appending(path: "probe.mp4"))
    }

    /// Estimated bits per pixel for a 30-frame GOP at the probe quality and size.
    static func measure(_ asset: AVAsset, efficientCodec: Bool) async throws -> Double? {
        try await withProbeStaging { output in
            try await measure(asset, efficientCodec: efficientCodec, output: output)
        }
    }

    static func measure(_ asset: AVAsset, efficientCodec: Bool, output: URL) async throws -> Double? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (natural, transform, nominal, timeRange) = try await track.load(.naturalSize, .preferredTransform,
                                                                            .nominalFrameRate, .timeRange)
        let oriented = CGRect(origin: .zero, size: natural).applying(transform).standardized
        guard oriented.width > 0, oriented.height > 0, timeRange.duration.seconds > 0 else { return nil }
        let orientation = VideoFrameGeometry(naturalSize: natural, orientation: transform).orientation
        let scale = min(1, probeLongEdge / max(oriented.width, oriented.height))
        let width = max(16, Int(oriented.width * scale) / 2 * 2)
        let height = max(16, Int(oriented.height * scale) / 2 * 2)
        let fps = nominal.isFinite && nominal > 0 ? Double(nominal) : 30
        let settings = try await GradeEngine.videoPixelSettings(for: track)

        try Task.checkCancellation()
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.directoryForTemporaryFiles = output.deletingLastPathComponent()
        let compression: [String: Any] = [
            AVVideoQualityKey: quality,
            AVVideoMaxKeyFrameIntervalKey: windowFrames,
            AVVideoAllowFrameReorderingKey: false,
        ]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: efficientCodec ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else { return nil }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }

        let frameDuration = CMTime(value: 1000, timescale: CMTimeScale(max(1, (fps * 1000).rounded())))
        var index = 0
        for position in windowPositions {
            try Task.checkCancellation()
            let start = timeRange.start.seconds + timeRange.duration.seconds * position
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                           duration: .positiveInfinity)
            let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            trackOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(trackOutput) else { return nil }
            reader.add(trackOutput)
            guard reader.startReading() else { return nil }
            defer { reader.cancelReading() }
            var read = 0
            while read < windowFrames {
                try Task.checkCancellation()
                guard let sample = trackOutput.copyNextSampleBuffer() else { break }
                guard let pixels = sample.imageBuffer else { continue }
                read += 1
                let image = CIImage(cvPixelBuffer: pixels).transformed(by: orientation)
                let extent = image.extent
                let placed = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                    .clampedToExtent()
                    .applyingFilter("CILanczosScaleTransform", parameters: [
                        "inputScale": Double(height) / Double(extent.height),
                        "inputAspectRatio": (Double(width) / Double(extent.width)) / (Double(height) / Double(extent.height)),
                    ])
                    .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
                var buffer: CVPixelBuffer?
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { return nil }
                    try await Task.sleep(for: .milliseconds(2))
                }
                try Task.checkCancellation()
                guard let pool = adaptor.pixelBufferPool,
                      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                      let buffer else { return nil }
                Self.context.render(placed, to: buffer)
                guard adaptor.append(buffer, withPresentationTime: CMTimeMultiply(frameDuration, multiplier: Int32(index))) else {
                    return nil
                }
                index += 1
            }
        }
        guard index > 0 else { return nil }
        try Task.checkCancellation()
        input.markAsFinished()
        try await waitForWriterCompletion { completion in
            writer.finishWriting(completionHandler: completion)
        }
        guard writer.status == .completed else { return nil }
        return try await gopBitsPerPixel(output, pixels: Double(width * height))
    }

    // Cancellation must release the worker even if AVFoundation never calls the completion handler.
    static func waitForWriterCompletion(_ start: (@escaping @Sendable () -> Void) -> Void) async throws {
        try Task.checkCancellation()
        let (finished, continuation) = AsyncStream<Void>.makeStream()
        start { continuation.finish() }
        var iterator = finished.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }

    /// Combines keyframe and inter-frame sizes as a 30-frame GOP would.
    private static func gopBitsPerPixel(_ url: URL, pixels: Double) async throws -> Double? {
        let asset = AVURLAsset(url: url.mediaFile)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        var keyBytes: [Int] = []
        var interBytes: [Int] = []
        while true {
            try Task.checkCancellation()
            guard let sample = output.copyNextSampleBuffer() else { break }
            let size = CMSampleBufferGetTotalSampleSize(sample)
            guard size > 0 else { continue }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            if notSync { interBytes.append(size) } else { keyBytes.append(size) }
        }
        return gopBitsPerPixel(keyBytes: keyBytes, interBytes: interBytes, pixels: pixels)
    }

    static func gopBitsPerPixel(keyBytes: [Int], interBytes: [Int], pixels: Double, gop: Double = 30) -> Double? {
        guard !keyBytes.isEmpty, pixels > 0 else { return nil }
        let key = Double(keyBytes.reduce(0, +)) / Double(keyBytes.count)
        // A window of only keyframes still yields an estimate: treat inter frames as a quarter of a keyframe.
        let inter = interBytes.isEmpty ? key / 4 : Double(interBytes.reduce(0, +)) / Double(interBytes.count)
        return (key + inter * (gop - 1)) / gop * 8 / pixels
    }
}
