import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// One addressable tab or masthead subtab in a project window. Rail tabs group subtabs: `media` groups
/// `cull`, `generation` is a top-level Cloud AI Make tab (Plan 118), `styles` groups `picture` (`Look | TouchUp | Frame`),
/// `video` groups `videoEffects` and `audio` (`Edit | Effects | Audio`), `recordCapture`/`recordStream` share the
/// Record rail tab, `unify`/`composite` share the Compose rail tab, `batch` groups `workflows`, and
/// `help` groups `updates` (Plan 102 §3, Plan 106, Plan 109, Plan 118).
public enum ProjectTab: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case media
    case cull
    case generation
    case styles
    case picture
    case video
    case videoEffects
    case audio
    case text
    case recordCapture
    case recordStream
    case unify
    case composite
    case batch
    case workflows
    case export
    case settings
    case help
    case updates

    public var id: Self { self }

    /// User-facing tab title as shown in the rail and masthead switchers.
    public var displayTitle: String {
        switch self {
        case .media: "Media"
        case .cull: "Cull"
        case .generation: "Cloud AI"
        case .styles: "Styles"
        case .picture: "Frame"
        case .video: "Video"
        case .videoEffects: "Effects"
        case .audio: "Audio"
        case .text: "Text"
        case .recordCapture: "Capture"
        case .recordStream: "Stream"
        case .unify: "Unify"
        case .composite: "Composite"
        case .batch: "Batch"
        case .workflows: "Workflows"
        case .export: "Export"
        case .settings: "Settings"
        case .help: "Help"
        case .updates: "Updates"
        }
    }

    /// Canonical Automation/CLI page name (`WorkspaceSurface` naming) this tab navigates to.
    public var automationPageName: String {
        switch self {
        case .media, .cull: "media"
        case .generation: "generation"
        case .styles: "looks"
        case .picture: "picture"
        case .video: "video"
        case .videoEffects: "video-effects"
        case .audio: "audio"
        case .text: "text"
        case .recordCapture, .recordStream: "record"
        case .unify, .composite: "unify"
        case .batch: "batch"
        case .workflows: "automation"
        case .export: "export"
        case .settings: "settings"
        case .help: "help"
        case .updates: "updates"
        }
    }

    /// Rail page (top-level navigation entry) this tab belongs to, in navigation-rail naming.
    public var railPageName: String {
        switch self {
        case .media, .cull: "media"
        case .generation: "generation"
        case .styles, .picture: "looks"
        case .video, .videoEffects, .audio: "video"
        case .text: "text"
        case .recordCapture, .recordStream: "record"
        case .unify, .composite: "unify"
        case .batch, .workflows: "batch"
        case .export: "export"
        case .settings: "settings"
        case .help, .updates: "help"
        }
    }
}

/// Per-project user customisation of the optional tabs, persisted in the manifest. Only tabs listed by
/// `ProjectTabPolicy.toggleableOptionalTabs(for:)` respond to these overrides; required tabs and tabs
/// that conflict with the project's deliverable ignore them entirely.
public struct ProjectTabOverrides: Codable, Equatable, Hashable, Sendable {
    public var enabled: Set<ProjectTab>
    public var disabled: Set<ProjectTab>

    public init(enabled: Set<ProjectTab> = [], disabled: Set<ProjectTab> = []) {
        self.enabled = enabled
        self.disabled = disabled
    }

    public var isEmpty: Bool { enabled.isEmpty && disabled.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case disabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = Set(try container.decodeIfPresent([ProjectTab].self, forKey: .enabled) ?? [])
        disabled = Set(try container.decodeIfPresent([ProjectTab].self, forKey: .disabled) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled.sorted { $0.rawValue < $1.rawValue }, forKey: .enabled)
        try container.encode(disabled.sorted { $0.rawValue < $1.rawValue }, forKey: .disabled)
    }
}

/// Which tabs a project shows, derived from its `ProjectKind` plus the user's `ProjectTabOverrides`
/// (Plan 102 §3.1). Pure and deterministic so the app rail, CLI layout report and tests all agree.
public struct ProjectTabPolicy: Equatable, Hashable, Sendable {
    public let kind: ProjectKind
    public let overrides: ProjectTabOverrides

