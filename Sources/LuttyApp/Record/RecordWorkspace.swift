import AppKit
import AVFoundation
import Combine
import LuttyCore
import SwiftUI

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
        case .composite: "Arrange your recordings with layouts, switch between them and export one video. Coming soon."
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
    case display(UInt32)
    case window(UInt32)
    case application(String)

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
        case "app": self = value.isEmpty ? .none : .application(value)
        default: self = .none
        }
    }

    var saved: String {
        switch self {
        case .none: RecordPreferences.none
        case .display(let id): "display:\(id)"
        case .window(let id): "window:\(id)"
        case .application(let bundle): "app:\(bundle)"
        }
    }

    var choice: RecordScreenChoice? {
        switch self {
        case .none: nil
        case .display(let id): .display(id: id)
        case .window(let id): .window(id: id)
        case .application(let bundle): .application(bundleIdentifier: bundle)
        }
    }
}

/// A stream problem during a take, such as an unplugged camera. The other streams keep recording.
struct RecordFault: Identifiable, Equatable {
    let id = UUID()
    let stream: RecordStreamKind?
    let message: String
    let elapsed: TimeInterval
}

/// A Mark pressed during a take. Kept here until the manifest has a cue list (plan 82 stage 4).
struct RecordMark: Identifiable, Equatable {
    let id = UUID()
    let elapsed: TimeInterval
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

    let id: Int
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

    @Published var section = RecordSection.capture { didSet { refreshMonitors() } }
    @Published private(set) var phase = RecordPhase.idle { didSet { refreshMonitors() } }

    // MARK: Setup

    @Published private(set) var cameras: [RecordCaptureDeviceDescriptor] = []
    @Published private(set) var microphones: [RecordCaptureDeviceDescriptor] = []
    @Published private(set) var screenTargets: RecordScreenShareableTargets?
    @Published private(set) var loadingScreenTargets = false
    @Published private(set) var screenTargetsError: String?

    /// Nil is None.
    @Published var cameraID: String? { didSet { setupChanged(cameraID != oldValue) } }
    @Published var microphoneID: String? { didSet { setupChanged(microphoneID != oldValue) } }
    @Published var screen = RecordScreenSelection.none { didSet { setupChanged(screen != oldValue) } }
    @Published var systemAudio = false { didSet { setupChanged(systemAudio != oldValue) } }
    @Published var separateVoiceFile = false { didSet { setupChanged(separateVoiceFile != oldValue) } }
    @Published var cameraCodec = RecordVideoCodecChoice.hevc { didSet { setupChanged(cameraCodec != oldValue) } }
    @Published var screenCodec = RecordVideoCodecChoice.hevc { didSet { setupChanged(screenCodec != oldValue) } }
    @Published var screenFrameRate = 30 { didSet { setupChanged(screenFrameRate != oldValue) } }
    @Published var screenFullRetina = false { didSet { setupChanged(screenFullRetina != oldValue) } }
    @Published var background: URL? { didSet { setupChanged(background != oldValue) } }
    @Published var content1: URL? { didSet { setupChanged(content1 != oldValue) } }
    @Published var content2: URL? { didSet { setupChanged(content2 != oldValue) } }
    @Published var copyAttachments = false { didSet { setupChanged(copyAttachments != oldValue) } }
    @Published var layoutID = "presenter" { didSet { setupChanged(layoutID != oldValue) } }
    @Published var sessionsFolder: URL { didSet { setupChanged(sessionsFolder != oldValue) } }
    @Published var name: String { didSet { setupChanged(name != oldValue) } }

    @Published private(set) var permissions: [RecordStreamKind: RecordCaptureAuthorizationStatus] = [:]
    /// Set after a screen permission request, which needs Lutty to be reopened before it takes effect.
    @Published private(set) var screenPermissionRequested = false

