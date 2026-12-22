import AVFoundation
import CoreImage
import Darwin
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ExportSetsTests {
    private func makeScratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-export-sets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func storeHardeningRefusesCorruptOversizedFutureAndFIFO() throws {
        // 1. Corrupt JSON
        let corruptDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let corruptURL = corruptDir.appending(path: "sets.json")
        let corruptPayload = Data("{ not json".utf8)
        try corruptPayload.write(to: corruptURL)
        let corruptStore = ExportSetStore(directory: corruptDir)
        #expect(corruptStore.loadError != nil)
        #expect(throws: LuttyError.self) { try corruptStore.checkReadable() }
        #expect(throws: LuttyError.self) {
            try corruptStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
        }
        // Corrupt file must not be clobbered.
        #expect(try Data(contentsOf: corruptURL) == corruptPayload)

        // 2. Oversized file (> 1 MiB)
        let bigDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: bigDir) }
        let bigURL = bigDir.appending(path: "sets.json")
        try Data(repeating: 0x20, count: ExportSetStore.maximumFileBytes + 128).write(to: bigURL)
        let bigStore = ExportSetStore(directory: bigDir)
        #expect(bigStore.loadError?.contains("1 MiB") == true)
        #expect(throws: LuttyError.self) {
            try bigStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
        }

        // 3. Future version
        let futureDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: futureDir) }
        let futureURL = futureDir.appending(path: "sets.json")
        let futurePayload = Data(#"{"version":99,"sets":[]}"#.utf8)
        try futurePayload.write(to: futureURL)
        let futureStore = ExportSetStore(directory: futureDir)
        #expect(futureStore.loadError?.contains("version 99") == true)
        #expect(throws: LuttyError.self) {
            try futureStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
        }
        #expect(try Data(contentsOf: futureURL) == futurePayload)

        // 4. Non-regular FIFO file must fail nonblockingly without hanging.
        let fifoDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: fifoDir) }
        let fifoURL = fifoDir.appending(path: "sets.json")
        #expect(mkfifo(fifoURL.path, 0o600) == 0)
        let fifoStore = ExportSetStore(directory: fifoDir)
        #expect(fifoStore.loadError != nil)
        #expect(throws: LuttyError.self) { try fifoStore.checkReadable() }
    }

    /// Location became opt-in, but sets saved before then keep the behaviour they were saved with.
    @Test func savedMembersKeepTheLocationTheyWereSavedWith() throws {
        func decode(_ json: String) throws -> ExportSetMember {
            try JSONDecoder().decode(ExportSetMember.self, from: Data(json.utf8))
        }
        let id = UUID().uuidString
        let old = try decode(#"{"id": "\#(id)", "preset": "high-def-image"}"#)
        #expect(old.location == nil && old.includedLocationBeforeOptIn && old.defaultLocation(following: .omit))
        let oldWeb = try decode(#"{"id": "\#(id)", "preset": "web-2048"}"#)
        #expect(!oldWeb.defaultLocation(following: .omit))

        // Saving and reading it again changes nothing.
        let again = try JSONDecoder().decode(ExportSetMember.self, from: JSONEncoder().encode(old))
        #expect(again == old && again.defaultLocation(following: .omit))

        // A new member leaves location out, and still does after a save.
        let new = ExportSetMember(preset: "high-def-image", aspect: "keep")
        #expect(!new.defaultLocation(following: .omit))
        let newAgain = try JSONDecoder().decode(ExportSetMember.self, from: JSONEncoder().encode(new))
        #expect(newAgain == new && !newAgain.defaultLocation(following: .omit))

        // Choosing another preset drops the old default.
        var changed = old
        changed.preset = "web-2048"
        #expect(!changed.defaultLocation(following: .omit))
    }

    @Test func locationFollowsTheSettingUnlessTheMemberSays() {
        let quiet = ExportSetMember(preset: "web-2048")
        #expect(!quiet.defaultLocation(following: .omit))
        #expect(quiet.defaultLocation(following: .include))
        // The member's own choice wins over whatever the setting gives.
        let leavesOut = ExportSetMember(preset: "web-2048", location: false)
        #expect(!leavesOut.resolvedLocation(defaultLocation: leavesOut.defaultLocation(following: .include)))
        let includes = ExportSetMember(preset: "web-2048", location: true)
        #expect(includes.resolvedLocation(defaultLocation: includes.defaultLocation(following: .omit)))

        for definition in ExportPresetCatalog.all {
            #expect(!ExportSetMember.defaultLocation(forPreset: definition.id, following: .omit))
            // The prototype preset can't carry location.
            #expect(ExportSetMember.defaultLocation(forPreset: definition.id, following: .include)
                == (definition.id != "prototype"))
        }
        #expect(!ExportSetMember.defaultLocation(forPreset: "no-such-preset", following: .include))
    }
}

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ExportSetsMediaTests {
    private func makeScratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-export-sets-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Generates a tiny 1-second 128×72 clip with 3 distinct regions:
    /// top-left bright green (16:9 variant), bottom-left bright red (current-crop fallback), right half bright blue (9:16 variant).
    private func makeThreeColorClip(at url: URL) async throws {
        let width = 128
        let height = 72
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let engine = GradeEngine()
        let bottomLeftRed = CIImage(color: CIColor(red: 0.92, green: 0.12, blue: 0.12))
            .cropped(to: CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        let topLeftGreen = CIImage(color: CIColor(red: 0.12, green: 0.90, blue: 0.16))
            .cropped(to: CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
        let rightBlue = CIImage(color: CIColor(red: 0.12, green: 0.22, blue: 0.92))
            .cropped(to: CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        let frameImage = rightBlue.composited(over: topLeftGreen).composited(over: bottomLeftRed)
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))

        let pool = try #require(adaptor.pixelBufferPool)
        for index in 0..<24 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess)
            let buffer = try #require(pixelBuffer)
            engine.context.render(frameImage, to: buffer, bounds: frameImage.extent, colorSpace: GradeEngine.sRGB)
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 24)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    /// Generates a tiny 1.5-second 64×36 time-varying clip: 0.0–0.5s red, 0.5–1.0s green, 1.0–1.5s blue.
    private func makeTimeVaryingClip(at url: URL) async throws {
        let width = 64
        let height = 36
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let red = CIImage(color: CIColor(red: 0.92, green: 0.12, blue: 0.12)).cropped(to: bounds)
        let green = CIImage(color: CIColor(red: 0.12, green: 0.90, blue: 0.16)).cropped(to: bounds)
        let blue = CIImage(color: CIColor(red: 0.12, green: 0.22, blue: 0.92)).cropped(to: bounds)

        let pool = try #require(adaptor.pixelBufferPool)
        for index in 0..<36 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess)
            let buffer = try #require(pixelBuffer)
            let frameImage = index < 12 ? red : (index < 24 ? green : blue)
            engine.context.render(frameImage, to: buffer, bounds: bounds, colorSpace: GradeEngine.sRGB)
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 24)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private func sampleCenterRGB(_ image: CIImage) -> (r: UInt8, g: UInt8, b: UInt8) {
        let engine = GradeEngine()
        var pixel = [UInt8](repeating: 0, count: 4)
        let cx = floor(image.extent.midX)
        let cy = floor(image.extent.midY)
        pixel.withUnsafeMutableBytes { bytes in
            engine.context.render(
                image,
                toBitmap: bytes.baseAddress!,
                rowBytes: 4,
                bounds: CGRect(x: cx, y: cy, width: 1, height: 1),
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
        return (pixel[0], pixel[1], pixel[2])
    }

    @Test func threeOutputSetUsesDistinctCropVariantsAndNonCollidingNames() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appending(path: "clip.mov")
        try await makeThreeColorClip(at: clip)

        // Top-left (green) saved for 16:9; right half (blue) saved for 9:16; bottom-left (red) current-crop fallback.
        var grade = Grade()
        grade.crop = .original
        grade.cropRectangle = CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5) // red bottom-left fallback for poster
        grade.cropVariants["16:9"] = CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.5) // green top-left 16:9 (64×36)
        grade.cropVariants["9:16"] = CGRect(x: 0.65, y: 0.0, width: 40.5 / 128.0, height: 1.0) // blue right 9:16

        let members = ExportSet.builtIn[0].members
        #expect(members.map(\.preset) == ["youtube-1080p", "instagram-reel", "poster-frame"])

        var names = ExportNames()
        var destinations: [String: URL] = [:]
        for member in members {
            let exts = try ProductionExport.outputExtensions(source: clip, preset: member.preset, settings: member.settings)
            #expect(exts.count == 1)
            let stem = clip.deletingPathExtension().lastPathComponent + "__" + member.preset
            let dest = names.allocate(dir.appending(path: "\(stem).\(exts[0])"))
            destinations[member.preset] = dest
            try await ProductionExport.run(
                source: clip,
                grade: grade,
                destination: dest,
                preset: member.preset,
                aspect: member.aspect,
                includeLocation: false,
                settings: member.settings
            )
        }

        // All 3 destinations are distinct and exist on disk.
        #expect(Set(destinations.values).count == 3)
        let ytURL = try #require(destinations["youtube-1080p"])
        let reelURL = try #require(destinations["instagram-reel"])
        let posterURL = try #require(destinations["poster-frame"])

        let engine = GradeEngine()
        let ytFrame = try await engine.videoFrame(from: ytURL, at: 0.2, input: .display).image
        let reelFrame = try await engine.videoFrame(from: reelURL, at: 0.2, input: .display).image
        let posterImage = try engine.openStill(posterURL)

        #expect(Int(ytFrame.extent.width) == 1920 && Int(ytFrame.extent.height) == 1080)
        #expect(Int(reelFrame.extent.width) == 1080 && Int(reelFrame.extent.height) == 1920)
        #expect(Int(posterImage.extent.width) == 64 && Int(posterImage.extent.height) == 36)

        let ytRGB = sampleCenterRGB(ytFrame)
        let reelRGB = sampleCenterRGB(reelFrame)
        let posterRGB = sampleCenterRGB(posterImage)
        // All 3 crops produce distinct primary colors: green (16:9), blue (9:16), red (current-crop fallback).
        #expect(ytRGB.g > 180 && ytRGB.r < 90 && ytRGB.b < 90, "ytRGB=\(ytRGB)")
        #expect(reelRGB.b > 180 && reelRGB.r < 90 && reelRGB.g < 90, "reelRGB=\(reelRGB)")
        #expect(posterRGB.r > 180 && posterRGB.g < 90 && posterRGB.b < 90, "posterRGB=\(posterRGB)")
    }

    @Test func posterFrameVideoTimeClampingCutsAndGaps() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appending(path: "time-varying.mov")
        try await makeTimeVaryingClip(at: clip)

        let engine = GradeEngine()
        let baseGrade = Grade()

        // 1. Default (midpoint 0.75s) -> green
        let midOut = dir.appending(path: "mid.png")
        try await ProductionExport.run(
            source: clip, grade: baseGrade, destination: midOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png"]
        )
        let midRGB = sampleCenterRGB(try engine.openStill(midOut))
        #expect(midRGB.g > 180 && midRGB.r < 90 && midRGB.b < 90, "midRGB=\(midRGB)")

        // 2. Explicit time (0.2s) -> red, and matches ProductionExport.posterVideoFrame
        let earlyOut = dir.appending(path: "early.png")
        try await ProductionExport.run(
            source: clip, grade: baseGrade, destination: earlyOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png", "time": "0.2"]
        )
        let earlyRGB = sampleCenterRGB(try engine.openStill(earlyOut))
        #expect(earlyRGB.r > 180 && earlyRGB.g < 80 && earlyRGB.b < 80)
        let earlyPreview = try await ProductionExport.posterVideoFrame(source: clip, grade: baseGrade, settings: ["time": "0.2"])
        #expect(!earlyPreview.isGap)
        #expect(abs(earlyPreview.time - 0.2) < 1e-4)

        // 3. Time > duration clamps cleanly to the end -> blue
        let clampedOut = dir.appending(path: "clamped.png")
        try await ProductionExport.run(
            source: clip, grade: baseGrade, destination: clampedOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png", "time": "99.0"]
        )
        let clampedRGB = sampleCenterRGB(try engine.openStill(clampedOut))
        #expect(clampedRGB.b > 180 && clampedRGB.r < 80 && clampedRGB.g < 80)

        // 4. Ripple-deleted first 0.5s: edited t=0.2s maps to source 0.7s -> green
        let asset = AVURLAsset(url: clip)
        let sourceDuration = try await asset.load(.duration)
        var cutGrade = Grade()
        cutGrade.timeline.rippleDelete = true
        let cutSplit = cutGrade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let cutSecondID = try #require(cutSplit)
        let cutFirstID = try #require(cutGrade.timeline.segments(sourceDuration: sourceDuration.seconds).first?.id)
        #expect(cutFirstID != cutSecondID)
        let cutDeleted = cutGrade.timeline.delete(segmentID: cutFirstID, sourceDuration: sourceDuration.seconds)
        #expect(cutDeleted)
        let cutOut = dir.appending(path: "cut.png")
        try await ProductionExport.run(
            source: clip, grade: cutGrade, destination: cutOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png", "time": "0.2"]
        )
        let cutRGB = sampleCenterRGB(try engine.openStill(cutOut))
        #expect(cutRGB.g > 180 && cutRGB.r < 90 && cutRGB.b < 90, "cutRGB=\(cutRGB)")

        // 5. Non-ripple gap over [0.5s, 1.0s): default midpoint (0.75s) lands inside gap -> black + isGap == true
        var gapGrade = Grade()
        gapGrade.timeline.rippleDelete = false
        let gapSplitStart = gapGrade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let middleID = try #require(gapSplitStart)
        let gapSplitEnd = gapGrade.timeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        _ = try #require(gapSplitEnd)
        let gapDeleted = gapGrade.timeline.delete(segmentID: middleID, sourceDuration: sourceDuration.seconds)
        #expect(gapDeleted)
        let gapPreview = try await ProductionExport.posterVideoFrame(source: clip, grade: gapGrade, settings: [:])
        #expect(gapPreview.isGap)
        let gapOut = dir.appending(path: "gap.png")
        try await ProductionExport.run(
            source: clip, grade: gapGrade, destination: gapOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png"]
        )
        let gapRGB = sampleCenterRGB(try engine.openStill(gapOut))
        #expect(gapRGB.r < 15 && gapRGB.g < 15 && gapRGB.b < 15)
    }
}
