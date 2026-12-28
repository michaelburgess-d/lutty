import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

private func makeProjectTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeProjectTests {
    @Test func projectReopensUnchangedAndAFailedSaveKeepsTheOldOne() throws {
        let dir = try makeProjectTempDir("LuttyCompositeProject")
        defer { try? FileManager.default.removeItem(at: dir) }

        let customLayout = CompositeLayout(
            id: "custom-duo",
            name: "Custom Duo",
            number: 10,
            slots: [
                CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0),
                CompositeSlot(
                    id: "cam",
                    role: .camera,
                    frame: CompositeRect(x: 0.05, y: 0.1, width: 0.4, height: 0.8),
                    shape: .rounded(cornerFraction: 0.05),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1,
                    border: CompositeSlotBorder(widthFraction: 0.005, colorHex: "#FFFFFF"),
                    shadow: CompositeSlotShadow(opacity: 0.4, blurFraction: 0.02, offsetYFraction: 0.01),
                    isMirrored: true,
                    anchor: CompositeSlotAnchor(x: 0.5, y: 0.3)
                ),
            ],
            aspectVariants: [.portrait: [
                CompositeSlot(id: "cam", role: .camera, frame: CompositeRect(x: 0.1, y: 0.05, width: 0.8, height: 0.4), zOrder: 1),
            ]]
        )

        let card = CompositeTitleCard(
            title: "Launch Keynote — {date}",
            subtitle: "Multi-Source Composite",
            speaker: "Alex",
            date: "{date:yyyy-MM-dd}",
            background: .gradient(topHex: "#101828", bottomHex: "#1D2939"),
            presetID: TextPreset.openingTitle.rawValue
        )

        let project = CompositeProject(
            id: "proj-1",
            name: "Demo Composite",
            sources: [
                CompositeSource(id: "cam", path: "camera.mov", role: .camera, label: "FaceTime", offsetSeconds: 0.25, durationSeconds: 10, hasAudio: true, audioDuplicateOfSourceID: "voice", audioMuted: true, inputProfile: .hlg),
                CompositeSource(id: "scr", path: "screen.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 10, pointerLogPath: "pointer.ndjson"),
                CompositeSource(id: "bg", path: "/abs/bg.png", role: .background, isStillImage: true),
                CompositeSource(id: "voice", path: "voice.wav", role: .voice, offsetSeconds: 0.1, durationSeconds: 10, hasAudio: true),
                CompositeSource(id: "music", path: "track.wav", role: .music, durationSeconds: 12, hasAudio: true, audioGain: 0.5),
            ],
            customLayouts: [customLayout],
            scenes: [
                CompositeScene(id: "s1", name: "Intro", startSeconds: 0, durationSeconds: 3, layoutID: "title-card", titleCard: card, transitionIn: .cut),
                CompositeScene(id: "s2", name: "Main", startSeconds: 3, layoutID: "presenter", focusSourceID: "scr", focusRegion: CompositeRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5), transitionIn: .crossfade(durationSeconds: 0.5)),
            ],
            audio: CompositeAudioSettings(
                primaryVoiceSourceID: "voice",
                sourceLevels: ["voice": 1.0, "music": 0.4],
                sourceMuted: ["cam": true],
                musicDuckDB: -14.0,
                fadeInSeconds: 0.25,
                fadeOutSeconds: 0.5,
                ceilingDB: -1.5
            ),
            output: CompositeOutputSettings(
                width: 1920,
                height: 1080,
                frameRate: .rate30,
                container: .mp4,
                codec: .h264,
                dynamicRange: .sdr,
                videoBitrate: 8_000_000,
                audioCodec: .aac,
                audioBitrate: 192_000,
                endPolicy: .holdLastFrame,
                halfScalePreview: true
            ),
            marks: [CompositeMark(id: "m1", timeSeconds: 4.5, label: "Key point")],
            redoMarkers: [CompositeRedoMarker(id: "r1", timeSeconds: 2.0)],
            sourceSessionDirectory: "/tmp/Take 1"
        )

        let url = dir.appendingPathComponent("project.json")
        try project.save(to: url)
        let savedJSONText = try String(contentsOf: url, encoding: .utf8)
        #expect(!savedJSONText.contains("\"annotations\""), "Unedited project JSON must omit empty annotations")
        let loaded = try CompositeProject.load(from: url)
        #expect(loaded == project)
        #expect(loaded.annotations.isEmpty)
        #expect(loaded.layout(forID: "custom-duo") == customLayout)
        #expect(loaded.layout(forID: "presenter")?.number == 1)
        #expect(loaded.scene(at: 1.5)?.id == "s1")
        #expect(loaded.scene(at: 5.0)?.id == "s2")

        // Relative and absolute URL resolution
        let camURL = try #require(loaded.source(forID: "cam")).resolvedURL(relativeTo: dir)
        #expect(camURL == dir.appendingPathComponent("camera.mov").standardizedFileURL)
        let bgURL = try #require(loaded.source(forID: "bg")).resolvedURL(relativeTo: dir)
        #expect(bgURL == URL(fileURLWithPath: "/abs/bg.png").standardizedFileURL)
        let ptrURL = try #require(loaded.source(forID: "scr")).resolvedPointerLogURL(relativeTo: dir)
        #expect(ptrURL == dir.appendingPathComponent("pointer.ndjson").standardizedFileURL)

        // A folder in the way is refused, and a save that can't finish leaves the earlier project whole.
        #expect(throws: CompositeProjectError.self) { try project.save(to: dir) }
        var renamed = project
        renamed.name = "Renamed"
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        #expect(throws: CompositeProjectError.self) { try renamed.save(to: url) }
        #expect(try CompositeProject.load(from: url) == project)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["project.json"])
    }

    @Test func pureMutationHelpersProduceValidDeterministicProjects() throws {
        let initial = CompositeProject(
            id: "mut-1",
            name: "Mutations",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 0.2, durationSeconds: 20, hasAudio: true),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 20),
            ],
            scenes: [
                CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            ],
            audio: CompositeAudioSettings(primaryVoiceSourceID: "cam"),
            marks: [
                CompositeMark(id: "mark-1", timeSeconds: 5.0, label: "Before redo"),
                CompositeMark(id: "mark-2", timeSeconds: 12.5, label: "Great take"),
            ],
            redoMarkers: [
                CompositeRedoMarker(id: "redo-1", timeSeconds: 8.0),
            ]
        )

        // addingSource & cyclingFocus
        let withSlides = initial.addingSource(
            CompositeSource(id: "slides", path: "/slides.mov", role: .content, durationSeconds: 20)
        )
        #expect(withSlides.sources.count == 3)

        let layoutCut = withSlides.switchingLayout(at: 4.0, layoutID: "side-by-side")
        #expect(layoutCut.scenes.count == 2)
        #expect(layoutCut.scene(at: 2.0)?.layoutID == "presenter")
        #expect(layoutCut.scene(at: 5.0)?.layoutID == "side-by-side")
        #expect(layoutCut.scene(at: 5.0)?.focusSourceID == "scr")

        let focusCycled = layoutCut.cyclingFocus(at: 6.0)
        #expect(focusCycled.scenes.count == 3)
        #expect(focusCycled.scene(at: 6.5)?.focusSourceID == "slides")
        #expect(focusCycled.scene(at: 6.5)?.secondarySourceID == "scr")
        try focusCycled.validate()

        // cuttingBackToRedoMarker shifts source offsets by -cutTime, re-anchors active scene at 0, drops earlier marks
        let cutBack = focusCycled.cuttingBackToRedoMarker("redo-1")
        try cutBack.validate()
        #expect(abs((cutBack.source(forID: "cam")?.offsetSeconds ?? 0) - (0.2 - 8.0)) < 1e-9)
        #expect(abs((cutBack.source(forID: "scr")?.offsetSeconds ?? 0) - (-8.0)) < 1e-9)
        #expect(cutBack.scenes.first?.startSeconds == 0)
        #expect(cutBack.scenes.first?.focusSourceID == "slides")
        #expect(cutBack.marks.count == 1)
        #expect(cutBack.marks[0].id == "mark-2")
        #expect(abs(cutBack.marks[0].timeSeconds - 4.5) < 1e-9)
        #expect(cutBack.redoMarkers.isEmpty)

        // A scene that had already ended at the marker is dropped, not stretched over what follows.
        let ended = CompositeProject(
            name: "Ended scene",
            sources: [CompositeSource(id: "scr", path: "/scr.mov", role: .screen, durationSeconds: 15)],
            scenes: [
                CompositeScene(id: "card", startSeconds: 0, durationSeconds: 3, layoutID: "title-card",
                               titleCard: CompositeTitleCard(title: "Intro")),
                CompositeScene(id: "main", startSeconds: 6, layoutID: "presenter", focusSourceID: "scr"),
            ],
            redoMarkers: [CompositeRedoMarker(id: "redo", timeSeconds: 5)]
        ).cuttingBackToRedoMarker("redo")
        try ended.validate()
        #expect(ended.scenes.map(\.id) == ["main"])
        #expect(abs(ended.scenes[0].startSeconds - 1) < 1e-9)

        // cameraClipMoments is deterministic and offsets into camera local time
        let momentsA = try initial.cameraClipMoments()
        let momentsB = try initial.cameraClipMoments()
        #expect(momentsA == momentsB)
        #expect(momentsA.moments.count == 2)
        #expect(abs(momentsA.moments[0].sourceTime.seconds - 4.8) < 1e-4)
        #expect(momentsA.moments[0].label == "Before redo")
        #expect(abs(momentsA.moments[1].sourceTime.seconds - 12.3) < 1e-4)

        // removingSource cleans up references so validate() still succeeds
        let removedSlides = focusCycled.removingSource(id: "slides")
        try removedSlides.validate()
        #expect(removedSlides.source(forID: "slides") == nil)
        #expect(removedSlides.scenes.allSatisfy { $0.focusSourceID != "slides" && $0.secondarySourceID != "slides" })

        // Timed teaching annotations: step numbers follow time order through every edit,
        // and a source's callouts go with it.
        let stepLate = CompositeAnnotation.makeDefault(
            id: "step-late",
            kind: .step,
            anchor: .source(sourceID: "scr"),
            startSeconds: 8.0,
            durationSeconds: 2.0,
            label: "Finish"
        )
        let stepEarly = CompositeAnnotation.makeDefault(
            id: "step-early",
            kind: .step,
            anchor: .source(sourceID: "scr"),
            startSeconds: 1.0,
            durationSeconds: 2.0,
            label: "Start"
        )
        let stepMid = CompositeAnnotation.makeDefault(
            id: "step-mid",
            kind: .step,
            anchor: .canvas,
            startSeconds: 4.0,
            durationSeconds: 2.0,
            label: "Middle"
        )
        let withSteps = initial
            .addingAnnotation(stepLate)
            .addingAnnotation(stepEarly)
            .addingAnnotation(stepMid)
        try withSteps.validate()
        func steps(_ project: CompositeProject, _ clock: MultiSourceTimelineClock? = nil) -> [String?] {
            project.placedAnnotations(clock: clock).map { placed in placed.stepNumber.map { "\($0) \(placed.id)" } }
        }
        #expect(steps(withSteps) == ["1 step-early", "2 step-mid", "3 step-late"])
        #expect(steps(withSteps.removingAnnotation(id: "step-early")) == ["1 step-mid", "2 step-late"])
        let movedEarlier = withSteps.updatingAnnotation(id: "step-late") { item in
            item.startSeconds = 0.5
            item.endSeconds = 2.5
        }
        #expect(steps(movedEarlier) == ["1 step-late", "2 step-early", "3 step-mid"])
        let withoutScr = withSteps.removingSource(id: "scr")
        try withoutScr.validate()
        #expect(steps(withoutScr) == ["1 step-mid"])

        // The recording's own edits move its callouts: 0...4 plays at double speed, 4...6 is cut, the rest follows.
        func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        let clock = MultiSourceTimelineClock(sources: [CompositionSourceTimeline(
            slotID: "scr",
            timeMap: TimelineTimeMap(segments: [
                TimelineSegment(kind: .clip, rationalRate: RationalRate(numerator: 2, denominator: 1),
                                startTime: .zero, endTime: at(2), sourceStartTime: .zero, sourceEndTime: at(4)),
                TimelineSegment(kind: .clip, startTime: at(2), endTime: at(6), sourceStartTime: at(6), sourceEndTime: at(10)),
            ], sourceDuration: at(20)),
            masterOffset: at(1)
        )])
        let withCut = withSteps.addingAnnotation(.makeDefault(
            id: "step-cut", kind: .step, anchor: .source(sourceID: "scr"), startSeconds: 4.5, durationSeconds: 1
        ))
        let placed = withCut.placedAnnotations(clock: clock)
        let early = try #require(placed.first { $0.id == "step-early" })
        #expect(abs(early.startSeconds - 1.5) < 1e-6 && abs(early.endSeconds - 2.5) < 1e-6)
        let late = try #require(placed.first { $0.id == "step-late" })
        #expect(abs(late.startSeconds - 5) < 1e-6 && abs(late.endSeconds - 7) < 1e-6)
        #expect(steps(withCut, clock).compactMap(\.self) == ["1 step-early", "2 step-mid", "3 step-late"])
        #expect(placed.first { $0.id == "step-cut" }?.isShown == false)
        // Dragging a bar goes back through the same map.
        #expect(abs(withCut.anchorSeconds(for: .source(sourceID: "scr"), atMasterSeconds: 1.5, clock: clock) - 1) < 1e-6)
        #expect(abs(withCut.anchorSeconds(for: .source(sourceID: "scr"), atMasterSeconds: 5, clock: clock) - 8) < 1e-6)

        // ExportChapter text format & pure chapter derivation from marks (Opening, unnamed numbering,
        // same-second named-over-unnamed, trim exclusion, old JSON without labels, and session rebuild).
        let formattedHours = ExportChapter.formattedList([
            ExportChapter(seconds: 0.9, title: "  Opening \n Line  "),
            ExportChapter(seconds: 65.8, title: "Part\tTwo"),
            ExportChapter(seconds: 3665.9, title: "Hour Mark"),
        ])
        #expect(formattedHours == "0:00 Opening Line\n1:05 Part Two\n1:01:05 Hour Mark")

        // No marks -> no exported chapters.
        var noMarksProject = initial
        noMarksProject.marks = []
        #expect(noMarksProject.exportChapters().isEmpty)

        // Marks with Opening prepended, same-second collision (named beats unnamed in both orders),
        // unnamed numbered name ("Chapter 3"), trimmed whitespace/newlines, and out-of-range exclusion after trim.
        var chapterProject = CompositeProject(
            id: "chap-1",
            name: "Lecture",
            sources: [
                CompositeSource(
                    id: "scr",
                    path: "/scr.mov",
                    role: .screen,
                    offsetSeconds: 0,
                    durationSeconds: 30,
                    trimStartSeconds: 5,
                    trimEndSeconds: 20
                ),
            ],
            scenes: [
                CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "screen", focusSourceID: "scr"),
            ],
            marks: [
                CompositeMark(id: "m-late", timeSeconds: 16.0, label: "Past trimmed end"),
                CompositeMark(id: "m-at-end", timeSeconds: 15.0, label: "Exact end"),
                CompositeMark(id: "m-unnamed-3", timeSeconds: 10.4, label: "   \n "),
                CompositeMark(id: "m-same-unnamed", timeSeconds: 5.1, label: nil),
                CompositeMark(id: "m-same-named", timeSeconds: 5.8, label: "  Core\nIdea  "),
                CompositeMark(id: "m-same-named-first", timeSeconds: 12.1, label: "Wrap Up"),
                CompositeMark(id: "m-same-unnamed-after", timeSeconds: 12.9, label: nil),
            ]
        )
        let chapterPlan = try CompositePlanner.plan(chapterProject)
        #expect(abs(chapterPlan.duration.seconds - 15.0) < 1e-6)
        let resolvedChapters = chapterProject.plannedChapters(for: chapterPlan)
        #expect(resolvedChapters.map(\.title) == ["Opening", "Core Idea", "Chapter 3", "Wrap Up"])
        #expect(resolvedChapters.map(\.markID) == [nil, "m-same-named", "m-unnamed-3", "m-same-named-first"])
        #expect(resolvedChapters.map(\.timestamp) == ["0:00", "0:05", "0:10", "0:12"])
        #expect(resolvedChapters.map(\.seconds) == [0.0, 5.8, 10.4, 12.1])
        #expect(resolvedChapters[0].isSyntheticOpening)
        #expect(resolvedChapters[2].isUnnamed)
        #expect(chapterPlan.exportChapters == chapterProject.exportChapters(for: chapterPlan))
        #expect(ExportChapter.formattedList(chapterPlan.exportChapters) == "0:00 Opening\n0:05 Core Idea\n0:10 Chapter 3\n0:12 Wrap Up")

        // A mark inside second 0 owns 0:00 (no synthetic Opening) and starts at 0.0.
        chapterProject = chapterProject.addingMark(CompositeMark(id: "m-zero", timeSeconds: 0.4, label: "Welcome"))
        let zeroChapters = chapterProject.plannedChapters()
        #expect(zeroChapters.map(\.title) == ["Welcome", "Core Idea", "Chapter 3", "Wrap Up"])
        #expect(zeroChapters[0].markID == "m-zero" && zeroChapters[0].seconds == 0.0 && !zeroChapters[0].isSyntheticOpening)

        // Tidy silence trim shifts marks and preserves their names; marks in trimmed-out lead drop.
        let tidySource = CompositeProject(
            id: "tidy-1",
            name: "Tidy Lecture",
            sources: [CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0, durationSeconds: 20)],
            scenes: [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "screen", focusSourceID: "scr")],
            marks: [
                CompositeMark(id: "m1", timeSeconds: 1.0, label: "Silence"),
                CompositeMark(id: "m2", timeSeconds: 6.5, label: "Topic A"),
            ]
        )
        let tidied = CompositeRegions.applyCleanupPreset(.tidy, to: tidySource, silenceTrim: (start: 2.0, end: 12.0))
        try tidied.validate()
        #expect(tidied.marks.map(\.id) == ["m2"])
        #expect(abs(tidied.marks[0].timeSeconds - 4.5) < 1e-6 && tidied.marks[0].label == "Topic A")
        #expect(tidied.exportChapters().map(\.title) == ["Opening", "Topic A"])

        // Building the session again keeps the person's marks where they were in the recording: renamed, added and
        // deleted ones, even after a trim and an opening card moved them.
        var session = tidySource
        session.sourceSessionDirectory = "/take"
        session.marks.append(CompositeMark(id: "m3", timeSeconds: 9))
        let edited = CompositeRegions.applyCleanupPreset(.tidy, to: session, silenceTrim: (start: 2.0, end: 12.0))
            .insertingTitleCard(CompositeTitleCard(title: "Hello"), at: 0, durationSeconds: 3, sceneID: "card", shiftTimeline: true)
            .removingMark(id: "m2")
            .renamingMark(id: "m3", label: "Practice")
            .addingMark(CompositeMark(id: "m1", timeSeconds: 11, label: "Summary"))
        let rebuilt = session.preservingMarks(from: edited)
        #expect(rebuilt.marks.map(\.label) == ["Practice", "Summary"])
        #expect(rebuilt.marks.map(\.timeSeconds) == [9, 10])
        // A removed passage moved them too.
        let cut = try CompositePlanner.removing([4..<6], from: edited)
        #expect(cut.marks.map(\.timeSeconds) == [8, 9])
        #expect(session.preservingMarks(from: cut).marks.map(\.timeSeconds) == [9, 10])
        var otherTake = edited
        otherTake.sourceSessionDirectory = "/other"
        #expect(session.preservingMarks(from: otherTake) == session)
    }
    // MARK: Title cards

    private let talk = CompositeProject(
        id: "talk",
        name: "Talk",
        sources: [
            CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0, durationSeconds: 20),
            // Lined up by sound, so it starts a little before the screen.
            CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: -0.2, durationSeconds: 20),
            CompositeSource(id: "late", path: "/late.mov", role: .content, offsetSeconds: 8, durationSeconds: 10),
        ],
        scenes: [
            CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            CompositeScene(id: "later", startSeconds: 10, layoutID: "presenter", focusSourceID: "cam"),
        ],
        marks: [CompositeMark(id: "m", timeSeconds: 5)]
    )
    private let card = CompositeTitleCard(title: "Hello")

    private func starts(_ project: CompositeProject) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: project.scenes.map { ($0.id, $0.startSeconds) })
    }

    private func offset(_ project: CompositeProject, _ id: String) throws -> Double {
        try #require(project.source(forID: id)).offsetSeconds
    }

    @Test func titleCardsKeepEverythingElseInTime() throws {
        let opened = talk.insertingTitleCard(card, at: 0, durationSeconds: 3, sceneID: "card", shiftTimeline: true)
        try opened.validate()
        #expect(starts(opened) == ["card": 0, "scene-1": 3, "later": 13])
        #expect(opened.scene(at: 1)?.layoutID == "title-card" && opened.scene(at: 3.5)?.layoutID == "presenter")
        #expect(opened.marks.map(\.timeSeconds) == [8])

        let longer = opened.settingTitleCardSeconds(5, sceneID: "card")
        try longer.validate()
        #expect(longer.shownSeconds(ofScene: "card") == 5)
        #expect(starts(longer) == ["card": 0, "scene-1": 5, "later": 15])
        #expect(try offset(longer, "scr") == 5)
        #expect(abs(try offset(longer, "cam") - 4.8) < 1e-9)
        #expect(longer.marks.map(\.timeSeconds) == [10])
        // Going back gives the project it started from.
        let back = longer.settingTitleCardSeconds(3, sceneID: "card")
        #expect(starts(back) == starts(opened))
        #expect(try offset(back, "scr") == 3)

        // Lengths and scenes that can't be used change nothing; a card is never shorter than half a second.
        #expect(opened.settingTitleCardSeconds(5, sceneID: "scene-1") == opened)
        #expect(opened.settingTitleCardSeconds(5, sceneID: "missing") == opened)
        #expect(opened.settingTitleCardSeconds(.nan, sceneID: "card") == opened)
        #expect(opened.settingTitleCardSeconds(0, sceneID: "card").shownSeconds(ofScene: "card") == 0.5)

        // A project without scenes gets one after the card, so it doesn't go black.
        var bare = talk
        bare.scenes = []
        let resumed = bare.insertingTitleCard(card, at: 0, durationSeconds: 3, sceneID: "scene-1", shiftTimeline: true)
        try resumed.validate()
        #expect(resumed.scenes.map(\.layoutID) == ["title-card", "presenter"])
        #expect(resumed.scenes[1].startSeconds == 3 && resumed.scenes[1].focusSourceID == "scr")
        #expect(try offset(resumed, "scr") == 3)

        try checkCardInsideARecording()
    }

    private func checkCardInsideARecording() throws {
        // Over the recording, nothing else moves however long the card is.
        let covered = talk.insertingTitleCard(card, at: 10, durationSeconds: 2, sceneID: "card", shiftTimeline: false)
        let longer = covered.settingTitleCardSeconds(4, sceneID: "card")
        try longer.validate()
        #expect(longer.shownSeconds(ofScene: "card") == 4)
        #expect(starts(longer) == ["scene-1": 0, "card": 10, "later": 14])
        #expect(longer.sources == talk.sources && longer.marks == talk.marks)

        // It stops before the next scene instead of swallowing it. The name it asks for is one a split scene would take.
        let split = talk.insertingTitleCard(card, at: 5, durationSeconds: 2, sceneID: "scene-2", shiftTimeline: false)
        let longest = split.settingTitleCardSeconds(30, sceneID: "scene-2")
        try longest.validate()
        #expect(Set(longest.scenes.map(\.id)).count == 4 && longest.scenes.count == 4)
        #expect(longest.scenes.first { $0.id == "scene-2" }?.layoutID == "title-card")
        #expect(longest.shownSeconds(ofScene: "scene-2") == 4.5)
        #expect(starts(longest)["later"] == 10)

        // Pushed into the middle, it moves only what starts after it.
        let pushed = talk.insertingTitleCard(card, at: 5, durationSeconds: 3, sceneID: "scene-2", shiftTimeline: true)
        try pushed.validate()
        #expect(Set(pushed.scenes.map(\.id)).count == pushed.scenes.count)
        #expect(try offset(pushed, "scr") == 0 && offset(pushed, "cam") == -0.2 && offset(pushed, "late") == 11)
        #expect(starts(pushed)["later"] == 13)
    }
}
