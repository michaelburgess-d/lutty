@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct SpeedRetimeMediaTests {
    // MARK: - 1. Audio Pitch Modes (Keep Pitch vs Varispeed vs Mute)

    @Test func audioPitchModesKeepPitchVarispeedAndMute() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttySpeedPitch-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try await makeToneVideo(in: dir, name: "tone.mov", durationSeconds: 2.0, fps: 15, frequencyHz: 440.0)
        let sourceDuration = CMTime(value: 2, timescale: 1)
        let exportSettings = ["container": "mov", "audioMode": "mono", "audioKbps": "128"]
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))

        // 0.5x Keep Pitch -> dominant frequency near 440 Hz
        do {
            var grade = Grade()
            let id = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
            let ok = grade.timeline.setSpeed(segmentID: id, rate: halfRate, audioMode: .keepPitch,
                                             slowMotionMethod: .nearest, sourceDuration: sourceDuration)
            try #require(ok)
            let out = dir.appending(path: "half-keep.mov")
            try await ProductionExport.run(source: source, grade: grade, destination: out,
                                           preset: "custom", aspect: "keep", includeLocation: false, settings: exportSettings)
            let audio = try await decodeAudio(out)
            let peak = dominantFrequency(in: audio.samples, sampleRate: audio.rate, searchRange: 150...1000)
            #expect(abs(peak - 440.0) < 10.0, "0.5x keepPitch peak=\(peak) Hz, expected ~440 Hz")
        }

        // 2.0x Keep Pitch -> dominant frequency near 440 Hz
        do {
            var grade = Grade()
            let id = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
            let ok = grade.timeline.setSpeed(segmentID: id, rate: doubleRate, audioMode: .keepPitch,
                                             slowMotionMethod: .nearest, sourceDuration: sourceDuration)
            try #require(ok)
            let out = dir.appending(path: "double-keep.mov")
            try await ProductionExport.run(source: source, grade: grade, destination: out,
                                           preset: "custom", aspect: "keep", includeLocation: false, settings: exportSettings)
            let audio = try await decodeAudio(out)
            let peak = dominantFrequency(in: audio.samples, sampleRate: audio.rate, searchRange: 150...1000)
            #expect(abs(peak - 440.0) < 12.0, "2.0x keepPitch peak=\(peak) Hz, expected ~440 Hz")
        }

        // 0.5x Varispeed -> dominant frequency near 220 Hz
        do {
            var grade = Grade()
            let id = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
            let ok = grade.timeline.setSpeed(segmentID: id, rate: halfRate, audioMode: .varispeed,
                                             slowMotionMethod: .nearest, sourceDuration: sourceDuration)
            try #require(ok)
            let out = dir.appending(path: "half-varispeed.mov")
            try await ProductionExport.run(source: source, grade: grade, destination: out,
                                           preset: "custom", aspect: "keep", includeLocation: false, settings: exportSettings)
            let audio = try await decodeAudio(out)
            let peak = dominantFrequency(in: audio.samples, sampleRate: audio.rate, searchRange: 100...1000)
            #expect(abs(peak - 220.0) < 10.0, "0.5x varispeed peak=\(peak) Hz, expected ~220 Hz")
        }

        // 2.0x Varispeed -> dominant frequency near 880 Hz
        do {
            var grade = Grade()
            let id = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
            let ok = grade.timeline.setSpeed(segmentID: id, rate: doubleRate, audioMode: .varispeed,
                                             slowMotionMethod: .nearest, sourceDuration: sourceDuration)
            try #require(ok)
            let out = dir.appending(path: "double-varispeed.mov")
            try await ProductionExport.run(source: source, grade: grade, destination: out,
                                           preset: "custom", aspect: "keep", includeLocation: false, settings: exportSettings)
            let audio = try await decodeAudio(out)
            let peak = dominantFrequency(in: audio.samples, sampleRate: audio.rate, searchRange: 400...1200)
            #expect(abs(peak - 880.0) < 15.0, "2.0x varispeed peak=\(peak) Hz, expected ~880 Hz")
        }

        // 0.5x Mute -> silence (< -80 dBFS, or no audio track)
        do {
            var grade = Grade()
            let id = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
            let ok = grade.timeline.setSpeed(segmentID: id, rate: halfRate, audioMode: .mute,
                                             slowMotionMethod: .nearest, sourceDuration: sourceDuration)
            try #require(ok)
            let out = dir.appending(path: "half-mute.mov")
            try await ProductionExport.run(source: source, grade: grade, destination: out,
                                           preset: "custom", aspect: "keep", includeLocation: false, settings: exportSettings)
            let asset = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            if !audioTracks.isEmpty {
                let audio = try await decodeAudio(out)
                let rms = sqrt(audio.samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, audio.samples.count)))
                #expect(rms < 1e-4, "Muted segment RMS=\(rms), expected < 1e-4 (-80 dBFS)")
            }
        }
    }

    // MARK: - 2. Speed Ramp End-to-End & AnalysisCache Hit

    @Test func speedRampExportAndAudioCacheHit() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttySpeedRamp-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try await makeToneVideo(in: dir, name: "ramp-src.mov", durationSeconds: 2.0, fps: 15, frequencyHz: 440.0)
        let sourceDuration = CMTime(value: 2, timescale: 1)
        let ramp = SpeedRamp.pulseSlowMo(dipRate: 0.25)

        var grade = Grade()
        let owner = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
        let setOK = grade.timeline.setSpeedRamp(segmentID: owner, ramp: ramp, audioMode: .keepPitch,
                                                slowMotionMethod: .nearest, sourceDuration: sourceDuration)
        try #require(setOK)

        let expectedDuration = ramp.editedDuration(forSourceDuration: sourceDuration).seconds
        let out = dir.appending(path: "ramp-out.mov")
        try await ProductionExport.run(
            source: source, grade: grade, destination: out,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mov", "audioMode": "mono", "audioKbps": "128"]
        )

        let asset = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let actualDuration = try await asset.load(.duration).seconds
        #expect(abs(actualDuration - expectedDuration) < (1.5 / 15.0),
                "Ramp export duration=\(actualDuration), expected=\(expectedDuration)")
        let audio = try await decodeAudio(out)
        #expect(audio.samples.contains { abs($0) > 0.02 })

        // Verify RampAudioRenderer AnalysisCache hit on second render
        let cacheDir = dir.appending(path: "analysis-cache", directoryHint: .isDirectory)
        let cache = AnalysisCache(directory: cacheDir)
        let totalSourceFrames = 96_000
        let editedFrameCount = Int64((expectedDuration * 48_000).rounded())
        let identity = RampAudioRenderer.CacheIdentity(
            sourceURL: source, trackID: 1, sourceStart: 0, sourceEnd: Int64(totalSourceFrames)
        )
        let omega = 2.0 * Double.pi * 440.0 / 48_000.0
        let pullFirst: IsolatedTimePitch.Pull = { buffer, startFrame in
            for i in 0..<buffer.count {
                let frame = startFrame + Int64(i)
                buffer[i] = (frame >= 0 && frame < Int64(totalSourceFrames))
                    ? Float(0.35 * sin(omega * Double(frame))) : 0
            }
        }
        let first = try RampAudioRenderer.render(
            ramp: ramp, audioMode: .keepPitch, sampleRate: 48_000, channels: 1, layout: nil,
            sourceFrameCount: Int64(totalSourceFrames), editedFrameCount: editedFrameCount,
            pull: pullFirst, cacheIdentity: identity, cache: cache
        )
        #expect(!first.cacheHit)
        #expect(first.samples.count == Int(editedFrameCount))

        let pullShouldNotBeCalled: IsolatedTimePitch.Pull = { _, _ in
            Issue.record("Cache hit should not invoke pull closure")
        }
        let second = try RampAudioRenderer.render(
            ramp: ramp, audioMode: .keepPitch, sampleRate: 48_000, channels: 1, layout: nil,
            sourceFrameCount: Int64(totalSourceFrames), editedFrameCount: editedFrameCount,
            pull: pullShouldNotBeCalled, cacheIdentity: identity, cache: cache
        )
        #expect(second.cacheHit)
        #expect(second.samples == first.samples)
    }

    // MARK: - 3. High-FPS 1:1 Conform (120 fps -> 30 fps)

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

        let decodedIndices = try decodeColorIndices(from: asset, track: track)
        #expect(decodedIndices == Array(0..<60), "Expected exact 1:1 frames 0..<60, got count=\(decodedIndices.count)")
    }

    // MARK: - 4. Slow-Motion Frame Blend & Optical Flow (Preview == Export)

    @Test func slowMotionBlendAndOpticalFlowMatchPreviewAndExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttySlowMoSynth-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 10 frames @ 20 fps (0.5 s) with a crisp vertical white bar moving 4 px/frame across dark gray.
        let source = dir.appending(path: "moving-bar.mov")
        try await writeMovingBarVideo(to: source, width: 64, height: 36, fps: 20, frameCount: 10)
        let sourceDuration = CMTime(value: 10, timescale: 20)
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))

        // Frame Blend at 0.5x
        var blendGrade = Grade()
        let owner = try #require(blendGrade.timeline.segments(sourceDuration: sourceDuration).first).id
        let blendOK = blendGrade.timeline.setSpeed(segmentID: owner, rate: halfRate,
                                                   slowMotionMethod: .blend, sourceDuration: sourceDuration)
        try #require(blendOK)

        let blendOut = dir.appending(path: "blend.mov")
        try await ProductionExport.run(
            source: source, grade: blendGrade, destination: blendOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mov", "codec": "prores"]
        )

        // Verify mid-frame (index 1, t = 1/20 s = 0.05 s, phase = 0.5 between source frame 0 & frame 1)
        let blendAsset = AVURLAsset(url: blendOut, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let blendTrack = try #require(try await blendAsset.loadTracks(withMediaType: .video).first)
        let exportedRGB = try readFrameRGB(from: blendAsset, track: blendTrack, frameIndex: 1, width: 64, height: 36)

        // Bar in frame 0 is at x=8..11, frame 1 is at x=12..15. Linear 50/50 blend puts ~mid-bright luminance at BOTH x=9 and x=13!
        let lumaPos0 = exportedRGB[(18 * 64 + 9) * 4]
        let lumaPos1 = exportedRGB[(18 * 64 + 13) * 4]
        let lumaBg = exportedRGB[(18 * 64 + 45) * 4]
        #expect(lumaPos0 > 120 && lumaPos1 > 120 && lumaBg < 40,
                "Expected blended bar at both positions: pos0=\(lumaPos0) pos1=\(lumaPos1) bg=\(lumaBg)")

        // Verify preview frame capture matches exported frame pixels!
        let engine = GradeEngine()
        let captured = try await engine.captureVideoFrame(from: source, at: 0.05, with: blendGrade)
        var capturedRGB = [UInt8](repeating: 0, count: 64 * 36 * 4)
        engine.context.render(captured.image, toBitmap: &capturedRGB, rowBytes: 64 * 4,
                              bounds: CGRect(x: 0, y: 0, width: 64, height: 36),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
        var totalDiff = 0
        for i in stride(from: 0, to: capturedRGB.count, by: 4) {
            totalDiff += abs(Int(capturedRGB[i]) - Int(exportedRGB[i]))
        }
        let meanDiff = Double(totalDiff) / Double(64 * 36)
        #expect(meanDiff < 8.0, "Preview vs Export mean luma diff=\(meanDiff) (expected < 8/255)")

        // Optical Flow (or clean Blend fallback on older/non-AS systems)
        var flowGrade = Grade()
        let flowOwner = try #require(flowGrade.timeline.segments(sourceDuration: sourceDuration).first).id
        let flowOK = flowGrade.timeline.setSpeed(segmentID: flowOwner, rate: halfRate,
                                                 slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        try #require(flowOK)
        let flowOut = dir.appending(path: "flow.mov")
        try await ProductionExport.run(
            source: source, grade: flowGrade, destination: flowOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mov", "codec": "prores"]
        )
        let flowAsset = AVURLAsset(url: flowOut, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let flowDuration = try await flowAsset.load(.duration).seconds
        #expect(abs(flowDuration - 1.0) < 0.06, "Optical flow export duration=\(flowDuration), expected 1.0 s")
        let flowTrack = try #require(try await flowAsset.loadTracks(withMediaType: .video).first)
        let flowMid = try readFrameRGB(from: flowAsset, track: flowTrack, frameIndex: 1, width: 64, height: 36)
        let maxBright = stride(from: 0, to: flowMid.count, by: 4).map { flowMid[$0] }.max() ?? 0
        #expect(maxBright > 120, "Optical flow mid-frame should contain visible bright bar pixels, max=\(maxBright)")

        // Frame 0 bar is at x=8..11 (center 9.5), Frame 1 bar is at x=12..15 (center 13.5) -> geometric midpoint = 11.5.
        var weightedSum = 0.0
        var weightTotal = 0.0
        for x in 0..<64 {
            let luma = Double(flowMid[(18 * 64 + x) * 4])
            if luma > 80 {
                weightedSum += Double(x) * luma
                weightTotal += luma
            }
        }
        #expect(weightTotal > 0)
        let centroid = weightedSum / max(1.0, weightTotal)
        #expect(abs(centroid - 11.5) < 1.5, "Expected optical-flow bar centroid near 11.5, got \(centroid)")

        // Verify preview vs export parity on opticalFlow as well
        let capturedFlow = try await engine.captureVideoFrame(from: source, at: 0.05, with: flowGrade)
        var capturedFlowRGB = [UInt8](repeating: 0, count: 64 * 36 * 4)
        engine.context.render(capturedFlow.image, toBitmap: &capturedFlowRGB, rowBytes: 64 * 4,
                              bounds: CGRect(x: 0, y: 0, width: 64, height: 36),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
        var flowDiff = 0
        for i in stride(from: 0, to: capturedFlowRGB.count, by: 4) {
            flowDiff += abs(Int(capturedFlowRGB[i]) - Int(flowMid[i]))
        }
        #expect(Double(flowDiff) / Double(64 * 36) < 12.0, "Optical flow preview vs export diff=\(Double(flowDiff) / Double(64 * 36))")
    }

    // MARK: - 4b. Optical-Flow Color / Display P3 / Clean Aperture Parity (Group 1)

    @Test func opticalFlowPreservesDisplayP3AndCleanApertureColorAndParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyFlowColor-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 8 frames @ 20 fps with Display P3 color tags AND non-full clean aperture (64x36 clean inside 80x48 coded).
        let source = dir.appending(path: "p3-cleanap.mov")
        try await writeTaggedCleanApertureVideo(to: source, codedWidth: 80, codedHeight: 48,
                                                cleanWidth: 64, cleanHeight: 36, fps: 20, frameCount: 8)
        let sourceDuration = CMTime(value: 8, timescale: 20)
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))

        var grade = Grade()
        let owner = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
        let setFlowOK = grade.timeline.setSpeed(segmentID: owner, rate: halfRate,
                                                slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        try #require(setFlowOK)

        let out = dir.appending(path: "p3-flow.mov")
        try await ProductionExport.run(
            source: source, grade: grade, destination: out,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mov", "codec": "prores"]
        )

        let asset = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let naturalSize = try await track.load(.naturalSize)
        let w = Int(naturalSize.width.rounded())
        let h = Int(naturalSize.height.rounded())

        let frame0 = try readFrameRGB(from: asset, track: track, frameIndex: 0, width: w, height: h)
        let frame1 = try readFrameRGB(from: asset, track: track, frameIndex: 1, width: w, height: h)
        let frame2 = try readFrameRGB(from: asset, track: track, frameIndex: 2, width: w, height: h)

        // Compare center pixel RGB of interpolated mid-frame (index 1) against adjacent frames (0 and 2)
        // — no brightness/color strobing!
        let centerOff = ((h / 2) * w + (w / 2)) * 4
        for ch in 0..<3 {
            let lo = min(Int(frame0[centerOff + ch]), Int(frame2[centerOff + ch]))
            let hi = max(Int(frame0[centerOff + ch]), Int(frame2[centerOff + ch]))
            let mid = Int(frame1[centerOff + ch])
            #expect(mid >= lo - 12 && mid <= hi + 12,
                    "Channel \(ch) strobed on optical-flow P3/clean-aperture mid-frame: prev=\(frame0[centerOff + ch]) mid=\(mid) next=\(frame2[centerOff + ch])")
        }

        // Verify FrameCapture parity on the interpolated mid-frame (t = 1/20 = 0.05 s)
        let engine = GradeEngine()
        let captured = try await engine.captureVideoFrame(from: source, at: 0.05, with: grade)
        var capturedRGB = [UInt8](repeating: 0, count: w * h * 4)
        engine.context.render(captured.image, toBitmap: &capturedRGB, rowBytes: w * 4,
                              bounds: CGRect(x: 0, y: 0, width: w, height: h),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
        var totalDiff = 0
        for i in stride(from: 0, to: capturedRGB.count, by: 4) {
            totalDiff += abs(Int(capturedRGB[i]) - Int(frame1[i]))
                + abs(Int(capturedRGB[i + 1]) - Int(frame1[i + 1]))
                + abs(Int(capturedRGB[i + 2]) - Int(frame1[i + 2]))
        }
        let meanChannelDiff = Double(totalDiff) / Double(w * h * 3)
        #expect(meanChannelDiff < 12.0, "Optical-flow P3/clean-aperture preview vs export diff=\(meanChannelDiff)")
    }

    // MARK: - 4c. RetimedPlaybackCarrier Coverage (Group 2)

    @Test @MainActor func retimedPlaybackCarrierSupportsRampsConformVarispeedMuteAndSeek() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyCarrierM3-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A) SpeedRamp + Varispeed + non-zero startingAt seek across 30 fps, 24 fps, and NTSC 29.97 fps
        for (label, rate) in [("30", FrameRate.rate30), ("24", FrameRate.rate24), ("29.97", FrameRate.ntsc29_97)] {
            let clip = try await makeToneVideo(in: dir, name: "src-\(label).mov", frameRate: rate, durationSeconds: 1.0, frequencyHz: 440.0)
            let asset = AVURLAsset(url: clip, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let srcDur = try await asset.load(.duration)

            var rampTimeline = TimelineEdits()
            let owner = try #require(rampTimeline.segments(sourceDuration: srcDur).first).id
            let rampOK = rampTimeline.setSpeedRamp(segmentID: owner, ramp: .easeIn(), audioMode: .varispeed, sourceDuration: srcDur)
            try #require(rampOK)
            let carrier = try await RetimedPlaybackCarrier(clip, timeline: rampTimeline)
            let expectedEnd = try #require(carrier.snappedSegments.last?.endTime)
            #expect(carrier.duration == expectedEnd)
            #expect(try await carrier.composition.load(.duration) == expectedEnd)

            // Non-zero seek into middle of ramped audio track
            let audioTrack = try #require(try await carrier.composition.loadTracks(withMediaType: .audio).first)
            let seekTime = CMTime(value: Int64((expectedEnd.seconds * 0.5 * 48_000).rounded()), timescale: 48_000)
            let playback = try #require(try await carrier.replacingAudio(edits: AudioEdits(), waitsForRenderer: true,
                                                                         startingAt: seekTime))
            let readLen: Int64 = min(4_800, Int64((expectedEnd.seconds * 48_000).rounded()) - seekTime.value)
            let samples = try readAudioMix(playback.mix, asset: carrier.composition, track: audioTrack,
                                           frames: seekTime.value..<(seekTime.value + readLen))
            #expect(samples.contains { abs($0) > 0.02 }, "Expected audible samples after non-zero seek on \(label) fps ramp")
            #expect(playback.session.issue == nil)
        }

        // B) All-muted clip omits carrier audio track cleanly and replacingAudio returns nil
        let muteSrc = try await makeToneVideo(in: dir, name: "mute-src.mov", durationSeconds: 1.0, fps: 30, frequencyHz: 440.0)
        let muteDur = CMTime(value: 1, timescale: 1)
        var muteTimeline = TimelineEdits()
        let muteOwner = try #require(muteTimeline.segments(sourceDuration: muteDur).first).id
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let muteSpeedOK = muteTimeline.setSpeed(segmentID: muteOwner, rate: half, audioMode: .mute, sourceDuration: muteDur)
        try #require(muteSpeedOK)
        let muteCarrier = try await RetimedPlaybackCarrier(muteSrc, timeline: muteTimeline)
        #expect(try await muteCarrier.composition.loadTracks(withMediaType: .audio).isEmpty)
        let muteAudio = try await muteCarrier.replacingAudio(edits: AudioEdits(), waitsForRenderer: true)
        #expect(muteAudio == nil)

        // C) HighFPSConform (120 -> 30) on RetimedPlaybackCarrier
        let clip120 = dir.appending(path: "carrier-120.mov")
        try await writeTestVideo(to: clip120, frameRate: FrameRate(numerator: 120), frameCount: 60) { index in
            (UInt8((index * 3 + 20) % 240), 100, 160)
        }
        var conformTimeline = TimelineEdits()
        let dur120 = CMTime(value: 60, timescale: 120)
        let conformOK = conformTimeline.conform(sourceFPS: 120.0, sourceFrameDuration: CMTime(value: 1, timescale: 120),
                                                to: .rate30, sourceDuration: dur120)
        try #require(conformOK)
        let conformCarrier = try await RetimedPlaybackCarrier(clip120, timeline: conformTimeline)
        #expect(abs(conformCarrier.duration.seconds - 2.0) < 1e-4)
        #expect(conformCarrier.steppedTime(from: .zero, by: 30) == CMTime(value: 1, timescale: 1))
    }

    // MARK: - 4d. Clipped Ramp Audio & Non-Zero Seek Sample Parity (Group 3)

    @Test func clippedRampAudioAndNonZeroSeekMatchSequentialExport() async throws {
        let sampleRate: Double = 48_000
        let sourceDuration = CMTime(value: 2, timescale: 1)
        let ramp = SpeedRamp.easeIn(from: 2.0, to: 0.5)

        var edits = TimelineEdits()
        let owner = try #require(edits.segments(sourceDuration: sourceDuration).first).id
        let rampOK = edits.setSpeedRamp(segmentID: owner, ramp: ramp, audioMode: .varispeed, sourceDuration: sourceDuration)
        try #require(rampOK)
        let segments = edits.segments(sourceDuration: sourceDuration)

        // Clipped track range starting at 0.5 s (24_000..<96_000)
        let trackRange = CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 3, timescale: 2))
        let plan = try RetimedAudioPlan(segments: segments, trackRange: trackRange, sampleRate: sampleRate)
        let delivery = AudioDeliveryFormat(sampleRate: sampleRate, sourceChannels: 1, outputChannels: 1,
                                           ceilingDB: -1, sourceLayout: nil, aac: nil)
        let omega = 2.0 * Double.pi * 440.0 / sampleRate
        let readerFactory: RetimedAudioReaderFactory = { frameRange in
            SyntheticPCMReader(frames: frameRange, sampleRate: Int32(sampleRate)) { idx in
                Float(0.35 * sin(omega * Double(idx)))
            }
        }

        // Sequential export stream
        let exportSource = try RetimedAudioSampleSource(plan: plan, delivery: delivery, makeReader: readerFactory)
        try exportSource.start()
        var sequential: [Float] = []
        while let sample = exportSource.next() {
            try sample.withAudioBufferList { buffers, _ in
                let buf = try #require(buffers.first)
                let ptr = try #require(buf.mData).assumingMemoryBound(to: Float.self)
                sequential.append(contentsOf: UnsafeBufferPointer(start: ptr, count: sample.numSamples))
            }
        }
        try #require(exportSource.completed && sequential.count == Int(plan.totalFrames))

        // Verify clipped leading silence + slower second-half varispeed pitch (starting at 0.5 s of 2x->0.5x ramp,
        // the trailing half plays below 1x -> dominant frequency < 440 Hz, NOT restarting at 2x = 880 Hz!).
        let activeRun = try #require(plan.runs.first { $0.sourceFrames != nil })
        let activeStart = Int(activeRun.editedFrames.lowerBound)
        let activeEnd = Int(activeRun.editedFrames.upperBound)
        let tailWindow = Array(sequential[(activeStart + (activeEnd - activeStart) / 2)..<activeEnd])
        let tailFreq = dominantFrequency(in: tailWindow, sampleRate: sampleRate, searchRange: 150...1000)
        #expect(tailFreq < 440.0, "Clipped ramp tail should reflect slower half (<440 Hz), got \(tailFreq) Hz")

        // Non-zero seek into the middle of the clipped ramp via RetimedAudioPreviewFeed
        let seekFrame = activeRun.editedFrames.lowerBound + (activeRun.editedFrames.upperBound - activeRun.editedFrames.lowerBound) / 2
        let feed = try RetimedAudioPreviewFeed(plan: plan, delivery: delivery, makeReader: readerFactory)
        let reader = try feed.start(at: seekFrame)
        var sought: [Float] = []
        while try reader.next({ buffer, _ in
            sought.append(contentsOf: buffer)
        }) {}

        let expectedTail = Array(sequential[Int(seekFrame)...])
        try #require(sought.count == expectedTail.count)
        let maxDiff = zip(sought, expectedTail).map { abs($0 - $1) }.max() ?? 0
        #expect(maxDiff < 1e-6, "Seeked ramp audio must match sequential export identically, maxDiff=\(maxDiff)")
    }

    // MARK: - 5. Retimed Target-Size, FPS Step-Down, Boundary Clicks & MKV Delivery / Input

    @Test func retimedTargetSizeAndMKVDeliveryAndInput() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimeDelivery-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try await makeToneVideo(in: dir, name: "src.mov", durationSeconds: 1.0, fps: 15, frequencyHz: 440.0)
        let sourceDuration = CMTime(value: 1, timescale: 1)

        var grade = Grade()
        let owner = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first).id
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let slowOK = grade.timeline.setSpeed(segmentID: owner, rate: halfRate,
                                             slowMotionMethod: .nearest, sourceDuration: sourceDuration)
        try #require(slowOK)
        let holdID = grade.timeline.insertFreezeFrame(
            at: CMTime(value: 5, timescale: 15),
            duration: CMTime(value: 1, timescale: 2),
            sourceDuration: sourceDuration
        )
        try #require(holdID != nil)
        // Edited duration = 2.0 s (half speed) + 0.5 s (freeze) = 2.5 s.

        // A) Retimed Target-Size export
        let targetLimit: Int64 = 350_000
        let sizedOut = dir.appending(path: "retimed-sized.mp4")
        try await ProductionExport.run(
            source: source, grade: grade, destination: sizedOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mp4", "targetBytes": String(targetLimit)]
        )
        let attrs = try FileManager.default.attributesOfItem(atPath: sizedOut.path)
        let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        #expect(actualSize > 0 && actualSize <= targetLimit,
                "Retimed target-size output=\(actualSize) bytes, limit=\(targetLimit)")
        let sizedAsset = AVURLAsset(url: sizedOut, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let sizedDuration = try await sizedAsset.load(.duration).seconds
        #expect(abs(sizedDuration - 2.5) < 0.12, "Retimed target-size duration=\(sizedDuration), expected ~2.5 s")

        // B) Retimed MKV output + MKV retimed input (requires ffmpeg in environment)
        guard (try? FFmpegTools()) != nil else { return }

        let mkvOut = dir.appending(path: "retimed.mkv")
        try await ProductionExport.run(
            source: source, grade: grade, destination: mkvOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mkv"]
        )
        #expect(FileManager.default.fileExists(atPath: mkvOut.path))
        let preparedMKV = try await MediaFormats.prepareVideoWithWarnings(mkvOut)
        let mkvAsset = preparedMKV.makeAsset(preciseTiming: true)
        let mkvDuration = try await mkvAsset.load(.duration).seconds
        #expect(abs(mkvDuration - 2.5) < 0.15, "Retimed MKV output duration=\(mkvDuration), expected ~2.5 s")

        // Now use that MKV as retimed INPUT -> capture frame & export to MP4 at 2.0x!
        var mkvInGrade = Grade()
        let mkvDurTime = try await mkvAsset.load(.duration)
        let mkvOwner = try #require(mkvInGrade.timeline.segments(sourceDuration: mkvDurTime).first).id
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let fastOK = mkvInGrade.timeline.setSpeed(segmentID: mkvOwner, rate: doubleRate,
                                                  slowMotionMethod: .nearest, sourceDuration: mkvDurTime)
        try #require(fastOK)
        let capturedMKV = try await GradeEngine().editedVideoFrame(from: mkvOut, at: 0.5, with: mkvInGrade)
        #expect(!capturedMKV.isGap && capturedMKV.image.extent.width >= 64)

        let fromMKVOut = dir.appending(path: "from-mkv-retimed.mp4")
        try await ProductionExport.run(
            source: mkvOut, grade: mkvInGrade, destination: fromMKVOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mp4"]
        )
        let fromMKVAsset = AVURLAsset(url: fromMKVOut, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let fromMKVDuration = try await fromMKVAsset.load(.duration).seconds
        #expect(abs(fromMKVDuration - (mkvDuration / 2.0)) < 0.15,
                "Retimed MKV-input export duration=\(fromMKVDuration), expected ~\(mkvDuration / 2.0)")
    }

    // MARK: - 5b. Target-Size FPS Step-Down & Audio Boundary Discontinuity (Group 7)

    @Test func retimedTargetSizeFPSStepDownAndAudioBoundaryContinuity() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimeStepClick-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A) Tight targetBytes forcing DeliveryBudget FPS step-down + retry on a 60 fps retimed clip
        let highFPSSrc = dir.appending(path: "src60.mov")
        try await writeTestVideo(to: highFPSSrc, frameRate: FrameRate(numerator: 60), frameCount: 60) { index in
            (UInt8((index * 29 + 15) % 240), UInt8((index * 13 + 40) % 240), UInt8((index * 7 + 80) % 240))
        }
        let dur60 = CMTime(value: 60, timescale: 60)
        var slowGrade = Grade()
        let owner60 = try #require(slowGrade.timeline.segments(sourceDuration: dur60).first).id
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let slow60OK = slowGrade.timeline.setSpeed(segmentID: owner60, rate: half,
                                                   slowMotionMethod: .nearest, sourceDuration: dur60)
        try #require(slow60OK)

        // Edited duration is 2.0 s at 60 fps; a tight 55 KB target forces bitrate/FPS budget step-down & retry.
        let tightBytes: Int64 = 55_000
        let stepDownOut = dir.appending(path: "stepdown.mp4")
        let plan = try await ProductionExport.plan(
            source: highFPSSrc, grade: slowGrade, destination: stepDownOut,
            preset: "custom", aspect: "keep",
            settings: ["container": "mp4", "targetBytes": String(tightBytes)]
        )
        #expect(plan.targetBytes == tightBytes)
        try await ProductionExport.run(
            source: highFPSSrc, grade: slowGrade, destination: stepDownOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mp4", "targetBytes": String(tightBytes)]
        )
        let attrs = try FileManager.default.attributesOfItem(atPath: stepDownOut.path)
        let actualBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        #expect(actualBytes > 0 && actualBytes <= tightBytes,
                "Expected retimed FPS step-down output <= \(tightBytes) bytes, got \(actualBytes)")
        let stepAsset = AVURLAsset(url: stepDownOut, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let stepDur = try await stepAsset.load(.duration).seconds
        #expect(abs(stepDur - 2.0) < 0.12, "Expected 2.0 s duration after FPS step-down, got \(stepDur)")

        // B) Audio boundary click check across 1x -> 0.5x -> freeze -> 1x
        let toneSrc = try await makeToneVideo(in: dir, name: "click-src.mov", durationSeconds: 1.5, fps: 20, frequencyHz: 440.0)
        let toneDur = CMTime(value: 3, timescale: 2)
        var clickGrade = Grade()
        let seg2Opt = clickGrade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: toneDur)
        let seg2 = try #require(seg2Opt)
        let seg3Opt = clickGrade.timeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: toneDur)
        _ = try #require(seg3Opt)
        let clickSpeedOK = clickGrade.timeline.setSpeed(segmentID: seg2, rate: half, audioMode: .keepPitch,
                                                        slowMotionMethod: .nearest, sourceDuration: toneDur)
        try #require(clickSpeedOK)
        let clickFreezeID = clickGrade.timeline.insertFreezeFrame(
            at: CMTime(value: 1, timescale: 1),
            duration: CMTime(value: 1, timescale: 2),
            sourceDuration: toneDur
        )
        try #require(clickFreezeID != nil)

        let clickOut = dir.appending(path: "click-out.mov")
        try await ProductionExport.run(
            source: toneSrc, grade: clickGrade, destination: clickOut,
            preset: "custom", aspect: "keep", includeLocation: false,
            settings: ["container": "mov", "audioMode": "mono", "audioKbps": "128"]
        )
        let decoded = try await decodeAudio(clickOut)
        try #require(decoded.samples.count > 48_000)

        // Check boundary windows around transitions: 0.5 s (1x->0.5x), 1.5 s (0.5x->freeze), 2.0 s (freeze->1x).
        // A 440 Hz tone at 0.35 amplitude has max legitimate step 0.35 * 2*pi*440/48000 ≈ 0.020; any hard click spikes > 0.1.
        let sr = Int(decoded.rate.rounded())
        for boundarySec in [0.5, 1.5, 2.0] {
            let center = Int((boundarySec * Double(sr)).rounded())
            let lo = max(1, center - sr / 20)
            let hi = min(decoded.samples.count - 1, center + sr / 20)
            var maxStep: Float = 0
            for i in lo...hi {
                maxStep = max(maxStep, abs(decoded.samples[i] - decoded.samples[i - 1]))
            }
            #expect(maxStep < 0.05, "Audio click detected near \(boundarySec) s boundary: maxStep=\(maxStep)")
        }
    }

    // MARK: - Helpers

    private func makeToneVideo(in dir: URL, name: String, frameRate: FrameRate, durationSeconds: Double, frequencyHz: Double) async throws -> URL {
        let videoOnly = dir.appending(path: "v-\(name)")
        let frameCount = Int((durationSeconds * frameRate.value).rounded())
        try await writeTestVideo(to: videoOnly, frameRate: frameRate, frameCount: frameCount) { index in
            (UInt8((index * 17 + 40) % 220 + 20), 120, 180)
        }
        let audioOnly = dir.appending(path: "a-\(name).wav")
        try writeSineWAV(to: audioOnly, sampleRate: 48_000, durationSeconds: durationSeconds, frequencyHz: frequencyHz)

        let composition = AVMutableComposition()
        let vAsset = AVURLAsset(url: videoOnly, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let aAsset = AVURLAsset(url: audioOnly, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let vDur = try await vAsset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: vDur)
        for (asset, type) in [(vAsset, AVMediaType.video), (aAsset, AVMediaType.audio)] {
            let srcTrack = try #require(try await asset.loadTracks(withMediaType: type).first)
            let dstTrack = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
            try dstTrack.insertTimeRange(range, of: srcTrack, at: .zero)
        }
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let out = dir.appending(path: name)
        session.outputURL = out
        session.outputFileType = .mov
        await session.export()
        if let error = session.error { throw error }
        try #require(session.status == .completed)
        return out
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

    private func readAudioMix(_ mix: AVAudioMix, asset: AVComposition, track: AVAssetTrack,
                              frames: Range<Int64>) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        defer { if reader.status == .reading { reader.cancelReading() } }
        var settings = AudioEditing.floatPCM
        settings[AVSampleRateKey] = 48_000
        settings[AVNumberOfChannelsKey] = 1
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        output.audioMix = mix
        reader.timeRange = CMTimeRange(
            start: CMTime(value: frames.lowerBound, timescale: 48_000),
            end: CMTime(value: frames.upperBound, timescale: 48_000)
        )
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var result: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0 else { continue }
            try sample.withAudioBufferList { buffers, _ in
                let buf = try #require(buffers.first)
                let ptr = try #require(buf.mData).assumingMemoryBound(to: Float.self)
                result.append(contentsOf: UnsafeBufferPointer(start: ptr, count: sample.numSamples))
            }
        }
        if let error = reader.error { throw error }
        try #require(reader.status == .completed)
        return result
    }

    private func makeToneVideo(in dir: URL, name: String, durationSeconds: Double, fps: Int, frequencyHz: Double) async throws -> URL {
        let videoOnly = dir.appending(path: "v-\(name)")
        let frameCount = Int((durationSeconds * Double(fps)).rounded())
        try await writeTestVideo(to: videoOnly, frameRate: FrameRate(numerator: fps), frameCount: frameCount) { index in
            (UInt8((index * 17 + 40) % 220 + 20), 120, 180)
        }
        let audioOnly = dir.appending(path: "a-\(name).wav")
        try writeSineWAV(to: audioOnly, sampleRate: 48_000, durationSeconds: durationSeconds, frequencyHz: frequencyHz)

        let composition = AVMutableComposition()
        let vAsset = AVURLAsset(url: videoOnly, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let aAsset = AVURLAsset(url: audioOnly, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: durationSeconds, preferredTimescale: 48_000))
        for (asset, type) in [(vAsset, AVMediaType.video), (aAsset, AVMediaType.audio)] {
            let srcTrack = try #require(try await asset.loadTracks(withMediaType: type).first)
            let dstTrack = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
            try dstTrack.insertTimeRange(range, of: srcTrack, at: .zero)
        }
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let out = dir.appending(path: name)
        session.outputURL = out
        session.outputFileType = .mov
        await session.export()
        if let error = session.error { throw error }
        try #require(session.status == .completed)
        return out
    }

    private func writeSineWAV(to url: URL, sampleRate: Double, durationSeconds: Double, frequencyHz: Double) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let totalFrames = AVAudioFrameCount((sampleRate * durationSeconds).rounded())
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames))
        buffer.frameLength = totalFrames
        let channel = try #require(buffer.floatChannelData)[0]
        let omega = 2.0 * Double.pi * frequencyHz / sampleRate
        for i in 0..<Int(totalFrames) {
            channel[i] = Float(0.35 * sin(omega * Double(i)))
        }
        try file.write(from: buffer)
    }

    private func writeMovingBarVideo(to url: URL, width: Int, height: Int, fps: Int32, frameCount: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        try #require(writer.canAdd(input))
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let strideBytes = CVPixelBufferGetBytesPerRow(pixels)
            let barStart = 8 + frame * 4
            let barEnd = barStart + 4
            for y in 0..<height {
                for x in 0..<width {
                    let off = y * strideBytes + x * 4
                    let v: UInt8 = (x >= barStart && x < barEnd) ? 240 : 20
                    base[off] = v
                    base[off + 1] = v
                    base[off + 2] = v
                    base[off + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        try #require(writer.status == .completed)
    }

    private func decodeColorIndices(from asset: AVAsset, track: AVAssetTrack) throws -> [Int] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var result: [Int] = []
        while let sample = output.copyNextSampleBuffer() {
            let pixels = try #require(sample.imageBuffer)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let center = (CVPixelBufferGetHeight(pixels) / 2) * CVPixelBufferGetBytesPerRow(pixels)
                + (CVPixelBufferGetWidth(pixels) / 2) * 4
            let b = Int(base[center])
            let g = Int(base[center + 1])
            let r = Int(base[center + 2])
            let rBin = min(3, max(0, Int((Double(r - 20) / 72.0).rounded())))
            let gBin = min(3, max(0, Int((Double(g - 20) / 72.0).rounded())))
            let bBin = min(3, max(0, Int((Double(b - 20) / 72.0).rounded())))
            result.append(rBin * 16 + gBin * 4 + bBin)
        }
        if let error = reader.error { throw error }
        try #require(reader.status == .completed)
        return result
    }

    private func readFrameRGB(from asset: AVAsset, track: AVAssetTrack, frameIndex: Int, width: Int, height: Int) throws -> [UInt8] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var idx = 0
        while let sample = output.copyNextSampleBuffer() {
            if idx == frameIndex {
                let pixels = try #require(sample.imageBuffer)
                let ci = CIImage(cvPixelBuffer: pixels)
                let ctx = CIContext()
                var rgba = [UInt8](repeating: 0, count: width * height * 4)
                ctx.render(ci, toBitmap: &rgba, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: GradeEngine.sRGB)
                reader.cancelReading()
                return rgba
            }
            idx += 1
        }
        throw LuttyError.message("Frame \(frameIndex) not found in \(asset)")
    }

    /// Direct Goertzel/DFT scan over `searchRange` (2 Hz steps) on the middle window of mono audio.
    private func dominantFrequency(in samples: [Float], sampleRate: Double, searchRange: ClosedRange<Double>) -> Double {
        let windowLen = min(samples.count, 16_384)
        guard windowLen >= 1024 else { return 0 }
        let start = max(0, (samples.count - windowLen) / 2)
        let slice = Array(samples[start..<(start + windowLen)])
        var bestFreq = searchRange.lowerBound
        var bestPower = -1.0
        var freq = searchRange.lowerBound
        while freq <= searchRange.upperBound {
            let omega = 2.0 * Double.pi * freq / sampleRate
            let coeff = 2.0 * cos(omega)
            var sPrev = 0.0
            var sPrev2 = 0.0
            for x in slice {
                let s = Double(x) + coeff * sPrev - sPrev2
                sPrev2 = sPrev
                sPrev = s
            }
            let power = sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2
            if power > bestPower {
                bestPower = power
                bestFreq = freq
            }
            freq += 2.0
        }
        return bestFreq
    }
}

