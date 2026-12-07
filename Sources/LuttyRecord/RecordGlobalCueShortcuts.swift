import Foundation
import LuttyCore
import LuttyFoundation

/// Global recording cue action fired via Carbon `RegisterEventHotKey` while Capture is actively recording
/// (Plan 82 Stage 4). Kept separate from in-app `ShortcutProfile` so global cue keys can be edited or toggled
/// off independently without affecting editor shortcuts.
public enum RecordCueAction: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case layout1
    case layout2
    case layout3
    case layout4
    case layout5
    case layout6
    case layout7
    case layout8
    case layout9
    case nextFocus
    case startContent1
    case startContent2
    case mark
    case redoFromHere
    case stop

    public var id: Self { self }

    public var title: String {
        switch self {
        case .layout1: "Layout 1 (Presenter)"
        case .layout2: "Layout 2 (Presenter with Thumbnail)"
        case .layout3: "Layout 3 (Side by Side)"
        case .layout4: "Layout 4 (Screen)"
        case .layout5: "Layout 5 (Picture in Picture)"
        case .layout6: "Layout 6 (Camera)"
        case .layout7: "Layout 7 (Camera with Panel)"
        case .layout8: "Layout 8 (Two Up)"
        case .layout9: "Layout 9 (Title Card)"
        case .nextFocus: "Next Focus"
        case .startContent1: "Start Content 1"
        case .startContent2: "Start Content 2"
        case .mark: "Mark"
        case .redoFromHere: "Redo from Here"
        case .stop: "Stop Recording"
        }
    }

    /// Short label suitable for live feedback badges in the floating control strip.
    public var shortLabel: String {
        switch self {
        case .layout1: "Layout 1"
        case .layout2: "Layout 2"
        case .layout3: "Layout 3"
        case .layout4: "Layout 4"
        case .layout5: "Layout 5"
        case .layout6: "Layout 6"
        case .layout7: "Layout 7"
        case .layout8: "Layout 8"
        case .layout9: "Layout 9"
        case .nextFocus: "Next Focus"
        case .startContent1: "Content 1"
        case .startContent2: "Content 2"
        case .mark: "Mark"
        case .redoFromHere: "Redo"
        case .stop: "Stop"
        }
    }

    /// Corresponding `RecordCueKind` logged in `session.json`, or `nil` for `.stop`.
    public var cueKind: RecordCueKind? {
        switch self {
        case .layout1: .layout(number: 1)
        case .layout2: .layout(number: 2)
        case .layout3: .layout(number: 3)
        case .layout4: .layout(number: 4)
        case .layout5: .layout(number: 5)
        case .layout6: .layout(number: 6)
        case .layout7: .layout(number: 7)
        case .layout8: .layout(number: 8)
        case .layout9: .layout(number: 9)
        case .nextFocus: .focusNext
        case .startContent1: .contentStart(index: 0)
        case .startContent2: .contentStart(index: 1)
        case .mark: .mark
        case .redoFromHere: .redoFromHere
        case .stop: nil
        }
    }

    /// Default `⌃⌥` binding per Plan 82 lines 69–76.
    public var defaultChord: RecordGlobalCueChord {
        let ctrlOpt: ShortcutModifiers = [.control, .option]
        return switch self {
        case .layout1: RecordGlobalCueChord("1", ctrlOpt)
        case .layout2: RecordGlobalCueChord("2", ctrlOpt)
        case .layout3: RecordGlobalCueChord("3", ctrlOpt)
        case .layout4: RecordGlobalCueChord("4", ctrlOpt)
        case .layout5: RecordGlobalCueChord("5", ctrlOpt)
        case .layout6: RecordGlobalCueChord("6", ctrlOpt)
        case .layout7: RecordGlobalCueChord("7", ctrlOpt)
        case .layout8: RecordGlobalCueChord("8", ctrlOpt)
        case .layout9: RecordGlobalCueChord("9", ctrlOpt)
        case .nextFocus: RecordGlobalCueChord("tab", ctrlOpt)
        case .startContent1: RecordGlobalCueChord("[", ctrlOpt)
        case .startContent2: RecordGlobalCueChord("]", ctrlOpt)
        case .mark: RecordGlobalCueChord("m", ctrlOpt)
        case .redoFromHere: RecordGlobalCueChord("delete", ctrlOpt)
        case .stop: RecordGlobalCueChord(".", ctrlOpt)
        }
    }
}

/// Key combination for a system-wide Carbon hot key active only during Capture recording.
///
/// Requires at least one of Control, Option, or Command so a global recording cue never intercepts plain
/// typing in the application being demonstrated. Unlike in-app `ShortcutChord`, modified Tab (`⌃⌥Tab`) is
/// explicitly permitted.
public struct RecordGlobalCueChord: Codable, Hashable, Sendable {
    public let key: String
    public let modifiers: ShortcutModifiers

    public init(_ key: String, _ modifiers: ShortcutModifiers) {
        self.key = key.precomposedStringWithCanonicalMapping.lowercased()
        self.modifiers = modifiers
    }

