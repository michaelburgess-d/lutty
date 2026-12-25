import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// The kind of deliverable a Lutty project produces (Plan 101). One project has exactly one kind, which
/// decides its visible tabs (`ProjectTabPolicy`), its Export behaviour (`ProjectExportPlan`) and its
/// starting page. Persisted in `project.json` as the manifest `kind`.
public enum ProjectKind: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    /// Edit individual photos and clips and export finished files, carousels or export sets.
    case mediaEdit
    /// Arrange photos and clips into one finished Reel movie.
    case reel
    /// Record or combine multiple sources into one Composite programme movie.
    case composite
    /// Present a live programme feed to a virtual display (On Air); there is no file export.
    case stream

    public var id: Self { self }

    /// Stable lowercase name used by the CLI (`--project-kind`) and Automation.
    public var cliName: String {
        switch self {
        case .mediaEdit: "edit"
        case .reel: "reel"
        case .composite: "composite"
        case .stream: "stream"
        }
    }

    /// Parses a CLI kind name, accepting `"edit"`, `"mediaEdit"` and `"media-edit"` for `.mediaEdit`,
    /// case-insensitively and ignoring surrounding whitespace.
    public init?(cliName: String) {
        switch cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "edit", "mediaedit", "media-edit": self = .mediaEdit
        case "reel": self = .reel
        case "composite": self = .composite
        case "stream": self = .stream
        default: return nil
        }
    }

    /// User-facing project type name shown in the Project Hub, window subtitle and project menu.
    public var displayName: String {
        switch self {
        case .mediaEdit: "Photo & Video"
        case .reel: "Reel"
        case .composite: "Talk & Composite"
        case .stream: "Live Stream"
        }
    }

    /// Default name for a new unsaved (scratch) project of this kind.
    public var untitledName: String {
        switch self {
        case .mediaEdit: "Untitled Photo & Video"
        case .reel: "Untitled Reel"
        case .composite: "Untitled Talk & Composite"
        case .stream: "Untitled Live Stream"
        }
    }

    /// One-line description of the project type, shown on its Project Hub card (Plan 102).
    public var subtitle: String {
        switch self {
        case .mediaEdit: "Organise, grade and export individual photos and clips."
        case .reel: "Arrange photos and clips into one finished reel."
        case .composite: "Record and combine your camera, screen and clips into one video."
        case .stream: "Show your camera and screen together in Zoom, Teams or Meet."
        }
    }

    /// The Project Hub's main button: what the person does first to start this kind of project.
    public var startTitle: String {
        switch self {
        case .mediaEdit: "Choose Photos & Videos…"
        case .reel: "Choose Clips…"
        case .composite: "Add Sources…"
        case .stream: "Set Up Stream"
        }
    }

    /// What Export (or going On Air) produces for this kind, in plain words.
    public var deliverableSummary: String {
        switch self {
        case .mediaEdit: "Edited photos, clips, carousels, or export sets"
        case .reel: "One finished Reel movie"
        case .composite: "One finished video that combines your camera, screen and clips"
        case .stream: "A live picture you can share in a video call"
        }
    }

    /// Compact deliverable badge for Hub cards and recent-project rows.
    public var shortDeliverableBadge: String {
        switch self {
        case .mediaEdit: "Files"
        case .reel: "1 Reel"
        case .composite: "1 Video"
        case .stream: "Live"
        }
    }

    /// SF Symbol matching the kind's primary Lutty tab artwork.
    public var symbolName: String {
        switch self {
        case .mediaEdit: "photo.on.rectangle.angled"
        case .reel: "film"
        case .composite: "rectangle.split.2x1"
        case .stream: "antenna.radiowaves.left.and.right"
        }
    }

    /// Automation page name a new project of this kind opens on.
    public var startingPageName: String {
        switch self {
        case .mediaEdit: "media"
        case .reel, .composite: "unify"
        case .stream: "record"
        }
    }

    /// Compose sub-section (`"unify"` or `"composite"`) a new project opens on, when it has one.
    public var defaultComposeSectionName: String? {
        switch self {
        case .reel: "unify"
        case .composite: "composite"
        case .mediaEdit, .stream: nil
        }
    }

    /// Record subtab a new project opens on, when it has a Record tab.
    public var defaultRecordSection: RecordSection? {
        switch self {
        case .composite: .capture
        case .stream: .stream
        case .mediaEdit, .reel: nil
        }
    }

    /// Whether this kind shows the Export rail tab. Live Stream presents On Air instead (Plan 103).
    public var supportsExportTab: Bool { self != .stream }

    /// Whether this kind offers Clip Sequences (Photo & Video and Reel).
    public var supportsClipSequences: Bool { self == .mediaEdit || self == .reel }
}
