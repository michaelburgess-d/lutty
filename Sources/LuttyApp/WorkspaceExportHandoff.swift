import Foundation
import LuttyCore

/// Opening Export from somewhere else. The files handed over apply to one export; the person's own choice under
/// Files comes back when that export starts or when they leave Export.
@MainActor
extension Workspace {
    /// Opens Export for `scope`, once.
    func openExport(once scope: AppExportScope) {
        useExportScopeOnce(scope)
        page = .export
        tutorials.perform(.tab(.export))
    }

    /// Sets `scope` for one export without opening Export.
    func useExportScopeOnce(_ scope: AppExportScope) {
        oneTimeExportScope = OneTimeChoice.starting(scope, over: exportScope, active: oneTimeExportScope)
        oneTimeExportScopeProjectID = projectSession.activeProject?.id
        exportScope = scope
    }

    /// The person's own choice under Files, which nothing undoes.
    func chooseExportScope(_ scope: AppExportScope) {
        oneTimeExportScope = nil
        exportScope = scope
    }

    /// The scope the person chose for this project, leaving out a one-time one such as "Export 12…" in Cull. This is what
    /// the project saves.
    var ownExportScope: AppExportScope {
        guard oneTimeExportScopeProjectID == projectSession.activeProject?.id else { return exportScope }
        return oneTimeExportScope?.restored(over: exportScope) ?? exportScope
    }

    /// Puts back the scope from before a hand-off. Does nothing when there was none, when the person has chosen
    /// another since, or when another project is open.
    func endOneTimeExportScope() {
        guard let choice = oneTimeExportScope else { return }
        oneTimeExportScope = nil
        guard oneTimeExportScopeProjectID == projectSession.activeProject?.id,
              let previous = choice.restored(over: exportScope) else { return }
        exportScope = previous
        persistExportConfigurationChange()
    }
}
