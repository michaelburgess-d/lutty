import Foundation
import LuttyCore

/// What Lutty says about being live: one value behind the top strip, the control strip and the menu bar, so they
/// can never disagree.
///
/// Three rules hold everywhere:
/// - Recording and being on air are separate facts. One never hides the other.
/// - Lutty sends pictures to a meeting, never a voice. "Muted" therefore always names the recording.
/// - A failure outranks an idle state: "Not Recording" stays until it is read.
public struct LiveState: Equatable, Sendable {
    public enum Recording: Equatable, Sendable {
        case idle
        case starting
        case countdown(Int)
        case recording
        case saving

        /// A take is under way in some form, from the countdown to its files being finished.
        public var isActive: Bool { self != .idle }
    }

    public var recording: Recording
    /// Time since the take started, already formatted, such as `03:12`.
    public var recordingElapsed: String
    public var isOnAir: Bool
    /// Time since going on air, already formatted, such as `12:04`.
    public var onAirElapsed: String
    /// The setup, or the take under way, includes a microphone.
    public var recordsMicrophone: Bool
    /// Lutty's own recording leaves the voice out. A meeting is never affected.
    public var recordingMicrophoneMuted: Bool
    /// Something is wrong with the take under way, such as a lost source.
    public var hasRecordingProblem: Bool
    /// The last start failed and the person hasn't dismissed it.
    public var hasStartFailure: Bool
    /// The broadcast ended by itself or never began, and the person hasn't dismissed it.
    public var hasOnAirProblem: Bool

    public init(
        recording: Recording = .idle,
        recordingElapsed: String = "00:00",
        isOnAir: Bool = false,
        onAirElapsed: String = "00:00",
        recordsMicrophone: Bool = true,
        recordingMicrophoneMuted: Bool = false,
        hasRecordingProblem: Bool = false,
        hasStartFailure: Bool = false,
        hasOnAirProblem: Bool = false
    ) {
        self.recording = recording
        self.recordingElapsed = recordingElapsed
        self.isOnAir = isOnAir
        self.onAirElapsed = onAirElapsed
        self.recordsMicrophone = recordsMicrophone
        self.recordingMicrophoneMuted = recordingMicrophoneMuted
        self.hasRecordingProblem = hasRecordingProblem
        self.hasStartFailure = hasStartFailure
        self.hasOnAirProblem = hasOnAirProblem
    }

    public var isLive: Bool { recording.isActive || isOnAir }

    /// The voice is being, or will be, left out of a recording.
    public var leavesVoiceOut: Bool { recordsMicrophone && recordingMicrophoneMuted }
}

// MARK: - Menu bar

extension LiveState {
    public enum MenuBarBadge: Equatable, Sendable {
        case recording
        case onAir
        case warning
    }

    public struct MenuBarStatus: Equatable, Sendable {
        /// Beside the icon. Starts with the space that separates them.
        public let title: String
        public let badge: MenuBarBadge?
        public let spoken: String
    }

    /// The menu bar item while live or after a failed start. `nil` when there is nothing live to show.
    public var menuBarStatus: MenuBarStatus? {
        var titles: [String] = []
        var spoken: [String] = []
        var badge: MenuBarBadge?

        switch recording {
        case .idle:
            if hasStartFailure {
                titles.append("Not Recording")
                spoken.append("the last recording didn’t start")
                badge = .warning
            }
        case .starting:
            titles.append("Starting…")
            spoken.append("starting to record")
            badge = .recording
        case .countdown(let count):
            titles.append("\(count)…")
            spoken.append("recording starts in \(count)")
            badge = .recording
        case .recording:
            titles.append(recordingElapsed)
            spoken.append("recording, \(recordingElapsed)")
            badge = hasRecordingProblem ? .warning : .recording
            if hasRecordingProblem { spoken.append("with a problem") }
        case .saving:
            titles.append("Saving…")
            spoken.append("saving the recording")
        }

        if recording.isActive, recording != .saving, leavesVoiceOut {
            titles.append("Rec Mic Off")
            spoken.append("recording mic muted")
        }

        if isOnAir {
            titles.append("On Air")
            spoken.append("on air, \(onAirElapsed)")
            if badge == nil { badge = .onAir }
        } else if hasOnAirProblem {
            titles.append("Off Air")
            spoken.append("off air, with a problem")
            badge = .warning
        }

        guard !titles.isEmpty else { return nil }
        return MenuBarStatus(
            title: " " + titles.joined(separator: " · "),
            badge: badge,
            spoken: "Lutty, " + spoken.joined(separator: ", ")
        )
    }
}

