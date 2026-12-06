import AppKit
import LuttyCore

@MainActor
final class TextCanvasInteraction {
    static let handleTolerance: CGFloat = 7
    private struct LayoutKey: Equatable {
        let asset: URL
        let overlays: [TextOverlay]
        let canvas: CGRect
        let transform: CGAffineTransform
        let tokenContext: TextTokenContext?
    }

    private typealias Item = TextOverlayHitTarget

    private struct Drag {
        let asset: URL
        let item: Item
        let origin: CGPoint
        let inverse: CGAffineTransform
        let corner: TextOverlayLayout.Corner?
        /// Set by a double-click on text: releasing without moving opens its adjustments instead of committing.
        let editOnRelease: Item?
        var last: CGPoint
        var touched = false
        var preview: TextOverlay
    }

    private var key: LayoutKey?
    private var items: [Item] = []
    private var drag: Drag?
    let decoration = TextSelectionDecoration(frame: .zero)
    /// Opens the adjustment popover for an overlay, anchored to its frame in view coordinates.
    var requestEdit: ((UUID, CGRect) -> Void)?

    func update(asset: URL, overlays: [TextOverlay], canvas: CGRect, transform: CGAffineTransform,
                selected: UUID?, tokenContext: TextTokenContext? = nil) {
        if let drag, drag.asset != asset { self.drag = nil }
        let next = LayoutKey(asset: asset, overlays: overlays, canvas: canvas, transform: transform,
                             tokenContext: tokenContext)
        if next != key {
            key = next
            items = TextOverlayHitTest.targets(for: overlays, canvas: canvas, transform: transform,
                                               context: tokenContext)
        }
        decoration.outline = items.first { $0.overlay.id == selected }?.bounds
    }

    func clear() {
        key = nil
        items.removeAll()
        drag = nil
        decoration.outline = nil
    }

    func preview(in workspace: Workspace) -> TextOverlay? {
        guard let drag, workspace.page == .text, workspace.selection == drag.asset,
              workspace.grade.textOverlays.contains(drag.item.overlay) else { return nil }
        return drag.preview
    }

