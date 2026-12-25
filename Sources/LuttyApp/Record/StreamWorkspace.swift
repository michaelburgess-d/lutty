import AppKit
import Combine
import CoreGraphics
import CoreVideo
import Foundation
import LuttyCore
import os
import SwiftUI
import LuttyRecord
import LuttyComposite

/// State and orchestration controller for `Record › Stream` (Plan 83).
///
/// Owns the isolated `LiveCompositor`, pure-Swift `StreamDisplayBackend` (`CGVirtualDisplay`
/// runtime + display discovery), `StreamOutputRouter` fallback chain, `StreamOutputWindowController`,
/// `StreamPointerGuard`, and Stream-mode `RecordGlobalHotKeys`. Keeps frame rendering strictly off
/// `@MainActor` while providing reactive UI state for `StreamStage` and `StreamPanel`.
@MainActor
final class StreamWorkspace: ObservableObject {
    weak var record: RecordWorkspace? {
        didSet {
            oldValue?.screenPreview.onFeedEvent = nil
            bindScreenPreviewEvents()
        }
    }

    let compositor = LiveCompositor()
    let outputWindowController = StreamOutputWindowController()
    let pointerGuard = StreamPointerGuard()

    private let displayBackend: StreamDisplayBackend
    private let outputRouter = StreamOutputRouter()
    private let streamHotKeys = RecordGlobalHotKeys()
    private let teardownBag = KeyedTaskBag()

    // MARK: - Published UI State (discrete changes only — never per-frame)

    @Published private(set) var isOnAir = false
    @Published private(set) var activeRoute: StreamOutputRoute?
    @Published private(set) var displaySize: StreamDisplaySize = .fullHD
    @Published var selectedPreset: StreamDisplayPreset = .fullHD {
        didSet {
            guard !loadingPreferences, selectedPreset != oldValue else { return }
            handlePresetSelectionChanged(selectedPreset)
        }
    }
    /// The preset in use. A change of size while on air can still be cancelled until it is confirmed.
    var settledPreset: StreamDisplayPreset { pendingOnAirResize == nil ? selectedPreset : displaySize.matchedPreset }
    @Published var customWidthText: String = "1920"
    @Published var customHeightText: String = "1080"
    @Published private(set) var customSizeError: String?
    @Published private(set) var frameRate: StreamFrameRate = .fps30
    @Published var outputModePreference: StreamOutputModePreference = .automatic {
        didSet {
            guard !loadingPreferences, outputModePreference != oldValue else { return }
            persistStreamPreferences()
        }
    }
    @Published var preferredRealDisplayID: CGDirectDisplayID?
    @Published var showSafeArea: Bool = false {
        didSet {
            guard !loadingPreferences, showSafeArea != oldValue else { return }
            persistStreamPreferences()
        }
    }
    @Published var pointerGuardEnabled: Bool = true {
        didSet {
            guard !loadingPreferences, pointerGuardEnabled != oldValue else { return }
            syncPointerGuard()
            persistStreamPreferences()
        }
    }
    @Published var recordToo: Bool = false {
        didSet {
            guard !loadingPreferences, recordToo != oldValue else { return }
            persistStreamPreferences()
        }
    }
    @Published var selectedConnectApp: StreamConnectApp = .zoom {
        didSet {
            guard !loadingPreferences, selectedConnectApp != oldValue else { return }
            persistStreamPreferences()
        }
    }
    @Published private(set) var pendingOnAirResize: StreamDisplaySize?
    @Published private(set) var pendingOnAirFrameRate: StreamFrameRate?
    @Published private(set) var availableRealDisplays: [StreamDisplayTargetInfo] = []
    @Published private(set) var virtualDisplaySupported: Bool = false
    @Published private(set) var fallbackNotice: String?
    /// Why going on air last failed or was refused. Show `goOnAirError`, which goes once the cause is fixed.
    @Published private(set) var errorMessage: String?
    /// The broadcast ended without the person asking, until it is closed or they are on air again.
    @Published private(set) var offAirNotice: UnexpectedOffAir?
    /// The screen feed stopped while on air and its automatic restart failed, until fixed or dismissed.
    @Published private(set) var screenFeedNotice: ScreenFeedNotice?
    /// The chosen camera disconnected or stopped while on air, until it returns, another is chosen, or dismissed.
    @Published private(set) var cameraFeedNotice: CameraFeedNotice?
    /// Closed by the presenter for the rest of this session.
    @Published private(set) var wholeDisplayAdviceDismissed = false
    @Published private(set) var onAirElapsedSeconds: Int = 0
    @Published private(set) var activeContentIndex: Int?
    @Published private(set) var isContentPlaying: Bool = false
    @Published private(set) var focusedRole: CompositeSlotRole = .focus
    @Published private(set) var lastCueFeedback: String?

    private var loadingPreferences = true
    private var syncingCompositeOutput = false
    private var startedRecordingWithStream = false
    private var streamStageVisible = false
    /// What people could see when it was last checked on air, so only a change for the worse is announced.
    private var announcedReadinessLevel: StreamReadiness.Level = .ready
    /// Going on air was refused because nothing would show.
    private var wasRefused = false
    private var tapsAttached = false
    private var screenFeedRecovery = ScreenFeedRecovery()
    private var trackedScreenSelection: RecordScreenSelection?
    private var trackedPickerFilterID: ObjectIdentifier?
    private var appliedCueProfile: RecordGlobalCueProfile?
    private var settingsCancellables: Set<AnyCancellable> = []

    init(record: RecordWorkspace?) {
        self.record = record
        self.displayBackend = StreamDisplayBackend(
            windowController: outputWindowController,
            surfaceHub: compositor.outputHub
        )

        loadStreamPreferences()
        virtualDisplaySupported = displayBackend.isVirtualDisplaySupported
        availableRealDisplays = displayBackend.availableRealDisplays(excluding: [])
        if preferredRealDisplayID == nil {
            preferredRealDisplayID = secondaryRealDisplays.first?.displayID
        }

        displayBackend.setCallbacks(
            onVirtualDisplayTerminated: { [weak self] displayID in
                self?.handleVirtualDisplayTerminatedExternally(displayID: displayID)
            },
            onOutputWindowUserClosed: { [weak self] in
                self?.handleOutputWindowClosedByUser()
            }
        )

        compositor.setOnContentPlaybackEnded { [weak self] in
            self?.isContentPlaying = false
        }

        LuttySettings.shared.$record
            .map(\.globalCues)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.syncStreamHotKeys()
            }
            .store(in: &settingsCancellables)

