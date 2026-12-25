import CoreMedia
import Foundation

/// Curated linear-light HDR-safe cut-boundary video transition styles.
public enum TimelineTransitionKind: String, Codable, CaseIterable, Hashable, Sendable {
    case dissolve
    case dipBlack
    case dipWhite
    case slide
    case wipe
    case whipBlur
    case zoomCut
    case flash
    case filmBurn

    public var displayName: String {
        switch self {
        case .dissolve: "Cross Dissolve"
        case .dipBlack: "Dip to Black"
        case .dipWhite: "Dip to White"
        case .slide: "Slide"
        case .wipe: "Wipe"
        case .whipBlur: "Whip Blur"
        case .zoomCut: "Zoom Cut"
        case .flash: "Flash Cut"
        case .filmBurn: "Film Burn"
        }
    }

    public var supportsDirection: Bool {
        switch self {
        case .slide, .wipe, .whipBlur: true
        case .dissolve, .dipBlack, .dipWhite, .zoomCut, .flash, .filmBurn: false
        }
    }

    public var supportsFeather: Bool {
        self == .wipe
    }
}

/// Cardinal sweep direction for directional transitions (`slide`, `wipe`, `whipBlur`).
public enum TransitionDirection: String, Codable, CaseIterable, Hashable, Sendable {
    case left
    case right
    case up
    case down

    public var displayName: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .up: "Up"
        case .down: "Down"
        }
    }
}

/// A cut-boundary video transition and/or audio crossfade + J/L split offset keyed by the incoming section's ID.
public struct TimelineTransition: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let durationRange: ClosedRange<Double> = 0.05...3.0
    public static let defaultDuration: Double = 0.40
    public static let featherRange: ClosedRange<Double> = 0.0...1.0
    public static let defaultFeather: Double = 0.15
    public static let audioCrossfadeRange: ClosedRange<Double> = 0.0...3.0
    public static let maxEffectiveAudioCrossfade: Double = 2.0
    public static let audioSplitOffsetRange: ClosedRange<Double> = -3.0...3.0
    public static let activeSplitThreshold: Double = 0.001

    public var id: UUID { incomingSectionID }
    public var incomingSectionID: UUID
    public var kind: TimelineTransitionKind
    public var duration: Double {
        didSet { duration = Self.normalizeDuration(duration, audioSplitOffset: audioSplitOffset) }
    }
    public var direction: TransitionDirection
    public var feather: Double {
        didSet { feather = Self.clampFeather(feather) }
    }
    /// `nil` matches the video transition's effective duration; an explicit value is clamped to `0.0...3.0` s.
    public var audioCrossfadeDuration: Double? {
        didSet { audioCrossfadeDuration = audioCrossfadeDuration.map(Self.clampAudioCrossfade) }
    }
    /// Negative values create a J-Cut (incoming audio enters before the picture cut);
    /// positive values create an L-Cut (outgoing audio trails past the picture cut).
    public var audioSplitOffset: Double {
        didSet { audioSplitOffset = Self.clampAudioSplitOffset(audioSplitOffset) }
    }

    public var isActive: Bool {
        duration > 0 || abs(audioSplitOffset) > Self.activeSplitThreshold
    }

    public init(
        incomingSectionID: UUID,
        kind: TimelineTransitionKind = .dissolve,
        duration: Double = TimelineTransition.defaultDuration,
        direction: TransitionDirection = .left,
        feather: Double = TimelineTransition.defaultFeather,
        audioCrossfadeDuration: Double? = nil,
        audioSplitOffset: Double = 0.0
    ) {
        let clampedOffset = Self.clampAudioSplitOffset(audioSplitOffset)
        self.incomingSectionID = incomingSectionID
        self.kind = kind
        self.duration = Self.normalizeDuration(duration, audioSplitOffset: clampedOffset)
        self.direction = direction
        self.feather = Self.clampFeather(feather)
        self.audioCrossfadeDuration = audioCrossfadeDuration.map(Self.clampAudioCrossfade)
        self.audioSplitOffset = clampedOffset
    }

    private enum CodingKeys: String, CodingKey {
        case incomingSectionID
        case kind
        case duration
        case direction
        case feather
        case audioCrossfadeDuration
        case audioSplitOffset
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let incomingID = try fields.decode(UUID.self, forKey: .incomingSectionID)
        let kind = (try? fields.decodeIfPresent(TimelineTransitionKind.self, forKey: .kind)) ?? .dissolve
        let rawOffset = (try? fields.decodeIfPresent(Double.self, forKey: .audioSplitOffset)) ?? 0.0
        let rawDuration = (try? fields.decodeIfPresent(Double.self, forKey: .duration)) ?? Self.defaultDuration
        let direction = (try? fields.decodeIfPresent(TransitionDirection.self, forKey: .direction)) ?? .left
        let rawFeather = (try? fields.decodeIfPresent(Double.self, forKey: .feather)) ?? Self.defaultFeather
        let rawAudioXfade = try? fields.decodeIfPresent(Double.self, forKey: .audioCrossfadeDuration)

        self.init(
            incomingSectionID: incomingID,
            kind: kind,
            duration: rawDuration,
            direction: direction,
            feather: rawFeather,
            audioCrossfadeDuration: rawAudioXfade,
            audioSplitOffset: rawOffset
        )
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(incomingSectionID, forKey: .incomingSectionID)
        try fields.encode(kind, forKey: .kind)
        try fields.encode(duration, forKey: .duration)
        try fields.encode(direction, forKey: .direction)
        try fields.encode(feather, forKey: .feather)
        try fields.encodeIfPresent(audioCrossfadeDuration, forKey: .audioCrossfadeDuration)
        try fields.encode(audioSplitOffset, forKey: .audioSplitOffset)
    }

    public static func clampDuration(_ value: Double) -> Double {
        guard value.isFinite else { return defaultDuration }
        let clamped = min(durationRange.upperBound, max(durationRange.lowerBound, value))
        return clamped == 0 ? 0 : clamped
    }

    private static func normalizeDuration(_ value: Double, audioSplitOffset: Double) -> Double {
        guard value.isFinite else { return defaultDuration }
        // Exact zero allows audio-only J/L cuts (when `audioSplitOffset != 0`) or explicit inactive state.
        if value == 0 { return 0 }
        if value < 0, abs(audioSplitOffset) > activeSplitThreshold { return 0 }
        return clampDuration(value)
    }

    public static func clampFeather(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFeather }
        let clamped = min(featherRange.upperBound, max(featherRange.lowerBound, value))
        return clamped == 0 ? 0 : clamped
    }

    public static func clampAudioCrossfade(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = min(audioCrossfadeRange.upperBound, max(audioCrossfadeRange.lowerBound, value))
        return clamped == 0 ? 0 : clamped
    }

    public static func clampAudioSplitOffset(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = min(audioSplitOffsetRange.upperBound, max(audioSplitOffsetRange.lowerBound, value))
        return clamped == 0 ? 0 : clamped
    }
}

