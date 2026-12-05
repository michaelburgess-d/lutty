import LuttyCore
import SwiftUI

struct HistoryBar: View {
    let history: EditHistory
    let scope: EditScope?
    /// The Unify reel when the tab's Undo and Redo act on it. The arrows then show and change the reel's history,
    /// as the Edit menu and keyboard do there; the history panel still lists the media's edits.
    var reel: UnifyWorkspace? = nil
    /// The Composite project when Record › Composite's Undo and Redo are active.
    var composite: CompositeWorkspace? = nil
    @Binding var showHistory: Bool
    let canReset: Bool
    let reset: () -> Void
    let apply: (EditDirection, EditScope?, UUID?) -> Void

    @StateObject private var navigation = Navigation()

    @MainActor private final class Navigation: ObservableObject {
        @Published var direction = EditDirection.undo
        @Published var scope: EditScope?
        @Published var target: UUID?
    }

    var body: some View {
        VStack(spacing: 6) {
            Button {
                open(.undo)
            } label: {
                RailIcon(symbol: "clock.arrow.circlepath", selected: showHistory)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit History")
            .optionTooltip("Edit History", detail: "Choose all edits, the current tab, or the timeline in the history panel.",
                           placement: .left, action: .showHistory)
            Button(action: reset) {
                RailIcon(symbol: "arrow.counterclockwise", dimmed: !canReset)
            }
            .buttonStyle(.plain)
            .disabled(!canReset)
            .accessibilityLabel("Reset Edits")
            .optionTooltip("Reset Edits", detail: "Restore the original edit settings. Undo can restore your edits.",
                           placement: .left, action: .resetEdits)
            HStack(spacing: 2) {
                if let reel {
                    ReelHistoryArrows(unify: reel, apply: { apply($0, nil, nil) }, open: open)
                } else if let composite {
                    CompositeHistoryArrows(composite: composite, apply: { apply($0, nil, nil) }, open: open)
                } else {
                    arrow(.undo, icon: "arrow.uturn.backward")
                    arrow(.redo, icon: "arrow.uturn.forward")
                }
            }
        }
        .controlSize(.small)
        .popover(isPresented: $showHistory, arrowEdge: .leading) { historyPanel }
        .onChange(of: scope) { _, current in
            if navigation.scope != current, navigation.scope != .timeline { navigation.scope = nil }
        }
    }

    private func arrow(_ direction: EditDirection, icon: String) -> some View {
        let availability = history.availability(direction)
        let detail = availability.reason ?? availability.entry.map { "\(direction.title) \($0.label). Hold to view history." }
            ?? "Hold to view history."
        return HistoryArrow(direction: direction, icon: icon, canApply: availability.canApply, detail: detail,
                            apply: { apply(direction, nil, nil) }, open: { open(direction) })
    }

    private var historyPanel: some View {
        let choices = history.choices(navigation.direction, scope: navigation.scope)
        let targetIndex = choices.firstIndex { $0.id == navigation.target }
        let count = targetIndex.map { navigation.scope == nil ? $0 + 1 : 1 } ?? 0
        let detail = navigation.target.flatMap { target in
            navigation.scope == nil ? nil : history.availability(navigation.direction, scope: navigation.scope, target: target).reason
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                LuttySegments(title: "History direction", selection: $navigation.direction,
                              choices: [.init(.undo, "Undo"), .init(.redo, "Redo")],
                              symbol: { $0 == .undo ? "arrow.uturn.backward" : "arrow.uturn.forward" })
                LuttyPicker("History scope", selection: $navigation.scope, choices: scopes, showsTitle: false)
            }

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

/// One rail Undo or Redo arrow: a click applies, a hold opens the history panel.
private struct HistoryArrow: View {
    let direction: EditDirection
    let icon: String
    let canApply: Bool
    let detail: String
    let apply: () -> Void
    let open: () -> Void

    var body: some View {
        Button(action: apply) {
            RailIcon(symbol: icon, dimmed: !canApply, compact: true)
        }
        .buttonStyle(.plain)
        .disabled(!canApply)
        .accessibilityLabel(direction.title)
        .overlay {
            EditorClicks(single: { _ in
                if canApply { apply() }
            }, hold: open)
            .accessibilityHidden(true)
        }
        .optionTooltip(direction.title, detail: detail, placement: .left, action: direction == .undo ? .undo : .redo)
    }
}

/// The rail arrows on Unify, following the reel's own history so they match the Edit menu and the keyboard.
private struct ReelHistoryArrows: View {
    @ObservedObject var unify: UnifyWorkspace
    let apply: (EditDirection) -> Void
    let open: (EditDirection) -> Void

    var body: some View {
        arrow(.undo, icon: "arrow.uturn.backward", canApply: unify.canUndo, title: unify.undoTitle)
        arrow(.redo, icon: "arrow.uturn.forward", canApply: unify.canRedo, title: unify.redoTitle)
    }

    private func arrow(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let detail = canApply
            ? "\(title ?? "\(direction.title) Unify Change"). Grade edits are undone on their own tabs. Hold to view edit history."
            : "No Unify change to \(direction.title.lowercased()). Hold to view edit history."
        return HistoryArrow(direction: direction, icon: icon, canApply: canApply, detail: detail,
                            apply: { apply(direction) }, open: { open(direction) })
    }
}

/// The rail arrows in Record › Composite, following the Composite project's own history.
private struct CompositeHistoryArrows: View {
    @ObservedObject var composite: CompositeWorkspace
    let apply: (EditDirection) -> Void
    let open: (EditDirection) -> Void

    var body: some View {
        arrow(.undo, icon: "arrow.uturn.backward", canApply: composite.canUndo, title: composite.undoTitle)
        arrow(.redo, icon: "arrow.uturn.forward", canApply: composite.canRedo, title: composite.redoTitle)
    }

    private func arrow(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let detail = canApply
            ? "\(title ?? "\(direction.title) Composite Change"). Hold to view edit history."
            : "No Composite change to \(direction.title.lowercased()). Hold to view edit history."
        return HistoryArrow(direction: direction, icon: icon, canApply: canApply, detail: detail,
                            apply: { apply(direction) }, open: { open(direction) })
    }
}
