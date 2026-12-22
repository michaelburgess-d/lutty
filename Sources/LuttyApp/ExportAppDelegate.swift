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
    private var pendingOpenURLs: [URL] = []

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
            RecordWorkspace.loaded?.stream.goOffAirSynchronously()
            return .terminateNow
        }
        // A recording asks first, then finishes its files before the other quit checks run (plan 82).
        if let record = RecordWorkspace.loaded, record.blocksQuit {
            deciding = true
            Task { @MainActor in
                let alert = NSAlert()
                if record.phase == .finalising {
                    // Already stopped: only the files are being finished.
                    alert.messageText = "Lutty is finishing the recording…"
                    alert.informativeText = "This take’s files are still being written. Lutty can quit as soon as "
                        + "they are done."
                    alert.addButton(withTitle: "Don’t Quit")
                    alert.addButton(withTitle: "Quit When Finished")
                } else {
                    alert.messageText = "Stop recording and quit?"
                    alert.informativeText = "Lutty will stop the recording and finish writing this take’s files "
                        + "before quitting. Nothing recorded so far is lost."
                    alert.addButton(withTitle: "Keep Recording")
                    alert.addButton(withTitle: "Stop Recording and Quit")
                }
                guard alert.runModal() == .alertSecondButtonReturn else {
                    deciding = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                await record.finishForQuit()
                deciding = false
                // Exports and unsaved library changes still get their own questions; those flows reply later.
                if applicationShouldTerminate(sender) == .terminateNow {
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        // A camera gets its settings back before Lutty goes, within a few seconds.
        if let desk = CameraDesk.loaded, desk.holdsCamera {
            deciding = true
            Task { @MainActor in
                await desk.letGoForQuit()
                deciding = false
                if applicationShouldTerminate(sender) == .terminateNow {
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        let hasUnsavedScratch = workspace.projectSession.hasUnsavedScratchProject
        let hasPendingExports = workspace.hasPendingExports
            || RecordWorkspace.loaded?.composite.isExporting == true
        guard hasUnsavedScratch || hasPendingExports else {
            let hasActiveModels = workspace.modelsLoaded && workspace.models.hasActiveDownloads
            let hasActiveProject = workspace.projectSession.hasActiveProject
            guard hasActiveProject || workspace.hasDirtyLibrary || hasActiveModels || workspace.saveEnabled else {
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
            if workspace.projectSession.hasUnsavedScratchProject {
                let canContinue = await confirmUnsavedScratchBeforeQuit(workspace: workspace)
                guard canContinue else {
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
                    alert.messageText = "Stop the Unify draft and quit?"
                    alert.informativeText = "A draft preview is still rendering. Lutty will stop it before quitting."
                    alert.addButton(withTitle: "Keep Rendering")
                    alert.addButton(withTitle: "Stop Draft and Quit")
                } else {
                    alert.messageText = "Cancel exports and quit?"
                    alert.informativeText = (draft ? "Lutty will also stop the Unify draft. " : "")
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
            await finishQuit(sender, workspace: workspace)
        }
        return .terminateLater
    }

    private func confirmUnsavedScratchBeforeQuit(workspace: Workspace) async -> Bool {
        guard workspace.projectSession.hasUnsavedScratchProject else { return true }
        let rawTitle = workspace.projectSession.activeProject?.displayName ?? workspace.projectSession.windowTitle
        let projectTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled Project" : rawTitle
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save changes to ‘\(projectTitle)’ before quitting?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save…")
        let dontSaveButton = alert.addButton(withTitle: "Don’t Save")
        dontSaveButton.hasDestructiveAction = true
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            await workspace.saveProject()
            return !workspace.projectSession.hasUnsavedScratchProject
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    private func finishQuit(_ sender: NSApplication, workspace: Workspace) async {
        if workspace.modelsLoaded && workspace.models.hasActiveDownloads {
            await workspace.models.pauseAllDownloadsAndWait(timeout: .seconds(2))
        } else {
            _ = await ModelStore.shared.pauseAllDownloads()
        }
        let hadActiveProject = workspace.projectSession.hasActiveProject
        let activeStore = workspace.activeLibraryStore
        if hadActiveProject {
            guard await workspace.flushProject() else {
                deciding = false
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
        }
        while workspace.hasDirtyLibrary {
            guard await workspace.flushLibrary() else {
                deciding = false
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
        }
        if hadActiveProject {
            await workspace.closeProjectForQuit()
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
