import Combine
import Foundation
import LuttyCore
import SwiftUI
import LuttyProject

// Enhance on Open (Plans/90-one-press-enhance.md, stage 2). An opt-in setting on the open folder runs the ticked
// Enhance steps on files in that folder that have never been edited, once per file revision. It uses the Enhance
// bar's runner, one file at a time at utility priority, and changes no edit until every file has been analysed and
// rechecked. Then one "Enhance on Open" edit commits the changes, so one Undo restores them all.
//
// A per-file marker in the library (`EnhanceRecord.markAttempted`) records which steps ran for which revision, so
// reopening the folder does not run them again. Markers are metadata like the opt-outs: Undo leaves them alone.
// They are written only with the final commit, and only for files whose result was accepted, so a cancelled,
// superseded or stale run leaves no marker behind.
//
// Pausing: the run never starts a file, or commits, while a local export, a workflow run, playback, the Enhance control
// or Batch Enhance is active. It waits for those states to change through their published values, then continues.
// A file already being analysed finishes first. The wait has no time limit and no polling.

/// One file analysed by Enhance on Open, with what the analysis started from.
private struct FolderEnhanceItem {
    let url: URL
    let grade: Grade
    let fingerprint: UnifyFileFingerprint
    let declined: Set<EnhanceStep>
    let result: EnhanceResult
}

@MainActor
extension Workspace {
    private static let folderEnhanceJobSlot = "workspace.folderEnhance"

    // MARK: Setting

    /// Whether the open folder has Enhance on Open switched on. Off when the library cannot be saved.
    private var folderEnhanceSetting: Bool {
        guard saveEnabled, let currentFolder else { return false }
        return libraryGlobal.defaults[LibraryPathKey.normalizedFolderPath(currentFolder.path)]?.enhance == true
    }

    /// Switches Enhance on Open for the open folder. A folder preference saved with the library, never an edit.
    func setFolderEnhance(_ enabled: Bool) {
        guard saveEnabled, let currentFolder else { return }
        let folderKey = LibraryPathKey.normalizedFolderPath(currentFolder.path)
        var settings = libraryGlobal.defaults[folderKey] ?? .init()
        guard (settings.enhance == true) != enabled else { return }
        settings.enhance = enabled ? true : nil
        libraryGlobal.defaults[folderKey] = settings
        pendingLibraryMutations.setFolderDefaults(settings, forFolderPath: folderKey)
        scheduleLibraryWrite()
        folderEnhanceEnabled = enabled
        if enabled {
            status = "Enhance on Open is on for \(currentFolder.lastPathComponent). Unedited files will be enhanced."
            scheduleFolderEnhance()
        } else {
            cancelFolderEnhance(detail: "Switched off. Nothing was changed.")
            status = "Enhance on Open is off for \(currentFolder.lastPathComponent)."
        }
    }

    // MARK: Scheduling

    /// Checks the open folder for files to enhance. Called when a folder scan finishes, when files are added outside
    /// a scan and when the setting is switched on. A running run picks up new files once it finishes.
    func scheduleFolderEnhance() {
        let enabled = folderEnhanceSetting
        if folderEnhanceEnabled != enabled { folderEnhanceEnabled = enabled }
        guard enabled, let folder = currentFolder, folderScan == nil else { return }
        if folderEnhanceTask != nil {
            folderEnhanceRecheck = true
            return
        }
        folderEnhanceRequest += 1
        let request = folderEnhanceRequest
        let scan = folderScanRequest
        folderEnhanceRecheck = false
        let candidates = pictures.filter { folderEnhanceCandidate($0, in: folder) }
        guard !candidates.isEmpty else { return }
        _ = jobs.startDelayed(
            after: .milliseconds(500),
            "Enhance on Open",
            kind: .media,
            detail: folder.lastPathComponent,
            slot: Self.folderEnhanceJobSlot,
            isStillValid: { [weak self] in
                guard let self else { return false }
                return self.folderEnhanceRequest == request && self.folderEnhanceTask != nil
                    && self.folderEnhanceJob == nil
            },
            onRegistered: { [weak self] id in
                self?.folderEnhanceJob = id
            },
            onCleared: { [weak self] in
                self?.folderEnhanceJob = nil
            },
            cancellation: { [weak self] in
                self?.cancelFolderEnhance(detail: "Stopped. Nothing was changed.")
            }
        )
        folderEnhanceTask = Task(priority: .utility) { [weak self] in
            await self?.runFolderEnhance(candidates, folder: folder, request: request, scan: scan)
        }
    }

