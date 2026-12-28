import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Role assigned to a detected or hand-drawn region inside a single pre-composited recording (Plan 81).
public enum CompositeRegionRole: String, Codable, CaseIterable, Hashable, Sendable {
    case screen
    case camera
    case content
    case ignore

    /// Maps visual region roles to `CompositeSourceRole`, returning `nil` for `.ignore`.
    public var sourceRole: CompositeSourceRole? {
        switch self {
        case .screen: .screen
        case .camera: .camera
        case .content: .content
        case .ignore: nil
        }
    }
}

/// Integer pixel dimensions of a region or frame.
public struct CompositePixelSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public var cgSize: CGSize {
        CGSize(width: width, height: height)
    }
}

/// One detected or user-edited region inside a recording stretch.
public struct CompositeDetectedRegion: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var role: CompositeRegionRole
    public var rect: CompositeRect
    public var pixelSize: CompositePixelSize
    public var confidence: Double
    public var label: String?
    public var isPresenter: Bool

    public init(
        id: String,
        role: CompositeRegionRole,
        rect: CompositeRect,
        pixelSize: CompositePixelSize = CompositePixelSize(width: 0, height: 0),
        confidence: Double = 1.0,
        label: String? = nil,
        isPresenter: Bool = false
    ) {
        self.id = id
        self.role = role
        self.rect = rect
        self.pixelSize = pixelSize
        self.confidence = confidence
        self.label = label
        self.isPresenter = isPresenter
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case rect
        case pixelSize
        case confidence
        case label
        case isPresenter
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.role = try container.decode(CompositeRegionRole.self, forKey: .role)
        self.rect = try container.decode(CompositeRect.self, forKey: .rect)
        self.pixelSize = try container.decodeIfPresent(CompositePixelSize.self, forKey: .pixelSize)
            ?? CompositePixelSize(width: 0, height: 0)
        self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0
        self.label = try container.decodeIfPresent(String.self, forKey: .label)
        self.isPresenter = try container.decodeIfPresent(Bool.self, forKey: .isPresenter) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(rect, forKey: .rect)
        try container.encode(pixelSize, forKey: .pixelSize)
        try container.encode(confidence, forKey: .confidence)
        try container.encodeIfPresent(label, forKey: .label)
        if isPresenter {
            try container.encode(true, forKey: .isPresenter)
        }
    }
}

/// One contiguous time range within a recording during which the layout remained stable.
public struct CompositeRegionStretch: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var regions: [CompositeDetectedRegion]
    /// True when Lutty is unsure of the layout here (transition gap, unreadable frame, single-sample layout,
    /// or a newly added section).
    public var isUnsure: Bool
    /// Saved review state for this stretch when reconstructed from or written to a project (`nil` = fresh detection).
    public var review: CompositeRegionStretchState.Review?
    /// Confirmed presenter camera ID ("This Is Me") in this stretch, if any.
    public var confirmedCameraID: String?
    /// Screen ID explicitly chosen with "Show Screen" in this stretch, if any.
    public var shownScreenID: String?
    /// Optional plain note explaining why this stretch was flagged (e.g. `"Layout changed"`).
    public var note: String?
    /// Optional explicit identifier for a user-added missed section (e.g. `"missed-1"`).
    public var sectionID: String?

    public init(
        id: String,
        startSeconds: Double,
        endSeconds: Double,
        regions: [CompositeDetectedRegion],
        isUnsure: Bool = false,
        review: CompositeRegionStretchState.Review? = nil,
        confirmedCameraID: String? = nil,
        shownScreenID: String? = nil,
        note: String? = nil,
        sectionID: String? = nil
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.regions = regions
        self.isUnsure = isUnsure
        self.review = review
        self.confirmedCameraID = confirmedCameraID
        self.shownScreenID = shownScreenID
        self.note = note
        self.sectionID = sectionID
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case startSeconds
        case endSeconds
        case regions
        case isUnsure
        case review
        case confirmedCameraID
        case shownScreenID
        case note
        case sectionID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.startSeconds = try container.decode(Double.self, forKey: .startSeconds)
        self.endSeconds = try container.decode(Double.self, forKey: .endSeconds)
        self.regions = try container.decode([CompositeDetectedRegion].self, forKey: .regions)
        self.isUnsure = try container.decodeIfPresent(Bool.self, forKey: .isUnsure) ?? false
        self.review = try container.decodeIfPresent(CompositeRegionStretchState.Review.self, forKey: .review)
        self.confirmedCameraID = try container.decodeIfPresent(String.self, forKey: .confirmedCameraID)
        self.shownScreenID = try container.decodeIfPresent(String.self, forKey: .shownScreenID)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
        self.sectionID = try container.decodeIfPresent(String.self, forKey: .sectionID)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(startSeconds, forKey: .startSeconds)
        try container.encode(endSeconds, forKey: .endSeconds)
        try container.encode(regions, forKey: .regions)
        if isUnsure {
            try container.encode(true, forKey: .isUnsure)
        }
        try container.encodeIfPresent(review, forKey: .review)
        try container.encodeIfPresent(confirmedCameraID, forKey: .confirmedCameraID)
        try container.encodeIfPresent(shownScreenID, forKey: .shownScreenID)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encodeIfPresent(sectionID, forKey: .sectionID)
    }
}

/// Complete detection output returned by `CompositeRegions.analyze(...)` and `CompositeAnalysis.detectRegions(...)`.
public struct CompositeRegionDetectionResult: Codable, Equatable, Hashable, Sendable {
    public var recordingPath: String
    public var frameWidth: Int
    public var frameHeight: Int
    public var durationSeconds: Double
    public var sampleCount: Int
    public var stretches: [CompositeRegionStretch]
    public var silenceTrimStart: Double?
    public var silenceTrimEnd: Double?
    public var hasAudio: Bool
    /// Contiguous time ranges in the recording that were successfully decoded and checked.
    public var checkedRanges: [CompositeCheckedTimeRange]
    /// Number of frames that received full Vision face/text and panel analysis (optional metadata).
    public var fullAnalysisCount: Int?

    public var naturalSize: CGSize {
        CGSize(width: frameWidth, height: frameHeight)
    }

    public init(
        recordingPath: String,
        frameWidth: Int,
        frameHeight: Int,
        durationSeconds: Double,
        sampleCount: Int,
        stretches: [CompositeRegionStretch],
        silenceTrimStart: Double? = nil,
        silenceTrimEnd: Double? = nil,
        hasAudio: Bool = true,
        checkedRanges: [CompositeCheckedTimeRange] = [],
        fullAnalysisCount: Int? = nil
    ) {
        self.recordingPath = recordingPath
        self.frameWidth = max(0, frameWidth)
        self.frameHeight = max(0, frameHeight)
        self.durationSeconds = max(0, durationSeconds)
        self.sampleCount = max(0, sampleCount)
        self.stretches = stretches
        self.silenceTrimStart = silenceTrimStart
        self.silenceTrimEnd = silenceTrimEnd
        self.hasAudio = hasAudio
        self.checkedRanges = checkedRanges
        self.fullAnalysisCount = fullAnalysisCount
    }

    private enum CodingKeys: String, CodingKey {
        case recordingPath
        case frameWidth
        case frameHeight
        case durationSeconds
        case sampleCount
        case stretches
        case silenceTrimStart
        case silenceTrimEnd
        case hasAudio
        case checkedRanges
        case fullAnalysisCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.recordingPath = try container.decode(String.self, forKey: .recordingPath)
        self.frameWidth = max(0, try container.decode(Int.self, forKey: .frameWidth))
        self.frameHeight = max(0, try container.decode(Int.self, forKey: .frameHeight))
        self.durationSeconds = max(0, try container.decode(Double.self, forKey: .durationSeconds))
        self.sampleCount = max(0, try container.decode(Int.self, forKey: .sampleCount))
        self.stretches = try container.decode([CompositeRegionStretch].self, forKey: .stretches)
        self.silenceTrimStart = try container.decodeIfPresent(Double.self, forKey: .silenceTrimStart)
        self.silenceTrimEnd = try container.decodeIfPresent(Double.self, forKey: .silenceTrimEnd)
        self.hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? true
        self.checkedRanges = try container.decodeIfPresent([CompositeCheckedTimeRange].self, forKey: .checkedRanges) ?? []
        self.fullAnalysisCount = try container.decodeIfPresent(Int.self, forKey: .fullAnalysisCount)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(recordingPath, forKey: .recordingPath)
        try container.encode(frameWidth, forKey: .frameWidth)
        try container.encode(frameHeight, forKey: .frameHeight)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encode(stretches, forKey: .stretches)
        try container.encodeIfPresent(silenceTrimStart, forKey: .silenceTrimStart)
        try container.encodeIfPresent(silenceTrimEnd, forKey: .silenceTrimEnd)
        try container.encode(hasAudio, forKey: .hasAudio)
        if !checkedRanges.isEmpty {
            try container.encode(checkedRanges, forKey: .checkedRanges)
        }
        try container.encodeIfPresent(fullAnalysisCount, forKey: .fullAnalysisCount)
    }
}

/// One-click clean-up presets for Single-Recording Composite projects (Plan 81).
public enum CompositeCleanupPreset: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case tidy = "tidy"
    case presenter = "presenter"
    case screenOnly = "screen-only"
    case talkingHead = "talking-head"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tidy: "Tidy"
        case .presenter: "Presenter"
        case .screenOnly: "Screen only"
        case .talkingHead: "Talking head"
        }
    }

    public var summary: String {
        switch self {
        case .tidy:
            "Crops to the shared screen and presenter, drops chrome and other participants, trims silence, and cleans the voice."
        case .presenter:
            "Screen in a panel, presenter as a circle, and an opening title card."
        case .screenOnly:
            "The shared screen full-frame, ready for focus zoom."
        case .talkingHead:
            "The presenter's region full-frame for stretches with no screen share."
        }
    }
}

/// One recognized text observation from a sampled frame (top-left normalized `0...1` coordinates).
public struct CompositeRegionOCRText: Codable, Equatable, Hashable, Sendable {
    public var text: String
    public var rect: CompositeRect
    public var confidence: Double

    public init(text: String, rect: CompositeRect, confidence: Double = 1.0) {
        self.text = text
        self.rect = rect
        self.confidence = confidence
    }
}

/// One face observation from a sampled frame (top-left normalized `0...1` coordinates).
public struct CompositeRegionFaceObservation: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    public var confidence: Double

    public init(rect: CompositeRect, confidence: Double = 1.0) {
        self.rect = rect
        self.confidence = confidence
    }
}

/// Image statistics measured inside one candidate panel.
public struct CompositeRegionPanelMetrics: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    /// Fraction (`0...1`) of low-gradient flat interior pixels (high for slides/UI/screens).
    public var flatness: Double
    /// Fraction (`0...1`) of sharp high-contrast edges (high for text/UI).
    public var edgeSharpness: Double
    /// Mid-frequency organic texture score (`0...1`, high for live webcam footage).
    public var textureEnergy: Double

    public init(
        rect: CompositeRect,
        flatness: Double = 0,
        edgeSharpness: Double = 0,
        textureEnergy: Double = 0
    ) {
        self.rect = rect
        self.flatness = flatness
        self.edgeSharpness = edgeSharpness
        self.textureEnergy = textureEnergy
    }
}

/// Small 8×8 colour thumbnail (red, green, blue) for one candidate panel, used to detect when a different person replaces a tile
/// whose name label disappeared.
public struct CompositeRegionTileThumbnail: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    public var colours: [UInt8]

    public init(rect: CompositeRect, colours: [UInt8]) {
        self.rect = rect
        self.colours = colours
    }
}

/// An area that changed since an earlier frame.
public struct CompositeRegionChangedArea: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    /// The share of the frame that changed here.
    public var share: Double
    /// Whether it may be a person's tile that appeared or went away.
    public var isTile: Bool
    /// Whether movement goes on here, so nobody can tell whether a tile appears.
    public var isMovement: Bool

    public init(rect: CompositeRect, share: Double, isTile: Bool, isMovement: Bool = false) {
        self.rect = rect
        self.share = share
        self.isTile = isTile
        self.isMovement = isMovement
    }
}

/// Pure media-free measurements extracted from one sampled frame of a recording.
public struct CompositeRegionSampleObservation: Codable, Equatable, Hashable, Sendable {
    public var timeSeconds: Double
    public var rowEdgeProfile: [Double]
    public var colEdgeProfile: [Double]
    public var rowFlatnessProfile: [Double]
    public var colFlatnessProfile: [Double]
    public var faces: [CompositeRegionFaceObservation]
    public var ocrTexts: [CompositeRegionOCRText]
    public var panelMetrics: [CompositeRegionPanelMetrics]
    /// Optional pre-segmented 2D panels (e.g. from local per-strip gap scans in `CompositeAnalysis`).
    public var predetectedPanels: [CompositeRect]?
    /// Optional tiny per-panel colour thumbnails for person-change checks when name labels disappear.
    public var tileThumbnails: [CompositeRegionTileThumbnail]
    /// Everything that changed by this frame, if a tile may have appeared or gone away.
    public var changedAreas: [CompositeRegionChangedArea]

    public init(
        timeSeconds: Double,
        rowEdgeProfile: [Double] = [],
        colEdgeProfile: [Double] = [],
        rowFlatnessProfile: [Double] = [],
        colFlatnessProfile: [Double] = [],
        faces: [CompositeRegionFaceObservation] = [],
        ocrTexts: [CompositeRegionOCRText] = [],
        panelMetrics: [CompositeRegionPanelMetrics] = [],
        predetectedPanels: [CompositeRect]? = nil,
        tileThumbnails: [CompositeRegionTileThumbnail] = [],
        changedAreas: [CompositeRegionChangedArea] = []
    ) {
        self.timeSeconds = timeSeconds
        self.rowEdgeProfile = rowEdgeProfile
        self.colEdgeProfile = colEdgeProfile
        self.rowFlatnessProfile = rowFlatnessProfile
        self.colFlatnessProfile = colFlatnessProfile
        self.faces = faces
        self.ocrTexts = ocrTexts
        self.panelMetrics = panelMetrics
        self.predetectedPanels = predetectedPanels
        self.tileThumbnails = tileThumbnails
        self.changedAreas = changedAreas
    }
}

/// Warning emitted when a layout enlarges a carved region or zoomed focus crop past the quality threshold (default `1.5×`).
public struct CompositeRegionResolutionWarning: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sceneID: String
    public var sourceID: String
    public var slotRole: CompositeSlotRole
    public var sourcePixelSize: CompositePixelSize
    public var targetPixelSize: CompositePixelSize
    public var scaleFactor: Double
    public var message: String

    public init(
        id: String,
        sceneID: String,
        sourceID: String,
        slotRole: CompositeSlotRole,
        sourcePixelSize: CompositePixelSize,
        targetPixelSize: CompositePixelSize,
        scaleFactor: Double,
        message: String
    ) {
        self.id = id
        self.sceneID = sceneID
        self.sourceID = sourceID
        self.slotRole = slotRole
        self.sourcePixelSize = sourcePixelSize
        self.targetPixelSize = targetPixelSize
        self.scaleFactor = scaleFactor
        self.message = message
    }
}

/// One concrete privacy issue found in a Composite project.
public struct CompositePrivacyIssue: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        /// Hide Participants is on, and a video in the project has no regions yet.
        case missingRegions = "missing-regions"
        /// Hide Participants is off, and a person, name tile, chat or other panel may show.
        case visibleRegion = "visible-region"
        /// A stretch is not checked yet and is covered until the user chooses what to show or keep covered.
        case needsReview = "needs-review"
        /// Part or all of a recording was not looked at by region detection.
        case uncheckedRange = "unchecked-range"
    }

    public struct CameraOption: Codable, Equatable, Hashable, Identifiable, Sendable {
        public var id: String
        public var label: String

        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    public var id: String
    public var kind: Kind
    public var startSeconds: Double
    public var endSeconds: Double?
    public var message: String
    public var sourcePath: String?
    public var regionID: String?
    /// True only when a screen region was found in this stretch and can be shown with Show Screen.
    public var canShowScreen: Bool
    /// Source ID of the screen found in this stretch, when `canShowScreen` is true.
    public var screenSourceID: String?
    /// Cameras found in this stretch that the user can confirm with This Is Me.
    public var cameraOptions: [CameraOption]

    public init(
        id: String,
        kind: Kind,
        startSeconds: Double,
        endSeconds: Double? = nil,
        message: String,
        sourcePath: String? = nil,
        regionID: String? = nil,
        canShowScreen: Bool = false,
        screenSourceID: String? = nil,
        cameraOptions: [CameraOption] = []
    ) {
        self.id = id
        self.kind = kind
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.message = message
        self.sourcePath = sourcePath
        self.regionID = regionID
        self.canShowScreen = canShowScreen
        self.screenSourceID = screenSourceID
        self.cameraOptions = cameraOptions
    }
}

/// How the person checks off one or all privacy items: keep covered, show only the found screen, or keep all covered.
public enum CompositePrivacyReviewAction: String, Codable, CaseIterable, Hashable, Sendable {
    case keepCovered = "keep-covered"
    case showScreen = "show-screen"
    case keepAllCovered = "keep-all-covered"
}

/// Export refusal produced when Hide Participants is on and unchecked or unsure parts remain in the exported range.
public struct CompositeExportPrivacyBlocker: Equatable, Hashable, Sendable {
    public let issues: [CompositePrivacyIssue]
    public let firstIssue: CompositePrivacyIssue
    public let message: String

    public var count: Int { issues.count }

    public init(issues: [CompositePrivacyIssue], firstIssue: CompositePrivacyIssue, message: String) {
        self.issues = issues
        self.firstIssue = firstIssue
        self.message = message
    }
}

/// Thrown by `CompositeRender.export` when Hide Participants is on and unchecked or unsure parts remain.
public struct CompositeExportPrivacyRefusedError: LocalizedError, Equatable, Sendable {
    public let blocker: CompositeExportPrivacyBlocker

    public init(blocker: CompositeExportPrivacyBlocker) {
        self.blocker = blocker
    }

    public var errorDescription: String? { blocker.message }
}

/// Pure, media-free Single-Recording Composite region detection, stretch splitting, privacy check,
/// resolution warning, and clean-up preset engine (Plan 81).
public enum CompositeRegions {
    /// Minimum fraction of the frame required before Lutty trusts a panel as a shared screen without asking.
    public static let minimumConfidentScreenArea: Double = 0.25
    /// Minimum classification confidence required before Lutty shows a shared screen while Hide Participants is on.
    public static let minimumConfidentScreenConfidence: Double = 0.70

    private static let uiChromeKeywords: Set<String> = [
        "mute", "unmute", "start video", "stop video", "share", "share screen",
        "stop share", "participants", "chat", "record", "reactions", "more",
        "leave", "end", "apps", "whiteboards", "security", "view", "gallery",
        "speaker", "fullscreen", "exit", "raise hand", "captions", "audio",
        "video", "settings", "mic", "camera", "present", "presenting", "you are screen sharing",
    ]

    private static let chatPanelHeaderKeywords: [String] = [
        "chat", "messages", "in-call messages", "participants", "people",
        "waiting room", "q&a", "questions", "attendees",
    ]

    private static let participantStatusKeywords: Set<String> = [
        "muted", "unmuted", "connecting", "connecting...", "reconnecting", "reconnecting...",
        "talking", "speaking", "host", "co-host", "cohost", "you", "me",
        "camera off", "video off", "mic off", "audio off", "raised hand", "hand raised",
        "on hold", "away", "offline", "joining", "joining...",
    ]

    private static let chatBodyIndicators: [String] = [
        "to everyone", "direct message", "type message here", "send a message",
        "everyone:", "(direct message)", "(privately)",
    ]

