import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import SwiftUI
import LuttyProject

/// Identifies the reference frame for a Shot Match operation from the Styles picker, Filmstrip, or Batch panel.
enum ShotMatchReferenceSource: Equatable, Sendable {
    /// A media file (in the library or imported external still/video) at an optional edited timestamp or shot.
    case file(url: URL, frameTime: Double? = nil, shotSectionID: UUID? = nil)
    /// Another shot inside the currently open video clip (resolved to that shot's midpoint frame).
    case shotInCurrentClip(sectionID: UUID)
}

/// Viewer comparison presentation while inspecting or adjusting a Shot Match layer.
enum MatchReferenceCompareMode: Equatable, Sendable {
    case off
    case sideBySide
    /// Draggable split-wipe position in normalized `0...1` viewport width.
    case wipe(Double)
}

/// Reference frame comparison state observed by `Viewer` and `StylesPanel` (Stage 3).
struct MatchReferenceSession: Equatable {
    var referenceURL: URL
    var frameTime: Double?
    var shotSectionID: UUID?
    var referenceMode: ShotMatchReference.Mode
    var referenceGradeHash: String?
    var displayName: String
    var compareMode: MatchReferenceCompareMode = .sideBySide
    /// Reference frame rendered through `GradeEngine.renderForShotMatchReference`, rasterized off-main to a
    /// half-float `CGImage` capped to viewer backing size.
    var previewImage: CGImage?
    /// True when the reference frame itself has an HDR highlight shoulder (HLG/PQ video with non-log input).
    var referenceIsHDR: Bool = false
    /// Compact thumbnail for the Styles inspector Match Layer card.
    var thumbnailImage: CGImage?
    var loadingPreview = false
    var loadError: String?

    var isComparingReference: Bool { compareMode != .off }

    func matches(_ reference: ShotMatchReference) -> Bool {
        guard let path = reference.path, !path.isEmpty else { return false }
        return referenceURL == URL(fileURLWithPath: path).standardizedFileURL &&
            frameTime == reference.frameTime &&
            shotSectionID == reference.shotSectionID &&
            referenceMode == reference.referenceMode &&
            referenceGradeHash == reference.referenceGradeHash
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.referenceURL == rhs.referenceURL &&
            lhs.frameTime == rhs.frameTime &&
            lhs.shotSectionID == rhs.shotSectionID &&
            lhs.referenceMode == rhs.referenceMode &&
            lhs.referenceGradeHash == rhs.referenceGradeHash &&
            lhs.displayName == rhs.displayName &&
            lhs.compareMode == rhs.compareMode &&
            lhs.previewImage === rhs.previewImage &&
            lhs.referenceIsHDR == rhs.referenceIsHDR &&
            lhs.thumbnailImage === rhs.thumbnailImage &&
            lhs.loadingPreview == rhs.loadingPreview &&
            lhs.loadError == rhs.loadError
    }
}

/// Observable progress and mode state for Shot Match UI controls.
struct ShotMatchWorkspaceState: Equatable {
    enum Phase: Equatable, Sendable {
        case idle
        case matchingSingle
        case matchingBatch(completed: Int, total: Int)
    }

    var phase: Phase = .idle
    /// Becomes true only after a single-item solve exceeds 150 ms so fast solves avoid flashing a spinner.
    var showSpinner = false
    /// True while the user is clicking a Filmstrip/library tile to choose a match reference.
    var pickReferenceMode = false
    /// Styles' Match to… popover is open (`openMatchPicker()`, `ui action open-match-picker`).
    var isPickerPresented = false
    /// A reference chosen with the media selector's Use as Match Reference, offered first in the picker.
    var pendingReference: URL?
    var singleErrorMessage: String?
    var singleLastSummary: String?
    var batchErrorMessage: String?
    var batchLastSummary: String?
    /// Files left untouched in the last batch run (e.g. Match Light scenes too different).
    var batchSkippedCount = 0
    /// True while toggling Skin-Aware re-solves off the main actor from cached statistics (`UX-213`, `UX-280`).
    var isUpdatingSkinAware = false

    var isRunning: Bool { phase != .idle }
}

/// Non-published task and job handles owned by `Workspace` for Shot Match operations.
@MainActor
final class ShotMatchRuntime {
    var task: Task<Void, Never>?
    var spinnerTask: Task<Void, Never>?
    var delayedJob: DelayedBackgroundJob?
    var previewTask: Task<Void, Never>?
    var skinAwareTask: Task<Void, Never>?
    var requestID: UInt64 = 0
    var previewRequestID: UInt64 = 0
    var skinAwareRequestID: UInt64 = 0
    var jobID: UUID?
}

/// Shot Match workspace logic (Plan 31): single-item, per-shot, and batch solving, live fine-tune updates,
/// removal, undo/Automation integration, and reference comparison session management.
@MainActor
extension Workspace {
    // MARK: - Scoped Accessors & Stale Detection

    /// Active shot section ID when editing in Shot scope, or `nil` for Clip scope.
    var activeShotMatchScopeSectionID: UUID? {
        isEditingShotPicture ? activeShotPictureOwner : nil
    }

    /// Shot Match layer for the active scope (current shot override when in Shot scope, else clip-level match).
    /// Returns `nil` in Shot scope when the playhead is in a gap or segments are still loading, never falling back
    /// to the clip-level match.
    var activeShotMatch: ShotMatchLayer? {
        activeShotMatch(in: grade)
    }

    private func activeShotMatch(in sourceGrade: Grade) -> ShotMatchLayer? {
        if isEditingShotPicture {
            guard let sectionID = activeShotPictureOwner else { return nil }
            return sourceGrade.shotGrades.shotMatch(for: sectionID)
        }
        return sourceGrade.shotMatch
    }

    var hasActiveShotMatch: Bool { activeShotMatch != nil }

    var canEditActiveShotMatch: Bool {
        guard selection != nil else { return false }
        if isEditingShotPicture { return canEditActiveShotPicture }
        return true
    }

    var isComparingMatchReference: Bool {
        matchReferenceSession?.isComparingReference == true
    }

    /// Resolves the target shot section ID for a scoped operation. Returns `nil` to refuse the operation when in
    /// Shot scope without a valid active shot owner (e.g. playhead in a timeline gap or snapped segments loading).
    private func resolvedTargetScope(explicitShotID: UUID?) -> (valid: Bool, shotID: UUID?) {
        if let explicitShotID { return (true, explicitShotID) }
        if isEditingShotPicture {
            guard let owner = activeShotPictureOwner else { return (false, nil) }
            return (true, owner)
        }
        return (true, nil)
    }

    private func stripTargetOwnShotMatch(from refGrade: inout Grade, targetShotID: UUID?) {
        if let targetShotID {
            refGrade.shotGrades.setShotMatch(nil, for: targetShotID)
        } else {
            refGrade.shotMatch = nil
        }
    }

    /// Recomputes and caches `isActiveShotMatchStale` off the SwiftUI view body path.
    func refreshActiveShotMatchStale() {
        let stale = computeActiveShotMatchStale()
        if isActiveShotMatchStale != stale {
            isActiveShotMatchStale = stale
        }
    }