    /// Stops a run. Nothing has been committed and no marker written, so every file is left as it was.
    func cancelFolderEnhance(detail: String? = nil) {
        folderEnhanceRequest += 1
        folderEnhanceTask?.cancel()
        folderEnhanceTask = nil
        folderEnhanceRecheck = false
        releaseFolderEnhanceWaiter()
        jobs.finishDelayed(slot: Self.folderEnhanceJobSlot, state: .cancelled, detail: detail)
        if let job = folderEnhanceJob {
            jobs.finish(job, state: .cancelled, detail: detail)
            folderEnhanceJob = nil
        }
    }

    private func folderEnhanceCurrent(_ request: Int, scan: Int, folder: URL) -> Bool {
        folderEnhanceRequest == request && folderScanRequest == scan && currentFolder == folder &&
            folderEnhanceSetting && !Task.isCancelled
    }

    /// A file Enhance on Open may touch now, if it is still in `media`: under the open folder, a photo or video with
    /// steps ticked, never edited in a saved or session edit, not the Automation recording target and without an
    /// open crop draft. A session decision that still equals the folder default counts as unedited.
    private func folderEnhanceCandidate(_ url: URL, in folder: URL) -> Bool {
        guard url.path.hasPrefix(folder.path.hasSuffix("/") ? folder.path : folder.path + "/") else { return false }
        let video = GradeEngine.isVideo(url)
        guard video || GradeEngine.isStill(url), !EnhancePreferences.steps(video: video).isEmpty,
              librarySlice.edits[LibraryPathKey.normalizedFilePath(url.path)] == nil,
              automation.recordingAsset != url else { return false }
        if url == selection, pictureDraftInProgress { return false }
        return EditHistoryChange(media: url, before: folderDefaultGrade(for: url),
                                 after: resolvedGrade(for: url)).inferredScope == nil
    }

    // MARK: Pausing

    /// What Enhance on Open waits for before starting a file or committing. Nil means it can go ahead.
    private var folderEnhanceBusyReason: String? {
        if automation.running { return "the workflow" }
        if batchEnhance.running { return "Batch Enhance" }
        if enhancingAsset != nil { return "Enhance" }
        if playing { return "playback" }
        if isExportBusy { return "the export" }
        return nil
    }

