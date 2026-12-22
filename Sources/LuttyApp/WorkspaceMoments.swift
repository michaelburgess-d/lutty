import CoreMedia
import Foundation
import LuttyCore

@MainActor
extension Workspace {
    var isSourceDurationReady: Bool {
        sourceDurationTime.isNumeric && sourceDurationTime > .zero
    }

    func resolvedMoments(for file: URL) -> [Moment] {
        moments.resolvedMoments(for: file, committed: clipMoments(for: file))
    }

    var hasVisibleMoments: Bool {
        guard let file = selection else { return false }
        return !resolvedMoments(for: file).isEmpty
    }

    var hasStoredVisibleMoments: Bool { hasVisibleMoments }

    var hasMomentLane: Bool { columnRegions.momentsReady }

    var hasSelectedMoment: Bool {
        guard isVideo, let file = selection, let id = selectedMomentID else { return false }
        return resolvedMoments(for: file).contains { $0.id == id && $0.state != .dismissed }
    }

    var hasSelectedSuggestedMoment: Bool {
        guard isVideo, let file = selection, let id = selectedMomentID else { return false }
        return resolvedMoments(for: file).contains { $0.id == id && $0.state == .suggested }
    }

    var canKeepOnlyMoments: Bool {
        guard isVideo, isSourceDurationReady, let file = selection else { return false }
        let resolved = resolvedMoments(for: file)
        return !TimelineEdits.sourceRanges(for: resolved, scope: .auto).isEmpty
    }

    var momentFolderTargets: [URL] {
        let selectedVideos = visibleMedia.filter { batchSelection.contains($0) && GradeEngine.isVideo($0) }
        if !selectedVideos.isEmpty { return selectedVideos }
        let visibleVideos = visibleMedia.filter(GradeEngine.isVideo)
        if !visibleVideos.isEmpty { return visibleVideos }
        return media.filter(GradeEngine.isVideo)
    }

    var canAddMoment: Bool {
        guard isVideo, sourceDurationTime.isNumeric, sourceDurationTime > .zero,
              playhead >= 0, playhead < duration, retimedCarrier?.isPictureGap(at: playhead) != true,
              let segment = TimelineSegment.containing(playhead, in: momentSegments) else { return false }
        return !segment.isGap && !segment.isFreeze
    }

    private var momentSegments: [TimelineSegment] {
        retimedCarrier?.snappedSegments
            ?? ignoringSliderTicks { grade }.timeline.segments(sourceDuration: sourceDurationTime)
    }

    var momentLaneEntries: [MomentsLaneEntry] {
        guard isVideo, isSourceDurationReady, let file = selection else { return [] }
        let segments = momentSegments
        return resolvedMoments(for: file).compactMap { moment in
            guard moment.state != .dismissed else { return nil }
            let projection = moment.projection(segments: segments)
            let bounds = projection.editableBounds.map { $0.lowerBound.seconds...$0.upperBound.seconds }
            return MomentsLaneEntry(moment: moment, projection: projection, editableBounds: bounds)
        }
    }

    func selectMoment(_ id: UUID?) {
        selectedMomentID = id
    }

    func navigateMoment(forward: Bool) {
        let entries = momentLaneEntries
        let target = forward ? MomentsLaneNavigation.next(after: playhead, in: entries)
            : MomentsLaneNavigation.previous(before: playhead, in: entries)
        guard let target, let time = target.navigationTime else { return }
        selectMoment(target.id)
        scrub(to: time, precise: true)
    }

    func findMomentsForCurrent(force: Bool = false) {
        guard let file = selection, isVideo else { return }
        moments.findMoments(for: [file], force: force)
        if automation.recordingAsset == file {
            automation.captureMomentsAction(asset: file, action: .findMoments(force: force), title: "Find Moments")
        }
    }

    func findMomentsInFolder(force: Bool = false) {
        let targets = momentFolderTargets
        guard !targets.isEmpty else {
            status = "Open a folder with videos to find moments."
            return
        }
        moments.findMoments(for: targets, force: force)
    }

