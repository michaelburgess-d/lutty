import CoreMedia
import Foundation

/// Moves everything timed on the edited clip when a cut, trim, speed, freeze or conform edit moves the footage under it:
/// titles, effects, motion keyframes, and style layers and retouching with a time range.
///
/// Mask and object tracks, brush tracks, focus keyframes, the stabilisation reference and moments hold source times, so
/// they stay on their frames without it.
///
/// The footage that is in both timelines is matched piece by piece. A time inside a piece moves with it. A time in
/// footage that has gone moves to the nearest footage left inside the same title or effect.
public struct TimelineRetimingMap: Sendable {
    /// Footage, a hold or a gap present in both timelines, with where it starts and ends in each.
    private struct Piece: Sendable {
        let oldStart: Double
        let oldEnd: Double
        let newStart: Double
        let newEnd: Double
        /// The old and new segments a speed change maps through. Nil moves evenly from one end to the other.
        let footage: (old: TimelineSegment, new: TimelineSegment)?

        func newTime(_ oldTime: Double) -> Double {
            let time = min(max(oldTime, oldStart), oldEnd)
            if let footage {
                let mapped = footage.new.editedTime(forSourceTime: footage.old.sourceTime(at: time))
                return min(max(mapped, newStart), newEnd)
            }
            guard oldEnd > oldStart else { return newStart }
            return newStart + (time - oldStart) / (oldEnd - oldStart) * (newEnd - newStart)
        }

        func oldTime(_ newTime: Double) -> Double {
            let time = min(max(newTime, newStart), newEnd)
            if let footage {
                let mapped = footage.old.editedTime(forSourceTime: footage.new.sourceTime(at: time))
                return min(max(mapped, oldStart), oldEnd)
            }
            guard newEnd > newStart else { return oldStart }
            return oldStart + (time - newStart) / (newEnd - newStart) * (oldEnd - oldStart)
        }
    }

    /// Times closer than this are the same time.
    private static let epsilon = 1e-6
    /// A title or effect left shorter than this has lost its footage.
    private static let shortestSpan = 1e-3
    /// How far before a join the last value of the footage before it is held.
    private static let joinOffset = 1e-3

    private let pieces: [Piece]
    /// New freezes that the old timeline did not have, by where they end.
    private let insertedHolds: [(start: Double, end: Double)]
    private let oldDuration: Double
    private let newDuration: Double

    public init(from oldTimeline: TimelineEdits, to newTimeline: TimelineEdits, sourceDuration: CMTime) {
        self.init(from: oldTimeline.segments(sourceDuration: sourceDuration),
                  to: newTimeline.segments(sourceDuration: sourceDuration))
    }

