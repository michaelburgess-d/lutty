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
/// state is neither read nor changed. `revealed` acts as a one-shot expand trigger when it flips true (`IDEAS #1`)
/// rather than a permanent collapse lock: the user can always collapse the section via its header or Collapse All.
///
/// Plan 57: every id is in `LuttySectionRegistry`, which is how the masthead chevron and Reset UI reach sections
/// that are not mounted. Sections start collapsed, except on a tab's first visit, when the disclosure that is its
/// starting section (plan 65 UX-014) saves itself as open the first time it appears; from then on the person's own
/// open and closed choices win, and Reset UI restores the starting section. Seeding never runs in a capture
/// session, never touches a section bound through `expanded:` or a tool section, and so never enters a mode. A
/// section reports whether it is open by choice to the inspector's `LuttySectionTracker`, and one bound through
/// `expanded:` applies Collapse All, Expand All and Reset UI to its binding while mounted.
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
    /// One-shot expand trigger (`IDEAS #1`): expands the section once when flipping true, without locking collapse.
    var revealed = false
    /// Optional Help topic ID or search query opened via `?` in the header (`UX-127`).
    var helpTopic: String? = nil
    private var accessory: AnyView?
    private var resetConfig: ResetConfig?
    @ViewBuilder let content: () -> Content
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.luttySectionTracker) private var tracker
    @Environment(\.luttyStartingSectionState) private var startingState
    @Environment(\.luttyCaptureSession) private var captureSession
    /// This mounted disclosure's key in the tracker.
    @StateObject private var token = LuttySectionReportToken()

    private struct ResetConfig {
        let title: String
        let detail: String
        /// What the reset restores, when the caller names it ("0", "the Presenter template"). The shared button
        /// then owns the standard tooltip wording instead of the caller's free-form `detail`.
        let target: String?
        let disabled: Bool
        let shortcut: ShortcutAction?
        let action: () -> Void
    }

    /// `locked` is retained as a no-op compatibility parameter while panel call sites drop it (`IDEAS #1`).
    init(_ title: String, id: String, systemImage: String? = nil, detail: String? = nil, busy: Bool = false,
         level: Level = .section, defaultExpanded: Bool = LuttySectionRegistry.defaultExpanded,
         expanded: Binding<Bool>? = nil, revealed: Bool = false, locked: Bool = false,
         helpTopic: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        _ = locked
        self.title = title
        self.id = id
        self.systemImage = systemImage
        self.detail = detail
        self.busy = busy
        self.level = level
        self.defaultExpanded = defaultExpanded
        self.expanded = expanded
        self.revealed = revealed
        self.helpTopic = helpTopic
        self.content = content
    }

    /// Optional `?` help link rendered in the title row before the reset button and chevron (`UX-127`).
    /// Opens Help filtered to `topic` without cancelling an active tutorial or committing any edit.
    func helpTopic(_ topic: String?) -> LuttyDisclosure {
        var copy = self
        copy.helpTopic = topic
        return copy
    }

    /// Controls at the end of the title row, before the chevron, such as a reset button. They are not part of the
    /// title's click area.
    func accessory<Accessory: View>(@ViewBuilder _ accessory: () -> Accessory) -> LuttyDisclosure {
        var copy = self
        copy.accessory = AnyView(accessory())
        return copy
    }

    /// Per-subheading reset icon rendered after any accessory and immediately before the trailing chevron on
    /// sections, or at the trailing edge of group headers. The icon is always shown: at the default it is dimmed
    /// and disabled with a "Nothing to reset" tooltip (`O-21`). Pass `target` to name what the reset restores, and
    /// the shared button words the tooltip as "Reset <thing> to <target>. ⌘Z restores it." (UXP-7); until a caller
    /// names its target, its `detail` is shown as written, because the shared component cannot invent one — some
    /// resets here are view or Settings resets, which ⌘Z does not restore.
    func resetAction(
        title: String,
        detail: String,
        target: String? = nil,
        disabled: Bool,
        shortcut: ShortcutAction? = nil,
        action: @escaping () -> Void
    ) -> LuttyDisclosure {
        var copy = self
        copy.resetConfig = ResetConfig(
            title: title,
            detail: detail,
            target: target,
            disabled: disabled,
            shortcut: shortcut,
            action: action
        )
        return copy
    }

    /// Open state: the bound or saved state. `revealed` triggers one-shot expansion without locking collapse (`IDEAS #1`).
    private var isExpanded: Bool {
        expanded?.wrappedValue ?? settings.isSectionExpanded(id, default: defaultExpanded)
    }

    /// What the masthead chevron counts: every non-tool section that is currently open.
    private var reportsOpen: Bool {
        isExpanded && LuttySectionRegistry.entry(id)?.storage != .tool
    }

    /// Resolved Help topic ID for the `?` link (`UX-127`): honours an explicit `helpTopic`, or automatically
    /// derives a default topic from top-level section ID prefixes (skipping `help.*` and `updates.*`).
    private var effectiveHelpTopic: String? {
        if let explicit = helpTopic {
            let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard level == .section else { return nil }
        return Self.defaultHelpTopic(for: id)
    }

    private static func defaultHelpTopic(for sectionID: String) -> String? {
        if sectionID.hasPrefix("help.") || sectionID.hasPrefix("updates.") {
            return nil
        }
        if sectionID == "media.cull" || sectionID.hasPrefix("media.cull.") {
            return "culling"
        }
        if sectionID.hasPrefix("media.") {
            return "media-library"
        }
        if sectionID == "styles.mask" || sectionID.hasPrefix("styles.mask.") {
            return "smart-masks"
        }
        if sectionID.hasPrefix("styles.") || sectionID.hasPrefix("styleLayers.") {
            return "styles-looks"
        }
        if sectionID == "picture.depth" || sectionID.hasPrefix("picture.depth.") {
            return "depth-blur-haze"
        }
        if sectionID.hasPrefix("picture.") {
            return "picture-crop"
        }
        if sectionID.hasPrefix("audio.") {
            return "audio-sound"
        }
        if sectionID.hasPrefix("text.") {
            return "text-captions"
        }
        if sectionID.hasPrefix("export.") {
            return "export"
        }
        if sectionID.hasPrefix("unify.") {
            return "unify-reels"
        }
        if sectionID.hasPrefix("batch.") {
            return "batch"
        }
        if sectionID.hasPrefix("workflows.") {
            return "workflows-automation"
        }
        if sectionID.hasPrefix("generation.") {
            return "ai-generation"
        }
        if sectionID.hasPrefix("record.composite.") {
            return "composite"
        }
        if sectionID.hasPrefix("record.") {
            return "record-stream"
        }
        if sectionID.hasPrefix("settings.shortcuts.") || sectionID.hasPrefix("settings.keys.") {
            return "keyboard-shortcuts"
        }
        if sectionID.hasPrefix("settings.") {
            return "settings-privacy"
        }
        return nil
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
                                .truncationMode(.middle)
                                .help(detail)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: section ? 28 : 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lutty.disclosure.\(id)")
                if let accessory { accessory }
                if let topic = effectiveHelpTopic {
                    LuttyDisclosureHelpButton(id: id, section: section, title: title, topic: topic)
                }
                if let reset = resetConfig {
                    LuttyDisclosureResetButton(
                        id: id,
                        section: section,
                        title: reset.title,
                        detail: reset.detail,
                        target: reset.target,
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
        .onAppear {
            report()
            seedStartingSectionIfNeeded()
            if !token.didCheckInitialReveal {
                token.didCheckInitialReveal = true
                token.lastRevealed = revealed
                if revealed {
                    expandOnceForReveal()
                }
            }
        }
        .onChange(of: revealed) { _, next in
            let wasRevealed = token.lastRevealed
            token.lastRevealed = next
            if next && !wasRevealed {
                expandOnceForReveal()
            }
        }
        .onChange(of: reportsOpen) { report() }
        // The stateful starting sections resolve once their tab has loaded (Record's permissions, say), which can
        // be after this section appeared; the seed is a no-op once the scope has any saved choice.
        .onChange(of: startingState) { _, _ in seedStartingSectionIfNeeded() }
        .onDisappear { tracker?.remove(token.id) }
        .onChange(of: settings.sectionCommand) { _, command in apply(command) }
    }

    /// First visit (UX-014): if this section is its scope's starting section and the scope has never been visited,
    /// save it as open. Capture sessions share the person's saved sections, so they never seed; a section bound
    /// through `expanded:` is driven by its caller, not the saved sets.
    private func seedStartingSectionIfNeeded() {
        guard level == .section, expanded == nil, !captureSession else { return }
        LuttySectionRegistry.seedStartingSectionIfFirstVisit(id: id, state: startingState, settings: settings)
    }

    /// Only top-level sections steer the chevron; a group inside a collapsed section is not on screen.
    private func report() {
        guard level == .section else { return }
        tracker?.report(token.id, id: id, open: reportsOpen)
    }

    /// Collapse All, Expand All or Reset UI for a binding the registry cannot write. Saved state is written
    /// already. Reset UI reopens the scope's starting section rather than collapsing everything (UX-014).
    private func apply(_ command: LuttySectionCommand?) {
        guard let command, let expanded, command.applies(to: id) else { return }
        let target = command.action == .reset
            ? LuttySectionRegistry.isStartingSection(id, state: startingState)
            : command.expanded
        guard expanded.wrappedValue != target else { return }
        withAnimation(.easeInOut(duration: 0.16)) { expanded.wrappedValue = target }
    }

    private func chevron(_ open: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 12)
    }

    /// One-shot expand when `revealed` turns true (`IDEAS #1`). Does not lock the disclosure against later collapse.
    private func expandOnceForReveal() {
        guard !isExpanded else { return }
        if let expanded {
            expanded.wrappedValue = true
        } else {
            settings.setSections([id], expanded: true)
        }
    }

    private func toggle() {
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
    let target: String?
    let disabled: Bool
    let shortcut: ShortcutAction?
    let action: () -> Void
    @StateObject private var hover = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    /// The one tooltip wording every section reset shares (UXP-7, `O-21`): at the default it says there is nothing
    /// to do; with a named target it says exactly what ⌘Z can bring back.
    private var tooltipDetail: String {
        if disabled { return "Nothing to reset" }
        guard let target else { return detail }
        let thing = title.hasPrefix("Reset ") ? String(title.dropFirst("Reset ".count)) : title
        return "Reset \(thing) to \(target). ⌘Z restores it."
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
        .accessibilityHint(tooltipDetail)
        .accessibilityIdentifier("lutty.disclosure.reset.\(id)")
        .optionTooltip(title, detail: tooltipDetail, action: shortcut)
    }
}

@MainActor
private final class LuttyDisclosureHelpHoverState: ObservableObject {
    @Published var isHovered = false
}

private struct LuttyDisclosureHelpButton: View {
    let id: String
    let section: Bool
    let title: String
    let topic: String
    @StateObject private var hover = LuttyDisclosureHelpHoverState()

    var body: some View {
        Button {
            OptionTooltips.dismissAll()
            LuttySettingsFocusBus.shared.openHelpTopic(topic)
        } label: {
            Image(systemName: "questionmark.circle")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: section ? 22 : 20, height: section ? 24 : 20)
                .background {
                    if hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hover.isHovered ? 1.0 : 0.8)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("Help for \(title)")
        .accessibilityHint("Opens Help filtered to \(title) without cancelling an active tutorial.")
        .accessibilityIdentifier("lutty.disclosure.help.\(id)")
        .optionTooltip("Help: \(title)", detail: "Open Help for \(title).")
    }
}
