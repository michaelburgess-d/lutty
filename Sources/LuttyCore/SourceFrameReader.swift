import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/// Streams native video in presentation order. The proxy preserves source colour differences
/// without applying a grade, a display transform, or a frame-rate conversion.
enum SourceFrameReader {
    static let width = 64
    static let height = 36

    static func read(_ source: URL, deadline: ContinuousClock.Instant, on queue: isolated MediaReaderQueue,
                     visit: (CMTime, [UInt8]) throws -> Void) async throws -> CMTime {
        try checkActive(until: deadline)
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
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

        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var proxy = [UInt8](repeating: 0, count: width * height * 4)
        var previousTime: CMTime?
        while true {
            let hasFrame = try autoreleasepool {
                try checkActive(until: deadline)
                let sample = output.copyNextSampleBuffer()
                try checkActive(until: deadline)
                guard let sample else { return false }
                let time = sample.presentationTimeStamp
                guard time.isNumeric, time.epoch == 0, time >= .zero, time < duration,
                      previousTime.map({ time > $0 }) ?? true else {
                    throw LuttyError.message("Shot detection encountered invalid or unordered video timestamps.")
                }
                guard sample.numSamples == 1, let pixels = sample.imageBuffer else {
                    throw LuttyError.message("Shot detection could not decode a source frame.")
                }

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
                proxy.withUnsafeMutableBytes { bytes in
                    context.render(scaled, toBitmap: bytes.baseAddress!, rowBytes: width * 4, bounds: bounds,
                                   format: .RGBA8, colorSpace: nil)
                }
                try visit(time, proxy)
                previousTime = time
                return true
            }
            if !hasFrame { break }
        }
        try checkActive(until: deadline)
        guard reader.status == .completed, previousTime != nil else {
            throw reader.error ?? LuttyError.message("Shot detection could not finish reading the source video.")
        }
        return duration
    }

    static func checkActive(until deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else {
            throw LuttyError.message("Shot detection timed out.")
        }
    }
}
