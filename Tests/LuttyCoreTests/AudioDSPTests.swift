import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private func measureTHD(_ samples: [Float], fundamental: Double, sampleRate: Double, harmonics: Int = 9) -> Double {
    let fund = toneAmplitude(samples, frequency: fundamental, rate: sampleRate)
    guard fund > 1e-9 else { return .infinity }
    var sumSq = 0.0
    for k in 2...harmonics where fundamental * Double(k) < sampleRate * 0.49 {
        let h = toneAmplitude(samples, frequency: fundamental * Double(k), rate: sampleRate)
        sumSq += h * h
    }
    return sqrt(sumSq) / fund
}

private func runProcessor(_ input: [Float], channels: Int, rate: Double = 48_000, edits: AudioEdits,
                          normalizedGain: Double = 1.0, channelLabels: [AudioChannelLabel]? = nil) -> [Float] {
    let frames = input.count / channels
    var processor = AudioProcessor(edits: edits, rate: rate, channels: channels,
                                   normalizedGain: normalizedGain, channelLabels: channelLabels)
    var output = input
    output.withUnsafeMutableBytes { raw in
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
        )
        withUnsafeMutablePointer(to: &list) {
            processor.process(UnsafeMutableAudioBufferListPointer($0), frames: frames)
        }
    }
    return output
}

// MARK: - Loudness meter

@Test(.fastTest, .timeLimit(.minutes(1))) func loudnessFollowsBS1770InWeightingAndGates() throws {
    // Reference ITU-R BS.1770-4 K-weighting gains (dB) at 100 Hz, 1000 Hz, 10000 Hz.
    // Computed directly from the BS.1770-4 analog prototype / 48 kHz standard coefficients.
    let frequencies = [100.0, 1_000.0, 10_000.0]
    let references: [(Double, [Double])] = [
        (44_100, [-1.129671, 0.700462, 4.045850]),
        (48_000, [-1.133498, 0.697704, 4.041882]),
        (96_000, [-1.155143, 0.680401, 4.019537]),
    ]
    for (rate, expected) in references {
        let shelf = AudioLoudnessMeter.bs1770Shelf(sampleRate: rate)
        let hp = AudioLoudnessMeter.bs1770HighPass(sampleRate: rate)
        for (freq, refDB) in zip(frequencies, expected) {
            let mag = shelf.magnitudeResponse(at: freq, sampleRate: rate)
                * hp.magnitudeResponse(at: freq, sampleRate: rate)
            let db = 20.0 * log10(mag)
            #expect(abs(db - refDB) < 0.00001, "K-weighting at \(freq) Hz @ \(rate) Hz was \(db) dB")
        }
    }

    // 997 Hz 0 dBFS mono sine must read -3.01 LKFS per ITU-R BS.1770-4; stereo must read 0.00 LKFS.
    let rate = 48_000.0
    let frames = Int(rate * 3)
    let mono = (0..<frames).map { Float(sin(2.0 * .pi * 997.0 * Double($0) / rate)) }
    let monoLUFS = integratedLUFS(mono, rate: rate) ?? -999
    #expect(abs(monoLUFS - (-3.01)) < 0.03, "997 Hz mono read \(monoLUFS) LUFS, expected -3.01")

    var stereo = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        stereo[2 * i] = mono[i]
        stereo[2 * i + 1] = mono[i]
    }
    let stereoLUFS = integratedLUFS(stereo, channels: 2, rate: rate) ?? -999
    #expect(abs(stereoLUFS - 0.0) < 0.03, "997 Hz stereo read \(stereoLUFS) LUFS, expected 0.00")

    // Blocks far below the programme count no more than silence does.
    let loud = mono.map { $0 * 0.1 }
    let soft = loud.map { $0 * 0.05 }
    #expect(integratedLUFS(loud.map { $0 * 0.001 }) == nil, "below the absolute gate")
    let loudness = try #require(integratedLUFS(loud))
    let withSoft = try #require(integratedLUFS(loud + soft))
    let withSilence = try #require(integratedLUFS(loud + [Float](repeating: 0, count: frames)))
    #expect(integratedLUFS(soft) != nil)
    #expect(abs(withSoft - withSilence) < 0.01)
    #expect(abs(withSoft - loudness) < 0.25)
}

// MARK: - Limiter

