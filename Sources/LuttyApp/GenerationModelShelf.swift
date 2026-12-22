import Foundation
import LuttyCore
import SwiftUI
import LuttyGeneration

/// The model groups a person curates in Settings ▸ AI. AI Generation shows at most six models per group.
///
/// Clean Up is one group for both kinds of editing model: image models that take a reference (Photo and Current
/// Frame) and video models that take a source video (Full Clip). Each Clean Up target shows only the chosen models
/// it can use, so a clip never offers a photo editor and a photo never offers a clip editor.
enum GenerationShelf: String, CaseIterable, Identifiable {
    case video, image, cleanup

    static let limit = 6

    var id: Self { self }

    var title: String {
        switch self {
        case .video: "Video"
        case .image: "Image"
        case .cleanup: "Cloud Edit"
        }
    }

    var symbol: String {
        switch self {
        case .video: GenerationKind.video.symbol
        case .image: GenerationKind.image.symbol
        case .cleanup: "cloud"
        }
    }

    var detail: String {
        switch self {
        case .video: "Models offered when the output is Video."
        case .image: "Models offered when the output is Image."
        case .cleanup: "Cloud Edit models. Photo and Current Frame use image editors; Full Clip uses video editors. "
            + "Each target shows the chosen models it can use."
        }
    }
}

/// The model IDs chosen for each group, saved in user defaults. A group without an entry is Automatic and shows
/// the first models of its catalog in Lutty's shelf order.
///
/// Saved IDs are never pruned automatically. An offline launch lists no models, and a model can drop out of the
/// catalog for a while, so a missing ID is only hidden; Settings lists it as not listed, with a Remove button.
struct GenerationShelfChoices: Equatable {
    static let preference = "LuttyGenerationModelShelves.v1"
    private static let maximumIDLength = 200

    private var ids: [GenerationShelf: [String]] = [:]

    init() {}

    init(defaults: UserDefaults) {
        guard let data = defaults.data(forKey: Self.preference),
              let stored = try? JSONDecoder().decode([String: [String]].self, from: data) else { return }
        for (key, value) in stored {
            guard let shelf = GenerationShelf(rawValue: key) else { continue }
            ids[shelf] = Self.sanitize(value)
        }
    }

    func save(to defaults: UserDefaults) {
        let stored = Dictionary(uniqueKeysWithValues: ids.map { ($0.key.rawValue, $0.value) })
        if stored.isEmpty {
            defaults.removeObject(forKey: Self.preference)
        } else if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.preference)
        }
    }

    /// The chosen IDs in display order, or nil for Automatic.
    func chosen(_ shelf: GenerationShelf) -> [String]? { ids[shelf] }

    /// Saves up to six IDs for a group. Nil returns the group to Automatic.
    mutating func set(_ shelf: GenerationShelf, _ models: [String]?) {
        ids[shelf] = models.map(Self.sanitize)
    }

    /// Trims, drops blank, overlong and repeated IDs, and keeps the first six.
    static func sanitize(_ models: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in models {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, id.count <= maximumIDLength, seen.insert(id).inserted else { continue }
            result.append(id)
            if result.count == GenerationShelf.limit { break }
        }
        return result
    }
}

enum GenerationShelfLayout {
    /// Automatic Clean Up shows four image editors and two clip editors, six in all.
    static let cleanupImageDefault = 4
    static let cleanupClipDefault = 2

    /// Shows the compatible chosen IDs in order. Only Automatic fills the shelf from the catalog.
    static func displayed(chosen: [String]?, catalog: [GenerationModel], defaultCount: Int) -> [GenerationModel] {
        if let chosen {
            let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return Array(chosen.compactMap { byID[$0] }.prefix(GenerationShelf.limit))
        }
        return Array(catalog.prefix(max(0, min(defaultCount, GenerationShelf.limit))))
    }
}