    /// What the current setup would record, or nil when nothing is chosen or the setup is invalid.
    @Published private(set) var plan: RecordPlan?
    @Published private(set) var planError: String?
    @Published private(set) var freeBytes: Int64?

    // MARK: Live meter and preview

    @Published private(set) var micLevel: RecordAudioMeterReading?
    @Published private(set) var monitorError: String?
    let cameraPreview = RecordCameraPreview()
    private var stageVisible = false
    private var monitor: RecordAVCaptureController?
    private var lastLevelUpdate = Date.distantPast

    // MARK: Recording

    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var faults: [RecordFault] = []
    @Published private(set) var marks: [RecordMark] = []
    @Published private(set) var startError: String?
    @Published private(set) var diskWarning: String?
    @Published private(set) var review: RecordTakeSummary?
    @Published private(set) var reviewFile: RecordTakeFile?
    @Published private(set) var reviewPlayer: AVPlayer?
    @Published private(set) var reviewError: String?
    /// Discard Take's confirmation is showing. (The app avoids `@State`: Command Line Tools lack SwiftUI's macros.)
    @Published var confirmingDiscard = false

    private let jobs: BackgroundJobs
    private let authorizer = SystemRecordCapturePermissionAuthorizer()
    private let discovery = SystemRecordCaptureDeviceDiscovery()
    private var coordinator: RecordLiveCaptureCoordinator?
    private var activePlan: RecordPlan?
    private var takeDirectory: URL?
    private var recordingStart: Date?
    private var flowTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var jobID: UUID?
    private var sleepActivity: NSObjectProtocol?
    private var lastDiskCheck = Date.distantPast
    private var loadingSetup = true
    private var observers: [NSObjectProtocol] = []
    private lazy var controls = RecordControlStrip(record: self)

    init(jobs: BackgroundJobs) {
        self.jobs = jobs
        let saved = LuttySettings.shared.record
        sessionsFolder = saved.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultSessionsFolder
        name = saved.name ?? "Talk"
        systemAudio = saved.systemAudio ?? false
        separateVoiceFile = saved.separateVoiceFile ?? false
        cameraCodec = saved.cameraCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc
        screenCodec = saved.screenCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc
        screenFrameRate = saved.screenFrameRate == 60 ? 60 : 30
        screenFullRetina = saved.screenFullRetina ?? false
        copyAttachments = saved.copyAttachments ?? false
        layoutID = saved.layoutID.flatMap { id in Self.layoutOptions.contains { $0.id == id } ? id : nil } ?? "presenter"
        screen = RecordScreenSelection(saved: saved.screen)
        Self.loaded = self
        refreshPermissions()
        refreshDevices(saved: saved)
        loadingSetup = false
        refreshPlan()
        observeSystem()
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

    var hasAnySource: Bool { cameraID != nil || microphoneID != nil || screen != .none }

    var selectedCamera: RecordCaptureDeviceDescriptor? { cameras.first { $0.id == cameraID } }
    var selectedMicrophone: RecordCaptureDeviceDescriptor? { microphones.first { $0.id == microphoneID } }

    /// The streams the setup needs permission for.
    var requiredStreams: [RecordStreamKind] {
        var streams: [RecordStreamKind] = []
        if cameraID != nil { streams.append(.camera) }
        if microphoneID != nil { streams.append(.microphone) }
        if screen != .none { streams.append(.screen) }
        return streams
    }

    func permission(_ stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
        permissions[stream] ?? .notDetermined
    }

    /// A chosen source still needs permission.
    var needsPermission: Bool { requiredStreams.contains { permission($0) != .authorized } }

    /// Minutes of recording the free disk space allows at the planned bitrates.
    var minutesLeft: Double? {
        guard let freeBytes, let plan = activePlan ?? plan else { return nil }
        return plan.recordingMinutesRemaining(freeBytes: freeBytes)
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
        if !hasAnySource { return "Choose a camera, microphone or screen" }
        if let blocked = requiredStreams.first(where: { [.denied, .restricted].contains(permission($0)) }) {
            return "Allow \(Self.streamName(blocked).lowercased()) access in Permissions"
        }
        if plan == nil { return planError ?? "Check the setup" }
        if diskStatus == .stop { return "Not enough free disk space" }
        return nil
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
        return frames.enumerated().map { index, entry in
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
                if screen != .none {
                    title = "Screen"
                    symbol = "display"
                    filled = true
                } else {
                    title = content1?.lastPathComponent ?? "Screen"
                    symbol = content1 == nil ? "display" : "film"
                    filled = content1 != nil
                }
            case .secondary:
                let content = screen != .none ? content1 : content2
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
            return RecordLayoutSlot(id: index, title: title, symbol: symbol, rect: rect, shape: shape,
                                    isCamera: slot.role == .camera, filled: filled)
        }
    }

    // MARK: Setup changes

    private func setupChanged(_ changed: Bool) {
        guard changed, !loadingSetup else { return }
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
            copyAttachments: copyAttachments,
            layoutID: layoutID,
            sessionsFolder: sessionsFolder.path,
            name: name)
        // The plan describes setup; a take in progress keeps the plan it started with.
        if phase == .idle { refreshPlan() }
        refreshMonitors()
    }

