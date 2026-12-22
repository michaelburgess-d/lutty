import AppKit
import LuttyCore
import SwiftUI

// Shared focus, motion, announcement and disabled-reason behaviour. Every control uses these instead of its own.

// MARK: - Focus ring

extension View {
    /// The one focus ring: a neutral 1.5 pt outline, shown while a control that takes keys has focus.
    /// Pass the control's own corner radius. It never takes clicks and never changes layout.
    package func luttyFocusRing(_ focused: Bool, cornerRadius: CGFloat = LuttyTheme.controlCornerRadius) -> some View {
        modifier(LuttyFocusRing(focused: focused, cornerRadius: cornerRadius))
    }

    /// For a large area that takes focus by itself, such as a stage: the ring shows only when Tab brought focus there,
    /// not when a click or opening the page did.
    package func luttyKeyboardFocusRing(_ focused: Bool, cornerRadius: CGFloat = LuttyTheme.controlCornerRadius) -> some View {
        modifier(LuttyKeyboardFocusRing(focused: focused, cornerRadius: cornerRadius))
    }
}

private struct LuttyKeyboardFocusRing: ViewModifier {
    let focused: Bool
    let cornerRadius: CGFloat
    @StateObject private var arrival = Arrival()

    @MainActor
    private final class Arrival: ObservableObject {
        @Published var byKeyboard = false
    }

    func body(content: Content) -> some View {
        content
            .modifier(LuttyFocusRing(focused: focused && arrival.byKeyboard, cornerRadius: cornerRadius))
            .onChange(of: focused) { _, isFocused in
                let event = NSApp.currentEvent
                let tabKey: UInt16 = 48
                arrival.byKeyboard = isFocused && event?.type == .keyDown && event?.keyCode == tabKey
            }
    }
}

private struct LuttyFocusRing: ViewModifier {
    let focused: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(LuttyTheme.primary.opacity(contrast == .increased ? 1 : 0.65),
                                  lineWidth: contrast == .increased ? 2 : 1.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Focus for a pressable control that owns its button, menu or toggle: the shared ring in place of the system's.
    /// These take focus only from the keyboard, with Full Keyboard Access on, so a click never leaves a ring behind.
    /// Space presses the control, so it's kept from the app's shortcuts while the control has focus.
    package func luttyPressFocus(cornerRadius: CGFloat = LuttyTheme.controlCornerRadius) -> some View {
        modifier(LuttyPressFocus(cornerRadius: cornerRadius))
    }
}

private struct LuttyPressFocus: ViewModifier {
    let cornerRadius: CGFloat
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .luttyFocusRing(focused, cornerRadius: cornerRadius)
            .luttyOwnsKeys(.space, focused: focused)
    }
}

/// Focus for a `ButtonStyle`, whose body sits inside the button and can only read focus from the environment. The
/// system's own ring stays available until that says the button is focused, so focus is never invisible.
struct LuttyStyledButtonFocus: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.isFocused) private var focused

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
    }

    func body(content: Content) -> some View {
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        content
            .luttyFocusRing(focused && fullKeyboardAccess, cornerRadius: cornerRadius)
            .focusEffectDisabled(focused || !fullKeyboardAccess)
            .luttyOwnsKeys(.space, focused: focused && fullKeyboardAccess)
    }
}

// MARK: - Reduce Motion

/// `withAnimation` that makes the change without animation while Reduce Motion is on.
/// Use it for every animated state change; `Scripts/dev check` rejects a bare `withAnimation`.
@MainActor
package func luttyWithAnimation<Result>(
    _ animation: Animation? = .default,
    _ body: () throws -> Result
) rethrows -> Result {
    try withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation, body)
}

// MARK: - Keys that belong to the focused control

/// Keys a focused control uses itself, so the app's shortcuts must leave them alone.
package struct LuttyOwnedKeys: OptionSet, Hashable, Sendable {
    package let rawValue: Int

    package init(rawValue: Int) { self.rawValue = rawValue }

    package static let space = LuttyOwnedKeys(rawValue: 1 << 0)
    package static let returnKey = LuttyOwnedKeys(rawValue: 1 << 1)
    package static let arrows = LuttyOwnedKeys(rawValue: 1 << 2)
    /// Arrows with ⇧ or ⌥ only, for a control that leaves plain arrows to the app.
    package static let modifiedArrows = LuttyOwnedKeys(rawValue: 1 << 3)
    /// Delete and forward Delete.
    package static let delete = LuttyOwnedKeys(rawValue: 1 << 4)
    /// Digits and minus, for a control whose number can be typed over.
    package static let digits = LuttyOwnedKeys(rawValue: 1 << 5)
}

