import AVFoundation
import Foundation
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

@Test(.fastTest, .timeLimit(.minutes(1))) func truePeakMeterReadsIntersamplePeaksWithTheAnnex2Interpolator() {
    // A quarter-rate sine at 45° phase has sample peaks 3.01 dB below its true peak.
    let sine = sine48k(frames: 4_800, frequency: 12_000, phase: .pi / 4)
    let samplePeakDB = 20 * log10(Double(sine.map(abs).max() ?? 0))
    #expect(abs(samplePeakDB + 3.01) < 0.01)
    let truePeak = AudioTruePeak.measureDBTP(interleaved: sine, channels: 1)
    // Annex 2 over-reads slightly at high frequencies; it never misses this peak.
    #expect(truePeak > -0.05 && truePeak < 0.2, "fs/4 sine read \(truePeak) dBTP")

    let low = sine48k(frames: 9_600, frequency: 997, amplitude: 0.5)
    #expect(abs(AudioTruePeak.measureDBTP(interleaved: low, channels: 1) - 20 * log10(0.5)) < 0.02)
    #expect(AudioTruePeak.measureDBTP(interleaved: [Float](repeating: 0, count: 100), channels: 1) == -.infinity)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func limiterHoldsTheTruePeakCeilingNotJustSamplePeaks() {
    // Sample peaks at −3 dBFS hide a true peak at 0 dBTP. +6 dB gain drives it to +6 dBTP.
    // The chain is flushed as export flushes it, so the abrupt end is limited and measured too.
    let sine = sine48k(frames: 24_000, frequency: 12_000, phase: .pi / 4)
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

@Test(.fastTest, .timeLimit(.minutes(1))) func lowRateAACUsesTheLowerTruePeakCeiling() {
    #expect(AudioTruePeak.ceilingDB(aacBitrate: nil, channels: 2) == -1)
    #expect(AudioTruePeak.ceilingDB(aacBitrate: 320_000, channels: 2) == -1)
    #expect(AudioTruePeak.ceilingDB(aacBitrate: 128_000, channels: 2) == -1)
    #expect(AudioTruePeak.ceilingDB(aacBitrate: 96_000, channels: 2) == -2)
    #expect(AudioTruePeak.ceilingDB(aacBitrate: 64_000, channels: 2) == -2)
    #expect(AudioTruePeak.ceilingDB(aacBitrate: 64_000, channels: 1) == -1)
    #expect(AudioTruePeak.ceilingDB(aacBitrate: 48_000, channels: 1) == -2)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func limiterLatencyIsReportedExactly() {
    var impulse = [Float](repeating: 0, count: 9_600)
    impulse[2_000] = 0.5
    var edits = AudioEdits()
    edits.gainDB = -0.5
    let (output, latency) = process(impulse, channels: 1, edits: edits)
    #expect(latency == LookAheadLimiter(rate: 48_000, channels: 1).delayLength)
    let loudest = output.indices.max { abs(output[$0]) < abs(output[$1]) }
    #expect(loudest == 2_000 + latency)
}

// MARK: Loudness targets

@Test(.fastTest, .timeLimit(.minutes(1))) func loudnessTargetsDecodeCompareAndReplay() throws {
    var edits = AudioEdits()
    #expect(edits.resolvedLoudnessTarget == .podcast)
    edits.loudnessTarget = .podcast
    #expect(edits.loudnessTarget == .podcast)
    edits.loudnessTarget = .broadcast
    #expect(edits.loudnessTarget == .broadcast)
    // A target alone changes nothing until Normalize Loudness is on.
    #expect(edits.isNeutral)
    edits.normalizeLoudness = true
    #expect(!edits.isNeutral)
    #expect(AudioEdits.LoudnessTarget.allCases.map(\.lufs) == [-14, -16, -23])

    let legacy = Data(#"{"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":true,"gainDB":0,"bassDB":0,"midDB":0,"trebleDB":0,"noiseReduction":0,"voiceMode":"off"}"#.utf8)
    let decoded = try JSONDecoder().decode(AudioEdits.self, from: legacy)
    #expect(decoded.resolvedLoudnessTarget == .podcast && decoded.loudnessTarget == .podcast)
    let encoded = try JSONEncoder().encode(edits)
    #expect(try JSONDecoder().decode(AudioEdits.self, from: encoded) == edits)
    #expect(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains(#""loudnessTarget":"podcast""#))

    var social = Grade()
    social.audio.normalizeLoudness = true
    social.audio.loudnessTarget = .social
    let captured = try #require(try AutomationStep.capture(before: Grade(), after: social, title: "Social loudness"))
    let replayed = try AutomationWorkflow(name: "Social", steps: [captured])
        .prepared(availableStyles: [:]).apply(to: Grade(), isVideo: true)
    #expect(replayed.audio.resolvedLoudnessTarget == .social && replayed.audio.normalizeLoudness)

    var back = social
    back.audio.loudnessTarget = .podcast
    let reset = try #require(try AutomationStep.capture(before: social, after: back, title: "Podcast loudness"))
    let restored = try AutomationWorkflow(name: "Podcast", steps: [reset])
        .prepared(availableStyles: [:]).apply(to: social, isVideo: true)
    #expect(restored.audio.loudnessTarget == .podcast)

    // Analyses are keyed by target.
    var podcast = edits
    podcast.loudnessTarget = .podcast
    #expect(podcast.loudnessSource != edits.loudnessSource)
    // Automatic previews Podcast, so it shares Podcast's analysis.
    var automatic = podcast
    automatic.loudnessTarget = nil
    #expect(automatic.loudnessSource == podcast.loudnessSource)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func normalizationGainFollowsTheTarget() {
    let tone = sine48k(frames: 144_000, frequency: 997, amplitude: 0.1)
    var meter = AudioLoudnessMeter(rate: 48_000, channels: 1)
    tone.withUnsafeBufferPointer { meter.append($0.baseAddress, frames: $0.count, channels: 1) }
    let social = 20 * log10(meter.normalizationGain(targetLUFS: AudioEdits.LoudnessTarget.social.lufs))
    let broadcast = 20 * log10(meter.normalizationGain(targetLUFS: AudioEdits.LoudnessTarget.broadcast.lufs))
    #expect(abs((social - broadcast) - 9) < 0.01)
    #expect(abs(meter.gain - meter.normalizationGain(targetLUFS: -16)) < 1e-12)
}

// MARK: Topology and engines

@Test(.fastTest, .timeLimit(.minutes(1))) func topologyAddsLatencyStagesOnlyWhenEditsUseThem() {
    var edits = AudioEdits()
    #expect(AudioProcessor.Topology.preferred(for: edits, channels: 2) == .basic)
    edits.noiseReduction = 0.4
    edits.voiceMode = .reduce
    let preferred = AudioProcessor.Topology.preferred(for: edits, channels: 2)
    #expect(preferred.neuralDenoise == AudioNeuralDenoiser.isModelAvailable)
    #expect(preferred.voiceIsolation == VoiceIsolationUnit.isAvailable(channels: 2))
    // Surround keeps the voice filter.
    #expect(!AudioProcessor.Topology.preferred(for: edits, channels: 6).voiceIsolation)
    #expect(preferred.accommodates(edits, channels: 2))
    #expect(preferred.accommodates(AudioEdits(), channels: 2))
    let basicFits = AudioProcessor.Topology.basic.accommodates(edits, channels: 2)
    #expect(basicFits == (!AudioNeuralDenoiser.isModelAvailable && !VoiceIsolationUnit.isAvailable(channels: 2)))

    let engines = AudioCleanupEngines.available(channels: 2)
    #expect(engines.neuralDenoise == AudioNeuralDenoiser.isModelAvailable)
    #expect(engines.denoiseTitle == (AudioNeuralDenoiser.isModelAvailable ? "RNNoise" : "Expander"))
}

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

// MARK: Crossfades

@Test(.fastTest, .timeLimit(.minutes(1))) func crossfadesOverlapBothSidesWithEqualPower() {
    let rate = 48_000.0
    let half = 480
    let join = 2_000
    // Outgoing and incoming are different tones; the composition switches at the join.
    func outgoing(_ frame: Int) -> Float { Float(0.25 * sin(2 * .pi * 300 * Double(frame) / rate)) }
    func incoming(_ frame: Int) -> Float { Float(0.25 * sin(2 * .pi * 300 * Double(frame) / rate + 2.1)) }
    let crossfade = AudioEditing.BoundaryCrossfade(
        join: CMTime(value: CMTimeValue(join), timescale: 48_000), halfFrames: half,
        incoming: (join - half..<join).map(incoming), outgoing: (join..<join + half).map(outgoing))
    var plan = AudioEditing.BoundaryPlan()
    plan.crossfades = [crossfade]
    plan.sampleRate = rate
    plan.channels = 1
    plan.fallbackFades = [
        .init(timeRange: CMTimeRange(start: CMTime(value: CMTimeValue(join - 384), timescale: 48_000),
                                     duration: CMTime(value: 384, timescale: 48_000)), isFadeIn: false),
    ]
    var samples = (0..<4_000).map { $0 < join ? outgoing($0) : incoming($0) }
    // Render in two slices that split the overlap.
    for (start, count) in [(0, 1_777), (1_777, 2_223)] {
        samples.withUnsafeMutableBufferPointer { buffer in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(count * 4),
                mData: UnsafeMutableRawPointer(buffer.baseAddress! + start)))
            withUnsafeMutablePointer(to: &list) {
                AudioEditing.applyBoundaries(plan, to: UnsafeMutableAudioBufferListPointer($0), frames: count,
                                             start: CMTime(value: CMTimeValue(start), timescale: 48_000), rate: rate)
            }
        }
    }
    for frame in (join - half)..<(join + half) {
        let progress = (Double(frame - (join - half)) + 0.5) / Double(2 * half)
        let expected = Float(cos(progress * .pi / 2)) * outgoing(frame) + Float(sin(progress * .pi / 2)) * incoming(frame)
        #expect(abs(samples[frame] - expected) < 1e-5)
    }
    #expect(samples[join - half - 1] == outgoing(join - half - 1))
    #expect(samples[join + half] == incoming(join + half))
    let normalStep = Float(0.25 * 2 * .pi * 300 / rate)
    let maxStep = (1..<samples.count).map { abs(samples[$0] - samples[$0 - 1]) }.max() ?? 1
    #expect(maxStep < normalStep * 1.5)

    // A slice at another rate cannot use the handles and dips instead.
    var other = [Float](repeating: 0.5, count: 2_000)
    other.withUnsafeMutableBufferPointer { buffer in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 1, mDataByteSize: UInt32(buffer.count * 4), mData: UnsafeMutableRawPointer(buffer.baseAddress!)))
        withUnsafeMutablePointer(to: &list) {
            AudioEditing.applyBoundaries(plan, to: UnsafeMutableAudioBufferListPointer($0), frames: buffer.count,
                                         start: .zero, rate: 44_100)
        }
    }
    #expect(other[0] == 0.5)
    #expect(abs(other[Int((Double(join) / 48_000 * 44_100).rounded()) - 1]) < 0.01)
}
