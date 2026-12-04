import CoreMedia
import Foundation
import LuttyCore

@MainActor
extension Workspace {
    var hasMomentLane: Bool {
        guard isVideo, let file = selection, sourceDurationTime.isNumeric, sourceDurationTime > .zero else { return false }
        return clipMoments(for: file).moments.contains { $0.state != .dismissed }
    }

    var hasSelectedMoment: Bool {
        guard isVideo, let file = selection, let id = selectedMomentID else { return false }
        return clipMoments(for: file).moments.contains { $0.id == id && $0.state != .dismissed }
    }

    var canAddMoment: Bool {
        guard isVideo, sourceDurationTime.isNumeric, sourceDurationTime > .zero,
              playhead >= 0, playhead < duration,
              (try? grade.timeline.requireUnretimedPlayback()) != nil else { return false }
        return TimelineSegment.containing(playhead, in: timelineSegments)?.isGap == false
    }

    var momentLaneEntries: [MomentsLaneEntry] {
        guard hasMomentLane, let file = selection else { return [] }
        return clipMoments(for: file).moments.compactMap { moment in
            guard moment.state != .dismissed,
                  let projection = try? moment.projection(timeline: grade.timeline, sourceDuration: sourceDurationTime) else {
                return nil
            }
            let bounds = projection.editableBounds.map { $0.lowerBound.seconds...$0.upperBound.seconds }
            return MomentsLaneEntry(moment: moment, projection: projection, editableBounds: bounds)
        }
    }

    func selectMoment(_ id: UUID?) {
        selectedMomentID = id
        if id != nil {
            selectedTimelineSegment = nil
            selectedTextOverlay = nil
        }
    }

    func navigateMoment(forward: Bool) {
        let entries = momentLaneEntries
        let target = forward ? MomentsLaneNavigation.next(after: playhead, in: entries)
            : MomentsLaneNavigation.previous(before: playhead, in: entries)
        guard let target, let time = target.navigationTime else { return }
        selectMoment(target.id)
        scrub(to: time, precise: true)
    }

    func addMoment(at seconds: Double) {
        guard let file = selection, canAddMoment else { return }
        do {
            let moment = try Moment.manual(at: momentEditedTime(seconds), timeline: grade.timeline,
                                           sourceDuration: sourceDurationTime)
            var moments = clipMoments(for: file)
            try moments.upsert(moment)
            commitMoments(moments, for: file, label: "Add Moment")
            selectMoment(moment.id)
        } catch {
            status = error.localizedDescription
        }
    }

    func setMomentBounds(_ id: UUID, start: Double, end: Double) {
        guard let file = selection else { return }
        var moments = clipMoments(for: file)
        guard let original = moments.moments.first(where: { $0.id == id }) else { return }
        do {
            let adjusted = try original.adjusted(start: momentEditedTime(start), end: momentEditedTime(end),
                                                 timeline: grade.timeline, sourceDuration: sourceDurationTime)
            try moments.upsert(adjusted)
            commitMoments(moments, for: file, label: "Adjust Moment")
        } catch {
            status = error.localizedDescription
        }
    }

    func dismissMoment(_ id: UUID) {
        guard let file = selection else { return }
        var moments = clipMoments(for: file)
        guard var moment = moments.moments.first(where: { $0.id == id }) else { return }
        do {
            moment.state = .dismissed
            try moments.upsert(moment)
            commitMoments(moments, for: file, label: "Dismiss Moment")
            if selectedMomentID == id { selectMoment(nil) }
        } catch {
            status = error.localizedDescription
        }
    }

    func removeMoment(_ id: UUID) {
        guard let file = selection else { return }
        var moments = clipMoments(for: file)
        guard moments.remove(id: id) != nil else { return }
        commitMoments(moments, for: file, label: "Remove Moment")
        if selectedMomentID == id { selectMoment(nil) }
    }

    private func momentEditedTime(_ seconds: Double) -> CMTime {
        for segment in grade.timeline.segments(sourceDuration: sourceDurationTime) {
            if segment.startTime.seconds == seconds { return segment.startTime }
            if segment.endTime.seconds == seconds { return segment.endTime }
        }
        return CMTime(seconds: seconds, preferredTimescale: 30_000_000)
    }
}