    public init(from old: [TimelineSegment], to new: [TimelineSegment]) {
        oldDuration = old.last?.end ?? 0
        newDuration = new.last?.end ?? 0

        // A whole shot that became a gap keeps its place, with any hold it had. So does a gap that became a shot.
        let oldSections = Dictionary(grouping: old, by: \.sectionID)
        let newSections = Dictionary(grouping: new, by: \.sectionID)
        var whole: Set<UUID> = []
        var pieces: [Piece] = []
        for (id, before) in oldSections {
            guard let after = newSections[id], (before + after).contains(where: \.isGap),
                  let oldFirst = before.first, let oldLast = before.last,
                  let newFirst = after.first, let newLast = after.last,
                  abs(oldFirst.sourceStart - newFirst.sourceStart) < Self.epsilon,
                  abs(oldLast.sourceEnd - newLast.sourceEnd) < Self.epsilon else { continue }
            whole.insert(id)
            pieces.append(Piece(oldStart: oldFirst.start, oldEnd: oldLast.end,
                                newStart: newFirst.start, newEnd: newLast.end, footage: nil))
        }
        var insertedHolds: [(start: Double, end: Double)] = []
        for after in new where !whole.contains(after.sectionID) {
            if after.isFreeze {
                if let before = old.first(where: { $0.isFreeze && !whole.contains($0.sectionID)
                    && ($0.id == after.id || abs($0.sourceStart - after.sourceStart) < Self.epsilon) }) {
                    pieces.append(Piece(oldStart: before.start, oldEnd: before.end,
                                        newStart: after.start, newEnd: after.end, footage: nil))
                } else {
                    insertedHolds.append((after.start, after.end))
                }
                continue
            }
            for before in old where !before.isFreeze && !whole.contains(before.sectionID) {
                let sourceStart = max(before.sourceStart, after.sourceStart)
                let sourceEnd = min(before.sourceEnd, after.sourceEnd)
                guard sourceEnd - sourceStart > Self.epsilon else { continue }
                if before.isGap || after.isGap {
                    // A partly kept gap has rate 0 on its segment; map its source span linearly so timed items survive.
                    guard before.isGap && after.isGap else { continue }
                    pieces.append(Piece(oldStart: before.start + (sourceStart - before.sourceStart),
                                        oldEnd: before.start + (sourceEnd - before.sourceStart),
                                        newStart: after.start + (sourceStart - after.sourceStart),
                                        newEnd: after.start + (sourceEnd - after.sourceStart),
                                        footage: nil))
                    continue
                }
                pieces.append(Piece(oldStart: before.editedTime(forSourceTime: sourceStart),
                                    oldEnd: before.editedTime(forSourceTime: sourceEnd),
                                    newStart: after.editedTime(forSourceTime: sourceStart),
                                    newEnd: after.editedTime(forSourceTime: sourceEnd),
                                    footage: (before, after)))
            }
        }
        self.pieces = pieces.sorted { $0.oldStart < $1.oldStart }
        self.insertedHolds = insertedHolds
    }

    // MARK: - What moves

    /// Moves timed titles. A title whose footage has all gone is left out. One with no times is unchanged.
    public func remap(_ overlays: [TextOverlay]) -> [TextOverlay] {
        remap(overlays, start: \.start, end: \.end)
    }

    /// Moves style layers with a time range. A layer whose footage has all gone is left out.
    public func remap(_ layers: [StyleLayerDecision]) -> [StyleLayerDecision] {
        remap(layers, start: \.startTime, end: \.endTime)
    }

    /// Moves retouch spots with a time range. A spot whose footage has all gone is left out.
    public func remap(_ spots: [RetouchSpot]) -> [RetouchSpot] {
        remap(spots, start: \.start, end: \.end)
    }

    /// Moves retouch strokes and patches with a time range. One whose footage has all gone is left out.
    public func remap(_ operations: [RetouchOperation]) -> [RetouchOperation] {
        remap(operations, start: \.start, end: \.end)
    }

    /// Moves timed effects and their intensity keyframes. An effect whose footage has all gone is left out.
    public func remap(_ effects: [VideoFXSpan]) -> [VideoFXSpan] {
        remap(effects, start: \.startTime, end: \.endTime).map { effect in
            var updated = effect
            updated.intensityTrack = remap(effect.intensityTrack)
            return updated
        }
    }

    /// Moves every motion keyframe.
    public func remap(_ motion: ClipMotion) -> ClipMotion {
        var updated = motion
        updated.scale = remap(motion.scale)
        updated.panX = remap(motion.panX)
        updated.panY = remap(motion.panY)
        updated.rotationDegrees = remap(motion.rotationDegrees)
        updated.opacity = remap(motion.opacity)
        return updated
    }

    /// Moves a reel cover chosen where there was no footage, such as over a gap. One with a source frame finds that frame
    /// itself, so it is unchanged.
    public func remap(_ cover: ReelCover) -> ReelCover {
        guard cover.sourceTimeSeconds == nil else { return cover }
        var updated = cover
        updated.timeSeconds = newTime(cover.timeSeconds)
            ?? pieces.first { $0.oldStart >= cover.timeSeconds }?.newStart
            ?? pieces.last?.newEnd ?? cover.timeSeconds
        return updated
    }

