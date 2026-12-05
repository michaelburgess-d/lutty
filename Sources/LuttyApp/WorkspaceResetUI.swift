import LuttyCore

/// Reset UI (plan 57): the status line's leftmost item, View ▸ Reset UI, the command palette and any shortcut the
/// person assigns (`ShortcutAction.resetUI`) all call `resetUI()`. The CLI's `ui action reset-ui` resets its own view
/// layout the same way.
///
/// It is a layout preference, like Reset Layout: not undoable and not recorded by Automation. It leaves edits, the
/// selection, the page, shortcuts, theme and every other preference alone.
@MainActor
extension Workspace {
    /// The tooltip and accessibility hint. It names everything Reset UI changes, so it needs no confirmation.
    /// Slice C: when `resetSections()` collapses sections, add that here too.
    nonisolated static let resetUIDetail = "Show the timeline, the media selector and the inspector again, "
        + "with Single preview, default sizes and the default preview overlays. Edits, the selection and other "
        + "settings stay."

    func resetUI() {
        // The capture-aware setter: a capture session resets its in-memory copy, never the person's saved layout.
        layout = .defaults
        resetSections()
        status = "Layout reset"
    }

    /// Hook for plan 57 Slice C (sections): collapse every section on every tab, by clearing both saved section
    /// sets in `LuttySettings` and recording "all collapsed". Sections are app-only state (the CLI has none), and a
    /// capture session should leave the person's saved sections alone, as `layout` does. Empty until Slice C lands.
    private func resetSections() {}
}
