import Foundation
import LuttyCore

/// The typed input contract for the two split bottom trays (plan 65 UX-006, UXP-6; geometry in plan 58 UX-131/132).
///
/// This file defines *what* the trays may show, never how they are laid out. Wave 2 (plans 57/58) splits the one
/// `StatusLine` bar into `PreviewTray` under the preview column and `InfoTray` under the inspector + rail column;
/// both render from a single `StatusTrayModel` built centrally here, so no call site writes ad-hoc status text and
/// the precedence and lifetime rules exist exactly once.
///
/// The model lives in LuttyApp, not LuttyCore, because it is pure view state for the app's shell: nothing in the
/// CLI, Automation or edit history consumes it (the CLI reports its own layout state), and its only Core input is
/// the `EditHistory` label formatter. It is not undoable and is never recorded by Automation.

// MARK: Preview tray

/// One Show/Hide region toggle's state in the preview tray's left zone, in fixed order (`OA-1`, `OA-2`).
struct TrayToggleState: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    var note = ""
    var shown = false
    var enabled = true
    var symbol: String? = nil
    var tooltipTitle: String? = nil
    var detail: String = ""
    var shortcut: ShortcutAction? = nil
    var value: String? = nil

    /// Default `Show Inspector` toggle added to the left zone when the Inspector is hidden (`OA-2`).
    static let showInspector = TrayToggleState(
        id: "inspector",
        title: "Show Inspector",
        note: "",
        shown: false,
        enabled: true,
        symbol: "sidebar.right",
        tooltipTitle: "Show Inspector",
        detail: "Show the Inspector beside the preview again.",
        shortcut: .toggleInspector,
        value: "Hidden"
    )
}

/// What the preview tray's middle zone names: the exact steps its Undo and Redo buttons will apply, worded by
/// `EditHistoryLabelFormatter` so the read-out, the Edit menu and History can never disagree (UX-009).
struct LastCommandState: Equatable, Sendable {
    /// "Undo Split at 0:02.4 · Lavender.mov", or nil when there is nothing to undo.
    var undoTitle: String?
    var redoTitle: String?
    /// The last command without its "Undo" prefix, for the read-out beside the buttons; nil when history is empty.
    var readout: String?
    /// Tooltip detail for Undo (falls back to `undoTitle` when nil).
    var undoDetail: String? = nil
    /// Tooltip detail for Redo (falls back to `redoTitle` when nil).
    var redoDetail: String? = nil

    var canUndo: Bool { undoTitle != nil }
    var canRedo: Bool { redoTitle != nil }
}

/// The preview tray (`UX-131`, `UX-021`): controls under the preview column, ending at the preview's inner edge.
struct PreviewTrayModel: Equatable, Sendable {
    /// The right zone's actions. Their order is the contract (`OA-1`), and internal Left / Middle / Right order
    /// never mirrors (`OA-4`). Reset Edits lives in the preview top icon bar (`StagePreviewTopStrip`).
    enum RightAction: CaseIterable, Equatable, Hashable, Sendable {
        case resetUI, jobs, history
    }

    /// Left: `Inspector` (or `Show Inspector` while hidden), then `Timeline`, then `Media` (no file-count note).
    var left: [TrayToggleState] = []
    /// Middle: `Undo` and `Redo` plus the live last-command read-out.
    var middle = LastCommandState()
    /// Legacy single-bar centre status text (kept while `StatusLine` transitions to `PreviewTray` in Batch 2).
    /// Never contains a tool hint (see `StatusTrayModel.isTransientToolHint`).
    var centreStatusText = ""
    var rightOrder: [RightAction] = RightAction.allCases
    /// Whether the Inspector column is currently visible. When false (`OA-2`), `Show Inspector` stays first in
    /// the left zone and `InfoAreaModel.foldedSummary` folds into the middle zone.
    var inspectorShown = true
    /// Dynamic `Reset UI` tooltip naming any currently hidden regions (`UX-021`, `O-1`).
    var resetUIDetail: String = Workspace.resetUIDetail
    /// Optional Back to Composite return pill label when editing a Composite source on another tab.
    var compositeReturnLabel: String? = nil
}

// MARK: Info area

