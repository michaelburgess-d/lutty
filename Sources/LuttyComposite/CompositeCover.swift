import Foundation
import CoreImage

/// Native seconds and top-left fractions of the original recording, before any virtual crop.
public struct CompositeCover: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Style: String, Codable, Sendable { case solid, blur }
    public struct Point: Codable, Hashable, Sendable {
        public var seconds: Double
        public var rect: CompositeRect
        public init(seconds: Double, rect: CompositeRect) {
            self.seconds = seconds
            self.rect = rect
        }
    }
    public var id: String
    public var sourceID: String
    public var start: Double
    public var end: Double
    public var style: Style = .solid
    public var enabled = true
    public var points: [Point]

    public init(sourceID: String, start: Double, end: Double, rect: CompositeRect) {
        id = UUID().uuidString
        self.sourceID = sourceID
        self.start = start
        self.end = end
        points = [Point(seconds: start, rect: rect)]
    }

    /// Hold the nearest box outside the keys, including when the editor extends the interval.
    public func rect(at seconds: Double) -> CompositeRect {
        var low = 0, high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].seconds <= seconds { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return points.first?.rect ?? .full }
        let a = points[low - 1]
        guard low < points.count else { return a.rect }
        let b = points[low]
        let t = (seconds - a.seconds) / (b.seconds - a.seconds)
        func mix(_ x: Double, _ y: Double) -> Double { x + t * (y - x) }
        return CompositeRect(x: mix(a.rect.x, b.rect.x), y: mix(a.rect.y, b.rect.y),
                             width: mix(a.rect.width, b.rect.width), height: mix(a.rect.height, b.rect.height))
    }

    public mutating func place(_ rect: CompositeRect, at seconds: Double) {
        points.removeAll { abs($0.seconds - seconds) < 0.0001 }
        points.append(.init(seconds: seconds, rect: rect))
        points.sort { $0.seconds < $1.seconds }
    }

    public static func validate(_ covers: [Self], sources: [CompositeSource]? = nil) throws {
        var ids = Set<String>()
        for cover in covers {
            guard !cover.id.isEmpty, ids.insert(cover.id).inserted, !cover.sourceID.isEmpty,
                  sources?.contains(where: { $0.id == cover.sourceID && $0.role.isVisual }) ?? true,
                  cover.start.isFinite, cover.start >= 0, cover.end.isFinite, cover.end > cover.start, cover.end <= 86_400,
                  !cover.points.isEmpty,
                  cover.points.allSatisfy({ $0.seconds.isFinite && $0.seconds >= 0 && CompositeProject.isValidNormalizedRect($0.rect) }),
                  zip(cover.points, cover.points.dropFirst()).allSatisfy({ $0.0.seconds < $0.1.seconds }) else {
                throw CompositeProjectError.validationFailed("Cover \(cover.id) needs a visual source, a positive interval and ordered boxes inside the picture.")
            }
        }
    }
}

extension CompositeProject {
    /// A recording may gain a different set of virtual sources after layout detection.
    package mutating func retainCovers(from original: Self, baseDirectory: URL?) {
        covers = original.covers.compactMap { cover in
            guard let old = original.source(forID: cover.sourceID) else { return nil }
            let path = CompositeRegions.canonicalFilePath(old.path, relativeTo: baseDirectory)
            let matches = sources.filter {
                $0.role.isVisual && CompositeRegions.canonicalFilePath($0.path, relativeTo: baseDirectory) == path
            }
            guard let target = matches.first(where: { $0.id == old.id }) ?? matches.first else { return nil }
            var copy = cover
            copy.sourceID = target.id
            return copy
        }
    }

    func covering(_ image: CIImage, source: CompositeSource, seconds: Double, baseDirectory: URL?) -> CIImage {
        guard !covers.isEmpty else { return image }
        let bounds = image.extent
        var result = image
        // Apply solid covers last. A blur samples only its own box, never adjacent hidden content.
        for style in [CompositeCover.Style.blur, .solid] {
            for cover in covers where cover.enabled && cover.style == style && cover.start <= seconds && seconds < cover.end {
                guard let owner = self.source(forID: cover.sourceID),
                      owner.path == source.path || CompositeRegions.canonicalFilePath(owner.path, relativeTo: baseDirectory)
                        == CompositeRegions.canonicalFilePath(source.path, relativeTo: baseDirectory) else { continue }
                let box = cover.rect(at: seconds)
                let area = CGRect(x: bounds.minX + box.x * bounds.width, y: bounds.maxY - (box.y + box.height) * bounds.height,
                                  width: box.width * bounds.width, height: box.height * bounds.height).integral.intersection(bounds)
                guard !area.isEmpty else { continue }
                let fill = style == .solid ? CIImage(color: CIColor.black)
                    : result.cropped(to: area).clampedToExtent().applyingGaussianBlur(sigma: max(4, bounds.height * 0.02))
                result = fill.cropped(to: area).composited(over: result)
            }
        }
        return result
    }
}