    /// Suspends until nothing in `folderEnhanceBusyReason` is active. False when the run was superseded meanwhile.
    private func awaitFolderEnhanceTurn(request: Int, scan: Int, folder: URL) async -> Bool {
        while folderEnhanceCurrent(request, scan: scan, folder: folder) {
            guard let reason = folderEnhanceBusyReason else { return true }
            if let delayed = jobs.delayedJob(forSlot: Self.folderEnhanceJobSlot) {
                delayed.update(detail: "Waiting for \(reason) to finish")
            } else if let job = folderEnhanceJob {
                jobs.update(job, detail: "Waiting for \(reason) to finish")
            }
            // `cancelFolderEnhance` is the only way the run is cancelled, and it releases this wait itself.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                releaseFolderEnhanceWaiter()
                folderEnhanceWaiter = continuation
                // Published values emit before they change, so each check runs on the next main-queue turn.
                let triggers: [AnyPublisher<Void, Never>] = backgroundAnalysisPauseTriggers + [
                    enhanceStore.activity.eraseToAnyPublisher(),
                    automation.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                ]
                folderEnhanceWatch = Publishers.MergeMany(triggers)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, self.folderEnhanceBusyReason == nil else { return }
                            self.releaseFolderEnhanceWaiter()
                        }
                    }
            }
        }
        return false
    }

    private func releaseFolderEnhanceWaiter() {
        folderEnhanceWatch?.cancel()
        folderEnhanceWatch = nil
        let waiter = folderEnhanceWaiter
        folderEnhanceWaiter = nil
        waiter?.resume()
    }

    // MARK: Running

    private func runFolderEnhance(_ candidates: [URL], folder: URL, request: Int, scan: Int) async {
        var summary = "Nothing new to enhance"
        defer {
            if folderEnhanceRequest == request { finishFolderEnhanceRun(summary) }
        }
        // Revisions are read off the main actor, before anything else, so a later replacement cannot inherit a result.
        let revisions = await Self.folderEnhanceRevisions(candidates)
        guard folderEnhanceCurrent(request, scan: scan, folder: folder) else { return }
        let targets = candidates.filter { url in
            guard let revision = revisions[url] else { return false }
            if folderEnhanceFailures[url.path] == revision { return false }
            let steps = EnhancePreferences.steps(video: GradeEngine.isVideo(url))
            return !(enhanceRecord(for: url) ?? EnhanceRecord()).stepsNotAttempted(steps, revision: revision).isEmpty
        }
        guard !targets.isEmpty else { return }
        // A clip that was never opened follows its camera's tag, as in Batch Enhance and export.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if whenCameraTagsKnown(targets, { continuation.resume() }) { continuation.resume() }
        }

        let autoBiasEntries = await Task.detached(priority: .userInitiated) {
            (try? AutoBiasStore.shared.entries()) ?? []
        }.value
        guard folderEnhanceCurrent(request, scan: scan, folder: folder) else { return }

        var items: [FolderEnhanceItem] = []
        var failed: [String] = []
        for (index, url) in targets.enumerated() {
            guard await awaitFolderEnhanceTurn(request: request, scan: scan, folder: folder) else { return }
            if let delayed = jobs.delayedJob(forSlot: Self.folderEnhanceJobSlot) {
                delayed.update(
                    detail: "\(folder.lastPathComponent) · \(url.lastPathComponent)",
                    completed: index,
                    total: targets.count
                )
            } else if let job = folderEnhanceJob {
                jobs.update(job, detail: "\(folder.lastPathComponent) · \(url.lastPathComponent)",
                            completed: index, total: targets.count)
            }
            // The file may have been edited, declined or opened in a crop draft while earlier files ran.
            guard let revision = revisions[url], media.contains(url), folderEnhanceCandidate(url, in: folder) else {
                continue
            }
            let video = GradeEngine.isVideo(url)
            let record = enhanceRecord(for: url) ?? EnhanceRecord()
            let steps = record.stepsNotAttempted(EnhancePreferences.steps(video: video), revision: revision)
            guard !steps.isEmpty else { continue }
            let grade = resolvedGrade(for: url)
            let declined = record.declined
            let styleMethod = LuttySettings.shared.styleAutoMethod
            let supportedInput = grade.input.supported(for: url)
            do {
                let autoBias = await Workspace.resolveAutoBias(
                    for: url,
                    input: supportedInput,
                    preloadedEntries: autoBiasEntries
                )
                let result = try await EnhanceAnalysis.run(grade, source: url, steps: steps, declined: declined,
                                                           loudnessTarget: previewLoudnessTarget,
                                                           styleAutoMethod: styleMethod,
                                                           autoBias: autoBias,
                                                           engine: previewEngine)
                guard folderEnhanceCurrent(request, scan: scan, folder: folder) else { return }
                items.append(FolderEnhanceItem(url: url, grade: grade, fingerprint: revision, declined: declined,
                                               result: result))
            } catch is CancellationError {
                return
            } catch {
                guard folderEnhanceCurrent(request, scan: scan, folder: folder) else { return }
                // Not marked: a thrown error may be passing. Skipped for the rest of the session at this revision.
                folderEnhanceFailures[url.path] = revision
                failed.append(url.lastPathComponent)
            }
        }
        if !failed.isEmpty {
            let more = failed.count > 3 ? " and \(failed.count - 3) more" : ""
            let shown = failed.prefix(3).joined(separator: ", ") + more
            summary = "Couldn’t analyse \(shown)"
        }
        guard !items.isEmpty else { return }
        var current: [URL: UnifyFileFingerprint] = [:]
        repeat {
            guard await awaitFolderEnhanceTurn(request: request, scan: scan, folder: folder) else { return }
            current = await Self.folderEnhanceRevisions(items.map(\.url))
            guard folderEnhanceCurrent(request, scan: scan, folder: folder) else { return }
        } while folderEnhanceBusyReason != nil
        summary = commitFolderEnhance(items, revisions: current, folder: folder, total: targets.count)
            + (failed.isEmpty ? "" : ". " + summary)
    }

    private nonisolated static func folderEnhanceRevisions(_ urls: [URL]) async -> [URL: UnifyFileFingerprint] {
        await Task.detached(priority: .utility) {
            var revisions: [URL: UnifyFileFingerprint] = [:]
            for url in urls { revisions[url] = UnifyFileFingerprint.resolved(url) }
            return revisions
        }.value
    }

    /// Rechecks every analysed file against the current edit and the file on disk, then commits one edit. A file
    /// edited, declined, replaced or removed since its analysis is left alone and gets no marker.
    /// Returns the Jobs row's summary.
    private func commitFolderEnhance(_ items: [FolderEnhanceItem], revisions: [URL: UnifyFileFingerprint],
                                     folder: URL, total: Int) -> String {
        let present = Set(media)
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        var enhanceBaselines: [(url: URL, result: EnhanceResult, outcomes: [EnhanceOutcome], grade: Grade)] = []
        var receipts: [EnhanceReceipt] = []
        var updatedRecords: [String: EnhanceRecord] = [:]
        var marked = false
        var reopenCrop = false
        for item in items {
            let url = item.url
            guard revisions[url] == item.fingerprint, present.contains(url),
                  folderEnhanceCandidate(url, in: folder) else { continue }
            let current = resolvedGrade(for: url)
            let edited = EditHistoryChange(media: url, before: item.grade, after: current).inferredScope != nil
            guard !edited else { continue }
            let excluded = item.declined.symmetricDifference(enhanceDeclined(for: url))
            let applying = item.result.applying(to: current, excluding: excluded)
            var next = applying.grade
            if next.input == current.input, next.autoMode == current.autoMode,
               next.technicalLook?.id == current.technicalLook?.id {
                next.autoAdjustment = current.autoAdjustment
            } else {
                next.autoAdjustment = nil
            }

            let key = LibraryPathKey.normalizedFilePath(url.path)
            var record = updatedRecords[key] ?? librarySlice.enhanceByFile[key] ?? EnhanceRecord()
            let before = record
            record.markAttempted(applying.outcomes.map(\.step), revision: item.fingerprint)
            if record != before {
                updatedRecords[key] = record
                marked = true
            }

            guard EditHistoryChange(media: url, before: current, after: next).inferredScope != nil else { continue }
            if url == selection, cropEditing, !EnhanceField.changed(for: .level, from: current, to: next).isEmpty {
                reopenCrop = true
            }
            changes.append(EditHistoryChange(media: url, before: current, after: next))
            grades[url] = next
            enhanceBaselines.append((url: url, result: item.result, outcomes: applying.outcomes, grade: next))
            var receipt = EnhanceReceipt(asset: url, fingerprint: item.fingerprint, chips: [])
            for outcome in applying.outcomes where outcome.state != .unavailable {
                let fields = EnhanceField.changed(for: outcome.step, from: current, to: next)
                var chip = EnhanceChip(step: outcome.step, state: outcome.state == .off ? .off : .ok,
                                       summary: outcome.summary)
                if !fields.isEmpty {
                    chip.state = .applied
                    receipt.before[outcome.step] = current
                    receipt.after[outcome.step] = next
                    receipt.fields[outcome.step] = fields.map(\.name)
                }
                receipt.chips.append(chip)
            }
            receipts.append(receipt)
        }

        // Markers first, so the edit's library write carries them too.
        if marked {
            for (key, record) in updatedRecords {
                librarySlice.enhanceByFile[key] = record.isEmpty ? nil : record
                pendingLibraryMutations.setEnhance(record, forFilePath: key)
            }
        }
        if !changes.isEmpty {
            if reopenCrop { cancelCrop() }
            applyGradeChanges(changes, grades: grades, label: "Enhance on Open", scope: .batch)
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
            let message = "Enhanced \(changes.count) of \(total) unedited \(total == 1 ? "file" : "files") in "
                + "\(folder.lastPathComponent). Undo restores them."
            status = message
            luttyAnnounce(message)
        } else if marked {
            scheduleLibraryWrite()
        }
        return changes.isEmpty ? "Nothing needed changing" : "Enhanced \(changes.count) of \(total)"
    }

    /// Ends the current run, then checks again for files added while it ran.
    private func finishFolderEnhanceRun(_ summary: String) {
        releaseFolderEnhanceWaiter()
        folderEnhanceTask = nil
        jobs.finishDelayed(slot: Self.folderEnhanceJobSlot, detail: summary)
        if let job = folderEnhanceJob {
            jobs.finish(job, detail: summary)
            folderEnhanceJob = nil
        }
        if folderEnhanceRecheck {
            folderEnhanceRecheck = false
            scheduleFolderEnhance()
        }
    }
}

/// Media's switch for Enhance on Open, shown for an opened folder when the library can be saved.
struct FolderEnhanceToggle: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.currentFolder != nil, workspace.saveEnabled {
            Toggle("Enhance on Open", isOn: Binding(get: { workspace.folderEnhanceEnabled },
                                                    set: { workspace.setFolderEnhance($0) }))
                .optionTooltip("Enhance on Open", detail: "Run the ticked Enhance steps once on files in this folder that have no edits yet, including "
                    + "files added later. One Undo restores each run. Saved for this folder only.")
        }
    }
}