    /// Moves voice replacements with the footage under them. `sourceStart` advances past any part of the take whose
    /// footage has gone. One that loses footage from its middle, or gets a freeze there, becomes two, so the words after
    /// the join stay on their frames. Replacements whose footage has all gone are dropped.
    public func remap(_ replacements: [VoiceReplacement]) -> [VoiceReplacement] {
        remapPassages(replacements, minimumDuration: VoiceReplacement.minimumDurationSeconds, staysCovered: false,
                      id: \.id, start: \.start, end: \.end, sourceStart: \.sourceStart)
    }

    /// Moves picture replacements as `remap(_:)` moves voice replacements. Every frame that was covered stays covered: a
    /// new freeze, and a part too short to be a replacement of its own, which its neighbour takes in.
    public func remap(_ replacements: [PictureReplacement]) -> [PictureReplacement] {
        remapPassages(replacements, minimumDuration: PictureReplacement.minimumDurationSeconds, staysCovered: true,
                      id: \.id, start: \.start, end: \.end, sourceStart: \.sourceStart)
    }

    private func remapPassages<Item>(
        _ replacements: [Item],
        minimumDuration: Double,
        staysCovered: Bool,
        id: WritableKeyPath<Item, UUID>,
        start: WritableKeyPath<Item, Double>,
        end: WritableKeyPath<Item, Double>,
        sourceStart: WritableKeyPath<Item, Double>
    ) -> [Item] {
        guard !replacements.isEmpty, !pieces.isEmpty else { return replacements }
        return replacements.flatMap { item -> [Item] in
            let from = max(0, item[keyPath: start])
            let to = max(from, item[keyPath: end])
            if from >= oldDuration - Self.epsilon {
                let delta = newDuration - oldDuration
                let newStart = moved(from, to: from + delta)
                let newEnd = moved(to, to: to + delta)
                guard newEnd - newStart >= minimumDuration else { return [] }
                var updated = item
                updated[keyPath: start] = newStart
                updated[keyPath: end] = newEnd
                return [updated]
            }

            // Pieces that still follow each other as they did play the take straight through. `take` is how far into it.
            var runs: [(oldStart: Double, oldEnd: Double, newStart: Double, newEnd: Double, take: Double)] = []
            for piece in pieces where piece.oldEnd > from + Self.epsilon && piece.oldStart < to - Self.epsilon {
                let oldStart = max(from, piece.oldStart), oldEnd = min(to, piece.oldEnd)
                let newStart = piece.newTime(oldStart), newEnd = piece.newTime(oldEnd)
                if let last = runs.last, abs(oldStart - last.oldEnd) <= Self.shortestSpan,
                   abs(newStart - last.newEnd) <= Self.shortestSpan,
                   abs((last.newEnd - last.newStart) - (last.oldEnd - last.oldStart)) <= Self.shortestSpan {
                    runs[runs.count - 1].oldEnd = oldEnd
                    runs[runs.count - 1].newEnd = newEnd
                    continue
                }
                if staysCovered, let hold = insertedHolds.first(where: { abs($0.end - newStart) <= Self.shortestSpan }) {
                    if runs.isEmpty {
                        runs.append((oldStart, oldStart, hold.start, newStart, 0))
                    } else {
                        runs[runs.count - 1].newEnd = newStart
                    }
                }
                runs.append((oldStart, oldEnd, newStart, newEnd, oldStart - from))
            }
            if staysCovered {
                var index = 0
                while index < runs.count {
                    let run = runs[index]
                    guard run.newEnd - run.newStart < minimumDuration else { index += 1; continue }
                    if index > 0, abs(runs[index - 1].newEnd - run.newStart) <= Self.shortestSpan {
                        runs[index - 1].newEnd = run.newEnd
                        runs.remove(at: index)
                    } else if index + 1 < runs.count, abs(runs[index + 1].newStart - run.newEnd) <= Self.shortestSpan {
                        runs[index + 1].take = max(-item[keyPath: sourceStart], runs[index + 1].take - (run.newEnd - run.newStart))
                        runs[index + 1].newStart = run.newStart
                        runs.remove(at: index)
                    } else {
                        if run.newEnd - run.newStart > Self.shortestSpan {
                            runs[index].newStart = max(0, min(run.newStart, newDuration - minimumDuration))
                            runs[index].newEnd = runs[index].newStart + minimumDuration
                        }
                        index += 1
                    }
                }
            }

            var isFirst = true
            return runs.compactMap { run in
                let newStart = moved(run.oldStart, to: run.newStart)
                let newEnd = moved(abs(to - run.oldEnd) <= Self.epsilon ? to : run.oldEnd, to: run.newEnd)
                guard newEnd - newStart >= minimumDuration - Self.epsilon else { return nil }
                var updated = item
                if !isFirst { updated[keyPath: id] = UUID() }
                isFirst = false
                updated[keyPath: start] = newStart
                updated[keyPath: end] = newEnd
                if abs(run.take) > Self.epsilon { updated[keyPath: sourceStart] = item[keyPath: sourceStart] + run.take }
                return updated
            }
        }
    }

