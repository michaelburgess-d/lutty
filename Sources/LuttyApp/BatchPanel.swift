import LuttyCore
import SwiftUI
import LuttyWorkflow

/// What Batch's Apply section commits to the target scope. Each choice uses an existing committing path, so every apply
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

    static let visibleCases: [BatchApplyKind] = [.enhance, .copiedEdits, .recipe, .match]

    var tooltipDetail: String {
        switch self {
        case .enhance: "Enhance — auto-correct each file on its own."
        case .copiedEdits: "Copied Edits — paste the edits you copied from one file."
        case .recipe: "Recipe — apply a saved edit snapshot."
        case .match: "Match — match colour (Shot Match) or audio levels across target files."
        }
    }

    /// Short enough for four segments. The tooltip and the header keep the full name.
    var segmentTitle: String { self == .copiedEdits ? "Copied" : rawValue }
}

/// Shared Apply availability and target-resolution logic used by both the pinned `BatchPrimaryActionHeader`
/// and `BatchPanel.applySection` (Plan 116 §2.1).
@MainActor
private enum BatchApplyHelper {
    static func targets(in workspace: Workspace) -> [URL] {
        workspace.batchTargetURLs
    }

    static func emptyScopeReason(for scope: BatchTargetScope) -> String {
        switch scope {
        case .selected: "Select files in the Media Tray first."
        case .picked: "Give files five stars first."
        case .shown: "No shown files match your filters."
        }
    }

    static func scopeLabel(for scope: BatchTargetScope, workspace: Workspace) -> String {
        let counts = workspace.fileScopeCounts
        return switch scope {
        case .selected: FileScopeLabel.selectedFiles(counts.selected)
        case .picked: FileScopeLabel.pickedFiles(counts.picked)
        case .shown: FileScopeLabel.shownFiles(counts.shown, of: counts.total)
        }
    }

    static func copiedEditGroups(in workspace: Workspace) -> Set<RecipeGroup> {
        guard case let .success(copy) = EditClipboard.shared.load() else { return [] }
        return workspace.batchCopiedEditGroups.intersection(copy.recipe.groups)
    }

    static func availability(
        workspace: Workspace,
        targets: [URL],
        clipboard: EditClipboard,
        session: BatchApplySessionStore
    ) -> ActionAvailability {
        let summary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        let kindReason: String? = switch workspace.batchApplyKind {
        case .enhance:
            workspace.batchEnhanceUnavailableReason
        case .copiedEdits:
            if clipboard.applying || session.running {
                "Wait for the paste to finish."
            } else if !workspace.canPasteEdits {
                "Copy a file’s edits first."
            } else if copiedEditGroups(in: workspace).isEmpty {
                "Tick at least one edit group."
            } else {
                nil
            }
        case .recipe:
            workspace.workflow.batchRecipe == nil
                ? "Choose a recipe, or save one from the current file."
                : (workspace.workflow.batchRecipeGroups.isEmpty ? "Tick at least one group." : nil)
        case .match:
            switch workspace.batchMatchSubMode {
            case .colour:
                if workspace.shotMatchState.isRunning {
                    "Wait for Shot Match to finish."
                } else if workspace.selection == nil {
                    "Show the reference file in the preview first."
                } else {
                    nil
                }
            case .audio:
                if workspace.batchEnhance.running {
                    "Wait for Enhance to finish."
                } else if workspace.automation.running {
                    "Wait for the running workflow to finish."
                } else {
                    nil
                }
            }
        }
        let noEligibleReason: String = switch workspace.batchApplyKind {
        case .copiedEdits: "Target another file besides the copy source to paste onto."
        case .enhance: "No target files have Enhance steps enabled in Settings."
        case .recipe: "No target files are compatible with the ticked recipe groups."
        case .match:
            workspace.batchMatchSubMode == .colour
                ? "Target at least one other file to match to the preview file."
                : "Target one or more videos to match audio."
        }
        return .firstBlocker([
            .when(!targets.isEmpty, disabledReason: emptyScopeReason(for: workspace.batchTargetScope)),
            .from(disabledReason: kindReason),
            .when(summary.eligibleCount > 0, disabledReason: noEligibleReason),
        ])
    }