@Test(.fastTest, .timeLimit(.minutes(1))) func lookAheadLimiterHasLowTHDAndIsTransparentBelowCeiling() {
    let rate = 48_000.0
    let freq = 995.0 // 199 exact cycles in 0.20 s
    let frames = Int(rate * 0.45)
    let fullSine = (0..<frames).map { Float(sin(2.0 * .pi * freq * Double($0) / rate)) }
    let quietSine = fullSine.map { $0 * Float(pow(10.0, -2.0 / 20.0)) } // -2 dBFS (below -1 dBFS ceiling)
    let window = Int(rate * 0.20)..<Int(rate * 0.40)
    // The limiter holds peaks at its operating level, a fixed headroom below the −1 dBTP ceiling.
    let ceiling = Float(LookAheadLimiter(rate: rate, channels: 1).ceiling)
    #expect(abs(20 * log10(Double(ceiling)) - (AudioTruePeak.defaultCeilingDB - LookAheadLimiter.headroomDB)) < 1e-5)

    // 1. Transparent below ceiling: minor edit engages limiter path, signal stays untouched.
    var transparentEdits = AudioEdits()
    transparentEdits.gainDB = 0.001
    let quietOut = runProcessor(quietSine, channels: 1, rate: rate, edits: transparentEdits)
    let quietSeg = Array(quietOut[window])
    let quietTHD = measureTHD(quietSeg, fundamental: freq, sampleRate: rate)
    #expect(quietTHD < 0.0005, "Below-ceiling THD should be negligible, got \(quietTHD * 100)%")
    let expectedAmp = pow(10.0, (-2.0 + 0.001) / 20.0)
    let gotAmp = toneAmplitude(quietSeg, frequency: freq, rate: rate)
    #expect(abs(gotAmp - expectedAmp) < 0.001)
    let processor = AudioProcessor(edits: transparentEdits, rate: rate, channels: 1)
    let gain = pow(10.0, transparentEdits.gainDB / 20.0)
    let latency = processor.latencyFrames
    // 1.5 ms of smoothing plus the true-peak interpolator's detection delay.
    #expect(latency == LookAheadLimiter(rate: rate, channels: 1).delayLength)
    #expect(abs(Double(latency) / rate - 0.0015) < 0.0003)
    let difference = zip(quietOut.dropFirst(latency), quietSine).map { abs($0 - Float(Double($1) * gain)) }
    #expect((difference.max() ?? 1) < 0.000001)

    // 2. -0.5 dB treble on full-scale 995 Hz sine.
    var trebleEdits = AudioEdits()
    trebleEdits.trebleDB = -0.5
    let trebleOut = runProcessor(fullSine, channels: 1, rate: rate, edits: trebleEdits)
    let trebleSeg = Array(trebleOut[window])
    let trebleTHD = measureTHD(trebleSeg, fundamental: freq, sampleRate: rate)
    #expect(trebleTHD < 0.001, "trebleDB -0.5 THD was \(trebleTHD * 100)%, expected < 0.1%")
    let treblePeak = trebleSeg.map(abs).max() ?? 0
    #expect(abs(treblePeak - ceiling) < 0.002)

    // 3. +6 dB gain on full-scale 995 Hz sine.
    var gain6 = AudioEdits()
    gain6.gainDB = 6
    let gain6Out = runProcessor(fullSine, channels: 1, rate: rate, edits: gain6)
    let gain6Seg = Array(gain6Out[window])
    let gain6THD = measureTHD(gain6Seg, fundamental: freq, sampleRate: rate)
    #expect(gain6THD < 0.001, "gainDB +6 THD was \(gain6THD * 100)%, expected < 0.1%")
    let gain6Peak = gain6Seg.map(abs).max() ?? 0
    #expect(abs(gain6Peak - ceiling) < 0.002)

    // 4. +12 dB gain on full-scale 995 Hz sine.
    var gain12 = AudioEdits()
    gain12.gainDB = 12
    let gain12Out = runProcessor(fullSine, channels: 1, rate: rate, edits: gain12)
    let gain12Seg = Array(gain12Out[window])
    let gain12THD = measureTHD(gain12Seg, fundamental: freq, sampleRate: rate)
    #expect(gain12THD < 0.001, "gainDB +12 THD was \(gain12THD * 100)%, expected < 0.1%")
    #expect((gain12Seg.map(abs).max() ?? 1) <= ceiling + 0.002)

    // 5. Stereo-linked gain: L at 0 dBFS, R at -12 dBFS with +6 dB gain preserves 12 dB L/R balance.
    var stereoIn = [Float](repeating: 0, count: frames * 2)
    let rScale = Float(pow(10.0, -12.0 / 20.0))
    for i in 0..<frames {
        stereoIn[2 * i] = fullSine[i]
        stereoIn[2 * i + 1] = fullSine[i] * rScale
    }
    let stereoOut = runProcessor(stereoIn, channels: 2, rate: rate, edits: gain6)
    let lAmp = toneAmplitude(window.map { stereoOut[2 * $0] }, frequency: freq, rate: rate)
    let rAmp = toneAmplitude(window.map { stereoOut[2 * $0 + 1] }, frequency: freq, rate: rate)
    let diffDB = 20.0 * log10(lAmp / rAmp)
    #expect(abs(diffDB - 12.0) < 0.05, "Stereo-linked limiter shifted L/R balance to \(diffDB) dB")

    // 6. Sudden transient catch with zero overshoot above ceiling.
    var transient = [Float](repeating: 0, count: 4_800)
    for i in 0..<transient.count { transient[i] = 0.05 * sin(Float(i) * (2 * .pi * 440 / 48_000)) }
    for i in 2_000..<2_020 { transient[i] = 1.0 }
    let transientOut = runProcessor(transient, channels: 1, rate: rate, edits: gain6)
    let maxTransient = transientOut.map(abs).max() ?? 0
    #expect(maxTransient <= ceiling + 0.000001, "Transient overshot the ceiling: \(maxTransient)")
    // True-peak detection sees the overshoot of the square edge and lowers its sample peak further.
    #expect(maxTransient > ceiling * 0.85)

    // A pulse engages the reduction before it arrives. A constant bed makes the attack and
    // release envelope directly observable without a tone's sample-to-sample variation.
    var bed = [Float](repeating: 0.1, count: 24_000)
    bed[8_000] = 1
    let limitedBed = runProcessor(bed, channels: 1, rate: rate, edits: gain6)
    let pulse = 8_000 + latency
    let dry = Float(0.1 * pow(10, 6.0 / 20))
    #expect(abs(limitedBed[pulse - latency - 1] - dry) < 0.000001)
    #expect(limitedBed[pulse - 10] < dry * 0.7)
    #expect(limitedBed[pulse + 500] < dry * 0.7)
    #expect(limitedBed[pulse + 4_800] > limitedBed[pulse + 500] + 0.03)
    #expect(abs(limitedBed[pulse + 12_000] - dry) < 0.01)
}