/// Handle-clamped, timeline-resolved cut transition span shared by `TimelineTimeMap`,
/// `TransitionVideoCompositor`, `AudioEditing`, and export/preview consumers.
public struct ResolvedTransitionSpan: Equatable, Hashable, Sendable {
    public let incomingSectionID: UUID
    public let outgoingSectionID: UUID
    public let transition: TimelineTransition
    public let joinEditedTime: Double
    public let effectiveDuration: Double
    /// The longest this transition can play, from the shots' lengths and the footage beyond the cut.
    public let maximumDuration: Double
    public let effectiveAudioCrossfade: Double
    public let effectiveAudioSplitOffset: Double
    public let wasClampedByHandles: Bool

    private let joinTimeValue: Int64
    private let joinTimeScale: Int32

    public var joinTime: CMTime {
        CMTime(value: joinTimeValue, timescale: joinTimeScale)
    }

    public var windowStartEditedTime: Double {
        joinEditedTime - effectiveDuration * 0.5
    }

    public var windowEndEditedTime: Double {
        joinEditedTime + effectiveDuration * 0.5
    }

    public init(
        incomingSectionID: UUID,
        outgoingSectionID: UUID,
        transition: TimelineTransition,
        joinEditedTime: Double,
        joinTime: CMTime? = nil,
        effectiveDuration: Double,
        maximumDuration: Double = TimelineTransition.durationRange.upperBound,
        effectiveAudioCrossfade: Double,
        effectiveAudioSplitOffset: Double,
        wasClampedByHandles: Bool
    ) {
        self.incomingSectionID = incomingSectionID
        self.outgoingSectionID = outgoingSectionID
        self.transition = transition
        self.joinEditedTime = joinEditedTime
        let resolvedJoinTime = joinTime.flatMap { TimelineTimeMath.isTimelineTime($0) ? $0 : nil }
            ?? TimelineEdits.roundedTime(joinEditedTime)
        self.joinTimeValue = resolvedJoinTime.value
        self.joinTimeScale = resolvedJoinTime.timescale
        self.effectiveDuration = effectiveDuration
        self.maximumDuration = maximumDuration
        self.effectiveAudioCrossfade = effectiveAudioCrossfade
        self.effectiveAudioSplitOffset = effectiveAudioSplitOffset
        self.wasClampedByHandles = wasClampedByHandles
    }

