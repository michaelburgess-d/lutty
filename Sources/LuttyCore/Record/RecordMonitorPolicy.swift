import Foundation

/// Record tab section evaluated by `RecordMonitorPolicy`.
public enum RecordMonitorSection: String, Codable, CaseIterable, Hashable, Sendable {
    case capture
    case composite
    case stream

    /// Only Capture runs live camera, microphone meter, and screen preview monitors.
    public var usesLivePreview: Bool {
        self == .capture
    }
}

/// Recording lifecycle phase evaluated by `RecordMonitorPolicy`.
public enum RecordMonitorPhase: String, Codable, CaseIterable, Hashable, Sendable {
    case idle
    case preparing
    case countdown
    case starting
    case recording
    case finalising
    case review

    /// True while `releaseMonitors()` owns teardown cleanly before capture begins.
    public var isReleasingForRecording: Bool {
        self == .preparing || self == .starting
    }
}

/// Complete state snapshot evaluated by `RecordMonitorPolicy`.
///
/// Crucially, `appActive == false` (e.g. switching to another app via `⌘Tab`) does **not**
/// suspend live monitors as long as `windowVisible == true`, `stageVisible == true`,
/// `section == .capture`, `phase == .idle`, and `previewPaused == false`.
public struct RecordMonitorInput: Equatable, Hashable, Sendable {
    public var stageVisible: Bool
    public var section: RecordMonitorSection
    public var phase: RecordMonitorPhase
    /// Whether Lutty is the frontmost active application (`NSApplication.isActive`).
    /// Deliberately does **not** gate monitors while `windowVisible == true` so `⌘Tab` keeps previews alive.
    public var appActive: Bool
    /// Whether a main Lutty window is visible on screen (not miniaturized or fully occluded).
    public var windowVisible: Bool
    /// Explicit user Pause Preview toggle.
    public var previewPaused: Bool
    public var hasCamera: Bool
    public var cameraAuthorized: Bool
    public var hasMicrophone: Bool
    public var microphoneAuthorized: Bool
    public var hasScreen: Bool
    /// True when Screen Recording TCC is authorized OR a per-session `SCContentSharingPicker` filter is active.
    public var screenAuthorizedOrPicker: Bool

    public init(
        stageVisible: Bool,
        section: RecordMonitorSection,
        phase: RecordMonitorPhase,
        appActive: Bool,
        windowVisible: Bool,
        previewPaused: Bool = false,
        hasCamera: Bool = false,
        cameraAuthorized: Bool = false,
        hasMicrophone: Bool = false,
        microphoneAuthorized: Bool = false,
        hasScreen: Bool = false,
        screenAuthorizedOrPicker: Bool = false
    ) {
        self.stageVisible = stageVisible
        self.section = section
        self.phase = phase
        self.appActive = appActive
        self.windowVisible = windowVisible
        self.previewPaused = previewPaused
        self.hasCamera = hasCamera
        self.cameraAuthorized = cameraAuthorized
        self.hasMicrophone = hasMicrophone
        self.microphoneAuthorized = microphoneAuthorized
        self.hasScreen = hasScreen
        self.screenAuthorizedOrPicker = screenAuthorizedOrPicker
    }
}

/// Directed action for an individual live preview/meter monitor.
public enum RecordMonitorAction: String, Codable, Equatable, Hashable, Sendable {
    /// Start or keep this monitor running.
    case run
    /// Stop this monitor immediately.
    case stop
    /// Leave monitor teardown to `releaseMonitors()` during `.preparing` / `.starting` transitions.
    case holdForRelease
    /// Keep live level display attached to the active recording coordinator rather than resetting it.
    case holdForRecording
}

/// User-facing reason why Capture live preview monitors are currently suspended.
public enum RecordPreviewSuspensionReason: String, Codable, Equatable, Hashable, Sendable {
    case pausedByUser
    case windowOccluded
    case recordingTransition
    case inactiveStage
}

/// Evaluated actions for camera preview, microphone meter, and live screen preview monitors.
public struct RecordMonitorDecision: Equatable, Hashable, Sendable {
    public let monitorsAllowed: Bool
    public let camera: RecordMonitorAction
    public let microphone: RecordMonitorAction
    public let screen: RecordMonitorAction
    public let suspensionReason: RecordPreviewSuspensionReason?

    public init(
        monitorsAllowed: Bool,
        camera: RecordMonitorAction,
        microphone: RecordMonitorAction,
        screen: RecordMonitorAction,
        suspensionReason: RecordPreviewSuspensionReason?
    ) {
        self.monitorsAllowed = monitorsAllowed
        self.camera = camera
        self.microphone = microphone
        self.screen = screen
        self.suspensionReason = suspensionReason
    }
}

/// Pure continuity policy governing Capture's live camera preview, microphone meter, and screen preview.
///
/// Implements Plan 89's `⌘Tab` continuity and window-occlusion rules:
/// - Switching to another app (`appActive == false`) keeps live monitors running while `windowVisible == true`.
/// - Window miniaturization or full occlusion (`windowVisible == false`) pauses all monitors cleanly.
/// - Explicit user Pause Preview (`previewPaused == true`) pauses all monitors cleanly.
/// - Leaving Capture (`section != .capture` or `!stageVisible`) stops all monitors cleanly.
/// - Recording start transitions (`phase == .preparing` or `.starting`) hold for `releaseMonitors()` to await clean teardown.
public enum RecordMonitorPolicy {
    public static func evaluate(_ input: RecordMonitorInput) -> RecordMonitorDecision {
        // Deliberately excludes `input.appActive` so Cmd-Tab keeps live camera, mic, and screen previews running
        // whenever Lutty's window remains visible on screen or a secondary display.
        let monitorsAllowed = input.stageVisible
            && input.section.usesLivePreview
            && input.phase == .idle
            && input.windowVisible
            && !input.previewPaused

        let releasing = input.phase.isReleasingForRecording

        let cameraAction: RecordMonitorAction
        if monitorsAllowed, input.hasCamera, input.cameraAuthorized {
            cameraAction = .run
        } else if releasing {
            cameraAction = .holdForRelease
        } else {
            cameraAction = .stop
        }

        let microphoneAction: RecordMonitorAction
        if monitorsAllowed, input.hasMicrophone, input.microphoneAuthorized {
            microphoneAction = .run
        } else if releasing {
            microphoneAction = .holdForRelease
        } else if input.phase == .recording {
            microphoneAction = .holdForRecording
        } else {
            microphoneAction = .stop
        }

        let screenAction: RecordMonitorAction
        if monitorsAllowed, input.hasScreen, input.screenAuthorizedOrPicker {
            screenAction = .run
        } else if releasing {
            screenAction = .holdForRelease
        } else {
            screenAction = .stop
        }

        let suspensionReason: RecordPreviewSuspensionReason?
        if monitorsAllowed {
            suspensionReason = nil
        } else if releasing || input.phase == .countdown || input.phase == .recording || input.phase == .finalising {
            suspensionReason = .recordingTransition
        } else if !input.stageVisible || !input.section.usesLivePreview || input.phase != .idle {
            suspensionReason = .inactiveStage
        } else if input.previewPaused {
            suspensionReason = .pausedByUser
        } else if !input.windowVisible {
            suspensionReason = .windowOccluded
        } else {
            suspensionReason = .inactiveStage
        }

        return RecordMonitorDecision(
            monitorsAllowed: monitorsAllowed,
            camera: cameraAction,
            microphone: microphoneAction,
            screen: screenAction,
            suspensionReason: suspensionReason
        )
    }
}