// MARK: - Indicators

extension LiveState {
    /// One live fact, shown as its own pill with its own way to stop it.
    public struct Indicator: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            case recording
            case onAir
        }

        public let kind: Kind
        /// The state on its own, for a narrow strip.
        public let shortText: String
        public let text: String
        public let spoken: String
        public let isWarning: Bool
        /// The button that ends it. `nil` while there is nothing to press, such as during saving.
        public let stopTitle: String?

        public var id: Kind { kind }
    }

    /// Recording first, then on air. Both appear when both are true.
    public var indicators: [Indicator] {
        var result: [Indicator] = []
        switch recording {
        case .idle:
            break
        case .starting:
            result.append(Indicator(kind: .recording, shortText: "Starting…", text: "Starting…",
                                    spoken: "Starting to record", isWarning: false, stopTitle: nil))
        case .countdown(let count):
            result.append(Indicator(kind: .recording, shortText: "\(count)…", text: "Recording in \(count)…",
                                    spoken: "Recording starts in \(count)", isWarning: false,
                                    stopTitle: "Cancel Countdown"))
        case .recording:
            let muted = leavesVoiceOut ? ", recording mic muted" : ""
            result.append(Indicator(
                kind: .recording,
                shortText: recordingElapsed,
                text: "Recording \(recordingElapsed)",
                spoken: "Recording, \(recordingElapsed)\(muted)" + (hasRecordingProblem ? ", with a problem" : ""),
                isWarning: hasRecordingProblem,
                stopTitle: "Stop Recording"))
        case .saving:
            result.append(Indicator(kind: .recording, shortText: "Saving…", text: "Saving…",
                                    spoken: "Saving the recording", isWarning: false, stopTitle: nil))
        }
        if isOnAir {
            result.append(Indicator(
                kind: .onAir,
                shortText: "On Air",
                text: "On Air \(onAirElapsed)",
                spoken: "On air, \(onAirElapsed)",
                isWarning: false,
                stopTitle: "Go Off Air"))
        }
        return result
    }
}

// MARK: - Recording microphone

/// The one microphone switch Lutty has. It leaves the voice out of Lutty's recording and nothing else.
public struct RecordingMicrophoneControl: Equatable, Sendable {
    public let title: String
    /// What it does now, for a tooltip and a spoken hint.
    public let detail: String
    public let isOff: Bool
    /// Why it can't be used. `nil` when it can.
    public let disabledReason: String?

    public var isEnabled: Bool { disabledReason == nil }

    public static let meetingAppControlsMicrophone = "Your meeting app controls your microphone. Mute there."
}

extension LiveState {
    public var recordingMicrophone: RecordingMicrophoneControl {
        // A mute that is already on can always be turned off, so nobody is stuck with a silent next take.
        if recordingMicrophoneMuted {
            let detail = switch (recording.isActive, isOnAir) {
            case (true, true): "Your voice is left out of the recording. Your meeting can still hear you."
            case (true, false): "Your voice is left out of the recording. Click to record it again."
            case (false, true): "Your next recording will leave your voice out. Your meeting can still hear you."
            case (false, false): "Your next recording will leave your voice out. Click to include it."
            }
            return RecordingMicrophoneControl(title: "Recording Mic Off", detail: detail, isOff: true,
                                              disabledReason: nil)
        }
        if isOnAir, !recording.isActive {
            return RecordingMicrophoneControl(
                title: "Mic",
                detail: RecordingMicrophoneControl.meetingAppControlsMicrophone,
                isOff: false,
                disabledReason: RecordingMicrophoneControl.meetingAppControlsMicrophone)
        }
        guard recordsMicrophone else {
            return RecordingMicrophoneControl(
                title: "Recording Mic",
                detail: "No microphone is chosen, so nothing records your voice.",
                isOff: false,
                disabledReason: "Choose a microphone in Sources first. Nothing records your voice now.")
        }
        return RecordingMicrophoneControl(
            title: "Recording Mic",
            detail: isOnAir
                ? "Silences your voice in the recording only. Your meeting can still hear you."
                : "Leaves your voice out of the recording. Click again to include it.",
            isOff: false,
            disabledReason: nil)
    }

