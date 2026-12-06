import LuttyCore
import SwiftUI

/// Which edits the History popover lists (plan 65 UX-009). Current File is the default, so the next Undo is read
/// against the file on screen; All Edits and the per-tab scopes stay one click away in the same picker. The
/// choice is remembered for the session in the popover's navigation state — it is view state, not a setting.
private enum HistoryScopeSelection: Hashable {
    case currentFile, allEdits, scope(EditScope)
}

/// Edit History status-bar item (plan 58): opens the Edit History popover anchored above the lower-right status bar.
struct HistoryStatusItem: View {
    let history: EditHistory
    let scope: EditScope?
    /// The current file, for the Current File history scope. Nil leaves that scope out of the picker.
    var currentMedia: URL? = nil
    /// The Unify reel when the tab's Undo and Redo act on it. The quick Undo/Redo buttons and tooltip follow
    /// the reel's history, matching the Edit menu and keyboard; the step list still browses media edits.
    var reel: UnifyWorkspace? = nil
    /// The Composite project when Record › Composite's Undo and Redo are active.
    var composite: CompositeWorkspace? = nil
    /// The Capture Layout Studio when Record › Capture's Undo and Redo are active.
    var recordCapture: RecordWorkspace? = nil
    /// The workflow graph editor when Workflows › Graph's Undo and Redo are active.
    var workflowGraph: AutomationWorkspace? = nil
    @Binding var showHistory: Bool
    let apply: (EditDirection, EditScope?, UUID?) -> Void

    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var navigation = Navigation()

    @MainActor private final class Navigation: ObservableObject {
        @Published var direction = EditDirection.undo
        /// Defaults to Current File (UX-009) and is not reset on open, so the scope picked last time is the scope
        /// seen next time, for as long as this session's status item lives.
        @Published var scopeSelection = HistoryScopeSelection.currentFile
        @Published var target: UUID?
    }

