import CoreMedia

/// One track's coverage of the edited timeline on the delivered PCM grid.
package struct RetimedAudioPlan: Sendable {
    package struct Run: Equatable, Sendable {
        package struct Anchor: Equatable, Sendable {
            package let edited: CMTime
            package let source: CMTime
        }

        package let editedFrames: Range<Int64>
        /// Absolute source PCM indices at the plan's sample rate. Nil denotes silence.
        package let sourceFrames: Range<Int64>?
        /// Nil denotes a direct PCM copy, a speed ramp, or silence.
        package let rate: RationalRate?
        package let ramp: SpeedRamp?
        /// Normalized edited sub-range `[eStart, eEnd] ⊆ [0, 1]` within the segment's full ramp span
        /// when track clipping trims a ramped run. Defaults to `0...1` for unclipped runs.
        package let rampEditedFractionRange: ClosedRange<Double>
        package let audioMode: SegmentAudioSpeedMode
        package let anchor: Anchor?
        package let fadeInFrames: Int
        package let fadeOutFrames: Int

        package init(editedFrames: Range<Int64>, sourceFrames: Range<Int64>?, rate: RationalRate?,
                     ramp: SpeedRamp? = nil, rampEditedFractionRange: ClosedRange<Double> = 0.0...1.0,
                     audioMode: SegmentAudioSpeedMode = .keepPitch,
                     anchor: Anchor?, fadeInFrames: Int, fadeOutFrames: Int) {
            self.editedFrames = editedFrames
            self.sourceFrames = sourceFrames
            self.rate = rate
            self.ramp = ramp
            self.rampEditedFractionRange = rampEditedFractionRange
            self.audioMode = audioMode
            self.anchor = anchor
            self.fadeInFrames = fadeInFrames
            self.fadeOutFrames = fadeOutFrames
        }

        package func sourceFrame(at editedFrame: Int64, sampleRate: Int32, in source: Range<Int64>) throws -> Int64 {
            guard editedFrame > editedFrames.lowerBound else { return source.lowerBound }
            if let ramp {
                let totalEdited = Double(editedFrames.upperBound - editedFrames.lowerBound)
                guard totalEdited > 0 else { return source.lowerBound }
                let f = min(1.0, max(0.0, Double(editedFrame - editedFrames.lowerBound) / totalEdited))
                let eStart = rampEditedFractionRange.lowerBound
                let eEnd = rampEditedFractionRange.upperBound
                let midFraction = eStart + f * (eEnd - eStart)
                let u = ramp.sourceFractionAndRate(atEditedFraction: midFraction).sourceFraction
                let uStart = ramp.sourceFractionAndRate(atEditedFraction: eStart).sourceFraction
                let uEnd = ramp.sourceFractionAndRate(atEditedFraction: eEnd).sourceFraction
                let localU = uEnd > uStart ? min(1.0, max(0.0, (u - uStart) / (uEnd - uStart))) : 0.0
                let offset = Int64((localU * Double(source.upperBound - source.lowerBound)).rounded(.down))
                return min(max(source.lowerBound, source.lowerBound + offset), source.upperBound)
            }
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

    package let sampleRate: Int32
    package let totalFrames: Int64
    package let runs: [Run]

    package init(segments: [TimelineSegment], trackRange: CMTimeRange, sampleRate: Double) throws {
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
        let ramp: SpeedRamp?
        let audioMode: SegmentAudioSpeedMode

        func appendRuns(to runs: inout [Run], edited frames: Range<Int64>, source: Range<CMTime>,
                        available: Range<CMTime>, scale: Int32) throws {
            // Intersect in exact time before quantizing so track leads and tails stay outside DSP.
            let editedStart = try editedBoundary(at: available.lowerBound, in: source)
            let editedEnd = try editedBoundary(at: available.upperBound, in: source)
            var start = try RetimedAudioPlan.frame(editedStart, at: scale)
            var end = try RetimedAudioPlan.frame(editedEnd, at: scale)
            var first = try RetimedAudioPlan.frame(available.lowerBound, at: scale, rounding: .roundTowardPositiveInfinity)
            var last = try RetimedAudioPlan.frame(available.upperBound, at: scale)
            if rate == nil, ramp == nil, start < end {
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
            let rampRange: ClosedRange<Double>
            if ramp != nil {
                let fullEditedSpan = (edited.upperBound - edited.lowerBound).seconds
                if fullEditedSpan > 0 {
                    let e0 = min(1.0, max(0.0, (editedStart - edited.lowerBound).seconds / fullEditedSpan))
                    let e1 = min(1.0, max(e0, (editedEnd - edited.lowerBound).seconds / fullEditedSpan))
                    rampRange = e0...e1
                } else {
                    rampRange = 0.0...1.0
                }
            } else {
                rampRange = 0.0...1.0
            }
            runs.append(Run(editedFrames: start..<end, sourceFrames: first..<last, rate: rate,
                            ramp: ramp, rampEditedFractionRange: rampRange, audioMode: audioMode,
                            anchor: rate.map { _ in Run.Anchor(edited: edited.lowerBound, source: source.lowerBound) },
                            fadeInFrames: fadesIn ? fade : 0, fadeOutFrames: fade))
            if end < frames.upperBound { runs.append(RetimedAudioPlan.silence(end..<frames.upperBound)) }
        }

        private func editedBoundary(at boundary: CMTime, in source: Range<CMTime>) throws -> CMTime {
            if boundary == source.lowerBound { return edited.lowerBound }
            if boundary == source.upperBound { return edited.upperBound }
            if let ramp {
                let sourceSpan = (source.upperBound - source.lowerBound).seconds
                let u = sourceSpan > 0 ? min(1.0, max(0.0, (boundary - source.lowerBound).seconds / sourceSpan)) : 0.0
                let e = ramp.editedFraction(forSourceFraction: u)
                let editedSpan = (edited.upperBound - edited.lowerBound).seconds
                let offset = TimelineEdits.roundedTime(e * editedSpan)
                let result = try RetimedAudioPlan.exact(TimelineTimeMath.add(edited.lowerBound, offset))
                return min(max(edited.lowerBound, result), edited.upperBound)
            }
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
                guard sourceStart == sourceEnd, segment.rationalRate == nil, segment.ramp == nil else { throw invalidTimeline }
                spans.append(Span(edited: start..<end, source: nil, rate: nil, ramp: nil, audioMode: .mute))
                continue
            }
            guard sourceStart < sourceEnd else { throw invalidTimeline }
            if segment.kind == .gap {
                spans.append(Span(edited: start..<end, source: nil, rate: nil, ramp: nil, audioMode: .mute))
                continue
            }
            if segment.audioMode == .mute {
                spans.append(Span(edited: start..<end, source: nil, rate: nil, ramp: nil, audioMode: .mute))
                continue
            }
            if let ramp = segment.ramp {
                let sourceSpan = TimelineTimeMath.offset(.zero, from: sourceStart, to: sourceEnd)
                let expectedDuration = ramp.editedDuration(forSourceDuration: sourceSpan)
                let mappedEnd = try exact(TimelineTimeMath.add(start, expectedDuration))
                guard mappedEnd == end else { throw invalidTimeline }
                spans.append(Span(edited: start..<end, source: sourceStart..<sourceEnd, rate: nil,
                                  ramp: ramp, audioMode: segment.audioMode))
                continue
            }
            let rate = segment.rationalRate.flatMap { $0.isUnit ? nil : $0 }
            let mappedEnd = try exact(rate?.editedTime(at: sourceEnd, sourceStart: sourceStart, editedStart: start)
                                      ?? TimelineTimeMath.offset(start, from: sourceStart, to: sourceEnd))
            guard mappedEnd == end else { throw invalidTimeline }
            if let previous = spans.last, let previousSource = previous.source,
               previous.ramp == nil,
               previousSource.upperBound == sourceStart, previous.rate == rate,
               previous.audioMode == segment.audioMode {
                spans[spans.count - 1] = Span(edited: previous.edited.lowerBound..<end,
                                              source: previousSource.lowerBound..<sourceEnd, rate: rate,
                                              ramp: nil, audioMode: segment.audioMode)
            } else {
                spans.append(Span(edited: start..<end, source: sourceStart..<sourceEnd, rate: rate,
                                  ramp: nil, audioMode: segment.audioMode))
            }
        }
        return spans
    }

    private static func silence(_ frames: Range<Int64>) -> Run {
        Run(editedFrames: frames, sourceFrames: nil, rate: nil, ramp: nil, audioMode: .mute,
            anchor: nil, fadeInFrames: 0, fadeOutFrames: 0)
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
