import AppKit
import Combine
import LuttyCore
import LuttyDesignSystem
import SwiftUI

// The shortcut guide `?` opens: a panel with every key that works on this screen, and a badge on each control that
// has one. Pressing `?` again leaves the badges, and once more closes it.

@MainActor
final class ShortcutGuideModel: ObservableObject {
    /// What fills the window. Each place draws the panel only for itself.
    enum Place { case workspace, camera, finish }
    enum Stage { case closed, panel, badges }

    struct Screen {
        let place: Place
        weak var window: NSWindow?
        let guide: () -> ShortcutGuide
        /// Runs a key that was clicked in the panel.
        let run: (ShortcutGuide.Key) -> Void
        /// Fires when the keys may have changed.
        let changes: [AnyPublisher<Void, Never>]
    }

    @Published private(set) var stage = Stage.closed
    @Published private(set) var guide: ShortcutGuide?
    private(set) var screen: Screen?
    /// The panel as it is on screen. Badges stay out of it, and a click in it isn't a click on a control.
    fileprivate weak var panelView: NSView?

    private let badges = ShortcutBadgeWindow()
    private var changes: AnyCancellable?
    private var clickMonitor: Any?
    private var observers: [any NSObjectProtocol] = []

    var isOpen: Bool { stage != .closed }

    func isShowing(_ place: Place) -> Bool { stage == .panel && screen?.place == place }

    /// Panel and badges, then badges alone, then nothing.
    func toggle(_ screen: Screen) {
        switch stage {
        case .closed: open(screen)
        case .panel:
            stage = .badges
            refresh()
            luttyAnnounce("Shortcut list closed. Keys are still shown on the controls.", group: "shortcutGuide")
        case .badges: close()
        }
    }

    private func open(_ screen: Screen) {
        guard let window = screen.window, window.attachedSheet == nil, NSApp.modalWindow == nil,
              !(window.childWindows ?? []).contains(where: { $0.isVisible && $0.className.contains("Popover") }) else { return }
        OptionTooltips.dismissAll()
        // A focused slider or button would take its own keys before the ones the guide lists.
        if !NSApp.isFullKeyboardAccessEnabled { window.makeFirstResponder(nil) }
        self.screen = screen
        let guide = screen.guide()
        self.guide = guide
        stage = .panel
        watch(window)
        let count = guide.rows.count
        luttyAnnounce("\(guide.title). \(count) shortcuts.", group: "shortcutGuide")
    }

    /// - Parameter place: Closes the guide only if that is where it is open.
    func close(_ place: Place? = nil) {
        guard isOpen, place == nil || place == screen?.place else { return }
        stage = .closed
        guide = nil
        screen = nil
        changes = nil
        badges.hide()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        luttyAnnounce("Shortcuts closed.", group: "shortcutGuide")
    }

    /// Escape closes the guide before it does anything else.
    func takesEscape(_ event: NSEvent) -> Bool {
        guard isOpen, event.type == .keyDown, event.keyCode == 53, event.window === screen?.window else { return false }
        close()
        return true
    }

    /// A key ran a command. Only going to another tab or page leaves the guide open, so someone can look round.
    func ran(keepsOpen: Bool = false) {
        guard isOpen, !keepsOpen else { return }
        close()
    }

    fileprivate func run(_ key: ShortcutGuide.Key) {
        guard let run = screen?.run else { return }
        ran(keepsOpen: Self.keepsOpen(key.id))
        run(key)
    }

    static func keepsOpen(_ id: String) -> Bool { keepingOpen.contains(id) }

    private static let keepingOpen = Set(([.showShortcuts] + TabPage.actions + Array(ShortcutContext.shortcutPages.keys))
        .map { KeyCommand.action($0).id } + ["camera.switchScreen"])

    /// Reads the keys again. The badges follow, and wait for the panel so none flashes up behind it.
    fileprivate func refresh() {
        guard let screen, let window = screen.window, isOpen else { return close() }
        let guide = screen.guide()
        if guide != self.guide { self.guide = guide }
        guard stage == .badges || panelView?.window != nil else { return }
        badges.show(guide, in: window) { [weak self] in
            guard let self, stage == .panel, let view = panelView, view.window != nil else { return nil }
            return view.convert(view.bounds, to: nil)
        }
    }

    private func watch(_ window: NSWindow) {
        changes = Publishers.MergeMany(screen?.changes ?? [])
            .throttle(for: .milliseconds(150), scheduler: DispatchQueue.main, latest: true)
            // Most of these fire just before the change.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.clicked(event)
            return event
        }
        let center = NotificationCenter.default
        observers = [
            // A sheet, a popover or the palette came up. Another app coming to the front is no reason to close.
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in if NSApp.isActive, NSApp.keyWindow != nil { self?.close() } }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            },
        ]
    }

    /// Clicking a control does what it always does, and closes the guide. Tabs and pages leave it open.
    private func clicked(_ event: NSEvent) {
        guard let window = screen?.window, event.window === window else { return }
        let point = event.locationInWindow
        if stage == .panel, let view = panelView, view.convert(view.bounds, to: nil).contains(point) { return }
        guard !ShortcutBadgeWindow.commands(at: point, in: window).contains(where: Self.keepsOpen) else { return }
        close()
    }
}

