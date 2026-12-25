import Foundation
import LuttyCore

// Match Light on the finishing screen: the others get the light and colour of one, and keep their look.

extension FinishScreen {
    struct LightMatch: Equatable {
        let id = UUID()
        var reference: URL
        /// Files in other light, which stay as they are.
        var others = 0
        /// The run of Shot Match that is this one. Nil while the files in the same light are looked for.
        var request: UInt64?
    }

    /// The one the others are matched to: the one shown large, or the first that was selected.
    var lightReference: URL? {
        let photo = large?.photo ?? selection.lead
        return photo.flatMap { problems[$0]?.preventsExport == true || sendable.count < 2 ? nil : $0 }
    }

    /// Matches the others that are selected, or every file in the same light as `photo` when it stands alone.
    func matchLight(to photo: URL? = nil) {
        guard let reference = photo ?? lightReference, lightMatch == nil else { return }
        guard !workspace.shotMatchState.isRunning else { return say("Another match is still running.") }
        guard placing == 0 else { return say("The crops are still being placed. Try again in a moment.") }
        let others = sendable.filter { $0 != reference }
        if large == nil, selection.selected.count > 1, selection.selected.contains(reference) {
            let chosen = others.filter(selection.selected.contains)
            guard !chosen.isEmpty else { return say("The other selected files can’t be read.") }
            lightMatch = LightMatch(reference: reference)
            return startLightMatch(chosen, leaving: 0)
        }
        guard !others.isEmpty else { return }
        let match = LightMatch(reference: reference)
        lightMatch = match
        lightTask = Task { [weak self] in
            let files = [reference] + others
            let clocks = workspace.cameraClocks
            let reading = Task.detached(priority: .userInitiated) { await FinishScene.read(files, cameraClocks: clocks) }
            let scenes = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            guard !Task.isCancelled, let self, lightMatch?.id == match.id else { return }
            let light = scenes[reference] ?? FinishScene(), same = others.filter { scenes[$0]?.isSameLight(as: light) == true }
            guard !same.isEmpty else {
                endLightMatch()
                return say("No others were taken in the same light. Select the ones to match, this one first.")
            }
            startLightMatch(same, leaving: others.count - same.count)
        }
    }

    private func startLightMatch(_ targets: [URL], leaving others: Int) {
        guard let reference = lightMatch?.reference else { return }
        lightMatch?.others = others
        workspace.matchSelectedMedia(to: .file(url: reference), targets: Set(targets), referenceMode: .light)
        guard workspace.shotMatchState.isRunning else {
            endLightMatch()
            return say(workspace.shotMatchState.batchErrorMessage ?? "The light couldn’t be matched.")
        }
        lightMatch?.request = workspace.shotMatchRuntime.requestID
    }

    /// Nothing waits for it any more, an export neither.
    func endLightMatch() {
        lightTask?.cancel()
        lightTask = nil
        if lightMatch != nil { isExportWaiting = false }
        lightMatch = nil
    }

    func stopLightMatch() {
        guard let match = lightMatch else { return }
        endLightMatch()
        if match.request == workspace.shotMatchRuntime.requestID { workspace.cancelShotMatch() }
        say("Stopped. Nothing was matched.")
    }

    /// A run of Shot Match has ended, and its edits are saved.
    func lightMatchEnded() {
        guard let match = lightMatch, let request = match.request, !workspace.shotMatchState.isRunning else { return }
        let state = workspace.shotMatchState
        // Another number: it was stopped somewhere else, such as in Activity.
        guard request == workspace.shotMatchRuntime.requestID, state.batchErrorMessage == nil else {
            endLightMatch()
            return say(state.batchErrorMessage ?? "Stopped. Nothing was matched.")
        }
        lightMatch = nil
        // Shot Match has said the first part aloud.
        let others: String
        if match.others > 0 {
            if state.batchSkippedCount > 0 {
                others = "\(match.others) more \(match.others == 1 ? "was" : "were") in other light."
            } else {
                others = "\(noun.counted(match.others)) in other light left as before."
            }
        } else {
            others = ""
        }
        say([state.batchLastSummary ?? "", others].filter { !$0.isEmpty }.joined(separator: " "), aloud: false)
        if !others.isEmpty { luttyAnnounce(others) }
        // An export has to know the new edits.
        refresh()
        resumeExport()
    }

    /// "Matching the light… 3 of 12".
    var lightMatchWords: String {
        guard case .matchingBatch(let done, let total) = workspace.shotMatchState.phase else { return "Finding the same light…" }
        return "Matching the light… \(done) of \(total)"
    }
}
