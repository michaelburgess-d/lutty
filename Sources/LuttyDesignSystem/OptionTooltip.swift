import AppKit
import LuttyCore
import SwiftUI

extension View {
    package func optionTooltip(_ title: String, detail: String, placement: TooltipPlacement = .automatic,
                               action: ShortcutAction? = nil, also: ShortcutAction? = nil) -> some View {
        modifier(OptionTooltip(title: title, detail: detail, placement: placement,
                               keys: [action, also].compactMap { $0.map { .action($0) } }))
    }

    /// For a control whose key isn't a command people can change.
    package func optionTooltip(_ title: String, detail: String, placement: TooltipPlacement = .automatic,
                               key: ControlKey?) -> some View {
        modifier(OptionTooltip(title: title, detail: detail, placement: placement, keys: key.map { [$0] } ?? []))
    }

    /// For a control with several keys, such as a slider that two keys step.
    package func optionTooltip(_ title: String, detail: String, placement: TooltipPlacement = .automatic,
                               keys: [ControlKey]) -> some View {
        modifier(OptionTooltip(title: title, detail: detail, placement: placement, keys: keys))
    }

    /// For a control that already draws its key: the tooltip and the guide leave it out, and VoiceOver still hears it.
    package func optionTooltip(_ title: String, detail: String, drawnKey: ControlKey?) -> some View {
        modifier(OptionTooltip(title: title, detail: detail, placement: .automatic, keys: drawnKey.map { [$0] } ?? [],
                               drawsKey: true))
    }
}

private struct OptionTooltip: ViewModifier {
    let title: String
    let detail: String
    let placement: TooltipPlacement
    /// The keys that do what the control does.
    let keys: [ControlKey]
    var drawsKey = false
    @StateObject private var anchor = TooltipAnchor()
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.luttyTooltipsSuppressed) private var tooltipsSuppressed
    @Environment(\.luttyDisabledReason) private var disabledReason
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .background {
                TooltipAnchorView(anchor: anchor, keys: drawsKey ? [] : keys, enabled: enabled).allowsHitTesting(false)
            }
            .onHover { inside in
                if inside { show(keyboard: false) }
                else { anchor.dismiss(keyboard: false) }
            }
            .onChange(of: focused) { _, focused in
                if focused, NSApp.currentEvent?.type == .keyDown { show(keyboard: true) }
                if !focused { anchor.dismiss(keyboard: true) }
            }
            .onDisappear { anchor.dismiss() }
            .accessibilityHint(spokenHint)
            .preference(key: DisabledControlKeys.self, value: disabledReason == nil ? [] : spokenKey.map { [$0] } ?? [])
    }

    private var spokenKey: String? { keys.lazy.compactMap(\.display).first }

    /// The detail, or why the control is off, with the key in words, since the drawn key is never read out.
    private var spokenHint: String {
        SpokenShortcut.hint(disabledReason ?? detail, shortcut: spokenKey)
    }

    private func show(keyboard: Bool) {
        // `luttyDisabled(reason:)` shows the reason from outside the disabled control.
        guard disabledReason == nil else { return }
        let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDistinctDetail = !trimmedDetail.isEmpty
            && trimmedDetail.caseInsensitiveCompare(trimmedTitle) != .orderedSame
        guard hasDistinctDetail || (!keys.isEmpty && !drawsKey) else { return }
        guard !tooltipsSuppressed, let view = anchor.view, let window = view.window else { return }
        OptionTooltips.controller(for: window).schedule(anchor.id, view: view, title: title,
            detail: hasDistinctDetail ? detail : "",
            placement: placement, keys: drawsKey ? [] : keys, keyboard: keyboard, reduceMotion: reduceMotion)
    }
}

/// The keys of the controls inside a `luttyDisabled(reason:)`, whose own hint covers theirs.
private struct DisabledControlKeys: PreferenceKey {
    static let defaultValue: [String] = []

    static func reduce(value: inout [String], nextValue: () -> [String]) { value += nextValue() }
}

