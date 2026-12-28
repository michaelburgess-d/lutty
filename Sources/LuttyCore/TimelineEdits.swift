import AVFoundation
import Foundation

public struct TimelineSegment: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case clip, freeze, gap
    }

    public let id: UUID
    public let start: Double
    public let end: Double
    public let sourceStart: Double
    public let sourceEnd: Double
    public let startTime: CMTime
    public let endTime: CMTime
    public let sourceStartTime: CMTime
    public let sourceEndTime: CMTime
    public let sectionID: UUID
    public let kind: Kind
    public let rationalRate: RationalRate?
    public let ramp: SpeedRamp?
    public let audioMode: SegmentAudioSpeedMode
    public let slowMotionMethod: SlowMotionMethod
    public let isConformed: Bool
    public let gainDB: Double
    private let usesRetimeMath: Bool

    public var isGap: Bool { kind == .gap }
    public var isFreeze: Bool { kind == .freeze }
    var rate: Double {
        if kind == .freeze || kind == .gap { return 0 }
        return ramp?.averageRate ?? rationalRate?.value ?? 1
    }

    public init(id: UUID = UUID(), sectionID: UUID? = nil, kind: Kind, rationalRate: RationalRate? = nil,
                ramp: SpeedRamp? = nil, audioMode: SegmentAudioSpeedMode = .keepPitch,
                slowMotionMethod: SlowMotionMethod = .automatic, isConformed: Bool = false,
                gainDB: Double = 0,
                startTime: CMTime, endTime: CMTime, sourceStartTime: CMTime, sourceEndTime: CMTime) {
        self.init(id: id, sectionID: sectionID ?? id, kind: kind, rationalRate: rationalRate,
                  ramp: ramp, audioMode: audioMode, slowMotionMethod: slowMotionMethod, isConformed: isConformed,
                  gainDB: gainDB,
                  start: startTime.seconds, end: endTime.seconds,
                  sourceStart: sourceStartTime.seconds, sourceEnd: sourceEndTime.seconds,
                  startTime: startTime, endTime: endTime,
                  sourceStartTime: sourceStartTime, sourceEndTime: sourceEndTime,
                  usesRetimeMath: true)
    }

    init(id: UUID, sectionID: UUID, kind: Kind, rationalRate: RationalRate?,
         ramp: SpeedRamp? = nil, audioMode: SegmentAudioSpeedMode = .keepPitch,
         slowMotionMethod: SlowMotionMethod = .automatic, isConformed: Bool = false,
         gainDB: Double = 0,
         start: Double, end: Double, sourceStart: Double, sourceEnd: Double,
         startTime: CMTime, endTime: CMTime, sourceStartTime: CMTime, sourceEndTime: CMTime,
         usesRetimeMath: Bool) {
        self.id = id
        self.sectionID = sectionID
        self.kind = kind
        self.rationalRate = rationalRate
        self.ramp = ramp
        self.audioMode = audioMode
        self.slowMotionMethod = slowMotionMethod
        self.isConformed = isConformed
        self.gainDB = gainDB
        self.start = start
        self.end = end
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.startTime = startTime
        self.endTime = endTime
        self.sourceStartTime = sourceStartTime
        self.sourceEndTime = sourceEndTime
        self.usesRetimeMath = usesRetimeMath
    }

    // Callers handle gaps and range checks. A held sample has a zero source span.
    func sourceTime(at editedTime: Double) -> Double {
        if kind == .freeze { return sourceStart }
        if usesRetimeMath, editedTime == end { return sourceEnd }
        if let ramp {
            let span = end - start
            guard span > 0 else { return sourceStart }
            let e = min(1.0, max(0.0, (editedTime - start) / span))
            let u = ramp.sourceFractionAndRate(atEditedFraction: e).sourceFraction
            return sourceStart + u * (sourceEnd - sourceStart)
        }
        return sourceStart + (editedTime - start) * rate
    }

    func sourceTime(at editedTime: CMTime) -> CMTime {
        guard usesRetimeMath else { return sourceStartTime + (editedTime - startTime) }
        if kind == .freeze || editedTime == startTime { return sourceStartTime }
        if editedTime == endTime { return sourceEndTime }
        if let ramp {
            let editedSpan = (endTime - startTime).seconds
            let e = editedSpan > 0
                ? min(1.0, max(0.0, (editedTime - startTime).seconds / editedSpan))
                : 0.0
            let u = ramp.sourceFractionAndRate(atEditedFraction: e).sourceFraction
            return rampSourceTime(forFraction: u, strictlyBeforeEnd: editedTime < endTime)
        }
        return rationalRate?.sourceTime(at: editedTime, editedStart: startTime, sourceStart: sourceStartTime)
            ?? TimelineTimeMath.offset(sourceStartTime, from: startTime, to: editedTime)
    }

    func instantaneousRate(at editedTime: CMTime) -> Double {
        if kind == .freeze || kind == .gap { return 0 }
        if let ramp {
            let editedSpan = (endTime - startTime).seconds
            guard editedSpan > 0 else { return ramp.rate(atSourceFraction: 0) }
            let e = min(1.0, max(0.0, (editedTime - startTime).seconds / editedSpan))
            return ramp.sourceFractionAndRate(atEditedFraction: e).rate
        }
        return rationalRate?.value ?? 1
    }

    func rampSourceTime(forFraction u: Double, strictlyBeforeEnd: Bool) -> CMTime {
        let clampedU = min(1.0, max(0.0, u))
        if clampedU <= 0 { return sourceStartTime }
        if clampedU >= 1 && !strictlyBeforeEnd { return sourceEndTime }
        let sourceSpan = (sourceEndTime - sourceStartTime).seconds
        let offset = TimelineEdits.roundedTime(clampedU * sourceSpan)
        var result = TimelineTimeMath.add(sourceStartTime, offset)
        if !TimelineTimeMath.isExactTime(result) {
            result = TimelineEdits.roundedTime(sourceStartTime.seconds + clampedU * sourceSpan)
        }
        if result < sourceStartTime { return sourceStartTime }
        if strictlyBeforeEnd && result >= sourceEndTime {
            let oneTick = CMTime(value: 1, timescale: max(TimelineEdits.timeScale, sourceEndTime.timescale))
            let steppedBack = TimelineTimeMath.offset(sourceEndTime, from: oneTick, to: .zero)
            if TimelineTimeMath.isExactTime(steppedBack), steppedBack >= sourceStartTime {
                return steppedBack
            }
            let exactSourceTickBack = CMTime(value: sourceEndTime.value - 1, timescale: sourceEndTime.timescale)
            if TimelineTimeMath.isExactTime(exactSourceTickBack), exactSourceTickBack >= sourceStartTime {
                return exactSourceTickBack
            }
            return sourceStartTime
        }
        return min(result, sourceEndTime)
    }

    func rampEditedTime(forFraction e: Double) -> CMTime {
        let clampedE = min(1.0, max(0.0, e))
        if clampedE <= 0 { return startTime }
        if clampedE >= 1 { return endTime }
        let editedSpan = (endTime - startTime).seconds
        let offset = TimelineEdits.roundedTime(clampedE * editedSpan)
        var result = TimelineTimeMath.add(startTime, offset)
        if !TimelineTimeMath.isExactTime(result) {
            result = TimelineEdits.roundedTime(startTime.seconds + clampedE * editedSpan)
        }
        return min(max(startTime, result), endTime)
    }

    // Inverse lookup uses the clip's span, so it never selects a hold.
    func editedTime(forSourceTime sourceTime: Double) -> Double {
        if kind == .freeze { return start }
        if let ramp {
            let span = sourceEnd - sourceStart
            guard span > 0 else { return start }
            let u = min(1.0, max(0.0, (sourceTime - sourceStart) / span))
            return start + ramp.editedFraction(forSourceFraction: u) * (end - start)
        }
        return start + (sourceTime - sourceStart) / rate
    }

    package func editedTime(forSourceTime sourceTime: CMTime) -> CMTime {
        guard usesRetimeMath else { return startTime + (sourceTime - sourceStartTime) }
        if kind == .freeze || sourceTime == sourceStartTime { return startTime }
        if sourceTime == sourceEndTime { return endTime }
        if let ramp {
            let sourceSpan = (sourceEndTime - sourceStartTime).seconds
            let u = sourceSpan > 0
                ? min(1.0, max(0.0, (sourceTime - sourceStartTime).seconds / sourceSpan))
                : 0.0
            let e = ramp.editedFraction(forSourceFraction: u)
            return rampEditedTime(forFraction: e)
        }
        return rationalRate?.editedTime(at: sourceTime, sourceStart: sourceStartTime, editedStart: startTime)
            ?? TimelineTimeMath.offset(startTime, from: sourceStartTime, to: sourceTime)
    }

    /// Looks up an edited time in the ordered segments returned by TimelineEdits.
    public static func containing(_ time: Double, in segments: [Self]) -> Self? {
        guard time.isFinite, let last = segments.last else { return nil }
        if time == last.end { return last }
        var lower = segments.startIndex
        var upper = segments.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].end <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower < segments.endIndex, segments[lower].start <= time else { return nil }
        return segments[lower]
    }

    /// Looks up an edited CMTime in the ordered segments returned by TimelineEdits.
    public static func containing(_ time: CMTime, in segments: [Self]) -> Self? {
        guard TimelineTimeMath.isTimelineTime(time), let last = segments.last else { return nil }
        if time == last.endTime { return last }
        var lower = segments.startIndex
        var upper = segments.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].endTime <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower < segments.endIndex, segments[lower].startTime <= time else { return nil }
        return segments[lower]
    }
}

/// An edit list in source coordinates. Removing an earlier section never shifts the stored cuts.
public struct TimelineEdits: Codable, Equatable, Sendable {
    fileprivate enum Disposition: String, Codable, Sendable {
        case keep, gap, remove
    }

    private struct Hold: Equatable, Sendable {
        let id: UUID
        let duration: CMTime
    }

    private struct Section: Codable, Equatable, Sendable {
        var id: UUID
        let start: Double
        let startValue: Int64?
        let startTimeScale: Int32?
        private(set) var disposition: Disposition
        var rate: RationalRate?
        var ramp: SpeedRamp?
        var audioMode: SegmentAudioSpeedMode
        var slowMotionMethod: SlowMotionMethod
        var isConformed: Bool
        var gainDB: Double
        var hold: Hold?

        private enum CodingKeys: String, CodingKey {
            case id, start, startValue, startTimeScale, disposition
            case rateNumerator, rateDenominator, holdID, holdDurationValue, holdDurationTimeScale
            case ramp, audioMode, slowMotionMethod, isConformed, gainDB
        }

        init(id: UUID, start: Double, startTime: CMTime? = nil, disposition: Disposition,
             rate: RationalRate? = nil, ramp: SpeedRamp? = nil,
             audioMode: SegmentAudioSpeedMode = .keepPitch,
             slowMotionMethod: SlowMotionMethod = .automatic,
             isConformed: Bool = false,
             gainDB: Double = 0) {
            self.id = id
            if let startTime, TimelineTimeMath.isTimelineTime(startTime) {
                self.start = startTime.seconds
                self.startValue = startTime.value
                self.startTimeScale = startTime.timescale
            } else {
                self.start = start
                self.startValue = nil
                self.startTimeScale = nil
            }
            self.disposition = disposition
            self.rate = ramp == nil ? rate : nil
            self.ramp = ramp
            self.audioMode = audioMode
            self.slowMotionMethod = slowMotionMethod
            self.isConformed = (disposition == .keep && ramp == nil) ? isConformed : false
            self.gainDB = (disposition == .keep && gainDB.isFinite) ? TimelineEdits.clampShotVolume(gainDB) : 0
            self.hold = nil
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(UUID.self, forKey: .id)
            start = try fields.decode(Double.self, forKey: .start)
            startValue = try fields.decodeIfPresent(Int64.self, forKey: .startValue)
            startTimeScale = try fields.decodeIfPresent(Int32.self, forKey: .startTimeScale)
            disposition = try fields.decode(Disposition.self, forKey: .disposition)
            audioMode = .keepPitch
            slowMotionMethod = .automatic
            isConformed = false
            gainDB = 0

            // These fields were added after the original library format. An
            // unusable optional field must not prevent unrelated edits from loading.
            guard disposition != .remove else { return }
            if let decodedRamp = try? fields.decode(SpeedRamp.self, forKey: .ramp) {
                ramp = decodedRamp
            } else if let numerator = try? fields.decode(Int32.self, forKey: .rateNumerator),
                      let denominator = try? fields.decode(Int32.self, forKey: .rateDenominator),
                      let decoded = RationalRate(numerator: numerator, denominator: denominator), !decoded.isUnit {
                rate = decoded
            }
            if let decodedAudio = try? fields.decode(SegmentAudioSpeedMode.self, forKey: .audioMode) {
                audioMode = decodedAudio
            }
            if let decodedMethod = try? fields.decode(SlowMotionMethod.self, forKey: .slowMotionMethod) {
                slowMotionMethod = decodedMethod
            }
            if disposition == .keep, ramp == nil,
               let decodedConformed = try? fields.decode(Bool.self, forKey: .isConformed) {
                isConformed = decodedConformed
            }
            if disposition == .keep, let decodedGain = try? fields.decode(Double.self, forKey: .gainDB), decodedGain.isFinite {
                gainDB = TimelineEdits.clampShotVolume(decodedGain)
            }
            if let holdID = try? fields.decode(UUID.self, forKey: .holdID),
               let duration = try? fields.decode(Int64.self, forKey: .holdDurationValue), duration > 0,
               let scale = try? fields.decode(Int32.self, forKey: .holdDurationTimeScale), scale > 0 {
                hold = Hold(id: holdID, duration: CMTime(value: duration, timescale: scale))
            }
        }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(id, forKey: .id)
            try fields.encode(start, forKey: .start)
            try fields.encodeIfPresent(startValue, forKey: .startValue)
            try fields.encodeIfPresent(startTimeScale, forKey: .startTimeScale)
            try fields.encode(disposition, forKey: .disposition)
            try fields.encodeIfPresent(rate?.numerator, forKey: .rateNumerator)
            try fields.encodeIfPresent(rate?.denominator, forKey: .rateDenominator)
            try fields.encodeIfPresent(ramp, forKey: .ramp)
            if audioMode != .keepPitch { try fields.encode(audioMode, forKey: .audioMode) }
            if slowMotionMethod != .automatic { try fields.encode(slowMotionMethod, forKey: .slowMotionMethod) }
            if isConformed { try fields.encode(true, forKey: .isConformed) }
            if gainDB != 0 { try fields.encode(gainDB, forKey: .gainDB) }
            try fields.encodeIfPresent(hold?.id, forKey: .holdID)
            try fields.encodeIfPresent(hold?.duration.value, forKey: .holdDurationValue)
            try fields.encodeIfPresent(hold?.duration.timescale, forKey: .holdDurationTimeScale)
        }

        var isRetimed: Bool {
            rate != nil || ramp != nil || hold != nil || audioMode != .keepPitch || slowMotionMethod != .automatic
        }

        mutating func setDisposition(_ disposition: Disposition) {
            self.disposition = disposition
            if disposition != .keep {
                isConformed = false
                gainDB = 0
            }
            if disposition == .remove {
                rate = nil
                ramp = nil
                hold = nil
                audioMode = .keepPitch
                slowMotionMethod = .automatic
            }
        }

