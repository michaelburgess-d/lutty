import CoreMedia
import Foundation
import LuttyCore

@MainActor
extension Workspace {
    var isSourceDurationReady: Bool {
        sourceDurationTime.isNumeric && sourceDurationTime > .zero
    }

    var hasStoredVisibleMoments: Bool {
        selection.map { clipMoments(for: $0).moments.contains { $0.state != .dismissed } } ?? false
    }

    var hasMomentLane: Bool { columnRegions.momentsReady }

    var hasSelectedMoment: Bool {
        guard isVideo, let file = selection, let id = selectedMomentID else { return false }
        return clipMoments(for: file).moments.contains { $0.id == id && $0.state != .dismissed }
    }

    var canAddMoment: Bool {
        guard isVideo, sourceDurationTime.isNumeric, sourceDurationTime > .zero,
              playhead >= 0, playhead < duration, retimedCarrier?.isPictureGap(at: playhead) != true,
              let segment = TimelineSegment.containing(playhead, in: momentSegments) else { return false }
        return !segment.isGap && !segment.isFreeze
    }

    private var momentSegments: [TimelineSegment] {
        retimedCarrier?.snappedSegments ?? grade.timeline.segments(sourceDuration: sourceDurationTime)
    }

    var momentLaneEntries: [MomentsLaneEntry] {
        guard hasMomentLane, let file = selection else { return [] }
        let segments = momentSegments
        return clipMoments(for: file).moments.compactMap { moment in
            guard moment.state != .dismissed else { return nil }
            let projection = moment.projection(segments: segments)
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
            let moment = try Moment.manual(at: momentEditedTime(seconds), segments: momentSegments)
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
                                                 segments: momentSegments)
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
        for segment in momentSegments {
            if segment.startTime.seconds == seconds { return segment.startTime }
            if segment.endTime.seconds == seconds { return segment.endTime }
        }
        return CMTime(seconds: seconds, preferredTimescale: 30_000_000)
    }
}
