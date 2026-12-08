import Foundation

public enum TutorialGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case startHere = "start-here"
    case photos = "photos"
    case video = "video"
    case fixPart = "fix-part"
    case manyFiles = "many-files"
    case automate = "automate"

    public var id: Self { self }

    public var title: String {
        switch self {
        case .startHere: "Start Here"
        case .photos: "Photos"
        case .video: "Video"
        case .fixPart: "Fix Part of a Picture"
        case .manyFiles: "Many Files"
        case .automate: "Automate"
        }
    }

    public static func matching(_ query: String) -> TutorialGroup? {
        let normalized = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: "-")
        guard !normalized.isEmpty else { return nil }
        if let direct = Self(rawValue: normalized) {
            return direct
        }
        for group in Self.allCases {
            let normalizedTitle = group.title
                .lowercased()
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: "-")
            if normalizedTitle == normalized {
                return group
            }
        }
        switch normalized {
        case "start", "basics", "getting-started":
            return .startHere
        case "photo", "stills", "still":
            return .photos
        case "videos", "clips", "clip":
            return .video
        case "fix-part-of-a-picture", "fix", "local", "masks", "depth", "masks-and-depth":
            return .fixPart
        case "many", "batch", "bulk", "cull", "reels":
            return .manyFiles
        case "automation", "workflows", "workflow":
            return .automate
        default:
            return nil
        }
    }
}

public struct TutorialCheckProblem: Equatable, Codable, Sendable {
    public let guide: String
    public let step: Int?
    public let message: String

    public init(guide: String, step: Int? = nil, message: String) {
        self.guide = guide
        self.step = step
        self.message = message
    }
}

public struct TutorialVerificationResult: Equatable, Codable, Sendable {
    public let guide: String
    public let completedSteps: Int
    public let skippedSteps: Int
    public let totalSteps: Int
    public let ignoredEvents: Int
    public let complete: Bool
    public let nextStepIndex: Int?

    public init(
        guide: String,
        completedSteps: Int,
        skippedSteps: Int,
        totalSteps: Int,
        ignoredEvents: Int,
        complete: Bool,
        nextStepIndex: Int?
    ) {
        self.guide = guide
        self.completedSteps = completedSteps
        self.skippedSteps = skippedSteps
        self.totalSteps = totalSteps
        self.ignoredEvents = ignoredEvents
        self.complete = complete
        self.nextStepIndex = nextStepIndex
    }
}

public enum TutorialExampleKind: String, Sendable {
    case video, photo

    public func preferred(in examples: [URL]) -> URL? {
        let name = self == .video ? "Lavender-Rec709" : "Sony-RX100V-Flower"
        return examples.first { $0.deletingPathExtension().lastPathComponent == name }
            ?? examples.first { self == .video ? GradeEngine.isVideo($0) : GradeEngine.isStill($0) }
    }
}

