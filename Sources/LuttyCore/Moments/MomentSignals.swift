import Foundation

/// Per-bin audio interest signals cached by source fingerprint (`moments.signals.audio`).
public struct MomentAudioSignals: Codable, Equatable, Sendable {
    public let duration: Double
    public let binDuration: Double
    public let loudnessNovelty: [Float]
    public let speech: [Float]
    public let laughter: [Float]
    public let shout: [Float]
    public let noisePenalty: [Float]
    /// Sorted source timestamps (in seconds) of quiet speech gaps suitable for range snapping.
    public let speechGapTimes: [Double]

    public init(
        duration: Double,
        binDuration: Double = 0.5,
        loudnessNovelty: [Float],
        speech: [Float],
        laughter: [Float],
        shout: [Float],
        noisePenalty: [Float],
        speechGapTimes: [Double] = []
    ) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.binDuration = binDuration.isFinite && binDuration > 0 ? binDuration : 0.5
        self.loudnessNovelty = loudnessNovelty
        self.speech = speech
        self.laughter = laughter
        self.shout = shout
        self.noisePenalty = noisePenalty
        self.speechGapTimes = speechGapTimes.filter { $0.isFinite && $0 >= 0 }.sorted()
    }

    public var binCount: Int {
        max(loudnessNovelty.count, speech.count, laughter.count, shout.count, noisePenalty.count)
    }

    /// True when at least one bin carries a positive audio signal. Clips without sound or with a completely silent
    /// track have all-zero signals and are judged on picture alone.
    public var hasSoundSignal: Bool {
        func anyPositive(_ values: [Float]) -> Bool {
            values.contains { $0.isFinite && $0 > 0 }
        }
        return anyPositive(speech) || anyPositive(laughter) || anyPositive(shout)
            || anyPositive(loudnessNovelty) || anyPositive(noisePenalty)
    }

    public static func silent(duration: Double, binDuration: Double = 0.5) -> MomentAudioSignals {
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        let step = binDuration.isFinite && binDuration > 0 ? binDuration : 0.5
        let count = safeDuration > 0 ? max(1, Int(ceil(safeDuration / step))) : 0
        let zeros = [Float](repeating: 0, count: count)
        return MomentAudioSignals(
            duration: safeDuration,
            binDuration: step,
            loudnessNovelty: zeros,
            speech: zeros,
            laughter: zeros,
            shout: zeros,
            noisePenalty: zeros,
            speechGapTimes: []
        )
    }
}

/// Per-bin visual interest signals cached by source fingerprint + input profile (`moments.signals.visual`).
public struct MomentVisualSignals: Codable, Equatable, Sendable {
    public let duration: Double
    public let binDuration: Double
    public let cameraInstability: [Float]
    public let subjectMotion: [Float]
    public let facePresence: [Float]
    public let saliency: [Float]

    public init(
        duration: Double,
        binDuration: Double = 0.5,
        cameraInstability: [Float],
        subjectMotion: [Float],
        facePresence: [Float],
        saliency: [Float]
    ) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.binDuration = binDuration.isFinite && binDuration > 0 ? binDuration : 0.5
        self.cameraInstability = cameraInstability
        self.subjectMotion = subjectMotion
        self.facePresence = facePresence
        self.saliency = saliency
    }

    public var binCount: Int {
        max(cameraInstability.count, subjectMotion.count, facePresence.count, saliency.count)
    }

    public static func empty(duration: Double, binDuration: Double = 0.5) -> MomentVisualSignals {
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        let step = binDuration.isFinite && binDuration > 0 ? binDuration : 0.5
        let count = safeDuration > 0 ? max(1, Int(ceil(safeDuration / step))) : 0
        let zeros = [Float](repeating: 0, count: count)
        return MomentVisualSignals(
            duration: safeDuration,
            binDuration: step,
            cameraInstability: zeros,
            subjectMotion: zeros,
            facePresence: zeros,
            saliency: zeros
        )
    }
}

/// Combined audio and visual signal tracks for one clip.
public struct MomentSignalBundle: Codable, Equatable, Sendable {
    public let duration: Double
    public let binDuration: Double
    public let audio: MomentAudioSignals?
    public let visual: MomentVisualSignals?

    public init(
        duration: Double,
        binDuration: Double = 0.5,
        audio: MomentAudioSignals? = nil,
        visual: MomentVisualSignals? = nil
    ) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.binDuration = binDuration.isFinite && binDuration > 0 ? binDuration : 0.5
        self.audio = audio
        self.visual = visual
    }
}

/// Downsamples per-bin moment scores into a compact normalized strip for video tiles.
public enum MomentHeatStrip {
    public static func downsample(_ scores: [Float], to binCount: Int = 32) -> [Float] {
        guard !scores.isEmpty, binCount > 0 else { return [] }
        let sanitized = scores.map { value -> Float in
            value.isFinite ? min(1, max(0, value)) : 0
        }
        if sanitized.count <= binCount {
            return sanitized
        }
        var result: [Float] = []
        result.reserveCapacity(binCount)
        let total = sanitized.count
        for index in 0..<binCount {
            let start = (index * total) / binCount
            let end = max(start + 1, ((index + 1) * total) / binCount)
            var peak: Float = 0
            for cursor in start..<min(end, total) {
                if sanitized[cursor] > peak {
                    peak = sanitized[cursor]
                }
            }
            result.append(peak)
        }
        return result
    }
}
