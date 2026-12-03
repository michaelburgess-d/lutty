import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct GenerationDraftEditor: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    @FocusState private var promptFocused: Bool
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var choosingReferences = false
        @Published var optionsOpen = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            modelCatalog
            if let details = draft.details, draft.kind != .video || !draft.cleanup {
                if hasOptions(details) {
                    InspectorSection(title: "Model Options", symbol: "slider.horizontal.3",
                                     expanded: $presentation.optionsOpen) {
                        modelOptions(details)
                    }
                }
            }
            promptField
            if !draft.cleanup { referenceOptions }
            HStack {
                Spacer(minLength: 6)
                LuttyIconButton(title: "Review Cost", systemImage: "checklist",
                                detail: "Inspect the model, price limit, and attached files before sending a paid job.",
                                prominent: true, showsTitle: true) {
                    model.review(folder: workspace.currentFolder, draft: draft)
                }
                .disabled(!model.canReview(draft))
            }
        }
        .task(id: model.catalogRevision) { if !workspace.isCaptureSession { await model.loadModels(for: draft) } }
        .task(id: draft.selectedModelID) { await model.loadDetails(for: draft) }
        .onChange(of: model.focusRequest, initial: true) {
            if model.consumePromptFocus(for: draft) { promptFocused = true }
        }
        .onChange(of: promptFocused) {
            if promptFocused { model.activate(draft) }
        }
        .onChange(of: draft.request(outputDirectory: workspace.currentFolder)) {
            model.invalidateQuote(for: draft)
        }
        .fileImporter(isPresented: $presentation.choosingReferences, allowedContentTypes: [.image],
                      allowsMultipleSelection: true) {
            switch $0 {
            case let .success(files): model.addReferences(files, to: draft)
            case .failure: model.message = "The selected reference files could not be opened."
            }
        }
    }

    private var filteredModels: [GenerationModel] {
        guard !draft.search.isEmpty else { return draft.catalog }
        return draft.catalog.filter {
            $0.name.localizedCaseInsensitiveContains(draft.search) || $0.id.localizedCaseInsensitiveContains(draft.search)
        }
    }

    private var modelCatalog: some View {
        let available = filteredModels
        return VStack(alignment: .leading, spacing: 7) {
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
                Text(noModelsMessage)
                    .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(available) { entry in modelTile(entry) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(height: 78)
                .accessibilityLabel("\(draft.cleanup ? "Cleanup" : draft.kind.title) models")
            }
        }
    }

    private var noModelsMessage: String {
        if !draft.search.isEmpty { return "No matching models." }
        if draft.cleanup { return "No compatible editing model is currently available." }
        return "No models are currently available for this output."
    }

    private func modelTile(_ entry: GenerationModel) -> some View {
        let selected = entry.id == draft.selectedModelID
        let text = entry.tileText
        return Button {
            model.activate(draft)
            draft.selectModel(entry.id)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: entry.symbol).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                Text(text.title)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                if !text.subtitle.isEmpty {
                    Text(text.subtitle)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 5)
            .frame(width: 132, height: 77)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(entry.name, detail: entry.description.isEmpty ? entry.id : String(entry.description.prefix(240)))
    }

    private func hasOptions(_ model: GenerationModel) -> Bool {
        model.providers.count > 1 || !model.resolutions.isEmpty || !model.aspectRatios.isEmpty ||
            !model.qualities.isEmpty || (!model.outputFormats.isEmpty && draft.kind == .image) ||
            !model.durations.isEmpty || model.supportsAudio
    }

    private func modelOptions(_ details: GenerationModel) -> some View {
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

    private var promptField: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(draft.cleanup ? "Changes to Make" : "Prompt")
                .font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
            TextEditor(text: $draft.prompt)
                .font(LuttyTheme.bodyFont)
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(height: 87)
                .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(promptFocused ? LuttyTheme.accent : LuttyTheme.divider)
                }
                .focused($promptFocused)
                .accessibilityLabel(draft.cleanup ? "Cleanup instructions" : "\(draft.kind.title) prompt")
        }
    }

    @ViewBuilder private var referenceOptions: some View {
        if let details = draft.details, details.maximumReferences > 0 || !draft.references.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("References").font(LuttyTheme.sectionFont)
                    if details.maximumReferences > 0 {
                        LuttyIconButton(title: "Choose Reference Files", systemImage: "paperclip") {
                            model.activate(draft)
                            presentation.choosingReferences = true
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
