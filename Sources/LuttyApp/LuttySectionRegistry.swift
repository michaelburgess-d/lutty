import Foundation
import LuttyCore
import SwiftUI

// Plan 57 C: the section registry. Every inspector is a stack of `LuttyDisclosure` sections. This file knows their
// ids per tab, so the masthead's Collapse All / Expand All chevron and Reset UI act on a whole tab, or on every tab,
// including sections that are not on screen. `Scripts/test_section_inventory.py` checks it against the panels.
//
// - **Ids** are saved, so they never change with a title: Media's folder section is "media.folder" whatever folder
//   is open. Settings ▸ Keys and AI build theirs from `ShortcutAction.Group` and `GenerationShelf` raw values.
// - **Scopes.** Collapse All acts on one tab, or on one Settings subsection (Keys, UI, Edit, Models, AI). Reset UI acts on
//   every scope, groups included.
// - **Saved state** is what a person, or an action taken for them, chose: a title click, Collapse All, Reset UI, a
//   palette jump, a search-focus request or Choose Models. It lives in `LuttySettings` and defaults to collapsed.
//   A scope with no saved choice at all has never been visited: its first visit and Reset UI open exactly its
//   *starting section* instead (`startingSectionID(for:state:)`, plan 65 UX-014 / UXP-1). The starting section is
//   seeded as a saved choice when it first appears, so closing or opening sections afterwards is remembered like
//   any other choice. A palette jump or Collapse All also writes a saved choice, so it counts as the visit and no
//   starting section is seeded on top of it. Opening a section never enters a mode: no starting section is a tool.
// - **Reveals** (`LuttyDisclosure(revealed:)`) hold a section open for a tutorial step, a guided example or the
//   style brush without saving anything. Bulk actions write the saved state underneath; when the reveal ends the
//   section shows it. A reveal never counts as open for the chevron.
// - **Offscreen and conditional sections.** Only the current inspector is mounted. Bulk actions write the saved
//   state of every registered section in scope, mounted or not, so a section that appears later is already right.
//   Disclosures bound to a view's or a model's state (`expanded:`) apply `LuttySectionCommand` while mounted;
//   state that outlives its view is written by `Workspace.setAllSections` and Reset UI.

/// What Collapse All acts on: a tab's inspector, or one Settings subsection.
enum LuttySectionScope: Hashable, Sendable {
    case page(Page)
    case settings(SettingsSection)

    /// What VoiceOver and the chevron's tooltip call the scope.
    var name: String {
        switch self {
        case .page(let page): "on \(page.rawValue)"
        case .settings(let section): "in Settings › \(section.title)"
        }
    }
}

struct LuttySectionEntry: Hashable, Sendable {
    enum Level: Hashable, Sendable {
        /// A top-level inspector section: Collapse All, Expand All, the chevron and Reset UI.
        case section
        /// A group inside a section: Reset UI only. A collapsed section hides it.
        case group
    }

    /// Where the open state lives.
    enum Storage: Hashable, Sendable {
        /// `LuttySettings`' saved sets, keyed by id.
        case settings
        /// A Bool `@AppStorage` key a view outside the registry binds. Reset UI writes false.
        case defaults(String)
        /// Each `GenerationDraft.optionsExpanded`. The drafts outlive the panel, so Workspace writes all of them.
        case drafts
        /// A tool's state, such as Retouch: opening it enters the tool. Bulk actions never write it, and it never
        /// counts as open for the chevron.
        case tool
    }

    let id: String
    let scope: LuttySectionScope
    let level: Level
    let storage: Storage
    let isPrefix: Bool

    static func section(_ id: String, _ scope: LuttySectionScope, _ storage: Storage = .settings) -> Self {
        Self(id: id, scope: scope, level: .section, storage: storage, isPrefix: false)
    }

    static func group(_ id: String, _ scope: LuttySectionScope, _ storage: Storage = .settings) -> Self {
        Self(id: id, scope: scope, level: .group, storage: storage, isPrefix: false)
    }

    static func dynamicSection(prefix: String, _ scope: LuttySectionScope, _ storage: Storage = .settings) -> Self {
        Self(id: prefix, scope: scope, level: .section, storage: storage, isPrefix: true)
    }
}

