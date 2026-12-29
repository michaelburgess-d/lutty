#if os(macOS)
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import LuttyFoundation
import UniformTypeIdentifiers

public struct SpatialMovie: Codable, Equatable, Sendable {
    public var url: URL
    public let digest: String
    public let samples: Int
    public let duration: Double
}

public enum SpatialVideo {
    private static func digest(_ url: URL) throws -> String {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a local movie.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func relink(_ session: SpatialSession, to url: URL) async throws -> SpatialSession {
        guard let movie = session.movie, try digest(url) == movie.digest else {
            throw LuttyError.message("The movie does not match the original recording.")
        }
        var updated = session
        updated.movie?.url = url.standardizedFileURL
        return updated
    }

    /// Keep extracted images in the project so editing and reconstruction remain
    /// available while the source movie is offline. Never pass audio or GPS to ImageIO.
    public static func prepare(_ url: URL, project: URL, name: String, samples: Int = 90,
                               expectedDigest: String? = nil) async throws -> SpatialSession {
        guard (3...240).contains(samples) else { throw LuttyError.message("Request 3 to 240 frames.") }
        let fingerprint = try digest(url)
        guard expectedDigest == nil || fingerprint == expectedDigest else {
            throw LuttyError.message("The movie has changed since the recipe was saved.")
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("Choose a movie with a readable video track.")
        }
        let rate = try await track.load(.nominalFrameRate)
        let count = Int(min(Double(samples), max(3, (duration * Double(rate)).rounded())))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 4096, height: 4096)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let folder = try SpatialStore.newFrameDirectory(in: project)
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: folder) } }
        var frames: [URL] = []
        var times: [Double] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let seconds = duration * (Double(index) + 0.5) / Double(count)
            let time = CMTime(seconds: seconds, preferredTimescale: 60000)
            let result = try await generator.image(at: time)
            let actual = result.actualTime.seconds
            if !actual.isFinite || actual <= (times.last ?? -.infinity) { continue }
            let file = folder.appendingPathComponent(String(format: "Frame-%04d.jpg", index + 1))
            guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(destination, result.image, [kCGImageDestinationLossyCompressionQuality: 0.97] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            frames.append(file)
            times.append(actual)
        }
        guard frames.count >= 3 else { throw LuttyError.message("Choose a movie with at least three frames.") }
        var session = try await SpatialAnalysis.prepare(frames, name: name)
        session.movie = SpatialMovie(url: url.standardizedFileURL, digest: fingerprint, samples: samples, duration: duration)
        let scores = session.views.compactMap(\.sharpness).sorted()
        let threshold = scores.isEmpty ? 0 : max(2, scores[scores.count / 2] * 0.25)
        for i in session.views.indices {
            session.views[i].metadata["Movie time (seconds)"] = String(format: "%.6f", times[i])
            if let score = session.views[i].sharpness, score < threshold {
                session.views[i].included = false
                session.views[i].reason = "Possible blur or low texture"
            }
        }
        if session.inputs.count < 3 { session.warnings.append("Too few distinct sharp frames. Review exclusions or choose a slower pass.") }
        try Task.checkCancellation()
        keep = true
        return session
    }
}
#endif
