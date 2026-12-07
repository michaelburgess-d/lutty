import CoreMedia
import Foundation

/// One active source-time branch evaluated at an edited timeline timestamp.
public struct TimelineTimeSample: Equatable, Sendable {
    public let segmentID: UUID
    public let kind: TimelineSegment.Kind
    /// Valid for `.clip` and `.freeze`; `.invalid` for `.gap`.
    public let sourceTime: CMTime
    /// Zero for `.freeze` and `.gap`; strictly positive for `.clip` (constant rate or future speed ramp).
    public let instantaneousRate: Double
    /// Normally `1.0`; sums to `1.0` across overlapping crossfade branches.
    public let weight: Double

    public init(
        segmentID: UUID,
        kind: TimelineSegment.Kind,
        sourceTime: CMTime,
        instantaneousRate: Double,
        weight: Double = 1
    ) {
        self.segmentID = segmentID
        self.kind = kind
        self.sourceTime = sourceTime
        self.instantaneousRate = instantaneousRate
        self.weight = weight
    }
}

/// Unified rational time map (`edited CMTime <-> source CMTime`) shared by Preview, Export,
/// Moments, Captions, Text Overlays, Shot Grades, Smart Masks, Depth, Stabilisation, and Composite.
public struct TimelineTimeMap: Equatable, Sendable {
    public let segments: [TimelineSegment]
    public let sourceDuration: CMTime
    public let editedDuration: CMTime
    public let conformedFrameRate: FrameRate?
    public let transitions: [ResolvedTransitionSpan]

    private let hasOverlaps: Bool
    private let videoTransitions: [ResolvedTransitionSpan]

    public init(
        segments: [TimelineSegment],
        sourceDuration: CMTime,
        conformedFrameRate: FrameRate? = nil,
        transitions: [ResolvedTransitionSpan] = []
    ) {
        self.segments = segments
        self.sourceDuration = sourceDuration
        self.conformedFrameRate = conformedFrameRate
        self.transitions = transitions.sorted { $0.joinEditedTime < $1.joinEditedTime }
        self.videoTransitions = self.transitions.filter { $0.effectiveDuration > 1e-6 }

        var maxEnd = CMTime.zero
        var previousEnd: CMTime?
        var overlaps = false
        for segment in segments {
            if TimelineTimeMath.isTimelineTime(segment.endTime), segment.endTime > maxEnd {
                maxEnd = segment.endTime
            }
            if let previousEnd,
               TimelineTimeMath.isTimelineTime(segment.startTime),
               segment.startTime < previousEnd {
                overlaps = true
            }
            if TimelineTimeMath.isTimelineTime(segment.endTime) {
                previousEnd = previousEnd.map { max($0, segment.endTime) } ?? segment.endTime
            }
        }
        self.editedDuration = maxEnd
        self.hasOverlaps = overlaps
    }

    /// Exact frame duration when `conformedFrameRate` is set.
    public var conformedFrameDuration: CMTime? {
        conformedFrameRate?.frameDuration
    }

    /// Returns the active resolved video transition and normalized progress (`0...1`) at `editedTime`,
    /// or `nil` if `editedTime` lies outside all `[join - d/2, join + d/2)` transition windows.
    public func activeTransition(atEditedTime editedTime: Double) -> (resolved: ResolvedTransitionSpan, progress: Double)? {
        guard editedTime.isFinite, !videoTransitions.isEmpty else { return nil }
        for span in videoTransitions {
            let start = span.windowStartEditedTime
            let end = span.windowEndEditedTime
            if editedTime < start { break }
            if editedTime >= start && editedTime < end {
                let raw = (editedTime - start) / span.effectiveDuration
                let progress = min(1.0, max(0.0, raw.isFinite ? raw : 0.5))
                return (span, progress)
            }
        }
        return nil
    }

    /// Returns the active resolved video transition and normalized progress (`0...1`) at an edited `CMTime`.
    public func activeTransition(atEditedTime editedTime: CMTime) -> (resolved: ResolvedTransitionSpan, progress: Double)? {
        guard TimelineTimeMath.isTimelineTime(editedTime) else { return nil }
        return activeTransition(atEditedTime: editedTime.seconds)
    }

