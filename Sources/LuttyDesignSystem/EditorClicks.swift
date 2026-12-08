import AppKit
import SwiftUI

/// An input surface for editor controls where a second click must suppress the first click.
package struct EditorClicks: NSViewRepresentable {
    package struct Click {
        package let point: CGPoint
        package let modifiers: NSEvent.ModifierFlags
    }

    package let single: (Click) -> Void
    package var double: ((Click) -> Void)? = nil
    package var secondary: ((Click) -> Void)? = nil
    package var hold: (() -> Void)? = nil

    package func makeNSView(context: Context) -> Surface { Surface() }

    package func updateNSView(_ view: Surface, context: Context) {
        view.single = single
        view.double = double
        view.secondary = secondary
        view.hold = hold
        view.doubleClick.isEnabled = double != nil
        view.secondaryClick.isEnabled = secondary != nil
        view.press.isEnabled = hold != nil
    }

    package final class Surface: NSView, NSGestureRecognizerDelegate {
        fileprivate final class PrimaryClick: NSClickGestureRecognizer {
            private(set) var pressedModifiers: NSEvent.ModifierFlags = []

            override func mouseDown(with event: NSEvent) {
                pressedModifiers = event.modifierFlags
                super.mouseDown(with: event)
            }
        }

        fileprivate var single: ((Click) -> Void)?
        fileprivate var double: ((Click) -> Void)?
        fileprivate var secondary: ((Click) -> Void)?
        fileprivate var hold: (() -> Void)?

        private lazy var singleClick = PrimaryClick(target: self, action: #selector(singleRecognized(_:)))
        fileprivate lazy var doubleClick = PrimaryClick(target: self, action: #selector(doubleRecognized(_:)))
        fileprivate lazy var secondaryClick = NSClickGestureRecognizer(target: self, action: #selector(secondaryRecognized(_:)))
        fileprivate lazy var press = NSPressGestureRecognizer(target: self, action: #selector(pressRecognized(_:)))

        package init() {
            super.init(frame: .zero)
            doubleClick.numberOfClicksRequired = 2
            secondaryClick.buttonMask = 0x2
            press.minimumPressDuration = 0.45
            singleClick.delegate = self
            addGestureRecognizer(singleClick)
            addGestureRecognizer(doubleClick)
            addGestureRecognizer(secondaryClick)
            addGestureRecognizer(press)
        }

        package required init?(coder: NSCoder) { nil }

        package override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent {
                if event.type == .rightMouseDown && secondary == nil {
                    return nil
                }
                if event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
                    return nil
                }
            }
            return super.hitTest(point)
        }

        package func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                               shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
            gestureRecognizer === singleClick &&
                (otherGestureRecognizer === doubleClick && doubleClick.isEnabled ||
                 otherGestureRecognizer === press && press.isEnabled)
        }

        @objc private func singleRecognized(_ sender: PrimaryClick) {
            let click = Click(point: sender.location(in: self), modifiers: sender.pressedModifiers)
            if click.modifiers.contains(.control), let secondary {
                secondary(click)
            } else {
                single?(click)
            }
        }

        @objc private func doubleRecognized(_ sender: PrimaryClick) {
            double?(Click(point: sender.location(in: self), modifiers: sender.pressedModifiers))
        }

        @objc private func pressRecognized(_ sender: NSPressGestureRecognizer) {
            if sender.state == .began { hold?() }
        }

        @objc private func secondaryRecognized(_ sender: NSClickGestureRecognizer) {
            secondary?(Click(point: sender.location(in: self), modifiers: NSEvent.modifierFlags))
        }
    }

    package init(
        single: @escaping (Click) -> Void,
        double: ((Click) -> Void)? = nil,
        secondary: ((Click) -> Void)? = nil,
        hold: (() -> Void)? = nil
    ) {
        self.single = single
        self.double = double
        self.secondary = secondary
        self.hold = hold
    }
}
