import Foundation

public enum TutorialGroup: String, CaseIterable, Identifiable, Codable, Sendable {
    case startHere = "start-here"
    /// From arriving with a file to sending it: what most people come for, so it leads By Job.
    case wholeJobs = "whole-jobs"
    case photos = "photos"
    case video = "video"
    case fixPart = "fix-part"
    case manyFiles = "many-files"
    case automate = "automate"

    public var id: Self { self }

    public var title: String {
        switch self {
        case .startHere: "Start Here"
        case .wholeJobs: "Whole Jobs"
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
        case "jobs", "job", "whole-job", "send", "share", "stream", "teach", "live", "zoom", "teams":
            return .wholeJobs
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
        /// Export Reel started a reel export. The tutorial completes when it finishes.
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
        /// Picked a focus point in Styles › TouchUp › Depth Effects (`UX-218`).
        case depthPickFocus = "depth-pick-focus"
        /// Raised Background Blur in Styles › TouchUp › Depth Effects (`UX-218`).
        case depthBlur = "depth-blur"
        /// Raised Haze in Styles › TouchUp › Depth Effects (`UX-218`).
        case depthHaze = "depth-haze"
        /// Chose Object mask or ran Find Objects on the active style layer (Plan 15).
        case maskObjects = "mask-objects"
        /// Bound a detected object from the viewer box or Objects strip on the active style layer (Plan 15).
        case maskObjectSelect = "mask-object-select"
        /// Seeded or refined an object mask with the Sticky Object brush (Plan 15).
        case maskSticky = "mask-sticky"
        /// Raised Motion Blur in Video › Effects › Frame Processing (`Plans/40-frame-processing-NEXT.md`).
        case motionBlur = "motion-blur"
        /// Launched the 2-second Frame FX preview loop (`Plans/40-frame-processing-NEXT.md`).
        case previewFrameFX = "preview-frame-fx"
        /// Enabled Enhance Resolution in Export › Frame Processing (`Plans/40-frame-processing-NEXT.md`).
        case enhanceResolution = "enhance-resolution"
        // MEDIA, PROJECTS & EXPORT tutorials
        /// Closed the open project from the project menu, ⌘W or the menu bar, which shows the Project Hub.
        case closeProject = "close-project"
        /// Started a new Photo & Video project, from the Project Hub or New Project.
        case newProject = "new-project"
        /// Saved the open project as a `.luttyproj` package (Save Project, Save Project As…).
        case saveProject = "save-project"
        /// Opened a saved `.luttyproj` project, from Recent Projects or Open Project….
        case openProject = "open-project"
        /// Copied the tutorial source's edits with Copy Edits.
        case copyEdits = "copy-edits"
        /// Pasted copied edits onto the step's other samples (Paste Edits, Paste Edits Special or Apply Edits to…).
        case pasteEdits = "paste-edits"
        /// Ran Media › Search & Filter › Find Similar on the tutorial source.
        case findSimilar = "find-similar"
        /// Cleared the Find Similar ranking from its chip.
        case clearSimilar = "clear-similar"
        /// Ran Enhance on the tutorial source and it changed the file.
        case enhance
        /// Switched one Enhance result off or on from the Enhance results.
        case enhanceResult = "enhance-result"
        /// Switched Export's deliverable to Sets.
        case exportSets = "export-sets"
        // STYLES & TOUCHUP tutorials
        /// Entered Retouch with Start Retouching in Styles › TouchUp.
        case startRetouch = "start-retouch"
        /// Committed a retouch edit (Spot Heal, Patch, Clone, accepted dust, …) on the tutorial's photo.
        case retouchHeal = "retouch-heal"
        /// Turned on a section's Before/After compare (Retouch header icon or `\` while retouching).
        case sectionCompare = "section-compare"
        /// Added a Brush local mask from Look › Local Masks › Add Mask.
        case addBrushMask = "add-brush-mask"
        /// Painted a stroke into a Brush local mask.
        case brushStroke = "brush-stroke"
        /// Changed the adjustment sliders carried by a local mask.
        case localAdjust = "local-adjust"
        /// Stacked the `StockLook` raw value in `value` on top of the base look (`+ Stack`).
        case stackLook = "stack-look"
        /// Changed the Strength of a look in Active Looks.
        case lookStrength = "look-strength"
        // VIDEO, AUDIO & TEXT tutorials
        /// Raised Denoise in Video › Audio › Cleanup.
        case audioDenoise = "audio-denoise"
        /// Turned on Reduce Rumble in Video › Audio › Cleanup.
        case audioRumble = "audio-rumble"
        /// Turned on Normalise Loudness in Video › Audio › Loudness.
        case audioNormalize = "audio-normalize"
        /// Added a text layer from the Text tab's Add Text preset named by the `TextPreset` raw value in `value`.
        case addText = "add-text"
        /// Replaced a text layer's placeholder words.
        case editText = "edit-text"
        /// Moved a text layer, by dragging it in the preview or setting its position.
        case moveText = "move-text"
        /// Changed when a text layer shows on a video (In/Out, Whole Clip or the In and Out sliders).
        case textTiming = "text-timing"
        /// Added a Video › Effects › Video FX span of the `VideoFXKind` raw value in `value`.
        case addVideoFX = "add-video-fx"
        /// Changed a Video FX span's Intensity.
        case videoFXIntensity = "video-fx-intensity"
        // VIDEO tutorials (round 2)
        /// Set a cut boundary's transition in Video › Edit › Transitions to the `TimelineTransitionKind` raw value in `value`.
        case addTransition = "add-transition"
        /// Changed an active transition's Duration.
        case transitionDuration = "transition-duration"
        /// Applied the Video › Effects › Clip Motion preset named by the `ClipMotionPreset` raw value in `value`.
        case clipMotionPreset = "clip-motion-preset"
        /// Added or changed a Clip Motion keyframe (Scale, Pan, Rotation or Opacity) without changing the preset.
        case clipMotionKeyframe = "clip-motion-keyframe"
        /// Added a moment at the playhead (Add Moment beside the timeline, or M).
        case addMoment = "add-moment"
        /// Cut the clip down to its moments with Keep Only Moments.
        case keepOnlyMoments = "keep-only-moments"
        // PICTURE tutorials (round 2)
        /// Ran Auto Adjust from Styles › Look › Adjustments on the tutorial's photo.
        case autoAdjust = "auto-adjust"
        /// Changed a Whole Picture Light slider (Exposure, Brilliance, Contrast, Highlights, Shadows, Black Point).
        case adjustLight = "adjust-light"
        /// Changed a Whole Picture Colour slider (Saturation, Vibrance, Warmth, Tint).
        case adjustColour = "adjust-colour"
        /// Changed Straighten in Styles › Frame › Crop & Framing.
        case straighten
        /// Changed Vertical or Horizontal perspective in Styles › Frame › Perspective & Lens.
        case perspective
        /// Changed a Lens Correction control (Distortion, Anamorphic Stretch, Optical Vignetting, Colour Fringing,
        /// or the RAW lens profile) in Styles › Frame › Perspective & Lens.
        case lensCorrection = "lens-correction"
        /// Saved the Whole Picture edits as a Custom Style with Save as Custom Style….
        case saveCustomStyle = "save-custom-style"
        /// Applied a saved Custom Style from the Style Library.
        case applyCustomStyle = "apply-custom-style"
        // Whole-job scenario tutorials
        /// Trimmed the start of a clip (`Q` or dragging the left edge).
        case trimStart = "trim-start"
        /// Trimmed the end of a clip (`W` or dragging the right edge).
        case trimEnd = "trim-end"
        /// Revealed a finished export in Finder (`Show in Finder` or the Reveal Output shortcut).
        case revealExport = "reveal-export"
        /// Chose a meeting app under Record › Stream › Connect to….
        case streamConnectApp = "stream-connect-app"
        /// Chose an Output Display size preset under Record › Stream › Output Display.
        case streamDisplayPreset = "stream-display-preset"
        /// Toggled the preview-only Safe Area guide on Record › Stream.
        case streamSafeArea = "stream-safe-area"
        /// Rehearsed switching Stream layouts off air (`1`–`9` or the Layout picker).
        case streamLayout = "stream-layout"
        /// Rehearsed cycling Stream focus off air (`N` or the Focus button).
        case streamFocus = "stream-focus"
        /// Toggled Record while on air off air under Record › Stream › Layout & Recording.
        case streamRecordToo = "stream-record-too"
        /// Ran Copy for WhatsApp on the tutorial source. The tutorial completes when its export finishes.
        case copyForWhatsApp = "copy-for-whatsapp"
        /// Made the frame at the playhead the Reel cover (Use This Frame).
        case reelCover = "reel-cover"
        /// Copied the tutorial source's caption (Copy Caption under Post Notes).
        case copyCaption = "copy-caption"
        /// Switched Export's deliverable to Carousel (`⌃2` or clicking Carousel).
        case exportCarousel = "export-carousel"
        /// Reordered slides in Export › Carousel or Profile Grid.
        case reorderCarousel = "reorder-carousel"
        /// Reordered shots in a Reel (dragging on the timeline, or Earlier / Later).
        case reelReorder = "reel-reorder"
        /// Swapped a clip in a Reel (removed one and added another).
        case reelSwap = "reel-swap"
        /// Changed a Reel's transition or transition length.
        case reelTransition = "reel-transition"
        /// Changed a Reel's sound (Original sound, Normalise loudness, Noise reduction, mute, or Soundtrack).
        case reelAudio = "reel-audio"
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
    // MEDIA, PROJECTS & EXPORT tutorials
    case projects
    case copyEdits = "copy-edits"
    case findSimilar = "find-similar"
    case enhance
    case exportSets = "export-sets"
    // STYLES & TOUCHUP tutorials
    case touchUp = "touch-up"
    case localBrush = "local-brush"
    case stackLooks = "stack-looks"
    // VIDEO, AUDIO & TEXT tutorials
    case audioCleanup = "audio-cleanup"
    case addTitle = "add-title"
    case videoFX = "video-fx"
    // VIDEO tutorials (round 2)
    case transitions
    case clipMotion = "clip-motion"
    case moments
    // PICTURE tutorials (round 2)
    case adjustPhoto = "adjust-photo"
    case customStyle = "custom-style"
    case straightenLens = "straighten-lens"
    // Whole-job scenario tutorials
    case trimAndSend = "trim-and-send"
    case snapAndSend = "snap-and-send"
    case teachLive = "teach-live"
    case flyPickShare = "fly-pick-share"
    case shareToPost = "share-to-post"
    case dayOutToPost = "day-out-to-post"
    case oneVideoManyClips = "one-video-many-clips"

    public var id: Self { self }

    /// Token accepted by `verify(events:)` and `lutty-cli tutorial verify` to advance a skipped step (`UX-128`).
    public static let skippedEventToken = "skipped"

    /// Known automation page names validated by `checkIntegrity(guides:)`.
    public static let knownPageNames: Set<String> = [
        "media", "looks", "picture", "audio", "text", "export",
        "unify", "batch", "generation", "automation", "record",
        "help", "updates", "settings",
        "touchup", // STYLES & TOUCHUP tutorials
        "video-effects", // VIDEO, AUDIO & TEXT tutorials
        "video", // VIDEO tutorials (round 2): Video › Edit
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
        case .depth: "Background Blur & Haze"
        case .objectTracking: "Follow an Object"
        case .frameFX: "Smooth & Enhance Video"
        // MEDIA, PROJECTS & EXPORT tutorials
        case .projects: "Start & Save a Project"
        case .copyEdits: "Copy Edits to Other Files"
        case .findSimilar: "Find Similar Shots"
        case .enhance: "Enhance in One Click"
        case .exportSets: "Export Several Formats at Once"
        case .touchUp: "Remove Spots & Blemishes"
        case .localBrush: "Brighten Part of a Picture"
        case .stackLooks: "Stack Two Looks"
        case .audioCleanup: "Clean Up a Clip’s Sound"
        case .addTitle: "Add a Title"
        case .videoFX: "Add a Video Effect"
        // VIDEO tutorials (round 2)
        case .transitions: "Add a Transition"
        case .clipMotion: "Animate with Ken Burns"
        case .moments: "Keep the Best Moment"
        // PICTURE tutorials (round 2)
        case .adjustPhoto: "Adjust Light & Colour"
        case .customStyle: "Save Your Own Style"
        case .straightenLens: "Straighten & Fix the Lens"
        // Whole-job scenario tutorials
        case .trimAndSend: "Trim & Send a Clip"
        case .snapAndSend: "Snap & Send"
        case .teachLive: "Teach on Zoom or Teams"
        case .flyPickShare: "Fly, Pick, Share"
        case .shareToPost: "Turn a Share into a Post"
        case .dayOutToPost: "From a Day Out to a Post"
        case .oneVideoManyClips: "One Video from Many Clips"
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
        // MEDIA, PROJECTS & EXPORT tutorials
        case .projects: "folder.badge.plus"
        case .copyEdits: "doc.on.clipboard"
        case .findSimilar: "sparkle.magnifyingglass"
        case .enhance: "wand.and.rays"
        case .exportSets: "square.stack.3d.up"
        case .touchUp: "bandage"
        case .localBrush: "paintbrush.pointed"
        case .stackLooks: "square.3.layers.3d"
        case .audioCleanup: "waveform"
        case .addTitle: "textformat"
        case .videoFX: "wand.and.stars"
        // VIDEO tutorials (round 2)
        case .transitions: "arrow.left.arrow.right"
        case .clipMotion: "move.3d"
        case .moments: "sparkles"
        // PICTURE tutorials (round 2)
        case .adjustPhoto: "slider.horizontal.3"
        case .customStyle: "square.and.arrow.down.on.square"
        case .straightenLens: "perspective"
        // Whole-job scenario tutorials
        case .trimAndSend: "scissors"
        case .snapAndSend: "camera"
        case .teachLive: "antenna.radiowaves.left.and.right"
        case .flyPickShare: "airplane"
        case .shareToPost: "rectangle.portrait"
        case .dayOutToPost: "rectangle.stack"
        case .oneVideoManyClips: "film"
        }
    }

    public var subtitle: String {
        switch self {
        case .video: "Cut, colour, crop, and export"
        case .photo: "Work from a camera RAW"
        case .batch: "Batch select, apply and export together"
        case .workflows: "Record steps into a workflow and run on many"
        case .unify: "Turn several files into one video"
        case .cull: "Sort a shoot and give the best five stars"
        case .shotMatch: "Align colour and exposure to a reference"
        case .stabilise: "Smooth handheld shake on-device"
        case .speed: "Change clip speed and hold a frame"
        case .smartMasks: "Isolate a subject from its background"
        case .depth: "Pick focus, blur the background and add haze"
        case .objectTracking: "Detect, bind, and follow one object"
        case .frameFX: "Add motion blur, preview 2 s, and upscale to 4K"
        // MEDIA, PROJECTS & EXPORT tutorials
        case .projects: "Start from the Project Hub, save and reopen"
        case .copyEdits: "Copy one clip’s edits and paste them onto others"
        case .findSimilar: "Rank the library by visual similarity"
        case .enhance: "Auto-correct a photo, then fine-tune the result"
        case .exportSets: "Deliver YouTube, Reel and poster in one run"
        case .touchUp: "Heal specks and compare before and after"
        case .localBrush: "Paint a brush mask and adjust only that area"
        case .stackLooks: "Layer styles and set each one’s strength"
        case .audioCleanup: "Denoise, cut rumble and normalise loudness"
        case .addTitle: "Add, word, place and time a title"
        case .videoFX: "Add a light leak and set its intensity"
        // VIDEO tutorials (round 2)
        case .transitions: "Split a clip and blend the cut with a dissolve"
        case .clipMotion: "Push in slowly and fine-tune a keyframe"
        case .moments: "Mark a moment and cut the clip down to it"
        // PICTURE tutorials (round 2)
        case .adjustPhoto: "Auto Adjust, fine-tune and compare"
        case .customStyle: "Turn your adjustments into a reusable style"
        case .straightenLens: "Level, fix perspective and correct the lens"
        // Whole-job scenario tutorials
        case .trimAndSend: "Trim both ends, add a look and copy it for WhatsApp"
        case .snapAndSend: "Sony photo: look, crop and copy it for WhatsApp"
        case .teachLive: "Set up your own class, check layouts and learn the live keys"
        case .flyPickShare: "Trim a drone flight, colour it and copy it for WhatsApp"
        case .shareToPost: "Give a clip you sent a new shape, cover and caption"
        case .dayOutToPost: "Pick the best shots, match their look, order slides and export a carousel"
        case .oneVideoManyClips: "Trim clips, build a Reel, swap a shot, set transitions and sound, and export"
        }
    }

    public var group: TutorialGroup {
        switch self {
        case .video, .photo: .startHere
        case .shotMatch: .photos
        case .stabilise, .speed, .frameFX: .video
        case .smartMasks, .depth, .objectTracking: .fixPart
        case .touchUp, .localBrush: .fixPart // STYLES & TOUCHUP tutorials
        case .stackLooks: .photos // STYLES & TOUCHUP tutorials
        case .cull, .batch, .unify: .manyFiles
        case .workflows: .automate
        case .audioCleanup, .addTitle, .videoFX: .video
        case .transitions, .clipMotion, .moments: .video // VIDEO tutorials (round 2)
        // MEDIA, PROJECTS & EXPORT tutorials
        case .projects: .startHere
        case .enhance: .photos
        case .exportSets: .video
        case .copyEdits, .findSimilar: .manyFiles
        // PICTURE tutorials (round 2)
        case .adjustPhoto, .customStyle, .straightenLens: .photos
        // Whole-job scenario tutorials
        case .trimAndSend, .snapAndSend, .teachLive, .flyPickShare, .shareToPost,
             .dayOutToPost, .oneVideoManyClips: .wholeJobs
        }
    }

    /// Matching `HelpTopic.id` for guides that ship with a full scenario help page.
    public var helpTopicID: String? {
        switch self {
        case .trimAndSend: "trim-and-send"
        case .snapAndSend: "snap-and-send"
        case .teachLive: "teach-live"
        case .flyPickShare: "fly-pick-share"
        case .shareToPost: "share-to-post"
        case .dayOutToPost: "day-out-to-post"
        case .oneVideoManyClips: "one-video-many-clips"
        default: nil
        }
    }

    /// The guides Help › Tutorials lists under `group`, in catalogue order. Help is the one home for every tutorial:
    /// What's New and changelog items may link to a guide, but only to one listed here.
    public static func guides(in group: TutorialGroup) -> [TutorialGuide] {
        allCases.filter { $0.group == group }
    }

    /// Every guide the Help tutorials area lists, shelf by shelf.
    public static var helpCatalog: [TutorialGuide] {
        TutorialGroup.allCases.flatMap { guides(in: $0) }
    }

    public var estimatedMinutes: Int {
        steps.count >= 12 ? 3 : 2
    }

    public var durationAndStepLabel: String {
        "~\(estimatedMinutes) min · \(steps.count) \(steps.count == 1 ? "step" : "steps")"
    }

    /// The suggested order through every tutorial, from Start Here to Automate.
    public var nextSuggested: TutorialGuide? {
        switch self {
        case .video: .photo
        case .photo: .projects
        case .projects: .enhance
        case .enhance: .adjustPhoto
        // PICTURE tutorials (round 2)
        case .adjustPhoto: .customStyle
        case .customStyle: .straightenLens
        case .straightenLens: .stackLooks
        case .stackLooks: .touchUp
        case .touchUp: .localBrush
        case .localBrush: .smartMasks
        case .smartMasks: .depth
        case .depth: .objectTracking
        case .objectTracking: .shotMatch
        case .shotMatch: .audioCleanup
        case .audioCleanup: .addTitle
        case .addTitle: .videoFX
        case .videoFX: .clipMotion
        case .clipMotion: .stabilise // VIDEO tutorials (round 2)
        case .stabilise: .speed
        case .speed: .transitions
        case .transitions: .moments // VIDEO tutorials (round 2)
        case .moments: .frameFX // VIDEO tutorials (round 2)
        case .frameFX: .exportSets
        case .exportSets: .findSimilar
        case .findSimilar: .cull
        case .cull: .copyEdits
        case .copyEdits: .batch
        case .batch: .unify
        case .unify: .workflows
        case .workflows: .trimAndSend
        case .trimAndSend: .snapAndSend
        case .snapAndSend: .teachLive
        case .teachLive: .flyPickShare
        case .flyPickShare: .shareToPost
        case .shareToPost: .dayOutToPost
        case .dayOutToPost: .oneVideoManyClips
        case .oneVideoManyClips: nil
        }
    }


    public var recap: String {
        switch self {
        case .video: "You opened a sample clip, found a frame with the playhead, split the timeline, added a creative style, applied a square crop, and exported a compact copy."
        case .photo: "You opened a Sony RAW, applied a creative style and a square crop, and exported a copy using the photo preset."
        case .batch: "You selected two samples, enhanced both with one Apply, and exported them together with a compact preset. Next, choose Copied Edits or Recipe under Apply to spread one file’s edits across a whole shoot."
        case .workflows: "You recorded the Warm style as a step on one clip in a Tutorial Workflow draft, saved the workflow, and applied it to two more clips at once. Next, switch to Graph view to branch by media properties, or add steps with Record Steps After Step."
        case .unify: "You added a photo and two clips to a reel, gave it the Memories Template, played a draft, and exported one MP4. Next, try another Template, reorder the shots in the reel, or add a soundtrack."
        case .cull: "You opened Media, switched to Cull, gave a photo five stars and went on to style it. Next, press X to reject, 1, 2 and 3 to open the piles, or click Five Stars for the Best of Each Burst."
        case .shotMatch: "You matched a clip’s exposure and colour to a photo, compared them side by side, and eased the match with Strength. The Match Layer stays editable: Recompute, Remove or Undo it at any time, or right-click files in the Media Tray to match many at once."
        case .stabilise: "You analysed a handheld clip on-device, smoothed camera shake without black borders, and exported a steady copy. Next, try Tripod mode to lock a static shot, or trim shaky intros on the timeline to lower the zoom immediately."
        case .speed: "You split a clip into shots, slowed a shot to half speed with pitch preserved, inserted a freeze frame, and exported the retimed video. Next, expand Speed Ramp in the Speed popover or conform 120 fps clips 1:1."
        case .smartMasks: "You loaded the Sony RAW sample, added a style layer, isolated the subject on-device, inspected the matte with Mask Overlay, duplicated the layer with an inverted mask for the background, and exported your photo. Next, try Person or Brush masks or refine Feather and Expand."
        case .depth: "You loaded the Sony RAW sample, picked focus on the flower with on-device depth estimation, softened the background, added haze, and exported your photo. Next, try another aperture shape or press D to preview the depth map."
        case .objectTracking: "You loaded the Sony RAW sample, added a style layer, ran Find Objects on-device, bound the layer to the flower, tried the Sticky Object brush, duplicated the layer with an inverted mask for the background, and exported your photo. On video clips with a moving subject, turn on Follow Motion to follow the bound object until the next cut and use Correct Here… if the track drifts or reappears after an occlusion."
        case .frameFX: "You opened a video sample, added on-device motion blur, previewed a 2-second loop, chose YouTube 4K with Enhance Resolution, and exported an upscaled copy. Next, try Temporal Noise Reduction under Motion & Noise, or Optical Flow for smoother frame rates."
        // MEDIA, PROJECTS & EXPORT tutorials
        case .projects: "You went to the Project Hub, started a Photo & Video project, added the Sony RAW sample, styled it, saved the project, closed it, and reopened it from the Project Hub with your edits intact. Next, try Consolidate Media into Project… to keep copies of your media inside the project, or Project Settings… to rename it or show more tabs."
        case .copyEdits: "You styled one clip, copied its edits, selected two more clips and pasted the style onto both in one undoable step. Next, try Paste Edits Special… to choose which groups to paste, or Adjustments › More › Apply Edits to… to send edits to every shown or picked file."
        case .findSimilar: "You opened a clip and asked Apple Vision, on this Mac, to rank every file in the library by how alike it looks, then cleared the ranking to return to your previous sort. Next, right-click any tile and choose Find Similar, or combine it with Cull to pick the best of each look-alike group."
        case .enhance: "You opened the Sony RAW sample, ran Enhance to correct it in one undoable step, switched one of its results off and on, and exported your photo. Next, untick a step in the Enhance popover to leave it out, or press E to enhance the current file from any editing tab."
        case .exportSets: "You opened a clip, switched Export to Sets, and rendered the Video + Vertical + Poster set — a YouTube video, an Instagram Reel and a poster frame — in one run. Next, click Copy & Edit… to make your own set, or Export Selected on Batch to run a set on many files."
        case .audioCleanup: "You opened a clip with a real surf recording, calmed its steady background noise with Denoise, cut low rumble, normalised its loudness for your export preset, and exported a copy with the cleaned-up sound. Next, try Voice › Isolate on a clip with speech, an Equaliser curve, or Match Audio to make one clip sound like another."
        case .addTitle: "You added an Opening title to a clip, wrote your own words, moved it in the frame, set when it shows, and exported the titled video. Next, try an Enter or Exit Animation, a Backing, or Insert Token to fill in each file’s date or place."
        case .videoFX: "You added a Light Leak to a clip, set its intensity, and exported the video with the effect. Next, click ◇ beside Intensity to keyframe it over time, try Glitch or VHS Retro, or insert a Freeze Frame with Pop at the playhead."
        // VIDEO tutorials (round 2)
        case .transitions: "You split a clip into two shots, blended the cut with a Cross Dissolve, set how long it lasts, and exported the video. Next, try Dip to Black or Whip Blur, or drag Audio Split under J / L Cut Audio Split to let the sound lead or trail the picture."
        case .clipMotion: "You gave a clip a slow Ken Burns push-in, fine-tuned it with a keyframe, and exported the moving shot. Next, try Drift Left or Punch In, change a keyframe’s Easing, or use Follow Subject to reframe around a tracked subject."
        case .moments: "You marked the best part of a clip as a moment, cut the clip down to it with Keep Only Moments, and exported the shorter video. Next, click Find Moments on your own clips to have Lutty suggest moments from sound and motion on this Mac, then click ✓ to keep the ones you like."
        case .touchUp: "You opened the Sony RAW sample in TouchUp, started Retouch, healed a spot with Spot Heal, compared the photo before and after, and exported your photo. Next, try Patch for larger distractions, Find Dust on a clear sky, or Clone & Repair with an Option-clicked source. Every edit is listed under Retouch and undoes one at a time."
        case .localBrush: "You opened the Sony RAW sample, added a Brush local mask, painted over part of the photo, brightened only that area with Exposure, and exported your photo. Next, try a Brush Preset such as Dodge or Burn, use Subtract to tidy the edges, or give the mask its own style under Style."
        case .stackLooks: "You opened the Sony RAW sample, applied Warm as the base look, stacked Rich Contrast on top, eased one look’s Strength, and exported your photo. Next, use the ↑ and ↓ buttons to reorder looks, hide one with its eye, or scroll on a style tile to change its strength."
        // PICTURE tutorials (round 2)
        case .adjustPhoto: "You opened the Sony RAW sample, let Auto Adjust set its light and colour, fine-tuned a Light and a Colour slider, compared the photo before and after, and exported it. Next, open Auto Adjust’s menu to choose the Subtle or Levels method, or right-click any slider for Auto on just that control."
        case .customStyle: "You warmed the Sony RAW sample, saved the adjustments as your own Custom Style, opened a video clip and applied the same style to it from the Style Library. Next, click Custom above the styles to see only your styles, double-click one to stack it on a look, or right-click it to rename or delete it."
        case .straightenLens: "You opened the Sony RAW sample on Styles › Frame, straightened it, corrected its perspective and lens, compared the photo before and after, and exported it. Next, try Auto Frame to level and recompose in one click, or Rotate and Flip under Crop & Framing."
        // Whole-job scenario tutorials
        case .trimAndSend: "You trimmed both ends with Q and W, applied Warm and copied a WhatsApp-sized MP4 with ⇧⌘E. Press ⌘V in the chat to send it. Another route is Export › WhatsApp (⌘9), then Show in Finder, ⌘C and ⌘V. Open Full Help for finer cuts and longer clips."
        case .snapAndSend: "You styled the Sony RAW sample, cropped it to 4:5 and copied a 1600 px JPEG with ⇧⌘E. Press ⌘V in WhatsApp to send it. With a real Sony camera, press ⇧⌘K for Camera and ⌘C there. Another route is Export › WhatsApp (⌘9), then Show in Finder, ⌘C and ⌘V. Open Full Help for Wi-Fi setup."
        case .teachLive: "Your Stream setup is ready and kept. When you are ready to rehearse or teach, choose your camera and screen under Sources, press Go On Air, share \"Lutty Stream\" in Zoom or Teams, and leave Zoom’s \"Optimize for video clip\" off. Open Full Help for live keys and the 15-minute rehearsal."
        case .flyPickShare: "You trimmed a clip to its best part, coloured it and copied a WhatsApp-sized MP4 with ⇧⌘E. Press ⌘V in the chat to send it. With a real drone, press ⇧⌘K, choose a flight and press ↩ to open it in Lutty. Open Full Help for drone settings, cards and what to check."
        case .shareToPost: "You gave a clip a 9:16 crop, chose its cover, copied its caption and exported a Reel, all from the original file. For your iPhone, use Share… for AirDrop, or Save to Photos in Activity. Open Full Help for keeping the WhatsApp version as it was, feed posts and Stories."
        case .dayOutToPost: "You reviewed a set in Cull, gave it Warm, matched the other shots in Batch, ordered the slides and exported a 4:5 carousel folder with location left out. For a faster route on your own shoot, click Style N Photos in Cull to open Style & Send (M matches light, ⌥← and ⌥→ reorder, 1, 2 and 3 turn Files, Carousel and Reel on or off). Copy files from Finder and press ⌘V in WhatsApp, or use Save to Photos. Open Full Help for Sony, iPhone and Reel options."
        case .oneVideoManyClips: "You trimmed a clip with Q and W, built a Reel from three clips, chose Highlights, reordered the shots, swapped one clip, set its transition and sound, previewed it and exported one MP4. Copy the finished file from Finder and press ⌘V in WhatsApp, or save it to Photos. For faster highlights on a long clip, try Moments (M, then Keep Only Moments) before adding it. Open Full Help for music, Beat Sync and vertical Reels."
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
        // MEDIA, PROJECTS & EXPORT tutorials
        case .projects: Self.projectsSteps
        case .copyEdits: Self.copyEditsSteps
        case .findSimilar: Self.findSimilarSteps
        case .enhance: Self.enhanceSteps
        case .exportSets: Self.exportSetsSteps
        case .audioCleanup: Self.audioCleanupSteps
        case .addTitle: Self.addTitleSteps
        case .videoFX: Self.videoFXSteps
        // VIDEO tutorials (round 2)
        case .transitions: Self.transitionsSteps
        case .clipMotion: Self.clipMotionSteps
        case .moments: Self.momentsSteps
        case .touchUp: Self.touchUpSteps
        case .localBrush: Self.localBrushSteps
        case .stackLooks: Self.stackLooksSteps
        // PICTURE tutorials (round 2)
        case .adjustPhoto: Self.adjustPhotoSteps
        case .customStyle: Self.customStyleSteps
        case .straightenLens: Self.straightenLensSteps
        // Whole-job scenario tutorials
        case .trimAndSend: Self.trimAndSendSteps
        case .snapAndSend: Self.snapAndSendSteps
        case .teachLive: Self.teachLiveSteps
        case .flyPickShare: Self.flyPickShareSteps
        case .shareToPost: Self.shareToPostSteps
        case .dayOutToPost: Self.dayOutToPostSteps
        case .oneVideoManyClips: Self.oneVideoManyClipsSteps
        }
    }

    private static let videoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.play), on: "media", "Play the clip", "Press Play to see the source in motion."),
        .init(.init(.scrub), on: "media", "Find a cut point", "Click the ruler above the filmstrip, or drag along it, to a point between the beginning and end."),
        .init(.init(.split), on: "media", "Split the clip", "Click Split, the scissors above the timeline, to cut at the current frame. If there’s already a cut here, choose another point."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the styles."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once to give the clip warmer colours."),
        .init(.init(.tab, "picture"), "Open Frame", "Click Styles in the rail, then Frame, to open Edit Crop and aspect presets."),
        .init(.init(.crop, FrameCrop.square.rawValue), on: "picture", "Choose a square crop", "Click Square to set a 1:1 frame."),
        .init(.init(.applyCrop), on: "picture", "Apply the crop", "Click Edit Crop (or press C) to move the crop, then Apply Crop to keep it."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p to prepare a smaller, shareable video."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let photoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the styles."),
        .init(.init(.style, StockLook.richContrast.rawValue), on: "looks", "Apply Rich Contrast", "Click Rich Contrast once. The preview updates as the style is applied."),
        .init(.init(.tab, "picture"), "Open Frame", "Click Styles in the rail, then Frame, to open Edit Crop and aspect presets."),
        .init(.init(.crop, FrameCrop.square.rawValue), on: "picture", "Choose a square crop", "Click Square to set a 1:1 frame."),
        .init(.init(.applyCrop), on: "picture", "Apply the crop", "Click Edit Crop (or press C) to move the crop, then Apply Crop to keep it."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let batchSteps: [TutorialStep] = [
        .init(.init(.tab, "batch"), "Open Batch", "Click the Batch icon to work on several files at once."),
        .init(.init(.select, "2"), on: "batch", samples: ["Lavender-Rec709", "Pacific-Arena-Cove-Stereo"], "Select two samples", "One of the two highlighted samples is on screen. Command-click the other one, in the grid or the Media Tray, and both are selected. You can also click the check badge on each. A plain click only shows a file in the preview."),
        .init(.init(.applyKind, "Enhance"), on: "batch", "Choose Enhance", "Under Apply, click Enhance. It analyses and corrects each selected file on its own."),
        .init(.init(.apply), on: "batch", "Apply to the selection", "Click Enhance 2 selected files and wait while each sample is analysed. Both are enhanced, and one Undo restores them."),
        .init(.init(.tab, "export"), on: "batch", "Open Export", "Click Export Selected at the bottom of Batch. Export opens with your selected files."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Under Preset, click WhatsApp 480p for compact, shareable copies."),
        .init(.init(.export), on: "export", "Export the selection", "Files shows Selected files (2). Click Export to render both samples with their new edits. This writes separate files.")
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
        .init(.init(.select, "2"), on: "automation", samples: ["Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo"], "Select two more clips", "In the Media Tray, command-click the highlighted Lavender · Stereo and Pacific Ocean · Stereo. The clip on screen is selected with them. A plain click only shows a file."),
        .init(.init(.runWorkflow), on: "automation", "Apply to the selection", "Choose Selected files in Run Scope and click Apply. Both new clips get the Warm style, and one Undo restores them.")
    ]

    private static let unifySteps: [TutorialStep] = [
        .init(.init(.tab, "unify"), "Open Reel", "Click Compose in the rail, or Reel in a reel project, to build one reel from several files."),
        .init(.init(.reelAdd, "3"), on: "unify", samples: ["Sony-RX100V-Flower", "Lavender-Rec709", "Pacific-Arena-Cove-Stereo"], "Add three samples", "In the Media Tray, click the highlighted Sony RX100 V · RAW, Lavender · Rec.709 and Pacific Ocean · Stereo. Each click adds the shot to the end of the reel; clicking it again removes it."),
        .init(.init(.reelStyle, "memories"), on: "unify", "Choose Memories", "Under Template, click Memories for warm tones, soft vignettes and slow dissolves."),
        .init(.init(.reelDraft), on: "unify", "Play the reel", "Click Play to watch your reel. It plays straight from your shots, with the template’s cuts and styles."),
        .init(.init(.reelExport), on: "unify", "Export the reel", "Watch the preview, then click Export Reel at the top of the inspector and choose where to save. The tutorial finishes when the MP4 is ready.")
    ]

    private static let cullSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to view your shoot folder."),
        .init(.init(.cull, "enter"), on: "media", samples: ["Lavender-Rec709", "Lavender-SLog3-Cine-Derived", "Sony-RX100V-Flower"], "Enter Cull mode", "Click Cull in the Media header or press ⌥C. Lutty checks the photos, groups bursts and shows the ones to review."),
        .init(.init(.mark, MediaMark.pick.rawValue), on: "media", "Give five stars", "Press P to give a photo you like five stars, or X to reject it. Cull moves on to the next one by itself."),
        .init(.init(.cull, "select-picks"), on: "media", "Style your photos", "In the inspector, click Style 1 Photo. It counts your five-star photos and opens them ready for a look.")
    ]

    private static let shotMatchSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to see Match to… beside Auto Adjust."),
        .init(.init(.openMatchPicker), on: "looks", "Open Match to…", "Under Adjustments, click Match to… (or press ⌥R) to choose a reference frame."),
        .init(.init(.selectMatchReference), on: "looks", samples: ["Sony-RX100V-Flower"], "Choose the reference", "Under From Library, click Sony RX100 V · RAW. The clip is matched to it and the viewer shows them side by side."),
        .init(.init(.adjustMatchStrength), on: "looks", "Ease the match", "In the Shot Match card under Adjustments, drag Strength to blend the correction. Undo restores the previous value.")
    ]

    private static let stabiliseSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a handheld sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Pacific-Arena-Cove-Stereo"], "Load the handheld sample", "Click the highlighted Pacific Ocean sample (or any video clip) to open it in the viewer."),
        .init(.init(.tab, "video-effects"), "Open Effects", "Click Video in the rail, then Effects, to open Stabilisation."),
        .init(.init(.stabilise), on: "video-effects", "Enable Stabilisation", "Under Stabilisation, click Stabilise Video to analyse camera motion on-device and smooth handheld shake."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a stabilised copy."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the stabilised clip.")
    ]

    private static let speedSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.split), on: "media", "Split the clip", "Click Split, the scissors above the timeline, to divide the clip into shots."),
        .init(.init(.speed), on: "media", "Slow down a shot", "Click Speed, near Split, and choose 0.5× to slow the selected shot while preserving pitch."),
        .init(.init(.freeze), on: "media", "Insert a freeze frame", "Click Freeze, the snowflake above the timeline (or press ⇧F), to hold the current frame."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save your retimed clip."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p to prepare a shareable video."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the retimed sample.")
    ]

    private static let smartMasksSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to work with masks."),
        .init(.init(.addStyleLayer), on: "looks", "Add a Subject mask", "Under Local Masks, click Add Mask and choose Subject. Lutty finds the flower on this Mac."),
        .init(.init(.maskSubject), on: "looks", "Choose Subject", "If the mask isn’t set to Subject yet, open Selection & Motion and choose Subject."),
        .init(.init(.maskOverlay), on: "looks", "Show the mask", "Under Selection & Motion, click Edges… and choose a Mask Overlay (or press O) to see what the mask covers."),
        .init(.init(.duplicateInvertedMask), on: "looks", "Mask the background too", "Under Selection & Motion, click Mask Opposite. It adds a second mask for everything except the flower."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let depthSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "touchup"), "Open TouchUp", "Click Styles in the rail, then TouchUp, to find Depth Effects."),
        .init(.init(.depthPickFocus), on: "touchup", "Pick Focus on the flower", "Under Depth Effects › Background Blur, click Pick Focus (or press F) and click the flower. Lutty works out distances on this Mac and blurs what’s behind it."),
        .init(.init(.depthBlur), on: "touchup", "Change the blur", "Under Background Blur, drag Amount to the right to soften the background more."),
        .init(.init(.depthHaze), on: "touchup", "Add haze", "Under Haze, drag Amount to the right to add mist to the background."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let objectTrackingSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to work with masks."),
        .init(.init(.addStyleLayer), on: "looks", "Add an object mask", "Under Local Masks, click Add Mask and choose Object…"),
        .init(.init(.maskObjects), on: "looks", "Find Objects", "Lutty looks for objects in the picture on this Mac. If none show, click Detect Objects in Frame under Selection & Motion."),
        .init(.init(.maskObjectSelect), on: "looks", "Choose the flower", "Click the flower’s box on the picture, or its name under Selection & Motion."),
        .init(.init(.maskSticky), on: "looks", "Snap the mask to its edges", "Under Selection & Motion, click Add, turn on Snap to Edges, and paint across the flower. Or click Skip Step to keep the mask as it is."),
        .init(.init(.duplicateInvertedMask), on: "looks", "Mask everything else", "Under Selection & Motion, click Mask Opposite. It adds a second mask for everything except the flower."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    // VIDEO, AUDIO & TEXT tutorials
    private static let audioCleanupSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video with sound."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Pacific-Arena-Cove-Stereo"], "Load the surf clip", "Click the highlighted Pacific Ocean · Stereo sample to open it. It keeps its original stereo surf recording."),
        .init(.init(.tab, "audio"), "Open Audio", "Click Audio in the Edit | Effects | Audio switcher at the top of the inspector. If the switcher isn’t shown, click Video in the rail first."),
        .init(.init(.audioDenoise), on: "audio", "Reduce background noise", "Under Cleanup, drag Denoise to around 50% to calm the steady hiss. Press Play to hear the change; Before/After in the section title compares it."),
        .init(.init(.audioRumble), on: "audio", "Cut low rumble", "Under Cleanup, turn on Reduce Rumble to roll off wind and handling noise below the Cutoff."),
        .init(.init(.audioNormalize), on: "audio", "Normalise the loudness", "Under Loudness, turn on Normalise Loudness. Lutty measures the clip and sets it to the level your export preset expects."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a copy with the cleaned-up sound."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the clip with its new sound. This writes a separate file.")
    ]

    private static let addTitleSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "text"), "Open Text", "Click Text in the rail to add titles, captions and watermarks."),
        .init(.init(.addText, TextPreset.openingTitle.rawValue), on: "text", "Add an Opening title", "Under Presets › Titles, click Opening. A timed title appears at the playhead with its words selected."),
        .init(.init(.editText), on: "text", "Write your title", "Type your own words in the text box under Text Layers. The preview updates as you type."),
        .init(.init(.moveText), on: "text", "Move the title", "Drag the title in the preview to a new place, or click Adjust Text… and change its position. Drag a corner to resize it."),
        .init(.init(.textTiming), on: "text", "Set when it shows", "Under Video Timing & Animation, drag Out to keep the title on screen longer, or move the playhead and click In = Playhead or Out = Playhead."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a titled copy."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the clip with its title. This writes a separate file.")
    ]

    private static let videoFXSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "video-effects"), "Open Effects", "Click Effects in the Edit | Effects | Audio switcher at the top of the inspector. If the switcher isn’t shown, click Video in the rail first."),
        .init(.init(.addVideoFX, VideoFXKind.lightLeak.rawValue), on: "video-effects", "Add a Light Leak", "Under Video FX, click Light Leak. A 2.5-second effect starts at the playhead; press Play to watch the warm film-burn sweep."),
        .init(.init(.videoFXIntensity), on: "video-effects", "Set its intensity", "Under Light Leak, drag Intensity to make the effect stronger or subtler."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a copy with the effect."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the clip with its effect. This writes a separate file.")
    ]

    // VIDEO tutorials (round 2)
    private static let transitionsSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "video"), "Open Video", "Click Video in the rail. Edit opens with the clip’s cuts and Transitions."),
        .init(.init(.split), on: "video", "Split the clip", "Click the middle of the timeline to move the playhead there, then click Split above the timeline (or press B). A transition needs a cut between two shots."),
        .init(.init(.addTransition, TimelineTransitionKind.dissolve.rawValue), on: "video", "Choose Cross Dissolve", "Under Transitions › Style, click Cross Dissolve. The two shots now blend into each other across the cut."),
        .init(.init(.transitionDuration), on: "video", "Set its length", "Drag Duration to make the dissolve longer or shorter, then click Play Across Cut to watch it."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a copy with the transition."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the clip with its transition. This writes a separate file.")
    ]

    private static let clipMotionSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "video-effects"), "Open Effects", "Click Effects in the Edit | Effects | Audio switcher at the top of the inspector. If the switcher isn’t shown, click Video in the rail first."),
        .init(.init(.clipMotionPreset, ClipMotionPreset.kenBurnsIn.rawValue), on: "video-effects", "Apply Ken Burns In", "Under Clip Motion, click Ken Burns In. Keyframes at the start and end push slowly in across the whole clip; press Play to watch."),
        .init(.init(.clipMotionKeyframe), on: "video-effects", "Fine-tune a keyframe", "Move the playhead near the end of the clip, then drag Scale to set how far it pushes in. ◆ beside a slider marks a keyframe at the playhead; click ◇ to add one."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a copy with the motion."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the clip with its motion. This writes a separate file.")
    ]

    private static let momentsSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Pacific-Arena-Cove-Stereo"], "Load the surf clip", "Click the highlighted Pacific Ocean · Stereo sample to open it in the viewer."),
        .init(.init(.tab, "video"), "Open Video", "Click Video in the rail. Edit lists the clip’s Moments at the bottom."),
        .init(.init(.addMoment), on: "video", "Mark the best moment", "Move the playhead to the wave you like best and click Moment (the sparkles above the timeline), or press M. Lutty marks about five seconds around it."),
        .init(.init(.keepOnlyMoments), on: "video", "Keep only that moment", "Under Moments, click Keep Only Moments. The clip is cut down to your moment, and one Undo restores the full clip."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to save a copy of the moment."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p for a quick shareable video export."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the shortened clip. This writes a separate file.")
    ]

    // MEDIA, PROJECTS & EXPORT tutorials
    private static let projectsSteps: [TutorialStep] = [
        .init(.init(.closeProject), "Go to the Project Hub", "This tutorial opened a practice project. Click the project menu at the top left of the preview (it shows the project’s name) and choose Close Project, or press ⌘W. The Project Hub opens."),
        .init(.init(.newProject), "Start a Photo & Video project", "Select Photo & Video if it isn’t already. Then click the arrow beside Choose Photos & Videos… and choose Start Empty. A new project opens on Media."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Add the RAW sample", "Click the highlighted photo under Examples. It joins this project’s library and opens in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to give the photo a look the project will remember."),
        .init(.init(.style, StockLook.richContrast.rawValue), on: "looks", "Apply Rich Contrast", "Click Rich Contrast once. Projects keep every edit with the media list."),
        .init(.init(.saveProject), "Save the project", "Click the project menu at the top left of the preview and choose Save Project…, or press ⌘S. Name the project, choose a folder and click Save."),
        .init(.init(.closeProject), "Close the project", "Click the project menu (it now shows your project’s name) and choose Close Project, or press ⌘W. Saved projects close without a prompt."),
        .init(.init(.openProject), "Reopen it from the Project Hub", "In the Project Hub, click your project under Continue. The photo comes back with Rich Contrast still applied.")
    ]

    private static let copyEditsSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to give the clip a look worth copying."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once to give the clip warmer colours."),
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to copy and paste edits."),
        .init(.init(.copyEdits), on: "media", "Copy the edits", "Under Selection, click Copy Edits (or press ⇧⌘C) to copy this clip’s edits."),
        .init(.init(.select, "3"), on: "media", samples: ["Lavender-Rec709", "Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo"], "Select the clips", "In the Media Tray, command-click the highlighted Lavender · Stereo and Pacific Ocean · Stereo. Lavender · Rec.709 is on screen, so it is selected with them. A plain click only shows a file."),
        .init(.init(.pasteEdits), on: "media", "Paste onto the others", "Under Selection, click Paste Edits (or press ⇧⌘V). Warm is pasted onto both other clips in one step, and one Undo restores them.")
    ]

    private static let findSimilarSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to search your library."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.findSimilar), on: "media", samples: ["Lavender-SLog3-Cine-Derived", "Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo", "Sony-RX100V-Flower"], "Find Similar", "Under Search & Filter, click Find Similar. Apple Vision compares the clip with every file in the library on this Mac and sorts the closest matches first."),
        .init(.init(.clearSimilar), on: "media", "Clear the ranking", "See the other Lavender clips rise to the front of the Media Tray. Then click × on the Similar to… chip to return to your previous sort.")
    ]

    private static let enhanceSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.enhance), on: "media", "Click Enhance", "Click Enhance above the preview (or press E). The first time, a card lists what it will do: click Enhance in the card. It analyses the photo on this Mac and corrects it in one undoable step."),
        .init(.init(.enhanceResult), on: "media", "Fine-tune a result", "In the Enhance popover (click the arrow beside Enhance if it’s closed), untick one correction to switch it off. Tick it again to switch it back on."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let exportSetsSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose what to deliver."),
        .init(.init(.exportSets), on: "export", "Switch to Sets", "In the Export title, click Sets. The Video + Vertical + Poster set renders a YouTube 1080p video, an Instagram Reel and a poster frame from one clip."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export the set", "Click Export Set (3 Outputs). The tutorial finishes when every output is ready.")
    ]

    private static let frameFXSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video clip."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the video sample", "Click Lavender-Rec709 to open it in the viewer."),
        .init(.init(.tab, "video-effects"), "Open Effects", "Click Video in the rail, then Effects, to open Motion & Noise."),
        .init(.init(.motionBlur), on: "video-effects", "Add Motion Blur", "Under Motion & Noise, drag Motion Blur upward (around 50% approximates a 180° shutter). Runs on-device."),
        .init(.init(.previewFrameFX), on: "video-effects", "Preview 2 seconds", "Click Preview 2 s to render and loop a 2-second motion preview around the playhead."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose an upscaling preset."),
        .init(.init(.preset, "youtube-4k"), on: "export", "Choose YouTube 4K", "Click YouTube 4K to target 3840 × 2160 delivery."),
        .init(.init(.enhanceResolution), on: "export", "Enable Enhance Resolution", "Under Size, Format & Framing › Motion & Noise, turn on Enhance Resolution for on-device upscaling."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the enhanced copy. This writes a separate file.")
    ]

    // STYLES & TOUCHUP tutorials
    private static let touchUpSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "touchup"), "Open TouchUp", "Click Styles, then click TouchUp in the Look | TouchUp | Frame title to open Retouch."),
        .init(.init(.startRetouch), on: "touchup", "Start Retouching", "Under Retouch, click Start Retouching. Remove › Spot Heal is ready to use."),
        .init(.init(.retouchHeal), on: "touchup", "Heal a spot", "With Remove › Spot Heal selected, click a speck or blemish on the photo, or brush across a small distraction. Lutty fills it with clean texture from nearby, on this Mac."),
        .init(.init(.sectionCompare), on: "touchup", "Compare before and after", "Click the Before/After icon in the Retouch header (or press \\) to see the photo without your retouch. Click it again to return."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let localBrushSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to open Local Masks."),
        .init(.init(.addBrushMask), on: "looks", "Add a Brush mask", "Under Local Masks, click Add Mask and choose Brush. Painting starts straight away."),
        .init(.init(.brushStroke), on: "looks", "Paint over the flower", "Drag across the flower on the photo. The painted area shows in red; click Subtract and paint to erase any overspill."),
        .init(.init(.localAdjust), on: "looks", "Brighten the painted area", "Under Adjustments › Light, drag Exposure to the right. Only the painted area changes."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let stackLooksSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the Style Library."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once. It is listed at the top of the Style Library."),
        .init(.init(.stackLook, StockLook.richContrast.rawValue), on: "looks", "Stack Rich Contrast", "Hover Rich Contrast and click + Stack to layer it on top of Warm. A plain click would replace Warm instead."),
        .init(.init(.lookStrength), on: "looks", "Set a look’s strength", "At the top of the Style Library, drag a style’s Strength slider to blend it with the other. Undo restores it."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    // PICTURE tutorials (round 2)
    private static let adjustPhotoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles in the rail. Adjustments sits below the Style Library."),
        .init(.init(.autoAdjust), on: "looks", "Click Auto Adjust", "Under Adjustments, click Auto Adjust. Lutty measures the photo on this Mac and sets Exposure, Warmth & Tint, Brilliance and tone in one undoable step. Every value stays editable."),
        .init(.init(.adjustLight), on: "looks", "Fine-tune the light", "Under Adjustments › Light, drag Exposure, Highlights or Shadows. For example, drag Highlights left to keep detail in the bright petals. Double-click a slider to reset it."),
        .init(.init(.adjustColour), on: "looks", "Fine-tune the colour", "Under Adjustments › Colour, drag Warmth for a warmer or cooler photo, or Saturation for stronger or softer colours."),
        .init(.init(.sectionCompare), on: "looks", "Compare before and after", "Click the Before/After icon in the Adjustments header to see the photo without your adjustments. Click it again to return."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let customStyleSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles in the rail to open Adjustments."),
        .init(.init(.adjustColour), on: "looks", "Warm the photo", "Under Adjustments › Colour, drag Warmth to the right. Change Saturation or any Light slider too if you like: they are all saved together."),
        .init(.init(.saveCustomStyle), on: "looks", "Save as Custom Style", "At the bottom of Adjustments, click Save as Custom Style…, type a name such as My Warm Look, and click Save Custom Style. It joins your Style Library for every file."),
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to pick another file."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Load the sample video", "Click the highlighted Lavender sample to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to find your new style."),
        .init(.init(.applyCustomStyle), on: "looks", "Apply your style", "In the Style Library, click the style you saved. It is listed straight after Original, or click Custom above the styles. One Undo removes it.")
    ]

    private static let straightenLensSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "picture"), "Open Frame", "Click Styles in the rail, then click Frame in the Look | TouchUp | Frame title."),
        .init(.init(.straighten), on: "picture", "Straighten the picture", "Under Crop & Framing, drag Straighten a degree or two. The crop shrinks so no empty corners show, and each drag is one undo step."),
        .init(.init(.perspective), on: "picture", "Correct the perspective", "Under Perspective & Lens › Perspective, drag Vertical to straighten lines that lean together, or Horizontal to square off an angled view."),
        .init(.init(.lensCorrection), on: "picture", "Correct the lens", "Under Lens Correction, turn on Remove Optical Vignetting to brighten darkened corners, or drag Distortion to straighten curved lines."),
        .init(.init(.sectionCompare), on: "picture", "Compare before and after", "Click the Before/After icon in the Perspective & Lens header to see the photo without these corrections. Click it again to return."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed 4:5 for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Files at the top of Export and choose Current file."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    // Whole-job scenario tutorials
    private static let trimAndSendSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click Media in the rail (or press ⌘1) to find the sample clip."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Open the sample clip", "Click the highlighted Lavender clip under Examples. On your own clips, drop a file on the window or press ⇧⌘I."),
        .init(.init(.trimStart), on: "media", "Trim the start", "Click the timeline ruler where the good part begins and press Q to trim everything before the playhead — or drag the shot’s left edge right."),
        .init(.init(.trimEnd), on: "media", "Trim the end", "Click further along the ruler where it should end and press W to trim everything after the playhead — or drag the shot’s right edge left."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles in the rail (or press ⌘2) to give the clip a look."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once to give the clip warmer colour. Hold ⇧` to compare before and after."),
        .init(.init(.copyForWhatsApp), on: "looks", "Copy for WhatsApp", "Press ⇧⌘E, or right-click the clip in the Media Tray and choose Copy for WhatsApp. Lutty makes a separate MP4 and copies it. Then press ⌘V in the chat.")
    ]

    private static let snapAndSendSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media (no camera needed)", "Click Media (or press ⌘1) to practise without a camera. With a Sony camera or card connected, press ⇧⌘K for Camera instead."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", samples: ["Sony-RX100V-Flower"], "Open the Sony RAW sample", "Click the highlighted Sony RX100 V RAW photo under Examples. On the Camera page, your newest photo opens first by itself."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles in the rail (or press ⌘2) to give the photo a look."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once. On the Camera page your last look is already on, ↑ and ↓ switch looks, and A toggles Auto Adjust."),
        .init(.init(.tab, "picture"), "Open Frame", "Click Frame in the Look | TouchUp | Frame title (or press ⌃3) to crop the photo."),
        .init(.init(.crop, FrameCrop.portrait.rawValue), on: "picture", "Choose a 4:5 crop", "Click 4:5 under Aspect Ratio. It applies in one click; click Edit Crop (or press C) when you want to reframe by hand."),
        .init(.init(.copyForWhatsApp), on: "picture", "Copy for WhatsApp", "Press ⇧⌘E, or right-click the photo in the Media Tray and choose Copy for WhatsApp. Lutty makes a separate JPEG without the location and copies it. Then press ⌘V in the chat. On the Camera page, press ⌘C instead.")
    ]

    private static let teachLiveSteps: [TutorialStep] = [
        .init(.init(.tab, "record"), "Open Stream", "This is your own setup — what you choose here is kept. Click Stream in the rail (or press ⌘5). This guide never goes on air or starts a recording on its own, and needs no camera or microphone."),
        .init(.init(.streamConnectApp), on: "record", "Choose your meeting app", "This is your own setup, and what you choose is kept. This guide never goes on air or records. Under Connect to…, choose Zoom, Microsoft Teams, Google Meet or Slack huddles (or re-choose your current one / click Skip Step to keep it). In Zoom, leave \"Optimize for video clip\" off when sharing code or a screen — turn it on only for a full-screen video clip."),
        .init(.init(.streamDisplayPreset), on: "record", "Check Output Display", "Under Output Display, choose Full HD (1920×1080) or HD (1280×720) — or re-choose your current preset / click Skip Step to keep it. Full HD keeps 14-point code readable in Screen layout (use about 18-point beside a camera). Automatic (Virtual Display) falls back to a second monitor or Output Window."),
        .init(.init(.streamSafeArea), on: "record", "Check the Safe Area guide", "Click Safe Area in the top strip (or toggle Show safe-area guide) to preview 5% and 10% margins so faces and code stay clear of meeting buttons — or click Skip Step if you already like how it’s set. Preview-only; never sent on air."),
        .init(.init(.streamLayout), on: "record", "Check your layouts", "Press 1–9 (or open Layout in the top strip) to try Presenter (1), Side by Side (3) and Screen (4) — or re-choose your current layout / click Skip Step to keep it. While live in another app, live keys ⌃⌥1–9 switch layouts without leaving your editor."),
        .init(.init(.streamFocus), on: "record", "Try cycling focus", "Press N (or click Focus in the top strip) to cycle which source leads the layout — or click Skip Step to leave it as it is. While live in another app, ⌃⌥⇥ cycles focus and ⌃⌥M marks a moment for after class."),
        .init(.init(.streamRecordToo), on: "record", "Record while on air (optional)", "Under Layout & Recording, toggle Record while on air if you want Lutty to record each source to its own file when you later go on air — or click Skip Step to keep your current setting. When you are ready to rehearse or teach, press Go On Air at the top of Stream.")
    ]

    private static let flyPickShareSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media (no drone needed)", "Click Media (or press ⌘1) to practise on a sample. With a drone on a cable, or its card in a reader, press ⇧⌘K for Camera instead, choose a flight with ← and →, and press ↩ to open it in Lutty."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Pacific-Arena-Cove-Stereo"], "Open the sample clip", "Click the highlighted Pacific Ocean clip under Examples. It stands in for your flight."),
        .init(.init(.trimStart), on: "media", "Trim to where it gets good", "Click the timeline ruler where the best part begins and press Q. Everything before the playhead goes."),
        .init(.init(.trimEnd), on: "media", "Trim the end", "Click where the best part ends and press W. Keep it short: WhatsApp files aim for 16 MB, so a long clip is squeezed harder."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles in the rail (or press ⌘2). A flight opened from Camera starts here."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once. Hold ⇧` to compare before and after."),
        .init(.init(.tab, "video-effects"), "Check the steadying", "Click Video in the rail, then Effects. For a clip your drone has steadied, Stabilisation says “Already stabilised by the drone. Doing it again crops the picture and can add wobble.” Leave it off."),
        .init(.init(.copyForWhatsApp), on: "video-effects", "Copy for WhatsApp", "Press ⇧⌘E, or right-click the clip in the Media Tray and choose Copy for WhatsApp. Lutty makes a separate MP4 and copies it. Then press ⌘V in the chat.")
    ]

    private static let shareToPostSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click Media in the rail (or press ⌘1). For a clip you have already sent, open the project you edited it in: its trim and look are still there."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Lavender-Rec709"], "Open the clip", "Click the highlighted Lavender clip under Examples. It stands in for the clip you sent."),
        .init(.init(.tab, "picture"), "Open Frame", "Click Styles in the rail, then Frame in the Look | TouchUp | Frame title (or press ⌘2, then ⌃3)."),
        .init(.init(.crop, FrameCrop.vertical.rawValue), on: "picture", "Choose 9:16", "Click 9:16 under Aspect Ratio, the shape of a Reel. It applies in one click and changes neither the trim nor the look."),
        .init(.init(.applyCrop), on: "picture", "Check the crop", "Click Edit Crop (or press C) and drag the crop over what matters. Then press ↩ or click Apply Crop."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the rail (or press ⌘9)."),
        .init(.init(.preset, "instagram-reel"), on: "export", "Choose Reel", "Click Reel under Social & Messaging, for a 1080 × 1920 MP4."),
        .init(.init(.reelCover), on: "export", "Choose the cover", "Click the timeline ruler at a good frame. Then click Use This Frame under Size, Format & Framing › Reel Cover."),
        .init(.init(.copyCaption), on: "export", "Write the caption", "Under Post Notes, type a caption, then click Copy Caption. It is ready to paste here, or on your iPhone with Universal Clipboard."),
        .init(.init(.export), on: "export", "Export the Reel", "Click Export (or press ⌘↩). Lutty makes the Reel from the original file, never from the WhatsApp copy, and saves the cover beside it."),
        .init(.init(.revealExport), on: "export", "Show in Finder", "Click Show in Finder on the finished export card. The Reel is selected, with its cover beside it, ready to post.")
    ]

    private static let dayOutToPostSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media (no camera needed)", "Click Media (or press ⌘1) to practise on bundled samples. With a Sony camera, card or iPhone, press ⇧⌘K for Camera instead."),
        .init(.init(.cull, "enter"), on: "media", samples: ["Sony-RX100V-Flower", "Lavender-Rec709", "Pacific-Arena-Cove-Stereo"], "Enter Cull", "Press ⌥C (or click Cull in the Media title). Lutty groups bursts and flags blurred shots so you can pick the best quickly."),
        .init(.init(.mark, MediaMark.pick.rawValue), on: "media", "Give five stars", "Press P (or 5) to keep a shot you like, or X to reject it. Cull moves straight to the next one."),
        .init(.init(.tab, "looks"), "Open Styles", "Press ⌘2 (or click Styles) to set the look on one shot first."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once. Next you will match the rest of the set to this shot."),
        .init(.init(.tab, "batch"), "Open Batch", "Press ⌘7 (or click Batch) to bring the other shots in line with it."),
        .init(.init(.select, "3"), on: "batch", samples: ["Sony-RX100V-Flower", "Lavender-Rec709", "Pacific-Arena-Cove-Stereo"], "Select the set", "Press ⌥⌘A to select every shown sample, or Command-click the three highlighted ones in the Media Tray."),
        .init(.init(.applyKind, "Match"), on: "batch", "Choose Match", "Under Apply, click Match. It compares each selected shot against the one on screen."),
        .init(.init(.apply), on: "batch", "Match the other shots", "Press ⌘↩ or click Match 2 Files. Their light and colour line up with your chosen shot; one Undo restores them."),
        .init(.init(.tab, "export"), "Open Export", "Press ⌘9 (or click Export) to turn the set into a carousel."),
        .init(.init(.exportCarousel), on: "export", "Switch to Carousel", "Press ⌃2 (or click Carousel in the Export title). Carousel sets every slide to one frame size and numbers them in order."),
        .init(.init(.reorderCarousel), on: "export", "Order the slides", "Drag a slide in the strip to change the order, or click one and press ⌥← or ⌥→. Slide 01 is your cover."),
        .init(.init(.export), on: "export", "Export the carousel", "Press ⌘↩ or click Export Carousel (3 Slides). Lutty saves numbered 4:5 slides in one folder, with location left out.")
    ]

    private static let oneVideoManyClipsSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click Media (or press ⌘1) to trim a clip before putting your Reel together."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", samples: ["Pacific-Arena-Cove-Stereo"], "Open a clip", "Click the highlighted Pacific Ocean clip under Examples. Any trim you make here carries straight into the Reel."),
        .init(.init(.trimStart), on: "media", "Trim to where it gets good", "Click the timeline ruler where the best part starts and press Q — or drag the shot’s left edge right."),
        .init(.init(.trimEnd), on: "media", "Trim the end", "Click where that part ends and press W — or drag the shot’s right edge left."),
        .init(.init(.tab, "unify"), "Open Reel", "Press ⌘6 (or click Reel in the rail) to put several clips into one video."),
        .init(.init(.reelAdd, "3"), on: "unify", samples: ["Pacific-Arena-Cove-Stereo", "Lavender-Rec709", "Lavender-Stereo-Demo"], "Add your clips", "Click the three highlighted clips in the Media Tray. Each click adds a clip to the end of the Reel; clicking again removes it."),
        .init(.init(.reelStyle, "highlights"), on: "unify", "Choose a template", "Under Template, click Highlights for brisk pacing and punchy colour. Use Pacing below whenever you want longer or shorter shots."),
        .init(.init(.reelReorder), on: "unify", "Put the shots in order", "Drag any shot left or right on the Reel timeline — or select a shot and click Earlier or Later above it."),
        .init(.init(.reelSwap), on: "unify", samples: ["Lavender-SLog3-Cine-Derived"], "Swap one clip", "Select a shot on the timeline and press ⌫ (or click Remove) — the original file stays untouched. Then click the highlighted clip in the Media Tray to add it in its place."),
        .init(.init(.reelTransition), on: "unify", "Set the transition", "Under Transitions and Motion, choose a Transition (such as Dissolve or Cut) or drag Transition length."),
        .init(.init(.reelAudio), on: "unify", "Check the sound", "Under Audio, set Original sound (Keep or Mute), turn on Normalise loudness, adjust Noise reduction or choose a Soundtrack."),
        .init(.init(.reelDraft), on: "unify", "Play the preview", "Press Space (or click Play) to watch and hear the Reel from start to finish before exporting."),
        .init(.init(.reelExport), on: "unify", "Export the Reel", "Click Export Reel (or press ⌘E) to render your MP4. The tutorial finishes when the file is ready.")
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

    /// Validates that every guide's metadata, steps, target pages, typed action values, samples, and Help topic links resolve cleanly.
    public static func checkIntegrity(guides: [TutorialGuide] = allCases) -> [TutorialCheckProblem] {
        var problems: [TutorialCheckProblem] = []
        let helpTopicIDs = Set(HelpTopic.allHelpTopics.map(\.id))
        for guide in guides {
            problems.append(contentsOf: checkGuideIntegrity(
                guideID: guide.rawValue,
                title: guide.title,
                subtitle: guide.subtitle,
                recap: guide.recap,
                steps: guide.steps
            ))
            if let topicID = guide.helpTopicID, !helpTopicIDs.contains(topicID) {
                problems.append(.init(guide: guide.rawValue, message: "Unknown helpTopicID '\(topicID)'."))
            }
        }
        if guides.count == allCases.count {
            for topic in HelpTopic.allHelpTopics {
                if let tutorialID = topic.tutorialID, TutorialGuide(rawValue: tutorialID) == nil {
                    problems.append(.init(guide: tutorialID, message: "Help topic '\(topic.id)' references unknown tutorialID '\(tutorialID)'."))
                }
            }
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
            // STYLES & TOUCHUP tutorials
            case .stackLook:
                guard let raw = value, StockLook(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown stock look '\(value ?? "<nil>")'."))
                    continue
                }
            case .startRetouch, .retouchHeal, .sectionCompare, .addBrushMask, .brushStroke, .localAdjust, .lookStrength:
                break
            // VIDEO, AUDIO & TEXT tutorials
            case .addText:
                guard let raw = value, TextPreset(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown text preset '\(value ?? "<nil>")'."))
                    continue
                }
            case .addVideoFX:
                guard let raw = value, VideoFXKind(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown video FX '\(value ?? "<nil>")'."))
                    continue
                }
            case .audioDenoise, .audioRumble, .audioNormalize, .editText, .moveText, .textTiming, .videoFXIntensity:
                break
            // VIDEO tutorials (round 2)
            case .addTransition:
                guard let raw = value, TimelineTransitionKind(rawValue: raw) != nil else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown transition '\(value ?? "<nil>")'."))
                    continue
                }
            case .clipMotionPreset:
                // Follow Subject needs a tracked subject first, and None removes motion, so neither can be a step.
                guard let raw = value, let preset = ClipMotionPreset(rawValue: raw), preset != .none, preset != .followSubject else {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Unknown clip motion preset '\(value ?? "<nil>")'."))
                    continue
                }
            case .transitionDuration, .clipMotionKeyframe, .addMoment, .keepOnlyMoments:
                break
            // MEDIA, PROJECTS & EXPORT tutorials
            case .closeProject, .newProject, .saveProject, .openProject, .copyEdits, .pasteEdits,
                 .findSimilar, .clearSimilar, .enhance, .enhanceResult, .exportSets:
                break
            // PICTURE tutorials (round 2)
            case .autoAdjust, .adjustLight, .adjustColour, .straighten, .perspective, .lensCorrection,
                 .saveCustomStyle, .applyCustomStyle:
                break
            // Whole-job scenario tutorials
            case .trimStart, .trimEnd, .revealExport,
                 .streamConnectApp, .streamDisplayPreset, .streamSafeArea, .streamLayout, .streamFocus, .streamRecordToo,
                 .copyForWhatsApp, .reelCover, .copyCaption,
                 .exportCarousel, .reorderCarousel, .reelReorder, .reelSwap, .reelTransition, .reelAudio:
                if let stray = value {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Action '\(step.action.kind.rawValue)' must not carry a value ('\(stray)')."))
                }
                if step.action.kind == .revealExport,
                   !steps[..<index].contains(where: { $0.action.kind == .export }) {
                    problems.append(.init(guide: guideID, step: stepNumber, message: "Action 'reveal-export' requires an earlier 'export' step."))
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