public struct TutorialAction: Hashable, Sendable {
    /// What the user did. The raw value is the action's CLI id; `value` qualifies it, such as `tab:media`.
    public enum Kind: String, CaseIterable, Sendable {
        case tab, example, play, scrub, split, style, crop, preset, export
        case applyCrop = "apply-crop"
        case exportScope = "export-scope"
        /// The shared selection holds at least `value` of the step's samples. The value is the required count.
        case select
        /// Batch's Apply picker is set to the `BatchApplyKind` raw value in `value`.
        case applyKind = "apply-kind"
        /// A Batch Apply on the tutorial's samples has committed.
        case apply
        /// Batch's Export preset is set to the `ExportTarget` raw value in `value`.
        case batchPreset = "batch-preset"
        /// Batch's Export N queued jobs. The tutorial completes when all of them finish.
        case batchExport = "batch-export"
        /// The Unify reel holds at least `value` of the step's samples. The value is the required count.
        case reelAdd = "reel-add"
        /// The Unify style is set to the `UnifyStyle` raw value in `value`.
        case reelStyle = "reel-style"
        /// Play Draft or Render and Play Draft started.
        case reelDraft = "reel-draft"
        /// Export Video… started a reel export. The tutorial completes when it finishes.
        case reelExport = "reel-export"
        /// Workflow recording started on the tutorial's source.
        case record
        /// Workflow recording paused, from the Workflows page, the badge or Lutty Tools.
        case pause
        /// The workflow draft was saved.
        case saveWorkflow = "save-workflow"
        /// Apply on the Selection committed. The tutorial completes with no output file.
        case runWorkflow = "run-workflow"
        /// A Cull mode action qualified by `value` (`enter`, `select-picks`).
        case cull
        /// A media mark applied in a tutorial, qualified by the `MediaMark` raw value in `value` (`pick`).
        case mark
        /// Styles' Match to… opened the Shot Match reference picker.
        case openMatchPicker = "open-match-picker"
        /// A Shot Match reference was chosen, from the picker or the media selector's menu, and the match started.
        case selectMatchReference = "select-match-reference"
        /// A Match Layer Strength drag ended.
        case adjustMatchStrength = "adjust-match-strength"
        /// Video stabilisation was enabled and solved for the current clip.
        case stabilise = "stabilise"
        /// Committed a segment speed change (e.g. `0.5x`).
        case speed
        /// Inserted a freeze frame at the playhead.
        case freeze
        /// Added a new style layer in Styles (`UX-218`).
        case addStyleLayer = "add-style-layer"
        /// Selected the on-device Subject mask on the active style layer (`UX-218`).
        case maskSubject = "mask-subject"
        /// Toggled Mask Overlay to preview masked pixels (`UX-218`).
        case maskOverlay = "mask-overlay"
        /// Duplicated a style layer with its mask inverted (`UX-218`).
        case duplicateInvertedMask = "duplicate-inverted-mask"
        /// Picked a focus point in Picture › Depth Effects (`UX-218`).
        case depthPickFocus = "depth-pick-focus"
        /// Raised Depth Blur in Picture › Depth Effects (`UX-218`).
        case depthBlur = "depth-blur"
        /// Raised Atmospheric Haze in Picture › Depth Effects (`UX-218`).
        case depthHaze = "depth-haze"
        /// Chose Object mask or ran Find Objects on the active style layer (Plan 15).
        case maskObjects = "mask-objects"
        /// Bound a detected object from the viewer box or Objects strip on the active style layer (Plan 15).
        case maskObjectSelect = "mask-object-select"
        /// Seeded or refined an object mask with the Sticky Object brush (Plan 15).
        case maskSticky = "mask-sticky"
        /// Raised Motion Blur in Styles › Motion (`Plans/40-frame-processing-NEXT.md`).
        case motionBlur = "motion-blur"
        /// Launched the 2-second Frame FX preview loop (`Plans/40-frame-processing-NEXT.md`).
        case previewFrameFX = "preview-frame-fx"
        /// Enabled Enhance Resolution in Export › Frame Processing (`Plans/40-frame-processing-NEXT.md`).
        case enhanceResolution = "enhance-resolution"
    }

    public let kind: Kind
    public let value: String?
    public var id: String { value.map { kind.rawValue + ":" + $0 } ?? kind.rawValue }

    public init(_ kind: Kind, _ value: String? = nil) {
        self.kind = kind
        self.value = value
    }
}

public struct TutorialStep: Sendable {
    public let action: TutorialAction
    public let requiredPage: String?
    /// Base names of the bundled examples this step highlights and counts, such as `Lavender-Rec709`. Empty when the
    /// step names none; later steps then act on the samples of the most recent step that did.
    public let samples: [String]
    public let title: String
    public let detail: String

    init(_ action: TutorialAction, on page: String? = nil, samples: [String] = [], _ title: String, _ detail: String) {
        self.action = action
        requiredPage = page
        self.samples = samples
        self.title = title
        self.detail = detail
    }
}

public enum TutorialGuide: String, CaseIterable, Identifiable, Sendable {
    case video, photo, batch, workflows, unify, cull
    case shotMatch = "shot-match"
    case stabilise
    case speed
    case smartMasks = "smart-masks"
    case depth = "depth"
    case objectTracking
    case frameFX = "frame-fx"

    public var id: Self { self }

    /// Token accepted by `verify(events:)` and `lutty-cli tutorial verify` to advance a skipped step (`UX-128`).
    public static let skippedEventToken = "skipped"