    private static let genericRegionPrefixes: [String] = [
        "camera", "screen", "content", "ignore", "name tile", "toolbar", "label",
        "chat", "participants", "presenter", "other participant", "unsure", "section",
        "shared screen", "uncertain screen", "unconfirmed person",
    ]

    /// Generic labels that must never carry "This Is Me" across stretches.
    private static let genericParticipantNames: Set<String> = [
        "host", "co-host", "cohost", "you", "me", "guest", "user", "participant",
        "attendee", "speaker", "presenter", "admin", "moderator", "iphone", "ipad",
        "macbook", "mac", "android", "pixel", "galaxy", "phone", "zoom", "zoom user",
        "teams", "meet", "recording", "meeting", "unknown", "anonymous", "room",
        "conference room", "caller", "call-in user", "owner", "teacher", "student",
    ]

    /// Returns `true` when a `.screen` region is large, wide, and confident enough to trust as a shared screen.
    public static func isConfidentScreen(
        rect: CompositeRect,
        confidence: Double?,
        isUnsure: Bool = false
    ) -> Bool {
        guard !isUnsure else { return false }
        let area = rect.width * rect.height
        guard area.isFinite, area >= minimumConfidentScreenArea - 1e-6 else { return false }
        // Never auto-trust a narrow tall sidebar (e.g. chat/participants column) as a shared screen.
        let normAspect = rect.height > 0 ? (rect.width / rect.height) : 0
        guard rect.width >= 0.45 - 1e-6, normAspect >= 0.48 - 1e-6 else { return false }
        let conf = confidence ?? 1.0
        guard conf.isFinite, conf >= minimumConfidentScreenConfidence - 1e-6 else { return false }
        return true
    }

    /// Returns `true` when a committed `.screen` `CompositeSourceRegion` is confident enough to trust as a shared screen.
    public static func isConfidentScreen(_ region: CompositeSourceRegion) -> Bool {
        isConfidentScreen(rect: region.rect, confidence: region.confidence, isUnsure: false)
    }

