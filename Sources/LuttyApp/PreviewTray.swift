import LuttyCore
import SwiftUI

/// Responsive width tiers for `PreviewTray` (`UX-131`), measured against the preview tray's own width rather than
/// the whole window so right-bias and left-bias layouts respond identically.
enum PreviewTrayWidthTier: Equatable, Sendable {
    /// `>= 680 pt`: full labels on all controls, Undo/Redo titles, full Jobs note.
    case wide
    /// `590–679 pt`: icon-only Undo/Redo and compact Jobs note; left toggles keep titles.
    case medium
    /// `460–589 pt`: icon-only toggles (with distinct symbols), icon-only Undo/Redo, tighter spacing.
    case compact
    /// `< 460 pt` (typical Inspector + Rail width): icon-only toggles/Undo/Redo with compact spacing and padding so Activity & History never clip.
    case narrow

    init(width: CGFloat) {
        if width >= 680 {
            self = .wide
        } else if width >= 590 {
            self = .medium
        } else if width >= 460 {
            self = .compact
        } else {
            self = .narrow
        }
    }

    var showsUndoRedoTitles: Bool { self == .wide }
    var showsToggleTitles: Bool { self == .wide || self == .medium }
    var showsReadout: Bool { self == .wide || self == .medium }
    var compactJobsNote: Bool { self != .wide }
    var itemSpacing: CGFloat {
        switch self {
        case .wide: LuttyTheme.controlSpacing
        case .medium: LuttyTheme.rowSpacing
        case .compact: 6
        case .narrow: 4
        }
    }
    var undoRedoSpacing: CGFloat {
        switch self {
        case .wide, .medium: LuttyTheme.rowSpacing
        case .compact, .narrow: 4
        }
    }
    var horizontalPadding: CGFloat {
        switch self {
        case .wide, .medium: LuttyTheme.controlSpacing
        case .compact: 8
        case .narrow: 6
        }
    }
}

/// The status-bar control tray (`UX-131`, `UX-021`, Plan 131).
///
/// Sits underneath the Inspector + Navigation Rail column when the Inspector is visible (and spans full width
/// with folded `InfoAreaModel.FoldedSummary` when the Inspector is hidden). When `appearance.layout.side` swaps
/// Preview and Inspector, `PreviewTray` follows the Inspector + Rail column while its internal Left / Middle / Right
/// order **never mirrors**:
///
/// - **Left:** `Inspector` (`lutty.status.inspector`, `Show Inspector` while hidden), `Timeline`
///   (`lutty.status.timeline`), and `Media` (`lutty.status.media`, no file-count note).
/// - **Middle:** Compact `Undo` (`lutty.status.undo`) + `Redo` (`lutty.status.redo`), plus condensed folded
///   `Identity · Mode` / `Recovery` while the Inspector is hidden (`OA-2`, omitting `Version`).
/// - **Right:** Fixed order `Activity · History` (`lutty.status.jobs`, `lutty.status.history`). Reset UI is in the
///   View menu, the command palette and Settings › Interface.
/// CLT-safe state holder for `PreviewTray`'s width tier (no `@State` SwiftUI macro).
@MainActor
private final class PreviewTrayWidthTierBox: ObservableObject {
    @Published var tier: PreviewTrayWidthTier = .wide
}

struct PreviewTray<JobsContent: View, HistoryContent: View>: View {
    let model: PreviewTrayModel
    /// Condensed info summary folded into the middle zone when `!model.inspectorShown` (`OA-2`).
    var foldedInfo: InfoAreaModel.FoldedSummary? = nil
    /// Exact width allocated by the parent shell, avoiding a first-frame overflow before `GeometryReader` fires.
    var availableWidth: CGFloat? = nil
    /// When true (on the opening Project Hub with no active project), hides Timeline, Media, Inspector,
    /// Undo/Redo and History, keeping only `Activity` when `hasActiveJobs` is true (Plan 102 §2.2).
    var isProjectHub: Bool = false
    /// Whether background jobs or downloads are active/paused/failed, keeping `Activity` visible on the Project Hub.
    var hasActiveJobs: Bool = false
    var onToggleTimeline: () -> Void = {}
    var onToggleMedia: () -> Void = {}
    var onShowInspector: () -> Void = {}
    var onShowShortcuts: () -> Void = {}
    var onUndo: () -> Void = {}
    var onRedo: () -> Void = {}
    var onReturnToComposite: (() -> Void)? = nil
    var onDismissCompositeReturn: (() -> Void)? = nil
    var onTapRecording: (() -> Void)? = nil
    var onRecoveryAction: (() -> Void)? = nil
    /// Enhance's confirmation, while the Inspector is hidden. It takes the file name's place, never that of a
    /// recording, a tool or a problem.
    var notice: String? = nil
    var onNoticeDetails: (() -> Void)? = nil
    /// A failure, while the Inspector is hidden. It comes before everything else in the middle.
    var problem: FailureLine? = nil
    @ViewBuilder var jobsItem: (PreviewTrayWidthTier) -> JobsContent
    @ViewBuilder var historyItem: () -> HistoryContent

