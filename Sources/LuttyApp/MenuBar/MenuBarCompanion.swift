import AppKit
import Combine
import CoreGraphics
import Foundation
import LuttyCore
import LuttyRecord
import LuttyProject

/// Extensible live-session menu hook for future live-educator controls (Plans 119, 122, 124).
/// Items whose feature has not landed are simply absent until registered here.
struct MenuBarLiveSessionHook {
    let id: String
    let buildMenuItem: @MainActor () -> NSMenuItem?
}

/// Persistent macOS Menu Bar Companion (Plan 118): single `NSStatusItem` unifying idle quick capture,
/// active recording status/controls (replacing the duplicate recording status item from Plan 82),
/// Stream On Air controls, active BackgroundJobs progress and Recent Exports handoff, Quick Actions,
/// drag-and-drop file ingestion, and Option-click shortcuts.
///
/// Strictly guarded by `SystemFeedbackEnvironment.isInteractiveApp` so headless tests, CLI, and
/// UI capture sessions never touch `NSStatusBar.system`. Never force-instantiates lazy `Workspace.record`.
@MainActor
final class MenuBarCompanion: NSObject, NSMenuDelegate {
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

    private weak var workspace: Workspace?
    private weak var observedRecord: RecordWorkspace?
    private var showMainWindowHandler: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var dropTargetView: MenuBarDropTargetView?
    private var menuActionTargets: [MenuActionTarget] = []
    private var liveSessionHooks: [MenuBarLiveSessionHook] = []
    private var isOpeningMenu = false

    private var appCancellables: Set<AnyCancellable> = []
    private var recordCancellables: Set<AnyCancellable> = []
    private var batchJobIDs: Set<UUID> = []

    private let permissionAuthorizer = SystemRecordCapturePermissionAuthorizer()
    private let deviceDiscovery = SystemRecordCaptureDeviceDiscovery()

    private override init() {
        super.init()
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

        LuttySettings.shared.$menuBarEnabled
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncStatusItemVisibility()
                self?.refreshStatusItem()
            }
            .store(in: &appCancellables)

        workspace.jobs.$entries
            .sink { [weak self] entries in
                self?.syncJobBatchTracking(entries: entries)
                self?.refreshStatusItem()
            }
            .store(in: &appCancellables)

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
                record.$phase
                    .removeDuplicates()
                    .sink { [weak self] _ in
                        self?.refreshFromRecord()
                    }
                    .store(in: &recordCancellables)

                record.$microphoneMuted
                    .removeDuplicates()
                    .sink { [weak self] _ in
                        self?.refreshFromRecord()
                    }
                    .store(in: &recordCancellables)

                record.$faults
                    .sink { [weak self] _ in
                        self?.refreshFromRecord()
                    }
                    .store(in: &recordCancellables)

                record.stream.$isOnAir
                    .removeDuplicates()
                    .sink { [weak self] _ in
                        self?.refreshFromRecord()
                    }
                    .store(in: &recordCancellables)

                record.stream.$onAirElapsedSeconds
                    .removeDuplicates()
                    .sink { [weak self] _ in
                        if record.stream.isOnAir {
                            self?.refreshStatusItem()
                        }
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

    /// Removes the `NSStatusItem` and tears down subscriptions cleanly on `applicationWillTerminate`.
    func teardown() {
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
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }
        syncStatusItemVisibility()
        refreshStatusItem()
    }

    private var shouldShowStatusItem: Bool {
        if LuttySettings.shared.menuBarEnabled {
            return true
        }
        if let record = activeRecord {
            if record.isRecording || record.phase.kind == .countdown || record.phase == .finalising {
                return true
            }
            if record.stream.isOnAir {
                return true
            }
        }
        return false
    }

    private var activeRecord: RecordWorkspace? {
        workspace?.loadedRecord ?? observedRecord ?? RecordWorkspace.loaded
    }

