import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyGeneration

/// Top-level `Cloud AI` inspector (Plan 116, Plan 131). Shows a zero-network setup card until Cloud AI is enabled and
/// connected, then follows the masthead `Generate | Edit` sub-tabs: `Generate` renders collapsible `Video` and `Image`
/// composer sections, while `Edit` renders the Cloud Edit workflow (`Source Media`, `Prompt`, `Model & Options`),
/// followed by `Generated Outputs` when outputs exist and the pinned bottom action bar (`Review Cloud Cost…`).
struct GenerationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    /// Opens Settings ▸ Cloud AI. WorkspaceView supplies it, because it owns the Settings section.
    var openModelSettings: (() -> Void)?
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var sheet: SettingsSheet?
    }

    private enum SettingsSheet: String, Identifiable {
        case key, budget, suggestedBudget
        var id: Self { self }
    }

    private var isCloudReady: Bool {
        settings.cloudAIEnabled && model.hasCredential
    }

    private var isOutOfCredit: Bool {
        guard model.hasCredential, let remaining = model.keyUsage?.remainingUSD else { return false }
        return remaining <= 0
    }

    /// The limit is what a person can act on here, so the strip leads with it.
    private var liveStatusSummary: String {
        if !model.waiting.isEmpty { return GenerationNotice.checkingTitle(model.waiting.count) }
        return model.budget.spentText(model.periodSpendUSD)
    }

    private var liveStatusTooltip: String {
        var lines = ["Spent from Lutty: \(model.budget.spentText(model.periodSpendUSD))."]
        if let cap = model.budget.perJobUSD {
            lines.append("Your limit for one request is \(GenerationMoney.text(cap, rounding: .down)).")
        }
        if let remaining = model.keyUsage?.remainingUSD {
            lines.append("Your OpenRouter key has \(GenerationMoney.text(remaining, rounding: .down)) left.")
        }
        return lines.joined(separator: " ")
    }

    private func perform(_ action: GenerationNotice.Action) {
        switch action {
        case .tryAgain: model.retryNotice()
        case .replaceKey: presentation.sheet = .key
        case .chooseModel: GenerationReviewButton.openModels(for: model.activeDraft)
        case .changeLimit: presentation.sheet = .budget
        case .checkOnOpenRouter: OpenRouterPage.activity.open()
        case .addCredit: OpenRouterPage.credits.open()
        case .turnOnCloudAI:
            model.clearNotice()
            settings.cloudAIEnabled = true
        case .reviewAgain: model.review(folder: workspace.currentFolder)
        }
    }

    private func openCloudAISettings() {
        workspace.requestedSettingsSection = .ai
        workspace.page = .settings
    }

    var body: some View {
        Group {
            if !isCloudReady {
                // section-inventory: header. Zero-network Cloud AI setup card shown when disabled or disconnected.
                setupCard
                if !model.jobs.isEmpty {
                    jobControls
                }
            } else {
                // section-inventory: header. Slim live OpenRouter status strip and notices.
                pinnedTopHeader
                if model.section == .edit {
                    cleanupControls
                } else {
                    VideoGenerateSection(
                        workspace: workspace,
                        model: model,
                        draft: model.draft(.video),
                        chooseModels: chooseModels(for: model.draft(.video))
                    )
                    ImageGenerateSection(
                        workspace: workspace,
                        model: model,
                        draft: model.draft(.image),
                        chooseModels: chooseModels(for: model.draft(.image))
                    )
                }
                if !model.jobs.isEmpty {
                    jobControls
                }
                // section-inventory: header. Persistent destination summary and Review Cloud Cost action bar.
                GenerationReviewButton(workspace: workspace, model: model, draft: model.activeDraft)
            }
        }
        .foregroundStyle(LuttyTheme.primary)
        .onAppear { workspace.connectCloudAICallbacks() }
        .task {
            workspace.connectCloudAICallbacks()
            if !workspace.isCaptureSession { await model.open() }
        }
        // Focus Prompt, a Cloud Edit preset or the shortcut opens the prompt's section, as a choice made for the
        // person; the field takes focus once it is mounted.
        .onChange(of: model.focusRequest) {
            if model.section == .edit || model.activeDraft.cleanup {
                LuttySectionRegistry.open("generation.prompt")
            } else {
                LuttySectionRegistry.open(model.mode == .video ? "generation.video" : "generation.image")
            }
        }
        .sheet(item: $presentation.sheet) { active in
            switch active {
            case .key: GenerationKeySheet(model: model)
            case .budget: GenerationBudgetSheet(model: model)
            case .suggestedBudget: GenerationBudgetSheet(model: model, suggestsLimit: true)
            }
        }
        .sheet(isPresented: Binding(get: { model.quote != nil }, set: { if !$0 { model.quote = nil } })) {
            if let quote = model.quote {
                GenerationReviewSheet(
                    quote: quote,
                    modelName: modelName(quote.request.modelID),
                    model: model,
                    submit: model.submit
                )
            }
        }
    }

    /// The name the model's tile shows, for the review sheet, which also keeps the ID.
    private func modelName(_ id: String) -> String? {
        for draft in model.allDrafts {
            if let details = draft.details, details.id == id { return details.name }
            if let entry = draft.catalog.first(where: { $0.id == id }) { return entry.name }
        }
        return nil
    }

    // MARK: Zero-Network Setup Card

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(spacing: 6) {
                    Image(systemName: "cloud")
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.railAccent(for: .generation))
                        .accessibilityHidden(true)
                    Text("Cloud AI")
                        .font(LuttyTheme.sectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    Text("Paid service")
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.railAccent(for: .generation))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .fill(LuttyTheme.railAccent(for: .generation).opacity(0.14))
                        }
                }
                Text("Make or edit pictures and video with online models, through a paid service called OpenRouter. Nothing leaves this Mac until you turn this on and approve a cost.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.hasCredential && !settings.cloudAIEnabled {
                    Text("Your OpenRouter key is saved. Cloud AI is off.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LuttyFlowLayout(spacing: 8, rowSpacing: 8) {
                    if model.hasCredential && !settings.cloudAIEnabled {
                        LuttyIconButton(
                            title: "Turn On Cloud AI",
                            systemImage: "cloud",
                            detail: "Lutty will contact OpenRouter to check your key and load models and prices. No pictures are sent.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            settings.cloudAIEnabled = true
                        }
                        .accessibilityIdentifier("lutty.generation.enableCloudAI")
                    } else {
                        LuttyIconButton(
                            title: "Connect OpenRouter…",
                            systemImage: "key",
                            detail: "Add your key, choose a monthly limit, and decide whether to turn on Cloud AI.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            presentation.sheet = .key
                        }
                        .accessibilityIdentifier("lutty.generation.connectOpenRouter")
                    }
                    LuttyIconButton(
                        title: "Cloud AI Settings…",
                        systemImage: "gearshape",
                        detail: "Change your key, limits, privacy and which models are shown.",
                        showsTitle: true
                    ) {
                        openCloudAISettings()
                    }
                    .accessibilityIdentifier("lutty.generation.openSettings")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.generation.setupCard")

            GenerationNoticeBanner(model: model, perform: perform)
        }
    }

    // MARK: Pinned Top Header

    private var pinnedTopHeader: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Image(systemName: "cloud")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(isOutOfCredit ? LuttyTheme.warning : LuttyTheme.railAccent(for: .generation))
                    .accessibilityHidden(true)
                Text(liveStatusSummary)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(isOutOfCredit ? LuttyTheme.warning : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip("Cloud AI Spending", detail: liveStatusTooltip)
                    .accessibilityLabel("Cloud AI spending")
                    .accessibilityValue(liveStatusSummary)
                Spacer(minLength: 4)
                if model.working {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Working")
                }
                if model.budget.periodUSD == nil {
                    Button("Set Limit…") { presentation.sheet = .suggestedBudget }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .accessibilityLabel("Set Monthly Limit")
                        .accessibilityIdentifier("lutty.generation.setLimit")
                        .optionTooltip("Set Limit…", detail: "No monthly limit is set. Choose the most Lutty may spend in 30 days.")
                }
                Button("Settings…") {
                    openCloudAISettings()
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .font(LuttyTheme.captionFont.weight(.medium))
                .accessibilityLabel("Cloud AI Settings")
                .accessibilityIdentifier("lutty.generation.statusSettings")
                .optionTooltip("Cloud AI Settings…", detail: "Change your key, limits, privacy and which models are shown.")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.generation.statusStrip")

            statusBanner
        }
    }

    @ViewBuilder private var statusBanner: some View {
        if isOutOfCredit {
            LuttyBanner(
                severity: .warning,
                message: "Your OpenRouter key has nothing left to spend.",
                actionTitle: GenerationNotice.Action.addCredit.title,
                action: { OpenRouterPage.credits.open() },
                dismissal: .whileTrue("Clears when the key has credit.")
            )
            .accessibilityIdentifier("lutty.generation.budgetBanner")
        } else {
            GenerationNoticeBanner(model: model, perform: perform)
        }
    }

    // MARK: Composer

    /// Unified Prompt + Model & Options composer shared by Image, Video, and Cloud Edit modes.
    private func composerBody(_ draft: GenerationDraft) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Prompt", id: "generation.prompt",
                            detail: draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "Ready") {
                if draft.cleanup {
                    cleanupPresetsMenu
                }
                GenerationPromptField(
                    workspace: workspace,
                    model: model,
                    draft: draft,
                    title: draft.cleanup ? "Cloud Edit instructions" : "Describe what to make",
                    height: GenerationPromptField.promptHeight
                )
                if !draft.cleanup {
                    GenerationReferences(workspace: workspace, model: model, draft: draft)
                }
            }
            .resetAction(title: "Clear Prompt",
                         detail: "Clear the prompt text.",
                         disabled: draft.prompt.isEmpty) {
                draft.prompt = ""
            }
            GenerationModelShelfGrid(workspace: workspace, model: model, draft: draft,
                                     chooseModels: chooseModels(for: draft))
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(draft.cleanup ? "Cloud Edit" : "Create \(draft.kind.title)")
        .accessibilityIdentifier("lutty.generation.actions")
    }

    /// Choose Models opens Settings ▸ Cloud AI with the draft's model group open, as a choice made for the person.
    private func chooseModels(for draft: GenerationDraft) -> (() -> Void)? {
        let group = "settings.ai.\(GenerationShelf.forDraft(draft).rawValue)"
        return {
            LuttySectionRegistry.open(group)
            if let openModelSettings {
                openModelSettings()
            } else {
                openCloudAISettings()
            }
        }
    }

    // MARK: Cloud Edit Source Media

    private var sourceMediaDetail: String? {
        guard let source = model.cleanupSource else { return "Choose media" }
        return source.file.lastPathComponent
    }

    @ViewBuilder private var cleanupControls: some View {
        LuttyDisclosure(
            "Source Media",
            id: "generation.source",
            detail: sourceMediaDetail,
            revealed: model.cleanupSource == nil || model.cleanupDraft.references.isEmpty
        ) {
            cleanupSourceControls
        }
        // Edit works on the selected file, and follows the selection until the instructions are the person's own.
        // Loading a file here uploads nothing.
        .task(id: FollowedFile(workspace)) {
            // A video is loaded once its length is known, so the frame is read at the right time.
            guard !workspace.isVideo || workspace.sourceDuration > 0 else { return }
            if model.shouldFollowSelection(workspace.selection) { workspace.openCloudEdit() }
        }
        if model.cleanupSource != nil, !model.cleanupDraft.references.isEmpty {
            composerBody(model.cleanupDraft)
                .id(model.cleanupTarget)
        }
    }

    /// The selected file and, for a video, its length once Lutty has opened it.
    private struct FollowedFile: Hashable {
        let file: URL?
        let duration: Double

        @MainActor init(_ workspace: Workspace) {
            file = workspace.selection
            duration = workspace.sourceDuration
        }
    }

    /// The photo, frame or clip for Cloud Edit, or what to do when there is none.
    @ViewBuilder private var cleanupSourceControls: some View {
        if let source = model.cleanupSource {
            let sourceTitle: String = if source.isVideo, let frame = source.frame {
                "\(source.file.lastPathComponent) · \(Self.formatFrameTime(frame.seconds))"
            } else {
                source.file.lastPathComponent
            }
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                Label("Editing \(sourceTitle)", systemImage: source.isVideo ? "film" : "photo")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .optionTooltip(sourceTitle, detail: source.file.path)
                if workspace.selection != source.file || model.cleanupTarget == .frame
                    || workspace.columnRegions.selectorCollapsed {
                    HStack(spacing: 6) {
                        if workspace.selection != source.file {
                            switchToSelection(from: source.file)
                        } else if model.cleanupTarget == .frame {
                            useCurrentFrame
                        }
                        if workspace.columnRegions.selectorCollapsed {
                            chooseMediaButton
                        }
                    }
                }
                if source.isVideo {
                    LuttySegments(
                        title: "Cloud Edit upload",
                        selection: Binding(
                            get: { model.cleanupTarget },
                            set: { target in
                                let available = target == .frame ? source.frame != nil : source.isMP4
                                if available { model.selectCleanupTarget(target) }
                            }
                        ),
                        choices: [
                            .init(.frame, GenerationWorkspace.CleanupTarget.frame.title),
                            .init(.clip, GenerationWorkspace.CleanupTarget.clip.title),
                        ],
                        showsTitle: true,
                        symbol: { $0 == .frame ? "viewfinder" : "film" },
                        detail: { target in cleanupVideoNote(source, for: target) }
                    )
                    LuttyRowNote(cleanupVideoNote(source, for: model.cleanupTarget), font: LuttyTheme.captionFont)
                } else {
                    LuttyRowNote("This photo is sent only after you approve the cost.", font: LuttyTheme.captionFont)
                }
            }
        } else if workspace.media.isEmpty {
            LuttyEmptyState("Open a photo or video to edit it with an online model.",
                            systemImage: Page.media.icon) {
                LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon,
                                detail: "Switch to the Media tab to open photos or videos.",
                                shortcut: .mediaTab, showsTitle: true) {
                    workspace.page = .media
                }
            }
        } else {
            LuttyEmptyState("Select a photo or video to edit it with an online model.",
                            systemImage: "photo.badge.plus") {
                HStack(spacing: 6) {
                    useSelection
                    if workspace.columnRegions.selectorCollapsed {
                        chooseMediaButton
                    }
                }
            }
        }
    }

    private var chooseMediaButton: some View {
        LuttyIconButton(
            title: "Choose Media…",
            systemImage: "photo.on.rectangle",
            detail: "Open the shared media tray in place to pick a photo or video.",
            showsTitle: true
        ) {
            workspace.showLayoutRegion(.selector)
        }
    }

    private static func formatFrameTime(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }

    private var cleanupPresetsMenu: some View {
        LuttyTitleMenu(
            "Presets",
            systemImage: "sparkles",
            detail: "Fill the prompt with a Cloud Edit starting instruction."
        ) {
            cleanupPresetItem("Denoise", symbol: "sparkles", mode: .denoise)
            cleanupPresetItem("Restore Colour", symbol: "circle.lefthalf.filled", mode: .color)
            cleanupPresetItem("Custom", symbol: "square.and.pencil", mode: .custom)
        }
        .fixedSize()
    }

    private func cleanupPresetItem(_ title: String, symbol: String, mode: GenerationCleanupMode) -> some View {
        let draft = model.cleanupDraft
        let prompt = mode.prompt(for: draft.kind)
        return Button {
            draft.prompt = prompt
            model.activate(draft)
            model.focusPrompt()
        } label: {
            Label(title, systemImage: symbol)
        }
    }

    private var useSelection: some View {
        LuttyIconButton(
            title: "Use Current File",
            systemImage: "photo.badge.plus",
            detail: workspace.selection == nil
                ? "Select a photo or video in Media first."
                : "Load the current photo or video for Cloud Edit.",
            showsTitle: true
        ) {
            workspace.openCloudEdit()
        }
        .disabled(workspace.selection == nil)
    }

    private func switchToSelection(from current: URL) -> some View {
        LuttyIconButton(
            title: "Switch to This File",
            systemImage: "arrow.triangle.2.circlepath",
            detail: workspace.selection.map {
                "Edit \($0.lastPathComponent) instead of \(current.lastPathComponent). Your instructions stay."
            } ?? "Select a photo or video first.",
            showsTitle: true
        ) {
            workspace.openCloudEdit()
        }
        .disabled(workspace.selection == nil)
        .accessibilityIdentifier("lutty.generation.switchFile")
    }

    private var useCurrentFrame: some View {
        LuttyIconButton(
            title: "Use the Frame on Screen",
            systemImage: "viewfinder",
            detail: "Edit the frame at the playhead instead of the one named here.",
            showsTitle: true
        ) {
            workspace.openCloudEdit()
        }
    }

    private func cleanupVideoNote(_ source: GenerationWorkspace.CleanupSource,
                                  for target: GenerationWorkspace.CleanupTarget) -> String {
        switch target {
        case .image: return ""
        case .frame:
            return source.frame != nil
                ? "Sends this one frame as a picture, not the clip. To edit the whole clip, use an MP4 of up to 15 seconds and 50 MB."
                : "Move the playhead onto a frame first."
        case .clip:
            return source.isMP4
                ? "Sends the whole MP4, up to 15 seconds and 50 MB, with its sound and any location or camera details stored in it."
                : "To edit the whole clip, use an MP4 of up to 15 seconds and 50 MB."
        }
    }

    // MARK: Generated Outputs

    /// Compact output gallery for saved Cloud AI results; links to the unified Activity centre filtered to Cloud AI.
    private var jobControls: some View {
        LuttyDisclosure("Generated Outputs", id: "generation.jobs", detail: jobsDetail) {
            VStack(alignment: .leading, spacing: 10) {
                if let selected = model.selectedJob {
                    selectedJobSummary(selected)
                }
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.jobs) { job in
                        GenerationJobRow(workspace: workspace, model: model, job: job,
                                         selected: job.id == model.selectedJob?.id)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Generated outputs")
            }
            .accessibilityIdentifier("lutty.generation.outputs")
        }
        .accessory {
            Button("Show in Activity") {
                workspace.jobs.requestShowActivity(filter: .cloudAI)
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .accessibilityLabel("Open Cloud AI Activity")
            .accessibilityIdentifier("lutty.generation.openActivity")
            .optionTooltip("Show in Activity", detail: "See every Cloud AI job in Activity.")

            LuttyIconButton(title: "Refresh Outputs", systemImage: "arrow.clockwise",
                            detail: "Look again for results saved on this Mac.") {
                Task { await model.refreshJobs() }
            }
        }
        .paletteTarget(.generationJobs)
    }

    private var jobsDetail: String? {
        guard !model.jobs.isEmpty else { return nil }
        let active = model.jobs.filter {
            model.waiting.contains($0.id) || [.submitting, .pending, .running, .ready].contains($0.state)
        }.count
        return active > 0 ? "\(active) active · \(model.jobs.count)" : "\(model.jobs.count)"
    }

    @ViewBuilder
    private func selectedJobSummary(_ job: GenerationJob) -> some View {
        let index = job.resultFiles.indices.contains(model.selectedJobFileIndex) ? model.selectedJobFileIndex : 0
        let file = job.resultFiles.indices.contains(index) ? job.resultFiles[index] : job.resultFiles.first
        let hasFilePicker = job.resultFiles.count > 1
        let hasFilename = file != nil && job.state == .completed
        let hasCompletedActions = hasCompletedJobActions(job: job)
        let showsPreviewToggle = (workspace.showingGenerationJobPreview && workspace.selection != nil)
            || !workspace.showingGenerationJobPreview

        if hasFilePicker || hasFilename || hasCompletedActions || showsPreviewToggle {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if hasFilePicker || hasFilename {
                    HStack(spacing: 6) {
                        if let file, job.state == .completed {
                            Text(file.lastPathComponent)
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .optionTooltip(file.lastPathComponent, detail: file.path)
                        }
                        Spacer(minLength: 4)
                        if hasFilePicker {
                            filePicker(count: job.resultFiles.count, index: index)
                        }
                    }
                }
                if workspace.showingGenerationJobPreview && workspace.selection != nil {
                    HStack(spacing: 6) {
                        LuttyIconButton(title: "Show Library Media", systemImage: "photo.on.rectangle",
                                        detail: "Show the selected library file in the preview instead of this output.",
                                        showsTitle: true) {
                            model.clearJobPreview()
                        }
                    }
                } else if !workspace.showingGenerationJobPreview {
                    HStack(spacing: 6) {
                        LuttyIconButton(title: "Preview Output", systemImage: "eye",
                                        detail: "Show this generated output in the preview stage.",
                                        showsTitle: true) {
                            if workspace.playing { workspace.stopTransport() }
                            if workspace.multiPreviewEffective { workspace.setPreviewArrangement(.single) }
                            model.selectJobForPreview(job.id)
                        }
                    }
                }
                if hasCompletedActions {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { completedJobActions(job: job, file: file, showsTitles: true) }
                        HStack(spacing: 6) { completedJobActions(job: job, file: file, showsTitles: false) }
                    }
                }
                LuttyDivider()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }

    private func filePicker(count: Int, index: Int) -> some View {
        HStack(spacing: 4) {
            LuttyIconButton(title: "Previous File", systemImage: "chevron.left",
                            detail: "Show the previous output file from this job.") {
                model.selectedJobFileIndex = max(0, index - 1)
            }
            .disabled(index == 0)
            Text("\(index + 1) of \(count)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .lineLimit(1)
            LuttyIconButton(title: "Next File", systemImage: "chevron.right",
                            detail: "Show the next output file from this job.") {
                model.selectedJobFileIndex = min(count - 1, index + 1)
            }
            .disabled(index >= count - 1)
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func hasCompletedJobActions(job: GenerationJob) -> Bool {
        guard job.state == .completed else { return false }
        if job.resultFiles.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) { return true }
        if let folder = job.resultFiles.first?.deletingLastPathComponent(),
           FileManager.default.fileExists(atPath: folder.path) {
            return true
        }
        return false
    }

    @ViewBuilder
    private func completedJobActions(job: GenerationJob, file: URL?, showsTitles: Bool) -> some View {
        let existing = job.resultFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        let media = existing.filter(MediaFiles.isMedia)
        if !media.isEmpty {
            LuttyIconButton(title: "Show in Media", systemImage: "photo.on.rectangle",
                            detail: "Add the generated files to Media and select the output.", showsTitle: showsTitles) {
                model.clearJobPreview()
                workspace.add(media) {
                    if let first = media.first { workspace.select(first) }
                }
                workspace.page = .media
            }
            .accessibilityIdentifier("lutty.generation.showInMedia")
        }
        if let file, existing.contains(file), GradeEngine.isStill(file) {
            LuttyIconButton(title: "Use as Reference", systemImage: "photo.badge.plus",
                            detail: "Add this image as a reference for the \(model.mode.title) output.", showsTitle: showsTitles) {
                model.addReferences([file])
            }
        }
        if let file, existing.contains(file),
           GenerationOutputKind(file) == .vector || GenerationOutputKind(file) == .other {
            LuttyIconButton(title: "Open", systemImage: "arrow.up.forward.app",
                            detail: "Open the file in its default app.", showsTitle: showsTitles) {
                NSWorkspace.shared.open(file)
            }
        }
        if !existing.isEmpty {
            LuttyIconButton(title: "Reveal in Finder", systemImage: "folder",
                            detail: "Reveal the generated files in Finder.", showsTitle: showsTitles) {
                NSWorkspace.shared.activateFileViewerSelecting(existing)
            }
        } else if let folder = job.resultFiles.first?.deletingLastPathComponent(),
                  FileManager.default.fileExists(atPath: folder.path) {
            LuttyIconButton(title: "Reveal in Finder", systemImage: "folder",
                            detail: "Reveal the job’s folder in Finder.", showsTitle: showsTitles) {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
        }
    }
}

// MARK: - Generate Sub-Tab Collapsible Video & Image Sections (Plan 131)

/// Collapsible `Video` composer section inside `Cloud AI › Generate`.
@MainActor
private struct VideoGenerateSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    @ObservedObject private var settings = LuttySettings.shared
    var chooseModels: (() -> Void)?

    private struct ShelfLoadKey: Hashable {
        let revision: Int
        let enabled: Bool
    }

    private var sectionDetail: String? {
        GenerateSectionHelpers.sectionDetail(for: draft, shown: model.displayedModels(for: draft), isActiveTarget: model.section == .generate && model.mode == .video)
    }

    var body: some View {
        let shown = model.displayedModels(for: draft)
        let isExpanded = settings.isSectionExpanded("generation.video", default: LuttySectionRegistry.defaultExpanded)
        LuttyDisclosure("Video", id: "generation.video", systemImage: "film", detail: sectionDetail) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                GenerationPromptField(
                    workspace: workspace,
                    model: model,
                    draft: draft,
                    title: "Describe the video to make",
                    height: GenerationPromptField.promptHeight
                )

                if let details = draft.details, details.maximumReferences > 0 || !draft.references.isEmpty {
                    let useSelectedBlocker = GenerateSectionHelpers.selectedReferenceBlocker(workspace: workspace, draft: draft, details: details)
                    LuttyDisclosure(
                        "References",
                        id: "generation.video.references",
                        detail: details.maximumReferences > 0 ? "\(draft.references.count) of \(details.maximumReferences)" : nil,
                        level: .group
                    ) {
                        GenerateReferencesBody(workspace: workspace, model: model, draft: draft, details: details, useSelectedBlocker: useSelectedBlocker)
                    }
                    .accessory {
                        GenerateReferencesAccessory(workspace: workspace, model: model, draft: draft, details: details, useSelectedBlocker: useSelectedBlocker)
                    }
                    .resetAction(
                        title: "Clear Video References",
                        detail: "Remove all attached reference files for Video.",
                        disabled: draft.references.isEmpty
                    ) {
                        model.selectMode(.video)
                        draft.references = []
                    }
                }

                LuttyDisclosure(
                    "Model & Options",
                    id: "generation.video.models",
                    detail: GenerateSectionHelpers.modelDetail(for: draft, shown: shown),
                    level: .group
                ) {
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        GenerateModelGridBody(model: model, draft: draft, shown: shown)
                        if let details = draft.details, GenerationModelOptions.available(for: draft) {
                            let changed = GenerateSectionHelpers.customOptionCount(for: draft)
                            LuttyDivider()
                            LuttyDisclosure(
                                "Options",
                                id: "generation.video.options",
                                systemImage: "slider.horizontal.3",
                                detail: changed > 0 ? "\(changed) changed" : nil,
                                level: .group
                            ) {
                                GenerateModelOptionsBody(model: model, draft: draft, details: details)
                            }
                            .resetAction(
                                title: "Reset Video Model Options",
                                detail: "Return all video model options to Automatic.",
                                disabled: !draft.hasCustomOptions
                            ) {
                                model.selectMode(.video)
                                draft.resetOptions()
                            }
                            .accessibilityIdentifier("lutty.generation.video.modelOptions")
                        }
                    }
                    .padding(.leading, LuttyTheme.groupIndent)
                }
                .accessory {
                    GenerateModelShelfAccessory(model: model, draft: draft, chooseModels: chooseModels)
                }
            }
        }
        .resetAction(
            title: "Clear Video Prompt",
            detail: "Clear the video prompt text.",
            disabled: draft.prompt.isEmpty
        ) {
            model.selectMode(.video)
            draft.prompt = ""
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
        .task(id: ShelfLoadKey(revision: model.catalogRevision, enabled: settings.cloudAIEnabled)) {
            if !workspace.isCaptureSession && settings.cloudAIEnabled {
                await model.loadModels(for: draft)
            }
        }
        .fileImporter(isPresented: $draft.choosingReferences, allowedContentTypes: [.image], allowsMultipleSelection: true) {
            switch $0 {
            case let .success(files):
                model.selectMode(.video)
                model.addReferences(files, to: draft)
            case .failure:
                model.message = "Those files couldn’t be opened."
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded && model.section == .generate {
                model.selectMode(.video)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Generate Video")
        .accessibilityIdentifier("lutty.generation.video")
    }
}

/// Collapsible `Image` composer section inside `Cloud AI › Generate`.
@MainActor
private struct ImageGenerateSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    @ObservedObject private var settings = LuttySettings.shared
    var chooseModels: (() -> Void)?

    private struct ShelfLoadKey: Hashable {
        let revision: Int
        let enabled: Bool
    }

    private var sectionDetail: String? {
        GenerateSectionHelpers.sectionDetail(for: draft, shown: model.displayedModels(for: draft), isActiveTarget: model.section == .generate && model.mode == .image)
    }

    var body: some View {
        let shown = model.displayedModels(for: draft)
        let isExpanded = settings.isSectionExpanded("generation.image", default: LuttySectionRegistry.defaultExpanded)
        LuttyDisclosure("Image", id: "generation.image", systemImage: "photo", detail: sectionDetail) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                GenerationPromptField(
                    workspace: workspace,
                    model: model,
                    draft: draft,
                    title: "Describe the image to make",
                    height: GenerationPromptField.promptHeight
                )

                if let details = draft.details, details.maximumReferences > 0 || !draft.references.isEmpty {
                    let useSelectedBlocker = GenerateSectionHelpers.selectedReferenceBlocker(workspace: workspace, draft: draft, details: details)
                    LuttyDisclosure(
                        "References",
                        id: "generation.image.references",
                        detail: details.maximumReferences > 0 ? "\(draft.references.count) of \(details.maximumReferences)" : nil,
                        level: .group
                    ) {
                        GenerateReferencesBody(workspace: workspace, model: model, draft: draft, details: details, useSelectedBlocker: useSelectedBlocker)
                    }
                    .accessory {
                        GenerateReferencesAccessory(workspace: workspace, model: model, draft: draft, details: details, useSelectedBlocker: useSelectedBlocker)
                    }
                    .resetAction(
                        title: "Clear Image References",
                        detail: "Remove all attached reference files for Image.",
                        disabled: draft.references.isEmpty
                    ) {
                        model.selectMode(.image)
                        draft.references = []
                    }
                }

                LuttyDisclosure(
                    "Model & Options",
                    id: "generation.image.models",
                    detail: GenerateSectionHelpers.modelDetail(for: draft, shown: shown),
                    level: .group
                ) {
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        GenerateModelGridBody(model: model, draft: draft, shown: shown)
                        if let details = draft.details, GenerationModelOptions.available(for: draft) {
                            let changed = GenerateSectionHelpers.customOptionCount(for: draft)
                            LuttyDivider()
                            LuttyDisclosure(
                                "Options",
                                id: "generation.image.options",
                                systemImage: "slider.horizontal.3",
                                detail: changed > 0 ? "\(changed) changed" : nil,
                                level: .group
                            ) {
                                GenerateModelOptionsBody(model: model, draft: draft, details: details)
                            }
                            .resetAction(
                                title: "Reset Image Model Options",
                                detail: "Return all image model options to Automatic.",
                                disabled: !draft.hasCustomOptions
                            ) {
                                model.selectMode(.image)
                                draft.resetOptions()
                            }
                            .accessibilityIdentifier("lutty.generation.image.modelOptions")
                        }
                    }
                    .padding(.leading, LuttyTheme.groupIndent)
                }
                .accessory {
                    GenerateModelShelfAccessory(model: model, draft: draft, chooseModels: chooseModels)
                }
            }
        }
        .resetAction(
            title: "Clear Image Prompt",
            detail: "Clear the image prompt text.",
            disabled: draft.prompt.isEmpty
        ) {
            model.selectMode(.image)
            draft.prompt = ""
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
        .task(id: ShelfLoadKey(revision: model.catalogRevision, enabled: settings.cloudAIEnabled)) {
            if !workspace.isCaptureSession && settings.cloudAIEnabled {
                await model.loadModels(for: draft)
            }
        }
        .fileImporter(isPresented: $draft.choosingReferences, allowedContentTypes: [.image], allowsMultipleSelection: true) {
            switch $0 {
            case let .success(files):
                model.selectMode(.image)
                model.addReferences(files, to: draft)
            case .failure:
                model.message = "Those files couldn’t be opened."
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded && model.section == .generate {
                model.selectMode(.image)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Generate Image")
        .accessibilityIdentifier("lutty.generation.image")
    }
}

@MainActor
private enum GenerateSectionHelpers {
    static func sectionDetail(for draft: GenerationDraft, shown: [GenerationModel], isActiveTarget: Bool) -> String? {
        let hasPrompt = !draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasPrompt {
            return isActiveTarget ? "Active · Ready" : "Ready"
        }
        if let modelTitle = draft.details?.tileText.title
            ?? shown.first(where: { $0.id == draft.selectedModelID })?.tileText.title {
            return isActiveTarget ? "Active · \(modelTitle)" : modelTitle
        }
        return isActiveTarget ? "Active" : nil
    }

    static func modelDetail(for draft: GenerationDraft, shown: [GenerationModel]) -> String? {
        if let selectedName = draft.details?.tileText.title
            ?? shown.first(where: { $0.id == draft.selectedModelID })?.tileText.title {
            return draft.hasCustomOptions ? "\(selectedName) · Adjusted" : selectedName
        }
        return draft.loading ? "Loading…" : nil
    }

    static func customOptionCount(for draft: GenerationDraft) -> Int {
        var count = 0
        if !draft.provider.isEmpty { count += 1 }
        if !draft.resolution.isEmpty { count += 1 }
        if !draft.aspectRatio.isEmpty { count += 1 }
        if !draft.quality.isEmpty { count += 1 }
        if !draft.outputFormat.isEmpty { count += 1 }
        if draft.duration != 0 { count += 1 }
        if draft.audio != nil { count += 1 }
        return count
    }

    static func selectedReferenceBlocker(workspace: Workspace, draft: GenerationDraft, details: GenerationModel) -> String? {
        let selected = workspace.selection
        return EditorLabels.selectedReferenceBlocker(
            selection: selected?.lastPathComponent,
            isStill: selected.map(GradeEngine.isStill) == true,
            count: draft.references.count,
            limit: details.maximumReferences,
            output: draft.kind.title
        )
    }
}

@MainActor
private struct GenerateReferencesAccessory: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    let details: GenerationModel
    let useSelectedBlocker: String?

    var body: some View {
        if details.maximumReferences > 0 {
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Choose Reference Files",
                    systemImage: "paperclip",
                    detail: "Attach reference images from disk for this generation."
                ) {
                    model.selectMode(draft.kind)
                    draft.choosingReferences = true
                }
                .disabled(draft.references.count >= details.maximumReferences)

                LuttyIconButton(
                    title: "Use Current File",
                    systemImage: "photo.badge.plus",
                    detail: useSelectedBlocker ?? "Add the selected photo as a reference.",
                    shortcut: .addGenerationReference
                ) {
                    if let selected = workspace.selection {
                        model.selectMode(draft.kind)
                        model.addReferences([selected], to: draft)
                    }
                }
                .disabled(useSelectedBlocker != nil)
                .accessibilityHint(useSelectedBlocker ?? "")
            }
        }
    }
}

