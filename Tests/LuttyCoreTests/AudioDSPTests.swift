import AVFoundation
import Foundation
import Testing
@testable import LuttyCore

private func goertzelAmplitude(_ samples: [Float], frequency: Double, sampleRate: Double) -> Double {
    let n = samples.count
    guard n > 0 else { return 0 }
    let omega = 2.0 * .pi * frequency / sampleRate
    let coeff = 2.0 * cos(omega)
    var s1 = 0.0
    var s2 = 0.0
    for sample in samples {
        let s0 = Double(sample) + coeff * s1 - s2
        s2 = s1
        s1 = s0
    }
    let real = s1 - s2 * cos(omega)
    let imag = s2 * sin(omega)
    return 2.0 * sqrt(real * real + imag * imag) / Double(n)
}

private func measureTHD(_ samples: [Float], fundamental: Double, sampleRate: Double, harmonics: Int = 9) -> Double {
    let fund = goertzelAmplitude(samples, frequency: fundamental, sampleRate: sampleRate)
    guard fund > 1e-9 else { return .infinity }
    var sumSq = 0.0
    for k in 2...harmonics where fundamental * Double(k) < sampleRate * 0.49 {
        let h = goertzelAmplitude(samples, frequency: fundamental * Double(k), sampleRate: sampleRate)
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

private func measureLUFS(_ samples: [Float], channels: Int, rate: Double = 48_000) -> Double? {
    var meter = AudioLoudnessMeter(rate: rate, channels: channels)
    samples.withUnsafeBufferPointer { buf in
        if let base = buf.baseAddress {
            meter.append(base, frames: samples.count / channels, channels: channels)
        }
    }
    return meter.integratedLUFS
}

// MARK: - #7 K-weighting (ITU-R BS.1770-4)

@Test(.fastTest, .timeLimit(.minutes(1))) func kWeightingMatchesBS1770AcrossSampleRates() {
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
    let monoLUFS = measureLUFS(mono, channels: 1, rate: rate) ?? -999
    #expect(abs(monoLUFS - (-3.01)) < 0.03, "997 Hz mono read \(monoLUFS) LUFS, expected -3.01")

    var stereo = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        stereo[2 * i] = mono[i]
        stereo[2 * i + 1] = mono[i]
    }
    let stereoLUFS = measureLUFS(stereo, channels: 2, rate: rate) ?? -999
    #expect(abs(stereoLUFS - 0.0) < 0.03, "997 Hz stereo read \(stereoLUFS) LUFS, expected 0.00")
}

// MARK: - #3 Look-ahead peak limiter

@Test(.fastTest, .timeLimit(.minutes(1))) func clearerSpeechSetsItsThreePartsAndLeavesTheRest() {
    var audio = AudioEdits()
    audio.gainDB = 3
    audio.leftMuted = true
    audio.noiseReduction = 0.4
    audio.highPassHz = 90
    audio.loudnessTarget = .broadcast
    #expect(!audio.hasClearerSpeech)

    audio.applyClearerSpeech()
    #expect(audio.hasClearerSpeech && audio.isValid)
    #expect(audio.normalizeLoudness && audio.voiceMode == .isolate)
    #expect(AudioEQPreset.podcast.matches(audio, channel: .both))
    #expect(audio.gainDB == 3 && audio.leftMuted && audio.noiseReduction == 0.4)
    #expect(audio.highPassHz == 90 && audio.loudnessTarget == .broadcast)

    // Pressing it again changes nothing, and undoing any part means it is no longer on.
    var again = audio
    again.applyClearerSpeech()
    #expect(again == audio)
    again.voiceMode = .off
    #expect(!again.hasClearerSpeech)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func lookAheadLimiterHasLowTHDAndIsTransparentBelowCeiling() {
    let rate = 48_000.0
    let freq = 995.0 // 199 exact cycles in 0.20 s (zero Goertzel spectral leakage, 6.7x faster than 3 s)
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
    let gotAmp = goertzelAmplitude(quietSeg, frequency: freq, sampleRate: rate)
    #expect(abs(gotAmp - expectedAmp) < 0.001)
    let processor = AudioProcessor(edits: transparentEdits, rate: rate, channels: 1)
    let gain = pow(10.0, transparentEdits.gainDB / 20.0)
    let latency = processor.latencyFrames
    // 1.5 ms of smoothing plus the true-peak interpolator's detection delay.
    #expect(latency == LookAheadLimiter(rate: rate, channels: 1).delayLength)
    #expect(abs(Double(latency) / rate - 0.0015) < 0.0003)
    let difference = zip(quietOut.dropFirst(latency), quietSine).map { abs($0 - Float(Double($1) * gain)) }
    #expect((difference.max() ?? 1) < 0.000001)

    // 2. -0.5 dB treble on full-scale 995 Hz sine (was 0.85% THD with tanh waveshaper).
    var trebleEdits = AudioEdits()
    trebleEdits.trebleDB = -0.5
    let trebleOut = runProcessor(fullSine, channels: 1, rate: rate, edits: trebleEdits)
    let trebleSeg = Array(trebleOut[window])
    let trebleTHD = measureTHD(trebleSeg, fundamental: freq, sampleRate: rate)
    #expect(trebleTHD < 0.001, "trebleDB -0.5 THD was \(trebleTHD * 100)%, expected < 0.1%")
    let treblePeak = trebleSeg.map(abs).max() ?? 0
    #expect(abs(treblePeak - ceiling) < 0.002)

    // 3. +6 dB gain on full-scale 995 Hz sine (was 23% THD with tanh waveshaper).
    var gain6 = AudioEdits()
    gain6.gainDB = 6
    let gain6Out = runProcessor(fullSine, channels: 1, rate: rate, edits: gain6)
    let gain6Seg = Array(gain6Out[window])
    let gain6THD = measureTHD(gain6Seg, fundamental: freq, sampleRate: rate)
    #expect(gain6THD < 0.001, "gainDB +6 THD was \(gain6THD * 100)%, expected < 0.1%")
    let gain6Peak = gain6Seg.map(abs).max() ?? 0
    #expect(abs(gain6Peak - ceiling) < 0.002)

    // 4. +12 dB gain on full-scale 995 Hz sine (was 35% THD with tanh waveshaper).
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
    let lAmp = goertzelAmplitude(window.map { stereoOut[2 * $0] }, frequency: freq, sampleRate: rate)
    let rAmp = goertzelAmplitude(window.map { stereoOut[2 * $0 + 1] }, frequency: freq, sampleRate: rate)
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

// MARK: - #4 Normalize Loudness (post-EQ & quiet-clip-with-one-peak)

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func loudnessNormalizationMeasuresAfterEQAndHandlesIsolatedPeak() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyLoudness-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    // Two seconds keep each analysis pass short. The clap keeps the original 8 s fixture's share
    // of the programme, so it dominates the peaks but not the gated loudness.
    let rate = 48_000.0
    let frames = Int(rate * 2)
    let clap = 48_000..<48_120
    var noise = TestNoise(seed: 0x1234_5678_9ABC_DEF0)
    var bed = 0.0
    let quietWithClap = (0..<frames).map { frame -> Float in
        bed = 0.9 * bed + 0.1 * noise.next()
        return Float(clap.contains(frame) ? 0.79 * noise.next() : 0.09 * bed)
    }
    let audio = directory.appending(path: "quiet-with-clap.wav")
    try writeMono(quietWithClap, to: audio)
    let asset = AVURLAsset(url: audio)

    var normalize = AudioEdits()
    normalize.normalizeLoudness = true
    // The expander's behaviour is pinned here; RNNoise has its own tests.
    func measure(_ edits: AudioEdits) async throws -> AudioEditing.LoudnessAnalysis? {
        try await AudioEditing.measureLoudness(for: asset, edits: edits, ceilingDB: AudioTruePeak.defaultCeilingDB,
                                               engines: .basic)
    }
    let baseline = try #require(try await measure(normalize))
    let baseLUFS = try #require(baseline.integratedLUFS)
    #expect(baseLUFS < -28)

    var bass = normalize
    bass.bassDB = 10
    bass.lowMidDB = 8
    let bassAnalysis = try #require(try await measure(bass))
    #expect(!baseline.matches(asset, edits: bass))
    #expect(abs((bassAnalysis.integratedLUFS ?? baseLUFS) - baseLUFS) > 1)

    var denoise = normalize
    denoise.noiseReduction = 1
    #expect(!baseline.matches(asset, edits: denoise))
    let denoiseAnalysis = try #require(try await measure(denoise))

    for (edits, analysis) in [(normalize, baseline), (bass, bassAnalysis), (denoise, denoiseAnalysis)] {
        let mix = try #require(try await AudioEditing.playbackMix(for: asset, edits: edits, analysis: analysis,
                                                                 engines: .basic))
        let output = try await decodeMonoSamples(from: asset, mix: mix)
        let loudness = try #require(measureLUFS(output, channels: 1))
        #expect(abs(loudness + 16.0) < 0.12, "Normalized bed with clap landed at \(loudness) LUFS")
        // The limiter holds true peak, so the clap's sample peak sits below the ceiling. It stays the
        // loudest sample and its true peak reaches the ceiling.
        let ceiling = Float(AudioLoudnessMeter.limiterCeilingLinear)
        let peak = try #require(output.map(abs).max())
        #expect(peak <= ceiling + 0.00001)
        try #require(output.count >= clap.upperBound + 520)
        let clapPeak = output[(clap.lowerBound - 20)..<(clap.upperBound + 520)].map(abs).max() ?? 0
        #expect(clapPeak == peak, "The loudest sample should be the clap")
        let truePeak = AudioTruePeak.measureDBTP(interleaved: output, channels: 1)
        #expect(truePeak <= AudioTruePeak.defaultCeilingDB + 0.01 && truePeak > AudioTruePeak.defaultCeilingDB - 1,
                "The clap's true peak read \(truePeak) dBTP")
    }

    // Each target lands within tolerance. Podcast is the baseline above.
    for target in [AudioEdits.LoudnessTarget.social, .broadcast] {
        var edits = normalize
        edits.loudnessTarget = target
        let analysis = try #require(try await measure(edits))
        #expect(analysis.target == target)
        let mix = try #require(try await AudioEditing.playbackMix(for: asset, edits: edits, analysis: analysis,
                                                                 engines: .basic))
        let output = try await decodeMonoSamples(from: asset, mix: mix)
        let loudness = try #require(measureLUFS(output, channels: 1))
        #expect(abs(loudness - target.lufs) < 0.15, "\(target) landed at \(loudness) LUFS")
        #expect(AudioTruePeak.measureDBTP(interleaved: output, channels: 1) <= AudioTruePeak.defaultCeilingDB + 0.01)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func loudnessGatesExcludeQuietBlocksAndSilence() throws {
    let rate = 48_000.0
    let frames = Int(rate * 6)
    let loud = (0..<frames).map { Float(0.1 * sin(2.0 * .pi * 1_000.0 * Double($0) / rate)) }
    let soft = loud.map { $0 * 0.05 }
    let belowAbsoluteGate = loud.map { $0 * 0.001 }
    let loudness = try #require(measureLUFS(loud, channels: 1))
    #expect(measureLUFS(belowAbsoluteGate, channels: 1) == nil)
    #expect(measureLUFS(soft, channels: 1) != nil)
    let withSoft = try #require(measureLUFS(loud + soft, channels: 1))
    let withSilence = try #require(measureLUFS(loud + [Float](repeating: 0, count: frames), channels: 1))
    #expect(abs(withSoft - withSilence) < 0.01)
    #expect(abs(withSoft - loudness) < 0.15)
}

