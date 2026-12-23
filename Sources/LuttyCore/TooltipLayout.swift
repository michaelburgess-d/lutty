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

/// Where the shortcut guide puts the key of each control: on a corner, off the words and off its neighbours.
public enum KeyBadgeLayout {
    public struct Control: Equatable, Sendable {
        /// The commands its keys run. Two overlapping controls with the same one need only one badge.
        public var command: String
        public var frame: CGRect
        public var badge: CGSize

        public init(command: String, frame: CGRect, badge: CGSize) {
            self.command = command
            self.frame = frame
            self.badge = badge
        }
    }

    /// Frames in the controls' own coordinates, with the origin at the top left. Nil: that control gets no badge.
    public static func frames(for controls: [Control], in window: CGRect, avoiding blocked: [CGRect] = []) -> [CGRect?] {
        var frames = [CGRect?](repeating: nil, count: controls.count)
        let words = controls.map { wordArea($0.frame) }
        // In reading order, so a row fills from the left whatever order the controls were made in.
        let order = controls.indices.sorted {
            let (a, b) = (controls[$0].frame, controls[$1].frame)
            return abs(a.midY - b.midY) > 4 ? a.midY < b.midY : a.minX != b.minX ? a.minX < b.minX : $0 < $1
        }
        for index in order {
            let control = controls[index]
            let choices = places(for: control, in: window)
            let beside = choices.flatMap { [$0] + besidePlaced($0, over: control.frame, frames) }
            let isRepeat = order.contains { other in
                guard let placed = frames[other], controls[other].command == control.command else { return false }
                return controls[other].frame.intersects(control.frame) || choices.first.map(placed.intersects) == true
            }
            guard !isRepeat else { continue }
            var best: (frame: CGRect, cost: CGFloat)?
            for (rank, frame) in beside.enumerated() {
                let spaced = frame.insetBy(dx: -1, dy: -1)
                guard window.contains(frame), !blocked.contains(where: spaced.intersects),
                      !frames.contains(where: { $0.map(spaced.intersects) == true }) else { continue }
                var cost = CGFloat(rank)
                for (other, area) in words.enumerated() {
                    let hidden = area.intersection(frame)
                    // A little of its own label is worth less than any of a neighbour's.
                    if !hidden.isNull { cost += hidden.width * hidden.height * (other == index ? 1 : 2) }
                }
                if cost < best?.cost ?? .infinity { best = (frame, cost) }
            }
            frames[index] = best?.frame
        }
        return frames
    }

    /// The same place moved just past a badge already there. In a row of small buttons that keeps every key on one line.
    private static func besidePlaced(_ frame: CGRect, over control: CGRect, _ placed: [CGRect?]) -> [CGRect] {
        placed.compactMap { other in
            guard let other, frame.insetBy(dx: -1, dy: -1).intersects(other), other.maxX + 2 <= control.midX else { return nil }
            return CGRect(origin: CGPoint(x: other.maxX + 2, y: frame.minY), size: frame.size)
        }
    }

    /// The middle of a control, where its symbol or label is. A tall one has a symbol over its label.
    private static func wordArea(_ control: CGRect) -> CGRect {
        guard control.height <= 36 else { return control.insetBy(dx: control.width / 3, dy: 4) }
        return control.insetBy(dx: min(7, control.width / 4), dy: max(0, (control.height - 14) / 2))
    }

    /// The upper corners, then the lower ones, then beside, above and below it.
    private static func places(for control: Control, in window: CGRect) -> [CGRect] {
        let (frame, size) = (control.frame, control.badge)
        // How far a badge reaches into its control without touching a label of ordinary height.
        let inside = min(size.height, max(0, (frame.height - 14) / 2))
        let reach = min(size.width * 0.6, frame.width / 2)
        let right = frame.maxX - reach, left = frame.minX - size.width + reach
        let top = frame.minY - size.height + inside, bottom = frame.maxY - inside
        let middle = CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2)
        let corners = [CGPoint(x: right, y: top), CGPoint(x: left, y: top), CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom)]
        let centred = [CGPoint(x: middle.x, y: top), CGPoint(x: middle.x, y: bottom)]
        // A badge as wide as its control says more clearly which one it is for from the middle.
        let near = size.width >= frame.width ? centred + corners : corners + centred
        return (near + [
            CGPoint(x: frame.maxX + 2, y: middle.y), CGPoint(x: frame.minX - size.width - 2, y: middle.y),
            CGPoint(x: middle.x, y: frame.minY - size.height - 2), CGPoint(x: middle.x, y: frame.maxY + 2),
        ]).map { origin in
            // A control at the window's edge keeps its badge inside.
            CGRect(origin: CGPoint(x: min(max(origin.x, window.minX), window.maxX - size.width),
                                   y: min(max(origin.y, window.minY), window.maxY - size.height)), size: size)
        }
    }
}
