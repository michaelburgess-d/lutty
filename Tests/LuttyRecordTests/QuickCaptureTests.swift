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
        // What Lutty saves about the sources names them, and finds a window again.
        let choices = CaptureChoices(
            camera: externalCamera.id, microphone: usbMic.id, screen: "window:999",
            deviceNames: [externalCamera.id: "Sony ZV-E10", usbMic.id: "Shure MV7"],
            recentScreens: [RecordRecentScreenTarget(savedValue: "window:999", title: "Safari — Documentation",
                                                     windowOwner: "com.apple.Safari", windowTitle: "Documentation")])
        guard case let .failure(failure) = QuickCaptureResolver.resolve(mode: .last, savedSettings: saved, choices: choices,
                                                                        environment: noCamera),
              case let .sourceMissing(gaps) = failure else {
            Issue.record("Expected the missing camera to stop the recording")
            return
        }
        #expect(gaps.map(\.stream) == [.camera])
        #expect(gaps.map(\.requestedID) == [externalCamera.id])
        #expect(CaptureStartFailure.quickCapture(failure, mode: .last)
            == CaptureStartFailure(message: "Sony ZV-E10 isn’t connected.", nextStep: .chooseSources))

        // No mode swaps a chosen microphone, or a chosen window for the whole desktop, either.
        var closedWindow = saved
        closedWindow.screen = .window(id: 999)
        let builtInOnly = environment(cameras: [externalCamera], microphones: [builtInMic], displays: [mainDisplay],
                                      windows: [terminalWindow])
        func missing(_ mode: QuickCaptureMode, _ settings: RecordPlanSettings) -> String? {
            guard case let .failure(.sourceMissing(gaps)) = QuickCaptureResolver.resolve(
                mode: mode, savedSettings: settings, choices: choices, environment: builtInOnly) else { return nil }
            return QuickCaptureFailure.sourceMissing(gaps).localizedDescription
        }
        #expect(missing(.all, closedWindow) == "Shure MV7 isn’t connected. “Safari — Documentation” isn’t open.")
        #expect(missing(.desktop, saved) == "Shure MV7 isn’t connected.")
        #expect(missing(.frontmostWindow, saved) == "Shure MV7 isn’t connected.")

        // The same window under a new number is found; another app's window under its old number isn't it.
        let reopenedWindow = try QuickCaptureResolver.resolve(
            mode: .last, savedSettings: closedWindow, choices: choices,
            environment: environment(cameras: [externalCamera], microphones: [usbMic], displays: [mainDisplay],
                                     windows: [safariWindow])).get()
        #expect(reopenedWindow.settings.screen == .window(id: 402))
        let reused = RecordScreenWindowDescriptor(windowID: 999, title: "Messages", ownerBundleIdentifier: "com.apple.MobileSMS")
        #expect(throws: QuickCaptureFailure.self) {
            try QuickCaptureResolver.resolve(
                mode: .last, savedSettings: closedWindow, choices: choices,
                environment: environment(cameras: [externalCamera], microphones: [usbMic], windows: [reused])).get()
        }

        // A refused permission is what to fix, whatever else is missing.
        var refused = builtInOnly
        refused.permissions.camera = .denied
        guard case let .failure(permissionFailure) = QuickCaptureResolver.resolve(
            mode: .last, savedSettings: saved, choices: choices, environment: refused) else {
            Issue.record("Expected the refused camera to stop the recording")
            return
        }
        #expect(CaptureStartFailure.quickCapture(permissionFailure, mode: .last) == .permission(.camera))

        // None stays None, although a microphone is connected.
        var silent = saved
        silent.cameraDeviceID = nil
        silent.microphoneDeviceID = nil
        let none = CaptureChoices(camera: "none", microphone: "none", screen: nil, deviceNames: [:], recentScreens: [])
        for mode in [QuickCaptureMode.desktop, .all, .frontmostWindow] {
            let without = try QuickCaptureResolver.resolve(
                mode: mode, savedSettings: silent, choices: none,
                environment: environment(cameras: [builtInCamera], microphones: [builtInMic],
                                         displays: [mainDisplay, secondaryDisplay], windows: [safariWindow])).get()
            #expect(without.microphone == nil && without.camera == nil && without.gaps.isEmpty)
        }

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
        // With Screen set to None, no display is ever recorded.
        let withoutScreen = try QuickCaptureResolver.resolve(mode: .all, savedSettings: nothingSaved, environment: environment(
            cameras: [builtInCamera], microphones: [builtInMic], displays: [secondaryDisplay, mainDisplay]
        )).get()
        #expect(withoutScreen.camera == builtInCamera)
        #expect(withoutScreen.screenDisplay == nil)
        #expect(withoutScreen.settings.screen == nil)
        #expect(!withoutScreen.plan.files.map(\.kind).contains(.screen))
        #expect(withoutScreen.gaps.map(\.message) == ["no screen chosen"])
        #expect(ChangedSourcesText.message(withoutScreen.gaps) == "Screen isn’t being recorded: none is chosen in Record.")
        // With no camera connected, the microphone's permission is still what is asked for.
        #expect(QuickCaptureResolver.resolve(mode: .all, savedSettings: nothingSaved, environment: environment(
            microphones: [builtInMic], displays: [mainDisplay], permissions: QuickCapturePermissions(microphone: .denied)
        )) == .failure(.permissionRequired([.microphone])))

        let screenSaved = RecordPlanSettings(screen: .display(id: 1), sessionsFolder: baseFolder, name: "Studio")
        let all = try QuickCaptureResolver.resolve(mode: .all, savedSettings: screenSaved, environment: environment(
            cameras: [builtInCamera], microphones: [builtInMic], displays: [secondaryDisplay, mainDisplay]
        )).get()
        #expect(all.camera == builtInCamera)
        #expect(all.screenDisplay == mainDisplay)
        #expect(all.microphone == builtInMic)
        #expect(all.gaps.isEmpty)
        let allButCamera = try QuickCaptureResolver.resolve(mode: .all, savedSettings: screenSaved, environment: environment(
            microphones: [builtInMic], displays: [mainDisplay])).get()
        #expect(allButCamera.camera == nil)
        #expect(allButCamera.screenDisplay == mainDisplay)
        #expect(allButCamera.gaps.map(\.message) == ["no camera found"])

        #expect(resolve(.desktop, environment(
            microphones: [builtInMic], permissions: QuickCapturePermissions(screen: .authorized)
        )) == .failure(.noSourcesAvailable("no display found")))
        #expect(resolve(.desktop, environment(
            microphones: [builtInMic], displays: [mainDisplay], permissions: QuickCapturePermissions(screen: .denied)
        )) == .failure(.permissionRequired([.screen])))
        #expect(resolve(.frontmostWindow, environment(
            microphones: [builtInMic], displays: [mainDisplay], windows: [terminalWindow], frontmostWindowID: 9999
        )) == .failure(.noSourcesAvailable("no shareable window found")))
        guard case .failure(.noSourcesAvailable) = QuickCaptureResolver.resolve(
            mode: .all, savedSettings: nothingSaved, environment: environment()) else {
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
