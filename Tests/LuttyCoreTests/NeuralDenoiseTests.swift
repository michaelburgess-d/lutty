import AudioToolbox
import Foundation
import LuttyTestSupport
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

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NeuralDenoiseTests {
    @Test(arguments: [(16_000.0, 1), (44_100.0, 2), (48_000.0, 2), (96_000.0, 1)])
    func neuralDenoiseReducesNoiseFloorAndPreservesSpeech(sampleRate: Double, channels: Int) {
        let fixture = makeNoisySpeechFixture(sampleRate: sampleRate, channels: channels)
        func reduction(_ output: [Float], _ channel: Int, in range: Range<Int>) -> Double {
            db(rmsLevel(fixture.mixed[channel], range: range)) - db(rmsLevel(output, range: range))
        }
        func speechDrift(_ output: [Float], _ channel: Int) -> Double {
            abs(db(rmsLevel(output, range: fixture.speechRange))
                - db(rmsLevel(fixture.cleanSpeech[channel], range: fixture.speechRange)))
        }
        let plain = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: channels, amount: 1)
        if sampleRate == 48_000 { #expect(plain.latencyFrames == 1_440) }
        if sampleRate == 44_100 { #expect(plain.latencyFrames == 1_390) }
        let output = denoiseAligned(plain, planar: fixture.mixed)
        for channel in 0..<channels {
            let before = reduction(output[channel], channel, in: fixture.preNoiseRange)
            let after = reduction(output[channel], channel, in: fixture.postNoiseRange)
            #expect(before >= 10, "Noise before the speech fell by only \(before) dB in channel \(channel)")
            #expect(after >= 10, "Noise after the speech fell by only \(after) dB in channel \(channel)")
            #expect(speechDrift(output[channel], channel) <= 1.5)
        }

        // The voice gate removes what is left between words, and still lets speech through.
        if sampleRate == 48_000 {
            let gate = AudioNeuralDenoiser(
                sampleRate: sampleRate, channelCount: channels, amount: 1,
                vadGate: .init(threshold: 0.5, floorGain: 0, attackSeconds: 0.005, holdSeconds: 0.08, releaseSeconds: 0.10)
            )
            let gated = denoiseAligned(gate, planar: fixture.mixed)
            for channel in 0..<channels {
                let after = reduction(output[channel], channel, in: fixture.postNoiseRange)
                let silenced = reduction(gated[channel], channel, in: fixture.postNoiseRange)
                #expect(silenced >= 20 && silenced >= after + 6, "The gate removed \(silenced) dB, without it \(after) dB")
                #expect(speechDrift(gated[channel], channel) <= 1.5)
            }
        }

        // Silence stays silent, and a broken sample does not spoil the sound around it.
        plain.reset()
        var input = Array(repeating: [Float](repeating: 0, count: Int(sampleRate * 0.15)), count: channels)
        let loudest = plain.processPlanar(input).joined().map(abs).max() ?? 1
        #expect(loudest < 1e-6)
        input[0][100] = .nan
        input[0][200] = .infinity
        input[0][300] = -.infinity
        let allFinite = plain.processPlanar(input).joined().allSatisfy(\.isFinite)
        #expect(allFinite)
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

        // Turned on part-way through, it first plays out the dry sound it still holds.
        denoiser.reset()
        _ = denoiser.processPlanar(input)
        denoiser.amount = 1
        let noise = (0..<channels).map { _ in rng.whiteNoise(count: frames, rmsDBFS: -16) }
        let turnedOn = denoiser.processPlanar(noise)
        let wet = AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: channels).processPlanar(noise)
        for c in 0..<channels {
            #expect(turnedOn[c].prefix(latency).elementsEqual(input[c].suffix(latency)))
            #expect(turnedOn[c].dropFirst(latency).elementsEqual(wet[c].dropFirst(latency)))
        }
    }

    @Test func chunkSizeInvarianceResetAndWetDryBlendingFast() {
        let sampleRate = 48_000.0
        let total = 9_600 // 0.2 s @ 48 kHz (20 RNNoise frames)
        let fixture = makeNoisySpeechFixture(sampleRate: sampleRate, channels: 2)
        let stereo = fixture.mixed.map { Array($0.prefix(total)) }
        let mono = [stereo[0]]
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

        // Each channel sounds as it would on its own, in either buffer layout the system may use.
        let expected = stereo.map { AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 1).processPlanar([$0])[0] }
        func bothChannelsMatch(_ output: [[Float]]) -> Bool {
            zip(output, expected).allSatisfy { channel, alone in zip(channel, alone).allSatisfy { abs($0 - $1) <= 1e-6 } }
        }
        #expect(expected[0] != expected[1])
        #expect(bothChannelsMatch(AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2).processPlanar(stereo)))

        var interleaved = (0..<total).flatMap { [stereo[0][$0], stereo[1][$0]] }
        interleaved.withUnsafeMutableBytes { raw in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2).process(list, frames: total)
        }
        #expect(bothChannelsMatch((0..<2).map { channel in (0..<total).map { interleaved[2 * $0 + channel] } }))

        var left = stereo[0], right = stereo[1]
        left.withUnsafeMutableBytes { rawLeft in
            right.withUnsafeMutableBytes { rawRight in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rawLeft.count), mData: rawLeft.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rawRight.count), mData: rawRight.baseAddress)
                AudioNeuralDenoiser(sampleRate: sampleRate, channelCount: 2).process(list, frames: total)
            }
        }
        #expect(bothChannelsMatch([left, right]))
    }
}
