import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyGeneration

/// Top-level `Cloud AI` inspector (Plan 116). Shows a zero-network setup card until Cloud AI is enabled and connected,
/// then presents a pinned mode/status header (`Image | Video | Cloud Edit`), three streamlined sections (`Source Media`
/// in Cloud Edit, `Prompt` with nested `References`, `Model & Options` with nested `Options`, plus `Generated Outputs`
/// when outputs exist), and a pinned bottom action bar (`Review Cloud Cost…`).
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
        case key, budget
        var id: Self { self }
    }

    private enum ComposerMode: Hashable {
        case image, video, cloudEdit

        var title: String {
            switch self {
            case .image: "Image"
            case .video: "Video"
            case .cloudEdit: "Cloud Edit"
            }
        }

        var symbol: String {
            switch self {
            case .image: GenerationKind.image.symbol
            case .video: GenerationKind.video.symbol
            case .cloudEdit: "cloud"
            }
        }

        var detail: String {
            switch self {
            case .image: "Generate an image with OpenRouter after reviewing the cost quote."
            case .video: "Generate a video with OpenRouter after reviewing the cost quote."
            case .cloudEdit: "Edit a photo, a video frame, or an MP4 clip with OpenRouter after reviewing the cost quote."
            }
        }
    }

    private var isCloudReady: Bool {
        settings.cloudAIEnabled && model.hasCredential
    }

    private var isOverBudget: Bool {
        guard model.hasCredential, let remaining = model.keyUsage?.remainingUSD else { return false }
        return remaining <= 0
    }

    private var currentComposerMode: ComposerMode {
        if model.activeDraft.cleanup { return .cloudEdit }
        return model.mode == .video ? .video : .image
    }

    private var liveStatusSummary: String {
        var parts = ["OpenRouter"]
        if let remaining = model.keyUsage?.remainingUSD {
            parts.append(remaining <= 0 ? "Budget exhausted" : "\(generationMoney(remaining)) left")
        } else if let cap = model.budget.perJobUSD {
            parts.append("Cap \(generationMoney(cap))/job")
        }
        if let periodCap = model.budget.periodUSD {
            parts.append("\(generationMoney(model.periodSpendUSD))/\(generationMoney(periodCap))")
        } else if model.periodSpendUSD > 0 {
            parts.append("\(generationMoney(model.periodSpendUSD)) spent")
        }
        return parts.joined(separator: " · ")
    }

    private var liveStatusTooltip: String {
        var lines = ["Connected to OpenRouter."]
        if let remaining = model.keyUsage?.remainingUSD {
            lines.append("Remaining remote key balance: \(generationMoney(remaining)).")
        }
        if let cap = model.budget.perJobUSD {
            lines.append("Local per-job cap: \(generationMoney(cap)).")
        }
        let days = model.budget.periodDays
        let dayWord = days == 1 ? "day" : "days"
        if let periodCap = model.budget.periodUSD {
            lines.append("Local spend: \(generationMoney(model.periodSpendUSD)) of \(generationMoney(periodCap)) in the last \(days) \(dayWord).")
        } else {
            lines.append("Local spend: \(generationMoney(model.periodSpendUSD)) in the last \(days) \(dayWord).")
        }
        return lines.joined(separator: " ")
    }

    private func openCloudAISettings() {
        workspace.requestedSettingsSection = .ai
        workspace.page = .settings
    }

    private func connectWorkspaceCallbacks() {
        model.onOpenCloudAIPage = { [weak workspace] in
            guard let workspace else { return }
            if workspace.playing { workspace.stopTransport() }
            if workspace.multiPreviewEffective { workspace.setPreviewArrangement(.single) }
            workspace.page = .generation
            LuttySectionRegistry.open("generation.jobs")
            workspace.showLayoutRegion(.inspector)
        }
        model.onShowFilesInMedia = { [weak workspace] media in
            guard let workspace, !media.isEmpty else { return }
            workspace.generation.clearJobPreview()
            workspace.add(media) {
                if let first = media.first { workspace.select(first) }
            }
            workspace.page = .media
        }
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
                // section-inventory: header. Compact 3-mode switcher and slim live OpenRouter status strip.
                pinnedTopHeader
                if model.activeDraft.cleanup {
                    cleanupControls
                } else {
                    composerBody(model.draft(model.mode))
                }
                if !model.jobs.isEmpty {
                    jobControls
                }
                // section-inventory: header. Persistent destination summary and Review Cloud Cost action bar.
                GenerationReviewButton(workspace: workspace, model: model, draft: model.activeDraft)
            }
        }
        .foregroundStyle(LuttyTheme.primary)
        .onAppear { connectWorkspaceCallbacks() }
        .task {
            connectWorkspaceCallbacks()
            if !workspace.isCaptureSession { await model.open() }
        }
        // Focus Prompt, a Cloud Edit preset or the shortcut opens the prompt's section, as a choice made for the
        // person; the field takes focus once it is mounted.
        .onChange(of: model.focusRequest) { LuttySectionRegistry.open("generation.prompt") }
        .onChange(of: model.message) { _, message in
            // The banner may truncate a long message; VoiceOver hears all of it as it arrives.
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .sheet(item: $presentation.sheet) { active in
            switch active {
            case .key: GenerationKeySheet(model: model)
            case .budget: GenerationBudgetSheet(model: model)
            }
        }
        .sheet(isPresented: Binding(get: { model.quote != nil }, set: { if !$0 { model.quote = nil } })) {
            if let quote = model.quote {
                GenerationReviewSheet(
                    quote: quote,
                    modelName: modelName(quote.request.modelID),
                    budget: model.budget,
                    periodSpendUSD: model.periodSpendUSD,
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
                    Text("OpenRouter · Paid")
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.railAccent(for: .generation))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .fill(LuttyTheme.railAccent(for: .generation).opacity(0.14))
                        }
                }
                Text("Cloud AI uses OpenRouter (paid third-party API). Nothing leaves this Mac until you enable it and approve a cost quote.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.hasCredential && !settings.cloudAIEnabled {
                    Text("Your OpenRouter key is configured, but Cloud AI is currently turned off.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if model.hasCredential && !settings.cloudAIEnabled {
                        LuttyIconButton(
                            title: "Enable Cloud AI",
                            systemImage: "cloud",
                            detail: "Turn on Cloud AI so you can list OpenRouter models and review cost quotes.",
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
                            detail: "Save an OpenRouter API key or connect through gopass, and enable Cloud AI.",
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
                        detail: "Configure Cloud AI enablement, spending caps, reference privacy, and model shelves in Settings › Cloud AI.",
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

            if let message = model.message {
                LuttyBanner(
                    severity: .info,
                    message: message,
                    dismissAction: { model.message = nil }
                )
                .accessibilityIdentifier("lutty.generation.notice")
            }
        }
    }

    // MARK: Pinned Top Header

    private var pinnedTopHeader: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttySegments(
                title: "Cloud AI Mode",
                selection: Binding(
                    get: { currentComposerMode },
                    set: { next in
                        switch next {
                        case .image: model.selectMode(.image)
                        case .video: model.selectMode(.video)
                        case .cloudEdit: model.activate(model.cleanupDraft)
                        }
                    }
                ),
                choices: [
                    .init(.image, ComposerMode.image.title),
                    .init(.video, ComposerMode.video.title),
                    .init(.cloudEdit, ComposerMode.cloudEdit.title),
                ],
                showsTitle: true,
                symbol: { $0.symbol },
                detail: { $0.detail }
            )
            .accessibilityIdentifier("lutty.generation.modeSwitcher")

            HStack(spacing: 6) {
                Image(systemName: "cloud")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(isOverBudget ? LuttyTheme.warning : LuttyTheme.railAccent(for: .generation))
                    .accessibilityHidden(true)
                Text(liveStatusSummary)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(isOverBudget ? LuttyTheme.warning : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip("OpenRouter Status", detail: liveStatusTooltip)
                Spacer(minLength: 4)
                if model.working {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Working")
                }
                Button("Settings…") {
                    openCloudAISettings()
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .font(LuttyTheme.captionFont.weight(.medium))
                .accessibilityLabel("Cloud AI Settings")
                .accessibilityIdentifier("lutty.generation.statusSettings")
                .optionTooltip("Cloud AI Settings…", detail: "Manage your OpenRouter key, local spending caps, and model shelves in Settings › Cloud AI.")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.generation.statusStrip")

            statusBanner
        }
    }

    @ViewBuilder private var statusBanner: some View {
        if isOverBudget {
            LuttyBanner(
                severity: .warning,
                message: "OpenRouter budget is exhausted. Adjust your limit in Settings › Cloud AI before sending a job.",
                actionTitle: "Cloud AI Settings…",
                action: { openCloudAISettings() }
            )
            .accessibilityIdentifier("lutty.generation.budgetBanner")
        } else if let message = model.message {
            LuttyBanner(
                severity: .info,
                message: message,
                dismissAction: { model.message = nil }
            )
            .accessibilityIdentifier("lutty.generation.notice")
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
        if model.cleanupSource != nil, !model.cleanupDraft.references.isEmpty {
            composerBody(model.cleanupDraft)
                .id(model.cleanupTarget)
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
                Label(sourceTitle, systemImage: source.isVideo ? "film" : "photo")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .optionTooltip(sourceTitle, detail: source.file.path)
                if workspace.selection != source.file || workspace.columnRegions.selectorCollapsed {
                    HStack(spacing: 6) {
                        if workspace.selection != source.file { useSelection }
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
                    LuttyRowNote("Uploads the selected photo to OpenRouter after cost review.", font: LuttyTheme.captionFont)
                }
            }
        } else if workspace.media.isEmpty {
            LuttyEmptyState("Open photos or videos in Media, then choose one for Cloud Edit with an OpenRouter model.",
                            systemImage: Page.media.icon) {
                LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon,
                                detail: "Switch to the Media tab to open photos or videos.",
                                shortcut: .mediaTab, showsTitle: true) {
                    workspace.page = .media
                }
            }
        } else {
            LuttyEmptyState("Choose a photo or video in Media for Cloud Edit with an OpenRouter model.",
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

    private func cleanupVideoNote(_ source: GenerationWorkspace.CleanupSource,
                                  for target: GenerationWorkspace.CleanupTarget) -> String {
        switch target {
        case .image: return ""
        case .frame:
            return source.frame != nil
                ? "Uploads a single video frame with the source colour profile applied (not the full clip). For a full clip, use an MP4 up to 15 seconds and 50 MiB."
                : "Move the playhead onto a frame in Media, then open Cloud Edit again."
        case .clip:
            return source.isMP4
                ? "Uploads the full MP4 file (up to 15 seconds and 50 MiB), including its audio track and embedded metadata."
                : "Full-clip Cloud Edit requires an MP4 clip up to 15 seconds and 50 MiB."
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
            Button("Activity →") {
                workspace.jobs.requestShowActivity(filter: .cloudAI)
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .font(LuttyTheme.captionFont.weight(.medium))
            .accessibilityLabel("Open Cloud AI Activity")
            .accessibilityIdentifier("lutty.generation.openActivity")
            .optionTooltip("Activity →", detail: "Open the unified Activity centre filtered to Cloud AI jobs.")

            LuttyIconButton(title: "Refresh Outputs", systemImage: "arrow.clockwise",
                            detail: "Read saved Cloud AI outputs and their files from disk again.") {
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
                        Text(job.shortModel)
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
            .accessibilityLabel("\(job.kind.title) from \(job.shortModel), \(job.state.title)")
            .accessibilityValue(job.createdAt.formatted(date: .abbreviated, time: .shortened))
            .accessibilityHint("Show this output in the preview.")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if waiting {
                LuttyIconButton(title: "Stop Waiting", systemImage: "stop",
                                detail: "Stop monitoring on this Mac. Any remote job continues.") {
                    model.stopWaiting(job.id)
                }
            } else if job.state == .pending || job.state == .running {
                LuttyIconButton(
                    title: "Resume Monitoring",
                    systemImage: "play",
                    detail: (settings.cloudAIEnabled && model.hasCredential)
                        ? "Continue checking this job’s progress on OpenRouter."
                        : "Enable Cloud AI and connect an OpenRouter key to resume checking this job."
                ) {
                    model.startWaiting(job.id)
                }
                .disabled(!settings.cloudAIEnabled || !model.hasCredential)
            } else if job.state == .ready {
                LuttyIconButton(
                    title: "Download",
                    systemImage: "arrow.down.to.line",
                    detail: settings.cloudAIEnabled
                        ? "Download the finished output files to this Mac."
                        : "Enable Cloud AI in Settings › Cloud AI to download finished files."
                ) {
                    model.download(job.id)
                }
                .disabled(!settings.cloudAIEnabled)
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

    private var jobCost: String? {
        if let actual = job.actualUSD { return generationMoney(actual) }
        return job.reservedUSD > 0 ? "~\(generationMoney(job.reservedUSD))" : nil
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

extension GenerationModel {
    var tileText: (title: String, subtitle: String) {
        let parts = name.split(separator: ":", maxSplits: 1)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let provider = parts.count == 2 ? parts[0] : ""
        let label = parts.last ?? id
        let words = label.split(whereSeparator: \.isWhitespace)
        var titleWords = words.prefix(2)
        if let second = titleWords.dropFirst().first, second.first?.isNumber == true {
            titleWords = words.prefix(1)
        }
        let title = titleWords.joined(separator: " ")
        let variant = words.dropFirst(titleWords.count).joined(separator: " ")
        let subtitle = [variant, provider].filter { !$0.isEmpty }.joined(separator: " · ")
        return (title.isEmpty ? label : title, subtitle.isEmpty ? kind.title : subtitle)
    }
}
