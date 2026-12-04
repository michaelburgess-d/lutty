import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The full editor for one draft: model catalog, options, prompt and cost review. Clean Up uses it directly.
/// The generation composer builds the same parts around one shared prompt and three model rows.
struct GenerationDraftEditor: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GenerationModelCatalog(workspace: workspace, model: model, draft: draft)
            GenerationModelOptions(draft: draft)
            GenerationPromptField(workspace: workspace, model: model, draft: draft)
            if !draft.cleanup { GenerationReferences(workspace: workspace, model: model, draft: draft) }
            GenerationReviewButton(workspace: workspace, model: model, draft: draft)
        }
        .generationDraftTasks(workspace: workspace, model: model, draft: draft)
    }
}

extension View {
    /// Loads the selected model's details and drops a stale quote whenever the request changes.
    func generationDraftTasks(workspace: Workspace, model: GenerationWorkspace, draft: GenerationDraft) -> some View {
        modifier(GenerationDraftTasks(workspace: workspace, model: model, draft: draft))
    }
}

private struct GenerationDraftTasks: ViewModifier {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    func body(content: Content) -> some View {
        content
            .task(id: DraftModel(draft: ObjectIdentifier(draft), model: draft.selectedModelID)) {
                await model.loadDetails(for: draft)
            }
            .onChange(of: draft.request(outputDirectory: workspace.currentFolder)) {
                model.invalidateQuote(for: draft)
            }
    }

    private struct DraftModel: Hashable {
        let draft: ObjectIdentifier
        let model: String?
    }
}

struct GenerationModelCatalog: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        let available = draft.catalog.matching(draft.search)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                TextField("Search models", text: $draft.search)
                    .font(LuttyTheme.bodyFont)
                    .frame(maxWidth: 290)
                LuttyIconButton(title: "Refresh Models", systemImage: "arrow.clockwise") {
                    Task { await model.loadModels(for: draft, refresh: true) }
                }
                .disabled(draft.loading)
            }
            if draft.loading && available.isEmpty {
                ProgressView("Loading models").controlSize(.small)
            } else if available.isEmpty {
                Text(GenerationModelTiles.emptyMessage(for: draft))
                    .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            } else {
                GenerationModelTiles(model: model, draft: draft, models: available, active: true)
                    .accessibilityLabel("\(draft.cleanup ? "Cleanup" : draft.kind.title) models")
            }
        }
        .task(id: model.catalogRevision) { if !workspace.isCaptureSession { await model.loadModels(for: draft) } }
    }
}

/// A horizontal row of model tiles for one draft.
struct GenerationModelTiles: View {
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    let models: [GenerationModel]
    /// Only the active draft's selection is drawn as selected, so the page shows one chosen model at a time.
    let active: Bool
    var compact = false
    var choose: (() -> Void)?

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: compact ? 6 : 8) {
                ForEach(models) { entry in tile(entry) }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(height: compact ? 60 : 78)
    }

    static func emptyMessage(for draft: GenerationDraft) -> String {
        if !draft.search.isEmpty { return "No matching models." }
        if draft.cleanup { return "No compatible editing model is currently available." }
        return "No models are currently available for this output."
    }

    private func tile(_ entry: GenerationModel) -> some View {
        let chosen = entry.id == draft.selectedModelID
        let selected = chosen && active
        let text = entry.tileText
        return Button {
            choose?()
            model.activate(draft)
            draft.selectModel(entry.id)
        } label: {
            VStack(spacing: compact ? 2 : 3) {
                Image(systemName: entry.symbol).font(.system(size: compact ? 13 : 15, weight: .medium))
                    .foregroundStyle(chosen ? LuttyTheme.accent : LuttyTheme.secondary)
                Text(text.title)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                if !text.subtitle.isEmpty {
                    Text(text.subtitle)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(compact ? 1 : 2)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 5)
            .frame(width: compact ? 116 : 132, height: compact ? 59 : 77)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.name)
        .accessibilityValue(chosen ? (active ? "Selected" : "Chosen for \(draft.kind.title)") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(entry.name, detail: entry.description.isEmpty ? entry.id : String(entry.description.prefix(240)))
    }
}

struct GenerationModelOptions: View {
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        if let details = draft.details, draft.kind != .video || !draft.cleanup, hasOptions(details) {
            InspectorSection(title: "Model Options", symbol: "slider.horizontal.3", expanded: $draft.optionsExpanded) {
                options(details)
            }
        }
    }

    private func hasOptions(_ model: GenerationModel) -> Bool {
        model.providers.count > 1 || !model.resolutions.isEmpty || !model.aspectRatios.isEmpty ||
            !model.qualities.isEmpty || (!model.outputFormats.isEmpty && draft.kind == .image) ||
            !model.durations.isEmpty || model.supportsAudio
    }

    private func options(_ details: GenerationModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if details.providers.count > 1 {
                picker("Provider", selection: $draft.provider, values: details.providers)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), alignment: .leading)], alignment: .leading, spacing: 9) {
                if !details.resolutions.isEmpty { picker("Resolution", selection: $draft.resolution, values: details.resolutions) }
                if !details.aspectRatios.isEmpty { picker("Aspect ratio", selection: $draft.aspectRatio, values: details.aspectRatios) }
                if !details.qualities.isEmpty { picker("Quality", selection: $draft.quality, values: details.qualities) }
                if !details.outputFormats.isEmpty, draft.kind == .image {
                    picker("File format", selection: $draft.outputFormat, values: details.outputFormats.filter { $0 != "svg" })
                }
                if !details.durations.isEmpty {
                    LuttyPicker("Duration", selection: $draft.duration,
                                choices: [.init(0, "Automatic")] + details.durations.map { .init($0, "\($0) s") })
                }
                if details.supportsAudio {
                    LuttyPicker("Audio", selection: $draft.audio,
                                choices: [.init(nil, "Automatic"), .init(true, "On"), .init(false, "Off")])
                }
            }
        }
        .font(LuttyTheme.bodyFont)
    }

    private func picker(_ title: String, selection: Binding<String>, values: [String]) -> some View {
        LuttyPicker(title, selection: selection, choices: [.init("", "Automatic")] + values.map { .init($0, $0) })
    }
}

