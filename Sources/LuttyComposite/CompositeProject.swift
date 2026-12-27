import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Errors thrown while validating, encoding, decoding, or persisting a `CompositeProject`.
public enum CompositeProjectError: LocalizedError, Equatable, Sendable {
    case unsupportedVersion(found: Int, supported: ClosedRange<Int>)
    case validationFailed(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(found, supported):
            if found > supported.upperBound {
                return "Composite project version \(found) requires a newer version of Lutty (supported: \(supported.lowerBound)...\(supported.upperBound))."
            }
            return "Composite project version \(found) is not supported (supported: \(supported.lowerBound)...\(supported.upperBound))."
        case let .validationFailed(detail):
            return "Invalid Composite project: \(detail)"
        case let .ioFailed(detail):
            return "Composite project I/O failed: \(detail)"
        }
    }
}

/// Semantic role of one input source in a `CompositeProject`.
public enum CompositeSourceRole: String, Codable, CaseIterable, Hashable, Sendable {
    case camera
    case screen
    case content
    case background
    case voice
    case music

    /// True for roles that provide visual frames to layout slots.
    public var isVisual: Bool {
        switch self {
        case .camera, .screen, .content, .background:
            return true
        case .voice, .music:
            return false
        }
    }

    /// True for audio-only roles.
    public var isAudioOnly: Bool {
        switch self {
        case .voice, .music:
            return true
        case .camera, .screen, .content, .background:
            return false
        }
    }

    /// True for primary content sources eligible for focus cycling (`screen`, `content`).
    public var isFocusCandidate: Bool {
        self == .screen || self == .content
    }
}

/// Normalized crop region (`0...1`, top-left origin) within a parent recording file,
/// with optional time-stretch bounds `[startSeconds, endSeconds)` in parent-recording coordinates.
public struct CompositeSourceRegion: Codable, Equatable, Hashable, Sendable {
    public var rect: CompositeRect
    /// Inclusive stretch start in parent-recording seconds, or `nil` for start of recording (`0`).
    public var startSeconds: Double?
    /// Exclusive stretch end in parent-recording seconds, or `nil` for end of recording.
    public var endSeconds: Double?
    /// Optional human-readable region label (for example `"Camera · Priya"` or `"Screen"`).
    public var label: String?
    /// Optional detection confidence (`0...1`).
    public var confidence: Double?

    public init(
        rect: CompositeRect,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        label: String? = nil,
        confidence: Double? = nil
    ) {
        self.rect = rect
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.label = label
        self.confidence = confidence
    }

    /// Whether this region covers only part of its recording.
    public var isTimeBounded: Bool { startSeconds != nil || endSeconds != nil }

    /// Returns `true` when `timeSeconds` falls inside `[startSeconds ?? 0, endSeconds ?? +inf)`.
    public func covers(timeSeconds: Double) -> Bool {
        guard timeSeconds.isFinite, timeSeconds >= 0 else { return false }
        let epsilon = 1e-9
        if let startSeconds, timeSeconds < startSeconds - epsilon {
            return false
        }
        if let endSeconds, timeSeconds >= endSeconds - epsilon {
            return false
        }
        return true
    }
}

/// One ignored region within a parent recording (other participants, UI chrome, name labels)
/// that Hide Participants solidly covers whenever it would otherwise remain visible.
public struct CompositeIgnoreRegion: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sourcePath: String
    public var rect: CompositeRect
    public var startSeconds: Double?
    public var endSeconds: Double?
    public var label: String?

    public init(
        id: String,
        sourcePath: String,
        rect: CompositeRect,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        label: String? = nil
    ) {
        self.id = id
        self.sourcePath = sourcePath
        self.rect = rect
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.label = label
    }

    /// Returns `true` when `timeSeconds` falls inside `[startSeconds ?? 0, endSeconds ?? +inf)`.
    public func covers(timeSeconds: Double) -> Bool {
        guard timeSeconds.isFinite, timeSeconds >= 0 else { return false }
        let epsilon = 1e-9
        if let startSeconds, timeSeconds < startSeconds - epsilon {
            return false
        }
        if let endSeconds, timeSeconds >= endSeconds - epsilon {
            return false
        }
        return true
    }
}

/// Part of a recording left out of a Composite, in the recording's own seconds.
public struct CompositeRemovedRange: Codable, Equatable, Hashable, Sendable {
    public var startSeconds: Double
    public var endSeconds: Double

    public init(startSeconds: Double, endSeconds: Double) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// Contiguous time range `[startSeconds, endSeconds]` (in parent-recording seconds) checked by region detection.
public struct CompositeCheckedTimeRange: Codable, Equatable, Hashable, Sendable {
    public var startSeconds: Double
    public var endSeconds: Double
    /// `CompositeRegions.fileRevision` of the recording when it was checked. A file put in its place counts as unchecked.
    public var fileRevision: String?

    public init(startSeconds: Double, endSeconds: Double, fileRevision: String? = nil) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.fileRevision = fileRevision
    }
}

/// Saved checked time ranges for one recording file in a `CompositeProject`.
public struct CompositeRecordingCheckedRanges: Codable, Equatable, Hashable, Sendable {
    public var sourcePath: String
    public var ranges: [CompositeCheckedTimeRange]

    public init(sourcePath: String, ranges: [CompositeCheckedTimeRange]) {
        self.sourcePath = sourcePath
        self.ranges = ranges
    }
}

/// One saved privacy state for a stretch of a single-recording source.
public struct CompositeRegionStretchState: Codable, Equatable, Hashable, Sendable {
    public enum Review: String, Codable, CaseIterable, Hashable, Sendable {
        case notChecked
        case shownAsFound
        case keptCovered
    }

    public var sourcePath: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var review: Review
    /// Confirmed presenter camera source ID ("This Is Me") for this stretch, if any.
    public var confirmedCameraID: String?
    /// Screen source ID explicitly chosen with "Show Screen" (or auto-approved in a clean screen-only stretch).
    public var shownScreenID: String?
    /// True when detection was unsure here (transition gap, unreadable frame, no confident screen, or missed section).
    public var isUnsure: Bool
    /// Optional plain note explaining why this stretch was flagged (e.g. `"Layout changed"`, `"Frame could not be read"`).
    public var note: String?
    /// Optional explicit identifier for a user-added missed section (e.g. `"missed-1"`).
    public var sectionID: String?

    public init(
        sourcePath: String,
        startSeconds: Double,
        endSeconds: Double,
        review: Review = .notChecked,
        confirmedCameraID: String? = nil,
        shownScreenID: String? = nil,
        isUnsure: Bool = false,
        note: String? = nil,
        sectionID: String? = nil
    ) {
        self.sourcePath = sourcePath
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.review = review
        self.confirmedCameraID = confirmedCameraID
        self.shownScreenID = shownScreenID
        self.isUnsure = isUnsure
        self.note = note
        self.sectionID = sectionID
    }

    /// Strict half-open `[startSeconds, endSeconds)` membership so the file's last frame is never uncovered.
    public func covers(timeSeconds: Double) -> Bool {
        guard timeSeconds.isFinite, timeSeconds >= 0 else { return false }
        let epsilon = 1e-9
        return timeSeconds >= startSeconds - epsilon && timeSeconds < endSeconds - epsilon
    }
}

public extension CompositeSource {
    /// How much `removedRanges` takes out between two native times.
    func removedSeconds(from start: Double, to end: Double) -> Double {
        removedRanges.reduce(0) { $0 + max(0, min(end, $1.endSeconds) - max(start, $1.startSeconds)) }
    }

    /// How long this source plays in the project, given its file's full length.
    func playedSeconds(ofDuration duration: Double) -> Double {
        guard !isStillImage, duration > 0 else { return max(0, duration) }
        var start = min(duration, max(0, trimStartSeconds ?? 0))
        var end = min(duration, trimEndSeconds ?? duration)
        if end <= start { (start, end) = (0, duration) }
        return end - start - removedSeconds(from: start, to: end)
    }
}