    /// Full branch evaluation at an edited time (0 branches in a gap or outside bounds,
    /// 1 normally, 2 across overlapping crossfade branches with weights summing to 1.0).
    public func samples(atEditedTime editedTime: CMTime) -> [TimelineTimeSample] {
        guard TimelineTimeMath.isTimelineTime(editedTime),
              !segments.isEmpty,
              editedTime >= .zero,
              editedTime <= editedDuration else {
            return []
        }

        if let active = activeTransition(atEditedTime: editedTime),
           let outgoing = segments.first(where: { $0.id == active.resolved.outgoingSectionID }),
           let incoming = segments.first(where: { $0.id == active.resolved.incomingSectionID }),
           outgoing.kind != .gap,
           incoming.kind != .gap {
            let outEval = Self.evaluateSourceTimeWithHandles(in: outgoing, at: editedTime, sourceDuration: sourceDuration)
            let inEval = Self.evaluateSourceTimeWithHandles(in: incoming, at: editedTime, sourceDuration: sourceDuration)
            let progress = active.progress
            return [
                TimelineTimeSample(
                    segmentID: outgoing.id,
                    kind: outgoing.kind,
                    sourceTime: outEval.sourceTime,
                    instantaneousRate: outEval.rate,
                    weight: 1.0 - progress
                ),
                TimelineTimeSample(
                    segmentID: incoming.id,
                    kind: incoming.kind,
                    sourceTime: inEval.sourceTime,
                    instantaneousRate: inEval.rate,
                    weight: progress
                ),
            ]
        }

        if !hasOverlaps {
            guard let segment = TimelineSegment.containing(editedTime, in: segments),
                  segment.kind != .gap else {
                return []
            }
            let evaluated = Self.evaluateSourceTime(in: segment, at: editedTime)
            return [
                TimelineTimeSample(
                    segmentID: segment.id,
                    kind: segment.kind,
                    sourceTime: evaluated.sourceTime,
                    instantaneousRate: evaluated.rate,
                    weight: 1
                ),
            ]
        }

        let isTerminalEndpoint = editedTime == editedDuration
        let active: [TimelineSegment] = segments.filter { segment in
            guard segment.kind != .gap,
                  TimelineTimeMath.isTimelineTime(segment.startTime),
                  TimelineTimeMath.isTimelineTime(segment.endTime) else {
                return false
            }
            if isTerminalEndpoint {
                return segment.startTime <= editedTime && editedTime <= segment.endTime
                    && segment.endTime == editedDuration
            }
            return segment.startTime <= editedTime && editedTime < segment.endTime
        }
        guard !active.isEmpty else { return [] }

        if active.count == 1 {
            let segment = active[0]
            let evaluated = Self.evaluateSourceTime(in: segment, at: editedTime)
            return [
                TimelineTimeSample(
                    segmentID: segment.id,
                    kind: segment.kind,
                    sourceTime: evaluated.sourceTime,
                    instantaneousRate: evaluated.rate,
                    weight: 1
                ),
            ]
        }

        if active.count == 2 {
            let outgoing = active[0]
            let incoming = active[1]
            let overlapStart = max(outgoing.startTime, incoming.startTime)
            let overlapEnd = min(outgoing.endTime, incoming.endTime)
            let span = (overlapEnd - overlapStart).seconds
            let progress: Double
            if span.isFinite, span > 0 {
                let raw = (editedTime - overlapStart).seconds / span
                progress = min(1, max(0, raw.isFinite ? raw : 0.5))
            } else {
                progress = 0.5
            }
            let outEval = Self.evaluateSourceTime(in: outgoing, at: editedTime)
            let inEval = Self.evaluateSourceTime(in: incoming, at: editedTime)
            return [
                TimelineTimeSample(
                    segmentID: outgoing.id,
                    kind: outgoing.kind,
                    sourceTime: outEval.sourceTime,
                    instantaneousRate: outEval.rate,
                    weight: 1 - progress
                ),
                TimelineTimeSample(
                    segmentID: incoming.id,
                    kind: incoming.kind,
                    sourceTime: inEval.sourceTime,
                    instantaneousRate: inEval.rate,
                    weight: progress
                ),
            ]
        }

        let uniformWeight = 1.0 / Double(active.count)
        return active.map { segment in
            let evaluated = Self.evaluateSourceTime(in: segment, at: editedTime)
            return TimelineTimeSample(
                segmentID: segment.id,
                kind: segment.kind,
                sourceTime: evaluated.sourceTime,
                instantaneousRate: evaluated.rate,
                weight: uniformWeight
            )
        }
    }

