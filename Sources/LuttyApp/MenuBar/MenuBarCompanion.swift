import AppKit
import Combine
import CoreGraphics
import Foundation
import LuttyCore
import LuttyComposite
import LuttyProject
import LuttyRecord
import SwiftUI
import UniformTypeIdentifiers

/// Extensible live-session menu hook for future live-educator controls (Plans 119, 122, 124).
/// Items whose feature has not landed are simply absent until registered here.
struct MenuBarLiveSessionHook {
    let id: String
    let buildMenuItem: @MainActor () -> NSMenuItem?
}

/// Persistent macOS Menu Bar Companion (Plan 118 / Plan 131): single `NSStatusItem` with the authentic
/// calligraphic `"L"` icon, presenting a Lutty-themed `NSPopover` (`sharingType = .none`) with a
/// drop-in media zone, collapsible 16:9 live mini-preview + Quick Export & Share, Live
/// Controls & schematic layout templates, and compact Activity & Projects footer.
///
/// Strictly guarded by `SystemFeedbackEnvironment.isInteractiveApp` so headless tests, CLI, and
/// UI capture sessions never touch `NSStatusBar.system`. Never force-instantiates lazy `Workspace.record`.
@MainActor
final class MenuBarCompanion: NSObject, ObservableObject, NSMenuDelegate, NSPopoverDelegate {
    static let shared = MenuBarCompanion()

    private final class MenuActionTarget: NSObject {
        let handler: @MainActor () -> Void

        init(handler: @escaping @MainActor () -> Void) {
            self.handler = handler
            super.init()
        }

        @MainActor
        @objc func invoke(_ sender: Any?) {
            handler()
        }
    }

    private struct FrontmostWindowInfo {
        let windowID: CGWindowID
        let title: String?
        let ownerName: String?
        let ownerProcessID: pid_t?
        let frame: CGRect

        var displayLabel: String {
            let owner = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let windowTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !owner.isEmpty && !windowTitle.isEmpty {
                return "\(owner) — \(windowTitle)"
            }
            if !owner.isEmpty { return owner }
            if !windowTitle.isEmpty { return windowTitle }
            return "Window \(windowID)"
        }
    }

    // MARK: - Published Reactive State for MenuBarPopoverView (Lazy-Safe)

    @Published private(set) var refreshRevision: Int = 0
    @Published private(set) var isPopoverOpen: Bool = false
    @Published private(set) var isExportingForShare: Bool = false
    @Published private(set) var shareStatusMessage: String? = nil
    @Published private(set) var lastCueNotice: String? = nil
    @Published private(set) var screenPermissionStatus: RecordCaptureAuthorizationStatus = .authorized
    @Published private(set) var frontmostWindowSummary: String? = nil
    /// The popover opened to go on air, so its Go On Air key takes the keyboard.
    @Published private(set) var focusesGoOnAir = false

    private weak var workspace: Workspace?
    private weak var observedRecord: RecordWorkspace?
    private var showMainWindowHandler: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var dropTargetView: MenuBarDropTargetView?
    private var popover: NSPopover?
    private var menuActionTargets: [MenuActionTarget] = []
    private var liveSessionHooks: [MenuBarLiveSessionHook] = []
    private var isOpeningContextMenu = false
    private var capturedFrontmostWindowID: CGWindowID? = nil

    private var appCancellables: Set<AnyCancellable> = []
    private var recordCancellables: Set<AnyCancellable> = []
    private var quickShareCancellables: Set<AnyCancellable> = []
    private weak var pendingQuickShareAnchor: NSView?
    private var quickShareWatch: QuickShareWatch?
    private var quickShareTimeoutTask: Task<Void, Never>?
    private var shareStatusClearTask: Task<Void, Never>?
    private var cueNoticeClearTask: Task<Void, Never>?
    private var batchJobIDs: Set<UUID> = []
    /// A capture was started here and hasn't begun recording, so a failure is said here too.
    private var startedFromMenuBar = false

    private let permissionAuthorizer = SystemRecordCapturePermissionAuthorizer()

    private override init() {
        super.init()
    }

    // MARK: - Read-Only Lazy-Safe State Accessors

    var loadedRecord: RecordWorkspace? {
        activeRecord
    }

    var statusButtonAnchor: NSView? {
        statusItem?.button
    }

    /// What is live now. Reading it never creates the Record workspace.
    var liveState: LiveState {
        activeRecord?.liveState ?? LiveState()
    }

    var isRecording: Bool {
        activeRecord?.isRecording == true
    }

    var isOnAir: Bool {
        activeRecord?.stream.isOnAir == true
    }

    var isPointerGuardEnabled: Bool {
        activeRecord?.stream.pointerGuardEnabled ?? (LuttySettings.shared.record.streamPointerGuard ?? true)
    }

    var isRecordTooEnabled: Bool {
        activeRecord?.stream.recordToo ?? (LuttySettings.shared.record.streamRecordToo ?? false)
    }

    var activeLayoutID: String {
        if let record = activeRecord {
            return record.layoutID
        }
        if let savedID = LuttySettings.shared.record.layoutID,
           CompositeLayout.builtIn.contains(where: { $0.id == savedID }) {
            return savedID
        }
        return "presenter"
    }