    @StateObject private var widthTierBox = PreviewTrayWidthTierBox()

    private var widthTier: PreviewTrayWidthTier {
        if let availableWidth, availableWidth.isFinite, availableWidth > 0 {
            return PreviewTrayWidthTier(width: availableWidth)
        }
        return widthTierBox.tier
    }

    init(
        model: PreviewTrayModel,
        foldedInfo: InfoAreaModel.FoldedSummary? = nil,
        availableWidth: CGFloat? = nil,
        isProjectHub: Bool = false,
        hasActiveJobs: Bool = false,
        onToggleTimeline: @escaping () -> Void = {},
        onToggleMedia: @escaping () -> Void = {},
        onShowInspector: @escaping () -> Void = {},
        onShowShortcuts: @escaping () -> Void = {},
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onReturnToComposite: (() -> Void)? = nil,
        onDismissCompositeReturn: (() -> Void)? = nil,
        onTapRecording: (() -> Void)? = nil,
        onRecoveryAction: (() -> Void)? = nil,
        notice: String? = nil,
        onNoticeDetails: (() -> Void)? = nil,
        problem: FailureLine? = nil,
        @ViewBuilder jobsItem: @escaping (PreviewTrayWidthTier) -> JobsContent,
        @ViewBuilder historyItem: @escaping () -> HistoryContent
    ) {
        self.model = model
        self.foldedInfo = foldedInfo
        self.availableWidth = availableWidth
        self.isProjectHub = isProjectHub
        self.hasActiveJobs = hasActiveJobs
        self.onToggleTimeline = onToggleTimeline
        self.onToggleMedia = onToggleMedia
        self.onShowInspector = onShowInspector
        self.onShowShortcuts = onShowShortcuts
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onReturnToComposite = onReturnToComposite
        self.onDismissCompositeReturn = onDismissCompositeReturn
        self.onTapRecording = onTapRecording
        self.onRecoveryAction = onRecoveryAction
        self.notice = notice
        self.onNoticeDetails = onNoticeDetails
        self.problem = problem
        self.jobsItem = jobsItem
        self.historyItem = historyItem
    }

