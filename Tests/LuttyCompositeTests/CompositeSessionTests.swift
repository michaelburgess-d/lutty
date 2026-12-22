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
    }
}
