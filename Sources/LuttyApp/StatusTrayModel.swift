import Foundation
import LuttyCore

/// The typed input contract for the two split bottom trays (plan 65 UX-006, UXP-6; geometry in plan 58 UX-131/132).
///
/// This file defines *what* the trays may show, never how they are laid out. Wave 2 (plans 57/58) splits the one
/// `StatusLine` bar into a preview tray under the preview column and an info area under the inspector column; both
/// render from a single `StatusTrayModel` built centrally here, so no call site writes ad-hoc status text and the
/// precedence and lifetime rules exist exactly once. Until that geometry lands, today's `StatusLine` consumes the
/// model's centre text, which already enforces the two quick-win rules: static tool instructions never reach a
/// tray, and the current file's name is never suppressed.
///
/// The model lives in LuttyApp, not LuttyCore, because it is pure view state for the app's shell: nothing in the
/// CLI, Automation or edit history consumes it (the CLI reports its own layout state), and its only Core input is
/// the `EditHistory` label formatter. It is not undoable and is never recorded by Automation.

// MARK: Preview tray

/// One Show/Hide region toggle's state in the preview tray's left zone, in fixed order.
struct TrayToggleState: Equatable, Sendable {
    let id: String
    let title: String
    var note = ""
    var shown = false
    var enabled = true
}

/// What the preview tray's middle zone names: the exact steps its Undo and Redo buttons will apply, worded by
/// `EditHistoryLabelFormatter` so the read-out, the Edit menu and History can never disagree (UX-009).
struct LastCommandState: Equatable, Sendable {
    /// "Undo Split at 0:02.4 · Lavender.mov", or nil when there is nothing to undo.
    var undoTitle: String?
    var redoTitle: String?
    /// The last command without its "Undo" prefix, for the read-out between the buttons; nil when history is empty.
    var readout: String?
}

/// The preview tray (UX-131): controls under the preview column, ending at the preview's right edge.
struct PreviewTrayModel: Equatable, Sendable {
    /// The right zone's actions. Their order is the contract (`OA-1`): the window reset and the file reset stay
    /// separated by Jobs and History.
    enum RightAction: CaseIterable, Equatable, Sendable {
        case resetUI, jobs, history, revertEdits
    }

    /// Left: Timeline, then Media, then Inspector while the inspector is hidden, in the shell's fixed order.
    var left: [TrayToggleState] = []
    /// Middle: Undo and Redo plus the last-command read-out.
    var middle = LastCommandState()
    /// Today's single bar still prints a centre status text; Wave 2 folds transient confirmations into the
    /// read-out above and drops this. It never contains a tool hint (see `StatusTrayModel.isTransientToolHint`).
    var centreStatusText = ""
    var rightOrder: [RightAction] = RightAction.allCases
}

// MARK: Info area

/// The info area's five fixed state slots (UX-132), plus the recovery/error channel and the first-run tip slot.
/// Each slot is omitted when empty. When space is short they win in this order, for VoiceOver announcements too:
///
///     Mode > Recovery/error > Progress > Applied > Identity/Scope
///
/// The filename is middle-truncated before any count is dropped (a Wave 2 rendering rule; the model keeps the
/// parts separate so it can).
enum InfoSlotKind: CaseIterable, Equatable, Sendable {
    case mode, recovery, progress, applied, identity, scope, tip

    /// Higher precedence first.
    static let precedenceOrder: [InfoSlotKind] = [.mode, .recovery, .progress, .applied, .identity, .scope, .tip]
}

/// What the current file is: its name, its key facts ("0:08 · 3840×2160 · HDR" — supplied by the Media tab in a
/// later wave), and whether it carries edits (the dot from UXP-3).
struct InfoIdentity: Equatable, Sendable {
    var fileName: String
    var detail: String?
    var isEdited = false
}

/// What an action will touch, in UXP-5's words: selected and shown counts, and whether a filter is active.
struct InfoScope: Equatable, Sendable {
    var selectedCount = 0
    var shownCount: Int?
    /// The whole folder's file count for an "x of y shown" line, when the folder model provides one.
    var totalCount: Int?
    var filtered = false

    /// "3 selected · 12 of 240 shown · Filtered". Empty when nothing is counted or filtered.
    var summary: String {
        var parts: [String] = []
        if selectedCount > 0 { parts.append("\(selectedCount) selected") }
        if let shownCount {
            parts.append(totalCount.map { "\(shownCount) of \($0) shown" } ?? "\(shownCount) shown")
        }
        if filtered { parts.append("Filtered") }
        return parts.joined(separator: " · ")
    }
}

/// One segment of the compact Edits summary. `sectionID` is the registry id the segment jumps to when clicked
/// (through the same `openInspectorSection` path as the palette); the summary generator itself is UX-004's work.
struct InfoAppliedSegment: Equatable, Sendable {
    var title: String
    var sectionID: String?
}

/// The mode that owns the pointer, mirroring the on-canvas mode bar (UXP-4), or the Automation recording state.
struct InfoMode: Equatable, Sendable {
    var name: String
    var detail: String?
}

/// One line of background progress, with its fraction when the job reports one. Clicking opens Jobs in Wave 2.
struct InfoProgress: Equatable, Sendable {
    var summary: String
    var fraction: Double?
}

struct InfoAreaModel: Equatable, Sendable {
    var identity: InfoIdentity?
    var scope: InfoScope?
    var applied: [InfoAppliedSegment] = []
    var mode: InfoMode?
    var progress: InfoProgress?
    /// Recovery and error lines, which outrank everything except an active mode.
    var recoveryMessages: [String] = []
    /// The dismissible first-run tip (UX-129); lowest precedence, and never a tool instruction.
    var tip: String?