    /// The setup as `RecordPlanner` takes it.
    func planSettings() -> RecordPlanSettings {
        let hasScreen = screen.choice != nil
        return RecordPlanSettings(
            cameraDeviceID: cameraID,
            microphoneDeviceID: microphoneID,
            screen: screen.choice,
            systemAudio: hasScreen && systemAudio,
            separateVoiceFile: microphoneID != nil && separateVoiceFile,
            cameraCodec: cameraCodec,
            screenCodec: screenCodec,
            screenFrameRate: screenFrameRate,
            screenFullRetina: screenFullRetina,
            backgroundPath: background?.path,
            contentPaths: [content1, content2].compactMap { $0?.path },
            copyAttachments: copyAttachments,
            layoutID: layoutID,
            sessionsFolder: sessionsFolder,
            name: name)
    }

    /// Plans the next take, numbering it after the takes already in the session folder.
    private func makePlan() throws -> RecordPlan {
        let settings = planSettings()
        let pixels = screenPixelSize
        let first = try RecordPlanner.plan(settings, camera: selectedCamera, screenPixelSize: pixels)
        let existing = Self.takeNumbers(in: first.sessionFolder)
        guard !existing.isEmpty else { return first }
        return try RecordPlanner.plan(settings, camera: selectedCamera, screenPixelSize: pixels,
                                      existingTakeNumbers: existing)
    }

    func refreshPlan() {
        if hasAnySource {
            do {
                plan = try makePlan()
                planError = nil
            } catch {
                plan = nil
                planError = Self.describe(error)
            }
        } else {
            plan = nil
            planError = nil
        }
        refreshDisk()
    }

    private func refreshDisk() {
        freeBytes = Self.freeBytes(near: sessionsFolder)
        lastDiskCheck = Date()
    }

