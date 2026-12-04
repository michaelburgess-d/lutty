import LuttyCore
import SwiftUI

/// What Batch's Apply section commits to the selection. Each choice uses an existing committing path, so every apply
/// is one undo step, is recorded by Automation and has a CLI command.
enum BatchApplyKind: String, CaseIterable {
    /// Enhance Batch (`enhanceBatch`). CLI: `edit enhance --scope selection`.
    case enhance = "Enhance"
    /// Paste or Paste Special from `EditClipboard`. CLI: `edit copy-from PATH --scope selection [--groups]`.
    case copiedEdits = "Copied Edits"
    /// A saved recipe through `applySavedRecipe`. CLI: `edit recipe --recipe-file PATH --scope selection [--groups]`.
    case recipe = "Recipe"
    /// A saved workflow through `runAutomation`. CLI: `automation preview|apply WORKFLOW --saved --scope selection`.
    case workflow = "Workflow"
}

/// Batch's inspector: the selection, edits applied to it, and its export. Apply commits edits with one undo, so the
/// preview and grid show what Export renders; Export adds nothing at export time.
struct BatchPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var clipboard = EditClipboard.shared

    init(workspace: Workspace) {
        self.workspace = workspace
        self.automation = workspace.automation
    }

    var body: some View {
        selectionSection
        Divider()
        applySection
        Divider()
        exportSection
    }

    private var count: Int { workspace.batchSelection.count }

    /// The selection in library order, hidden files included.
    private var targets: [URL] {
        LibrarySelection.ordered(workspace.batchSelection, shown: workspace.visibleMedia, library: workspace.media)
    }

    private func header(_ title: String) -> some View {
        Text(title).font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Selection

    @ViewBuilder private var selectionSection: some View {
        header("Selection")
        let shown = workspace.visibleMedia.count
        let hidden = workspace.hiddenSelectionCount
        Text("\(count) selected · \(shown) shown")
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityIdentifier("lutty.batch.selectionCount")
        if hidden > 0 {
            note("\(hidden) selected \(hidden == 1 ? "file is" : "files are") hidden by filters. "
                 + "Apply and Export include \(hidden == 1 ? "it" : "them").")
        }
        HStack(spacing: 8) {
            LuttyIconButton(title: "Select All", systemImage: "checkmark.circle",
                            detail: "Select every file in the library, including files hidden by filters.") {
                workspace.batchSelection = Set(workspace.media)
            }
            .disabled(workspace.media.isEmpty)
            LuttyIconButton(title: "Select Shown", systemImage: "checklist", detail: "Add every file shown to the selection.",
                            shortcut: .selectVisible, action: workspace.selectShown)
                .disabled(workspace.visibleMedia.isEmpty)
            LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                            detail: "Deselect every file, including files hidden by filters.",
                            shortcut: .clearSelection, action: workspace.clearSelection)
                .disabled(count == 0)
            LuttyIconButton(title: "Make Reel from Selection", systemImage: Page.unify.icon,
                            detail: "Add the selected files to the end of the Unify reel in library order, then open Unify.",
                            action: workspace.makeReelFromSelection)
                .disabled(count == 0)
        }
        currentAsset
        PhotosImportControl(workspace: workspace, selectsImported: true) {
            LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, action: workspace.openFolder)
        }
    }

    /// The file in the preview and whether it is selected, with the same toggle as its check in the grid.
    @ViewBuilder
    private var currentAsset: some View {
        if let current = workspace.selection {
            let member = workspace.batchSelection.contains(current)
            HStack(spacing: 8) {
                Image(systemName: "eye.fill").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.mediaTitle(current)).lineLimit(1).truncationMode(.middle)
                    Text(member ? "Current, selected" : "Current, not selected")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LuttyIconButton(title: member ? "Remove Current" : "Add Current",
                                systemImage: member ? "minus.circle" : "plus.circle",
                                detail: member ? "Deselect the file in the preview." : "Select the file in the preview.") {
                    workspace.toggleSelection(current, extends: false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.batch.current")
        }
    }

    // MARK: Apply

    @ViewBuilder private var applySection: some View {
        header("Apply")
        LuttySegments(title: "What", selection: $workspace.batchApplyKind,
                      choices: BatchApplyKind.allCases.map { .init($0, $0.rawValue) }, symbol: symbol)
            .disabled(workspace.batchEnhance.running || automation.running)
        switch workspace.batchApplyKind {
        case .enhance: enhanceControls
        case .copiedEdits: copiedEditsControls
        case .recipe: RecipeControls(workspace: workspace, batch: true)
        case .workflow: workflowControls
        }
        if !(workspace.batchApplyKind == .enhance && workspace.batchEnhance.running) {
            LuttyIconButton(title: "Apply to \(count)", systemImage: "checkmark.circle", detail: applyDetail,
                            prominent: true, showsTitle: true, action: apply)
                .disabled(applyUnavailableReason != nil)
                .accessibilityIdentifier("lutty.batch.apply")
            if count > 0, let reason = applyUnavailableReason { note(reason) }
        }
        if workspace.batchApplyKind == .workflow { AutomationRunReport(automation: automation) }
    }

    private func symbol(_ kind: BatchApplyKind) -> String {
        switch kind {
        case .enhance: "wand.and.rays"
        case .copiedEdits: "doc.on.clipboard"
        case .recipe: "list.bullet.rectangle"
        case .workflow: "point.3.connected.trianglepath.dotted"
        }
    }

    private var applyDetail: String {
        let what = switch workspace.batchApplyKind {
        case .enhance: "Run the steps ticked in the Enhance menu on"
        case .copiedEdits: "Paste the copied Styles, Picture and Auto edits onto"
        case .recipe: "Apply the recipe's ticked groups to"
        case .workflow: "Apply the workflow's steps to"
        }
        return what + " every selected file, including files hidden by filters. One Undo restores them all."
    }

    /// Why Apply cannot run now, or nil.
    private var applyUnavailableReason: String? {
        guard count > 0 else { return "Select files first." }
        switch workspace.batchApplyKind {
        case .enhance:
            return workspace.batchEnhanceUnavailableReason
        case .copiedEdits:
            if clipboard.applying { return "Wait for the paste to finish." }
            return workspace.canPasteEdits ? nil : "Copy the edits of a photo or clip first."
        case .recipe:
            guard workspace.workflow.batchRecipe != nil else { return "Choose or save a recipe." }
            return workspace.workflow.batchRecipeGroups.isEmpty ? "Tick at least one group." : nil
        case .workflow:
            guard automation.batchWorkflow != nil else { return "Choose a saved workflow." }
            if automation.running { return "Wait for the running workflow to finish." }
            return automation.canEdit ? nil : "Pause recording, or wait for the workflow library to load."
        }
    }

    private func apply() {
        let files = targets
        guard !files.isEmpty, applyUnavailableReason == nil else { return }
        switch workspace.batchApplyKind {
        case .enhance:
            workspace.enhanceBatch()
        case .copiedEdits:
            workspace.pasteEdits(to: Set(files))
        case .recipe:
            guard let recipe = workspace.workflow.batchRecipe else { return }
            let groups = workspace.workflow.batchRecipeGroups
            Task { await workspace.applySavedRecipe(recipe, groups: groups, targets: Set(files)) }
        case .workflow:
            guard let workflow = automation.batchWorkflow else { return }
            workspace.runAutomation(workflow, on: files, purpose: .apply)
        }
    }

    /// Enhance for every selected file, hidden ones included, with the steps ticked in the Enhance bar's menu.
    @ViewBuilder
    private var enhanceControls: some View {
        let state = workspace.batchEnhance
        note("Runs the steps ticked in the Enhance menu on each selected file. Each file is analysed itself.")
        if state.running {
            HStack(spacing: 8) {
                if state.showsProgress {
                    ProgressView(value: Double(state.done), total: Double(max(state.total, 1)))
                        .frame(maxWidth: 120)
                        .accessibilityLabel("Enhancing the selection")
                        .accessibilityValue("\(state.done) of \(state.total)")
                    Text("Enhancing \(min(state.done + 1, state.total)) of \(state.total)…")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                LuttyIconButton(title: "Cancel Enhance", systemImage: "xmark.circle",
                                detail: "Stop Enhance. Nothing is changed until every file has been analysed.",
                                showsTitle: true, action: workspace.cancelBatchEnhance)
                Spacer(minLength: 0)
            }
        }
        if let summary = state.summary, !state.running {
            Text(summary)
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.batch.enhanceSummary")
        }
    }

    /// Copy the current file's edits, then paste them onto the selection. Paste Special chooses the groups.
    @ViewBuilder
    private var copiedEditsControls: some View {
        let _ = clipboard.pasteboardChangeCount
        note(workspace.canPasteEdits || clipboard.applying
             ? "Edits are copied. Apply pastes Styles, Picture and Auto; Paste Special chooses the groups."
             : "Copy the edits of the current file, then apply them to the selection.")
        HStack(spacing: 8) {
            LuttyIconButton(title: "Copy from Current", systemImage: "doc.on.doc",
                            detail: "Copy the edits of the file in the preview.", showsTitle: true) {
                workspace.copyEdits()
            }
            .disabled(workspace.selection == nil)
            LuttyIconButton(title: "Paste Special…", systemImage: "list.bullet.clipboard",
                            detail: "Choose which groups of the copied edits to paste onto the selection.",
                            showsTitle: true) {
                workspace.pasteEditsSpecial(to: Set(targets))
            }
            .disabled(count == 0 || !workspace.canPasteEdits)
        }
    }

    /// The saved workflow to apply, with a dry-run Preview. Workflows' Use in Batch chooses one here.
    @ViewBuilder
    private var workflowControls: some View {
        let workflows = automation.saved.filter { !$0.steps.isEmpty }
        LuttyPicker("Workflow", selection: $automation.batchWorkflowID,
                    choices: [.init(nil, "None")] + workflows.map { .init($0.id, $0.name) })
            .disabled(automation.running)
        if automation.loaded, workflows.isEmpty {
            note("Record and save a workflow on the Workflows page to apply it to the selection.")
        }
        LuttyIconButton(title: "Preview", systemImage: "eye",
                        detail: "Check which selected files the workflow can run on. Nothing is changed.",
                        showsTitle: true) {
            guard let workflow = automation.batchWorkflow else { return }
            workspace.runAutomation(workflow, on: targets, purpose: .preview)
        }
        .disabled(automation.batchWorkflow == nil || count == 0 || automation.running || !automation.canEdit)
    }

    // MARK: Export

    @ViewBuilder private var exportSection: some View {
        header("Export")
        LuttyPicker("Preset", selection: $workspace.batchTarget, choices: ExportTarget.allCases.map { .init($0, $0.title) })
        if workspace.batchTarget == .custom {
            let selected = workspace.batchSelection
            CustomExportControls(settings: $workspace.batchCustomExport,
                                 showsStill: selected.isEmpty || selected.contains(where: GradeEngine.isStill),
                                 showsVideo: selected.isEmpty || selected.contains(where: GradeEngine.isVideo))
        }
        note("Exports each selected file with its edits to export-batch/ alongside the source. "
             + "Apply edits first; nothing is added at export time.")
        HStack(spacing: 8) {
            LuttyIconButton(title: "Export \(count)", systemImage: "square.and.arrow.up", shortcut: .exportBatch,
                            prominent: true, showsTitle: true, action: workspace.exportBatch)
                .disabled(count == 0)
                .accessibilityIdentifier("lutty.batch.export")
            if !workspace.exportJobs.isEmpty {
                LuttyIconButton(title: "Export Queue", systemImage: "list.bullet.clipboard", showsTitle: true) {
                    workspace.page = .export
                }
            }
        }
    }
}