private final class SyntheticPCMReader: AudioSampleSource {
    private let frames: Range<Int64>
    private let sampleRate: Int32
    private let generator: (Int64) -> Float
    private var cursor: Int64
    private var started = false
    private var cancelled = false
    private(set) var error: Error?
    private let format: CMAudioFormatDescription

    var completed: Bool { started && !cancelled && error == nil && cursor >= frames.upperBound }

    init(frames: Range<Int64>, sampleRate: Int32, generator: @escaping (Int64) -> Float) {
        self.frames = frames
        self.sampleRate = sampleRate
        self.generator = generator
        self.cursor = frames.lowerBound
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc
        )
        self.format = desc!
    }

    func start() throws { started = true }

    func next() -> CMSampleBuffer? {
        guard started, !cancelled, error == nil, cursor < frames.upperBound else { return nil }
        let count = Int(min(1024, frames.upperBound - cursor))
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count {
            samples[i] = generator(cursor + Int64(i))
        }
        let bytes = count * MemoryLayout<Float>.stride
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        samples.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                              offsetIntoDestination: 0, dataLength: bytes)
        }
        var sample: CMSampleBuffer?
        let pts = CMTime(value: cursor, timescale: sampleRate)
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: count, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample
        ) == noErr else { return nil }
        cursor += Int64(count)
        return sample
    }

    func cancel() { cancelled = true }
}
