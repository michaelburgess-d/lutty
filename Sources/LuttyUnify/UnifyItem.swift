import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// One input: a photo or video plus its base grade (the user's saved edits, or `Grade()`).
public struct UnifySource: Sendable {
    public var url: URL
    public var grade: Grade
    /// Saved Moments the project already has for this clip, if any.
    public var moments: ClipMoments

    public init(url: URL, grade: Grade = Grade(), moments: ClipMoments = ClipMoments()) {
        self.url = url
        self.grade = grade
        self.moments = moments
    }
}

/// A known Moment on a clip's edited timeline (already saved or cached; never triggers analysis).
public struct UnifyKnownMoment: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var isSaved: Bool
    public var score: Double

    public init(start: Double, end: Double, isSaved: Bool = false, score: Double = 0.5) {
        self.start = start
        self.end = end
        self.isSaved = isSaved
        self.score = score
    }

    public var range: ClosedRange<Double> { start...max(start, end) }
}

/// Audio loudness over a clip's edited timeline: RMS per fixed-length bin.
public struct UnifyActivity: Codable, Equatable, Sendable {
    public var binSeconds: Double
    public var levels: [Float]

    public init(binSeconds: Double, levels: [Float]) {
        self.binSeconds = binSeconds
        self.levels = levels
    }

    /// Bins at or above this level count as audible: 10 % of the clip's own peak, never below about −50 dBFS.
    public var threshold: Float { max(0.003, (levels.max() ?? 0) * 0.1) }

    /// First and last audible times, or nil when the clip is silent.
    public var soundRange: ClosedRange<Double>? {
        let threshold = threshold
        guard binSeconds > 0, let first = levels.firstIndex(where: { $0 >= threshold }),
              let last = levels.lastIndex(where: { $0 >= threshold }) else { return nil }
        return Double(first) * binSeconds...Double(last + 1) * binSeconds
    }

    /// The start of the `length`-second window inside `range` with the most audio energy.
    func loudestWindow(length: Double, in range: ClosedRange<Double>) -> Double {
        guard binSeconds > 0, length < range.upperBound - range.lowerBound, !levels.isEmpty else { return range.lowerBound }
        let powers = levels.map { Double($0 * $0) }
        var prefix = [0.0]
        prefix.reserveCapacity(powers.count + 1)
        var quantum = Double.infinity
        for power in powers {
            prefix.append(prefix[prefix.count - 1] + power)
            if power > 0 { quantum = min(quantum, Double(Float(power).ulp)) }
        }

        // Float squares share a binary quantum. When the whole prefix fits in Double at that
        // precision, both the old left-to-right sum and prefix subtraction are exact.
        let total = prefix[prefix.count - 1]
        let exact = total.isFinite && total.ulp <= quantum
        let roundoff = 2 * Double.ulpOfOne

        func sum(_ first: Int, _ last: Int) -> Double {
            guard first < last else { return 0 }
            var energy = 0.0
            for index in first..<last { energy += powers[index] }
            return energy
        }

        // A long flat region can have exact ties even if the rest of the envelope uses many
        // different exponents. Cache the end of its run and sum identical Float powers directly.
        var runStart = -1
        var runEnd = 0
        func exactSum(_ first: Int, _ last: Int) -> Double {
            guard first < last, last - first <= 1 << 29, powers[first].isFinite else { return sum(first, last) }
            if first < runStart || first >= runEnd {
                runStart = first
                runEnd = first + 1
                while runEnd < powers.count, powers[runEnd] == powers[first] { runEnd += 1 }
            }
            if last <= runEnd { return powers[first] * Double(last - first) }
            return sum(first, last)
        }

        var best = range.lowerBound
        var bestBounds = (lower: -1.0, upper: -1.0)
        var bestIndices = (first: 0, last: 0)
        var exactBest: Double? = -1
        var start = range.lowerBound
        while start + length <= range.upperBound + 1e-9 {
            let first = max(0, Int((start / binSeconds).rounded()))
            let last = min(levels.count, Int(((start + length) / binSeconds).rounded()))
            var energy: Double?
            var bounds = (lower: 0.0, upper: 0.0)
            if first >= last {
                energy = 0
            } else if !total.isFinite {
                energy = sum(first, last)
            } else {
                let estimate = prefix[last] - prefix[first]
                if exact {
                    energy = estimate
                } else {
                    // Bound both prefix errors, the subtraction and the original sequential sum.
                    // Only overlap at the comparison threshold needs the original summation order.
                    let prefixError = (prefix[first] * Double(first) + prefix[last] * Double(last)) * roundoff
                    let differenceError = prefixError + max(estimate, prefixError) * roundoff
                    let sumError = (estimate + differenceError) * (Double(last - first) * roundoff)
                    let error = differenceError + sumError
                    bounds = (max(0, (estimate - error).nextDown), (estimate + error).nextUp)
                }
            }
            if let energy { bounds = (energy, energy) }
            if !(bounds.upper <= bestBounds.lower + 1e-12) {
                if !(bounds.lower > bestBounds.upper + 1e-12) {
                    let candidate = energy ?? exactSum(first, last)
                    let incumbent = exactBest ?? exactSum(bestIndices.first, bestIndices.last)
                    exactBest = incumbent
                    bestBounds = (incumbent, incumbent)
                    energy = candidate
                    bounds = (candidate, candidate)
                }
                // Prefer the earlier window on ties so the choice is stable.
                if bounds.lower > bestBounds.upper + 1e-12 {
                    best = start
                    bestBounds = bounds
                    exactBest = energy
                    bestIndices = (first, last)
                }
            }
            let next = start + binSeconds
            if next == start { break }
            start = next
        }
        return min(best, range.upperBound - length)
    }
}

