import CoreMedia

/// One track's coverage of the edited timeline on the delivered PCM grid.
struct RetimedAudioPlan: Sendable {
    struct Run: Equatable, Sendable {
        struct Anchor: Equatable, Sendable {
            let edited: CMTime
            let source: CMTime
        }

        let editedFrames: Range<Int64>
        /// Absolute source PCM indices at the plan's sample rate. Nil denotes silence.
        let sourceFrames: Range<Int64>?
        /// Nil denotes a direct PCM copy or silence.
        let rate: RationalRate?
        let anchor: Anchor?
        let fadeInFrames: Int
        let fadeOutFrames: Int

        func sourceFrame(at editedFrame: Int64, sampleRate: Int32, in source: Range<Int64>) throws -> Int64 {
            guard editedFrame > editedFrames.lowerBound else { return source.lowerBound }
            guard let rate, let anchor else {
                return source.lowerBound + min(editedFrame - editedFrames.lowerBound, source.upperBound - source.lowerBound)
            }
            let time = CMTime(value: editedFrame, timescale: sampleRate)
            let mapped = rate.sourceTime(at: time, editedStart: anchor.edited, sourceStart: anchor.source)
            let frame = try RetimedAudioPlan.frame(RetimedAudioPlan.exact(mapped), at: sampleRate,
                                                   rounding: .roundTowardNegativeInfinity)
            return min(max(source.lowerBound, frame), source.upperBound)
        }
    }

    let sampleRate: Int32
    let totalFrames: Int64
    let runs: [Run]

    init(segments: [TimelineSegment], trackRange: CMTimeRange, sampleRate: Double) throws {
        guard let scale = Int32(exactly: sampleRate), scale > 0 else {
            throw LuttyError.message("Retimed audio requires a positive integer sample rate.")
        }
        let trackStart = try Self.time(trackRange.start)
        let trackDuration = try Self.time(trackRange.duration)
        guard trackDuration >= .zero else { throw Self.invalidTimeline }
        let trackEnd = try Self.exact(TimelineTimeMath.add(trackStart, trackDuration))
        _ = try Self.frame(trackStart, at: scale)
        _ = try Self.frame(trackEnd, at: scale)

        let spans = try Self.spans(from: segments)
        let total = try Self.frame(spans.last?.edited.upperBound ?? .zero, at: scale)
        var runs: [Run] = []
        for span in spans {
            let start = try Self.frame(span.edited.lowerBound, at: scale)
            let end = try Self.frame(span.edited.upperBound, at: scale)
            guard start < end else { continue }
            guard let source = span.source else {
                runs.append(Self.silence(start..<end))
                continue
            }
            let sourceStart = max(source.lowerBound, trackStart)
            let sourceEnd = min(source.upperBound, trackEnd)
            guard sourceStart < sourceEnd else {
                runs.append(Self.silence(start..<end))
                continue
            }
            try span.appendRuns(to: &runs, edited: start..<end, source: source,
                                available: sourceStart..<sourceEnd, scale: scale)
        }
        self.sampleRate = scale
        self.totalFrames = total
        self.runs = runs
    }

    private struct Span {
        let edited: Range<CMTime>
        let source: Range<CMTime>?
        let rate: RationalRate?

        func appendRuns(to runs: inout [Run], edited frames: Range<Int64>, source: Range<CMTime>,
                        available: Range<CMTime>, scale: Int32) throws {
            // Intersect in exact time before quantizing so track leads and tails stay outside DSP.
            let editedStart = try editedBoundary(at: available.lowerBound, in: source)
            let editedEnd = try editedBoundary(at: available.upperBound, in: source)
            var start = try RetimedAudioPlan.frame(editedStart, at: scale)
            var end = try RetimedAudioPlan.frame(editedEnd, at: scale)
            var first = try RetimedAudioPlan.frame(available.lowerBound, at: scale, rounding: .roundTowardPositiveInfinity)
            var last = try RetimedAudioPlan.frame(available.upperBound, at: scale)
            if rate == nil, start < end {
                // Keep the rounded affine offset fixed across the whole merged span. Grid
                // disagreement at either edge can trim one source frame or pad one edited
                // frame with silence. Ceiling the lower source bound keeps every read in range.
                let offsetTime = TimelineTimeMath.offset(.zero, from: edited.lowerBound, to: source.lowerBound)
                let offset = try RetimedAudioPlan.frame(RetimedAudioPlan.exact(offsetTime), at: scale)
                first = max(first, try RetimedAudioPlan.adding(start, offset))
                last = min(last, try RetimedAudioPlan.adding(end, offset))
                if first < last {
                    start = first - offset
                    end = last - offset
                }
            }
            guard start < end, first < last else {
                runs.append(RetimedAudioPlan.silence(frames))
                return
            }
            if frames.lowerBound < start { runs.append(RetimedAudioPlan.silence(frames.lowerBound..<start)) }
            let fade = Int(min(Double(scale) * AudioEditing.boundaryFadeSeconds,
                               Double(end - start) * 0.45).rounded())
            // Match AudioEditing's outer-edge rule: the original start plays straight in.
            let fadesIn = start > 0 || editedStart > .zero || available.lowerBound > .zero
            runs.append(Run(editedFrames: start..<end, sourceFrames: first..<last, rate: rate,
                            anchor: rate.map { _ in Run.Anchor(edited: edited.lowerBound, source: source.lowerBound) },
                            fadeInFrames: fadesIn ? fade : 0, fadeOutFrames: fade))
            if end < frames.upperBound { runs.append(RetimedAudioPlan.silence(end..<frames.upperBound)) }
        }

