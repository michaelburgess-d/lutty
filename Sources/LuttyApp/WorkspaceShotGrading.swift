import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI

enum PictureEditScope: Equatable, Hashable, Sendable {
    case clip
    case shot
}

struct ShotPictureShot: Identifiable, Equatable {
    let index: Int
    let sectionID: UUID
    let startTime: CMTime
    let endTime: CMTime
    let firstSegmentID: UUID

    var id: UUID { sectionID }
}

struct SnappedShotSegmentsState {
    var source: URL?
    var timeline: TimelineEdits?
    var segments: [TimelineSegment]?
    var loadingSource: URL?
    var loadingTimeline: TimelineEdits?
    var task: Task<Void, Never>?
    var lastNotifiedOwner: UUID?
    var lastNotifiedGap = false
    var notifyScheduled = false
    /// The scheduled refresh has something to show, so it redraws the window.
    var notifyPublishes = false
    /// The file `Workspace.timelineLoad` was started for, as it was then.
    var frameTimelineFile: UnifyFileFingerprint?
    var recent = RecentExactSegments()
    /// The time map of `segments`, for the draws between two edits.
    var timeMap: TimelineTimeMap?
    /// Where buffered reverse play is, and the playhead it last published. Views follow the playhead, so it moves
    /// less often than the clock; the viewer reads the exact position here.
    var reversePlayback: (position: Double, published: Double)?
}

/// Manual per-shot Picture grading engine on `Workspace` (Plan 30).
@MainActor
extension Workspace {
    static func isShotTimelineTime(_ time: CMTime) -> Bool {
        time.isNumeric && time.timescale > 0 && time.epoch == 0
    }

    /// Exact edited `CMTime` of the frame currently shown on screen for the selected video,
    /// verified against the active source and Single player item (or Multi preview cell).
    var currentDisplayedFrameCMTime: CMTime? {
        guard isVideo, let selection, let stamp = displayedFrameStamp,
              stamp.source == selection, Self.isShotTimelineTime(stamp.time) else { return nil }
        if let itemID = stamp.playerItemID {
            guard player.currentItem.map(ObjectIdentifier.init) == itemID else { return nil }
            return stamp.time
        }
        guard multiPreviewEffective else { return nil }
        return stamp.time
    }

