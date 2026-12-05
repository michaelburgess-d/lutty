import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(2)))
struct ReelCoverTests {
    // MARK: - Fast-tier tests

    @Test(.fastTest) func gridCropRectAcrossAspectRatiosAndOffsets() {
        let vertical9x16 = CGSize(width: 1080, height: 1920)

        // Centered 3:4 crop inside 9:16: width = 1.0, height = (1080 / 0.75) / 1920 = 1440 / 1920 = 0.75
        let center34 = ReelCover.gridCropRect(in: vertical9x16, aspect: .threeByFour, offset: 0)
        #expect(abs(center34.minX - 0) < 1e-6)
        #expect(abs(center34.width - 1) < 1e-6)
        #expect(abs(center34.height - 0.75) < 1e-6)
        #expect(abs(center34.minY - 0.125) < 1e-6)

        // Offset extremes stay strictly inside [0, 1]^2 (y-up: -1 bottom, +1 top)
        let bottom34 = ReelCover.gridCropRect(in: vertical9x16, aspect: .threeByFour, offset: -1)
        let top34 = ReelCover.gridCropRect(in: vertical9x16, aspect: .threeByFour, offset: 1)
        #expect(abs(bottom34.minY - 0) < 1e-6)
        #expect(abs(top34.maxY - 1) < 1e-6)
        #expect(bottom34.minY < center34.minY && center34.minY < top34.minY)

        // Out-of-bounds and non-finite offsets clamp cleanly
        let clampedPos = ReelCover.gridCropRect(in: vertical9x16, aspect: .threeByFour, offset: 99)
        let clampedNeg = ReelCover.gridCropRect(in: vertical9x16, aspect: .threeByFour, offset: -99)
        let nanOffset = ReelCover.gridCropRect(in: vertical9x16, aspect: .threeByFour, offset: Double.nan)
        #expect(clampedPos == top34)
        #expect(clampedNeg == bottom34)
        #expect(nanOffset == center34)

        // Landscape 16:9 overflows horizontally in 3:4, 4:5, and 1:1
        let landscape = CGSize(width: 1920, height: 1080)
        for aspect in ProfileGridAspect.allCases {
            for offset in [-1.0, 0.0, 1.0] {
                let rect = ReelCover.gridCropRect(in: landscape, aspect: aspect, offset: offset)
                #expect(rect.minX >= -1e-9 && rect.minY >= -1e-9)
                #expect(rect.maxX <= 1 + 1e-9 && rect.maxY <= 1 + 1e-9)
                #expect(abs(rect.height - 1) < 1e-6)
                let expectedWidth = (1080 * aspect.ratio) / 1920
                #expect(abs(rect.width - expectedWidth) < 1e-5)
            }
        }

        // Degenerate sizes return unit rect cleanly
        #expect(ReelCover.gridCropRect(in: .zero, aspect: .threeByFour) == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test(.fastTest) func resolvedTimeTracksUpstreamCutsAndDeletedSegmentWarning() {
        // 10s source clip: split at 2s and 5s -> segments [0..2], [2..5], [5..10]
        var timeline = TimelineEdits()
        let split1 = timeline.split(at: 2.0, sourceDuration: 10.0)
        #expect(split1 != nil)
        let split2 = timeline.split(at: 5.0, sourceDuration: 10.0)
        #expect(split2 != nil)

        // Cover chosen at source 7.0s (edited 7.0s before deletion)
        let cover = ReelCover(timeSeconds: 7.0, sourceTimeSeconds: 7.0, gridOffset: 0.25)

        // Delete the first segment [0..2] (ripple delete shifts 7.0s -> 5.0s)
        let firstSeg = timeline.segments(sourceDuration: 10.0)[0]
        let deletedFirst = timeline.delete(segmentID: firstSeg.id, sourceDuration: 10.0)
        #expect(deletedFirst)

        let shifted = cover.resolvedTime(in: timeline, sourceDuration: 10.0)
        #expect(!shifted.sourceSegmentDeleted)
        #expect(shifted.warning == nil)
        #expect(abs(shifted.editedSeconds - 5.0) < 1e-3)

        // Now delete the segment containing source 7.0s ([5..10])
        let remaining = timeline.segments(sourceDuration: 10.0)
        let tailSeg = remaining.last!
        let deletedTail = timeline.delete(segmentID: tailSeg.id, sourceDuration: 10.0)
        #expect(deletedTail)

        let deleted = cover.resolvedTime(in: timeline, sourceDuration: 10.0)
        #expect(deleted.sourceSegmentDeleted)
        #expect(deleted.warning != nil)
        let editedDuration = timeline.duration(sourceDuration: 10.0)
        #expect(deleted.editedSeconds >= 0 && deleted.editedSeconds <= editedDuration)
    }

