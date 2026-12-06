import Foundation
import LuttyCore
import SwiftUI

@MainActor
extension Workspace {
    private static let nleTimelineStates = NSMapTable<AnyObject, NLETimelineViewState>.weakToStrongObjects()

    /// Per-workspace UI state for `NLETimelineView` (zoom, magnetic snapping, hover, snap guide, transition selection).
    var nleTimelineState: NLETimelineViewState {
        if let existing = Self.nleTimelineStates.object(forKey: self) {
            return existing
        }
        let created = NLETimelineViewState()
        Self.nleTimelineStates.setObject(created, forKey: self)
        return created
    }

    /// True when NLE timeline view controls (zoom, fit, snap) are active for the current video or Composite timeline.
    var canUseNLETimelineControls: Bool {
        let regions = columnRegions
        guard regions.showsLanes else { return false }
        switch regions.transport {
        case .clip:
            return isVideo && duration > 0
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

        let input = SingleClipNLEInput(
            sourceURL: selection,
            isVideo: isVideo,
            grade: grade,
            sourceDuration: sourceDuration,
            frameRate: effectiveTimelineFPS,
            playheadTime: playheadTime,
            segments: timelineSegments,
            selectedSegmentID: selectedTimelineSegment,
            moments: resolved,
            selectedMomentID: selectedMomentID,
            selectedTextOverlayID: selectedTextOverlay,
            audioWaveform: audioWaveform,
            audioChannelCount: audioChannelCount,
            audioStatusMessage: audioLaneStatus,
            suggestedCutTimes: visibleShotSuggestions.map(\.editedTime),
            depthFocusKeyframes: focusKeyframes,
            showShotIndices: showsShotPictureScope,
            heightClass: .compact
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
                    self.nleTimelineState.selectedTransitionID = nil
                    self.deleteTimelineSegment(uuid)
                }
            },
            onSelectTransition: { [weak self] id in
                Self.runOnMain {
                    self?.nleTimelineState.selectedTransitionID = id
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
        if columnRegions.transport == .composite {
            compositeNLETimelineState.fitToView()
            return
        }
        nleTimelineState.fitToView()
    }

    func toggleTimelineSnapping() {
        guard canUseNLETimelineControls else { return }
        if columnRegions.transport == .composite {
            compositeNLETimelineState.toggleSnapping()
            return
        }
        nleTimelineState.toggleSnapping()
    }

    // MARK: - Private Routing Helpers

    private func handleNLESelectItem(id: String?) {
        nleTimelineState.selectedTransitionID = nil
        guard let id else {
            selectedTimelineSegment = nil
            return
        }
        if let uuid = UUID(uuidString: id),
           let segment = timelineSegments.first(where: { $0.id == uuid }) {
            selectTimelineSegment(segment)
            return
        }
        if id.hasPrefix("overlay:"),
           let uuid = UUID(uuidString: String(id.dropFirst("overlay:".count))),
           grade.textOverlays.contains(where: { $0.id == uuid }) {
            selectedTextOverlay = uuid
            page = .text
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
                page = .text
            } else if let entry = momentLaneEntries.first(where: { $0.id == uuid }) {
                selectMoment(uuid)
                if let time = entry.navigationTime {
                    scrub(to: time, precise: true)
                }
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
                next.audio.normalizeLoudness ? "Enable Normalize Loudness" : "Bypass Normalize Loudness",
                scope: .audio,
                grade: next
            )
            return true
        }

        return false
    }
}
