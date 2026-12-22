import Foundation
import LuttyGeneration

extension Workspace {
    /// Looks up Cloud AI jobs that hadn't finished when Lutty last quit, so a paid result isn't forgotten. It reads this
    /// Mac's own record first: with Cloud AI off or nothing unfinished, no key is read and nothing is contacted.
    func resumeCloudJobsAtLaunch() {
        guard !isCaptureSession, LuttySettings.shared.cloudAIEnabled else { return }
        Task { [weak self] in
            let unfinished = await Task.detached(priority: .utility) {
                (try? GenerationService.unfinishedJobs()) ?? []
            }.value
            guard !unfinished.isEmpty, let self, !self.isCaptureSession, LuttySettings.shared.cloudAIEnabled else { return }
            self.connectCloudAICallbacks()
            await self.generation.checkUnfinishedJobs()
        }
    }

    /// What an Activity row can do in the workspace. Set before the Cloud AI page has ever been opened, too.
    func connectCloudAICallbacks() {
        generation.onOpenCloudAIPage = { [weak self] in
            guard let self else { return }
            if self.playing { self.stopTransport() }
            if self.multiPreviewEffective { self.setPreviewArrangement(.single) }
            self.page = .generation
            LuttySectionRegistry.open("generation.jobs")
            self.showLayoutRegion(.inspector)
        }
        generation.onShowFilesInMedia = { [weak self] media in
            guard let self, !media.isEmpty else { return }
            self.generation.clearJobPreview()
            self.add(media) { [weak self] in
                if let first = media.first { self?.select(first) }
            }
            self.page = .media
        }
    }
}