    var body: some View {
        let spacing = widthTier.itemSpacing
        Group {
            if isProjectHub {
                HStack(alignment: .center, spacing: spacing) {
                    Spacer(minLength: 0)
                    if hasActiveJobs {
                        jobsItem(widthTier)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: spacing) {
                    leftZone(spacing: spacing)
                        .fixedSize(horizontal: true, vertical: false)

                    middleZone
                        .frame(maxWidth: .infinity, alignment: .center)
                        .layoutPriority(-1)

                    rightZone(spacing: spacing)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.secondary)
        .padding(.horizontal, widthTier.horizontalPadding)
        .padding(.vertical, 5)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 28)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateTier(for: proxy.size.width) }
                    .onChange(of: proxy.size.width) { _, width in updateTier(for: width) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview Tray")
        .accessibilityIdentifier("lutty.status.preview-tray")
    }

    private func updateTier(for width: CGFloat) {
        let next = PreviewTrayWidthTier(width: width)
        if next != widthTierBox.tier {
            widthTierBox.tier = next
        }
    }

    // MARK: Left zone (`OA-1`, `OA-2`)

    private var effectiveLeftToggles: [TrayToggleState] {
        var toggles = model.left.map { toggle -> TrayToggleState in
            guard toggle.id == "media" else { return toggle }
            // Never show library file-count trivia on the Media toggle (`UX-131`, `UX-132`).
            var cleaned = toggle
            cleaned.note = ""
            return cleaned
        }
        if !model.inspectorShown, !toggles.contains(where: { $0.id == "inspector" }) {
            toggles.insert(.showInspector, at: 0)
        }
        return toggles
    }

    private func symbol(for toggle: TrayToggleState, showsTitle: Bool) -> String {
        if let explicit = toggle.symbol { return explicit }
        // Distinct semantic glyphs at every width (`DESIGN-GUIDE.md §5.2`, DG-11 — retires triple Eye icons).
        let _ = showsTitle
        switch toggle.id {
        case "inspector": return "sidebar.right"
        case "timeline": return "film"
        case "media": return "photo.stack"
        default: return toggle.shown ? "eye" : "eye.slash"
        }
    }

    private func leftZone(spacing: CGFloat) -> some View {
        let showsTitles = widthTier.showsToggleTitles
        return HStack(alignment: .center, spacing: spacing) {
            ForEach(effectiveLeftToggles) { toggle in
                let resolvedSymbol = symbol(for: toggle, showsTitle: showsTitles)
                let tooltip = toggle.tooltipTitle ?? ((toggle.shown ? "Hide " : "Show ") + toggle.title)
                let detail = toggle.detail.isEmpty
                    ? ((toggle.shown ? "Hide " : "Show ") + toggle.title + ".")
                    : toggle.detail
                let note = showsTitles ? toggle.note : ""
                StatusItem(
                    id: toggle.id,
                    symbol: resolvedSymbol,
                    title: toggle.title,
                    showsTitle: showsTitles,
                    note: note,
                    active: toggle.shown,
                    enabled: toggle.enabled,
                    tooltip: tooltip,
                    detail: detail,
                    shortcut: toggle.shortcut,
                    value: toggle.value ?? (toggle.shown ? "Shown" : "Hidden"),
                    action: action(forToggleID: toggle.id)
                )
            }
            ShortcutsStatusItem(action: onShowShortcuts)
        }
    }

    private func action(forToggleID id: String) -> () -> Void {
        switch id {
        case "timeline": onToggleTimeline
        case "media": onToggleMedia
        case "inspector": onShowInspector
        default: {}
        }
    }

    // MARK: Middle zone (`OA-1`, `OA-2`, `UX-131`)

    private var middleZone: some View {
        let undoTooltip = model.middle.undoTitle ?? "Undo"
        let undoDetail = model.middle.undoDetail
            ?? model.middle.undoTitle.map { "\($0)." }
            ?? "No edits to undo."
        let redoTooltip = model.middle.redoTitle ?? "Redo"
        let redoDetail = model.middle.redoDetail
            ?? model.middle.redoTitle.map { "\($0)." }
            ?? "No edits to redo."

        let showFolded = !model.inspectorShown && (foldedInfo.map { !$0.isEmpty } ?? false)
        let readoutText = model.middle.readout?.trimmingCharacters(in: .whitespacesAndNewlines)
        let showReadout = widthTier.showsReadout && !showFolded && (readoutText?.isEmpty == false)

        return HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .center, spacing: widthTier.undoRedoSpacing) {
                StatusItem(
                    id: "undo",
                    symbol: "arrow.uturn.backward",
                    title: "Undo",
                    showsTitle: widthTier.showsUndoRedoTitles,
                    active: model.middle.canUndo,
                    enabled: model.middle.canUndo,
                    tooltip: undoTooltip,
                    detail: undoDetail,
                    shortcut: .undo,
                    action: onUndo
                )
                StatusItem(
                    id: "redo",
                    symbol: "arrow.uturn.forward",
                    title: "Redo",
                    showsTitle: widthTier.showsUndoRedoTitles,
                    active: model.middle.canRedo,
                    enabled: model.middle.canRedo,
                    tooltip: redoTooltip,
                    detail: redoDetail,
                    shortcut: .redo,
                    action: onRedo
                )
            }
            .fixedSize(horizontal: true, vertical: false)

            if let problem, !model.inspectorShown {
                LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                FailureNoticeRow(line: problem)
            } else if let notice, !model.inspectorShown, foldedInfo?.leavesRoomForNotice ?? true {
                LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                InfoNoticeRow(text: notice, onDetails: onNoticeDetails)
            } else if showFolded, let folded = foldedInfo {
                LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                foldedSummaryView(folded)
            } else if showReadout, let readout = readoutText {
                LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                Text(readout)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip("Last Command", detail: readout)
                    .accessibilityLabel("Last command: \(readout)")
                    .accessibilityIdentifier("lutty.status.last-command")
            }
        }
    }

