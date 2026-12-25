import CoreGraphics
import Foundation
import LuttyCore
import LuttyFoundation

// MARK: - Core Time Range & Capabilities

/// Sanitized, non-negative-duration time range in edited or source seconds.
public struct NLETimeRange: Codable, Equatable, Hashable, Sendable {
    public let start: Double
    public let end: Double

    public static let zero = NLETimeRange(start: 0, end: 0)

    public init(start: Double, end: Double) {
        let safeStart = start.isFinite ? max(0, start) : 0
        let safeEnd = end.isFinite ? max(0, end) : 0
        self.start = safeStart
        self.end = max(safeStart, safeEnd)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawStart = try container.decode(Double.self, forKey: .start)
        let rawEnd = try container.decode(Double.self, forKey: .end)
        self.init(start: rawStart, end: rawEnd)
    }

    private enum CodingKeys: String, CodingKey {
        case start, end
    }

    public var duration: Double { max(0, end - start) }
    public var isEmpty: Bool { duration <= 0 }

    public func contains(_ time: Double) -> Bool {
        guard time.isFinite else { return false }
        return time >= start && time <= end
    }

    /// The shortest a title or effect can be dragged to, in seconds.
    public static let shortestBar = 0.2

    /// A title or effect bar moved whole: the same length, inside `duration`.
    public func moved(by delta: Double, within duration: Double) -> NLETimeRange {
        guard delta.isFinite, duration > 0 else { return self }
        let length = min(self.duration, duration)
        let start = min(duration - length, max(0, self.start + delta))
        return NLETimeRange(start: start, end: start + length)
    }

    /// A title or effect bar with one end moved, inside `duration`. A bar already shorter than `shortestBar` only grows.
    public func trimmed(_ edge: NLETrimEdge, by delta: Double, within duration: Double) -> NLETimeRange {
        guard delta.isFinite, duration > 0 else { return self }
        switch edge {
        case .leading:
            return NLETimeRange(start: min(max(start, end - Self.shortestBar), max(0, start + delta)), end: end)
        case .trailing:
            return NLETimeRange(start: start, end: max(min(end, start + Self.shortestBar), min(duration, end + delta)))
        }
    }

    /// Whether two ranges differ by more than rounding.
    public func differs(from other: NLETimeRange) -> Bool {
        abs(start - other.start) > 1e-4 || abs(end - other.end) > 1e-4
    }

    public func clamped(to bounds: NLETimeRange) -> NLETimeRange {
        let clampedStart = min(max(start, bounds.start), bounds.end)
        let clampedEnd = min(max(end, bounds.start), bounds.end)
        return NLETimeRange(start: clampedStart, end: max(clampedStart, clampedEnd))
    }

    public func intersection(with other: NLETimeRange) -> NLETimeRange? {
        let lower = max(start, other.start)
        let upper = min(end, other.end)
        guard upper > lower else { return nil }
        return NLETimeRange(start: lower, end: upper)
    }
}

/// Feature flags describing which NLE timeline interactions a hosting surface supports.
public struct NLETimelineCapabilities: Codable, Equatable, Hashable, Sendable {
    public var canZoom: Bool
    public var canScrub: Bool
    public var canSnap: Bool
    public var canSplit: Bool
    public var canTrim: Bool
    public var canReorder: Bool
    public var canEditTransitions: Bool
    public var canToggleEffectBypass: Bool
    public var canSelectShots: Bool
    public var supportsFilmstripThumbnails: Bool

    public init(
        canZoom: Bool = true,
        canScrub: Bool = true,
        canSnap: Bool = true,
        canSplit: Bool = false,
        canTrim: Bool = false,
        canReorder: Bool = false,
        canEditTransitions: Bool = false,
        canToggleEffectBypass: Bool = false,
        canSelectShots: Bool = false,
        supportsFilmstripThumbnails: Bool = true
    ) {
        self.canZoom = canZoom
        self.canScrub = canScrub
        self.canSnap = canSnap
        self.canSplit = canSplit
        self.canTrim = canTrim
        self.canReorder = canReorder
        self.canEditTransitions = canEditTransitions
        self.canToggleEffectBypass = canToggleEffectBypass
        self.canSelectShots = canSelectShots
        self.supportsFilmstripThumbnails = supportsFilmstripThumbnails
    }

    public static let singleClipVideo = NLETimelineCapabilities(
        canZoom: true,
        canScrub: true,
        canSnap: true,
        canSplit: true,
        canTrim: true,
        canReorder: false,
        canEditTransitions: true,
        canToggleEffectBypass: true,
        canSelectShots: true,
        supportsFilmstripThumbnails: true
    )

    public static let singleClipStill = NLETimelineCapabilities(
        canZoom: false,
        canScrub: false,
        canSnap: false,
        canSplit: false,
        canTrim: false,
        canReorder: false,
        canEditTransitions: false,
        canToggleEffectBypass: true,
        canSelectShots: false,
        supportsFilmstripThumbnails: true
    )

    public static let unifyReel = NLETimelineCapabilities(
        canZoom: true,
        canScrub: true,
        canSnap: true,
        canSplit: false,
        canTrim: true,
        canReorder: true,
        canEditTransitions: true,
        canToggleEffectBypass: true,
        canSelectShots: true,
        supportsFilmstripThumbnails: true
    )

    public static let compositeProject = NLETimelineCapabilities(
        canZoom: true,
        canScrub: true,
        canSnap: true,
        canSplit: true,
        canTrim: true,
        canReorder: true,
        canEditTransitions: true,
        canToggleEffectBypass: false,
        canSelectShots: true,
        supportsFilmstripThumbnails: true
    )
}

// MARK: - Effect Badges, Speed Summaries & Thumbnails

/// Scannable pill summarizing an active or bypassed edit applied to a clip, shot, or audio track.
public struct NLEEffectBadge: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Category: String, CaseIterable, Codable, Hashable, Sendable {
        case style
        case colour
        case retouch
        case mask
        case depth
        case framing
        case stabilise
        case retime
        case audio
        case motion
        case transition
    }

    public enum Scope: String, CaseIterable, Codable, Hashable, Sendable {
        case file
        case shot
    }

    public let id: String
    public let category: Category
    public let label: String
    public let shortCode: String
    public let detail: String
    public let targetInspectorSection: String
    public let targetPaletteDestination: String?
    public let isActive: Bool
    public let isBypassed: Bool
    public let canToggleBypass: Bool
    public let sourceEntityID: UUID?
    public let scope: Scope?

    public init(
        id: String,
        category: Category,
        label: String,
        shortCode: String,
        detail: String,
        targetInspectorSection: String,
        targetPaletteDestination: String? = nil,
        isActive: Bool = true,
        isBypassed: Bool = false,
        canToggleBypass: Bool = false,
        sourceEntityID: UUID? = nil,
        scope: Scope? = nil
    ) {
        self.id = id
        self.category = category
        self.label = label
        self.shortCode = shortCode
        self.detail = detail
        self.targetInspectorSection = targetInspectorSection
        self.targetPaletteDestination = targetPaletteDestination
        self.isActive = isActive
        self.isBypassed = isBypassed
        self.canToggleBypass = canToggleBypass
        self.sourceEntityID = sourceEntityID
        self.scope = scope
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            category: try container.decode(Category.self, forKey: .category),
            label: try container.decode(String.self, forKey: .label),
            shortCode: try container.decode(String.self, forKey: .shortCode),
            detail: try container.decode(String.self, forKey: .detail),
            targetInspectorSection: try container.decode(String.self, forKey: .targetInspectorSection),
            targetPaletteDestination: try container.decodeIfPresent(String.self, forKey: .targetPaletteDestination),
            isActive: try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? true,
            isBypassed: try container.decodeIfPresent(Bool.self, forKey: .isBypassed) ?? false,
            canToggleBypass: try container.decodeIfPresent(Bool.self, forKey: .canToggleBypass) ?? false,
            sourceEntityID: try container.decodeIfPresent(UUID.self, forKey: .sourceEntityID),
            scope: try container.decodeIfPresent(Scope.self, forKey: .scope)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, category, label, shortCode, detail
        case targetInspectorSection, targetPaletteDestination
        case isActive, isBypassed, canToggleBypass, sourceEntityID, scope
    }
}

