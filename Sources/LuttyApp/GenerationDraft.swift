import Foundation
import LuttyCore
import SwiftUI
import LuttyGeneration

@MainActor
final class GenerationDraft: ObservableObject {
    let kind: GenerationKind
    let cleanup: Bool

    @Published var prompt = ""
    @Published var optionsExpanded = false
    @Published var choosingReferences = false
    @Published var search = ""
    @Published var provider = ""
    @Published var resolution = ""
    @Published var aspectRatio = ""
    @Published var duration = 0
    @Published var quality = ""
    @Published var outputFormat = ""
    @Published var audio: Bool?
    @Published var references: [GenerationReference] = []
    @Published var stripMetadata: Bool
    @Published private(set) var selectedModelID: String?
    @Published private(set) var catalog: [GenerationModel] = []
    @Published private(set) var details: GenerationModel?
    @Published private(set) var loading = false
    /// Counts successful catalog loads, so a refresh reloads the selected model's details.
    @Published private(set) var catalogRevision = 0

    /// Roughly what each shown model costs with these settings, by model ID. A model that is missing publishes no
    /// usable price.
    @Published private(set) var prices: [String: GenerationPriceHint] = [:]

    private var catalogRequest = UUID()
    /// Set by an explicit refresh that kept the selected model, so its details are read again from the service.
    private var detailsNeedRefresh = false

    init(_ kind: GenerationKind, cleanup: Bool = false,
         stripMetadata: Bool = LuttySettings.shared.stripGenerationReferenceMetadata) {
        self.kind = kind
        self.cleanup = cleanup
        self.stripMetadata = stripMetadata
    }

    func resetCatalog() {
        catalogRequest = UUID()
        catalog = []
        loading = false
        prices = [:]
        selectModel(nil)
    }

    /// Lists the models for this draft. `shown` narrows a catalog to the models the page offers (Settings ▸ AI
    /// Generation); a selection outside them is cleared, or for Clean Up moved to the first one shown.
    func loadModels(using service: GenerationService, refresh: Bool,
                    shown: ([GenerationModel]) -> [GenerationModel]) async throws {
        guard catalog.isEmpty || refresh else { return }
        let request = UUID()
        catalogRequest = request
        loading = true
        defer { if catalogRequest == request { loading = false } }
        let models = try await service.models(kind: kind, refresh: refresh).filter { model in
            let videoEditor = model.referenceRoles.contains(.sourceVideo)
            if cleanup { return kind == .video ? videoEditor : model.maximumReferences > 0 }
            return !videoEditor
        }
        guard !Task.isCancelled, catalogRequest == request else { return }
        catalog = models.sorted {
            let first = $0.shelfPriority, second = $1.shelfPriority
            return first == second ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : first < second
        }
        catalogRevision += 1
        let visible = shown(catalog)
        if !visible.contains(where: { $0.id == selectedModelID }) {
            selectModel(cleanup ? visible.first?.id : nil)
        } else if refresh {
            // The same ID can come back with other limits or options. Drop the old details, so no request is built
            // from them, and load them again; the stale quote is dropped with the request.
            details = nil
            detailsNeedRefresh = true
        }
    }

    /// Applies a changed model list from Settings. Without a catalog (offline, or not listed yet) the selection is
    /// kept, because nothing can be checked against it and no request can be built without its details.
    func reconcileSelection(shown: [GenerationModel]) {
        guard !catalog.isEmpty, !shown.contains(where: { $0.id == selectedModelID }) else { return }
        selectModel(cleanup ? shown.first?.id : nil)
    }

    func selectModel(_ id: String?) {
        guard selectedModelID != id else { return }
        selectedModelID = id
        details = nil
        resetOptions()
    }

    var hasCustomOptions: Bool {
        !provider.isEmpty
            || !resolution.isEmpty
            || !aspectRatio.isEmpty
            || !quality.isEmpty
            || !outputFormat.isEmpty
            || duration != 0
            || audio != nil
    }

    func resetOptions() {
        provider = ""
        quality = ""
        resolution = ""
        outputFormat = ""
        aspectRatio = ""
        duration = 0
        audio = nil
    }

    func loadDetails(using service: GenerationService) async throws {
        guard let model = catalog.first(where: { $0.id == selectedModelID }), details?.id != model.id else { return }
        let catalogVersion = catalogRequest
        let refresh = detailsNeedRefresh
        let resolved = try await service.details(for: model, refresh: refresh)
        guard !Task.isCancelled, selectedModelID == resolved.id, catalogVersion == catalogRequest else { return }
        if refresh { detailsNeedRefresh = false }
        details = resolved
        reconcileOptions(with: resolved)
        if !cleanup { updateReferenceRoles(resolved.referenceRoles) }
    }