/// The live facts the stateful starting sections depend on (plan 65 UX-014). The shell recomputes it from the
/// workspace on every render (`Workspace.startingSectionState`) and passes it down through the environment; panels
/// never read it directly. `recordNeedsPermission` is nil while the Record tab has not loaded, when Record's own
/// reveals hold the right section open until the state arrives.
struct LuttyStartingSectionState: Hashable, Sendable {
    var recordNeedsPermission: Bool?
    var recordHasAnySource: Bool
    var batchSelectionIsEmpty: Bool
    var hasSavedWorkflow: Bool

    /// A fresh install before anything has loaded: every stateful ladder condition is in its empty state.
    static let initial = LuttyStartingSectionState(recordNeedsPermission: true, recordHasAnySource: false,
                                                   batchSelectionIsEmpty: true, hasSavedWorkflow: false)
}

enum LuttySectionRegistry {
    /// Every section starts collapsed, except a scope's starting section on its first visit and after Reset UI.
    static let defaultExpanded = false

    // MARK: Catalog

    /// Every disclosure in an inspector, in panel order within each scope. A new `LuttyDisclosure` in an inspector
    /// is added here with the same id and level.
    static let entries: [LuttySectionEntry] = Array([
        media, styles, picture, audio, text, export, record, unify, batch, generation, workflows, help, updates, settings,
    ].joined())

    private static let media: [LuttySectionEntry] = [
        .section("media.cull", .page(.media)),
        .section("media.library", .page(.media)),
        .section("media.filter", .page(.media)),
        .section("media.selection", .page(.media)),
        .section("media.info", .page(.media)),
        .section("media.moments", .page(.media)),
        .section("media.examples", .page(.media)),
        .section("media.folder", .page(.media)),
        .section("media.missing", .page(.media)),
    ]

    private static let styles: [LuttySectionEntry] = [
        .section("styles.layers", .page(.looks)),
        .section("styleLayers.settings", .page(.looks), .defaults(StyleLayerMenu.settingsExpandedKey)),
        .section("styles.mask", .page(.looks)),
        .section("styles.controls", .page(.looks)),
        .section("styles.library", .page(.looks)),
        .section("styles.source", .page(.looks)),
        .group("styles.layer.texture", .page(.looks)),
        .group("styles.layer.maskRefine", .page(.looks)),
        .group("styles.controls.light", .page(.looks)),
        .group("styles.controls.color", .page(.looks)),
        .group("styles.controls.rgb", .page(.looks)),
        .group("styles.controls.detail", .page(.looks)),
        .group("styles.autoNotes", .page(.looks)),
        .group("styles.matchFineTune", .page(.looks)),
    ]

    private static let picture: [LuttySectionEntry] = [
        .section("picture.crop", .page(.picture)),
        // Opening enters Retouch (`Workspace.beginRetouch`), which can settle a crop draft; closing leaves it.
        .section("picture.retouch", .page(.picture), .tool),
        .section("picture.geometry", .page(.picture)),
        .section("picture.depth", .page(.picture)),
        .section("picture.viewer", .page(.picture)),
        .section("picture.stabilisation", .page(.picture)),
        .group("picture.retouch.sourceTransform", .page(.picture)),
        .group("picture.perspective", .page(.picture)),
        .group("picture.depth.bokeh", .page(.picture)),
        .group("picture.stabilisation.advanced", .page(.picture)),
    ]

    private static let audio: [LuttySectionEntry] = [
        .section("audio.track", .page(.audio)),
        .section("audio.equalizer", .page(.audio)),
        .section("audio.level", .page(.audio)),
        .section("audio.cleanup", .page(.audio)),
        .section("audio.match", .page(.audio)),
        .section("audio.waveform", .page(.audio)),
    ]

    private static let text: [LuttySectionEntry] = [
        .section("text.presets", .page(.text)),
        .section("text.layers", .page(.text)),
        .group("text.canvasScale", .page(.text)),
    ]

    private static let export: [LuttySectionEntry] = [
        .section("export.presets", .page(.export)),
        .section("export.sets", .page(.export)),
        .section("export.settings", .page(.export)),
        .section("export.notes", .page(.export)),
        .section("export.deliver", .page(.export)),
        .section("export.queue", .page(.export)),
    ]