    /// Shown wherever a take can start or is running while the voice is left out.
    public var mutedRecordingNotice: String? {
        guard leavesVoiceOut else { return nil }
        if recording == .recording {
            return isOnAir
                ? "Recording mic muted. Your meeting can still hear you."
                : "Recording mic muted. Your voice is not being recorded."
        }
        return "Recording mic muted. Your voice will not be recorded."
    }
}

// MARK: - Record while on air

/// Rules for recording a take together with going on air.
public enum RecordWhileOnAirRule {
    public static let title = "Record while on air"

    /// The choice is read once, when going on air, so changing it later would do nothing.
    public static func disabledReason(isOnAir: Bool) -> String? {
        isOnAir ? "Go off air to change this. To record now, use Record." : nil
    }
}

// MARK: - Stop cue

/// What the global Stop cue ends. A take and a broadcast are ended separately, so finishing a recording never
/// drops a meeting, unless the person chose in Settings that Stop ends both.
public enum StopCueOutcome: Equatable, Sendable {
    case stopRecording
    case stopRecordingAndGoOffAir
    case goOffAir
    case nothing

    public static func resolve(
        recording: LiveState.Recording, isOnAir: Bool, whileOnAir choice: StopCueChoice
    ) -> StopCueOutcome {
        switch recording {
        case .starting, .countdown, .recording:
            return isOnAir && choice == .recordingAndBroadcast ? .stopRecordingAndGoOffAir : .stopRecording
        case .saving:
            // A second press while the take is being saved must not take the person off air.
            return .nothing
        case .idle:
            return isOnAir ? .goOffAir : .nothing
        }
    }

    /// What the Stop cue does now, for the tooltip of the button beside it.
    public static func detail(
        recording: LiveState.Recording, isOnAir: Bool, key: String, whileOnAir choice: StopCueChoice
    ) -> String {
        switch resolve(recording: recording, isOnAir: isOnAir, whileOnAir: choice) {
        case .stopRecordingAndGoOffAir:
            return "\(key) stops the recording and goes off air from any app."
        case .stopRecording:
            return isOnAir
                ? "\(key) stops the recording from any app. You stay on air."
                : "\(key) stops the recording from any app."
        case .goOffAir:
            return "\(key) goes off air from any app."
        case .nothing:
            return "\(key) has nothing to stop now."
        }
    }
}

// MARK: - Option-click

/// What Option-click on the menu bar icon does for going on air. One stray click can end a broadcast, but never
/// start one.
public enum OptionClickOnAirOutcome: Equatable, Sendable {
    case goOffAir
    case showGoOnAir

    public static func resolve(isOnAir: Bool) -> OptionClickOnAirOutcome {
        isOnAir ? .goOffAir : .showGoOnAir
    }
}

// MARK: - Sleep guard

/// Whether Lutty should keep the Mac awake for live work. Ends only when neither recording nor broadcast is active.
public enum SleepGuardPolicy {
    public static func shouldHold(isRecording: Bool, isOnAir: Bool) -> Bool {
        isRecording || isOnAir
    }

    public static func reason(isRecording: Bool, isOnAir: Bool) -> String? {
        switch (isRecording, isOnAir) {
        case (true, true): "Lutty is recording and on air"
        case (true, false): "Lutty is recording"
        case (false, true): "Lutty is on air"
        case (false, false): nil
        }
    }
}

// MARK: - Background analysis pause

/// Plain pause reason for background analysis while Lutty is on air or recording.
public enum LiveActivityPause: Equatable, Sendable {
    case onAir
    case recording

    public var statusLine: String {
        switch self {
        case .onAir: "Paused while you’re on air"
        case .recording: "Paused while recording"
        }
    }

    public static func current(isOnAir: Bool, recording: LiveState.Recording) -> LiveActivityPause? {
        if isOnAir { return .onAir }
        if recording.isActive { return .recording }
        return nil
    }
}
