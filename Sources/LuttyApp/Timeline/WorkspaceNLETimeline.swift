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

    /// True when the single-clip NLE timeline view controls (zoom, fit, snap) are active for the current video.
    var canUseNLETimelineControls: Bool {
        isVideo && duration > 0 && columnRegions.showsLanes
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
                MainActor.assumeIsolated {
                    self?.handleNLESelectItem(id: id)
                }
            },
            onDeleteItem: { [weak self] id in
                MainActor.assumeIsolated {
                    guard let self, let uuid = UUID(uuidString: id) else { return }
                    self.deleteTimelineSegment(uuid)
                }
            },
            onSelectTransition: { [weak self] id in
                MainActor.assumeIsolated {
                    self?.nleTimelineState.selectedTransitionID = id
                }
            },
            onSelectEffectBadge: { [weak self] itemID, badge, toggleBypass in
                MainActor.assumeIsolated {
                    self?.handleNLESelectEffectBadge(itemID: itemID, badge: badge, toggleBypass: toggleBypass)
                }
            },
            onScrub: { [weak self] time, phase in
                MainActor.assumeIsolated {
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
                MainActor.assumeIsolated {
                    self?.splitTimeline()
                }
            },
            onSplitAtTime: { [weak self] time in
                MainActor.assumeIsolated {
                    self?.splitTimeline(at: time)
                }
            },
            onSelectSuggestedCut: { [weak self] time in
                MainActor.assumeIsolated {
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

    // MARK: - View Control Convenience

    func zoomInTimeline() {
        guard canUseNLETimelineControls else { return }
        nleTimelineState.zoomIn(duration: duration, viewportWidth: nleTimelineState.lastViewportWidth)
    }

    func zoomOutTimeline() {
        guard canUseNLETimelineControls else { return }
        nleTimelineState.zoomOut(duration: duration, viewportWidth: nleTimelineState.lastViewportWidth)
    }

    func fitTimeline() {
        guard canUseNLETimelineControls else { return }
        nleTimelineState.fitToView()
    }

    func toggleTimelineSnapping() {
        guard canUseNLETimelineControls else { return }
        nleTimelineState.toggleSnapping()
    }

    // MARK: - Private Routing Helpers

    private func handleNLESelectItem(id: String?) {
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

        if badge.category == .retime {
            showingSegmentSpeedPopover = true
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
        if (badge.id.hasPrefix("style.layer.") || badge.id.hasPrefix("mask.")),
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
            next.audio.muted.toggle()
            edit(next.audio.muted ? "Mute Audio" : "Unmute Audio", scope: .audio, grade: next)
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
