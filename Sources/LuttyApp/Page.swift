import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
    case media = "Media"
    case looks = "Styles"
    case picture = "Picture"
    case audio = "Audio"
    case text = "Text"
    case export = "Export"
    /// Record: capture camera, microphone and screen (Capture), arrange them (Composite) and present live (Stream).
    case record = "Record"
    case unify = "Unify"
    case batch = "Batch"
    case generation = "AI Generation"
    /// Workflows: record, edit, save and run saved workflows. Its automation and CLI name stays `automation`.
    case automation = "Workflows"
    case settings = "Settings"
    case help = "Help"
    case updates = "Updates"

    var railPage: Page {
        switch self {
        case .generation: .media
        case .automation: .batch
        case .updates: .help
        default: self
        }
    }

    var sectionPages: [Page] {
        switch railPage {
        case .media: [.media, .generation]
        case .batch: [.batch, .automation]
        case .help: [.help, .updates]
        default: []
        }
    }

    var sectionTitle: String {
        switch self {
        case .generation: "AI"
        default: rawValue
        }
    }

    /// What VoiceOver reads for the title word. The short words say what they open.
    var accessibilityTitle: String {
        switch self {
        case .generation: "AI, generate media"
        case .automation: "Workflows, record and run saved workflows"
        case .updates: "Updates, what is new in each release"
        default: rawValue
        }
    }

    var icon: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .looks: "camera.filters"
        case .picture: "crop"
        case .audio: "waveform"
        case .text: "textformat"
        case .export: "square.and.arrow.up"
        case .record: "record.circle"
        case .unify: "film.stack"
        case .batch: "square.stack"
        case .generation: "sparkles.rectangle.stack"
        case .automation: "flowchart"
        case .settings: "gearshape"
        case .help: "questionmark.circle"
        case .updates: "list.bullet.rectangle"
        }
    }

    var detail: String {
        switch self {
        case .media: "Browse photos and videos, or open AI to generate media."
        case .looks: "Import, browse, and apply styles and color transforms."
        case .picture: "Crop the selected picture or clip and adjust the viewer zoom."
        case .audio: "Adjust stereo EQ, levels, loudness and voice cleanup."
        case .text: "Add titles, text overlays, and watermarks."
        case .export: "Choose an output preset, framing, and destination for the current file."
        case .record: "Record your camera, microphone and screen as separate, synced files for a talk or demo."
        case .unify: "Turn many photos and videos into one finished video with a chosen style."
        case .batch: "Apply edits to the selected files, then export them all with one preset."
        case .generation: "Generate and clean up images and videos with OpenRouter."
        case .automation: "Record edits on one file as a workflow, save it, and run it on other files, the selection "
            + "or the Unify reel."
        case .settings: "Configure shortcuts, the interface, editing tools and AI models."
        case .help: "Learn Lutty with step-by-step tutorials."
        case .updates: "See what is new in each Lutty release."
        }
    }

    /// The hint on the rail icon. A rail tab that holds other pages lists them, so they can be found from the rail.
    var railDetail: String {
        switch self {
        case .batch:
            "Apply edits to the selected files and export them. Also here, from the title: Workflows (record and "
                + "run saved workflows)."
        case .help:
            "Learn Lutty with step-by-step tutorials. Also here, from the title: Updates (what is new in each release)."
        default: detail
        }
    }

    /// Other words the command palette finds this page by, such as the names it had before.
    var paletteKeywords: [String] {
        switch self {
        case .automation: ["automation", "repeat", "workflow"]
        case .record: ["record", "capture", "composite", "stream", "camera", "screen recording"]
        case .help: ["tutorials", "guide", "learn"]
        case .updates: ["changelog", "release notes", "what's new", "releases", "version", "history"]
        default: []
        }
    }

    /// Whether this tab shows the preview stage or Unify's storyboard.
    var surface: WorkspaceSurface { WorkspaceSurface.resolved(page: automationName) }

    var automationName: String {
        switch self {
        case .looks: "looks"
        case .generation: "generation"
        case .automation: "automation"
        default: rawValue.lowercased()
        }
    }

    var shortcut: ShortcutAction? {
        switch self {
        case .media: .mediaTab
        case .looks: .stylesTab
        case .picture: .pictureTab
        case .audio: .audioTab
        case .text: .textTab
        case .export: .exportTab
        case .record: .recordTab
        case .unify: .unifyTab
        case .batch: .batchTab
        case .generation: .generationTab
        // ⌘9 (Go to Workflows, Alternate) opens this page too; both actions are kept so saved profiles resolve.
        case .automation: .automationTab
        case .settings: .settingsTab
        case .help: nil
        case .updates: nil
        }
    }
}