    private func computeActiveShotMatchStale() -> Bool {
        guard let match = activeShotMatch,
              match.reference.referenceMode != .source,
              let path = match.reference.path,
              let recordedHash = match.reference.referenceGradeHash else {
            return false
        }
        let refURL = URL(fileURLWithPath: path).standardizedFileURL
        let refKey = LibraryPathKey.normalizedFilePath(refURL.path)
        if saveEnabled, !loadedLibraryFiles.contains(refKey) {
            prefetchLibraryFiles([refURL]) { [weak self] in
                self?.refreshActiveShotMatchStale()
            }
        }
        guard refURL == selection || decisions[refURL] != nil || librarySlice.edits[refKey] != nil || media.contains(refURL) else {
            return false
        }
        var currentGrade = resolvedGrade(for: refURL)
        if refURL == selection {
            stripTargetOwnShotMatch(from: &currentGrade, targetShotID: activeShotMatchScopeSectionID)
        }
        let currentHash = GradeEngine.shotMatchGradeHash(
            for: currentGrade,
            sourceURL: refURL,
            role: .reference,
            referenceMode: match.reference.referenceMode,
            pictureOwner: match.reference.shotSectionID
        )
        return currentHash != recordedHash
    }

    /// Called from `Workspace.grade.didSet`: skips hashing on slider drags and refreshes only when the active match
    /// reference or a same-clip reference's non-target fields changed.
    func shotMatchGradeDidChange(from oldValue: Grade, to newValue: Grade) {
        if switchingMedia {
            refreshActiveShotMatchStale()
            return
        }
        let oldMatch = activeShotMatch(in: oldValue)
        let newMatch = activeShotMatch(in: newValue)
        if oldMatch?.reference != newMatch?.reference {
            refreshActiveShotMatchStale()
            return
        }
        guard let match = newMatch,
              match.reference.referenceMode != .source,
              let path = match.reference.path,
              let selection,
              URL(fileURLWithPath: path).standardizedFileURL == selection else {
            return
        }
        var oldStripped = oldValue
        var newStripped = newValue
        stripTargetOwnShotMatch(from: &oldStripped, targetShotID: activeShotMatchScopeSectionID)
        stripTargetOwnShotMatch(from: &newStripped, targetShotID: activeShotMatchScopeSectionID)
        if !newStripped.matchesCommittedFieldsExceptShotMatchAndShotGrades(oldStripped)
            || oldStripped.shotMatch != newStripped.shotMatch
            || oldStripped.shotGrades != newStripped.shotGrades {
            refreshActiveShotMatchStale()
        }
    }

    /// Keeps `matchReferenceSession` and `isActiveShotMatchStale` aligned with the active scope's Match Layer
    /// after undo/redo, reset, scope/shot changes, or batch commits.
    func syncMatchReferenceSession() {
        refreshActiveShotMatchStale()
        guard let session = matchReferenceSession else { return }
        guard let active = activeShotMatch,
              let path = active.reference.path, !path.isEmpty else {
            endMatchReferenceComparison()
            return
        }
        if !session.matches(active.reference) {
            beginMatchReferenceComparison(reference: active.reference, mode: session.compareMode)
        }
    }

    // MARK: - Compute & Apply (Single / Per-Shot)

    /// Computes and applies a Shot Match layer for the current item (or specified/active shot) against `reference`.
    /// Runs solving off the main actor with cancellable `BackgroundJobs` progress (> 500 ms) and commits as one
    /// undoable, Automation-recorded `.styles` edit.
    func applyShotMatch(
        from reference: ShotMatchReferenceSource,
        referenceMode: ShotMatchReference.Mode? = nil,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode? = nil,
        shotSectionID: UUID? = nil,
        openComparison: Bool = true
    ) {
        let resolvedReferenceMode = referenceMode ?? LuttySettings.shared.shotMatchDefaultMode
        let resolvedSkinAwareMode = skinAwareMode
            ?? (LuttySettings.shared.shotMatchSkinAwareWhenFacesFound ? .auto : .off)
        guard let targetURL = selection else {
            shotMatchState.singleErrorMessage = "Select a photo or video to match."
            status = "Select a photo or video to match."
            return
        }
        let scope = resolvedTargetScope(explicitShotID: shotSectionID)
        guard scope.valid else {
            let message = "Move the playhead onto a shot before matching it."
            shotMatchState.singleErrorMessage = message
            status = message
            return
        }
        let targetShotID = scope.shotID
        if let targetShotID {
            guard isVideo, grade.timeline.keptSectionIDs.contains(targetShotID) else {
                let message = "Move the playhead onto a shot before matching it."
                shotMatchState.singleErrorMessage = message
                status = message
                return
            }
        }
        guard let initialRef = resolveShotMatchReference(
            reference,
            defaultTargetURL: targetURL,
            targetShotID: targetShotID,
            prefetchIfUnloaded: false
        ) else {
            let failure = FailureText(doing: "match the frame", unaffected: "Nothing was changed.",
                                      reason: "The reference file can’t be read. Choose another one.")
            shotMatchState.singleErrorMessage = failure.text
            report(failure)
            return
        }

        cancelShotMatchWork(finishDetail: nil)
        shotMatchState.pickReferenceMode = false
        shotMatchState.isPickerPresented = false
        shotMatchState.singleErrorMessage = nil
        shotMatchState.singleLastSummary = nil
        shotMatchState.phase = .matchingSingle
        shotMatchState.showSpinner = false

        shotMatchRuntime.requestID &+= 1
        let requestID = shotMatchRuntime.requestID
        let targetGrade = grade
        let targetInput = ShotMatchInput(
            url: targetURL,
            grade: targetGrade,
            frameTime: nil,
            shotSectionID: targetShotID
        )
        let referenceName = initialRef.displayName
        status = "Matching to \(referenceName)…"

        // Delayed inline spinner (> 150 ms) and BackgroundJobs row (> 500 ms).
        shotMatchRuntime.spinnerTask = BackgroundJobs.scheduleDelayed(after: .milliseconds(150)) { [weak self] in
            guard let self, self.shotMatchRuntime.requestID == requestID,
                  self.shotMatchState.phase == .matchingSingle else { return }
            self.shotMatchState.showSpinner = true
        }
        shotMatchRuntime.delayedJob = jobs.startDelayed(
            after: .milliseconds(500),
            "Shot Match",
            kind: .media,
            detail: "Matching to \(referenceName)",
            scope: targetURL.lastPathComponent,
            sourceDestination: .picture(file: targetURL, section: "styles.controls"),
            deduplicationKey: "shot-match:\(targetURL.standardizedFileURL.path)",
            isStillValid: { [weak self] in
                guard let self else { return false }
                return self.shotMatchRuntime.requestID == requestID
                    && self.shotMatchState.phase == .matchingSingle
            },
            cancellation: { [weak self] in self?.cancelShotMatch() }
        )

        shotMatchRuntime.task = Task { [weak self] in
            guard let self else { return }
            var resolvedRef = initialRef
            let refURL = initialRef.input.url.standardizedFileURL
            let refKey = LibraryPathKey.normalizedFilePath(refURL.path)
            if self.saveEnabled, !self.loadedLibraryFiles.contains(refKey) {
                await self.loadLibrarySlice(forFiles: [refURL])
                guard self.shotMatchRuntime.requestID == requestID, !Task.isCancelled else { return }
                if let reloaded = self.resolveShotMatchReference(
                    reference,
                    defaultTargetURL: targetURL,
                    targetShotID: targetShotID,
                    prefetchIfUnloaded: false
                ) {
                    resolvedRef = reloaded
                }
            }
            let referenceInput = resolvedRef.input
            let request = Task.detached(priority: .userInitiated) {
                let matcher = ShotMatcher(engine: GradeEngine(), useCache: true)
                return await Result {
                    try await matcher.matchWithResult(
                        target: targetInput,
                        reference: referenceInput,
                        referenceMode: resolvedReferenceMode,
                        options: options,
                        skinAwareMode: resolvedSkinAwareMode
                    )
                }
            }
            let outcome: Result<ShotMatchResult, Error> = await withTaskCancellationHandler(
                operation: { await request.value },
                onCancel: { request.cancel() }
            )

            guard self.shotMatchRuntime.requestID == requestID, !Task.isCancelled else { return }
            self.finishSingleShotMatch(
                outcome,
                targetURL: targetURL,
                targetShotID: targetShotID,
                reference: resolvedRef,
                referenceMode: resolvedReferenceMode,
                openComparison: openComparison
            )
        }
    }