/// The info area's five fixed state slots (`UX-132`), plus the recovery/error override, the first-run tip slot,
/// and the lowest-precedence running version (`UX-209`). Each slot is omitted when empty. When space is short
/// they win in this order, for VoiceOver traversal too:
///
///     Mode > Recovery > Progress > Applied > Identity > Scope > Tip > Version
///
/// The filename is middle-truncated before any count is dropped; `Version` drops first.
enum InfoSlotKind: CaseIterable, Equatable, Hashable, Sendable {
    case mode, recovery, progress, applied, identity, scope, tip, version

    /// Higher precedence first.
    static let precedenceOrder: [InfoSlotKind] = [
        .mode, .recovery, .progress, .applied, .identity, .scope, .tip, .version,
    ]

    /// VoiceOver sort priority: higher values are read first (`Mode > Recovery > Progress > Applied > Identity > Scope > Tip > Version`).
    var accessibilitySortPriority: Double {
        switch self {
        case .mode: 8
        case .recovery: 7
        case .progress: 6
        case .applied: 5
        case .identity: 4
        case .scope: 3
        case .tip: 2
        case .version: 1
        }
    }
}

/// What the current file is: its short name, key format/media facts (e.g. `"Rec.709 · 0:08 · 3840×2160"` or
/// `"RAW · 5472×3648"`), whether it carries edits (the dot from `UXP-3`), and whether it renders muted
/// (Settings and Help tabs, `UX-132`).
struct InfoIdentity: Equatable, Sendable {
    var fileName: String
    var detail: String? = nil
    var isEdited = false
    /// True on destination tabs (`Settings`, `Help`) where the open file is secondary context.
    var muted = false
    /// Prefix prepended in `InfoAreaModel.fullTooltipLines` (`"File: "` by default; `nil` omits the prefix,
    /// e.g. on the Project Hub so `"No project open"` is never prefixed with `"File: "`, `HCI-A17`).
    var tooltipPrefix: String? = "File: "
}

/// What an action will touch, in `UXP-5` / `UXP-3`'s words: selected and shown counts, total library count,
/// and whether a filter is active.
struct InfoScope: Equatable, Sendable {
    var selectedCount = 0
    var shownCount: Int?
    /// The whole library's file count for an `"x of y shown"` line.
    var totalCount: Int?
    var filtered = false

    /// The count portions excluding the clickable `"Filtered"` chip: e.g. `"3 selected · 12 of 240 shown"`.
    var countSummary: String {
        var parts: [String] = []
        if selectedCount > 0 { parts.append("\(selectedCount) selected") }
        if let shownCount {
            parts.append(totalCount.map { "\(shownCount) of \($0) shown" } ?? "\(shownCount) shown")
        }
        return parts.joined(separator: " · ")
    }

    /// `"3 selected · 12 of 240 shown · Filtered"`. Empty when nothing is counted or filtered.
    var summary: String {
        var parts: [String] = []
        let counts = countSummary
        if !counts.isEmpty { parts.append(counts) }
        if filtered { parts.append("Filtered") }
        return parts.joined(separator: " · ")
    }

    var isEmpty: Bool { summary.isEmpty }
}

/// One segment of the compact Edits summary. `sectionID` is the registry id the segment jumps to when clicked
/// (through the same `openInspectorSection` path as the palette).
struct InfoAppliedSegment: Equatable, Sendable {
    var title: String
    var sectionID: String?
}

/// The mode that owns the pointer, mirroring the on-canvas mode bar (`UXP-4`), or the Automation recording state
/// (`Record Steps`, `UX-132`).
struct InfoMode: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case tool
        case recording
    }

    var name: String
    var detail: String? = nil
    var kind: Kind = .tool
    /// Recorded step count while `kind == .recording`, for `"Recording · 4 steps"`.
    var recordedStepCount: Int? = nil
    /// Hover tooltip description kept separate from `detail` so tool-mode tooltips never expand `displayLabel`.
    var tooltipDetail: String? = nil

    var isRecording: Bool { kind == .recording }

    /// Concise visible label for the mode chip or recording badge.
    var displayLabel: String {
        if isRecording {
            if let count = recordedStepCount, count > 0 {
                let unit = count == 1 ? "step" : "steps"
                return "\(name) · \(count) \(unit)"
            }
            return name
        }
        if let detail, !detail.isEmpty {
            return "\(name) · \(detail)"
        }
        return name
    }
}

/// One line of background progress, with its fraction when the job reports one. Clicking opens Activity.
struct InfoProgress: Equatable, Sendable {
    var summary: String
    var fraction: Double?
    var isPaused = false
    var isReady = false
}