    /// Single-time projection for UI/captions (incoming branch wins ties at crossfade midpoint).
    public func primarySample(atEditedTime editedTime: CMTime) -> TimelineTimeSample? {
        let branches = samples(atEditedTime: editedTime)
        guard var best = branches.first else { return nil }
        for candidate in branches.dropFirst() where candidate.weight >= best.weight {
            best = candidate
        }
        return best
    }

    /// All edited times where `sourceTime` appears (0 if cut/deleted/gap, 1 normally, >1 if repeated or frozen).
    public func editedTimes(forSourceTime sourceTime: CMTime) -> [CMTime] {
        guard TimelineTimeMath.isTimelineTime(sourceTime), !segments.isEmpty else { return [] }
        var results: [CMTime] = []
        for segment in segments {
            switch segment.kind {
            case .gap:
                continue
            case .freeze:
                if sourceTime == segment.sourceStartTime,
                   TimelineTimeMath.isTimelineTime(segment.startTime) {
                    results.append(segment.startTime)
                }
            case .clip:
                if segment.sourceStartTime <= sourceTime && sourceTime < segment.sourceEndTime {
                    let mapped = Self.evaluateEditedTime(in: segment, forSourceTime: sourceTime)
                    if TimelineTimeMath.isTimelineTime(mapped) {
                        results.append(mapped)
                    }
                }
            }
        }
        if let last = segments.last,
           last.kind == .clip,
           sourceTime == last.sourceEndTime,
           TimelineTimeMath.isTimelineTime(last.endTime),
           !results.contains(last.endTime) {
            results.append(last.endTime)
        }
        results.sort()
        var unique: [CMTime] = []
        unique.reserveCapacity(results.count)
        for time in results where unique.last != time {
            unique.append(time)
        }
        return unique
    }

    /// Visible edited fragments of a source-timed span (for Moments, Captions, Shot Ranges).
    /// Pass `includeFreezes: false` so moments split cleanly across freeze-frame holds.
    public func visibleEditedRanges(forSourceRange sourceRange: CMTimeRange,
                                    includeFreezes: Bool = true) -> [CMTimeRange] {
        guard sourceRange.isValid, !sourceRange.isIndefinite,
              TimelineTimeMath.isTimelineTime(sourceRange.start),
              TimelineTimeMath.isTimelineTime(sourceRange.duration),
              sourceRange.duration > .zero,
              !segments.isEmpty else {
            return []
        }
        let rangeStart = sourceRange.start
        let rangeEnd = TimelineTimeMath.add(sourceRange.start, sourceRange.duration)
        guard TimelineTimeMath.isTimelineTime(rangeEnd), rangeEnd > rangeStart else { return [] }

        var fragments: [CMTimeRange] = []
        var previousSourceEnd: CMTime?

        for segment in segments {
            switch segment.kind {
            case .gap:
                continue
            case .freeze:
                guard includeFreezes,
                      rangeStart <= segment.sourceStartTime && segment.sourceStartTime < rangeEnd,
                      TimelineTimeMath.isTimelineTime(segment.startTime),
                      TimelineTimeMath.isTimelineTime(segment.endTime),
                      segment.endTime > segment.startTime else {
                    continue
                }
                let editedStart = segment.startTime
                let editedEnd = segment.endTime
                let sourceAnchor = segment.sourceStartTime
                if let last = fragments.last,
                   last.end == editedStart,
                   previousSourceEnd == sourceAnchor {
                    let mergedDuration = TimelineTimeMath.offset(.zero, from: last.start, to: editedEnd)
                    fragments[fragments.count - 1] = CMTimeRange(start: last.start, duration: mergedDuration)
                } else {
                    let duration = TimelineTimeMath.offset(.zero, from: editedStart, to: editedEnd)
                    fragments.append(CMTimeRange(start: editedStart, duration: duration))
                }
                previousSourceEnd = sourceAnchor
            case .clip:
                let clippedStart = max(rangeStart, segment.sourceStartTime)
                let clippedEnd = min(rangeEnd, segment.sourceEndTime)
                guard clippedStart < clippedEnd else { continue }
                let editedStart = Self.evaluateEditedTime(in: segment, forSourceTime: clippedStart)
                let editedEnd = Self.evaluateEditedTime(in: segment, forSourceTime: clippedEnd)
                guard TimelineTimeMath.isTimelineTime(editedStart),
                      TimelineTimeMath.isTimelineTime(editedEnd),
                      editedStart < editedEnd else {
                    continue
                }
                if let last = fragments.last,
                   last.end == editedStart,
                   previousSourceEnd == clippedStart {
                    let mergedDuration = TimelineTimeMath.offset(.zero, from: last.start, to: editedEnd)
                    fragments[fragments.count - 1] = CMTimeRange(start: last.start, duration: mergedDuration)
                } else {
                    let duration = TimelineTimeMath.offset(.zero, from: editedStart, to: editedEnd)
                    fragments.append(CMTimeRange(start: editedStart, duration: duration))
                }
                previousSourceEnd = clippedEnd
            }
        }
        return fragments
    }

