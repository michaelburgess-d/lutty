import CoreMedia
import CryptoKit
import Foundation

/// Pure, media-free scoring and range detection for automatic moments (Plan 54).
public enum MomentDetector {
    public struct Parameters: Codable, Equatable, Sendable {
        public var threshold: Float
        public var growthFloorFraction: Float
        public var soundLeadSeconds: Double
        public var soundTrailSeconds: Double
        public var minDuration: Double
        public var maxDuration: Double
        public var mergeGapSeconds: Double
        public var speechSnapWindowSeconds: Double
        public var shortClipThresholdSeconds: Double

        public init(
            threshold: Float = 0.38,
            growthFloorFraction: Float = 0.40,
            soundLeadSeconds: Double = 2.0,
            soundTrailSeconds: Double = 3.0,
            minDuration: Double = 2.0,
            maxDuration: Double = 12.0,
            mergeGapSeconds: Double = 1.5,
            speechSnapWindowSeconds: Double = 0.75,
            shortClipThresholdSeconds: Double = 15.0
        ) {
            self.threshold = threshold
            self.growthFloorFraction = growthFloorFraction
            self.soundLeadSeconds = soundLeadSeconds
            self.soundTrailSeconds = soundTrailSeconds
            self.minDuration = minDuration
            self.maxDuration = maxDuration
            self.mergeGapSeconds = mergeGapSeconds
            self.speechSnapWindowSeconds = speechSnapWindowSeconds
            self.shortClipThresholdSeconds = shortClipThresholdSeconds
        }
    }

    /// Produces a stable RFC 4122 UUID from quantized source coordinates so repeated runs and
    /// CLI/app sessions assign identical IDs to the same detected range.
    public static func deterministicID(sourceStart: CMTime, sourceEnd: CMTime, sourceTime: CMTime) -> UUID {
        let startTicks = quantizedTicks(sourceStart)
        let endTicks = quantizedTicks(sourceEnd)
        let pointTicks = quantizedTicks(sourceTime)
        let payload = "lutty.moment.v1:\(startTicks):\(pointTicks):\(endTicks)"
        let digest = Array(SHA256.hash(data: Data(payload.utf8)))
        var bytes = Array(digest.prefix(16))
        // Set UUID version 5 (name-based) and RFC 4122 variant bits.
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let tuple: uuid_t = (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple)
    }

    private static func quantizedTicks(_ time: CMTime) -> Int64 {
        guard TimelineTimeMath.isTimelineTime(time) else { return 0 }
        let rounded = TimelineEdits.roundedTime(time.seconds)
        return rounded.value
    }

    /// Computes per-bin scores in `[0, 1]` and triggered reasons from available audio and/or visual signals.
    public static func scoreBins(
        signals: MomentSignalBundle,
        parameters: Parameters = .init()
    ) -> (scores: [Float], reasons: [[Moment.Reason]]) {
        _ = parameters
        guard signals.duration.isFinite, signals.duration > 0,
              signals.binDuration.isFinite, signals.binDuration > 0 else {
            return ([], [])
        }
        let expectedBins = max(1, Int(ceil(signals.duration / signals.binDuration)))
        let binCount = max(expectedBins, signals.audio?.binCount ?? 0, signals.visual?.binCount ?? 0)
        guard binCount > 0 else { return ([], []) }

        let activeAudio = signals.audio.flatMap { $0.hasSoundSignal ? $0 : nil }
        let hasAudio = activeAudio != nil
        let hasVisual = signals.visual != nil
        guard hasAudio || hasVisual else {
            return ([Float](repeating: 0, count: binCount), Array(repeating: [], count: binCount))
        }

        func sample(_ array: [Float]?, at index: Int) -> Float {
            guard let array, array.indices.contains(index) else { return 0 }
            let value = array[index]
            return value.isFinite ? min(1, max(0, value)) : 0
        }

        var scores = [Float](repeating: 0, count: binCount)
        var reasons = [[Moment.Reason]](repeating: [], count: binCount)

        for index in 0..<binCount {
            var binReasons: [Moment.Reason] = []
            var audioScore: Float = 0
            var visualScore: Float = 0
            var cameraInstability: Float = 0

            if let audio = activeAudio {
                let speech = sample(audio.speech, at: index)
                let laughter = sample(audio.laughter, at: index)
                let shout = sample(audio.shout, at: index)
                let novelty = sample(audio.loudnessNovelty, at: index)
                let noise = sample(audio.noisePenalty, at: index)

                let vocal = max(speech * 0.90, max(laughter, shout * 0.95))
                let positive = max(0.65 * vocal + 0.35 * novelty, 0.55 * novelty)
                audioScore = min(1, max(0, positive - 0.50 * noise))

                if speech >= 0.25 { binReasons.append(.speech) }
                if laughter >= 0.25 { binReasons.append(.laughter) }
                if shout >= 0.25 { binReasons.append(.shout) }
            }

            if let visual = signals.visual {
                let instability = sample(visual.cameraInstability, at: index)
                let motion = sample(visual.subjectMotion, at: index)
                let faces = sample(visual.facePresence, at: index)
                let saliency = sample(visual.saliency, at: index)
                cameraInstability = instability

                let positive = min(1, 0.55 * motion + 0.35 * faces + 0.25 * saliency)
                visualScore = min(1, max(0, positive - 0.45 * instability))

                if motion >= 0.30 { binReasons.append(.motion) }
                if saliency >= 0.45 { binReasons.append(.subject) }
                if faces >= 0.30 { binReasons.append(.faces) }
            }

            let combined: Float
            if hasAudio && hasVisual {
                let blended = max(
                    0.65 * audioScore + 0.35 * visualScore,
                    max(0.85 * audioScore, 0.80 * visualScore)
                )
                let dampened = audioScore >= 0.50 ? blended : max(0, blended - 0.15 * cameraInstability)
                combined = min(1, max(0, dampened))
            } else if hasAudio {
                combined = audioScore
            } else {
                combined = visualScore
            }

            scores[index] = combined
            reasons[index] = binReasons
        }

        return (scores, reasons)
    }