    /// Record (plan 82). The inspector shows Capture's sections, or the take's Review after a recording, or the
    /// Composite or Stream subtab's one section.
    private static let record: [LuttySectionEntry] = [
        .section("record.recording", .page(.record)),
        .section("record.sources", .page(.record)),
        .section("record.attachments", .page(.record)),
        .section("record.layout", .page(.record)),
        .section("record.layoutParts", .page(.record)),
        .section("record.styles", .page(.record)),
        .section("record.save", .page(.record)),
        .section("record.formats", .page(.record)),
        .section("record.permissions", .page(.record)),
        .section("record.review", .page(.record)),
        .section("record.composite.layouts", .page(.record)),
        .section("record.composite.regions", .page(.record)),
        .section("record.composite.layoutParts", .page(.record)),
        .section("record.composite.styles", .page(.record)),
        .section("record.composite.scene", .page(.record)),
        .section("record.composite.sources", .page(.record)),
        .section("record.composite.titles", .page(.record)),
        .section("record.composite.audio", .page(.record)),
        .section("record.composite.output", .page(.record)),
        .section("record.stream", .page(.record)),
        .section("record.stream.display", .page(.record)),
        .section("record.stream.sound", .page(.record)),
        .section("record.stream.connect", .page(.record)),
    ]

    private static let unify: [LuttySectionEntry] = [
        .section("unify.reel", .page(.unify)),
        .section("unify.style", .page(.unify)),
        .section("unify.pacing", .page(.unify)),
        .section("unify.transitions", .page(.unify)),
        .section("unify.look", .page(.unify)),
        .section("unify.cards", .page(.unify)),
        .section("unify.audio", .page(.unify)),
        .section("unify.format", .page(.unify)),
    ]

    private static let batch: [LuttySectionEntry] = [
        .section("batch.selection", .page(.batch)),
        .section("batch.apply", .page(.batch)),
        .section("batch.audio", .page(.batch)),
        .section("batch.match", .page(.batch)),
        .section("batch.export", .page(.batch)),
    ]

    private static let generation: [LuttySectionEntry] = [
        .section("generation.task", .page(.generation)),
        .section("generation.source", .page(.generation)),
        .section("generation.models", .page(.generation)),
        .section("generation.options", .page(.generation), .drafts),
        .section("generation.prompt", .page(.generation)),
        .section("generation.references", .page(.generation)),
        .section("generation.review", .page(.generation)),
        .section("generation.account", .page(.generation)),
        .section("generation.jobs", .page(.generation)),
    ]

    private static let workflows: [LuttySectionEntry] = [
        .section("workflows.workflow", .page(.automation)),
        .section("workflows.nodeInspector", .page(.automation)),
        .section("workflows.nodePalette", .page(.automation)),
        .section("workflows.lastRun", .page(.automation)),
        .section("workflows.library", .page(.automation)),
        .section("workflows.record", .page(.automation)),
        .section("workflows.save", .page(.automation)),
        .section("workflows.run", .page(.automation)),
        // Shown in Batch's Apply section when it applies a workflow.
        .group("workflows.results", .page(.automation)),
    ]

    private static let help: [LuttySectionEntry] = [
        .section("help.tutorials", .page(.help)),
        // Held open by a finished tutorial's reveal; starting the next tutorial collapses it (`GuidedTutorials.begin`).
        .section("help.feedback", .page(.help)),
    ]

    private static let updates: [LuttySectionEntry] = [
        .dynamicSection(prefix: "updates.release.", .page(.updates)),
    ]