struct GenerationPromptField: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    var title: String?
    var height: CGFloat = 87
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title ?? (draft.cleanup ? "Changes to Make" : "Prompt"))
                .font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
            TextEditor(text: $draft.prompt)
                .font(LuttyTheme.bodyFont)
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(height: height)
                .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(focused ? LuttyTheme.accent : LuttyTheme.divider)
                }
                .focused($focused)
                .accessibilityLabel(draft.cleanup ? "Cleanup instructions" : "\(draft.kind.title) prompt")
                .accessibilityIdentifier(draft.cleanup ? "lutty.generation.cleanupPrompt" : "lutty.generation.prompt")
        }
        .onChange(of: model.focusRequest, initial: true) {
            if model.consumePromptFocus(for: draft) { focused = true }
        }
        .onChange(of: ObjectIdentifier(model.activeDraft)) {
            // A focus request issued while switching modes targets the draft that has just become active.
            if model.consumePromptFocus(for: draft) { focused = true }
        }
        .onChange(of: focused) {
            if focused { model.activate(draft) }
        }
    }
}

struct GenerationReferences: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        content
            .fileImporter(isPresented: $draft.choosingReferences, allowedContentTypes: [.image], allowsMultipleSelection: true) {
                switch $0 {
                case let .success(files): model.addReferences(files, to: draft)
                case .failure: model.message = "The selected reference files could not be opened."
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let details = draft.details, details.maximumReferences > 0 || !draft.references.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("References").font(LuttyTheme.sectionFont)
                    if details.maximumReferences > 0 {
                        LuttyIconButton(title: "Choose Reference Files", systemImage: "paperclip") {
                            model.activate(draft)
                            draft.choosingReferences = true
                        }
                        .disabled(draft.references.count >= details.maximumReferences)
                        LuttyIconButton(title: "Use Selected Media", systemImage: "photo.badge.plus",
                                        shortcut: .addGenerationReference) {
                            if let selected = workspace.selection { model.addReferences([selected], to: draft) }
                        }
                        .disabled(workspace.selection.map(GradeEngine.isStill) != true ||
                                  draft.references.count >= details.maximumReferences)
                    }
                }
                if draft.references.count > details.maximumReferences {
                    Text("Remove references to meet this model’s limit of \(details.maximumReferences).")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                }
                ForEach(draft.references, id: \.file) { reference in
                    let file = reference.file
                    HStack {
                        Label(file.lastPathComponent, systemImage: "doc").lineLimit(1)
                        Spacer()
                        if details.referenceRoles.count > 1 {
                            LuttyPicker("Reference role", selection: role(for: file),
                                        choices: details.referenceRoles.map { .init($0, $0.title) }, showsTitle: false)
                        }
                        LuttyIconButton(title: "Remove \(file.lastPathComponent)", systemImage: "xmark.circle") {
                            draft.references.removeAll { $0.file == file }
                        }
                    }
                    .font(LuttyTheme.bodyFont)
                }
                if !draft.references.isEmpty, details.maximumReferences > 0 {
                    Toggle("Strip reference metadata before upload", isOn: $draft.stripMetadata)
                }
            }
        }
    }

    private func role(for file: URL) -> Binding<GenerationReferenceRole?> {
        Binding(get: { draft.references.first { $0.file == file }?.role }, set: { role in
            draft.assignReferenceRole(role, to: file)
        })
    }
}

struct GenerationReviewButton: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        HStack {
            Spacer(minLength: 6)
            LuttyIconButton(title: "Review Cost", systemImage: "checklist",
                            detail: "Inspect the model, price limit, and attached files before sending a paid job.",
                            prominent: true, showsTitle: true) {
                model.review(folder: workspace.currentFolder, draft: draft)
            }
            .disabled(!model.canReview(draft))
            .accessibilityIdentifier(draft.cleanup ? "lutty.generation.cleanupReview" : "lutty.generation.review")
        }
    }
}

extension [GenerationModel] {
    func matching(_ search: String) -> [GenerationModel] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return self }
        return filter { $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }
}
