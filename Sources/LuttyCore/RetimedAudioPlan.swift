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
            // A time this fine can be rounded, by less than a sample.
            guard TimelineTimeMath.isTimelineTime(mapped) else { throw RetimedAudioPlan.invalidTimeline }
            let frame = try RetimedAudioPlan.frame(mapped, at: sampleRate, rounding: .roundTowardNegativeInfinity)
            return min(max(source.lowerBound, frame), source.upperBound)
        }
    }

    /// A run that plays past its join and overlaps its neighbour, for a transition's sound.
    package struct Voice: Equatable, Sendable {
        /// An equal-power fade over exact edited frames.
        package struct Fade: Equatable, Sendable {
            package let start: Int64
            package let end: Int64

            /// 0 before the window, 1 after it.
            package func progress(at frame: Int64) -> Double {
                if frame < start { return 0 }
                if frame >= end { return 1 }
                return (Double(frame - start) + 0.5) / Double(end - start)
            }
        }

        package fileprivate(set) var run: Run
        /// The shots whose volume this sound has, however far it runs past its cut.
        package let levelRange: Range<Int64>
        package fileprivate(set) var fadeIn: Fade?
        package fileprivate(set) var fadeOut: Fade?
        /// The middle of each fade, where one sound takes over from the other.
        fileprivate(set) var takesOver: Int64?
        fileprivate(set) var handsOver: Int64?

        /// The frames in which this is the sound that is heard, so that no two voices share one.
        var heardFrames: Range<Int64> {
            let start = max(run.editedFrames.lowerBound, takesOver ?? .min)
            return start..<max(start, min(run.editedFrames.upperBound, handsOver ?? .max))
        }

        package func gain(at frame: Int64) -> Float {
            var gain: Float = 1
            if let fadeIn { gain *= Float(sin(fadeIn.progress(at: frame) * .pi / 2)) }
            if let fadeOut {
                let progress = fadeOut.progress(at: frame)
                gain *= progress >= 1 ? 0 : Float(cos(progress * .pi / 2))
            }
            return gain
        }
    }

    package let sampleRate: Int32
    package let totalFrames: Int64
    package let runs: [Run]
    /// The runs as they sound with the timeline's transitions: overlapping, and mixed together. Nil when no
    /// transition reaches the sound, so `runs` play one after another.
    package let voices: [Voice]?
    /// The shots' volumes. Runs merge across a split whatever their volumes, so a pitch run never restarts for one.
    package let levels: ShotLevels

    /// `transitions` carry each dissolve's crossfade, and sound that starts early or ends late. A silent shot, a hold
    /// or a gap has no sound of its own, but the shot beside it still fades across the join. `levels` replaces the
    /// volumes in `segments`, for a preview whose volumes changed since.
    package init(segments: [TimelineSegment], trackRange: CMTimeRange, sampleRate: Double,
                 transitions: [ResolvedTransitionSpan] = [], levels: ShotLevels? = nil) throws {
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
        var shots: [Shot] = []
        for span in spans {
            let firstRun = runs.count
            defer {
                if runs.count > firstRun {
                    shots.append(Shot(span: span, run: runs[firstRun...].firstIndex { $0.sourceFrames != nil }))
                }
            }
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
        self.levels = levels ?? ShotLevels(segments: segments)
        let first = try Self.frame(trackStart, at: scale, rounding: .roundTowardPositiveInfinity)
        let last = try Self.frame(trackEnd, at: scale, rounding: .roundTowardNegativeInfinity)
        voices = try Self.voices(of: shots, runs: runs, track: first..<max(first, last), scale: scale,
                                 transitions: transitions)
    }

    /// Where the plan can be heard, in order: whole runs, and with transitions the parts of silent runs that a
    /// neighbour's fade reaches. `source` is audio of the same track.
    package var audible: [(edited: Range<Int64>, source: Range<Int64>)] {
        let sounding = runs.compactMap { run in run.sourceFrames.map { (edited: run.editedFrames, source: $0) } }
        guard let voices else { return sounding }
        var result: [(edited: Range<Int64>, source: Range<Int64>)] = []
        for run in runs {
            if let source = run.sourceFrames {
                result.append((run.editedFrames, source))
                continue
            }
            var position = run.editedFrames.lowerBound
            for voice in voices {
                guard let source = voice.run.sourceFrames else { continue }
                let start = max(position, voice.run.editedFrames.lowerBound)
                let end = min(run.editedFrames.upperBound, voice.run.editedFrames.upperBound)
                guard start < end else { continue }
                result.append((start..<end, source))
                position = end
            }
        }
        return result
    }

    /// The runs with sound, in order, and the edited frames each is heard in. Sound that starts before its picture or
    /// ends after it counts where it is heard.
    var heard: [(run: Run, frames: Range<Int64>)] {
        if let voices { return voices.map { (run: $0.run, frames: $0.heardFrames) } }
        return runs.compactMap { $0.sourceFrames == nil ? nil : (run: $0, frames: $0.editedFrames) }
    }

    /// One span of the timeline and the run that carries its sound, if it has any.
    private struct Shot {
        let span: Span
        let run: Int?
    }

    /// The sound of every transition at a join, limited as `AudioEditing.boundaryPlan` limits it for clips without
    /// speed changes: to the shots' lengths, and to the audio the source has past each cut.
    private static func voices(of shots: [Shot], runs: [Run], track: Range<Int64>, scale: Int32,
                               transitions: [ResolvedTransitionSpan]) throws -> [Voice]? {
        guard !transitions.isEmpty, shots.count > 1 else { return nil }
        var voices: [Voice?] = runs.map { $0.sourceFrames == nil ? nil : Voice(run: $0, levelRange: $0.editedFrames) }
        var crosses = false
        for index in 1..<shots.count {
            let (outgoing, incoming) = (shots[index - 1], shots[index])
            guard !outgoing.span.isGap, !incoming.span.isGap, outgoing.run != nil || incoming.run != nil else { continue }
            let joinTime = incoming.span.edited.lowerBound
            guard let transition = transitions
                .filter({ abs($0.joinEditedTime - joinTime.seconds) < 0.02 })
                .min(by: { abs($0.joinEditedTime - joinTime.seconds) < abs($1.joinEditedTime - joinTime.seconds) })
            else { continue }
            let join = try frame(joinTime, at: scale)
            func length(_ span: Span) -> Double { (span.edited.upperBound - span.edited.lowerBound).seconds }
            let wanted = AudioEditing.resolvedAudioJoinParameters(
                for: transition, outgoingDuration: length(outgoing.span), incomingDuration: length(incoming.span),
                hasAdjacentLeft: index > 1 && !shots[index - 2].span.isGap,
                hasAdjacentRight: index + 1 < shots.count && !shots[index + 1].span.isGap)

            let before = outgoing.run.map { runs[$0] }
            let after = incoming.run.map { runs[$0] }
            // A silent side has nothing to run out of. A speed ramp is rendered as one piece and can't go past its
            // cut, so it fades inside its own shot instead.
            func spare(_ frames: Int64, _ run: Run) -> Int64 {
                max(0, run.rate.map { Int64((Double(frames) / $0.value).rounded(.down)) - 1 } ?? frames)
            }
            let unlimited = Int64(Int32.max)
            var spareAfterOutgoing = unlimited
            if let before, before.ramp == nil, before.editedFrames.upperBound == join, let source = before.sourceFrames {
                spareAfterOutgoing = min(unlimited, spare(track.upperBound - source.upperBound, before))
            }
            var spareBeforeIncoming = unlimited
            if let after, after.ramp == nil, after.editedFrames.lowerBound == join, let source = after.sourceFrames {
                spareBeforeIncoming = min(unlimited, spare(source.lowerBound - track.lowerBound, after), join)
            }
            let wantedOffset = Int64((wanted.splitOffsetSeconds * Double(scale)).rounded())
            let offset = min(max(wantedOffset, -spareBeforeIncoming), spareAfterOutgoing)
            let half = min(Int64((wanted.halfSeconds * Double(scale)).rounded(.down)),
                           max(0, min(spareBeforeIncoming + offset, spareAfterOutgoing - offset)))
            guard half > 0 || offset != 0 else { continue }
            let window = Voice.Fade(start: join + offset - half, end: join + offset + half)
            let dip = Int64(Double(scale) * AudioEditing.boundaryFadeSeconds)

            if let index = outgoing.run, let run = voices[index]?.run {
                voices[index]?.handsOver = join + offset
                let isRamp = run.ramp != nil
                voices[index]?.fadeOut = isRamp && window.end > join
                    ? Voice.Fade(start: max(0, min(window.start, join - dip)), end: join) : window
                if !isRamp, run.editedFrames.upperBound == join {
                    voices[index]?.run = try run.extended(to: max(join, window.end), track: track, scale: scale)
                } else if run.editedFrames.upperBound == join {
                    voices[index]?.run = run.fading(in: run.fadeInFrames, out: 0)
                }
            }
            if let index = incoming.run, let run = voices[index]?.run {
                voices[index]?.takesOver = join + offset
                let isRamp = run.ramp != nil
                voices[index]?.fadeIn = isRamp && window.start < join
                    ? Voice.Fade(start: join, end: max(window.end, join + dip)) : window
                if !isRamp, run.editedFrames.lowerBound == join {
                    voices[index]?.run = try run.extended(from: min(join, window.start), track: track, scale: scale)
                } else if run.editedFrames.lowerBound == join {
                    voices[index]?.run = run.fading(in: 0, out: run.fadeOutFrames)
                }
            }
            crosses = true
        }
        return crosses ? voices.compactMap(\.self) : nil
    }

    private struct Span {
        let edited: Range<CMTime>
        let source: Range<CMTime>?
        let rate: RationalRate?
        let ramp: SpeedRamp?
        let audioMode: SegmentAudioSpeedMode
        var isGap = false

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
                spans.append(Span(edited: start..<end, source: nil, rate: nil, ramp: nil, audioMode: .mute, isGap: true))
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

    fileprivate static func exact(_ time: CMTime) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(time), !time.hasBeenRounded else { throw invalidTimeline }
        return time
    }

    /// The usual half-away-from-zero grid, with checked arithmetic even at Int64 extremes.
    fileprivate static func frame(_ time: CMTime, at sampleRate: Int32,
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

private extension RetimedAudioPlan.Run {
    /// The same sound, starting at an earlier edited frame, with no fade of its own there.
    func extended(from start: Int64, track: Range<Int64>, scale: Int32) throws -> Self {
        guard let sourceFrames, start < editedFrames.lowerBound else { return fading(in: 0, out: fadeOutFrames) }
        let source = try sourceFrame(outside: start, scale: scale, rounding: .roundTowardNegativeInfinity)
            ?? sourceFrames.lowerBound - (editedFrames.lowerBound - start)
        return with(edited: start..<editedFrames.upperBound,
                    source: min(max(track.lowerBound, source), sourceFrames.lowerBound)..<sourceFrames.upperBound,
                    fadeIn: 0, fadeOut: fadeOutFrames)
    }

    /// The same sound, ending at a later edited frame, with no fade of its own there.
    func extended(to end: Int64, track: Range<Int64>, scale: Int32) throws -> Self {
        guard let sourceFrames, end > editedFrames.upperBound else { return fading(in: fadeInFrames, out: 0) }
        let source = try sourceFrame(outside: end, scale: scale, rounding: .roundTowardPositiveInfinity)
            ?? sourceFrames.upperBound + (end - editedFrames.upperBound)
        return with(edited: editedFrames.lowerBound..<end,
                    source: sourceFrames.lowerBound..<max(min(track.upperBound, source), sourceFrames.upperBound),
                    fadeIn: fadeInFrames, fadeOut: 0)
    }

    func fading(in fadeIn: Int, out fadeOut: Int) -> Self {
        with(edited: editedFrames, source: sourceFrames, fadeIn: fadeIn, fadeOut: fadeOut)
    }

    /// The source frame at an edited frame past either end, or nil when the run copies its source frame for frame.
    private func sourceFrame(outside edited: Int64, scale: Int32, rounding: CMTimeRoundingMethod) throws -> Int64? {
        guard let rate, let anchor else { return nil }
        let mapped = rate.sourceTime(at: CMTime(value: edited, timescale: scale), editedStart: anchor.edited,
                                     sourceStart: anchor.source)
        // A time this fine can be rounded. That moves the sound past a cut by less than a sample.
        guard TimelineTimeMath.isTimelineTime(mapped) else { return nil }
        return try RetimedAudioPlan.frame(mapped, at: scale, rounding: rounding)
    }

    private func with(edited: Range<Int64>, source: Range<Int64>?, fadeIn: Int, fadeOut: Int) -> Self {
        Self(editedFrames: edited, sourceFrames: source, rate: rate, ramp: ramp,
             rampEditedFractionRange: rampEditedFractionRange, audioMode: audioMode, anchor: anchor,
             fadeInFrames: fadeIn, fadeOutFrames: fadeOut)
    }
}