/// One control sample along a speed-ramp curve in normalized source coordinates.
public struct NLESpeedRampSample: Codable, Equatable, Hashable, Sendable {
    public let sourceFraction: Double
    public let rate: Double

    public init(sourceFraction: Double, rate: Double) {
        self.sourceFraction = sourceFraction.isFinite ? min(1, max(0, sourceFraction)) : 0
        self.rate = rate.isFinite ? max(0, rate) : 1
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sourceFraction = try container.decode(Double.self, forKey: .sourceFraction)
        let rate = try container.decode(Double.self, forKey: .rate)
        self.init(sourceFraction: sourceFraction, rate: rate)
    }

    private enum CodingKeys: String, CodingKey {
        case sourceFraction, rate
    }
}

/// Compact summary of retiming applied to a video segment.
public struct NLESpeedSummary: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case constant
        case ramp
        case freeze
        case conformed
    }

    public let kind: Kind
    public let rate: Double
    public let label: String
    public let isConformed: Bool
    public let rampPoints: [NLESpeedRampSample]
    public let audioMode: String?

    public init(
        kind: Kind,
        rate: Double,
        label: String,
        isConformed: Bool = false,
        rampPoints: [NLESpeedRampSample] = [],
        audioMode: String? = nil
    ) {
        self.kind = kind
        self.rate = rate.isFinite ? max(0, rate) : 0
        self.label = label
        self.isConformed = isConformed
        self.rampPoints = rampPoints
        self.audioMode = audioMode
    }
}

/// Descriptor for asynchronous filmstrip or still thumbnail generation.
public struct NLEThumbnailRequest: Codable, Equatable, Hashable, Sendable {
    public let sourceURL: URL?
    public let sourceTimeRange: NLETimeRange
    public let isStill: Bool
    public let isFreeze: Bool
    public let freezeSourceTime: Double?
    public let cacheKey: String
    public let pictureReplacements: [PictureReplacement]

    public init(
        sourceURL: URL?,
        sourceTimeRange: NLETimeRange,
        isStill: Bool = false,
        isFreeze: Bool = false,
        freezeSourceTime: Double? = nil,
        cacheKey: String,
        pictureReplacements: [PictureReplacement] = []
    ) {
        self.sourceURL = sourceURL
        self.sourceTimeRange = sourceTimeRange
        self.isStill = isStill
        self.isFreeze = isFreeze
        self.freezeSourceTime = freezeSourceTime.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.cacheKey = cacheKey
        self.pictureReplacements = pictureReplacements
    }
}

// MARK: - Timeline Items & Lanes

public struct NLEVideoItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case clip
        case still
        case chapterCard
        case scene
        case freeze
        case gap
    }

    public let id: String
    public let segmentUUID: UUID?
    public let sectionUUID: UUID?
    public let title: String
    public let sourceURL: URL?
    public let timeRange: NLETimeRange
    public let sourceTimeRange: NLETimeRange
    public let kind: Kind
    public let thumbnailRequest: NLEThumbnailRequest?
    public let effects: [NLEEffectBadge]
    public let speedSummary: NLESpeedSummary?
    public let isSelected: Bool
    public let isLocked: Bool
    public let canTrim: Bool
    public let hasWarning: Bool
    public let hasPerShotOverride: Bool
    public let shotIndex: Int?

    public init(
        id: String,
        segmentUUID: UUID? = nil,
        sectionUUID: UUID? = nil,
        title: String,
        sourceURL: URL? = nil,
        timeRange: NLETimeRange,
        sourceTimeRange: NLETimeRange,
        kind: Kind,
        thumbnailRequest: NLEThumbnailRequest? = nil,
        effects: [NLEEffectBadge] = [],
        speedSummary: NLESpeedSummary? = nil,
        isSelected: Bool = false,
        isLocked: Bool = false,
        canTrim: Bool = true,
        hasWarning: Bool = false,
        hasPerShotOverride: Bool = false,
        shotIndex: Int? = nil
    ) {
        self.id = id
        self.segmentUUID = segmentUUID
        self.sectionUUID = sectionUUID
        self.title = title
        self.sourceURL = sourceURL
        self.timeRange = timeRange
        self.sourceTimeRange = sourceTimeRange
        self.kind = kind
        self.thumbnailRequest = thumbnailRequest
        self.effects = effects
        self.speedSummary = speedSummary
        self.isSelected = isSelected
        self.isLocked = isLocked
        self.canTrim = canTrim
        self.hasWarning = hasWarning
        self.hasPerShotOverride = hasPerShotOverride
        self.shotIndex = shotIndex
    }

    /// Effects scoped strictly to this shot (`UX-084`), ranked with time/retime badges first.
    public var shotOnlyEffects: [NLEEffectBadge] {
        let filtered = effects.filter { $0.scope == .shot }
        return filtered.sorted { lhs, rhs in
            Self.shotBadgeRank(lhs) < Self.shotBadgeRank(rhs)
        }
    }

    /// Effects scoped to the whole file (`UX-084`).
    public var fileScopedEffects: [NLEEffectBadge] {
        effects.filter { $0.scope == .file }
    }

    private static func shotBadgeRank(_ badge: NLEEffectBadge) -> Int {
        switch badge.category {
        case .retime: 0
        case .style: 1
        case .colour: 2
        case .audio: 3
        case .retouch: 4
        default: 5
        }
    }
}

public struct NLETransitionItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case cut
        case crossfade
        case dipToBlack
        case dipToWhite
        case dissolve
        case slide
        case wipe
        case whipBlur
        case zoomCut
        case flash
        case filmBurn
        case beatCut
    }

    public let id: String
    public let afterItemID: String
    public let beforeItemID: String
    public let joinTime: Double
    public let duration: Double
    public let kind: Kind
    public let kindTitle: String
    public let icon: String
    public let isEditable: Bool
    public let isSelected: Bool
    public let incomingSectionID: UUID?
    public let audioCrossfadeDuration: Double
    public let audioSplitOffset: Double
    public let wasClampedByHandles: Bool
    /// The longest this transition can be, so dragging its length stops there.
    public let maximumDuration: Double

    public init(
        id: String,
        afterItemID: String,
        beforeItemID: String,
        joinTime: Double,
        duration: Double,
        kind: Kind,
        kindTitle: String,
        icon: String,
        isEditable: Bool = false,
        isSelected: Bool = false,
        incomingSectionID: UUID? = nil,
        audioCrossfadeDuration: Double = 0,
        audioSplitOffset: Double = 0,
        wasClampedByHandles: Bool = false,
        maximumDuration: Double = TimelineTransition.durationRange.upperBound
    ) {
        self.id = id
        self.afterItemID = afterItemID
        self.beforeItemID = beforeItemID
        self.joinTime = joinTime.isFinite ? max(0, joinTime) : 0
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.kind = kind
        self.kindTitle = kindTitle
        self.icon = icon
        self.isEditable = isEditable
        self.isSelected = isSelected
        self.incomingSectionID = incomingSectionID
        self.audioCrossfadeDuration = audioCrossfadeDuration.isFinite ? max(0, audioCrossfadeDuration) : 0
        self.audioSplitOffset = audioSplitOffset.isFinite ? audioSplitOffset : 0
        self.wasClampedByHandles = wasClampedByHandles
        let range = TimelineTransition.durationRange
        self.maximumDuration = maximumDuration.isFinite
            ? min(range.upperBound, max(range.lowerBound, maximumDuration)) : range.upperBound
    }

    /// `seconds`, kept to a length this transition can play.
    public func limitedDuration(_ seconds: Double) -> Double {
        min(maximumDuration, max(TimelineTransition.durationRange.lowerBound, seconds))
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            afterItemID: try container.decode(String.self, forKey: .afterItemID),
            beforeItemID: try container.decode(String.self, forKey: .beforeItemID),
            joinTime: try container.decode(Double.self, forKey: .joinTime),
            duration: try container.decode(Double.self, forKey: .duration),
            kind: try container.decode(Kind.self, forKey: .kind),
            kindTitle: try container.decode(String.self, forKey: .kindTitle),
            icon: try container.decode(String.self, forKey: .icon),
            isEditable: try container.decodeIfPresent(Bool.self, forKey: .isEditable) ?? false,
            isSelected: try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false,
            incomingSectionID: try container.decodeIfPresent(UUID.self, forKey: .incomingSectionID),
            audioCrossfadeDuration: try container.decodeIfPresent(Double.self, forKey: .audioCrossfadeDuration) ?? 0,
            audioSplitOffset: try container.decodeIfPresent(Double.self, forKey: .audioSplitOffset) ?? 0,
            wasClampedByHandles: try container.decodeIfPresent(Bool.self, forKey: .wasClampedByHandles) ?? false,
            maximumDuration: try container.decodeIfPresent(Double.self, forKey: .maximumDuration)
                ?? TimelineTransition.durationRange.upperBound
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, afterItemID, beforeItemID, joinTime, duration, kind, kindTitle, icon
        case isEditable, isSelected, incomingSectionID, audioCrossfadeDuration, audioSplitOffset, wasClampedByHandles
        case maximumDuration
    }
}

