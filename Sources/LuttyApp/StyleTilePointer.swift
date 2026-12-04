import AppKit
import SwiftUI

/// Owns a primary click for a SwiftUI view whose secondary click must reach that view's `.contextMenu`: style
/// tiles, and the Style Layers, Text Layers and Style Controls rows. A double-click toggles a tile's layer without
/// first selecting it alone.
struct StyleTilePointer: NSViewRepresentable {
    let single: (NSEvent.ModifierFlags) -> Void
    let double: (() -> Void)?
    /// What the click applies to, such as the selected media. A single click waits for the double-click interval;
    /// if this changes meanwhile, the pending click and a half-made double-click are dropped, so a click made
    /// for one asset never edits the next.
    var target: AnyHashable?

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.single = single
        view.double = double
        view.retarget(target)
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.cancel() }

    final class Surface: NSView {
        var single: ((NSEvent.ModifierFlags) -> Void)?
        var double: (() -> Void)?
        private var pending: Task<Void, Never>?
        private var press: (location: CGPoint, modifiers: NSEvent.ModifierFlags, toggles: Bool)?
        private var target: AnyHashable?
        /// Counts target changes. A pending click compares this number, not the target, across the delay.
        private var targetRevision = 0

        func retarget(_ next: AnyHashable?) {
            guard next != target else { return }
            target = next
            targetRevision += 1
            cancel()
            press = nil
        }

        /// Secondary clicks pass through to the tile so its SwiftUI context menu opens.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .rightMouseDragged: return nil
                case .leftMouseDown where event.modifierFlags.contains(.control): return nil
                default: break
                }
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            press = nil
            if event.clickCount > 2 { return }
            let toggles = event.clickCount == 2 && pending != nil && double != nil
            if toggles { cancel() }
            press = (event.locationInWindow, event.modifierFlags, toggles)
        }

        override func mouseDragged(with event: NSEvent) {
            if let press, hypot(press.location.x - event.locationInWindow.x, press.location.y - event.locationInWindow.y) > 4 {
                self.press = nil
            }
        }

        override func mouseUp(with event: NSEvent) {
            defer { press = nil }
            guard let press, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if press.toggles {
                double?()
            } else if double == nil {
                single?(press.modifiers)
            } else {
                cancel()
                let modifiers = press.modifiers
                let clicked = targetRevision
                pending = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    guard !Task.isCancelled, let self, targetRevision == clicked else { return }
                    pending = nil
                    single?(modifiers)
                }
            }
        }

        func cancel() {
            pending?.cancel()
            pending = nil
        }
    }
}