    /// Remaps an edited timestamp from `self` onto `updated` via source-time anchor (for Text Overlays & playhead).
    public func remapEditedTime(_ editedTime: CMTime, to updated: TimelineTimeMap) -> CMTime? {
        guard let sample = primarySample(atEditedTime: editedTime),
              TimelineTimeMath.isTimelineTime(sample.sourceTime) else {
            return nil
        }

        // Prefer the matching segment ID when it survives in `updated` so repeated segments and
        // held frames retain their local position across unrelated edits elsewhere on the timeline.
        if let matching = updated.segments.first(where: { $0.id == sample.segmentID && $0.kind != .gap }) {
            switch matching.kind {
            case .gap:
                break
            case .freeze:
                if matching.sourceStartTime == sample.sourceTime,
                   let original = segments.first(where: { $0.id == sample.segmentID }) {
                    let offset = TimelineTimeMath.offset(.zero, from: original.startTime, to: editedTime)
                    let maxOffset = TimelineTimeMath.offset(.zero, from: matching.startTime, to: matching.endTime)
                    let clampedOffset = min(max(.zero, offset), max(.zero, maxOffset))
                    let remapped = TimelineTimeMath.add(matching.startTime, clampedOffset)
                    if TimelineTimeMath.isTimelineTime(remapped) {
                        return remapped
                    }
                }
            case .clip:
                let inRange = matching.sourceStartTime <= sample.sourceTime && sample.sourceTime < matching.sourceEndTime
                let atTerminalEnd = sample.sourceTime == matching.sourceEndTime && matching.endTime == updated.editedDuration
                if inRange || atTerminalEnd {
                    let remapped = Self.evaluateEditedTime(in: matching, forSourceTime: sample.sourceTime)
                    if TimelineTimeMath.isTimelineTime(remapped) {
                        return remapped
                    }
                }
            }
        }

        let candidates = updated.editedTimes(forSourceTime: sample.sourceTime)
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        return candidates.min { lhs, rhs in
            abs((lhs - editedTime).seconds) < abs((rhs - editedTime).seconds)
        }
    }

    /// Exact 0-based frame index at `editedTime` on the `conformedFrameRate` grid, or `nil` if unconformed or out of bounds.
    public func frameIndex(atEditedTime editedTime: CMTime) -> Int64? {
        guard let rate = conformedFrameRate,
              TimelineTimeMath.isTimelineTime(editedTime),
              editedTime >= .zero,
              editedTime <= editedDuration else {
            return nil
        }
        let product = UInt64(editedTime.value).multipliedFullWidth(by: UInt64(rate.numerator))
        let divisor = UInt64(editedTime.timescale) * UInt64(rate.denominator)
        guard divisor > 0, product.high < divisor else { return nil }
        let quotient = divisor.dividingFullWidth(product).quotient
        return Int64(exactly: quotient)
    }

    /// Exact rational edited `CMTime` for a 0-based frame index on the `conformedFrameRate` grid.
    public func editedTime(forFrameIndex index: Int64) -> CMTime? {
        guard let rate = conformedFrameRate, index >= 0 else { return nil }
        let (ticks, overflow) = index.multipliedReportingOverflow(by: Int64(rate.denominator))
        guard !overflow else { return nil }
        return CMTime(value: ticks, timescale: CMTimeScale(rate.numerator))
    }

    // MARK: Segment Evaluation (Extension Hook for SpeedRamp)