// MARK: - The project's window

@MainActor
extension Workspace {
    func toggleShortcutGuide() {
        guard !commandPalette.isPresented, projectSession.editingPauseReason == nil else { return }
        if !shortcutGuide.isOpen {
            endHeldPreviews()
            LuttySettings.shared.dismissTip(TimelyTipKind.shortcutGuide.rawValue)
        }
        if let desk = CameraDesk.loaded, desk.isOpen {
            desk.toggleShortcutGuide()
        } else if let finish = FinishScreen.loaded, finish.isOpen {
            finish.toggleShortcutGuide()
        } else {
            shortcutGuide.toggle(shortcutGuideScreen)
        }
    }

    /// The person's key for the guide, on a screen that handles its own keys.
    func isGuideKey(_ event: NSEvent) -> Bool {
        guard !event.isARepeat, let press = ShortcutRouter.press(event), !press.typing else { return false }
        return !Set(LuttySettings.shared.shortcuts.bindings(for: .showShortcuts)).isDisjoint(with: press.chords)
    }

    private var shortcutGuideScreen: ShortcutGuideModel.Screen {
        var changes = [objectWillChange.eraseToAnyPublisher(), LuttySettings.shared.objectWillChange.eraseToAnyPublisher(),
                       cull.objectWillChange.eraseToAnyPublisher()]
        if collectionsLoaded { changes.append(collections.objectWillChange.eraseToAnyPublisher()) }
        if clipsLoaded { changes.append(clips.objectWillChange.eraseToAnyPublisher()) }
        if let loadedRecord { changes.append(loadedRecord.objectWillChange.eraseToAnyPublisher()) }
        return .init(place: .workspace, window: previewWindow, guide: { [weak self] in
            self?.currentShortcutGuide() ?? ShortcutGuide(title: "Shortcuts", onScreen: [])
        }, run: { [weak self] key in
            guard let self else { return }
            switch key.command {
            case .action(let action): performShortcutFromGuide(action)
            case .fixed(let fixed): perform(fixed, chord: key.chord)
            case nil: break
            }
        }, changes: changes)
    }

    private func currentShortcutGuide() -> ShortcutGuide {
        // A tab this project leaves out has no key here. Before a project is open they are only unavailable.
        let hidden = hasActiveProject ? Set(ShortcutAction.allCases.filter {
            tabShortcutBlockedReason(for: $0) != nil || (TabPage.actions.contains($0) && tabPageUnavailableReason($0) != nil)
        }) : []
        return ShortcutGuide(context: shortcutContext, profile: LuttySettings.shared.shortcuts,
                             place: collectionsActive ? "Collections" : clipsActive ? "Clip Sequence" : cullActive ? "Cull" : page.railPage.railLabel(for: activeTabPolicy), hidden: hidden) { [self] action in
            tabShortcutBlockedReason(for: action) ?? keyUnavailableReason(action)
        }
    }

    /// Ends a held comparison and a style being tried, which would otherwise stay on once something else has the keyboard.
    func endHeldPreviews() {
        shortcuts.cancelHeld()
        compareMode = nil
        StyleTileHoverController.shared.cancel(in: self)
        TextPresetHoverPreviewHost.shared.cancel()
        retouchSession.optionKeyHeld = false
        retouchSession.spacePanHeld = false
        OptionTooltips.dismissAll()
    }
}

// MARK: - The panel

/// Covers the inspector's body with the panel while the guide is open.
struct ShortcutGuideCover: ViewModifier {
    @ObservedObject var model: ShortcutGuideModel

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(model.isShowing(.workspace))
            .overlay {
                if model.isShowing(.workspace) {
                    ShortcutGuidePanel(model: model, coversInspector: true).background(LuttyTheme.inspector)
                }
            }
    }
}

/// The same panel over the edge of a screen that has no inspector to cover.
struct ShortcutGuideFloat: View {
    @ObservedObject var model: ShortcutGuideModel
    let place: ShortcutGuideModel.Place

    var body: some View {
        if model.isShowing(place) {
            let shape = RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
            ShortcutGuidePanel(model: model, coversInspector: false)
                .background(LuttyTheme.inspector, in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(LuttyTheme.divider))
                .shadow(color: .black.opacity(0.4), radius: 16, y: 4)
                .frame(width: LuttyTheme.inspectorMinWidth)
                .padding(10)
        }
    }
}

