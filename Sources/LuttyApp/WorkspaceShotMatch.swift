import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI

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
    var displayName: String
    var compareMode: MatchReferenceCompareMode = .sideBySide
    /// Reference frame rendered through `GradeEngine.renderForShotMatchReference`, capped to viewer backing size.
    var previewImage: CIImage?
    /// Compact thumbnail for the Styles inspector Match Layer card.
    var thumbnailImage: CGImage?
    var loadingPreview = false
    var loadError: String?

    var isComparingReference: Bool { compareMode != .off }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.referenceURL == rhs.referenceURL &&
            lhs.frameTime == rhs.frameTime &&
            lhs.shotSectionID == rhs.shotSectionID &&
            lhs.referenceMode == rhs.referenceMode &&
            lhs.displayName == rhs.displayName &&
            lhs.compareMode == rhs.compareMode &&
            lhs.previewImage === rhs.previewImage &&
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
    /// Styles' Match to… popover is open (`openMatchPicker()`, `⌥M`, `ui action open-match-picker`).
    var isPickerPresented = false
    /// A reference chosen with the media selector's Use as Match Reference, offered first in the picker.
    var pendingReference: URL?
    var errorMessage: String?
    var lastSummary: String?

    var isRunning: Bool { phase != .idle }
}

/// Non-published task and job handles owned by `Workspace` for Shot Match operations.
@MainActor
final class ShotMatchRuntime {
    var task: Task<Void, Never>?
    var spinnerTask: Task<Void, Never>?
    var jobTask: Task<Void, Never>?
    var previewTask: Task<Void, Never>?
    var requestID: UInt64 = 0
    var previewRequestID: UInt64 = 0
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
    var activeShotMatch: ShotMatchLayer? {
        if let sectionID = activeShotMatchScopeSectionID {
            return grade.shotGrades.shotMatch(for: sectionID)
        }
        return grade.shotMatch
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

    /// True when the active match was computed in `.graded` mode against a reference item in the library
    /// whose grade has since changed (Stage 3 highlights the Recompute button with an amber dot).
    var isActiveShotMatchStale: Bool {
        guard let match = activeShotMatch,
              match.reference.referenceMode == .graded,
              let path = match.reference.path,
              let recordedHash = match.reference.referenceGradeHash else {
            return false
        }
        let refURL = URL(fileURLWithPath: path).standardizedFileURL
        guard refURL == selection || decisions[refURL] != nil || snapshot.edits[refURL.path] != nil || media.contains(refURL) else {
            return false
        }
        let currentGrade = resolvedGrade(for: refURL)
        let currentHash = GradeEngine.shotMatchGradeHash(
            for: currentGrade,
            sourceURL: refURL,
            role: .reference,
            referenceMode: .graded,
            pictureOwner: match.reference.shotSectionID
        )
        return currentHash != recordedHash
    }

    // MARK: - Compute & Apply (Single / Per-Shot)

    /// Computes and applies a Shot Match layer for the current item (or specified/active shot) against `reference`.
    /// Runs solving off the main actor with cancellable `BackgroundJobs` progress (> 500 ms) and commits as one
    /// undoable, Automation-recorded `.styles` edit.
    func applyShotMatch(
        from reference: ShotMatchReferenceSource,
        referenceMode: ShotMatchReference.Mode = .graded,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto,
        shotSectionID: UUID? = nil,
        openComparison: Bool = true
    ) {
        guard let targetURL = selection else {
            shotMatchState.errorMessage = "Select a photo or video to match."
            status = "Select a photo or video to match."
            return
        }
        let targetShotID = shotSectionID ?? activeShotMatchScopeSectionID
        if let targetShotID {
            guard isVideo, grade.timeline.keptSectionIDs.contains(targetShotID) else {
                let message = "Move the playhead onto a shot before matching it."
                shotMatchState.errorMessage = message
                status = message
                return
            }
        }
        guard let resolvedRef = resolveShotMatchReference(reference, defaultTargetURL: targetURL) else {
            let message = "Could not read reference frame."
            shotMatchState.errorMessage = message
            status = message
            return
        }

        cancelShotMatchWork(finishDetail: nil)
        shotMatchState.pickReferenceMode = false
        shotMatchState.isPickerPresented = false
        shotMatchState.errorMessage = nil
        shotMatchState.lastSummary = nil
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
        let referenceInput = resolvedRef.input
        let referenceName = resolvedRef.displayName
        status = "Matching to \(referenceName)…"

        // Delayed inline spinner (> 150 ms) and BackgroundJobs row (> 500 ms).
        shotMatchRuntime.spinnerTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, self.shotMatchRuntime.requestID == requestID,
                  self.shotMatchState.phase == .matchingSingle else { return }
            self.shotMatchState.showSpinner = true
        }
        shotMatchRuntime.jobTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, self.shotMatchRuntime.requestID == requestID,
                  self.shotMatchState.phase == .matchingSingle,
                  self.shotMatchRuntime.jobID == nil else { return }
            self.shotMatchRuntime.jobID = self.jobs.start(
                "Shot Match",
                kind: .media,
                detail: "Matching to \(referenceName)",
                cancellation: { [weak self] in self?.cancelShotMatch() }
            )
        }

