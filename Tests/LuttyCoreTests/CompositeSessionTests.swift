import CoreMedia
import Foundation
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
    @Test func sessionWithoutCuesProducesSingleSceneExactOffsetsAndDuplicateAudioSuppression() throws {
        let takeDir = try makeSessionTempDir("LuttySessionHandover")
        defer { try? FileManager.default.removeItem(at: takeDir) }

        // Prepare one copied attachment on disk and one uncopied attachment.
        let attachmentsDir = takeDir.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        let copiedBG = attachmentsDir.appendingPathComponent("bg.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: copiedBG)

        let originNS: Int64 = 10_000_000_000 // 10.0s
        let endNS: Int64 = 25_000_000_000    // 25.0s (15.0s take)
        let clock = try RecordClock(kind: .syntheticMonotonic, originNanoseconds: originNS, endNanoseconds: endNS)

        let cameraTiming = try RecordStreamTiming(
            firstSampleNanoseconds: originNS + 250_000_000, // +0.25s
            lastSampleNanoseconds: endNS - 100_000_000,
            relativeTo: originNS,
            durationNanoseconds: 14_650_000_000
        )
        let screenTiming = try RecordStreamTiming(
            firstSampleNanoseconds: originNS + 500_000_000, // +0.50s
            lastSampleNanoseconds: endNS,
            relativeTo: originNS,
            durationNanoseconds: 14_500_000_000,
            isVariableFrameRate: true
        )
        let micTiming = try RecordStreamTiming(
            firstSampleNanoseconds: originNS + 100_000_000, // +0.10s
            lastSampleNanoseconds: endNS,
            relativeTo: originNS,
            durationNanoseconds: 14_900_000_000
        )

        let session = try RecordSession(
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
            ],
            cues: [],
            pointerLogFileName: "pointer.ndjson"
        )

        let project = try CompositeProject(
            session: session,
            takeDirectory: takeDir,
            durations: [.camera: 14.65, .screen: 14.5, .microphone: 14.9],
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
    }

    @Test func cuesConvertToScenesContentOffsetsMarksAndRedoMarkers() throws {
        let takeDir = try makeSessionTempDir("LuttySessionCues")
        defer { try? FileManager.default.removeItem(at: takeDir) }

        let originNS: Int64 = 5_000_000_000
        let endNS: Int64 = 35_000_000_000
        let clock = try RecordClock(kind: .syntheticMonotonic, originNanoseconds: originNS, endNanoseconds: endNS)
        let timing = try RecordStreamTiming(
            firstSampleNanoseconds: originNS,
            lastSampleNanoseconds: endNS,
            relativeTo: originNS,
            durationNanoseconds: 30_000_000_000
        )

        let cues: [RecordCue] = [
            RecordCue(kind: .layout(number: 6), clockNanoseconds: originNS + 2_000_000_000),      // t = 2.0 -> camera
            RecordCue(kind: .contentStart(index: 0), clockNanoseconds: originNS + 5_000_000_000), // t = 5.0 -> content-1 offset
            RecordCue(kind: .focusNext, clockNanoseconds: originNS + 6_000_000_000),              // t = 6.0 -> focus content-1
            RecordCue(kind: .mark, clockNanoseconds: originNS + 8_500_000_000),                   // t = 8.5 -> mark-1
            RecordCue(kind: .layout(number: 4), clockNanoseconds: originNS + 10_000_000_000),     // t = 10.0 -> screen
            RecordCue(kind: .redoFromHere, clockNanoseconds: originNS + 12_000_000_000),          // t = 12.0 -> redo-1
            RecordCue(kind: .focusNext, clockNanoseconds: originNS + 15_000_000_000),             // t = 15.0 -> focus content-2
        ]

        let session = try RecordSession(
            name: "Live Talk",
            takeNumber: 1,
            status: .completed,
            clock: clock,
            streams: RecordStreams(
                camera: RecordStream(
                    kind: .camera,
                    status: .completed,
                    writerOutcome: .finalized,
                    fileName: "camera.mov",
                    container: .mov,
                    timing: timing,
                    video: RecordVideoMetadata(width: 1280, height: 720, nominalFrameRate: 30, codec: .h264),
                    audio: RecordAudioMetadata(content: .microphone, codec: .aac, sampleRate: 48_000, channels: 1)
                ),
                screen: RecordStream(
                    kind: .screen,
                    status: .completed,
                    writerOutcome: .finalized,
                    fileName: "screen.mov",
                    container: .mov,
                    timing: timing,
                    video: RecordVideoMetadata(width: 1920, height: 1080, nominalFrameRate: 30, codec: .h264)
                )
            ),
            layoutID: "presenter",
            attachments: [
                RecordSessionAttachment(role: .content, index: 0, originalPath: "/slides.mov"),
                RecordSessionAttachment(role: .content, index: 1, originalPath: "/demo.mov"),
            ],
            cues: cues
        )

        let project = try CompositeProject(session: session, takeDirectory: takeDir)
        try project.validate()

        // 1 initial scene + 2 layout cues + 2 focusNext cues = 5 scenes
        #expect(project.scenes.count == 5)
        #expect(project.scenes[0].startSeconds == 0)
        #expect(project.scenes[0].layoutID == "presenter")
        #expect(project.scenes[0].focusSourceID == "screen")

        #expect(abs(project.scenes[1].startSeconds - 2.0) < 1e-9)
        #expect(project.scenes[1].layoutID == "camera")
        #expect(project.scenes[1].focusSourceID == "screen")

        #expect(abs(project.scenes[2].startSeconds - 6.0) < 1e-9)
        #expect(project.scenes[2].layoutID == "camera")
        #expect(project.scenes[2].focusSourceID == "content-1")
        #expect(project.scenes[2].secondarySourceID == "content-2")

        #expect(abs(project.scenes[3].startSeconds - 10.0) < 1e-9)
        #expect(project.scenes[3].layoutID == "screen")
        #expect(project.scenes[3].focusSourceID == "content-1")

        #expect(abs(project.scenes[4].startSeconds - 15.0) < 1e-9)
        #expect(project.scenes[4].layoutID == "screen")
        #expect(project.scenes[4].focusSourceID == "content-2")
        #expect(project.scenes[4].secondarySourceID == "screen")

        // Content start cue placed content-1 at 5.0s; content-2 stayed at 0.0s
        #expect(abs((project.source(forID: "content-1")?.offsetSeconds ?? -1) - 5.0) < 1e-9)
        #expect(abs((project.source(forID: "content-2")?.offsetSeconds ?? -1) - 0.0) < 1e-9)

        // Mark -> CompositeMark & ClipMoments on camera
        #expect(project.marks.count == 1)
        #expect(abs(project.marks[0].timeSeconds - 8.5) < 1e-9)
        let clipMoments = try project.cameraClipMoments()
        #expect(clipMoments.moments.count == 1)
        #expect(abs(clipMoments.moments[0].sourceTime.seconds - 8.5) < 1e-4)

        // Redo marker preserved
        #expect(project.redoMarkers.count == 1)
        #expect(abs(project.redoMarkers[0].timeSeconds - 12.0) < 1e-9)
    }

    @Test func asyncFromSessionLoadsManifestFromTakeDirectory() async throws {
        let takeDir = try makeSessionTempDir("LuttyAsyncSession")
        defer { try? FileManager.default.removeItem(at: takeDir) }

        let clock = try RecordClock(kind: .syntheticMonotonic, originNanoseconds: 1_000_000_000, endNanoseconds: 6_000_000_000)
        let timing = try RecordStreamTiming(
            firstSampleNanoseconds: 1_500_000_000,
            lastSampleNanoseconds: 6_000_000_000,
            relativeTo: 1_000_000_000,
            durationNanoseconds: 4_500_000_000
        )
        let session = try RecordSession(
            name: "Async Load",
            takeNumber: 1,
            status: .completed,
            clock: clock,
            streams: RecordStreams(
                camera: RecordStream(
                    kind: .camera,
                    status: .completed,
                    writerOutcome: .finalized,
                    fileName: "camera.mov",
                    container: .mov,
                    timing: timing,
                    video: RecordVideoMetadata(width: 64, height: 36, nominalFrameRate: 30, codec: .h264)
                )
            ),
            layoutID: "camera"
        )
        let data = try session.encode()
        try data.write(to: takeDir.appendingPathComponent(RecordSession.manifestFileName))

        let project = try await CompositeProject.fromSession(at: takeDir)
        #expect(project.scenes.count == 1)
        #expect(project.scenes[0].layoutID == "camera")
        #expect(abs((project.source(forID: "camera")?.offsetSeconds ?? -1) - 0.5) < 1e-9)
        #expect(abs((project.source(forID: "camera")?.durationSeconds ?? -1) - 4.5) < 1e-9)
    }
}
