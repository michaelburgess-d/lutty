import AppKit
import AVFoundation
import Combine
import CoreMedia
import Darwin
import LuttyCore
import os
import SwiftUI
import UniformTypeIdentifiers

/// The Record tab's subtabs (plan 82). Capture records; Composite (plan 80) and Stream (plan 83) arrive later.
enum RecordSection: String, CaseIterable, Identifiable {
    case capture, composite, stream

    var id: Self { self }

    var title: String {
        switch self {
        case .capture: "Capture"
        case .composite: "Composite"
        case .stream: "Stream"
        }
    }

    var shortcut: ShortcutAction {
        switch self {
        case .capture: .recordCaptureTab
        case .composite: .recordCompositeTab
        case .stream: .recordStreamTab
        }
    }

    var detail: String {
        switch self {
        case .capture: "Choose a camera, microphone and screen, then record them as separate, synced files."
        case .composite: "Arrange your recordings with layouts, switch between them, add title cards and export one video."
        case .stream: "Show your composition live in a video call. Coming soon."
        }
    }
}

/// Where a recording is. Recording is not an edit, so none of this is undoable.
enum RecordPhase: Equatable {
    /// Setting up. The camera preview and microphone meter run while the Capture stage is on screen.
    case idle
    /// Asking for camera, microphone or screen permission before the countdown.
    case preparing
    /// The 3-second countdown, cancelable.
    case countdown(Int)
    /// The streams are starting together.
    case starting
    case recording
    /// The streams have stopped and the files are being finished.
    case finalising
    /// The take's summary and player.
    case review
}

/// What the Screen picker chose. Saved as text in `RecordPreferences.screen`.
enum RecordScreenSelection: Hashable {
    case none
    /// Ephemeral per-session selection from macOS `SCContentSharingPicker`. Never persisted across launches.
    case picker
    case display(UInt32)
    case window(UInt32)
    case application(String, displayID: UInt32? = nil)

    init(saved: String?) {
        guard let saved, let colon = saved.firstIndex(of: ":") else {
            self = .none
            return
        }
        let kind = saved[..<colon]
        let value = String(saved[saved.index(after: colon)...])
        switch kind {
        case "display": self = UInt32(value).map(Self.display) ?? .none
        case "window": self = UInt32(value).map(Self.window) ?? .none
        case "app":
            if value.isEmpty {
                self = .none
            } else if let at = value.lastIndex(of: "@"),
                      let parsedDisplay = UInt32(value[value.index(after: at)...]) {
                let bundle = String(value[..<at])
                self = bundle.isEmpty ? .none : .application(bundle, displayID: parsedDisplay)
            } else {
                self = .application(value, displayID: nil)
            }
        default: self = .none
        }
    }

    var saved: String {
        switch self {
        case .none, .picker: RecordPreferences.none
        case .display(let id): "display:\(id)"
        case .window(let id): "window:\(id)"
        case .application(let bundle, let displayID):
            if let displayID { "app:\(bundle)@\(displayID)" } else { "app:\(bundle)" }
        }
    }

    var choice: RecordScreenChoice? {
        switch self {
        case .none, .picker: nil
        case .display(let id): .display(id: id)
        case .window(let id): .window(id: id)
        case .application(let bundle, let displayID):
            .application(bundleIdentifier: bundle, displayID: displayID)
        }
    }
}

/// An unfinished (`.inProgress`) take found in the sessions folder that can be recovered.
struct RecordUnfinishedTake: Identifiable, Equatable, Sendable {
    var id: String { takeDirectory.path }
    let takeDirectory: URL
    let name: String
    let takeNumber: Int
    let sessionFolderName: String
}

/// Producer-side audio meter throttle (20 Hz / 50 ms) that coalesces readings synchronously on the
/// capture callback thread before hopping to `@MainActor`. Preserves peak levels across coalesced
/// callbacks and forwards clipping transitions immediately.
final class RecordAudioMeterThrottle: Sendable {
    private struct State: Sendable {
        var lastDeliveredHostNS: Int64 = .min
        var lastWasClipping = false
        var pendingPeakLinear: Float = 0
        var pendingPeakDBFS: Float = RecordAudioMeterReading.silenceFloorDBFS
        var pendingRMSLinear: Float = 0
        var pendingRMSDBFS: Float = RecordAudioMeterReading.silenceFloorDBFS
        var hasPending = false
    }

    private let intervalNS: Int64
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(intervalMilliseconds: Int64 = 50) {
        self.intervalNS = max(1, intervalMilliseconds) * 1_000_000
    }

    func filter(_ reading: RecordAudioMeterReading) -> RecordAudioMeterReading? {
        state.withLock { state in
            let mergedPeakLinear = state.hasPending ? max(state.pendingPeakLinear, reading.peakLinear) : reading.peakLinear
            let mergedPeakDBFS = state.hasPending ? max(state.pendingPeakDBFS, reading.peakDBFS) : reading.peakDBFS
            let mergedRMSLinear = state.hasPending ? max(state.pendingRMSLinear, reading.rmsLinear) : reading.rmsLinear
            let mergedRMSDBFS = state.hasPending ? max(state.pendingRMSDBFS, reading.rmsDBFS) : reading.rmsDBFS

            let clippingTransition = reading.isClipping && !state.lastWasClipping
            let elapsedEnough = state.lastDeliveredHostNS == .min
                || (reading.hostNanoseconds - state.lastDeliveredHostNS) >= intervalNS
                || reading.hostNanoseconds < state.lastDeliveredHostNS

            if clippingTransition || elapsedEnough {
                state.lastDeliveredHostNS = reading.hostNanoseconds
                state.lastWasClipping = reading.isClipping
                state.hasPending = false
                state.pendingPeakLinear = 0
                state.pendingPeakDBFS = RecordAudioMeterReading.silenceFloorDBFS
                state.pendingRMSLinear = 0
                state.pendingRMSDBFS = RecordAudioMeterReading.silenceFloorDBFS
                return RecordAudioMeterReading(
                    peakLinear: mergedPeakLinear,
                    rmsLinear: mergedRMSLinear,
                    peakDBFS: mergedPeakDBFS,
                    rmsDBFS: mergedRMSDBFS,
                    hostNanoseconds: reading.hostNanoseconds
                )
            } else {
                state.pendingPeakLinear = mergedPeakLinear
                state.pendingPeakDBFS = mergedPeakDBFS
                state.pendingRMSLinear = mergedRMSLinear
                state.pendingRMSDBFS = mergedRMSDBFS
                state.hasPending = true
                return nil
            }
        }
    }
}

/// A stream problem during a take, such as an unplugged camera. The streams still live keep recording; when none
/// remain, the take stops by itself.
struct RecordFault: Identifiable, Equatable {
    let id = UUID()
    let stream: RecordStreamKind?
    var message: String
    let elapsed: TimeInterval
}

/// A Mark in a take, in seconds from its start. Saved in the manifest as a `.mark` cue; this is only for display.
struct RecordMark: Identifiable, Equatable {
    let id = UUID()
    let elapsed: TimeInterval
}

/// A background or content file saved with a take, for the review.
struct RecordTakeAttachment: Identifiable, Equatable {
    let id: String
    let title: String
    let fileName: String
    /// True when the file was copied into the session folder.
    let copied: Bool
    /// Why the copy failed, when it did. The take then refers to the file where it is.
    let copyError: String?
}

/// One file of a finished take, for the review.
struct RecordTakeFile: Identifiable, Equatable {
    var id: String { fileName }
    let kind: RecordStreamKind
    let fileName: String
    let url: URL
    let duration: TimeInterval?
    let bytes: Int64?
    let status: String
    let problem: String?
    let hasVideo: Bool
}

/// A finished (or failed) take.
struct RecordTakeSummary: Equatable {
    let name: String
    let takeNumber: Int?
    let takeDirectory: URL?
    let sessionFolder: URL
    let files: [RecordTakeFile]
    let duration: TimeInterval
    let marks: [RecordMark]
    let totalCueCount: Int
    let layoutCueCount: Int
    let redoCueCount: Int
    let hasPointerLog: Bool
    /// The layout saved with the take, by name.
    let layoutName: String?
    let attachments: [RecordTakeAttachment]
    let faults: [RecordFault]
    let status: String
    /// Why the take did not finish cleanly, when it did not.
    let problem: String?

    var title: String { takeNumber.map { "Take \($0)" } ?? "Take" }
}

/// One built-in layout, for the Layout picker.
struct RecordLayoutOption: Identifiable, Hashable {
    let id: String
    let name: String
    let number: Int
}

/// One slot of the chosen layout placed on the preview, labelled with the source it shows.
struct RecordLayoutSlot: Identifiable {
    enum Shape: Equatable {
        case rectangle
        case rounded(Double)
        case circle
    }

    let id: String
    let title: String
    let symbol: String
    let rect: CGRect
    let shape: Shape
    let isCamera: Bool
    /// False when no source is chosen for the slot yet.
    let filled: Bool
}

/// The Record tab's state (plan 82): the subtab, the Capture setup, permissions, the live meter and preview, the
/// recording itself and the last take's review. A recording keeps running across subtab and tab switches; the Jobs
/// tray, the floating control strip and the menu-bar item show it.
@MainActor
final class RecordWorkspace: ObservableObject {
    /// The Record tab's model once it exists, so quitting can ask about a recording without creating it.
    private(set) static weak var loaded: RecordWorkspace?

    /// Shared Composite project and Route A playback/export engine (plan 80).
    let composite: CompositeWorkspace

    @Published var section = RecordSection.capture {
        didSet {
            if oldValue == .composite && section != .composite {
                composite.pause()
            }
            refreshMonitors()
        }
    }
    @Published private(set) var phase = RecordPhase.idle { didSet { refreshMonitors() } }

    // MARK: Setup

    @Published private(set) var cameras: [RecordCaptureDeviceDescriptor] = []
    @Published private(set) var microphones: [RecordCaptureDeviceDescriptor] = []
    @Published private(set) var screenTargets: RecordScreenShareableTargets?
    @Published private(set) var loadingScreenTargets = false
    @Published private(set) var screenTargetsError: String?
    /// Ephemeral filter delivered by `SCContentSharingPicker` for the current session.
    @Published private(set) var pickerScreenFilter: RecordPrebuiltScreenFilter?
    @Published private(set) var pickerScreenError: String?

