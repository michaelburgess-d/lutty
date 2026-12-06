import CoreGraphics

public enum TooltipPlacement: Equatable, Sendable {
    case automatic
    case left
    case right
}

public enum TooltipLayout {
    private static let gap: CGFloat = 12
    private static let screenPadding: CGFloat = 8
    private static let minimumWidth: CGFloat = 124

    public static func maxWidth(for anchor: CGRect, in screen: CGRect, placement: TooltipPlacement) -> CGFloat? {
        let visible = screen.insetBy(dx: screenPadding, dy: screenPadding)
        let available: CGFloat = switch placement {
        case .left:
            min(visible.maxX, anchor.minX - gap) - visible.minX
        case .right:
            visible.maxX - max(visible.minX, anchor.maxX + gap)
        case .automatic:
            visible.width
        }
        return available >= minimumWidth ? min(268, available) : nil
    }

    public static func frame(size: CGSize, for anchor: CGRect, in screen: CGRect,
                             placement: TooltipPlacement) -> CGRect? {
        let visible = screen.insetBy(dx: screenPadding, dy: screenPadding)
        guard let maxWidth = maxWidth(for: anchor, in: screen, placement: placement), size.width <= maxWidth + 0.5,
              size.height <= visible.height else { return nil }
        let centeredY = min(visible.maxY - size.height, max(visible.minY, anchor.midY - size.height / 2))
        if placement == .left {
            let x = min(visible.maxX, anchor.minX - gap) - size.width
            guard x >= visible.minX - 0.5 else { return nil }
            return CGRect(origin: CGPoint(x: x, y: centeredY), size: size)
        }
        if placement == .right {
            let x = max(visible.minX, anchor.maxX + gap)
            guard x + size.width <= visible.maxX + 0.5 else { return nil }
            return CGRect(origin: CGPoint(x: x, y: centeredY), size: size)
        }

        let x = min(visible.maxX - size.width, max(visible.minX, anchor.midX - size.width / 2))
        let candidates = [
            CGPoint(x: x, y: anchor.minY - gap - size.height),
            CGPoint(x: x, y: anchor.maxY + gap),
            CGPoint(x: anchor.minX - gap - size.width, y: centeredY),
            CGPoint(x: anchor.maxX + gap, y: centeredY),
        ]
        for location in candidates {
            let frame = CGRect(origin: location, size: size)
            if visible.contains(frame) { return frame }
        }
        return nil
    }
}
