import Foundation
import LuttyCore
import SwiftUI
import LuttyProject

// Plan 57 C: the section registry. Every inspector is a stack of `LuttyDisclosure` sections. This file knows their
// ids per tab, so the masthead's Collapse All / Expand All chevron and Reset UI act on a whole tab, or on every tab,
// including sections that are not on screen. `Scripts/test_section_inventory.py` checks it against the panels.
//
// - **Ids** are saved, so they never change with a title: Media's folder section is "media.folder" whatever folder
//   is open. Settings ▸ Keys and AI build theirs from `ShortcutAction.Group` and `GenerationShelf` raw values.
// - **Scopes.** Collapse All acts on one tab, or on one Settings subsection (Interface, Editing, Models, AI, Privacy,
//   Shortcuts). Reset UI acts on every scope, groups included.
// - **Saved state** is what a person, or an action taken for them, chose: a title click, Collapse All, Reset UI, a
//   palette jump, a search-focus request or Choose Models. It lives in `LuttySettings` and defaults to collapsed.
//   A scope with no saved choice at all has never been visited: its first visit and Reset UI open exactly its
//   *starting sections* instead (`startingSectionIDs(for:state:)`, plan 65 UX-014 / UXP-1): one, or two on Look,
//   where Adjustments opens beside the Style Library. They are
//   seeded as a saved choice when one first appears, so closing or opening sections afterwards is remembered like
//   any other choice. A palette jump or Collapse All also writes a saved choice, so it counts as the visit and no
//   starting section is seeded on top of it. Opening a section never enters a mode: no starting section is a tool.
// - **Reveals** (`LuttyDisclosure(revealed:)`) act as a one-shot expand trigger when flipping true (`IDEAS #1`),
//   never a permanent collapse lock: the user can always collapse the section via its header or Collapse All.
// - **Offscreen and conditional sections.** Only the current inspector is mounted. Bulk actions write the saved
//   state of every registered section in scope, mounted or not, so a section that appears later is already right.
//   Disclosures bound to a view's or a model's state (`expanded:`) apply `LuttySectionCommand` while mounted;
//   state that outlives its view is written by `Workspace.setAllSections` and Reset UI.

/// What Collapse All acts on: a tab's inspector, Export Reel, Export Composite, Record › Stream,
/// Compose › Composite, or one Settings subsection.
enum LuttySectionScope: Hashable, Sendable {
    case page(Page)
    case collections
    case clips
    case exportReel
    case exportComposite
    case recordStream
    case composite
    case settings(SettingsSection)