    private struct Candidate {
        var start: Double
        var end: Double
        var peakTime: Double
        var score: Float
        var reasons: Set<Moment.Reason>
        var soundTriggered: Bool
    }

    /// Detects suggested moments and builds a `ClipInterest` summary from signal tracks.
    public static func detect(
        signals: MomentSignalBundle,
        committed: ClipMoments = ClipMoments(),
        timeline: TimelineEdits = TimelineEdits(),
        parameters: Parameters = .init()
    ) -> (suggested: [Moment], interest: ClipInterest) {
        let duration = signals.duration
        guard duration.isFinite, duration > 0 else {
            let resolved = ClipMoments.resolve(committed: committed, suggested: [])
            return ([], ClipInterest.summarize(moments: resolved, heatBins: []))
        }

        let binDuration = signals.binDuration.isFinite && signals.binDuration > 0 ? signals.binDuration : 0.5
        let (scores, binReasons) = scoreBins(signals: signals, parameters: parameters)
        let heatBins = MomentHeatStrip.downsample(scores)
        guard !scores.isEmpty else {
            let resolved = ClipMoments.resolve(committed: committed, suggested: [])
            return ([], ClipInterest.summarize(moments: resolved, heatBins: heatBins))
        }

        let sourceDurationTime = TimelineEdits.roundedTime(duration)
        let visibleIntervals: [Range<Double>]
        if timeline.hasEdits {
            visibleIntervals = coalescedVisibleIntervals(timeline: timeline, sourceDuration: sourceDurationTime)
        } else {
            visibleIntervals = [0..<duration]
        }

        func visibleInterval(containing time: Double) -> Range<Double>? {
            visibleIntervals.first { $0.lowerBound <= time && time < $0.upperBound }
        }

        func isSoundTriggered(at bin: Int) -> Bool {
            guard let audio = signals.audio else { return false }
            func sanitized(_ array: [Float]) -> Float {
                guard array.indices.contains(bin) else { return 0 }
                let value = array[bin]
                return value.isFinite ? min(1, max(0, value)) : 0
            }
            let speech = sanitized(audio.speech)
            let laughter = sanitized(audio.laughter)
            let shout = sanitized(audio.shout)
            let novelty = sanitized(audio.loudnessNovelty)
            return max(speech, max(laughter, shout)) >= 0.25 || novelty >= 0.35
        }

        func reasonsInRange(start: Double, end: Double) -> [Moment.Reason] {
            let firstBin = max(0, min(scores.count - 1, Int(floor(start / binDuration))))
            let lastBin = max(firstBin, min(scores.count - 1, Int(ceil(end / binDuration)) - 1))
            var collected: Set<Moment.Reason> = []
            for index in firstBin...lastBin {
                collected.formUnion(binReasons[index])
            }
            return Moment.Reason.allCases.filter(collected.contains)
        }

        var rawCandidates: [Candidate] = []

        if duration <= parameters.shortClipThresholdSeconds {
            // Short clip rule: emit one whole-clip moment when peak passes threshold.
            var bestBin: Int?
            var bestScore: Float = -1
            for index in scores.indices {
                let center = min(duration.nextDown, (Double(index) + 0.5) * binDuration)
                guard visibleInterval(containing: center) != nil else { continue }
                if scores[index] > bestScore {
                    bestScore = scores[index]
                    bestBin = index
                }
            }
            if let bestBin, bestScore >= parameters.threshold {
                let peakTime = min(duration.nextDown, (Double(bestBin) + 0.5) * binDuration)
                if let interval = visibleInterval(containing: peakTime), interval.lowerBound < interval.upperBound {
                    let clampedPeak = min(max(interval.lowerBound, peakTime), interval.upperBound.nextDown)
                    rawCandidates.append(Candidate(
                        start: interval.lowerBound,
                        end: interval.upperBound,
                        peakTime: clampedPeak,
                        score: bestScore,
                        reasons: Set(reasonsInRange(start: interval.lowerBound, end: interval.upperBound)),
                        soundTriggered: isSoundTriggered(at: bestBin)
                    ))
                }
            }
        } else {
            // Long clip rule: local peaks >= threshold, capped at Int(duration / 20) + 3.
            let maxCount = max(1, Int(duration / 20.0) + 3)
            let peakIndices = localPeakIndices(in: scores, threshold: parameters.threshold)
            let orderedPeaks = peakIndices.sorted { lhs, rhs in
                if scores[lhs] != scores[rhs] { return scores[lhs] > scores[rhs] }
                return lhs < rhs
            }

            var accepted: [Candidate] = []
            for peak in orderedPeaks {
                guard accepted.count < maxCount else { break }
                let peakScore = scores[peak]
                let peakTime = min(duration.nextDown, (Double(peak) + 0.5) * binDuration)
                guard visibleInterval(containing: peakTime) != nil else { continue }
                if accepted.contains(where: { peakTime >= $0.start && peakTime <= $0.end }) {
                    continue
                }

                // 1. Grow outward while score >= growthFloorFraction * peakScore.
                let floor = peakScore * parameters.growthFloorFraction
                var leftBin = peak
                while leftBin > 0 && scores[leftBin - 1] >= floor {
                    leftBin -= 1
                }
                var rightBin = peak
                while rightBin + 1 < scores.count && scores[rightBin + 1] >= floor {
                    rightBin += 1
                }

                var start = Double(leftBin) * binDuration
                var end = min(duration, Double(rightBin + 1) * binDuration)
                let sound = isSoundTriggered(at: peak)

                // 2. Sound-triggered moments bias earlier (default -2 s / +3 s around peak).
                if sound {
                    start = min(start, max(0, peakTime - parameters.soundLeadSeconds))
                    end = max(end, min(duration, peakTime + parameters.soundTrailSeconds))
                }

                // 3. Clamp duration to [minDuration, maxDuration] around peakTime.
                (start, end) = clampDuration(
                    start: start,
                    end: end,
                    peakTime: peakTime,
                    duration: duration,
                    soundTriggered: sound,
                    parameters: parameters
                )

                accepted.append(Candidate(
                    start: start,
                    end: end,
                    peakTime: peakTime,
                    score: peakScore,
                    reasons: Set(reasonsInRange(start: start, end: end)),
                    soundTriggered: sound
                ))
            }

            // 4. Sort chronologically and merge ranges closer than mergeGapSeconds.
            accepted.sort { lhs, rhs in
                lhs.start == rhs.start ? lhs.peakTime < rhs.peakTime : lhs.start < rhs.start
            }

            var merged: [Candidate] = []
            for item in accepted {
                if var last = merged.last, item.start - last.end < parameters.mergeGapSeconds {
                    let combinedReasons = last.reasons.union(item.reasons)
                    let winningPeak = item.score > last.score ? item.peakTime : last.peakTime
                    let winningScore = max(last.score, item.score)
                    let sound = last.soundTriggered || item.soundTriggered
                    let rawStart = min(last.start, item.start)
                    let rawEnd = max(last.end, item.end)
                    let (clampedStart, clampedEnd) = clampDuration(
                        start: rawStart,
                        end: rawEnd,
                        peakTime: winningPeak,
                        duration: duration,
                        soundTriggered: sound,
                        parameters: parameters
                    )
                    last = Candidate(
                        start: clampedStart,
                        end: clampedEnd,
                        peakTime: winningPeak,
                        score: winningScore,
                        reasons: combinedReasons,
                        soundTriggered: sound
                    )
                    merged[merged.count - 1] = last
                } else {
                    merged.append(item)
                }
            }

            // 5. Snap start and end to nearest speech gap within ±speechSnapWindowSeconds.
            let speechGaps = (signals.audio?.hasSoundSignal == true ? signals.audio?.speechGapTimes : nil) ?? []
            if !speechGaps.isEmpty, parameters.speechSnapWindowSeconds > 0 {
                for index in merged.indices {
                    var candidate = merged[index]
                    if let snappedStart = nearestGap(
                        to: candidate.start,
                        in: speechGaps,
                        window: parameters.speechSnapWindowSeconds,
                        validRange: { gap in
                            gap >= 0 && gap <= candidate.peakTime &&
                                (candidate.end - gap) >= parameters.minDuration &&
                                (candidate.end - gap) <= parameters.maxDuration
                        }
                    ) {
                        candidate.start = snappedStart
                    }
                    if let snappedEnd = nearestGap(
                        to: candidate.end,
                        in: speechGaps,
                        window: parameters.speechSnapWindowSeconds,
                        validRange: { gap in
                            gap <= duration && gap > candidate.peakTime &&
                                (gap - candidate.start) >= parameters.minDuration &&
                                (gap - candidate.start) <= parameters.maxDuration
                        }
                    ) {
                        candidate.end = snappedEnd
                    }
                    merged[index] = candidate
                }
            }

            // 6. Clip to visible footage when the timeline has edits.
            for var candidate in merged {
                guard let interval = visibleInterval(containing: candidate.peakTime) else { continue }
                candidate.start = max(candidate.start, interval.lowerBound)
                candidate.end = min(candidate.end, interval.upperBound)
                guard candidate.start <= candidate.peakTime, candidate.peakTime < candidate.end else { continue }
                candidate.reasons = Set(reasonsInRange(start: candidate.start, end: candidate.end))
                    .union(candidate.reasons)
                rawCandidates.append(candidate)
            }

            if rawCandidates.count > maxCount {
                rawCandidates = Array(
                    rawCandidates.sorted { lhs, rhs in
                        lhs.score == rhs.score ? lhs.start < rhs.start : lhs.score > rhs.score
                    }.prefix(maxCount)
                ).sorted { lhs, rhs in
                    lhs.start == rhs.start ? lhs.peakTime < rhs.peakTime : lhs.start < rhs.start
                }
            }
        }

        // Convert to Moment values with deterministic IDs.
        let dismissed = committed.moments.filter { $0.state == .dismissed }
        var suggested: [Moment] = []
        suggested.reserveCapacity(rawCandidates.count)
        for candidate in rawCandidates {
            let startTime = TimelineEdits.roundedTime(max(0, candidate.start))
            let endTime = TimelineEdits.roundedTime(min(duration, candidate.end))
            guard endTime > startTime else { continue }
            var pointTime = TimelineEdits.roundedTime(candidate.peakTime)
            if pointTime < startTime { pointTime = startTime }
            if pointTime >= endTime {
                let stepped = CMTime(value: max(startTime.value, endTime.value - 1), timescale: endTime.timescale)
                guard stepped >= startTime, stepped < endTime else { continue }
                pointTime = stepped
            }
            let orderedReasons = Moment.Reason.allCases.filter(candidate.reasons.contains)
            let id = deterministicID(sourceStart: startTime, sourceEnd: endTime, sourceTime: pointTime)
            guard let moment = try? Moment(
                id: id,
                sourceTime: pointTime,
                sourceStart: startTime,
                sourceEnd: endTime,
                origin: .auto,
                score: Double(min(1, max(0, candidate.score))),
                reasons: orderedReasons,
                state: .suggested
            ) else { continue }

            // Drop suggestions overlapping any dismissed committed moment by > 50%.
            let span = (moment.sourceEnd - moment.sourceStart).seconds
            let suppressed = dismissed.contains { existing in
                let overlap = min(moment.sourceEnd.seconds, existing.sourceEnd.seconds)
                    - max(moment.sourceStart.seconds, existing.sourceStart.seconds)
                return span > 0 && overlap > span * 0.5
            }
            if !suppressed {
                suggested.append(moment)
            }
        }

        let resolved = ClipMoments.resolve(committed: committed, suggested: suggested)
        let interest = ClipInterest.summarize(moments: resolved, heatBins: heatBins)
        return (suggested: suggested, interest: interest)
    }

