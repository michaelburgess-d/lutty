import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// AI Generation. The main column browses and previews the local outputs of generation jobs
/// (`GenerationOutputBrowser`). The standard inspector on the right holds the controls, top to bottom: Video, Image
/// or Clean Up, the connection notice, the active mode's prompt, models, options, references and Review Cost, then
/// the account and the jobs that need attention. Everything fits the inspector at its narrowest width.
struct GenerationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    let paneWidth: CGFloat
    /// Opens Settings ▸ AI. WorkspaceView supplies it, because it owns the Settings section.
    var openModelSettings: (() -> Void)?
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var sheet: SettingsSheet?
    }

    private enum SettingsSheet: String, Identifiable {
        case key, budget
        var id: Self { self }
    }

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .generation) {
            GenerationOutputBrowser(workspace: workspace, model: model)
        } inspector: {
            LuttyDisclosure("Task", id: "generation.task") {
                taskPicker
                statusBanner
            }
            // Focus Prompt, a Clean Up preset or the shortcut opens the prompt's section, as a choice made for the
            // person; the field takes focus once it is mounted.
            .onChange(of: model.focusRequest) { LuttySectionRegistry.open("generation.prompt") }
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

    /// Three equal buttons fit the inspector at its narrowest (304 pt inside): icon over a short title.
    private func taskButton(_ title: String, symbol: String, selected: Bool, identifier: String, hint: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                Text(title).font(LuttyTheme.secondaryFont.weight(.semibold)).lineLimit(1)
            }
            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(title, detail: hint)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Status

    /// Disconnected, the connect banner, which also carries any error or notice. Connected, a notice line.
    @ViewBuilder private var statusBanner: some View {
        if !model.hasCredential {
            connectBanner(message: model.message)
        } else if let message = model.message {
            notice(message)
        }
    }

    /// What a key is for. OpenRouter lists models without a key, so the banner does not claim a key is needed to
    /// see them. In the inspector the buttons sit below the text.
    private func connectBanner(message: String?) -> some View {
        let detail = message == nil
            ? "Models are listed without a key. Connect one to review costs; nothing is sent until you approve a cost."
            : "OpenRouter is not connected. Connect a key to review costs; nothing is sent until you approve a cost."
        let full = (message ?? "OpenRouter is not connected.") + " " + detail
        let symbol = message == nil ? "key" : "info.circle"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).accessibilityHidden(true)
                connectText(message: message, detail: detail, full: full)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                connectActions(dismissible: message != nil)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.generation.connectBanner")
    }

    private func connectText(message: String?, detail: String, full: String) -> some View {
        // One interpolated Text, so the bold title is styled text rather than a separate string.
        let title = Text(message ?? "OpenRouter is not connected.")
            .fontWeight(.semibold).foregroundStyle(LuttyTheme.primary)
        return Text("\(title) \(detail)")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(message == nil ? 3 : 4)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .help(full)
            .accessibilityLabel(full)
            .accessibilityIdentifier(message == nil ? "lutty.generation.connectText" : "lutty.generation.notice")
    }

    /// The single Connect OpenRouter action, and Dismiss Notice when the banner carries a message.
    @ViewBuilder private func connectActions(dismissible: Bool) -> some View {
        LuttyIconButton(title: "Connect OpenRouter", systemImage: "key", prominent: true, showsTitle: true) {
            presentation.sheet = .key
        }
        if dismissible {
            LuttyIconButton(title: "Dismiss Notice", systemImage: "xmark") { model.message = nil }
        }
    }

    private func notice(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
            Text(message)
                .font(LuttyTheme.secondaryFont)
                .lineLimit(3)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(message)
                .accessibilityLabel(message)
                .accessibilityIdentifier("lutty.generation.notice")
                .frame(maxWidth: .infinity, alignment: .leading)
            LuttyIconButton(title: "Dismiss Notice", systemImage: "xmark") { model.message = nil }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
    }

    // MARK: Composer

    /// Video or Image: the prompt, the output's shown models, their options, its references and Review Cost, each
    /// its own section. The prompt text follows a switch between Video and Image; each output keeps its own model,
    /// options and references, so switching back restores them.
    private func composer(_ draft: GenerationDraft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            LuttyDisclosure("Prompt", id: "generation.prompt") {
                GenerationPromptField(workspace: workspace, model: model, draft: draft,
                                      title: "Describe what to make", height: GenerationComposer.promptHeight)
            }
            GenerationModelShelfGrid(workspace: workspace, model: model, draft: draft,
                                     chooseModels: chooseModels(for: draft))
            GenerationModelOptions(draft: draft)
                .id(ObjectIdentifier(draft))
            GenerationReferences(workspace: workspace, model: model, draft: draft)
            LuttyDisclosure("Review", id: "generation.review") {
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

    /// Clean Up's models, options, presets and changes to make, and Review Cost, each its own section.
    private func cleanupEditor(_ draft: GenerationDraft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            GenerationModelShelfGrid(workspace: workspace, model: model, draft: draft,
                                     chooseModels: chooseModels(for: draft))
            GenerationModelOptions(draft: draft)
            LuttyDisclosure("Prompt", id: "generation.prompt") {
                cleanupPresets
                GenerationPromptField(workspace: workspace, model: model, draft: draft)
            }
            LuttyDisclosure("Review", id: "generation.review") {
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
            VStack(alignment: .leading, spacing: 8) {
                Label(sourceTitle, systemImage: source.isVideo ? "film" : "photo")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(source.file.path)
                if workspace.selection != source.file || workspace.columnRegions.selectorCollapsed {
                    HStack(spacing: 6) {
                        if workspace.selection != source.file { useSelection }
                        if workspace.columnRegions.selectorCollapsed {
                            chooseMediaButton
                        }
                    }
                }
                if source.isVideo {
                    HStack(spacing: 6) {
                        cleanupTarget(.frame, symbol: "viewfinder", available: source.frame != nil)
                        cleanupTarget(.clip, symbol: "film", available: source.isMP4)
                    }
                    if workspace.selection == source.file {
                        LuttyIconButton(title: "Local Audio Tools", systemImage: "waveform",
                                        detail: "Adjust noise, voice, equalizer and loudness on this Mac.", showsTitle: true) {
                            workspace.openAudioTools()
                        }
                    }
                    Text(cleanupVideoNote(source))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if workspace.media.isEmpty {
            // Nothing is open, so the action that helps is opening media, not a disabled Use Selected Media.
            Text("Open photos or videos in Media, then choose one to clean up with an OpenRouter model.")
                .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon, shortcut: .mediaTab, showsTitle: true) {
                workspace.page = .media
            }
        } else {
            Text("Choose a photo or video in Media to clean up with an OpenRouter model.")
                .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                useSelection
                if workspace.columnRegions.selectorCollapsed {
                    chooseMediaButton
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

    private var cleanupPresets: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { presetButtons }
            VStack(alignment: .leading, spacing: 6) { presetButtons }
        }
    }

    @ViewBuilder private var presetButtons: some View {
        cleanupPreset("Denoise", symbol: "sparkles", mode: .denoise)
        cleanupPreset("Restore Color", symbol: "circle.lefthalf.filled", mode: .color)
        cleanupPreset("Custom", symbol: "square.and.pencil", mode: .custom)
    }

    private func cleanupPreset(_ title: String, symbol: String, mode: GenerationCleanupMode) -> some View {
        let draft = model.cleanupDraft
        let prompt = mode.prompt(for: draft.kind)
        return LuttyIconButton(title: title, systemImage: symbol, detail: prompt, showsTitle: true) {
            draft.prompt = prompt
            model.activate(draft)
            model.focusPrompt()
        }
    }

    private var useSelection: some View {
        LuttyIconButton(title: "Use Selected Media", systemImage: "photo.badge.plus", showsTitle: true) {
            workspace.openCleanup()
        }
        .disabled(workspace.selection == nil)
    }

    private func cleanupTarget(_ target: GenerationWorkspace.CleanupTarget, symbol: String, available: Bool) -> some View {
        let selected = target == model.cleanupTarget
        return Button { model.selectCleanupTarget(target) } label: {
            Label(target.title, systemImage: symbol)
                .font(LuttyTheme.bodyFont.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .background { LuttyTheme.optionSurface(selected: selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!available)
    }

    private func cleanupVideoNote(_ source: GenerationWorkspace.CleanupSource) -> String {
        switch model.cleanupTarget {
        case .image: return ""
        case .frame:
            return source.frame != nil
                ? "Sends one frame with the source color profile applied. For a full clip, use an MP4 up to 15 seconds and 50 MiB."
                : "Move the playhead onto a frame in Media, then open Clean Up again."
        case .clip:
            return "FLUX Video Edit accepts MP4 up to 15 seconds and 50 MiB. The original file includes its audio and embedded metadata. Use Local Audio Tools to clean the audio track separately."
        }
    }

    // MARK: Account and jobs

    /// Connection and spending controls.
    private var accountControls: some View {
        LuttyDisclosure("Account", id: "generation.account") {
            HStack(spacing: 8) {
                // While disconnected, the banner at the top of the inspector is the one place to connect.
                if model.hasCredential {
                    LuttyIconButton(title: "OpenRouter Key", systemImage: "key",
                                    detail: "Change or disconnect the OpenRouter key.", showsTitle: true) {
                        presentation.sheet = .key
                    }
                }
                LuttyIconButton(title: "Budget", systemImage: "gauge.medium", showsTitle: true) {
                    presentation.sheet = .budget
                }
                if model.working { ProgressView().controlSize(.small) }
            }
            if let cap = model.budget.perJobUSD {
                Text("\(generationMoney(cap)) per job")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    /// Jobs that need attention, with their actions. Every job, with its output, is in the main column.
    @ViewBuilder private var jobControls: some View {
        let attention = model.jobs.filter {
            model.waiting.contains($0.id) || [.submitting, .pending, .running, .ready].contains($0.state)
        }
        LuttyDisclosure("Jobs", id: "generation.jobs", detail: attention.isEmpty ? nil : "\(attention.count)") {
            if model.jobs.isEmpty {
                Text("Generated files and resumable jobs appear here and in the main column.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if attention.isEmpty {
                Text(model.jobs.count == 1 ? "1 saved job. Its output is in the main column."
                     : "\(model.jobs.count) saved jobs. Choose one in the main column to preview it.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(attention) { job in jobRow(job) }
                }
            }
        }
        .accessory {
            LuttyIconButton(title: "Refresh Jobs", systemImage: "arrow.clockwise") {
                Task { await model.refreshJobs() }
            }
        }
    }

    private func jobRow(_ job: GenerationJob) -> some View {
        let selected = job.id == model.selectedJob?.id
        return HStack(spacing: 8) {
            Button { model.selectedJobID = job.id } label: {
                HStack(spacing: 7) {
                    Image(systemName: job.statusSymbol(waiting: model.waiting.contains(job.id)))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(job.shortModel).font(LuttyTheme.bodyFont.weight(.semibold)).lineLimit(1)
                        Text(job.state.title + " · " + job.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(job.kind.title) from \(job.shortModel), \(job.state.title)")
            .accessibilityHint("Show this job in the main column.")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if model.waiting.contains(job.id) {
                LuttyIconButton(title: "Stop Waiting", systemImage: "stop",
                                detail: "Stop waiting on this Mac. Any remote job continues.") { model.stopWaiting(job.id) }
            } else if job.state == .pending || job.state == .running {
                LuttyIconButton(title: "Resume Waiting", systemImage: "play") { model.startWaiting(job.id) }
                    .disabled(!model.hasCredential)
            } else if job.state == .ready {
                LuttyIconButton(title: "Download", systemImage: "arrow.down.to.line") { model.download(job.id) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 7) }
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
