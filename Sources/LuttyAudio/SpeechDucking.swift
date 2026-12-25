import Foundation

/// A half-open edited-time interval `[start, end)` in seconds where speech is active.
public struct SpeechActivityRange: Codable, Equatable, Hashable, Sendable {
    public let start: Double
    public let end: Double

    /// Duration in seconds (`>= 0`).
    public var duration: Double { max(0, end - start) }

    public init(start: Double, end: Double) {
        let clampedStart = start.isFinite ? max(0, start) : 0
        let clampedEnd = end.isFinite ? max(clampedStart, end) : clampedStart
        self.start = clampedStart == 0 ? 0 : clampedStart
        self.end = clampedEnd == 0 ? 0 : clampedEnd
    }

    /// Filters empty or non-finite ranges, sorts by start time, and merges ranges that overlap,
    /// touch, or are separated by at most `mergeGap` seconds.
    public static func normalized(
        _ ranges: [SpeechActivityRange],
        mergeGap: Double = 0
    ) -> [SpeechActivityRange] {
        let gap = mergeGap.isFinite ? max(0, mergeGap) : 0
        let valid = ranges
            .filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { lhs, rhs in
                lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
            }
        var merged: [SpeechActivityRange] = []
        merged.reserveCapacity(valid.count)
        for range in valid {
            if let last = merged.last, range.start <= last.end + gap + 1e-12 {
                merged[merged.count - 1] = SpeechActivityRange(
                    start: last.start,
                    end: max(last.end, range.end)
                )
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// Clips `ranges` to `window` and shifts each surviving range by `offset` seconds,
    /// discarding empty results and normalizing the output.
    public static func clipped(
        _ ranges: [SpeechActivityRange],
        to window: Range<Double>,
        shiftBy offset: Double = 0
    ) -> [SpeechActivityRange] {
        guard window.lowerBound.isFinite,
              window.upperBound.isFinite,
              window.upperBound > window.lowerBound,
              offset.isFinite else {
            return []
        }
        var result: [SpeechActivityRange] = []
        result.reserveCapacity(ranges.count)
        for range in ranges {
            let lower = max(range.start, window.lowerBound)
            let upper = min(range.end, window.upperBound)
            guard upper > lower else { continue }
            let shiftedStart = max(0, lower + offset)
            let shiftedEnd = upper + offset
            if shiftedEnd > shiftedStart {
                result.append(SpeechActivityRange(start: shiftedStart, end: shiftedEnd))
            }
        }
        return normalized(result)
    }
}

/// Timing parameters for speech-driven music ducking.
///
/// Defaults follow broadcast dialogue ducking conventions:
/// - `attackSeconds` (`0.12 s`): ramps down ahead of speech onset fast enough to clear the first
///   syllable without clicking.
/// - `holdSeconds` (`0.45 s`): holds full attenuation across natural speaker breaths (~200–350 ms)
///   and brief inter-clause pauses so the music does not pump.
/// - `releaseSeconds` (`0.50 s`): swells music smoothly back to unity after a deliberate pause
///   (full recovery in `0.95 s` after speech ends).
public struct SpeechDuckingParameters: Codable, Equatable, Hashable, Sendable {
    public static let defaultAttackSeconds: Double = 0.12
    public static let defaultHoldSeconds: Double = 0.45
    public static let defaultReleaseSeconds: Double = 0.50

    public static let `default` = SpeechDuckingParameters()

    public var attackSeconds: Double
    public var holdSeconds: Double
    public var releaseSeconds: Double

    public init(
        attackSeconds: Double = SpeechDuckingParameters.defaultAttackSeconds,
        holdSeconds: Double = SpeechDuckingParameters.defaultHoldSeconds,
        releaseSeconds: Double = SpeechDuckingParameters.defaultReleaseSeconds
    ) {
        let a = attackSeconds.isFinite ? max(0, attackSeconds) : 0
        let h = holdSeconds.isFinite ? max(0, holdSeconds) : 0
        let r = releaseSeconds.isFinite ? max(0, releaseSeconds) : 0
        self.attackSeconds = a == 0 ? 0 : a
        self.holdSeconds = h == 0 ? 0 : h
        self.releaseSeconds = r == 0 ? 0 : r
    }
}

/// One piecewise-linear gain knot on the edited timeline.
public struct SpeechDuckingKnot: Codable, Equatable, Hashable, Sendable {
    public let timeSeconds: Double
    public let gain: Double

    public init(timeSeconds: Double, gain: Double) {
        let t = timeSeconds.isFinite ? max(0, timeSeconds) : 0
        let g = gain.isFinite ? min(1, max(0, gain)) : 1
        self.timeSeconds = t == 0 ? 0 : t
        self.gain = g == 0 ? 0 : g
    }
}

/// Pure, deterministic, stateless speech-driven ducking envelope computed from edited-time
/// `SpeechActivityRange`s with attack, hold, and release.
///
/// Because `gain(at:)` is computed purely from the normalized speech ranges and never from
/// running playback state, it returns the exact same value for a timestamp regardless of seeks,
/// chunk boundaries, or whether playback is live preview or offline export.
public struct SpeechDuckingEnvelope: Equatable, Hashable, Sendable {
    public static let unity = SpeechDuckingEnvelope(speechRanges: [], duckGain: 1.0)

    /// Target linear ducking gain (`0...1`) applied while speech is active or held.
    public let duckGain: Double
    /// Attack, hold, and release parameters used to build `knots`.
    public let parameters: SpeechDuckingParameters
    /// Piecewise-linear gain knots sorted in non-decreasing `timeSeconds` order.
    /// Empty when no ducking applies (`gain(at:)` returns `1.0` everywhere).
    public let knots: [SpeechDuckingKnot]

    /// True when the envelope applies no attenuation at any timestamp.
    public var isUnity: Bool { knots.isEmpty }

    public init(
        speechRanges: [SpeechActivityRange],
        duckGain: Double,
        parameters: SpeechDuckingParameters = .default
    ) {
        let clampedGain = duckGain.isFinite ? min(1.0, max(0.0, duckGain)) : 1.0
        self.duckGain = clampedGain == 0 ? 0 : clampedGain
        self.parameters = parameters

        guard clampedGain < 1.0 - 1e-12 else {
            self.knots = []
            return
        }

        let hold = parameters.holdSeconds
        let attack = parameters.attackSeconds
        let release = parameters.releaseSeconds

        // Any gap <= hold stays fully ducked, so merge overlapping, touching, and breath-separated spans first.
        let spans = SpeechActivityRange.normalized(speechRanges, mergeGap: hold)
        guard !spans.isEmpty else {
            self.knots = []
            return
        }

        var built: [SpeechDuckingKnot] = []
        built.reserveCapacity(spans.count * 4 + 2)

        let firstStart = spans[0].start
        if firstStart <= 1e-9 {
            built.append(SpeechDuckingKnot(timeSeconds: 0, gain: clampedGain))
        } else {
            let attackStart = max(0.0, firstStart - attack)
            if attackStart < firstStart {
                built.append(SpeechDuckingKnot(timeSeconds: attackStart, gain: 1.0))
                built.append(SpeechDuckingKnot(timeSeconds: firstStart, gain: clampedGain))
            } else {
                // Zero-duration attack step: anchor at 0 so binary search at exact `firstStart` yields `clampedGain`.
                built.append(SpeechDuckingKnot(timeSeconds: 0, gain: 1.0))
                built.append(SpeechDuckingKnot(timeSeconds: firstStart, gain: 1.0))
                built.append(SpeechDuckingKnot(timeSeconds: firstStart, gain: clampedGain))
            }
        }

        for index in spans.indices {
            let holdEnd = spans[index].end + hold
            built.append(SpeechDuckingKnot(timeSeconds: holdEnd, gain: clampedGain))

            if index + 1 < spans.count {
                let nextStart = spans[index + 1].start
                let gap = nextStart - holdEnd
                if gap >= release + attack {
                    let releaseEnd = holdEnd + release
                    built.append(SpeechDuckingKnot(timeSeconds: releaseEnd, gain: 1.0))
                    let nextAttackStart = nextStart - attack
                    if nextAttackStart > releaseEnd + 1e-12 {
                        built.append(SpeechDuckingKnot(timeSeconds: nextAttackStart, gain: 1.0))
                    }
                    built.append(SpeechDuckingKnot(timeSeconds: nextStart, gain: clampedGain))
                } else {
                    // Partial recovery: release and next attack intersect smoothly inside [holdEnd, nextStart].
                    let totalRamp = release + attack
                    let peakTime = (attack * holdEnd + release * nextStart) / totalRamp
                    let peakGain = clampedGain + (1.0 - clampedGain) * (gap / totalRamp)
                    built.append(SpeechDuckingKnot(timeSeconds: peakTime, gain: peakGain))
                    built.append(SpeechDuckingKnot(timeSeconds: nextStart, gain: clampedGain))
                }
            } else {
                built.append(SpeechDuckingKnot(timeSeconds: holdEnd + release, gain: 1.0))
            }
        }

        self.knots = built
    }

    /// Convenience initializer accepting attenuation in decibels (`<= 0`, where `0` is unity).
    public init(
        speechRanges: [SpeechActivityRange],
        duckDB: Double,
        parameters: SpeechDuckingParameters = .default
    ) {
        let linear: Double = if duckDB.isFinite, duckDB < 0 {
            pow(10.0, duckDB / 20.0)
        } else {
            1.0
        }
        self.init(speechRanges: speechRanges, duckGain: linear, parameters: parameters)
    }

    /// Evaluates the linear ducking gain (`0...1`) at `timeSeconds`.
    /// Empty envelopes return `1.0`; times outside the knot span hold the nearest endpoint.
    public func gain(at timeSeconds: Double) -> Double {
        guard timeSeconds.isFinite, let first = knots.first else {
            return 1.0
        }
        if timeSeconds <= first.timeSeconds {
            return first.gain
        }
        guard let last = knots.last else { return first.gain }
        if timeSeconds >= last.timeSeconds {
            return last.gain
        }

        var lower = 0
        var upper = knots.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if knots[mid].timeSeconds <= timeSeconds {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        guard lower > 0, lower < knots.count else {
            return last.gain
        }
        let left = knots[lower - 1]
        let right = knots[lower]
        let span = right.timeSeconds - left.timeSeconds
        guard span > 0 else { return right.gain }
        let t = min(1, max(0, (timeSeconds - left.timeSeconds) / span))
        return left.gain + (right.gain - left.gain) * t
    }
}