    // MARK: - Times

    private func remap<Item>(_ items: [Item], start: WritableKeyPath<Item, Double?>,
                             end: WritableKeyPath<Item, Double?>) -> [Item] {
        items.compactMap { item in
            guard let times = span(start: item[keyPath: start], end: item[keyPath: end]) else { return nil }
            var updated = item
            updated[keyPath: start] = times.start
            updated[keyPath: end] = times.end
            return updated
        }
    }

    /// The new start and end, or nil when none of the footage between the old ones is left.
    private func span(start: Double?, end: Double?) -> (start: Double?, end: Double?)? {
        guard start != nil || end != nil, !pieces.isEmpty else { return (start, end) }
        let from = max(0, start.flatMap { $0.isFinite ? $0 : nil } ?? 0)
        let to = end.flatMap { $0.isFinite ? $0 : nil } ?? .infinity
        // Nothing was under it before, so no footage has gone. It keeps its distance from the end.
        if from >= oldDuration - Self.epsilon {
            return (start.map { moved($0, to: $0 + newDuration - oldDuration) },
                    end.map { moved($0, to: $0 + newDuration - oldDuration) })
        }
        guard let first = pieces.firstIndex(where: { $0.oldEnd > from + Self.epsilon }),
              let last = pieces.lastIndex(where: { $0.oldStart < to - Self.epsilon }), first <= last else { return nil }
        let newStart = holdStart(pieces[first].newTime(from))
        let newEnd = pieces[last].newTime(to)
        guard newEnd - newStart >= min(Self.shortestSpan, to - from) else { return nil }
        return (start.map { moved($0, to: newStart) }, end.map { moved($0, to: newEnd) })
    }

    /// The new time of one old time, or nil when its footage has gone.
    public func newTime(_ time: Double) -> Double? {
        if time > oldDuration + Self.epsilon { return time + newDuration - oldDuration }
        if let piece = pieces.first(where: { $0.oldStart - Self.epsilon <= time && time < $0.oldEnd - Self.epsilon }) {
            return moved(time, to: holdStart(piece.newTime(time)))
        }
        return pieces.last { abs($0.oldEnd - time) <= Self.epsilon }.map { moved(time, to: $0.newTime(time)) }
    }

    /// The first frame of footage after a new freeze is also the frame it holds, so what starts there starts with
    /// the freeze.
    private func holdStart(_ time: Double) -> Double {
        insertedHolds.first { abs($0.end - time) <= Self.epsilon }?.start ?? time
    }

    /// `new`, or `old` exactly when nothing moved, so an edit elsewhere doesn't touch the item.
    private func moved(_ old: Double, to new: Double) -> Double {
        abs(new - old) <= Self.epsilon ? old : max(0, new)
    }

