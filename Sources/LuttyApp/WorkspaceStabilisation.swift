import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI

/// Transient video-stabilisation session state kept off `Workspace` so progress and preview-solution updates
/// redraw only `StabilisationControls` and `CropOverlay`, without invalidating the whole workspace.
@MainActor
final class StabilisationSession: ObservableObject {
    enum State: Equatable {
        case idle
        case analysing(progress: Double)
        case ready(cached: Bool)
        case stale
        case failed(message: String)
    }

    @Published var state: State = .idle
    /// Monotonically incremented whenever the solved warps or bypass state change so `Viewer` redraws reliably.
    @Published var solutionRevision: UInt64 = 0
    /// Live solver preview updated during `cropEditing` handle drags and geometry slider drags.
    @Published var previewSolution: StabilisationSolution?
    @Published var lastElapsedMilliseconds: Double?
    /// In-camera stabilisation already applied to `source` (`EIS:RS` / `EIS:HS`), read off the main thread.
    @Published var cameraStabilisation: CameraStabilisation? = nil

    var source: URL?
    var cameraStabilisationTask: Task<Void, Never>?
    var cachedTrack: StabilisationMotionTrack?
    var cachedFingerprint: UnifyFileFingerprint?
    var cachedIncludesRollingShutter = false
    var task: Task<Void, Never>?
    var delayedJob: DelayedBackgroundJob?
    var schedulerJobID: UUID?
    var schedulerEventHandlerID: UUID?
    var analysisRequestID: UInt64 = 0
    var solvingSynchronously = false
    var failedRollingShutterLevel: StabilisationSettings.RollingShutterLevel?
    var pendingRollingShutterLevel: StabilisationSettings.RollingShutterLevel?
    var exportPreviewSolutionCache: (normalizedCrop: CGRect, solutionRevision: UInt64, solution: StabilisationSolution)?

    var isAnalysing: Bool {
        if case .analysing = state { return true }
        return false
    }

    func cancelAnalysis(jobs: BackgroundJobs, finishState: BackgroundJob.State = .cancelled) {
        _ = jobs
        analysisRequestID &+= 1
        task?.cancel()
        task = nil
        let delayedJob = self.delayedJob
        self.delayedJob = nil
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        schedulerJobID = nil
        delayedJob?.finish(state: finishState)
    }

    func reset(jobs: BackgroundJobs) {
        cancelAnalysis(jobs: jobs)
        cameraStabilisationTask?.cancel()
        cameraStabilisationTask = nil
        source = nil
        cachedTrack = nil
        cachedFingerprint = nil
        cachedIncludesRollingShutter = false
        failedRollingShutterLevel = nil
        pendingRollingShutterLevel = nil
        exportPreviewSolutionCache = nil
        if previewSolution != nil { previewSolution = nil }
        lastElapsedMilliseconds = nil
        if cameraStabilisation != nil { cameraStabilisation = nil }
        if state != .idle { state = .idle }
        solutionRevision &+= 1
    }
}

/// Key driving `.task(id: workspace.stabilisationTaskKey)` in `LuttyApp.swift`.
struct StabilisationTaskKey: Equatable {
    let source: URL?
    let isVideo: Bool
    let modified: Date?
    let enabled: Bool
    let rollingShutter: StabilisationSettings.RollingShutterLevel
    let needsSolution: Bool
    let sourceDurationMillis: Int64
    let sourceWidth: Int
    let sourceHeight: Int
}

@MainActor
extension Workspace {
    /// Drives `.task(id: workspace.stabilisationTaskKey) { await workspace.refreshStabilisation() }`.
    var stabilisationTaskKey: StabilisationTaskKey {
        let video = isVideo
        let asset = video ? selection : nil
        return StabilisationTaskKey(
            source: asset,
            isVideo: video,
            modified: asset.flatMap { mediaDates[$0] },
            enabled: grade.stabilisation.enabled,
            rollingShutter: grade.stabilisation.rollingShutter,
            needsSolution: video && grade.stabilisation.enabled && grade.stabilisationSolution == nil,
            sourceDurationMillis: video && sourceDuration.isFinite ? Int64((sourceDuration * 1000).rounded()) : 0,
            sourceWidth: Int(sourceSize.width.rounded()),
            sourceHeight: Int(sourceSize.height.rounded())
        )
    }

    /// Solution displayed by `StabilisationControls` and `CropOverlay`: uses the live crop-draft preview
    /// while `cropEditing` is active, and the committed `grade.stabilisationSolution` otherwise.
    var activeStabilisationSolution: StabilisationSolution? {
        if cropEditing {
            return stabilisationSession.previewSolution ?? grade.stabilisationSolution
        }
        return grade.stabilisationSolution
    }

    // MARK: - Selection, Cache & Staleness Lifecycle

    /// Cancels in-flight stabilisation work and clears session state when switching media.
    func stabilisationSelectionChanged() {
        stabilisationSession.reset(jobs: jobs)
    }

    /// Clears in-memory session track when the user empties the Analysis Cache; results already on screen stay
    /// until the next adjustment or reanalyse.
    func stabilisationCacheCleared() {
        stabilisationSession.cachedTrack = nil
        stabilisationSession.cachedFingerprint = nil
        stabilisationSession.cachedIncludesRollingShutter = false
        stabilisationSession.previewSolution = nil
        stabilisationSession.failedRollingShutterLevel = nil
        stabilisationSession.pendingRollingShutterLevel = nil
        stabilisationSession.exportPreviewSolutionCache = nil
        if !grade.stabilisation.enabled {
            stabilisationSession.state = .idle
        } else if grade.stabilisationSolution != nil {
            stabilisationSession.state = .ready(cached: false)
        }
    }