// MARK: - Noise reduction

@Test(.fastTest, .timeLimit(.minutes(1))) func denoiseIsLinkedSmoothedPostGainAndPreservesQuietSpeech() {
    let rate = 48_000.0
    let frames = Int(rate * 0.65)
    let steady = Int(rate * 0.40)..<frames

    var edits = AudioEdits()
    edits.noiseReduction = 1.0

    // 1. Stereo-linked: L at -30 dBFS, R at -44 dBFS (14 dB difference) must stay 14.0 dB.
    let al = Float(pow(10.0, -30.0 / 20.0))
    let ar = Float(pow(10.0, -44.0 / 20.0))
    var stereo = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        let s = Float(sin(2.0 * .pi * 300.0 * Double(i) / rate))
        stereo[2 * i] = al * s
        stereo[2 * i + 1] = ar * s
    }
    let stereoOut = runProcessor(stereo, channels: 2, rate: rate, edits: edits)
    let lAmp = toneAmplitude(steady.map { stereoOut[2 * $0] }, frequency: 300.0, rate: rate)
    let rAmp = toneAmplitude(steady.map { stereoOut[2 * $0 + 1] }, frequency: 300.0, rate: rate)
    let diffDB = 20.0 * log10(lAmp / rAmp)
    #expect(abs(diffDB - 14.0) < 0.1, "Denoise shifted stereo balance to \(diffDB) dB (expected 14.0 dB)")

    // 2. 80 Hz tone at -36 dBFS: no waveform-riding distortion.
    let amp36 = Float(pow(10.0, -36.0 / 20.0))
    let tone80 = (0..<frames).map { amp36 * Float(sin(2.0 * .pi * 80.0 * Double($0) / rate)) }
    let out80 = runProcessor(tone80, channels: 1, rate: rate, edits: edits)
    let thd80 = measureTHD(Array(out80[steady]), fundamental: 80.0, sampleRate: rate)
    #expect(thd80 < 0.001, "80 Hz tone at -36 dBFS THD was \(thd80 * 100)%, expected < 0.1%")

    // 3. Quiet speech at -42 dBFS must not be cut.
    let amp42 = Float(pow(10.0, -42.0 / 20.0))
    let quietSpeech = (0..<frames).map { amp42 * Float(sin(2.0 * .pi * 300.0 * Double($0) / rate)) }
    let quietOut = runProcessor(quietSpeech, channels: 1, rate: rate, edits: edits)
    let quietGainDB = 20.0 * log10(toneAmplitude(Array(quietOut[steady]), frequency: 300.0, rate: rate) / Double(amp42))
    #expect(quietGainDB > -0.5, "Quiet speech at -42 dBFS lost \(-quietGainDB) dB")

    // 4. True noise floor at -55 dBFS gets attenuated significantly during pauses.
    let amp55 = Float(pow(10.0, -55.0 / 20.0))
    let noise = (0..<frames).map { amp55 * Float(sin(2.0 * .pi * 1_000.0 * Double($0) / rate)) }
    let noiseOut = runProcessor(noise, channels: 1, rate: rate, edits: edits)
    let noiseGainDB = 20.0 * log10(toneAmplitude(Array(noiseOut[steady]), frequency: 1_000.0, rate: rate) / Double(amp55))
    #expect(noiseGainDB < -10.0, "Background noise at -55 dBFS only dropped \(-noiseGainDB) dB")

    // 5. Post-gain placement: a -50 dBFS speech tone boosted by +20 dB normalization is untouched.
    let amp50 = Float(pow(10.0, -50.0 / 20.0))
    let veryQuiet = (0..<frames).map { amp50 * Float(sin(2.0 * .pi * 300.0 * Double($0) / rate)) }
    let postGainOut = runProcessor(veryQuiet, channels: 1, rate: rate, edits: edits, normalizedGain: 10.0) // +20 dB
    let postAmp = toneAmplitude(Array(postGainOut[steady]), frequency: 300.0, rate: rate)
    let postLossDB = 20.0 * log10(postAmp / (Double(amp50) * 10.0))
    #expect(postLossDB > -0.5, "Post-gain speech was cut by \(-postLossDB) dB")
}