// MARK: - #2 Clicks at cuts & gap edges

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func boundaryFadesEliminateClicksAtRippleJoinsAndGapEdges() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyDSP-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    let video = directory.appending(path: "picture.mp4")
    try await writeTestVideo(to: video, frameCount: 60) { _ in (128, 128, 128) }
    let source = try await toneFixture(video: video, in: directory, frequency: 440, amplitude: 0.125, durationSeconds: 2.0)

    // Normal 440 Hz sine max sample-to-sample step at 48 kHz: 0.125 * 2*pi*440/48000 ≈ 0.00720.
    let normalStep = Float(0.125 * 2.0 * .pi * 440.0 / 48_000.0)

    func cut(rippleDelete: Bool) throws -> TimelineEdits {
        var edits = TimelineEdits()
        edits.rippleDelete = rippleDelete
        let first = edits.split(at: 0.60, sourceDuration: 2.0)
        let last = edits.split(at: 1.073, sourceDuration: 2.0)
        let removed = edits.delete(segmentID: try #require(first), sourceDuration: 2.0)
        try #require(last != nil)
        try #require(removed)
        return edits
    }

    // 1. Ripple cut: remove 0.60 s .. 1.073 s.
    let ripple = try cut(rippleDelete: true)
    let rippleAsset = try await ripple.asset(from: source)
    let rippleTrack = try #require(try await rippleAsset.loadTracks(withMediaType: .audio).first)
    #expect(AudioEditing.hasBoundaryFades(for: rippleTrack))
    #expect(try await AudioEditing.playbackMix(for: rippleAsset, edits: AudioEdits()) != nil)

    var grade = Grade()
    grade.timeline = ripple
    let rippleOut = directory.appending(path: "ripple.mov")
    try await ProductionExport.run(source: source, grade: grade, destination: rippleOut, preset: "high-def-video",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let rippleSamples = try await decodeMonoSamples(from: rippleOut)
    let join = try #require(AudioEditing.boundaryFades(for: rippleTrack).first?.timeRange.end)
    // The source has audio on both sides of the cut, so the join overlaps instead of dipping.
    let plan = try await AudioEditing.boundaryPlan(for: rippleTrack)
    let crossfade = try #require(plan.crossfades.first)
    #expect(plan.crossfades.count == 1 && crossfade.join == join)
    #expect(!plan.fades.contains { $0.timeRange.end == join || $0.timeRange.start == join })
    #expect(plan.fallbackFades.contains { $0.timeRange.end == join })
    try expectCrossfade(at: join, in: rippleSamples, normalStep: normalStep)
    // The incoming handle is the source audio just before the kept section.
    let segments = try #require(rippleTrack as? AVCompositionTrack).segments.filter { !$0.isEmpty }
    let incomingStart = try #require(segments.dropFirst().first).timeMapping.source.start.seconds
    for index in [0, crossfade.halfFrames / 2, crossfade.halfFrames - 1] {
        let time = incomingStart - Double(crossfade.halfFrames - index) / 48_000
        // The cut can fall between samples, so allow half a sample of the tone's slope.
        #expect(abs(crossfade.incoming[index] - Float(0.125 * sin(2 * .pi * 440 * time))) < 0.005)
    }

    // 2. Keep-gap: gap 0.60 s .. 1.073 s.
    let gapped = try cut(rippleDelete: false)
    grade.timeline = gapped
    let gapOut = directory.appending(path: "gap.mov")
    try await ProductionExport.run(source: source, grade: grade, destination: gapOut, preset: "high-def-video",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let gapSamples = try await decodeMonoSamples(from: gapOut)
    let gappedAsset = try await gapped.asset(from: source)
    let gappedTrack = try #require(try await gappedAsset.loadTracks(withMediaType: .audio).first)
    let fades = AudioEditing.boundaryFades(for: gappedTrack)
    let gapStart = try #require(fades.first?.timeRange.end)
    let gapEnd = try #require(fades.first(where: \.isFadeIn)?.timeRange.start)
    #expect(gapEnd > gapStart)
    try expectFade(at: gapStart, in: gapSamples, normalStep: normalStep)
    try expectFade(at: gapEnd, in: gapSamples, normalStep: normalStep)
    let midpoint = Int(((gapStart.seconds + gapEnd.seconds) * 24_000).rounded())
    #expect(abs(gapSamples[midpoint]) < 0.00001)
}

// MARK: - #8 Denoise (linked, smoothed, post-gain, quiet-speech safe)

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
    let lAmp = goertzelAmplitude(steady.map { stereoOut[2 * $0] }, frequency: 300.0, sampleRate: rate)
    let rAmp = goertzelAmplitude(steady.map { stereoOut[2 * $0 + 1] }, frequency: 300.0, sampleRate: rate)
    let diffDB = 20.0 * log10(lAmp / rAmp)
    #expect(abs(diffDB - 14.0) < 0.1, "Denoise shifted stereo balance to \(diffDB) dB (expected 14.0 dB)")

    // 2. 80 Hz tone at -36 dBFS: no waveform-riding distortion (was 1.1% THD).
    let amp36 = Float(pow(10.0, -36.0 / 20.0))
    let tone80 = (0..<frames).map { amp36 * Float(sin(2.0 * .pi * 80.0 * Double($0) / rate)) }
    let out80 = runProcessor(tone80, channels: 1, rate: rate, edits: edits)
    let thd80 = measureTHD(Array(out80[steady]), fundamental: 80.0, sampleRate: rate)
    #expect(thd80 < 0.001, "80 Hz tone at -36 dBFS THD was \(thd80 * 100)%, expected < 0.1%")

    // 3. Quiet speech at -42 dBFS must not be cut (was -4.7 dB loss).
    let amp42 = Float(pow(10.0, -42.0 / 20.0))
    let quietSpeech = (0..<frames).map { amp42 * Float(sin(2.0 * .pi * 300.0 * Double($0) / rate)) }
    let quietOut = runProcessor(quietSpeech, channels: 1, rate: rate, edits: edits)
    let quietGainDB = 20.0 * log10(goertzelAmplitude(Array(quietOut[steady]), frequency: 300.0, sampleRate: rate) / Double(amp42))
    #expect(quietGainDB > -0.5, "Quiet speech at -42 dBFS lost \(-quietGainDB) dB")

    // 4. True noise floor at -55 dBFS gets attenuated significantly during pauses.
    let amp55 = Float(pow(10.0, -55.0 / 20.0))
    let noise = (0..<frames).map { amp55 * Float(sin(2.0 * .pi * 1_000.0 * Double($0) / rate)) }
    let noiseOut = runProcessor(noise, channels: 1, rate: rate, edits: edits)
    let noiseGainDB = 20.0 * log10(goertzelAmplitude(Array(noiseOut[steady]), frequency: 1_000.0, sampleRate: rate) / Double(amp55))
    #expect(noiseGainDB < -10.0, "Background noise at -55 dBFS only dropped \(-noiseGainDB) dB")

    // 5. Post-gain placement: a -50 dBFS speech tone boosted by +20 dB normalization is untouched.
    let amp50 = Float(pow(10.0, -50.0 / 20.0))
    let veryQuiet = (0..<frames).map { amp50 * Float(sin(2.0 * .pi * 300.0 * Double($0) / rate)) }
    let postGainOut = runProcessor(veryQuiet, channels: 1, rate: rate, edits: edits, normalizedGain: 10.0) // +20 dB
    let postAmp = goertzelAmplitude(Array(postGainOut[steady]), frequency: 300.0, sampleRate: rate)
    let postLossDB = 20.0 * log10(postAmp / (Double(amp50) * 10.0))
    #expect(postLossDB > -0.5, "Post-gain speech was cut by \(-postLossDB) dB")
}

// MARK: - #9 Voice modes (phase-coherent mid/side, no 700 Hz notch)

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
        let l = goertzelAmplitude(steady.map { out[2 * $0] }, frequency: freq, sampleRate: rate)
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

// MARK: - #6 Parameter smoothing & #10 Live post-processing meters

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

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func playbackTapPublishesPostProcessingPeaks() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAudioMeter-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rate = 48_000.0
    let tone = (0..<Int(rate * 0.5)).map { Float(0.25 * sin(2 * .pi * 997.0 * Double($0) / rate)) }
    let url = directory.appending(path: "meter.wav")
    try writeMono(tone, to: url)
    let asset = AVURLAsset(url: url)
    // A reader drives the mix faster than real time, so the taps wait for their renderers.
    let playback = try #require(try await AudioEditing.playbackSession(for: asset, edits: AudioEdits(),
                                                                       waitsForRenderer: true))
    var edits = AudioEdits()
    edits.gainDB = 6
    playback.session.update(edits: edits)
    let rendered = try await decodeMonoSamples(from: asset, mix: playback.mix)
    let meter = try #require(playback.session.pollMeter())
    let peak = try #require(rendered.map(abs).max())
    #expect(abs(peak - 0.25 * Float(pow(10, 6.0 / 20))) < 0.001)
    #expect(abs(meter.leftPeak - peak) < 0.001)
    #expect(meter.rightPeak == meter.leftPeak)
    #expect(meter.channelCount == 1)
    #expect(playback.session.pollMeter() == nil)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func exportCompensatesChainLatencyAndKeepsDuration() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyLatency-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let video = directory.appending(path: "picture.mp4")
    try await writeTestVideo(to: video, frameCount: 60) { _ in (128, 128, 128) }
    let source = try await toneFixture(video: video, in: directory, frequency: 0, amplitude: 0, durationSeconds: 2.0,
                                       click: 48_000)

    // RNNoise (when packaged) and the limiter delay the chain; export must remove that delay.
    var grade = Grade()
    grade.audio.gainDB = -3
    grade.audio.noiseReduction = 0.01
    let output = directory.appending(path: "latency.mov")
    try await ProductionExport.run(source: source, grade: grade, destination: output, preset: "high-def-video",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let samples = try await decodeMonoSamples(from: output)
    let loudest = try #require(samples.indices.max { abs(samples[$0]) < abs(samples[$1]) })
    #expect(abs(loudest - 48_000) <= 1, "click exported at frame \(loudest)")
    #expect(abs(samples[loudest] - 0.5 * Float(pow(10, -3.0 / 20))) < 0.02)
    #expect(abs(samples.count - 96_000) <= 2, "exported \(samples.count) frames")
}

