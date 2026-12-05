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
    private static let voiceLowCutoffHz = 300.0
    private static let voiceHighCutoffHz = 3_400.0
    private static let syllableMinHz = 2.0
    private static let syllableMaxHz = 8.0
    private static let minimumVoiceBandRatio = 0.10
    private static let minimumSyllableModulationRMS = 0.20
    private static let minimumActiveBinVoiceRatioOfContext = 0.25
    private static let audibleWindowFloorLUFS = -90.0
    private static let bandLevelFloorDBFS = -120.0
    private static let butterworthQ = 0.7071067811865476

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
        truePeakDBTP: nil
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
        truePeakDBTP: Double? = nil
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

    /// Profiles caller-provided interleaved Float32 PCM from an unsafe buffer.
    public static func measure(
        interleaved samples: UnsafeBufferPointer<Float>,
        sampleRate: Double,
        channels: Int,
        channelWeights: [Double]? = nil
    ) -> AudioMatchProfile {
        let validRate = sampleRate.isFinite && sampleRate > 0
        let validChannels = channels > 0
        guard validRate, validChannels else {
            return AudioMatchProfile(
                sampleRate: validRate ? sampleRate : 0,
                channelCount: validChannels ? channels : 0,
                frameCount: 0,
                clipClass: .silent
            )
        }

        let frameCount = samples.count / channels
        guard frameCount > 0, let baseAddress = samples.baseAddress else {
            return AudioMatchProfile(
                sampleRate: sampleRate,
                channelCount: channels,
                frameCount: 0,
                clipClass: .silent
            )
        }

        let weights = resolveWeights(channelWeights, channelCount: channels)

        var loudnessMeter = AudioLoudnessMeter(rate: sampleRate, channels: channels, channelWeights: weights)
        loudnessMeter.append(baseAddress, frames: frameCount, channels: channels)

        var truePeakDetector = TruePeakDetector(channels: channels)
        var channelAnalyzers = (0..<channels).map { index in
            ChannelAnalyzer(sampleRate: sampleRate, weight: weights[index])
        }

        let microFrames = max(1, Int((sampleRate * Self.microFrameSeconds).rounded()))
        let halfWindowFrames = max(1, Int((sampleRate * Self.shortWindowHopSeconds).rounded()))

        var microTotalPower: [Double] = []
        var microVoicePower: [Double] = []
        var microKPower: [Double] = []
        microTotalPower.reserveCapacity(frameCount / microFrames + 1)
        microVoicePower.reserveCapacity(frameCount / microFrames + 1)
        microKPower.reserveCapacity(frameCount / microFrames + 1)

        var halfWindowKPower: [Double] = []
        halfWindowKPower.reserveCapacity(frameCount / halfWindowFrames + 1)

        var microTotalAccum = 0.0
        var microVoiceAccum = 0.0
        var microKAccum = 0.0
        var microCount = 0

        var halfWindowKAccum = 0.0
        var halfWindowCount = 0

        var totalEnergy = 0.0
        var rumbleEnergy = 0.0
        var totalKWeightedEnergy = 0.0
        var bandEnergy0 = 0.0
        var bandEnergy1 = 0.0
        var bandEnergy2 = 0.0
        var bandEnergy3 = 0.0
        var bandEnergy4 = 0.0

        var peakFrame = [Double](repeating: 0, count: channels)
        var maxTruePeak = 0.0

        for frame in 0..<frameCount {
            let offset = frame * channels
            var frameTotal = 0.0
            var frameVoice = 0.0
            var frameK = 0.0

            for channel in 0..<channels {
                let raw = Double(baseAddress[offset + channel])
                let sample = raw.isFinite ? raw : 0.0
                peakFrame[channel] = sample

                let contribution = channelAnalyzers[channel].process(sample)
                frameTotal += contribution.total
                frameVoice += contribution.voice
                frameK += contribution.kWeighted
                rumbleEnergy += contribution.rumble
                bandEnergy0 += contribution.bass
                bandEnergy1 += contribution.lowMid
                bandEnergy2 += contribution.mid
                bandEnergy3 += contribution.highMid
                bandEnergy4 += contribution.treble
            }

            maxTruePeak = max(maxTruePeak, truePeakDetector.push(peakFrame, count: channels, measure: true))

            totalEnergy += frameTotal
            totalKWeightedEnergy += frameK

            microTotalAccum += frameTotal
            microVoiceAccum += frameVoice
            microKAccum += frameK
            microCount += 1
            if microCount == microFrames {
                let inv = 1.0 / Double(microFrames)
                microTotalPower.append(microTotalAccum * inv)
                microVoicePower.append(microVoiceAccum * inv)
                microKPower.append(microKAccum * inv)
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

        // Flush the BS.1770 Annex 2 interpolator so peaks near the final sample are measured.
        for channel in 0..<channels { peakFrame[channel] = 0 }
        for _ in 0..<TruePeakDetector.taps {
            maxTruePeak = max(maxTruePeak, truePeakDetector.push(peakFrame, count: channels, measure: true))
        }
        let truePeakDBTP: Double? = maxTruePeak > 0 ? 20.0 * log10(maxTruePeak) : nil

        guard let integratedLUFS = loudnessMeter.integratedLUFS else {
            return AudioMatchProfile(
                sampleRate: sampleRate,
                channelCount: channels,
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
        }

        let noiseFloorLUFS = computeNoiseFloorLUFS(
            halfWindowKPower: halfWindowKPower,
            totalKWeightedEnergy: totalKWeightedEnergy,
            frameCount: frameCount
        )

        let speechAnalysis = analyzeSpeechActivity(
            microTotalPower: microTotalPower,
            microVoicePower: microVoicePower,
            microKPower: microKPower,
            envelopeRateHz: sampleRate / Double(microFrames)
        )

        let clipClass: ClipClass = (speechAnalysis.fraction >= Self.speechClassificationThreshold && speechAnalysis.lufs != nil)
            ? .speech
            : .ambience

        let rumbleRatio = totalEnergy > 0 ? clampUnit(rumbleEnergy / totalEnergy) : 0.0

        let invFrames = 1.0 / Double(frameCount)
        let bandLevelsDB = AudioMatchBandValues(
            bass: bandPowerToDBFS(bandEnergy0 * invFrames),
            lowMid: bandPowerToDBFS(bandEnergy1 * invFrames),
            mid: bandPowerToDBFS(bandEnergy2 * invFrames),
            highMid: bandPowerToDBFS(bandEnergy3 * invFrames),
            treble: bandPowerToDBFS(bandEnergy4 * invFrames)
        )

        return AudioMatchProfile(
            sampleRate: sampleRate,
            channelCount: channels,
            frameCount: frameCount,
            clipClass: clipClass,
            integratedLUFS: integratedLUFS,
            speechLUFS: speechAnalysis.lufs,
            noiseFloorLUFS: noiseFloorLUFS,
            speechFraction: speechAnalysis.fraction,
            rumbleRatio: rumbleRatio,
            bandLevelsDB: bandLevelsDB,
            truePeakDBTP: truePeakDBTP
        )
    }

    // MARK: - Private DSP helpers

    private struct ChannelContribution {
        let total: Double
        let kWeighted: Double
        let rumble: Double
        let voice: Double
        let bass: Double
        let lowMid: Double
        let mid: Double
        let highMid: Double
        let treble: Double
    }

    private struct ChannelAnalyzer {
        let weight: Double
        var kShelf: AudioBiquad
        var kHighPass: AudioBiquad
        var rumbleLP1: AudioBiquad
        var rumbleLP2: AudioBiquad
        var voiceHP1: AudioBiquad
        var voiceHP2: AudioBiquad
        var voiceLP1: AudioBiquad
        var voiceLP2: AudioBiquad
        var bassLP: AudioBiquad
        var lowMidHP: AudioBiquad
        var lowMidLP: AudioBiquad
        var midHP: AudioBiquad
        var midLP: AudioBiquad
        var highMidHP: AudioBiquad
        var highMidLP: AudioBiquad
        var trebleHP: AudioBiquad

        init(sampleRate: Double, weight: Double) {
            self.weight = weight
            let q = AudioMatchProfile.butterworthQ
            let cuts = AudioMatchProfile.bandCrossoverHz
            kShelf = AudioLoudnessMeter.bs1770Shelf(sampleRate: sampleRate)
            kHighPass = AudioLoudnessMeter.bs1770HighPass(sampleRate: sampleRate)
            rumbleLP1 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.rumbleCutoffHz, sampleRate: sampleRate, q: q)
            rumbleLP2 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.rumbleCutoffHz, sampleRate: sampleRate, q: q)
            voiceHP1 = AudioBiquad(.highPass, frequency: AudioMatchProfile.voiceLowCutoffHz, sampleRate: sampleRate, q: q)
            voiceHP2 = AudioBiquad(.highPass, frequency: AudioMatchProfile.voiceLowCutoffHz, sampleRate: sampleRate, q: q)
            voiceLP1 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.voiceHighCutoffHz, sampleRate: sampleRate, q: q)
            voiceLP2 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.voiceHighCutoffHz, sampleRate: sampleRate, q: q)
            bassLP = AudioBiquad(.lowPass, frequency: cuts[0], sampleRate: sampleRate, q: q)
            lowMidHP = AudioBiquad(.highPass, frequency: cuts[0], sampleRate: sampleRate, q: q)
            lowMidLP = AudioBiquad(.lowPass, frequency: cuts[1], sampleRate: sampleRate, q: q)
            midHP = AudioBiquad(.highPass, frequency: cuts[1], sampleRate: sampleRate, q: q)
            midLP = AudioBiquad(.lowPass, frequency: cuts[2], sampleRate: sampleRate, q: q)
            highMidHP = AudioBiquad(.highPass, frequency: cuts[2], sampleRate: sampleRate, q: q)
            highMidLP = AudioBiquad(.lowPass, frequency: cuts[3], sampleRate: sampleRate, q: q)
            trebleHP = AudioBiquad(.highPass, frequency: cuts[3], sampleRate: sampleRate, q: q)
        }

        mutating func process(_ sample: Double) -> ChannelContribution {
            guard weight > 0 else {
                return ChannelContribution(
                    total: 0, kWeighted: 0, rumble: 0, voice: 0,
                    bass: 0, lowMid: 0, mid: 0, highMid: 0, treble: 0
                )
            }
            let kSample = kHighPass.next(kShelf.next(sample))
            let rSample = rumbleLP2.next(rumbleLP1.next(sample))
            let vSample = voiceLP2.next(voiceLP1.next(voiceHP2.next(voiceHP1.next(sample))))
            let b0 = bassLP.next(sample)
            let b1 = lowMidLP.next(lowMidHP.next(sample))
            let b2 = midLP.next(midHP.next(sample))
            let b3 = highMidLP.next(highMidHP.next(sample))
            let b4 = trebleHP.next(sample)

            return ChannelContribution(
                total: weight * sample * sample,
                kWeighted: weight * kSample * kSample,
                rumble: weight * rSample * rSample,
                voice: weight * vSample * vSample,
                bass: weight * b0 * b0,
                lowMid: weight * b1 * b1,
                mid: weight * b2 * b2,
                highMid: weight * b3 * b3,
                treble: weight * b4 * b4
            )
        }
    }

    private struct SpeechAnalysis {
        let fraction: Double
        let lufs: Double?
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
        envelopeRateHz: Double
    ) -> SpeechAnalysis {
        let microCount = microVoicePower.count
        let binCount = microCount / Self.microFramesPerBin
        guard binCount > 0, microCount >= Self.minimumModulationMicroFrames else {
            return SpeechAnalysis(fraction: 0, lufs: nil)
        }

        let windowLength = min(Self.modulationContextMicroFrames, microCount)
        let df = envelopeRateHz / Double(windowLength)
        let minBin = max(1, Int(ceil(Self.syllableMinHz / df)))
        let maxBin = min(windowLength / 2 - 1, Int(floor(Self.syllableMaxHz / df)))
        guard minBin <= maxBin else {
            return SpeechAnalysis(fraction: 0, lufs: nil)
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
            }
        }

        let fraction = Double(speechBinKEnergies.count) / Double(binCount)
        let speechLUFS = gatedLoudness(speechBinKEnergies)
        return SpeechAnalysis(fraction: fraction, lufs: speechLUFS)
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
