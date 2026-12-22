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
            if let question = RecordWorkspace.loaded?.liveWorkQuestion(before: .quit), !Self.confirm(question) {
                return .terminateCancel
            }
            RecordWorkspace.loaded?.stream.goOffAirSynchronously()
            return .terminateNow
        }
        // Anything live asks first, in one question. A recording then finishes its files before the other quit
        // checks run (plan 82). The programme stays on air until Lutty really quits, in case a later check is
        // cancelled.
        if let record = RecordWorkspace.loaded, let question = record.liveWorkQuestion(before: .quit) {
            deciding = true
            Task { @MainActor in
                guard Self.confirm(question) else {
                    deciding = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                if record.blocksQuit { await record.finishForQuit() }
                deciding = false
                // Exports and unsaved projects still get their own questions; those flows reply later.
                if continueTermination(sender, workspace: workspace) == .terminateNow {
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        return continueTermination(sender, workspace: workspace)
    }

    private static func confirm(_ question: LiveWorkQuestion) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question.title
        alert.informativeText = question.message
        // The safe choice is first, so Return never stops something live.
        alert.addButton(withTitle: question.cancelTitle)
        alert.addButton(withTitle: question.confirmTitle)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The quit checks after anything live has been dealt with: an unsaved project, then running exports.
    private func continueTermination(
        _ sender: NSApplication, workspace: Workspace
    ) -> NSApplication.TerminateReply {
        // A heal still finding its donor is an edit the questions below must know about.
        workspace.finishPendingRetouchCommits()
        let hasUnsavedScratch = workspace.projectSession.hasUnsavedScratchProject && !workspace.isPracticeProject
        let hasPendingExports = workspace.hasPendingExports
            || RecordWorkspace.loaded?.composite.isExporting == true
        guard hasUnsavedScratch || hasPendingExports else {
            let hasActiveModels = workspace.modelsLoaded && workspace.models.hasActiveDownloads
            let hasActiveProject = workspace.projectSession.hasActiveProject
            let holdsCamera = CameraDesk.loaded?.holdsCamera == true
            guard hasActiveProject || workspace.hasDirtyLibrary || hasActiveModels || workspace.saveEnabled || holdsCamera else {
                RecordWorkspace.loaded?.stream.goOffAirSynchronously()
                return .terminateNow
            }
            deciding = true
            Task { @MainActor in
                await finishQuit(sender, workspace: workspace)
            }
            return .terminateLater
        }
        deciding = true
        Task { @MainActor in
            var choice: UnsavedProjectChoice?
            if workspace.projectSession.hasUnsavedScratchProject, !workspace.isPracticeProject {
                choice = await askToSaveBeforeQuit(workspace: workspace)
                if choice == .cancel {
                    deciding = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            if workspace.hasPendingExports || RecordWorkspace.loaded?.composite.isExporting == true {
                workspace.jobs.beginQuitRequest()
                // Ask the Unify tab only if it exists; reading `workspace.unify` would create it.
                let unify = UnifyWorkspace.loaded
                let draft = unify?.hasActiveDraftWork == true
                let compositeExporting = RecordWorkspace.loaded?.composite.isExporting == true
                let exporting = workspace.exportJobs.contains { [.waiting, .rendering].contains($0.status) }
                    || unify?.hasActiveExportWork == true
                    || compositeExporting
                let alert = NSAlert()
                if draft && !exporting {
                    alert.messageText = "Stop rendering the reel preview and quit?"
                    alert.informativeText = "Lutty stops it before quitting. Your reel isn’t affected."
                    alert.addButton(withTitle: "Keep Rendering")
                    alert.addButton(withTitle: "Stop and Quit")
                } else {
                    alert.messageText = "Cancel exports and quit?"
                    alert.informativeText = (draft ? "Lutty also stops rendering the reel preview. " : "")
                        + "Lutty removes its own temporary files. A video already being copied may finish first. "
                        + "If anything is left at a destination, Lutty shows where before quitting."
                    alert.addButton(withTitle: "Keep Exporting")
                    alert.addButton(withTitle: "Cancel Exports and Quit")
                }
                guard alert.runModal() == .alertSecondButtonReturn else {
                    _ = workspace.jobs.finishQuitRequest()
                    deciding = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                await workspace.cancelAllExports()
                if RecordWorkspace.loaded?.composite.isExporting == true {
                    RecordWorkspace.loaded?.composite.cancelExport()
                }
                let remaining = workspace.jobs.finishQuitRequest()
                if !remaining.isEmpty { Self.showRemaining(remaining) }
            }
            await finishQuit(sender, workspace: workspace, choice: choice)
        }
        return .terminateLater
    }

    /// Returns `.cancel` when the person backs out, including from the save panel, or when saving fails.
    private func askToSaveBeforeQuit(workspace: Workspace) async -> UnsavedProjectChoice {
        let title = workspace.projectSession.activeProject?.displayName ?? "Untitled Project"
        let choice = workspace.presentUnsavedProjectAlert(displayName: title, quitting: true)
        guard choice == .save else { return choice }
        return await workspace.saveUnsavedProject() ? .save : .cancel
    }

    private func finishQuit(
        _ sender: NSApplication, workspace: Workspace, choice: UnsavedProjectChoice? = nil
    ) async {
        if workspace.modelsLoaded && workspace.models.hasActiveDownloads {
            await workspace.models.pauseAllDownloadsAndWait(timeout: .seconds(2))
        } else {
            _ = await ModelStore.shared.pauseAllDownloads()
        }
        let hadActiveProject = workspace.projectSession.hasActiveProject
        let activeStore = workspace.activeLibraryStore
        let disposal = workspace.projectDisposal(after: choice)
        var changesAbandoned = false
        if hadActiveProject, disposal.keepsFiles, !(await workspace.flushProject()) {
            let name = workspace.projectSession.activeProject?.displayName ?? "Untitled Project"
            guard workspace.confirmLosingUnsavedChanges(to: name, quitting: true) else {
                deciding = false
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            changesAbandoned = true
        }
        // A project that isn't being kept must not stop Lutty quitting because a last write failed.
        while disposal.keepsFiles, !changesAbandoned, workspace.hasDirtyLibrary {
            guard await workspace.flushLibrary() else {
                deciding = false
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
        }
        // Every question has been answered, so Lutty quits now. A camera gets its settings back first, within a few
        // seconds. A quit cancelled earlier leaves the camera connected.
        if let desk = CameraDesk.loaded, desk.holdsCamera { await desk.letGoForQuit() }
        if hadActiveProject {
            await workspace.closeProjectForQuit(disposal: disposal)
        }
        let sharedLibraryPath = await LibraryStore.shared.file.path
        if workspace.saveEnabled,
           activeStore !== LibraryStore.shared,
           FileManager.default.fileExists(atPath: sharedLibraryPath) {
            await LibraryStore.shared.checkpointAndClose()
        } else if workspace.saveEnabled,
                  !hadActiveProject,
                  FileManager.default.fileExists(atPath: sharedLibraryPath) {
            await LibraryStore.shared.checkpointAndClose()
        }
        RecordWorkspace.loaded?.stream.goOffAirSynchronously()
        deciding = false
        sender.reply(toApplicationShouldTerminate: true)
    }

    /// Before quitting, say where interrupted exports left something, so the location is not lost.
    private static func showRemaining(_ remaining: [BackgroundJobs.RemainingFile]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = remaining.count == 1 ? "Check this file before using it" : "Check these files before using them"
        alert.informativeText = remaining.map(\.message).joined(separator: "\n\n")
        alert.addButton(withTitle: "Show in Finder and Quit")
        alert.addButton(withTitle: "Quit")
        if alert.runModal() == .alertFirstButtonReturn {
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
