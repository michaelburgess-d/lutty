import CoreGraphics
import Foundation
import LuttyCore
import Vision

/// A bounded, offline alternative for subjects and composition when text
/// embeddings are unavailable. Return the actual evidence with every match.
package struct FrameVisualQuery: Sendable {
    let words: Set<String>
    let close: Bool
    let wide: Bool
    let faces: Bool

    init(_ query: String) {
        let raw = Self.tokens(query)
        close = raw.contains("closeup") || raw.contains("close") || raw.contains("portrait")
        wide = raw.contains("wide") || raw.contains("establishing")
        faces = !raw.isDisjoint(with: ["face", "faces", "person", "people"])
        let ignored: Set<String> = ["the", "a", "an", "of", "with", "and", "in", "is", "at", "on",
                                    "to", "from", "by", "for", "photo", "still", "frame", "shot", "picture",
                                    "portrait", "closeup", "close", "up", "wide", "establishing",
                                    "face", "faces", "person", "people"]
        words = raw.subtracting(ignored)
    }

    private static func tokens(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    func evidence(in image: CGImage, analysis: CullAnalysis) throws -> (score: Double, reasons: [String]) {
        var components = [Double]()
        var details = [String]()
        let height = Double(analysis.faces.map(\.boundingBox.height).max() ?? 0)
        if close || faces {
            components.append(close ? min(1, height * 2.8) : (height > 0 ? 1 : 0))
            if height > 0 { details.append("face height \(Int(height * 100))%") }
        }
        if wide {
            components.append(max(0, 1 - 4 * height))
            if height < 0.15 { details.append("no large face") }
        }
        if !words.isEmpty {
            let request = VNClassifyImageRequest()
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            var scores = [String: Double]()
            for label in request.results ?? [] where label.confidence >= 0.05 {
                for term in words.intersection(Self.tokens(label.identifier)) {
                    scores[term] = max(scores[term] ?? 0, Double(label.confidence))
                }
            }
            components.append(scores.values.reduce(0, +) / Double(words.count))
            details += scores.keys.sorted()
        }
        let mean = components.isEmpty ? 0 : components.reduce(0, +) / Double(components.count)
        return (mean, details)
    }
}