// MARK: - #12 Mono & Surround channel edge cases

@Test(.fastTest, .timeLimit(.minutes(1))) func monoHonoursMuteRightAndSurroundWeightsMatchBS1770() {
    let rate = 48_000.0
    let frames = 2_400
    let tone = (0..<frames).map { Float(0.2 * sin(2.0 * .pi * 440.0 * Double($0) / rate)) }

    var muteRight = AudioEdits()
    muteRight.rightMuted = true
    let outRight = runProcessor(tone, channels: 1, rate: rate, edits: muteRight)
    #expect((outRight.map(abs).max() ?? 1) == 0, "Mono source must honour rightMuted")

    var muteLeft = AudioEdits()
    muteLeft.leftMuted = true
    let outLeft = runProcessor(tone, channels: 1, rate: rate, edits: muteLeft)
    #expect((outLeft.map(abs).max() ?? 1) == 0, "Mono source must honour leftMuted")

    // Mono follows Left, as the inspector edits it: a Left override applies exactly as the same shared
    // setting does, and a Right-only override is ignored.
    var leftOnlyEQ = AudioEdits()
    leftOnlyEQ.setEQGain(12, for: .mid, channel: .left)
    var sharedEQ = AudioEdits()
    sharedEQ.setEQGain(12, for: .mid, channel: .both)
    var rightOnlyEQ = AudioEdits()
    rightOnlyEQ.setEQGain(12, for: .mid, channel: .right)
    let outMonoEQ = runProcessor(tone, channels: 1, rate: rate, edits: leftOnlyEQ, channelLabels: [kAudioChannelLabel_Mono])
    let outSharedEQ = runProcessor(tone, channels: 1, rate: rate, edits: sharedEQ)
    #expect(outMonoEQ == outSharedEQ, "Mono track must apply the inspector's Left EQ")
    #expect(outMonoEQ != runProcessor(tone, channels: 1, rate: rate, edits: AudioEdits()))
    let outRightOnly = runProcessor(tone, channels: 1, rate: rate, edits: rightOnlyEQ)
    let peakRightOnly = outRightOnly.dropFirst(400).map(abs).max() ?? 0
    #expect(abs(peakRightOnly - 0.2) < 0.015, "Mono track should ignore a Right-only EQ override")

    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_B
    #expect(AudioLoudnessMeter.weights(for: &layout, channelCount: 6) == [1, 1, 1.41, 1.41, 1, 0])
    let labels = AudioLoudnessMeter.labels(for: &layout, channelCount: 6)
    let centerAndSurround = tone.flatMap { sample -> [Float] in [0, 0, sample, 0, sample, 0] }
    var reduce = AudioEdits()
    reduce.voiceMode = .reduce
    let reduced = runProcessor(centerAndSurround, channels: 6, rate: rate, edits: reduce, channelLabels: labels)
    let surround = (1_200..<frames).map { reduced[6 * $0 + 2] }
    let center = (1_200..<frames).map { reduced[6 * $0 + 4] }
    #expect(abs((surround.map(abs).max() ?? 0) - 0.2) < 0.001)
    #expect((center.map(abs).max() ?? 1) < 0.08)

    var centerFirst = AudioChannelLayout()
    centerFirst.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_D
    let centerFirstLabels = AudioLoudnessMeter.labels(for: &centerFirst, channelCount: 6)
    #expect(centerFirstLabels?.first == kAudioChannelLabel_Center)
    let fronts = tone.flatMap { sample -> [Float] in [sample, sample, sample, 0, 0, 0] }
    let muted = runProcessor(fronts, channels: 6, rate: rate, edits: muteRight, channelLabels: centerFirstLabels)
    let mutedCenterPeak = (1_200..<frames).map { abs(muted[6 * $0]) }.max() ?? 0
    let mutedLeftPeak = (1_200..<frames).map { abs(muted[6 * $0 + 1]) }.max() ?? 0
    #expect((1_200..<frames).allSatisfy { muted[6 * $0 + 2] == 0 })
    #expect(mutedCenterPeak > 0.19)
    #expect(mutedLeftPeak > 0.19)

    // 5.1 BS.1770 channel weights: LFE (channel 3) has weight 0, surrounds (4, 5) have weight 1.41 (+1.49 dB).
    let longFrames = Int(rate * 1.5)
    var lfeOnly = [Float](repeating: 0, count: longFrames * 6)
    var frontLeft = [Float](repeating: 0, count: longFrames * 6)
    var surroundLeft = [Float](repeating: 0, count: longFrames * 6)
    for i in 0..<longFrames {
        let s = Float(0.5 * sin(2.0 * .pi * 997.0 * Double(i) / rate))
        lfeOnly[i * 6 + 3] = s
        frontLeft[i * 6 + 0] = s
        surroundLeft[i * 6 + 4] = s
    }
    #expect(measureLUFS(lfeOnly, channels: 6, rate: rate) == nil, "LFE channel must have 0 weight in BS.1770")
    let flLUFS = measureLUFS(frontLeft, channels: 6, rate: rate) ?? -999
    let lsLUFS = measureLUFS(surroundLeft, channels: 6, rate: rate) ?? -999
    let expectedBoost = 10.0 * log10(1.41)
    #expect(abs((lsLUFS - flLUFS) - expectedBoost) < 0.05, "Surround weight delta was \(lsLUFS - flLUFS) dB, expected \(expectedBoost) dB")
}