struct InfoAreaModel: Equatable, Sendable {
    /// Condensed info-area summary folded into `PreviewTray`'s middle zone while the Inspector is hidden (`OA-2`).
    /// Preserves Identity, Mode (both Recording and canvas tool mode when simultaneous), and any active Recovery
    /// warning; omits Version, Tip, Scope, and Applied.
    struct FoldedSummary: Equatable, Sendable {
        var identityName: String?
        var isEdited = false
        var recordingLabel: String? = nil
        var recordingDetail: String? = nil
        var toolModeLabel: String? = nil
        var recoveryMessage: String? = nil
        var recoveryDetail: String? = nil

        var isRecording: Bool { recordingLabel?.isEmpty == false }

        var modeLabel: String? {
            let parts = [recordingLabel, toolModeLabel].compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        var isEmpty: Bool {
            (identityName?.isEmpty ?? true)
                && (recordingLabel?.isEmpty ?? true)
                && (toolModeLabel?.isEmpty ?? true)
                && (recoveryMessage?.isEmpty ?? true)
        }

        /// Single-line textual summary: `"Lavender.mp4 · Recording · 4 steps · Cropping"`. Never includes Version.
        var text: String {
            [identityName, recordingLabel, toolModeLabel, recoveryMessage]
                .compactMap { value -> String? in
                    guard let value, !value.isEmpty else { return nil }
                    return value
                }
                .joined(separator: " · ")
        }
    }

    var identity: InfoIdentity?
    var scope: InfoScope?
    var applied: [InfoAppliedSegment] = []
    /// Active canvas tool mode (`Crop`, `Retouch`, `Painting`, etc.) or recording mode.
    var mode: InfoMode?
    /// Active Automation recording state (`Record Steps`). Stored separately so recording can show alongside a
    /// canvas tool mode without losing either, and can stay visible on Settings/Help (`UX-132`).
    var recordingMode: InfoMode? = nil
    var progress: InfoProgress?
    /// Recovery and error lines, which outrank everything except an active mode and temporarily replace `Applied`.
    var recoveryMessages: [String] = []
    /// The dismissible first-run / post-update / timely tip text (`UX-129`, `UX-130`); lower precedence than state slots.
    var tip: String?
    /// Typed action & dismissal metadata for the `.tip` slot (`UX-129`, `UX-130`).
    var activeTip: InfoTip? = nil
    /// Running version token (`UX-209`), e.g. `"v0.10.0"` or `"dev (228)"`. Lowest precedence — drops first.
    var versionLabel: String? = nil
    /// Hover tooltip for `versionLabel`, e.g. `"Lutty 0.10.0 (228) · Release — Click for What’s New & About"`.
    var versionTooltip: String? = nil

    /// The active recording mode, whether supplied via `recordingMode` or via `mode` with `kind == .recording`.
    var effectiveRecordingMode: InfoMode? {
        if let recordingMode { return recordingMode }
        if let mode, mode.isRecording { return mode }
        return nil
    }

    /// The active non-recording canvas tool mode, if any.
    var effectiveToolMode: InfoMode? {
        guard let mode, !mode.isRecording else { return nil }
        return mode
    }

    /// Whether Recovery is actively overriding the `Applied` slot (`UX-132`).
    var isRecoveryOverridingApplied: Bool { !recoveryMessages.isEmpty }

    /// Effective visible text for the `.tip` slot, preferring the typed `activeTip`.
    var effectiveTipText: String? {
        if let activeTip, !activeTip.text.isEmpty { return activeTip.text }
        if let tip, !tip.isEmpty { return tip }
        return nil
    }

    func hasContent(_ kind: InfoSlotKind) -> Bool {
        switch kind {
        case .mode: return effectiveToolMode != nil || effectiveRecordingMode != nil
        case .recovery: return !recoveryMessages.isEmpty
        case .progress: return progress != nil
        case .applied: return recoveryMessages.isEmpty && !applied.isEmpty
        case .identity: return identity != nil
        case .scope: return scope.map { !$0.isEmpty } ?? false
        case .tip: return effectiveTipText != nil
        case .version: return versionLabel.map { !$0.isEmpty } ?? false
        }
    }

