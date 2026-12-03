import AppKit

@MainActor
final class ExportAppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace?
    private var deciding = false

    func applicationWillTerminate(_ notification: Notification) {
        LuttyProfiler.active?.finish()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace, workspace.hasPendingExports else { return .terminateNow }
        guard !deciding else { return .terminateLater }
        deciding = true
        Task { @MainActor in
            let alert = NSAlert()
            alert.messageText = "Cancel exports and quit?"
            alert.informativeText = "Lutty will clean up any partial files before quitting."
            alert.addButton(withTitle: "Keep Exporting")
            alert.addButton(withTitle: "Cancel Exports and Quit")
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
