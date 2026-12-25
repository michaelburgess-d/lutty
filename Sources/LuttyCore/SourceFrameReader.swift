import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import LuttyFoundation

/// Streams native video in presentation order. The proxy preserves source colour differences
/// without applying a grade, a display transform, or a frame-rate conversion.
enum SourceFrameReader {
    static let width = 64
    static let height = 36

    static func read(_ source: URL, deadline: SuspendingClock.Instant, on queue: isolated MediaReaderQueue,
                     visit: (CMTime, [UInt8]) throws -> Void) async throws -> CMTime {
        try checkActive(until: deadline)
        let asset = AVURLAsset(url: source.mediaFile, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("Shot detection requires a native video track.")
        }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.epoch == 0, duration > .zero else {
            throw LuttyError.message("Shot detection requires a finite video duration.")
        }

        let settings = try await GradeEngine.videoPixelSettings(for: track)
        try checkActive(until: deadline)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw LuttyError.message("Could not configure the native shot detection reader.")
        }
        reader.add(output)
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start the native shot detection reader.")
        }

        let frames = FrameSource(reader: reader, output: output, duration: duration, deadline: deadline)
        // Core Image spends most of a small Lanczos render encoding on the calling thread, one thread per context.
        let contexts = (0..<framesInFlight).map { _ in
            CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        }
        try await withOrderedAnalysis(limit: framesInFlight) {
            try await frames.next(on: queue)
        } analyse: { frame in
            try (frame.time, proxy(of: frame.pixels, using: contexts[frame.index % framesInFlight]))
        } consume: { time, proxy in
            try checkActive(until: deadline)
            try visit(time, proxy)
            return true
        }
        try checkActive(until: deadline)
        guard reader.status == .completed, frames.previousTime != nil else {
            throw reader.error ?? LuttyError.message("Shot detection could not finish reading the source video.")
        }
        return duration
    }

    private static let framesInFlight = 4

    private struct Frame: @unchecked Sendable {
        let index: Int
        let time: CMTime
        let pixels: CVPixelBuffer
    }

    /// Decodes and validates frames in order. `next` runs only on the reader queue, one call at a time.
    private final class FrameSource: @unchecked Sendable {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let duration: CMTime
        private let deadline: SuspendingClock.Instant
        private var index = 0
        private(set) var previousTime: CMTime?

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, duration: CMTime,
             deadline: SuspendingClock.Instant) {
            self.reader = reader
            self.output = output
            self.duration = duration
            self.deadline = deadline
        }

        func next(on queue: isolated MediaReaderQueue) throws -> Frame? {
            try autoreleasepool {
                try SourceFrameReader.checkActive(until: deadline)
                let sample = output.copyNextSampleBuffer()
                try SourceFrameReader.checkActive(until: deadline)
                guard let sample else { return nil }
                let time = sample.presentationTimeStamp
                guard time.isNumeric, time.epoch == 0, time >= .zero, time < duration,
                      previousTime.map({ time > $0 }) ?? true else {
                    throw LuttyError.message("Shot detection encountered invalid or unordered video timestamps.")
                }
                guard sample.numSamples == 1, let pixels = sample.imageBuffer else {
                    throw LuttyError.message("Shot detection could not decode a source frame.")
                }
                previousTime = time
                defer { index += 1 }
                return Frame(index: index, time: time, pixels: pixels)
            }
        }
    }

    private static func proxy(of pixels: CVPixelBuffer, using context: CIContext) throws -> [UInt8] {
        try autoreleasepool {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let image = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: NSNull()])
            let extent = image.extent
            guard extent.width.isFinite, extent.height.isFinite, extent.width >= 1, extent.height >= 1 else {
                throw LuttyError.message("Shot detection encountered invalid source frame dimensions.")
            }
            let scale = bounds.height / extent.height
            let scaled = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [
                    kCIInputScaleKey: scale,
                    kCIInputAspectRatioKey: bounds.width / extent.width / scale,
                ])
                .cropped(to: bounds)
            var proxy = [UInt8](repeating: 0, count: width * height * 4)
            proxy.withUnsafeMutableBytes { bytes in
                context.render(scaled, toBitmap: bytes.baseAddress!, rowBytes: width * 4, bounds: bounds,
                               format: .RGBA8, colorSpace: nil)
            }
            return proxy
        }
    }

    static func checkActive(until deadline: SuspendingClock.Instant) throws {
        try Task.checkCancellation()
        guard SuspendingClock.now < deadline else {
            throw LuttyError.message("Shot detection timed out.")
        }
    }
}