private struct ShortcutGuidePanel: View {
    @ObservedObject var model: ShortcutGuideModel
    let coversInspector: Bool
    @EnvironmentObject private var workspace: Workspace
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        if let guide = model.guide {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(guide.title)
                        .font(LuttyTheme.sectionFont)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($headingFocused)
                    Spacer(minLength: 0)
                    LuttyCloseButton(label: "Close Shortcuts", detail: "Escape does the same.",
                                     accessibilityIdentifier: "lutty.shortcuts.close", action: { model.close() })
                }
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.vertical, 8)
                LuttyDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        list("On This Screen", guide.onScreen)
                        list("Everywhere", guide.everywhere)
                    }
                    .padding(.horizontal, LuttyTheme.paneInset - 6)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Another tab's keys start from the top.
                .id(guide.title)
                LuttyDivider()
                foot
            }
            .foregroundStyle(LuttyTheme.primary)
            .background { PanelProbe(model: model) }
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(guide.title)
            .accessibilityIdentifier("lutty.shortcuts.guide")
            .onAppear { headingFocused = true }
        }
    }

    @ViewBuilder private func list(_ title: String, _ sections: [ShortcutGuide.Section]) -> some View {
        if !sections.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .padding(.horizontal, 6)
                    .accessibilityAddTraits(.isHeader)
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(section.title.uppercased())
                            .font(LuttyTheme.eyebrowFont)
                            .tracking(0.6)
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 2)
                            .accessibilityLabel(section.title)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in
                            ShortcutGuideRow(row: row) { model.run($0) }
                        }
                    }
                }
            }
        }
    }

    private var foot: some View {
        HStack(spacing: 8) {
            Text(again)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if model.screen?.place == .workspace {
                Button("Customise…") {
                    model.close()
                    workspace.customiseShortcuts()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .fixedSize()
                .optionTooltip("Customise Shortcuts", detail: "Change any of these keys in Settings.")
                .accessibilityIdentifier("lutty.shortcuts.customise")
            }
        }
        .padding(.horizontal, LuttyTheme.paneInset)
        .padding(.vertical, 8)
    }

    private var again: String {
        let outcome = coversInspector ? "see keys on the inspector" : "keep only the keys on the controls"
        return ShortcutAction.showShortcuts.keyText.map { "Press \($0) again to \(outcome)." } ?? ""
    }
}

/// One command, or a few that belong together: the name, then its keys.
private struct ShortcutGuideRow: View {
    let row: ShortcutGuide.Row
    let run: (ShortcutGuide.Key) -> Void
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        if let key = row.single, row.unavailable == nil {
            Button { run(key) } label: {
                content.background {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(hover.isHovered ? LuttyTheme.elevated : .clear)
                }
            }
            .buttonStyle(.plain)
            .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
            .onHover { hover.isHovered = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.title)
            .accessibilityValue(spoken(row.keys))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { run(key) }
        } else if row.keys.count > 1, row.single == nil, row.unavailable == nil {
            content
                .accessibilityElement(children: .contain)
                .accessibilityLabel(row.title)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.title)
                .accessibilityValue([spoken(row.keys), row.unavailable].compactMap { $0 }.joined(separator: ". "))
        }
    }

    private var content: some View {
        // Nine keys beside a name would leave it no room.
        let isLong = row.keys.count > 4
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(row.unavailable == nil ? LuttyTheme.primary : LuttyTheme.muted)
                    if let reason = row.unavailable {
                        Text(reason).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !isLong { caps }
            }
            if isLong { caps }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(minHeight: 26)
        .contentShape(Rectangle())
    }

    private var caps: some View {
        LuttyFlowLayout(spacing: 4) {
            ForEach(row.keys, id: \.chord) { key in
                let cap = LuttyKeyCap(key.chord.display, dimmed: key.unavailable != nil)
                if row.single == nil, !key.holds, key.unavailable == nil {
                    Button { run(key) } label: { cap.padding(.vertical, 3).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
                        // The taller target takes no room, so rows stay the same height.
                        .padding(.vertical, -3)
                        .accessibilityLabel(key.title)
                        .accessibilityValue(spoken([key]))
                } else {
                    cap
                }
            }
        }
        .fixedSize(horizontal: row.keys.count <= 4, vertical: false)
    }

    private func spoken(_ keys: [ShortcutGuide.Key]) -> String {
        keys.compactMap { SpokenShortcut.words(for: $0.chord.display) }.joined(separator: ", ")
    }
}

/// Tells the guide where its panel is.
private struct PanelProbe: NSViewRepresentable {
    let model: ShortcutGuideModel

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.model = model
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        weak var model: ShortcutGuideModel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            model?.panelView = self
            // Its place is only known once the window has been laid out.
            DispatchQueue.main.async { [weak self] in self?.model?.refresh() }
        }
    }
}