public struct NLEOverlayItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Category: String, CaseIterable, Codable, Hashable, Sendable {
        case textOverlay
        case moment
        case beat
        case chapterCard
        case focusKeyframe
        case fxSpan
        case motionKeyframe
    }

    public let id: String
    public let entityUUID: UUID?
    public let title: String
    public let detail: String?
    public let timeRange: NLETimeRange
    public let anchorTime: Double?
    public let category: Category
    public let isSelected: Bool
    public let isSuggested: Bool
    public let isClipped: Bool
    public let isEnabled: Bool

    public init(
        id: String,
        entityUUID: UUID? = nil,
        title: String,
        detail: String? = nil,
        timeRange: NLETimeRange,
        anchorTime: Double? = nil,
        category: Category,
        isSelected: Bool = false,
        isSuggested: Bool = false,
        isClipped: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.entityUUID = entityUUID
        self.title = title
        self.detail = detail
        self.timeRange = timeRange
        self.anchorTime = anchorTime.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.category = category
        self.isSelected = isSelected
        self.isSuggested = isSuggested
        self.isClipped = isClipped
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            entityUUID: try container.decodeIfPresent(UUID.self, forKey: .entityUUID),
            title: try container.decode(String.self, forKey: .title),
            detail: try container.decodeIfPresent(String.self, forKey: .detail),
            timeRange: try container.decode(NLETimeRange.self, forKey: .timeRange),
            anchorTime: try container.decodeIfPresent(Double.self, forKey: .anchorTime),
            category: try container.decode(Category.self, forKey: .category),
            isSelected: try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false,
            isSuggested: try container.decodeIfPresent(Bool.self, forKey: .isSuggested) ?? false,
            isClipped: try container.decodeIfPresent(Bool.self, forKey: .isClipped) ?? false,
            isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, entityUUID, title, detail, timeRange, anchorTime, category
        case isSelected, isSuggested, isClipped, isEnabled
    }
}

public struct NLEAudioEnvelopePoint: Codable, Equatable, Hashable, Sendable {
    public let time: Double
    public let gainLinear: Double

    public init(time: Double, gainLinear: Double) {
        self.time = time.isFinite ? max(0, time) : 0
        self.gainLinear = gainLinear.isFinite ? max(0, gainLinear) : 0
    }
}

/// Per-shot volume span projected onto a single-clip audio lane (Plan 140 Stage 3).
public struct NLEShotVolumeSpan: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let shotID: UUID
    public let timeRange: NLETimeRange
    public let gainDB: Double
    /// `nil` when the shot's volume can be changed; otherwise the reason it cannot.
    public let disabledReason: String?
    /// Short shot title (`"Shot 2"`), used in the readout and status hint.
    public let shotTitle: String
    /// VoiceOver label (`"Shot 2 volume"`).
    public let spokenName: String
    public let isSelected: Bool

    public var id: UUID { shotID }
    public var isEditable: Bool { disabledReason == nil }

    public init(
        shotID: UUID,
        timeRange: NLETimeRange,
        gainDB: Double = 0,
        disabledReason: String? = nil,
        shotTitle: String,
        spokenName: String? = nil,
        isSelected: Bool = false
    ) {
        self.shotID = shotID
        self.timeRange = timeRange
        self.gainDB = NLEShotVolumeGeometry.roundedGainDB(gainDB)
        self.disabledReason = disabledReason
        self.shotTitle = shotTitle
        self.spokenName = spokenName ?? "\(shotTitle) volume"
        self.isSelected = isSelected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let title = try container.decode(String.self, forKey: .shotTitle)
        self.init(
            shotID: try container.decode(UUID.self, forKey: .shotID),
            timeRange: try container.decode(NLETimeRange.self, forKey: .timeRange),
            gainDB: try container.decodeIfPresent(Double.self, forKey: .gainDB) ?? 0,
            disabledReason: try container.decodeIfPresent(String.self, forKey: .disabledReason),
            shotTitle: title,
            spokenName: try container.decodeIfPresent(String.self, forKey: .spokenName) ?? "\(title) volume",
            isSelected: try container.decodeIfPresent(Bool.self, forKey: .isSelected) ?? false
        )
    }

    private enum CodingKeys: String, CodingKey {
        case shotID, timeRange, gainDB, disabledReason, shotTitle, spokenName, isSelected
    }
}

public struct NLEAudioItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let timeRange: NLETimeRange
    public let waveformSamples: [Float]
    public let secondaryWaveformSamples: [Float]
    public let channelCount: Int
    public let gainEnvelope: [NLEAudioEnvelopePoint]
    public let shotVolumes: [NLEShotVolumeSpan]
    public let fadeIn: Double
    public let fadeOut: Double
    public let ducked: Bool
    public let isMuted: Bool
    public let isLeftMuted: Bool
    public let isRightMuted: Bool
    public let isRemoved: Bool
    public let statusMessage: String?
    public let effects: [NLEEffectBadge]

    public init(
        id: String,
        title: String,
        timeRange: NLETimeRange,
        waveformSamples: [Float] = [],
        secondaryWaveformSamples: [Float] = [],
        channelCount: Int = 0,
        gainEnvelope: [NLEAudioEnvelopePoint] = [],
        shotVolumes: [NLEShotVolumeSpan] = [],
        fadeIn: Double = 0,
        fadeOut: Double = 0,
        ducked: Bool = false,
        isMuted: Bool = false,
        isLeftMuted: Bool = false,
        isRightMuted: Bool = false,
        isRemoved: Bool = false,
        statusMessage: String? = nil,
        effects: [NLEEffectBadge] = []
    ) {
        self.id = id
        self.title = title
        self.timeRange = timeRange
        self.waveformSamples = waveformSamples.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
        self.secondaryWaveformSamples = secondaryWaveformSamples.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
        self.channelCount = max(0, channelCount)
        self.gainEnvelope = gainEnvelope
        self.shotVolumes = shotVolumes
        self.fadeIn = fadeIn.isFinite ? max(0, fadeIn) : 0
        self.fadeOut = fadeOut.isFinite ? max(0, fadeOut) : 0
        self.ducked = ducked
        self.isMuted = isMuted
        self.isLeftMuted = isLeftMuted
        self.isRightMuted = isRightMuted
        self.isRemoved = isRemoved
        self.statusMessage = statusMessage
        self.effects = effects
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            title: try container.decode(String.self, forKey: .title),
            timeRange: try container.decode(NLETimeRange.self, forKey: .timeRange),
            waveformSamples: try container.decodeIfPresent([Float].self, forKey: .waveformSamples) ?? [],
            secondaryWaveformSamples: try container.decodeIfPresent([Float].self, forKey: .secondaryWaveformSamples) ?? [],
            channelCount: try container.decodeIfPresent(Int.self, forKey: .channelCount) ?? 0,
            gainEnvelope: try container.decodeIfPresent([NLEAudioEnvelopePoint].self, forKey: .gainEnvelope) ?? [],
            shotVolumes: try container.decodeIfPresent([NLEShotVolumeSpan].self, forKey: .shotVolumes) ?? [],
            fadeIn: try container.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0,
            fadeOut: try container.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0,
            ducked: try container.decodeIfPresent(Bool.self, forKey: .ducked) ?? false,
            isMuted: try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false,
            isLeftMuted: try container.decodeIfPresent(Bool.self, forKey: .isLeftMuted) ?? false,
            isRightMuted: try container.decodeIfPresent(Bool.self, forKey: .isRightMuted) ?? false,
            isRemoved: try container.decodeIfPresent(Bool.self, forKey: .isRemoved) ?? false,
            statusMessage: try container.decodeIfPresent(String.self, forKey: .statusMessage),
            effects: try container.decodeIfPresent([NLEEffectBadge].self, forKey: .effects) ?? []
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, timeRange, waveformSamples, secondaryWaveformSamples, channelCount
        case gainEnvelope, shotVolumes, fadeIn, fadeOut, ducked, isMuted, isLeftMuted, isRightMuted
        case isRemoved, statusMessage, effects
    }
}