    /// Resolves handle availability and effective durations for one transition joining two adjacent segments.
    ///
    /// At an interior split of a clip (e.g. cut at `5.0 s` inside a `10.0 s` clip), the outgoing segment `[0, 5)`
    /// has tail handle `[5, 10)` in source media and the incoming segment `[5, 10)` has head handle `[0, 5)`.
    /// Retimed/ramped segments scale their source handles by the instantaneous edge playback rate.
    public static func resolve(
        transition: TimelineTransition,
        outgoing: TimelineSegment,
        incoming: TimelineSegment,
        sourceDuration: Double,
        hasAdjacentLeft: Bool = false,
        hasAdjacentRight: Bool = false
    ) -> ResolvedTransitionSpan {
        let safeSourceDuration = sourceDuration.isFinite && sourceDuration > 0 ? sourceDuration : 0
        let outgoingEdited = max(0.0, outgoing.end - outgoing.start)
        let incomingEdited = max(0.0, incoming.end - incoming.start)
        let joinTime = incoming.startTime
        let joinEdited = incoming.start

        let outgoingTailHandle: Double
        let outgoingAudioTailHandle: Double
        switch outgoing.kind {
        case .gap:
            outgoingTailHandle = 0
            outgoingAudioTailHandle = 0
        case .freeze:
            // A freeze frame can hold its frozen source frame across the overlap without consuming new media.
            outgoingTailHandle = .infinity
            outgoingAudioTailHandle = 0
        case .clip:
            let tailRate = outgoingTailPlaybackRate(for: outgoing)
            let sourceTail = max(0.0, safeSourceDuration - outgoing.sourceEnd)
            outgoingTailHandle = sourceTail / tailRate
            outgoingAudioTailHandle = outgoingTailHandle
        }

        let incomingHeadHandle: Double
        let incomingAudioHeadHandle: Double
        switch incoming.kind {
        case .gap:
            incomingHeadHandle = 0
            incomingAudioHeadHandle = 0
        case .freeze:
            incomingHeadHandle = .infinity
            incomingAudioHeadHandle = 0
        case .clip:
            let headRate = incomingHeadPlaybackRate(for: incoming)
            let sourceHead = max(0.0, incoming.sourceStart)
            incomingHeadHandle = sourceHead / headRate
            incomingAudioHeadHandle = incomingHeadHandle
        }

        let requestedVideo = max(0.0, transition.duration)
        let videoHandleCap = min(2.0 * outgoingTailHandle, 2.0 * incomingHeadHandle)
        let videoSegmentCap = min(0.45 * outgoingEdited, 0.45 * incomingEdited)
        let maxVideoDuration = max(0.0, min(videoHandleCap, videoSegmentCap))
        let effectiveDuration = min(requestedVideo, maxVideoDuration)

        let outgoingAudioBudget = hasAdjacentLeft
            ? 0.45 * outgoingEdited
            : max(0.0, outgoingEdited - 0.01)
        let incomingAudioBudget = hasAdjacentRight
            ? 0.45 * incomingEdited
            : max(0.0, incomingEdited - 0.01)

        let requestedSplit = transition.audioSplitOffset
        let effectiveAudioSplitOffset: Double
        if requestedSplit < 0 {
            let maxJ = max(0.0, min(incomingAudioHeadHandle, outgoingAudioBudget))
            effectiveAudioSplitOffset = -min(-requestedSplit, maxJ)
        } else if requestedSplit > 0 {
            let maxL = max(0.0, min(outgoingAudioTailHandle, incomingAudioBudget))
            effectiveAudioSplitOffset = min(requestedSplit, maxL)
        } else {
            effectiveAudioSplitOffset = 0
        }

        let baseRequestedAudioXfade = transition.audioCrossfadeDuration ?? effectiveDuration
        let requestedAudioXfade = min(TimelineTransition.maxEffectiveAudioCrossfade, max(0.0, baseRequestedAudioXfade))
        let maxAudioHalf = max(
            0.0,
            min(
                outgoingAudioBudget + effectiveAudioSplitOffset,
                incomingAudioHeadHandle + effectiveAudioSplitOffset,
                incomingAudioBudget - effectiveAudioSplitOffset,
                outgoingAudioTailHandle - effectiveAudioSplitOffset
            )
        )
        let effectiveAudioCrossfade = min(requestedAudioXfade, 2.0 * maxAudioHalf)

        let videoClamped = requestedVideo > 0 && (effectiveDuration + 1e-9 < requestedVideo)
        let splitClamped = abs(requestedSplit) > TimelineTransition.activeSplitThreshold
            && (abs(effectiveAudioSplitOffset) + 1e-9 < abs(requestedSplit))
        let audioXfadeClamped = (requestedVideo == 0 || transition.audioCrossfadeDuration != nil)
            && baseRequestedAudioXfade > 0
            && (effectiveAudioCrossfade + 1e-9 < baseRequestedAudioXfade)

        return ResolvedTransitionSpan(
            incomingSectionID: incoming.id,
            outgoingSectionID: outgoing.id,
            transition: transition,
            joinEditedTime: joinEdited,
            joinTime: joinTime,
            effectiveDuration: effectiveDuration == 0 ? 0 : effectiveDuration,
            maximumDuration: min(maxVideoDuration, TimelineTransition.durationRange.upperBound),
            effectiveAudioCrossfade: effectiveAudioCrossfade == 0 ? 0 : effectiveAudioCrossfade,
            effectiveAudioSplitOffset: effectiveAudioSplitOffset == 0 ? 0 : effectiveAudioSplitOffset,
            wasClampedByHandles: videoClamped || splitClamped || audioXfadeClamped
        )
    }