    /// Detects whether the selected source video file changed on disk (inode/mtime/size) after motion analysis.
    /// Timeline cuts, crop edits, and speed edits never mark analysis stale.
    @discardableResult
    func checkStabilisationSourceStaleness() -> Bool {
        guard isVideo, let asset = selection,
              stabilisationSession.source == asset,
              let previousFingerprint = stabilisationSession.cachedFingerprint else {
            return false
        }
        let current = UnifyFileFingerprint.resolved(asset)
        guard current != previousFingerprint else { return false }
        markStabilisationStale()
        return true
    }

    private func markStabilisationStale() {
        stabilisationSession.cancelAnalysis(jobs: jobs)
        stabilisationSession.cachedTrack = nil
        stabilisationSession.cachedIncludesRollingShutter = false
        stabilisationSession.previewSolution = nil
        stabilisationSession.failedRollingShutterLevel = nil
        stabilisationSession.pendingRollingShutterLevel = nil
        stabilisationSession.exportPreviewSolutionCache = nil
        if stabilisationSession.state != .stale {
            stabilisationSession.state = .stale
        }
        if grade.stabilisationSolution != nil {
            stabilisationSession.solvingSynchronously = true
            grade.stabilisationSolution = nil
            stabilisationSession.solvingSynchronously = false
        }
        stabilisationSession.solutionRevision &+= 1
        requestViewerRedraw()
    }

    /// Called by `.task(id: workspace.stabilisationTaskKey)` whenever selection, enabled state, or video
    /// metadata changes. Restores cached solutions instantaneously or launches Vision analysis when enabled.
    func refreshStabilisation() async {
        guard isVideo, let asset = selection else {
            if stabilisationSession.source != nil || stabilisationSession.state != .idle {
                stabilisationSession.reset(jobs: jobs)
            }
            return
        }

        if stabilisationSession.source != asset {
            stabilisationSession.reset(jobs: jobs)
            stabilisationSession.source = asset
        }
        if let cached = CameraStabilisation.cached(for: asset),
           stabilisationSession.cameraStabilisation != cached {
            stabilisationSession.cameraStabilisation = cached
        }

        if checkStabilisationSourceStaleness() {
            startCameraStabilisationRead(for: asset)
            return
        }

        if stabilisationSession.state == .stale {
            if grade.stabilisationSolution != nil {
                stabilisationSession.solvingSynchronously = true
                grade.stabilisationSolution = nil
                stabilisationSession.solvingSynchronously = false
                stabilisationSession.solutionRevision &+= 1
                requestViewerRedraw()
            }
            startCameraStabilisationRead(for: asset)
            return
        }

        guard grade.stabilisation.enabled else {
            if grade.stabilisationSolution != nil {
                stabilisationSession.solvingSynchronously = true
                grade.stabilisationSolution = nil
                stabilisationSession.solvingSynchronously = false
                stabilisationSession.solutionRevision &+= 1
                requestViewerRedraw()
            }
            if stabilisationSession.previewSolution != nil {
                stabilisationSession.previewSolution = nil
            }
            startCameraStabilisationRead(for: asset)
            return
        }

        let needsRollingShutter = grade.stabilisation.rollingShutter != .off
        if let track = stabilisationSession.cachedTrack,
           (!needsRollingShutter || track.includesRollingShutter) {
            applySolvedStabilisation(from: track, cached: currentStabilisationCachedFlag)
            startCameraStabilisationRead(for: asset)
            return
        }

        if case .failed = stabilisationSession.state,
           stabilisationSession.failedRollingShutterLevel == grade.stabilisation.rollingShutter {
            startCameraStabilisationRead(for: asset)
            return
        }

        if stabilisationSession.isAnalysing {
            startCameraStabilisationRead(for: asset)
            return
        }

        startStabilisationAnalysis(
            for: asset,
            includeRollingShutter: needsRollingShutter,
            force: false,
            enableOnCompletion: false
        )
        startCameraStabilisationRead(for: asset)
    }

    // MARK: - User Actions

    /// Enables stabilisation: hits cache instantaneously when available, otherwise runs Vision analysis
    /// first and commits a single undoable `"Enable Stabilisation"` transaction on completion.
    func enableStabilisation() {
        guard isVideo, let asset = selection else { return }
        // O-4: never commit a changed crop draft silently when starting stabilisation.
        leaveCropOrConfirm { [weak self] in
            self?.performEnableStabilisation(for: asset)
        }
    }

