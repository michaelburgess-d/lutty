import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyGeneration

/// AI Generation inspector (plan 57 E). The shared preview stage on the left shows the selected generation job's
/// output (or Clean Up's source / selected library media). The standard inspector holds every control in collapsible
/// sections: Task, the active mode's prompt, models, options, references and Review, Account, and the merged Jobs
/// list with selected-job details and actions. Everything fits the inspector at its narrowest width.
struct GenerationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    /// Opens Settings ▸ AI. WorkspaceView supplies it, because it owns the Settings section.
    var openModelSettings: (() -> Void)?
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var sheet: SettingsSheet?
        @Published var highlightAccount = false
    }

    private enum SettingsSheet: String, Identifiable {
        case key, budget
        var id: Self { self }
    }

    private var isOverBudget: Bool {
        guard model.hasCredential, let remaining = model.keyUsage?.remainingUSD else { return false }
        return remaining <= 0
    }

    /// Account and budget summary in Task's header `detail:` (`UX-038`).
    private var taskAccountDetail: String {
        if !model.hasCredential { return "OpenRouter: not connected" }
        if let remaining = model.keyUsage?.remainingUSD {
            return remaining <= 0 ? "Budget exhausted" : "Budget \(generationMoney(remaining)) left"
        }
        if let period = model.budget.periodUSD { return "Budget cap \(generationMoney(period))" }
        if let cap = model.budget.perJobUSD { return "Cap \(generationMoney(cap))/job" }
        return "OpenRouter connected"
    }

    private var accountDetail: String {
        if !model.hasCredential { return "Not connected" }
        if let remaining = model.keyUsage?.remainingUSD {
            return remaining <= 0 ? "Budget exhausted" : "\(generationMoney(remaining)) left"
        }
        if let cap = model.budget.perJobUSD { return "\(generationMoney(cap))/job" }
        return "Connected"
    }

    /// Exact real output destination note for `Review` (`UX-038`), matching `GenerationWorkspace.review` and `GenerationOutputs`.
    private var outputDestinationNote: String {
        if let folder = workspace.currentFolder {
            return "Saves to \(folder.lastPathComponent)/generated; click Show in Media to import."
        }
        return "Saves to this job’s folder on this Mac; click Show in Media to import."
    }

    private func openAndHighlightAccount() {
        LuttySectionRegistry.open("generation.account")
        presentation.highlightAccount = true
    }

    var body: some View {
        Group {
            LuttyDisclosure("Task", id: "generation.task", detail: taskAccountDetail) {
                taskPicker
                statusBanner
            }
            if model.activeDraft.cleanup {
                cleanupControls
            } else {
                composer(model.draft(model.mode))
            }
            accountControls
            jobControls
        }
        .foregroundStyle(LuttyTheme.primary)
        .task { if !workspace.isCaptureSession { await model.open() } }
        // Focus Prompt, a Clean Up preset or the shortcut opens the prompt's section, as a choice made for the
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
                GenerationReviewSheet(quote: quote, modelName: modelName(quote.request.modelID), budget: model.budget,
                                      submit: model.submit)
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

    // MARK: Task

    /// Video, Image or Clean Up. The visible mode is the active draft's, so Review Generation Cost, Focus Prompt
    /// and the other shortcuts always act on what is on screen. Opening Clean Up from Media switches here by itself.
    /// The prompt text follows a switch between Video and Image; Clean Up keeps its own.
    private var taskPicker: some View {
        HStack(spacing: 6) {
            ForEach(GenerationWorkspace.modes) { kind in
                taskButton(kind.title, symbol: kind.symbol, selected: !model.activeDraft.cleanup && model.mode == kind,
                           identifier: "lutty.generation.mode.\(kind.rawValue)",
                           hint: "Generate \(kind.noun) with the prompt below.") {
                    model.selectMode(kind)
                }
            }
            taskButton("Clean Up", symbol: "sparkles", selected: model.activeDraft.cleanup,
                       identifier: "lutty.generation.mode.cleanup",
                       hint: "Edit a photo, a frame or an MP4 clip from Media.") {
                model.activate(model.cleanupDraft)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Generation mode")
    }

    /// Three equal tiles fit the inspector at its narrowest (304 pt inside): icon over a short title.
    private func taskButton(_ title: String, symbol: String, selected: Bool, identifier: String, hint: String,
                            action: @escaping () -> Void) -> some View {
        LargeIconButton(title: title, isSelected: selected, size: .compact, action: action) {
            LargeIconButtonSystemIcon(
                systemImage: symbol,
                size: .compact,
                tint: selected ? LuttyTheme.accent : LuttyTheme.primary
            )
        }
        .accessibilityHint(hint)
        .optionTooltip(title, detail: hint)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Status

    /// Disconnected or over budget: single blocking banner with one action; connected: transient notice only (`Plan 100 A2-06`).
    @ViewBuilder private var statusBanner: some View {
        if !model.hasCredential {
            LuttyBanner(
                severity: .info,
                message: model.message ?? "OpenRouter is not connected. Models list without a key; connect one to review costs.",
                systemImage: model.message == nil ? "key" : "info.circle",
                actionTitle: "Connect OpenRouter",
                action: { presentation.sheet = .key },
                dismissAction: model.message != nil ? { model.message = nil } : nil
            )
            .accessibilityIdentifier(model.message == nil ? "lutty.generation.connectBanner" : "lutty.generation.notice")
        } else if isOverBudget {
            LuttyBanner(
                severity: .warning,
                message: "OpenRouter budget is exhausted. Adjust your limit in Account before sending a job.",
                actionTitle: "Open Account",
                action: { openAndHighlightAccount() }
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

    /// Video or Image: the prompt, the output's shown models, their options, its references and Review Cost, each
    /// its own section. The prompt text follows a switch between Video and Image; each output keeps its own model,
    /// options and references, so switching back restores them.
    private func composer(_ draft: GenerationDraft) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            // Mutually exclusive with `cleanupEditor`'s `generation.prompt` (only one branch mounts per mode).
            LuttyDisclosure("Prompt", id: "generation.prompt",
                            detail: draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "Ready") {
                GenerationPromptField(workspace: workspace, model: model, draft: draft,
                                      title: "Describe what to make", height: GenerationPromptField.promptHeight)
            }
            .resetAction(title: "Clear Prompt",
                         detail: "Clear the prompt text.",
                         disabled: draft.prompt.isEmpty) {
                draft.prompt = ""
            }
            GenerationModelShelfGrid(workspace: workspace, model: model, draft: draft,
                                     chooseModels: chooseModels(for: draft))
            GenerationModelOptions(draft: draft)
                .id(ObjectIdentifier(draft))
            GenerationReferences(workspace: workspace, model: model, draft: draft)
            // Mutually exclusive with `cleanupEditor`'s `generation.review`.
            LuttyDisclosure("Review", id: "generation.review",
                            detail: workspace.currentFolder.map { "\($0.lastPathComponent)/generated" } ?? "Job folder") {
                Text(outputDestinationNote)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.generation.destination")
                GenerationReviewButton(workspace: workspace, model: model, draft: draft)
            }
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Create \(draft.kind.title)")
        .accessibilityIdentifier("lutty.generation.actions")
    }

    /// Choose Models opens Settings ▸ AI with the draft's model group open, as a choice made for the person.
    private func chooseModels(for draft: GenerationDraft) -> (() -> Void)? {
        guard let openModelSettings else { return nil }
        let group = "settings.ai.\(GenerationShelf.forDraft(draft).rawValue)"
        return {
            LuttySectionRegistry.open(group)
            openModelSettings()
        }
    }

    // MARK: Clean Up

    @ViewBuilder private var cleanupControls: some View {
        LuttyDisclosure("Source", id: "generation.source") {
            cleanupSourceControls
        }
        if model.cleanupSource != nil, !model.cleanupDraft.references.isEmpty {
            cleanupEditor(model.cleanupDraft)
                .id(model.cleanupTarget)
        }
    }

    /// Clean Up follows the same sequence as Generate: Prompt → Model → Options → Review (`Plan 100 A2-18`).
    /// `generation.prompt` and `generation.review` are shared IDs because Generate and Clean Up are mutually exclusive.
    private func cleanupEditor(_ draft: GenerationDraft) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Changes to Make", id: "generation.prompt",
                            detail: draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "Ready") {
                cleanupPresetsMenu
                GenerationPromptField(workspace: workspace, model: model, draft: draft,
                                      title: "Changes to Make", height: GenerationPromptField.promptHeight)
            }
            .resetAction(title: "Clear Prompt",
                         detail: "Clear the prompt text.",
                         disabled: draft.prompt.isEmpty) {
                draft.prompt = ""
            }
            GenerationModelShelfGrid(workspace: workspace, model: model, draft: draft,
                                     chooseModels: chooseModels(for: draft))
            GenerationModelOptions(draft: draft)
            LuttyDisclosure("Review", id: "generation.review",
                            detail: workspace.currentFolder.map { "\($0.lastPathComponent)/generated" } ?? "Job folder") {
                Text(outputDestinationNote)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.generation.cleanupDestination")
                GenerationReviewButton(workspace: workspace, model: model, draft: draft)
            }
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
    }

    /// The photo, frame or clip to clean up, or what to do when there is none.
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
                        title: "Clean Up target",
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
                    if workspace.selection == source.file {
                        Button {
                            workspace.openAudioTools()
                        } label: {
                            Label("Local Audio Tools", systemImage: "waveform")
                        }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .optionTooltip("Local Audio Tools", detail: "Adjust noise, voice, equaliser and loudness on this Mac.")
                    }
                }
            }
        } else if workspace.media.isEmpty {
            // Nothing is open, so the action that helps is opening media, not a disabled Use Selected Media.
            LuttyEmptyState("Open photos or videos in Media, then choose one to clean up with an OpenRouter model.",
                            systemImage: Page.media.icon) {
                LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon,
                                detail: "Switch to the Media tab to open photos or videos.",
                                shortcut: .mediaTab, showsTitle: true) {
                    workspace.page = .media
                }
            }
        } else {
            LuttyEmptyState("Choose a photo or video in Media to clean up with an OpenRouter model.",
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
            detail: "Fill the prompt with a Clean Up starting instruction."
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
                : "Open the current photo or video for Clean Up.",
            showsTitle: true
        ) {
            workspace.openCleanup()
        }
        .disabled(workspace.selection == nil)
    }

    private func cleanupVideoNote(_ source: GenerationWorkspace.CleanupSource,
                                  for target: GenerationWorkspace.CleanupTarget) -> String {
        switch target {
        case .image: return ""
        case .frame:
            return source.frame != nil
                ? "Sends one frame with the source colour profile applied. For a full clip, use an MP4 up to 15 seconds and 50 MiB."
                : "Move the playhead onto a frame in Media, then open Clean Up again."
        case .clip:
            return source.isMP4
                ? "FLUX Video Edit accepts MP4 up to 15 seconds and 50 MiB. The original file includes its audio and embedded metadata. Use Local Audio Tools to clean the audio track separately."
                : "Full-clip editing requires an MP4 clip up to 15 seconds and 50 MiB."
        }
    }

    // MARK: Account and jobs

    /// Connection and spending controls.
    private var accountControls: some View {
        LuttyDisclosure("Account", id: "generation.account", detail: accountDetail) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: model.hasCredential ? "OpenRouter Key" : "Connect OpenRouter",
                        systemImage: "key",
                        detail: model.hasCredential
                            ? "Change or disconnect the OpenRouter key."
                            : "Connect an OpenRouter API key to review costs and run generation jobs.",
                        prominent: !model.hasCredential,
                        showsTitle: true
                    ) {
                        presentation.highlightAccount = false
                        presentation.sheet = .key
                    }
                    LuttyIconButton(
                        title: "Budget",
                        systemImage: "gauge.medium",
                        detail: "Set per-job spending limits and review OpenRouter usage.",
                        showsTitle: true
                    ) {
                        presentation.highlightAccount = false
                        presentation.sheet = .budget
                    }
                    if model.working { ProgressView().controlSize(.small) }
                }
                if let remaining = model.keyUsage?.remainingUSD {
                    Text("Remaining key budget: \(generationMoney(remaining))")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(remaining <= 0 ? LuttyTheme.warning : LuttyTheme.secondary)
                }
                if let cap = model.budget.perJobUSD {
                    Text("\(generationMoney(cap)) per job")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            .padding(presentation.highlightAccount ? 6 : 0)
            .background {
                if presentation.highlightAccount {
                    LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
                }
            }
        }
    }

    /// Merged saved jobs and active/attention jobs (plan 57 E, UX-038): renamed `Generation Jobs` so it never
    /// collides with the preview tray's `Jobs` popover while keeping `id: "generation.jobs"`.
    private var jobControls: some View {
        LuttyDisclosure("Generation Jobs", id: "generation.jobs", detail: jobsDetail) {
            VStack(alignment: .leading, spacing: 10) {
                if model.jobs.isEmpty {
                    Text("Generated images, videos and resumable jobs appear here. Describe what to make above, choose a model and review its cost. Nothing is sent until you approve the cost.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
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
                    .accessibilityLabel("Generation jobs")
                }
            }
            .accessibilityIdentifier("lutty.generation.outputs")
        }
        .accessory {
            LuttyIconButton(title: "Refresh Jobs", systemImage: "arrow.clockwise",
                            detail: "Read saved generation jobs and their files again.") {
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
                                        detail: "Show the selected library file in the preview instead of this job.",
                                        showsTitle: true) {
                            model.clearJobPreview()
                        }
                    }
                } else if !workspace.showingGenerationJobPreview {
                    HStack(spacing: 6) {
                        LuttyIconButton(title: "Preview Job", systemImage: "eye",
                                        detail: "Show this generation job in the preview.",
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
                            detail: "Show the generated files in Finder.", showsTitle: showsTitles) {
                NSWorkspace.shared.activateFileViewerSelecting(existing)
            }
        } else if let folder = job.resultFiles.first?.deletingLastPathComponent(),
                  FileManager.default.fileExists(atPath: folder.path) {
            LuttyIconButton(title: "Reveal in Finder", systemImage: "folder",
                            detail: "Open the job’s folder.", showsTitle: showsTitles) {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
        }
    }
}

/// One job row in the inspector's Jobs list: poster thumbnail when local media exists (or status symbol fallback),
/// short model name, state and date, and an inline quick action for waiting/downloadable jobs.
@MainActor
private struct GenerationJobRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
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
            .accessibilityHint("Show this job in the preview.")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if waiting {
                LuttyIconButton(title: "Stop Waiting", systemImage: "stop",
                                detail: "Stop waiting on this Mac. Any remote job continues.") {
                    model.stopWaiting(job.id)
                }
            } else if job.state == .pending || job.state == .running {
                LuttyIconButton(
                    title: "Resume Waiting",
                    systemImage: "play",
                    detail: model.hasCredential
                        ? "Continue checking this job’s progress on OpenRouter."
                        : "Connect an OpenRouter key to resume checking this job."
                ) {
                    model.startWaiting(job.id)
                }
                .disabled(!model.hasCredential)
            } else if job.state == .ready {
                LuttyIconButton(
                    title: "Download",
                    systemImage: "arrow.down.to.line",
                    detail: "Download the finished output files to this Mac."
                ) {
                    model.download(job.id)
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
