@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RetimedVideoExportTests {
    @Test func writesSnappedHalfSpeedAndSilentHold() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimedVideo-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await makeSource(in: directory)

        // Both stored cuts are off the 8 fps source grid. They snap to frames 3 and 4.
        // Play frames 0–2 at half speed, ripple frame 3 out, and hold frame 4 for 5/16 s.
        let sections: [[String: Any]] = [
            ["id": UUID().uuidString, "start": 0, "disposition": "keep",
             "rateNumerator": 1, "rateDenominator": 2, "slowMotionMethod": "nearest"],
            ["id": UUID().uuidString, "start": 0.36, "disposition": "remove"],
            ["id": UUID().uuidString, "start": 0.512, "disposition": "keep",
             "holdID": UUID().uuidString, "holdDurationValue": 5, "holdDurationTimeScale": 16],
        ]
        let stored = try JSONSerialization.data(withJSONObject: ["rippleDelete": true, "sections": sections])
        var grade = Grade()
        grade.timeline = try JSONDecoder().decode(TimelineEdits.self, from: stored)
        let video = try await ExportVideoSource(source, timeline: grade.timeline, useNativeRetiming: true)
        let expectedEnd = CMTime(value: 25, timescale: 16)
        #expect(video.asset === video.original)
        #expect(video.duration == expectedEnd)

        let settings = [
            "container": "mov", "audioMode": "mono", "audioKbps": "96",
        ]
        let output = directory.appending(path: "retimed.mov")
        let plan = try await ProductionExport.plan(source: source, grade: grade, destination: output,
                                                   preset: "custom", aspect: "keep", settings: settings)
        #expect(plan.duration == expectedEnd.seconds)
        try await ProductionExport.run(source: source, grade: grade, destination: output, preset: "custom",
                                       aspect: "keep", includeLocation: false, settings: settings)

        let asset = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        #expect(try await asset.load(.duration) == expectedEnd)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let range = try await track.load(.timeRange)
        #expect(range.start == .zero)
        #expect(range.end == expectedEnd)
        let expectedFrames = [0, 0, 1, 1, 2, 2, 4, 4, 4, 4, 5, 6, 7]
        let frames = try readPictures(from: asset, track: track)
        #expect(frames.map(\.index) == expectedFrames)
        let times = expectedFrames.indices.map { CMTime(value: Int64($0), timescale: 8) }
        #expect(frames.map(\.time) == times)
        let carrier = try await RetimedPlaybackCarrier(source, timeline: grade.timeline)
        #expect(try await Self.readPreview(carrier, at: times) == expectedFrames)
        let engine = GradeEngine()
        var captured: [Int] = []
        for time in times {
            let frame = try await engine.editedVideoFrame(from: source, at: time.seconds, with: grade)
            #expect(!frame.isGap && frame.time == time.seconds)
            var rgb = [UInt8](repeating: 0, count: 4)
            engine.context.render(frame.image, toBitmap: &rgb, rowBytes: 4,
                                  bounds: CGRect(x: frame.image.extent.midX, y: frame.image.extent.midY,
                                                 width: 1, height: 1),
                                  format: .RGBA8, colorSpace: GradeEngine.sRGB)
            captured.append((rgb[0] > 128 ? 4 : 0) + (rgb[1] > 128 ? 2 : 0) + (rgb[2] > 128 ? 1 : 0))
        }
        #expect(captured == expectedFrames)
        let offGrid = try await engine.captureVideoFrame(from: source, at: 1.01, with: grade)
        #expect(offGrid.time == 1)

        let audio = try await decodeAudio(output)
        try #require(audio.channels == 1 && audio.rate == 48_000 && audio.frames >= 68_000)
        // Sample well inside the half-speed clip, silent hold, and resumed clip.
        #expect(audio.samples[12_000..<25_000].contains { abs($0) > 0.02 })
        #expect(audio.samples[40_000..<48_000].allSatisfy { abs($0) < 0.001 })
        #expect(audio.samples[57_000..<68_000].contains { abs($0) > 0.02 })
    }

    @Test func writesTheExactCadencePreservedByThePlan() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimeCadence-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rate = FrameRate(numerator: 2_999, denominator: 100)
        let source = folder.appending(path: "source.mov")
        try await writeTestVideo(to: source, frameRate: rate, frameCount: 6) { index in
            (index & 4 == 0 ? 24 : 232, index & 2 == 0 ? 24 : 232, index & 1 == 0 ? 24 : 232)
        }
        let grade = Grade()
        let video = try await ExportVideoSource(source, useNativeRetiming: true)
        let configuration = try ProductionExport.Configuration(source: source, preset: "custom", settings: ["container": "mov"])
        let plan = try configuration.resolve(bounds: video.bounds, grade: grade, aspect: "keep", ext: "mov",
                                             duration: video.duration.seconds, fps: rate.value,
                                             audioTrackCount: 0, frameDuration: rate.frameDuration)
        try #require(plan.frameRate == rate && plan.frameStep == nil)
        let staging = try ExportStaging(beside: folder.appending(path: "native.mov"))
        defer { staging.finish() }
        let output = staging.url.appending(path: "native.mov")
        var calibration = AudioCalibrationCache()
        _ = try await video.write(to: output, in: staging, configuration: configuration, plan: plan,
                                  grade: grade, engine: GradeEngine(), loudness: nil, includeLocation: false,
                                  audioCalibration: &calibration, stallTimeout: .seconds(8), progress: nil)
        let asset = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let frames = try readPictures(from: asset, track: track)
        #expect(frames.map(\.index) == Array(0..<6))
        #expect(frames.map(\.time) == (0..<6).map {
            CMTime(value: Int64($0) * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
        })
    }

    @Test func plansRejectUnsupportedDeliveryAndPrototypeTruncatesPicture() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimeDelivery-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.mov")
        try await writeTestVideo(to: source, frameRate: FrameRate(numerator: 8), frameCount: 8) { index in
            (index & 4 == 0 ? 24 : 232, index & 2 == 0 ? 24 : 232, index & 1 == 0 ? 24 : 232)
        }
        var grade = Grade()
        let duration = CMTime(value: 1, timescale: 1)
        let section = try #require(grade.timeline.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 4))
        try #require(grade.timeline.setSpeed(segmentID: section, rate: slow, slowMotionMethod: .nearest, sourceDuration: duration) == true)
        let output = folder.appending(path: "sample.mp4")
        let targetPlan = try await ProductionExport.plan(source: source, grade: grade, destination: output,
                                                         preset: "custom", aspect: "keep", settings: ["targetBytes": "500000"])
        #expect(abs((targetPlan.duration ?? 0) - 4.0) < 0.05)
        let mkvPlan = try await ProductionExport.plan(source: source, grade: grade, destination: folder.appending(path: "sample.mkv"),
                                                      preset: "custom", aspect: "keep", settings: ["container": "mkv"])
        #expect(abs((mkvPlan.duration ?? 0) - 4.0) < 0.05)
        let plan = try await ProductionExport.plan(source: source, grade: grade, destination: output,
                                                   preset: "prototype", aspect: "keep")
        #expect(plan.duration == 3)
        try await ProductionExport.run(source: source, grade: grade, destination: output,
                                       preset: "prototype", aspect: "keep", includeLocation: false, settings: [:])
        let asset = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        #expect(try await asset.load(.duration) == CMTime(value: 3, timescale: 1))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try readPictures(from: asset, track: track).map(\.index) == (0..<24).map { $0 / 4 })
    }

    @Test func freezeImmediatelyBeforeACutUsesTheDisplayedSample() async throws {
        let source = FileManager.default.temporaryDirectory.appending(path: "LuttyFreezeSample-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: source) }
        try await writeTestVideo(to: source, frameCount: 6)
        let frames = try await VideoFrameTimeline.load(from: source)
        let duration = await frames.durationTime
        var timeline = TimelineEdits()
        let cut = try await timeline.split(at: 0.1, using: frames)
        try #require(cut != nil)
        let hold = try await timeline.insertFreezeFrame(atEditedTime: CMTime(value: 99, timescale: 1000),
                                                        duration: CMTime(value: 1, timescale: 1),
                                                        sourceDuration: duration, using: frames)
        let id = try #require(hold)
        let segments = try await frames.retimedSegments(for: timeline)
        let freeze = try #require(segments.first { $0.id == id })
        #expect(freeze.sourceStartTime == CMTime(value: 2, timescale: 30))
        #expect(try await timeline.steppedEditedTime(from: freeze.startTime, by: 1, using: frames) ==
                CMTime(value: 3, timescale: 30))
    }

    @Test func sourceSplitsPreserveTheRetimeGridAndKeepTheLeadingHold() async throws {
        let source = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimeSourceSplits-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: source) }
        try await writeTestVideo(to: source, frameCount: 12)
        let frames = try await VideoFrameTimeline.load(from: source)
        let duration = await frames.durationTime
        let first = CMTime(value: 2, timescale: 30)
        let second = CMTime(value: 4, timescale: 30)
        for (numerator, denominator): (Int32, Int32) in [(1, 2), (2, 1), (7, 1), (7, 3)] {
            let rate = try #require(RationalRate(numerator: numerator, denominator: denominator))
            var timeline = TimelineEdits()
            let owner = try #require(timeline.segments(sourceDuration: duration).first).id
            try #require(timeline.setSpeed(segmentID: owner, rate: rate, sourceDuration: duration) == true)
            let hold = timeline.insertFreezeFrame(at: .zero, duration: CMTime(value: 1, timescale: 7),
                                                  sourceDuration: duration)
            let holdID = try #require(hold)
            let before = timeline
            let applied = try await timeline.applySplits(atSourceTimes: [.zero, first, first, second, duration], using: frames)
            #expect(applied.map(\.skip) == [.outsideClip, nil, .existingBoundary, nil, .outsideClip])
            let segments = try await frames.retimedSegments(for: timeline)
            #expect(segments.first?.id == holdID)
            #expect(segments.dropFirst().map(\.rationalRate) == [rate, rate, rate])
            let end = try #require(segments.last).endTime
            #expect(before.segments(sourceDuration: duration).last?.endTime == end)
            for index in 0..<32 {
                let time = CMTime(value: Int64(index), timescale: 30)
                guard time < end else { break }
                #expect(timeline.sourceTime(at: time, sourceDuration: duration) ==
                        before.sourceTime(at: time, sourceDuration: duration))
            }
        }
    }

    private func makeSource(in directory: URL) async throws -> URL {
        let picture = directory.appending(path: "indexed.mp4")
        // Encode three bits into RGB channels across a full frame so lossy codecs
        // can perturb the colour without changing the decoded frame index.
        try await writeTestVideo(to: picture, frameRate: FrameRate(numerator: 8), frameCount: 8) { index in
            (index & 4 == 0 ? 24 : 232, index & 2 == 0 ? 24 : 232, index & 1 == 0 ? 24 : 232)
        }
        let audio = directory.appending(path: "tone.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0..<Int(buffer.frameLength) {
            samples[index] = Float(0.07 * sin(2 * .pi * 440 * Double(index) / format.sampleRate))
        }
        do {
            let file = try AVAudioFile(forWriting: audio, settings: format.settings)
            try file.write(from: buffer)
        }

        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
        for (url, type): (URL, AVMediaType) in [(picture, .video), (audio, .audio)] {
            let asset = AVURLAsset(url: url)
            let sourceTrack = try #require(try await asset.loadTracks(withMediaType: type).first)
            let track = try #require(composition.addMutableTrack(withMediaType: type,
                                                                 preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(range, of: sourceTrack, at: .zero)
        }
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let destination = directory.appending(path: "source.mov")
        session.outputURL = destination
        session.outputFileType = .mov
        await session.export()
        if let error = session.error { throw error }
        try #require(session.status == .completed)
        return destination
    }

    private func readPictures(from asset: AVAsset, track: AVAssetTrack) throws -> [(index: Int, time: CMTime)] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var frames: [(index: Int, time: CMTime)] = []
        while let sample = output.copyNextSampleBuffer() {
            let pixels = try #require(sample.imageBuffer)
            frames.append((try Self.index(of: pixels), sample.presentationTimeStamp))
        }
        if let error = reader.error { throw error }
        try #require(reader.status == .completed)
        return frames
    }

    @MainActor
    private static func readPreview(_ carrier: RetimedPlaybackCarrier, at times: [CMTime]) async throws -> [Int] {
        let playback = try await carrier.makePlayerItem(edits: AudioEdits())
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        let item = playback.item
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil) }
        let readyDeadline = ContinuousClock.now + .seconds(3)
        while item.status == .unknown, ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(item.status == .readyToPlay)

        var frames: [Int] = []
        for time in times {
            try #require(await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero))
            let decodeDeadline = ContinuousClock.now + .milliseconds(300)
            var frame: CVPixelBuffer?
            repeat {
                frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
                if frame == nil { try await Task.sleep(for: .milliseconds(10)) }
            } while frame == nil && ContinuousClock.now < decodeDeadline
            frames.append(try index(of: #require(frame)))
        }
        return frames
    }

    private static func index(of pixels: CVPixelBuffer) throws -> Int {
        let status = CVPixelBufferLockBaseAddress(pixels, .readOnly)
        try #require(status == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels))
        let center = (CVPixelBufferGetHeight(pixels) / 2) * CVPixelBufferGetBytesPerRow(pixels)
            + (CVPixelBufferGetWidth(pixels) / 2) * 4
        let bgra = base.assumingMemoryBound(to: UInt8.self).advanced(by: center)
        return (bgra[2] > 128 ? 4 : 0) + (bgra[1] > 128 ? 2 : 0) + (bgra[0] > 128 ? 1 : 0)
    }
}
