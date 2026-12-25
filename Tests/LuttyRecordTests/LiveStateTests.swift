import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LiveStateTests {
    struct MenuBarCase: CustomTestStringConvertible, Sendable {
        let state: LiveState
        let title: String
        let badge: LiveState.MenuBarBadge
        var stops: [String?] = []
        var spoken = ""

        var testDescription: String { title.trimmingCharacters(in: .whitespaces) }
    }

    @Test("The menu bar shows every live fact at once, and any problem", arguments: [
        .init(state: .init(isOnAir: true), title: " On Air", badge: .onAir, stops: ["Go Off Air"]),
        .init(state: .init(recording: .starting, isOnAir: true),
              title: " Starting… · On Air", badge: .recording, stops: [nil, "Go Off Air"]),
        .init(state: .init(recording: .countdown(3), isOnAir: true),
              title: " 3… · On Air", badge: .recording, stops: ["Cancel Countdown", "Go Off Air"]),
        .init(state: .init(recording: .recording, recordingElapsed: "03:12", isOnAir: true, onAirElapsed: "12:04"),
              title: " 03:12 · On Air", badge: .recording, stops: ["Stop Recording", "Go Off Air"],
              spoken: "Lutty, recording, 03:12, on air, 12:04"),
        .init(state: .init(recording: .saving, isOnAir: true),
              title: " Saving… · On Air", badge: .onAir, stops: [nil, "Go Off Air"]),
        .init(state: .init(recording: .recording, recordingElapsed: "00:05", hasRecordingProblem: true),
              title: " 00:05", badge: .warning, stops: ["Stop Recording"], spoken: "with a problem"),

        // A failed start shows until something records.
        .init(state: .init(hasStartFailure: true), title: " Not Recording", badge: .warning),
        .init(state: .init(isOnAir: true, hasStartFailure: true),
              title: " Not Recording · On Air", badge: .warning, stops: ["Go Off Air"]),
        .init(state: .init(recording: .recording, recordingElapsed: "00:01", hasStartFailure: true),
              title: " 00:01", badge: .recording, stops: ["Stop Recording"]),

        // A broadcast that ended by itself shows until it is back.
        .init(state: .init(hasOnAirProblem: true),
              title: " Off Air", badge: .warning, spoken: "off air, with a problem"),
        .init(state: .init(recording: .recording, recordingElapsed: "00:09", hasOnAirProblem: true),
              title: " 00:09 · Off Air", badge: .warning, stops: ["Stop Recording"]),
        .init(state: .init(isOnAir: true, hasOnAirProblem: true),
              title: " On Air", badge: .onAir, stops: ["Go Off Air"]),
    ] as [MenuBarCase])
    func onAirIsNeverHidden(row: MenuBarCase) throws {
        let status = try #require(row.state.menuBarStatus)
        #expect(status.title == row.title)
        #expect(status.badge == row.badge)
        #expect(row.spoken.isEmpty || status.spoken.contains(row.spoken))
        #expect(row.state.indicators.map(\.stopTitle) == row.stops)
        #expect(row.state.indicators.contains(where: \.isWarning) == row.state.hasRecordingProblem)
    }

    @Test("Muting the recording never reads as muting the meeting")
    func onAirAloneNeverSaysMuted() {
        let onAir = LiveState(isOnAir: true, onAirElapsed: "12:04", recordingMicrophoneMuted: true)
        #expect(onAir.menuBarStatus?.title == " On Air")
        #expect(onAir.menuBarStatus?.spoken.localizedCaseInsensitiveContains("mute") == false)
        #expect(onAir.indicators.allSatisfy { !$0.spoken.localizedCaseInsensitiveContains("mute") })

        let muted = LiveState(recording: .recording, recordingElapsed: "00:09", isOnAir: true,
                              recordingMicrophoneMuted: true)
        #expect(muted.menuBarStatus?.title == " 00:09 · Rec Mic Off · On Air")
        #expect(muted.menuBarStatus?.spoken.contains("recording mic muted") == true)
        #expect(muted.mutedRecordingNotice?.contains("Your meeting can still hear you") == true)

        // The switch says who still hears the person, and where to mute the meeting.
        let recording = LiveState(recording: .recording, isOnAir: true).recordingMicrophone
        #expect(recording.isEnabled)
        #expect(recording.title == "Recording Mic")
        #expect(recording.detail.contains("Your meeting can still hear you"))
        let meetingOnly = LiveState(isOnAir: true).recordingMicrophone
        #expect(meetingOnly.title == "Mic")
        #expect(meetingOnly.disabledReason == "Your meeting app controls your microphone. Mute there.")

        // A mute that is on can always be turned off, even with no microphone chosen.
        for (take, isOnAir) in [(LiveState.Recording.idle, true), (.idle, false), (.recording, true), (.recording, false)] {
            let control = LiveState(recording: take, isOnAir: isOnAir, recordsMicrophone: false,
                                    recordingMicrophoneMuted: true).recordingMicrophone
            #expect(control.isEnabled, "\(take), on air: \(isOnAir)")
            #expect(control.title == "Recording Mic Off", "\(take), on air: \(isOnAir)")
        }

        // A mute left on warns before the next take, unless no microphone records.
        #expect(LiveState(recordingMicrophoneMuted: true).mutedRecordingNotice
            == "Recording mic muted. Your voice will not be recorded.")
        #expect(LiveState(recordsMicrophone: false, recordingMicrophoneMuted: true).mutedRecordingNotice == nil)
        #expect(LiveState().mutedRecordingNotice == nil)

        // Background analysis pauses with a plain reason while on air or recording, and resumes once idle.
        #expect(LiveActivityPause.current(isOnAir: true, recording: .idle) == .onAir)
        #expect(LiveActivityPause.current(isOnAir: true, recording: .recording) == .onAir)
        #expect(LiveActivityPause.current(isOnAir: false, recording: .recording) == .recording)
        #expect(LiveActivityPause.current(isOnAir: false, recording: .countdown(2)) == .recording)
        #expect(LiveActivityPause.current(isOnAir: false, recording: .saving) == .recording)
        #expect(LiveActivityPause.current(isOnAir: false, recording: .idle) == nil)
        #expect(LiveActivityPause.onAir.statusLine == "Paused while you’re on air")
        #expect(LiveActivityPause.recording.statusLine == "Paused while recording")
    }

    @Test("Stopping a recording never drops a meeting unless Settings says so, and no shortcut starts one", arguments: [
        (.recording, true, .stopRecording, .stopRecordingAndGoOffAir),
        (.countdown(2), true, .stopRecording, .stopRecordingAndGoOffAir),
        (.recording, false, .stopRecording, .stopRecording),
        (.idle, true, .goOffAir, .goOffAir),
        (.idle, false, .nothing, .nothing),
        // A second press while the take is saved must not drop the meeting.
        (.saving, true, .nothing, .nothing),
    ] as [(LiveState.Recording, Bool, StopCueOutcome, StopCueOutcome)])
    func stopCue(recording: LiveState.Recording, isOnAir: Bool, standard: StopCueOutcome, endsBoth: StopCueOutcome) {
        #expect(StopCueOutcome.resolve(recording: recording, isOnAir: isOnAir, whileOnAir: .standard) == standard)
        #expect(StopCueOutcome.resolve(recording: recording, isOnAir: isOnAir, whileOnAir: .recordingAndBroadcast)
            == endsBoth)
        if standard != endsBoth {
            #expect(StopCueOutcome.detail(recording: recording, isOnAir: isOnAir, key: "⌃⌥.", whileOnAir: .standard)
                == "⌃⌥. stops the recording from any app. You stay on air.")
            #expect(StopCueOutcome.detail(
                recording: recording, isOnAir: isOnAir, key: "⌃⌥.", whileOnAir: .recordingAndBroadcast)
                == "⌃⌥. stops the recording and goes off air from any app.")
        }
        // Option-click on the menu bar icon ends a broadcast but only offers to begin one.
        #expect(OptionClickOnAirOutcome.resolve(isOnAir: isOnAir) == (isOnAir ? .goOffAir : .showGoOnAir))

        // The sleep guard stays held while recording, while on air, or while both are active, and ends only when neither is.
        let isActivelyRecording = recording == .recording
        #expect((SleepGuardPolicy.reason(isRecording: isActivelyRecording, isOnAir: isOnAir) != nil) == (isActivelyRecording || isOnAir))
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StreamReadinessTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let testDescription: String
        var camera: StreamReadiness.SourceState = .notChosen
        var screen: StreamReadiness.SourceState = .notChosen
        var hasContent = false
        var layoutShowsCamera = true
        var layoutShowsScreen = true
        var hasOwnPicture = false
        var missingPicture: String?
        var outputProblem: String?
        let level: StreamReadiness.Level
        var fix: StreamReadiness.Fix?
        /// Part of what the person reads. Empty when nothing is said.
        var message = ""
    }

    @Test("Going on air is refused only when people would see black, and says how to fix it", arguments: [
        .init(testDescription: "camera and screen ready", camera: .ready(name: "FaceTime HD"),
              screen: .ready(name: "Built-in Display"), level: .ready),
        .init(testDescription: "camera not allowed", camera: .notAllowed(name: "FaceTime HD"),
              level: .blocked, fix: .openCameraSettings, message: "Allow the camera or choose a screen"),
        .init(testDescription: "camera not asked for yet", camera: .notAsked(name: "FaceTime HD"),
              level: .blocked, fix: .allowCamera, message: "Allow the camera"),
        .init(testDescription: "nothing chosen", level: .blocked, fix: .chooseCamera,
              message: "People would see a black picture. Choose a camera or a screen"),
        .init(testDescription: "the layout hides the only source", camera: .ready(name: "FaceTime HD"),
              layoutShowsCamera: false, level: .blocked, fix: .chooseScreen,
              message: "People would see a black picture. No screen is chosen."),
        .init(testDescription: "camera unplugged", camera: .missing(name: "Sony ZV-E10"),
              screen: .ready(name: "Built-in Display"), level: .partial, fix: .chooseCamera,
              message: "Sony ZV-E10 isn’t available. People will see the screen only."),
        .init(testDescription: "no screen", camera: .ready(name: "FaceTime HD"), level: .partial, fix: .chooseScreen,
              message: "No screen is chosen. People will see the camera only."),
        .init(testDescription: "background only", hasOwnPicture: true, level: .partial, fix: .chooseCamera,
              message: "People will see the background only."),
        .init(testDescription: "title card on purpose", layoutShowsCamera: false, layoutShowsScreen: false,
              hasOwnPicture: true, level: .ready),
        .init(testDescription: "the only picture is missing", layoutShowsCamera: false, layoutShowsScreen: false,
              missingPicture: "Logo.png", level: .blocked, fix: .chooseLayout, message: "People would see a black picture."),
        .init(testDescription: "a picture over the camera is missing", camera: .ready(name: "FaceTime HD"),
              layoutShowsScreen: false, missingPicture: "Logo.png", level: .partial, fix: .chooseLayout,
              message: "Logo.png is missing, so people won’t see it."),
        .init(testDescription: "content fills the screen's place", camera: .ready(name: "FaceTime HD"),
              hasContent: true, level: .ready),
        .init(testDescription: "output can't open", camera: .ready(name: "FaceTime HD"),
              screen: .ready(name: "Display"), outputProblem: "No second display is connected.",
              level: .blocked, fix: .chooseOutput, message: "No second display is connected."),
    ] as [Case])
    func blackIsBlocked(row: Case) {
        let readiness = StreamReadiness.evaluate(.init(
            camera: row.camera, screen: row.screen, hasContent: row.hasContent,
            layoutShowsCamera: row.layoutShowsCamera, layoutShowsScreenOrContent: row.layoutShowsScreen,
            hasOwnPicture: row.hasOwnPicture, missingPicture: row.missingPicture, outputProblem: row.outputProblem))
        #expect(readiness.level == row.level)
        #expect(readiness.canGoOnAir == (row.level != .blocked))
        #expect(readiness.fix == row.fix)
        if row.message.isEmpty {
            #expect(readiness.message == nil)
        } else {
            #expect(readiness.message?.contains(row.message) == true)
        }
        if row.level == .ready {
            // Whole-display advice appears only for a display until dismissed for the session, never altering readiness.
            #expect(WholeDisplayAdvice.shouldShow(screenTargetKind: .display, dismissedForSession: false))
            #expect(!WholeDisplayAdvice.shouldShow(screenTargetKind: .display, dismissedForSession: true))
            #expect(!WholeDisplayAdvice.shouldShow(screenTargetKind: .window, dismissedForSession: false))
            #expect(!WholeDisplayAdvice.shouldShow(screenTargetKind: .application, dismissedForSession: false))
            #expect(!WholeDisplayAdvice.shouldShow(screenTargetKind: nil, dismissedForSession: false))
        }
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CaptureNoticesTests {
    @Test("A missing device is named and its choice kept, and None opens no microphone")
    func substitution() {
        let builtIn = RecordCaptureDeviceDescriptor(id: "builtin", name: "MacBook Air Microphone",
                                                    kind: .microphone, isDefault: true)
        let shure = RecordCaptureDeviceDescriptor(id: "shure", name: "Shure MV7", kind: .microphone)

        let missing = CaptureDeviceResolver.resolve(.microphone, wantedID: "shure", wantsNone: false,
                                                    connected: [builtIn], knownNames: ["shure": "Shure MV7"])
        #expect(missing.deviceID == nil)
        #expect(missing.missing?.message == "Shure MV7 isn’t connected.")

        let back = CaptureDeviceResolver.resolve(.microphone, wantedID: missing.missing?.id,
                                                 wantsNone: false, connected: [builtIn, shure])
        #expect(back.deviceID == "shure")
        #expect(back.missing == nil)

        // Choosing nothing yet, or None, needs no explaining.
        let first = CaptureDeviceResolver.resolve(.microphone, wantedID: nil, wantsNone: false,
                                                  connected: [shure, builtIn])
        #expect(first.deviceID == "builtin")
        #expect(first.missing == nil)
        let none = CaptureDeviceResolver.resolve(.microphone, wantedID: "shure", wantsNone: true, connected: [builtIn])
        #expect(none.deviceID == nil)
        #expect(none.missing == nil)

        // Using the macOS screen picker without permission keeps any previously saved screen,
        // while deliberately choosing None clears it.
        #expect(SavedScreenChoice.valueToSave(
            selectionSaved: "none", isEphemeralPicker: true, missingScreen: nil, previousSaved: "display:1"
        ) == "display:1")
        #expect(SavedScreenChoice.valueToSave(
            selectionSaved: "none", isEphemeralPicker: true, missingScreen: nil, previousSaved: nil
        ) == nil)
        #expect(SavedScreenChoice.valueToSave(
            selectionSaved: "none", isEphemeralPicker: false, missingScreen: nil, previousSaved: "display:1"
        ) == "none")
        #expect(SavedScreenChoice.valueToSave(
            selectionSaved: "display:2", isEphemeralPicker: false, missingScreen: nil, previousSaved: "display:1"
        ) == "display:2")
        #expect(SavedScreenChoice.valueToSave(
            selectionSaved: "none", isEphemeralPicker: false, missingScreen: "display:1", previousSaved: "display:1"
        ) == "display:1")

        // While on air, losing the live camera never switches to another camera unasked, even when no camera was saved.
        let builtInCam = RecordCaptureDeviceDescriptor(id: "cam-builtin", name: "FaceTime HD", kind: .camera, isDefault: true)
        let deskCam = RecordCaptureDeviceDescriptor(id: "cam-desk", name: "Sony ZV-E10", kind: .camera)
        let names = ["cam-desk": "Sony ZV-E10", "cam-builtin": "FaceTime HD"]
        let onAirLost = CaptureDeviceResolver.resolveRefresh(
            .camera, currentID: "cam-desk", missingID: nil, neverChosen: true, isOnAir: true,
            connected: [builtInCam], knownNames: names
        )
        #expect(onAirLost.deviceID == nil)
        #expect(onAirLost.missing == MissingDevice(stream: .camera, id: "cam-desk", name: "Sony ZV-E10"))
        // If the same camera comes back while on air, it is used again and no longer missing.
        let onAirBack = CaptureDeviceResolver.resolveRefresh(
            .camera, currentID: nil, missingID: onAirLost.missing?.id, neverChosen: true, isOnAir: true,
            connected: [builtInCam, deskCam], knownNames: names
        )
        #expect(onAirBack.deviceID == "cam-desk")
        #expect(onAirBack.missing == nil)
        // Plugging in a camera while on air with no camera live never puts it on air unasked.
        let onAirNoCamera = CaptureDeviceResolver.resolveRefresh(
            .camera, currentID: nil, missingID: nil, neverChosen: true, isOnAir: true,
            connected: [builtInCam], knownNames: names
        )
        #expect(onAirNoCamera.deviceID == nil)
        #expect(onAirNoCamera.missing == nil)
        // Off air with no explicit choice keeps the existing fallback behaviour.
        let offAirFallback = CaptureDeviceResolver.resolveRefresh(
            .camera, currentID: "cam-desk", missingID: nil, neverChosen: true, isOnAir: false,
            connected: [builtInCam], knownNames: names
        )
        #expect(offAirFallback.deviceID == "cam-builtin")
        #expect(offAirFallback.missing == nil)
        // The camera feed notice names the disconnected camera in plain words.
        #expect(CameraFeedNotice(sourceName: "Sony ZV-E10").message
            == "Sony ZV-E10 isn’t connected. People can’t see it now.")
    }
}
