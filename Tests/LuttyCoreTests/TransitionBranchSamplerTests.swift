@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// During a transition, each side must show the frame nearest in time, however the frames are spaced.
@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct TransitionBranchSamplerTests {
    @Test func bothSidesOfACutShowTheNearestFrame() async throws {
        let steady = (0..<120).map { $0 * 20 }
        try await withTrack(frameTimes: steady) { asset, track in
            // A far cut, read by two samplers in turn, and then cuts and transitions of different lengths.
            let outgoing = sampler(asset, track), incoming = sampler(asset, track)
            for step in 0..<15 {
                try expectNearest(outgoing, at: 0.75 + Double(step) / 30, frameTimes: steady)
                try expectNearest(incoming, at: 2.9 + Double(step) / 30, frameTimes: steady)
            }
            let runs: [(start: Double, step: Double, count: Int)] = [(1, 1.0 / 24, 12), (1.3, 1.0 / 24, 12), (0.4, 0.1, 33)]
            for run in runs {
                let stream = sampler(asset, track)
                for index in 0..<run.count {
                    try expectNearest(stream, at: run.start + Double(index) * run.step, frameTimes: steady)
                }
            }
        }

        // Uneven steps, with gaps of 0.4 and 1.75 seconds that no frame is close enough to fill.
        var uneven: [Int] = []
        var time = 0
        for index in 0..<70 {
            uneven.append(time)
            time += index == 25 ? 240 : index == 45 ? 1_050 : [10, 20, 35, 20, 15][index % 5]
        }
        let end = Double(time) / 600
        try await withTrack(frameTimes: uneven) { [uneven] asset, track in
            let stream = sampler(asset, track)
            for target in stride(from: 0, to: end, by: 0.09) { try expectNearest(stream, at: target, frameTimes: uneven) }
            // Backwards, repeated, far ahead and past the end.
            for target in [0.5, 0.45, 0.45, 2.4, 0.1, end - 0.01] {
                try expectNearest(stream, at: target, frameTimes: uneven)
            }
            #expect(stream.pixelBuffer(at: CMTime(seconds: end + 1, preferredTimescale: 600)) == nil)
            try expectNearest(stream, at: 0.2, frameTimes: uneven)
        }
    }

    private func sampler(_ asset: AVAsset, _ track: AVAssetTrack) -> TransitionBranchSampler {
        TransitionBranchSampler(asset: asset, track: track,
                                decodeSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA],
                                frameDuration: CMTime(value: 1, timescale: 30))
    }

    /// Expects the nearest frame of the 1.6 seconds that start 0.15 seconds before the target. If none is close,
    /// expects the last frame of them, or nothing when even that one is over well before the target.
    private func expectNearest(_ sampler: TransitionBranchSampler, at seconds: Double, frameTimes: [Int]) throws {
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        let shown = try frameIndex(sampler.pixelBuffer(at: target))
        let times = frameTimes.map { Double($0) / 600 }
        let start = max(0, target.seconds - 0.15)
        // A frame still on screen at the start counts from there.
        let last = try #require(times.lastIndex { $0 < start + 1.6 })
        let distances = times.map { abs($0 - target.seconds) }
        let nearest = try #require(distances.min())
        if nearest <= 1 / 12 {
            let index = try #require(shown, "\(seconds) s")
            try #require(times.indices.contains(index))
            #expect(abs(distances[index] - nearest) < 1e-9, "\(seconds) s shows frame \(index)")
        } else {
            #expect(shown == (max(times[last], start) + 1 / 30 < target.seconds ? nil : last), "\(seconds) s")
        }
    }

    /// Reads back the index that `withTrack` paints as two shades of grey, which survive encoding.
    private func frameIndex(_ buffer: CVPixelBuffer?) throws -> Int? {
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let row = base.assumingMemoryBound(to: UInt8.self) + 18 * CVPixelBufferGetBytesPerRow(buffer)
        func digit(_ value: UInt8) -> Int { Int(((Double(value) - 16) / 18).rounded()) }
        return digit(row[16 * 4]) + 12 * digit(row[48 * 4])
    }

    /// Writes a 64×36 clip whose frames all differ, at the given times in 600ths of a second.
    private func withTrack(frameTimes: [Int], _ body: (AVURLAsset, AVAssetTrack) throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "LuttyBranchSampler-\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 36,
        ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 600
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for (index, time) in frameTimes.enumerated() {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing && ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(2))
            }
            var created: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_32BGRA, nil, &created)
            let buffer = try #require(created)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<36 {
                    for x in 0..<64 {
                        let pixel = bytes + y * rowBytes + x * 4
                        let shade = UInt8(16 + (x < 32 ? index % 12 : index / 12) * 18)
                        for channel in 0..<3 { pixel[channel] = shade }
                        pixel[3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try #require(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(time), timescale: 600)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        try body(asset, track)
    }
}