// MARK: - Helpers

private func toneFixture(video: URL, in directory: URL, frequency: Double, amplitude: Double,
                         durationSeconds: Double, click: Int? = nil) async throws -> URL {
    let audio = directory.appending(path: "tone.wav")
    var samples = (0..<Int(48_000 * durationSeconds)).map { frame in
        Float(amplitude * sin(2.0 * .pi * frequency * Double(frame) / 48_000.0))
    }
    if let click, samples.indices.contains(click) { samples[click] = 0.5 }
    try writeMono(samples, to: audio)
    let composition = AVMutableComposition()
    let timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: durationSeconds, preferredTimescale: 48_000))
    for (url, type): (URL, AVMediaType) in [(video, .video), (audio, .audio)] {
        let asset = AVURLAsset(url: url)
        let input = try #require(try await asset.loadTracks(withMediaType: type).first)
        let track = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        let srcDur = try await asset.load(.duration)
        let clamped = CMTimeRange(start: .zero, duration: min(timeRange.duration, srcDur))
        try track.insertTimeRange(clamped, of: input, at: .zero)
    }
    let writer = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    let source = directory.appending(path: "tone-fixture.mov")
    writer.outputURL = source
    writer.outputFileType = .mov
    await writer.export()
    guard writer.status == .completed else { throw writer.error ?? LuttyError.message("Could not create tone fixture.") }
    return source
}