/// One media file (video, still image, or audio) participating in a `CompositeProject`.
public struct CompositeSource: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var path: String
    public var role: CompositeSourceRole
    public var label: String?
    /// Master timeline timestamp in seconds where this source's local time `0` starts.
    /// Positive offsets delay entry; negative offsets pre-roll the source before master `0`.
    public var offsetSeconds: Double
    /// Optional known duration of the source in seconds.
    public var durationSeconds: Double?
    public var isStillImage: Bool
    public var hasAudio: Bool
    /// When set, this source's audio duplicates the referenced source (for example `camera.mov`
    /// duplicating `voice.wav`) so Composite never plays both simultaneously.
    public var audioDuplicateOfSourceID: String?
    /// Linear gain trim (`>= 0`, `1.0` is unity).
    public var audioGain: Double
    public var audioMuted: Bool
    /// Optional explicit color input profile override (e.g. `.hlg`, `.pq`, `.display`).
    public var inputProfile: InputProfile?
    /// Optional path to a Stage 4 pointer-telemetry NDJSON sidecar associated with this source.
    public var pointerLogPath: String?
    /// Optional virtual sub-region cropped out of a single pre-composited recording file (Plan 81).
    public var region: CompositeSourceRegion?
    /// Optional source trim start in native seconds (e.g. leading silence trim from `Tidy` preset).
    public var trimStartSeconds: Double?
    /// Optional source trim end in native seconds (e.g. trailing silence trim from `Tidy` preset).
    public var trimEndSeconds: Double?
    /// Parts of the recording cut out of this project, in native seconds, in order and apart.
    /// The recording's own cuts in Video still apply.
    public var removedRanges: [CompositeRemovedRange]
    /// Optional embedded per-source audio cleanup edits (e.g. voice isolation / loudness from `Tidy` preset).
    public var audioEdits: AudioEdits?

    public init(
        id: String,
        path: String,
        role: CompositeSourceRole,
        label: String? = nil,
        offsetSeconds: Double = 0,
        durationSeconds: Double? = nil,
        isStillImage: Bool = false,
        hasAudio: Bool = false,
        audioDuplicateOfSourceID: String? = nil,
        audioGain: Double = 1.0,
        audioMuted: Bool = false,
        inputProfile: InputProfile? = nil,
        pointerLogPath: String? = nil,
        region: CompositeSourceRegion? = nil,
        trimStartSeconds: Double? = nil,
        trimEndSeconds: Double? = nil,
        removedRanges: [CompositeRemovedRange] = [],
        audioEdits: AudioEdits? = nil
    ) {
        self.id = id
        self.path = path
        self.role = role
        self.label = label
        self.offsetSeconds = offsetSeconds
        self.durationSeconds = durationSeconds
        self.isStillImage = isStillImage
        self.hasAudio = hasAudio
        self.audioDuplicateOfSourceID = audioDuplicateOfSourceID
        self.audioGain = audioGain
        self.audioMuted = audioMuted
        self.inputProfile = inputProfile
        self.pointerLogPath = pointerLogPath
        self.region = region
        self.trimStartSeconds = trimStartSeconds
        self.trimEndSeconds = trimEndSeconds
        self.removedRanges = removedRanges
        self.audioEdits = audioEdits
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case role
        case label
        case offsetSeconds
        case durationSeconds
        case isStillImage
        case hasAudio
        case audioDuplicateOfSourceID
        case audioGain
        case audioMuted
        case inputProfile
        case pointerLogPath
        case region
        case trimStartSeconds
        case trimEndSeconds
        case removedRanges
        case audioEdits
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.path = try container.decode(String.self, forKey: .path)
        self.role = try container.decode(CompositeSourceRole.self, forKey: .role)
        self.label = try container.decodeIfPresent(String.self, forKey: .label)
        self.offsetSeconds = try container.decodeIfPresent(Double.self, forKey: .offsetSeconds) ?? 0
        self.durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        self.isStillImage = try container.decodeIfPresent(Bool.self, forKey: .isStillImage) ?? false
        self.hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
        self.audioDuplicateOfSourceID = try container.decodeIfPresent(String.self, forKey: .audioDuplicateOfSourceID)
        self.audioGain = try container.decodeIfPresent(Double.self, forKey: .audioGain) ?? 1.0
        self.audioMuted = try container.decodeIfPresent(Bool.self, forKey: .audioMuted) ?? false
        self.inputProfile = try container.decodeIfPresent(InputProfile.self, forKey: .inputProfile)
        self.pointerLogPath = try container.decodeIfPresent(String.self, forKey: .pointerLogPath)
        self.region = try container.decodeIfPresent(CompositeSourceRegion.self, forKey: .region)
        self.trimStartSeconds = try container.decodeIfPresent(Double.self, forKey: .trimStartSeconds)
        self.trimEndSeconds = try container.decodeIfPresent(Double.self, forKey: .trimEndSeconds)
        self.removedRanges = try container.decodeIfPresent([CompositeRemovedRange].self, forKey: .removedRanges) ?? []
        self.audioEdits = try container.decodeIfPresent(AudioEdits.self, forKey: .audioEdits)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encode(role, forKey: .role)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encode(offsetSeconds, forKey: .offsetSeconds)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encode(isStillImage, forKey: .isStillImage)
        try container.encode(hasAudio, forKey: .hasAudio)
        try container.encodeIfPresent(audioDuplicateOfSourceID, forKey: .audioDuplicateOfSourceID)
        try container.encode(audioGain, forKey: .audioGain)
        try container.encode(audioMuted, forKey: .audioMuted)
        try container.encodeIfPresent(inputProfile, forKey: .inputProfile)
        try container.encodeIfPresent(pointerLogPath, forKey: .pointerLogPath)
        try container.encodeIfPresent(region, forKey: .region)
        try container.encodeIfPresent(trimStartSeconds, forKey: .trimStartSeconds)
        try container.encodeIfPresent(trimEndSeconds, forKey: .trimEndSeconds)
        if !removedRanges.isEmpty { try container.encode(removedRanges, forKey: .removedRanges) }
        try container.encodeIfPresent(audioEdits, forKey: .audioEdits)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(path)
        hasher.combine(role)
        hasher.combine(label)
        hasher.combine(offsetSeconds)
        hasher.combine(durationSeconds)
        hasher.combine(isStillImage)
        hasher.combine(hasAudio)
        hasher.combine(audioDuplicateOfSourceID)
        hasher.combine(audioGain)
        hasher.combine(audioMuted)
        hasher.combine(inputProfile)
        hasher.combine(pointerLogPath)
        hasher.combine(region)
        hasher.combine(trimStartSeconds)
        hasher.combine(trimEndSeconds)
        hasher.combine(removedRanges)
        if let audioEdits {
            hasher.combine(true)
            hasher.combine(audioEdits.muted)
            hasher.combine(audioEdits.removed)
            hasher.combine(audioEdits.leftMuted)
            hasher.combine(audioEdits.rightMuted)
            hasher.combine(audioEdits.normalizeLoudness)
            hasher.combine(audioEdits.gainDB)
            hasher.combine(audioEdits.bassDB)
            hasher.combine(audioEdits.midDB)
            hasher.combine(audioEdits.trebleDB)
            hasher.combine(audioEdits.noiseReduction)
            hasher.combine(audioEdits.voiceMode)
            hasher.combine(audioEdits.lowMidDB)
            hasher.combine(audioEdits.highMidDB)
            hasher.combine(audioEdits.highPassHz)
            hasher.combine(audioEdits.loudnessTarget)
            hasher.combine(audioEdits.leftEQ?.bassDB)
            hasher.combine(audioEdits.leftEQ?.lowMidDB)
            hasher.combine(audioEdits.leftEQ?.midDB)
            hasher.combine(audioEdits.leftEQ?.highMidDB)
            hasher.combine(audioEdits.leftEQ?.trebleDB)
            hasher.combine(audioEdits.rightEQ?.bassDB)
            hasher.combine(audioEdits.rightEQ?.lowMidDB)
            hasher.combine(audioEdits.rightEQ?.midDB)
            hasher.combine(audioEdits.rightEQ?.highMidDB)
            hasher.combine(audioEdits.rightEQ?.trebleDB)
        } else {
            hasher.combine(false)
        }
    }

    /// Resolves `path` into a standardized file `URL`, interpreting relative paths against `baseDirectory` when provided.
    public func resolvedURL(relativeTo baseDirectory: URL? = nil) -> URL {
        Self.resolveFilePath(path, relativeTo: baseDirectory)
    }

    /// Resolves `pointerLogPath` into a standardized file `URL` when present.
    public func resolvedPointerLogURL(relativeTo baseDirectory: URL? = nil) -> URL? {
        guard let pointerLogPath,
              !pointerLogPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return Self.resolveFilePath(pointerLogPath, relativeTo: baseDirectory)
    }

    public static func resolveFilePath(_ rawPath: String, relativeTo baseDirectory: URL? = nil) -> URL {
        if rawPath.hasPrefix("/") {
            return URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        if let baseDirectory {
            return baseDirectory.appendingPathComponent(rawPath).standardizedFileURL
        }
        return URL(fileURLWithPath: rawPath).standardizedFileURL
    }
}

/// Background styling for a Composite title card scene.
public enum CompositeTitleCardBackground: Codable, Equatable, Hashable, Sendable {
    case solid(hex: String)
    case gradient(topHex: String, bottomHex: String)
    case image(path: String)
    case blurredSource(sourceID: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case hex
        case topHex
        case bottomHex
        case path
        case sourceID
    }

    private enum Kind: String, Codable {
        case solid
        case gradient
        case image
        case blurredSource = "blurred-source"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .solid:
            self = .solid(hex: try container.decode(String.self, forKey: .hex))
        case .gradient:
            self = .gradient(
                topHex: try container.decode(String.self, forKey: .topHex),
                bottomHex: try container.decode(String.self, forKey: .bottomHex)
            )
        case .image:
            self = .image(path: try container.decode(String.self, forKey: .path))
        case .blurredSource:
            self = .blurredSource(sourceID: try container.decode(String.self, forKey: .sourceID))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .solid(hex):
            try container.encode(Kind.solid, forKey: .kind)
            try container.encode(hex, forKey: .hex)
        case let .gradient(topHex, bottomHex):
            try container.encode(Kind.gradient, forKey: .kind)
            try container.encode(topHex, forKey: .topHex)
            try container.encode(bottomHex, forKey: .bottomHex)
        case let .image(path):
            try container.encode(Kind.image, forKey: .kind)
            try container.encode(path, forKey: .path)
        case let .blurredSource(sourceID):
            try container.encode(Kind.blurredSource, forKey: .kind)
            try container.encode(sourceID, forKey: .sourceID)
        }
    }
}

/// Templated title card fields rendered into a `"title-card"` scene, reusing `TextPreset` / `TextOverlay` styling and `TextTokens`.
public struct CompositeTitleCard: Codable, Equatable, Hashable, Sendable {
    public var title: String
    public var subtitle: String?
    public var speaker: String?
    public var date: String?
    public var background: CompositeTitleCardBackground
    /// Optional `TextPreset.rawValue` (for example `"opening-title"`, `"editorial-title"`, `"chapter-title"`).
    public var presetID: String?
    /// Optional font override (PostScript or family name).
    public var fontName: String?
    /// Optional primary text color hex override (defaults to `"#FFFFFF"`).
    public var textColorHex: String?
    /// Optional secondary/subtitle text color hex override.
    public var accentColorHex: String?
    public var alignment: TextOverlay.Alignment

    public init(
        title: String,
        subtitle: String? = nil,
        speaker: String? = nil,
        date: String? = nil,
        background: CompositeTitleCardBackground = .solid(hex: "#111318"),
        presetID: String? = TextPreset.openingTitle.rawValue,
        fontName: String? = nil,
        textColorHex: String? = nil,
        accentColorHex: String? = nil,
        alignment: TextOverlay.Alignment = .center
    ) {
        self.title = title
        self.subtitle = subtitle
        self.speaker = speaker
        self.date = date
        self.background = background
        self.presetID = presetID
        self.fontName = fontName
        self.textColorHex = textColorHex
        self.accentColorHex = accentColorHex
        self.alignment = alignment
    }

    /// Resolves `presetID` to a `TextPreset` when recognized.
    public func resolvedPreset() -> TextPreset? {
        presetID.flatMap(TextPreset.init(rawValue:))
    }
}

/// Transition applied when entering a `CompositeScene`.
public enum CompositeTransition: Codable, Equatable, Hashable, Sendable {
    case cut
    case crossfade(durationSeconds: Double)

    /// Transition duration in seconds (`0` for `.cut`).
    public var durationSeconds: Double {
        switch self {
        case .cut:
            return 0
        case let .crossfade(durationSeconds):
            return durationSeconds
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case durationSeconds
    }

    private enum Kind: String, Codable {
        case cut
        case crossfade
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .cut:
            self = .cut
        case .crossfade:
            let duration = try container.decode(Double.self, forKey: .durationSeconds)
            guard duration.isFinite, duration >= 0 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .durationSeconds,
                    in: container,
                    debugDescription: "CompositeTransition crossfade durationSeconds must be finite and non-negative."
                )
            }
            self = .crossfade(durationSeconds: duration)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .cut:
            try container.encode(Kind.cut, forKey: .kind)
        case let .crossfade(durationSeconds):
            try container.encode(Kind.crossfade, forKey: .kind)
            try container.encode(durationSeconds, forKey: .durationSeconds)
        }
    }
}

/// One scene segment on the Composite master timeline: one layout, one source assignment,
/// an optional focus crop region, an optional title card, and an incoming transition.
public struct CompositeScene: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String?
    public var startSeconds: Double
    /// Explicit scene duration in seconds, or `nil` to run until the next scene or end of composition.
    public var durationSeconds: Double?
    public var layoutID: String
    public var focusSourceID: String?
    public var secondarySourceID: String?
    /// Optional per-scene camera source override (especially useful across single-recording stretches).
    public var cameraSourceID: String?
    /// Optional normalized top-left crop region within the focus source (Plan 80 line 96/177).
    public var focusRegion: CompositeRect?
    /// Optional per-scene customized layout overriding `layoutID`.
    public var customLayout: CompositeLayout?
    /// Optional title card rendered when `layoutID == "title-card"` or the layout contains a `.card` slot.
    public var titleCard: CompositeTitleCard?
    public var transitionIn: CompositeTransition

    public init(
        id: String,
        name: String? = nil,
        startSeconds: Double,
        durationSeconds: Double? = nil,
        layoutID: String = "presenter",
        focusSourceID: String? = nil,
        secondarySourceID: String? = nil,
        cameraSourceID: String? = nil,
        focusRegion: CompositeRect? = nil,
        customLayout: CompositeLayout? = nil,
        titleCard: CompositeTitleCard? = nil,
        transitionIn: CompositeTransition = .cut
    ) {
        self.id = id
        self.name = name
        self.startSeconds = startSeconds
        self.durationSeconds = durationSeconds
        self.layoutID = layoutID
        self.focusSourceID = focusSourceID
        self.secondarySourceID = secondarySourceID
        self.cameraSourceID = cameraSourceID
        self.focusRegion = focusRegion
        self.customLayout = customLayout
        self.titleCard = titleCard
        self.transitionIn = transitionIn
    }
}

/// Project-wide audio mixing, ducking, fade, and limiter settings for Composite.
public struct CompositeAudioSettings: Codable, Equatable, Hashable, Sendable {
    public var primaryVoiceSourceID: String?
    public var sourceLevels: [String: Double]
    public var sourceMuted: [String: Bool]
    /// Music attenuation in decibels beneath the primary voice (`<= 0`, default `-12.0`).
    public var musicDuckDB: Double
    public var fadeInSeconds: Double
    public var fadeOutSeconds: Double
    /// Master true-peak limiter ceiling in dBTP (defaults to `AudioTruePeak.defaultCeilingDB`).
    public var ceilingDB: Double