    /// Recomputes the active Shot Match layer against its stored reference, preserving current blend options.
    func recomputeActiveShotMatch(referenceMode overrideMode: ShotMatchReference.Mode? = nil) {
        let scope = resolvedTargetScope(explicitShotID: nil)
        guard scope.valid else {
            let message = "Move the playhead onto a shot before recomputing its match."
            shotMatchState.singleErrorMessage = message
            status = message
            return
        }
        guard let existing = activeShotMatch, let path = existing.reference.path, !path.isEmpty else {
            shotMatchState.singleErrorMessage = "No match reference to recompute from."
            return
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let mode = overrideMode ?? existing.reference.referenceMode
        applyShotMatch(
            from: .file(url: url, frameTime: existing.reference.frameTime, shotSectionID: existing.reference.shotSectionID),
            referenceMode: mode,
            options: existing.options,
            skinAwareMode: existing.options.skinAware ? .on : .off,
            shotSectionID: scope.shotID,
            openComparison: isComparingMatchReference
        )
    }

    // MARK: - Compute & Apply (Batch Selection)

    /// Matches every target in `targets` (or `selectedTargets`) to `reference` in one cancellable
    /// `BackgroundJobs` task with bounded concurrency (max 4), committing all results as one `.batch` undo entry.
    func matchSelectedMedia(
        to reference: ShotMatchReferenceSource,
        targets explicitTargets: Set<URL>? = nil,
        referenceMode: ShotMatchReference.Mode? = nil,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode? = nil
    ) {
        let resolvedReferenceMode = referenceMode ?? LuttySettings.shared.shotMatchDefaultMode
        let resolvedSkinAwareMode = skinAwareMode
            ?? (LuttySettings.shared.shotMatchSkinAwareWhenFacesFound ? .auto : .off)
        // None of the targets is the reference, so for its light it keeps a match of its own.
        let keepsOwnMatch = resolvedReferenceMode == .light
        guard let initialRef = resolveShotMatchReference(
            reference,
            defaultTargetURL: keepsOwnMatch ? nil : selection,
            targetShotID: nil,
            prefetchIfUnloaded: false
        ) else {
            let failure = FailureText(doing: "match these files", unaffected: "Nothing was changed.",
                                      reason: "The reference file can’t be read. Choose another one.")
            shotMatchState.batchErrorMessage = failure.text
            report(failure)
            return
        }
        let refURL = initialRef.input.url.standardizedFileURL
        let rawTargets = explicitTargets ?? selectedTargets
        let orderedTargets = LibrarySelection.ordered(rawTargets, shown: visibleMedia, library: media)
            .filter { $0.standardizedFileURL != refURL }
        guard !orderedTargets.isEmpty else {
            let message = "Select at least one other photo or clip to match to \(initialRef.displayName)."
            shotMatchState.batchErrorMessage = message
            status = message
            return
        }

        cancelShotMatchWork(finishDetail: nil)
        shotMatchState.pickReferenceMode = false
        shotMatchState.batchErrorMessage = nil
        shotMatchState.batchLastSummary = nil
        shotMatchState.batchSkippedCount = 0
        shotMatchState.phase = .matchingBatch(completed: 0, total: orderedTargets.count)
        shotMatchState.showSpinner = false

        shotMatchRuntime.requestID &+= 1
        let requestID = shotMatchRuntime.requestID
        let referenceName = initialRef.displayName
        let total = orderedTargets.count

        let jobID = jobs.start(
            "Match Selected to \(referenceName)",
            kind: .media,
            detail: "0 of \(total)",
            scope: "\(total) \(total == 1 ? "item" : "items")",
            sourceDestination: .picture(file: selection ?? orderedTargets.first, section: "batch.match"),
            deduplicationKey: "shot-match-batch:\(refURL.standardizedFileURL.path)",
            cancellation: { [weak self] in self?.cancelShotMatch() }
        )
        jobs.update(jobID, completed: 0, total: total)
        shotMatchRuntime.jobID = jobID
        status = "Matching \(total) \(total == 1 ? "item" : "items") to \(referenceName)…"

        let concurrency = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
        shotMatchRuntime.task = Task { [weak self] in
            guard let self else { return }
            var resolvedRef = initialRef
            let refKey = LibraryPathKey.normalizedFilePath(refURL.path)
            if self.saveEnabled {
                var unloaded: [URL] = []
                if !self.loadedLibraryFiles.contains(refKey) {
                    unloaded.append(refURL)
                }
                for target in orderedTargets {
                    let targetKey = LibraryPathKey.normalizedFilePath(target.path)
                    if !self.loadedLibraryFiles.contains(targetKey) {
                        unloaded.append(target)
                    }
                }
                if !unloaded.isEmpty {
                    await self.loadLibrarySlice(forFiles: unloaded)
                    guard self.shotMatchRuntime.requestID == requestID, !Task.isCancelled else { return }
                    if let reloaded = self.resolveShotMatchReference(
                        reference,
                        defaultTargetURL: keepsOwnMatch ? nil : self.selection,
                        targetShotID: nil,
                        prefetchIfUnloaded: false
                    ) {
                        resolvedRef = reloaded
                    }
                }
            }
            let referenceInput = resolvedRef.input
            let snapshots: [(url: URL, grade: Grade)] = orderedTargets.map { ($0, self.resolvedGrade(for: $0)) }
            let request = Task.detached(priority: .userInitiated) { [weak self] in
                let matcher = ShotMatcher(engine: GradeEngine(), useCache: true)
                var resultsByIndex = [Result<ShotMatchResult, Error>?](repeating: nil, count: snapshots.count)
                var completed = 0
                return await Result {
                    let preparedReference = try await matcher.prepareReference(
                        referenceInput,
                        referenceMode: resolvedReferenceMode,
                        useCache: true
                    )
                    try await withThrowingTaskGroup(of: (Int, Result<ShotMatchResult, Error>).self) { group in
                        var nextIndex = 0
                        func enqueueNext() {
                            guard !Task.isCancelled, nextIndex < snapshots.count else { return }
                            let index = nextIndex
                            let entry = snapshots[index]
                            nextIndex += 1
                            group.addTask {
                                try Task.checkCancellation()
                                let input = ShotMatchInput(url: entry.url, grade: entry.grade)
                                do {
                                    let solved = try await matcher.match(
                                        target: input,
                                        preparedReference: preparedReference,
                                        options: options,
                                        skinAwareMode: resolvedSkinAwareMode,
                                        useCache: true
                                    )
                                    return (index, .success(solved))
                                } catch is CancellationError {
                                    throw CancellationError()
                                } catch {
                                    return (index, .failure(error))
                                }
                            }
                        }
                        for _ in 0..<min(concurrency, snapshots.count) { enqueueNext() }
                        for try await (index, itemResult) in group {
                            try Task.checkCancellation()
                            resultsByIndex[index] = itemResult
                            completed += 1
                            let done = completed
                            await MainActor.run { [weak self] in
                                guard let self, self.shotMatchRuntime.requestID == requestID else { return }
                                self.shotMatchState.phase = .matchingBatch(completed: done, total: total)
                                self.jobs.update(jobID, detail: "\(done) of \(total)", completed: done, total: total)
                            }
                            enqueueNext()
                        }
                    }
                    try Task.checkCancellation()
                    return snapshots.indices.map { index in
                        (
                            url: snapshots[index].url,
                            result: resultsByIndex[index] ?? .failure(LuttyError.message("Match was not computed."))
                        )
                    }
                }
            }
            let batchOutcome: Result<[(url: URL, result: Result<ShotMatchResult, Error>)], Error> =
                await withTaskCancellationHandler(
                    operation: { await request.value },
                    onCancel: { request.cancel() }
                )

            guard self.shotMatchRuntime.requestID == requestID, !Task.isCancelled else { return }
            self.finishBatchShotMatch(
                batchOutcome,
                originals: snapshots,
                referenceURL: refURL,
                referenceName: referenceName,
                jobID: jobID
            )
        }
    }

    /// Cancels any running single-item or batch Shot Match job.
    func cancelShotMatch() {
        guard shotMatchState.isRunning else { return }
        let wasBatch: Bool
        if case .matchingBatch = shotMatchState.phase { wasBatch = true } else { wasBatch = false }
        cancelShotMatchWork(finishDetail: "Cancelled. Nothing was changed.")
        if wasBatch {
            shotMatchState.batchErrorMessage = nil
            shotMatchState.batchSkippedCount = 0
            shotMatchState.batchLastSummary = "Shot Match cancelled. Nothing was changed."
        } else {
            shotMatchState.singleErrorMessage = nil
            shotMatchState.singleLastSummary = "Shot Match cancelled. Nothing was changed."
        }
        syncMatchReferenceSession()
        status = "Shot Match cancelled."
    }

    // MARK: - Live Updates, Fine-Tune & Removal

    /// Mutates the active (or specified shot's) Shot Match layer.
    /// When `coalescing` is true (default, for live sliders), mutates `grade` directly so
    /// `Workspace.grade.didSet` coalesces the gesture via `shotMatchContinuousEditKey(from:)`.
    /// When `coalescing` is false, records a discrete Undo + Automation step with `label`.
    func updateShotMatch(
        shotSectionID explicitShotID: UUID? = nil,
        label: String? = nil,
        coalescing: Bool = true,
        _ mutate: (inout ShotMatchLayer) -> Void
    ) {
        guard selection != nil else { return }
        let scope = resolvedTargetScope(explicitShotID: explicitShotID)
        guard scope.valid else { return }
        let targetShotID = scope.shotID
        var next = grade
        if let targetShotID {
            guard var layer = next.shotGrades.shotMatch(for: targetShotID) else { return }
            mutate(&layer)
            next.shotGrades.setShotMatch(layer, for: targetShotID)
            guard next.shotGrades != grade.shotGrades else { return }
        } else {
            guard var layer = next.shotMatch else { return }
            mutate(&layer)
            next.shotMatch = layer
            guard next.shotMatch != grade.shotMatch else { return }
        }
        if coalescing && label == nil {
            grade = next
        } else {
            let resolvedLabel = label ?? labelShotMatchEdit(from: grade, to: next).label
            edit(resolvedLabel, scope: .styles, grade: next)
        }
    }

    func setShotMatchEnabled(_ enabled: Bool, shotSectionID: UUID? = nil) {
        updateShotMatch(
            shotSectionID: shotSectionID,
            label: enabled ? "Enable Shot Match" : "Disable Shot Match",
            coalescing: false
        ) { $0.options.enabled = enabled }
    }

    func setShotMatchStrength(_ value: Double, shotSectionID: UUID? = nil) {
        updateShotMatch(shotSectionID: shotSectionID, coalescing: true) {
            $0.options.strength = value
        }
    }

    func setShotMatchToneStrength(_ value: Double, shotSectionID: UUID? = nil) {
        updateShotMatch(shotSectionID: shotSectionID, coalescing: true) {
            $0.options.toneStrength = value
        }
    }

    func setShotMatchColorStrength(_ value: Double, shotSectionID: UUID? = nil) {
        updateShotMatch(shotSectionID: shotSectionID, coalescing: true) {
            $0.options.colorStrength = value
        }
    }

    /// Returns the shared creative style name when both the active target and `referenceURL` use the same
    /// creative Style in `.graded` mode (`UX-213`, `UX-280`), or `nil` when there is no conflict.
    func shotMatchSharedStyleName(
        for referenceURL: URL,
        referenceMode: ShotMatchReference.Mode
    ) -> String? {
        guard referenceMode == .graded else { return nil }
        let refGrade = resolvedGrade(for: referenceURL)
        return ShotMatchReferenceDiagnostics.sharedCreativeStyleName(
            targetGrade: grade,
            referenceGrade: refGrade,
            referenceMode: referenceMode
        )
    }

    /// Shared creative style name for the currently applied Shot Match layer, if any (`UX-213`, `UX-280`).
    var activeShotMatchSharedStyleName: String? {
        guard let layer = activeShotMatch,
              layer.reference.referenceMode == .graded,
              let path = layer.reference.path, !path.isEmpty else { return nil }
        let refURL = URL(fileURLWithPath: path).standardizedFileURL
        return shotMatchSharedStyleName(for: refURL, referenceMode: .graded)
    }

    /// Toggles `Skin-Aware` immediately (keeping controls responsive) and re-solves off the main actor from
    /// cached statistics while showing `"Updating match…"` on the card header (`UX-213`, `UX-280`).
    func setShotMatchSkinAware(_ enabled: Bool, shotSectionID: UUID? = nil) {
        updateShotMatch(
            shotSectionID: shotSectionID,
            label: enabled ? "Enable Skin-Aware Match" : "Disable Skin-Aware Match",
            coalescing: false
        ) { $0.options.skinAware = enabled }

        guard let targetURL = selection,
              let layer = activeShotMatch,
              let path = layer.reference.path, !path.isEmpty else { return }

        let refURL = URL(fileURLWithPath: path).standardizedFileURL
        let scope = resolvedTargetScope(explicitShotID: shotSectionID)
        guard scope.valid else { return }
        let targetShotID = scope.shotID
        let targetGrade = grade
        let refGrade = resolvedGrade(for: refURL)
        let referenceMode = layer.reference.referenceMode
        let options = layer.options
        let frameTime = layer.reference.frameTime
        let refShotID = layer.reference.shotSectionID
        let skinMode: ShotMatchSkinAwareMode = enabled ? .on : .off

        shotMatchRuntime.skinAwareTask?.cancel()
        shotMatchRuntime.skinAwareRequestID &+= 1
        let requestID = shotMatchRuntime.skinAwareRequestID
        shotMatchState.isUpdatingSkinAware = true

        shotMatchRuntime.skinAwareTask = Task { [weak self] in
            guard let self else { return }
            let targetInput = ShotMatchInput(url: targetURL, grade: targetGrade, frameTime: nil, shotSectionID: targetShotID)
            let refInput = ShotMatchInput(url: refURL, grade: refGrade, frameTime: frameTime, shotSectionID: refShotID)
            let work = Task.detached(priority: .userInitiated) {
                let matcher = ShotMatcher(engine: GradeEngine(), useCache: true)
                return await Result {
                    try await matcher.matchWithResult(
                        target: targetInput,
                        reference: refInput,
                        referenceMode: referenceMode,
                        options: options,
                        skinAwareMode: skinMode
                    )
                }
            }
            let outcome = await withTaskCancellationHandler(
                operation: { await work.value },
                onCancel: { work.cancel() }
            )
            guard self.shotMatchRuntime.skinAwareRequestID == requestID, !Task.isCancelled else { return }
            self.shotMatchState.isUpdatingSkinAware = false
            guard self.selection == targetURL, case .success(let solved) = outcome else { return }
            if let reason = solved.skippedReason {
                self.status = "Match Light kept the match as it was: \(reason)."
                return
            }
            // Preserve user's fine-tune offsets while updating computed parameters without stacking an extra undo entry.
            var next = self.grade
            if let targetShotID {
                guard var current = next.shotGrades.shotMatch(for: targetShotID),
                      current.options.skinAware == enabled else { return }
                var updated = solved.layer.parameters
                updated.exposureEVDelta = current.parameters.exposureEVDelta
                updated.warmthDelta = current.parameters.warmthDelta
                updated.tintDelta = current.parameters.tintDelta
                updated.contrastDelta = current.parameters.contrastDelta
                current.parameters = updated
                current.reference = solved.layer.reference
                next.shotGrades.setShotMatch(current, for: targetShotID)
            } else {
                guard var current = next.shotMatch,
                      current.options.skinAware == enabled else { return }
                var updated = solved.layer.parameters
                updated.exposureEVDelta = current.parameters.exposureEVDelta
                updated.warmthDelta = current.parameters.warmthDelta
                updated.tintDelta = current.parameters.tintDelta
                updated.contrastDelta = current.parameters.contrastDelta
                current.parameters = updated
                current.reference = solved.layer.reference
                next.shotMatch = current
            }
            self.grade = next
            self.viewerRedraw.send()
        }
    }

    func setShotMatchSkinProtection(_ value: Double, shotSectionID: UUID? = nil) {
        updateShotMatch(shotSectionID: shotSectionID, coalescing: true) {
            $0.options.skinProtection = value
        }
    }

    /// Sets effective fine-tune values (`exposureEV` in EV, `warmth`/`tint`/`contrast` in Lutty's `-1...1` basis).
    func setShotMatchFineTune(
        exposureEV: Double? = nil,
        warmth: Double? = nil,
        tint: Double? = nil,
        contrast: Double? = nil,
        shotSectionID: UUID? = nil
    ) {
        let changedCount = [exposureEV != nil, warmth != nil, tint != nil, contrast != nil].count(where: { $0 })
        guard changedCount > 0 else { return }
        updateShotMatch(
            shotSectionID: shotSectionID,
            label: changedCount == 1 ? nil : "Fine-Tune Shot Match",
            coalescing: changedCount == 1
        ) { layer in
            if let exposureEV { layer.parameters.effectiveExposureEV = exposureEV }
            if let warmth { layer.parameters.effectiveWarmth = warmth }
            if let tint { layer.parameters.effectiveTint = tint }
            if let contrast { layer.parameters.effectiveContrast = contrast }
        }
    }

    func resetShotMatchFineTune(shotSectionID: UUID? = nil) {
        updateShotMatch(
            shotSectionID: shotSectionID,
            label: "Reset Shot Match Fine-Tune",
            coalescing: false
        ) { $0.parameters.resetFineTune() }
    }

    /// Removes the clip-level (or active/specified shot's) Shot Match layer as one undoable `.styles` edit.
    func removeShotMatch(shotSectionID explicitShotID: UUID? = nil) {
        guard selection != nil else { return }
        let scope = resolvedTargetScope(explicitShotID: explicitShotID)
        guard scope.valid else { return }
        let targetShotID = scope.shotID
        var next = grade
        if let targetShotID {
            guard next.shotGrades.shotMatch(for: targetShotID) != nil else { return }
            next.shotGrades.setShotMatch(nil, for: targetShotID)
        } else {
            guard next.shotMatch != nil else { return }
            next.shotMatch = nil
        }
        edit("Remove Shot Match", scope: .styles, grade: next)
        shotMatchState.singleErrorMessage = nil
        syncMatchReferenceSession()
    }

    /// Clears clip-level Shot Match from every targeted item as one `.batch` undo entry.
    func removeShotMatchFromSelection(_ explicitTargets: Set<URL>? = nil) {
        let targets = LibrarySelection.ordered(explicitTargets ?? selectedTargets, shown: visibleMedia, library: media)
        var changes: [EditHistoryChange] = []
        var updated: [URL: Grade] = [:]
        for url in targets {
            let before = resolvedGrade(for: url)
            guard before.shotMatch != nil else { continue }
            var after = before
            after.shotMatch = nil
            changes.append(EditHistoryChange(media: url, before: before, after: after))
            updated[url] = after
        }
        shotMatchState.batchErrorMessage = nil
        shotMatchState.batchSkippedCount = 0
        guard !changes.isEmpty else {
            let message = "None of the selected items have a Shot Match."
            shotMatchState.batchLastSummary = message
            status = message
            return
        }
        applyGradeChanges(changes, grades: updated, label: "Clear Shot Match", scope: .batch)
        syncMatchReferenceSession()
        let count = changes.count
        let summary = "Cleared Shot Match from \(count) \(count == 1 ? "item" : "items")."
        shotMatchState.batchLastSummary = summary
        status = summary
    }

    // MARK: - Reference Comparison Session (Viewer / StylesPanel)

    /// Opens or updates side-by-side / wipe reference comparison for `reference` (or the active match's reference).
    func beginMatchReferenceComparison(
        reference explicitReference: ShotMatchReference? = nil,
        mode: MatchReferenceCompareMode = .sideBySide
    ) {
        guard mode != .off else {
            endMatchReferenceComparison()
            return
        }
        guard let ref = explicitReference ?? activeShotMatch?.reference,
              let path = ref.path, !path.isEmpty else {
            shotMatchState.singleErrorMessage = "No reference frame available for comparison."
            return
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = ref.sourceSummary ?? mediaTitle(url)
        let existing = matchReferenceSession
        let sameSource = existing?.referenceURL == url &&
            existing?.frameTime == ref.frameTime &&
            existing?.shotSectionID == ref.shotSectionID &&
            existing?.referenceMode == ref.referenceMode &&
            existing?.referenceGradeHash == ref.referenceGradeHash
        matchReferenceSession = MatchReferenceSession(
            referenceURL: url,
            frameTime: ref.frameTime,
            shotSectionID: ref.shotSectionID,
            referenceMode: ref.referenceMode,
            referenceGradeHash: ref.referenceGradeHash,
            displayName: name,
            compareMode: mode,
            previewImage: sameSource ? existing?.previewImage : nil,
            referenceIsHDR: sameSource ? (existing?.referenceIsHDR ?? false) : false,
            thumbnailImage: sameSource ? existing?.thumbnailImage : nil,
            loadingPreview: !sameSource || existing?.previewImage == nil,
            loadError: nil
        )
        if !sameSource || existing?.previewImage == nil {
            refreshMatchReferencePreview()
        }
    }

    /// Toggles side-by-side reference comparison on/off for the active Shot Match layer (`⌥V`).
    func toggleMatchReferenceComparison() {
        if isComparingMatchReference {
            endMatchReferenceComparison()
        } else if viewerReferenceCompareAllowed, !shotMatchState.isRunning,
                  activeShotMatch?.reference.path?.isEmpty == false {
            beginMatchReferenceComparison()
        }
    }

    func setMatchReferenceCompareMode(_ mode: MatchReferenceCompareMode) {
        if mode == .off {
            endMatchReferenceComparison()
            return
        }
        if var session = matchReferenceSession {
            session.compareMode = mode
            matchReferenceSession = session
        } else {
            beginMatchReferenceComparison(mode: mode)
        }
    }

    /// Switches the reference comparison between `.graded` and `.source`, optionally recomputing the match.
    func setMatchReferenceMode(_ mode: ShotMatchReference.Mode, recompute: Bool = true) {
        if recompute, activeShotMatch != nil {
            recomputeActiveShotMatch(referenceMode: mode)
            return
        }
        if var session = matchReferenceSession, session.referenceMode != mode {
            session.referenceMode = mode
            session.referenceGradeHash = nil
            session.previewImage = nil
            session.referenceIsHDR = false
            session.loadingPreview = true
            session.loadError = nil
            matchReferenceSession = session
            refreshMatchReferencePreview()
        }
    }

    /// Exits reference comparison and releases the preview image immediately to keep GPU/RAM bounded.
    func endMatchReferenceComparison() {
        shotMatchRuntime.previewRequestID &+= 1
        shotMatchRuntime.previewTask?.cancel()
        shotMatchRuntime.previewTask = nil
        if matchReferenceSession != nil {
            matchReferenceSession = nil
        }
    }

    /// Renders the active `matchReferenceSession` frame off the main actor (capped to `maxLongEdge`).
    func refreshMatchReferencePreview(maxLongEdge: CGFloat = 2560) {
        guard var session = matchReferenceSession else { return }
        shotMatchRuntime.previewRequestID &+= 1
        let requestID = shotMatchRuntime.previewRequestID
        shotMatchRuntime.previewTask?.cancel()

        session.loadingPreview = true
        session.loadError = nil
        matchReferenceSession = session

        let refURL = session.referenceURL
        let frameTime = session.frameTime
        let shotSectionID = session.shotSectionID
        let refMode = session.referenceMode
        let refGradeHash = session.referenceGradeHash
        let cappedEdge = max(64, Int(maxLongEdge.rounded()))

        shotMatchRuntime.previewTask = Task { [weak self] in
            guard let self else { return }
            let refKey = LibraryPathKey.normalizedFilePath(refURL.path)
            if self.saveEnabled, !self.loadedLibraryFiles.contains(refKey) {
                await self.loadLibrarySlice(forFiles: [refURL])
                guard self.shotMatchRuntime.previewRequestID == requestID, !Task.isCancelled else { return }
                guard let current = self.matchReferenceSession,
                      current.referenceURL == refURL,
                      current.frameTime == frameTime,
                      current.shotSectionID == shotSectionID,
                      current.referenceMode == refMode,
                      current.referenceGradeHash == refGradeHash else { return }
            }
            let refGrade: Grade = {
                var resolved = self.resolvedGradeForReference(refURL)
                if refURL == self.selection {
                    self.stripTargetOwnShotMatch(from: &resolved, targetShotID: self.activeShotMatchScopeSectionID)
                }
                return resolved
            }()
            let request = Task.detached(priority: .userInitiated) {
                await Result {
                    try await Self.renderReferencePreviewOffMain(
                        url: refURL,
                        grade: refGrade,
                        frameTime: frameTime,
                        shotSectionID: shotSectionID,
                        mode: refMode,
                        maxLongEdge: cappedEdge
                    )
                }
            }
            let outcome: Result<(preview: CGImage, thumbnail: CGImage?, isHDR: Bool), Error> =
                await withTaskCancellationHandler(
                    operation: { await request.value },
                    onCancel: { request.cancel() }
                )

            guard self.shotMatchRuntime.previewRequestID == requestID, !Task.isCancelled else { return }
            self.shotMatchRuntime.previewTask = nil
            guard var current = self.matchReferenceSession,
                  current.referenceURL == refURL,
                  current.frameTime == frameTime,
                  current.shotSectionID == shotSectionID,
                  current.referenceMode == refMode,
                  current.referenceGradeHash == refGradeHash else { return }
            current.loadingPreview = false
            switch outcome {
            case .success(let rendered):
                current.previewImage = rendered.preview
                current.referenceIsHDR = rendered.isHDR
                current.thumbnailImage = rendered.thumbnail
                current.loadError = nil
            case .failure(let error):
                current.loadError = FailureText.plainReason(for: error)
            }
            self.matchReferenceSession = current
        }
    }

    // MARK: - Lifecycle & Edit Labelling

    /// Called from `Workspace.selection.didSet`: cancels any in-flight single match and releases reference preview.
    func shotMatchSelectionChanged() {
        if case .matchingSingle = shotMatchState.phase {
            cancelShotMatchWork(finishDetail: "Stopped because another file was opened.")
        }
        shotMatchState.pickReferenceMode = false
        shotMatchState.isPickerPresented = false
        shotMatchState.pendingReference = nil
        shotMatchState.singleErrorMessage = nil
        shotMatchState.singleLastSummary = nil
        endMatchReferenceComparison()
        refreshActiveShotMatchStale()
    }

    func labelShotMatchEdit(from original: Grade) -> (label: String, scope: EditScope) {
        labelShotMatchEdit(from: original, to: grade)
    }

    func labelShotMatchEditIfOnlyShotMatchChanged(from original: Grade) -> (label: String, scope: EditScope)? {
        guard original.shotGrades != grade.shotGrades, original.picture == grade.picture else { return nil }
        let changedSections = original.shotGrades.sectionIDs.union(grade.shotGrades.sectionIDs).filter {
            original.shotGrades[$0] != grade.shotGrades[$0]
        }
        let pictureChanged = changedSections.contains {
            original.shotGrades.pictureDelta(for: $0) != grade.shotGrades.pictureDelta(for: $0)
        }
        let matchChanged = changedSections.contains {
            original.shotGrades.shotMatch(for: $0) != grade.shotGrades.shotMatch(for: $0)
        }
        guard matchChanged && !pictureChanged else { return nil }
        if let selection {
            let change = EditHistoryChange(media: selection, before: original, after: grade)
            return (change.inferredLabel, .styles)
        }
        return ("Adjust Shot Match", .styles)
    }

    // MARK: - Private Helpers

    private struct ResolvedReference {
        let input: ShotMatchInput
        let displayName: String
    }

    private func labelShotMatchEdit(from before: Grade, to after: Grade) -> (label: String, scope: EditScope) {
        if let selection {
            let change = EditHistoryChange(media: selection, before: before, after: after)
            return (change.inferredLabel, change.inferredScope ?? .styles)
        }
        return ("Adjust Shot Match", .styles)
    }

    private func resolvedGradeForReference(_ url: URL, prefetchIfUnloaded: Bool = true) -> Grade {
        let standardized = url.standardizedFileURL
        let key = LibraryPathKey.normalizedFilePath(standardized.path)
        if prefetchIfUnloaded, saveEnabled, !loadedLibraryFiles.contains(key) {
            prefetchLibraryFiles([standardized]) { [weak self] in
                self?.refreshActiveShotMatchStale()
            }
        }
        if standardized == selection || decisions[standardized] != nil ||
            librarySlice.edits[key] != nil || media.contains(standardized) {
            return resolvedGrade(for: standardized)
        }
        var fallback = Grade()
        fallback.input = PreviewMedia.defaultInput(for: standardized, inherited: nil)
        fallback.autoMode = .off
        return fallback
    }

    private func resolveShotMatchReference(
        _ source: ShotMatchReferenceSource,
        defaultTargetURL: URL?,
        targetShotID: UUID?,
        prefetchIfUnloaded: Bool = true
    ) -> ResolvedReference? {
        switch source {
        case .file(let url, let frameTime, let shotSectionID):
            let standardized = url.standardizedFileURL
            guard standardized.isFileURL,
                  FileManager.default.isReadableFile(atPath: standardized.mediaFile.path),
                  MediaFiles.isMedia(standardized) else {
                return nil
            }
            let isVideo = GradeEngine.isVideo(standardized)
            let resolvedTime: Double?
            if isVideo {
                if let frameTime, frameTime.isFinite {
                    resolvedTime = max(0, frameTime)
                } else if defaultTargetURL != nil, standardized == selection {
                    resolvedTime = max(0, playhead)
                } else {
                    resolvedTime = nil
                }
            } else {
                resolvedTime = nil
            }
            var refGrade = resolvedGradeForReference(standardized, prefetchIfUnloaded: prefetchIfUnloaded)
            if let defaultTargetURL, standardized == defaultTargetURL.standardizedFileURL {
                stripTargetOwnShotMatch(from: &refGrade, targetShotID: targetShotID)
            }
            let baseName = media.contains(standardized) ? mediaTitle(standardized) : standardized.itemName
            let name: String
            if isVideo, standardized == selection,
               let shotSectionID, let index = shotIndex(for: shotSectionID) {
                name = "Shot \(index) (\(baseName))"
            } else {
                name = baseName
            }
            return ResolvedReference(
                input: ShotMatchInput(
                    url: standardized,
                    grade: refGrade,
                    frameTime: resolvedTime,
                    shotSectionID: isVideo ? shotSectionID : nil
                ),
                displayName: name
            )

        case .shotInCurrentClip(let sectionID):
            guard let url = defaultTargetURL, GradeEngine.isVideo(url),
                  let shot = shotPictureShots.first(where: { $0.sectionID == sectionID }) else {
                return nil
            }
            let midpoint = 0.5 * (shot.startTime.seconds + shot.endTime.seconds)
            var refGrade = resolvedGrade(for: url)
            stripTargetOwnShotMatch(from: &refGrade, targetShotID: targetShotID)
            return ResolvedReference(
                input: ShotMatchInput(
                    url: url.standardizedFileURL,
                    grade: refGrade,
                    frameTime: midpoint.isFinite ? max(0, midpoint) : nil,
                    shotSectionID: sectionID
                ),
                displayName: "Shot \(shot.index) (\(mediaTitle(url)))"
            )
        }
    }

    private func cancelShotMatchWork(finishDetail: String?) {
        shotMatchRuntime.requestID &+= 1
        shotMatchRuntime.task?.cancel()
        shotMatchRuntime.task = nil
        shotMatchRuntime.spinnerTask?.cancel()
        shotMatchRuntime.spinnerTask = nil
        let delayedJob = shotMatchRuntime.delayedJob
        shotMatchRuntime.delayedJob = nil
        shotMatchState.phase = .idle
        shotMatchState.showSpinner = false
        delayedJob?.finish(state: .cancelled, detail: finishDetail)
        if let jobID = shotMatchRuntime.jobID {
            jobs.finish(jobID, state: .cancelled, detail: finishDetail)
            shotMatchRuntime.jobID = nil
        }
    }

    private func finishSingleShotMatch(
        _ outcome: Result<ShotMatchResult, Error>,
        targetURL: URL,
        targetShotID: UUID?,
        reference: ResolvedReference,
        referenceMode: ShotMatchReference.Mode,
        openComparison: Bool
    ) {
        shotMatchRuntime.task = nil
        shotMatchRuntime.spinnerTask?.cancel()
        shotMatchRuntime.spinnerTask = nil
        let delayedJob = shotMatchRuntime.delayedJob
        shotMatchRuntime.delayedJob = nil
        shotMatchState.phase = .idle
        shotMatchState.showSpinner = false

        let result: ShotMatchResult
        switch outcome {
        case .failure(let error):
            if error is CancellationError {
                delayedJob?.finish(state: .cancelled)
                syncMatchReferenceSession()
                return
            }
            let failure = FailureText(doing: "match the frame", unaffected: "Nothing was changed.", error: error)
            shotMatchState.singleErrorMessage = failure.text
            report(failure, delayed: delayedJob)
            syncMatchReferenceSession()
            return
        case .success(let value):
            result = value
        }

        guard selection == targetURL else {
            delayedJob?.finish(state: .cancelled)
            return
        }

        if let skippedReason = result.skippedReason {
            let summary = "Left as before: \(skippedReason)."
            shotMatchState.singleErrorMessage = nil
            succeeded(doing: "match the frame")
            shotMatchState.singleLastSummary = summary
            status = summary
            delayedJob?.finish(detail: summary)
            syncMatchReferenceSession()
            luttyAnnounce(summary)
            return
        }

        var layer = result.layer
        layer.reference.sourceSummary = reference.displayName

        var next = grade
        let label: String
        if let targetShotID {
            guard next.timeline.keptSectionIDs.contains(targetShotID) else {
                let message = "The target shot is no longer on the timeline."
                shotMatchState.singleErrorMessage = message
                status = message
                delayedJob?.finish(state: .failed, detail: message)
                syncMatchReferenceSession()
                return
            }
            next.shotGrades.setShotMatch(layer, for: targetShotID)
            let index = shotIndex(for: targetShotID)
            label = index.map { "Match Shot \($0) to \(reference.displayName)" } ?? "Match Shot to \(reference.displayName)"
        } else {
            next.shotMatch = layer
            label = "Match to \(reference.displayName)"
        }

        edit(label, scope: .styles, grade: next)
        LuttySectionRegistry.open("styles.controls")
        tutorials.perform(.selectMatchReference)
        shotMatchState.singleErrorMessage = nil
        succeeded(doing: "match the frame")
        let summary = "Matched to \(reference.displayName)."
        shotMatchState.singleLastSummary = summary
        status = summary
        delayedJob?.finish(detail: summary)

        if openComparison || isComparingMatchReference {
            let mode = matchReferenceSession?.compareMode ?? .sideBySide
            beginMatchReferenceComparison(reference: layer.reference, mode: mode == .off ? .sideBySide : mode)
        }
        refreshActiveShotMatchStale()
    }

    private func finishBatchShotMatch(
        _ outcome: Result<[(url: URL, result: Result<ShotMatchResult, Error>)], Error>,
        originals: [(url: URL, grade: Grade)],
        referenceURL: URL,
        referenceName: String,
        jobID: UUID
    ) {
        shotMatchRuntime.task = nil
        shotMatchRuntime.jobID = nil
        shotMatchState.phase = .idle
        shotMatchState.showSpinner = false

        let items: [(url: URL, result: Result<ShotMatchResult, Error>)]
        switch outcome {
        case .failure(let error):
            if error is CancellationError {
                jobs.finish(jobID, state: .cancelled, detail: "Cancelled. Nothing was changed.")
                status = "Batch Shot Match cancelled."
                return
            }
            let failure = FailureText(doing: "match these files", unaffected: "Nothing was changed.", error: error)
            shotMatchState.batchErrorMessage = failure.text
            report(failure, job: jobID)
            return
        case .success(let value):
            items = value
        }

        let currentLibrary = Set(media)
        let originalsByURL = Dictionary(uniqueKeysWithValues: originals.map { ($0.url, $0.grade) })
        var changes: [EditHistoryChange] = []
        var updatedGrades: [URL: Grade] = [:]
        var skipped: [(URL, String)] = []
        var failures: [(URL, String)] = []

        for item in items {
            switch item.result {
            case .failure(let error):
                failures.append((item.url, FailureText.plainReason(for: error)))
            case .success(let solved):
                if let skippedReason = solved.skippedReason {
                    skipped.append((item.url, skippedReason))
                    continue
                }
                guard currentLibrary.contains(item.url), let original = originalsByURL[item.url] else {
                    failures.append((item.url, "The file is no longer in the library."))
                    continue
                }
                var layer = solved.layer
                let current = resolvedGrade(for: item.url)
                var measured = original, now = current
                if layer.reference.referenceMode == .light {
                    // Another look or crop chosen meanwhile is not part of the light.
                    (measured, now) = (original.withoutLook, current.withoutLook)
                    (measured.crop, measured.cropRectangle, measured.customCropRatio) = (now.crop, now.cropRectangle, now.customCropRatio)
                }
                guard EditHistoryChange(media: item.url, before: measured, after: now).inferredScope == nil else {
                    failures.append((item.url, "The file was edited while Shot Match was running."))
                    continue
                }
                layer.reference.sourceSummary = referenceName
                var after = current
                after.shotMatch = layer
                changes.append(EditHistoryChange(media: item.url, before: current, after: after))
                updatedGrades[item.url] = after
            }
        }

        guard failures.isEmpty else {
            let reason = failures.first.map {
                "\(failures.count) of \(originals.count) failed. \($0.0.lastPathComponent): \($0.1)"
            } ?? "No file could be matched."
            let failure = FailureText(doing: "match these files", unaffected: "Nothing was changed.", reason: reason)
            shotMatchState.batchErrorMessage = failure.text
            report(failure, job: jobID)
            return
        }

        shotMatchState.batchSkippedCount = skipped.count
        if changes.isEmpty {
            guard !skipped.isEmpty else {
                let failure = FailureText(doing: "match these files", unaffected: "Nothing was changed.",
                                          reason: "No file could be matched.")
                shotMatchState.batchErrorMessage = failure.text
                report(failure, job: jobID)
                return
            }
            let summary = "Nothing was matched. \(Self.skippedBatchNote(count: skipped.count, reason: skipped[0].1))"
            shotMatchState.batchErrorMessage = nil
            succeeded(doing: "match these files")
            shotMatchState.batchLastSummary = summary
            status = summary
            jobs.finish(jobID, detail: summary)
            luttyAnnounce(summary)
            if tutorials.includesTutorialSamples(Set(originals.map(\.url) + [referenceURL])) {
                tutorials.perform(.apply)
            }
            return
        }

        let count = changes.count
        let label = "Match \(count) \(count == 1 ? "Item" : "Items") to \(referenceName)"
        applyGradeChanges(changes, grades: updatedGrades, label: label, scope: .batch)
        syncMatchReferenceSession()
        let summary: String
        if skipped.isEmpty {
            summary = "Matched \(count) \(count == 1 ? "item" : "items") to \(referenceName). Undo restores them all."
        } else {
            summary = "Matched \(count) \(count == 1 ? "item" : "items") to \(referenceName). \(Self.skippedBatchNote(count: skipped.count, reason: skipped[0].1))"
        }
        shotMatchState.batchErrorMessage = nil
        succeeded(doing: "match these files")
        shotMatchState.batchLastSummary = summary
        status = summary
        jobs.finish(jobID, detail: summary)
        luttyAnnounce(summary)
        if tutorials.includesTutorialSamples(Set(originals.map(\.url) + [referenceURL])) {
            tutorials.perform(.apply)
        }
    }

    private static func skippedBatchNote(count: Int, reason: String) -> String {
        if count == 1 {
            return "1 file left as before: \(reason)."
        }
        let pluralReason = switch reason {
        case ShotMatchLightLimits.differentSceneReason: "their scenes are too different"
        case ShotMatchLightLimits.nothingToCompareReason: "they have nothing to compare"
        default: reason
        }
        return "\(count) files left as before: \(pluralReason)."
    }

    private nonisolated static func renderReferencePreviewOffMain(
        url: URL,
        grade: Grade,
        frameTime: Double?,
        shotSectionID: UUID?,
        mode: ShotMatchReference.Mode,
        maxLongEdge: Int
    ) async throws -> (preview: CGImage, thumbnail: CGImage?, isHDR: Bool) {
        try Task.checkCancellation()
        let engine = GradeEngine()
        let isVideo = GradeEngine.isVideo(url)
        let prepared: Grade
        if mode == .source {
            var sourceOnly = grade
            sourceOnly.input = grade.input.supported(for: url)
            if !isVideo { sourceOnly.technicalLook = nil }
            prepared = sourceOnly
        } else {
            prepared = try await engine.preparedGrade(for: url, with: mode == .light ? grade.withoutLook : grade)
        }
        try Task.checkCancellation()

        let rendered: CIImage
        let referenceIsHDR: Bool
        if isVideo {
            let asset = try await MediaFormats.prepareVideoAsset(url)
            let track = try await asset.loadTracks(withMediaType: .video).first
            let descriptions = (try? await track?.load(.formatDescriptions)) ?? []
            let candidateTimes: [Double]
            if let frameTime, frameTime.isFinite {
                candidateTimes = [max(0, frameTime)]
            } else if let representative = try? await ShotMatcher.representativeVideoSampleTimes(
                url: url,
                grade: prepared,
                shotSectionID: shotSectionID
            ), !representative.isEmpty {
                candidateTimes = representative
            } else {
                candidateTimes = [0]
            }
            var chosenFrame: (image: CIImage, time: Double, isGap: Bool, pictureOwner: UUID?)?
            var lastError: Error?
            for time in candidateTimes {
                try Task.checkCancellation()
                do {
                    let frame = try await engine.editedVideoFrameWithOwner(from: url, at: time, with: prepared)
                    if !frame.isGap {
                        chosenFrame = frame
                        break
                    }
                    if chosenFrame == nil { chosenFrame = frame }
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
            let frame: (image: CIImage, time: Double, isGap: Bool, pictureOwner: UUID?)
            if let chosenFrame {
                frame = chosenFrame
            } else {
                do {
                    frame = try await engine.editedVideoFrameWithOwner(from: url, at: 0, with: prepared)
                } catch {
                    throw lastError ?? error
                }
            }
            referenceIsHDR = !frame.isGap && ViewerSurface.isHighDynamicRange(
                sourceIsTaggedHDR: ViewerSurface.isHighDynamicRange(descriptions),
                input: prepared.input
            )
            let owner = shotSectionID ?? frame.pictureOwner
            rendered = engine.renderForShotMatchReference(
                frame.image,
                with: prepared,
                mode: mode,
                at: frame.time,
                pictureOwner: owner,
                sourceIsHDR: referenceIsHDR
            )
        } else {
            referenceIsHDR = false
            let still = try engine.openStill(
                url,
                preview: true,
                lensCorrection: prepared.geometry.rawLensCorrection,
                input: prepared.input
            )
            rendered = engine.renderForShotMatchReference(
                still,
                with: prepared,
                mode: mode,
                at: nil,
                pictureOwner: nil
            )
        }
        try Task.checkCancellation()

        // Rasterize once off-main to a half-float CGImage so viewer redraws sample a flat Sendable texture
        // instead of re-evaluating RAW development / video decode / grade graphs every frame.
        let scaled = PreviewMedia.scaled(rendered, longEdge: maxLongEdge)
        guard let preview = engine.context.createCGImage(
            scaled,
            from: scaled.extent,
            format: .RGBAh,
            colorSpace: GradeEngine.rec709
        ) else {
            throw LuttyError.message("Could not rasterize reference preview.")
        }
        let previewCI = CIImage(cgImage: preview, options: [CIImageOption.colorSpace: GradeEngine.rec709])
        let thumbImage = PreviewMedia.scaled(previewCI, longEdge: 160)
        let thumbnail = engine.context.createCGImage(
            thumbImage,
            from: thumbImage.extent,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
        return (preview, thumbnail, referenceIsHDR)
    }
}
