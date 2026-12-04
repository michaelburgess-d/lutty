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
    case unify = "Unify"
    case batch = "Batch"
    case generation = "AI Generation"
    case automation = "Automation"
    case workflows = "Workflows"
    case settings = "Settings"
    case help = "Help"

    var railPage: Page {
        switch self {
        case .generation: .media
        case .workflows, .automation: .batch
        default: self
        }
    }

    var sectionPages: [Page] {
        switch railPage {
        case .media: [.media, .generation]
        case .batch: [.batch, .workflows, .automation]
        default: []
        }
    }

    var sectionTitle: String {
        switch self {
        case .generation: "AI"
        case .automation: "Repeat"
        default: rawValue
        }
    }

    /// What VoiceOver reads for the title word. The short words say what they open.
    var accessibilityTitle: String {
        switch self {
        case .generation: "AI, generate media"
        case .workflows: "Workflows, saved workflows"
        case .automation: "Repeat, automation"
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
        case .unify: "film.stack"
        case .batch: "square.stack"
        case .generation: "sparkles.rectangle.stack"
        case .automation: "flowchart"
        case .workflows: "folder"
        case .settings: "gearshape"
        case .help: "questionmark.circle"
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
        case .unify: "Turn many photos and videos into one finished video with a chosen style."
        case .batch: "Choose many files and export them all with one preset."
        case .generation: "Generate images, videos, and vector artwork with OpenRouter."
        case .automation: "Automation. Record edits and build a workflow to repeat on other files."
        case .workflows: "Browse saved workflows and send one to Batch."
        case .settings: "Configure keyboard shortcuts, tooltips and appearance."
        case .help: "Learn Lutty with step-by-step tutorials."
        }
    }

    /// The hint on the rail icon. A rail tab that holds other pages lists them, so they can be found from the rail.
    var railDetail: String {
        switch self {
        case .batch:
            "Export many files with one preset. Also here, from the title: Workflows (saved workflows) and "
                + "Repeat (automation)."
        default: detail
        }
    }

    /// Whether this tab shows the shared preview stage, its own working surface or a full page.
    var surface: WorkspaceSurface { WorkspaceSurface(page: automationName) ?? .page }

    var automationName: String {
        switch self {
        case .looks: "looks"
        case .generation: "generation"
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
        case .unify: .unifyTab
        case .batch: .batchTab
        case .generation: .generationTab
        case .automation: .automationTab
        case .workflows: .workflowsTab
        case .settings: .settingsTab
        case .help: nil
        }
    }
}