public enum NLETimelineItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    case video(NLEVideoItem)
    case overlay(NLEOverlayItem)
    case audio(NLEAudioItem)

    public var id: String {
        switch self {
        case .video(let item): item.id
        case .overlay(let item): item.id
        case .audio(let item): item.id
        }
    }

    public var timeRange: NLETimeRange {
        switch self {
        case .video(let item): item.timeRange
        case .overlay(let item): item.timeRange
        case .audio(let item): item.timeRange
        }
    }
}

public struct NLELane: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case moments
        case overlays
        case video
        case audio
        case music
        case keyframes
        case scenes
    }

    public enum HeightClass: String, CaseIterable, Codable, Hashable, Sendable {
        case compact
        case standard
        case expanded
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let heightClass: HeightClass
    public let items: [NLETimelineItem]
    public let joins: [NLETransitionItem]
    public let isVisible: Bool

    public init(
        id: String,
        kind: Kind,
        title: String,
        heightClass: HeightClass = .compact,
        items: [NLETimelineItem] = [],
        joins: [NLETransitionItem] = [],
        isVisible: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.heightClass = heightClass
        self.items = items
        self.joins = joins
        self.isVisible = isVisible
    }
}

/// Pure, immutable projection of any timeline-aware surface for rendering and CLI inspection.
public struct NLETimelineSnapshot: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    public let version: Int
    public let totalDuration: Double
    public let playheadTime: Double
    public let frameRate: Double
    public let beatGrid: [Double]?
    public let lanes: [NLELane]
    public let capabilities: NLETimelineCapabilities
    public let suggestedCutTimes: [Double]
    public let activeEffectSummary: [NLEEffectBadge]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        version: Int = 1,
        totalDuration: Double,
        playheadTime: Double = 0,
        frameRate: Double = 30,
        beatGrid: [Double]? = nil,
        lanes: [NLELane] = [],
        capabilities: NLETimelineCapabilities = .singleClipVideo,
        suggestedCutTimes: [Double] = [],
        activeEffectSummary: [NLEEffectBadge] = []
    ) {
        let safeDuration = totalDuration.isFinite ? max(0, totalDuration) : 0
        let safePlayhead = playheadTime.isFinite ? min(safeDuration, max(0, playheadTime)) : 0
        let safeFPS = frameRate.isFinite && frameRate > 0 ? frameRate : 30
        self.schemaVersion = schemaVersion
        self.version = version
        self.totalDuration = safeDuration
        self.playheadTime = safePlayhead
        self.frameRate = safeFPS
        self.beatGrid = beatGrid?.filter(\.isFinite)
        self.lanes = lanes
        self.capabilities = capabilities
        self.suggestedCutTimes = suggestedCutTimes.filter(\.isFinite)
        self.activeEffectSummary = activeEffectSummary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion,
            version: try container.decodeIfPresent(Int.self, forKey: .version) ?? 1,
            totalDuration: try container.decode(Double.self, forKey: .totalDuration),
            playheadTime: try container.decodeIfPresent(Double.self, forKey: .playheadTime) ?? 0,
            frameRate: try container.decodeIfPresent(Double.self, forKey: .frameRate) ?? 30,
            beatGrid: try container.decodeIfPresent([Double].self, forKey: .beatGrid),
            lanes: try container.decodeIfPresent([NLELane].self, forKey: .lanes) ?? [],
            capabilities: try container.decodeIfPresent(NLETimelineCapabilities.self, forKey: .capabilities) ?? .singleClipVideo,
            suggestedCutTimes: try container.decodeIfPresent([Double].self, forKey: .suggestedCutTimes) ?? [],
            activeEffectSummary: try container.decodeIfPresent([NLEEffectBadge].self, forKey: .activeEffectSummary) ?? []
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, version, totalDuration, playheadTime, frameRate
        case beatGrid, lanes, capabilities, suggestedCutTimes, activeEffectSummary
    }

    public var videoItems: [NLEVideoItem] {
        lanes.flatMap { lane in
            lane.items.compactMap { item in
                if case .video(let video) = item { return video }
                return nil
            }
        }
    }

    public var transitions: [NLETransitionItem] {
        lanes.flatMap(\.joins)
    }

    public var visibleLanes: [NLELane] {
        lanes.filter(\.isVisible)
    }

    public func lane(for kind: NLELane.Kind) -> NLELane? {
        lanes.first { $0.kind == kind }
    }

    /// Deduplicated file-wide effects for the single-clip Video lane head (`UX-084`), preserving
    /// top-first Style Layers order.
    public var fileWideEffects: [NLEEffectBadge] {
        activeEffectSummary.filter { $0.scope == .file }
    }
}

// MARK: - Typed Interaction Layer

public enum NLETrimEdge: String, CaseIterable, Codable, Hashable, Sendable {
    case leading
    case trailing
}

public enum NLEScrubPhase: String, CaseIterable, Codable, Hashable, Sendable {
    case began
    case changed
    case ended
}

public enum NLEShotVolumePhase: String, CaseIterable, Codable, Hashable, Sendable {
    case began
    case changed
    case ended
    case cancelled
}

public enum NLETimelineAction: Equatable, Hashable, Sendable {
    case selectItem(id: String?)
    case deleteItem(id: String)
    case selectTransition(id: String?)
    case selectEffectBadge(itemID: String, badge: NLEEffectBadge, toggleBypass: Bool)
    case scrub(time: Double, phase: NLEScrubPhase)
    case setShotVolume(shotID: UUID, gainDB: Double, phase: NLEShotVolumePhase)
    case trimEdge(id: String, edge: NLETrimEdge, deltaSeconds: Double)
    case resizeTransition(id: String, duration: Double)
    case reorderItem(fromIndex: Int, toIndex: Int)
    case splitAtPlayhead
    case splitAtTime(Double)
    case selectSuggestedCut(time: Double)
    case removeCut(joinID: String)
    case closeGap(id: String)
    case moveOverlay(id: String, deltaSeconds: Double)
    case trimOverlay(id: String, edge: NLETrimEdge, deltaSeconds: Double)
}

/// Typed interaction callbacks routed by `NLETimelineView` to the owning workspace.
public protocol NLETimelineInteraction: Sendable {
    func selectItem(id: String?)
    func deleteItem(id: String)
    func selectTransition(id: String?)
    func selectEffectBadge(itemID: String, badge: NLEEffectBadge, toggleBypass: Bool)
    func scrub(to time: Double, phase: NLEScrubPhase)
    func setShotVolume(shotID: UUID, gainDB: Double, phase: NLEShotVolumePhase)
    func trimEdge(id: String, edge: NLETrimEdge, delta: Double)
    func resizeTransition(id: String, duration: Double)
    func reorderItem(from fromIndex: Int, to toIndex: Int)
    func splitAtPlayhead()
    func split(at time: Double)
    func selectSuggestedCut(at time: Double)
    func removeCut(joinID: String)
    func closeGap(id: String)
    func moveOverlay(id: String, delta: Double)
    func trimOverlay(id: String, edge: NLETrimEdge, delta: Double)
}

public extension NLETimelineInteraction {
    func selectItem(id: String?) {}
    func deleteItem(id: String) {}
    func selectTransition(id: String?) {}
    func selectEffectBadge(itemID: String, badge: NLEEffectBadge, toggleBypass: Bool) {}
    func scrub(to time: Double, phase: NLEScrubPhase) {}
    func setShotVolume(shotID: UUID, gainDB: Double, phase: NLEShotVolumePhase) {}
    func trimEdge(id: String, edge: NLETrimEdge, delta: Double) {}
    func resizeTransition(id: String, duration: Double) {}
    func reorderItem(from fromIndex: Int, to toIndex: Int) {}
    func splitAtPlayhead() {}
    func split(at time: Double) {}
    func selectSuggestedCut(at time: Double) {}
    func removeCut(joinID: String) {}
    func closeGap(id: String) {}
    func moveOverlay(id: String, delta: Double) {}
    func trimOverlay(id: String, edge: NLETrimEdge, delta: Double) {}
}