        func time(scale: CMTimeScale = TimelineEdits.timeScale) -> CMTime {
            if let startValue, let startTimeScale, startTimeScale > 0 {
                return CMTime(value: startValue, timescale: startTimeScale)
            }
            return TimelineEdits.roundedTime(start, scale: scale)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.disposition == rhs.disposition && lhs.time() == rhs.time()
                && lhs.rate == rhs.rate && lhs.ramp == rhs.ramp
                && lhs.audioMode == rhs.audioMode && lhs.slowMotionMethod == rhs.slowMotionMethod
                && lhs.isConformed == rhs.isConformed
                && lhs.gainDB == rhs.gainDB
                && lhs.hold == rhs.hold
        }
    }

    private enum CodingKeys: String, CodingKey {
        case sections, rippleDelete, conformedFrameRate, transitions, covers
    }

    private static let firstSectionID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    /// Divisible by 24000, 30000, 60000, 120000 and standard integer rates (24, 25, 30, 48, 50, 60, 100, 120).
    public static let timeScale: CMTimeScale = 120_000
    public static let shotVolumeRange: ClosedRange<Double> = -24...12

    private static func clampShotVolume(_ gainDB: Double) -> Double {
        let clamped = min(shotVolumeRange.upperBound, max(shotVolumeRange.lowerBound, gainDB))
        return clamped == 0 ? 0 : clamped
    }

    private var sections = [Section(id: firstSectionID, start: 0, disposition: .keep)]
    public var rippleDelete = true
    public var conformedFrameRate: FrameRate?
    public var transitions: [TimelineTransition] = []
    public var covers: [VideoCover] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        sections = try fields.decode([Section].self, forKey: .sections)
        rippleDelete = try fields.decode(Bool.self, forKey: .rippleDelete)
        conformedFrameRate = try? fields.decodeIfPresent(FrameRate.self, forKey: .conformedFrameRate)
        covers = try fields.decodeIfPresent([VideoCover].self, forKey: .covers) ?? []
        try VideoCover.validate(covers)
        transitions = (try? fields.decodeIfPresent([TimelineTransition].self, forKey: .transitions)) ?? []
        var ids = Set(sections.map(\.id))
        var owners: Set<UUID> = []
        for index in sections.indices {
            if !owners.insert(sections[index].id).inserted {
                var replacement = UUID()
                while !ids.insert(replacement).inserted { replacement = UUID() }
                sections[index].id = replacement
            }
        }
        for index in sections.indices {
            if let hold = sections[index].hold, !ids.insert(hold.id).inserted {
                sections[index].hold = nil
            }
        }
        pruneOrphanedTransitions()
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(sections, forKey: .sections)
        try fields.encode(rippleDelete, forKey: .rippleDelete)
        try fields.encodeIfPresent(conformedFrameRate, forKey: .conformedFrameRate)
        if !covers.isEmpty { try fields.encode(covers, forKey: .covers) }
        if !transitions.isEmpty {
            try fields.encode(transitions, forKey: .transitions)
        }
    }

    package struct CanonicalCacheSection: Codable, Equatable, Sendable {
        package let start: Double
        package let startValue: Int64?
        package let startTimeScale: Int32?
        package let disposition: String
        package let rateNumerator: Int32?
        package let rateDenominator: Int32?
        package let holdDurationValue: Int64?
        package let holdDurationTimeScale: Int32?
        // Nil, and so absent from the key, for a plain cut at a constant speed.
        package let ramp: SpeedRamp?
        package let audioMode: SegmentAudioSpeedMode?
        package let transitionDuration: Double?
        package let audioCrossfadeDuration: Double?
        package let audioSplitOffset: Double?
        package let gainDB: Double?
    }

    /// Direct UUID-independent canonical projection of playback-relevant timeline sections for cache keys.
    package var canonicalCacheProjection: [CanonicalCacheSection] {
        sections.map { section in
            let transition = transition(forIncomingSectionID: section.id)
            return CanonicalCacheSection(
                start: section.start,
                startValue: section.startValue,
                startTimeScale: section.startTimeScale,
                disposition: section.disposition.rawValue,
                rateNumerator: section.rate?.numerator,
                rateDenominator: section.rate?.denominator,
                holdDurationValue: section.hold?.duration.value,
                holdDurationTimeScale: section.hold?.duration.timescale,
                ramp: section.ramp,
                audioMode: section.audioMode == .keepPitch ? nil : section.audioMode,
                transitionDuration: transition?.duration,
                audioCrossfadeDuration: transition?.audioCrossfadeDuration,
                audioSplitOffset: transition?.audioSplitOffset,
                gainDB: section.gainDB == 0 ? nil : section.gainDB
            )
        }
    }

    package var hasRetimeEdits: Bool {
        sections.contains(where: \.isRetimed) || conformedFrameRate != nil
    }

    public var hasTransitions: Bool {
        transitions.contains(where: \.isActive)
    }

    public var hasShotVolumes: Bool {
        sections.contains { $0.disposition == .keep && $0.gainDB != 0 }
    }

    /// The same shots with every volume at 0 dB. A volume moves no shot, so this decides whether shots must be placed again.
    package var withoutShotVolumes: TimelineEdits {
        guard hasShotVolumes else { return self }
        var result = self
        for index in result.sections.indices { result.sections[index].gainDB = 0 }
        return result
    }

    /// Whether a shot with sound has a volume, and so whether the clip's audio changes.
    package var changesShotLevels: Bool {
        sections.contains { $0.disposition == .keep && $0.gainDB != 0 && $0.audioMode != .mute }
    }

    public var hasEdits: Bool { sections.count > 1 || hasRetimeEdits || hasTransitions || hasShotVolumes }

    public var changesPlayback: Bool {
        sections.contains { $0.disposition != .keep || $0.isRetimed } || conformedFrameRate != nil || hasTransitions
    }

    public func transition(forIncomingSectionID id: UUID) -> TimelineTransition? {
        transitions.first { $0.incomingSectionID == id && $0.isActive }
    }

    public mutating func setTransition(_ transition: TimelineTransition) {
        guard transition.isActive, validTransitionIncomingSectionIDs().contains(transition.incomingSectionID) else {
            clearTransition(forIncomingSectionID: transition.incomingSectionID)
            return
        }
        if let index = transitions.firstIndex(where: { $0.incomingSectionID == transition.incomingSectionID }) {
            transitions[index] = transition
        } else {
            transitions.append(transition)
        }
        pruneOrphanedTransitions()
    }

    public mutating func clearTransition(forIncomingSectionID id: UUID) {
        transitions.removeAll { $0.incomingSectionID == id }
    }

    public mutating func setAudioSplitOffset(_ offset: Double, forIncomingSectionID id: UUID) {
        let clamped = TimelineTransition.clampAudioSplitOffset(offset)
        if let index = transitions.firstIndex(where: { $0.incomingSectionID == id }) {
            transitions[index].audioSplitOffset = clamped
            if !transitions[index].isActive {
                transitions.remove(at: index)
            } else {
                pruneOrphanedTransitions()
            }
            return
        }
        guard abs(clamped) > TimelineTransition.activeSplitThreshold,
              validTransitionIncomingSectionIDs().contains(id) else { return }
        transitions.append(TimelineTransition(
            incomingSectionID: id,
            kind: .dissolve,
            duration: 0.0,
            audioSplitOffset: clamped
        ))
        pruneOrphanedTransitions()
    }

    /// Resolves all active cut transitions against handle availability for `sourceDuration`.
    public func resolvedTransitions(sourceDuration: Double) -> [ResolvedTransitionSpan] {
        guard hasTransitions, sourceDuration.isFinite, sourceDuration > 0 else { return [] }
        return ResolvedTransitionSpan.resolve(
            transitions: transitions,
            segments: segments(sourceDuration: sourceDuration),
            sourceDurationSeconds: sourceDuration
        )
    }

    /// Resolves all active cut transitions against handle availability for `sourceDuration`.
    public func resolvedTransitions(sourceDuration: CMTime) -> [ResolvedTransitionSpan] {
        guard hasTransitions, TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return [] }
        return resolvedTransitions(segments: segments(sourceDuration: sourceDuration), sourceDuration: sourceDuration)
    }

    /// Resolves all active cut transitions against precomputed `segments` and `sourceDuration`.
    public func resolvedTransitions(segments: [TimelineSegment], sourceDuration: CMTime) -> [ResolvedTransitionSpan] {
        guard hasTransitions else { return [] }
        return ResolvedTransitionSpan.resolve(
            transitions: transitions,
            segments: segments,
            sourceDuration: sourceDuration
        )
    }

    private func validTransitionIncomingSectionIDs() -> Set<UUID> {
        var valid: Set<UUID> = []
        var previousWasKeep = false
        for section in sections where section.disposition != .remove {
            if section.disposition == .keep {
                if previousWasKeep {
                    valid.insert(section.id)
                }
                previousWasKeep = true
            } else {
                previousWasKeep = false
            }
        }
        return valid
    }

    private mutating func pruneOrphanedTransitions() {
        guard !transitions.isEmpty else { return }
        let validIDs = validTransitionIncomingSectionIDs()
        var orderByID: [UUID: Int] = [:]
        for (index, section) in sections.enumerated() {
            orderByID[section.id] = index
        }
        var seen: Set<UUID> = []
        var kept: [TimelineTransition] = []
        kept.reserveCapacity(transitions.count)
        for transition in transitions {
            guard transition.isActive,
                  validIDs.contains(transition.incomingSectionID),
                  seen.insert(transition.incomingSectionID).inserted else { continue }
            kept.append(transition)
        }
        kept.sort { (orderByID[$0.incomingSectionID] ?? .max) < (orderByID[$1.incomingSectionID] ?? .max) }
        transitions = kept
    }

    package var keptSectionIDs: Set<UUID> {
        Set(sections.compactMap { $0.disposition == .keep ? $0.id : nil })
    }

    package var keptSectionSpans: [(id: UUID, start: CMTime, end: CMTime?)] {
        sections.enumerated().compactMap { index, section in
            guard section.disposition == .keep else { return nil }
            let next = index + 1
            let end = sections.indices.contains(next) ? sections[next].time() : nil
            return (section.id, section.time(), end)
        }
    }

    /// What makes `hasRetimeEdits` true, to follow "This clip has". Nil when nothing does.
    package var retimeCause: String? {
        guard hasRetimeEdits else { return nil }
        if sections.contains(where: { $0.rate != nil || $0.ramp != nil }) { return "a speed change" }
        if sections.contains(where: { $0.hold != nil }) { return "a freeze frame" }
        if sections.contains(where: { $0.audioMode == .mute }) { return "a shot set to Silent" }
        if conformedFrameRate != nil { return "a changed frame rate" }
        return "changed speed settings"
    }

    package func requireUnretimedPlayback() throws {
        guard !hasRetimeEdits else {
            throw LuttyError.message("This operation does not support timeline speed changes or holds.")
        }
    }

    /// Converts seconds to CMTime by rounding to the nearest tick rather than truncating toward zero.
    public static func roundedTime(_ seconds: Double, scale: CMTimeScale = timeScale) -> CMTime {
        guard seconds.isFinite else { return .zero }
        let safeScale = max(1, scale)
        let ticks = (seconds * Double(safeScale)).rounded()
        guard let value = CMTimeValue(exactly: ticks) else { return .invalid }
        return CMTime(value: value, timescale: safeScale)
    }

    public func segments(sourceDuration: Double) -> [TimelineSegment] {
        guard sourceDuration.isFinite, sourceDuration > 0 else { return [] }
        let retimed = hasRetimeEdits
        let nominalDuration = Self.roundedTime(sourceDuration)
        var durationTime = nominalDuration
        if retimed, nominalDuration.seconds != sourceDuration {
            let preciseDuration = Self.roundedTime(sourceDuration, scale: 1_000_000_000)
            if preciseDuration.isNumeric { durationTime = preciseDuration }
        }
        var result: [TimelineSegment] = []
        for (index, section) in sections.enumerated() {
            let next = index + 1
            let sourceEnd = next < sections.count ? min(sections[next].start, sourceDuration) : sourceDuration
            let sourceEndTime = next < sections.count ? min(sections[next].time(), durationTime) : durationTime
            guard section.disposition != .remove, section.start < sourceEnd else { continue }
            guard Self.appendSegments(for: section, from: (section.start, section.time()),
                                      to: (sourceEnd, sourceEndTime), retimed: retimed,
                                      conformed: conformedFrameRate != nil,
                                      projectExactTimes: false, into: &result) else { return [] }
        }
        return result
    }

    public func segments(sourceDuration: CMTime) -> [TimelineSegment] {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return [] }
        let scale = sourceDuration.timescale
        return segments(sourceDuration: sourceDuration, snappedBoundaries: sections.enumerated().map { index, section in
            index == 0 ? .zero : min(section.time(scale: scale), sourceDuration)
        })
    }

    /// Produces a unified rational time map (`edited CMTime <-> source CMTime`) for this timeline.
    public func timeMap(sourceDuration: CMTime, conformedFrameRate: FrameRate? = nil) -> TimelineTimeMap {
        let resolvedSegments = segments(sourceDuration: sourceDuration)
        let resolved = resolvedTransitions(segments: resolvedSegments, sourceDuration: sourceDuration)
        return TimelineTimeMap(segments: resolvedSegments,
                               sourceDuration: sourceDuration,
                               conformedFrameRate: conformedFrameRate ?? self.conformedFrameRate,
                               transitions: resolved)
    }

    private func segments(sourceDuration: CMTime, snappedBoundaries: [CMTime]) -> [TimelineSegment] {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return [] }
        let retimed = hasRetimeEdits
        var result: [TimelineSegment] = []
        for (index, section) in sections.enumerated() {
            let next = index + 1
            let sourceStart = min(snappedBoundaries[index], sourceDuration)
            let sourceEnd = next < sections.count ? min(snappedBoundaries[next], sourceDuration) : sourceDuration
            guard section.disposition != .remove, sourceStart < sourceEnd else { continue }
            guard Self.appendSegments(for: section, from: (sourceStart.seconds, sourceStart),
                                      to: (sourceEnd.seconds, sourceEnd), retimed: retimed,
                                      conformed: conformedFrameRate != nil,
                                      projectExactTimes: true, into: &result) else { return [] }
        }
        return result
    }

    private static func appendSegments(for section: Section, from sourceStart: (seconds: Double, time: CMTime),
                                       to sourceEnd: (seconds: Double, time: CMTime), retimed: Bool,
                                       conformed: Bool,
                                       projectExactTimes: Bool, into segments: inout [TimelineSegment]) -> Bool {
        var start = segments.last?.end ?? 0
        var startTime = segments.last?.endTime ?? .zero
        // Project exact edited joins when the Double input and CMTime describe the same span.
        // Otherwise keep the Double caller's source coordinates, including its unrounded duration.
        let projectStart = projectExactTimes || (retimed && start == startTime.seconds
            && sourceStart.seconds == sourceStart.time.seconds)
        let gapHold = section.disposition == .gap ? section.hold?.duration : nil
        if let hold = section.hold, gapHold == nil {
            let endTime = TimelineTimeMath.add(startTime, hold.duration)
            let end = projectStart ? endTime.seconds : start + hold.duration.seconds
            guard endTime.isNumeric, endTime > startTime, end.isFinite,
                  projectExactTimes || end > start else { return false }
            segments.append(TimelineSegment(id: hold.id, sectionID: section.id, kind: .freeze, rationalRate: nil,
                                            ramp: nil, audioMode: .mute, slowMotionMethod: .nearest, isConformed: false,
                                            gainDB: 0,
                                            start: start, end: end, sourceStart: sourceStart.seconds,
                                            sourceEnd: sourceStart.seconds, startTime: startTime, endTime: endTime,
                                            sourceStartTime: sourceStart.time, sourceEndTime: sourceStart.time,
                                            usesRetimeMath: true))
            start = end
            startTime = endTime
        }
        let playbackEnd: CMTime
        if retimed {
            if let ramp = section.ramp {
                let sourceSpan = TimelineTimeMath.offset(.zero, from: sourceStart.time, to: sourceEnd.time)
                let rampDuration = ramp.editedDuration(forSourceDuration: sourceSpan)
                guard TimelineTimeMath.isExactTime(rampDuration), rampDuration > .zero else { return false }
                playbackEnd = TimelineTimeMath.add(startTime, rampDuration)
            } else {
                playbackEnd = section.rate?.editedTime(at: sourceEnd.time, sourceStart: sourceStart.time, editedStart: startTime)
                    ?? TimelineTimeMath.offset(startTime, from: sourceStart.time, to: sourceEnd.time)
            }
        } else {
            let sourceSpan = max(.zero, sourceEnd.time - sourceStart.time)
            playbackEnd = startTime + sourceSpan
        }
        let endTime = gapHold.map { TimelineTimeMath.add(playbackEnd, $0) } ?? playbackEnd
        let projectEnd = projectExactTimes || (projectStart && sourceEnd.seconds == sourceEnd.time.seconds)
        let fallbackDuration: Double = if let ramp = section.ramp {
            (sourceEnd.seconds - sourceStart.seconds) * ramp.totalIntegral
        } else {
            (sourceEnd.seconds - sourceStart.seconds) / (section.rate?.value ?? 1)
        }
        let end = projectEnd ? endTime.seconds : start + fallbackDuration + (gapHold?.seconds ?? 0)
        guard !retimed || (endTime.isNumeric && endTime > startTime && end.isFinite
                           && (projectExactTimes || end > start)) else { return false }
        let isGap = section.disposition == .gap
        let isConformed = conformed && !isGap && section.isConformed && section.ramp == nil && section.rate != nil
        segments.append(TimelineSegment(id: section.id, sectionID: section.id,
                                        kind: isGap ? .gap : .clip,
                                        rationalRate: section.ramp == nil ? section.rate : nil,
                                        ramp: isGap ? nil : section.ramp,
                                        audioMode: isGap ? .mute : section.audioMode,
                                        slowMotionMethod: isGap ? .nearest : section.slowMotionMethod,
                                        isConformed: isConformed,
                                        gainDB: isGap ? 0 : section.gainDB,
                                        start: start, end: end, sourceStart: sourceStart.seconds, sourceEnd: sourceEnd.seconds,
                                        startTime: startTime, endTime: endTime,
                                        sourceStartTime: sourceStart.time, sourceEndTime: sourceEnd.time,
                                        usesRetimeMath: retimed))
        return true
    }

    public func duration(sourceDuration: Double) -> Double {
        segments(sourceDuration: sourceDuration).last?.end ?? 0
    }

    public func sourceTime(at editedTime: Double, sourceDuration: Double) -> Double? {
        guard let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              !segment.isGap else { return nil }
        if editedTime == segment.end { return segment.sourceEnd }
        return segment.sourceTime(at: editedTime)
    }

    public func sourceTime(at editedTime: CMTime, sourceDuration: CMTime) -> CMTime? {
        guard let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              !segment.isGap else { return nil }
        if editedTime == segment.endTime { return segment.sourceEndTime }
        return segment.sourceTime(at: editedTime)
    }

    public func editedTime(forSourceTime sourceTime: Double, sourceDuration: Double) -> Double? {
        let segments = segments(sourceDuration: sourceDuration)
        if let segment = segments.first(where: { sourceTime >= $0.sourceStart && sourceTime < $0.sourceEnd }) {
            return segment.isGap ? nil : segment.editedTime(forSourceTime: sourceTime)
        }
        guard let last = segments.last, !last.isGap, sourceTime == last.sourceEnd else { return nil }
        return last.end
    }

    public func editedTime(forSourceTime sourceTime: CMTime, sourceDuration: CMTime) -> CMTime? {
        guard TimelineTimeMath.isTimelineTime(sourceTime) else { return nil }
        let segments = segments(sourceDuration: sourceDuration)
        if let segment = segments.first(where: { sourceTime >= $0.sourceStartTime && sourceTime < $0.sourceEndTime }) {
            return segment.isGap ? nil : segment.editedTime(forSourceTime: sourceTime)
        }
        guard let last = segments.last, !last.isGap, sourceTime == last.sourceEndTime else { return nil }
        return last.endTime
    }

    public func isGap(at editedTime: Double, sourceDuration: Double) -> Bool {
        guard editedTime.isFinite, sections.contains(where: { $0.disposition == .gap }) else { return false }
        return TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration))?.isGap == true
    }

    /// Split a playable section at an edited time. Pass a frameRate to snap the cut to a frame boundary.
    @discardableResult
    public mutating func split(at editedTime: Double, sourceDuration: Double,
                               frameRate: FrameRate? = nil) -> UUID? {
        guard editedTime.isFinite, sourceDuration.isFinite, sourceDuration > 0 else { return nil }
        guard let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              segment.kind == .clip,
              !hasRetimeEdits || (editedTime > segment.start && editedTime < segment.end) else { return nil }
        let sourceSeconds = segment.sourceTime(at: editedTime)
        let sourceTime = frameRate.map { Self.frameTime(near: sourceSeconds, rate: $0) }
            ?? Self.roundedTime(sourceSeconds)
        return insertCut(at: sourceTime, in: segment, sourceDuration: Self.roundedTime(sourceDuration))
    }

    /// Split a playable section at an exact rational edited time already on a frame boundary.
    @discardableResult
    public mutating func split(at editedTime: CMTime, sourceDuration: CMTime) -> UUID? {
        guard TimelineTimeMath.isTimelineTime(editedTime),
              let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              segment.kind == .clip else { return nil }
        let sourceTime = segment.sourceTime(at: editedTime)
        return insertCut(at: sourceTime, in: segment, sourceDuration: sourceDuration)
    }

    /// Split a playable section, snapping the cut to the video track's nearest sample timestamp.
    @discardableResult
    public mutating func split(at editedTime: Double, using frames: VideoFrameTimeline) async throws -> (id: UUID, time: CMTime)? {
        let sourceDuration = frames.durationTime
        let boundaries = try await snappedSectionBoundaries(using: frames, sourceDuration: sourceDuration)
        let current = segments(sourceDuration: sourceDuration, snappedBoundaries: boundaries)
        guard let segment = TimelineSegment.containing(editedTime, in: current), segment.kind == .clip,
              !hasRetimeEdits || (editedTime > segment.start && editedTime < segment.end) else { return nil }
        let rawSource = segment.sourceTime(at: editedTime)
        let snapped = try await Self.nearestSampleTime(to: rawSource, in: frames)
        try Task.checkCancellation()
        guard let id = insertCut(at: snapped, in: segment, sourceDuration: sourceDuration,
                                 snappedBoundaries: boundaries) else { return nil }
        return (id, segment.editedTime(forSourceTime: snapped))
    }

    package struct SourceSplit: Sendable {
        package enum Skip: String, Sendable {
            case outsideClip, existingBoundary, outsidePlayingFootage, inexactTimeline
        }

        package let sourceTime: CMTime
        package let sectionID: UUID?
        package let skip: Skip?
    }

    /// Apply cuts on known source sample timestamps while keeping the edited clock and other edits intact.
    /// Cancellation leaves the original timeline unchanged.
    package mutating func applySplits(atSourceTimes times: [CMTime], using frames: VideoFrameTimeline)
        async throws -> [SourceSplit] {
        guard times.count <= 4_096, times.allSatisfy(TimelineTimeMath.isExactTime) else {
            throw LuttyError.message("Choose up to 4096 exact source timestamps for one split edit.")
        }
        let duration = frames.durationTime
        var next = self
        var boundaries = try await snappedSectionBoundaries(using: frames, sourceDuration: duration)
        var results: [SourceSplit] = []
        for time in times.sorted() {
            try Task.checkCancellation()
            let skip: SourceSplit.Skip
            if time <= .zero || time >= duration {
                skip = .outsideClip
            } else if boundaries.contains(time) {
                skip = .existingBoundary
            } else if let section = next.segments(sourceDuration: duration, snappedBoundaries: boundaries).first(where: {
                $0.kind == .clip && $0.sourceStartTime < time && time < $0.sourceEndTime
            }) {
                if let id = next.insertCut(at: time, in: section, sourceDuration: duration,
                                           snappedBoundaries: boundaries),
                   let index = next.sections.firstIndex(where: { $0.id == id }) {
                    boundaries.insert(time, at: index)
                    results.append(SourceSplit(sourceTime: time, sectionID: id, skip: nil))
                    continue
                }
                skip = .inexactTimeline
            } else {
                skip = .outsidePlayingFootage
            }
            results.append(SourceSplit(sourceTime: time, sectionID: nil, skip: skip))
        }
        try Task.checkCancellation()
        self = next
        return results
    }

    private mutating func insertCut(at sourceTime: CMTime, in segment: TimelineSegment,
                                    sourceDuration: CMTime? = nil, snappedBoundaries: [CMTime]? = nil) -> UUID? {
        guard TimelineTimeMath.isTimelineTime(sourceTime),
              sourceTime > segment.sourceStartTime, sourceTime < segment.sourceEndTime,
              let index = sections.firstIndex(where: { $0.id == segment.sectionID }),
              isNewBoundary(sourceTime, after: index) else { return nil }
        let id = unusedDisplayID()
        let rate = sections[index].rate
        let originalRamp = sections[index].ramp
        let audioMode = sections[index].audioMode
        let slowMotionMethod = sections[index].slowMotionMethod
        let isConformed = sections[index].isConformed
        let gainDB = sections[index].gainDB
        var trailingRamp: SpeedRamp?
        if let originalRamp {
            let span = (segment.sourceEndTime - segment.sourceStartTime).seconds
            let u = span > 0 ? (sourceTime - segment.sourceStartTime).seconds / span : 0
            guard let split = originalRamp.split(atSourceFraction: u) else { return nil }
            sections[index].ramp = split.before
            trailingRamp = split.after
        }
        sections.insert(Section(id: id, start: sourceTime.seconds, startTime: sourceTime, disposition: .keep,
                                rate: trailingRamp == nil ? rate : nil, ramp: trailingRamp,
                                audioMode: audioMode, slowMotionMethod: slowMotionMethod,
                                isConformed: trailingRamp == nil ? isConformed : false,
                                gainDB: gainDB), at: index + 1)
        if let sourceDuration, hasRetimeEdits {
            var boundaries = snappedBoundaries
            boundaries?.insert(sourceTime, at: index + 1)
            let resolved = boundaries.map { segments(sourceDuration: sourceDuration, snappedBoundaries: $0) }
                ?? segments(sourceDuration: sourceDuration)
            if !hasExactSegments(resolved) {
                sections.remove(at: index + 1)
                sections[index].ramp = originalRamp
                return nil
            }
        }
        return id
    }

    private func isNewBoundary(_ time: CMTime, after index: Int) -> Bool {
        guard TimelineTimeMath.isTimelineTime(time), time > sections[index].time() else { return false }
        let following = index + 1
        return !sections.indices.contains(following) || time < sections[following].time()
    }

    private func unusedDisplayID() -> UUID {
        var id = UUID()
        while sections.contains(where: { $0.id == id || $0.hold?.id == id }) { id = UUID() }
        return id
    }

    /// Sets the constant rate (and optional audio pitch mode / slow-motion method) of a visible clip section.
    /// Setting a constant rate clears any speed ramp on that section. A unit rate clears its stored override.
    @discardableResult
    public mutating func setSpeed(segmentID: UUID, rate: RationalRate,
                                  audioMode: SegmentAudioSpeedMode? = nil,
                                  slowMotionMethod: SlowMotionMethod? = nil,
                                  sourceDuration: CMTime) -> Bool {
        let playable = segments(sourceDuration: sourceDuration)
        guard playable.contains(where: { $0.kind == .clip && $0.id == segmentID }),
              let index = sections.firstIndex(where: { $0.id == segmentID }) else { return false }
        var next = self
        next.sections[index].rate = rate.isUnit ? nil : rate
        next.sections[index].ramp = nil
        next.sections[index].isConformed = false
        if let audioMode { next.sections[index].audioMode = audioMode }
        if let slowMotionMethod { next.sections[index].slowMotionMethod = slowMotionMethod }
        guard next.hasExactSegments(next.segments(sourceDuration: sourceDuration)) else { return false }
        self = next
        return true
    }

    /// Sets or clears a continuous `SpeedRamp` on a visible clip section.
    /// Setting a ramp clears any constant rate override; passing `nil` restores 1× constant speed.
    @discardableResult
    public mutating func setSpeedRamp(segmentID: UUID, ramp: SpeedRamp?,
                                      audioMode: SegmentAudioSpeedMode? = nil,
                                      slowMotionMethod: SlowMotionMethod? = nil,
                                      sourceDuration: CMTime) -> Bool {
        let playable = segments(sourceDuration: sourceDuration)
        guard playable.contains(where: { $0.kind == .clip && $0.id == segmentID }),
              let index = sections.firstIndex(where: { $0.id == segmentID }) else { return false }
        var next = self
        next.sections[index].ramp = ramp
        next.sections[index].rate = nil
        next.sections[index].isConformed = false
        if let audioMode { next.sections[index].audioMode = audioMode }
        if let slowMotionMethod { next.sections[index].slowMotionMethod = slowMotionMethod }
        guard next.hasExactSegments(next.segments(sourceDuration: sourceDuration)) else { return false }
        self = next
        return true
    }

    /// Updates the hold duration (`0.1...60.0` s) of an existing freeze segment in-place, preserving its ID.
    @discardableResult
    public mutating func setFreezeDuration(segmentID: UUID, duration: CMTime, sourceDuration: CMTime) -> Bool {
        guard TimelineTimeMath.isExactTime(duration),
              duration.seconds >= 0.1 - 1e-9, duration.seconds <= 60.0 + 1e-9,
              let index = sections.firstIndex(where: { $0.disposition == .keep && $0.hold?.id == segmentID }),
              let hold = sections[index].hold else { return false }
        var next = self
        next.sections[index].hold = Hold(id: hold.id, duration: duration)
        guard next.hasExactSegments(next.segments(sourceDuration: sourceDuration)) else { return false }
        self = next
        return true
    }

    /// Conforms all playable sections 1:1 from `sourceFPS` to `target` (or clears conform when `target == nil`).
    @discardableResult
    public mutating func conform(sourceFPS: Double, sourceFrameDuration: CMTime? = nil,
                                 to target: FrameRate?, sourceDuration: CMTime) -> Bool {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return false }
        var next = self
        if let target {
            guard let rate = HighFPSConform.rate(from: sourceFPS, sourceFrameDuration: sourceFrameDuration, to: target) else {
                return false
            }
            next.conformedFrameRate = target
            for index in next.sections.indices where next.sections[index].disposition == .keep {
                next.sections[index].ramp = nil
                next.sections[index].rate = rate.isUnit ? nil : rate
                next.sections[index].isConformed = !rate.isUnit
            }
        } else {
            next.conformedFrameRate = nil
            for index in next.sections.indices {
                next.sections[index].isConformed = false
                if next.sections[index].disposition == .keep {
                    next.sections[index].ramp = nil
                    next.sections[index].rate = nil
                }
            }
        }
        guard next.hasExactSegments(next.segments(sourceDuration: sourceDuration)) else { return false }
        self = next
        return true
    }

    /// Resets speed, speed ramp, audio pitch mode, and slow-motion method on one clip section back to 1× defaults.
    @discardableResult
    public mutating func resetSpeed(segmentID: UUID, sourceDuration: CMTime) -> Bool {
        let playable = segments(sourceDuration: sourceDuration)
        guard playable.contains(where: { $0.kind == .clip && $0.id == segmentID }),
              let index = sections.firstIndex(where: { $0.id == segmentID }) else { return false }
        var next = self
        next.sections[index].rate = nil
        next.sections[index].ramp = nil
        next.sections[index].audioMode = .keepPitch
        next.sections[index].slowMotionMethod = .automatic
        next.sections[index].isConformed = false
        guard next.hasExactSegments(next.segments(sourceDuration: sourceDuration)) else { return false }
        self = next
        return true
    }

    /// Returns the stored volume in dB for a kept section, or `nil` for freezes, gaps, removed or unknown IDs.
    public func shotVolume(segmentID: UUID) -> Double? {
        sections.first { $0.disposition == .keep && $0.id == segmentID }?.gainDB
    }

    /// Sets a clip shot's volume in dB, clamped to `shotVolumeRange`.
    /// Rejects non-finite values, freezes, gaps, unknown IDs, and Silent (`.mute`) shots.
    @discardableResult
    public mutating func setShotVolume(segmentID: UUID, gainDB: Double, sourceDuration: CMTime) -> Bool {
        guard gainDB.isFinite else { return false }
        let playable = segments(sourceDuration: sourceDuration)
        guard let segment = playable.first(where: { $0.kind == .clip && $0.id == segmentID }),
              segment.audioMode != .mute,
              let index = sections.firstIndex(where: { $0.id == segmentID && $0.disposition == .keep }) else {
            return false
        }
        sections[index].gainDB = Self.clampShotVolume(gainDB)
        return true
    }

    /// Sets the volume in dB on every visible clip shot that isn't Silent.
    /// Passing `0` resets every shot, including Silent shots' stored values.
    @discardableResult
    public mutating func setAllShotVolumes(gainDB: Double, sourceDuration: CMTime) -> Bool {
        guard gainDB.isFinite else { return false }
        let clamped = Self.clampShotVolume(gainDB)
        let visibleClips = segments(sourceDuration: sourceDuration).filter { $0.kind == .clip }
        guard !visibleClips.isEmpty else { return false }
        if clamped == 0 {
            for index in sections.indices {
                sections[index].gainDB = 0
            }
            return true
        }
        let audibleIDs = Set(visibleClips.filter { $0.audioMode != .mute }.map(\.sectionID))
        guard !audibleIDs.isEmpty else { return false }
        var matched = false
        for index in sections.indices where sections[index].disposition == .keep && audibleIDs.contains(sections[index].id) {
            sections[index].gainDB = clamped
            matched = true
        }
        return matched
    }

    /// Inserts a hold at a source sample timestamp on the timeline's resolved source grid.
    /// The returned ID identifies the displayed freeze. Its owning clip retains its rate.
    @discardableResult
    public mutating func insertFreezeFrame(at sourceSampleTime: CMTime, duration: CMTime,
                                           sourceDuration: CMTime) -> UUID? {
        insertFreezeFrame(at: sourceSampleTime, duration: duration, sourceDuration: sourceDuration,
                          boundaries: nil)
    }

    /// Holds the displayed video sample, reusing a cut already on that sample.
    @discardableResult
    public mutating func insertFreezeFrame(atEditedTime editedTime: CMTime, duration: CMTime,
                                           sourceDuration: CMTime, using frames: VideoFrameTimeline) async throws -> UUID? {
        guard TimelineTimeMath.isExactTime(sourceDuration), sourceDuration > .zero,
              TimelineTimeMath.isExactTime(duration), duration > .zero else { return nil }
        let boundaries = try await snappedSectionBoundaries(using: frames, sourceDuration: sourceDuration)
        let resolved = segments(sourceDuration: sourceDuration, snappedBoundaries: boundaries)
        guard let end = resolved.last?.endTime, editedTime >= .zero, editedTime < end else { return nil }
        let displayedTime: CMTime
        if hasRetimeEdits {
            guard let tick = await frames.retimedTime(from: editedTime, by: 0, end: end,
                                                      frameDuration: conformedFrameRate?.frameDuration) else { return nil }
            displayedTime = tick
        } else {
            displayedTime = editedTime
        }
        guard let clip = TimelineSegment.containing(displayedTime, in: resolved), clip.kind == .clip,
              let sample = try await frames.displayedSample(at: clip.sourceTime(at: displayedTime)),
              clip.sourceStartTime <= sample, sample < clip.sourceEndTime else { return nil }
        try Task.checkCancellation()
        return insertFreezeFrame(at: sample, duration: duration, sourceDuration: sourceDuration, boundaries: boundaries)
    }

    private mutating func insertFreezeFrame(at sample: CMTime, duration: CMTime,
                                            sourceDuration: CMTime, boundaries: [CMTime]?) -> UUID? {
        guard TimelineTimeMath.isExactTime(sample), TimelineTimeMath.isExactTime(duration),
              duration > .zero else { return nil }
        let resolved = boundaries.map { segments(sourceDuration: sourceDuration, snappedBoundaries: $0) }
            ?? segments(sourceDuration: sourceDuration)
        guard let clip = resolved.first(where: {
            $0.kind == .clip && $0.sourceStartTime <= sample && sample < $0.sourceEndTime
        }), let owner = sections.firstIndex(where: { $0.id == clip.id }) else { return nil }

        var next = self
        let index: Int
        var updatedBoundaries = boundaries
        if sample == clip.sourceStartTime {
            guard sections[owner].hold == nil else { return nil }
            index = owner
        } else {
            guard next.insertCut(at: sample, in: clip) != nil else { return nil }
            index = owner + 1
            updatedBoundaries?.insert(sample, at: index)
        }

        let id = next.unusedDisplayID()
        next.sections[index].hold = Hold(id: id, duration: duration)
        let updated = updatedBoundaries.map { next.segments(sourceDuration: sourceDuration, snappedBoundaries: $0) }
            ?? next.segments(sourceDuration: sourceDuration)
        guard next.hasExactSegments(updated) else { return nil }
        self = next
        return id
    }

    /// Removes a displayed freeze without changing its owning cut or clip rate.
    @discardableResult
    public mutating func removeFreezeFrame(segmentID: UUID) -> Bool {
        guard let index = sections.firstIndex(where: { $0.disposition == .keep && $0.hold?.id == segmentID }) else {
            return false
        }
        sections[index].hold = nil
        return true
    }

    private func hasExactSegments(_ segments: [TimelineSegment]) -> Bool {
        !segments.isEmpty && segments.allSatisfy {
            TimelineTimeMath.isExactTime($0.startTime) && TimelineTimeMath.isExactTime($0.endTime) &&
                TimelineTimeMath.isExactTime($0.sourceStartTime) && TimelineTimeMath.isExactTime($0.sourceEndTime)
        }
    }

    /// Steps across the edited timeline by an exact number of frames.
    /// Retimed clips use the native output grid. Cut-only clips step through source samples.
    public func steppedEditedTime(from editedTime: CMTime, by frames: Int,
                                  using timeline: VideoFrameTimeline) async throws -> CMTime? {
        if hasRetimeEdits {
            let segments = try await timeline.retimedSegments(for: self)
            guard let end = segments.last?.endTime else { return nil }
            return await timeline.retimedTime(from: editedTime, by: frames, end: end,
                                              frameDuration: conformedFrameRate?.frameDuration)
        }
        guard TimelineTimeMath.isTimelineTime(editedTime) else { return nil }
        let sourceDuration = Self.roundedTime(timeline.duration)
        guard sourceDuration > .zero else { return nil }
        let snappedBoundaries = try await snappedSectionBoundaries(using: timeline, sourceDuration: sourceDuration)
        let segments = segments(sourceDuration: sourceDuration, snappedBoundaries: snappedBoundaries)
        guard let firstSegment = segments.first, let lastSegment = segments.last else { return nil }

        let gapStep = FrameRate.matching(timeline.fps).frameDuration
        var cursor = min(max(editedTime, firstSegment.startTime), lastSegment.endTime)

        func segmentIndex(for time: CMTime) -> Int {
            if time <= firstSegment.startTime { return 0 }
            if time >= lastSegment.endTime { return segments.count - 1 }
            return segments.firstIndex { $0.startTime <= time && time < $0.endTime } ?? (segments.count - 1)
        }

        func firstSample(in segment: TimelineSegment) async throws -> CMTime {
            var sample = try await timeline.steppedTimestamp(from: Self.sampleProbe(segment.sourceStartTime), by: 0)
            if sample < segment.sourceStartTime {
                let next = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: 1)
                if next < segment.sourceEndTime { sample = next }
            }
            return sample
        }

        func lastSample(in segment: TimelineSegment) async throws -> CMTime {
            var sample = try await timeline.steppedTimestamp(from: Self.sampleProbe(segment.sourceEndTime), by: 0)
            if sample >= segment.sourceEndTime {
                let previous = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: -1)
                if previous >= segment.sourceStartTime { sample = previous }
            }
            return sample
        }

        func currentSample(at time: CMTime, in segment: TimelineSegment) async throws -> CMTime {
            let sourcePos = segment.sourceTime(at: time)
            var sample = try await timeline.steppedTimestamp(from: Self.sampleProbe(sourcePos), by: 0)
            if sample >= segment.sourceEndTime {
                let previous = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: -1)
                if previous >= segment.sourceStartTime { sample = previous }
            } else if sample < segment.sourceStartTime {
                let next = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: 1)
                if next < segment.sourceEndTime { sample = next }
            }
            return sample
        }

        if frames == 0 {
            let index = segmentIndex(for: cursor)
            let segment = segments[index]
            guard !segment.isGap else { return cursor }
            let sample = try await currentSample(at: cursor, in: segment)
            return segment.editedTime(forSourceTime: sample)
        }

        let direction = frames > 0 ? 1 : -1
        for _ in 0..<frames.magnitude {
            let index = segmentIndex(for: cursor)
            let segment = segments[index]
            if segment.isGap {
                if direction > 0 {
                    let next = cursor + gapStep
                    if next < segment.endTime {
                        cursor = next
                    } else if index + 1 < segments.count {
                        let following = segments[index + 1]
                        if following.isGap {
                            cursor = following.startTime
                        } else {
                            let sample = try await firstSample(in: following)
                            cursor = following.editedTime(forSourceTime: sample)
                        }
                    } else {
                        cursor = max(segment.startTime, segment.endTime - gapStep)
                        break
                    }
                } else {
                    let previous = cursor - gapStep
                    if previous >= segment.startTime {
                        cursor = previous
                    } else if index > 0 {
                        let preceding = segments[index - 1]
                        if preceding.isGap {
                            cursor = max(preceding.startTime, preceding.endTime - gapStep)
                        } else {
                            let sample = try await lastSample(in: preceding)
                            cursor = preceding.editedTime(forSourceTime: sample)
                        }
                    } else {
                        cursor = segment.startTime
                        break
                    }
                }
                continue
            }

            let sample = try await currentSample(at: cursor, in: segment)
            let stepped = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: direction)
            if direction > 0 {
                if stepped > sample, stepped < segment.sourceEndTime {
                    cursor = segment.editedTime(forSourceTime: stepped)
                } else if index + 1 < segments.count {
                    let following = segments[index + 1]
                    if following.isGap {
                        cursor = following.startTime
                    } else {
                        let nextFirst = try await firstSample(in: following)
                        cursor = following.editedTime(forSourceTime: nextFirst)
                    }
                } else {
                    cursor = segment.editedTime(forSourceTime: sample)
                    break
                }
            } else {
                if stepped < sample, stepped >= segment.sourceStartTime {
                    cursor = segment.editedTime(forSourceTime: stepped)
                } else if index > 0 {
                    let preceding = segments[index - 1]
                    if preceding.isGap {
                        cursor = max(preceding.startTime, preceding.endTime - gapStep)
                    } else {
                        let prevLast = try await lastSample(in: preceding)
                        cursor = preceding.editedTime(forSourceTime: prevLast)
                    }
                } else {
                    cursor = segment.editedTime(forSourceTime: sample)
                    break
                }
            }
        }
        return cursor
    }

    /// Delete a section, or close an existing gap with ripple deletion. Keep one playable section.
    @discardableResult
    public mutating func delete(segmentID: UUID, sourceDuration: Double) -> Bool {
        if removeFreezeFrame(segmentID: segmentID) { return true }
        let visible = segments(sourceDuration: sourceDuration)
        guard let segment = visible.first(where: { $0.id == segmentID }),
              let index = sections.firstIndex(where: { $0.id == segmentID }) else { return false }
        if segment.isGap {
            guard rippleDelete else { return false }
        } else {
            guard visible.filter({ $0.kind == .clip }).count > 1 else { return false }
        }
        sections[index].setDisposition(rippleDelete ? .remove : .gap)
        pruneOrphanedTransitions()
        return true
    }

    public mutating func reset() {
        sections = [Section(id: Self.firstSectionID, start: 0, disposition: .keep)]
        conformedFrameRate = nil
        transitions = []
    }

    /// Selects which moments `keepOnlyMoments` retains.
    public enum MomentKeepOnlyScope: String, Codable, CaseIterable, Hashable, Sendable {
        case auto, kept, all
    }

    /// Extracts source-time ranges for `keepOnly` from a resolved moment list.
    /// `.auto` uses kept moments when any exist, otherwise all suggestions.
    public static func sourceRanges(for moments: [Moment], scope: MomentKeepOnlyScope) -> [Range<CMTime>] {
        let selected: [Moment]
        switch scope {
        case .kept:
            selected = moments.filter { $0.state == .kept }
        case .all:
            selected = moments.filter { $0.state == .kept || $0.state == .suggested }
        case .auto:
            let kept = moments.filter { $0.state == .kept }
            selected = kept.isEmpty ? moments.filter { $0.state == .suggested } : kept
        }
        return selected.map { $0.sourceStart..<$0.sourceEnd }
    }

    /// Keeps only the specified source-time ranges within currently visible `.clip` footage,
    /// marking every non-retained span `.remove` (ripple-deleted) while preserving existing speed rates.
    /// `keepsGaps` keeps gaps, with their holds, wherever they overlap `sourceRanges`, instead of closing them.
    /// Returns `false` if no retained range overlaps visible footage or the resulting timeline is unchanged.
    @discardableResult
    public mutating func keepOnly(sourceRanges: [Range<CMTime>], sourceDuration: CMTime, keepsGaps: Bool = false,
                                  makeID: () -> UUID = { UUID() }) -> Bool {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return false }
        let clamped: [Range<CMTime>] = sourceRanges.compactMap { range in
            guard TimelineTimeMath.isTimelineTime(range.lowerBound),
                  TimelineTimeMath.isTimelineTime(range.upperBound) else { return nil }
            let start = max(.zero, min(sourceDuration, range.lowerBound))
            let end = max(.zero, min(sourceDuration, range.upperBound))
            return start < end ? start..<end : nil
        }.sorted { lhs, rhs in
            lhs.lowerBound == rhs.lowerBound ? lhs.upperBound < rhs.upperBound : lhs.lowerBound < rhs.lowerBound
        }
        guard !clamped.isEmpty else { return false }

        var merged: [Range<CMTime>] = []
        for range in clamped {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }

        struct SpanPiece {
            let start: CMTime
            let end: CMTime
            let disposition: Disposition
            let rate: RationalRate?
            let ramp: SpeedRamp?
            let audioMode: SegmentAudioSpeedMode
            let slowMotionMethod: SlowMotionMethod
            let isConformed: Bool
            let gainDB: Double
            let hold: Hold?
            let reuseID: UUID?
            let wasRemoved: Bool
        }

        var rawPieces: [SpanPiece] = []
        var retainedAny = false

        for (index, section) in sections.enumerated() {
            let start = index == 0 ? .zero : min(section.time(), sourceDuration)
            let nextStart = index + 1 < sections.count ? min(sections[index + 1].time(), sourceDuration) : sourceDuration
            guard start < nextStart else { continue }
            let keepAsGap = keepsGaps && section.disposition == .gap
            guard section.disposition == .keep || keepAsGap else {
                rawPieces.append(SpanPiece(start: start, end: nextStart, disposition: .remove,
                                           rate: nil, ramp: nil, audioMode: .keepPitch, slowMotionMethod: .automatic,
                                           isConformed: false, gainDB: 0, hold: nil,
                                           reuseID: start == .zero ? Self.firstSectionID : section.id,
                                           wasRemoved: section.disposition == .remove))
                continue
            }

            var cursor = start
            for keepRange in merged {
                guard keepRange.upperBound > cursor else { continue }
                if keepRange.lowerBound >= nextStart { break }
                let overlapStart = max(cursor, keepRange.lowerBound)
                let overlapEnd = min(nextStart, keepRange.upperBound)
                guard overlapStart < overlapEnd else { continue }

                if cursor < overlapStart {
                    rawPieces.append(SpanPiece(start: cursor, end: overlapStart, disposition: .remove,
                                               rate: nil, ramp: nil, audioMode: .keepPitch, slowMotionMethod: .automatic,
                                               isConformed: false, gainDB: 0, hold: nil,
                                               reuseID: cursor == .zero ? Self.firstSectionID : nil,
                                               wasRemoved: false))
                }
                let atSectionStart = overlapStart == start
                if keepAsGap {
                    rawPieces.append(SpanPiece(start: overlapStart, end: overlapEnd, disposition: .gap,
                                               rate: nil, ramp: nil, audioMode: .keepPitch, slowMotionMethod: .automatic,
                                               isConformed: false, gainDB: 0,
                                               hold: atSectionStart ? section.hold : nil,
                                               reuseID: atSectionStart ? section.id : nil,
                                               wasRemoved: false))
                    cursor = overlapEnd
                    continue
                }
                let pieceRamp: SpeedRamp?
                if let ramp = section.ramp {
                    if overlapStart == start && overlapEnd == nextStart {
                        pieceRamp = ramp
                    } else {
                        let span = (nextStart - start).seconds
                        let u0 = span > 0 ? min(1.0, max(0.0, (overlapStart - start).seconds / span)) : 0.0
                        let u1 = span > 0 ? min(1.0, max(u0, (overlapEnd - start).seconds / span)) : 1.0
                        var sliced: SpeedRamp? = ramp
                        if u1 < 1.0 - SpeedRamp.minimumPointSpacing {
                            sliced = sliced?.split(atSourceFraction: u1)?.before
                        }
                        if u0 > SpeedRamp.minimumPointSpacing, u1 > SpeedRamp.minimumPointSpacing {
                            let localU0 = u0 / min(1.0, u1)
                            if localU0 > SpeedRamp.minimumPointSpacing && localU0 < 1.0 - SpeedRamp.minimumPointSpacing {
                                sliced = sliced?.split(atSourceFraction: localU0)?.after
                            }
                        }
                        pieceRamp = sliced ?? SpeedRamp(points: [
                            SpeedRampPoint(sourceFraction: 0, rate: ramp.rate(atSourceFraction: u0)),
                            SpeedRampPoint(sourceFraction: 1, rate: ramp.rate(atSourceFraction: u1)),
                        ])
                    }
                } else {
                    pieceRamp = nil
                }
                rawPieces.append(SpanPiece(start: overlapStart, end: overlapEnd, disposition: .keep,
                                           rate: pieceRamp == nil ? section.rate : nil,
                                           ramp: pieceRamp,
                                           audioMode: section.audioMode,
                                           slowMotionMethod: section.slowMotionMethod,
                                           isConformed: pieceRamp == nil ? section.isConformed : false,
                                           gainDB: section.gainDB,
                                           hold: atSectionStart ? section.hold : nil,
                                           reuseID: atSectionStart ? section.id : nil,
                                           wasRemoved: false))
                retainedAny = true
                cursor = overlapEnd
            }
            if cursor < nextStart {
                rawPieces.append(SpanPiece(start: cursor, end: nextStart, disposition: .remove,
                                           rate: nil, ramp: nil, audioMode: .keepPitch, slowMotionMethod: .automatic,
                                           isConformed: false, gainDB: 0, hold: nil,
                                           reuseID: cursor == .zero ? Self.firstSectionID : nil,
                                           wasRemoved: false))
            }
        }

        guard retainedAny else { return false }

        // Coalesce adjacent `.remove` pieces only when both were already `.remove` so pre-existing
        // section boundaries transitioning from `.keep`/`.gap` to `.remove` stay replayable in Automation.
        var compacted: [SpanPiece] = []
        for piece in rawPieces {
            if piece.disposition == .remove, piece.wasRemoved,
               let last = compacted.last, last.disposition == .remove, last.wasRemoved {
                compacted[compacted.count - 1] = SpanPiece(start: last.start, end: piece.end, disposition: .remove,
                                                           rate: nil, ramp: nil, audioMode: .keepPitch,
                                                           slowMotionMethod: .automatic, isConformed: false,
                                                           gainDB: 0,
                                                           hold: nil, reuseID: last.reuseID,
                                                           wasRemoved: true)
            } else {
                compacted.append(piece)
            }
        }

        var next = self
        var usedIDs: Set<UUID> = []
        var rebuilt: [Section] = []
        rebuilt.reserveCapacity(compacted.count)
        for (index, piece) in compacted.enumerated() {
            let id: UUID
            if index == 0, piece.start == .zero, usedIDs.insert(Self.firstSectionID).inserted {
                id = Self.firstSectionID
            } else if let reuse = piece.reuseID, usedIDs.insert(reuse).inserted {
                id = reuse
            } else {
                var fresh = makeID()
                while !usedIDs.insert(fresh).inserted { fresh = makeID() }
                id = fresh
            }
            var built = Section(id: id, start: piece.start.seconds, startTime: piece.start,
                                disposition: piece.disposition,
                                rate: piece.disposition == .keep ? piece.rate : nil,
                                ramp: piece.disposition == .keep ? piece.ramp : nil,
                                audioMode: piece.disposition == .keep ? piece.audioMode : .keepPitch,
                                slowMotionMethod: piece.disposition == .keep ? piece.slowMotionMethod : .automatic,
                                isConformed: piece.disposition == .keep ? piece.isConformed : false,
                                gainDB: piece.disposition == .keep ? piece.gainDB : 0)
            if (piece.disposition == .keep || (keepsGaps && piece.disposition == .gap)),
               let hold = piece.hold, usedIDs.insert(hold.id).inserted {
                built.hold = hold
            }
            rebuilt.append(built)
        }

        next.sections = rebuilt
        next.pruneOrphanedTransitions()
        let resolvedBefore = segments(sourceDuration: sourceDuration)
        let resolvedAfter = next.segments(sourceDuration: sourceDuration)
        guard resolvedAfter.contains(where: { $0.kind == .clip }) else { return false }
        if next.hasRetimeEdits, !next.hasExactSegments(resolvedAfter) { return false }

        // No-op guard: if visible segments already match identically in source bounds, kind, and rate, return false.
        let samePlayback = resolvedBefore.count == resolvedAfter.count && zip(resolvedBefore, resolvedAfter).allSatisfy { lhs, rhs in
            lhs.kind == rhs.kind && lhs.sourceStartTime == rhs.sourceStartTime &&
                lhs.sourceEndTime == rhs.sourceEndTime && lhs.rationalRate == rhs.rationalRate &&
                lhs.ramp == rhs.ramp && lhs.audioMode == rhs.audioMode && lhs.slowMotionMethod == rhs.slowMotionMethod &&
                lhs.isConformed == rhs.isConformed && lhs.gainDB == rhs.gainDB &&
                lhs.startTime == rhs.startTime && lhs.endTime == rhs.endTime
        }
        guard !samePlayback else { return false }

        self = next
        return true
    }

    /// Convenience wrapper that keeps only the source ranges of `moments` matching `scope`.
    @discardableResult
    public mutating func keepOnlyMoments(_ moments: [Moment], scope: MomentKeepOnlyScope = .auto,
                                         sourceDuration: CMTime) -> Bool {
        keepOnly(sourceRanges: Self.sourceRanges(for: moments, scope: scope), sourceDuration: sourceDuration)
    }

    /// Ripple-removes the specified half-open source-time ranges from currently visible `.clip` footage,
    /// preserving unaffected gaps, existing removals, speeds, ramps, holds, shot volumes, transitions,
    /// and the saved `rippleDelete` preference. Returns `false` if nothing changes or if removing the
    /// ranges would leave no playable footage.
    @discardableResult
    public mutating func remove(sourceRanges: [Range<CMTime>], sourceDuration: CMTime) -> Bool {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return false }
        let clamped: [Range<CMTime>] = sourceRanges.compactMap { range in
            guard TimelineTimeMath.isTimelineTime(range.lowerBound),
                  TimelineTimeMath.isTimelineTime(range.upperBound) else { return nil }
            let start = max(.zero, min(sourceDuration, range.lowerBound))
            let end = max(.zero, min(sourceDuration, range.upperBound))
            return start < end ? start..<end : nil
        }.sorted { lhs, rhs in
            lhs.lowerBound == rhs.lowerBound ? lhs.upperBound < rhs.upperBound : lhs.lowerBound < rhs.lowerBound
        }
        guard !clamped.isEmpty else { return false }

        var merged: [Range<CMTime>] = []
        for range in clamped {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }

        struct SpanPiece {
            let start: CMTime
            let end: CMTime
            let disposition: Disposition
            let rate: RationalRate?
            let ramp: SpeedRamp?
            let audioMode: SegmentAudioSpeedMode
            let slowMotionMethod: SlowMotionMethod
            let isConformed: Bool
            let gainDB: Double
            let hold: Hold?
            let reuseID: UUID?
            let wasRemoved: Bool
        }

        func slicedRamp(for section: Section, pieceStart: CMTime, pieceEnd: CMTime,
                        sectionStart: CMTime, sectionEnd: CMTime) -> SpeedRamp? {
            guard let ramp = section.ramp else { return nil }
            if pieceStart == sectionStart && pieceEnd == sectionEnd { return ramp }
            let span = (sectionEnd - sectionStart).seconds
            let u0 = span > 0 ? min(1.0, max(0.0, (pieceStart - sectionStart).seconds / span)) : 0.0
            let u1 = span > 0 ? min(1.0, max(u0, (pieceEnd - sectionStart).seconds / span)) : 1.0
            var sliced: SpeedRamp? = ramp
            if u1 < 1.0 - SpeedRamp.minimumPointSpacing {
                sliced = sliced?.split(atSourceFraction: u1)?.before
            }
            if u0 > SpeedRamp.minimumPointSpacing, u1 > SpeedRamp.minimumPointSpacing {
                let localU0 = u0 / min(1.0, u1)
                if localU0 > SpeedRamp.minimumPointSpacing && localU0 < 1.0 - SpeedRamp.minimumPointSpacing {
                    sliced = sliced?.split(atSourceFraction: localU0)?.after
                }
            }
            return sliced ?? SpeedRamp(points: [
                SpeedRampPoint(sourceFraction: 0, rate: ramp.rate(atSourceFraction: u0)),
                SpeedRampPoint(sourceFraction: 1, rate: ramp.rate(atSourceFraction: u1)),
            ])
        }

        var rawPieces: [SpanPiece] = []
        var removedAny = false

        for (index, section) in sections.enumerated() {
            let start = index == 0 ? .zero : min(section.time(), sourceDuration)
            let nextStart = index + 1 < sections.count ? min(sections[index + 1].time(), sourceDuration) : sourceDuration
            guard start < nextStart else { continue }
            guard section.disposition == .keep else {
                rawPieces.append(SpanPiece(start: start, end: nextStart, disposition: section.disposition,
                                           rate: section.disposition == .gap ? section.rate : nil,
                                           ramp: section.disposition == .gap ? section.ramp : nil,
                                           audioMode: section.disposition == .gap ? section.audioMode : .keepPitch,
                                           slowMotionMethod: section.disposition == .gap ? section.slowMotionMethod : .automatic,
                                           isConformed: false, gainDB: 0,
                                           hold: section.disposition == .gap ? section.hold : nil,
                                           reuseID: start == .zero ? Self.firstSectionID : section.id,
                                           wasRemoved: section.disposition == .remove))
                continue
            }

            var cursor = start
            for cutRange in merged {
                guard cutRange.upperBound > cursor else { continue }
                if cutRange.lowerBound >= nextStart { break }
                let overlapStart = max(cursor, cutRange.lowerBound)
                let overlapEnd = min(nextStart, cutRange.upperBound)
                guard overlapStart < overlapEnd else { continue }

                if cursor < overlapStart {
                    let atSectionStart = cursor == start
                    let pieceRamp = slicedRamp(for: section, pieceStart: cursor, pieceEnd: overlapStart,
                                               sectionStart: start, sectionEnd: nextStart)
                    rawPieces.append(SpanPiece(start: cursor, end: overlapStart, disposition: .keep,
                                               rate: pieceRamp == nil ? section.rate : nil,
                                               ramp: pieceRamp,
                                               audioMode: section.audioMode,
                                               slowMotionMethod: section.slowMotionMethod,
                                               isConformed: pieceRamp == nil ? section.isConformed : false,
                                               gainDB: section.gainDB,
                                               hold: atSectionStart ? section.hold : nil,
                                               reuseID: atSectionStart ? section.id : nil,
                                               wasRemoved: false))
                }
                rawPieces.append(SpanPiece(start: overlapStart, end: overlapEnd, disposition: .remove,
                                           rate: nil, ramp: nil, audioMode: .keepPitch, slowMotionMethod: .automatic,
                                           isConformed: false, gainDB: 0, hold: nil,
                                           reuseID: overlapStart == .zero ? Self.firstSectionID : nil,
                                           wasRemoved: false))
                removedAny = true
                cursor = overlapEnd
            }
            if cursor < nextStart {
                let atSectionStart = cursor == start
                let pieceRamp = slicedRamp(for: section, pieceStart: cursor, pieceEnd: nextStart,
                                           sectionStart: start, sectionEnd: nextStart)
                rawPieces.append(SpanPiece(start: cursor, end: nextStart, disposition: .keep,
                                           rate: pieceRamp == nil ? section.rate : nil,
                                           ramp: pieceRamp,
                                           audioMode: section.audioMode,
                                           slowMotionMethod: section.slowMotionMethod,
                                           isConformed: pieceRamp == nil ? section.isConformed : false,
                                           gainDB: section.gainDB,
                                           hold: atSectionStart ? section.hold : nil,
                                           reuseID: atSectionStart ? section.id : nil,
                                           wasRemoved: false))
            }
        }

        guard removedAny else { return false }

        var compacted: [SpanPiece] = []
        for piece in rawPieces {
            if piece.disposition == .remove, piece.wasRemoved,
               let last = compacted.last, last.disposition == .remove, last.wasRemoved {
                compacted[compacted.count - 1] = SpanPiece(start: last.start, end: piece.end, disposition: .remove,
                                                           rate: nil, ramp: nil, audioMode: .keepPitch,
                                                           slowMotionMethod: .automatic, isConformed: false,
                                                           gainDB: 0, hold: nil, reuseID: last.reuseID,
                                                           wasRemoved: true)
            } else {
                compacted.append(piece)
            }
        }

        var next = self
        var usedIDs: Set<UUID> = []
        var rebuilt: [Section] = []
        rebuilt.reserveCapacity(compacted.count)
        for (index, piece) in compacted.enumerated() {
            let id: UUID
            if index == 0, piece.start == .zero, usedIDs.insert(Self.firstSectionID).inserted {
                id = Self.firstSectionID
            } else if let reuse = piece.reuseID, usedIDs.insert(reuse).inserted {
                id = reuse
            } else {
                var fresh = UUID()
                while !usedIDs.insert(fresh).inserted { fresh = UUID() }
                id = fresh
            }
            var built = Section(id: id, start: piece.start.seconds, startTime: piece.start,
                                disposition: piece.disposition,
                                rate: piece.disposition == .remove ? nil : piece.rate,
                                ramp: piece.disposition == .remove ? nil : piece.ramp,
                                audioMode: piece.disposition == .remove ? .keepPitch : piece.audioMode,
                                slowMotionMethod: piece.disposition == .remove ? .automatic : piece.slowMotionMethod,
                                isConformed: piece.disposition == .keep ? piece.isConformed : false,
                                gainDB: piece.disposition == .keep ? piece.gainDB : 0)
            if piece.disposition != .remove, let hold = piece.hold, usedIDs.insert(hold.id).inserted {
                built.hold = hold
            }
            rebuilt.append(built)
        }

        next.sections = rebuilt
        next.pruneOrphanedTransitions()
        let resolvedBefore = segments(sourceDuration: sourceDuration)
        let resolvedAfter = next.segments(sourceDuration: sourceDuration)
        guard resolvedAfter.contains(where: { $0.kind == .clip }) else { return false }
        if next.hasRetimeEdits, !next.hasExactSegments(resolvedAfter) { return false }

        let samePlayback = resolvedBefore.count == resolvedAfter.count && zip(resolvedBefore, resolvedAfter).allSatisfy { lhs, rhs in
            lhs.kind == rhs.kind && lhs.sourceStartTime == rhs.sourceStartTime &&
                lhs.sourceEndTime == rhs.sourceEndTime && lhs.rationalRate == rhs.rationalRate &&
                lhs.ramp == rhs.ramp && lhs.audioMode == rhs.audioMode && lhs.slowMotionMethod == rhs.slowMotionMethod &&
                lhs.isConformed == rhs.isConformed && lhs.gainDB == rhs.gainDB &&
                lhs.startTime == rhs.startTime && lhs.endTime == rhs.endTime
        }
        guard !samePlayback else { return false }

        self = next
        return true
    }

    // Scrub positions use edited time. Recorded cuts are stored in source time so earlier
    // deletions do not change the location of a later cut during replay.
    package struct AutomationChange: Codable, Sendable {
        fileprivate struct DispositionChange: Codable, Sendable {
            let start: Double
            let end: Double?
            let before: Disposition
            let after: Disposition
        }

        fileprivate struct RecordedTime: Codable, Sendable {
            let value: Int64
            let timescale: Int32

            init(_ time: CMTime) {
                self.value = time.value
                self.timescale = time.timescale
            }

            var time: CMTime { CMTime(value: value, timescale: timescale) }
            var isValid: Bool { value >= 0 && timescale > 0 }
        }

        fileprivate struct RecordedRate: Codable, Sendable {
            let numerator: Int32
            let denominator: Int32

            init(_ rate: RationalRate?) {
                numerator = rate?.numerator ?? 1
                denominator = rate?.denominator ?? 1
            }

            var rate: RationalRate? { RationalRate(numerator: numerator, denominator: denominator) }
        }

        fileprivate enum HoldChange: Codable, Sendable {
            case remove
            case set(duration: RecordedTime)

            var isValid: Bool {
                if case let .set(duration) = self { return duration.isValid && duration.value > 0 }
                return true
            }
        }

        fileprivate struct RetimeChange: Codable, Sendable {
            let start: RecordedTime
            // Absence identifies the trailing section, which extends to the target's duration.
            let end: RecordedTime?
            let rate: RecordedRate?
            let hold: HoldChange?
            let ramp: SpeedRamp?
            let clearsRamp: Bool?
            let audioMode: SegmentAudioSpeedMode?
            let slowMotionMethod: SlowMotionMethod?
            let isConformed: Bool?

            init(start: RecordedTime, end: RecordedTime?, rate: RecordedRate?, hold: HoldChange?,
                 ramp: SpeedRamp? = nil, clearsRamp: Bool? = nil,
                 audioMode: SegmentAudioSpeedMode? = nil, slowMotionMethod: SlowMotionMethod? = nil,
                 isConformed: Bool? = nil) {
                self.start = start
                self.end = end
                self.rate = rate
                self.hold = hold
                self.ramp = ramp
                self.clearsRamp = clearsRamp
                self.audioMode = audioMode
                self.slowMotionMethod = slowMotionMethod
                self.isConformed = isConformed
            }

            var usesV14Features: Bool {
                ramp != nil || clearsRamp == true || audioMode != nil || slowMotionMethod != nil || isConformed != nil
            }
        }

        fileprivate struct MergeRetime: Codable, Sendable {
            let start: RecordedTime
            let end: RecordedTime?
            let rate: RecordedRate
            let holdDuration: RecordedTime?
            let ramp: SpeedRamp?
            let audioMode: SegmentAudioSpeedMode?
            let slowMotionMethod: SlowMotionMethod?

            init(start: RecordedTime, end: RecordedTime?, rate: RecordedRate, holdDuration: RecordedTime?,
                 ramp: SpeedRamp? = nil, audioMode: SegmentAudioSpeedMode? = nil,
                 slowMotionMethod: SlowMotionMethod? = nil) {
                self.start = start
                self.end = end
                self.rate = rate
                self.holdDuration = holdDuration
                self.ramp = ramp
                self.audioMode = audioMode
                self.slowMotionMethod = slowMotionMethod
            }

            var usesV14Features: Bool {
                ramp != nil || (audioMode != nil && audioMode != .keepPitch)
                    || (slowMotionMethod != nil && slowMotionMethod != .automatic)
            }
        }

        fileprivate struct BoundaryTime: Codable, Sendable {
            let seconds: Double
            let exact: RecordedTime

            var isValid: Bool {
                exact.isValid && (exact.time.seconds == seconds || exact.time == TimelineEdits.roundedTime(seconds))
            }
        }

        fileprivate struct RetimeEdits: Codable, Sendable {
            let sections: [RetimeChange]
            let merges: [MergeRetime]
            // Legacy structural fields still use seconds. Keep their exact timestamps in v8 steps.
            let boundaryTimes: [BoundaryTime]
            let conformedFrameRate: FrameRate?
            let clearsConform: Bool?

            init(sections: [RetimeChange], merges: [MergeRetime], boundaryTimes: [BoundaryTime],
                 conformedFrameRate: FrameRate? = nil, clearsConform: Bool? = nil) {
                self.sections = sections
                self.merges = merges
                self.boundaryTimes = boundaryTimes
                self.conformedFrameRate = conformedFrameRate
                self.clearsConform = clearsConform
            }

            var usesV14Features: Bool {
                conformedFrameRate != nil || clearsConform == true
                    || sections.contains(where: \.usesV14Features)
                    || merges.contains(where: \.usesV14Features)
            }
        }

        package enum TransitionOperation: Codable, Equatable, Sendable {
            case setTransition(TimelineTransition)
            case clearTransition
            case setAudioSplitOffset(Double)

            var isValid: Bool {
                switch self {
                case let .setTransition(transition):
                    return transition.isActive
                case .clearTransition:
                    return true
                case let .setAudioSplitOffset(offset):
                    return offset.isFinite && TimelineTransition.audioSplitOffsetRange.contains(offset)
                }
            }
        }

        fileprivate struct TransitionChange: Codable, Sendable {
            let incomingStart: RecordedTime
            let operation: TransitionOperation

            var isValid: Bool {
                incomingStart.isValid && incomingStart.value > 0 && operation.isValid
            }
        }

        fileprivate struct LevelChange: Codable, Sendable {
            let start: RecordedTime
            // Absence identifies the trailing section, which extends to the target's duration.
            let end: RecordedTime?
            let gainDB: Double

            var isValid: Bool {
                start.isValid
                    && (end.map { $0.isValid && $0.time > start.time } ?? true)
                    && gainDB.isFinite
                    && TimelineEdits.shotVolumeRange.contains(gainDB)
            }
        }

        fileprivate let reset: Bool
        fileprivate let rippleDelete: Bool?
        fileprivate let addedBoundaries: [Double]
        fileprivate let removedBoundaries: [Double]
        fileprivate let dispositions: [DispositionChange]
        fileprivate let retime: RetimeEdits?
        fileprivate let transitionChanges: [TransitionChange]?
        fileprivate let updatedCovers: [VideoCover]?
        fileprivate let removedCoverIDs: [String]?
        fileprivate let levelChanges: [LevelChange]?

        fileprivate init(reset: Bool, rippleDelete: Bool?, addedBoundaries: [Double], removedBoundaries: [Double],
                         dispositions: [DispositionChange], retime: RetimeEdits?,
                         transitionChanges: [TransitionChange]? = nil,
                         updatedCovers: [VideoCover]?, removedCoverIDs: [String]?,
                         levelChanges: [LevelChange]? = nil) {
            self.reset = reset
            self.rippleDelete = rippleDelete
            self.addedBoundaries = addedBoundaries
            self.removedBoundaries = removedBoundaries
            self.dispositions = dispositions
            self.retime = retime
            self.transitionChanges = transitionChanges
            self.updatedCovers = updatedCovers
            self.removedCoverIDs = removedCoverIDs
            self.levelChanges = levelChanges
        }

        package var resetsCuts: Bool { reset }

        package var usesExactTimes: Bool { retime != nil }

        package var usesSpeedRampOrConform: Bool { retime?.usesV14Features == true }

        package var usesTransitions: Bool { !(transitionChanges?.isEmpty ?? true) }

        package var usesShotVolumes: Bool { !(levelChanges?.isEmpty ?? true) }

        package var requiresSourceDuration: Bool {
            usesExactTimes || usesTransitions || usesShotVolumes || !addedBoundaries.isEmpty || !removedBoundaries.isEmpty || !dispositions.isEmpty
        }

        package var changesOnlyCovers: Bool {
            !reset && rippleDelete == nil && !requiresSourceDuration && (updatedCovers != nil || removedCoverIDs != nil)
        }

        fileprivate var isEmpty: Bool {
            !reset && rippleDelete == nil && !requiresSourceDuration && updatedCovers == nil && removedCoverIDs == nil
        }

        package func validate() throws {
            if let updatedCovers { try VideoCover.validate(updatedCovers) }
            let boundaries = addedBoundaries + removedBoundaries + dispositions.map(\.start)
            guard boundaries.count <= 4_096,
                  boundaries.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  addedBoundaries.allSatisfy({ $0 > 0 }), removedBoundaries.allSatisfy({ $0 > 0 }),
                  dispositions.allSatisfy({ change in change.end.map { $0.isFinite && $0 > change.start } ?? true }),
                  Set(addedBoundaries).count == addedBoundaries.count,
                  Set(removedBoundaries).count == removedBoundaries.count,
                  Set(dispositions.map(\.start)).count == dispositions.count, !isEmpty else {
                throw LuttyError.message("Invalid timeline change in the workflow.")
            }
            if let transitionChanges {
                guard !transitionChanges.isEmpty,
                      transitionChanges.count <= 4_096,
                      transitionChanges.allSatisfy(\.isValid),
                      Set(transitionChanges.map { $0.incomingStart.time.seconds }).count == transitionChanges.count else {
                    throw LuttyError.message("Invalid timeline transition change in the workflow.")
                }
            }
            if let levelChanges {
                guard !levelChanges.isEmpty,
                      levelChanges.count <= 4_096,
                      levelChanges.allSatisfy(\.isValid),
                      Set(levelChanges.map { $0.start.time.seconds }).count == levelChanges.count else {
                    throw LuttyError.message("Invalid timeline shot volume change in the workflow.")
                }
            }
            guard let retime else { return }
            let structuralTimes = Set(boundaries + dispositions.compactMap(\.end))
            let removed = Set(removedBoundaries)
            let exactRemovals = Set(retime.boundaryTimes.filter { removed.contains($0.seconds) }
                .map { $0.exact.time.seconds })
            func validInterval(_ start: RecordedTime, _ end: RecordedTime?) -> Bool {
                start.isValid && (end.map { $0.isValid && $0.time > start.time } ?? true)
            }
            let changesConform = retime.conformedFrameRate != nil || retime.clearsConform == true
            guard !(retime.conformedFrameRate != nil && retime.clearsConform == true),
                  boundaries.count + retime.sections.count <= 4_096,
                  retime.merges.count <= removedBoundaries.count,
                  removed.isDisjoint(with: addedBoundaries),
                  retime.boundaryTimes.count == structuralTimes.count,
                  retime.boundaryTimes.allSatisfy(\.isValid),
                  Set(retime.boundaryTimes.map(\.seconds)) == structuralTimes,
                  Set(retime.sections.map { $0.start.time.seconds }).count == retime.sections.count,
                  Set(retime.merges.map { $0.start.time.seconds }).count == retime.merges.count,
                  !retime.sections.isEmpty || !retime.merges.isEmpty || !retime.boundaryTimes.isEmpty || changesConform || reset,
                  retime.sections.allSatisfy({ change in
                      let hasChange = change.rate != nil || change.hold != nil || change.ramp != nil
                          || change.clearsRamp == true || change.audioMode != nil || change.slowMotionMethod != nil
                          || change.isConformed != nil
                      return validInterval(change.start, change.end) && hasChange &&
                          !(change.ramp != nil && change.clearsRamp == true) &&
                          (change.rate.map { $0.rate != nil } ?? true) && (change.hold?.isValid ?? true)
                  }),
                  retime.merges.allSatisfy({ merge in
                      validInterval(merge.start, merge.end) && exactRemovals.contains(merge.start.time.seconds) &&
                          merge.rate.rate != nil && (merge.holdDuration.map { $0.isValid && $0.value > 0 } ?? true)
                  }) else {
                throw LuttyError.message("Invalid timeline speed or hold change in the workflow.")
            }
        }
    }

    package func automationChange(from original: Self, resetCuts: Bool) -> AutomationChange? {
        let resetsCuts = resetCuts && !hasEdits && (original.sections.count > 1 || original.hasRetimeEdits || original.hasTransitions || original.hasShotVolumes)
        let startingSections = resetsCuts ? Self().sections : original.sections
        let startingConform = resetsCuts ? nil : original.conformedFrameRate
        let startingTransitions = resetsCuts ? [] : original.transitions
        let earlier = Dictionary(startingSections.map { ($0.start, $0) }, uniquingKeysWith: { left, _ in left })
        let later = Set(sections.map(\.start))
        let added = sections.filter { earlier[$0.start] == nil }.map(\.start)
        let removed = startingSections.filter { !later.contains($0.start) }.map(\.start)
        let dispositions: [AutomationChange.DispositionChange] = sections.enumerated().compactMap { index, section in
            let previous = earlier[section.start]?.disposition ?? .keep
            let next = index + 1
            let end = sections.indices.contains(next) ? sections[next].start : nil
            return previous == section.disposition ? nil
                : .init(start: section.start, end: end, before: previous, after: section.disposition)
        }

        var inheritedRate: RationalRate?
        var inheritedRamp: SpeedRamp?
        var inheritedAudio: SegmentAudioSpeedMode = .keepPitch
        var inheritedMethod: SlowMotionMethod = .automatic
        var inheritedConformed = false
        var originalIndex = startingSections.startIndex
        let retimes: [AutomationChange.RetimeChange] = sections.enumerated().compactMap { index, section in
            // Apply cuts first. New trailing sections inherit their original owner's rate, with no hold.
            while originalIndex < startingSections.endIndex, startingSections[originalIndex].start <= section.start {
                inheritedRate = startingSections[originalIndex].rate
                inheritedRamp = startingSections[originalIndex].ramp
                inheritedAudio = startingSections[originalIndex].audioMode
                inheritedMethod = startingSections[originalIndex].slowMotionMethod
                inheritedConformed = startingSections[originalIndex].isConformed
                originalIndex += 1
            }
            guard section.disposition != .remove else { return nil }
            let addsRetimedGap = section.disposition == .gap && section.isRetimed
                && earlier[section.start]?.disposition != .gap
            let previousHold = earlier[section.start]?.hold?.duration
            let rate = inheritedRate == section.rate && !addsRetimedGap ? nil : AutomationChange.RecordedRate(section.rate)
            let hold: AutomationChange.HoldChange?
            if previousHold == section.hold?.duration, !addsRetimedGap { hold = nil }
            else if let duration = section.hold?.duration { hold = .set(duration: .init(duration)) }
            else { hold = .remove }
            let rampChanged = inheritedRamp != section.ramp
            let ramp: SpeedRamp? = rampChanged ? section.ramp : nil
            let clearsRamp: Bool? = (rampChanged && section.ramp == nil) ? true : nil
            let audioMode: SegmentAudioSpeedMode? = inheritedAudio != section.audioMode ? section.audioMode : nil
            let slowMotionMethod: SlowMotionMethod? = inheritedMethod != section.slowMotionMethod ? section.slowMotionMethod : nil
            let isConformed: Bool? = inheritedConformed != section.isConformed ? section.isConformed : nil
            guard rate != nil || hold != nil || ramp != nil || clearsRamp == true
                    || audioMode != nil || slowMotionMethod != nil || isConformed != nil else { return nil }
            let end = sections.indices.contains(index + 1) ? sections[index + 1].time() : nil
            return .init(start: .init(section.time()), end: end.map { .init($0) }, rate: rate, hold: hold,
                         ramp: ramp, clearsRamp: clearsRamp, audioMode: audioMode,
                         slowMotionMethod: slowMotionMethod, isConformed: isConformed)
        }
        var precedingKeptBoundary: Section?
        let merges: [AutomationChange.MergeRetime] = startingSections.enumerated().compactMap { index, section in
            if later.contains(section.start) {
                precedingKeptBoundary = section
                return nil
            }
            guard let precedingKeptBoundary, section.disposition == .keep,
                  section.rate != precedingKeptBoundary.rate || section.hold != nil
                  || section.ramp != precedingKeptBoundary.ramp
                  || section.audioMode != precedingKeptBoundary.audioMode
                  || section.slowMotionMethod != precedingKeptBoundary.slowMotionMethod else { return nil }
            let end = startingSections.indices.contains(index + 1) ? startingSections[index + 1].time() : nil
            return .init(start: .init(section.time()), end: end.map { .init($0) },
                         rate: .init(section.rate), holdDuration: section.hold.map { .init($0.duration) },
                         ramp: section.ramp,
                         audioMode: section.audioMode == .keepPitch ? nil : section.audioMode,
                         slowMotionMethod: section.slowMotionMethod == .automatic ? nil : section.slowMotionMethod)
        }
        let conformChanged = startingConform != conformedFrameRate
        let recordedConform: FrameRate? = conformChanged ? conformedFrameRate : nil
        let clearsConform: Bool? = (conformChanged && conformedFrameRate == nil) ? true : nil
        let dropsRetime = dispositions.contains { earlier[$0.start]?.isRetimed == true && $0.after != .keep }
        let structural = Set(added + removed + dispositions.map(\.start) + dispositions.compactMap(\.end))
        let exactTimes = Dictionary((sections + startingSections).map { ($0.start, $0.time()) },
                                    uniquingKeysWith: { current, _ in current })
        let needsExactBoundary = structural.contains {
            exactTimes[$0].map { time in time != Self.roundedTime(time.seconds) } ?? false
        }
        let retime: AutomationChange.RetimeEdits?
        if !retimes.isEmpty || !merges.isEmpty || dropsRetime || needsExactBoundary || conformChanged
            || (resetsCuts && original.hasRetimeEdits) {
            let times = structural.sorted().compactMap { start in
                exactTimes[start].map { AutomationChange.BoundaryTime(seconds: start, exact: .init($0)) }
            }
            retime = .init(sections: retimes, merges: merges, boundaryTimes: times,
                           conformedFrameRate: recordedConform, clearsConform: clearsConform)
        } else {
            retime = nil
        }
        var startingTransitionsByStart: [Double: (time: CMTime, transition: TimelineTransition)] = [:]
        for transition in startingTransitions {
            if let section = startingSections.first(where: { $0.id == transition.incomingSectionID }) {
                startingTransitionsByStart[section.start] = (section.time(), transition)
            }
        }
        var currentTransitionsByStart: [Double: (time: CMTime, transition: TimelineTransition)] = [:]
        for transition in transitions {
            if let section = sections.first(where: { $0.id == transition.incomingSectionID }) {
                currentTransitionsByStart[section.start] = (section.time(), transition)
            }
        }
        let validAfterIDs = validTransitionIncomingSectionIDs()
        let validAfterStarts = Set(sections.filter { validAfterIDs.contains($0.id) }.map(\.start))
        let allTransitionStarts = Set(startingTransitionsByStart.keys).union(currentTransitionsByStart.keys).sorted()
        var recordedTransitionChanges: [AutomationChange.TransitionChange] = []
        for start in allTransitionStarts {
            let before = startingTransitionsByStart[start]?.transition
            let afterEntry = currentTransitionsByStart[start]
            let after = afterEntry?.transition
            let sameContent = before != nil && after != nil
                && before?.kind == after?.kind
                && before?.duration == after?.duration
                && before?.direction == after?.direction
                && before?.feather == after?.feather
                && before?.audioCrossfadeDuration == after?.audioCrossfadeDuration
                && before?.audioSplitOffset == after?.audioSplitOffset
            if sameContent { continue }
            if let afterEntry, let after {
                let onlySplitChanged: Bool
                if let before {
                    onlySplitChanged = before.kind == after.kind
                        && before.duration == after.duration
                        && before.direction == after.direction
                        && before.feather == after.feather
                        && before.audioCrossfadeDuration == after.audioCrossfadeDuration
                        && before.audioSplitOffset != after.audioSplitOffset
                } else {
                    onlySplitChanged = after.duration == 0
                        && abs(after.audioSplitOffset) > TimelineTransition.activeSplitThreshold
                }
                let operation: AutomationChange.TransitionOperation = onlySplitChanged
                    ? .setAudioSplitOffset(after.audioSplitOffset)
                    : .setTransition(after)
                recordedTransitionChanges.append(.init(incomingStart: .init(afterEntry.time), operation: operation))
            } else if let beforeEntry = startingTransitionsByStart[start], validAfterStarts.contains(start) {
                recordedTransitionChanges.append(.init(incomingStart: .init(beforeEntry.time), operation: .clearTransition))
            }
        }

        var inheritedGainDB = 0.0
        var levelOriginalIndex = startingSections.startIndex
        let recordedLevelChanges: [AutomationChange.LevelChange] = sections.enumerated().compactMap { index, section in
            while levelOriginalIndex < startingSections.endIndex, startingSections[levelOriginalIndex].start <= section.start {
                inheritedGainDB = startingSections[levelOriginalIndex].gainDB
                levelOriginalIndex += 1
            }
            guard section.disposition == .keep, inheritedGainDB != section.gainDB else { return nil }
            let end = sections.indices.contains(index + 1) ? sections[index + 1].time() : nil
            return .init(start: .init(section.time()), end: end.map { .init($0) }, gainDB: section.gainDB)
        }

        let updated = covers.filter { !original.covers.contains($0) }
        let retained = Set(covers.map(\.id))
        let removedIDs = original.covers.map(\.id).filter { !retained.contains($0) }
        let patch = AutomationChange(reset: resetsCuts, rippleDelete: original.rippleDelete != rippleDelete ? rippleDelete : nil,
                                     addedBoundaries: added, removedBoundaries: removed, dispositions: dispositions,
                                     retime: retime,
                                     transitionChanges: recordedTransitionChanges.isEmpty ? nil : recordedTransitionChanges,
                                     updatedCovers: updated.isEmpty ? nil : updated,
                                     removedCoverIDs: removedIDs.isEmpty ? nil : removedIDs,
                                     levelChanges: recordedLevelChanges.isEmpty ? nil : recordedLevelChanges)
        return patch.isEmpty ? nil : patch
    }

    package mutating func applyAutomationChange(_ change: AutomationChange, sourceDuration: Double?) throws {
        if change.usesExactTimes || change.usesTransitions || change.usesShotVolumes { try change.validate() }
        var next = self
        if change.reset { next.reset() }
        if let ids = change.removedCoverIDs { next.covers.removeAll { ids.contains($0.id) } }
        if let updates = change.updatedCovers {
            try VideoCover.validate(updates)
            for cover in updates {
                if let index = next.covers.firstIndex(where: { $0.id == cover.id }) {
                    next.covers[index] = cover
                } else { next.covers.append(cover) }
            }
        }
        if let ripple = change.rippleDelete { next.rippleDelete = ripple }
        if change.requiresSourceDuration {
            guard let sourceDuration, sourceDuration.isFinite, sourceDuration > 0 else {
                throw LuttyError.message("The clip's duration is needed to replay its timeline edits.")
            }
            let epsilon = 1 / Double(Self.timeScale)
            let exactBoundaries = Dictionary(uniqueKeysWithValues:
                (change.retime?.boundaryTimes ?? []).map { ($0.seconds, $0.exact.time) })
            func sameBoundary(_ actual: CMTime, as recorded: CMTime) -> Bool {
                // Older, cut-only workflow steps store seconds and replay them at the legacy scale.
                actual == recorded || actual == Self.roundedTime(recorded.seconds)
            }
            func exactIndex(at time: CMTime) -> Int? {
                next.sections.firstIndex { $0.time() == time }
                    ?? next.sections.firstIndex { sameBoundary($0.time(), as: time) }
            }
            func index(near time: Double) -> Int? {
                if let exact = exactBoundaries[time] { return exactIndex(at: exact) }
                return next.sections.firstIndex { abs($0.start - time) < epsilon }
            }
            func matchesEnd(_ end: CMTime?, after index: Int) -> Bool {
                guard let end else { return index + 1 == next.sections.count }
                return end.seconds <= sourceDuration && next.sections.indices.contains(index + 1) &&
                    sameBoundary(next.sections[index + 1].time(), as: end)
            }
            for time in change.addedBoundaries {
                try Task.checkCancellation()
                if index(near: time) != nil { continue }
                let exact = exactBoundaries[time]
                let validRange = exact.map { $0 > .zero && $0.seconds < sourceDuration }
                    ?? (time >= epsilon && time <= sourceDuration - epsilon)
                guard validRange,
                      let previous = next.sections.lastIndex(where: { section in
                          exact.map { section.time() < $0 } ?? (section.start < time)
                      }), next.sections[previous].disposition == .keep else {
                    throw LuttyError.message("The recorded cut at \(time) s is outside a playable shot.")
                }
                let snapped = exact ?? Self.roundedTime(time)
                guard next.isNewBoundary(snapped, after: previous) else {
                    throw LuttyError.message("The recorded cut cannot be stored as a source time.")
                }
                let previousSection = next.sections[previous]
                let rate = previousSection.rate
                let audioMode = previousSection.audioMode
                let slowMotionMethod = previousSection.slowMotionMethod
                let isConformed = previousSection.isConformed
                let gainDB = previousSection.gainDB
                var trailingRamp: SpeedRamp?
                if let originalRamp = previousSection.ramp {
                    let nextBoundary = next.sections.indices.contains(previous + 1)
                        ? next.sections[previous + 1].time()
                        : Self.roundedTime(sourceDuration)
                    let span = (nextBoundary - previousSection.time()).seconds
                    let u = span > 0 ? (snapped - previousSection.time()).seconds / span : 0
                    if let split = originalRamp.split(atSourceFraction: u) {
                        next.sections[previous].ramp = split.before
                        trailingRamp = split.after
                    }
                }
                next.sections.insert(Section(id: next.unusedDisplayID(), start: snapped.seconds, startTime: snapped,
                                             disposition: .keep, rate: trailingRamp == nil ? rate : nil,
                                             ramp: trailingRamp, audioMode: audioMode,
                                             slowMotionMethod: slowMotionMethod,
                                             isConformed: trailingRamp == nil ? isConformed : false,
                                             gainDB: gainDB), at: previous + 1)
            }
            for disposition in change.dispositions {
                try Task.checkCancellation()
                guard disposition.start < sourceDuration, let match = index(near: disposition.start) else {
                    throw LuttyError.message("The recorded shot at \(disposition.start) s is missing. Check the step order and the clip length.")
                }
                let following = match + 1
                let actualEnd = next.sections.indices.contains(following) ? next.sections[following].start : nil
                let endMatches: Bool
                if change.usesExactTimes {
                    endMatches = matchesEnd(disposition.end.flatMap { exactBoundaries[$0] }, after: match)
                } else {
                    let actual = actualEnd ?? (disposition.end == nil ? sourceDuration : nil)
                    endMatches = actual.map { abs($0 - (disposition.end ?? sourceDuration)) < epsilon } ?? false
                }
                guard endMatches else {
                    throw LuttyError.message("The recorded shot at \(disposition.start) s has a different end on this clip.")
                }
                let current = next.sections[match].disposition
                guard current == disposition.before || current == disposition.after else {
                    throw LuttyError.message("The shot at \(disposition.start) s has a conflicting edit.")
                }
                next.sections[match].setDisposition(disposition.after)
            }
            for time in change.removedBoundaries {
                try Task.checkCancellation()
                guard let cut = index(near: time) else { continue }
                guard cut > 0, next.sections[cut].disposition == next.sections[cut - 1].disposition else {
                    throw LuttyError.message("The recorded merge at \(time) s would discard a shot edit.")
                }
                let leading = next.sections[cut - 1]
                let trailing = next.sections[cut]
                let discardsRetime = trailing.rate != leading.rate || trailing.hold != nil
                    || trailing.ramp != leading.ramp
                    || trailing.audioMode != leading.audioMode
                    || trailing.slowMotionMethod != leading.slowMotionMethod
                let recordedMerge = change.retime?.merges.first { $0.start.time == exactBoundaries[time] }
                if let recordedMerge, !matchesEnd(recordedMerge.end?.time, after: cut) {
                    throw LuttyError.message("The recorded merge at \(time) s has a different source interval on this clip.")
                }
                if discardsRetime {
                    guard let recordedMerge,
                          AutomationChange.RecordedRate(trailing.rate).rate == recordedMerge.rate.rate,
                          trailing.hold?.duration == recordedMerge.holdDuration?.time,
                          trailing.ramp == recordedMerge.ramp,
                          trailing.audioMode == (recordedMerge.audioMode ?? .keepPitch),
                          trailing.slowMotionMethod == (recordedMerge.slowMotionMethod ?? .automatic) else {
                        throw LuttyError.message("The recorded merge at \(time) s would discard a shot edit.")
                    }
                }
                next.sections.remove(at: cut)
            }
            for retime in change.retime?.sections ?? [] {
                try Task.checkCancellation()
                let time = retime.start.time
                guard time.seconds < sourceDuration, let match = exactIndex(at: time),
                      next.sections[match].disposition != .remove,
                      matchesEnd(retime.end?.time, after: match) else {
                    throw LuttyError.message("The recorded speed or hold at \(time.seconds) s needs a matching playable source interval.")
                }
                if let rate = retime.rate?.rate {
                    next.sections[match].rate = rate.isUnit ? nil : rate
                    if retime.ramp == nil { next.sections[match].ramp = nil }
                    next.sections[match].isConformed = false
                }
                if let ramp = retime.ramp {
                    next.sections[match].ramp = ramp
                    next.sections[match].rate = nil
                    next.sections[match].isConformed = false
                } else if retime.clearsRamp == true {
                    next.sections[match].ramp = nil
                }
                if let audioMode = retime.audioMode {
                    next.sections[match].audioMode = audioMode
                }
                if let slowMotionMethod = retime.slowMotionMethod {
                    next.sections[match].slowMotionMethod = slowMotionMethod
                }
                if let isConformed = retime.isConformed {
                    next.sections[match].isConformed = isConformed
                }
                switch retime.hold {
                case .none: break
                case .remove: next.sections[match].hold = nil
                case let .set(duration):
                    let id = next.sections[match].hold?.id ?? next.unusedDisplayID()
                    next.sections[match].hold = Hold(id: id, duration: duration.time)
                }
            }
            if let conformed = change.retime?.conformedFrameRate {
                next.conformedFrameRate = conformed
            } else if change.retime?.clearsConform == true {
                next.conformedFrameRate = nil
                for index in next.sections.indices {
                    next.sections[index].isConformed = false
                }
            }
            for level in change.levelChanges ?? [] {
                try Task.checkCancellation()
                let time = level.start.time
                guard time.seconds < sourceDuration, let match = exactIndex(at: time),
                      next.sections[match].disposition == .keep,
                      matchesEnd(level.end?.time, after: match) else {
                    throw LuttyError.message("The recorded shot volume at \(time.seconds) s needs a matching playable source interval.")
                }
                next.sections[match].gainDB = Self.clampShotVolume(level.gainDB)
            }
            for transitionChange in change.transitionChanges ?? [] {
                try Task.checkCancellation()
                let time = transitionChange.incomingStart.time
                guard time.seconds < sourceDuration,
                      let match = exactIndex(at: time),
                      next.sections[match].disposition == .keep else {
                    throw LuttyError.message("The recorded transition at \(time.seconds) s needs a matching playable cut boundary.")
                }
                let targetID = next.sections[match].id
                switch transitionChange.operation {
                case let .setTransition(recorded):
                    var remapped = recorded
                    remapped.incomingSectionID = targetID
                    next.setTransition(remapped)
                case .clearTransition:
                    next.clearTransition(forIncomingSectionID: targetID)
                case let .setAudioSplitOffset(offset):
                    next.setAudioSplitOffset(offset, forIncomingSectionID: targetID)
                }
            }
            next.pruneOrphanedTransitions()
            let resolved = next.segments(sourceDuration: sourceDuration)
            guard resolved.contains(where: { $0.kind == .clip }) else {
                throw LuttyError.message("The workflow must leave at least one playable shot.")
            }
            if change.usesExactTimes, next.hasRetimeEdits {
                let hasExactJoins = resolved.allSatisfy { TimelineTimeMath.isExactTime($0.startTime) }
                // The public workflow input can be seconds only. When it lands on the standard clock,
                // validate the final endpoint too. Every internal join has stored rational coordinates.
                let hasExactEnd = Self.roundedTime(sourceDuration).seconds != sourceDuration
                    || resolved.last.map { TimelineTimeMath.isExactTime($0.endTime) } == true
                guard hasExactJoins && hasExactEnd else {
                    throw LuttyError.message("The resulting timeline speed or hold cannot be represented exactly.")
                }
            }
        }
        self = next
    }

    public func asset(from url: URL) async throws -> AVAsset {
        try requireUnretimedPlayback()
        return try await asset(from: MediaFormats.prepareVideoAsset(url))
    }

    package func asset(from original: AVURLAsset) async throws -> AVAsset {
        try requireUnretimedPlayback()
        guard changesPlayback else { return original }
        let sourceDuration = try await original.load(.duration)
        let videoTracks = try await original.loadTracks(withMediaType: .video)
        guard let primaryVideo = videoTracks.first else { throw LuttyError.message("This file has no video track.") }
        let segments = try await snappedSegments(sourceDuration: sourceDuration, track: primaryVideo)
        let audio = try await original.loadTracks(withMediaType: .audio)
        let composition = AVMutableComposition()
        for sourceTrack in [primaryVideo] + audio {
            let type = sourceTrack.mediaType
            guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw LuttyError.message("Could not create an edited video track.")
            }
            let (timeRange, scale, enabled, language, extendedLanguage) = try await sourceTrack.load(
                .timeRange, .naturalTimeScale, .isEnabled, .languageCode, .extendedLanguageTag)
            track.naturalTimeScale = scale
            track.isEnabled = enabled
            track.languageCode = language
            track.extendedLanguageTag = extendedLanguage
            if type == .video { track.preferredTransform = try await sourceTrack.load(.preferredTransform) }

            var trackSegments: [AVCompositionTrackSegment] = []
            for (index, segment) in segments.enumerated() {
                let targetStart = segment.startTime
                let targetEnd = segment.endTime
                let sourceStart = segment.sourceStartTime
                let sourceEnd = segment.sourceEndTime
                let available = CMTimeRange(start: sourceStart, end: sourceEnd).intersection(timeRange)
                if !segment.isGap, available.isValid, available.duration > .zero {
                    let insertion = segment.editedTime(forSourceTime: available.start)
                    let contentStart = min(insertion, targetEnd)
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: contentStart)
                    let inserted = min(available.duration, targetEnd - contentStart)
                    if inserted > .zero {
                        trackSegments.append(AVCompositionTrackSegment(url: original.url, trackID: sourceTrack.trackID,
                            sourceTimeRange: CMTimeRange(start: available.start, duration: inserted),
                            targetTimeRange: CMTimeRange(start: contentStart, duration: inserted)))
                        Self.appendEmpty(to: &trackSegments, from: contentStart + inserted, to: targetEnd)
                    }
                } else if segment.isGap, type == .video, index == segments.count - 1 {
                    // AVFoundation ends a composition at its last non-empty edit. The app and export
                    // paint the entire gap black. A short picture-only edit keeps its unsounded tail playable.
                    let anchorDuration = min(CMTime(value: 1, timescale: 30), min(targetEnd - targetStart, timeRange.duration))
                    let anchorStart = targetEnd - anchorDuration
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: anchorStart)
                    trackSegments.append(AVCompositionTrackSegment(url: original.url, trackID: sourceTrack.trackID,
                        sourceTimeRange: CMTimeRange(start: timeRange.end - anchorDuration, duration: anchorDuration),
                        targetTimeRange: CMTimeRange(start: anchorStart, duration: anchorDuration)))
                } else {
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: targetEnd)
                }
            }
            try track.validateSegments(trackSegments)
            track.segments = trackSegments
        }
        MediaFormats.retainVideoLease(from: original, in: composition)
        return composition
    }

    /// Resolves source cuts on one video sample grid using preloaded track metadata.
    package func snappedSegments(sourceDuration: CMTime, track: AVAssetTrack, videoScale: CMTimeScale,
                                 nominalFrameRate: Float, edits: [CMTimeMapping]) -> [TimelineSegment] {
        let snappedBoundaries: [CMTime] = sections.enumerated().map { index, section in
            if index == 0 { return .zero }
            let raw = section.time(scale: max(videoScale, Self.timeScale))
            let snapped = Self.snapToVideoSample(raw, track: track, edits: edits,
                                                 nominalFrameRate: nominalFrameRate, sourceDuration: sourceDuration)
            return min(max(.zero, snapped), sourceDuration)
        }
        return segments(sourceDuration: sourceDuration, snappedBoundaries: snappedBoundaries)
    }

    /// Resolves source cuts on one video sample grid for the composition and retimed renderers.
    package func snappedSegments(sourceDuration: CMTime, track: AVAssetTrack) async throws -> [TimelineSegment] {
        let (videoScale, nominalRate, videoSegments) = try await track.load(
            .naturalTimeScale, .nominalFrameRate, .segments)
        let videoEdits = videoSegments.filter { !$0.isEmpty }.map(\.timeMapping)
        return snappedSegments(sourceDuration: sourceDuration, track: track, videoScale: videoScale,
                               nominalFrameRate: nominalRate, edits: videoEdits)
    }

    func gapRanges(sourceDuration: CMTime) -> [CMTimeRange] {
        segments(sourceDuration: sourceDuration).filter(\.isGap).map {
            CMTimeRange(start: $0.startTime, end: $0.endTime)
        }
    }

    private func snappedSectionBoundaries(using timeline: VideoFrameTimeline,
                                          sourceDuration: CMTime) async throws -> [CMTime] {
        var boundaries: [CMTime] = []
        boundaries.reserveCapacity(sections.count)
        for (index, section) in sections.enumerated() {
            if index == 0 {
                boundaries.append(.zero)
                continue
            }
            let raw = section.time()
            let snapped = try await Self.nearestSampleTime(to: raw.seconds, in: timeline)
            boundaries.append(min(max(.zero, snapped), sourceDuration))
        }
        return boundaries
    }

    // The playback API accepts seconds and probes at nanosecond precision. Bias an exact
    // sample time by one tick so its Double representation cannot select the preceding sample.
    private static func sampleProbe(_ time: CMTime) -> Double {
        (time.seconds + 1e-9).nextUp
    }

    package static func nearestSampleTime(to sourceSeconds: Double, in timeline: VideoFrameTimeline) async throws -> CMTime {
        let earlier = try await timeline.steppedTimestamp(from: sourceSeconds, by: 0)
        let later = try await timeline.steppedTimestamp(from: Self.sampleProbe(earlier), by: 1)
        return abs(earlier.seconds - sourceSeconds) <= abs(later.seconds - sourceSeconds) ? earlier : later
    }

    private static func snapToVideoSample(_ time: CMTime, track: AVAssetTrack, edits: [CMTimeMapping],
                                          nominalFrameRate: Float, sourceDuration: CMTime) -> CMTime {
        if !edits.isEmpty {
            let probe = time + CMTime(value: 1, timescale: 1_000_000_000)
            let editIndex = edits.lastIndex { $0.target.start <= probe } ?? 0
            let edit = edits[editIndex]
            let clamped = min(max(probe, edit.target.start), edit.target.end)
            let mediaTime = CMTimeMapTimeFromRangeToRange(clamped, fromRange: edit.target, toRange: edit.source)
            if let cursor = track.makeSampleCursor(presentationTimeStamp: mediaTime) {
                if cursor.presentationTimeStamp < edit.source.start {
                    _ = cursor.stepInPresentationOrder(byCount: 1)
                } else if cursor.presentationTimeStamp >= edit.source.end {
                    _ = cursor.stepInPresentationOrder(byCount: -1)
                }
                if edit.source.containsTime(cursor.presentationTimeStamp) {
                    let earlier = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp,
                                                                fromRange: edit.source, toRange: edit.target)
                    var later = earlier
                    if cursor.stepInPresentationOrder(byCount: 1) != 0,
                       edit.source.containsTime(cursor.presentationTimeStamp) {
                        later = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp,
                                                              fromRange: edit.source, toRange: edit.target)
                    } else if editIndex + 1 < edits.count {
                        let nextEdit = edits[editIndex + 1]
                        if let nextCursor = track.makeSampleCursor(presentationTimeStamp: nextEdit.source.start),
                           nextEdit.source.containsTime(nextCursor.presentationTimeStamp) {
                            later = CMTimeMapTimeFromRangeToRange(nextCursor.presentationTimeStamp,
                                                                  fromRange: nextEdit.source, toRange: nextEdit.target)
                        }
                    } else {
                        later = sourceDuration
                    }
                    let earlierDiff = abs((earlier - time).seconds)
                    let laterDiff = abs((later - time).seconds)
                    return earlierDiff <= laterDiff ? earlier : later
                }
            }
        }
        guard nominalFrameRate.isFinite, nominalFrameRate > 0 else { return time }
        let rate = FrameRate.matching(Double(nominalFrameRate))
        return frameTime(near: time.seconds, rate: rate)
    }

    private static func frameTime(near seconds: Double, rate: FrameRate) -> CMTime {
        let ticks = (seconds * rate.value).rounded() * Double(rate.denominator)
        guard let value = CMTimeValue(exactly: ticks), let scale = CMTimeScale(exactly: rate.numerator) else { return .invalid }
        return CMTime(value: value, timescale: scale)
    }

    private static func appendEmpty(to trackSegments: inout [AVCompositionTrackSegment], from start: CMTime, to end: CMTime) {
        guard end > start else { return }
        trackSegments.append(AVCompositionTrackSegment(timeRange: CMTimeRange(start: start, end: end)))
    }
}
