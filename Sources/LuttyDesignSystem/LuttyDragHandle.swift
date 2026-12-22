import AppKit
import LuttyCore
import SwiftUI

// Everything a dragged handle needs besides its drag: a name, a spoken value, VoiceOver steps, keyboard focus with
// arrow keys, and the focus ring. The view brings its own drag gesture and a hit area at least 24 pt wide.

extension View {
    /// Makes a drag handle work without dragging. Arrow keys and VoiceOver steps call `onStep` with `step` (ten times
    /// as much with ⇧), negative for left and down. `onEditingChanged` brackets a held key or a run of steps, so the
    /// caller can make it one undo step.
    package func luttyDragHandle(
        name: String,
        value: String,
        step: Double,
        focusable: Bool = true,
        focusRadius: CGFloat = LuttyTheme.badgeCornerRadius,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onStep: @escaping (Double) -> Void
    ) -> some View {
        modifier(LuttyDragHandle(
            name: name, value: value, focusable: focusable, focusRadius: focusRadius,
            onEditingChanged: onEditingChanged,
            onArrow: { across, up in onStep(step * Double(across + up)) },
            onAdjust: { onStep(step * Double($0)) },
            directions: []
        ))
    }

    /// The same for a handle that moves both ways. `onMove` gets steps right and steps down. `onAdjust`, when given,
    /// is what VoiceOver's up and down change; the four directions are always there as named actions.
    package func luttyDragHandle(
        name: String,
        value: String,
        focusable: Bool = true,
        focusRadius: CGFloat = LuttyTheme.badgeCornerRadius,
        directions: [LuttyDragDirection] = LuttyDragDirection.allCases,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onAdjust: ((Int) -> Void)? = nil,
        onMove: @escaping (_ right: Int, _ down: Int) -> Void
    ) -> some View {
        modifier(LuttyDragHandle(
            name: name, value: value, focusable: focusable, focusRadius: focusRadius,
            onEditingChanged: onEditingChanged,
            onArrow: { across, up in onMove(across, -up) },
            onAdjust: onAdjust,
            directions: directions
        ))
    }
}

/// A way a handle can be moved by a named VoiceOver action.
package enum LuttyDragDirection: String, CaseIterable, Hashable, Sendable {
    case left, right, up, down

    package var title: String { "Move \(rawValue.capitalized)" }

    /// Steps right and steps up.
    var arrow: (across: Int, up: Int) {
        switch self {
        case .left: (-1, 0)
        case .right: (1, 0)
        case .up: (0, 1)
        case .down: (0, -1)
        }
    }
}

private struct LuttyDragHandle: ViewModifier {
    let name: String
    let value: String
    let focusable: Bool
    let focusRadius: CGFloat
    let onEditingChanged: (Bool) -> Void
    /// Steps right and steps up.
    let onArrow: (Int, Int) -> Void
    let onAdjust: ((Int) -> Void)?
    let directions: [LuttyDragDirection]

    @MainActor
    private final class Session: ObservableObject {
        let editing = LuttyEditSession()
    }

    @FocusState private var focused: Bool
    @StateObject private var session = Session()
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .focusable(focusable && isEnabled, interactions: .edit)
            .focused($focused)
            .focusEffectDisabled()
            .luttyFocusRing(focused, cornerRadius: focusRadius)
            .luttyOwnsKeys(.arrows, focused: focused)
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard isEnabled, press.modifiers.isDisjoint(with: [.command, .control, .option]),
                      let arrow = Self.arrow(for: press.key) else { return .ignored }
                let size = press.modifiers.contains(.shift) ? 10 : 1
                session.editing.begin(.keyboard, reportingTo: onEditingChanged)
                onArrow(arrow.across * size, arrow.up * size)
                return .handled
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { session.editing.end() }
            }
            .onDisappear { session.editing.end() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(value)
            .modifier(Adjustable(adjust: onAdjust.map { adjust in
                { steps in
                    guard isEnabled else { return }
                    session.editing.begin(.assistive, reportingTo: onEditingChanged)
                    adjust(steps)
                }
            }))
            .accessibilityActions {
                ForEach(directions, id: \.self) { direction in
                    Button(direction.title) {
                        guard isEnabled else { return }
                        session.editing.begin(.assistive, reportingTo: onEditingChanged)
                        onArrow(direction.arrow.across, direction.arrow.up)
                    }
                }
            }
    }

    private static func arrow(for key: KeyEquivalent) -> (across: Int, up: Int)? {
        switch key {
        case .leftArrow: LuttyDragDirection.left.arrow
        case .rightArrow: LuttyDragDirection.right.arrow
        case .upArrow: LuttyDragDirection.up.arrow
        case .downArrow: LuttyDragDirection.down.arrow
        default: nil
        }
    }

    /// Whether a handle has a value to adjust never changes while it is on screen.
    private struct Adjustable: ViewModifier {
        let adjust: ((Int) -> Void)?

        func body(content: Content) -> some View {
            if let adjust {
                content.accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: adjust(1)
                    case .decrement: adjust(-1)
                    @unknown default: break
                    }
                }
            } else {
                content
            }
        }
    }
}