/// The keys claimed by whichever control has focus. `luttyOwnsKeys` writes it and `ShortcutRouter` reads it, so the
/// app's key monitor gives a focused control first refusal.
@MainActor
package final class KeyFocusRegistry {
    package static let shared = KeyFocusRegistry()

    private struct Claim {
        let keys: LuttyOwnedKeys
        /// The window that had the keyboard when the control took focus. A claim counts only while it still does.
        weak var window: NSWindow?
        let hadWindow: Bool
    }

    private var claims: [UUID: Claim] = [:]

    private init() {}

    /// Whether the focused control in the key window uses all of `key` itself.
    package func owns(_ key: LuttyOwnedKeys) -> Bool {
        guard !key.isEmpty, !claims.isEmpty else { return false }
        let keyWindow = NSApp?.keyWindow
        return claims.values.contains { claim in
            claim.keys.isSuperset(of: key) && (!claim.hadWindow || (claim.window != nil && claim.window === keyWindow))
        }
    }

    fileprivate func claim(_ id: UUID, keys: LuttyOwnedKeys) {
        guard !keys.isEmpty else { return release(id) }
        let window = NSApp?.keyWindow
        claims[id] = Claim(keys: keys, window: window, hadWindow: window != nil)
    }

    fileprivate func release(_ id: UUID) {
        claims[id] = nil
    }
}

private final class LuttyKeyClaimToken: ObservableObject {
    let id = UUID()
}

private struct LuttyOwnsKeys: ViewModifier {
    let keys: LuttyOwnedKeys
    let focused: Bool
    @StateObject private var token = LuttyKeyClaimToken()

    func body(content: Content) -> some View {
        content
            .onChange(of: focused ? keys : [], initial: true) { _, owned in
                KeyFocusRegistry.shared.claim(token.id, keys: owned)
            }
            .onDisappear { KeyFocusRegistry.shared.release(token.id) }
    }
}

extension View {
    /// While `focused`, keeps `keys` for this control instead of the app's shortcuts. Claim Space and Return only for
    /// things that are pressed, and arrows only for things arrows change.
    package func luttyOwnsKeys(_ keys: LuttyOwnedKeys, focused: Bool) -> some View {
        modifier(LuttyOwnsKeys(keys: keys, focused: focused))
    }
}

// MARK: - Announcements

/// Speaks a message through VoiceOver. Messages that arrive within 300 ms are joined and repeats are dropped, so one
/// action that reports in two places is heard once. `urgent` interrupts current speech: use it for failures.
/// Announce the start and end of progress, never each step. `group` names something that changes quickly, such as the
/// selected row: only its newest message is spoken.
@MainActor
package func luttyAnnounce(_ message: String, urgent: Bool = false, group: String? = nil) {
    LuttyAnnouncer.shared.say(message, urgent: urgent, group: group)
}

@MainActor
private final class LuttyAnnouncer {
    static let shared = LuttyAnnouncer()

    private var queue = AnnouncementQueue()
    private var pending: Task<Void, Never>?

    func say(_ message: String, urgent: Bool, group: String?) {
        queue.add(message, urgent: urgent, group: group)
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.flush()
        }
    }

    private func flush() {
        pending = nil
        guard let next = queue.take() else { return }
        var text = AttributedString(next.text)
        text.accessibilitySpeechAnnouncementPriority = next.urgent ? .high : .default
        AccessibilityNotification.Announcement(text).post()
    }
}

// MARK: - Disabled with a reason

private struct LuttyDisabledReasonKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Why the enclosing control is disabled. `luttyDisabled(reason:)` sets it and shows the tooltip; `optionTooltip`
    /// inside shows nothing of its own and speaks the reason as its hint.
    var luttyDisabledReason: String? {
        get { self[LuttyDisabledReasonKey.self] }
        set { self[LuttyDisabledReasonKey.self] = newValue }
    }
}

/// True when a disabled control inside draws its own disabled look, so `luttyDisabled(reason:)` must not dim it again.
private struct LuttyDrawsDisabledLookKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    /// Disables a control and says why: `reason` replaces its tooltip and its spoken hint. `nil` leaves it enabled.
    /// Say what to do: "Turn on Normalise Loudness to choose a target."
    package func luttyDisabled(reason: String?) -> some View {
        luttyDisabled(reason: reason, title: "Not available yet")
    }

    /// The same, with the control's name as the tooltip's title.
    package func luttyDisabled(reason: String?, title: String) -> some View {
        modifier(LuttyDisabled(reason: reason.flatMap { $0.isEmpty ? nil : $0 }, title: title))
    }

    /// The disabled look of a control that draws its own. `dims` is false for one that changes its colours instead.
    func luttyDisabledLook(enabled: Bool, dims: Bool = true) -> some View {
        opacity(enabled || !dims ? 1 : LuttyTheme.disabledOpacity)
            .preference(key: LuttyDrawsDisabledLookKey.self, value: !enabled)
    }
}

private struct LuttyDisabled: ViewModifier {
    let reason: String?
    let title: String
    @StateObject private var drawsOwnLook = BoolBox(false)

    func body(content: Content) -> some View {
        content
            // An enabled control inside a disabled group keeps the group's reason.
            .transformEnvironment(\.luttyDisabledReason) { if let reason { $0 = reason } }
            .disabled(reason != nil)
            .onPreferenceChange(LuttyDrawsDisabledLookKey.self) { drawsOwnLook.value = $0 }
            .opacity(reason != nil && !drawsOwnLook.value ? LuttyTheme.disabledOpacity : 1)
            .modifier(LuttyDisabledReasonTooltip(title: title, reason: reason))
    }
}