    public init(
        primaryVoiceSourceID: String? = nil,
        sourceLevels: [String: Double] = [:],
        sourceMuted: [String: Bool] = [:],
        musicDuckDB: Double = -12.0,
        fadeInSeconds: Double = 0.0,
        fadeOutSeconds: Double = 0.0,
        ceilingDB: Double = AudioTruePeak.defaultCeilingDB
    ) {
        self.primaryVoiceSourceID = primaryVoiceSourceID
        self.sourceLevels = sourceLevels
        self.sourceMuted = sourceMuted
        self.musicDuckDB = musicDuckDB
        self.fadeInSeconds = fadeInSeconds
        self.fadeOutSeconds = fadeOutSeconds
        self.ceilingDB = ceilingDB
    }
}

/// Canvas, frame rate, container/codec delivery, end-of-source, and preview settings for Composite.
public struct CompositeOutputSettings: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var frameRate: FrameRate
    public var container: MediaFormats.VideoContainer
    public var codec: MediaFormats.VideoCodec
    public var dynamicRange: DynamicRange
    public var videoBitrate: Int
    public var audioCodec: CompositionDeliverySettings.AudioCodec
    public var audioBitrate: Int
    public var endPolicy: SourceEndPolicy
    public var halfScalePreview: Bool

    public init(
        width: Int = 1920,
        height: Int = 1080,
        frameRate: FrameRate = .rate30,
        container: MediaFormats.VideoContainer = .mp4,
        codec: MediaFormats.VideoCodec = .h264,
        dynamicRange: DynamicRange = .sdr,
        videoBitrate: Int = 8_000_000,
        audioCodec: CompositionDeliverySettings.AudioCodec = .aac,
        audioBitrate: Int = 192_000,
        endPolicy: SourceEndPolicy = .holdLastFrame,
        halfScalePreview: Bool = false
    ) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.container = container
        self.codec = codec
        self.dynamicRange = dynamicRange
        self.videoBitrate = videoBitrate
        self.audioCodec = audioCodec
        self.audioBitrate = audioBitrate
        self.endPolicy = endPolicy
        self.halfScalePreview = halfScalePreview
    }

    public var canvasSize: CGSize {
        CGSize(width: width, height: height)
    }

    public var deliverySettings: CompositionDeliverySettings {
        CompositionDeliverySettings(
            container: container,
            codec: codec,
            dynamicRange: dynamicRange,
            videoBitrate: videoBitrate,
            audioCodec: audioCodec,
            audioBitrate: audioBitrate
        )
    }
}

/// A marked moment on the Composite master timeline (for example from a live Capture Mark cue).
public struct CompositeMark: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var timeSeconds: Double
    public var label: String?

    public init(id: String, timeSeconds: Double, label: String? = nil) {
        self.id = id
        self.timeSeconds = timeSeconds
        self.label = label
    }
}

/// A redo-from-here marker on the Composite master timeline (Plan 82).
public struct CompositeRedoMarker: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var timeSeconds: Double

    public init(id: String, timeSeconds: Double) {
        self.id = id
        self.timeSeconds = timeSeconds
    }
}