    /// Coalesces an asynchronous `objectWillChange` broadcast onto the next main run-loop turn so
    /// display/draw paths (`MTKView.draw`) never publish synchronously during view updates. `publishes` is false when
    /// nothing about shots changed on screen.
    private func scheduleShotPictureUIRefresh(publishes: Bool = true) {
        snappedShotSegmentsState.lastNotifiedOwner = activeShotPictureOwner
        snappedShotSegmentsState.lastNotifiedGap = showingTimelineGap
        if publishes { snappedShotSegmentsState.notifyPublishes = true }
        guard !snappedShotSegmentsState.notifyScheduled else { return }
        snappedShotSegmentsState.notifyScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.snappedShotSegmentsState.notifyScheduled = false
                let publishes = self.snappedShotSegmentsState.notifyPublishes
                self.snappedShotSegmentsState.notifyPublishes = false
                self.syncMatchReferenceSession()
                if publishes { self.objectWillChange.send() }
            }
        }
    }

    private func scheduleShotPictureContextRefreshIfNeeded() {
        let owner = activeShotPictureOwner
        let inGap = showingTimelineGap
        guard owner != snappedShotSegmentsState.lastNotifiedOwner
            || inGap != snappedShotSegmentsState.lastNotifiedGap else { return }
        scheduleShotPictureUIRefresh()
    }

    /// Records the exact edited `CMTime` displayed by Single playback and coalesces inspector refreshes.
    func recordDisplayedFrame(at time: CMTime) {
        guard isVideo, let selection, let item = player.currentItem,
              Self.isShotTimelineTime(time) else {
            displayedFrameStamp = nil
            return
        }
        displayedFrameStamp = DisplayedFrameStamp(
            source: selection,
            playerItemID: ObjectIdentifier(item),
            time: time
        )
        lastFrameTime = time.seconds
        if !seeking, queuedSeek == nil {
            shotPictureSeekTarget = nil
        }
        scheduleShotPictureContextRefreshIfNeeded()
    }

    /// Records the current file's displayed frame timestamp and gap state when driven by Multi preview.
    func recordMultiDisplayedFrame(for source: URL, time: CMTime?, inGap: Bool) {
        guard isVideo, selection == source, multiPreviewEffective, layout.multiStyle != .profileGrid else { return }
        gapFrame = inGap
        if !inGap, let time, Self.isShotTimelineTime(time) {
            displayedFrameStamp = DisplayedFrameStamp(source: source, playerItemID: nil, time: time)
            lastFrameTime = time.seconds
        } else {
            displayedFrameStamp = nil
            lastFrameTime = time?.seconds
        }
        if !seeking, queuedSeek == nil {
            shotPictureSeekTarget = nil
        }
        scheduleShotPictureContextRefreshIfNeeded()
    }

    /// Schedules a coalesced inspector refresh when Single playback transitions onto or off a timeline gap.
    func shotPictureDisplayedGap() {
        if !seeking, queuedSeek == nil {
            shotPictureSeekTarget = nil
        }
        scheduleShotPictureContextRefreshIfNeeded()
    }

    // MARK: - Single snapped-segment cache

    static func snappedSegmentsTimelineKey(_ timeline: TimelineEdits) -> TimelineEdits {
        // A volume moves no shot, so changing one keeps the snapped shots.
        var key = timeline.withoutShotVolumes
        key.rippleDelete = true
        return key
    }

    var snappedShotSegments: [TimelineSegment]? {
        guard isVideo, let selection,
              snappedShotSegmentsState.source == selection,
              snappedShotSegmentsState.timeline == Self.snappedSegmentsTimelineKey(grade.timeline) else { return nil }
        return snappedShotSegmentsState.segments
    }

    /// The active retimed playback carrier only when it matches the current timeline (never a stale carrier
    /// during `grade.didSet` before `reloadTimeline` finishes rebuilding it).
    private var matchingRetimedCarrier: RetimedPlaybackCarrier? {
        guard grade.timeline.hasRetimeEdits, snappedShotSegments != nil else { return nil }
        return retimedCarrier
    }

    var isSnappedShotSegmentsLoading: Bool {
        guard isVideo, let selection, !previewLoadFailed, snappedShotSegments == nil else { return false }
        if loadTask != nil { return true }
        return snappedShotSegmentsState.loadingSource == selection
            && snappedShotSegmentsState.loadingTimeline == Self.snappedSegmentsTimelineKey(grade.timeline)
            && snappedShotSegmentsState.task != nil
    }

    func hasSnappedShotSegments(for source: URL, timeline: TimelineEdits) -> Bool {
        snappedShotSegmentsState.source == source
            && snappedShotSegmentsState.timeline == Self.snappedSegmentsTimelineKey(timeline)
            && snappedShotSegmentsState.segments != nil
    }

    func cacheSnappedShotSegments(_ segments: [TimelineSegment], for source: URL, timeline: TimelineEdits) {
        let key = Self.snappedSegmentsTimelineKey(timeline)
        cancelSnappedShotSegmentsLoad()
        snappedShotSegmentsState.source = source
        snappedShotSegmentsState.timeline = key
        snappedShotSegmentsState.segments = segments
        if selection == source, Self.snappedSegmentsTimelineKey(grade.timeline) == key {
            refreshTimelineSegments()
            if !showsShotPictureScope, pictureEditScope != .clip {
                pictureEditScope = .clip
            }
            requestViewerRedraw()
            scheduleShotPictureUIRefresh()
        }
    }

    func invalidateSnappedShotSegments() {
        // Photos have no shots. Going from one to the next would redraw the whole window a second time for nothing.
        let hadShots = isVideo || snappedShotSegmentsState.source != nil || snappedShotSegmentsState.loadingSource != nil
            || snappedShotSegmentsState.lastNotifiedOwner != nil || snappedShotSegmentsState.lastNotifiedGap
        cancelSnappedShotSegmentsLoad()
        snappedShotSegmentsState.source = nil
        snappedShotSegmentsState.timeline = nil
        snappedShotSegmentsState.segments = nil
        refreshTimelineSegments()
        scheduleShotPictureUIRefresh(publishes: hadShots)
    }

    func cancelSnappedShotSegmentsLoad() {
        snappedShotSegmentsState.task?.cancel()
        snappedShotSegmentsState.task = nil
        snappedShotSegmentsState.loadingSource = nil
        snappedShotSegmentsState.loadingTimeline = nil
    }

    func startSnappedShotSegmentsLoad(
        for source: URL,
        timeline: TimelineEdits,
        load: @escaping @MainActor () async throws -> [TimelineSegment]?
    ) {
        let key = Self.snappedSegmentsTimelineKey(timeline)
        if snappedShotSegmentsState.loadingSource == source,
           snappedShotSegmentsState.loadingTimeline == key,
           snappedShotSegmentsState.task != nil {
            return
        }
        cancelSnappedShotSegmentsLoad()
        snappedShotSegmentsState.loadingSource = source
        snappedShotSegmentsState.loadingTimeline = key
        snappedShotSegmentsState.task = Task { [weak self] in
            let loaded = try? await load()
            guard !Task.isCancelled, let self else { return }
            guard self.snappedShotSegmentsState.loadingSource == source,
                  self.snappedShotSegmentsState.loadingTimeline == key else { return }
            self.snappedShotSegmentsState.task = nil
            self.snappedShotSegmentsState.loadingSource = nil
            self.snappedShotSegmentsState.loadingTimeline = nil
            guard self.selection == source, Self.snappedSegmentsTimelineKey(self.grade.timeline) == key else { return }
            if let loaded {
                self.cacheSnappedShotSegments(loaded, for: source, timeline: key)
            } else {
                self.scheduleShotPictureUIRefresh()
            }
        }
    }

    // MARK: - Ownership & shot list

    /// Owning timeline `Section.id` for the pixels currently shown by `Viewer` (never ahead to a pending seek target).
    func displayedPictureOwner(for grade: Grade) -> UUID? {
        guard isVideo, !showingTimelineGap else { return nil }
        let segments: [TimelineSegment]
        if let snapped = snappedShotSegments {
            segments = snapped
        } else {
            if let selection, grade.timeline.hasEdits || !grade.shotGrades.isEmpty {
                refreshSnappedShotSegments(for: selection, timeline: grade.timeline)
            }
            segments = timelineSegments
        }
        if let exact = currentDisplayedFrameCMTime {
            return ShotFrameOwner.sectionID(at: exact, in: segments, mode: .point)
        }
        return ShotFrameOwner.sectionID(at: lastFrameTime ?? playhead, in: segments, mode: .point)
    }

    /// Ordered kept shots for the open clip, merging consecutive freeze+clip segments that share one `sectionID`.
    var shotPictureShots: [ShotPictureShot] {
        guard isVideo else { return [] }
        let segments = snappedShotSegments ?? timelineSegments
        var grouped: [(sectionID: UUID, startTime: CMTime, endTime: CMTime, firstSegmentID: UUID)] = []
        for segment in segments where !segment.isGap {
            if let last = grouped.last, last.sectionID == segment.sectionID {
                grouped[grouped.count - 1].endTime = max(last.endTime, segment.endTime)
            } else {
                grouped.append((segment.sectionID, segment.startTime, segment.endTime, segment.id))
            }
        }
        return grouped.enumerated().map { offset, entry in
            ShotPictureShot(
                index: offset + 1,
                sectionID: entry.sectionID,
                startTime: entry.startTime,
                endTime: entry.endTime,
                firstSegmentID: entry.firstSegmentID
            )
        }
    }

    var showsShotPictureScope: Bool {
        isVideo && (shotPictureShots.count > 1 || !grade.shotGrades.isEmpty)
    }

    var isEditingShotPicture: Bool {
        showsShotPictureScope && pictureEditScope == .shot
    }

    /// Owning timeline `Section.id` targeted by shot Picture controls, pinned during a slider drag and nil while
    /// snapped segments are still loading so edits never bind to unsnapped segments.
    var activeShotPictureOwner: UUID? {
        if let pinned = shotPictureGestureSectionID, grade.timeline.keptSectionIDs.contains(pinned) {
            return pinned
        }
        guard isVideo, let segments = snappedShotSegments else { return nil }
        let carrier = matchingRetimedCarrier
        if let seekTarget = shotPictureSeekTarget {
            if carrier?.isPictureGap(at: seekTarget) == true { return nil }
            return ShotFrameOwner.sectionID(at: seekTarget, in: segments, mode: .point)
        }
        if scrubbing {
            if carrier?.isPictureGap(at: playhead) == true { return nil }
            return ShotFrameOwner.sectionID(at: playhead, in: segments, mode: .point)
        }
        if showingTimelineGap { return nil }
        if let exact = currentDisplayedFrameCMTime {
            if carrier?.isPictureGap(at: exact) == true { return nil }
            return ShotFrameOwner.sectionID(at: exact, in: segments, mode: .point)
        }
        let time = lastFrameTime ?? playhead
        if carrier?.isPictureGap(at: time) == true { return nil }
        return ShotFrameOwner.sectionID(at: time, in: segments, mode: .point)
    }

    var activeShotPictureShot: ShotPictureShot? {
        guard let owner = activeShotPictureOwner else { return nil }
        return shotPictureShots.first { $0.sectionID == owner }
    }

    var canEditActiveShotPicture: Bool {
        guard let owner = activeShotPictureOwner else { return false }
        return isVideo && !previewLoadFailed && grade.timeline.keptSectionIDs.contains(owner)
    }

    var activeShotHasPictureOverride: Bool {
        guard let owner = activeShotPictureOwner else { return false }
        return grade.shotGrades.pictureDelta(for: owner) != nil
    }

    var hasAnyShotPictureOverride: Bool {
        grade.shotGrades.hasAnyPictureDelta
    }

    var shotPictureOverrideCount: Int {
        grade.shotGrades.pictureDeltaCount
    }

    func segmentHasShotPictureOverride(_ segment: TimelineSegment) -> Bool {
        !segment.isGap && grade.shotGrades.pictureDelta(for: segment.sectionID) != nil
    }

    func shotIndex(for sectionID: UUID) -> Int? {
        shotPictureShots.first { $0.sectionID == sectionID }?.index
    }

    // MARK: - Shot navigation

    private var shotPictureCursorTime: CMTime {
        if let seekTarget = shotPictureSeekTarget, Self.isShotTimelineTime(seekTarget) { return seekTarget }
        if !scrubbing, let exact = currentDisplayedFrameCMTime { return exact }
        return TimelineEdits.roundedTime(scrubbing ? playhead : (lastFrameTime ?? playhead), scale: 1_000_000_000)
    }

    private var previousShotTarget: ShotPictureShot? {
        let shots = shotPictureShots
        guard !shots.isEmpty else { return nil }
        if let active = activeShotPictureShot,
           let index = shots.firstIndex(where: { $0.sectionID == active.sectionID }) {
            return index > 0 ? shots[index - 1] : nil
        }
        let cursor = shotPictureCursorTime
        return shots.last { $0.startTime < cursor }
    }

    private var nextShotTarget: ShotPictureShot? {
        let shots = shotPictureShots
        guard !shots.isEmpty else { return nil }
        if let active = activeShotPictureShot,
           let index = shots.firstIndex(where: { $0.sectionID == active.sectionID }) {
            return index + 1 < shots.count ? shots[index + 1] : nil
        }
        let cursor = shotPictureCursorTime
        return shots.first { $0.startTime > cursor }
    }

    var canSelectPreviousShot: Bool { isVideo && previousShotTarget != nil }
    var canSelectNextShot: Bool { isVideo && nextShotTarget != nil }

    func selectPreviousShot() {
        if let shot = previousShotTarget { selectShotPictureShot(shot) }
    }

    func selectNextShot() {
        if let shot = nextShotTarget { selectShotPictureShot(shot) }
    }

    private func selectShotPictureShot(_ shot: ShotPictureShot) {
        endShotPictureGesture()
        stopTransport()
        invalidateNavigation()
        selectedTimelineSegment = shot.firstSegmentID
        let target = max(.zero, shot.startTime)
        playhead = min(duration, max(0, target.seconds))
        queueSeek(to: target, precise: true)
        syncMatchReferenceSession()
    }

    // MARK: - Lifecycle hooks

    func shotPictureSelectionChanged() {
        endShotPictureGesture()
        shotPictureSeekTarget = nil
        displayedFrameStamp = nil
        pictureEditScope = .clip
        invalidateSnappedShotSegments()
    }

    func shotPictureTimelineChanged(from previous: TimelineEdits, to updated: TimelineEdits) {
        guard Self.snappedSegmentsTimelineKey(previous) != Self.snappedSegmentsTimelineKey(updated) else { return }
        endShotPictureGesture()
        if !showsShotPictureScope, pictureEditScope != .clip {
            pictureEditScope = .clip
        }
        if updated.hasRetimeEdits {
            cancelSnappedShotSegmentsLoad()
            snappedShotSegmentsState.source = nil
            snappedShotSegmentsState.timeline = nil
            snappedShotSegmentsState.segments = nil
            scheduleShotPictureUIRefresh()
            return
        }
        guard let selection, isVideo else {
            invalidateSnappedShotSegments()
            return
        }
        if hasSnappedShotSegments(for: selection, timeline: updated) {
            refreshTimelineSegments()
            scheduleShotPictureUIRefresh()
        } else {
            snappedShotSegmentsState.source = nil
            snappedShotSegmentsState.timeline = nil
            snappedShotSegmentsState.segments = nil
            refreshSnappedShotSegments(for: selection, timeline: updated)
            scheduleShotPictureUIRefresh()
        }
    }

    func shotPictureGradesChanged() {
        if !showsShotPictureScope, pictureEditScope != .clip {
            pictureEditScope = .clip
        }
    }

    func shotPictureTimelineReloaded() {
        endShotPictureGesture()
        shotPictureSeekTarget = nil
        displayedFrameStamp = nil
        invalidateSnappedShotSegments()
        if !showsShotPictureScope, pictureEditScope != .clip {
            pictureEditScope = .clip
        }
    }

    func shotPictureSeekStarted(to time: CMTime) {
        guard Self.isShotTimelineTime(time) else { return }
        shotPictureSeekTarget = time
        scheduleShotPictureContextRefreshIfNeeded()
    }

    func shotPictureSeekSettled() {
        if gapFrame || (shotPictureSeekTarget != nil && currentDisplayedFrameCMTime == shotPictureSeekTarget) {
            shotPictureSeekTarget = nil
        }
        scheduleShotPictureContextRefreshIfNeeded()
    }

    func shotPictureScrubbingChanged() {
        if scrubbing {
            endShotPictureGesture()
            shotPictureSeekTarget = nil
        }
        scheduleShotPictureContextRefreshIfNeeded()
    }

    // MARK: - Drag coalescing & edits

    func shotPictureSliderEditing(_ editing: Bool) {
        let hadPinned = shotPictureGestureSectionID != nil
        if editing {
            shotPictureGestureSectionID = activeShotPictureOwner
        } else {
            shotPictureGestureSectionID = nil
        }
        sliderEditing(editing)
        if hadPinned && !editing {
            scheduleShotPictureContextRefreshIfNeeded()
        }
    }

    func endShotPictureGesture() {
        let hadPinned = shotPictureGestureSectionID != nil
        if hadPinned || sliderGesture != nil {
            shotPictureGestureSectionID = nil
            sliderEditing(false)
            if hadPinned {
                scheduleShotPictureContextRefreshIfNeeded()
            }
        }
    }

    /// Manual Picture delta stored on `sectionID`, if any.
    func shotPictureDelta(for sectionID: UUID?) -> ShotPictureDelta? {
        grade.shotGrades.pictureDelta(for: sectionID)
    }

    /// Sets or clears one manual Picture delta slider on `sectionID`. Mutates `grade` directly so
    /// `Workspace.grade.didSet` applies continuous-edit coalescing (`shotPictureContinuousEditKey` + `sliderGesture`).
    func setShotPictureDelta(_ value: Double?, for control: ShotPictureDelta.Control,
                             on sectionID: UUID) throws {
        guard isVideo, grade.timeline.keptSectionIDs.contains(sectionID) else {
            throw LuttyError.message("Move the playhead onto a shot before editing its Adjustments.")
        }
        var next = grade
        var delta = next.shotGrades.pictureDelta(for: sectionID) ?? ShotPictureDelta()
        try delta.set(value, for: control)
        try next.shotGrades.setPictureDelta(delta.isEmpty ? nil : delta, for: sectionID)
        guard next.shotGrades != grade.shotGrades else { return }
        grade = next
    }

    var shotPictureAdjustmentsBinding: Binding<PictureAdjustments> {
        Binding(
            get: {
                var adjustments = PictureAdjustments()
                guard let delta = self.shotPictureDelta(for: self.activeShotPictureOwner) else {
                    return adjustments
                }
                for control in ShotPictureDelta.Control.allCases {
                    if let offset = delta[control] {
                        adjustments[keyPath: control.keyPath] = offset
                    }
                }
                return adjustments
            },
            set: { updated in
                guard self.canEditActiveShotPicture, let owner = self.activeShotPictureOwner else { return }
                var next = self.grade
                var delta = next.shotGrades.pictureDelta(for: owner) ?? ShotPictureDelta()
                var changedCount = 0
                for control in ShotPictureDelta.Control.allCases {
                    let previous = delta[control] ?? 0
                    let rawValue = updated[keyPath: control.keyPath]
                    guard rawValue.isFinite else { continue }
                    let clamped = min(control.deltaRange.upperBound, max(control.deltaRange.lowerBound, rawValue))
                    if clamped != previous {
                        changedCount += 1
                        try? delta.set(clamped == 0 ? nil : clamped, for: control)
                    }
                }
                guard changedCount > 0 else { return }
                try? next.shotGrades.setPictureDelta(delta.isEmpty ? nil : delta, for: owner)
                guard next.shotGrades != self.grade.shotGrades else { return }
                if changedCount == 1 {
                    self.grade = next
                } else {
                    self.endShotPictureGesture()
                    self.edit(delta.isEmpty ? "Reset Shot Overrides" : "Edit Shot Adjustments",
                              scope: .styles, grade: next)
                }
                if !self.showsShotPictureScope, self.pictureEditScope != .clip {
                    self.pictureEditScope = .clip
                }
            }
        )
    }

    func resetActiveShotPicture() {
        guard let owner = activeShotPictureOwner else { return }
        resetShotPicture(for: owner)
    }

    /// Resets one manual Picture override slider on the active shot as a discrete Undo step.
    func resetShotPictureControl(_ control: ShotPictureDelta.Control, title: String) {
        endShotPictureGesture()
        guard canEditActiveShotPicture, let owner = activeShotPictureOwner else { return }
        var next = grade
        guard var delta = next.shotGrades.pictureDelta(for: owner), delta[control] != nil else { return }
        try? delta.set(nil, for: control)
        try? next.shotGrades.setPictureDelta(delta.isEmpty ? nil : delta, for: owner)
        guard next.shotGrades != grade.shotGrades else { return }
        edit("Reset Shot \(title)", scope: .styles, grade: next)
        if !showsShotPictureScope, pictureEditScope != .clip {
            pictureEditScope = .clip
        }
    }

    /// Resets the manual Picture override for one shot section, preserving any per-shot Shot Match layer.
    func resetShotPicture(for sectionID: UUID) {
        endShotPictureGesture()
        guard grade.shotGrades.pictureDelta(for: sectionID) != nil else { return }
        var next = grade
        next.shotGrades.resetPictureDelta(for: sectionID)
        edit("Reset Shot Overrides", scope: .styles, grade: next)
        if !showsShotPictureScope, pictureEditScope != .clip {
            pictureEditScope = .clip
        }
    }

    /// Resets all manual per-shot Picture overrides on the open clip, preserving any per-shot Shot Match layers.
    func resetAllShotPictures() {
        endShotPictureGesture()
        guard grade.shotGrades.hasAnyPictureDelta else { return }
        var next = grade
        next.shotGrades.resetAllPictureDeltas()
        edit("Reset All Shot Overrides", scope: .styles, grade: next)
        if !showsShotPictureScope, pictureEditScope != .clip {
            pictureEditScope = .clip
        }
    }
}