/// Closure-backed `NLETimelineInteraction` adapter supporting both protocol calls and action dispatch.
public struct NLETimelineActionHandler: NLETimelineInteraction, Sendable {
    public var onSelectItem: (@Sendable (String?) -> Void)?
    public var onDeleteItem: (@Sendable (String) -> Void)?
    public var onSelectTransition: (@Sendable (String?) -> Void)?
    public var onSelectEffectBadge: (@Sendable (String, NLEEffectBadge, Bool) -> Void)?
    public var onScrub: (@Sendable (Double, NLEScrubPhase) -> Void)?
    public var onSetShotVolume: (@Sendable (UUID, Double, NLEShotVolumePhase) -> Void)?
    public var onTrimEdge: (@Sendable (String, NLETrimEdge, Double) -> Void)?
    public var onResizeTransition: (@Sendable (String, Double) -> Void)?
    public var onReorderItem: (@Sendable (Int, Int) -> Void)?
    public var onSplitAtPlayhead: (@Sendable () -> Void)?
    public var onSplitAtTime: (@Sendable (Double) -> Void)?
    public var onSelectSuggestedCut: (@Sendable (Double) -> Void)?
    public var onRemoveCut: (@Sendable (String) -> Void)?
    public var onRemoveTransition: (@Sendable (String) -> Void)?
    public var onCloseGap: (@Sendable (String) -> Void)?
    public var onMoveOverlay: (@Sendable (String, Double) -> Void)?
    public var onTrimOverlay: (@Sendable (String, NLETrimEdge, Double) -> Void)?

    public init(
        onSelectItem: (@Sendable (String?) -> Void)? = nil,
        onDeleteItem: (@Sendable (String) -> Void)? = nil,
        onSelectTransition: (@Sendable (String?) -> Void)? = nil,
        onSelectEffectBadge: (@Sendable (String, NLEEffectBadge, Bool) -> Void)? = nil,
        onScrub: (@Sendable (Double, NLEScrubPhase) -> Void)? = nil,
        onSetShotVolume: (@Sendable (UUID, Double, NLEShotVolumePhase) -> Void)? = nil,
        onTrimEdge: (@Sendable (String, NLETrimEdge, Double) -> Void)? = nil,
        onResizeTransition: (@Sendable (String, Double) -> Void)? = nil,
        onReorderItem: (@Sendable (Int, Int) -> Void)? = nil,
        onSplitAtPlayhead: (@Sendable () -> Void)? = nil,
        onSplitAtTime: (@Sendable (Double) -> Void)? = nil,
        onSelectSuggestedCut: (@Sendable (Double) -> Void)? = nil,
        onRemoveCut: (@Sendable (String) -> Void)? = nil,
        onRemoveTransition: (@Sendable (String) -> Void)? = nil,
        onCloseGap: (@Sendable (String) -> Void)? = nil,
        onMoveOverlay: (@Sendable (String, Double) -> Void)? = nil,
        onTrimOverlay: (@Sendable (String, NLETrimEdge, Double) -> Void)? = nil
    ) {
        self.onSelectItem = onSelectItem
        self.onDeleteItem = onDeleteItem
        self.onSelectTransition = onSelectTransition
        self.onSelectEffectBadge = onSelectEffectBadge
        self.onScrub = onScrub
        self.onSetShotVolume = onSetShotVolume
        self.onTrimEdge = onTrimEdge
        self.onResizeTransition = onResizeTransition
        self.onReorderItem = onReorderItem
        self.onSplitAtPlayhead = onSplitAtPlayhead
        self.onSplitAtTime = onSplitAtTime
        self.onSelectSuggestedCut = onSelectSuggestedCut
        self.onRemoveCut = onRemoveCut
        self.onRemoveTransition = onRemoveTransition
        self.onCloseGap = onCloseGap
        self.onMoveOverlay = onMoveOverlay
        self.onTrimOverlay = onTrimOverlay
    }

    public func selectItem(id: String?) { onSelectItem?(id) }
    public func deleteItem(id: String) { onDeleteItem?(id) }
    public func selectTransition(id: String?) { onSelectTransition?(id) }
    public func selectEffectBadge(itemID: String, badge: NLEEffectBadge, toggleBypass: Bool) {
        onSelectEffectBadge?(itemID, badge, toggleBypass)
    }
    public func scrub(to time: Double, phase: NLEScrubPhase) { onScrub?(time, phase) }
    public func setShotVolume(shotID: UUID, gainDB: Double, phase: NLEShotVolumePhase) {
        onSetShotVolume?(shotID, gainDB, phase)
    }
    public func trimEdge(id: String, edge: NLETrimEdge, delta: Double) { onTrimEdge?(id, edge, delta) }
    public func resizeTransition(id: String, duration: Double) { onResizeTransition?(id, duration) }
    public func reorderItem(from fromIndex: Int, to toIndex: Int) { onReorderItem?(fromIndex, toIndex) }
    public func splitAtPlayhead() { onSplitAtPlayhead?() }
    public func split(at time: Double) { onSplitAtTime?(time) }
    public func selectSuggestedCut(at time: Double) { onSelectSuggestedCut?(time) }
    public func removeCut(joinID: String) { onRemoveCut?(joinID) }
    public func removeTransition(joinID: String) { onRemoveTransition?(joinID) }
    public func closeGap(id: String) { onCloseGap?(id) }
    public func moveOverlay(id: String, delta: Double) { onMoveOverlay?(id, delta) }
    public func trimOverlay(id: String, edge: NLETrimEdge, delta: Double) { onTrimOverlay?(id, edge, delta) }

    public func dispatch(_ action: NLETimelineAction) {
        switch action {
        case .selectItem(let id):
            selectItem(id: id)
        case .deleteItem(let id):
            deleteItem(id: id)
        case .selectTransition(let id):
            selectTransition(id: id)
        case .selectEffectBadge(let itemID, let badge, let toggleBypass):
            selectEffectBadge(itemID: itemID, badge: badge, toggleBypass: toggleBypass)
        case .scrub(let time, let phase):
            scrub(to: time, phase: phase)
        case .setShotVolume(let shotID, let gainDB, let phase):
            setShotVolume(shotID: shotID, gainDB: gainDB, phase: phase)
        case .trimEdge(let id, let edge, let deltaSeconds):
            trimEdge(id: id, edge: edge, delta: deltaSeconds)
        case .resizeTransition(let id, let duration):
            resizeTransition(id: id, duration: duration)
        case .reorderItem(let fromIndex, let toIndex):
            reorderItem(from: fromIndex, to: toIndex)
        case .splitAtPlayhead:
            splitAtPlayhead()
        case .splitAtTime(let time):
            split(at: time)
        case .selectSuggestedCut(let time):
            selectSuggestedCut(at: time)
        case .removeCut(let joinID):
            removeCut(joinID: joinID)
        case .closeGap(let id):
            closeGap(id: id)
        case .moveOverlay(let id, let deltaSeconds):
            moveOverlay(id: id, delta: deltaSeconds)
        case .trimOverlay(let id, let edge, let deltaSeconds):
            trimOverlay(id: id, edge: edge, delta: deltaSeconds)
        }
    }
}

// MARK: - Geometry, Ruler Ticks, Snapping & Hit Testing

public struct NLERulerTick: Codable, Equatable, Hashable, Sendable {
    public let time: Double
    public let isMajor: Bool
    public let label: String?

    public init(time: Double, isMajor: Bool, label: String? = nil) {
        self.time = time.isFinite ? max(0, time) : 0
        self.isMajor = isMajor
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            time: try container.decode(Double.self, forKey: .time),
            isMajor: try container.decode(Bool.self, forKey: .isMajor),
            label: try container.decodeIfPresent(String.self, forKey: .label)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case time, isMajor, label
    }
}

public struct NLESnapTarget: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Hashable, Sendable {
        case cut
        case moment
        case overlay
        case beat
        case playhead
        case itemEdge
    }

    public let time: Double
    public let kind: Kind
    public let label: String?

    public init(time: Double, kind: Kind, label: String? = nil) {
        self.time = time.isFinite ? max(0, time) : 0
        self.kind = kind
        self.label = label
    }
}

