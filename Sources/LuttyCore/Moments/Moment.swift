import CoreMedia
import Foundation

/// A point and a half-open range in the clip's original source coordinates.
public struct Moment: Identifiable, Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable {
        case auto, user, trim
    }

    public enum State: String, Codable, Sendable {
        case suggested, kept, dismissed
    }

    public enum Reason: String, Codable, Sendable {
        case speech, laughter, shout, motion, subject, faces, trim, manual
    }

    public let id: UUID
    public let sourceTime: CMTime
    public let sourceStart: CMTime
    public let sourceEnd: CMTime
    public let origin: Origin
    public let score: Double
    public let reasons: [Reason]
    public var state: State
    public var label: String?

    public init(id: UUID = UUID(), sourceTime: CMTime, sourceStart: CMTime, sourceEnd: CMTime,
                origin: Origin, score: Double, reasons: [Reason], state: State, label: String? = nil) throws {
        guard [sourceTime, sourceStart, sourceEnd].allSatisfy(TimelineTimeMath.isTimelineTime),
              sourceStart >= .zero, sourceStart <= sourceTime, sourceTime < sourceEnd else {
            throw LuttyError.message("A moment needs a nonnegative source range containing its point before the end.")
        }
        guard score.isFinite, (0...1).contains(score) else {
            throw LuttyError.message("A moment score must be between 0 and 1.")
        }
        self.id = id
        self.sourceTime = sourceTime
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.origin = origin
        self.score = score
        self.reasons = reasons
        self.state = state
        self.label = label
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceTime, sourceStart, sourceEnd, origin, score, reasons, state, label
    }

    private struct SourceTime: Codable {
        let value: CMTimeValue
        let timescale: CMTimeScale

        init(_ time: CMTime) {
            value = time.value
            timescale = time.timescale
        }

        var time: CMTime {
            guard timescale > 0 else { return .invalid }
            return CMTime(value: value, timescale: timescale)
        }
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(id: fields.decode(UUID.self, forKey: .id),
                          sourceTime: fields.decode(SourceTime.self, forKey: .sourceTime).time,
                          sourceStart: fields.decode(SourceTime.self, forKey: .sourceStart).time,
                          sourceEnd: fields.decode(SourceTime.self, forKey: .sourceEnd).time,
                          origin: fields.decode(Origin.self, forKey: .origin),
                          score: fields.decode(Double.self, forKey: .score),
                          reasons: fields.decode([Reason].self, forKey: .reasons),
                          state: fields.decode(State.self, forKey: .state),
                          label: fields.decodeIfPresent(String.self, forKey: .label))
        } catch let error as LuttyError {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: error.localizedDescription))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(SourceTime(sourceTime), forKey: .sourceTime)
        try fields.encode(SourceTime(sourceStart), forKey: .sourceStart)
        try fields.encode(SourceTime(sourceEnd), forKey: .sourceEnd)
        try fields.encode(origin, forKey: .origin)
        try fields.encode(score, forKey: .score)
        try fields.encode(reasons, forKey: .reasons)
        try fields.encode(state, forKey: .state)
        try fields.encodeIfPresent(label, forKey: .label)
    }

    /// An omitted start or end uses two seconds before or three seconds after the point,
    /// clipped to contiguous visible footage. The point and bounds use edited coordinates.
    /// Pass the full source duration before timeline edits.
    public static func manual(at time: CMTime, start: CMTime? = nil, end: CMTime? = nil,
                              label: String? = nil, timeline: TimelineEdits, sourceDuration: CMTime) throws -> Self {
        let map = try MomentTimeline(timeline, sourceDuration: sourceDuration)
        return try manual(at: time, start: start, end: end, label: label, segments: map.segments)
    }

    package static func manual(at time: CMTime, start: CMTime? = nil, end: CMTime? = nil,
                               label: String? = nil, segments: [TimelineSegment]) throws -> Self {
        let map = MomentTimeline(segments: segments)
        let source = try map.sourceTimes(at: time, start: start, end: end)
        return try Self(sourceTime: source.time, sourceStart: source.start, sourceEnd: source.end,
                        origin: .user, score: 1, reasons: [.manual], state: .kept, label: label)
    }

    /// Sets edited range bounds and keeps the moment. The original source point and identity are retained.
    public func adjusted(start: CMTime, end: CMTime, timeline: TimelineEdits,
                         sourceDuration: CMTime) throws -> Self {
        let map = try MomentTimeline(timeline, sourceDuration: sourceDuration)
        return try adjusted(start: start, end: end, segments: map.segments)
    }

    package func adjusted(start: CMTime, end: CMTime, segments: [TimelineSegment]) throws -> Self {
        let map = MomentTimeline(segments: segments)
        guard let time = map.editedPoint(for: sourceTime) else {
            throw LuttyError.message("The moment point is outside visible clip footage.")
        }
        let source = try map.sourceTimes(at: time, start: start, end: end)
        return try Self(id: id, sourceTime: sourceTime, sourceStart: source.start, sourceEnd: source.end,
                        origin: origin, score: score, reasons: reasons, state: .kept, label: label)
    }

    /// Clips a stored source range to the continuous visible footage around its original point.
    func clippedToVisibleFootage(timeline: TimelineEdits, sourceDuration: CMTime) throws -> Self {
        let map = try MomentTimeline(timeline, sourceDuration: sourceDuration)
        let visible = try map.visibleSourceRange(around: sourceTime)
        return try Self(id: id, sourceTime: sourceTime, sourceStart: max(sourceStart, visible.lowerBound),
                        sourceEnd: min(sourceEnd, visible.upperBound), origin: origin, score: score,
                        reasons: reasons, state: state, label: label)
    }

    public struct Projection: Equatable, Sendable {
        public let time: CMTime?
        /// Adjacent fragments at a ripple join remain separate when source footage is missing.
        public let fragments: [Range<CMTime>]
        /// Continuous edited footage around the point, where an edited range may be placed.
        public let editableBounds: Range<CMTime>?
    }

    /// Projects visible footage into edited coordinates. The point can be hidden even when fragments remain.
    public func projection(timeline: TimelineEdits, sourceDuration: CMTime) throws -> Projection {
        try MomentTimeline(timeline, sourceDuration: sourceDuration).projection(of: self)
    }

    package func projection(segments: [TimelineSegment]) -> Projection {
        MomentTimeline(segments: segments).projection(of: self)
    }
}