    // MARK: - Helpers

    private static func localPeakIndices(in scores: [Float], threshold: Float) -> [Int] {
        var peaks: [Int] = []
        let count = scores.count
        var index = 0
        while index < count {
            let value = scores[index]
            guard value >= threshold else {
                index += 1
                continue
            }
            // Handle flat plateaus as one peak at the plateau midpoint.
            var plateauEnd = index
            while plateauEnd + 1 < count && scores[plateauEnd + 1] == value {
                plateauEnd += 1
            }
            let leftLower = index == 0 || scores[index - 1] < value
            let rightLower = plateauEnd == count - 1 || scores[plateauEnd + 1] < value
            if leftLower && rightLower {
                peaks.append((index + plateauEnd) / 2)
            }
            index = plateauEnd + 1
        }
        return peaks
    }

    private static func clampDuration(
        start rawStart: Double,
        end rawEnd: Double,
        peakTime: Double,
        duration: Double,
        soundTriggered: Bool,
        parameters: Parameters
    ) -> (Double, Double) {
        var start = max(0, min(rawStart, peakTime))
        var end = min(duration, max(rawEnd, peakTime.nextUp))
        let minDur = min(parameters.minDuration, duration)
        let maxDur = max(minDur, parameters.maxDuration)

        let leadFraction: Double
        if soundTriggered {
            let sum = parameters.soundLeadSeconds + parameters.soundTrailSeconds
            leadFraction = sum > 0 ? parameters.soundLeadSeconds / sum : 0.4
        } else {
            leadFraction = 0.5
        }

        if end - start < minDur {
            var targetStart = peakTime - minDur * leadFraction
            var targetEnd = targetStart + minDur
            if targetStart < 0 {
                targetEnd = min(duration, targetEnd - targetStart)
                targetStart = 0
            }
            if targetEnd > duration {
                targetStart = max(0, targetStart - (targetEnd - duration))
                targetEnd = duration
            }
            start = min(targetStart, peakTime)
            end = max(targetEnd, min(duration, peakTime.nextUp))
        } else if end - start > maxDur {
            var targetStart = peakTime - maxDur * leadFraction
            var targetEnd = targetStart + maxDur
            if targetStart < start {
                targetEnd = min(end, targetEnd + (start - targetStart))
                targetStart = start
            }
            if targetEnd > end {
                targetStart = max(start, targetStart - (targetEnd - end))
                targetEnd = end
            }
            start = max(0, min(targetStart, peakTime))
            end = min(duration, max(targetEnd, peakTime.nextUp))
            if end - start > maxDur {
                end = min(duration, start + maxDur)
            }
        }

        return (start, end)
    }

    private static func nearestGap(
        to target: Double,
        in gaps: [Double],
        window: Double,
        validRange: (Double) -> Bool
    ) -> Double? {
        var best: Double?
        var bestDistance = window + 1e-9
        for gap in gaps {
            let distance = abs(gap - target)
            guard distance <= window, distance < bestDistance, validRange(gap) else { continue }
            bestDistance = distance
            best = gap
        }
        return best
    }

    private static func coalescedVisibleIntervals(
        timeline: TimelineEdits,
        sourceDuration: CMTime
    ) -> [Range<Double>] {
        let clipSegments = timeline.segments(sourceDuration: sourceDuration)
            .filter { $0.kind == .clip && $0.sourceStart < $0.sourceEnd }
            .sorted { $0.sourceStart < $1.sourceStart }
        var intervals: [Range<Double>] = []
        for segment in clipSegments {
            if let last = intervals.last, abs(segment.sourceStart - last.upperBound) < 1e-6 {
                intervals[intervals.count - 1] = last.lowerBound..<max(last.upperBound, segment.sourceEnd)
            } else {
                intervals.append(segment.sourceStart..<segment.sourceEnd)
            }
        }
        return intervals
    }
}