@MainActor
private struct GenerateReferencesBody: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    let details: GenerationModel
    let useSelectedBlocker: String?

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if details.maximumReferences > 0, let useSelectedBlocker,
               draft.references.count < details.maximumReferences {
                Text(useSelectedBlocker)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .optionTooltip("Current File", detail: useSelectedBlocker)
                    .accessibilityHidden(true)
            }
            if draft.references.count > details.maximumReferences {
                Text("Remove references to meet this model’s limit of \(details.maximumReferences).")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if details.maximumReferences > 0, workspace.columnRegions.selectorCollapsed {
                LuttyIconButton(
                    title: "Choose Media…",
                    systemImage: "photo.on.rectangle",
                    detail: "Open the shared media tray in place to choose a reference photo.",
                    showsTitle: true
                ) {
                    model.selectMode(draft.kind)
                    workspace.showLayoutRegion(.selector)
                }
            }
            if !draft.references.isEmpty {
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(draft.references, id: \.file) { reference in
                        referenceChip(reference.file)
                    }
                }
                .padding(.bottom, 2)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Reference files")
            }
            if !draft.references.isEmpty, details.maximumReferences > 0 {
                Toggle("Strip Metadata", isOn: Binding(
                    get: { draft.stripMetadata },
                    set: { next in
                        model.selectMode(draft.kind)
                        draft.stripMetadata = next
                    }
                ))
                .font(LuttyTheme.secondaryFont)
                .fixedSize()
                .accessibilityLabel("Strip reference metadata before upload")
                .optionTooltip("Strip Metadata", detail: "Remove location, camera and other metadata from reference files before upload.")
            }
        }
        .padding(.leading, LuttyTheme.groupIndent)
    }

    private func referenceChip(_ file: URL) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "photo")
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(file.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            if details.referenceRoles.count > 1 {
                LuttyPicker(
                    "Reference role",
                    selection: Binding(
                        get: { draft.references.first { $0.file == file }?.role },
                        set: { role in
                            model.selectMode(draft.kind)
                            draft.assignReferenceRole(role, to: file)
                        }
                    ),
                    choices: details.referenceRoles.map { .init($0, $0.title) },
                    showsTitle: false
                )
                .fixedSize()
                .optionTooltip("How to Use This Picture", detail: "Tells the model what the picture is for, such as the first frame or the style.")
            }
            LuttyIconButton(
                title: "Remove \(file.lastPathComponent)",
                systemImage: "xmark.circle",
                detail: "Detach this reference file from the generation draft."
            ) {
                model.selectMode(draft.kind)
                draft.references.removeAll { $0.file == file }
            }
        }
        .font(LuttyTheme.secondaryFont)
        .padding(.leading, 7)
        .padding(.vertical, 2)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .optionTooltip(file.lastPathComponent, detail: file.deletingLastPathComponent().path)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(file.lastPathComponent)
    }
}

