import LuttyCore

/// The one place "Layout reset · Undo" shows: over the stage.
@MainActor
enum LayoutUndoNotices {
    static let shared = UndoNoticeCenter()
}

/// Reset UI (plan 57): View ▸ Reset UI, the command palette, Settings › Interface and any shortcut the person assigns (`ShortcutAction.resetUI`) all call `resetUI()`. The CLI's `ui action reset-ui` resets its own view
/// layout the same way.
///
/// It is a layout preference, like Reset Layout: not in the edit history and not recorded by Automation. Its notice
/// offers Undo, which puts back the layout and the open sections. It leaves edits, the
/// selection, the page, shortcuts, theme and every other preference alone.
@MainActor
extension Workspace {
    /// Static fallback tooltip and accessibility hint (e.g. menu bar `View ▸ Reset UI` before a workspace
    /// snapshot is read). Names everything Reset UI changes so it needs no confirmation.
    nonisolated static let resetUIDetail = "Shows Timeline, Media Strip, and Inspector; restores default layout, "
        + "preview overlays, and each tab’s starting section. Does not change your edits."

    /// Dynamic tooltip and accessibility hint (`UX-021`, `O-1`, `O-10`): lists the regions currently hidden
    /// (`Timeline`, `Media Strip`, `Inspector`), mentions reopening each tab's starting section, and reassures
    /// that edits stay untouched.
    var resetUIDetail: String {
        Self.resetUIDetail(for: columnRegions)
    }

    /// Pure builder for `resetUIDetail` from resolved column regions.
    nonisolated static func resetUIDetail(for regions: LuttyCore.PreviewLayout.Regions) -> String {
        resetUIDetail(for: regions.preferences)
    }

    /// Pure builder for `resetUIDetail` from layout preferences (callable headlessly in tests).
    nonisolated static func resetUIDetail(for preferences: LayoutPreferences) -> String {
        let normalized = preferences.normalized()
        var hidden: [String] = []
        if !normalized.lanes { hidden.append("Timeline") }
        if normalized.selector == .hidden { hidden.append("Media Strip") }
        if !normalized.inspector { hidden.append("Inspector") }
        return resetUIDetail(hiddenRegions: hidden)
    }

    /// Formats the `Reset UI` tooltip for a list of currently hidden canonical region names (`O-10`).
    nonisolated static func resetUIDetail(hiddenRegions: [String]) -> String {
        let suffix = "restores default layout and each tab’s starting section. Does not change your edits."
        switch hiddenRegions.count {
        case 0:
            return "Restores default layout, preview overlays, and each tab’s starting section. "
                + "Does not change your edits."
        case 1:
            return "Shows \(hiddenRegions[0]); \(suffix)"
        case 2:
            return "Shows \(hiddenRegions[0]) and \(hiddenRegions[1]); \(suffix)"
        default:
            let leading = hiddenRegions.dropLast().joined(separator: ", ")
            let last = hiddenRegions.last ?? ""
            return "Shows \(leading), and \(last); \(suffix)"
        }
    }

    /// The live facts behind the stateful starting sections (plan 65 UX-014): read without loading a tab that has
    /// not been visited, so an unloaded Record simply defers to its own reveals until it is open.
    var startingSectionState: LuttyStartingSectionState {
        LuttyStartingSectionState.forWorkspace(self)
    }

    func resetUI() {
        // Through `changeLayout`, which is capture-aware: a capture session resets its in-memory copy, never the
        // person's saved layout.
        if previewFullscreen { leavePreviewFullscreen() }
        let settings = LuttySettings.shared
        let before = (layout: layout, expansion: previewExpansion, lanes: surfaceLanesOverride,
                      collapsed: settings.collapsedSections, expanded: settings.expandedSections)
        resetLayout()
        resetSections()
        lastCommandNotice = "Layout reset"
        status = "Layout reset"
        LayoutUndoNotices.shared.show("Layout reset", systemImage: "arrow.uturn.backward") { [weak self] in
            guard let self else { return }
            self.changeLayout { $0 = before.layout }
            self.previewExpansion = before.expansion
            self.surfaceLanesOverride = before.lanes
            if !self.isCaptureSession {
                settings.restoreSections(collapsed: before.collapsed, expanded: before.expanded)
            }
            self.status = "Layout restored"
        }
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