    /// The populated slots in strict precedence order, for compression dropping and VoiceOver traversal.
    var orderedPresentKinds: [InfoSlotKind] {
        InfoSlotKind.precedenceOrder.filter { hasContent($0) }
    }

    /// The slots that survive when only `limit` fit: the highest-precedence ones win.
    func visibleKinds(limit: Int) -> [InfoSlotKind] {
        Array(orderedPresentKinds.prefix(max(0, limit)))
    }

    /// The Applied slot's one line: `"Teal & Amber · 2 brushes · 9:16 crop"`.
    var appliedText: String {
        applied.map(\.title).joined(separator: " · ")
    }

    /// Condensed `Identity · Mode` + active `Recovery` summary for `PreviewTray` when the Inspector is hidden (`OA-2`).
    /// Always omits `Version` and `Tip`.
    var foldedSummary: FoldedSummary {
        FoldedSummary(
            identityName: identity?.fileName,
            isEdited: identity?.isEdited ?? false,
            recordingLabel: effectiveRecordingMode?.displayLabel,
            recordingDetail: effectiveRecordingMode?.tooltipDetail ?? effectiveRecordingMode?.detail,
            toolModeLabel: effectiveToolMode?.displayLabel,
            recoveryMessage: recoveryMessages.first,
            recoveryDetail: recoveryMessages.isEmpty ? nil : recoveryMessages.joined(separator: "\n")
        )
    }

    /// The single truncated line the info area collapses into while the inspector is hidden: identity, mode, recovery.
    var collapsedLine: String {
        foldedSummary.text
    }

    /// All active slots formatted as plain lines for the hover tooltip when the single-line tray compresses (`UX-132`).
    var fullTooltipLines: [String] {
        var lines: [String] = []
        if let recording = effectiveRecordingMode {
            lines.append("Recording: \(recording.displayLabel)")
        }
        if let tool = effectiveToolMode {
            lines.append("Mode: \(tool.displayLabel)")
        }
        for message in recoveryMessages where !message.isEmpty {
            lines.append("Attention: \(message)")
        }
        if let progress {
            if let fraction = progress.fraction {
                let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
                lines.append("Progress: \(progress.summary) (\(percent)%)")
            } else {
                lines.append("Progress: \(progress.summary)")
            }
        }
        if !applied.isEmpty {
            lines.append("Edits: \(appliedText)")
        }
        if let identity {
            var parts = [identity.fileName]
            if let detail = identity.detail, !detail.isEmpty { parts.append(detail) }
            if identity.isEdited { parts.append("Edited") }
            let joined = parts.joined(separator: " · ")
            if let prefix = identity.tooltipPrefix, !prefix.isEmpty {
                lines.append("\(prefix)\(joined)")
            } else {
                lines.append(joined)
            }
        }
        if let scope, !scope.isEmpty {
            lines.append("Scope: \(scope.summary)")
        }
        if let tipText = effectiveTipText {
            lines.append("Tip: \(tipText)")
        }
        if let versionLabel, !versionLabel.isEmpty {
            lines.append(versionTooltip ?? "Lutty \(versionLabel)")
        }
        return lines
    }

    var fullTooltip: String {
        fullTooltipLines.joined(separator: "\n")
    }
}

// MARK: The pair

struct StatusTrayModel: Equatable, Sendable {
    var preview = PreviewTrayModel()
    var info = InfoAreaModel()

    /// The static tool instructions that must never appear in either tray (`UXP-6`). They are written to the shared
    /// status string by their tool today (Retouch's begin and tool-selection messages) and stay true, if at all,
    /// only inside the tool's own section or mode bar.
    static let toolHintPrefixes = [
        "Retouch: ", "Retouch tool: ",
        "Donor source set.", "Donor source ready.",
        "Option-click or Right-click to pick source",
        "Click away from the donor source", "Patch outline ready.",
        "Select a spot",
    ]

    static func isTransientToolHint(_ status: String) -> Bool {
        toolHintPrefixes.contains { status.hasPrefix($0) }
    }