/// Saved multi-source Composite project document shared by Capture, Composite, Stream, and CLI.
public struct CompositeProject: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let currentVersion = 1
    public static let supportedVersions = 1...currentVersion

    public var version: Int
    public var id: String
    public var name: String
    public var sources: [CompositeSource]
    public var customLayouts: [CompositeLayout]
    public var scenes: [CompositeScene]
    public var audio: CompositeAudioSettings
    public var output: CompositeOutputSettings
    public var marks: [CompositeMark]
    public var redoMarkers: [CompositeRedoMarker]
    /// Optional Capture take directory path when imported from a Record session.
    public var sourceSessionDirectory: String?
    /// Ignored regions marked inside single-recording sources (other participants, UI chrome, labels).
    public var ignoreRegions: [CompositeIgnoreRegion]
    /// When `true`, everything outside confirmed regions and inside ignored regions is solidly covered.
    public var hideIgnoredRegions: Bool
    /// Time ranges that region detection checked for each recording.
    public var checkedRanges: [CompositeRecordingCheckedRanges]?
    /// Saved per-stretch privacy states for single-recording sources.
    public var regionStretches: [CompositeRegionStretchState]
    /// Timed teaching annotations (Highlight, Arrow, Step) anchored to a source or the canvas (Plan 154).
    public var annotations: [CompositeAnnotation]
    /// What the improved draft changed, so each change can be turned off later.
    public var appliedDraft: AppliedDraft?

    public init(
        version: Int = CompositeProject.currentVersion,
        id: String = UUID().uuidString,
        name: String = "Untitled Composite",
        sources: [CompositeSource] = [],
        customLayouts: [CompositeLayout] = [],
        scenes: [CompositeScene] = [],
        audio: CompositeAudioSettings = CompositeAudioSettings(),
        output: CompositeOutputSettings = CompositeOutputSettings(),
        marks: [CompositeMark] = [],
        redoMarkers: [CompositeRedoMarker] = [],
        sourceSessionDirectory: String? = nil,
        ignoreRegions: [CompositeIgnoreRegion] = [],
        hideIgnoredRegions: Bool = false,
        checkedRanges: [CompositeRecordingCheckedRanges]? = nil,
        regionStretches: [CompositeRegionStretchState] = [],
        annotations: [CompositeAnnotation] = [],
        appliedDraft: AppliedDraft? = nil
    ) {
        self.version = version
        self.id = id
        self.name = name
        self.sources = sources
        self.customLayouts = customLayouts
        self.scenes = scenes
        self.audio = audio
        self.output = output
        self.marks = marks
        self.redoMarkers = redoMarkers
        self.sourceSessionDirectory = sourceSessionDirectory
        self.ignoreRegions = ignoreRegions
        self.hideIgnoredRegions = hideIgnoredRegions
        self.checkedRanges = checkedRanges
        self.regionStretches = regionStretches
        self.annotations = annotations
        self.appliedDraft = appliedDraft
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case id
        case name
        case sources
        case customLayouts
        case scenes
        case audio
        case output
        case marks
        case redoMarkers
        case sourceSessionDirectory
        case ignoreRegions
        case hideIgnoredRegions
        case checkedRanges
        case regionStretches
        case annotations
        case appliedDraft
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.sources = try container.decodeIfPresent([CompositeSource].self, forKey: .sources) ?? []
        self.customLayouts = try container.decodeIfPresent([CompositeLayout].self, forKey: .customLayouts) ?? []
        self.scenes = try container.decodeIfPresent([CompositeScene].self, forKey: .scenes) ?? []
        self.audio = try container.decodeIfPresent(CompositeAudioSettings.self, forKey: .audio) ?? CompositeAudioSettings()
        self.output = try container.decodeIfPresent(CompositeOutputSettings.self, forKey: .output) ?? CompositeOutputSettings()
        self.marks = try container.decodeIfPresent([CompositeMark].self, forKey: .marks) ?? []
        self.redoMarkers = try container.decodeIfPresent([CompositeRedoMarker].self, forKey: .redoMarkers) ?? []
        self.sourceSessionDirectory = try container.decodeIfPresent(String.self, forKey: .sourceSessionDirectory)
        self.ignoreRegions = try container.decodeIfPresent([CompositeIgnoreRegion].self, forKey: .ignoreRegions) ?? []
        self.hideIgnoredRegions = try container.decodeIfPresent(Bool.self, forKey: .hideIgnoredRegions) ?? false
        self.checkedRanges = try container.decodeIfPresent([CompositeRecordingCheckedRanges].self, forKey: .checkedRanges)
        self.regionStretches = try container.decodeIfPresent([CompositeRegionStretchState].self, forKey: .regionStretches) ?? []
        self.annotations = try container.decodeIfPresent([CompositeAnnotation].self, forKey: .annotations) ?? []
        self.appliedDraft = try container.decodeIfPresent(AppliedDraft.self, forKey: .appliedDraft)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(sources, forKey: .sources)
        try container.encode(customLayouts, forKey: .customLayouts)
        try container.encode(scenes, forKey: .scenes)
        try container.encode(audio, forKey: .audio)
        try container.encode(output, forKey: .output)
        try container.encode(marks, forKey: .marks)
        try container.encode(redoMarkers, forKey: .redoMarkers)
        try container.encodeIfPresent(sourceSessionDirectory, forKey: .sourceSessionDirectory)
        if !ignoreRegions.isEmpty {
            try container.encode(ignoreRegions, forKey: .ignoreRegions)
        }
        if hideIgnoredRegions {
            try container.encode(true, forKey: .hideIgnoredRegions)
        }
        try container.encodeIfPresent(checkedRanges, forKey: .checkedRanges)
        if !regionStretches.isEmpty {
            try container.encode(regionStretches, forKey: .regionStretches)
        }
        if !annotations.isEmpty {
            try container.encode(annotations, forKey: .annotations)
        }
        try container.encodeIfPresent(appliedDraft, forKey: .appliedDraft)
    }

    // MARK: - Lookup Helpers

    /// Looks up a layout by identifier, searching project `customLayouts` before `CompositeLayout.builtIn`.
    public func layout(forID id: String) -> CompositeLayout? {
        if let custom = customLayouts.first(where: { $0.id == id }) {
            return custom
        }
        return CompositeLayout.builtIn(id: id)
    }

    /// Looks up a layout by shortcut number (`1...9`), checking `customLayouts` before `CompositeLayout.builtIn`.
    public func layout(forNumber number: Int) -> CompositeLayout? {
        if let custom = customLayouts.first(where: { $0.number == number }) {
            return custom
        }
        return CompositeLayout.builtIn.first { $0.number == number }
    }

    /// Looks up a source by identifier.
    public func source(forID id: String) -> CompositeSource? {
        sources.first { $0.id == id }
    }

    /// Returns the active scene covering `timeSeconds`, or `nil` when `scenes` is empty or `timeSeconds` is invalid.
    public func scene(at timeSeconds: Double) -> CompositeScene? {
        guard timeSeconds.isFinite, timeSeconds >= 0, !scenes.isEmpty else { return nil }
        let ordered = scenes.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startSeconds != rhs.element.startSeconds {
                    return lhs.element.startSeconds < rhs.element.startSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var active: CompositeScene?
        for index in ordered.indices {
            let candidate = ordered[index]
            guard candidate.startSeconds <= timeSeconds else { break }
            let nextStart = index + 1 < ordered.count ? ordered[index + 1].startSeconds : Double.infinity
            let explicitEnd = candidate.durationSeconds.map { candidate.startSeconds + $0 } ?? Double.infinity
            let effectiveEnd = min(nextStart, explicitEnd)
            if timeSeconds < effectiveEnd || (index == ordered.count - 1 && candidate.durationSeconds == nil) {
                active = candidate
            } else {
                active = nil
            }
        }
        return active
    }

    // MARK: - Validation

    /// Validates project schema version, identifiers, source references, layouts, scenes, audio, and output settings.
    public func validate() throws {
        guard Self.supportedVersions.contains(version) else {
            throw CompositeProjectError.unsupportedVersion(found: version, supported: Self.supportedVersions)
        }
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CompositeProjectError.validationFailed("Project id must not be empty.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CompositeProjectError.validationFailed("Project name must not be empty.")
        }

        var sourceIDs: Set<String> = []
        for source in sources {
            guard !source.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeSource id must not be empty.")
            }
            guard sourceIDs.insert(source.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeSource id '\(source.id)'.")
            }
            guard !source.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("Source '\(source.id)' path must not be empty.")
            }
            guard source.offsetSeconds.isFinite else {
                throw CompositeProjectError.validationFailed("Source '\(source.id)' offsetSeconds must be finite.")
            }
            if let duration = source.durationSeconds {
                guard duration.isFinite, duration >= 0 else {
                    throw CompositeProjectError.validationFailed("Source '\(source.id)' durationSeconds must be finite and non-negative.")
                }
            }
            guard source.audioGain.isFinite, source.audioGain >= 0 else {
                throw CompositeProjectError.validationFailed("Source '\(source.id)' audioGain must be finite and non-negative.")
            }
            if let region = source.region {
                guard Self.isValidNormalizedRect(region.rect) else {
                    throw CompositeProjectError.validationFailed(
                        "Source '\(source.id)' region rect must be a non-empty normalised rectangle within 0...1."
                    )
                }
                if let start = region.startSeconds {
                    guard start.isFinite, start >= 0 else {
                        throw CompositeProjectError.validationFailed(
                            "Source '\(source.id)' region startSeconds must be finite and non-negative."
                        )
                    }
                }
                if let end = region.endSeconds {
                    guard end.isFinite, end > 0 else {
                        throw CompositeProjectError.validationFailed(
                            "Source '\(source.id)' region endSeconds must be finite and positive."
                        )
                    }
                }
                if let start = region.startSeconds, let end = region.endSeconds {
                    guard start < end else {
                        throw CompositeProjectError.validationFailed(
                            "Source '\(source.id)' region startSeconds (\(start)) must be less than endSeconds (\(end))."
                        )
                    }
                }
                if let confidence = region.confidence {
                    guard confidence.isFinite, (0.0...1.0).contains(confidence) else {
                        throw CompositeProjectError.validationFailed(
                            "Source '\(source.id)' region confidence must be finite and within 0...1."
                        )
                    }
                }
            }
            if let trimStart = source.trimStartSeconds {
                guard trimStart.isFinite, trimStart >= 0 else {
                    throw CompositeProjectError.validationFailed(
                        "Source '\(source.id)' trimStartSeconds must be finite and non-negative."
                    )
                }
            }
            if let trimEnd = source.trimEndSeconds {
                guard trimEnd.isFinite, trimEnd > 0 else {
                    throw CompositeProjectError.validationFailed(
                        "Source '\(source.id)' trimEndSeconds must be finite and positive."
                    )
                }
            }
            var removedUpTo = 0.0
            for removed in source.removedRanges {
                guard removed.startSeconds.isFinite, removed.endSeconds.isFinite,
                      removed.startSeconds >= removedUpTo, removed.endSeconds > removed.startSeconds else {
                    throw CompositeProjectError.validationFailed(
                        "Source '\(source.id)' removedRanges must be in order, apart and start before they end."
                    )
                }
                removedUpTo = removed.endSeconds
            }
            if let trimStart = source.trimStartSeconds, let trimEnd = source.trimEndSeconds {
                guard trimStart < trimEnd else {
                    throw CompositeProjectError.validationFailed(
                        "Source '\(source.id)' trimStartSeconds (\(trimStart)) must be less than trimEndSeconds (\(trimEnd))."
                    )
                }
            }
            if let audioEdits = source.audioEdits, !audioEdits.isValid {
                throw CompositeProjectError.validationFailed(
                    "Source '\(source.id)' audioEdits contains out-of-range settings."
                )
            }
        }

        for source in sources {
            if let duplicateID = source.audioDuplicateOfSourceID {
                guard duplicateID != source.id else {
                    throw CompositeProjectError.validationFailed("Source '\(source.id)' cannot mark itself as an audio duplicate.")
                }
                guard sourceIDs.contains(duplicateID) else {
                    throw CompositeProjectError.validationFailed(
                        "Source '\(source.id)' references missing audioDuplicateOfSourceID '\(duplicateID)'."
                    )
                }
            }
        }

        var customLayoutIDs: Set<String> = []
        for customLayout in customLayouts {
            do {
                try customLayout.validate()
            } catch {
                throw CompositeProjectError.validationFailed(error.localizedDescription)
            }
            guard customLayoutIDs.insert(customLayout.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate custom layout id '\(customLayout.id)'.")
            }
        }

        var sceneIDs: Set<String> = []
        var previousStart: Double?
        for scene in scenes {
            guard !scene.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeScene id must not be empty.")
            }
            guard sceneIDs.insert(scene.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeScene id '\(scene.id)'.")
            }
            guard scene.startSeconds.isFinite, scene.startSeconds >= 0 else {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' startSeconds must be finite and non-negative."
                )
            }
            if let previousStart, scene.startSeconds < previousStart {
                throw CompositeProjectError.validationFailed(
                    "Scenes must be ordered by non-decreasing startSeconds ('\(scene.id)' starts at \(scene.startSeconds) < \(previousStart))."
                )
            }
            previousStart = scene.startSeconds

            if let duration = scene.durationSeconds {
                guard duration.isFinite, duration > 0 else {
                    throw CompositeProjectError.validationFailed(
                        "Scene '\(scene.id)' durationSeconds must be finite and positive."
                    )
                }
            }
            if let custom = scene.customLayout {
                do {
                    try custom.validate()
                } catch {
                    throw CompositeProjectError.validationFailed(
                        "Scene '\(scene.id)' customLayout is invalid: \(error.localizedDescription)"
                    )
                }
            } else if layout(forID: scene.layoutID) == nil {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' references unknown layoutID '\(scene.layoutID)'."
                )
            }
            if let focusID = scene.focusSourceID, !sourceIDs.contains(focusID) {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' references unknown focusSourceID '\(focusID)'."
                )
            }
            if let secondaryID = scene.secondarySourceID, !sourceIDs.contains(secondaryID) {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' references unknown secondarySourceID '\(secondaryID)'."
                )
            }
            if let cameraID = scene.cameraSourceID, !sourceIDs.contains(cameraID) {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' references unknown cameraSourceID '\(cameraID)'."
                )
            }
            if let region = scene.focusRegion {
                guard region.x.isFinite, region.y.isFinite,
                      region.width.isFinite, region.height.isFinite,
                      region.x >= 0, region.y >= 0,
                      region.width > 0, region.height > 0,
                      region.x + region.width <= 1.0 + 1e-9,
                      region.y + region.height <= 1.0 + 1e-9 else {
                    throw CompositeProjectError.validationFailed(
                        "Scene '\(scene.id)' focusRegion must be a non-empty normalised rectangle within 0...1."
                    )
                }
            }
            if case let .crossfade(duration) = scene.transitionIn {
                guard duration.isFinite, duration >= 0 else {
                    throw CompositeProjectError.validationFailed(
                        "Scene '\(scene.id)' crossfade duration must be finite and non-negative."
                    )
                }
            }
            if let card = scene.titleCard,
               case let .blurredSource(blurredID) = card.background,
               !sourceIDs.contains(blurredID) {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' titleCard references unknown blurredSource '\(blurredID)'."
                )
            }
        }

        // Audio settings
        if let primaryID = audio.primaryVoiceSourceID, !sourceIDs.contains(primaryID) {
            throw CompositeProjectError.validationFailed(
                "Audio primaryVoiceSourceID '\(primaryID)' does not match any project source."
            )
        }
        guard audio.musicDuckDB.isFinite, audio.musicDuckDB <= 0 else {
            throw CompositeProjectError.validationFailed("Audio musicDuckDB must be finite and <= 0.")
        }
        guard audio.fadeInSeconds.isFinite, audio.fadeInSeconds >= 0 else {
            throw CompositeProjectError.validationFailed("Audio fadeInSeconds must be finite and non-negative.")
        }
        guard audio.fadeOutSeconds.isFinite, audio.fadeOutSeconds >= 0 else {
            throw CompositeProjectError.validationFailed("Audio fadeOutSeconds must be finite and non-negative.")
        }
        guard audio.ceilingDB.isFinite, audio.ceilingDB <= 0 else {
            throw CompositeProjectError.validationFailed("Audio ceilingDB must be finite and <= 0.")
        }
        for (sourceID, level) in audio.sourceLevels {
            guard level.isFinite, level >= 0 else {
                throw CompositeProjectError.validationFailed(
                    "Audio source level for '\(sourceID)' must be finite and non-negative."
                )
            }
        }

        // Output settings
        guard output.width >= 2, output.height >= 2,
              output.width.isMultiple(of: 2), output.height.isMultiple(of: 2) else {
            throw CompositeProjectError.validationFailed(
                "Output canvas dimensions (\(output.width)×\(output.height)) must be positive even integers."
            )
        }
        guard output.container == .mp4 || output.container == .mov else {
            throw CompositeProjectError.validationFailed("Composite output container must be mp4 or mov.")
        }
        guard output.codec.supports(output.container) else {
            throw CompositeProjectError.validationFailed(
                "Output codec '\(output.codec.rawValue)' is not supported in container '\(output.container.rawValue)'."
            )
        }
        guard output.dynamicRange == .sdr || output.codec.isTenBit else {
            throw CompositeProjectError.validationFailed("HLG Composite output requires HEVC 10-bit or ProRes.")
        }
        guard output.audioCodec != .pcm24 || output.container == .mov else {
            throw CompositeProjectError.validationFailed("24-bit PCM audio requires the mov container.")
        }
        guard output.videoBitrate > 0, output.audioBitrate > 0 else {
            throw CompositeProjectError.validationFailed("Output videoBitrate and audioBitrate must be positive.")
        }

        // Marks & Redo markers
        var markIDs: Set<String> = []
        for mark in marks {
            guard !mark.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeMark id must not be empty.")
            }
            guard markIDs.insert(mark.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeMark id '\(mark.id)'.")
            }
            guard mark.timeSeconds.isFinite, mark.timeSeconds >= 0 else {
                throw CompositeProjectError.validationFailed("CompositeMark '\(mark.id)' timeSeconds must be finite and non-negative.")
            }
        }

        var redoIDs: Set<String> = []
        for redo in redoMarkers {
            guard !redo.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeRedoMarker id must not be empty.")
            }
            guard redoIDs.insert(redo.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeRedoMarker id '\(redo.id)'.")
            }
            guard redo.timeSeconds.isFinite, redo.timeSeconds >= 0 else {
                throw CompositeProjectError.validationFailed("CompositeRedoMarker '\(redo.id)' timeSeconds must be finite and non-negative.")
            }
        }

        // Ignore regions
        var ignoreIDs: Set<String> = []
        for ignore in ignoreRegions {
            guard !ignore.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeIgnoreRegion id must not be empty.")
            }
            guard ignoreIDs.insert(ignore.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeIgnoreRegion id '\(ignore.id)'.")
            }
            guard !ignore.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeIgnoreRegion '\(ignore.id)' sourcePath must not be empty.")
            }
            guard Self.isValidNormalizedRect(ignore.rect) else {
                throw CompositeProjectError.validationFailed(
                    "CompositeIgnoreRegion '\(ignore.id)' rect must be a non-empty normalised rectangle within 0...1."
                )
            }
            if let start = ignore.startSeconds {
                guard start.isFinite, start >= 0 else {
                    throw CompositeProjectError.validationFailed(
                        "CompositeIgnoreRegion '\(ignore.id)' startSeconds must be finite and non-negative."
                    )
                }
            }
            if let end = ignore.endSeconds {
                guard end.isFinite, end > 0 else {
                    throw CompositeProjectError.validationFailed(
                        "CompositeIgnoreRegion '\(ignore.id)' endSeconds must be finite and positive."
                    )
                }
            }
            if let start = ignore.startSeconds, let end = ignore.endSeconds {
                guard start < end else {
                    throw CompositeProjectError.validationFailed(
                        "CompositeIgnoreRegion '\(ignore.id)' startSeconds (\(start)) must be less than endSeconds (\(end))."
                    )
                }
            }
        }

        if let checkedRanges {
            for entry in checkedRanges {
                guard !entry.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CompositeProjectError.validationFailed(
                        "CompositeRecordingCheckedRanges sourcePath must not be empty."
                    )
                }
                for range in entry.ranges {
                    guard range.startSeconds.isFinite, range.startSeconds >= 0,
                          range.endSeconds.isFinite, range.endSeconds >= range.startSeconds else {
                        throw CompositeProjectError.validationFailed(
                            "CompositeCheckedTimeRange must have finite startSeconds >= 0 and endSeconds >= startSeconds."
                        )
                    }
                }
            }
        }

        for stretch in regionStretches {
            guard !stretch.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed(
                    "CompositeRegionStretchState sourcePath must not be empty."
                )
            }
            guard stretch.startSeconds.isFinite, stretch.startSeconds >= 0,
                  stretch.endSeconds.isFinite, stretch.endSeconds > stretch.startSeconds else {
                throw CompositeProjectError.validationFailed(
                    "CompositeRegionStretchState must have finite startSeconds >= 0 and endSeconds > startSeconds."
                )
            }
        }
        // Timed teaching annotations
        try Self.validateAnnotations(annotations, validSourceIDs: sourceIDs)
    }

    package static func isValidNormalizedRect(_ rect: CompositeRect) -> Bool {
        rect.x.isFinite && rect.y.isFinite &&
            rect.width.isFinite && rect.height.isFinite &&
            rect.x >= 0 && rect.y >= 0 &&
            rect.width > 0 && rect.height > 0 &&
            rect.x + rect.width <= 1.0 + 1e-9 &&
            rect.y + rect.height <= 1.0 + 1e-9
    }

    // MARK: - Persistence (Atomic JSON)

    public func encodeJSON() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func decodeJSON(_ data: Data) throws -> CompositeProject {
        guard !data.isEmpty else {
            throw CompositeProjectError.validationFailed("Composite project JSON is empty.")
        }
        let decoder = JSONDecoder()
        let project: CompositeProject
        do {
            project = try decoder.decode(CompositeProject.self, from: data)
        } catch let error as CompositeProjectError {
            throw error
        } catch {
            throw CompositeProjectError.validationFailed("Could not decode Composite project: \(error.localizedDescription)")
        }
        try project.validate()
        return project
    }

    public static func load(from url: URL) throws -> CompositeProject {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CompositeProjectError.ioFailed("Could not read '\(url.path)': \(error.localizedDescription)")
        }
        return try decodeJSON(data)
    }

    /// Validates and atomically persists this project as pretty-printed JSON to `url`.
    public func save(to url: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw CompositeProjectError.ioFailed("Cannot overwrite directory at '\(url.path)'.")
        }
        let data = try encodeJSON()
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let tempURL = directory.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
            do {
                try data.write(to: tempURL, options: .withoutOverwriting)
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        } catch {
            throw CompositeProjectError.ioFailed("Could not write '\(url.path)': \(error.localizedDescription)")
        }
    }

    // MARK: - Pure Deterministic Mutation Helpers

    /// Returns a copy with `source` added (or replacing an existing source with the same `id`).
    public func addingSource(_ source: CompositeSource) -> CompositeProject {
        var copy = self
        if let idx = copy.sources.firstIndex(where: { $0.id == source.id }) {
            copy.sources[idx] = source
        } else {
            copy.sources.append(source)
        }
        return copy
    }

    /// Returns a copy with source `id` removed and all references in scenes, audio settings, and duplicates cleaned up.
    /// Removing any regional source also resets overlapping stretch states back to `.notChecked`.
    public func removingSource(id: String, baseDirectory: URL? = nil) -> CompositeProject {
        var copy = self
        let removedSource = copy.sources.first(where: { $0.id == id })
        copy.sources.removeAll { $0.id == id }
        for index in copy.sources.indices {
            if copy.sources[index].audioDuplicateOfSourceID == id {
                copy.sources[index].audioDuplicateOfSourceID = nil
            }
        }
        for index in copy.scenes.indices {
            if copy.scenes[index].focusSourceID == id {
                copy.scenes[index].focusSourceID = nil
            }
            if copy.scenes[index].secondarySourceID == id {
                copy.scenes[index].secondarySourceID = nil
            }
            if copy.scenes[index].cameraSourceID == id {
                copy.scenes[index].cameraSourceID = nil
            }
            if case let .blurredSource(blurredID) = copy.scenes[index].titleCard?.background,
               blurredID == id {
                copy.scenes[index].titleCard?.background = .solid(hex: "#111318")
            }
        }
        if copy.audio.primaryVoiceSourceID == id {
            copy.audio.primaryVoiceSourceID = nil
        }
        copy.audio.sourceLevels.removeValue(forKey: id)
        copy.audio.sourceMuted.removeValue(forKey: id)
        for idx in copy.regionStretches.indices {
            if copy.regionStretches[idx].confirmedCameraID == id {
                copy.regionStretches[idx].confirmedCameraID = nil
                copy.regionStretches[idx].review = .notChecked
            }
            if copy.regionStretches[idx].shownScreenID == id {
                copy.regionStretches[idx].shownScreenID = nil
                copy.regionStretches[idx].review = .notChecked
            }
        }
        if let removedSource, let region = removedSource.region {
            copy = copy.invalidatingStretchStates(
                forSourcePath: removedSource.path,
                startSeconds: region.startSeconds,
                endSeconds: region.endSeconds,
                baseDirectory: baseDirectory
            )
        }
        copy.annotations.removeAll { $0.anchor.sourceID == id }
        return copy
    }

    /// Generates a unique `CompositeIgnoreRegion.id` that never collides with existing `ignoreRegions`.
    public func nextIgnoreRegionID(prefix: String = "ignore") -> String {
        let existing = Set(ignoreRegions.map(\.id))
        var counter = 1
        while existing.contains("\(prefix)-\(counter)") {
            counter += 1
        }
        return "\(prefix)-\(counter)"
    }

    /// Removes source `id` and rebalances single-recording audio ownership among surviving sibling sources
    /// sharing the same canonical parent file, preserving `audioEdits`, `audioGain`, `audioMuted`, and
    /// `primaryVoiceSourceID` / per-source audio levels when the removed source was the active audio carrier.
    public func removingSourceRebalancingSingleRecordingAudio(
        id: String,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        guard let removed = source(forID: id) else { return self }
        let parentCanonical = removed.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path
        let wasPrimaryVoice = (audio.primaryVoiceSourceID == id)
        let prevLevel = audio.sourceLevels[id]
        let prevMuted = audio.sourceMuted[id]
        let stripped = removingSource(id: id, baseDirectory: baseDirectory)
        return stripped.rebalancingSingleRecordingAudio(
            forCanonicalPath: parentCanonical,
            removedCarrier: removed,
            wasPrimaryVoice: wasPrimaryVoice,
            previousSourceLevel: prevLevel,
            previousSourceMuted: prevMuted,
            baseDirectory: baseDirectory
        )
    }

    /// Promotes a surviving sibling source from `parentCanonicalPath` when an audio carrier is removed
    /// or converted to `ignore`, transferring `audioEdits`, `audioGain`, `audioMuted`, and audio routing.
    public func rebalancingSingleRecordingAudio(
        forCanonicalPath parentCanonicalPath: String,
        removedCarrier: CompositeSource? = nil,
        wasPrimaryVoice: Bool = false,
        previousSourceLevel: Double? = nil,
        previousSourceMuted: Bool? = nil,
        baseDirectory: URL? = nil
    ) -> CompositeProject {
        var copy = self
        let siblingIndices = copy.sources.indices.filter { idx in
            let src = copy.sources[idx]
            return src.hasAudio
                && !src.isStillImage
                && src.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path == parentCanonicalPath
        }
        guard !siblingIndices.isEmpty else { return copy }

        let removedWasCarrier = removedCarrier.map { $0.hasAudio && $0.audioDuplicateOfSourceID == nil } ?? false
        let primaryIndex: Int
        if removedWasCarrier {
            primaryIndex = siblingIndices[0]
        } else {
            primaryIndex = siblingIndices.first { copy.sources[$0].audioDuplicateOfSourceID == nil } ?? siblingIndices[0]
        }

        let primaryID = copy.sources[primaryIndex].id
        copy.sources[primaryIndex].audioDuplicateOfSourceID = nil
        for idx in siblingIndices where idx != primaryIndex {
            copy.sources[idx].audioDuplicateOfSourceID = primaryID
        }

        if removedWasCarrier, let removed = removedCarrier {
            if let edits = removed.audioEdits {
                copy.sources[primaryIndex].audioEdits = edits
            }
            copy.sources[primaryIndex].audioGain = removed.audioGain
            copy.sources[primaryIndex].audioMuted = removed.audioMuted
            if wasPrimaryVoice || copy.audio.primaryVoiceSourceID == nil {
                copy.audio.primaryVoiceSourceID = primaryID
            }
            if let previousSourceLevel {
                copy.audio.sourceLevels[primaryID] = previousSourceLevel
            }
            if let previousSourceMuted {
                copy.audio.sourceMuted[primaryID] = previousSourceMuted
            }
        } else if copy.audio.primaryVoiceSourceID == nil {
            copy.audio.primaryVoiceSourceID = primaryID
        }

        return copy
    }

    /// Inserts or updates a scene cut at `timeSeconds` switching to `layoutID` while preserving focus sources.
    public func switchingLayout(
        at timeSeconds: Double,
        layoutID: String,
        transitionIn: CompositeTransition = .cut,
        sceneID: String? = nil
    ) -> CompositeProject {
        let t = timeSeconds.isFinite ? max(0, timeSeconds) : 0
        var copy = self
        copy.sortScenesInPlace()

        let epsilon = 1e-6
        if let existingIdx = copy.scenes.firstIndex(where: { abs($0.startSeconds - t) <= epsilon }) {
            copy.scenes[existingIdx].layoutID = layoutID
            copy.scenes[existingIdx].customLayout = nil
            copy.scenes[existingIdx].transitionIn = transitionIn
            if layoutID != "title-card" {
                copy.scenes[existingIdx].titleCard = nil
            }
            return copy
        }

        let precedingIdx = copy.scenes.lastIndex(where: { $0.startSeconds < t })
        let inheritedFocus = precedingIdx.flatMap { copy.scenes[$0].focusSourceID } ?? copy.defaultFocusSourceID()
        let inheritedSecondary = precedingIdx.flatMap { copy.scenes[$0].secondarySourceID }
            ?? copy.defaultSecondarySourceID(excluding: inheritedFocus)

        if let precedingIdx, let prevDuration = copy.scenes[precedingIdx].durationSeconds {
            let maxDuration = t - copy.scenes[precedingIdx].startSeconds
            if prevDuration > maxDuration, maxDuration > 0 {
                copy.scenes[precedingIdx].durationSeconds = maxDuration
            }
        }

        let newScene = CompositeScene(
            id: sceneID ?? copy.nextSceneID(),
            startSeconds: t,
            layoutID: layoutID,
            focusSourceID: inheritedFocus,
            secondarySourceID: inheritedSecondary,
            transitionIn: transitionIn
        )
        copy.scenes.append(newScene)
        copy.sortScenesInPlace()
        return copy
    }

    /// Inserts or updates a scene cut at `timeSeconds` cycling focus to the next eligible focus source.
    public func cyclingFocus(
        at timeSeconds: Double,
        sceneID: String? = nil
    ) -> CompositeProject {
        let t = timeSeconds.isFinite ? max(0, timeSeconds) : 0
        let candidates = focusCandidateIDs()
        guard !candidates.isEmpty else { return self }

        var copy = self
        copy.sortScenesInPlace()

        let epsilon = 1e-6
        let existingIdx = copy.scenes.firstIndex(where: { abs($0.startSeconds - t) <= epsilon })
        let referenceScene: CompositeScene? = existingIdx.map { copy.scenes[$0] }
            ?? copy.scenes.last(where: { $0.startSeconds < t })
            ?? copy.scenes.first

        let currentFocus = referenceScene?.focusSourceID
        let nextFocus: String
        if let currentFocus, let currentIndex = candidates.firstIndex(of: currentFocus) {
            nextFocus = candidates[(currentIndex + 1) % candidates.count]
        } else {
            nextFocus = candidates[0]
        }
        let nextSecondary: String?
        if candidates.count > 1, let nextIndex = candidates.firstIndex(of: nextFocus) {
            nextSecondary = candidates[(nextIndex + 1) % candidates.count]
        } else {
            nextSecondary = nil
        }

        if let existingIdx {
            copy.scenes[existingIdx].focusSourceID = nextFocus
            copy.scenes[existingIdx].secondarySourceID = nextSecondary
            return copy
        }

        let precedingIdx = copy.scenes.lastIndex(where: { $0.startSeconds < t })
        if let precedingIdx, let prevDuration = copy.scenes[precedingIdx].durationSeconds {
            let maxDuration = t - copy.scenes[precedingIdx].startSeconds
            if prevDuration > maxDuration, maxDuration > 0 {
                copy.scenes[precedingIdx].durationSeconds = maxDuration
            }
        }

        let layoutID = referenceScene?.layoutID ?? "presenter"
        let newScene = CompositeScene(
            id: sceneID ?? copy.nextSceneID(),
            startSeconds: t,
            layoutID: layoutID,
            focusSourceID: nextFocus,
            secondarySourceID: nextSecondary,
            transitionIn: .cut
        )
        copy.scenes.append(newScene)
        copy.sortScenesInPlace()
        return copy
    }

    /// Inserts a title-card scene at `timeSeconds` lasting `durationSeconds` without creating overlapping scenes.
    ///
    /// When `shiftTimeline` is `true`, all sources' `offsetSeconds` and all scenes, marks, and redo markers
    /// at or after `timeSeconds` shift forward by `durationSeconds` (ideal for inserting an opening title card
    /// before a recorded take). When `false`, existing scenes at or spanning `timeSeconds` split/shift cleanly
    /// around `[timeSeconds, timeSeconds + durationSeconds)` without altering source offsets.
    public func insertingTitleCard(
        _ card: CompositeTitleCard,
        at timeSeconds: Double = 0,
        durationSeconds: Double = 3.0,
        transitionIn: CompositeTransition = .cut,
        sceneID: String? = nil,
        shiftTimeline: Bool = false
    ) -> CompositeProject {
        let t = timeSeconds.isFinite ? max(0, timeSeconds) : 0
        let duration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : 3.0
        let cardEnd = t + duration
        let epsilon = 1e-6

        var copy = self
        copy.sortScenesInPlace()

        let hadScenes = !copy.scenes.isEmpty
        let hasVisualSources = copy.sources.contains(where: \.role.isVisual)
        let reservedSceneIDs: [String] = sceneID.map { [$0] } ?? []

        if shiftTimeline {
            for idx in copy.sources.indices {
                if t <= epsilon || copy.sources[idx].offsetSeconds >= t - epsilon {
                    copy.sources[idx].offsetSeconds += duration
                }
            }
            for idx in copy.scenes.indices where copy.scenes[idx].startSeconds >= t - epsilon {
                copy.scenes[idx].startSeconds += duration
            }
            for idx in copy.marks.indices where copy.marks[idx].timeSeconds >= t - epsilon {
                copy.marks[idx].timeSeconds += duration
            }
            for idx in copy.redoMarkers.indices where copy.redoMarkers[idx].timeSeconds >= t - epsilon {
                copy.redoMarkers[idx].timeSeconds += duration
            }
            for idx in copy.annotations.indices
                where copy.annotations[idx].anchor.isCanvas && copy.annotations[idx].startSeconds >= t - epsilon {
                copy.annotations[idx].startSeconds += duration
                copy.annotations[idx].endSeconds += duration
            }
            // If a scene started strictly before `t` and spanned across `t`, split it around the card.
            if let spanningIdx = copy.scenes.lastIndex(where: { $0.startSeconds < t - epsilon }) {
                let spanning = copy.scenes[spanningIdx]
                let oldDuration = spanning.durationSeconds
                let firstPart = t - spanning.startSeconds
                if oldDuration == nil || (spanning.startSeconds + oldDuration!) > t + epsilon {
                    copy.scenes[spanningIdx].durationSeconds = firstPart
                    let remainingDuration = oldDuration.map { max(0, $0 - firstPart) }
                    if remainingDuration == nil || remainingDuration! > epsilon {
                        var resume = spanning
                        resume.id = copy.nextSceneID(avoiding: reservedSceneIDs)
                        resume.startSeconds = cardEnd
                        resume.durationSeconds = remainingDuration
                        copy.scenes.append(resume)
                    }
                }
            }
        } else {
            // Non-shifting insertion: trim/split any scene covering `t` and push any scene starting at `t` to `cardEnd`.
            var updatedScenes: [CompositeScene] = []
            for idx in copy.scenes.indices {
                let existing = copy.scenes[idx]
                let nextStart = idx + 1 < copy.scenes.count ? copy.scenes[idx + 1].startSeconds : Double.infinity
                let existingEnd = existing.durationSeconds.map { existing.startSeconds + $0 } ?? nextStart

                if abs(existing.startSeconds - t) <= epsilon {
                    if existingEnd > cardEnd + epsilon {
                        var moved = existing
                        moved.startSeconds = cardEnd
                        if let oldDur = existing.durationSeconds {
                            moved.durationSeconds = max(epsilon, (existing.startSeconds + oldDur) - cardEnd)
                        }
                        updatedScenes.append(moved)
                    }
                } else if existing.startSeconds < t && existingEnd > t + epsilon {
                    var before = existing
                    before.durationSeconds = t - existing.startSeconds
                    updatedScenes.append(before)
                    if existingEnd > cardEnd + epsilon {
                        var after = existing
                        after.id = copy.nextSceneID(avoiding: updatedScenes.map(\.id) + reservedSceneIDs)
                        after.startSeconds = cardEnd
                        if let oldDur = existing.durationSeconds {
                            after.durationSeconds = max(epsilon, (existing.startSeconds + oldDur) - cardEnd)
                        }
                        updatedScenes.append(after)
                    }
                } else if existing.startSeconds > t && existing.startSeconds < cardEnd - epsilon {
                    // Scene starts inside the card window: keep tail if it extends past cardEnd.
                    if existingEnd > cardEnd + epsilon {
                        var trimmed = existing
                        trimmed.startSeconds = cardEnd
                        if let oldDur = existing.durationSeconds {
                            trimmed.durationSeconds = max(epsilon, (existing.startSeconds + oldDur) - cardEnd)
                        }
                        updatedScenes.append(trimmed)
                    }
                } else {
                    updatedScenes.append(existing)
                }
            }
            copy.scenes = updatedScenes
        }

        if !hadScenes && hasVisualSources {
            let defaultFocus = copy.defaultFocusSourceID(at: cardEnd)
            let defaultSecondary = copy.defaultSecondarySourceID(excluding: defaultFocus, at: cardEnd)
            let resumeScene = CompositeScene(
                id: copy.nextSceneID(avoiding: reservedSceneIDs),
                startSeconds: cardEnd,
                layoutID: "presenter",
                focusSourceID: defaultFocus,
                secondarySourceID: defaultSecondary,
                transitionIn: .cut
            )
            copy.scenes.append(resumeScene)
        }

        let cardScene = CompositeScene(
            id: sceneID ?? copy.nextSceneID(),
            name: card.title.isEmpty ? "Title Card" : card.title,
            startSeconds: t,
            durationSeconds: duration,
            layoutID: "title-card",
            focusSourceID: nil,
            secondarySourceID: nil,
            focusRegion: nil,
            customLayout: nil,
            titleCard: card,
            transitionIn: transitionIn
        )
        copy.scenes.append(cardScene)
        copy.sortScenesInPlace()
        return copy
    }

    /// Cuts the composition back to the given redo marker (or the latest redo marker when `markerID == nil`),
    /// discarding `[0, marker.timeSeconds)` by shifting all source offsets, scenes, marks, and later redo markers
    /// earlier by `marker.timeSeconds` while keeping all sources in exact sync.
    public func cuttingBackToRedoMarker(_ markerID: String? = nil) -> CompositeProject {
        let targetMarker: CompositeRedoMarker?
        if let markerID {
            targetMarker = redoMarkers.first { $0.id == markerID }
        } else {
            targetMarker = redoMarkers.max(by: { $0.timeSeconds < $1.timeSeconds })
        }
        guard let marker = targetMarker else { return self }
        let cutTime = max(0, marker.timeSeconds)

        var copy = self
        copy.sortScenesInPlace()

        for idx in copy.sources.indices {
            copy.sources[idx].offsetSeconds -= cutTime
        }

        let epsilon = 1e-6
        var shiftedScenes: [CompositeScene] = []
        if let activeAtCut = copy.scene(at: cutTime) {
            var anchored = activeAtCut
            if let oldDur = activeAtCut.durationSeconds {
                let remaining = (activeAtCut.startSeconds + oldDur) - cutTime
                if remaining > epsilon {
                    anchored.durationSeconds = remaining
                    anchored.startSeconds = 0
                    shiftedScenes.append(anchored)
                }
            } else {
                anchored.startSeconds = 0
                shiftedScenes.append(anchored)
            }
        }
        for scene in copy.scenes where scene.startSeconds > cutTime + epsilon {
            var moved = scene
            moved.startSeconds = max(0, scene.startSeconds - cutTime)
            shiftedScenes.append(moved)
        }
        copy.scenes = shiftedScenes
        copy.sortScenesInPlace()

        copy.marks = copy.marks.compactMap { mark in
            guard mark.timeSeconds >= cutTime - epsilon else { return nil }
            var moved = mark
            moved.timeSeconds = max(0, mark.timeSeconds - cutTime)
            return moved
        }

        copy.redoMarkers = copy.redoMarkers.compactMap { redo in
            guard redo.id != marker.id, redo.timeSeconds > cutTime + epsilon else { return nil }
            var moved = redo
            moved.timeSeconds = max(0, redo.timeSeconds - cutTime)
            return moved
        }

        if !copy.annotations.isEmpty {
            copy.annotations = copy.annotations.compactMap { annotation in
                guard annotation.anchor.isCanvas else { return annotation }
                guard annotation.endSeconds > cutTime + epsilon else { return nil }
                var moved = annotation
                moved.startSeconds = max(0, annotation.startSeconds - cutTime)
                moved.endSeconds = max(moved.startSeconds + CompositeAnnotation.minimumDurationSeconds, annotation.endSeconds - cutTime)
                return moved
            }
        }

        return copy
    }

    /// Converts project `marks` into `ClipMoments` anchored on the camera source's native timeline.
    ///
    /// Returns an empty `ClipMoments` when the project has no camera source or no marks within camera bounds.
    public func cameraClipMoments(cameraDurationSeconds: Double? = nil) throws -> ClipMoments {
        guard let camera = sources.first(where: { $0.role == .camera }) else {
            return ClipMoments()
        }
        var clipMoments = ClipMoments()
        guard !marks.isEmpty else { return clipMoments }

        let inferredMaxMarkLocal = marks
            .map { Self.nativeTime(for: camera, atMasterSeconds: $0.timeSeconds) }
            .filter { $0.isFinite && $0 >= 0 }
            .max()
        let resolvedDurationSeconds: Double
        if let explicit = cameraDurationSeconds, explicit.isFinite, explicit > 0 {
            resolvedDurationSeconds = explicit
        } else if let stored = camera.durationSeconds, stored.isFinite, stored > 0 {
            resolvedDurationSeconds = stored
        } else if let maxLocal = inferredMaxMarkLocal {
            resolvedDurationSeconds = max(maxLocal + 3.0, 1.0)
        } else {
            return clipMoments
        }

        let sourceDuration = TimelineEdits.roundedTime(resolvedDurationSeconds)
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else {
            return clipMoments
        }

        let lead = CMTime(value: 2, timescale: 1)
        let trail = CMTime(value: 3, timescale: 1)

        for mark in marks {
            let localSeconds = Self.nativeTime(for: camera, atMasterSeconds: mark.timeSeconds)
            guard localSeconds.isFinite, localSeconds >= 0 else { continue }
            let point = TimelineEdits.roundedTime(localSeconds)
            guard TimelineTimeMath.isTimelineTime(point), point >= .zero, point < sourceDuration else {
                continue
            }
            let start = point > lead ? (point - lead) : .zero
            let rawEnd = TimelineTimeMath.add(point, trail)
            let end = min(rawEnd, sourceDuration)
            guard end > point else { continue }

            let momentID = Self.deterministicMomentUUID(forMarkID: mark.id)
            let moment = try Moment(
                id: momentID,
                sourceTime: point,
                sourceStart: start,
                sourceEnd: end,
                origin: .user,
                score: 1.0,
                reasons: [.manual],
                state: .kept,
                label: mark.label
            )
            try clipMoments.upsert(moment)
        }
        return clipMoments
    }

    // MARK: - Single-Recording Builder (Plan 81)

    /// Builds a valid `CompositeProject` from a single pre-composited recording and its detected/edited stretches.
    ///
    /// Every virtual region shares `offsetSeconds = 0` (already in sync by definition) and a single non-duplicate
    /// audio carrier (`audioDuplicateOfSourceID` on sibling regions from the same recording).
    public static func fromSingleRecording(
        name: String? = nil,
        recordingPath: String,
        stretches: [CompositeRegionStretch],
        durationSeconds: Double? = nil,
        naturalSize: CGSize? = nil,
        hasAudio: Bool = true,
        preset: CompositeCleanupPreset? = nil,
        silenceTrim: (start: Double?, end: Double?)? = nil,
        hideIgnoredRegions: Bool = false,
        output: CompositeOutputSettings = CompositeOutputSettings(),
        checkedRanges: [CompositeCheckedTimeRange]? = nil
    ) -> CompositeProject {
        _ = naturalSize
        let trimmedPath = recordingPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedName: String = {
            if let explicit = name?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                return explicit
            }
            let stem = URL(fileURLWithPath: trimmedPath).deletingPathExtension().lastPathComponent
            return stem.isEmpty ? "Single Recording Composite" : stem
        }()
        let validDuration = durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }

        let orderedStretches = stretches.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startSeconds != rhs.element.startSeconds {
                    return lhs.element.startSeconds < rhs.element.startSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var sources: [CompositeSource] = []
        var scenes: [CompositeScene] = []
        var ignoreRegions: [CompositeIgnoreRegion] = []
        var savedStretches: [CompositeRegionStretchState] = []
        var primaryAudioSourceID: String?

        func makeFullFrameFallback(label: String, sceneName: String?) -> (CompositeSource, CompositeScene) {
            let source = CompositeSource(
                id: "screen-1",
                path: trimmedPath,
                role: .screen,
                label: label,
                offsetSeconds: 0,
                durationSeconds: validDuration,
                isStillImage: false,
                hasAudio: hasAudio,
                region: CompositeSourceRegion(rect: .full, label: label, confidence: 0)
            )
            let scene = CompositeScene(
                id: "scene-1",
                name: sceneName,
                startSeconds: 0,
                layoutID: "screen",
                focusSourceID: hideIgnoredRegions ? nil : source.id,
                transitionIn: .cut
            )
            return (source, scene)
        }

        if orderedStretches.isEmpty {
            let (fullSource, fullScene) = makeFullFrameFallback(label: "Screen", sceneName: "Full Recording")
            sources = [fullSource]
            primaryAudioSourceID = hasAudio ? fullSource.id : nil
            if let end = validDuration, end > 0 {
                savedStretches = [
                    CompositeRegionStretchState(
                        sourcePath: trimmedPath,
                        startSeconds: 0,
                        endSeconds: end,
                        review: .notChecked,
                        isUnsure: true,
                        note: "No layout found"
                    ),
                ]
            }
            scenes = [fullScene]
        } else {
            let multiStretch = orderedStretches.count > 1
            var usedSourceIDs: Set<String> = []
            var usedIgnoreIDs: Set<String> = []

            func uniqueID(_ candidate: String, used: inout Set<String>) -> String {
                if used.insert(candidate).inserted { return candidate }
                var suffix = 2
                while used.contains("\(candidate)-\(suffix)") {
                    suffix += 1
                }
                let resolved = "\(candidate)-\(suffix)"
                used.insert(resolved)
                return resolved
            }

            for (stretchIdx, stretch) in orderedStretches.enumerated() {
                let isWholeSingleStretch = !multiStretch
                    && stretch.startSeconds <= 1e-6
                    && (validDuration == nil || stretch.endSeconds <= 0 || abs(stretch.endSeconds - (validDuration ?? 0)) <= 1e-2)
                let regionStart: Double? = isWholeSingleStretch ? nil : max(0, stretch.startSeconds)
                let regionEnd: Double? = {
                    if isWholeSingleStretch { return nil }
                    if stretchIdx == orderedStretches.count - 1 {
                        if let validDuration, stretch.endSeconds >= validDuration - 1e-2 {
                            return nil
                        }
                    }
                    let end = stretch.endSeconds
                    if end.isFinite, end > (regionStart ?? 0) {
                        return end
                    }
                    return nil
                }()
                let stateStart = max(0, stretch.startSeconds)
                let stateEnd = max(stateStart + 0.001, stretch.endSeconds > stateStart ? stretch.endSeconds : (validDuration ?? stateStart + 1.0))

                var stretchScreenIDs: [String] = []
                var stretchConfidentScreenIDs: [String] = []
                var stretchContentIDs: [String] = []
                var stretchCameraIDs: [String] = []
                var stretchHasIgnores = false
                var presenterCameraID: String?
                var draftToCommittedID: [String: String] = [:]
                var roleCounts: [CompositeRegionRole: Int] = [:]
                let unsureNote = stretch.note

                for region in stretch.regions {
                    guard Self.isValidNormalizedRect(region.rect) else { continue }
                    let count = (roleCounts[region.role] ?? 0) + 1
                    roleCounts[region.role] = count

                    let prefix = multiStretch ? "s\(stretchIdx + 1)-" : ""
                    if region.role == .ignore {
                        stretchHasIgnores = true
                        let ignoreID = uniqueID("\(prefix)ignore-\(count)", used: &usedIgnoreIDs)
                        ignoreRegions.append(CompositeIgnoreRegion(
                            id: ignoreID,
                            sourcePath: trimmedPath,
                            rect: region.rect,
                            startSeconds: regionStart,
                            endSeconds: regionEnd,
                            label: region.label ?? "Ignore \(count)"
                        ))
                        continue
                    }

                    guard let sourceRole = region.role.sourceRole else { continue }
                    let sourceID = uniqueID("\(prefix)\(region.role.rawValue)-\(count)", used: &usedSourceIDs)
                    draftToCommittedID[region.id] = sourceID
                    let isExplicitPresenter = region.isPresenter && stretch.review != .keptCovered && stretch.review != .notChecked
                    let defaultLabel: String
                    switch region.role {
                    case .screen: defaultLabel = count == 1 ? "Screen" : "Screen \(count)"
                    case .camera: defaultLabel = "Camera \(count)"
                    case .content: defaultLabel = count == 1 ? "Content" : "Content \(count)"
                    case .ignore: defaultLabel = "Ignore \(count)"
                    }
                    let resolvedLabel = region.label?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalLabel = (resolvedLabel?.isEmpty == false) ? resolvedLabel : defaultLabel

                    let duplicateOf: String?
                    if hasAudio {
                        if let existingPrimary = primaryAudioSourceID {
                            duplicateOf = existingPrimary
                        } else {
                            primaryAudioSourceID = sourceID
                            duplicateOf = nil
                        }
                    } else {
                        duplicateOf = nil
                    }

                    let confidentScreen = (sourceRole == .screen)
                        && CompositeRegions.isConfidentScreen(rect: region.rect, confidence: region.confidence, isUnsure: stretch.isUnsure)
                    let source = CompositeSource(
                        id: sourceID,
                        path: trimmedPath,
                        role: sourceRole,
                        label: finalLabel,
                        offsetSeconds: 0,
                        durationSeconds: validDuration,
                        isStillImage: false,
                        hasAudio: hasAudio,
                        audioDuplicateOfSourceID: duplicateOf,
                        region: CompositeSourceRegion(
                            rect: region.rect,
                            startSeconds: regionStart,
                            endSeconds: regionEnd,
                            label: finalLabel,
                            confidence: region.confidence
                        )
                    )
                    sources.append(source)

                    switch sourceRole {
                    case .screen:
                        stretchScreenIDs.append(sourceID)
                        if confidentScreen {
                            stretchConfidentScreenIDs.append(sourceID)
                        }
                    case .content:
                        stretchContentIDs.append(sourceID)
                    case .camera:
                        stretchCameraIDs.append(sourceID)
                        if isExplicitPresenter && presenterCameraID == nil {
                            presenterCameraID = sourceID
                        }
                    case .background, .voice, .music:
                        break
                    }
                }

                // Determine single saved stretch state.
                let mappedConfirmedCam = stretch.confirmedCameraID.flatMap { draftToCommittedID[$0] ?? (stretchCameraIDs.contains($0) ? $0 : nil) }
                    ?? presenterCameraID
                let mappedShownScreen = stretch.shownScreenID.flatMap { draftToCommittedID[$0] ?? (stretchScreenIDs.contains($0) ? $0 : nil) }

                let stretchIsUnsure = stretch.isUnsure || (stretchConfidentScreenIDs.isEmpty && mappedConfirmedCam == nil && mappedShownScreen == nil)
                let resolvedReview: CompositeRegionStretchState.Review
                let resolvedShownScreenID: String?
                let resolvedConfirmedCamID: String?

                if let explicitReview = stretch.review {
                    resolvedReview = explicitReview
                    switch explicitReview {
                    case .shownAsFound:
                        // An answer of only "This Is Me" never shows the screen beside it.
                        resolvedConfirmedCamID = mappedConfirmedCam
                        resolvedShownScreenID = mappedShownScreen
                    case .notChecked, .keptCovered:
                        resolvedConfirmedCamID = nil
                        resolvedShownScreenID = nil
                    }
                } else {
                    // Clean shared-screen-only stretch with nobody else auto-passes without asking.
                    let isCleanScreenOnly = !stretch.isUnsure
                        && !stretchConfidentScreenIDs.isEmpty
                        && stretchCameraIDs.isEmpty
                        && stretchContentIDs.isEmpty
                        && !stretchHasIgnores
                    if isCleanScreenOnly {
                        resolvedReview = .shownAsFound
                        resolvedShownScreenID = stretchConfidentScreenIDs.first
                        resolvedConfirmedCamID = nil
                    } else if let camID = mappedConfirmedCam {
                        // Explicit presenter confirmation already present in draft/fixture.
                        resolvedReview = .shownAsFound
                        resolvedConfirmedCamID = camID
                        resolvedShownScreenID = mappedShownScreen ?? (stretch.isUnsure ? nil : stretchConfidentScreenIDs.first)
                    } else {
                        resolvedReview = .notChecked
                        resolvedShownScreenID = nil
                        resolvedConfirmedCamID = nil
                    }
                }

                savedStretches.append(CompositeRegionStretchState(
                    sourcePath: trimmedPath,
                    startSeconds: stateStart,
                    endSeconds: stateEnd,
                    review: resolvedReview,
                    confirmedCameraID: resolvedConfirmedCamID,
                    shownScreenID: resolvedShownScreenID,
                    isUnsure: stretchIsUnsure,
                    note: unsureNote,
                    sectionID: stretch.sectionID
                ))

                let focusID: String?
                let secondaryID: String?
                let cameraID: String?
                if hideIgnoredRegions {
                    if resolvedReview == .shownAsFound {
                        focusID = resolvedShownScreenID
                        secondaryID = nil
                        cameraID = resolvedConfirmedCamID
                    } else {
                        focusID = nil
                        secondaryID = nil
                        cameraID = nil
                    }
                } else {
                    focusID = stretchConfidentScreenIDs.first ?? stretchScreenIDs.first ?? stretchContentIDs.first
                    secondaryID = (stretchScreenIDs + stretchContentIDs).first { $0 != focusID }
                    cameraID = resolvedConfirmedCamID ?? stretchCameraIDs.first
                }

                let sceneStart = stretchIdx == 0 && stretch.startSeconds <= 1e-6 ? 0 : max(0, stretch.startSeconds)
                let layoutID: String
                if focusID != nil && cameraID != nil {
                    layoutID = "presenter"
                } else if focusID != nil {
                    layoutID = "screen"
                } else if cameraID != nil {
                    layoutID = "camera"
                } else {
                    layoutID = "screen"
                }

                scenes.append(CompositeScene(
                    id: "scene-\(stretchIdx + 1)",
                    name: multiStretch ? "Stretch \(stretchIdx + 1)" : nil,
                    startSeconds: sceneStart,
                    durationSeconds: nil,
                    layoutID: layoutID,
                    focusSourceID: focusID,
                    secondarySourceID: secondaryID,
                    cameraSourceID: cameraID,
                    transitionIn: .cut
                ))
            }

            if sources.isEmpty {
                let (fallback, fallbackScene) = makeFullFrameFallback(label: "Recording", sceneName: nil)
                sources = [fallback]
                primaryAudioSourceID = hasAudio ? fallback.id : nil
                if scenes.isEmpty {
                    scenes = [fallbackScene]
                }
            }
        }

        let savedCheckedRanges: [CompositeRecordingCheckedRanges]? = checkedRanges.flatMap { ranges in
            ranges.isEmpty ? nil : [CompositeRecordingCheckedRanges(sourcePath: trimmedPath, ranges: ranges)]
        }

        var project = CompositeProject(
            name: derivedName,
            sources: sources,
            scenes: scenes,
            audio: CompositeAudioSettings(primaryVoiceSourceID: primaryAudioSourceID),
            output: output,
            ignoreRegions: ignoreRegions,
            hideIgnoredRegions: hideIgnoredRegions,
            checkedRanges: savedCheckedRanges,
            regionStretches: savedStretches
        )

        if let preset {
            project = CompositeRegions.applyCleanupPreset(
                preset,
                to: project,
                silenceTrim: silenceTrim
            )
        }

        return project
    }

    // MARK: - Lookup & Default Source Selection Helpers

    /// Infers an initial `CompositeSourceRole` for `url` given the roles already present in `existingSources`.
    public static func inferSourceRole(for url: URL, existingSources: [CompositeSource]) -> CompositeSourceRole {
        if MediaFormats.isStill(url) {
            return existingSources.contains(where: { $0.role == .background }) ? .content : .background
        }
        if !MediaFormats.isVideo(url) {
            return existingSources.contains(where: { $0.role == .voice }) ? .music : .voice
        }
        if !existingSources.contains(where: { $0.role == .screen }) {
            return .screen
        }
        if !existingSources.contains(where: { $0.role == .camera }) {
            return .camera
        }
        return .content
    }

    /// Selects the best built-in starter layout ID (`CompositeLayout.builtIn`) for the roles present in `sources`.
    public static func recommendedStarterLayoutID(for sources: [CompositeSource]) -> String {
        let roles = Set(sources.map(\.role))
        let hasScreen = roles.contains(.screen)
        let hasCamera = roles.contains(.camera)
        let hasContent = roles.contains(.content)

        if hasScreen && hasCamera && hasContent {
            return "presenter-thumbnail"
        }
        if hasScreen && hasCamera {
            return "presenter"
        }
        if hasScreen && hasContent {
            return "two-up"
        }
        if hasCamera && hasContent {
            return "side-by-side"
        }
        if hasCamera {
            return "camera"
        }
        if hasScreen || hasContent {
            return "screen"
        }
        return "presenter"
    }

    /// Compact pill label displayed on `MediaSelector` tiles and badges for a Composite source role.
    public static func badgeTitle(for role: CompositeSourceRole, hasRegion: Bool = false) -> String {
        if hasRegion {
            return "Region"
        }
        switch role {
        case .camera: return "Cam"
        case .screen: return "Screen"
        case .content: return "Slides"
        case .background: return "BG"
        case .voice, .music: return "Audio"
        }
    }

    /// Deterministic unique source identifier for `role` avoiding collisions with `existing`.
    public static func uniqueSourceID(for role: CompositeSourceRole, existing: Set<String>) -> String {
        let base = role.rawValue
        if !existing.contains(base) {
            return base
        }
        var n = 2
        while existing.contains("\(base)-\(n)") {
            n += 1
        }
        return "\(base)-\(n)"
    }

    /// How far into a scene to look for the part of the recording it shows. After a cut, rounding can put the scene's
    /// exact start just before that part.
    static let sceneProbeSeconds = 0.01

    /// Converts a master-timeline timestamp to source-native seconds accounting for its offset, trim and removed ranges.
    public static func nativeTime(for source: CompositeSource, atMasterSeconds masterSeconds: Double) -> Double {
        let trimStart = source.trimStartSeconds ?? 0
        var native = (masterSeconds - source.offsetSeconds) + trimStart
        for removed in source.removedRanges where removed.endSeconds > trimStart {
            let start = max(trimStart, removed.startSeconds)
            guard native >= start - 1e-9 else { break }
            native += removed.endSeconds - start
        }
        return native
    }

    /// Converts a source-native timestamp back to master-timeline seconds accounting for its offset, trim and removed ranges.
    /// A moment that was removed gives the time of the cut.
    public static func masterTime(for source: CompositeSource, atNativeSeconds nativeSeconds: Double) -> Double {
        let trimStart = source.trimStartSeconds ?? 0
        return (nativeSeconds - trimStart) + source.offsetSeconds
            - source.removedSeconds(from: trimStart, to: nativeSeconds)
    }

    /// Fallback native timestamp for sampling a `.blurredSource` title-card background when `masterTime`
    /// falls outside the source's scheduled slot (e.g. an opening title card before trimmed footage).
    public static func blurredSourceFallbackTime(for source: CompositeSource?) -> CMTime {
        guard let source else { return .zero }
        let sec = max(0, max(source.trimStartSeconds ?? 0, source.region?.startSeconds ?? 0))
        return sec > 0 ? CMTime(seconds: sec, preferredTimescale: 600) : .zero
    }

    internal func isSourceActive(_ source: CompositeSource, at timeSeconds: Double?) -> Bool {
        guard let timeSeconds else { return true }
        guard let region = source.region else { return true }
        let nativeSeconds = Self.nativeTime(for: source, atMasterSeconds: timeSeconds)
        return region.covers(timeSeconds: nativeSeconds)
    }

    internal func focusCandidateIDs(at timeSeconds: Double? = nil) -> [String] {
        let screensAndContent = sources
            .filter { src in
                guard (src.role == .screen || src.role == .content) && isSourceActive(src, at: timeSeconds) else {
                    return false
                }
                return CompositeRegions.isSourceAllowedWhenHidingOthers(src, in: self, atMasterSeconds: timeSeconds)
            }
            .map(\.id)
        if !screensAndContent.isEmpty {
            return screensAndContent
        }
        return sources
            .filter { src in
                guard src.role == .camera && isSourceActive(src, at: timeSeconds) else { return false }
                return CompositeRegions.isSourceAllowedWhenHidingOthers(src, in: self, atMasterSeconds: timeSeconds)
            }
            .map(\.id)
    }

    /// Selects the default focus source (`screen`, then `content`, then presenter `camera`),
    /// optionally scoped to virtual region sources covering master timestamp `timeSeconds`.
    public func defaultFocusSourceID(at timeSeconds: Double? = nil) -> String? {
        let activeScreens = sources.filter { src in
            guard src.role == .screen && isSourceActive(src, at: timeSeconds) else { return false }
            return CompositeRegions.isSourceAllowedWhenHidingOthers(src, in: self, atMasterSeconds: timeSeconds)
        }
        if let screen = activeScreens.first {
            return screen.id
        }
        let activeContent = sources.filter { src in
            guard src.role == .content && isSourceActive(src, at: timeSeconds) else { return false }
            return CompositeRegions.isSourceAllowedWhenHidingOthers(src, in: self, atMasterSeconds: timeSeconds)
        }
        if let content = activeContent.first {
            return content.id
        }
        if let activeCam = defaultCameraSourceID(at: timeSeconds) {
            return activeCam
        }
        if timeSeconds != nil {
            if let globalScreen = sources.first(where: {
                $0.role == .screen && $0.region == nil
                    && CompositeRegions.isSourceAllowedWhenHidingOthers($0, in: self, atMasterSeconds: timeSeconds)
            }) {
                return globalScreen.id
            }
            if let globalContent = sources.first(where: {
                $0.role == .content && $0.region == nil
                    && CompositeRegions.isSourceAllowedWhenHidingOthers($0, in: self, atMasterSeconds: timeSeconds)
            }) {
                return globalContent.id
            }
        }
        return nil
    }

    /// Selects the default camera source, preferring a presenter-flagged camera region covering master timestamp `timeSeconds`.
    public func defaultCameraSourceID(at timeSeconds: Double? = nil) -> String? {
        let activeCameras = sources.filter { src in
            guard src.role == .camera && isSourceActive(src, at: timeSeconds) else { return false }
            return CompositeRegions.isSourceAllowedWhenHidingOthers(src, in: self, atMasterSeconds: timeSeconds)
        }
        if let presenter = activeCameras.first(where: { CompositeRegions.isConfirmedPresenter($0, in: self) }) {
            return presenter.id
        }
        if hideIgnoredRegions {
            if let nonRegional = activeCameras.first(where: { $0.region == nil }) {
                return nonRegional.id
            }
            return nil
        }
        if let firstActive = activeCameras.first {
            return firstActive.id
        }
        if timeSeconds != nil {
            return sources.first(where: { $0.role == .camera && $0.region == nil })?.id
        }
        return nil
    }

    /// Selects the default secondary content/screen source excluding `focusID`, optionally scoped to master timestamp `timeSeconds`.
    public func defaultSecondarySourceID(excluding focusID: String?, at timeSeconds: Double? = nil) -> String? {
        let candidates = sources.filter { src in
            guard (src.role == .content || src.role == .screen) && src.id != focusID && isSourceActive(src, at: timeSeconds) else {
                return false
            }
            return CompositeRegions.isSourceAllowedWhenHidingOthers(src, in: self, atMasterSeconds: timeSeconds)
        }
        return candidates.first?.id
    }

    private mutating func sortScenesInPlace() {
        scenes = scenes.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startSeconds != rhs.element.startSeconds {
                    return lhs.element.startSeconds < rhs.element.startSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private func nextSceneID(avoiding extra: [String] = []) -> String {
        let existing = Set(scenes.map(\.id)).union(extra)
        var counter = existing.count + 1
        while existing.contains("scene-\(counter)") {
            counter += 1
        }
        return "scene-\(counter)"
    }

    private static func deterministicMomentUUID(forMarkID markID: String) -> UUID {
        if let parsed = UUID(uuidString: markID) {
            return parsed
        }
        // FNV-1a 128-bit deterministic UUID from markID so repeated cameraClipMoments() calls are identical.
        return DeterministicFNV1a.uuid(for: markID, seed2: 0x84222325cbf29ce4, salt2: 0x9e)
    }
}

extension CompositeProject {
    /// An empty review queue says nothing about people or labels detection missed.
    public var privacyReviewNote: String? {
        guard hideIgnoredRegions else { return nil }
        return "Hide Participants can miss faces, names and notifications, including on a shared screen. "
            + "Audio is unchanged. Watch and listen to the entire export before sharing."
    }
}
