import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify
import LuttyProject

enum Page: String, CaseIterable {
    case media = "Media"
    case looks = "Styles"
    case touchUp = "TouchUp"
    case picture = "Picture"
    case video = "Video"
    case videoEffects = "Video Effects"
    case audio = "Audio"
    case text = "Text"
    case export = "Export"
    /// Record: capture camera, microphone and screen (Capture) or present live (Stream).
    case record = "Record"
    /// Compose: build a Unify storyboard reel or arrange multi-source Composite scenes.
    /// Raw value and `automationName` stay `"Unify"` / `"unify"` for CLI, Automation, and test compatibility.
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
        case .looks, .touchUp, .picture: .looks
        case .video, .videoEffects, .audio: .video
        case .automation: .batch
        case .updates: .help
        default: self
        }
    }

    var sectionPages: [Page] {
        switch railPage {
        case .looks: [.looks, .touchUp, .picture]
        case .video: [.video, .videoEffects, .audio]
        case .batch: [.batch, .automation]
        case .help: [.help, .updates]
        default: []
        }
    }

    /// Short caption drawn permanently beneath the rail icon (`IDEAS #2`).
    /// Keeps `rawValue` and `automationName` unchanged for CLI, Automation, and tests.
    var railLabel: String {
        switch self {
        case .looks: "Styles"
        case .picture: "Frame"
        case .video: "Video"
        case .videoEffects: "Effects"
        case .unify: "Compose"
        case .generation: "Cloud AI"
        default: rawValue
        }
    }

    /// Adaptive rail caption for the active project's `ProjectTabPolicy` (Plan 102 decision D-7, HCI-A3).
    /// Returns `"Stream"` in Stream-only projects for `.record`, `"Reel"` in `.reel` projects and
    /// `"Composite"` in `.composite` projects for `.unify`, and `"Workflows"` when `.batch` is hidden
    /// while `.workflows` is enabled; otherwise `railLabel`.
    func railLabel(for policy: ProjectTabPolicy) -> String {
        switch self {
        case .record:
            policy.recordRailLabel
        case .unify:
            policy.composeRailLabel
        case .batch where !policy.isVisible(.batch) && policy.isVisible(.workflows):
            Page.automation.rawValue
        default:
            railLabel
        }
    }

    var sectionTitle: String {
        switch self {
        case .looks: "Look"
        case .touchUp: "TouchUp"
        case .picture: "Frame"
        case .video: "Edit"
        case .videoEffects: "Effects"
        case .generation: "Cloud AI"
        default: rawValue
        }
    }

    /// What VoiceOver reads for the title word. The short words say what they open.
    var accessibilityTitle: String {
        switch self {
        case .looks: "Look, styles, masks and colour adjustments"
        case .touchUp: "TouchUp, retouch and depth effects"
        case .picture: "Frame, crop, perspective and lens correction"
        case .video: "Edit, cuts, speed, transitions and moments"
        case .videoEffects: "Effects, clip motion, video FX, stabilisation and frame processing"
        case .audio: "Audio, loudness, clean-up and stereo equaliser"
        case .generation: "Cloud AI, generate or Cloud Edit media via OpenRouter"
        case .automation: "Workflows, record and run saved workflows"
        case .updates: "Updates, what is new in each release"
        default: rawValue
        }
    }

    var icon: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .looks: "camera.filters"
        case .touchUp: "bandage"
        case .picture: "crop"
        case .video: "film"
        case .videoEffects: "wand.and.stars"
        case .audio: "waveform"
        case .text: "textformat"
        case .export: "square.and.arrow.up"
        case .record: "record.circle"
        case .unify: "film.stack"
        case .batch: "square.stack"
        case .generation: "cloud"
        case .automation: "flowchart"
        case .settings: "gearshape"
        case .help: "questionmark.circle"
        case .updates: "list.bullet.rectangle"
        }
    }

    /// Adaptive rail SF Symbol for the active project's `ProjectTabPolicy` (HCI-A3).
    func railIcon(for policy: ProjectTabPolicy) -> String {
        switch self {
        case .record where policy.isVisible(.recordStream) && !policy.isVisible(.recordCapture):
            "antenna.radiowaves.left.and.right"
        case .unify where policy.isVisible(.composite) && !policy.isVisible(.unify):
            "rectangle.split.2x1"
        case .batch where policy.isVisible(.workflows) && !policy.isVisible(.batch):
            "flowchart"
        default:
            self.icon
        }
    }

    /// Palette colour matching this tab's masthead artwork SVG (`IDEAS #2`).
    @MainActor
    var railAccentColor: Color {
        LuttyTheme.railAccent(for: self)
    }

    var detail: String {
        switch self {
        case .media: "Browse, filter, and cull photos and videos in the current folder."
        case .looks: "Import, browse, and apply styles, local masks, and colour adjustments to the current file."
        case .touchUp: "Retouch blemishes, clone and repair pixels, and add on-device lens blur or atmospheric depth effects."
        case .picture: "Crop, straighten, and correct perspective and lens distortion on the current file."
        case .video: "Cut, retime, add transitions and freeze frames, detect shots, and review moments on the current video."
        case .videoEffects: "Animate clip motion, add creative video FX spans, stabilise camera motion, and configure frame processing."
        case .audio: "Adjust stereo equaliser, levels, loudness normalisation, and voice clean-up on the current clip."
        case .text: "Add and style titles, captions, and watermarks on the current file."
        case .export: "Choose an output preset, framing, and destination to export the current file."
        case .record: "Capture camera, microphone, and screen recordings, or present live on Stream."
        case .unify: "Combine photos and videos into a Reel or arrange multi-source Composite scenes."
        case .batch: "Apply edits to the selected files and export them together with one preset."
        case .generation: "Generate or Cloud Edit images and videos with optional paid OpenRouter models after upfront cost approval."
        case .automation: "Record edits on one file as a workflow, save it, and run it on other files, the selection, "
            + "or the Reel."
        case .settings: "Configure interface, editing tools, on-device models, Cloud AI, privacy, and keyboard shortcuts."
        case .help: "Learn Lutty with step-by-step guided tutorials on bundled media."
        case .updates: "See what is new in each Lutty release."
        }
    }

    /// Title Case line 1 of the rail tooltip (`UX-017`, O-18): names grouped header-switch destinations up front.
    var railTooltipTitle: String {
        switch self {
        case .media: "Media & Cull"
        case .looks: "Styles (Look, TouchUp & Frame)"
        case .video: "Video (Edit, Effects & Audio)"
        case .record: "Record (Capture & Stream)"
        case .unify: "Compose (Reel & Composite)"
        case .batch: "Batch & Workflows"
        case .generation: "Cloud AI (OpenRouter)"
        case .help: "Help & Updates"
        default: rawValue
        }
    }

    /// Adaptive line 1 of the rail tooltip reflecting only the subtabs visible under `policy` (Plan 102 §3).
    func railTooltipTitle(for policy: ProjectTabPolicy) -> String {
        switch self {
        case .media:
            let names = policy.visibleSubtabs(forRailPage: "media").map(\.displayTitle)
            switch names.count {
            case 0: return "Media"
            case 1: return names[0]
            case 2: return "\(names[0]) & \(names[1])"
            default: return names.dropLast().joined(separator: ", ") + " & " + names[names.count - 1]
            }
        case .looks:
            let hasStyles = policy.isVisible(.styles)
            let hasPicture = policy.isVisible(.picture)
            if hasStyles && hasPicture { return "Styles (Look, TouchUp & Frame)" }
            if hasStyles { return "Styles (Look)" }
            if hasPicture { return "Styles (TouchUp & Frame)" }
            return railTooltipTitle
        case .video:
            let names: [String] = [
                policy.isVisible(.video) ? "Edit" : nil,
                policy.isVisible(.videoEffects) ? "Effects" : nil,
                policy.isVisible(.audio) ? "Audio" : nil,
            ].compactMap { $0 }
            switch names.count {
            case 0: return "Video"
            case 1: return "Video (\(names[0]))"
            case 2: return "Video (\(names[0]) & \(names[1]))"
            default: return "Video (Edit, Effects & Audio)"
            }
        case .record:
            let hasCapture = policy.isVisible(.recordCapture)
            let hasStream = policy.isVisible(.recordStream)
            if hasCapture && hasStream { return "Record (Capture & Stream)" }
            if hasCapture { return "Record (Capture)" }
            if hasStream { return "Stream" }
            return railTooltipTitle
        case .unify:
            let hasUnify = policy.isVisible(.unify)
            let hasComposite = policy.isVisible(.composite)
            if hasUnify && hasComposite { return "Compose (Reel & Composite)" }
            if hasUnify { return "Reel" }
            if hasComposite { return "Composite" }
            return railTooltipTitle
        case .batch:
            let hasBatch = policy.isVisible(.batch)
            let hasWorkflows = policy.isVisible(.workflows)
            if hasBatch && hasWorkflows { return "Batch & Workflows" }
            if hasBatch { return "Batch" }
            if hasWorkflows { return "Workflows" }
            return railTooltipTitle
        default:
            return railTooltipTitle
        }
    }

    /// Sentence-case body of the rail tooltip (`UX-017`, O-18): states job and scope, including header-switch pages.
    var railDetail: String {
        switch self {
        case .media:
            "Browse, filter, and cull local photos and videos in the current folder."
        case .looks:
            "Apply styles, local masks, and colour adjustments (Look), retouch and add depth effects (TouchUp), or crop and correct perspective (Frame)."
        case .video:
            "Cut, retime, and add transitions (Edit), animate motion, FX, and stabilisation (Effects), or adjust equaliser and levels (Audio)."
        case .record:
            "Capture camera, microphone, and screen recordings, or present live on Stream."
        case .unify:
            "Combine photos and videos into a Reel or arrange multi-source Composite scenes."
        case .batch:
            "Apply edits to the selected files and export them, or switch to Workflows to record and run saved steps."
        case .generation:
            "Generate or Cloud Edit images and videos with optional paid OpenRouter models. Nothing is sent until enabled and approved."
        case .help:
            "Learn Lutty with step-by-step tutorials, or switch to Updates to see what is new in each release."
        default: detail
        }
    }

    /// Adaptive sentence-case body of the rail tooltip reflecting only the subtabs visible under `policy`.
    func railDetail(for policy: ProjectTabPolicy) -> String {
        switch self {
        case .media:
            if policy.isVisible(.cull) {
                return "Browse, filter, and cull local photos and videos in this project."
            }
            return "Browse and organise local backgrounds, slides, overlays, and takes in this project."
        case .looks:
            let hasStyles = policy.isVisible(.styles)
            let hasPicture = policy.isVisible(.picture)
            if hasStyles && hasPicture { return railDetail }
            if hasStyles { return "Apply styles, local masks, and colour adjustments (Look)." }
            if hasPicture { return "Retouch and add depth effects (TouchUp), or crop and correct perspective (Frame)." }
            return railDetail
        case .video:
            let hasEdit = policy.isVisible(.video)
            let hasEffects = policy.isVisible(.videoEffects)
            let hasAudio = policy.isVisible(.audio)
            if hasEdit && hasEffects && hasAudio { return railDetail }
            var clauses: [String] = []
            if hasEdit { clauses.append("cut, retime, and add transitions (Edit)") }
            if hasEffects { clauses.append("animate motion, FX, and stabilisation (Effects)") }
            if hasAudio { clauses.append("adjust equaliser and levels (Audio)") }
            guard let first = clauses.first else { return railDetail }
            let capFirst = first.prefix(1).uppercased() + first.dropFirst()
            if clauses.count == 1 { return capFirst + "." }
            return capFirst + ", or " + clauses[1] + "."
        case .record:
            let hasCapture = policy.isVisible(.recordCapture)
            let hasStream = policy.isVisible(.recordStream)
            if hasCapture && !hasStream {
                return "Capture camera, microphone, and screen recordings for this project."
            }
            if hasStream && !hasCapture {
                return "Present a live programme feed to a virtual display (On Air)."
            }
            return railDetail
        case .unify:
            let hasUnify = policy.isVisible(.unify)
            let hasComposite = policy.isVisible(.composite)
            if hasUnify && !hasComposite {
                return "Combine photos and videos into one finished Reel."
            }
            if hasComposite && !hasUnify {
                return "Arrange camera, screen, and media sources into multi-scene Composite programmes."
            }
            return railDetail
        case .batch:
            let hasBatch = policy.isVisible(.batch)
            let hasWorkflows = policy.isVisible(.workflows)
            if hasBatch && !hasWorkflows { return Page.batch.detail }
            if hasWorkflows && !hasBatch { return Page.automation.detail }
            return railDetail
        case .export:
            switch policy.kind {
            case .reel:
                return "Configure Reel format, destination, and post notes, then export one finished reel."
            case .composite:
                return "Configure video resolution, codec, destination, and post notes, then export one Composite video."
            default:
                return "Choose an output preset, framing, and destination to export your project's photos or videos."
            }
        default:
            return railDetail
        }
    }

    /// Other words the command palette finds this page by, such as the names it had before.
    var paletteKeywords: [String] {
        switch self {
        case .looks: ["styles", "look", "masks", "colour", "adjustments", "brush", "picture"]
        case .touchUp: ["touchup", "touch up", "retouch", "heal", "clone", "blemish", "depth", "blur", "bokeh", "picture", "styles"]
        case .picture: ["frame", "framing", "picture", "crop", "straighten", "rotate", "perspective", "lens", "styles"]
        case .video: ["video", "timeline", "cuts", "speed", "ramp", "freeze", "moments", "transitions", "shots", "split"]
        case .videoEffects: ["video", "effects", "fx", "motion", "keyframes", "ken burns", "stabilisation", "motion blur", "temporal denoise", "frame processing"]
        case .audio: ["audio", "sound", "equaliser", "loudness", "normalise", "voice", "video"]
        case .generation: ["cloud ai", "cloud edit", "ai", "ai generation", "generate", "openrouter", "clean up", "ai clean up"]
        case .automation: ["automation", "repeat", "workflow"]
        case .record: ["record", "capture", "stream", "camera", "screen recording"]
        case .unify: ["compose", "unify", "composite", "reel", "storyboard", "scenes"]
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
        case .touchUp: "touchup"
        case .picture: "picture"
        case .video: "video"
        case .videoEffects: "video-effects"
        case .generation: "generation"
        case .automation: "automation"
        default: rawValue.lowercased()
        }
    }

    /// Grouped destinations for the Go menu (`UX-023`, `UX-024`), in rail order with each sub-page under its tab.
    /// Keeps every `Page` case covered so the Go menu can never drift from the rail or command palette.
    static let goMenuGroups: [[Page]] = [
        // Edit
        [.media, .looks, .touchUp, .picture, .video, .videoEffects, .audio, .text],
        // Make
        [.record, .unify, .batch, .automation, .generation, .export],
        // App (⌘, / ⌘?)
        [.settings, .help, .updates],
    ]

    /// The Go menu's name for this page: a tab's rail name, or "Styles › Frame" for a page inside a tab.
    func goMenuTitle(for policy: ProjectTabPolicy) -> String {
        guard railPage != self, self != .updates else { return railLabel(for: policy) }
        return "\(railPage.railLabel(for: policy)) › \(sectionTitle)"
    }

    /// Flat ordered list of all Go menu destinations derived from `goMenuGroups`.
    static let goMenuDestinations: [Page] = goMenuGroups.flatMap { $0 }

    var shortcut: ShortcutAction? {
        switch self {
        case .media: .mediaTab
        case .looks: .stylesTab
        case .touchUp: nil
        case .picture: .pictureTab
        case .video: .videoTab
        case .videoEffects: nil
        case .audio: .audioTab
        case .text: .textTab
        case .export: .exportTab
        case .record: .recordTab
        case .unify: .unifyTab
        case .batch: .batchTab
        case .generation: .generationTab
        // Legacy `.workflowsTab` alias also resolves to this page for saved Scheme 1 shortcut profiles.
        case .automation: .automationTab
        case .settings: .settingsTab
        case .help: .helpTab
        case .updates: .updatesTab
        }
    }
}

