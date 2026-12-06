import LuttyCore
import SwiftUI

/// Responsive width tiers for `PreviewTray` (`UX-131`), measured against the preview tray's own width rather than
/// the whole window so right-bias and left-bias layouts respond identically.
enum PreviewTrayWidthTier: Equatable, Sendable {
    /// `>= 760 pt`: full labels on all controls, Undo/Redo titles, full last-command read-out.
    case wide
    /// `600–759 pt`: last-command read-out middle-truncates first; compact `Jobs` note.
    case medium
    /// `< 600 pt`: icon-only Undo/Redo (keeping tooltips & accessibility labels) and tighter spacing (`8 pt`).
    case compact

    init(width: CGFloat) {
        if width >= 760 {
            self = .wide
        } else if width >= 600 {
            self = .medium
        } else {
            self = .compact
        }
    }

    var showsUndoRedoTitles: Bool { self != .compact }
    var compactJobsNote: Bool { self != .wide }
    var itemSpacing: CGFloat { self == .compact ? LuttyTheme.rowSpacing : LuttyTheme.controlSpacing }
}

/// The preview tray under the preview column (`UX-131`, `UX-021`, `OA-1`, `OA-2`, `OA-4`).
///
/// Ends flush at the vertical divider between Preview and Inspector. When `appearance.layout.side` swaps Preview
/// and Inspector (`OA-4`), `PreviewTray` moves under Preview while its internal Left / Middle / Right order
/// **never mirrors**:
///
/// - **Left:** `Timeline` (`lutty.status.timeline`), `Media` (`lutty.status.media`, no file-count note), and while
///   the Inspector is hidden (`OA-2`), `Show Inspector` (`lutty.status.inspector`).
/// - **Middle:** Compact `Undo` (`lutty.status.undo`) + `Redo` (`lutty.status.redo`) + single-line live
///   last-command read-out (`lutty.status.last-command`), plus condensed folded `Identity · Mode` / `Recovery`
///   while the Inspector is hidden (`OA-2`, omitting `Version`).
/// - **Right:** Fixed order `Reset UI · Jobs · History · Revert Edits` (`lutty.status.reset-ui`,
///   `lutty.status.jobs`, `lutty.status.history`, `lutty.status.reset-edits`).
/// CLT-safe state holder for `PreviewTray`'s width tier (no `@State` SwiftUI macro).
@MainActor
private final class PreviewTrayWidthTierBox: ObservableObject {
    @Published var tier: PreviewTrayWidthTier = .wide
}

struct PreviewTray<JobsContent: View, HistoryContent: View>: View {
    let model: PreviewTrayModel
    /// Condensed info summary folded into the middle zone when `!model.inspectorShown` (`OA-2`).
    var foldedInfo: InfoAreaModel.FoldedSummary? = nil
    var onToggleTimeline: () -> Void = {}
    var onToggleMedia: () -> Void = {}
    var onShowInspector: () -> Void = {}
    var onUndo: () -> Void = {}
    var onRedo: () -> Void = {}
    var onResetUI: () -> Void = {}
    var onRevertEdits: () -> Void = {}
    var onReturnToComposite: (() -> Void)? = nil
    var onDismissCompositeReturn: (() -> Void)? = nil
    var onTapRecording: (() -> Void)? = nil
    var onRecoveryAction: (() -> Void)? = nil
    @ViewBuilder var jobsItem: (PreviewTrayWidthTier) -> JobsContent
    @ViewBuilder var historyItem: () -> HistoryContent

    @StateObject private var widthTierBox = PreviewTrayWidthTierBox()

    private var widthTier: PreviewTrayWidthTier { widthTierBox.tier }