        shotMatchRuntime.task = Task { [weak self] in
            let request = Task.detached(priority: .userInitiated) {
                let matcher = ShotMatcher(engine: GradeEngine(), useCache: true)
                return await Result {
                    try await matcher.matchWithResult(
                        target: targetInput,
                        reference: referenceInput,
                        referenceMode: referenceMode,
                        options: options,
                        skinAwareMode: skinAwareMode
                    )
                }
            }
            let outcome: Result<ShotMatchResult, Error> = await withTaskCancellationHandler(
                operation: { await request.value },
                onCancel: { request.cancel() }
            )

            guard let self, self.shotMatchRuntime.requestID == requestID, !Task.isCancelled else { return }
            self.finishSingleShotMatch(
                outcome,
                targetURL: targetURL,
                targetShotID: targetShotID,
                reference: resolvedRef,
                referenceMode: referenceMode,
                openComparison: openComparison
            )
        }
    }

    /// Recomputes the active Shot Match layer against its stored reference, preserving current blend options.
    func recomputeActiveShotMatch(referenceMode overrideMode: ShotMatchReference.Mode? = nil) {
        guard let existing = activeShotMatch, let path = existing.reference.path, !path.isEmpty else {
            shotMatchState.errorMessage = "No match reference to recompute from."
            return
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let mode = overrideMode ?? existing.reference.referenceMode
        applyShotMatch(
            from: .file(url: url, frameTime: existing.reference.frameTime, shotSectionID: existing.reference.shotSectionID),
            referenceMode: mode,
            options: existing.options,
            skinAwareMode: existing.options.skinAware ? .on : .off,
            shotSectionID: activeShotMatchScopeSectionID,
            openComparison: isComparingMatchReference
        )
    }

    // MARK: - Compute & Apply (Batch Selection)

    /// Matches every target in `targets` (or `selectedTargets`) to `reference` in one cancellable
    /// `BackgroundJobs` task with bounded concurrency (max 4), committing all results as one `.batch` undo entry.
    func matchSelectedMedia(
        to reference: ShotMatchReferenceSource,
        targets explicitTargets: Set<URL>? = nil,
        referenceMode: ShotMatchReference.Mode = .graded,
        options: ShotMatchOptions = ShotMatchOptions(),
        skinAwareMode: ShotMatchSkinAwareMode = .auto
    ) {
        guard let resolvedRef = resolveShotMatchReference(reference, defaultTargetURL: selection) else {
            let message = "Could not read reference frame."
            shotMatchState.errorMessage = message
            status = message
            return
        }
        let refURL = resolvedRef.input.url.standardizedFileURL
        let rawTargets = explicitTargets ?? selectedTargets
        let orderedTargets = LibrarySelection.ordered(rawTargets, shown: visibleMedia, library: media)
            .filter { $0.standardizedFileURL != refURL }
        guard !orderedTargets.isEmpty else {
            let message = "Select at least one other photo or clip to match to \(resolvedRef.displayName)."
            shotMatchState.errorMessage = message
            status = message
            return
        }

        cancelShotMatchWork(finishDetail: nil)
        shotMatchState.pickReferenceMode = false
        shotMatchState.errorMessage = nil
        shotMatchState.lastSummary = nil
        shotMatchState.phase = .matchingBatch(completed: 0, total: orderedTargets.count)
        shotMatchState.showSpinner = false

        shotMatchRuntime.requestID &+= 1
        let requestID = shotMatchRuntime.requestID
        let referenceInput = resolvedRef.input
        let referenceName = resolvedRef.displayName
        let snapshots: [(url: URL, grade: Grade)] = orderedTargets.map { ($0, resolvedGrade(for: $0)) }
        let total = snapshots.count

        let jobID = jobs.start(
            "Match Selected to \(referenceName)",
            kind: .media,
            detail: "0 of \(total)",
            cancellation: { [weak self] in self?.cancelShotMatch() }
        )
        jobs.update(jobID, completed: 0, total: total)
        shotMatchRuntime.jobID = jobID
        status = "Matching \(total) \(total == 1 ? "item" : "items") to \(referenceName)…"

        let concurrency = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
        shotMatchRuntime.task = Task { [weak self] in
            let request = Task.detached(priority: .userInitiated) { [weak self] in
                let matcher = ShotMatcher(engine: GradeEngine(), useCache: true)
                var resultsByIndex = [Result<ShotMatchLayer, Error>?](repeating: nil, count: snapshots.count)
                var completed = 0
                return await Result {
                    try await withThrowingTaskGroup(of: (Int, Result<ShotMatchLayer, Error>).self) { group in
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
                                    let layer = try await matcher.match(
                                        target: input,
                                        reference: referenceInput,
                                        referenceMode: referenceMode,
                                        options: options,
                                        skinAwareMode: skinAwareMode
                                    )
                                    return (index, .success(layer))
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
            let batchOutcome: Result<[(url: URL, result: Result<ShotMatchLayer, Error>)], Error> =
                await withTaskCancellationHandler(
                    operation: { await request.value },
                    onCancel: { request.cancel() }
                )

            guard let self, self.shotMatchRuntime.requestID == requestID, !Task.isCancelled else { return }
            self.finishBatchShotMatch(
                batchOutcome,
                originals: snapshots,
                referenceName: referenceName,
                jobID: jobID
            )
        }
    }

    /// Cancels any running single-item or batch Shot Match job.
    func cancelShotMatch() {
        guard shotMatchState.isRunning else { return }
        cancelShotMatchWork(finishDetail: "Cancelled. Nothing was changed.")
        shotMatchState.errorMessage = nil
        shotMatchState.lastSummary = "Shot Match cancelled. Nothing was changed."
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
        let targetShotID = explicitShotID ?? activeShotMatchScopeSectionID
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

    func setShotMatchSkinAware(_ enabled: Bool, shotSectionID: UUID? = nil) {
        updateShotMatch(
            shotSectionID: shotSectionID,
            label: enabled ? "Enable Skin-Aware Match" : "Disable Skin-Aware Match",
            coalescing: false
        ) { $0.options.skinAware = enabled }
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
        let targetShotID = explicitShotID ?? activeShotMatchScopeSectionID
        var next = grade
        if let targetShotID {
            guard next.shotGrades.shotMatch(for: targetShotID) != nil else { return }
            next.shotGrades.setShotMatch(nil, for: targetShotID)
        } else {
            guard next.shotMatch != nil else { return }
            next.shotMatch = nil
        }
        edit("Remove Shot Match", scope: .styles, grade: next)
        if activeShotMatch == nil {
            endMatchReferenceComparison()
        }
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
        guard !changes.isEmpty else {
            status = "None of the selected items have a Shot Match."
            return
        }
        applyGradeChanges(changes, grades: updated, label: "Clear Shot Match", scope: .batch)
        if activeShotMatch == nil {
            endMatchReferenceComparison()
        }
        let count = changes.count
        status = "Cleared Shot Match from \(count) \(count == 1 ? "item" : "items")."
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
            shotMatchState.errorMessage = "No reference frame available for comparison."
            return
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let name = ref.sourceSummary ?? mediaTitle(url)
        let existing = matchReferenceSession
        let sameSource = existing?.referenceURL == url &&
            existing?.frameTime == ref.frameTime &&
            existing?.shotSectionID == ref.shotSectionID &&
            existing?.referenceMode == ref.referenceMode
        matchReferenceSession = MatchReferenceSession(
            referenceURL: url,
            frameTime: ref.frameTime,
            shotSectionID: ref.shotSectionID,
            referenceMode: ref.referenceMode,
            displayName: name,
            compareMode: mode,
            previewImage: sameSource ? existing?.previewImage : nil,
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
        } else if activeShotMatch != nil {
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
        if var session = matchReferenceSession, session.referenceMode != mode {
            session.referenceMode = mode
            session.previewImage = nil
            session.loadingPreview = true
            session.loadError = nil
            matchReferenceSession = session
            refreshMatchReferencePreview()
        }
        if recompute, activeShotMatch != nil {
            recomputeActiveShotMatch(referenceMode: mode)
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
        let refGrade = resolvedGradeForReference(refURL)
        let cappedEdge = max(64, Int(maxLongEdge.rounded()))

        shotMatchRuntime.previewTask = Task { [weak self] in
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
            let outcome: Result<(preview: CIImage, thumbnail: CGImage?), Error> =
                await withTaskCancellationHandler(
                    operation: { await request.value },
                    onCancel: { request.cancel() }
                )

            guard let self, self.shotMatchRuntime.previewRequestID == requestID, !Task.isCancelled else { return }
            self.shotMatchRuntime.previewTask = nil
            guard var current = self.matchReferenceSession,
                  current.referenceURL == refURL,
                  current.referenceMode == refMode else { return }
            current.loadingPreview = false
            switch outcome {
            case .success(let rendered):
                current.previewImage = rendered.preview
                current.thumbnailImage = rendered.thumbnail
                current.loadError = nil
            case .failure(let error):
                current.loadError = error.localizedDescription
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
        shotMatchState.errorMessage = nil
        endMatchReferenceComparison()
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

    private func resolvedGradeForReference(_ url: URL) -> Grade {
        let standardized = url.standardizedFileURL
        if standardized == selection || decisions[standardized] != nil ||
            snapshot.edits[standardized.path] != nil || media.contains(standardized) {
            return resolvedGrade(for: standardized)
        }
        var fallback = Grade()
        fallback.input = PreviewMedia.defaultInput(for: standardized, inherited: nil)
        fallback.autoMode = .off
        return fallback
    }

    private func resolveShotMatchReference(
        _ source: ShotMatchReferenceSource,
        defaultTargetURL: URL?
    ) -> ResolvedReference? {
        switch source {
        case .file(let url, let frameTime, let shotSectionID):
            let standardized = url.standardizedFileURL
            guard standardized.isFileURL,
                  FileManager.default.isReadableFile(atPath: standardized.path),
                  MediaFiles.isMedia(standardized) else {
                return nil
            }
            let isVideo = GradeEngine.isVideo(standardized)
            let resolvedTime: Double?
            if isVideo {
                if let frameTime, frameTime.isFinite {
                    resolvedTime = max(0, frameTime)
                } else if standardized == selection {
                    resolvedTime = max(0, playhead)
                } else {
                    resolvedTime = nil
                }
            } else {
                resolvedTime = nil
            }
            let refGrade = resolvedGradeForReference(standardized)
            let name = media.contains(standardized) ? mediaTitle(standardized) : standardized.lastPathComponent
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
            let refGrade = resolvedGrade(for: url)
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
        shotMatchRuntime.jobTask?.cancel()
        shotMatchRuntime.jobTask = nil
        shotMatchState.phase = .idle
        shotMatchState.showSpinner = false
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
        shotMatchRuntime.jobTask?.cancel()
        shotMatchRuntime.jobTask = nil
        shotMatchState.phase = .idle
        shotMatchState.showSpinner = false
        let jobID = shotMatchRuntime.jobID
        shotMatchRuntime.jobID = nil

        let result: ShotMatchResult
        switch outcome {
        case .failure(let error):
            if error is CancellationError {
                if let jobID { jobs.finish(jobID, state: .cancelled) }
                return
            }
            let message = "Could not match frame: \(error.localizedDescription)"
            shotMatchState.errorMessage = message
            status = message
            if let jobID { jobs.finish(jobID, state: .failed, detail: error.localizedDescription) }
            return
        case .success(let value):
            result = value
        }

        guard selection == targetURL else {
            if let jobID { jobs.finish(jobID, state: .cancelled) }
            return
        }

        var layer = result.layer
        layer.reference.sourceSummary = reference.displayName

        var next = grade
        let label: String
        if let targetShotID {
            guard next.timeline.keptSectionIDs.contains(targetShotID) else {
                let message = "The target shot is no longer on the timeline."
                shotMatchState.errorMessage = message
                status = message
                if let jobID { jobs.finish(jobID, state: .failed, detail: message) }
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
        shotMatchState.errorMessage = nil
        let summary = "Matched to \(reference.displayName)."
        shotMatchState.lastSummary = summary
        status = summary
        if let jobID { jobs.finish(jobID, detail: summary) }

        if openComparison || isComparingMatchReference {
            let mode = matchReferenceSession?.compareMode ?? .sideBySide
            beginMatchReferenceComparison(reference: layer.reference, mode: mode == .off ? .sideBySide : mode)
        }
    }

    private func finishBatchShotMatch(
        _ outcome: Result<[(url: URL, result: Result<ShotMatchLayer, Error>)], Error>,
        originals: [(url: URL, grade: Grade)],
        referenceName: String,
        jobID: UUID
    ) {
        shotMatchRuntime.task = nil
        shotMatchRuntime.jobID = nil
        shotMatchState.phase = .idle
        shotMatchState.showSpinner = false

        let items: [(url: URL, result: Result<ShotMatchLayer, Error>)]
        switch outcome {
        case .failure(let error):
            if error is CancellationError {
                jobs.finish(jobID, state: .cancelled, detail: "Cancelled. Nothing was changed.")
                status = "Batch Shot Match cancelled."
                return
            }
            let message = "Batch Shot Match failed: \(error.localizedDescription)"
            shotMatchState.errorMessage = message
            status = message
            jobs.finish(jobID, state: .failed, detail: error.localizedDescription)
            return
        case .success(let value):
            items = value
        }

        let currentLibrary = Set(media)
        let originalsByURL = Dictionary(uniqueKeysWithValues: originals.map { ($0.url, $0.grade) })
        var changes: [EditHistoryChange] = []
        var updatedGrades: [URL: Grade] = [:]
        var failures: [(URL, String)] = []

        for item in items {
            switch item.result {
            case .failure(let error):
                failures.append((item.url, error.localizedDescription))
            case .success(var layer):
                guard currentLibrary.contains(item.url), let original = originalsByURL[item.url] else {
                    failures.append((item.url, "The file is no longer in the library."))
                    continue
                }
                let current = resolvedGrade(for: item.url)
                guard EditHistoryChange(media: item.url, before: original, after: current).inferredScope == nil else {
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

        guard failures.isEmpty, !changes.isEmpty else {
            let message: String
            if let first = failures.first {
                message = "Nothing was changed: \(failures.count) of \(originals.count) failed (\(first.0.lastPathComponent): \(first.1))."
            } else {
                message = "Nothing was changed."
            }
            shotMatchState.errorMessage = message
            status = message
            jobs.finish(jobID, state: .failed, detail: message)
            return
        }

        let count = changes.count
        let label = "Match \(count) \(count == 1 ? "Item" : "Items") to \(referenceName)"
        applyGradeChanges(changes, grades: updatedGrades, label: label, scope: .batch)
        let summary = "Matched \(count) \(count == 1 ? "item" : "items") to \(referenceName). Undo restores them all."
        shotMatchState.errorMessage = nil
        shotMatchState.lastSummary = summary
        status = summary
        jobs.finish(jobID, detail: summary)
        AccessibilityNotification.Announcement(summary).post()
    }

    private nonisolated static func renderReferencePreviewOffMain(
        url: URL,
        grade: Grade,
        frameTime: Double?,
        shotSectionID: UUID?,
        mode: ShotMatchReference.Mode,
        maxLongEdge: Int
    ) async throws -> (preview: CIImage, thumbnail: CGImage?) {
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
            prepared = try await engine.preparedGrade(for: url, with: grade)
        }
        try Task.checkCancellation()

        let rendered: CIImage
        if isVideo {
            let time = frameTime.map { max(0, $0) } ?? 0
            let frame = try await engine.editedVideoFrameWithOwner(from: url, at: time, with: prepared)
            let owner = shotSectionID ?? frame.pictureOwner
            rendered = engine.renderForShotMatchReference(
                frame.image,
                with: prepared,
                mode: mode,
                at: frame.time,
                pictureOwner: owner
            )
        } else {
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

        let preview = PreviewMedia.scaled(rendered, longEdge: maxLongEdge)
        let thumbImage = PreviewMedia.scaled(preview, longEdge: 160)
        let thumbnail = engine.context.createCGImage(
            thumbImage,
            from: thumbImage.extent,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
        return (preview, thumbnail)
    }
}
