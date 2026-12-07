import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordPlanTests {
    private let baseFolder = URL(fileURLWithPath: "/tmp/LuttyRecordPlanTests", isDirectory: true)
    private let fixedDate = Date(timeIntervalSince1970: 1_796_398_200) // 2026-12-04T15:30:00Z
    private let utc = TimeZone(secondsFromGMT: 0)!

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

    @Test func cameraAndMicDefaultEmbedsAudioWithoutVoiceWAV() throws {
        let settings = RecordPlanSettings(
            cameraDeviceID: "cam-1",
            microphoneDeviceID: "mic-1",
            separateVoiceFile: false,
            sessionsFolder: baseFolder,
            name: "Keynote Talk"
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: connectedCamera,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )

        #expect(plan.files.count == 1)
        let cameraFile = try #require(plan.files.first)
        #expect(cameraFile.fileName == "camera.mov")
        #expect(cameraFile.kind == .camera)
        #expect(cameraFile.codec == "hevc")
        #expect(cameraFile.width == 1920)
        #expect(cameraFile.height == 1080)
        #expect(cameraFile.frameRate == 30)
        #expect(cameraFile.audioDescription != nil)
        #expect(plan.estimatedBytesPerMinute == cameraFile.estimatedBytesPerMinute)
        #expect(plan.warnings.isEmpty)
    }

    @Test func cameraMicAndSeparateVoiceWAVProducesBothFiles() throws {
        let settings = RecordPlanSettings(
            cameraDeviceID: "cam-1",
            microphoneDeviceID: "mic-1",
            separateVoiceFile: true,
            sessionsFolder: baseFolder,
            name: "Podcast"
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: connectedCamera,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )

        #expect(plan.files.map(\.fileName) == ["camera.mov", "voice.wav"])
        let voice = try #require(plan.files.first { $0.kind == .microphone })
        #expect(voice.codec == "pcm")
        #expect(voice.width == nil && voice.height == nil && voice.frameRate == nil)
        #expect(voice.audioDescription?.contains("48 kHz") == true)
        #expect(plan.estimatedBytesPerMinute == plan.files.map(\.estimatedBytesPerMinute).reduce(0, +))
    }

    @Test func screenWithSystemAudio() throws {
        let settings = RecordPlanSettings(
            screen: .display(id: 1),
            systemAudio: true,
            screenCodec: .h264,
            screenFrameRate: 60,
            sessionsFolder: baseFolder,
            name: "Demo"
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: nil,
            screenPixelSize: RecordScreenPixelSize(width: 2560, height: 1440),
            date: fixedDate,
            timeZone: utc
        )

        #expect(plan.files.count == 1)
        let screenFile = try #require(plan.files.first)
        #expect(screenFile.fileName == "screen.mov")
        #expect(screenFile.kind == .screen)
        #expect(screenFile.codec == "h264")
        #expect(screenFile.width == 2560)
        #expect(screenFile.height == 1440)
        #expect(screenFile.frameRate == 60)
        #expect(screenFile.audioDescription?.contains("system audio") == true)
        #expect(plan.warnings.isEmpty)
    }

    @Test func microphoneOnlyProducesVoiceWAV() throws {
        let settings = RecordPlanSettings(
            microphoneDeviceID: "mic-1",
            separateVoiceFile: false,
            sessionsFolder: baseFolder,
            name: "Voice Note"
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: nil,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )

        #expect(plan.files.count == 1)
        #expect(plan.files[0].fileName == "voice.wav")
        #expect(plan.files[0].kind == .microphone)
        #expect(plan.files[0].codec == "pcm")
        #expect(plan.estimatedBytesPerMinute == RecordPlanner.estimatedPCMBytesPerMinute())
    }

    @Test func noSourcesThrowsError() throws {
        let settings = RecordPlanSettings(sessionsFolder: baseFolder, name: "Empty")
        #expect(throws: RecordPlanError.noSourcesSelected) {
            try RecordPlanner.plan(settings, camera: nil, screenPixelSize: nil, date: fixedDate, timeZone: utc)
        }
    }

    @Test func invalidFrameRateAndEmptyBundleIDThrow() throws {
        let badFPSSettings = RecordPlanSettings(
            screen: .display(id: 1),
            screenFrameRate: 45,
            sessionsFolder: baseFolder,
            name: "BadFPS"
        )
        #expect(throws: RecordPlanError.invalidScreenFrameRate(45)) {
            try RecordPlanner.plan(badFPSSettings, camera: nil, screenPixelSize: nil, date: fixedDate, timeZone: utc)
        }

        let badAppSettings = RecordPlanSettings(
            screen: .application(bundleIdentifier: "   "),
            sessionsFolder: baseFolder,
            name: "BadApp"
        )
        #expect(throws: RecordPlanError.self) {
            try RecordPlanner.plan(badAppSettings, camera: nil, screenPixelSize: nil, date: fixedDate, timeZone: utc)
        }
    }

    @Test func fourKCapAndFullRetinaWarning() throws {
        let size5K = RecordScreenPixelSize(width: 5120, height: 2880)

        let cappedSettings = RecordPlanSettings(
            screen: .display(id: 1),
            screenFullRetina: false,
            sessionsFolder: baseFolder,
            name: "5K Capped"
        )
        let cappedPlan = try RecordPlanner.plan(
            cappedSettings,
            camera: nil,
            screenPixelSize: size5K,
            date: fixedDate,
            timeZone: utc
        )
        let cappedScreen = try #require(cappedPlan.files.first)
        #expect(cappedScreen.width == 3840)
        #expect(cappedScreen.height == 2160)
        #expect(cappedPlan.warnings.isEmpty)

        let fullSettings = RecordPlanSettings(
            screen: .display(id: 1),
            screenFullRetina: true,
            sessionsFolder: baseFolder,
            name: "5K Full"
        )
        let fullPlan = try RecordPlanner.plan(
            fullSettings,
            camera: nil,
            screenPixelSize: size5K,
            date: fixedDate,
            timeZone: utc
        )
        let fullScreen = try #require(fullPlan.files.first)
        #expect(fullScreen.width == 5120)
        #expect(fullScreen.height == 2880)
        #expect(fullPlan.estimatedBytesPerMinute > cappedPlan.estimatedBytesPerMinute)
        #expect(fullPlan.warnings.contains(where: { $0.contains("5120×2880") || $0.lowercased().contains("full-retina") }))
    }

    @Test func estimateScalesLinearlyWithResolutionAndFrameRate() throws {
        let s1080p30 = RecordPlanSettings(
            screen: .display(id: 1),
            screenCodec: .hevc,
            screenFrameRate: 30,
            screenFullRetina: true,
            sessionsFolder: baseFolder,
            name: "Scale"
        )
        let s1080p60 = RecordPlanSettings(
            screen: .display(id: 1),
            screenCodec: .hevc,
            screenFrameRate: 60,
            screenFullRetina: true,
            sessionsFolder: baseFolder,
            name: "Scale"
        )
        let s4K30 = s1080p30

        let plan1080p30 = try RecordPlanner.plan(
            s1080p30,
            camera: nil,
            screenPixelSize: RecordScreenPixelSize(width: 1920, height: 1080),
            date: fixedDate,
            timeZone: utc
        )
        let plan1080p60 = try RecordPlanner.plan(
            s1080p60,
            camera: nil,
            screenPixelSize: RecordScreenPixelSize(width: 1920, height: 1080),
            date: fixedDate,
            timeZone: utc
        )
        let plan4K30 = try RecordPlanner.plan(
            s4K30,
            camera: nil,
            screenPixelSize: RecordScreenPixelSize(width: 3840, height: 2160),
            date: fixedDate,
            timeZone: utc
        )

        #expect(plan1080p60.estimatedBytesPerMinute == plan1080p30.estimatedBytesPerMinute * 2)
        #expect(plan4K30.estimatedBytesPerMinute == plan1080p30.estimatedBytesPerMinute * 4)

        let hevc = RecordPlanner.estimatedVideoBytesPerMinute(width: 1920, height: 1080, frameRate: 30, codec: .hevc)
        let h264 = RecordPlanner.estimatedVideoBytesPerMinute(width: 1920, height: 1080, frameRate: 30, codec: .h264)
        let proRes = RecordPlanner.estimatedVideoBytesPerMinute(width: 1920, height: 1080, frameRate: 30, codec: .proRes)
        #expect(hevc > 0 && h264 > hevc && proRes > h264)
    }

    @Test func takeNumberingAndSanitizedSessionFolder() throws {
        let settings = RecordPlanSettings(
            microphoneDeviceID: "mic-1",
            sessionsFolder: baseFolder,
            name: "Talk / Q&A: Final"
        )

        let first = try RecordPlanner.plan(
            settings,
            camera: nil,
            screenPixelSize: nil,
            existingTakeNumbers: [],
            date: fixedDate,
            timeZone: utc
        )
        #expect(first.sessionFolder.lastPathComponent == "Talk Q&A Final 2026-12-04")
        #expect(first.nextTakeNumber == 1)
        #expect(first.takeFolderName == "Take 1")

        let next = try RecordPlanner.plan(
            settings,
            camera: nil,
            screenPixelSize: nil,
            existingTakeNumbers: [1, 4, 2],
            date: fixedDate,
            timeZone: utc
        )
        #expect(next.nextTakeNumber == 5)
        #expect(next.takeFolderName == "Take 5")
    }

    @Test func minutesRemainingAndDiskSafetyThresholds() throws {
        let settings = RecordPlanSettings(
            microphoneDeviceID: "mic-1",
            sessionsFolder: baseFolder,
            name: "Disk"
        )
        let plan = try RecordPlanner.plan(settings, camera: nil, screenPixelSize: nil, date: fixedDate, timeZone: utc)
        let bpm = plan.estimatedBytesPerMinute
        #expect(bpm > 0)

        #expect(plan.recordingMinutesRemaining(freeBytes: 0) == 0.0)
        #expect(plan.recordingMinutesRemaining(freeBytes: -100) == 0.0)
        #expect(abs(plan.recordingMinutesRemaining(freeBytes: bpm * 15) - 15.0) < 1e-9)

        #expect(RecordDiskSafety.status(minutesRemaining: 15.0) == .ok)
        #expect(RecordDiskSafety.status(minutesRemaining: 10.01) == .ok)
        #expect(RecordDiskSafety.status(minutesRemaining: 10.0) == .warn)
        #expect(RecordDiskSafety.status(minutesRemaining: 5.0) == .warn)
        #expect(RecordDiskSafety.status(minutesRemaining: 1.01) == .warn)
        #expect(RecordDiskSafety.status(minutesRemaining: 1.0) == .stop)
        #expect(RecordDiskSafety.status(minutesRemaining: 0.5) == .stop)
        #expect(RecordDiskSafety.status(minutesRemaining: 0.0) == .stop)
        #expect(RecordDiskSafety.status(minutesRemaining: .nan) == .stop)
        #expect(RecordDiskSafety.status(minutesRemaining: .infinity) == .ok)
    }

    @Test func missingAttachmentsAndNilDescriptorsProduceWarningsWhileUnknownLayoutThrows() throws {
        // Unknown layout must throw RecordPlanError.unknownLayout rather than warn.
        let badLayoutSettings = RecordPlanSettings(
            cameraDeviceID: "cam-1",
            layoutID: "nonexistent-layout",
            sessionsFolder: baseFolder,
            name: "BadLayout"
        )
        #expect(throws: RecordPlanError.unknownLayout("nonexistent-layout")) {
            try RecordPlanner.plan(
                badLayoutSettings,
                camera: connectedCamera,
                screenPixelSize: nil,
                date: fixedDate,
                timeZone: utc
            )
        }

        let settings = RecordPlanSettings(
            cameraDeviceID: "cam-unknown",
            screen: .window(id: 77),
            backgroundPath: "/nonexistent/bg.mp4",
            contentPaths: ["/existing/slides.mp4", "/nonexistent/demo.mov"],
            copyAttachments: true,
            layoutID: "presenter",
            sessionsFolder: baseFolder,
            name: "Warnings"
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: nil,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc,
            fileExists: { $0 == "/existing/slides.mp4" }
        )

        #expect(plan.attachments.count == 3)
        #expect(plan.attachments[0] == RecordPlannedAttachment(role: .background, path: "/nonexistent/bg.mp4", exists: false, willCopy: true))
        #expect(plan.attachments[1] == RecordPlannedAttachment(role: .content, path: "/existing/slides.mp4", exists: true, willCopy: true))
        #expect(plan.attachments[2] == RecordPlannedAttachment(role: .content, path: "/nonexistent/demo.mov", exists: false, willCopy: true))

        // Expect warnings for: nil camera, nil screen, missing background, missing content
        #expect(plan.warnings.contains(where: { $0.contains("1920×1080") && $0.contains("Camera") }))
        #expect(plan.warnings.contains(where: { $0.contains("1920×1080") && $0.contains("Screen") }))
        #expect(plan.warnings.contains(where: { $0.contains("/nonexistent/bg.mp4") }))
        #expect(plan.warnings.contains(where: { $0.contains("/nonexistent/demo.mov") }))
        #expect(!plan.warnings.contains(where: { $0.contains("/existing/slides.mp4") }))
    }

    @Test func nativeCameraFormatIsUsedWithoutWarningAndMissingFormatFallsBackWithWarning() throws {
        let native4K60 = RecordCaptureDeviceDescriptor(
            id: "cam-4k",
            name: "Sony 4K Cam",
            kind: .camera,
            isDefault: true,
            isConnected: true,
            activeWidth: 3840,
            activeHeight: 2160,
            activeFrameRate: 60
        )
        let settings = RecordPlanSettings(
            cameraDeviceID: "cam-4k",
            cameraCodec: .hevc,
            sessionsFolder: baseFolder,
            name: "Native Camera"
        )
        let nativePlan = try RecordPlanner.plan(
            settings,
            camera: native4K60,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )
        let camFile = try #require(nativePlan.files.first)
        #expect(camFile.width == 3840)
        #expect(camFile.height == 2160)
        #expect(camFile.frameRate == 60)
        #expect(nativePlan.warnings.isEmpty)
        #expect(camFile.estimatedBytesPerMinute == RecordPlanner.estimatedVideoBytesPerMinute(
            width: 3840,
            height: 2160,
            frameRate: 60,
            codec: .hevc
        ))

        let liveConfig = try nativePlan.liveCaptureConfiguration(createdAt: fixedDate)
        #expect(liveConfig.camera?.width == 3840)
        #expect(liveConfig.camera?.height == 2160)
        #expect(liveConfig.camera?.nominalFrameRate == 60)

        // Missing active format on descriptor falls back to 1920×1080@30 and emits a warning.
        let missingFormatCamera = RecordCaptureDeviceDescriptor(
            id: "cam-no-fmt",
            name: "Legacy Webcam",
            kind: .camera,
            isDefault: false,
            isConnected: true
        )
        let fallbackPlan = try RecordPlanner.plan(
            RecordPlanSettings(cameraDeviceID: "cam-no-fmt", sessionsFolder: baseFolder, name: "Fallback"),
            camera: missingFormatCamera,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )
        let fallbackFile = try #require(fallbackPlan.files.first)
        #expect(fallbackFile.width == RecordPlanner.defaultCameraWidth)
        #expect(fallbackFile.height == RecordPlanner.defaultCameraHeight)
        #expect(fallbackFile.frameRate == RecordPlanner.defaultCameraFrameRate)
        #expect(fallbackPlan.warnings.contains(where: { $0.contains("Legacy Webcam") && $0.contains("1920×1080") }))

        // Camera videoSettings omits width/height when native format matches planned size (no rescaling/stretching),
        // and sets aspect-preserving scaling when sizes differ.
        let nativeSettings = AVFoundationCaptureHelpers.cameraVideoSettings(
            configWidth: 1280,
            configHeight: 720,
            activeFormatWidth: 1280,
            activeFormatHeight: 720
        )
        #expect(nativeSettings[kCVPixelBufferWidthKey as String] == nil)
        #expect(nativeSettings[kCVPixelBufferHeightKey as String] == nil)

        let scaledSettings = AVFoundationCaptureHelpers.cameraVideoSettings(
            configWidth: 1920,
            configHeight: 1080,
            activeFormatWidth: 1280,
            activeFormatHeight: 960
        )
        #expect(scaledSettings[kCVPixelBufferWidthKey as String] as? Int == 1920)
        #expect(scaledSettings[kCVPixelBufferHeightKey as String] as? Int == 1080)
        #expect(scaledSettings[AVVideoScalingModeKey] as? String == AVVideoScalingModeResizeAspectFill)
    }

    @Test func retinaWindowNativePixelSizeAppliesBackingScale() throws {
        let retinaDisplay = RecordScreenDisplayDescriptor(
            displayID: 1,
            widthPoints: 1728,
            heightPoints: 1117,
            pointPixelScale: 2.0,
            isMain: true
        )
        let window = RecordScreenWindowDescriptor(
            windowID: 42,
            title: "Slides",
            frame: CGRect(x: 100, y: 100, width: 801, height: 601)
        )
        let pixels = try #require(
            RecordScreenCaptureSizing.nativePixelSize(for: window, displays: [retinaDisplay])
        )
        #expect(pixels.width == 1602)
        #expect(pixels.height == 1202)
        #expect(pixels.width % 2 == 0 && pixels.height % 2 == 0)
    }

    @Test func liveCaptureConfigurationMappingAndCodableRoundTrip() throws {
        let settings = RecordPlanSettings(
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
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: connectedCamera,
            screenPixelSize: RecordScreenPixelSize(width: 5120, height: 2880),
            existingTakeNumbers: [1],
            date: fixedDate,
            timeZone: utc,
            fileExists: { _ in true }
        )

        // Codable round-trip
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(RecordPlan.self, from: data)
        #expect(decoded == plan)

        // Live capture configuration mapping
        let config = try plan.liveCaptureConfiguration(
            createdAt: fixedDate,
            permissionPolicy: .checkOnly,
            operationTimeout: .seconds(10)
        )
        #expect(config.sessionDirectory == plan.sessionFolder)
        #expect(config.name == "Launch Demo")
        #expect(config.permissionPolicy == .checkOnly)
        #expect(config.operationTimeout == .seconds(10))
        #expect(config.cameraDeviceID == "cam-1")
        #expect(config.microphoneDeviceID == "mic-1")
        #expect(config.layoutID == "side-by-side")
        #expect(config.copyAttachments == true)
        #expect(config.attachments == plan.attachments)

        let cam = try #require(config.camera)
        #expect(cam.codec == .proRes)
        #expect(cam.width == 1920 && cam.height == 1080)
        #expect(cam.embeddedAudio?.content == .microphone)
        #expect(cam.embeddedAudio?.codec == .aac)
        #expect(cam.embeddedAudio?.duplicateOf == .microphone)

        let mic = try #require(config.microphone)
        #expect(mic.sampleRate == 48_000 && mic.channels == 1 && mic.fileName == "voice.wav")

        let scr = try #require(config.screen)
        #expect(scr.width == 3840 && scr.height == 2160)
        #expect(scr.codec == .hevc && scr.nominalFrameRate == 60)
        #expect(scr.colorSpace == .sRGB && scr.isVariableFrameRate == true)
        #expect(scr.embeddedAudio?.content == .systemAudio)

        let opts = try #require(config.screenOptions)
        #expect(opts.target == .application(bundleIdentifier: "com.apple.Keynote"))
        #expect(opts.maxLongEdgePixels == 3840)
        #expect(opts.frameRate == 60)
        #expect(opts.capturesSystemAudio == true)
    }

    @Test func liveCaptureConfigurationPreservesMicDeviceForCameraEmbeddedAudioAndStandaloneCases() throws {
        // 1. Camera + mic WITHOUT separateVoiceFile -> camera.embeddedAudio without duplicateOf,
        //    microphone == nil, and microphoneDeviceID preserved for the coordinator's mic backend.
        let camMicPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                sessionsFolder: baseFolder,
                name: "CamMicNoWAV"
            ),
            camera: connectedCamera,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )
        let camMicConfig = try camMicPlan.liveCaptureConfiguration(createdAt: fixedDate)
        #expect(camMicConfig.cameraDeviceID == "cam-1")
        #expect(camMicConfig.microphoneDeviceID == "mic-1")
        #expect(camMicConfig.microphone == nil)
        let embedded = try #require(camMicConfig.camera?.embeddedAudio)
        #expect(embedded.content == .microphone)
        #expect(embedded.codec == .aac)
        #expect(embedded.sampleRate == 48_000)
        #expect(embedded.channels == 1)
        #expect(embedded.duplicateOf == nil)

        // 2. Screen + mic with separateVoiceFile == false still configures standalone voice.wav.
        let screenMicPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                microphoneDeviceID: "mic-1",
                screen: .display(id: 2),
                systemAudio: false,
                separateVoiceFile: false,
                sessionsFolder: baseFolder,
                name: "ScreenMic"
            ),
            camera: nil,
            screenPixelSize: RecordScreenPixelSize(width: 1920, height: 1080),
            date: fixedDate,
            timeZone: utc
        )
        let screenMicConfig = try screenMicPlan.liveCaptureConfiguration(createdAt: fixedDate)
        #expect(screenMicConfig.camera == nil)
        #expect(screenMicConfig.screen != nil)
        #expect(screenMicConfig.microphone?.fileName == "voice.wav")
        #expect(screenMicConfig.microphoneDeviceID == "mic-1")

        // 3. Mic-only with separateVoiceFile == false still configures standalone voice.wav.
        let micOnlyPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                sessionsFolder: baseFolder,
                name: "MicOnly"
            ),
            camera: nil,
            screenPixelSize: nil,
            date: fixedDate,
            timeZone: utc
        )
        let micOnlyConfig = try micOnlyPlan.liveCaptureConfiguration(createdAt: fixedDate)
        #expect(micOnlyConfig.camera == nil)
        #expect(micOnlyConfig.screen == nil)
        #expect(micOnlyConfig.microphone?.fileName == "voice.wav")
        #expect(micOnlyConfig.microphoneDeviceID == "mic-1")
    }

    @Test func diskSpaceHelperRejectsMissingExternalVolumeAndQueriesTempDir() throws {
        let missingDrive = URL(fileURLWithPath: "/Volumes/NonexistentLUTTYDrive/Takes", isDirectory: true)
        #expect(RecordDiskSpace.isVolumeMissing(for: missingDrive) == true)
        #expect(RecordDiskSpace.availableBytes(near: missingDrive) == nil)

        let tempDir = FileManager.default.temporaryDirectory
        #expect(RecordDiskSpace.isVolumeMissing(for: tempDir) == false)
        let bytes = try #require(RecordDiskSpace.availableBytes(near: tempDir))
        #expect(bytes > 0)

        let nonExistentChildInTemp = tempDir.appendingPathComponent("Nonexistent-\(UUID().uuidString)/Sub", isDirectory: true)
        let childBytes = try #require(RecordDiskSpace.availableBytes(near: nonExistentChildInTemp))
        #expect(childBytes > 0)
    }

    @Test func screenChoiceApplicationCodableAndDisplayIDForwarding() throws {
        // Without displayID
        let legacyJSON = Data(#"{"kind":"application","bundleIdentifier":"com.apple.Keynote"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(RecordScreenChoice.self, from: legacyJSON)
        #expect(decodedLegacy == .application(bundleIdentifier: "com.apple.Keynote", displayID: nil))
        #expect(decodedLegacy.captureTarget == .application(bundleIdentifier: "com.apple.Keynote", displayID: nil))

        // With explicit secondary displayID
        let withDisplay = RecordScreenChoice.application(bundleIdentifier: "com.apple.Safari", displayID: 42)
        let encoded = try JSONEncoder().encode(withDisplay)
        let decoded = try JSONDecoder().decode(RecordScreenChoice.self, from: encoded)
        #expect(decoded == withDisplay)
        #expect(decoded.captureTarget == .application(bundleIdentifier: "com.apple.Safari", displayID: CGDirectDisplayID(42)))
    }

    @Test func liveCaptureConfigurationWiresBitrateGOPFragmentsAndBackpressure() throws {
        let settings = RecordPlanSettings(
            cameraDeviceID: "cam-1",
            screen: .display(id: 1),
            cameraCodec: .h264,
            screenCodec: .hevc,
            screenFrameRate: 60,
            sessionsFolder: baseFolder,
            name: "Encoder Wiring"
        )
        let plan = try RecordPlanner.plan(
            settings,
            camera: connectedCamera,
            screenPixelSize: RecordScreenPixelSize(width: 3840, height: 2160),
            date: fixedDate,
            timeZone: utc
        )
        let liveConfig = try plan.liveCaptureConfiguration(createdAt: fixedDate)

        let cam = try #require(liveConfig.camera)
        #expect(cam.averageBitRate == RecordPlanner.targetVideoBitRate(width: 1920, height: 1080, frameRate: 30, codec: .h264))
        #expect(cam.averageBitRate == 9_331_200)
        #expect(cam.maxKeyFrameIntervalSeconds == 2.0)
        #expect(cam.fragmentInterval == CMTime(value: 6, timescale: 1))
        #expect(cam.backpressurePolicy == .dropWhenNotReady)

        let scr = try #require(liveConfig.screen)
        #expect(scr.averageBitRate == RecordPlanner.targetVideoBitRate(width: 3840, height: 2160, frameRate: 60, codec: .hevc))
        #expect(scr.averageBitRate == 49_766_400)
        #expect(scr.maxKeyFrameIntervalSeconds == 2.0)
        #expect(scr.fragmentInterval == CMTime(value: 6, timescale: 1))
        #expect(scr.backpressurePolicy == .dropWhenNotReady)

        // Wave 3A live buffer capacity, dropOldestVideoFramesWhenFull, and YCbCr screen selection.
        #expect(liveConfig.videoBufferCapacity == RecordLiveCaptureConfiguration.liveVideoBufferCapacity)
        #expect(liveConfig.videoBufferCapacity == 3)
        #expect(liveConfig.audioBufferCapacity == 4096)
        #expect(liveConfig.dropOldestVideoFramesWhenFull == true)
        #expect(liveConfig.screenOptions?.preferYCbCrPixelFormat == true)

        // ProRes screen selects BGRA (preferYCbCrPixelFormat == false) to preserve 4:2:2 chroma.
        let proResScreenPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                screen: .display(id: 1),
                screenCodec: .proRes,
                sessionsFolder: baseFolder,
                name: "ProRes Screen"
            ),
            camera: nil,
            screenPixelSize: RecordScreenPixelSize(width: 1920, height: 1080),
            date: fixedDate,
            timeZone: utc
        )
        let proResLiveConfig = try proResScreenPlan.liveCaptureConfiguration(createdAt: fixedDate)
        #expect(proResLiveConfig.screenOptions?.preferYCbCrPixelFormat == false)

        // ProRes omits target averageBitRate.
        #expect(RecordPlanner.targetVideoBitRate(width: 1920, height: 1080, frameRate: 30, codec: .proRes) == nil)
    }

    @Test func resolvedVideoAndAudioSettingsCoverCodecs10BitNCLCAndChannelLayout() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("LuttyVideoSettings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        func makeDummyWriter(_ name: String) throws -> AVAssetWriter {
            try AVAssetWriter(outputURL: scratch.appendingPathComponent(name), fileType: .mov)
        }

        // 1. H.264 camera (.deviceNative without attachments -> Rec.709 NCLC fallback, HighAutoLevel, bitrate, 2s GOP decoupled from 6s fragment).
        let h264Config = RecordCaptureVideoConfig(
            width: 1920,
            height: 1080,
            codec: .h264,
            nominalFrameRate: 30,
            colorSpace: .deviceNative,
            fragmentInterval: CMTime(value: 6, timescale: 1),
            averageBitRate: 9_331_200,
            maxKeyFrameIntervalSeconds: 2.0
        )
        let h264Settings = RecordCaptureWriter.resolvedVideoSettings(
            for: h264Config,
            writer: try makeDummyWriter("h264.mov"),
            sourcePixelBuffer: nil
        )
        #expect(h264Settings[AVVideoCodecKey] as? AVVideoCodecType == .h264)
        let h264Compression = try #require(h264Settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        #expect(h264Compression[AVVideoAverageBitRateKey] as? Int == 9_331_200)
        #expect(h264Compression[AVVideoProfileLevelKey] as? String == AVVideoProfileLevelH264HighAutoLevel)
        #expect(h264Compression[AVVideoMaxKeyFrameIntervalDurationKey] as? Double == 2.0)
        let h264Color = try #require(h264Settings[AVVideoColorPropertiesKey] as? [String: String])
        #expect(h264Color[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(h264Color[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_709_2)
        #expect(h264Color[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_709_2)

        // 2. HEVC 8-bit screen (.sRGB -> IEC_sRGB on macOS 15+, ITU_R_709_2 on macOS 14).
        let hevc8Config = RecordCaptureVideoConfig(
            width: 1920,
            height: 1080,
            codec: .hevc,
            nominalFrameRate: 60,
            colorSpace: .sRGB,
            fragmentInterval: CMTime(value: 6, timescale: 1),
            averageBitRate: 12_441_600,
            maxKeyFrameIntervalSeconds: 2.0
        )
        let hevc8Result = RecordCaptureWriter.resolvedVideoSettingsAndColorProperties(
            for: hevc8Config,
            writer: try makeDummyWriter("hevc8.mov"),
            sourcePixelBuffer: nil
        )
        let hevc8Compression = try #require(hevc8Result.settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        #expect(hevc8Compression[AVVideoProfileLevelKey] as? String == (kVTProfileLevel_HEVC_Main_AutoLevel as String))
        #expect(hevc8Compression[AVVideoAverageBitRateKey] as? Int == 12_441_600)
        #expect(hevc8Compression[AVVideoMaxKeyFrameIntervalDurationKey] as? Double == 2.0)
        #expect(hevc8Result.colorProperties.bitDepth == 8)
        if #available(macOS 15.0, *) {
            #expect(hevc8Result.colorProperties.transferFunction == AVVideoTransferFunction_IEC_sRGB)
        } else {
            #expect(hevc8Result.colorProperties.transferFunction == AVVideoTransferFunction_ITU_R_709_2)
        }

        // 3. HEVC 10-bit pixel buffer (x420) -> Main10 profile + bitDepth == 10 + explicit HLG/BT.2020 NCLC.
        var tenBitPB: CVPixelBuffer?
        let pbStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            36,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            nil,
            &tenBitPB
        )
        try #require(pbStatus == kCVReturnSuccess)
        let x420Buffer = try #require(tenBitPB)
        CVBufferSetAttachment(x420Buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(x420Buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        CVBufferSetAttachment(x420Buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

        let hevc10Config = RecordCaptureVideoConfig(
            width: 64,
            height: 36,
            codec: .hevc,
            nominalFrameRate: 30,
            colorSpace: .deviceNative
        )
        let hevc10Result = RecordCaptureWriter.resolvedVideoSettingsAndColorProperties(
            for: hevc10Config,
            writer: try makeDummyWriter("hevc10.mov"),
            sourcePixelBuffer: x420Buffer
        )
        let hevc10Compression = try #require(hevc10Result.settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        #expect(hevc10Compression[AVVideoProfileLevelKey] as? String == (kVTProfileLevel_HEVC_Main10_AutoLevel as String))
        #expect(hevc10Result.colorProperties.bitDepth == 10)
        #expect(hevc10Result.colorProperties.colorPrimaries == AVVideoColorPrimaries_ITU_R_2020)
        #expect(hevc10Result.colorProperties.transferFunction == AVVideoTransferFunction_ITU_R_2100_HLG)
        #expect(hevc10Result.colorProperties.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_2020)

        // 4. ProRes omits AVVideoCompressionPropertiesKey but still sets explicit NCLC color properties.
        let proResConfig = RecordCaptureVideoConfig(
            width: 1920,
            height: 1080,
            codec: .proRes,
            colorSpace: .deviceNative,
            averageBitRate: 50_000_000
        )
        let proResSettings = RecordCaptureWriter.resolvedVideoSettings(
            for: proResConfig,
            writer: try makeDummyWriter("prores.mov"),
            sourcePixelBuffer: nil
        )
        #expect(proResSettings[AVVideoCodecKey] as? AVVideoCodecType == .proRes422)
        #expect(proResSettings[AVVideoCompressionPropertiesKey] == nil)
        #expect(proResSettings[AVVideoColorPropertiesKey] != nil)

        // 5. Embedded audio settings include explicit AVChannelLayoutKey.
        let aacAudioSettings = RecordCaptureWriter.resolvedAudioSettings(
            for: RecordCaptureEmbeddedAudioConfig(content: .systemAudio, codec: .aac, sampleRate: 48_000, channels: 2)
        )
        #expect(aacAudioSettings[AVChannelLayoutKey] as? Data == RecordAudioBufferExtractor.channelLayoutData(channelCount: 2))
    }

    @Test("Readiness consequence line formats take, rate, and remaining time (UX-109)")
    func readinessConsequenceLineFormatting() {
        let over10Hours = RecordReadinessSummary.consequenceLine(
            takeNumber: 1,
            estimatedBytesPerMinute: 55_000_000,
            minutesRemaining: 720
        )
        #expect(over10Hours.contains("Ready · Take 1"))
        #expect(over10Hours.contains("/min"))
        #expect(over10Hours.hasSuffix("Over 10 hours left"))

        let shortMinutes = RecordReadinessSummary.consequenceLine(
            takeNumber: 3,
            estimatedBytesPerMinute: 120_000_000,
            minutesRemaining: 42
        )
        #expect(shortMinutes.contains("Ready · Take 3"))
        #expect(shortMinutes.hasSuffix("42 min left"))
    }

    @Test("Authorization status uses unified Not yet allowed label (UX-110)")
    func unifiedAuthorizationStatusLabels() {
        #expect(RecordCaptureAuthorizationStatus.notDetermined.displayTitle == "Not yet allowed")
        #expect(RecordCaptureAuthorizationStatus.authorized.displayTitle == "Allowed")
        #expect(RecordCaptureAuthorizationStatus.denied.displayTitle == "Denied")
        #expect(RecordCaptureAuthorizationStatus.restricted.displayTitle == "Restricted")
    }

    @Test("Multi-channel microphone routing and per-device HDR flow into plan and capture config (UX-290)")
    func multiChannelMicAndHDRPlanning() throws {
        let monoDevice = RecordCaptureDeviceDescriptor(
            id: "mic-mono",
            name: "Built-in Mic",
            kind: .microphone,
            inputChannelCount: 1
        )
        let dualDevice = RecordCaptureDeviceDescriptor(
            id: "mic-dual",
            name: "USB Audio Interface",
            kind: .microphone,
            inputChannelCount: 2
        )
        #expect(monoDevice.supportsMultiChannelRouting == false)
        #expect(dualDevice.supportsMultiChannelRouting == true)

        let hdrCamera = RecordCaptureDeviceDescriptor(
            id: "cam-hdr",
            name: "Continuity Camera",
            kind: .camera,
            activeWidth: 1920,
            activeHeight: 1080,
            activeFrameRate: 30,
            supportsHDR: true
        )
        #expect(hdrCamera.supportsHDR == true)

        // Stereo mic + HDR On
        let stereoSettings = RecordPlanSettings(
            cameraDeviceID: hdrCamera.id,
            microphoneDeviceID: dualDevice.id,
            separateVoiceFile: true,
            microphoneChannelMode: .stereo,
            cameraHDR: true
        )
        let stereoPlan = try RecordPlanner.plan(stereoSettings, camera: hdrCamera)
        let stereoConfig = try stereoPlan.liveCaptureConfiguration()
        #expect(stereoConfig.camera?.preferHDR == true)
        #expect(stereoConfig.camera?.embeddedAudio?.channels == 2)
        #expect(stereoConfig.microphone?.channels == 2)
        #expect(stereoConfig.microphone?.selectedInputChannel == nil)
        let stereoVoice = try #require(stereoPlan.files.first { $0.kind == .microphone })
        #expect(stereoVoice.audioDescription?.contains("stereo") == true)

        // Input 2 isolated mono + default HDR Off
        let input2Settings = RecordPlanSettings(
            cameraDeviceID: hdrCamera.id,
            microphoneDeviceID: dualDevice.id,
            separateVoiceFile: true,
            microphoneChannelMode: .input2
        )
        let input2Plan = try RecordPlanner.plan(input2Settings, camera: hdrCamera)
        let input2Config = try input2Plan.liveCaptureConfiguration()
        #expect(input2Config.camera?.preferHDR == false)
        #expect(input2Config.microphone?.channels == 1)
        #expect(input2Config.microphone?.selectedInputChannel == 1)
    }

    @Test("Camera + mic embedded audio preserves Input 1 / Input 2 channel isolation when separateVoiceFile is false")
    func cameraEmbeddedMicPreservesSelectedInputChannel() throws {
        let dualDevice = RecordCaptureDeviceDescriptor(
            id: "mic-dual",
            name: "USB Audio Interface",
            kind: .microphone,
            inputChannelCount: 2
        )

        let cases: [(RecordMicrophoneChannelMode, Int?, Int)] = [
            (.input1, 0, 1),
            (.input2, 1, 1),
            (.monoMix, nil, 1),
            (.stereo, nil, 2),
        ]

        for (mode, expectedChannel, expectedOutputChannels) in cases {
            let settings = RecordPlanSettings(
                cameraDeviceID: connectedCamera.id,
                microphoneDeviceID: dualDevice.id,
                separateVoiceFile: false,
                sessionsFolder: baseFolder,
                name: "Embedded Mic Channel \(mode.rawValue)",
                microphoneChannelMode: mode
            )
            let plan = try RecordPlanner.plan(
                settings,
                camera: connectedCamera,
                screenPixelSize: nil,
                date: fixedDate,
                timeZone: utc
            )
            let config = try plan.liveCaptureConfiguration(createdAt: fixedDate)
            #expect(config.microphone == nil)
            #expect(config.camera?.embeddedAudio?.channels == expectedOutputChannels)
            #expect(config.microphoneSelectedInputChannel == expectedChannel)

            let validated = try RecordLiveCaptureCoordinator.validateConfiguration(config)
            let micBackend = try #require(validated.microphoneBackendConfig)
            #expect(micBackend.channels == expectedOutputChannels)
            #expect(micBackend.selectedInputChannel == expectedChannel)
        }
    }

    @Test("Camera format scorer defaults to 8-bit SDR and selects 10-bit when preferHDR is true (UX-290)")
    func cameraFormatScorerHDRPreference() {
        let candidates = [
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 15,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                minFrameRate: 15,
                maxFrameRate: 30
            ),
        ]
        #expect(RecordCameraFormatScorer.selectBestNativeFormat(from: candidates, preferHDR: false) == 0)
        #expect(RecordCameraFormatScorer.selectBestNativeFormat(from: candidates, preferHDR: true) == 1)
        #expect(RecordCameraFormatScorer.selectBestMatchingFormat(
            from: candidates,
            targetWidth: 1920,
            targetHeight: 1080,
            targetFrameRate: 30,
            preferHDR: false
        ) == 0)
        #expect(RecordCameraFormatScorer.selectBestMatchingFormat(
            from: candidates,
            targetWidth: 1920,
            targetHeight: 1080,
            targetFrameRate: 30,
            preferHDR: true
        ) == 1)
    }
}
