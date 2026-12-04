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
        case .batch, .workflows, .automation, .unify: .export
        default: self
        }
    }

    var sectionPages: [Page] {
        switch railPage {
        case .media: [.media, .generation]
        case .export: [.export, .batch, .workflows, .automation, .unify]
        default: []
        }
    }

    var sectionTitle: String {
        switch self {
        case .generation: "AI"
        case .batch: "Apply"
        case .workflows: "Remember"
        case .automation: "Repeat"
        default: rawValue
        }
    }

    /// What VoiceOver reads for the title word. The short words say what they open.
    var accessibilityTitle: String {
        switch self {
        case .generation: "AI, generate media"
        case .batch: "Apply, batch selection and export"
        case .workflows: "Remember, saved workflows"
        case .automation: "Repeat, automation"
        case .unify: "Unify, reel"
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
        case .unify: "Unify reel. Turn many photos and videos into one finished video with a chosen style."
        case .batch: "Batch selection and export. Choose many files and export them all with one preset."
        case .generation: "Generate images, videos, and vector artwork with OpenRouter."
        case .automation: "Automation. Record edits and build a workflow to repeat on other files."
        case .workflows: "Saved workflows. Browse them and send one to Apply."
        case .settings: "Configure keyboard shortcuts, tooltips and appearance."
        case .help: "Learn Lutty with step-by-step tutorials."
        }
    }

    /// The hint on the rail icon. A rail tab that holds other pages lists them, so they can be found from the rail.
    var railDetail: String {
        switch self {
        case .export:
            "Export the current file. Also here: Apply (batch selection and export), Remember (saved workflows), "
                + "Repeat (automation) and Unify (reel)."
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
