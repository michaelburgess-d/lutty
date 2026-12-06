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
    nonisolated static let resetUIDetail = "Show the timeline, the media selector and the inspector again, "
        + "with Single preview, default sizes and the default preview overlays, and restore every tab to its "
        + "starting section, closing the rest. Edits, the selection and other settings stay."

    /// The live facts behind the stateful starting sections (plan 65 UX-014): read without loading a tab that has
    /// not been visited, so an unloaded Record simply defers to its own reveals until it is open.
    var startingSectionState: LuttyStartingSectionState {
        LuttyStartingSectionState(
            recordNeedsPermission: loadedRecord?.needsPermission,
            recordHasAnySource: loadedRecord?.hasAnySource ?? false,
            batchSelectionIsEmpty: batchSelection.isEmpty,
            hasSavedWorkflow: !automation.saved.isEmpty
        )
    }

    func resetUI() {
        // Through `changeLayout`, which is capture-aware: a capture session resets its in-memory copy, never the
        // person's saved layout.
        resetLayout()
        resetSections()
        status = "Layout reset"
    }

    /// The masthead chevron: Collapse All or Expand All for one tab or Settings subsection, mounted or not. Generation's
    /// Options section is open per draft, and the drafts outlive the panel, so every draft follows here.
    func setAllSections(_ expanded: Bool, in scope: LuttySectionScope) {
        LuttySectionRegistry.setAll(expanded, in: scope)
        if LuttySectionRegistry.sections(in: scope).contains(where: { $0.storage == .drafts }) {
            setDraftOptions(expanded: expanded)
        }
    }

    /// Restores every tab to its starting section: forgets every saved section, including ids no panel uses any
    /// more, then reopens exactly each tab's starting section (plan 65 UX-014), closing the rest. Reveals held by
    /// a tutorial or a guided example stay until they end. Sections are app-only state (the CLI has none). A
    /// capture session shares the person's saved sections, so it leaves them alone, as `layout` does.
    private func resetSections() {
        guard !isCaptureSession else { return }
        LuttySectionRegistry.reset(state: startingSectionState)
        setDraftOptions(expanded: false)
    }

    private func setDraftOptions(expanded: Bool) {
        if !expanded, !generationLoaded { return }
        for draft in generation.allDrafts where draft.optionsExpanded != expanded {
            draft.optionsExpanded = expanded
        }
    }
}
