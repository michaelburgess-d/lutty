import AudioToolbox
import Foundation
import Testing
@testable import LuttyCore

private struct SeededNoise {
    private var state: UInt64

    init(seed: UInt64 = 0x5EED_1234_ABCD_EF01) {
        self.state = seed == 0 ? 1 : seed
    }

    mutating func nextUniform() -> Double {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        let value = state &* 0x2545F4914F6CDD1D
        // Map top 53 bits to [-1, 1)
        return (Double(value >> 11) / Double(1 << 53)) * 2.0 - 1.0
    }

    /// Generates white noise with target RMS level in dBFS (e.g. -30 dBFS).
    mutating func whiteNoise(count: Int, rmsDBFS: Double) -> [Float] {
        let targetRMS = pow(10.0, rmsDBFS / 20.0)
        // Uniform [-1, 1] has RMS = 1 / sqrt(3)
        let scale = targetRMS * sqrt(3.0)
        return (0..<count).map { _ in Float(nextUniform() * scale) }
    }
}

private struct NoisySpeechFixture: Sendable {
    let mixed: [[Float]]
    let cleanSpeech: [[Float]]
    let preNoiseRange: Range<Int>
    let speechRange: Range<Int>
    let postNoiseRange: Range<Int>

    func prefixChannels(_ count: Int) -> NoisySpeechFixture {
        NoisySpeechFixture(
            mixed: Array(mixed.prefix(count)),
            cleanSpeech: Array(cleanSpeech.prefix(count)),
            preNoiseRange: preNoiseRange,
            speechRange: speechRange,
            postNoiseRange: postNoiseRange
        )
    }
}

/// Synthesizes a voiced speech-like signal (harmonic glottal source shaped by vowel formants
/// with gentle F0 prosody) at ~-14 dBFS RMS so RNNoise's voice detector recognizes it as speech.
private func makeSpeechLikeSignal(sampleRate: Double, frameCount: Int) -> [Float] {
    var samples = [Float](repeating: 0, count: frameCount)
    var phase = 0.0
    // Typical voiced vowel formants (F1, F2, F3) with bandwidths and weights.
    let formants: [(freq: Double, bw: Double, weight: Double)] = [
        (550.0, 90.0, 1.00),
        (1_550.0, 140.0, 0.70),
        (2_550.0, 200.0, 0.35),
    ]
    // Natural glottal harmonic comb (1...24) shaped by F1/F2/F3 so RNNoise's pitch/VAD recognizes speech.
    // Computed once per process via `NeuralDenoiseFixtures.stereo48k/stereo44k`.
    let harmonics = 1...24
    let fadeFrames = max(1, Int(0.01 * sampleRate))
    let invSampleRate = 1.0 / sampleRate
    let twoPi = 2.0 * Double.pi
    let nyquistGuard = sampleRate * 0.45

    for i in 0..<frameCount {
        let t = Double(i) * invSampleRate
        // Subtle pitch modulation (145 Hz +/- 15 Hz) like natural speech prosody.
        let f0 = 145.0 + 15.0 * sin(twoPi * 1.7 * t)
        phase += twoPi * f0 * invSampleRate
        if phase > twoPi { phase -= twoPi }

        var sum = 0.0
        for h in harmonics {
            let dh = Double(h)
            let freq = dh * f0
            if freq >= nyquistGuard { break }
            var spectralGain = 0.0
            for formant in formants {
                let d = (freq - formant.freq) / formant.bw
                spectralGain += formant.weight / (1.0 + d * d)
            }
            // Natural glottal roll-off (~-6 dB/oct)
            let glottal = 1.0 / dh
            sum += glottal * spectralGain * sin(dh * phase)
        }
        // Gentle 10 ms fade-in/fade-out at boundaries.
        var env = 1.0
        if i < fadeFrames {
            env = 0.5 * (1.0 - cos(.pi * Double(i) / Double(fadeFrames)))
        } else if i >= frameCount - fadeFrames {
            let rem = frameCount - 1 - i
            env = 0.5 * (1.0 - cos(.pi * Double(rem) / Double(fadeFrames)))
        }
        samples[i] = Float(sum * env)
    }

    // Normalize active core to -14 dBFS RMS.
    let rms = rmsLevel(samples)
    let target = pow(10.0, -14.0 / 20.0)
    if rms > 0 {
        let gain = Float(target / rms)
        for i in samples.indices { samples[i] *= gain }
    }
    return samples
}