@MainActor
private struct GenerateModelShelfAccessory: View {
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    @ObservedObject private var settings = LuttySettings.shared
    var chooseModels: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if let chooseModels {
                LuttyIconButton(
                    title: "Choose \(draft.kind.title) Models",
                    systemImage: "square.grid.2x2",
                    detail: "Pick which six are shown here, in Settings.",
                    action: chooseModels
                )
            }
            LuttyIconButton(
                title: "Refresh \(draft.kind.title) Models",
                systemImage: "arrow.clockwise",
                detail: settings.cloudAIEnabled
                    ? "Load the latest models and prices from OpenRouter."
                    : "Turn on Cloud AI to load models."
            ) {
                model.selectMode(draft.kind)
                Task { await model.loadModels(for: draft, refresh: true) }
            }
            .disabled(draft.loading || !settings.cloudAIEnabled)
        }
    }
}

@MainActor
private struct GenerateModelGridBody: View {
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    @ObservedObject private var settings = LuttySettings.shared
    let shown: [GenerationModel]

    var body: some View {
        if !settings.cloudAIEnabled {
            Text("Turn on Cloud AI to see models.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if draft.loading && shown.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading \(draft.kind.title.lowercased()) models")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .accessibilityElement(children: .combine)
        } else if shown.isEmpty {
            Text(model.shelves.chosen(GenerationShelf.forDraft(draft)) == nil
                 ? GenerationModelShelfGrid.emptyMessage(for: draft)
                 : "None of the models you chose can do this. Choose others in Settings.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(GenerationPriceHint.sorted(shown, by: draft.prices)) { entry in
                    GenerationModelTile(entry: entry, selected: entry.id == draft.selectedModelID,
                                        price: draft.prices[entry.id]) {
                        model.selectMode(draft.kind)
                        draft.selectModel(entry.id)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(draft.kind.title) models")
        }
    }
}

@MainActor
private struct GenerateModelOptionsBody: View {
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    let details: GenerationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if details.providers.count > 1 {
                optionPicker("Provider", selection: Binding(
                    get: { draft.provider },
                    set: { model.selectMode(draft.kind); draft.provider = $0 }
                ), values: details.providers)
            }
            VStack(alignment: .leading, spacing: 9) {
                if !details.resolutions.isEmpty {
                    optionPicker("Resolution", selection: Binding(
                        get: { draft.resolution },
                        set: { model.selectMode(draft.kind); draft.resolution = $0 }
                    ), values: details.resolutions)
                }
                if !details.aspectRatios.isEmpty {
                    optionPicker("Aspect ratio", selection: Binding(
                        get: { draft.aspectRatio },
                        set: { model.selectMode(draft.kind); draft.aspectRatio = $0 }
                    ), values: details.aspectRatios)
                }
                if !details.qualities.isEmpty {
                    optionPicker("Quality", selection: Binding(
                        get: { draft.quality },
                        set: { model.selectMode(draft.kind); draft.quality = $0 }
                    ), values: details.qualities)
                }
                if !details.outputFormats.isEmpty, draft.kind == .image {
                    optionPicker("File format", selection: Binding(
                        get: { draft.outputFormat },
                        set: { model.selectMode(draft.kind); draft.outputFormat = $0 }
                    ), values: details.outputFormats.filter { $0 != "svg" })
                }
                if !details.durations.isEmpty {
                    LuttyPicker(
                        "Duration",
                        selection: Binding(
                            get: { draft.duration },
                            set: { model.selectMode(draft.kind); draft.duration = $0 }
                        ),
                        choices: [.init(0, "Automatic")] + details.durations.map { .init($0, "\($0) s") }
                    )
                    .optionTooltip("Duration", detail: "How long the video is. Longer videos usually cost more.")
                }
                if details.supportsAudio {
                    LuttyPicker(
                        "Audio",
                        selection: Binding(
                            get: { draft.audio },
                            set: { model.selectMode(draft.kind); draft.audio = $0 }
                        ),
                        choices: [.init(nil, "Automatic"), .init(true, "On"), .init(false, "Off")]
                    )
                    .optionTooltip("Audio", detail: "Whether the model makes sound to go with the video.")
                }
            }
        }
        .font(LuttyTheme.bodyFont)
        .padding(.leading, LuttyTheme.groupIndent)
    }