    /// Clears chosen options the model no longer offers, back to Automatic. References over a new limit stay, so
    /// the strip shows them with the limit and their remove buttons, and Review Cost says to remove them.
    private func reconcileOptions(with model: GenerationModel) {
        if !provider.isEmpty, !model.providers.contains(provider) { provider = "" }
        if !resolution.isEmpty, !model.resolutions.contains(resolution) { resolution = "" }
        if !aspectRatio.isEmpty, !model.aspectRatios.contains(aspectRatio) { aspectRatio = "" }
        if !quality.isEmpty, !model.qualities.contains(quality) { quality = "" }
        if !outputFormat.isEmpty, !model.outputFormats.contains(outputFormat) { outputFormat = "" }
        if duration != 0, !model.durations.contains(duration) { duration = 0 }
        if audio != nil, !model.supportsAudio { audio = nil }
    }

    /// The settings that change a price. The words of the prompt barely do, so typing never looks prices up again.
    var priceSettings: GenerationRequest {
        func option(_ value: String) -> String? { value.isEmpty ? nil : value }
        return GenerationRequest(modelID: selectedModelID ?? "", kind: kind, prompt: "", provider: option(provider),
                                 resolution: option(resolution), aspectRatio: option(aspectRatio),
                                 duration: duration == 0 ? nil : duration, quality: option(quality), generateAudio: audio,
                                 references: references.isEmpty ? nil : references)
    }

    /// The selected model's price for these settings, for the line beside Review Cost.
    var selectedPrice: GenerationPriceHint? { selectedModelID.flatMap { prices[$0] } }

    func loadPrices(using service: GenerationService, models: [GenerationModel]) async {
        let settings = priceSettings, version = catalogRequest
        var found: [String: GenerationPriceHint] = [:]
        for model in models {
            guard !Task.isCancelled else { return }
            if let hint = try? await service.priceHint(for: model, like: settings) { found[model.id] = hint }
        }
        guard !Task.isCancelled, version == catalogRequest else { return }
        if prices != found { prices = found }
    }

    func addReferences(_ files: [URL]) -> String? {
        guard !cleanup, let details, details.maximumReferences > 0 else {
            return "Choose a model that accepts photos first."
        }
        let available = max(0, details.maximumReferences - references.count)
        var unique = Set(references.map(\.file))
        let valid = files.filter { $0.isFileURL && GradeEngine.isStill($0) }
        let additions = valid.map(\.standardizedFileURL).filter { unique.insert($0).inserted }
        references += additions.prefix(available).map { GenerationReference(file: $0) }
        updateReferenceRoles(details.referenceRoles)
        if valid.count != files.count { return "Only photos can be used as references." }
        if additions.count > available { return "This model accepts up to \(details.maximumReferences) references." }
        return nil
    }

    func assignReferenceRole(_ role: GenerationReferenceRole?, to file: URL) {
        guard let index = references.firstIndex(where: { $0.file == file }) else { return }
        if kind == .video, let role, role != .reference,
           let other = references.firstIndex(where: { $0.file != file && $0.role == role }) {
            references[other].role = references[index].role
        }
        references[index].role = role
    }

    private func updateReferenceRoles(_ roles: [GenerationReferenceRole]) {
        var available = roles
        for index in references.indices {
            let fallback: GenerationReferenceRole? = available.contains(.reference) ? .reference : available.first
            let role = references[index].role.flatMap { available.contains($0) ? $0 : nil } ?? fallback
            references[index].role = role
            if kind == .video, let role, role != .reference { available.removeAll { $0 == role } }
        }
    }

    func request(outputDirectory: URL?) -> GenerationRequest? {
        guard let details, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              references.count <= details.maximumReferences,
              !cleanup || references.count == 1 else { return nil }
        func option(_ value: String) -> String? { value.isEmpty ? nil : value }
        return GenerationRequest(modelID: details.id, kind: kind, prompt: prompt,
                                 provider: option(provider), outputFormat: option(outputFormat),
                                 resolution: option(resolution), aspectRatio: option(aspectRatio),
                                 duration: duration == 0 ? nil : duration, quality: option(quality), generateAudio: audio,
                                 references: references.isEmpty ? nil : references, stripReferenceMetadata: stripMetadata,
                                 outputDirectory: outputDirectory)
    }
}