    /// Moves keyframes with their footage, so every frame left looks as it did. A curve that no longer fits the footage
    /// under it, because part of that footage has gone, been held or changed speed, gets keyframes there with the
    /// values it already had.
    private func remap(_ track: KeyframedTrack) -> KeyframedTrack {
        guard !track.isEmpty, !pieces.isEmpty else { return track }
        var moved = KeyframedTrack(keyframes: track.keyframes.compactMap { keyframe in
            newTime(keyframe.time).map { time in
                var updated = keyframe
                updated.time = time
                return updated
            }
        })
        let values = track.keyframes.map(\.value)
        let range = (values.max() ?? 0) - (values.min() ?? 0)
        if moved.isEmpty {
            // Every keyframe has gone. Start from the value at the first join after them, then fit what is left.
            let gone = track.keyframes[0].time
            let after = pieces.first { $0.oldStart >= gone }
            guard let last = pieces.last else { return track }
            moved = KeyframedTrack(keyframes: [
                Keyframe(time: after?.newStart ?? last.newEnd,
                         value: track.evaluate(at: after?.oldStart ?? last.oldEnd, defaultValue: 0),
                         easing: easing(of: track, at: after?.oldStart ?? last.oldEnd)),
            ])
        }
        guard range > 0 else { return moved }

        let tolerance = range * 0.01
        var sections = sections(of: track, movedTo: moved)
        // Fitting one section can change a smooth curve beside it, so look again until nothing needs it.
        while let index = sections.firstIndex(where: { !fits($0, moved, track, tolerance: tolerance) }) {
            fit(sections.remove(at: index), of: track, into: &moved, tolerance: tolerance)
        }
        // The value before the first keyframe is held anyway, so one that only repeats it adds nothing.
        let own = Set(track.keyframes.map(\.id))
        while moved.keyframes.count > 1, moved.keyframes[0].value == moved.keyframes[1].value,
              !own.contains(moved.keyframes[0].id), moved.keyframes[1].easing != .smooth {
            moved.keyframes.removeFirst()
        }
        return moved
    }

    /// Footage between two keyframes or joins, where one curve ran.
    private struct Section {
        let piece: Piece
        let start: Double
        let end: Double
        /// The footage after it was somewhere else before, and had another value.
        let endsAtJump: Bool

        /// The last moment that belongs to this footage alone.
        var last: Double { endsAtJump ? end - TimelineRetimingMap.joinOffset : end }
    }

    private func sections(of track: KeyframedTrack, movedTo moved: KeyframedTrack) -> [Section] {
        let ordered = pieces.sorted { $0.newStart < $1.newStart }
        return ordered.indices.flatMap { index -> [Section] in
            let piece = ordered[index]
            // Too short to hold a change of its own.
            guard piece.newEnd - piece.newStart > Self.joinOffset * 4 else { return [] }
            let inside = moved.times.filter { $0 > piece.newStart + Self.epsilon && $0 < piece.newEnd - Self.epsilon }
            let bounds = [piece.newStart] + inside + [piece.newEnd]
            let endValue = track.evaluate(at: piece.oldEnd, defaultValue: 0)
            let jumps = ordered.indices.contains(index + 1)
                && abs(track.evaluate(at: ordered[index + 1].oldStart, defaultValue: 0) - endValue) > 1e-9
            return zip(bounds, bounds.dropFirst()).compactMap { start, end in
                guard end - start > Self.joinOffset * 4 else { return nil }
                return Section(piece: piece, start: start, end: end, endsAtJump: jumps && end == piece.newEnd)
            }
        }
    }

    private func value(of track: KeyframedTrack, in section: Section, at newTime: Double) -> Double {
        track.evaluate(at: section.piece.oldTime(newTime), defaultValue: 0)
    }

    private func fits(_ section: Section, _ moved: KeyframedTrack, _ track: KeyframedTrack, tolerance: Double) -> Bool {
        (0...8).allSatisfy { step in
            let time = section.start + (section.last - section.start) * Double(step) / 8
            // The very end can belong to the next keyframe, as it can after a hold.
            let sample = step == 8 ? time - Self.epsilon : time
            let now = moved.evaluate(at: sample, defaultValue: 0)
            return abs(now - value(of: track, in: section, at: sample)) <= tolerance
        }
    }

