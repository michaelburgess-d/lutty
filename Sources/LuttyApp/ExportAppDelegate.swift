import AppKit
import LuttyCore
import LuttyUnify
import LuttyProject

@MainActor
final class ExportAppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace? {
        didSet {
            guard let workspace, workspace !== oldValue else { return }
            if !ModelStore.shared.savedResumes().isEmpty {
                workspace.models.restorePausedDownloads()
            }
            if SystemFeedbackEnvironment.isInteractiveApp {
                MenuBarCompanion.shared.attach(workspace: workspace, showMainWindow: { [weak self] in
                    self?.showMainWindow()
                })
            }
            drainPendingOpenURLs()
        }
    }
    /// Wired by `LuttyWindowRoot` so the Menu Bar Companion can reopen a main window after `⌘W`.
    var openMainWindowHandler: (() -> Void)?
    private var deciding = false
    private var pendingOpenURLs: [URL] = [] {
        didSet { Self.hasPendingOpenURLs = !pendingOpenURLs.isEmpty }
    }
    /// Files opened from Finder are waiting for launch to finish, so launch shouldn't reopen the last project.
    private(set) static var hasPendingOpenURLs = false
    /// Files opened from Finder started Lutty. They are what the person wants to see, so a camera only gets its notice.
    private(set) static var wasLaunchedWithFiles = false

    /// Activates Lutty and brings an existing main window forward, or opens a fresh one if all were closed.
    func showMainWindow() {
        NSApp.activate()
        if let existing = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            return
        }
        if let openMainWindowHandler {
            openMainWindowHandler()
        } else {
            NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let file = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let resource = Bundle.main.resourceURL?.appending(path: file),
              let icon = NSImage(contentsOf: resource) else { return }
        NSApplication.shared.applicationIconImage = icon
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let workspace, workspace.loadedExamples {
            handleOpenURLs(urls, workspace: workspace)
        } else {
            Self.wasLaunchedWithFiles = true
            pendingOpenURLs.append(contentsOf: urls)
        }
    }

    func drainPendingOpenURLs() {
        guard let workspace, workspace.loadedExamples, !pendingOpenURLs.isEmpty else { return }
        let urls = pendingOpenURLs
        pendingOpenURLs.removeAll()
        handleOpenURLs(urls, workspace: workspace)
    }

    private func handleOpenURLs(_ urls: [URL], workspace: Workspace) {
        if let projectURL = urls.first(where: Self.isProjectURL) {
            Task { @MainActor in
                await workspace.openProject(at: projectURL)
            }
            return
        }
        _ = workspace.dropFiles(urls)
    }

    private static func isProjectURL(_ url: URL) -> Bool {
        if url.pathExtension.caseInsensitiveCompare(ProjectPackageLayout.fileExtension) == .orderedSame {
            return true
        }
        return url.lastPathComponent.lowercased().hasSuffix(".composite.json")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting while the last project is still reopening isn't a crash, so the next launch may try it again.
        UserDefaults.standard.removeObject(forKey: Workspace.reopenAttemptKey)
        if let run = workspace?.tutorials.run {
            LuttySettings.shared.saveResumeTutorial(guideID: run.guide.rawValue, stepIndex: run.index)
            workspace?.restoreTutorialStashesForQuit()
        }
        workspace?.cancelFolderAnalyze(stopWatcher: true)
        // Destroy any active Stream virtual display and output window before teardown.
        RecordWorkspace.loaded?.stream.goOffAirSynchronously()
        MenuBarCompanion.shared.teardown()
        // Delete the confirmed Unify draft and release this instance's draft folder.
        UnifyWorkspace.loaded?.releaseDrafts()
        LuttyProfiler.active?.finish()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !deciding else { return .terminateLater }
        guard let workspace else {
            if let question = RecordWorkspace.loaded?.liveWorkQuestion(before: .quit), !question.confirm() {
                return .terminateCancel
            }
            RecordWorkspace.loaded?.stream.goOffAirSynchronously()
            return .terminateNow
        }
        let isLive = RecordWorkspace.loaded?.liveWorkQuestion(before: .quit) != nil || workspace.isRecordingVoiceTake
        let isExporting = workspace.hasPendingExports || RecordWorkspace.loaded?.composite.isExporting == true
        let isDownloading = workspace.modelsLoaded && workspace.models.hasActiveDownloads
        let holdsCamera = CameraDesk.loaded?.holdsCamera == true || CameraDesk.loaded?.isCopyingOriginals == true
        guard isLive || isExporting || isDownloading || holdsCamera || workspace.projectSession.hasActiveProject
                || workspace.projectSession.isTransitioning || workspace.hasDirtyLibrary || workspace.saveEnabled
        else {
            RecordWorkspace.loaded?.stream.goOffAirSynchronously()
            return .terminateNow
        }
        deciding = true
        Task { @MainActor in
            var quits = false
            // Waits for a project that is being opened or saved, so quitting never cuts it short.
            await workspace.withProjectTransition { quits = await quit(workspace) }
            deciding = false
            sender.reply(toApplicationShouldTerminate: quits)
        }
        return .terminateLater
    }

    /// Asks everything first, then stops what is live, cancels exports, saves and closes the project. Returns `false`
    /// when the person chose to stay. The programme stays on air until Lutty really quits.
    private func quit(_ workspace: Workspace) async -> Bool {
        guard let agreement = await workspace.agreeToClose(quitting: true, cancelExports: {
            await Self.cancelExports(in: workspace)
        }) else { return false }

        let hadActiveProject = workspace.projectSession.hasActiveProject
        let activeStore = workspace.activeLibraryStore
        let disposal = workspace.projectDisposal(after: agreement.choice)
        // Stopping took a while, and a take or an edit may have been added. A project that isn't being kept must not
        // stop Lutty quitting because a last write failed.
        if disposal.keepsFiles, !agreement.abandonsChanges {
            var isSaved = await (hadActiveProject ? workspace.flushProject() : workspace.flushLibrary())
            while isSaved, workspace.hasDirtyLibrary { isSaved = await workspace.flushLibrary() }
            if !isSaved {
                let name = workspace.projectSession.activeProject?.displayName
                guard workspace.confirmLosingUnsavedChanges(to: name, quitting: true) else { return false }
            }
        }

        // Nothing can stop Lutty quitting from here on.
        if workspace.modelsLoaded && workspace.models.hasActiveDownloads {
            await workspace.models.pauseAllDownloadsAndWait(timeout: .seconds(2))
        } else {
            _ = await ModelStore.shared.pauseAllDownloads()
        }
        // Every question has been answered, so Lutty quits now. A camera gets its settings back first, within a few
        // seconds. A quit cancelled earlier leaves the camera connected.
        if let desk = CameraDesk.loaded, desk.holdsCamera { await desk.letGoForQuit() }
        if hadActiveProject {
            await workspace.closeProjectForQuit(disposal: disposal)
        }
        let sharedLibraryPath = await LibraryStore.shared.file.path
        if workspace.saveEnabled,
           activeStore !== LibraryStore.shared || !hadActiveProject,
           FileManager.default.fileExists(atPath: sharedLibraryPath) {
            await LibraryStore.shared.checkpointAndClose()
        }
        RecordWorkspace.loaded?.stream.goOffAirSynchronously()
        return true
    }

    private static func cancelExports(in workspace: Workspace) async {
        guard workspace.hasPendingExports || RecordWorkspace.loaded?.composite.isExporting == true else { return }
        workspace.jobs.beginQuitRequest()
        await workspace.cancelExportsAndWait()
        let remaining = workspace.jobs.finishQuitRequest()
        if !remaining.isEmpty { showRemaining(remaining) }
    }

    /// Before quitting, say where interrupted exports left something, so the location is not lost.
    private static func showRemaining(_ remaining: [BackgroundJobs.RemainingFile]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = remaining.count == 1 ? "Check this file before using it" : "Check these files before using them"
        alert.informativeText = remaining.map(\.message).joined(separator: "\n\n")
        let show = alert.addButton(withTitle: "Show in Finder and Quit")
        alert.addButton(withTitle: "Quit")
        if alert.runModal(escapeChooses: show) == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting(remaining.map(\.url))
        }
    }
}

extension RecordWorkspace {
    /// The one question to ask before `action` stops a recording or takes the programme off air. Nil when
    /// nothing is live.
    func liveWorkQuestion(before action: LiveWorkQuestion.Action) -> LiveWorkQuestion? {
        let recording: LiveWorkQuestion.Recording = phase == .finalising
            ? .finishing
            : (blocksQuit || isRecording ? .running : .none)
        return LiveWorkQuestion(action: action, recording: recording, isOnAir: stream.isOnAir)
    }
}

extension LiveWorkQuestion {
    /// Asks. Returns `true` to go ahead. The safe choice has Return and Escape, so neither stops something live.
    @MainActor
    func confirm() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let keep = alert.addButton(withTitle: cancelTitle)
        alert.addButton(withTitle: confirmTitle)
        return alert.runModal(escapeChooses: keep) == .alertSecondButtonReturn
    }
}