public struct NLESnapResult: Codable, Equatable, Hashable, Sendable {
    public let snappedTime: Double
    public let target: NLESnapTarget
    /// Signed offset `snappedTime - inputTime` in seconds.
    public let deltaSeconds: Double

    public init(snappedTime: Double, target: NLESnapTarget, deltaSeconds: Double) {
        self.snappedTime = snappedTime
        self.target = target
        self.deltaSeconds = deltaSeconds
    }
}

public enum NLEHitTarget: Equatable, Hashable, Sendable {
    case transition(id: String)
    case trimHandle(itemID: String, edge: NLETrimEdge)
    case effectBadge(itemID: String, badgeID: String)
    case videoItem(id: String)
    case background
}

/// Pure, deterministic coordinate, zoom, ruler, snapping, and hit-test math for `NLETimelineView`.
public enum NLETimelineGeometry {
    public static let absoluteMinPixelsPerSecond: Double = 0.1
    public static let maxPixelsPerSecond: Double = 600.0
    public static let absoluteMaxPixelsPerSecond: Double = 100_000.0
    public static let defaultZoomFactor: Double = 1.35
    public static let defaultSnapThresholdPoints: Double = 8.0
    public static let defaultMinimumTrimItemWidth: Double = 28.0
    private static let maxRulerSeconds: Double = 86_400.0 * 365.0

    // MARK: Zoom Bounds

    public static func fitPixelsPerSecond(duration: Double, viewportWidth: Double) -> Double {
        guard duration.isFinite, duration > 0, viewportWidth.isFinite, viewportWidth > 0 else {
            return absoluteMinPixelsPerSecond
        }
        let raw = viewportWidth / duration
        guard raw.isFinite else { return absoluteMaxPixelsPerSecond }
        return min(absoluteMaxPixelsPerSecond, max(absoluteMinPixelsPerSecond, raw))
    }

    public static func minPixelsPerSecond(duration: Double, viewportWidth: Double) -> Double {
        fitPixelsPerSecond(duration: duration, viewportWidth: viewportWidth)
    }

    public static func maxPixelsPerSecond(
        duration: Double,
        viewportWidth: Double,
        frameRate: Double = 30.0
    ) -> Double {
        let safeFPS = frameRate.isFinite && frameRate > 0 ? frameRate : 30.0
        let fit = fitPixelsPerSecond(duration: duration, viewportWidth: viewportWidth)
        let fitBound = (fit * 64.0).isFinite ? fit * 64.0 : absoluteMaxPixelsPerSecond
        let frameBound = (safeFPS * 80.0).isFinite ? safeFPS * 80.0 : absoluteMaxPixelsPerSecond
        return min(absoluteMaxPixelsPerSecond, max(maxPixelsPerSecond, max(fitBound, frameBound)))
    }

    public static func clampPixelsPerSecond(
        _ value: Double,
        duration: Double,
        viewportWidth: Double,
        frameRate: Double = 30.0
    ) -> Double {
        let lower = minPixelsPerSecond(duration: duration, viewportWidth: viewportWidth)
        let upper = max(lower, maxPixelsPerSecond(duration: duration, viewportWidth: viewportWidth, frameRate: frameRate))
        guard value.isFinite else { return lower }
        return min(upper, max(lower, value))
    }

    public static func zoomIn(
        _ pixelsPerSecond: Double,
        duration: Double,
        viewportWidth: Double,
        factor: Double = defaultZoomFactor,
        frameRate: Double = 30.0
    ) -> Double {
        let safeFactor = factor.isFinite && factor > 1 ? factor : defaultZoomFactor
        let base = clampPixelsPerSecond(
            pixelsPerSecond,
            duration: duration,
            viewportWidth: viewportWidth,
            frameRate: frameRate
        )
        let scaled = (base * safeFactor).isFinite ? base * safeFactor : absoluteMaxPixelsPerSecond
        return clampPixelsPerSecond(
            scaled,
            duration: duration,
            viewportWidth: viewportWidth,
            frameRate: frameRate
        )
    }

    public static func zoomOut(
        _ pixelsPerSecond: Double,
        duration: Double,
        viewportWidth: Double,
        factor: Double = defaultZoomFactor,
        frameRate: Double = 30.0
    ) -> Double {
        let safeFactor = factor.isFinite && factor > 1 ? factor : defaultZoomFactor
        let base = clampPixelsPerSecond(
            pixelsPerSecond,
            duration: duration,
            viewportWidth: viewportWidth,
            frameRate: frameRate
        )
        return clampPixelsPerSecond(
            base / safeFactor,
            duration: duration,
            viewportWidth: viewportWidth,
            frameRate: frameRate
        )
    }

    public static func contentWidth(duration: Double, pixelsPerSecond: Double, viewportWidth: Double) -> Double {
        let safeViewport = viewportWidth.isFinite && viewportWidth > 0 ? viewportWidth : 0
        let safeDuration = duration.isFinite && duration > 0 ? duration : 0
        let safePPS = pixelsPerSecond.isFinite && pixelsPerSecond > 0 ? pixelsPerSecond : 0
        let product = safeDuration * safePPS
        guard product.isFinite else { return max(safeViewport, Double.greatestFiniteMagnitude) }
        return max(safeViewport, product)
    }

    // MARK: Time <-> Pixel Math

    public static func snapToPixel(_ value: Double, displayScale: Double = 2.0) -> Double {
        guard value.isFinite else { return 0 }
        let scale = displayScale.isFinite && displayScale >= 1 ? displayScale : 1.0
        let scaled = value * scale
        guard scaled.isFinite else { return value }
        return scaled.rounded() / scale
    }

    public static func x(forTime time: Double, pixelsPerSecond: Double, displayScale: Double = 2.0) -> Double {
        let safeTime = time.isFinite ? max(0, time) : 0
        let safePPS = pixelsPerSecond.isFinite && pixelsPerSecond > 0 ? pixelsPerSecond : 0
        let product = safeTime * safePPS
        guard product.isFinite else { return 0 }
        return snapToPixel(product, displayScale: displayScale)
    }

    public static func time(forX x: Double, pixelsPerSecond: Double, duration: Double) -> Double {
        guard x.isFinite, pixelsPerSecond.isFinite, pixelsPerSecond > 0 else { return 0 }
        let safeDuration = duration.isFinite && duration > 0 ? duration : 0
        let raw = x / pixelsPerSecond
        guard raw.isFinite else { return x > 0 ? safeDuration : 0 }
        return min(safeDuration, max(0, raw))
    }

    public static func rect(
        for range: NLETimeRange,
        pixelsPerSecond: Double,
        height: Double,
        y: Double = 0,
        displayScale: Double = 2.0
    ) -> CGRect {
        let minX = x(forTime: range.start, pixelsPerSecond: pixelsPerSecond, displayScale: displayScale)
        let maxX = x(forTime: range.end, pixelsPerSecond: pixelsPerSecond, displayScale: displayScale)
        let safeY = y.isFinite ? snapToPixel(y, displayScale: displayScale) : 0
        let safeHeight = height.isFinite && height > 0 ? height : 0
        return CGRect(x: minX, y: safeY, width: max(0, maxX - minX), height: safeHeight)
    }

    public static func scrollOffsetPreservingAnchor(
        anchorTime: Double,
        viewportAnchorX: Double,
        newPixelsPerSecond: Double,
        contentWidth: Double,
        viewportWidth: Double
    ) -> Double {
        guard anchorTime.isFinite, viewportAnchorX.isFinite,
              newPixelsPerSecond.isFinite, newPixelsPerSecond > 0 else {
            return 0
        }
        let safeContent = contentWidth.isFinite ? max(0, contentWidth) : 0
        let safeViewport = viewportWidth.isFinite ? max(0, viewportWidth) : 0
        let maxOffset = max(0, safeContent - safeViewport)
        let scaled = max(0, anchorTime) * newPixelsPerSecond
        guard scaled.isFinite else { return maxOffset }
        let desired = scaled - viewportAnchorX
        guard desired.isFinite else { return desired > 0 ? maxOffset : 0 }
        return min(maxOffset, max(0, desired))
    }