extension LuttyTheme {
    /// Per-tab accents (`DESIGN-GUIDE.md §2.3`, `Plan 131`): luminous neon hues in Neon mode, calm pastels otherwise.
    static func railAccent(for page: Page) -> Color {
        if isNeon {
            switch page {
            case .media: rgb(0x35D6FF)       // Neon Cyan
            case .looks: looksRailAccent     // Electric Violet
            case .touchUp: looksRailAccent   // Electric Violet (Styles family)
            case .picture: looksRailAccent   // Electric Violet (Styles family)
            case .video: rgb(0xFF784F)       // Vibrant Coral-Tangerine
            case .videoEffects: rgb(0xFF784F)
            case .audio: rgb(0xFF784F)       // Vibrant Coral-Tangerine (Video family)
            case .text: rgb(0xFFD25A)        // Luminous Gold
            case .record: rgb(0xFF5484)      // Neon Rose
            case .unify: rgb(0x6B9CFF)       // Electric Cobalt
            case .batch: rgb(0x42E68A)       // Emerald Green
            case .export: rgb(0xFFA142)      // Solar Amber
            case .settings: rgb(0xB8C2CC)    // Cool Silver
            case .help: rgb(0x6BB6FF)        // Electric Sky
            case .generation: rgb(0xFF4C5B)  // Crimson Red
            case .automation: rgb(0x42E68A)  // Emerald Green (Batch family)
            case .updates: rgb(0x6BB6FF)
            }
        } else {
            switch page {
            case .media: rgb(0x82ABC5)      // TabMedia.svg cerulean
            case .looks: looksRailAccent    // TabStyles.svg lavender
            case .touchUp: looksRailAccent  // TabStyles.svg lavender (Styles family)
            case .picture: looksRailAccent  // TabStyles.svg lavender (Styles family)
            case .video: rgb(0xD4826A)      // Warm Coral-Tangerine
            case .videoEffects: rgb(0xD4826A)
            case .audio: rgb(0xD4826A)      // Warm Coral-Tangerine (Video family)
            case .text: rgb(0xAF9D7F)       // TabText.svg warm parchment
            case .record: rgb(0xD98282)     // Record muted coral-rose
            case .unify: rgb(0x7FA1C3)      // TabUnify.svg steel blue
            case .batch: rgb(0x72BA8C)      // Emerald Green
            case .export: rgb(0xC19D78)     // TabExport.svg warm amber
            case .settings: rgb(0x9CA4AE)   // Cool Silver/Grey
            case .help: rgb(0x8CA9DB)       // TabHelp.svg cornflower blue
            case .generation: rgb(0xD96C72) // Crimson Red
            case .automation: rgb(0x72BA8C) // Emerald Green (Batch family)
            case .updates: rgb(0x8CA9DB)    // TabHelp.svg cornflower blue
            }
        }
    }
}
