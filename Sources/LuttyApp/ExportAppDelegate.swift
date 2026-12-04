import AppKit

@MainActor
final class ExportAppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace?
    private var deciding = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let file = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let resource = Bundle.main.resourceURL?.appending(path: file),
              let icon = NSImage(contentsOf: resource) else { return }
        NSApplication.shared.applicationIconImage = icon
    }

    func applicationWillTerminate(_ notification: Notification) {
        LuttyProfiler.active?.finish()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace, workspace.hasPendingExports else { return .terminateNow }
        guard !deciding else { return .terminateLater }
        deciding = true
        // Ask the Unify tab only if it exists; reading `workspace.unify` would create it.
        let unify = UnifyWorkspace.loaded
        let draft = unify?.hasActiveDraftWork == true
        let exporting = workspace.exportJobs.contains { [.waiting, .rendering].contains($0.status) }
            || unify?.hasActiveExportWork == true
        Task { @MainActor in
            let alert = NSAlert()
            if draft && !exporting {
                alert.messageText = "Stop the Unify draft and quit?"
                alert.informativeText = "A draft preview is still rendering. Lutty will stop it and remove its temporary file."
                alert.addButton(withTitle: "Keep Rendering")
                alert.addButton(withTitle: "Stop Draft and Quit")
            } else {
                alert.messageText = "Cancel exports and quit?"
                alert.informativeText = draft
                    ? "Lutty will also stop the Unify draft, and clean up any partial files before quitting."
                    : "Lutty will clean up any partial files before quitting."
                alert.addButton(withTitle: "Keep Exporting")
                alert.addButton(withTitle: "Cancel Exports and Quit")
            }
            if alert.runModal() == .alertSecondButtonReturn {
                await workspace.cancelAllExports()
                sender.reply(toApplicationShouldTerminate: true)
            } else {
                sender.reply(toApplicationShouldTerminate: false)
            }
            deciding = false
        }
        return .terminateLater
    }
}
