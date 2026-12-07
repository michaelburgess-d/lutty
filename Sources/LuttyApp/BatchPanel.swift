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
    /// Match Colour (Shot Match) or Audio (Match Audio) across target files (Plan 116).
    case match = "Match"
    /// Legacy case retained temporarily during Wave 2 split; removed in Wave 3.
    case workflow = "Workflow"

    static let visibleCases: [BatchApplyKind] = [.enhance, .copiedEdits, .recipe, .match]

    var tooltipDetail: String {
        switch self {
        case .enhance: "Enhance — auto-correct each file on its own."
        case .copiedEdits: "Copied Edits — paste the edits you copied from one file."
        case .recipe: "Recipe — apply a saved edit snapshot."
        case .match: "Match — match colour (Shot Match) or audio levels across target files."
        case .workflow: "Workflow — run recorded steps."
        }
    }
}

/// Shared Apply availability and target-resolution logic used by both the pinned `BatchPrimaryActionHeader`
/// and `BatchPanel.applySection`.
@MainActor
private enum BatchApplyHelper {
    static func targets(in workspace: Workspace) -> [URL] {
        LibrarySelection.ordered(workspace.batchSelection, shown: workspace.visibleMedia, library: workspace.media)
    }

    static func availability(
        workspace: Workspace,
        targets: [URL],
        clipboard: EditClipboard,
        session: BatchApplySessionStore
    ) -> ActionAvailability {
        let count = workspace.batchSelection.count
        let summary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        let kindReason: String? = switch workspace.batchApplyKind {
        case .enhance:
            workspace.batchEnhanceUnavailableReason
        case .copiedEdits:
            (clipboard.applying || session.running)
                ? "Wait for the paste to finish."
                : (workspace.canPasteEdits ? nil : "Copy a file’s edits first.")
        case .recipe:
            workspace.workflow.batchRecipe == nil
                ? "Choose a recipe, or save one from the current file."
                : (workspace.workflow.batchRecipeGroups.isEmpty ? "Tick at least one group." : nil)
        case .match:
            nil
        case .workflow:
            workspace.automation.batchWorkflow == nil
                ? "Choose a saved workflow."
                : (workspace.automation.running
                    ? "Wait for the running workflow to finish."
                    : (workspace.automation.canEdit ? nil : "Pause recording, or wait for the workflow library to load."))
        }
        let noEligibleReason: String = switch workspace.batchApplyKind {
        case .copiedEdits: "Select another file besides the copy source to paste onto."
        case .enhance: "No selected files have Enhance steps enabled in Settings."
        case .recipe: "No selected files are compatible with the ticked recipe groups."
        case .match: "Select files to match."
        case .workflow: "No selected files are compatible with this workflow."
        }
        return .firstBlocker([
            .when(count > 0, disabledReason: "Select files first."),
            .from(disabledReason: kindReason),
            .when(summary.eligibleCount > 0, disabledReason: noEligibleReason),
        ])
    }

    static func headerBlocker(
        workspace: Workspace,
        targets: [URL],
        clipboard: EditClipboard,
        session: BatchApplySessionStore
    ) -> (message: String, detail: String, sectionID: String)? {
        guard let reason = availability(workspace: workspace, targets: targets, clipboard: clipboard, session: session).disabledReason else {
            return nil
        }
        if workspace.batchSelection.isEmpty {
            return ("Select files first — Selection", reason, "batch.selection")
        }
        return ("\(reason) — Apply", reason, "batch.apply")
    }

    static func runApply(
        workspace: Workspace,
        targets: [URL],
        clipboard: EditClipboard,
        session: BatchApplySessionStore
    ) {
        guard !targets.isEmpty,
              availability(workspace: workspace, targets: targets, clipboard: clipboard, session: session).disabledReason == nil else {
            return
        }
        workspace.runBatchApply(kind: workspace.batchApplyKind, targets: targets)
    }
}

