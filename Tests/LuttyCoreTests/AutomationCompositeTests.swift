import Foundation
import Testing
@testable import LuttyCore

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
        #expect(AutomationWorkflow.currentVersion == 12)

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
}
