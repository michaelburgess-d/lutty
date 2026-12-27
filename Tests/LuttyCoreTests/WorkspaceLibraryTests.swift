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

    @Test func unavailablePackKeepsTheRawUntilItCanRelink() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "previous/Samples/Media/Sony-a7IV.ARW").path
        let entry = MissingMediaResolver.MissingEntry(path: old, bookmarkResolvedURL: nil, isUnmodified: true)
        let missing = MissingMediaResolver.resolveMissingPaths([entry], index: .init(samplesDirectory: nil), existingRecordPaths: [])
        #expect(missing[old] == .missing)
        let app = root.appending(path: "Lutty.app")
        let digest = String(repeating: "a", count: 64)
        func mark(_ folder: URL, _ value: String) throws {
            let file = folder.appending(path: "Samples.sha256")
            try Self.touch(file)
            try Data(value.utf8).write(to: file)
        }
        try mark(app.appending(path: "Contents/Resources"), digest)
        let sibling = root.appending(path: "Lutty_Samples.bundle")
        try mark(sibling, String(repeating: "b", count: 64))
        try Self.touch(sibling.appending(path: "Samples/Media/Sony-a7IV.ARW"))
        #expect(SamplePack.directory(for: app, installationRoot: root) == nil)
        let installed = root.appending(path: digest)
        try mark(installed, digest)
        let pack = installed.appending(path: "Samples")
        let photo = pack.appending(path: "Media/Sony-a7IV.ARW")
        try Self.touch(photo)
        let active = try #require(SamplePack.directory(for: app, installationRoot: root))
        let restored = MissingMediaResolver.resolveMissingPaths(
            [entry], index: .init(samplesDirectory: active), existingRecordPaths: [])
        #expect(restored[old] == .relink(to: photo))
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

    /// A missing sample that nobody changed is removed from the project without asking.
    @Test func isUnmodifiedSampleEditRejectsEveryModifiedField() throws {
        typealias Edit = MissingMediaResolver.SavedEditState
        func isUnmodified(_ edit: Edit?, moments: ClipMoments? = nil, mark: MediaMark? = nil,
                          enhance: EnhanceRecord? = nil, notes: PostNotes? = nil) -> Bool {
            MissingMediaResolver.isUnmodifiedSampleEdit(path: "/Samples/Extra/Lavender-Rec709.mp4", edit: edit,
                                                        moments: moments, mark: mark, enhance: enhance, postNotes: notes)
        }
        // Fields that are present but hold their defaults count as unmodified, as does having no edit.
        #expect(isUnmodified(nil))
        #expect(isUnmodified(
            .init(geometry: PictureGeometry(), auto: AutoMode.off.rawValue, picture: PictureAdjustments(), retouch: [],
                  retouchOperations: [], styleLayers: [], textOverlays: [], timeline: TimelineEdits(), shotGrades: ShotGrades(),
                  audio: AudioEdits(), rendering: LogRendering.standard.rawValue,
                  stabilisation: StabilisationSettings(), clipMotion: ClipMotion(), videoFX: []),
            moments: ClipMoments(), mark: .unmarked, enhance: EnhanceRecord(), notes: PostNotes()))

        let frame = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        var tilted = PictureGeometry()
        tilted.straighten = 2
        var brighter = PictureAdjustments()
        brighter.exposure = 0.25
        var hazy = PictureAdjustments()
        hazy.depth = DepthAdjustments(haze: AtmosphericHazeSettings(amount: 0.35))
        var split = TimelineEdits()
        #expect(split.split(at: 1, sourceDuration: 4) != nil)
        var matchedShots = ShotGrades()
        matchedShots.setShotMatch(ShotMatchLayer(), for: UUID())
        var muted = AudioEdits()
        muted.muted = true
        var moments = ClipMoments()
        try moments.upsert(try Moment(
            sourceTime: CMTime(seconds: 0.5, preferredTimescale: 600), sourceStart: .zero,
            sourceEnd: CMTime(seconds: 1, preferredTimescale: 600), origin: .user, score: 1, reasons: [.manual],
            state: .kept, label: "Peak"))
        let spot = try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02, sourceOffset: CGPoint(x: 0.1, y: 0))
        let modified: [(name: String, edit: Edit)] = [
            ("strength", .init(strength: 0.5)),
            ("strength just over 1", .init(strength: 1.01)),
            ("an input this version doesn't know", .init(input: "unknown-input-profile")),
            ("another input", .init(input: InputProfile.slog3Cine.rawValue)),
            ("look", .init(look: StockLook.warm.rawValue)),
            ("technical look", .init(technical: "/styles/tech.cube")),
            ("rendering", .init(rendering: LogRendering.punchy.rawValue)),
            ("crop", .init(crop: FrameCrop.square.rawValue)),
            ("crop frame", .init(rectangle: frame)),
            ("crop ratio", .init(customCropRatio: 1.5)),
            ("crop variants", .init(cropVariants: ["square": frame])),
            ("geometry", .init(geometry: tilted)),
            ("Auto", .init(auto: AutoMode.auto.rawValue)),
            ("Auto bias", .init(autoBias: try AutoBias(offsets: [.exposure: 0.25]))),
            ("shot match", .init(shotMatch: ShotMatchLayer())),
            ("adjustments", .init(picture: brighter)),
            ("depth", .init(picture: hazy)),
            ("retouch spots", .init(retouch: [spot])),
            ("retouch strokes", .init(retouchOperations: [.spot(spot)])),
            ("style layers", .init(styleLayers: [StyleLayerDecision(styleKey: StockLook.warm.rawValue)])),
            ("text", .init(textOverlays: [TextOverlay(kind: .title)])),
            ("timeline", .init(timeline: split)),
            ("shot grades", .init(shotGrades: matchedShots)),
            ("audio", .init(audio: muted)),
            ("stabilisation", .init(stabilisation: StabilisationSettings(enabled: true))),
            ("motion", .init(clipMotion: ClipMotion(preset: .punchIn))),
            ("effects", .init(videoFX: [VideoFXSpan(kind: .zoomPulse)])),
            ("reel cover", .init(reelCover: ReelCover(timeSeconds: 2.5))),
            ("fields from a newer version", .init(hasUnknownFields: true)),
        ]
        for item in modified { #expect(!isUnmodified(item.edit), "\(item.name)") }

        var enhance = EnhanceRecord()
        enhance.setDeclined([.audio], to: true)
        #expect(!isUnmodified(nil, moments: moments))
        #expect(!isUnmodified(nil, mark: .pick))
        #expect(!isUnmodified(nil, mark: .reject))
        #expect(!isUnmodified(nil, enhance: enhance))
        #expect(!isUnmodified(nil, notes: PostNotes(altText: "Portrait")))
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

        // Cameras reuse names, so the same name in another folder isn't a match.
        let day1 = url("/old/Day 1/IMG_1.jpg"), day2 = url("/new/Day 2/IMG_1.jpg")
        let reused = MissingMediaResolver.folderRelinkPlan(missing: [day1], candidates: [day2])
        #expect(reused.matches.isEmpty)
        #expect(reused.unclear == [.init(missing: day1, candidates: [day2])])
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
