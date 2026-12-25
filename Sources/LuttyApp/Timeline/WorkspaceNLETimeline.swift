import AppKit
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyUnify

@MainActor
extension Workspace {
    private static let nleTimelineStates = NSMapTable<AnyObject, NLETimelineViewState>.weakToStrongObjects()
    private static let unifyNLEStates = NSMapTable<AnyObject, NLETimelineViewState>.weakToStrongObjects()

    /// Per-workspace UI state for `NLETimelineView` (zoom, magnetic snapping, hover, snap guide, transition selection).
    var nleTimelineState: NLETimelineViewState {
        if let existing = Self.nleTimelineStates.object(forKey: self) {
            return existing
        }
        let created = NLETimelineViewState()
        let stage = TrimStagePreview(workspace: self)
        // Read once for each drag, not at every move.
        var trimSource: SingleClipTimelineOperations.TrimSource?
        created.drag.playhead = { [weak self] in self?.playhead }
        created.drag.previewTrim = { [weak self] itemID, edge, delta in
            guard let self else { return nil }
            var timeline = self.grade.timeline
            timeline.rippleDelete = self.rippleDelete
            let source = trimSource.flatMap { $0.timeline == timeline ? $0 : nil } ?? .init(timeline)
            trimSource = source
            guard let preview = self.timelineTrimPreview(from: source, itemID: itemID, edge: edge, delta: delta) else { return nil }
            stage.show(preview, frameRate: self.effectiveTimelineFPS)
            return preview
        }
        created.drag.trimEnded = {
            trimSource = nil
            stage.end(committed: $0)
        }
        created.drag.stepsEditing = { [weak self] in self?.sliderEditing($0) }
        Self.nleTimelineStates.setObject(created, forKey: self)
        return created
    }

    /// What dragging a shot's edge would do, without doing it.
    private func timelineTrimPreview(from source: SingleClipTimelineOperations.TrimSource, itemID: String,
                                     edge: NLETrimEdge, delta: Double) -> NLETrimPreview? {
        guard isVideo, let segmentID = UUID(uuidString: itemID) else { return nil }
        return SingleClipTimelineOperations.trimPreview(
            from: source, segments: timelineSegments, segmentID: segmentID, edge: edge, deltaSeconds: delta,
            sourceDuration: sourceDuration, frameRate: effectiveTimelineFPS
        )
    }

    /// Joins a held arrow key or a run of steps on a timeline handle into one undo step. A drag is always its own.
    private func timelineStepKey(_ name: String) -> String? {
        sliderGesture == nil ? nil : "timeline.step.\(name)"
    }

    /// Per-workspace UI state (zoom, magnetic snapping, hover, scroll offset) for `UnifyNLETimelineView`.
    var unifyNLETimelineState: NLETimelineViewState {
        if let existing = Self.unifyNLEStates.object(forKey: self) {
            return existing
        }
        let created = NLETimelineViewState()
        created.drag.playhead = { [weak self] in self?.unify.playbackClock.inspectTime }
        created.drag.previewTrim = { [weak self] itemID, edge, delta in
            self?.reelTrimPreview(itemID: itemID, edge: edge, delta: delta)
        }
        Self.unifyNLEStates.setObject(created, forKey: self)
        return created
    }

    /// A photo or card on the reel, at the length letting go would give it (`UnifyWorkspace.trimSegmentEdge`).
    private func reelTrimPreview(itemID: String, edge: NLETrimEdge, delta: Double) -> NLETrimPreview? {
        guard let index = UnifyNLEAdapter.segmentIndex(fromItemID: itemID),
              let segment = unify.plan?.segments.first(where: { $0.index == index }) else { return nil }
        let limits: ClosedRange<Double>
        switch segment.kind {
        case .title, .end: limits = UnifyCard.secondsRange
        case .photo: limits = 0.5...20
        case .clip: return nil
        }
        let length = segment.duration
        let wanted = ((length + (edge == .leading ? -delta : delta)) * 10).rounded() / 10
        return NLETrimPreview(itemID: itemID, edge: edge, range: NLETimeRange(start: segment.start, end: segment.end),
                              newDuration: abs(delta) > 1e-4 ? min(limits.upperBound, max(limits.lowerBound, wanted)) : length)
    }

    /// True when NLE timeline view controls (zoom, fit, snap) are active for the current video, Unify, or Composite timeline.
    var canUseNLETimelineControls: Bool {
        let regions = columnRegions
        guard regions.showsLanes else { return false }
        switch regions.transport {
        case .clip:
            return isVideo && duration > 0
        case .storyboard:
            return (unify.plan?.duration ?? 0) > 0
        case .composite:
            return (loadedRecord?.composite.duration ?? 0) > 0
        default:
            return false
        }
    }

    /// Projects the currently selected clip or still into an immutable `NLETimelineSnapshot`.
    var nleTimelineSnapshot: NLETimelineSnapshot {
        nleTimelineSnapshot(playheadTime: playhead)
    }

    /// Projects the currently selected clip or still using an explicit playhead timestamp so callers
    /// that isolate playhead observation can avoid re-projecting on every playback tick.
    func nleTimelineSnapshot(playheadTime: Double) -> NLETimelineSnapshot {
        let resolved = selection.map { resolvedMoments(for: $0) } ?? []
        let focusKeyframes = depthTimelineCoverage?.keyframes.map {
            NLEFocusKeyframeInput(
                sourceTime: $0.sourceTime,
                editedTime: $0.editedTime,
                focusDepth: $0.focusDepth
            )
        } ?? []

        let windowHeight = NSApp.mainWindow?.frame.height ?? 900
        let heightClass = nleTimelineState.effectiveHeightClass(windowHeight: windowHeight)
        let input = SingleClipNLEInput(
            sourceURL: selection,
            isVideo: isVideo,
            grade: grade,
            sourceDuration: sourceDuration,
            frameRate: effectiveTimelineFPS,
            playheadTime: playheadTime,
            segments: timelineSegments,
            selectedSegmentID: selectedTimelineSegment,
            selectedTransitionSectionID: selectedTransitionSectionID,
            selectedVideoFXID: selectedVideoFXID,
            selectedKeyframeID: selectedTimelineKeyframeID,
            moments: resolved,
            selectedMomentID: selectedMomentID,
            selectedTextOverlayID: selectedTextOverlay,
            audioWaveform: audioWaveform,
            audioChannelCount: audioChannelCount,
            audioStatusMessage: audioLaneStatus,
            suggestedCutTimes: visibleShotSuggestions.map(\.editedTime),
            depthFocusKeyframes: focusKeyframes,
            showShotIndices: showsShotPictureScope,
            heightClass: heightClass
        )
        return SingleClipNLEAdapter.project(input)
    }