    private func performEnableStabilisation(for asset: URL) {
        guard isVideo, selection == asset else { return }
        if stabilisationSession.source != asset {
            stabilisationSession.reset(jobs: jobs)
            stabilisationSession.source = asset
        }
        let needsRollingShutter = grade.stabilisation.rollingShutter != .off
        if !checkStabilisationSourceStaleness(),
           let track = stabilisationSession.cachedTrack,
           (!needsRollingShutter || track.includesRollingShutter) {
            var next = grade
            next.stabilisation.enabled = true
            let solution = solveStabilisation(track: track, settings: next.stabilisation, grade: next)
            next.stabilisationSolution = solution
            stabilisationSession.failedRollingShutterLevel = nil
            stabilisationSession.pendingRollingShutterLevel = nil
            stabilisationSession.state = .ready(cached: currentStabilisationCachedFlag)
            stabilisationSession.solutionRevision &+= 1
            stabilisationSession.solvingSynchronously = true
            edit("Enable Stabilisation", scope: .timeline, grade: next)
            stabilisationSession.solvingSynchronously = false
            updateStabilisationCropPreview()
            requestViewerRedraw()
            notifyStabiliseTutorialIfActive()
            return
        }

        startStabilisationAnalysis(
            for: asset,
            includeRollingShutter: needsRollingShutter,
            force: false,
            enableOnCompletion: true
        )
    }

    /// Toggles video stabilisation on or off (wired to `ShortcutAction.toggleStabilisation` and the UI toggle).
    func toggleStabilisation() {
        guard isVideo, selection != nil else { return }
        if grade.stabilisation.enabled {
            leaveCropOrConfirm { [weak self] in
                guard let self, self.isVideo, self.selection != nil, self.grade.stabilisation.enabled else { return }
                if self.stabilisationSession.isAnalysing {
                    self.stabilisationSession.cancelAnalysis(jobs: self.jobs)
                }
                var next = self.grade
                next.stabilisation.enabled = false
                next.stabilisationSolution = nil
                self.stabilisationSession.previewSolution = nil
                self.stabilisationSession.pendingRollingShutterLevel = nil
                self.stabilisationSession.solutionRevision &+= 1
                self.stabilisationSession.solvingSynchronously = true
                self.edit("Disable Stabilisation", scope: .timeline, grade: next)
                self.stabilisationSession.solvingSynchronously = false
                self.requestViewerRedraw()
            }
        } else {
            enableStabilisation()
        }
    }

    /// Recomputes Vision motion analysis from scratch for the selected video.
    func reanalyseStabilisation() {
        guard isVideo, let asset = selection else { return }
        leaveCropOrConfirm { [weak self] in
            guard let self, self.isVideo, self.selection == asset else { return }
            if self.stabilisationSession.source != asset {
                self.stabilisationSession.reset(jobs: self.jobs)
                self.stabilisationSession.source = asset
            }
            self.stabilisationSession.pendingRollingShutterLevel = nil
            let needsRollingShutter = self.grade.stabilisation.rollingShutter != .off
            self.startStabilisationAnalysis(
                for: asset,
                includeRollingShutter: needsRollingShutter,
                force: true,
                enableOnCompletion: false
            )
        }
    }

    /// Retries motion analysis after a failure.
    func retryStabilisationAnalysis() {
        guard isVideo, let asset = selection else { return }
        leaveCropOrConfirm { [weak self] in
            guard let self, self.isVideo, self.selection == asset else { return }
            if self.stabilisationSession.source != asset {
                self.stabilisationSession.reset(jobs: self.jobs)
                self.stabilisationSession.source = asset
            }
            let needsRollingShutter = (self.stabilisationSession.pendingRollingShutterLevel ?? self.grade.stabilisation.rollingShutter) != .off
            self.startStabilisationAnalysis(
                for: asset,
                includeRollingShutter: needsRollingShutter,
                force: false,
                enableOnCompletion: !self.grade.stabilisation.enabled
            )
        }
    }

    /// Disables stabilisation from the failed state and returns to idle/ready cleanly.
    func disableStabilisationFromFailure() {
        stabilisationSession.cancelAnalysis(jobs: jobs)
        stabilisationSession.failedRollingShutterLevel = nil
        stabilisationSession.pendingRollingShutterLevel = nil
        if grade.stabilisation.enabled {
            var next = grade
            next.stabilisation.enabled = false
            next.stabilisationSolution = nil
            stabilisationSession.solvingSynchronously = true
            edit("Disable Stabilisation", scope: .timeline, grade: next)
            stabilisationSession.solvingSynchronously = false
        }
        stabilisationSession.previewSolution = nil
        stabilisationSession.state = stabilisationSession.cachedTrack != nil ? .ready(cached: true) : .idle
        stabilisationSession.solutionRevision &+= 1
        requestViewerRedraw()
    }

    /// Cancels in-flight motion analysis (from the inline Cancel button or the Jobs tray).
    /// Leaves `grade.stabilisation.enabled` untouched and records zero `EditHistory` transactions.
    func cancelStabilisationAnalysis() {
        guard stabilisationSession.isAnalysing || stabilisationSession.task != nil else { return }
        stabilisationSession.cancelAnalysis(jobs: jobs, finishState: .cancelled)
        restoreStabilisationStateAfterCancellation()
    }

    private func restoreStabilisationStateAfterCancellation() {
        stabilisationSession.pendingRollingShutterLevel = nil
        if let asset = selection,
           stabilisationSession.source == asset,
           let track = stabilisationSession.cachedTrack {
            if checkStabilisationSourceStaleness() {
                return
            }
            if grade.stabilisation.rollingShutter != .off && !track.includesRollingShutter {
                // Revert picker cleanly to `.off` without recording a bogus undo transaction.
                let wasApplying = applyingEditHistory
                applyingEditHistory = true
                stabilisationSession.solvingSynchronously = true
                grade.stabilisation.rollingShutter = .off
                stabilisationSession.solvingSynchronously = false
                applyingEditHistory = wasApplying
            }
            stabilisationSession.state = .ready(cached: true)
            if grade.stabilisation.enabled {
                applySolvedStabilisation(from: track, cached: true)
            }
        } else if grade.stabilisation.enabled {
            stabilisationSession.failedRollingShutterLevel = grade.stabilisation.rollingShutter
            stabilisationSession.state = .failed(message: "Motion analysis was cancelled.")
        } else {
            stabilisationSession.state = .idle
        }
        requestViewerRedraw()
    }

