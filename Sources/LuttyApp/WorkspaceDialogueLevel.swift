import CoreMedia
import Foundation
import LuttyAppServices
import LuttyCore
import LuttyDesignSystem
import LuttyTimeline

/// Non-published task and job handles for Level Dialogue, keyed per `Workspace` so `Workspace.swift` needs no new stored fields.
@MainActor
private final class DialogueLevelRuntime {
    var isRunning = false
    var requestID: UInt64 = 0
    var task: Task<Void, Never>?
    var delayedJob: DelayedBackgroundJob?
    var activeSource: URL?
    var completedShots = 0
    var totalShots = 0

    func clear(cancelJob: Bool, detail: String? = nil) {
        requestID &+= 1
        task?.cancel()
        task = nil
        isRunning = false
        activeSource = nil
        completedShots = 0
        totalShots = 0
        let job = delayedJob
        delayedJob = nil
        if cancelJob {
            job?.cancel(detail: detail)
        }
    }
}

@MainActor
private enum DialogueLevelRegistry {
    private static var runtimes: [ObjectIdentifier: DialogueLevelRuntime] = [:]

    static func runtime(for workspace: Workspace) -> DialogueLevelRuntime {
        let key = ObjectIdentifier(workspace)
        if let existing = runtimes[key] { return existing }
        let created = DialogueLevelRuntime()
        runtimes[key] = created
        workspace.teardownBag.storeCleanup("dialogueLevel") {
            Task { @MainActor in
                DialogueLevelRegistry.remove(forKey: key)
            }
        }
        return created
    }

    static func existing(for workspace: Workspace) -> DialogueLevelRuntime? {
        runtimes[ObjectIdentifier(workspace)]
    }

    private static func remove(forKey key: ObjectIdentifier) {
        runtimes.removeValue(forKey: key)?.clear(cancelJob: true)
    }
}

/// One-step dialogue levelling across shots on the single-clip timeline (Plan 21 step 2).
/// Measures speech-only loudness off the main actor with visible progress and cancellation, then commits
/// all shot-volume changes as one `.timeline` undo step without reloading playback.
@MainActor
extension Workspace {
    /// True while dialogue levelling is measuring the currently selected clip.
    var isLevellingDialogue: Bool {
        guard let runtime = DialogueLevelRegistry.existing(for: self), runtime.isRunning else { return false }
        return runtime.activeSource == selection
    }

    /// Whether Level Dialogue should be shown for the open clip: whenever the clip has more than one shot.
    var showsLevelDialogue: Bool {
        isVideo && selection != nil && hasMultipleClipShots
    }

    /// Why Level Dialogue is disabled, or `nil` when it can run.
    var levelDialogueDisabledReason: String? {
        if !hasActiveProject { return "Open or start a project first" }
        guard selection != nil, isVideo else { return "Needs a selected video clip" }
        guard sourceDurationTime.isNumeric, sourceDurationTime > .zero, duration > 0 else {
            return "Wait for the clip to finish loading."
        }
        if previewLoadFailed { return "This clip could not be prepared for playback." }
        if !hasAudioTrack { return SingleClipShotNaming.noAudioShotVolumeDisabledReason }
        if grade.audio.removed { return SingleClipShotNaming.removedAudioShotVolumeDisabledReason }
        if !showsLevelDialogue { return "Split the clip into at least two shots first." }
        let audibleShots = timelineSegments.filter { $0.kind == .clip && $0.audioMode != .mute }
        if audibleShots.count < 2 { return "Needs at least two shots with sound." }
        if isLevellingDialogue { return "Levelling dialogue…" }
        return nil
    }

