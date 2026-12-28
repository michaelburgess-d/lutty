@preconcurrency import AVFoundation
import Foundation
import LuttyCore
@preconcurrency import Vision

extension CompositeCover {
    /// Track forward from a correction. A failed observation ends the track and holds the last
    /// known box. The caller shows that time for review instead of guessing where to resume.
    public func tracked(url: URL, from seconds: Double) async throws -> (cover: Self, reviewFrom: Double?) {
        try Self.validate([self])
        guard seconds >= start, seconds < end else {
            throw CompositeProjectError.validationFailed("Start tracking inside the cover interval.")
        }
        let generator = Self.generator(url)
        let handler = VNSequenceRequestHandler()
        let seed = rect(at: seconds)
        var observation = VNDetectedObjectObservation(boundingBox: CGRect(
            x: seed.x, y: 1 - seed.y - seed.height, width: seed.width, height: seed.height))
        var copy = self
        copy.points.removeAll { $0.seconds >= seconds }
        copy.points.append(.init(seconds: seconds, rect: seed))
        var time = seconds
        while time < end {
            try Task.checkCancellation()
            let image: CGImage
            do {
                image = try await generator.image(at: TimelineEdits.roundedTime(time)).image
            } catch {
                try Task.checkCancellation()
                if time == seconds { throw error }
                return (copy, time)
            }
            let request = VNTrackObjectRequest(detectedObjectObservation: observation)
            request.trackingLevel = .accurate
            do {
                try handler.perform([request], on: image, orientation: .up)
            } catch {
                return (copy, time)
            }
            guard let next = request.results?.first as? VNDetectedObjectObservation, next.confidence >= 0.55 else {
                return (copy, time)
            }
            let box = next.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isEmpty else { return (copy, time) }
            observation = next
            if time > seconds {
                copy.points.append(.init(seconds: time, rect: CompositeRect(
                    x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)))
            }
            time += 1.0 / 8
        }
        return (copy, nil)
    }

    public static func generator(_ url: URL) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 24)
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }
}
