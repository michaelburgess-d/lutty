import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

/// Processes `input` in 480-frame blocks. With `flush`, a latency of silence follows, as export
/// appends, so the output also holds the chain's delayed tail.
private func process(_ input: [Float], channels: Int, edits: AudioEdits, gain: Double = 1,
                     ceilingDB: Double = AudioTruePeak.defaultCeilingDB,
                     engines: AudioProcessor.Engines = .basic, flush: Bool = false) -> (output: [Float], latency: Int) {
    var processor = AudioProcessor(edits: edits, rate: 48_000, channels: channels, normalizedGain: gain,
                                   ceilingDB: ceilingDB, engines: engines)
    var output = input + [Float](repeating: 0, count: flush ? processor.latencyFrames * channels : 0)
    // Feed blocks of 480 frames, as a render callback would.
    let block = 480
    output.withUnsafeMutableBufferPointer { samples in
        var offset = 0
        let frames = samples.count / channels
        while offset < frames {
            let count = min(block, frames - offset)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(channels), mDataByteSize: UInt32(count * channels * 4),
                mData: UnsafeMutableRawPointer(samples.baseAddress! + offset * channels)))
            withUnsafeMutablePointer(to: &list) {
                processor.process(UnsafeMutableAudioBufferListPointer($0), frames: count)
            }
            offset += count
        }
    }
    return (output, processor.latencyFrames)
}

private func rms(_ samples: ArraySlice<Float>) -> Double {
    sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count)))
}

private func sine48k(frames: Int, frequency: Double, amplitude: Double = 1, phase: Double = 0) -> [Float] {
    let step = 2 * Double.pi * frequency / 48_000
    return (0..<frames).map { Float(amplitude * sin(step * Double($0) + phase)) }
}

// MARK: True peak

@Test(.fastTest, .timeLimit(.minutes(1))) func limiterHoldsTheTruePeakCeilingNotJustSamplePeaks() {
    // A quarter-rate sine at 45° phase has sample peaks 3.01 dB below its true peak, and the meter has to see it.
    // It over-reads slightly at high frequencies.
    let sine = sine48k(frames: 24_000, frequency: 12_000, phase: .pi / 4)
    #expect(abs(20 * log10(Double(sine.map(abs).max() ?? 0)) + 3.01) < 0.01)
    let unlimited = AudioTruePeak.measureDBTP(interleaved: sine, channels: 1)
    #expect(unlimited > -0.05 && unlimited < 0.2, "fs/4 sine read \(unlimited) dBTP")
    let low = sine48k(frames: 9_600, frequency: 997, amplitude: 0.5)
    #expect(abs(AudioTruePeak.measureDBTP(interleaved: low, channels: 1) - 20 * log10(0.5)) < 0.02)
    #expect(AudioTruePeak.measureDBTP(interleaved: [Float](repeating: 0, count: 100), channels: 1) == -.infinity)

    // +6 dB of gain drives it to +6 dBTP. The chain is flushed as export flushes it, so the abrupt end
    // is limited and measured too.
    var edits = AudioEdits()
    edits.gainDB = 6
    for ceiling in [AudioTruePeak.defaultCeilingDB, AudioTruePeak.lowRateAACCeilingDB] {
        let (output, latency) = process(sine, channels: 1, edits: edits, ceilingDB: ceiling, flush: true)
        let settled = Array(output[(latency + 4_800)...])
        let measured = AudioTruePeak.measureDBTP(interleaved: settled, channels: 1)
        #expect(measured <= ceiling + 0.01, "Limited fs/4 sine reached \(measured) dBTP above \(ceiling)")
        #expect(measured > ceiling - 0.3, "Limiter over-attenuated to \(measured) dBTP")
        // An independent 8× windowed-sinc reading of the same output.
        let reference = referenceTruePeakDB(settled, channels: 1)
        #expect(reference <= ceiling + 0.05, "Reference meter read \(reference) dBTP above \(ceiling)")
    }

    // A full-scale noise burst after silence, as a clap would be.
    var noise = TestNoise(seed: 42)
    let burst = (0..<14_400).map { index -> Float in
        (4_800..<5_280).contains(index) ? Float(noise.next()) : 0
    }
    let values = burst[4_800..<5_280]
    #expect(abs(values.reduce(0, +) / Float(values.count)) < 0.1, "noise should be centred")
    #expect((values.max() ?? 0) > 0.9 && (values.min() ?? 0) < -0.9 && values.allSatisfy { abs($0) <= 1 })
    var hot = AudioEdits()
    hot.gainDB = 9
    let limited = process(burst, channels: 1, edits: hot, flush: true).output
    #expect(AudioTruePeak.measureDBTP(interleaved: limited, channels: 1) <= AudioTruePeak.defaultCeilingDB + 0.01)
    // Annex 2's 4× interpolator reads broadband noise about 0.2 dB below an 8× reference, on the
    // input as well. Limiting must not widen that gap: no peak may hide between Annex 2's phases.
    let annex2 = AudioTruePeak.measureDBTP(interleaved: limited, channels: 1)
    let independent = referenceTruePeakDB(limited, channels: 1)
    let inherent = referenceTruePeakDB(burst, channels: 1) - AudioTruePeak.measureDBTP(interleaved: burst, channels: 1)
    #expect(inherent >= 0 && inherent < 0.5)
    #expect(independent - annex2 <= inherent + 0.05,
            "8× reference read \(independent) dBTP against Annex 2's \(annex2) dBTP")
}

