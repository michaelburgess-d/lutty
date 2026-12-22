import CoreGraphics
import CoreMedia
import Foundation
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

    @Test func relocatedBundleSamplesAutoRebindAndPreserveState() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let samplesDir = root.appending(path: "NewLutty.app/Contents/Resources/Samples", directoryHint: .isDirectory)
        let activeRec709 = samplesDir.appending(path: "Extra/Lavender-Rec709.mp4").standardizedFileURL
        let activeSLog3 = samplesDir.appending(path: "Extra/Lavender-SLog3-Cine-Derived.mp4").standardizedFileURL
        try Self.touch(activeRec709)
        try Self.touch(activeSLog3)

        let index = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDir)
        let staleRec709 = "/Applications/OldLutty.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"
        let staleSLog3 = "/Applications/OldLutty.app/Contents/Resources/Samples/Extra/Lavender-SLog3-Cine-Derived.mp4"

        #expect(MissingMediaResolver.sampleSubpath(from: staleRec709) == "Extra/Lavender-Rec709.mp4")
        #expect(MissingMediaResolver.sampleSubpath(from: staleSLog3) == "Extra/Lavender-SLog3-Cine-Derived.mp4")
        #expect(MissingMediaResolver.resolveRelocatedSample(missingPath: staleRec709, in: index) == activeRec709)
        #expect(MissingMediaResolver.resolveRelocatedSample(missingPath: staleSLog3, in: index) == activeSLog3)

        var edits: [String: MissingMediaResolver.SavedEditState] = [
            staleRec709: .init(look: StockLook.warm.rawValue),
            staleSLog3: .init(input: InputProfile.slog3Cine.rawValue, look: StockLook.cool.rawValue),
        ]
        var clipMoments = ClipMoments()
        let moment = try Moment(
            sourceTime: CMTime(seconds: 0.5, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 0.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 1.0, preferredTimescale: 600),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "Peak"
        )
        try clipMoments.upsert(moment)
        var moments: [String: ClipMoments] = [
            staleRec709: clipMoments,
        ]

        let entries = [staleRec709, staleSLog3].map { path in
            MissingMediaResolver.MissingEntry(
                path: path,
                bookmarkResolvedURL: nil,
                isUnmodified: MissingMediaResolver.isUnmodifiedSampleEdit(
                    path: path,
                    edit: edits[path],
                    moments: moments[path]
                )
            )
        }

        let resolutions = MissingMediaResolver.resolveMissingPaths(entries, index: index, existingRecordPaths: [])
        #expect(resolutions[staleRec709] == MissingMediaResolver.Resolution.relink(to: activeRec709))
        #expect(resolutions[staleSLog3] == MissingMediaResolver.Resolution.relink(to: activeSLog3))

        var missing: [String] = []
        for path in [staleRec709, staleSLog3] {
            switch resolutions[path] ?? .missing {
            case .relink(let target):
                if let edit = edits.removeValue(forKey: path) { edits[target.path] = edit }
                if let savedMoments = moments.removeValue(forKey: path) { moments[target.path] = savedMoments }
            case .prune:
                edits.removeValue(forKey: path)
                moments.removeValue(forKey: path)
            case .missing:
                missing.append(path)
            }
        }

        #expect(missing.isEmpty)
        #expect(edits[activeRec709.path]?.look == StockLook.warm.rawValue)
        #expect(edits[activeSLog3.path]?.look == StockLook.cool.rawValue)
        #expect(moments[activeRec709.path]?.moments.count == 1)
    }

    @Test func relocatedDuplicateSamplePrunesWhenUnmodified() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let samplesDir = root.appending(path: "Lutty.app/Contents/Resources/Samples", directoryHint: .isDirectory)
        let activeRec709 = samplesDir.appending(path: "Extra/Lavender-Rec709.mp4").standardizedFileURL
        try Self.touch(activeRec709)

        let index = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDir)
        let staleUnmodified = "/Applications/Lutty-0.7.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"
        let staleEdited = "/Applications/Lutty-0.6.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4"

        // Case 1: Active destination already has a record in the library.
        let whenExisting = MissingMediaResolver.resolveMissingPaths(
            [
                .init(path: staleUnmodified, isUnmodified: true),
                .init(path: staleEdited, isUnmodified: false),
            ],
            index: index,
            existingRecordPaths: [activeRec709.path]
        )
        #expect(whenExisting[staleUnmodified] == MissingMediaResolver.Resolution.prune(reason: .duplicateRelocatedSample))
        #expect(whenExisting[staleEdited] == MissingMediaResolver.Resolution.missing)

        // Case 2: Destination is unclaimed, and both an unmodified and an edited stale bundle entry point to it.
        let whenUnclaimed = MissingMediaResolver.resolveMissingPaths(
            [
                .init(path: staleUnmodified, isUnmodified: true),
                .init(path: staleEdited, isUnmodified: false),
            ],
            index: index,
            existingRecordPaths: []
        )
        #expect(whenUnclaimed[staleUnmodified] == MissingMediaResolver.Resolution.prune(reason: .duplicateRelocatedSample))
        #expect(whenUnclaimed[staleEdited] == MissingMediaResolver.Resolution.relink(to: activeRec709))
    }

    @Test func unbundledSonyA7IVPrunesWhenUnmodifiedAndPreservesUserEdits() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let samplesDir = root.appending(path: "Lutty.app/Contents/Resources/Samples", directoryHint: .isDirectory)
        try Self.touch(samplesDir.appending(path: "Extra/Sony-RX100V-Flower.ARW"))
        try Self.touch(samplesDir.appending(path: "Media/SLog3-Cine-MovingChart.mp4"))

        let index = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDir)
        let devRawRepo = "/Users/dev/lutty/Samples/Media/Sony-a7IV.ARW"
        let devRawBundle = "/Applications/Lutty-Dev.app/Contents/Resources/Samples/Media/Sony-a7IV.ARW"
        let userMissing = "/Users/me/Vacation/Beach-Clip.mp4"

        #expect(MissingMediaResolver.isUnbundledDevSample(missingPath: devRawRepo, in: index))
        #expect(MissingMediaResolver.isUnbundledDevSample(missingPath: devRawBundle, in: index))
        #expect(!MissingMediaResolver.isUnbundledDevSample(missingPath: userMissing, in: index))

        // Default RAW cameraRaw and display inputs with no user adjustments count as unmodified.
        let untouchedCameraRaw = MissingMediaResolver.isUnmodifiedSampleEdit(
            path: devRawRepo,
            edit: .init(input: InputProfile.cameraRaw.rawValue, auto: AutoMode.folderDefault.rawValue)
        )
        #expect(untouchedCameraRaw)
        let untouchedDisplay = MissingMediaResolver.isUnmodifiedSampleEdit(
            path: devRawBundle,
            edit: .init(input: InputProfile.display.rawValue, auto: AutoMode.off.rawValue)
        )
        #expect(untouchedDisplay)

        // Any actual edit, mark, moment, or enhance preference keeps the record as modified.
        let editedWarm = MissingMediaResolver.isUnmodifiedSampleEdit(
            path: devRawRepo,
            edit: .init(input: InputProfile.cameraRaw.rawValue, look: StockLook.warm.rawValue)
        )
        #expect(editedWarm == false)
        let markedPick = MissingMediaResolver.isUnmodifiedSampleEdit(
            path: devRawRepo,
            edit: .init(input: InputProfile.cameraRaw.rawValue),
            mark: .pick
        )
        #expect(markedPick == false)

        let resolutions = MissingMediaResolver.resolveMissingPaths(
            [
                .init(path: devRawRepo, isUnmodified: true),
                .init(path: devRawBundle, isUnmodified: false),
                .init(path: userMissing, isUnmodified: true),
            ],
            index: index,
            existingRecordPaths: []
        )
        #expect(resolutions[devRawRepo] == MissingMediaResolver.Resolution.prune(reason: .unbundledDevSample))
        #expect(resolutions[devRawBundle] == MissingMediaResolver.Resolution.missing)
        #expect(resolutions[userMissing] == MissingMediaResolver.Resolution.missing)

        // When Sony-a7IV.ARW IS present in Samples/Media (e.g. dev checkout after fetch-samples.sh), it relinks.
        let activeSonyA7 = samplesDir.appending(path: "Media/Sony-a7IV.ARW").standardizedFileURL
        try Self.touch(activeSonyA7)
        let devIndex = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDir)
        #expect(!MissingMediaResolver.isUnbundledDevSample(missingPath: devRawRepo, in: devIndex))
        let devResolutions = MissingMediaResolver.resolveMissingPaths(
            [.init(path: devRawRepo, isUnmodified: true)],
            index: devIndex,
            existingRecordPaths: []
        )
        #expect(devResolutions[devRawRepo] == MissingMediaResolver.Resolution.relink(to: activeSonyA7))
    }

    @Test func symlinkedSamplesAndAmbiguousBasenamesResolveSafely() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let realSamples = root.appending(path: "RealSamples", directoryHint: .isDirectory)
        let mediaShared = realSamples.appending(path: "Media/Shared.mp4").standardizedFileURL
        let extraShared = realSamples.appending(path: "Extra/Shared.mp4").standardizedFileURL
        let onlyMedia = realSamples.appending(path: "Media/OnlyMedia.mp4").standardizedFileURL
        let nestedExtra = realSamples.appending(path: "Extra/Nested/Still.jpg").standardizedFileURL
        for url in [mediaShared, extraShared, onlyMedia, nestedExtra] {
            try Self.touch(url)
        }

        // Case 1: Symlinked Samples root directory.
        let linkedSamples = root.appending(path: "LinkedSamples", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkedSamples, withDestinationURL: realSamples)

        let linkedIndex = MissingMediaResolver.SampleIndex(samplesDirectory: linkedSamples)
        #expect(!linkedIndex.isEmpty)
        #expect(linkedIndex.byRelativeSubpath["Media/Shared.mp4"] == mediaShared)
        #expect(linkedIndex.byRelativeSubpath["Extra/Shared.mp4"] == extraShared)
        #expect(linkedIndex.byRelativeSubpath["Media/OnlyMedia.mp4"] == onlyMedia)
        #expect(linkedIndex.byRelativeSubpath["Extra/Nested/Still.jpg"] == nestedExtra)

        // Exact subpaths disambiguate colliding basenames; basename fallback omits ambiguous filenames.
        #expect(linkedIndex.byFilename["Shared.mp4"] == nil)
        #expect(linkedIndex.byFilename["OnlyMedia.mp4"] == onlyMedia)
        #expect(linkedIndex.match(subpath: "Media/Shared.mp4") == mediaShared)
        #expect(linkedIndex.match(subpath: "Extra/Shared.mp4") == extraShared)
        #expect(linkedIndex.match(subpath: "Other/Shared.mp4") == nil)
        #expect(linkedIndex.match(subpath: "Extra/OnlyMedia.mp4") == onlyMedia)

        let staleMediaShared = "/Applications/OldLutty.app/Contents/Resources/Samples/Media/Shared.mp4"
        let staleExtraShared = "/Applications/OldLutty.app/Contents/Resources/Samples/Extra/Shared.mp4"
        #expect(MissingMediaResolver.resolveRelocatedSample(missingPath: staleMediaShared, in: linkedIndex) == mediaShared)
        #expect(MissingMediaResolver.resolveRelocatedSample(missingPath: staleExtraShared, in: linkedIndex) == extraShared)

        // Case 2: Symlinked Media subfolder inside a regular Samples directory.
        let splitSamples = root.appending(path: "SplitSamples", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: splitSamples, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: splitSamples.appending(path: "Media", directoryHint: .isDirectory),
            withDestinationURL: realSamples.appending(path: "Media", directoryHint: .isDirectory)
        )
        let splitIndex = MissingMediaResolver.SampleIndex(samplesDirectory: splitSamples)
        #expect(splitIndex.match(subpath: "Media/OnlyMedia.mp4") == onlyMedia)
        #expect(splitIndex.match(subpath: "Media/Shared.mp4") == mediaShared)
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

    @Test func folderRelinkSkipsFilesInTheProject() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let missing = [url("/old/Day 1/A.jpg"), url("/old/Day 1/B.jpg"), url("/old/C.jpg")]
        let plan = MissingMediaResolver.folderRelinkPlan(
            missing: missing, candidates: ["A", "B", "C"].map { url("/new/Day 1/\($0).jpg") },
            projectFiles: ["/new/Day 1/B.jpg", "/new/Day 1/C.jpg"]
        )
        #expect(plan.matches == [.init(missing: missing[0], replacement: url("/new/Day 1/A.jpg"))])
        #expect(plan.alreadyInProject == [.init(missing: missing[1], replacement: url("/new/Day 1/B.jpg"))])
        // Only its name matched, so nothing says that file is this one.
        #expect(plan.notFound == [missing[2]])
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

    @Test func folderRelinkSearchesSubfolders() throws {
        let root = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let moved = root.appending(path: "Trip/Day 1/IMG_1.jpg")
        try Self.touch(moved)
        // A folder can have a photo's name.
        try FileManager.default.createDirectory(at: root.appending(path: "IMG_2.jpg"), withIntermediateDirectories: true)
        let gone = ["/gone/Day 1/IMG_1.jpg", "/gone/Day 1/IMG_2.jpg"].map { URL(fileURLWithPath: $0) }

        let plan = try MissingMediaResolver.folderRelinkPlan(missing: gone, in: root)
        #expect(plan.matches.map(\.missing) == [gone[0]])
        #expect(plan.matches.first?.replacement.resolvingSymlinksInPath().path == moved.resolvingSymlinksInPath().path)
        #expect(plan.notFound == [gone[1]])
        #expect(throws: (any Error).self) { try MissingMediaResolver.folderRelinkPlan(missing: gone, in: moved) }
    }
}
