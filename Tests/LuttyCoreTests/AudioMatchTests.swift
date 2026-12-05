import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioMatchTests {
    // MARK: - Deterministic PCM fixtures

    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func nextUniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53) * 2.0 - 1.0
        }
    }

    private static func makeSine(
        frequency: Double,
        amplitude: Double,
        seconds: Double,
        sampleRate: Double = 48_000,
        channels: Int = 1
    ) -> [Float] {
        let frames = Int((seconds * sampleRate).rounded())
        var pcm = [Float](repeating: 0, count: frames * channels)
        let phaseStep = 2.0 * .pi * frequency / sampleRate
        for frame in 0..<frames {
            let value = Float(amplitude * sin(phaseStep * Double(frame)))
            for channel in 0..<channels {
                pcm[frame * channels + channel] = value
            }
        }
        return pcm
    }

    /// Deterministic Paul Kellet pink noise, warmed up before capture so its envelope is stationary.
    private static func makePinkNoise(
        seconds: Double,
        sampleRate: Double = 48_000,
        seed: UInt64 = 0x5EED_CAFE
    ) -> [Float] {
        let frames = Int((seconds * sampleRate).rounded())
        let warmup = 2_048
        var rng = DeterministicRNG(seed: seed)
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
        var output = [Float](repeating: 0, count: frames)
        for index in 0..<(warmup + frames) {
            let white = rng.nextUniform()
            b0 = 0.99886 * b0 + white * 0.0555179
            b1 = 0.99332 * b1 + white * 0.0750759
            b2 = 0.96900 * b2 + white * 0.1538520
            b3 = 0.86650 * b3 + white * 0.3104856
            b4 = 0.55000 * b4 + white * 0.5329522
            b5 = -0.7616 * b5 - white * 0.0168980
            let pink = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362) * 0.11
            b6 = white * 0.115926
            if index >= warmup {
                output[index - warmup] = Float(pink)
            }
        }
        return output
    }

    private static func modulateSyllables(
        _ mono: [Float],
        rateHz: Double = 4.0,
        sampleRate: Double = 48_000,
        floorGain: Double = 0.05
    ) -> [Float] {
        var result = [Float](repeating: 0, count: mono.count)
        let omega = 2.0 * .pi * rateHz / sampleRate
        for index in mono.indices {
            let envelope = floorGain + (1.0 - floorGain) * 0.5 * (1.0 - cos(omega * Double(index)))
            result[index] = Float(Double(mono[index]) * envelope)
        }
        return result
    }

    private static func measureReferenceLUFS(_ pcm: [Float], sampleRate: Double = 48_000, channels: Int = 1) -> Double? {
        var meter = AudioLoudnessMeter(rate: sampleRate, channels: channels)
        pcm.withUnsafeBufferPointer { buffer in
            meter.append(buffer.baseAddress, frames: pcm.count / max(1, channels), channels: channels)
        }
        return meter.integratedLUFS
    }

    private static func scaleToLUFS(
        _ pcm: [Float],
        targetLUFS: Double,
        sampleRate: Double = 48_000,
        channels: Int = 1
    ) -> [Float] {
        guard let current = measureReferenceLUFS(pcm, sampleRate: sampleRate, channels: channels) else {
            return pcm
        }
        let gain = Float(pow(10.0, (targetLUFS - current) / 20.0))
        return pcm.map { $0 * gain }
    }

    private static func applyAdjustment(_ adjustment: AudioMatchAdjustment, to base: AudioEdits = AudioEdits()) -> AudioEdits {
        var edits = base
        edits.normalizeLoudness = false
        edits.gainDB = adjustment.gainDB
        edits.noiseReduction = adjustment.noiseReduction
        for band in AudioEdits.EQBand.allCases {
            edits.setEQGain(adjustment.eqDeltasDB[band], for: band, channel: .both)
        }
        return edits
    }

    // MARK: - Profile tests

    @Test func profileMeasuresKnownLoudnessAndTruePeakWithinTolerance() throws {
        let targetLUFS = -18.0
        // For a 997 Hz mono sine, BS.1770 K-weighting yields L ≈ 20*log10(A) − 3.0103 LUFS.
        let amplitude = pow(10.0, (targetLUFS + 3.0103) / 20.0)
        let mono = Self.makeSine(frequency: 997.0, amplitude: amplitude, seconds: 1.0, sampleRate: 48_000, channels: 1)

        let profile = AudioMatchProfile.measure(interleaved: mono, sampleRate: 48_000, channels: 1)
        #expect(profile.clipClass == .ambience)
        #expect(profile.frameCount == 48_000)
        #expect(abs(profile.durationSeconds - 1.0) < 1e-6)
        #expect(profile.speechFraction == 0)
        #expect(profile.speechLUFS == nil)
        #expect(profile.rumbleRatio < 0.01)

        let integrated = try #require(profile.integratedLUFS)
        #expect(abs(integrated - targetLUFS) < 0.5)

        let truePeak = try #require(profile.truePeakDBTP)
        let expectedPeak = AudioTruePeak.measureDBTP(interleaved: mono, channels: 1)
        #expect(abs(truePeak - expectedPeak) < 1e-9)

        let floor = try #require(profile.noiseFloorLUFS)
        #expect(abs(floor - integrated) < 0.5)
    }

    @Test func profileClassifiesSteadyPinkNoiseSyllableModulatedSpeechAndSilence() throws {
        let steadyRaw = Self.makePinkNoise(seconds: 1.0, seed: 101)
        let steady = Self.scaleToLUFS(steadyRaw, targetLUFS: -20.0)
        let ambienceProfile = AudioMatchProfile.measure(interleaved: steady, sampleRate: 48_000, channels: 1)
        #expect(ambienceProfile.clipClass == .ambience)
        #expect(ambienceProfile.speechFraction < AudioMatchProfile.speechClassificationThreshold)
        let ambienceLUFS = try #require(ambienceProfile.integratedLUFS)
        #expect(abs(ambienceLUFS - (-20.0)) < 0.5)

        let speechRaw = Self.modulateSyllables(Self.makePinkNoise(seconds: 1.0, seed: 202), rateHz: 4.0)
        let speech = Self.scaleToLUFS(speechRaw, targetLUFS: -16.0)
        let speechProfile = AudioMatchProfile.measure(interleaved: speech, sampleRate: 48_000, channels: 1)
        #expect(speechProfile.clipClass == .speech)
        #expect(speechProfile.speechFraction >= AudioMatchProfile.speechClassificationThreshold)
        let speechIntegrated = try #require(speechProfile.integratedLUFS)
        #expect(abs(speechIntegrated - (-16.0)) < 0.5)
        let speechGated = try #require(speechProfile.speechLUFS)
        #expect(abs(speechGated - speechIntegrated) < 2.0)

        let silence = [Float](repeating: 0, count: 48_000)
        let silentProfile = AudioMatchProfile.measure(interleaved: silence, sampleRate: 48_000, channels: 1)
        #expect(silentProfile.clipClass == .silent)
        #expect(silentProfile.isSilent)
        #expect(silentProfile.integratedLUFS == nil)
        #expect(silentProfile.speechLUFS == nil)
        #expect(silentProfile.noiseFloorLUFS == nil)
        #expect(silentProfile.bandLevelsDB == nil)
        #expect(silentProfile.truePeakDBTP == nil)
        #expect(silentProfile.speechFraction == 0)
        #expect(silentProfile.rumbleRatio == 0)
    }

    @Test func profileSeparatesSpeechGatedLoudnessAndShortWindowNoiseFloor() throws {
        // 2 seconds total: continuous -24 LUFS pink bed with -16 LUFS syllable-modulated speech in the first second.
        let bed = Self.scaleToLUFS(Self.makePinkNoise(seconds: 2.0, seed: 303), targetLUFS: -24.0)
        let firstSecondSpeech = Self.scaleToLUFS(
            Self.modulateSyllables(Self.makePinkNoise(seconds: 1.0, seed: 404), rateHz: 4.0),
            targetLUFS: -16.0
        )
        var mixed = bed
        for i in 0..<firstSecondSpeech.count {
            mixed[i] += firstSecondSpeech[i]
        }

        let profile = AudioMatchProfile.measure(interleaved: mixed, sampleRate: 48_000, channels: 1)
        #expect(profile.clipClass == .speech)
        #expect(profile.speechFraction >= AudioMatchProfile.speechClassificationThreshold)
        #expect(profile.speechFraction < 0.9)

        let integrated = try #require(profile.integratedLUFS)
        let speechLUFS = try #require(profile.speechLUFS)
        let floorLUFS = try #require(profile.noiseFloorLUFS)

        #expect(speechLUFS > integrated + 0.5)
        #expect(abs(floorLUFS - (-24.0)) < 1.5)
        #expect(speechLUFS > floorLUFS + 5.0)
    }

    @Test func profileMeasuresRumbleRatioAndFiveEQBands() throws {
        let rumble = Self.makeSine(frequency: 60.0, amplitude: 0.2, seconds: 0.5)
        let rumbleProfile = AudioMatchProfile.measure(interleaved: rumble, sampleRate: 48_000, channels: 1)
        #expect(rumbleProfile.rumbleRatio > 0.8)

        let midTone = Self.makeSine(frequency: 1_000.0, amplitude: 0.2, seconds: 0.5)
        let midProfile = AudioMatchProfile.measure(interleaved: midTone, sampleRate: 48_000, channels: 1)
        #expect(midProfile.rumbleRatio < 0.01)

        // Pulsed 60 Hz rumble must not classify as speech despite syllable-rate envelope modulation.
        let pulsedRumble = Self.modulateSyllables(Self.makeSine(frequency: 60.0, amplitude: 0.25, seconds: 1.0), rateHz: 4.0)
        let pulsedRumbleProfile = AudioMatchProfile.measure(interleaved: pulsedRumble, sampleRate: 48_000, channels: 1)
        #expect(pulsedRumbleProfile.clipClass == .ambience)
        #expect(pulsedRumbleProfile.rumbleRatio > 0.8)

        for targetBand in AudioEdits.EQBand.allCases {
            let tone = Self.makeSine(frequency: targetBand.frequencyHz, amplitude: 0.2, seconds: 0.5)
            let profile = AudioMatchProfile.measure(interleaved: tone, sampleRate: 48_000, channels: 1)
            let bands = try #require(profile.bandLevelsDB)
            for otherBand in AudioEdits.EQBand.allCases where otherBand != targetBand {
                #expect(
                    bands[targetBand] > bands[otherBand] + 2.5,
                    "Expected \(targetBand) (\(bands[targetBand])) to dominate \(otherBand) (\(bands[otherBand]))"
                )
            }
        }
    }

    @Test func profileAvoidsStereoPhaseCancellationAndRespectsChannelWeights() throws {
        let mono = Self.scaleToLUFS(
            Self.modulateSyllables(Self.makePinkNoise(seconds: 1.0, seed: 505), rateHz: 4.0),
            targetLUFS: -18.0
        )
        var stereoInPhase = [Float](repeating: 0, count: mono.count * 2)
        var stereoOutOfPhase = [Float](repeating: 0, count: mono.count * 2)
        for i in mono.indices {
            stereoInPhase[2 * i] = mono[i]
            stereoInPhase[2 * i + 1] = mono[i]
            stereoOutOfPhase[2 * i] = mono[i]
            stereoOutOfPhase[2 * i + 1] = -mono[i]
        }

        let monoProfile = AudioMatchProfile.measure(interleaved: mono, sampleRate: 48_000, channels: 1)
        let inPhase = AudioMatchProfile.measure(interleaved: stereoInPhase, sampleRate: 48_000, channels: 2)
        let outOfPhase = AudioMatchProfile.measure(interleaved: stereoOutOfPhase, sampleRate: 48_000, channels: 2)

        let monoIntegrated = try #require(monoProfile.integratedLUFS)
        let monoPeak = try #require(monoProfile.truePeakDBTP)
        let inIntegrated = try #require(inPhase.integratedLUFS)
        let outIntegrated = try #require(outOfPhase.integratedLUFS)
        let inSpeech = try #require(inPhase.speechLUFS)
        let outSpeech = try #require(outOfPhase.speechLUFS)
        let inFloor = try #require(inPhase.noiseFloorLUFS)
        let outFloor = try #require(outOfPhase.noiseFloorLUFS)
        let inPeak = try #require(inPhase.truePeakDBTP)
        let outPeak = try #require(outOfPhase.truePeakDBTP)

        #expect(inPhase.clipClass == .speech)
        #expect(outOfPhase.clipClass == inPhase.clipClass)
        #expect(abs(outIntegrated - inIntegrated) < 1e-6)
        #expect(abs(outSpeech - inSpeech) < 1e-6)
        #expect(abs(outFloor - inFloor) < 1e-6)
        #expect(abs(outOfPhase.speechFraction - inPhase.speechFraction) < 1e-6)
        #expect(abs(outOfPhase.rumbleRatio - inPhase.rumbleRatio) < 1e-6)
        #expect(abs(outPeak - inPeak) < 1e-6)

        let inBands = try #require(inPhase.bandLevelsDB)
        let outBands = try #require(outOfPhase.bandLevelsDB)
        for band in AudioEdits.EQBand.allCases {
            #expect(abs(outBands[band] - inBands[band]) < 1e-6)
        }

        // BS.1770 dual-mono stereo sums both unity-weighted channels (+3.0103 LU over mono).
        #expect(abs((inIntegrated - monoIntegrated) - 3.0103) < 0.05)
        #expect(abs(inPeak - monoPeak) < 1e-6)

        // 5.1 default weights exclude LFE (channel index 3, weight 0.0).
        let frames = 24_000
        let channels = 6
        var surroundWithLFE = [Float](repeating: 0, count: frames * channels)
        var surroundSilentLFE = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let tone = Float(0.1 * sin(2.0 * .pi * 1_000.0 * Double(frame) / 48_000.0))
            let lfe = Float(0.8 * sin(2.0 * .pi * 60.0 * Double(frame) / 48_000.0))
            let base = frame * channels
            for ch in 0..<3 {
                surroundWithLFE[base + ch] = tone
                surroundSilentLFE[base + ch] = tone
            }
            surroundWithLFE[base + 3] = lfe
        }

        let defaultWeighted = AudioMatchProfile.measure(interleaved: surroundWithLFE, sampleRate: 48_000, channels: 6)
        let noLFE = AudioMatchProfile.measure(interleaved: surroundSilentLFE, sampleRate: 48_000, channels: 6)
        let defaultWeightedLUFS = try #require(defaultWeighted.integratedLUFS)
        let noLFELUFS = try #require(noLFE.integratedLUFS)
        #expect(defaultWeighted.rumbleRatio < 0.01)
        #expect(abs(defaultWeightedLUFS - noLFELUFS) < 1e-6)

        let equalWeighted = AudioMatchProfile.measure(
            interleaved: surroundWithLFE,
            sampleRate: 48_000,
            channels: 6,
            channelWeights: [1, 1, 1, 1, 1, 1]
        )
        #expect(equalWeighted.rumbleRatio > 0.7)
    }

    @Test func profileHandlesEmptyInvalidTruncatedAndNonFiniteInputSafely() {
        let empty = AudioMatchProfile.measure(interleaved: [], sampleRate: 48_000, channels: 2)
        #expect(empty.isSilent && empty.frameCount == 0 && empty.integratedLUFS == nil)

        let zeroChannels = AudioMatchProfile.measure(interleaved: [0.5, 0.5], sampleRate: 48_000, channels: 0)
        #expect(zeroChannels.isSilent && zeroChannels.channelCount == 0 && zeroChannels.frameCount == 0)

        let badRate = AudioMatchProfile.measure(interleaved: [0.5, 0.5], sampleRate: -48_000, channels: 1)
        #expect(badRate.isSilent && badRate.sampleRate == 0 && badRate.frameCount == 0)

        let nanRate = AudioMatchProfile.measure(interleaved: [0.5, 0.5], sampleRate: .nan, channels: 1)
        #expect(nanRate.isSilent && nanRate.sampleRate == 0)

        let partialOnly = AudioMatchProfile.measure(interleaved: [0.5], sampleRate: 48_000, channels: 2)
        #expect(partialOnly.isSilent && partialOnly.frameCount == 0)

        let nonFinite = AudioMatchProfile.measure(
            interleaved: [.nan, .infinity, -.infinity, .nan],
            sampleRate: 48_000,
            channels: 2
        )
        #expect(nonFinite.isSilent)
        #expect(nonFinite.integratedLUFS == nil)
        #expect(nonFinite.truePeakDBTP == nil)
        #expect(nonFinite.bandLevelsDB == nil)

        // Sub-gate ultra-quiet audio (-85 dBFS) classifies as silent.
        let subGate = Self.makeSine(frequency: 1_000.0, amplitude: pow(10.0, -85.0 / 20.0), seconds: 0.5)
        let subGateProfile = AudioMatchProfile.measure(interleaved: subGate, sampleRate: 48_000, channels: 1)
        #expect(subGateProfile.isSilent)
        #expect(subGateProfile.integratedLUFS == nil)

        // Trailing partial frame is ignored cleanly without crashing.
        var oddStereo = Self.makeSine(frequency: 997.0, amplitude: 0.2, seconds: 0.2, channels: 2)
        oddStereo.append(0.99)
        let oddProfile = AudioMatchProfile.measure(interleaved: oddStereo, sampleRate: 48_000, channels: 2)
        #expect(oddProfile.frameCount == (oddStereo.count - 1) / 2)
        #expect(oddProfile.integratedLUFS != nil)
    }

    // MARK: - Solver tests

    @Test func solverOffLevelsAndToneModesBehaveDistinctly() {
        let profiles = [
            AudioMatchProfile(
                clipClass: .speech,
                integratedLUFS: -22,
                speechLUFS: -20,
                noiseFloorLUFS: -46,
                speechFraction: 0.7,
                rumbleRatio: 0.55,
                bandLevelsDB: AudioMatchBandValues(bass: -14, lowMid: -20, mid: -20, highMid: -20, treble: -20)
            ),
            AudioMatchProfile(
                clipClass: .speech,
                integratedLUFS: -16,
                speechLUFS: -16,
                noiseFloorLUFS: -46,
                speechFraction: 0.8,
                rumbleRatio: 0.05,
                bandLevelsDB: AudioMatchBandValues(bass: -18, lowMid: -18, mid: -18, highMid: -18, treble: -18)
            ),
        ]

        let off = AudioMatch.solve(profiles, options: .init(mode: .off))
        #expect(off.count == 2)
        #expect(off.allSatisfy { $0.isNeutral })
        #expect(off[0].clipClass == .speech && off[1].clipClass == .speech)

        let levels = AudioMatch.solve(profiles, options: .init(mode: .levels))
        #expect(abs(levels[0].gainDB - 4.0) < 1e-6)
        #expect(abs(levels[1].gainDB - 0.0) < 1e-6)
        #expect(levels.allSatisfy { $0.highPassHz == nil && $0.noiseReduction == 0 && $0.eqDeltasDB.isNeutral })

        let tone = AudioMatch.solve(profiles, options: .init(mode: .tone))
        #expect(tone.allSatisfy { $0.highPassHz == AudioMatch.defaultHighPassHz })
        #expect(tone.allSatisfy { $0.noiseReduction > 0 && $0.noiseReduction <= AudioMatch.maxSharedNoiseReduction })
        #expect(!tone[0].eqDeltasDB.isNeutral)
    }

    @Test func solverHitsSpeechAndAmbienceTargetsWithinGainBounds() {
        let profiles = [
            AudioMatchProfile(clipClass: .speech, integratedLUFS: -22, speechLUFS: -20, noiseFloorLUFS: -60),
            AudioMatchProfile(clipClass: .speech, integratedLUFS: -36, speechLUFS: -36, noiseFloorLUFS: -70),
            AudioMatchProfile(clipClass: .speech, integratedLUFS: 5, speechLUFS: 5, noiseFloorLUFS: -45),
            AudioMatchProfile(clipClass: .ambience, integratedLUFS: -30, noiseFloorLUFS: -31),
        ]

        let result = AudioMatch.solve(
            profiles,
            options: .init(mode: .levels, speechTargetLUFS: -16, ambienceOffsetDB: 9, maxBoostDB: 12)
        )
        #expect(abs(result[0].gainDB - 4.0) < 1e-6)   // -20 -> -16
        #expect(abs(result[1].gainDB - 12.0) < 1e-6)  // +20 clamped to +12
        #expect(abs(result[2].gainDB - (-18.0)) < 1e-6) // -21 clamped to -18
        #expect(abs(result[3].gainDB - 5.0) < 1e-6)   // -30 -> -25 (-16 - 9)

        // Renderer compatibility caps even out-of-range maxBoostDB options to AudioEdits.gainRange.
        let overRange = AudioMatch.solve(profiles, options: .init(mode: .levels, maxBoostDB: 18))
        #expect(overRange[1].gainDB == AudioEdits.gainRange.upperBound)
        #expect(overRange.allSatisfy { $0.isRendererCompatible })
    }

    @Test func solverFloorRuleLowersGainAndRaisesDenoiseOnlyForNoisyClips() {
        let cleanA = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, noiseFloorLUFS: -54)
        let cleanB = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, noiseFloorLUFS: -54)
        // Quiet noisy clip wants +10 dB boost, which would lift its floor to -34 LUFS (17 dB over -54 + 3 = -51 limit).
        let noisy = AudioMatchProfile(clipClass: .speech, integratedLUFS: -26, speechLUFS: -26, noiseFloorLUFS: -44)
        // Steady ambience sits at -25 LUFS; it must not be crushed against the speech clips' -54 LUFS pause floor.
        let ambience = AudioMatchProfile(clipClass: .ambience, integratedLUFS: -28, noiseFloorLUFS: -29)

        let levels = AudioMatch.solve([cleanA, cleanB, noisy, ambience], options: .init(mode: .levels))
        #expect(abs(levels[0].gainDB) < 1e-6)
        #expect(abs(levels[1].gainDB) < 1e-6)
        #expect(levels[2].gainDB < 10.0)
        #expect(levels[2].gainDB >= 0.0)
        #expect(abs(levels[3].gainDB - 3.0) < 1e-6) // -28 -> -25 untouched by speech pause floor

        let tone = AudioMatch.solve([cleanA, cleanB, noisy, ambience], options: .init(mode: .tone))
        #expect(tone[0].noiseReduction == 0)
        #expect(tone[1].noiseReduction == 0)
        #expect(tone[2].noiseReduction > tone[0].noiseReduction)
        #expect(tone[2].noiseReduction <= AudioMatch.maxTotalNoiseReduction)
        #expect(tone[2].gainDB < 10.0)
        #expect(tone[3].noiseReduction == 0)

        // Pure ambience set receives zero shared noise reduction.
        let pureAmbience = AudioMatch.solve([ambience, ambience], options: .init(mode: .tone))
        #expect(pureAmbience.allSatisfy { $0.noiseReduction == 0 })
    }

    @Test func solverEnablesSharedHighPassAtExactOneThirdPrevalence() {
        let clean = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, rumbleRatio: 0.05)
        let rumbling = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, rumbleRatio: 0.50)
        let silent = AudioMatchProfile.silent

        // 1 of 4 audible (25%) -> off.
        let quarter = AudioMatch.solve([rumbling, clean, clean, clean], options: .init(mode: .tone))
        #expect(quarter.allSatisfy { $0.highPassHz == nil })

        // 1 of 3 audible (33.3%) -> on for all audible clips.
        let oneThird = AudioMatch.solve([rumbling, clean, clean], options: .init(mode: .tone))
        #expect(oneThird.allSatisfy { $0.highPassHz == AudioMatch.defaultHighPassHz })

        // Silent clips do not count toward the denominator and stay neutral.
        let withSilence = AudioMatch.solve([rumbling, clean, clean, silent, silent], options: .init(mode: .tone))
        #expect(withSilence[0].highPassHz == AudioMatch.defaultHighPassHz)
        #expect(withSilence[1].highPassHz == AudioMatch.defaultHighPassHz)
        #expect(withSilence[2].highPassHz == AudioMatch.defaultHighPassHz)
        #expect(withSilence[3].isNeutral && withSilence[3].highPassHz == nil)
        #expect(withSilence[4].isNeutral && withSilence[4].highPassHz == nil)
    }

    @Test func solverAppliesBoundedGainInvariantEQAndSupportsReferenceClip() {
        let flat = AudioMatchBandValues(bass: -18, lowMid: -18, mid: -18, highMid: -18, treble: -18)
        let quieterIdenticalTone = AudioMatchBandValues(bass: -28, lowMid: -28, mid: -28, highMid: -28, treble: -28)
        let muddy = AudioMatchBandValues(bass: -8, lowMid: -18, mid: -18, highMid: -18, treble: -18)

        let clipA = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, noiseFloorLUFS: -54, bandLevelsDB: flat)
        let clipB = AudioMatchProfile(clipClass: .speech, integratedLUFS: -26, speechLUFS: -26, noiseFloorLUFS: -64, bandLevelsDB: quieterIdenticalTone)
        let clipC = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, noiseFloorLUFS: -54, bandLevelsDB: muddy)

        // Identical tone at different levels needs zero EQ moves; extreme muddy bass is cut and clamped to -4 dB.
        let solved = AudioMatch.solve([clipA, clipB, clipC], options: .init(mode: .tone))
        #expect(solved[0].eqDeltasDB.isNeutral)
        #expect(solved[1].eqDeltasDB.isNeutral)
        #expect(abs(solved[2].eqDeltasDB.bass - (-4.0)) < 1e-6)
        for band in AudioEdits.EQBand.allCases {
            #expect(abs(solved[2].eqDeltasDB[band]) <= AudioMatch.defaultMaxEQDeltaDB + 1e-9)
        }

        // Choosing a speech reference clip anchors level, floor and tone to that clip.
        let refSpeech = AudioMatchProfile(
            clipClass: .speech,
            integratedLUFS: -20,
            speechLUFS: -20,
            noiseFloorLUFS: -54,
            bandLevelsDB: AudioMatchBandValues(bass: -16, lowMid: -18, mid: -20, highMid: -20, treble: -22)
        )
        let otherSpeech = AudioMatchProfile(
            clipClass: .speech,
            integratedLUFS: -16,
            speechLUFS: -16,
            noiseFloorLUFS: -50,
            bandLevelsDB: flat
        )
        let otherAmbience = AudioMatchProfile(clipClass: .ambience, integratedLUFS: -25, noiseFloorLUFS: -26, bandLevelsDB: flat)

        let anchored = AudioMatch.solve(
            [refSpeech, otherSpeech, otherAmbience],
            options: .init(mode: .tone, referenceIndex: 0, ambienceOffsetDB: 9)
        )
        #expect(abs(anchored[0].gainDB) < 1e-6)
        #expect(anchored[0].eqDeltasDB.isNeutral)
        #expect(abs(anchored[1].gainDB - (-4.0)) < 1e-6)   // -16 -> -20
        #expect(abs(anchored[2].gainDB - (-4.0)) < 1e-6)   // -25 -> -29 (-20 - 9)
        #expect(anchored[1].eqDeltasDB.bass > 0)
        #expect(anchored[1].eqDeltasDB.treble < 0)

        // Choosing an ambience reference anchors ambience level and places speech +ambienceOffsetDB above it.
        let ambienceAnchored = AudioMatch.solve(
            [refSpeech, otherAmbience],
            options: .init(mode: .levels, referenceIndex: 1, ambienceOffsetDB: 9)
        )
        #expect(abs(ambienceAnchored[1].gainDB) < 1e-6)
        #expect(abs(ambienceAnchored[0].gainDB - 4.0) < 1e-6) // -20 -> -16 (-25 + 9)

        // Out-of-bounds or silent reference safely falls back to set median.
        let fallback = AudioMatch.solve(
            [clipA, .silent],
            options: .init(mode: .levels, referenceIndex: 1, speechTargetLUFS: -18)
        )
        #expect(abs(fallback[0].gainDB - (-2.0)) < 1e-6)
        #expect(fallback[1].isNeutral)
    }

    @Test func solverIsDeterministicPermutationInvariantCodableAndRendererCompatible() throws {
        let p0 = AudioMatchProfile(
            clipClass: .speech,
            integratedLUFS: -22,
            speechLUFS: -20,
            noiseFloorLUFS: -48,
            speechFraction: 0.7,
            rumbleRatio: 0.45,
            bandLevelsDB: AudioMatchBandValues(bass: -15, lowMid: -20, mid: -22, highMid: -21, treble: -24),
            truePeakDBTP: -6
        )
        let p1 = AudioMatchProfile(
            clipClass: .ambience,
            integratedLUFS: -30,
            noiseFloorLUFS: -31,
            speechFraction: 0.0,
            rumbleRatio: 0.1,
            bandLevelsDB: AudioMatchBandValues(bass: -28, lowMid: -28, mid: -28, highMid: -28, treble: -28),
            truePeakDBTP: -14
        )
        let p2 = AudioMatchProfile.silent

        let run1 = AudioMatch.solve([p0, p1, p2], options: .init(mode: .tone))
        let run2 = AudioMatch.solve([p0, p1, p2], options: .init(mode: .tone))
        #expect(run1 == run2)

        let permuted = AudioMatch.solve([p2, p1, p0], options: .init(mode: .tone))
        #expect(permuted[0] == run1[2])
        #expect(permuted[1] == run1[1])
        #expect(permuted[2] == run1[0])

        for adjustment in run1 {
            #expect(adjustment.isRendererCompatible)
            let edits = Self.applyAdjustment(adjustment)
            #expect(edits.isValid)
        }

        // Empty and all-silent sets stay neutral.
        #expect(AudioMatch.solve([]).isEmpty)
        let allSilent = AudioMatch.solve([.silent, .silent], options: .init(mode: .tone))
        #expect(allSilent.allSatisfy { $0.isNeutral && $0.clipClass == .silent })

        // Codable round-trip for profile, options, and adjustments.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decodedProfiles = try decoder.decode([AudioMatchProfile].self, from: try encoder.encode([p0, p1, p2]))
        #expect(decodedProfiles == [p0, p1, p2])
        let options = AudioMatch.Options(mode: .tone, referenceIndex: 0, speechTargetLUFS: -18, ambienceOffsetDB: 6, maxBoostDB: 9)
        #expect(try decoder.decode(AudioMatch.Options.self, from: try encoder.encode(options)) == options)
        let decodedAdjustments = try decoder.decode([AudioMatchAdjustment].self, from: try encoder.encode(run1))
        #expect(decodedAdjustments == run1)
    }

    @Test func endToEndProfileAndSolveFromGeneratedPCMProducesValidAdjustments() {
        let speechPCM = Self.scaleToLUFS(
            Self.modulateSyllables(Self.makePinkNoise(seconds: 1.0, seed: 601), rateHz: 4.0),
            targetLUFS: -22.0
        )
        let rumblingBed = Self.makeSine(frequency: 60.0, amplitude: 0.25, seconds: 1.0)
        let quietAmbienceBase = Self.scaleToLUFS(Self.makePinkNoise(seconds: 1.0, seed: 602), targetLUFS: -31.0)
        let rumblingAmbience = zip(quietAmbienceBase, rumblingBed).map { $0 + $1 }
        let silencePCM = [Float](repeating: 0, count: 24_000)

        let profiles = [
            AudioMatchProfile.measure(interleaved: speechPCM, sampleRate: 48_000, channels: 1),
            AudioMatchProfile.measure(interleaved: rumblingAmbience, sampleRate: 48_000, channels: 1),
            AudioMatchProfile.measure(interleaved: silencePCM, sampleRate: 48_000, channels: 1),
        ]

        #expect(profiles[0].clipClass == .speech)
        #expect(profiles[1].clipClass == .ambience)
        #expect(profiles[2].clipClass == .silent)

        let adjustments = AudioMatch.solve(profiles, options: .init(mode: .tone))
        #expect(adjustments.count == 3)
        #expect(adjustments[0].gainDB > 2.0)
        #expect(adjustments[0].highPassHz == AudioMatch.defaultHighPassHz)
        #expect(adjustments[1].highPassHz == AudioMatch.defaultHighPassHz)
        #expect(adjustments[2].isNeutral)
        #expect(adjustments.allSatisfy { $0.isRendererCompatible })
        for adjustment in adjustments {
            #expect(Self.applyAdjustment(adjustment).isValid)
        }
    }
}