    @Test(.fastTest) func resolvedTimeHandlesZeroDurationKeepGapMultiCutAndFreezeFrame() {
        // sourceDuration == 0 or non-finite must not emit a false deleted-segment warning
        let coverAt2 = ReelCover(timeSeconds: 2.0, sourceTimeSeconds: 2.0, gridOffset: 0)
        let zeroDur = coverAt2.resolvedTime(in: TimelineEdits(), sourceDuration: 0)
        #expect(zeroDur.editedSeconds == 2.0)
        #expect(!zeroDur.sourceSegmentDeleted)
        #expect(zeroDur.warning == nil)
        let nanDur = coverAt2.resolvedTime(in: TimelineEdits(), sourceDuration: .nan)
        #expect(!nanDur.sourceSegmentDeleted)
        #expect(nanDur.warning == nil)

        // --keep-gap: 10s clip split at 2s and 5s -> keep [0..2], gap [2..5], delete [5..10]
        var gapTimeline = TimelineEdits()
        gapTimeline.rippleDelete = false
        let gapSplit1 = gapTimeline.split(at: 2.0, sourceDuration: 10.0)
        #expect(gapSplit1 != nil)
        let gapSplit2 = gapTimeline.split(at: 5.0, sourceDuration: 10.0)
        #expect(gapSplit2 != nil)
        let segs1 = gapTimeline.segments(sourceDuration: 10.0)
        let deletedGap = gapTimeline.delete(segmentID: segs1[1].id, sourceDuration: 10.0) // [2..5] becomes black gap
        #expect(deletedGap)
        gapTimeline.rippleDelete = true
        let segs2 = gapTimeline.segments(sourceDuration: 10.0)
        let deletedEnd = gapTimeline.delete(segmentID: segs2[2].id, sourceDuration: 10.0) // [5..10] deleted
        #expect(deletedEnd)

        // Cover from deleted [5..10] must snap into surviving [0..2], NEVER into gap [2..5]
        let gapCoverSrc = ReelCover(timeSeconds: 7.0, sourceTimeSeconds: 7.0)
        let gapResolved = gapCoverSrc.resolvedTime(in: gapTimeline, sourceDuration: 10.0)
        #expect(gapResolved.sourceSegmentDeleted)
        #expect(gapResolved.warning != nil)
        #expect(!gapTimeline.isGap(at: gapResolved.editedSeconds, sourceDuration: 10.0))
        #expect(gapResolved.editedSeconds <= 2.0 && gapResolved.editedSeconds >= 1.9)

        // Cover without sourceTimeSeconds pointing inside gap [2..5] also snaps out of the gap
        let gapCoverNoSrc = ReelCover(timeSeconds: 3.5, sourceTimeSeconds: nil)
        let gapNoSrcResolved = gapCoverNoSrc.resolvedTime(in: gapTimeline, sourceDuration: 10.0)
        #expect(gapNoSrcResolved.sourceSegmentDeleted)
        #expect(gapNoSrcResolved.warning != nil)
        #expect(!gapTimeline.isGap(at: gapNoSrcResolved.editedSeconds, sourceDuration: 10.0))
        #expect(gapNoSrcResolved.editedSeconds <= 2.0)

        // Multi-cut nearest surviving segment: 10s clip split at 2s and 6s, ripple-delete middle [2..6]
        var multiCut = TimelineEdits()
        let mcSplit1 = multiCut.split(at: 2.0, sourceDuration: 10.0)
        #expect(mcSplit1 != nil)
        let mcSplit2 = multiCut.split(at: 6.0, sourceDuration: 10.0)
        #expect(mcSplit2 != nil)
        let middleSeg = multiCut.segments(sourceDuration: 10.0)[1]
        let deletedMiddle = multiCut.delete(segmentID: middleSeg.id, sourceDuration: 10.0)
        #expect(deletedMiddle)

        // src = 5.5 is closer to surviving [6..10] (edited start 2.0)
        let nearRight = ReelCover(timeSeconds: 5.5, sourceTimeSeconds: 5.5).resolvedTime(in: multiCut, sourceDuration: 10.0)
        #expect(nearRight.sourceSegmentDeleted)
        #expect(abs(nearRight.editedSeconds - 2.0) < 1e-4)

        // src = 2.5 is closer to surviving [0..2] (edited end 2.0 - holdMargin)
        let nearLeft = ReelCover(timeSeconds: 2.5, sourceTimeSeconds: 2.5).resolvedTime(in: multiCut, sourceDuration: 10.0)
        #expect(nearLeft.sourceSegmentDeleted)
        #expect(abs(nearLeft.editedSeconds - (2.0 - MultiPreviewCell.holdMargin)) < 1e-4)

        // Freeze-frame hold: 10s clip with 2s freeze at 2.0s -> freeze spans edited [2.0..4.0] with sourceStart == 2.0
        var freezeTimeline = TimelineEdits()
        let freezeID = freezeTimeline.insertFreezeFrame(
            at: CMTime(seconds: 2.0, preferredTimescale: 600),
            duration: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceDuration: CMTime(seconds: 10.0, preferredTimescale: 600)
        )
        #expect(freezeID != nil)
        let freezeCover = ReelCover(timeSeconds: 3.0, sourceTimeSeconds: 2.0)
        let freezeResolved = freezeCover.resolvedTime(in: freezeTimeline, sourceDuration: 10.0)
        #expect(!freezeResolved.sourceSegmentDeleted)
        #expect(freezeResolved.warning == nil)
        #expect(abs(freezeResolved.editedSeconds - 3.0) < 1e-4)
    }

