import AppKit
import LuttyCore

@MainActor
final class ExportAppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace? {
        didSet {
            guard let workspace, workspace !== oldValue else { return }
            if !ModelStore.shared.savedResumes().isEmpty {
                workspace.models.restorePausedDownloads()
            }
        }
    }
    private var deciding = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let file = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let resource = Bundle.main.resourceURL?.appending(path: file),
              let icon = NSImage(contentsOf: resource) else { return }
        NSApplication.shared.applicationIconImage = icon
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let run = workspace?.tutorials.run {
            LuttySettings.shared.saveResumeTutorial(guideID: run.guide.rawValue, stepIndex: run.index)
            workspace?.restoreTutorialStashesForQuit()
        }
        workspace?.cancelFolderAnalyze(stopWatcher: true)
        // Destroy any active Stream virtual display and output window before teardown.
        RecordWorkspace.loaded?.stream.goOffAirSynchronously()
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
        guard workspace.hasPendingExports else {
            let hasActiveModels = workspace.modelsLoaded && workspace.models.hasActiveDownloads
            guard workspace.hasDirtyLibrary || hasActiveModels || workspace.saveEnabled else {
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
        workspace.jobs.beginQuitRequest()
        // Ask the Unify tab only if it exists; reading `workspace.unify` would create it.
        let unify = UnifyWorkspace.loaded
        let draft = unify?.hasActiveDraftWork == true
        let exporting = workspace.exportJobs.contains { [.waiting, .rendering].contains($0.status) }
            || unify?.hasActiveExportWork == true
        Task { @MainActor in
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
            if alert.runModal() == .alertSecondButtonReturn {
                await workspace.cancelAllExports()
                let remaining = workspace.jobs.finishQuitRequest()
                if !remaining.isEmpty { Self.showRemaining(remaining) }
                await finishQuit(sender, workspace: workspace)
            } else {
                _ = workspace.jobs.finishQuitRequest()
                deciding = false
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    private func finishQuit(_ sender: NSApplication, workspace: Workspace) async {
        if workspace.modelsLoaded && workspace.models.hasActiveDownloads {
            await workspace.models.pauseAllDownloadsAndWait(timeout: .seconds(2))
        } else {
            _ = await ModelStore.shared.pauseAllDownloads()
        }
        while workspace.hasDirtyLibrary {
            guard await workspace.flushLibrary() else {
                deciding = false
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
        }
        if workspace.saveEnabled {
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
