import CoreMedia
import Foundation
import LuttyComposite
import LuttyCore
import LuttyWorkflow

/// The improved draft of a recording: made in the background while the take already plays, compared with the
/// original, and turned off change by change (Plan 178 item 2).
///
/// What the draft changed is saved in `CompositeProject.appliedDraft`. Comparing is never saved or exported.
@MainActor
extension CompositeWorkspace {
    /// The draft's changes that are still in place.
    var draftChanges: [CompositeDraftChange] { CompositeDraft.changes(in: project) }

    var hasDraftChanges: Bool { !draftChanges.isEmpty }

    /// The silence the draft cut from the start, while the original is playing with it.
    var comparedStartCut: (at: Double, seconds: Double)? {
        isComparingOriginal ? CompositeDraft.startCut(in: project) : nil
    }

    /// Plays the newly opened take right away as recorded, and improves it in the background.
    func startImmediateDraftPlaybackAndImprovement() {
        if duration > 0 && !isPlaying { play() }
        improveDraft()
    }

    /// Measures the recordings in the background, then makes the draft's changes as one Undo step.
    func improveDraft() {
        cancelDraftImprovement(notifyUser: false)
        guard !project.sources.isEmpty else { return }
        dismissDraftAnalysisNotice()

        let recorded = project
        let folder = baseDirectory
        let generation = draftAnalysisGeneration
        isImprovingDraft = true

        let work = Task.detached(priority: .utility) { () async throws -> CompositeDraftProposal in
            try await CompositeDraft.analyze(for: recorded, baseDirectory: folder)
        }

        draftAnalysisTask = Task { @MainActor [weak self] in
            let outcome: Result<CompositeDraftProposal, Error> = await withTaskCancellationHandler {
                do {
                    return .success(try await work.value)
                } catch {
                    return .failure(error)
                }
            } onCancel: {
                work.cancel()
            }

            guard let self, self.draftAnalysisGeneration == generation else { return }
            self.isImprovingDraft = false
            self.draftAnalysisTask = nil

            switch outcome {
            case .success(let proposal):
                if self.project.id == recorded.id { self.applyDraft(proposal) }
            case .failure(let error):
                let reason = FailureText.plainReason(for: error)
                self.draftAnalysisDidFail = true
                self.draftAnalysisNotice = "Couldn’t finish improving the draft (\(reason)). Your recording stays playable as recorded."
            }
        }
    }

    /// Stops any in-flight background draft analysis, keeping the opening edit playable.
    func cancelDraftImprovement(notifyUser: Bool = false) {
        let wasRunning = isImprovingDraft
        draftAnalysisGeneration &+= 1
        draftAnalysisTask?.cancel()
        draftAnalysisTask = nil
        isImprovingDraft = false
        if notifyUser && wasRunning {
            draftAnalysisDidFail = false
            draftAnalysisNotice = "Stopped improving the draft. Your recording stays playable as recorded."
        }
    }

    func dismissDraftAnalysisNotice() {
        draftAnalysisNotice = nil
        draftAnalysisDidFail = false
    }

    /// Toggles the temporary Compare Original preview & sound (never saved and never exported).
    func toggleCompareOriginal() {
        setCompareOriginal(!isComparingOriginal)
    }

    /// Plays the project without the draft's changes, or goes back to it, at the same moment of the recording.
    /// Every edit goes back first, so none can land on the original.
    func setCompareOriginal(_ enabled: Bool) {
        guard enabled != isComparingOriginal, !enabled || hasDraftChanges else { return }
        let time = currentTime
        isComparingOriginal = enabled
        replan(notifyPersistence: false)
        if CompositeDraft.startCut(in: project) != nil { seek(to: time) }
    }

    /// Turns off one of the draft's changes as a normal Undo step.
    func turnOffDraftChange(_ change: CompositeDraftChange) {
        turnOffDraft([change.kind], label: "Turn Off \(change.title)", notice: "Turned off \(change.title.lowercased()).")
    }

    /// Turns off every change the draft made that is still in place, as one Undo step.
    func revertAllDraftImprovements() {
        turnOffDraft(draftChanges.map(\.kind), label: "Revert Draft Improvements", notice: "Reverted draft improvements.")
    }

    /// Clears the draft analysis and comparison when another project takes this one's place.
    func resetDraftReviewState() {
        cancelDraftImprovement(notifyUser: false)
        setCompareOriginal(false)
        dismissDraftAnalysisNotice()
    }

    /// The plan to show and play right now. `plan` stays the edited project's, so an export never gets the original.
    func effectivePlaybackPlan(
        for compiled: CompositePlan,
        sourceEdits: [String: CompositeSourceEditOverrides],
        speechRanges: [String: [SpeechActivityRange]]
    ) -> CompositePlan {
        guard isComparingOriginal else { return compiled }
        let original = try? CompositePlanner.plan(
            // Comparing must not uncover learners.
            CompositeDraft.turningOff(
                CompositeDraftChange.Kind.allCases.filter { $0 != .hideIgnoredRegions }, in: compiled.project),
            sourceDurations: sourceDurations,
            sourceEdits: sourceEdits,
            // Speech was measured in the trimmed voice.
            speechRanges: comparedStartCut == nil ? speechRanges : [:]
        )
        return original ?? compiled
    }

    // MARK: - Changing the Project

    private func applyDraft(_ proposal: CompositeDraftProposal) {
        guard !isMidEdit else {
            draftAnalysisDidFail = false
            draftAnalysisNotice = "The draft was ready while you were making a change, so it was left as you had it."
            return
        }
        let before = project
        let improved = CompositeDraft.apply(
            proposal, to: before, sourceEdits: sourceEditsProvider?(before.sources) ?? [:]
        )
        guard let made = proposal.made(from: before, to: improved) else { return }
        keepingMoment {
            commit("Improve Recording Draft") { $0 = improved }
        }
        emitAutomationStep("Improve Recording Draft", change: .improveDraft(made))
        setNotice("Draft ready — \(made.kinds.count) \(made.kinds.count == 1 ? "improvement" : "improvements") applied.")
    }

    private func turnOffDraft(_ kinds: [CompositeDraftChange.Kind], label: String, notice: String) {
        let before = project
        keepingMoment {
            commit(label) { $0 = CompositeDraft.turningOff(kinds, in: $0) }
        }
        guard project != before else { return }
        emitAutomationStep(label, change: .turnOffDraft(kinds))
        setNotice(notice)
    }

    /// Keeps the playhead at the same moment of the recording when `edit` trims the start or puts it back.
    private func keepingMoment(_ edit: () -> Void) {
        setCompareOriginal(false)
        let time = currentTime
        let before = CompositeDraft.startCut(in: project)
        let wasPlaying = isPlaying
        edit()
        defer { if wasPlaying && !isPlaying { play() } }
        let after = CompositeDraft.startCut(in: project)
        guard before?.seconds != after?.seconds, let cut = after ?? before, time > cut.at else { return }
        seek(to: after == nil ? time + cut.seconds : max(cut.at, time - cut.seconds))
    }
}
