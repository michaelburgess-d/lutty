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
        ]), takeDirectory: takeDir, attachmentDurations: ["/orig/slides.mov": 6, "/orig/demo.mov": 3])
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

        try verifyImprovedDraftChangesOnlyWhatItShouldAndTurnsOffAroundLaterEdits(of: cued)
    }

    private func verifyImprovedDraftChangesOnlyWhatItShouldAndTurnsOffAroundLaterEdits(of take: CompositeProject) throws {
        var original = take
        original.annotations = [
            .makeDefault(id: "fixed", kind: .highlight, anchor: .canvas, startSeconds: 9, durationSeconds: 2),
            .makeDefault(id: "pointing", kind: .arrow, anchor: .source(sourceID: "screen"), startSeconds: 5.5, durationSeconds: 1),
        ]
        func proposal(for project: CompositeProject, _ sounds: [String: ClosedRange<Double>]) throws -> CompositeDraftProposal {
            func recording(_ id: String) throws -> CompositeDraftProposal.Recording {
                .init(try #require(project.source(forID: id)))
            }
            return try CompositeDraftProposal(
                voices: sounds.keys.sorted().map { .init(recording: try recording($0), sound: sounds[$0]) },
                framing: .init(recording: recording("screen"), region: CompositeRect(x: 0.06, y: 0.06, width: 0.78, height: 0.80))
            )
        }
        // The voice starts at 0.1 s, so its sound runs from 1 to 16 s of an 18 s take.
        let spoken = ["voice": 0.9...15.9]
        let measured = try proposal(for: original, spoken)
        let region = try #require(measured.framing?.region)
        let improved = CompositeDraft.apply(measured, to: original)
        try improved.validate()

        // Every recording, scene, mark, retake and callout keeps its place beside the others.
        #expect(improved.scenes.map(\.layoutID) == original.scenes.map(\.layoutID))
        #expect(improved.scenes.map(\.startSeconds) == [0, 1, 5, 9, 14])
        #expect(improved.marks.map(\.timeSeconds) == [7.5] && improved.redoMarkers.map(\.timeSeconds) == [11])
        #expect(improved.annotations.map(\.startSeconds) == [8, 5.5] && improved.annotations.map(\.endSeconds) == [10, 6.5])
        #expect(improved.placedAnnotations().map(\.startSeconds) == [5, 8])
        for (id, start, end) in [("voice", 0.9, 15.9), ("camera", 0.75, 15.75), ("screen", 0.5, 15.5)] {
            let source = try #require(improved.source(forID: id))
            #expect(source.offsetSeconds == 0 && source.trimStartSeconds == start && source.trimEndSeconds == end)
        }
        let slides = try #require(improved.source(forID: "content-1"))
        #expect(slides.offsetSeconds == 4 && slides.trimStartSeconds == nil)
        #expect(try improved.cameraClipMoments().moments.map(\.sourceTime) == original.cameraClipMoments().moments.map(\.sourceTime))

        // Only the scene that shows the screen in a focus slot is framed. The camera one would be cropped.
        #expect(improved.scenes.map(\.focusRegion) == [region, nil, nil, nil, nil])
        let plan = try CompositePlanner.plan(improved)
        #expect(plan.audioVoices.map(\.sourceID) == ["voice"])
        #expect(plan.audioVoices.first?.audioEdits == CompositeDraft.defaultSpeechCleanup)
        #expect(plan.scenes[0].slots.first(where: { $0.slot.role == .focus })?.focusRegion == region)
        // Nor does the framing follow when that scene is changed to show something else.
        for (layoutID, focusID) in [("camera", "screen"), ("side-by-side", "content-1")] {
            var changed = improved
            changed.scenes[0].layoutID = layoutID
            changed.scenes[0].focusSourceID = focusID
            #expect(try CompositePlanner.plan(changed).scenes[0].slots.allSatisfy { $0.focusRegion == nil })
        }

        // Saved and opened again, each change turns off by itself, and all of them give the take back.
        let opened = try JSONDecoder().decode(CompositeProject.self, from: improved.encodeJSON())
        let kinds: [CompositeDraftChange.Kind] = [
            .speechCleanup, .trimLeadingSilence, .trimTrailingSilence, .frameSharedContent,
        ]
        #expect(CompositeDraft.changes(in: opened).map(\.kind) == kinds)
        #expect(CompositeDraft.turningOff(in: opened) == original)
        for kind in kinds {
            var only = measured
            only.kinds.removeAll { $0 == kind }
            #expect(CompositeDraft.turningOff([kind], in: improved) == CompositeDraft.apply(only, to: original), "\(kind)")
        }

        // Edits made since stay, and a title card added since stays in front of the silence put back.
        var edited = improved.insertingTitleCard(CompositeTitleCard(title: "Hello"), durationSeconds: 3, shiftTimeline: true)
        edited.scenes[1].name = "Opening"
        edited.marks.append(CompositeMark(id: "later", timeSeconds: 6))
        var louder = CompositeDraft.defaultSpeechCleanup
        louder.gainDB = 3
        let voiceIndex = try #require(edited.sources.firstIndex { $0.id == "voice" })
        edited.sources[voiceIndex].audioEdits = louder
        #expect(CompositeDraft.changes(in: edited).map(\.kind) == Array(kinds.dropFirst()))
        let restored = CompositeDraft.turningOff(in: edited)
        #expect(restored.scenes.map(\.startSeconds) == [0, 3, 5, 9, 13, 18] && restored.scenes[1].name == "Opening")
        #expect(restored.marks.map(\.timeSeconds) == [11.5, 7])
        #expect(restored.source(forID: "voice")?.offsetSeconds == 3.1)
        #expect(restored.source(forID: "voice")?.audioEdits == louder)

        // A picture shown first was never moved, so it isn't moved when the silence comes back.
        var titled = original
        titled.sources.append(CompositeSource(id: "intro", path: "/orig/intro.png", role: .content, durationSeconds: 3, isStillImage: true))
        let trimmed = CompositeDraft.apply(try proposal(for: titled, spoken), to: titled)
        #expect(trimmed.appliedDraft?.startSeconds == 1)
        #expect(CompositeDraft.turningOff(in: trimmed) == titled)

        // What the person already set isn't touched.
        var own = original
        own.sources[voiceIndex].audioEdits = louder
        own.sources[voiceIndex].trimStartSeconds = 0.4
        own.scenes[0].focusRegion = CompositeRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        #expect(CompositeDraft.apply(measured, to: own) == own)

        // Another voice heard in the silence keeps it, and so does one that couldn't be measured.
        var pair = original
        pair.sources.append(CompositeSource(id: "guest", path: "/orig/guest.wav", role: .voice, durationSeconds: 18, hasAudio: true))
        func trims(_ project: CompositeProject, _ sounds: [String: ClosedRange<Double>]) throws -> [Double?] {
            let draft = CompositeDraft.apply(try proposal(for: project, sounds), to: project).appliedDraft
            return [draft?.startSeconds, draft?.endSeconds]
        }
        #expect(try trims(pair, ["voice": 0.9...15.9, "guest": 2...17]) == [1, 1])
        #expect(try trims(pair, ["voice": 0.9...15.9, "guest": 0...18]) == [nil, nil])
        #expect(try trims(pair, spoken) == [nil, nil])
        // A mark in the silence keeps a little room in front of it.
        var marked = original
        marked.marks.append(CompositeMark(id: "early", timeSeconds: 0.75))
        #expect(try trims(marked, spoken) == [0.5, 2])

        // Shared content is framed only when it is smaller than the picture and isn't enlarged past 1.5×.
        for (rect, width, expected) in [
            (region, 2560, region),
            (region, 1280, nil),
            (CompositeRect(x: 0.01, y: 0.01, width: 0.98, height: 0.98), 2560, nil),
        ] as [(CompositeRect, Int, CompositeRect?)] {
            let detection = CompositeRegionDetectionResult(
                recordingPath: "/screen.mov", frameWidth: width, frameHeight: width * 9 / 16,
                durationSeconds: 5, sampleCount: 4,
                stretches: [CompositeRegionStretch(id: "s1", startSeconds: 0, endSeconds: 5, regions: [
                    CompositeDetectedRegion(id: "r1", role: .screen, rect: rect, confidence: 0.95),
                ])]
            )
            #expect(CompositeDraft.proposedSharedContentRect(
                from: detection, outputSize: CGSize(width: 1920, height: 1080)
            ) == expected)
        }
    }
}
