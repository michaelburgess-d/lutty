import AppKit

extension NSAlert {
    /// Runs an alert whose safe answer already has Return, so Escape gives that answer too. A button has only one key,
    /// and without this Escape would do nothing in an alert that has no Cancel button.
    @MainActor
    func runModal(escapeChooses safe: NSButton) -> NSApplication.ModalResponse {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak safe] event in
            guard event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return event }
            safe?.performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return runModal()
    }
}