    private func syncStatusItemVisibility() {
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }
        if shouldShowStatusItem {
            installStatusItemIfNeeded()
        } else {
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
            overlay.onOpenMenu = { [weak self] in
                self?.openMenu()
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
        openMenu()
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

    // MARK: - Dynamic Status Item Rendering

    func refreshStatusItem() {
        guard SystemFeedbackEnvironment.isInteractiveApp,
              let button = statusItem?.button else { return }

        // Always exclude the status bar item from screen captures and Stream output.
        button.window?.sharingType = .none

        if let record = activeRecord {
            if record.isRecording {
                let hasProblem = !record.faults.isEmpty || record.diskStatus != .ok
                let muteSuffix = record.microphoneMuted ? " · Muted" : ""
                button.title = " \(record.elapsedText)\(muteSuffix)"
                if hasProblem {
                    button.image = Self.symbolImage(
                        name: "exclamationmark.triangle.fill",
                        description: "Recording, with a problem",
                        tint: .systemYellow
                    )
                    button.setAccessibilityLabel("Lutty recording, \(record.elapsedText), with a problem")
                } else {
                    button.image = Self.symbolImage(
                        name: "record.circle.fill",
                        description: "Recording",
                        tint: .systemRed
                    )
                    let mutedText = record.microphoneMuted ? ", microphone muted" : ""
                    button.setAccessibilityLabel("Lutty recording, \(record.elapsedText)\(mutedText)")
                }
                return
            }

            if case .countdown(let count) = record.phase {
                button.title = " \(count)…"
                button.image = Self.symbolImage(name: "record.circle", description: "Starting recording", tint: .systemRed)
                button.setAccessibilityLabel("Lutty recording starting in \(count)")
                return
            }

            if record.phase == .preparing || record.phase == .starting {
                button.title = " Starting…"
                button.image = Self.symbolImage(name: "record.circle", description: "Starting recording", tint: nil)
                button.setAccessibilityLabel("Lutty starting recording")
                return
            }

            if record.phase == .finalising {
                button.title = " Saving…"
                button.image = Self.symbolImage(name: "record.circle", description: "Finishing recording", tint: nil)
                button.setAccessibilityLabel("Lutty finishing recording")
                return
            }

            if record.stream.isOnAir {
                let symbolName = record.microphoneMuted ? "mic.slash.fill" : "dot.radiowaves.left.and.right"
                button.title = " On Air"
                button.image = Self.symbolImage(name: symbolName, description: "On Air", tint: nil)
                let mutedText = record.microphoneMuted ? ", microphone muted" : ""
                button.setAccessibilityLabel("Lutty Stream On Air, \(record.stream.onAirElapsedText)\(mutedText)")
                return
            }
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
                button.image = Self.symbolImage(name: "arrow.triangle.2.circlepath", description: "Working", tint: nil)
                return
            }
        }

        // Idle state: crisp template Lutty glyph adapting automatically to Light and Dark menu bars.
        button.title = ""
        button.image = Self.symbolImage(name: "camera.aperture", description: "Lutty", tint: nil)
        button.setAccessibilityLabel("Lutty Menu Bar Companion")
    }

    private static func symbolImage(name: String, description: String, tint: NSColor?) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: description) else {
            return nil
        }
        if let tint {
            let config = NSImage.SymbolConfiguration(paletteColors: [tint])
            let configured = base.withSymbolConfiguration(config) ?? base
            configured.isTemplate = false
            return configured
        }
        base.isTemplate = true
        return base
    }

    // MARK: - Dynamic Native NSMenu Construction

    private func openMenu() {
        guard !isOpeningMenu,
              SystemFeedbackEnvironment.isInteractiveApp,
              let statusItem,
              let button = statusItem.button else { return }
        isOpeningMenu = true
        defer { isOpeningMenu = false }
        button.window?.sharingType = .none
        let menu = buildMenu()
        menu.delegate = self
        // Pop up manually on click so Option-click can bypass the menu without attaching a permanent `statusItem.menu`.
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
        keyEquivalent: String = "",
        keyEquivalentModifierMask: NSEvent.ModifierFlags = [],
        state: NSControl.StateValue = .off,
        enabled: Bool = true,
        tooltip: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: keyEquivalent)
        if !keyEquivalent.isEmpty {
            item.keyEquivalentModifierMask = keyEquivalentModifierMask
        }
        if let systemImage, let img = NSImage(systemSymbolName: systemImage, accessibilityDescription: title) {
            img.isTemplate = true
            item.image = img
        }
        item.state = state
        item.toolTip = tooltip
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

    private func makeSubmenuItem(
        title: String,
        systemImage: String? = nil,
        submenu: NSMenu
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let systemImage, let img = NSImage(systemSymbolName: systemImage, accessibilityDescription: title) {
            img.isTemplate = true
            item.image = img
        }
        item.submenu = submenu
        return item
    }

    private func buildMenu() -> NSMenu {
        menuActionTargets.removeAll()
        let menu = NSMenu(title: "Lutty")
        menu.autoenablesItems = false

        let frontmostWindow = Self.frontmostExternalWindow()

        // 1. Capture / Active Session Section
        appendCaptureSection(to: menu, frontmostWindow: frontmostWindow)

        // 2. Stream Section
        menu.addItem(.separator())
        appendStreamSection(to: menu)

        // 3. Extensible Live Session Hooks (Plans 119 / 122 / 124)
        let hookItems = liveSessionHooks.compactMap { $0.buildMenuItem() }
        if !hookItems.isEmpty {
            menu.addItem(.separator())
            for item in hookItems {
                menu.addItem(item)
            }
        }

        // 4. Activity & Recent Exports Section
        if let workspace {
            appendActivityAndExportsSection(to: menu, workspace: workspace)
        }

        // 5. Quick Actions Section
        if let workspace {
            appendQuickActionsSection(to: menu, workspace: workspace)
        }

        // 6. Projects & Sessions Section
        if let workspace {
            appendProjectsAndSessionsSection(to: menu, workspace: workspace)
        }

        // 7. App Section
        menu.addItem(.separator())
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

        return menu
    }

    // MARK: - Section 1: Capture / Active Session

    private func appendCaptureSection(to menu: NSMenu, frontmostWindow: FrontmostWindowInfo?) {
        if let record = activeRecord, record.isRecording {
            let statusTitle: String
            if let lastFault = record.faults.last {
                statusTitle = "Recording \(record.elapsedText) — \(lastFault.message)"
            } else if let remaining = record.minutesLeftText {
                statusTitle = "Recording \(record.elapsedText) · \(remaining)"
            } else {
                statusTitle = "Recording \(record.elapsedText)"
            }
            menu.addItem(makeActionItem(title: statusTitle, systemImage: "record.circle.fill", enabled: false))
            menu.addItem(makeActionItem(
                title: "Stop Recording",
                systemImage: "stop.fill",
                action: {
                    Task { @MainActor in
                        await record.stopRecording()
                    }
                }
            ))
            let markHint = record.liveGlobalCueProfile.binding(for: .mark)?.display ?? "⌃⌥M"
            menu.addItem(makeActionItem(
                title: "Mark   \(markHint)",
                systemImage: "bookmark",
                action: {
                    record.addMark()
                }
            ))
            menu.addItem(makeActionItem(
                title: "Redo From Here",
                systemImage: "arrow.uturn.backward",
                action: {
                    record.handleGlobalCue(.redoFromHere)
                }
            ))
            menu.addItem(makeActionItem(
                title: "Mute Microphone",
                systemImage: record.microphoneMuted ? "mic.slash.fill" : "mic",
                state: record.microphoneMuted ? .on : .off,
                action: {
                    record.toggleMicrophoneMute()
                }
            ))
            return
        }

        if let record = activeRecord, record.phase.kind == .countdown {
            let header = switch record.phase {
            case .countdown(let count): "Starting recording in \(count)…"
            default: "Starting recording…"
            }
            menu.addItem(makeActionItem(title: header, systemImage: "record.circle", enabled: false))
            if record.phase == .preparing || {
                if case .countdown = record.phase { return true }
                return false
            }() {
                menu.addItem(makeActionItem(
                    title: "Cancel Countdown",
                    systemImage: "xmark.circle",
                    action: {
                        record.cancelCountdown()
                    }
                ))
            }
            return
        }

        if let record = activeRecord, record.phase == .finalising {
            menu.addItem(makeActionItem(title: "Finishing recording files…", systemImage: "record.circle", enabled: false))
            return
        }

        let snapshot = quickCaptureSnapshot(frontmostWindow: frontmostWindow)
        let quickLastShortcut = LuttySettings.shared.shortcuts.bindings(for: .quickCaptureLast).first?.display ?? "⌃⌥R"

        let modes: [(mode: QuickCaptureMode, icon: String, shortcutSuffix: String?)] = [
            (.last, "record.circle", quickLastShortcut),
            (.desktop, "display", nil),
            (.all, "video.badge.plus", nil),
            (.frontmostWindow, "macwindow.on.rectangle", nil),
        ]

        for entry in modes {
            let availability = QuickCaptureResolver.availability(
                mode: entry.mode,
                savedSettings: snapshot.settings,
                environment: snapshot.environment
            )
            let baseTitle = entry.mode.displayTitle
            if availability.isAvailable {
                var title = baseTitle
                if entry.mode == .frontmostWindow, let frontmostWindow {
                    title = "\(baseTitle) (\(frontmostWindow.displayLabel))"
                } else if entry.mode == .all, let firstGap = availability.gaps.first {
                    title = "\(baseTitle) — \(firstGap.message)"
                }
                if let suffix = entry.shortcutSuffix {
                    title += "   \(suffix)"
                }
                let capturedWindowID = entry.mode == .frontmostWindow ? frontmostWindow?.windowID : nil
                menu.addItem(makeActionItem(
                    title: title,
                    systemImage: entry.icon,
                    tooltip: availability.summary,
                    action: { [weak self] in
                        self?.triggerQuickCapture(mode: entry.mode, frontmostWindowID: capturedWindowID)
                    }
                ))
            } else {
                let reason = availability.disabledReason ?? "Unavailable"
                menu.addItem(makeActionItem(
                    title: "\(baseTitle) — \(reason)",
                    systemImage: entry.icon,
                    enabled: false,
                    tooltip: reason
                ))
            }
        }
    }

    // MARK: - Section 2: Stream

    private func appendStreamSection(to menu: NSMenu) {
        if let record = activeRecord, record.stream.isOnAir {
            let stream = record.stream
            menu.addItem(makeActionItem(
                title: "Off Air (Lutty Stream · \(stream.onAirElapsedText))",
                systemImage: "dot.radiowaves.left.and.right",
                state: .on,
                action: {
                    stream.goOffAir()
                }
            ))

            let layoutMenu = NSMenu(title: "Layout")
            layoutMenu.autoenablesItems = false
            for option in RecordWorkspace.layoutOptions {
                layoutMenu.addItem(makeActionItem(
                    title: "\(option.number). \(option.name)",
                    state: record.layoutID == option.id ? .on : .off,
                    action: {
                        stream.selectLayout(id: option.id)
                    }
                ))
            }
            menu.addItem(makeSubmenuItem(title: "Layout", systemImage: "rectangle.3.group", submenu: layoutMenu))

            menu.addItem(makeActionItem(
                title: "Cycle Focus",
                systemImage: "arrow.triangle.swap",
                action: {
                    stream.cycleFocus()
                }
            ))
            menu.addItem(makeActionItem(
                title: "Pointer Guard",
                systemImage: "cursorarrow.click.badge.clock",
                state: stream.pointerGuardEnabled ? .on : .off,
                action: {
                    stream.pointerGuardEnabled.toggle()
                }
            ))
            menu.addItem(makeActionItem(
                title: "Record Too",
                systemImage: "record.circle",
                state: stream.recordToo ? .on : .off,
                action: {
                    stream.recordToo.toggle()
                }
            ))
            menu.addItem(makeActionItem(
                title: "Mute Microphone",
                systemImage: record.microphoneMuted ? "mic.slash.fill" : "mic",
                state: record.microphoneMuted ? .on : .off,
                action: {
                    record.toggleMicrophoneMute()
                }
            ))
        } else {
            menu.addItem(makeActionItem(
                title: "Go On Air (Lutty Stream)",
                systemImage: "dot.radiowaves.left.and.right",
                action: { [weak self] in
                    guard let workspace = self?.workspace else { return }
                    workspace.record.stream.goOnAir()
                }
            ))
        }
    }

    // MARK: - Section 4: Activity & Recent Exports

    private func appendActivityAndExportsSection(to menu: NSMenu, workspace: Workspace) {
        let jobs = workspace.jobs
        let activeJobs = Array(jobs.entries.filter { $0.state.isActive }.prefix(4))
        let pausedCount = jobs.pausedCount
        let recentExports = Array(jobs.entries.filter { job in
            job.state == .completed
                && job.outputURL != nil
                && (job.kind == .export || job.kind == .unify || job.kind == .composite)
        }.prefix(5))

        guard !activeJobs.isEmpty || pausedCount > 0 || !recentExports.isEmpty else { return }

        menu.addItem(.separator())

        for job in activeJobs {
            let pctSuffix = job.progressPercentText.map { " — \($0)" } ?? ""
            let title = "\(job.title)\(pctSuffix)"
            let canPause = jobs.canPause(job)
            let canResume = jobs.canResume(job)
            let canCancel = jobs.canCancel(job)
            if canPause || canResume || canCancel {
                let jobMenu = NSMenu(title: job.title)
                jobMenu.autoenablesItems = false
                if canPause {
                    jobMenu.addItem(makeActionItem(
                        title: "Pause",
                        systemImage: "pause.fill",
                        action: { [weak jobs] in
                            jobs?.pause(job.id)
                        }
                    ))
                }
                if canResume {
                    jobMenu.addItem(makeActionItem(
                        title: "Resume",
                        systemImage: "play.fill",
                        action: { [weak jobs] in
                            jobs?.resume(job.id)
                        }
                    ))
                }
                if canCancel {
                    jobMenu.addItem(makeActionItem(
                        title: job.cancellationLabel,
                        systemImage: "xmark.circle",
                        action: { [weak jobs] in
                            jobs?.cancel(job.id)
                        }
                    ))
                }
                menu.addItem(makeSubmenuItem(title: title, systemImage: job.kind.symbol, submenu: jobMenu))
            } else {
                menu.addItem(makeActionItem(title: title, systemImage: job.kind.symbol, enabled: false))
            }
        }

        if pausedCount > 0 {
            let noun = pausedCount == 1 ? "analysis" : "analyses"
            menu.addItem(makeActionItem(
                title: "\(pausedCount) \(noun) paused — Run All Now",
                systemImage: "play.circle",
                action: { [weak jobs] in
                    jobs?.runAllPausedNow()
                }
            ))
        }

        if !recentExports.isEmpty {
            let exportsMenu = NSMenu(title: "Recent Exports")
            exportsMenu.autoenablesItems = false

            for job in recentExports {
                guard let outputURL = job.outputURL else { continue }
                let rowActions = jobs.actions(for: job.id)
                let allURLs = [outputURL] + (job.attachment?.secondaryURLs ?? [])
                let itemMenu = NSMenu(title: outputURL.lastPathComponent)
                itemMenu.autoenablesItems = false

                itemMenu.addItem(makeActionItem(
                    title: "Reveal in Finder",
                    systemImage: "folder",
                    action: {
                        if let onReveal = rowActions?.onReveal {
                            onReveal()
                        } else {
                            NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                        }
                    }
                ))
                itemMenu.addItem(makeActionItem(
                    title: "Share…",
                    systemImage: "square.and.arrow.up",
                    action: { [weak self] in
                        ShareButton.present(urls: allURLs, relativeTo: self?.statusItem?.button)
                    }
                ))
                if PhotosWorkspace.canSave(outputURL) {
                    itemMenu.addItem(makeActionItem(
                        title: "Save to Photos",
                        systemImage: "photo.badge.arrow.down",
                        action: { [weak workspace] in
                            guard let workspace else { return }
                            workspace.photos.save(
                                outputURL,
                                exportID: job.id,
                                albumName: LuttySettings.shared.photosDestinationAlbum,
                                jobs: workspace.jobs
                            )
                        }
                    ))
                }
                if let onCopyCaption = rowActions?.onCopyCaption {
                    itemMenu.addItem(makeActionItem(
                        title: "Copy Caption",
                        systemImage: "doc.on.doc",
                        action: {
                            onCopyCaption()
                        }
                    ))
                }

                exportsMenu.addItem(makeSubmenuItem(
                    title: outputURL.lastPathComponent,
                    systemImage: job.kind.symbol,
                    submenu: itemMenu
                ))
            }

            menu.addItem(makeSubmenuItem(
                title: "Recent Exports",
                systemImage: "square.and.arrow.up.on.square",
                submenu: exportsMenu
            ))
        }
    }

    // MARK: - Section 5: Quick Actions

    private func appendQuickActionsSection(to menu: NSMenu, workspace: Workspace) {
        var items: [NSMenuItem] = []

        if workspace.selection != nil {
            if let reason = workspace.enhanceUnavailableReason {
                items.append(makeActionItem(
                    title: "One-Press Enhance — \(reason)",
                    systemImage: "wand.and.stars",
                    enabled: false,
                    tooltip: reason
                ))
            } else {
                items.append(makeActionItem(
                    title: "One-Press Enhance",
                    systemImage: "wand.and.stars",
                    action: { [weak workspace] in
                        workspace?.enhanceCurrent()
                    }
                ))
            }
        }

        if workspace.hasActiveProject,
           workspace.activeProject?.kind != .stream,
           let payloadTitle = workspace.quickExportPayloadTitle {
            let blockedReason = workspace.exportHeaderBlockedReason?.detail
            if let blockedReason {
                items.append(makeActionItem(
                    title: "\(payloadTitle) — \(blockedReason)",
                    systemImage: "square.and.arrow.up",
                    enabled: false,
                    tooltip: blockedReason
                ))
            } else {
                items.append(makeActionItem(
                    title: payloadTitle,
                    systemImage: "square.and.arrow.up",
                    action: { [weak workspace] in
                        workspace?.quickExport()
                    }
                ))
            }
        }

        if workspace.selection != nil && workspace.isVideo {
            items.append(makeActionItem(
                title: "Grab Graded Frame",
                systemImage: "camera",
                action: { [weak workspace] in
                    workspace?.saveCurrentFrameToExports()
                }
            ))
        }

        let hasClipboardImage = Self.clipboardHasImage()
        if hasClipboardImage {
            items.append(makeActionItem(
                title: "Import & Enhance Clipboard Image",
                systemImage: "clipboard",
                action: { [weak self] in
                    self?.importAndEnhanceClipboardImage()
                }
            ))
        } else {
            items.append(makeActionItem(
                title: "Import & Enhance Clipboard Image — no image on clipboard",
                systemImage: "clipboard",
                enabled: false
            ))
        }

        if !workspace.automation.saved.isEmpty {
            let workflowsMenu = NSMenu(title: "Run Workflow")
            workflowsMenu.autoenablesItems = false
            let targets: [URL] = !workspace.batchSelection.isEmpty
                ? Array(workspace.batchSelection)
                : (workspace.selection.map { [$0] } ?? [])
            let busy = workspace.automation.running || !workspace.automation.canEdit

            for wf in workspace.automation.saved.prefix(12) {
                if targets.isEmpty {
                    workflowsMenu.addItem(makeActionItem(
                        title: "\(wf.name) — select media first",
                        enabled: false
                    ))
                } else if busy {
                    workflowsMenu.addItem(makeActionItem(
                        title: "\(wf.name) — workflow busy",
                        enabled: false
                    ))
                } else {
                    workflowsMenu.addItem(makeActionItem(
                        title: wf.name,
                        action: { [weak workspace] in
                            workspace?.runAutomation(wf, on: targets, purpose: .apply)
                        }
                    ))
                }
            }
            items.append(makeSubmenuItem(
                title: "Run Workflow",
                systemImage: "play.square.stack",
                submenu: workflowsMenu
            ))
        }

        let recipes = workspace.workflow.recipes
        let customStyles = workspace.customStyles
        if !recipes.isEmpty || !customStyles.isEmpty {
            let styleMenu = NSMenu(title: "Apply Recipe or Style")
            styleMenu.autoenablesItems = false
            let currentSelection = workspace.selection

            if !recipes.isEmpty {
                for recipe in recipes.prefix(10) {
                    if let currentSelection, !recipe.groups.isEmpty {
                        styleMenu.addItem(makeActionItem(
                            title: recipe.name,
                            systemImage: "slider.horizontal.3",
                            action: { [weak workspace] in
                                guard let workspace else { return }
                                Task { @MainActor in
                                    await workspace.applySavedRecipe(
                                        recipe,
                                        groups: recipe.groups,
                                        targets: [currentSelection]
                                    )
                                }
                            }
                        ))
                    } else {
                        let reason = currentSelection == nil ? "select media first" : "empty recipe"
                        styleMenu.addItem(makeActionItem(
                            title: "\(recipe.name) — \(reason)",
                            systemImage: "slider.horizontal.3",
                            enabled: false
                        ))
                    }
                }
            }

            if !recipes.isEmpty && !customStyles.isEmpty {
                styleMenu.addItem(.separator())
            }

            if !customStyles.isEmpty {
                for style in customStyles.prefix(10) {
                    if currentSelection != nil {
                        styleMenu.addItem(makeActionItem(
                            title: style.name,
                            systemImage: "paintpalette",
                            action: { [weak workspace] in
                                workspace?.applyCustomAdjustmentStyle(style, mode: .only)
                            }
                        ))
                    } else {
                        styleMenu.addItem(makeActionItem(
                            title: "\(style.name) — select media first",
                            systemImage: "paintpalette",
                            enabled: false
                        ))
                    }
                }
            }

            items.append(makeSubmenuItem(
                title: "Apply Recipe or Style",
                systemImage: "sparkles",
                submenu: styleMenu
            ))
        }

        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        for item in items {
            menu.addItem(item)
        }
    }

    // MARK: - Section 6: Projects & Sessions

    private func appendProjectsAndSessionsSection(to menu: NSMenu, workspace: Workspace) {
        menu.addItem(.separator())

        if activeRecord?.latestSessionTakeDirectory != nil {
            menu.addItem(makeActionItem(
                title: "Open Last Session in Composite",
                systemImage: "rectangle.3.group",
                action: { [weak self] in
                    self?.openLastSessionInComposite()
                }
            ))
            menu.addItem(makeActionItem(
                title: "Open Last Session in Review",
                systemImage: "play.rectangle",
                action: { [weak self] in
                    self?.openLastSessionInReview()
                }
            ))
        }

        let recentProjects = Array(workspace.projectSession.recentProjects.prefix(8))
        let recentMenu = NSMenu(title: "Recent Projects")
        recentMenu.autoenablesItems = false
        if recentProjects.isEmpty {
            recentMenu.addItem(makeActionItem(title: "No Recent Projects", enabled: false))
        } else {
            for resolved in recentProjects {
                let entry = resolved.entry
                let label = "\(entry.name) (\(entry.kind.displayName))"
                if resolved.isAvailable, let targetURL = resolved.resolvedURL {
                    recentMenu.addItem(makeActionItem(
                        title: label,
                        tooltip: entry.packagePath,
                        action: { [weak self, weak workspace] in
                            guard let workspace else { return }
                            Task { @MainActor in
                                await workspace.openProject(at: targetURL)
                                self?.openLuttyWindow()
                            }
                        }
                    ))
                } else {
                    let reason = resolved.isUnmountedVolume ? "volume not mounted" : "not found"
                    recentMenu.addItem(makeActionItem(
                        title: "\(label) — \(reason)",
                        enabled: false,
                        tooltip: entry.packagePath
                    ))
                }
            }
        }
        menu.addItem(makeSubmenuItem(
            title: "Recent Projects",
            systemImage: "clock",
            submenu: recentMenu
        ))

        let newProjectMenu = NSMenu(title: "New Project")
        newProjectMenu.autoenablesItems = false
        let projectKinds: [(kind: ProjectKind, title: String, icon: String)] = [
            (.mediaEdit, "Photo & Video", "photo.on.rectangle.angled"),
            (.reel, "Reel", "film.stack"),
            (.composite, "Talk & Composite", "rectangle.3.group"),
            (.stream, "Live Stream", "dot.radiowaves.left.and.right"),
        ]
        for entry in projectKinds {
            newProjectMenu.addItem(makeActionItem(
                title: entry.title,
                systemImage: entry.icon,
                action: { [weak self, weak workspace] in
                    guard let workspace else { return }
                    Task { @MainActor in
                        await workspace.createProject(kind: entry.kind)
                        self?.openLuttyWindow()
                    }
                }
            ))
        }
        menu.addItem(makeSubmenuItem(
            title: "New Project",
            systemImage: "plus.rectangle.on.folder",
            submenu: newProjectMenu
        ))
    }

    // MARK: - Actions & Handlers

    private func triggerQuickCapture(mode: QuickCaptureMode, frontmostWindowID: CGWindowID?) {
        guard let workspace else { return }
        let record = workspace.record
        attach(record: record)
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
            Task { @MainActor [weak self, weak workspace] in
                guard let self, let workspace else { return }
                if !workspace.hasActiveProject {
                    await workspace.createProject(kind: .composite)
                }
                workspace.openCompositeTab()
                self.openLuttyWindow()
            }
        }
    }

    private func openLastSessionInComposite() {
        guard let workspace else { return }
        Task { @MainActor [weak self, weak workspace] in
            guard let self, let workspace else { return }
            if !workspace.hasActiveProject {
                await workspace.createProject(kind: .composite)
            }
            workspace.record.openLastSessionInComposite()
            workspace.openCompositeTab()
            self.openLuttyWindow()
        }
    }

    private func openLastSessionInReview() {
        guard let workspace else { return }
        Task { @MainActor [weak self, weak workspace] in
            guard let self, let workspace else { return }
            if !workspace.hasActiveProject {
                await workspace.createProject(kind: .composite)
            }
            workspace.record.openLastSessionInReview()
            workspace.page = .record
            self.openLuttyWindow()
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
            guard workspace != nil else { return }
            if let record = activeRecord, record.isRecording {
                Task { @MainActor in
                    await record.stopRecording()
                }
            } else if let record = activeRecord, record.phase.kind == .countdown {
                record.cancelCountdown()
            } else {
                triggerQuickCapture(mode: .last, frontmostWindowID: nil)
            }
        case .toggleOnAir:
            guard let workspace else { return }
            let record = workspace.record
            attach(record: record)
            record.stream.toggleOnAir()
        case .openLutty:
            openLuttyWindow()
        }
    }

    // MARK: - Drag-and-Drop Handler

    func handleDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty, let workspace else { return }
        let dropAction = MenuBarDropAction(rawValue: LuttySettings.shared.menuBarDropAction) ?? .open
        switch dropAction {
        case .open:
            _ = workspace.dropFiles(urls)
            openLuttyWindow()
        case .enhance:
            importAndProcessDroppedURLs(urls, workspace: workspace, bringForward: true, enhance: true, quickExport: false)
        case .enhanceExport:
            importAndProcessDroppedURLs(urls, workspace: workspace, bringForward: false, enhance: true, quickExport: true)
        case .quickExport:
            importAndProcessDroppedURLs(urls, workspace: workspace, bringForward: false, enhance: false, quickExport: true)
        }
    }

    private func importAndProcessDroppedURLs(
        _ urls: [URL],
        workspace: Workspace,
        bringForward: Bool,
        enhance: Bool,
        quickExport: Bool
    ) {
        let standardized = urls.map(\.standardizedFileURL)
        _ = workspace.dropFiles(standardized)
        if bringForward {
            openLuttyWindow()
        }
        Task { @MainActor [weak workspace] in
            guard let workspace else { return }
            // Wait up to 3 seconds for project creation/file import to settle and select the dropped media.
            let targetSet = Set(standardized)
            for _ in 0..<40 {
                let transitionIdle = !workspace.projectSession.isTransitioning
                let loadedTarget = workspace.selection.map { targetSet.contains($0.standardizedFileURL) } ?? false
                let anyLoadedInMedia = standardized.contains { workspace.media.contains($0) }
                if transitionIdle && workspace.hasActiveProject && (loadedTarget || anyLoadedInMedia) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(75))
            }

            let matchedMedia = standardized.filter { workspace.media.contains($0) }
            if matchedMedia.count > 1 {
                workspace.batchSelection = Set(matchedMedia)
            } else if let first = matchedMedia.first, workspace.selection?.standardizedFileURL != first {
                workspace.select(first)
            }

            if enhance {
                if matchedMedia.count > 1 {
                    workspace.enhanceBatch()
                    if quickExport {
                        await workspace.batchEnhanceTask?.value
                    }
                } else if workspace.enhanceUnavailableReason == nil {
                    workspace.enhanceCurrent()
                    if quickExport {
                        await workspace.enhanceTask?.value
                    }
                }
            }

            if quickExport {
                workspace.quickExport()
            }
        }
    }

    // MARK: - Clipboard Image Import & Enhance

    private static func clipboardHasImage() -> Bool {
        let pb = NSPasteboard.general
        if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
            return true
        }
        return pb.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    private func importAndEnhanceClipboardImage() {
        guard let workspace, let pngData = Self.extractClipboardPNGData() else { return }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "Lutty-Clipboard-\(stamp).png", directoryHint: .notDirectory)
        do {
            try pngData.write(to: tempURL, options: .atomic)
        } catch {
            workspace.status = "Could not import clipboard image: \(error.localizedDescription)"
            return
        }
        importAndProcessDroppedURLs([tempURL], workspace: workspace, bringForward: true, enhance: true, quickExport: false)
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

    // MARK: - Lightweight Quick Capture Environment (Lazy-Safe)

    private func quickCaptureSnapshot(
        frontmostWindow: FrontmostWindowInfo?
    ) -> (settings: RecordPlanSettings, environment: QuickCaptureEnvironment) {
        if let record = activeRecord {
            record.refreshPermissions()
            let baseEnv = record.quickCaptureEnvironment(frontmostWindowID: frontmostWindow?.windowID)
            if !baseEnv.screenTargets.displays.isEmpty || baseEnv.permissions.screen != .authorized {
                return (record.currentPlanSettingsSnapshot(), baseEnv)
            }
            let synthesized = Self.synthesizedScreenTargets(frontmostWindow: frontmostWindow)
            let env = QuickCaptureEnvironment(
                cameras: baseEnv.cameras,
                microphones: baseEnv.microphones,
                screenTargets: synthesized,
                permissions: baseEnv.permissions,
                frontmostWindowID: frontmostWindow?.windowID,
                existingTakeNumbers: baseEnv.existingTakeNumbers,
                date: baseEnv.date,
                timeZone: baseEnv.timeZone
            )
            return (record.currentPlanSettingsSnapshot(), env)
        }

        // Build from saved preferences + live discovery without instantiating RecordWorkspace.
        let saved = LuttySettings.shared.record
        let cameras = deviceDiscovery.devices(for: .camera).filter(\.isConnected)
        let microphones = deviceDiscovery.devices(for: .microphone).filter(\.isConnected)
        let perms = QuickCapturePermissions(
            camera: permissionAuthorizer.authorizationStatus(for: .camera),
            microphone: permissionAuthorizer.authorizationStatus(for: .microphone),
            screen: permissionAuthorizer.authorizationStatus(for: .screen)
        )
        let screenTargets: RecordScreenShareableTargets = perms.screen == .authorized
            ? Self.synthesizedScreenTargets(frontmostWindow: frontmostWindow)
            : RecordScreenShareableTargets()

        let cameraID: String? = {
            if saved.camera == RecordPreferences.none { return nil }
            if let id = saved.camera, cameras.contains(where: { $0.id == id }) { return id }
            return (cameras.first(where: \.isDefault) ?? cameras.first)?.id
        }()
        let micID: String? = {
            if saved.microphone == RecordPreferences.none { return nil }
            if let id = saved.microphone, microphones.contains(where: { $0.id == id }) { return id }
            return (microphones.first(where: \.isDefault) ?? microphones.first)?.id
        }()
        let screenSelection = RecordScreenSelection(saved: saved.screen)
        let sessionsFolder = saved.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? RecordWorkspace.defaultSessionsFolder
        let layoutID = saved.layoutID.flatMap { id in
            RecordWorkspace.layoutOptions.contains(where: { $0.id == id }) ? id : nil
        } ?? "presenter"

        let settings = RecordPlanSettings(
            cameraDeviceID: cameraID,
            microphoneDeviceID: micID,
            screen: screenSelection.choice,
            systemAudio: (screenSelection.choice != nil) && (saved.systemAudio ?? false),
            separateVoiceFile: micID != nil && (saved.separateVoiceFile ?? false),
            cameraCodec: saved.cameraCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc,
            screenCodec: saved.screenCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc,
            screenFrameRate: saved.screenFrameRate == 60 ? 60 : 30,
            screenFullRetina: saved.screenFullRetina ?? false,
            showsCursor: saved.showsCursor ?? true,
            recordPointerLog: saved.recordPointerLog ?? false,
            backgroundPath: nil,
            contentPaths: [],
            copyAttachments: saved.copyAttachments ?? false,
            layoutID: layoutID,
            sessionsFolder: sessionsFolder,
            name: saved.name ?? "Talk"
        )
        let environment = QuickCaptureEnvironment(
            cameras: cameras,
            microphones: microphones,
            screenTargets: screenTargets,
            permissions: perms,
            frontmostWindowID: frontmostWindow?.windowID,
            existingTakeNumbers: [],
            date: Date(),
            timeZone: .current
        )
        return (settings, environment)
    }

    /// Synchronous display and frontmost-window snapshot for menu availability checks before SCShareableContent loads.
    private static func synthesizedScreenTargets(frontmostWindow: FrontmostWindowInfo?) -> RecordScreenShareableTargets {
        let mainDisplayID = CGMainDisplayID()
        let displays: [RecordScreenDisplayDescriptor] = NSScreen.screens.compactMap { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let displayID = CGDirectDisplayID(num.uint32Value)
            return RecordScreenDisplayDescriptor(
                displayID: displayID,
                widthPoints: max(1, Int(screen.frame.width.rounded())),
                heightPoints: max(1, Int(screen.frame.height.rounded())),
                pointPixelScale: Double(screen.backingScaleFactor),
                isMain: displayID == mainDisplayID,
                name: screen.localizedName,
                frame: screen.frame
            )
        }
        var windows: [RecordScreenWindowDescriptor] = []
        if let fw = frontmostWindow {
            windows.append(RecordScreenWindowDescriptor(
                windowID: fw.windowID,
                title: fw.title,
                ownerName: fw.ownerName,
                ownerBundleIdentifier: nil,
                ownerProcessID: fw.ownerProcessID,
                frame: fw.frame,
                isOnScreen: true,
                isActive: true
            ))
        }
        return RecordScreenShareableTargets(displays: displays, windows: windows, applications: [])
    }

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