    init(
        model: PreviewTrayModel,
        foldedInfo: InfoAreaModel.FoldedSummary? = nil,
        onToggleTimeline: @escaping () -> Void = {},
        onToggleMedia: @escaping () -> Void = {},
        onShowInspector: @escaping () -> Void = {},
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onResetUI: @escaping () -> Void = {},
        onRevertEdits: @escaping () -> Void = {},
        onReturnToComposite: (() -> Void)? = nil,
        onDismissCompositeReturn: (() -> Void)? = nil,
        onTapRecording: (() -> Void)? = nil,
        onRecoveryAction: (() -> Void)? = nil,
        @ViewBuilder jobsItem: @escaping (PreviewTrayWidthTier) -> JobsContent,
        @ViewBuilder historyItem: @escaping () -> HistoryContent
    ) {
        self.model = model
        self.foldedInfo = foldedInfo
        self.onToggleTimeline = onToggleTimeline
        self.onToggleMedia = onToggleMedia
        self.onShowInspector = onShowInspector
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onResetUI = onResetUI
        self.onRevertEdits = onRevertEdits
        self.onReturnToComposite = onReturnToComposite
        self.onDismissCompositeReturn = onDismissCompositeReturn
        self.onTapRecording = onTapRecording
        self.onRecoveryAction = onRecoveryAction
        self.jobsItem = jobsItem
        self.historyItem = historyItem
    }

