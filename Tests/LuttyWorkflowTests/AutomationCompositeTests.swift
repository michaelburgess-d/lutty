import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyComposite
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutomationCompositeTests {
    private static func sortedJSON(_ workflow: AutomationWorkflow) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(workflow)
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

    @Test func currentVersionIs12AndNonEmptyCompositeWritesVersion12() throws {
        #expect(AutomationWorkflow.currentVersion >= 12)

        let step = AutomationCompositeStep(
            title: "Switch to Side by Side",
            change: .layout(layoutID: "side-by-side", atSeconds: nil)
        )
        let workflow = AutomationWorkflow(name: "Composite Routine", composite: [step])
        #expect(workflow.version == 12)
        #expect(workflow.hasCompositeSteps)
        #expect(workflow.stepCount == 1)
        try workflow.validate()

        let data = try Self.sortedJSON(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        #expect(decoded.version == 12)
        #expect(decoded.composite == [step])
        try decoded.validate()
    }

    @Test func emptyCompositePreservesLegacyVersionsByteForByte() throws {
        var after = Grade()
        after.picture.exposure = 0.5
        let capturedStep = try AutomationStep.capture(before: Grade(), after: after, title: "Brighten")
        let gradeStep = try #require(capturedStep)

        let v1Workflow = AutomationWorkflow(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Legacy V1", steps: [gradeStep])
        #expect(v1Workflow.version == 1)
        #expect(!v1Workflow.hasCompositeSteps)
        let v1Data = try Self.sortedJSON(v1Workflow)
        let v1Raw = try JSONSerialization.jsonObject(with: v1Data)
        let v1Object = try #require(v1Raw as? [String: Any])
        #expect(v1Object["version"] as? Int == 1)
        #expect(v1Object["composite"] == nil)

        let v2Workflow = AutomationWorkflow(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            name: "Legacy V2",
            unify: [AutomationUnifyStep(title: "Choose Slideshow", change: .style(.slideshow))]
        )
        #expect(v2Workflow.version == 2)
        let v2Data = try Self.sortedJSON(v2Workflow)
        let v2Raw = try JSONSerialization.jsonObject(with: v2Data)
        let v2Object = try #require(v2Raw as? [String: Any])
        #expect(v2Object["version"] as? Int == 2)
        #expect(v2Object["composite"] == nil)

        let v11Workflow = AutomationWorkflow(
            id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            name: "Legacy V11",
            steps: [try AutomationStep.shotMatchStep(layer: nil)]
        )
        #expect(v11Workflow.version == 11)
        let v11Data = try Self.sortedJSON(v11Workflow)
        let v11Raw = try JSONSerialization.jsonObject(with: v11Data)
        let v11Object = try #require(v11Raw as? [String: Any])
        #expect(v11Object["version"] as? Int == 11)
        #expect(v11Object["composite"] == nil)
    }

    @Test func mislabelledVersionBefore12WithCompositeStepsIsRejected() throws {
        let step = AutomationCompositeStep(
            id: UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!,
            title: "Use Screen Layout",
            change: .layout(layoutID: "screen", atSeconds: 2.0)
        )
        let valid = AutomationWorkflow(name: "Composite V12", composite: [step])
        let data = try Self.sortedJSON(valid)
        let parsed = try JSONSerialization.jsonObject(with: data)
        var raw = try #require(parsed as? [String: Any])

        for badVersion in [1, 10, 11] {
            raw["version"] = badVersion
            let badData = try JSONSerialization.data(withJSONObject: raw)
            let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: badData)
            #expect(throws: LuttyError.self) {
                try decoded.validate()
            }
        }

        // Future version (> currentVersion) is also rejected by validate() rather than failing decode.
        raw["version"] = AutomationWorkflow.currentVersion + 1
        let futureData = try JSONSerialization.data(withJSONObject: raw)
        let futureDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: futureData)
        #expect(throws: LuttyError.self) {
            try futureDecoded.validate()
        }
    }

    @Test func codableRoundTripCoversAllCompositeChangeCases() throws {
        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(
                title: "Set Initial Layout",
                change: .layout(layoutID: "side-by-side", atSeconds: nil)
            ),
            AutomationCompositeStep(
                title: "Cut to Camera",
                change: .layout(layoutID: "camera", atSeconds: 4.5)
            ),
            AutomationCompositeStep(
                title: "Switch to 4K 60fps HEVC",
                change: .output(CompositeOutputSettings(
                    width: 3840,
                    height: 2160,
                    frameRate: .rate60,
                    container: .mp4,
                    codec: .hevc,
                    dynamicRange: .sdr,
                    videoBitrate: 20_000_000,
                    audioCodec: .aac,
                    audioBitrate: 192_000,
                    endPolicy: .showBackground,
                    halfScalePreview: true
                ))
            ),
            AutomationCompositeStep(
                title: "Set Voice Ducking",
                change: .audio(CompositeAudioSettings(
                    primaryVoiceSourceID: "voice",
                    sourceLevels: ["voice": 1.1],
                    sourceMuted: ["camera": true],
                    musicDuckDB: -15.0,
                    fadeInSeconds: 0.25,
                    fadeOutSeconds: 0.75,
                    ceilingDB: -1.5
                ))
            ),
            AutomationCompositeStep(
                title: "Insert Intro Title Card",
                change: .titleCard(
                    CompositeTitleCard(
                        title: "Welcome",
                        subtitle: "Milestone 1C",
                        speaker: "Lutty",
                        date: "2026-12-05",
                        background: .solid(hex: "#18202C")
                    ),
                    atSeconds: 0.0,
                    durationSeconds: 2.5
                )
            ),
        ]

        let workflow = AutomationWorkflow(name: "Full Composite Workflow", composite: steps)
        #expect(workflow.version == 12)
        try workflow.validate()

        let encoded = try Self.sortedJSON(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try decoded.validate()
        #expect(decoded.composite == steps)
    }

    @Test func validationRejectsInvalidCompositeSteps() throws {
        let invalidSteps: [AutomationCompositeStep] = [
            AutomationCompositeStep(title: "   ", change: .layout(layoutID: "presenter", atSeconds: nil)),
            AutomationCompositeStep(title: "Empty Layout", change: .layout(layoutID: "", atSeconds: nil)),
            AutomationCompositeStep(title: "Negative Time", change: .layout(layoutID: "presenter", atSeconds: -1.0)),
            AutomationCompositeStep(title: "Odd Canvas", change: .output(CompositeOutputSettings(width: 1921, height: 1080))),
            AutomationCompositeStep(title: "HLG H264", change: .output(CompositeOutputSettings(codec: .h264, dynamicRange: .hlg))),
            AutomationCompositeStep(title: "PCM in MP4", change: .output(CompositeOutputSettings(container: .mp4, audioCodec: .pcm24))),
            AutomationCompositeStep(title: "Positive Duck", change: .audio(CompositeAudioSettings(musicDuckDB: 3.0))),
            AutomationCompositeStep(title: "Zero Card", change: .titleCard(CompositeTitleCard(title: "Hi"), atSeconds: 0, durationSeconds: 0)),
        ]
        for step in invalidSteps {
            let wf = AutomationWorkflow(name: "Bad", composite: [step])
            #expect(throws: LuttyError.self) {
                try wf.validate()
            }
        }
    }

    @Test func replayIsDeterministicAndSanitizesMissingSourceReferences() throws {
        let base = Self.sampleProject()
        let outputSettings = CompositeOutputSettings(
            width: 1280,
            height: 720,
            frameRate: .rate24,
            container: .mp4,
            codec: .h264,
            endPolicy: .showBackground
        )
        let audioSettings = CompositeAudioSettings(
            primaryVoiceSourceID: "non-existent-mic",
            musicDuckDB: -18.0,
            fadeInSeconds: 0.5,
            fadeOutSeconds: 1.0,
            ceilingDB: -1.0
        )
        let introCard = CompositeTitleCard(
            title: "Chapter 1",
            subtitle: "Overview",
            background: .blurredSource(sourceID: "missing-source")
        )
        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(title: "Initial Layout", change: .layout(layoutID: "side-by-side", atSeconds: nil)),
            AutomationCompositeStep(title: "Cut to Screen", change: .layout(layoutID: "screen", atSeconds: 5.0)),
            AutomationCompositeStep(title: "Output 720p24", change: .output(outputSettings)),
            AutomationCompositeStep(title: "Audio Settings", change: .audio(audioSettings)),
            AutomationCompositeStep(title: "Intro Card", change: .titleCard(introCard, atSeconds: 0.0, durationSeconds: 2.0)),
        ]

        let workflow = AutomationWorkflow(name: "Deterministic Replay", composite: steps)
        let first = try workflow.applyingComposite(to: base)
        let second = try workflow.applyingComposite(to: base)

        #expect(first == second)
        #expect(first == base.applying(steps))
        #expect(first.output == outputSettings)
        #expect(first.audio.primaryVoiceSourceID == nil) // sanitized missing source reference
        #expect(first.audio.musicDuckDB == -18.0)
        #expect(first.audio.fadeInSeconds == 0.5)
        #expect(first.audio.fadeOutSeconds == 1.0)
        #expect(first.scenes.first?.layoutID == "title-card")
        #expect(first.scenes.first?.durationSeconds == 2.0)
        #expect(first.scenes.first?.titleCard?.background == .solid(hex: "#111318"))
        #expect(first.scenes.contains(where: { $0.layoutID == "side-by-side" && abs($0.startSeconds - 2.0) < 1e-6 }))
        #expect(first.scenes.contains(where: { $0.layoutID == "screen" && abs($0.startSeconds - 5.0) < 1e-6 }))
        try first.validate()
    }

    @Test func titleCardStepPreservesShiftTimelineInCodableAndReplay() throws {
        let base = Self.sampleProject()
        let card = CompositeTitleCard(title: "Opening", background: .solid(hex: "#111318"))

        let shiftingStep = AutomationCompositeStep(
            title: "Opening Title Card (Shift)",
            change: .titleCard(card, atSeconds: 0.0, durationSeconds: 3.0, shiftTimeline: true)
        )
        let nonShiftingStep = AutomationCompositeStep(
            title: "Inline Title Card (No Shift)",
            change: .titleCard(card, atSeconds: 0.0, durationSeconds: 2.0, shiftTimeline: false)
        )

        let wfShift = AutomationWorkflow(name: "Shift Card", composite: [shiftingStep])
        let wfNoShift = AutomationWorkflow(name: "No Shift Card", composite: [nonShiftingStep])

        // Round-trip both variants through JSON
        let decodedShift = try JSONDecoder().decode(AutomationWorkflow.self, from: Self.sortedJSON(wfShift))
        let decodedNoShift = try JSONDecoder().decode(AutomationWorkflow.self, from: Self.sortedJSON(wfNoShift))
        #expect(decodedShift.composite == [shiftingStep])
        #expect(decodedNoShift.composite == [nonShiftingStep])

        // Replay shiftTimeline == true shifts source offsets by +3.0s
        let replayedShift = try decodedShift.applyingComposite(to: base)
        #expect(abs((replayedShift.source(forID: "camera")?.offsetSeconds ?? -1) - 3.0) < 1e-6)
        #expect(abs((replayedShift.source(forID: "screen")?.offsetSeconds ?? -1) - 3.0) < 1e-6)
        #expect(replayedShift.scenes.first?.layoutID == "title-card")

        // Replay shiftTimeline == false leaves source offsets untouched at 0.0s
        let replayedNoShift = try decodedNoShift.applyingComposite(to: base)
        #expect(abs((replayedNoShift.source(forID: "camera")?.offsetSeconds ?? -1) - 0.0) < 1e-6)
        #expect(abs((replayedNoShift.source(forID: "screen")?.offsetSeconds ?? -1) - 0.0) < 1e-6)
        #expect(replayedNoShift.scenes.first?.layoutID == "title-card")

        // Backward-compatible decode when legacy JSON omits `shiftTimeline` defaults to `false`
        var rawObj = try #require(JSONSerialization.jsonObject(with: Self.sortedJSON(wfNoShift)) as? [String: Any])
        var rawSteps = try #require(rawObj["composite"] as? [[String: Any]])
        var rawChange = try #require(rawSteps[0]["change"] as? [String: Any])
        rawChange.removeValue(forKey: "shiftTimeline")
        rawSteps[0]["change"] = rawChange
        rawObj["composite"] = rawSteps
        let legacyData = try JSONSerialization.data(withJSONObject: rawObj)
        let decodedLegacy = try JSONDecoder().decode(AutomationWorkflow.self, from: legacyData)
        #expect(decodedLegacy.composite == [nonShiftingStep])
    }

    @Test func layoutStudioAndPartStyleRoundTripPreserveVersion12() throws {
        var studioLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        studioLayout = studioLayout.updatingSlot(id: "camera") { slot in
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
        studioLayout = studioLayout.updatingSlot(id: "focus") { slot in
            slot.shape = .ellipse
            slot.isLocked = true
        }
        let textPart = CompositeOverlayPart(
            id: "speaker-badge",
            name: "Speaker Badge",
            content: .text(CompositeOverlayTextSpec(
                text: "Live {date}",
                fontName: "HelveticaNeue-Bold",
                fontScale: 0.34,
                textColorHex: "#FFFFFF",
                alignment: .center,
                backgroundHex: "#10141CE0"
            )),
            frame: CompositeRect(x: 0.05, y: 0.82, width: 0.30, height: 0.10),
            shape: .pill,
            zOrder: 30,
            backdropStyle: .darkCard
        )
        let imagePart = CompositeOverlayPart(
            id: "corner-bug",
            name: "Corner Bug",
            content: .image(path: "/tmp/logo.png", fit: .fit),
            frame: CompositeRect(x: 0.82, y: 0.05, width: 0.12, height: 0.12),
            shape: .rounded(cornerFraction: 0.08),
            zOrder: 31
        )
        studioLayout = studioLayout
            .addingCustomPart(textPart)
            .addingCustomPart(imagePart)

        let builtInStyle = try #require(RecordPartStyle.builtIn(id: "gradient-glow-ring"))
        let userStyle = RecordPartStyle(
            id: "custom-pill-look",
            name: "Custom Pill Look",
            isBuiltIn: false,
            shape: .pill,
            opacity: 0.95,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#F59E0B"),
            shadow: CompositeSlotShadow(opacity: 0.30, blurFraction: 0.015, offsetYFraction: 0.008),
            backdropStyle: .darkCard
        )

        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(title: "Customize Studio Layout", change: .layoutStudio(studioLayout)),
            AutomationCompositeStep(title: "Apply Glow Ring to Camera", change: .partStyle(targetID: "camera", style: builtInStyle)),
            AutomationCompositeStep(title: "Apply Custom Pill to Badge", change: .partStyle(targetID: "speaker-badge", style: userStyle)),
        ]
        let workflow = AutomationWorkflow(name: "Layout Studio Routine", composite: steps)
        #expect(AutomationWorkflow.currentVersion >= 12)
        #expect(workflow.version == 12)
        try workflow.validate()

        let encoded = try Self.sortedJSON(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try decoded.validate()
        #expect(decoded.version == 12)
        #expect(decoded.composite == steps)
    }

    @Test func validationRejectsInvalidLayoutStudioAndPartStyleSteps() throws {
        var emptyIDLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        emptyIDLayout.id = "   "

        var negativeWidthLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        negativeWidthLayout.slots[0].frame.width = -0.2

        var badOpacityLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        badOpacityLayout.slots[0].opacity = 1.5

        var badVisualBorderLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        badVisualBorderLayout.slots[0].visualBorder = VisualBorderSpec(
            assetID: RecordBuiltInBorders.broadcastAccentRingID,
            insetFraction: 0.45
        )

        let validStyle = try #require(RecordPartStyle.builtIn(id: "minimal-dark-hairline"))
        let emptyStyleID = RecordPartStyle(id: "  ", name: "Bad Style")
        let emptyStyleName = RecordPartStyle(id: "bad-style", name: "")
        let badStyleOpacity = RecordPartStyle(id: "bad-opacity", name: "Bad Opacity", opacity: -0.1)

        let invalidSteps: [AutomationCompositeStep] = [
            AutomationCompositeStep(title: "Empty Layout ID", change: .layoutStudio(emptyIDLayout)),
            AutomationCompositeStep(title: "Negative Width", change: .layoutStudio(negativeWidthLayout)),
            AutomationCompositeStep(title: "Out of Range Opacity", change: .layoutStudio(badOpacityLayout)),
            AutomationCompositeStep(title: "Invalid Visual Border", change: .layoutStudio(badVisualBorderLayout)),
            AutomationCompositeStep(title: "Empty Target ID", change: .partStyle(targetID: " ", style: validStyle)),
            AutomationCompositeStep(title: "Empty Style ID", change: .partStyle(targetID: "camera", style: emptyStyleID)),
            AutomationCompositeStep(title: "Empty Style Name", change: .partStyle(targetID: "camera", style: emptyStyleName)),
            AutomationCompositeStep(title: "Bad Style Opacity", change: .partStyle(targetID: "camera", style: badStyleOpacity)),
        ]

        for step in invalidSteps {
            let wf = AutomationWorkflow(name: "Invalid Studio Workflow", composite: [step])
            #expect(throws: LuttyError.self) {
                try wf.validate()
            }
        }
    }

    @Test func replayLayoutStudioAndPartStyleDeterministicallyOntoCompositeProject() throws {
        let base = Self.sampleProject()
        var customLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        customLayout.id = "studio-custom-1"
        customLayout.name = "Studio Custom"
        customLayout = customLayout
            .bringingToFront(id: "focus")
            .addingCustomPart(CompositeOverlayPart(
                id: "badge-1",
                name: "Badge",
                content: .text(CompositeOverlayTextSpec(text: "Speaker")),
                frame: CompositeRect(x: 0.05, y: 0.80, width: 0.25, height: 0.10),
                shape: .rectangle,
                zOrder: 15
            ))

        let ringStyle = try #require(RecordPartStyle.builtIn(id: "broadcast-accent-ring"))
        let pillStyle = try #require(RecordPartStyle.builtIn(id: "pill-callout"))

        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(title: "Apply Studio Layout", change: .layoutStudio(customLayout)),
            AutomationCompositeStep(title: "Style Camera Ring", change: .partStyle(targetID: "camera", style: ringStyle)),
            AutomationCompositeStep(title: "Style Badge Pill", change: .partStyle(targetID: "badge-1", style: pillStyle)),
        ]
        let workflow = AutomationWorkflow(name: "Studio Replay", composite: steps)

        let first = try workflow.applyingComposite(to: base)
        let second = try workflow.applyingComposite(to: base)
        #expect(first == second)
        try first.validate()

        #expect(first.scenes.first?.layoutID == "studio-custom-1")
        let appliedLayout = try #require(first.scenes.first?.customLayout)
        #expect(appliedLayout.slot(id: "camera")?.styleID == "broadcast-accent-ring")
        #expect(appliedLayout.slot(id: "camera")?.shape == .circle)
        #expect(appliedLayout.slot(id: "camera")?.visualBorder?.assetID == RecordBuiltInBorders.broadcastAccentRingID)
        #expect(appliedLayout.customPart(id: "badge-1")?.styleID == "pill-callout")
        #expect(appliedLayout.customPart(id: "badge-1")?.shape == .pill)
        #expect(appliedLayout.customPart(id: "badge-1")?.backdropStyle == .darkCard)

        // Also replays cleanly onto a project that starts with empty scenes
        var emptyScenesProject = base
        emptyScenesProject.scenes = []
        let replayedEmpty = try workflow.applyingComposite(to: emptyScenesProject)
        try replayedEmpty.validate()
        #expect(replayedEmpty.scenes.count == 1)
        #expect(replayedEmpty.scenes[0].customLayout?.slot(id: "camera")?.styleID == "broadcast-accent-ring")
    }

    @Test func layoutStudioAndPartStyleTargetSpecificScenePreventBuiltInShadowingAndRespectPortraitAspect() throws {
        // R9: sceneID targeting, no built-in layout shadowing in customLayouts, portrait aspectClass,
        // and backward-compatible JSON decode when sceneID is omitted.
        var multiScene = Self.sampleProject()
        multiScene.output = CompositeOutputSettings(width: 1080, height: 1920) // portrait 9:16
        multiScene.scenes = [
            CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "screen"),
            CompositeScene(id: "scene-2", startSeconds: 4, layoutID: "side-by-side", focusSourceID: "screen"),
        ]

        // 1. Editing a built-in layout ID ("presenter") on scene-2 must NOT shadow "presenter" in customLayouts
        var modifiedBuiltIn = try #require(CompositeLayout.builtIn(id: "presenter"))
        modifiedBuiltIn = modifiedBuiltIn.updatingSlot(id: "camera") { $0.shape = .squircle(cornerFraction: 0.20) }

        let ringStyle = try #require(RecordPartStyle.builtIn(id: "broadcast-accent-ring"))
        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(title: "Customize Scene 2", change: .layoutStudio(modifiedBuiltIn, sceneID: "scene-2")),
            AutomationCompositeStep(title: "Style Scene 2 Camera", change: .partStyle(targetID: "camera", style: ringStyle, sceneID: "scene-2")),
        ]
        let workflow = AutomationWorkflow(name: "Multi-Scene Studio", composite: steps)
        try workflow.validate()

        // Codable round-trip preserves sceneID
        let data = try Self.sortedJSON(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        #expect(decoded.composite == steps)

        let replayed = try decoded.applyingComposite(to: multiScene)
        try replayed.validate()

        // Scene 1 must remain completely untouched
        #expect(replayed.scenes[0].layoutID == "presenter")
        #expect(replayed.scenes[0].customLayout == nil)

        // Scene 2 receives the customized layout and partStyle (in its portrait aspect variant!)
        #expect(replayed.scenes[1].layoutID == "presenter")
        #expect(replayed.scenes[1].customLayout?.slot(id: "camera", aspectClass: .portrait)?.styleID == "broadcast-accent-ring")
        #expect(replayed.scenes[1].customLayout?.slot(id: "camera", aspectClass: .portrait)?.shape == .circle)

        // Built-in ID "presenter" must NOT be added to project.customLayouts (no shadowing!)
        #expect(!replayed.customLayouts.contains(where: { $0.id == "presenter" }))

        // 2. PartStyle on a portrait 9:16 project targets the `.portrait` aspect variant (not `.landscape` slots)
        let portraitStyleOnly = AutomationWorkflow(
            name: "Portrait Part Style",
            composite: [AutomationCompositeStep(title: "Ring Scene 1", change: .partStyle(targetID: "camera", style: ringStyle, sceneID: "scene-1"))]
        )
        let portraitReplayed = try portraitStyleOnly.applyingComposite(to: multiScene)
        let portraitLayout = try #require(portraitReplayed.scenes[0].customLayout)
        #expect(portraitLayout.slot(id: "camera", aspectClass: .portrait)?.styleID == "broadcast-accent-ring")
        #expect(portraitLayout.slot(id: "camera", aspectClass: .landscape)?.styleID == nil)

        // 3. Whitespace-only sceneID is rejected by validate()
        let badSceneIDWorkflow = AutomationWorkflow(
            name: "Bad Scene ID",
            composite: [AutomationCompositeStep(title: "Blank Scene", change: .layoutStudio(modifiedBuiltIn, sceneID: "   "))]
        )
        #expect(throws: LuttyError.self) {
            try badSceneIDWorkflow.validate()
        }

        // 4. Backward-compatible JSON omitting sceneID decodes cleanly as sceneID == nil
        let legacyStep = AutomationCompositeStep(title: "Legacy", change: .layoutStudio(modifiedBuiltIn))
        let legacyData = try Self.sortedJSON(AutomationWorkflow(name: "Legacy", composite: [legacyStep]))
        let legacyDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: legacyData)
        #expect(legacyDecoded.composite == [legacyStep])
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
            ],
            activeSpeakerRegionID: "camera-1"
        )

        let steps: [AutomationCompositeStep] = [
            AutomationCompositeStep(
                title: "Apply Single-Recording Regions",
                change: .applyRegions(
                    recordingPath: "/tmp/zoom-call.mp4",
                    stretches: [stretch],
                    hideIgnoredRegions: true,
                    ignoreStyle: .cover
                )
            ),
            AutomationCompositeStep(
                title: "Apply Tidy Cleanup Preset",
                change: .cleanupPreset(.tidy)
            ),
        ]

        let workflow = AutomationWorkflow(name: "Single Recording Cleanup", composite: steps)
        #expect(workflow.version == 12)
        try workflow.validate()

        let data = try Self.sortedJSON(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try decoded.validate()
        #expect(decoded.composite == steps)

        let base = CompositeProject(id: "single-rec-1", name: "Weekly Demo")
        let first = try decoded.applyingComposite(to: base)
        let second = try decoded.applyingComposite(to: base)
        #expect(first == second)
        #expect(first.id == "single-rec-1")
        #expect(first.name == "Weekly Demo")
        #expect(first.sources.count == 2)
        #expect(first.ignoreRegions.count == 1)
        #expect(first.ignoreRegions[0].style == .cover)
        #expect(first.hideIgnoredRegions == true)
        #expect(first.scenes.first?.layoutID == "presenter")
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

        // R13: cleanupPreset(.tidy) with silenceTrimStart/End and hideIgnoredRegionsOverride == false
        // round-trips through JSON and preserves both silence trim and explicit hide-others off on replay!
        let tidyWithOverridesStep = AutomationCompositeStep(
            title: "Apply Tidy Keeping Hide Others Off",
            change: .cleanupPreset(
                .tidy,
                silenceTrimStart: 1.5,
                silenceTrimEnd: 10.5,
                hideIgnoredRegionsOverride: false
            )
        )
        let overrideWorkflow = AutomationWorkflow(
            name: "Tidy Override Routine",
            composite: [
                AutomationCompositeStep(
                    title: "Apply Regions",
                    change: .applyRegions(
                        recordingPath: "/tmp/zoom-call.mp4",
                        stretches: [stretch],
                        hideIgnoredRegions: false,
                        ignoreStyle: .blur
                    )
                ),
                tidyWithOverridesStep,
            ]
        )
        try overrideWorkflow.validate()
        let overrideData = try Self.sortedJSON(overrideWorkflow)
        let decodedOverride = try JSONDecoder().decode(AutomationWorkflow.self, from: overrideData)
        try decodedOverride.validate()
        #expect(decodedOverride.composite == overrideWorkflow.composite)

        let replayedOverride = try decodedOverride.applyingComposite(to: base)
        try replayedOverride.validate()
        #expect(replayedOverride.hideIgnoredRegions == false)
        #expect(replayedOverride.sources.allSatisfy { abs(($0.trimStartSeconds ?? -1) - 1.5) < 1e-6 })
        #expect(replayedOverride.sources.allSatisfy { abs(($0.trimEndSeconds ?? -1) - 10.5) < 1e-6 })

        // Legacy JSON without silenceTrimStart/silenceTrimEnd/hideIgnoredRegionsOverride decodes cleanly as nil.
        let legacyTidyJSON = """
        {"version":12,"id":"44444444-4444-4444-4444-444444444444","name":"Legacy Tidy","steps":[],"composite":[{"id":"55555555-5555-5555-5555-555555555555","title":"Tidy","change":{"kind":"cleanupPreset","preset":"tidy"}}]}
        """
        let decodedLegacyTidy = try JSONDecoder().decode(AutomationWorkflow.self, from: Data(legacyTidyJSON.utf8))
        #expect(decodedLegacyTidy.composite.first?.change == .cleanupPreset(.tidy))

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