    /// Nil is None.
    @Published var cameraID: String? { didSet { setupChanged(cameraID != oldValue) } }
    @Published var microphoneID: String? { didSet { setupChanged(microphoneID != oldValue) } }
    @Published var screen = RecordScreenSelection.none {
        didSet {
            if screen != .picker {
                if pickerScreenFilter != nil { pickerScreenFilter = nil }
                if pickerScreenError != nil { pickerScreenError = nil }
            }
            setupChanged(screen != oldValue)
        }
    }
    @Published var systemAudio = false { didSet { setupChanged(systemAudio != oldValue) } }
    @Published var separateVoiceFile = false { didSet { setupChanged(separateVoiceFile != oldValue) } }
    @Published var cameraCodec = RecordVideoCodecChoice.hevc { didSet { setupChanged(cameraCodec != oldValue) } }
    @Published var screenCodec = RecordVideoCodecChoice.hevc { didSet { setupChanged(screenCodec != oldValue) } }
    @Published var screenFrameRate = 30 { didSet { setupChanged(screenFrameRate != oldValue) } }
    @Published var screenFullRetina = false { didSet { setupChanged(screenFullRetina != oldValue) } }
    @Published var showsCursor = true { didSet { setupChanged(showsCursor != oldValue) } }
    @Published var recordPointerLog = false { didSet { setupChanged(recordPointerLog != oldValue) } }
    @Published var background: URL? { didSet { setupChanged(background != oldValue) } }
    @Published var content1: URL? { didSet { setupChanged(content1 != oldValue) } }
    @Published var content2: URL? { didSet { setupChanged(content2 != oldValue) } }
    @Published var copyAttachments = false { didSet { setupChanged(copyAttachments != oldValue) } }
    @Published var layoutID = "presenter" {
        didSet {
            if layoutID != oldValue {
                composite.syncLayoutFromCapture(layoutID)
            }
            setupChanged(layoutID != oldValue)
        }
    }
    @Published var sessionsFolder: URL {
        didSet {
            let changed = sessionsFolder != oldValue
            setupChanged(changed)
            if changed, !loadingSetup {
                recoveryNotice = nil
                scanUnfinishedTakes()
            }
        }
    }
    @Published var name: String { didSet { nameChanged(name != oldValue) } }

    @Published private(set) var permissions: [RecordStreamKind: RecordCaptureAuthorizationStatus] = [:]
    /// Set after a screen permission request, which needs Lutty to be reopened before it takes effect.
    @Published private(set) var screenPermissionRequested = false

    /// What the current setup would record, or nil when nothing is chosen or the setup is invalid.
    @Published private(set) var plan: RecordPlan?
    @Published private(set) var planError: String?
    @Published private(set) var freeBytes: Int64?
    /// The Save To folder is on a volume that is not mounted, such as an unplugged drive.
    @Published private(set) var saveVolumeMissing = false
    /// Rolling observed write rate in bytes/min during active recording, guarding against bitrates exceeding plan.
    @Published private(set) var observedBytesPerMinute: Double?

    // MARK: Recovery

    @Published private(set) var unfinishedTakes: [RecordUnfinishedTake] = []
    @Published private(set) var recoveringTakePath: String?
    @Published private(set) var recoveryNotice: String?

    // MARK: Live meter and preview

    @Published private(set) var micLevel: RecordAudioMeterReading?
    @Published private(set) var monitorError: String?
    let cameraPreview = RecordCameraPreview()
    private var stageVisible = false
    /// Lutty is the active app. The preview and meter pause while it is not.
    private var appActive = NSApp?.isActive ?? true
    /// Some Lutty window is at least partly visible. The preview and meter pause while every window is covered.
    private var windowVisible = true
    private var monitor: RecordAVCaptureController?
    /// Meter starts and stops still under way, so the recording can wait for the microphone to be closed.
    private var micTasks: [UUID: Task<Void, Never>] = [:]

    // MARK: Recording

    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var faults: [RecordFault] = []
    @Published private(set) var marks: [RecordMark] = []
    @Published private(set) var cueCount = 0
    @Published private(set) var lastCueFeedback: String?
    @Published private(set) var globalHotKeyWarning: String?
    @Published private(set) var startError: String?
    @Published private(set) var diskWarning: String?
    @Published private(set) var review: RecordTakeSummary?
    @Published private(set) var reviewFile: RecordTakeFile?
    @Published private(set) var reviewPlayer: AVPlayer?
    @Published private(set) var reviewError: String?
    /// Discard Take's confirmation is showing. (The app avoids `@State`: Command Line Tools lack SwiftUI's macros.)
    @Published var confirmingDiscard = false

    private final class SavedWindowSharing: @unchecked Sendable {
        weak var window: NSWindow?
        let sharingType: NSWindow.SharingType

        init(window: NSWindow, sharingType: NSWindow.SharingType) {
            self.window = window
            self.sharingType = sharingType
        }
    }

    /// Thread-safe teardown storage so `nonisolated deinit` can cleanly remove observers, end sleep assertions,
    /// cancel background tasks, and restore temporarily excluded windows under Swift 6 strict concurrency.
    private final class CleanupStorage: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var observers: [NSObjectProtocol] = []
        private var workspaceObservers: [NSObjectProtocol] = []
        private var sleepActivity: NSObjectProtocol?
        private var excludedWindows: [SavedWindowSharing] = []
        private var tasks: [String: Task<Void, Never>] = [:]

        func addObserver(_ token: NSObjectProtocol) {
            lock.lock()
            observers.append(token)
            lock.unlock()
        }

        func addWorkspaceObserver(_ token: NSObjectProtocol) {
            lock.lock()
            workspaceObservers.append(token)
            lock.unlock()
        }

        func setSleepActivity(_ activity: NSObjectProtocol?) {
            lock.lock()
            sleepActivity = activity
            lock.unlock()
        }

        func hasSleepActivity() -> Bool {
            lock.lock()
            let present = sleepActivity != nil
            lock.unlock()
            return present
        }

        func takeSleepActivity() -> NSObjectProtocol? {
            lock.lock()
            let existing = sleepActivity
            sleepActivity = nil
            lock.unlock()
            return existing
        }

        func appendExcludedWindowIfNeeded(_ window: NSWindow, originalSharingType: NSWindow.SharingType) -> Bool {
            lock.lock()
            excludedWindows.removeAll { $0.window == nil }
            if excludedWindows.contains(where: { $0.window === window }) {
                lock.unlock()
                return false
            }
            excludedWindows.append(SavedWindowSharing(window: window, sharingType: originalSharingType))
            lock.unlock()
            return true
        }

        func takeExcludedWindows() -> [SavedWindowSharing] {
            lock.lock()
            let existing = excludedWindows
            excludedWindows = []
            lock.unlock()
            return existing
        }

        func setTask(_ task: Task<Void, Never>?, forKey key: String) {
            lock.lock()
            tasks[key] = task
            lock.unlock()
        }