    /// Resolves all active transitions across an ordered segment array from `TimelineEdits`.
    public static func resolve(
        transitions: [TimelineTransition],
        segments: [TimelineSegment],
        sourceDuration: CMTime
    ) -> [ResolvedTransitionSpan] {
        guard !transitions.isEmpty, segments.count >= 2,
              TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else {
            return []
        }
        return resolve(transitions: transitions, segments: segments, sourceDurationSeconds: sourceDuration.seconds)
    }

    /// Resolves all active transitions across an ordered segment array using a duration in seconds.
    public static func resolve(
        transitions: [TimelineTransition],
        segments: [TimelineSegment],
        sourceDurationSeconds: Double
    ) -> [ResolvedTransitionSpan] {
        guard !transitions.isEmpty, segments.count >= 2,
              sourceDurationSeconds.isFinite, sourceDurationSeconds > 0 else {
            return []
        }
        let lookup = Dictionary(
            transitions.filter(\.isActive).map { ($0.incomingSectionID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        guard !lookup.isEmpty else { return [] }

        // Identify which segment indices have an active transition on their incoming edge.
        var matchedIndices: [(outgoingIndex: Int, incomingIndex: Int, transition: TimelineTransition)] = []
        var incomingIndexSet: Set<Int> = []
        for incomingIndex in 1..<segments.count {
            let outgoing = segments[incomingIndex - 1]
            let incoming = segments[incomingIndex]
            guard outgoing.kind != .gap, incoming.kind != .gap,
                  abs(incoming.start - outgoing.end) < 1e-6 else { continue }
            if let direct = lookup[incoming.id] {
                matchedIndices.append((incomingIndex - 1, incomingIndex, direct))
                incomingIndexSet.insert(incomingIndex)
            } else if incoming.kind == .freeze,
                      outgoing.sectionID != incoming.sectionID,
                      let sectionMatch = lookup[incoming.sectionID] {
                // When an incoming section starts with a freeze hold, host the join at the section's
                // leading freeze boundary rather than the internal freeze -> clip resume.
                matchedIndices.append((incomingIndex - 1, incomingIndex, sectionMatch))
                incomingIndexSet.insert(incomingIndex)
            }
        }

        // If a section with a freeze hold was already matched on its leading freeze boundary,
        // do not match the same transition a second time on its internal freeze -> clip boundary.
        var seenTransitionIDs: Set<UUID> = []
        var resolved: [ResolvedTransitionSpan] = []
        resolved.reserveCapacity(matchedIndices.count)
        for entry in matchedIndices {
            guard seenTransitionIDs.insert(entry.transition.incomingSectionID).inserted else { continue }
            let hasLeft = incomingIndexSet.contains(entry.outgoingIndex)
            let hasRight = incomingIndexSet.contains(entry.incomingIndex + 1)
            let span = resolve(
                transition: entry.transition,
                outgoing: segments[entry.outgoingIndex],
                incoming: segments[entry.incomingIndex],
                sourceDuration: sourceDurationSeconds,
                hasAdjacentLeft: hasLeft,
                hasAdjacentRight: hasRight
            )
            resolved.append(span)
        }
        return resolved.sorted { $0.joinEditedTime < $1.joinEditedTime }
    }

    static func outgoingTailPlaybackRate(for segment: TimelineSegment) -> Double {
        if segment.kind != .clip { return 0 }
        let raw = segment.ramp?.rate(atSourceFraction: 1.0) ?? segment.rationalRate?.value ?? 1.0
        return raw.isFinite && raw > 1e-6 ? raw : 1.0
    }

    static func incomingHeadPlaybackRate(for segment: TimelineSegment) -> Double {
        if segment.kind != .clip { return 0 }
        let raw = segment.ramp?.rate(atSourceFraction: 0.0) ?? segment.rationalRate?.value ?? 1.0
        return raw.isFinite && raw > 1e-6 ? raw : 1.0
    }
}
