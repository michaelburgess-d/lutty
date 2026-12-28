import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Read-only motion access. Keep the track's clock (including a nonzero first sample)
/// and return the actual decoded presentation time with every extracted still.
public struct MovingPhoto: Sendable {
    public let url: URL
    public let start: CMTime
    public let duration: CMTime
    public let hasAudio: Bool
    public let nominalRate: Float

    public init(movie: URL) async throws {
        let asset = AVURLAsset(url: movie)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw CameraError.card("No video track. Use the original still.")
        }
        let range = try await video.load(.timeRange)
        guard range.start.isNumeric, range.duration.isNumeric, range.duration.seconds > 0 else {
            throw CameraError.card("The motion has no usable timing.")
        }
        url = movie
        start = range.start
        duration = range.duration
        nominalRate = try await video.load(.nominalFrameRate)
        hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
    }

    public func key(at seconds: Double) async throws -> (png: Data, time: CMTime) {
        guard seconds.isFinite, seconds >= 0, seconds < duration.seconds else {
            throw CameraError.card("Choose a time from zero to before \(duration.seconds) seconds.")
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let target = start + CMTime(seconds: seconds, preferredTimescale: max(60_000, duration.timescale))
        let frame = try await generator.image(at: target)
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CameraError.card("Could not create the key photo.")
        }
        CGImageDestinationAddImage(output, frame.image, nil)
        guard CGImageDestinationFinalize(output) else { throw CameraError.card("Could not save the key photo.") }
        return (data as Data, frame.actualTime)
    }

    public static func preview(_ url: URL) async throws -> Data {
        try await offThread { try CardPreview.screen(photo: url) }
    }

    /// The Sony clock sometimes ties at whole seconds. Use a declared preview cadence
    /// only for those ties. Keep measured gaps visible instead of silently closing them.
    public static func intervals(_ times: [UInt64]) -> [Double] {
        zip(times, times.dropFirst()).map { a, b in b > a ? Double(b - a) / 1000 : 0.125 }
    }
}