    var body: some View {
        Group {
            if let reel {
                ReelHistoryTrigger(unify: reel, showHistory: showHistory, toggle: toggle)
            } else if let composite {
                CompositeHistoryTrigger(composite: composite, showHistory: showHistory, toggle: toggle)
            } else if let recordCapture {
                RecordCaptureHistoryTrigger(record: recordCapture, showHistory: showHistory, toggle: toggle)
            } else if let workflowGraph {
                WorkflowGraphHistoryTrigger(automation: workflowGraph, showHistory: showHistory, toggle: toggle)
            } else {
                StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                           active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                           tooltip: "Edit History", detail: editTooltipDetail,
                           shortcut: .showHistory, action: toggle)
            }
        }
        .popover(isPresented: $showHistory, arrowEdge: .top) { historyPanel }
        .onChange(of: scope) { _, current in
            // A remembered per-tab scope belongs to its tab: on another tab it softens back to the default rather
            // than naming a scope the picker no longer offers. Timeline is offered on every tab, so it stays.
            if case .scope(let remembered) = navigation.scopeSelection,
               remembered != current, remembered != .timeline {
                navigation.scopeSelection = .currentFile
            }
        }
        .onChange(of: currentMedia) { _, current in
            if current == nil, navigation.scopeSelection == .currentFile {
                navigation.scopeSelection = .allEdits
            }
        }
    }

    private func toggle() {
        OptionTooltips.dismissAll()
        if showHistory {
            showHistory = false
        } else {
            open(.undo)
        }
    }

    fileprivate static func shortcutHint(for action: ShortcutAction, shortcuts: ShortcutProfile) -> String {
        shortcuts.bindings(for: action).first.map { " (\($0.display))" } ?? ""
    }

    private var editTooltipDetail: String {
        let undo = history.availability(.undo)
        let redo = history.availability(.redo)
        let undoKey = Self.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = Self.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        var parts: [String] = []
        if let entry = undo.entry {
            parts.append("\(EditHistoryLabelFormatter.title(for: .undo, entry: entry))\(undoKey)")
        } else {
            parts.append("Undo\(undoKey)")
        }
        if let entry = redo.entry {
            parts.append("\(EditHistoryLabelFormatter.title(for: .redo, entry: entry))\(redoKey)")
        } else {
            parts.append("Redo\(redoKey)")
        }
        return parts.joined(separator: " · ") + ". Click to browse edit history."
    }

    /// The `EditScope` the picker selection hands to `EditHistory`: a per-tab scope filters by tab, All Edits and
    /// Current File do not (Current File filters the listed entries by their recorded media instead).
    private var pickedEditScope: EditScope? {
        if case .scope(let picked) = navigation.scopeSelection { return picked }
        return nil
    }

    /// The scope an apply through the picked target runs under. All Edits walks the whole journal back to the
    /// target; a per-tab scope and Current File each apply the one named step — Current File through that step's
    /// own tab scope, because `EditHistory` scopes are tabs, not files.
    private func applyScope(for targetEntry: EditHistoryEntry?) -> EditScope? {
        switch navigation.scopeSelection {
        case .allEdits: return nil
        case .scope(let picked): return picked
        case .currentFile: return targetEntry?.scope
        }
    }

    private var historyPanel: some View {
        var choices = history.choices(navigation.direction, scope: pickedEditScope)
        if navigation.scopeSelection == .currentFile, let currentMedia {
            choices = choices.filter { $0.media.contains(currentMedia) }
        }
        let targetEntry = choices.first { $0.id == navigation.target }
        let targetIndex = choices.firstIndex { $0.id == navigation.target }
        let count = targetIndex.map { navigation.scopeSelection == .allEdits ? $0 + 1 : 1 } ?? 0
        let stepScope = applyScope(for: targetEntry)
        let detail = navigation.target.flatMap { target in
            stepScope.flatMap { history.availability(navigation.direction, scope: $0, target: target).reason }
        }
        let oppositeDirection: EditDirection = navigation.direction == .undo ? .redo : .undo
        var oppositeChoices = history.choices(oppositeDirection, scope: pickedEditScope)
        if navigation.scopeSelection == .currentFile, let currentMedia {
            oppositeChoices = oppositeChoices.filter { $0.media.contains(currentMedia) }
        }
        let hasOpposite = !oppositeChoices.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let reel {
                    ReelHistoryQuickButtons(unify: reel) { apply($0, nil, nil) }
                } else if let composite {
                    CompositeHistoryQuickButtons(composite: composite) { apply($0, nil, nil) }
                } else if let recordCapture {
                    RecordCaptureHistoryQuickButtons(record: recordCapture) { apply($0, nil, nil) }
                } else if let workflowGraph {
                    WorkflowGraphHistoryQuickButtons(automation: workflowGraph) { apply($0, nil, nil) }
                } else {
                    Text(navigation.direction.title)
                        .font(LuttyTheme.sectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .accessibilityAddTraits(.isHeader)
                }
                if hasOpposite {
                    Button(oppositeDirection.title) {
                        navigation.direction = oppositeDirection
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .fixedSize()
                    .optionTooltip("Switch to \(oppositeDirection.title)", detail: "Browse edits available to \(oppositeDirection.title.lowercased()).")
                }
                Spacer(minLength: 4)
                LuttyPicker("History scope", selection: $navigation.scopeSelection, choices: scopes, showsTitle: false)
            }

            // Name the file and tab the next step acts on (UX-009) — under All Edits it is often a file that is
            // not on screen. On tabs whose ⌘Z acts on another document (reel, Composite, graph), those quick
            // buttons above already name their own next step, so this media-edits header stays out of their way.
            if reel == nil, composite == nil, recordCapture == nil, workflowGraph == nil,
               let next = history.availability(navigation.direction).entry {
                Text(EditHistoryLabelFormatter.nextHeader(for: navigation.direction, entry: next))
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
            }

            if choices.isEmpty {
                Text("No edits to \(navigation.direction.title.lowercased()).")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 102)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(choices) { entry in
                            Button {
                                navigation.target = entry.id
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.label)
                                            .font(LuttyTheme.secondaryFont.weight(.medium))
                                            .lineLimit(1)
                                        Text(entrySubtitle(entry))
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if navigation.target == entry.id {
                                        Image(systemName: "checkmark").foregroundStyle(LuttyTheme.accent)
                                    }
                                }
                                .padding(5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(navigation.target == entry.id ? .isSelected : [])
                        }
                    }
                }
                .frame(maxHeight: 245)

                if let detail {
                    Text(detail).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                }
                LuttyIconButton(title: count == 0 ? navigation.direction.title :
                                    "\(navigation.direction.title) \(count) \(count == 1 ? "Edit" : "Edits")",
                                systemImage: navigation.direction == .undo ? "arrow.uturn.backward" : "arrow.uturn.forward",
                                prominent: true,
                                showsTitle: true) {
                    guard let target = navigation.target else { return }
                    apply(navigation.direction, stepScope, target)
                    showHistory = false
                }
                .disabled(count == 0 || detail != nil)
            }
        }
        .padding(12)
        .frame(width: 315)
        .background(LuttyTheme.inspector)
        .onChange(of: navigation.direction) { _, _ in navigation.target = nil }
        .onChange(of: navigation.scopeSelection) { _, _ in navigation.target = nil }
        // The popover can also be presented without `open(_:)` (the Edit menu's Edit History), so the impossible
        // scope is corrected here too, not only in `open(_:)`.
        .onAppear {
            if navigation.scopeSelection == .currentFile, currentMedia == nil {
                navigation.scopeSelection = .allEdits
            }
        }
    }

    private var scopes: [LuttyChoice<HistoryScopeSelection>] {
        var choices: [LuttyChoice<HistoryScopeSelection>] = []
        if currentMedia != nil { choices.append(.init(.currentFile, "Current File")) }
        choices.append(.init(.allEdits, "All Edits"))
        if let scope { choices.append(.init(.scope(scope), scope.title)) }
        if scope != .timeline, history.entries.contains(where: { $0.scope == .timeline }) {
            choices.append(.init(.scope(.timeline), "Timeline"))
        }
        return choices
    }

    private func entrySubtitle(_ entry: EditHistoryEntry) -> String {
        let media = entry.media.count == 1 ? entry.media[0].lastPathComponent : "\(entry.media.count) items"
        var parts = [entry.scope.title, media]
        // The second line quotes the step's before → after where the recorded payload provides one (UX-009);
        // `EditHistory.valueDetail` says which entries that covers and why the rest stay unquoted.
        if let value = history.valueDetail(for: entry.id) { parts.append(value) }
        return parts.joined(separator: " · ")
    }

    private func open(_ direction: EditDirection) {
        navigation.direction = direction
        // The scope is remembered (UX-009); only an impossible one falls back: Current File with no file open.
        if navigation.scopeSelection == .currentFile, currentMedia == nil {
            navigation.scopeSelection = .allEdits
        }
        navigation.target = nil
        showHistory = true
    }
}

