import Foundation

/// What a workspace tab shows above the shared tray, to the left of its inspector. Every tab has the same
/// left-hand column: its primary content on top and one shared tray (transport, timeline lanes and media
/// selector) anchored at the bottom. The app, the CLI layout report and native capture all read this one table,
/// so a new tab has to choose its primary content and tray routing deliberately.
public enum WorkspaceSurface: String, Codable, CaseIterable, Sendable {
    /// The shared preview canvas. Editing tabs, Batch, Settings and Help show the selected media here.
    case stage
    /// The Unify storyboard: its own preview of the planned video and the storyboard strip.
    case storyboard
    /// A tab's own page (AI Generation, Workflows) above the tray. Workflows' page name is `automation`.
    case page

    /// Editing tabs. Only these offer full-screen preview and tab-specific canvas tools.
    public static let stagePages = ["media", "looks", "picture", "audio", "text", "export"]
    public static let storyboardPages = ["unify"]
    /// Tabs whose primary content is the shared canvas: the editing tabs, Batch, Settings and Help. Settings and Help
    /// keep every control in their inspectors, so their left-hand columns show the current media like the editing
    /// tabs (plan 57 D for Help).
    /// Record (plan 82) draws its own stage — the layout preview, recording status or the take's player — in place of
    /// the shared canvas, with every Capture control in its inspector.
    public static let previewPages = stagePages + ["record", "batch", "settings", "help"]
    /// Full pages. `automation` is the Workflows page, which also took over the former separate `workflows` page.
    public static let fullPages = ["generation", "automation"]
    /// Every tab in rail order.
    public static let allPages = stagePages + ["record", "unify", "batch", "generation", "automation", "settings", "help"]

    /// The surface for an automation page name, such as `looks` or `generation`.
    public init?(page: String) {
        if Self.previewPages.contains(page) {
            self = .stage
        } else if Self.storyboardPages.contains(page) {
            self = .storyboard
        } else if Self.fullPages.contains(page) {
            self = .page
        } else {
            return nil
        }
    }

    /// The shared tray is part of every tab's left-hand column.
    public var showsTray: Bool { true }
    /// The shared preview canvas is on screen, with its controls below it (`PreviewLayout.showsPreviewControls`).
    public var showsStage: Bool { self == .stage }
    /// The tray's transport drives the selected clip everywhere except Unify, where it drives the storyboard.
    /// Clip playback therefore continues across every other tab.
    public var keepsPlayback: Bool { self != .storyboard }
    /// What Undo and Redo change on this surface. The rail arrows, the Edit menu and the keyboard all follow it.
    public var historyDocument: HistoryDocument { self == .storyboard ? .reel : .edits }

    /// What the tray's transport slot shows for this surface.
    public func transport(video: Bool) -> TrayTransport {
        switch self {
        case .storyboard: .storyboard
        case .stage, .page: video ? .clip : .none
        }
    }

    /// The Media tab is the only tab whose primary content includes the still photo style shelf above the tray.
    public static func hasPhotoStyleShelf(page: String) -> Bool {
        page == "media"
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
}

/// What the shared tray's transport slot controls.
public enum TrayTransport: String, Codable, CaseIterable, Sendable {
    /// A still or no media: the slot is empty and the canvas or page takes the room. On the tabs that show the
    /// preview, its controls take a row of their own below the canvas (`PreviewLayout.controlsRowHeight`).
    case none
    /// The selected clip: transport row, video lane and audio lane.
    case clip
    /// The Unify storyboard: one transport row for the planned video. Clip lanes are hidden.
    case storyboard

    public var height: CGFloat {
        switch self {
        case .none: 0
        case .clip: PreviewLayout.videoShelfHeight
        case .storyboard: PreviewLayout.transportHeight
        }
    }
}

/// What a click in the shared media selector does on a tab. The selector always lists the same library, so it
/// keeps its place; only the action and badges change.
public enum TraySelectorRole: String, Codable, CaseIterable, Sendable {
    /// Every tab but Unify: a click shows the media in the preview and never changes the selection. The check
    /// badge and command-click add or remove it from the one selection; shift-click adds a range.
    case choose
    /// Unify: add the media to the end of the Unify video, or remove it.
    case storyboardMembership

    public init(page: String) {
        self = page == "unify" ? .storyboardMembership : .choose
    }
}