    public init(kind: ProjectKind, overrides: ProjectTabOverrides = .init()) {
        self.kind = kind
        self.overrides = overrides
    }

    /// Tabs shown by default for `kind`, before user overrides (Plan 102 §3.1, Plan 109 Option A).
    public static func defaultTabs(for kind: ProjectKind) -> Set<ProjectTab> {
        switch kind {
        case .mediaEdit:
            [.media, .cull, .generation, .styles, .picture, .video, .videoEffects, .audio, .text,
             .batch, .workflows, .export, .settings, .help, .updates]
        case .reel:
            [.media, .cull, .generation, .styles, .picture, .video, .videoEffects, .audio, .text,
             .unify, .export, .settings, .help, .updates]
        case .composite:
            [.media, .generation, .styles, .picture, .video, .videoEffects, .audio, .recordCapture,
             .composite, .export, .settings, .help, .updates]
        case .stream:
            [.media, .recordStream, .settings, .help, .updates]
        }
    }

    /// Optional tabs the user may show or hide in Project Settings for `kind` (Plan 102 §4.2, Plan 109), in
    /// settings display order. Toggling `.video` hides or shows the entire `Video (Edit | Effects | Audio)`
    /// rail tab in one switch for photo-only workflows.
    public static func toggleableOptionalTabs(for kind: ProjectKind) -> [ProjectTab] {
        switch kind {
        case .mediaEdit: [.video, .text, .cull, .generation, .batch, .workflows]
        case .reel: [.video, .cull, .generation, .text, .workflows]
        case .composite: [.generation, .text, .workflows]
        case .stream: [.generation]
        }
    }

    /// Tabs that can never appear in `kind` because they belong to a different deliverable. Overrides
    /// naming one of these are ignored, so a Reel project can never mount Composite (and vice versa),
    /// a Composite project can never mount Stream or Unify, a Stream project can never mount Capture,
    /// and a Live Stream project never grows an Export tab.
    static func neverVisibleTabs(for kind: ProjectKind) -> Set<ProjectTab> {
        let reachable = defaultTabs(for: kind).union(toggleableOptionalTabs(for: kind))
        return Set(ProjectTab.allCases).subtracting(reachable)
    }

    /// Whether `tab` is visible in this project. Required tabs (the defaults that are not toggleable,
    /// including `media`, `settings`, `help`, `updates` and the kind's own deliverable tabs) are always
    /// visible; conflicting deliverable tabs are never visible; toggleable tabs follow the overrides,
    /// with `disabled` winning over `enabled` when a tab appears in both.
    ///
    /// Plan 109 Option A: `.videoEffects` and `.audio` follow the `.video` toggle (while still honoring
    /// legacy persisted `overrides.disabled.contains(.audio)` for `.audio` alone so pre-Plan-109 projects
    /// continue behaving cleanly).
    public func isVisible(_ tab: ProjectTab) -> Bool {
        if Self.neverVisibleTabs(for: kind).contains(tab) { return false }
        let toggleable = Self.toggleableOptionalTabs(for: kind)
        if (tab == .videoEffects || tab == .audio), toggleable.contains(.video) {
            if overrides.disabled.contains(.video) { return false }
            if tab == .audio && overrides.disabled.contains(.audio) { return false }
            if overrides.enabled.contains(.video) { return true }
            return Self.defaultTabs(for: kind).contains(tab)
        }
        guard toggleable.contains(tab) else {
            return Self.defaultTabs(for: kind).contains(tab)
        }
        if overrides.disabled.contains(tab) { return false }
        if overrides.enabled.contains(tab) { return true }
        return Self.defaultTabs(for: kind).contains(tab)
    }

    /// Every currently visible tab, in declared tab order.
    public var visibleTabs: [ProjectTab] {
        ProjectTab.allCases.filter { isVisible($0) }
    }

    /// Ordered rail page names to render: edit group, make group, then the pinned app group
    /// (`settings`, `help`). A rail page appears when any of its tabs is visible.
    public var visibleRailPages: [String] {
        let order = ["media", "looks", "video", "text", "record",
                     "unify", "batch", "generation", "export", "settings", "help"]
        let visible = Set(visibleTabs.map(\.railPageName))
        return order.filter { visible.contains($0) }
    }

