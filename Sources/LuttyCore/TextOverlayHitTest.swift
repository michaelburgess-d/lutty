import CoreGraphics
import Foundation

/// A text overlay that the pointer can reach in the preview.
public struct TextOverlayHitTarget: Sendable {
    public let overlay: TextOverlay
    public let layout: TextOverlayLayout
    /// The overlay's frame in view coordinates.
    public let bounds: CGRect
}

/// Pointer targeting for text overlays, shared by dragging, resizing and the right-click adjustment menu.
public enum TextOverlayHitTest {
    /// The reachable overlays, bottom to top. An opaque title card hides every overlay listed before it,
    /// because those are drawn underneath and cannot be seen.
    public static func targets(for overlays: [TextOverlay], canvas: CGRect,
                               transform: CGAffineTransform,
                               context: TextTokenContext? = nil) -> [TextOverlayHitTarget] {
        var targets: [TextOverlayHitTarget] = []
        for overlay in overlays {
            if overlay.kind == .title, let background = overlay.background, background.alpha >= 1 {
                targets.removeAll(keepingCapacity: true)
            }
            if let layout = overlay.layout(in: canvas, context: context) {
                targets.append(TextOverlayHitTarget(overlay: overlay, layout: layout,
                                                    bounds: layout.rect.applying(transform)))
            }
        }
        return targets
    }

    /// The topmost overlay under `point`, which is the one drawn last.
    public static func topmost(at point: CGPoint, in targets: [TextOverlayHitTarget]) -> TextOverlayHitTarget? {
        targets.last { $0.bounds.contains(point) }
    }
}
