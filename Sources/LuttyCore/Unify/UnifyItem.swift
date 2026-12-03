import Foundation

/// One input: a photo or video plus its base grade (the user's saved edits, or `Grade()`).
public struct UnifySource: Sendable {
    public var url: URL
    public var grade: Grade

    public init(url: URL, grade: Grade = Grade()) {
        self.url = url
        self.grade = grade
    }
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
        let step = binSeconds
        var best = range.lowerBound
        var bestEnergy = -1.0
        var start = range.lowerBound
        while start + length <= range.upperBound + 1e-9 {
            let first = max(0, Int((start / binSeconds).rounded()))
            let last = min(levels.count, Int(((start + length) / binSeconds).rounded()))
            var energy = 0.0
            if first < last { for index in first..<last { energy += Double(levels[index] * levels[index]) } }
            // Prefer the earlier window on ties so the choice is stable.
            if energy > bestEnergy + 1e-12 {
                bestEnergy = energy
                best = start
            }
            start += step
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

    public init(url: URL, kind: Kind, width: Int, height: Int, duration: Double? = nil, fps: Double? = nil,
                hasAudio: Bool = false, meanLuma: Double = 0.45, brightness: UnifyBrightness? = nil,
                captureDate: Date? = nil, hasEdits: Bool = false, activity: UnifyActivity? = nil) {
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
    }

    /// First audible time on the edited timeline.
    public var soundStart: Double? { activity?.soundRange?.lowerBound }
    /// Last audible time on the edited timeline.
    public var soundEnd: Double? { activity?.soundRange.map { min($0.upperBound, duration ?? $0.upperBound) } }

    private enum CodingKeys: String, CodingKey {
        case url, kind, width, height, duration, fps, hasAudio, meanLuma, brightness, captureDate, hasEdits, activity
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
        try container.encodeIfPresent(soundStart, forKey: .soundStart)
        try container.encodeIfPresent(soundEnd, forKey: .soundEnd)
    }
}

/// Beat analysis of a soundtrack, covering one pass through the track.
public struct UnifySoundtrack: Codable, Equatable, Sendable {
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