    /// Builds a typed `NLETimelineActionHandler` routing timeline gestures and badge clicks to undoable
    /// `Workspace` actions and inspector jumps.
    func makeNLETimelineInteraction() -> NLETimelineActionHandler {
        NLETimelineActionHandler(
            onSelectItem: { [weak self] id in
                Self.runOnMain {
                    self?.handleNLESelectItem(id: id)
                }
            },
            onDeleteItem: { [weak self] id in
                Self.runOnMain {
                    guard let self, let uuid = UUID(uuidString: id) else { return }
                    self.deleteTimelineShotWithConfirmation(uuid)
                }
            },
            onSelectTransition: { [weak self] id in
                Self.runOnMain {
                    self?.handleNLESelectTransition(joinID: id)
                }
            },
            onSelectEffectBadge: { [weak self] itemID, badge, toggleBypass in
                Self.runOnMain {
                    self?.handleNLESelectEffectBadge(itemID: itemID, badge: badge, toggleBypass: toggleBypass)
                }
            },
            onScrub: { [weak self] time, phase in
                Self.runOnMain {
                    guard let self else { return }
                    switch phase {
                    case .began:
                        if !self.scrubbing { self.beginScrubbing() }
                        self.scrub(to: time, precise: false)
                    case .changed:
                        if !self.scrubbing { self.beginScrubbing() }
                        self.scrub(to: time, precise: false)
                    case .ended:
                        self.endScrubbing(at: time)
                    }
                }
            },
            onSetShotVolume: { [weak self] shotID, gainDB, phase in
                Self.runOnMain {
                    self?.handleNLESetShotVolume(shotID: shotID, gainDB: gainDB, phase: phase)
                }
            },
            onTrimEdge: { [weak self] id, edge, delta in
                Self.runOnMain {
                    self?.trimSingleClipTimelineEdge(itemID: id, edge: edge, delta: delta)
                }
            },
            onResizeTransition: { [weak self] joinID, duration in
                Self.runOnMain {
                    self?.handleNLEResizeTransition(joinID: joinID, duration: duration)
                }
            },
            onSplitAtPlayhead: { [weak self] in
                Self.runOnMain {
                    self?.splitTimeline()
                }
            },
            onSplitAtTime: { [weak self] time in
                Self.runOnMain {
                    self?.splitTimeline(at: time)
                }
            },
            onSelectSuggestedCut: { [weak self] time in
                Self.runOnMain {
                    guard let self else { return }
                    if let nearest = self.visibleShotSuggestions.min(by: {
                        abs($0.editedTime - time) < abs($1.editedTime - time)
                    }) {
                        self.selectShotSuggestion(nearest)
                    }
                }
            },
            onRemoveCut: { [weak self] joinID in
                Self.runOnMain {
                    self?.removeTimelineCut(joinID: joinID)
                }
            },
            onRemoveTransition: { [weak self] joinID in
                Self.runOnMain {
                    guard let self, let sectionID = self.incomingSectionID(forJoinID: joinID) else { return }
                    self.clearTimelineTransition(forIncomingSectionID: sectionID)
                }
            },
            onCloseGap: { [weak self] gapID in
                Self.runOnMain {
                    self?.closeTimelineGap(itemID: gapID)
                }
            },
            onMoveOverlay: { [weak self] itemID, deltaSeconds in
                Self.runOnMain {
                    self?.moveTextOverlayOnTimeline(itemID: itemID, deltaSeconds: deltaSeconds)
                }
            },
            onTrimOverlay: { [weak self] itemID, edge, deltaSeconds in
                Self.runOnMain {
                    self?.trimTextOverlayOnTimeline(itemID: itemID, edge: edge, deltaSeconds: deltaSeconds)
                }
            }
        )
    }

