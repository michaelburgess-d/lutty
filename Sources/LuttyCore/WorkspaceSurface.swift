import Foundation

/// What a workspace tab shows above the shared tray, to the left of its inspector. Every tab has the same
/// left-hand column: its primary content on top and one shared tray (transport, timeline lanes and media
/// selector) anchored at the bottom. The app, the CLI layout report and native capture all read this one table,
/// so a new tab has to choose its primary content and tray routing deliberately.
public enum WorkspaceSurface: String, Codable, CaseIterable, Sendable {
    /// The shared preview canvas. Every tab except Unify shows the shared stage (or Record's capture stage) here.
    case stage
    /// The Unify storyboard: its own preview of the planned video and the storyboard strip.
    case storyboard
    /// Legacy/unknown-page fallback. No active tab uses `.page` (plan 57 E retired full pages); kept for
    /// unknown page names and legacy `Codable` / `PreviewLayout` compatibility.
    case page

    /// Editing tabs. Only these offer full-screen preview and tab-specific canvas tools.
    public static let stagePages = ["media", "looks", "touchup", "picture", "video", "video-effects", "audio", "text", "export"]
    public static let storyboardPages = ["unify"]
    /// Tabs whose primary content is the shared canvas: the editing tabs, Batch, AI Generation, Workflows, Settings
    /// and Help. Each keeps every control in its inspector, so its left-hand column shows the current media (or the
    /// selected generation job's preview on AI Generation) above the shared tray (plan 57 D–E).
    /// Record (plan 82) draws its own stage — the layout preview, recording status or the take's player — in place of
    /// the shared canvas, with every Capture control in its inspector.
    public static let previewPages = stagePages + ["record", "batch", "generation", "automation", "settings", "help", "updates"]
    /// Every tab in rail order.
    public static let allPages = stagePages + ["record", "unify", "batch", "generation", "automation", "settings", "help", "updates"]
    /// Tabs whose primary UI lives exclusively in the Inspector (`UX-289`). Navigating here while the Inspector
    /// is hidden temporarily reveals it until the user navigates away to a preview tab.
    public static let inspectorOnlyPages: Set<String> = ["settings"]
    /// Destination tabs where clip timeline lanes start hidden on arrival without mutating the stored global
    /// `LayoutPreferences.lanes` (`UX-020`).
    public static let lanesStartHiddenPages: Set<String> = ["settings", "help", "updates"]

    /// Whether `page` is an inspector-only tab (currently `"settings"`, `UX-289`).
    public static func isInspectorOnly(page: String) -> Bool {
        inspectorOnlyPages.contains(page)
    }

    /// Whether clip timeline lanes start hidden on `page` unless explicitly overridden for the visit (`UX-020`).
    public static func lanesStartHidden(page: String) -> Bool {
        lanesStartHiddenPages.contains(page)
    }

    /// Resolves effective lanes visibility for `page` without mutating `storedLanes` (`UX-020`).
    ///
    /// - Parameters:
    ///   - page: Canonical automation page name.
    ///   - storedLanes: The persisted global `LayoutPreferences.lanes` flag.
    ///   - lanesOverride: Optional per-visit override set when the user explicitly toggles Timeline on a
    ///     surface whose lanes start hidden (`settings`, `help`, or `updates`). Pass `nil` on normal tab arrival.
    public static func effectiveLanes(
        for page: String,
        storedLanes: Bool,
        lanesOverride: Bool? = nil
    ) -> Bool {
        if let lanesOverride {
            return lanesOverride
        }
        if lanesStartHidden(page: page) {
            return false
        }
        return storedLanes
    }

    /// The surface for an automation page name, such as `looks` or `generation`.
    public init?(page: String) {
        if Self.previewPages.contains(page) {
            self = .stage
        } else if Self.storyboardPages.contains(page) {
            self = .storyboard
        } else {
            return nil
        }
    }

    /// The shared tray is part of every tab's left-hand column.
    public var showsTray: Bool { true }
    /// The shared preview canvas is on screen, with its controls below it (`PreviewLayout.showsPreviewControls`).
    public var showsStage: Bool { self == .stage }
    /// Legacy surface-level playback flag. Callers that know the active page should use
    /// `WorkspaceSurface.keepsPlayback(for:recordSection:)` so entering `record` also pauses
    /// background library clip playback (Record has its own stage and transports).
    public var keepsPlayback: Bool { self != .storyboard }

    /// Whether switching to `page` (and optional `recordSection`) should preserve background library clip playback.
    /// Entering `unify` or `record` pauses the hidden library clip player so audio never leaks behind Record or Storyboard.
    public static func keepsPlayback(for page: String, recordSection: RecordSection? = nil) -> Bool {
        page != "unify" && page != "record"
    }

    /// Instance helper delegating to `WorkspaceSurface.keepsPlayback(for:recordSection:)`.
    public func keepsPlayback(page: String, recordSection: RecordSection? = nil) -> Bool {
        Self.keepsPlayback(for: page, recordSection: recordSection)
    }

    /// What Undo and Redo change on this surface. The rail arrows, the Edit menu and the keyboard all follow it.
    public var historyDocument: HistoryDocument { self == .storyboard ? .reel : .edits }