    public init(_ shortcutChord: ShortcutChord) {
        self.init(shortcutChord.key, shortcutChord.modifiers)
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case modifiers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            try container.decode(String.self, forKey: .key),
            try container.decode(ShortcutModifiers.self, forKey: .modifiers)
        )
    }

    public var display: String {
        ShortcutChord(key, modifiers).display
    }

    /// True when the chord uses at least one non-Shift modifier (Control, Option, or Command) and maps to a valid
    /// macOS virtual key code for `RegisterEventHotKey`.
    public var isValid: Bool {
        let hasPrimaryModifier = modifiers.contains(.control)
            || modifiers.contains(.option)
            || modifiers.contains(.command)
        guard hasPrimaryModifier, modifiers.rawValue < 16 else { return false }
        // Avoid system Force Quit (`⌥⌘⎋`) and plain Command+Q/H/M/W system-critical chords.
        if modifiers.contains(.command) && modifiers.contains(.option) && key == "escape" {
            return false
        }
        if modifiers == .command && ["q", "h", "m", "w"].contains(key) {
            return false
        }
        return carbonKeyCode != nil
    }

    /// Carbon `RegisterEventHotKey` modifier bitmask (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if modifiers.contains(.command) { mask |= 1 << 8 }   // cmdKey (256)
        if modifiers.contains(.shift) { mask |= 1 << 9 }     // shiftKey (512)
        if modifiers.contains(.option) { mask |= 1 << 11 }   // optionKey (2048)
        if modifiers.contains(.control) { mask |= 1 << 12 }  // controlKey (4096)
        return mask
    }

    /// macOS virtual key code (`HIToolbox/Events.h` `kVK_*`) for `RegisterEventHotKey`, or `nil` if unsupported.
    public var carbonKeyCode: UInt32? {
        if key.hasPrefix("code-"), let code = UInt32(key.dropFirst(5)), code < 128 {
            return code
        }
        return Self.ansiKeyCodes[key]
    }

    private static let ansiKeyCodes: [String: UInt32] = [
        // Letters (ANSI)
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "k": 0x28,
        "n": 0x2D, "m": 0x2E,
        // Digits
        "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19, "7": 0x1A,
        "8": 0x1C, "0": 0x1D,
        // Punctuation & symbols
        "=": 0x18, "-": 0x1B, "]": 0x1E, "[": 0x21, "'": 0x27, ";": 0x29, "\\": 0x2A, ",": 0x2B,
        "/": 0x2C, ".": 0x2F, "`": 0x32,
        // Named keys
        "return": 0x24, "tab": 0x30, "space": 0x31, "delete": 0x33, "escape": 0x35,
        "forward-delete": 0x75, "home": 0x73, "end": 0x77, "page-up": 0x74, "page-down": 0x79,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        // Function keys
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62,
        "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F, "f13": 0x69, "f14": 0x6B,
        "f15": 0x71, "f16": 0x6A, "f17": 0x40, "f18": 0x4F, "f19": 0x50, "f20": 0x5A,
    ]
}

/// Separate, user-editable, toggleable profile for global recording cue keys (`⌃⌥` defaults).
public struct RecordGlobalCueProfile: Codable, Equatable, Sendable {
    public struct Override: Codable, Equatable, Sendable {
        public let chord: RecordGlobalCueChord?

        public init(chord: RecordGlobalCueChord?) {
            self.chord = chord
        }
    }

    public static let currentVersion = 1

    public let version: Int
    public var enabled: Bool
    public var overrides: [String: Override]

    public init(enabled: Bool = true, overrides: [String: Override] = [:]) {
        self.version = Self.currentVersion
        self.enabled = enabled
        self.overrides = overrides
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case enabled
        case overrides
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        overrides = try container.decodeIfPresent([String: Override].self, forKey: .overrides) ?? [:]
    }

    /// Active chord for `action`, or `nil` when explicitly disabled.
    public func binding(for action: RecordCueAction) -> RecordGlobalCueChord? {
        if let override = overrides[action.rawValue] {
            return override.chord
        }
        return action.defaultChord
    }

    /// Sets or disables (`chord == nil`) a single global cue binding.
    public mutating func set(_ chord: RecordGlobalCueChord?, for action: RecordCueAction) {
        overrides[action.rawValue] = Override(chord: chord)
    }

    /// Restores a single global cue binding to its default `⌃⌥` chord.
    public mutating func reset(_ action: RecordCueAction) {
        overrides[action.rawValue] = nil
    }

    /// Restores all global cue bindings to defaults (preserving `enabled`).
    public mutating func resetAllBindings() {
        overrides = [:]
    }

    /// Returns other `RecordCueAction`s currently bound to `chord`.
    public func conflicts(for chord: RecordGlobalCueChord, assigning action: RecordCueAction) -> [RecordCueAction] {
        RecordCueAction.allCases.filter { other in
            other != action && binding(for: other) == chord
        }
    }

    /// Active `(action, chord)` bindings to register when recording begins. Empty when `enabled == false`.
    public func activeBindings() -> [(action: RecordCueAction, chord: RecordGlobalCueChord)] {
        guard enabled else { return [] }
        return RecordCueAction.allCases.compactMap { action in
            guard let chord = binding(for: action), chord.isValid else { return nil }
            return (action, chord)
        }
    }

    /// Validates profile version, override keys, modifier/keyCode validity, and duplicate global chords.
    public func validationProblems() -> [String] {
        if version != Self.currentVersion {
            return ["Unsupported global cue profile version \(version)."]
        }
        var problems: [String] = []
        for key in overrides.keys.sorted() {
            guard let action = RecordCueAction(rawValue: key) else {
                problems.append("Unknown global cue action \(key).")
                continue
            }
            guard let chord = overrides[key]?.chord else { continue }
            if !chord.isValid {
                problems.append("\(action.title) requires Control, Option, or Command with a supported key.")
                continue
            }
            for conflict in conflicts(for: chord, assigning: action) {
                problems.append("\(action.title) conflicts with \(conflict.title) for \(chord.display).")
            }
        }
        return problems
    }
}