        loadingPreferences = false
        let pointerGuard = self.pointerGuard
        let streamHotKeys = self.streamHotKeys
        teardownBag.storeCleanup("streamResources") {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    pointerGuard.deactivate()
                    streamHotKeys.stop()
                }
            } else {
                Task { @MainActor in
                    pointerGuard.deactivate()
                    streamHotKeys.stop()
                }
            }
        }
        syncCompositorConfiguration()
        bindScreenPreviewEvents()
    }

    deinit {
        teardownBag.cancelAll()
        compositor.stop()
    }

    // MARK: - Derived State

    var onAirElapsedText: String {
        RecordWorkspace.timeText(TimeInterval(onAirElapsedSeconds))
    }

    var secondaryRealDisplays: [StreamDisplayTargetInfo] {
        availableRealDisplays.filter { !$0.isMain && !$0.isVirtual }
    }

    var hasPendingDisplayChange: Bool {
        pendingOnAirResize != nil || pendingOnAirFrameRate != nil
    }

    var isDisplaySettingsDefault: Bool {
        selectedPreset == .fullHD
            && displaySize == .fullHD
            && frameRate == .fps30
            && outputModePreference == .automatic
            && pointerGuardEnabled
            && !showSafeArea
            && !hasPendingDisplayChange
    }

    func resetDisplaySettings() {
        guard !isOnAir else { return }
        pendingOnAirResize = nil
        pendingOnAirFrameRate = nil
        customSizeError = nil
        selectedPreset = .fullHD
        displaySize = .fullHD
        customWidthText = "\(StreamDisplaySize.fullHD.width)"
        customHeightText = "\(StreamDisplaySize.fullHD.height)"
        requestFrameRate(.fps30)
        outputModePreference = .automatic
        pointerGuardEnabled = true
        showSafeArea = false
        syncCompositorConfiguration()
        persistStreamPreferences()
    }

    var currentShareTargetName: String {
        switch activeRoute {
        case let .virtualDisplay(_, name, _, _):
            return name
        case let .realDisplay(_, name, _):
            return name
        case .outputWindow:
            return StreamFormatConfiguration.defaultWindowTitle
        case nil:
            return outputModePreference == .outputWindow
                ? StreamFormatConfiguration.defaultWindowTitle
                : StreamFormatConfiguration.defaultDisplayName
        }
    }

    var activeConnectGuide: StreamConnectGuide {
        StreamConnectGuide.guide(for: selectedConnectApp, shareTargetName: currentShareTargetName)
    }

    var activeOutputDisplaySize: StreamDisplaySize {
        activeRoute?.outputSize ?? displaySize
    }

    var statusSummary: String {
        if isOnAir {
            let routeLabel = activeRoute?.summary ?? "\(displaySize.formatted) · \(frameRate.title)"
            return "\(routeLabel) · \(onAirElapsedText)"
        }
        let state = switch readiness.level {
        case .ready: "Ready"
        case .partial: "Partly ready"
        case .blocked: "Not ready"
        }
        return "\(state) · \(displaySize.formatted) · \(frameRate.title)"
    }

    /// What people would see now, and what is missing. Every place that offers Go On Air uses this.
    var readiness: StreamReadiness {
        guard let record else {
            return StreamReadiness.evaluate(.init(camera: .notChosen, screen: .notChosen, isOnAir: isOnAir))
        }
        let layout = record.activeLayout
        let roles = Set(layout.slots.filter { !$0.isHidden }.map(\.role))
        let missingPictures = layout.missingImagePaths()
        let hasVisiblePart = (layout.customParts ?? []).count { !$0.isHidden } > missingPictures.count
        return StreamReadiness.evaluate(.init(
            camera: cameraState(record),
            screen: screenState(record),
            hasContent: record.content1 != nil || record.content2 != nil,
            layoutShowsCamera: roles.contains(.camera),
            layoutShowsScreenOrContent: roles.contains(.focus) || roles.contains(.secondary),
            hasOwnPicture: hasVisiblePart || roles.contains(.card)
                || (roles.contains(.background) && record.background != nil),
            missingPicture: missingPictures.first.map { URL(fileURLWithPath: $0).itemName },
            outputProblem: isOnAir ? nil : outputProblem,
            isOnAir: isOnAir))
    }

    private func cameraState(_ record: RecordWorkspace) -> StreamReadiness.SourceState {
        guard record.cameraID != nil else {
            guard let missing = record.missingDevices[.camera] else { return .notChosen }
            return .missing(name: missing.name ?? "The camera you chose")
        }
        let name = record.selectedCamera?.name ?? "Camera"
        switch record.permission(.camera) {
        case .authorized:
            let previewFailed = record.previewOwnsCameraFeed && record.cameraPreview.failure != nil
            return (previewFailed || cameraFeedNotice != nil) ? .missing(name: name) : .ready(name: name)
        case .notDetermined: return .notAsked(name: name)
        case .denied, .restricted: return .notAllowed(name: name)
        }
    }

    private func screenState(_ record: RecordWorkspace) -> StreamReadiness.SourceState {
        let name = record.screenDisplayLabel
        let previewFailed: Bool = if case .failed = record.screenPreview.state {
            record.previewOwnsScreenFeed
        } else {
            false
        }
        switch record.screen {
        case .none:
            return record.missingScreen == nil
                ? .notChosen : .missing(name: record.missingScreenName ?? "The screen you chose")
        case .picker:
            // The system picker gives access to what was picked, so it needs no other permission.
            guard record.pickerScreenFilter != nil else { return .notChosen }
            return (previewFailed || screenFeedNotice != nil) ? .missing(name: name) : .ready(name: name)
        case .display, .window, .application:
            guard record.permission(.screen) == .authorized else {
                // macOS never says that screen recording was refused, so asking once is the best clue.
                return record.screenPermissionRequested ? .notAllowed(name: name) : .notAsked(name: name)
            }
            if previewFailed || screenFeedNotice != nil {
                return .missing(name: name)
            }
            if record.screenPreview.state != .running, let targets = record.screenTargets {
                switch record.screen {
                case .display(let id) where targets.display(withID: id) == nil:
                    return .missing(name: "The display you chose")
                case .window(let id) where targets.window(withID: id) == nil:
                    return .missing(name: "The window you chose")
                case .application(let bundle, _) where targets.application(bundleIdentifier: bundle) == nil:
                    return .missing(name: "The app you chose")
                default:
                    break
                }
            }
            return .ready(name: name)
        }
    }

    private var outputProblem: String? {
        switch outputModePreference {
        case .realDisplay where secondaryRealDisplays.isEmpty:
            "No second display is connected. Connect one, or choose another output."
        case .virtualDisplay where !virtualDisplaySupported:
            "This Mac can’t make a virtual display. Choose another output."
        default:
            nil
        }
    }

    /// Does the one thing the checklist asks for. The caller brings Stream into view first when it isn't.
    func perform(_ fix: StreamReadiness.Fix) {
        guard let record else { return }
        switch fix {
        case .allowCamera: record.requestPermission(.camera)
        case .allowScreen: record.requestPermission(.screen)
        case .openCameraSettings: record.openPrivacySettings(.camera)
        case .openScreenSettings: record.openPrivacySettings(.screen)
        case .chooseCamera: record.revealSources()
        case .chooseScreen:
            if record.permission(.screen) == .authorized {
                record.refreshScreenTargets()
                record.revealSources()
            } else {
                record.presentScreenPicker()
            }
        case .chooseLayout: record.revealAndHighlightSection(record.section == .stream ? "record.stream" : "record.layout")
        case .chooseOutput:
            if record.section == .stream {
                record.revealAndHighlightSection("record.stream.display")
            } else {
                // Only Stream has the output settings. Automatic always finds an output that works.
                outputModePreference = .automatic
                let notice = "Output mode is now Automatic."
                record.onStatusNotice?(notice)
                luttyAnnounce(notice)
            }
        }
    }

    /// Why the person isn't on air after asking to be, until it is closed, fixed or tried again.
    var goOnAirError: String? {
        guard !isOnAir, let errorMessage else { return nil }
        guard wasRefused else { return errorMessage }
        let readiness = self.readiness
        return readiness.canGoOnAir ? nil : readiness.message
    }

    func dismissError() {
        errorMessage = nil
        MenuBarCompanion.shared.refreshFromRecord()
    }

    func dismissFallbackNotice() { fallbackNotice = nil }

    func dismissOffAirNotice() {
        offAirNotice = nil
        MenuBarCompanion.shared.refreshFromRecord()
    }

    var isHoldingFailedScreenFeed: Bool {
        screenFeedRecovery.failedReason != nil
    }

    /// Lets a screen that failed start again, such as after the Mac wakes.
    func allowScreenRestart() {
        guard isHoldingFailedScreenFeed else { return }
        screenFeedRecovery.resetForSourceChange()
    }

    func restartScreenFeed() {
        guard let record else { return }
        screenFeedNotice = nil
        screenFeedRecovery.resetForSourceChange()
        if !record.restartScreenPreviewForStream() {
            perform(.chooseScreen)
        }
        MenuBarCompanion.shared.refreshFromRecord()
    }

    func dismissScreenFeedNotice() {
        screenFeedNotice = nil
        MenuBarCompanion.shared.refreshFromRecord()
    }

    func dismissCameraFeedNotice() {
        cameraFeedNotice = nil
        record?.dismissNotice(RecordNotice.missingID(.camera))
        MenuBarCompanion.shared.refreshFromRecord()
    }

    var showsWholeDisplayAdvice: Bool {
        guard let record, record.permission(.screen) == .authorized || record.screen == .picker,
              record.activeLayout.slots.contains(where: { !$0.isHidden && ($0.role == .focus || $0.role == .secondary) })
        else { return false }
        return WholeDisplayAdvice.shouldShow(
            screenTargetKind: record.selectedScreenTargetKind,
            dismissedForSession: wholeDisplayAdviceDismissed
        )
    }

    func dismissWholeDisplayAdvice() {
        wholeDisplayAdviceDismissed = true
    }

    /// The chosen camera disconnected while on air and not recording. Clears its frame and alerts once.
    func cameraLostWhileOnAir(_ missing: MissingDevice) {
        guard isOnAir else { return }
        compositor.clearCameraFrame()
        let notice = CameraFeedNotice(sourceName: missing.name ?? "The camera you chose")
        cameraFeedNotice = notice
        syncCompositorConfiguration()
        announcedReadinessLevel = readiness.level
        luttyAnnounce(
            RecordNotice.spoken(.error, title: CameraFeedNotice.title, message: notice.message),
            urgent: true
        )
        MenuBarCompanion.shared.streamCameraFeedStopped(notice)
    }

    func clearCameraPicture() {
        compositor.clearCameraFrame()
    }

    /// The take being recorded lost its camera, which fed the broadcast too.
    func recordedCameraEnded(missing: MissingDevice?, reason: RecordInterruptionReason?) {
        guard isOnAir else { return }
        compositor.clearCameraFrame()
        let sourceName = missing?.name ?? "The camera you chose"
        let detail: String = switch reason {
        case .permissionRevoked: "Permission was turned off. People can’t see it now."
        case .deviceDisconnected, nil: ""
        default: "People can’t see it now."
        }
        let notice = CameraFeedNotice(sourceName: sourceName, reason: detail)
        cameraFeedNotice = notice
        syncCompositorConfiguration()
        announcedReadinessLevel = readiness.level
        MenuBarCompanion.shared.streamCameraFeedStopped(notice)
    }

    /// Updates the live picture and notice if the camera preview itself fails or recovers while preview owns the feed.
    func handleCameraPreviewFailure(_ failure: String?) {
        guard let record, record.previewOwnsCameraFeed else { return }
        if let failure {
            compositor.clearCameraFrame()
            if isOnAir, cameraFeedNotice == nil {
                let sourceName = record.selectedCamera?.name ?? record.missingDevices[.camera]?.name ?? "The camera you chose"
                let notice = CameraFeedNotice(sourceName: sourceName, reason: failure)
                cameraFeedNotice = notice
                syncCompositorConfiguration()
                announcedReadinessLevel = readiness.level
                luttyAnnounce(
                    RecordNotice.spoken(.error, title: CameraFeedNotice.title, message: notice.message),
                    urgent: true
                )
                MenuBarCompanion.shared.streamCameraFeedStopped(notice)
            } else {
                syncCompositorConfiguration()
                objectWillChange.send()
            }
        } else {
            // A preview that has only been stopped has no failure either, which doesn't bring the camera back.
            if cameraFeedNotice != nil, record.cameraPreview.deviceID != nil, record.missingDevices[.camera] == nil,
               record.permission(.camera) == .authorized {
                cameraFeedNotice = nil
                MenuBarCompanion.shared.refreshFromRecord()
            }
            syncCompositorConfiguration()
            objectWillChange.send()
        }
    }

    private func bindScreenPreviewEvents() {
        guard let record else { return }
        trackedScreenSelection = record.screen
        trackedPickerFilterID = record.pickerScreenFilter.map(ObjectIdentifier.init)
        record.screenPreview.onFeedEvent = { [weak self] event in
            self?.handleScreenFeedEvent(event)
        }
        if record.screenPreview.state.isActive {
            screenFeedRecovery.startFeed(id: record.screenPreview.feedGeneration)
            if record.screenPreview.state == .running {
                screenFeedRecovery.feedRunning(id: record.screenPreview.feedGeneration, at: Self.uptimeSeconds())
            }
        }
    }

    private func handleScreenFeedEvent(_ event: RecordScreenPreview.FeedEvent) {
        switch event {
        case .started(let generation):
            screenFeedRecovery.startFeed(id: generation)
            if !screenFeedRecovery.retryUsed, screenFeedNotice != nil {
                screenFeedNotice = nil
                MenuBarCompanion.shared.refreshFromRecord()
            }
            objectWillChange.send()
        case .running(let generation):
            screenFeedRecovery.feedRunning(id: generation, at: Self.uptimeSeconds())
            let hadNotice = screenFeedNotice != nil
            if hadNotice { screenFeedNotice = nil }
            syncCompositorConfiguration()
            objectWillChange.send()
            if isOnAir {
                announcedReadinessLevel = readiness.level
            }
            if hadNotice {
                MenuBarCompanion.shared.refreshFromRecord()
            }
        case .stopped:
            screenFeedRecovery.deliberateStop()
            if screenFeedNotice != nil {
                screenFeedNotice = nil
                MenuBarCompanion.shared.refreshFromRecord()
            }
            objectWillChange.send()
        case .failed(let generation, let reason):
            guard let record, record.previewOwnsScreenFeed else { return }
            switch screenFeedRecovery.feedFailed(
                id: generation,
                reason: reason,
                isOnAir: isOnAir,
                at: Self.uptimeSeconds()
            ) {
            case .ignore:
                if !isOnAir, generation == record.screenPreview.feedGeneration {
                    compositor.clearScreenFrame()
                    syncCompositorConfiguration()
                    objectWillChange.send()
                }
            case .restartOnce:
                if !record.restartScreenPreviewForStream() {
                    screenFeedRecovery.markRestartCouldNotStart(reason: reason)
                    reportScreenFeedFailure(reason: reason)
                }
            case .reportFailure(let failureReason):
                reportScreenFeedFailure(reason: failureReason)
            }
        }
    }

    /// The take being recorded lost its screen, which fed the broadcast too, so the preview takes over once.
    func recordedScreenEnded() {
        // Neither a restart nor going on air later may show the last picture of a screen that has gone.
        compositor.clearScreenFrame()
        guard isOnAir, let record else { return }
        let feed = record.screenPreview.feedGeneration
        screenFeedRecovery.startFeed(id: feed)
        handleScreenFeedEvent(.failed(generation: feed, reason: ""))
    }

    private func reportScreenFeedFailure(reason: String) {
        compositor.clearScreenFrame()
        let sourceName = record?.screenDisplayLabel ?? "Screen"
        let notice = ScreenFeedNotice(sourceName: sourceName, reason: reason)
        screenFeedNotice = notice
        syncCompositorConfiguration()
        announcedReadinessLevel = readiness.level
        luttyAnnounce(
            RecordNotice.spoken(.error, title: ScreenFeedNotice.title, message: notice.message),
            urgent: true
        )
        MenuBarCompanion.shared.streamScreenFeedStopped(notice)
    }

    private static func uptimeSeconds() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: - Display Discovery & Stage Visibility

    func refreshAvailableDisplays() {
        virtualDisplaySupported = displayBackend.isVirtualDisplaySupported
        availableRealDisplays = displayBackend.availableRealDisplays(excluding: StreamVirtualDisplayExclusion.activeDisplayIDs)
        if let preferred = preferredRealDisplayID,
           !secondaryRealDisplays.contains(where: { $0.displayID == preferred }) {
            preferredRealDisplayID = secondaryRealDisplays.first?.displayID
        } else if preferredRealDisplayID == nil {
            preferredRealDisplayID = secondaryRealDisplays.first?.displayID
        }
    }

    func setStreamStageVisible(_ visible: Bool) {
        guard streamStageVisible != visible else { return }
        streamStageVisible = visible
        if visible {
            refreshAvailableDisplays()
            if record?.screenTargets == nil { record?.refreshScreenTargets() }
        }
        syncCompositorLifecycle()
        record?.refreshMonitors()
    }

    func syncFromRecordState() {
        if let activeContentIndex {
            let url = activeContentIndex == 0 ? record?.content1 : record?.content2
            if url == nil {
                self.activeContentIndex = nil
                self.isContentPlaying = false
            }
        }
        if record?.cameraID == nil || record?.missingDevices[.camera] != nil || record?.permission(.camera) != .authorized {
            compositor.clearCameraFrame()
        }
        if cameraFeedNotice != nil,
           let record,
           record.missingDevices[.camera] == nil,
           record.cameraID == nil || record.permission(.camera) == .authorized,
           !(record.previewOwnsCameraFeed && record.cameraPreview.failure != nil) {
            cameraFeedNotice = nil
            MenuBarCompanion.shared.refreshFromRecord()
        }
        let currentScreen = record?.screen
        let currentFilterID = record?.pickerScreenFilter.map(ObjectIdentifier.init)
        if currentScreen != trackedScreenSelection || currentFilterID != trackedPickerFilterID {
            trackedScreenSelection = currentScreen
            trackedPickerFilterID = currentFilterID
            screenFeedRecovery.resetForSourceChange()
            if screenFeedNotice != nil {
                screenFeedNotice = nil
                MenuBarCompanion.shared.refreshFromRecord()
            }
        }
        if record?.screen == RecordScreenSelection.none || record == nil
            || (record?.screen != .picker && record?.permission(.screen) != .authorized) {
            compositor.clearScreenFrame()
        }
        // The take that going on air started has ended, so going off air has nothing to stop. A later take is its own.
        if record?.phase == .idle || record?.phase == .review { startedRecordingWithStream = false }
        syncCompositorConfiguration()
        syncCompositorLifecycle()
        syncStreamHotKeys()
        announceReadinessLoss()
    }

    /// Says when people stop seeing something they were seeing.
    private func announceReadinessLoss() {
        guard isOnAir else { return }
        let now = readiness
        let isWorse = now.level != announcedReadinessLevel
            && (now.level == .blocked || announcedReadinessLevel == .ready)
        announcedReadinessLevel = now.level
        if isWorse, let message = now.message {
            luttyAnnounce(RecordNotice.spoken(.warning, message: message), urgent: now.level == .blocked)
        }
    }

    func syncInitialOutputWithComposite() {
        syncOutputToComposite()
    }

    func syncFromCompositeOutput(_ output: CompositeOutputSettings) {
        guard !isOnAir, !syncingCompositeOutput else { return }
        var changed = false
        if let valid = try? StreamDisplaySize.validated(width: output.width, height: output.height),
           valid != displaySize {
            displaySize = valid
            let prevLoading = loadingPreferences
            loadingPreferences = true
            selectedPreset = valid.matchedPreset
            loadingPreferences = prevLoading
            customWidthText = "\(valid.width)"
            customHeightText = "\(valid.height)"
            customSizeError = nil
            changed = true
        }
        let mappedRate: StreamFrameRate? = switch output.frameRate {
        case .rate30: .fps30
        case .rate60: .fps60
        default: nil
        }
        if let mappedRate, mappedRate != frameRate {
            frameRate = mappedRate
            changed = true
        }
        if changed {
            syncCompositorConfiguration()
            record?.refreshMonitors()
            persistStreamPreferences()
        }
    }

    // MARK: - On Air / Off Air Lifecycle

    func toggleOnAir() {
        if isOnAir {
            goOffAir()
        } else {
            goOnAir()
        }
    }

    func goOnAir() {
        guard !isOnAir else { return }
        wasRefused = false
        errorMessage = nil
        fallbackNotice = nil
        offAirNotice = nil
        pendingOnAirResize = nil
        pendingOnAirFrameRate = nil

        record?.refreshPermissions()
        refreshAvailableDisplays()
        syncCompositorConfiguration()

        // Nobody should find out from the meeting that they are showing a black picture.
        let ready = self.readiness
        guard ready.canGoOnAir else {
            wasRefused = true
            reportGoOnAirFailure(ready.message ?? "People would see a black picture.")
            return
        }

        do {
            let outcome = try outputRouter.startOutput(
                configuration: currentFormatConfiguration(),
                provider: displayBackend
            )
            activeRoute = outcome.route
            fallbackNotice = outcome.fallbackNotice
            screenFeedNotice = nil
            cameraFeedNotice = nil
            screenFeedRecovery.resetRetryBudget()
            isOnAir = true
            record?.syncSleepGuard()
            record?.rememberTeachingLayout()
            onAirElapsedSeconds = 0
            lastCueFeedback = nil

            syncCompositorConfiguration()
            syncPointerGuard()
            compositor.start(renderToOutputWindow: true)
            attachPreviewTaps()
            startElapsedTicker()

            record?.refreshScreenTargets()
            record?.refreshMonitors()
            syncStreamHotKeys()

            announcedReadinessLevel = ready.level
            startedRecordingWithStream = false
            if recordToo, let record {
                if record.phase == .review {
                    record.recordAnotherTake()
                }
                // A take that is already running keeps going and stays its own.
                if record.phase == .idle {
                    startedRecordingWithStream = record.canRecord
                    // When it can't record, Record says why, here and in the menu bar.
                    record.startRecordingForStream()
                }
            }

            luttyAnnounce("On air on \(currentShareTargetName).")
            MenuBarCompanion.shared.refreshFromRecord()
        } catch {
            isOnAir = false
            activeRoute = nil
            compositor.setOutputWindowActive(false)
            pointerGuard.deactivate()
            streamHotKeys.stop()
            appliedCueProfile = nil
            reportGoOnAirFailure(FailureText.plainReason(for: error))
        }
    }

    private func reportGoOnAirFailure(_ message: String) {
        errorMessage = message
        luttyAnnounce(RecordNotice.spoken(.error, title: Self.notOnAirTitle, message: message), urgent: true)
        MenuBarCompanion.shared.streamDidNotGoOnAir(message)
    }

    static let notOnAirTitle = "You are not on air"

    func goOnAirAgain() {
        offAirNotice = nil
        goOnAir()
    }

    func goOffAir() {
        let shouldStopRecording = startedRecordingWithStream
        tearDownOutput(stopCompositorCompletely: !streamStageVisible)

        if shouldStopRecording, let record {
            Task { @MainActor [weak record] in
                await record?.stopOrCancelRecordingForStream()
            }
        }

        record?.refreshScreenTargets()
        record?.refreshMonitors()
        luttyAnnounce("Off air.")
        MenuBarCompanion.shared.refreshFromRecord()
    }

    /// Synchronous idempotent teardown called on application termination (`applicationWillTerminate` / `finishForQuit`)
    /// so Lutty never leaves a phantom virtual display or output window behind.
    func goOffAirSynchronously() {
        guard isOnAir || activeRoute != nil || compositor.isRunning || outputWindowController.isOpen else {
            return
        }
        tearDownOutput(stopCompositorCompletely: true)
    }

    private func tearDownOutput(stopCompositorCompletely: Bool) {
        let previousRoute = activeRoute
        if isOnAir { record?.rememberTeachingLayout() }
        isOnAir = false
        record?.syncSleepGuard()
        activeRoute = nil
        screenFeedNotice = nil
        cameraFeedNotice = nil
        screenFeedRecovery.resetRetryBudget()
        pendingOnAirResize = nil
        pendingOnAirFrameRate = nil
        startedRecordingWithStream = false
        onAirElapsedSeconds = 0
        lastCueFeedback = nil

        teardownBag.cancel("elapsed")
        teardownBag.cancel("wake")
        pointerGuard.deactivate()
        streamHotKeys.stop()
        appliedCueProfile = nil

        if stopCompositorCompletely {
            detachPreviewTaps()
            compositor.stop()
        } else {
            compositor.setOutputWindowActive(false)
        }

        outputRouter.stopOutput(route: previousRoute, provider: displayBackend)
        refreshAvailableDisplays()
    }

    private func handleVirtualDisplayTerminatedExternally(displayID: CGDirectDisplayID) {
        guard isOnAir, activeRoute?.displayID == displayID else { return }
        goOffAirUnexpectedly(.virtualDisplayClosed)
    }

    private func handleOutputWindowClosedByUser() {
        guard isOnAir, case .outputWindow = activeRoute else { return }
        goOffAirUnexpectedly(.outputWindowClosed)
    }

    private func goOffAirUnexpectedly(_ reason: UnexpectedOffAir) {
        goOffAir()
        fallbackNotice = nil
        offAirNotice = reason
        luttyAnnounce(RecordNotice.spoken(.error, title: UnexpectedOffAir.title, message: reason.message), urgent: true)
        MenuBarCompanion.shared.streamWentOffAirUnexpectedly(reason)
    }

    /// Checks after the Mac wakes that the active output display or window still exists.
    /// If it vanished during sleep, goes off air with the existing off-air notice. A display can take several
    /// seconds to come back after waking, so it is looked for until then.
    func verifyOutputAfterWake() {
        let task = Task { [weak self] in
            for _ in 0..<10 {
                guard let self, self.isOnAir, self.outputLostInSleep() != nil else { return }
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            guard let self, self.isOnAir, let reason = self.outputLostInSleep() else { return }
            self.goOffAirUnexpectedly(reason)
        }
        teardownBag.replace("wake", task: task)
    }

    private func outputLostInSleep() -> UnexpectedOffAir? {
        refreshAvailableDisplays()
        let onlineIDs = displayBackend.onlineDisplayIDsWithValidBounds()
        let windowOpen = outputWindowController.isOutputWindowPresent
        return UnexpectedOffAir.afterWake(
            route: activeRoute,
            onlineDisplayIDs: onlineIDs,
            outputWindowOpen: windowOpen
        )
    }

    // MARK: - Size & Frame Rate Controls

    private func handlePresetSelectionChanged(_ preset: StreamDisplayPreset) {
        customSizeError = nil
        guard let fixed = preset.fixedSize else {
            // Custom selected: keep current numbers in the text fields for editing.
            persistStreamPreferences()
            return
        }
        customWidthText = "\(fixed.width)"
        customHeightText = "\(fixed.height)"
        requestDisplaySize(fixed)
    }

    func applyCustomDimensions() {
        let trimmedW = customWidthText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedH = customHeightText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let w = Int(trimmedW), let h = Int(trimmedH) else {
            customSizeError = "Enter whole even numbers for width and height."
            return
        }
        do {
            let validated = try StreamDisplaySize.validated(width: w, height: h)
            customSizeError = nil
            let prevLoading = loadingPreferences
            loadingPreferences = true
            selectedPreset = validated.matchedPreset
            loadingPreferences = prevLoading
            customWidthText = "\(validated.width)"
            customHeightText = "\(validated.height)"
            requestDisplaySize(validated)
        } catch {
            customSizeError = FailureText.plainReason(for: error)
        }
    }

    func requestDisplaySize(_ size: StreamDisplaySize) {
        customSizeError = nil
        if size == displaySize {
            pendingOnAirResize = nil
            return
        }
        if isOnAir {
            pendingOnAirResize = size
        } else {
            displaySize = size
            let prevLoading = loadingPreferences
            loadingPreferences = true
            selectedPreset = size.matchedPreset
            loadingPreferences = prevLoading
            customWidthText = "\(size.width)"
            customHeightText = "\(size.height)"
            syncOutputToComposite()
            syncCompositorConfiguration()
            record?.refreshMonitors()
            persistStreamPreferences()
        }
    }

    func requestFrameRate(_ rate: StreamFrameRate) {
        if rate == frameRate {
            pendingOnAirFrameRate = nil
            return
        }
        if isOnAir {
            pendingOnAirFrameRate = rate
        } else {
            frameRate = rate
            syncOutputToComposite()
            syncCompositorConfiguration()
            record?.refreshMonitors()
            persistStreamPreferences()
        }
    }

    func confirmPendingDisplayChange() {
        guard isOnAir else {
            cancelPendingDisplayChange()
            return
        }
        let nextSize = pendingOnAirResize ?? displaySize
        let nextRate = pendingOnAirFrameRate ?? frameRate

        displaySize = nextSize
        frameRate = nextRate
        let prevLoading = loadingPreferences
        loadingPreferences = true
        selectedPreset = nextSize.matchedPreset
        loadingPreferences = prevLoading
        customWidthText = "\(nextSize.width)"
        customHeightText = "\(nextSize.height)"
        customSizeError = nil
        pendingOnAirResize = nil
        pendingOnAirFrameRate = nil
        errorMessage = nil

        do {
            pointerGuard.deactivate()
            let outcome = try outputRouter.recreateForSizeChange(
                currentRoute: activeRoute,
                updatedConfiguration: currentFormatConfiguration(),
                provider: displayBackend
            )
            activeRoute = outcome.route
            fallbackNotice = outcome.fallbackNotice
            syncPointerGuard()
            syncOutputToComposite()
            syncCompositorConfiguration()
            persistStreamPreferences()
            record?.refreshScreenTargets()
            record?.refreshMonitors()
        } catch {
            goOffAirUnexpectedly(.outputFailed(FailureText.plainReason(for: error)))
        }
    }

    func cancelPendingDisplayChange() {
        pendingOnAirResize = nil
        pendingOnAirFrameRate = nil
        customSizeError = nil
        let prevLoading = loadingPreferences
        loadingPreferences = true
        selectedPreset = displaySize.matchedPreset
        loadingPreferences = prevLoading
        customWidthText = "\(displaySize.width)"
        customHeightText = "\(displaySize.height)"
    }

    // MARK: - Live Switching & Cues

    func selectLayout(number: Int) {
        guard let option = RecordWorkspace.layoutOptions.first(where: { $0.number == number }) else { return }
        selectLayout(id: option.id)
    }

    func selectLayout(id: String) {
        guard let record else { return }
        if record.layoutID != id || record.hasCustomizedActiveLayout {
            record.selectSimpleLayout(id)
        } else {
            syncCompositorConfiguration()
        }
        if let option = RecordWorkspace.layoutOptions.first(where: { $0.id == id }) {
            lastCueFeedback = "\(option.number). \(option.name)"
            if record.phase == .recording {
                record.recordCueFromStream(.layout(number: option.number), label: lastCueFeedback ?? option.name)
            }
        }
    }

    func cycleFocus() {
        let candidates = focusCycleRoles()
        if let currentIndex = candidates.firstIndex(of: focusedRole), !candidates.isEmpty {
            focusedRole = candidates[(currentIndex + 1) % candidates.count]
        } else {
            focusedRole = candidates.first ?? .focus
        }
        lastCueFeedback = "Focus: \(Self.roleTitle(focusedRole))"
        syncCompositorConfiguration()
        if record?.phase == .recording {
            record?.recordCueFromStream(.focusNext, label: "Next Focus")
        }
    }

    func toggleContentPlayback(index: Int) {
        let targetURL: URL? = index == 0 ? record?.content1 : record?.content2
        guard targetURL != nil else { return }

        if activeContentIndex == index {
            if let targetURL, MediaFormats.isVideo(targetURL) {
                let wasPlaying = isContentPlaying
                isContentPlaying.toggle()
                if !wasPlaying && isContentPlaying && record?.phase == .recording {
                    record?.recordCueFromStream(.contentStart(index: index), label: "Content \(index + 1)")
                }
            } else {
                activeContentIndex = nil
                isContentPlaying = false
            }
        } else {
            activeContentIndex = index
            if let targetURL, MediaFormats.isVideo(targetURL) {
                isContentPlaying = true
            } else {
                isContentPlaying = false
            }
            if record?.phase == .recording {
                record?.recordCueFromStream(.contentStart(index: index), label: "Content \(index + 1)")
            }
        }
        lastCueFeedback = "Content \(index + 1)"
        syncCompositorConfiguration()
    }

    func stopContentPlayback() {
        isContentPlaying = false
        activeContentIndex = nil
        syncCompositorConfiguration()
    }

    func applyCue(_ action: RecordCueAction) {
        switch action {
        case .layout1: selectLayout(number: 1)
        case .layout2: selectLayout(number: 2)
        case .layout3: selectLayout(number: 3)
        case .layout4: selectLayout(number: 4)
        case .layout5: selectLayout(number: 5)
        case .layout6: selectLayout(number: 6)
        case .layout7: selectLayout(number: 7)
        case .layout8: selectLayout(number: 8)
        case .layout9: selectLayout(number: 9)
        case .nextFocus:
            cycleFocus()
        case .startContent1:
            toggleContentPlayback(index: 0)
        case .startContent2:
            toggleContentPlayback(index: 1)
        case .mark:
            lastCueFeedback = "Mark"
            if record?.phase == .recording {
                record?.addMark()
            }
        case .redoFromHere:
            lastCueFeedback = "Redo"
            if record?.phase == .recording {
                record?.recordCueFromStream(.redoFromHere, label: "Redo")
            }
        case .stop:
            switch StopCueOutcome.resolve(
                recording: record?.liveState.recording ?? .idle, isOnAir: isOnAir,
                whileOnAir: LuttySettings.shared.choice(StopCueChoice.self)
            ) {
            case .stopRecording:
                Task { @MainActor [weak record] in
                    await record?.stopOrCancelRecordingForStream()
                }
            case .stopRecordingAndGoOffAir:
                Task { @MainActor [weak record] in
                    await record?.stopOrCancelRecordingForStream()
                }
                goOffAir()
            case .goOffAir:
                goOffAir()
            case .nothing:
                break
            }
        }
    }

    /// Mirrors a global recording cue onto the live Stream composition without double-logging the cue to `coordinator`.
    func applyVisualCueFromRecording(_ action: RecordCueAction) {
        switch action {
        case .layout1: selectLayoutWithoutCue(number: 1)
        case .layout2: selectLayoutWithoutCue(number: 2)
        case .layout3: selectLayoutWithoutCue(number: 3)
        case .layout4: selectLayoutWithoutCue(number: 4)
        case .layout5: selectLayoutWithoutCue(number: 5)
        case .layout6: selectLayoutWithoutCue(number: 6)
        case .layout7: selectLayoutWithoutCue(number: 7)
        case .layout8: selectLayoutWithoutCue(number: 8)
        case .layout9: selectLayoutWithoutCue(number: 9)
        case .nextFocus:
            let candidates = focusCycleRoles()
            if let currentIndex = candidates.firstIndex(of: focusedRole), !candidates.isEmpty {
                focusedRole = candidates[(currentIndex + 1) % candidates.count]
            } else {
                focusedRole = candidates.first ?? .focus
            }
            lastCueFeedback = "Focus: \(Self.roleTitle(focusedRole))"
            syncCompositorConfiguration()
        case .startContent1:
            toggleContentWithoutCue(index: 0)
        case .startContent2:
            toggleContentWithoutCue(index: 1)
        case .mark:
            lastCueFeedback = "Mark"
        case .redoFromHere:
            lastCueFeedback = "Redo"
        case .stop:
            // `applyCue` decides what Stop ends.
            break
        }
    }

    private func selectLayoutWithoutCue(number: Int) {
        guard let option = RecordWorkspace.layoutOptions.first(where: { $0.number == number }),
              let record else { return }
        if record.layoutID != option.id || record.hasCustomizedActiveLayout {
            record.selectSimpleLayout(option.id)
        } else {
            syncCompositorConfiguration()
        }
        lastCueFeedback = "\(option.number). \(option.name)"
    }

    private func toggleContentWithoutCue(index: Int) {
        let targetURL: URL? = index == 0 ? record?.content1 : record?.content2
        guard let targetURL else { return }
        if activeContentIndex == index {
            if MediaFormats.isVideo(targetURL) {
                isContentPlaying.toggle()
            } else {
                activeContentIndex = nil
                isContentPlaying = false
            }
        } else {
            activeContentIndex = index
            isContentPlaying = MediaFormats.isVideo(targetURL)
        }
        lastCueFeedback = "Content \(index + 1)"
        syncCompositorConfiguration()
    }

    // MARK: - Live Frame Tap Management

    /// Attaches live `RecordCameraPreview` and `RecordScreenPreview` taps into `LiveCompositor`
    /// whenever Stream preview or On Air is active.
    func attachPreviewTaps() {
        guard let record else { return }
        guard isOnAir || streamStageVisible else {
            detachPreviewTaps()
            return
        }
        let comp = compositor
        record.cameraPreview.setFrameTap { pixelBuffer in
            comp.ingestCameraPixelBuffer(pixelBuffer)
        }
        record.screenPreview.setFrameTap { pixelBuffer in
            comp.ingestScreenPixelBuffer(pixelBuffer)
        }
        tapsAttached = true
    }

    func detachPreviewTaps() {
        guard tapsAttached else { return }
        tapsAttached = false
        record?.cameraPreview.setFrameTap(nil)
        record?.screenPreview.setFrameTap(nil)
    }

    /// Synchronous capture-thread entry point forwarding live recorded frames into `LiveCompositor`
    /// while "Record while on air" owns camera/screen capture hardware.
    nonisolated func ingestRecordedVideoFrame(kind: RecordStreamKind, box: RecordVideoFrameTapBox) {
        switch kind {
        case .camera:
            compositor.ingestCameraPixelBuffer(box.pixelBuffer)
        case .screen:
            compositor.ingestScreenPixelBuffer(box.pixelBuffer)
        case .microphone:
            break
        }
    }

    // MARK: - Internal Synchronization

    private func syncCompositorLifecycle() {
        let shouldRun = isOnAir || (streamStageVisible && record?.section == .stream)
        if shouldRun {
            syncCompositorConfiguration()
            compositor.start(renderToOutputWindow: isOnAir)
            attachPreviewTaps()
        } else {
            detachPreviewTaps()
            compositor.stop()
        }
    }

    func syncCompositorConfiguration() {
        let layout = record?.activeLayout ?? CompositeLayout.builtIn[0]
        let screenFailed: Bool = if screenFeedNotice != nil {
            true
        } else if case .failed = record?.screenPreview.state {
            true
        } else {
            false
        }
        let cameraFailed = cameraFeedNotice != nil
            || (record?.previewOwnsCameraFeed == true && record?.cameraPreview.failure != nil)
        let hasCamera = record.map {
            $0.cameraID != nil && $0.permission(.camera) == .authorized
                && $0.missingDevices[.camera] == nil && !cameraFailed
        } ?? false
        let hasScreen = record.map {
            let selected = $0.screen == .picker
                ? $0.pickerScreenFilter != nil : $0.screen != .none && $0.permission(.screen) == .authorized
            return selected && !($0.previewOwnsScreenFeed && screenFailed)
        } ?? false
        let primaryContent: URL?
        let secondaryContent: URL?
        if activeContentIndex == 1 {
            primaryContent = record?.content2
            secondaryContent = record?.content1
        } else {
            primaryContent = record?.content1 ?? record?.content2
            secondaryContent = record?.content1 != nil ? record?.content2 : nil
        }

        let tokenContext = TextTokenContext(
            fileName: record?.name ?? StreamFormatConfiguration.defaultDisplayName,
            captureDate: Date(),
            camera: record?.selectedCamera?.name,
            title: record?.name ?? StreamFormatConfiguration.defaultDisplayName
        )

        let effectiveCanvasSize = activeRoute?.outputSize ?? displaySize
        let configuration = LiveCompositor.RenderConfiguration(
            layout: layout,
            canvasSize: effectiveCanvasSize,
            frameRate: frameRate,
            focusRegions: [:],
            focusedRole: focusedRole,
            hasSelectedCamera: hasCamera,
            hasSelectedScreen: hasScreen,
            backgroundURL: record?.background,
            contentURL: primaryContent,
            secondaryContentURL: secondaryContent,
            isContentPlaying: isContentPlaying,
            tokenContext: tokenContext
        )
        compositor.updateConfiguration(configuration)
    }

    private func syncPointerGuard() {
        if isOnAir,
           pointerGuardEnabled,
           case let .virtualDisplay(displayID, _, _, _) = activeRoute {
            pointerGuard.activate(displayID: displayID)
        } else {
            pointerGuard.deactivate()
        }
    }

    private func syncStreamHotKeys() {
        // When Record is actively recording, RecordWorkspace owns global cue hotkeys and forwards cues here.
        guard isOnAir, record?.phase != .recording else {
            streamHotKeys.stop()
            appliedCueProfile = nil
            return
        }
        let profile = LuttySettings.shared.record.globalCues ?? RecordGlobalCueProfile()
        if profile.enabled {
            if !streamHotKeys.isActive || appliedCueProfile != profile {
                streamHotKeys.stop()
                streamHotKeys.start(profile: profile) { [weak self] action in
                    self?.applyCue(action)
                }
                appliedCueProfile = profile
            }
        } else {
            streamHotKeys.stop()
            appliedCueProfile = nil
        }
    }

    private func startElapsedTicker() {
        let startDate = Date()
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isOnAir else { return }
                let nextSeconds = max(0, Int(Date().timeIntervalSince(startDate)))
                if nextSeconds != self.onAirElapsedSeconds {
                    self.onAirElapsedSeconds = nextSeconds
                }
            }
        }
        teardownBag.replace("elapsed", task: task)
    }

    private func syncOutputToComposite() {
        guard let composite = record?.composite else { return }
        syncingCompositeOutput = true
        defer { syncingCompositeOutput = false }
        composite.syncOutputFromStream(
            width: displaySize.width,
            height: displaySize.height,
            frameRate: frameRate == .fps60 ? .rate60 : .rate30
        )
    }

    private func currentFormatConfiguration() -> StreamFormatConfiguration {
        StreamFormatConfiguration(
            size: displaySize,
            frameRate: frameRate,
            outputModePreference: outputModePreference,
            preferredRealDisplayID: preferredRealDisplayID,
            showSafeArea: showSafeArea,
            pointerGuardEnabled: pointerGuardEnabled,
            recordToo: recordToo,
            connectApp: selectedConnectApp
        )
    }

    private func focusCycleRoles() -> [CompositeSlotRole] {
        let slots = (record?.activeLayout ?? CompositeLayout.builtIn[0]).slots.filter { !$0.isHidden }
        let ordered: [CompositeSlotRole] = [.focus, .secondary, .camera]
        let present = ordered.filter { role in
            slots.contains { $0.role == role }
        }
        return present.isEmpty ? [.focus] : present
    }

    private static func roleTitle(_ role: CompositeSlotRole) -> String {
        switch role {
        case .focus: "Screen"
        case .secondary: "Content"
        case .camera: "Camera"
        case .background: "Background"
        case .card: "Title Card"
        }
    }

    // MARK: - Preferences

    private func loadStreamPreferences() {
        let saved = LuttySettings.shared.record

        if let w = saved.streamWidth, let h = saved.streamHeight,
           let validated = try? StreamDisplaySize.validated(width: w, height: h) {
            displaySize = validated
        } else if let presetRaw = saved.streamPreset,
                  let preset = StreamDisplayPreset(rawValue: presetRaw),
                  let fixed = preset.fixedSize {
            displaySize = fixed
        } else if let output = record?.composite.project.output,
                  let valid = try? StreamDisplaySize.validated(width: output.width, height: output.height) {
            displaySize = valid
        } else {
            displaySize = .fullHD
        }

        if let presetRaw = saved.streamPreset, let preset = StreamDisplayPreset(rawValue: presetRaw) {
            selectedPreset = preset == .custom ? .custom : displaySize.matchedPreset
        } else {
            selectedPreset = displaySize.matchedPreset
        }

        customWidthText = "\(displaySize.width)"
        customHeightText = "\(displaySize.height)"

        if let rate = saved.streamFrameRate, let parsed = StreamFrameRate(rawValue: rate) {
            frameRate = parsed
        } else {
            frameRate = .fps30
        }

        if let modeRaw = saved.streamOutputMode, let mode = StreamOutputModePreference(rawValue: modeRaw) {
            outputModePreference = mode
        } else {
            outputModePreference = .automatic
        }

        showSafeArea = saved.streamShowSafeArea ?? false
        pointerGuardEnabled = saved.streamPointerGuard ?? true
        recordToo = saved.streamRecordToo ?? false

        if let appRaw = saved.streamConnectApp, let app = StreamConnectApp(rawValue: appRaw) {
            selectedConnectApp = app
        } else {
            selectedConnectApp = .zoom
        }
    }

    private func persistStreamPreferences() {
        guard !loadingPreferences else { return }
        var prefs = LuttySettings.shared.record
        prefs.streamPreset = selectedPreset.rawValue
        prefs.streamWidth = displaySize.width
        prefs.streamHeight = displaySize.height
        prefs.streamFrameRate = frameRate.rawValue
        prefs.streamOutputMode = outputModePreference.rawValue
        prefs.streamShowSafeArea = showSafeArea
        prefs.streamPointerGuard = pointerGuardEnabled
        prefs.streamRecordToo = recordToo
        prefs.streamConnectApp = selectedConnectApp.rawValue
        LuttySettings.shared.record = prefs
    }
}