/// The tooltip and spoken hint for `luttyDisabled(reason:)`. It sits outside the disabled control, so hovering it
/// still explains why nothing happens.
struct LuttyDisabledReasonTooltip: ViewModifier {
    let title: String
    let reason: String?
    @StateObject private var anchor = TooltipAnchor()
    /// The key of the one control inside. A group's keys belong to its parts.
    @StateObject private var key = ValueBox<String?>(nil)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.luttyTooltipsSuppressed) private var tooltipsSuppressed

    init(title: String, reason: String?) {
        self.title = title
        self.reason = reason
    }

    func body(content: Content) -> some View {
        content
            .background { TooltipAnchorView(anchor: anchor, keys: [], enabled: true).allowsHitTesting(false) }
            .onHover { inside in
                if inside { show() } else { anchor.dismiss(keyboard: false) }
            }
            .onChange(of: reason) { _, _ in anchor.dismiss() }
            .onDisappear { anchor.dismiss() }
            .onPreferenceChange(DisabledControlKeys.self) { keys in
                let only = keys.count == 1 ? keys[0] : nil
                if key.value != only { key.value = only }
            }
            .modifier(OptionalAccessibilityHint(hint: reason.map { SpokenShortcut.hint($0, shortcut: key.value) }))
    }

    private func show() {
        guard let reason, !tooltipsSuppressed, let view = anchor.view, let window = view.window else { return }
        OptionTooltips.controller(for: window).schedule(
            anchor.id, view: view, title: title, detail: reason,
            placement: .automatic, keys: ShortcutAnchors.onlyKeys(inside: view), keyboard: false, reduceMotion: reduceMotion)
    }
}

/// Adds a hint only when there is one, so an enabled control keeps its own. Branching on the hint instead would
/// rebuild the control each time it was enabled. macOS 14 can't switch a hint off, so there the reason is spoken only
/// by controls with an `optionTooltip`, which reads it from the environment.
private struct OptionalAccessibilityHint: ViewModifier {
    let hint: String?

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.accessibilityHint(Text(hint ?? ""), isEnabled: hint != nil)
        } else {
            content
        }
    }
}

@MainActor
private final class TooltipAnchor: ObservableObject {
    let id = UUID()
    weak var view: NSView?

    func dismiss(keyboard: Bool? = nil) {
        guard let window = view?.window else { return }
        OptionTooltips.controller(for: window, create: false)?.dismiss(id, keyboard: keyboard)
    }
}

private struct TooltipAnchorView: NSViewRepresentable {
    let anchor: TooltipAnchor
    let keys: [ControlKey]
    let enabled: Bool

    func makeNSView(context: Context) -> ShortcutAnchorView { ShortcutAnchorView() }

    func updateNSView(_ view: ShortcutAnchorView, context: Context) {
        anchor.view = view
        view.update(keys: keys, enabled: enabled)
    }
}

@MainActor
package enum OptionTooltips {
    private static let windows = NSMapTable<NSWindow, OptionTooltipWindow>.weakToStrongObjects()

    package static func availableScreen(_ screen: CGRect, content: CGRect) -> CGRect {
        let right = min(screen.maxX, content.maxX - LuttyTheme.railWidth)
        return CGRect(x: screen.minX, y: screen.minY, width: max(0, right - screen.minX), height: screen.height)
    }

    package static func dismissAll() {
        for case let controller as OptionTooltipWindow in windows.objectEnumerator()?.allObjects ?? [] {
            controller.dismiss()
        }
    }

    fileprivate static func controller(for window: NSWindow) -> OptionTooltipWindow {
        if let existing = windows.object(forKey: window) { return existing }
        let controller = OptionTooltipWindow(owner: window)
        windows.setObject(controller, forKey: window)
        return controller
    }

    fileprivate static func controller(for window: NSWindow, create: Bool) -> OptionTooltipWindow? {
        create ? controller(for: window) : windows.object(forKey: window)
    }
}