    @Test(.fastTest) func reelCoverCodableTolerantAndEditHistoryUndoRedo() throws {
        // Tolerant init clamps bad values
        let weird = ReelCover(timeSeconds: -4.5, sourceTimeSeconds: .infinity, gridOffset: 3.0)
        #expect(weird.timeSeconds == 0)
        #expect(weird.sourceTimeSeconds == nil)
        #expect(weird.gridOffset == 1)

        // Tolerant Codable decodes legacy/minimal payloads
        let minimalJSON = Data(#"{"timeSeconds":1.5}"#.utf8)
        let decoded = try JSONDecoder().decode(ReelCover.self, from: minimalJSON)
        #expect(decoded.timeSeconds == 1.5)
        #expect(decoded.sourceTimeSeconds == nil)
        #expect(decoded.gridOffset == 0)

        // EditHistory records reelCover under timeline scope and cleanly undoes/redoes
        let clipURL = URL(fileURLWithPath: "/tmp/reel-cover-test.mp4")
        let before = Grade()
        var after = before
        after.reelCover = ReelCover(timeSeconds: 2.25, sourceTimeSeconds: 2.25, gridOffset: -0.4)

        var history = EditHistory()
        let change = EditHistoryChange(media: clipURL, before: before, after: after)
        #expect(change.inferredScope == .timeline)
        let recorded = history.record([change], label: "Set Reel Cover", scope: .timeline)
        #expect(recorded)

        var currentGrades: [URL: Grade] = [clipURL: after]
        let undoResult = history.perform(.undo, current: { currentGrades[$0] }, currentMark: { _ in .unmarked })
        let undoApp = try #require(undoResult)
        #expect(undoApp.grades[clipURL]?.reelCover == nil)
        currentGrades[clipURL] = undoApp.grades[clipURL]

        let redoResult = history.perform(.redo, current: { currentGrades[$0] }, currentMark: { _ in .unmarked })
        let redoApp = try #require(redoResult)
        #expect(redoApp.grades[clipURL]?.reelCover == after.reelCover)
    }

    @Test(.fastTest) func automationWorkflowV13RoundTripAndV12Compatibility() async throws {
        let clipURL = URL(fileURLWithPath: "/tmp/clip.mp4")
        let stillURL = URL(fileURLWithPath: "/tmp/photo.jpg")
        let base = Grade()
        var withCover = base
        withCover.reelCover = ReelCover(timeSeconds: 1.5, sourceTimeSeconds: 1.5, gridOffset: 0.3)

        let step = try #require(try AutomationStep.capture(before: base, after: withCover, title: "Set Reel Cover"))
        let wf = AutomationWorkflow(name: "Reel Cover Flow", steps: [step])
        #expect(wf.version == AutomationWorkflow.currentVersion)
        #expect(wf.requiresSourceDuration)
        try wf.validate()

        // Non-reelCover workflows stay below version 13
        var expGrade = Grade()
        expGrade.picture.exposure = 0.25
        let expStep = try #require(try AutomationStep.capture(before: Grade(), after: expGrade, title: "Brighten"))
        let expWorkflow = AutomationWorkflow(name: "Exposure Only", steps: [expStep])
        #expect(expWorkflow.version < 13)
        #expect(!expWorkflow.requiresSourceDuration)

        // Round-trip encode/decode preserves reelCover step
        let encoded = try JSONEncoder().encode(wf)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try decoded.validate()
        #expect(decoded.version == AutomationWorkflow.currentVersion)
        #expect(decoded.requiresSourceDuration)
        #expect(decoded.steps.count == 1)

        // Replay applies to video and skips gracefully on still without throwing
        let prepared = try decoded.prepared(stylePaths: []) { _ in throw LuttyError.message("unused") }
        let appliedVideo = try await prepared.apply(to: Grade(), source: clipURL, sourceDuration: 5.0)
        #expect(appliedVideo.reelCover?.timeSeconds == 1.5)
        #expect(appliedVideo.reelCover?.gridOffset == 0.3)

        let appliedStill = try await prepared.apply(to: Grade(), source: stillURL, sourceDuration: nil)
        #expect(appliedStill.reelCover == nil)

        // Clear step (after: nil) round-trips, does not require sourceDuration, and clears cover on video
        let clearStep = try #require(try AutomationStep.capture(before: withCover, after: base, title: "Clear Reel Cover"))
        let clearWorkflow = AutomationWorkflow(name: "Clear Cover", steps: [clearStep])
        #expect(clearWorkflow.version == 13)
        #expect(!clearWorkflow.requiresSourceDuration)
        let clearDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONEncoder().encode(clearWorkflow))
        try clearDecoded.validate()
        let clearPrepared = try clearDecoded.prepared(stylePaths: []) { _ in throw LuttyError.message("unused") }
        let clearedVideo = try await clearPrepared.apply(to: withCover, source: clipURL, sourceDuration: 5.0)
        #expect(clearedVideo.reelCover == nil)

        // Mislabelled v12 workflow containing reelCover fails validate()
        var mislabelledObj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        mislabelledObj["version"] = 12
        let mislabelledJSON = try JSONSerialization.data(withJSONObject: mislabelledObj)
        let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self, from: mislabelledJSON)
        #expect(throws: Error.self) { try mislabelled.validate() }

