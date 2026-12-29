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
        try requireRecordedSync(before, sourceEdits: sourceEdits)
        let holes = merged(ranges.compactMap { range in
            guard range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
            let start = max(0, range.lowerBound), end = min(before.duration.seconds, range.upperBound)
            return end > start ? CompositeRemovedRange(startSeconds: start, endSeconds: end) : nil
        })
        guard !holes.isEmpty else { throw LuttyError.message("Choose a part of the video to cut.") }

        var next = project
        var expected: [String: CMTime] = [:]
        var leavesSomething = false
        // A freeze or gap can't be cut in two. Refuse the cut rather than let one recording slip.
        func slips(_ source: CompositeSource) -> LuttyError {
            let name = source.label ?? URL(fileURLWithPath: source.path).lastPathComponent
            return .message("\(name) has a gap or a frozen frame at the cut, so it would slip out of step. Nothing was cut.")
        }
        for index in project.sources.indices {
            let source = project.sources[index]
            guard source.isTakeRecording, let timeline = before.clock.source(for: SourceSlotID(source.id)) else { continue }
            var length = timeline.timeMap.editedDuration
            var removed = source.removedRanges
            for hole in holes {
                let start = TimelineEdits.roundedTime(hole.startSeconds) - timeline.masterOffset
                let end = TimelineEdits.roundedTime(hole.endSeconds) - timeline.masterOffset
                let from = max(.zero, start), to = min(timeline.timeMap.editedDuration, end)
                if to > from {
                    guard !timeline.timeMap.segments.contains(where: { $0.kind != .clip && $0.startTime < to && $0.endTime > from })
                    else { throw slips(source) }
                    length = length - (to - from)
                    removed += nativeRanges(playedFrom: from, to: to, in: timeline.timeMap)
                }
                // A recording that starts later moves up by what was cut before it.
                if start < .zero { next.sources[index].offsetSeconds -= (min(.zero, end) - start).seconds }
            }
            next.sources[index].removedRanges = merged(removed)
            expected[source.id] = length
            // What is left may all be before the start, after a cut back to a redo marker.
            if (TimelineEdits.roundedTime(next.sources[index].offsetSeconds) + length) > .zero, length > .zero { leavesSomething = true }
        }
        guard next.sources.map(\.removedRanges) != project.sources.map(\.removedRanges) else {
            throw LuttyError.message("No recording plays there, so nothing was cut.")
        }
        guard leavesSomething else {
            throw LuttyError.message("That would remove the whole take, so nothing was cut.")
        }
        for hole in holes.reversed() { next.closeHole(from: hole.startSeconds, to: hole.endSeconds) }

        let after = try plan(next, sourceDurations: sourceDurations, sourceEdits: sourceEdits)
        for source in project.sources {
            guard let length = expected[source.id],
                  let actual = after.clock.source(for: SourceSlotID(source.id))?.timeMap.editedDuration else { continue }
            guard abs((actual - length).seconds) < 0.001 else { throw slips(source) }
        }
        return next
    }

    /// Returns a one-line warning when recordings of one take have different cuts or speeds of their own from Video,
    /// or `nil` when every recording's own edits map time the same way (allowing for offsets).
    ///
    /// Ignores music, backgrounds, stills, two regions of the same file, and edits that do not change timing
    /// (such as volume or colour).
    public static func videoTimingMismatchWarning(
        for project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    ) -> String? {
        let baseDirectory = project.sourceSessionDirectory.flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
        }
        var recordings: [CompositeSource] = []
        var seenPaths: Set<String> = []
        for source in project.sources {
            guard source.isTakeRecording else { continue }
            let key = source.resolvedURL(relativeTo: baseDirectory).path
            guard seenPaths.insert(key).inserted else { continue }
            recordings.append(source)
        }
        guard recordings.count >= 2 else { return nil }

        let maps = recordings.map { videoTimeMap(for: $0, sourceDurations: sourceDurations, sourceEdits: sourceEdits) }
        guard maps.contains(where: { $0 != nil }) else { return nil }

        let names = recordingNames(for: recordings)
        for i in recordings.indices {
            for j in (i + 1)..<recordings.count {
                if !timingMapsMatch(recordings[i], mapA: maps[i], recordings[j], mapB: maps[j]) {
                    return "\(names[i]) and \(names[j]) were cut differently in Video, so they may be out of step. Undo those cuts, then use Remove Passage here."
                }
            }
        }
        return nil
    }

    /// A Record session gives these three streams a shared clock. Only refuse
    /// actual drift in the part they play together. A shorter tail, a separately
    /// timed attachment or independent clips in a manual layout are legitimate.
    static func requireRecordedSync(
        _ plan: CompositePlan, sourceEdits: [String: CompositeSourceEditOverrides]
    ) throws {
        guard let directory = plan.project.sourceSessionDirectory,
              !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !sourceEdits.isEmpty else { return }
        // These IDs belong to the capture streams in CompositeProject+Session.
        let recordings = plan.project.sources.filter {
            $0.isTakeRecording && ["camera", "screen", "voice"].contains($0.id)
        }
        let maps = recordings.map { source -> TimelineTimeMap? in
            if let edited = videoTimeMap(for: source, sourceDurations: plan.sourceDurations, sourceEdits: sourceEdits) {
                return edited
            }
            guard let duration = plan.sourceDurations[source.id], duration > .zero else { return nil }
            return TimelineEdits().timeMap(sourceDuration: duration)
        }
        for i in recordings.indices {
            guard let a = maps[i] else { continue }
            for j in recordings.indices where j > i {
                guard let b = maps[j] else { continue }
                if !timingMapsMatch(recordings[i], mapA: a, recordings[j], mapB: b, overlapOnly: true) {
                    let names = recordingNames(for: recordings)
                    throw LuttyError.message("\(names[i]) and \(names[j]) play different parts of this take. Undo the individual timing edits in Video, then use Remove Passage in Composite.")
                }
            }
        }
    }

    private static func videoTimeMap(
        for source: CompositeSource,
        sourceDurations: [String: CMTime],
        sourceEdits: [String: CompositeSourceEditOverrides]
    ) -> TimelineTimeMap? {
        guard let override = sourceEdits[source.id] else { return nil }
        if let timeMap = override.timeMap {
            return isIdentityTiming(timeMap) ? nil : timeMap
        }
        if let timeline = override.timeline, timeline.changesPlayback {
            let dur: CMTime? = sourceDurations[source.id]
                ?? source.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? TimelineEdits.roundedTime($0) : nil }
            if let dur, TimelineTimeMath.isTimelineTime(dur), dur > .zero {
                let map = timeline.timeMap(sourceDuration: dur)
                return isIdentityTiming(map) ? nil : map
            }
        }
        return nil
    }

    private static func isIdentityTiming(_ map: TimelineTimeMap) -> Bool {
        guard map.sourceDuration > .zero else { return true }
        var cursor: CMTime = .zero
        for segment in map.segments {
            guard segment.kind == .clip,
                  segment.ramp == nil,
                  segment.rationalRate?.isUnit ?? true,
                  abs((segment.startTime - cursor).seconds) < 1e-4,
                  abs((segment.sourceStartTime - segment.startTime).seconds) < 1e-4,
                  abs((segment.sourceEndTime - segment.endTime).seconds) < 1e-4 else {
                return false
            }
            cursor = segment.endTime
        }
        return abs((cursor - map.sourceDuration).seconds) < 1e-4
    }

    private static func timingMapsMatch(
        _ a: CompositeSource, mapA: TimelineTimeMap?,
        _ b: CompositeSource, mapB: TimelineTimeMap?, overlapOnly: Bool = false
    ) -> Bool {
        switch (mapA, mapB) {
        case (nil, nil):
            return true
        case (.some, nil), (nil, .some):
            return false
        case let (.some(mapA), .some(mapB)):
            let offsetA = a.offsetSeconds
            let offsetB = b.offsetSeconds
            let endA = offsetA + mapA.editedDuration.seconds
            let endB = offsetB + mapB.editedDuration.seconds
            let overlapStart = max(overlapOnly ? 0 : -Double.infinity, offsetA, offsetB)
            let overlapEnd = min(endA, endB)
            if overlapEnd > overlapStart + 1e-4 {
                var boundaries: [Double] = [overlapStart, overlapEnd]
                for segment in mapA.segments {
                    let s = offsetA + segment.startTime.seconds
                    let e = offsetA + segment.endTime.seconds
                    if s > overlapStart + 1e-5 && s < overlapEnd - 1e-5 { boundaries.append(s) }
                    if e > overlapStart + 1e-5 && e < overlapEnd - 1e-5 { boundaries.append(e) }
                }
                for segment in mapB.segments {
                    let s = offsetB + segment.startTime.seconds
                    let e = offsetB + segment.endTime.seconds
                    if s > overlapStart + 1e-5 && s < overlapEnd - 1e-5 { boundaries.append(s) }
                    if e > overlapStart + 1e-5 && e < overlapEnd - 1e-5 { boundaries.append(e) }
                }
                boundaries.sort()
                var unique: [Double] = []
                for t in boundaries {
                    if let last = unique.last, abs(t - last) < 1e-5 { continue }
                    unique.append(t)
                }
                for (left, right) in zip(unique, unique.dropFirst()) where right - left > 1e-4 {
                    for fraction in [0.25, 0.5, 0.75] {
                        let master = left + (right - left) * fraction
                        let localA = master - offsetA
                        let localB = master - offsetB
                        let sampleA = mapA.primarySample(atEditedTime: TimelineEdits.roundedTime(localA))
                        let sampleB = mapB.primarySample(atEditedTime: TimelineEdits.roundedTime(localB))
                        switch (sampleA, sampleB) {
                        case (nil, nil):
                            continue
                        case (.some, nil), (nil, .some):
                            return false
                        case let (.some(sa), .some(sb)):
                            guard sa.kind == sb.kind,
                                  abs(sa.instantaneousRate - sb.instantaneousRate) < 1e-3 else {
                                return false
                            }
                            let deltaA = sa.sourceTime.seconds - localA
                            let deltaB = sb.sourceTime.seconds - localB
                            if abs(deltaA - deltaB) > 0.01 { return false }
                        }
                    }
                }
            }
            if overlapOnly { return true }
            if endA < endB - 0.01, !reachesSourceEnd(mapA) { return false }
            if endB < endA - 0.01, !reachesSourceEnd(mapB) { return false }
            return true
        }
    }

    private static func reachesSourceEnd(_ map: TimelineTimeMap) -> Bool {
        guard map.sourceDuration > .zero else { return true }
        guard let lastClip = map.segments.last(where: { $0.kind == .clip }) else { return false }
        return abs((map.sourceDuration - lastClip.sourceEndTime).seconds) < 0.01
    }

    private static func recordingNames(for recordings: [CompositeSource]) -> [String] {
        let roleCounts = Dictionary(recordings.map { ($0.role, 1) }, uniquingKeysWith: +)
        return recordings.map { source in
            if (roleCounts[source.role] ?? 0) == 1 {
                switch source.role {
                case .camera: return "Camera"
                case .screen: return "Screen"
                case .content: return "Content"
                case .voice: return "Voice"
                case .background: return "Background"
                case .music: return "Music"
                }
            }
            if let label = source.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                return label
            }
            return URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent
        }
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

public extension CompositeProject {
    /// True when at least one recording in the take can be cut by Remove Passage.
    var hasCuttableRecordings: Bool {
        sources.contains(where: \.isTakeRecording)
    }
}

private extension CompositeSource {
    /// Whether this is one of the take's recordings, which are always cut together.
    var isTakeRecording: Bool { !isStillImage && role != .music && role != .background }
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
        // A callout on a recording moves with that recording. One on the canvas is placed by the timeline.
        annotations = annotations.compactMap { annotation in
            guard annotation.anchor.isCanvas else { return annotation }
            var copy = annotation
            copy.startSeconds = moved(annotation.startSeconds)
            copy.endSeconds = moved(annotation.endSeconds)
            return copy.endSeconds > copy.startSeconds + 1e-6 ? copy : nil
        }
    }
}