/// Pinned UXP-2 primary action header for Batch (`UX-096`, `UX-215`, `UX-286`, Plan 103 D-9).
/// Mounted pinned above the inspector scroll view by `WorkspacePane` when `workspace.batchSection == .batch`.
struct BatchPrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var clipboard = EditClipboard.shared
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var session = BatchApplySessionStore.shared

    init(workspace: Workspace, tutorials: GuidedTutorials) {
        self.workspace = workspace
        self.tutorials = tutorials
        _automation = ObservedObject(wrappedValue: workspace.automation)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private func applyConsequenceLine(targets: [URL]) -> String {
        if workspace.batchApplyKind == .workflow,
           let workflow = automation.batchWorkflow,
           let branchSummary = workspace.batchBranchConsequenceSummary(for: workflow) {
            return branchSummary
        }
        let targetSummary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        let eligible = targetSummary.eligibleCount
        let fileWord = eligible == 1 ? "selected file" : "selected files"
        let what: String = switch workspace.batchApplyKind {
        case .enhance: "Enhance"
        case .copiedEdits: "Copied Edits"
        case .recipe: workspace.workflow.batchRecipe.map { "Recipe: \($0.name)" } ?? "Recipe"
        case .match: "Match"
        case .workflow: automation.batchWorkflow.map { "Workflow: \($0.name)" } ?? "Workflow"
        }
        var line = "\(what) on \(eligible) \(fileWord)"
        if let skip = targetSummary.skipSummary {
            line += " (\(skip))"
        }
        return line
    }

    var body: some View {
        let _ = clipboard.pasteboardChangeCount
        let targets = BatchApplyHelper.targets(in: workspace)
        let targetSummary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        let applyModelReport = workspace.batchApplyModelPreflightReport(targets: targets)
        let running = workspace.isAnyBatchApplyRunning
        let applyBlocked = BatchApplyHelper.headerBlocker(
            workspace: workspace,
            targets: targets,
            clipboard: clipboard,
            session: session
        )
        let applySummaryShownInHeader = !running && applyBlocked == nil && applyModelReport.isFullyBlocked
        let applyTitle: String = if let partial = applyModelReport.partialActionTitle(verb: "Apply to") {
            partial
        } else if targetSummary.eligibleCount == 0 {
            "Apply"
        } else {
            "Apply to \(targetSummary.eligibleCount)"
        }

        let applyBlockedReason: PrimaryActionHeader.BlockedReason? = {
            if let blocked = applyBlocked {
                return .init(message: blocked.message, detail: blocked.detail) {
                    workspace.openInspectorSection(blocked.sectionID)
                }
            }
            if applyModelReport.isFullyBlocked, let msg = applyModelReport.headerSummary {
                return .init(
                    message: msg,
                    detail: "Download the required ML model in Settings › Plugins before applying."
                ) {
                    workspace.openInspectorSection("settings.models.available")
                }
            }
            return nil
        }()

        Group {
            if running {
                BatchApplyProgressRow(workspace: workspace)
                    .tutorialTarget(.apply)
            } else {
                PrimaryActionHeader(
                    title: applyTitle,
                    systemImage: "checkmark.circle",
                    consequence: applyConsequenceLine(targets: targets),
                    blockedReason: applyBlockedReason,
                    identifier: "lutty.batch.primaryApply",
                    action: {
                        BatchApplyHelper.runApply(
                            workspace: workspace,
                            targets: targets,
                            clipboard: clipboard,
                            session: session
                        )
                    }
                )
                .banner {
                    if !applyModelReport.isReady {
                        ModelPreflightHeaderBanner(report: applyModelReport, showsSummary: !applySummaryShownInHeader) {
                            workspace.downloadRequiredModels(from: applyModelReport)
                        }
                    }
                }
                .tutorialTarget(.apply)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.batch.primaryAction")
        .task {
            await models.refreshIfNeeded()
        }
    }
}

/// Unified in-place progress + Cancel row for every Batch Apply kind (`UX-286`).
struct BatchApplyProgressRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session = BatchApplySessionStore.shared

    var body: some View {
        let enhance = workspace.batchEnhance
        let done: Int = if enhance.running {
            enhance.done
        } else if session.running {
            session.done
        } else {
            0
        }
        let total: Int = if enhance.running {
            max(enhance.total, 1)
        } else if session.running {
            max(session.total, 1)
        } else {
            max(workspace.batchSelection.count, 1)
        }
        let label = "Applying… \(min(done + 1, total)) of \(total)"
        HStack(spacing: 8) {
            if enhance.running || session.running {
                ProgressView(value: Double(done), total: Double(total))
                    .frame(maxWidth: 110)
                    .accessibilityLabel("Applying edits to selection")
                    .accessibilityValue("\(done) of \(total)")
            } else {
                ProgressView().controlSize(.small)
            }
            Text(label)
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            LuttyIconButton(
                title: "Cancel",
                systemImage: "xmark.circle",
                detail: "Cancel this batch apply. No files will be changed.",
                showsTitle: true,
                action: workspace.cancelActiveBatchApply
            )
            .accessibilityIdentifier("lutty.batch.applyCancel")
        }
    }
}

/// Batch's inspector: the selection, edits applied to it, and its export. Apply commits edits with one undo, so the
/// preview and grid show what Export renders; Export adds nothing at export time.
struct BatchPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var clipboard = EditClipboard.shared
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var versions: MediaVersionsController
    @ObservedObject private var semantic: SemanticSearchController
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var session = BatchApplySessionStore.shared
    @StateObject private var audioMatch = BatchAudioMatchController()

    init(workspace: Workspace) {
        self.workspace = workspace
        self.automation = workspace.automation
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _versions = ObservedObject(wrappedValue: workspace.versions)
        _semantic = ObservedObject(wrappedValue: workspace.semantic)
    }

    // MARK: Section Header Details (`UX-096`)

    private var selectionHeaderDetail: String {
        let shown = workspace.visibleMedia.count
        return "\(count) selected · \(shown) shown"
    }

    private var applyHeaderDetail: String {
        switch workspace.batchApplyKind {
        case .enhance: "Enhance"
        case .copiedEdits: "Copied Edits"
        case .recipe: workspace.workflow.batchRecipe.map { "Recipe: \($0.name)" } ?? "Recipe"
        case .match: "Match"
        case .workflow: automation.batchWorkflow.map { "Workflow: \($0.name)" } ?? "Workflow"
        }
    }

    private var audioHeaderDetail: String {
        let videos = targets.filter(GradeEngine.isVideo).count
        return videos == 0 ? "No videos selected" : "\(videos) selected \(videos == 1 ? "video" : "videos")"
    }

    private var matchHeaderDetail: String {
        if let active = workspace.selection {
            let others = workspace.batchSelection.filter { $0 != active }.count
            if others > 0 {
                return "To \(workspace.mediaTitle(active)) · \(others) \(others == 1 ? "file" : "files")"
            }
            return "Ref: \(workspace.mediaTitle(active))"
        }
        return count == 0 ? "No selection" : "\(count) selected"
    }

    private var exportHeaderDetail: String {
        switch workspace.batchExportMode {
        case .files:
            let mixed = workspace.batchMixedSummary(for: targets)
            return "Photos → \(mixed.photoPresetTitle) · Videos → \(mixed.videoPresetTitle)"
        case .exportSet:
            return (workspace.selectedExportSet ?? workspace.selectedBatchExportSet)?.name ?? "Export Set"
        case .carousel:
            let ordered = workspace.orderedBatchCarouselTargets(from: targets)
            let eligible = CarouselBatchPlan.resolve(
                sources: ordered,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: workspace.batchCarouselOptions
            ).slides.count
            return "Carousel of \(eligible) · \(workspace.batchCarouselOptions.frame.rawValue)"
        }
    }

    var body: some View {
        // The pinned `BatchPrimaryActionHeader` sits directly above the scroll view in `WorkspacePane`.
        LuttyDisclosure("Selection", id: "batch.selection", detail: selectionHeaderDetail, revealed: expects { step in
            if case .select = step { return true }
            return false
        }) { selectionSection }
            .resetAction(title: "Reset Selection & Sorting",
                         detail: "Clear the selection and restore default sorting and grouping.",
                         disabled: !workspace.canResetBatchSelectionSection) {
                workspace.resetBatchSelectionSection()
            }
            .onAppear {
                workspace.batchExportSelectionChanged()
                workspace.validateBatchWorkflowChoice()
            }
            .onChange(of: workspace.selection) { _, _ in
                workspace.batchExportSelectionChanged()
            }
            .onChange(of: automation.saved.count) { _, _ in
                workspace.validateBatchWorkflowChoice()
            }
            .onChange(of: automation.batchWorkflowID) { _, _ in
                workspace.validateBatchWorkflowChoice()
            }
            .task(id: batchExportPreviewTaskKey) {
                if workspace.batchExportPreviewActive {
                    await workspace.refreshBatchExportPreview()
                }
            }
        // A tutorial step on a control inside a section holds that section open.
        LuttyDisclosure("Apply", id: "batch.apply", detail: applyHeaderDetail, revealed: expects { step in
            if case .applyKind = step { return true }
            return step == .apply
        }) { applySection }
            .paletteTarget(.batchApply)
        LuttyDisclosure("Audio", id: "batch.audio", detail: audioHeaderDetail) { audioSection }
            .sheet(isPresented: $audioMatch.isPresented) {
                BatchAudioMatchSheet(workspace: workspace, controller: audioMatch)
            }
        LuttyDisclosure("Match", id: "batch.match", detail: matchHeaderDetail) {
            MatchBatchControls(workspace: workspace)
        }
        LuttyDisclosure("Export", id: "batch.export", detail: exportHeaderDetail, revealed: expects { step in
            if case .batchPreset = step { return true }
            return step == .batchExport
        }) { exportSection }
            .paletteTarget(.batchExport)
    }

    private var batchExportPreviewTaskKey: String {
        guard workspace.batchExportPreviewActive else { return "off" }
        return "\(workspace.selection?.path ?? "")|\(workspace.effectiveBatchPhotoPresetID)|\(workspace.effectiveBatchVideoPresetID)|\(workspace.batchExportMode.rawValue)|\(workspace.exportAspect.rawValue)|\(workspace.exportFill.rawValue)|\(session.batchStillAutoFit8MB)"
    }

    private func expects(_ matches: (TutorialTarget) -> Bool) -> Bool {
        tutorials.expected.map(matches) ?? false
    }

    private var count: Int { workspace.batchSelection.count }

    /// The selection in library order, hidden files included.
    private var targets: [URL] { BatchApplyHelper.targets(in: workspace) }

    // MARK: Selection (`UX-104`)

    @ViewBuilder private var selectionSection: some View {
        let shown = workspace.visibleMedia.count
        let total = workspace.media.count
        let hidden = workspace.hiddenSelectionCount
        let picks = workspace.fileScopeCounts.picked
        let filtered = workspace.activeFiltersIncludeCull

        Text(filtered
             ? "\(count) selected · \(shown) shown of \(total)"
             : "\(count) selected · \(shown) shown")
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityIdentifier("lutty.batch.selectionCount")

        if workspace.media.isEmpty {
            LuttyRowNote("No files are open. Open a folder or import from Photos, then select the files to work on.")
        } else if hidden > 0 {
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyRowNote("\(hidden) selected \(hidden == 1 ? "file is" : "files are") hidden by filters. "
                             + "Apply and Export include \(hidden == 1 ? "it" : "them").")
                Spacer(minLength: 4)
                Button("Clear Filters", action: workspace.clearAllMediaFilters)
                    .buttonStyle(LuttyLinkButtonStyle())
            }
        }

        if count == 0 && workspace.columnRegions.selectorCollapsed {
            LuttyIconButton(
                title: "Show Media",
                systemImage: "photo.on.rectangle",
                detail: "Open the shared media tray to select files for Batch.",
                showsTitle: true
            ) {
                workspace.showLayoutRegion(.selector)
            }
            .accessibilityIdentifier("lutty.batch.showMedia")
        }

        // Primary selection row: Select Shown + Clear + Select… menu (A5-03).
        if let anchor = semantic.similarAnchor {
            HStack(spacing: LuttyTheme.rowSpacing) {
                Image(systemName: "sparkles")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
                Text("Similar to \(anchor.lastPathComponent)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if semantic.isFinding {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Finding similar media")
                }
                Button("Clear") {
                    semantic.clearSimilar()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityIdentifier("lutty.batch.clearSimilar")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.batch.similarNote")
        }

        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            LuttyIconButton(
                title: "Select Shown (\(shown))",
                systemImage: "checklist",
                detail: "Add every currently shown file to the selection.",
                shortcut: .selectVisible,
                showsTitle: true,
                action: workspace.selectShown
            )
            .disabled(workspace.visibleMedia.isEmpty)

            LuttyIconButton(
                title: "Clear",
                systemImage: "xmark",
                detail: "Deselect every file, including files hidden by filters.",
                shortcut: .clearSelection,
                showsTitle: true,
                action: workspace.clearSelection
            )
            .disabled(count == 0)

            LuttyTitleMenu("Select…", detail: "Select all files, picks, current file, or clear filters.") {
                Button("Select All (\(total))") {
                    workspace.batchSelection = Set(workspace.media)
                }
                .disabled(workspace.media.isEmpty || count == total)

                Button("Select Picks (\(picks))", action: workspace.selectPicks)
                    .disabled(picks == 0)
                    .accessibilityIdentifier("lutty.batch.selectPicks")

                if let current = workspace.selection {
                    Button("Select Current File") {
                        workspace.batchSelection = [current]
                    }
                }

                if filtered {
                    Divider()
                    Button("Clear Filters", action: workspace.clearAllMediaFilters)
                }
            }
        }

        currentAsset

        LuttyDisclosure("Arrange & More", id: "batch.selection.arrange", level: .group) {
            MediaSortPicker(workspace: workspace)
            MediaGroupPicker(workspace: workspace)
            MediaVersionsBar(workspace: workspace, versions: versions)
            PhotosImportControl(workspace: workspace, selectsImported: true) {
                LuttyIconButton(
                    title: "Open Folder",
                    systemImage: "folder",
                    detail: "Choose a folder of photos and videos to open in the library.",
                    shortcut: .openFolder,
                    action: workspace.openFolder
                )
                // Triage first: Media in Cull mode scores, stacks and marks the shoot; Select Picks for Batch comes back.
                LuttyIconButton(title: "Cull Folder…", systemImage: "checkmark.rectangle.stack",
                                detail: "Open Media in Cull mode to score shots, group bursts and mark picks with P and X. "
                                    + "Select Picks for Batch brings them back here.",
                                action: workspace.cullFolder)
                    .accessibilityIdentifier("lutty.batch.cullFolder")
            }
            // Project-aware hand-offs to Reel and Talk & Composite.
            let canOpenReel = workspace.activeTabPolicy.isVisible(.unify)
            let canOpenComposite = workspace.activeTabPolicy.isVisible(.composite)
            LuttyIconButton(
                title: workspace.reelSelectionHandoffTitle,
                systemImage: Page.unify.icon,
                detail: count == 0
                    ? "Select files first."
                    : canOpenReel
                        ? "Add the \(count) selected \(count == 1 ? "file" : "files") to the end of this Reel in library order, then open Reel."
                        : "Create a new Reel project from the \(count) selected \(count == 1 ? "file" : "files"), carrying over their saved edits.",
                showsTitle: true
            ) {
                if canOpenReel {
                    workspace.makeReelFromSelection()
                } else {
                    Task { await workspace.spawnProjectFromSelection(kind: .reel) }
                }
            }
            .disabled(count == 0)
            .accessibilityIdentifier("lutty.batch.makeReel")

            LuttyIconButton(
                title: workspace.compositeSelectionHandoffTitle,
                systemImage: "rectangle.3.group",
                detail: count < 2
                    ? "Select 2 or more files to compose together in Talk & Composite."
                    : canOpenComposite
                        ? "Add the \(count) selected files to Composite with smart roles and fit the best starter layout."
                        : "Create a new Talk & Composite project from the \(count) selected files, carrying over their saved edits.",
                showsTitle: true
            ) {
                if canOpenComposite {
                    workspace.composeSelectedInComposite()
                } else {
                    Task { await workspace.spawnProjectFromSelection(kind: .composite) }
                }
            }
            .disabled(count < 2)
            .accessibilityIdentifier("lutty.batch.composeInRecord")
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
                                detail: member ? "Remove the file in the preview from the selection."
                                    : "Add the file in the preview to the selection.") {
                    workspace.toggleSelection(current, extends: false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.batch.current")
        }
    }

    // MARK: Apply (`UX-103`, `UX-286`)

    @ViewBuilder private var applySection: some View {
        // Permanent text labels on all four Apply kinds (`UX-103`, `UXP-11`).
        LuttySegments(
            title: "What",
            selection: Binding(get: { workspace.batchApplyKind }, set: { kind in
                workspace.batchApplyKind = kind
                tutorials.perform(.applyKind(kind))
            }),
            choices: BatchApplyKind.allCases.map { .init($0, $0.rawValue) },
            showsTitle: true,
            detail: { $0.tooltipDetail }
        )
        .disabled(workspace.isAnyBatchApplyRunning)
        .tutorialTarget(expectedTarget { if case .applyKind = $0 { true } else { false } })

        switch workspace.batchApplyKind {
        case .enhance: enhanceControls
        case .copiedEdits: copiedEditsControls
        case .recipe:
            RecipeControls(workspace: workspace, batch: true)
            if let recipe = workspace.workflow.batchRecipe {
                let hasDepthWarning = recipe.hasPointFocusDepth && workspace.workflow.batchRecipeGroups.contains(.picture)
                let hasMaskWarning = recipe.hasClickSmartMasks && workspace.workflow.batchRecipeGroups.contains(.styles)
                let hasObjectWarning = recipe.hasObjectSmartMasks && workspace.workflow.batchRecipeGroups.contains(.styles)
                let warningCount = (hasDepthWarning ? 1 : 0) + (hasMaskWarning ? 1 : 0) + (hasObjectWarning ? 1 : 0)
                if warningCount > 0 {
                    LuttyDisclosure(
                        "Details",
                        id: "batch.apply.details",
                        detail: "\(warningCount) \(warningCount == 1 ? "warning" : "warnings")",
                        level: .group
                    ) {
                        if hasDepthWarning {
                            LuttyRowNote("Depth focus point is specific to source framing; enable Auto-focus foreground to focus each target automatically.")
                            Toggle("Auto-focus foreground per file", isOn: Binding(
                                get: { workspace.workflow.batchAutoFocusDepth },
                                set: { workspace.workflow.batchAutoFocusDepth = $0 }
                            ))
                            .font(LuttyTheme.secondaryFont)
                            .optionTooltip(
                                "Auto-focus Foreground per File",
                                detail: "Automatically place depth focus on each target file's main foreground subject instead of reusing the source focus point."
                            )
                        }
                        if hasMaskWarning {
                            LuttyRowNote("Click mask is specific to source framing; review prompts on target media.")
                        }
                        if hasObjectWarning {
                            LuttyRowNote("Object mask is specific to source framing; tracks are never copied between files.")
                            LuttyPicker(
                                "Object Masks",
                                selection: Binding(
                                    get: { workspace.workflow.batchObjectMaskHandling },
                                    set: { workspace.workflow.batchObjectMaskHandling = $0 }
                                ),
                                choices: BatchObjectMaskHandling.allCases.map { .init($0, $0.title) },
                                showsTitle: true
                            )
                            .optionTooltip(
                                "Object Masks",
                                detail: "Choose how object-masked style layers from this recipe are handled across target files."
                            )
                            if !targets.isEmpty {
                                let noun = targets.count == 1 ? "file" : "files"
                                LuttyRowNote("\(targets.count) \(noun): object mask layers will be \(workspace.workflow.batchObjectMaskHandling.consequenceSummary).")
                            }
                        }
                    }
                }
            }
        case .match: EmptyView()
        case .workflow: workflowControls
        }

        // Single Apply button lives in the pinned header (A5-02); show only a clickable blocker link here if blocked.
        if !workspace.isAnyBatchApplyRunning, let reason = applyAvailability.disabledReason {
            if count == 0 {
                Button(reason) {
                    workspace.openInspectorSection("batch.selection")
                }
                .buttonStyle(LuttyLinkButtonStyle())
            } else {
                LuttyRowNote(reason)
            }
        }

        // Scoped Batch workflow run report (`UX-286` #3).
        if workspace.batchApplyKind == .workflow {
            scopedBatchWorkflowReport
        }
    }

    @ViewBuilder
    private var scopedBatchWorkflowReport: some View {
        let matchesThisWorkflow = session.lastRunWasFromBatch
            && automation.batchWorkflowID != nil
            && session.lastBatchWorkflowRunID == automation.batchWorkflowID
        if matchesThisWorkflow {
            AutomationRunReport(automation: automation)
        } else if !automation.report.isEmpty || automation.message != nil {
            let runName = session.lastBatchWorkflowRunName ?? automation.draft.name
            HStack(spacing: 6) {
                Text("Last run from Workflows: \(runName)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Button("Show") {
                    workspace.openInspectorSection("workflows.lastRun")
                }
                .buttonStyle(LuttyLinkButtonStyle())
            }
        }
    }

    /// The step the tutorial expects when `matches` accepts it, so a control whose step carries a value (a kind or
    /// a preset) is marked with that exact step.
    private func expectedTarget(_ matches: (TutorialTarget) -> Bool) -> TutorialTarget? {
        tutorials.expected.flatMap { matches($0) ? $0 : nil }
    }

    /// Why Apply cannot run now, as one `ActionAvailability` predicate (`UX-010`, `UX-286`).
    private var applyAvailability: ActionAvailability {
        BatchApplyHelper.availability(
            workspace: workspace,
            targets: targets,
            clipboard: clipboard,
            session: session
        )
    }

    /// Enhance live Settings summary (`UX-103` #4, `UX-028`) and last run outcome.
    @ViewBuilder
    private var enhanceControls: some View {
        let state = workspace.batchEnhance
        let stillNames = settings.enhanceStillSteps.map(\.displayTitle)
        let videoNames = settings.enhanceVideoSteps.map(\.displayTitle)
        let willRunSummary: String = {
            let stillText = stillNames.isEmpty ? "Off" : stillNames.joined(separator: " · ")
            let videoText = videoNames.isEmpty ? "Off" : videoNames.joined(separator: " · ")
            if stillText == videoText {
                return "Will run: \(stillText)"
            }
            return "Will run: Photos (\(stillText)) · Videos (\(videoText))"
        }()
        VStack(alignment: .leading, spacing: 4) {
            Text(willRunSummary)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Change in Settings →") {
                workspace.openInspectorSection("settings.editing.enhance")
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .optionTooltip("Enhance Settings", detail: "Choose which corrections Enhance runs on photos and videos.")
        }
        if let summary = state.summary, !state.running {
            LuttyRowNote(summary).accessibilityIdentifier("lutty.batch.enhanceSummary")
        }
    }

    /// Copy the current file's edits, then paste them onto the selection. Paste Special chooses the groups.
    @ViewBuilder
    private var copiedEditsControls: some View {
        let _ = clipboard.pasteboardChangeCount
        LuttyRowNote(workspace.canPasteEdits || clipboard.applying
                     ? "Pastes copied Styles, Picture and Auto Adjust onto the selection (source file skipped)."
                     : "Copy the edits of the current file, then apply them to the selection.")
        HStack(spacing: LuttyTheme.rowSpacing) {
            LuttyIconButton(title: "Copy from Current", systemImage: "doc.on.doc",
                            detail: workspace.selection == nil ? "Show a file in the preview to copy its edits."
                                : "Copy the edits of the file in the preview.", showsTitle: true) {
                workspace.copyEdits()
            }
            .disabled(workspace.selection == nil)
            LuttyIconButton(title: "Paste Special…", systemImage: "list.bullet.clipboard",
                            detail: "Choose which groups of the copied edits to paste onto the selection. "
                                + "One Undo restores every file.",
                            showsTitle: true) {
                workspace.pasteEditsSpecial(to: Set(targets))
            }
            .disabled(count == 0 || !workspace.canPasteEdits)
        }
    }

    private struct WorkflowBranchPill: Identifiable {
        let id: String
        let label: String
        let count: Int
        let paths: [String]
    }

    /// The saved workflow to apply, with a dry-run Preview and optional Graph pipeline view.
    /// Workflows' Use in Batch chooses one here.
    @ViewBuilder
    private var workflowControls: some View {
        let workflows = automation.saved.filter(\.runsOnFiles)
        if let staleNotice = session.staleUnifyWorkflowNotice {
            LuttyBanner(severity: .warning, message: staleNotice)
                .accessibilityIdentifier("lutty.batch.staleWorkflowNotice")
        }
        LuttyPicker("Workflow", selection: $automation.batchWorkflowID,
                    choices: [.init(nil, "None")] + workflows.map { .init($0.id, $0.name) })
            .disabled(automation.running)
        if automation.loaded, workflows.isEmpty {
            LuttyRowNote("Record and save a workflow on the Workflows page to apply it to the selection.")
        }
        if let workflow = automation.batchWorkflow {
            let maskWarnings = workflow.smartMaskWarnings()
            let report = (automation.dryRunWorkflowID == workflow.id) ? automation.dryRunReport : nil
            let detailSummary = workflowDetailsSummary(workflow: workflow, maskWarnings: maskWarnings, report: report)

            let previewAvailability = ActionAvailability.firstBlocker([
                .when(count > 0, item: "Preview", requirement: "select files first"),
                .when(!automation.running, item: "Preview", requirement: "wait for the running workflow to finish"),
                .when(automation.canEdit, item: "Preview", requirement: "pause recording or wait for workflows to load"),
            ])
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyIconButton(
                    title: "Preview",
                    systemImage: "eye",
                    detail: previewAvailability.tooltip(
                        whenEnabled: "Check which selected files the workflow can run on. Nothing is changed."
                    ),
                    showsTitle: true
                ) {
                    session.recordBatchWorkflowRunStarted(workflowID: workflow.id, workflowName: workflow.name)
                    workspace.runAutomation(
                        workflow,
                        on: targets,
                        purpose: .preview,
                        objectMaskHandling: workflow.hasObjectSmartMasks ? workspace.workflow.batchObjectMaskHandling : nil
                    )
                }
                .disabled(previewAvailability.isDisabled)

                if workflow.hasBranchingGraph {
                    let nodeCount = workflow.effectiveGraph.nodes.count(where: { !$0.isInput })
                    LuttyPill("Branched · \(nodeCount) \(nodeCount == 1 ? "node" : "nodes")", tint: LuttyTheme.accent)
                }
            }

            LuttyDisclosure(
                "Details",
                id: "batch.apply.details",
                detail: detailSummary,
                level: .group
            ) {
                workflowDetailsContent(workflow: workflow, maskWarnings: maskWarnings, report: report)
            }
        } else {
            LuttyIconButton(
                title: "Preview",
                systemImage: "eye",
                detail: ActionAvailability.reason(item: "Preview", requirement: "choose a saved workflow first"),
                showsTitle: true
            ) {}
                .disabled(true)
        }
    }

    private func workflowDetailsSummary(
        workflow: AutomationWorkflow,
        maskWarnings: [String],
        report: WorkflowDryRunReport?
    ) -> String? {
        var parts: [String] = []
        if !maskWarnings.isEmpty {
            parts.append("\(maskWarnings.count) \(maskWarnings.count == 1 ? "warning" : "warnings")")
        }
        if let report {
            parts.append("Flow \(report.completedItems) matched")
        } else if workflow.hasBranchingGraph {
            let nodeCount = workflow.effectiveGraph.nodes.count(where: { !$0.isInput })
            parts.append("\(nodeCount) \(nodeCount == 1 ? "node" : "nodes")")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func workflowDetailsContent(
        workflow: AutomationWorkflow,
        maskWarnings: [String],
        report: WorkflowDryRunReport?
    ) -> some View {
        LuttySegments(
            title: "Batch Pipeline View",
            selection: $automation.batchViewMode,
            choices: WorkflowViewMode.allCases.map { .init($0, $0.title) },
            showsTitle: true,
            symbol: { $0.symbol },
            detail: { mode in
                switch mode {
                case .list: "View workflow steps and dry-run details as a list."
                case .graph: "View workflow nodes and branch routing as a graph."
                }
            }
        )
        ForEach(maskWarnings, id: \.self) { warning in
            LuttyRowNote(warning)
        }
        if workflow.hasObjectSmartMasks {
            LuttyPicker(
                "Object Masks",
                selection: Binding(
                    get: { workspace.workflow.batchObjectMaskHandling },
                    set: { workspace.workflow.batchObjectMaskHandling = $0 }
                ),
                choices: BatchObjectMaskHandling.allCases.map { .init($0, $0.title) },
                showsTitle: true
            )
            .optionTooltip(
                "Object Masks",
                detail: "Choose how object-masked style layers from this workflow are handled across target files."
            )
            if !targets.isEmpty {
                let noun = targets.count == 1 ? "file" : "files"
                LuttyRowNote("\(targets.count) \(noun): object mask layers will be \(workspace.workflow.batchObjectMaskHandling.consequenceSummary).")
            }
        }
        let previewFlowAvailability = ActionAvailability.firstBlocker([
            .when(!automation.dryRunRunning, item: "Preview Flow", requirement: "wait for the current flow preview to finish"),
            .when(!workspace.workflowDryRunTargets.isEmpty, item: "Preview Flow", requirement: "select files first"),
        ])
        HStack(spacing: LuttyTheme.rowSpacing) {
            LuttyIconButton(
                title: automation.dryRunRunning ? "Flow…" : "Preview Flow",
                systemImage: "play.circle",
                detail: previewFlowAvailability.tooltip(
                    whenEnabled: "Inspect live branch counts across the active media selection."
                ),
                showsTitle: true
            ) {
                workspace.runWorkflowDryRun()
            }
            .disabled(previewFlowAvailability.isDisabled)

            if automation.batchViewMode == .graph {
                LuttyIconButton(title: "Edit in Workflows", systemImage: "pencil",
                                detail: "Open this workflow in Workflows › Graph to edit nodes and branches.",
                                showsTitle: true) {
                    workspace.openBatchWorkflowInGraphEditor(selectingNodeID: automation.selectedBatchNodeID)
                }
            }
        }
        if automation.batchViewMode == .graph,
           let nodeID = automation.selectedBatchNodeID,
           let node = workflow.effectiveGraph.node(id: nodeID) {
            selectedWorkflowNodeCard(node: node)
        }
        if let report {
            workflowDryRunReportView(workflow: workflow, report: report)
        }
    }

    private func selectedWorkflowNodeCard(node: WorkflowNode) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(node.displayTitle)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                Spacer(minLength: 4)
                Text(node.preflightStatus.displayTitle)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            Text(node.parameterSummary(availableStyleTitles: workspace.workflowStyleTitles))
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
    }

    private func workflowDryRunReportView(workflow: AutomationWorkflow, report: WorkflowDryRunReport) -> some View {
        let branchPills = workflowBranchPills(workflow: workflow, report: report)
        return VStack(alignment: .leading, spacing: 5) {
            Text("Flow: \(report.completedItems) matched"
                 + (report.filteredOutItems > 0 ? ", \(report.filteredOutItems) filtered out" : "")
                 + (report.failedItems > 0 ? ", \(report.failedItems) failed" : ""))
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
            if !branchPills.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 5)], alignment: .leading, spacing: 5) {
                    ForEach(branchPills) { pill in
                        Button {
                            workspace.selectRoutedWorkflowFiles(pill.paths, label: pill.label)
                        } label: {
                            Text(pill.label)
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.accent)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func workflowBranchPills(workflow: AutomationWorkflow, report: WorkflowDryRunReport) -> [WorkflowBranchPill] {
        workflow.effectiveGraph.nodes.flatMap { node -> [WorkflowBranchPill] in
            guard let countsByPort = report.portCounts[node.id], !countsByPort.isEmpty else { return [] }
            switch node.kind {
            case .ifElse:
                return [WorkflowPort.trueBranch, .falseBranch].compactMap { port in
                    let c = countsByPort[port.rawToken] ?? 0
                    guard c > 0 else { return nil }
                    let name = port == .trueBranch ? "True" : "False"
                    let paths = report.portItems[node.id]?[port.rawToken] ?? []
                    return WorkflowBranchPill(
                        id: "\(node.id.uuidString):\(port.rawToken)",
                        label: "\(node.displayTitle) · \(name) (\(c))",
                        count: c,
                        paths: paths
                    )
                }
            case .switchRoute(let cases):
                let ports = (0..<cases.count).map { WorkflowPort.route($0) } + [.elseBranch]
                return ports.compactMap { port in
                    let c = countsByPort[port.rawToken] ?? 0
                    guard c > 0 else { return nil }
                    let name: String
                    if case .route(let idx) = port, cases.indices.contains(idx) {
                        name = cases[idx].label
                    } else {
                        name = "Else"
                    }
                    let paths = report.portItems[node.id]?[port.rawToken] ?? []
                    return WorkflowBranchPill(
                        id: "\(node.id.uuidString):\(port.rawToken)",
                        label: "\(node.displayTitle) · \(name) (\(c))",
                        count: c,
                        paths: paths
                    )
                }
            default:
                return []
            }
        }
    }

    // MARK: Audio (`UX-103`)

    /// Match Audio for the selected videos: one sheet measures them, previews the changes and applies them as one
    /// undoable step.
    @ViewBuilder private var audioSection: some View {
        let selected = targets
        let videos = selected.filter(GradeEngine.isVideo).count
        let stills = selected.count - videos
        let countLine: String = {
            let base = videos == 0 ? "No videos selected" : "\(videos) selected \(videos == 1 ? "video" : "videos")"
            return stills > 0 ? "\(base) · \(stills) \(stills == 1 ? "photo" : "photos") skipped" : base
        }()
        Text(countLine)
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityIdentifier("lutty.batch.audioCount")
        // One predicate for the button, its tooltip and the note below (`UX-010`).
        let availability = ActionAvailability.firstBlocker([
            .when(videos > 0, disabledReason: "Select one or more videos first."),
            .when(!workspace.batchEnhance.running, disabledReason: "Wait for Enhance to finish."),
            .when(!automation.running, disabledReason: "Wait for the running workflow to finish."),
        ])
        let reason = availability.disabledReason
        LuttyIconButton(title: "Match Audio…", systemImage: "waveform",
                        detail: reason ?? "Measure the \(videos) selected \(videos == 1 ? "video" : "videos") and "
                            + "set each clip’s gain, rumble filter, denoise and EQ so they sound alike, with one Undo.",
                        showsTitle: true) {
            audioMatch.open(workspace: workspace)
        }
        .disabled(availability.isDisabled)
        .accessibilityIdentifier("lutty.batch.matchAudio")
        if let reason, videos > 0 { LuttyRowNote(reason) }
        // Shown only while the matched selection is still selected, so its Undo claim stays true to what is shown.
        if let summary = audioMatch.lastSummary, audioMatch.lastSummarySelection == workspace.batchSelection {
            LuttyRowNote("Last match: " + summary).accessibilityIdentifier("lutty.batch.matchAudioSummary")
        }
    }

    // MARK: Export (Plan 103 Decision D-9: synced summary card backed by `ProjectExportConfiguration`)

    @ViewBuilder private var exportSection: some View {
        let guidedBatchExport = expects { step in
            if case .batchPreset = step { return true }
            return step == .batchExport
        }
        if guidedBatchExport {
            // Every choice reports its preset to the tutorial, so choosing the preset already shown still counts.
            LuttyPicker("Preset", selection: Binding(get: { workspace.batchTarget }, set: { target in
                            workspace.batchTarget = target
                            tutorials.perform(.batchPreset(target))
                        }),
                        choices: ExportTarget.paletteCases.map { .init($0, $0.title) })
                .tutorialTarget(expectedTarget { if case .batchPreset = $0 { true } else { false } })
            if [.custom, .customPhoto, .customVideo].contains(workspace.batchTarget) {
                let selected = workspace.batchSelection
                CustomExportControls(settings: $workspace.batchCustomExport,
                                     showsStill: selected.isEmpty || selected.contains(where: GradeEngine.isStill),
                                     showsVideo: selected.isEmpty || selected.contains(where: GradeEngine.isVideo))
            }
            if targets.isEmpty || targets.contains(where: GradeEngine.isVideo) {
                LuttyPicker(
                    "High-FPS Conform",
                    selection: $workspace.batchConformHighFPS,
                    choices: HighFPSConform.BatchOption.allCases.map { .init($0, $0.title) }
                )
                BatchFrameProcessingControls(workspace: workspace)
            }
            let incompatible = workspace.exportMediaIncompatibleCount(for: workspace.batchTarget, in: targets)
            if count > 0, incompatible > 0 {
                LuttyBanner(
                    severity: .warning,
                    message: incompatible == count
                        ? "All \(count) selected \(count == 1 ? "item is" : "items are") incompatible with \(workspace.batchTarget.title) and will be skipped."
                        : "\(incompatible) of \(count) selected \(incompatible == 1 ? "item is" : "items are") incompatible with \(workspace.batchTarget.title) and will be skipped."
                )
            }
            LuttyRowNote("Each selected file exports with its current edits to an export-batch folder beside its source.")
            LuttyIconButton(
                title: count == 0 ? "Export" : "Export \(count)",
                systemImage: "square.and.arrow.up",
                detail: count == 0
                    ? "Select files first to export them."
                    : "Export the \(count) selected \(count == 1 ? "file" : "files").",
                prominent: true,
                showsTitle: true,
                action: workspace.exportSelectedFromBatch
            )
            .disabled(count == 0)
            .tutorialTarget(.batchExport)
            .accessibilityIdentifier("lutty.batch.export.run")
            if count == 0 {
                Button("Select files to export — Selection") {
                    workspace.openInspectorSection("batch.selection")
                }
                .buttonStyle(LuttyLinkButtonStyle())
            }
        } else {
            syncedExportSelectedCard
        }
    }

    private var syncedExportBlocker: (message: String, detail: String, sectionID: String)? {
        guard count > 0 else { return nil }
        switch workspace.batchExportMode {
        case .files:
            if let blocker = workspace.batchPreflightSummary(for: targets).blockingReason {
                return ("\(blocker) — Export", "Adjust the Photo or Video preset in Export.", "export.presets")
            }
            return nil
        case .exportSet:
            guard let set = workspace.selectedExportSet ?? workspace.selectedBatchExportSet else {
                return ("Choose an export set — Export", "Pick an export set in Export.", "export.sets")
            }
            if workspace.exportSetCompatibleOutputCount(set, in: targets) == 0 {
                return ("None of the \(count) selected files fit \(set.name) — Export", "Choose another Export Set in Export.", "export.sets")
            }
            return nil
        case .carousel:
            let ordered = workspace.orderedBatchCarouselTargets(from: targets)
            let eligible = CarouselBatchPlan.resolve(
                sources: ordered,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: workspace.batchCarouselOptions
            ).slides.count
            if eligible == 0 {
                return ("No selected files fit \(workspace.batchCarouselOptions.frame.title) — Export", "Choose a compatible Carousel frame in Export.", "export.presets")
            }
            return nil
        }
    }

    private var syncedExportSelectedCard: some View {
        let plan = workspace.mediaEditExportPlan(scopeOverride: .selected)
        let modelReport = workspace.modelPreflightReport(for: targets)
        let exportBlocker = syncedExportBlocker
        let mixed = workspace.batchMixedSummary(for: targets)
        let exportButtonTitle: String = count == 0
            ? "Export Selected"
            : (modelReport.partialActionTitle(verb: "Export") ?? plan.actionTitle)

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 5) {
                Text(count == 0
                     ? "No files selected yet."
                     : "Ready to export \(count) selected \(count == 1 ? "file" : "files")")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)

                switch workspace.batchExportMode {
                case .files:
                    if mixed.photoCount > 0 || count == 0 {
                        LuttyValueRow("Photos\(mixed.photoCount > 0 ? " (\(mixed.photoCount))" : "")", value: mixed.photoPresetTitle)
                    }
                    if mixed.videoCount > 0 || count == 0 {
                        LuttyValueRow("Videos\(mixed.videoCount > 0 ? " (\(mixed.videoCount))" : "")", value: mixed.videoPresetTitle)
                    }
                case .carousel:
                    let ordered = workspace.orderedBatchCarouselTargets(from: targets)
                    let slideCount = CarouselBatchPlan.resolve(
                        sources: ordered,
                        directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                        options: workspace.batchCarouselOptions
                    ).slides.count
                    LuttyValueRow("Carousel", value: "\(workspace.batchCarouselOptions.frame.title) · \(slideCount) \(slideCount == 1 ? "slide" : "slides")")
                case .exportSet:
                    let set = workspace.selectedExportSet ?? workspace.selectedBatchExportSet
                    let setName = set?.name ?? "None chosen"
                    let outputs = set.map { workspace.exportSetCompatibleOutputCount($0, in: targets) } ?? 0
                    LuttyValueRow("Export Set", value: outputs > 0 ? "\(setName) (\(outputs) outputs)" : setName)
                }

                LuttyValueRow("Destination", value: plan.destinationLabel)

                if let example = plan.exampleFilename, count > 0 {
                    Text("e.g. \(example)")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(LuttyTheme.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.batch.export.summaryCard")

            if !modelReport.isReady {
                ModelPreflightHeaderBanner(report: modelReport) {
                    workspace.downloadRequiredModels(from: modelReport)
                }
            }

            LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                LuttyIconButton(
                    title: exportButtonTitle,
                    systemImage: "square.and.arrow.up",
                    detail: count == 0
                        ? "Select one or more files first to export them using this project’s Export settings."
                        : (exportBlocker?.detail ?? "Export the \(count) selected \(count == 1 ? "file" : "files") using this project’s unified Export configuration."),
                    prominent: true,
                    showsTitle: true,
                    action: workspace.exportSelectedFromBatch
                )
                .disabled(count == 0 || plan.isBlocked || exportBlocker != nil || modelReport.isFullyBlocked)
                .tutorialTarget(.batchExport)
                .accessibilityIdentifier("lutty.batch.export.run")

                LuttyIconButton(
                    title: "Configure in Export →",
                    systemImage: "slider.horizontal.3",
                    detail: "Open the Export tab with Selected files active to change presets, framing, or destination.",
                    showsTitle: true
                ) {
                    workspace.exportScope = .selected
                    workspace.persistExportConfigurationChange()
                    workspace.page = .export
                }
                .accessibilityIdentifier("lutty.batch.export.configureInExport")

                if !workspace.exportJobs.isEmpty {
                    LuttyIconButton(
                        title: "Queue (\(workspace.exportJobs.count))",
                        systemImage: "tray.full",
                        detail: "Open the Export tab to follow queued exports.",
                        showsTitle: true
                    ) {
                        workspace.page = .export
                        workspace.openInspectorSection("export.queue")
                    }
                    .accessibilityIdentifier("lutty.batch.export.openQueue")
                }
            }

            if count == 0 {
                Button("Select files to export — Selection") {
                    workspace.openInspectorSection("batch.selection")
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip("Select Files to Export", detail: "Open Batch › Selection to pick files to export.")
                .accessibilityIdentifier("lutty.batch.export.openSelection")
            } else if let blocker = exportBlocker {
                Button(blocker.message) {
                    workspace.exportScope = .selected
                    workspace.persistExportConfigurationChange()
                    workspace.page = .export
                    workspace.openInspectorSection(blocker.sectionID)
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip(blocker.message, detail: blocker.detail)
                .accessibilityIdentifier("lutty.batch.export.blocker")
            }

            if targets.isEmpty || targets.contains(where: GradeEngine.isVideo) {
                Toggle("Auto-track smart masks on export", isOn: $workspace.exportAutoTrackMasks)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip(
                        "Auto-track Smart Masks on Export",
                        detail: "Track untracked smart masks across each clip before encoding so masked grades follow movement instead of holding one frame's mask."
                    )
            }
        }
    }
}