    /// Most recent finished export URLs still present on disk (for direct Share).
    var lastExportOutputs: [URL] {
        guard let workspace else { return [] }
        let direct = ShareButton.shareableOutputs(finished: true, outputs: workspace.lastCompletedExportOutputs)
        if !direct.isEmpty {
            return direct
        }
        if let recentJob = workspace.jobs.entries.first(where: { job in
            job.state == .completed
                && job.outputURL != nil
                && (job.kind == .export || job.kind == .unify || job.kind == .composite)
        }), let primary = recentJob.outputURL {
            let all = [primary] + (recentJob.attachment?.secondaryURLs ?? [])
            return ShareButton.shareableOutputs(finished: true, outputs: all)
        }
        return []
    }

    /// Instantiates and attaches `RecordWorkspace` on demand when the user triggers a live Record/Stream control.
    @discardableResult
    func ensureRecordWorkspace() -> RecordWorkspace? {
        guard let workspace else { return nil }
        let record = workspace.record
        attach(record: record)
        return record
    }

    // MARK: - Attachment & Lifecycle

    /// Attaches the companion to the main `Workspace` once at app startup.
    /// Does not touch `NSStatusBar.system` outside interactive app sessions and never triggers lazy `workspace.record`.
    func attach(workspace: Workspace, showMainWindow: (() -> Void)? = nil) {
        self.workspace = workspace
        if let showMainWindow {
            self.showMainWindowHandler = showMainWindow
        }
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }

        appCancellables.removeAll()