@MainActor
private final class OptionTooltipWindow {
    private weak var owner: NSWindow?
    private var panel: NSPanel?
    private var pending: Task<Void, Never>?
    private var id: UUID?
    private var keyboard = false
    private var monitor: Any?
    private var windowObservers: [any NSObjectProtocol] = []

    init(owner: NSWindow) { self.owner = owner }

    func schedule(_ id: UUID, view: NSView, title: String, detail: String, placement: TooltipPlacement,
                  keys: [ControlKey], keyboard: Bool, reduceMotion: Bool) {
        let preferences = LuttyDesignPreferences.shared.tooltips
        guard preferences.visibility != .off else { return }
        if id == self.id && self.keyboard { return }
        dismiss()
        self.id = id
        self.keyboard = keyboard

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                .leftMouseDragged, .rightMouseDragged, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown && self.keyboard && event.keyCode != 53 { return event }
            self.dismiss()
            return event
        }
        if let owner {
            windowObservers = [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification,
                               NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: owner, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss() }
                }
            }
        }

        pending = Task { [weak self, weak view] in
            if !keyboard { try? await Task.sleep(for: .seconds(preferences.delay)) }
            guard !Task.isCancelled, let self, let view, self.id == id else { return }
            let shortcut = keys.compactMap(\.display).joined(separator: "  ")
            guard self.show(view: view, title: title, detail: detail, shortcut: shortcut, placement: placement) else {
                self.dismiss()
                return
            }
            guard !keyboard, preferences.visibility == .timed else { return }
            try? await Task.sleep(for: .seconds(preferences.duration))
            guard !Task.isCancelled, self.id == id else { return }
            if reduceMotion {
                self.dismiss(id)
                return
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = TooltipPreferences.fadeDuration
                self.panel?.animator().alphaValue = 0
            }, completionHandler: nil)
            try? await Task.sleep(for: .seconds(TooltipPreferences.fadeDuration))
            if !Task.isCancelled { self.dismiss(id) }
        }
    }

    func dismiss(_ id: UUID? = nil, keyboard: Bool? = nil) {
        if let id, id != self.id { return }
        if let keyboard, keyboard != self.keyboard { return }
        pending?.cancel()
        pending = nil
        self.id = nil
        self.keyboard = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for token in windowObservers { NotificationCenter.default.removeObserver(token) }
        windowObservers.removeAll()
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
    }

    private func show(view: NSView, title: String, detail: String, shortcut: String,
                      placement: TooltipPlacement) -> Bool {
        guard let owner, owner === view.window, owner.isKeyWindow, !view.bounds.isEmpty else { return false }
        let anchor = owner.convertToScreen(view.convert(view.bounds, to: nil))
        let midpoint = CGPoint(x: anchor.midX, y: anchor.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(midpoint) }) ?? owner.screen else { return false }
        let content = owner.convertToScreen(owner.contentLayoutRect)
        let available = OptionTooltips.availableScreen(screen.visibleFrame, content: content)
        guard !available.isEmpty,
              let width = TooltipLayout.maxWidth(for: anchor, in: available, placement: placement) else { return false }
        let tip = NSHostingView(rootView: VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                if !shortcut.isEmpty {
                    Text(shortcut)
                        .font(LuttyTheme.captionFont.weight(.medium).monospaced())
                        .foregroundStyle(LuttyTheme.accent)
                }
            }
            if !detail.isEmpty {
                Text(detail)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(3)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(width: width, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.raised)
                .overlay(
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .strokeBorder(LuttyTheme.divider)
                )
        }
        .preferredColorScheme(.dark))
        guard let bounds = TooltipLayout.frame(size: tip.fittingSize, for: anchor, in: available,
                                               placement: placement) else { return false }
        let window = panel ?? NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = true
        window.isReleasedWhenClosed = false
        window.contentView = tip
        window.alphaValue = 1
        window.setFrame(bounds, display: true)
        owner.addChildWindow(window, ordered: .above)
        panel = window
        return true
    }
}
