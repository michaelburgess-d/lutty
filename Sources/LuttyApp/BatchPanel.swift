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

    var tooltipDetail: String {
        switch self {
        case .enhance: "Enhance — auto-correct each file on its own."
        case .copiedEdits: "Copied Edits — paste the edits you copied from one file."
        case .recipe: "Recipe — apply a saved edit snapshot."
        case .workflow: "Workflow — run recorded steps."
        }
    }
}

/// Pinned UXP-2 primary action header for Batch (`UX-096`, `UX-215`, `UX-250`, `UX-251`, `UX-286`).
struct BatchPrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var session = BatchApplySessionStore.shared
    let targets: [URL]
    let applyBlocked: (message: String, detail: String, sectionID: String)?
    let onApply: () -> Void

    init(
        workspace: Workspace,
        targets: [URL],
        applyBlocked: (message: String, detail: String, sectionID: String)?,
        onApply: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.automation = workspace.automation
        _models = ObservedObject(wrappedValue: workspace.models)
        self.targets = targets
        self.applyBlocked = applyBlocked
        self.onApply = onApply
    }

    private var applyConsequenceLine: String {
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
        case .workflow: automation.batchWorkflow.map { "Workflow: \($0.name)" } ?? "Workflow"
        }
        var line = "\(what) on \(eligible) \(fileWord)"
        if let skip = targetSummary.skipSummary {
            line += " (\(skip))"
        }
        return line
    }

    private var exportSummaryInfo: (title: String, consequence: String, blocked: (message: String, detail: String, sectionID: String)?) {
        let count = targets.count
        guard count > 0 else {
            return (
                title: "Export",
                consequence: "",
                blocked: ("Select files first — Selection", "Select one or more files in the tray or Batch › Selection.", "batch.selection")
            )
        }
        let modelReport = workspace.modelPreflightReport(for: targets)
        if modelReport.isFullyBlocked, let summary = modelReport.headerSummary {
            return (
                title: "Export \(count)",
                consequence: "",
                blocked: (summary, "Download the required ML model in Settings › Plugins before exporting.", "settings.models.available")
            )
        }
        switch workspace.batchExportMode {
        case .files:
            let mixed = workspace.batchMixedSummary(for: targets)
            let preflight = workspace.batchPreflightSummary(for: targets)
            if let blocker = preflight.blockingReason {
                return (
                    title: "Export \(count)",
                    consequence: "",
                    blocked: (blocker, "Adjust the Photo or Video preset in Batch › Export.", "batch.export")
                )
            }
            var presetParts: [String] = []
            if mixed.photoCount > 0 { presetParts.append("Photos (\(mixed.photoCount)) → \(mixed.photoPresetTitle)") }
            if mixed.videoCount > 0 { presetParts.append("Videos (\(mixed.videoCount)) → \(mixed.videoPresetTitle)") }
            let baseTitle = modelReport.partialActionTitle(verb: "Export") ?? "Export \(count)"
            let consequence = "Export \(count): \(presetParts.joined(separator: " · ")) · export-batch/ beside each source"
            return (title: baseTitle, consequence: consequence, blocked: nil)
        case .exportSet:
            guard let set = workspace.selectedBatchExportSet else {
                return (
                    title: "Export Set",
                    consequence: "",
                    blocked: ("Choose an export set — Export", "Pick an export set in Batch › Export.", "batch.export")
                )
            }
            let compatible = workspace.exportSetCompatibleOutputCount(set, in: targets)
            if compatible == 0 {
                return (
                    title: "Export Set",
                    consequence: "",
                    blocked: ("None of the \(count) selected files fit \(set.name) — Export", "Choose another Export Set in Batch › Export.", "batch.export")
                )
            }
            let baseTitle = modelReport.partialActionTitle(verb: "Export") ?? "Export \(count)"
            return (
                title: baseTitle,
                consequence: "Export Set: \(set.name) (\(compatible) \(compatible == 1 ? "output" : "outputs")) · export-batch/ beside each source",
                blocked: nil
            )
        case .carousel:
            let ordered = workspace.orderedBatchCarouselTargets(from: targets)
            let plan = CarouselBatchPlan.resolve(
                sources: ordered,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: workspace.batchCarouselOptions
            )
            let eligible = plan.slides.count
            if eligible == 0 {
                return (
                    title: "Export Carousel",
                    consequence: "",
                    blocked: ("No selected files fit \(workspace.batchCarouselOptions.frame.title) — Export", "Choose a compatible Carousel frame.", "batch.export")
                )
            }
            let orderLabel = workspace.effectiveBatchCarouselOrderMode.rawValue
            let firstPrefix = ExportNames.numberedPrefix(index: 1, total: eligible)
            let lastPrefix = ExportNames.numberedPrefix(index: eligible, total: eligible)
            let rangeNote = eligible > 1 ? " · \(firstPrefix)… to \(lastPrefix)…" : " · \(firstPrefix)…"
            let baseTitle = modelReport.partialActionTitle(verb: "Export") ?? "Export \(eligible)"
            let consequence = "Carousel of \(eligible) · \(workspace.batchCarouselOptions.frame.rawValue) · \(orderLabel)\(rangeNote)"
            return (title: baseTitle, consequence: consequence, blocked: nil)
        }
    }

    var body: some View {
        let targetSummary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        let applyModelReport = workspace.batchApplyModelPreflightReport(targets: targets)
        let exportModelReport = workspace.modelPreflightReport(for: targets)
        let combinedModelReport = ModelPreflight.merge([applyModelReport, exportModelReport])
        let exportInfo = exportSummaryInfo
        let running = workspace.isAnyBatchApplyRunning
        let applySummaryShownInHeader = !running && applyBlocked == nil && applyModelReport.isFullyBlocked
        let exportSummaryShownInHeader = exportModelReport.isFullyBlocked && exportInfo.blocked?.sectionID == "settings.models.available"
        let shownModelIDs = Set(applySummaryShownInHeader ? applyModelReport.missingModelIDs : [])
            .union(exportSummaryShownInHeader ? exportModelReport.missingModelIDs : [])
        let showsBannerSummary = !Set(combinedModelReport.missingModelIDs).isSubset(of: shownModelIDs)
        let applyTitle: String = if let partial = applyModelReport.partialActionTitle(verb: "Apply to") {
            partial
        } else if targetSummary.eligibleCount == 0 {
            "Apply"
        } else {
            "Apply to \(targetSummary.eligibleCount)"
        }

        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Apply to N (or live Applying… progress + Cancel)
            VStack(alignment: .leading, spacing: 4) {
                if running {
                    BatchApplyProgressRow(workspace: workspace)
                } else {
                    LuttyIconButton(
                        title: applyTitle,
                        systemImage: "checkmark.circle",
                        detail: applyBlocked?.detail ?? applyConsequenceLine,
                        prominent: true,
                        showsTitle: true,
                        action: onApply
                    )
                    .disabled(applyBlocked != nil || applyModelReport.isFullyBlocked)
                    .accessibilityIdentifier("lutty.batch.primaryApply.button")
                }

                if !running {
                    if let blocked = applyBlocked {
                        Button {
                            workspace.openInspectorSection(blocked.sectionID)
                        } label: {
                            Text(blocked.message)
                                .font(LuttyTheme.secondaryFont)
                                .underline()
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityIdentifier("lutty.batch.primaryApply.blockedReason")
                    } else if applyModelReport.isFullyBlocked, let msg = applyModelReport.headerSummary {
                        Button {
                            workspace.openInspectorSection("settings.models.available")
                        } label: {
                            Text(msg)
                                .font(LuttyTheme.secondaryFont)
                                .underline()
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                    } else {
                        Text(applyConsequenceLine)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("lutty.batch.primaryApply.consequence")
                    }
                }
            }

            // Row 2: Export N + consequence line
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: exportInfo.title,
                        systemImage: "square.and.arrow.up",
                        detail: exportInfo.blocked?.detail ?? exportInfo.consequence,
                        shortcut: .exportBatch,
                        showsTitle: true,
                        action: workspace.exportBatch
                    )
                    .disabled(exportInfo.blocked != nil)
                    .accessibilityIdentifier("lutty.batch.primaryExport.button")

                    if !workspace.exportJobs.isEmpty {
                        LuttyIconButton(
                            title: "Queue (\(workspace.exportJobs.count))",
                            systemImage: "tray.full",
                            detail: "Open the Export tab to follow queued exports.",
                            showsTitle: true
                        ) {
                            workspace.page = .export
                        }
                    }
                }
                if let blocked = exportInfo.blocked {
                    Button {
                        workspace.openInspectorSection(blocked.sectionID)
                    } label: {
                        Text(blocked.message)
                            .font(LuttyTheme.secondaryFont)
                            .underline()
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityIdentifier("lutty.batch.primaryExport.blockedReason")
                } else if !exportInfo.consequence.isEmpty {
                    Text(exportInfo.consequence)
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("lutty.batch.primaryExport.consequence")
                }
            }

            if !combinedModelReport.isReady {
                ModelPreflightHeaderBanner(report: combinedModelReport, showsSummary: showsBannerSummary) {
                    workspace.downloadRequiredModels(from: combinedModelReport)
                }
            }
        }
        .padding(.bottom, 4)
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
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var session = BatchApplySessionStore.shared
    @StateObject private var audioMatch = BatchAudioMatchController()

    init(workspace: Workspace) {
        self.workspace = workspace
        self.automation = workspace.automation
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _versions = ObservedObject(wrappedValue: workspace.versions)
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
            return workspace.selectedBatchExportSet?.name ?? "Export Set"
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
        // section-inventory: header. Pinned UXP-2 Batch primary action header (`UX-096`).
        BatchPrimaryActionHeader(
            workspace: workspace,
            targets: targets,
            applyBlocked: applyHeaderBlocker,
            onApply: apply
        )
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

        LuttyDisclosure("Selection", id: "batch.selection", detail: selectionHeaderDetail, revealed: expects { step in
            if case .select = step { return true }
            return false
        }) { selectionSection }
            .resetAction(title: "Reset Selection & Sorting",
                         detail: "Clear the selection and restore default sorting and grouping.",
                         disabled: !workspace.canResetBatchSelectionSection) {
                workspace.resetBatchSelectionSection()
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
            note("Also commits to the selected files, like Apply above.")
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
        return "\(workspace.selection?.path ?? "")|\(workspace.effectiveBatchPhotoPresetID)|\(workspace.effectiveBatchVideoPresetID)|\(workspace.batchExportMode.rawValue)|\(session.batchStillAutoFit8MB)"
    }

    private func expects(_ matches: (TutorialTarget) -> Bool) -> Bool {
        tutorials.expected.map(matches) ?? false
    }

    private var count: Int { workspace.batchSelection.count }

    /// The selection in library order, hidden files included.
    private var targets: [URL] {
        LibrarySelection.ordered(workspace.batchSelection, shown: workspace.visibleMedia, library: workspace.media)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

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
            note("No files are open. Open a folder or import from Photos, then select the files to work on.")
        } else if hidden > 0 {
            HStack(spacing: 8) {
                note("\(hidden) selected \(hidden == 1 ? "file is" : "files are") hidden by filters. "
                     + "Apply and Export include \(hidden == 1 ? "it" : "them").")
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: "Clear Filters",
                    systemImage: "line.3.horizontal.decrease.circle",
                    detail: "Clear active library and cull filters so all files are shown.",
                    showsTitle: true,
                    action: workspace.clearAllMediaFilters
                )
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

        // Permanent labelled selection buttons with live counts (`UX-104`, `UXP-11`).
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Select All (\(total))",
                    systemImage: "checklist.checked",
                    detail: "Select every file in the library, including files hidden by filters.",
                    showsTitle: true
                ) {
                    workspace.batchSelection = Set(workspace.media)
                }
                .disabled(workspace.media.isEmpty || count == total)

                LuttyIconButton(
                    title: "Select Shown (\(shown))",
                    systemImage: "checklist",
                    detail: "Add every currently shown file to the selection.",
                    shortcut: .selectVisible,
                    showsTitle: true,
                    action: workspace.selectShown
                )
                .disabled(workspace.visibleMedia.isEmpty)
            }
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Select Picks (\(picks))",
                    systemImage: "flag.fill",
                    detail: picks == 0
                        ? "Mark files as Pick in Media › Cull first."
                        : "Select all \(picks) picked \(picks == 1 ? "file" : "files") across the library.",
                    showsTitle: true,
                    action: workspace.selectPicks
                )
                .disabled(picks == 0)
                .accessibilityIdentifier("lutty.batch.selectPicks")

                LuttyIconButton(
                    title: "Clear",
                    systemImage: "xmark",
                    detail: "Deselect every file, including files hidden by filters.",
                    shortcut: .clearSelection,
                    showsTitle: true,
                    action: workspace.clearSelection
                )
                .disabled(count == 0)
            }
        }

        // Empty-state quick selection helpers (`UX-104`).
        if count == 0 && (!workspace.media.isEmpty || filtered) {
            HStack(spacing: 6) {
                if let current = workspace.selection {
                    LuttyIconButton(
                        title: "Select Current File",
                        systemImage: "plus.circle",
                        detail: "Select \(workspace.mediaTitle(current)) for Batch.",
                        showsTitle: true
                    ) {
                        workspace.batchSelection = [current]
                    }
                }
                if picks > 0 {
                    LuttyIconButton(
                        title: "Select \(picks) \(picks == 1 ? "Pick" : "Picks")",
                        systemImage: "flag.fill",
                        detail: "Select every file marked Pick.",
                        showsTitle: true,
                        action: workspace.selectPicks
                    )
                }
                if filtered {
                    LuttyIconButton(
                        title: "Clear Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        detail: "Clear active library filters so hidden files appear.",
                        showsTitle: true,
                        action: workspace.clearAllMediaFilters
                    )
                }
            }
        }

        currentAsset

        // Visual separation between membership actions and display arrangement (`UX-104`).
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Arrange")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
            .padding(.top, 2)
            MediaSortPicker(workspace: workspace)
            MediaGroupPicker(workspace: workspace)
        }

        MediaVersionsBar(workspace: workspace, versions: versions)
        PhotosImportControl(workspace: workspace, selectsImported: true) {
            LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, action: workspace.openFolder)
            // Triage first: Media in Cull mode scores, stacks and marks the shoot; Select Picks for Batch comes back.
            LuttyIconButton(title: "Cull Folder…", systemImage: "checkmark.rectangle.stack",
                            detail: "Open Media in Cull mode to score shots, group bursts and mark picks with P and X. "
                                + "Select Picks for Batch brings them back here.",
                            action: workspace.cullFolder)
                .accessibilityIdentifier("lutty.batch.cullFolder")
        }
        // The section's hand-offs to Unify and Record › Composite.
        LuttyIconButton(title: "Make Reel from Selection", systemImage: Page.unify.icon,
                        detail: count == 0 ? "Select files first."
                            : "Add the \(count) selected \(count == 1 ? "file" : "files") to the end of the Unify reel in "
                                + "library order, then open Unify. Files already in the reel keep their place.",
                        showsTitle: true, action: workspace.makeReelFromSelection)
            .disabled(count == 0)
            .accessibilityIdentifier("lutty.batch.makeReel")
        LuttyIconButton(title: "Compose Selected in Record › Composite…", systemImage: "rectangle.3.group",
                        detail: count < 2 ? "Select 2 or more files to compose together in Record › Composite."
                            : "Add the \(count) selected files to Record › Composite with smart roles and fit the best starter layout.",
                        showsTitle: true, action: workspace.composeSelectedInComposite)
            .disabled(count < 2)
            .accessibilityIdentifier("lutty.batch.composeInRecord")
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
        note("Commits edits to the selected files. One Undo reverses an Apply.")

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
                if recipe.hasPointFocusDepth && workspace.workflow.batchRecipeGroups.contains(.picture) {
                    note("Depth focus point is specific to source framing; enable Auto-focus foreground to focus each target automatically.")
                    Toggle("Auto-focus foreground per file", isOn: Binding(
                        get: { workspace.workflow.batchAutoFocusDepth },
                        set: { workspace.workflow.batchAutoFocusDepth = $0 }
                    ))
                    .font(LuttyTheme.secondaryFont)
                }
                if recipe.hasClickSmartMasks && workspace.workflow.batchRecipeGroups.contains(.styles) {
                    note("Click mask is specific to source framing; review prompts on target media.")
                }
            }
        case .workflow: workflowControls
        }

        // In-place progress + Cancel for EVERY Apply kind (`UX-286`).
        if workspace.isAnyBatchApplyRunning {
            BatchApplyProgressRow(workspace: workspace)
                .tutorialTarget(.apply)
        } else {
            let availability = applyAvailability
            let targetSummary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
            let buttonTitle = applyButtonTitle(summary: targetSummary)
            let tooltipDetail: String = {
                if let reason = availability.disabledReason { return reason }
                if let extra = targetSummary.tooltipNote {
                    return "\(applyDetail) \(extra)"
                }
                return applyDetail
            }()
            LuttyIconButton(
                title: buttonTitle,
                systemImage: "checkmark.circle",
                detail: tooltipDetail,
                prominent: true,
                showsTitle: true,
                action: apply
            )
            .disabled(availability.isDisabled)
            .accessibilityIdentifier("lutty.batch.apply")
            .tutorialTarget(.apply)

            if let reason = availability.disabledReason {
                if count == 0 {
                    Button(reason) {
                        workspace.openInspectorSection("batch.selection")
                    }
                    .buttonStyle(.plain)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .underline()
                } else {
                    note(reason)
                }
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
                .buttonStyle(.plain)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.accent)
            }
        }
    }

    private func applyButtonTitle(summary: Workspace.BatchApplyTargetSummary) -> String {
        let eligible = summary.eligibleCount
        guard eligible > 0 else {
            return workspace.batchApplyKind == .copiedEdits ? "Apply Copied Edits" : "Apply"
        }
        let fileWord = eligible == 1 ? "file" : "files"
        var title: String
        switch workspace.batchApplyKind {
        case .copiedEdits:
            title = "Apply Copied Edits to \(eligible) \(fileWord)"
        case .enhance, .recipe, .workflow:
            title = "Apply to \(eligible) selected \(fileWord)"
        }
        var qualifiers: [String] = []
        if summary.hiddenCount > 0 {
            qualifiers.append("\(summary.hiddenCount) hidden by filters")
        }
        if let skip = summary.skipSummary {
            qualifiers.append(skip)
        }
        if !qualifiers.isEmpty {
            title += " (\(qualifiers.joined(separator: ", ")))"
        }
        return title
    }

    /// The step the tutorial expects when `matches` accepts it, so a control whose step carries a value (a kind or
    /// a preset) is marked with that exact step.
    private func expectedTarget(_ matches: (TutorialTarget) -> Bool) -> TutorialTarget? {
        tutorials.expected.flatMap { matches($0) ? $0 : nil }
    }

    private var applyDetail: String {
        let what = switch workspace.batchApplyKind {
        case .enhance: "Run the corrections chosen in Settings › Editing › Enhance on"
        case .copiedEdits: "Paste the copied Styles, Picture and Auto Adjust edits onto"
        case .recipe: "Apply the recipe's ticked groups to"
        case .workflow: "Apply the workflow's steps to"
        }
        return what + " eligible selected files, including files hidden by filters. One Undo restores them all."
    }

    private var applyHeaderBlocker: (message: String, detail: String, sectionID: String)? {
        guard let reason = applyAvailability.disabledReason else { return nil }
        if count == 0 {
            return ("Select files first — Selection", reason, "batch.selection")
        }
        return ("\(reason) — Apply", reason, "batch.apply")
    }

    /// Why Apply cannot run now, as one `ActionAvailability` predicate (`UX-010`, `UX-286`).
    private var applyAvailability: ActionAvailability {
        let summary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        return .firstBlocker([
            .when(count > 0, disabledReason: "Select files first."),
            .from(disabledReason: applyKindUnavailableReason),
            .when(summary.eligibleCount > 0, disabledReason: noEligibleFilesReason),
        ])
    }

    private var noEligibleFilesReason: String {
        switch workspace.batchApplyKind {
        case .copiedEdits: "Select another file besides the copy source to paste onto."
        case .enhance: "No selected files have Enhance steps enabled in Settings."
        case .recipe: "No selected files are compatible with the ticked recipe groups."
        case .workflow: "No selected files are compatible with this workflow."
        }
    }

    private var applyUnavailableReason: String? { applyAvailability.disabledReason }

    /// Why the chosen Apply kind cannot run on a non-empty selection, or nil.
    private var applyKindUnavailableReason: String? {
        switch workspace.batchApplyKind {
        case .enhance:
            return workspace.batchEnhanceUnavailableReason
        case .copiedEdits:
            if clipboard.applying || session.running { return "Wait for the paste to finish." }
            return workspace.canPasteEdits ? nil : "Copy a file’s edits first."
        case .recipe:
            guard workspace.workflow.batchRecipe != nil else { return "Choose a recipe, or save one from the current file." }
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
        workspace.runBatchApply(kind: workspace.batchApplyKind, targets: files)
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
            .buttonStyle(.plain)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.accent)
            .optionTooltip("Enhance Settings", detail: "Choose which corrections Enhance runs on photos and videos.")
        }
        if let summary = state.summary, !state.running {
            note(summary).accessibilityIdentifier("lutty.batch.enhanceSummary")
        }
    }

    /// Copy the current file's edits, then paste them onto the selection. Paste Special chooses the groups.
    @ViewBuilder
    private var copiedEditsControls: some View {
        let _ = clipboard.pasteboardChangeCount
        note(workspace.canPasteEdits || clipboard.applying
             ? "Edits are copied. Apply pastes Styles, Picture and Auto Adjust; Paste Special chooses the groups. "
                + "The file they were copied from is skipped."
             : "Copy the edits of the current file, then apply them to the selection.")
        HStack(spacing: 8) {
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

    /// The saved workflow to apply, with a dry-run Preview and optional Graph pipeline view.
    /// Workflows' Use in Batch chooses one here.
    @ViewBuilder
    private var workflowControls: some View {
        let workflows = automation.saved.filter(\.runsOnFiles)
        if let staleNotice = session.staleUnifyWorkflowNotice {
            Label(staleNotice, systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.batch.staleWorkflowNotice")
        }
        LuttyPicker("Workflow", selection: $automation.batchWorkflowID,
                    choices: [.init(nil, "None")] + workflows.map { .init($0.id, $0.name) })
            .disabled(automation.running)
        if automation.loaded, workflows.isEmpty {
            note("Record and save a workflow on the Workflows page to apply it to the selection.")
        }
        if let workflow = automation.batchWorkflow {
            LuttySegments(
                title: "Batch Pipeline View",
                selection: $automation.batchViewMode,
                choices: WorkflowViewMode.allCases.map { .init($0, $0.title) },
                showsTitle: true,
                symbol: { $0.symbol }
            )
            if workflow.hasBranchingGraph {
                let nodeCount = workflow.effectiveGraph.nodes.count(where: { !$0.isInput })
                Text("Branched · \(nodeCount) \(nodeCount == 1 ? "node" : "nodes")")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(LuttyTheme.accent.opacity(0.14)))
            }
            ForEach(workflow.smartMaskWarnings(), id: \.self) { warning in
                note(warning)
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: "Preview", systemImage: "eye",
                                detail: "Check which selected files the workflow can run on. Nothing is changed.",
                                showsTitle: true) {
                    session.recordBatchWorkflowRunStarted(workflowID: workflow.id, workflowName: workflow.name)
                    workspace.runAutomation(workflow, on: targets, purpose: .preview)
                }
                .disabled(count == 0 || automation.running || !automation.canEdit)
                LuttyIconButton(title: automation.dryRunRunning ? "Flow…" : "Preview Flow",
                                systemImage: "play.circle",
                                detail: "Inspect live branch counts across the active media selection.",
                                showsTitle: true) {
                    workspace.runWorkflowDryRun()
                }
                .disabled(workspace.workflowDryRunTargets.isEmpty || automation.dryRunRunning)
            }
            if automation.batchViewMode == .graph {
                LuttyIconButton(title: "Edit in Workflows", systemImage: "pencil",
                                detail: "Open this workflow in Workflows › Graph to edit nodes and branches.",
                                showsTitle: true) {
                    workspace.openBatchWorkflowInGraphEditor(selectingNodeID: automation.selectedBatchNodeID)
                }
                if let nodeID = automation.selectedBatchNodeID,
                   let node = workflow.effectiveGraph.node(id: nodeID) {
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
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                }
            }
            if let report = automation.dryRunReport, automation.dryRunWorkflowID == workflow.id {
                let graph = workflow.effectiveGraph
                let branchPills: [(id: String, label: String, count: Int, paths: [String])] = graph.nodes.flatMap { node -> [(String, String, Int, [String])] in
                    guard let countsByPort = report.portCounts[node.id], !countsByPort.isEmpty else { return [] }
                    switch node.kind {
                    case .ifElse:
                        return [WorkflowPort.trueBranch, .falseBranch].compactMap { port in
                            let c = countsByPort[port.rawToken] ?? 0
                            guard c > 0 else { return nil }
                            let name = port == .trueBranch ? "True" : "False"
                            let paths = report.portItems[node.id]?[port.rawToken] ?? []
                            return ("\(node.id.uuidString):\(port.rawToken)", "\(node.displayTitle) · \(name) (\(c))", c, paths)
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
                            return ("\(node.id.uuidString):\(port.rawToken)", "\(node.displayTitle) · \(name) (\(c))", c, paths)
                        }
                    default:
                        return []
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Flow: \(report.completedItems) matched"
                         + (report.filteredOutItems > 0 ? ", \(report.filteredOutItems) filtered out" : "")
                         + (report.failedItems > 0 ? ", \(report.failedItems) failed" : ""))
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                    if !branchPills.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 5)], alignment: .leading, spacing: 5) {
                            ForEach(branchPills, id: \.id) { pill in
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
                                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        } else {
            LuttyIconButton(title: "Preview", systemImage: "eye",
                            detail: "Check which selected files the workflow can run on. Nothing is changed.",
                            showsTitle: true) {}
                .disabled(true)
        }
    }

    // MARK: Audio (`UX-103`)

    /// Match Audio for the selected videos: one sheet measures them, previews the changes and applies them as one
    /// undoable step.
    @ViewBuilder private var audioSection: some View {
        note("Also commits to the selected files, like Apply above.")
        let selected = targets
        let videos = selected.filter(GradeEngine.isVideo).count
        let stills = selected.count - videos
        Text(videos == 0 ? "No videos selected" : "\(videos) selected \(videos == 1 ? "video" : "videos")")
            .font(LuttyTheme.bodyFont.weight(.medium))
            .accessibilityIdentifier("lutty.batch.audioCount")
        note("Match Audio sets each selected video’s gain, rumble filter, denoise and EQ so they sound alike, "
             + "with one Undo." + (stills > 0 ? " \(stills) selected \(stills == 1 ? "photo is" : "photos are") skipped." : ""))
        // One predicate for the button, its tooltip and the note below (`UX-010`).
        let availability = ActionAvailability.firstBlocker([
            .when(videos > 0, disabledReason: "Select one or more videos first."),
            .when(!workspace.batchEnhance.running, disabledReason: "Wait for Enhance to finish."),
            .when(!automation.running, disabledReason: "Wait for the running workflow to finish."),
        ])
        let reason = availability.disabledReason
        LuttyIconButton(title: "Match Audio…", systemImage: "waveform",
                        detail: reason ?? "Measure the \(videos) selected \(videos == 1 ? "video" : "videos") and "
                            + "preview matched levels and tone.",
                        showsTitle: true) {
            audioMatch.open(workspace: workspace)
        }
        .disabled(availability.isDisabled)
        .accessibilityIdentifier("lutty.batch.matchAudio")
        if let reason, videos > 0 { note(reason) }
        // Shown only while the matched selection is still selected, so its Undo claim stays true to what is shown.
        if let summary = audioMatch.lastSummary, audioMatch.lastSummarySelection == workspace.batchSelection {
            note("Last match: " + summary).accessibilityIdentifier("lutty.batch.matchAudioSummary")
        }
    }

    // MARK: Export (`UX-098`, `UX-100`, `UX-102`, `UX-250`, `UX-251`)

    @ViewBuilder private var exportSection: some View {
        note("Exports the selected files. To export one file with framing and captions, use the Export tab.")

        let guidedBatchExport = expects { step in
            if case .batchPreset = step { return true }
            return step == .batchExport
        }
        if !guidedBatchExport {
            LuttyPicker("Mode", selection: $workspace.batchExportMode,
                        choices: [.init(.files, "Files"), .init(.exportSet, "Export Set"), .init(.carousel, "Carousel")])
        }
        if !guidedBatchExport && workspace.batchExportMode == .carousel {
            let carouselTargets = workspace.orderedBatchCarouselTargets(from: targets)
            let previewPlan = CarouselBatchPlan.resolve(
                sources: carouselTargets,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: workspace.batchCarouselOptions
            )
            BatchCarouselExportControls(workspace: workspace, targets: carouselTargets, plan: previewPlan)
            let eligible = previewPlan.slides.count
            let exportTitle = eligible == 0 ? "Export Carousel" : "Export \(eligible) \(eligible == 1 ? "Slide" : "Slides")"
            let exportDetail: String = if count == 0 {
                "Select files to export as a carousel."
            } else if eligible == 0 {
                "None of the selected files are compatible with \(workspace.batchCarouselOptions.frame.title)."
            } else {
                "Export \(eligible) ordered carousel \(eligible == 1 ? "slide" : "slides") into one numbered subfolder."
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: exportTitle, systemImage: "square.and.arrow.up",
                                detail: exportDetail,
                                shortcut: .exportBatch, prominent: true, showsTitle: true, action: workspace.exportBatch)
                    .disabled(count == 0 || eligible == 0)
                    .accessibilityIdentifier("lutty.batch.export")
                    .tutorialTarget(.batchExport)
                if !workspace.exportJobs.isEmpty {
                    LuttyIconButton(title: "Export Queue", systemImage: "tray.full",
                                    detail: "Open the Export tab to follow the queued exports.",
                                    showsTitle: true) {
                        workspace.page = .export
                    }
                }
            }
            if count == 0 {
                Button("Select files to export — Selection") {
                    workspace.openInspectorSection("batch.selection")
                }
                .buttonStyle(.plain)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.accent)
            }
        } else if !guidedBatchExport && workspace.batchExportMode == .exportSet {
            BatchExportSetControls(workspace: workspace, targets: targets)
        } else if !guidedBatchExport {
            BatchFilesExportControls(workspace: workspace, targets: targets)
        } else {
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
            }
            let incompatible = workspace.exportMediaIncompatibleCount(for: workspace.batchTarget, in: targets)
            if count > 0, incompatible > 0 {
                Label(
                    incompatible == count
                        ? "All \(count) selected \(count == 1 ? "item is" : "items are") incompatible with \(workspace.batchTarget.title) and will be skipped."
                        : "\(incompatible) of \(count) selected \(incompatible == 1 ? "item is" : "items are") incompatible with \(workspace.batchTarget.title) and will be skipped.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
            note("Each selected file exports with the edits it has now to an export-batch folder beside its source. "
                 + "Nothing is added at export time, so apply edits first.")
            let allIncompatible = count > 0 && incompatible == count
            let exportDetail: String = if count == 0 {
                "Select files to export."
            } else if allIncompatible {
                "None of the selected files are compatible with \(workspace.batchTarget.title)."
            } else {
                "Queue every selected file for export, including files hidden by filters."
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: count == 0 ? "Export"
                                    : FileScopeLabel.actionTargetLabel(verb: "Export", count: count),
                                systemImage: "square.and.arrow.up",
                                detail: exportDetail,
                                shortcut: .exportBatch, prominent: true, showsTitle: true, action: workspace.exportBatch)
                    .disabled(count == 0 || allIncompatible)
                    .accessibilityIdentifier("lutty.batch.export")
                    .tutorialTarget(.batchExport)
                if !workspace.exportJobs.isEmpty {
                    // Not Paste Special's clipboard list, which sits just above in Copied Edits.
                    LuttyIconButton(title: "Export Queue", systemImage: "tray.full",
                                    detail: "Open the Export tab to follow the queued exports.",
                                    showsTitle: true) {
                        workspace.page = .export
                    }
                }
            }
            if count == 0 { note("Select files to export.") }
        }
    }
}