    static func headerBlocker(
        workspace: Workspace,
        targets: [URL],
        clipboard: EditClipboard,
        session: BatchApplySessionStore
    ) -> (message: String, detail: String, sectionID: String?)? {
        guard let reason = availability(workspace: workspace, targets: targets, clipboard: clipboard, session: session).disabledReason else {
            return nil
        }
        // The buttons that fix an empty target sit right above, so the header states the reason without a link.
        if targets.isEmpty { return (reason, reason, nil) }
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

extension Workspace {
    /// Why Batch's main button can't run now. Nil: it can.
    var batchApplyUnavailableReason: String? {
        guard !isAnyBatchApplyRunning else { return "Wait for the running batch to finish." }
        let targets = batchTargetURLs
        if let reason = BatchApplyHelper.availability(workspace: self, targets: targets, clipboard: .shared,
                                                      session: .shared).disabledReason { return reason }
        let models = batchApplyModelPreflightReport(targets: targets)
        return models.isFullyBlocked ? models.headerSummary ?? "Download the required on-device model first." : nil
    }

    /// What Batch's main button does.
    func applyToBatchTargets() {
        BatchApplyHelper.runApply(workspace: self, targets: batchTargetURLs, clipboard: .shared, session: .shared)
    }
}

/// Pinned UXP-2 primary action header for Batch with inline Target Scope strip (Plan 116 §2.1).
/// Mounted pinned above the inspector scroll view by `WorkspacePane` when `workspace.batchSection == .batch`.
struct BatchPrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject private var clipboard = EditClipboard.shared
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var session = BatchApplySessionStore.shared

    init(workspace: Workspace, tutorials: GuidedTutorials) {
        self.workspace = workspace
        self.tutorials = tutorials
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private func primaryActionTitle(eligible: Int, modelReport: ModelPreflight.Report) -> String {
        if let partial = modelReport.partialActionTitle(verb: "Apply to") {
            return partial
        }
        let fileWord = eligible == 1 ? "file" : "files"
        switch workspace.batchApplyKind {
        case .enhance:
            return eligible == 0 ? "Enhance" : "Enhance \(eligible) \(fileWord)"
        case .copiedEdits:
            let groupCount = BatchApplyHelper.copiedEditGroups(in: workspace).count
            guard eligible > 0, groupCount > 0 else { return "Paste" }
            let groupWord = groupCount == 1 ? "Group" : "Groups"
            return "Paste \(groupCount) \(groupWord) to \(eligible) \(fileWord)"
        case .recipe:
            guard let recipe = workspace.workflow.batchRecipe, eligible > 0 else {
                return "Apply Recipe"
            }
            return "Apply “\(recipe.name)” to \(eligible) \(fileWord)"
        case .match:
            switch workspace.batchMatchSubMode {
            case .colour:
                let word = eligible == 1 ? "File" : "Files"
                return eligible == 0 ? "Match" : "Match \(eligible) \(word)"
            case .audio:
                return "Match Audio…"
            }
        }
    }

    private func primaryActionSymbol() -> String {
        switch workspace.batchApplyKind {
        case .enhance: "wand.and.rays"
        case .copiedEdits: "doc.on.clipboard"
        case .recipe: "checkmark.circle"
        case .match: workspace.batchMatchSubMode == .audio ? "waveform" : "rectangle.split.2x1"
        }
    }

    private func applyConsequenceLine(targets: [URL]) -> String {
        let targetSummary = workspace.batchApplyTargetSummary(for: workspace.batchApplyKind, targets: targets)
        let eligible = targetSummary.eligibleCount
        let scopeName: String = switch workspace.batchTargetScope {
        case .selected: eligible == 1 ? "selected file" : "selected files"
        case .picked: eligible == 1 ? "five-star file" : "five-star files"
        case .shown: eligible == 1 ? "shown file" : "shown files"
        }
        let what: String = switch workspace.batchApplyKind {
        case .enhance:
            "Enhance"
        case .copiedEdits:
            "Copied Edits"
        case .recipe:
            workspace.workflow.batchRecipe.map { "Recipe: \($0.name)" } ?? "Recipe"
        case .match:
            switch workspace.batchMatchSubMode {
            case .colour:
                workspace.selection.map { "Shot Match to \(workspace.mediaTitle($0))" } ?? "Shot Match"
            case .audio:
                "Match Audio"
            }
        }
        var line = "\(what) on \(eligible) \(scopeName)"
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
        let applyTitle = primaryActionTitle(eligible: targetSummary.eligibleCount, modelReport: applyModelReport)

        let applyBlockedReason: PrimaryActionHeader.BlockedReason? = {
            if let blocked = applyBlocked {
                return .init(message: blocked.message, detail: blocked.detail,
                             openFixingSection: blocked.sectionID.map { id in { workspace.openInspectorSection(id) } })
            }
            if applyModelReport.isFullyBlocked, let msg = applyModelReport.headerSummary {
                return .init(
                    message: msg,
                    detail: "Download the required on-device model in Settings › On-Device Models before applying."
                ) {
                    workspace.openInspectorSection("settings.models.available")
                }
            }
            return nil
        }()

        Group {
            if running {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    targetScopeStrip(disabled: true)
                    BatchApplyProgressRow(workspace: workspace)
                        .tutorialTarget(.apply)
                }
            } else {
                PrimaryActionHeader(
                    title: applyTitle,
                    systemImage: primaryActionSymbol(),
                    shortcut: .applyBatch,
                    consequence: applyConsequenceLine(targets: targets),
                    blockedReason: applyBlockedReason,
                    identifier: "lutty.batch.primaryApply",
                    action: { workspace.applyToBatchTargets() }
                )
                .topAccessory {
                    targetScopeStrip(disabled: false)
                }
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

    /// Compact 1-line inline Target Scope strip (Plan 116 §2.1): replaces the 200-line `batch.selection` section.
    @ViewBuilder
    private func targetScopeStrip(disabled: Bool) -> some View {
        let counts = workspace.fileScopeCounts
        let hidden = workspace.batchTargetScope == .selected ? workspace.hiddenSelectionCount : 0
        let choices = BatchTargetScope.allCases.map { scope in
            LuttyChoice(scope, BatchApplyHelper.scopeLabel(for: scope, workspace: workspace))
        }

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                LuttyPicker(
                    "Target",
                    selection: $workspace.batchTargetScope,
                    choices: choices,
                    showsTitle: false
                )
                .disabled(disabled)
                .accessibilityLabel("Target Scope")
                .optionTooltip("Target Scope", detail: "The files that Batch’s actions change.")
                .accessibilityIdentifier("lutty.batch.targetScope")

                // With nothing selected, the files menu and Select Shown are the way in.
                if !BatchApplyHelper.targets(in: workspace).isEmpty {
                    LuttyTitleMenu(
                        "Select…",
                        detail: "Quickly select shown files, five-star files, all files, toggle current, clear selection, or show the Media Tray.",
                        accessibilityLabel: "Select files"
                    ) {
                        Button("Select Shown (\(counts.shown))") {
                            workspace.batchTargetScope = .selected
                            workspace.selectShown()
                        }
                        .disabled(workspace.visibleMedia.isEmpty)

                        Button("Select Five Stars (\(counts.picked))") {
                            workspace.batchTargetScope = .selected
                            workspace.selectPicks()
                        }
                        .disabled(counts.picked == 0)

                        Button("Select All (\(counts.total))") {
                            workspace.batchTargetScope = .selected
                            workspace.batchSelection = Set(workspace.pictures)
                        }
                        .disabled(workspace.media.isEmpty || counts.selected == counts.total)

                        if let current = workspace.selection {
                            let member = workspace.batchSelection.contains(current)
                            Button(member ? "Remove Current from Selection" : "Add Current to Selection") {
                                workspace.batchTargetScope = .selected
                                workspace.toggleSelection(current, extends: false)
                            }
                        }

                        Divider()

                        Button("Clear Selection", action: workspace.clearSelection)
                            .disabled(counts.selected == 0)

                        if workspace.columnRegions.selectorCollapsed {
                            Divider()
                            Button("Show Media Tray") {
                                workspace.showLayoutRegion(.selector)
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(disabled)
                    .accessibilityIdentifier("lutty.batch.selectMenu")
                }
            }

            if !disabled, BatchApplyHelper.targets(in: workspace).isEmpty {
                emptyTargetActions(counts: counts)
            }

            if hidden > 0 {
                HStack(spacing: 6) {
                    Label(
                        "\(hidden) selected \(hidden == 1 ? "file" : "files") hidden by filters",
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button("Clear Filters", action: workspace.clearAllMediaFilters)
                        .buttonStyle(LuttyLinkButtonStyle())
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.batch.hiddenSelectionWarning")
            }
        }
    }
}

private extension BatchPrimaryActionHeader {
    /// Every way out of an empty target, each doing what it says.
    @ViewBuilder func emptyTargetActions(counts: FileScopeCounts) -> some View {
        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            switch workspace.batchTargetScope {
            case .selected:
                if counts.shown > 0 {
                    LuttyIconButton(title: "Select Shown (\(counts.shown))", systemImage: "checklist",
                                    detail: "Select the \(counts.shown) files shown in the Media Tray.",
                                    shortcut: .selectVisible, showsTitle: true,
                                    action: workspace.selectShown)
                }
            case .picked:
                LuttyIconButton(title: "Open Cull", systemImage: "star",
                                detail: "Go through the files one by one and give the good ones five stars.",
                                shortcut: .toggleCullMode,
                                showsTitle: true) { workspace.setCullMode(true) }
            case .shown:
                if workspace.activeFiltersIncludeCull {
                    LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                    detail: "Show every file again.", showsTitle: true,
                                    action: workspace.clearAllMediaFilters)
                }
            }
        }
        .accessibilityIdentifier("lutty.batch.emptyTargetActions")
    }
}

/// Unified in-place progress + Cancel row for every Batch Apply kind (`UX-286`, Plan 116 §2.1).
struct BatchApplyProgressRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session = BatchApplySessionStore.shared

    var body: some View {
        let enhance = workspace.batchEnhance
        let shotMatchPhase = workspace.shotMatchState.phase
        let done: Int = {
            if enhance.running { return enhance.done }
            if case .matchingBatch(let completed, _) = shotMatchPhase { return completed }
            if session.running { return session.done }
            return 0
        }()
        let total: Int = {
            if enhance.running { return max(enhance.total, 1) }
            if case .matchingBatch(_, let count) = shotMatchPhase { return max(count, 1) }
            if session.running { return max(session.total, 1) }
            return max(workspace.batchTargetURLs.count, 1)
        }()
        let isMatching = {
            if case .matchingBatch = shotMatchPhase { return true }
            return false
        }()
        let verb = isMatching ? "Matching…" : "Applying…"
        let label = "\(verb) \(min(done + 1, total)) of \(total)"

        HStack(spacing: 8) {
            if enhance.running || session.running || isMatching {
                ProgressView(value: Double(done), total: Double(total))
                    .frame(maxWidth: 110)
                    .accessibilityLabel("Applying batch operation")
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
                detail: "Cancel this batch operation. No files will be changed.",
                showsTitle: true,
                action: workspace.cancelActiveBatchApply
            )
            .accessibilityIdentifier("lutty.batch.applyCancel")
        }
    }
}

/// Streamlined Batch inspector (Plan 116 §2.1): Act Once across the target scope via Enhance, Copied Edits, Recipe, or Match,
/// with a quiet footer handoff to unified Export. Zero Media/Export/Workflow duplication.
struct BatchPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var clipboard = EditClipboard.shared
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var session = BatchApplySessionStore.shared
    @StateObject private var audioMatch = BatchAudioMatchController()
    @StateObject private var localState = LocalState()

    @MainActor
    private final class LocalState: ObservableObject {
        @Published var showEnhanceSteps = false
        @Published var savedAutoBiasCount = 0

        func refreshAutoBiasCount() {
            Task { [weak self] in
                let count = await Task.detached(priority: .utility) {
                    (try? AutoBiasStore.shared.entries().count { $0.strength > 0 }) ?? 0
                }.value
                self?.savedAutoBiasCount = count
            }
        }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    private var applyHeaderDetail: String {
        switch workspace.batchApplyKind {
        case .enhance: "Enhance"
        case .copiedEdits: "Copied Edits"
        case .recipe: workspace.workflow.batchRecipe.map { "Recipe: \($0.name)" } ?? "Recipe"
        case .match: workspace.batchMatchSubMode == .colour ? "Match · Colour" : "Match · Audio"
        }
    }

    private var targets: [URL] { BatchApplyHelper.targets(in: workspace) }

    var body: some View {
        // The pinned `BatchPrimaryActionHeader` (including Target Scope strip) sits directly above the scroll view in `WorkspacePane`.
        LuttyDisclosure("Apply", id: "batch.apply", detail: applyHeaderDetail, revealed: expects { step in
            if case .applyKind = step { return true }
            return step == .apply
        }) { applySection }
            .paletteTarget(.batchApply)
            .onAppear {
                localState.refreshAutoBiasCount()
            }
            .onReceive(NotificationCenter.default.publisher(for: .luttyAutoBiasStoreDidChange)) { _ in
                localState.refreshAutoBiasCount()
            }
            .onChange(of: session.openAudioMatchToken) { _, _ in
                let currentTargets = targets
                guard !currentTargets.isEmpty else { return }
                if workspace.batchTargetScope != .selected {
                    workspace.batchSelection = Set(currentTargets)
                }
                audioMatch.open(workspace: workspace)
            }
            .sheet(isPresented: $audioMatch.isPresented) {
                BatchAudioMatchSheet(workspace: workspace, controller: audioMatch)
            }
    }

    private func expects(_ matches: (TutorialTarget) -> Bool) -> Bool {
        tutorials.expected.map(matches) ?? false
    }

    private func expectedTarget(_ matches: (TutorialTarget) -> Bool) -> TutorialTarget? {
        tutorials.expected.flatMap { matches($0) ? $0 : nil }
    }

    // MARK: - Apply (`Enhance | Copied Edits | Recipe | Match`)

    @ViewBuilder private var applySection: some View {
        LuttySegments(
            title: "What",
            selection: Binding(
                get: { workspace.batchApplyKind },
                set: { kind in
                    workspace.batchApplyKind = kind
                    tutorials.perform(.applyKind(kind))
                }
            ),
            choices: BatchApplyKind.visibleCases.map { .init($0, $0.segmentTitle) },
            showsTitle: true,
            detail: { $0.tooltipDetail }
        )
        .disabled(workspace.isAnyBatchApplyRunning)
        .tutorialTarget(expectedTarget { if case .applyKind = $0 { true } else { false } })

        switch workspace.batchApplyKind {
        case .enhance:
            enhanceControls
        case .copiedEdits:
            copiedEditsControls
        case .recipe:
            recipeControls
        case .match:
            matchControls
        }

        // The pinned header holds Apply and says why when it can't run.
        if !targets.isEmpty { exportHandoffFooter }
    }

    // MARK: 1. Enhance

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

        VStack(alignment: .leading, spacing: 6) {
            Text(willRunSummary)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)

            if localState.savedAutoBiasCount > 0 {
                Label(
                    "Includes Remembered Tweaks (\(localState.savedAutoBiasCount) saved)",
                    systemImage: "person.crop.circle.badge.checkmark"
                )
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.accent)
            }

            HStack(spacing: 10) {
                Button {
                    localState.showEnhanceSteps.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: localState.showEnhanceSteps ? "chevron.down" : "chevron.right")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("Choose Steps")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                    }
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip("Choose Steps",
                               detail: "Turn corrections on or off for photos and videos. Enhance uses the same steps everywhere.")
                .accessibilityValue(localState.showEnhanceSteps ? "Expanded" : "Collapsed")

                Spacer(minLength: 4)

                LuttyIconButton(
                    title: "Update Remembered Tweaks",
                    systemImage: "arrow.triangle.2.circlepath",
                    detail: "Copies your latest remembered tweaks onto target files that use Normalise Source. One Undo restores them all.",
                    showsTitle: true
                ) {
                    workspace.updatePersonalAuto(for: targets, scope: .batch)
                }
                .disabled(targets.isEmpty || workspace.isAnyBatchApplyRunning || workspace.personalAutoBatchUpdating)
            }

            if let batchSummary = workspace.personalAutoBatchSummary {
                LuttyRowNote(batchSummary)
            }

            if localState.showEnhanceSteps {
                VStack(alignment: .leading, spacing: 8) {
                    enhanceStepGroup(title: "Photos", video: false)
                    LuttyDivider()
                    enhanceStepGroup(title: "Videos", video: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .luttyFormControls()
            }
        }

        if let summary = state.summary, !state.running {
            LuttyRowNote(summary).accessibilityIdentifier("lutty.batch.enhanceSummary")
        }
    }

    private func enhanceStepGroup(title: String, video: Bool) -> some View {
        let offered = EnhanceStep.offered(video: video)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
            ForEach(offered, id: \.self) { step in
                Toggle(step.displayTitle, isOn: Binding(
                    get: { (video ? settings.enhanceVideoSteps : settings.enhanceStillSteps).contains(step) },
                    set: { on in
                        var chosen = Set(video ? settings.enhanceVideoSteps : settings.enhanceStillSteps)
                        if on { chosen.insert(step) } else { chosen.remove(step) }
                        let ordered = offered.filter(chosen.contains)
                        if video {
                            settings.enhanceVideoSteps = ordered
                        } else {
                            settings.enhanceStillSteps = ordered
                        }
                    }
                ))
                .font(LuttyTheme.secondaryFont)
            }
        }
    }

    // MARK: 2. Copied Edits

    @ViewBuilder
    private var copiedEditsControls: some View {
        let _ = clipboard.pasteboardChangeCount
        let loadResult = clipboard.load()

        if case let .success(copy) = loadResult {
            let offered = RecipeGroup.allCases.filter { copy.recipe.groups.contains($0) }
            let active = workspace.batchCopiedEditGroups.intersection(copy.recipe.groups)
            VStack(alignment: .leading, spacing: 8) {
                if let sourceTitle = copy.sourceTitle {
                    Text("Copied from \(sourceTitle)")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                LuttyRowNote(
                    active.isEmpty
                        ? "Tick at least one edit group below to paste onto target files."
                        : "Will paste \(EditClipboard.names(active)) onto target files (source file skipped)."
                )

                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(offered, id: \.self) { group in
                        let selected = workspace.batchCopiedEditGroups.contains(group)
                        Button {
                            if selected {
                                workspace.batchCopiedEditGroups.remove(group)
                            } else {
                                workspace.batchCopiedEditGroups.insert(group)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: selected ? "checkmark" : "plus")
                                    .font(LuttyTheme.microFont.weight(.semibold))
                                    .accessibilityHidden(true)
                                Text(EditClipboard.shortTitle(group))
                                    .font(LuttyTheme.captionFont.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background {
                                LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.badgeCornerRadius)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(group.title)
                        .accessibilityValue(selected ? "Included" : "Not included")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .optionTooltip(group.title, detail: group.summary)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.batch.copiedGroups")
            }
        } else {
            LuttyRowNote("Copy the edits of the current file, then paste chosen groups onto your target files.")
        }

        HStack(spacing: LuttyTheme.rowSpacing) {
            LuttyIconButton(
                title: "Copy Current",
                systemImage: "doc.on.doc",
                detail: workspace.selection == nil
                    ? "Show a file in the preview to copy its edits."
                    : "Copy the edits of the file in the preview.",
                shortcut: .copyEdits,
                showsTitle: true
            ) {
                workspace.copyEdits()
            }
            .disabled(workspace.selection == nil)

            LuttyIconButton(
                title: "Paste Special…",
                systemImage: "list.bullet.clipboard",
                detail: "Inspect per-group details and paste copied edits onto the target files. One Undo restores every file.",
                shortcut: .pasteEditsSpecial,
                showsTitle: true
            ) {
                workspace.pasteEditsSpecial(to: Set(targets))
            }
            .disabled(targets.isEmpty || !workspace.canPasteEdits)
        }
    }

    // MARK: 3. Recipe

    @ViewBuilder
    private var recipeControls: some View {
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
    }

    // MARK: 4. Match (Colour Shot Match | Audio Match)

    @ViewBuilder
    private var matchControls: some View {
        LuttySegments(
            title: "Match",
            selection: $workspace.batchMatchSubMode,
            choices: BatchMatchSubMode.allCases.map { .init($0, $0.rawValue) },
            showsTitle: true,
            symbol: { $0 == .colour ? "rectangle.split.2x1" : "waveform" },
            detail: { mode in
                switch mode {
                case .colour: "Colour (Shot Match) — match exposure and colour of target files to a reference frame."
                case .audio: "Audio (Match Audio) — measure target videos and match loudness, noise floor and tone."
                }
            }
        )
        .disabled(workspace.isAnyBatchApplyRunning)
        .accessibilityIdentifier("lutty.batch.matchSubMode")

        switch workspace.batchMatchSubMode {
        case .colour:
            colourMatchControls
        case .audio:
            audioMatchControls
        }
    }

    @ViewBuilder
    private var colourMatchControls: some View {
        let state = workspace.shotMatchState
        let targetSet = Set(targets)
        let active = workspace.selection
        let others = active.map { hero in targetSet.filter { $0 != hero }.count } ?? 0

        VStack(alignment: .leading, spacing: 8) {
            if let active {
                LuttyRowNote(
                    others > 0
                        ? "Reference: \(workspace.mediaTitle(active)). Matching \(others) other \(others == 1 ? "file" : "files") — each gets an editable Match Layer, one Undo restores all."
                        : "Reference: \(workspace.mediaTitle(active)). Target at least one other file to match to it, or pick an external still below."
                )
            } else {
                LuttyRowNote("Show a reference file in the preview to match target files to it, or match to an external still below.")
            }

            HStack(spacing: 8) {
                LuttyIconButton(
                    title: "Match to Still…",
                    systemImage: "photo.on.rectangle",
                    detail: "Choose an external still image and match every target file to it.",
                    showsTitle: true
                ) {
                    guard let url = Workspace.chooseMatchReferenceStill() else { return }
                    workspace.matchSelectedMedia(to: .file(url: url), targets: targetSet)
                }
                .disabled(targets.isEmpty || state.isRunning)

                LuttyIconButton(
                    title: "Clear Match",
                    systemImage: "xmark.circle",
                    detail: "Remove the clip-level Match Layer from every target file. One Undo restores them.",
                    showsTitle: true
                ) {
                    workspace.removeShotMatchFromSelection(targetSet)
                }
                .disabled(targets.isEmpty || state.isRunning)
            }

            if let error = state.batchErrorMessage, !state.isRunning {
                LuttyBanner(severity: .warning, message: error, dismissal: .dismiss {
                    workspace.shotMatchState.batchErrorMessage = nil
                })
            } else if let summary = state.batchLastSummary, !state.isRunning {
                Text(summary)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.batch.matchSummary")
            }
        }
    }

    @ViewBuilder
    private var audioMatchControls: some View {
        let selected = targets
        let videos = selected.filter(GradeEngine.isVideo).count
        let stills = selected.count - videos
        let countLine: String = {
            let base = videos == 0 ? "No videos in target scope" : "\(videos) target \(videos == 1 ? "video" : "videos")"
            return stills > 0 ? "\(base) · \(stills) \(stills == 1 ? "photo" : "photos") skipped" : base
        }()

        VStack(alignment: .leading, spacing: 6) {
            Text(countLine)
                .font(LuttyTheme.bodyFont.weight(.medium))
                .accessibilityIdentifier("lutty.batch.audioCount")

            LuttyRowNote("Measures loudness, rumble, noise floor and EQ across target videos so clips sound consistent. One Undo restores every clip.")

            if let summary = audioMatch.lastSummary, audioMatch.lastSummarySelection == Set(selected) {
                LuttyRowNote("Last match: " + summary)
                    .accessibilityIdentifier("lutty.batch.matchAudioSummary")
            }
        }
    }

    // MARK: - Quiet Footer Handoff to Export (Plan 116 §2.1 #3)

    private var exportHandoffFooter: some View {
        let targetCount = targets.count
        let scopeTitle: String = switch workspace.batchTargetScope {
        case .selected: "Export Selected (\(targetCount))"
        case .picked: "Export Five Stars (\(targetCount))"
        case .shown: "Export Shown (\(targetCount))"
        }

        return VStack(alignment: .leading, spacing: 6) {
            LuttyDivider()
            HStack(spacing: 4) {
                Text("Ready to export?")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Button("→ \(scopeTitle)") {
                    let scope: AppExportScope = switch workspace.batchTargetScope {
                    case .selected: .selected
                    case .picked: .picked
                    case .shown: .filtered
                    }
                    workspace.openExport(once: scope)
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip(
                    scopeTitle,
                    detail: "Switch to Export with \(BatchApplyHelper.scopeLabel(for: workspace.batchTargetScope, workspace: workspace)) active."
                )
                .accessibilityIdentifier("lutty.batch.exportHandoff")
            }
            .padding(.top, 2)
        }
    }
}
