@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

/// Shortcuts in the compositor must give exactly what the direct way gives.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeFastPathTests {
    @Test func voiceGainRunsMatchThePerSampleGain() {
        let rate = 8_000.0
        let ducking = CompositionGainEnvelope(keyframes: [
            CompositionGainKeyframe(timeSeconds: 0.3, gain: 1),
            CompositionGainKeyframe(timeSeconds: 0.35, gain: 0.25),
            CompositionGainKeyframe(timeSeconds: 0.6, gain: 0.25),
            CompositionGainKeyframe(timeSeconds: 0.6, gain: 0.5),
            CompositionGainKeyframe(timeSeconds: 0.7, gain: 1),
        ])
        for envelope in [CompositionGainEnvelope.unity, ducking] {
            for (fadeIn, fadeOut) in [(0.0, 0.0), (0.05, 0.0), (0.0, 0.1), (0.7, 0.6)] {
                // Starts part way through a frame, and part way through the first block.
                let start = 0.100_03
                let duration = 0.9
                let gain = CompositionVoiceGain(
                    voiceStartSeconds: start, editedDurationSeconds: duration, baseGain: 0.8,
                    gainEnvelope: envelope, fadeInDuration: fadeIn, fadeOutDuration: fadeOut
                )
                var covered: Int64 = 0
                for block in [1, 63, 1_024, 4_096, 3_000, 817] {
                    var expectedOffset = 0
                    gain.forEachRun(from: covered, count: block, sampleRate: rate) { run, value in
                        #expect(run.lowerBound == expectedOffset && !run.isEmpty)
                        expectedOffset = run.upperBound
                        for offset in run {
                            let reference = Float(CompositionAudioVoice.evaluateEffectiveGain(
                                atMasterTime: Double(covered + Int64(offset)) / rate,
                                voiceStartSeconds: start, editedDurationSeconds: duration, baseGain: 0.8,
                                gainEnvelope: envelope, fadeInDuration: fadeIn, fadeOutDuration: fadeOut
                            ))
                            if value.bitPattern != reference.bitPattern {
                                Issue.record("Frame \(covered + Int64(offset)): \(value) instead of \(reference)")
                                return
                            }
                        }
                    }
                    #expect(expectedOffset == block)
                    covered += Int64(block)
                }
            }
        }
    }
}

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct CompositeFastPathTestsMedia {
    /// Frames at `times`, each with its own color. Starting the session late gives the movie an edit list.
    private func writeClip(to url: URL, times: [Double], sessionStart: Double = 0) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 36,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_000_000,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoMaxKeyFrameIntervalKey: 24,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 600
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: CMTime(seconds: sessionStart, preferredTimescale: 600))
        let context = CIContext()
        for (index, time) in times.enumerated() {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            let color = CIColor(red: CGFloat(index % 16) / 15, green: CGFloat(index / 16) / 7, blue: 0.3)
            context.render(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36)), to: pixels)
            #expect(adaptor.append(pixels, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: (times.last ?? 0) + 0.1, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func bytes(_ image: CIImage?, _ engine: GradeEngine) throws -> [UInt8] {
        let image = try #require(image)
        var pixels = [UInt8](repeating: 0, count: 64 * 36 * 4)
        engine.context.render(
            image, toBitmap: &pixels, rowBytes: 64 * 4, bounds: CGRect(x: 0, y: 0, width: 64, height: 36),
            format: .RGBA8, colorSpace: GradeEngine.sRGB
        )
        return pixels
    }

    @Test func lateFramesMatchDecodingFromTheStart() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttySkipAhead-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let steady = (0..<60).map { Double($0) / 10 }
        // A screen recording that stands still for four seconds.
        let held = (0..<11).map { Double($0) / 10 } + (0..<10).map { 5 + Double($0) / 10 }
        // Twentieths of a second: part way in, around the key frame at 4.8 s or the end of the pause at 5 s,
        // later in the same run of frames, the last frame, and past the end.
        let clips: [(name: String, times: [Double], sessionStart: Double, ticks: [Int])] = [
            ("steady", steady, 0, [82, 95, 96, 97, 104, 118, 126]),
            ("held", held, 0, [82, 99, 100, 101, 104, 118, 126]),
            ("edited", steady, 0.25, [82, 90, 91, 92, 104, 113, 126]),
        ]
        func time(_ tick: Int) -> CMTime { CMTime(value: CMTimeValue(tick) * 30, timescale: 600) }
        let engine = GradeEngine()

        for clip in clips {
            let url = dir.appending(path: "\(clip.name).mov")
            try await writeClip(to: url, times: clip.times, sessionStart: clip.sessionStart)
            let source = CompositionSourceDescriptor(slotID: "clip", url: url)

            let sequential = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
            defer { sequential.close() }
            var sequentialFrames: [Int: [UInt8]] = [:]
            for tick in 0...126 {
                let frame = try sequential.frame(for: "clip", at: time(tick))
                if clip.ticks.contains(tick) { sequentialFrames[tick] = try bytes(frame, engine) }
            }
            let decodedInAll = try #require(sequential.stats(for: "clip")).decodedFrames
            #expect(Set(sequentialFrames.values).count > 3, "\(clip.name) must show different frames")

            for (index, tick) in clip.ticks.enumerated() {
                let target = time(tick)
                let expected = try #require(sequentialFrames[tick])
                let fresh = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
                defer { fresh.close() }
                #expect(try bytes(try fresh.frame(for: "clip", at: target), engine) == expected,
                        "\(clip.name) at \(target.seconds)")

                let jumping = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
                defer { jumping.close() }
                _ = try jumping.frame(for: "clip", at: .zero)
                #expect(try bytes(try jumping.frame(for: "clip", at: target), engine) == expected,
                        "\(clip.name) from zero to \(target.seconds)")
                // It carries on from there as before.
                if index + 1 < clip.ticks.count {
                    let next = clip.ticks[index + 1]
                    #expect(try bytes(try jumping.frame(for: "clip", at: time(next)), engine) == sequentialFrames[next],
                            "\(clip.name) after \(target.seconds)")
                }
            }

            if clip.name == "steady" {
                let late = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
                defer { late.close() }
                _ = try late.frame(for: "clip", at: time(102))
                #expect(try #require(late.stats(for: "clip")).decodedFrames < decodedInAll / 2)
            }

            // Going backwards, step after step, finds the same frames without reading from the start each time.
            let backwards = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
            defer { backwards.close() }
            for tick in clip.ticks.reversed() {
                let before = try #require(backwards.stats(for: "clip")).decodedFrames
                #expect(try bytes(try backwards.frame(for: "clip", at: time(tick)), engine) == sequentialFrames[tick],
                        "\(clip.name) back to \(time(tick).seconds)")
                if clip.name == "steady" {
                    #expect(try #require(backwards.stats(for: "clip")).decodedFrames - before < decodedInAll / 3)
                }
            }
        }
    }

    @Test func overlappedExportKeepsFrameOrder() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyOverlap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        struct Ramp: CompositionFrameRenderer {
            func renderFrame(at masterTime: CMTime, frameIndex: Int) throws -> CIImage {
                let level = CGFloat(frameIndex + 1) / 12
                return CIImage(color: CIColor(red: level, green: level, blue: level))
                    .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
            }
        }
        let destination = dir.appending(path: "ramp.mp4")
        let result = try await CompositionExportPipeline.export(
            duration: CMTime(value: 10, timescale: 30),
            frameRate: .rate30,
            canvasSize: CGSize(width: 64, height: 36),
            delivery: CompositionDeliverySettings(container: .mp4, codec: .h264, videoBitrate: 2_000_000),
            video: Ramp(),
            audio: nil,
            to: destination
        )
        #expect(result.videoFramesWritten == 10)

        let engine = GradeEngine()
        let pool = try await CompositionSourceReaderPool.open(
            sources: [CompositionSourceDescriptor(slotID: "clip", url: destination)], engine: engine
        )
        defer { pool.close() }
        var levels: [UInt8] = []
        for index in 0..<10 {
            let frame = try pool.frame(for: "clip", at: CMTime(value: CMTimeValue(index), timescale: 30))
            levels.append(try bytes(frame, engine)[(18 * 64 + 32) * 4])
        }
        for (earlier, later) in zip(levels, levels.dropFirst()) {
            #expect(later > earlier, "\(levels)")
        }
    }
}