    /// Settings, per subsection. Keys and AI groups follow a search with a transient `expanded:` binding; while
    /// mounted they apply `LuttySectionCommand` to it, besides the saved state written here.
    private static let settings: [LuttySectionEntry] = {
        var entries: [LuttySectionEntry] = [.section("settings.keys.search", .settings(.shortcuts))]
        entries += ShortcutAction.Group.allCases.map {
            LuttySectionEntry.section("settings.shortcuts.\($0.rawValue)", .settings(.shortcuts))
        }
        entries += [
            .section("settings.keys.recordCues", .settings(.shortcuts)),
            .section("settings.ui.appearance", .settings(.interface)),
            .section("settings.ui.tooltips", .settings(.interface)),
            .section("settings.ui.layout", .settings(.interface)),
            .section("settings.ui.developer", .settings(.interface)),
            .section("settings.editing.enhance", .settings(.editing)),
            .section("settings.editing.styles", .settings(.editing)),
            .section("settings.editing.brushes", .settings(.editing)),
            .section("settings.editing.myAuto", .settings(.editing)),
            .section("settings.editing.places", .settings(.editing)),
            .section("settings.editing.export", .settings(.editing)),
            .section("settings.editing.mediaTools", .settings(.editing)),
            .section("settings.models.storage", .settings(.models)),
            .section("settings.models.downloaded", .settings(.models)),
            .section("settings.models.available", .settings(.models)),
            .section("settings.models.builtIn", .settings(.models)),
            .section("settings.ai.search", .settings(.ai)),
        ]
        entries += GenerationShelf.allCases.map { LuttySectionEntry.section("settings.ai.\($0.rawValue)", .settings(.ai)) }
        return entries
    }()

