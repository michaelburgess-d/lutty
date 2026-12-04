import AVFoundation
import Foundation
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

    @Test func restartDiscardsPriorSourceAndDSPHistory() throws {
        let pitch = try IsolatedTimePitch(sampleRate: Self.sampleRate, channels: 1)
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        try pitch.begin(rate: halfSpeed) { samples, start in
            for index in samples.indices {
                samples[index] = Self.tone(at: start + Int64(index), frequency: 550)
            }
        }
        let first = try Self.render(pitch, frames: 8_193, channels: 1)
        #expect(first.contains { abs($0) > 0.05 })

        var firstPull: Int64?
        try pitch.begin(rate: halfSpeed) { _, start in
            firstPull = firstPull ?? start
        }
        let silence = try Self.render(pitch, frames: 8_193, channels: 1)
        #expect(firstPull == 0)
        #expect(silence.allSatisfy { $0 == 0 })
    }

    @Test func propagatesPullFailureAndCanBeginAgain() throws {
        let pitch = try IsolatedTimePitch(sampleRate: Self.sampleRate, channels: 1)
        let doubleSpeed = try #require(RationalRate(numerator: 2, denominator: 1))
        var shouldFail = false
        var failedPulls = 0
        try pitch.begin(rate: doubleSpeed) { _, _ in
            guard shouldFail else { return }
            failedPulls += 1
            throw FixtureFailure.pull
        }
        shouldFail = true
        var destination = [Float](repeating: .nan, count: 4_096)
        #expect(throws: FixtureFailure.pull) {
            try destination.withUnsafeMutableBufferPointer { try pitch.render(frames: $0.count, into: $0) }
        }
        #expect(throws: (any Error).self) {
            try destination.withUnsafeMutableBufferPointer { try pitch.render(frames: $0.count, into: $0) }
        }
        #expect(failedPulls == 1)

        try pitch.begin(rate: doubleSpeed) { _, _ in }
        let silence = try Self.render(pitch, frames: 513, channels: 1)
        #expect(silence.allSatisfy { $0 == 0 })
    }

    @Test func rejectsMismatchedLayoutAndDestination() throws {
        #expect(throws: (any Error).self) {
            _ = try IsolatedTimePitch(sampleRate: .max, channels: 2)
        }
        #expect(throws: (any Error).self) {
            _ = try IsolatedTimePitch(sampleRate: Self.sampleRate, channels: 4,
                                      layout: taggedLayoutData(kAudioChannelLayoutTag_Stereo))
        }
        let pitch = try IsolatedTimePitch(sampleRate: Self.sampleRate, channels: 2)
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        try pitch.begin(rate: halfSpeed) { _, _ in }
        var destination = [Float](repeating: .nan, count: 3)
        #expect(throws: (any Error).self) {
            try destination.withUnsafeMutableBufferPointer { try pitch.render(frames: 2, into: $0) }
        }
        #expect(destination.allSatisfy { $0.isNaN })
        let samples = try Self.render(pitch, frames: 1, channels: 2)
        #expect(samples == [0, 0])
    }

    @Test func reportsRawBurstAlignment() throws {
        // The generated source contains a 50 ms tone burst preceded and followed by silence.
        // Measure the unit's raw output at both rates without asserting a fixed latency.
        let burst: Range<Int64> = 9_600..<12_000
        let sourceFrames = 24_000
        let pitch = try IsolatedTimePitch(sampleRate: Self.sampleRate, channels: 1)
        for rate in try Self.qualificationRates() {
            try pitch.begin(rate: rate) { samples, start in
                for index in samples.indices where burst.contains(start + Int64(index)) {
                    samples[index] = Self.tone(at: start + Int64(index), frequency: 550)
                }
            }
            let frames = sourceFrames * Int(rate.denominator) / Int(rate.numerator)
            let pcm = try Self.render(pitch, frames: frames, channels: 1)
            let peak = try #require(pcm.indices.max { abs(pcm[$0]) < abs(pcm[$1]) })
            let first = try #require(pcm.firstIndex { abs($0) >= 0.01 })
            let last = try #require(pcm.lastIndex { abs($0) >= 0.01 })
            let nominalStart = burst.lowerBound * Int64(rate.denominator) / Int64(rate.numerator)
            let nominalEnd = burst.upperBound * Int64(rate.denominator) / Int64(rate.numerator)
            print("Time pitch \(rate.value)×, nominal burst \(nominalStart)..<\(nominalEnd), "
                + "raw first/peak/last frames \(first)/\(peak)/\(last) at 48 kHz (0.01 amplitude threshold)")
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