    public static func scrollOffsetToKeepPlayheadVisible(
        playheadTime: Double,
        currentScrollOffset: Double,
        pixelsPerSecond: Double,
        contentWidth: Double,
        viewportWidth: Double,
        margin: Double = 24.0
    ) -> Double {
        let safeContent = contentWidth.isFinite ? max(0, contentWidth) : 0
        let safeViewport = viewportWidth.isFinite ? max(0, viewportWidth) : 0
        let maxOffset = max(0, safeContent - safeViewport)
        let clampedCurrent = currentScrollOffset.isFinite ? min(maxOffset, max(0, currentScrollOffset)) : 0
        guard playheadTime.isFinite, pixelsPerSecond.isFinite, pixelsPerSecond > 0, safeViewport > 0 else {
            return clampedCurrent
        }
        let safeMargin = margin.isFinite ? min(safeViewport * 0.4, max(0, margin)) : 0
        let playheadX = max(0, playheadTime) * pixelsPerSecond
        guard playheadX.isFinite else { return maxOffset }
        let visibleMin = clampedCurrent + safeMargin
        let visibleMax = clampedCurrent + safeViewport - safeMargin
        if playheadX < visibleMin {
            return min(maxOffset, max(0, playheadX - safeMargin))
        }
        if playheadX > visibleMax {
            return min(maxOffset, max(0, playheadX - (safeViewport - safeMargin)))
        }
        return clampedCurrent
    }

    // MARK: Adaptive Ruler Ticks

    private struct RulerCandidate {
        let step: Double
        let minorSubdivisions: Int
        let isFrameStep: Bool
    }

    public static func rulerTicks(
        duration: Double,
        frameRate: Double,
        pixelsPerSecond: Double,
        visibleRange: NLETimeRange? = nil
    ) -> [NLERulerTick] {
        guard duration.isFinite, duration > 0, pixelsPerSecond.isFinite, pixelsPerSecond > 0 else {
            return []
        }
        let boundedDuration = min(duration, Self.maxRulerSeconds)
        let fps = frameRate.isFinite && frameRate > 0 ? min(1_000_000.0, max(1e-4, frameRate)) : 30.0
        let frameStep = 1.0 / fps
        let candidates: [RulerCandidate] = [
            RulerCandidate(step: frameStep, minorSubdivisions: 1, isFrameStep: true),
            RulerCandidate(step: 0.1, minorSubdivisions: 2, isFrameStep: false),
            RulerCandidate(step: 0.25, minorSubdivisions: 5, isFrameStep: false),
            RulerCandidate(step: 0.5, minorSubdivisions: 5, isFrameStep: false),
            RulerCandidate(step: 1.0, minorSubdivisions: 4, isFrameStep: false),
            RulerCandidate(step: 2.0, minorSubdivisions: 4, isFrameStep: false),
            RulerCandidate(step: 5.0, minorSubdivisions: 5, isFrameStep: false),
            RulerCandidate(step: 10.0, minorSubdivisions: 5, isFrameStep: false),
            RulerCandidate(step: 30.0, minorSubdivisions: 6, isFrameStep: false),
            RulerCandidate(step: 60.0, minorSubdivisions: 6, isFrameStep: false),
            RulerCandidate(step: 300.0, minorSubdivisions: 5, isFrameStep: false),
        ].sorted { lhs, rhs in
            if abs(lhs.step - rhs.step) > 1e-12 { return lhs.step < rhs.step }
            return lhs.isFrameStep && !rhs.isFrameStep
        }

        // Target ~70-140 pt major tick spacing.
        var chosen = candidates.last!
        for index in candidates.indices {
            let candidate = candidates[index]
            let spacing = candidate.step * pixelsPerSecond
            if spacing >= 70.0 {
                if spacing > 140.0, index > 0 {
                    let previous = candidates[index - 1]
                    let previousSpacing = previous.step * pixelsPerSecond
                    // An 11 pt "00:00:00" label is about 56 pt wide with its margin.
                    if previousSpacing >= 60.0 {
                        chosen = previous
                        break
                    }
                }
                chosen = candidate
                break
            }
        }

        let bounds = NLETimeRange(start: 0, end: boundedDuration)
        let activeRange = visibleRange?.clamped(to: bounds) ?? bounds
        let subdivisions: Int
        if chosen.minorSubdivisions > 1,
           (chosen.step / Double(chosen.minorSubdivisions)) * pixelsPerSecond >= 8.0 {
            subdivisions = chosen.minorSubdivisions
        } else {
            subdivisions = 1
        }
        let minorStep = chosen.step / Double(subdivisions)
        guard minorStep.isFinite, minorStep > 0 else { return [] }

        let maxIndex = Double(Int.max / 4)
        let rawFirst = floor((activeRange.start - 1e-9) / minorStep)
        let rawLast = ceil((activeRange.end + 1e-9) / minorStep)
        guard rawFirst.isFinite, rawLast.isFinite else { return [] }
        let firstIndex = Int(min(maxIndex, max(0, rawFirst)))
        let lastIndex = max(firstIndex, Int(min(maxIndex, max(0, rawLast))))
        let maxTicks = 4_000
        let boundedLast = min(lastIndex, firstIndex + maxTicks)

        var ticks: [NLERulerTick] = []
        ticks.reserveCapacity(boundedLast - firstIndex + 1)
        for index in firstIndex...boundedLast {
            let time = Double(index) * minorStep
            guard time >= activeRange.start - 1e-9, time <= activeRange.end + 1e-9 else { continue }
            let clampedTime = min(boundedDuration, max(0, time))
            let isMajor = (index % subdivisions) == 0
            let label = isMajor ? formatRulerLabel(time: clampedTime, step: chosen.step, frameRate: fps, isFrameStep: chosen.isFrameStep) : nil
            ticks.append(NLERulerTick(time: clampedTime, isMajor: isMajor, label: label))
        }
        return ticks
    }

    /// The transport shows `M:SS.t`, so the ruler writes minutes the same way: `M:SS`, `M:SS.t` for a step under a
    /// second, `M:SS.cc` where a tenth would round, and `M:SS:FF` at frame level.
    public static func formatRulerLabel(
        time: Double,
        step: Double,
        frameRate: Double = 30.0,
        isFrameStep: Bool? = nil
    ) -> String {
        let safeTime = time.isFinite ? min(Self.maxRulerSeconds, max(0, time)) : 0
        let fps = frameRate.isFinite && frameRate > 0 ? min(1_000_000.0, max(1e-4, frameRate)) : 30.0
        let frameStep = 1.0 / fps
        let frameMode = isFrameStep ?? (step.isFinite && step <= frameStep + 1e-6)
        let posix = Locale(identifier: "en_US_POSIX")
        if frameMode {
            let fpsInt = max(1, Int(fps.rounded()))
            let rawFrames = (safeTime * fps).rounded()
            let totalFrames = rawFrames.isFinite ? Int(min(Double(Int.max / 2), max(0, rawFrames))) : 0
            let frame = totalFrames % fpsInt
            let totalSeconds = totalFrames / fpsInt
            let minutes = totalSeconds / 60
            let seconds = totalSeconds % 60
            return String(format: "%d:%02d:%02d", locale: posix, minutes, seconds, frame)
        }
        if step.isFinite, step < 1.0 {
            let rawCentiseconds = (safeTime * 100.0).rounded()
            let totalCentiseconds = rawCentiseconds.isFinite ? Int(min(Double(Int.max / 2), max(0, rawCentiseconds))) : 0
            let centiseconds = totalCentiseconds % 100
            let totalSeconds = totalCentiseconds / 100
            let minutes = totalSeconds / 60
            let seconds = totalSeconds % 60
            let tenthsAreExact = (step * 10 - (step * 10).rounded()).magnitude < 1e-6
            if tenthsAreExact {
                return String(format: "%d:%02d.%d", locale: posix, minutes, seconds, centiseconds / 10)
            }
            return String(format: "%d:%02d.%02d", locale: posix, minutes, seconds, centiseconds)
        }
        let rawSeconds = safeTime.rounded()
        let totalSeconds = rawSeconds.isFinite ? Int(min(Double(Int.max / 2), max(0, rawSeconds))) : 0
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", locale: posix, minutes, seconds)
    }

    // MARK: Magnetic Snapping

    private static func snapPriority(for kind: NLESnapTarget.Kind) -> Int {
        switch kind {
        case .cut: 0
        case .playhead: 1
        case .moment: 2
        case .beat: 3
        case .overlay: 4
        case .itemEdge: 5
        }
    }