        // Published values are sent before they change, so read them on the next pass.
        LuttySettings.shared.$menuBarEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncStatusItemVisibility()
                self?.refreshStatusItem()
            }
            .store(in: &appCancellables)

        LuttySettings.shared.$appearance
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncPopoverAppearance()
                self?.bumpPopoverRevisionIfOpen()
            }
            .store(in: &appCancellables)

        LuttySettings.shared.$record
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.bumpPopoverRevisionIfOpen()
            }
            .store(in: &appCancellables)

        workspace.jobs.$entries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] entries in
                self?.syncJobBatchTracking(entries: entries)
                self?.refreshStatusItem()
            }
            .store(in: &appCancellables)

        workspace.$selection
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.bumpPopoverRevisionIfOpen()
            }
            .store(in: &appCancellables)

        workspace.$playing
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.bumpPopoverRevisionIfOpen()
            }
            .store(in: &appCancellables)

        workspace.$lastCompletedExportOutputs
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.bumpPopoverRevisionIfOpen()
            }
            .store(in: &appCancellables)

        workspace.jobs.longJobNotifier.onOpenLiveNotice = {
            MenuBarCompanion.shared.openPopover()
        }
        InterruptedTakes.shared.scanAtLaunch()

        if let existingRecord = workspace.loadedRecord {
            attach(record: existingRecord)
        }

        syncStatusItemVisibility()
        refreshStatusItem()
    }

    /// Attaches observers once `RecordWorkspace` has been lazily instantiated.
    func attach(record: RecordWorkspace) {
        if observedRecord !== record {
            observedRecord = record
            recordCancellables.removeAll()

            record.onQuickCaptureFinished = { [weak self] afterAction in
                self?.handleQuickCaptureFinished(afterAction: afterAction)
            }

            if SystemFeedbackEnvironment.isInteractiveApp {
                // Published values are sent before they change, so read them on the next pass.
                record.$phase
                    .removeDuplicates()
                    .scan((RecordPhase.idle, RecordPhase.idle)) { ($0.1, $1) }
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] before, now in
                        // The start was cancelled, here or in Lutty, so a later failure isn't this one's.
                        if now == .idle, before.kind == .countdown { self?.startedFromMenuBar = false }
                        self?.refreshFromRecord()
                    }
                    .store(in: &recordCancellables)

                record.stream.$onAirElapsedSeconds
                    .removeDuplicates()
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in
                        guard let self, self.isOnAir else { return }
                        self.refreshStatusItem()
                    }
                    .store(in: &recordCancellables)

                // Faults, mute, failures, layout and Stream options. Levels and elapsed time are published elsewhere.
                record.objectWillChange
                    .merge(with: record.stream.objectWillChange)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in
                        self?.bumpPopoverRevisionIfOpen()
                    }
                    .store(in: &recordCancellables)
            }
        }
        refreshFromRecord()
    }

    /// Registers a live-session toggle hook (Plans 119 / 122 / 124).
    func registerLiveSessionHook(_ hook: MenuBarLiveSessionHook) {
        liveSessionHooks.removeAll { $0.id == hook.id }
        liveSessionHooks.append(hook)
    }

    /// Unregisters a previously registered live-session hook.
    func unregisterLiveSessionHook(id: String) {
        liveSessionHooks.removeAll { $0.id == id }
    }

    /// Removes the `NSStatusItem`, closes any popover, and tears down subscriptions cleanly on `applicationWillTerminate`.
    func teardown() {
        closePopover()
        cancelQuickExportObservation()
        shareStatusClearTask?.cancel()
        cueNoticeClearTask?.cancel()
        appCancellables.removeAll()
        recordCancellables.removeAll()
        menuActionTargets.removeAll()
        removeStatusItem()
        workspace = nil
        observedRecord = nil
        showMainWindowHandler = nil
    }

    /// Synchronises visibility and icon/label state after any Record or Stream state change.
    func refreshFromRecord() {
        if isRecording { startedFromMenuBar = false }
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }
        syncStatusItemVisibility()
        refreshStatusItem()
        bumpPopoverRevisionIfOpen()
    }

    private func bumpPopoverRevisionIfOpen() {
        guard isPopoverOpen else { return }
        refreshRevision &+= 1
    }

    private var shouldShowStatusItem: Bool {
        // Anything live, and anything that went wrong with it, shows even when the menu bar item is turned off.
        LuttySettings.shared.menuBarEnabled || liveState.menuBarStatus != nil
    }

    private var activeRecord: RecordWorkspace? {
        workspace?.loadedRecord ?? observedRecord ?? RecordWorkspace.loaded
    }

    private func syncStatusItemVisibility() {
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }
        if shouldShowStatusItem {
            installStatusItemIfNeeded()
        } else {
            closePopover()
            removeStatusItem()
        }
    }

    private func installStatusItemIfNeeded() {
        guard SystemFeedbackEnvironment.isInteractiveApp, statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.window?.sharingType = .none
            button.target = self
            button.action = #selector(statusButtonActivated(_:))

            let overlay = MenuBarDropTargetView(button: button)
            overlay.onTogglePopover = { [weak self] in
                self?.togglePopover()
            }
            overlay.onContextMenu = { [weak self] in
                self?.openContextMenu()
            }
            overlay.onOptionClick = { [weak self] in
                self?.handleOptionClick()
            }
            overlay.onDropURLs = { [weak self] urls in
                self?.handleDroppedURLs(urls)
            }
            button.addSubview(overlay)
            dropTargetView = overlay
        }
        statusItem = item
    }

    private func removeStatusItem() {
        dropTargetView?.removeFromSuperview()
        dropTargetView = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func statusButtonActivated(_ sender: Any?) {
        togglePopover()
    }

    private func syncJobBatchTracking(entries: [BackgroundJob]) {
        let activeIDs = entries.compactMap { $0.state.isActive ? $0.id : nil }
        let pausedIDs = Set(entries.compactMap { $0.state.isPaused ? $0.id : nil })
        if activeIDs.isEmpty {
            batchJobIDs.removeAll()
        } else {
            batchJobIDs.formUnion(activeIDs)
            batchJobIDs.subtract(pausedIDs)
        }
    }

    // MARK: - Dynamic Status Item Rendering (Authentic Calligraphic "L")

    func refreshStatusItem() {
        guard SystemFeedbackEnvironment.isInteractiveApp,
              let button = statusItem?.button else { return }

        // Always exclude the status bar item from screen captures and Stream output.
        button.window?.sharingType = .none

        if isPopoverOpen {
            refreshRevision &+= 1
        }

        if let status = liveState.menuBarStatus {
            button.title = status.title
            button.image = MenuBarLogoIcon.statusBarImage(
                badge: status.badge.map(MenuBarLogoIcon.Badge.init),
                accessibilityDescription: status.spoken
            )
            button.setAccessibilityLabel(status.spoken)
            return
        }

        if let workspace {
            let snapshot = DockProgressReporter.computeSnapshot(
                entries: workspace.jobs.entries,
                batchJobIDs: batchJobIDs,
                hasUnacknowledgedFailure: workspace.jobs.dockProgress.hasUnacknowledgedFailure
            )
            if snapshot.activeCount > 0 {
                if let fraction = snapshot.fraction {
                    let pct = Int((min(1.0, max(0.0, fraction)) * 100.0).rounded())
                    button.title = " \(pct)%"
                    button.setAccessibilityLabel("Lutty working, \(pct) percent")
                } else {
                    button.title = " \(snapshot.activeCount)"
                    button.setAccessibilityLabel(
                        "Lutty working, \(snapshot.activeCount) active job\(snapshot.activeCount == 1 ? "" : "s")"
                    )
                }
                button.image = MenuBarLogoIcon.statusBarImage(
                    badge: nil,
                    accessibilityDescription: "Lutty Working"
                )
                return
            }
        }

        // Idle state: crisp template calligraphic "L" adapting automatically to Light and Dark menu bars.
        button.title = ""
        button.image = MenuBarLogoIcon.statusBarImage(
            badge: nil,
            accessibilityDescription: "Lutty"
        )
        button.setAccessibilityLabel("Lutty Menu Bar Companion")
    }

    // MARK: - Lutty-Styled NSPopover Shell

    func togglePopover() {
        if let popover, popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    /// Returns `false` when there is no menu bar item to open it from.
    @discardableResult
    func openPopover() -> Bool {
        guard SystemFeedbackEnvironment.isInteractiveApp,
              let workspace,
              let button = statusItem?.button else { return false }
        if let popover, popover.isShown { return true }

        // Capture the external frontmost window before showing our popover so "Window" capture targets it.
        let frontmost = Self.frontmostExternalWindow()
        capturedFrontmostWindowID = frontmost?.windowID
        frontmostWindowSummary = frontmost?.displayLabel
        refreshPermissionSnapshot()

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.appearance = NSAppearance(named: .darkAqua)

        let hosting = NSHostingController(
            rootView: MenuBarPopoverView(companion: self, workspace: workspace)
        )
        hosting.sizingOptions = [.preferredContentSize]
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = LuttyTheme.popoverNSBackgroundColor.cgColor

        pop.contentViewController = hosting
        popover = pop

        button.window?.sharingType = .none
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

        // Immediately exclude the popover window from screen recordings and Stream output.
        if let popWindow = pop.contentViewController?.view.window {
            popWindow.sharingType = .none
            popWindow.isOpaque = false
            popWindow.appearance = NSAppearance(named: .darkAqua)
            popWindow.backgroundColor = LuttyTheme.popoverNSBackgroundColor
        }

        isPopoverOpen = true
        refreshRevision &+= 1
        return true
    }

    func closePopover() {
        if let popover {
            popover.performClose(nil)
            self.popover = nil
        }
        isPopoverOpen = false
        focusesGoOnAir = false
    }

    // MARK: - Saying what went wrong

    /// Nothing is being recorded. Someone who started it here, or who is in another app, has to find out now.
    func captureDidFailToStart(_ failure: CaptureStartFailure) {
        let wasStartedHere = startedFromMenuBar
        startedFromMenuBar = false
        refreshFromRecord()
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }
        if wasStartedHere || !NSApp.isActive { NSSound.beep() }
        reportLiveProblem(title: CaptureStartFailure.title, message: failure.notificationMessage,
                          inPopover: wasStartedHere)
    }

    /// The recording is running, but not with the sources that were chosen.
    func captureStartedWithOtherSources(_ message: String) {
        refreshFromRecord()
        reportLiveProblem(title: ChangedSourcesText.title, message: message)
    }

    func streamDidNotGoOnAir(_ message: String) {
        refreshFromRecord()
        reportLiveProblem(title: StreamWorkspace.notOnAirTitle, message: message)
    }

    func streamWentOffAirUnexpectedly(_ reason: UnexpectedOffAir) {
        refreshFromRecord()
        reportLiveProblem(title: UnexpectedOffAir.title, message: reason.message)
    }

    func streamScreenFeedStopped(_ notice: ScreenFeedNotice) {
        refreshFromRecord()
        reportLiveProblem(title: ScreenFeedNotice.title, message: notice.message)
    }

    func streamCameraFeedStopped(_ notice: CameraFeedNotice) {
        refreshFromRecord()
        reportLiveProblem(title: CameraFeedNotice.title, message: notice.message)
    }

    /// An open popover and the Record tab already show the problem. Otherwise it goes where the person is: the popover
    /// while they are in Lutty, a notification while they aren't. When notifications are off, the popover opens instead.
    private func reportLiveProblem(title: String, message: String, inPopover: Bool = false) {
        guard SystemFeedbackEnvironment.isInteractiveApp, !isPopoverOpen, let workspace else { return }
        let isActive = NSApp.isActive
        if !inPopover, isActive, workspace.hasActiveProject, workspace.page == .record { return }
        if inPopover || isActive, openPopover() { return }
        let notifier = workspace.jobs.longJobNotifier
        Task { @MainActor [weak self] in
            if await notifier.postLiveNotice(title: title, body: message) { return }
            self?.openPopover()
        }
    }

    private func syncPopoverAppearance() {
        guard let pop = popover else { return }
        let bg = LuttyTheme.popoverNSBackgroundColor
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.contentViewController?.view.layer?.backgroundColor = bg.cgColor
        if let popWindow = pop.contentViewController?.view.window {
            popWindow.appearance = NSAppearance(named: .darkAqua)
            popWindow.backgroundColor = bg
        }
    }

    func popoverDidClose(_ notification: Notification) {
        isPopoverOpen = false
        focusesGoOnAir = false
        popover = nil
        statusItem?.button?.highlight(false)
    }

    // MARK: - Minimal Right-Click Utility Context Menu

    private func openContextMenu() {
        guard !isOpeningContextMenu,
              SystemFeedbackEnvironment.isInteractiveApp,
              let statusItem,
              let button = statusItem.button else { return }
        closePopover()
        isOpeningContextMenu = true
        defer { isOpeningContextMenu = false }
        button.window?.sharingType = .none

        menuActionTargets.removeAll()
        let menu = NSMenu(title: "Lutty")
        menu.autoenablesItems = false
        menu.delegate = self

        menu.addItem(makeActionItem(
            title: "Open Lutty",
            systemImage: "macwindow",
            action: { [weak self] in
                self?.openLuttyWindow()
            }
        ))
        menu.addItem(makeActionItem(
            title: "Menu Bar Settings…",
            systemImage: "gearshape",
            action: { [weak self] in
                self?.openMenuBarSettings()
            }
        ))

        let hookItems = liveSessionHooks.compactMap { $0.buildMenuItem() }
        if !hookItems.isEmpty {
            menu.addItem(.separator())
            for item in hookItems {
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        menu.addItem(makeActionItem(
            title: "Quit Lutty",
            systemImage: "power",
            action: {
                NSApp.terminate(nil)
            }
        ))

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem?.button?.highlight(false)
    }

    private func makeActionItem(
        title: String,
        systemImage: String? = nil,
        enabled: Bool = true,
        action: (@MainActor () -> Void)? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let systemImage, let img = NSImage(systemSymbolName: systemImage, accessibilityDescription: title) {
            img.isTemplate = true
            item.image = img
        }
        if enabled, let action {
            let target = MenuActionTarget(handler: action)
            menuActionTargets.append(target)
            item.target = target
            item.action = #selector(MenuActionTarget.invoke(_:))
            item.isEnabled = true
        } else {
            item.isEnabled = false
        }
        return item
    }

    // MARK: - Live Controls (Keep Popover Open for Live Switching)

    /// Stops or cancels what is under way, or starts with the last setup. Does nothing while a take is starting or
    /// being saved.
    func toggleRecordPrimary() {
        guard workspace != nil else { return }
        switch liveState.recording {
        case .recording:
            guard let record = activeRecord else { return }
            Task { @MainActor in
                await record.stopRecording()
            }
        case .countdown:
            startedFromMenuBar = false
            activeRecord?.cancelCountdown()
        case .starting, .saving:
            break
        case .idle:
            if isOnAir, let record = activeRecord {
                // Records what is on air. Quick Capture could change the sources people are watching.
                if record.phase == .review { record.recordAnotherTake() }
                startedFromMenuBar = true
                record.startRecordingForStream()
            } else {
                closePopover()
                triggerQuickCapture(mode: .last, frontmostWindowID: nil)
            }
        }
    }

    func triggerCaptureMode(_ mode: QuickCaptureMode) {
        let windowID = mode == .frontmostWindow
            ? (capturedFrontmostWindowID ?? Self.frontmostExternalWindowID())
            : nil
        closePopover()
        triggerQuickCapture(mode: mode, frontmostWindowID: windowID)
    }

    func toggleOnAir() {
        guard let rec = ensureRecordWorkspace() else { return }
        rec.stream.toggleOnAir()
        focusesGoOnAir = false
        refreshRevision &+= 1
    }

    func toggleMicMute() {
        guard let rec = ensureRecordWorkspace() else { return }
        rec.toggleMicrophoneMute()
        refreshRevision &+= 1
    }

    func triggerMark() {
        guard let rec = activeRecord, rec.isRecording else { return }
        rec.addMark()
        showCueNotice("Marked")
    }

    func triggerRedoHere() {
        guard let rec = activeRecord, rec.isRecording else { return }
        rec.handleGlobalCue(.redoFromHere)
        showCueNotice("Redo Here")
    }

    func triggerCycleFocus() {
        guard let rec = ensureRecordWorkspace() else { return }
        rec.stream.cycleFocus()
        showCueNotice(rec.stream.lastCueFeedback ?? "Focus changed")
        refreshRevision &+= 1
    }

    func togglePointerGuard() {
        guard let rec = ensureRecordWorkspace() else { return }
        rec.stream.pointerGuardEnabled.toggle()
        showCueNotice(rec.stream.pointerGuardEnabled ? "Pointer Guard On" : "Pointer Guard Off")
        refreshRevision &+= 1
    }

    func toggleRecordToo() {
        guard let rec = ensureRecordWorkspace() else { return }
        guard RecordWhileOnAirRule.disabledReason(isOnAir: rec.stream.isOnAir) == nil else { return }
        rec.stream.recordToo.toggle()
        showCueNotice(rec.stream.recordToo ? "Will record while on air" : "Won’t record while on air")
        refreshRevision &+= 1
    }

    func selectLiveLayout(id: String) {
        guard let rec = ensureRecordWorkspace() else { return }
        rec.stream.selectLayout(id: id)
        if !rec.composite.project.sources.isEmpty {
            rec.composite.switchLayout(id: id)
        }
        let name = CompositeLayout.builtIn(id: id)?.name ?? id
        showCueNotice(name)
        refreshRevision &+= 1
    }

    private func showCueNotice(_ message: String) {
        cueNoticeClearTask?.cancel()
        lastCueNotice = message
        cueNoticeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, let self, self.lastCueNotice == message else { return }
            self.lastCueNotice = nil
        }
    }

    // MARK: - Permissions (Lazy-Safe)

    func refreshPermissionSnapshot() {
        if let rec = activeRecord {
            rec.refreshPermissions()
            screenPermissionStatus = rec.permission(.screen)
        } else {
            screenPermissionStatus = permissionAuthorizer.authorizationStatus(for: .screen)
        }
    }

    func requestScreenRecordingPermission() {
        if let rec = activeRecord {
            rec.requestPermission(.screen)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.refreshPermissionSnapshot()
            }
            return
        }
        switch screenPermissionStatus {
        case .notDetermined:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.permissionAuthorizer.requestAccess(for: .screen)
                self.refreshPermissionSnapshot()
                if !granted {
                    Self.openScreenRecordingPrivacySettings()
                }
            }
        case .denied, .restricted, .authorized:
            Self.openScreenRecordingPrivacySettings()
        }
    }

    private static func openScreenRecordingPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Quick Export & Share

    func quickExportAndShare(from anchorView: NSView?) {
        guard let workspace else { return }
        guard !isExportingForShare else { return }
        guard workspace.selection != nil || workspace.hasActiveProject else { return }

        if workspace.activeProject?.kind == .stream {
            let existing = lastExportOutputs
            if !existing.isEmpty {
                ShareButton.present(urls: existing, relativeTo: resolvedShareAnchor(anchorView))
            } else {
                showShareStatus("No export for Live Stream")
            }
            return
        }

        if let blocked = workspace.exportHeaderBlockedReason {
            showShareStatus(blocked.message)
            return
        }
        if workspace.activeProject?.kind == .composite,
           let privacyBlocker = workspace.loadedRecord?.composite.exportPrivacyBlocker {
            showShareStatus(privacyBlocker.message)
            return
        }

        cancelQuickExportObservation()
        isExportingForShare = true
        shareStatusMessage = "Exporting…"
        pendingQuickShareAnchor = anchorView
        quickShareWatch = QuickShareWatch(earlier: Set(workspace.jobs.entries.map(\.id)))

        workspace.jobs.$entries
            .dropFirst()
            .sink { [weak self] entries in
                self?.followQuickShare(entries)
            }
            .store(in: &quickShareCancellables)

        workspace.quickExport()
        quickShareWatch?.settle(on: Self.quickShareJobs(workspace.jobs.entries))
        // It can have finished already.
        guard isExportingForShare else { return }

        quickShareTimeoutTask = Task { @MainActor [weak self, weak workspace] in
            // Quick Export can decline, or the person can cancel its save panel, without starting anything. The panel
            // is closed by now, so time spent in it doesn't count.
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self, self.isExportingForShare, let workspace else { return }
            if self.quickShareWatch?.answer(for: Self.quickShareJobs(workspace.jobs.entries)) == .notStarted {
                self.endQuickShare(saying: "Nothing was exported")
                return
            }

            // Overall safety timeout for very long exports so the spinner never locks permanently.
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, self.isExportingForShare else { return }
            self.endQuickShare(saying: "Still exporting in Activity")
        }
    }

    /// Opens the share menu once everything this press exported is finished.
    private func followQuickShare(_ entries: [BackgroundJob]) {
        guard isExportingForShare, let watch = quickShareWatch else { return }
        switch watch.answer(for: Self.quickShareJobs(entries)) {
        case .notStarted, .running:
            break
        case .unfinished:
            endQuickShare(saying: "Export did not finish")
        case .share(let outputs):
            let shareable = ShareButton.shareableOutputs(finished: true, outputs: outputs)
            guard !shareable.isEmpty else {
                endQuickShare(saying: "Export did not finish")
                return
            }
            let anchor = resolvedShareAnchor(pendingQuickShareAnchor)
            endQuickShare(saying: nil)
            ShareButton.present(urls: shareable, relativeTo: anchor)
        }
    }

    private func endQuickShare(saying message: String?) {
        cancelQuickExportObservation()
        isExportingForShare = false
        if let message {
            showShareStatus(message)
        } else {
            shareStatusMessage = nil
        }
    }

    private static func quickShareJobs(_ entries: [BackgroundJob]) -> [QuickShareWatch.Job] {
        entries.compactMap { job in
            guard job.kind == .export || job.kind == .unify || job.kind == .composite else { return nil }
            let others = job.attachment?.secondaryURLs ?? []
            // A split carousel's own address is its folder; its slides are what people share.
            let first = job.outputURL.flatMap { url in
                others.contains { $0.deletingLastPathComponent().standardizedFileURL.path == url.standardizedFileURL.path }
                    ? nil : url
            }
            return .init(id: job.id,
                         state: job.state.isInFlight ? .running : job.state == .completed ? .finished : .stopped,
                         outputs: (first.map { [$0] } ?? []) + others)
        }
    }

    private func resolvedShareAnchor(_ preferred: NSView?) -> NSView? {
        if let preferred, preferred.window != nil {
            return preferred
        }
        return statusItem?.button
    }

    private func cancelQuickExportObservation() {
        quickShareCancellables.removeAll()
        quickShareTimeoutTask?.cancel()
        quickShareTimeoutTask = nil
        pendingQuickShareAnchor = nil
        quickShareWatch = nil
    }

    private func showShareStatus(_ message: String) {
        shareStatusClearTask?.cancel()
        shareStatusMessage = message
        shareStatusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.shareStatusMessage == message else { return }
            self.shareStatusMessage = nil
        }
    }

    // MARK: - Window, Settings & Project Navigation

    func openLuttyAndClosePopover() {
        closePopover()
        openLuttyWindow()
    }

    func openMenuBarSettingsAndClosePopover() {
        closePopover()
        openMenuBarSettings()
    }

    func openProjectAndClosePopover(at url: URL) {
        guard let workspace else { return }
        closePopover()
        Task { @MainActor [weak self, weak workspace] in
            guard let workspace else { return }
            await workspace.openProject(at: url)
            self?.openLuttyWindow()
        }
    }

    func createProjectAndClosePopover(kind: ProjectKind) {
        guard let workspace else { return }
        closePopover()
        Task { @MainActor [weak self, weak workspace] in
            guard let workspace else { return }
            await workspace.createProject(kind: kind)
            self?.openLuttyWindow()
        }
    }

    func openLastSessionInCompositeAndClosePopover() {
        closePopover()
        openLastSessionInComposite()
    }

    func openLastSessionInReviewAndClosePopover() {
        closePopover()
        openLastSessionInReview()
    }

    func browseAndImportMedia() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let types = MediaFormats.stillExtensions.union(MediaFormats.videoExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty {
            panel.allowedContentTypes = types
        }
        NSApp.activate()
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        handleDroppedURLs(panel.urls)
    }

    // MARK: - Capture & Session Handlers

    private func triggerQuickCapture(mode: QuickCaptureMode, frontmostWindowID: CGWindowID?) {
        guard let workspace else { return }
        let record = workspace.record
        attach(record: record)
        startedFromMenuBar = true
        Task { @MainActor in
            await record.startQuickCapture(mode: mode, frontmostWindowID: frontmostWindowID)
        }
    }

    private func handleQuickCaptureFinished(afterAction: MenuBarAfterCaptureAction) {
        guard let workspace else { return }
        switch afterAction {
        case .stayHidden:
            // Finalised cleanly in the background without stealing focus from the user's frontmost app.
            break
        case .review:
            Task { @MainActor [weak self, weak workspace] in
                guard let self, let workspace else { return }
                if !workspace.hasActiveProject {
                    await workspace.createProject(kind: .composite)
                }
                workspace.record.section = .capture
                workspace.page = .record
                self.openLuttyWindow()
            }
        case .composite:
            // Making a project clears the review, so the take is found first and opened last.
            let take = workspace.record.review?.takeDirectory
            Task { @MainActor [weak self, weak workspace] in
                guard let self, let workspace else { return }
                guard await self.openCompositeProject(in: workspace) else { return }
                if let take { workspace.record.openInComposite(take) }
                workspace.openCompositeTab()
                self.openLuttyWindow()
            }
        }
    }

    /// Only a Talk & Composite project can show a take. Another open project asks to be saved first, as New does.
    private func openCompositeProject(in workspace: Workspace) async -> Bool {
        if workspace.activeProject?.kind != .composite {
            openLuttyWindow()
            await workspace.createProject(kind: .composite)
        }
        return workspace.activeProject?.kind == .composite
    }

    private func openLastSessionInComposite() {
        guard let workspace else { return }
        Task { @MainActor [weak self, weak workspace] in
            guard let self, let workspace else { return }
            guard await self.openCompositeProject(in: workspace) else { return }
            workspace.record.openLastSessionInComposite()
            workspace.openCompositeTab()
            self.openLuttyWindow()
        }
    }

    private func openLastSessionInReview() {
        guard let workspace else { return }
        Task { @MainActor [weak self, weak workspace] in
            guard let self, let workspace else { return }
            guard await self.openCompositeProject(in: workspace) else { return }
            workspace.record.openLastSessionInReview()
            workspace.page = .record
            self.openLuttyWindow()
        }
    }

    /// Brings Capture on screen, or Stream when the open project has that instead, and then does `action`.
    func showRecordInLutty(preferringStream: Bool = false, then action: @escaping @MainActor () -> Void) {
        guard let workspace else { return }
        closePopover()
        Task { @MainActor [weak self, weak workspace] in
            guard let self, let workspace else { return }
            if !workspace.hasActiveProject {
                await workspace.createProject(kind: preferringStream ? .stream : .composite)
            }
            let policy = workspace.activeTabPolicy
            if policy.isVisible(.recordCapture) {
                workspace.record.section = .capture
            } else if policy.isVisible(.recordStream) {
                workspace.record.section = .stream
            } else {
                self.openLuttyWindow()
                workspace.status = "This project has no Record tab. Open or start a Talk & Composite project first."
                return
            }
            if workspace.page != .record { workspace.page = .record }
            workspace.showLayoutRegion(.inspector)
            self.openLuttyWindow()
            action()
        }
    }

    func openLuttyWindow() {
        if let showMainWindowHandler {
            showMainWindowHandler()
        } else {
            NSApp.activate()
            if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
                if mainWindow.isMiniaturized {
                    mainWindow.deminiaturize(nil)
                }
                mainWindow.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func openMenuBarSettings() {
        openLuttyWindow()
        workspace?.beginSettingJump("record.menuBar.enabled")
    }

    // MARK: - Option-Click Handler

    func handleOptionClick() {
        let action = MenuBarOptionClickAction(rawValue: LuttySettings.shared.menuBarOptionClickAction) ?? .recordLast
        switch action {
        case .recordLast:
            toggleRecordPrimary()
        case .toggleOnAir:
            switch OptionClickOnAirOutcome.resolve(isOnAir: isOnAir) {
            case .goOffAir:
                activeRecord?.stream.goOffAir()
            case .showGoOnAir:
                focusesGoOnAir = true
                if openPopover() { popover?.contentViewController?.view.window?.makeKey() }
            }
        case .openLutty:
            openLuttyWindow()
        }
    }

    // MARK: - Drag-and-Drop Media Ingestion

    /// Imports dropped media into the active project, or creates a new Photo & Video (`.mediaEdit`) project
    /// first if no project is active, then applies the configured `MenuBarDropAction`.
    func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty, let workspace else { return }
        let standardized = urls.map(\.standardizedFileURL)
        let dropAction = MenuBarDropAction(rawValue: LuttySettings.shared.menuBarDropAction) ?? .open

        if standardized.contains(where: { $0.pathExtension.caseInsensitiveCompare("luttyproj") == .orderedSame }) {
            closePopover()
            _ = workspace.dropFiles(standardized)
            openLuttyWindow()
            return
        }

        let bringForward = (dropAction == .open || dropAction == .enhance)
        let shouldEnhance = (dropAction == .enhance || dropAction == .enhanceExport)
        let shouldQuickExport = (dropAction == .enhanceExport || dropAction == .quickExport)

        if bringForward {
            closePopover()
        }

        if workspace.hasActiveProject {
            _ = workspace.dropFiles(standardized)
            if bringForward {
                openLuttyWindow()
            }
            if shouldEnhance || shouldQuickExport {
                finishDroppedMediaProcessing(
                    standardized: standardized,
                    workspace: workspace,
                    enhance: shouldEnhance,
                    quickExport: shouldQuickExport
                )
            }
        } else {
            let droppedFolder = standardized.first {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            let droppedFiles = standardized.filter { $0 != droppedFolder }
            Task { @MainActor [weak self, weak workspace] in
                guard let self, let workspace else { return }
                await workspace.createProject(kind: .mediaEdit, folder: droppedFolder, mediaURLs: droppedFiles)
                if bringForward {
                    self.openLuttyWindow()
                }
                if shouldEnhance || shouldQuickExport {
                    let targets = droppedFiles.isEmpty ? standardized : droppedFiles
                    self.finishDroppedMediaProcessing(
                        standardized: targets,
                        workspace: workspace,
                        enhance: shouldEnhance,
                        quickExport: shouldQuickExport
                    )
                }
            }
        }
    }

    private func finishDroppedMediaProcessing(
        standardized: [URL],
        workspace: Workspace,
        enhance: Bool,
        quickExport: Bool
    ) {
        let actionName = quickExport && enhance ? MenuBarDropAction.enhanceExport.displayTitle
            : quickExport ? MenuBarDropAction.quickExport.displayTitle : MenuBarDropAction.enhance.displayTitle
        Task { @MainActor [weak workspace] in
            guard let workspace else { return }
            // The import takes as long as it takes. A file that was already open says nothing about the others.
            while workspace.projectSession.isTransitioning || workspace.isAddingFiles {
                do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            }

            // Only the dropped files are changed or exported, never whatever else happens to be open.
            let dropped = DroppedMedia.loaded(standardized, in: workspace.media)
            guard let first = dropped.first else {
                let folder = standardized.first {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                }?.lastPathComponent
                workspace.status = DroppedMedia.nothingLoadedMessage(folder: folder, action: actionName)
                return
            }
            let missing = DroppedMedia.missing(standardized.filter(MediaFiles.isMedia), in: workspace.media)
            defer {
                if let message = DroppedMedia.missingMessage(missing, action: actionName) {
                    workspace.lastCommandNotice = message
                }
            }
            if dropped.count > 1 {
                workspace.batchSelection = Set(dropped)
            } else {
                if workspace.selection?.standardizedFileURL != first.standardizedFileURL { workspace.select(first) }
                // An unfinished crop or perspective edit can keep the open file on screen.
                guard workspace.selection?.standardizedFileURL == first.standardizedFileURL else {
                    workspace.status = "\(actionName) didn’t run, because another file is still being edited."
                    return
                }
            }

            if enhance {
                if dropped.count > 1 {
                    guard await workspace.enhanceBatchAndWait(files: dropped) else {
                        if quickExport { workspace.status = Self.notExportedMessage }
                        return
                    }
                } else if let reason = workspace.enhanceUnavailableReason {
                    workspace.status = quickExport ? "\(reason) Nothing was exported." : reason
                    return
                } else {
                    guard await workspace.enhanceCurrentAndWait() else {
                        if quickExport { workspace.status = Self.notExportedMessage }
                        return
                    }
                }
            }

            guard quickExport else { return }
            // A Reel or Talk & Composite export is the whole project, which doesn't have the dropped files in it yet.
            guard workspace.activeProject?.kind == .mediaEdit else {
                workspace.status = "Lutty added the dropped files. Export the project when they’re in place."
                return
            }
            if dropped.count > 1 {
                workspace.batchSelection = Set(dropped)
                workspace.useExportScopeOnce(.selected)
            } else {
                guard workspace.selection?.standardizedFileURL == first.standardizedFileURL else {
                    workspace.status = "Lutty didn’t export \(first.lastPathComponent), because another file was opened."
                    return
                }
                workspace.useExportScopeOnce(.current)
            }
            workspace.quickExport()
        }
    }

    private static let notExportedMessage = "Enhance didn’t finish, so nothing was exported."

    // MARK: - Clipboard Image Import & Enhance

    static func clipboardHasImage() -> Bool {
        let pb = NSPasteboard.general
        if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
            return true
        }
        return pb.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    func importAndEnhanceClipboardImage() {
        guard let workspace, let pngData = Self.extractClipboardPNGData() else { return }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "Lutty-Clipboard-\(stamp).png", directoryHint: .notDirectory)
        do {
            try pngData.write(to: tempURL, options: .atomic)
        } catch {
            workspace.report(error, doing: "add the picture from the clipboard")
            return
        }
        workspace.succeeded(doing: "add the picture from the clipboard")
        closePopover()
        if workspace.hasActiveProject {
            _ = workspace.dropFiles([tempURL])
            openLuttyWindow()
            finishDroppedMediaProcessing(
                standardized: [tempURL],
                workspace: workspace,
                enhance: true,
                quickExport: false
            )
        } else {
            Task { @MainActor [weak self, weak workspace] in
                guard let self, let workspace else { return }
                await workspace.createProject(kind: .mediaEdit, mediaURLs: [tempURL])
                self.openLuttyWindow()
                self.finishDroppedMediaProcessing(
                    standardized: [tempURL],
                    workspace: workspace,
                    enhance: true,
                    quickExport: false
                )
            }
        }
    }

    private static func extractClipboardPNGData() -> Data? {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }

    // MARK: - Frontmost External Window Discovery

    /// Queries CoreGraphics z-ordered on-screen windows to identify the frontmost window belonging to an external app.
    static func frontmostExternalWindowID() -> CGWindowID? {
        frontmostExternalWindow()?.windowID
    }

    private static let ignoredFrontmostBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.WindowManager",
    ]

    private static func frontmostExternalWindow() -> FrontmostWindowInfo? {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.int32Value)
            guard pid != ownPID else { continue }
            guard let idNum = entry[kCGWindowNumber as String] as? NSNumber else { continue }
            let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary
            let frame = boundsDict.flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            guard frame.width >= 50, frame.height >= 50 else { continue }
            let ownerName = entry[kCGWindowOwnerName as String] as? String
            let windowTitle = entry[kCGWindowName as String] as? String
            // Skip system UI chrome processes when identifying a real frontmost application window.
            if ownerName == "Window Server" { continue }
            if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
               Self.ignoredFrontmostBundleIDs.contains(bundleID) {
                continue
            }
            return FrontmostWindowInfo(
                windowID: CGWindowID(idNum.uint32Value),
                title: windowTitle,
                ownerName: ownerName,
                ownerProcessID: pid,
                frame: frame
            )
        }
        return nil
    }
}