    /// Known automation page names validated by `checkIntegrity(guides:)`.
    public static let knownPageNames: Set<String> = [
        "media", "looks", "picture", "audio", "text", "export",
        "unify", "batch", "generation", "automation", "record",
        "help", "updates", "settings",
    ]

    /// Known Batch Apply kinds (`BatchApplyKind.rawValue`) validated by `checkIntegrity(guides:)`.
    public static let knownApplyKinds: Set<String> = [
        "Enhance", "Copied Edits", "Recipe", "Match",
    ]

    /// Known Unify style identifiers (`UnifyStyle.rawValue`) validated by `checkIntegrity(guides:)`.
    public static let knownUnifyStyles: Set<String> = [
        "slideshow", "screensaver", "day-vibe", "night-vibe", "party-vibe",
        "cinematic", "memories", "noir", "highlights", "before-after", "beat-sync",
    ]

    /// Known bundled example base names validated by `checkIntegrity(guides:)`.
    public static let knownBundledSamples: Set<String> = [
        "Lavender-Rec709",
        "Lavender-SLog3-Cine-Derived",
        "Lavender-Stereo-Demo",
        "Pacific-Arena-Cove-Stereo",
        "Sony-RX100V-Flower",
        "SLog3-Cine-MovingChart",
    ]

    /// Accessibility identifiers for the pinned Media header import actions (`UX-034`).
    public static let openFolderTargetID = "lutty.media.header.openFolder"
    public static let addFilesTargetID = "lutty.media.header.addFiles"

    public var title: String {
        switch self {
        case .video: "Edit a Video"
        case .photo: "Style a Photo"
        case .batch: "Edit Many at Once"
        case .workflows: "Record a Workflow"
        case .unify: "Make a Reel"
        case .cull: "Cull a Shoot"
        case .shotMatch: "Match Two Shots"
        case .stabilise: "Stabilise Handheld Video"
        case .speed: "Slow Motion & Freeze Frames"
        case .smartMasks: "Mask a Subject"
        case .depth: "Depth Blur & Haze"
        case .objectTracking: "Follow an Object"
        case .frameFX: "Smooth & Enhance Video"
        }
    }

    /// The SF Symbol for the guide's tile in Help. Batch, Workflows and Unify use their rail icons.
    public var symbol: String {
        switch self {
        case .video: "film.stack"
        case .photo: "photo.on.rectangle.angled"
        case .batch: "square.stack"
        case .workflows: "flowchart"
        case .unify: "film.stack"
        case .cull: "checkmark.rectangle.stack"
        case .shotMatch: "rectangle.split.2x1"
        case .stabilise: "gyroscope"
        case .speed: "gauge.with.needle"
        case .smartMasks: "person.crop.rectangle.badge.plus"
        case .depth: "camera.aperture"
        case .objectTracking: "scope"
        case .frameFX: "sparkles.tv"
        }
    }

    public var subtitle: String {
        switch self {
        case .video: "Cut, colour, crop, and export"
        case .photo: "Work from a camera RAW"
        case .batch: "Batch select, apply and export together"
        case .workflows: "Record steps into a workflow and run on many"
        case .unify: "Turn several files into one video"
        case .cull: "Review, group bursts and pick the best"
        case .shotMatch: "Align colour and exposure to a reference"
        case .stabilise: "Smooth handheld shake on-device"
        case .speed: "Change clip speed and hold a frame"
        case .smartMasks: "Isolate a subject from its background"
        case .depth: "Pick focus and add lens blur and haze"
        case .objectTracking: "Detect, bind, and follow one object"
        case .frameFX: "Add motion blur, preview 2 s, and upscale to 4K"
        }
    }

    public var group: TutorialGroup {
        switch self {
        case .video, .photo: .startHere
        case .shotMatch: .photos
        case .stabilise, .speed, .frameFX: .video
        case .smartMasks, .depth, .objectTracking: .fixPart
        case .cull, .batch, .unify: .manyFiles
        case .workflows: .automate
        }
    }

    public var estimatedMinutes: Int {
        steps.count >= 12 ? 3 : 2
    }