/// The active draft's shown models as a two-column grid paired with nested model options (`generation.models` + `generation.options`).
struct GenerationModelShelfGrid: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: GenerationWorkspace
    @ObservedObject var draft: GenerationDraft
    @ObservedObject private var settings = LuttySettings.shared
    /// Opens Settings ▸ Cloud AI.
    var chooseModels: (() -> Void)?

    private struct ShelfLoadKey: Hashable {
        let revision: Int
        let enabled: Bool
    }

    private func sectionDetail(shown: [GenerationModel]) -> String? {
        if let selectedName = draft.details?.tileText.title
            ?? shown.first(where: { $0.id == draft.selectedModelID })?.tileText.title {
            return draft.hasCustomOptions ? "\(selectedName) · Adjusted" : selectedName
        }
        return draft.loading ? "Loading…" : nil
    }

    var body: some View {
        let shown = model.displayedModels(for: draft)
        LuttyDisclosure("Model & Options", id: "generation.models", detail: sectionDetail(shown: shown)) {
            if !settings.cloudAIEnabled {
                Text("Turn on Cloud AI to see models.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if draft.loading && shown.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading models")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if shown.isEmpty {
                Text(model.shelves.chosen(GenerationShelf.forDraft(draft)) == nil ? Self.emptyMessage(for: draft)
                     : "None of the models you chose can do this. Choose others in Settings.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                GenerationModelTiles(draft: draft, shown: shown,
                                     label: "\(draft.cleanup ? "Cloud Edit" : draft.kind.title) models") { entry in
                    model.activate(draft)
                    draft.selectModel(entry.id)
                }
            }
            if GenerationModelOptions.available(for: draft) {
                LuttyDivider()
                GenerationModelOptions(draft: draft)
                    .id(ObjectIdentifier(draft))
            }
        }
        .accessory {
            if let chooseModels {
                LuttyIconButton(title: "Choose \(GenerationShelf.forDraft(draft).title) Models", systemImage: "square.grid.2x2",
                                detail: "Pick which six are shown here, in Settings.",
                                action: chooseModels)
            }
            LuttyIconButton(title: "Refresh \(GenerationShelf.forDraft(draft).title) Models", systemImage: "arrow.clockwise",
                            detail: settings.cloudAIEnabled
                                ? "Load the latest models and prices from OpenRouter."
                                : "Turn on Cloud AI to load models.") {
                Task { await model.loadModels(for: draft, refresh: true) }
            }
            .disabled(draft.loading || !settings.cloudAIEnabled)
        }
        .task(id: ShelfLoadKey(revision: model.catalogRevision, enabled: settings.cloudAIEnabled)) {
            if !workspace.isCaptureSession && settings.cloudAIEnabled {
                await model.loadModels(for: draft)
            }
        }
    }

    static func emptyMessage(for draft: GenerationDraft) -> String {
        if draft.cleanup { return "No model can edit this right now. Use Refresh to look again." }
        return "No \(draft.kind.title.lowercased()) models are listed. Check your internet connection, then use Refresh."
    }
}

/// The model tiles, cheapest first. Prices arrive after the tiles and change with the settings, so while the pointer
/// is over them the tiles stay where they are: a click always lands on the model it was aimed at.
struct GenerationModelTiles: View {
    @ObservedObject var draft: GenerationDraft
    let shown: [GenerationModel]
    let label: String
    let choose: (GenerationModel) -> Void
    @StateObject private var held = ValueBox<[String]?>(nil)

    private var sorted: [GenerationModel] { GenerationPriceHint.sorted(shown, by: draft.prices) }

