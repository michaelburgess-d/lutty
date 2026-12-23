import AppKit
import LuttyCore
import SwiftUI

/// The key that does what a control does: for its tooltip, its spoken hint and its badge in the shortcut guide.
package struct ControlKey: Hashable, Sendable {
    /// What the guide calls it: a `KeyCommand`'s id, or the name of a key on a screen with keys of its own.
    package let id: String
    private let action: ShortcutAction?
    /// The key itself, or for a command with several, the one to show when it has it.
    package let chord: ShortcutChord?
    /// Several keys in one, such as "1–9".
    private var span: String?

    package init(id: String, chord: ShortcutChord?) {
        self.id = id
        self.chord = chord
        action = nil
    }

    private init(action: ShortcutAction, chord: ShortcutChord?) {
        id = KeyCommand.action(action).id
        self.action = action
        self.chord = chord
    }

    package static func action(_ action: ShortcutAction, _ preferred: ShortcutChord? = nil) -> Self {
        .init(action: action, chord: preferred)
    }

    /// `chord` picks one key of several, such as the 2 that chooses the second layout.
    package static func fixed(_ key: FixedKey, _ chord: ShortcutChord? = nil) -> Self {
        var control = Self(id: KeyCommand.fixed(key).id, chord: chord ?? key.chords.first)
        if chord == nil { control.span = key.digitSpan }
        return control
    }

    /// The key as it is set now. Nil: it has none.
    @MainActor package var display: String? {
        guard let action else { return span ?? chord?.display }
        let bindings = LuttyDesignPreferences.shared.shortcutBindings(for: action)
        return (chord.flatMap { bindings.contains($0) ? $0 : nil } ?? bindings.first)?.display
    }
}

/// Sits behind a control and knows its keys. The tooltip points at it, and so does the guide's badge.
final class ShortcutAnchorView: NSView {
    private(set) var keys: [ControlKey] = []
    private(set) var isControlEnabled = true

    func update(keys: [ControlKey], enabled: Bool) {
        isControlEnabled = enabled
        guard keys != self.keys else { return }
        self.keys = keys
        if keys.isEmpty { ShortcutAnchors.views.remove(self) } else { ShortcutAnchors.views.add(self) }
    }
}

/// Every control on screen that has a key. Nothing reads this until the guide opens or a disabled control is hovered.
@MainActor
enum ShortcutAnchors {
    static let views = NSHashTable<ShortcutAnchorView>.weakObjects()

    /// The keys of the one control inside `view`. Empty when there are several, since the keys would name only one.
    static func onlyKeys(inside view: NSView) -> [ControlKey] {
        guard let window = view.window else { return [] }
        let area = view.convert(view.bounds, to: nil).insetBy(dx: -1, dy: -1)
        let inside = views.allObjects.filter {
            $0.window === window && !$0.bounds.isEmpty && area.contains($0.convert($0.bounds, to: nil))
        }
        return inside.count == 1 ? inside[0].keys : []
    }
}
