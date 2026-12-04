import Foundation

/// How a workspace tab uses the area to the left of the inspector. The app, the CLI layout report and native
/// capture all read this one table, so a new tab has to choose its surface deliberately.
public enum WorkspaceSurface: String, Codable, CaseIterable, Sendable {
    /// The shared stage: preview, transport, timeline and media selector in one column. Switching between stage
    /// tabs keeps the stage geometry, selection and playhead.
    case stage
    /// A multi-asset working surface (Unify storyboard, Batch grid) that replaces the stage while its tab is open.
    /// Playback stops on entry; the selection and playhead are kept for the return to a stage tab.
    case workingSurface
    /// A full-width page with no preview column.
    case page

    public static let stagePages = ["media", "looks", "picture", "audio", "text", "export"]
    public static let workingSurfacePages = ["unify", "batch"]
    public static let fullPages = ["generation", "automation", "workflows", "settings", "help"]
    public static let allPages = stagePages + workingSurfacePages + fullPages

    /// The surface for an automation page name, such as `looks` or `generation`.
    public init?(page: String) {
        if Self.stagePages.contains(page) {
            self = .stage
        } else if Self.workingSurfacePages.contains(page) {
            self = .workingSurface
        } else if Self.fullPages.contains(page) {
            self = .page
        } else {
            return nil
        }
    }

    public var showsStage: Bool { self == .stage }
    /// Video keeps playing only while the stage stays on screen.
    public var keepsPlayback: Bool { self == .stage }
}
