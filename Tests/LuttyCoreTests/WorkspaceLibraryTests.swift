import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkspaceLibraryTests {
    private static func makeTempDirectory(prefix: String = "lutty-missing-media-") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: prefix + UUID().uuidString, directoryHint: .isDirectory)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x00]).write(to: url)
    }

    @Test func bookmarkPrecedenceAndMediaKindMismatchRejection() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let samplesDir = root.appending(path: "Lutty.app/Contents/Resources/Samples", directoryHint: .isDirectory)
        let sampleVideo = samplesDir.appending(path: "Extra/Lavender-Rec709.mp4").standardizedFileURL
        let bookmarkedVideo = root.appending(path: "Moved/Lavender-Bookmarked.mp4").standardizedFileURL
        let bookmarkedStill = root.appending(path: "Moved/Photo-Bookmarked.jpg").standardizedFileURL
        try Self.touch(sampleVideo)
        try Self.touch(bookmarkedVideo)
        try Self.touch(bookmarkedStill)

        let index = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDir)
        let staleSampleVideo = "/Applications/OldLutty.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"
        let missingUserVideo = "/Users/me/Clips/Vacation.mp4"
        let missingUserStill = "/Users/me/Photos/Sunset.jpg"

        // 1. Valid same-kind bookmark takes precedence over SampleIndex.
        let preferBookmark = MissingMediaResolver.resolveMissingPaths(
            [.init(path: staleSampleVideo, bookmarkResolvedURL: bookmarkedVideo, isUnmodified: false)],
            index: index,
            existingRecordPaths: []
        )
        #expect(preferBookmark[staleSampleVideo] == .relink(to: bookmarkedVideo))

        // 2. Media-kind mismatch on bookmark (still for video) is rejected and falls back to SampleIndex.
        let fallbackOnMismatch = MissingMediaResolver.resolveMissingPaths(
            [.init(path: staleSampleVideo, bookmarkResolvedURL: bookmarkedStill, isUnmodified: false)],
            index: index,
            existingRecordPaths: []
        )
        #expect(fallbackOnMismatch[staleSampleVideo] == .relink(to: sampleVideo))

        // 3. Media-kind mismatch on non-sample missing video/still rejects relink and stays .missing.
        let rejectedMismatches = MissingMediaResolver.resolveMissingPaths(
            [
                .init(path: missingUserVideo, bookmarkResolvedURL: bookmarkedStill, isUnmodified: false),
                .init(path: missingUserStill, bookmarkResolvedURL: bookmarkedVideo, isUnmodified: false),
            ],
            index: index,
            existingRecordPaths: []
        )
        #expect(rejectedMismatches[missingUserVideo] == .missing)
        #expect(rejectedMismatches[missingUserStill] == .missing)

        // 4. Matching still bookmark relinks cleanly.
        let matchingStill = MissingMediaResolver.resolveMissingPaths(
            [.init(path: missingUserStill, bookmarkResolvedURL: bookmarkedStill, isUnmodified: false)],
            index: index,
            existingRecordPaths: []
        )
        #expect(matchingStill[missingUserStill] == .relink(to: bookmarkedStill))
    }

    @Test func twoEditedStaleEntriesCollidingOnSameTargetRemainMissing() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let samplesDir = root.appending(path: "Lutty.app/Contents/Resources/Samples", directoryHint: .isDirectory)
        let activeRec709 = samplesDir.appending(path: "Extra/Lavender-Rec709.mp4").standardizedFileURL
        try Self.touch(activeRec709)

        let index = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDir)
        let editedA = "/Applications/Lutty-0.6.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"
        let editedB = "/Applications/Lutty-0.7.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"
        let unmodifiedC = "/Applications/Lutty-0.8.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"

        let resolutions = MissingMediaResolver.resolveMissingPaths(
            [
                .init(path: editedA, isUnmodified: false),
                .init(path: editedB, isUnmodified: false),
                .init(path: unmodifiedC, isUnmodified: true),
            ],
            index: index,
            existingRecordPaths: []
        )
        #expect(resolutions[editedA] == .missing)
        #expect(resolutions[editedB] == .missing)
        #expect(resolutions[unmodifiedC] == .prune(reason: .duplicateRelocatedSample))
    }

    @Test func isUnmodifiedSampleEditRejectsEveryModifiedField() throws {
        let videoPath = "/Samples/Extra/Lavender-Rec709.mp4"

        func check(
            _ edit: MissingMediaResolver.SavedEditState = .init(),
            moments: ClipMoments? = nil,
            mark: MediaMark? = nil,
            enhance: EnhanceRecord? = nil
        ) -> Bool {
            MissingMediaResolver.isUnmodifiedSampleEdit(
                path: videoPath,
                edit: edit,
                moments: moments,
                mark: mark,
                enhance: enhance
            )
        }

        // Baseline default edit is unmodified.
        #expect(check(
            .init(
                input: InputProfile.display.rawValue,
                strength: 1.0,
                crop: FrameCrop.original.rawValue,
                geometry: PictureGeometry(),
                auto: AutoMode.folderDefault.rawValue,
                picture: PictureAdjustments(),
                retouch: [],
                styleLayers: [],
                textOverlays: [],
                timeline: TimelineEdits(),
                shotGrades: ShotGrades(),
                moments: ClipMoments(),
                audio: AudioEdits(),
                rendering: LogRendering.standard.rawValue
            ),
            moments: ClipMoments(),
            mark: .unmarked,
            enhance: EnhanceRecord()
        ) == true)

        // strength
        #expect(check(.init(strength: 0.5)) == false)
        #expect(check(.init(strength: 1.01)) == false)

        // unknown input and non-default valid input
        #expect(check(.init(input: "unknown-input-profile")) == false)
        #expect(check(.init(input: InputProfile.slog3Cine.rawValue)) == false)

        // look & technical
        #expect(check(.init(look: StockLook.warm.rawValue)) == false)
        #expect(check(.init(technical: "/styles/tech.cube")) == false)

        // rendering
        #expect(check(.init(rendering: LogRendering.punchy.rawValue)) == false)

        // crop, rectangle, customCropRatio, cropVariants
        #expect(check(.init(crop: FrameCrop.square.rawValue)) == false)
        #expect(check(.init(rectangle: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))) == false)
        #expect(check(.init(customCropRatio: 1.5)) == false)
        #expect(check(.init(cropVariants: ["square": CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)])) == false)

        // geometry
        var tilted = PictureGeometry()
        tilted.straighten = 2.0
        #expect(check(.init(geometry: tilted)) == false)

        // auto & autoBias
        #expect(check(.init(auto: AutoMode.auto.rawValue)) == false)
        let bias = try AutoBias(offsets: [.exposure: 0.25])
        #expect(check(.init(autoBias: bias)) == false)

        // shotMatch
        #expect(check(.init(shotMatch: ShotMatchLayer())) == false)

        // picture
        var adjusted = PictureAdjustments()
        adjusted.exposure = 0.25
        #expect(check(.init(picture: adjusted)) == false)

        // retouch
        let spot = try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02, sourceOffset: CGPoint(x: 0.1, y: 0.0))
        #expect(check(.init(retouch: [spot])) == false)

        // styleLayers
        #expect(check(.init(styleLayers: [StyleLayerDecision(styleKey: StockLook.warm.rawValue)])) == false)

        // textOverlays
        #expect(check(.init(textOverlays: [TextOverlay(kind: .title)])) == false)

        // timeline
        var timeline = TimelineEdits()
        _ = timeline.split(at: 1.0, sourceDuration: 4.0)
        #expect(check(.init(timeline: timeline)) == false)

        // shotGrades
        var shotGrades = ShotGrades()
        shotGrades.setShotMatch(ShotMatchLayer(), for: UUID())
        #expect(check(.init(shotGrades: shotGrades)) == false)

        // audio
        var audio = AudioEdits()
        audio.muted = true
        #expect(check(.init(audio: audio)) == false)

        // moments (both legacy edit.moments and sidecar moments parameter)
        var clipMoments = ClipMoments()
        try clipMoments.upsert(try Moment(
            sourceTime: CMTime(seconds: 0.5, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 0.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 1.0, preferredTimescale: 600),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "Peak"
        ))
        #expect(check(.init(moments: clipMoments)) == false)
        #expect(check(.init(), moments: clipMoments) == false)

        // mark
        #expect(check(.init(), mark: .pick) == false)
        #expect(check(.init(), mark: .reject) == false)

        // enhance
        var enhance = EnhanceRecord()
        enhance.setDeclined([.audio], to: true)
        #expect(check(.init(), enhance: enhance) == false)
    }

    // MARK: Relinking a folder

    @Test func folderRelinkNeedsMoreThanTheName() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let plan = MissingMediaResolver.folderRelinkPlan(
            missing: [url("/old/Day 1/A.jpg"), url("/old/Day 2/A.jpg"), url("/old/B.jpg"), url("/old/C.mp4"), url("/old/D.jpg")],
            candidates: [url("/new/Day 1/a.jpg"), url("/new/Day 2/A.jpg"), url("/new/x/B.jpg"), url("/new/y/B.jpg"),
                         url("/new/C.mp4"), url("/new/D.txt")]
        )
        #expect(plan.matches == [
            .init(missing: url("/old/Day 1/A.jpg"), replacement: url("/new/Day 1/a.jpg")),
            .init(missing: url("/old/Day 2/A.jpg"), replacement: url("/new/Day 2/A.jpg")),
        ])
        #expect(plan.unclear == [
            .init(missing: url("/old/B.jpg"), candidates: [url("/new/x/B.jpg"), url("/new/y/B.jpg")]),
            .init(missing: url("/old/C.mp4"), candidates: [url("/new/C.mp4")]),
        ])
        #expect(plan.notFound == [url("/old/D.jpg")])
    }

    @Test func folderRelinkNeverGivesOneFileToTwo() {
        let first = URL(fileURLWithPath: "/one/Day/A.jpg"), second = URL(fileURLWithPath: "/two/Day/A.jpg")
        let found = URL(fileURLWithPath: "/new/Day/A.jpg")
        let plan = MissingMediaResolver.folderRelinkPlan(missing: [first, second], candidates: [found])
        #expect(plan.matches.isEmpty)
        #expect(plan.unclear == [.init(missing: first, candidates: [found]), .init(missing: second, candidates: [found])])

        // Nothing starts ticked, and ticking one unticks the other.
        var selection = MissingMediaResolver.FolderRelinkSelection(plan)
        let choices = selection.choices
        let listed = choices.map(\.match.missing), ticked = choices.filter { selection.isTicked($0) }
        #expect(listed == [first, second])
        #expect(ticked.isEmpty)
        selection.set(choices[0], ticked: true)
        selection.set(choices[1], ticked: true)
        #expect(!selection.isTicked(choices[0]))
        #expect(selection.isTicked(choices[1]))
        selection.set(choices[1], ticked: false)
        #expect(!selection.isTicked(choices[1]))
    }

    /// Cameras reuse names, so `Day 2/IMG_1.jpg` must not stand in for `Day 1/IMG_1.jpg`.
    @Test func folderRelinkLeavesTheSameNameInAnotherFolderUnclear() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let missing = url("/old/Day 1/IMG_1.jpg"), other = url("/new/Day 2/IMG_1.jpg")
        let plan = MissingMediaResolver.folderRelinkPlan(missing: [missing], candidates: [other])
        #expect(plan.matches.isEmpty)
        #expect(plan.unclear == [.init(missing: missing, candidates: [other])])
    }

    /// The recorded size and dates find a file its folder doesn't, and rule out one its folder would accept.
    @Test func folderRelinkChecksTheRecordedFingerprint() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, modified: TimeInterval) throws -> URL {
            let url = root.appending(path: path)
            try Self.touch(url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)],
                                                  ofItemAtPath: url.path)
            return url
        }
        let copy = try write("moved/IMG_1.jpg", modified: 1_000_000)
        let impostor = try write("moved/Day 1/IMG_2.jpg", modified: 2_000_000)
        // The originals are gone by the time the search runs. Only what was recorded about them is left.
        let original = try write("Day 1/IMG_1.jpg", modified: 1_000_000)
        let other = try write("Day 1/IMG_2.jpg", modified: 1_000_000)
        var recorded: [String: UnifyFileFingerprint] = [:]
        for file in [original, other] {
            recorded[file.standardizedFileURL.path] = try #require(UnifyFileFingerprint.resolved(file))
        }
        try FileManager.default.removeItem(at: root.appending(path: "Day 1"))

        let plan = try MissingMediaResolver.folderRelinkPlan(
            missing: [original, other], in: root.appending(path: "moved"),
            fingerprints: recorded
        )
        let match = try #require(plan.matches.first)
        #expect(plan.matches.count == 1)
        #expect(match.missing == original.standardizedFileURL)
        #expect(match.replacement.resolvingSymlinksInPath().path == copy.resolvingSymlinksInPath().path)
        let unclear = try #require(plan.unclear.first)
        #expect(plan.unclear.count == 1)
        #expect(unclear.missing == other.standardizedFileURL)
        let candidates = unclear.candidates.map { $0.resolvingSymlinksInPath().path }
        #expect(candidates == [impostor.resolvingSymlinksInPath().path])
    }
}
