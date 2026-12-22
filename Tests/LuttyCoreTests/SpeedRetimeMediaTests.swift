@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct SpeedRetimeMediaTests {
    private static let toneHz = 440.0

    @Test func audioPitchModesKeepPitchVarispeedAndMute() async throws {
        // What each mode does to a 440 Hz tone, before encoding.
        let sourceDuration = CMTime(value: 1, timescale: 1)
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        for (rate, mode, expected) in [
            (half, SegmentAudioSpeedMode.keepPitch, 440.0), (double, .keepPitch, 440),
            (half, .varispeed, 220), (double, .varispeed, 880), (half, .mute, nil),
        ] as [(RationalRate, SegmentAudioSpeedMode, Double?)] {
            var edits = TimelineEdits()
            let shot = try #require(edits.segments(sourceDuration: sourceDuration).first).id
            let changed = edits.setSpeed(segmentID: shot, rate: rate, audioMode: mode, sourceDuration: sourceDuration)
            try #require(changed)
            let plan = try RetimedAudioPlan(segments: edits.segments(sourceDuration: sourceDuration),
                                            trackRange: CMTimeRange(start: .zero, duration: sourceDuration), sampleRate: 48_000)
            let sound = try render(plan, frequencies: [Self.toneHz])
            #expect(sound.count == Int(48_000 / rate.value))
            if let expected {
                let heard = dominantFrequency(in: sound, range: 100...1_200)
                #expect(abs(heard - expected) < 12, "\(rate.value)× \(mode) plays \(heard) Hz")
            } else {
                #expect(sound.allSatisfy { $0 == 0 }, "\(rate.value)× \(mode)")
            }
        }

        // Every channel of a 5.1 track keeps its own sound.
        let frequencies: [Double] = [330, 440, 550, 660, 770, 880]
        for (rate, edited) in [(half, Int64(96_000)), (double, 24_000)] {
            let shot = TimelineSegment(kind: .clip, rationalRate: rate, startTime: .zero,
                                       endTime: CMTime(value: edited, timescale: 48_000),
                                       sourceStartTime: .zero, sourceEndTime: sourceDuration)
            let plan = try RetimedAudioPlan(segments: [shot], trackRange: CMTimeRange(start: .zero, duration: sourceDuration),
                                            sampleRate: 48_000)
            let sound = try render(plan, frequencies: frequencies, layout: taggedLayoutData(kAudioChannelLayoutTag_MPEG_5_1_B))
            let middle = Int(edited) / 2
            for (channel, frequency) in frequencies.enumerated() {
                let lane = (middle - 2_400..<middle + 2_400).map { sound[$0 * 6 + channel] }
                let own = toneAmplitude(lane, frequency: frequency)
                let others = (frequencies.filter { $0 != frequency } + [frequency / 2, frequency * 2]).map {
                    toneAmplitude(lane, frequency: $0)
                }
                #expect(own > 0.05 && own > 3 * (others.max() ?? 0), "\(rate.value)×, channel \(channel)")
            }
        }

        // One export: 0.5 s at normal speed, 1 s at half speed, a silent 0.5 s freeze, then 0.5 s at normal speed.
        try await TempDirectory.withTemporaryDirectory { folder in
            let source = try await toneClip(in: folder, seconds: 1.5, frameRate: FrameRate(numerator: 20))
            let duration = CMTime(value: 3, timescale: 2)
            var grade = Grade()
            let second = grade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: duration)
            let third = grade.timeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: duration)
            let slowed = grade.timeline.setSpeed(segmentID: try #require(second), rate: half, audioMode: .keepPitch,
                                                 slowMotionMethod: .nearest, sourceDuration: duration)
            let hold = grade.timeline.insertFreezeFrame(at: CMTime(value: 1, timescale: 1),
                                                        duration: CMTime(value: 1, timescale: 2), sourceDuration: duration)
            try #require(third != nil && slowed && hold != nil)
            let output = folder.appending(path: "speeds.mov")
            try await ProductionExport.run(
                source: source, grade: grade, destination: output, preset: "custom", aspect: "keep", includeLocation: false,
                settings: ["container": "mov", "audioMode": "mono", "audioKbps": "128"])
            let audio = try await decodeAudio(output)
            try #require(audio.channels == 1 && audio.rate == 48_000 && audio.frames >= 118_000)
            let heard = dominantFrequency(in: Array(audio.samples[28_800..<67_200]), range: 150...1_000)
            #expect(abs(heard - Self.toneHz) < 10, "Half speed plays \(heard) Hz")
            #expect(audio.samples[76_800..<91_200].allSatisfy { abs($0) < 0.001 })
            // The tone itself never moves more than 0.02 between samples. A click moves more than 0.1.
            for join in [24_000, 72_000, 96_000] {
                let window = audio.samples[(join - 2_400)...(join + 2_400)]
                let step = zip(window, window.dropFirst()).map { abs($1 - $0) }.max() ?? 0
                #expect(step < 0.05, "A click of \(step) at frame \(join)")
            }
        }
    }

    @Test func speedRampExportAndAudioCacheHit() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let source = try await toneClip(in: folder, seconds: 1, frameRate: FrameRate(numerator: 15))
            let sourceDuration = CMTime(value: 1, timescale: 1)
            let ramp = SpeedRamp.pulseSlowMo(dipRate: 0.25)
            var grade = Grade()
            let shot = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
            let changed = grade.timeline.setSpeedRamp(segmentID: shot, ramp: ramp, audioMode: .keepPitch,
                                                      slowMotionMethod: .nearest, sourceDuration: sourceDuration)
            try #require(changed)

            let expectedDuration = ramp.editedDuration(forSourceDuration: sourceDuration).seconds
            let output = folder.appending(path: "ramp.mov")
            try await ProductionExport.run(
                source: source, grade: grade, destination: output, preset: "custom", aspect: "keep", includeLocation: false,
                settings: ["container": "mov", "audioMode": "mono", "audioKbps": "128"])
            let asset = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let duration = try await asset.load(.duration).seconds
            #expect(abs(duration - expectedDuration) < 0.1, "\(duration) s, not \(expectedDuration) s")
            #expect(try await decodeAudio(output).samples.contains { abs($0) > 0.02 })

            // A second render of the same ramp comes from the cache.
            let cache = AnalysisCache(directory: folder.appending(path: "cache", directoryHint: .isDirectory))
            let editedFrames = Int64((expectedDuration * 48_000).rounded())
            let identity = RampAudioRenderer.CacheIdentity(sourceURL: source, trackID: 1, sourceStart: 0, sourceEnd: 48_000)
            func render(_ pull: @escaping IsolatedTimePitch.Pull) throws -> (samples: [Float], cacheHit: Bool) {
                let result = try RampAudioRenderer.render(
                    ramp: ramp, audioMode: .keepPitch, sampleRate: 48_000, channels: 1, layout: nil,
                    sourceFrameCount: 48_000, editedFrameCount: editedFrames, pull: pull, cacheIdentity: identity, cache: cache)
                return (result.samples, result.cacheHit)
            }
            let first = try render { buffer, start in
                for index in 0..<buffer.count {
                    let frame = start + Int64(index)
                    buffer[index] = (0..<48_000).contains(frame) ? Self.tone(at: frame, Self.toneHz) : 0
                }
            }
            #expect(!first.cacheHit && first.samples.count == Int(editedFrames))
            let second = try render { _, _ in Issue.record("A cached render read the source") }
            #expect(second.cacheHit && second.samples == first.samples)
        }
    }

    @Test func highFPSConform120To30MapsEveryFrameOneToOne() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyHighFPSConform-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 60 uniquely colored frames at 120 fps = 0.50 s source.
        // Encode frame index i (0..<60) cleanly across (R, G, B) in 4×4×4 bins (64 distinct colors well separated by 72).
        let source = dir.appending(path: "src120.mov")
        try await writeTestVideo(to: source, frameRate: FrameRate(numerator: 120), frameCount: 60) { index in
            let r = UInt8(((index / 16) % 4) * 72 + 20)
            let g = UInt8(((index / 4) % 4) * 72 + 20)
            let b = UInt8((index % 4) * 72 + 20)
            return (r, g, b)
        }

        var grade = Grade()
        let sourceDuration = CMTime(value: 60, timescale: 120)
        let conformedOK = grade.timeline.conform(
            sourceFPS: 120.0,
            sourceFrameDuration: CMTime(value: 1, timescale: 120),
            to: .rate30,
            sourceDuration: sourceDuration
        )
        try #require(conformedOK)

        let out = dir.appending(path: "conformed30.mov")
        try await ProductionExport.run(
            source: source, grade: grade, destination: out,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mov", "codec": "prores"]
        )

        let asset = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let outDuration = try await asset.load(.duration).seconds
        #expect(abs(outDuration - 2.0) < 0.04, "Conformed duration=\(outDuration), expected 2.0 s")
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let outFPS = Double(try await track.load(.nominalFrameRate))
        #expect(abs(outFPS - 30.0) < 0.5, "Conformed fps=\(outFPS), expected 30 fps")

        let decodedIndices = try decodeFrames(from: asset, track: track, colorIndex)
        #expect(decodedIndices == Array(0..<60), "Expected exact 1:1 frames 0..<60, got count=\(decodedIndices.count)")
    }

    @Test func slowMotionBlendAndOpticalFlowMatchPreviewAndExport() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            // A white bar that moves 4 pixels a frame, from x = 8. At half speed, output frame 1 is halfway between
            // source frames 0 and 1, whose bars are centred at 9.5 and 13.5.
            let bar = folder.appending(path: "bar.mov")
            try await writeTestVideo(to: bar, frameRate: FrameRate(numerator: 20), frameCount: 4, colorForPixel: { index, x, _ in
                (8 + index * 4..<12 + index * 4).contains(x) ? (240, 240, 240) : (20, 20, 20)
            })
            let blended = try await halfSpeedFrames(of: bar, method: .blend, in: folder)
            let row = 18 * blended.width
            func brightness(_ x: Int) -> UInt8 { blended.exported[1][(row + x) * 4] }
            #expect(brightness(9) > 120 && brightness(13) > 120 && brightness(45) < 40,
                    "Both bars should show: \(brightness(9)), \(brightness(13)) on \(brightness(45))")
            #expect(blended.previewDifference < 8)

            let flowed = try await halfSpeedFrames(of: bar, method: .opticalFlow, in: folder)
            let bright = (0..<flowed.width).map { (x: Double($0), value: Double(flowed.exported[1][(row + $0) * 4])) }
                .filter { $0.value > 80 }
            #expect(bright.contains { $0.value > 120 })
            let centre = bright.reduce(0) { $0 + $1.x * $1.value } / bright.reduce(0) { $0 + $1.value }
            #expect(abs(centre - 11.5) < 1.5, "The bar is centred at \(centre)")
            #expect(flowed.previewDifference < 12)

            // Display P3 with a clean aperture smaller than the coded picture. Made-up frames must not flicker.
            let tagged = folder.appending(path: "p3.mov")
            try await writeTaggedCleanApertureVideo(to: tagged, codedWidth: 80, codedHeight: 48, cleanWidth: 64, cleanHeight: 36,
                                                    fps: 20, frameCount: 4)
            let steady = try await halfSpeedFrames(of: tagged, method: .opticalFlow, in: folder)
            let centrePixel = (steady.height / 2 * steady.width + steady.width / 2) * 4
            for channel in 0..<3 {
                let values = steady.exported.map { Int($0[centrePixel + channel]) }
                #expect(values[1] >= min(values[0], values[2]) - 12 && values[1] <= max(values[0], values[2]) + 12,
                        "Channel \(channel) flickers: \(values)")
            }
            #expect(steady.previewDifference < 12)
        }
    }

    private struct HalfSpeedFrames {
        var width: Int
        var height: Int
        /// The first three exported frames as sRGB RGBA.
        var exported: [[UInt8]]
        /// The mean difference per colour channel between the preview of frame 1 and the exported one.
        var previewDifference: Double
    }

    /// Exports four frames at 20 fps at half speed, and previews output frame 1, which lies between two source frames.
    private func halfSpeedFrames(of source: URL, method: SlowMotionMethod, in folder: URL) async throws -> HalfSpeedFrames {
        let sourceDuration = CMTime(value: 4, timescale: 20)
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        var grade = Grade()
        let shot = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
        let changed = grade.timeline.setSpeed(segmentID: shot, rate: half, slowMotionMethod: method, sourceDuration: sourceDuration)
        try #require(changed)
        let output = folder.appending(path: "\(UUID()).mov")
        try await ProductionExport.run(source: source, grade: grade, destination: output, preset: "custom", aspect: "keep",
                                       includeLocation: false, settings: ["container": "mov", "codec": "prores"])
        let asset = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        #expect(abs(try await asset.load(.duration).seconds - 0.4) < 0.06)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())

        let engine = GradeEngine()
        func pixels(_ image: CIImage) -> [UInt8] {
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            engine.context.render(image, toBitmap: &rgba, rowBytes: width * 4,
                                  bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                  format: .RGBA8, colorSpace: GradeEngine.sRGB)
            return rgba
        }
        let exported = try decodeFrames(from: asset, track: track) { pixels(CIImage(cvPixelBuffer: $0)) }
        try #require(exported.count >= 3)
        let preview = pixels(try await engine.captureVideoFrame(from: source, at: 0.05, with: grade).image)
        let difference = preview.indices.reduce(0) { $0 + abs(Int(preview[$1]) - Int(exported[1][$1])) }
        return HalfSpeedFrames(width: width, height: height, exported: Array(exported.prefix(3)),
                               previewDifference: Double(difference) / Double(width * height * 3))
    }

    @Test func clippedRampAudioAndNonZeroSeekMatchSequentialExport() throws {
        // The shot is two seconds long and slows from 2× to 0.5×. Its sound starts at 0.5 s.
        let sourceDuration = CMTime(value: 2, timescale: 1)
        let ramp = SpeedRamp.easeIn(from: 2.0, to: 0.5)
        var edits = TimelineEdits()
        let shot = try #require(edits.segments(sourceDuration: sourceDuration).first).id
        let changed = edits.setSpeedRamp(segmentID: shot, ramp: ramp, audioMode: .varispeed, sourceDuration: sourceDuration)
        try #require(changed)
        let segments = edits.segments(sourceDuration: sourceDuration)
        func plan(from start: CMTime, to end: CMTime) throws -> RetimedAudioPlan {
            try RetimedAudioPlan(segments: segments, trackRange: CMTimeRange(start: start, end: end), sampleRate: 48_000)
        }

        // Sound that covers part of the shot keeps its own part of the curve, at either end.
        let late = try plan(from: CMTime(value: 1, timescale: 2), to: sourceDuration)
        let run = try #require(late.runs.first { $0.sourceFrames != nil })
        let source = try #require(run.sourceFrames)
        #expect(run.rampEditedFractionRange.lowerBound > 0.05 && abs(run.rampEditedFractionRange.upperBound - 1) < 1e-6)
        let middle = (run.editedFrames.lowerBound + run.editedFrames.upperBound) / 2
        let heard = try [run.editedFrames.lowerBound, middle, run.editedFrames.upperBound].map {
            try run.sourceFrame(at: $0, sampleRate: 48_000, in: source)
        }
        #expect(heard[0] == source.lowerBound && heard[1] > heard[0] && heard[1] < heard[2] && heard[2] == source.upperBound)
        let early = try plan(from: .zero, to: CMTime(value: 3, timescale: 2))
        let earlyRun = try #require(early.runs.first { $0.sourceFrames != nil })
        #expect(abs(earlyRun.rampEditedFractionRange.lowerBound) < 1e-6 && earlyRun.rampEditedFractionRange.upperBound < 0.95)

        // The cache must not answer for the whole ramp with part of it.
        try TempDirectory.withTemporaryDirectory { folder in
            let file = folder.appending(path: "source")
            try Data([1, 2, 3, 4]).write(to: file)
            let identity = RampAudioRenderer.CacheIdentity(sourceURL: file, trackID: 1, sourceStart: 24_000, sourceEnd: 96_000)
            let keys = try [0.0...1.0, run.rampEditedFractionRange].map {
                try #require(RampAudioRenderer.cacheKey(
                    identity: identity, sampleRate: 48_000, channels: 1, editedFrames: 60_000, ramp: ramp,
                    rampEditedFractionRange: $0, audioMode: .varispeed))
            }
            #expect(keys[0] != keys[1])
        }

        // The tail plays below normal speed. A curve that started again at 2× would play it at 880 Hz.
        let sequential = try render(late, frequencies: [Self.toneHz])
        let tail = dominantFrequency(in: Array(sequential[Int(middle)..<Int(run.editedFrames.upperBound)]), range: 150...1_000)
        #expect(tail < Self.toneHz, "The tail plays \(tail) Hz")
        let feed = try RetimedAudioPreviewFeed(plan: late, delivery: delivery()) { ToneReader(frames: $0, [Self.toneHz]) }
        let reader = try feed.start(at: middle)
        defer { reader.cancel() }
        var sought: [Float] = []
        while try reader.next({ samples, _ in sought.append(contentsOf: samples) }) {}
        try #require(sought.count == sequential.count - Int(middle))
        let difference = zip(sought, sequential[Int(middle)...]).map { abs($0 - $1) }.max() ?? 0
        #expect(difference < 1e-6)
    }

    private static func tone(at frame: Int64, _ frequency: Double) -> Float {
        Float(0.35 * sin(2 * .pi * frequency * Double(frame) / 48_000))
    }

    private func toneClip(in folder: URL, seconds: Double, frameRate: FrameRate) async throws -> URL {
        try await makeAudioClip(in: folder, name: "tone", seconds: seconds, frameRate: frameRate) { frame, _ in
            Self.tone(at: Int64(frame), Self.toneHz)
        }
    }

    private func delivery(channels: Int = 1, layout: Data? = nil) -> AudioDeliveryFormat {
        AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: channels, outputChannels: channels, ceilingDB: -1,
                            sourceLayout: layout, aac: nil)
    }

    /// The interleaved sound an export reads for `plan`, from a source with one steady tone in each channel.
    private func render(_ plan: RetimedAudioPlan, frequencies: [Double], layout: Data? = nil) throws -> [Float] {
        let source = try RetimedAudioSampleSource(
            plan: plan, delivery: delivery(channels: frequencies.count, layout: layout)) { ToneReader(frames: $0, frequencies) }
        try source.start()
        var result: [Float] = []
        while let sample = source.next() {
            try sample.withAudioBufferList { buffers, _ in
                let data = try #require(buffers.first?.mData).assumingMemoryBound(to: Float.self)
                result.append(contentsOf: UnsafeBufferPointer(start: data, count: sample.numSamples * frequencies.count))
            }
        }
        if let error = source.error { throw error }
        try #require(source.completed && result.count == Int(plan.totalFrames) * frequencies.count)
        return result
    }

    private func decodeFrames<Frame>(from asset: AVAsset, track: AVAssetTrack,
                                     _ read: (CVPixelBuffer) throws -> Frame) throws -> [Frame] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var frames: [Frame] = []
        while let sample = output.copyNextSampleBuffer() { frames.append(try read(try #require(sample.imageBuffer))) }
        if let error = reader.error { throw error }
        try #require(reader.status == .completed)
        return frames
    }

    /// Reads back the index that the conform test paints as four levels of red, green and blue.
    private func colorIndex(of pixels: CVPixelBuffer) throws -> Int {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let bgra = base + CVPixelBufferGetHeight(pixels) / 2 * CVPixelBufferGetBytesPerRow(pixels)
            + CVPixelBufferGetWidth(pixels) / 2 * 4
        func level(_ value: UInt8) -> Int { min(3, max(0, Int((Double(Int(value) - 20) / 72).rounded()))) }
        return level(bgra[2]) * 16 + level(bgra[1]) * 4 + level(bgra[0])
    }

    private func writeTaggedCleanApertureVideo(to url: URL, codedWidth: Int, codedHeight: Int,
                                               cleanWidth: Int, cleanHeight: Int,
                                               fps: Int32, frameCount: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: codedWidth,
            AVVideoHeightKey: codedHeight,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoCleanApertureKey: [
                    AVVideoCleanApertureWidthKey: cleanWidth,
                    AVVideoCleanApertureHeightKey: cleanHeight,
                    AVVideoCleanApertureHorizontalOffsetKey: 0,
                    AVVideoCleanApertureVerticalOffsetKey: 0,
                ],
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: codedWidth,
            kCVPixelBufferHeightKey as String: codedHeight,
        ])
        try #require(writer.canAdd(input))
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx = CIContext()
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing)
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferCreate(kCFAllocatorDefault, codedWidth, codedHeight, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let pixels = try #require(buffer)
            CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            // Warm saturated P3 tone gently shifting across frames so interpolated mid-frame must stay smooth
            let g = CGFloat(0.45 + Double(frame) * 0.03)
            let color = try #require(CIColor(red: 0.85, green: g, blue: 0.25, alpha: 1.0, colorSpace: p3))
            let img = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: codedWidth, height: codedHeight))
            ctx.render(img, to: pixels, bounds: img.extent, colorSpace: p3)
            try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        try #require(writer.status == .completed)
    }
}

/// A decoder of a file with one steady tone in each channel.
private final class ToneReader: AudioSampleSource {
    private let frames: Range<Int64>
    private let frequencies: [Double]
    private var position: Int64
    private var cancelled = false
    private(set) var error: Error?
    var completed: Bool { !cancelled && error == nil && position >= frames.upperBound }

    init(frames: Range<Int64>, _ frequencies: [Double]) {
        self.frames = frames
        self.frequencies = frequencies
        position = frames.lowerBound
    }

    func start() throws {}

    func next() -> CMSampleBuffer? {
        guard !cancelled, error == nil, position < frames.upperBound else { return nil }
        let block = position..<min(position + 1_024, frames.upperBound)
        let samples = block.flatMap { frame in
            frequencies.map { Float(0.35 * sin(2 * .pi * $0 * Double(frame) / 48_000)) }
        }
        do {
            let buffer = try makePCMSampleBuffer(samples, at: position, channels: frequencies.count)
            position = block.upperBound
            return buffer
        } catch {
            self.error = error
            return nil
        }
    }

    func cancel() { cancelled = true }
}
