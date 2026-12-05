import Foundation

// Plan 00 stage 5: the workspace's on-device model controller and the ways into Settings › Models.
extension Workspace {
    /// Builds `models`: the controller shares the Jobs tray and opens Settings › Models through the workspace.
    func makeModelStoreController() -> ModelStoreController {
        markModelsLoaded()
        let controller = ModelStoreController(jobs: jobs)
        controller.openSettings = { [weak self] in self?.page = .settings }
        return controller
    }

    /// Opens Settings › Models, with the licences sheet on top when asked (Lutty Tools › Model Licences…).
    func openModelSettings(showingLicences: Bool = false, focus modelID: String? = nil) {
        if showingLicences { models.showAcknowledgements(for: modelID) }
        models.requestModelsSettings()
    }
}