    public var durationAndStepLabel: String {
        "~\(estimatedMinutes) min · \(steps.count) \(steps.count == 1 ? "step" : "steps")"
    }

    public var nextSuggested: TutorialGuide? {
        switch self {
        case .video: .photo
        case .photo: .smartMasks
        case .smartMasks: .depth
        case .depth: .objectTracking
        case .objectTracking: .shotMatch
        case .shotMatch: .stabilise
        case .stabilise: .speed
        case .speed: .frameFX
        case .frameFX: .cull
        case .cull: .batch
        case .batch: .unify
        case .unify: .workflows
        case .workflows: nil
        }
    }

    public var recap: String {
        switch self {
        case .video: "You opened a sample clip, found a frame with the playhead, split the timeline, added a creative style, applied a square crop, and exported a compact copy."
        case .photo: "You opened a Sony RAW, applied a creative style and a square crop, and exported a copy using the photo preset."
        case .batch: "You selected two samples, enhanced both with one Apply, and exported them together with a compact preset. Next, choose Copied Edits or Recipe under Apply to spread one file’s edits across a whole shoot."
        case .workflows: "You recorded the Warm style as a step on one clip in a Tutorial Workflow draft, saved the workflow, and applied it to two more clips at once. Next, switch to Graph view to branch by media properties, or add steps with Record Steps After Step."
        case .unify: "You added a photo and two clips to a reel, gave it the Memories Template, played a draft, and exported one MP4. Next, try another Template, reorder the shots in the reel, or add a soundtrack."
        case .cull: "You opened Media, switched to Cull mode, marked a Pick, and sent your picks to Batch. Next, try Auto-Pick Best in Groups, press X to reject, or click Export Picks."
        case .shotMatch: "You matched a clip’s exposure and colour to a photo, compared them side by side, and eased the match with Strength. The Match Layer stays editable: Recompute, Remove or Undo it at any time, or right-click files in the media selector to match many at once."
        case .stabilise: "You analysed a handheld clip on-device, smoothed camera shake without black borders, and exported a steady copy. Next, try Tripod mode to lock a static shot, or trim shaky intros on the timeline to lower the zoom immediately."
        case .speed: "You split a clip into shots, slowed a shot to half speed with pitch preserved, inserted a freeze frame, and exported the retimed video. Next, expand Speed Ramp in the Speed popover or conform 120 fps clips 1:1."
        case .smartMasks: "You loaded the Sony RAW sample, added a style layer, isolated the subject on-device, inspected the matte with Mask Overlay, duplicated the layer with an inverted mask for the background, and exported your photo. Next, try Person or Brush masks or refine Feather and Expand."
        case .depth: "You loaded the Sony RAW sample, picked focus on the flower with on-device depth estimation, raised Depth Blur, added Atmospheric Haze, and exported your photo. Next, try another aperture shape or press D to preview the depth map."
        case .objectTracking: "You loaded the Sony RAW sample, added a style layer, ran Find Objects on-device, bound the layer to the flower, tried the Sticky Object brush, duplicated the layer with an inverted mask for the background, and exported your photo. On video clips with a moving subject, click Track Segment to follow the bound object until the next cut and use Correct Here… if the track drifts or reappears after an occlusion."
        case .frameFX: "You opened a video sample, added on-device motion blur, previewed a 2-second loop, chose YouTube 4K with Enhance Resolution, and exported an upscaled copy. Next, try Temporal Noise Reduction under Detail or Smooth (Optical Flow) frame-rate conversion."
        }
    }

    public var steps: [TutorialStep] {
        switch self {
        case .video: Self.videoSteps
        case .photo: Self.photoSteps
        case .batch: Self.batchSteps
        case .workflows: Self.workflowSteps
        case .unify: Self.unifySteps
        case .cull: Self.cullSteps
        case .shotMatch: Self.shotMatchSteps
        case .stabilise: Self.stabiliseSteps
        case .speed: Self.speedSteps
        case .smartMasks: Self.smartMasksSteps
        case .depth: Self.depthSteps
        case .objectTracking: Self.objectTrackingSteps
        case .frameFX: Self.frameFXSteps
        }
    }