// MARK: - Voice modes

@Test(.fastTest, .timeLimit(.minutes(1))) func voiceModesArePhaseCoherentWithout700HzNotch() {
    let rate = 48_000.0
    let frames = Int(rate * 0.20)
    let steady = Int(rate * 0.08)..<frames

    func midGainDB(mode: AudioEdits.VoiceMode, freq: Double) -> Double {
        let amp = 0.2
        var stereo = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let s = Float(amp * sin(2.0 * .pi * freq * Double(i) / rate))
            stereo[2 * i] = s
            stereo[2 * i + 1] = s
        }
        var edits = AudioEdits()
        edits.voiceMode = mode
        let out = runProcessor(stereo, channels: 2, rate: rate, edits: edits)
        let l = toneAmplitude(steady.map { out[2 * $0] }, frequency: freq, rate: rate)
        return 20.0 * log10(l / amp)
    }

    // Reduce: no +1.8 dB bumps at 80 Hz / 6 kHz, no -19.8 dB notch at 700 Hz, smooth broad cut across vocal band.
    let r80 = midGainDB(mode: .reduce, freq: 80)
    let r700 = midGainDB(mode: .reduce, freq: 700)
    let r2000 = midGainDB(mode: .reduce, freq: 2_000)
    let r6000 = midGainDB(mode: .reduce, freq: 6_000)
    #expect(r80 <= 0.3 && r80 >= -1.5, "Reduce at 80 Hz was \(r80) dB")
    #expect(r6000 <= 0.3 && r6000 >= -2.5, "Reduce at 6 kHz was \(r6000) dB")
    #expect(r700 > -13.5 && r700 < -10.0, "Reduce at 700 Hz should be broad ~-12 dB, not a notch: \(r700) dB")
    #expect(abs(r700 - r2000) < 1.5, "Reduce should be smooth across 700 Hz (\(r700) dB) and 2 kHz (\(r2000) dB)")

    // Isolate: presence boost across vocal band, low-end rumble trim.
    let i80 = midGainDB(mode: .isolate, freq: 80)
    let i1000 = midGainDB(mode: .isolate, freq: 1_000)
    #expect(i80 < -6.0, "Isolate should trim 80 Hz rumble, got \(i80) dB")
    #expect(i1000 > 1.5, "Isolate should boost 1 kHz voice presence, got \(i1000) dB")

    // A hard-panned source drives both paths. Their phases must match after shaping.
    let panned = (0..<frames).flatMap { frame -> [Float] in
        [Float(0.2 * sin(2 * .pi * 1_000 * Double(frame) / rate)), 0]
    }
    var edits = AudioEdits()
    edits.voiceMode = .reduce
    let output = runProcessor(panned, channels: 2, rate: rate, edits: edits)
    var midEnergy = 0.0
    var sideEnergy = 0.0
    var dot = 0.0
    for i in steady {
        let left = Double(output[2 * i])
        let right = Double(output[2 * i + 1])
        let mid = left + right
        let side = left - right
        midEnergy += mid * mid
        sideEnergy += side * side
        dot += mid * side
    }
    #expect(dot / sqrt(midEnergy * sideEnergy) > 0.9999)
}

