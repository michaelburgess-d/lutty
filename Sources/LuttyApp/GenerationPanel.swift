import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct GenerationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @FocusState private var promptFocused: Bool
    @StateObject private var presentation = Presentation()
    @AppStorage("LuttyGenerationShowModels") private var showModels = true
    @AppStorage("LuttyGenerationShowOptions") private var showOptions = true

    @MainActor private final class Presentation: ObservableObject {
        @Published var sheet: SettingsSheet?
        @Published var choosingReferences = false
        @Published var modelLimit = 8
    }

    private enum SettingsSheet: String, Identifiable {
        case key, budget
        var id: Self { self }
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TabHeading(title: "AI Generation", page: .generation, wide: true)
                    if let message = model.message { notice(message) }
                    HStack {
                        outputOptions
                        Spacer()
                        LuttyIconButton(title: model.hasCredential ? "OpenRouter Key" : "Connect OpenRouter",
                                        systemImage: "key") { presentation.sheet = .key }
                    }
                    InspectorSection(title: "Models", symbol: "sparkle.magnifyingglass", expanded: $showModels) {
                        modelCatalog
                    }
                    if let details = model.activeDetails {
                        InspectorSection(title: "Model Options", symbol: "slider.horizontal.3", expanded: $showOptions) {
                            modelOptions(details)
                        }
                    }
                    promptField
                    referenceOptions
                    reviewAction
                }
                .padding(18)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            Rectangle().fill(LuttyTheme.divider).frame(width: 1)
            jobsPanel.frame(minWidth: 224, idealWidth: 260, maxWidth: 275)
        }
        .foregroundStyle(LuttyTheme.primary)
        .task(id: model.kind) { if !workspace.isCaptureSession { await model.loadModels() } }
        .task(id: model.selectedModelID) { await model.loadDetails() }
        .onChange(of: model.focusRequest) { _, _ in promptFocused = true }
        .onChange(of: model.search) { _, _ in presentation.modelLimit = 8 }
        .onChange(of: model.kind) { _, _ in
            model.search = ""
            presentation.modelLimit = 8
        }
        .onChange(of: model.request(folder: workspace.currentFolder)) { _, _ in model.quote = nil }
        .fileImporter(isPresented: $presentation.choosingReferences, allowedContentTypes: [.image], allowsMultipleSelection: true) {
            switch $0 {
            case let .success(files): model.addReferences(files)
            case .failure: model.message = "The selected reference files could not be opened."
            }
        }
        .sheet(item: $presentation.sheet) { active in
            switch active {
            case .key: GenerationKeySheet(model: model)
            case .budget: GenerationBudgetSheet(model: model)
            }
        }
        .sheet(isPresented: Binding(get: { model.quote != nil }, set: { if !$0 { model.quote = nil } })) {
            if let quote = model.quote { GenerationReviewSheet(quote: quote, budget: model.budget, submit: model.submit) }
        }
    }

    private var outputOptions: some View {
        HStack(spacing: 8) {
            ForEach(GenerationKind.allCases) { kind in
                let active = kind == model.kind
                Button { model.kind = kind } label: {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 38)
                        .padding(.vertical, 10)
                        .background { LuttyTheme.optionSurface(selected: active) }
                        .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.title)
                .accessibilityAddTraits(active ? .isSelected : [])
                .optionTooltip(kind.title, detail: "Show models for \(kind.title.lowercased()) output.")
            }
        }
    }

    private var filteredModels: [GenerationModel] {
        model.models.filter {
            $0.kind == model.kind && (model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search) ||
                $0.id.localizedCaseInsensitiveContains(model.search))
        }
    }

    private var modelCatalog: some View {
        let available = filteredModels
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Search models", text: $model.search)
                    .frame(maxWidth: 186)
                LuttyIconButton(title: "Refresh Models", systemImage: "arrow.clockwise") {
                    Task { await model.loadModels(refresh: true) }
                }
                    .disabled(model.loadingModels)
            }
            if model.loadingModels && available.isEmpty {
                ProgressView("Loading models").controlSize(.small)
            } else if available.isEmpty {
                Text(model.search.isEmpty ? "No models are currently available for this output." : "No matching models.")
                    .font(.callout).foregroundStyle(LuttyTheme.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 143), spacing: 8)], spacing: 8) {
                    ForEach(available.prefix(presentation.modelLimit)) { entry in modelTile(entry) }
                }
                if available.count > presentation.modelLimit {
                    LuttyIconButton(title: "Show More Models", systemImage: "plus.square") { presentation.modelLimit += 12 }
                }
                if let selected = model.models.first(where: { $0.id == model.selectedModelID && $0.kind == model.kind }) {
                    Text(selected.name)
                        .font(.system(size: 12)).foregroundStyle(LuttyTheme.secondary)
                        .help(selected.id)
                }
            }
        }
    }

    private func modelTile(_ entry: GenerationModel) -> some View {
        let selected = entry.id == model.selectedModelID
        let text = entry.tileText
        return Button { model.selectedModelID = entry.id } label: {
            VStack(spacing: 6) {
                Image(systemName: entry.symbol).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                LuttyOptionLabel(title: text.title, subtitle: text.subtitle)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 82)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(entry.name, detail: entry.description.isEmpty ? entry.id : String(entry.description.prefix(230)))
    }

    private func modelOptions(_ details: GenerationModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if details.providers.count > 1 {
                picker("Provider", selection: $model.provider, values: details.providers)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), alignment: .leading)], alignment: .leading, spacing: 7) {
                if !details.resolutions.isEmpty { picker("Resolution", selection: $model.resolution, values: details.resolutions) }
                if !details.aspectRatios.isEmpty { picker("Aspect ratio", selection: $model.aspectRatio, values: details.aspectRatios) }
                if !details.qualities.isEmpty { picker("Quality", selection: $model.quality, values: details.qualities) }
                if !details.outputFormats.isEmpty, model.kind == .image {
                    picker("File format", selection: $model.outputFormat, values: details.outputFormats)
                }
                if !details.durations.isEmpty {
                    LuttyPicker("Duration", selection: $model.duration,
                                choices: [.init(0, "Automatic")] + details.durations.map { .init($0, "\($0) s") })
                }
                if details.supportsAudio {
                    LuttyPicker("Audio", selection: $model.audio,
                                choices: [.init(nil, "Automatic"), .init(true, "On"), .init(false, "Off")])
                }
            }
        }
        .controlSize(.small)
    }

    private func picker(_ title: String, selection: Binding<String>, values: [String]) -> some View {
        LuttyPicker(title, selection: selection, choices: [.init("", "Automatic")] + values.map { .init($0, $0) })
    }

    private var promptField: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Prompt").font(.headline).accessibilityAddTraits(.isHeader)
            TextEditor(text: $model.prompt)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(minHeight: 86, idealHeight: 98)
                .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(promptFocused ? LuttyTheme.accent : LuttyTheme.divider) }
                .focused($promptFocused)
                .accessibilityLabel("Generation prompt")
        }
    }

    @ViewBuilder private var referenceOptions: some View {
        if let details = model.activeDetails, details.maximumReferences > 0 || !model.references.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("References").font(.headline)
                    Spacer()
                    if details.maximumReferences > 0 {
                        LuttyIconButton(title: "Choose Reference Files", systemImage: "paperclip") {
                            presentation.choosingReferences = true
                        }
                            .disabled(model.references.count >= details.maximumReferences)
                        LuttyIconButton(title: "Use Selected Media", systemImage: "photo.badge.plus",
                                        shortcut: .addGenerationReference) {
                            if let selected = workspace.selection { model.addReferences([selected]) }
                        }
                        .disabled(workspace.selection.map(GradeEngine.isStill) != true ||
                                  model.references.count >= details.maximumReferences)
                    }
                }
                if details.maximumReferences == 0 {
                    Text("This model does not accept references. The listed files will stay local.")
                        .font(.caption).foregroundStyle(LuttyTheme.secondary)
                } else if model.references.count > details.maximumReferences {
                    Text("Remove references to meet this model’s limit of \(details.maximumReferences).")
                        .font(.caption).foregroundStyle(.orange)
                }
                ForEach(model.references, id: \.file) { reference in
                    let file = reference.file
                    HStack {
                        Label(file.lastPathComponent, systemImage: "doc").lineLimit(1)
                        Spacer()
                        if details.referenceRoles.count > 1 {
                            LuttyPicker("Reference role", selection: role(for: file),
                                        choices: details.referenceRoles.map { .init($0, $0.title) }, showsTitle: false)
                        }
                        LuttyIconButton(title: "Remove \(file.lastPathComponent)", systemImage: "xmark.circle") {
                            model.references.removeAll { $0.file == file }
                        }
                    }
                    .font(.callout)
                }
                if !model.references.isEmpty, details.maximumReferences > 0 {
                    Toggle("Strip reference metadata before upload", isOn: $model.stripMetadata)
                }
            }
        }
    }

    private func role(for file: URL) -> Binding<GenerationReferenceRole?> {
        Binding(get: { model.references.first { $0.file == file }?.role }, set: { role in
            model.assignReferenceRole(role, to: file)
        })
    }

    private var reviewAction: some View {
        HStack {
            LuttyIconButton(title: "Budget", systemImage: "gauge.medium") { presentation.sheet = .budget }
            if let cap = model.budget.perJobUSD {
                Text("\(generationMoney(cap)) per job")
                    .font(.caption).foregroundStyle(LuttyTheme.secondary)
            }
            Spacer()
            if model.working { ProgressView().controlSize(.small) }
            LuttyIconButton(title: "Review Cost", systemImage: "checklist",
                            detail: "Inspect the provider, price limit, and references before sending a paid job.",
                            shortcut: .reviewGeneration, prominent: true) { model.review(folder: workspace.currentFolder) }
                .disabled(!model.canReview)
        }
    }

    private var jobsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Jobs").font(.headline)
                Spacer()
                LuttyIconButton(title: "Refresh Local Jobs", systemImage: "arrow.clockwise") { Task { await model.refreshJobs() } }
            }
            if model.jobs.isEmpty {
                Text("Generated files and resumable jobs appear here.")
                    .font(.callout).foregroundStyle(LuttyTheme.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.jobs) { job in jobRow(job) }
                    }
                }
            }
        }
        .padding(13)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(LuttyTheme.rail)
    }

    private func jobRow(_ job: GenerationJob) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(job.modelID.split(separator: "/").last.map(String.init) ?? job.modelID, systemImage: job.kind.symbol)
                .font(.callout.weight(.semibold)).lineLimit(1)
            Text(job.state.title + " · " + job.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(LuttyTheme.secondary)
            if let cost = job.actualUSD {
                Text("Actual \(generationMoney(cost))").font(.caption.monospacedDigit())
            } else if job.reservedUSD > 0 {
                Text("Reserved \(generationMoney(job.reservedUSD))").font(.caption.monospacedDigit())
            }
            if let message = job.message {
                Text(message).font(.caption).foregroundStyle(LuttyTheme.secondary)
            }
            if model.waiting.contains(job.id) {
                LuttyIconButton(title: "Stop Waiting", systemImage: "stop",
                                detail: "Stop waiting on this Mac. Any remote job continues.") { model.stopWaiting(job.id) }
            } else {
                switch job.state {
                case .pending, .running:
                    LuttyIconButton(title: "Resume Waiting", systemImage: "play") { model.startWaiting(job.id) }
                        .disabled(!model.hasCredential)
                case .ready:
                    LuttyIconButton(title: "Download", systemImage: "arrow.down.to.line") { model.download(job.id) }
                case .completed:
                    completedJob(job)
                default: EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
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
                LuttyIconButton(title: "Edit Generated Media", systemImage: "square.and.pencil") {
                    workspace.add(media)
                    if let first = media.first { workspace.select(first) }
                    workspace.page = .media
                }
            }
            if !job.resultFiles.isEmpty {
                LuttyIconButton(title: "Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(job.resultFiles)
                }
            }
        }
    }

    private func notice(_ message: String) -> some View {
        HStack {
            Label(message, systemImage: "info.circle").font(.callout)
            Spacer()
            LuttyIconButton(title: "Dismiss Notice", systemImage: "xmark") { model.message = nil }
        }
        .padding(8)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
    }
}

extension GenerationKind {
    fileprivate var title: String {
        switch self {
        case .image: "Image"
        case .video: "Video"
        case .svg: "SVG"
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .svg: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}

private extension GenerationReferenceRole {
    var title: String {
        switch self {
        case .reference: "Reference"
        case .firstFrame: "First frame"
        case .lastFrame: "Last frame"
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

private extension GenerationModel {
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