    /// Straight lines through `section` that follow the curve that ran there. A line is split only where it would miss.
    private func fit(_ section: Section, of track: KeyframedTrack, into moved: inout KeyframedTrack, tolerance: Double) {
        let oldStart = section.piece.oldTime(section.start)
        let running = easing(of: track, at: oldStart)
        var points = [section.start]
        if running != .hold { split(section, from: section.start, to: section.last, of: track, tolerance: tolerance, into: &points) }

        let inside = Set(moved.keyframes.filter {
            $0.time > section.start + Self.epsilon && $0.time < section.end - Self.epsilon
        }.map(\.id))
        moved.keyframes.removeAll { inside.contains($0.id) }
        for point in points {
            moved.setKeyframe(at: point, value: value(of: track, in: section, at: point),
                              easing: running == .hold ? .hold : .linear, tolerance: Self.epsilon)
        }
        // What follows keeps its own curve, so a keyframe already at the end stays as it is.
        guard !moved.times.contains(where: { abs($0 - section.last) <= Self.epsilon }) else { return }
        moved.setKeyframe(at: section.last, value: value(of: track, in: section, at: section.last - Self.epsilon),
                          easing: section.endsAtJump ? .linear : easing(of: track, at: section.piece.oldTime(section.last)),
                          tolerance: 0)
    }

    private func split(_ section: Section, from start: Double, to end: Double, of track: KeyframedTrack,
                       tolerance: Double, depth: Int = 0, into points: inout [Double]) {
        let first = value(of: track, in: section, at: start)
        let last = value(of: track, in: section, at: end - Self.epsilon)
        let misses = [0.25, 0.5, 0.75].contains { (part: Double) -> Bool in
            let curve = value(of: track, in: section, at: start + (end - start) * part)
            let line = first + (last - first) * part
            return abs(curve - line) > tolerance / 2
        }
        guard misses, depth < 5 else { return }
        let middle = (start + end) / 2
        split(section, from: start, to: middle, of: track, tolerance: tolerance, depth: depth + 1, into: &points)
        points.append(middle)
        split(section, from: middle, to: end, of: track, tolerance: tolerance, depth: depth + 1, into: &points)
    }

    private func easing(of track: KeyframedTrack, at oldTime: Double) -> KeyframeEasing {
        track.keyframes.last { $0.time <= oldTime + Self.epsilon }?.easing ?? .smooth
    }
}

// MARK: - Edits

public extension Grade {
    /// Whether anything is timed on the clip, so an edit that moves footage has something to keep in step with it.
    var hasTimedItems: Bool {
        if textOverlays.contains(where: { $0.start != nil || $0.end != nil }) { return true }
        if videoFX.contains(where: \.movesWithFootage) { return true }
        if styleLayers.contains(where: { $0.isTimeRanged }) { return true }
        if retouch.contains(where: { $0.isTimed }) || retouchOperations.contains(where: { $0.isTimed }) { return true }
        if !audio.voiceReplacements.isEmpty { return true }
        if !pictureReplacements.isEmpty { return true }
        if let reelCover, reelCover.sourceTimeSeconds == nil { return true }
        return clipMotion.hasKeyframes
    }

    /// Moves everything timed with the footage under it, after `timeline` has changed from `oldTimeline`.
    /// Picture and voice replacements always move with their content, whatever `includeOverlays` says.
    mutating func keepTimedItemsInStep(
        from oldTimeline: TimelineEdits,
        sourceDuration: CMTime,
        includeOverlays: Bool = true
    ) {
        guard timeline != oldTimeline, sourceDuration.isNumeric, sourceDuration > .zero else { return }
        let hasReplacements = !audio.voiceReplacements.isEmpty || !pictureReplacements.isEmpty
        guard (includeOverlays && hasTimedItems) || hasReplacements else { return }
        let map = TimelineRetimingMap(from: oldTimeline, to: timeline, sourceDuration: sourceDuration)
        if includeOverlays {
            textOverlays = map.remap(textOverlays)
            videoFX = map.remap(videoFX)
            clipMotion = map.remap(clipMotion)
            styleLayers = map.remap(styleLayers)
            retouch = map.remap(retouch)
            retouchOperations = map.remap(retouchOperations)
            reelCover = reelCover.map { map.remap($0) }
        }
        audio.voiceReplacements = map.remap(audio.voiceReplacements)
        pictureReplacements = map.remap(pictureReplacements)
    }
}