        func tearDown() {
            lock.lock()
            let defaultTokens = observers
            let workspaceTokens = workspaceObservers
            let activity = sleepActivity
            let windows = excludedWindows
            let runningTasks = Array(tasks.values)
            observers = []
            workspaceObservers = []
            sleepActivity = nil
            excludedWindows = []
            tasks = [:]
            lock.unlock()

            for task in runningTasks { task.cancel() }
            for token in defaultTokens { NotificationCenter.default.removeObserver(token) }
            for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            if !windows.isEmpty {
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        for entry in windows { entry.window?.sharingType = entry.sharingType }
                    }
                } else {
                    Task { @MainActor in
                        for entry in windows { entry.window?.sharingType = entry.sharingType }
                    }
                }
            }
        }
    }

    private let jobs: BackgroundJobs
    private let authorizer = SystemRecordCapturePermissionAuthorizer()
    private let discovery = SystemRecordCaptureDeviceDiscovery()
    private let screenSharingPicker = RecordScreenSharingPickerController()
    private let globalHotKeys = RecordGlobalHotKeys()
    private let cleanupStorage = CleanupStorage()
    private var coordinator: RecordLiveCaptureCoordinator?
    private var activePlan: RecordPlan?
    /// The take number the coordinator gave the recording, once it started.
    private var activeTakeNumber: Int?
    private var takeDirectory: URL?
    private var recordingStartHostNS: Int64?
    private var recordingOriginHostNS: Int64?
    private var flowTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var setupPlanTask: Task<Void, Never>?
    private var setupPlanGeneration: UInt64 = 0
    private var diskTask: Task<Void, Never>?
    private var diskGeneration: UInt64 = 0
    private var recoveryScanTask: Task<Void, Never>?
    private var recoveryScanGeneration: UInt64 = 0
    private var nameDebounceTask: Task<Void, Never>?
    private var diskWriteSamples: [(elapsedSeconds: Double, bytes: Int64)] = []
    private var discardingTake = false
    private var pickerWindowExclusionActive = false
    private var jobID: UUID?
    private var lastDiskCheckHostNS: Int64 = 0
    private var loadingSetup = true
    private lazy var controls = RecordControlStrip(record: self)

    init(jobs: BackgroundJobs) {
        self.jobs = jobs
        let saved = LuttySettings.shared.record
        let initialLayout = saved.layoutID.flatMap { id in Self.layoutOptions.contains { $0.id == id } ? id : nil } ?? "presenter"
        self.composite = CompositeWorkspace(jobs: jobs, initialLayoutID: initialLayout)
        sessionsFolder = saved.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultSessionsFolder
        name = saved.name ?? "Talk"
        systemAudio = saved.systemAudio ?? false
        separateVoiceFile = saved.separateVoiceFile ?? false
        cameraCodec = saved.cameraCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc
        screenCodec = saved.screenCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc
        screenFrameRate = saved.screenFrameRate == 60 ? 60 : 30
        screenFullRetina = saved.screenFullRetina ?? false
        showsCursor = saved.showsCursor ?? true
        recordPointerLog = saved.recordPointerLog ?? false
        copyAttachments = saved.copyAttachments ?? false
        layoutID = initialLayout
        screen = RecordScreenSelection(saved: saved.screen)
        Self.loaded = self
        composite.onLayoutSynced = { [weak self] syncedLayoutID in
            guard let self, self.phase == .idle,
                  Self.layoutOptions.contains(where: { $0.id == syncedLayoutID }),
                  self.layoutID != syncedLayoutID else { return }
            self.layoutID = syncedLayoutID
        }
        refreshPermissions()
        refreshDevices(saved: saved)
        loadingSetup = false
        refreshPlan()
        observeSystem()
    }

    deinit {
        screenSharingPicker.deactivate()
        cleanupStorage.tearDown()
    }

    static var defaultSessionsFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Movies", directoryHint: .isDirectory)
        return movies.appending(path: "Lutty Sessions", directoryHint: .isDirectory)
    }

    // MARK: Derived state

    var isRecording: Bool { phase == .recording }

    /// A recording is starting, running or being finished, so quitting must ask first.
    var blocksQuit: Bool { [.starting, .recording, .finalising].contains(phase) }

    private var hasSelectedScreen: Bool {
        screen == .picker ? pickerScreenFilter != nil : screen != .none
    }

    var hasAnySource: Bool { cameraID != nil || microphoneID != nil || hasSelectedScreen }

    var selectedCamera: RecordCaptureDeviceDescriptor? { cameras.first { $0.id == cameraID } }
    var selectedMicrophone: RecordCaptureDeviceDescriptor? { microphones.first { $0.id == microphoneID } }

    /// The streams the setup needs permission for. Picker-selected screens use per-session Control Center consent
    /// and do not require persistent Screen Recording permission.
    var requiredStreams: [RecordStreamKind] {
        var streams: [RecordStreamKind] = []
        if cameraID != nil { streams.append(.camera) }
        if microphoneID != nil { streams.append(.microphone) }
        if screen != .none, screen != .picker {
            streams.append(.screen)
        }
        return streams
    }

    func permission(_ stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
        permissions[stream] ?? .notDetermined
    }

    /// A chosen source still needs permission.
    var needsPermission: Bool { requiredStreams.contains { permission($0) != .authorized } }

    /// Minutes of recording the free disk space allows, accounting for both planned and rolling observed bitrates.
    var minutesLeft: Double? {
        guard let freeBytes, let plan = activePlan ?? plan else { return nil }
        guard freeBytes > 0 else { return 0.0 }
        let plannedRate = Double(plan.estimatedBytesPerMinute)
        let effectiveRate = (phase == .recording || phase == .finalising)
            ? max(plannedRate, observedBytesPerMinute ?? 0)
            : plannedRate
        guard effectiveRate > 0 else { return .infinity }
        return Double(freeBytes) / effectiveRate
    }

    var diskStatus: RecordDiskSafety.Status {
        minutesLeft.map { RecordDiskSafety.status(minutesRemaining: $0) } ?? .ok
    }

    var canRecord: Bool { recordUnavailableReason == nil }

    /// Why Record is unavailable now, or nil when it can start.
    var recordUnavailableReason: String? {
        switch phase {
        case .idle: break
        case .review: return "Choose Record Another Take first"
        default: return "A recording is already in progress"
        }
        if recoveringTakePath != nil { return "Finishing take recovery…" }
        if !hasAnySource { return "Choose a camera, microphone or screen" }
        if let blocked = requiredStreams.first(where: { [.denied, .restricted].contains(permission($0)) }) {
            return "Allow \(Self.streamName(blocked).lowercased()) access in Permissions"
        }
        if plan == nil { return planError ?? "Check the setup" }
        if saveVolumeMissing { return "The Save To folder’s disk isn’t connected" }
        if diskStatus == .stop { return "Not enough free disk space" }
        return nil
    }

    /// The camera's native size and frame rate, which it records at: from the plan, or from the device before
    /// there is a plan.
    var cameraFormatText: String? {
        let file = plan?.files.first { $0.kind == .camera }
        let width = file?.width ?? selectedCamera?.activeWidth
        let height = file?.height ?? selectedCamera?.activeHeight
        let rate = file?.frameRate ?? selectedCamera?.activeFrameRate
        guard cameraID != nil else { return nil }
        var parts: [String] = []
        if let width, let height { parts.append("\(width) × \(height)") }
        if let rate, rate > 0 {
            parts.append(rate.rounded() == rate ? "\(Int(rate)) fps" : String(format: "%.2f fps", rate))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// ⌘Return starts from setup, cancels a countdown and stops a recording.
    var canToggleRecording: Bool {
        switch phase {
        case .idle: canRecord
        case .countdown, .recording: true
        default: false
        }
    }

    var elapsedText: String { Self.timeText(elapsed) }

    var minutesLeftText: String? {
        guard let minutesLeft else { return nil }
        if !minutesLeft.isFinite { return "No size limit" }
        if minutesLeft >= 600 { return "Over 10 hours left" }
        if minutesLeft >= 120 { return "\(Int(minutesLeft / 60)) hours left" }
        return "\(max(0, Int(minutesLeft))) min left"
    }

    var sizePerMinuteText: String? {
        plan.map { "About \(Self.bytesText($0.estimatedBytesPerMinute)) per minute" }
    }

    var takeText: String? { plan.map { "Take \($0.nextTakeNumber)" } }

    // MARK: Layouts (CompositeLayout, plan 80)

    static let layoutOptions: [RecordLayoutOption] = CompositeLayout.builtIn.map {
        RecordLayoutOption(id: $0.id, name: $0.name, number: $0.number)
    }

    var layoutName: String { Self.layoutOptions.first { $0.id == layoutID }?.name ?? "Presenter" }

    /// The chosen layout's slots placed in `size`, back to front, each labelled with the source it shows.
    func layoutSlots(in size: CGSize) -> [RecordLayoutSlot] {
        guard let layout = CompositeLayout.builtIn(id: layoutID) else { return [] }
        let frames = layout.resolvedFrames(canvasWidth: Double(size.width), canvasHeight: Double(size.height))
        return frames.map { entry in
            let (slot, rect) = entry
            let shape: RecordLayoutSlot.Shape = switch slot.shape {
            case .rectangle: .rectangle
            case .rounded(let fraction): .rounded(fraction)
            case .circle: .circle
            }
            let title: String
            let symbol: String
            let filled: Bool
            switch slot.role {
            case .background:
                title = background?.lastPathComponent ?? "Background"
                symbol = "photo"
                filled = background != nil
            case .focus:
                if hasSelectedScreen {
                    title = "Screen"
                    symbol = "display"
                    filled = true
                } else {
                    title = content1?.lastPathComponent ?? "Screen"
                    symbol = content1 == nil ? "display" : "film"
                    filled = content1 != nil
                }
            case .secondary:
                let content = hasSelectedScreen ? content1 : content2
                title = content?.lastPathComponent ?? "Content"
                symbol = "film"
                filled = content != nil
            case .camera:
                title = "Camera"
                symbol = "video"
                filled = cameraID != nil
            case .card:
                title = "Title Card"
                symbol = "textformat"
                filled = true
            }
            return RecordLayoutSlot(id: slot.id, title: title, symbol: symbol, rect: rect, shape: shape,
                                    isCamera: slot.role == .camera, filled: filled)
        }
    }

    // MARK: Setup changes

    private func persistSettings() {
        LuttySettings.shared.record = RecordPreferences(
            camera: cameraID ?? RecordPreferences.none,
            microphone: microphoneID ?? RecordPreferences.none,
            screen: screen.saved,
            systemAudio: systemAudio,
            separateVoiceFile: separateVoiceFile,
            cameraCodec: cameraCodec.rawValue,
            screenCodec: screenCodec.rawValue,
            screenFrameRate: screenFrameRate,
            screenFullRetina: screenFullRetina,
            showsCursor: showsCursor,
            recordPointerLog: recordPointerLog,
            copyAttachments: copyAttachments,
            layoutID: layoutID,
            sessionsFolder: sessionsFolder.path,
            name: name,
            globalCues: LuttySettings.shared.record.globalCues)
    }

    private func setupChanged(_ changed: Bool) {
        guard changed, !loadingSetup else { return }
        persistSettings()
        // The plan describes setup; a take in progress keeps the plan it started with.
        if phase == .idle { refreshPlan() }
        refreshMonitors()
    }

    /// Debounces session name edits so typing does not run synchronous settings writes or disk scans per keystroke.
    private func nameChanged(_ changed: Bool) {
        guard changed, !loadingSetup else { return }
        nameDebounceTask?.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.nameDebounceTask = nil
            self.cleanupStorage.setTask(nil, forKey: "nameDebounce")
            self.persistSettings()
            if self.phase == .idle { self.refreshPlan() }
        }
        nameDebounceTask = task
        cleanupStorage.setTask(task, forKey: "nameDebounce")
    }

    private func flushPendingNameEdit() {
        guard let pending = nameDebounceTask else { return }
        pending.cancel()
        nameDebounceTask = nil
        cleanupStorage.setTask(nil, forKey: "nameDebounce")
        persistSettings()
        if phase == .idle {
            if hasAnySource {
                do {
                    plan = try RecordPlanner.plan(
                        planSettings(),
                        camera: selectedCamera,
                        screenPixelSize: screenPixelSize
                    )
                    planError = nil
                } catch {
                    plan = nil
                    planError = Self.describe(error)
                }
            } else {
                plan = nil
                planError = nil
            }
            refreshPlan()
        }
    }

    private static func placeholderScreenChoice(for targetKind: RecordDeviceMetadata.ScreenTargetKind) -> RecordScreenChoice {
        switch targetKind {
        case .display: .display(id: CGMainDisplayID())
        case .window: .window(id: 0)
        case .application: .application(bundleIdentifier: "picker.application")
        }
    }

    /// The setup as `RecordPlanner` takes it.
    func planSettings() -> RecordPlanSettings {
        let screenChoice: RecordScreenChoice?
        if screen == .picker, let filter = pickerScreenFilter {
            screenChoice = Self.placeholderScreenChoice(for: filter.targetKind)
        } else {
            screenChoice = screen.choice
        }
        let hasScreen = screenChoice != nil
        return RecordPlanSettings(
            cameraDeviceID: cameraID,
            microphoneDeviceID: microphoneID,
            screen: screenChoice,
            systemAudio: hasScreen && systemAudio,
            separateVoiceFile: microphoneID != nil && separateVoiceFile,
            cameraCodec: cameraCodec,
            screenCodec: screenCodec,
            screenFrameRate: screenFrameRate,
            screenFullRetina: screenFullRetina,
            showsCursor: showsCursor,
            recordPointerLog: recordPointerLog,
            backgroundPath: background?.path,
            contentPaths: [content1, content2].compactMap { $0?.path },
            copyAttachments: copyAttachments,
            layoutID: layoutID,
            sessionsFolder: sessionsFolder,
            name: name)
    }

    /// Plans the next take off `@MainActor`, numbering it after the takes already in the session folder.
    private func makePlanAsync() async throws -> RecordPlan {
        let settings = planSettings()
        let camera = selectedCamera
        let pixels = screenPixelSize
        return try await Task.detached(priority: .userInitiated) {
            let first = try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels)
            let existing = Self.takeNumbers(in: first.sessionFolder)
            guard !existing.isEmpty else { return first }
            return try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels,
                                          existingTakeNumbers: existing)
        }.value
    }

    func refreshPlan() {
        setupPlanGeneration &+= 1
        let generation = setupPlanGeneration
        setupPlanTask?.cancel()
        let folder = sessionsFolder
        let shouldPlan = hasAnySource
        if !shouldPlan {
            plan = nil
            planError = nil
        }
        let settings = shouldPlan ? planSettings() : nil
        let camera = shouldPlan ? selectedCamera : nil
        let pixels = shouldPlan ? screenPixelSize : nil
        let task = Task { [weak self] in
            let outcome: (planResult: Result<RecordPlan, Error>?, volumeMissing: Bool, freeBytes: Int64?) =
                await Task.detached(priority: .userInitiated) {
                    let planResult: Result<RecordPlan, Error>?
                    if let settings {
                        planResult = Result {
                            let first = try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels)
                            let existing = Self.takeNumbers(in: first.sessionFolder)
                            guard !existing.isEmpty else { return first }
                            return try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels,
                                                          existingTakeNumbers: existing)
                        }
                    } else {
                        planResult = nil
                    }
                    let missing = RecordDiskSpace.isVolumeMissing(for: folder)
                    let free = missing ? nil : RecordDiskSpace.availableBytes(near: folder)
                    return (planResult, missing, free)
                }.value
            guard !Task.isCancelled, let self, self.setupPlanGeneration == generation else { return }
            self.setupPlanTask = nil
            self.cleanupStorage.setTask(nil, forKey: "setupPlan")
            if let planResult = outcome.planResult {
                switch planResult {
                case .success(let resolved):
                    self.plan = resolved
                    self.planError = nil
                case .failure(let error):
                    self.plan = nil
                    self.planError = Self.describe(error)
                }
            }
            if outcome.volumeMissing != self.saveVolumeMissing {
                self.saveVolumeMissing = outcome.volumeMissing
            }
            self.freeBytes = outcome.freeBytes
            self.lastDiskCheckHostNS = Self.currentHostNanoseconds()
        }
        setupPlanTask = task
        cleanupStorage.setTask(task, forKey: "setupPlan")
    }

    /// The chosen screen target's native pixel size, before the 4K cap the planner applies.
    private var screenPixelSize: RecordScreenPixelSize? {
        switch screen {
        case .none:
            return nil
        case .picker:
            guard let filter = pickerScreenFilter else { return nil }
            return try? RecordScreenCaptureSizing.resolvedPixelSize(
                fromContentRect: filter.contentRect,
                pointPixelScale: filter.pointPixelScale,
                maxLongEdge: nil)
        case .display, .window, .application:
            guard let choice = screen.choice, let targets = screenTargets else { return nil }
            let defaultScale = Double(NSScreen.main?.backingScaleFactor ?? 2)
            return RecordScreenCaptureSizing.nativePixelSize(
                for: choice.captureTarget,
                in: targets,
                defaultScale: defaultScale)
        }
    }

    // MARK: System screen picker & temporary window exclusion

    /// Presents macOS's `SCContentSharingPicker` for per-session screen consent without persistent TCC permission.
    func presentScreenPicker() {
        guard phase == .idle else { return }
        pickerScreenError = nil
        screenSharingPicker.present(
            onSelect: { [weak self] filter in
                guard let self, self.phase == .idle else { return }
                self.pickerScreenFilter = filter
                self.pickerScreenError = nil
                if self.screen == .picker {
                    self.setupChanged(true)
                } else {
                    self.screen = .picker
                }
            },
            onCancel: {},
            onFailure: { [weak self] error in
                self?.pickerScreenError = Self.describe(error)
            }
        )
    }

    /// Temporarily hides one Lutty window from screen capture while a picker-selected capture is active,
    /// leaving `RecordControlPanel` (already `.none`) untouched and deduplicating already-saved windows.
    private func excludeLuttyWindowIfNeeded(_ window: NSWindow) {
        if window is RecordControlPanel { return }
        let original = window.sharingType
        guard original != .none else { return }
        if cleanupStorage.appendExcludedWindowIfNeeded(window, originalSharingType: original) {
            window.sharingType = .none
        }
    }

    /// Temporarily hides Lutty's windows from screen capture while a picker-selected capture is active,
    /// leaving `RecordControlPanel` (already `.none`) untouched and preserving each window's original sharing type.
    private func excludeLuttyWindowsForPickerCapture() {
        pickerWindowExclusionActive = true
        for window in NSApp.windows {
            excludeLuttyWindowIfNeeded(window)
        }
    }

    /// Restores every Lutty window's original `sharingType` once picker capture stops, cancels, or fails.
    private func restoreExcludedWindows() {
        pickerWindowExclusionActive = false
        let saved = cleanupStorage.takeExcludedWindows()
        for entry in saved {
            entry.window?.sharingType = entry.sharingType
        }
    }

    // MARK: Unfinished take recovery

    /// Scans up to depth 2 under `sessionsFolder` (`<SessionFolder>/<Take N>/session.json`) off `@MainActor`
    /// for `.inProgress` takes that can be recovered, skipping the active recording's take directory.
    func scanUnfinishedTakes() {
        recoveryScanGeneration &+= 1
        let generation = recoveryScanGeneration
        recoveryScanTask?.cancel()
        let folder = sessionsFolder
        let activePath = takeDirectory?.standardizedFileURL.path
        let task = Task { [weak self] in
            let found: [RecordUnfinishedTake] = await Task.detached(priority: .utility) {
                Self.findUnfinishedTakes(in: folder, skippingTakePath: activePath)
            }.value
            guard !Task.isCancelled, let self, self.recoveryScanGeneration == generation else { return }
            self.recoveryScanTask = nil
            self.cleanupStorage.setTask(nil, forKey: "recoveryScan")
            let currentActive = self.takeDirectory?.standardizedFileURL.path
            let filtered = currentActive == nil
                ? found
                : found.filter { $0.takeDirectory.standardizedFileURL.path != currentActive }
            if filtered != self.unfinishedTakes {
                self.unfinishedTakes = filtered
            }
        }
        recoveryScanTask = task
        cleanupStorage.setTask(task, forKey: "recoveryScan")
    }

    /// Recovers one unfinished take off `@MainActor`, updating `unfinishedTakes`, `recoveryNotice`, and the plan.
    func recoverUnfinishedTake(_ take: RecordUnfinishedTake) {
        guard phase == .idle, recoveringTakePath == nil else { return }
        recoveringTakePath = take.takeDirectory.path
        recoveryNotice = nil
        let directory = take.takeDirectory
        Task { [weak self] in
            let outcome: Result<RecordTakeInspection, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let inspection = try await RecordCaptureWriter.recoverUnfinishedTake(at: directory)
                    return .success(inspection)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.recoveringTakePath = nil
            switch outcome {
            case .success(let inspection):
                self.unfinishedTakes.removeAll { $0.id == take.id }
                if inspection.session.status == .partiallyRecovered {
                    self.recoveryNotice = "Recovered \(take.name) (Take \(take.takeNumber))."
                } else {
                    self.recoveryNotice = "Finished \(take.name) (Take \(take.takeNumber)), but no playable media survived."
                }
                if self.phase == .idle {
                    self.refreshPlan()
                    self.scanUnfinishedTakes()
                }
            case .failure(let error):
                self.recoveryNotice = "Couldn’t recover \(take.name) (Take \(take.takeNumber)): \(Self.describe(error))"
                if self.phase == .idle {
                    self.scanUnfinishedTakes()
                }
            }
        }
    }

    private nonisolated static func findUnfinishedTakes(
        in sessionsFolder: URL,
        skippingTakePath activeTakePath: String?
    ) -> [RecordUnfinishedTake] {
        guard !RecordDiskSpace.isVolumeMissing(for: sessionsFolder) else { return [] }
        let fm = FileManager.default
        guard let sessionDirs = try? fm.contentsOfDirectory(
            at: sessionsFolder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [RecordUnfinishedTake] = []
        for sessionDir in sessionDirs {
            guard let sessionValues = try? sessionDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  sessionValues.isDirectory == true,
                  sessionValues.isSymbolicLink != true else {
                continue
            }
            guard let takeDirs = try? fm.contentsOfDirectory(
                at: sessionDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for takeDir in takeDirs {
                guard let takeValues = try? takeDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      takeValues.isDirectory == true,
                      takeValues.isSymbolicLink != true else {
                    continue
                }
                if let activeTakePath, takeDir.standardizedFileURL.path == activeTakePath {
                    continue
                }
                let manifestURL = takeDir.appendingPathComponent(RecordSession.manifestFileName, isDirectory: false)
                guard fm.fileExists(atPath: manifestURL.path) else { continue }
                guard let session = try? RecordSession.load(fromTakeDirectory: takeDir),
                      session.status == .inProgress else {
                    continue
                }
                if isTakeDirectoryActivelyOwned(takeDir) {
                    continue
                }
                results.append(RecordUnfinishedTake(
                    takeDirectory: takeDir,
                    name: session.name,
                    takeNumber: session.takeNumber,
                    sessionFolderName: sessionDir.lastPathComponent
                ))
            }
        }
        return results.sorted { lhs, rhs in
            if lhs.sessionFolderName != rhs.sessionFolderName {
                return lhs.sessionFolderName.localizedStandardCompare(rhs.sessionFolderName) == .orderedDescending
            }
            return lhs.takeNumber > rhs.takeNumber
        }
    }

    /// Probes the take directory's `RecordTakeOwner` `flock` non-blockingly so active takes owned by
    /// another process (such as `lutty-cli record run`) are never flagged for unfinished-take recovery.
    private nonisolated static func isTakeDirectoryActivelyOwned(_ takeDir: URL) -> Bool {
        let fd = takeDir.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }
        while flock(fd, LOCK_SH | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            return code == EWOULDBLOCK
        }
        return false
    }

    // MARK: Devices and permissions

    func refreshPermissions() {
        var statuses: [RecordStreamKind: RecordCaptureAuthorizationStatus] = [:]
        for stream in RecordStreamKind.allCases {
            statuses[stream] = authorizer.authorizationStatus(for: stream)
        }
        if statuses != permissions { permissions = statuses }
    }

    /// Lists cameras and microphones again, keeping each choice while its device is connected. A chosen device that
    /// has gone falls back to the system default; a recording in progress keeps its devices (its fault shows instead).
    func refreshDevices(saved: RecordPreferences? = nil) {
        cameras = discovery.devices(for: .camera).filter(\.isConnected)
        microphones = discovery.devices(for: .microphone).filter(\.isConnected)
        guard phase == .idle || phase == .review || saved != nil else { return }
        cameraID = Self.resolve(saved?.camera, current: saved == nil ? cameraID : nil, in: cameras,
                                keepNone: saved == nil && cameraID == nil)
        microphoneID = Self.resolve(saved?.microphone, current: saved == nil ? microphoneID : nil, in: microphones,
                                    keepNone: saved == nil && microphoneID == nil)
    }

    private static func resolve(_ saved: String?, current: String?, in devices: [RecordCaptureDeviceDescriptor],
                                keepNone: Bool) -> String? {
        if keepNone || saved == RecordPreferences.none { return nil }
        let wanted = current ?? saved
        if let wanted, devices.contains(where: { $0.id == wanted }) { return wanted }
        return (devices.first(where: \.isDefault) ?? devices.first)?.id
    }

    /// Lists displays, windows and apps to record. Needs screen recording permission. Lutty's own windows are left out.
    func refreshScreenTargets() {
        refreshPermissions()
        guard permission(.screen) == .authorized, !loadingScreenTargets else { return }
        loadingScreenTargets = true
        Task { [weak self] in
            do {
                let found = try await SystemRecordScreenTargetDiscovery().discoverTargets()
                self?.receiveScreenTargets(found)
            } catch {
                self?.loadingScreenTargets = false
                self?.screenTargetsError = Self.describe(error)
            }
        }
    }

    /// Lists the screen targets again before a take, so it is sized from the window or display as it is now.
    /// Returns a message when the chosen target has gone, or the list could not be read.
    private func rediscoverChosenScreenTarget() async -> String? {
        if screen == .picker {
            return pickerScreenFilter != nil ? nil : "Choose a screen to record in Sources."
        }
        guard screen != .none else { return nil }
        do {
            let found = try await SystemRecordScreenTargetDiscovery().discoverTargets()
            let chosen = screen
            receiveScreenTargets(found, resetMissing: false)
            guard Self.contains(chosen, in: screenTargets) else {
                let what = switch chosen {
                case .display: "display"
                case .window: "window"
                case .application: "app"
                case .none, .picker: "screen"
                }
                return "The \(what) you chose to record is no longer available. Choose another screen in Sources."
            }
            return nil
        } catch {
            return "Lutty couldn’t check the screen to record: \(Self.describe(error))"
        }
    }

    private static func contains(_ selection: RecordScreenSelection, in targets: RecordScreenShareableTargets?) -> Bool {
        switch selection {
        case .none, .picker: true
        case .display(let id): targets?.display(withID: id) != nil
        case .window(let id): targets?.window(withID: id) != nil
        case .application(let bundle, _): targets?.application(bundleIdentifier: bundle) != nil
        }
    }

    /// Resolves the preferred display ID for an application target from its active/largest visible window,
    /// falling back to the main display when the targets list includes displays.
    func preferredDisplayID(forApplication bundleIdentifier: String) -> UInt32? {
        guard let targets = screenTargets else { return nil }
        let matchingWindows = targets.windows.filter { $0.ownerBundleIdentifier == bundleIdentifier }
        let primaryWindow = matchingWindows.first(where: \.isActive)
            ?? matchingWindows.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) })
        if let window = primaryWindow, !window.frame.isEmpty {
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            if let hosting = targets.displays.first(where: { !$0.frame.isEmpty && $0.frame.contains(center) }) {
                return UInt32(hosting.displayID)
            }
            if let overlapping = targets.displays
                .filter({ !$0.frame.isEmpty && $0.frame.intersects(window.frame) })
                .max(by: { lhs, rhs in
                    let la = lhs.frame.intersection(window.frame)
                    let ra = rhs.frame.intersection(window.frame)
                    return (la.width * la.height) < (ra.width * ra.height)
                }) {
                return UInt32(overlapping.displayID)
            }
        }
        return (targets.displays.first(where: \.isMain) ?? targets.displays.first).map { UInt32($0.displayID) }
    }

    private func receiveScreenTargets(_ found: RecordScreenShareableTargets, resetMissing: Bool = true) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let bundle = Bundle.main.bundleIdentifier
        let windows = found.windows.filter { window in
            window.ownerProcessID != pid && window.isOnScreen
                && !(window.title?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
        }
        let apps = found.applications.filter { $0.processID != pid && $0.bundleIdentifier != bundle }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        screenTargets = RecordScreenShareableTargets(displays: found.displays, windows: windows, applications: apps)
        screenTargetsError = nil
        loadingScreenTargets = false
        // A saved window from an earlier launch is gone; a display that is not connected or an app that is not
        // running reads as None.
        if resetMissing, phase == .idle || phase == .review, !Self.contains(screen, in: screenTargets) {
            screen = .none
        } else {
            if case .application(let bundle, displayID: let id) = screen,
               let id, screenTargets?.display(withID: id) == nil {
                screen = .application(bundle, displayID: preferredDisplayID(forApplication: bundle))
            }
            if phase == .idle {
                refreshPlan()
            }
        }
    }

    /// Asks for one stream's permission, or opens System Settings when it was refused before.
    func requestPermission(_ stream: RecordStreamKind) {
        switch permission(stream) {
        case .notDetermined:
            Task { [weak self] in
                guard let self else { return }
                _ = await authorizer.requestAccess(for: stream)
                if stream == .screen { screenPermissionRequested = true }
                refreshPermissions()
                if stream == .screen { refreshScreenTargets() }
                refreshDevices()
                refreshMonitors()
            }
        case .denied, .restricted, .authorized:
            openPrivacySettings(stream)
        }
    }

    func openPrivacySettings(_ stream: RecordStreamKind) {
        let anchor = switch stream {
        case .camera: "Privacy_Camera"
        case .microphone: "Privacy_Microphone"
        case .screen: "Privacy_ScreenCapture"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func observeSystem() {
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            cleanupStorage.addObserver(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDevices()
                    self?.refreshMonitors()
                }
            })
        }
        // Returning from System Settings may have changed a permission.
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.appActive = true
                let before = self.permissions
                self.refreshPermissions()
                if before != self.permissions {
                    self.refreshDevices()
                    self.refreshScreenTargets()
                }
                self.refreshMonitors()
            }
        })
        // The preview and meter pause while Lutty is in the background or covered, and resume on return.
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appActive = false
                self?.refreshMonitors()
            }
        })
        cleanupStorage.addObserver(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visible = NSApp.windows.contains { window in
                    window.canBecomeMain && window.isVisible && window.occlusionState.contains(.visible)
                }
                guard visible != self.windowVisible else { return }
                self.windowVisible = visible
                self.refreshMonitors()
            }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didExposeNotification] {
            cleanupStorage.addObserver(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.pickerWindowExclusionActive else { return }
                    for window in NSApp.windows {
                        self.excludeLuttyWindowIfNeeded(window)
                    }
                }
            })
        }
        // Forced sleep (lid close or Apple Menu › Sleep) interrupts hardware; finalize cleanly before sleep.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        cleanupStorage.addWorkspaceObserver(workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch self.phase {
                case .recording:
                    Task { @MainActor [weak self] in
                        await self?.stopRecording(
                            interruption: RecordInterruption(
                                reason: .systemSleep,
                                detail: "The Mac went to sleep."))
                    }
                case .starting:
                    let startupTask = self.flowTask
                    Task { @MainActor [weak self] in
                        await startupTask?.value
                        guard let self, self.phase == .recording else { return }
                        await self.stopRecording(
                            interruption: RecordInterruption(
                                reason: .systemSleep,
                                detail: "The Mac went to sleep."))
                    }
                case .preparing, .countdown:
                    self.cancelCountdown()
                default:
                    break
                }
            }
        })
    }

    // MARK: Live meter and camera preview

    /// The Capture stage tells the model when it is on screen, so the camera and microphone are only open then.
    func setStageVisible(_ visible: Bool) {
        guard stageVisible != visible else { return }
        stageVisible = visible
        if visible {
            refreshPermissions()
            refreshDevices()
            if screenTargets == nil { refreshScreenTargets() }
            if phase == .idle { refreshPlan() }
            scanUnfinishedTakes()
        }
        refreshMonitors()
    }

    /// Runs the camera preview and the microphone meter only while setting up with the Capture stage on screen and
    /// Lutty in front. While preparing and starting a take, `releaseMonitors()` closes both and waits for them, so
    /// they are left alone here.
    private func refreshMonitors() {
        let active = stageVisible && section == .capture && phase == .idle && appActive && windowVisible
        let releasing = phase == .preparing || phase == .starting
        if active, let cameraID, permission(.camera) == .authorized {
            cameraPreview.start(deviceID: cameraID)
        } else if !releasing {
            Task { await cameraPreview.stop() }
        }
        if active, let microphoneID, permission(.microphone) == .authorized {
            startMicMonitor(deviceID: microphoneID)
        } else if !releasing && !isRecording {
            stopMicMonitor()
        }
    }

    private var monitoredMicrophone: String?

    /// Runs meter work on the main actor and keeps it until it ends, so `releaseMonitors()` can wait for it.
    private func trackMicTask(_ work: @escaping @MainActor @Sendable () async -> Void) {
        let id = UUID()
        // The task runs on the main actor, so it cannot finish before it is stored.
        micTasks[id] = Task { @MainActor [weak self] in
            await work()
            self?.micTasks[id] = nil
        }
    }

    private func startMicMonitor(deviceID: String) {
        if monitor != nil, monitoredMicrophone == deviceID { return }
        stopMicMonitor()
        let controller = RecordAVCaptureController()
        monitor = controller
        monitoredMicrophone = deviceID
        monitorError = nil
        let configuration = RecordAVMonitorConfiguration(microphone: RecordCaptureAudioConfig(),
                                                         microphoneDeviceID: deviceID)
        let meterThrottle = RecordAudioMeterThrottle()
        trackMicTask { [weak self] in
            do {
                try await controller.startMonitoring(configuration: configuration, onAudioLevel: { [weak self] reading in
                    guard let delivered = meterThrottle.filter(reading) else { return }
                    Task { @MainActor [weak self] in self?.receiveLevel(delivered) }
                })
                // Stopped while starting: close the microphone again.
                if self?.monitor !== controller { await controller.cancel() }
            } catch {
                guard let self, monitor === controller else { return }
                monitor = nil
                monitoredMicrophone = nil
                micLevel = nil
                monitorError = Self.describe(error)
            }
        }
    }

    private func stopMicMonitor() {
        guard let controller = monitor else { return }
        monitor = nil
        monitoredMicrophone = nil
        micLevel = nil
        trackMicTask { await controller.cancel() }
    }

    /// Closes the preview camera and the meter's microphone before the recording opens them, and waits until both
    /// are closed, including any start or stop still under way.
    private func releaseMonitors() async {
        stopMicMonitor()
        while let pending = micTasks.first {
            await pending.value.value
            micTasks[pending.key] = nil
        }
        await cameraPreview.stop()
    }

    private func receiveLevel(_ reading: RecordAudioMeterReading) {
        micLevel = reading
    }

    // MARK: Recording

    /// ⌘Return and the Record button: start from setup, cancel a countdown, or stop a recording.
    func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .countdown: cancelCountdown()
        case .recording: Task { await stopRecording() }
        default: break
        }
    }

    /// Asks for any missing permission, counts down from 3 and starts every chosen stream together.
    func startRecording() {
        flushPendingNameEdit()
        guard canRecord else { return }
        startError = nil
        diskWarning = nil
        phase = .preparing
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.flowTask = nil
                self.cleanupStorage.setTask(nil, forKey: "flow")
            }
            let allowed = await ensurePermissions()
            // Cancelled during a permission prompt: cancelCountdown() has already returned to setup and restarted
            // the preview and meter, so leave them running.
            guard !Task.isCancelled else { return }
            guard allowed else {
                phase = .idle
                return
            }
            // Size the screen from the window or display as it is now, and fail clearly if it has gone.
            if let problem = await rediscoverChosenScreenTarget() {
                guard !Task.isCancelled else { return }
                startError = problem
                phase = .idle
                refreshPlan()
                return
            }
            guard !Task.isCancelled else { return }
            await releaseMonitors()
            // Cancelled while the monitors were closing: they may have closed the ones setup just restarted.
            guard !Task.isCancelled else {
                refreshMonitors()
                return
            }
            for count in [3, 2, 1] {
                guard !Task.isCancelled else { return }
                phase = .countdown(count)
                AccessibilityNotification.Announcement("\(count)").post()
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            await beginCapture()
        }
        flowTask = task
        cleanupStorage.setTask(task, forKey: "flow")
    }

    func cancelCountdown() {
        switch phase {
        case .preparing, .countdown: break
        default: return
        }
        flowTask?.cancel()
        flowTask = nil
        cleanupStorage.setTask(nil, forKey: "flow")
        restoreExcludedWindows()
        globalHotKeys.stop()
        globalHotKeyWarning = nil
        phase = .idle
        refreshMonitors()
    }

    private func ensurePermissions() async -> Bool {
        for stream in requiredStreams where permission(stream) == .notDetermined {
            _ = await authorizer.requestAccess(for: stream)
            if stream == .screen { screenPermissionRequested = true }
            refreshPermissions()
        }
        if let missing = requiredStreams.first(where: { permission($0) != .authorized }) {
            startError = Self.permissionMessage(missing)
            return false
        }
        return true
    }

    private static func isScreenStartFailure(_ error: Error) -> Bool {
        if case .invalidScreenTarget = error as? RecordPlanError {
            return true
        }
        guard let adapterError = error as? RecordCaptureAdapterError else { return false }
        switch adapterError {
        case .permissionDenied(stream: .screen, _),
             .deviceNotFound(stream: .screen, _),
             .deviceSetupFailed(stream: .screen, _),
             .sessionStartFailed(stream: .screen, _),
             .backendTimedOut(_, stream: .screen),
             .clockConversionFailed(stream: .screen, _):
            return true
        default:
            return false
        }
    }

    private func beginCapture() async {
        phase = .starting
        faults = []
        marks = []
        cueCount = 0
        lastCueFeedback = nil
        globalHotKeyWarning = nil
        diskWriteSamples = []
        observedBytesPerMinute = nil
        let usedPickerScreen = screen == .picker
        do {
            if screen == .picker, pickerScreenFilter == nil {
                throw RecordPlanError.invalidScreenTarget("Choose a screen to record in Sources.")
            }
            let plan = try await makePlanAsync()
            let prebuiltFilter = screen == .picker ? pickerScreenFilter : nil
            let screenMetadata = prebuiltFilter?.deviceMetadata
                ?? screen.choice.flatMap { screenTargets?.deviceMetadata(for: $0.captureTarget) }
            let baseConfiguration = try plan.liveCaptureConfiguration(
                cameraSourceDevice: selectedCamera?.deviceMetadata,
                microphoneSourceDevice: selectedMicrophone?.deviceMetadata,
                screenSourceDevice: screenMetadata)
            let configuration: RecordLiveCaptureConfiguration
            if let prebuiltFilter, let baseOptions = baseConfiguration.screenOptions {
                let pickerOptions = RecordScreenCaptureOptions(
                    target: baseOptions.target,
                    maxLongEdgePixels: baseOptions.maxLongEdgePixels,
                    frameRate: baseOptions.frameRate,
                    showsCursor: baseOptions.showsCursor,
                    capturesSystemAudio: baseOptions.capturesSystemAudio,
                    excludesCurrentProcessAudio: baseOptions.excludesCurrentProcessAudio,
                    audioSampleRate: baseOptions.audioSampleRate,
                    audioChannels: baseOptions.audioChannels,
                    colorSpace: baseOptions.colorSpace,
                    queueDepth: baseOptions.queueDepth,
                    operationTimeout: baseOptions.operationTimeout,
                    preferYCbCrPixelFormat: baseOptions.preferYCbCrPixelFormat,
                    prebuiltFilter: prebuiltFilter
                )
                configuration = RecordLiveCaptureConfiguration(
                    sessionDirectory: baseConfiguration.sessionDirectory,
                    name: baseConfiguration.name,
                    id: baseConfiguration.id,
                    createdAt: baseConfiguration.createdAt,
                    clockKind: baseConfiguration.clockKind,
                    createSessionDirectory: baseConfiguration.createSessionDirectory,
                    camera: baseConfiguration.camera,
                    cameraDeviceID: baseConfiguration.cameraDeviceID,
                    microphone: baseConfiguration.microphone,
                    microphoneDeviceID: baseConfiguration.microphoneDeviceID,
                    screen: baseConfiguration.screen,
                    screenOptions: pickerOptions,
                    permissionPolicy: baseConfiguration.permissionPolicy,
                    operationTimeout: baseConfiguration.operationTimeout,
                    maxAudioGapDuration: baseConfiguration.maxAudioGapDuration,
                    videoBufferCapacity: baseConfiguration.videoBufferCapacity,
                    audioBufferCapacity: baseConfiguration.audioBufferCapacity,
                    dropOldestVideoFramesWhenFull: baseConfiguration.dropOldestVideoFramesWhenFull,
                    staticScreenHeartbeatInterval: baseConfiguration.staticScreenHeartbeatInterval,
                    layoutID: baseConfiguration.layoutID,
                    attachments: baseConfiguration.attachments,
                    copyAttachments: baseConfiguration.copyAttachments,
                    pointerLogConfiguration: baseConfiguration.pointerLogConfiguration
                )
            } else {
                configuration = baseConfiguration
            }

            if prebuiltFilter != nil {
                excludeLuttyWindowsForPickerCapture()
            }

            let coordinator = RecordLiveCaptureCoordinator(
                pointerSampler: configuration.pointerLogConfiguration != nil ? SystemRecordPointerSampler() : nil
            )
            self.coordinator = coordinator
            let meterThrottle = RecordAudioMeterThrottle()
            try await coordinator.start(
                configuration: configuration,
                onAudioLevel: { [weak self] source, reading in
                    guard source == .microphone else { return }
                    guard let delivered = meterThrottle.filter(reading) else { return }
                    Task { @MainActor [weak self] in self?.receiveLevel(delivered) }
                },
                onStreamFault: { [weak self] stream, interruption in
                    Task { @MainActor [weak self] in self?.receiveFault(stream, interruption) }
                })
            let session = await coordinator.currentSession()
            takeDirectory = await coordinator.activeTakeDirectory()
            activeTakeNumber = session?.takeNumber ?? plan.nextTakeNumber
            activePlan = plan
            let nowHostNS = Self.currentHostNanoseconds()
            recordingOriginHostNS = session?.clock.originNanoseconds
            recordingStartHostNS = session?.clock.originNanoseconds ?? nowHostNS
            lastDiskCheckHostNS = nowHostNS
            elapsed = 0
            marks = []
            cueCount = 0
            lastCueFeedback = nil
            phase = .recording
            beginSleepGuard()
            let cueProfile = LuttySettings.shared.record.globalCues ?? RecordGlobalCueProfile()
            globalHotKeys.start(profile: cueProfile) { [weak self] action in
                self?.handleGlobalCue(action)
            }
            if !globalHotKeys.failedActions.isEmpty {
                let names = globalHotKeys.failedActions.map(\.shortLabel).joined(separator: ", ")
                globalHotKeyWarning = "Some global cue keys couldn’t be registered (already in use by another app): \(names)."
            } else {
                globalHotKeyWarning = nil
            }
            let job = jobs.start("Recording \(plan.name)", kind: .recording, detail: "\(activeTakeTitle) · 0:00")
            jobs.setCancellation(job, label: "Stop") { [weak self] in
                Task { @MainActor [weak self] in await self?.stopRecording() }
            }
            jobID = job
            controls.show()
            runTicker()
            // A stream that failed while the take was starting may have left nothing recording.
            if !faults.isEmpty { await checkLiveStreams() }
        } catch {
            globalHotKeys.stop()
            globalHotKeyWarning = nil
            restoreExcludedWindows()
            coordinator = nil
            activePlan = nil
            activeTakeNumber = nil
            takeDirectory = nil
            recordingStartHostNS = nil
            recordingOriginHostNS = nil
            observedBytesPerMinute = nil
            diskWriteSamples = []
            faults = []
            phase = .idle
            if usedPickerScreen && Self.isScreenStartFailure(error) {
                let message = "The chosen screen is no longer available or its sharing session expired. Choose a screen again in Sources."
                pickerScreenFilter = nil
                screen = .none
                pickerScreenError = message
                startError = message
            } else {
                startError = Self.describe(error)
                refreshPlan()
            }
        }
    }

    /// Stops every stream, finishes the files and shows the take's review. `interruption` records why, when the
    /// recording did not stop at the person's request, such as low disk space. `message` is what the review says
    /// about it, when Lutty stopped the take by itself.
    func stopRecording(interruption: RecordInterruption? = nil, message: String? = nil) async {
        if let activeStop = stopTask {
            await activeStop.value
            return
        }
        guard phase == .recording, let coordinator else { return }
        globalHotKeys.stop()
        globalHotKeyWarning = nil
        phase = .finalising
        ticker?.cancel()
        ticker = nil
        cleanupStorage.setTask(nil, forKey: "ticker")
        diskTask?.cancel()
        diskTask = nil
        cleanupStorage.setTask(nil, forKey: "disk")
        if let jobID { jobs.run(jobID, detail: "Finishing files…") }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.stopTask = nil
                self.cleanupStorage.setTask(nil, forKey: "stop")
            }
            var session: RecordSession?
            var problem: String?
            do {
                session = try await coordinator.stop(interruption: interruption)
            } catch {
                problem = Self.describe(error)
                session = await coordinator.currentSession()
            }
            if session == nil, let directory = self.takeDirectory {
                session = await Task.detached(priority: .userInitiated) {
                    try? RecordSession.load(fromTakeDirectory: directory)
                }.value
            }
            self.coordinator = nil
            self.endSleepGuard()
            self.restoreExcludedWindows()
            self.controls.hide()
            let reason = [message, problem].compactMap { $0 }.joined(separator: " ")
            let summary = await self.makeSummary(
                session: session,
                problem: reason.isEmpty ? interruption.map(Self.interruptionText) : reason)
            self.review = summary
            if let jobID = self.jobID {
                let failed = session == nil
                self.jobs.finish(
                    jobID,
                    state: failed ? .failed : .completed,
                    detail: failed ? (problem ?? "The take could not be saved.") : "\(summary.title) · \(Self.timeText(summary.duration))",
                    remaining: failed ? self.takeDirectory : nil)
            }
            self.jobID = nil
            self.activePlan = nil
            self.activeTakeNumber = nil
            self.recordingStartHostNS = nil
            self.recordingOriginHostNS = nil
            self.observedBytesPerMinute = nil
            self.diskWriteSamples = []
            self.lastFaultInterruption = nil
            self.selectReviewFile(summary.files.first { $0.kind == .camera && $0.hasVideo } ?? summary.files.first(where: \.hasVideo))
            self.phase = .review
        }
        stopTask = task
        cleanupStorage.setTask(task, forKey: "stop")
        await task.value
    }

    /// Quitting: cancels a countdown, or stops a recording and waits for its files without polling loops.
    func finishForQuit() async {
        switch phase {
        case .preparing, .countdown:
            cancelCountdown()
        case .starting:
            await flowTask?.value
        default:
            break
        }
        if phase == .recording {
            await stopRecording(interruption: RecordInterruption(reason: .processTerminated,
                                                                 detail: "Lutty quit."))
        } else if let activeStop = stopTask {
            await activeStop.value
        }
        reviewPlayer?.pause()
        composite.pause()
        globalHotKeys.stop()
    }

    private func currentElapsedSeconds() -> TimeInterval {
        guard let startNS = recordingStartHostNS else { return elapsed }
        let nowNS = Self.currentHostNanoseconds()
        return Double(max(0, nowNS - startNS)) / Double(RecordClock.nanosecondsPerSecond)
    }

    /// The take's title while it records: the take number the coordinator gave it.
    private var activeTakeTitle: String {
        (activeTakeNumber ?? activePlan?.nextTakeNumber).map { "Take \($0)" } ?? "Take"
    }

    /// Saves a Mark cue in the take's manifest. The count shown comes from the cues the coordinator saved.
    func addMark() {
        guard isRecording, let coordinator else { return }
        Task { [weak self] in
            do {
                let cue = try await coordinator.addCue(.mark)
                guard let self, self.coordinator === coordinator else { return }
                let markElapsed: TimeInterval
                if let originNS = self.recordingOriginHostNS {
                    markElapsed = Double(max(0, cue.clockNanoseconds - originNS)) / Double(RecordClock.nanosecondsPerSecond)
                } else {
                    markElapsed = self.currentElapsedSeconds()
                }
                self.marks.append(RecordMark(elapsed: markElapsed))
                self.cueCount += 1
                self.lastCueFeedback = "Mark"
                AccessibilityNotification.Announcement("Mark \(self.marks.count)").post()
                self.controls.refresh()
            } catch {
                // A Mark pressed as the take stops has nothing to be saved in.
                guard let self, self.coordinator === coordinator, self.phase == .recording else { return }
                self.faults.append(RecordFault(stream: nil, message: "Lutty couldn’t save the mark: \(Self.describe(error))",
                                               elapsed: self.currentElapsedSeconds()))
                self.controls.refresh()
            }
        }
    }

    /// Handles a Stage 4 global recording cue triggered via Carbon `RegisterEventHotKey` while recording.
    func handleGlobalCue(_ action: RecordCueAction) {
        guard phase == .recording else { return }
        if action == .stop {
            Task { @MainActor [weak self] in
                await self?.stopRecording()
            }
            return
        }
        guard let cueKind = action.cueKind else { return }
        if case .mark = cueKind {
            addMark()
            return
        }
        guard let coordinator else { return }
        Task { [weak self] in
            do {
                _ = try await coordinator.addCue(cueKind)
                guard let self, self.coordinator === coordinator else { return }
                self.cueCount += 1
                self.lastCueFeedback = action.shortLabel
                if case let .layout(number) = cueKind,
                   let layout = CompositeLayout.builtIn.first(where: { $0.number == number }) {
                    self.lastCueFeedback = "\(number). \(layout.name)"
                }
                AccessibilityNotification.Announcement("Cue: \(action.shortLabel)").post()
                self.controls.refresh()
            } catch {
                guard let self, self.coordinator === coordinator, self.phase == .recording else { return }
                self.faults.append(RecordFault(stream: nil,
                                               message: "Lutty couldn’t save the cue: \(Self.describe(error))",
                                               elapsed: self.currentElapsedSeconds()))
                self.controls.refresh()
            }
        }
    }

    /// Why the latest stream stopped, for the take's interruption when none remain.
    private var lastFaultInterruption: RecordInterruption?

    private func receiveFault(_ stream: RecordStreamKind, _ interruption: RecordInterruption) {
        guard [.starting, .recording, .finalising].contains(phase) else { return }
        // Which streams remain is added once the coordinator says (checkLiveStreams).
        let message = "\(Self.streamName(stream)) stopped: \(Self.interruptionText(interruption))."
        faults.append(RecordFault(stream: stream, message: message, elapsed: currentElapsedSeconds()))
        lastFaultInterruption = interruption
        controls.refresh()
        // While starting, beginCapture checks once the take is recording; while finishing, nothing is left to stop.
        if phase == .recording { Task { await checkLiveStreams() } }
    }

    /// Asks the coordinator which streams are still recording and says so on the latest fault. When none remain,
    /// stops the take, so nothing is left looking as if it records.
    private func checkLiveStreams() async {
        guard phase == .recording, let coordinator, let faultID = faults.last?.id else { return }
        let remaining = await coordinator.liveStreams()
        guard phase == .recording, self.coordinator === coordinator else { return }
        let live = RecordStreamKind.allCases.filter { remaining.contains($0) }
        let suffix = live.isEmpty
            ? " Nothing else was recording, so Lutty ended the take."
            : " \(Self.listText(live.map(Self.streamName))) \(live.count == 1 ? "keeps" : "keep") recording."
        if let index = faults.firstIndex(where: { $0.id == faultID }), !faults[index].message.hasSuffix(suffix) {
            faults[index].message += suffix
        }
        controls.refresh()
        guard live.isEmpty else { return }
        AccessibilityNotification.Announcement("Every source stopped. Lutty ended the take.").post()
        let cause = lastFaultInterruption
        await stopRecording(
            interruption: RecordInterruption(reason: cause?.reason ?? .unknown,
                                             detail: "Every source stopped."),
            message: "Every source stopped recording, so Lutty ended the take"
                + (cause.map { ": \(Self.interruptionText($0))." } ?? "."))
    }

    private func runTicker() {
        ticker?.cancel()
        let task = Task { [weak self] in
            var lastSecond = -1
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.phase == .recording, self.recordingStartHostNS != nil else { return }
                let nowSeconds = self.currentElapsedSeconds()
                let second = Int(nowSeconds)
                if second != lastSecond {
                    lastSecond = second
                    self.elapsed = TimeInterval(second)
                    self.controls.refresh()
                    if let jobID = self.jobID {
                        self.jobs.run(jobID, detail: "\(self.activeTakeTitle) · \(self.elapsedText)")
                    }
                }
                let nowHostNS = Self.currentHostNanoseconds()
                if nowHostNS - self.lastDiskCheckHostNS >= 2 * RecordClock.nanosecondsPerSecond {
                    self.lastDiskCheckHostNS = nowHostNS
                    self.checkDiskAsync()
                }
            }
        }
        ticker = task
        cleanupStorage.setTask(task, forKey: "ticker")
    }

    /// Checks free disk space and observed take write rate off `@MainActor`. Warns at 10 minutes left and stops cleanly
    /// at 1 minute.
    private func checkDiskAsync() {
        guard phase == .recording, diskTask == nil else { return }
        diskGeneration &+= 1
        let generation = diskGeneration
        let folder = sessionsFolder
        let takeDir = takeDirectory
        let task = Task { [weak self] in
            let sample: (volumeMissing: Bool, freeBytes: Int64?, takeBytes: Int64?) =
                await Task.detached(priority: .utility) {
                    let missing = RecordDiskSpace.isVolumeMissing(for: folder)
                    let free = missing ? nil : RecordDiskSpace.availableBytes(near: folder)
                    let bytes = takeDir.map { Self.takeDirectoryByteCount(at: $0) }
                    return (missing, free, bytes)
                }.value
            guard !Task.isCancelled, let self, self.diskGeneration == generation else { return }
            self.diskTask = nil
            self.cleanupStorage.setTask(nil, forKey: "disk")
            guard self.phase == .recording else { return }

            if sample.volumeMissing != self.saveVolumeMissing {
                self.saveVolumeMissing = sample.volumeMissing
            }
            self.freeBytes = sample.freeBytes
            if let takeBytes = sample.takeBytes {
                self.recordObservedDiskWrite(bytes: takeBytes, elapsedSeconds: self.currentElapsedSeconds())
            }
            switch self.diskStatus {
            case .ok:
                self.diskWarning = nil
            case .warn:
                self.diskWarning = "Disk space is low: \(self.minutesLeftText ?? "a few minutes") at this quality. "
                    + "Recording stops by itself when about 1 minute is left."
            case .stop:
                self.diskWarning = "The disk was nearly full, so Lutty stopped the recording."
                Task { @MainActor [weak self] in
                    await self?.stopRecording(interruption: RecordInterruption(
                        reason: .diskSpaceLow,
                        detail: "Less than a minute of space left."))
                }
            }
            self.controls.refresh()
        }
        diskTask = task
        cleanupStorage.setTask(task, forKey: "disk")
    }

    private func recordObservedDiskWrite(bytes: Int64, elapsedSeconds: Double) {
        diskWriteSamples.append((elapsedSeconds: elapsedSeconds, bytes: bytes))
        let cutoff = elapsedSeconds - 30.0
        while diskWriteSamples.count > 2, let second = diskWriteSamples.dropFirst().first, second.elapsedSeconds < cutoff {
            diskWriteSamples.removeFirst()
        }
        guard elapsedSeconds >= 5.0 else {
            observedBytesPerMinute = nil
            return
        }
        var bestRate: Double = 0
        if bytes > 0 {
            bestRate = (Double(bytes) / elapsedSeconds) * 60.0
        }
        if let oldest = diskWriteSamples.first {
            let dt = elapsedSeconds - oldest.elapsedSeconds
            let db = bytes - oldest.bytes
            if dt >= 5.0, db > 0 {
                bestRate = max(bestRate, (Double(db) / dt) * 60.0)
            }
        }
        observedBytesPerMinute = bestRate.isFinite && bestRate > 0 ? bestRate : nil
    }

    private func beginSleepGuard() {
        guard !cleanupStorage.hasSleepActivity() else { return }
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: "Lutty is recording")
        cleanupStorage.setSleepActivity(activity)
    }

    private func endSleepGuard() {
        if let activity = cleanupStorage.takeSleepActivity() {
            ProcessInfo.processInfo.endActivity(activity)
        }
    }

    // MARK: Review

    private func makeSummary(session: RecordSession?, problem: String?) async -> RecordTakeSummary {
        let folder = activePlan?.sessionFolder ?? plan?.sessionFolder ?? sessionsFolder
        var directory = takeDirectory
        if directory == nil, let number = session?.takeNumber,
           let folderName = try? RecordTakeNaming.takeFolderName(for: number) {
            directory = folder.appending(path: folderName, directoryHint: .isDirectory)
        }
        let baseFolder = directory ?? folder
        let streamEntries: [(stream: RecordStream, fileName: String, url: URL)] = (session?.streams.all ?? []).compactMap { stream in
            guard let fileName = stream.fileName else { return nil }
            return (stream, fileName, baseFolder.appending(path: fileName))
        }
        let urls = streamEntries.map(\.url)
        let byteSizes: [Int64?] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            return urls.map { url in
                (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            }
        }.value

        let files: [RecordTakeFile] = zip(streamEntries, byteSizes).map { entry, bytes in
            let stream = entry.stream
            return RecordTakeFile(
                kind: stream.kind, fileName: entry.fileName, url: entry.url,
                duration: stream.timing.durationNanoseconds.map { Double($0) / 1_000_000_000 },
                bytes: bytes, status: Self.statusText(stream.status),
                problem: Self.streamProblemText(stream),
                hasVideo: stream.video != nil)
        }
        let embeddedAudioProblem: String? = {
            let descriptions = (session?.streams.all ?? []).compactMap { stream -> String? in
                guard let embedded = stream.embeddedAudioInterruption else { return nil }
                let audioName = stream.audio?.content == .systemAudio
                    ? "System audio"
                    : "\(Self.streamName(stream.kind)) audio"
                return "\(audioName) stopped: \(Self.interruptionText(embedded))."
            }
            return descriptions.isEmpty ? nil : descriptions.joined(separator: " ")
        }()
        let status = session.map { Self.takeStatusText($0.status) } ?? "Not saved"
        // The saved cues are the record of the take's marks; the live list is only used when nothing was saved.
        let savedMarks: [RecordMark]? = session.map { session in
            session.cues.compactMap { cue in
                guard case .mark = cue.kind else { return nil }
                return RecordMark(elapsed: Self.takeSeconds(cue.clockNanoseconds, clock: session.clock))
            }
        }
        let allCues = session?.cues ?? []
        let totalCues = max(allCues.count, cueCount)
        let layoutCues = allCues.count(where: {
            if case .layout = $0.kind { return true }
            if case .focusNext = $0.kind { return true }
            return false
        })
        let redoCues = allCues.count(where: {
            if case .redoFromHere = $0.kind { return true }
            return false
        })
        let hasPointerLog = session?.pointerLogFileName != nil
        let layoutName = session?.layoutID.map { id in Self.layoutOptions.first { $0.id == id }?.name ?? id }
        let attachments = (session?.attachments ?? []).map { attachment in
            let original = URL(fileURLWithPath: attachment.originalPath)
            return RecordTakeAttachment(
                id: "\(attachment.role.rawValue)-\(attachment.index)",
                title: attachment.role == .background ? "Background" : "Content",
                fileName: attachment.copiedFileName ?? original.lastPathComponent,
                copied: attachment.copiedFileName != nil,
                copyError: attachment.copyError)
        }
        let duration: TimeInterval
        if let durationNS = session?.clock.durationNanoseconds {
            duration = Double(max(0, durationNS)) / Double(RecordClock.nanosecondsPerSecond)
        } else {
            duration = currentElapsedSeconds()
        }
        return RecordTakeSummary(
            name: session?.name ?? activePlan?.name ?? name, takeNumber: session?.takeNumber ?? activeTakeNumber,
            takeDirectory: directory, sessionFolder: folder, files: files, duration: duration,
            marks: savedMarks ?? marks, totalCueCount: totalCues, layoutCueCount: layoutCues,
            redoCueCount: redoCues, hasPointerLog: hasPointerLog, layoutName: layoutName,
            attachments: attachments, faults: faults, status: status,
            problem: problem ?? session?.interruption.map(Self.interruptionText) ?? embeddedAudioProblem)
    }

    private static func streamProblemText(_ stream: RecordStream) -> String? {
        var parts: [String] = []
        if let interruption = stream.interruption {
            parts.append(interruptionText(interruption))
        }
        if let embedded = stream.embeddedAudioInterruption {
            parts.append("Audio stopped: \(interruptionText(embedded)).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Seconds from the take's start for a cue, which is stamped on the take's host clock.
    private static func takeSeconds(_ nanoseconds: Int64, clock: RecordClock) -> TimeInterval {
        Double(max(0, nanoseconds - clock.originNanoseconds)) / Double(RecordClock.nanosecondsPerSecond)
    }

    func selectReviewFile(_ file: RecordTakeFile?) {
        reviewPlayer?.pause()
        reviewFile = file
        reviewPlayer = file.map { AVPlayer(url: $0.url) }
    }

    /// Keeps the setup and returns to it for the next take, whose number goes up.
    func recordAnotherTake() {
        guard phase == .review, !discardingTake else { return }
        closeReview()
    }

    /// Hands the finished take directly into Record › Composite via `CompositeProject.fromSession(at:)`.
    func continueInComposite() {
        guard phase == .review, !discardingTake, let directory = review?.takeDirectory else { return }
        reviewPlayer?.pause()
        section = .composite
        Task { @MainActor [weak self] in
            await self?.composite.openFromSession(at: directory)
        }
    }

    /// Exports the finished take directly as a composed video via `CompositeRender.export` and `BackgroundJobs`.
    func quickExportReviewTake() {
        guard phase == .review, !discardingTake, !composite.isExporting,
              let review, let directory = review.takeDirectory else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = review.sessionFolder
        panel.nameFieldStringValue = "\(RecordTakeNaming.sanitizedSessionName(review.name)) - \(review.title).mp4"
        panel.message = "Quick export the composed take with its layout and cues."
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        reviewError = nil
        let title = "Quick Export \(review.name) · \(review.title)"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let project = try await CompositeProject.fromSession(at: directory)
                let probes = try await CompositeRender.probeSourceMetadata(for: project, baseDirectory: directory)
                var durations: [String: CMTime] = [:]
                for (id, probe) in probes {
                    if let d = probe.duration { durations[id] = d }
                }
                let edits = self.composite.sourceEditsProvider?(project.sources) ?? [:]
                let plan = try CompositePlanner.plan(project, sourceDurations: durations, sourceEdits: edits)
                self.composite.exportVideo(
                    to: destination,
                    planOverride: plan,
                    titleOverride: title,
                    baseDirectoryOverride: directory
                )
            } catch {
                self.reviewError = "Could not start Quick Export: \(Self.describe(error))"
            }
        }
    }

    func revealTake() {
        guard let review else { return }
        if let directory = review.takeDirectory, FileManager.default.fileExists(atPath: directory.path) {
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([review.sessionFolder])
        }
    }

    /// Moves the take's folder to the Bin off `@MainActor`. The view asks first.
    func discardTake() {
        guard phase == .review, !discardingTake, let directory = review?.takeDirectory else { return }
        discardingTake = true
        // Let go of the open file before moving its folder.
        let file = reviewFile
        reviewPlayer?.pause()
        reviewPlayer = nil
        Task { [weak self] in
            let outcome: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try FileManager.default.trashItem(at: directory, resultingItemURL: nil)
                }
            }.value
            guard let self else { return }
            self.discardingTake = false
            switch outcome {
            case .success:
                if self.phase == .review {
                    self.closeReview()
                }
            case .failure(let error):
                // The take is still there, so it plays again.
                if self.phase == .review {
                    self.selectReviewFile(file)
                    self.reviewError = "Lutty couldn’t move the take to the Bin: \(error.localizedDescription)"
                }
            }
        }
    }

    private func closeReview() {
        reviewPlayer?.pause()
        reviewPlayer = nil
        reviewFile = nil
        reviewError = nil
        review = nil
        takeDirectory = nil
        elapsed = 0
        phase = .idle
        refreshPlan()
        scanUnfinishedTakes()
    }

    // MARK: Text

    static func timeText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    static func bytesText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func streamName(_ stream: RecordStreamKind) -> String {
        switch stream {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .screen: "Screen"
        }
    }

    static func codecTitle(_ codec: RecordVideoCodecChoice) -> String {
        switch codec {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .proRes: "ProRes"
        }
    }

    static func permissionMessage(_ stream: RecordStreamKind) -> String {
        switch stream {
        case .camera: "Lutty needs camera access. Allow it in Permissions, or set Camera to None."
        case .microphone: "Lutty needs microphone access. Allow it in Permissions, or set Microphone to None."
        case .screen: "Lutty needs screen recording access. Allow Lutty in System Settings › Privacy & Security › "
            + "Screen & System Audio Recording, then quit and reopen Lutty. Or set Screen to None."
        }
    }

    static func interruptionText(_ interruption: RecordInterruption) -> String {
        switch interruption.reason {
        case .deviceDisconnected: "the device was disconnected"
        case .permissionRevoked: "permission was turned off"
        case .diskSpaceLow: "the disk was nearly full"
        case .writerFailed: "the file couldn’t be written"
        case .captureError: "a capture error occurred"
        case .targetClosed: "the window or app closed"
        case .systemSleep: "the Mac went to sleep"
        case .processTerminated: "Lutty quit"
        case .userCancelled: "it was cancelled"
        case .unknown: interruption.detail ?? "it stopped unexpectedly"
        }
    }

    static func statusText(_ status: RecordStreamStatus) -> String {
        switch status {
        case .completed: "Saved"
        case .interrupted: "Stopped early"
        case .partiallyRecovered: "Partly recovered"
        case .failed: "Failed"
        case .missingFirstSample: "Nothing received"
        case .pending, .recording: "Incomplete"
        }
    }

    static func takeStatusText(_ status: RecordTakeStatus) -> String {
        switch status {
        case .completed: "Saved"
        case .interrupted: "Saved, stopped early"
        case .partiallyRecovered: "Partly recovered"
        case .failed: "Failed"
        case .inProgress: "Incomplete"
        }
    }

    static func describe(_ error: Error) -> String {
        if case let RecordCaptureAdapterError.permissionDenied(stream, _) = error { return permissionMessage(stream) }
        if let error = error as? LocalizedError, let text = error.errorDescription { return text }
        return error.localizedDescription
    }

    // MARK: Files & Host Clock

    private nonisolated static func currentHostNanoseconds() -> Int64 {
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        return (try? RecordClock.normalizeHostTimestamp(hostTime)) ?? 0
    }

    private nonisolated static func takeNumbers(in folder: URL) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap(RecordTakeNaming.takeNumber(from:))
    }

    private nonisolated static func takeDirectoryByteCount(at directory: URL) -> Int64 {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for item in items {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    /// "Camera", "Camera and Screen", "Camera, Microphone and Screen".
    static func listText(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }
}
