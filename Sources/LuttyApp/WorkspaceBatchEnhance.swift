import Foundation
import LuttyCore
import SwiftUI

// One-press Enhance for the selection (Plans/90-one-press-enhance.md, stage 2; Plans/55). Batch's Apply section
// runs it. It runs the same core runner as the Enhance control on every selected file, including files a filter hides,
// one source at a time, then commits every change as one undoable "Enhance Selection" edit. Nothing is written
// until every source has been analysed and rechecked, so Cancel, a selection change or a changed file leaves every
// edit as it was.

/// What Batch's Apply section shows for Enhance.
struct BatchEnhanceState {
    var running = false
    /// True once a run has taken over 500 ms, so quick runs never flash a progress bar.
    var showsProgress = false
    var done = 0
    var total = 0
    /// The last run's outcome, kept until the next run starts.
    var summary: String?
}

/// One selected file as captured when Enhance was pressed.
private struct BatchEnhanceTarget: Sendable {
    let url: URL
    let grade: Grade
    let fingerprint: UnifyFileFingerprint?
    let steps: [EnhanceStep]
    /// The file's saved Frame and Audio opt-outs, which apply with or without a session receipt.
    let declined: Set<EnhanceStep>
    /// The current file had an open crop draft, so its framing is left alone.
    let keepFraming: Bool
    let loudnessTarget: AudioEdits.LoudnessTarget
}

private enum BatchEnhanceItem: Sendable {
    case analysed(BatchEnhanceTarget, UnifyFileFingerprint, EnhanceResult)
    case unavailable(URL, String)
    case changed(URL)
}

@MainActor
extension Workspace {
    /// Why Batch Enhance cannot start now. Nil means it can.
    var batchEnhanceUnavailableReason: String? {
        if batchSelection.isEmpty { return "Select photos or videos first." }
        if automation.running { return "Wait for the running workflow to finish." }
        if EnhancePreferences.steps(video: false).isEmpty && EnhancePreferences.steps(video: true).isEmpty {
            return "Choose at least one correction in Settings › Editing › Enhance."
        }
        return nil
    }

    /// Runs the ticked Enhance steps on every selected file and commits the result as one edit.
    func enhanceBatch() {
        if let reason = batchEnhanceUnavailableReason {
            batchEnhance.summary = reason
            status = reason
            return
        }
        stopBatchEnhance(announce: false)
        let request = batchEnhanceRequest
        let members = batchSelection
        let stillSteps = EnhancePreferences.steps(video: false)
        let videoSteps = EnhancePreferences.steps(video: true)
        let automaticLoudness = ProductionExport.defaultLoudnessTarget(forPreset: effectiveBatchVideoPresetID)
        let ordered = media.filter { members.contains($0) }
        let selected = ordered.compactMap { url -> (URL, [EnhanceStep])? in
            let steps = GradeEngine.isVideo(url) ? videoSteps : stillSteps
            return steps.isEmpty ? nil : (url, steps)
        }
        batchEnhance = BatchEnhanceState(running: true, done: 0, total: selected.count)
        status = "Enhancing \(selected.count) selected files…"
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, self.batchEnhanceRequest == request, self.batchEnhance.running else { return }
            self.batchEnhance.showsProgress = true
        }

