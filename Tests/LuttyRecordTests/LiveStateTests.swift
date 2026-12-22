import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LiveStateTests {
    // MARK: Menu bar

    @Test("Nothing live shows nothing")
    func idleHasNoStatus() {
        #expect(LiveState().menuBarStatus == nil)
        #expect(LiveState().indicators.isEmpty)
        // A mute set while idle is a notice, not a live state.
        #expect(LiveState(recordingMicrophoneMuted: true).menuBarStatus == nil)
    }

    @Test("Recording and on air are both shown at once")
    func bothStatesShow() {
        let state = LiveState(recording: .recording, recordingElapsed: "03:12", isOnAir: true, onAirElapsed: "12:04")
        #expect(state.menuBarStatus?.title == " 03:12 · On Air")
        #expect(state.menuBarStatus?.badge == .recording)
        #expect(state.menuBarStatus?.spoken == "Lutty, recording, 03:12, on air, 12:04")
        #expect(state.indicators.map(\.kind) == [.recording, .onAir])
        #expect(state.indicators.map(\.stopTitle) == ["Stop Recording", "Go Off Air"])
    }

    @Test("On air stays visible through every recording phase", arguments: [
        LiveState.Recording.idle, .starting, .countdown(3), .recording, .saving,
    ])
    func onAirIsNeverHidden(recording: LiveState.Recording) {
        let state = LiveState(recording: recording, isOnAir: true)
        #expect(state.menuBarStatus?.title.contains("On Air") == true)
        #expect(state.menuBarStatus?.badge != nil)
        #expect(state.indicators.contains { $0.kind == .onAir })
    }

    @Test("On air alone never says or implies that a meeting is muted")
    func onAirAloneNeverSaysMuted() {
        let state = LiveState(isOnAir: true, onAirElapsed: "12:04", recordingMicrophoneMuted: true)
        #expect(state.menuBarStatus?.title == " On Air")
        #expect(state.menuBarStatus?.spoken.localizedCaseInsensitiveContains("mute") == false)
        #expect(state.indicators.allSatisfy { !$0.spoken.localizedCaseInsensitiveContains("mute") })
    }

    @Test("A muted recording names the recording mic")
    func mutedRecordingIsNamed() {
        let state = LiveState(recording: .recording, recordingElapsed: "00:09", isOnAir: true,
                              recordingMicrophoneMuted: true)
        #expect(state.menuBarStatus?.title == " 00:09 · Rec Mic Off · On Air")
        #expect(state.menuBarStatus?.spoken.contains("recording mic muted") == true)
        #expect(state.mutedRecordingNotice?.contains("Your meeting can still hear you") == true)
    }

    @Test("A failed start shows until something records")
    func failedStart() {
        #expect(LiveState(hasStartFailure: true).menuBarStatus?.title == " Not Recording")
        #expect(LiveState(hasStartFailure: true).menuBarStatus?.badge == .warning)
        #expect(LiveState(isOnAir: true, hasStartFailure: true).menuBarStatus?.title == " Not Recording · On Air")
        #expect(LiveState(recording: .recording, recordingElapsed: "00:01", hasStartFailure: true)
            .menuBarStatus?.title == " 00:01")
    }

    @Test("A broadcast that ended by itself stays visible until it's back or dismissed")
    func onAirProblem() {
        let status = LiveState(hasOnAirProblem: true).menuBarStatus
        #expect(status?.title == " Off Air")
        #expect(status?.badge == .warning)
        #expect(status?.spoken.contains("off air, with a problem") == true)
        // Back on air, the old problem no longer matters.
        #expect(LiveState(isOnAir: true, hasOnAirProblem: true).menuBarStatus?.title == " On Air")
        #expect(LiveState(isOnAir: true, hasOnAirProblem: true).menuBarStatus?.badge == .onAir)
        // A take that is still running says so as well.
        #expect(LiveState(recording: .recording, recordingElapsed: "00:09", hasOnAirProblem: true)
            .menuBarStatus?.title == " 00:09 · Off Air")
    }

    @Test("A problem with the take shows a warning")
    func problemBadge() {
        let state = LiveState(recording: .recording, hasRecordingProblem: true)
        #expect(state.menuBarStatus?.badge == .warning)
        #expect(state.indicators.first?.isWarning == true)
    }

    // MARK: Microphone

    @Test("On air without a recording, the mic switch is off limits and says where to mute")
    func onAirMicrophoneIsDisabled() {
        let control = LiveState(isOnAir: true).recordingMicrophone
        #expect(!control.isEnabled)
        #expect(control.title == "Mic")
        #expect(control.disabledReason == "Your meeting app controls your microphone. Mute there.")
    }

    @Test("A mute that is on can always be turned off")
    func muteCanAlwaysBeUndone() {
        for recording in [LiveState.Recording.idle, .recording] {
            for onAir in [true, false] {
                let control = LiveState(recording: recording, isOnAir: onAir, recordsMicrophone: false,
                                        recordingMicrophoneMuted: true).recordingMicrophone
                #expect(control.isEnabled)
                #expect(control.title == "Recording Mic Off")
            }
        }
    }

    @Test("While recording on air, the switch says the meeting still hears the person")
    func recordingOnAirMicrophone() {
        let control = LiveState(recording: .recording, isOnAir: true).recordingMicrophone
        #expect(control.isEnabled)
        #expect(control.title == "Recording Mic")
        #expect(control.detail.contains("Your meeting can still hear you"))
    }

    @Test("Mute set while idle warns before the next take, unless no microphone records")
    func idleMuteNotice() {
        #expect(LiveState(recordingMicrophoneMuted: true).mutedRecordingNotice
            == "Recording mic muted. Your voice will not be recorded.")
        #expect(LiveState(recordsMicrophone: false, recordingMicrophoneMuted: true).mutedRecordingNotice == nil)
        #expect(LiveState().mutedRecordingNotice == nil)
    }

    // MARK: Rules

    @Test("Record while on air can't be changed on air")
    func recordWhileOnAir() {
        #expect(RecordWhileOnAirRule.disabledReason(isOnAir: false) == nil)
        #expect(RecordWhileOnAirRule.disabledReason(isOnAir: true)?.hasPrefix("Go off air to change this.") == true)
    }

    @Test("The Stop cue ends the recording and keeps the person on air")
    func stopCue() {
        func outcome(_ recording: LiveState.Recording, onAir: Bool) -> StopCueOutcome {
            .resolve(recording: recording, isOnAir: onAir, whileOnAir: .standard)
        }
        #expect(StopCueChoice.standard == .recording)
        #expect(outcome(.recording, onAir: true) == .stopRecording)
        #expect(outcome(.countdown(2), onAir: true) == .stopRecording)
        #expect(outcome(.recording, onAir: false) == .stopRecording)
        #expect(outcome(.idle, onAir: true) == .goOffAir)
        #expect(outcome(.idle, onAir: false) == .nothing)
        // A second press while the take is saved must not drop the meeting.
        #expect(outcome(.saving, onAir: true) == .nothing)
        #expect(StopCueOutcome.detail(recording: .recording, isOnAir: true, key: "⌃⌥.", whileOnAir: .recording)
            == "⌃⌥. stops the recording from any app. You stay on air.")
    }

    @Test("The Stop cue can also end the broadcast, when Settings says so")
    func stopCueEndsTheBroadcast() {
        func outcome(_ recording: LiveState.Recording, onAir: Bool) -> StopCueOutcome {
            .resolve(recording: recording, isOnAir: onAir, whileOnAir: .recordingAndBroadcast)
        }
        #expect(outcome(.recording, onAir: true) == .stopRecordingAndGoOffAir)
        #expect(outcome(.countdown(2), onAir: true) == .stopRecordingAndGoOffAir)
        #expect(outcome(.recording, onAir: false) == .stopRecording)
        #expect(outcome(.idle, onAir: true) == .goOffAir)
        #expect(outcome(.saving, onAir: true) == .nothing)
        #expect(StopCueOutcome.detail(
            recording: .recording, isOnAir: true, key: "⌃⌥.", whileOnAir: .recordingAndBroadcast)
            == "⌃⌥. stops the recording and goes off air from any app.")
    }

    @Test("Option-click can end a broadcast but never start one")
    func optionClick() {
        #expect(OptionClickOnAirOutcome.resolve(isOnAir: true) == .goOffAir)
        #expect(OptionClickOnAirOutcome.resolve(isOnAir: false) == .showGoOnAir)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StreamReadinessTests {
    private func evaluate(
        camera: StreamReadiness.SourceState = .notChosen,
        screen: StreamReadiness.SourceState = .notChosen,
        hasContent: Bool = false,
        layoutShowsCamera: Bool = true,
        layoutShowsScreen: Bool = true,
        hasOwnPicture: Bool = false,
        outputProblem: String? = nil
    ) -> StreamReadiness {
        .evaluate(.init(camera: camera, screen: screen, hasContent: hasContent, layoutShowsCamera: layoutShowsCamera,
                        layoutShowsScreenOrContent: layoutShowsScreen, hasOwnPicture: hasOwnPicture,
                        outputProblem: outputProblem))
    }

    @Test("Everything the layout shows is there")
    func ready() {
        let readiness = evaluate(camera: .ready(name: "FaceTime HD"), screen: .ready(name: "Built-in Display"))
        #expect(readiness.level == .ready)
        #expect(readiness.message == nil)
        #expect(readiness.items.map(\.isReady) == [true, true])
    }

    @Test("A black programme is refused, with the fix")
    func blackIsBlocked() {
        let notAllowed = evaluate(camera: .notAllowed(name: "FaceTime HD"))
        #expect(!notAllowed.canGoOnAir)
        #expect(notAllowed.fix == .openCameraSettings)
        #expect(notAllowed.message?.contains("Allow the camera or choose a screen") == true)

        let notAsked = evaluate(camera: .notAsked(name: "FaceTime HD"))
        #expect(notAsked.fix == .allowCamera)

        let nothing = evaluate()
        #expect(!nothing.canGoOnAir)
        #expect(nothing.fix == .chooseCamera)
    }

    @Test("Only the sources the layout shows can make a picture")
    func layoutDecides() {
        let screenOnly = evaluate(camera: .ready(name: "FaceTime HD"), layoutShowsCamera: false)
        #expect(!screenOnly.canGoOnAir)
        #expect(screenOnly.fix == .chooseScreen)
        #expect(screenOnly.items.map(\.title) == ["Screen"])
    }

    @Test("One missing source is allowed, and says what people will see")
    func partial() {
        let screenOnly = evaluate(camera: .missing(name: "Sony ZV-E10"), screen: .ready(name: "Built-in Display"))
        #expect(screenOnly.level == .partial)
        #expect(screenOnly.canGoOnAir)
        #expect(screenOnly.message == "Sony ZV-E10 isn’t available. People will see the screen only.")
        #expect(screenOnly.fix == .chooseCamera)

        let cameraOnly = evaluate(camera: .ready(name: "FaceTime HD"))
        #expect(cameraOnly.message == "No screen is chosen. People will see the camera only.")

        let background = evaluate(hasOwnPicture: true)
        #expect(background.level == .partial)
        #expect(background.message?.hasSuffix("People will see the background only.") == true)
    }

    @Test("A deliberate title card or background isn't blocked")
    func titleCard() {
        let card = evaluate(layoutShowsCamera: false, layoutShowsScreen: false, hasOwnPicture: true)
        #expect(card.level == .ready)
    }

    @Test("A content file fills the screen's place")
    func contentFillsScreen() {
        let readiness = evaluate(camera: .ready(name: "FaceTime HD"), hasContent: true)
        #expect(readiness.level == .ready)
    }

    @Test("On air, the message says what people see now")
    func onAirWording() {
        let black = StreamReadiness.evaluate(.init(camera: .notChosen, screen: .notChosen, isOnAir: true))
        #expect(black.message == "People see a black picture. Choose a camera or a screen.")
        let partial = StreamReadiness.evaluate(.init(camera: .ready(name: "FaceTime HD"), screen: .notChosen,
                                                     isOnAir: true))
        #expect(partial.message == "No screen is chosen. People see the camera only.")
    }

    @Test("An output that can't open blocks going on air")
    func outputProblem() {
        let readiness = evaluate(camera: .ready(name: "FaceTime HD"), screen: .ready(name: "Display"),
                                 outputProblem: "No second display is connected.")
        #expect(!readiness.canGoOnAir)
        #expect(readiness.fix == .chooseOutput)
        #expect(readiness.message == "No second display is connected.")
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CaptureNoticesTests {
    private let builtIn = RecordCaptureDeviceDescriptor(id: "builtin", name: "MacBook Air Microphone",
                                                        kind: .microphone, isDefault: true)
    private let shure = RecordCaptureDeviceDescriptor(id: "shure", name: "Shure MV7", kind: .microphone)

    @Test("A missing device is named, and the choice is kept")
    func substitution() {
        let missing = CaptureDeviceResolver.resolve(.microphone, wantedID: "shure", wantsNone: false,
                                                    connected: [builtIn], knownNames: ["shure": "Shure MV7"])
        #expect(missing.deviceID == "builtin")
        #expect(missing.substitution?.wantedID == "shure")
        #expect(missing.substitution?.message == "Shure MV7 isn’t connected. Using MacBook Air Microphone.")

        let back = CaptureDeviceResolver.resolve(.microphone, wantedID: missing.substitution?.wantedID,
                                                 wantsNone: false, connected: [builtIn, shure])
        #expect(back.deviceID == "shure")
        #expect(back.substitution == nil)
    }

    @Test("No choice, or None, needs no explaining")
    func noSubstitution() {
        let first = CaptureDeviceResolver.resolve(.microphone, wantedID: nil, wantsNone: false, connected: [shure, builtIn])
        #expect(first.deviceID == "builtin")
        #expect(first.substitution == nil)

        let none = CaptureDeviceResolver.resolve(.microphone, wantedID: "shure", wantsNone: true, connected: [builtIn])
        #expect(none.deviceID == nil)
        #expect(none.substitution == nil)
    }

    @Test("With no other device, the notice says there is none")
    func nothingConnected() {
        let result = CaptureDeviceResolver.resolve(.camera, wantedID: "cam", wantsNone: false, connected: [])
        #expect(result.deviceID == nil)
        #expect(result.substitution?.message
            == "The camera you chose isn’t connected, and there is no other camera. Recording without one.")
    }

    @Test("A failed Quick Capture names the cause and the next step")
    func startFailures() {
        let denied = CaptureStartFailure.quickCapture(
            .permissionRequired("Camera permission required"), mode: .last,
            permissions: QuickCapturePermissions(camera: .denied))
        #expect(denied.nextStep == .openSystemSettings(.camera))
        #expect(denied.fullMessage == "Lutty isn’t allowed to use the camera. Nothing was recorded.")

        let desktop = CaptureStartFailure.quickCapture(
            .permissionRequired("Screen Recording permission required"), mode: .desktop,
            permissions: QuickCapturePermissions(camera: .denied, screen: .notDetermined))
        #expect(desktop.nextStep == .openSystemSettings(.screen))

        let window = CaptureStartFailure.quickCapture(
            .noSourcesAvailable("no shareable window found"), mode: .frontmostWindow,
            permissions: QuickCapturePermissions())
        #expect(window.nextStep == .tryAgain)
        #expect(!window.message.contains("shareable"))
    }

    @Test("A notification says where to find the next step")
    func notificationMessage() {
        #expect(CaptureStartFailure(message: "the disk is full", nextStep: .chooseSaveFolder).notificationMessage
            == "The disk is full. Nothing was recorded. Click the Lutty icon in the menu bar to choose a folder.")
        #expect(CaptureStartFailure.permission(.camera).notificationMessage
            .hasSuffix("Click the Lutty icon in the menu bar to open System Settings."))
    }

    @Test("Messages end as one sentence")
    func sentences() {
        #expect(CaptureStartFailure(message: "the disk is full", nextStep: .chooseSaveFolder).fullMessage
            == "The disk is full. Nothing was recorded.")
        #expect(CaptureText.sentence("Done.") == "Done.")
    }

    @Test("Losing a source says what is still recording")
    func lostSource() {
        #expect(LostSourceText.message(lost: .camera, reason: .deviceDisconnected, elapsed: "02:14",
                                       stillRecording: [.screen, .microphone])
            == "Camera disconnected at 02:14. Screen and microphone are still recording.")
        #expect(LostSourceText.message(lost: .screen, reason: .targetClosed, elapsed: "00:30",
                                       stillRecording: [.microphone])
            == "Screen stopped at 00:30: the window or app closed. Microphone is still recording.")
        #expect(LostSourceText.message(lost: .camera, reason: nil, elapsed: "00:30", stillRecording: [])
            == "Camera stopped at 00:30. Nothing else was recording, so Lutty ended the take.")
    }

    @Test("Only a playable take counts as recovered")
    func recovery() {
        let folder = URL(fileURLWithPath: "/tmp/Take 3", isDirectory: true)
        let recovered = TakeRecoveryNotice(takeTitle: "Talk, take 3", outcome: .recovered, takeDirectory: folder)
        #expect(recovered.severity == .info)
        #expect(recovered.canOpen)

        let empty = TakeRecoveryNotice(takeTitle: "Talk, take 3", outcome: .nothingToPlay, takeDirectory: folder)
        #expect(empty.severity == .warning)
        #expect(!empty.canOpen)

        let failed = TakeRecoveryNotice(takeTitle: "Talk, take 3", outcome: .failed("disk is read-only"),
                                        takeDirectory: folder)
        #expect(failed.severity == .error)
        #expect(!failed.canOpen)
        #expect(failed.message.hasPrefix("Disk is read-only."))
    }

    @Test("Five seconds of speech while muted is noticed once")
    func mutedSpeech() {
        var detector = MutedSpeechDetector()
        var reports = 0
        for step in 0..<100 where detector.hear(levelDBFS: -20, at: Int64(step) * 100_000_000) { reports += 1 }
        #expect(reports == 1)

        var quiet = MutedSpeechDetector()
        var quietReports = 0
        for step in 0..<200 where quiet.hear(levelDBFS: -70, at: Int64(step) * 100_000_000) { quietReports += 1 }
        #expect(quietReports == 0)
    }

    @Test("A long pause starts the count again")
    func mutedSpeechForgets() {
        var detector = MutedSpeechDetector()
        var time: Int64 = 0
        func hear(_ level: Float, seconds: Int) -> Bool {
            var reported = false
            for _ in 0..<(seconds * 10) {
                time += 100_000_000
                if detector.hear(levelDBFS: level, at: time) { reported = true }
            }
            return reported
        }
        let reports = [hear(-20, seconds: 4), hear(-70, seconds: 11), hear(-20, seconds: 4), hear(-20, seconds: 2)]
        #expect(reports == [false, false, false, true])
    }

    @Test("A take that starts with other sources says which")
    func changedSources() {
        #expect(ChangedSourcesText.message(substitutions: [], skipped: []) == nil)
        #expect(ChangedSourcesText.message(substitutions: [], skipped: [.screen, .camera])
            == "Camera and screen aren’t being recorded: not available or not allowed.")
        let substitution = DeviceSubstitution(stream: .microphone, wantedID: "shure", wantedName: "Shure MV7",
                                              usingID: "builtin", usingName: "MacBook Air Microphone")
        #expect(ChangedSourcesText.message(substitutions: [substitution], skipped: [.microphone])
            == "Shure MV7 isn’t connected. Using MacBook Air Microphone.")
    }

    @Test("Failures come before information, in the order they happened")
    func ordering() {
        let notices: [(String, CaptureNoticeSeverity)] = [("a", .info), ("b", .error), ("c", .warning), ("d", .error)]
        #expect(CaptureNoticeOrder.sorted(notices, severity: { $0.1 }).map { $0.0 } == ["b", "d", "c", "a"])
    }
}