    /// What a tray may print from the shared status string: everything except a tool hint.
    static func trayText(forStatus status: String) -> String {
        isTransientToolHint(status) ? "" : status
    }
}

// MARK: Building it

extension Workspace {
    /// Clears a transient tool hint the moment its tab is left (UX-006, UX-115), falling back to the idle
    /// identity for the destination tab. Only tool instructions are cleared; an error or result the tool reported
    /// through the same string is left for its own replacement.
    func clearTransientToolHintForTabSwitch() {
        if let notice = lastCommandNotice, StatusTrayModel.isTransientToolHint(notice) {
            lastCommandNotice = nil
        }
        guard StatusTrayModel.isTransientToolHint(status) else { return }
        if page == .record, let idle = loadedRecord?.statusTrayIdleIdentity {
            status = idle
        } else if cullActive {
            status = cullReviewProgressSummary
        } else {
            status = selection?.lastPathComponent ?? ""
        }
    }

    /// The one place both split trays' inputs are gathered, called by the shell on every render.
    ///
    /// - Enforces `OA-1` / `OA-2` left toggles (`Timeline`, `Media` without file-count note, plus `Show Inspector`
    ///   whenever the Inspector is hidden).
    /// - Builds live `LastCommandState` across the active `historyDocument` (media edits, pending Auto Frame,
    ///   Unify reel, Composite, Capture Layout Studio, and Workflows Graph).
    /// - Populates `InfoScope.totalCount` from `fileScopeCounts.total` and omits `Scope` when unfiltered with no
    ///   multi-selection so library trivia never leaks into the tray.
    /// - Enforces Settings/Help tab honesty (`UX-132`): muted `Identity` (if a file is open) + `Mode` (if
    ///   Automation recording is running) + `Version` only.
    func statusTrayModel(
        regions: LuttyCore.PreviewLayout.Regions,
        recovery: [String],
        bundle: Bundle = .main
    ) -> StatusTrayModel {
        var model = StatusTrayModel()
        model.preview.inspectorShown = regions.showsInspector
        model.preview.resetUIDetail = Self.resetUIDetail(for: regions)
        let hasCompositeReturn = compositeReturn.isActive || loadedRecord?.composite.activeEditorReturnContext != nil
        model.preview.compositeReturnLabel = (!isCompositeActive && hasCompositeReturn)
            ? (compositeReturn.returnLabel ?? loadedRecord?.composite.activeEditorReturnContext?.sourceURL.lastPathComponent ?? "Composite") : nil

        // Left zone (`OA-1`, `OA-2`): Inspector first, then Timeline, then Media (without file-count trivia).
        var leftToggles = statusToggles(for: regions).map { toggle -> TrayToggleState in
            let sanitizedNote: String = if toggle.id == "media" {
                regions.selectorEligible ? "" : toggle.note
            } else {
                toggle.note
            }
            if toggle.id == "inspector", !regions.showsInspector {
                return TrayToggleState(
                    id: toggle.id,
                    title: "Show Inspector",
                    note: "",
                    shown: false,
                    enabled: toggle.enabled,
                    symbol: "sidebar.right",
                    tooltipTitle: "Show Inspector",
                    detail: toggle.detail,
                    shortcut: toggle.shortcut,
                    value: "Hidden"
                )
            }
            return TrayToggleState(
                id: toggle.id,
                title: toggle.title,
                note: sanitizedNote,
                shown: toggle.shown,
                enabled: toggle.enabled,
                symbol: toggle.symbol,
                tooltipTitle: toggle.tooltipTitle,
                detail: toggle.detail,
                shortcut: toggle.shortcut,
                value: toggle.value
            )
        }
        if !regions.showsInspector, !leftToggles.contains(where: { $0.id == "inspector" }) {
            leftToggles.insert(.showInspector, at: 0)
        }
        model.preview.left = leftToggles

        // Middle zone (`UX-131`, `UX-009`): Undo/Redo + live last-command read-out for the active document.
        model.preview.middle = currentLastCommandState
        model.preview.centreStatusText = StatusTrayModel.trayText(forStatus: status)

        // Version (`UX-209`): lowest precedence on every tab.
        let appVersion = AppVersion(bundle: bundle)
        model.info.versionLabel = appVersion.displayLabel
        model.info.versionTooltip = appVersion.detailTooltip

        // Recording state (`UX-132`): visible on every tab, including Settings and Help.
        model.info.recordingMode = currentRecordingInfoMode

        let isReferenceTab = page == .settings || page == .help || page == .updates
        let isReelSurface = (page == .unify || page == .export) && activeProject?.kind == .reel
        let isCompositeSurface = isCompositeActive || (page == .export && activeProject?.kind == .composite)
        if cullActive {
            model.info.identity = InfoIdentity(
                fileName: cullReviewProgressSummary,
                detail: nil,
                isEdited: false,
                muted: false
            )
        } else if isReelSurface {
            let projectName = activeProject?.displayName ?? "Untitled Reel"
            let detail: String? = {
                if unifyLoaded, let plan = unify.plan {
                    let shotsText = UnifyFormat.count(UnifyFormat.shotCount(in: plan), "shot")
                    return "\(shotsText) · \(UnifyFormat.duration(plan.duration)) · \(plan.width)×\(plan.height)"
                }
                if unifyLoaded {
                    let shotsText = UnifyFormat.count(unify.selection.count, "shot")
                    let size = unify.options.canvas.size
                    return "\(shotsText) · \(Int(size.width))×\(Int(size.height))"
                }
                return nil
            }()
            model.info.identity = InfoIdentity(
                fileName: projectName,
                detail: detail,
                isEdited: false,
                muted: false,
                tooltipPrefix: "Reel: "
            )
        } else if isCompositeSurface {
            let comp = loadedRecord?.composite
            let projectName = activeProject?.displayName ?? comp?.project.name ?? "Untitled Composite"
            let detail: String? = comp.map { composite in
                let sceneCount = composite.project.scenes.count
                let scenesText = "\(sceneCount) \(sceneCount == 1 ? "scene" : "scenes")"
                let out = composite.project.output
                return "\(scenesText) · \(CompositeWorkspace.shortTime(composite.duration)) · \(out.width)×\(out.height)"
            }
            model.info.identity = InfoIdentity(
                fileName: projectName,
                detail: detail,
                isEdited: false,
                muted: false,
                tooltipPrefix: "Composite: "
            )
        } else if page == .record {
            model.info.identity = InfoIdentity(
                fileName: loadedRecord?.statusTrayIdleIdentity ?? "Record · Capture · Take 1",
                detail: nil,
                isEdited: false,
                muted: false
            )
        } else if let url = selection {
            model.info.identity = InfoIdentity(
                fileName: url.lastPathComponent,
                detail: isReferenceTab ? nil : currentIdentityDetail(for: url),
                isEdited: isEdited(url),
                muted: isReferenceTab
            )
        } else if let displayName = externalViewerDisplayName, !displayName.isEmpty {
            model.info.identity = InfoIdentity(
                fileName: "Viewer on \(displayName)",
                detail: nil,
                isEdited: false,
                muted: isReferenceTab
            )
        }

        // Settings, Help, and Updates are destination tabs (`UX-132`): omit Scope, Applied, and tool Mode, showing only
        // muted Identity (if a file is open) + Mode (if recording) + Version.
        guard !isReferenceTab else { return model }

        model.info.recoveryMessages = recovery

        if !isReelSurface && !isCompositeSurface, let selection {
            let line = EditSummaryGenerator.editsLine(for: editSummaryInput(for: selection))
            model.info.applied = line.visibleSegments.map {
                InfoAppliedSegment(title: $0.title, sectionID: $0.sectionID)
            }
        }

        let counts = fileScopeCounts
        let scopeShownCount: Int? = (libraryFiltersActive || trayMedia.count != counts.total) ? trayMedia.count : nil
        let scope = InfoScope(
            selectedCount: counts.selected,
            shownCount: scopeShownCount,
            totalCount: counts.total,
            filtered: libraryFiltersActive
        )
        model.info.scope = scope.isEmpty ? nil : scope

        model.info.mode = currentCanvasToolMode
        model.info.progress = currentInfoProgress

        let tipContext = TimelyTipEngine.context(for: self, settings: .shared, appVersion: appVersion)
        if let infoTip = TimelyTipEngine.activeInfoTip(for: tipContext) {
            model.info.activeTip = infoTip
            model.info.tip = infoTip.text
        }
        return model
    }