private func rmsLevel(_ samples: [Float], range: Range<Int>? = nil) -> Double {
    let slice = range.map { samples[$0] } ?? samples[...]
    guard !slice.isEmpty else { return 0 }
    var sumSq = 0.0
    for s in slice {
        let v = Double(s)
        sumSq += v * v
    }
    return sqrt(sumSq / Double(slice.count))
}

private func db(_ value: Double) -> Double {
    20.0 * log10(max(value, 1e-12))
}

/// Runs planar audio through `denoiser` with trailing zero flush and removes `latencyFrames`
/// so output indices align 1:1 with input indices.
private func denoiseAligned(_ denoiser: AudioNeuralDenoiser, planar: [[Float]]) -> [[Float]] {
    let frames = planar[0].count
    let latency = denoiser.latencyFrames
    let padded = planar.map { $0 + [Float](repeating: 0, count: latency) }
    let processed = denoiser.processPlanar(padded)
    return processed.map { Array($0[latency..<(latency + frames)]) }
}

private func makeNoisySpeechFixture(sampleRate: Double, channels: Int) -> NoisySpeechFixture {
    // Compact 0.90 s fixture: 0.22 s pre-noise, 0.36 s voiced speech, 0.32 s post-noise
    // (long enough for RNNoise noise-floor convergence, VAD speech settle, and 0.18 s VAD gate hold+release).
    let preFrames = Int(sampleRate * 0.22)
    let speechFrames = Int(sampleRate * 0.36)
    let postFrames = Int(sampleRate * 0.32)
    let total = preFrames + speechFrames + postFrames
    let speech = makeSpeechLikeSignal(sampleRate: sampleRate, frameCount: speechFrames)

    var rng = SeededNoise(seed: 0xA11CE_CAFE_0001)
    var mixed: [[Float]] = []
    var clean: [[Float]] = []
    for c in 0..<channels {
        let noise = rng.whiteNoise(count: total, rmsDBFS: -30.0)
        var cleanCh = [Float](repeating: 0, count: total)
        var mixedCh = noise
        let channelScale: Float = (channels > 1 && c == 1) ? 0.85 : 1.0
        for i in 0..<speechFrames {
            let s = speech[i] * channelScale
            cleanCh[preFrames + i] = s
            mixedCh[preFrames + i] += s
        }
        mixed.append(mixedCh)
        clean.append(cleanCh)
    }

    let preRange = Int(sampleRate * 0.10)..<Int(sampleRate * 0.21)
    let speechRange = (preFrames + Int(sampleRate * 0.12))..<(preFrames + Int(sampleRate * 0.32))
    let postRange = (preFrames + speechFrames + Int(sampleRate * 0.22))..<(total - Int(sampleRate * 0.02))
    return NoisySpeechFixture(
        mixed: mixed,
        cleanSpeech: clean,
        preNoiseRange: preRange,
        speechRange: speechRange,
        postNoiseRange: postRange
    )
}

private enum NeuralDenoiseFixtures {
    static let stereo48k = makeNoisySpeechFixture(sampleRate: 48_000.0, channels: 2)
    static let stereo44k = makeNoisySpeechFixture(sampleRate: 44_100.0, channels: 2)

