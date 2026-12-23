import AppKit
import LuttyCore

struct ShortcutMatch {
    enum Phase { case pressed, released, suppressedRepeat }
    let command: KeyCommand
    let chord: ShortcutChord
    let phase: Phase
    /// Letting go of the key will arrive as `.released`.
    var isHeld = false
}

/// One key press, by every name a shortcut could know it by.
struct ShortcutPress {
    let chords: [ShortcutChord]
    let typing: Bool
    let inMainWindow: Bool
}

@MainActor
final class ShortcutRouter {
    /// By key code, since two keys can be down at once.
    private var held: [UInt16: (match: ShortcutMatch, window: Int)] = [:]
    /// Puts away whatever a held key is showing, when its release will never arrive.
    var onCancelHeld: () -> Void = {}

    /// What `event` means in `context`, which is only asked for when the key could mean something.
    func match(_ event: NSEvent, in context: @autoclosure () -> ShortcutContext) -> ShortcutMatch? {
        if event.type == .keyUp, let held = held[event.keyCode], held.window == event.windowNumber {
            self.held[event.keyCode] = nil
            return ShortcutMatch(command: held.match.command, chord: held.match.chord, phase: .released)
        }
        guard let press = Self.press(event) else { return nil }
        var context = context()
        // The fixed keys act on the project's window, not on one opened beside it.
        if !press.inMainWindow {
            context.fixedPlaces = []
            context.escapeStep = nil
        }
        guard let (command, chord) = context.command(for: press.chords, in: LuttySettings.shared.shortcuts, typing: press.typing)
        else { return nil }
        let repeats: Bool
        let isHeld: Bool
        switch command {
        case .action(let action):
            repeats = action.repeats
            isHeld = action.usesRelease(of: chord)
        case .fixed(let key):
            repeats = key.repeats
            isHeld = false
        }
        if event.isARepeat && !repeats { return ShortcutMatch(command: command, chord: chord, phase: .suppressedRepeat) }
        let match = ShortcutMatch(command: command, chord: chord, phase: .pressed, isHeld: isHeld)
        if isHeld { held[event.keyCode] = (match, event.windowNumber) }
        return match
    }

    /// Forgets a press that did nothing, so its release does nothing either.
    func forget(_ event: NSEvent) { held[event.keyCode] = nil }

    /// The keys `event` could stand for, or nil when it isn't a shortcut's business.
    static func press(_ event: NSEvent) -> ShortcutPress? {
        guard event.type == .keyDown, !LuttySettings.shared.isRecordingShortcut,
              let window = event.window, window.isKeyWindow, !(window is NSPanel), !window.isSheet,
              window.attachedSheet == nil, NSApp.modalWindow == nil, !focusOwns(event) else { return nil }
        let textual = window.firstResponder as? NSTextView
        let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
        let logical = chord(event, physical: false)
        // Tab is only ever a fixed key, which nobody can assign.
        let isTab = logical?.key == "tab" && logical?.modifiers.isSubset(of: .shift) == true && !editingText
        guard logical?.isReserved != true || isTab else { return nil }
        if editingText {
            if textual?.hasMarkedText() == true { return nil }
            if logical == ShortcutChord("z", .command) || logical == ShortcutChord("z", [.command, .shift]) {
                return nil
            }
        }
        if window.firstResponder is NSControl, let logical,
           logical.modifiers.isEmpty || logical.modifiers == .shift,
           ["space", "return", "left", "right", "up", "down", "tab"].contains(logical.key) {
            return nil
        }
        return ShortcutPress(chords: [chord(event, physical: true), logical, shiftedSymbolChord(event)].compactMap { $0 },
                        typing: editingText, inMainWindow: window === NSApp.mainWindow)
    }

    func isHolding(_ actions: Set<ShortcutAction>) -> Bool {
        held.values.contains {
            if case .action(let action) = $0.match.command { actions.contains(action) } else { false }
        }
    }

    func cancelHeld() {
        held.removeAll()
        onCancelHeld()
    }

