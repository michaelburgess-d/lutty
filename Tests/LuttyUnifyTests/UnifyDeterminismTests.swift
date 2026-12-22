@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

// The same soundtrack always gives the same sound, tempo and reel, however its samples arrive.

/// Stereo 44.1 kHz sound resampled for the mix, and mono 48 kHz sound resampled for beat analysis.
@Test(.fastTest, .timeLimit(.minutes(1)), arguments: [
    (44_100.0, 48_000.0, 2, [27, 333, 4_096]), (48_000.0, UnifyBeatTracker.rate, 1, [1, 333, 4_096, 5_662, 8_192]),
]) func unifyResamplingIgnoresChunkBoundaries(from rate: Double, to target: Double, channels: Int, chunks: [Int]) throws {
    let frames = Int(rate / 4)
    let samples = (0..<frames).flatMap { frame in
        (0..<channels).map { Float(sin(Double(frame) * (0.07 + 0.06 * Double($0)))) * 0.5 }
    }
    func converted(blockFrames: Int) throws -> [UInt32] {
        let resampler = try UnifyResampler(from: rate, to: target, channels: channels)
        var result: [Float] = []
        for start in stride(from: 0, to: frames, by: blockFrames) {
            result += try resampler.convert(Array(samples[(start * channels)..<(min(frames, start + blockFrames) * channels)]))
        }
        result += try resampler.finish()
        return result.map(\.bitPattern)
    }
    let whole = try converted(blockFrames: frames)
    #expect(abs(whole.count / channels - Int((Double(frames) * target / rate).rounded())) <= 1)
    #expect((whole.map { abs(Float(bitPattern: $0)) }.max() ?? 0) > 0.3)
    for blockFrames in chunks {
        #expect(try converted(blockFrames: blockFrames) == whole, "chunks of \(blockFrames)")
    }
    let same = try UnifyResampler(from: target, to: target, channels: channels)
    #expect(try same.convert([0.25, -0.5]) == [0.25, -0.5] && (try same.finish()).isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifySpectrumKeepsItsFFTBuffersAligned() throws {
    // vDSP_fft_zrip rounds differently for split buffers off 64-byte alignment, which made tempos heap-dependent.
    let size = UnifyBeatTracker.window
    let frame = (0..<size).map { Float(sin(Double($0) * 0.37) + 0.25 * cos(Double($0) * 2.9)) }
    var reference: [Float]?
    var ballast: [[Float]] = []
    for extra in 0..<8 {
        ballast.append([Float](repeating: 0, count: 200 + 4 * extra))
        let spectrum = try #require(UnifySpectrum(size: size))
        #expect(Int(bitPattern: spectrum.real) % UnifySpectrum.alignment == 0)
        #expect(Int(bitPattern: spectrum.imaginary) % UnifySpectrum.alignment == 0)
        var power = [Float](repeating: 0, count: size / 2)
        spectrum.power(of: frame, into: &power)
        if let reference { #expect(power == reference) } else { reference = power }
    }
    #expect(!ballast.isEmpty && UnifySpectrum(size: 500) == nil)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyMixedNativeRatesProduceExactPCMAndPlans() async throws {
    try await checkMixedNativeRates(on: MediaReaderQueue("test.unify.pcm"))
}

private func checkMixedNativeRates(on queue: isolated MediaReaderQueue) async throws {
    let directory = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Two AAC tracks at different rates that start and end at different times, with a beat at 120 BPM.
    func beat(_ frequency: Double) -> (Double) -> Float {
        { time in
            let phase = (time + 0.375).truncatingRemainder(dividingBy: 0.5)
            return phase < 0.075 ? 0.35 * Float(sin(2 * .pi * frequency * phase) * exp(-60 * phase)) : 0
        }
    }
    let music = directory.appending(path: "mixed.mov")
    try await writeMovie(music, videoSeconds: 0, sounds: [
        MovieSound(rate: 44_100, end: 5, sample: beat(80)),
        MovieSound(start: 0.25, end: 4, sample: beat(3_000)),
    ])
    let asset = AVURLAsset(url: music)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let duration = try await asset.load(.duration)
    let range = try await UnifyPCMStream.fullRange(tracks: tracks, fallback: duration)
    var rates: [Double] = []
    for track in tracks {
        let descriptions = try await track.load(.formatDescriptions)
        rates.append(try #require(descriptions.first?.audioStreamBasicDescription?.mSampleRate))
    }
    try #require(rates.sorted() == [44_100, 48_000])

    func pcm(_ tracks: [AVAssetTrack], rate: Double, channels: Int,
             on queue: isolated MediaReaderQueue) async throws -> [Float] {
        let reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: rate, channels: channels, timeRange: range)
        var samples: [Float] = []
        while let block = try reader.next() {
            let start = Int((block.start * rate).rounded()) * channels
            if samples.count < start { samples += Array(repeating: 0, count: start - samples.count) }
            try #require(start == samples.count)
            samples += block.samples
        }
        return samples
    }

    for (rate, channels) in [(11_025.0, 1), (16_000.0, 1), (48_000.0, 2)] {
        let mixed = try await pcm(tracks, rate: rate, channels: channels, on: queue)
        let first = try await pcm([tracks[0]], rate: rate, channels: channels, on: queue)
        let second = try await pcm([tracks[1]], rate: rate, channels: channels, on: queue)
        try #require(mixed.count == Int(5 * rate) * channels)
        try #require(first.contains { $0 != 0 } && second.contains { $0 != 0 })
        let summed = mixed.indices.map { ($0 < first.count ? first[$0] : 0) + ($0 < second.count ? second[$0] : 0) }
        #expect(summed == mixed)
        let repeated = try await pcm(tracks, rate: rate, channels: channels, on: queue)
        #expect(repeated.map(\.bitPattern) == mixed.map(\.bitPattern))
    }

    let items = (0..<3).map { index in
        UnifyItem(url: directory.appending(path: "\(index).png"), kind: .photo, width: 64, height: 36)
    }
    var options = UnifyOptions(style: .beatSync)
    options.audio.soundtrack = music
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let soundtrack = try await Unify.analyzeSoundtrack(music)
    #expect(abs((soundtrack.tempo ?? 0) - 120) < 2)
    #expect(!soundtrack.beats.isEmpty)
    let plan = try encoder.encode(Unify.plan(items: items, options: options, soundtrack: soundtrack))
    // The system's own rate conversion gave another envelope on most runs, so a few repeats expose any use of it.
    for _ in 0..<5 {
        let repeatAnalysis = try await Unify.analyzeSoundtrack(music)
        #expect(repeatAnalysis == soundtrack)
        let repeatPlan = try Unify.plan(items: items, options: options, soundtrack: repeatAnalysis)
        #expect(try encoder.encode(repeatPlan) == plan)
    }
}