    // MARK: Private builders

    private var currentLastCommandState: LastCommandState {
        let activeDoc = historyDocument
        let undoTitle = formattedHistoryTitle(for: .undo, document: activeDoc)
        let redoTitle = formattedHistoryTitle(for: .redo, document: activeDoc)
        switch activeDoc {
        case .reel:
            return LastCommandState(
                undoTitle: undoTitle,
                redoTitle: redoTitle,
                readout: Self.commandReadout(fromUndoTitle: undoTitle, notice: lastCommandNotice),
                undoDetail: undoTitle.map { "\($0). Grade edits are undone on their own tabs." }
                    ?? "No Reel change to undo.",
                redoDetail: redoTitle.map { "\($0). Grade edits are redone on their own tabs." }
                    ?? "No Reel change to redo."
            )
        case .composite:
            return LastCommandState(
                undoTitle: undoTitle,
                redoTitle: redoTitle,
                readout: Self.commandReadout(fromUndoTitle: undoTitle, notice: lastCommandNotice),
                undoDetail: undoTitle.map { "\($0)." } ?? "No Composite change to undo.",
                redoDetail: redoTitle.map { "\($0)." } ?? "No Composite change to redo."
            )
        case .recordCapture:
            let domainName = activeProject?.kind == .stream ? "Stream Layout" : "Capture Layout"
            return LastCommandState(
                undoTitle: undoTitle,
                redoTitle: redoTitle,
                readout: Self.commandReadout(fromUndoTitle: undoTitle, notice: lastCommandNotice),
                undoDetail: undoTitle.map { "\($0)." } ?? "No \(domainName) change to undo.",
                redoDetail: redoTitle.map { "\($0)." } ?? "No \(domainName) change to redo."
            )
        case .workflowGraph:
            return LastCommandState(
                undoTitle: undoTitle,
                redoTitle: redoTitle,
                readout: Self.commandReadout(fromUndoTitle: undoTitle, notice: lastCommandNotice),
                undoDetail: undoTitle.map { "\($0)." } ?? "No graph change to undo.",
                redoDetail: redoTitle.map { "\($0)." } ?? "No graph change to redo."
            )
        case .edits:
            let hasPendingAutoFrameUndo = cropEditing && autoFrameUndo != nil
            let undo = editHistory.availability(.undo)
            let redo = editHistory.availability(.redo)
            let undoDetail: String = if hasPendingAutoFrameUndo {
                "Restore the crop from before the Auto Frame suggestion."
            } else {
                undo.reason
                    ?? undoTitle.map { "\($0)." }
                    ?? "No edits to undo."
            }
            let redoDetail: String = redo.reason
                ?? redoTitle.map { "\($0)." }
                ?? "No edits to redo."
            let readout: String? = if let notice = lastCommandNotice, !notice.isEmpty {
                notice
            } else if hasPendingAutoFrameUndo {
                undoTitle.map { Self.strippingHistoryPrefix($0, direction: .undo) } ?? "Auto Frame"
            } else if let entry = undo.entry {
                editReadout(for: entry)
            } else {
                nil
            }
            return LastCommandState(
                undoTitle: undoTitle,
                redoTitle: redoTitle,
                readout: readout,
                undoDetail: undoDetail,
                redoDetail: redoDetail
            )
        }
    }

