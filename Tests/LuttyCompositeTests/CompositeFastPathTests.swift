@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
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

    @Test func steadyVoiceIsOneRun() {
        let gain = CompositionVoiceGain(
            voiceStartSeconds: 0, editedDurationSeconds: 10, baseGain: 1,
            gainEnvelope: .unity, fadeInDuration: 0, fadeOutDuration: 0
        )
        var runs = 0
        gain.forEachRun(from: 48_000, count: 4_096, sampleRate: 48_000) { _, _ in runs += 1 }
        #expect(runs == 1)
    }

    @Test func cachedLabelsMatchFreshOnesAndFollowTheirSpec() throws {
        func bytes(_ spec: CompositeOverlayTextSpec, _ size: CGSize = CGSize(width: 64, height: 24),
                   title: String = "One") throws -> Data {
            let image = try #require(CompositeRenderer.renderTextOverlayImage(
                spec: spec, in: size, tokenContext: TextTokenContext(title: title)
            ))
            #expect(image.width == Int(size.width) && image.height == Int(size.height))
            return try #require(image.dataProvider?.data) as Data
        }
        let spec = CompositeOverlayTextSpec(text: "{title}", fontScale: 0.6, backgroundHex: "#203040")
        let fresh = try bytes(spec)
        let cached = try bytes(spec)
        #expect(cached == fresh)
        CompositeRasterCache.removeAll()
        #expect(try bytes(spec) == fresh)

        #expect(try bytes(spec, title: "Two") != fresh)
        var recolored = spec
        recolored.textColorHex = "#FF0000"
        #expect(try bytes(recolored) != fresh)
        #expect(try bytes(spec, CGSize(width: 65, height: 24)) != fresh)
        #expect(try bytes(spec) == fresh)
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
        let clips: [(name: String, times: [Double], sessionStart: Double)] = [
            ("steady", steady, 0), ("held", held, 0), ("edited", steady, 0.25),
        ]
        let engine = GradeEngine()
        // Every frame time and the point between each pair, on past the end.
        let targets = (82...126).map { CMTime(value: CMTimeValue($0) * 30, timescale: 600) }

        for clip in clips {
            let url = dir.appending(path: "\(clip.name).mov")
            try await writeClip(to: url, times: clip.times, sessionStart: clip.sessionStart)
            let source = CompositionSourceDescriptor(slotID: "clip", url: url)

            let sequential = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
            defer { sequential.close() }
            for tick in 0..<82 {
                _ = try sequential.frame(for: "clip", at: CMTime(value: CMTimeValue(tick) * 30, timescale: 600))
            }
            let decodedBefore = try #require(sequential.stats(for: "clip")).decodedFrames
            let sequentialFrames = try targets.map { try bytes(try sequential.frame(for: "clip", at: $0), engine) }

            for (index, target) in targets.enumerated() {
                let expected = sequentialFrames[index]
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
                if index + 2 < targets.count {
                    let next = try bytes(try jumping.frame(for: "clip", at: targets[index + 2]), engine)
                    #expect(next == sequentialFrames[index + 2], "\(clip.name) after \(target.seconds)")
                }
            }

            if clip.name == "steady" {
                let late = try await CompositionSourceReaderPool.open(sources: [source], engine: engine)
                defer { late.close() }
                _ = try late.frame(for: "clip", at: targets[20])
                #expect(try #require(late.stats(for: "clip")).decodedFrames < decodedBefore / 2)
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
