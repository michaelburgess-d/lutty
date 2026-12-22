import AudioToolbox
import Foundation
import Testing
@testable import LuttyAudio

/// The block kernels against the frame-by-frame code they replaced, bit for bit.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioKernelTests {
    /// Interleaved signals on both sides of the skip bound, with subnormals and silence.
    private static func signals(channels: Int, frames: Int, ceiling: Double) -> [[Float]] {
        var noise = TestNoise(seed: UInt64(channels) &* 977)
        func fill(_ value: (Int, Int) -> Double) -> [Float] {
            (0..<frames * channels).map { Float(value($0 / channels, $0 % channels)) }
        }
        let edge = ceiling / TruePeakDetector.peakBound
        // Quiet passages, with bursts that cross the ceiling and die away.
        let bursts = fill { frame, _ in
            let phase = frame % 3_000
            let level: Double = phase < 200 ? 1.4 : phase < 1_500 ? 0.02 : 0
            return noise.next() * level
        }
        // One loud sample in one channel, everything else silent.
        let clicks = fill { frame, channel in
            frame % 997 == 500 && channel == frame % channels ? 0.99 : 0
        }
        // Samples a hair under, at and over the largest level that can be skipped.
        let borderline = fill { frame, _ in
            let sign: Double = frame % 2 == 0 ? 1 : -1
            let offset = Double(frame % 5 - 2) * 1e-6
            return sign * edge * (1 + offset)
        }
        let tones = fill { frame, channel in
            let sign: Double = (frame / 2 + channel) % 2 == 0 ? 1 : -1
            let level: Double = frame % 700 < 350 ? 0.999 : 1.7
            return sign * edge * level
        }
        return [
            fill { _, _ in noise.next() * 0.3 }, fill { _, _ in noise.next() * 1.5 }, bursts, clicks, borderline, tones,
            fill { frame, _ in frame % 2 == 0 ? 1e-40 : -1e-38 }, fill { _, _ in 0 },
        ]
    }

    private static func bits(_ samples: [Float]) -> [UInt32] { samples.map(\.bitPattern) }

    @Test func boundIsTheLargestInterpolatedPeak() {
        // A phase is largest when every sample has full scale and its coefficient's sign, so try all sign patterns.
        var worst = 0.0
        for pattern in 0..<(1 << TruePeakDetector.taps) {
            var detector = AudioKernelReference.TruePeakDetector(channels: 1)
            for tap in 0..<TruePeakDetector.taps {
                let sample: Double = pattern >> tap & 1 == 0 ? 1 : -1
                let isFull = tap == TruePeakDetector.taps - 1
                worst = max(worst, detector.push([sample], count: 1, measure: isFull))
            }
        }
        #expect(worst > 2)
        #expect(worst <= TruePeakDetector.peakBound)
        #expect(worst > TruePeakDetector.peakBound * (1 - 1e-8))
    }

    @Test(arguments: [1, 2, 3]) func skippingQuietFramesKeepsEveryPeakAboveTheThreshold(channels: Int) {
        let threshold = 0.88
        for signal in Self.signals(channels: channels, frames: 4_000, ceiling: threshold) {
            var reference = AudioKernelReference.TruePeakDetector(channels: channels)
            var detector = TruePeakDetector(channels: channels)
            var full = TruePeakDetector(channels: channels)
            var mismatches = 0
            for frame in 0..<4_000 {
                let samples = (0..<channels).map { Double(signal[frame * channels + $0]) }
                // Measuring stops and starts, as it does when the limiter disengages.
                let measure = frame % 1_100 < 1_000
                let expected = reference.push(samples, count: channels, measure: measure)
                let quick = samples.withUnsafeBufferPointer {
                    detector.push($0.baseAddress!, stride: 1, count: channels, measure: measure, threshold: threshold)
                }
                if full.push(samples, count: channels, measure: measure) != expected { mismatches += 1 }
                if expected > threshold ? quick != expected : quick > threshold { mismatches += 1 }
            }
            #expect(mismatches == 0)
        }
    }

    @Test(arguments: [1, 2, 6]) func measuredTruePeakIsUnchanged(channels: Int) {
        for signal in Self.signals(channels: channels, frames: 4_000, ceiling: 0.88) {
            var reference = AudioKernelReference.TruePeakDetector(channels: channels)
            var peak = 0.0
            for frame in 0..<4_000 {
                peak = max(peak, reference.push((0..<channels).map { Double(signal[frame * channels + $0]) },
                                                count: channels, measure: true))
            }
            for _ in 0..<TruePeakDetector.taps {
                peak = max(peak, reference.push([Double](repeating: 0, count: channels), count: channels, measure: true))
            }
            let expected = peak > 0 ? 20 * log10(peak) : -.infinity
            #expect(AudioTruePeak.measureDBTP(interleaved: signal, channels: channels) == expected)
        }
    }

    @Test(arguments: [1, 2, 6]) func limiterBlocksMatchSingleFrames(channels: Int) {
        let probe = LookAheadLimiter(rate: 48_000, channels: channels)
        for signal in Self.signals(channels: channels, frames: 5_000, ceiling: probe.ceiling) {
            var reference = AudioKernelReference.LookAheadLimiter(rate: 48_000, channels: channels)
            var limiter = LookAheadLimiter(rate: 48_000, channels: channels)
            var expected = signal.map(Double.init)
            var actual = expected
            var isSame = true
            var offset = 0
            var size = 1
            while offset < 5_000 {
                let count = min(size, 5_000 - offset)
                let engaged = offset % 2_000 < 1_500
                reference.beginBlock()
                limiter.beginBlock()
                for frame in offset..<(offset + count) {
                    let range = (frame * channels)..<((frame + 1) * channels)
                    var samples = Array(expected[range])
                    reference.processFrame(&samples, channelCount: channels, engaged: engaged)
                    expected.replaceSubrange(range, with: samples)
                }
                actual.withUnsafeMutableBufferPointer {
                    limiter.process($0.baseAddress! + offset * channels, frames: count, frameStride: channels,
                                    channelStride: 1, channelCount: channels, engaged: engaged)
                }
                isSame = isSame && reference.limitingInBlock == limiter.limitingInBlock
                offset += count
                size = size * 3 % 1_021 + 1
            }
            #expect(isSame)
            #expect(expected.map(\.bitPattern) == actual.map(\.bitPattern))
        }
    }

    private static func edits(_ change: (inout AudioEdits) -> Void) -> AudioEdits {
        var edits = AudioEdits()
        change(&edits)
        return edits
    }

    /// Settings to move between, so parameters ramp, settle and ramp again.
    private static let settings: [AudioEdits] = [
        AudioEdits(),
        edits { $0.gainDB = 6; $0.bassDB = 4; $0.trebleDB = -3; $0.highPassHz = 80 },
        edits { $0.noiseReduction = 0.6; $0.voiceMode = .isolate },
        edits { $0.voiceMode = .reduce; $0.midDB = 5; $0.leftMuted = true },
        edits { $0.noiseReduction = 0.3; $0.gainDB = -9 },
        AudioEdits(),
    ]

    private static func process(_ samples: inout [Float], channels: Int,
                                with body: (UnsafeMutableAudioBufferListPointer) -> Void) {
        samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            withUnsafeMutablePointer(to: &list) { body(UnsafeMutableAudioBufferListPointer($0)) }
        }
    }

    @Test(arguments: [1, 2, 6]) func processorMatchesTheFrameByFrameChain(channels: Int) {
        for (index, signal) in Self.signals(channels: channels, frames: 6_000, ceiling: 0.88).enumerated() {
            let start = Self.settings[index % Self.settings.count]
            var reference = AudioKernelReference.AudioProcessor(edits: start, rate: 48_000, channels: channels)
            var processor = AudioProcessor(edits: start, rate: 48_000, channels: channels)
            #expect(processor.latencyFrames == reference.latencyFrames)
            var expected: [Float] = []
            var actual: [Float] = []
            var readings = true
            var offset = 0
            var block = 0
            let sizes = [512, 1_100, 7, 300, 513, 1]
            while offset < 6_000 {
                let count = min(sizes[block % sizes.count], 6_000 - offset)
                if block % 5 == 4 {
                    let next = Self.settings[(index + block / 5) % Self.settings.count]
                    reference.update(edits: next, normalizedGain: block % 2 == 0 ? 1.5 : 1)
                    processor.update(edits: next, normalizedGain: block % 2 == 0 ? 1.5 : 1)
                }
                var old = Array(signal[(offset * channels)..<((offset + count) * channels)])
                if block == 3 { old[0] = .nan }
                var new = old
                var oldReading = AudioMeterReading(channelCount: channels)
                var newReading = oldReading
                Self.process(&old, channels: channels) {
                    oldReading = reference.processWithMeter($0, frames: count, timestamp: 0)
                }
                Self.process(&new, channels: channels) {
                    newReading = processor.processWithMeter($0, frames: count, timestamp: 0)
                }
                readings = readings && oldReading == newReading
                expected += old
                actual += new
                offset += count
                block += 1
            }
            #expect(readings)
            #expect(Self.bits(expected) == Self.bits(actual))
        }
    }

    @Test(arguments: [1, 2, 6]) func loudnessMeterMatchesTheWindowedDefinition(channels: Int) {
        let weights = AudioLoudnessMeter.defaultWeights(for: channels)
        for signal in Self.signals(channels: channels, frames: 24_000, ceiling: 0.88).prefix(4) {
            var meter = AudioLoudnessMeter(rate: 48_000, channels: channels)
            var filters = (0..<channels).map { _ in
                (AudioLoudnessMeter.bs1770Shelf(sampleRate: 48_000), AudioLoudnessMeter.bs1770HighPass(sampleRate: 48_000))
            }
            // 100 ms windows; blocks of four windows, gated at −70 LUFS and 10 LU below the mean.
            var windows: [Double] = []
            var energy = 0.0
            var peak = 0.0
            for frame in 0..<24_000 {
                for channel in 0..<channels {
                    let sample = Double(signal[frame * channels + channel])
                    peak = max(peak, abs(sample))
                    let filtered = filters[channel].1.next(filters[channel].0.next(sample))
                    energy += weights[channel] * filtered * filtered
                }
                if frame % 4_800 == 4_799 {
                    windows.append(energy)
                    energy = 0
                }
            }
            var blocks: [Double] = []
            var ring = [0.0, 0, 0, 0]
            for (index, window) in windows.enumerated() {
                ring[index % 4] = window
                let sum = ring.reduce(0, +)
                if index >= 3, sum > 0 { blocks.append(sum / Double(4_800 * 4)) }
            }
            func mean(_ gate: Double) -> Double? {
                let passing = blocks.filter { $0 > gate }
                return passing.isEmpty ? nil : passing.reduce(0, +) / Double(passing.count)
            }
            let absolute = pow(10.0, (-70.0 + 0.691) / 10.0)
            var level: Double?
            if let first = mean(absolute), let gated = mean(max(absolute, first * 0.1)), gated > 0 {
                level = -0.691 + 10.0 * log10(gated)
            }

            var offset = 0
            var size = 1
            while offset < 24_000 {
                let count = min(size, 24_000 - offset)
                signal.withUnsafeBufferPointer {
                    meter.append($0.baseAddress! + offset * channels, frames: count, channels: channels)
                }
                offset += count
                size = size * 5 % 6_007 + 1
            }
            #expect(meter.integratedLUFS == level)
            #expect(meter.peak == peak)
        }
    }

    @Test(arguments: [8_000.0, 48_000]) func matchAnalysisMatchesSeparateFilters(rate: Double) {
        var noise = TestNoise(seed: 31)
        var reference = AudioKernelReference.ChannelAnalyzer(sampleRate: rate, weight: 1.41)
        var analyzer = AudioMatchProfile.ChannelAnalyzer(sampleRate: rate, weight: 1.41)
        typealias Lanes = AudioMatchProfile.ChannelAnalyzer
        var mismatches = 0
        for index in 0..<20_000 {
            if index == 10_000 {
                reference.reset()
                analyzer.reset()
            }
            let sample = index % 4_000 < 3_000 ? noise.next() : 0
            let expected = reference.process(sample)
            let actual = analyzer.process(sample)
            let pairs = [
                (expected.total, actual.total), (expected.voice, actual.voice),
                (expected.kWeighted, actual.bands[Lanes.kWeightedLane]), (expected.rumble, actual.bands[Lanes.rumbleLane]),
                (expected.bass, actual.bands[Lanes.bassLane]), (expected.lowMid, actual.bands[Lanes.lowMidLane]),
                (expected.mid, actual.bands[Lanes.midLane]), (expected.highMid, actual.bands[Lanes.highMidLane]),
                (expected.treble, actual.bands[Lanes.trebleLane]),
            ]
            if pairs.contains(where: { $0.0 != $0.1 }) { mismatches += 1 }
        }
        #expect(mismatches == 0)
    }
}