        // Capture revisions before the camera tag read so later replacements cannot inherit a result.
        let revisions = Dictionary(uniqueKeysWithValues: selected.compactMap { url, _ in
            UnifyFileFingerprint.resolved(url).map { (url, $0) }
        })
        let begin: @MainActor () -> Void = { [weak self] in
            guard let self, self.batchEnhanceRequest == request else { return }
            let targets = selected.map { url, steps in
                BatchEnhanceTarget(url: url, grade: self.resolvedGrade(for: url), fingerprint: revisions[url],
                                   steps: steps, declined: self.enhanceDeclined(for: url),
                                   keepFraming: url == self.selection && self.pictureDraftInProgress,
                                   loudnessTarget: automaticLoudness)
            }
            self.analyseBatchEnhance(targets, request: request, members: members,
                                     noSteps: ordered.count - selected.count, outsideFolder: members.count - ordered.count)
        }
        // A clip that was never opened follows its camera's tag, as in export.
        if whenCameraTagsKnown(selected.map(\.0), begin) { begin() }
    }

    private func analyseBatchEnhance(_ targets: [BatchEnhanceTarget], request: Int, members: Set<URL>,
                                     noSteps: Int, outsideFolder: Int) {
        let engine = previewEngine
        batchEnhanceTask = Task { [weak self] in
            var items: [BatchEnhanceItem] = []
            for target in targets {
                let item: BatchEnhanceItem
                do {
                    item = try await BatchEnhanceAnalysis.analyse(target, engine: engine)
                } catch {
                    guard let self, self.batchEnhanceRequest == request, !Task.isCancelled else { return }
                    self.finishBatchEnhance("Enhance stopped before applying any edits.")
                    return
                }
                guard let self, self.batchEnhanceRequest == request, !Task.isCancelled else { return }
                guard self.batchSelection == members else {
                    self.finishBatchEnhance("The selection changed, so Enhance stopped. Nothing was changed.")
                    return
                }
                items.append(item)
                self.batchEnhance.done = items.count
            }
            guard let self, self.batchEnhanceRequest == request, !Task.isCancelled else { return }
            self.commitBatchEnhance(items, members: members, noSteps: noSteps, outsideFolder: outsideFolder)
        }
    }

    /// Stops a running Batch Enhance. Nothing has been written yet, so every edit stays as it was.
    func cancelBatchEnhance() { stopBatchEnhance(announce: true) }

    func batchEnhanceMembershipChanged() {
        stopBatchEnhance(announce: false)
        finishBatchEnhance("The selection changed. Enhance stopped before applying any edits.")
    }

    private func stopBatchEnhance(announce: Bool) {
        let wasRunning = batchEnhance.running
        batchEnhanceTask?.cancel()
        batchEnhanceTask = nil
        batchEnhanceRequest += 1
        if wasRunning {
            if announce {
                finishBatchEnhance("Enhance stopped. Nothing was changed.")
            } else {
                batchEnhance.running = false
            }
        }
    }

    private func finishBatchEnhance(_ summary: String) {
        batchEnhanceTask = nil
        batchEnhance.running = false
        batchEnhance.showsProgress = false
        batchEnhance.summary = summary
        status = summary
        AccessibilityNotification.Announcement(summary).post()
    }

    private func commitBatchEnhance(_ items: [BatchEnhanceItem], members: Set<URL>, noSteps: Int, outsideFolder: Int) {
        guard batchSelection == members else {
            finishBatchEnhance("The selection changed, so Enhance stopped. Nothing was changed.")
            return
        }
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        var receipts: [EnhanceReceipt] = []
        var applied: [EnhanceStep: Int] = [:]
        var unchanged = 0, keptNewer = 0
        var reopenCrop = false
        var recording: EnhanceRecording?
        var unavailable: [String] = []
        for item in items {
            guard case let .analysed(target, fingerprint, result) = item else {
                if case let .unavailable(url, reason) = item {
                    unavailable.append("\(url.lastPathComponent) (\(reason))")
                }
                continue
            }
            let url = target.url
            let current = resolvedGrade(for: url)
            let excluded = target.declined.symmetricDifference(enhanceDeclined(for: url))
            let applying = result.applying(to: current, excluding: excluded)
            var next = applying.grade
            let outcomes = applying.outcomes
            // The current file's crop draft is the user's work in progress, even if it was opened during the run.
            let keepFraming = target.keepFraming || (url == selection && pictureDraftInProgress)
            if keepFraming {
                for field in EnhanceField.changed(for: .frame, from: current, to: next) { field.copy(&next, current) }
            }
            let change = EditHistoryChange(media: url, before: current, after: next)
            guard change.inferredScope != nil else {
                if outcomes.count < result.outcomes.count {
                    keptNewer += 1
                } else if let first = outcomes.first, outcomes.allSatisfy({ $0.state == .unavailable }) {
                    unavailable.append("\(url.lastPathComponent) (\(first.summary))")
                } else {
                    unchanged += 1
                }
                continue
            }
            if outcomes.count < result.outcomes.count { keptNewer += 1 }
            if url == selection, cropEditing, !keepFraming,
               !EnhanceField.changed(for: .frame, from: current, to: next).isEmpty {
                reopenCrop = true
            }
            changes.append(change)
            grades[url] = next
            if automation.recordingAsset == url {
                let steps = outcomes.filter {
                    ($0.state == .applied || $0.state == .ok) && ($0.step != .frame || !keepFraming)
                }.map(\.step)
                if !steps.isEmpty { recording = .run(steps, target.loudnessTarget) }
            }

            let previous = enhanceReceipts[url].flatMap { $0.fingerprint == fingerprint ? $0 : nil }
            var receipt = EnhanceReceipt(asset: url, fingerprint: fingerprint, chips: [])
            for outcome in outcomes where outcome.state != .unavailable {
                let fields = EnhanceField.changed(for: outcome.step, from: current, to: next)
                var chip = EnhanceChip(step: outcome.step, state: outcome.state == .off ? .off : .ok,
                                       summary: outcome.summary)
                if outcome.step == .frame, keepFraming {
                    chip.state = .kept
                    chip.summary = "Kept your crop draft"
                } else if !fields.isEmpty {
                    chip.state = .applied
                    applied[outcome.step, default: 0] += 1
                    receipt.before[outcome.step] = current
                    receipt.after[outcome.step] = next
                    receipt.fields[outcome.step] = fields.map(\.name)
                } else if let previous, let prior = previous.chips.first(where: { $0.step == outcome.step }),
                          let names = previous.fields[outcome.step], !names.isEmpty {
                    // Already on from an earlier Enhance: keep that run's toggle values.
                    chip = prior
                    receipt.before[outcome.step] = previous.before[outcome.step]
                    receipt.after[outcome.step] = previous.after[outcome.step]
                    receipt.fields[outcome.step] = names
                }
                receipt.chips.append(chip)
            }
            receipts.append(receipt)
        }

        let folder = Set(media)
        let changedSources = items.compactMap { item -> String? in
            switch item {
            case .analysed(let target, let fingerprint, _):
                let unchanged = folder.contains(target.url) && UnifyFileFingerprint.resolved(target.url) == fingerprint
                return unchanged ? nil : target.url.lastPathComponent
            case .changed(let url):
                return url.lastPathComponent
            case .unavailable:
                return nil
            }
        }
        guard changedSources.isEmpty else {
            finishBatchEnhance("Enhance stopped before applying edits. \(Self.listing(changedSources)) changed on disk "
                + "or left the folder during the run.")
            return
        }

        if !changes.isEmpty {
            if reopenCrop { cancelCrop() }
            applyGradeChanges(changes, grades: grades, label: "Enhance Selection", scope: .batch, enhance: recording)
            if reopenCrop, page == .picture { beginCrop() }
            for receipt in receipts { enhanceReceipts[receipt.asset] = receipt }
            // Receipts are a session convenience; keep the store bounded, as the Enhance control does.
            while enhanceReceipts.count > 64,
                  let stale = enhanceReceipts.keys.first(where: { $0 != selection && grades[$0] == nil })
                    ?? enhanceReceipts.keys.first(where: { $0 != selection }) {
                enhanceReceipts[stale] = nil
            }
        }

        let total = members.count
        var parts: [String] = []
        if changes.isEmpty {
            parts.append("Enhance changed nothing in the \(total) selected \(total == 1 ? "file" : "files").")
        } else {
            let steps = EnhanceStep.allCases.compactMap { step in applied[step].map { "\(step.barTitle) \($0)" } }
            parts.append("Enhanced \(changes.count) of \(total) selected files (\(steps.joined(separator: ", "))). "
                + "Undo restores them all.")
        }
        if unchanged > 0 { parts.append("\(unchanged) already looked fine or had those steps off.") }
        if keptNewer > 0 { parts.append("\(keptNewer) kept settings edited during the run.") }
        if noSteps > 0 { parts.append("\(noSteps) skipped with no steps ticked for that kind of file.") }
        if outsideFolder > 0 { parts.append("\(outsideFolder) not in the open folder.") }
        if !unavailable.isEmpty { parts.append("Unavailable: \(Self.listing(unavailable)).") }
        finishBatchEnhance(parts.joined(separator: " "))
        // The Batch tutorial's Apply step. A run that finds the samples already enhanced still counts, so a
        // repeated tutorial is never stuck.
        if tutorials.includesTutorialSamples(members) { tutorials.perform(.apply) }
    }

    private static func listing(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) and \(names.count - 3) more" : shown
    }
}

/// Analyses one selected file off the main actor with the Enhance control's runner.
private enum BatchEnhanceAnalysis {
    static func analyse(_ target: BatchEnhanceTarget, engine: GradeEngine) async throws -> BatchEnhanceItem {
        try Task.checkCancellation()
        guard let fingerprint = target.fingerprint else { return .unavailable(target.url, "missing or unreadable") }
        guard UnifyFileFingerprint.resolved(target.url) == fingerprint else { return .changed(target.url) }
        guard FileManager.default.isReadableFile(atPath: target.url.path) else {
            return .unavailable(target.url, "unreadable")
        }
        var declined = target.declined
        if target.keepFraming { declined.insert(.frame) }
        do {
            let result = try await EnhanceAnalysis.run(target.grade, source: target.url, steps: target.steps,
                                                       declined: declined, loudnessTarget: target.loudnessTarget,
                                                       engine: engine)
            return .analysed(target, fingerprint, result)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .unavailable(target.url, error.localizedDescription)
        }
    }
}
