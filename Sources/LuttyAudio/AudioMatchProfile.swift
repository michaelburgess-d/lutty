import AudioToolbox
import Foundation

/// Five-band spectral measurements or EQ deltas aligned with `AudioEdits.EQBand.allCases`
/// (180 Hz bass, 350 Hz low-mid, 1,250 Hz mid, 2,800 Hz high-mid, 4,500 Hz treble).
public struct AudioMatchBandValues: Codable, Equatable, Sendable {
    public var bass: Double
    public var lowMid: Double
    public var mid: Double
    public var highMid: Double
    public var treble: Double

    public static let zero = AudioMatchBandValues()

    public init(bass: Double = 0, lowMid: Double = 0, mid: Double = 0, highMid: Double = 0, treble: Double = 0) {
        self.bass = Self.clean(bass)
        self.lowMid = Self.clean(lowMid)
        self.mid = Self.clean(mid)
        self.highMid = Self.clean(highMid)
        self.treble = Self.clean(treble)
    }

    public subscript(_ band: AudioEdits.EQBand) -> Double {
        get {
            switch band {
            case .bass: bass
            case .lowMid: lowMid
            case .mid: mid
            case .highMid: highMid
            case .treble: treble
            }
        }
        set {
            let cleaned = Self.clean(newValue)
            switch band {
            case .bass: bass = cleaned
            case .lowMid: lowMid = cleaned
            case .mid: mid = cleaned
            case .highMid: highMid = cleaned
            case .treble: treble = cleaned
            }
        }
    }

    /// Values in `AudioEdits.EQBand.allCases` order (low to high).
    public var allValues: [Double] { [bass, lowMid, mid, highMid, treble] }

    /// Arithmetic mean across all five bands, in dB.
    public var mean: Double { (bass + lowMid + mid + highMid + treble) / 5.0 }

    /// True when every band value is zero.
    public var isNeutral: Bool { self == .zero }

    /// True when every band value is finite.
    public var isFinite: Bool { allValues.allSatisfy(\.isFinite) }

    /// Zero-mean tonal balance relative to the five-band mean, invariant to overall gain.
    public var relativeToMean: AudioMatchBandValues {
        let average = mean
        return AudioMatchBandValues(
            bass: bass - average,
            lowMid: lowMid - average,
            mid: mid - average,
            highMid: highMid - average,
            treble: treble - average
        )
    }

    private static func clean(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return value == 0 ? 0 : value
    }
}

/// Acoustic measurements of a clip's caller-provided PCM used by `AudioMatch.solve(_:options:)`.
///
/// ### PCM layout and channel weighting
/// - `measure(interleaved:sampleRate:channels:channelWeights:)` expects **interleaved Float32 PCM**
///   normalized to `[-1, 1]`, where sample `frame * channels + channel` is channel `channel` of `frame`.
/// - Trailing samples that do not form a complete frame (`samples.count % channels != 0`) are ignored.
/// - Non-finite samples (`NaN`, `±infinity`) are treated as digital silence (`0.0`), matching
///   `AudioLoudnessMeter` and `AudioProcessor`.
/// - By default, channels are weighted with ITU-R BS.1770-4 gain weights (`AudioLoudnessMeter.defaultWeights(for:)`:
///   `1.0` for mono/stereo/front, `0.0` for 5.1 LFE, `1.41` for surrounds). Callers with a serialized
///   `AudioChannelLayout` can resolve weights via `channelWeights(forLayoutData:channelCount:)`.
/// - Every filter (K-weighting, rumble, voice band and five EQ bands) runs independently per channel
///   before combining weighted power across channels, so out-of-phase stereo or multi-channel signals
///   never suffer phase cancellation.
public struct AudioMatchProfile: Codable, Equatable, Sendable {
    public enum ClipClass: String, CaseIterable, Codable, Equatable, Sendable {
        case speech, ambience, silent
    }

    /// Short-window duration (seconds) used for the 10th-percentile noise floor estimate.
    public static let shortWindowSeconds = 0.100
    /// Hop duration (seconds) between adjacent noise-floor short windows.
    public static let shortWindowHopSeconds = 0.050
    /// Percentile (`0...1`) taken across short-window K-weighted levels for `noiseFloorLUFS`.
    public static let noiseFloorPercentile = 0.10
    /// Low-pass cutoff (Hz, 4th-order Butterworth) defining low-frequency rumble energy.
    public static let rumbleCutoffHz = 120.0
    /// Minimum fraction of 100 ms bins with detected speech activity required to classify a clip as `.speech`.
    public static let speechClassificationThreshold = 0.15
    /// Crossover frequencies (Hz) partitioning the spectrum for the five `AudioEdits.EQBand` bands.
    public static let bandCrossoverHz: [Double] = [250.0, 660.0, 1_870.0, 3_550.0]

