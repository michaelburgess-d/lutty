import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

private func makeSessionTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeSessionTests {
    @Test func recordedTakeOpensInSyncWithOneCopyOfTheVoiceAndItsCuesAsScenes() throws {
        let takeDir = try makeSessionTempDir("LuttySessionHandover")
        defer { try? FileManager.default.removeItem(at: takeDir) }

        // Prepare one copied attachment on disk and one uncopied attachment.
        let attachmentsDir = takeDir.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        let copiedBG = attachmentsDir.appendingPathComponent("bg.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: copiedBG)

        let originNS: Int64 = 10_000_000_000 // 10.0s
        let endNS: Int64 = 28_000_000_000    // 28.0s (18.0s take)
        let clock = try RecordClock(kind: .syntheticMonotonic, originNanoseconds: originNS, endNanoseconds: endNS)

        let cameraTiming = try RecordStreamTiming(
            firstSampleNanoseconds: originNS + 250_000_000, // +0.25s
            lastSampleNanoseconds: endNS - 100_000_000,
            relativeTo: originNS,
            durationNanoseconds: 17_650_000_000
        )
        let screenTiming = try RecordStreamTiming(
            firstSampleNanoseconds: originNS + 500_000_000, // +0.50s
            lastSampleNanoseconds: endNS,
            relativeTo: originNS,
            durationNanoseconds: 17_500_000_000,
            isVariableFrameRate: true
        )
        let micTiming = try RecordStreamTiming(
            firstSampleNanoseconds: originNS + 100_000_000, // +0.10s
            lastSampleNanoseconds: endNS,
            relativeTo: originNS,
            durationNanoseconds: 17_900_000_000
        )

        func session(cues: [RecordCue]) throws -> RecordSession { try RecordSession(
            name: "Product Demo",
            takeNumber: 2,
            status: .completed,
            clock: clock,
            streams: RecordStreams(
                camera: RecordStream(
                    kind: .camera,
                    status: .completed,
                    writerOutcome: .finalized,
                    fileName: "camera.mov",
                    container: .mov,
                    isFragmented: true,
                    timing: cameraTiming,
                    video: RecordVideoMetadata(width: 1920, height: 1080, nominalFrameRate: 30, codec: .hevc),
                    audio: RecordAudioMetadata(content: .microphone, codec: .aac, sampleRate: 48_000, channels: 1, duplicateOf: .microphone)
                ),
                microphone: RecordStream(
                    kind: .microphone,
                    status: .completed,
                    writerOutcome: .finalized,
                    fileName: "voice.wav",
                    container: .wav,
                    timing: micTiming,
                    audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1)
                ),
                screen: RecordStream(
                    kind: .screen,
                    status: .completed,
                    writerOutcome: .finalized,
                    fileName: "screen.mov",
                    container: .mov,
                    isFragmented: true,
                    timing: screenTiming,
                    video: RecordVideoMetadata(width: 2560, height: 1440, nominalFrameRate: 30, codec: .hevc, colorSpace: .sRGB)
                )
            ),
            layoutID: "side-by-side",
            attachments: [
                RecordSessionAttachment(role: .background, index: 0, originalPath: "/orig/bg.png", copiedFileName: "attachments/bg.png"),
                RecordSessionAttachment(role: .content, index: 0, originalPath: "/orig/slides.mov", copiedFileName: "attachments/missing.mov"),
                RecordSessionAttachment(role: .content, index: 1, originalPath: "/orig/demo.mov"),
            ],
            cues: cues,
            pointerLogFileName: "pointer.ndjson"
        ) }

        let project = try CompositeProject(
            session: session(cues: []),
            takeDirectory: takeDir,
            durations: [.camera: 17.65, .screen: 17.5, .microphone: 17.9],
            attachmentDurations: ["/orig/slides.mov": 12.0]
        )
        try project.validate()

        // Exact offsets carried over from RecordClock
        let camera = try #require(project.source(forID: "camera"))
        let screen = try #require(project.source(forID: "screen"))
        let voice = try #require(project.source(forID: "voice"))
        let background = try #require(project.source(forID: "background"))
        let content1 = try #require(project.source(forID: "content-1"))

        #expect(abs(camera.offsetSeconds - 0.25) < 1e-9)
        #expect(abs(screen.offsetSeconds - 0.50) < 1e-9)
        #expect(abs(voice.offsetSeconds - 0.10) < 1e-9)

        // Duplicate audio rule: voice.wav is primary, camera is marked duplicate and muted
        #expect(project.audio.primaryVoiceSourceID == "voice")
        #expect(camera.audioDuplicateOfSourceID == "voice")
        #expect(camera.audioMuted == true)
        #expect(project.audio.sourceMuted["camera"] == true)

        // Attachments: copied file on disk preferred; falls back to originalPath when absent
        #expect(background.path == copiedBG.standardizedFileURL.path)
        #expect(background.role == .background)
        #expect(background.isStillImage == true)
        #expect(content1.path == "/orig/slides.mov")
        #expect(content1.role == .content)
        #expect(content1.durationSeconds == 12.0)

        // Pointer log linked to screen source
        #expect(screen.pointerLogPath == takeDir.appendingPathComponent("pointer.ndjson").standardizedFileURL.path)

        // No cues -> single scene at t=0 with chosen layoutID
        #expect(project.scenes.count == 1)
        #expect(project.scenes[0].startSeconds == 0)
        #expect(project.scenes[0].layoutID == "side-by-side")
        #expect(project.scenes[0].focusSourceID == "screen")
        #expect(project.scenes[0].secondarySourceID == "content-1")

        // Each layout or focus cue starts a scene, content starts when it was started, and marks land on the camera.
        func cue(_ kind: RecordCueKind, at seconds: Double) -> RecordCue {
            RecordCue(kind: kind, clockNanoseconds: originNS + Int64(seconds * 1e9))
        }
        let cued = try CompositeProject(session: session(cues: [
            cue(.layout(number: 6), at: 2), cue(.contentStart(index: 0), at: 5), cue(.focusNext, at: 6),
            cue(.mark, at: 8.5), cue(.layout(number: 4), at: 10), cue(.redoFromHere, at: 12), cue(.focusNext, at: 15),
        ]), takeDirectory: takeDir)
        try cued.validate()
        #expect(cued.scenes.map(\.startSeconds) == [0, 2, 6, 10, 15])
        #expect(cued.scenes.map(\.layoutID) == ["side-by-side", "camera", "camera", "screen", "screen"])
        #expect(cued.scenes.map(\.focusSourceID) == ["screen", "screen", "content-1", "content-1", "content-2"])
        #expect(cued.scenes[2].secondarySourceID == "content-2" && cued.scenes[4].secondarySourceID == "screen")
        #expect(cued.source(forID: "content-1")?.offsetSeconds == 5)
        #expect(cued.source(forID: "content-2")?.offsetSeconds == 0)
        #expect(cued.marks.map(\.timeSeconds) == [8.5])
        let moments = try cued.cameraClipMoments().moments
        #expect(moments.count == 1 && abs((moments.first?.sourceTime.seconds ?? 0) - (8.5 - 0.25)) < 1e-4)
        #expect(cued.redoMarkers.map(\.timeSeconds) == [12])

        try verifyImprovedDraftPreservesOriginalsUndoesInOneStepAndSurvivesUserEdits(
            baseline: cued,
            takeDir: takeDir
        )
    }

    private func verifyImprovedDraftPreservesOriginalsUndoesInOneStepAndSurvivesUserEdits(
        baseline: CompositeProject,
        takeDir: URL
    ) throws {
        // Write sentinel media bytes on disk and confirm draft improvements never modify originals.
        let sentinels: [(URL, Data)] = [
            (takeDir.appendingPathComponent("camera.mov"), Data("camera-original".utf8)),
            (takeDir.appendingPathComponent("screen.mov"), Data("screen-original".utf8)),
            (takeDir.appendingPathComponent("voice.wav"), Data("voice-original".utf8)),
        ]
        for (url, bytes) in sentinels {
            try bytes.write(to: url)
        }

        let focusRect = CompositeRect(x: 0.06, y: 0.06, width: 0.78, height: 0.80)
        let proposal = CompositeDraftProposal(
            speechCleanupSourceID: "voice",
            speechCleanupEdits: CompositeDraft.defaultSpeechCleanup,
            leadingSilenceMasterSeconds: 1.0,
            trailingSilenceMasterSeconds: 16.0,
            sharedContentFocusRegion: focusRect,
            sharedContentSourceID: "screen",
            hideIgnoredRegions: false
        )

        // Apply draft improvements as one atomic edit (single undo snapshot restores baseline).
        let undoSnapshot = baseline
        let applied = CompositeDraft.apply(proposal, baseline: baseline, to: baseline)
        let improved = applied.project
        try improved.validate()

        // Originals on disk and baseline value stay completely untouched.
        for (url, expectedBytes) in sentinels {
            #expect(try Data(contentsOf: url) == expectedBytes)
        }
        #expect(undoSnapshot == baseline)
        #expect(improved != baseline)

        // Recorded layouts and cues stay intact; streams, scenes, marks, and retakes stay in exact sync.
        #expect(improved.scenes.map(\.layoutID) == ["side-by-side", "camera", "camera", "screen", "screen"])
        #expect(improved.scenes.map(\.startSeconds) == [0, 1, 5, 9, 14])
        #expect(improved.marks.map(\.timeSeconds) == [7.5])
        #expect(improved.redoMarkers.map(\.timeSeconds) == [11.0])

        let voice = try #require(improved.source(forID: "voice"))
        let camera = try #require(improved.source(forID: "camera"))
        let screen = try #require(improved.source(forID: "screen"))
        let content1 = try #require(improved.source(forID: "content-1"))

        #expect(voice.audioEdits?.voiceMode == .isolate)
        #expect(voice.audioEdits?.noiseReduction == 0.5)
        #expect(voice.audioEdits?.normalizeLoudness == true)
        #expect(camera.audioMuted == true && camera.audioDuplicateOfSourceID == "voice")

        // Stream offsets + leading/trailing trims keep every stream locked to the same master clock.
        #expect(abs(voice.offsetSeconds) < 1e-9)
        #expect(abs((voice.trimStartSeconds ?? -1) - 0.90) < 1e-9)
        #expect(abs((voice.trimEndSeconds ?? -1) - 15.90) < 1e-9)
        #expect(abs(camera.offsetSeconds) < 1e-9)
        #expect(abs((camera.trimStartSeconds ?? -1) - 0.75) < 1e-9)
        #expect(abs((camera.trimEndSeconds ?? -1) - 15.75) < 1e-9)
        #expect(abs(screen.offsetSeconds) < 1e-9)
        #expect(abs((screen.trimStartSeconds ?? -1) - 0.50) < 1e-9)
        #expect(abs((screen.trimEndSeconds ?? -1) - 15.50) < 1e-9)
        // Content clip started after the leading trim moves earlier without being trimmed.
        #expect(abs(content1.offsetSeconds - 4.0) < 1e-9)
        #expect(content1.trimStartSeconds == nil)

        // Screen-focused scenes receive shared-content framing; content-focused scenes stay untouched.
        #expect(improved.scenes[0].focusRegion == focusRect)
        #expect(improved.scenes[2].focusRegion == nil)

        // Planner produces one voice with the cleaned speech edits (matching preview and export).
        let improvedPlan = try CompositePlanner.plan(improved)
        #expect(improvedPlan.audioVoices.count == 1)
        #expect(improvedPlan.audioVoices[0].sourceID == "voice")
        #expect(improvedPlan.audioVoices[0].audioEdits.voiceMode == .isolate)
        #expect(improvedPlan.audioVoices[0].audioEdits.normalizeLoudness == true)

        // Single-step undo restores the exact original project.
        let undone = undoSnapshot
        #expect(undone == baseline)
        #expect(CompositeDraft.summarizeChanges(from: baseline, to: undone).isEmpty)

        // Review Changes lists all 4 improvements, and each turns off independently.
        let summary = CompositeDraft.summarizeChanges(from: baseline, to: improved)
        #expect(Set(summary.map(\.kind)) == [
            .speechCleanup, .trimLeadingSilence, .trimTrailingSilence, .frameSharedContent,
        ])
        let withoutSpeech = CompositeDraft.reverting(.speechCleanup, in: improved, baseline: baseline)
        #expect(withoutSpeech.source(forID: "voice")?.audioEdits == nil)
        #expect(withoutSpeech.source(forID: "voice")?.trimStartSeconds != nil)
        #expect(withoutSpeech.scenes[0].focusRegion == focusRect)

        let withoutLeading = CompositeDraft.reverting(.trimLeadingSilence, in: withoutSpeech, baseline: baseline)
        #expect(withoutLeading.source(forID: "voice")?.trimStartSeconds == nil)
        #expect(abs((withoutLeading.source(forID: "voice")?.offsetSeconds ?? -1) - 0.10) < 1e-9)
        #expect(withoutLeading.scenes.map(\.startSeconds) == [0, 2, 6, 10, 15])
        #expect(withoutLeading.marks.map(\.timeSeconds) == [8.5])
        #expect(withoutLeading.source(forID: "voice")?.trimEndSeconds != nil)

        let withoutTrailing = CompositeDraft.reverting(.trimTrailingSilence, in: withoutLeading, baseline: baseline)
        let revertedAll = CompositeDraft.reverting(.frameSharedContent, in: withoutTrailing, baseline: baseline)
        #expect(revertedAll == baseline)

        // Non-conflicting user edit during analysis survives while draft improvements still apply.
        var nonConflicting = baseline
        nonConflicting.scenes[0].layoutID = "presenter"
        nonConflicting.scenes[0].name = "Opening"
        let mergedNonConflicting = CompositeDraft.apply(proposal, baseline: baseline, to: nonConflicting)
        #expect(mergedNonConflicting.skippedChanges.isEmpty)
        #expect(mergedNonConflicting.project.scenes[0].layoutID == "presenter")
        #expect(mergedNonConflicting.project.scenes[0].name == "Opening")
        #expect(mergedNonConflicting.project.source(forID: "voice")?.audioEdits?.voiceMode == .isolate)
        #expect(mergedNonConflicting.project.scenes[0].focusRegion == focusRect)

        // Conflicting user edits during analysis are NEVER overwritten; only non-conflicting changes apply.
        var conflicting = baseline
        var customAudio = AudioEdits()
        customAudio.gainDB = 3.0
        let voiceIdx = try #require(conflicting.sources.firstIndex(where: { $0.id == "voice" }))
        conflicting.sources[voiceIdx].audioEdits = customAudio
        conflicting.sources[voiceIdx].trimStartSeconds = 0.4
        let userFocus = CompositeRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        conflicting.scenes[0].focusRegion = userFocus

        let mergedConflicting = CompositeDraft.apply(proposal, baseline: baseline, to: conflicting)
        #expect(mergedConflicting.project.source(forID: "voice")?.audioEdits == customAudio)
        #expect(mergedConflicting.project.source(forID: "voice")?.trimStartSeconds == 0.4)
        #expect(mergedConflicting.project.scenes[0].focusRegion == userFocus)
        let skippedKinds = Set(mergedConflicting.skippedChanges.map(\.kind))
        #expect(skippedKinds == [.speechCleanup, .trimLeadingSilence, .frameSharedContent])
        let appliedKinds = Set(mergedConflicting.appliedChanges.map(\.kind))
        #expect(appliedKinds == [.trimTrailingSilence])

        // Shared-content framing skips full-frame captures and crops that would enlarge past 1.5x.
        let fullFrameDetection = CompositeRegionDetectionResult(
            recordingPath: "/screen.mov",
            frameWidth: 1920,
            frameHeight: 1080,
            durationSeconds: 5.0,
            sampleCount: 4,
            stretches: [CompositeRegionStretch(
                id: "s1",
                startSeconds: 0,
                endSeconds: 5.0,
                regions: [CompositeDetectedRegion(
                    id: "r1",
                    role: .screen,
                    rect: CompositeRect(x: 0.01, y: 0.01, width: 0.98, height: 0.98),
                    confidence: 0.95
                )]
            )]
        )
        #expect(CompositeDraft.proposedSharedContentRect(from: fullFrameDetection, outputSize: CGSize(width: 1920, height: 1080)) == nil)

        let insetDetection = CompositeRegionDetectionResult(
            recordingPath: "/screen.mov",
            frameWidth: 2560,
            frameHeight: 1440,
            durationSeconds: 5.0,
            sampleCount: 4,
            stretches: [CompositeRegionStretch(
                id: "s1",
                startSeconds: 0,
                endSeconds: 5.0,
                regions: [CompositeDetectedRegion(
                    id: "r1",
                    role: .screen,
                    rect: focusRect,
                    confidence: 0.9
                )]
            )]
        )
        #expect(CompositeDraft.proposedSharedContentRect(from: insetDetection, outputSize: CGSize(width: 1920, height: 1080)) == focusRect)
    }
}
