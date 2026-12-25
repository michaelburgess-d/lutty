import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioMatchTests {
    // MARK: - Generated sound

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

    /// Paul Kellet pink noise, warmed up before capture so its envelope is stationary.
    private static func makePinkNoise(
        seconds: Double,
        sampleRate: Double = 48_000,
        seed: UInt64 = 0x5EED_CAFE
    ) -> [Float] {
        let frames = Int((seconds * sampleRate).rounded())
        let warmup = 2_048
        var rng = TestNoise(seed: seed)
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
        var output = [Float](repeating: 0, count: frames)
        for index in 0..<(warmup + frames) {
            let white = rng.next()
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

    private static func scaleToLUFS(
        _ pcm: [Float],
        targetLUFS: Double,
        sampleRate: Double = 48_000,
        channels: Int = 1
    ) -> [Float] {
        guard let current = integratedLUFS(pcm, channels: channels, rate: sampleRate) else {
            return pcm
        }
        let gain = Float(pow(10.0, (targetLUFS - current) / 20.0))
        return pcm.map { $0 * gain }
    }

    // MARK: - Profiles

    @Test func soundsAreClassifiedAndMeasured() throws {
        func profile(_ mono: [Float]) -> AudioMatchProfile {
            AudioMatchProfile.measure(interleaved: mono, sampleRate: 48_000, channels: 1)
        }
        // A 997 Hz mono sine reads 20·log10(A) − 3.01 LUFS.
        let tone = Self.makeSine(frequency: 997, amplitude: pow(10, (-18 + 3.0103) / 20), seconds: 1)
        let steady = Self.scaleToLUFS(Self.makePinkNoise(seconds: 1, seed: 101), targetLUFS: -20)
        let speech = Self.scaleToLUFS(Self.modulateSyllables(Self.makePinkNoise(seconds: 1, seed: 202)), targetLUFS: -16)
        // Rumble pulsing at the rate of syllables is still not speech.
        let pulsedRumble = Self.modulateSyllables(Self.makeSine(frequency: 60, amplitude: 0.25, seconds: 1))
        let sounds: [(name: String, samples: [Float], clipClass: AudioMatchProfile.ClipClass, lufs: Double?, rumble: ClosedRange<Double>)] = [
            ("tone", tone, .ambience, -18, 0...0.01),
            ("steady noise", steady, .ambience, -20, 0...1),
            ("speech", speech, .speech, -16, 0...1),
            ("pulsed rumble", pulsedRumble, .ambience, nil, 0.8...1),
        ]
        for sound in sounds {
            let measured = profile(sound.samples)
            #expect(measured.clipClass == sound.clipClass, "\(sound.name)")
            #expect((measured.speechFraction >= AudioMatchProfile.speechClassificationThreshold) == (sound.clipClass == .speech),
                    "\(sound.name)")
            #expect(measured.speechRanges.isEmpty == (sound.clipClass != .speech), "\(sound.name)")
            #expect(sound.rumble.contains(measured.rumbleRatio), "\(sound.name) read rumble \(measured.rumbleRatio)")
            if let lufs = sound.lufs {
                let integrated = try #require(measured.integratedLUFS)
                #expect(abs(integrated - lufs) < 0.5, "\(sound.name)")
            }
        }

        let tonal = profile(tone)
        #expect(tonal.frameCount == 48_000 && tonal.speechLUFS == nil && tonal.speechRanges.isEmpty)
        let tonalPeak = try #require(tonal.truePeakDBTP)
        let tonalFloor = try #require(tonal.noiseFloorLUFS)
        #expect(abs(tonalPeak - AudioTruePeak.measureDBTP(interleaved: tone, channels: 1)) < 1e-9)
        #expect(abs(tonalFloor + 18) < 0.5)

        let silent = profile([Float](repeating: 0, count: 48_000))
        #expect(silent.clipClass == .silent && silent.isSilent)
        #expect(silent.integratedLUFS == nil && silent.speechLUFS == nil && silent.noiseFloorLUFS == nil)
        #expect(silent.bandLevelsDB == nil && silent.truePeakDBTP == nil)
        #expect(silent.speechFraction == 0 && silent.rumbleRatio == 0 && silent.speechRanges.isEmpty)

        // One second of speech over a steady bed, then the bed alone: speech and floor are read apart.
        var mixed = Self.scaleToLUFS(Self.makePinkNoise(seconds: 2, seed: 303), targetLUFS: -24)
        let voice = Self.scaleToLUFS(Self.modulateSyllables(Self.makePinkNoise(seconds: 1, seed: 404)), targetLUFS: -16)
        for index in voice.indices { mixed[index] += voice[index] }
        let overBed = profile(mixed)
        #expect(overBed.clipClass == .speech && overBed.speechFraction < 0.9)
        let firstSpeech = try #require(overBed.speechRanges.first)
        let lastSpeech = try #require(overBed.speechRanges.last)
        #expect(firstSpeech.start < 0.3 && lastSpeech.end < 1.5)
        let speechLUFS = try #require(overBed.speechLUFS)
        let floorLUFS = try #require(overBed.noiseFloorLUFS)
        let overallLUFS = try #require(overBed.integratedLUFS)
        #expect(speechLUFS > overallLUFS + 0.5)
        #expect(abs(floorLUFS + 24) < 1.5 && speechLUFS > floorLUFS + 5)

        // Stateless speech-ducking envelope: empty list, touching/overlapping ranges, breath hold, pause release, seek invariance.
        let emptyDuck = SpeechDuckingEnvelope(speechRanges: [], duckDB: -12)
        #expect(emptyDuck.isUnity && emptyDuck.gain(at: 0) == 1.0 && emptyDuck.gain(at: 2.5) == 1.0)

        let params = SpeechDuckingParameters.default
        let duckGain = pow(10.0, -12.0 / 20.0)
        // Touching/overlapping [0.5, 1.2) + [1.1, 1.5), breath of 0.25 s (< 0.45 s hold) to [1.75, 2.2),
        // then deliberate 1.2 s pause (> hold + release) before [3.4, 4.0), then medium 0.65 s pause to [4.65, 5.0).
        let duckEnv = SpeechDuckingEnvelope(
            speechRanges: [
                SpeechActivityRange(start: 3.4, end: 4.0),
                SpeechActivityRange(start: 0.5, end: 1.2),
                SpeechActivityRange(start: 1.1, end: 1.5),
                SpeechActivityRange(start: 1.75, end: 2.2),
                SpeechActivityRange(start: 4.65, end: 5.0),
            ],
            duckGain: duckGain,
            parameters: params
        )
        #expect(abs(duckEnv.gain(at: 0.2) - 1.0) < 1e-12)
        // Mid-attack (0.5 - 0.06 = 0.44)
        #expect(abs(duckEnv.gain(at: 0.5 - params.attackSeconds * 0.5) - (1.0 + duckGain) * 0.5) < 1e-12)
        // Active speech & short breath (1.5..<1.75) stay fully ducked.
        #expect(abs(duckEnv.gain(at: 0.8) - duckGain) < 1e-12)
        #expect(abs(duckEnv.gain(at: 1.62) - duckGain) < 1e-12)
        // Hold window after 2.2 (up to 2.65) stays fully ducked.
        #expect(abs(duckEnv.gain(at: 2.60) - duckGain) < 1e-12)
        // Long pause (2.2 + 0.45 + 0.50 = 3.15 < 3.22 < 3.4 - 0.12 = 3.28) recovers to unity.
        #expect(abs(duckEnv.gain(at: 3.22) - 1.0) < 1e-12)
        // Medium pause (4.0 + 0.45 = 4.45 to 4.65 -> gap 0.20 < release + attack): partial smooth rise without hitting 1.0.
        let mediumMid = duckEnv.gain(at: 4.60)
        #expect(mediumMid > duckGain + 0.05 && mediumMid < 1.0 - 0.05)
        // Stateless seek invariance: order of evaluation never changes the gain.
        let sampleTimes = [0.0, 0.44, 0.8, 1.62, 2.60, 2.90, 3.22, 3.6, 4.60, 5.6]
        let forward = sampleTimes.map { duckEnv.gain(at: $0) }
        let backward = sampleTimes.reversed().map { duckEnv.gain(at: $0) }.reversed()
        #expect(forward == Array(backward))

        for band in AudioEdits.EQBand.allCases {
            let bands = try #require(profile(Self.makeSine(frequency: band.frequencyHz, amplitude: 0.2, seconds: 0.5)).bandLevelsDB)
            for other in AudioEdits.EQBand.allCases where other != band {
                #expect(bands[band] > bands[other] + 2.5, "\(band) read \(bands[band]) dB, \(other) \(bands[other]) dB")
            }
        }
    }

    @Test func everyChannelCountsByItsWeightWhateverItsPhase() throws {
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

    // MARK: - Solver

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

        // A chosen reference clip sets the level for the rest, whichever kind it is.
        let speech = AudioMatchProfile(clipClass: .speech, integratedLUFS: -20, speechLUFS: -20, noiseFloorLUFS: -54)
        let louder = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, noiseFloorLUFS: -50)
        let ambience = AudioMatchProfile(clipClass: .ambience, integratedLUFS: -25, noiseFloorLUFS: -26)
        for (clips, reference, gains) in [([speech, louder, ambience], 0, [0.0, -4, -4]), ([speech, ambience], 1, [4, 0])] {
            let solved = AudioMatch.solve(clips, options: .init(mode: .levels, referenceIndex: reference, ambienceOffsetDB: 9))
            #expect(zip(solved, gains).allSatisfy { abs($0.gainDB - $1) < 1e-6 }, "\(solved.map(\.gainDB))")
        }
        // A silent reference falls back to the target.
        let fallback = AudioMatch.solve([louder, .silent], options: .init(mode: .levels, referenceIndex: 1, speechTargetLUFS: -18))
        #expect(abs(fallback[0].gainDB + 2) < 1e-6 && fallback[1].isNeutral)

        // Dialogue Levelling (Plan 21 step 2): median speech target, non-speech untouched, peak/gain limits, idempotence.
        func dialogueShot(
            index: Int,
            kind: DialogueLevelling.ShotKind = .clip,
            audioMode: SegmentAudioSpeedMode = .keepPitch,
            currentGainDB: Double = 0,
            profile: AudioMatchProfile?
        ) -> DialogueLevelling.ShotMeasurement {
            DialogueLevelling.ShotMeasurement(
                index: index,
                kind: kind,
                audioMode: audioMode,
                editedRange: .init(start: Double(index) * 2.0, end: Double(index + 1) * 2.0),
                currentGainDB: currentGainDB,
                profile: profile
            )
        }

        let quietSpeech = AudioMatchProfile(clipClass: .speech, integratedLUFS: -26, speechLUFS: -25, speechFraction: 0.7, truePeakDBTP: -14)
        let loudSpeech = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -15, speechFraction: 0.8, truePeakDBTP: -5)
        let nonSpeech = AudioMatchProfile(clipClass: .ambience, integratedLUFS: -28, speechLUFS: nil, speechFraction: 0.02, truePeakDBTP: -12)

        let mixedShots = [
            dialogueShot(index: 0, profile: quietSpeech),
            dialogueShot(index: 1, profile: loudSpeech),
            dialogueShot(index: 2, currentGainDB: -2.0, profile: nonSpeech),
            dialogueShot(index: 3, audioMode: .mute, currentGainDB: -3.0, profile: nil),
            dialogueShot(index: 4, kind: .freeze, profile: nil),
            dialogueShot(index: 5, kind: .gap, profile: nil),
        ]
        let levelled = DialogueLevelling.suggest(shots: mixedShots)
        #expect(levelled.targetSpeechLUFS == -20.0)
        #expect(levelled.changedCount == 2 && levelled.speechShotCount == 2 && levelled.clipShotCount == 4)
        #expect(levelled.shots[0].suggestedGainDB == 5.0 && levelled.shots[0].changed)
        #expect(levelled.shots[0].speechLUFSBefore == -25.0 && levelled.shots[0].speechLUFSAfter == -20.0)
        #expect(levelled.shots[1].suggestedGainDB == -5.0 && levelled.shots[1].changed)
        #expect(levelled.shots[1].speechLUFSBefore == -15.0 && levelled.shots[1].speechLUFSAfter == -20.0)
        #expect(levelled.shots[2].suggestedGainDB == -2.0 && !levelled.shots[2].changed && levelled.shots[2].leaveAloneReason == .noClearSpeech)
        #expect(levelled.shots[3].suggestedGainDB == -3.0 && !levelled.shots[3].changed && levelled.shots[3].leaveAloneReason == .mutedShot)
        #expect(levelled.shots[4].suggestedGainDB == 0.0 && !levelled.shots[4].changed && levelled.shots[4].leaveAloneReason == .freezeFrame)
        #expect(levelled.shots[5].suggestedGainDB == 0.0 && !levelled.shots[5].changed && levelled.shots[5].leaveAloneReason == .gap)
        #expect(levelled.summaryMessage == "Levelled 2 of 4 shots. 1 has no clear speech.")

        // Running a second time with the applied volumes changes nothing.
        let secondPassInput = zip(mixedShots, levelled.shots).map { input, result in
            DialogueLevelling.ShotMeasurement(
                id: input.id,
                index: input.index,
                kind: input.kind,
                audioMode: input.audioMode,
                editedRange: input.editedRange,
                currentGainDB: result.suggestedGainDB,
                profile: input.profile
            )
        }
        let secondPass = DialogueLevelling.suggest(shots: secondPassInput)
        #expect(!secondPass.hasChanges && secondPass.changedCount == 0)
        #expect(secondPass.shots[0].suggestedGainDB == 5.0 && secondPass.shots[0].leaveAloneReason == .alreadyLevel)
        #expect(secondPass.shots[1].suggestedGainDB == -5.0 && secondPass.shots[1].leaveAloneReason == .alreadyLevel)
        #expect(secondPass.shots[0].speechLUFSBefore == -20.0 && secondPass.shots[0].speechLUFSAfter == -20.0)

        // Small differences under 1 dB are ignored.
        let nearLevel = DialogueLevelling.suggest(shots: [
            dialogueShot(index: 0, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -20.4, speechLUFS: -20.4, speechFraction: 0.7, truePeakDBTP: -10)),
            dialogueShot(index: 1, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -19.6, speechLUFS: -19.6, speechFraction: 0.7, truePeakDBTP: -10)),
        ])
        #expect(!nearLevel.hasChanges && nearLevel.shots.allSatisfy { $0.suggestedGainDB == 0 && $0.leaveAloneReason == .alreadyLevel })

        // True-peak ceiling holds boosts back (floored to 0.1 dB), gain limit caps extreme deltas, and flags report quiet/clipped/limited shots.
        let constrained = DialogueLevelling.suggest(shots: [
            dialogueShot(index: 0, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -26, speechLUFS: -26, speechFraction: 0.7, truePeakDBTP: -4.26)),
            dialogueShot(index: 1, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -20, speechLUFS: -20, speechFraction: 0.7, truePeakDBTP: -6.0)),
            dialogueShot(index: 2, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -38, speechLUFS: -38, speechFraction: 0.7, truePeakDBTP: -25.0)),
            dialogueShot(index: 3, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -14, speechLUFS: -14, speechFraction: 0.7, truePeakDBTP: -0.1)),
            dialogueShot(index: 4, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -12, speechLUFS: -12, speechFraction: 0.7, truePeakDBTP: -5.0)),
        ])
        #expect(constrained.targetSpeechLUFS == -20.0)
        // Shot 0 wants +6 dB, headroom to -1.0 dBTP is 3.26 dB -> floored to +3.2 dB so true peak stays <= -1.0 dBTP.
        #expect(constrained.shots[0].suggestedGainDB == 3.2)
        #expect((constrained.shots[0].truePeakAfterDBTP ?? 0) <= AudioTruePeak.defaultCeilingDB + 1e-9)
        #expect(constrained.shots[0].flags == [.heldBackByPeakLimit])
        // Shot 1 sits on median -> unchanged.
        #expect(!constrained.shots[1].changed && constrained.shots[1].leaveAloneReason == .alreadyLevel)
        // Shot 2 is unusually quiet and hits the +9 dB gain ceiling.
        #expect(constrained.shots[2].suggestedGainDB == DialogueLevelling.defaultMaxBoostDB)
        #expect(constrained.shots[2].flags.contains(.unusuallyQuiet) && constrained.shots[2].flags.contains(.heldBackByGainLimit))
        // Shot 3 is already clipped and gets attenuated to -6 dB.
        #expect(constrained.shots[3].suggestedGainDB == -6.0 && constrained.shots[3].flags == [.alreadyClipped])

        // An already-clipped quiet shot is never boosted past 0 dB and reports peak headroom reason.
        let clippedQuiet = DialogueLevelling.suggest(shots: [
            dialogueShot(index: 0, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -25, speechLUFS: -25, speechFraction: 0.7, truePeakDBTP: -0.2)),
            dialogueShot(index: 1, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -15, speechLUFS: -15, speechFraction: 0.7, truePeakDBTP: -5.0)),
        ])
        #expect(clippedQuiet.shots[0].suggestedGainDB == 0.0 && !clippedQuiet.shots[0].changed)
        #expect(clippedQuiet.shots[0].leaveAloneReason == .peakHeadroomLimit)
        #expect(clippedQuiet.shots[0].flags.contains(.alreadyClipped) && clippedQuiet.shots[0].flags.contains(.heldBackByPeakLimit))
        #expect(clippedQuiet.shots[1].suggestedGainDB == -5.0 && clippedQuiet.shots[1].changed)

        // A volume that already breaks the ceiling comes down even when the step is under 1 dB.
        let overCeiling = DialogueLevelling.suggest(shots: [
            dialogueShot(index: 0, currentGainDB: 5.9, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -29, speechLUFS: -29, speechFraction: 0.7, truePeakDBTP: -6.0)),
            dialogueShot(index: 1, profile: AudioMatchProfile(clipClass: .speech, integratedLUFS: -11, speechLUFS: -11, speechFraction: 0.7, truePeakDBTP: -5.0)),
        ])
        #expect(overCeiling.shots[0].suggestedGainDB == 5.0 && overCeiling.shots[0].changed)
    }

    @Test func toneMatchingCleansOnlyWhatNeedsIt() {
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

        // Rumble in a third of the clips that have sound turns the high-pass on for all of those.
        let clear = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, rumbleRatio: 0.05)
        let rumbling = AudioMatchProfile(clipClass: .speech, integratedLUFS: -16, speechLUFS: -16, rumbleRatio: 0.50)
        for (clips, filtered) in [([rumbling, clear, clear, clear], [false, false, false, false]),
                                  ([rumbling, clear, clear], [true, true, true]),
                                  ([rumbling, clear, clear, .silent, .silent], [true, true, true, false, false])] {
            let solved = AudioMatch.solve(clips, options: .init(mode: .tone))
            #expect(solved.map(\.highPassHz) == filtered.map { $0 ? AudioMatch.defaultHighPassHz : nil })
        }

        // The same tone at another level needs no EQ. A muddy clip is cut, within the limit.
        func voice(_ lufs: Double, bass: Double, rest: Double) -> AudioMatchProfile {
            AudioMatchProfile(clipClass: .speech, integratedLUFS: lufs, speechLUFS: lufs, noiseFloorLUFS: lufs - 38,
                              bandLevelsDB: AudioMatchBandValues(bass: bass, lowMid: rest, mid: rest, highMid: rest, treble: rest))
        }
        let solved = AudioMatch.solve([voice(-16, bass: -18, rest: -18), voice(-26, bass: -28, rest: -28),
                                       voice(-16, bass: -8, rest: -18)], options: .init(mode: .tone))
        #expect(solved[0].eqDeltasDB.isNeutral && solved[1].eqDeltasDB.isNeutral)
        #expect(abs(solved[2].eqDeltasDB.bass + 4) < 1e-6)
        #expect(AudioEdits.EQBand.allCases.allSatisfy { abs(solved[2].eqDeltasDB[$0]) <= AudioMatch.defaultMaxEQDeltaDB + 1e-9 })

        // Against a reference clip, the others move towards its tone and it stays as it is.
        let warm = AudioMatchProfile(clipClass: .speech, integratedLUFS: -20, speechLUFS: -20, noiseFloorLUFS: -54,
                                     bandLevelsDB: AudioMatchBandValues(bass: -16, lowMid: -18, mid: -20, highMid: -20, treble: -22))
        let anchored = AudioMatch.solve([warm, voice(-16, bass: -18, rest: -18)], options: .init(mode: .tone, referenceIndex: 0))
        #expect(anchored[0].eqDeltasDB.isNeutral)
        #expect(anchored[1].eqDeltasDB.bass > 0 && anchored[1].eqDeltasDB.treble < 0)

        // Off changes nothing, levels only the gain, tone everything.
        let rumblyAndFlat = [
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

        let off = AudioMatch.solve(rumblyAndFlat, options: .init(mode: .off))
        #expect(off.count == 2)
        #expect(off.allSatisfy { $0.isNeutral })
        #expect(off[0].clipClass == .speech && off[1].clipClass == .speech)

        let gainOnly = AudioMatch.solve(rumblyAndFlat, options: .init(mode: .levels))
        #expect(abs(gainOnly[0].gainDB - 4.0) < 1e-6)
        #expect(abs(gainOnly[1].gainDB - 0.0) < 1e-6)
        #expect(gainOnly.allSatisfy { $0.highPassHz == nil && $0.noiseReduction == 0 && $0.eqDeltasDB.isNeutral })

        let cleaned = AudioMatch.solve(rumblyAndFlat, options: .init(mode: .tone))
        #expect(cleaned.allSatisfy { $0.highPassHz == AudioMatch.defaultHighPassHz })
        #expect(cleaned.allSatisfy { $0.noiseReduction > 0 && $0.noiseReduction <= AudioMatch.maxSharedNoiseReduction })
        #expect(!cleaned[0].eqDeltasDB.isNeutral)
    }
}
