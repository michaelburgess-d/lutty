import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

extension CompositePlanner {
    /// Cuts `ranges` out of every recording of a take at once, so picture, screen and voice stay in step.
    ///
    /// `ranges` are seconds on the Composite timeline as `plan(_:sourceDurations:sourceEdits:)` plays it now. The cuts
    /// are kept in the returned project, not in the files' own edits. Scenes, marks and recordings that start later
    /// move up to close the hole. Music, backgrounds and stills play on uncut.
    ///
    /// Throws, changing nothing, unless every recording can be cut by the same amount.
    public static func removing(
        _ ranges: [Range<Double>],
        from project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    ) throws -> CompositeProject {
        let before = try plan(project, sourceDurations: sourceDurations, sourceEdits: sourceEdits)
        let holes = merged(ranges.compactMap { range in
            guard range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
            let start = max(0, range.lowerBound), end = min(before.duration.seconds, range.upperBound)
            return end > start ? CompositeRemovedRange(startSeconds: start, endSeconds: end) : nil
        })
        guard !holes.isEmpty else { throw LuttyError.message("Choose a part of the video to cut.") }

        var next = project
        var expected: [String: CMTime] = [:]
        for index in project.sources.indices {
            let source = project.sources[index]
            guard !source.isStillImage, source.role != .music, source.role != .background,
                  let timeline = before.clock.source(for: SourceSlotID(source.id)) else { continue }
            var length = timeline.timeMap.editedDuration
            var removed = source.removedRanges
            for hole in holes {
                let start = TimelineEdits.roundedTime(hole.startSeconds) - timeline.masterOffset
                let end = TimelineEdits.roundedTime(hole.endSeconds) - timeline.masterOffset
                let from = max(.zero, start), to = min(timeline.timeMap.editedDuration, end)
                if to > from {
                    length = length - (to - from)
                    removed += nativeRanges(playedFrom: from, to: to, in: timeline.timeMap)
                }
                // A recording that starts later moves up by what was cut before it.
                if start < .zero { next.sources[index].offsetSeconds -= (min(.zero, end) - start).seconds }
            }
            next.sources[index].removedRanges = merged(removed)
            expected[source.id] = length
        }
        guard next.sources.map(\.removedRanges) != project.sources.map(\.removedRanges) else {
            throw LuttyError.message("No recording plays there, so nothing was cut.")
        }
        guard expected.values.contains(where: { $0 > .zero }) else {
            throw LuttyError.message("That would remove the whole take, so nothing was cut.")
        }
        for hole in holes.reversed() { next.closeHole(from: hole.startSeconds, to: hole.endSeconds) }

        let after = try plan(next, sourceDurations: sourceDurations, sourceEdits: sourceEdits)
        for source in project.sources {
            guard let length = expected[source.id],
                  let actual = after.clock.source(for: SourceSlotID(source.id))?.timeMap.editedDuration else { continue }
            // A freeze or gap can't be cut in two. Refuse the cut rather than let one recording slip.
            guard abs((actual - length).seconds) < 0.001 else {
                let name = source.label ?? URL(fileURLWithPath: source.path).lastPathComponent
                throw LuttyError.message(
                    "\(name) has a gap or a frozen frame at the cut, so it would slip out of step. Nothing was cut.")
            }
        }
        return next
    }

    /// The recording's own times that play between two edited times.
    private static func nativeRanges(playedFrom from: CMTime, to end: CMTime,
                                     in map: TimelineTimeMap) -> [CompositeRemovedRange] {
        map.segments.compactMap { segment in
            guard segment.kind == .clip, segment.startTime < end, segment.endTime > from else { return nil }
            let start = segment.startTime >= from ? segment.sourceStartTime
                : map.primarySample(atEditedTime: from)?.sourceTime ?? segment.sourceStartTime
            let stop = segment.endTime <= end ? segment.sourceEndTime
                : map.primarySample(atEditedTime: end)?.sourceTime ?? segment.sourceEndTime
            return stop > start ? CompositeRemovedRange(startSeconds: start.seconds, endSeconds: stop.seconds) : nil
        }
    }

    private static func merged(_ ranges: [CompositeRemovedRange]) -> [CompositeRemovedRange] {
        ranges.sorted { $0.startSeconds < $1.startSeconds }.reduce(into: []) { result, range in
            if let last = result.last, range.startSeconds <= last.endSeconds + 1e-6 {
                result[result.count - 1].endSeconds = max(last.endSeconds, range.endSeconds)
            } else {
                result.append(range)
            }
        }
    }
}

private extension CompositeProject {
    /// Moves everything placed on the Composite timeline to close the hole left by `start..<end`.
    mutating func closeHole(from start: Double, to end: Double) {
        func moved(_ time: Double) -> Double { time <= start ? time : max(start, time - (end - start)) }
        let ordered = scenes.sorted { $0.startSeconds < $1.startSeconds }
        var kept: [CompositeScene] = []
        for (index, scene) in ordered.enumerated() {
            let next = index + 1 < ordered.count ? ordered[index + 1].startSeconds : .infinity
            let sceneEnd = min(next, scene.durationSeconds.map { scene.startSeconds + $0 } ?? next)
            // Scenes wholly inside the hole go. One that runs past it carries on from the cut.
            guard sceneEnd > end || scene.startSeconds < start else { continue }
            var copy = scene
            copy.startSeconds = moved(scene.startSeconds)
            if let length = scene.durationSeconds {
                copy.durationSeconds = moved(scene.startSeconds + length) - copy.startSeconds
            }
            kept.append(copy)
        }
        scenes = kept
        marks = marks.filter { !(start..<end).contains($0.timeSeconds) }.map {
            var mark = $0
            mark.timeSeconds = moved(mark.timeSeconds)
            return mark
        }
        redoMarkers = redoMarkers.filter { !(start..<end).contains($0.timeSeconds) }.map {
            var marker = $0
            marker.timeSeconds = moved(marker.timeSeconds)
            return marker
        }
    }
}
