import AudioToolbox
import Foundation
import LuttyTestSupport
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
}
