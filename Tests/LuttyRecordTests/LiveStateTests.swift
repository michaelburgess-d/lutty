import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LiveStateTests {
    // MARK: Menu bar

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
}