    private var ordered: [GenerationModel] {
        guard let order = held.value, Set(order) == Set(shown.map(\.id)) else { return sorted }
        let byID = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byID[$0] }
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(ordered) { entry in
                GenerationModelTile(entry: entry, selected: entry.id == draft.selectedModelID,
                                    price: draft.prices[entry.id]) { choose(entry) }
            }
        }
        .onHover { inside in held.value = inside ? ordered.map(\.id) : nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// One model: its whole name, what sets it apart, and roughly what it costs with the current settings.
struct GenerationModelTile: View {
    let entry: GenerationModel
    let selected: Bool
    let price: GenerationPriceHint?
    let action: () -> Void

    private var priceText: String { price?.text() ?? GenerationPriceHint.unknownText }

    var body: some View {
        let text = entry.tileText
        Button(action: action) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: selected ? "checkmark.circle.fill" : entry.symbol)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text.title)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(2)
                    if !text.subtitle.isEmpty {
                        Text(text.subtitle)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                    Text(priceText)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 58, maxHeight: .infinity, alignment: .topLeading)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([text.title, text.subtitle].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(priceText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(entry.name, detail: entry.description.isEmpty ? entry.id : String(entry.description.prefix(240)))
    }
}

extension GenerationShelf {
    @MainActor static func forDraft(_ draft: GenerationDraft) -> GenerationShelf {
        if draft.cleanup { return .cleanup }
        return draft.kind == .video ? .video : .image
    }
}

// MARK: - Settings ▸ AI

/// Settings ▸ AI: one collapsible list per group, with a checkbox for each listed model. It fits the inspector, so
/// each row stacks the model's name over its ID. A search opens every group with a match.
struct GenerationModelSettingsGroups: View {
    @ObservedObject var generation: GenerationWorkspace
    let search: String
    /// False in capture sessions, which never reach the network.
    let loadsModels: Bool
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var model = Model()

    private struct CatalogLoadKey: Hashable {
        let revision: Int
        let enabled: Bool
    }

    /// Groups closed during the current search. A search opens each group with a match until the person closes it.
    @MainActor
    private final class Model: ObservableObject {
        @Published var searchCollapsed: Set<GenerationShelf> = []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GenerationShelfSettingsGroup(generation: generation, shelf: .video, first: generation.draft(.video),
                                         second: generation.draft(.video), search: search,
                                         expanded: searchExpansion(.video))
            GenerationShelfSettingsGroup(generation: generation, shelf: .image, first: generation.draft(.image),
                                         second: generation.draft(.image), search: search,
                                         expanded: searchExpansion(.image))
            GenerationShelfSettingsGroup(generation: generation, shelf: .cleanup,
                                         first: generation.cleanupDraft(for: .image),
                                         second: generation.cleanupDraft(for: .clip), search: search,
                                         expanded: searchExpansion(.cleanup))
        }
        .onChange(of: search) { _, _ in model.searchCollapsed = [] }
        .task(id: CatalogLoadKey(revision: generation.catalogRevision, enabled: settings.cloudAIEnabled)) {
            if loadsModels && settings.cloudAIEnabled { await generation.loadShelfCatalogs() }
        }
    }

    private func searchExpansion(_ shelf: GenerationShelf) -> Binding<Bool>? {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !generation.shelfCatalog(shelf).matching(search).isEmpty else { return nil }
        return Binding {
            !model.searchCollapsed.contains(shelf)
        } set: { open in
            if open { model.searchCollapsed.remove(shelf) } else { model.searchCollapsed.insert(shelf) }
        }
    }
}

/// One group's list. It observes the group's drafts directly, so it updates as each catalog arrives.
private struct GenerationShelfSettingsGroup: View {
    @ObservedObject var generation: GenerationWorkspace
    let shelf: GenerationShelf
    @ObservedObject var first: GenerationDraft
    /// The clip editor draft for Clean Up; the same draft as `first` for the other groups.
    @ObservedObject var second: GenerationDraft
    let search: String
    /// Set while a search opens this group.
    let expanded: Binding<Bool>?

