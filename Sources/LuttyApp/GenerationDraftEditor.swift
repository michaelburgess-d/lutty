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
            .task(id: DraftModel(draft: ObjectIdentifier(draft), model: draft.selectedModelID,
                                 catalog: draft.catalogRevision)) {
                await model.loadDetails(for: draft)
            }
            .onChange(of: draft.request(outputDirectory: workspace.currentFolder)) {
                model.invalidateQuote(for: draft)
            }
    }

    private struct DraftModel: Hashable {
        let draft: ObjectIdentifier
        let model: String?
        /// A refreshed catalog reloads the selected model's details, whose limits and options may have changed.
        let catalog: Int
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
        // OpenRouter lists models without a key, so an empty list after loading means the list could not be read
        // or holds nothing for this output, not that a key is missing. The key is needed to review costs; the
        // page's banner and the Review Cost reason say so.
        if draft.cleanup { return "No compatible editing model is listed. Refresh Models to try again." }
        return "No \(draft.kind.title) models are listed. Refresh Models to try again."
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
    /// Identifies the section for `ScrollViewReader`, so the composer's Model Options button can reveal it.
    var scrollID: String?

    var body: some View {
        if let details = draft.details, Self.available(for: draft) {
            let section = InspectorSection(title: "Model Options", symbol: "slider.horizontal.3",
                                           expanded: $draft.optionsExpanded) {
                options(details)
            }
            if let scrollID { section.id(scrollID) } else { section }
        }
    }

    /// Whether the draft's chosen model has options to show.
    @MainActor static func available(for draft: GenerationDraft) -> Bool {
        guard let model = draft.details, draft.kind != .video || !draft.cleanup else { return false }
        return model.providers.count > 1 || !model.resolutions.isEmpty || !model.aspectRatios.isEmpty ||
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
                .overlay(alignment: .topLeading) {
                    if draft.prompt.isEmpty {
                        Text(placeholder)
                            .font(LuttyTheme.bodyFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .frame(height: height)
                .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(focused ? LuttyTheme.accent : LuttyTheme.divider)
                }
                .focused($focused)
                .accessibilityLabel(draft.cleanup ? "Cleanup instructions" : "\(draft.kind.title) prompt")
                .accessibilityHint(placeholder)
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

extension GenerationPromptField {
    /// An example of what to write for the active output, shown until something is typed.
    var placeholder: String {
        if draft.cleanup { return "Describe the changes, such as removing a sign or brightening the sky." }
        return switch draft.kind {
        case .video: "Describe the video: subject, setting, camera movement and mood."
        case .image: "Describe the image: subject, setting, lighting and style."
        case .svg: "Describe the artwork: shapes, colours and style."
        }
    }
}

/// The current mode's reference files as one compact strip: a header with the count and add actions, then a
/// row of file chips with their role and remove buttons. It lives in `GenerationActionBar`, so it stays short.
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
            let selected = workspace.selection
            let useSelectedBlocker = EditorLabels.selectedReferenceBlocker(
                selection: selected?.lastPathComponent, isStill: selected.map(GradeEngine.isStill) == true,
                count: draft.references.count, limit: details.maximumReferences, output: draft.kind.title)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    // Each mode keeps its own references; the title says which mode these belong to.
                    Text(draft.cleanup ? "References" : "\(draft.kind.title) References").font(LuttyTheme.sectionFont)
                        .accessibilityAddTraits(.isHeader)
                    if details.maximumReferences > 0 {
                        Text("\(draft.references.count) of \(details.maximumReferences)")
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(draft.references.count > details.maximumReferences ? .orange : LuttyTheme.secondary)
                            .accessibilityLabel("\(draft.references.count) of \(details.maximumReferences) references")
                    }
                    if details.maximumReferences > 0 {
                        LuttyIconButton(title: "Choose Reference Files", systemImage: "paperclip") {
                            model.activate(draft)
                            draft.choosingReferences = true
                        }
                        .disabled(draft.references.count >= details.maximumReferences)
                        LuttyIconButton(title: "Use Selected Media", systemImage: "photo.badge.plus",
                                        detail: useSelectedBlocker ?? "Add the selected photo as a reference.",
                                        shortcut: .addGenerationReference) {
                            if let selected = workspace.selection { model.addReferences([selected], to: draft) }
                        }
                        .disabled(useSelectedBlocker != nil)
                        .accessibilityHint(useSelectedBlocker ?? "")
                        // The count already shows a full strip; a selected clip or no selection says why here.
                        if let useSelectedBlocker, draft.references.count < details.maximumReferences {
                            Text(useSelectedBlocker)
                                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1).truncationMode(.tail)
                                .help(useSelectedBlocker)
                                .accessibilityHidden(true)
                        }
                    }
                    Spacer(minLength: 0)
                    if !draft.references.isEmpty, details.maximumReferences > 0 {
                        Toggle("Strip Metadata", isOn: $draft.stripMetadata)
                            .font(LuttyTheme.secondaryFont)
                            .fixedSize()
                            .accessibilityLabel("Strip reference metadata before upload")
                            .optionTooltip("Strip Metadata", detail: "Remove location, camera and other metadata from reference files before upload.")
                    }
                }
                if draft.references.count > details.maximumReferences {
                    Text("Remove references to meet this model’s limit of \(details.maximumReferences).")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !draft.references.isEmpty {
                    // One row however many files there are; it scrolls sideways and keyboard focus scrolls with it.
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(draft.references, id: \.file) { reference in
                                chip(reference.file, details: details)
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .scrollIndicators(.never)
                    .accessibilityLabel("Reference files")
                }
            }
        }
    }

    private func chip(_ file: URL, details: GenerationModel) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "photo").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
            Text(file.lastPathComponent)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 160, alignment: .leading)
            if details.referenceRoles.count > 1 {
                LuttyPicker("Reference role", selection: role(for: file),
                            choices: details.referenceRoles.map { .init($0, $0.title) }, showsTitle: false)
                    .fixedSize()
            }
            LuttyIconButton(title: "Remove \(file.lastPathComponent)", systemImage: "xmark.circle") {
                draft.references.removeAll { $0.file == file }
            }
        }
        .font(LuttyTheme.secondaryFont)
        .padding(.leading, 7)
        .padding(.vertical, 2)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
        .optionTooltip(file.lastPathComponent, detail: file.deletingLastPathComponent().path)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(file.lastPathComponent)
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
        let enabled = model.canReview(draft)
        let reason = enabled ? nil : blocker?.message(output: draft.kind.title, cleanup: draft.cleanup)
        HStack(spacing: 10) {
            Spacer(minLength: 6)
            // A disabled button says what is missing, beside it and in its tooltip and VoiceOver hint.
            if let reason {
                Text(reason)
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            LuttyIconButton(title: "Review Cost", systemImage: "checklist",
                            detail: reason ?? "Inspect the model, price limit, and attached files before sending a paid job.",
                            prominent: true, showsTitle: true) {
                model.review(folder: workspace.currentFolder, draft: draft)
            }
            .disabled(!enabled)
            .accessibilityHint(reason ?? "")
            .accessibilityIdentifier(draft.cleanup ? "lutty.generation.cleanupReview" : "lutty.generation.review")
        }
    }

    private var blocker: GenerationReviewBlocker? {
        GenerationReviewBlocker.first(hasCredential: model.hasCredential, working: model.working,
                                      hasModel: draft.details != nil, prompt: draft.prompt,
                                      referenceCount: draft.references.count,
                                      referenceLimit: draft.details?.maximumReferences, cleanup: draft.cleanup)
    }
}

extension [GenerationModel] {
    func matching(_ search: String) -> [GenerationModel] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return self }
        return filter { $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }
}
