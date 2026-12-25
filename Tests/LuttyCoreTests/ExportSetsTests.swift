import AVFoundation
import CoreImage
import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ExportSetsTests {
    /// Reasons a file of saved sets or presets can't be used. It may still be all the person has.
    enum Unusable: CaseIterable { case damaged, tooLarge, fromANewerVersion, notAFile }

    @Test(arguments: Unusable.allCases)
    func aFileThatCannotBeReadIsNeverOverwritten(_ reason: Unusable) throws {
        try TempDirectory.withTemporaryDirectory(prefix: "unusable-store") { folder in
            func fill(_ url: URL, newer: String) throws -> Data? {
                let contents: Data
                switch reason {
                case .damaged: contents = Data("{ not json".utf8)
                case .tooLarge: contents = Data(repeating: 0x20, count: 1024 * 1024 + 128)
                case .fromANewerVersion: contents = Data(newer.utf8)
                case .notAFile:
                    // Reading a pipe that nobody writes to would hang.
                    try #require(mkfifo(url.path, 0o600) == 0)
                    return nil
                }
                try contents.write(to: url)
                return contents
            }
            func check(_ url: URL, holds contents: Data?) throws {
                if let contents {
                    #expect(try Data(contentsOf: url) == contents)
                } else {
                    var status = stat()
                    #expect(lstat(url.path, &status) == 0 && status.st_mode & S_IFMT == S_IFIFO)
                }
            }

            let setsFile = folder.appending(path: "sets.json")
            let sets = try fill(setsFile, newer: #"{"version":99,"sets":[]}"#)
            let setStore = ExportSetStore(directory: folder)
            #expect(setStore.loadError != nil)
            #expect(throws: LuttyError.self) { try setStore.checkReadable() }
            #expect(throws: LuttyError.self) {
                try setStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
            }
            try check(setsFile, holds: sets)

            let presetsFile = folder.appending(path: "ExportPresets.json")
            let presets = try fill(presetsFile, newer: #"{"version":2,"presets":[{"id":"user:v2","name":"V2"}]}"#)
            let presetStore = UserExportPresetStore(fileURL: presetsFile)
            #expect(presetStore.loadError != nil)
            #expect(throws: LuttyError.self) { try presetStore.checkReadable() }
            #expect(throws: LuttyError.self) {
                try presetStore.save(UserExportPreset(name: "New", mediaKind: .photo, basePreset: "web-2048"))
            }
            try check(presetsFile, holds: presets)
        }
    }

    @Test func locationFollowsTheSettingUnlessTheMemberSays() throws {
        let quiet = ExportSetMember(preset: "web-2048")
        #expect(!quiet.defaultLocation(following: .omit))
        #expect(quiet.defaultLocation(following: .include))
        // Saving a member doesn't turn location on, even for a preset that once included it.
        let archive = ExportSetMember(preset: "high-def-image", aspect: "keep")
        let saved = try JSONDecoder().decode(ExportSetMember.self, from: JSONEncoder().encode(archive))
        #expect(saved == archive && !archive.defaultLocation(following: .omit) && !saved.defaultLocation(following: .omit))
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
        // Green at the top left is saved for 16:9 and blue on the right for 9:16. Red, at the bottom left, is the
        // current crop, which the poster falls back to.
        try await writeTestVideo(to: clip, width: 128, height: 72, frameRate: .rate24, frameCount: 12,
                                 colorForPixel: { _, x, y in
            if x >= 64 { return (30, 56, 235) }
            return y < 36 ? (30, 230, 40) : (235, 30, 30)
        })
        var grade = Grade()
        grade.crop = .original
        grade.cropRectangle = CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5)
        grade.cropVariants["16:9"] = CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.5)
        grade.cropVariants["9:16"] = CGRect(x: 0.65, y: 0.0, width: 40.5 / 128.0, height: 1.0)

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
        // Half a second each of red, green and blue.
        try await writeTestVideo(to: clip, frameRate: .rate24, frameCount: 36) { frame in
            frame < 12 ? (235, 30, 30) : frame < 24 ? (30, 230, 40) : (30, 56, 235)
        }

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
        // 0.2 s is inside frame 4 at 24 fps, and the time reported is that frame's own.
        #expect(abs(earlyPreview.time - 4.0 / 24) < 1e-4)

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