    private func editReadout(for entry: EditHistoryEntry) -> String? {
        let normalized = entry.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "reset edits" || normalized == "revert edits" {
            if entry.media.count == 1 {
                return "Reverted edits on \(entry.media[0].lastPathComponent) — Undo restores"
            }
            return "Reverted edits — Undo restores"
        }
        return formattedEditHistoryAction(for: entry)
    }

    private static func commandReadout(fromUndoTitle undoTitle: String?, notice: String?) -> String? {
        if let notice, !notice.isEmpty { return notice }
        guard let undoTitle, !undoTitle.isEmpty else { return nil }
        if undoTitle.hasPrefix("Undo ") {
            let trimmed = String(undoTitle.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? undoTitle : trimmed
        }
        return undoTitle
    }

    private var currentCanvasToolMode: InfoMode? {
        if retouchEditing {
            return InfoMode(
                name: "Retouch",
                detail: nil,
                kind: .tool,
                tooltipDetail: "Retouch mode is active. Click to leave Retouch."
            )
        }
        if brushEditing {
            return InfoMode(
                name: "Painting",
                detail: nil,
                kind: .tool,
                tooltipDetail: "Style brush mode is active. Click to leave Painting."
            )
        }
        if cropEditing {
            return InfoMode(
                name: "Cropping",
                detail: nil,
                kind: .tool,
                tooltipDetail: "Crop mode is active. Click to focus Picture › Crop."
            )
        }
        if cinematicFocusOverlayActive {
            return InfoMode(
                name: "Cinematic Focus",
                detail: nil,
                kind: .tool,
                tooltipDetail: "Subject picking for Cinematic Focus is active. Click to cancel or press Esc."
            )
        }
        if depthFocusOverlayActive || depthMaskPickOverlayActive {
            return InfoMode(
                name: "Pick Focus",
                detail: nil,
                kind: .tool,
                tooltipDetail: "Depth focus picking is active. Click to cancel or press Esc."
            )
        }
        if let compareMode {
            let label = compareMode == "creative" ? "Before Styles" : "Original"
            return InfoMode(
                name: "Comparing",
                detail: label,
                kind: .tool,
                tooltipDetail: compareMode == "creative"
                    ? "Comparing before creative styles. Release Compare to return to the edited view."
                    : "Comparing to the original picture. Release Compare to return to the edited view."
            )
        }
        if isComparingMatchReference && viewerReferenceCompareAllowed {
            return InfoMode(
                name: "Comparing",
                detail: "Reference",
                kind: .tool,
                tooltipDetail: "Comparing against the Shot Match reference. Press Esc to return to the edited view."
            )
        }
        if isWorkflowGraphCanvasActive {
            return InfoMode(
                name: automation.workflowGraphModeSummary,
                detail: nil,
                kind: .tool,
                tooltipDetail: "Workflow Graph mode is active. Click or press Esc to return to List view."
            )
        }
        return nil
    }

    private var currentRecordingInfoMode: InfoMode? {
        if let activeCapture = loadedRecord?.statusTrayActiveRecordingStatus {
            return InfoMode(
                name: activeCapture,
                detail: nil,
                kind: .recording,
                recordedStepCount: nil,
                tooltipDetail: "Recording in progress. Click to open Record › Capture."
            )
        }
        if automation.isRecording, let summary = automation.recordingInfoSummary {
            let detail: String = if let asset = automation.recordingAsset {
                "Recording steps for \(asset.lastPathComponent). Click to pause recording."
            } else if automation.recordingUnify {
                "Recording Reel steps. Click to pause recording."
            } else {
                "Recording Composite steps. Click to pause recording."
            }
            return InfoMode(
                name: summary,
                detail: nil,
                kind: .recording,
                recordedStepCount: nil,
                tooltipDetail: detail
            )
        }
        return nil
    }

    private var currentInfoProgress: InfoProgress? {
        let activeEntries = jobs.entries.filter { $0.state.isActive }
        let fractions = activeEntries.compactMap(\.fraction)
        let combinedFraction: Double? = fractions.isEmpty
            ? nil
            : fractions.reduce(0, +) / Double(fractions.count)
        let activeCount = activeEntries.count
        if activeCount > 0 {
            return InfoProgress(
                summary: "\(activeCount) active",
                fraction: combinedFraction,
                isPaused: false
            )
        }
        if exporting {
            return InfoProgress(summary: "1 active", fraction: nil, isPaused: false)
        }
        let readyCount = jobs.readyDownloadCount
        if readyCount > 0 {
            return InfoProgress(
                summary: "\(readyCount) ready",
                fraction: nil,
                isPaused: false,
                isReady: true
            )
        }
        let pausedCount = jobs.entries.count(where: { $0.state == .paused && $0.attachment?.isReadyDownload != true })
        if pausedCount > 0 {
            return InfoProgress(
                summary: "\(pausedCount) paused",
                fraction: nil,
                isPaused: true
            )
        }
        return nil
    }

    private func currentIdentityDetail(for url: URL) -> String? {
        var parts: [String] = []
        let video = GradeEngine.isVideo(url)
        let formatTag: String? = switch grade.input {
        case .hlg: "HLG · HDR"
        case .pq: "PQ · HDR"
        case .slog3Cine: "S-Log3 Cine"
        case .slog3Gamut3: "S-Log3"
        case .appleLog: "Apple Log"
        case .cameraRaw: "RAW"
        case .display: isRawStill ? "RAW" : (video ? "Rec.709" : nil)
        }
        if let formatTag { parts.append(formatTag) }
        if video, sourceDuration.isFinite, sourceDuration > 0 {
            parts.append(Self.compactDuration(sourceDuration))
        }
        if sourceSize.width > 0, sourceSize.height > 0 {
            let w = Int(sourceSize.width.rounded())
            let h = Int(sourceSize.height.rounded())
            parts.append("\(w)×\(h)")
        }
        if let displayName = externalViewerDisplayName, !displayName.isEmpty {
            parts.append("Viewer on \(displayName)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func compactDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