    private func optionPicker(_ title: String, selection: Binding<String>, values: [String]) -> some View {
        LuttyPicker(title, selection: selection, choices: [.init("", "Automatic")] + values.map { .init($0, $0) })
            .optionTooltip(title, detail: "Automatic leaves this choice to the model.")
    }
}

/// One output row in Generated Outputs: poster thumbnail when local media exists (or status symbol fallback),
/// short model name, state and date, and an inline quick action for waiting/downloadable jobs.
@MainActor
private struct GenerationJobRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject private var settings = LuttySettings.shared
    let job: GenerationJob
    let selected: Bool

    private var waiting: Bool { model.waiting.contains(job.id) }

    private var posterFile: URL? {
        job.state == .completed ? job.resultFiles.first(where: MediaFiles.isMedia) : nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if workspace.playing { workspace.stopTransport() }
                if workspace.multiPreviewEffective { workspace.setPreviewArrangement(.single) }
                model.selectJobForPreview(job.id)
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.canvas)
                        if let posterFile, let poster = workspace.posters.images[posterFile] {
                            Image(decorative: poster, scale: 1).resizable().scaledToFill()
                        } else {
                            Image(systemName: job.statusSymbol(waiting: waiting))
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(job.state.isProblem ? LuttyTheme.warning : (selected ? LuttyTheme.accent : LuttyTheme.secondary))
                        }
                    }
                    .frame(width: 40, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(modelTitle)
                            .font(LuttyTheme.bodyFont.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text([job.state.title, job.createdAt.formatted(date: .abbreviated, time: .shortened), jobCost]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(job.kind.title) from \(modelTitle), \(job.state.title)")
            .accessibilityValue(job.createdAt.formatted(date: .abbreviated, time: .shortened))
            .accessibilityHint("Show this output in the preview.")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if waiting {
                LuttyIconButton(title: "Stop Checking", systemImage: "stop",
                                detail: "Stop asking OpenRouter about this. It keeps being made, and you still pay for it.") {
                    model.stopWaiting(job.id)
                }
            } else if job.state == .pending || job.state == .running {
                LuttyIconButton(
                    title: "Check Again",
                    systemImage: "arrow.clockwise",
                    detail: (settings.cloudAIEnabled && model.hasCredential)
                        ? "Ask OpenRouter whether this is ready. Checking is free."
                        : "Turn on Cloud AI and connect OpenRouter to check this."
                ) {
                    model.startWaiting(job.id)
                }
                .disabled(!settings.cloudAIEnabled || !model.hasCredential)
            } else if job.state == .ready {
                LuttyIconButton(
                    title: "Download",
                    systemImage: "arrow.down.to.line",
                    detail: settings.cloudAIEnabled
                        ? "Save the finished result on this Mac. You won’t be charged again."
                        : "Turn on Cloud AI to download this."
                ) {
                    model.download(job.id)
                }
                .disabled(!settings.cloudAIEnabled)
            } else if job.state == .unresolved {
                LuttyIconButton(
                    title: GenerationNotice.Action.checkOnOpenRouter.title,
                    systemImage: "arrow.up.forward.square",
                    detail: "\(GenerationNotice.chargeUnknownTitle) Opens your activity on openrouter.ai in your browser."
                ) {
                    OpenRouterPage.activity.open()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .task(id: PosterKey(file: posterFile, revision: workspace.posters.revision)) {
            guard let posterFile, FileManager.default.fileExists(atPath: posterFile.path) else { return }
            await workspace.loadMediaThumbnail(posterFile, allowsUnregistered: true)
        }
    }

    /// The model's own name once its list has loaded; until then the short ID the job was saved with.
    private var modelTitle: String {
        model.allDrafts.lazy.compactMap { $0.catalog.first { $0.id == job.modelID }?.tileText.title }.first ?? job.shortModel
    }

    private var jobCost: String? {
        if let actual = job.actualUSD { return generationMoney(actual) }
        return job.reservedUSD > 0 ? "up to \(GenerationMoney.text(job.reservedUSD, rounding: .up))" : nil
    }

    private struct PosterKey: Hashable {
        let file: URL?
        let revision: Int
    }
}

extension GenerationKind {
    var title: String {
        switch self {
        case .image: "Image"
        case .video: "Video"
        case .svg: "SVG"
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .svg: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}

extension GenerationReferenceRole {
    var title: String {
        switch self {
        case .reference: "Reference"
        case .firstFrame: "First frame"
        case .lastFrame: "Last frame"
        case .sourceVideo: "Source video"
        }
    }
}

extension GenerationModel {
    var shelfPriority: Int {
        let value = id.lowercased()
        switch kind {
        case .image:
            if value == "bytedance-seed/seedream-4.5" { return 0 }
            if value == "black-forest-labs/flux-3-1-image" { return 1 }
            if value.contains("gpt-image") { return 2 }
            if value.contains("gemini") { return 3 }
        case .video:
            if value.contains("veo") { return 0 }
            if value.contains("seedance") { return 1 }
        case .svg:
            if value.contains("recraft") { return 0 }
        }
        return 4
    }

    var symbol: String {
        switch (kind, shelfPriority) {
        case (.image, 0): "camera.aperture"
        case (.image, 1): "paintpalette"
        case (.image, 2), (.image, 3): "sparkle.magnifyingglass"
        case (.video, 0): "movieclapper"
        case (.video, 1): "waveform.path"
        default: kind.symbol
        }
    }
}