    public static func snapTargets(
        from snapshot: NLETimelineSnapshot,
        includePlayhead: Bool = true
    ) -> [NLESnapTarget] {
        var raw: [NLESnapTarget] = []

        for lane in snapshot.visibleLanes {
            for join in lane.joins {
                raw.append(NLESnapTarget(time: join.joinTime, kind: .cut, label: join.kindTitle))
            }
            for item in lane.items {
                switch item {
                case .video(let video):
                    raw.append(NLESnapTarget(time: video.timeRange.start, kind: .itemEdge, label: video.title))
                    raw.append(NLESnapTarget(time: video.timeRange.end, kind: .itemEdge, label: video.title))
                case .overlay(let overlay):
                    let targetKind: NLESnapTarget.Kind = switch overlay.category {
                    case .moment: .moment
                    case .beat: .beat
                    case .textOverlay, .chapterCard, .focusKeyframe, .fxSpan, .motionKeyframe: .overlay
                    }
                    if let anchor = overlay.anchorTime {
                        raw.append(NLESnapTarget(time: anchor, kind: targetKind, label: overlay.title))
                    }
                    raw.append(NLESnapTarget(time: overlay.timeRange.start, kind: targetKind, label: overlay.title))
                    if !overlay.timeRange.isEmpty {
                        raw.append(NLESnapTarget(time: overlay.timeRange.end, kind: targetKind, label: overlay.title))
                    }
                case .audio:
                    break
                }
            }
        }

        for cutTime in snapshot.suggestedCutTimes where cutTime.isFinite && cutTime >= 0 {
            raw.append(NLESnapTarget(time: cutTime, kind: .cut, label: "Suggested Cut"))
        }

        if let beats = snapshot.beatGrid {
            for beat in beats where beat.isFinite && beat >= 0 {
                raw.append(NLESnapTarget(time: beat, kind: .beat, label: "Beat"))
            }
        }

        if includePlayhead, snapshot.playheadTime.isFinite {
            raw.append(NLESnapTarget(time: snapshot.playheadTime, kind: .playhead, label: "Playhead"))
        }

        let sorted = raw.sorted { lhs, rhs in
            if abs(lhs.time - rhs.time) > 1e-9 { return lhs.time < rhs.time }
            let lp = snapPriority(for: lhs.kind)
            let rp = snapPriority(for: rhs.kind)
            if lp != rp { return lp < rp }
            return (lhs.label ?? "") < (rhs.label ?? "")
        }

        var deduplicated: [NLESnapTarget] = []
        deduplicated.reserveCapacity(sorted.count)
        for target in sorted {
            if let last = deduplicated.last,
               last.kind == target.kind,
               abs(last.time - target.time) <= 1e-6 {
                continue
            }
            deduplicated.append(target)
        }
        return deduplicated
    }

    public static func snap(
        time: Double,
        targets: [NLESnapTarget],
        pixelsPerSecond: Double,
        thresholdPoints: Double = defaultSnapThresholdPoints,
        enabled: Bool = true,
        excludingKinds: Set<NLESnapTarget.Kind> = []
    ) -> NLESnapResult? {
        guard enabled,
              time.isFinite,
              pixelsPerSecond.isFinite, pixelsPerSecond > 0,
              thresholdPoints.isFinite, thresholdPoints >= 0 else {
            return nil
        }
        let thresholdSeconds = thresholdPoints / pixelsPerSecond
        var best: NLESnapTarget?
        var bestDistance = Double.infinity

        for target in targets {
            guard !excludingKinds.contains(target.kind), target.time.isFinite else { continue }
            let distance = abs(target.time - time)
            guard distance <= thresholdSeconds + 1e-12 else { continue }
            if let current = best {
                if distance < bestDistance - 1e-12 {
                    best = target
                    bestDistance = distance
                } else if abs(distance - bestDistance) <= 1e-12 {
                    let pNew = snapPriority(for: target.kind)
                    let pCur = snapPriority(for: current.kind)
                    if pNew < pCur || (pNew == pCur && target.time < current.time) {
                        best = target
                        bestDistance = distance
                    }
                }
            } else {
                best = target
                bestDistance = distance
            }
        }

        guard let winner = best else { return nil }
        return NLESnapResult(
            snappedTime: winner.time,
            target: winner,
            deltaSeconds: winner.time - time
        )
    }

    // MARK: Deterministic Hit Testing

    /// Hit-tests `point` inside `videoLaneRect` with deterministic priority:
    /// transition join zone -> bottom effect badge strip -> trim handles -> video item body -> background.
    public static func hitTest(
        point: CGPoint,
        in snapshot: NLETimelineSnapshot,
        videoLaneRect: CGRect,
        pixelsPerSecond: Double,
        capabilities: NLETimelineCapabilities? = nil,
        bottomBadgeStripHeight: Double = 20.0,
        trimHandleWidth: Double = 8.0,
        transitionHitWidth: Double = 22.0
    ) -> NLEHitTarget {
        guard point.x.isFinite, point.y.isFinite,
              !videoLaneRect.isEmpty, videoLaneRect.contains(point),
              pixelsPerSecond.isFinite, pixelsPerSecond > 0 else {
            return .background
        }

        let effectiveCapabilities = capabilities ?? snapshot.capabilities
        let localX = Double(point.x - videoLaneRect.minX)

        // 1. Transition join zone (highest priority).
        if transitionHitWidth.isFinite, transitionHitWidth > 0 {
            var bestTransition: (id: String, distance: Double)?
            for transition in snapshot.transitions {
                let joinX = transition.joinTime * pixelsPerSecond
                guard joinX.isFinite else { continue }
                let halfWidth = max(transitionHitWidth * 0.5, transition.duration * pixelsPerSecond * 0.5)
                let distance = abs(localX - joinX)
                if distance <= halfWidth {
                    if bestTransition == nil || distance < bestTransition!.distance - 1e-9
                        || (abs(distance - bestTransition!.distance) <= 1e-9 && transition.id < bestTransition!.id) {
                        bestTransition = (transition.id, distance)
                    }
                }
            }
            if let hit = bestTransition {
                return .transition(id: hit.id)
            }
        }

        // Locate the video item under localX.
        guard let item = snapshot.videoItems.first(where: { candidate in
            let startX = candidate.timeRange.start * pixelsPerSecond
            let endX = candidate.timeRange.end * pixelsPerSecond
            guard startX.isFinite, endX.isFinite else { return false }
            return localX >= startX - 1e-9 && localX <= endX + 1e-9
        }) else {
            return .background
        }

        let itemStartX = item.timeRange.start * pixelsPerSecond
        let itemEndX = item.timeRange.end * pixelsPerSecond
        let itemWidth = max(0, itemEndX - itemStartX)

        // 2. Bottom effect badge strip (checked before trim handles to match NLEVideoLaneView 1:1).
        let safeBadgeStrip = bottomBadgeStripHeight.isFinite ? max(0, bottomBadgeStripHeight) : 0
        if !item.effects.isEmpty,
           safeBadgeStrip > 0,
           Double(point.y) >= Double(videoLaneRect.maxY) - safeBadgeStrip {
            let count = item.effects.count
            let slotWidth = itemWidth / Double(count)
            let rawSlot = (slotWidth.isFinite && slotWidth > 0) ? floor((localX - itemStartX) / slotWidth) : 0
            let rawIndex = rawSlot.isFinite ? Int(min(Double(count - 1), max(0, rawSlot))) : 0
            let index = min(count - 1, max(0, rawIndex))
            return .effectBadge(itemID: item.id, badgeID: item.effects[index].id)
        }

        // 3. Trim handles (when trimming is enabled, item is not a gap, and item is wide enough).
        if effectiveCapabilities.canTrim,
           item.kind != .gap,
           itemWidth >= defaultMinimumTrimItemWidth,
           trimHandleWidth.isFinite, trimHandleWidth > 0 {
            let effectiveHandle = min(trimHandleWidth, itemWidth * 0.35)
            if localX - itemStartX <= effectiveHandle {
                return .trimHandle(itemID: item.id, edge: .leading)
            }
            if itemEndX - localX <= effectiveHandle {
                return .trimHandle(itemID: item.id, edge: .trailing)
            }
        }

        // 4. Video item body.
        return .videoItem(id: item.id)
    }
}