private func writeMono(_ samples: [Float], to url: URL) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.floatChannelData)[0]
    samples.withUnsafeBufferPointer {
        if let data = $0.baseAddress { channel.update(from: data, count: $0.count) }
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
}

private func expectFade(at time: CMTime, in samples: [Float], normalStep: Float) throws {
    let edge = Int((time.seconds * 48_000).rounded())
    try #require(edge >= 961 && edge + 960 < samples.count)
    let nearby = (edge - 960)..<(edge + 960)
    let maxStep = nearby.map { abs(samples[$0] - samples[$0 - 1]) }.max() ?? 1
    #expect(maxStep < normalStep * 1.25, "Fade discontinuity at \(time.seconds) s: \(maxStep)")
    let peakAtEdge = samples[(edge - 12)...(edge + 12)].map(abs).max() ?? 1
    #expect(peakAtEdge < 0.007, "Expected the fade to reach silence at \(time.seconds) s, peak \(peakAtEdge)")
    #expect((samples[nearby].map(abs).max() ?? 0) > 0.10)
}

private func expectCrossfade(at time: CMTime, in samples: [Float], normalStep: Float) throws {
    let edge = Int((time.seconds * 48_000).rounded())
    try #require(edge >= 961 && edge + 960 < samples.count)
    let nearby = (edge - 960)..<(edge + 960)
    let maxStep = nearby.map { abs(samples[$0] - samples[$0 - 1]) }.max() ?? 1
    // Two overlapping equal-power legs of the same tone add up to at most √2 of its slope.
    #expect(maxStep < normalStep * 1.5, "Crossfade discontinuity at \(time.seconds) s: \(maxStep)")
    let peakAtEdge = samples[(edge - 12)...(edge + 12)].map(abs).max() ?? 0
    #expect(peakAtEdge > 0.03, "Expected overlapping sound at \(time.seconds) s, peak \(peakAtEdge)")
}