/// The committed moments for one clip. A dismissed moment retains its source range.
public struct ClipMoments: Codable, Equatable, Sendable {
    public private(set) var moments: [Moment] = []

    public init() {}

    @discardableResult
    public mutating func remove(id: UUID) -> Moment? {
        guard let index = moments.firstIndex(where: { $0.id == id }) else { return nil }
        return moments.remove(at: index)
    }

    public mutating func upsert(_ moment: Moment) throws {
        guard moment.state != .suggested else {
            throw LuttyError.message("Keep or dismiss a suggestion before committing it.")
        }
        if let index = moments.firstIndex(where: { $0.id == moment.id }) {
            moments[index] = moment
        } else {
            moments.append(moment)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case moments
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let moments = try fields.decode([Moment].self, forKey: .moments)
        guard moments.allSatisfy({ $0.state != .suggested }),
              Set(moments.map(\.id)).count == moments.count else {
            throw DecodingError.dataCorruptedError(forKey: .moments, in: fields,
                                                   debugDescription: "Committed moments need unique IDs and kept or dismissed state.")
        }
        self.moments = moments
    }
}

private struct MomentTimeline {
    let segments: [TimelineSegment]

    init(segments: [TimelineSegment]) { self.segments = segments }

    init(_ timeline: TimelineEdits, sourceDuration: CMTime) throws {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else {
            throw LuttyError.message("A positive source duration is needed to map moments.")
        }
        segments = timeline.segments(sourceDuration: sourceDuration)
    }

    func sourceTimes(at time: CMTime, start: CMTime?, end: CMTime?) throws
        -> (time: CMTime, start: CMTime, end: CMTime) {
        guard let segment = TimelineSegment.containing(time, in: segments), time < segment.endTime,
              let index = segments.firstIndex(where: { $0.id == segment.id }) else {
            throw LuttyError.message("The moment point is outside the edited clip.")
        }
        if segment.isFreeze {
            throw LuttyError.message("A moment point cannot be placed on a freeze frame.")
        }
        guard segment.kind == .clip else {
            throw LuttyError.message("A moment point cannot be placed in a timeline gap.")
        }

        let run = contiguousFootage(around: index)
        let first = segments[run.lowerBound]
        let last = segments[run.upperBound]
        let lead = CMTime(value: 2, timescale: 1)
        let trail = CMTime(value: 3, timescale: 1)
        let start = start ?? (time - first.startTime > lead ? time - lead : first.startTime)
        let end = end ?? (last.endTime - time > trail ? time + trail : last.endTime)
        guard TimelineTimeMath.isTimelineTime(start), TimelineTimeMath.isTimelineTime(end),
              start <= time, time < end else {
            throw LuttyError.message("A moment range must contain its point before the end.")
        }
        guard let clipEnd = segments.last?.endTime, start >= .zero, end <= clipEnd else {
            throw LuttyError.message("A moment range must stay within the edited clip.")
        }
        guard start >= first.startTime, end <= last.endTime else {
            if segments.contains(where: { $0.isFreeze && start < $0.endTime && $0.startTime < end }) {
                throw LuttyError.message("A moment range cannot cross a freeze frame.")
            }
            throw LuttyError.message("A moment range cannot cross a timeline gap or cut over removed footage.")
        }

        // The end is exclusive. At a join its source coordinate belongs to the preceding section.
        guard let leading = TimelineSegment.containing(start, in: segments),
              let trailing = segments[run].last(where: { $0.startTime < end }) else {
            throw LuttyError.message("The moment range is outside visible clip footage.")
        }
        return (sourceTime(at: time, in: segment), sourceTime(at: start, in: leading), sourceTime(at: end, in: trailing))
    }