    /// Measures speech loudness per shot off the main actor and sets shot volumes in one undoable edit.
    func levelDialogue() {
        if let reason = levelDialogueDisabledReason {
            reportDialogueLevel(reason)
            return
        }
        guard let source = selection else { return }
        guard let fingerprint = SourceFingerprint(source) else {
            report(
                FailureText(
                    doing: "level the dialogue",
                    unaffected: "Shot volumes are unchanged.",
                    reason: "The video file is missing or unreadable."
                )
            )
            return
        }

        let capturedTimeline = grade.timeline
        let capturedTakes = grade.audio.measuredVoiceReplacements
        let name = source.itemName
        let runtime = DialogueLevelRegistry.runtime(for: self)
        runtime.clear(cancelJob: true)
        runtime.requestID &+= 1
        let request = runtime.requestID
        runtime.isRunning = true
        runtime.activeSource = source
        status = "Levelling dialogue in \(name)…"
        objectWillChange.send()

        runtime.delayedJob = jobs.startDelayed(
            after: .milliseconds(500),
            "Level Dialogue",
            kind: .media,
            detail: name,
            isStillValid: { [weak self] in
                guard let self, let current = DialogueLevelRegistry.existing(for: self) else { return false }
                return self.selection == source && current.requestID == request && current.isRunning
            },
            cancellation: { [weak self] in
                self?.cancelDialogueLevelling()
            }
        )

        let task = Task { [weak self] in
            let outcome: Result<DialogueLevelling.Result, Error>
            do {
                let measured = try await DialogueLevelling.analyze(
                    url: source,
                    timeline: capturedTimeline,
                    voiceReplacements: capturedTakes,
                    onProgress: { [weak self] completed, total in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.updateDialogueLevellingProgress(
                                request: request,
                                source: source,
                                capturedTimeline: capturedTimeline,
                                name: name,
                                completed: completed,
                                total: total
                            )
                        }
                    }
                )
                outcome = .success(measured)
            } catch {
                outcome = .failure(error)
            }
            guard let self,
                  let current = DialogueLevelRegistry.existing(for: self),
                  current.requestID == request,
                  !Task.isCancelled else { return }
            self.finishDialogueLevelling(
                outcome,
                source: source,
                fingerprint: fingerprint,
                capturedTimeline: capturedTimeline,
                capturedTakes: capturedTakes
            )
        }
        runtime.task = task
        teardownBag.track("dialogueLevelTask", task: task)
    }

    /// Cancels an in-progress dialogue levelling measurement without changing any shot volumes.
    func cancelDialogueLevelling(detail: String = "Stopped. Shot volumes are unchanged.") {
        guard let runtime = DialogueLevelRegistry.existing(for: self), runtime.isRunning else { return }
        runtime.clear(cancelJob: true, detail: detail)
        teardownBag.track("dialogueLevelTask", task: nil)
        objectWillChange.send()
        reportDialogueLevel("Dialogue levelling stopped.")
    }

    // MARK: - Private helpers

    private func updateDialogueLevellingProgress(
        request: UInt64,
        source: URL,
        capturedTimeline: TimelineEdits,
        name: String,
        completed: Int,
        total: Int
    ) {
        guard let runtime = DialogueLevelRegistry.existing(for: self),
              runtime.requestID == request,
              runtime.isRunning else { return }
        if selection != source || grade.timeline != capturedTimeline {
            runtime.clear(cancelJob: true, detail: "Stopped because the clip or timeline changed.")
            teardownBag.track("dialogueLevelTask", task: nil)
            objectWillChange.send()
            reportDialogueLevelOvertaken(source: source)
            return
        }
        runtime.completedShots = completed
        runtime.totalShots = total
        let detail = total > 0 ? "Shot \(min(completed + 1, total)) of \(total)" : name
        runtime.delayedJob?.update(detail: detail, completed: completed, total: total)
        status = total > 0
            ? "Levelling dialogue (\(completed) of \(total) shots)…"
            : "Levelling dialogue in \(name)…"
        objectWillChange.send()
    }

    private func finishDialogueLevelling(
        _ outcome: Result<DialogueLevelling.Result, Error>,
        source: URL,
        fingerprint: SourceFingerprint,
        capturedTimeline: TimelineEdits,
        capturedTakes: [VoiceReplacement]
    ) {
        let runtime = DialogueLevelRegistry.existing(for: self)
        let job = runtime?.delayedJob
        runtime?.delayedJob = nil
        runtime?.task = nil
        runtime?.isRunning = false
        runtime?.activeSource = nil
        runtime?.completedShots = 0
        runtime?.totalShots = 0
        teardownBag.track("dialogueLevelTask", task: nil)
        objectWillChange.send()

        let result: DialogueLevelling.Result
        switch outcome {
        case .failure(let error):
            if case AudioTrackSelection.SelectionError.ambiguous(_, _) = error {
                report(
                    FailureText(
                        doing: "level the dialogue",
                        unaffected: "Shot volumes are unchanged.",
                        reason: "This clip has more than one audio track to choose from."
                    ),
                    delayed: job
                )
            } else {
                report(
                    error,
                    doing: "level the dialogue",
                    unaffected: "Shot volumes are unchanged.",
                    delayed: job
                )
            }
            return
        case .success(let value):
            succeeded(doing: "level the dialogue")
            result = value
        }

        guard selection == source,
              grade.timeline == capturedTimeline,
              grade.audio.measuredVoiceReplacements == capturedTakes else {
            job?.cancel(detail: "Stopped because the clip or timeline changed.")
            reportDialogueLevelOvertaken(source: source)
            return
        }

        guard SourceFingerprint(source) == fingerprint else {
            job?.finish(state: .failed, detail: "The video changed on disk.")
            reportDialogueLevel("The video changed on disk while measuring speech. Try again.")
            return
        }

        let summary = result.summaryMessage
        guard result.hasChanges else {
            job?.finish(detail: "No changes")
            reportDialogueLevel(summary)
            return
        }

        var next = grade
        let updated = result.apply(to: &next.timeline, sourceDuration: sourceDurationTime)
        guard updated > 0, next.timeline != grade.timeline else {
            job?.finish(detail: "No changes")
            reportDialogueLevel(summary)
            return
        }

        edit("Level Dialogue", scope: .timeline, grade: next)
        job?.finish(detail: summary)
        reportDialogueLevel(summary)
    }

    /// Playing, scrubbing and picking a shot are fine while measuring; only an edit to the timeline stops it.
    private func reportDialogueLevelOvertaken(source: URL) {
        guard selection == source else { return }
        reportDialogueLevel("Dialogue wasn’t levelled because the clip changed meanwhile. Try again.")
    }

    private func reportDialogueLevel(_ message: String) {
        status = message
        luttyAnnounce(message)
    }
}
