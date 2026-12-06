import LuttyCore
import SwiftUI

/// Edit History status-bar item (plan 58): opens the Edit History popover anchored above the lower-right status bar.
struct HistoryStatusItem: View {
    let history: EditHistory
    let scope: EditScope?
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
        @Published var scope: EditScope?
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
            if navigation.scope != current, navigation.scope != .timeline { navigation.scope = nil }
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
            parts.append("Undo \(entry.label)\(undoKey)")
        } else {
            parts.append("Undo\(undoKey)")
        }
        if let entry = redo.entry {
            parts.append("Redo \(entry.label)\(redoKey)")
        } else {
            parts.append("Redo\(redoKey)")
        }
        return parts.joined(separator: " · ") + ". Click to browse edit history."
    }

    private var historyPanel: some View {
        let choices = history.choices(navigation.direction, scope: navigation.scope)
        let targetIndex = choices.firstIndex { $0.id == navigation.target }
        let count = targetIndex.map { navigation.scope == nil ? $0 + 1 : 1 } ?? 0
        let detail = navigation.target.flatMap { target in
            navigation.scope == nil ? nil : history.availability(navigation.direction, scope: navigation.scope, target: target).reason
        }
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
                    quickButton(.undo, icon: "arrow.uturn.backward")
                    quickButton(.redo, icon: "arrow.uturn.forward")
                }
                Spacer(minLength: 4)
                LuttyPicker("History scope", selection: $navigation.scope, choices: scopes, showsTitle: false)
            }
            LuttySegments(title: "History direction", selection: $navigation.direction,
                          choices: [.init(.undo, "Undo"), .init(.redo, "Redo")],
                          symbol: { $0 == .undo ? "arrow.uturn.backward" : "arrow.uturn.forward" })

            if choices.isEmpty {
                Text("No edits to \(navigation.direction.title.lowercased()).")
                    .foregroundStyle(.secondary)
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
                                        Text(entry.label).lineLimit(1)
                                        Text(entrySubtitle(entry))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if navigation.target == entry.id {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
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
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                LuttyIconButton(title: count == 0 ? navigation.direction.title :
                                    "\(navigation.direction.title) \(count) \(count == 1 ? "Edit" : "Edits")",
                                systemImage: navigation.direction == .undo ? "arrow.uturn.backward" : "arrow.uturn.forward",
                                prominent: true) {
                    guard let target = navigation.target else { return }
                    apply(navigation.direction, navigation.scope, target)
                    showHistory = false
                }
                .disabled(count == 0 || detail != nil)
            }
        }
        .padding(12)
        .frame(width: 315)
        .background(LuttyTheme.inspector)
        .onChange(of: navigation.direction) { _, _ in navigation.target = nil }
        .onChange(of: navigation.scope) { _, _ in navigation.target = nil }
    }

    private func quickButton(_ direction: EditDirection, icon: String) -> some View {
        let availability = history.availability(direction)
        let detail = availability.reason ?? availability.entry.map { "\(direction.title) \($0.label)." }
            ?? "No edits to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction, nil, nil)
        }
        .disabled(!availability.canApply)
    }

    private var scopes: [LuttyChoice<EditScope?>] {
        var choices: [LuttyChoice<EditScope?>] = [.init(nil, "All Edits")]
        if let scope { choices.append(.init(scope, scope.title)) }
        if scope != .timeline, history.entries.contains(where: { $0.scope == .timeline }) {
            choices.append(.init(.timeline, "Timeline"))
        }
        return choices
    }

    private func entrySubtitle(_ entry: EditHistoryEntry) -> String {
        let media = entry.media.count == 1 ? entry.media[0].lastPathComponent : "\(entry.media.count) items"
        return entry.scope.title + " · " + media
    }

    private func open(_ direction: EditDirection) {
        navigation.direction = direction
        navigation.scope = nil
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
            : (undo.entry.map { "Undo \($0.label)" } ?? "Undo")
        let undoDetail = hasPendingAutoFrameUndo
            ? "Restore the crop from before the Auto Frame suggestion."
            : (undo.reason ?? undo.entry.map { "Undo \($0.label)." } ?? "No edits to undo.")

        let redo = history.availability(.redo)
        let redoTooltip = redo.entry.map { "Redo \($0.label)" } ?? "Redo"
        let redoDetail = redo.reason ?? redo.entry.map { "Redo \($0.label)." } ?? "No edits to redo."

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
