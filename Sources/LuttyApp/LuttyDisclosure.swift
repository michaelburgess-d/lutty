import LuttyCore
import SwiftUI

/// A collapsible inspector section. Every subtitle in every inspector is one of these.
///
/// A `section` is a pane's subtitle: a slight gap above, the title with a chevron at the trailing edge, a thin bar
/// across the pane under the title, then its content while open. A `group` sits inside a section: a smaller title
/// with its chevron first and no bar.
///
/// Each disclosure has a stable `id`. Whether it is open is saved per person in `LuttySettings`, so a section
/// stays as it was left across tabs and launches. An id never toggled uses `defaultExpanded`. A caller that drives
/// the state itself, such as a search that opens the matching groups, passes `expanded`; while it does, the saved
/// state is neither read nor changed. `revealed` opens the section without changing either state, for a tutorial
/// step or a jump that targets a control inside it.
///
/// Plan 57: every id is in `LuttySectionRegistry`, which is how the masthead chevron and Reset UI reach sections
/// that are not mounted. Sections start collapsed. A section reports whether it is open by choice to the
/// inspector's `LuttySectionTracker`, and one bound through `expanded:` applies Collapse All, Expand All and
/// Reset UI to its binding while mounted.
struct LuttyDisclosure<Content: View>: View {
    enum Level {
        case section, group
    }

    let title: String
    let id: String
    var systemImage: String?
    /// Short text at the end of the title row, such as a count. VoiceOver reads it with the title.
    var detail: String?
    /// Shows a small spinner in the title row, such as while a list loads.
    var busy = false
    var level = Level.section
    var defaultExpanded = LuttySectionRegistry.defaultExpanded
    /// Overrides the saved state while set.
    var expanded: Binding<Bool>?
    /// Holds the section open while true, whatever its state.
    var revealed = false
    /// Keeps the title from opening or closing the section, such as while a tool inside it is in use.
    var locked = false
    private var accessory: AnyView?
    private var resetConfig: ResetConfig?
    @ViewBuilder let content: () -> Content
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.luttySectionTracker) private var tracker
    /// This mounted disclosure's key in the tracker.
    @StateObject private var token = LuttySectionReportToken()

    private struct ResetConfig {
        let title: String
        let detail: String
        let disabled: Bool
        let shortcut: ShortcutAction?
        let action: () -> Void
    }

    init(_ title: String, id: String, systemImage: String? = nil, detail: String? = nil, busy: Bool = false,
         level: Level = .section, defaultExpanded: Bool = LuttySectionRegistry.defaultExpanded,
         expanded: Binding<Bool>? = nil, revealed: Bool = false, locked: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.id = id
        self.systemImage = systemImage
        self.detail = detail
        self.busy = busy
        self.level = level
        self.defaultExpanded = defaultExpanded
        self.expanded = expanded
        self.revealed = revealed
        self.locked = locked
        self.content = content
    }

    /// Controls at the end of the title row, before the chevron, such as a reset button. They are not part of the
    /// title's click area.
    func accessory<Accessory: View>(@ViewBuilder _ accessory: () -> Accessory) -> LuttyDisclosure {
        var copy = self
        copy.accessory = AnyView(accessory())
        return copy
    }

    /// Per-subheading reset icon rendered after any accessory and immediately before the trailing chevron on
    /// sections, or at the trailing edge of group headers.
    func resetAction(
        title: String,
        detail: String,
        disabled: Bool,
        shortcut: ShortcutAction? = nil,
        action: @escaping () -> Void
    ) -> LuttyDisclosure {
        var copy = self
        copy.resetConfig = ResetConfig(
            title: title,
            detail: detail,
            disabled: disabled,
            shortcut: shortcut,
            action: action
        )
        return copy
    }

    /// Open by choice: the bound or saved state, ignoring a reveal.
    private var intended: Bool {
        expanded?.wrappedValue ?? settings.isSectionExpanded(id, default: defaultExpanded)
    }

    private var isExpanded: Bool { revealed || intended }

    /// What the masthead chevron counts: open by choice, and never a tool such as Retouch.
    private var reportsOpen: Bool {
        intended && LuttySectionRegistry.entry(id)?.storage != .tool
    }

    var body: some View {
        let open = isExpanded
        let section = level == .section
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Button(action: toggle) {
                    HStack(spacing: 7) {
                        if !section { chevron(open) }
                        if let systemImage {
                            Image(systemName: systemImage).foregroundStyle(LuttyTheme.secondary)
                        }
                        Text(title)
                            .font(section ? LuttyTheme.sectionFont : LuttyTheme.secondaryFont.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 6)
                        if busy { ProgressView().controlSize(.small) }
                        if let detail {
                            Text(detail)
                                .font(LuttyTheme.secondaryFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: section ? 28 : 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(locked)
                .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                .accessibilityHint(open ? "Collapses this section." : "Expands this section.")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lutty.disclosure.\(id)")
                if let accessory { accessory }
                if let reset = resetConfig {
                    LuttyDisclosureResetButton(
                        id: id,
                        section: section,
                        title: reset.title,
                        detail: reset.detail,
                        disabled: reset.disabled,
                        shortcut: reset.shortcut,
                        action: reset.action
                    )
                }
                if section {
                    // The same toggle as the title, so the chevron stays at the trailing edge past any accessory.
                    Button(action: toggle) {
                        chevron(open).frame(width: 16, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(locked)
                    .accessibilityHidden(true)
                }
            }
            if section {
                Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            if open {
                VStack(alignment: .leading, spacing: section ? 10 : 8, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, section ? 11 : 6)
            }
        }
        .padding(.top, section ? 6 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onAppear { report() }
        .onChange(of: reportsOpen) { report() }
        .onDisappear { tracker?.remove(token.id) }
        .onChange(of: settings.sectionCommand) { _, command in apply(command) }
    }

    /// Only top-level sections steer the chevron; a group inside a collapsed section is not on screen.
    private func report() {
        guard level == .section else { return }
        tracker?.report(token.id, id: id, open: reportsOpen)
    }

    /// Collapse All, Expand All or Reset UI for a binding the registry cannot write. Saved state is written already.
    private func apply(_ command: LuttySectionCommand?) {
        guard let command, let expanded, command.applies(to: id), expanded.wrappedValue != command.expanded else {
            return
        }
        withAnimation(.easeInOut(duration: 0.16)) { expanded.wrappedValue = command.expanded }
    }

    private func chevron(_ open: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 12)
    }

    private func toggle() {
        // A revealed section is held open, so a click would only change what it returns to.
        guard !revealed else { return }
        let next = !isExpanded
        withAnimation(.easeInOut(duration: 0.16)) {
            if let expanded {
                expanded.wrappedValue = next
            } else {
                settings.setSections([id], expanded: next)
            }
        }
    }
}

private struct LuttyDisclosureResetButton: View {
    let id: String
    let section: Bool
    let title: String
    let detail: String
    let disabled: Bool
    let shortcut: ShortcutAction?
    let action: () -> Void
    @StateObject private var hover = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: section ? 11.5 : 10.5, weight: .medium))
                .foregroundStyle(!disabled && hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: section ? 22 : 20, height: section ? 24 : 20)
                .background {
                    if !disabled && hover.isHovered {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.28 : 0.85)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityIdentifier("lutty.disclosure.reset.\(id)")
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}
