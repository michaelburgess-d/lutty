import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyGeneration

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
    @ObservedObject private var settings = LuttySettings.shared

    func body(content: Content) -> some View {
        content
            .task(id: DraftModel(draft: ObjectIdentifier(draft), model: draft.selectedModelID,
                                 catalog: draft.catalogRevision, enabled: settings.cloudAIEnabled)) {
                if settings.cloudAIEnabled {
                    await model.loadDetails(for: draft)
                }
            }
            // Prices follow the chosen settings and the list of models. Waiting a moment keeps quick changes to one look-up.
            .task(id: DraftPrices(catalog: draft.catalogRevision, settings: draft.priceSettings,
                                  models: model.displayedModels(for: draft).map(\.id), enabled: settings.cloudAIEnabled)) {
                guard settings.cloudAIEnabled, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
                await model.loadPrices(for: draft)
            }
            .onChange(of: draft.request(outputDirectory: workspace.currentFolder)) {
                model.invalidateQuote(for: draft)
            }
    }

    private struct DraftPrices: Equatable {
        let catalog: Int
        let settings: GenerationRequest
        let models: [String]
        let enabled: Bool
    }

    private struct DraftModel: Hashable {
        let draft: ObjectIdentifier
        let model: String?
        /// A refreshed catalog reloads the selected model's details, whose limits and options may have changed.
        let catalog: Int
        let enabled: Bool
    }
}

struct GenerationModelOptions: View {
    @ObservedObject var draft: GenerationDraft

    private var customOptionCount: Int {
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

    var body: some View {
        // Nested inside `Model & Options` (`generation.models`) using standard `LuttyDisclosure` settings storage.
        if let details = draft.details, Self.available(for: draft) {
            let changed = customOptionCount
            LuttyDisclosure("Options", id: "generation.options", systemImage: "slider.horizontal.3",
                            detail: changed > 0 ? "\(changed) changed" : nil,
                            level: .group) {
                options(details)
                    .padding(.leading, LuttyTheme.groupIndent)
            }
            .resetAction(title: "Reset Model Options",
                         detail: "Return all model options to Automatic.",
                         disabled: !draft.hasCustomOptions) {
                draft.resetOptions()
            }
            .accessibilityIdentifier("lutty.generation.modelOptions")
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
            // One column on the form grid, so every option's value lines up.
            VStack(alignment: .leading, spacing: 9) {
                if !details.resolutions.isEmpty { picker("Resolution", selection: $draft.resolution, values: details.resolutions) }
                if !details.aspectRatios.isEmpty { picker("Aspect ratio", selection: $draft.aspectRatio, values: details.aspectRatios) }
                if !details.qualities.isEmpty { picker("Quality", selection: $draft.quality, values: details.qualities) }
                if !details.outputFormats.isEmpty, draft.kind == .image {
                    picker("File format", selection: $draft.outputFormat, values: details.outputFormats.filter { $0 != "svg" })
                }
                if !details.durations.isEmpty {
                    LuttyPicker("Duration", selection: $draft.duration,
                                choices: [.init(0, "Automatic")] + details.durations.map { .init($0, "\($0) s") })
                        .optionTooltip("Duration", detail: "How long the video is. Longer videos usually cost more.")
                }
                if details.supportsAudio {
                    LuttyPicker("Audio", selection: $draft.audio,
                                choices: [.init(nil, "Automatic"), .init(true, "On"), .init(false, "Off")])
                        .optionTooltip("Audio", detail: "Whether the model makes sound to go with the video.")
                }
            }
        }
        .font(LuttyTheme.bodyFont)
    }

    private func picker(_ title: String, selection: Binding<String>, values: [String]) -> some View {
        LuttyPicker(title, selection: selection, choices: [.init("", "Automatic")] + values.map { .init($0, $0) })
            .optionTooltip(title, detail: "Automatic leaves this choice to the model.")
    }
}

struct GenerationPromptField: View {
    static let promptHeight: CGFloat = 96

    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    var title: String? = nil
    var height: CGFloat = GenerationPromptField.promptHeight
    @FocusState private var focused: Bool

