import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordPlanTests {
    private let baseFolder = URL(fileURLWithPath: "/tmp/LuttyRecordPlanTests", isDirectory: true)
    private let fixedDate = Date(timeIntervalSince1970: 1_796_398_200) // 2026-12-04T15:30:00Z

    private let connectedCamera = RecordCaptureDeviceDescriptor(
        id: "cam-1",
        name: "FaceTime HD Camera",
        kind: .camera,
        isDefault: true,
        isConnected: true,
        activeWidth: 1920,
        activeHeight: 1080,
        activeFrameRate: 30
    )

    private func plan(
        _ settings: RecordPlanSettings,
        screen: RecordScreenPixelSize? = nil,
        existingTakeNumbers: [Int] = []
    ) throws -> RecordPlan {
        try RecordPlanner.plan(
            settings,
            camera: settings.cameraDeviceID == nil ? nil : connectedCamera,
            screenPixelSize: screen,
            existingTakeNumbers: existingTakeNumbers,
            date: fixedDate,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            fileExists: { _ in true }
        )
    }

    @Test("Recording warns, then stops, before the disk is full")
    func minutesRemainingAndDiskSafetyThresholds() throws {
        let voice = try plan(RecordPlanSettings(microphoneDeviceID: "mic-1", sessionsFolder: baseFolder, name: "Disk"))
        let bytesPerMinute = voice.estimatedBytesPerMinute
        #expect(bytesPerMinute > 0)
        #expect(voice.recordingMinutesRemaining(freeBytes: 0) == 0)
        #expect(voice.recordingMinutesRemaining(freeBytes: -100) == 0)
        #expect(abs(voice.recordingMinutesRemaining(freeBytes: bytesPerMinute * 15) - 15) < 1e-9)

        for (minutes, expected) in [
            (.infinity, .ok), (15, .ok), (10.01, .ok),
            (10, .warn), (5, .warn), (1.01, .warn),
            (1, .stop), (0.5, .stop), (0, .stop), (.nan, .stop),
        ] as [(Double, RecordDiskSafety.Status)] {
            #expect(RecordDiskSafety.status(minutesRemaining: minutes) == expected, "\(minutes) minutes left")
        }

        // An unplugged drive must not report the free space of the disk it would be mounted on.
        let missingDrive = URL(fileURLWithPath: "/Volumes/NonexistentLUTTYDrive/Takes", isDirectory: true)
        #expect(RecordDiskSpace.isVolumeMissing(for: missingDrive))
        #expect(RecordDiskSpace.availableBytes(near: missingDrive) == nil)
        let temporary = FileManager.default.temporaryDirectory
        #expect(!RecordDiskSpace.isVolumeMissing(for: temporary))
        let folderToCreate = temporary.appendingPathComponent("Nonexistent-\(UUID().uuidString)/Sub", isDirectory: true)
        #expect(try #require(RecordDiskSpace.availableBytes(near: folderToCreate)) > 0)
    }

    @Test("The files and settings the plan promises are the ones the recording gets")
    func liveCaptureConfigurationMappingAndCodableRoundTrip() throws {
        let everything = try plan(
            RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                screen: .application(bundleIdentifier: "com.apple.Keynote"),
                systemAudio: true,
                separateVoiceFile: true,
                cameraCodec: .proRes,
                screenCodec: .hevc,
                screenFrameRate: 60,
                screenFullRetina: false,
                backgroundPath: "/tmp/bg.mp4",
                contentPaths: ["/tmp/slides.mp4"],
                copyAttachments: true,
                layoutID: "side-by-side",
                sessionsFolder: baseFolder,
                name: "Launch Demo"
            ),
            screen: RecordScreenPixelSize(width: 5120, height: 2880),
            existingTakeNumbers: [1]
        )
        #expect(try JSONDecoder().decode(RecordPlan.self, from: JSONEncoder().encode(everything)) == everything)
        #expect(everything.estimatedBytesPerMinute == everything.files.map(\.estimatedBytesPerMinute).reduce(0, +))
        let voice = try #require(everything.files.first { $0.kind == .microphone })
        #expect(voice.codec == "pcm")
        #expect(voice.audioDescription?.contains("48 kHz") == true)

        let config = try everything.liveCaptureConfiguration(
            createdAt: fixedDate, permissionPolicy: .checkOnly, operationTimeout: .seconds(10)
        )
        #expect(config.sessionDirectory == everything.sessionFolder)
        #expect(config.name == "Launch Demo")
        #expect(config.permissionPolicy == .checkOnly)
        #expect(config.operationTimeout == .seconds(10))
        #expect(config.cameraDeviceID == "cam-1")
        #expect(config.microphoneDeviceID == "mic-1")
        #expect(config.layoutID == "side-by-side")
        #expect(config.copyAttachments)
        #expect(config.attachments == everything.attachments)

        let camera = try #require(config.camera)
        #expect(camera.codec == .proRes)
        #expect(camera.width == 1920 && camera.height == 1080)
        #expect(camera.embeddedAudio?.content == .microphone)
        #expect(camera.embeddedAudio?.codec == .aac)
        #expect(camera.embeddedAudio?.duplicateOf == .microphone)
        let microphone = try #require(config.microphone)
        #expect(microphone.sampleRate == 48_000 && microphone.channels == 1 && microphone.fileName == "voice.wav")
        let screen = try #require(config.screen)
        #expect(screen.width == 3840 && screen.height == 2160)
        #expect(screen.codec == .hevc && screen.nominalFrameRate == 60)
        #expect(screen.colorSpace == .sRGB && screen.isVariableFrameRate)
        #expect(screen.embeddedAudio?.content == .systemAudio)
        let options = try #require(config.screenOptions)
        #expect(options.target == .application(bundleIdentifier: "com.apple.Keynote"))
        #expect(options.maxLongEdgePixels == 3840)
        #expect(options.frameRate == 60)
        #expect(options.capturesSystemAudio)

        // The voice goes inside camera.mov when no separate file is wanted, and is no duplicate of anything.
        let cameraAndVoice = try plan(RecordPlanSettings(
            cameraDeviceID: "cam-1", microphoneDeviceID: "mic-1", separateVoiceFile: false,
            sessionsFolder: baseFolder, name: "Keynote Talk"
        ))
        #expect(cameraAndVoice.files.map(\.fileName) == ["camera.mov"])
        #expect(cameraAndVoice.files.first?.audioDescription != nil)
        let cameraAndVoiceConfig = try cameraAndVoice.liveCaptureConfiguration(createdAt: fixedDate)
        #expect(cameraAndVoiceConfig.microphone == nil)
        #expect(cameraAndVoiceConfig.microphoneDeviceID == "mic-1")
        let embedded = try #require(cameraAndVoiceConfig.camera?.embeddedAudio)
        #expect(embedded.content == .microphone && embedded.codec == .aac)
        #expect(embedded.sampleRate == 48_000 && embedded.channels == 1)
        #expect(embedded.duplicateOf == nil)

        // Without a camera, the voice always gets its own file.
        for screenTarget in [nil, RecordScreenChoice.display(id: 2)] {
            let withoutCamera = try plan(
                RecordPlanSettings(microphoneDeviceID: "mic-1", screen: screenTarget, separateVoiceFile: false,
                                   sessionsFolder: baseFolder, name: "Voice Note"),
                screen: screenTarget.map { _ in RecordScreenPixelSize(width: 1920, height: 1080) }
            )
            #expect(withoutCamera.files.contains { $0.fileName == "voice.wav" && $0.codec == "pcm" })
            let config = try withoutCamera.liveCaptureConfiguration(createdAt: fixedDate)
            #expect(config.camera == nil)
            #expect((config.screen != nil) == (screenTarget != nil))
            #expect(config.microphone?.fileName == "voice.wav")
            #expect(config.microphoneDeviceID == "mic-1")
        }

        // Live capture drops late frames rather than holding up the camera, and saves often enough to recover from.
        var screenDemo = RecordPlanSettings(
            cameraDeviceID: "cam-1", screen: .display(id: 1), cameraCodec: .h264, screenCodec: .hevc,
            screenFrameRate: 60, showsCursor: false, recordPointerLog: true,
            sessionsFolder: baseFolder, name: "Encoder Wiring"
        )
        let live = try plan(screenDemo, screen: RecordScreenPixelSize(width: 3840, height: 2160))
            .liveCaptureConfiguration(createdAt: fixedDate)
        #expect(live.camera?.averageBitRate == 9_331_200)
        #expect(live.screen?.averageBitRate == 49_766_400)
        for video in [live.camera, live.screen] {
            #expect(video?.maxKeyFrameIntervalSeconds == 2)
            #expect(video?.fragmentInterval == CMTime(value: 6, timescale: 1))
            #expect(video?.backpressurePolicy == .dropWhenNotReady)
        }
        #expect(live.videoBufferCapacity == 3)
        #expect(live.audioBufferCapacity == 4096)
        #expect(live.dropOldestVideoFramesWhenFull)
        #expect(live.screenOptions?.preferYCbCrPixelFormat == true)
        #expect(live.screenOptions?.showsCursor == false)
        #expect(live.pointerLogConfiguration?.fileName == "pointer.ndjson")

        // ProRes keeps full colour detail, so it takes RGB frames and has no target bit rate.
        screenDemo.screenCodec = .proRes
        screenDemo.showsCursor = true
        screenDemo.recordPointerLog = false
        let proRes = try plan(screenDemo, screen: RecordScreenPixelSize(width: 1920, height: 1080))
            .liveCaptureConfiguration(createdAt: fixedDate)
        #expect(proRes.screenOptions?.preferYCbCrPixelFormat == false)
        #expect(proRes.screen?.averageBitRate == nil)
        #expect(proRes.screenOptions?.showsCursor == true)
        #expect(proRes.pointerLogConfiguration == nil)
    }

    @Test("The chosen microphone input is the one recorded, inside camera.mov or in its own file", arguments: [
        (.input1, 0, 1),
        (.input2, 1, 1),
        (.monoMix, nil, 1),
        (.stereo, nil, 2),
    ] as [(RecordMicrophoneChannelMode, Int?, Int)], [false, true])
    func cameraEmbeddedMicPreservesSelectedInputChannel(
        routing: (RecordMicrophoneChannelMode, Int?, Int), separateVoiceFile: Bool
    ) throws {
        let (mode, selectedInput, channels) = routing
        let config = try plan(RecordPlanSettings(
            cameraDeviceID: connectedCamera.id,
            microphoneDeviceID: "mic-dual",
            separateVoiceFile: separateVoiceFile,
            sessionsFolder: baseFolder,
            name: "Interface",
            microphoneChannelMode: mode,
            cameraHDR: separateVoiceFile
        )).liveCaptureConfiguration(createdAt: fixedDate)
        #expect(config.camera?.embeddedAudio?.channels == channels)
        #expect(config.microphone?.channels == (separateVoiceFile ? channels : nil))
        #expect(config.camera?.preferHDR == separateVoiceFile)

        let backend = try #require(RecordLiveCaptureCoordinator.validateConfiguration(config).microphoneBackendConfig)
        #expect(backend.channels == channels)
        #expect(backend.selectedInputChannel == selectedInput)
    }
}
