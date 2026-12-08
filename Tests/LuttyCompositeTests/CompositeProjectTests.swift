import CoreMedia
import Foundation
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
    @Test func jsonRoundTripAndAtomicSaveLoad() throws {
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
            ]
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
        let loaded = try CompositeProject.load(from: url)
        #expect(loaded == project)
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
    }

    @Test func validationRejectsInvalidProjects() throws {
        let base = CompositeProject(
            id: "p1",
            name: "Valid",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            ]
        )
        try base.validate()

        // Unsupported version
        var badVersion = base
        badVersion.version = 99
        #expect(throws: CompositeProjectError.unsupportedVersion(found: 99, supported: 1...1)) {
            try badVersion.validate()
        }

        // Duplicate source ID
        var dupSource = base
        dupSource.sources.append(CompositeSource(id: "cam", path: "/cam2.mov", role: .camera))
        #expect(throws: CompositeProjectError.self) { try dupSource.validate() }

        // Unknown layoutID
        var badLayout = base
        badLayout.scenes[0].layoutID = "nonexistent-layout"
        #expect(throws: CompositeProjectError.self) { try badLayout.validate() }

        // Unknown focusSourceID
        var badFocus = base
        badFocus.scenes[0].focusSourceID = "missing"
        #expect(throws: CompositeProjectError.self) { try badFocus.validate() }

        // Out-of-bounds focusRegion
        var badRegion = base
        badRegion.scenes[0].focusRegion = CompositeRect(x: 0.7, y: 0.1, width: 0.5, height: 0.4)
        #expect(throws: CompositeProjectError.self) { try badRegion.validate() }

        // Odd canvas dimensions
        var oddOutput = base
        oddOutput.output.width = 1921
        #expect(throws: CompositeProjectError.self) { try oddOutput.validate() }

        // HLG requires 10-bit codec
        var badHLG = base
        badHLG.output.dynamicRange = .hlg
        badHLG.output.codec = .h264
        #expect(throws: CompositeProjectError.self) { try badHLG.validate() }

        // PCM24 requires mov container
        var badPCM = base
        badPCM.output.audioCodec = .pcm24
        badPCM.output.container = .mp4
        #expect(throws: CompositeProjectError.self) { try badPCM.validate() }

        // Self-duplicate audio
        var selfDup = base
        selfDup.sources[0].audioDuplicateOfSourceID = "cam"
        #expect(throws: CompositeProjectError.self) { try selfDup.validate() }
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

        // insertingTitleCard (both non-shifting and shifting)
        let card = CompositeTitleCard(title: "Opening")
        let withOpeningCard = focusCycled.insertingTitleCard(card, at: 0, durationSeconds: 3.0, shiftTimeline: true)
        try withOpeningCard.validate()
        #expect(withOpeningCard.scene(at: 1.0)?.layoutID == "title-card")
        #expect(withOpeningCard.scene(at: 3.5)?.layoutID == "presenter")
        #expect(abs((withOpeningCard.source(forID: "cam")?.offsetSeconds ?? 0) - 3.2) < 1e-9)
        #expect(abs((withOpeningCard.marks.first?.timeSeconds ?? 0) - 8.0) < 1e-9)

        let withInlineCard = focusCycled.insertingTitleCard(card, at: 0, durationSeconds: 2.0, shiftTimeline: false)
        try withInlineCard.validate()
        #expect(withInlineCard.scene(at: 1.0)?.layoutID == "title-card")
        #expect(withInlineCard.scene(at: 2.5)?.layoutID == "presenter")
        #expect(abs((withInlineCard.source(forID: "cam")?.offsetSeconds ?? 0) - 0.2) < 1e-9)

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
    }

    @Test func insertingTitleCardHandlesExplicitSceneIDEmptyScenesAndMidTimelineShift() throws {
        let card = CompositeTitleCard(title: "Chapter Break")

        // 1. Caller passes explicit `sceneID: "scene-2"` matching what `nextSceneID()` would otherwise generate
        //    when splitting `scene-1`: must not create duplicate scene IDs (both shifting and non-shifting).
        let singleSceneProject = CompositeProject(
            id: "edge-1",
            name: "Duplicate ID Guard",
            sources: [
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 20.0),
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 8.0, durationSeconds: 10.0),
            ],
            scenes: [
                CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            ]
        )

        let midNoShift = singleSceneProject.insertingTitleCard(
            card,
            at: 5.0,
            durationSeconds: 2.0,
            sceneID: "scene-2",
            shiftTimeline: false
        )
        try midNoShift.validate()
        #expect(Set(midNoShift.scenes.map(\.id)).count == midNoShift.scenes.count)
        #expect(midNoShift.scenes.contains(where: { $0.id == "scene-2" && $0.layoutID == "title-card" }))

        // 2. Mid-timeline shift (`t > 0`, `shiftTimeline == true`): shifts only sources with `offsetSeconds >= t - epsilon`,
        //    leaving earlier sources at `0.0` in sync for `[0, t)`. Also avoids colliding with explicit `sceneID`.
        let midShift = singleSceneProject.insertingTitleCard(
            card,
            at: 5.0,
            durationSeconds: 3.0,
            sceneID: "scene-2",
            shiftTimeline: true
        )
        try midShift.validate()
        #expect(Set(midShift.scenes.map(\.id)).count == midShift.scenes.count)
        #expect(abs((midShift.source(forID: "scr")?.offsetSeconds ?? -1) - 0.0) < 1e-9)
        #expect(abs((midShift.source(forID: "cam")?.offsetSeconds ?? -1) - 11.0) < 1e-9)

        // 3. Empty `scenes` with visual sources appends a resuming default scene at `cardEnd` so `[cardEnd, total)` isn't black.
        let emptyScenesProject = CompositeProject(
            id: "edge-2",
            name: "Empty Scenes Resume",
            sources: [
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 10.0),
            ],
            scenes: []
        )
        let withCardAndResume = emptyScenesProject.insertingTitleCard(
            card,
            at: 0.0,
            durationSeconds: 3.0,
            sceneID: "scene-1",
            shiftTimeline: true
        )
        try withCardAndResume.validate()
        #expect(withCardAndResume.scenes.count == 2)
        #expect(withCardAndResume.scenes[0].id == "scene-1")
        #expect(withCardAndResume.scenes[0].layoutID == "title-card")
        #expect(abs(withCardAndResume.scenes[1].startSeconds - 3.0) < 1e-9)
        #expect(withCardAndResume.scenes[1].layoutID == "presenter")
        #expect(withCardAndResume.scenes[1].focusSourceID == "scr")
        #expect(abs((withCardAndResume.source(forID: "scr")?.offsetSeconds ?? -1) - 3.0) < 1e-9)
    }

    @Test func cuttingBackToRedoMarkerDropsExpiredBoundedSceneInsteadOfExtendingIt() throws {
        // Bounded title-card scene covers [0, 3); redo marker is at t = 5.0 (past card end),
        // with no later scene starting before 6.0. `scene(at: 5.0)` returns the earlier scene,
        // whose remaining duration is <= 0; cut-back must skip it instead of setting `durationSeconds = nil`.
        let project = CompositeProject(
            id: "redo-bounded",
            name: "Bounded Redo",
            sources: [
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 15.0),
            ],
            scenes: [
                CompositeScene(
                    id: "card-1",
                    startSeconds: 0.0,
                    durationSeconds: 3.0,
                    layoutID: "title-card",
                    titleCard: CompositeTitleCard(title: "Intro")
                ),
                CompositeScene(
                    id: "main-1",
                    startSeconds: 6.0,
                    layoutID: "presenter",
                    focusSourceID: "scr"
                ),
            ],
            redoMarkers: [
                CompositeRedoMarker(id: "redo-1", timeSeconds: 5.0),
            ]
        )

        let cut = project.cuttingBackToRedoMarker("redo-1")
        try cut.validate()
        #expect(!cut.scenes.contains(where: { $0.id == "card-1" }))
        #expect(cut.scenes.count == 1)
        #expect(cut.scenes[0].id == "main-1")
        #expect(abs(cut.scenes[0].startSeconds - 1.0) < 1e-9)
    }

    @Test func saveRejectsExistingDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LuttyCompositeSaveDir-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let project = CompositeProject(name: "Dir Guard")
        #expect(throws: CompositeProjectError.self) {
            try project.save(to: dir)
        }
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue)
    }
}