    private static let byID: [String: LuttySectionEntry] =
        Dictionary(entries.filter { !$0.isPrefix }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    private static let dynamicEntries: [LuttySectionEntry] = entries.filter(\.isPrefix)

    static func entry(_ id: String) -> LuttySectionEntry? {
        byID[id] ?? dynamicEntries.first { id.hasPrefix($0.id) }
    }

    /// Returns the tab owning a registered inspector section ID, or `.settings` for Settings subsections.
    static func page(for sectionID: String) -> Page? {
        guard let entry = entry(sectionID) else { return nil }
        switch entry.scope {
        case .page(let page): return page
        case .settings: return .settings
        }
    }

    /// The top-level sections Collapse All acts on in `scope`, in panel order.
    static func sections(in scope: LuttySectionScope) -> [LuttySectionEntry] {
        entries.filter { $0.scope == scope && $0.level == .section }
    }

    /// Every scope that owns at least one entry, in catalog order.
    static var scopes: [LuttySectionScope] {
        var result: [LuttySectionScope] = []
        for entry in entries where !result.contains(entry.scope) { result.append(entry.scope) }
        return result
    }

    // MARK: Starting sections (plan 65 UX-014, UXP-1 Level 0)

    /// The one section open on a scope's first visit and after Reset UI, from plan 65's disclosure ladder table.
    /// Nil starts the scope fully collapsed (AI Generation, Updates, and the Settings subsections other than
    /// Interface have no starting section yet, and a stateful scope whose condition has passed falls back to the
    /// person's remembered state). The ids are the sections as they exist today: Audio's Loudness is still titled
    /// "Level", Text's Add Text is "Text Presets", Workflows' Record Steps is "Record", and Unify's Template is
    /// "Style"; renaming the titles is each tab plan's work and needs no change here.
    static func startingSectionID(
        for scope: LuttySectionScope, state: LuttyStartingSectionState = .initial
    ) -> String? {
        switch scope {
        case .page(.media): return "media.library"
        case .page(.looks): return "styles.library"
        case .page(.picture): return "picture.crop"
        case .page(.audio): return "audio.level"
        case .page(.text): return "text.presets"
        case .page(.export): return "export.presets"
        case .page(.record):
            guard let needsPermission = state.recordNeedsPermission else { return nil }
            if needsPermission { return "record.permissions" }
            return state.recordHasAnySource ? nil : "record.sources"
        case .page(.unify): return "unify.style"
        case .page(.batch): return state.batchSelectionIsEmpty ? "batch.selection" : nil
        case .page(.automation): return state.hasSavedWorkflow ? nil : "workflows.record"
        case .page(.help): return "help.tutorials"
        case .settings(.interface): return "settings.ui.appearance"
        case .page(.generation), .page(.updates), .page(.settings),
             .settings(.shortcuts), .settings(.editing), .settings(.models), .settings(.ai):
            return nil
        }
    }

    /// Whether `id` is its scope's starting section under `state`. Tool sections never qualify, so seeding one can
    /// never enter a mode.
    static func isStartingSection(_ id: String, state: LuttyStartingSectionState = .initial) -> Bool {
        guard let entry = entry(id), entry.level == .section, entry.storage == .settings else { return false }
        return startingSectionID(for: entry.scope, state: state) == id
    }

    /// Whether any section or group in `scope` has a saved open or closed choice. This is the visited test: it
    /// needs no separate visited set, because every way of reaching a tab and changing a section — a title click,
    /// Collapse All, a palette jump — writes the same saved sets, and Reset UI forgetting them is exactly what
    /// should restore the starting sections.
    @MainActor
    static func hasSavedChoice(in scope: LuttySectionScope, settings: LuttySettings? = nil) -> Bool {
        let settings = settings ?? .shared
        let saved = settings.collapsedSections.union(settings.expandedSections)
        guard !saved.isEmpty else { return false }
        return entries.contains { entry in
            guard entry.scope == scope, entry.storage == .settings else { return false }
            return saved.contains { id in entry.isPrefix ? id.hasPrefix(entry.id) : id == entry.id }
        }
    }

    /// First visit: when the scope's starting section first appears and the scope has no saved choice yet, save it
    /// as open. Later open and closed choices then win, because the seed is an ordinary saved choice. Called by
    /// `LuttyDisclosure` on appear and whenever the starting-section state changes; returns whether it seeded.
    @MainActor
    @discardableResult
    static func seedStartingSectionIfFirstVisit(
        id: String, state: LuttyStartingSectionState, settings: LuttySettings? = nil
    ) -> Bool {
        let settings = settings ?? .shared
        guard isStartingSection(id, state: state), let entry = entry(id),
              !hasSavedChoice(in: entry.scope, settings: settings) else { return false }
        settings.setSections([id], expanded: true)
        return true
    }

    // MARK: Actions

    /// Opens one section as a choice made for the person, saved like a title click: a palette jump, a search-focus
    /// request or Choose Models. The section stays open after the action that opened it ends.
    @MainActor
    static func open(_ id: String, settings: LuttySettings? = nil) {
        guard entry(id)?.storage == .settings else { return }
        (settings ?? .shared).setSections([id], expanded: true)
    }

    /// Collapse All or Expand All for one scope: every registered section in it, mounted or not. Mounted disclosures
    /// bound to other state apply the command; `Workspace.setAllSections` writes the drafts.
    @MainActor
    static func setAll(
        _ expanded: Bool,
        in scope: LuttySectionScope,
        settings: LuttySettings? = nil,
        defaults: UserDefaults? = nil
    ) {
        let settings = settings ?? .shared
        let scopeSections = sections(in: scope)
        settings.setSections(
            scopeSections.filter { !$0.isPrefix && $0.storage == .settings }.map(\.id),
            expanded: expanded
        )
        for entry in scopeSections {
            if case .defaults(let key) = entry.storage {
                (defaults ?? .standard).set(expanded, forKey: key)
            }
        }
        settings.sendSectionCommand(expanded ? .expandAll : .collapseAll, scope: scope)
    }

    /// Reset UI's section part: forgets every saved section, including ids no panel uses any more, then opens
    /// exactly each scope's starting section again (plan 65 UX-014) so the mounted tab lands on it at once and an
    /// unmounted tab is already right when it appears. Groups kept in their own defaults key are closed there.
    @MainActor
    static func reset(
        state: LuttyStartingSectionState = .initial,
        settings: LuttySettings? = nil,
        defaults: UserDefaults? = nil
    ) {
        let settings = settings ?? .shared
        settings.resetSections()
        for entry in entries {
            if case .defaults(let key) = entry.storage { (defaults ?? .standard).set(false, forKey: key) }
        }
        let starting = scopes.compactMap { startingSectionID(for: $0, state: state) }
            .filter { entry($0)?.storage == .settings }
        if !starting.isEmpty { settings.setSections(starting, expanded: true) }
        settings.sendSectionCommand(.reset, scope: nil)
    }
}

// MARK: Commands

/// The last Collapse All, Expand All or Reset UI, for disclosures bound to a view's or a model's state through
/// `expanded:`. Saved state is already written when it is sent. Disclosures observe it without `initial: true`, so
/// one mounted later starts from its own state and never replays an old command over a newer choice.
struct LuttySectionCommand: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case collapseAll, expandAll, reset
    }

    /// Changes with every command, so the same action twice is seen twice.
    let serial: Int
    let action: Action
    /// The scope acted on; nil for Reset UI, which acts on every scope.
    let scope: LuttySectionScope?

    var expanded: Bool { action == .expandAll }

    /// Whether the disclosure `id` should take `expanded`. Collapse All and Expand All reach the sections in their
    /// scope, Reset UI reaches every section and group, and none reaches a tool.
    func applies(to id: String) -> Bool {
        guard let entry = LuttySectionRegistry.entry(id), entry.storage != .tool else { return false }
        switch action {
        case .reset: return true
        case .collapseAll, .expandAll: return entry.level == .section && entry.scope == scope
        }
    }
}