    var body: some View {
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
            .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .strokeBorder(focused ? LuttyTheme.accent : LuttyTheme.divider)
            }
            .focused($focused)
            .accessibilityLabel(title ?? (draft.cleanup ? "Cloud Edit instructions" : "\(draft.kind.title) prompt"))
            .accessibilityHint(placeholder)
            .accessibilityIdentifier(draft.cleanup ? "lutty.generation.cleanupPrompt" : "lutty.generation.prompt")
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
        // The app no longer creates SVG; a draft is never SVG, but the kind stays for the CLI and saved jobs.
        case .svg: "Describe the image: subject, setting, lighting and style."
        }
    }
}

/// The current output's reference files as one compact block for the narrow inspector: a header with the count
/// and add actions, the reason Use Current File is unavailable, wrapping file chips with their role and remove
/// buttons, then Strip Metadata.
struct GenerationReferences: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft

    var body: some View {
        content
            .fileImporter(isPresented: $draft.choosingReferences, allowedContentTypes: [.image], allowsMultipleSelection: true) {
                switch $0 {
                case let .success(files): model.addReferences(files, to: draft)
                case .failure: model.message = "Those files couldn’t be opened."
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let details = draft.details, details.maximumReferences > 0 || !draft.references.isEmpty {
            let selected = workspace.selection
            let useSelectedBlocker = EditorLabels.selectedReferenceBlocker(
                selection: selected?.lastPathComponent, isStill: selected.map(GradeEngine.isStill) == true,
                count: draft.references.count, limit: details.maximumReferences, output: draft.kind.title)
            // Nested collapsible References group inside `Prompt` (`generation.prompt`).
            LuttyDisclosure("References", id: "generation.references",
                            detail: details.maximumReferences > 0
                                ? "\(draft.references.count) of \(details.maximumReferences)" : nil,
                            level: .group) {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    // The count already shows a full strip; a selected clip or no selection says why here.
                    if details.maximumReferences > 0, let useSelectedBlocker,
                       draft.references.count < details.maximumReferences {
                        Text(useSelectedBlocker)
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .optionTooltip("Current File", detail: useSelectedBlocker)
                            .accessibilityHidden(true)
                    }
                    if draft.references.count > details.maximumReferences {
                        Text("Remove references to meet this model’s limit of \(details.maximumReferences).")
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if details.maximumReferences > 0, workspace.columnRegions.selectorCollapsed {
                        LuttyIconButton(
                            title: "Choose Media…",
                            systemImage: "photo.on.rectangle",
                            detail: "Open the Media Tray in place to choose a reference photo.",
                            showsTitle: true
                        ) {
                            workspace.showLayoutRegion(.selector)
                        }
                    }
                    if !draft.references.isEmpty {
                        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                            ForEach(draft.references, id: \.file) { reference in
                                chip(reference.file, details: details)
                            }
                        }
                        .padding(.bottom, 2)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Reference files")
                    }
                    if !draft.references.isEmpty, details.maximumReferences > 0 {
                        Toggle("Strip Metadata", isOn: $draft.stripMetadata)
                            .font(LuttyTheme.secondaryFont)
                            .fixedSize()
                            .accessibilityLabel("Strip reference metadata before upload")
                            .optionTooltip("Strip Metadata", detail: "Remove location, camera and other metadata from reference files before upload.")
                    }
                }
                .padding(.leading, LuttyTheme.groupIndent)
            }
            .accessory {
                if details.maximumReferences > 0 {
                    LuttyIconButton(title: "Choose Reference Files", systemImage: "paperclip",
                                    detail: "Attach reference images from disk for this generation.") {
                        model.activate(draft)
                        draft.choosingReferences = true
                    }
                    .disabled(draft.references.count >= details.maximumReferences)
                    LuttyIconButton(title: "Use Current File", systemImage: "photo.badge.plus",
                                    detail: useSelectedBlocker ?? "Add the selected photo as a reference.",
                                    shortcut: .addGenerationReference) {
                        if let selected = workspace.selection { model.addReferences([selected], to: draft) }
                    }
                    .disabled(useSelectedBlocker != nil)
                    .accessibilityHint(useSelectedBlocker ?? "")
                }
            }
            .resetAction(title: "Clear References",
                         detail: "Remove all attached reference files.",
                         disabled: draft.references.isEmpty) {
                draft.references = []
            }
        }
    }

    private func chip(_ file: URL, details: GenerationModel) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "photo").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
            Text(file.lastPathComponent)
                .lineLimit(1).truncationMode(.middle)
            if details.referenceRoles.count > 1 {
                LuttyPicker("Reference role", selection: role(for: file),
                            choices: details.referenceRoles.map { .init($0, $0.title) }, showsTitle: false)
                    .fixedSize()
                    .optionTooltip("How to Use This Picture", detail: "Tells the model what the picture is for, such as the first frame or the style.")
            }
            LuttyIconButton(title: "Remove \(file.lastPathComponent)", systemImage: "xmark.circle",
                            detail: "Detach this reference file from the generation draft.") {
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
    @ObservedObject private var settings = LuttySettings.shared

    private var destinationSummary: String {
        if let folder = workspace.currentFolder {
            return "Saves to \(folder.lastPathComponent)/generated"
        }
        return "Saves to Lutty’s own folder on this Mac"
    }

    /// Opens the section that holds this output's models, as a choice made for the person.
    static func openModels(for draft: GenerationDraft) {
        if draft.cleanup {
            LuttySectionRegistry.open("generation.models")
        } else {
            let section = draft.kind == .video ? "generation.video" : "generation.image"
            LuttySectionRegistry.open(section)
            LuttySectionRegistry.open(section + ".models")
        }
    }

    var body: some View {
        let enabled = model.canReview(draft)
        let blocked = enabled ? nil : blocker
        let reason = blocked.map(message)
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyDivider()
            VStack(alignment: .leading, spacing: 2) {
                Text(destinationSummary)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier(draft.cleanup ? "lutty.generation.cleanupDestination" : "lutty.generation.destination")
                if let blocked, let reason {
                    if let fix = fix(for: blocked) {
                        Button(reason, action: fix)
                            .buttonStyle(LuttyLinkButtonStyle())
                            .accessibilityIdentifier("lutty.generation.review.blocker")
                            .optionTooltip(reason, detail: "Go to what is missing.")
                    } else {
                        Text(reason)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Nothing is sent until you approve the cost.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.review(folder: workspace.currentFolder, draft: draft)
                } label: {
                    HStack(spacing: 6) {
                        if model.working {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                        } else {
                            Image(systemName: "cloud").accessibilityHidden(true)
                        }
                        Text("Review Cost…")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(!enabled)
                .accessibilityLabel("Review Cost")
                .optionTooltip("Review Cost", detail: reason ?? "See the most this can cost before anything is sent.",
                               action: .reviewGeneration)
                .accessibilityIdentifier(draft.cleanup ? "lutty.generation.cleanupReview" : "lutty.generation.review")
                .optionTooltip(
                    "Review Cost…",
                    detail: reason ?? "See the exact price, your limit and the files that would be sent. Nothing is sent yet."
                )
                if draft.selectedModelID != nil {
                    Text(draft.selectedPrice?.text() ?? GenerationPriceHint.unknownText)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: 110, alignment: .leading)
                        .accessibilityLabel("Expected cost")
                        .accessibilityValue(draft.selectedPrice?.text() ?? GenerationPriceHint.unknownText)
                        .accessibilityIdentifier("lutty.generation.estimate")
                }
            }
        }
    }

    private func fix(for blocker: GenerationReviewBlocker) -> (() -> Void)? {
        switch blocker {
        case .noModel: return { Self.openModels(for: draft) }
        case .noPrompt: return { model.focusPrompt() }
        case .disconnected, .busy, .tooManyReferences, .needsOneSource: return nil
        }
    }

    private func message(_ blocker: GenerationReviewBlocker) -> String {
        if blocker == .noModel { return "Choose a model" }
        if blocker == .busy { return "Waiting for the current request to finish." }
        return blocker.message(output: draft.kind.title, cleanup: draft.cleanup)
    }

    private var blocker: GenerationReviewBlocker? {
        GenerationReviewBlocker.first(hasCredential: settings.cloudAIEnabled && model.hasCredential, working: model.working,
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
