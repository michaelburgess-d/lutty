import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct GenerationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    let paneWidth: CGFloat
    @StateObject private var presentation = Presentation()
    @AppStorage("LuttyGenerationExpandCleanup") private var cleanupOpen = false

    @MainActor private final class Presentation: ObservableObject {
        @Published var sheet: SettingsSheet?
        /// The section the page scrolls to when `reveal` changes: Clean Up, or the composer's Model Options.
        @Published var scrollTarget = GenerationPanel.cleanupSection
        @Published var reveal = 0
    }

    fileprivate static let cleanupSection = "lutty.generation.cleanup"

    private enum SettingsSheet: String, Identifiable {
        case key, budget
        var id: Self { self }
    }

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .generation, inspectorTitle: "Account and Jobs") {
            // The page scrolls; its action bar stays pinned directly above the shared tray, so Review Cost, the
            // reason it is unavailable and the references stay in view at every window height.
            VStack(spacing: 0) {
                LuttyWorkspacePage(title: "AI Generation", scrollTarget: presentation.scrollTarget,
                                   scrollRevision: presentation.reveal) {
                    // One status banner sits tight above the prompt, so a service error while disconnected costs no
                    // more height than the connect banner alone and all three output rows stay above the pinned bar.
                    VStack(alignment: .leading, spacing: 10) {
                        statusBanner
                        GenerationComposer(workspace: workspace, model: model, draft: model.draft(model.mode),
                                           showOptions: { revealOptions(model.draft(model.mode)) })
                    }
                    Divider()
                    InspectorSection(title: "Clean Up", symbol: "wand.and.stars", expanded: $cleanupOpen) {
                        cleanupControls
                    }
                    .id(Self.cleanupSection)
                }
                GenerationActionBar(workspace: workspace, model: model, draft: model.draft(model.mode))
            }
        } inspector: {
            accountControls
            Divider()
            jobsPanel
        }
        .foregroundStyle(LuttyTheme.primary)
        .task { if !workspace.isCaptureSession { await model.open() } }
        .onChange(of: model.cleanupRequest, initial: true) {
            if model.consumeCleanupOpen() {
                cleanupOpen = true
                revealCleanup()
            }
        }
        .onChange(of: cleanupOpen, initial: true) {
            // Review Generation Cost and the other shortcuts act on the active draft. A collapsed Clean Up is not
            // on screen, so the visible composer takes over rather than quoting a hidden cleanup prompt.
            if !cleanupOpen, model.activeDraft.cleanup { model.activate(model.draft(model.mode)) }
        }
        .onChange(of: model.message) { _, message in
            // The banner may truncate a long message; VoiceOver hears all of it as it arrives.
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onChange(of: model.focusRequest) {
            if model.activeDraft.cleanup {
                cleanupOpen = true
                revealCleanup()
            }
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

    private func revealCleanup() {
        presentation.scrollTarget = Self.cleanupSection
        presentation.reveal += 1
    }

    private func revealOptions(_ draft: GenerationDraft) {
        draft.optionsExpanded = true
        presentation.scrollTarget = GenerationComposer.optionsSection
        presentation.reveal += 1
    }

    /// The name the model's tile shows, for the review sheet, which also keeps the ID.
    private func modelName(_ id: String) -> String? {
        let drafts = GenerationWorkspace.modes.map(model.draft) + [model.cleanupDraft]
        for draft in drafts {
            if let details = draft.details, details.id == id { return details.name }
            if let entry = draft.catalog.first(where: { $0.id == id }) { return entry.name }
        }
        return nil
    }

    /// Connection and spending controls sit above the job list so the main column starts with the prompt.
    private var accountControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // While disconnected, the banner at the top of the page is the one place to connect.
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

    /// The page's one status line when disconnected: the connect banner, which also carries any error or notice.
    /// While connected, notices appear beside Review Cost in the pinned bar (`GenerationActionBar`), so they never
    /// push the SVG row under the bar.
    @ViewBuilder private var statusBanner: some View {
        if !model.hasCredential {
            connectBanner(message: model.message)
        }
    }

    /// What a key is for, in about one button's height so the three output rows stay above the pinned bar.
    /// OpenRouter lists models without a key, so the banner does not claim a key is needed to see them.
    /// A message replaces the bold title and the sentence about listing models, keeping the banner at two lines
    /// for a typical error; a long one gets a third line, with the full text in the tooltip and to VoiceOver.
    /// In a narrow column the buttons move below the text rather than squeezing it.
    private func connectBanner(message: String?) -> some View {
        let detail = message == nil
            ? "Models are listed without a key. Connect one to review costs; nothing is sent until you approve a cost."
            : "OpenRouter is not connected. Connect a key to review costs; nothing is sent until you approve a cost."
        let full = (message ?? "OpenRouter is not connected.") + " " + detail
        let symbol = message == nil ? "key" : "info.circle"
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Image(systemName: symbol).accessibilityHidden(true)
                connectText(message: message, detail: detail, full: full)
                    .frame(minWidth: 240, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 8)
                connectActions(dismissible: message != nil)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol).accessibilityHidden(true)
                    connectText(message: message, detail: detail, full: full)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    connectActions(dismissible: message != nil)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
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
            .lineLimit(message == nil ? 2 : 3)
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

    @ViewBuilder private var cleanupControls: some View {
        if let source = model.cleanupSource {
            HStack(spacing: 10) {
                Label(source.file.lastPathComponent, systemImage: source.isVideo ? "film" : "photo")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if workspace.selection != source.file { useSelection }
            }
            if source.isVideo {
                HStack(spacing: 8) {
                    cleanupTarget(.frame, symbol: "viewfinder", available: source.frame != nil)
                    cleanupTarget(.clip, symbol: "film", available: source.isMP4)
                    if workspace.selection == source.file {
                        LuttyIconButton(title: "Local Audio Tools", systemImage: "waveform",
                                        detail: "Adjust noise, voice, equalizer and loudness on this Mac.", showsTitle: true) {
                            workspace.openAudioTools()
                        }
                    }
                }
                Text(cleanupVideoNote(source))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.cleanupDraft.references.isEmpty {
                cleanupPresets
                GenerationDraftEditor(workspace: workspace, model: model, draft: model.cleanupDraft)
                    .id(model.cleanupTarget)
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
            useSelection
        }
    }

    private var cleanupPresets: some View {
        HStack(spacing: 8) {
            cleanupPreset("Denoise", symbol: "sparkles", mode: .denoise)
            cleanupPreset("Restore Color", symbol: "circle.lefthalf.filled", mode: .color)
            cleanupPreset("Custom", symbol: "square.and.pencil", mode: .custom)
        }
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
                .padding(.horizontal, 10)
                .frame(height: 34)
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

    @ViewBuilder private var jobsPanel: some View {
        LuttyIconButton(title: "Refresh Jobs", systemImage: "arrow.clockwise", showsTitle: true) {
            Task { await model.refreshJobs() }
        }
        if model.jobs.isEmpty {
            Text("Generated files and resumable jobs appear here.")
                .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
        } else {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(model.jobs) { job in jobRow(job) }
            }
        }
    }

    private func jobRow(_ job: GenerationJob) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(job.modelID.split(separator: "/").last.map(String.init) ?? job.modelID, systemImage: job.kind.symbol)
                .font(LuttyTheme.bodyFont.weight(.semibold)).lineLimit(1)
            Text(job.state.title + " · " + job.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            if let cost = job.actualUSD {
                Text("Actual \(generationMoney(cost))").font(LuttyTheme.secondaryFont.monospacedDigit())
            } else if job.reservedUSD > 0 {
                Text("Reserved \(generationMoney(job.reservedUSD))").font(LuttyTheme.secondaryFont.monospacedDigit())
            }
            if let message = job.message {
                Text(message).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            if model.waiting.contains(job.id) {
                LuttyIconButton(title: "Stop Waiting", systemImage: "stop",
                                detail: "Stop waiting on this Mac. Any remote job continues.",
                                showsTitle: true) { model.stopWaiting(job.id) }
            } else {
                switch job.state {
                case .pending, .running:
                    LuttyIconButton(title: "Resume Waiting", systemImage: "play",
                                    showsTitle: true) { model.startWaiting(job.id) }
                        .disabled(!model.hasCredential)
                case .ready:
                    LuttyIconButton(title: "Download", systemImage: "arrow.down.to.line",
                                    showsTitle: true) { model.download(job.id) }
                case .completed:
                    completedJob(job)
                default: EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private func completedJob(_ job: GenerationJob) -> some View {
        let media = job.resultFiles.filter(MediaFiles.isMedia)
        if let first = media.first {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(LuttyTheme.canvas)
                if let preview = workspace.posters.images[first] {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: job.kind.symbol).foregroundStyle(LuttyTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(first, allowsUnregistered: true) }
        }
        HStack(spacing: 8) {
            if !media.isEmpty {
                LuttyIconButton(title: "Edit Media", systemImage: "square.and.pencil",
                                detail: "Add the generated files to Media.", showsTitle: true) {
                    workspace.add(media)
                    if let first = media.first { workspace.select(first) }
                    workspace.page = .media
                }
            }
            if !job.resultFiles.isEmpty {
                LuttyIconButton(title: "Reveal in Finder", systemImage: "folder", showsTitle: true) {
                    NSWorkspace.shared.activateFileViewerSelecting(job.resultFiles)
                }
            }
        }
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

private extension GenerationJobState {
    var title: String {
        switch self {
        case .ready: "Ready to download"
        case .unresolved: "Charge unresolved"
        default: rawValue.capitalized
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
