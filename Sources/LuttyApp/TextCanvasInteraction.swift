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
        /// Set by a double-click on text: releasing without moving starts typing instead of committing.
        let editOnRelease: Item?
        /// True on the Text tab where dragging moves or resizes overlays; false on other tabs where only double-click acts.
        let allowsDrag: Bool
        var last: CGPoint
        var touched = false
        var preview: TextOverlay
    }

    private var key: LayoutKey?
    private var items: [Item] = []
    private var drag: Drag?
    let decoration = TextSelectionDecoration(frame: .zero)
    private var typing: TitleTypingSession?
    /// The view that shows the picture. The words are typed in it.
    weak var host: NSView?
    /// Draws the picture again when typing starts and ends.
    var redraw: (() -> Void)?

    func update(asset: URL, overlays: [TextOverlay], canvas: CGRect, transform: CGAffineTransform,
                selected: UUID?, tokenContext: TextTokenContext? = nil, showSelectionDecoration: Bool = true) {
        if let drag, drag.asset != asset { self.drag = nil }
        let next = LayoutKey(asset: asset, overlays: overlays, canvas: canvas, transform: transform,
                             tokenContext: tokenContext)
        if next != key {
            key = next
            items = TextOverlayHitTest.targets(for: overlays, canvas: canvas, transform: transform,
                                               context: tokenContext)
        }
        // The words being typed have their own frame, without the resize handles.
        decoration.outline = showSelectionDecoration && typing == nil
            ? items.first { $0.overlay.id == selected }?.bounds : nil
        typing?.place(canvas: canvas, transform: transform)
    }

    /// Types a title's words on the picture, with the caret at `point` or after the last word.
    func type(_ id: UUID, at point: CGPoint? = nil, selectsAll: Bool = false, workspace: Workspace) {
        typing?.finish()
        guard let host, host.window != nil,
              let session = TitleTypingSession(titleID: id, workspace: workspace, ended: { [weak self] in
                  self?.typing = nil
                  self?.redraw?()
              }) else { return }
        typing = session
        decoration.outline = nil
        if let key { session.place(canvas: key.canvas, transform: key.transform) }
        session.begin(in: host, caretAt: point, selectsAll: selectsAll)
        redraw?()
    }

    func finishTyping() { typing?.finish() }

    func clear() {
        key = nil
        items.removeAll()
        drag = nil
        decoration.outline = nil
        typing?.finishSoon()
    }

    /// Where an overlay was last drawn, in view coordinates. Nil until the canvas has drawn it.
    func bounds(of id: UUID) -> CGRect? { items.first { $0.overlay.id == id }?.bounds }

    func preview(in workspace: Workspace) -> TextOverlay? {
        if let typing { return typing.preview }
        let allowsDirectTextEdit = workspace.page == .text || workspace.isEditingTextOnCanvas
        guard let drag, allowsDirectTextEdit, workspace.selection == drag.asset,
              workspace.grade.textOverlays.contains(drag.item.overlay) else { return nil }
        return drag.preview
    }

    func begin(at point: CGPoint, clickCount: Int = 1, workspace: Workspace) -> Bool {
        // Control-click opens the AppKit context menu (`menu(for:)`) and must never start a text drag (`IDEAS #4`).
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.control) { return false }
        guard let key, workspace.selection == key.asset else { return false }
        let allowsDirectTextEdit = workspace.page == .text || workspace.isEditingTextOnCanvas
        // On non-Text tabs (outside canvas text-edit mode), only double-click captures a visible text overlay
        // so single-click playback and zoomed pan stay untouched.
        guard allowsDirectTextEdit || clickCount == 2 else { return false }
        let selected = allowsDirectTextEdit ? items.first { $0.overlay.id == workspace.selectedTextOverlay } : nil
        let corner = selected.flatMap {
            TextOverlayLayout.Corner.nearest(to: point, in: $0.bounds, tolerance: Self.handleTolerance)
        }
        let hit = TextOverlayHitTest.topmost(at: point, in: items)
        let item = corner == nil ? hit : selected
        guard let item else {
            if allowsDirectTextEdit {
                workspace.selectedTextOverlay = nil
                decoration.outline = nil
            }
            return false
        }
        guard let current = workspace.grade.textOverlays.first(where: { $0.id == item.overlay.id }),
              current == item.overlay else { return false }
        if allowsDirectTextEdit {
            workspace.beginTextPreviewEdit(item.overlay.id)
        }
        let inverse = key.transform.inverted()
        drag = Drag(asset: key.asset, item: item, origin: point, inverse: inverse, corner: corner,
                    editOnRelease: clickCount == 2 && corner == nil ? hit : nil,
                    allowsDrag: allowsDirectTextEdit,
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
        let allowsDirectTextEdit = workspace.page == .text || workspace.isEditingTextOnCanvas
        guard let key, allowsDirectTextEdit, workspace.selection == key.asset else { return nil }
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
            let threshold: CGFloat = drag.editOnRelease == nil ? 1 : (drag.allowsDrag ? 4 : 6)
            drag.touched = abs(point.x - drag.origin.x) >= threshold || abs(point.y - drag.origin.y) >= threshold
        }
        drag.last = point
        if drag.touched && drag.allowsDrag {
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
           workspace.selection == drag.asset,
           workspace.grade.textOverlays.contains(target.overlay) {
            if workspace.page == .text { LuttySectionRegistry.open("text.layers") }
            type(target.overlay.id, at: point, selectsAll: target.overlay.isPlaceholderText, workspace: workspace)
        } else if drag.allowsDrag {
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
