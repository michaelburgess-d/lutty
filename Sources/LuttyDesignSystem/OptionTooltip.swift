import AppKit
import LuttyCore
import SwiftUI

extension View {
    package func optionTooltip(_ title: String, detail: String, placement: TooltipPlacement = .automatic,
                               action: ShortcutAction? = nil) -> some View {
        modifier(OptionTooltip(title: title, detail: detail, placement: placement, action: action))
    }
}

private struct OptionTooltip: ViewModifier {
    let title: String
    let detail: String
    let placement: TooltipPlacement
    let action: ShortcutAction?
    @StateObject private var anchor = TooltipAnchor()
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.luttyTooltipsSuppressed) private var tooltipsSuppressed

    func body(content: Content) -> some View {
        content
            .background { TooltipAnchorView(anchor: anchor).allowsHitTesting(false) }
            .onHover { inside in
                if inside { show(keyboard: false) }
                else { anchor.dismiss(keyboard: false) }
            }
            .onChange(of: focused) { _, focused in
                if focused, NSApp.currentEvent?.type == .keyDown { show(keyboard: true) }
                if !focused { anchor.dismiss(keyboard: true) }
            }
            .onDisappear { anchor.dismiss() }
            .accessibilityHint(detail)
    }

    private func show(keyboard: Bool) {
        let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDistinctDetail = !trimmedDetail.isEmpty
            && trimmedDetail.caseInsensitiveCompare(trimmedTitle) != .orderedSame
        guard hasDistinctDetail || action != nil else { return }
        guard !tooltipsSuppressed, let view = anchor.view, let window = view.window else { return }
        OptionTooltips.controller(for: window).schedule(anchor.id, view: view, title: title,
            detail: hasDistinctDetail ? detail : "",
            placement: placement, action: action, keyboard: keyboard, reduceMotion: reduceMotion)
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

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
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
                  action: ShortcutAction?, keyboard: Bool, reduceMotion: Bool) {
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
            let shortcut = action.flatMap { LuttyDesignPreferences.shared.shortcutDisplay(for: $0) }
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

    private func show(view: NSView, title: String, detail: String, shortcut: String?,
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
                if let shortcut {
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
