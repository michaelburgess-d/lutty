import CoreMedia
import Foundation
import LuttyComposite
import LuttyCore
import LuttyWorkflow

/// Immediate draft playback, background improvement, temporary Compare Original preview,
/// and per-change Review Changes controls on `CompositeWorkspace` (Plan 178 item 2).
///
/// All comparison and draft-review state is ephemeral (never persisted into `CompositeProject`
/// and never exported). Originals on disk are never modified.
@MainActor
extension CompositeWorkspace {
    /// Active improvements between the pre-draft baseline and the current project.
    var draftChanges: [CompositeDraftChange] {
        guard let baseline = draftBaselineProject else { return [] }
        return CompositeDraft.summarizeChanges(from: baseline, to: project)
    }

    /// True when at least one reversible draft or preset change can be compared or turned off.
    var hasDraftChanges: Bool {
        !draftChanges.isEmpty
    }

    /// True when a background draft finished after conflicting user edits and is waiting to be offered.
    var hasPendingDraftProposal: Bool {
        pendingDraftProposal != nil
    }

    /// Plays the newly opened take right away with its recorded layout and sound, while working out
    /// reversible speech, silence-trim and shared-content framing improvements in the background.
    func startImmediateDraftPlaybackAndImprovement() {
        cancelDraftImprovement(notifyUser: false)
        guard !project.sources.isEmpty else { return }

        let baseline = project
        let baseDir = baseDirectory
        draftBaselineProject = baseline
        isComparingOriginal = false
        draftAnalysisNotice = nil
        draftAnalysisDidFail = false
        pendingDraftProposal = nil

        // Play immediately with the recorded layout and sound; CompositePlaybackEngine starts channels as they load.
        if duration > 0 && !isPlaying {
            play()
        }

        draftAnalysisGeneration &+= 1
        let generation = draftAnalysisGeneration
        isImprovingDraft = true

        let work = Task.detached(priority: .utility) { () async throws -> CompositeDraftProposal in
            try await CompositeDraft.analyze(for: baseline, baseDirectory: baseDir)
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
                self.finishDraftImprovement(proposal: proposal, baseline: baseline)
            case .failure(let error):
                if error is CancellationError {
                    self.draftAnalysisDidFail = false
                    self.draftAnalysisNotice = "Stopped improving the draft. Your recording stays playable as recorded."
                } else {
                    let reason = FailureText.plainReason(for: error)
                    self.draftAnalysisDidFail = true
                    self.draftAnalysisNotice = "Couldn’t finish improving the draft (\(reason)). Your recording stays playable as recorded."
                }
            }
        }
    }

    /// Stops any in-flight background draft analysis, keeping the opening edit playable.
    func cancelDraftImprovement(notifyUser: Bool = false) {
        let wasRunning = isImprovingDraft || draftAnalysisTask != nil
        draftAnalysisGeneration &+= 1
        draftAnalysisTask?.cancel()
        draftAnalysisTask = nil
        isImprovingDraft = false
        if notifyUser && wasRunning {
            draftAnalysisDidFail = false
            draftAnalysisNotice = "Stopped improving the draft. Your recording stays playable as recorded."
        }
    }

    /// Applies a deferred draft proposal that was held back because of user edits during analysis.
    func applyPendingDraftProposal() {
        guard let pending = pendingDraftProposal else { return }
        pendingDraftProposal = nil
        draftAnalysisNotice = nil
        draftAnalysisDidFail = false

        let before = project
        // Apply directly onto the current project as the new baseline so the person explicitly accepts it.
        let result = CompositeDraft.apply(pending.proposal, baseline: before, to: before)
        guard result.didChange else {
            setNotice("No draft improvements were needed.")
            return
        }
        commitDraftResult(result, before: before, baselineForReview: before, proposal: pending.proposal)
    }

    func dismissDraftAnalysisNotice() {
        draftAnalysisNotice = nil
        draftAnalysisDidFail = false
        pendingDraftProposal = nil
    }

    /// Records the pre-preset project as the Compare Original / Review Changes baseline so imported
    /// meeting recordings treated through existing presets get the same comparison and change list.
    func recordPresetDraftBaseline(_ before: CompositeProject) {
        if draftBaselineProject == nil || draftBaselineProject?.id != before.id {
            draftBaselineProject = before
        }
        if isComparingOriginal {
            isComparingOriginal = false
        }
    }

    /// Toggles the temporary Compare Original preview & sound (never saved and never exported).
    func toggleCompareOriginal() {
        setCompareOriginal(!isComparingOriginal)
    }

    /// Switches preview & playback temporarily between the improved project and the original baseline.
    /// Never modifies `project`, never persists, and never affects export.
    func setCompareOriginal(_ enabled: Bool) {
        guard enabled != isComparingOriginal else { return }
        guard !enabled || draftBaselineProject != nil else { return }

        let delta: Double
        if let baseline = draftBaselineProject {
            delta = CompositeDraft.leadingTrimDeltaSeconds(from: baseline, to: project) ?? 0
        } else {
            delta = 0
        }
        let targetTime: Double = enabled
            ? currentTime + delta
            : max(0, currentTime - delta)

        isComparingOriginal = enabled
        replan(notifyPersistence: false)
        if delta > 1e-3, playback.duration > 0 {
            seek(to: min(max(0, targetTime), playback.duration))
        }
    }

    /// Turns off one draft change from Review Changes as a normal undoable Composite edit.
    func turnOffDraftChange(_ change: CompositeDraftChange) {
        guard let baseline = draftBaselineProject else { return }
        if isComparingOriginal {
            isComparingOriginal = false
        }
        let before = project
        commit("Turn Off \(change.title)") { proj in
            proj = CompositeDraft.reverting(change.kind, in: proj, baseline: baseline)
        }
        guard project != before else { return }
        if !hasDraftChanges {
            isComparingOriginal = false
        }
        setNotice("Turned off \(change.title.lowercased()).")
    }

    /// Reverts all currently active draft improvements in one undoable step.
    func revertAllDraftImprovements() {
        guard let baseline = draftBaselineProject, hasDraftChanges else { return }
        if isComparingOriginal {
            isComparingOriginal = false
        }
        if canUndo, undoLabels.first == "Improve Recording Draft" {
            undo()
            setNotice("Reverted draft improvements.")
            return
        }
        let before = project
        commit("Revert Draft Improvements") { proj in
            for change in CompositeDraft.summarizeChanges(from: baseline, to: proj) {
                proj = CompositeDraft.reverting(change.kind, in: proj, baseline: baseline)
            }
        }
        if project != before {
            setNotice("Reverted draft improvements.")
        }
    }

    /// Clears all ephemeral draft analysis and comparison state (e.g. on project switch or saved load).
    func resetDraftReviewState() {
        cancelDraftImprovement(notifyUser: false)
        isComparingOriginal = false
        draftBaselineProject = nil
        draftAnalysisNotice = nil
        draftAnalysisDidFail = false
        pendingDraftProposal = nil
    }

    /// Returns the plan that `CompositePlaybackEngine` should display and play right now.
    /// `self.plan` always stays on the real edited project so Export never exports Compare Original.
    func effectivePlaybackPlan(
        for compiled: CompositePlan,
        sourceEdits: [String: CompositeSourceEditOverrides]
    ) -> CompositePlan {
        guard isComparingOriginal, let baseline = draftBaselineProject else {
            return compiled
        }
        if let originalPlan = try? CompositePlanner.plan(
            baseline,
            sourceDurations: sourceDurations,
            sourceEdits: sourceEdits
        ) {
            return originalPlan
        }
        return compiled
    }

    // MARK: - Private Draft Application

    private func finishDraftImprovement(
        proposal: CompositeDraftProposal,
        baseline: CompositeProject
    ) {
        guard project.id == baseline.id else { return }
        guard !proposal.isEmpty else { return }

        let before = project
        let result = CompositeDraft.apply(proposal, baseline: baseline, to: before)

        if result.didChange {
            // Preserve any edits the person made while analysis ran as the comparison baseline so
            // Compare Original and Review Changes isolate only the draft's own changes.
            let reviewBaseline = (before == baseline) ? baseline : before
            commitDraftResult(result, before: before, baselineForReview: reviewBaseline, proposal: proposal)
        } else if !result.skippedChanges.isEmpty {
            // Every proposed improvement conflicted with edits made while analysis ran — offer instead of overwriting.
            pendingDraftProposal = (proposal: proposal, baseline: baseline)
            draftAnalysisDidFail = false
            draftAnalysisNotice = "You edited the project while the draft was being prepared, so your changes were kept."
        }
    }

    private func commitDraftResult(
        _ result: CompositeDraftApplyResult,
        before: CompositeProject,
        baselineForReview: CompositeProject,
        proposal: CompositeDraftProposal
    ) {
        let wasPlaying = isPlaying
        let priorTime = currentTime
        let leadDelta = CompositeDraft.leadingTrimDeltaSeconds(from: before, to: result.project) ?? 0

        commit("Improve Recording Draft") { proj in
            proj = result.project
        }
        guard project != before else { return }

        draftBaselineProject = baselineForReview

        // Keep playhead aligned to the same spoken moment after leading silence trim.
        if leadDelta > 1e-3, playback.duration > 0 {
            let shifted = min(max(0, priorTime - leadDelta), playback.duration)
            seek(to: shifted)
            if wasPlaying && !isPlaying {
                play()
            }
        }

        // Record Automation using the existing Composite cleanup preset step.
        let appliedKinds = Set(result.appliedChanges.map(\.kind))
        let silenceStart: Double? = appliedKinds.contains(.trimLeadingSilence) ? proposal.leadingSilenceMasterSeconds : nil
        let silenceEnd: Double? = appliedKinds.contains(.trimTrailingSilence) ? proposal.trailingSilenceMasterSeconds : nil
        let validSilenceEnd: Double?
        if let s = silenceStart, let e = silenceEnd, e <= s {
            validSilenceEnd = nil
        } else {
            validSilenceEnd = silenceEnd
        }
        let hideOverride: Bool? = appliedKinds.contains(.hideIgnoredRegions) ? true : nil
        emitAutomationStep(
            "Improve Recording Draft",
            change: .cleanupPreset(
                .tidy,
                silenceTrimStart: silenceStart,
                silenceTrimEnd: validSilenceEnd,
                hideIgnoredRegionsOverride: hideOverride
            )
        )

        if result.skippedChanges.isEmpty {
            let count = result.appliedChanges.count
            setNotice("Draft ready — \(count) \(count == 1 ? "improvement" : "improvements") applied.")
        } else {
            let names = result.appliedChanges.map(\.title).joined(separator: ", ")
            setNotice("Applied \(names). Kept your edits where they overlapped.")
        }
    }
}