        private func editedBoundary(at boundary: CMTime, in source: Range<CMTime>) throws -> CMTime {
            if boundary == source.lowerBound { return edited.lowerBound }
            if boundary == source.upperBound { return edited.upperBound }
            let result = try RetimedAudioPlan.exact(
                rate?.editedTime(at: boundary, sourceStart: source.lowerBound, editedStart: edited.lowerBound)
                    ?? TimelineTimeMath.offset(edited.lowerBound, from: source.lowerBound, to: boundary))
            guard edited.contains(result) else { throw RetimedAudioPlan.invalidTimeline }
            return result
        }
    }

    /// Merge before clipping or rounding so an exact split cannot change the PCM phase or reset pitch.
    private static func spans(from segments: [TimelineSegment]) throws -> [Span] {
        var spans: [Span] = []
        var previousEnd = CMTime.zero
        for segment in segments {
            let start = try time(segment.startTime)
            let end = try time(segment.endTime)
            let sourceStart = try time(segment.sourceStartTime)
            let sourceEnd = try time(segment.sourceEndTime)
            guard start == previousEnd, start < end, sourceStart >= .zero else { throw invalidTimeline }
            previousEnd = end
            if segment.kind == .freeze {
                guard sourceStart == sourceEnd, segment.rationalRate == nil else { throw invalidTimeline }
                spans.append(Span(edited: start..<end, source: nil, rate: nil))
                continue
            }
            guard sourceStart < sourceEnd else { throw invalidTimeline }
            if segment.kind == .gap {
                spans.append(Span(edited: start..<end, source: nil, rate: nil))
                continue
            }
            let rate = segment.rationalRate.flatMap { $0.isUnit ? nil : $0 }
            let mappedEnd = try exact(rate?.editedTime(at: sourceEnd, sourceStart: sourceStart, editedStart: start)
                                      ?? TimelineTimeMath.offset(start, from: sourceStart, to: sourceEnd))
            guard mappedEnd == end else { throw invalidTimeline }
            if let previous = spans.last, let previousSource = previous.source,
               previousSource.upperBound == sourceStart, previous.rate == rate {
                spans[spans.count - 1] = Span(edited: previous.edited.lowerBound..<end,
                                              source: previousSource.lowerBound..<sourceEnd, rate: rate)
            } else {
                spans.append(Span(edited: start..<end, source: sourceStart..<sourceEnd, rate: rate))
            }
        }
        return spans
    }

    private static func silence(_ frames: Range<Int64>) -> Run {
        Run(editedFrames: frames, sourceFrames: nil, rate: nil, anchor: nil, fadeInFrames: 0, fadeOutFrames: 0)
    }

    private static var invalidTimeline: LuttyError {
        .message("Retimed audio requires a valid, contiguous timeline and representable sample boundaries.")
    }

    private static func time(_ time: CMTime) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(time) else { throw invalidTimeline }
        // The supplied rational value is the boundary. Detect any new rounding in derived times.
        return CMTime(value: time.value, timescale: time.timescale)
    }

    private static func exact(_ time: CMTime) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(time), !time.hasBeenRounded else { throw invalidTimeline }
        return time
    }

    /// The usual half-away-from-zero grid, with checked arithmetic even at Int64 extremes.
    private static func frame(_ time: CMTime, at sampleRate: Int32,
                              rounding: CMTimeRoundingMethod = .roundHalfAwayFromZero) throws -> Int64 {
        let scale = Int64(time.timescale)
        let (whole, overflow) = (time.value / scale).multipliedReportingOverflow(by: Int64(sampleRate))
        guard !overflow else { throw invalidTimeline }
        // Both factors are smaller than 2^31.
        let fraction = (time.value % scale) * Int64(sampleRate)
        let remainder = fraction % scale
        let adjustment: Int64
        switch rounding {
        case .roundTowardPositiveInfinity: adjustment = remainder > 0 ? 1 : 0
        case .roundTowardNegativeInfinity: adjustment = remainder < 0 ? -1 : 0
        default: adjustment = abs(remainder) * 2 >= scale ? remainder.signum() : 0
        }
        return try adding(whole, fraction / scale + adjustment)
    }

    private static func adding(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw invalidTimeline }
        return sum
    }
}