// MARK: - Live changes and meters

@Test(.fastTest, .timeLimit(.minutes(1))) func liveParameterUpdatesSmoothWithoutResettingStateAndMeterReflectsOutput() {
    let rate = 48_000.0
    let blockFrames = 1_024
    var edits = AudioEdits()
    var processor = AudioProcessor(edits: edits, rate: rate, channels: 2)

    func runBlock(startFrame: Int) -> (samples: [Float], meter: AudioMeterReading) {
        var block = [Float](repeating: 0, count: blockFrames * 2)
        for i in 0..<blockFrames {
            let s = Float(0.25 * sin(2.0 * .pi * 440.0 * Double(startFrame + i) / rate))
            block[2 * i] = s
            block[2 * i + 1] = s
        }
        var meter = AudioMeterReading()
        block.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            )
            withUnsafeMutablePointer(to: &list) {
                meter = processor.processWithMeter(UnsafeMutableAudioBufferListPointer($0), frames: blockFrames, timestamp: 1.0)
            }
        }
        return (block, meter)
    }

    _ = runBlock(startFrame: 0)
    let second = runBlock(startFrame: blockFrames)
    #expect(abs(second.meter.leftPeak - 0.25) < 0.02)
    #expect(!second.meter.limiting)

    // Raise gain by +6 dB and add +6 dB bass mid-stream without rebuilding processor.
    edits.gainDB = 6
    edits.bassDB = 6
    processor.update(edits: edits)
    let third = runBlock(startFrame: blockFrames * 2)

    // Verify smooth continuity across the block boundary (no step click from zeroed state).
    let lastLeftPrev = second.samples[second.samples.count - 2]
    let firstLeftNext = third.samples[0]
    let normalStep = Float(0.25 * 2.0 * .pi * 440.0 / rate)
    #expect(abs(firstLeftNext - lastLeftPrev) < normalStep * 3.0, "Parameter update clicked at block boundary")

    // After ramp settles, post-processing meter reflects the +6 dB gain (~0.50 peak).
    var settledMeter = third.meter
    for b in 3..<8 {
        settledMeter = runBlock(startFrame: blockFrames * b).meter
    }
    #expect(settledMeter.leftPeak > 0.45, "Meter did not reflect +6 dB gain: \(settledMeter.leftPeak)")

    // Push into limiter (+12 dB gain + bass boost) and confirm limiting indicator triggers.
    edits.gainDB = 12
    processor.update(edits: edits)
    var hotMeter = AudioMeterReading()
    for b in 8..<14 {
        hotMeter = runBlock(startFrame: blockFrames * b).meter
    }
    #expect(hotMeter.limiting, "Meter should indicate limiter engagement")
    #expect(hotMeter.leftPeak <= Float(pow(10.0, -1.0 / 20.0)) + 0.01)
}