/// Observes `UnifyWorkspace` when the active tab uses reel history so the status bar's History tooltip stays live.
private struct ReelHistoryTrigger: View {
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "Edit History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = unify.canUndo ? "\(unify.undoTitle ?? "Undo Unify Change")\(undoKey)" : "Undo\(undoKey)"
        let redo = unify.canRedo ? "\(unify.redoTitle ?? "Redo Unify Change")\(redoKey)" : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover while on Unify, following the reel's own history.
private struct ReelHistoryQuickButtons: View {
    @ObservedObject var unify: UnifyWorkspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: unify.canUndo, title: unify.undoTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: unify.canRedo, title: unify.redoTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let detail = canApply
            ? "\(title ?? "\(direction.title) Unify Change"). Grade edits are undone on their own tabs."
            : "No Unify change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
    }
}

/// Observes `CompositeWorkspace` when Record › Composite uses its own history so the status bar's History
/// tooltip stays live.
private struct CompositeHistoryTrigger: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "Edit History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = composite.canUndo ? "\(composite.undoTitle ?? "Undo Composite Change")\(undoKey)" : "Undo\(undoKey)"
        let redo = composite.canRedo ? "\(composite.redoTitle ?? "Redo Composite Change")\(redoKey)" : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover in Record › Composite, following the Composite project's
/// own history.
private struct CompositeHistoryQuickButtons: View {
    @ObservedObject var composite: CompositeWorkspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: composite.canUndo, title: composite.undoTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: composite.canRedo, title: composite.redoTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let detail = canApply
            ? "\(title ?? "\(direction.title) Composite Change")."
            : "No Composite change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
    }
}

/// Observes `RecordWorkspace` when Record › Capture (while idle) uses Capture Layout Studio history so
/// the status bar's History tooltip stays live.
private struct RecordCaptureHistoryTrigger: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "Edit History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = record.canUndoLayout ? "\(record.undoLayoutTitle ?? "Undo Layout Change")\(undoKey)" : "Undo\(undoKey)"
        let redo = record.canRedoLayout ? "\(record.redoLayoutTitle ?? "Redo Layout Change")\(redoKey)" : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover in Record › Capture (while idle), following the Capture
