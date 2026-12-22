import AppKit
import LuttyCore
import SwiftUI

/// A collapsible inspector section. Every subtitle in every inspector is one of these.
///
/// A `section` is a pane's subtitle: a gap above, the title with a trailing chevron, a thin bar across the pane
/// under the title, then its content while open. A `group` sits inside a section: a quieter secondary title with
/// a matching trailing chevron, no divider bar, and tighter vertical rhythm.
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
enum LuttyDisclosureLevel {
    case section, group
}

private struct LuttyDisclosureResetConfig {
    let title: String
    let detail: String
    /// What the reset restores, when the caller names it ("0", "the Presenter template"). The shared button
    /// then owns the standard tooltip wording instead of the caller's free-form `detail`.
    let target: String?
    let disabled: Bool
    let shortcut: ShortcutAction?
    let action: () -> Void
}

struct LuttyDisclosureCompareConfig {
    let active: Bool
    let disabled: Bool
    let help: String
    let onToggle: () -> Void
    /// The guided-tutorial step this compare icon carries, if any.
    var tutorialTarget: TutorialTarget? = nil
}

struct LuttyDisclosure<Content: View, Accessory: View>: View {
    typealias Level = LuttyDisclosureLevel

    let title: String
    let id: String
    var systemImage: String?
    /// Short text at the end of the title row, such as a count. VoiceOver reads it with the title.
    var detail: String?
    /// The whole text for the tooltip when `detail` is shortened. Nil shows `detail` there too.
    private var fullDetail: String?
    /// Shows a small spinner in the title row, such as while a list loads.
    var busy = false
    var level = Level.section
    var defaultExpanded = LuttySectionRegistry.defaultExpanded
    /// Overrides the saved state while set.
    var expanded: Binding<Bool>?
    /// One-shot expand trigger (`IDEAS #1`): expands the section once when flipping true, without locking collapse.
    var revealed = false
    private var accessoryView: Accessory?
    private var resetConfig: LuttyDisclosureResetConfig?
    private var compareConfig: LuttyDisclosureCompareConfig?
    @ViewBuilder let content: () -> Content
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.luttySectionTracker) private var tracker
    @Environment(\.luttyStartingSectionState) private var startingState
    @Environment(\.luttyCaptureSession) private var captureSession
    @Environment(\.luttySectionTint) private var sectionTint
    /// This mounted disclosure's key in the tracker.
    @StateObject private var token = LuttySectionReportToken()

    fileprivate init(
        _ title: String,
        id: String,
        systemImage: String?,
        detail: String?,
        busy: Bool,
        level: Level,
        defaultExpanded: Bool,
        expanded: Binding<Bool>?,
        revealed: Bool,
        accessoryView: Accessory?,
        resetConfig: LuttyDisclosureResetConfig?,
        compareConfig: LuttyDisclosureCompareConfig?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.id = id
        self.systemImage = systemImage
        self.detail = detail
        self.busy = busy
        self.level = level
        self.defaultExpanded = defaultExpanded
        self.expanded = expanded
        self.revealed = revealed
        self.accessoryView = accessoryView
        self.resetConfig = resetConfig
        self.compareConfig = compareConfig
        self.content = content
    }

    /// Controls at the end of the title row while expanded, before any reset button and chevron.
    /// They are not part of the title's click area.
    func accessory<NewAccessory: View>(@ViewBuilder _ accessory: () -> NewAccessory) -> LuttyDisclosure<Content, NewAccessory> {
        var copy = LuttyDisclosure<Content, NewAccessory>(
            title,
            id: id,
            systemImage: systemImage,
            detail: detail,
            busy: busy,
            level: level,
            defaultExpanded: defaultExpanded,
            expanded: expanded,
            revealed: revealed,
            accessoryView: accessory(),
            resetConfig: resetConfig,
            compareConfig: compareConfig,
            content: content
        )
        copy.fullDetail = fullDetail
        return copy
    }

    /// Shows `text` in the tooltip of a shortened `detail`, such as the whole name of a camera profile.
    func detailTooltip(_ text: String?) -> LuttyDisclosure<Content, Accessory> {
        var copy = self
        copy.fullDetail = text
        return copy
    }

    /// Per-subheading reset icon rendered after any accessory and immediately before the trailing chevron.
    /// Rendered only when `!disabled` (actionable); at default, nothing is shown in the header (Plan 100).
    /// Pass `target` to name what the reset restores, and `LuttyResetButton` words the tooltip as
    /// `"Reset <thing> to <target>. ⌘Z restores it."` (UXP-7); otherwise `detail` is shown as written.
    func resetAction(
        title: String,
        detail: String,
        target: String? = nil,
        disabled: Bool,
        shortcut: ShortcutAction? = nil,
        action: @escaping () -> Void
    ) -> LuttyDisclosure<Content, Accessory> {
        var copy = self
        copy.resetConfig = LuttyDisclosureResetConfig(
            title: title,
            detail: detail,
            target: target,
            disabled: disabled,
            shortcut: shortcut,
            action: action
        )
        return copy
    }

    /// Per-section Before/After compare icon rendered immediately before the trailing unfold chevron
    /// (and after any reset button) whenever `!disabled || active` (`Plan 131`).
    func compareAction(
        active: Bool,
        disabled: Bool = false,
        help: String,
        tutorialTarget: TutorialTarget? = nil,
        onToggle: @escaping () -> Void
    ) -> LuttyDisclosure<Content, Accessory> {
        var copy = self
        copy.compareConfig = LuttyDisclosureCompareConfig(
            active: active,
            disabled: disabled,
            help: help,
            onToggle: onToggle,
            tutorialTarget: tutorialTarget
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

    var body: some View {
        let open = isExpanded
        let section = level == .section
        let headingTint = section ? (sectionTint ?? LuttyTheme.primary) : LuttyTheme.secondary
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Button(action: toggle) {
                    HStack(spacing: 7) {
                        if let systemImage {
                            Image(systemName: systemImage)
                                .foregroundStyle(headingTint)
                                // Symbols differ in width; one width keeps the titles in line.
                                .frame(width: 20)
                        }
                        Text(title)
                            .font(section ? LuttyTheme.sectionFont : LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(headingTint)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        Spacer(minLength: 6)
                        if busy { ProgressView().controlSize(.small) }
                        if let detail {
                            Text(detail)
                                .font(LuttyTheme.captionFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .optionTooltip(title, detail: fullDetail ?? detail)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: section ? 28 : 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
                .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("lutty.disclosure.\(id)")
                if open, let accessoryView { accessoryView }
                if let reset = resetConfig, !reset.disabled {
                    LuttyResetButton(
                        title: reset.title,
                        detail: reset.detail,
                        target: reset.target,
                        undoable: reset.target != nil,
                        shortcut: reset.shortcut,
                        glyphFont: section ? LuttyTheme.captionFont.weight(.medium) : LuttyTheme.microFont.weight(.medium),
                        width: 24,
                        height: 24,
                        accessibilityIdentifier: "lutty.disclosure.reset.\(id)",
                        action: reset.action
                    )
                }
                if let compare = compareConfig, !compare.disabled || compare.active {
                    LuttyDisclosureCompareButton(
                        sectionTitle: title,
                        config: compare,
                        tint: sectionTint ?? LuttyTheme.accent,
                        glyphFont: section ? LuttyTheme.captionFont.weight(.medium) : LuttyTheme.microFont.weight(.medium),
                        width: 24,
                        height: 24,
                        accessibilityIdentifier: "lutty.disclosure.compare.\(id)"
                    )
                    .tutorialTarget(compare.tutorialTarget)
                }
                // Trailing chevron on both `.section` and `.group` so the right scan line never zigzags.
                Button(action: toggle) {
                    chevron(open)
                        .frame(width: 16, height: section ? 28 : 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The title is the same button, so the chevron isn't a second stop for the keyboard or VoiceOver.
                .focusable(false)
                .accessibilityHidden(true)
            }
            if open {
                VStack(
                    alignment: .leading,
                    spacing: section ? LuttyTheme.controlSpacing : LuttyTheme.rowSpacing,
                    content: content
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, section ? 10 : 6)
            }
        }
        // The list's own spacing separates closed sections; an open one gets a little more above it.
        .padding(.top, section ? (open ? 6 : 0) : 6)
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
        luttyWithAnimation(.easeInOut(duration: 0.16)) { expanded.wrappedValue = target }
    }

    private func chevron(_ open: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(LuttyTheme.captionFont.weight(.semibold))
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
        luttyWithAnimation(.easeInOut(duration: 0.16)) {
            if let expanded {
                expanded.wrappedValue = next
            } else {
                settings.setSections([id], expanded: next)
            }
        }
    }
}

extension LuttyDisclosure where Accessory == EmptyView {
    init(_ title: String, id: String, systemImage: String? = nil, detail: String? = nil, busy: Bool = false,
         level: Level = .section, defaultExpanded: Bool = LuttySectionRegistry.defaultExpanded,
         expanded: Binding<Bool>? = nil, revealed: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(
            title,
            id: id,
            systemImage: systemImage,
            detail: detail,
            busy: busy,
            level: level,
            defaultExpanded: defaultExpanded,
            expanded: expanded,
            revealed: revealed,
            accessoryView: nil,
            resetConfig: nil,
            compareConfig: nil,
            content: content
        )
    }
}

private struct LuttyDisclosureCompareButton: View {
    let sectionTitle: String
    let config: LuttyDisclosureCompareConfig
    let tint: Color
    let glyphFont: Font
    let width: CGFloat
    let height: CGFloat
    let accessibilityIdentifier: String

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: config.onToggle) {
            Image(systemName: config.active ? "rectangle.lefthalf.filled" : "rectangle.split.2x1")
                .font(glyphFont)
                .foregroundStyle(
                    config.active
                        ? tint
                        : (hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                )
                .frame(width: width, height: height)
                .background {
                    if config.active {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(tint.opacity(hover.isHovered ? 0.24 : 0.16))
                    } else if hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .opacity(config.active || hover.isHovered ? 1.0 : 0.85)
        .onHover { hover.isHovered = $0 }
        .onKeyPress(.escape) {
            guard config.active else { return .ignored }
            config.onToggle()
            return .handled
        }
        .accessibilityLabel("Before/After \(sectionTitle)")
        .accessibilityValue(config.active ? "Before" : "After")
        .accessibilityAddTraits(config.active ? .isSelected : [])
        .accessibilityIdentifier(accessibilityIdentifier)
        .optionTooltip("Before/After \(sectionTitle)", detail: config.help)
    }
}

private struct LuttySectionTintKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// Active tab's rail accent colour applied to top-level `.section` disclosure headers (`LuttyDisclosure`).
    var luttySectionTint: Color? {
        get { self[LuttySectionTintKey.self] }
        set { self[LuttySectionTintKey.self] = newValue }
    }
}