    private static func evaluateSourceTimeWithHandles(
        in segment: TimelineSegment,
        at editedTime: CMTime,
        sourceDuration: CMTime
    ) -> (sourceTime: CMTime, rate: Double) {
        switch segment.kind {
        case .gap:
            return (.invalid, 0)
        case .freeze:
            return (segment.sourceStartTime, 0)
        case .clip:
            if editedTime >= segment.startTime && editedTime <= segment.endTime {
                return evaluateSourceTime(in: segment, at: editedTime)
            }
            let maxSource = TimelineTimeMath.isTimelineTime(sourceDuration) ? sourceDuration : segment.sourceEndTime
            if editedTime < segment.startTime {
                let delta = segment.startTime - editedTime
                let headRate = ResolvedTransitionSpan.incomingHeadPlaybackRate(for: segment)
                let sourceDelta: CMTime
                if segment.rationalRate == nil && segment.ramp == nil {
                    sourceDelta = delta
                } else {
                    sourceDelta = TimelineEdits.roundedTime(delta.seconds * headRate)
                }
                let raw = segment.sourceStartTime - sourceDelta
                return (min(max(.zero, raw), maxSource), headRate)
            } else {
                let delta = editedTime - segment.endTime
                let tailRate = ResolvedTransitionSpan.outgoingTailPlaybackRate(for: segment)
                let sourceDelta: CMTime
                if segment.rationalRate == nil && segment.ramp == nil {
                    sourceDelta = delta
                } else {
                    sourceDelta = TimelineEdits.roundedTime(delta.seconds * tailRate)
                }
                let raw = segment.sourceEndTime + sourceDelta
                return (min(max(.zero, raw), maxSource), tailRate)
            }
        }
    }

    private static func evaluateSourceTime(in segment: TimelineSegment,
                                           at editedTime: CMTime) -> (sourceTime: CMTime, rate: Double) {
        switch segment.kind {
        case .gap:
            return (.invalid, 0)
        case .freeze:
            return (segment.sourceStartTime, 0)
        case .clip:
            if let ramp = segment.ramp {
                if editedTime == segment.startTime {
                    return (segment.sourceStartTime, ramp.rate(atSourceFraction: 0))
                }
                if editedTime == segment.endTime {
                    return (segment.sourceEndTime, ramp.rate(atSourceFraction: 1))
                }
                let editedSpan = (segment.endTime - segment.startTime).seconds
                let e = editedSpan > 0
                    ? min(1.0, max(0.0, (editedTime - segment.startTime).seconds / editedSpan))
                    : 0.0
                let (u, instantaneousRate) = ramp.sourceFractionAndRate(atEditedFraction: e)
                let mapped = segment.rampSourceTime(forFraction: u, strictlyBeforeEnd: editedTime < segment.endTime)
                return (mapped, instantaneousRate)
            }
            let rate = segment.rationalRate?.value ?? 1
            if editedTime == segment.startTime {
                return (segment.sourceStartTime, rate)
            }
            if editedTime == segment.endTime {
                return (segment.sourceEndTime, rate)
            }
            let mapped = segment.rationalRate?.sourceTime(
                at: editedTime,
                editedStart: segment.startTime,
                sourceStart: segment.sourceStartTime
            ) ?? TimelineTimeMath.offset(
                segment.sourceStartTime,
                from: segment.startTime,
                to: editedTime
            )
            return (mapped, rate)
        }
    }

    private static func evaluateEditedTime(in segment: TimelineSegment,
                                           forSourceTime sourceTime: CMTime) -> CMTime {
        switch segment.kind {
        case .gap:
            return .invalid
        case .freeze:
            return segment.startTime
        case .clip:
            if sourceTime == segment.sourceStartTime { return segment.startTime }
            if sourceTime == segment.sourceEndTime { return segment.endTime }
            if let ramp = segment.ramp {
                let sourceSpan = (segment.sourceEndTime - segment.sourceStartTime).seconds
                let u = sourceSpan > 0
                    ? min(1.0, max(0.0, (sourceTime - segment.sourceStartTime).seconds / sourceSpan))
                    : 0.0
                let e = ramp.editedFraction(forSourceFraction: u)
                return segment.rampEditedTime(forFraction: e)
            }
            return segment.rationalRate?.editedTime(
                at: sourceTime,
                sourceStart: segment.sourceStartTime,
                editedStart: segment.startTime
            ) ?? TimelineTimeMath.offset(
                segment.startTime,
                from: segment.sourceStartTime,
                to: sourceTime
            )
        }
    }
}
