import LuttyCore
import SwiftUI
import LuttyProject

/// Which edits the History popover lists (plan 65 UX-009). Current File is the default, so the next Undo is read
/// against the file on screen; All Edits and the per-tab scopes stay one click away in the same picker. The
/// choice is remembered for the session in the popover's navigation state — it is view state, not a setting.
private enum HistoryScopeSelection: Hashable {
    case currentFile, allEdits, scope(EditScope)
}

/// Which history stack the History popover shows inside a composition project (`.reel` or `.composite`; Plan 103.4).
private enum HistoryPopoverDomain: Hashable {
    case project
    case currentClip
}

/// Edit History status-bar item (plan 58, plan 103.4): opens the Edit History popover anchored above the lower-right status bar.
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
    /// The project's collections when Media › Collections' Undo and Redo are active.
    var collections: CollectionsController? = nil
    /// The project's clip sequences when Media › Clip Sequence's Undo and Redo are active.
    var clips: ClipSequenceController? = nil
    @Binding var showHistory: Bool
    let apply: (EditDirection, EditScope?, UUID?) -> Void

    @EnvironmentObject private var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var navigation = Navigation()

    @MainActor private final class Navigation: ObservableObject {
        @Published var direction = EditDirection.undo
        /// Active domain inside `.reel` and `.composite` projects (`Project (Reel|Composite)` vs `Current Clip`).
        @Published var domain = HistoryPopoverDomain.currentClip
        /// Defaults to Current File (UX-009) and is not reset on open, so the scope picked last time is the scope
        /// seen next time, for as long as this session's status item lives.
        @Published var scopeSelection = HistoryScopeSelection.currentFile
        @Published var target: UUID?
    }

    private var activeProjectKind: ProjectKind? {
        workspace.activeProject?.kind
    }

    private var showsCompositionDomainSwitcher: Bool {
        activeProjectKind == .reel || activeProjectKind == .composite
    }

    private var defaultDomainForActiveTab: HistoryPopoverDomain {
        switch activeProjectKind {
        case .reel:
            return (reel != nil || workspace.historyDocument == .reel) ? .project : .currentClip
        case .composite:
            return (composite != nil || workspace.historyDocument == .composite) ? .project : .currentClip
        case .mediaEdit, .stream, nil:
            return .currentClip
        }
    }

    var body: some View {
        Group {
            if let reel {
                ReelHistoryTrigger(unify: reel, workspace: workspace, showHistory: showHistory, toggle: toggle)
            } else if let composite {
                CompositeHistoryTrigger(composite: composite, workspace: workspace, showHistory: showHistory, toggle: toggle)
            } else if let recordCapture {
                RecordCaptureHistoryTrigger(record: recordCapture, workspace: workspace, showHistory: showHistory, toggle: toggle)
            } else if let workflowGraph {
                WorkflowGraphHistoryTrigger(automation: workflowGraph, workspace: workspace, showHistory: showHistory, toggle: toggle)
            } else if let collections {
                CollectionsHistoryTrigger(collections: collections, workspace: workspace, showHistory: showHistory, toggle: toggle)
            } else if let clips {
                ClipsHistoryTrigger(clips: clips, workspace: workspace, showHistory: showHistory, toggle: toggle)
            } else {
                StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                           active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                           tooltip: "History", detail: editTooltipDetail,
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
        .onChange(of: workspace.historyDocument) { _, _ in
            navigation.domain = defaultDomainForActiveTab
        }
        .onChange(of: activeProjectKind) { _, _ in
            navigation.domain = defaultDomainForActiveTab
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
            parts.append("\(workspace.formattedEditHistoryTitle(for: .undo, entry: entry))\(undoKey)")
        } else {
            parts.append("Undo\(undoKey)")
        }
        if let entry = redo.entry {
            parts.append("\(workspace.formattedEditHistoryTitle(for: .redo, entry: entry))\(redoKey)")
        } else {
            parts.append("Redo\(redoKey)")
        }
        let browseHint: String = switch activeProjectKind {
        case .reel: "Click to browse Reel and source media history."
        case .composite: "Click to browse Composite and source media history."
        case .mediaEdit, .stream, nil: "Click to browse edit history."
        }
        return parts.joined(separator: " · ") + ". \(browseHint)"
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
        VStack(alignment: .leading, spacing: 10) {
            if showsCompositionDomainSwitcher {
                compositionDomainSwitcher
            }

            if showsCompositionDomainSwitcher, navigation.domain == .project {
                if activeProjectKind == .reel {
                    ReelDomainHistoryView(unify: workspace.unify, workspace: workspace)
                } else {
                    CompositeDomainHistoryView(composite: workspace.record.composite, workspace: workspace)
                }
            } else {
                if let currentMedia {
                    SnapshotsSection(workspace: workspace, file: currentMedia)
                    LuttyDivider()
                }
                clipEditHistoryContent
            }
        }
        .padding(12)
        .frame(width: 315)
        .background(LuttyTheme.inspector)
        .onChange(of: navigation.direction) { _, _ in navigation.target = nil }
        .onChange(of: navigation.scopeSelection) { _, _ in navigation.target = nil }
        // The popover can also be presented without `open(_:)` (the Edit menu's Edit History), so the active
        // domain and impossible scope are synced here too, not only in `open(_:)`.
        .onAppear {
            navigation.domain = defaultDomainForActiveTab
            if navigation.scopeSelection == .currentFile, currentMedia == nil {
                navigation.scopeSelection = .allEdits
            }
        }
    }

    @ViewBuilder private var compositionDomainSwitcher: some View {
        let projectLabel = activeProjectKind == .reel ? "Project (Reel)" : "Project (Composite)"
        let isReel = activeProjectKind == .reel
        LuttySegments(
            title: "History Domain",
            selection: $navigation.domain,
            choices: [
                .init(.project, projectLabel),
                .init(.currentClip, "Source Media"),
            ],
            showsTitle: true,
            detail: { choice in
                switch choice {
                case .project:
                    isReel
                        ? "View and undo or redo Reel order, style and option changes."
                        : "View and undo or redo Composite scene, layout, audio and output changes."
                case .currentClip:
                    "View and undo or redo colour, picture, audio, text and timeline edits on source media."
                }
            }
        )
        .accessibilityIdentifier("lutty.history.domainSwitcher")
    }

    @ViewBuilder private var clipEditHistoryContent: some View {
        let choices: [EditHistoryEntry] = {
            let base = history.choices(navigation.direction, scope: pickedEditScope)
            if navigation.scopeSelection == .currentFile, let currentMedia {
                return base.filter { $0.media.contains(currentMedia) }
            }
            return base
        }()
        let targetEntry = choices.first { $0.id == navigation.target }
        let targetIndex = choices.firstIndex { $0.id == navigation.target }
        let count = targetIndex.map { navigation.scopeSelection == .allEdits ? $0 + 1 : 1 } ?? 0
        let stepScope = applyScope(for: targetEntry)
        let detail = navigation.target.flatMap { target in
            stepScope.flatMap { history.availability(navigation.direction, scope: $0, target: target).reason }
        }
        let oppositeDirection: EditDirection = navigation.direction == .undo ? .redo : .undo
        let oppositeChoices: [EditHistoryEntry] = {
            let base = history.choices(oppositeDirection, scope: pickedEditScope)
            if navigation.scopeSelection == .currentFile, let currentMedia {
                return base.filter { $0.media.contains(currentMedia) }
            }
            return base
        }()
        let hasOpposite = !oppositeChoices.isEmpty

        HStack(spacing: 6) {
            if !showsCompositionDomainSwitcher, let reel {
                ReelHistoryQuickButtons(unify: reel, workspace: workspace) { apply($0, nil, nil) }
            } else if !showsCompositionDomainSwitcher, let composite {
                CompositeHistoryQuickButtons(composite: composite, workspace: workspace) { apply($0, nil, nil) }
            } else if let recordCapture {
                RecordCaptureHistoryQuickButtons(record: recordCapture, workspace: workspace) { apply($0, nil, nil) }
            } else if let workflowGraph {
                WorkflowGraphHistoryQuickButtons(automation: workflowGraph, workspace: workspace) { apply($0, nil, nil) }
            } else if let collections {
                CollectionsHistoryQuickButtons(collections: collections, workspace: workspace) { apply($0, nil, nil) }
            } else if let clips {
                ClipsHistoryQuickButtons(clips: clips, workspace: workspace) { apply($0, nil, nil) }
            } else {
                Text("History")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
            }
            if hasOpposite {
                Button("Show \(oppositeDirection.title)") {
                    navigation.direction = oppositeDirection
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .fixedSize()
                .accessibilityLabel("Show \(oppositeDirection.title)")
                .accessibilityIdentifier("lutty.history.switchDirection")
                .optionTooltip("Show \(oppositeDirection.title)", detail: "Browse edits available to \(oppositeDirection.title.lowercased()).")
            }
            Spacer(minLength: 4)
            LuttyPicker("History scope", selection: $navigation.scopeSelection, choices: scopes, showsTitle: false)
                .accessibilityIdentifier("lutty.history.scopePicker")
        }

        // Name the file and tab the next step acts on (UX-009) — under All Edits it is often a file that is
        // not on screen. When another single-domain quick header is active (Record Capture or Workflow Graph),
        // those buttons already name their own next step, so this media-edits header stays out of their way.
        let showsQuickButtonsHeader = (!showsCompositionDomainSwitcher && (reel != nil || composite != nil))
            || recordCapture != nil
            || workflowGraph != nil
            || collections != nil
            || clips != nil
        if !showsQuickButtonsHeader,
           let next = history.availability(navigation.direction).entry {
            Text(workspace.formattedEditHistoryNextHeader(for: navigation.direction, entry: next))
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
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(LuttyTheme.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(5)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(entry.label), \(entrySubtitle(entry))")
                        .accessibilityIdentifier("lutty.history.entry.\(entry.id.uuidString)")
                        .accessibilityAddTraits(navigation.target == entry.id ? .isSelected : [])
                        .optionTooltip(entry.label, detail: "Select to \(navigation.direction.title.lowercased()) \(entrySubtitle(entry)).")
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
                            detail: detail ?? (navigation.direction == .undo
                                ? "Undo edits back to the selected point in history."
                                : "Redo edits forward to the selected point in history."),
                            prominent: true,
                            showsTitle: true) {
                guard let target = navigation.target else { return }
                apply(navigation.direction, stepScope, target)
                showHistory = false
            }
            .disabled(count == 0 || detail != nil)
            .accessibilityIdentifier("lutty.history.applyEdits")
        }
    }

    private var scopes: [LuttyChoice<HistoryScopeSelection>] {
        var choices: [LuttyChoice<HistoryScopeSelection>] = []
        if currentMedia != nil { choices.append(.init(.currentFile, "Current File")) }
        choices.append(.init(.allEdits, "All Edits"))
        if let scope { choices.append(.init(.scope(scope), scope.title)) }
        if scope != .timeline, history.entries.contains(where: { $0.scope == .timeline }) {
            choices.append(.init(.scope(.timeline), EditScope.timeline.title))
        }
        return choices
    }

    private func entrySubtitle(_ entry: EditHistoryEntry) -> String {
        let entry = entry.showing(workspace.picturePairs.shown)
        var parts = [entry.scope.title]
        if entry.media.count == 1 {
            parts.append(entry.media[0].lastPathComponent)
        } else if entry.media.count > 1 {
            parts.append("\(entry.media.count) items")
        }
        // The second line quotes the step's before → after where the recorded payload provides one (UX-009);
        // `EditHistory.valueDetail` says which entries that covers and why the rest stay unquoted.
        if let value = history.valueDetail(for: entry.id) { parts.append(value) }
        return parts.joined(separator: " · ")
    }

    private func open(_ direction: EditDirection) {
        navigation.direction = direction
        navigation.domain = defaultDomainForActiveTab
        // The scope is remembered (UX-009); only an impossible one falls back: Current File with no file open.
        if navigation.scopeSelection == .currentFile, currentMedia == nil {
            navigation.scopeSelection = .allEdits
        }
        navigation.target = nil
        showHistory = true
    }
}

/// Composition-domain history view inside the History popover for `.reel` projects (Plan 103.4, `HCI-B18`).
private struct ReelDomainHistoryView: View {
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var workspace: Workspace

    var body: some View {
        let undoTitle = workspace.formattedDomainHistoryTitle(for: .undo, document: .reel, rawTitle: unify.undoTitle)
        let redoTitle = workspace.formattedDomainHistoryTitle(for: .redo, document: .reel, rawTitle: unify.redoTitle)
        let labels = unify.undoLabels
        let redoLabel = unify.canRedo
            ? (unify.redoTitle.map { Workspace.strippingHistoryPrefix($0, direction: .redo) } ?? "Reel Change")
            : nil

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Text("History")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: "Undo",
                    systemImage: "arrow.uturn.backward",
                    detail: unify.canUndo ? "\(undoTitle)." : "No Reel change to undo.",
                    shortcut: .undo,
                    prominent: unify.canUndo,
                    showsTitle: true
                ) {
                    workspace.performHistory(.undo, document: .reel)
                }
                .disabled(!unify.canUndo)
                .accessibilityIdentifier("lutty.history.reel.undo")

                LuttyIconButton(
                    title: "Redo",
                    systemImage: "arrow.uturn.forward",
                    detail: unify.canRedo ? "\(redoTitle)." : "No Reel change to redo.",
                    shortcut: .redo,
                    showsTitle: true
                ) {
                    workspace.performHistory(.redo, document: .reel)
                }
                .disabled(!unify.canRedo)
                .accessibilityIdentifier("lutty.history.reel.redo")
            }

            if labels.isEmpty && redoLabel == nil {
                Text("No Reel changes yet.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 102)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if let redoLabel {
                            Button {
                                workspace.performReelHistory(.redo, steps: 1)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.uturn.forward")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(redoLabel)
                                            .font(LuttyTheme.secondaryFont.weight(.medium))
                                            .foregroundStyle(LuttyTheme.primary)
                                            .lineLimit(1)
                                        Text("Reel · Next Redo")
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(LuttyTheme.rowSpacing)
                                .frame(minHeight: 24)
                                .background {
                                    LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Redo Reel: \(redoLabel)")
                            .accessibilityIdentifier("lutty.history.reel.redoEntry.0")
                            .optionTooltip("Redo \(redoLabel)", detail: "Click to redo this Reel change.")
                        }

                        ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                            let stepCount = index + 1
                            let subtitle = index == 0
                                ? "Reel · Next Undo"
                                : "Reel · Undo \(stepCount) steps"
                            let detail = index == 0
                                ? "Click to undo \(label)."
                                : "Click to undo \(stepCount) Reel changes back through \(label)."
                            Button {
                                workspace.performReelHistory(.undo, steps: stepCount)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(index == 0 ? LuttyTheme.accent : LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(label)
                                            .font(LuttyTheme.secondaryFont.weight(index == 0 ? .semibold : .regular))
                                            .foregroundStyle(LuttyTheme.primary)
                                            .lineLimit(1)
                                        Text(subtitle)
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(LuttyTheme.rowSpacing)
                                .frame(minHeight: 24)
                                .background {
                                    LuttyTheme.optionSurface(selected: index == 0, cornerRadius: LuttyTheme.fieldCornerRadius)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(label), \(subtitle)")
                            .accessibilityIdentifier("lutty.history.reel.undoEntry.\(index)")
                            .optionTooltip("Undo \(label)", detail: detail)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            Text("Source media edits are listed under Source Media.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }
}

/// Composition-domain history view inside the History popover for `.composite` projects (Plan 103.4, `HCI-B18`).
private struct CompositeDomainHistoryView: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var workspace: Workspace

    var body: some View {
        let undoTitle = workspace.formattedDomainHistoryTitle(for: .undo, document: .composite, rawTitle: composite.undoTitle)
        let redoTitle = workspace.formattedDomainHistoryTitle(for: .redo, document: .composite, rawTitle: composite.redoTitle)
        let undoLabels = composite.undoLabels
        let redoLabels = composite.redoLabels

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Text("History")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: "Undo",
                    systemImage: "arrow.uturn.backward",
                    detail: composite.canUndo ? "\(undoTitle)." : "No Composite change to undo.",
                    shortcut: .undo,
                    prominent: composite.canUndo,
                    showsTitle: true
                ) {
                    workspace.performHistory(.undo, document: .composite)
                }
                .disabled(!composite.canUndo)
                .accessibilityIdentifier("lutty.history.composite.undo")

                LuttyIconButton(
                    title: "Redo",
                    systemImage: "arrow.uturn.forward",
                    detail: composite.canRedo ? "\(redoTitle)." : "No Composite change to redo.",
                    shortcut: .redo,
                    showsTitle: true
                ) {
                    workspace.performHistory(.redo, document: .composite)
                }
                .disabled(!composite.canRedo)
                .accessibilityIdentifier("lutty.history.composite.redo")
            }

            if undoLabels.isEmpty && redoLabels.isEmpty {
                Text("No Composite changes yet.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 102)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(redoLabels.enumerated()), id: \.offset) { index, label in
                            let stepCount = index + 1
                            let subtitle = index == 0
                                ? "Composite · Next Redo"
                                : "Composite · Redo \(stepCount) steps"
                            let detail = index == 0
                                ? "Click to redo \(label)."
                                : "Click to redo \(stepCount) Composite changes forward through \(label)."
                            Button {
                                workspace.performCompositeHistory(.redo, steps: stepCount)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.uturn.forward")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(label)
                                            .font(LuttyTheme.secondaryFont.weight(index == 0 ? .medium : .regular))
                                            .foregroundStyle(LuttyTheme.primary)
                                            .lineLimit(1)
                                        Text(subtitle)
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(LuttyTheme.rowSpacing)
                                .frame(minHeight: 24)
                                .background {
                                    LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Redo Composite: \(label), \(subtitle)")
                            .accessibilityIdentifier("lutty.history.composite.redoEntry.\(index)")
                            .optionTooltip("Redo \(label)", detail: detail)
                        }

                        ForEach(Array(undoLabels.enumerated()), id: \.offset) { index, label in
                            let stepCount = index + 1
                            let subtitle = index == 0
                                ? "Composite · Next Undo"
                                : "Composite · Undo \(stepCount) steps"
                            let detail = index == 0
                                ? "Click to undo \(label)."
                                : "Click to undo \(stepCount) Composite changes back through \(label)."
                            Button {
                                workspace.performCompositeHistory(.undo, steps: stepCount)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(index == 0 ? LuttyTheme.accent : LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(label)
                                            .font(LuttyTheme.secondaryFont.weight(index == 0 ? .semibold : .regular))
                                            .foregroundStyle(LuttyTheme.primary)
                                            .lineLimit(1)
                                        Text(subtitle)
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(LuttyTheme.rowSpacing)
                                .frame(minHeight: 24)
                                .background {
                                    LuttyTheme.optionSurface(selected: index == 0, cornerRadius: LuttyTheme.fieldCornerRadius)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(label), \(subtitle)")
                            .accessibilityIdentifier("lutty.history.composite.undoEntry.\(index)")
                            .optionTooltip("Undo \(label)", detail: detail)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            Text("Source media edits are listed under Source Media.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }
}

/// Observes `UnifyWorkspace` when the active tab uses reel history so the status bar's History tooltip stays live.
private struct ReelHistoryTrigger: View {
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = unify.canUndo
            ? "\(workspace.formattedDomainHistoryTitle(for: .undo, document: .reel, rawTitle: unify.undoTitle))\(undoKey)"
            : "Undo\(undoKey)"
        let redo = unify.canRedo
            ? "\(workspace.formattedDomainHistoryTitle(for: .redo, document: .reel, rawTitle: unify.redoTitle))\(redoKey)"
            : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse Reel and source media history."
    }
}

/// Quick Undo/Redo buttons inside the History popover while on Unify, following the reel's own history.
private struct ReelHistoryQuickButtons: View {
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var workspace: Workspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: unify.canUndo, title: unify.undoTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: unify.canRedo, title: unify.redoTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let formatted = workspace.formattedDomainHistoryTitle(for: direction, document: .reel, rawTitle: title)
        let detail = canApply
            ? "\(formatted). Grade edits are undone on their own tabs."
            : "No Reel change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
        .accessibilityIdentifier("lutty.history.quickReel.\(direction.title.lowercased())")
    }
}

/// Observes `CompositeWorkspace` when Record › Composite uses its own history so the status bar's History
/// tooltip stays live.
private struct CompositeHistoryTrigger: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = composite.canUndo
            ? "\(workspace.formattedDomainHistoryTitle(for: .undo, document: .composite, rawTitle: composite.undoTitle))\(undoKey)"
            : "Undo\(undoKey)"
        let redo = composite.canRedo
            ? "\(workspace.formattedDomainHistoryTitle(for: .redo, document: .composite, rawTitle: composite.redoTitle))\(redoKey)"
            : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse Composite and source media history."
    }
}

/// Quick Undo/Redo buttons inside the History popover in Record › Composite, following the Composite project's
/// own history.
private struct CompositeHistoryQuickButtons: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var workspace: Workspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: composite.canUndo, title: composite.undoTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: composite.canRedo, title: composite.redoTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let formatted = workspace.formattedDomainHistoryTitle(for: direction, document: .composite, rawTitle: title)
        let detail = canApply
            ? "\(formatted)."
            : "No Composite change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
        .accessibilityIdentifier("lutty.history.quickComposite.\(direction.title.lowercased())")
    }
}

/// Observes `RecordWorkspace` when Record › Capture (or Live Stream) uses Layout Studio history so
/// the status bar's History tooltip stays live.
private struct RecordCaptureHistoryTrigger: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = record.canUndoLayout
            ? "\(workspace.formattedDomainHistoryTitle(for: .undo, document: .recordCapture, rawTitle: record.undoLayoutTitle))\(undoKey)"
            : "Undo\(undoKey)"
        let redo = record.canRedoLayout
            ? "\(workspace.formattedDomainHistoryTitle(for: .redo, document: .recordCapture, rawTitle: record.redoLayoutTitle))\(redoKey)"
            : "Redo\(redoKey)"
        let browseSuffix = workspace.activeProject?.kind == .stream
            ? "Click to browse layout history."
            : "Click to browse media edit history."
        return "\(undo) · \(redo). \(browseSuffix)"
    }
}

/// Quick Undo/Redo buttons inside the History popover in Record › Capture / Live Stream, following the Layout
/// Studio's own history.
private struct RecordCaptureHistoryQuickButtons: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var workspace: Workspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: record.canUndoLayout, title: record.undoLayoutTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: record.canRedoLayout, title: record.redoLayoutTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let formatted = workspace.formattedDomainHistoryTitle(for: direction, document: .recordCapture, rawTitle: title)
        let domainName = workspace.activeProject?.kind == .stream ? "Stream Layout" : "Capture Layout"
        let detail = canApply
            ? "\(formatted)."
            : "No \(domainName) change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
        .accessibilityIdentifier("lutty.history.quickRecord.\(direction.title.lowercased())")
    }
}

/// Observes `AutomationWorkspace` when Workflows › Graph uses its own history so the status bar's History
/// tooltip stays live.
private struct WorkflowGraphHistoryTrigger: View {
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = automation.canUndoGraph
            ? "\(workspace.formattedDomainHistoryTitle(for: .undo, document: .workflowGraph, rawTitle: automation.undoGraphTitle))\(undoKey)"
            : "Undo\(undoKey)"
        let redo = automation.canRedoGraph
            ? "\(workspace.formattedDomainHistoryTitle(for: .redo, document: .workflowGraph, rawTitle: automation.redoGraphTitle))\(redoKey)"
            : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover in Workflows › Graph, following the graph's own undo stack.
private struct WorkflowGraphHistoryQuickButtons: View {
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject var workspace: Workspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: automation.canUndoGraph, title: automation.undoGraphTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: automation.canRedoGraph, title: automation.redoGraphTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let formatted = workspace.formattedDomainHistoryTitle(for: direction, document: .workflowGraph, rawTitle: title)
        let detail = canApply
            ? "\(formatted)."
            : "No graph change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
        .accessibilityIdentifier("lutty.history.quickGraph.\(direction.title.lowercased())")
    }
}

/// Observes `CollectionsController` when Media › Collections uses its own undo history.
private struct CollectionsHistoryTrigger: View {
    @ObservedObject var collections: CollectionsController
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = collections.canUndo
            ? "\(workspace.formattedDomainHistoryTitle(for: .undo, document: .collections, rawTitle: collections.undoTitle))\(undoKey)"
            : "Undo\(undoKey)"
        let redo = collections.canRedo
            ? "\(workspace.formattedDomainHistoryTitle(for: .redo, document: .collections, rawTitle: collections.redoTitle))\(redoKey)"
            : "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover while on Collections.
private struct CollectionsHistoryQuickButtons: View {
    @ObservedObject var collections: CollectionsController
    @ObservedObject var workspace: Workspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: collections.canUndo, title: collections.undoTitle)
        button(.redo, icon: "arrow.uturn.forward", canApply: collections.canRedo, title: collections.redoTitle)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool, title: String?) -> some View {
        let formatted = workspace.formattedDomainHistoryTitle(for: direction, document: .collections, rawTitle: title)
        let detail = canApply
            ? "\(formatted)."
            : "No collection change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
        .accessibilityIdentifier("lutty.history.quickCollections.\(direction.title.lowercased())")
    }
}

/// Observes `ClipSequenceController` when Media › Clip Sequence uses its own undo history.
private struct ClipsHistoryTrigger: View {
    @ObservedObject var clips: ClipSequenceController
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    let showHistory: Bool
    let toggle: () -> Void

    var body: some View {
        StatusItem(id: "history", symbol: "clock.arrow.circlepath", title: "History",
                   active: true, symbolTint: showHistory ? LuttyTheme.accent : nil,
                   tooltip: "History", detail: detail, shortcut: .showHistory, action: toggle)
    }

    private var detail: String {
        let undoKey = HistoryStatusItem.shortcutHint(for: .undo, shortcuts: settings.shortcuts)
        let redoKey = HistoryStatusItem.shortcutHint(for: .redo, shortcuts: settings.shortcuts)
        let undo = workspace.formattedClipsHistoryTitle(for: .undo).map { "\($0)\(undoKey)" } ?? "Undo\(undoKey)"
        let redo = workspace.formattedClipsHistoryTitle(for: .redo).map { "\($0)\(redoKey)" } ?? "Redo\(redoKey)"
        return "\(undo) · \(redo). Click to browse media edit history."
    }
}

/// Quick Undo/Redo buttons inside the History popover while on Clip Sequence.
private struct ClipsHistoryQuickButtons: View {
    @ObservedObject var clips: ClipSequenceController
    @ObservedObject var workspace: Workspace
    let apply: (EditDirection) -> Void

    var body: some View {
        button(.undo, icon: "arrow.uturn.backward", canApply: clips.canUndo)
        button(.redo, icon: "arrow.uturn.forward", canApply: clips.canRedo)
    }

    private func button(_ direction: EditDirection, icon: String, canApply: Bool) -> some View {
        let formatted = workspace.formattedClipsHistoryTitle(for: direction)
        let detail = formatted.map { "\($0)." } ?? "No clip sequence change to \(direction.title.lowercased())."
        return LuttyIconButton(title: direction.title, systemImage: icon, detail: detail,
                               shortcut: direction == .undo ? .undo : .redo) {
            apply(direction)
        }
        .disabled(!canApply)
        .accessibilityIdentifier("lutty.history.quickClips.\(direction.title.lowercased())")
    }
}