    var body: some View {
        let spacing = widthTier.itemSpacing
        HStack(alignment: .center, spacing: spacing) {
            leftZone(spacing: spacing)
                .fixedSize(horizontal: true, vertical: false)

            middleZone
                .frame(maxWidth: .infinity, alignment: .center)
                .layoutPriority(-1)

            rightZone(spacing: spacing)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.secondary)
        .frame(maxWidth: .infinity, minHeight: 24)
        .padding(.horizontal, LuttyTheme.controlSpacing)
        .padding(.vertical, 3)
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
            if cleaned.note != "Add" { cleaned.note = "" }
            return cleaned
        }
        if !model.inspectorShown, !toggles.contains(where: { $0.id == "inspector" }) {
            toggles.append(.showInspector)
        }
        return toggles
    }

    private func leftZone(spacing: CGFloat) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(effectiveLeftToggles) { toggle in
                let symbol = toggle.symbol ?? (toggle.shown ? "eye" : "eye.slash")
                let tooltip = toggle.tooltipTitle ?? ((toggle.shown ? "Hide " : "Show ") + toggle.title)
                let detail = toggle.detail.isEmpty
                    ? ((toggle.shown ? "Hide " : "Show ") + toggle.title + ".")
                    : toggle.detail
                let note = widthTier == .compact ? "" : toggle.note
                PreviewTrayItem(
                    id: toggle.id,
                    symbol: symbol,
                    title: toggle.title,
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
        let hasReadout = model.middle.readout.map { !$0.isEmpty } ?? false

        return HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .center, spacing: widthTier == .compact ? 4 : LuttyTheme.rowSpacing) {
                PreviewTrayItem(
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
                PreviewTrayItem(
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

            if let returnLabel = model.compositeReturnLabel, let onReturnToComposite {
                compositeReturnPill(label: returnLabel, onReturn: onReturnToComposite)
            }

            if let readout = model.middle.readout, !readout.isEmpty {
                Text(readout)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(readout)
                    .accessibilityLabel("Last command: \(readout)")
                    .accessibilityIdentifier("lutty.status.last-command")
            }

            if showFolded, let folded = foldedInfo {
                if hasReadout {
                    Text("·")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                foldedSummaryView(folded)
            }
        }
    }

    private func compositeReturnPill(label: String, onReturn: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Button(action: onReturn) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Back to Composite")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(LuttyTheme.accent)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .optionTooltip(
                "Back to Composite",
                detail: "Return to Record › Composite with updated edits for \(label).",
                action: .returnToComposite
            )
            .accessibilityIdentifier("lutty.status.backToComposite")

            if let onDismissCompositeReturn {
                Button(action: onDismissCompositeReturn) {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip("Dismiss Back to Composite", detail: "Hide the return to Composite button.")
                .accessibilityLabel("Dismiss Back to Composite")
            }
        }
        .padding(.horizontal, 8)
        .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
        .overlay { Capsule().strokeBorder(LuttyTheme.accent.opacity(0.45), lineWidth: 1) }
        .fixedSize()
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
                if folded.isEdited {
                    Circle()
                        .fill(LuttyTheme.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            if let recordingLabel = folded.recordingLabel, !recordingLabel.isEmpty {
                if hasIdentity {
                    foldedMiddleDot
                }
                let pill = HStack(spacing: 4) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(recordingLabel)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(minHeight: 24)
                .background(Color.red.opacity(0.16), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.red.opacity(0.45), lineWidth: 1) }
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
                    foldedMiddleDot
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
                    foldedMiddleDot
                }
                let content = HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(Color.orange)
                        .accessibilityHidden(true)
                    Text(recovery)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(Color.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if onRecoveryAction != nil {
                        Text("Details…")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(Color.orange)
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
        .help(folded.text)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(folded.text)
        .accessibilityIdentifier("lutty.status.folded-info")
    }

    private var foldedMiddleDot: some View {
        Text("·")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
            .fixedSize()
            .accessibilityHidden(true)
    }

    // MARK: Right zone (`OA-1`, `UX-021`)

    private func rightZone(spacing: CGFloat) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(model.rightOrder, id: \.self) { action in
                switch action {
                case .resetUI:
                    PreviewTrayItem(
                        id: "reset-ui",
                        symbol: "square.split.2x1",
                        title: "Reset UI",
                        tooltip: "Reset UI",
                        detail: model.resetUIDetail,
                        shortcut: .resetUI,
                        action: onResetUI
                    )
                case .jobs:
                    jobsItem(widthTier)
                case .history:
                    historyItem()
                case .revertEdits:
                    PreviewTrayItem(
                        id: "reset-edits",
                        symbol: "arrow.uturn.backward.circle",
                        title: "Revert Edits",
                        active: model.canRevertEdits,
                        enabled: model.canRevertEdits,
                        tooltip: "Revert Edits",
                        detail: model.revertEditsDetail,
                        shortcut: .resetEdits,
                        action: onRevertEdits
                    )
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
        onToggleTimeline: @escaping () -> Void = {},
        onToggleMedia: @escaping () -> Void = {},
        onShowInspector: @escaping () -> Void = {},
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onResetUI: @escaping () -> Void = {},
        onRevertEdits: @escaping () -> Void = {},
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
            onToggleTimeline: onToggleTimeline,
            onToggleMedia: onToggleMedia,
            onShowInspector: onShowInspector,
            onUndo: onUndo,
            onRedo: onRedo,
            onResetUI: onResetUI,
            onRevertEdits: onRevertEdits,
            onReturnToComposite: onReturnToComposite,
            onDismissCompositeReturn: onDismissCompositeReturn,
            onTapRecording: onTapRecording,
            onRecoveryAction: onRecoveryAction,
            jobsItem: { _ in jobsItem() },
            historyItem: historyItem
        )
    }
}

/// Tokenised status-item button for `PreviewTray` mirroring `StatusItem`'s look using `LuttyTheme` tokens only
/// (`UX-205`, `UX-202` `>= 24 pt` interactive target).
struct PreviewTrayItem: View {
    let id: String
    let symbol: String
    let title: String
    var showsTitle = true
    var note = ""
    var active = true
    var enabled = true
    var symbolTint: Color? = nil
    var noteTint: Color? = nil
    var accessibilityTitle: String? = nil
    let tooltip: String
    let detail: String
    var shortcut: ShortcutAction? = nil
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        let baseColor = active ? LuttyTheme.primary : LuttyTheme.secondary
        Button(action: action) {
            HStack(spacing: showsTitle ? 5 : 0) {
                Image(systemName: symbol)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(symbolTint ?? baseColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                if showsTitle {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    if !note.isEmpty {
                        Text("· " + note)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(noteTint ?? LuttyTheme.secondary)
                    }
                }
            }
            .foregroundStyle(baseColor)
            .lineLimit(1)
            .frame(minWidth: showsTitle ? nil : 24, minHeight: 24)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .optionTooltip(tooltip, detail: detail, action: shortcut)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(value ?? "")
        .accessibilityHint(detail)
        .accessibilityIdentifier("lutty.status.\(id)")
    }
}