    private static let videoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.play), on: "media", "Play the clip", "Press Play to see the source in motion."),
        .init(.init(.scrub), on: "media", "Find a cut point", "Click inside the playback line or drag the playhead to a point between the beginning and end."),
        .init(.init(.split), on: "media", "Split the clip", "Click the scissors to divide the timeline at the current frame. If there’s already a cut here, choose another point."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the styles."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once to give the clip warmer colours."),
        .init(.init(.tab, "picture"), "Open Picture", "Click Picture to open Edit Crop and aspect presets."),
        .init(.init(.crop, FrameCrop.square.rawValue), on: "picture", "Choose a square crop", "Click Square to set a 1:1 frame."),
        .init(.init(.applyCrop), on: "picture", "Apply the crop", "Click Apply Crop to keep the new framing."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p to prepare a smaller, shareable video."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let photoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the styles."),
        .init(.init(.style, StockLook.richContrast.rawValue), on: "looks", "Apply Rich Contrast", "Click Rich Contrast once. The preview updates as the style is applied."),
        .init(.init(.tab, "picture"), "Open Picture", "Click Picture to open Edit Crop and aspect presets."),
        .init(.init(.crop, FrameCrop.square.rawValue), on: "picture", "Choose a square crop", "Click Square to set a 1:1 frame."),
        .init(.init(.applyCrop), on: "picture", "Apply the crop", "Click Apply Crop to keep the new framing."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let batchSteps: [TutorialStep] = [
        .init(.init(.tab, "batch"), "Open Batch", "Click the Batch icon to work on several files at once."),
        .init(.init(.select, "2"), on: "batch", samples: ["Lavender-Rec709", "Pacific-Arena-Cove-Stereo"], "Select two samples", "Command-click the highlighted Lavender · Rec.709 and Pacific Ocean · Stereo, in the grid or the tray, or click their check badges. A plain click only shows a file in the preview."),
        .init(.init(.applyKind, "Enhance"), on: "batch", "Choose Enhance", "Under Apply, click Enhance. It analyses and corrects each selected file on its own."),
        .init(.init(.apply), on: "batch", "Apply to the selection", "Click Enhance 2 selected files and wait while each sample is analysed. Both are enhanced, and one Undo restores them."),
        .init(.init(.tab, "export"), on: "batch", "Open Export", "Click Export Selected at the bottom of Batch (or click Export in the sidebar) to deliver your selected files."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Under Preset, click WhatsApp 480p for compact, shareable copies."),
        .init(.init(.export), on: "export", "Export the selection", "Click Export to render both selected samples with their new edits. This writes separate files.")
    ]

    private static let workflowSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "automation"), "Open Workflows", "Click Workflows in the Batch | Workflows switcher. If the switcher isn’t shown, click Batch in the rail first."),
        .init(.init(.record), on: "automation", "Start recording", "Under Record Steps, click Record Steps. Each edit you make to the sample becomes a step, on any tab, inside a dedicated Tutorial Workflow draft."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles. Record Steps stays active while you change tabs."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once. The style is recorded as a step."),
        .init(.init(.pause), "Pause recording", "Click the highlighted pause button at the bottom right of the window. It shows on every tab while recording."),
        .init(.init(.tab, "automation"), "Open Workflows", "Click Workflows in the Batch | Workflows switcher to see the recorded step. If the switcher isn’t shown, click Batch in the rail first."),
        .init(.init(.saveWorkflow), on: "automation", "Save the workflow", "Under Save, click Save to keep the workflow in your library."),
        .init(.init(.select, "2"), on: "automation", samples: ["Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo"], "Select two more clips", "In the tray, command-click the highlighted Lavender · Stereo and Pacific Ocean · Stereo, or click their check badges."),
        .init(.init(.runWorkflow), on: "automation", "Apply to the selection", "Choose Selected files in Run Scope and click Apply. Both shots get the Warm style, and one Undo restores them.")
    ]

    private static let unifySteps: [TutorialStep] = [
        .init(.init(.tab, "unify"), "Open Unify", "Click Compose in the rail and open Unify to build one reel from several files."),
        .init(.init(.reelAdd, "3"), on: "unify", samples: ["Sony-RX100V-Flower", "Lavender-Rec709", "Pacific-Arena-Cove-Stereo"], "Add three samples", "In the tray, click the highlighted Sony RX100 V · RAW, Lavender · Rec.709 and Pacific Ocean · Stereo. Each click adds the shot to the end of the reel; clicking it again removes it."),
        .init(.init(.reelStyle, "memories"), on: "unify", "Choose Memories", "Under Template, click Memories for warm tones, soft vignettes and slow dissolves."),
        .init(.init(.reelDraft), on: "unify", "Play the draft", "When the reel is ready, click Play to render a half-size preview and watch your reel."),
        .init(.init(.reelExport), on: "unify", "Export the reel", "Watch the preview, then click Export Reel… and choose where to save. The tutorial finishes when the MP4 is ready.")
    ]

    private static let cullSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to view your shoot folder."),
        .init(.init(.cull, "enter"), on: "media", samples: ["Lavender-Rec709", "Lavender-SLog3-Cine-Derived", "Sony-RX100V-Flower"], "Enter Cull mode", "Click Cull in the Media header or press ⌥C to score shots and group near-duplicate bursts."),
        .init(.init(.mark, MediaMark.pick.rawValue), on: "media", "Mark a Pick", "Press P to mark your favourite shot Pick (or X to Reject). With Auto-Advance on, Cull steps to the next shot automatically."),
        .init(.init(.cull, "select-picks"), on: "media", "Send Picks to Batch", "Click Select Picks for Batch to open Batch with every picked item selected.")
    ]

    private static let shotMatchSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to see Match to… beside Auto Adjust."),
        .init(.init(.openMatchPicker), on: "looks", "Open Match to…", "Under Adjustments, click Match to… (or press ⌥M) to choose a reference frame."),
        .init(.init(.selectMatchReference), on: "looks", samples: ["Sony-RX100V-Flower"], "Choose the reference", "Under From Library, click Sony RX100 V · RAW. The clip is matched to it and the viewer shows them side by side."),
        .init(.init(.adjustMatchStrength), on: "looks", "Ease the match", "In the Shot Match card under Style Layers, drag Strength to blend the correction. Undo restores the previous value.")
    ]

    private static let stabiliseSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a handheld sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Pacific-Arena-Cove-Stereo"], "Load the handheld sample", "Click the highlighted Pacific Ocean sample (or any video clip) to open it in the viewer."),
        .init(.init(.tab, "picture"), "Open Picture", "Click Picture to access Stabilisation and crop controls."),
        .init(.init(.stabilise), on: "picture", "Enable Stabilisation", "Under Stabilisation, click Stabilise Video to analyse camera motion on-device and smooth handheld shake."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a stabilised copy."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the stabilised clip.")
    ]

    private static let speedSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.split), on: "media", "Split the clip", "Click the scissors on the timeline lane to divide the clip into shots."),
        .init(.init(.speed), on: "media", "Slow down a shot", "Click the Speed icon beside Split and choose 0.5× to slow the selected shot while preserving pitch."),
        .init(.init(.freeze), on: "media", "Insert a freeze frame", "Click the Freeze Frame snowflake icon (or press ⇧F) to hold the current frame."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save your retimed clip."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p to prepare a shareable video."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the retimed sample.")
    ]

    private static let smartMasksSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to work with style layers and smart masks."),
        .init(.init(.addStyleLayer), on: "looks", "Add a style layer", "Click Add under Style Layers and choose Add Style Layer so your subject edit stays separate from the background."),
        .init(.init(.maskSubject), on: "looks", "Choose Subject mask", "Under Mask, choose Subject. On-device segmentation runs locally to isolate the flower."),
        .init(.init(.maskOverlay), on: "looks", "Turn on Mask Overlay", "Under Mask, choose an Overlay mode (or press ⌥⇧M) to preview which pixels your mask covers."),
        .init(.init(.duplicateInvertedMask), on: "looks", "Duplicate with Inverted Mask", "Open the layer’s ⋯ menu › Mask and choose Duplicate Layer with Inverted Mask to create a companion layer for the background."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let depthSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "picture"), "Open Picture", "Click Picture to open Depth Effects."),
        .init(.init(.depthPickFocus), on: "picture", "Pick Focus on the flower", "Under Depth Effects, click Pick Focus (or press F) and click the flower. On-device depth estimation runs locally."),
        .init(.init(.depthBlur), on: "picture", "Raise Depth Blur", "Drag Depth Blur upward to soften the background behind the focal plane."),
        .init(.init(.depthHaze), on: "picture", "Add Atmospheric Haze", "Raise Atmospheric Haze to add subtle depth mist to the background."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let objectTrackingSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to work with style layers and object masks."),
        .init(.init(.addStyleLayer), on: "looks", "Add a style layer", "Click Add under Style Layers, choose Add Style Layer, and apply a style or adjustment so your object edit stays separate from the background."),
        .init(.init(.maskObjects), on: "looks", "Find Objects", "Under Mask, choose Object (or click Find Objects) to detect individual objects in this frame on-device."),
        .init(.init(.maskObjectSelect), on: "looks", "Bind an object", "Click the flower’s box in the viewer or its chip in the Objects strip to bind this layer to that object."),
        .init(.init(.maskSticky), on: "looks", "Try Sticky Object brush", "Under Refine Mask, turn on Refine with Brush, switch Brush mode to Sticky Object, and scribble across the flower to snap the mask to its edges — or click Skip Step to keep the bound box."),
        .init(.init(.duplicateInvertedMask), on: "looks", "Duplicate with Inverted Mask", "Open the layer’s ⋯ menu › Mask and choose Duplicate Layer with Inverted Mask to style everything except the bound object."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let frameFXSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video clip."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the video sample", "Click Lavender-Rec709 to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to open Picture Controls and Motion."),
        .init(.init(.motionBlur), on: "looks", "Add Motion Blur", "Under Motion, drag Motion Blur upward (around 50% approximates a 180° shutter). Runs on-device."),
        .init(.init(.previewFrameFX), on: "looks", "Preview 2 seconds", "Click Preview 2 s to render and loop a 2-second motion preview around the playhead."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose an upscaling preset."),
        .init(.init(.preset, "youtube-4k"), on: "export", "Choose YouTube 4K", "Click YouTube 4K to target 3840 × 2160 delivery."),
        .init(.init(.enhanceResolution), on: "export", "Enable Enhance Resolution", "Under Output Settings › Frame Processing, turn on Enhance Resolution for on-device upscaling."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Export which files and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the enhanced copy. This writes a separate file.")
    ]

    /// Counts a matching event once and leaves unrelated events untouched. Count-valued steps (`select`, `reel-add`)
    /// match by plain equality: the app emits the step's own count once that many samples are in place.
    public func index(after current: Int, event: TutorialAction) -> Int {
        let sequence = steps
        guard sequence.indices.contains(current), sequence[current].action == event else { return current }
        return current + 1
    }

    /// Verifies a recorded list of CLI action IDs against this guide.
    /// Accepts `"skipped"` / `"skip"` to advance the current step and record it in `skippedSteps`.
    /// Throws `LuttyError.message` on any unknown event token.
    public func verify(events: [String]) throws -> TutorialVerificationResult {
        let actions = TutorialGuide.allCases.flatMap(\.steps).map(\.action)
        let known = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sequence = steps
        var completed = 0
        var skipped = 0
        var ignored = 0
        for identifier in events {
            let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == Self.skippedEventToken || normalized == "skip" {
                if completed < sequence.count {
                    completed += 1
                    skipped += 1
                } else {
                    ignored += 1
                }
                continue
            }
            guard let action = known[identifier] else {
                throw LuttyError.message("Unknown tutorial event '\(identifier)'. Use the action IDs from tutorial show.")
            }
            let next = index(after: completed, event: action)
            if next == completed {
                ignored += 1
            }
            completed = next
        }
        let isComplete = completed == sequence.count
        return TutorialVerificationResult(
            guide: rawValue,
            completedSteps: completed,
            skippedSteps: skipped,
            totalSteps: sequence.count,
            ignoredEvents: ignored,
            complete: isComplete,
            nextStepIndex: isComplete ? nil : completed
        )
    }

    /// Validates that every guide's metadata, steps, target pages, typed action values, and samples resolve cleanly.
    public static func checkIntegrity(guides: [TutorialGuide] = allCases) -> [TutorialCheckProblem] {
        var problems: [TutorialCheckProblem] = []
        for guide in guides {
            problems.append(contentsOf: checkGuideIntegrity(
                guideID: guide.rawValue,
                title: guide.title,
                subtitle: guide.subtitle,
                recap: guide.recap,
                steps: guide.steps
            ))
        }
        return problems
    }

    package static func checkGuideIntegrity(
        guideID: String,
        title: String,
        subtitle: String,
        recap: String,
        steps: [TutorialStep]
    ) -> [TutorialCheckProblem] {
        var problems: [TutorialCheckProblem] = []
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append(.init(guide: guideID, message: "Guide title is empty."))
        }
        if subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append(.init(guide: guideID, message: "Guide subtitle is empty."))
        }
        if recap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append(.init(guide: guideID, message: "Guide recap is empty."))
        }
        if steps.isEmpty {
            problems.append(.init(guide: guideID, message: "Guide has no steps."))
            return problems
        }

        for (index, step) in steps.enumerated() {
            let stepNumber = index + 1
            if step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append(.init(guide: guideID, step: stepNumber, message: "Step title is empty."))
            }
            if step.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append(.init(guide: guideID, step: stepNumber, message: "Step detail is empty."))
            }
            if let page = step.requiredPage, !knownPageNames.contains(page) {
                problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown requiredPage '\(page)'."))
            }
            for sample in step.samples {
                let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Step contains an empty sample name."))
                } else if !knownBundledSamples.contains(trimmed) {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown bundled sample '\(sample)'."))
                }
            }

            let value = step.action.value
            switch step.action.kind {
            case .tab:
                guard let page = value, knownPageNames.contains(page) else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Invalid tab page '\(value ?? "<nil>")'."))
                    continue
                }
            case .example:
                guard let raw = value, TutorialExampleKind(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Invalid example kind '\(value ?? "<nil>")'."))
                    continue
                }
            case .style:
                guard let raw = value, StockLook(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown stock look '\(value ?? "<nil>")'."))
                    continue
                }
            case .crop:
                guard let raw = value, FrameCrop(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown frame crop '\(value ?? "<nil>")'."))
                    continue
                }
            case .preset, .batchPreset:
                guard let raw = value, ExportPresetCatalog.definition(for: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown export preset '\(value ?? "<nil>")'."))
                    continue
                }
            case .reelStyle:
                guard let raw = value, knownUnifyStyles.contains(raw) else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown Unify style '\(value ?? "<nil>")'."))
                    continue
                }
            case .select, .reelAdd:
                guard let raw = value, let count = Int(raw), count > 0 else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Count-valued action '\(step.action.kind.rawValue)' requires a positive integer value."))
                    continue
                }
                if step.samples.count < count {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Step requires \(count) samples but only names \(step.samples.count)."))
                }
            case .cull:
                guard let raw = value, raw == "enter" || raw == "select-picks" else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown cull action value '\(value ?? "<nil>")'."))
                    continue
                }
            case .mark:
                guard let raw = value, MediaMark(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown media mark '\(value ?? "<nil>")'."))
                    continue
                }
            case .applyKind:
                guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      knownApplyKinds.contains(raw) else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown apply-kind value '\(value ?? "<nil>")'."))
                    continue
                }
            case .play, .scrub, .split, .applyCrop, .exportScope, .export, .apply, .batchExport,
                 .reelDraft, .reelExport, .record, .pause, .saveWorkflow, .runWorkflow,
                 .openMatchPicker, .selectMatchReference, .adjustMatchStrength, .stabilise, .speed, .freeze,
                 .addStyleLayer, .maskSubject, .maskOverlay, .duplicateInvertedMask,
                 .depthPickFocus, .depthBlur, .depthHaze,
                 .maskObjects, .maskObjectSelect, .maskSticky,
                 .motionBlur, .previewFrameFX, .enhanceResolution:
                break
            }
        }
        return problems
    }
}