    /// Extracts a participant's readable name from a region label (for example `"Camera · Priya"` -> `"Priya"`),
    /// returning `nil` for generic labels such as `"Camera 1"`, `"Host"`, `"You"`, `"Guest"`, `"iPhone"`, `"iPad"`, or `"Zoom"`.
    public static func participantName(from label: String?) -> String? {
        guard let raw = label?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let candidate: String
        if let dotRange = raw.range(of: "·") {
            candidate = raw[dotRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let lower = raw.lowercased()
            let isGeneric = genericRegionPrefixes.contains { prefix in
                if lower == prefix { return true }
                guard lower.hasPrefix(prefix + " ") else { return false }
                let tail = lower.dropFirst(prefix.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
                return !tail.isEmpty && tail.allSatisfy(\.isNumber)
            }
            guard !isGeneric else { return nil }
            candidate = raw
        }
        let lowerCandidate = candidate.lowercased()
        if genericParticipantNames.contains(lowerCandidate) { return nil }
        // Also reject numbered generic labels such as "Guest 2", "iPhone 14", "Zoom 1".
        if let firstWord = lowerCandidate.split(whereSeparator: \.isWhitespace).first.map(String.init),
           genericParticipantNames.contains(firstWord) {
            let rest = lowerCandidate.dropFirst(firstWord.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.isEmpty || rest.allSatisfy({ $0.isNumber || $0 == "#" || $0 == "-" }) {
                return nil
            }
        }
        guard isPlausibleParticipantName(candidate) else { return nil }
        return candidate
    }

    /// Canonical case- and whitespace-normalised participant name used when matching "This Is Me" across stretches.
    public static func normalizedParticipantName(from label: String?) -> String? {
        guard let name = participantName(from: label) else { return nil }
        return name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Panel Finding

    /// Finds candidate rectangular panels separated by flat/black bars in `rowEdgeProfile` and `colEdgeProfile`,
    /// with face-guided strip subdivision and dark-theme/full-bleed fallback when no gaps separate regions.
    public static func findCandidatePanels(
        rowEdgeProfile: [Double],
        colEdgeProfile: [Double],
        frameSize: CGSize,
        faceRects: [CompositeRect] = [],
        rowFlatnessProfile: [Double] = [],
        colFlatnessProfile: [Double] = []
    ) -> [CompositeRect] {
        let validFaces = faceRects.compactMap(clampedRect)
        let colSpans = activeSpans(profile: colEdgeProfile, flatness: colFlatnessProfile)
        let rowSpans = activeSpans(profile: rowEdgeProfile, flatness: rowFlatnessProfile)

        var panels: [CompositeRect] = []
        if !colSpans.isEmpty && !rowSpans.isEmpty {
            for rSpan in rowSpans {
                for cSpan in colSpans {
                    let rect = CompositeRect(
                        x: cSpan.start,
                        y: rSpan.start,
                        width: cSpan.end - cSpan.start,
                        height: rSpan.end - rSpan.start
                    )
                    guard rect.width >= 0.015, rect.height >= 0.015 else { continue }
                    // Keep thin toolbar-like strips or real content panels.
                    let isToolbar = (rect.height <= 0.09 && rect.width >= 0.18)
                        || (rect.width <= 0.07 && rect.height >= 0.25)
                    let isSubstantial = rect.width >= 0.05 && rect.height >= 0.05
                    if isToolbar || isSubstantial {
                        panels.append(rect)
                    }
                }
            }
        }

        // If edge profiles yielded nothing or a single full-frame box, apply dark-theme / full-bleed face fallback.
        if panels.isEmpty {
            panels = [.full]
        }

        let isSingleFullFrame = panels.count == 1
            && panels[0].width >= 0.92
            && panels[0].height >= 0.92

        if isSingleFullFrame {
            if !validFaces.isEmpty {
                return faceFallbackPanels(for: validFaces, frameSize: frameSize)
            }
            return panels
        }

        // Face-guided strip subdivision: when a single vertical/horizontal strip panel (for example a right-hand
        // gallery column beside a shared screen) holds multiple separated faces, split it into per-face tiles.
        if !validFaces.isEmpty {
            var refined: [CompositeRect] = []
            for panel in panels {
                let containedFaces = validFaces.filter { faceCenterInside($0, in: panel) }
                if containedFaces.count >= 2 {
                    let splitTiles = subdividePanel(panel, around: containedFaces)
                    refined.append(contentsOf: splitTiles)
                } else {
                    refined.append(panel)
                }
            }
            panels = refined
        }

        return canonicalSort(panels)
    }

    /// Finds 1D active (non-gap) spans in `[0, 1]` from an edge-energy profile and optional flatness profile.
    internal static func activeSpans(profile: [Double], flatness: [Double] = []) -> [(start: Double, end: Double)] {
        let count = profile.count
        guard count > 0 else { return [] }

        let sanitized = profile.map { $0.isFinite ? max(0.0, $0) : 0.0 }
        let maxVal = sanitized.max() ?? 0.0
        let hasNonFlatSignal = flatness.contains { $0.isFinite && $0 < 0.88 }
        guard maxVal > 1e-6 || hasNonFlatSignal else {
            return []
        }

        // Compute an adaptive gap threshold from the profile's upper energy distribution.
        let sorted = sanitized.sorted()
        let p85 = sorted[min(count - 1, Int(Double(count - 1) * 0.85))]
        let refPeak = max(p85, maxVal * 0.5)
        let edgeGapThreshold = max(0.015, refPeak * 0.12)

        var isActive = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let flatVal: Double? = (i < flatness.count && flatness[i].isFinite) ? flatness[i] : nil
            let flatBar = flatVal.map { $0 >= 0.94 } ?? false
            // Non-flat rows/columns (e.g. solid-color panels or slides separated by uniform bars)
            // remain active even when interior gradient energy dips below `edgeGapThreshold`.
            let nonFlatContent = flatVal.map { $0 < 0.88 } ?? false
            isActive[i] = !flatBar && (sanitized[i] > edgeGapThreshold || nonFlatContent)
        }

        // Minimum gap width (in bins) required to split two panels (bridges tiny 1-bin gaps on large profiles).
        let minGapBins = max(1, Int(floor(Double(count) * 0.012)))
        var i = 0
        while i < count {
            if !isActive[i] {
                let gapStart = i
                while i < count && !isActive[i] { i += 1 }
                let gapEnd = i
                // Bridge narrow interior gaps only (preserve outer margins/letterbox bars).
                if gapStart > 0 && gapEnd < count && (gapEnd - gapStart) < minGapBins {
                    for j in gapStart..<gapEnd {
                        isActive[j] = true
                    }
                }
            } else {
                i += 1
            }
        }

        var spans: [(start: Double, end: Double)] = []
        var idx = 0
        while idx < count {
            if isActive[idx] {
                let runStart = idx
                while idx < count && isActive[idx] { idx += 1 }
                let runEnd = idx
                let startFrac = Double(runStart) / Double(count)
                let endFrac = Double(runEnd) / Double(count)
                if endFrac - startFrac >= 0.015 {
                    spans.append((start: startFrac, end: endFrac))
                }
            } else {
                idx += 1
            }
        }
        return spans
    }

    private static func faceFallbackPanels(for faces: [CompositeRect], frameSize: CGSize) -> [CompositeRect] {
        // Single large centered face -> full-frame talking-head speaker.
        if faces.count == 1 {
            let f = faces[0]
            let area = f.width * f.height
            if f.width >= 0.22 || f.height >= 0.30 || area >= 0.075 {
                return [.full]
            }
        }

        // Expand each small face into a comfortable camera tile.
        let aspect = (frameSize.width > 0 && frameSize.height > 0)
            ? Double(frameSize.width / frameSize.height)
            : (16.0 / 9.0)

        var cameraTiles: [CompositeRect] = faces.map { face in
            let targetH = min(0.42, max(0.16, face.height * 2.4))
            let targetW = min(0.36, max(0.14, max(face.width * 2.4, targetH * (1.25 / max(0.5, aspect)))))
            let cx = face.x + face.width * 0.5
            let cy = face.y + face.height * 0.45
            let x = min(1.0 - targetW, max(0.0, cx - targetW * 0.5))
            let y = min(1.0 - targetH, max(0.0, cy - targetH * 0.5))
            return CompositeRect(x: x, y: y, width: targetW, height: targetH)
        }
        cameraTiles = resolveTileOverlaps(cameraTiles)

        // Derive the complementary screen panel from whichever side is free of camera tiles.
        let minTileX = cameraTiles.map(\.x).min() ?? 1.0
        let maxTileX = cameraTiles.map { $0.x + $0.width }.max() ?? 0.0
        let minTileY = cameraTiles.map(\.y).min() ?? 1.0
        let maxTileY = cameraTiles.map { $0.y + $0.height }.max() ?? 0.0

        let candidates: [CompositeRect] = [
            CompositeRect(x: 0, y: 0, width: max(0, minTileX), height: 1.0), // left of right-edge tiles
            CompositeRect(x: maxTileX, y: 0, width: max(0, 1.0 - maxTileX), height: 1.0), // right of left-edge tiles
            CompositeRect(x: 0, y: maxTileY, width: 1.0, height: max(0, 1.0 - maxTileY)), // below top-edge tiles
            CompositeRect(x: 0, y: 0, width: 1.0, height: max(0, minTileY)), // above bottom-edge tiles
        ].filter { $0.width >= 0.25 && $0.height >= 0.25 }

        let screenPanel: CompositeRect
        if let best = candidates.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            screenPanel = best
        } else {
            // Single corner webcam bubble over a full-bleed screen: keep full canvas as screen.
            screenPanel = .full
        }

        return canonicalSort([screenPanel] + cameraTiles)
    }

    private static func subdividePanel(_ panel: CompositeRect, around faces: [CompositeRect]) -> [CompositeRect] {
        guard faces.count >= 2 else { return [panel] }

        // Determine whether faces are arranged vertically (column strip), horizontally (row strip), or in a 2D grid.
        let centersX = faces.map { $0.x + $0.width * 0.5 }
        let centersY = faces.map { $0.y + $0.height * 0.5 }
        let spanX = (centersX.max() ?? 0) - (centersX.min() ?? 0)
        let spanY = (centersY.max() ?? 0) - (centersY.min() ?? 0)

        let aspect = panel.height > 0 ? (panel.width / panel.height) : 1.0

        if spanY >= spanX * 1.15 || aspect < 0.75 {
            // Vertical strip: split along Y midpoints between consecutive sorted faces.
            let sorted = faces.sorted { ($0.y + $0.height * 0.5) < ($1.y + $1.height * 0.5) }
            var tiles: [CompositeRect] = []
            var currentTop = panel.y
            let panelBottom = panel.y + panel.height
            for i in sorted.indices {
                let nextBottom: Double
                if i + 1 < sorted.count {
                    let c1 = sorted[i].y + sorted[i].height * 0.5
                    let c2 = sorted[i + 1].y + sorted[i + 1].height * 0.5
                    nextBottom = min(panelBottom, max(currentTop + 0.02, (c1 + c2) * 0.5))
                } else {
                    nextBottom = panelBottom
                }
                let h = nextBottom - currentTop
                if h >= 0.02 {
                    tiles.append(CompositeRect(x: panel.x, y: currentTop, width: panel.width, height: h))
                }
                currentTop = nextBottom
            }
            return tiles.isEmpty ? [panel] : tiles
        } else if spanX >= spanY * 1.15 || aspect > 1.8 {
            // Horizontal strip: split along X midpoints between consecutive sorted faces.
            let sorted = faces.sorted { ($0.x + $0.width * 0.5) < ($1.x + $1.width * 0.5) }
            var tiles: [CompositeRect] = []
            var currentLeft = panel.x
            let panelRight = panel.x + panel.width
            for i in sorted.indices {
                let nextRight: Double
                if i + 1 < sorted.count {
                    let c1 = sorted[i].x + sorted[i].width * 0.5
                    let c2 = sorted[i + 1].x + sorted[i + 1].width * 0.5
                    nextRight = min(panelRight, max(currentLeft + 0.02, (c1 + c2) * 0.5))
                } else {
                    nextRight = panelRight
                }
                let w = nextRight - currentLeft
                if w >= 0.02 {
                    tiles.append(CompositeRect(x: currentLeft, y: panel.y, width: w, height: panel.height))
                }
                currentLeft = nextRight
            }
            return tiles.isEmpty ? [panel] : tiles
        } else {
            // 2D grid inside a single panel (e.g. 2x2 without gap profiles): partition into rows then columns.
            let midY = panel.y + panel.height * 0.5
            let topFaces = faces.filter { ($0.y + $0.height * 0.5) < midY }
            let bottomFaces = faces.filter { ($0.y + $0.height * 0.5) >= midY }
            if !topFaces.isEmpty && !bottomFaces.isEmpty {
                let topHalf = CompositeRect(x: panel.x, y: panel.y, width: panel.width, height: panel.height * 0.5)
                let bottomHalf = CompositeRect(x: panel.x, y: midY, width: panel.width, height: panel.height * 0.5)
                return subdividePanel(topHalf, around: topFaces) + subdividePanel(bottomHalf, around: bottomFaces)
            }
            return [panel]
        }
    }

    private static func resolveTileOverlaps(_ tiles: [CompositeRect]) -> [CompositeRect] {
        guard tiles.count >= 2 else { return tiles }
        var result = tiles
        for i in 0..<result.count {
            for j in (i + 1)..<result.count {
                let a = result[i]
                let b = result[j]
                let inter = intersection(a, b)
                guard inter.width > 0.005 && inter.height > 0.005 else { continue }
                let acx = a.x + a.width * 0.5
                let acy = a.y + a.height * 0.5
                let bcx = b.x + b.width * 0.5
                let bcy = b.y + b.height * 0.5
                if abs(acy - bcy) >= abs(acx - bcx) {
                    // Separate vertically at midpoint.
                    let splitY = (acy + bcy) * 0.5
                    if acy < bcy {
                        result[i].height = max(0.05, splitY - result[i].y)
                        let newTop = max(result[j].y, splitY)
                        result[j].height = max(0.05, (result[j].y + result[j].height) - newTop)
                        result[j].y = newTop
                    } else {
                        result[j].height = max(0.05, splitY - result[j].y)
                        let newTop = max(result[i].y, splitY)
                        result[i].height = max(0.05, (result[i].y + result[i].height) - newTop)
                        result[i].y = newTop
                    }
                } else {
                    // Separate horizontally at midpoint.
                    let splitX = (acx + bcx) * 0.5
                    if acx < bcx {
                        result[i].width = max(0.05, splitX - result[i].x)
                        let newLeft = max(result[j].x, splitX)
                        result[j].width = max(0.05, (result[j].x + result[j].width) - newLeft)
                        result[j].x = newLeft
                    } else {
                        result[j].width = max(0.05, splitX - result[j].x)
                        let newLeft = max(result[i].x, splitX)
                        result[i].width = max(0.05, (result[i].x + result[i].width) - newLeft)
                        result[i].x = newLeft
                    }
                }
            }
        }
        return result
    }

    // MARK: - Panel Classification

    /// Classifies one candidate panel into `.camera`, `.screen`, `.content`, or `.ignore` using
    /// faces, OCR text strips, visual panel metrics, and surrounding layout context.
    public static func classifyPanel(
        rect: CompositeRect,
        faces: [CompositeRegionFaceObservation],
        ocrTexts: [CompositeRegionOCRText],
        metrics: CompositeRegionPanelMetrics? = nil,
        allPanels: [CompositeRect] = []
    ) -> (role: CompositeRegionRole, confidence: Double, label: String?) {
        let area = rect.width * rect.height
        let aspect = rect.height > 0 ? rect.width / rect.height : 1.0
        let invAspect = rect.width > 0 ? rect.height / rect.width : 1.0

        let insideFaces = faces.filter { face in
            faceCenterInside(face.rect, in: rect) || overlapFraction(of: face.rect, inside: rect) >= 0.5
        }
        // Faces already owned by a strictly smaller panel (e.g. a floating webcam tile over `.full` from
        // `faceFallbackPanels`) are covered by that tile's panel rather than turning the screen into a camera.
        let unownedFaces = insideFaces.filter { face in
            !allPanels.contains { peer in
                let peerArea = peer.width * peer.height
                guard peerArea < area * 0.5, iou(peer, rect) < 0.85 else { return false }
                return faceCenterInside(face.rect, in: peer) || overlapFraction(of: face.rect, inside: peer) >= 0.5
            }
        }
        let insideTexts = ocrTexts.filter { text in
            faceCenterInside(text.rect, in: rect) || overlapFraction(of: text.rect, inside: rect) >= 0.45
        }
        let totalTextChars = insideTexts.reduce(0) { $0 + $1.text.trimmingCharacters(in: .whitespacesAndNewlines).count }
        let slideTextLines = insideTexts
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isStatusOrChromeText($0) }
        let slideTextChars = slideTextLines.reduce(0) { $0 + $1.count }

        // 1. Thin UI chrome / toolbar / name-label strip -> `.ignore`.
        let isHorizontalBar = rect.height <= 0.09 && rect.width >= 0.16 && aspect >= 3.8
        let isVerticalBar = rect.width <= 0.07 && rect.height >= 0.25 && invAspect >= 4.2
        let isSmallLabelStrip = rect.height <= 0.06 && area <= 0.03 && !insideTexts.isEmpty
        if insideFaces.isEmpty && (isHorizontalBar || isVerticalBar || isSmallLabelStrip) {
            let label = isSmallLabelStrip ? "Label" : "Toolbar"
            let conf = insideTexts.isEmpty ? 0.78 : 0.88
            return (.ignore, conf, label)
        }

        let largestUnownedFaceArea = unownedFaces.map { $0.rect.width * $0.rect.height }.max() ?? 0

        // 1b. Meeting chat / participants panel at ANY size -> `.ignore` (even with small avatar icons).
        if (unownedFaces.isEmpty || largestUnownedFaceArea < 0.004),
           let chatHeader = detectChatPanelHeader(in: rect, insideTexts: insideTexts) {
            return (.ignore, 0.90, chatHeader)
        }

        // 2. Camera panel: contains an unowned face (excluding a huge screen share with rich text & tiny avatar icon).
        let looksLikeScreenWithTinyAvatar = area >= 0.52
            && slideTextChars >= 36
            && unownedFaces.count == 1
            && largestUnownedFaceArea < 0.003
        if !unownedFaces.isEmpty && !looksLikeScreenWithTinyAvatar {
            let bestFaceConf = unownedFaces.map(\.confidence).max() ?? 0.8
            var conf = 0.72 + 0.18 * min(1.0, max(0.0, bestFaceConf))
            if let metrics, metrics.textureEnergy >= 0.20 && metrics.flatness <= 0.70 {
                conf = min(0.98, conf + 0.08)
            }
            let speakerName = extractParticipantName(forCameraRect: rect, ocrTexts: ocrTexts)
            let label = speakerName.map { "Camera · \($0)" }
            return (.camera, min(0.99, max(0.5, conf)), label)
        }

        // 2b. Learners with cameras off (name tiles) at ANY size: equal-sized gallery tiles (up to ~0.55 area,
        //     never overriding a shared screen with real slide text such as Zoom Side-by-Side), or a single
        //     name/status tile with no rich slide text.
        let hasRealSlideText = (slideTextLines.count >= 2 && slideTextChars >= 36)
            || (slideTextLines.count >= 1 && slideTextChars >= 45 && !isPlausibleParticipantName(slideTextLines[0]))
        let hasSimilarTilePeer = !hasRealSlideText && hasSimilarSmallTilePeer(for: rect, in: allPanels)
        let tileName = extractTileName(for: rect, insideTexts: insideTexts, ocrTexts: ocrTexts)
        let looksLikeSingleNameTile = !hasRealSlideText
            && tileName != nil
            && insideTexts.count >= 1 && insideTexts.count <= 3
            && totalTextChars <= 40
        if hasSimilarTilePeer || looksLikeSingleNameTile {
            let label = tileName.map { "Name Tile · \($0)" } ?? "Name Tile"
            return (.ignore, hasSimilarTilePeer ? 0.88 : 0.84, label)
        }

        // 3. Screen vs Content: must be at least a quarter of the frame, wide enough not to be a chat sidebar,
        //    AND have positive evidence (real slide text or crisp UI structure, never flatness alone).
        let nonFacePeers = allPanels.filter { peer in
            let peerFaces = faces.filter { faceCenterInside($0.rect, in: peer) }
            let peerThin = (peer.height <= 0.09 && peer.width >= 0.16 && (peer.width / max(1e-6, peer.height)) >= 3.8)
            return peerFaces.isEmpty && !peerThin
        }
        let maxPeerArea = nonFacePeers.map { $0.width * $0.height }.max() ?? area
        let isLargestNonFace = area >= maxPeerArea * 0.85
        let wideEnoughForScreen = rect.width >= 0.45 - 1e-6 && aspect >= 0.48 - 1e-6

        let hasCrispUIStructure = metrics.map {
            $0.edgeSharpness >= 0.35 && $0.flatness >= 0.35 && $0.textureEnergy < 0.20
        } ?? false
        let looksLikeUnfacedWebcam = metrics.map {
            $0.textureEnergy >= 0.18 || ($0.flatness < 0.35 && $0.edgeSharpness < 0.30)
        } ?? false

        if area >= minimumConfidentScreenArea - 1e-6 && isLargestNonFace && wideEnoughForScreen {
            if looksLikeUnfacedWebcam && !hasRealSlideText {
                return (.screen, 0.40, "Screen")
            }
            // Positive evidence required: real text or crisp UI structure (never flatness alone).
            guard hasRealSlideText || hasCrispUIStructure else {
                return (.screen, 0.40, "Screen")
            }
            var conf = 0.72
            if hasRealSlideText { conf += 0.15 }
            if hasCrispUIStructure { conf += 0.08 }
            if area >= 0.35 { conf += 0.03 }
            return (.screen, min(0.98, conf), "Screen")
        }

        if area >= 0.06 {
            let conf = (hasRealSlideText || hasCrispUIStructure) ? 0.80 : 0.55
            return (.content, conf, "Content")
        }

        return (.ignore, 0.70, "Ignore")
    }

    private static func isStatusOrChromeText(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if participantStatusKeywords.contains(lower) || uiChromeKeywords.contains(lower) {
            return true
        }
        if lower.hasPrefix("speaking:") || lower.hasPrefix("talking:") {
            return true
        }
        return false
    }

    private static func detectChatPanelHeader(
        in rect: CompositeRect,
        insideTexts: [CompositeRegionOCRText]
    ) -> String? {
        let headerBottom = rect.y + max(0.08, rect.height * 0.22)
        for item in insideTexts {
            guard item.rect.y >= rect.y - 0.01 && (item.rect.y + item.rect.height) <= headerBottom else {
                continue
            }
            let raw = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let beforeParen = raw.split(separator: "(", maxSplits: 1).first.map(String.init) ?? raw
            let normalized = beforeParen.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized.count <= 40,
               let match = chatPanelHeaderKeywords.first(where: { normalized == $0 || normalized.contains($0) }) {
                if match.contains("participant") || match == "people" || match == "attendees" || match == "waiting room" {
                    return "Participants"
                }
                return "Chat"
            }
        }
        // Catch scrolled-off chat sidebars by chat UI phrases or repeated message timestamps.
        if rect.width < 0.45 && rect.height >= 0.40 {
            var timestampLines = 0
            for item in insideTexts {
                let lower = item.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if chatBodyIndicators.contains(where: { lower.contains($0) }) {
                    return "Chat"
                }
                if containsMessageTimestamp(lower) {
                    timestampLines += 1
                }
            }
            if timestampLines >= 2 {
                return "Chat"
            }
        }
        return nil
    }

    private static func containsMessageTimestamp(_ lower: String) -> Bool {
        let chars = Array(lower)
        guard chars.count >= 4 else { return false }
        for i in 1..<(chars.count - 2) where chars[i] == ":" {
            if chars[i - 1].isNumber && chars[i + 1].isNumber && chars[i + 2].isNumber {
                return true
            }
        }
        return false
    }

    private static func hasSimilarSmallTilePeer(
        for rect: CompositeRect,
        in allPanels: [CompositeRect]
    ) -> Bool {
        let rectArea = rect.width * rect.height
        // Catch gallery tiles up to ~55% of the frame (e.g. 1×2 or 2×2 full-frame participant grids).
        guard rectArea <= 0.55, rect.width >= 0.05, rect.height >= 0.05 else {
            return false
        }
        for peer in allPanels {
            guard iou(peer, rect) < 0.85 else { continue }
            let peerArea = peer.width * peer.height
            guard peerArea <= 0.55, peer.width >= 0.05, peer.height >= 0.05 else {
                continue
            }
            let maxW = max(rect.width, peer.width)
            let maxH = max(rect.height, peer.height)
            let similarSize = abs(rect.width - peer.width) <= max(0.04, maxW * 0.35)
                && abs(rect.height - peer.height) <= max(0.04, maxH * 0.35)
            guard similarSize else { continue }
            let alignedCol = abs(rect.x - peer.x) <= 0.06
            let alignedRow = abs(rect.y - peer.y) <= 0.06
            if alignedCol || alignedRow {
                return true
            }
        }
        return false
    }

    private static func extractTileName(
        for rect: CompositeRect,
        insideTexts: [CompositeRegionOCRText],
        ocrTexts: [CompositeRegionOCRText]
    ) -> String? {
        if let bottomOrEdge = extractParticipantName(forCameraRect: rect, ocrTexts: ocrTexts) {
            return bottomOrEdge
        }
        return insideTexts
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { isPlausibleParticipantName($0) }
    }

    private static func extractParticipantName(
        forCameraRect rect: CompositeRect,
        ocrTexts: [CompositeRegionOCRText]
    ) -> String? {
        var bestCandidate: (name: String, score: Double)?

        for item in ocrTexts {
            let raw = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPlausibleParticipantName(raw) else { continue }

            let t = item.rect
            let tMidX = t.x + t.width * 0.5
            let tMidY = t.y + t.height * 0.5

            // Horizontal overlap with camera tile.
            let overlapX = max(0, min(rect.x + rect.width, t.x + t.width) - max(rect.x, t.x))
            let horizMatch = overlapX >= min(t.width, rect.width) * 0.35
                || (tMidX >= rect.x - 0.02 && tMidX <= rect.x + rect.width + 0.02)
            guard horizMatch else { continue }

            // Either in the bottom 32% of the tile, or in a label strip directly below/above within 0.07.
            let insideBottom = tMidY >= rect.y + rect.height * 0.65 && tMidY <= rect.y + rect.height + 0.005
            let justBelow = t.y >= rect.y + rect.height - 0.01 && t.y <= rect.y + rect.height + 0.07
            let justAbove = (t.y + t.height) <= rect.y + 0.01 && (t.y + t.height) >= rect.y - 0.05

            guard insideBottom || justBelow || justAbove else { continue }

            let proximityScore: Double = insideBottom ? 1.0 : (justBelow ? 0.92 : 0.75)
            let score = proximityScore * max(0.3, min(1.0, item.confidence))
            if bestCandidate == nil || score > bestCandidate!.score {
                bestCandidate = (raw, score)
            }
        }
        return bestCandidate?.name
    }

    private static func isPlausibleParticipantName(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 32 else { return false }
        let lower = text.lowercased()
        if uiChromeKeywords.contains(lower) { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(words.count) else { return false }
        // Require at least 2 letters so stray icons / numbers / clocks don't become names.
        let letterCount = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2 else { return false }
        return true
    }

    // MARK: - Multi-Sample Stability & Stretch Splitting

    private struct SampleClassifiedPanel {
        let role: CompositeRegionRole
        let rect: CompositeRect
        let confidence: Double
        let label: String?
        let thumbnail: [UInt8]?
    }

    private struct EvaluatedSample {
        let timeSeconds: Double
        let panels: [SampleClassifiedPanel]
        let faces: [CompositeRect]
        let changedAreas: [CompositeRegionChangedArea]

        /// Whether a tile appeared or went away in a camera picture or over the shared screen.
        var mayAddSomeone: Bool { hasTile(amongOtherChanges: false) }

        /// Whether the tiles that changed are small beside the picture they are in, so nobody replaced the whole picture.
        var changesSmallTilesOnly: Bool {
            !changedAreas.contains { tile in
                tile.isTile && panels.contains { panel in
                    (panel.role == .camera || panel.role == .screen)
                        && CompositeRegions.overlapFraction(of: panel.rect, inside: tile.rect) >= 0.35
                }
            }
        }

        /// Whether so much changed in a picture that may be shown that a tile could appear there unnoticed.
        var isTooBusyToTell: Bool {
            hasTile(amongOtherChanges: true) || changedAreas.contains { area in
                area.isMovement && panels.contains { panel in
                    (panel.role == .camera || panel.role == .screen)
                        && (CompositeRegions.overlapFraction(of: area.rect, inside: panel.rect) >= 0.25
                            || CompositeRegions.overlapFraction(of: panel.rect, inside: area.rect) >= 0.25)
                        && !isInSmallerPanel(area.rect, than: panel)
                }
            }
        }

        private func hasTile(amongOtherChanges: Bool) -> Bool {
            changedAreas.contains { tile in
                tile.isTile && panels.contains { panel in
                    let isInside = CompositeRegions.overlapFraction(of: tile.rect, inside: panel.rect) >= 0.25
                    switch panel.role {
                    case .camera:
                        return !amongOtherChanges
                            && (isInside || CompositeRegions.overlapFraction(of: panel.rect, inside: tile.rect) >= 0.5)
                    case .screen:
                        // The next slide changes most of the screen, or many places at once.
                        guard isInside, tile.rect.width * tile.rect.height < panel.rect.width * panel.rect.height * 0.6,
                              !isInSmallerPanel(tile.rect, than: panel) else { return false }
                        let elsewhere = changedAreas.filter {
                            $0 != tile && !$0.isMovement && CompositeRegions.overlapFraction(of: $0.rect, inside: panel.rect) >= 0.5
                                && !isInSmallerPanel($0.rect, than: panel)
                        }
                        return (elsewhere.reduce(0) { $0 + $1.share } > tile.share) == amongOtherChanges
                    case .content, .ignore:
                        return false
                    }
                }
            }
        }

        var hasFaceInScreen: Bool {
            panels.contains { panel in
                panel.role == .screen && faces.contains {
                    CompositeRegions.overlapFraction(of: $0, inside: panel.rect) >= 0.5 && !isInSmallerPanel($0, than: panel)
                }
            }
        }

        private func isInSmallerPanel(_ rect: CompositeRect, than panel: SampleClassifiedPanel) -> Bool {
            panels.contains {
                $0.rect.width * $0.rect.height < panel.rect.width * panel.rect.height * 0.5
                    && CompositeRegions.overlapFraction(of: rect, inside: $0.rect) >= 0.75
            }
        }
    }

    /// Note of a part where a tile appeared or went away in a picture that may be shown. Its row is never joined to another one.
    static let suddenChangeNote = "Someone may have appeared"
    /// Note of a part where movement or a new slide could hide someone who appears. It is one question for the whole part.
    static let busyNote = "Someone could appear here unnoticed"
    static let suddenBusyNote = "Someone may have appeared, and could again unnoticed"

    private enum TimelineSample {
        case good(EvaluatedSample)
        case failed(Double)

        var timeSeconds: Double {
            switch self {
            case let .good(sample): sample.timeSeconds
            case let .failed(t): t
            }
        }
    }

    private enum RawSegment {
        case good([EvaluatedSample])
        case failed(firstTime: Double, lastTime: Double)

        var firstTime: Double {
            switch self {
            case let .good(samples): samples.first?.timeSeconds ?? 0
            case let .failed(first, _): first
            }
        }

        var lastTime: Double {
            switch self {
            case let .good(samples): samples.last?.timeSeconds ?? 0
            case let .failed(_, last): last
            }
        }

        var isFailed: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    /// Runs layout-change stretch splitting across sampled frame observations, keeping every layout change
    /// (including single-sample ones), widening unsure transition boundaries by the real gap between the
    /// two frames around each change, marking undecodable spans as unsure, and never assigning a presenter automatically.
    public static func analyze(
        samples: [CompositeRegionSampleObservation],
        frameSize: CGSize,
        durationSeconds: Double,
        recordingPath: String = "",
        silenceTrimStart: Double? = nil,
        silenceTrimEnd: Double? = nil,
        hasAudio: Bool = true,
        failedSampleTimes: [Double] = [],
        checkedRanges: [CompositeCheckedTimeRange]? = nil,
        scannedFrameCount: Int? = nil,
        fullAnalysisCount: Int? = nil,
        boundaryPadSeconds: Double? = nil
    ) -> CompositeRegionDetectionResult {
        let frameW = max(0, Int(frameSize.width.rounded()))
        let frameH = max(0, Int(frameSize.height.rounded()))
        let validDuration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0

        let orderedSamples = samples
            .filter { $0.timeSeconds.isFinite && $0.timeSeconds >= 0 }
            .sorted { $0.timeSeconds < $1.timeSeconds }
        let orderedFailures = failedSampleTimes
            .filter { $0.isFinite && $0 >= 0 }
            .sorted()

        let resolvedChecked = checkedRanges ?? inferCheckedRanges(
            sampleTimes: orderedSamples.map(\.timeSeconds),
            failedTimes: orderedFailures,
            durationSeconds: validDuration
        )

        guard !orderedSamples.isEmpty || !orderedFailures.isEmpty else {
            return CompositeRegionDetectionResult(
                recordingPath: recordingPath,
                frameWidth: frameW,
                frameHeight: frameH,
                durationSeconds: validDuration,
                sampleCount: scannedFrameCount ?? 0,
                stretches: [],
                silenceTrimStart: silenceTrimStart,
                silenceTrimEnd: silenceTrimEnd,
                hasAudio: hasAudio,
                checkedRanges: resolvedChecked,
                fullAnalysisCount: fullAnalysisCount
            )
        }

        // 1. Evaluate every decoded sample independently.
        let evaluated: [EvaluatedSample] = orderedSamples.map { sample in
            let candidateRects: [CompositeRect]
            if let pre = sample.predetectedPanels, !pre.isEmpty {
                candidateRects = canonicalSort(pre.compactMap(clampedRect))
            } else {
                candidateRects = findCandidatePanels(
                    rowEdgeProfile: sample.rowEdgeProfile,
                    colEdgeProfile: sample.colEdgeProfile,
                    frameSize: frameSize,
                    faceRects: sample.faces.map(\.rect),
                    rowFlatnessProfile: sample.rowFlatnessProfile,
                    colFlatnessProfile: sample.colFlatnessProfile
                )
            }

            let classified: [SampleClassifiedPanel] = candidateRects.map { rect in
                let matchedMetrics = bestMatchingMetrics(for: rect, in: sample.panelMetrics)
                let matchedThumb = bestMatchingThumbnail(for: rect, in: sample.tileThumbnails)
                let result = classifyPanel(
                    rect: rect,
                    faces: sample.faces,
                    ocrTexts: sample.ocrTexts,
                    metrics: matchedMetrics,
                    allPanels: candidateRects
                )
                return SampleClassifiedPanel(
                    role: result.role,
                    rect: rect,
                    confidence: result.confidence,
                    label: result.label,
                    thumbnail: matchedThumb?.colours
                )
            }
            return EvaluatedSample(timeSeconds: sample.timeSeconds, panels: classified, faces: sample.faces.map(\.rect),
                                   changedAreas: sample.changedAreas)
        }

        // 2. Merge decoded samples and decode failures into one ordered timeline.
        var timeline: [TimelineSample] = evaluated.map { .good($0) } + orderedFailures.map { .failed($0) }
        timeline.sort { lhs, rhs in
            if abs(lhs.timeSeconds - rhs.timeSeconds) > 1e-9 {
                return lhs.timeSeconds < rhs.timeSeconds
            }
            if case .failed = lhs, case .good = rhs { return true }
            return false
        }

        // 3. Split into raw contiguous segments by comparing geometry against the stretch's anchor,
        //    remembering any participant name read for each camera box so auto-hidden name pills don't
        //    split on ordinary movement, and checking consecutive frames for abrupt camera cuts.
        var segments: [RawSegment] = []
        var segmentCameraNames: [String?] = []
        /// Segments with a sudden change inside a camera picture at either end.
        var suddenSegments: Set<Int> = []
        var lastTileSeconds = -Double.infinity
        for entry in timeline {
            switch entry {
            case let .failed(t):
                segmentCameraNames = []
                if case let .failed(first, _) = segments.last {
                    segments[segments.count - 1] = .failed(firstTime: first, lastTime: t)
                } else {
                    segments.append(.failed(firstTime: t, lastTime: t))
                }
            case let .good(sample):
                var mayShowSomeoneNew = sample.mayAddSomeone
                if mayShowSomeoneNew {
                    // Tiles that keep coming in a part already listed as too busy to tell stay in its one question.
                    if case let .good(existing) = segments.last, sample.timeSeconds - lastTileSeconds < 10,
                       sample.changesSmallTilesOnly, existing.contains(where: \.isTooBusyToTell) {
                        mayShowSomeoneNew = false
                    }
                    lastTileSeconds = sample.timeSeconds
                } else if case let .good(existing) = segments.last {
                    // A first face inside the shared screen. More of them, as in a film, don't ask again.
                    mayShowSomeoneNew = sample.hasFaceInScreen && !existing.contains { $0.hasFaceInScreen }
                }
                if case var .good(existing) = segments.last,
                   let anchor = existing.first,
                   let previous = existing.last,
                   !mayShowSomeoneNew,
                   let updatedNames = matchLayoutContinuingSegment(
                       anchor: anchor.panels,
                       previous: previous.panels,
                       current: sample.panels,
                       knownNames: segmentCameraNames
                   ) {
                    existing.append(sample)
                    segments[segments.count - 1] = .good(existing)
                    segmentCameraNames = updatedNames
                } else {
                    if mayShowSomeoneNew { suddenSegments.formUnion([segments.count - 1, segments.count]) }
                    segments.append(.good([sample]))
                    segmentCameraNames = significantPanels(sample.panels).map {
                        $0.role == .camera ? normalizedParticipantName(from: $0.label) : nil
                    }
                }
            }
        }

        let totalEnd = max(validDuration, timeline.last?.timeSeconds ?? 0)
        let effectiveEnd = max(0.001, totalEnd)

        // Single consistent segment covering the whole recording.
        if segments.count == 1 {
            switch segments[0] {
            case let .good(group):
                let isBusy = group.contains(where: \.isTooBusyToTell)
                var stretch = buildStretch(
                    index: 0,
                    multiStretch: false,
                    startSeconds: 0.0,
                    endSeconds: effectiveEnd,
                    samples: group,
                    frameSize: frameSize,
                    isUnsure: isBusy
                )
                if isBusy { stretch.note = busyNote }
                return CompositeRegionDetectionResult(
                    recordingPath: recordingPath,
                    frameWidth: frameW,
                    frameHeight: frameH,
                    durationSeconds: validDuration,
                    sampleCount: scannedFrameCount ?? orderedSamples.count,
                    stretches: [stretch],
                    silenceTrimStart: silenceTrimStart,
                    silenceTrimEnd: silenceTrimEnd,
                    hasAudio: hasAudio,
                    checkedRanges: resolvedChecked,
                    fullAnalysisCount: fullAnalysisCount ?? orderedSamples.count
                )
            case .failed:
                let unsure = makeUnsureStretch(
                    index: 0,
                    startSeconds: 0.0,
                    endSeconds: effectiveEnd,
                    label: "Frame could not be read"
                )
                return CompositeRegionDetectionResult(
                    recordingPath: recordingPath,
                    frameWidth: frameW,
                    frameHeight: frameH,
                    durationSeconds: validDuration,
                    sampleCount: scannedFrameCount ?? orderedSamples.count,
                    stretches: [unsure],
                    silenceTrimStart: silenceTrimStart,
                    silenceTrimEnd: silenceTrimEnd,
                    hasAudio: hasAudio,
                    checkedRanges: resolvedChecked,
                    fullAnalysisCount: fullAnalysisCount ?? orderedSamples.count
                )
            }
        }

        // 4. Determine confirmed (non-unsure) interior spans for each multi-sample good segment,
        //    widening each layout-change / failure boundary on BOTH sides by the REAL gap between the two frames around it.
        struct PlannedStretch {
            let start: Double
            let end: Double
            let samples: [EvaluatedSample]?
            let isUnsure: Bool
            let fallbackLabel: String
            var note: String?
        }

        let explicitMinPad = boundaryPadSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0.0

        let confirmedSpans: [(start: Double, end: Double)?] = segments.enumerated().map { idx, seg in
            guard case let .good(group) = seg, group.count >= 2 else { return nil }
            let rawStart = idx == 0 ? 0.0 : group.first!.timeSeconds
            let rawEnd = idx == segments.count - 1 ? effectiveEnd : group.last!.timeSeconds
            let leftGap = idx == 0 ? 0.0 : max(explicitMinPad, max(0, group.first!.timeSeconds - segments[idx - 1].lastTime))
            let rightGap = idx == segments.count - 1 ? 0.0 : max(explicitMinPad, max(0, segments[idx + 1].firstTime - group.last!.timeSeconds))
            let paddedStart = idx == 0 ? rawStart : min(effectiveEnd, rawStart + leftGap)
            let paddedEnd = idx == segments.count - 1 ? rawEnd : max(0.0, rawEnd - rightGap)
            guard paddedEnd - paddedStart > 0.02 else { return nil }
            return (start: paddedStart, end: paddedEnd)
        }

        var planned: [PlannedStretch] = []
        var cursor = 0.0

        /// A layout holds only between two looks that both found it. Time between looks that differ, and a layout found
        /// by one look alone, has no regions and stays covered.
        func cover(to end: Double, label: String = "Layout changed") {
            guard end - cursor > 1e-4 else { return }
            planned.append(PlannedStretch(start: cursor, end: end, samples: nil, isUnsure: true, fallbackLabel: label))
            cursor = end
        }

        for (idx, seg) in segments.enumerated() {
            switch seg {
            case let .failed(first, last):
                cover(to: first)
                cover(to: idx == segments.count - 1 ? effectiveEnd : max(last, segments[idx + 1].firstTime),
                      label: "Frame could not be read")
            case let .good(group):
                let confirmed = confirmedSpans[idx]
                let start = max(cursor, confirmed?.start ?? (idx == 0 ? 0 : group[0].timeSeconds))
                let end = confirmed?.end ?? (idx == segments.count - 1 ? effectiveEnd : group[group.count - 1].timeSeconds)
                guard group.count >= 2, end - start > 0.02 else { continue }
                cover(to: start)
                let isSudden = suddenSegments.contains(idx), isBusy = group.contains(where: \.isTooBusyToTell)
                planned.append(PlannedStretch(
                    start: start, end: end, samples: group, isUnsure: confirmed == nil || isSudden || isBusy,
                    fallbackLabel: "Section", note: isSudden ? (isBusy ? suddenBusyNote : suddenChangeNote) : isBusy ? busyNote : nil))
                cursor = end
            }
        }
        cover(to: planned.isEmpty ? max(0.001, effectiveEnd) : effectiveEnd)

        let multiStretch = planned.count > 1
        let stretches: [CompositeRegionStretch] = planned.enumerated().map { idx, item in
            if let group = item.samples, !group.isEmpty {
                var stretch = buildStretch(
                    index: idx,
                    multiStretch: multiStretch,
                    startSeconds: item.start,
                    endSeconds: item.end,
                    samples: group,
                    frameSize: frameSize,
                    isUnsure: item.isUnsure
                )
                stretch.note = item.note
                return stretch
            } else {
                return makeUnsureStretch(
                    index: idx,
                    startSeconds: item.start,
                    endSeconds: item.end,
                    label: item.fallbackLabel
                )
            }
        }

        return CompositeRegionDetectionResult(
            recordingPath: recordingPath,
            frameWidth: frameW,
            frameHeight: frameH,
            durationSeconds: validDuration,
            sampleCount: scannedFrameCount ?? orderedSamples.count,
            stretches: stretches,
            silenceTrimStart: silenceTrimStart,
            silenceTrimEnd: silenceTrimEnd,
            hasAudio: hasAudio,
            checkedRanges: resolvedChecked,
            fullAnalysisCount: fullAnalysisCount ?? orderedSamples.count
        )
    }

    /// Computes contiguous checked time ranges from actual decoded frame timestamps and any decode failures.
    ///
    /// Strict rules:
    /// - Each decoded frame covers at most half a sample step on either side (`no snapping beyond half a sample`).
    /// - Never merges across a gap longer than `1.35 * step` (default ~2.7 s for a 2 s scan step).
    /// - Never merges across a failed frame.
    public static func inferCheckedRanges(
        sampleTimes: [Double],
        failedTimes: [Double],
        durationSeconds: Double,
        nominalStepSeconds: Double = 2.0
    ) -> [CompositeCheckedTimeRange] {
        let failures = failedTimes.filter { $0.isFinite && $0 >= 0 }.sorted()
        let good = sampleTimes
            .filter { t in t.isFinite && t >= 0 && !failures.contains { abs($0 - t) <= 1e-3 } }
            .sorted()
        guard !good.isEmpty else { return [] }
        let validDuration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0
        if validDuration <= 0 {
            return []
        }

        // Determine effective step (clamped to nominalStepSeconds) so short clips use their tighter cadence
        // while missing samples cannot inflate the allowed merge gap.
        var deltas: [Double] = []
        for idx in 1..<good.count {
            let d = good[idx] - good[idx - 1]
            if d > 1e-6 { deltas.append(d) }
        }
        let medianDelta = deltas.isEmpty ? nominalStepSeconds : deltas.sorted()[deltas.count / 2]
        let step = max(0.05, min(max(0.05, nominalStepSeconds), medianDelta))
        let halfStep = step * 0.5
        let maxMergeGap = step * 1.35

        func hasFailure(strictlyBetween a: Double, and b: Double) -> Bool {
            failures.contains { $0 > a + 1e-6 && $0 < b - 1e-6 }
        }

        // Group consecutive decoded frames within maxMergeGap with no intervening failure.
        var runs: [(first: Double, last: Double)] = []
        var runFirst = good[0]
        var runLast = good[0]
        for t in good.dropFirst() {
            if (t - runLast) <= maxMergeGap + 1e-6 && !hasFailure(strictlyBetween: runLast, and: t) {
                runLast = t
            } else {
                runs.append((runFirst, runLast))
                runFirst = t
                runLast = t
            }
        }
        runs.append((runFirst, runLast))

        // Expand each run by at most half a sample step (never crossing a failure timestamp).
        var ranges: [CompositeCheckedTimeRange] = []
        for run in runs {
            var lo = max(0.0, run.first - halfStep)
            var hi = min(validDuration, run.last + halfStep)
            if let prevFail = failures.last(where: { $0 <= run.first + 1e-6 }) {
                lo = max(lo, min(run.first, prevFail + halfStep))
            }
            if let nextFail = failures.first(where: { $0 >= run.last - 1e-6 }) {
                hi = min(hi, max(run.last, nextFail - halfStep))
            }
            if hi > lo + 1e-6 {
                if let last = ranges.last, lo <= last.endSeconds + 1e-6 {
                    ranges[ranges.count - 1].endSeconds = max(last.endSeconds, hi)
                } else {
                    ranges.append(CompositeCheckedTimeRange(startSeconds: lo, endSeconds: hi))
                }
            }
        }
        return ranges
    }

    private static func makeUnsureStretch(
        index: Int,
        startSeconds: Double,
        endSeconds: Double,
        label: String
    ) -> CompositeRegionStretch {
        CompositeRegionStretch(
            id: "stretch-\(index + 1)",
            startSeconds: startSeconds,
            endSeconds: max(startSeconds + 0.001, endSeconds),
            regions: [],
            isUnsure: true,
            review: .notChecked,
            note: label
        )
    }

    private struct PanelCluster {
        var role: CompositeRegionRole
        var rects: [CompositeRect]
        var confidences: [Double]
        var labels: [String]

        var meanRect: CompositeRect {
            let n = Double(rects.count)
            guard n > 0 else { return .full }
            return CompositeRect(
                x: rects.reduce(0) { $0 + $1.x } / n,
                y: rects.reduce(0) { $0 + $1.y } / n,
                width: rects.reduce(0) { $0 + $1.width } / n,
                height: rects.reduce(0) { $0 + $1.height } / n
            )
        }

        /// Bounding union across all observations so shifting cameras/ignores never leak edge pixels.
        var boundingRect: CompositeRect {
            guard let first = rects.first else { return .full }
            var minX = first.x
            var minY = first.y
            var maxX = first.x + first.width
            var maxY = first.y + first.height
            for r in rects.dropFirst() {
                minX = min(minX, r.x)
                minY = min(minY, r.y)
                maxX = max(maxX, r.x + r.width)
                maxY = max(maxY, r.y + r.height)
            }
            return CompositeRect(x: minX, y: minY, width: max(1e-4, maxX - minX), height: max(1e-4, maxY - minY))
        }
    }

    private static func buildStretch(
        index: Int,
        multiStretch: Bool,
        startSeconds: Double,
        endSeconds: Double,
        samples: [EvaluatedSample],
        frameSize: CGSize,
        isUnsure: Bool
    ) -> CompositeRegionStretch {
        var clusters: [PanelCluster] = []

        for sample in samples {
            var matchedClusterIndices: Set<Int> = []
            for panel in sample.panels {
                var bestIdx: Int?
                var bestIoU: Double = 0.58
                for (cIdx, cluster) in clusters.enumerated() where !matchedClusterIndices.contains(cIdx) {
                    guard cluster.role == panel.role else { continue }
                    let score = iou(cluster.meanRect, panel.rect)
                    if score > bestIoU {
                        bestIoU = score
                        bestIdx = cIdx
                    }
                }
                if let idx = bestIdx {
                    matchedClusterIndices.insert(idx)
                    clusters[idx].rects.append(panel.rect)
                    clusters[idx].confidences.append(panel.confidence)
                    if let lbl = panel.label, !lbl.isEmpty {
                        clusters[idx].labels.append(lbl)
                    }
                } else {
                    clusters.append(PanelCluster(
                        role: panel.role,
                        rects: [panel.rect],
                        confidences: [panel.confidence],
                        labels: panel.label.map { [$0] } ?? []
                    ))
                }
            }
        }

        // Never drop panels seen once: keep every detected cluster.
        var stableClusters = clusters

        let roleOrder: [CompositeRegionRole: Int] = [.screen: 0, .content: 1, .camera: 2, .ignore: 3]
        stableClusters.sort { lhs, rhs in
            let lo = roleOrder[lhs.role] ?? 9
            let ro = roleOrder[rhs.role] ?? 9
            if lo != ro { return lo < ro }
            let lr = lhs.meanRect
            let rr = rhs.meanRect
            if abs(lr.y - rr.y) > 0.03 { return lr.y < rr.y }
            return lr.x < rr.x
        }

        var roleCounts: [CompositeRegionRole: Int] = [:]
        var regions: [CompositeDetectedRegion] = []
        let prefix = multiStretch ? "s\(index + 1)-" : ""

        for cluster in stableClusters {
            let count = (roleCounts[cluster.role] ?? 0) + 1
            roleCounts[cluster.role] = count

            // Bounding union for .ignore and .camera so shifting tiles never leak edges; mean for steady .screen.
            let rawRect = (cluster.role == .ignore || cluster.role == .camera) ? cluster.boundingRect : cluster.meanRect
            let rect = clampedRect(rawRect) ?? .full
            let pxW = max(1, Int((rect.width * Double(frameSize.width)).rounded()))
            let pxH = max(1, Int((rect.height * Double(frameSize.height)).rounded()))
            // A screen is only as certain as its least certain look, so a learner in its place never averages away.
            let avgConf = cluster.role == .screen ? cluster.confidences.min() ?? 0
                : cluster.confidences.reduce(0, +) / Double(max(1, cluster.confidences.count))
            let stabilityBoost = Double(cluster.rects.count) / Double(max(1, samples.count))
            let finalConf = min(0.99, max(0.05, avgConf * (0.75 + 0.25 * stabilityBoost)))

            let resolvedLabel: String
            if let ocrNameLabel = mostFrequentLabel(in: cluster.labels, preferNamedCamera: cluster.role == .camera) {
                resolvedLabel = ocrNameLabel
            } else {
                switch cluster.role {
                case .screen: resolvedLabel = count == 1 ? "Screen" : "Screen \(count)"
                case .camera: resolvedLabel = "Camera \(count)"
                case .content: resolvedLabel = count == 1 ? "Content" : "Content \(count)"
                case .ignore: resolvedLabel = "Ignore \(count)"
                }
            }

            regions.append(CompositeDetectedRegion(
                id: "\(prefix)\(cluster.role.rawValue)-\(count)",
                role: cluster.role,
                rect: rect,
                pixelSize: CompositePixelSize(width: pxW, height: pxH),
                confidence: finalConf,
                label: resolvedLabel,
                isPresenter: false
            ))
        }

        return CompositeRegionStretch(
            id: "stretch-\(index + 1)",
            startSeconds: startSeconds,
            endSeconds: max(startSeconds + 0.001, endSeconds),
            regions: regions,
            isUnsure: isUnsure
        )
    }

    private static func mostFrequentLabel(in labels: [String], preferNamedCamera: Bool) -> String? {
        guard !labels.isEmpty else { return nil }
        let filtered: [String]
        if preferNamedCamera {
            let named = labels.filter { $0.contains("·") }
            filtered = named.isEmpty ? labels : named
        } else {
            filtered = labels
        }
        var counts: [String: Int] = [:]
        for label in filtered {
            counts[label, default: 0] += 1
        }
        return counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }?.key
    }

    private static func significantPanels(_ panels: [SampleClassifiedPanel]) -> [SampleClassifiedPanel] {
        panels.filter { panel in
            if panel.role != .ignore { return true }
            return (panel.rect.width * panel.rect.height) >= 0.04
        }
    }

    /// Checks whether `current` continues the same layout stretch as `anchor` / `previous`.
    /// - Geometry (box) must match `anchor` (`IoU >= 0.65`).
    /// - A camera whose name was read once (`knownName`) stays the same camera while no name is read,
    ///   unless a DIFFERENT name appears or the consecutive picture changes abruptly (a cut).
    /// - An unnamed camera continues across ordinary movement and splits on an abrupt consecutive cut
    ///   (or extreme total-scene change from `anchor`).
    /// Returns updated per-anchor known names if matched, or `nil` to split.
    private static func matchLayoutContinuingSegment(
        anchor: [SampleClassifiedPanel],
        previous: [SampleClassifiedPanel],
        current: [SampleClassifiedPanel],
        knownNames: [String?]
    ) -> [String?]? {
        let a = significantPanels(anchor)
        let p = significantPanels(previous)
        let b = significantPanels(current)
        guard a.count == b.count else { return nil }
        if a.isEmpty { return [] }

        var nextNames = knownNames.count == a.count
            ? knownNames
            : a.map { $0.role == .camera ? normalizedParticipantName(from: $0.label) : nil }
        var usedB: Set<Int> = []

        for (idxA, panelA) in a.enumerated() {
            var matched = false
            let knownName = panelA.role == .camera ? nextNames[idxA] : nil
            let prevPanel = p.first { $0.role == panelA.role && iou(panelA.rect, $0.rect) >= 0.65 }

            for (idxB, panelB) in b.enumerated() where !usedB.contains(idxB) {
                guard panelA.role == panelB.role && iou(panelA.rect, panelB.rect) >= 0.65 else { continue }
                // The same box that no longer looks like a shared screen may be a person.
                if panelA.role == .screen,
                   (panelA.confidence >= minimumConfidentScreenConfidence) != (panelB.confidence >= minimumConfidentScreenConfidence) {
                    continue
                }
                if panelA.role == .camera {
                    let nameB = normalizedParticipantName(from: panelB.label)
                    if let knownName, let nameB {
                        if knownName != nameB { continue }
                    } else if knownName != nil && nameB == nil {
                        // Name was read once and pill auto-hid: stay the same camera unless the picture cuts abruptly.
                        if isAbruptCut(prevPanel?.thumbnail, panelB.thumbnail, maxMeanDiff: 28.0, maxJumpFrac: 0.45) {
                            continue
                        }
                    } else if knownName == nil, let nameB {
                        // Previously unnamed camera now shows a name: split if picture cut or thumbnails unavailable.
                        if let prevThumb = prevPanel?.thumbnail, let currThumb = panelB.thumbnail,
                           !prevThumb.isEmpty, prevThumb.count == currThumb.count {
                            if isAbruptCut(prevThumb, currThumb, maxMeanDiff: 24.0, maxJumpFrac: 0.40) {
                                continue
                            }
                            nextNames[idxA] = nameB
                        } else {
                            continue
                        }
                    } else {
                        // Unnamed camera: tolerate ordinary presenter motion, split on an abrupt cut or huge total change.
                        if isAbruptCut(prevPanel?.thumbnail, panelB.thumbnail, maxMeanDiff: 26.0, maxJumpFrac: 0.40) {
                            continue
                        }
                        if isAbruptCut(panelA.thumbnail, panelB.thumbnail, maxMeanDiff: 42.0, maxJumpFrac: 0.60) {
                            continue
                        }
                    }
                }
                usedB.insert(idxB)
                matched = true
                break
            }
            if !matched { return nil }
        }
        return nextNames
    }

    private static func isAbruptCut(
        _ a: [UInt8]?,
        _ b: [UInt8]?,
        maxMeanDiff: Double,
        maxJumpFrac: Double
    ) -> Bool {
        guard let a, let b, !a.isEmpty, a.count == b.count else { return false }
        var total = 0
        var jumped = 0
        for idx in 0..<a.count {
            let diff = abs(Int(a[idx]) - Int(b[idx]))
            total += diff
            if diff >= 35 { jumped += 1 }
        }
        let meanDiff = Double(total) / Double(a.count)
        let jumpFrac = Double(jumped) / Double(a.count)
        return meanDiff > maxMeanDiff || jumpFrac > maxJumpFrac
    }

    // MARK: - Resolution Warnings

    /// Inspects every planned slot in `plan` and flags any region or zoomed focus crop enlarged past `threshold`
    /// (default `1.5×`), accounting for both `source.region.rect` and `plannedSlot.focusRegion`.
    public static func resolutionWarnings(
        for plan: CompositePlan,
        sourceNaturalSizes: [String: CGSize],
        threshold: Double = 1.5
    ) -> [CompositeRegionResolutionWarning] {
        guard threshold.isFinite, threshold > 0 else { return [] }
        var warnings: [CompositeRegionResolutionWarning] = []

        for scene in plan.scenes {
            for plannedSlot in scene.slots {
                if plannedSlot.slot.isHidden || plannedSlot.slot.effectiveOpacity <= 0 {
                    continue
                }
                guard let sourceID = plannedSlot.sourceID,
                      let source = plan.project.source(forID: sourceID) else {
                    continue
                }
                guard let naturalSize = sourceNaturalSizes[sourceID]
                    ?? sourceNaturalSizes[source.path]
                    ?? sourceNaturalSizes[source.resolvedURL().standardizedFileURL.path],
                      naturalSize.width > 0, naturalSize.height > 0 else {
                    continue
                }

                var effectiveW = Double(naturalSize.width)
                var effectiveH = Double(naturalSize.height)
                if let region = source.region {
                    effectiveW *= region.rect.width
                    effectiveH *= region.rect.height
                }
                if let focus = plannedSlot.focusRegion {
                    effectiveW *= focus.width
                    effectiveH *= focus.height
                }
                guard effectiveW > 0, effectiveH > 0 else { continue }

                let targetW = Double(plannedSlot.frameTopLeft.width)
                let targetH = Double(plannedSlot.frameTopLeft.height)
                guard targetW > 0, targetH > 0 else { continue }

                let scaleX = targetW / effectiveW
                let scaleY = targetH / effectiveH
                let scaleFactor: Double
                switch plannedSlot.slot.fit {
                case .fill:
                    scaleFactor = max(scaleX, scaleY)
                case .fit:
                    scaleFactor = min(scaleX, scaleY)
                }

                guard scaleFactor > threshold + 1e-6 else { continue }

                let srcPx = CompositePixelSize(width: max(1, Int(effectiveW.rounded())), height: max(1, Int(effectiveH.rounded())))
                let dstPx = CompositePixelSize(width: max(1, Int(targetW.rounded())), height: max(1, Int(targetH.rounded())))
                let roundedScale = (scaleFactor * 10.0).rounded() / 10.0
                let label = source.label ?? source.role.rawValue.capitalized
                let isFullFrameCamera = source.role == .camera
                    && plannedSlot.frameTopLeft.width >= plan.canvasSize.width * 0.85
                    && plannedSlot.frameTopLeft.height >= plan.canvasSize.height * 0.85

                let message: String
                if isFullFrameCamera {
                    message = "\(label) (\(srcPx.width)×\(srcPx.height)) is enlarged \(String(format: "%.1f", roundedScale))× to fill \(dstPx.width)×\(dstPx.height) and will look soft at full frame."
                } else {
                    message = "\(label) (\(srcPx.width)×\(srcPx.height)) is enlarged \(String(format: "%.1f", roundedScale))× in slot '\(plannedSlot.slot.id)' (\(dstPx.width)×\(dstPx.height)) and may look soft."
                }

                warnings.append(CompositeRegionResolutionWarning(
                    id: "\(scene.sceneID):\(plannedSlot.slot.id):\(sourceID)",
                    sceneID: scene.sceneID,
                    sourceID: sourceID,
                    slotRole: plannedSlot.slot.role,
                    sourcePixelSize: srcPx,
                    targetPixelSize: dstPx,
                    scaleFactor: scaleFactor,
                    message: message
                ))
            }
        }
        return warnings
    }

    // MARK: - Default-Deny Allowlist (Single Source of Truth)

    /// Returns the rectangles (normalized top-left `0...1`) that may be shown from `sourcePath` at `timeSeconds`
    /// while Hide Participants is on. Everything outside these rectangles is solidly covered.
    ///
    /// Rules:
    /// - When `hideIgnoredRegions == false`: returns `[.full]` (unchanged).
    /// - When `hideIgnoredRegions == true`:
    ///   - A still image with no regions returns `[.full]`.
    ///   - A video with no regions returns `[]` (covered until regions are found).
    ///   - Any time outside `checkedRanges`, outside every stretch, on the file's last frame (`>= endSeconds`),
    ///     in an unchecked (`.notChecked`) or `.keptCovered` stretch, or with a non-matching path returns `[]`.
    ///   - In a `.shownAsFound` stretch inside `checkedRanges`, returns ONLY:
    ///     1. a confident shared screen (in a non-unsure stretch) or the screen chosen with Show Screen;
    ///     2. the camera confirmed with This Is Me in that stretch.
    private struct FrameAllowlist {
        let shown: [CompositeRect]
        let covers: [CompositeRect]
        let allAllowed: Bool
        let allowedSourceIDs: Set<String>
    }

    private static func evaluateAllowlist(
        in project: CompositeProject,
        sourcePath: String,
        atNativeSeconds timeSeconds: Double,
        baseDirectory: URL? = nil
    ) -> FrameAllowlist {
        guard project.hideIgnoredRegions else {
            return FrameAllowlist(shown: [.full], covers: [], allAllowed: true, allowedSourceIDs: [])
        }
        let canon = canonicalFilePath(sourcePath, relativeTo: baseDirectory)
        let matchingSources = project.sources.filter {
            $0.path == sourcePath || canonicalFilePath($0.path, relativeTo: baseDirectory) == canon
        }
        let hasRegions = matchingSources.contains(where: { $0.region != nil })
            || project.regionStretches.contains(where: {
                $0.sourcePath == sourcePath || canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canon
            })

        if !hasRegions {
            let url = CompositeSource.resolveFilePath(sourcePath, relativeTo: baseDirectory)
            let isStillOnly = (!matchingSources.isEmpty && matchingSources.allSatisfy { $0.isStillImage || MediaFormats.isStill($0.resolvedURL(relativeTo: baseDirectory)) })
                || (matchingSources.isEmpty && MediaFormats.isStill(url))
            return isStillOnly
                ? FrameAllowlist(shown: [.full], covers: [], allAllowed: true, allowedSourceIDs: [])
                : FrameAllowlist(shown: [], covers: [], allAllowed: false, allowedSourceIDs: [])
        }

        guard timeSeconds.isFinite, timeSeconds >= 0 else {
            return FrameAllowlist(shown: [], covers: [], allAllowed: false, allowedSourceIDs: [])
        }

        // Unchecked time is ALWAYS covered.
        guard isTimeChecked(timeSeconds, forCanonicalPath: canon, rawPath: sourcePath, in: project, baseDirectory: baseDirectory) else {
            return FrameAllowlist(shown: [], covers: [], allAllowed: false, allowedSourceIDs: [])
        }

        // Strict half-open stretch lookup: outside every stretch and the file's last frame (`t >= endSeconds`) return `[]`.
        guard let state = stretchState(in: project, sourcePath: sourcePath, atNativeSeconds: timeSeconds, baseDirectory: baseDirectory),
              state.review == .shownAsFound else {
            return FrameAllowlist(shown: [], covers: [], allAllowed: false, allowedSourceIDs: [])
        }

        var allowed: [CompositeRect] = []
        var covers: [CompositeRect] = []
        var allowedIDs: Set<String> = []
        for src in matchingSources {
            guard let region = src.region, region.covers(timeSeconds: timeSeconds) else { continue }
            let isAllowed: Bool
            switch src.role {
            case .screen:
                isAllowed = state.shownScreenID == src.id
            case .camera:
                isAllowed = state.confirmedCameraID == src.id
            case .content, .background, .voice, .music:
                isAllowed = false
            }
            if isAllowed {
                allowed.append(region.rect)
                allowedIDs.insert(src.id)
            } else {
                // Every disallowed regional source covering this time (floating learner camera, content,
                // unapproved screen) is solidly covered on top of any shown rectangle.
                covers.append(region.rect)
            }
        }
        for ignore in project.ignoreRegions where ignore.covers(timeSeconds: timeSeconds) {
            if ignore.sourcePath == sourcePath || canonicalFilePath(ignore.sourcePath, relativeTo: baseDirectory) == canon {
                covers.append(ignore.rect)
            }
        }
        return FrameAllowlist(
            shown: allowed,
            covers: allowed.isEmpty ? [] : covers,
            allAllowed: false,
            allowedSourceIDs: allowedIDs
        )
    }

    /// Single shared privacy decision used by both offline rendering (`CompositeRender`) and live preview
    /// (`CompositePlaybackEngine`): returns the `shown` rectangles (to reveal rounded inwards) and the `covers`
    /// rectangles on top (every disallowed regional source or ignored region covering `timeSeconds`, to cover
    /// solidly rounded outwards).
    public static func frameRedaction(
        in project: CompositeProject,
        sourcePath: String,
        atNativeSeconds timeSeconds: Double,
        baseDirectory: URL? = nil
    ) -> (shown: [CompositeRect], covers: [CompositeRect]) {
        let result = evaluateAllowlist(
            in: project,
            sourcePath: sourcePath,
            atNativeSeconds: timeSeconds,
            baseDirectory: baseDirectory
        )
        return (shown: result.shown, covers: result.covers)
    }

    public static func shownRects(
        in project: CompositeProject,
        sourcePath: String,
        atNativeSeconds timeSeconds: Double,
        baseDirectory: URL? = nil
    ) -> [CompositeRect] {
        frameRedaction(
            in: project,
            sourcePath: sourcePath,
            atNativeSeconds: timeSeconds,
            baseDirectory: baseDirectory
        ).shown
    }

    /// The unanswered question that leaves the whole picture covered at `masterSeconds`, or nil when something shows,
    /// a title card is up, or the cover was chosen.
    public static func issueCoveringPicture(
        of plan: CompositePlan,
        atMasterSeconds masterSeconds: Double,
        issues: [CompositePrivacyIssue],
        baseDirectory: URL? = nil
    ) -> CompositePrivacyIssue? {
        let project = plan.project
        guard project.hideIgnoredRegions else { return nil }
        let base = baseDirectory
        let issue = issues.first { issue in
            guard issue.kind != .visibleRegion, let path = issue.sourcePath,
                  let source = project.sources.first(where: { $0.path == path })
                    ?? project.sources.first(where: {
                        canonicalFilePath($0.path, relativeTo: base) == canonicalFilePath(path, relativeTo: base)
                    }) else { return false }
            let native = CompositeProject.nativeTime(for: source, atMasterSeconds: masterSeconds)
            // The end counts, because the last frame of a recording is covered too.
            return native >= issue.startSeconds - 1e-3 && native <= (issue.endSeconds ?? .infinity) + 1e-3
        }
        guard let issue,
              let state = plan.frameState(at: CMTime(seconds: masterSeconds, preferredTimescale: 600)),
              state.scene.titleCard == nil else { return nil }
        let samples = Array(state.slotSamples.values) + Array(state.outgoingSlotSamples.values)
        let somethingShows = samples.contains { sample in
            guard let source = project.source(forID: sample.sourceID) else { return false }
            if source.region != nil {
                return isSourceAllowedWhenHidingOthers(source, in: project, atMasterSeconds: masterSeconds, baseDirectory: base)
            }
            return !shownRects(
                in: project, sourcePath: source.path,
                atNativeSeconds: CompositeProject.nativeTime(for: source, atMasterSeconds: masterSeconds),
                baseDirectory: base
            ).isEmpty
        }
        return somethingShows ? nil : issue
    }

    private static func probeNativeSeconds(for source: CompositeSource, region: CompositeSourceRegion) -> Double {
        let start = max(0, region.startSeconds ?? 0)
        if let end = region.endSeconds ?? source.durationSeconds, end > start {
            return start + min(1e-4, (end - start) * 0.5)
        }
        return start + 1e-4
    }

    /// Returns whether `source` is allowed to occupy a slot, picker, focus cycle, or `{camera}` token
    /// when `project.hideIgnoredRegions` is on. Consults the same allowlist as `shownRects`.
    public static func isSourceAllowedWhenHidingOthers(
        _ source: CompositeSource,
        in project: CompositeProject,
        atMasterSeconds masterSeconds: Double? = nil,
        baseDirectory: URL? = nil
    ) -> Bool {
        guard project.hideIgnoredRegions else { return true }
        let nativeSeconds: Double
        if let region = source.region {
            nativeSeconds = masterSeconds.map {
                CompositeProject.nativeTime(for: source, atMasterSeconds: $0)
            } ?? probeNativeSeconds(for: source, region: region)
        } else {
            nativeSeconds = masterSeconds.map {
                CompositeProject.nativeTime(for: source, atMasterSeconds: $0)
            } ?? 0
        }
        let result = evaluateAllowlist(
            in: project,
            sourcePath: source.path,
            atNativeSeconds: nativeSeconds,
            baseDirectory: baseDirectory
        )
        return result.allAllowed || result.allowedSourceIDs.contains(source.id)
    }

    /// Returns `true` when `source` is the confirmed presenter ("This Is Me") in its saved stretch state.
    public static func isConfirmedPresenter(
        _ source: CompositeSource,
        in project: CompositeProject,
        baseDirectory: URL? = nil
    ) -> Bool {
        guard source.role == .camera, let region = source.region else { return false }
        let probeTime = probeNativeSeconds(for: source, region: region)
        guard let state = stretchState(
            in: project,
            sourcePath: source.path,
            atNativeSeconds: probeTime,
            baseDirectory: baseDirectory
        ) else { return false }
        return state.review == .shownAsFound && state.confirmedCameraID == source.id
    }

    /// Builds a duration-seconds lookup map keyed by source ID, raw path, and canonical path.
    public static func durationSecondsMap(
        from sourceDurations: [String: CMTime],
        project: CompositeProject,
        baseDirectory: URL? = nil
    ) -> [String: Double] {
        var result: [String: Double] = [:]
        for (key, cm) in sourceDurations where cm.isNumeric && cm.seconds.isFinite && cm.seconds > 0 {
            result[key] = cm.seconds
        }
        for source in project.sources {
            let probed = result[source.id]
            let stored = source.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            if let dur = [probed, stored].compactMap({ $0 }).max(), dur > 0 {
                result[source.id] = max(result[source.id] ?? 0, dur)
                result[source.path] = max(result[source.path] ?? 0, dur)
                let canon = canonicalFilePath(source.path, relativeTo: baseDirectory)
                result[canon] = max(result[canon] ?? 0, dur)
            }
        }
        return result
    }

    /// Looks up the saved `CompositeRegionStretchState` matching `sourcePath` and covering `timeSeconds`.
    public static func stretchState(
        in project: CompositeProject,
        sourcePath: String,
        atNativeSeconds timeSeconds: Double,
        baseDirectory: URL? = nil
    ) -> CompositeRegionStretchState? {
        guard !project.regionStretches.isEmpty, timeSeconds.isFinite, timeSeconds >= 0 else {
            return nil
        }
        let canon = canonicalFilePath(sourcePath, relativeTo: baseDirectory)
        return project.regionStretches.first { state in
            guard state.covers(timeSeconds: timeSeconds) else { return false }
            return state.sourcePath == sourcePath || canonicalFilePath(state.sourcePath, relativeTo: baseDirectory) == canon
        }
    }

    /// Identifies the file now at `path` by its size and the time it was last changed. Nil when there is none.
    public static func fileRevision(at path: String, relativeTo baseDirectory: URL? = nil) -> String? {
        var info = stat()
        guard stat(CompositeSource.resolveFilePath(path, relativeTo: baseDirectory).mediaFile.path, &info) == 0 else { return nil }
        return "\(info.st_size)-\(Int(info.st_mtimespec.tv_sec) * 1_000_000_000 + info.st_mtimespec.tv_nsec)"
    }

    /// The revision of the recording that its saved checks were made on.
    public static func checkedFileRevision(
        in project: CompositeProject, sourcePath: String, baseDirectory: URL? = nil
    ) -> String? {
        let canon = canonicalFilePath(sourcePath, relativeTo: baseDirectory)
        return project.checkedRanges?.first { canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canon }?
            .ranges.first?.fileRevision
    }

    /// The checked times of a recording that were found in the file now at its path.
    private static func currentCheckedRanges(
        forCanonicalPath canon: String, rawPath: String, in project: CompositeProject, baseDirectory: URL?
    ) -> [CompositeCheckedTimeRange] {
        guard let entry = project.checkedRanges?.first(where: {
            $0.sourcePath == rawPath || canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canon
        }) else { return [] }
        let revision = fileRevision(at: canon)
        return entry.ranges.filter { $0.fileRevision == revision }
    }

    /// Resets every privacy check, confirmation, and checked time range for `affectedPaths` (or all recordings when `nil`).
    /// Used when a recording file is replaced, relinked, or replayed onto a different file.
    public static func resettingPrivacyChecks(
        in project: CompositeProject,
        forSourcePaths affectedPaths: Set<String>? = nil,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        var copy = project
        let canonicalTargets: Set<String>? = affectedPaths.map { paths in
            Set(paths.map { canonicalFilePath($0, relativeTo: baseDirectory) })
        }
        func matches(_ path: String) -> Bool {
            guard let canonicalTargets else { return true }
            return canonicalTargets.contains(canonicalFilePath(path, relativeTo: baseDirectory))
        }

        for idx in copy.regionStretches.indices where matches(copy.regionStretches[idx].sourcePath) {
            copy.regionStretches[idx].review = .notChecked
            copy.regionStretches[idx].confirmedCameraID = nil
            copy.regionStretches[idx].shownScreenID = nil
        }
        if let checked = copy.checkedRanges {
            let remaining = checked.filter { !matches($0.sourcePath) }
            copy.checkedRanges = remaining.isEmpty ? nil : remaining
        }
        return copy
    }

    private static func isTimeChecked(
        _ timeSeconds: Double,
        forCanonicalPath canon: String,
        rawPath: String,
        in project: CompositeProject,
        baseDirectory: URL?
    ) -> Bool {
        let eps = 1e-9
        return currentCheckedRanges(
            forCanonicalPath: canon, rawPath: rawPath, in: project, baseDirectory: baseDirectory
        ).contains { range in
            timeSeconds >= range.startSeconds - eps && timeSeconds < range.endSeconds - eps
        }
    }

    // MARK: - Privacy Check (Honest Issue List)

    /// Lists every concrete privacy issue in `project`:
    /// 1. Videos with no regions while Hide Participants is on (`missingRegions`).
    /// 2. Unchecked stretches (`needsReview`), coalescing adjoining unsure/gap stretches into one row with a plain summary.
    /// 3. Parts of a recording nobody looked at (`uncheckedRange`), including unknown recording duration.
    /// 4. People or panels that may show while Hide Participants is off (`visibleRegion`).
    ///
    /// Turning on Hide Participants never empties this list on its own.
    public static func privacyIssues(
        in project: CompositeProject,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> [CompositePrivacyIssue] {
        var issues: [CompositePrivacyIssue] = []

        struct RecordingInfo {
            let rawPath: String
            let canonPath: String
            var duration: Double?
            var isStillOnly: Bool
            var hasRegions: Bool
        }
        var recordingsByCanon: [String: RecordingInfo] = [:]
        var recordingOrder: [String] = []

        func registerRecording(rawPath: String, duration: Double?, isStill: Bool, hasRegions: Bool) {
            let canon = canonicalFilePath(rawPath, relativeTo: baseDirectory)
            if var existing = recordingsByCanon[canon] {
                if let duration, duration.isFinite, duration > 0 {
                    existing.duration = max(existing.duration ?? 0, duration)
                }
                existing.isStillOnly = existing.isStillOnly && isStill
                existing.hasRegions = existing.hasRegions || hasRegions
                recordingsByCanon[canon] = existing
            } else {
                recordingOrder.append(canon)
                recordingsByCanon[canon] = RecordingInfo(
                    rawPath: rawPath,
                    canonPath: canon,
                    duration: (duration?.isFinite == true && (duration ?? 0) > 0) ? duration : nil,
                    isStillOnly: isStill,
                    hasRegions: hasRegions
                )
            }
        }

        for src in project.sources where src.role.isVisual {
            let url = src.resolvedURL(relativeTo: baseDirectory)
            let isStill = src.isStillImage || MediaFormats.isStill(url)
            let canon = canonicalFilePath(src.path, relativeTo: baseDirectory)
            let probed = sourceDurations[src.id] ?? sourceDurations[src.path] ?? sourceDurations[canon]
            // Only probed duration or explicit source duration counts as known (never region/stretch endSeconds).
            let knownDur = [probed, src.durationSeconds]
                .compactMap { $0 }
                .filter { $0.isFinite && $0 > 0 }
                .max()
            registerRecording(rawPath: src.path, duration: knownDur, isStill: isStill, hasRegions: src.region != nil)
        }
        for stretch in project.regionStretches {
            let canon = canonicalFilePath(stretch.sourcePath, relativeTo: baseDirectory)
            let probed = sourceDurations[stretch.sourcePath] ?? sourceDurations[canon]
            let knownDur = probed.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            registerRecording(rawPath: stretch.sourcePath, duration: knownDur, isStill: false, hasRegions: true)
        }
        for ignore in project.ignoreRegions {
            let canon = canonicalFilePath(ignore.sourcePath, relativeTo: baseDirectory)
            let probed = sourceDurations[ignore.sourcePath] ?? sourceDurations[canon]
            let knownDur = probed.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let hasRegions = recordingsByCanon[canon]?.hasRegions ?? false
            registerRecording(rawPath: ignore.sourcePath, duration: knownDur, isStill: false, hasRegions: hasRegions)
        }

        let isRegionalProject = recordingOrder.contains { recordingsByCanon[$0]?.hasRegions == true }
            || !project.ignoreRegions.isEmpty
            || project.checkedRanges != nil

        // A project of separate files with no regions and Hide Participants off has nobody to hide.
        if !project.hideIgnoredRegions && !isRegionalProject {
            return []
        }

        // 1. Hide Participants on + a video in the project has no regions -> covered and listed as "Find the regions first".
        if project.hideIgnoredRegions {
            for canon in recordingOrder {
                guard let info = recordingsByCanon[canon], !info.hasRegions, !info.isStillOnly else { continue }
                issues.append(CompositePrivacyIssue(
                    id: "missing-regions:\(canon)",
                    kind: .missingRegions,
                    startSeconds: 0,
                    endSeconds: info.duration,
                    message: "Find the regions first",
                    sourcePath: info.rawPath
                ))
            }
        }

        // 2. When Hide Participants is OFF on a regional project, warn about people/panels that may show.
        if !project.hideIgnoredRegions && isRegionalProject {
            var reportedVisibleIDs: Set<String> = []
            for ignore in project.ignoreRegions where reportedVisibleIDs.insert(ignore.id).inserted {
                let name = ignore.label?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (name?.isEmpty == false) ? name! : "An ignored region"
                issues.append(CompositePrivacyIssue(
                    id: "visible:\(ignore.id)",
                    kind: .visibleRegion,
                    startSeconds: max(0, ignore.startSeconds ?? 0),
                    endSeconds: ignore.endSeconds,
                    message: "Hide Participants is off — \(label) may show.",
                    sourcePath: ignore.sourcePath,
                    regionID: ignore.id
                ))
            }
            for src in project.sources where src.region != nil {
                let needsWarn = (src.role == .camera && !isConfirmedPresenter(src, in: project, baseDirectory: baseDirectory))
                    || src.role == .content
                    || (src.role == .screen && !isConfidentScreen(src.region!))
                guard needsWarn, reportedVisibleIDs.insert(src.id).inserted else { continue }
                let label = (src.label ?? src.region?.label)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = (label?.isEmpty == false) ? label! : src.role.rawValue.capitalized
                issues.append(CompositePrivacyIssue(
                    id: "visible-src:\(src.id)",
                    kind: .visibleRegion,
                    startSeconds: max(0, src.region?.startSeconds ?? 0),
                    endSeconds: src.region?.endSeconds,
                    message: "Hide Participants is off — \(name) may show.",
                    sourcePath: src.path,
                    regionID: src.id
                ))
            }
        }

        // 3. Unchecked stretches (coalescing adjoining unsure/gap stretches into ONE row with plain summary).
        let effectiveStretches = project.regionStretches

        for canon in recordingOrder {
            guard let info = recordingsByCanon[canon], info.hasRegions else { continue }

            let recordingSources = project.sources.filter {
                $0.region != nil && ($0.path == info.rawPath || canonicalFilePath($0.path, relativeTo: baseDirectory) == canon)
            }
            let recordingIgnores = project.ignoreRegions.filter {
                $0.sourcePath == info.rawPath || canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canon
            }
            let recordingStretches = effectiveStretches
                .filter { $0.sourcePath == info.rawPath || canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canon }
                .sorted { $0.startSeconds < $1.startSeconds }

            let uncheckedStretches = recordingStretches.filter { $0.review == .notChecked }

            func sourcesIn(_ st: CompositeRegionStretchState) -> [CompositeSource] {
                let mid = (st.startSeconds + st.endSeconds) * 0.5
                return recordingSources.filter { src in
                    guard let r = src.region else { return false }
                    return r.covers(timeSeconds: mid)
                        || (abs((r.startSeconds ?? 0) - st.startSeconds) <= 0.05 && abs((r.endSeconds ?? (info.duration ?? st.endSeconds)) - st.endSeconds) <= 0.05)
                }
            }

            func ignoresIn(_ st: CompositeRegionStretchState) -> [CompositeIgnoreRegion] {
                let mid = (st.startSeconds + st.endSeconds) * 0.5
                return recordingIgnores.filter { $0.covers(timeSeconds: mid) }
            }

            func sameRowSignature(_ lhs: [CompositeSource], _ rhs: [CompositeSource]) -> Bool {
                let lhsScreens = lhs.filter { $0.role == .screen }
                let rhsScreens = rhs.filter { $0.role == .screen }
                // One Show Screen answers for a row, so its parts must have the same, clearly found screen.
                guard lhsScreens.count == rhsScreens.count,
                      (lhsScreens + rhsScreens).allSatisfy({ ($0.region?.confidence ?? 1) >= minimumConfidentScreenConfidence }),
                      lhsScreens.allSatisfy({ screen in
                          rhsScreens.contains { iou(screen.region?.rect ?? .full, $0.region?.rect ?? .full) >= 0.9 }
                      })
                else { return false }
                let lhsCams = lhs.filter { $0.role == .camera }
                let rhsCams = rhs.filter { $0.role == .camera }
                guard lhsCams.count == rhsCams.count else { return false }
                if lhsCams.isEmpty { return true }
                // Only merge camera rows across stretches when every camera has a matching non-generic name
                // in the same box (never merge unnamed cameras split by an abrupt cut).
                let lhsNames = lhsCams.compactMap { normalizedParticipantName(from: $0.label ?? $0.region?.label) }.sorted()
                let rhsNames = rhsCams.compactMap { normalizedParticipantName(from: $0.label ?? $0.region?.label) }.sorted()
                guard lhsNames.count == lhsCams.count && lhsNames == rhsNames else { return false }
                for camA in lhsCams {
                    let nameA = normalizedParticipantName(from: camA.label ?? camA.region?.label)
                    guard let rA = camA.region?.rect else { return false }
                    let matched = rhsCams.contains { camB in
                        guard normalizedParticipantName(from: camB.label ?? camB.region?.label) == nameA,
                              let rB = camB.region?.rect else { return false }
                        return iou(rA, rB) >= 0.55
                    }
                    if !matched { return false }
                }
                return true
            }

            // Coalesce neighbouring unchecked stretches needing the same answer (and flanking empty/unsure gaps)
            // into ONE row with a plain summary.
            var idx = 0
            while idx < uncheckedStretches.count {
                let first = uncheckedStretches[idx]
                let groupStart = first.startSeconds
                var groupEnd = first.endSeconds
                var groupSources = sourcesIn(first)
                var groupIgnores = ignoresIn(first)
                var groupNote = first.note
                var groupSectionID = first.sectionID
                var nextIdx = idx + 1

                while nextIdx < uncheckedStretches.count {
                    let candidate = uncheckedStretches[nextIdx]
                    guard abs(candidate.startSeconds - groupEnd) <= 0.05 else { break }
                    // Explicit user-added missed sections stay distinct so each can be reviewed by its sectionID.
                    if groupSectionID != nil || candidate.sectionID != nil { break }
                    let candSources = sourcesIn(candidate)
                    let groupHasMedia = !groupSources.isEmpty
                    let candHasMedia = !candSources.isEmpty

                    let canAbsorbEmptyGap = (first.isUnsure || candidate.isUnsure) && (!groupHasMedia || !candHasMedia)
                    let sameAnswer = groupHasMedia && candHasMedia && sameRowSignature(groupSources, candSources)
                        && [groupNote, candidate.note].allSatisfy { $0 != suddenChangeNote && $0 != suddenBusyNote }
                    guard canAbsorbEmptyGap || sameAnswer else { break }

                    groupEnd = max(groupEnd, candidate.endSeconds)
                    if !groupHasMedia && candHasMedia {
                        groupSources = candSources
                        groupIgnores = ignoresIn(candidate)
                        groupNote = candidate.note ?? groupNote
                    } else if groupNote == nil || candidate.note == busyNote && groupNote != suddenBusyNote && groupNote != suddenChangeNote {
                        groupNote = candidate.note
                    }
                    nextIdx += 1
                }

                let screens = groupSources.filter { $0.role == .screen }
                let cameras = groupSources.filter { $0.role == .camera }
                let screenSource = screens.first
                let cameraOptions: [CompositePrivacyIssue.CameraOption] = cameras.map { cam in
                    let raw = (cam.label ?? cam.region?.label)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? cam.id
                    let display = participantName(from: raw) ?? raw
                    return CompositePrivacyIssue.CameraOption(id: cam.id, label: display)
                }

                var summary = describeStretchSummary(
                    screens: screens,
                    cameras: cameras,
                    ignores: groupIgnores,
                    note: groupNote
                )
                if !groupSources.isEmpty {
                    if groupNote == suddenChangeNote || groupNote == suddenBusyNote { summary += ". Someone may have appeared" }
                    if groupNote == busyNote || groupNote == suddenBusyNote {
                        summary += ". So much moves here that someone could appear unnoticed: watch all of it, from "
                            + "\(LuttyTimeFormat.clock(groupStart)) to \(LuttyTimeFormat.clock(groupEnd, rounding: .up)), before you show it"
                    }
                }
                let startKey = Int64((groupStart * 100).rounded())
                let endKey = Int64((groupEnd * 100).rounded())
                issues.append(CompositePrivacyIssue(
                    id: "review:\(canon):\(startKey):\(endKey)",
                    kind: .needsReview,
                    startSeconds: max(0, groupStart),
                    endSeconds: groupEnd,
                    message: summary,
                    sourcePath: info.rawPath,
                    regionID: groupSectionID ?? screenSource?.id ?? cameras.first?.id,
                    canShowScreen: screenSource != nil,
                    screenSourceID: screenSource?.id,
                    cameraOptions: cameraOptions
                ))
                idx = nextIdx
            }

            // 4. Unchecked time ranges (parts nobody looked at).
            let checkedNow = currentCheckedRanges(
                forCanonicalPath: canon, rawPath: info.rawPath, in: project, baseDirectory: baseDirectory)
            // A part explicitly kept covered counts as checked for export without marking it as looked at.
            let keptCoveredRanges: [CompositeCheckedTimeRange] = recordingStretches
                .filter { $0.review == .keptCovered }
                .map { CompositeCheckedTimeRange(startSeconds: $0.startSeconds, endSeconds: $0.endSeconds) }

            let combined = checkedNow + keptCoveredRanges

            // Unknown duration on a non-still video blocks export.
            if !info.isStillOnly, (info.duration == nil || (info.duration ?? 0) <= 0.05) {
                issues.append(CompositePrivacyIssue(
                    id: "unchecked:\(canon):unknown-duration",
                    kind: .uncheckedRange,
                    startSeconds: 0,
                    endSeconds: nil,
                    message: "Recording length could not be read — look again to check it.",
                    sourcePath: info.rawPath
                ))
                continue
            }

            guard !combined.isEmpty else {
                issues.append(CompositePrivacyIssue(
                    id: "unchecked:\(canon):all",
                    kind: .uncheckedRange,
                    startSeconds: 0,
                    endSeconds: info.duration,
                    message: "Not looked at yet — look again or keep covered.",
                    sourcePath: info.rawPath
                ))
                continue
            }

            guard !info.isStillOnly, let totalDur = info.duration, totalDur > 0.05 else {
                continue
            }

            let sortedRanges = combined
                .filter { $0.startSeconds.isFinite && $0.endSeconds.isFinite && $0.endSeconds >= $0.startSeconds }
                .sorted { $0.startSeconds < $1.startSeconds }

            var merged: [CompositeCheckedTimeRange] = []
            for r in sortedRanges {
                let s = max(0, min(totalDur, r.startSeconds))
                let e = max(s, min(totalDur, r.endSeconds))
                if let last = merged.last, s <= last.endSeconds + 0.05 {
                    merged[merged.count - 1].endSeconds = max(last.endSeconds, e)
                } else {
                    merged.append(CompositeCheckedTimeRange(startSeconds: s, endSeconds: e))
                }
            }

            let minGapToReport = 0.25
            var cursor = 0.0
            var gapIdx = 1
            for r in merged {
                if r.startSeconds - cursor >= minGapToReport {
                    issues.append(CompositePrivacyIssue(
                        id: "unchecked:\(canon):\(gapIdx)",
                        kind: .uncheckedRange,
                        startSeconds: cursor,
                        endSeconds: r.startSeconds,
                        message: "Not looked at — look again or keep covered.",
                        sourcePath: info.rawPath
                    ))
                    gapIdx += 1
                }
                cursor = max(cursor, r.endSeconds)
            }
            if totalDur - cursor >= minGapToReport {
                issues.append(CompositePrivacyIssue(
                    id: "unchecked:\(canon):\(gapIdx)",
                    kind: .uncheckedRange,
                    startSeconds: cursor,
                    endSeconds: totalDur,
                    message: "Not looked at — look again or keep covered.",
                    sourcePath: info.rawPath
                ))
            }
        }

        let kindOrder: [CompositePrivacyIssue.Kind: Int] = [
            .missingRegions: 0,
            .visibleRegion: 1,
            .needsReview: 2,
            .uncheckedRange: 3,
        ]
        issues.sort { lhs, rhs in
            if abs(lhs.startSeconds - rhs.startSeconds) > 1e-3 {
                return lhs.startSeconds < rhs.startSeconds
            }
            let lo = kindOrder[lhs.kind] ?? 9
            let ro = kindOrder[rhs.kind] ?? 9
            if lo != ro { return lo < ro }
            return lhs.id < rhs.id
        }
        return issues
    }

    private static func describeStretchSummary(
        screens: [CompositeSource],
        cameras: [CompositeSource],
        ignores: [CompositeIgnoreRegion],
        note: String?
    ) -> String {
        var parts: [String] = []
        if !cameras.isEmpty {
            let names = cameras.compactMap { participantName(from: $0.label ?? $0.region?.label) }
            let camWord = cameras.count == 1 ? "1 camera" : "\(cameras.count) cameras"
            if names.isEmpty {
                parts.append(camWord)
            } else if names.count <= 2 {
                parts.append("\(camWord) (\(names.joined(separator: ", ")))")
            } else {
                parts.append("\(camWord) (\(names[0]), \(names[1]), +\(names.count - 2))")
            }
        }
        if !screens.isEmpty {
            parts.append("shared screen")
        } else if !cameras.isEmpty {
            parts.append("no shared screen")
        }
        if parts.isEmpty {
            let ignoreLabels = ignores.compactMap { $0.label?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if let firstIgnore = ignoreLabels.first {
                parts.append(firstIgnore)
            } else if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                parts.append(note)
            } else {
                parts.append("Unsure section")
            }
        }
        let joined = parts.joined(separator: ", ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// Single shared export-refusal check used by `CompositeRender.export`, the App (Compose, Export, Quick Export,
    /// Menu Bar), and `lutty-cli` (`composite run`, `project export`).
    ///
    /// Returns `nil` when Hide Participants is off, or when no unchecked/unsure part falls inside the exported recording span.
    public static func exportPrivacyBlocker(
        for project: CompositeProject,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil,
        precomputedIssues: [CompositePrivacyIssue]? = nil
    ) -> CompositeExportPrivacyBlocker? {
        guard project.hideIgnoredRegions else { return nil }
        let issues = precomputedIssues ?? privacyIssues(in: project, sourceDurations: sourceDurations, baseDirectory: baseDirectory)
        guard !issues.isEmpty else { return nil }

        let included: [CompositePrivacyIssue] = issues.filter { issue in
            if issue.kind == .missingRegions { return true }
            guard let rawPath = issue.sourcePath else { return true }
            let canon = canonicalFilePath(rawPath, relativeTo: baseDirectory)
            let matchingSources = project.sources.filter {
                $0.path == rawPath || canonicalFilePath($0.path, relativeTo: baseDirectory) == canon
            }
            guard !matchingSources.isEmpty else { return true }
            let issueEnd = issue.endSeconds ?? Double.infinity
            return matchingSources.contains { src in
                let trimStart = src.trimStartSeconds ?? 0.0
                let probed = sourceDurations[src.id] ?? sourceDurations[src.path] ?? sourceDurations[canon]
                let effectiveDuration = [probed, src.durationSeconds]
                    .compactMap { $0 }
                    .filter { $0.isFinite && $0 > 0 }
                    .max()
                let trimEnd = src.trimEndSeconds ?? effectiveDuration ?? Double.infinity
                return max(issue.startSeconds, trimStart) < min(issueEnd, trimEnd) - 1e-4
                    || (abs(issue.startSeconds - issueEnd) <= 1e-4 && issue.startSeconds >= trimStart - 1e-4 && issue.startSeconds <= trimEnd + 1e-4)
            }
        }

        guard let first = included.first else { return nil }
        let message: String
        if first.kind == .missingRegions && included.count == 1 {
            message = "Find the regions first before exporting with Hide Participants on."
        } else {
            let whereText = LuttyTimeFormat.clock(first.startSeconds, rounding: .toNearestOrAwayFromZero)
            message = included.count == 1
                ? "1 part needs checking before exporting (first at \(whereText))."
                : "\(included.count) parts need checking before exporting (first at \(whereText))."
        }
        return CompositeExportPrivacyBlocker(issues: included, firstIssue: first, message: message)
    }

    /// Convenience overload checking `plan.project` and forwarding `plan.sourceDurations`.
    public static func exportPrivacyBlocker(
        for plan: CompositePlan,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> CompositeExportPrivacyBlocker? {
        var merged = durationSecondsMap(from: plan.sourceDurations, project: plan.project, baseDirectory: baseDirectory)
        for (key, value) in sourceDurations where value.isFinite && value > 0 {
            merged[key] = max(merged[key] ?? 0, value)
        }
        return exportPrivacyBlocker(for: plan.project, sourceDurations: merged, baseDirectory: baseDirectory)
    }

    /// Applies an explicit user privacy check choice:
    /// - `.keepCovered`: marks matching stretch(es) or unchecked span `.keptCovered` (never touches `checkedRanges`).
    /// - `.showScreen`: shows the found `.screen` rectangle in a scanned stretch, beside the camera already confirmed there if any.
    ///   Everything else and flanking gaps stay covered.
    /// - `.keepAllCovered`: marks every currently unchecked stretch and unchecked time span `.keptCovered` in one step.
    public static func applyingPrivacyReview(
        _ action: CompositePrivacyReviewAction,
        to project: CompositeProject,
        regionID: String? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        sourcePath: String? = nil,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        var copy = project
        var stretches = copy.regionStretches

        if action == .keepAllCovered {
            for idx in stretches.indices where stretches[idx].review == .notChecked {
                stretches[idx].review = .keptCovered
                stretches[idx].confirmedCameraID = nil
                stretches[idx].shownScreenID = nil
            }
            copy.regionStretches = stretches
            let remaining = privacyIssues(in: copy, sourceDurations: sourceDurations, baseDirectory: baseDirectory)
            for issue in remaining where issue.kind == .uncheckedRange {
                guard let path = issue.sourcePath, let end = issue.endSeconds, end > issue.startSeconds + 1e-4 else {
                    continue
                }
                stretches.append(CompositeRegionStretchState(
                    sourcePath: path,
                    startSeconds: max(0, issue.startSeconds),
                    endSeconds: end,
                    review: .keptCovered,
                    isUnsure: true,
                    note: "Kept covered"
                ))
            }
            stretches.sort { lhs, rhs in
                if lhs.sourcePath != rhs.sourcePath { return lhs.sourcePath < rhs.sourcePath }
                return lhs.startSeconds < rhs.startSeconds
            }
            copy.regionStretches = stretches
            return copy
        }

        var effectiveStart = startSeconds
        var effectiveEnd = endSeconds
        var effectiveSourcePath = sourcePath
        var targetSource = regionID.flatMap { copy.source(forID: $0) }
        var matchedSectionStretch: CompositeRegionStretchState?

        if let regionID {
            if targetSource == nil,
               let sectionMatch = stretches.first(where: { $0.sectionID == regionID }) {
                matchedSectionStretch = sectionMatch
                if effectiveStart == nil { effectiveStart = sectionMatch.startSeconds }
                if effectiveEnd == nil { effectiveEnd = sectionMatch.endSeconds }
                if effectiveSourcePath == nil { effectiveSourcePath = sectionMatch.sourcePath }
            }
            if targetSource == nil && matchedSectionStretch == nil {
                let currentIssues = privacyIssues(in: copy, sourceDurations: sourceDurations, baseDirectory: baseDirectory)
                if let matchedIssue = currentIssues.first(where: { $0.id == regionID }) {
                    if effectiveStart == nil { effectiveStart = matchedIssue.startSeconds }
                    if effectiveEnd == nil { effectiveEnd = matchedIssue.endSeconds }
                    if effectiveSourcePath == nil { effectiveSourcePath = matchedIssue.sourcePath }
                    if let sid = matchedIssue.screenSourceID ?? matchedIssue.regionID {
                        targetSource = copy.source(forID: sid)
                    }
                } else if effectiveStart == nil && effectiveEnd == nil {
                    // Unknown regionID with no explicit time range: refuse to blank the entire recording.
                    return copy
                }
            }
        }

        let resolvedPath = effectiveSourcePath
            ?? targetSource?.path
            ?? matchedSectionStretch?.sourcePath
            ?? stretches.first?.sourcePath
            ?? copy.sources.first(where: { $0.region != nil })?.path
        guard let resolvedPath else { return copy }
        let targetCanon = canonicalFilePath(resolvedPath, relativeTo: baseDirectory)

        let rangeStart = max(0, effectiveStart ?? targetSource?.region?.startSeconds ?? 0)
        let inferredEnd: Double = effectiveEnd
            ?? targetSource?.region?.endSeconds
            ?? sourceDurations[resolvedPath]
            ?? sourceDurations[targetCanon]
            ?? copy.sources.first(where: { canonicalFilePath($0.path, relativeTo: baseDirectory) == targetCanon })?.durationSeconds
            ?? (rangeStart + 1.0)
        let rangeEnd = max(rangeStart + 0.001, inferredEnd)

        let matchingIndices = stretches.indices.filter { idx in
            let st = stretches[idx]
            let sameFile = st.sourcePath == resolvedPath || canonicalFilePath(st.sourcePath, relativeTo: baseDirectory) == targetCanon
            guard sameFile else { return false }
            return st.endSeconds > rangeStart + 1e-4 && st.startSeconds < rangeEnd - 1e-4
        }

        switch action {
        case .keepCovered:
            if matchingIndices.isEmpty {
                stretches.append(CompositeRegionStretchState(
                    sourcePath: resolvedPath,
                    startSeconds: rangeStart,
                    endSeconds: rangeEnd,
                    review: .keptCovered,
                    isUnsure: true,
                    note: "Kept covered"
                ))
            } else {
                for idx in matchingIndices {
                    stretches[idx].review = .keptCovered
                    stretches[idx].confirmedCameraID = nil
                    stretches[idx].shownScreenID = nil
                }
                let minCovered = matchingIndices.map { stretches[$0].startSeconds }.min() ?? rangeStart
                let maxCovered = matchingIndices.map { stretches[$0].endSeconds }.max() ?? rangeEnd
                if minCovered - rangeStart > 0.05 {
                    stretches.append(CompositeRegionStretchState(
                        sourcePath: resolvedPath,
                        startSeconds: rangeStart,
                        endSeconds: minCovered,
                        review: .keptCovered,
                        isUnsure: true,
                        note: "Kept covered"
                    ))
                }
                if rangeEnd - maxCovered > 0.05 {
                    stretches.append(CompositeRegionStretchState(
                        sourcePath: resolvedPath,
                        startSeconds: maxCovered,
                        endSeconds: rangeEnd,
                        review: .keptCovered,
                        isUnsure: true,
                        note: "Kept covered"
                    ))
                }
            }

        case .showScreen:
            var showedAny = false
            for idx in matchingIndices {
                let st = stretches[idx]
                let mid = (st.startSeconds + st.endSeconds) * 0.5
                guard isTimeChecked(mid, forCanonicalPath: targetCanon, rawPath: resolvedPath, in: copy, baseDirectory: baseDirectory) else {
                    continue
                }
                let screenSource: CompositeSource? = {
                    if let targetSource, targetSource.role == .screen,
                       targetSource.region?.covers(timeSeconds: mid) == true {
                        return targetSource
                    }
                    return copy.sources.first { src in
                        guard src.role == .screen, let r = src.region, r.covers(timeSeconds: mid) else { return false }
                        return src.path == resolvedPath || canonicalFilePath(src.path, relativeTo: baseDirectory) == targetCanon
                    }
                }()
                if let screenSource {
                    stretches[idx].review = .shownAsFound
                    stretches[idx].shownScreenID = screenSource.id
                    // A camera already confirmed as "This Is Me" here stays beside the screen.
                    let confirmedCameraID = stretches[idx].confirmedCameraID.flatMap { id in
                        copy.sources.contains { $0.id == id && $0.role == .camera && $0.region?.covers(timeSeconds: mid) == true } ? id : nil
                    }
                    stretches[idx].confirmedCameraID = confirmedCameraID
                    showedAny = true
                    for sIdx in copy.scenes.indices where copy.scenes[sIdx].layoutID != "title-card" && copy.scenes[sIdx].titleCard == nil {
                        let native = CompositeProject.nativeTime(for: screenSource, atMasterSeconds: copy.scenes[sIdx].startSeconds + CompositeProject.sceneProbeSeconds)
                        if st.covers(timeSeconds: native) {
                            copy.scenes[sIdx].focusSourceID = screenSource.id
                            copy.scenes[sIdx].cameraSourceID = confirmedCameraID
                            if confirmedCameraID == nil {
                                copy.scenes[sIdx].layoutID = "screen"
                            } else if ["screen", "camera"].contains(copy.scenes[sIdx].layoutID) {
                                copy.scenes[sIdx].layoutID = "presenter"
                            }
                        }
                    }
                } else {
                    stretches[idx].review = .keptCovered
                    stretches[idx].confirmedCameraID = nil
                    stretches[idx].shownScreenID = nil
                }
            }
            if !showedAny {
                return copy
            }

        case .keepAllCovered:
            break
        }

        stretches.sort { lhs, rhs in
            if lhs.sourcePath != rhs.sourcePath { return lhs.sourcePath < rhs.sourcePath }
            return lhs.startSeconds < rhs.startSeconds
        }
        copy.regionStretches = stretches
        return copy
    }

    // MARK: - Clean-Up Presets

    /// Applies one of the four Plan 81 single-recording clean-up presets using ordinary `CompositeProject` settings.
    public static func applyCleanupPreset(
        _ preset: CompositeCleanupPreset,
        to project: CompositeProject,
        silenceTrim: (start: Double?, end: Double?)? = nil
    ) -> CompositeProject {
        var updated = project

        if updated.scenes.isEmpty {
            let focusID = updated.defaultFocusSourceID(at: 0)
            let secondaryID = updated.defaultSecondarySourceID(excluding: focusID, at: 0)
            let cameraID = updated.defaultCameraSourceID(at: 0)
            updated.scenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: focusID,
                    secondarySourceID: secondaryID,
                    cameraSourceID: cameraID,
                    transitionIn: .cut
                ),
            ]
        }

        switch preset {
        case .tidy:
            if !updated.ignoreRegions.isEmpty
                || updated.sources.contains(where: { $0.region != nil })
                || !updated.regionStretches.isEmpty {
                updated.hideIgnoredRegions = true
            }

            // 2. Apply silence trim bounds and shift non-title-card stretches BEFORE resolving per-scene layouts
            //    so re-applying Tidy is strictly idempotent and Presenter -> Tidy preserves the opening title card.
            if let silenceTrim {
                let validStart = silenceTrim.start.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                let validEnd = silenceTrim.end.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let usableBounds: Bool
                if let s = validStart, let e = validEnd {
                    usableBounds = s < e
                } else {
                    usableBounds = validStart != nil || validEnd != nil
                }
                if usableBounds {
                    let trimmableSources = updated.sources.filter { !$0.isStillImage }
                    let regionalSources = trimmableSources.filter { $0.region != nil }
                    let referenceSources = regionalSources.isEmpty ? trimmableSources : regionalSources
                    let previousTrimStart = referenceSources
                        .compactMap(\.trimStartSeconds)
                        .filter { $0.isFinite && $0 >= 0 }
                        .min() ?? 0
                    let baseOffset = referenceSources
                        .map(\.offsetSeconds)
                        .filter(\.isFinite)
                        .min() ?? 0

                    let trimsBefore = updated.sources.map(\.trimStartSeconds)
                    for idx in updated.sources.indices where !updated.sources[idx].isStillImage {
                        let dur = updated.sources[idx].durationSeconds
                        if let s = validStart, (dur == nil || s < dur!) {
                            updated.sources[idx].trimStartSeconds = s
                        }
                        if let e = validEnd {
                            let clampedEnd = dur.map { min($0, e) } ?? e
                            let effectiveStart = updated.sources[idx].trimStartSeconds ?? 0
                            if clampedEnd > effectiveStart {
                                updated.sources[idx].trimEndSeconds = clampedEnd
                            }
                        }
                    }

                    if let validStart, updated.sources.map(\.trimStartSeconds) != trimsBefore {
                        // Footage already removed doesn't move anything when the trim passes over it.
                        let removed = referenceSources.first?.removedSeconds(
                            from: min(previousTrimStart, validStart), to: max(previousTrimStart, validStart)) ?? 0
                        let delta = validStart - previousTrimStart - (validStart >= previousTrimStart ? removed : -removed)
                        if abs(delta) > 1e-9 {
                            let eps = 1e-6
                            for idx in updated.scenes.indices {
                                let isCard = updated.scenes[idx].layoutID == "title-card" || updated.scenes[idx].titleCard != nil
                                guard !isCard else { continue }
                                if updated.scenes[idx].startSeconds > baseOffset + eps {
                                    updated.scenes[idx].startSeconds = max(baseOffset, updated.scenes[idx].startSeconds - delta)
                                } else if abs(updated.scenes[idx].startSeconds - baseOffset) <= eps,
                                          let oldDur = updated.scenes[idx].durationSeconds {
                                    updated.scenes[idx].durationSeconds = oldDur - delta
                                }
                            }

                            // Notes fixed to the output move with the scenes. Ones in the trimmed part go.
                            updated.annotations = updated.annotations.compactMap { annotation in
                                guard annotation.anchor.isCanvas, annotation.startSeconds >= baseOffset - eps else { return annotation }
                                var moved = annotation
                                moved.startSeconds = max(baseOffset, 0, annotation.startSeconds - delta)
                                moved.endSeconds = annotation.endSeconds - delta
                                return moved.endSeconds > moved.startSeconds + eps ? moved : nil
                            }

                            // Chapter marks move with the trimmed recording; ones in the trimmed-out lead are dropped.
                            updated.marks = updated.marks.compactMap { mark in
                                guard mark.timeSeconds >= baseOffset - eps else { return mark }
                                let shifted = mark.timeSeconds - delta
                                guard shifted >= baseOffset - eps else { return nil }
                                var moved = mark
                                moved.timeSeconds = max(0, baseOffset, shifted)
                                return moved
                            }

                            updated.scenes = droppingCollapsedLeadingScenes(updated.scenes)
                        }
                    }
                }
            }

            // 3. Select clean Presenter / Screen / Camera layout per scene using allowlist-safe bindings.
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let existingFocus = updated.scenes[idx].focusSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t),
                          isSourceAllowedWhenHidingOthers(src, in: updated, atMasterSeconds: t) else { return nil }
                    return id
                }
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t),
                          isSourceAllowedWhenHidingOthers(src, in: updated, atMasterSeconds: t) else { return nil }
                    return id
                }
                let focusID = existingFocus ?? updated.defaultFocusSourceID(at: t)
                let cameraID = existingCamera ?? updated.defaultCameraSourceID(at: t)
                let hasDistinctFocus = focusID != nil && focusID != cameraID
                updated.scenes[idx].focusSourceID = hasDistinctFocus ? focusID : nil
                updated.scenes[idx].cameraSourceID = cameraID
                updated.scenes[idx].secondarySourceID = hasDistinctFocus
                    ? updated.defaultSecondarySourceID(excluding: focusID, at: t)
                    : nil
                updated.scenes[idx].customLayout = nil
                if hasDistinctFocus && cameraID != nil {
                    updated.scenes[idx].layoutID = "presenter"
                } else if hasDistinctFocus {
                    updated.scenes[idx].layoutID = "screen"
                } else if cameraID != nil {
                    updated.scenes[idx].layoutID = "camera"
                } else {
                    updated.scenes[idx].layoutID = "screen"
                }
            }

            // 4. Clean the voice on the primary audio carrier.
            var cleanVoice = AudioEdits()
            cleanVoice.voiceMode = .isolate
            cleanVoice.noiseReduction = 0.5
            cleanVoice.normalizeLoudness = true

            if let primaryID = updated.audio.primaryVoiceSourceID,
               let idx = updated.sources.firstIndex(where: { $0.id == primaryID }) {
                updated.sources[idx].audioEdits = cleanVoice
            } else if let idx = updated.sources.firstIndex(where: {
                ($0.hasAudio || $0.role == .voice) && $0.audioDuplicateOfSourceID == nil && !$0.isStillImage
            }) {
                updated.sources[idx].audioEdits = cleanVoice
                updated.audio.primaryVoiceSourceID = updated.sources[idx].id
            }

        case .presenter:
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let existingFocus = updated.scenes[idx].focusSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t),
                          isSourceAllowedWhenHidingOthers(src, in: updated, atMasterSeconds: t) else { return nil }
                    return id
                }
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t),
                          isSourceAllowedWhenHidingOthers(src, in: updated, atMasterSeconds: t) else { return nil }
                    return id
                }
                let focusID = existingFocus ?? updated.defaultFocusSourceID(at: t)
                let cameraID = existingCamera ?? updated.defaultCameraSourceID(at: t)
                let hasDistinctFocus = focusID != nil && focusID != cameraID
                updated.scenes[idx].customLayout = nil
                updated.scenes[idx].focusSourceID = hasDistinctFocus ? focusID : nil
                updated.scenes[idx].cameraSourceID = cameraID
                if hasDistinctFocus {
                    updated.scenes[idx].layoutID = "presenter"
                } else if cameraID != nil {
                    updated.scenes[idx].layoutID = "camera"
                } else {
                    updated.scenes[idx].layoutID = "screen"
                }
            }

            // Insert an opening title card when the project does not already open with one.
            let startsWithCard = updated.scenes.first.map {
                $0.startSeconds <= 1e-6 && ($0.layoutID == "title-card" || $0.titleCard != nil)
            } ?? false
            if !startsWithCard {
                let speakerLabel = updated.sources.first(where: {
                    $0.role == .camera && isSourceAllowedWhenHidingOthers($0, in: updated) && (isConfirmedPresenter($0, in: updated) || !updated.hideIgnoredRegions)
                })?.label
                let speakerName = participantName(from: speakerLabel)
                let card = CompositeTitleCard(
                    title: updated.name,
                    speaker: speakerName,
                    background: .gradient(topHex: "#101828", bottomHex: "#1D2939"),
                    presetID: TextPreset.openingTitle.rawValue
                )
                updated = updated.insertingTitleCard(
                    card,
                    at: 0,
                    durationSeconds: 3.0,
                    transitionIn: .cut,
                    shiftTimeline: true
                )
            }

        case .screenOnly:
            let screenOnlyLayout = CompositeLayout(
                id: "screen-only",
                name: "Screen Only",
                number: 0,
                slots: [
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fit,
                        hasShadow: false,
                        zOrder: 0
                    ),
                ]
            )
            if let existingIdx = updated.customLayouts.firstIndex(where: { $0.id == screenOnlyLayout.id }) {
                updated.customLayouts[existingIdx] = screenOnlyLayout
            } else {
                updated.customLayouts.append(screenOnlyLayout)
            }

            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let screenOrContent = updated.sources.first(where: { src in
                    (src.role == .screen || src.role == .content)
                        && updated.isSourceActive(src, at: t)
                        && isSourceAllowedWhenHidingOthers(src, in: updated, atMasterSeconds: t)
                })?.id ?? updated.defaultFocusSourceID(at: t)
                updated.scenes[idx].layoutID = screenOnlyLayout.id
                updated.scenes[idx].customLayout = nil
                updated.scenes[idx].focusSourceID = screenOrContent
                updated.scenes[idx].cameraSourceID = nil
            }

        case .talkingHead:
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t),
                          isSourceAllowedWhenHidingOthers(src, in: updated, atMasterSeconds: t) else { return nil }
                    return id
                }
                let cameraID = existingCamera
                    ?? updated.defaultCameraSourceID(at: t)
                    ?? (updated.hideIgnoredRegions ? nil : updated.defaultCameraSourceID(at: nil))
                updated.scenes[idx].layoutID = "camera"
                updated.scenes[idx].customLayout = nil
                updated.scenes[idx].cameraSourceID = cameraID
                updated.scenes[idx].focusSourceID = nil
            }
        }

        return updated
    }

    // MARK: - Adding a Missed Section & Shared Single-Recording Surgical Merge

    /// Inserts a new fully-covered unsure section `[startSeconds, endSeconds]` into `stretches`,
    /// splitting any overlapping stretches and resetting the split pieces' review state back to `.notChecked`.
    public static func insertingUnsureSection(
        into stretches: [CompositeRegionStretch],
        startSeconds: Double,
        endSeconds: Double,
        sectionID: String? = nil,
        label: String = "Added section"
    ) -> (stretches: [CompositeRegionStretch], insertedIndex: Int) {
        let s = max(0, startSeconds)
        let e = max(s + 0.05, endSeconds)
        let eps = 1e-4

        var next: [CompositeRegionStretch] = []
        for stretch in stretches.sorted(by: { $0.startSeconds < $1.startSeconds }) {
            if stretch.endSeconds <= s + eps || stretch.startSeconds >= e - eps {
                next.append(stretch)
                continue
            }
            if stretch.startSeconds < s - eps {
                var head = stretch
                head.endSeconds = s
                head.review = .notChecked
                head.confirmedCameraID = nil
                head.shownScreenID = nil
                next.append(head)
            }
            if stretch.endSeconds > e + eps {
                var tail = stretch
                tail.startSeconds = e
                tail.review = .notChecked
                tail.confirmedCameraID = nil
                tail.shownScreenID = nil
                next.append(tail)
            }
        }

        let resolvedSectionID = sectionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitSectionID = (resolvedSectionID?.isEmpty == false) ? resolvedSectionID! : nil
        let newStretchID = explicitSectionID ?? "stretch-added-\(next.count + 1)"
        let newStretch = CompositeRegionStretch(
            id: newStretchID,
            startSeconds: s,
            endSeconds: e,
            regions: [],
            isUnsure: true,
            review: .notChecked,
            note: label,
            sectionID: explicitSectionID
        )
        next.append(newStretch)
        next.sort { lhs, rhs in
            if abs(lhs.startSeconds - rhs.startSeconds) > 1e-6 {
                return lhs.startSeconds < rhs.startSeconds
            }
            return lhs.endSeconds < rhs.endSeconds
        }

        let insertedIndex = next.firstIndex(where: { $0.id == newStretchID }) ?? 0
        let renumbered = next.enumerated().map { idx, stretch -> CompositeRegionStretch in
            var copy = stretch
            copy.id = "stretch-\(idx + 1)"
            return copy
        }
        return (renumbered, insertedIndex)
    }

    /// Single shared surgical merge replacing one recording's stretches in `project` while preserving
    /// unrelated sources, title cards, offsets/trims, audio carrier settings, `checkedRanges`, and dropping
    /// any collapsed leading scenes. Used by both `CompositeWorkspace.commitRegionEdits` and `addingMissedSection`.
    public static func mergingSingleRecordingStretches(
        into project: CompositeProject,
        recordingPath: String,
        stretches: [CompositeRegionStretch],
        durationSeconds: Double?,
        naturalSize: CGSize? = nil,
        hasAudio: Bool = true,
        hideIgnoredRegions: Bool? = nil,
        checkedRanges: [CompositeCheckedTimeRange]? = nil,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        let canonical = canonicalFilePath(recordingPath, relativeTo: baseDirectory)
        let existingSources = project.sources.filter {
            canonicalFilePath($0.path, relativeTo: baseDirectory) == canonical
        }
        let unrelatedSources = project.sources.filter {
            canonicalFilePath($0.path, relativeTo: baseDirectory) != canonical
        }
        let unrelatedIgnores = project.ignoreRegions.filter {
            canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) != canonical
        }
        let unrelatedStretchStates = project.regionStretches.filter {
            canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) != canonical
        }
        let effectiveHide = hideIgnoredRegions ?? project.hideIgnoredRegions

        let rebuilt = CompositeProject.fromSingleRecording(
            name: project.name,
            recordingPath: recordingPath,
            stretches: stretches,
            durationSeconds: durationSeconds,
            naturalSize: naturalSize,
            hasAudio: hasAudio,
            hideIgnoredRegions: effectiveHide,
            output: project.output
        )

        let preservedOffset = existingSources.first?.offsetSeconds ?? 0
        let preservedTrimStart = existingSources.compactMap(\.trimStartSeconds).first
        let preservedTrimEnd = existingSources.compactMap(\.trimEndSeconds).first
        let preservedCuts = existingSources.first?.removedRanges ?? []
        let preservedInputProfile = existingSources.compactMap(\.inputProfile).first
        let existingCarrier = existingSources.first(where: { $0.hasAudio && $0.audioDuplicateOfSourceID == nil })
            ?? existingSources.first(where: \.hasAudio)

        var usedSourceIDs = Set(unrelatedSources.map(\.id))
        var sourceIDMap: [String: String] = [:]
        var newRecordingSources: [CompositeSource] = []
        for var src in rebuilt.sources {
            let origID = src.id
            if !usedSourceIDs.insert(origID).inserted {
                var suffix = 2
                while !usedSourceIDs.insert("\(origID)-\(suffix)").inserted { suffix += 1 }
                src.id = "\(origID)-\(suffix)"
            }
            sourceIDMap[origID] = src.id
            src.offsetSeconds = preservedOffset
            src.trimStartSeconds = preservedTrimStart
            src.trimEndSeconds = preservedTrimEnd
            src.removedRanges = preservedCuts
            if let preservedInputProfile {
                src.inputProfile = preservedInputProfile
            }
            newRecordingSources.append(src)
        }
        for idx in newRecordingSources.indices {
            if let dup = newRecordingSources[idx].audioDuplicateOfSourceID, let mapped = sourceIDMap[dup] {
                newRecordingSources[idx].audioDuplicateOfSourceID = mapped
            }
        }
        let newCarrierIdx = newRecordingSources.firstIndex(where: { $0.hasAudio && $0.audioDuplicateOfSourceID == nil })
        if let newCarrierIdx, let existingCarrier {
            newRecordingSources[newCarrierIdx].audioEdits = existingCarrier.audioEdits
            newRecordingSources[newCarrierIdx].audioGain = existingCarrier.audioGain
            newRecordingSources[newCarrierIdx].audioMuted = existingCarrier.audioMuted
        }

        var usedIgnoreIDs = Set(unrelatedIgnores.map(\.id))
        var newRecordingIgnores: [CompositeIgnoreRegion] = []
        for var ignore in rebuilt.ignoreRegions {
            if !usedIgnoreIDs.insert(ignore.id).inserted {
                var suffix = 2
                while !usedIgnoreIDs.insert("\(ignore.id)-\(suffix)").inserted { suffix += 1 }
                ignore.id = "\(ignore.id)-\(suffix)"
            }
            newRecordingIgnores.append(ignore)
        }

        let newRecordingStretchStates: [CompositeRegionStretchState] = rebuilt.regionStretches.map { raw in
            var st = raw
            if let cam = st.confirmedCameraID, let mapped = sourceIDMap[cam] { st.confirmedCameraID = mapped }
            if let scr = st.shownScreenID, let mapped = sourceIDMap[scr] { st.shownScreenID = mapped }
            return st
        }

        let oldRecordingIDs = Set(existingSources.map(\.id))
        let newRecordingIDSet = Set(newRecordingSources.map(\.id))
        let newCarrierID = newCarrierIdx.map { newRecordingSources[$0].id }
        var mergedAudio = project.audio
        if let primary = mergedAudio.primaryVoiceSourceID, oldRecordingIDs.contains(primary) {
            mergedAudio.primaryVoiceSourceID = newCarrierID
        } else if mergedAudio.primaryVoiceSourceID == nil {
            mergedAudio.primaryVoiceSourceID = newCarrierID
        }
        if let oldCarrierID = existingCarrier?.id, let newCarrierID {
            if let lvl = project.audio.sourceLevels[oldCarrierID] { mergedAudio.sourceLevels[newCarrierID] = lvl }
            if let muted = project.audio.sourceMuted[oldCarrierID] { mergedAudio.sourceMuted[newCarrierID] = muted }
        }
        for oldID in oldRecordingIDs where !newRecordingIDSet.contains(oldID) {
            mergedAudio.sourceLevels.removeValue(forKey: oldID)
            mergedAudio.sourceMuted.removeValue(forKey: oldID)
        }

        let existingTitleCards = project.scenes.filter { $0.layoutID == "title-card" || $0.titleCard != nil }.map { scene in
            // A card behind which the replaced part of the recording was blurred keeps a plain background.
            guard case let .blurredSource(id) = scene.titleCard?.background, oldRecordingIDs.contains(id) else { return scene }
            var copy = scene
            copy.titleCard?.background = .solid(hex: "#111318")
            return copy
        }
        let existingNonCards = project.scenes.filter { $0.layoutID != "title-card" && $0.titleCard == nil }
        let referenceSource = newRecordingSources.first
        let mappedScenes: [CompositeScene] = rebuilt.scenes.map { raw in
            var scene = raw
            if let f = scene.focusSourceID, let mapped = sourceIDMap[f] { scene.focusSourceID = mapped }
            if let s = scene.secondarySourceID, let mapped = sourceIDMap[s] { scene.secondarySourceID = mapped }
            if let c = scene.cameraSourceID, let mapped = sourceIDMap[c] { scene.cameraSourceID = mapped }
            if let ref = referenceSource {
                let mappedStart = scene.startSeconds <= 1e-6
                    ? preservedOffset
                    : max(preservedOffset, CompositeProject.masterTime(for: ref, atNativeSeconds: scene.startSeconds))
                scene.startSeconds = max(0, mappedStart)
            }
            // A scene that starts where one did before keeps the person's own settings that still fit.
            guard let before = existingNonCards.first(where: { abs($0.startSeconds - scene.startSeconds) <= 0.05 }) else { return scene }
            scene.transitionIn = before.transitionIn
            scene.name = scene.name ?? before.name
            // The draft framed the recording as it was, not these regions.
            if before.focusRegion != project.appliedDraft?.focusRegion { scene.focusRegion = before.focusRegion }
            let fits = switch before.layoutID {
            case "screen-only", "screen": scene.focusSourceID != nil
            case "camera": scene.cameraSourceID != nil
            default: project.layout(forID: before.layoutID) != nil || before.customLayout != nil
            }
            if fits {
                scene.layoutID = before.layoutID
                scene.customLayout = before.customLayout
            }
            return scene
        }

        var usedSceneIDs: Set<String> = []
        var combinedScenes: [CompositeScene] = []
        for var scene in (existingTitleCards + mappedScenes).sorted(by: { $0.startSeconds < $1.startSeconds }) {
            if !usedSceneIDs.insert(scene.id).inserted {
                var counter = usedSceneIDs.count + 1
                while !usedSceneIDs.insert("scene-\(counter)").inserted { counter += 1 }
                scene.id = "scene-\(counter)"
            }
            combinedScenes.append(scene)
        }
        combinedScenes = droppingCollapsedLeadingScenes(combinedScenes)

        var updated = project
        updated.sources = unrelatedSources + newRecordingSources
        updated.retainCovers(from: project, baseDirectory: baseDirectory)
        updated.ignoreRegions = unrelatedIgnores + newRecordingIgnores
        updated.regionStretches = unrelatedStretchStates + newRecordingStretchStates
        updated.hideIgnoredRegions = effectiveHide
        updated.audio = mergedAudio
        updated.scenes = combinedScenes

        if let checkedRanges {
            var existingChecked = (project.checkedRanges ?? []).filter {
                canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) != canonical
            }
            if !checkedRanges.isEmpty {
                existingChecked.append(CompositeRecordingCheckedRanges(sourcePath: recordingPath, ranges: checkedRanges))
            }
            updated.checkedRanges = existingChecked.isEmpty ? nil : existingChecked
        }
        // The draft's changes were made to the regions being replaced.
        updated.appliedDraft = nil
        return updated.takingAnnotations(project.annotations)
    }

    private static func droppingCollapsedLeadingScenes(_ scenes: [CompositeScene]) -> [CompositeScene] {
        let eps = 1e-6
        let nonCardIndices = scenes.indices.filter { idx in
            scenes[idx].layoutID != "title-card" && scenes[idx].titleCard == nil
        }
        var result = scenes
        if nonCardIndices.count > 1 {
            var dropIndices: Set<Int> = []
            for pos in 0..<(nonCardIndices.count - 1) {
                let idx = nonCardIndices[pos]
                let nextIdx = nonCardIndices[pos + 1]
                let scene = result[idx]
                let nextStart = result[nextIdx].startSeconds
                let collapsedByNext = nextStart <= scene.startSeconds + eps
                let collapsedByDuration = scene.durationSeconds.map { $0 <= eps } ?? false
                if collapsedByNext || collapsedByDuration {
                    dropIndices.insert(idx)
                }
            }
            if !dropIndices.isEmpty {
                result = result.enumerated()
                    .filter { !dropIndices.contains($0.offset) }
                    .map(\.element)
            }
        }
        for idx in result.indices {
            if let dur = result[idx].durationSeconds, dur <= eps {
                result[idx].durationSeconds = nil
            }
        }
        return result
    }

    /// Adds a missed section `[startSeconds, endSeconds]` to `project` for `recordingPath` so it starts
    /// fully covered (`.notChecked`, `isUnsure: true`) until checked or its regions are set.
    public static func addingMissedSection(
        to project: CompositeProject,
        recordingPath: String,
        startSeconds: Double,
        endSeconds: Double,
        sectionID: String? = nil,
        label: String? = nil,
        baseDirectory: URL? = nil,
        naturalSizes: [String: CGSize] = [:],
        sourceDurations: [String: CMTime] = [:],
        fallbackDuration: Double? = nil
    ) -> (project: CompositeProject, stretches: [CompositeRegionStretch], sectionRegionID: String) {
        let resolvedLabel: String = {
            if let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
            return "Added section"
        }()

        let reconstructed = project.reconstructingStretches(
            for: recordingPath,
            baseDirectory: baseDirectory,
            naturalSizes: naturalSizes,
            sourceDurations: sourceDurations,
            fallbackDuration: fallbackDuration,
            defaultFullScreenIfEmpty: true
        )
        let inserted = insertingUnsureSection(
            into: reconstructed.stretches,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            sectionID: sectionID,
            label: resolvedLabel
        )
        let updated = mergingSingleRecordingStretches(
            into: project,
            recordingPath: recordingPath,
            stretches: inserted.stretches,
            durationSeconds: max(reconstructed.duration, endSeconds),
            naturalSize: reconstructed.frameSize,
            hasAudio: reconstructed.hasAudio,
            baseDirectory: baseDirectory
        )
        let finalID = sectionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? sectionID!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "stretch-\(inserted.insertedIndex + 1)"
        return (updated, inserted.stretches, finalID)
    }

    // MARK: - Pure Geometry Utilities

    internal static func clampedRect(_ rect: CompositeRect) -> CompositeRect? {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            return nil
        }
        let x1 = min(1.0, max(0.0, rect.x))
        let y1 = min(1.0, max(0.0, rect.y))
        let x2 = min(1.0, max(x1, rect.x + rect.width))
        let y2 = min(1.0, max(y1, rect.y + rect.height))
        let w = x2 - x1
        let h = y2 - y1
        guard w > 1e-4, h > 1e-4 else { return nil }
        return CompositeRect(x: x1, y: y1, width: w, height: h)
    }

    internal static func intersection(_ a: CompositeRect, _ b: CompositeRect) -> CompositeRect {
        let minX = max(a.x, b.x)
        let minY = max(a.y, b.y)
        let maxX = min(a.x + a.width, b.x + b.width)
        let maxY = min(a.y + a.height, b.y + b.height)
        return CompositeRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    public static func iou(_ a: CompositeRect, _ b: CompositeRect) -> Double {
        let inter = intersection(a, b)
        let interArea = inter.width * inter.height
        guard interArea > 0 else { return 0 }
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        guard unionArea > 0 else { return 0 }
        return interArea / unionArea
    }

    private static func overlapFraction(of inner: CompositeRect, inside outer: CompositeRect) -> Double {
        let innerArea = inner.width * inner.height
        guard innerArea > 0 else { return 0 }
        let inter = intersection(inner, outer)
        return (inter.width * inter.height) / innerArea
    }

    private static func faceCenterInside(_ face: CompositeRect, in panel: CompositeRect) -> Bool {
        let cx = face.x + face.width * 0.5
        let cy = face.y + face.height * 0.5
        return cx >= panel.x && cx <= panel.x + panel.width
            && cy >= panel.y && cy <= panel.y + panel.height
    }

    private static func bestMatchingMetrics(
        for rect: CompositeRect,
        in metrics: [CompositeRegionPanelMetrics]
    ) -> CompositeRegionPanelMetrics? {
        var best: (CompositeRegionPanelMetrics, Double)?
        for item in metrics {
            let score = iou(rect, item.rect)
            if score >= 0.45, (best == nil || score > best!.1) {
                best = (item, score)
            }
        }
        return best?.0
    }

    private static func bestMatchingThumbnail(
        for rect: CompositeRect,
        in thumbnails: [CompositeRegionTileThumbnail]
    ) -> CompositeRegionTileThumbnail? {
        var best: (CompositeRegionTileThumbnail, Double)?
        for item in thumbnails {
            let score = iou(rect, item.rect)
            if score >= 0.45, (best == nil || score > best!.1) {
                best = (item, score)
            }
        }
        return best?.0
    }

    private static func canonicalSort(_ rects: [CompositeRect]) -> [CompositeRect] {
        rects.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > 0.03 { return lhs.y < rhs.y }
            return lhs.x < rhs.x
        }
    }

    /// Whether `file` on its own would show what Hide Participants covers: any movie, and a picture, such as a screenshot of a
    /// class, that has regions, hidden areas or checked parts here. Other photos stay usable.
    public static func coversRawFile(_ file: URL, in project: CompositeProject, baseDirectory: URL? = nil) -> Bool {
        guard project.hideIgnoredRegions else { return false }
        guard MediaFormats.isStill(file) else { return true }
        let base = baseDirectory ?? project.sourceSessionDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let target = file.mediaFile.resolvingSymlinksInPath().path
        let paths = project.sources.filter { $0.region != nil }.map(\.path) + project.ignoreRegions.map(\.sourcePath)
            + project.regionStretches.map(\.sourcePath) + (project.checkedRanges ?? []).map(\.sourcePath)
        return Set(paths).contains { path in
            // With no folder to find it from, the name decides.
            if base == nil, !path.hasPrefix("/") { return (path as NSString).lastPathComponent == file.mediaFile.lastPathComponent }
            return CompositeSource.resolveFilePath(path, relativeTo: base).mediaFile.resolvingSymlinksInPath().path == target
        }
    }

    package static func canonicalFilePath(_ rawPath: String, relativeTo baseDirectory: URL?) -> String {
        CompositeSource.resolveFilePath(rawPath, relativeTo: baseDirectory).standardizedFileURL.path
    }
}