/// What analysis learned about one source.
public struct UnifyItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case photo
        case clip
    }

    public var url: URL
    public var kind: Kind
    /// Oriented pixel size after the grade's crop.
    public var width: Int
    public var height: Int
    /// Edited-timeline duration, clips only.
    public var duration: Double?
    public var fps: Double?
    /// The clip has an audio track that the base grade does not mute or remove.
    public var hasAudio: Bool
    /// Display-referred Rec.709 mean luma before any creative look.
    public var meanLuma: Double
    public var brightness: UnifyBrightness
    public var captureDate: Date?
    /// The base grade carries visible creative edits (look, style layers, picture adjustments or Auto).
    public var hasEdits: Bool
    public var activity: UnifyActivity?
    /// Detected speech-active ranges on the clip's edited timeline (seconds), or nil when not measured.
    public var speechRanges: [SpeechActivityRange]?
    /// Known Moments on the clip's edited timeline, best first (saved before suggested). Empty when none are known.
    public var knownMoments: [UnifyKnownMoment]

    public init(url: URL, kind: Kind, width: Int, height: Int, duration: Double? = nil, fps: Double? = nil,
                hasAudio: Bool = false, meanLuma: Double = 0.45, brightness: UnifyBrightness? = nil,
                captureDate: Date? = nil, hasEdits: Bool = false, activity: UnifyActivity? = nil,
                speechRanges: [SpeechActivityRange]? = nil, knownMoments: [UnifyKnownMoment] = []) {
        self.url = url
        self.kind = kind
        self.width = width
        self.height = height
        self.duration = duration
        self.fps = fps
        self.hasAudio = hasAudio
        self.meanLuma = meanLuma
        self.brightness = brightness ?? UnifyBrightness(luma: meanLuma)
        self.captureDate = captureDate
        self.hasEdits = hasEdits
        self.activity = activity
        self.speechRanges = speechRanges
        self.knownMoments = knownMoments
    }

    /// Best known Moment on the clip's edited timeline, when Moments are already known.
    public var bestMoment: ClosedRange<Double>? {
        knownMoments.first.map(\.range)
    }

    /// First audible time on the edited timeline.
    public var soundStart: Double? { activity?.soundRange?.lowerBound }
    /// Last audible time on the edited timeline.
    public var soundEnd: Double? { activity?.soundRange.map { min($0.upperBound, duration ?? $0.upperBound) } }

    private enum CodingKeys: String, CodingKey {
        case url, kind, width, height, duration, fps, hasAudio, meanLuma, brightness, captureDate, hasEdits, activity
        case speechRanges, knownMoments
        case soundStart, soundEnd
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = URL(fileURLWithPath: try container.decode(String.self, forKey: .url))
        kind = try container.decode(Kind.self, forKey: .kind)
        width = try container.decode(Int.self, forKey: .width)
        height = try container.decode(Int.self, forKey: .height)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        fps = try container.decodeIfPresent(Double.self, forKey: .fps)
        hasAudio = try container.decode(Bool.self, forKey: .hasAudio)
        meanLuma = try container.decode(Double.self, forKey: .meanLuma)
        brightness = try container.decode(UnifyBrightness.self, forKey: .brightness)
        captureDate = try container.decodeIfPresent(Date.self, forKey: .captureDate)
        hasEdits = try container.decodeIfPresent(Bool.self, forKey: .hasEdits) ?? false
        activity = try container.decodeIfPresent(UnifyActivity.self, forKey: .activity)
        speechRanges = try container.decodeIfPresent([SpeechActivityRange].self, forKey: .speechRanges)
        knownMoments = try container.decodeIfPresent([UnifyKnownMoment].self, forKey: .knownMoments) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url.path, forKey: .url)
        try container.encode(kind, forKey: .kind)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(fps, forKey: .fps)
        try container.encode(hasAudio, forKey: .hasAudio)
        try container.encode(meanLuma, forKey: .meanLuma)
        try container.encode(brightness, forKey: .brightness)
        try container.encodeIfPresent(captureDate, forKey: .captureDate)
        try container.encode(hasEdits, forKey: .hasEdits)
        try container.encodeIfPresent(activity, forKey: .activity)
        try container.encodeIfPresent(speechRanges, forKey: .speechRanges)
        if !knownMoments.isEmpty {
            try container.encode(knownMoments, forKey: .knownMoments)
        }
        try container.encodeIfPresent(soundStart, forKey: .soundStart)
        try container.encodeIfPresent(soundEnd, forKey: .soundEnd)
    }
}

/// Beat analysis of a soundtrack, covering one pass through the track.
public struct UnifySoundtrack: Codable, Equatable, Sendable {
    /// The loop period in seconds: from zero to the end of the latest audio track, where the mixer restarts the
    /// soundtrack. It can be shorter than the file's duration when a movie's picture outlasts its sound.
    public var duration: Double
    /// Estimated tempo, or nil when no steady pulse was found.
    public var tempo: Double?
    /// Beat times in seconds within the first loop of the track.
    public var beats: [Double]

    public init(duration: Double, tempo: Double? = nil, beats: [Double] = []) {
        self.duration = duration
        self.tempo = tempo
        self.beats = beats
    }
}
