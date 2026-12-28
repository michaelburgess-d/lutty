import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite
@testable import LuttyProject
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutomationCompositeTests {
    /// The steps as a workflow that was saved and opened again.
    private static func saved(_ steps: [AutomationCompositeStep]) throws -> AutomationWorkflow {
        let workflow = AutomationWorkflow(name: "Composite", composite: steps)
        try workflow.validate()
        let opened = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONEncoder().encode(workflow))
        try opened.validate()
        #expect(opened.composite == steps)
        return opened
    }

    private static func sampleProject() -> CompositeProject {
        CompositeProject(
            id: "proj-1",
            name: "Demo Composite",
            sources: [
                CompositeSource(id: "camera", path: "/tmp/camera.mov", role: .camera, durationSeconds: 10, hasAudio: true),
                CompositeSource(id: "screen", path: "/tmp/screen.mov", role: .screen, durationSeconds: 10, hasAudio: false),
                CompositeSource(id: "voice", path: "/tmp/voice.wav", role: .voice, durationSeconds: 10, hasAudio: true),
            ],
            scenes: [
                CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "screen"),
            ],
            audio: CompositeAudioSettings(primaryVoiceSourceID: "voice")
        )
    }

    @Test func replayIsDeterministicAndSanitizesMissingSourceReferences() throws {
        let base = Self.sampleProject()

        // A cover must never silently move to another recording on replay.
        let cover = CompositeCover(sourceID: "camera", start: 2, end: 5, rect: .full)
        let covering = try Self.saved([AutomationCompositeStep(title: "Remove Regions", change: .covers([cover]))])
        #expect(try covering.applyingComposite(to: base).covers == [cover])
        #expect(throws: (any Error).self) {
            try covering.applyingComposite(to: base.removingSource(id: "camera"))
        }

        // A callout made on a recording this project doesn't have goes on its main picture.
        let main = try #require(base.defaultFocusSourceID(at: 0))
        let callout = CompositeAnnotation.makeDefault(
            id: "note", kind: .highlight, anchor: .source(sourceID: "elsewhere"), startSeconds: 1
        )
        let called = try AutomationCompositeStep(title: "Add Highlight", change: .annotations([callout])).applying(to: base)
        #expect(called.annotations.map(\.anchor) == [.source(sourceID: main)])

        // The improved draft replays exactly on the recordings it was measured in. Others keep their length and framing.
        let voice = try #require(base.source(forID: "voice"))
        let screen = try #require(base.source(forID: "screen"))
        var two = base
        two.sources.removeAll { $0.id == "camera" }
        let measured = CompositeDraftProposal(
            voices: [.init(recording: .init(voice), sound: 1.0...8.0)],
            framing: .init(recording: .init(screen), region: CompositeRect(x: 0.1, y: 0.1, width: 0.7, height: 0.7))
        )
        let improved = CompositeDraft.apply(measured, to: two)
        let made = try #require(measured.made(from: two, to: improved))
        #expect(made.kinds == [.speechCleanup, .trimLeadingSilence, .trimTrailingSilence, .frameSharedContent])
        let draft = try Self.saved([AutomationCompositeStep(title: "Improve Recording Draft", change: .improveDraft(made))])
        #expect(draft.version == 20)
        #expect(try draft.applyingComposite(to: two) == improved)
        var other = two
        for index in other.sources.indices { other.sources[index].path += ".other" }
        #expect(CompositeDraft.changes(in: try draft.applyingComposite(to: other)).map(\.kind) == [.speechCleanup])
        let off = try Self.saved([AutomationCompositeStep(title: "Turn Off", change: .turnOffDraft(made.kinds))])
        #expect(try off.applyingComposite(to: improved) == two)

        let output = CompositeOutputSettings(
            width: 1280,
            height: 720,
            frameRate: .rate24,
            container: .mp4,
            codec: .hevc,
            dynamicRange: .sdr,
            videoBitrate: 20_000_000,
            audioCodec: .aac,
            audioBitrate: 192_000,
            endPolicy: .showBackground,
            halfScalePreview: true
        )
        let audio = CompositeAudioSettings(
            primaryVoiceSourceID: "non-existent-mic",
            sourceLevels: ["voice": 1.1],
            sourceMuted: ["camera": true],
            musicDuckDB: -18.0,
            fadeInSeconds: 0.5,
            fadeOutSeconds: 1.0,
            ceilingDB: -1.5
        )
        let card = CompositeTitleCard(
            title: "Chapter 1",
            subtitle: "Overview",
            speaker: "Lutty",
            date: "2026-12-05",
            background: .blurredSource(sourceID: "missing-source")
        )
        func steps(shifting: Bool) -> [AutomationCompositeStep] {
            [
                AutomationCompositeStep(title: "Initial Layout", change: .layout(layoutID: "side-by-side", atSeconds: nil)),
                AutomationCompositeStep(title: "Cut to Screen", change: .layout(layoutID: "screen", atSeconds: 5.0)),
                AutomationCompositeStep(title: "Output 720p24", change: .output(output)),
                AutomationCompositeStep(title: "Audio Settings", change: .audio(audio)),
                AutomationCompositeStep(title: "Intro Card", change: .titleCard(card, atSeconds: 0.0, durationSeconds: 2.0,
                                                                               shiftTimeline: shifting)),
            ]
        }

        let workflow = try Self.saved(steps(shifting: false))
        let first = try workflow.applyingComposite(to: base)
        try first.validate()
        #expect(try workflow.applyingComposite(to: base) == first)
        #expect(first == (try base.applying(workflow.composite)))
        #expect(first.output == output)
        #expect(first.audio.primaryVoiceSourceID == nil) // sanitized missing source reference
        #expect(first.audio.musicDuckDB == -18.0)
        #expect(first.audio.fadeInSeconds == 0.5)
        #expect(first.audio.fadeOutSeconds == 1.0)
        #expect(first.scenes.first?.layoutID == "title-card")
        #expect(first.scenes.first?.durationSeconds == 2.0)
        #expect(first.scenes.first?.titleCard?.background == .solid(hex: "#111318"))
        #expect(first.scenes.contains(where: { $0.layoutID == "side-by-side" && abs($0.startSeconds - 2.0) < 1e-6 }))
        #expect(first.scenes.contains(where: { $0.layoutID == "screen" && abs($0.startSeconds - 5.0) < 1e-6 }))
        #expect(first.sources.allSatisfy { $0.offsetSeconds == 0 })

        // A card recorded as an opening card pushes the recordings along instead of covering them.
        let shifted = try Self.saved(steps(shifting: true)).applyingComposite(to: base)
        try shifted.validate()
        #expect(shifted.scenes.first?.layoutID == "title-card")
        #expect(shifted.sources.allSatisfy { abs($0.offsetSeconds - 2.0) < 1e-6 })

        // Editing the card's words and length afterwards replays too, in a project without the same recordings.
        var scenes = shifted.scenes
        scenes[0].titleCard?.title = "Chapter 2"
        scenes[1].cameraSourceID = "missing-source"
        scenes[1].layoutID = "missing-layout"
        let edits = try Self.saved(steps(shifting: true) + [
            AutomationCompositeStep(title: "Edit Title Card", change: .scenes(scenes, layouts: [])),
            AutomationCompositeStep(title: "Change Title Card Length", change: .titleCardLength(seconds: 4, atSeconds: 0)),
        ])
        // An older Lutty can't read these two, so the file has to say it needs a newer one.
        #expect(workflow.version == 12)
        #expect(edits.version == 20)
        for step in edits.composite.suffix(2) { #expect(try Self.saved([step]).version == 20) }
        let edited = try edits.applyingComposite(to: base)
        #expect(edited.scenes.first?.titleCard?.title == "Chapter 2")
        #expect(edited.scenes[1].cameraSourceID == nil)
        #expect(edited.scenes[1].layoutID == "presenter")
        #expect(edited.scenes.first?.durationSeconds == 4)
        #expect(edited.scenes[1].startSeconds == shifted.scenes[1].startSeconds + 2)
        #expect(edited.sources.allSatisfy { abs($0.offsetSeconds - 4.0) < 1e-6 })

        // Remove Passage encodes start/end, replays onto every recording deterministically, and fails instead of skipping.
        let removeStep = AutomationCompositeStep(
            title: "Remove Passage",
            change: .removePassage(startSeconds: 2.0, endSeconds: 5.0)
        )
        let cutWorkflow = try Self.saved([removeStep])
        #expect(cutWorkflow.version == 20)
        let cutProject = try cutWorkflow.applyingComposite(to: base)
        #expect(try cutWorkflow.applyingComposite(to: base) == cutProject)
        #expect(cutProject.sources.allSatisfy {
            $0.removedRanges == [CompositeRemovedRange(startSeconds: 2.0, endSeconds: 5.0)]
        })

        // Changing regions after a passage was removed keeps the cut, and the scenes in step with it.
        let recording = CompositeProject(
            name: "Class", sources: [CompositeSource(id: "class", path: "/class.mp4", role: .screen, durationSeconds: 20)],
            scenes: [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "screen", focusSourceID: "class")])
        let stretches = [("s1", 0.0, 10.0), ("s2", 10, 20)].map { id, start, end in
            CompositeRegionStretch(id: id, startSeconds: start, endSeconds: end, regions: [
                CompositeDetectedRegion(id: "r1", role: .screen, rect: .full, confidence: 0.95),
            ])
        }
        let regions = AutomationCompositeStep(title: "Use Regions", change: .applyRegions(
            recordingPath: "/class.mp4", stretches: stretches, hideIgnoredRegions: true))
        for order in [[removeStep, regions], [regions, removeStep]] {
            let replayed = try Self.saved(order).applyingComposite(to: recording)
            #expect(replayed.scenes.map(\.startSeconds) == [0, 7])
            #expect(replayed.sources.count == 2 && replayed.sources.allSatisfy {
                $0.removedRanges == [CompositeRemovedRange(startSeconds: 2.0, endSeconds: 5.0)]
            })
        }

        // A replay that can't be applied fails with the thrown message rather than skipping.
        let wholeTake = try Self.saved([
            AutomationCompositeStep(title: "Remove All", change: .removePassage(startSeconds: 0.0, endSeconds: 15.0)),
        ])
        do {
            _ = try wholeTake.applyingComposite(to: base)
            Issue.record("Expected removing the whole take to throw")
        } catch {
            #expect(error.localizedDescription == "That would remove the whole take, so nothing was cut.")
        }

        let pastEnd = try Self.saved([
            AutomationCompositeStep(title: "Remove After End", change: .removePassage(startSeconds: 15.0, endSeconds: 18.0)),
        ])
        do {
            _ = try pastEnd.applyingComposite(to: base)
            Issue.record("Expected removing outside all recordings to throw")
        } catch {
            #expect(error.localizedDescription == "Choose a part of the video to cut.")
        }

        // Invalid range is rejected at validation time.
        let badRange = AutomationWorkflow(name: "Bad Passage", composite: [
            AutomationCompositeStep(title: "Reversed", change: .removePassage(startSeconds: 5.0, endSeconds: 2.0)),
        ])
        #expect(throws: LuttyError.self) { try badRange.validate() }

        // A workflow recorded over an existing opening title card shifts a fresh recording instead of covering it,
        // while a card recorded over the recording (openingShiftSeconds == nil) stays overlaid.
        let recordedOpeningShift = AutomationCompositeStep.openingTitleCardOffset(in: shifted)
        #expect(abs(recordedOpeningShift - 2.0) < 1e-6)
        #expect(AutomationCompositeStep.openingTitleCardOffset(in: first) == 0)
        let overExistingOpening = try Self.saved([
            AutomationCompositeStep(
                title: "Edit Existing Opening Card",
                change: .scenes(scenes, layouts: [], openingShiftSeconds: recordedOpeningShift)
            ),
            AutomationCompositeStep(title: "Change Title Card Length", change: .titleCardLength(seconds: 4, atSeconds: 0)),
        ])
        // What is drawn on the canvas moves along with the recordings.
        let drawn = base.addingAnnotation(CompositeAnnotation(
            id: "note", kind: .highlight, anchor: .canvas, startSeconds: 1, endSeconds: 2,
            rect: CompositeRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)))
        let replayedOverDrawn = try overExistingOpening.applyingComposite(to: drawn)
        #expect(replayedOverDrawn.annotations.map(\.startSeconds) == [5] && replayedOverDrawn.annotations.map(\.endSeconds) == [6])
        let replayedOverFresh = try overExistingOpening.applyingComposite(to: base)
        #expect(replayedOverFresh.scenes.first?.titleCard?.title == "Chapter 2")
        #expect(replayedOverFresh.scenes.first?.durationSeconds == 4)
        #expect(replayedOverFresh.sources.allSatisfy { abs($0.offsetSeconds - 4.0) < 1e-6 })
        // Replaying onto a project that already has an opening title card adjusts by the difference, never double-shifting.
        let replayedOverShifted = try overExistingOpening.applyingComposite(to: shifted)
        #expect(replayedOverShifted.sources.allSatisfy { abs($0.offsetSeconds - 4.0) < 1e-6 })
    }

    @Test func layoutStudioStepsReplayOntoTheSceneTheyName() throws {
        let presenter = try #require(CompositeLayout.builtIn(id: "presenter"))
        let ring = try #require(RecordPartStyle.builtIn(id: "broadcast-accent-ring"))
        var studio = presenter
        studio.id = "studio-custom-1"
        studio.name = "Studio Custom"
        studio = studio.updatingSlot(id: "camera") { slot in
            slot.shape = .squircle(cornerFraction: 0.16)
            slot.zOrder = 25
            slot.opacity = 0.92
            slot.backdropStyle = .frostedGlass
            slot.visualBorder = VisualBorderSpec(
                assetID: RecordBuiltInBorders.broadcastAccentRingID,
                insetFraction: -0.04,
                scale: 1.05,
                opacity: 0.95,
                tintHex: "#38BDF8"
            )
            slot.isMirrored = true
        }
        studio = studio.updatingSlot(id: "focus") { slot in
            slot.shape = .ellipse
            slot.isLocked = true
        }
        studio = studio
            .addingCustomPart(CompositeOverlayPart(
                id: "badge",
                name: "Badge",
                content: .text(CompositeOverlayTextSpec(
                    text: "Live {date}",
                    fontName: "HelveticaNeue-Bold",
                    fontScale: 0.34,
                    textColorHex: "#FFFFFF",
                    alignment: .center,
                    backgroundHex: "#10141CE0"
                )),
                frame: CompositeRect(x: 0.05, y: 0.82, width: 0.30, height: 0.10),
                shape: .rectangle,
                zOrder: 30
            ))
            .addingCustomPart(CompositeOverlayPart(
                id: "corner-bug",
                name: "Corner Bug",
                content: .image(path: "/tmp/logo.png", fit: .fit),
                frame: CompositeRect(x: 0.82, y: 0.05, width: 0.12, height: 0.12),
                shape: .rounded(cornerFraction: 0.08),
                zOrder: 31
            ))
        let pill = RecordPartStyle(
            id: "custom-pill-look",
            name: "Custom Pill Look",
            isBuiltIn: false,
            shape: .pill,
            opacity: 0.95,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#F59E0B"),
            shadow: CompositeSlotShadow(opacity: 0.30, blurFraction: 0.015, offsetYFraction: 0.008),
            backdropStyle: .darkCard
        )
        let workflow = try Self.saved([
            AutomationCompositeStep(title: "Apply Studio Layout", change: .layoutStudio(studio)),
            AutomationCompositeStep(title: "Style Camera Ring", change: .partStyle(targetID: "camera", style: ring)),
            AutomationCompositeStep(title: "Style Badge Pill", change: .partStyle(targetID: "badge", style: pill)),
        ])

        // Also onto a project that has no scenes yet.
        var empty = Self.sampleProject()
        empty.scenes = []
        for project in [Self.sampleProject(), empty] {
            let replayed = try workflow.applyingComposite(to: project)
            try replayed.validate()
            #expect(try workflow.applyingComposite(to: project) == replayed)
            #expect(replayed.scenes.count == 1 && replayed.scenes.first?.layoutID == "studio-custom-1")
            let layout = try #require(replayed.scenes.first?.customLayout)
            #expect(layout.slot(id: "camera")?.styleID == "broadcast-accent-ring")
            #expect(layout.slot(id: "camera")?.shape == .circle)
            #expect(layout.slot(id: "camera")?.visualBorder?.assetID == RecordBuiltInBorders.broadcastAccentRingID)
            #expect(layout.slot(id: "focus")?.shape == .ellipse)
            #expect(layout.customPart(id: "badge")?.styleID == "custom-pill-look")
            #expect(layout.customPart(id: "badge")?.shape == .pill)
            #expect(layout.customPart(id: "badge")?.backdropStyle == .darkCard)
            #expect(layout.customPart(id: "corner-bug") != nil)
        }

        // A step that names a scene changes only that one, in the shape the project has. A changed built-in layout
        // stays with its scene and never replaces the built-in.
        var portrait = Self.sampleProject()
        portrait.output = CompositeOutputSettings(width: 1080, height: 1920)
        portrait.scenes = [
            CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "screen"),
            CompositeScene(id: "scene-2", startSeconds: 4, layoutID: "side-by-side", focusSourceID: "screen"),
        ]
        let changed = presenter.updatingSlot(id: "camera") { $0.shape = .squircle(cornerFraction: 0.20) }
        let second = try Self.saved([
            AutomationCompositeStep(title: "Customize Scene 2", change: .layoutStudio(changed, sceneID: "scene-2")),
            AutomationCompositeStep(title: "Style Scene 2 Camera",
                                    change: .partStyle(targetID: "camera", style: ring, sceneID: "scene-2")),
        ]).applyingComposite(to: portrait)
        try second.validate()
        #expect(second.scenes[0] == portrait.scenes[0])
        #expect(second.scenes[1].layoutID == "presenter")
        let camera = second.scenes[1].customLayout?.slot(id: "camera", aspectClass: .portrait)
        #expect(camera?.styleID == "broadcast-accent-ring" && camera?.shape == .circle)
        #expect(!second.customLayouts.contains { $0.id == "presenter" })

        let first = try Self.saved([
            AutomationCompositeStep(title: "Ring Scene 1",
                                    change: .partStyle(targetID: "camera", style: ring, sceneID: "scene-1")),
        ]).applyingComposite(to: portrait)
        let layout = try #require(first.scenes[0].customLayout)
        #expect(layout.slot(id: "camera", aspectClass: .portrait)?.styleID == "broadcast-accent-ring")
        #expect(layout.slot(id: "camera", aspectClass: .landscape)?.styleID == nil)

        let blank = AutomationWorkflow(name: "Blank scene", composite: [
            AutomationCompositeStep(title: "Blank Scene", change: .layoutStudio(changed, sceneID: "   ")),
        ])
        #expect(throws: LuttyError.self) { try blank.validate() }
    }

    @Test func applyRegionsAndCleanupPresetCodableValidationAndDeterministicReplay() throws {
        let stretch = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 12,
            regions: [
                CompositeDetectedRegion(
                    id: "screen-1",
                    role: .screen,
                    rect: CompositeRect(x: 0.0, y: 0.0, width: 0.75, height: 1.0),
                    pixelSize: CompositePixelSize(width: 1440, height: 1080),
                    confidence: 0.94,
                    label: "Screen"
                ),
                CompositeDetectedRegion(
                    id: "camera-1",
                    role: .camera,
                    rect: CompositeRect(x: 0.76, y: 0.05, width: 0.22, height: 0.30),
                    pixelSize: CompositePixelSize(width: 422, height: 324),
                    confidence: 0.91,
                    label: "Camera · Priya",
                    isPresenter: true
                ),
                CompositeDetectedRegion(
                    id: "ignore-1",
                    role: .ignore,
                    rect: CompositeRect(x: 0.76, y: 0.40, width: 0.22, height: 0.30),
                    pixelSize: CompositePixelSize(width: 422, height: 324),
                    confidence: 0.85,
                    label: "Other Participant"
                ),
            ]
        )

        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(
                title: "Apply Single-Recording Regions",
                change: .applyRegions(
                    recordingPath: "/tmp/zoom-call.mp4",
                    stretches: [stretch],
                    hideIgnoredRegions: true
                )
            ),
            AutomationCompositeStep(
                title: "Apply Tidy Cleanup Preset",
                change: .cleanupPreset(.tidy)
            ),
        ]

        let decoded = try Self.saved(steps)

        let base = CompositeProject(id: "single-rec-1", name: "Weekly Demo")
        let first = try decoded.applyingComposite(to: base)
        let second = try decoded.applyingComposite(to: base)
        #expect(first == second)
        #expect(first.id == "single-rec-1")
        #expect(first.name == "Weekly Demo")
        #expect(first.sources.count == 2)
        #expect(first.ignoreRegions.count == 1)
        #expect(first.hideIgnoredRegions == true)
        // Nobody shows, and it can't be exported, until the replayed sections are checked.
        #expect(first.scenes.first?.focusSourceID == nil && first.scenes.first?.cameraSourceID == nil)
        #expect(CompositeRegions.exportPrivacyBlocker(for: first) != nil)
        let primaryAudioSource = try #require(first.sources.first(where: { $0.audioDuplicateOfSourceID == nil }))
        #expect(primaryAudioSource.audioEdits?.voiceMode == .isolate)
        #expect(primaryAudioSource.audioEdits?.normalizeLoudness == true)

        // Invalid applyRegions steps are rejected by validate().
        let badPath = AutomationWorkflow(
            name: "Bad Path",
            composite: [AutomationCompositeStep(title: "Empty", change: .applyRegions(recordingPath: "  ", stretches: [stretch]))]
        )
        #expect(throws: LuttyError.self) { try badPath.validate() }

        let badRangeStretch = CompositeRegionStretch(id: "bad", startSeconds: 10, endSeconds: 5, regions: stretch.regions)
        let badRange = AutomationWorkflow(
            name: "Bad Range",
            composite: [AutomationCompositeStep(title: "Bad Stretch", change: .applyRegions(recordingPath: "/tmp/a.mp4", stretches: [badRangeStretch]))]
        )
        #expect(throws: LuttyError.self) { try badRange.validate() }

        let badRectStretch = CompositeRegionStretch(
            id: "bad-rect",
            startSeconds: 0,
            endSeconds: 5,
            regions: [CompositeDetectedRegion(id: "r1", role: .screen, rect: CompositeRect(x: 0.9, y: 0, width: 0.5, height: 1.0))]
        )
        let badRect = AutomationWorkflow(
            name: "Bad Rect",
            composite: [AutomationCompositeStep(title: "Bad Rect", change: .applyRegions(recordingPath: "/tmp/a.mp4", stretches: [badRectStretch]))]
        )
        #expect(throws: LuttyError.self) { try badRect.validate() }

        // Tidy keeps the silence trims it was given, and showing the other people when that was chosen.
        let tidyWithOverridesStep = AutomationCompositeStep(
            title: "Apply Tidy Keeping Hide Participants Off",
            change: .cleanupPreset(
                .tidy,
                silenceTrimStart: 1.5,
                silenceTrimEnd: 10.5,
                hideIgnoredRegionsOverride: false
            )
        )
        let decodedOverride = try Self.saved([
            AutomationCompositeStep(
                title: "Apply Regions",
                change: .applyRegions(
                    recordingPath: "/tmp/zoom-call.mp4",
                    stretches: [stretch],
                    hideIgnoredRegions: false
                )
            ),
            tidyWithOverridesStep,
        ])
        let replayedOverride = try decodedOverride.applyingComposite(to: base)
        try replayedOverride.validate()
        #expect(replayedOverride.hideIgnoredRegions == false)
        #expect(replayedOverride.sources.allSatisfy { abs(($0.trimStartSeconds ?? -1) - 1.5) < 1e-6 })
        #expect(replayedOverride.sources.allSatisfy { abs(($0.trimEndSeconds ?? -1) - 10.5) < 1e-6 })

        // Replaying it in a project that hides others leaves them hidden, and answers about an earlier file at the
        // same path are asked again.
        var answered = stretch
        answered.review = .shownAsFound
        answered.shownScreenID = "screen-1"
        for (revision, review) in [(nil, CompositeRegionStretchState.Review.shownAsFound), ("an earlier file", .notChecked)] {
            let replay = try Self.saved([
                AutomationCompositeStep(title: "Apply Regions", change: .applyRegions(
                    recordingPath: "/tmp/zoom-call.mp4", stretches: [answered], hideIgnoredRegions: false, fileRevision: revision)),
                tidyWithOverridesStep,
            ]).applyingComposite(to: first)
            #expect(replay.hideIgnoredRegions)
            #expect(replay.regionStretches.map(\.review) == [review])
        }

        // Replaying .applyRegions onto another recording (absolute OR relative path in another session folder)
        // must go back to unchecked and refuse export.
        let otherRecordingBase = CompositeProject(
            id: "other-rec",
            name: "Other Class",
            sources: [
                CompositeSource(id: "src-1", path: "/tmp/other-class.mp4", role: .screen, durationSeconds: 12.0),
            ],
            hideIgnoredRegions: true,
            checkedRanges: [
                CompositeRecordingCheckedRanges(
                    sourcePath: "/tmp/other-class.mp4",
                    ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 12.0)]
                ),
            ]
        )
        let replayedOther = try decoded.applyingComposite(to: otherRecordingBase)
        #expect(replayedOther.checkedRanges == nil)
        #expect(replayedOther.regionStretches.allSatisfy { $0.review == .notChecked && $0.confirmedCameraID == nil })
        #expect(CompositeRegions.exportPrivacyBlocker(for: replayedOther) != nil)

        let relWorkflow = try Self.saved([
            AutomationCompositeStep(
                title: "Apply Relative Regions",
                change: .applyRegions(recordingPath: "recording.mp4", stretches: [stretch], hideIgnoredRegions: true)
            ),
        ])
        let relOtherSession = CompositeProject(
            id: "rel-session-b",
            name: "Session B",
            sources: [
                CompositeSource(id: "src-1", path: "recording.mp4", role: .screen, durationSeconds: 12.0),
            ],
            sourceSessionDirectory: "/tmp/session-b",
            hideIgnoredRegions: true,
            checkedRanges: [
                CompositeRecordingCheckedRanges(
                    sourcePath: "recording.mp4",
                    ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 12.0)]
                ),
            ]
        )
        let replayedRelative = try relWorkflow.applyingComposite(to: relOtherSession)
        #expect(replayedRelative.checkedRanges == nil)
        #expect(replayedRelative.regionStretches.allSatisfy { $0.review == .notChecked && $0.confirmedCameraID == nil })
        #expect(CompositeRegions.exportPrivacyBlocker(for: replayedRelative, baseDirectory: URL(fileURLWithPath: "/tmp/session-b")) != nil)

        // Relinking a reviewed Composite project via ProjectPathRemap goes back to unchecked and blocks export.
        var reviewedFirst = first
        reviewedFirst.checkedRanges = [
            CompositeRecordingCheckedRanges(
                sourcePath: "/tmp/zoom-call.mp4",
                ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 12.0)]
            ),
        ]
        #expect(CompositeRegions.exportPrivacyBlocker(for: reviewedFirst) == nil)
        let remap = ProjectPathRemap(files: ["/tmp/zoom-call.mp4": "/tmp/relinked-class.mp4"])
        let relinked = try #require(try remap.updated(reviewedFirst, relativeTo: nil))
        #expect(relinked.checkedRanges == nil)
        #expect(relinked.regionStretches.allSatisfy { $0.review == .notChecked && $0.confirmedCameraID == nil && $0.shownScreenID == nil })
        #expect(CompositeRegions.exportPrivacyBlocker(for: relinked) != nil)
        #expect(CompositeRegions.shownRects(in: relinked, sourcePath: "/tmp/relinked-class.mp4", atNativeSeconds: 2.0).isEmpty)

        // A copy of the same file keeps its answers. Another file, or one that isn't there, never does.
        let folder = FileManager.default.temporaryDirectory.appending(path: "remap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "class.mp4"), copy = folder.appending(path: "copy.mp4")
        let other = folder.appending(path: "other.mp4"), missing = folder.appending(path: "missing.mp4")
        try Data("class".utf8).write(to: original)
        try Data("another".utf8).write(to: other)
        try FileManager.default.copyItem(at: original, to: copy)
        var reviewedFile = try #require(try ProjectPathRemap(files: ["/tmp/zoom-call.mp4": original.path]).updated(reviewedFirst, relativeTo: nil))
        for index in reviewedFile.regionStretches.indices {
            reviewedFile.regionStretches[index].review = reviewedFirst.regionStretches[index].review
            reviewedFile.regionStretches[index].confirmedCameraID = reviewedFirst.regionStretches[index].confirmedCameraID
            reviewedFile.regionStretches[index].shownScreenID = reviewedFirst.regionStretches[index].shownScreenID
        }
        reviewedFile.checkedRanges = [
            CompositeRecordingCheckedRanges(sourcePath: original.path, ranges: [
                CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 12.0,
                                          fileRevision: CompositeRegions.fileRevision(at: original.path)),
            ]),
        ]
        for (file, keeps) in [(copy, true), (other, false), (missing, false)] {
            let moved = try #require(try ProjectPathRemap(files: [original.path: file.path]).updated(reviewedFile, relativeTo: nil))
            #expect((CompositeRegions.exportPrivacyBlocker(for: moved) == nil) == keeps)
            #expect((moved.regionStretches.map(\.review) == reviewedFile.regionStretches.map(\.review)) == keeps)
        }

        // Invalid silenceTrimStart >= silenceTrimEnd is rejected by validate().
        let badSilenceTidy = AutomationWorkflow(
            name: "Bad Silence Bounds",
            composite: [AutomationCompositeStep(
                title: "Bad Tidy",
                change: .cleanupPreset(.tidy, silenceTrimStart: 8.0, silenceTrimEnd: 4.0)
            )]
        )
        #expect(throws: LuttyError.self) { try badSilenceTidy.validate() }
    }
}