// MARK: Topology and engines

@Test(.fastTest, .timeLimit(.minutes(1)), .enabled(if: AudioNeuralDenoiser.isModelAvailable))
func neuralDenoiseKeepsLatencyAlignedAndSuppressesSteadyNoise() {
    var edits = AudioEdits()
    edits.noiseReduction = 0.01
    var impulse = [Float](repeating: 0, count: 24_000)
    impulse[6_000] = 0.5
    let (aligned, latency) = process(impulse, channels: 1, edits: edits, engines: .automatic)
    let limiter = LookAheadLimiter(rate: 48_000, channels: 1).delayLength
    #expect(latency == AudioNeuralDenoiser(sampleRate: 48_000, channelCount: 1).latencyFrames + limiter)
    let loudest = aligned.indices.max { abs(aligned[$0]) < abs(aligned[$1]) }
    #expect(loudest == 6_000 + latency, "impulse emerged at \(loudest ?? -1), expected \(6_000 + latency)")

    // Full Denoise removes steady white noise that is not speech.
    var generator = TestNoise(seed: 7)
    let noise = (0..<48_000).map { _ in Float(0.02 * generator.next()) }
    #expect(abs(noise.reduce(0, +) / Float(noise.count)) < 0.001 && (noise.map(abs).max() ?? 1) <= 0.02)
    edits.noiseReduction = 1
    let (cleaned, _) = process(noise, channels: 1, edits: edits, engines: .automatic)
    let before = 20 * log10(rms(noise[24_000...]))
    let after = 20 * log10(max(1e-9, rms(cleaned[24_000...])))
    #expect(after < before - 10, "RNNoise lowered steady noise from \(before) to \(after) dBFS")

    // The expander fallback is still the basic engine.
    let basic = AudioProcessor(edits: edits, rate: 48_000, channels: 1, engines: .basic)
    #expect(!basic.usesNeuralDenoise && basic.latencyFrames == limiter)
}

@Test(.fastTest, .timeLimit(.minutes(1)), .enabled(if: VoiceIsolationUnit.isAvailable(channels: 2)))
func appleVoiceIsolationIsLatencyAlignedAndReduceIsItsComplement() throws {
    // Independent broadband noise in each channel, with a click on the left at 12 000 and on the
    // right at 18 000: clicks are not voice, so Reduce passes each on its own frame and channel.
    var leftNoise = TestNoise(seed: 99)
    var rightNoise = TestNoise(seed: 1_234)
    var input = [Float](repeating: 0, count: 2 * 48_000)
    for frame in 0..<48_000 {
        input[2 * frame] = Float(0.01 * leftNoise.next())
        input[2 * frame + 1] = Float(0.006 * rightNoise.next())
    }
    input[2 * 12_000] = 0.6
    input[2 * 18_000 + 1] = 0.5

    var isolate = AudioEdits()
    isolate.voiceMode = .isolate
    var reduce = AudioEdits()
    reduce.voiceMode = .reduce
    let (isolated, latency) = process(input, channels: 2, edits: isolate, engines: .automatic)
    let (reduced, reduceLatency) = process(input, channels: 2, edits: reduce, engines: .automatic)
    #expect(latency == reduceLatency)
    let unit = try #require(VoiceIsolationUnit(sampleRate: 48_000, channels: 2))
    #expect(latency == unit.latencyFrames + LookAheadLimiter(rate: 48_000, channels: 2).delayLength)

    for (channel, click) in [(0, 12_000), (1, 18_000)] {
        let lane = stride(from: channel, to: reduced.count, by: 2).map { reduced[$0] }
        let loudest = lane.indices.max { abs(lane[$0]) < abs(lane[$1]) }
        #expect(loudest == click + latency, "Reduce moved channel \(channel)'s click to \(loudest ?? -1)")

        // Isolate + Reduce reconstructs each aligned input channel wherever the limiter is idle.
        let window = (latency + 2_000)..<(48_000 - 1)
        var error = 0.0
        var reference = 0.0
        for frame in window where abs(frame - latency - click) > 200 {
            let sum = Double(isolated[2 * frame + channel]) + Double(reduced[2 * frame + channel])
            let original = Double(input[2 * (frame - latency) + channel])
            error += (sum - original) * (sum - original)
            reference += original * original
        }
        #expect(sqrt(error / reference) < 0.01,
                "Channel \(channel): Isolate + Reduce differed from the input by \(sqrt(error / reference))")
    }
    // Steady noise is not voice: Isolate removes most of it.
    let isolatedNoise = rms(isolated[(2 * (latency + 24_000))..<(2 * 47_000)])
    let inputNoise = rms(input[(2 * 24_000)..<(2 * 47_000)])
    #expect(isolatedNoise < inputNoise * 0.3)
}