    /// The chosen screen target's pixel size, before the 4K cap the planner applies.
    private var screenPixelSize: RecordScreenPixelSize? {
        switch screen {
        case .none:
            return nil
        case .display(let id):
            return screenTargets?.display(withID: id)?.nativePixelSize
        case .window(let id):
            guard let window = screenTargets?.window(withID: id) else { return nil }
            let scale = NSScreen.screens.first { $0.frame.intersects(window.frame) }?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor ?? 2
            return try? RecordScreenCaptureSizing.resolvedPixelSize(
                sourceWidthPoints: Double(window.frame.width), sourceHeightPoints: Double(window.frame.height),
                pointPixelScale: Double(scale), maxLongEdgePixels: nil)
        case .application:
            return screenTargets?.displays.first(where: \.isMain)?.nativePixelSize
                ?? screenTargets?.displays.first?.nativePixelSize
        }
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

    private func receiveScreenTargets(_ found: RecordScreenShareableTargets) {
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
        // A saved window from an earlier launch is gone; a display or app that is not running reads as None.
        switch screen {
        case .display(let id) where found.display(withID: id) == nil: screen = .none
        case .window(let id) where screenTargets?.window(withID: id) == nil: screen = .none
        default: if phase == .idle { refreshPlan() }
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
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDevices()
                    self?.refreshMonitors()
                }
            })
        }
        // Returning from System Settings may have changed a permission.
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = self.permissions
                self.refreshPermissions()
                if before != self.permissions {
                    self.refreshDevices()
                    self.refreshScreenTargets()
                    self.refreshMonitors()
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
        }
        refreshMonitors()
    }

    /// Runs the camera preview and the microphone meter only while setting up with the Capture stage on screen.
    private func refreshMonitors() {
        let active = stageVisible && section == .capture && phase == .idle
        if active, let cameraID, permission(.camera) == .authorized {
            cameraPreview.start(deviceID: cameraID)
        } else if !(phase == .preparing || phase == .starting) {
            Task { await cameraPreview.stop() }
        }
        if active, let microphoneID, permission(.microphone) == .authorized {
            startMicMonitor(deviceID: microphoneID)
        } else if !isRecording {
            stopMicMonitor()
        }
    }

    private var monitoredMicrophone: String?

    private func startMicMonitor(deviceID: String) {
        if monitor != nil, monitoredMicrophone == deviceID { return }
        stopMicMonitor()
        let controller = RecordAVCaptureController()
        monitor = controller
        monitoredMicrophone = deviceID
        monitorError = nil
        let configuration = RecordAVMonitorConfiguration(microphone: RecordCaptureAudioConfig(),
                                                         microphoneDeviceID: deviceID)
        Task { [weak self] in
            do {
                try await controller.startMonitoring(configuration: configuration, onAudioLevel: { [weak self] reading in
                    Task { @MainActor [weak self] in self?.receiveLevel(reading) }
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
        Task { await controller.cancel() }
    }

    /// Closes the preview camera and the meter's microphone before the recording opens them.
    private func releaseMonitors() async {
        if let controller = monitor {
            monitor = nil
            monitoredMicrophone = nil
            await controller.cancel()
        }
        await cameraPreview.stop()
    }

    private func receiveLevel(_ reading: RecordAudioMeterReading) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelUpdate) >= 1.0 / 20 || reading.isClipping else { return }
        lastLevelUpdate = now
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
        guard canRecord else { return }
        startError = nil
        diskWarning = nil
        phase = .preparing
        flowTask = Task { [weak self] in
            guard let self else { return }
            guard await ensurePermissions() else {
                phase = .idle
                return
            }
            await releaseMonitors()
            for count in [3, 2, 1] {
                guard !Task.isCancelled else { return }
                phase = .countdown(count)
                AccessibilityNotification.Announcement("\(count)").post()
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            await beginCapture()
        }
    }

    func cancelCountdown() {
        switch phase {
        case .preparing, .countdown: break
        default: return
        }
        flowTask?.cancel()
        flowTask = nil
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

    private func beginCapture() async {
        phase = .starting
        do {
            let plan = try makePlan()
            let screenMetadata = screen.choice.flatMap { screenTargets?.deviceMetadata(for: $0.captureTarget) }
            let configuration = try plan.liveCaptureConfiguration(
                cameraSourceDevice: selectedCamera?.deviceMetadata,
                microphoneSourceDevice: selectedMicrophone?.deviceMetadata,
                screenSourceDevice: screenMetadata)
            let coordinator = RecordLiveCaptureCoordinator()
            self.coordinator = coordinator
            try await coordinator.start(
                configuration: configuration,
                onAudioLevel: { [weak self] source, reading in
                    guard source == .microphone else { return }
                    Task { @MainActor [weak self] in self?.receiveLevel(reading) }
                },
                onStreamFault: { [weak self] stream, interruption in
                    Task { @MainActor [weak self] in self?.receiveFault(stream, interruption) }
                })
            takeDirectory = await coordinator.activeTakeDirectory()
            activePlan = plan
            recordingStart = Date()
            elapsed = 0
            faults = []
            marks = []
            phase = .recording
            beginSleepGuard()
            let job = jobs.start("Recording \(plan.name)", kind: .recording, detail: "Take \(plan.nextTakeNumber) · 0:00")
            jobs.setCancellation(job, label: "Stop") { [weak self] in
                Task { @MainActor [weak self] in await self?.stopRecording() }
            }
            jobID = job
            controls.show()
            runTicker()
        } catch {
            coordinator = nil
            activePlan = nil
            takeDirectory = nil
            startError = Self.describe(error)
            phase = .idle
            refreshPlan()
        }
    }

    /// Stops every stream, finishes the files and shows the take's review. `interruption` records why, when the
    /// recording did not stop at the person's request, such as low disk space.
    func stopRecording(interruption: RecordInterruption? = nil) async {
        guard phase == .recording, let coordinator else { return }
        phase = .finalising
        ticker?.cancel()
        ticker = nil
        if let jobID { jobs.run(jobID, detail: "Finishing files…") }
        var session: RecordSession?
        var problem: String?
        do {
            session = try await coordinator.stop(interruption: interruption)
        } catch {
            problem = Self.describe(error)
            session = await coordinator.currentSession()
        }
        if session == nil, let takeDirectory {
            session = try? RecordSession.load(fromTakeDirectory: takeDirectory)
        }
        self.coordinator = nil
        endSleepGuard()
        controls.hide()
        let summary = makeSummary(session: session, problem: problem ?? interruption.map(Self.interruptionText))
        review = summary
        if let jobID {
            let failed = session == nil
            jobs.finish(jobID, state: failed ? .failed : .completed,
                        detail: failed ? (problem ?? "The take could not be saved.") : "\(summary.title) · \(Self.timeText(summary.duration))",
                        remaining: failed ? takeDirectory : nil)
        }
        jobID = nil
        activePlan = nil
        recordingStart = nil
        selectReviewFile(summary.files.first { $0.kind == .camera && $0.hasVideo } ?? summary.files.first(where: \.hasVideo))
        phase = .review
    }

    /// Quitting: cancels a countdown, or stops a recording and waits for its files.
    func finishForQuit() async {
        switch phase {
        case .preparing, .countdown: cancelCountdown()
        default: break
        }
        while phase == .starting { try? await Task.sleep(for: .milliseconds(100)) }
        if phase == .recording { await stopRecording(interruption: RecordInterruption(reason: .processTerminated,
                                                                                         detail: "Lutty quit.")) }
        while phase == .finalising { try? await Task.sleep(for: .milliseconds(100)) }
        reviewPlayer?.pause()
    }

    func addMark() {
        guard isRecording else { return }
        marks.append(RecordMark(elapsed: elapsed))
        AccessibilityNotification.Announcement("Mark \(marks.count)").post()
    }

    private func receiveFault(_ stream: RecordStreamKind, _ interruption: RecordInterruption) {
        guard phase == .recording || phase == .finalising else { return }
        let message = "\(Self.streamName(stream)) stopped: \(Self.interruptionText(interruption)). "
            + "The other sources keep recording."
        faults.append(RecordFault(stream: stream, message: message, elapsed: elapsed))
        controls.refresh()
    }

    private func runTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var lastSecond = -1
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, phase == .recording, let recordingStart else { return }
                elapsed = Date().timeIntervalSince(recordingStart)
                let second = Int(elapsed)
                if second != lastSecond {
                    lastSecond = second
                    controls.refresh()
                    if let jobID, let activePlan {
                        jobs.run(jobID, detail: "Take \(activePlan.nextTakeNumber) · \(elapsedText)")
                    }
                }
                if Date().timeIntervalSince(lastDiskCheck) >= 2 { checkDisk() }
            }
        }
    }

    /// Warns at 10 minutes of space left and stops cleanly at 1 minute.
    private func checkDisk() {
        refreshDisk()
        switch diskStatus {
        case .ok:
            diskWarning = nil
        case .warn:
            diskWarning = "Disk space is low: \(minutesLeftText ?? "a few minutes") at this quality. "
                + "Recording stops by itself when about 1 minute is left."
        case .stop:
            diskWarning = "The disk was nearly full, so Lutty stopped the recording."
            Task { await stopRecording(interruption: RecordInterruption(reason: .diskSpaceLow,
                                                                        detail: "Less than a minute of space left.")) }
        }
        controls.refresh()
    }

    private func beginSleepGuard() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: "Lutty is recording")
    }

    private func endSleepGuard() {
        if let sleepActivity { ProcessInfo.processInfo.endActivity(sleepActivity) }
        sleepActivity = nil
    }

    // MARK: Review

    private func makeSummary(session: RecordSession?, problem: String?) -> RecordTakeSummary {
        let folder = activePlan?.sessionFolder ?? plan?.sessionFolder ?? sessionsFolder
        var directory = takeDirectory
        if directory == nil, let number = session?.takeNumber,
           let folderName = try? RecordTakeNaming.takeFolderName(for: number) {
            directory = folder.appending(path: folderName, directoryHint: .isDirectory)
        }
        let files: [RecordTakeFile] = (session?.streams.all ?? []).compactMap { stream in
            guard let fileName = stream.fileName else { return nil }
            let url = (directory ?? folder).appending(path: fileName)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            return RecordTakeFile(
                kind: stream.kind, fileName: fileName, url: url,
                duration: stream.timing.durationNanoseconds.map { Double($0) / 1_000_000_000 },
                bytes: bytes, status: Self.statusText(stream.status),
                problem: stream.interruption.map(Self.interruptionText),
                hasVideo: stream.video != nil)
        }
        let status = session.map { Self.takeStatusText($0.status) } ?? "Not saved"
        return RecordTakeSummary(
            name: session?.name ?? activePlan?.name ?? name, takeNumber: session?.takeNumber,
            takeDirectory: directory, sessionFolder: folder, files: files, duration: elapsed, marks: marks,
            faults: faults, status: status, problem: problem ?? session?.interruption.map(Self.interruptionText))
    }

    func selectReviewFile(_ file: RecordTakeFile?) {
        reviewPlayer?.pause()
        reviewFile = file
        reviewPlayer = file.map { AVPlayer(url: $0.url) }
    }

    /// Keeps the setup and returns to it for the next take, whose number goes up.
    func recordAnotherTake() {
        guard phase == .review else { return }
        closeReview()
    }

    func revealTake() {
        guard let review else { return }
        if let directory = review.takeDirectory, FileManager.default.fileExists(atPath: directory.path) {
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([review.sessionFolder])
        }
    }

    /// Moves the take's folder to the Bin. The view asks first.
    func discardTake() {
        guard phase == .review, let directory = review?.takeDirectory else { return }
        reviewPlayer?.pause()
        reviewPlayer = nil
        do {
            try FileManager.default.trashItem(at: directory, resultingItemURL: nil)
            closeReview()
        } catch {
            reviewError = "Lutty couldn’t move the take to the Bin: \(error.localizedDescription)"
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

    // MARK: Files

    private static func takeNumbers(in folder: URL) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap(RecordTakeNaming.takeNumber(from:))
    }

    /// Free space on the volume that holds `folder`, or its nearest existing parent.
    private static func freeBytes(near folder: URL) -> Int64? {
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url = url.deletingLastPathComponent()
        }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
