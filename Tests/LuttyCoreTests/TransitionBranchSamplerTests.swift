@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore

/// The streaming sampler must choose the frame that decoding a window around each target would choose.
@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct TransitionBranchSamplerTests {
    private static var settings: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    private static let frameDuration = CMTime(value: 1, timescale: 30)

    @Test func farCutMatchesTheWindowSamplerItReplaced() async throws {
        try await withTrack(frameTimes: (0..<120).map { $0 * 20 }) { asset, track in
            // Both sides of a far cut shared one window, so each lookup decoded its own.
            let window = WindowSampler(asset: asset, track: track)
            let outgoing = sampler(asset, track)
            let incoming = sampler(asset, track)
            for step in 0..<15 {
                let offset = CMTime(value: Int64(step), timescale: 30)
                for (side, start) in [(outgoing, 0.75), (incoming, 2.9)] {
                    let target = CMTime(seconds: start, preferredTimescale: 600) + offset
                    let expected = try #require(pixels(window.pixelBuffer(at: target)))
                    #expect(pixels(side.pixelBuffer(at: target)) == expected, "\(target.seconds)")
                }
            }
        }
    }

    @Test func nearCutsAndLongTransitionsMatchAFreshWindow() async throws {
        try await withTrack(frameTimes: (0..<120).map { $0 * 20 }) { asset, track in
            // Sides 0.3 seconds apart, then one transition of 3.2 seconds, longer than a window.
            try compare(asset, track, targets: (0..<12).map { 1 + Double($0) / 24 })
            try compare(asset, track, targets: (0..<12).map { 1.3 + Double($0) / 24 })
            try compare(asset, track, targets: (0..<33).map { 0.4 + Double($0) * 0.1 })
        }
    }

    @Test func variableFrameRateGapsSeeksAndEndsMatchAFreshWindow() async throws {
        // Uneven steps, with gaps of 0.4 and 1.75 seconds that no frame is close enough to fill.
        var times: [Int] = []
        var time = 0
        for index in 0..<70 {
            times.append(time)
            time += index == 25 ? 240 : index == 45 ? 1_050 : [10, 20, 35, 20, 15][index % 5]
        }
        let end = Double(time) / 600
        try await withTrack(frameTimes: times) { asset, track in
            try compare(asset, track, targets: stride(from: 0, to: end + 0.3, by: 0.09).map { $0 })
            // Backwards, repeated, far ahead and past the end.
            try compare(asset, track, targets: [0.5, 0.45, 0.45, 2.4, 0.1, end - 0.01, end, end + 1, 0.2])
        }
    }

    @Test func stoppingStartsAgain() async throws {
        try await withTrack(frameTimes: (0..<30).map { $0 * 20 }) { asset, track in
            let stream = sampler(asset, track)
            let target = CMTime(value: 300, timescale: 600)
            let first = try #require(pixels(stream.pixelBuffer(at: target)))
            stream.stop()
            #expect(pixels(stream.pixelBuffer(at: target)) == first)
            #expect(stream.pixelBuffer(at: .invalid) == nil)
        }
    }

    private func sampler(_ asset: AVAsset, _ track: AVAssetTrack) -> TransitionBranchSampler {
        TransitionBranchSampler(asset: asset, track: track, decodeSettings: Self.settings, frameDuration: Self.frameDuration)
    }

    private func compare(_ asset: AVURLAsset, _ track: AVAssetTrack, targets: [Double]) throws {
        let stream = sampler(asset, track)
        for seconds in targets {
            let target = CMTime(seconds: seconds, preferredTimescale: 600)
            let expected = pixels(WindowSampler(asset: asset, track: track).pixelBuffer(at: target))
            #expect(pixels(stream.pixelBuffer(at: target)) == expected, "\(seconds)")
        }
    }

    private func pixels(_ buffer: CVPixelBuffer?) -> Data? {
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var data = Data()
        for row in 0..<CVPixelBufferGetHeight(buffer) {
            data.append(Data(bytes: base + row * rowBytes, count: CVPixelBufferGetWidth(buffer) * 4))
        }
        return data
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
                        pixel[0] = UInt8(16 + index % 12 * 18)
                        pixel[1] = UInt8(16 + index / 12 * 18)
                        pixel[2] = UInt8(x * 4)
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

/// The sampler that `TransitionBranchSampler` replaced: it decodes 1.6 seconds and answers from them while it can.
private final class WindowSampler {
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let frameDuration = CMTime(value: 1, timescale: 30)
    private var cache: [(time: CMTime, buffer: CVPixelBuffer)] = []
    private var cachedWindow: CMTimeRange?

    init(asset: AVURLAsset, track: AVAssetTrack) {
        self.asset = asset
        self.track = track
    }

    func pixelBuffer(at sourceTime: CMTime) -> CVPixelBuffer? {
        if let hit = nearestCached(to: sourceTime) { return hit }
        decodeWindow(around: sourceTime)
        return nearestCached(to: sourceTime)
    }

    private func nearestCached(to target: CMTime) -> CVPixelBuffer? {
        guard let cachedWindow,
              target >= cachedWindow.start - frameDuration,
              target <= cachedWindow.end + frameDuration,
              !cache.isEmpty else { return nil }
        var best: (delta: Double, buffer: CVPixelBuffer)?
        for entry in cache {
            let delta = abs((entry.time - target).seconds)
            if delta < (best?.delta ?? .infinity) { best = (delta, entry.buffer) }
        }
        let tolerance = max(0.08, frameDuration.seconds * 2.5)
        if let best, best.delta <= tolerance { return best.buffer }
        return cache.last?.buffer
    }

    private func decodeWindow(around center: CMTime) {
        let start = CMTime(seconds: max(0, center.seconds - 0.15), preferredTimescale: TimelineEdits.timeScale)
        let span = CMTime(seconds: 1.6, preferredTimescale: TimelineEdits.timeScale)
        guard let reader = try? AVAssetReader(asset: asset) else { return }
        reader.timeRange = CMTimeRange(start: start, duration: span)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return }
        reader.add(output)
        guard reader.startReading() else { return }
        var decoded: [(time: CMTime, buffer: CVPixelBuffer)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            if time.isNumeric {
                decoded.append((time, pixelBuffer))
                if decoded.count >= 180 { break }
            }
        }
        reader.cancelReading()
        if let first = decoded.first?.time, let last = decoded.last?.time {
            cache = decoded
            cachedWindow = CMTimeRange(start: first, end: max(first, last))
        }
    }
}