    /// Whether the focused control uses this key itself, so no shortcut may take it. Controls claim their keys with
    /// `luttyOwnsKeys`. With Full Keyboard Access on, plain Space belongs to whatever has focus, claimed or not.
    static func focusOwns(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let registry = KeyFocusRegistry.shared
        // Digits and minus typed on a focused slider start its number, instead of zooming or switching layout.
        if modifiers.isEmpty, let typed = event.charactersIgnoringModifiers, typed.count == 1, "0123456789-".contains(typed) {
            return registry.owns(.digits)
        }
        guard let key = specialKeys[event.keyCode] else { return false }
        switch key {
        case "space":
            guard modifiers.isEmpty || modifiers == .shift else { return false }
            return registry.owns(.space) || (modifiers.isEmpty && NSApp.isFullKeyboardAccessEnabled && hasFocusedControl(event.window))
        case "return":
            return (modifiers.isEmpty || modifiers == .shift) && registry.owns(.returnKey)
        case "delete", "forward-delete":
            return modifiers.isEmpty && registry.owns(.delete)
        case "left", "right", "up", "down":
            if modifiers.isEmpty { return registry.owns(.arrows) }
            if modifiers == .shift { return registry.owns(.arrows) || registry.owns(.modifiedArrows) }
            return modifiers == .option && registry.owns(.modifiedArrows)
        default:
            return false
        }
    }

    /// Something inside the window has the keyboard, rather than the window itself.
    private static func hasFocusedControl(_ window: NSWindow?) -> Bool {
        guard let window, let responder = window.firstResponder else { return false }
        return responder !== window && responder !== window.contentView
    }

    static func chord(_ event: NSEvent, physical: Bool) -> ShortcutChord? {
        var modifiers: ShortcutModifiers = []
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if let key = specialKeys[event.keyCode] {
            return ShortcutChord(key, modifiers)
        }
        let characters = event.charactersIgnoringModifiers ?? ""
        if physical {
            // Keypad keys retain their identity and unmodified dead keys can be recorded explicitly.
            return ShortcutChord("code-\(event.keyCode)", modifiers)
        }
        guard characters.count == 1 else { return nil }
        if event.modifierFlags.contains(.numericPad) {
            return nil
        }
        var key = characters
        if modifiers.contains(.shift), let unshifted = unshiftedKey(event) {
            key = unshifted
        }
        let chord = ShortcutChord(key, modifiers)
        return chord.isValid ? chord : nil
    }

    /// On layouts where typing a shifted punctuation symbol such as `?` requires Shift (e.g. US `⇧/`),
    /// produces the equivalent chord with `.shift` absorbed into the symbol character so `⇧⌘/` matches `⌘?`
    /// and `⌥⇧⌘/` matches `⌥⌘?`. Letters keep `.shift` separate, and `logical` is checked first so explicit
    /// Shift chords (`⇧\``, `⇧[`, `⇧]`) always take precedence.
    static func shiftedSymbolChord(_ event: NSEvent) -> ShortcutChord? {
        guard event.modifierFlags.contains(.shift),
              !event.modifierFlags.contains(.numericPad),
              specialKeys[event.keyCode] == nil else { return nil }
        let shifted = event.characters(byApplyingModifiers: .shift) ?? event.charactersIgnoringModifiers ?? ""
        guard shifted.count == 1,
              let unshifted = unshiftedKey(event),
              shifted != unshifted,
              shifted.lowercased() == shifted.uppercased() else { return nil }
        var modifiers: ShortcutModifiers = []
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        let chord = ShortcutChord(shifted, modifiers)
        return chord.isValid ? chord : nil
    }

    private static let specialKeys: [UInt16: String] = [
        36: "return", 76: "return", 48: "tab", 49: "space", 51: "delete", 53: "escape", 117: "forward-delete",
        123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 116: "page-up", 121: "page-down",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9",
        109: "f10", 103: "f11", 111: "f12", 105: "f13", 107: "f14", 113: "f15", 106: "f16", 64: "f17",
        79: "f18", 80: "f19", 90: "f20",
    ]

    private static func unshiftedKey(_ event: NSEvent) -> String? {
        // Ask the event for the current input source’s characters without Shift.
        let unmodified = event.characters(byApplyingModifiers: [])
        guard let unmodified, unmodified.count == 1 else { return nil }
        return unmodified
    }
}
