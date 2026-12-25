import Foundation
import LuttyCore
import SwiftUI
import LuttyUnify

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
    /// The file's saved per-step opt-outs, which apply with or without a session receipt.
    let declined: Set<EnhanceStep>
    /// The current file had an open crop draft, so its horizon levelling is left alone.
    let keepFraming: Bool
    let loudnessTarget: AudioEdits.LoudnessTarget
    let styleAutoMethod: StyleAutoMethod
}

private enum BatchEnhanceItem: Sendable {
    case analysed(BatchEnhanceTarget, UnifyFileFingerprint, EnhanceResult)
    case unavailable(URL, String)
    case changed(URL)
}

@MainActor
extension Workspace {
    /// Ordered target files for the active Batch Target Scope (`Selected`, `Five-star`, or `Shown`, Plan 116 §2.1).
    var batchTargetURLs: [URL] {
        switch batchTargetScope {
        case .selected:
            return LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: pictures)
        case .picked:
            return pickedMedia
        case .shown:
            return visibleMedia
        }
    }

    /// Why Batch Enhance cannot start now. Nil means it can.
    var batchEnhanceUnavailableReason: String? {
        if batchTargetURLs.isEmpty {
            switch batchTargetScope {
            case .selected: return "Select photos or videos first."
            case .picked: return "Give files five stars first."
            case .shown: return "No shown files to enhance."
            }
        }
        return batchEnhanceBlockedReason
    }

    private var batchEnhanceBlockedReason: String? {
        if automation.running { return "Wait for the running workflow to finish." }
        if EnhancePreferences.steps(video: false).isEmpty && EnhancePreferences.steps(video: true).isEmpty {
            return "Choose at least one correction in Settings › Editing › Enhance."
        }
        return nil
    }

    /// Runs the ticked Enhance steps on every file in the active Batch target scope and commits the result as one edit.
    /// With `files`, runs on those instead, whatever the scope and selection are now or become.
    func enhanceBatch(files: [URL]? = nil) {
        if let reason = files == nil ? batchEnhanceUnavailableReason : batchEnhanceBlockedReason {
            batchEnhance.summary = reason
            status = reason
            return
        }
        stopBatchEnhance(announce: false)
        let request = batchEnhanceRequest
        batchEnhanceFiles = files
        let ordered = batchEnhanceRunFiles
        let members = Set(ordered)
        let stillSteps = EnhancePreferences.steps(video: false)
        let videoSteps = EnhancePreferences.steps(video: true)
        let automaticLoudness = ProductionExport.defaultLoudnessTarget(forPreset: effectiveBatchVideoPresetID)
        let selected = ordered.compactMap { url -> (URL, [EnhanceStep])? in
            let steps = GradeEngine.isVideo(url) ? videoSteps : stillSteps
            return steps.isEmpty ? nil : (url, steps)
        }
        batchEnhance = BatchEnhanceState(running: true, done: 0, total: selected.count)
        status = "Enhancing \(selected.count) \(selected.count == 1 ? "file" : "files")…"
        teardownBag.replace(
            "batchEnhanceProgressDelay",
            task: BackgroundJobs.scheduleDelayed(after: .milliseconds(500)) { [weak self] in
                guard let self, self.batchEnhanceRequest == request, self.batchEnhance.running else { return }
                self.batchEnhance.showsProgress = true
            }
        )

        // Capture revisions before the camera tag read so later replacements cannot inherit a result.
        let revisions = Dictionary(uniqueKeysWithValues: selected.compactMap { url, _ in
            UnifyFileFingerprint.resolved(url).map { (url, $0) }
        })
        let styleMethod = LuttySettings.shared.styleAutoMethod
        let begin: @MainActor () -> Void = { [weak self] in
            guard let self, self.batchEnhanceRequest == request else { return }
            let targets = selected.map { url, steps in
                BatchEnhanceTarget(url: url, grade: self.resolvedGrade(for: url), fingerprint: revisions[url],
                                   steps: steps, declined: self.enhanceDeclined(for: url),
                                   keepFraming: url == self.selection && self.pictureDraftInProgress,
                                   loudnessTarget: automaticLoudness,
                                   styleAutoMethod: styleMethod)
            }
            self.analyseBatchEnhance(targets, request: request, members: members,
                                     noSteps: ordered.count - selected.count, outsideFolder: 0)
        }
        // A clip that was never opened follows its camera's tag, as in export.
        if whenCameraTagsKnown(selected.map(\.0), begin) { begin() }
    }

    /// Enhances `files` and waits for it. True once the result is applied, so an export can follow it.
    func enhanceBatchAndWait(files: [URL]) async -> Bool {
        let earlier = batchEnhanceRequest
        enhanceBatch(files: files)
        let request = batchEnhanceRequest
        // It said why it couldn't start.
        guard request != earlier else { return false }
        while batchEnhance.running, batchEnhanceRequest == request {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return batchEnhanceAppliedRequest == request
    }

    /// What the run started with, which must still be its files when it finishes.
    private var batchEnhanceRunFiles: [URL] { batchEnhanceFiles ?? batchTargetURLs }

    private func analyseBatchEnhance(_ targets: [BatchEnhanceTarget], request: Int, members: Set<URL>,
                                     noSteps: Int, outsideFolder: Int) {
        let engine = previewEngine
        batchEnhanceTask = Task { [weak self] in
            let autoBiasEntries = await Task.detached(priority: .userInitiated) {
                (try? AutoBiasStore.shared.entries()) ?? []
            }.value
            var items: [BatchEnhanceItem] = []
            for target in targets {
                let item: BatchEnhanceItem
                do {
                    item = try await BatchEnhanceAnalysis.analyse(
                        target,
                        autoBiasEntries: autoBiasEntries,
                        engine: engine
                    )
                } catch {
                    guard let self, self.batchEnhanceRequest == request, !Task.isCancelled else { return }
                    self.finishBatchEnhance("Enhance stopped before applying any edits.")
                    return
                }
                guard let self, self.batchEnhanceRequest == request, !Task.isCancelled else { return }
                guard Set(self.batchEnhanceRunFiles) == members else {
                    self.finishBatchEnhance("The target files changed, so Enhance stopped. Nothing was changed.")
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
        // A run on files of its own doesn't follow the selection.
        guard batchEnhanceFiles == nil else { return }
        stopBatchEnhance(announce: false)
        finishBatchEnhance("The selection changed. Enhance stopped before applying any edits.")
    }

    private func stopBatchEnhance(announce: Bool) {
        let wasRunning = batchEnhance.running
        teardownBag.cancel("batchEnhanceProgressDelay")
        batchEnhanceTask?.cancel()
        batchEnhanceTask = nil
        batchEnhanceRequest += 1
        if wasRunning {
            if announce {
                finishBatchEnhance("Cancelled — no files changed")
                lastCommandNotice = "Cancelled — no files changed"
            } else {
                batchEnhance.running = false
            }
        }
    }

    private func finishBatchEnhance(_ summary: String) {
        teardownBag.cancel("batchEnhanceProgressDelay")
        batchEnhanceTask = nil
        batchEnhance.running = false
        batchEnhance.showsProgress = false
        batchEnhance.summary = summary
        status = summary
        luttyAnnounce(summary)
    }

    private func commitBatchEnhance(_ items: [BatchEnhanceItem], members: Set<URL>, noSteps: Int, outsideFolder: Int) {
        guard Set(batchEnhanceRunFiles) == members else {
            finishBatchEnhance("The target files changed, so Enhance stopped. Nothing was changed.")
            return
        }
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        var enhanceBaselines: [(url: URL, result: EnhanceResult, outcomes: [EnhanceOutcome], grade: Grade)] = []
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
                for field in EnhanceField.changed(for: .level, from: current, to: next) { field.copy(&next, current) }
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
               !EnhanceField.changed(for: .level, from: current, to: next).isEmpty {
                reopenCrop = true
            }
            changes.append(change)
            grades[url] = next
            enhanceBaselines.append((url: url, result: result, outcomes: outcomes, grade: next))
            if automation.recordingAsset == url {
                let steps = outcomes.filter {
                    ($0.state == .applied || $0.state == .ok) && ($0.step != .level || !keepFraming)
                }.map(\.step)
                if !steps.isEmpty { recording = .run(steps, target.loudnessTarget) }
            }

            let previous = enhanceReceipts[url].flatMap { $0.fingerprint == fingerprint ? $0 : nil }
            var receipt = EnhanceReceipt(asset: url, fingerprint: fingerprint, chips: [])
            for outcome in outcomes where outcome.state != .unavailable {
                let fields = EnhanceField.changed(for: outcome.step, from: current, to: next)
                var chip = EnhanceChip(step: outcome.step, state: outcome.state == .off ? .off : .ok,
                                       summary: outcome.summary)
                if outcome.step == .level, keepFraming {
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
            for entry in enhanceBaselines {
                recordEnhancePersonalAutoBaseline(
                    result: entry.result,
                    acceptedOutcomes: entry.outcomes,
                    nextGrade: entry.grade,
                    asset: entry.url,
                    countsForSuggestions: false
                )
            }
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
            let made = steps.isEmpty ? "remembered tweaks" : steps.joined(separator: ", ")
            parts.append("Enhanced \(changes.count) of \(total) selected files (\(made)). "
                + "Undo restores them all.")
        }
        if unchanged > 0 { parts.append("\(unchanged) already looked fine or had those steps off.") }
        if keptNewer > 0 { parts.append("\(keptNewer) kept settings edited during the run.") }
        if noSteps > 0 { parts.append("\(noSteps) skipped with no steps ticked for that kind of file.") }
        if outsideFolder > 0 { parts.append("\(outsideFolder) not in the open folder.") }
        if !unavailable.isEmpty { parts.append("Unavailable: \(Self.listing(unavailable)).") }
        batchEnhanceAppliedRequest = batchEnhanceRequest
        finishBatchEnhance(parts.joined(separator: " "))
        // The Batch tutorial's Apply step. A run that finds the samples already enhanced still counts, so a
        // repeated tutorial is never stuck.
        if tutorials.includesTutorialSamples(members) { tutorials.perform(.apply) }
    }

    private static func listing(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) and \(names.count - 3) more" : shown
    }

    // MARK: - Plan 74 Batch Apply Session, Eligible Counts & Cancel (`UX-286`)

    /// Honest eligible count and skip details for the active Batch Apply kind (`UX-286`).
    struct BatchApplyTargetSummary: Equatable {
        let eligible: [URL]
        let skippedCount: Int
        let skipSummary: String?
        let tooltipNote: String?
        let hiddenCount: Int

        var eligibleCount: Int { eligible.count }
    }

    func batchApplyTargetSummary(for kind: BatchApplyKind, targets: [URL]) -> BatchApplyTargetSummary {
        let hidden = hiddenSelectionCount
        guard !targets.isEmpty else {
            return BatchApplyTargetSummary(eligible: [], skippedCount: 0, skipSummary: nil, tooltipNote: nil, hiddenCount: 0)
        }
        switch kind {
        case .enhance:
            let stillSteps = EnhancePreferences.steps(video: false)
            let videoSteps = EnhancePreferences.steps(video: true)
            let eligible = targets.filter { !(GradeEngine.isVideo($0) ? videoSteps : stillSteps).isEmpty }
            let skipped = targets.count - eligible.count
            let skipSummary: String? = if skipped > 0 {
                stillSteps.isEmpty
                    ? "\(skipped) \(skipped == 1 ? "still" : "stills") skipped"
                    : "\(skipped) \(skipped == 1 ? "video" : "videos") skipped"
            } else { nil }
            return BatchApplyTargetSummary(eligible: eligible, skippedCount: skipped, skipSummary: skipSummary, tooltipNote: nil, hiddenCount: hidden)

        case .copiedEdits:
            if case let .success(copy) = EditClipboard.shared.load() {
                let sourceURL = copy.sourceURL?.standardizedFileURL
                let groups = batchCopiedEditGroups.intersection(copy.recipe.groups)
                let audioOnly = !groups.isEmpty && groups == [.audio]
                var skippedSource = false
                var skippedStills = 0
                var eligible: [URL] = []
                for url in targets {
                    if let sourceURL, url.standardizedFileURL == sourceURL {
                        skippedSource = true
                        continue
                    }
                    if audioOnly && !GradeEngine.isVideo(url) {
                        skippedStills += 1
                        continue
                    }
                    eligible.append(url)
                }
                let skipped = targets.count - eligible.count
                var notes: [String] = []
                if skippedSource { notes.append("source skipped") }
                if skippedStills > 0 { notes.append("\(skippedStills) \(skippedStills == 1 ? "still" : "stills") skipped") }
                let noteText = notes.isEmpty ? nil : "(\(notes.joined(separator: ", ")))"
                let skipSummary = skippedStills > 0 ? "\(skippedStills) \(skippedStills == 1 ? "still" : "stills") skipped" : nil
                return BatchApplyTargetSummary(eligible: eligible, skippedCount: skipped, skipSummary: skipSummary, tooltipNote: noteText, hiddenCount: hidden)
            }
            return BatchApplyTargetSummary(eligible: targets, skippedCount: 0, skipSummary: nil, tooltipNote: nil, hiddenCount: hidden)

        case .recipe:
            let groups = workflow.batchRecipeGroups
            let audioOnly = !groups.isEmpty && groups == [.audio]
            if audioOnly {
                let eligible = targets.filter(GradeEngine.isVideo)
                let skipped = targets.count - eligible.count
                let skipSummary = skipped > 0 ? "\(skipped) \(skipped == 1 ? "still" : "stills") skipped" : nil
                return BatchApplyTargetSummary(eligible: eligible, skippedCount: skipped, skipSummary: skipSummary, tooltipNote: skipSummary.map { "(\($0))" }, hiddenCount: hidden)
            }
            return BatchApplyTargetSummary(eligible: targets, skippedCount: 0, skipSummary: nil, tooltipNote: nil, hiddenCount: hidden)

        case .match:
            switch batchMatchSubMode {
            case .colour:
                let active = selection?.standardizedFileURL
                let eligible = active.map { ref in targets.filter { $0.standardizedFileURL != ref } } ?? []
                let skipped = targets.count - eligible.count
                return BatchApplyTargetSummary(eligible: eligible, skippedCount: skipped, skipSummary: nil, tooltipNote: nil, hiddenCount: hidden)
            case .audio:
                let eligible = targets.filter(GradeEngine.isVideo)
                let skipped = targets.count - eligible.count
                let skipSummary = skipped > 0 ? "\(skipped) \(skipped == 1 ? "photo" : "photos") skipped" : nil
                return BatchApplyTargetSummary(eligible: eligible, skippedCount: skipped, skipSummary: skipSummary, tooltipNote: skipSummary.map { "(\($0))" }, hiddenCount: hidden)
            }
        }
    }

    /// True while any Batch Apply operation (Enhance, Copied Edits, Recipe, or Match) is running.
    var isAnyBatchApplyRunning: Bool {
        batchEnhance.running || automation.running || BatchApplySessionStore.shared.running
            || (batchApplyKind == .match && shotMatchState.isRunning)
    }

    /// Starts the chosen Batch Apply operation with in-place progress and Cancel (`UX-286`, Plan 116 §2.1).
    func runBatchApply(kind: BatchApplyKind, targets: [URL]) {
        let summary = batchApplyTargetSummary(for: kind, targets: targets)
        guard !summary.eligible.isEmpty else { return }
        switch kind {
        case .enhance:
            enhanceBatch()
        case .copiedEdits:
            runCancellableBatchCopiedEdits(targets: summary.eligible)
        case .recipe:
            guard let recipe = workflow.batchRecipe else { return }
            runCancellableBatchRecipe(
                recipe,
                groups: workflow.batchRecipeGroups,
                targets: summary.eligible,
                autoFocusDepthForeground: workflow.batchAutoFocusDepth,
                objectMaskHandling: workflow.batchObjectMaskHandling
            )
        case .match:
            switch batchMatchSubMode {
            case .colour:
                guard let active = selection else { return }
                matchSelectedMedia(to: .file(url: active), targets: Set(targets))
            case .audio:
                BatchApplySessionStore.shared.requestOpenAudioMatch()
            }
        }
    }

    /// Cancels whichever Batch Apply operation is running, committing zero edits and posting the UXP-6 notice (`UX-286`).
    func cancelActiveBatchApply() {
        if batchEnhance.running {
            cancelBatchEnhance()
            return
        }
        if shotMatchState.isRunning {
            cancelShotMatch()
            return
        }
        let session = BatchApplySessionStore.shared
        if session.running {
            session.cancelActive()
            lastCommandNotice = "Cancelled — no files changed"
            status = "Cancelled — no files changed"
            luttyAnnounce("Cancelled — no files changed")
            return
        }
        if automation.running {
            if let activeJob = jobs.entries.first(where: { $0.kind == .automation && $0.state.isInFlight }) {
                jobs.cancel(activeJob.id)
            }
            lastCommandNotice = "Cancelled — no files changed"
            status = "Cancelled — no files changed"
            luttyAnnounce("Cancelled — no files changed")
        }
    }

    /// Clears a stale `batchWorkflowID` when that workflow was re-saved containing only Unify steps (`UX-286`).
    func validateBatchWorkflowChoice() {
        guard let selectedID = automation.batchWorkflowID else { return }
        guard let savedWorkflow = automation.saved.first(where: { $0.id == selectedID }) else { return }
        if !savedWorkflow.runsOnFiles {
            let name = savedWorkflow.name
            automation.batchWorkflowID = nil
            BatchApplySessionStore.shared.staleUnifyWorkflowNotice = "\"\(name)\" now has only Reel steps. Choose another workflow."
        }
    }

    /// Resolves source-specific `.object` smart mask layers during Batch Recipe or Workflow apply so
    /// object tracks are never copied between files (Plan 15 Stage 4).
    /// When `originalLayers` is provided (Workflow replay), only object layers introduced or changed
    /// by the workflow are transformed, leaving any pre-existing target object layers untouched.
    nonisolated static func applyBatchObjectMaskHandling(
        _ handling: BatchObjectMaskHandling,
        to layers: inout [StyleLayerDecision],
        originalLayers: [StyleLayerDecision]? = nil
    ) {
        let originalsByID: [UUID: StyleLayerDecision]? = originalLayers.map {
            Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        var updated: [StyleLayerDecision] = []
        updated.reserveCapacity(layers.count)
        for var layer in layers {
            let isObjectLayer = layer.mask == .smart && layer.smartMask?.kind == .object
            guard isObjectLayer else {
                updated.append(layer)
                continue
            }
            if let originalsByID, let prior = originalsByID[layer.id],
               prior.mask == .smart && prior.smartMask == layer.smartMask {
                updated.append(layer)
                continue
            }
            switch handling {
            case .skipLayer:
                if let prior = originalsByID?[layer.id],
                   !(prior.mask == .smart && prior.smartMask?.kind == .object) {
                    layer.mask = prior.mask
                    layer.smartMask = prior.smartMask
                    updated.append(layer)
                }
            case .mapToSubject:
                let refinement = layer.smartMask?.refinement ?? SmartMaskRefinement()
                SmartMaskEditing.apply(SmartMaskConfig(kind: .subject, refinement: refinement), to: &layer)
                updated.append(layer)
            }
        }
        layers = updated
    }

    private func runCancellableBatchRecipe(
        _ recipe: PortableEditRecipe,
        groups: Set<RecipeGroup>,
        targets: [URL],
        autoFocusDepthForeground: Bool,
        objectMaskHandling: BatchObjectMaskHandling = .skipLayer
    ) {
        let session = BatchApplySessionStore.shared
        guard !session.running else { return }
        let jobID = jobs.start("Apply \(recipe.name)", kind: .automation, detail: "0 of \(targets.count)")
        jobs.update(jobID, completed: 0, total: targets.count)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { session.finish() }
            do {
                let styles = self.importedLayerStyles
                let prepared = try recipe.prepared(groups: groups, availableStyles: styles)
                var changes: [EditHistoryChange] = []
                var grades: [URL: Grade] = [:]
                for (index, url) in targets.enumerated() {
                    try Task.checkCancellation()
                    let original = self.resolvedGrade(for: url)
                    var next = prepared.applying(to: original, isVideo: GradeEngine.isVideo(url))
                    if autoFocusDepthForeground, next.picture.depth?.blur.focusMode == .point {
                        next.picture.depth?.blur.focusMode = .autoForeground
                        next.picture.depth?.blur.focusPoint = nil
                    }
                    if recipe.hasObjectSmartMasks && groups.contains(.styles) {
                        Self.applyBatchObjectMaskHandling(objectMaskHandling, to: &next.styleLayers)
                    }
                    if prepared.runsAutoFrame {
                        next = try await GradeEngine().autoFramed(next, source: url)
                    }
                    try Task.checkCancellation()
                    changes.append(.init(media: url, before: original, after: next))
                    grades[url] = next
                    session.update(done: index + 1)
                    self.jobs.update(jobID, completed: index + 1, total: targets.count)
                }
                try Task.checkCancellation()
                for change in changes {
                    guard self.media.contains(change.media),
                          EditHistoryChange(media: change.media, before: change.before,
                                            after: self.resolvedGrade(for: change.media)).inferredScope == nil else {
                        throw LuttyError.message("A file changed while the recipe was running, so nothing was changed. Try again.")
                    }
                }
                self.applyGradeChanges(changes, grades: grades, label: "Apply " + recipe.name, scope: .batch)
                let msg = "Applied \(recipe.name) to \(grades.count) \(grades.count == 1 ? "file" : "files"). One Undo restores them."
                self.succeeded(doing: "apply the recipe")
                self.lastCommandNotice = msg
                self.status = msg
                self.jobs.finish(jobID, detail: msg)
                if self.tutorials.includesTutorialSamples(Set(targets)) { self.tutorials.perform(.apply) }
            } catch is CancellationError {
                self.jobs.finish(jobID, state: .cancelled, detail: "Cancelled — no files changed")
                self.lastCommandNotice = "Cancelled — no files changed"
                self.status = "Cancelled — no files changed"
            } catch {
                self.report(error, doing: "apply the recipe", unaffected: "No file was changed.", job: jobID)
            }
        }

        jobs.setCancellation(jobID) {
            task.cancel()
        }
        session.begin(kind: .recipe, total: targets.count) { [weak self] in
            task.cancel()
            self?.jobs.markCancelRequested(jobID)
        }
    }

    private func runCancellableBatchCopiedEdits(targets: [URL]) {
        let session = BatchApplySessionStore.shared
        guard !session.running else { return }
        switch EditClipboard.shared.load() {
        case .failure(let error):
            report(error, doing: "paste the edits", unaffected: "No file was changed.")
            return
        case .success(let copy):
            let groups = batchCopiedEditGroups.intersection(copy.recipe.groups)
            guard !groups.isEmpty else {
                reportWorkflowStatus("Tick at least one group of edits to paste.")
                return
            }
            if cropEditing, let selection, targets.contains(selection) { finishCrop() }
            let jobID = jobs.start("Paste Edits", kind: .automation, detail: "0 of \(targets.count)")
            jobs.update(jobID, completed: 0, total: targets.count)

            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { session.finish() }
                do {
                    let styles = self.importedLayerStyles
                    let prepared = try await Task.detached(priority: .userInitiated) {
                        try copy.recipe.prepared(groups: groups, availableStyles: styles)
                    }.value
                    try Task.checkCancellation()
                    var changes: [EditHistoryChange] = []
                    var grades: [URL: Grade] = [:]
                    for (index, url) in targets.enumerated() {
                        try Task.checkCancellation()
                        let original = self.resolvedGrade(for: url)
                        var next = prepared.applying(to: original, isVideo: GradeEngine.isVideo(url))
                        if prepared.runsAutoFrame {
                            next = try await GradeEngine().autoFramed(next, source: url)
                        }
                        try Task.checkCancellation()
                        let change = EditHistoryChange(media: url, before: original, after: next)
                        if change.inferredScope != nil {
                            changes.append(change)
                            grades[url] = next
                        }
                        session.update(done: index + 1)
                        self.jobs.update(jobID, completed: index + 1, total: targets.count)
                    }
                    try Task.checkCancellation()
                    self.succeeded(doing: "paste the edits")
                    if !changes.isEmpty {
                        self.applyGradeChanges(changes, grades: grades, label: "Paste Edits", scope: .batch)
                        let msg = "Pasted edits onto \(changes.count) \(changes.count == 1 ? "file" : "files"). One Undo restores them."
                        self.lastCommandNotice = msg
                        self.status = msg
                        self.jobs.finish(jobID, detail: msg)
                    } else {
                        let msg = "Selected files already match the copied edits."
                        self.status = msg
                        self.jobs.finish(jobID, detail: msg)
                    }
                    if self.tutorials.includesTutorialSamples(Set(targets)) { self.tutorials.perform(.apply) }
                } catch is CancellationError {
                    self.jobs.finish(jobID, state: .cancelled, detail: "Cancelled — no files changed")
                    self.lastCommandNotice = "Cancelled — no files changed"
                    self.status = "Cancelled — no files changed"
                } catch {
                    self.report(error, doing: "paste the edits", unaffected: "No file was changed.", job: jobID)
                }
            }

            jobs.setCancellation(jobID) {
                task.cancel()
            }
            session.begin(kind: .copiedEdits, total: targets.count) { [weak self] in
                task.cancel()
                self?.jobs.markCancelRequested(jobID)
            }
        }
    }
}

/// Shared UI state store for Plan 74 Batch Apply progress/Cancel, scoped workflow run provenance,
/// stale Unify-only workflow notice, Batch media-mode pin, 8 MB auto-fit, and Carousel order mode
/// (kept outside `Workspace.swift` so Batch 1 stays strictly within owned files).
@MainActor
final class BatchApplySessionStore: ObservableObject {
    static let shared = BatchApplySessionStore()

    @Published private(set) var running = false
    @Published private(set) var kind: BatchApplyKind?
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    /// Scoped workflow run provenance (`UX-286` #3): only show report inline in Batch if started from Batch for the chosen workflow.
    @Published private(set) var lastBatchWorkflowRunID: UUID?
    @Published private(set) var lastBatchWorkflowRunName: String?
    @Published private(set) var lastRunWasFromBatch = false
    /// Stale Unify-only workflow choice notice (`UX-286` #4).
    @Published var staleUnifyWorkflowNotice: String?
    /// Explicit click pin for `Batch › Export` Photo | Video switcher (`UX-100`).
    @Published var batchExportMediaModePinned = false
    /// Batch-level `Fit under 8 MB` toggle (`UX-250`).
    @Published var batchStillAutoFit8MB = false
    /// Carousel slide order mode (`UX-251`).
    @Published var batchCarouselOrderMode: BatchCarouselOrderMode = .library
    /// Signal from pinned `BatchPrimaryActionHeader` to present `BatchAudioMatchSheet` in `BatchPanel` (Plan 116 §2.1).
    @Published private(set) var openAudioMatchToken: Int = 0

    private var cancelHandler: (() -> Void)?

    func requestOpenAudioMatch() {
        openAudioMatchToken &+= 1
    }

    func begin(kind: BatchApplyKind, total: Int, onCancel: @escaping () -> Void) {
        self.kind = kind
        self.done = 0
        self.total = total
        self.running = true
        self.cancelHandler = onCancel
    }

    func update(done: Int) {
        self.done = done
    }

    func cancelActive() {
        let handler = cancelHandler
        cancelHandler = nil
        handler?()
    }

    func finish() {
        running = false
        kind = nil
        done = 0
        total = 0
        cancelHandler = nil
    }

    func recordBatchWorkflowRunStarted(workflowID: UUID, workflowName: String) {
        lastBatchWorkflowRunID = workflowID
        lastBatchWorkflowRunName = workflowName
        lastRunWasFromBatch = true
        staleUnifyWorkflowNotice = nil
    }

    func recordExternalWorkflowRun(workflowName: String) {
        lastRunWasFromBatch = false
        lastBatchWorkflowRunName = workflowName
    }
}

/// Analyses one selected file off the main actor with the Enhance control's runner.
private enum BatchEnhanceAnalysis {
    static func analyse(
        _ target: BatchEnhanceTarget,
        autoBiasEntries: [AutoBiasStore.Entry],
        engine: GradeEngine
    ) async throws -> BatchEnhanceItem {
        try Task.checkCancellation()
        guard let fingerprint = target.fingerprint else { return .unavailable(target.url, "missing or unreadable") }
        guard UnifyFileFingerprint.resolved(target.url) == fingerprint else { return .changed(target.url) }
        guard FileManager.default.isReadableFile(atPath: target.url.path) else {
            return .unavailable(target.url, "unreadable")
        }
        var declined = target.declined
        if target.keepFraming { declined.insert(.level) }
        do {
            let autoBias = await Workspace.resolveAutoBias(
                for: target.url,
                input: target.grade.input.supported(for: target.url),
                preloadedEntries: autoBiasEntries
            )
            let result = try await EnhanceAnalysis.run(target.grade, source: target.url, steps: target.steps,
                                                       declined: declined, loudnessTarget: target.loudnessTarget,
                                                       styleAutoMethod: target.styleAutoMethod,
                                                       autoBias: autoBias,
                                                       engine: engine)
            return .analysed(target, fingerprint, result)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .unavailable(target.url, FailureText.plainReason(for: error))
        }
    }
}