    /// Visible masthead subtabs for a rail page, in declared tab order (empty when the page is hidden).
    public func visibleSubtabs(forRailPage railPage: String) -> [ProjectTab] {
        ProjectTab.allCases.filter { $0.railPageName == railPage && isVisible($0) }
    }

    /// Whether navigating to an Automation page name is allowed in this project. Accepts both rail page
    /// names (`record`, `unify`, `batch`, `video`) and subtab automation names (`generation`, `automation`, `video-effects`, `audio`).
    public func isPageAllowed(_ automationName: String) -> Bool {
        switch automationName {
        case "looks", "touchup", "picture": return isVisible(.styles) || isVisible(.picture)
        case "video", "video-effects", "motion": return isVisible(.video) || isVisible(.videoEffects)
        case "audio": return isVisible(.audio) || isVisible(.video)
        case "record": return isVisible(.recordCapture) || isVisible(.recordStream)
        case "unify": return isVisible(.unify) || isVisible(.composite)
        case "batch": return isVisible(.batch) || isVisible(.workflows)
        case "help": return isVisible(.help) || isVisible(.updates)
        default:
            return ProjectTab.allCases.contains { $0.automationPageName == automationName && isVisible($0) }
        }
    }

    /// `automationName` when allowed, otherwise the kind's starting page — used to land safely when a
    /// restored page, shortcut or capture flag names a tab this project does not have.
    public func fallbackPage(for automationName: String) -> String {
        isPageAllowed(automationName) ? automationName : kind.startingPageName
    }

    /// Rail label for the Record entry, adapted to the project deliverable (HCI-A3).
    /// Returns `"Stream"` when only Stream is visible (e.g. Live Stream projects), otherwise `"Record"`.
    public var recordRailLabel: String {
        (isVisible(.recordStream) && !isVisible(.recordCapture)) ? "Stream" : "Record"
    }

    /// Rail label for the Compose entry, adapted to the project deliverable (Plan 102 decision D-7).
    public var composeRailLabel: String {
        switch kind {
        case .reel: "Reel"
        case .composite: "Composite"
        case .mediaEdit, .stream: "Compose"
        }
    }

    /// The Record subtab this kind uses, when it has a Record tab at all.
    public var recordSectionForKind: RecordSection? { kind.defaultRecordSection }

    /// Workflow run scopes offered in this project kind, in Automation naming.
    public var allowedWorkflowRunScopes: [String] {
        switch kind {
        case .mediaEdit: ["current", "selected", "picked", "shown"]
        case .reel: ["unifyReel", "current", "selected"]
        case .composite: ["compositeProject", "current", "selected"]
        case .stream: []
        }
    }

    /// One-line preview of the primary visible tabs for Hub cards, e.g.
    /// `"Media · Styles · Video · Text · Batch · Cloud AI · Export"`.
    public var visibleTabsSummary: String {
        var parts: [String] = []
        if isVisible(.media) { parts.append(ProjectTab.media.displayTitle) }
        if isVisible(.styles) || isVisible(.picture) { parts.append(ProjectTab.styles.displayTitle) }
        if isVisible(.video) || isVisible(.videoEffects) || isVisible(.audio) {
            parts.append(ProjectTab.video.displayTitle)
        }
        if isVisible(.text) { parts.append(ProjectTab.text.displayTitle) }
        if isVisible(.recordCapture) || isVisible(.recordStream) { parts.append(recordRailLabel) }
        if isVisible(.unify) || isVisible(.composite) { parts.append(composeRailLabel) }
        if isVisible(.batch) {
            parts.append(ProjectTab.batch.displayTitle)
        } else if isVisible(.workflows) {
            parts.append(ProjectTab.workflows.displayTitle)
        }
        if isVisible(.generation) { parts.append(ProjectTab.generation.displayTitle) }
        if isVisible(.export) { parts.append(ProjectTab.export.displayTitle) }
        return parts.joined(separator: " · ")
    }
}