/// Layout Studio's own history.
private struct RecordCaptureHistoryQuickButtons: View {
    @ObservedObject var record: RecordWorkspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: record.canUndoLayout, title: record.undoLayoutTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: record.canRedoLayout, title: record.redoLayoutTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let detail = canApply
            ? "\(title ?? "\(direction.title) Layout Change")."
            : "No Layout change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
    }
}

/// Observes `AutomationWorkspace` when Workflows › Graph uses its own history so the status bar's History
/// tooltip stays live.
private struct WorkflowGraphHistoryTrigger: View {
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "Edit History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = automation.canUndoGraph ? "\(automation.undoGraphTitle ?? "Undo Graph Change")\(undoKey)" : "Undo\(undoKey)"
        let redo = automation.canRedoGraph ? "\(automation.redoGraphTitle ?? "Redo Graph Change")\(redoKey)" : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover in Workflows › Graph, following the graph's own undo stack.
private struct WorkflowGraphHistoryQuickButtons: View {
    @ObservedObject var automation: AutomationWorkspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: automation.canUndoGraph, title: automation.undoGraphTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: automation.canRedoGraph, title: automation.redoGraphTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let detail = canApply
            ? "\(title ?? "\(direction.title) Graph Change")."
            : "No graph change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
    }
}

/// Live Undo and Redo controls at the right end of `StatusLine`, following the active `HistoryDocument`
/// (media edits, Unify reel, Record › Composite, Record › Capture Layout Studio, or Workflows › Graph).
struct HistoryUndoRedoStatusItems: View {
    let history: EditHistory
    var reel: UnifyWorkspace? = nil
    var composite: CompositeWorkspace? = nil
    var recordCapture: RecordWorkspace? = nil
    var workflowGraph: AutomationWorkspace? = nil
    var hasPendingAutoFrameUndo: Bool = false
    var showsTitles: Bool = true
    let apply: (EditDirection) -> Void

    var body: some View {
        if let reel {
            ReelHistoryUndoRedoStatusItems(unify: reel, showsTitles: showsTitles, apply: apply)
        } else if let composite {
            CompositeHistoryUndoRedoStatusItems(composite: composite, showsTitles: showsTitles, apply: apply)
        } else if let recordCapture {
            RecordCaptureHistoryUndoRedoStatusItems(record: recordCapture, showsTitles: showsTitles, apply: apply)
        } else if let workflowGraph {
            WorkflowGraphHistoryUndoRedoStatusItems(automation: workflowGraph, showsTitles: showsTitles, apply: apply)
        } else {
            editItems
        }
    }

    @ViewBuilder
    private var editItems: some View {
        let undo = history.availability(.undo)
        let canUndo = undo.canApply || hasPendingAutoFrameUndo
        let undoTooltip = hasPendingAutoFrameUndo
            ? "Undo Auto Frame"
            : (undo.entry.map { EditHistoryLabelFormatter.title(for: .undo, entry: $0) } ?? "Undo")
        let undoDetail = hasPendingAutoFrameUndo
            ? "Restore the crop from before the Auto Frame suggestion."
            : (undo.reason ?? undo.entry.map { "\(EditHistoryLabelFormatter.title(for: .undo, entry: $0))." }
                ?? "No edits to undo.")

        let redo = history.availability(.redo)
        let redoTooltip = redo.entry.map { EditHistoryLabelFormatter.title(for: .redo, entry: $0) } ?? "Redo"
        let redoDetail = redo.reason
            ?? redo.entry.map { "\(EditHistoryLabelFormatter.title(for: .redo, entry: $0))." }
            ?? "No edits to redo."

        StatusItem(id: "undo", symbol: "arrow.uturn.backward", title: "Undo", showsTitle: showsTitles,
                   active: canUndo, enabled: canUndo, tooltip: undoTooltip, detail: undoDetail,
                   shortcut: .undo) {
            apply(.undo)
        }
        StatusItem(id: "redo", symbol: "arrow.uturn.forward", title: "Redo", showsTitle: showsTitles,
                   active: redo.canApply, enabled: redo.canApply, tooltip: redoTooltip, detail: redoDetail,
                   shortcut: .redo) {
            apply(.redo)
        }
    }
}

