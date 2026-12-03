import CoreGraphics

public enum CropGeometry {
    public static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    public struct Edges: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let left = Self(rawValue: 1)
        public static let right = Self(rawValue: 2)
        public static let bottom = Self(rawValue: 4)
        public static let top = Self(rawValue: 8)
    }

    public static func isValid(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite) &&
            rect.size.width > 0 && rect.size.height > 0 && full.contains(rect)
    }

    public static func adjust(_ rect: CGRect, edges: Edges, delta: CGSize, minimum: CGSize,
                              lockAspect: Bool = false) -> CGRect {
        if edges.isEmpty {
            return CGRect(x: clamp(rect.minX + delta.width, 0, 1 - rect.width),
                          y: clamp(rect.minY + delta.height, 0, 1 - rect.height),
                          width: rect.width, height: rect.height)
        }
        if lockAspect {
            return adjustProportionally(rect, edges: edges, delta: delta, minimum: minimum)
        }
        let width = min(rect.width, minimum.width)
        let height = min(rect.height, minimum.height)
        let left = edges.contains(.left) ? clamp(rect.minX + delta.width, 0, rect.maxX - width) : rect.minX
        let right = edges.contains(.right) ? clamp(rect.maxX + delta.width, rect.minX + width, 1) : rect.maxX
        let bottom = edges.contains(.bottom) ? clamp(rect.minY + delta.height, 0, rect.maxY - height) : rect.minY
        let top = edges.contains(.top) ? clamp(rect.maxY + delta.height, rect.minY + height, 1) : rect.maxY
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    private static func adjustProportionally(_ rect: CGRect, edges: Edges, delta: CGSize, minimum: CGSize) -> CGRect {
        let horizontal = edges.contains(.left) || edges.contains(.right)
        let vertical = edges.contains(.bottom) || edges.contains(.top)
        let dx = (edges.contains(.left) ? -delta.width : delta.width) / rect.width
        let dy = (edges.contains(.bottom) ? -delta.height : delta.height) / rect.height
        let change: Double
        if horizontal && vertical { change = abs(dx) > abs(dy) ? dx : dy }
        else { change = horizontal ? dx : dy }
        let xAnchor = edges.contains(.left) ? rect.maxX : edges.contains(.right) ? rect.minX : rect.midX
        let yAnchor = edges.contains(.bottom) ? rect.maxY : edges.contains(.top) ? rect.minY : rect.midY
        let spaceX = horizontal
            ? (edges.contains(.left) ? xAnchor : 1 - xAnchor)
            : 2 * min(xAnchor, 1 - xAnchor)
        let spaceY = vertical
            ? (edges.contains(.bottom) ? yAnchor : 1 - yAnchor)
            : 2 * min(yAnchor, 1 - yAnchor)
        let minScale = min(1, max(minimum.width / rect.width, minimum.height / rect.height))
        let maxScale = min(spaceX / rect.width, spaceY / rect.height)
        let scale = clamp(1 + change, minScale, maxScale)
        let width = rect.width * scale
        let height = rect.height * scale
        let x = edges.contains(.left) ? xAnchor - width : edges.contains(.right) ? xAnchor : xAnchor - width / 2
        let y = edges.contains(.bottom) ? yAnchor - height : edges.contains(.top) ? yAnchor : yAnchor - height / 2
        return CGRect(x: clamp(x, 0, 1 - width), y: clamp(y, 0, 1 - height), width: min(1, width), height: min(1, height))
    }

    static func pixels(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let left = min(bounds.maxX - 1, bounds.minX + (rect.minX * bounds.width).rounded())
        let bottom = min(bounds.maxY - 1, bounds.minY + (rect.minY * bounds.height).rounded())
        let right = min(bounds.maxX, max(left + 1, bounds.minX + (rect.maxX * bounds.width).rounded()))
        let top = min(bounds.maxY, max(bottom + 1, bounds.minY + (rect.maxY * bounds.height).rounded()))
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), max(lower, upper))
    }
}