private func decodeMonoSamples(from url: URL) async throws -> [Float] {
    try await decodeMonoSamples(from: AVURLAsset(url: url))
}

private func decodeMonoSamples(from asset: AVAsset, mix: AVAudioMix? = nil) async throws -> [Float] {
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let reader = try AVAssetReader(asset: asset)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let output: AVAssetReaderOutput
    if let mix {
        let mixed = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        mixed.audioMix = mix
        output = mixed
    } else {
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    }
    reader.add(output)
    try #require(reader.startReading())
    var result: [Float] = []
    while let sample = output.copyNextSampleBuffer() {
        // Place each buffer by its own rate; this helper reads the first channel only.
        let rate = sample.formatDescription.flatMap {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate
        } ?? 48_000
        try sample.withAudioBufferList { buffers, _ in
            guard let first = buffers.first, let ptr = first.mData?.assumingMemoryBound(to: Float.self) else { return }
            let channels = max(1, Int(first.mNumberChannels))
            let frames = min(sample.numSamples, Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            let start = Int((sample.presentationTimeStamp.seconds * rate).rounded())
            if start > result.count { result.append(contentsOf: repeatElement(0, count: start - result.count)) }
            let overlap = max(0, result.count - start)
            if frames > overlap {
                result.reserveCapacity(result.count + frames - overlap)
                for i in overlap..<frames { result.append(ptr[i * channels]) }
            }
        }
    }
    if let error = reader.error { throw error }
    return result
}