    func setStabilisationMode(_ mode: StabilisationSettings.Mode) {
        guard isVideo, selection != nil, grade.stabilisation.mode != mode else { return }
        grade.stabilisation.mode = mode
    }

    func setStabilisationStrength(_ value: Double) {
        let clamped = min(StabilisationSettings.strengthRange.upperBound,
                          max(StabilisationSettings.strengthRange.lowerBound, value))
        guard isVideo, selection != nil, grade.stabilisation.strength != clamped else { return }
        grade.stabilisation.strength = clamped
    }

    func setStabilisationMaxZoom(_ value: Double) {
        let clamped = min(StabilisationSettings.maxZoomRange.upperBound,
                          max(StabilisationSettings.maxZoomRange.lowerBound, value))
        guard isVideo, selection != nil, grade.stabilisation.maxZoom != clamped else { return }
        grade.stabilisation.maxZoom = clamped
    }

    func setStabilisationFraming(_ framing: StabilisationSettings.Framing) {
        guard isVideo, selection != nil, grade.stabilisation.framing != framing else { return }
        grade.stabilisation.framing = framing
    }

    func setStabilisationRollingShutter(_ level: StabilisationSettings.RollingShutterLevel) {
        guard isVideo, let asset = selection, grade.stabilisation.rollingShutter != level else { return }
        if level != .off,
           grade.stabilisation.enabled,
           stabilisationSession.source == asset,
           let track = stabilisationSession.cachedTrack,
           !track.includesRollingShutter {
            // Delay committing the new rolling-shutter level until strip-flow analysis finishes
            // so cancelling analysis leaves the picker at `.off` with zero bogus undo entries.
            stabilisationSession.pendingRollingShutterLevel = level
            startStabilisationAnalysis(
                for: asset,
                includeRollingShutter: true,
                force: false,
                enableOnCompletion: false
            )
            return
        }
        stabilisationSession.pendingRollingShutterLevel = nil
        grade.stabilisation.rollingShutter = level
    }

    /// Locks Tripod mode's reference pose to the source timestamp currently displayed at the playhead.
    func lockTripodToCurrentFrame() {
        guard isVideo, selection != nil,
              let sourceTime = currentStabilisationSourceTime(),
              sourceTime.isNumeric else { return }
        let seconds = max(0, sourceTime.seconds)
        guard seconds.isFinite else { return }
        var next = grade
        next.stabilisation.tripodReferenceSourceTime = seconds
        grade = next
    }

    // MARK: - Instant Re-Solve & Grade DidSet Hook

    /// Called from `Workspace.grade.didSet`. Re-solves synchronously (< 2 ms) from `cachedTrack` whenever
    /// stabilisation settings, crop, geometry, or timeline change—without re-running Vision.
    func stabilisationGradeDidChange(from oldValue: Grade) {
        guard !switchingMedia, !stabilisationSession.solvingSynchronously else { return }
        guard isVideo, let asset = selection else { return }

        let stabChanged = oldValue.stabilisation != grade.stabilisation
        let framingChanged = oldValue.crop != grade.crop
            || oldValue.cropRectangle != grade.cropRectangle
            || oldValue.customCropRatio != grade.customCropRatio
            || oldValue.geometry != grade.geometry
        let timelineChanged = oldValue.timeline.withoutShotVolumes != grade.timeline.withoutShotVolumes
        guard stabChanged || framingChanged || timelineChanged else { return }

        if checkStabilisationSourceStaleness() { return }

        guard grade.stabilisation.enabled else {
            if grade.stabilisationSolution != nil {
                stabilisationSession.solvingSynchronously = true
                grade.stabilisationSolution = nil
                stabilisationSession.solvingSynchronously = false
            }
            if stabilisationSession.previewSolution != nil {
                stabilisationSession.previewSolution = nil
            }
            stabilisationSession.solutionRevision &+= 1
            requestViewerRedraw()
            return
        }

        let needsRollingShutter = grade.stabilisation.rollingShutter != .off
        if let track = stabilisationSession.cachedTrack,
           stabilisationSession.source == asset {
            if needsRollingShutter && !track.includesRollingShutter {
                // Turning Rolling Shutter on requires optical-flow strip slopes; run strip-flow analysis.
                startStabilisationAnalysis(
                    for: asset,
                    includeRollingShutter: true,
                    force: false,
                    enableOnCompletion: false
                )
                return
            }
            applySolvedStabilisation(from: track, cached: currentStabilisationCachedFlag)
        } else if stabilisationSession.state != .stale, !stabilisationSession.isAnalysing {
            // Cache was cleared (or track not yet loaded): drop stale solution and re-analyse cleanly.
            if grade.stabilisationSolution != nil {
                stabilisationSession.solvingSynchronously = true
                grade.stabilisationSolution = nil
                stabilisationSession.solvingSynchronously = false
            }
            stabilisationSession.previewSolution = nil
            stabilisationSession.exportPreviewSolutionCache = nil
            stabilisationSession.solutionRevision &+= 1
            requestViewerRedraw()
            startStabilisationAnalysis(
                for: asset,
                includeRollingShutter: needsRollingShutter,
                force: false,
                enableOnCompletion: false
            )
        }
    }

