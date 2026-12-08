@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyUnifyDeterminism-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyFingerprintDetectsReplacementAndTruncation() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "imported.cube")
    let link = directory.appending(path: "alias.cube")
    #expect(UnifyFileFingerprint.resolved(file) == nil)
    #expect(UnifyFileFingerprint.resolved(directory) == nil)
    try Data([1, 2, 3]).write(to: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let original = try #require(UnifyFileFingerprint.resolved(file))
    #expect(UnifyFileFingerprint.resolved(link) == original)
    #expect(UnifyFileFingerprint.resolved(file) == original)
    let modified = try #require(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)

    try Data([4, 5, 6]).write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    let replacement = try #require(UnifyFileFingerprint.resolved(file))
    #expect(replacement != original)
    #expect(UnifyFileFingerprint.resolved(link) == replacement)

    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 1)
    try handle.close()
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    let truncated = try #require(UnifyFileFingerprint.resolved(file))
    #expect(truncated != replacement)
    #expect(UnifyFileFingerprint.resolved(link) == truncated)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyLoudestWindowMatchesSequentialReference() {
    func reference(_ activity: UnifyActivity, length: Double, range: ClosedRange<Double>) -> Double {
        guard length < range.upperBound - range.lowerBound, !activity.levels.isEmpty else { return range.lowerBound }
        let step = activity.binSeconds
        var start = range.lowerBound
        var best = start
        var highest = -1.0
        while start + length <= range.upperBound + 1e-9 {
            let first = max(0, Int((start / step).rounded()))
            let end = min(activity.levels.count, Int(((start + length) / step).rounded()))
            var energy = 0.0
            if first < end {
                for bin in first..<end { energy += Double(activity.levels[bin] * activity.levels[bin]) }
            }
            if energy > highest + 1e-12 {
                highest = energy
                best = start
            }
            start += step
        }
        return min(best, range.upperBound - length)
    }

    let envelopes: [[Float]] = [
        [], [0, 0, 0, 0], [0, 0.5, 0.5, 0, 0.5, 0.5], [0, .nan, 0.5, .infinity],
        [0, 0.0004, 0.5, 0.35, 0.001, 0.500001, 0, 0.75],
        (0..<1_000).map { Float(($0 * 17) % 23) / 23 * pow(0.1, Float($0 % 11)) },
    ]
    for levels in envelopes {
        let activity = UnifyActivity(binSeconds: 0.05, levels: levels)
        for range in [-0.06...0.28, 0.025...0.398, 0.0...50.0] {
            for length in [0.0, 0.07, 0.10, 0.243, 0.7, 13.35] {
                let actual = activity.loudestWindow(length: length, in: range)
                #expect(actual.bitPattern == reference(activity, length: length, range: range).bitPattern)
            }
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func unifyStereoResamplingIgnoresChunkBoundaries() throws {
    let frameCount = 8_192
    var samples: [Float] = []
    for frame in 0..<frameCount {
        samples.append(Float(sin(Double(frame) * 0.07)))
        samples.append(Float(cos(Double(frame) * 0.13)) * 0.5)
    }
    func converted(blockFrames: Int) throws -> [UInt32] {
        let converter = try UnifyResampler(from: 44_100, to: 48_000, channels: 2)
        var result: [Float] = []
        for start in stride(from: 0, to: frameCount, by: blockFrames) {
            let end = min(frameCount, start + blockFrames)
            result += try converter.convert(Array(samples[(start * 2)..<(end * 2)]))
        }
        result += try converter.finish()
        return result.map(\.bitPattern)
    }
    let whole = try converted(blockFrames: frameCount)
    #expect(abs(whole.count / 2 - Int((Double(frameCount) * 48_000 / 44_100).rounded())) <= 1)
    for blockFrames in [27, 333, 4_096] {
        #expect(try converted(blockFrames: blockFrames) == whole)
    }
}

private func writeMixedNativeRateSoundtrack(_ url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let rates: [Int32] = [44_100, 48_000]
    let formats = try rates.map {
        try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double($0),
                                   channels: 1, interleaved: true))
    }
    let inputs = formats.map { format in
        AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ], sourceFormatHint: format.formatDescription)
    }
    for input in inputs {
        try #require(writer.canAdd(input))
        writer.add(input)
    }
    try #require(writer.startWriting())
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    let starts = [0, 12_000]
    let ends = [5 * Int(rates[0]), 4 * Int(rates[1])]
    var cursor = starts
    var lastProgress = ContinuousClock.now
    while cursor != ends {
        try #require(writer.status == .writing)
        var progressed = false
        for index in inputs.indices where cursor[index] < ends[index] && inputs[index].isReadyForMoreMediaData {
            let count = min(4_096, ends[index] - cursor[index])
            let rate = rates[index]
            let values = (0..<count).map { offset -> Float in
                let time = Double(cursor[index] + offset) / Double(rate)
                let phase = (time + 0.375).truncatingRemainder(dividingBy: 0.5)
                guard phase < 0.075 else { return 0 }
                let frequency = index == 0 ? 80.0 : 3_000.0
                return 0.35 * Float(sin(2 * .pi * frequency * phase) * exp(-60 * phase))
            }
            let size = count * MemoryLayout<Float>.size
            var storage: CMBlockBuffer?
            try #require(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
                blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size,
                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &storage) == noErr)
            let block = try #require(storage)
            let copyStatus = values.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                              offsetIntoDestination: 0, dataLength: size)
            }
            try #require(copyStatus == noErr)
            var sample: CMSampleBuffer?
            let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block,
                formatDescription: formats[index].formatDescription, sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(cursor[index]), timescale: rate),
                packetDescriptions: nil, sampleBufferOut: &sample)
            try #require(status == noErr)
            let buffer = try #require(sample)
            try #require(inputs[index].append(buffer))
            cursor[index] += count
            if cursor[index] == ends[index] { inputs[index].markAsFinished() }
            progressed = true
        }
        if progressed {
            lastProgress = ContinuousClock.now
        } else {
            try #require(ContinuousClock.now - lastProgress < .seconds(5))
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    await writer.finishWriting()
    try #require(writer.status == .completed)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func unifyMixedNativeRatesProduceExactPCMAndPlans() async throws {
    try await checkMixedNativeRates(on: MediaReaderQueue("test.unify.pcm"))
}

private func checkMixedNativeRates(on queue: isolated MediaReaderQueue) async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let music = directory.appending(path: "mixed.mov")
    try await writeMixedNativeRateSoundtrack(music)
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
    for _ in 0..<3 {
        let repeatAnalysis = try await Unify.analyzeSoundtrack(music)
        #expect(repeatAnalysis == soundtrack)
        let repeatPlan = try Unify.plan(items: items, options: options, soundtrack: repeatAnalysis)
        #expect(try encoder.encode(repeatPlan) == plan)
    }
}