    /// What VoiceOver and the chevron's tooltip call the scope.
    var name: String {
        switch self {
        case .page(let page): "on \(page.rawValue)"
        case .collections: "on Collections"
        case .clips: "on Clip Sequence"
        case .exportReel: "on Export Reel"
        case .exportComposite: "on Export Composite"
        case .recordStream: "in Record › Stream"
        case .composite: "in Composite"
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
    var mediaHasUserFolder: Bool = false
    var mediaCullActive: Bool = false
    var recordHasCompletedTake: Bool = false
    var workflowsPreferredSectionID: String? = nil
    var recordSection: RecordSection = .capture
    var compositeHasSources: Bool = false
    var streamIsOnAir: Bool = false

    /// A fresh install before anything has loaded: every stateful ladder condition is in its empty state.
    static let initial = LuttyStartingSectionState(
        recordNeedsPermission: true,
        recordHasAnySource: false,
        batchSelectionIsEmpty: true,
        hasSavedWorkflow: false,
        mediaHasUserFolder: false,
        mediaCullActive: false,
        recordHasCompletedTake: false,
        workflowsPreferredSectionID: nil,
        recordSection: .capture,
        compositeHasSources: false,
        streamIsOnAir: false
    )

    /// Builds the live starting-section state from a workspace (`O-1`, `UX-034`, `UX-108`, `UX-114`, Plan 100).
    @MainActor
    static func forWorkspace(_ workspace: Workspace) -> LuttyStartingSectionState {
        LuttyStartingSectionState(
            recordNeedsPermission: workspace.loadedRecord?.needsPermission,
            recordHasAnySource: workspace.loadedRecord?.hasAnySource ?? false,
            batchSelectionIsEmpty: workspace.batchSelection.isEmpty,
            hasSavedWorkflow: !workspace.automation.saved.isEmpty,
            mediaHasUserFolder: workspace.currentFolder != nil,
            mediaCullActive: workspace.cull.isCullMode,
            recordHasCompletedTake: workspace.loadedRecord?.hasCompletedTake ?? false,
            workflowsPreferredSectionID: workspace.automation.preferredStartingSectionID,
            recordSection: workspace.loadedRecord?.section ?? .capture,
            compositeHasSources: !(workspace.loadedRecord?.composite.project.sources.isEmpty ?? true),
            streamIsOnAir: workspace.loadedRecord?.stream.isOnAir ?? false
        )
    }
}

enum LuttySectionRegistry {
    /// Every section starts collapsed, except a scope's starting section on its first visit and after Reset UI.
    static let defaultExpanded = false

    // MARK: Catalog

    /// Every disclosure in an inspector, in panel order within each scope. A new `LuttyDisclosure` in an inspector
    /// is added here with the same id and level.
    static let entries: [LuttySectionEntry] = Array([
        media, mediaCollections, mediaClips, styles, touchUp, picture, video, videoEffects, audio, text, export, exportReel, exportComposite, record, recordStream, composite, unify, batch, generation, workflows, help, updates, settings,
    ].joined())

    private static let media: [LuttySectionEntry] = [
        .section("media.missing", .page(.media)),
        .section("media.cull", .page(.media)),
        .group("media.cull.options", .page(.media)),
        .section("media.library", .page(.media)),
        .group("media.library.settings", .page(.media)),
        .section("media.filter", .page(.media)),
        .group("media.search.moreFilters", .page(.media)),
        .section("media.selection", .page(.media)),
        .section("media.info", .page(.media)),
        .group("media.info.technical", .page(.media)),
        .section("media.examples", .page(.media)),
    ]

    /// Media › Collections sections. Runtime scope is `.collections` so Collections seeds `Picture` and `Looks`
    /// independently of Media; entries keep `.page(.media)` raw declarations for section-inventory compatibility.
    private static let mediaCollectionsRaw: [LuttySectionEntry] = [
        .section("media.collections.picture", .page(.media)),
        .section("media.collections.looks", .page(.media)),
        .section("media.collections.saveAs", .page(.media)),
    ]

    private static let mediaCollections: [LuttySectionEntry] = mediaCollectionsRaw.map {
        LuttySectionEntry(id: $0.id, scope: .collections, level: $0.level, storage: $0.storage, isPrefix: $0.isPrefix)
    }

    /// Media › Clip Sequence sections. Runtime scope is `.clips` so Setup and Export start open independently of Media.
    private static let mediaClipsRaw: [LuttySectionEntry] = [
        .section("media.clips.setup", .page(.media)),
        .section("media.clips.clip", .page(.media)),
        .section("media.clips.export", .page(.media)),
    ]

    private static let mediaClips: [LuttySectionEntry] = mediaClipsRaw.map {
        LuttySectionEntry(id: $0.id, scope: .clips, level: $0.level, storage: $0.storage, isPrefix: $0.isPrefix)
    }

    private static let styles: [LuttySectionEntry] = [
        .section("styles.library", .page(.looks)),
        .group("styles.library.suggested", .page(.looks)),
        .section("styles.controls", .page(.looks)),
        .section("styles.layers", .page(.looks)),
        // Shot Match sits in Adjustments; its id keeps the saved open state from when it sat in Local Masks.
        .group("styles.layers.match", .page(.looks)),
        // Inside one mask. Separate ids, so closing a section there never closes the Whole Picture one.
        .section("styles.mask.controls", .page(.looks)),
        .section("styles.mask", .page(.looks)),
        .section("styles.mask.style", .page(.looks)),
        .section("styles.source", .page(.looks)),
        .group("styles.source.advanced", .page(.looks)),
        .section("styles.recipes", .page(.looks)),
        .group("styles.recipes.groups", .page(.looks)),
        .group("styles.layer.texture", .page(.looks)),
        .group("styles.layer.maskRefine", .page(.looks)),
        .group("styles.controls.light", .page(.looks)),
        .group("styles.controls.color", .page(.looks)),
        .group("styles.controls.colour.more", .page(.looks)),
        .group("styles.controls.rgb", .page(.looks)),
        .group("styles.controls.detail", .page(.looks)),
        .group("styles.autoNotes", .page(.looks)),
        .group("styles.matchFineTune", .page(.looks)),
    ]

    private static let touchUp: [LuttySectionEntry] = [
        .section("picture.retouch", .page(.touchUp)),
        .group("picture.retouch.brushDynamics", .page(.touchUp)),
        .group("picture.retouch.sourceTransform", .page(.touchUp)),
        .section("picture.depth", .page(.touchUp)),
        .group("picture.depth.blur", .page(.touchUp)),
        .group("picture.depth.haze", .page(.touchUp)),
        .section("picture.useAI", .page(.touchUp)),
    ]

    private static let picture: [LuttySectionEntry] = [
        .section("picture.crop", .page(.picture)),
        .group("picture.crop.moreRatios", .page(.picture)),
        .group("picture.crop.savedCrops", .page(.picture)),
        .group("picture.crop.guides", .page(.picture)),
        .section("picture.perspective", .page(.picture)),
        .group("picture.perspective.lens", .page(.picture)),
    ]

    private static let video: [LuttySectionEntry] = [
        .section("video.clip", .page(.video)),
        .section("video.shot", .page(.video)),
        .section("video.transitions", .page(.video)),
        .section("video.replaceScreen", .page(.video)),
        .section("video.shots", .page(.video)),
        .section("media.moments", .page(.video)),
        // Find Frames replaces the tab's inspector while it is open and always starts closed up, so its own
        // disclosures are never saved and bulk actions leave them alone.
        .group("video.frames.looks", .page(.video), .tool),
        .group("video.frames.credits", .page(.video), .tool),
        .group("video.frames.sheet", .page(.video), .tool),
        .section("video.frames.advanced", .page(.video), .tool),
    ]

    private static let videoEffects: [LuttySectionEntry] = [
        .section("video.fx", .page(.videoEffects)),
        .section("video.covers", .page(.videoEffects)),
        .section("video.motion", .page(.videoEffects)),
        .section("picture.stabilisation", .page(.videoEffects)),
        .group("picture.stabilisation.advanced", .page(.videoEffects)),
        .group("styles.controls.motion", .page(.videoEffects)),
        .section("video.frameProcessing", .page(.videoEffects)),
    ]

    private static let audio: [LuttySectionEntry] = [
        .section("audio.level", .page(.audio)),
        .section("audio.replaceVoice", .page(.audio)),
        .section("audio.cleanup", .page(.audio)),
        .section("audio.equalizer", .page(.audio)),
        .group("audio.equalizer.bands", .page(.audio)),
        .section("audio.track", .page(.audio)),
        .section("audio.match", .page(.audio)),
        .section("audio.waveform", .page(.audio)),
    ]

    private static let text: [LuttySectionEntry] = [
        .section("text.presets", .page(.text)),
        .section("text.layers", .page(.text)),
        .group("text.canvasScale", .page(.text)),
        .section("text.transcript", .page(.text)),
    ]

    private static let export: [LuttySectionEntry] = [
        .section("export.presets", .page(.export)),
        .section("export.carousel", .page(.export)),
        .section("export.carousel.destination", .page(.export)),
        .section("export.settings", .page(.export)),
        .group("export.settings.destination", .page(.export)),
        .group("export.settings.framing", .page(.export)),
        .group("export.settings.reelCover", .page(.export)),
        .group("export.settings.frameProcessing", .page(.export)),
        .group("export.settings.format", .page(.export)),
        .section("export.sets", .page(.export)),
        .section("export.sets.destination", .page(.export)),
        .section("export.preflight", .page(.export)),
        .section("export.notes", .page(.export)),
        .group("export.postNotes.altText", .page(.export)),
        .section("export.queue", .page(.export)),
    ]

    /// Export Reel sections (`HCI-B3`, Plan 117). Runtime scope is `.exportReel` so Reel Export seeds
    /// `export.reel.format` independently of Photo & Video Export; entries keep `.page(.export)` raw declarations
    /// for `Scripts/test_section_inventory.py` compatibility.
    private static let exportReelRaw: [LuttySectionEntry] = [
        .section("export.reel.format", .page(.export)),
        .section("export.reel.destination", .page(.export)),
        .section("export.reel.cover", .page(.export)),
        .section("export.reel.preflight", .page(.export)),
        .section("export.reel.notes", .page(.export)),
        .section("export.reel.queue", .page(.export)),
    ]

    private static let exportReel: [LuttySectionEntry] = exportReelRaw.map {
        LuttySectionEntry(id: $0.id, scope: .exportReel, level: $0.level, storage: $0.storage, isPrefix: $0.isPrefix)
    }

    /// Export Composite sections (`HCI-B3`). Runtime scope is `.exportComposite` so Composite Export seeds
    /// `export.composite.output` independently of Photo & Video Export; entries keep `.page(.export)` raw
    /// declarations for `Scripts/test_section_inventory.py` compatibility.
    private static let exportCompositeRaw: [LuttySectionEntry] = [
        .section("export.composite.output", .page(.export)),
        .section("export.composite.destination", .page(.export)),
        .section("export.composite.preflight", .page(.export)),
        .section("export.composite.notes", .page(.export)),
        .section("export.composite.queue", .page(.export)),
    ]

    private static let exportComposite: [LuttySectionEntry] = exportCompositeRaw.map {
        LuttySectionEntry(id: $0.id, scope: .exportComposite, level: $0.level, storage: $0.storage, isPrefix: $0.isPrefix)
    }

    /// Record (plan 82). The inspector shows Capture's sections, the take's Review after a recording, or Stream's sections.
    private static let record: [LuttySectionEntry] = [
        .section("record.recording", .page(.record)),
        .group("record.capture.notices", .page(.record)),
        .section("record.sources", .page(.record)),
        .section("record.save", .page(.record)),
        .group("record.saveto.files", .page(.record)),
        .section("record.layout", .page(.record)),
        .section("record.layoutParts", .page(.record)),
        .group("record.layoutParts.layers", .page(.record)),
        .group("record.layoutParts.selected", .page(.record)),
        .group("record.layoutParts.text", .page(.record)),
        .section("record.styles", .page(.record)),
        .group("record.styles.presets", .page(.record)),
        .group("record.styles.shape", .page(.record)),
        .group("record.styles.borderShadow", .page(.record)),
        .group("record.styles.frame", .page(.record)),
        .section("record.attachments", .page(.record)),
        .section("record.formats", .page(.record)),
        .section("record.permissions", .page(.record)),
        .section("record.review", .page(.record)),
    ]

    /// Record › Stream sections. Runtime scope is `.recordStream` so Stream seeds its own starting section and
    /// Collapse All / Expand All acts independently of Capture; entries keep `"record.stream*"` IDs and
    /// `.page(.record)` raw declarations for saved settings and `Scripts/test_section_inventory.py` compatibility.
    private static let recordStreamRaw: [LuttySectionEntry] = [
        .section("record.stream.display", .page(.record)),
        .section("record.stream.sources", .page(.record)),
        .section("record.stream.connect", .page(.record)),
        .section("record.stream", .page(.record)),
        .section("record.stream.sound", .page(.record)),
    ]

    private static let recordStream: [LuttySectionEntry] = recordStreamRaw.map {
        LuttySectionEntry(id: $0.id, scope: .recordStream, level: $0.level, storage: $0.storage, isPrefix: $0.isPrefix)
    }

    /// Compose › Composite sections (plan 80). Runtime scope is `.composite` so Collapse All / Expand All
    /// acts only on Composite; entries keep `"record.composite.*"` IDs for saved settings and
    /// `Scripts/test_section_inventory.py` compatibility.
    private static let compositeRaw: [LuttySectionEntry] = [
        .section("record.composite.sources", .page(.record)),
        .section("record.composite.scene", .page(.record)),
        .section("record.composite.regions", .page(.record)),
        .group("record.composite.regions.covers", .page(.record)),
        .group("record.composite.regions.presets", .page(.record)),
        .group("record.composite.regions.warnings", .page(.record)),
        .group("record.composite.regions.hideOthers", .page(.record)),
        .section("record.composite.titles", .page(.record)),
        .section("record.composite.chapters", .page(.record)),
        .section("record.composite.annotations", .page(.record)),
        .section("record.composite.audio", .page(.record)),
        .section("record.composite.output", .page(.record)),
        .section("record.composite.layoutParts", .page(.record)),
    ]

    private static let composite: [LuttySectionEntry] = compositeRaw.map {
        LuttySectionEntry(id: $0.id, scope: .composite, level: $0.level, storage: $0.storage, isPrefix: $0.isPrefix)
    }

    private static let unify: [LuttySectionEntry] = [
        .section("unify.reel", .page(.unify)),
        .section("unify.style", .page(.unify)),
        .group("unify.style.more", .page(.unify)),
        .section("unify.pacing", .page(.unify)),
        .group("unify.pacing.length", .page(.unify)),
        .group("unify.pacing.trim", .page(.unify)),
        .group("unify.pacing.order", .page(.unify)),
        .section("unify.transitions", .page(.unify)),
        .section("unify.look", .page(.unify)),
        .section("unify.cards", .page(.unify)),
        .section("unify.audio", .page(.unify)),
        .section("unify.format", .page(.unify)),
    ]

    private static let batch: [LuttySectionEntry] = [
        .section("batch.apply", .page(.batch)),
        .group("batch.apply.details", .page(.batch)),
        .group("batch.recipes.groups", .page(.batch)),
    ]

    private static let generation: [LuttySectionEntry] = [
        .section("generation.video", .page(.generation)),
        .group("generation.video.references", .page(.generation)),
        .group("generation.video.models", .page(.generation)),
        .group("generation.video.options", .page(.generation)),
        .section("generation.image", .page(.generation)),
        .group("generation.image.references", .page(.generation)),
        .group("generation.image.models", .page(.generation)),
        .group("generation.image.options", .page(.generation)),
        .section("generation.source", .page(.generation)),
        .section("generation.prompt", .page(.generation)),
        .group("generation.references", .page(.generation)),
        .section("generation.models", .page(.generation)),
        .group("generation.options", .page(.generation)),
        .section("generation.jobs", .page(.generation)),
    ]

    private static let workflows: [LuttySectionEntry] = [
        .section("workflows.workflow", .page(.automation)),
        .group("workflows.steps.audioMatch", .page(.automation)),
        .group("workflows.steps.unify", .page(.automation)),
        .group("workflows.steps.composite", .page(.automation)),
        .section("workflows.nodeInspector", .page(.automation)),
        .section("workflows.nodePalette", .page(.automation)),
        .section("workflows.record", .page(.automation)),
        .section("workflows.save", .page(.automation)),
        .section("workflows.library", .page(.automation)),
        .section("workflows.lastRun", .page(.automation)),
        .group("workflows.results", .page(.automation)),
    ]

    private static let help: [LuttySectionEntry] = [
        .section("help.startHere", .page(.help)),
        .section("help.tutorials", .page(.help)),
        .section("help.search", .page(.help)),
        .section("help.reference", .page(.help)),
        .group("help.reference.cli", .page(.help)),
        // Held open by a finished tutorial's reveal; starting the next tutorial collapses it (`GuidedTutorials.begin`).
        .section("help.feedback", .page(.help)),
    ]

    private static let updates: [LuttySectionEntry] = [
        .section("updates.whatsNew", .page(.updates)),
        .section("updates.history", .page(.updates)),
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
            .section("settings.interface.general", .settings(.interface)),
            .section("settings.interface.camera", .settings(.interface)),
            .section("settings.interface.menuBar", .settings(.interface)),
            .section("settings.ui.tooltips", .settings(.interface)),
            .section("settings.ui.layout", .settings(.interface)),
            .section("settings.interface.advanced", .settings(.interface)),
            .section("settings.editing.enhance", .settings(.editing)),
            .section("settings.editing.styles", .settings(.editing)),
            .section("settings.editing.brushes", .settings(.editing)),
            .section("settings.editing.shotMatch", .settings(.editing)),
            .section("settings.editing.myAuto", .settings(.editing)),
            .section("settings.editing.export", .settings(.editing)),
            .section("settings.editing.advanced", .settings(.editing)),
            .section("settings.models.storage", .settings(.models)),
            .group("settings.models.storageDetails", .settings(.models)),
            .section("settings.models.performance", .settings(.models)),
            .section("settings.models.downloaded", .settings(.models)),
            .section("settings.models.available", .settings(.models)),
            .section("settings.models.builtIn", .settings(.models)),
            .section("settings.ai.account", .settings(.ai)),
            .section("settings.ai.budget", .settings(.ai)),
            .section("settings.ai.search", .settings(.ai)),
            .section("settings.privacy.network", .settings(.privacy)),
            .section("settings.privacy.permissions", .settings(.privacy)),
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
    /// `record.composite.*` sections live under Compose (`Page.unify › Composite`) while keeping their
    /// `"record."` ID prefix for saved settings compatibility.
    static func page(for sectionID: String) -> Page? {
        guard let entry = entry(sectionID) else { return nil }
        switch entry.scope {
        case .page(let page): return page
        case .collections, .clips: return .media
        case .exportReel, .exportComposite: return .export
        case .recordStream: return .record
        case .composite: return .unify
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

    /// The starting sections open on a scope's first visit and after Reset UI (`O-1`, plan 65 UX-014, Plan 100):
    /// every scope opens at most one simple, collapsible section, except Look, which opens two.
    /// Media opens `media.cull` when Cull is active or `media.folder` when a user folder is open; AI Generation
    /// opens `generation.prompt`; Batch opens `batch.selection` when empty; Export opens `export.presets`;
    /// Workflows follows `automation.preferredStartingSectionID`; Record Capture opens `record.permissions` when
    /// needed, `record.sources` before the first take, or none after; Record Stream opens `record.stream.display`
    /// (or `record.stream.connect` when On Air); Composite opens `record.composite.sources` (or
    /// `record.composite.scene` once sources exist); Unify opens `unify.style`; Help opens `help.startHere`.
    static func startingSectionIDs(
        for scope: LuttySectionScope, state: LuttyStartingSectionState = .initial
    ) -> [String] {
        switch scope {
        case .page(.media):
            if state.mediaCullActive { return ["media.cull"] }
            return [state.mediaHasUserFolder ? "media.filter" : "media.library"]
        case .collections:
            return ["media.collections.picture", "media.collections.looks"]
        case .clips:
            return ["media.clips.setup", "media.clips.export"]
        // Adjustments opens too: Exposure is the most used control in a photo editor, so it can't start hidden.
        case .page(.looks): return ["styles.library", "styles.controls"]
        case .page(.touchUp): return ["picture.retouch"]
        case .page(.picture): return ["picture.crop"]
        case .page(.video): return ["video.clip"]
        case .page(.videoEffects): return ["video.fx"]
        case .page(.audio): return ["audio.level"]
        case .page(.text): return ["text.presets"]
        case .page(.export): return ["export.presets"]
        case .exportReel: return ["export.reel.format"]
        case .exportComposite: return ["export.composite.output"]
        case .page(.record):
            guard let needsPermission = state.recordNeedsPermission else { return [] }
            if needsPermission { return ["record.permissions"] }
            return state.recordHasCompletedTake ? [] : ["record.sources"]
        case .recordStream:
            return [state.streamIsOnAir ? "record.stream.connect" : "record.stream.sources"]
        case .page(.unify): return ["unify.style"]
        case .page(.batch): return ["batch.apply"]
        case .page(.generation): return ["generation.video"]
        case .page(.automation):
            if let preferred = state.workflowsPreferredSectionID, preferred != "workflows.run" {
                return [preferred]
            }
            return state.hasSavedWorkflow ? ["workflows.workflow"] : ["workflows.record"]
        case .page(.help): return ["help.startHere"]
        case .page(.updates): return ["updates.whatsNew"]
        case .settings(.interface): return ["settings.ui.appearance"]
        case .settings(.models): return ["settings.models.storage"]
        case .settings(.ai): return ["settings.ai.account"]
        case .settings(.privacy): return ["settings.privacy.network"]
        case .composite:
            return [state.compositeHasSources ? "record.composite.scene" : "record.composite.sources"]
        case .page(.settings),
             .settings(.shortcuts), .settings(.editing):
            return []
        }
    }

    /// The primary section open on a scope's first visit and after Reset UI (`startingSectionIDs(for:state:).first`).
    static func startingSectionID(
        for scope: LuttySectionScope, state: LuttyStartingSectionState = .initial
    ) -> String? {
        startingSectionIDs(for: scope, state: state).first
    }

    /// Whether `id` is among its scope's starting sections under `state`. Tool sections never qualify, so seeding one
    /// can never enter a mode.
    static func isStartingSection(_ id: String, state: LuttyStartingSectionState = .initial) -> Bool {
        guard let entry = entry(id), entry.level == .section, entry.storage == .settings else { return false }
        return startingSectionIDs(for: entry.scope, state: state).contains(id)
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
        let starting = startingSectionIDs(for: entry.scope, state: state)
            .filter { self.entry($0)?.storage == .settings }
        guard !starting.isEmpty else { return false }
        settings.setSections(starting, expanded: true)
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
        settings.lastSettingsSection = nil
        for entry in entries {
            if case .defaults(let key) = entry.storage { (defaults ?? .standard).set(false, forKey: key) }
        }
        let starting = scopes.flatMap { startingSectionIDs(for: $0, state: state) }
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

    func scope(
        for page: Page,
        isComposite: Bool = false,
        isRecordStream: Bool = false,
        isCollections: Bool = false,
        isClips: Bool = false,
        projectKind: ProjectKind? = nil
    ) -> LuttySectionScope {
        if page == .media && (isCollections || reports.values.contains { LuttySectionRegistry.entry($0.id)?.scope == .collections }) {
            return .collections
        }
        if page == .media && (isClips || reports.values.contains { LuttySectionRegistry.entry($0.id)?.scope == .clips }) {
            return .clips
        }
        if page == .settings { return .settings(settingsSection ?? .interface) }
        if page == .export {
            if let projectKind {
                switch projectKind {
                case .reel: return .exportReel
                case .composite: return .exportComposite
                case .mediaEdit, .stream: return .page(.export)
                }
            }
            if reports.values.contains(where: { LuttySectionRegistry.entry($0.id)?.scope == .exportReel }) {
                return .exportReel
            }
            if reports.values.contains(where: { LuttySectionRegistry.entry($0.id)?.scope == .exportComposite }) {
                return .exportComposite
            }
            return .page(.export)
        }
        if page == .unify && isComposite { return .composite }
        if page == .record && (isRecordStream || reports.values.contains { LuttySectionRegistry.entry($0.id)?.scope == .recordStream }) {
            return .recordStream
        }
        return .page(page)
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

/// One mounted disclosure's key and one-shot reveal tracker. A class, so `@StateObject` keeps it for the view's
/// life; the app avoids `@State`.
final class LuttySectionReportToken: ObservableObject {
    let id = UUID()
    var lastRevealed = false
    var didCheckInitialReveal = false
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