        // Strict ReelCoverChange decoding rejects unknown fields and out-of-range values
        func makeV13WorkflowJSON(reelCoverObject: [String: Any]) throws -> Data {
            let obj: [String: Any] = [
                "id": UUID().uuidString,
                "version": 13,
                "name": "Strict Test",
                "steps": [[
                    "id": UUID().uuidString,
                    "title": "Cover",
                    "dependencyNames": [:] as [String: String],
                    "reelCover": reelCoverObject,
                ]],
            ]
            return try JSONSerialization.data(withJSONObject: obj)
        }
        let malformedPayloads: [[String: Any]] = [
            ["after": ["timeSeconds": 1.0, "gridOffset": 0.0], "unknownKey": true],
            ["after": ["timeSeconds": 1.0, "gridOffset": 0.0, "unknownNested": 1]],
            ["after": ["timeSeconds": -0.5, "gridOffset": 0.0]],
            ["after": ["timeSeconds": 1.0, "sourceTimeSeconds": -0.2, "gridOffset": 0.0]],
            ["after": ["timeSeconds": 1.0, "gridOffset": 1.5]],
            ["after": ["timeSeconds": 1.0, "gridOffset": -1.5]],
        ]
        for payload in malformedPayloads {
            let badData = try makeV13WorkflowJSON(reelCoverObject: payload)
            #expect(throws: Error.self) {
                _ = try JSONDecoder().decode(AutomationWorkflow.self, from: badData)
            }
        }

        // v12 workflow JSON without reelCover still decodes and validates cleanly
        var v12Obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(expWorkflow)) as? [String: Any])
        v12Obj["version"] = 12
        let v12JSON = try JSONSerialization.data(withJSONObject: v12Obj)
        let v12 = try JSONDecoder().decode(AutomationWorkflow.self, from: v12JSON)
        try v12.validate()
        #expect(v12.steps.count == 1)
    }

    @Test(.fastTest) func exportCoverRejectsStillAndDestinationCollision() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-reel-cover-reject-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let stillURL = dir.appending(path: "photo.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: stillURL)
        let dest = dir.appending(path: "out__cover.jpg")
        await #expect(throws: Error.self) {
            _ = try await ReelCover.exportCover(from: stillURL, grade: Grade(), to: dest)
        }

        let existingDest = dir.appending(path: "existing__cover.jpg")
        try Data("occupied".utf8).write(to: existingDest)
        let fakeVideo = dir.appending(path: "clip.mp4")
        try Data("not-needed-before-collision".utf8).write(to: fakeVideo)
        await #expect(throws: Error.self) {
            _ = try await ReelCover.exportCover(from: fakeVideo, grade: Grade(), to: existingDest)
        }
    }

    // MARK: - Media-tier test

    @Test(.mediaTest) func exportCoverMatchesFrameCaptureAndWrites1080x1920SRGB() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-reel-cover-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 64x114 (9:16) 2-second clip: red for 0..1s, blue for 1..2s
        let clipURL = dir.appending(path: "reel-sample.mp4")
        try await writeTwoColorVerticalMP4(to: clipURL, width: 64, height: 114)

        var grade = Grade()
        grade.look = Cube(stock: .warm)
        grade.strength = 0.7
        grade.reelCover = ReelCover(timeSeconds: 1.2, sourceTimeSeconds: 1.2, gridOffset: 0.0)
        var overlay = TextOverlay(kind: .title)
        overlay.content = "COVER"
        overlay.start = 1.0
        overlay.end = 2.0
        grade.textOverlays = [overlay]

        let videoDest = dir.appending(path: "reel-sample__instagram-reel.mp4")
        let coverDest = ReelCover.coverDestination(for: videoDest)
        #expect(coverDest.lastPathComponent == "reel-sample__instagram-reel__cover.jpg")

        let exported = try await ReelCover.exportCover(
            from: clipURL,
            grade: grade,
            to: coverDest,
            preset: "instagram-reel",
            aspect: "keep",
            includeLocation: false
        )
        #expect(exported.destination == coverDest)
        #expect(exported.width == 1080)
        #expect(exported.height == 1920)
        #expect(FileManager.default.fileExists(atPath: coverDest.path))

        let cgImage = try loadCGImage(at: coverDest)
        #expect(cgImage.width == 1080)
        #expect(cgImage.height == 1920)
        let colorSpaceName = cgImage.colorSpace?.name as String? ?? ""
        #expect(colorSpaceName.lowercased().contains("srgb") || cgImage.colorSpace == GradeEngine.sRGB)

        // Frame at 1.2s is in the blue half (not red)
        let sample = try cornerRGB(of: cgImage)
        #expect(sample.b > sample.r + 40, "Expected blue-dominant cover frame at 1.2s, got rgb=\(sample)")

        // Parity check against ProductionExport.renderPreview across the FULL frame (including center "COVER" text)
        let engine = GradeEngine()
        let plan = try await ProductionExport.plan(
            source: clipURL,
            grade: grade,
            destination: videoDest,
            preset: "instagram-reel",
            aspect: "keep"
        )
        let captured = try await engine.editedVideoFrameWithOwner(
            from: clipURL,
            at: exported.resolvedTime.editedSeconds,
            with: grade
        )
        let prepared = try await engine.preparedGrade(for: clipURL, with: grade)
        let previewImage = ProductionExport.renderPreview(
            captured.image,
            plan: plan,
            grade: prepared,
            engine: engine,
            time: captured.time,
            pictureOwner: captured.pictureOwner
        )
        let mappedPreview = StillGamutMapping.apply(plan.viewingTransform.apply(to: previewImage), to: .sRGB)
        let previewCG = try #require(engine.context.createCGImage(
            mappedPreview,
            from: CGRect(x: 0, y: 0, width: plan.width, height: plan.height),
            format: .RGBA8,
            colorSpace: StillColorSpace.sRGB.cgColorSpace
        ))
        let exportBytes = try rgbaBytes(of: cgImage)
        let previewBytes = try rgbaBytes(of: previewCG)
        #expect(exportBytes.count == previewBytes.count)

        let width = cgImage.width
        let height = cgImage.height
        var totalAbsDiff = 0
        var sampleCount = 0
        var exportBrightCenterPixels = 0
        var previewBrightCenterPixels = 0
        for y in stride(from: 0, to: height, by: 4) {
            let inCenterY = y >= (height * 30) / 100 && y <= (height * 70) / 100
            for x in stride(from: 0, to: width, by: 4) {
                let idx = (y * width + x) * 4
                let dr = abs(Int(exportBytes[idx]) - Int(previewBytes[idx]))
                let dg = abs(Int(exportBytes[idx + 1]) - Int(previewBytes[idx + 1]))
                let db = abs(Int(exportBytes[idx + 2]) - Int(previewBytes[idx + 2]))
                totalAbsDiff += dr + dg + db
                sampleCount += 3
                if inCenterY && x >= (width * 15) / 100 && x <= (width * 85) / 100 {
                    if exportBytes[idx] > 180 && exportBytes[idx + 1] > 180 && exportBytes[idx + 2] > 180 {
                        exportBrightCenterPixels += 1
                    }
                    if previewBytes[idx] > 180 && previewBytes[idx + 1] > 180 && previewBytes[idx + 2] > 180 {
                        previewBrightCenterPixels += 1
                    }
                }
            }
        }
        let meanAbsDiff = Double(totalAbsDiff) / Double(max(1, sampleCount))
        #expect(meanAbsDiff <= 4.0, "Full-frame cover mean channel diff too high: \(meanAbsDiff)")
        #expect(previewBrightCenterPixels > 50, "Expected timed 'COVER' text overlay in preview center")
        #expect(exportBrightCenterPixels > 50, "Expected timed 'COVER' text overlay in exported cover JPEG")
        let ratio = Double(exportBrightCenterPixels) / Double(max(1, previewBrightCenterPixels))
        #expect(ratio >= 0.8 && ratio <= 1.25, "Center text pixel coverage mismatch: export=\(exportBrightCenterPixels) preview=\(previewBrightCenterPixels)")

        let previewSample = try cornerRGB(of: previewCG)
        #expect(abs(Int(sample.r) - Int(previewSample.r)) <= 6)
        #expect(abs(Int(sample.g) - Int(previewSample.g)) <= 6)
        #expect(abs(Int(sample.b) - Int(previewSample.b)) <= 6)
    }

    // MARK: - Helpers

    private func writeTwoColorVerticalMP4(to url: URL, width: Int, height: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // 30 frames at 15 fps = 2.0 seconds: frames 0..<15 red, frames 15..<30 blue
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
            let buffer = try #require(pixelBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                let rgb: (UInt8, UInt8, UInt8) = frame < 15 ? (220, 40, 40) : (40, 80, 220)
                for y in 0..<height {
                    for x in 0..<width {
                        let off = y * bytesPerRow + x * 4
                        ptr[off] = rgb.2
                        ptr[off + 1] = rgb.1
                        ptr[off + 2] = rgb.0
                        ptr[off + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private func loadCGImage(at url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private func cornerRGB(of image: CGImage) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let bytes = try rgbaBytes(of: image)
        let width = image.width
        let x = 24
        let y = 24
        let idx = (y * width + x) * 4
        return (bytes[idx], bytes[idx + 1], bytes[idx + 2])
    }
}