    /// Re-solves the crop-draft preview solution synchronously during crop handle drags, pinches,
    /// and geometry slider drags so `CropOverlay`'s dashed safe-area guide and inspector zoom readout update live.
    func updateStabilisationCropPreview() {
        guard cropEditing, isVideo, grade.stabilisation.enabled,
              let track = stabilisationSession.cachedTrack,
              stabilisationSession.source == selection,
              stabilisationSession.state != .stale else {
            if stabilisationSession.previewSolution != nil {
                stabilisationSession.previewSolution = nil
            }
            return
        }
        var draftGrade = grade
        draftGrade.crop = cropPreset
        draftGrade.customCropRatio = cropPreset == .custom ? cropRegion.customRatio : nil
        draftGrade.geometry = cropRegion.geometry.normalized
        draftGrade.cropRectangle = cropRegion.rect
        let solution = solveStabilisation(track: track, settings: grade.stabilisation, grade: draftGrade)
        if stabilisationSession.previewSolution != solution {
            stabilisationSession.previewSolution = solution
        }
    }

    // MARK: - Edit History & Coalescing Helpers

    func stabilisationEditLabel(from original: Grade) -> (label: String, scope: EditScope) {
        if original.stabilisation.enabled != grade.stabilisation.enabled {
            return (grade.stabilisation.enabled ? "Enable Stabilisation" : "Disable Stabilisation", .picture)
        }
        return ("Adjust Stabilisation", .picture)
    }

    func stabilisationContinuousEditKey(from original: Grade) -> String? {
        guard original.stabilisation != grade.stabilisation else { return nil }
        var probe = original.stabilisation
        probe.strength = grade.stabilisation.strength
        if probe == grade.stabilisation { return "picture.stabilisation.strength" }
        probe = original.stabilisation
        probe.maxZoom = grade.stabilisation.maxZoom
        if probe == grade.stabilisation { return "picture.stabilisation.maxZoom" }
        return nil
    }

    // MARK: - Source-Time Mapping & Transform-Stack Helpers

    /// Builds the active `TimelineTimeMap` from snapped shot segments when available, else from `grade.timeline`.
    func stabilisationTimeMap(for timeline: TimelineEdits) -> TimelineTimeMap? {
        guard isVideo else { return nil }
        let resolvedDuration: CMTime
        if Self.isShotTimelineTime(sourceDurationTime), sourceDurationTime > .zero {
            resolvedDuration = sourceDurationTime
        } else if sourceDuration > 0 {
            resolvedDuration = TimelineEdits.roundedTime(sourceDuration)
        } else {
            return nil
        }
        if let snapped = snappedShotSegments,
           Self.snappedSegmentsTimelineKey(timeline) == Self.snappedSegmentsTimelineKey(grade.timeline) {
            // This runs on every draw. The segments are the stored array itself, so comparing them is immediate.
            if let known = snappedShotSegmentsState.timeMap, known.segments == snapped,
               known.sourceDuration.value == resolvedDuration.value,
               known.sourceDuration.timescale == resolvedDuration.timescale {
                return known
            }
            let map = TimelineTimeMap(segments: snapped, sourceDuration: resolvedDuration)
            snappedShotSegmentsState.timeMap = map
            return map
        }
        return timeline.timeMap(sourceDuration: resolvedDuration)
    }

    /// Maps an edited `CMTime` (defaulting to the currently displayed frame) to its exact rational source `CMTime`
    /// through `TimelineTimeMap`. For retimed timelines, snaps to the floor decoded source sample timestamp
    /// matching `RetimedPictureCursor` so repeated slow-mo frames never drift mid-hold.
    func currentStabilisationSourceTime(editedTime: CMTime? = nil) -> CMTime? {
        guard isVideo, !showingTimelineGap else { return nil }
        let edited: CMTime
        if let editedTime, editedTime.isNumeric {
            edited = editedTime
        } else if let displayed = currentDisplayedFrameCMTime {
            edited = displayed
        } else {
            let seconds = overlayTime ?? playhead
            guard seconds.isFinite else { return nil }
            edited = TimelineEdits.roundedTime(max(0, seconds), scale: TimelineEdits.timeScale)
        }
        var rawSource: CMTime?
        if let map = stabilisationTimeMap(for: grade.timeline) {
            guard let sample = map.primarySample(atEditedTime: edited) else {
                return nil
            }
            guard sample.kind != .gap, sample.sourceTime.isNumeric else { return nil }
            rawSource = sample.sourceTime
        } else if sourceDuration > 0,
                  let mapped = grade.timeline.sourceTime(at: edited.seconds, sourceDuration: sourceDuration) {
            rawSource = CMTime(seconds: mapped, preferredTimescale: TimelineEdits.timeScale)
        } else {
            rawSource = edited
        }
        guard let resolved = rawSource, resolved.isNumeric else { return nil }
        if grade.timeline.hasRetimeEdits,
           let timestamps = stabilisationSession.cachedTrack?.frameTimestamps,
           !timestamps.isEmpty {
            return Self.floorTrackTimestamp(for: resolved, in: timestamps)
        }
        return resolved
    }

