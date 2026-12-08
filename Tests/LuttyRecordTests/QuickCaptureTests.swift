import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import os
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct QuickCaptureTests {
    private let baseFolder = URL(fileURLWithPath: "/tmp/LuttyQuickCaptureTests", isDirectory: true)
    private let fixedDate = Date(timeIntervalSince1970: 1_796_398_200) // 2026-12-04T15:30:00Z
    private let utc = TimeZone(secondsFromGMT: 0)!

    private let builtInCamera = RecordCaptureDeviceDescriptor(
        id: "cam-builtin",
        name: "FaceTime HD Camera",
        kind: .camera,
        isDefault: true,
        isConnected: true,
        activeWidth: 1920,
        activeHeight: 1080,
        activeFrameRate: 30
    )

    private let externalCamera = RecordCaptureDeviceDescriptor(
        id: "cam-usb",
        name: "Sony ZV-E10",
        kind: .camera,
        isDefault: false,
        isConnected: true,
        isExternal: true,
        activeWidth: 3840,
        activeHeight: 2160,
        activeFrameRate: 30
    )

    private let builtInMic = RecordCaptureDeviceDescriptor(
        id: "mic-builtin",
        name: "MacBook Pro Microphone",
        kind: .microphone,
        isDefault: true,
        isConnected: true
    )

    private let usbMic = RecordCaptureDeviceDescriptor(
        id: "mic-usb",
        name: "Shure MV7",
        kind: .microphone,
        isDefault: false,
        isConnected: true,
        isExternal: true
    )

    private let mainDisplay = RecordScreenDisplayDescriptor(
        displayID: 1,
        widthPoints: 1728,
        heightPoints: 1117,
        pointPixelScale: 2.0,
        isMain: true,
        name: "Built-in Display",
        frame: CGRect(x: 0, y: 0, width: 1728, height: 1117)
    )

    private let secondaryDisplay = RecordScreenDisplayDescriptor(
        displayID: 2,
        widthPoints: 2560,
        heightPoints: 1440,
        pointPixelScale: 2.0,
        isMain: false,
        name: "Studio Display",
        frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440)
    )

    private let terminalWindow = RecordScreenWindowDescriptor(
        windowID: 401,
        title: "zsh — lutty",
        ownerName: "Terminal",
        ownerBundleIdentifier: "com.apple.Terminal",
        ownerProcessID: 1234,
        frame: CGRect(x: 100, y: 100, width: 1200, height: 800),
        isOnScreen: true,
        isActive: true
    )

    private let safariWindow = RecordScreenWindowDescriptor(
        windowID: 402,
        title: "Documentation",
        ownerName: "Safari",
        ownerBundleIdentifier: "com.apple.Safari",
        ownerProcessID: 5678,
        frame: CGRect(x: 1800, y: 100, width: 1400, height: 900),
        isOnScreen: true,
        isActive: false
    )

    // MARK: - Mode & Enum Contracts

    @Test func modeAndMenuBarEnumContracts() {
        #expect(QuickCaptureMode.last.displayTitle == "Record 'til Stop")
        #expect(QuickCaptureMode.desktop.displayTitle == "Record Desktop")
        #expect(QuickCaptureMode.all.displayTitle == "Record All Sources")
        #expect(QuickCaptureMode.frontmostWindow.displayTitle == "Record Frontmost Window")

        #expect(QuickCaptureMode.last.cliName == "last")
        #expect(QuickCaptureMode.desktop.cliName == "desktop")
        #expect(QuickCaptureMode.all.cliName == "all")
        #expect(QuickCaptureMode.frontmostWindow.cliName == "window")

        #expect(QuickCaptureMode(cliName: "last") == .last)
        #expect(QuickCaptureMode(cliName: "DESKTOP") == .desktop)
        #expect(QuickCaptureMode(cliName: "all") == .all)
        #expect(QuickCaptureMode(cliName: "window") == .frontmostWindow)
        #expect(QuickCaptureMode(cliName: "frontmostWindow") == .frontmostWindow)
        #expect(QuickCaptureMode(cliName: "unknown") == nil)

        for action in MenuBarAfterCaptureAction.allCases {
            #expect(!action.displayTitle.isEmpty)
        }
        for action in MenuBarDropAction.allCases {
            #expect(!action.displayTitle.isEmpty)
        }
        for action in MenuBarOptionClickAction.allCases {
            #expect(!action.displayTitle.isEmpty)
        }
    }

    // MARK: - .last ("Record 'til Stop")

    @Test func lastModeResolvesValidSavedDevicesWithoutGaps() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: externalCamera.id,
            microphoneDeviceID: usbMic.id,
            screen: .display(id: 2),
            systemAudio: true,
            separateVoiceFile: true,
            sessionsFolder: baseFolder,
            name: "Demo Session"
        )
        let env = QuickCaptureEnvironment(
            cameras: [builtInCamera, externalCamera],
            microphones: [builtInMic, usbMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay, secondaryDisplay]),
            existingTakeNumbers: [1, 2],
            date: fixedDate,
            timeZone: utc
        )

        let resolution = try QuickCaptureResolver.resolve(
            mode: .last,
            savedSettings: saved,
            environment: env
        ).get()

        #expect(resolution.mode == .last)
        #expect(resolution.camera == externalCamera)
        #expect(resolution.microphone == usbMic)
        #expect(resolution.screenDisplay == secondaryDisplay)
        #expect(resolution.screenWindow == nil)
        #expect(resolution.gaps.isEmpty)
        #expect(resolution.settings == saved)
        #expect(resolution.plan.nextTakeNumber == 3)
        #expect(resolution.plan.files.map(\.fileName) == ["camera.mov", "screen.mov", "voice.wav"])
        #expect(resolution.summary.contains(externalCamera.name))
        #expect(resolution.summary.contains(secondaryDisplay.name))
        #expect(resolution.summary.contains(usbMic.name))
    }

    @Test func lastModeDropsUnpluggedCameraWithGapAndNeverSilentlySubstitutes() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: externalCamera.id,
            microphoneDeviceID: builtInMic.id,
            screen: .display(id: 1),
            sessionsFolder: baseFolder,
            name: "Lesson"
        )
        // Another camera (builtInCamera) IS connected, but the saved externalCamera is unplugged.
        let env = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )

        let resolution = try QuickCaptureResolver.resolve(
            mode: .last,
            savedSettings: saved,
            environment: env
        ).get()

        #expect(resolution.camera == nil)
        #expect(resolution.settings.cameraDeviceID == nil)
        #expect(resolution.screenDisplay == mainDisplay)
        #expect(resolution.microphone == builtInMic)
        #expect(resolution.gaps.count == 1)
        #expect(resolution.gaps[0].stream == .camera)
        #expect(resolution.gaps[0].requestedID == externalCamera.id)
        #expect(resolution.plan.files.map(\.kind) == [.screen, .microphone])

        let availability = QuickCaptureResolver.availability(
            mode: .last,
            savedSettings: saved,
            environment: env
        )
        #expect(availability.isAvailable)
        #expect(availability.disabledReason == nil)
        #expect(availability.gaps == resolution.gaps)
    }

    @Test func lastModeFailsWhenAllSavedDevicesAreUnplugged() {
        let saved = RecordPlanSettings(
            cameraDeviceID: externalCamera.id,
            microphoneDeviceID: usbMic.id,
            screen: .display(id: 2),
            sessionsFolder: baseFolder,
            name: "Unplugged"
        )
        let env = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )

        let result = QuickCaptureResolver.resolve(mode: .last, savedSettings: saved, environment: env)
        guard case let .failure(failure) = result else {
            Issue.record("Expected .last to fail when every saved device is unplugged")
            return
        }
        guard case let .noSourcesAvailable(message) = failure else {
            Issue.record("Expected .noSourcesAvailable, got \(failure)")
            return
        }
        #expect(!message.isEmpty)

        let availability = QuickCaptureResolver.availability(mode: .last, savedSettings: saved, environment: env)
        #expect(!availability.isAvailable)
        #expect(availability.disabledReason == message)
        #expect(availability.summary == nil)
    }

    // MARK: - .desktop ("Record Desktop")

    @Test func desktopModeSelectsMainDisplayClearsCameraAndPicksDefaultMic() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: builtInCamera.id,
            microphoneDeviceID: nil,
            screen: .display(id: 2),
            sessionsFolder: baseFolder,
            name: "Screencast"
        )
        // Place secondary display first to verify `isMain` selection rather than first-element fallback.
        let env = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [usbMic, builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [secondaryDisplay, mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )

        let resolution = try QuickCaptureResolver.resolve(
            mode: .desktop,
            savedSettings: saved,
            environment: env
        ).get()

        #expect(resolution.camera == nil)
        #expect(resolution.settings.cameraDeviceID == nil)
        #expect(resolution.screenDisplay == mainDisplay)
        #expect(resolution.settings.screen == .display(id: 1))
        #expect(resolution.microphone == builtInMic)
        #expect(resolution.settings.microphoneDeviceID == builtInMic.id)
        #expect(resolution.gaps.isEmpty)
    }

    @Test func desktopModeSucceedsScreenOnlyWithoutMicrophoneAndFailsOnMissingDisplayOrDeniedPermission() throws {
        let saved = RecordPlanSettings(sessionsFolder: baseFolder, name: "Screen Only")

        let noMicEnv = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )
        let screenOnly = try QuickCaptureResolver.resolve(
            mode: .desktop,
            savedSettings: saved,
            environment: noMicEnv
        ).get()
        #expect(screenOnly.screenDisplay == mainDisplay)
        #expect(screenOnly.microphone == nil)
        #expect(screenOnly.gaps.isEmpty)
        #expect(screenOnly.plan.files.map(\.kind) == [.screen])

        let noDisplayEnv = QuickCaptureEnvironment(
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: []),
            permissions: QuickCapturePermissions(screen: .authorized),
            date: fixedDate,
            timeZone: utc
        )
        #expect(
            QuickCaptureResolver.resolve(mode: .desktop, savedSettings: saved, environment: noDisplayEnv)
                == .failure(.noSourcesAvailable("no display found"))
        )

        let deniedScreenEnv = QuickCaptureEnvironment(
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            permissions: QuickCapturePermissions(screen: .denied),
            date: fixedDate,
            timeZone: utc
        )
        #expect(
            QuickCaptureResolver.resolve(mode: .desktop, savedSettings: saved, environment: deniedScreenEnv)
                == .failure(.permissionRequired("Screen Recording permission required"))
        )
    }

    // MARK: - .all ("Record All Sources")

    @Test func allModeResolvesCameraDisplayAndMicAndReportsCameraGapWhenMissing() throws {
        let saved = RecordPlanSettings(sessionsFolder: baseFolder, name: "Studio")
        let fullEnv = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [secondaryDisplay, mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )

        let fullResolution = try QuickCaptureResolver.resolve(
            mode: .all,
            savedSettings: saved,
            environment: fullEnv
        ).get()
        #expect(fullResolution.camera == builtInCamera)
        #expect(fullResolution.screenDisplay == mainDisplay)
        #expect(fullResolution.microphone == builtInMic)
        #expect(fullResolution.gaps.isEmpty)

        // When no camera is connected, .all records display + mic and reports a camera gap.
        let noCameraEnv = QuickCaptureEnvironment(
            cameras: [],
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )
        let partialResolution = try QuickCaptureResolver.resolve(
            mode: .all,
            savedSettings: saved,
            environment: noCameraEnv
        ).get()
        #expect(partialResolution.camera == nil)
        #expect(partialResolution.screenDisplay == mainDisplay)
        #expect(partialResolution.microphone == builtInMic)
        #expect(partialResolution.gaps.count == 1)
        #expect(partialResolution.gaps[0].stream == .camera)
        #expect(partialResolution.gaps[0].message == "no camera found")

        let emptyEnv = QuickCaptureEnvironment(date: fixedDate, timeZone: utc)
        guard case .failure(.noSourcesAvailable) = QuickCaptureResolver.resolve(
            mode: .all,
            savedSettings: saved,
            environment: emptyEnv
        ) else {
            Issue.record("Expected .all with zero sources to fail with .noSourcesAvailable")
            return
        }
    }

    // MARK: - .frontmostWindow ("Record Frontmost Window")

    @Test func frontmostWindowModeMatchesExplicitWindowIDAndFailsWhenMissing() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: builtInCamera.id,
            sessionsFolder: baseFolder,
            name: "Window Demo"
        )
        let env = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(
                displays: [mainDisplay, secondaryDisplay],
                windows: [terminalWindow, safariWindow]
            ),
            frontmostWindowID: safariWindow.windowID,
            date: fixedDate,
            timeZone: utc
        )

        let resolution = try QuickCaptureResolver.resolve(
            mode: .frontmostWindow,
            savedSettings: saved,
            environment: env
        ).get()

        #expect(resolution.camera == nil)
        #expect(resolution.screenWindow == safariWindow)
        #expect(resolution.settings.screen == .window(id: UInt32(safariWindow.windowID)))
        #expect(resolution.microphone == builtInMic)
        #expect(resolution.gaps.isEmpty)

        let missingWindowEnv = QuickCaptureEnvironment(
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(
                displays: [mainDisplay],
                windows: [terminalWindow]
            ),
            frontmostWindowID: 9999,
            date: fixedDate,
            timeZone: utc
        )
        #expect(
            QuickCaptureResolver.resolve(mode: .frontmostWindow, savedSettings: saved, environment: missingWindowEnv)
                == .failure(.noSourcesAvailable("no shareable window found"))
        )
    }

    // MARK: - Parity & Overrides

    @Test func quickCaptureProducesIdenticalRecordPlanToRecordPlanner() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: builtInCamera.id,
            microphoneDeviceID: builtInMic.id,
            screen: .display(id: 1),
            systemAudio: true,
            separateVoiceFile: true,
            cameraCodec: .hevc,
            screenCodec: .h264,
            screenFrameRate: 60,
            backgroundPath: "/tmp/bg.png",
            contentPaths: ["/tmp/slide1.png"],
            sessionsFolder: baseFolder,
            name: "Parity Session"
        )
        let existingPaths: Set<String> = ["/tmp/bg.png", "/tmp/slide1.png"]
        let env = QuickCaptureEnvironment(
            cameras: [builtInCamera],
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            existingTakeNumbers: [1, 2, 3],
            date: fixedDate,
            timeZone: utc
        )

        let resolution = try QuickCaptureResolver.resolve(
            mode: .last,
            savedSettings: saved,
            environment: env,
            fileExists: { existingPaths.contains($0.path) }
        ).get()

        let directPlan = try RecordPlanner.plan(
            resolution.settings,
            camera: resolution.camera,
            screenPixelSize: mainDisplay.nativePixelSize,
            existingTakeNumbers: env.existingTakeNumbers,
            date: env.date,
            timeZone: env.timeZone,
            fileExists: { existingPaths.contains($0) }
        )

        #expect(resolution.plan == directPlan)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(resolution.plan) == encoder.encode(directPlan))
    }

    @Test func folderAndNameOverridesApplyWithoutMutatingNonEmptyDefaults() throws {
        let customFolder = URL(fileURLWithPath: "/tmp/CustomQuickCaptures", isDirectory: true)
        let saved = RecordPlanSettings(
            sessionsFolder: baseFolder,
            name: "Original Name"
        )
        let env = QuickCaptureEnvironment(
            microphones: [builtInMic],
            screenTargets: RecordScreenShareableTargets(displays: [mainDisplay]),
            date: fixedDate,
            timeZone: utc
        )

        let overridden = try QuickCaptureResolver.resolve(
            mode: .desktop,
            savedSettings: saved,
            environment: env,
            folderOverride: customFolder,
            nameOverride: "  Live Walkthrough  "
        ).get()

        #expect(overridden.settings.sessionsFolder == customFolder)
        #expect(overridden.settings.name == "Live Walkthrough")
        #expect(overridden.plan.name == "Live Walkthrough")
        #expect(overridden.plan.sessionFolder.deletingLastPathComponent() == customFolder)

        let whitespaceIgnored = try QuickCaptureResolver.resolve(
            mode: .desktop,
            savedSettings: saved,
            environment: env,
            folderOverride: nil,
            nameOverride: "   "
        ).get()
        #expect(whitespaceIgnored.settings.name == "Original Name")
        #expect(whitespaceIgnored.settings.sessionsFolder == baseFolder)
    }

    // MARK: - Live Coordinator Microphone Mute

    @Test func liveCaptureCoordinatorMicrophoneMuteTogglesAndSilencesAudioPipeline() async throws {
        let coordinator = RecordLiveCaptureCoordinator()
        #expect(!coordinator.isMicrophoneMuted)
        coordinator.setMicrophoneMuted(true)
        #expect(coordinator.isMicrophoneMuted)
        coordinator.setMicrophoneMuted(false)
        #expect(!coordinator.isMicrophoneMuted)

        // Verify live audio samples and audio meters are zeroed while muted and restored on unmute.
        let micBackend = MuteTestMicrophoneBackend()
        let sinkBox = OSAllocatedUnfairLock<MuteTestSampleSink?>(initialState: nil)
        let meterReadings = OSAllocatedUnfairLock<[RecordAudioMeterReading]>(initialState: [])

        let liveCoordinator = RecordLiveCaptureCoordinator(
            authorizer: MuteTestAuthorizer(),
            avBackendFactory: MuteTestAVBackendFactory(microphoneBackend: micBackend),
            hostClock: MuteTestHostClock(CMTime(value: 1_000_000_000, timescale: 1_000_000_000)),
            sinkFactory: { config in
                let sink = try MuteTestSampleSink(config: config)
                sinkBox.withLock { $0 = sink }
                return sink
            }
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-quick-capture-mute-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = RecordLiveCaptureConfiguration(
            sessionDirectory: tempDir,
            name: "Mute Check",
            createSessionDirectory: false,
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            microphoneDeviceID: "mic-test",
            permissionPolicy: .checkOnly
        )

        try await liveCoordinator.start(
            configuration: config,
            onAudioLevel: { source, reading in
                if source == .microphone {
                    meterReadings.withLock { $0.append(reading) }
                }
            }
        )

        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let loudBuffer1 = try makeConstantBuffer(format: format, frameCount: 480, value: 0.5)
        let loudBuffer2 = try makeConstantBuffer(format: format, frameCount: 480, value: 0.5)

        // Emit first buffer while muted.
        liveCoordinator.setMicrophoneMuted(true)
        #expect(liveCoordinator.isMicrophoneMuted)
        micBackend.emit(buffer: loudBuffer1, pts: CMTime(value: 1_100_000_000, timescale: 1_000_000_000))

        // Wait briefly for the first sample to land in the sink before unmuting for the second sample.
        let sink = try #require(sinkBox.withLock { $0 })
        try await waitUntil { sink.recordedPeaks.count >= 1 }

        // Emit second buffer contiguous with the first (480 frames @ 48 kHz = 10 ms) while unmuted.
        liveCoordinator.setMicrophoneMuted(false)
        #expect(!liveCoordinator.isMicrophoneMuted)
        micBackend.emit(buffer: loudBuffer2, pts: CMTime(value: 1_110_000_000, timescale: 1_000_000_000))
        try await waitUntil { sink.recordedPeaks.count >= 2 }

        _ = try await liveCoordinator.stop()

        let peaks = sink.recordedPeaks
        #expect(peaks.count == 2)
        #expect(peaks[0] == 0.0)
        #expect(peaks[1] > 0.4)

        let meters = meterReadings.withLock { $0 }
        #expect(meters.count >= 2)
        #expect(meters[0].peakLinear == 0.0)
        #expect(meters[1].peakLinear > 0.4)
    }

    // MARK: - Private Synthetic Mute Test Doubles

    private func makeConstantBuffer(
        format: AVAudioFormat,
        frameCount: AVAudioFrameCount,
        value: Float
    ) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channelData = try #require(buffer.floatChannelData)
        for ch in 0..<Int(format.channelCount) {
            for frame in 0..<Int(frameCount) {
                channelData[ch][frame] = value
            }
        }
        return buffer
    }

    private func waitUntil(
        timeoutNanoseconds: UInt64 = 2_000_000_000,
        condition: @Sendable () -> Bool
    ) async throws {
        let start = DispatchTime.now().uptimeNanoseconds
        while !condition() {
            if DispatchTime.now().uptimeNanoseconds - start > timeoutNanoseconds {
                Issue.record("Timed out waiting for synthetic audio sample ingestion")
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

private struct MuteTestAuthorizer: RecordCapturePermissionAuthorizer {
    func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
        .authorized
    }

    func requestAccess(for stream: RecordStreamKind) async -> Bool {
        true
    }
}

private struct MuteTestHostClock: RecordCaptureHostClock {
    let time: CMTime
    init(_ time: CMTime) { self.time = time }
    func now() -> CMTime { time }
}

private final class MuteTestMicrophoneBackend: RecordCaptureStreamBackend, @unchecked Sendable {
    let streamKind: RecordStreamKind = .microphone
    let resolvedDeviceMetadata: RecordDeviceMetadata? = RecordDeviceMetadata(
        deviceID: "mic-test",
        displayName: "Test Mic"
    )
    private let handlerLock = OSAllocatedUnfairLock<(@Sendable (RecordCaptureStreamEvent) -> Void)?>(initialState: nil)

    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
        handlerLock.withLock { $0 = onEvent }
    }

    func start() async throws {}
    func stop() async {}

    func emit(buffer: AVAudioPCMBuffer, pts: CMTime) {
        let handler = handlerLock.withLock { $0 }
        handler?(.audioBuffer(buffer: buffer, presentationTime: pts, clockMapper: nil))
    }
}

private struct MuteTestAVBackendFactory: RecordCaptureBackendFactory {
    let microphoneBackend: MuteTestMicrophoneBackend

    func makeCameraBackend(
        deviceID: String?,
        config: RecordCaptureVideoConfig
    ) throws -> any RecordCaptureStreamBackend {
        throw RecordCaptureAdapterError.invalidConfiguration("Camera not configured in mute test")
    }

    func makeMicrophoneBackend(
        deviceID: String?,
        config: RecordCaptureAudioConfig
    ) throws -> any RecordCaptureStreamBackend {
        microphoneBackend
    }
}

private final class MuteTestSampleSink: RecordCaptureSampleSink, @unchecked Sendable {
    let takeDirectory: URL
    let takeNumber: Int = 1
    let clock: RecordClock

    private let state: OSAllocatedUnfairLock<(session: RecordSession, peaks: [Float])>

    init(config: RecordCaptureConfiguration) throws {
        self.takeDirectory = config.sessionDirectory.appendingPathComponent("Take 1", isDirectory: true)
        self.clock = try RecordClock(kind: config.clockKind, origin: config.originTime)
        let mic = config.microphone.map { cfg in
            RecordStream(
                kind: .microphone,
                status: .pending,
                writerOutcome: .absent,
                container: .wav,
                timing: .missingFirstSample(),
                audio: RecordAudioMetadata(
                    content: .microphone,
                    codec: .pcm,
                    sampleRate: cfg.sampleRate,
                    channels: cfg.channels
                )
            )
        }
        let session = try RecordSession(
            id: config.id,
            name: config.name,
            takeNumber: 1,
            status: .inProgress,
            clock: self.clock,
            streams: RecordStreams(camera: nil, microphone: mic, screen: nil)
        )
        self.state = OSAllocatedUnfairLock(initialState: (session: session, peaks: []))
    }

    var recordedPeaks: [Float] {
        state.withLock { $0.peaks }
    }

    func currentSession() async -> RecordSession {
        state.withLock { $0.session }
    }

    func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {}

    func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
        let reading = RecordAudioLevelMeter.measure(sample.buffer, at: 0)
        state.withLock { $0.peaks.append(reading.peakLinear) }
    }

    func interruptStream(
        _ kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        at time: CMTime?,
        detail: String?
    ) async throws {}

    func finish(
        at stopTime: CMTime?,
        interruption takeInterruption: RecordInterruption?
    ) async throws -> RecordSession {
        state.withLock { $0.session }
    }

    func abandon() async {}
}
