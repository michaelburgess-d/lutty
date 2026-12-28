import CoreImage
import Foundation

/// Original media seconds and normalized top-left coordinates, before any framing edits.
public struct VideoCover: Codable, Equatable, Sendable, Identifiable {
    public enum Style: String, Codable, Sendable { case solid, blur }
    public struct Point: Codable, Equatable, Sendable {
        public var seconds: Double
        public var x, y, width, height: Double

        public init(seconds: Double, x: Double, y: Double, width: Double, height: Double) {
            self.seconds = seconds
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        var valid: Bool {
            seconds.isFinite && seconds >= 0 && x >= 0 && y >= 0 && width > 0 && height > 0
                && x + width <= 1.000000001 && y + height <= 1.000000001
        }
    }

    public var id: String
    public var start, end: Double
    public var style: Style
    public var enabled: Bool
    public var points: [Point]

    public init(id: String, start: Double, end: Double, style: Style, enabled: Bool, points: [Point]) {
        self.id = id
        self.start = start
        self.end = end
        self.style = style
        self.enabled = enabled
        self.points = points
    }

    public static func validate(_ covers: [Self]) throws {
        var ids = Set<String>()
        for cover in covers {
            guard !cover.id.isEmpty, ids.insert(cover.id).inserted,
                  cover.start >= 0, cover.end > cover.start, cover.end <= 86_400,
                  !cover.points.isEmpty, cover.points.allSatisfy(\.valid),
                  zip(cover.points, cover.points.dropFirst()).allSatisfy({ $0.seconds < $1.seconds }) else {
                throw LuttyError.message("Each cover needs a unique ID, a positive source interval and ordered boxes inside the picture.")
            }
        }
    }

    private func box(at time: Double) -> CGRect {
        var low = 0, high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].seconds <= time { low = mid + 1 } else { high = mid }
        }
        let a = points[max(0, low - 1)]
        let b = points[min(low, points.count - 1)]
        let t = b.seconds > a.seconds ? (time - a.seconds) / (b.seconds - a.seconds) : 0
        func mix(_ x: Double, _ y: Double) -> Double { x + t * (y - x) }
        return CGRect(x: mix(a.x, b.x), y: mix(a.y, b.y),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }

    package static func applying(_ covers: [Self], to image: CIImage, at time: Double) -> CIImage {
        guard !covers.isEmpty else { return image }
        var result = image
        let bounds = image.extent
        // Isolate the blur kernel. Solid pixels always win where boxes overlap.
        for style in [Style.blur, .solid] {
            for cover in covers where cover.enabled && cover.style == style
                && cover.start <= time && time < cover.end && !cover.points.isEmpty {
                let box = cover.box(at: time)
                let area = CGRect(x: bounds.minX + box.minX * bounds.width, y: bounds.maxY - box.maxY * bounds.height,
                                  width: box.width * bounds.width, height: box.height * bounds.height).integral.intersection(bounds)
                guard !area.isEmpty else { continue }
                let fill = style == .solid ? CIImage(color: .black)
                    : result.cropped(to: area).clampedToExtent().applyingGaussianBlur(sigma: max(4, bounds.height * 0.02))
                result = fill.cropped(to: area).composited(over: result)
            }
        }
        return result
    }
}
