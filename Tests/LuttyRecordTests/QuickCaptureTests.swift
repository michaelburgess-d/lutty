import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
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

    private func environment(
        cameras: [RecordCaptureDeviceDescriptor] = [],
        microphones: [RecordCaptureDeviceDescriptor] = [],
        displays: [RecordScreenDisplayDescriptor] = [],
        windows: [RecordScreenWindowDescriptor] = [],
        permissions: QuickCapturePermissions = QuickCapturePermissions(),
        frontmostWindowID: CGWindowID? = nil,
        existingTakeNumbers: [Int] = []
    ) -> QuickCaptureEnvironment {
        QuickCaptureEnvironment(
            cameras: cameras,
            microphones: microphones,
            screenTargets: RecordScreenShareableTargets(displays: displays, windows: windows),
            permissions: permissions,
            frontmostWindowID: frontmostWindowID,
            existingTakeNumbers: existingTakeNumbers,
            date: fixedDate,
            timeZone: utc
        )
    }

    @Test("The last setup records only with everything it chose, and never swaps in another device, window or screen")
    func chosenSourcesAreFoundAgainOrNothingRecords() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: externalCamera.id,
            microphoneDeviceID: usbMic.id,
            screen: .display(id: 2),
            systemAudio: true,
            separateVoiceFile: true,
            sessionsFolder: baseFolder,
            name: "Lesson"
        )

        let everything = try QuickCaptureResolver.resolve(mode: .last, savedSettings: saved, environment: environment(
            cameras: [builtInCamera, externalCamera], microphones: [builtInMic, usbMic],
            displays: [mainDisplay, secondaryDisplay], existingTakeNumbers: [1, 2]
        )).get()
        #expect(everything.settings == saved)
        #expect(everything.camera == externalCamera)
        #expect(everything.microphone == usbMic)
        #expect(everything.screenDisplay == secondaryDisplay)
        #expect(everything.gaps.isEmpty)
        #expect(everything.plan.nextTakeNumber == 3)
        #expect(everything.plan.files.map(\.fileName) == ["camera.mov", "screen.mov", "voice.wav"])

        // The saved camera is gone and another one is connected.
        let noCamera = environment(cameras: [builtInCamera], microphones: [builtInMic, usbMic],
                                   displays: [mainDisplay, secondaryDisplay])
        guard case let .failure(failure) = QuickCaptureResolver.resolve(mode: .last, savedSettings: saved, environment: noCamera),
              case let .sourceMissing(gaps) = failure else {
            Issue.record("Expected the missing camera to stop the recording")
            return
        }
        #expect(gaps.map(\.stream) == [.camera])
        #expect(gaps.map(\.requestedID) == [externalCamera.id])
        let shown = CaptureStartFailure.quickCapture(
            failure, mode: .last, permissions: QuickCapturePermissions(), names: [externalCamera.id: "Sony ZV-E10"])
        #expect(shown == CaptureStartFailure(message: "Sony ZV-E10 isn’t connected.", nextStep: .chooseSources))

        // The other modes don't swap a chosen microphone, or a chosen window for the whole desktop, either.
        var closedWindow = saved
        closedWindow.screen = .window(id: 999)
        let builtInOnly = environment(cameras: [externalCamera], microphones: [builtInMic], displays: [mainDisplay],
                                      windows: [safariWindow])
        let all = try QuickCaptureResolver.resolve(mode: .all, savedSettings: closedWindow, environment: builtInOnly).get()
        #expect(all.settings.screen == nil && all.settings.microphoneDeviceID == nil && all.camera == externalCamera)
        #expect(all.gaps.map(\.requestedID) == ["window:999", usbMic.id])
        let desktop = try QuickCaptureResolver.resolve(mode: .desktop, savedSettings: saved, environment: builtInOnly).get()
        #expect(desktop.microphone == nil && desktop.gaps.map(\.requestedID) == [usbMic.id])

        // A window keeps its number only within its own app. Otherwise one window with its title is the same window.
        func reopened(_ id: CGWindowID, title: String = "Documentation") -> RecordScreenWindowDescriptor {
            RecordScreenWindowDescriptor(windowID: id, title: title, ownerBundleIdentifier: "com.apple.Safari")
        }
        func find(_ id: CGWindowID, _ windows: [RecordScreenWindowDescriptor]) -> CGWindowID? {
            ChosenWindow.find(id, ownerBundleIdentifier: "com.apple.Safari", title: "Documentation", in: windows)
        }
        #expect(find(402, [terminalWindow, reopened(402, title: "Another page")]) == 402)
        #expect(find(401, [terminalWindow, safariWindow]) == 402)
        #expect(find(401, [terminalWindow]) == nil)
        #expect(find(7, [reopened(8), reopened(9)]) == nil)

        // Nothing saved is left, so nothing records, although other devices are connected.
        let nothingLeft = environment(cameras: [builtInCamera], microphones: [builtInMic], displays: [mainDisplay])
        guard case let .failure(.sourceMissing(everythingMissing)) = QuickCaptureResolver.resolve(
            mode: .last, savedSettings: saved, environment: nothingLeft
        ) else {
            Issue.record("Expected no sources to be available")
            return
        }
        #expect(everythingMissing.map(\.stream) == [.camera, .microphone, .screen])
        let unavailable = QuickCaptureResolver.availability(mode: .last, savedSettings: saved, environment: nothingLeft)
        #expect(!unavailable.isAvailable)
        #expect(unavailable.disabledReason?.isEmpty == false)
        #expect(unavailable.summary == nil)
    }

    @Test("Desktop, window and all-sources modes pick what they name and leave the rest alone")
    func desktopModeSelectsMainDisplayClearsCameraAndPicksDefaultMic() throws {
        let saved = RecordPlanSettings(
            cameraDeviceID: builtInCamera.id,
            microphoneDeviceID: nil,
            screen: .display(id: 2),
            sessionsFolder: baseFolder,
            name: "Screencast"
        )
        func resolve(
            _ mode: QuickCaptureMode, _ environment: QuickCaptureEnvironment
        ) -> Result<QuickCaptureResolution, QuickCaptureFailure> {
            QuickCaptureResolver.resolve(mode: mode, savedSettings: saved, environment: environment)
        }

        // Neither main device comes first in its list.
        let desktop = try resolve(.desktop, environment(
            cameras: [builtInCamera], microphones: [usbMic, builtInMic], displays: [secondaryDisplay, mainDisplay]
        )).get()
        #expect(desktop.camera == nil)
        #expect(desktop.settings.cameraDeviceID == nil)
        #expect(desktop.settings.screen == .display(id: 1))
        #expect(desktop.microphone == builtInMic)
        #expect(desktop.settings.microphoneDeviceID == builtInMic.id)
        #expect(desktop.gaps.isEmpty)

        let withoutMicrophone = try resolve(.desktop, environment(cameras: [builtInCamera], displays: [mainDisplay])).get()
        #expect(withoutMicrophone.microphone == nil)
        #expect(withoutMicrophone.plan.files.map(\.kind) == [.screen])

        let windows = environment(
            cameras: [builtInCamera], microphones: [builtInMic], displays: [mainDisplay, secondaryDisplay],
            windows: [terminalWindow, safariWindow], frontmostWindowID: safariWindow.windowID
        )
        let window = try resolve(.frontmostWindow, windows).get()
        #expect(window.camera == nil)
        #expect(window.settings.screen == .window(id: UInt32(safariWindow.windowID)))
        #expect(window.microphone == builtInMic)

        let nothingSaved = RecordPlanSettings(sessionsFolder: baseFolder, name: "Studio")
        let all = try QuickCaptureResolver.resolve(mode: .all, savedSettings: nothingSaved, environment: environment(
            cameras: [builtInCamera], microphones: [builtInMic], displays: [secondaryDisplay, mainDisplay]
        )).get()
        #expect(all.camera == builtInCamera)
        #expect(all.screenDisplay == mainDisplay)
        #expect(all.microphone == builtInMic)
        #expect(all.gaps.isEmpty)
        let allButCamera = try resolve(.all, environment(microphones: [builtInMic], displays: [mainDisplay])).get()
        #expect(allButCamera.camera == nil)
        #expect(allButCamera.screenDisplay == mainDisplay)
        #expect(allButCamera.gaps.map(\.message) == ["no camera found"])

        #expect(resolve(.desktop, environment(
            microphones: [builtInMic], permissions: QuickCapturePermissions(screen: .authorized)
        )) == .failure(.noSourcesAvailable("no display found")))
        #expect(resolve(.desktop, environment(
            microphones: [builtInMic], displays: [mainDisplay], permissions: QuickCapturePermissions(screen: .denied)
        )) == .failure(.permissionRequired("Screen Recording permission required")))
        #expect(resolve(.frontmostWindow, environment(
            microphones: [builtInMic], displays: [mainDisplay], windows: [terminalWindow], frontmostWindowID: 9999
        )) == .failure(.noSourcesAvailable("no shareable window found")))
        guard case .failure(.noSourcesAvailable) = resolve(.all, environment()) else {
            Issue.record("Expected all-sources mode to fail with nothing connected")
            return
        }
    }

    @Test("Muting writes silence to the recording and the meter, and unmuting brings the voice back")
    func liveCaptureCoordinatorMicrophoneMuteTogglesAndSilencesAudioPipeline() async throws {
        let directory = try CaptureTestKit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let factory = CaptureTestKit.SyntheticAVFactory()
        let sinks = CaptureTestKit.ThreadSafeRecorder<CaptureTestKit.RecordingStubSink>()
        let meter = CaptureTestKit.ThreadSafeRecorder<Float>()
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: CaptureTestKit.StubAuthorizer(),
            avBackendFactory: factory,
            hostClock: CaptureTestKit.StubHostClock(CMTime(value: 1_000, timescale: 1_000)),
            sinkFactory: { config in
                let sink = try CaptureTestKit.RecordingStubSink(config: config, claimLock: false)
                sinks.append(sink)
                return sink
            }
        )
        #expect(!coordinator.isMicrophoneMuted)
        try await coordinator.start(
            configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: directory,
                name: "Mute Check",
                createSessionDirectory: false,
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                microphoneDeviceID: "mic-1",
                permissionPolicy: .checkOnly
            ),
            onAudioLevel: { source, reading in
                if source == .microphone { meter.append(reading.peakLinear) }
            }
        )
        let sink = try #require(sinks.values.first)

        for (index, muted) in [true, false].enumerated() {
            coordinator.setMicrophoneMuted(muted)
            #expect(coordinator.isMicrophoneMuted == muted)
            factory.micBackend.emit(.audioBuffer(
                buffer: try CaptureTestKit.makeToneBuffer(channels: 1, frameCount: 480, amplitude: 0.5),
                presentationTime: CMTime(value: 1_100 + CMTimeValue(index) * 10, timescale: 1_000),
                clockMapper: nil
            ))
            // The first buffer has to be written before the switch changes.
            try #require(await CaptureTestKit.waitUntil { sink.audioCount == index + 1 })
        }
        _ = try await coordinator.stop()

        #expect(sink.audioPeaks.first == 0)
        #expect(try #require(sink.audioPeaks.last) > 0.4)
        #expect(meter.values.first == 0)
        #expect(try #require(meter.values.last) > 0.4)
    }
}
