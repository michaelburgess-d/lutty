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
    public var highlightScore: Double?
    public var mouthActivity: Double?

    public init(
        id: String,
        role: CompositeRegionRole,
        rect: CompositeRect,
        pixelSize: CompositePixelSize = CompositePixelSize(width: 0, height: 0),
        confidence: Double = 1.0,
        label: String? = nil,
        isPresenter: Bool = false,
        highlightScore: Double? = nil,
        mouthActivity: Double? = nil
    ) {
        self.id = id
        self.role = role
        self.rect = rect
        self.pixelSize = pixelSize
        self.confidence = confidence
        self.label = label
        self.isPresenter = isPresenter
        self.highlightScore = highlightScore
        self.mouthActivity = mouthActivity
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case rect
        case pixelSize
        case confidence
        case label
        case isPresenter
        case highlightScore
        case mouthActivity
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
        self.highlightScore = try container.decodeIfPresent(Double.self, forKey: .highlightScore)
        self.mouthActivity = try container.decodeIfPresent(Double.self, forKey: .mouthActivity)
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
        try container.encodeIfPresent(highlightScore, forKey: .highlightScore)
        try container.encodeIfPresent(mouthActivity, forKey: .mouthActivity)
    }
}

/// One contiguous time range within a recording during which the layout remained stable.
public struct CompositeRegionStretch: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var regions: [CompositeDetectedRegion]
    public var activeSpeakerRegionID: String?
    /// True when Lutty is unsure of the layout here (transition gap, unreadable frame, single-sample layout,
    /// or a newly added section). Always covered with `.cover` while Hide Others is on.
    public var isUnsure: Bool
    /// True when the user checked this stretch (accepted or kept covered). Reset when regions or times change.
    public var isReviewed: Bool

    public init(
        id: String,
        startSeconds: Double,
        endSeconds: Double,
        regions: [CompositeDetectedRegion],
        activeSpeakerRegionID: String? = nil,
        isUnsure: Bool = false,
        isReviewed: Bool = false
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.regions = regions
        self.activeSpeakerRegionID = activeSpeakerRegionID
        self.isUnsure = isUnsure
        self.isReviewed = isReviewed
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case startSeconds
        case endSeconds
        case regions
        case activeSpeakerRegionID
        case isUnsure
        case isReviewed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.startSeconds = try container.decode(Double.self, forKey: .startSeconds)
        self.endSeconds = try container.decode(Double.self, forKey: .endSeconds)
        self.regions = try container.decode([CompositeDetectedRegion].self, forKey: .regions)
        self.activeSpeakerRegionID = try container.decodeIfPresent(String.self, forKey: .activeSpeakerRegionID)
        self.isUnsure = try container.decodeIfPresent(Bool.self, forKey: .isUnsure) ?? false
        self.isReviewed = try container.decodeIfPresent(Bool.self, forKey: .isReviewed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(startSeconds, forKey: .startSeconds)
        try container.encode(endSeconds, forKey: .endSeconds)
        try container.encode(regions, forKey: .regions)
        try container.encodeIfPresent(activeSpeakerRegionID, forKey: .activeSpeakerRegionID)
        if isUnsure {
            try container.encode(true, forKey: .isUnsure)
        }
        if isReviewed {
            try container.encode(true, forKey: .isReviewed)
        }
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
    /// Optional normalized lip-opening height relative to face height (for Stage 4 active-speaker scoring).
    public var mouthOpenRatio: Double?
    public var confidence: Double

    public init(rect: CompositeRect, mouthOpenRatio: Double? = nil, confidence: Double = 1.0) {
        self.rect = rect
        self.mouthOpenRatio = mouthOpenRatio
        self.confidence = confidence
    }
}

/// Image statistics measured inside and along the border of one candidate panel.
public struct CompositeRegionPanelMetrics: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    /// Fraction (`0...1`) of low-gradient flat interior pixels (high for slides/UI/screens).
    public var flatness: Double
    /// Fraction (`0...1`) of sharp high-contrast edges (high for text/UI).
    public var edgeSharpness: Double
    /// Mid-frequency organic texture score (`0...1`, high for live webcam footage).
    public var textureEnergy: Double
    /// Bright saturated perimeter ring score (`0...1`, active-speaker highlight border).
    public var borderHighlightScore: Double

    public init(
        rect: CompositeRect,
        flatness: Double = 0,
        edgeSharpness: Double = 0,
        textureEnergy: Double = 0,
        borderHighlightScore: Double = 0
    ) {
        self.rect = rect
        self.flatness = flatness
        self.edgeSharpness = edgeSharpness
        self.textureEnergy = textureEnergy
        self.borderHighlightScore = borderHighlightScore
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

    public init(
        timeSeconds: Double,
        rowEdgeProfile: [Double] = [],
        colEdgeProfile: [Double] = [],
        rowFlatnessProfile: [Double] = [],
        colFlatnessProfile: [Double] = [],
        faces: [CompositeRegionFaceObservation] = [],
        ocrTexts: [CompositeRegionOCRText] = [],
        panelMetrics: [CompositeRegionPanelMetrics] = [],
        predetectedPanels: [CompositeRect]? = nil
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
        /// A person, name tile, chat or other hidden panel may be visible in the output.
        case visibleRegion = "visible-region"
        /// A stretch or region needs human review (unsure gap, unreadable frame, unconfirmed person,
        /// small/uncertain screen, or added section).
        case needsReview = "needs-review"
        /// Part or all of a recording has not been checked for layout changes.
        case uncheckedRange = "unchecked-range"
    }

    public var id: String
    public var kind: Kind
    public var startSeconds: Double
    public var endSeconds: Double?
    public var message: String
    public var sourcePath: String?
    public var regionID: String?

    public init(
        id: String,
        kind: Kind,
        startSeconds: Double,
        endSeconds: Double? = nil,
        message: String,
        sourcePath: String? = nil,
        regionID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.message = message
        self.sourcePath = sourcePath
        self.regionID = regionID
    }
}

/// How the person checks off one privacy issue: accept what Lutty shows, or keep it covered.
public enum CompositePrivacyReviewAction: String, Codable, CaseIterable, Hashable, Sendable {
    case accept = "accept"
    case keepCovered = "keep-covered"
}

/// Export refusal produced when Hide Others is on and unchecked or unsure parts remain in the exported range.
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

/// Thrown by `CompositeRender.export` when Hide Others is on and unchecked or unsure parts remain.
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
    /// Minimum classification confidence required before Lutty shows a shared screen while Hide Others is on.
    public static let minimumConfidentScreenConfidence: Double = 0.70

    private static let uiChromeKeywords: Set<String> = [
        "mute", "unmute", "start video", "stop video", "share", "share screen",
        "stop share", "participants", "chat", "record", "reactions", "more",
        "leave", "end", "apps", "whiteboards", "security", "view", "gallery",
        "speaker", "fullscreen", "exit", "raise hand", "captions", "audio",
        "video", "settings", "mic", "camera", "present", "presenting", "you are screen sharing",
    ]

    private static let chatPanelHeaderKeywords: Set<String> = [
        "chat", "meeting chat", "in-call messages", "participants", "people", "q&a", "questions",
    ]

    private static let genericRegionPrefixes: [String] = [
        "camera", "screen", "content", "ignore", "name tile", "toolbar", "label",
        "chat", "participants", "presenter", "other participant", "unsure", "section",
        "shared screen", "uncertain screen", "unconfirmed person",
    ]

    /// Returns `true` when a `.screen` region is large and confident enough to show while Hide Others is on.
    public static func isConfidentScreen(
        rect: CompositeRect,
        confidence: Double?,
        isUnsure: Bool = false
    ) -> Bool {
        guard !isUnsure else { return false }
        let area = rect.width * rect.height
        guard area.isFinite, area >= minimumConfidentScreenArea - 1e-6 else { return false }
        let conf = confidence ?? 1.0
        guard conf.isFinite, conf >= minimumConfidentScreenConfidence - 1e-6 else { return false }
        return true
    }

    /// Returns `true` when a committed `.screen` `CompositeSourceRegion` is confident enough to show while Hide Others is on.
    public static func isConfidentScreen(_ region: CompositeSourceRegion) -> Bool {
        isConfidentScreen(rect: region.rect, confidence: region.confidence, isUnsure: region.isUnsure)
    }

    /// Extracts a participant's readable name from a region label (for example `"Camera · Priya"` -> `"Priya"`),
    /// returning `nil` for generic labels such as `"Camera 1"`.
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
        let insideTexts = ocrTexts.filter { text in
            faceCenterInside(text.rect, in: rect) || overlapFraction(of: text.rect, inside: rect) >= 0.45
        }
        let totalTextChars = insideTexts.reduce(0) { $0 + $1.text.trimmingCharacters(in: .whitespacesAndNewlines).count }

        // 1. Thin UI chrome / toolbar / name-label strip -> `.ignore`.
        let isHorizontalBar = rect.height <= 0.09 && rect.width >= 0.16 && aspect >= 3.8
        let isVerticalBar = rect.width <= 0.07 && rect.height >= 0.25 && invAspect >= 4.2
        let isSmallLabelStrip = rect.height <= 0.06 && area <= 0.03 && !insideTexts.isEmpty
        if insideFaces.isEmpty && (isHorizontalBar || isVerticalBar || isSmallLabelStrip) {
            let label = isSmallLabelStrip ? "Label" : "Toolbar"
            let conf = insideTexts.isEmpty ? 0.78 : 0.88
            return (.ignore, conf, label)
        }

        // 1b. Meeting chat / participants sidebar panel -> `.ignore`.
        if insideFaces.isEmpty && area <= 0.45,
           let chatHeader = detectChatPanelHeader(in: rect, insideTexts: insideTexts) {
            return (.ignore, 0.90, chatHeader)
        }

        // 2. Camera panel: contains a face (excluding a huge screen share with dense text & tiny avatar icon).
        let largestFaceArea = insideFaces.map { $0.rect.width * $0.rect.height }.max() ?? 0
        let looksLikeScreenWithTinyAvatar = area >= 0.52 && totalTextChars >= 24 && largestFaceArea < 0.004
        if !insideFaces.isEmpty && !looksLikeScreenWithTinyAvatar {
            let bestFaceConf = insideFaces.map(\.confidence).max() ?? 0.8
            var conf = 0.72 + 0.18 * min(1.0, max(0.0, bestFaceConf))
            if let metrics {
                if metrics.textureEnergy >= 0.20 && metrics.flatness <= 0.70 {
                    conf = min(0.98, conf + 0.08)
                }
            }
            let speakerName = extractParticipantName(forCameraRect: rect, ocrTexts: ocrTexts)
            let label = speakerName.map { "Camera · \($0)" }
            return (.camera, min(0.99, max(0.5, conf)), label)
        }

        // 2b. Learners with cameras off (name tiles): a row/column/grid of similar small tiles, or a small tile with a name.
        if area < minimumConfidentScreenArea {
            let hasSimilarTilePeer = hasSimilarSmallTilePeer(for: rect, in: allPanels)
            let tileName = extractTileName(for: rect, insideTexts: insideTexts, ocrTexts: ocrTexts)
            let looksLikeSingleNameTile = tileName != nil && insideTexts.count <= 3 && totalTextChars <= 36
            if hasSimilarTilePeer || looksLikeSingleNameTile {
                let label = tileName.map { "Name Tile · \($0)" } ?? "Name Tile"
                return (.ignore, hasSimilarTilePeer ? 0.88 : 0.82, label)
            }
        }

        // 3. Screen vs Content: must be at least a quarter of the frame to be accepted as a shared screen.
        let nonFacePeers = allPanels.filter { peer in
            let peerFaces = faces.filter { faceCenterInside($0.rect, in: peer) }
            let peerThin = (peer.height <= 0.09 && peer.width >= 0.16 && (peer.width / max(1e-6, peer.height)) >= 3.8)
            return peerFaces.isEmpty && !peerThin
        }
        let maxPeerArea = nonFacePeers.map { $0.width * $0.height }.max() ?? area
        let isLargestNonFace = area >= maxPeerArea * 0.85

        let hasDenseText = insideTexts.count >= 2 || totalTextChars >= 16
        let hasScreenMetrics = metrics.map { $0.flatness >= 0.45 || $0.edgeSharpness >= 0.30 } ?? false
        let looksLikeUnfacedWebcam = metrics.map { $0.textureEnergy >= 0.20 && $0.flatness < 0.45 } ?? false

        if area >= minimumConfidentScreenArea - 1e-6 && isLargestNonFace {
            if looksLikeUnfacedWebcam && !hasDenseText {
                return (.screen, 0.55, "Screen")
            }
            var conf = 0.65
            if hasDenseText { conf += 0.18 }
            if hasScreenMetrics { conf += 0.12 }
            if area >= 0.35 { conf += 0.05 }
            return (.screen, min(0.98, conf), "Screen")
        }

        if area >= 0.06 {
            let conf = (hasDenseText || hasScreenMetrics) ? 0.80 : 0.65
            return (.content, conf, "Content")
        }

        return (.ignore, 0.70, "Ignore")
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
            if chatPanelHeaderKeywords.contains(normalized) {
                if normalized.contains("participant") || normalized == "people" {
                    return "Participants"
                }
                return "Chat"
            }
        }
        return nil
    }

    private static func hasSimilarSmallTilePeer(
        for rect: CompositeRect,
        in allPanels: [CompositeRect]
    ) -> Bool {
        let rectArea = rect.width * rect.height
        guard rectArea < minimumConfidentScreenArea, rect.width >= 0.05, rect.height >= 0.05 else {
            return false
        }
        for peer in allPanels {
            guard iou(peer, rect) < 0.85 else { continue }
            let peerArea = peer.width * peer.height
            guard peerArea < minimumConfidentScreenArea, peer.width >= 0.05, peer.height >= 0.05 else {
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

    // MARK: - Multi-Sample Stability, Stretch Splitting, & Active Speaker

    private struct SampleClassifiedPanel {
        let role: CompositeRegionRole
        let rect: CompositeRect
        let confidence: Double
        let label: String?
        let highlightScore: Double?
        let mouthOpenRatio: Double?
    }

    private struct EvaluatedSample {
        let timeSeconds: Double
        let panels: [SampleClassifiedPanel]
    }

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
    /// (including single-sample ones), widening unsure transition boundaries by one sample interval on each side,
    /// marking undecodable spans as unsure, and never assigning a presenter automatically.
    public static func analyze(
        samples: [CompositeRegionSampleObservation],
        frameSize: CGSize,
        durationSeconds: Double,
        recordingPath: String = "",
        silenceTrimStart: Double? = nil,
        silenceTrimEnd: Double? = nil,
        minStableSamples: Int = 1,
        hasAudio: Bool = true,
        failedSampleTimes: [Double] = [],
        checkedRanges: [CompositeCheckedTimeRange]? = nil,
        scannedFrameCount: Int? = nil,
        fullAnalysisCount: Int? = nil,
        boundaryPadSeconds: Double? = nil
    ) -> CompositeRegionDetectionResult {
        _ = minStableSamples // Single-sample layouts and panels are always kept for privacy safety.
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
                let result = classifyPanel(
                    rect: rect,
                    faces: sample.faces,
                    ocrTexts: sample.ocrTexts,
                    metrics: matchedMetrics,
                    allPanels: candidateRects
                )
                let matchedMouth = sample.faces
                    .filter { faceCenterInside($0.rect, in: rect) || overlapFraction(of: $0.rect, inside: rect) >= 0.5 }
                    .compactMap(\.mouthOpenRatio)
                    .first
                return SampleClassifiedPanel(
                    role: result.role,
                    rect: rect,
                    confidence: result.confidence,
                    label: result.label,
                    highlightScore: matchedMetrics?.borderHighlightScore,
                    mouthOpenRatio: matchedMouth
                )
            }
            return EvaluatedSample(timeSeconds: sample.timeSeconds, panels: classified)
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

        // 3. Split into raw contiguous segments without ever dropping single-sample layouts.
        var segments: [RawSegment] = []
        for entry in timeline {
            switch entry {
            case let .failed(t):
                if case let .failed(first, _) = segments.last {
                    segments[segments.count - 1] = .failed(firstTime: first, lastTime: t)
                } else {
                    segments.append(.failed(firstTime: t, lastTime: t))
                }
            case let .good(sample):
                if case var .good(existing) = segments.last,
                   let ref = existing.last,
                   layoutsMatch(ref.panels, sample.panels) {
                    existing.append(sample)
                    segments[segments.count - 1] = .good(existing)
                } else {
                    segments.append(.good([sample]))
                }
            }
        }

        let totalEnd = max(validDuration, timeline.last?.timeSeconds ?? 0)
        let effectiveEnd = max(0.001, totalEnd)

        // Single consistent segment covering the whole recording.
        if segments.count == 1 {
            switch segments[0] {
            case let .good(group):
                let stretch = buildStretch(
                    index: 0,
                    multiStretch: false,
                    startSeconds: 0.0,
                    endSeconds: effectiveEnd,
                    samples: group,
                    frameSize: frameSize,
                    isUnsure: false
                )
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
                    multiStretch: false,
                    startSeconds: 0.0,
                    endSeconds: effectiveEnd,
                    label: "Frame could not be read",
                    frameSize: frameSize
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

        // 4. Compute one sample interval to widen every layout-change / failure boundary on both sides.
        let padSeconds: Double = {
            if let explicit = boundaryPadSeconds, explicit.isFinite {
                return max(0, explicit)
            }
            var deltas: [Double] = []
            for idx in 1..<timeline.count {
                let d = timeline[idx].timeSeconds - timeline[idx - 1].timeSeconds
                if d > 1e-6 { deltas.append(d) }
            }
            guard !deltas.isEmpty else { return 0 }
            deltas.sort()
            return deltas[deltas.count / 2]
        }()

        // 5. Determine confirmed (non-unsure) interior spans for each multi-sample good segment,
        //    leaving transition gaps, single-sample layouts, and failure spans as unsure stretches.
        struct PlannedStretch {
            let start: Double
            let end: Double
            let samples: [EvaluatedSample]?
            let isUnsure: Bool
            let fallbackLabel: String
        }

        let confirmedSpans: [(start: Double, end: Double)?] = segments.enumerated().map { idx, seg in
            guard case let .good(group) = seg, group.count >= 2 else { return nil }
            let rawStart = idx == 0 ? 0.0 : group.first!.timeSeconds
            let rawEnd = idx == segments.count - 1 ? effectiveEnd : group.last!.timeSeconds
            let paddedStart = idx == 0 ? rawStart : min(effectiveEnd, rawStart + padSeconds)
            let paddedEnd = idx == segments.count - 1 ? rawEnd : max(0.0, rawEnd - padSeconds)
            guard paddedEnd - paddedStart > 0.02 else { return nil }
            return (start: paddedStart, end: paddedEnd)
        }

        var planned: [PlannedStretch] = []
        var pendingUnsure: [RawSegment] = []
        var cursor = 0.0

        func flushPendingUnsure(from rangeStart: Double, to rangeEnd: Double) {
            let spanEnd = max(rangeStart, rangeEnd)
            guard spanEnd - rangeStart > 1e-4 else {
                pendingUnsure.removeAll()
                return
            }
            if pendingUnsure.isEmpty {
                planned.append(PlannedStretch(
                    start: rangeStart,
                    end: spanEnd,
                    samples: nil,
                    isUnsure: true,
                    fallbackLabel: "Unsure transition"
                ))
                return
            }
            if pendingUnsure.count == 1 {
                let seg = pendingUnsure[0]
                switch seg {
                case let .good(group):
                    planned.append(PlannedStretch(
                        start: rangeStart,
                        end: spanEnd,
                        samples: group,
                        isUnsure: true,
                        fallbackLabel: "Unsure section"
                    ))
                case .failed:
                    planned.append(PlannedStretch(
                        start: rangeStart,
                        end: spanEnd,
                        samples: nil,
                        isUnsure: true,
                        fallbackLabel: "Frame could not be read"
                    ))
                }
                pendingUnsure.removeAll()
                return
            }

            // Multiple adjacent unsure segments inside [rangeStart, rangeEnd]: partition cleanly at midpoints.
            let count = pendingUnsure.count
            var segCursor = rangeStart
            for (pIdx, seg) in pendingUnsure.enumerated() {
                let segEnd: Double
                if pIdx == count - 1 {
                    segEnd = spanEnd
                } else {
                    let nextSeg = pendingUnsure[pIdx + 1]
                    let mid = (seg.lastTime + nextSeg.firstTime) * 0.5
                    let minSlice = (spanEnd - segCursor) / Double(count - pIdx)
                    let clamped = min(spanEnd - 1e-3 * Double(count - 1 - pIdx), max(segCursor + 1e-3, mid))
                    segEnd = (clamped > segCursor + 1e-4 && clamped < spanEnd - 1e-4)
                        ? clamped
                        : (segCursor + minSlice)
                }
                if segEnd > segCursor + 1e-4 {
                    switch seg {
                    case let .good(group):
                        planned.append(PlannedStretch(
                            start: segCursor,
                            end: segEnd,
                            samples: group,
                            isUnsure: true,
                            fallbackLabel: "Unsure section"
                        ))
                    case .failed:
                        planned.append(PlannedStretch(
                            start: segCursor,
                            end: segEnd,
                            samples: nil,
                            isUnsure: true,
                            fallbackLabel: "Frame could not be read"
                        ))
                    }
                    segCursor = segEnd
                }
            }
            pendingUnsure.removeAll()
        }

        for (idx, seg) in segments.enumerated() {
            if let confirmed = confirmedSpans[idx], case let .good(group) = seg {
                let cStart = max(cursor, confirmed.start)
                let cEnd = max(cStart, confirmed.end)
                if cEnd - cStart > 0.02 {
                    if cStart > cursor + 1e-4 {
                        flushPendingUnsure(from: cursor, to: cStart)
                    } else {
                        pendingUnsure.removeAll()
                    }
                    planned.append(PlannedStretch(
                        start: cStart,
                        end: cEnd,
                        samples: group,
                        isUnsure: false,
                        fallbackLabel: "Section"
                    ))
                    cursor = cEnd
                } else {
                    pendingUnsure.append(seg)
                }
            } else {
                pendingUnsure.append(seg)
            }
        }

        if cursor < effectiveEnd - 1e-4 || planned.isEmpty {
            let tailEnd = max(cursor + 0.001, effectiveEnd)
            flushPendingUnsure(from: cursor, to: tailEnd)
        }

        let multiStretch = planned.count > 1
        let stretches: [CompositeRegionStretch] = planned.enumerated().map { idx, item in
            if let group = item.samples, !group.isEmpty {
                return buildStretch(
                    index: idx,
                    multiStretch: multiStretch,
                    startSeconds: item.start,
                    endSeconds: item.end,
                    samples: group,
                    frameSize: frameSize,
                    isUnsure: item.isUnsure
                )
            } else {
                return makeUnsureStretch(
                    index: idx,
                    multiStretch: multiStretch,
                    startSeconds: item.start,
                    endSeconds: item.end,
                    label: item.fallbackLabel,
                    frameSize: frameSize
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

    /// Computes contiguous checked time ranges from sample timestamps and any decode failure timestamps.
    public static func inferCheckedRanges(
        sampleTimes: [Double],
        failedTimes: [Double],
        durationSeconds: Double,
        maxContiguousGapSeconds: Double = 4.5
    ) -> [CompositeCheckedTimeRange] {
        let failures = failedTimes.filter { $0.isFinite && $0 >= 0 }.sorted()
        let good = sampleTimes
            .filter { t in t.isFinite && t >= 0 && !failures.contains { abs($0 - t) <= 1e-3 } }
            .sorted()
        guard !good.isEmpty else { return [] }
        let validDuration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 0
        if validDuration <= 0 {
            return [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 0)]
        }
        let gapLimit = max(0.5, maxContiguousGapSeconds)

        func hasFailure(strictlyBetween a: Double, and b: Double) -> Bool {
            failures.contains { $0 > a + 1e-6 && $0 < b - 1e-6 }
        }

        var ranges: [CompositeCheckedTimeRange] = []
        var runStart = good[0]
        var runEnd = good[0]

        for t in good.dropFirst() {
            let delta = t - runEnd
            if delta <= gapLimit + 1e-6 && !hasFailure(strictlyBetween: runEnd, and: t) {
                runEnd = t
            } else {
                ranges.append(CompositeCheckedTimeRange(startSeconds: runStart, endSeconds: runEnd))
                runStart = t
                runEnd = t
            }
        }
        ranges.append(CompositeCheckedTimeRange(startSeconds: runStart, endSeconds: runEnd))

        // Snap leading edge to 0 and trailing edge to duration when no failure lies outside them and edge gap is within tolerance.
        let edgeSnap = min(gapLimit * 0.6, 2.5)
        if !ranges.isEmpty {
            if ranges[0].startSeconds <= edgeSnap && !failures.contains(where: { $0 <= ranges[0].startSeconds + 1e-6 }) {
                ranges[0].startSeconds = 0
            }
            let lastIdx = ranges.count - 1
            if validDuration - ranges[lastIdx].endSeconds <= edgeSnap
                && !failures.contains(where: { $0 >= ranges[lastIdx].endSeconds - 1e-6 }) {
                ranges[lastIdx].endSeconds = validDuration
            }
        }
        return ranges
    }

    private static func makeUnsureStretch(
        index: Int,
        multiStretch: Bool,
        startSeconds: Double,
        endSeconds: Double,
        label: String,
        frameSize: CGSize
    ) -> CompositeRegionStretch {
        let prefix = multiStretch ? "s\(index + 1)-" : ""
        let px = CompositePixelSize(
            width: max(1, Int(frameSize.width.rounded())),
            height: max(1, Int(frameSize.height.rounded()))
        )
        return CompositeRegionStretch(
            id: "stretch-\(index + 1)",
            startSeconds: startSeconds,
            endSeconds: max(startSeconds + 0.001, endSeconds),
            regions: [
                CompositeDetectedRegion(
                    id: "\(prefix)ignore-1",
                    role: .ignore,
                    rect: .full,
                    pixelSize: px,
                    confidence: 1.0,
                    label: label
                ),
            ],
            activeSpeakerRegionID: nil,
            isUnsure: true
        )
    }

    private struct PanelCluster {
        var role: CompositeRegionRole
        var rects: [CompositeRect]
        var confidences: [Double]
        var labels: [String]
        var highlightScores: [Double]
        var mouthRatios: [Double]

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
                    if let h = panel.highlightScore, h.isFinite {
                        clusters[idx].highlightScores.append(h)
                    }
                    if let m = panel.mouthOpenRatio, m.isFinite {
                        clusters[idx].mouthRatios.append(m)
                    }
                } else {
                    clusters.append(PanelCluster(
                        role: panel.role,
                        rects: [panel.rect],
                        confidences: [panel.confidence],
                        labels: panel.label.map { [$0] } ?? [],
                        highlightScores: panel.highlightScore.flatMap { $0.isFinite ? [$0] : nil } ?? [],
                        mouthRatios: panel.mouthOpenRatio.flatMap { $0.isFinite ? [$0] : nil } ?? []
                    ))
                }
            }
        }

        // Never drop panels seen once: keep every detected cluster.
        var stableClusters = clusters

        // Sort deterministically: screen -> content -> camera -> ignore, then top-left spatial order.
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

            let rect = clampedRect(cluster.meanRect) ?? .full
            let pxW = max(1, Int((rect.width * Double(frameSize.width)).rounded()))
            let pxH = max(1, Int((rect.height * Double(frameSize.height)).rounded()))
            let avgConf = cluster.confidences.reduce(0, +) / Double(max(1, cluster.confidences.count))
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

            let meanHighlight: Double? = cluster.highlightScores.isEmpty
                ? nil
                : (cluster.highlightScores.reduce(0, +) / Double(cluster.highlightScores.count))
            let mouthActivity: Double? = computeMouthActivity(cluster.mouthRatios)

            regions.append(CompositeDetectedRegion(
                id: "\(prefix)\(cluster.role.rawValue)-\(count)",
                role: cluster.role,
                rect: rect,
                pixelSize: CompositePixelSize(width: pxW, height: pxH),
                confidence: finalConf,
                label: resolvedLabel,
                isPresenter: false,
                highlightScore: meanHighlight,
                mouthActivity: mouthActivity
            ))
        }

        // Lutty never decides who the teacher/presenter is on its own: every camera starts unconfirmed
        // until the user explicitly chooses "This Is Me".
        return CompositeRegionStretch(
            id: "stretch-\(index + 1)",
            startSeconds: startSeconds,
            endSeconds: max(startSeconds + 0.001, endSeconds),
            regions: regions,
            activeSpeakerRegionID: nil,
            isUnsure: isUnsure
        )
    }

    private static func computeMouthActivity(_ ratios: [Double]) -> Double? {
        guard ratios.count >= 2 else { return nil }
        let mean = ratios.reduce(0, +) / Double(ratios.count)
        let variance = ratios.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(ratios.count)
        let stdDev = sqrt(max(0, variance))
        var deltaSum = 0.0
        for i in 1..<ratios.count {
            deltaSum += abs(ratios[i] - ratios[i - 1])
        }
        let meanDelta = deltaSum / Double(ratios.count - 1)
        return max(stdDev, meanDelta * 0.75)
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

    private static func layoutsMatch(
        _ lhs: [SampleClassifiedPanel],
        _ rhs: [SampleClassifiedPanel]
    ) -> Bool {
        // Keep all non-ignore panels plus substantial ignored panels (chat sidebars, name tiles) so
        // opening chat or name tiles splits into a distinct stretch, while tiny toolbars do not.
        func isSignificant(_ panel: SampleClassifiedPanel) -> Bool {
            if panel.role != .ignore { return true }
            return (panel.rect.width * panel.rect.height) >= 0.04
        }
        let a = lhs.filter(isSignificant)
        let b = rhs.filter(isSignificant)
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }

        var usedB: Set<Int> = []
        for panelA in a {
            var matched = false
            let nameA = panelA.role == .camera ? normalizedParticipantName(from: panelA.label) : nil
            for (idxB, panelB) in b.enumerated() where !usedB.contains(idxB) {
                guard panelA.role == panelB.role && iou(panelA.rect, panelB.rect) >= 0.65 else { continue }
                if panelA.role == .camera {
                    let nameB = normalizedParticipantName(from: panelB.label)
                    if let nameA, let nameB, nameA != nameB {
                        continue
                    }
                }
                usedB.insert(idxB)
                matched = true
                break
            }
            if !matched { return false }
        }
        return true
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

    // MARK: - Privacy Check (Honest Issue List)

    /// Lists every concrete privacy issue in `project`:
    /// 1. A person or panel that may be showing (`visibleRegion`).
    /// 2. A stretch or region waiting for review (`needsReview`).
    /// 3. A part of a recording nobody looked at (`uncheckedRange`).
    ///
    /// Turning on Hide Others never empties this list on its own.
    public static func privacyIssues(
        in project: CompositeProject,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> [CompositePrivacyIssue] {
        let isSingleRecordingProject = project.sources.contains(where: { $0.region != nil })
            || !project.ignoreRegions.isEmpty
            || project.checkedRanges != nil
        guard isSingleRecordingProject else { return [] }

        func resolvedCanonical(_ rawPath: String) -> String {
            CompositeSource.resolveFilePath(rawPath, relativeTo: baseDirectory).standardizedFileURL.path
        }

        let effectiveScenes: [CompositeScene]
        if project.scenes.isEmpty {
            let focus = project.defaultFocusSourceID()
            let secondary = project.defaultSecondarySourceID(excluding: focus)
            let cam = project.defaultCameraSourceID()
            effectiveScenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: focus,
                    secondarySourceID: secondary,
                    cameraSourceID: cam
                ),
            ]
        } else {
            effectiveScenes = project.scenes
        }

        var issues: [CompositePrivacyIssue] = []
        var reportedVisibleIgnoreIDs: Set<String> = []
        var reportedUnsureRangeKeys: Set<String> = []

        func rangeKey(_ path: String, _ start: Double?, _ end: Double?) -> String {
            let s = Int64(((start ?? 0) * 100).rounded())
            let e = end.map { Int64(($0 * 100).rounded()) } ?? -1
            return "\(path):\(s):\(e)"
        }

        func isCoveredByActiveIgnore(source: CompositeSource) -> Bool {
            guard project.hideIgnoredRegions, let region = source.region else { return false }
            let srcCanon = resolvedCanonical(source.path)
            return project.ignoreRegions.contains { ignore in
                guard ignore.sourcePath == source.path || resolvedCanonical(ignore.sourcePath) == srcCanon else {
                    return false
                }
                guard overlapFraction(of: region.rect, inside: ignore.rect) >= 0.95 else { return false }
                let s1 = region.startSeconds ?? 0
                let e1 = region.endSeconds ?? Double.infinity
                let s2 = ignore.startSeconds ?? 0
                let e2 = ignore.endSeconds ?? Double.infinity
                return s2 <= s1 + 1e-4 && e2 >= e1 - 1e-4
            }
        }

        // 1. People or panels that may be showing.
        if !project.hideIgnoredRegions {
            for scene in effectiveScenes {
                let layout = scene.customLayout ?? project.layout(forID: scene.layoutID)
                let visibleRoles: Set<CompositeSlotRole> = Set((layout?.slots ?? []).filter { !$0.isHidden }.map(\.role))

                var activeSourceIDs: [String] = []
                if visibleRoles.contains(.focus), let id = scene.focusSourceID ?? project.defaultFocusSourceID(at: scene.startSeconds) {
                    activeSourceIDs.append(id)
                }
                if visibleRoles.contains(.secondary), let id = scene.secondarySourceID ?? project.defaultSecondarySourceID(excluding: scene.focusSourceID, at: scene.startSeconds) {
                    activeSourceIDs.append(id)
                }
                if visibleRoles.contains(.camera), let id = scene.cameraSourceID ?? project.defaultCameraSourceID(at: scene.startSeconds) {
                    activeSourceIDs.append(id)
                }
                if visibleRoles.contains(.background), let id = project.sources.first(where: { $0.role == .background })?.id {
                    activeSourceIDs.append(id)
                }

                for sourceID in activeSourceIDs {
                    guard let source = project.source(forID: sourceID) else { continue }
                    let sourceRect = source.region?.rect ?? .full
                    let srcCanon = resolvedCanonical(source.path)
                    for ignore in project.ignoreRegions where !reportedVisibleIgnoreIDs.contains(ignore.id) {
                        guard ignore.sourcePath == source.path || resolvedCanonical(ignore.sourcePath) == srcCanon else {
                            continue
                        }
                        let inter = intersection(sourceRect, ignore.rect)
                        guard inter.width * inter.height > 1e-6 else { continue }
                        if timeRangesOverlap(
                            aStart: source.region?.startSeconds,
                            aEnd: source.region?.endSeconds,
                            bStart: ignore.startSeconds,
                            bEnd: ignore.endSeconds
                        ) {
                            reportedVisibleIgnoreIDs.insert(ignore.id)
                            let label = ignore.label?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let name = (label?.isEmpty == false) ? label! : "An ignored region"
                            issues.append(CompositePrivacyIssue(
                                id: "visible:\(ignore.id)",
                                kind: .visibleRegion,
                                startSeconds: max(0, ignore.startSeconds ?? source.region?.startSeconds ?? scene.startSeconds),
                                endSeconds: ignore.endSeconds ?? source.region?.endSeconds,
                                message: "Hide Others is off — \(name) may show.",
                                sourcePath: ignore.sourcePath,
                                regionID: ignore.id
                            ))
                        }
                    }
                }
            }
        }

        // Check for unconfirmed cameras, content panels, or uncertain screens that are not covered at all.
        var reportedVisibleSourceIDs: Set<String> = []
        for source in project.sources {
            guard let region = source.region else { continue }
            let needsCover: Bool
            switch source.role {
            case .camera:
                needsCover = !region.isPresenter
            case .content:
                needsCover = true
            case .screen:
                needsCover = !isConfidentScreen(region)
            case .background, .voice, .music:
                needsCover = false
            }
            guard needsCover else { continue }
            if !project.hideIgnoredRegions || !isCoveredByActiveIgnore(source: source) {
                let alreadyLinked = project.ignoreRegions.contains {
                    $0.linkedSourceID == source.id && reportedVisibleIgnoreIDs.contains($0.id)
                }
                if !alreadyLinked && reportedVisibleSourceIDs.insert(source.id).inserted {
                    let label = (source.label ?? region.label)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = (label?.isEmpty == false) ? label! : source.role.rawValue.capitalized
                    let reason = project.hideIgnoredRegions
                        ? "\(name) is not covered yet."
                        : "Hide Others is off — \(name) may show."
                    issues.append(CompositePrivacyIssue(
                        id: "visible-src:\(source.id)",
                        kind: .visibleRegion,
                        startSeconds: max(0, region.startSeconds ?? 0),
                        endSeconds: region.endSeconds,
                        message: reason,
                        sourcePath: source.path,
                        regionID: source.id
                    ))
                }
            }
        }

        // 2. Stretches or regions waiting for review (reported even when Hide Others is on).
        for ignore in project.ignoreRegions where ignore.kind == .unsure && !ignore.isReviewed {
            let canon = resolvedCanonical(ignore.sourcePath)
            let key = rangeKey(canon, ignore.startSeconds, ignore.endSeconds)
            if reportedUnsureRangeKeys.insert(key).inserted {
                let rawLabel = ignore.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let message: String
                if rawLabel.lowercased().contains("could not be read") || rawLabel.lowercased().contains("undecodable") {
                    message = "Frames could not be read here — covered until you check."
                } else if rawLabel.lowercased().contains("added") {
                    message = "Added section — covered until you set its regions."
                } else if rawLabel.lowercased().contains("transition") {
                    message = "Layout changed here — covered until you check."
                } else {
                    message = "Lutty is unsure here — covered until you check."
                }
                issues.append(CompositePrivacyIssue(
                    id: "review:\(ignore.id)",
                    kind: .needsReview,
                    startSeconds: max(0, ignore.startSeconds ?? 0),
                    endSeconds: ignore.endSeconds,
                    message: message,
                    sourcePath: ignore.sourcePath,
                    regionID: ignore.id
                ))
            }
        }

        // Unconfirmed cameras in stretches that do not yet have a confirmed presenter and were not kept covered.
        struct StretchBucketKey: Hashable {
            let canonPath: String
            let startMS: Int64
            let endMS: Int64
        }
        var cameraBuckets: [StretchBucketKey: (path: String, start: Double?, end: Double?, cameras: [CompositeSource])] = [:]
        for source in project.sources where source.role == .camera && source.region != nil {
            let region = source.region!
            let canon = resolvedCanonical(source.path)
            let key = StretchBucketKey(
                canonPath: canon,
                startMS: Int64(((region.startSeconds ?? 0) * 100).rounded()),
                endMS: region.endSeconds.map { Int64(($0 * 100).rounded()) } ?? -1
            )
            var entry = cameraBuckets[key] ?? (path: source.path, start: region.startSeconds, end: region.endSeconds, cameras: [])
            entry.cameras.append(source)
            cameraBuckets[key] = entry
        }
        for (_, bucket) in cameraBuckets {
            let hasConfirmedPresenter = bucket.cameras.contains { $0.region?.isPresenter == true }
            let allReviewed = bucket.cameras.allSatisfy { $0.region?.isReviewed == true }
            guard !hasConfirmedPresenter, !allReviewed, let firstCam = bucket.cameras.first else { continue }
            let canon = resolvedCanonical(bucket.path)
            let key = rangeKey(canon, bucket.start, bucket.end)
            guard !reportedUnsureRangeKeys.contains(key) else { continue }
            reportedUnsureRangeKeys.insert(key)
            let msg = bucket.cameras.count == 1
                ? "Camera not confirmed — pick This Is Me or keep covered."
                : "No presenter chosen — pick This Is Me or keep covered."
            issues.append(CompositePrivacyIssue(
                id: "review-cam:\(firstCam.id)",
                kind: .needsReview,
                startSeconds: max(0, bucket.start ?? 0),
                endSeconds: bucket.end,
                message: msg,
                sourcePath: bucket.path,
                regionID: firstCam.id
            ))
        }

        // Small or uncertain screens not already reported via an unsure cover at the same range.
        for source in project.sources where source.role == .screen && source.region != nil {
            let region = source.region!
            guard !isConfidentScreen(region), !region.isReviewed else { continue }
            let canon = resolvedCanonical(source.path)
            let key = rangeKey(canon, region.startSeconds, region.endSeconds)
            guard reportedUnsureRangeKeys.insert(key).inserted else { continue }
            issues.append(CompositePrivacyIssue(
                id: "review-scr:\(source.id)",
                kind: .needsReview,
                startSeconds: max(0, region.startSeconds ?? 0),
                endSeconds: region.endSeconds,
                message: "Screen region is small or uncertain — check this section.",
                sourcePath: source.path,
                regionID: source.id
            ))
        }

        // 3. Parts of each recording that nobody looked at (reported even when Hide Others is on).
        struct RecordingInfo {
            let rawPath: String
            let canonPath: String
            var duration: Double?
            var isStillOnly: Bool
        }
        var recordingsByCanon: [String: RecordingInfo] = [:]
        var recordingOrder: [String] = []

        func registerRecording(rawPath: String, duration: Double?, isStill: Bool) {
            let canon = resolvedCanonical(rawPath)
            if var existing = recordingsByCanon[canon] {
                if let duration, duration.isFinite, duration > 0 {
                    existing.duration = max(existing.duration ?? 0, duration)
                }
                existing.isStillOnly = existing.isStillOnly && isStill
                recordingsByCanon[canon] = existing
            } else {
                recordingOrder.append(canon)
                recordingsByCanon[canon] = RecordingInfo(
                    rawPath: rawPath,
                    canonPath: canon,
                    duration: (duration?.isFinite == true && (duration ?? 0) > 0) ? duration : nil,
                    isStillOnly: isStill
                )
            }
        }

        for source in project.sources where source.region != nil {
            let probed = sourceDurations[source.id]
                ?? sourceDurations[source.path]
                ?? sourceDurations[resolvedCanonical(source.path)]
            let knownDur = probed ?? source.durationSeconds ?? source.region?.endSeconds
            registerRecording(rawPath: source.path, duration: knownDur, isStill: source.isStillImage)
        }
        for ignore in project.ignoreRegions {
            let canon = resolvedCanonical(ignore.sourcePath)
            let probed = sourceDurations[ignore.sourcePath] ?? sourceDurations[canon]
            let knownDur = probed ?? ignore.endSeconds
            registerRecording(rawPath: ignore.sourcePath, duration: knownDur, isStill: false)
        }

        for canon in recordingOrder {
            guard let info = recordingsByCanon[canon] else { continue }
            let matchingChecked = project.checkedRanges?.first {
                $0.sourcePath == info.rawPath || resolvedCanonical($0.sourcePath) == canon
            }
            // A part explicitly kept covered with full-frame .cover counts as checked.
            let reviewedCoveredRanges: [CompositeCheckedTimeRange] = project.ignoreRegions.compactMap { ignore in
                guard ignore.isReviewed, ignore.style == .cover,
                      ignore.rect.width >= 0.99 && ignore.rect.height >= 0.99 else { return nil }
                guard ignore.sourcePath == info.rawPath || resolvedCanonical(ignore.sourcePath) == canon else {
                    return nil
                }
                let s = max(0, ignore.startSeconds ?? 0)
                let e = ignore.endSeconds ?? info.duration ?? Double.infinity
                guard e >= s else { return nil }
                return CompositeCheckedTimeRange(startSeconds: s, endSeconds: e)
            }
            let combinedRanges = (matchingChecked?.ranges ?? []) + reviewedCoveredRanges
            guard !combinedRanges.isEmpty else {
                issues.append(CompositePrivacyIssue(
                    id: "unchecked:\(canon):all",
                    kind: .uncheckedRange,
                    startSeconds: 0,
                    endSeconds: info.duration,
                    message: "This recording has not been checked for layout changes.",
                    sourcePath: info.rawPath,
                    regionID: nil
                ))
                continue
            }

            guard !info.isStillOnly, let totalDur = info.duration, totalDur > 0.5 else {
                continue
            }

            // Merge checked + kept-covered ranges and compute uncovered gaps inside [0, totalDur].
            let sortedRanges = combinedRanges
                .filter { $0.startSeconds.isFinite && ($0.endSeconds.isFinite || $0.endSeconds == .infinity) && $0.endSeconds >= $0.startSeconds }
                .sorted { $0.startSeconds < $1.startSeconds }

            var merged: [CompositeCheckedTimeRange] = []
            for r in sortedRanges {
                let s = max(0, min(totalDur, r.startSeconds))
                let e = max(s, min(totalDur, r.endSeconds))
                if let last = merged.last, s <= last.endSeconds + 0.25 {
                    merged[merged.count - 1].endSeconds = max(last.endSeconds, e)
                } else {
                    merged.append(CompositeCheckedTimeRange(startSeconds: s, endSeconds: e))
                }
            }

            let minGapToReport = 0.5
            var cursor = 0.0
            var gapIdx = 1
            for r in merged {
                if r.startSeconds - cursor >= minGapToReport {
                    issues.append(CompositePrivacyIssue(
                        id: "unchecked:\(canon):\(gapIdx)",
                        kind: .uncheckedRange,
                        startSeconds: cursor,
                        endSeconds: r.startSeconds,
                        message: "This part of the recording was not checked.",
                        sourcePath: info.rawPath,
                        regionID: nil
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
                    message: "This part of the recording was not checked.",
                    sourcePath: info.rawPath,
                    regionID: nil
                ))
            }
        }

        let kindOrder: [CompositePrivacyIssue.Kind: Int] = [
            .visibleRegion: 0,
            .needsReview: 1,
            .uncheckedRange: 2,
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

    /// Returns `true` whenever `privacyIssues(in:)` is non-empty.
    public static func privacySuggestionActive(
        in project: CompositeProject,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> Bool {
        !privacyIssues(in: project, sourceDurations: sourceDurations, baseDirectory: baseDirectory).isEmpty
    }

    /// Single shared export-refusal check used by `CompositeRender.export`, the App (Compose, Export, Quick Export),
    /// and `lutty-cli` (`composite run`, `project export`).
    ///
    /// Returns `nil` when Hide Others is off, or when no unchecked/unsure part falls inside the exported recording span.
    public static func exportPrivacyBlocker(
        for project: CompositeProject,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> CompositeExportPrivacyBlocker? {
        guard project.hideIgnoredRegions else { return nil }
        let issues = privacyIssues(in: project, sourceDurations: sourceDurations, baseDirectory: baseDirectory)
        guard !issues.isEmpty else { return nil }

        func resolvedCanonical(_ rawPath: String) -> String {
            CompositeSource.resolveFilePath(rawPath, relativeTo: baseDirectory).standardizedFileURL.path
        }

        // Filter out issues wholly outside every source's trimmed export window for that recording.
        let included: [CompositePrivacyIssue] = issues.filter { issue in
            guard let rawPath = issue.sourcePath else { return true }
            let canon = resolvedCanonical(rawPath)
            let matchingSources = project.sources.filter {
                $0.path == rawPath || resolvedCanonical($0.path) == canon
            }
            guard !matchingSources.isEmpty else { return true }
            let issueEnd = issue.endSeconds ?? Double.infinity
            return matchingSources.contains { src in
                let trimStart = src.trimStartSeconds ?? 0.0
                let trimEnd = src.trimEndSeconds ?? src.durationSeconds ?? Double.infinity
                return max(issue.startSeconds, trimStart) < min(issueEnd, trimEnd) - 1e-4
                    || (abs(issue.startSeconds - issueEnd) <= 1e-4 && issue.startSeconds >= trimStart - 1e-4 && issue.startSeconds <= trimEnd + 1e-4)
            }
        }

        guard let first = included.first else { return nil }
        let whereText = formatClock(first.startSeconds)
        let message: String = included.count == 1
            ? "1 part needs checking before exporting (first at \(whereText))."
            : "\(included.count) parts need checking before exporting (first at \(whereText))."
        return CompositeExportPrivacyBlocker(issues: included, firstIssue: first, message: message)
    }

    /// Convenience overload checking `plan.project` via the same shared export-refusal function.
    public static func exportPrivacyBlocker(
        for plan: CompositePlan,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil
    ) -> CompositeExportPrivacyBlocker? {
        exportPrivacyBlocker(for: plan.project, sourceDurations: sourceDurations, baseDirectory: baseDirectory)
    }

    /// Checks off one privacy issue by either accepting what Lutty would show (`.accept`) or keeping it covered
    /// (`.keepCovered`). Persists on the project and resets automatically if regions or times are later edited.
    public static func applyingPrivacyReview(
        _ action: CompositePrivacyReviewAction,
        to project: CompositeProject,
        regionID: String? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        sourcePath: String? = nil,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        var copy = project
        func resolvedCanonical(_ rawPath: String) -> String {
            CompositeSource.resolveFilePath(rawPath, relativeTo: baseDirectory).standardizedFileURL.path
        }

        let targetSourceIdx = regionID.flatMap { id in copy.sources.firstIndex(where: { $0.id == id }) }
        let targetIgnoreIdx = regionID.flatMap { id in copy.ignoreRegions.firstIndex(where: { $0.id == id }) }

        let targetPath: String? = sourcePath
            ?? targetSourceIdx.map { copy.sources[$0].path }
            ?? targetIgnoreIdx.map { copy.ignoreRegions[$0].sourcePath }
            ?? copy.sources.first(where: { $0.region != nil })?.path
            ?? copy.ignoreRegions.first?.sourcePath
        let targetStart: Double? = startSeconds
            ?? targetSourceIdx.flatMap { copy.sources[$0].region?.startSeconds }
            ?? targetIgnoreIdx.flatMap { copy.ignoreRegions[$0].startSeconds }
        let targetEnd: Double? = endSeconds
            ?? targetSourceIdx.flatMap { copy.sources[$0].region?.endSeconds }
            ?? targetIgnoreIdx.flatMap { copy.ignoreRegions[$0].endSeconds }

        func sameRange(_ aStart: Double?, _ aEnd: Double?, _ bStart: Double?, _ bEnd: Double?) -> Bool {
            let sMatch = abs((aStart ?? 0) - (bStart ?? 0)) <= 1e-2
            switch (aEnd, bEnd) {
            case (nil, nil): return sMatch
            case let (a?, b?): return sMatch && abs(a - b) <= 1e-2
            default: return false
            }
        }

        func matchesTargetPath(_ path: String) -> Bool {
            guard let targetPath else { return true }
            return path == targetPath || resolvedCanonical(path) == resolvedCanonical(targetPath)
        }

        switch action {
        case .keepCovered:
            var handled = false
            if let iIdx = targetIgnoreIdx {
                copy.ignoreRegions[iIdx].isReviewed = true
                if copy.ignoreRegions[iIdx].kind == .unsure {
                    copy.ignoreRegions[iIdx].style = .cover
                }
                let s = copy.ignoreRegions[iIdx].startSeconds
                let e = copy.ignoreRegions[iIdx].endSeconds
                let p = copy.ignoreRegions[iIdx].sourcePath
                let pCanon = resolvedCanonical(p)
                for idx in copy.sources.indices where copy.sources[idx].region != nil {
                    guard copy.sources[idx].path == p || resolvedCanonical(copy.sources[idx].path) == pCanon else { continue }
                    if sameRange(copy.sources[idx].region?.startSeconds, copy.sources[idx].region?.endSeconds, s, e) {
                        copy.sources[idx].region?.isReviewed = true
                    }
                }
                handled = true
            }

            if let sIdx = targetSourceIdx, let reg = copy.sources[sIdx].region {
                let p = copy.sources[sIdx].path
                let pCanon = resolvedCanonical(p)
                let defaultStyle = copy.ignoreRegions.first(where: { $0.kind != .unsure })?.style
                    ?? copy.ignoreRegions.first?.style
                    ?? .cover
                for idx in copy.sources.indices where copy.sources[idx].region != nil {
                    guard copy.sources[idx].path == p || resolvedCanonical(copy.sources[idx].path) == pCanon else { continue }
                    guard sameRange(copy.sources[idx].region?.startSeconds, copy.sources[idx].region?.endSeconds, reg.startSeconds, reg.endSeconds) else {
                        continue
                    }
                    let src = copy.sources[idx]
                    let isUnconfirmedCam = src.role == .camera && src.region?.isPresenter != true
                    let isUncertainScreen = src.role == .screen && !isConfidentScreen(src.region!)
                    if isUnconfirmedCam || src.role == .content || isUncertainScreen {
                        copy.sources[idx].region?.isReviewed = true
                        if !copy.ignoreRegions.contains(where: { $0.linkedSourceID == src.id }) {
                            let kind: CompositeIgnoreRegion.ProtectionKind = isUncertainScreen ? .unsure : .unconfirmedSource
                            copy.ignoreRegions.append(CompositeIgnoreRegion(
                                id: copy.nextIgnoreRegionID(prefix: "ignore-\(src.role.rawValue)"),
                                sourcePath: src.path,
                                rect: src.region!.rect,
                                startSeconds: src.region?.startSeconds,
                                endSeconds: src.region?.endSeconds,
                                label: src.label ?? src.region?.label ?? src.role.rawValue.capitalized,
                                style: kind == .unsure ? .cover : defaultStyle,
                                kind: kind,
                                linkedSourceID: src.id,
                                isReviewed: true
                            ))
                        }
                    }
                }
                for idx in copy.ignoreRegions.indices {
                    guard copy.ignoreRegions[idx].sourcePath == p
                        || resolvedCanonical(copy.ignoreRegions[idx].sourcePath) == pCanon else { continue }
                    if sameRange(copy.ignoreRegions[idx].startSeconds, copy.ignoreRegions[idx].endSeconds, reg.startSeconds, reg.endSeconds) {
                        copy.ignoreRegions[idx].isReviewed = true
                    }
                }
                handled = true
            }

            if !handled, let targetPath {
                // Unchecked range or time-range review: cover the entire frame with .cover and mark reviewed.
                let s = max(0, targetStart ?? 0)
                let matchingIdx = copy.ignoreRegions.firstIndex { ignore in
                    ignore.kind == .unsure
                        && ignore.rect.width >= 0.99 && ignore.rect.height >= 0.99
                        && matchesTargetPath(ignore.sourcePath)
                        && sameRange(ignore.startSeconds, ignore.endSeconds, targetStart, targetEnd)
                }
                if let matchingIdx {
                    copy.ignoreRegions[matchingIdx].style = .cover
                    copy.ignoreRegions[matchingIdx].isReviewed = true
                } else {
                    copy.ignoreRegions.append(CompositeIgnoreRegion(
                        id: copy.nextIgnoreRegionID(prefix: "ignore-covered"),
                        sourcePath: targetPath,
                        rect: .full,
                        startSeconds: targetStart ?? s,
                        endSeconds: targetEnd,
                        label: "Kept covered",
                        style: .cover,
                        kind: .unsure,
                        isReviewed: true
                    ))
                }
            }

        case .accept:
            if let iIdx = targetIgnoreIdx {
                let ignore = copy.ignoreRegions[iIdx]
                if let linkedID = ignore.linkedSourceID,
                   let sIdx = copy.sources.firstIndex(where: { $0.id == linkedID }),
                   copy.sources[sIdx].role == .screen {
                    // Accept a small/uncertain screen region.
                    copy.sources[sIdx].region?.isUnsure = false
                    copy.sources[sIdx].region?.confidence = 1.0
                    copy.sources[sIdx].region?.isReviewed = true
                    copy.ignoreRegions.remove(at: iIdx)
                    for scIdx in copy.scenes.indices where copy.scenes[scIdx].layoutID != "title-card" && copy.scenes[scIdx].titleCard == nil {
                        let t = copy.scenes[scIdx].startSeconds
                        if copy.isSourceActive(copy.sources[sIdx], at: t), copy.scenes[scIdx].focusSourceID == nil {
                            copy.scenes[scIdx].focusSourceID = linkedID
                            if copy.scenes[scIdx].cameraSourceID != nil {
                                copy.scenes[scIdx].layoutID = "presenter"
                            } else {
                                copy.scenes[scIdx].layoutID = "screen"
                            }
                        }
                    }
                    return copy
                }

                // If this stretch has a single unconfirmed camera and no screen, accepting confirms that camera.
                let pCanon = resolvedCanonical(ignore.sourcePath)
                let stretchSources = copy.sources.filter { src in
                    guard src.region != nil else { return false }
                    guard src.path == ignore.sourcePath || resolvedCanonical(src.path) == pCanon else { return false }
                    return sameRange(src.region?.startSeconds, src.region?.endSeconds, ignore.startSeconds, ignore.endSeconds)
                }
                let stretchScreens = stretchSources.filter { $0.role == .screen && ($0.region?.confidence ?? 1.0) > 1e-6 }
                let stretchCameras = stretchSources.filter { $0.role == .camera }
                if stretchScreens.isEmpty && stretchCameras.count == 1 {
                    return copy.settingPresenter(sourceID: stretchCameras[0].id)
                }
                if !stretchScreens.isEmpty {
                    // Accept showing the screen(s) while keeping unconfirmed cameras covered.
                    copy.ignoreRegions[iIdx].isReviewed = true
                    for idx in copy.sources.indices where copy.sources[idx].region != nil {
                        guard copy.sources[idx].path == ignore.sourcePath
                            || resolvedCanonical(copy.sources[idx].path) == pCanon else { continue }
                        if sameRange(copy.sources[idx].region?.startSeconds, copy.sources[idx].region?.endSeconds, ignore.startSeconds, ignore.endSeconds) {
                            if copy.sources[idx].role == .screen && (copy.sources[idx].region?.confidence ?? 1.0) > 1e-6 {
                                copy.sources[idx].region?.isUnsure = false
                                copy.sources[idx].region?.confidence = 1.0
                            }
                            copy.sources[idx].region?.isReviewed = true
                        }
                    }
                    if stretchScreens.contains(where: { isConfidentScreen($0.region!) }) {
                        copy.ignoreRegions.remove(at: iIdx)
                    }
                    return copy
                }
                // Pure unsure transition gap / unreadable frame / added section: what Lutty shows is the cover.
                copy.ignoreRegions[iIdx].isReviewed = true
                copy.ignoreRegions[iIdx].style = .cover
                return copy
            }

            if let sIdx = targetSourceIdx, let reg = copy.sources[sIdx].region {
                let src = copy.sources[sIdx]
                if src.role == .screen {
                    copy.sources[sIdx].region?.isUnsure = false
                    copy.sources[sIdx].region?.confidence = 1.0
                    copy.sources[sIdx].region?.isReviewed = true
                    copy.ignoreRegions.removeAll { $0.linkedSourceID == src.id }
                    return copy
                }
                if src.role == .camera {
                    // If the stretch already has a confident screen, "Accept" accepts showing the screen with
                    // unconfirmed cameras kept covered; if there is no screen and one camera, confirms that camera.
                    let pCanon = resolvedCanonical(src.path)
                    let stretchHasConfidentScreen = copy.sources.contains { other in
                        guard other.role == .screen, let oReg = other.region else { return false }
                        guard other.path == src.path || resolvedCanonical(other.path) == pCanon else { return false }
                        return sameRange(oReg.startSeconds, oReg.endSeconds, reg.startSeconds, reg.endSeconds)
                            && isConfidentScreen(oReg)
                    }
                    let stretchCameras = copy.sources.filter { other in
                        guard other.role == .camera, let oReg = other.region else { return false }
                        guard other.path == src.path || resolvedCanonical(other.path) == pCanon else { return false }
                        return sameRange(oReg.startSeconds, oReg.endSeconds, reg.startSeconds, reg.endSeconds)
                    }
                    if !stretchHasConfidentScreen && stretchCameras.count == 1 {
                        return copy.settingPresenter(sourceID: src.id)
                    }
                    // Keep unconfirmed cameras covered while accepting the stretch.
                    return applyingPrivacyReview(
                        .keepCovered,
                        to: copy,
                        regionID: src.id,
                        startSeconds: reg.startSeconds,
                        endSeconds: reg.endSeconds,
                        sourcePath: src.path,
                        baseDirectory: baseDirectory
                    )
                }
            }

            if let targetPath {
                // Accepting an unchecked time range records that the user checked that range.
                let s = max(0, targetStart ?? 0)
                let fallbackDur = copy.sources
                    .filter { matchesTargetPath($0.path) }
                    .compactMap(\.durationSeconds)
                    .max() ?? s
                let e = max(s, targetEnd ?? fallbackDur)
                var ranges = copy.checkedRanges ?? []
                if let entryIdx = ranges.firstIndex(where: { matchesTargetPath($0.sourcePath) }) {
                    ranges[entryIdx].ranges.append(CompositeCheckedTimeRange(startSeconds: s, endSeconds: e))
                } else {
                    ranges.append(CompositeRecordingCheckedRanges(
                        sourcePath: targetPath,
                        ranges: [CompositeCheckedTimeRange(startSeconds: s, endSeconds: e)]
                    ))
                }
                copy.checkedRanges = ranges
            }
        }

        return copy
    }

    private static func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Clean-Up Presets

    /// Applies one of the four Plan 81 single-recording clean-up presets using ordinary `CompositeProject` settings.
    public static func applyCleanupPreset(
        _ preset: CompositeCleanupPreset,
        to project: CompositeProject,
        naturalSizes: [String: CGSize] = [:],
        silenceTrim: (start: Double?, end: Double?)? = nil
    ) -> CompositeProject {
        _ = naturalSizes // Preserved in signature for caller parity; warnings are queried via `resolutionWarnings`.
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
            // 1. Enable Hide Others when ignore regions exist.
            if !updated.ignoreRegions.isEmpty {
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

                    if let validStart {
                        let delta = validStart - previousTrimStart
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

                            // Drop any non-title-card leading stretch collapsed to <= 0 duration by the trim.
                            let nonCardIndices = updated.scenes.indices.filter { idx in
                                updated.scenes[idx].layoutID != "title-card" && updated.scenes[idx].titleCard == nil
                            }
                            if nonCardIndices.count > 1 {
                                var dropIndices: Set<Int> = []
                                for pos in 0..<(nonCardIndices.count - 1) {
                                    let idx = nonCardIndices[pos]
                                    let nextIdx = nonCardIndices[pos + 1]
                                    let scene = updated.scenes[idx]
                                    let nextStart = updated.scenes[nextIdx].startSeconds
                                    let collapsedByNext = nextStart <= scene.startSeconds + eps
                                    let collapsedByDuration = scene.durationSeconds.map { $0 <= eps } ?? false
                                    if collapsedByNext || collapsedByDuration {
                                        dropIndices.insert(idx)
                                    }
                                }
                                if !dropIndices.isEmpty {
                                    updated.scenes = updated.scenes.enumerated()
                                        .filter { !dropIndices.contains($0.offset) }
                                        .map(\.element)
                                }
                            }
                            // Also guard against a single remaining scene with non-positive explicit duration.
                            for idx in updated.scenes.indices {
                                if let dur = updated.scenes[idx].durationSeconds, dur <= eps {
                                    updated.scenes[idx].durationSeconds = nil
                                }
                            }
                        }
                    }
                }
            }

            // 3. Select clean Presenter / Screen / Camera layout per scene using master->native time resolution.
            for idx in updated.scenes.indices {
                guard updated.scenes[idx].layoutID != "title-card", updated.scenes[idx].titleCard == nil else {
                    continue
                }
                let t = updated.scenes[idx].startSeconds
                let existingFocus = updated.scenes[idx].focusSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    if updated.hideIgnoredRegions, let region = src.region {
                        if src.role == .screen && !isConfidentScreen(region) { return nil }
                        if src.role == .content { return nil }
                    }
                    return id
                }
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    if updated.hideIgnoredRegions, let region = src.region, src.role == .camera, !region.isPresenter {
                        return nil
                    }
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
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    if updated.hideIgnoredRegions, let region = src.region {
                        if src.role == .screen && !isConfidentScreen(region) { return nil }
                        if src.role == .content { return nil }
                    }
                    return id
                }
                let existingCamera = updated.scenes[idx].cameraSourceID.flatMap { id -> String? in
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    if updated.hideIgnoredRegions, let region = src.region, src.role == .camera, !region.isPresenter {
                        return nil
                    }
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
                let speakerLabel = updated.sources
                    .first(where: { $0.role == .camera && $0.region?.isPresenter == true })?.label
                    ?? (updated.hideIgnoredRegions ? nil : updated.sources.first(where: { $0.role == .camera })?.label)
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
                    guard (src.role == .screen || src.role == .content) && updated.isSourceActive(src, at: t) else {
                        return false
                    }
                    if updated.hideIgnoredRegions, let region = src.region {
                        if src.role == .content { return false }
                        if src.role == .screen && !isConfidentScreen(region) { return false }
                    }
                    return true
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
                    guard let src = updated.source(forID: id), updated.isSourceActive(src, at: t) else { return nil }
                    if updated.hideIgnoredRegions, let region = src.region, src.role == .camera, !region.isPresenter {
                        return nil
                    }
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

    // MARK: - Adding a Missed Section

    /// Inserts a new fully-covered unsure section `[startSeconds, endSeconds]` into `stretches`,
    /// splitting any existing stretches that overlap the range.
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
                next.append(head)
            }
            if stretch.endSeconds > e + eps {
                var tail = stretch
                tail.startSeconds = e
                next.append(tail)
            }
        }

        let resolvedSectionID = sectionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newStretchID = (resolvedSectionID?.isEmpty == false) ? resolvedSectionID! : "stretch-added-\(next.count + 1)"
        let newStretch = CompositeRegionStretch(
            id: newStretchID,
            startSeconds: s,
            endSeconds: e,
            regions: [
                CompositeDetectedRegion(
                    id: (resolvedSectionID?.isEmpty == false) ? resolvedSectionID! : "ignore-added-\(next.count + 1)",
                    role: .ignore,
                    rect: .full,
                    confidence: 1.0,
                    label: label
                ),
            ],
            activeSpeakerRegionID: nil,
            isUnsure: true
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

    /// Adds a missed section `[startSeconds, endSeconds]` to `project` for `recordingPath` so it starts
    /// fully covered (`.cover`, `kind: .unsure`) until its regions are set, preserving unrelated sources,
    /// title cards, trims, audio settings, and `checkedRanges`.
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

        let canonical = CompositeSource.resolveFilePath(recordingPath, relativeTo: baseDirectory).standardizedFileURL.path
        let existingSources = project.sources.filter {
            $0.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path == canonical
        }
        let unrelatedSources = project.sources.filter {
            $0.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path != canonical
        }
        let unrelatedIgnores = project.ignoreRegions.filter {
            CompositeSource.resolveFilePath($0.sourcePath, relativeTo: baseDirectory).standardizedFileURL.path != canonical
        }
        let currentStyle = project.ignoreRegions.first(where: { $0.kind != .unsure })?.style
            ?? project.ignoreRegions.first?.style
            ?? .cover

        let rebuilt = CompositeProject.fromSingleRecording(
            name: project.name,
            recordingPath: recordingPath,
            stretches: inserted.stretches,
            durationSeconds: max(reconstructed.duration, endSeconds),
            naturalSize: reconstructed.frameSize,
            hasAudio: reconstructed.hasAudio,
            hideIgnoredRegions: project.hideIgnoredRegions,
            ignoreStyle: currentStyle,
            output: project.output
        )

        let preservedOffset = existingSources.first?.offsetSeconds ?? 0
        let preservedTrimStart = existingSources.compactMap(\.trimStartSeconds).first
        let preservedTrimEnd = existingSources.compactMap(\.trimEndSeconds).first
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

        let explicitID = sectionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        var usedIgnoreIDs = Set(unrelatedIgnores.map(\.id))
        var newRecordingIgnores: [CompositeIgnoreRegion] = []
        var addedIgnoreID: String?
        for var ignore in rebuilt.ignoreRegions {
            if let linked = ignore.linkedSourceID, let mapped = sourceIDMap[linked] {
                ignore.linkedSourceID = mapped
            }
            let matchesAddedRange = ignore.kind == .unsure
                && abs((ignore.startSeconds ?? 0) - max(0, startSeconds)) <= 1e-3
                && abs((ignore.endSeconds ?? max(reconstructed.duration, endSeconds)) - max(startSeconds + 0.05, endSeconds)) <= 1e-3
            if matchesAddedRange, let explicitID, !explicitID.isEmpty, addedIgnoreID == nil,
               !usedIgnoreIDs.contains(explicitID), !usedSourceIDs.contains(explicitID) {
                ignore.id = explicitID
            }
            if !usedIgnoreIDs.insert(ignore.id).inserted {
                var suffix = 2
                while !usedIgnoreIDs.insert("\(ignore.id)-\(suffix)").inserted { suffix += 1 }
                ignore.id = "\(ignore.id)-\(suffix)"
            }
            if matchesAddedRange && addedIgnoreID == nil {
                addedIgnoreID = ignore.id
            }
            newRecordingIgnores.append(ignore)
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

        let existingTitleCards = project.scenes.filter { $0.layoutID == "title-card" || $0.titleCard != nil }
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

        var updated = project
        updated.sources = unrelatedSources + newRecordingSources
        updated.ignoreRegions = unrelatedIgnores + newRecordingIgnores
        updated.audio = mergedAudio
        updated.scenes = combinedScenes
        let finalRegionID = addedIgnoreID ?? newRecordingIgnores.last?.id ?? (explicitID ?? "section-1")
        return (updated, inserted.stretches, finalRegionID)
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

    private static func canonicalSort(_ rects: [CompositeRect]) -> [CompositeRect] {
        rects.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > 0.03 { return lhs.y < rhs.y }
            return lhs.x < rhs.x
        }
    }

    private static func canonicalPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath).standardizedFileURL.path
    }

    private static func timeRangesOverlap(
        aStart: Double?,
        aEnd: Double?,
        bStart: Double?,
        bEnd: Double?
    ) -> Bool {
        let s1 = aStart ?? 0.0
        let e1 = aEnd ?? Double.infinity
        let s2 = bStart ?? 0.0
        let e2 = bEnd ?? Double.infinity
        return max(s1, s2) < min(e1, e2) - 1e-6
    }
}
