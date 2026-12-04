import CoreGraphics
import Foundation

/// Layout and manipulation use the cropped picture's bottom-left coordinate system.
public struct TextOverlayLayout: Sendable {
    public enum Corner: CaseIterable, Sendable {
        case bottomLeft, bottomRight, topLeft, topRight

        private var right: Bool { self == .bottomRight || self == .topRight }
        private var top: Bool { self == .topLeft || self == .topRight }

        public func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: right ? rect.maxX : rect.minX, y: top ? rect.maxY : rect.minY)
        }

        public static func nearest(to position: CGPoint, in rect: CGRect, tolerance: CGFloat) -> Self? {
            allCases.compactMap { corner -> (corner: Self, distance: CGFloat)? in
                let handle = corner.point(in: rect)
                let x = handle.x - position.x
                let y = handle.y - position.y
                guard abs(x) <= tolerance, abs(y) <= tolerance else { return nil }
                return (corner, x * x + y * y)
            }.min(by: { $0.distance < $1.distance })?.corner
        }

        fileprivate var opposite: Self {
            switch self {
            case .bottomLeft: .topRight
            case .bottomRight: .topLeft
            case .topLeft: .bottomRight
            case .topRight: .bottomLeft
            }
        }
    }

    public let rect: CGRect
    public let canvas: CGRect
    private let naturalSize: CGSize

    init(overlay: TextOverlay, canvas: CGRect, naturalSize: CGSize) {
        self.canvas = canvas
        self.naturalSize = naturalSize
        let scale = overlay.canvasScale
        let size = CGSize(width: min(canvas.width, naturalSize.width * scale.width),
                          height: min(canvas.height, naturalSize.height * scale.height))
        let target = CGPoint(x: canvas.minX + overlay.position.x * canvas.width,
                             y: canvas.minY + overlay.position.y * canvas.height)
        rect = Self.placed(size, center: target, in: canvas, snapToPixels: scale == CGSize(width: 1, height: 1))
    }

    public func moved(_ overlay: TextOverlay, by delta: CGVector) -> TextOverlay {
        guard delta != .zero else { return overlay }
        var moved = overlay
        let center = CGPoint(x: rect.midX + delta.dx, y: rect.midY + delta.dy)
        let snap = overlay.canvasScale == CGSize(width: 1, height: 1)
        moved.position = normalizedCenter(of: Self.placed(rect.size, center: center, in: canvas, snapToPixels: snap))
        return moved
    }

    public func resized(_ overlay: TextOverlay, by delta: CGVector, at corner: Corner,
                        locked: Bool = true) -> TextOverlay {
        guard delta != .zero else { return overlay }
        let scale = TextOverlay.canvasScaleRange
        let anchor = corner.opposite.point(in: rect)
        let handle = corner.point(in: rect)
        let directionX: CGFloat = handle.x > anchor.x ? 1 : -1
        let directionY: CGFloat = handle.y > anchor.y ? 1 : -1
        let maxWidth = min(directionX > 0 ? canvas.maxX - anchor.x : anchor.x - canvas.minX,
                           naturalSize.width * scale.upperBound)
        let maxHeight = min(directionY > 0 ? canvas.maxY - anchor.y : anchor.y - canvas.minY,
                            naturalSize.height * scale.upperBound)
        let minWidth = min(maxWidth, naturalSize.width * scale.lowerBound)
        let minHeight = min(maxHeight, naturalSize.height * scale.lowerBound)
        let width = rect.width + delta.dx * directionX
        let height = rect.height + delta.dy * directionY
        let size: CGSize
        if locked {
            let projected = (width * rect.width + height * rect.height) /
                (rect.width * rect.width + rect.height * rect.height)
            let maximum = min(maxWidth / rect.width, maxHeight / rect.height)
            let minimum = min(maximum, max(minWidth / rect.width, minHeight / rect.height))
            let ratio = clamp(projected, minimum, maximum)
            size = CGSize(width: rect.width * ratio, height: rect.height * ratio)
        } else {
            size = CGSize(width: clamp(width, minWidth, maxWidth), height: clamp(height, minHeight, maxHeight))
        }
        var resized = overlay
        resized.scaleX = clamp(size.width / naturalSize.width, scale.lowerBound, scale.upperBound)
        resized.scaleY = clamp(size.height / naturalSize.height, scale.lowerBound, scale.upperBound)
        let origin = CGPoint(x: directionX > 0 ? anchor.x : anchor.x - size.width,
                             y: directionY > 0 ? anchor.y : anchor.y - size.height)
        resized.position = normalizedCenter(of: CGRect(origin: origin, size: size))
        return resized
    }

    private static func placed(_ size: CGSize, center: CGPoint, in bounds: CGRect, snapToPixels: Bool) -> CGRect {
        var x = clamp(center.x - size.width / 2, bounds.minX, bounds.maxX - size.width)
        var y = clamp(center.y - size.height / 2, bounds.minY, bounds.maxY - size.height)
        if snapToPixels {
            let minX = ceil(bounds.minX), maxX = floor(bounds.maxX - size.width)
            let minY = ceil(bounds.minY), maxY = floor(bounds.maxY - size.height)
            if minX <= maxX { x = clamp(x.rounded(), minX, maxX) }
            if minY <= maxY { y = clamp(y.rounded(), minY, maxY) }
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func normalizedCenter(of rect: CGRect) -> CGPoint {
        CGPoint(x: (rect.midX - canvas.minX) / canvas.width, y: (rect.midY - canvas.minY) / canvas.height)
    }
}

private func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
    min(upper, max(lower, value))
}
