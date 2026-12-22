import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositePlannerTests {
    @Test func planIsDeterministicAndResolvesAspectVariantsAndFocusRegion() throws {
        var project = CompositeProject(
            id: "plan-1",
            name: "Aspect & Region",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 0.5, durationSeconds: 5.0),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 6.0),
                CompositeSource(id: "bg", path: "/bg.png", role: .background, isStillImage: true),
            ],
            scenes: [
                CompositeScene(
                    id: "s1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: "scr",
                    focusRegion: CompositeRect(x: 0.25, y: 0.10, width: 0.50, height: 0.40)
                ),
            ]
        )

        // Determinism
        let planA = try CompositePlanner.plan(project)
        let planB = try CompositePlanner.plan(project)
        #expect(planA == planB)
        #expect(planA.scenes.count == 1)
        #expect(abs(planA.duration.seconds - 6.0) < 1e-6)

        // Verify 16:9 landscape layout
        let landscapeFocus = try #require(planA.scenes[0].slot(for: .focus))
        let landscapeCam = try #require(planA.scenes[0].slot(for: .camera))
        #expect(landscapeFocus.sourceID == "scr")
        #expect(landscapeCam.sourceID == "cam")
        #expect(landscapeCam.frameTopLeft.width == landscapeCam.frameTopLeft.height) // circle stays square
        // Bottom-left Y equals canvasHeight - topLeft.maxY
        #expect(abs(landscapeFocus.frameBottomLeft.minY - (1080.0 - landscapeFocus.frameTopLeft.maxY)) < 1e-6)

        // Verify focusRegion source crop rect in both top-left and bottom-left origins
        let sourceExtent = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let cropTL = landscapeFocus.sourceCropRect(for: sourceExtent, origin: .topLeft)
        #expect(cropTL == CGRect(x: 250, y: 50, width: 500, height: 200))
        let cropBL = landscapeFocus.sourceCropRect(for: sourceExtent, origin: .bottomLeft)
        #expect(cropBL == CGRect(x: 250, y: 250, width: 500, height: 200))

        // Verify 9:16 portrait aspect variant picks portrait camera placement (top-centered vs top-left)
        project.output.width = 1080
        project.output.height = 1920
        let portraitPlan = try CompositePlanner.plan(project)
        let portraitCam = try #require(portraitPlan.scenes[0].slot(for: .camera))
        #expect(portraitCam.frameTopLeft.width == portraitCam.frameTopLeft.height)
        #expect(abs(portraitCam.frameTopLeft.midX - 540.0) <= 2.0)

        // Verify 1:1 square canvas still keeps circular camera square
        project.output.width = 1080
        project.output.height = 1080
        let squarePlan = try CompositePlanner.plan(project)
        let squareCam = try #require(squarePlan.scenes[0].slot(for: .camera))
        #expect(squareCam.frameTopLeft.width == squareCam.frameTopLeft.height)
    }

    @Test func frameStateHonorsOffsetsEndPolicyTimelineTimeMapAndCrossfades() throws {
        // Build a per-source TimelineTimeMap for camera: 2x speed over source [1, 3) -> edited [0, 1)
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let camMap = TimelineTimeMap(
            segments: [
                TimelineSegment(
                    kind: .clip,
                    rationalRate: doubleRate,
                    startTime: .zero,
                    endTime: CMTime(value: 1, timescale: 1),
                    sourceStartTime: CMTime(value: 1, timescale: 1),
                    sourceEndTime: CMTime(value: 3, timescale: 1)
                ),
            ],
            sourceDuration: CMTime(value: 4, timescale: 1)
        )

        var project = CompositeProject(
            id: "plan-2",
            name: "Timing & Crossfade",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 1.0, durationSeconds: 4.0),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 4.0),
                CompositeSource(id: "bg", path: "/bg.png", role: .background, isStillImage: true),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0.0, layoutID: "presenter", focusSourceID: "scr", transitionIn: .cut),
                CompositeScene(id: "s2", startSeconds: 2.0, layoutID: "side-by-side", focusSourceID: "scr", transitionIn: .crossfade(durationSeconds: 0.5)),
            ],
            output: CompositeOutputSettings(endPolicy: .showBackground)
        )

        let edits: [String: CompositeSourceEditOverrides] = [
            "cam": CompositeSourceEditOverrides(timeMap: camMap),
        ]
        let planShowBG = try CompositePlanner.plan(project, sourceEdits: edits)

        // At t = 0.5: camera hasn't started (offset 1.0), screen at 0.5, background still active
        let atHalf = try #require(planShowBG.frameState(at: CMTime(value: 1, timescale: 2)))
        #expect(atHalf.scene.sceneID == "s1")
        #expect(atHalf.slotSamples[.camera] == nil)
        #expect(atHalf.slotSamples[.focus]?.sampleTime.sourceTime == CMTime(value: 1, timescale: 2))
        #expect(atHalf.slotSamples[.background]?.sourceID == "bg")
        #expect(atHalf.outgoingScene == nil)

        // At t = 1.5: camera local time 0.5 at 2x speed from source 1.0 -> sourceTime 2.0
        let atOneHalf = try #require(planShowBG.frameState(at: CMTime(value: 3, timescale: 2)))
        let camSample = try #require(atOneHalf.slotSamples[.camera])
        #expect(camSample.sampleTime.sourceTime == CMTime(value: 2, timescale: 1))
        #expect(camSample.sampleTime.instantaneousRate == 2.0)

        // At t = 2.25 (halfway through 0.5s crossfade starting at 2.0):
        // incoming scene is s2, outgoing scene is s1, transitionProgress == 0.5.
        // Also camera edited duration ended at master 1.0 + 1.0 = 2.0 -> omitted under .showBackground.
        let atCrossfade = try #require(planShowBG.frameState(at: CMTime(value: 9, timescale: 4)))
        #expect(atCrossfade.scene.sceneID == "s2")
        #expect(atCrossfade.outgoingScene?.sceneID == "s1")
        #expect(abs(atCrossfade.transitionProgress - 0.5) < 1e-6)
        #expect(atCrossfade.slotSamples[.camera] == nil)

        // Switch endPolicy to .holdLastFrame -> camera stays active past t = 2.0 held at source 3.0
        project.output.endPolicy = .holdLastFrame
        let planHold = try CompositePlanner.plan(project, sourceEdits: edits)
        let atThree = try #require(planHold.frameState(at: CMTime(value: 3, timescale: 1)))
        let heldCam = try #require(atThree.slotSamples[.camera])
        #expect(heldCam.sampleTime.isHeld == true)
        #expect(heldCam.sampleTime.sourceTime == CMTime(value: 3, timescale: 1))
        #expect(atThree.outgoingScene == nil)
        #expect(atThree.transitionProgress == 1.0)
    }

    @Test func audioPlanningSuppressesDuplicatesDefaultsSecondaryOffAndDucksMusic() throws {
        var project = CompositeProject(
            id: "plan-audio",
            name: "Audio Rules",
            sources: [
                CompositeSource(id: "voice", path: "/voice.wav", role: .voice, offsetSeconds: 2.0, durationSeconds: 4.0, hasAudio: true),
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 0.0, durationSeconds: 8.0, hasAudio: true, audioDuplicateOfSourceID: "voice", audioMuted: true),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 8.0, hasAudio: true),
                CompositeSource(id: "music", path: "/music.wav", role: .music, offsetSeconds: 0.0, durationSeconds: 8.0, hasAudio: true, audioGain: 0.6),
            ],
            scenes: [CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr")],
            audio: CompositeAudioSettings(
                primaryVoiceSourceID: "voice",
                musicDuckDB: -12.0,
                fadeInSeconds: 0.2,
                fadeOutSeconds: 0.3,
                ceilingDB: -1.0
            )
        )

        let plan = try CompositePlanner.plan(project)

        // Active voices: voice + music only (camera suppressed as duplicate; screen audio off by default)
        let voiceIDs = Set(plan.audioVoices.map(\.sourceID))
        #expect(voiceIDs == ["voice", "music"])

        let primary = try #require(plan.audioVoices.first { $0.sourceID == "voice" })
        #expect(primary.isPrimaryVoice == true)
        #expect(primary.isDucked == false)
        #expect(primary.fadeInDuration == 0.2)
        #expect(primary.fadeOutDuration == 0.3)

        let music = try #require(plan.audioVoices.first { $0.sourceID == "music" })
        #expect(music.isDucked == true)
        #expect(abs(music.baseGain - 0.6) < 1e-9)
        // Before voice (t = 0.5): unity (1.0)
        #expect(abs(music.gainEnvelope.gain(at: 0.5) - 1.0) < 1e-6)
        // During voice [2.0, 6.0] (t = 4.0): ducked by -12 dB (~0.2512)
        let expectedDuck = pow(10.0, -12.0 / 20.0)
        #expect(abs(music.gainEnvelope.gain(at: 4.0) - expectedDuck) < 1e-6)
        // After voice recovery (t = 7.0): back to unity (1.0)
        #expect(abs(music.gainEnvelope.gain(at: 7.0) - 1.0) < 1e-6)

        // Explicitly enabling screen audio level brings screen into the mix
        project.audio.sourceLevels["scr"] = 0.5
        let planWithScreen = try CompositePlanner.plan(project)
        #expect(Set(planWithScreen.audioVoices.map(\.sourceID)) == ["voice", "scr", "music"])
    }

    @Test func sourceEditOverridesCaptureLogSceneRenderingAndPresetCrop() {
        var neutral = Grade()
        #expect(CompositeSourceEditOverrides.from(grade: neutral).isEmpty)
        #expect(CompositeSourceEditOverrides.from(grade: neutral).effectiveVisualGrade() == nil)

        // S-Log3 (`rendersScene == true`) must yield a non-nil visual grade even with no creative LUT/picture tweaks.
        var slog3 = Grade()
        slog3.input = .slog3Cine
        #expect(slog3.rendersScene)
        let slogOverrides = CompositeSourceEditOverrides.from(grade: slog3)
        #expect(!slogOverrides.isEmpty)
        #expect(slogOverrides.inputProfile == .slog3Cine)
        let slogVisual = slogOverrides.effectiveVisualGrade()
        #expect(slogVisual != nil)
        #expect(slogVisual?.input == .slog3Cine)

        // Preset aspect crop (`.crop != .original`, with `cropRectangle == nil`) must yield a non-nil visual grade.
        var presetCrop = Grade()
        presetCrop.crop = .square
        let cropOverrides = CompositeSourceEditOverrides.from(grade: presetCrop)
        #expect(!cropOverrides.isEmpty)
        let cropVisual = cropOverrides.effectiveVisualGrade()
        #expect(cropVisual != nil)
        #expect(cropVisual?.crop == .square)

        // Neutral display grade with no edits stays empty.
        neutral.autoMode = .off
        #expect(CompositeSourceEditOverrides.from(grade: neutral).effectiveVisualGrade() == nil)
    }
}