    static func cached(sampleRate: Double, channels: Int) -> NoisySpeechFixture {
        if sampleRate == 48_000.0 && channels <= 2 {
            return channels == 2 ? stereo48k : stereo48k.prefixChannels(channels)
        }
        if sampleRate == 44_100.0 && channels <= 2 {
            return channels == 2 ? stereo44k : stereo44k.prefixChannels(channels)
        }
        return makeNoisySpeechFixture(sampleRate: sampleRate, channels: channels)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NeuralDenoiseTests {
    @Test(arguments: [
        (48_000.0, 1),
        (48_000.0, 2),
        (44_100.0, 1),
        (44_100.0, 2),
    ])
    func neuralDenoiseReducesNoiseFloorAndPreservesSpeech(sampleRate: Double, channels: Int) {
        let fixture = NeuralDenoiseFixtures.cached(sampleRate: sampleRate, channels: channels)
        let denoiser = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: channels, amount: 1.0)
        #expect(denoiser.latencyFrames == (sampleRate == 48_000 ? 1_440 : 1_390))

        let output = denoiseAligned(denoiser, planar: fixture.mixed)
        for c in 0..<channels {
            let isFinite = output[c].allSatisfy(\.isFinite)
            #expect(isFinite)

            let inPreDB = db(rmsLevel(fixture.mixed[c], range: fixture.preNoiseRange))
            let outPreDB = db(rmsLevel(output[c], range: fixture.preNoiseRange))
            let preReductionDB = inPreDB - outPreDB

            let inPostDB = db(rmsLevel(fixture.mixed[c], range: fixture.postNoiseRange))
            let outPostDB = db(rmsLevel(output[c], range: fixture.postNoiseRange))
            let postReductionDB = inPostDB - outPostDB

            let cleanSpeechDB = db(rmsLevel(fixture.cleanSpeech[c], range: fixture.speechRange))
            let outSpeechDB = db(rmsLevel(output[c], range: fixture.speechRange))
            let speechDeltaDB = abs(outSpeechDB - cleanSpeechDB)

            #expect(preReductionDB >= 10.0, "Pre-speech noise reduction was \(preReductionDB) dB at \(sampleRate) Hz ch \(c)")
            #expect(postReductionDB >= 10.0, "Post-speech noise reduction was \(postReductionDB) dB at \(sampleRate) Hz ch \(c)")
            #expect(speechDeltaDB <= 1.5, "Speech level drifted by \(speechDeltaDB) dB at \(sampleRate) Hz ch \(c)")
        }
    }

    @Test(arguments: [
        (48_000.0, 1),
        (48_000.0, 2),
        (44_100.0, 1),
        (44_100.0, 2),
    ])
    func amountZeroIsBitIdenticalPassthroughAfterLatency(sampleRate: Double, channels: Int) {
        let frames = Int(sampleRate * 0.25)
        var rng = SeededNoise(seed: 0xDEAD_BEEF_1234)
        var input = (0..<channels).map { _ in rng.whiteNoise(count: frames, rmsDBFS: -12.0) }
        for channel in input.indices {
            input[channel][0] = -0.0
            input[channel][1] = Float(bitPattern: 0x7FC0_0123)
            input[channel][2] = .infinity
        }

        let denoiser = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: channels, amount: 0.0)
        let latency = denoiser.latencyFrames
        let padded = input.map { $0 + [Float](repeating: 0, count: latency) }

        // Stream through irregular chunk sizes to verify buffering invariance too.
        var output = padded.map { [Float](repeating: 0, count: $0.count) }
        let chunkSizes = [137, 512, 480, 1024, 73]
        var offset = 0
        var chunkIndex = 0
        let total = padded[0].count
        while offset < total {
            let count = min(chunkSizes[chunkIndex % chunkSizes.count], total - offset)
            let subIn = padded.map { Array($0[offset..<(offset + count)]) }
            let subOut = denoiser.processPlanar(subIn)
            for c in 0..<channels {
                for i in 0..<count {
                    output[c][offset + i] = subOut[c][i]
                }
            }
            offset += count
            chunkIndex += 1
        }

        for c in 0..<channels {
            let firstMismatch = (0..<frames).first {
                output[c][latency + $0].bitPattern != input[c][$0].bitPattern
            }
            #expect(firstMismatch == nil, "Bypass changed channel \(c) at \(sampleRate) Hz")
        }
    }

    @Test(arguments: [
        (48_000.0, 1),
        (48_000.0, 2),
        (44_100.0, 1),
        (44_100.0, 2),
    ])
    func silenceAndNonFiniteInputProduceNoNaNs(sampleRate: Double, channels: Int) {
        let frames = Int(sampleRate * 0.15)
        let silence = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
        let denoiser = AudioNeuralDenoiser(
            sampleRate: sampleRate,
            channelCount: channels,
            amount: 1.0,
            vadGate: .init(threshold: 0.5, floorGain: 0.0)
        )
        let silentOut = denoiser.processPlanar(silence)
        for c in 0..<channels {
            let isFinite = silentOut[c].allSatisfy(\.isFinite)
            #expect(isFinite)
            let maxAbs = silentOut[c].map(abs).max() ?? 0
            #expect(maxAbs < 1e-6)
        }

        // Inject NaN / Inf and confirm output stays finite and recovers cleanly.
        var dirty = silence
        dirty[0][100] = .nan
        dirty[0][200] = .infinity
        dirty[0][300] = -.infinity
        let dirtyOut = denoiser.processPlanar(dirty)
        for c in 0..<channels {
            let isFinite = dirtyOut[c].allSatisfy(\.isFinite)
            #expect(isFinite)
        }
    }