    private nonisolated static func runOnMain(_ work: @MainActor @Sendable @escaping () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in
                work()
            }
        }
    }

    // MARK: - View Control Convenience

    func zoomInTimeline() {
        guard canUseNLETimelineControls else { return }
        if columnRegions.transport == .storyboard, let plan = unify.plan {
            let state = unifyNLETimelineState
            state.zoomIn(
                duration: plan.duration,
                viewportWidth: state.lastViewportWidth,
                frameRate: Double(max(1, plan.fps)),
                anchorTime: state.hoveredTime ?? unify.playbackClock.inspectTime
            )
            return
        }
        if columnRegions.transport == .composite, let composite = loadedRecord?.composite {
            let state = compositeNLETimelineState
            state.zoomIn(
                duration: composite.duration,
                viewportWidth: state.lastViewportWidth,
                frameRate: composite.project.output.frameRate.value,
                anchorTime: state.hoveredTime ?? composite.currentTime
            )
            return
        }
        nleTimelineState.zoomIn(
            duration: duration,
            viewportWidth: nleTimelineState.lastViewportWidth,
            frameRate: effectiveTimelineFPS,
            anchorTime: nleTimelineState.hoveredTime ?? playhead
        )
    }

    func zoomOutTimeline() {
        guard canUseNLETimelineControls else { return }
        if columnRegions.transport == .storyboard, let plan = unify.plan {
            let state = unifyNLETimelineState
            state.zoomOut(
                duration: plan.duration,
                viewportWidth: state.lastViewportWidth,
                frameRate: Double(max(1, plan.fps)),
                anchorTime: state.hoveredTime ?? unify.playbackClock.inspectTime
            )
            return
        }
        if columnRegions.transport == .composite, let composite = loadedRecord?.composite {
            let state = compositeNLETimelineState
            state.zoomOut(
                duration: composite.duration,
                viewportWidth: state.lastViewportWidth,
                frameRate: composite.project.output.frameRate.value,
                anchorTime: state.hoveredTime ?? composite.currentTime
            )
            return
        }
        nleTimelineState.zoomOut(
            duration: duration,
            viewportWidth: nleTimelineState.lastViewportWidth,
            frameRate: effectiveTimelineFPS,
            anchorTime: nleTimelineState.hoveredTime ?? playhead
        )
    }

    func fitTimeline() {
        guard canUseNLETimelineControls else { return }
        if columnRegions.transport == .storyboard {
            unifyNLETimelineState.fitToView()
            return
        }
        if columnRegions.transport == .composite {
            compositeNLETimelineState.fitToView()
            return
        }
        nleTimelineState.fitToView()
    }

    func toggleTimelineSnapping() {
        guard canUseNLETimelineControls else { return }
        // The Clip menu's tick reads the setting through the workspace.
        objectWillChange.send()
        if columnRegions.transport == .storyboard {
            unifyNLETimelineState.toggleSnapping()
            return
        }
        if columnRegions.transport == .composite {
            compositeNLETimelineState.toggleSnapping()
            return
        }
        nleTimelineState.toggleSnapping()
    }

    /// Why a timeline view command (zoom, fit or snapping) can't run now, for its key, menu item and palette row.
    func timelineViewUnavailableReason(_ action: ShortcutAction) -> String? {
        guard canUseNLETimelineControls else { return "Needs a video, Reel or Composite with its timeline showing" }
        if action == .toggleSnapping { return nil }
        let state: NLETimelineViewState
        let length: Double
        let fps: Double
        if columnRegions.transport == .storyboard, let plan = unify.plan {
            (state, length, fps) = (unifyNLETimelineState, plan.duration, Double(max(1, plan.fps)))
        } else if columnRegions.transport == .composite, let composite = loadedRecord?.composite {
            (state, length, fps) = (compositeNLETimelineState, composite.duration, composite.project.output.frameRate.value)
        } else {
            (state, length, fps) = (nleTimelineState, duration, effectiveTimelineFPS)
        }
        if action == .timelineZoomIn {
            return state.canZoomIn(duration: length, viewportWidth: state.lastViewportWidth, frameRate: fps)
                ? nil : "The timeline is already at its closest zoom"
        }
        return state.isFitted ? "The timeline already fits its view" : nil
    }

    /// Whether snapping is on for the timeline showing now.
    var timelineSnappingEnabled: Bool {
        switch columnRegions.transport {
        case .storyboard: unifyNLETimelineState.snappingEnabled
        case .composite: compositeNLETimelineState.snappingEnabled
        default: nleTimelineState.snappingEnabled
        }
    }

    // MARK: - Private Routing Helpers

    private func handleNLESelectTransition(joinID: String?) {
        guard let joinID, let incomingSectionID = incomingSectionID(forJoinID: joinID) else {
            selectedTransitionSectionID = nil
            nleTimelineState.selectedTransitionID = nil
            return
        }
        selectedTransitionSectionID = incomingSectionID
        if page == .videoEffects || page == .audio {
            page = .video
        }
        if page == .video {
            LuttySectionRegistry.open("video.transitions")
        }
    }

    /// The section that starts at a timeline cut.
    private func incomingSectionID(forJoinID joinID: String) -> UUID? {
        if let parsed = SingleClipTimelineOperations.parseJoinID(joinID),
           let segment = timelineSegments.first(where: { $0.id == parsed.beforeID }) {
            return segment.sectionID
        }
        return nleTimelineSnapshot.transitions.first(where: { $0.id == joinID })?.incomingSectionID
    }

    /// Routes a click on an Audio lane J-Cut / L-Cut split badge.
    /// Keeps `Video › Audio` active when already on Audio so `AudioShotAndJoinCard` shows the join immediately;
    /// otherwise switches to `Video › Edit` (`video.transitions`).
    func handleNLESelectAudioSplit(join: NLETransitionItem) {
        guard let incomingSectionID = join.incomingSectionID ?? incomingSectionID(forJoinID: join.id) else {
            selectedTransitionSectionID = nil
            nleTimelineState.selectedTransitionID = nil
            return
        }
        selectedTransitionSectionID = incomingSectionID
        if page != .audio {
            page = .video
            LuttySectionRegistry.open("video.transitions")
        }
    }

    private func handleNLEResizeTransition(joinID: String, duration: Double) {
        guard let incomingSectionID = incomingSectionID(forJoinID: joinID) else { return }
        var transition = grade.timeline.transition(forIncomingSectionID: incomingSectionID)
            ?? TimelineTransition(incomingSectionID: incomingSectionID, kind: .dissolve)
        transition.duration = duration
        setTimelineTransition(transition, control: sliderGesture == nil ? nil : "length")
    }

    private func handleNLESelectItem(id: String?) {
        selectedTransitionSectionID = nil
        nleTimelineState.selectedTransitionID = nil
        guard let id else {
            keepOnlyTimelineSelection(nil)
            videoEditDrillTarget = .clip
            return
        }
        if let uuid = UUID(uuidString: id),
           let segment = timelineSegments.first(where: { $0.id == uuid }) {
            selectTimelineSegment(segment)
            openShotControls(segment.id)
            return
        }
        if id.hasPrefix("vfx:"),
           let uuid = UUID(uuidString: String(id.dropFirst("vfx:".count))),
           grade.videoFX.contains(where: { $0.id == uuid }) {
            selectedVideoFXID = uuid
            if page != .videoEffects {
                page = .videoEffects
            }
            LuttySectionRegistry.open("video.fx")
            return
        }
        if id.hasPrefix("vfxkf:") {
            let parts = id.split(separator: ":")
            if parts.count >= 3,
               let uuid = UUID(uuidString: String(parts[1])),
               let ms = Double(parts[2]) {
                selectedVideoFXID = uuid
                selectedTimelineKeyframeID = id
                scrub(to: ms / 1000.0, precise: true)
            }
            if page != .videoEffects {
                page = .videoEffects
            }
            LuttySectionRegistry.open("video.fx")
            return
        }
        if id.hasPrefix("mkf:") {
            let parts = id.split(separator: ":")
            if parts.count >= 3, let ms = Double(parts[2]) {
                selectedVideoFXID = nil
                selectedTimelineKeyframeID = id
                scrub(to: ms / 1000.0, precise: true)
            }
            if page != .videoEffects {
                page = .videoEffects
            }
            LuttySectionRegistry.open("video.motion")
            return
        }
        if id.hasPrefix("overlay:"),
           let uuid = UUID(uuidString: String(id.dropFirst("overlay:".count))),
           grade.textOverlays.contains(where: { $0.id == uuid }) {
            // UX-091: selecting a text bar selects that overlay in place without forcing a tab switch.
            selectedTextOverlay = uuid
            if page == .video {
                videoEditDrillTarget = .textOverlay(uuid)
            }
            return
        }
        if id.hasPrefix("moment:"),
           let uuid = UUID(uuidString: String(id.dropFirst("moment:".count))) {
            selectMoment(uuid)
            if let entry = momentLaneEntries.first(where: { $0.id == uuid }),
               let time = entry.navigationTime {
                scrub(to: time, precise: true)
            }
            return
        }
        if let uuid = UUID(uuidString: id) {
            if grade.textOverlays.contains(where: { $0.id == uuid }) {
                selectedTextOverlay = uuid
            } else if let entry = momentLaneEntries.first(where: { $0.id == uuid }) {
                selectMoment(uuid)
                if let time = entry.navigationTime {
                    scrub(to: time, precise: true)
                }
            }
        }
    }

    /// Routes single-clip volume line drags, key bursts, typed entry and Escape through `setShotVolume`
    /// with one `sliderEditing` gesture so each interaction is one undo step and Escape leaves none.
    private func handleNLESetShotVolume(shotID: UUID, gainDB: Double, phase: NLEShotVolumePhase) {
        switch phase {
        case .began:
            openShotControls(shotID)
            sliderEditing(true)
        case .changed:
            setShotVolume(shotID, to: gainDB)
        case .ended:
            // Every value was already sent as `.changed`. Writing here could bring back one that Undo has removed.
            sliderEditing(false)
        case .cancelled:
            // Write the original dB back under the same merge key before ending the gesture so
            // `EditHistory.recordPatches` drops the empty transaction.
            setShotVolume(shotID, to: gainDB)
            sliderEditing(false)
        }
    }

    /// Selects a shot clicked on the timeline and, on Video › Edit, shows its speed, freeze or gap controls.
    func openShotControls(_ id: UUID) {
        selectedTimelineSegment = id
        guard page == .video else { return }
        videoEditDrillTarget = .shot(id)
        LuttySectionRegistry.open("video.shot")
    }

    // MARK: - What Delete Acts On

    var timelineSelection: TimelineSelection {
        TimelineSelection(shot: selectedTimelineSegment, cut: selectedTransitionSectionID, title: selectedTextOverlay,
                          effect: selectedVideoFXID, keyframe: selectedTimelineKeyframeID)
    }

    /// What Delete acts on: the thing last clicked on the timeline, or nil.
    var timelineDeleteTarget: TimelineDeleteTarget? {
        guard isVideo else { return nil }
        if let keyframe = selectedTimelineKeyframeID, timelineKeyframe(id: keyframe) == nil { return nil }
        return TimelineDeleteTarget.resolve(
            timelineSelection, segments: timelineSegments, transitions: grade.timeline.transitions,
            titles: grade.textOverlays.map(\.id), effects: grade.videoFX.map(\.id)
        )
    }

    /// The Delete command's name for the current selection, naming the shot when one is selected.
    var timelineDeleteTitle: String {
        guard let target = timelineDeleteTarget else { return "Delete Shot" }
        if case .shot(let id) = target, let shot = timelineSegments.first(where: { $0.id == id }) {
            return "Delete \(SingleClipShotNaming.shotTitle(for: shot, in: timelineSegments))"
        }
        return target.commandTitle
    }

    var timelineDeleteUnavailableReason: String? {
        guard isVideo else { return "Open a video to edit its timeline." }
        guard timelineDeleteTarget == nil else { return nil }
        return TimelineDeleteTarget.unavailableReason(for: timelineSelection, segments: timelineSegments)
    }

    /// Deletes the selected timeline item: the Delete key, the timeline's Delete button and the Clip menu all come here.
    func deleteSelectedTimelineItem() {
        guard let target = timelineDeleteTarget else {
            if let reason = timelineDeleteUnavailableReason { status = "Nothing deleted. " + reason }
            return
        }
        let before = grade
        switch target {
        case .title(let id): removeTextOverlayFromTimeline(id)
        case .keyframe(let id): deleteTimelineKeyframe(id: id)
        case .effect(let id): removeVideoFXSpan(id: id)
        case .transition(let sectionID): clearTimelineTransition(forIncomingSectionID: sectionID)
        case .cut(let sectionID):
            if let joinID = timelineJoinID(forIncomingSectionID: sectionID) { removeTimelineCut(joinID: joinID) }
        case .shot(let id), .freeze(let id), .gap(let id): deleteTimelineShotWithConfirmation(id)
        }
        // What couldn't be deleted stays selected.
        guard grade.timeline != before.timeline || grade.textOverlays != before.textOverlays
            || grade.videoFX != before.videoFX || grade.clipMotion != before.clipMotion else { return }
        // Nothing takes its place, so pressing Delete again can't remove something nobody chose.
        keepOnlyTimelineSelection(nil)
    }

    // MARK: - Trims and Edits at the Playhead

    /// The playing shot under the playhead, when the playhead is inside it rather than on its first frame.
    var shotToTrimAtPlayhead: TimelineSegment? {
        guard isVideo, duration > 0,
              let shot = TimelineSegment.containing(playhead, in: timelineSegments), shot.kind == .clip else { return nil }
        let halfFrame = 0.5 / max(1, effectiveTimelineFPS)
        return playhead > shot.start + halfFrame && playhead < shot.end - halfFrame ? shot : nil
    }

    /// The shot or freeze whose edges the one-frame trims move: the selected one, or else the one under the playhead.
    var shotToTrimByFrame: TimelineSegment? {
        guard isVideo, duration > 0 else { return nil }
        if let selectedTimelineSegment {
            return timelineSegments.first { $0.id == selectedTimelineSegment && !$0.isGap }
        }
        return TimelineSegment.containing(playhead, in: timelineSegments).flatMap { $0.isGap ? nil : $0 }
    }

    func trimShotToPlayhead(_ side: TimelineEdits.TrimSide) {
        guard shotToTrimAtPlayhead != nil else {
            status = "Nothing trimmed. Move the playhead inside a shot first."
            return
        }
        splitTimeline(at: playhead, trimming: side)
    }

    /// Moves one edge of a shot by `frames`: later when positive, earlier when negative.
    func trimShotEdge(_ edge: NLETrimEdge, frames: Int) {
        guard let shot = shotToTrimByFrame else {
            status = "Nothing trimmed. Select a shot first."
            return
        }
        let before = grade.timeline
        trimSingleClipTimelineEdge(itemID: shot.id.uuidString, edge: edge,
                                   delta: Double(frames) / max(1, effectiveTimelineFPS),
                                   mergeKey: "timeline.trim.\(shot.id.uuidString).\(edge.rawValue)")
        if grade.timeline == before {
            status = "Nothing trimmed. This edge can't move any further."
        }
    }

    /// Moves the playhead to the previous or next cut, or to the clip's start or end.
    func goToTimelineEdit(forward: Bool) {
        guard isVideo, duration > 0,
              let time = TimelineEditNavigation.target(from: playhead, forward: forward, segments: timelineSegments,
                                                       frameRate: effectiveTimelineFPS) else { return }
        stopTransport()
        scrub(to: time, precise: true)
    }

    // MARK: - Single-Clip Direct Manipulation (UX-080, UX-082, UX-087, UX-091, UX-283)

    /// Deletes a shot, freeze or retained gap with a UXP-6 status confirmation naming the target (`UX-082`, `UX-087`).
    func deleteTimelineShotWithConfirmation(_ segmentID: UUID) {
        let segments = timelineSegments
        guard let segment = segments.first(where: { $0.id == segmentID }) else { return }
        if segment.isFreeze {
            selectedTimelineSegment = segmentID
            removeSelectedFreezeFrame()
            return
        }
        if segment.isGap {
            closeTimelineGap(itemID: segmentID.uuidString)
            return
        }
        let name = SingleClipShotNaming.shotTitle(for: segment, in: segments)
        let span = max(0, segment.end - segment.start)
        let spanText = SingleClipShotNaming.durationSeconds(span)
        guard deleteTimelineSegment(segmentID) else {
            status = "Nothing deleted. A clip needs at least one shot."
            return
        }
        let notice: String
        if rippleDelete {
            notice = "Deleted \(name); later shots moved \(spanText) earlier — ⌘Z restores it."
        } else {
            notice = "Deleted \(name) (\(spanText)) — left a black, silent gap. ⌘Z restores it."
        }
        lastCommandNotice = notice
        status = notice
    }

    /// Trims a shot's head/tail, rolls an interior cut, or resizes a freeze frame (`UX-080`).
    /// Trims with the same `mergeKey` in quick succession are one undo step.
    func trimSingleClipTimelineEdge(itemID: String, edge: NLETrimEdge, delta: Double, mergeKey: String? = nil) {
        guard let url = selection, isVideo, sourceDuration > 0,
              let segmentID = UUID(uuidString: itemID),
              delta.isFinite, abs(delta) > 1e-4 else { return }
        let oldTimeline = grade.timeline
        var inputTimeline = oldTimeline
        inputTimeline.rippleDelete = rippleDelete
        let segments = timelineSegments
        guard let result = SingleClipTimelineOperations.trimEdge(
            timeline: inputTimeline,
            segments: segments,
            segmentID: segmentID,
            edge: edge,
            deltaSeconds: delta,
            sourceDuration: sourceDuration,
            frameRate: effectiveTimelineFPS
        ) else {
            return
        }
        stopTransport()
        var next = grade
        next.timeline = result.timeline
        next.timeline.rippleDelete = rippleDelete
        TimelineEdits.syncShotGrades(&next.shotGrades, from: oldTimeline, to: next.timeline)
        next.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceDurationTime)
        edit(result.actionName, scope: .timeline, grade: next,
             mergeKey: mergeKey ?? timelineStepKey("trim.\(itemID).\(edge.rawValue)"))
        if tutorials.run?.source == url { tutorials.perform(edge == .leading ? .trimStart : .trimEnd) }
        if let segment = segments.first(where: { $0.id == segmentID }), segment.isFreeze {
            let updatedHold = next.timeline.segments(sourceDuration: sourceDurationTime)
                .first(where: { $0.id == segmentID })
                .map { $0.end - $0.start }
            if let updatedHold, updatedHold >= 0.1 {
                LuttySettings.shared.freezeFrameDefaultSeconds = updatedHold
            }
        }
        selectedTimelineSegment = segmentID
        var resume = min(max(0, result.editedPlayheadTime),
                         max(0, next.timeline.duration(sourceDuration: sourceDuration)))
        if edge == .trailing, let shot = next.timeline.segments(sourceDuration: sourceDuration)
            .first(where: { $0.id == segmentID && $0.kind == .clip }) {
            // The cut itself is the next shot's first frame. Stay on the last frame of the shot that was trimmed.
            resume = shot.lastFrameTime(frameRate: effectiveTimelineFPS)
        }
        reloadTimeline(url, at: resume)
        lastCommandNotice = result.confirmation
        status = result.confirmation
    }

    /// Heals a contiguous cut join between two shots (`UX-080`, `UX-081`).
    func removeTimelineCut(joinID: String) {
        guard let url = selection, isVideo, sourceDuration > 0 else { return }
        let oldTimeline = grade.timeline
        let segments = timelineSegments
        guard let result = SingleClipTimelineOperations.removeCut(
            timeline: oldTimeline,
            segments: segments,
            joinID: joinID,
            sourceDuration: sourceDuration
        ) else {
            let message = "This cut cannot be removed because footage between the shots was deleted or retimed."
            status = message
            lastCommandNotice = message
            return
        }
        stopTransport()
        var next = grade
        next.timeline = result.timeline
        next.timeline.rippleDelete = rippleDelete
        TimelineEdits.syncShotGrades(&next.shotGrades, from: oldTimeline, to: next.timeline)
        edit(result.actionName, scope: .timeline, grade: next)
        selectedTransitionSectionID = nil
        nleTimelineState.selectedTransitionID = nil
        selectedTimelineSegment = nil
        reloadTimeline(url, at: min(max(0, result.editedPlayheadTime),
                                    max(0, next.timeline.duration(sourceDuration: sourceDuration))))
        lastCommandNotice = result.confirmation
        status = result.confirmation
    }

    /// Closes a retained black gap on the timeline in one undoable step (`UX-087`).
    func closeTimelineGap(itemID: String) {
        guard let url = selection, isVideo, sourceDuration > 0,
              let gapID = UUID(uuidString: itemID) else { return }
        let oldTimeline = grade.timeline
        let segments = timelineSegments
        guard let result = SingleClipTimelineOperations.closeGap(
            timeline: oldTimeline,
            segments: segments,
            gapSegmentID: gapID,
            sourceDuration: sourceDuration
        ) else {
            return
        }
        stopTransport()
        var next = grade
        next.timeline = result.timeline
        next.timeline.rippleDelete = rippleDelete
        TimelineEdits.syncShotGrades(&next.shotGrades, from: oldTimeline, to: next.timeline)
        next.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceDurationTime)
        edit(result.actionName, scope: .timeline, grade: next)
        selectedTimelineSegment = nil
        reloadTimeline(url, at: min(max(0, result.editedPlayheadTime),
                                    max(0, next.timeline.duration(sourceDuration: sourceDuration))))
        lastCommandNotice = result.confirmation
        status = result.confirmation
    }

    // MARK: - Text Overlay Direct Manipulation on Timeline (UX-091)

    func moveTextOverlayOnTimeline(itemID: String, deltaSeconds: Double) {
        if itemID.hasPrefix("vfx:") {
            moveVideoFXSpanOnTimeline(itemID: itemID, deltaSeconds: deltaSeconds)
            return
        }
        guard let uuid = parseOverlayUUID(itemID),
              let idx = grade.textOverlays.firstIndex(where: { $0.id == uuid }),
              duration > 0, deltaSeconds.isFinite, abs(deltaSeconds) > 1e-4 else { return }
        var next = grade
        let overlay = next.textOverlays[idx]
        let from = NLETimeRange(start: overlay.start ?? 0, end: overlay.end ?? duration)
        let to = from.moved(by: deltaSeconds, within: duration)
        selectedTextOverlay = uuid
        // At the clip's start or end there is nowhere to go, and a title on all the time stays that way.
        guard to.differs(from: from) else { return }
        next.textOverlays[idx].start = to.start
        next.textOverlays[idx].end = to.end
        edit("Move Title", scope: .text, grade: next, mergeKey: timelineStepKey("title.\(uuid.uuidString).move"))
        let title = overlayDisplayName(overlay)
        let notice = "Moved '\(title)' to \(MomentsLaneFormat.timecode(to.start))–\(MomentsLaneFormat.timecode(to.end)) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    func trimTextOverlayOnTimeline(itemID: String, edge: NLETrimEdge, deltaSeconds: Double) {
        if itemID.hasPrefix("vfx:") {
            trimVideoFXSpanOnTimeline(itemID: itemID, edge: edge, deltaSeconds: deltaSeconds)
            return
        }
        guard let uuid = parseOverlayUUID(itemID),
              let idx = grade.textOverlays.firstIndex(where: { $0.id == uuid }),
              duration > 0, deltaSeconds.isFinite, abs(deltaSeconds) > 1e-4 else { return }
        var next = grade
        let overlay = next.textOverlays[idx]
        let from = NLETimeRange(start: overlay.start ?? 0, end: overlay.end ?? duration)
        let to = from.trimmed(edge, by: deltaSeconds, within: duration)
        selectedTextOverlay = uuid
        guard to.differs(from: from) else { return }
        next.textOverlays[idx].start = to.start
        next.textOverlays[idx].end = to.end
        edit("Retimed Title", scope: .text, grade: next, mergeKey: timelineStepKey("title.\(uuid.uuidString).\(edge.rawValue)"))
        let title = overlayDisplayName(overlay)
        let notice = "Retimed '\(title)' to \(MomentsLaneFormat.timecode(to.start))–\(MomentsLaneFormat.timecode(to.end)) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    func moveVideoFXSpanOnTimeline(itemID: String, deltaSeconds: Double) {
        let raw = itemID.hasPrefix("vfx:") ? String(itemID.dropFirst("vfx:".count)) : itemID
        guard let uuid = UUID(uuidString: raw),
              let idx = grade.videoFX.firstIndex(where: { $0.id == uuid }),
              duration > 0, deltaSeconds.isFinite, abs(deltaSeconds) > 1e-4 else { return }
        var span = grade.videoFX[idx]
        let from = NLETimeRange(start: span.startTime ?? 0, end: span.endTime ?? duration)
        let to = from.moved(by: deltaSeconds, within: duration)
        selectedVideoFXID = uuid
        guard to.differs(from: from) else { return }
        span.startTime = to.start
        span.endTime = to.end
        // Moved whole, its intensity rises and falls at the same places inside it.
        let shift = to.start - from.start
        span.intensityTrack.retime { $0 + shift }
        updateVideoFXSpan(span, label: "Move \(span.kind.displayName)", control: timelineStepKey("move"))
        let notice = "Moved '\(span.kind.displayName)' to \(MomentsLaneFormat.timecode(to.start))–\(MomentsLaneFormat.timecode(to.end)) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    func trimVideoFXSpanOnTimeline(itemID: String, edge: NLETrimEdge, deltaSeconds: Double) {
        let raw = itemID.hasPrefix("vfx:") ? String(itemID.dropFirst("vfx:".count)) : itemID
        guard let uuid = UUID(uuidString: raw),
              let idx = grade.videoFX.firstIndex(where: { $0.id == uuid }),
              duration > 0, deltaSeconds.isFinite, abs(deltaSeconds) > 1e-4 else { return }
        var span = grade.videoFX[idx]
        let from = NLETimeRange(start: span.startTime ?? 0, end: span.endTime ?? duration)
        let to = from.trimmed(edge, by: deltaSeconds, within: duration)
        selectedVideoFXID = uuid
        guard to.differs(from: from) else { return }
        span.startTime = to.start
        span.endTime = to.end
        updateVideoFXSpan(span, label: "Retime \(span.kind.displayName)", control: timelineStepKey(edge.rawValue))
        let notice = "Retimed '\(span.kind.displayName)' to \(MomentsLaneFormat.timecode(to.start))–\(MomentsLaneFormat.timecode(to.end)) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    // MARK: - Timeline Keyframe Direct Manipulation (Plan 111)

    private static let timelineKeyframeTolerance: Double = 0.02

    func moveTimelineKeyframe(item: NLEOverlayItem, to newTime: Double) {
        guard isVideo, duration > 0, newTime.isFinite else { return }
        let clampedNew = min(max(0, newTime), duration)
        let oldTime = item.anchorTime ?? item.timeRange.start
        guard abs(clampedNew - oldTime) > 1e-4 else { return }

        if item.id.hasPrefix("vfxkf:"),
           let spanID = parseFXKeyframeSpanID(item.id),
           var span = grade.videoFX.first(where: { $0.id == spanID }) {
            let updatedTrack = Self.movingKeyframes(in: span.intensityTrack, near: oldTime, to: clampedNew, tolerance: Self.timelineKeyframeTolerance)
            guard updatedTrack != span.intensityTrack else { return }
            span.intensityTrack = updatedTrack
            updateVideoFXSpan(span, label: "Retime \(span.kind.displayName) Keyframe", control: timelineStepKey("keyframe"))
            selectedVideoFXID = spanID
            selectedTimelineKeyframeID = "vfxkf:\(spanID.uuidString):\(Int((clampedNew * 1000).rounded()))"
            scrub(to: clampedNew, precise: true)
            return
        }

        if item.id.hasPrefix("mkf:") {
            var updated = grade.clipMotion
            updated.scale = Self.movingKeyframes(in: updated.scale, near: oldTime, to: clampedNew, tolerance: Self.timelineKeyframeTolerance)
            updated.panX = Self.movingKeyframes(in: updated.panX, near: oldTime, to: clampedNew, tolerance: Self.timelineKeyframeTolerance)
            updated.panY = Self.movingKeyframes(in: updated.panY, near: oldTime, to: clampedNew, tolerance: Self.timelineKeyframeTolerance)
            updated.rotationDegrees = Self.movingKeyframes(in: updated.rotationDegrees, near: oldTime, to: clampedNew, tolerance: Self.timelineKeyframeTolerance)
            updated.opacity = Self.movingKeyframes(in: updated.opacity, near: oldTime, to: clampedNew, tolerance: Self.timelineKeyframeTolerance)
            guard updated != grade.clipMotion else { return }
            setClipMotion(updated, label: "Retime Motion Keyframe", mergeKey: timelineStepKey("motionKeyframe"))
            if let index = updated.allKeyframeTimes.firstIndex(where: { abs($0 - clampedNew) < 1e-3 }) {
                selectedVideoFXID = nil
                selectedTimelineKeyframeID = "mkf:\(index):\(Int((clampedNew * 1000).rounded()))"
            }
            scrub(to: clampedNew, precise: true)
        }
    }

    /// A keyframe's time, from its timeline item's identifier, or nil once it has gone.
    func timelineKeyframe(id: String) -> Double? {
        let parts = id.split(separator: ":")
        guard parts.count == 3, let milliseconds = Double(parts[2]) else { return nil }
        let times: [Double] = if id.hasPrefix("mkf:") {
            grade.clipMotion.allKeyframeTimes
        } else if let spanID = parseFXKeyframeSpanID(id) {
            grade.videoFX.first { $0.id == spanID }?.intensityTrack.keyframes.map(\.time) ?? []
        } else {
            []
        }
        // The identifier holds the time as drawn, inside the clip.
        let distance = { (time: Double) in abs(min(self.duration, max(0, time)) - milliseconds / 1000) }
        guard let nearest = times.min(by: { distance($0) < distance($1) }),
              distance(nearest) <= Self.timelineKeyframeTolerance else { return nil }
        return nearest
    }

    func deleteTimelineKeyframe(id: String) {
        guard isVideo, let oldTime = timelineKeyframe(id: id) else { return }

        if id.hasPrefix("vfxkf:"),
           let spanID = parseFXKeyframeSpanID(id),
           var span = grade.videoFX.first(where: { $0.id == spanID }) {
            span.intensityTrack.removeKeyframe(near: oldTime, tolerance: Self.timelineKeyframeTolerance)
            updateVideoFXSpan(span, label: "Delete \(span.kind.displayName) Keyframe")
            return
        }

        if id.hasPrefix("mkf:") {
            var updated = grade.clipMotion
            updated.scale.removeKeyframe(near: oldTime, tolerance: Self.timelineKeyframeTolerance)
            updated.panX.removeKeyframe(near: oldTime, tolerance: Self.timelineKeyframeTolerance)
            updated.panY.removeKeyframe(near: oldTime, tolerance: Self.timelineKeyframeTolerance)
            updated.rotationDegrees.removeKeyframe(near: oldTime, tolerance: Self.timelineKeyframeTolerance)
            updated.opacity.removeKeyframe(near: oldTime, tolerance: Self.timelineKeyframeTolerance)
            if !updated.hasKeyframes {
                updated.preset = .none
            }
            setClipMotion(updated, label: "Delete Motion Keyframe")
        }
    }

    func setTimelineKeyframeEasing(item: NLEOverlayItem, easing: KeyframeEasing) {
        guard isVideo else { return }
        let oldTime = item.anchorTime ?? item.timeRange.start

        if item.id.hasPrefix("vfxkf:"),
           let spanID = parseFXKeyframeSpanID(item.id),
           var span = grade.videoFX.first(where: { $0.id == spanID }) {
            var changed = false
            for idx in span.intensityTrack.keyframes.indices
                where abs(span.intensityTrack.keyframes[idx].time - oldTime) <= Self.timelineKeyframeTolerance {
                if span.intensityTrack.keyframes[idx].easing != easing {
                    span.intensityTrack.keyframes[idx].easing = easing
                    changed = true
                }
            }
            if changed {
                updateVideoFXSpan(span, label: "Set Keyframe Easing")
            }
            return
        }

        if item.id.hasPrefix("mkf:") {
            var updated = grade.clipMotion
            let keyPaths: [WritableKeyPath<ClipMotion, KeyframedTrack>] = [
                \.scale, \.panX, \.panY, \.rotationDegrees, \.opacity,
            ]
            var changed = false
            for kp in keyPaths {
                var track = updated[keyPath: kp]
                for idx in track.keyframes.indices where abs(track.keyframes[idx].time - oldTime) <= Self.timelineKeyframeTolerance {
                    if track.keyframes[idx].easing != easing {
                        track.keyframes[idx].easing = easing
                        changed = true
                    }
                }
                updated[keyPath: kp] = track
            }
            if changed {
                setClipMotion(updated, label: "Set Keyframe Easing")
            }
        }
    }

    func timelineKeyframeEasing(for item: NLEOverlayItem) -> KeyframeEasing? {
        let oldTime = item.anchorTime ?? item.timeRange.start
        if item.id.hasPrefix("vfxkf:"),
           let spanID = parseFXKeyframeSpanID(item.id),
           let span = grade.videoFX.first(where: { $0.id == spanID }) {
            return span.intensityTrack.keyframes.first(where: { abs($0.time - oldTime) <= Self.timelineKeyframeTolerance })?.easing
        }
        if item.id.hasPrefix("mkf:") {
            let tracks = [
                grade.clipMotion.scale,
                grade.clipMotion.panX,
                grade.clipMotion.panY,
                grade.clipMotion.rotationDegrees,
                grade.clipMotion.opacity,
            ]
            for track in tracks {
                if let kf = track.keyframes.first(where: { abs($0.time - oldTime) <= Self.timelineKeyframeTolerance }) {
                    return kf.easing
                }
            }
        }
        return nil
    }

    private func parseFXKeyframeSpanID(_ itemID: String) -> UUID? {
        let parts = itemID.split(separator: ":")
        guard parts.count >= 3, parts[0] == "vfxkf" else { return nil }
        return UUID(uuidString: String(parts[1]))
    }

    private static func movingKeyframes(
        in track: KeyframedTrack,
        near oldTime: Double,
        to newTime: Double,
        tolerance: Double
    ) -> KeyframedTrack {
        guard !track.isEmpty else { return track }
        var moved = track.keyframes
        var changed = false
        for idx in moved.indices where abs(moved[idx].time - oldTime) <= tolerance {
            moved[idx].time = newTime
            changed = true
        }
        return changed ? KeyframedTrack(keyframes: moved) : track
    }

    func setTextOverlayStartToPlayhead(_ id: UUID) {
        guard let idx = grade.textOverlays.firstIndex(where: { $0.id == id }), duration > 0 else { return }
        var next = grade
        let end = next.textOverlays[idx].end ?? duration
        let newStart = min(max(0, playhead), max(0, end - 0.2))
        next.textOverlays[idx].start = newStart
        if next.textOverlays[idx].end == nil { next.textOverlays[idx].end = end }
        selectedTextOverlay = id
        edit("Set Title Start", scope: .text, grade: next)
    }

    func setTextOverlayEndToPlayhead(_ id: UUID) {
        guard let idx = grade.textOverlays.firstIndex(where: { $0.id == id }), duration > 0 else { return }
        var next = grade
        let start = next.textOverlays[idx].start ?? 0
        let newEnd = max(min(duration, playhead), min(duration, start + 0.2))
        if next.textOverlays[idx].start == nil { next.textOverlays[idx].start = start }
        next.textOverlays[idx].end = newEnd
        selectedTextOverlay = id
        edit("Set Title End", scope: .text, grade: next)
    }

    func showTextOverlayThroughout(_ id: UUID) {
        guard let idx = grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        next.textOverlays[idx].start = nil
        next.textOverlays[idx].end = nil
        selectedTextOverlay = id
        edit("Show Title Throughout", scope: .text, grade: next)
    }

    func removeTextOverlayFromTimeline(_ id: UUID) {
        guard let idx = grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        let title = overlayDisplayName(grade.textOverlays[idx])
        var next = grade
        next.textOverlays.remove(at: idx)
        if selectedTextOverlay == id { selectedTextOverlay = nil }
        edit("Delete Title '\(title)'", scope: .text, grade: next)
        let notice = "Deleted Title '\(title)' — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    private func parseOverlayUUID(_ itemID: String) -> UUID? {
        if itemID.hasPrefix("overlay:") {
            return UUID(uuidString: String(itemID.dropFirst("overlay:".count)))
        }
        return UUID(uuidString: itemID)
    }

    private func overlayDisplayName(_ overlay: TextOverlay) -> String {
        let trimmed = overlay.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Title" : String(trimmed.prefix(24))
    }

    // MARK: - Shot Detection Sensitivity Re-Thresholding (UX-283)

    /// Re-thresholds shot suggestions against the cached detector scores without rescanning (`UX-283`).
    func rethresholdShotSuggestions(to sensitivity: NLEShotSensitivity) {
        nleTimelineState.shotSensitivity = sensitivity
        guard let source = selection, isVideo, !MediaFormats.isMatroska(source),
              shots.phase == .idle else { return }
        let mapped: ShotDetection.Sensitivity = switch sensitivity {
        case .low: .low
        case .balanced: .balanced
        case .high: .high
        }
        let fingerprint = shots.suggestions?.fingerprint ?? SourceFingerprint(source)
        Task { [weak self] in
            guard let result = try? await ShotDetection.detect(source, sensitivity: mapped) else { return }
            guard let self, self.selection == source, self.shots.phase == .idle else { return }
            let cuts = result.boundaries
                .filter { $0.sourceTime.isNumeric && $0.sourceTime > .zero }
                .sorted { $0.sourceTime < $1.sourceTime }
                .map { ShotSuggestions.Cut(sourceTime: $0.sourceTime, score: $0.score) }
            if let fp = fingerprint ?? SourceFingerprint(source) {
                self.shots.suggestions = ShotSuggestions(source: source, fingerprint: fp, cuts: cuts)
                self.shots.selected = nil
            }
        }
    }

    private func handleNLESelectEffectBadge(itemID: String, badge: NLEEffectBadge, toggleBypass: Bool) {
        nleTimelineState.selectedTransitionID = nil

        if toggleBypass && badge.canToggleBypass {
            if toggleNLEEffectBypass(badge: badge) {
                return
            }
        }

        // Plain click (or non-bypassable badge): select owning timeline segment first if applicable.
        if let uuid = UUID(uuidString: itemID),
           let segment = timelineSegments.first(where: { $0.id == uuid }),
           selectedTimelineSegment != segment.id {
            selectTimelineSegment(segment)
        }

        // Align inspector edit scope / active layer context with the clicked badge.
        if badge.id.hasPrefix("colour.shotGrade.") || badge.id.hasPrefix("style.shotMatch.") {
            if showsShotPictureScope {
                pictureEditScope = .shot
            }
        } else if badge.id == "colour.picture" || badge.id == "colour.tonalRGB" {
            if isEditingAdjustmentLayer {
                selectWholeImageTarget()
            }
            if pictureEditScope != .clip {
                pictureEditScope = .clip
            }
        } else if (badge.id.hasPrefix("style.layer.") || badge.id.hasPrefix("mask.")),
                  let layerID = badge.sourceEntityID,
                  grade.styleLayers.contains(where: { $0.id == layerID }) {
            selectedStyleLayer = layerID
        }

        if badge.category == .retime {
            if speedTarget != nil || selectedFreezeFrame != nil {
                showingSegmentSpeedPopover = true
            }
            return
        }

        if badge.targetInspectorSection == "picture.retouch" {
            openInspectorSection("picture.retouch")
            return
        }

        if badge.targetInspectorSection == "picture.depth" {
            openInspectorSection("picture.depth")
            return
        }

        if let destination = PaletteDestination.forInspectorSection(
            badge.targetInspectorSection,
            badgeDestination: badge.targetPaletteDestination
        ), let target = destination.page {
            beginPaletteJump(destination, page: target)
            return
        }

        openInspectorSection(badge.targetInspectorSection)
    }

    private func toggleNLEEffectBypass(badge: NLEEffectBadge) -> Bool {
        if badge.id.hasPrefix("style.layer."),
           let layerID = badge.sourceEntityID,
           let idx = grade.styleLayers.firstIndex(where: { $0.id == layerID }) {
            var next = grade
            next.styleLayers[idx].enabled.toggle()
            let layer = next.styleLayers[idx]
            let title = layer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = title.isEmpty ? "Style Layer" : title
            edit(layer.enabled ? "Enable \(displayName)" : "Bypass \(displayName)", scope: .styles, grade: next)
            return true
        }

        if badge.id.hasPrefix("style.shotMatch."),
           let sectionID = badge.sourceEntityID,
           var match = grade.shotGrades.shotMatch(for: sectionID) {
            match.options.enabled.toggle()
            var next = grade
            next.shotGrades.setShotMatch(match, for: sectionID)
            edit(match.options.enabled ? "Enable Shot Match" : "Bypass Shot Match", scope: .styles, grade: next)
            return true
        }

        if badge.id == "style.shotMatch",
           var match = grade.shotMatch {
            match.options.enabled.toggle()
            var next = grade
            next.shotMatch = match
            edit(match.options.enabled ? "Enable Shot Match" : "Bypass Shot Match", scope: .styles, grade: next)
            return true
        }

        if badge.id == "stabilise.clip" {
            toggleStabilisation()
            return true
        }

        if badge.id == "audio.removed" {
            var next = grade
            next.audio.removed.toggle()
            edit(next.audio.removed ? "Remove Audio Track" : "Restore Audio Track", scope: .audio, grade: next)
            return true
        }

        if badge.id == "audio.muted" {
            var next = grade
            if next.audio.muted {
                next.audio.muted = false
            } else if next.audio.leftMuted && next.audio.rightMuted {
                next.audio.leftMuted = false
                next.audio.rightMuted = false
            } else {
                next.audio.muted = true
            }
            let nowMuted = next.audio.muted || (next.audio.leftMuted && next.audio.rightMuted)
            edit(nowMuted ? "Mute Audio" : "Unmute Audio", scope: .audio, grade: next)
            return true
        }

        if badge.id == "audio.leftMuted" {
            var next = grade
            next.audio.leftMuted.toggle()
            edit(next.audio.leftMuted ? "Mute Left Audio Channel" : "Unmute Left Audio Channel", scope: .audio, grade: next)
            return true
        }

        if badge.id == "audio.rightMuted" {
            var next = grade
            next.audio.rightMuted.toggle()
            edit(next.audio.rightMuted ? "Mute Right Audio Channel" : "Unmute Right Audio Channel", scope: .audio, grade: next)
            return true
        }

        if badge.id == "audio.loudness" {
            var next = grade
            next.audio.normalizeLoudness.toggle()
            edit(
                next.audio.normalizeLoudness ? "Enable Normalise Loudness" : "Bypass Normalise Loudness",
                scope: .audio,
                grade: next
            )
            return true
        }

        return false
    }
}
