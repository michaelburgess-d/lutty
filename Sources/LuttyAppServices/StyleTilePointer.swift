import AppKit
import SwiftUI
import LuttyDesignSystem

/// Owns a primary click for a SwiftUI view whose secondary click must reach that view's `.contextMenu`: style
/// tiles, and the Style Layers, Text Layers and Style Controls rows. A double-click toggles a tile's layer without
/// first selecting it alone.
package struct StyleTilePointer: NSViewRepresentable {
    package let single: (NSEvent.ModifierFlags) -> Void
    package let double: (() -> Void)?
    /// What the click applies to, such as the selected media. A single click waits for the double-click interval;
    /// if this changes meanwhile, the pending click and a half-made double-click are dropped, so a click made
    /// for one asset never edits the next.
    package var target: AnyHashable?

    package func makeNSView(context: Context) -> Surface { Surface() }

    package func updateNSView(_ view: Surface, context: Context) {
        view.single = single
        view.double = double
        view.retarget(target)
    }

    package static func dismantleNSView(_ view: Surface, coordinator: ()) { view.cancel() }

    package final class Surface: NSView {
        package var single: ((NSEvent.ModifierFlags) -> Void)?
        package var double: (() -> Void)?
        private var pending: Task<Void, Never>?
        private var press: (location: CGPoint, modifiers: NSEvent.ModifierFlags, toggles: Bool)?
        private var target: AnyHashable?
        /// Counts target changes. A pending click compares this number, not the target, across the delay.
        private var targetRevision = 0

        package func retarget(_ next: AnyHashable?) {
            guard next != target else { return }
            target = next
            targetRevision += 1
            cancel()
            press = nil
        }

        /// Secondary clicks pass through to the tile so its SwiftUI context menu opens.
        package override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .rightMouseDragged: return nil
                case .leftMouseDown where event.modifierFlags.contains(.control): return nil
                default: break
                }
            }
            return super.hitTest(point)
        }

        package override func mouseDown(with event: NSEvent) {
            press = nil
            if event.clickCount > 2 { return }
            let toggles = event.clickCount == 2 && pending != nil && double != nil
            if toggles { cancel() }
            press = (event.locationInWindow, event.modifierFlags, toggles)
        }

        package override func mouseDragged(with event: NSEvent) {
            if let press, hypot(press.location.x - event.locationInWindow.x, press.location.y - event.locationInWindow.y) > 4 {
                self.press = nil
            }
        }

        package override func mouseUp(with event: NSEvent) {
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

        package func cancel() {
            pending?.cancel()
            pending = nil
        }
    }

    package init(
        single: @escaping (NSEvent.ModifierFlags) -> Void,
        double: (() -> Void)?,
        target: AnyHashable? = nil
    ) {
        self.single = single
        self.double = double
        self.target = target
    }
}