    private static let microFrameSeconds = 0.020
    private static let microFramesPerBin = 5
    private static let modulationContextMicroFrames = 50
    private static let minimumModulationMicroFrames = 15
    static let voiceLowCutoffHz = 300.0
    static let voiceHighCutoffHz = 3_400.0
    private static let syllableMinHz = 2.0
    private static let syllableMaxHz = 8.0
    private static let minimumVoiceBandRatio = 0.10
    private static let minimumSyllableModulationRMS = 0.20
    private static let minimumActiveBinVoiceRatioOfContext = 0.25
    private static let audibleWindowFloorLUFS = -90.0
    private static let bandLevelFloorDBFS = -120.0
    static let butterworthQ = 0.7071067811865476

    /// Sample rate in Hz (`0` when input was invalid).
    public let sampleRate: Double
    /// Number of interleaved channels (`0` when input was invalid).
    public let channelCount: Int
    /// Number of complete frames measured.
    public let frameCount: Int
    /// Content classification derived from audibility and speech-activity fraction.
    public let clipClass: ClipClass
    /// ITU-R BS.1770-4 K-weighted, gated integrated loudness in LUFS, or `nil` when silent / below −70 LUFS.
    public let integratedLUFS: Double?
    /// BS.1770 K-weighted gated loudness over speech-active 100 ms bins in LUFS, or `nil` when no speech bins pass.
    public let speechLUFS: Double?
    /// 10th percentile of 100 ms (50 ms hop) K-weighted short-window loudness in LUFS, clamped below at
    /// −90 LUFS for digital-zero pauses inside audible clips, or `nil` when silent.
    public let noiseFloorLUFS: Double?
    /// Fraction (`0...1`) of 100 ms analysis bins with voice-band syllable-rate activity.
    public let speechFraction: Double
    /// Share (`0...1`) of unweighted channel-weighted energy below 120 Hz.
    public let rumbleRatio: Double
    /// Channel-weighted RMS levels in dBFS for each `AudioEdits.EQBand`, floored at −120 dBFS per band,
    /// or `nil` when silent.
    public let bandLevelsDB: AudioMatchBandValues?
    /// ITU-R BS.1770-4 Annex 2 4× interpolated true peak in dBTP, or `nil` for digital silence or invalid input.
    public let truePeakDBTP: Double?
    /// Contiguous edited-time ranges (seconds) where voice-band syllable-rate speech activity was detected.
    public let speechRanges: [SpeechActivityRange]

    /// Measured duration in seconds (`0` for empty or invalid input).
    public var durationSeconds: Double {
        sampleRate > 0 ? Double(frameCount) / sampleRate : 0
    }

    /// True when the profile represents silence or unmeasurable audio.
    public var isSilent: Bool {
        switch clipClass {
        case .silent: true
        case .speech: speechLUFS == nil && integratedLUFS == nil
        case .ambience: integratedLUFS == nil
        }
    }

    public static let silent = AudioMatchProfile(
        sampleRate: 0,
        channelCount: 0,
        frameCount: 0,
        clipClass: .silent,
        integratedLUFS: nil,
        speechLUFS: nil,
        noiseFloorLUFS: nil,
        speechFraction: 0,
        rumbleRatio: 0,
        bandLevelsDB: nil,
        truePeakDBTP: nil,
        speechRanges: []
    )

    public init(
        sampleRate: Double = 48_000,
        channelCount: Int = 2,
        frameCount: Int = 0,
        clipClass: ClipClass,
        integratedLUFS: Double? = nil,
        speechLUFS: Double? = nil,
        noiseFloorLUFS: Double? = nil,
        speechFraction: Double = 0,
        rumbleRatio: Double = 0,
        bandLevelsDB: AudioMatchBandValues? = nil,
        truePeakDBTP: Double? = nil,
        speechRanges: [SpeechActivityRange] = []
    ) {
        self.sampleRate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 0
        self.channelCount = max(0, channelCount)
        self.frameCount = max(0, frameCount)
        self.clipClass = clipClass
        self.integratedLUFS = Self.finiteOrNil(integratedLUFS)
        self.speechLUFS = Self.finiteOrNil(speechLUFS)
        self.noiseFloorLUFS = Self.finiteOrNil(noiseFloorLUFS)
        self.speechFraction = Self.clampUnit(speechFraction)
        self.rumbleRatio = Self.clampUnit(rumbleRatio)
        self.bandLevelsDB = bandLevelsDB.flatMap { $0.isFinite ? $0 : nil }
        self.truePeakDBTP = Self.finiteOrNil(truePeakDBTP)
        self.speechRanges = SpeechActivityRange.normalized(speechRanges)
    }