    func begin(at point: CGPoint, clickCount: Int = 1, workspace: Workspace) -> Bool {
        // Control-click opens the AppKit context menu (`menu(for:)`) and must never start a text drag (`IDEAS #4`).
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.control) { return false }
        guard let key, workspace.page == .text, workspace.selection == key.asset else { return false }
        let selected = items.first { $0.overlay.id == workspace.selectedTextOverlay }
        let corner = selected.flatMap {
            TextOverlayLayout.Corner.nearest(to: point, in: $0.bounds, tolerance: Self.handleTolerance)
        }
        let hit = TextOverlayHitTest.topmost(at: point, in: items)
        let item = corner == nil ? hit : selected
        guard let item else {
            workspace.selectedTextOverlay = nil
            decoration.outline = nil
            return false
        }
        guard let current = workspace.grade.textOverlays.first(where: { $0.id == item.overlay.id }),
              current == item.overlay else { return false }
        workspace.beginTextPreviewEdit(item.overlay.id)
        let inverse = key.transform.inverted()
        drag = Drag(asset: key.asset, item: item, origin: point, inverse: inverse, corner: corner,
                    editOnRelease: clickCount == 2 && corner == nil ? hit : nil,
                    last: point, preview: item.overlay)
        return true
    }

    /// Selects the topmost overlay under a right-click and returns it with its frame in view coordinates.
    /// A click on empty canvas, or during an active drag, returns nil so the preview shows no text menu.
    func contextTarget(at point: CGPoint, workspace: Workspace) -> (id: UUID, bounds: CGRect)? {
        if let activeDrag = drag {
            // Suppress context menus only while actively moving/resizing; clear stale untouched drags (`IDEAS #4`).
            guard !activeDrag.touched else { return nil }
            drag = nil
        }
        guard let key, workspace.page == .text, workspace.selection == key.asset else { return nil }
        let selected = items.first { $0.overlay.id == workspace.selectedTextOverlay }
        let selectedHandleHit: Item? = selected.flatMap { candidate in
            TextOverlayLayout.Corner.nearest(to: point, in: candidate.bounds, tolerance: Self.handleTolerance) != nil
                ? candidate : nil
        }
        guard let hit = TextOverlayHitTest.topmost(at: point, in: items) ?? selectedHandleHit,
              workspace.grade.textOverlays.contains(where: { $0.id == hit.overlay.id }) else { return nil }
        workspace.beginTextPreviewEdit(hit.overlay.id)
        decoration.outline = hit.bounds
        return (hit.overlay.id, hit.bounds)
    }

    func move(to point: CGPoint, shift: Bool) -> Bool {
        guard var drag else { return false }
        if !drag.touched {
            drag.touched = abs(point.x - drag.origin.x) >= 1 || abs(point.y - drag.origin.y) >= 1
        }
        drag.last = point
        if drag.touched {
            let start = drag.origin.applying(drag.inverse)
            let end = point.applying(drag.inverse)
            let delta = CGVector(dx: end.x - start.x, dy: end.y - start.y)
            if let corner = drag.corner {
                drag.preview = drag.item.layout.resized(drag.item.overlay, by: delta, at: corner, locked: !shift)
            } else {
                drag.preview = drag.item.layout.moved(drag.item.overlay, by: delta)
            }
        }
        self.drag = drag
        return true
    }

    func changeModifiers(shift: Bool) -> Bool {
        guard let drag, drag.corner != nil else { return false }
        return move(to: drag.last, shift: shift)
    }

    func end(at point: CGPoint, shift: Bool, workspace: Workspace) -> Bool {
        guard move(to: point, shift: shift), let drag else { return false }
        self.drag = nil
        if let target = drag.editOnRelease, !drag.touched,
           workspace.page == .text, workspace.selection == drag.asset,
           workspace.grade.textOverlays.contains(target.overlay) {
            // Double-click focuses the inline editor when the inspector is visible, and opens the
            // Adjust Text… popover when the inspector is hidden (e.g. Expand Preview) (`UX-078`).
            workspace.selectedTextOverlay = target.overlay.id
            if workspace.layout.isShown(.inspector) && !workspace.previewFullscreen {
                LuttySectionRegistry.open("text.layers")
                TextInlineEditFocusBus.shared.focus(target.overlay.id, selectAll: false)
            } else {
                requestEdit?(target.overlay.id, target.bounds)
            }
        } else {
            workspace.commitTextPreviewEdit(drag.preview, replacing: drag.item.overlay,
                                            on: drag.asset, resized: drag.corner != nil)
        }
        return true
    }

    func cancel() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        return true
    }
}

final class TextSelectionDecoration: NSView {
    var outlineChanged: (() -> Void)?
    var outline: CGRect? {
        didSet {
            guard outline != oldValue else { return }
            needsDisplay = true
            outlineChanged?()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The selected text's frame and its four resize handles. A dark outline under the accent line keeps both
    /// visible on bright and busy footage.
    override func draw(_ dirtyRect: NSRect) {
        guard let outline else { return }
        let frame = outline.insetBy(dx: -0.5, dy: -0.5)
        let halo = NSBezierPath(rect: frame)
        halo.lineWidth = 3
        NSColor.black.withAlphaComponent(0.55).setStroke()
        halo.stroke()
        let border = NSBezierPath(rect: frame)
        border.lineWidth = 1.5
        NSColor.controlAccentColor.setStroke()
        border.stroke()
        let size: CGFloat = 9
        for corner in TextOverlayLayout.Corner.allCases {
            let point = corner.point(in: outline)
            let square = NSBezierPath(roundedRect: CGRect(x: point.x - size / 2, y: point.y - size / 2,
                                                          width: size, height: size),
                                      xRadius: 1.5, yRadius: 1.5)
            NSColor.white.setFill()
            square.fill()
            square.lineWidth = 1.5
            NSColor.black.withAlphaComponent(0.6).setStroke()
            square.stroke()
        }
    }
}