    private func contiguousFootage(around index: Int) -> ClosedRange<Int> {
        func joins(_ left: TimelineSegment, _ right: TimelineSegment) -> Bool {
            left.kind == .clip && right.kind == .clip
                && left.endTime == right.startTime && left.sourceEndTime == right.sourceStartTime
        }

        var first = index
        while first > segments.startIndex, joins(segments[first - 1], segments[first]) {
            first -= 1
        }
        var last = index
        while last + 1 < segments.endIndex, joins(segments[last], segments[last + 1]) {
            last += 1
        }
        return first...last
    }

    private func sourceTime(at time: CMTime, in segment: TimelineSegment) -> CMTime {
        if time == segment.startTime { return segment.sourceStartTime }
        if time == segment.endTime { return segment.sourceEndTime }
        return segment.sourceTime(at: time)
    }

    private func editedTime(for sourceTime: CMTime, in segment: TimelineSegment) -> CMTime {
        if sourceTime == segment.sourceStartTime { return segment.startTime }
        if sourceTime == segment.sourceEndTime { return segment.endTime }
        return segment.editedTime(forSourceTime: sourceTime)
    }

    private func visibleSegmentIndex(at sourceTime: CMTime) -> Int? {
        segments.firstIndex {
            $0.kind == .clip && $0.sourceStartTime <= sourceTime && sourceTime < $0.sourceEndTime
        }
    }

    func visibleSourceRange(around sourceTime: CMTime) throws -> Range<CMTime> {
        guard let index = visibleSegmentIndex(at: sourceTime) else {
            throw LuttyError.message("The moment point is outside visible clip footage.")
        }
        let run = contiguousFootage(around: index)
        return segments[run.lowerBound].sourceStartTime..<segments[run.upperBound].sourceEndTime
    }

    func editedPoint(for sourceTime: CMTime) -> CMTime? {
        guard let index = visibleSegmentIndex(at: sourceTime) else { return nil }
        let segment = segments[index]
        let time = editedTime(for: sourceTime, in: segment)
        guard TimelineTimeMath.isTimelineTime(time), segment.startTime <= time, time < segment.endTime else {
            return nil
        }
        return time
    }

    func projection(of moment: Moment) -> Moment.Projection {
        var fragments: [Range<CMTime>] = []
        var previousSourceEnd: CMTime?
        for segment in segments where segment.kind == .clip {
            let start = max(moment.sourceStart, segment.sourceStartTime)
            let end = min(moment.sourceEnd, segment.sourceEndTime)
            guard start < end else { continue }
            let editedStart = editedTime(for: start, in: segment)
            let editedEnd = editedTime(for: end, in: segment)
            guard TimelineTimeMath.isTimelineTime(editedStart), TimelineTimeMath.isTimelineTime(editedEnd),
                  editedStart < editedEnd else { continue }
            if let last = fragments.last, last.upperBound == editedStart, previousSourceEnd == start {
                fragments[fragments.count - 1] = last.lowerBound..<editedEnd
            } else {
                fragments.append(editedStart..<editedEnd)
            }
            previousSourceEnd = end
        }
        let point = editedPoint(for: moment.sourceTime)
        let bounds: Range<CMTime>?
        if point != nil, let index = visibleSegmentIndex(at: moment.sourceTime) {
            let run = contiguousFootage(around: index)
            bounds = segments[run.lowerBound].startTime..<segments[run.upperBound].endTime
        } else {
            bounds = nil
        }
        return Moment.Projection(time: point, fragments: fragments, editableBounds: bounds)
    }
}