    private func foldedSummaryView(_ folded: InfoAreaModel.FoldedSummary) -> some View {
        let hasIdentity = folded.identityName?.isEmpty == false
        let hasRecording = folded.recordingLabel?.isEmpty == false
        let hasToolMode = folded.toolModeLabel?.isEmpty == false
        return HStack(spacing: 5) {
            if let fileName = folded.identityName, !fileName.isEmpty {
                Text(fileName)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .optionTooltip("Open File", detail: folded.text)
                if folded.isEdited {
                    Circle()
                        .fill(LuttyTheme.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            if let recordingLabel = folded.recordingLabel, !recordingLabel.isEmpty {
                if hasIdentity {
                    LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                }
                let pill = LuttyStatusPill(
                    recordingLabel,
                    icon: "record.circle.fill",
                    tint: LuttyTheme.live,
                    style: .capsule
                )
                .frame(minHeight: 24)
                .contentShape(Capsule())

                let recordingAXLabel = "Record Steps: \(recordingLabel)"
                Group {
                    if let onTapRecording {
                        Button(action: onTapRecording) { pill }
                            .buttonStyle(.plain)
                            .accessibilityLabel(recordingAXLabel)
                    } else {
                        pill
                            .accessibilityLabel(recordingAXLabel)
                    }
                }
                .fixedSize()
                .optionTooltip(
                    "Record Steps",
                    detail: folded.recordingDetail ?? "Recording workflow steps. Click to pause recording."
                )
                .accessibilityIdentifier("lutty.status.recording")
                .tutorialTarget(.pause)
            }
            if let toolModeLabel = folded.toolModeLabel, !toolModeLabel.isEmpty {
                if hasIdentity || hasRecording {
                    LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                }
                Text(toolModeLabel)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("Mode: \(toolModeLabel)")
                    .accessibilityIdentifier("lutty.status.mode")
            }
            if let recovery = folded.recoveryMessage, !recovery.isEmpty {
                if hasIdentity || hasRecording || hasToolMode {
                    LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                }
                let content = HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.warning)
                        .accessibilityHidden(true)
                    Text(recovery)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if onRecoveryAction != nil {
                        Text("Details…")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.warning)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())

                let recoveryAXLabel = "Attention needed: \(recovery)"
                Group {
                    if let onRecoveryAction {
                        Button(action: onRecoveryAction) { content }
                            .buttonStyle(.plain)
                            .accessibilityLabel(recoveryAXLabel)
                    } else {
                        content
                            .accessibilityLabel(recoveryAXLabel)
                    }
                }
                .optionTooltip("Attention Needed", detail: folded.recoveryDetail ?? recovery)
                .accessibilityIdentifier("lutty.status.recovery")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(folded.text)
        .accessibilityIdentifier("lutty.status.folded-info")
    }

    // MARK: Right zone (`OA-1`, `UX-021`)

    private func rightZone(spacing: CGFloat) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(model.rightOrder, id: \.self) { action in
                switch action {
                case .jobs:
                    jobsItem(widthTier)
                case .history:
                    historyItem()
                }
            }
        }
    }
}

extension PreviewTray {
    /// Convenience initializer when the `Jobs` slot does not inspect `PreviewTrayWidthTier`.
    init(
        model: PreviewTrayModel,
        foldedInfo: InfoAreaModel.FoldedSummary? = nil,
        availableWidth: CGFloat? = nil,
        isProjectHub: Bool = false,
        hasActiveJobs: Bool = false,
        onToggleTimeline: @escaping () -> Void = {},
        onToggleMedia: @escaping () -> Void = {},
        onShowInspector: @escaping () -> Void = {},
        onShowShortcuts: @escaping () -> Void = {},
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onReturnToComposite: (() -> Void)? = nil,
        onDismissCompositeReturn: (() -> Void)? = nil,
        onTapRecording: (() -> Void)? = nil,
        onRecoveryAction: (() -> Void)? = nil,
        @ViewBuilder jobsItem: @escaping () -> JobsContent,
        @ViewBuilder historyItem: @escaping () -> HistoryContent
    ) {
        self.init(
            model: model,
            foldedInfo: foldedInfo,
            availableWidth: availableWidth,
            isProjectHub: isProjectHub,
            hasActiveJobs: hasActiveJobs,
            onToggleTimeline: onToggleTimeline,
            onToggleMedia: onToggleMedia,
            onShowInspector: onShowInspector,
            onShowShortcuts: onShowShortcuts,
            onUndo: onUndo,
            onRedo: onRedo,
            onReturnToComposite: onReturnToComposite,
            onDismissCompositeReturn: onDismissCompositeReturn,
            onTapRecording: onTapRecording,
            onRecoveryAction: onRecoveryAction,
            jobsItem: { _ in jobsItem() },
            historyItem: historyItem
        )
    }
}

/// Opens the shortcut guide, for someone who doesn't know its key yet.
struct ShortcutsStatusItem: View {
    let action: () -> Void

    var body: some View {
        StatusItem(id: "shortcuts", symbol: "keyboard", title: "Keyboard Shortcuts", showsTitle: false, active: false,
                   tooltip: "Keyboard Shortcuts", detail: "Shows every key that works on this screen.",
                   shortcut: .showShortcuts, action: action)
    }
}