    func togglePlayMomentsOnly() {
        moments.playMomentsOnly.toggle()
        if moments.playMomentsOnly, playing {
            enforcePlayMomentsOnlyIfNeeded(at: playhead)
        }
        objectWillChange.send()
    }

    func clearMomentSuggestionsForCurrent() {
        guard let file = selection else { return }
        if let selectedID = selectedMomentID,
           moments.activeSuggestions(for: file).contains(where: { $0.id == selectedID }) {
            selectMoment(nil)
        }
        moments.clearSuggestions(for: file)
    }

    func addMoment(at seconds: Double) {
        guard let file = selection, canAddMoment else { return }
        do {
            let moment = try Moment.manual(at: momentEditedTime(seconds), segments: momentSegments)
            var updated = clipMoments(for: file)
            try updated.upsert(moment)
            commitMoments(updated, for: file, label: "Add Moment")
            succeeded(doing: "change the moment")
            moments.notifyCommittedChanged(for: file)
            selectMoment(moment.id)
            if tutorials.run?.source == file { tutorials.perform(.addMoment) } // VIDEO tutorials (round 2)
        } catch {
            report(error, doing: "change the moment", unaffected: "The clip’s moments are unchanged.")
        }
    }

    func keepMoment(_ id: UUID) {
        guard let file = selection else { return }
        var updated = clipMoments(for: file)
        guard let candidate = updated.moments.first(where: { $0.id == id })
            ?? moments.suggested(for: file).first(where: { $0.id == id }) else { return }
        do {
            try updated.upsert(candidate.withState(.kept))
            commitMoments(updated, for: file, label: "Keep Moment")
            succeeded(doing: "change the moment")
            moments.notifyCommittedChanged(for: file)
        } catch {
            report(error, doing: "change the moment", unaffected: "The clip’s moments are unchanged.")
        }
    }

    func setMomentBounds(_ id: UUID, start: Double, end: Double) {
        guard let file = selection else { return }
        var updated = clipMoments(for: file)
        guard let original = updated.moments.first(where: { $0.id == id })
            ?? moments.suggested(for: file).first(where: { $0.id == id }) else { return }
        do {
            let adjusted = try original.adjusted(start: momentEditedTime(start), end: momentEditedTime(end),
                                                 segments: momentSegments)
            try updated.upsert(adjusted)
            commitMoments(updated, for: file, label: "Adjust Moment")
            succeeded(doing: "change the moment")
            moments.notifyCommittedChanged(for: file)
        } catch {
            report(error, doing: "change the moment", unaffected: "The clip’s moments are unchanged.")
        }
    }

    func dismissMoment(_ id: UUID) {
        guard let file = selection else { return }
        var updated = clipMoments(for: file)
        guard let original = updated.moments.first(where: { $0.id == id })
            ?? moments.suggested(for: file).first(where: { $0.id == id }) else { return }
        do {
            try updated.upsert(original.withState(.dismissed))
            commitMoments(updated, for: file, label: "Dismiss Moment")
            succeeded(doing: "change the moment")
            moments.notifyCommittedChanged(for: file)
            if selectedMomentID == id { selectMoment(nil) }
        } catch {
            report(error, doing: "change the moment", unaffected: "The clip’s moments are unchanged.")
        }
    }

    func removeMoment(_ id: UUID) {
        guard let file = selection else { return }
        var updated = clipMoments(for: file)
        guard updated.remove(id: id) != nil else { return }
        commitMoments(updated, for: file, label: "Remove Moment")
        moments.notifyCommittedChanged(for: file)
        if selectedMomentID == id { selectMoment(nil) }
    }

    func cutToMoment(_ id: UUID) {
        guard let file = selection, isVideo, isSourceDurationReady else { return }
        guard let target = resolvedMoments(for: file).first(where: { $0.id == id }) else { return }
        applyKeepOnlySourceRanges([target.sourceStart..<target.sourceEnd], for: file,
                                  label: "Cut to Moment", automationScope: nil)
    }

