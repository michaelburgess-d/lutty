import AVFoundation
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// The backward pass drops frames it can't hold and decodes them again. That must never change the track.
@Suite("Brush tracking reader", .serialized, .timeLimit(.minutes(2)))
struct BrushTrackingReaderTests {
    private static let width = 160
    private static let height = 90

    /// A textured patch that drifts right over a plain background.
    private static func writeClip(to url: URL, times: [CMTime], end: CMTime) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 24, AVVideoAverageBitRateKey: 2_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 600
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.cacheIntermediates: false])
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let background = CIImage(color: CIColor(red: 0.3, green: 0.35, blue: 0.4)).cropped(to: bounds)
        for time in times {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing && ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(2))
            }
            let patch = CIFilter(name: "CICheckerboardGenerator", parameters: [
                "inputCenter": CIVector(x: 0, y: 0), "inputWidth": 5.0, "inputSharpness": 1.0,
                "inputColor0": CIColor(red: 0.9, green: 0.2, blue: 0.1), "inputColor1": CIColor(red: 0.1, green: 0.8, blue: 0.9),
            ])!.outputImage!
                .cropped(to: CGRect(x: 0, y: 0, width: 26, height: 26))
                .transformed(by: CGAffineTransform(translationX: 30 + CGFloat(time.seconds) * 14, y: 32))
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            let target = try #require(buffer)
            context.render(patch.composited(over: background), to: target, bounds: bounds, colorSpace: GradeEngine.sRGB)
            try #require(adaptor.append(target, withPresentationTime: time))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    private static func track(_ clip: URL, from anchor: Double, batchBytes: Int) async throws -> BrushMotionTrack {
        try await BrushMotionTracker.trackBrush(
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: (43 + anchor * 14) / Double(width), y: 0.5)],
                                       radius: 0.08, hardness: 0.9)],
            anchorTime: anchor, source: clip, timeline: TimelineEdits(), scope: .clip, backwardBatchBytes: batchBytes
        )
    }

    /// The dense burst has more frames than one chunk may hold, so the read crosses chunks as well as batches.
    @Test func theBatchLimitDoesNotChangeTheTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "brush-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appending(path: "clip.mp4")
        let steps: [Int64] = Array(repeating: 50, count: 6) + Array(repeating: 4, count: 72) + [50, 50]
        var times: [CMTime] = []
        var ticks: Int64 = 0
        for step in steps {
            times.append(CMTime(value: ticks, timescale: 600))
            ticks += step
        }
        try await Self.writeClip(to: clip, times: times, end: CMTime(value: ticks, timescale: 600))
        let anchor = try #require(times.last).seconds

        let whole = try await Self.track(clip, from: anchor, batchBytes: .max)
        // Every frame is there. A reader also returns the frame its range starts in, moved to that start, so one
        // more sits at each chunk boundary.
        let tracked = whole.keyframes.map { Int64(($0.sourceTime * 600).rounded()) }
        #expect(Set(times.map(\.value)).isSubset(of: tracked) && tracked.count <= times.count + 4)
        // The patch drifts right, so going back in time it sits further left.
        let first = try #require(whole.keyframes.first)
        #expect(abs(first.tx + anchor * 14 / Double(Self.width)) < 0.03, "The track starts at \(first.tx)")
        // Room for about twelve frames, so that a chunk is decoded again several times.
        let batched = try await Self.track(clip, from: anchor, batchBytes: Self.width * Self.height * 4 * 12)
        #expect(batched == whole)
    }
}