    @Test func chunkSizeInvarianceResetAndWetDryBlendingFast() {
        let sampleRate = 48_000.0
        let total = 9_600 // 0.2 s @ 48 kHz (20 RNNoise frames)
        let mono = [Array(NeuralDenoiseFixtures.stereo48k.mixed[0].prefix(total))]
        let denoiser = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 1, amount: 0.75)
        let fullOut = denoiser.processPlanar(mono)

        denoiser.reset()
        var streamed = [Float](repeating: 0, count: total)
        let chunks = [1, 13, 128, 480, 513, 1500]
        var offset = 0
        var idx = 0
        while offset < total {
            let n = min(chunks[idx % chunks.count], total - offset)
            let out = denoiser.processPlanar([Array(mono[0][offset..<(offset + n)])])
            for i in 0..<n { streamed[offset + i] = out[0][i] }
            offset += n
            idx += 1
        }
        var maxDiff: Float = 0
        for i in 0..<total {
            maxDiff = max(maxDiff, abs(fullOut[0][i] - streamed[i]))
        }
        #expect(maxDiff < 1e-6, "Chunked vs monolithic diverged by \(maxDiff)")

        let wet = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 1).processPlanar(mono)
        let dry = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 1, amount: 0).processPlanar(mono)
        let firstMismatch = (0..<total).first { i in
            abs(fullOut[0][i] - (0.25 * dry[0][i] + 0.75 * wet[0][i])) > 1e-6
        }
        #expect(firstMismatch == nil, "Incorrect wet/dry mix at \(sampleRate) Hz")
    }

    @Test func vadGateAttenuatesNonSpeechAndPreservesSpeech() {
        let sampleRate = 48_000.0
        let fixture = NeuralDenoiseFixtures.cached(sampleRate: sampleRate, channels: 1)
        let gated = AudioNeuralDenoiser(
            sampleRate: sampleRate,
            channelCount: 1,
            amount: 1.0,
            vadGate: .init(threshold: 0.5, floorGain: 0.0, attackSeconds: 0.005, holdSeconds: 0.08, releaseSeconds: 0.10)
        )
        let output = denoiseAligned(gated, planar: fixture.mixed)

        let inPostDB = db(rmsLevel(fixture.mixed[0], range: fixture.postNoiseRange))
        let outPostDB = db(rmsLevel(output[0], range: fixture.postNoiseRange))
        #expect(inPostDB - outPostDB >= 20.0)

        let ungated = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 1)
        let ungatedOutput = denoiseAligned(ungated, planar: fixture.mixed)
        let ungatedPostDB = db(rmsLevel(ungatedOutput[0], range: fixture.postNoiseRange))
        #expect(ungatedPostDB - outPostDB >= 6.0)

        let cleanSpeechDB = db(rmsLevel(fixture.cleanSpeech[0], range: fixture.speechRange))
        let outSpeechDB = db(rmsLevel(output[0], range: fixture.speechRange))
        #expect(abs(outSpeechDB - cleanSpeechDB) <= 1.5)
    }

    @Test func audioBufferListPlanarAndInterleavedMatch() {
        let sampleRate = 44_100.0
        let frames = 4_410
        var rng = SeededNoise(seed: 0x1234_5678)
        let left = rng.whiteNoise(count: frames, rmsDBFS: -20.0)
        let right = rng.whiteNoise(count: frames, rmsDBFS: -20.0)

        let ref = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2, amount: 1.0)
        let expected = ref.processPlanar([left, right])

        // Interleaved AudioBufferList
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[2 * i] = left[i]
            interleaved[2 * i + 1] = right[i]
        }
        let interDenoiser = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2, amount: 1.0)
        interleaved.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(raw.count),
                    mData: raw.baseAddress
                )
            )
            withUnsafeMutablePointer(to: &list) { ptr in
                interDenoiser.process(UnsafeMutableAudioBufferListPointer(ptr), frames: frames)
            }
        }
        for i in 0..<frames {
            #expect(interleaved[2 * i] == expected[0][i])
            #expect(interleaved[2 * i + 1] == expected[1][i])
        }

        // Planar AudioBufferList
        var planarL = left
        var planarR = right
        let planarDenoiser = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2, amount: 1.0)
        planarL.withUnsafeMutableBytes { rawL in
            planarR.withUnsafeMutableBytes { rawR in
                let listPtr = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(listPtr.unsafeMutablePointer) }
                listPtr[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rawL.count), mData: rawL.baseAddress)
                listPtr[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rawR.count), mData: rawR.baseAddress)
                planarDenoiser.process(listPtr, frames: frames)
            }
        }
        for i in 0..<frames {
            #expect(planarL[i] == expected[0][i])
            #expect(planarR[i] == expected[1][i])
        }
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func neuralDenoiseReprimesWithoutDroppingDelayedDryAudio(sampleRate: Double) {
        let channels = 3
        let processor = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: channels, amount: 0)
        let reference = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: channels)
        let delayedSamples = processor.latencyFrames * channels
        let samples = delayedSamples + 1100 * channels
        var noise = SeededNoise()
        let first = noise.whiteNoise(count: samples, rmsDBFS: -16)
        let second = noise.whiteNoise(count: samples, rmsDBFS: -16)

        _ = processor.processInterleaved(first)
        processor.amount = 1
        let output = processor.processInterleaved(second)
        let expectedWet = reference.processInterleaved(second)

        #expect(output.prefix(delayedSamples).elementsEqual(first.suffix(delayedSamples)))
        #expect(output.dropFirst(delayedSamples).elementsEqual(expectedWet.dropFirst(delayedSamples)))
    }
}

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct NeuralDenoiseMediaTests {
    @Test func chunkSizeInvarianceResetAndWetDryBlending() {
        for sampleRate in [48_000.0, 44_100.0] {
            let fixture = NeuralDenoiseFixtures.cached(sampleRate: sampleRate, channels: 2)
            let denoiserA = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2, amount: 0.75)
            let fullOut = denoiserA.processPlanar(fixture.mixed)

            // Reset and stream in irregular chunks; output must match single-call output.
            denoiserA.reset()
            var streamed = fixture.mixed.map { [Float](repeating: 0, count: $0.count) }
            let chunks = [1, 13, 128, 480, 513, 1500]
            var offset = 0
            var idx = 0
            let total = fixture.mixed[0].count
            while offset < total {
                let n = min(chunks[idx % chunks.count], total - offset)
                let slice = fixture.mixed.map { Array($0[offset..<(offset + n)]) }
                let out = denoiserA.processPlanar(slice)
                for c in 0..<2 {
                    for i in 0..<n { streamed[c][offset + i] = out[c][i] }
                }
                offset += n
                idx += 1
            }
            for c in 0..<2 {
                var maxDiff: Float = 0
                for i in 0..<total {
                    maxDiff = max(maxDiff, abs(fullOut[c][i] - streamed[c][i]))
                }
                #expect(maxDiff < 1e-6, "Chunked vs monolithic diverged by \(maxDiff) at \(sampleRate) Hz")
            }

            let wet = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2).processPlanar(fixture.mixed)
            let dry = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2, amount: 0).processPlanar(fixture.mixed)
            for c in 0..<2 {
                let firstMismatch = (0..<total).first { i in
                    abs(fullOut[c][i] - (0.25 * dry[c][i] + 0.75 * wet[c][i])) > 1e-6
                }
                #expect(firstMismatch == nil, "Incorrect wet/dry mix at \(sampleRate) Hz")
            }
        }
    }

    @Test func worksAtAdditionalSampleRates() {
        for sampleRate in [16_000.0, 96_000.0] {
            let fixture = makeNoisySpeechFixture(sampleRate: sampleRate, channels: 1)
            let denoiser = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 1, amount: 1.0)
            let out = denoiseAligned(denoiser, planar: fixture.mixed)
            let isFinite = out[0].allSatisfy(\.isFinite)
            #expect(isFinite)
            let inNoiseDB = db(rmsLevel(fixture.mixed[0], range: fixture.preNoiseRange))
            let outNoiseDB = db(rmsLevel(out[0], range: fixture.preNoiseRange))
            #expect(inNoiseDB - outNoiseDB >= 10.0)
        }
    }

    @Test func denoisingUsesIndependentChannelHistory() {
        let rate = 44_100.0
        let fixture = makeNoisySpeechFixture(sampleRate: rate, channels: 3)
        let surround = AudioNeuralDenoiser(sampleRate: rate, channelCount: 3)
        let output = surround.processPlanar(fixture.mixed)

        for channel in output.indices {
            let mono = AudioNeuralDenoiser(sampleRate: rate, channelCount: 1)
            let expected = mono.processPlanar([fixture.mixed[channel]])[0]
            let firstMismatch = expected.indices.first { abs(output[channel][$0] - expected[$0]) > 1e-6 }
            #expect(firstMismatch == nil, "Channel \(channel) differs from its mono reference")
        }
    }
}