    private static func floorTrackTimestamp(
        for target: CMTime,
        in timestamps: [StabilisationMotionTrack.RationalTime]
    ) -> CMTime {
        guard !timestamps.isEmpty else { return target }
        let epsilon = CMTime(value: 1, timescale: 100_000)
        let threshold = CMTimeAdd(target, epsilon)
        var low = 0
        var high = timestamps.count
        while low < high {
            let mid = low + (high - low) / 2
            if CMTimeCompare(timestamps[mid].cmTime, threshold) <= 0 {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let idx = max(0, low - 1)
        return timestamps[idx].cmTime
    }

    /// Returns a plan-crop-matched `StabilisationSolution` for Export Preview so Export Preview
    /// matches `ProductionExport` pixels 1:1 under `aspect == "set"` and saved crop variants.
    func exportPreviewStabilisationSolution(
        for plan: ProductionExport.Plan,
        baseGrade: Grade
    ) -> StabilisationSolution? {
        guard isVideo, baseGrade.stabilisation.enabled else { return nil }
        let gradeNorm = grade.normalizedCrop(for: sourceSize)
        let planNorm = plan.normalizedCrop
        if abs(planNorm.minX - gradeNorm.minX) < 1e-6,
           abs(planNorm.minY - gradeNorm.minY) < 1e-6,
           abs(planNorm.width - gradeNorm.width) < 1e-6,
           abs(planNorm.height - gradeNorm.height) < 1e-6 {
            return grade.stabilisationSolution
        }
        let rev = stabilisationSession.solutionRevision
        if let cached = stabilisationSession.exportPreviewSolutionCache,
           cached.solutionRevision == rev,
           abs(cached.normalizedCrop.minX - planNorm.minX) < 1e-6,
           abs(cached.normalizedCrop.minY - planNorm.minY) < 1e-6,
           abs(cached.normalizedCrop.width - planNorm.width) < 1e-6,
           abs(cached.normalizedCrop.height - planNorm.height) < 1e-6 {
            return cached.solution
        }
        guard let track = stabilisationSession.cachedTrack,
              stabilisationSession.source == selection,
              stabilisationSession.state != .stale else {
            return grade.stabilisationSolution
        }
        var planGrade = baseGrade
        planGrade.crop = .original
        planGrade.cropRectangle = planNorm
        let solved = solveStabilisation(track: track, settings: planGrade.stabilisation, grade: planGrade)
        stabilisationSession.exportPreviewSolutionCache = (planNorm, rev, solved)
        return solved
    }

    /// Active stabilisation warp for the currently displayed frame (identity when inactive or comparing).
    /// Keeps the stabilised warp active during crop editing using the live preview solution (UX-069).
    func currentStabilisationWarp(
        for sourceExtent: CGRect? = nil,
        bypassForCropOrCompare: Bool = true
    ) -> StabilisationFrameWarp {
        guard isVideo, grade.stabilisation.enabled,
              let solution = activeStabilisationSolution else {
            return .identity
        }
        if bypassForCropOrCompare && compareMode != nil {
            return .identity
        }
        guard let sourceTime = currentStabilisationSourceTime() else {
            return .identity
        }
        var target = grade
        target.stabilisationSolution = solution
        return target.stabilisationWarp(atSourceTime: sourceTime, sourceExtent: sourceExtent)
    }

    /// Active `FrameTransformStack` for `StyleBrushCanvas` (`showFullCanvas == true`), including Stage 1
    /// stabilisation when painting on a stabilised video.
    var currentBrushTransformStack: FrameTransformStack? {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let sourceExtent = CGRect(origin: .zero, size: sourceSize)
        let warp = currentStabilisationWarp(for: sourceExtent, bypassForCropOrCompare: true)
        return FrameTransformStack(
            sourceExtent: sourceExtent,
            stabilisation: warp,
            pictureTransform: currentFraming,
            cropBounds: currentFraming.canvas
        )
    }

    // MARK: - Private Analysis & Solver Internals

    private func startCameraStabilisationRead(for asset: URL) {
        if let cached = CameraStabilisation.cached(for: asset) {
            if stabilisationSession.cameraStabilisation != cached {
                stabilisationSession.cameraStabilisation = cached
            }
            return
        }
        guard stabilisationSession.cameraStabilisationTask == nil else { return }
        let task = Task { @MainActor [weak self] in
            let detected = await CameraStabilisation.read(asset)
            guard !Task.isCancelled, let self,
                  self.selection == asset, self.stabilisationSession.source == asset else { return }
            self.stabilisationSession.cameraStabilisationTask = nil
            if self.stabilisationSession.cameraStabilisation != detected {
                self.stabilisationSession.cameraStabilisation = detected
            }
        }
        stabilisationSession.cameraStabilisationTask = task
        teardownBag.replace("cameraStabilisation", task: task)
    }

    private var currentStabilisationCachedFlag: Bool {
        if case .ready(let cached) = stabilisationSession.state { return cached }
        return true
    }

    private func solveStabilisation(
        track: StabilisationMotionTrack,
        settings: StabilisationSettings,
        grade targetGrade: Grade
    ) -> StabilisationSolution {
        let extent: CGRect? = (sourceSize.width > 0 && sourceSize.height > 0)
            ? CGRect(origin: .zero, size: sourceSize)
            : nil
        let timeMap = stabilisationTimeMap(for: targetGrade.timeline)
        return StabilisationSolver.solve(
            track: track,
            settings: settings,
            grade: targetGrade,
            timeMap: timeMap,
            sourceExtent: extent
        )
    }

    private func applySolvedStabilisation(from track: StabilisationMotionTrack, cached: Bool) {
        let solution = solveStabilisation(track: track, settings: grade.stabilisation, grade: grade)
        stabilisationSession.failedRollingShutterLevel = nil
        stabilisationSession.state = .ready(cached: cached)
        if grade.stabilisationSolution != solution {
            stabilisationSession.solvingSynchronously = true
            grade.stabilisationSolution = solution
            stabilisationSession.solvingSynchronously = false
        }
        stabilisationSession.solutionRevision &+= 1
        updateStabilisationCropPreview()
        requestViewerRedraw()
    }

    private func startStabilisationAnalysis(
        for source: URL,
        includeRollingShutter: Bool,
        force: Bool,
        enableOnCompletion: Bool
    ) {
        stabilisationSession.cancelAnalysis(jobs: jobs)
        stabilisationSession.source = source
        stabilisationSession.failedRollingShutterLevel = nil
        stabilisationSession.analysisRequestID &+= 1
        let requestID = stabilisationSession.analysisRequestID
        let initialFingerprint = UnifyFileFingerprint.resolved(source)

        stabilisationSession.task = Task { [weak self] in
            guard let self else { return }

            // Fast cache probe avoids flashing `.analysing` or scheduling a Jobs tray row on warm cache hits.
            if !force, let cached = await StabilisationAnalyzer.shared.cachedTrack(
                for: source,
                includeRollingShutter: includeRollingShutter
            ) {
                guard !Task.isCancelled,
                      self.stabilisationSession.analysisRequestID == requestID,
                      self.selection == source else { return }
                self.finishStabilisationAnalysis(
                    source: source,
                    requestID: requestID,
                    result: StabilisationAnalyzer.AnalysisResult(track: cached, cached: true, elapsedMilliseconds: 0),
                    fingerprint: initialFingerprint ?? UnifyFileFingerprint.resolved(source),
                    enableOnCompletion: enableOnCompletion
                )
                return
            }

            guard !Task.isCancelled,
                  self.stabilisationSession.analysisRequestID == requestID,
                  self.selection == source else { return }

            self.stabilisationSession.state = .analysing(progress: 0)

            let detail = includeRollingShutter ? "Analysing motion & rolling shutter" : "Analysing camera motion"
            let dedupKey = "stabilisation:\(source.standardizedFileURL.path)"
            var installedHandlerID: UUID?

            let outcome: Result<StabilisationAnalyzer.AnalysisResult, Error>
            do {
                let schedulerKey = try StabilisationAnalyzer.schedulerKey(
                    for: source,
                    includeRollingShutter: includeRollingShutter,
                    requestID: requestID
                )
                let jobRequest = AnalysisJobRequest(
                    cacheKey: schedulerKey,
                    title: "Stabilise \(source.lastPathComponent)",
                    featureID: StabilisationAnalyzer.featureID,
                    sourceURL: source,
                    modelID: nil,
                    weightClass: .light,
                    priority: .interactive,
                    showInJobsTrayAfter: .milliseconds(500)
                )
                let schedulerJobID = jobRequest.id
                self.stabilisationSession.schedulerJobID = schedulerJobID

                let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] eventJobID, event in
                    guard eventJobID == schedulerJobID else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.stabilisationSession.analysisRequestID == requestID else { return }
                        switch event {
                        case .paused(let rawReason):
                            self.stabilisationSession.delayedJob?.markPaused(reason: rawReason.pauseReason)
                        case .resumed:
                            self.stabilisationSession.delayedJob?.markResumed()
                        default:
                            break
                        }
                    }
                }
                installedHandlerID = handlerID
                self.stabilisationSession.schedulerEventHandlerID = handlerID

                // Register in the Jobs tray only if analysis takes longer than 500 ms.
                self.stabilisationSession.delayedJob = self.jobs.startDelayed(
                    after: .milliseconds(500),
                    "Stabilise \(source.lastPathComponent)",
                    kind: .analysis,
                    detail: detail,
                    scope: source.lastPathComponent,
                    resumable: true,
                    sourceDestination: .picture(file: source, section: "picture.stabilisation"),
                    deduplicationKey: dedupKey,
                    pauseControls: BackgroundJob.PauseControls(
                        onPause: { Task { await AnalysisScheduler.shared.pause(jobID: schedulerJobID) } },
                        onResume: { Task { await AnalysisScheduler.shared.resume(jobID: schedulerJobID) } },
                        onRunNow: { Task { await AnalysisScheduler.shared.runNow(jobID: schedulerJobID) } }
                    ),
                    isStillValid: { [weak self] in
                        guard let self else { return false }
                        return self.stabilisationSession.analysisRequestID == requestID
                            && self.stabilisationSession.isAnalysing
                    },
                    cancellation: { [weak self] in
                        self?.cancelStabilisationAnalysis()
                    }
                )

                let result = try await AnalysisScheduler.shared.submit(jobRequest) { context in
                    try await StabilisationAnalyzer.shared.analyze(
                        source: source,
                        includeRollingShutter: includeRollingShutter,
                        force: force,
                        progress: { fraction in
                            context.reportProgress(AnalysisProgress(
                                fraction: fraction,
                                stage: detail
                            ))
                            await MainActor.run { [weak self] in
                                guard let self,
                                      self.stabilisationSession.analysisRequestID == requestID,
                                      self.stabilisationSession.isAnalysing else { return }
                                let clamped = min(1, max(0, fraction))
                                self.stabilisationSession.state = .analysing(progress: clamped)
                                self.stabilisationSession.delayedJob?.updateFraction(clamped)
                            }
                        },
                        checkpoint: {
                            try await context.checkpoint()
                        }
                    )
                }
                outcome = .success(result)
            } catch {
                outcome = .failure(error)
            }

            if let handlerID = installedHandlerID {
                if self.stabilisationSession.schedulerEventHandlerID == handlerID {
                    self.stabilisationSession.schedulerEventHandlerID = nil
                }
                await AnalysisScheduler.shared.removeEventHandler(handlerID)
            }
            if self.stabilisationSession.analysisRequestID == requestID {
                self.stabilisationSession.schedulerJobID = nil
            }

            guard !Task.isCancelled,
                  self.stabilisationSession.analysisRequestID == requestID else { return }

            let delayedJob = self.stabilisationSession.delayedJob
            self.stabilisationSession.delayedJob = nil
            self.stabilisationSession.task = nil

            guard self.selection == source else {
                delayedJob?.finish(state: .cancelled)
                return
            }

            switch outcome {
            case .success(let result):
                delayedJob?.finish(state: .completed)
                let finalFingerprint = UnifyFileFingerprint.resolved(source)
                if let initialFingerprint, let finalFingerprint, initialFingerprint != finalFingerprint {
                    self.stabilisationSession.cachedFingerprint = initialFingerprint
                    self.markStabilisationStale()
                    return
                }
                self.finishStabilisationAnalysis(
                    source: source,
                    requestID: requestID,
                    result: result,
                    fingerprint: finalFingerprint ?? initialFingerprint,
                    enableOnCompletion: enableOnCompletion
                )

            case .failure(let error):
                if error is CancellationError {
                    delayedJob?.finish(state: .cancelled)
                    self.restoreStabilisationStateAfterCancellation()
                    return
                }
                let failure = FailureText(doing: "stabilise this clip", unaffected: "The clip is unchanged.", error: error)
                self.stabilisationSession.failedRollingShutterLevel = self.grade.stabilisation.rollingShutter
                self.stabilisationSession.state = .failed(message: failure.text)
                self.report(failure, delayed: delayedJob)
            }
        }
    }

    private func finishStabilisationAnalysis(
        source: URL,
        requestID: UInt64,
        result: StabilisationAnalyzer.AnalysisResult,
        fingerprint: UnifyFileFingerprint?,
        enableOnCompletion: Bool
    ) {
        guard stabilisationSession.analysisRequestID == requestID, selection == source else { return }
        stabilisationSession.task = nil
        stabilisationSession.source = source
        stabilisationSession.cachedTrack = result.track
        stabilisationSession.cachedFingerprint = fingerprint
        stabilisationSession.cachedIncludesRollingShutter = result.track.includesRollingShutter
        stabilisationSession.lastElapsedMilliseconds = result.elapsedMilliseconds
        let pendingRS = stabilisationSession.pendingRollingShutterLevel
        stabilisationSession.pendingRollingShutterLevel = nil
        stabilisationSession.failedRollingShutterLevel = nil
        stabilisationSession.exportPreviewSolutionCache = nil
        stabilisationSession.state = .ready(cached: result.cached)
        succeeded(doing: "stabilise this clip")

        if enableOnCompletion && !grade.stabilisation.enabled {
            var next = grade
            next.stabilisation.enabled = true
            if let pendingRS {
                next.stabilisation.rollingShutter = pendingRS
            }
            let solution = solveStabilisation(track: result.track, settings: next.stabilisation, grade: next)
            next.stabilisationSolution = solution
            stabilisationSession.solutionRevision &+= 1
            stabilisationSession.solvingSynchronously = true
            edit("Enable Stabilisation", scope: .timeline, grade: next)
            stabilisationSession.solvingSynchronously = false
            updateStabilisationCropPreview()
            requestViewerRedraw()
            notifyStabiliseTutorialIfActive()
        } else if let pendingRS, grade.stabilisation.enabled, grade.stabilisation.rollingShutter != pendingRS {
            var next = grade
            next.stabilisation.rollingShutter = pendingRS
            let solution = solveStabilisation(track: result.track, settings: next.stabilisation, grade: next)
            next.stabilisationSolution = solution
            stabilisationSession.solutionRevision &+= 1
            stabilisationSession.solvingSynchronously = true
            edit("Adjust Stabilisation", scope: .timeline, grade: next)
            stabilisationSession.solvingSynchronously = false
            updateStabilisationCropPreview()
            requestViewerRedraw()
            notifyStabiliseTutorialIfActive()
        } else if grade.stabilisation.enabled {
            applySolvedStabilisation(from: result.track, cached: result.cached)
            notifyStabiliseTutorialIfActive()
        } else {
            stabilisationSession.solutionRevision &+= 1
            requestViewerRedraw()
        }
    }

    private func notifyStabiliseTutorialIfActive() {
        guard grade.stabilisation.enabled,
              tutorials.expected == .stabilise,
              tutorials.run?.source == nil || tutorials.run?.source == selection else { return }
        tutorials.perform(.stabilise)
    }

}