    private enum CodingKeys: String, CodingKey {
        case sampleRate
        case channelCount
        case frameCount
        case clipClass
        case integratedLUFS
        case speechLUFS
        case noiseFloorLUFS
        case speechFraction
        case rumbleRatio
        case bandLevelsDB
        case truePeakDBTP
        case speechRanges
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sampleRate: try container.decode(Double.self, forKey: .sampleRate),
            channelCount: try container.decode(Int.self, forKey: .channelCount),
            frameCount: try container.decode(Int.self, forKey: .frameCount),
            clipClass: try container.decode(ClipClass.self, forKey: .clipClass),
            integratedLUFS: try container.decodeIfPresent(Double.self, forKey: .integratedLUFS),
            speechLUFS: try container.decodeIfPresent(Double.self, forKey: .speechLUFS),
            noiseFloorLUFS: try container.decodeIfPresent(Double.self, forKey: .noiseFloorLUFS),
            speechFraction: try container.decode(Double.self, forKey: .speechFraction),
            rumbleRatio: try container.decode(Double.self, forKey: .rumbleRatio),
            bandLevelsDB: try container.decodeIfPresent(AudioMatchBandValues.self, forKey: .bandLevelsDB),
            truePeakDBTP: try container.decodeIfPresent(Double.self, forKey: .truePeakDBTP),
            speechRanges: try container.decodeIfPresent([SpeechActivityRange].self, forKey: .speechRanges) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sampleRate, forKey: .sampleRate)
        try container.encode(channelCount, forKey: .channelCount)
        try container.encode(frameCount, forKey: .frameCount)
        try container.encode(clipClass, forKey: .clipClass)
        try container.encodeIfPresent(integratedLUFS, forKey: .integratedLUFS)
        try container.encodeIfPresent(speechLUFS, forKey: .speechLUFS)
        try container.encodeIfPresent(noiseFloorLUFS, forKey: .noiseFloorLUFS)
        try container.encode(speechFraction, forKey: .speechFraction)
        try container.encode(rumbleRatio, forKey: .rumbleRatio)
        try container.encodeIfPresent(bandLevelsDB, forKey: .bandLevelsDB)
        try container.encodeIfPresent(truePeakDBTP, forKey: .truePeakDBTP)
        if !speechRanges.isEmpty {
            try container.encode(speechRanges, forKey: .speechRanges)
        }
    }

    /// Default ITU-R BS.1770-4 channel weights matching `AudioLoudnessMeter.defaultWeights(for:)`.
    public static func defaultChannelWeights(for channelCount: Int) -> [Double] {
        AudioLoudnessMeter.defaultWeights(for: channelCount)
    }

    /// Resolves BS.1770-4 channel weights from a serialized Core Audio `AudioChannelLayout`, falling back
    /// to `defaultChannelWeights(for:)` when the layout is absent or unreadable.
    public static func channelWeights(forLayoutData layoutData: Data?, channelCount: Int) -> [Double] {
        guard channelCount > 0 else { return [] }
        guard let layoutData, !layoutData.isEmpty else {
            return AudioLoudnessMeter.defaultWeights(for: channelCount)
        }
        return layoutData.withUnsafeBytes { bytes in
            AudioLoudnessMeter.weights(layout: bytes, channelCount: channelCount)
        }
    }

    /// Profiles caller-provided interleaved Float32 PCM.
    public static func measure(
        interleaved samples: [Float],
        sampleRate: Double,
        channels: Int,
        channelWeights: [Double]? = nil
    ) -> AudioMatchProfile {
        samples.withUnsafeBufferPointer { buffer in
            measure(interleaved: buffer, sampleRate: sampleRate, channels: channels, channelWeights: channelWeights)
        }
    }

    /// Incremental, bounded-chunk measurement accumulator backing `AudioMatchProfile.measure(...)`
    /// and edited-PCM profiling adapters.
    ///
    /// ### Streaming and memory contract
    /// - Expects frame-aligned **interleaved Float32 PCM** chunks (`samples.count % channelCount == 0`);
    ///   trailing incomplete samples in a chunk are ignored.
    /// - Produces measurements invariant to how the input PCM is split across chunks, including
    ///   ITU-R BS.1770-4 integrated loudness, 4× interpolated true peak (with end flush), 10th-percentile
    ///   noise floor, syllable-modulated speech activity, rumble ratio, and 5-band EQ levels.
    /// - Never buffers raw PCM across chunks. Only constant per-channel filter state plus compact
    ///   20 ms / 50 ms / 100 ms power summaries (~1.44 KB/s, independent of sample rate and channel count)
    ///   are retained for exact percentile, modulation DFT, and gated-loudness statistics.
    public struct Accumulator: Sendable {
        private static let silenceChunkFrames = 2_048

        /// Validated sample rate in Hz (`0` when initialized with an invalid rate).
        public let sampleRate: Double
        /// Validated channel count (`0` when initialized with an invalid count).
        public let channelCount: Int
        /// Total complete frames accumulated so far.
        public private(set) var frameCount = 0

        /// True when both sample rate and channel count are valid.
        public var isValid: Bool { sampleRate > 0 && channelCount > 0 }

        private var loudnessMeter: AudioLoudnessMeter?
        private var truePeakDetector: TruePeakDetector?
        private var channelAnalyzers: [ChannelAnalyzer]
        private let microFrames: Int
        private let halfWindowFrames: Int

        private var microTotalPower: [Double] = []
        private var microVoicePower: [Double] = []
        private var microKPower: [Double] = []
        private var halfWindowKPower: [Double] = []

        private var microTotalAccum = 0.0
        private var microVoiceAccum = 0.0
        private var microKAccum = 0.0
        private var microCount = 0

        private var halfWindowKAccum = 0.0
        private var halfWindowCount = 0

        private var totalEnergy = 0.0
        private var rumbleEnergy = 0.0
        private var totalKWeightedEnergy = 0.0
        private var bandEnergy0 = 0.0
        private var bandEnergy1 = 0.0
        private var bandEnergy2 = 0.0
        private var bandEnergy3 = 0.0
        private var bandEnergy4 = 0.0

        private var maxTruePeak = 0.0
        private var hasActiveFilterState = false
        private var finishedProfile: AudioMatchProfile?

        public init(
            sampleRate: Double,
            channels: Int,
            channelWeights: [Double]? = nil
        ) {
            let validRate = sampleRate.isFinite && sampleRate > 0
            let validChannels = channels > 0
            self.sampleRate = validRate ? sampleRate : 0
            self.channelCount = validChannels ? channels : 0

            if validRate, validChannels {
                let weights = AudioMatchProfile.resolveWeights(channelWeights, channelCount: channels)
                loudnessMeter = AudioLoudnessMeter(rate: sampleRate, channels: channels, channelWeights: weights)
                truePeakDetector = TruePeakDetector(channels: channels)
                channelAnalyzers = (0..<channels).map { index in
                    ChannelAnalyzer(sampleRate: sampleRate, weight: weights[index])
                }
                microFrames = max(1, Int((sampleRate * AudioMatchProfile.microFrameSeconds).rounded()))
                halfWindowFrames = max(1, Int((sampleRate * AudioMatchProfile.shortWindowHopSeconds).rounded()))
            } else {
                loudnessMeter = nil
                truePeakDetector = nil
                channelAnalyzers = []
                microFrames = 1
                halfWindowFrames = 1
            }
        }

        /// Appends a frame-aligned chunk of interleaved Float32 PCM.
        public mutating func append(interleaved samples: [Float]) {
            samples.withUnsafeBufferPointer { append(interleaved: $0) }
        }

        /// Appends a frame-aligned chunk of interleaved Float32 PCM from an unsafe buffer.
        public mutating func append(interleaved samples: UnsafeBufferPointer<Float>) {
            guard finishedProfile == nil, isValid else { return }
            let chunkFrames = samples.count / channelCount
            guard chunkFrames > 0, let baseAddress = samples.baseAddress else { return }
            loudnessMeter?.append(baseAddress, frames: chunkFrames, channels: channelCount)
            processFrames(baseAddress: baseAddress, frames: chunkFrames)
        }

        /// Advances the accumulator across `frames` of digital silence (e.g. gaps, holds, or track leads).
        ///
        /// When filters hold active energy, up to 1.0 s of silence is processed sample-by-sample in
        /// bounded chunks so all biquads and the 12-tap true-peak interpolator decay cleanly before
        /// resetting negligible state and fast-advancing exact zero window summaries.
        public mutating func appendSilence(
            frames: Int,
            checkCancellation: () throws -> Void = { try Task.checkCancellation() }
        ) throws {
            guard finishedProfile == nil, isValid, frames > 0 else { return }
            if hasActiveFilterState {
                let decayFrames = max(TruePeakDetector.taps, Int((sampleRate * 1.0).rounded()))
                let tailFrames = min(frames, decayFrames)
                for offset in stride(from: 0, to: tailFrames, by: Self.silenceChunkFrames) {
                    try checkCancellation()
                    let count = min(Self.silenceChunkFrames, tailFrames - offset)
                    loudnessMeter?.append(nil, frames: count, channels: channelCount)
                    processFrames(baseAddress: nil, frames: count)
                }
                let remaining = frames - tailFrames
                guard remaining > 0 else { return }
                try checkCancellation()
                for index in channelAnalyzers.indices {
                    channelAnalyzers[index].reset()
                }
                truePeakDetector?.reset()
                hasActiveFilterState = false
                try loudnessMeter?.appendSilence(frames: remaining, checkCancellation: checkCancellation)
                advanceZeroSummaries(frames: remaining)
            } else {
                try checkCancellation()
                try loudnessMeter?.appendSilence(frames: frames, checkCancellation: checkCancellation)
                advanceZeroSummaries(frames: frames)
            }
        }

        /// Flushes the true-peak interpolator tail once and finalizes the `AudioMatchProfile`.
        /// Calling `finish()` again returns the same finalized profile without double-flushing.
        public mutating func finish() -> AudioMatchProfile {
            if let finishedProfile { return finishedProfile }
            guard isValid, frameCount > 0 else {
                let profile = AudioMatchProfile(
                    sampleRate: sampleRate,
                    channelCount: channelCount,
                    frameCount: 0,
                    clipClass: .silent
                )
                finishedProfile = profile
                return profile
            }

            // Flush the BS.1770 Annex 2 interpolator so peaks near the final sample are measured.
            truePeakDetector?.raiseFlushing(&maxTruePeak)
            let truePeakDBTP: Double? = maxTruePeak > 0 ? 20.0 * log10(maxTruePeak) : nil

            guard let integratedLUFS = loudnessMeter?.integratedLUFS else {
                let profile = AudioMatchProfile(
                    sampleRate: sampleRate,
                    channelCount: channelCount,
                    frameCount: frameCount,
                    clipClass: .silent,
                    integratedLUFS: nil,
                    speechLUFS: nil,
                    noiseFloorLUFS: nil,
                    speechFraction: 0,
                    rumbleRatio: 0,
                    bandLevelsDB: nil,
                    truePeakDBTP: truePeakDBTP
                )
                finishedProfile = profile
                return profile
            }

            let noiseFloorLUFS = AudioMatchProfile.computeNoiseFloorLUFS(
                halfWindowKPower: halfWindowKPower,
                totalKWeightedEnergy: totalKWeightedEnergy,
                frameCount: frameCount
            )

            let binSeconds = Double(microFrames * AudioMatchProfile.microFramesPerBin) / sampleRate
            let durationSeconds = Double(frameCount) / sampleRate
            let speechAnalysis = AudioMatchProfile.analyzeSpeechActivity(
                microTotalPower: microTotalPower,
                microVoicePower: microVoicePower,
                microKPower: microKPower,
                envelopeRateHz: sampleRate / Double(microFrames),
                binSeconds: binSeconds,
                durationSeconds: durationSeconds
            )

            let clipClass: ClipClass = (speechAnalysis.fraction >= AudioMatchProfile.speechClassificationThreshold && speechAnalysis.lufs != nil)
                ? .speech
                : .ambience

            let rumbleRatio = totalEnergy > 0 ? AudioMatchProfile.clampUnit(rumbleEnergy / totalEnergy) : 0.0

            let invFrames = 1.0 / Double(frameCount)
            let bandLevelsDB = AudioMatchBandValues(
                bass: AudioMatchProfile.bandPowerToDBFS(bandEnergy0 * invFrames),
                lowMid: AudioMatchProfile.bandPowerToDBFS(bandEnergy1 * invFrames),
                mid: AudioMatchProfile.bandPowerToDBFS(bandEnergy2 * invFrames),
                highMid: AudioMatchProfile.bandPowerToDBFS(bandEnergy3 * invFrames),
                treble: AudioMatchProfile.bandPowerToDBFS(bandEnergy4 * invFrames)
            )

            let profile = AudioMatchProfile(
                sampleRate: sampleRate,
                channelCount: channelCount,
                frameCount: frameCount,
                clipClass: clipClass,
                integratedLUFS: integratedLUFS,
                speechLUFS: speechAnalysis.lufs,
                noiseFloorLUFS: noiseFloorLUFS,
                speechFraction: speechAnalysis.fraction,
                rumbleRatio: rumbleRatio,
                bandLevelsDB: bandLevelsDB,
                truePeakDBTP: truePeakDBTP,
                speechRanges: speechAnalysis.ranges
            )
            finishedProfile = profile
            return profile
        }

        private mutating func processFrames(baseAddress: UnsafePointer<Float>?, frames: Int) {
            let channels = channelCount
            let invMicro = 1.0 / Double(microFrames)
            if let baseAddress {
                truePeakDetector?.raise(&maxTruePeak, interleaved: baseAddress, frames: frames, silencingNonFinite: true)
            } else {
                truePeakDetector?.raiseFlushing(&maxTruePeak, frames: frames)
            }
            // Moved out for the call, so the loop checks uniqueness once rather than once per sample.
            var analyzers = channelAnalyzers
            channelAnalyzers = []
            defer { channelAnalyzers = analyzers }
            var energies = ChannelAnalyzer.lanes(rumble: rumbleEnergy, bass: bandEnergy0, lowMid: bandEnergy1,
                                                 mid: bandEnergy2, highMid: bandEnergy3, treble: bandEnergy4)
            defer {
                rumbleEnergy = energies[ChannelAnalyzer.rumbleLane]
                bandEnergy0 = energies[ChannelAnalyzer.bassLane]
                bandEnergy1 = energies[ChannelAnalyzer.lowMidLane]
                bandEnergy2 = energies[ChannelAnalyzer.midLane]
                bandEnergy3 = energies[ChannelAnalyzer.highMidLane]
                bandEnergy4 = energies[ChannelAnalyzer.trebleLane]
            }
            for frame in 0..<frames {
                let offset = frame * channels
                var frameTotal = 0.0
                var frameVoice = 0.0
                var frameK = 0.0

                for channel in 0..<channels {
                    let sample: Double
                    if let baseAddress {
                        let raw = Double(baseAddress[offset + channel])
                        sample = raw.isFinite ? raw : 0.0
                        if sample != 0 { hasActiveFilterState = true }
                    } else {
                        sample = 0.0
                    }

                    guard analyzers[channel].weight > 0 else { continue }
                    let contribution = analyzers[channel].process(sample)
                    frameTotal += contribution.total
                    frameVoice += contribution.voice
                    frameK += contribution.bands[ChannelAnalyzer.kWeightedLane]
                    energies += contribution.bands
                }

                totalEnergy += frameTotal
                totalKWeightedEnergy += frameK

                microTotalAccum += frameTotal
                microVoiceAccum += frameVoice
                microKAccum += frameK
                microCount += 1
                if microCount == microFrames {
                    microTotalPower.append(microTotalAccum * invMicro)
                    microVoicePower.append(microVoiceAccum * invMicro)
                    microKPower.append(microKAccum * invMicro)
                    microTotalAccum = 0
                    microVoiceAccum = 0
                    microKAccum = 0
                    microCount = 0
                }

                halfWindowKAccum += frameK
                halfWindowCount += 1
                if halfWindowCount == halfWindowFrames {
                    halfWindowKPower.append(halfWindowKAccum / Double(halfWindowFrames))
                    halfWindowKAccum = 0
                    halfWindowCount = 0
                }
            }
            frameCount += frames
        }

        private mutating func advanceZeroSummaries(frames: Int) {
            frameCount += frames

            var remainingMicro = frames
            if microCount > 0 {
                let fill = min(remainingMicro, microFrames - microCount)
                microCount += fill
                remainingMicro -= fill
                if microCount == microFrames {
                    let invMicro = 1.0 / Double(microFrames)
                    microTotalPower.append(microTotalAccum * invMicro)
                    microVoicePower.append(microVoiceAccum * invMicro)
                    microKPower.append(microKAccum * invMicro)
                    microTotalAccum = 0
                    microVoiceAccum = 0
                    microKAccum = 0
                    microCount = 0
                }
            }
            if remainingMicro > 0 {
                let wholeMicro = remainingMicro / microFrames
                if wholeMicro > 0 {
                    microTotalPower.append(contentsOf: repeatElement(0.0, count: wholeMicro))
                    microVoicePower.append(contentsOf: repeatElement(0.0, count: wholeMicro))
                    microKPower.append(contentsOf: repeatElement(0.0, count: wholeMicro))
                }
                microCount = remainingMicro % microFrames
            }

            var remainingHalf = frames
            if halfWindowCount > 0 {
                let fill = min(remainingHalf, halfWindowFrames - halfWindowCount)
                halfWindowCount += fill
                remainingHalf -= fill
                if halfWindowCount == halfWindowFrames {
                    halfWindowKPower.append(halfWindowKAccum / Double(halfWindowFrames))
                    halfWindowKAccum = 0
                    halfWindowCount = 0
                }
            }
            if remainingHalf > 0 {
                let wholeHalf = remainingHalf / halfWindowFrames
                if wholeHalf > 0 {
                    halfWindowKPower.append(contentsOf: repeatElement(0.0, count: wholeHalf))
                }
                halfWindowCount = remainingHalf % halfWindowFrames
            }
        }
    }

    /// Profiles caller-provided interleaved Float32 PCM from an unsafe buffer.
    public static func measure(
        interleaved samples: UnsafeBufferPointer<Float>,
        sampleRate: Double,
        channels: Int,
        channelWeights: [Double]? = nil
    ) -> AudioMatchProfile {
        var accumulator = Accumulator(sampleRate: sampleRate, channels: channels, channelWeights: channelWeights)
        accumulator.append(interleaved: samples)
        return accumulator.finish()
    }

    // MARK: - Private DSP helpers

    /// Eight biquads advanced in step, one per lane, each with the arithmetic of `AudioBiquad.next`.
    struct BiquadBank {
        private let b0, b1, b2, a1, a2: SIMD8<Double>
        private var z1 = SIMD8<Double>.zero
        private var z2 = SIMD8<Double>.zero

        init(_ filters: [AudioBiquad]) {
            func lanes(_ value: (AudioBiquad.Coefficients) -> Double) -> SIMD8<Double> {
                SIMD8(filters.map { value($0.coefficients) })
            }
            b0 = lanes(\.b0)
            b1 = lanes(\.b1)
            b2 = lanes(\.b2)
            a1 = lanes(\.a1)
            a2 = lanes(\.a2)
        }

        mutating func next(_ sample: SIMD8<Double>) -> SIMD8<Double> {
            let output = b0 * sample + z1
            z1 = b1 * sample - a1 * output + z2
            z2 = b2 * sample - a2 * output
            return output
        }

        mutating func reset() {
            z1 = .zero
            z2 = .zero
        }
    }

    struct ChannelContribution {
        let total: Double
        let voice: Double
        /// Weighted energy per `ChannelAnalyzer` lane. The voice lane is unfinished here, so it is not used.
        let bands: SIMD8<Double>
    }

    struct ChannelAnalyzer {
        static let kWeightedLane = 0
        static let rumbleLane = 1
        static let voiceLane = 2
        static let lowMidLane = 3
        static let midLane = 4
        static let highMidLane = 5
        static let bassLane = 6
        static let trebleLane = 7

        static func lanes(rumble: Double, bass: Double, lowMid: Double, mid: Double, highMid: Double,
                          treble: Double) -> SIMD8<Double> {
            SIMD8(0, rumble, 0, lowMid, mid, highMid, bass, treble)
        }

        let weight: Double
        /// The filters that read the sample, in lane order.
        var first: BiquadBank
        /// The filters that read the first bank's output. Bass and treble have none, so an identity passes them on.
        var second: BiquadBank
        var voiceLP1: AudioBiquad
        var voiceLP2: AudioBiquad

        init(sampleRate: Double, weight: Double) {
            self.weight = weight
            let q = AudioMatchProfile.butterworthQ
            let cuts = AudioMatchProfile.bandCrossoverHz
            func filter(_ shape: AudioBiquad.Shape, _ frequency: Double) -> AudioBiquad {
                AudioBiquad(shape, frequency: frequency, sampleRate: sampleRate, q: q)
            }
            first = BiquadBank([
                AudioLoudnessMeter.bs1770Shelf(sampleRate: sampleRate),
                filter(.lowPass, AudioMatchProfile.rumbleCutoffHz),
                filter(.highPass, AudioMatchProfile.voiceLowCutoffHz),
                filter(.highPass, cuts[0]),
                filter(.highPass, cuts[1]),
                filter(.highPass, cuts[2]),
                filter(.lowPass, cuts[0]),
                filter(.highPass, cuts[3]),
            ])
            second = BiquadBank([
                AudioLoudnessMeter.bs1770HighPass(sampleRate: sampleRate),
                filter(.lowPass, AudioMatchProfile.rumbleCutoffHz),
                filter(.highPass, AudioMatchProfile.voiceLowCutoffHz),
                filter(.lowPass, cuts[1]),
                filter(.lowPass, cuts[2]),
                filter(.lowPass, cuts[3]),
                AudioBiquad(coefficients: .identity),
                AudioBiquad(coefficients: .identity),
            ])
            voiceLP1 = filter(.lowPass, AudioMatchProfile.voiceHighCutoffHz)
            voiceLP2 = filter(.lowPass, AudioMatchProfile.voiceHighCutoffHz)
        }

        mutating func process(_ sample: Double) -> ChannelContribution {
            let filtered = second.next(first.next(SIMD8(repeating: sample)))
            let voice = voiceLP2.next(voiceLP1.next(filtered[Self.voiceLane]))
            return ChannelContribution(
                total: weight * sample * sample,
                voice: weight * voice * voice,
                bands: weight * filtered * filtered
            )
        }

        mutating func reset() {
            first.reset()
            second.reset()
            voiceLP1.reset()
            voiceLP2.reset()
        }
    }

    private struct SpeechAnalysis {
        let fraction: Double
        let lufs: Double?
        let ranges: [SpeechActivityRange]
    }

    private static func resolveWeights(_ provided: [Double]?, channelCount: Int) -> [Double] {
        guard let provided else {
            return AudioLoudnessMeter.defaultWeights(for: channelCount)
        }
        return (0..<channelCount).map { index in
            guard index < provided.count else { return 1.0 }
            let weight = provided[index]
            return (weight.isFinite && weight >= 0) ? weight : 0.0
        }
    }

    private static func computeNoiseFloorLUFS(
        halfWindowKPower: [Double],
        totalKWeightedEnergy: Double,
        frameCount: Int
    ) -> Double {
        var windowLevels: [Double] = []
        if halfWindowKPower.count >= 2 {
            windowLevels.reserveCapacity(halfWindowKPower.count - 1)
            for index in 0..<(halfWindowKPower.count - 1) {
                let energy = 0.5 * (halfWindowKPower[index] + halfWindowKPower[index + 1])
                windowLevels.append(kPowerToBoundedLUFS(energy))
            }
        } else {
            let energy = totalKWeightedEnergy / Double(max(1, frameCount))
            windowLevels.append(kPowerToBoundedLUFS(energy))
        }
        return percentile(windowLevels, p: Self.noiseFloorPercentile)
    }

    private static func analyzeSpeechActivity(
        microTotalPower: [Double],
        microVoicePower: [Double],
        microKPower: [Double],
        envelopeRateHz: Double,
        binSeconds: Double,
        durationSeconds: Double
    ) -> SpeechAnalysis {
        let microCount = microVoicePower.count
        let binCount = microCount / Self.microFramesPerBin
        guard binCount > 0, microCount >= Self.minimumModulationMicroFrames else {
            return SpeechAnalysis(fraction: 0, lufs: nil, ranges: [])
        }

        let windowLength = min(Self.modulationContextMicroFrames, microCount)
        let df = envelopeRateHz / Double(windowLength)
        let minBin = max(1, Int(ceil(Self.syllableMinHz / df)))
        let maxBin = min(windowLength / 2 - 1, Int(floor(Self.syllableMaxHz / df)))
        guard minBin <= maxBin else {
            return SpeechAnalysis(fraction: 0, lufs: nil, ranges: [])
        }

        // Precompute cosine/sine basis tables for the 2–8 Hz syllable modulation DFT bins.
        let frequencyBins = Array(minBin...maxBin)
        let cosTables: [[Double]] = frequencyBins.map { bin in
            let step = 2.0 * .pi * Double(bin) / Double(windowLength)
            return (0..<windowLength).map { j in cos(step * Double(j)) }
        }
        let sinTables: [[Double]] = frequencyBins.map { bin in
            let step = 2.0 * .pi * Double(bin) / Double(windowLength)
            return (0..<windowLength).map { j in sin(step * Double(j)) }
        }

        let microVoiceRMS = microVoicePower.map { sqrt(max(0.0, $0)) }
        let absoluteGate = pow(10.0, (-70.0 + 0.691) / 10.0)
        let halfSpan = windowLength / 2
        let parsevalScale = 2.0 / Double(windowLength * windowLength)

        var speechBinKEnergies: [Double] = []
        speechBinKEnergies.reserveCapacity(binCount)
        var speechRanges: [SpeechActivityRange] = []

        for bin in 0..<binCount {
            let binStart = bin * Self.microFramesPerBin
            let binEnd = binStart + Self.microFramesPerBin

            var binTotal = 0.0
            var binVoice = 0.0
            var binK = 0.0
            for i in binStart..<binEnd {
                binTotal += microTotalPower[i]
                binVoice += microVoicePower[i]
                binK += microKPower[i]
            }
            let invBin = 1.0 / Double(Self.microFramesPerBin)
            binTotal *= invBin
            binVoice *= invBin
            binK *= invBin

            guard binK > absoluteGate, binTotal > 0, (binVoice / binTotal) >= Self.minimumVoiceBandRatio else {
                continue
            }

            let center = binStart + Self.microFramesPerBin / 2
            let contextStart = max(0, min(microCount - windowLength, center - halfSpan))
            let contextEnd = contextStart + windowLength

            var contextTotal = 0.0
            var contextVoice = 0.0
            var contextRMSSum = 0.0
            for i in contextStart..<contextEnd {
                contextTotal += microTotalPower[i]
                contextVoice += microVoicePower[i]
                contextRMSSum += microVoiceRMS[i]
            }
            guard contextTotal > 0, (contextVoice / contextTotal) >= Self.minimumVoiceBandRatio else {
                continue
            }
            let meanRMS = contextRMSSum / Double(windowLength)
            guard meanRMS > 1e-7 else { continue }

            let binVoiceRMS = sqrt(max(0.0, binVoice))
            guard binVoiceRMS >= Self.minimumActiveBinVoiceRatioOfContext * meanRMS else {
                continue
            }

            let invMean = 1.0 / meanRMS
            var syllablePower = 0.0
            for tableIndex in frequencyBins.indices {
                let cosRow = cosTables[tableIndex]
                let sinRow = sinTables[tableIndex]
                var real = 0.0
                var imag = 0.0
                for j in 0..<windowLength {
                    let deviation = microVoiceRMS[contextStart + j] * invMean - 1.0
                    real += deviation * cosRow[j]
                    imag -= deviation * sinRow[j]
                }
                syllablePower += real * real + imag * imag
            }
            let modulationRMS = sqrt(parsevalScale * syllablePower)
            if modulationRMS >= Self.minimumSyllableModulationRMS {
                speechBinKEnergies.append(binK)
                let start = Double(bin) * binSeconds
                let end = min(durationSeconds, Double(bin + 1) * binSeconds)
                if end > start {
                    if let last = speechRanges.last, start <= last.end + 1e-9 {
                        speechRanges[speechRanges.count - 1] = SpeechActivityRange(start: last.start, end: end)
                    } else {
                        speechRanges.append(SpeechActivityRange(start: start, end: end))
                    }
                }
            }
        }

        let fraction = Double(speechBinKEnergies.count) / Double(binCount)
        let speechLUFS = gatedLoudness(speechBinKEnergies)
        return SpeechAnalysis(fraction: fraction, lufs: speechLUFS, ranges: speechRanges)
    }

    private static func gatedLoudness(_ energies: [Double]) -> Double? {
        guard !energies.isEmpty else { return nil }
        let absoluteGate = pow(10.0, (-70.0 + 0.691) / 10.0)
        guard let absoluteMean = gatedMean(energies, gate: absoluteGate),
              let relativeMean = gatedMean(energies, gate: max(absoluteGate, absoluteMean * 0.1)),
              relativeMean > 0 else { return nil }
        return -0.691 + 10.0 * log10(relativeMean)
    }

    private static func gatedMean(_ energies: [Double], gate: Double) -> Double? {
        var count = 0
        var sum = 0.0
        for energy in energies where energy > gate {
            sum += energy
            count += 1
        }
        return count == 0 ? nil : sum / Double(count)
    }

    private static func kPowerToBoundedLUFS(_ energy: Double) -> Double {
        guard energy > 1e-12 else { return Self.audibleWindowFloorLUFS }
        return max(Self.audibleWindowFloorLUFS, -0.691 + 10.0 * log10(energy))
    }

    private static func bandPowerToDBFS(_ meanSquare: Double) -> Double {
        guard meanSquare > 1e-12 else { return Self.bandLevelFloorDBFS }
        return max(Self.bandLevelFloorDBFS, 10.0 * log10(meanSquare))
    }

    private static func percentile(_ values: [Double], p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return Self.audibleWindowFloorLUFS }
        if sorted.count == 1 { return sorted[0] }
        let clampedP = min(1.0, max(0.0, p))
        let position = clampedP * Double(sorted.count - 1)
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        if lower == upper { return sorted[lower] }
        let fraction = position - Double(lower)
        return sorted[lower] + fraction * (sorted[upper] - sorted[lower])
    }

    private static func finiteOrNil(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value == 0 ? 0 : value
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = min(1.0, max(0.0, value))
        return clamped == 0 ? 0 : clamped
    }
}