    func hasContent(_ kind: InfoSlotKind) -> Bool {
        switch kind {
        case .mode: return mode != nil
        case .recovery: return !recoveryMessages.isEmpty
        case .progress: return progress != nil
        case .applied: return !applied.isEmpty
        case .identity: return identity != nil
        case .scope: return scope.map { !$0.summary.isEmpty } ?? false
        case .tip: return tip != nil
        }
    }

    /// The populated slots in precedence order, for rendering and VoiceOver alike.
    var orderedPresentKinds: [InfoSlotKind] {
        InfoSlotKind.precedenceOrder.filter { hasContent($0) }
    }

    /// The slots that survive when only `limit` fit: the highest-precedence ones win.
    func visibleKinds(limit: Int) -> [InfoSlotKind] {
        Array(orderedPresentKinds.prefix(max(0, limit)))
    }

    /// The Applied slot's one line: "Teal & Amber · 2 brushes · 9:16 crop".
    var appliedText: String {
        applied.map(\.title).joined(separator: " · ")
    }

    /// The single truncated line the info area collapses into while the inspector is hidden: identity and mode.
    var collapsedLine: String {
        [identity?.fileName, mode?.name].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: The pair

struct StatusTrayModel: Equatable, Sendable {
    var preview = PreviewTrayModel()
    var info = InfoAreaModel()

    /// The static tool instructions that must never appear in either tray (UXP-6). They are written to the shared
    /// status string by their tool today (Retouch's begin and tool-selection messages) and stay true, if at all,
    /// only inside the tool's own section or mode bar. The match is deliberately narrow — the instructional
    /// messages only — so a tool's result and error lines, which also travel the status string for now, are not
    /// silently swallowed; the full lifetime rules land with the two-tray geometry in Wave 2.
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
    /// Clears a transient tool hint the moment its tab is left (the UX-006 quick win), falling back to the idle
    /// identity the status setters themselves restore elsewhere: the current file's name. Only tool instructions
    /// are cleared; an error or result the tool reported through the same string is left for its own replacement.
    func clearTransientToolHintForTabSwitch() {
        guard StatusTrayModel.isTransientToolHint(status) else { return }
        status = selection?.lastPathComponent ?? ""
    }

    /// The one place the trays' inputs are gathered, called by the shell on every render. Fields with no central
    /// source yet stay empty rather than inventing one: the identity key facts (the Media tab's read-outs) are a
    /// later wave, and the scope has no whole-folder total here. The Applied slot reuses UX-004's derived edits
    /// line over the current file's committed grade, the same projection the tab headers read.
    func statusTrayModel(regions: LuttyCore.PreviewLayout.Regions, recovery: [String]) -> StatusTrayModel {
        var model = StatusTrayModel()
        model.preview.left = statusToggles(for: regions).map {
            TrayToggleState(id: $0.id, title: $0.title, note: $0.note, shown: $0.shown, enabled: $0.enabled)
        }
        let undoEntry = editHistory.availability(.undo).entry
        let redoEntry = editHistory.availability(.redo).entry
        model.preview.middle = LastCommandState(
            undoTitle: undoEntry.map { EditHistoryLabelFormatter.title(for: .undo, entry: $0) },
            redoTitle: redoEntry.map { EditHistoryLabelFormatter.title(for: .redo, entry: $0) },
            readout: EditHistoryLabelFormatter.lastCommandReadout(for: undoEntry)
        )
        // No filename suppression: the idle status text is the current file's name, and identity is a destination
        // of the info area, not a blank. Only tool hints are withheld, at the input, once.
        model.preview.centreStatusText = StatusTrayModel.trayText(forStatus: status)

        model.info.identity = selection.map { url in
            InfoIdentity(fileName: url.lastPathComponent, detail: nil, isEdited: isEdited(url))
        }
        model.info.recoveryMessages = recovery

        // Settings and Help are destination tabs: the info area shows Identity only there.
        guard page != .settings, page != .help else { return model }

        if let selection {
            let line = EditSummaryGenerator.editsLine(for: editSummaryInput(for: selection))
            model.info.applied = line.visibleSegments.map {
                InfoAppliedSegment(title: $0.title, sectionID: $0.sectionID)
            }
        }
        model.info.scope = InfoScope(
            selectedCount: batchSelection.count,
            shownCount: trayMedia.count,
            totalCount: nil,
            filtered: libraryFiltersActive
        )
        model.info.mode = currentInfoMode
        if exporting {
            model.info.progress = InfoProgress(summary: "Exporting", fraction: nil)
        } else if jobs.activeCount > 0 {
            let count = jobs.activeCount
            model.info.progress = InfoProgress(
                summary: count == 1 ? "1 background job running" : "\(count) background jobs running",
                fraction: nil
            )
        }
        return model
    }

    /// The pointer-owning mode for the info area's Mode slot, in the mode bar's words. Naming a mode here never
    /// enters or leaves one; it only mirrors the mode the tabs already manage.
    private var currentInfoMode: InfoMode? {
        if retouchEditing { return InfoMode(name: "Retouch", detail: nil) }
        if brushEditing { return InfoMode(name: "Painting", detail: nil) }
        if cropEditing { return InfoMode(name: "Cropping", detail: nil) }
        if automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite {
            return InfoMode(name: "Recording steps", detail: nil)
        }
        return nil
    }
}
