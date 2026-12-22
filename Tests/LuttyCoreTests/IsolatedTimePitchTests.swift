import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct IsolatedTimePitchTests {
    private static let sampleRate: Int32 = 48_000

    @Test(arguments: [2, 4, 6])
    func preservesPitchAndChannelOrder(channels: Int) async throws {
        try await Self.checkTones(channels: channels, on: MediaReaderQueue("test.timePitch"))
    }

    private static func checkTones(channels: Int, on worker: isolated MediaReaderQueue) throws {
        #expect(!Thread.isMainThread)
        let layout = channels == 6 ? taggedLayoutData(kAudioChannelLayoutTag_MPEG_5_1_B) : nil
        let pitch = try IsolatedTimePitch(sampleRate: sampleRate, channels: channels, layout: layout)
        let frequencies = Array([330, 440, 550, 660, 770, 880].prefix(channels))
        let sourceFrames = 47_986
        for rate in try qualificationRates() {
            var nextSourceFrame: Int64 = 0
            var largestPull = 0
            var sequentialPulls = true
            var zeroFilledPulls = true
            var pulledOnMain = false
            try pitch.begin(rate: rate) { samples, start in
                pulledOnMain = pulledOnMain || Thread.isMainThread
                sequentialPulls = sequentialPulls && start == nextSourceFrame && samples.count.isMultiple(of: channels)
                zeroFilledPulls = zeroFilledPulls && samples.allSatisfy { $0 == 0 }
                let count = samples.count / channels
                largestPull = max(count, largestPull)
                nextSourceFrame += Int64(count)
                for frame in 0..<count where start + Int64(frame) < Int64(sourceFrames) {
                    for channel in 0..<channels {
                        samples[frame * channels + channel] = tone(at: start + Int64(frame),
                                                                  frequency: frequencies[channel])
                    }
                }
            }

            let frames = sourceFrames * Int(rate.denominator) / Int(rate.numerator)
            let pcm = try render(pitch, frames: frames, channels: channels)
            #expect(sequentialPulls)
            #expect(zeroFilledPulls)
            #expect(!pulledOnMain)
            #expect(largestPull > 0 && largestPull <= 512)

            let window = (frames / 2 - 2_400)..<(frames / 2 + 2_400)
            for (channel, frequency) in frequencies.enumerated() {
                let intended = tonePower(pcm, channel: channel, channels: channels, frames: window, frequency: frequency)
                let otherTones = frequencies.filter { $0 != frequency } + [frequency / 2, frequency * 2]
                let competitor = otherTones.map {
                    tonePower(pcm, channel: channel, channels: channels, frames: window, frequency: $0)
                }.max() ?? 0
                #expect(intended > 1 && intended > 10 * competitor,
                        "\(channels) channels, channel \(channel), \(rate.value)×, \(frequency) Hz")
            }
        }
    }

    private static func qualificationRates() throws -> [RationalRate] {
        [try #require(RationalRate(numerator: 1, denominator: 2)),
         try #require(RationalRate(numerator: 2, denominator: 1))]
    }

    private static func render(_ pitch: IsolatedTimePitch, frames: Int, channels: Int) throws -> [Float] {
        // Sentinels detect unwritten samples and writes outside the supplied destination.
        var samples = [Float](repeating: .nan, count: frames * channels + 2)
        try samples.withUnsafeMutableBufferPointer { storage in
            for start in stride(from: 0, to: frames, by: 4_096) {
                let count = min(4_096, frames - start)
                let lower = 1 + start * channels
                let destination = UnsafeMutableBufferPointer(rebasing: storage[lower..<(lower + count * channels)])
                try pitch.render(frames: count, into: destination)
            }
        }
        #expect(samples.first?.isNaN == true && samples.last?.isNaN == true)
        let pcm = samples.dropFirst().dropLast()
        #expect(pcm.allSatisfy { $0.isFinite })
        return Array(pcm)
    }

    private static func tone(at frame: Int64, frequency: Int) -> Float {
        Float(0.125 * sin(2 * Double.pi * Double(frequency) * Double(frame) / Double(sampleRate)))
    }

    private static func tonePower(_ pcm: [Float], channel: Int, channels: Int, frames: Range<Int>,
                                  frequency: Int) -> Double {
        let coefficient = 2 * cos(2 * Double.pi * Double(frequency) / Double(sampleRate))
        var previous = 0.0
        var earlier = 0.0
        for frame in frames {
            let value = Double(pcm[frame * channels + channel]) + coefficient * previous - earlier
            earlier = previous
            previous = value
        }
        return previous * previous + earlier * earlier - coefficient * previous * earlier
    }

    private enum FixtureFailure: Error, Equatable {
        case pull
    }
}
