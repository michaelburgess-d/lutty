import AppKit
import SwiftUI

/// Owns the tile's pointer input. A double-click toggles a layer without first selecting it alone.
struct StyleTilePointer: NSViewRepresentable {
    let single: (NSEvent.ModifierFlags) -> Void
    let double: (() -> Void)?

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.single = single
        view.double = double
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.cancel() }

    final class Surface: NSView {
        var single: ((NSEvent.ModifierFlags) -> Void)?
        var double: (() -> Void)?
        private var pending: Task<Void, Never>?
        private var press: (location: CGPoint, modifiers: NSEvent.ModifierFlags, toggles: Bool)?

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
                pending = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                    guard !Task.isCancelled, let self else { return }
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