    /// Resolves the active Undo/Redo history document for `page`, `recordSection`, and `recordPhase`.
    public static func historyDocument(
        page: String,
        recordSection: RecordSection? = nil,
        recordPhase: RecordPhaseKind? = nil
    ) -> HistoryDocument {
        switch page {
        case "unify":
            return recordSection == .composite ? .composite : .reel
        case "record":
            switch recordSection {
            case .composite:
                return .composite
            case .capture, .stream, nil:
                return (recordPhase == nil || recordPhase == .idle) ? .recordCapture : .edits
            }
        default:
            return .edits
        }
    }

    /// What the tray's transport slot shows for this surface, accounting for Record subtabs and phase when `page` is supplied.
    public func transport(
        video: Bool,
        page: String? = nil,
        recordSection: RecordSection? = nil,
        recordPhase: RecordPhaseKind? = nil
    ) -> TrayTransport {
        if (page == "record" || page == "unify") && recordSection == .composite {
            return .composite
        }
        if page == "record" {
            switch recordSection {
            case .composite:
                return .composite
            case .stream:
                return .none
            case .capture, nil:
                return recordPhase == .review ? .recordReview : .none
            }
        }
        switch self {
        case .storyboard: return .storyboard
        case .stage, .page: return video ? .clip : .none
        }
    }

    /// Media and Styles are the tabs whose primary content includes the still photo style shelf above the tray
    /// in Single preview (`UX-020`).
    public static func hasPhotoStyleShelf(page: String) -> Bool {
        page == "media" || page == "looks"
    }

    /// Whether the still photo style shelf shows for `page`, `media`, `arrangement`, and `cullActive` (`UX-020`, Plan 115):
    /// `true` only for a still image in Single preview on Media (Browse) or Styles. Suppressed in Cull mode so the
    /// loupe and Compare Best stage reclaim the full vertical height.
    public static func hasPhotoStyleShelf(
        page: String,
        media: PreviewMediaKind,
        arrangement: PreviewArrangement = .single,
        cullActive: Bool = false
    ) -> Bool {
        if page == "media" && cullActive { return false }
        return hasPhotoStyleShelf(page: page) && media == .still && arrangement == .single
    }

    /// Resolves a canonical page name's surface, falling back to `.page` for any unknown name.
    public static func resolved(page: String) -> WorkspaceSurface {
        WorkspaceSurface(page: page) ?? .page
    }
}

/// The history that Undo and Redo act on.
public enum HistoryDocument: String, Codable, CaseIterable, Sendable {
    /// The selected media's edits: grade, picture, text, audio and timeline.
    case edits
    /// The Unify reel: its media, order and options. Grade edits are undone on their own tabs.
    case reel
    /// Record › Composite: scenes, layouts, sources, titles, audio and output settings.
    case composite
    /// Record › Capture Layout Studio: slot/part moves, resizes, styles, and template switches.
    case recordCapture
    /// Workflows › Node Graph: node edits, moves, wiring, bypasses, and condition changes.
    case workflowGraph
}

/// Subtabs inside the Record tab (`Capture`, `Composite`, `Stream`).
public enum RecordSection: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case capture, composite, stream
    public var id: Self { self }
}

/// Pure lifecycle phase of a Capture session shared by `PreviewLayout`, `ShortcutContext`, and CLI layout reports.
public enum RecordPhaseKind: String, Codable, CaseIterable, Hashable, Sendable {
    case idle, countdown, recording, finalising, review
}

/// What the shared tray's transport slot controls.
public enum TrayTransport: String, Codable, CaseIterable, Sendable {
    /// A still, no media, Capture setup/live recording, or Stream: the slot is empty and the canvas or page takes the room.
    /// On the tabs that show the shared preview, its controls take a row of their own below the canvas (`PreviewLayout.controlsRowHeight`).
    case none
    /// The selected clip: transport row, video lane and audio lane.
    case clip
    /// The Unify storyboard: unified transport row plus collapsible Unify NLE timeline lanes.
    case storyboard
    /// Record › Composite: unified Composite transport row plus collapsible Composite timeline lanes.
    case composite
    /// Record › Capture › Review: unified review transport row plus optional collapsible mark/cue strip.
    case recordReview

    /// Whether this transport mode has a collapsible lanes/cue region below its transport row.
    public var supportsLanes: Bool {
        self == .clip || self == .storyboard || self == .composite || self == .recordReview
    }

    public var height: CGFloat {
        switch self {
        case .none: 0
        case .clip: PreviewLayout.videoShelfHeight
        case .storyboard: PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight
        case .composite: PreviewLayout.transportHeight + PreviewLayout.compositeLanesHeight
        case .recordReview: PreviewLayout.transportHeight + PreviewLayout.reviewCueStripHeight
        }
    }
}

/// What a click in the shared media selector does on a tab. The selector always lists the same library, so it
/// keeps its place; only the action and badges change.
public enum TraySelectorRole: String, Codable, CaseIterable, Sendable {
    /// Editing and utility tabs: a click shows the media in the preview and never changes the selection. The check
    /// badge and command-click add or remove it from the one selection; shift-click adds a range.
    case choose
    /// Unify: add the media to the end of the Unify video, or remove it.
    case storyboardMembership
    /// Record › Composite: add or select sources participating in the Composite project.
    case compositeSources
    /// Record › Capture & Stream: attach media to layout slots or open takes in Review/Composite without mutating off-screen selection.
    case recordAttachments

    public init(page: String, recordSection: RecordSection? = nil) {
        switch page {
        case "unify":
            self = (recordSection == .composite) ? .compositeSources : .storyboardMembership
        case "record":
            self = (recordSection == .composite) ? .compositeSources : .recordAttachments
        default:
            self = .choose
        }
    }
}