private struct ReelHistoryUndoRedoStatusItems: View {
    @ObservedObject var unify: UnifyWorkspace
    let showsTitles: Bool
    let apply: (EditDirection) -> Void

    var body: some View {
        item(.undo, id: "undo", symbol: "arrow.uturn.backward", canApply: unify.canUndo, title: unify.undoTitle)
        item(.redo, id: "redo", symbol: "arrow.uturn.forward", canApply: unify.canRedo, title: unify.redoTitle)
    }

    private func item(_ direction: EditDirection, id: String, symbol: String, canApply: Bool, title: String?) -> some View {
        let tooltip = canApply ? (title ?? "\(direction.title) Unify Change") : direction.title
        let detail = canApply
            ? "\(title ?? "\(direction.title) Unify Change"). Grade edits are undone on their own tabs."
            : "No Unify change to \(direction.title.lowercased())."
        return StatusItem(id: id, symbol: symbol, title: direction.title, showsTitle: showsTitles,
                          active: canApply, enabled: canApply, tooltip: tooltip, detail: detail,
                          shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
    }
}

private struct WorkflowGraphHistoryUndoRedoStatusItems: View {
    @ObservedObject var automation: AutomationWorkspace
    let showsTitles: Bool
    let apply: (EditDirection) -> Void

    var body: some View {
        item(.undo, id: "undo", symbol: "arrow.uturn.backward", canApply: automation.canUndoGraph, title: automation.undoGraphTitle)
        item(.redo, id: "redo", symbol: "arrow.uturn.forward", canApply: automation.canRedoGraph, title: automation.redoGraphTitle)
    }

    private func item(_ direction: EditDirection, id: String, symbol: String, canApply: Bool, title: String?) -> some View {
        let tooltip = canApply ? (title ?? "\(direction.title) Graph Change") : direction.title
        let detail = canApply
            ? "\(title ?? "\(direction.title) Graph Change")."
            : "No graph change to \(direction.title.lowercased())."
        return StatusItem(id: id, symbol: symbol, title: direction.title, showsTitle: showsTitles,
                          active: canApply, enabled: canApply, tooltip: tooltip, detail: detail,
                          shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
    }
}

private struct CompositeHistoryUndoRedoStatusItems: View {
    @ObservedObject var composite: CompositeWorkspace
    let showsTitles: Bool
    let apply: (EditDirection) -> Void

    var body: some View {
        item(.undo, id: "undo", symbol: "arrow.uturn.backward", canApply: composite.canUndo, title: composite.undoTitle)
        item(.redo, id: "redo", symbol: "arrow.uturn.forward", canApply: composite.canRedo, title: composite.redoTitle)
    }

    private func item(_ direction: EditDirection, id: String, symbol: String, canApply: Bool, title: String?) -> some View {
        let tooltip = canApply ? (title ?? "\(direction.title) Composite Change") : direction.title
        let detail = canApply
            ? "\(title ?? "\(direction.title) Composite Change")."
            : "No Composite change to \(direction.title.lowercased())."
        return StatusItem(id: id, symbol: symbol, title: direction.title, showsTitle: showsTitles,
                          active: canApply, enabled: canApply, tooltip: tooltip, detail: detail,
                          shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
    }
}

private struct RecordCaptureHistoryUndoRedoStatusItems: View {
    @ObservedObject var record: RecordWorkspace
    let showsTitles: Bool
    let apply: (EditDirection) -> Void

    var body: some View {
        item(.undo, id: "undo", symbol: "arrow.uturn.backward", canApply: record.canUndoLayout, title: record.undoLayoutTitle)
        item(.redo, id: "redo", symbol: "arrow.uturn.forward", canApply: record.canRedoLayout, title: record.redoLayoutTitle)
    }

    private func item(_ direction: EditDirection, id: String, symbol: String, canApply: Bool, title: String?) -> some View {
        let tooltip = canApply ? (title ?? "\(direction.title) Layout Change") : direction.title
        let detail = canApply
            ? "\(title ?? "\(direction.title) Layout Change")."
            : "No Layout change to \(direction.title.lowercased())."
        return StatusItem(id: id, symbol: symbol, title: direction.title, showsTitle: showsTitles,
                          active: canApply, enabled: canApply, tooltip: tooltip, detail: detail,
                          shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
    }
}
