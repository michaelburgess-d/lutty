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

        // Timed teaching annotations: automatic step numbering in time order, single-step remove+renumber+undo,
        // and source-removal cleanup.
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
        #expect(withSteps.annotationsOrderedByTime.map(\.id) == ["step-early", "step-mid", "step-late"])
        #expect(withSteps.annotation(forID: "step-early")?.stepNumber == 1)
        #expect(withSteps.annotation(forID: "step-mid")?.stepNumber == 2)
        #expect(withSteps.annotation(forID: "step-late")?.stepNumber == 3)

        // Removing step 1 renumbers the remaining steps in the same mutation and undoes in one Undo step.
        final class AnnotationProjectBox: @unchecked Sendable {
            var project: CompositeProject
            init(_ project: CompositeProject) { self.project = project }
        }
        let box = AnnotationProjectBox(withSteps)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let beforeDelete = box.project
        undoManager.beginUndoGrouping()
        undoManager.setActionName("Delete Step")
        undoManager.registerUndo(withTarget: box) { target in
            target.project = beforeDelete
        }
        undoManager.endUndoGrouping()
        box.project = box.project.removingAnnotation(id: "step-early")
        try box.project.validate()
        #expect(box.project.annotations.count == 2)
        #expect(box.project.annotation(forID: "step-mid")?.stepNumber == 1)
        #expect(box.project.annotation(forID: "step-late")?.stepNumber == 2)

        undoManager.undo()
        #expect(box.project == withSteps)
        #expect(box.project.annotation(forID: "step-early")?.stepNumber == 1)
        #expect(box.project.annotation(forID: "step-mid")?.stepNumber == 2)
        #expect(box.project.annotation(forID: "step-late")?.stepNumber == 3)

        // Moving step-late earlier renumbers all three in time order.
        let movedEarlier = withSteps.updatingAnnotation(id: "step-late") { item in
            item.startSeconds = 0.5
            item.endSeconds = 2.5
        }
        #expect(movedEarlier.annotation(forID: "step-late")?.stepNumber == 1)
        #expect(movedEarlier.annotation(forID: "step-early")?.stepNumber == 2)
        #expect(movedEarlier.annotation(forID: "step-mid")?.stepNumber == 3)

        // Removing a source removes annotations anchored to it and renumbers remaining canvas steps.
        let withoutScr = withSteps.removingSource(id: "scr")
        try withoutScr.validate()
        #expect(withoutScr.annotations.map(\.id) == ["step-mid"])
        #expect(withoutScr.annotation(forID: "step-mid")?.stepNumber == 1)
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