    var body: some View {
        let chosen = generation.shelves.chosen(shelf)
        let catalog = generation.shelfCatalog(shelf)
        let effective = chosen ?? generation.defaultModelIDs(for: shelf)
        let listedIDs = Set(catalog.map(\.id))
        let unlisted = (chosen ?? []).filter { !listedIDs.contains($0) }
        let loading = first.loading || second.loading
        let full = effective.count >= GenerationShelf.limit
        let matches = catalog.matching(search)
        LuttyDisclosure("\(shelf.title) Models", id: "settings.ai.\(shelf.rawValue)", systemImage: shelf.symbol,
                        detail: chosen == nil ? "Automatic" : "\(effective.count) of \(GenerationShelf.limit)",
                        busy: loading, expanded: expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(shelf.detail)
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(chosen == nil ? "Automatic · \(effective.count) shown"
                         : "\(effective.count) of \(GenerationShelf.limit) chosen")
                        .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    if chosen != nil {
                        LuttyIconButton(title: "Use Automatic", systemImage: "arrow.counterclockwise",
                                        detail: "Show the first six \(shelf.title) models Lutty lists.", showsTitle: true) {
                            generation.setShelf(shelf, models: nil)
                        }
                    }
                }
                ForEach(unlisted, id: \.self) { id in
                    HStack(spacing: 8) {
                        Image(systemName: "questionmark.circle").foregroundStyle(LuttyTheme.warning).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(id).font(LuttyTheme.bodyFont).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Text(catalog.isEmpty ? "Saved. The model list hasn’t loaded yet."
                                 : "Not listed now. It stays hidden until it returns.")
                                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        LuttyIconButton(title: "Remove \(id)", systemImage: "minus.circle",
                                        detail: "Stop showing this model.") {
                            generation.setShelf(shelf, models: effective.filter { $0 != id })
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
                if catalog.isEmpty {
                    Text(loading ? "Loading models" : "No models are listed. Check your internet connection, then use Refresh Models.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if matches.isEmpty {
                    Text("No matching models.").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(matches) { entry in
                            row(entry, on: effective.contains(entry.id), full: full, effective: effective)
                        }
                    }
                }
            }
        }
        .accessibilityLabel("\(shelf.title) models")
    }

    private func row(_ entry: GenerationModel, on: Bool, full: Bool, effective: [String]) -> some View {
        let binding = Binding(get: { on }, set: { value in
            var ids = effective
            if value { if !ids.contains(entry.id) { ids.append(entry.id) } } else { ids.removeAll { $0 == entry.id } }
            generation.setShelf(shelf, models: ids)
        })
        // Clean Up mixes image and clip editors, so its rows say which target each one serves.
        let kind = shelf == .cleanup ? (entry.kind == .video ? "Full Clip · " : "Photo or Frame · ") : ""
        return Toggle(isOn: binding) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: entry.symbol).foregroundStyle(LuttyTheme.secondary).frame(width: 16)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).font(LuttyTheme.bodyFont).lineLimit(1).truncationMode(.tail)
                    Text(kind + entry.id).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!on && full)
        .padding(.vertical, 3)
        .optionTooltip(entry.name, detail: !on && full
            ? "Six models are chosen. Clear one to add another."
            : (entry.description.isEmpty ? entry.id : String(entry.description.prefix(240))))
    }
}

/// The top of Settings ▸ Cloud AI: model search, Refresh Models and Use Automatic for All.
struct GenerationModelSettingsControls: View {
    @ObservedObject var generation: GenerationWorkspace
    @Binding var search: String
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttySearchField("Filter models", text: $search)
            Text("Choose up to six models for each group. Cloud AI shows only these. A group left on Automatic "
                 + "shows the first six Lutty lists.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                LuttyIconButton(
                    title: "Refresh Models",
                    systemImage: "arrow.clockwise",
                    detail: settings.cloudAIEnabled
                        ? "Load the latest models and prices from OpenRouter."
                        : "Turn on Cloud AI above to load models.",
                    showsTitle: true
                ) {
                    Task { await generation.loadShelfCatalogs(refresh: true) }
                }
                .disabled(!settings.cloudAIEnabled)
                let allAutomatic = GenerationShelf.allCases.allSatisfy { generation.shelves.chosen($0) == nil }
                if !allAutomatic {
                    LuttyResetButton(
                        title: "Reset All Model Groups",
                        detail: "Return Video, Image and Cloud Edit to the first six models listed."
                    ) {
                        for shelf in GenerationShelf.allCases { generation.setShelf(shelf, models: nil) }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