    func keepOnlyMoments(scope: TimelineEdits.MomentKeepOnlyScope = .auto) {
        guard let file = selection, isVideo, isSourceDurationReady else { return }
        let resolved = resolvedMoments(for: file)
        let ranges = TimelineEdits.sourceRanges(for: resolved, scope: scope)
        guard !ranges.isEmpty else {
            status = "No moments to keep in this clip."
            return
        }
        let before = grade.timeline
        applyKeepOnlySourceRanges(ranges, for: file, label: "Keep Only Moments", automationScope: scope)
        // VIDEO tutorials (round 2): only a Keep Only that cut the tutorial's clip counts.
        if grade.timeline != before, selection == file, tutorials.run?.source == file {
            tutorials.perform(.keepOnlyMoments)
        }
    }

    private func applyKeepOnlySourceRanges(
        _ ranges: [Range<CMTime>],
        for file: URL,
        label: String,
        automationScope: TimelineEdits.MomentKeepOnlyScope?
    ) {
        let previous = grade
        var next = grade
        guard next.timeline.keepOnly(sourceRanges: ranges, sourceDuration: sourceDurationTime) else {
            status = keepOnlyNoOpStatus(for: ranges, timeline: previous.timeline)
            return
        }
        TimelineEdits.syncShotGrades(&next.shotGrades, from: previous.timeline, to: next.timeline)
        next.keepTimedItemsInStep(from: previous.timeline, sourceDuration: sourceDurationTime)
        let change = EditHistoryChange(media: file, before: previous, after: next)
        applyGradeChanges([change], grades: [file: next], label: label, scope: .timeline,
                          recordAutomation: automationScope == nil)
        if let automationScope, automation.recordingAsset == file {
            automation.captureMomentsAction(asset: file, action: .keepOnlyMoments(scope: automationScope), title: label)
        }
        selectedTimelineSegment = nil
        reloadTimeline(file, at: 0)
    }

    private func keepOnlyNoOpStatus(for ranges: [Range<CMTime>], timeline: TimelineEdits) -> String {
        let visible = timeline.segments(sourceDuration: sourceDurationTime)
        let clips = visible.filter { $0.kind == .clip }
        let clamped = ranges.compactMap { range -> Range<CMTime>? in
            guard range.lowerBound.isNumeric, range.upperBound.isNumeric,
                  range.lowerBound.seconds.isFinite, range.upperBound.seconds.isFinite else { return nil }
            let start = max(.zero, min(sourceDurationTime, range.lowerBound))
            let end = max(.zero, min(sourceDurationTime, range.upperBound))
            return start < end ? start..<end : nil
        }.sorted { lhs, rhs in
            lhs.lowerBound == rhs.lowerBound ? lhs.upperBound < rhs.upperBound : lhs.lowerBound < rhs.lowerBound
        }
        var merged: [Range<CMTime>] = []
        for range in clamped {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        let overlapsVisible = clips.contains { clip in
            merged.contains { max(clip.sourceStartTime, $0.lowerBound) < min(clip.sourceEndTime, $0.upperBound) }
        }
        guard overlapsVisible else {
            return "None of these moments overlap visible footage."
        }
        let alreadyMatches = !visible.contains(where: \.isGap) && clips.allSatisfy { clip in
            merged.contains { $0.lowerBound <= clip.sourceStartTime && clip.sourceEndTime <= $0.upperBound }
        }
        if !alreadyMatches && timeline.hasRetimeEdits {
            return "Could not cut to these moments without breaking exact retimed shots."
        }
        return "Timeline already matches these moments."
    }

    private func momentEditedTime(_ seconds: Double) -> CMTime {
        for segment in momentSegments {
            if segment.startTime.seconds == seconds { return segment.startTime }
            if segment.endTime.seconds == seconds { return segment.endTime }
        }
        return CMTime(seconds: seconds, preferredTimescale: 30_000_000)
    }
}
