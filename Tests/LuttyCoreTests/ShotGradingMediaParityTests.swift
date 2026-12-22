import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct ShotGradingMediaParityTests {
    /// Generates a tiny 64×36 @ 30fps split-only clip (`changesPlayback == false`) where:
    /// - Left half (`x < 32`) is uniform neutral mid-grey `(128, 128, 128)` so shot deltas produce clean,
    ///   comparable RGB values across preview, FrameCapture and ProductionExport.
    /// - Right half (`x >= 32`) carries a 4-bit spatial frame-index barcode (four 16×18 blocks encoding
    ///   frame indices `0..<12`), catching any 1-frame drift across all three pipelines.
    @Test func splitOnlyMediaParityAcrossPreviewCaptureAndProductionExport() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shot-grading-parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let width = 64
        let height = 36
        let frameCount = 12
        let cutFrame = 6
        let source = directory.appending(path: "source.mov")
        try await writeTestVideo(
            to: source,
            width: width,
            height: height,
            frameRate: .rate30,
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                if x < width / 2 {
                    return (128, 128, 128)
                }
                let bitCol = (x - width / 2) / 16   // 0 or 1
                let bitRow = y / 18                  // 0 or 1
                let bitIndex = bitRow * 2 + bitCol   // 0...3
                let isSet = ((frameIndex >> bitIndex) & 1) == 1
                let v: UInt8 = isSet ? 236 : 20
                return (v, v, v)
            }
        )

        // Build a split-only timeline (`changesPlayback == false`) cut cleanly at frame 6 (6/30s).
        let frames = try await VideoFrameTimeline.load(from: source)
        let cutTime = CMTime(value: Int64(cutFrame), timescale: 30)
        var grade = Grade()
        grade.picture.contrast = 0.15
        let splitResult = try await grade.splitTimeline(at: cutTime.seconds, using: frames)
        let split = try #require(splitResult)
        #expect(!grade.timeline.changesPlayback)
        #expect(grade.timeline.hasEdits)

        let segments = try await frames.snappedSegments(for: grade.timeline)
        #expect(segments.count == 2)
        let shot1ID = segments[0].sectionID
        let shot2ID = segments[1].sectionID
        #expect(shot2ID == split.id)
        #expect(segments[1].startTime == cutTime)

        // Apply distinct manual Picture deltas to Shot 1 (darker & cooler) and Shot 2 (brighter & warmer).
        let shot1Delta = try ShotPictureDelta(offsets: [.exposure: -0.9, .warmth: -0.6])
        let shot2Delta = try ShotPictureDelta(offsets: [.exposure: 0.9, .warmth: 0.6])
        try grade.shotGrades.setPictureDelta(shot1Delta, for: shot1ID)
        try grade.shotGrades.setPictureDelta(shot2Delta, for: shot2ID)

        // Run ProductionExport (native-size ProRes 422 MOV keeps 64×36 without scaling).
        let exported = directory.appending(path: "exported.mov")
        let plan = try await ProductionExport.plan(source: source, grade: grade, destination: exported,
                                                   preset: "high-def-video", aspect: "keep", settings: [:])
        try await ProductionExport.run(source: source, grade: grade, destination: exported,
                                       preset: "high-def-video", aspect: "keep",
                                       includeLocation: false, settings: [:])

        let exportedFrames = try await Self.decodeAllFrames(from: exported)
        #expect(exportedFrames.count == frameCount)

        // Check both sides of the cut and the exact cut frame:
        // frame 5 (last frame of Shot 1), frame 6 (exact cut -> incoming Shot 2), frame 7 (interior of Shot 2).
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for index in [cutFrame - 1, cutFrame, cutFrame + 1] {
            let expectedOwner = index < cutFrame ? shot1ID : shot2ID
            let frameTime = CMTime(value: Int64(index), timescale: 30)

            // 1. Preview path: exact timestamp decode + ShotFrameOwner + ViewerRenderFrame (normal & export preview).
            let decoded = try await frames.frameWithTimestamp(at: frameTime.seconds, input: grade.input)
            #expect(decoded.time == frameTime)
            let previewOwner = ShotFrameOwner.sectionID(at: decoded.time, in: segments, mode: .point)
            #expect(previewOwner == expectedOwner)
            let previewImage = ViewerRenderFrame(
                source: decoded.image,
                grade: grade,
                time: decoded.time.seconds,
                bounds: bounds,
                zoom: 1,
                pan: .zero,
                usesLanczos: false,
                exportPlan: nil,
                pictureOwner: previewOwner
            ).image(using: engine)
            let exportPreviewImage = ViewerRenderFrame(
                source: decoded.image,
                grade: grade,
                time: decoded.time.seconds,
                bounds: bounds,
                zoom: 1,
                pan: .zero,
                usesLanczos: false,
                exportPlan: plan,
                pictureOwner: previewOwner
            ).image(using: engine)

            // 2. FrameCapture path.
            let captured = try await engine.captureVideoFrame(from: source, at: frameTime.seconds, with: grade)

            // 3. ProductionExport decoded frame at `index`.
            let exportedFrame = exportedFrames[index]
            #expect(abs(exportedFrame.pts.seconds - frameTime.seconds) < 0.002)

            // Verify 4-bit source frame identity barcode on the right half (catches any 1-frame drift!).
            let previewID = Self.readFrameBarcode(previewImage, width: width, height: height, context: engine.context)
            let captureID = Self.readFrameBarcode(captured.image, width: width, height: height, context: engine.context)
            let exportID = Self.readFrameBarcode(exportedFrame.image, width: width, height: height, context: engine.context)
            #expect(previewID == index)
            #expect(captureID == index)
            #expect(exportID == index)

            // Verify graded mid-grey patch parity on the left half across all pipelines.
            let previewRGB = Self.samplePatchRGB(previewImage, x: 12, y: 18, context: engine.context)
            let exportPreviewRGB = Self.samplePatchRGB(exportPreviewImage, x: 12, y: 18, context: engine.context)
            let captureRGB = Self.samplePatchRGB(captured.image, x: 12, y: 18, context: engine.context)
            let exportRGB = Self.samplePatchRGB(exportedFrame.image, x: 12, y: 18, context: engine.context)

            // Preview, export-preview, and FrameCapture share the exact same CI render path.
            #expect(Self.maxChannelDiff(previewRGB, captureRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, exportPreviewRGB) <= 2)
            // ProductionExport encodes to ProRes 422 YCbCr and decodes back to sRGB; keep tight tolerance.
            #expect(Self.maxChannelDiff(previewRGB, exportRGB) <= 10)

            // Confirm each side of the cut genuinely carries its shot's direction (Shot 1 dark+cool, Shot 2 bright+warm).
            if index < cutFrame {
                #expect(exportRGB.b > exportRGB.r + 12)
                #expect(exportRGB.g < 120)
            } else {
                #expect(exportRGB.r > exportRGB.b + 12)
                #expect(exportRGB.g > 145)
            }
        }
    }

    /// Retimed speed (`0.5x`, `1x`, `2x`) + freeze frame owned by Shot 2 across Single Preview,
    /// Multi Preview, Frame Capture (`at: CMTime`), and `ProductionExport`.
    @Test @MainActor func retimedSpeedAndFreezeMediaParityAcrossPreviewMultiCaptureAndExport() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shot-retimed-parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let width = 64
        let height = 36
        let frameCount = 12
        let source = directory.appending(path: "source.mov")
        try await writeBarcodedClip(to: source, width: width, height: height, frameRate: .rate30, frameCount: frameCount)

        let sourceDuration = CMTime(value: Int64(frameCount), timescale: 30)
        var grade = Grade()
        grade.picture.contrast = 0.1
        // Split into 3 shots: [0, 4/30), [4/30, 8/30), [8/30, 12/30).
        let shot2Raw = grade.splitTimeline(at: CMTime(value: 4, timescale: 30), sourceDuration: sourceDuration)
        let shot2ID = try #require(shot2Raw)
        let shot3Raw = grade.splitTimeline(at: CMTime(value: 8, timescale: 30), sourceDuration: sourceDuration)
        let shot3ID = try #require(shot3Raw)
        let shot1ID = try #require(grade.timeline.keptSectionIDs.subtracting([shot2ID, shot3ID]).first)

        // Shot 1 at 0.5x (4 source -> 8 edited frames), 2-frame freeze at 4/30 (owned by Shot 2),
        // Shot 2 at 1x (4 source -> 4 edited frames), Shot 3 at 2x (4 source -> 2 edited frames).
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        // Shot 1 holds each source frame. The default method makes up the frames between them, which carry no
        // barcode of their own.
        let setSpeed1 = grade.timeline.setSpeed(segmentID: shot1ID, rate: halfRate, slowMotionMethod: .nearest,
                                                sourceDuration: sourceDuration)
        #expect(setSpeed1)
        let setSpeed3 = grade.timeline.setSpeed(segmentID: shot3ID, rate: doubleRate, sourceDuration: sourceDuration)
        #expect(setSpeed3)
        let freezeRaw = grade.insertTimelineFreezeFrame(
            at: CMTime(value: 4, timescale: 30),
            duration: CMTime(value: 2, timescale: 30),
            sourceDuration: sourceDuration
        )
        let freezeID = try #require(freezeRaw)

        let shot1Delta = try ShotPictureDelta(offsets: [.exposure: -0.9, .warmth: -0.6])
        let shot2Delta = try ShotPictureDelta(offsets: [.exposure: 0.9, .warmth: 0.6])
        let shot3Delta = try ShotPictureDelta(offsets: [.exposure: -0.1, .warmth: 0.75, .tint: -0.5])
        try grade.shotGrades.setPictureDelta(shot1Delta, for: shot1ID)
        try grade.shotGrades.setPictureDelta(shot2Delta, for: shot2ID)
        try grade.shotGrades.setPictureDelta(shot3Delta, for: shot3ID)

        let carrier = try await RetimedPlaybackCarrier(source, timeline: grade.timeline)
        let segments = carrier.snappedSegments
        #expect(segments.map(\.kind) == [.clip, .freeze, .clip, .clip])
        #expect(segments[1].id == freezeID)
        #expect(segments[1].sectionID == shot2ID)
        #expect(carrier.duration == CMTime(value: 16, timescale: 30))

        let exported = directory.appending(path: "exported-retimed.mov")
        try await ProductionExport.run(source: source, grade: grade, destination: exported,
                                       preset: "high-def-video", aspect: "keep",
                                       includeLocation: false, settings: [:])
        let exportedFrames = try await Self.decodeAllFrames(from: exported)
        #expect(exportedFrames.count == 16)

        // Expected (editedFrameIndex, expectedSourceFrameBarcode, expectedOwner)
        let checks: [(index: Int, sourceBarcode: Int, owner: UUID)] = [
            (0, 0, shot1ID),   // Shot 1 0.5x start
            (3, 1, shot1ID),   // Shot 1 0.5x held duplicate
            (7, 3, shot1ID),   // Shot 1 0.5x last frame before freeze
            (8, 4, shot2ID),   // Freeze frame 0 -> owned by Shot 2
            (9, 4, shot2ID),   // Freeze frame 1 -> owned by Shot 2
            (10, 4, shot2ID),  // Shot 2 1x start
            (13, 7, shot2ID),  // Shot 2 1x last frame before 2x cut
            (14, 8, shot3ID),  // Shot 3 2x start
            (15, 10, shot3ID), // Shot 3 2x second frame
        ]
        let sampleTimes = checks.map { CMTime(value: Int64($0.index), timescale: 30) }
        let carrierBuffers = try await Self.readCarrierFrames(carrier, at: sampleTimes)

        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for (offset, check) in checks.enumerated() {
            let tick = sampleTimes[offset]
            #expect(!carrier.isPictureGap(at: tick))
            let owner = ShotFrameOwner.sectionID(at: tick, in: segments, mode: .point)
            #expect(owner == check.owner)

            // 1. Single Preview from RetimedPlaybackCarrier + ViewerRenderFrame.
            let rawPreview = CIImage(cvPixelBuffer: carrierBuffers[offset])
            let previewImage = ViewerRenderFrame(
                source: rawPreview, grade: grade, time: tick.seconds, bounds: bounds,
                zoom: 1, pan: .zero, usesLanczos: false, exportPlan: nil, pictureOwner: owner
            ).image(using: engine)

            // 2. Multi Preview from MultiPreviewCell.
            let multiImage = MultiPreviewCell.image(
                for: .init(source: rawPreview, grade: grade.resolvingShotPicture(for: owner),
                           time: tick.seconds, size: bounds.size, highQuality: true, viewing: .standard),
                using: engine
            )

            // 3. Frame Capture (exact CMTime).
            let captured = try await engine.captureVideoFrame(from: source, at: tick, with: grade)

            // 4. ProductionExport frame.
            let exportedFrame = exportedFrames[check.index]

            // Verify 4-bit source frame identity barcode across all 4 pipelines.
            #expect(Self.readFrameBarcode(previewImage, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(multiImage, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(captured.image, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(exportedFrame.image, width: width, height: height, context: engine.context) == check.sourceBarcode)

            // Verify graded mid-grey patch parity across all 4 pipelines.
            let previewRGB = Self.samplePatchRGB(previewImage, x: 12, y: 18, context: engine.context)
            let multiRGB = Self.samplePatchRGB(multiImage, x: 12, y: 18, context: engine.context)
            let captureRGB = Self.samplePatchRGB(captured.image, x: 12, y: 18, context: engine.context)
            let exportRGB = Self.samplePatchRGB(exportedFrame.image, x: 12, y: 18, context: engine.context)

            #expect(Self.maxChannelDiff(previewRGB, multiRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, captureRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, exportRGB) <= 10)
        }
        // Confirm Shot 1, Shot 2 (including freeze), and Shot 3 produce distinct graded colours.
        let shot1RGB = Self.samplePatchRGB(exportedFrames[0].image, x: 12, y: 18, context: engine.context)
        let freezeRGB = Self.samplePatchRGB(exportedFrames[8].image, x: 12, y: 18, context: engine.context)
        let shot2RGB = Self.samplePatchRGB(exportedFrames[10].image, x: 12, y: 18, context: engine.context)
        let shot3RGB = Self.samplePatchRGB(exportedFrames[14].image, x: 12, y: 18, context: engine.context)
        #expect(Self.maxChannelDiff(freezeRGB, shot2RGB) <= 2)
        #expect(Self.maxChannelDiff(shot1RGB, shot2RGB) > 40)
        #expect(Self.maxChannelDiff(shot2RGB, shot3RGB) > 30)
    }

    @Test func retimedCarrierExactCMTimeGapChecks() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shot-carrier-gap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let clip30 = directory.appending(path: "clip30.mov")
        try await writeTestVideo(to: clip30, width: 64, height: 36, frameRate: .rate30, frameCount: 12)
        let duration30 = CMTime(value: 12, timescale: 30)
        var timeline30 = TimelineEdits()
        timeline30.rippleDelete = false
        let s2Raw = timeline30.split(at: CMTime(value: 3, timescale: 30), sourceDuration: duration30)
        let s2 = try #require(s2Raw)
        let s3Raw = timeline30.split(at: CMTime(value: 6, timescale: 30), sourceDuration: duration30)
        let s3 = try #require(s3Raw)
        let s4Raw = timeline30.split(at: CMTime(value: 9, timescale: 30), sourceDuration: duration30)
        let s4 = try #require(s4Raw)
        let s1 = try #require(timeline30.keptSectionIDs.subtracting([s2, s3, s4]).first)
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let setSpeed30 = timeline30.setSpeed(segmentID: s1, rate: halfRate, sourceDuration: duration30)
        #expect(setSpeed30)
        let deletedS2 = timeline30.delete(segmentID: s2, sourceDuration: duration30.seconds)
        #expect(deletedS2)
        let deletedS4 = timeline30.delete(segmentID: s4, sourceDuration: duration30.seconds)
        #expect(deletedS4)

        // Segments: Shot 1 [0, 6/30) at 0.5x, Gap [6/30, 9/30), Shot 3 [9/30, 12/30) at 1x, Trailing Gap [12/30, 15/30).
        let carrier30 = try await RetimedPlaybackCarrier(clip30, timeline: timeline30)
        #expect(carrier30.duration == CMTime(value: 15, timescale: 30))
        // Negative CMTime clamps to .zero (Shot 1 playable), beyond-duration clamps to trailing gap -> true.
        #expect(!carrier30.isPictureGap(at: CMTime(value: -1, timescale: 30)))
        #expect(!carrier30.isPictureGap(at: CMTime.zero))
        #expect(!carrier30.isPictureGap(at: CMTime(value: 5, timescale: 30)))
        // Exact interior gap start -> gap.
        #expect(carrier30.isPictureGap(at: CMTime(value: 6, timescale: 30)))
        #expect(carrier30.isPictureGap(at: CMTime(value: 8, timescale: 30)))
        // Exact cut out of gap into Shot 3 -> playable.
        #expect(!carrier30.isPictureGap(at: CMTime(value: 9, timescale: 30)))
        #expect(!carrier30.isPictureGap(at: CMTime(value: 11, timescale: 30)))
        // Trailing gap including composition clock anchor at duration - 1/30, exact duration, and beyond -> gap.
        #expect(carrier30.isPictureGap(at: CMTime(value: 12, timescale: 30)))
        #expect(carrier30.isPictureGap(at: CMTime(value: 14, timescale: 30)))
        #expect(carrier30.isPictureGap(at: carrier30.duration))
        #expect(carrier30.isPictureGap(at: CMTime(value: 20, timescale: 30)))
        #expect(carrier30.isPictureGap(at: CMTime.invalid))

        // NTSC 29.97 (30000/1001) exact rational cut boundaries.
        let clipNTSC = directory.appending(path: "clip2997.mov")
        try await writeTestVideo(to: clipNTSC, width: 64, height: 36, frameRate: .ntsc29_97, frameCount: 10)
        let durationNTSC = CMTime(value: 10 * 1001, timescale: 30_000)
        var timelineNTSC = TimelineEdits()
        timelineNTSC.rippleDelete = false
        let ntscCut1 = CMTime(value: 4 * 1001, timescale: 30_000)
        let ntscCut2 = CMTime(value: 7 * 1001, timescale: 30_000)
        let n2Raw = timelineNTSC.split(at: ntscCut1, sourceDuration: durationNTSC)
        let n2 = try #require(n2Raw)
        let n3Raw = timelineNTSC.split(at: ntscCut2, sourceDuration: durationNTSC)
        let n3 = try #require(n3Raw)
        let n1 = try #require(timelineNTSC.keptSectionIDs.subtracting([n2, n3]).first)
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let setSpeedNTSC = timelineNTSC.setSpeed(segmentID: n1, rate: doubleRate, sourceDuration: durationNTSC)
        #expect(setSpeedNTSC)
        let deletedN2 = timelineNTSC.delete(segmentID: n2, sourceDuration: durationNTSC.seconds)
        #expect(deletedN2)
        let carrierNTSC = try await RetimedPlaybackCarrier(clipNTSC, timeline: timelineNTSC)
        // Shot 1 at 2x spans [0, 2*1001/30000), Gap spans [2*1001/30000, 5*1001/30000), Shot 3 spans [5*1001/30000, 8*1001/30000).
        #expect(!carrierNTSC.isPictureGap(at: CMTime(value: -1001, timescale: 30_000)))
        #expect(!carrierNTSC.isPictureGap(at: CMTime(value: 1 * 1001, timescale: 30_000)))
        #expect(carrierNTSC.isPictureGap(at: CMTime(value: 2 * 1001, timescale: 30_000)))
        #expect(carrierNTSC.isPictureGap(at: CMTime(value: 4 * 1001, timescale: 30_000)))
        #expect(!carrierNTSC.isPictureGap(at: CMTime(value: 5 * 1001, timescale: 30_000)))
        #expect(!carrierNTSC.isPictureGap(at: carrierNTSC.duration))
        #expect(!carrierNTSC.isPictureGap(at: CMTime(value: 12 * 1001, timescale: 30_000)))
    }

    /// Excluded gaps (interior + trailing) and ripple cuts across Single Preview, Multi Preview,
    /// Frame Capture (`at: CMTime` and `at: Double`), and `ProductionExport`.
    @Test @MainActor func excludedGapAndRippleCutMediaParityAcrossPreviewMultiCaptureAndExport() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shot-gap-ripple-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let width = 64
        let height = 36
        let frameCount = 12
        let source = directory.appending(path: "source.mov")
        try await writeBarcodedClip(to: source, width: width, height: height, frameRate: .rate30, frameCount: frameCount)
        let sourceDuration = CMTime(value: Int64(frameCount), timescale: 30)
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)

        // --- Part A: Excluded interior & trailing gaps (rippleDelete = false) ---
        var gapGrade = Grade()
        gapGrade.timeline.rippleDelete = false
        let g2Raw = gapGrade.splitTimeline(at: CMTime(value: 3, timescale: 30), sourceDuration: sourceDuration)
        let g2 = try #require(g2Raw)
        let g3Raw = gapGrade.splitTimeline(at: CMTime(value: 6, timescale: 30), sourceDuration: sourceDuration)
        let g3 = try #require(g3Raw)
        let g4Raw = gapGrade.splitTimeline(at: CMTime(value: 9, timescale: 30), sourceDuration: sourceDuration)
        let g4 = try #require(g4Raw)
        let g1 = try #require(gapGrade.timeline.keptSectionIDs.subtracting([g2, g3, g4]).first)
        let deletedG2 = gapGrade.deleteTimelineSegment(id: g2, sourceDuration: sourceDuration.seconds)
        #expect(deletedG2)
        let deletedG4 = gapGrade.deleteTimelineSegment(id: g4, sourceDuration: sourceDuration.seconds)
        #expect(deletedG4)
        try gapGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: -0.8, .warmth: -0.5]), for: g1)
        try gapGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: 0.85, .warmth: 0.55]), for: g3)

        let frames = try await VideoFrameTimeline.load(from: source)
        let gapSegments = try await frames.snappedSegments(for: gapGrade.timeline)
        let gapAsset = try await gapGrade.timeline.asset(from: source)
        let gapExported = directory.appending(path: "exported-gaps.mov")
        try await ProductionExport.run(source: source, grade: gapGrade, destination: gapExported,
                                       preset: "high-def-video", aspect: "keep",
                                       includeLocation: false, settings: [:])
        let gapExportFrames = try await Self.decodeAllFrames(from: gapExported)
        #expect(gapExportFrames.count == frameCount)

        let gapChecks: [(index: Int, isGap: Bool, owner: UUID?)] = [
            (2, false, g1),    // Last frame of Shot 1
            (3, true, nil),    // Start of interior gap
            (4, true, nil),    // Middle of interior gap
            (6, false, g3),    // First frame after interior gap -> Shot 3
            (9, true, nil),    // Start of trailing gap
            (11, true, nil),   // Inside trailing gap (clock anchor region)
        ]
        for check in gapChecks {
            let tick = CMTime(value: Int64(check.index), timescale: 30)
            let owner = ShotFrameOwner.sectionID(at: tick, in: gapSegments, mode: .point)
            #expect(owner == check.owner)
            let editedFrame = try await engine.editedVideoFrameWithOwner(from: source, at: tick, with: gapGrade)
            #expect(editedFrame.isGap == check.isGap)
            #expect(editedFrame.pictureOwner == check.owner)
            let captured = try await engine.captureVideoFrame(from: source, at: tick, with: gapGrade)
            let exportRGB = Self.samplePatchRGB(gapExportFrames[check.index].image, x: 12, y: 18, context: engine.context)
            let captureRGB = Self.samplePatchRGB(captured.image, x: 12, y: 18, context: engine.context)

            if check.isGap {
                let black = CIImage(color: .black).cropped(to: bounds)
                let previewGap = ViewerRenderFrame(
                    source: black, grade: MultiPreviewCell.gapGrade(gapGrade), time: tick.seconds, bounds: bounds,
                    zoom: 1, pan: .zero, usesLanczos: false, exportPlan: nil, pictureOwner: nil
                ).image(using: engine)
                let multiGap = MultiPreviewCell.image(
                    for: .init(source: black, grade: gapGrade, time: tick.seconds, size: bounds.size,
                               isGap: true, highQuality: true, viewing: .standard),
                    using: engine
                )
                #expect(Self.samplePatchRGB(previewGap, x: 12, y: 18, context: engine.context) == (0, 0, 0))
                #expect(Self.samplePatchRGB(multiGap, x: 12, y: 18, context: engine.context) == (0, 0, 0))
                #expect(captureRGB == (0, 0, 0))
                #expect(Self.maxChannelDiff(exportRGB, (0, 0, 0)) <= 4)
            } else {
                let rawPreview = try await Self.readAssetFrame(gapAsset, at: tick)
                let previewImage = ViewerRenderFrame(
                    source: rawPreview, grade: gapGrade, time: tick.seconds, bounds: bounds,
                    zoom: 1, pan: .zero, usesLanczos: false, exportPlan: nil, pictureOwner: owner
                ).image(using: engine)
                let multiImage = MultiPreviewCell.image(
                    for: .init(source: rawPreview, grade: gapGrade.resolvingShotPicture(for: owner),
                               time: tick.seconds, size: bounds.size, highQuality: true, viewing: .standard),
                    using: engine
                )
                #expect(Self.readFrameBarcode(previewImage, width: width, height: height, context: engine.context) == check.index)
                #expect(Self.readFrameBarcode(multiImage, width: width, height: height, context: engine.context) == check.index)
                #expect(Self.readFrameBarcode(captured.image, width: width, height: height, context: engine.context) == check.index)
                #expect(Self.readFrameBarcode(gapExportFrames[check.index].image, width: width, height: height, context: engine.context) == check.index)
                let previewRGB = Self.samplePatchRGB(previewImage, x: 12, y: 18, context: engine.context)
                let multiRGB = Self.samplePatchRGB(multiImage, x: 12, y: 18, context: engine.context)
                #expect(Self.maxChannelDiff(previewRGB, multiRGB) <= 2)
                #expect(Self.maxChannelDiff(previewRGB, captureRGB) <= 2)
                #expect(Self.maxChannelDiff(previewRGB, exportRGB) <= 10)
            }
        }

        // --- Part B: Ripple cut (rippleDelete = true) ---
        var rippleGrade = Grade()
        rippleGrade.timeline.rippleDelete = true
        let r2Raw = rippleGrade.splitTimeline(at: CMTime(value: 4, timescale: 30), sourceDuration: sourceDuration)
        let r2 = try #require(r2Raw)
        let r3Raw = rippleGrade.splitTimeline(at: CMTime(value: 8, timescale: 30), sourceDuration: sourceDuration)
        let r3 = try #require(r3Raw)
        let r1 = try #require(rippleGrade.timeline.keptSectionIDs.subtracting([r2, r3]).first)
        let deletedR2 = rippleGrade.deleteTimelineSegment(id: r2, sourceDuration: sourceDuration.seconds)
        #expect(deletedR2)
        try rippleGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: -0.85, .warmth: -0.55]), for: r1)
        try rippleGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: 0.9, .warmth: 0.55]), for: r3)

        let rippleSegments = try await frames.snappedSegments(for: rippleGrade.timeline)
        let rippleAsset = try await rippleGrade.timeline.asset(from: source)
        let rippleExported = directory.appending(path: "exported-ripple.mov")
        try await ProductionExport.run(source: source, grade: rippleGrade, destination: rippleExported,
                                       preset: "high-def-video", aspect: "keep",
                                       includeLocation: false, settings: [:])
        let rippleExportFrames = try await Self.decodeAllFrames(from: rippleExported)
        #expect(rippleExportFrames.count == 8)

        let rippleChecks: [(editedIndex: Int, sourceBarcode: Int, owner: UUID)] = [
            (3, 3, r1),   // Last frame of Shot 1 before ripple cut
            (4, 8, r3),   // Exact ripple cut -> incoming Shot 3 (source frame 8)
            (5, 9, r3),   // Interior of Shot 3 (source frame 9)
            (7, 11, r3),  // Final frame of Shot 3 (source frame 11)
        ]
        for check in rippleChecks {
            let tick = CMTime(value: Int64(check.editedIndex), timescale: 30)
            let owner = ShotFrameOwner.sectionID(at: tick, in: rippleSegments, mode: .point)
            #expect(owner == check.owner)
            let rawPreview = try await Self.readAssetFrame(rippleAsset, at: tick)
            let previewImage = ViewerRenderFrame(
                source: rawPreview, grade: rippleGrade, time: tick.seconds, bounds: bounds,
                zoom: 1, pan: .zero, usesLanczos: false, exportPlan: nil, pictureOwner: owner
            ).image(using: engine)
            let multiImage = MultiPreviewCell.image(
                for: .init(source: rawPreview, grade: rippleGrade.resolvingShotPicture(for: owner),
                           time: tick.seconds, size: bounds.size, highQuality: true, viewing: .standard),
                using: engine
            )
            let capturedExact = try await engine.captureVideoFrame(from: source, at: tick, with: rippleGrade)
            let capturedDouble = try await engine.captureVideoFrame(from: source, at: tick.seconds, with: rippleGrade)
            let exportedFrame = rippleExportFrames[check.editedIndex]

            #expect(Self.readFrameBarcode(previewImage, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(multiImage, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(capturedExact.image, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(capturedDouble.image, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(exportedFrame.image, width: width, height: height, context: engine.context) == check.sourceBarcode)

            let previewRGB = Self.samplePatchRGB(previewImage, x: 12, y: 18, context: engine.context)
            let multiRGB = Self.samplePatchRGB(multiImage, x: 12, y: 18, context: engine.context)
            let captureExactRGB = Self.samplePatchRGB(capturedExact.image, x: 12, y: 18, context: engine.context)
            let captureDoubleRGB = Self.samplePatchRGB(capturedDouble.image, x: 12, y: 18, context: engine.context)
            let exportRGB = Self.samplePatchRGB(exportedFrame.image, x: 12, y: 18, context: engine.context)

            #expect(Self.maxChannelDiff(previewRGB, multiRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, captureExactRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, captureDoubleRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, exportRGB) <= 10)
        }

        // --- Part C: Trailing ripple cut (delete trailing [8/30, 12/30), capture at exact end) ---
        var trailingRipple = Grade()
        trailingRipple.timeline.rippleDelete = true
        let t2Raw = trailingRipple.splitTimeline(at: CMTime(value: 4, timescale: 30), sourceDuration: sourceDuration)
        let t2 = try #require(t2Raw)
        let t3Raw = trailingRipple.splitTimeline(at: CMTime(value: 8, timescale: 30), sourceDuration: sourceDuration)
        let t3 = try #require(t3Raw)
        let t1 = try #require(trailingRipple.timeline.keptSectionIDs.subtracting([t2, t3]).first)
        let deletedT3 = trailingRipple.deleteTimelineSegment(id: t3, sourceDuration: sourceDuration.seconds)
        #expect(deletedT3)
        try trailingRipple.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: -0.7]), for: t1)
        try trailingRipple.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: 0.9, .warmth: 0.5]), for: t2)

        let trailingEnd = CMTime(value: 8, timescale: 30)
        let endExact = try await engine.editedVideoFrameWithOwner(from: source, at: trailingEnd, with: trailingRipple)
        let endDouble = try await engine.editedVideoFrameWithOwner(from: source, at: trailingEnd.seconds, with: trailingRipple)
        let capturedEndExact = try await engine.captureVideoFrame(from: source, at: trailingEnd, with: trailingRipple)
        let capturedEndDouble = try await engine.captureVideoFrame(from: source, at: trailingEnd.seconds, with: trailingRipple)
        #expect(!endExact.isGap)
        #expect(!endDouble.isGap)
        #expect(endExact.pictureOwner == t2)
        #expect(endDouble.pictureOwner == t2)
        // Right edge is exclusive, so exact end decodes the final visible frame (source frame 7, NOT 8).
        #expect(Self.readFrameBarcode(capturedEndExact.image, width: width, height: height, context: engine.context) == 7)
        #expect(Self.readFrameBarcode(capturedEndDouble.image, width: width, height: height, context: engine.context) == 7)
        let endExactRGB = Self.samplePatchRGB(capturedEndExact.image, x: 12, y: 18, context: engine.context)
        let endDoubleRGB = Self.samplePatchRGB(capturedEndDouble.image, x: 12, y: 18, context: engine.context)
        #expect(Self.maxChannelDiff(endExactRGB, endDoubleRGB) <= 1)
        #expect(endExactRGB.r > endExactRGB.b + 12)
        #expect(endExactRGB.g > 145)

        // --- Part D: NTSC 29.97 (30000/1001) ripple cut capture parity (at: CMTime and at: Double) ---
        let sourceNTSC = directory.appending(path: "source-2997.mov")
        try await writeBarcodedClip(to: sourceNTSC, width: width, height: height, frameRate: .ntsc29_97, frameCount: 12)
        let durationNTSC = CMTime(value: 12 * 1001, timescale: 30_000)
        var ntscGrade = Grade()
        ntscGrade.timeline.rippleDelete = true
        let ntscCut1 = CMTime(value: 4 * 1001, timescale: 30_000)
        let ntscCut2 = CMTime(value: 8 * 1001, timescale: 30_000)
        let n2Raw = ntscGrade.splitTimeline(at: ntscCut1, sourceDuration: durationNTSC)
        let n2 = try #require(n2Raw)
        let n3Raw = ntscGrade.splitTimeline(at: ntscCut2, sourceDuration: durationNTSC)
        let n3 = try #require(n3Raw)
        let n1 = try #require(ntscGrade.timeline.keptSectionIDs.subtracting([n2, n3]).first)
        let deletedN2 = ntscGrade.deleteTimelineSegment(id: n2, sourceDuration: durationNTSC.seconds)
        #expect(deletedN2)
        try ntscGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: -0.85, .warmth: -0.6]), for: n1)
        try ntscGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: 0.85, .warmth: 0.6]), for: n3)

        let ntscChecks: [(editedIndex: Int, sourceBarcode: Int, owner: UUID)] = [
            (3, 3, n1),
            (4, 8, n3),
            (7, 11, n3),
        ]
        for check in ntscChecks {
            let tick = CMTime(value: Int64(check.editedIndex) * 1001, timescale: 30_000)
            let editedExact = try await engine.editedVideoFrameWithOwner(from: sourceNTSC, at: tick, with: ntscGrade)
            let editedDouble = try await engine.editedVideoFrameWithOwner(from: sourceNTSC, at: tick.seconds, with: ntscGrade)
            #expect(editedExact.pictureOwner == check.owner)
            #expect(editedDouble.pictureOwner == check.owner)
            let capExact = try await engine.captureVideoFrame(from: sourceNTSC, at: tick, with: ntscGrade)
            let capDouble = try await engine.captureVideoFrame(from: sourceNTSC, at: tick.seconds, with: ntscGrade)
            #expect(Self.readFrameBarcode(capExact.image, width: width, height: height, context: engine.context) == check.sourceBarcode)
            #expect(Self.readFrameBarcode(capDouble.image, width: width, height: height, context: engine.context) == check.sourceBarcode)
            let exactRGB = Self.samplePatchRGB(capExact.image, x: 12, y: 18, context: engine.context)
            let doubleRGB = Self.samplePatchRGB(capDouble.image, x: 12, y: 18, context: engine.context)
            #expect(Self.maxChannelDiff(exactRGB, doubleRGB) <= 1)
            if check.owner == n1 {
                #expect(exactRGB.b > exactRGB.r + 12)
            } else {
                #expect(exactRGB.r > exactRGB.b + 12)
            }
        }
    }

    /// Verifies actor-safe `VideoFrameTimeline.snappedSegments(for:)` matches both
    /// `TimelineEdits.snappedSegments(sourceDuration:track:)` and `RetimedPlaybackCarrier.snappedSegments`
    /// identically at 30 fps and NTSC 29.97 (`30000/1001`), and checks exact `CMTime` stepping.
    @Test func actorSafeSnappedSegmentsParity() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shot-snapped-parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for (label, rate) in [("30fps", FrameRate.rate30), ("2997ntsc", FrameRate.ntsc29_97)] {
            let url = directory.appending(path: "clip-\(label).mov")
            let frameCount = 12
            try await writeTestVideo(to: url, width: 64, height: 36, frameRate: rate, frameCount: frameCount)

            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let duration = try await asset.load(.duration)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let frames = try await VideoFrameTimeline.load(from: url)

            // Verify exact CMTime stepping preserves sample PTS on every frame without stepping back.
            for index in 0..<frameCount {
                let samplePTS = CMTime(value: Int64(index) * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
                let zeroStep = try await frames.steppedTimestamp(from: samplePTS, by: 0)
                #expect(zeroStep == samplePTS)
                if index + 1 < frameCount {
                    let nextPTS = CMTime(value: Int64(index + 1) * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
                    #expect(try await frames.steppedTimestamp(from: samplePTS, by: 1) == nextPTS)
                }
                if index > 0 {
                    let prevPTS = CMTime(value: Int64(index - 1) * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
                    #expect(try await frames.steppedTimestamp(from: samplePTS, by: -1) == prevPTS)
                }
            }

            // Build timeline with cuts + speed + freeze.
            var timeline = TimelineEdits()
            let cut1 = CMTime(value: 4 * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
            let cut2 = CMTime(value: 8 * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator))
            let s2Raw = timeline.split(at: cut1, sourceDuration: duration)
            let s2 = try #require(s2Raw)
            let s3Raw = timeline.split(at: cut2, sourceDuration: duration)
            let s3 = try #require(s3Raw)
            let s1 = try #require(timeline.keptSectionIDs.subtracting([s2, s3]).first)
            let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))
            let setSpeedOk = timeline.setSpeed(segmentID: s1, rate: halfRate, sourceDuration: duration)
            #expect(setSpeedOk)
            let freezeInserted = timeline.insertFreezeFrame(
                at: cut1,
                duration: CMTime(value: 2 * Int64(rate.denominator), timescale: CMTimeScale(rate.numerator)),
                sourceDuration: duration
            )
            #expect(freezeInserted != nil)

            let fromTimelineActor = try await frames.snappedSegments(for: timeline)
            let fromTrackAsync = try await timeline.snappedSegments(sourceDuration: duration, track: track)
            let carrier = try await RetimedPlaybackCarrier(original: asset, timeline: timeline)

            #expect(fromTimelineActor == fromTrackAsync)
            #expect(fromTimelineActor == carrier.snappedSegments)
        }
    }

    // MARK: - Helpers

    private func writeBarcodedClip(to url: URL, width: Int, height: Int, frameRate: FrameRate, frameCount: Int) async throws {
        try await writeTestVideo(
            to: url,
            width: width,
            height: height,
            frameRate: frameRate,
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                if x < width / 2 {
                    return (128, 128, 128)
                }
                let bitCol = (x - width / 2) / 16
                let bitRow = y / 18
                let bitIndex = bitRow * 2 + bitCol
                let isSet = ((frameIndex >> bitIndex) & 1) == 1
                let v: UInt8 = isSet ? 236 : 20
                return (v, v, v)
            }
        )
    }

    @MainActor
    private static func readCarrierFrames(_ carrier: RetimedPlaybackCarrier, at times: [CMTime]) async throws -> [CVPixelBuffer] {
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

        var buffers: [CVPixelBuffer] = []
        for time in times {
            try #require(await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero))
            let decodeDeadline = ContinuousClock.now + .milliseconds(500)
            var frame: CVPixelBuffer?
            repeat {
                frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
                if frame == nil { try await Task.sleep(for: .milliseconds(10)) }
            } while frame == nil && ContinuousClock.now < decodeDeadline
            buffers.append(try #require(frame))
        }
        return buffers
    }

    @MainActor
    private static func readAssetFrame(_ asset: AVAsset, at time: CMTime) async throws -> CIImage {
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.replaceCurrentItem(with: nil) }
        let readyDeadline = ContinuousClock.now + .seconds(3)
        while item.status == .unknown, ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(item.status == .readyToPlay)
        try #require(await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero))
        let decodeDeadline = ContinuousClock.now + .milliseconds(500)
        var frame: CVPixelBuffer?
        repeat {
            frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
            if frame == nil { try await Task.sleep(for: .milliseconds(10)) }
        } while frame == nil && ContinuousClock.now < decodeDeadline
        return CIImage(cvPixelBuffer: try #require(frame))
    }

    private static func decodeAllFrames(from url: URL) async throws -> [(pts: CMTime, image: CIImage)] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("Exported file has no video track.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not read exported video.")
        }
        var results: [(CMTime, CIImage)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            results.append((pts, CIImage(cvPixelBuffer: buffer)))
        }
        guard reader.status == .completed else {
            throw reader.error ?? LuttyError.message("Reading exported video did not complete.")
        }
        return results
    }

    /// Reads the 4-bit frame index encoded on the right half (`x >= width/2`) of the synthetic clip.
    /// Core Image's y-axis is bottom-up whereas CVPixelBuffer rows in `writeTestVideo` are top-down,
    /// so row 0 of the pixel buffer sits at `y = height - 1 - bufferY`.
    private static func readFrameBarcode(_ image: CIImage, width: Int, height: Int, context: CIContext) -> Int {
        var decoded = 0
        for bitRow in 0..<2 {
            let bufferY = bitRow * 18 + 9
            let ciY = Int(image.extent.minY) + (height - 1 - bufferY)
            for bitCol in 0..<2 {
                let ciX = Int(image.extent.minX) + (width / 2) + bitCol * 16 + 8
                let rgb = samplePatchRGB(image, x: ciX, y: ciY, context: context)
                let luma = (rgb.r + rgb.g + rgb.b) / 3
                if luma >= 128 {
                    decoded |= (1 << (bitRow * 2 + bitCol))
                }
            }
        }
        return decoded
    }

    private static func samplePatchRGB(_ image: CIImage, x: Int, y: Int, context: CIContext) -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let rect = CGRect(x: x, y: y, width: 1, height: 1)
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: rect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private static func maxChannelDiff(_ lhs: (r: Int, g: Int, b: Int), _ rhs: (r: Int, g: Int, b: Int)) -> Int {
        max(abs(lhs.r - rhs.r), max(abs(lhs.g - rhs.g), abs(lhs.b - rhs.b)))
    }
}