// MARK: Masthead chevron

/// What the masthead chevron does next.
enum LuttySectionCollectiveAction: Equatable, Sendable {
    case collapseAll, expandAll

    var title: String { self == .collapseAll ? "Collapse All Sections" : "Expand All Sections" }
    /// Down while any section is open, right when all are collapsed, as each section's own chevron.
    var systemImage: String { self == .collapseAll ? "chevron.down" : "chevron.right" }
    var expands: Bool { self == .expandAll }
}

/// The sections mounted in one inspector and whether each is open by choice, for its masthead chevron. Unmounted
/// sections report nothing, so a conditional section that is absent never keeps the chevron pointing down.
/// `LuttyWorkspaceSplit` owns one and hands it to its inspector's disclosures through the environment.
@MainActor
final class LuttySectionTracker: ObservableObject {
    struct Report: Equatable {
        let id: String
        /// Open by its saved or bound state, ignoring any reveal. Always false for a tool.
        let open: Bool
    }

    /// Keyed per mounted disclosure, so a section rebuilt under the same id never loses its report.
    @Published private(set) var reports: [UUID: Report] = [:]
    /// The Settings subsection shown, which the Settings panel reports. Only read on the Settings tab.
    @Published var settingsSection: SettingsSection?

    func report(_ token: UUID, id: String, open: Bool) {
        let report = Report(id: id, open: open)
        if reports[token] != report { reports[token] = report }
    }

    func remove(_ token: UUID) {
        if reports[token] != nil { reports[token] = nil }
    }

    func scope(for page: Page) -> LuttySectionScope {
        page == .settings ? .settings(settingsSection ?? .interface) : .page(page)
    }

    /// Collapse All while any mounted section in `scope` is open by choice, Expand All otherwise. Reveals do not
    /// count, so a tutorial holding a section open never leaves the chevron repeating Collapse All.
    func action(in scope: LuttySectionScope) -> LuttySectionCollectiveAction {
        let open = reports.values.contains { report in
            guard report.open, let entry = LuttySectionRegistry.entry(report.id) else { return false }
            return entry.scope == scope && entry.level == .section
        }
        return open ? .collapseAll : .expandAll
    }
}

/// One mounted disclosure's key in its tracker. A class, so `@StateObject` keeps it for the view's life; the app
/// avoids `@State`.
final class LuttySectionReportToken: ObservableObject {
    let id = UUID()
}

private struct LuttySectionTrackerKey: EnvironmentKey {
    static let defaultValue: LuttySectionTracker? = nil
}

/// The shell's live starting-section facts, for disclosures seeding their scope's first visit. Defaults to a fresh
/// install, so a disclosure shown outside the shell still seeds its starting section the same way.
private struct LuttyStartingSectionStateKey: EnvironmentKey {
    static let defaultValue = LuttyStartingSectionState.initial
}

extension EnvironmentValues {
    var luttySectionTracker: LuttySectionTracker? {
        get { self[LuttySectionTrackerKey.self] }
        set { self[LuttySectionTrackerKey.self] = newValue }
    }

    var luttyStartingSectionState: LuttyStartingSectionState {
        get { self[LuttyStartingSectionStateKey.self] }
        set { self[LuttyStartingSectionStateKey.self] = newValue }
    }
}
