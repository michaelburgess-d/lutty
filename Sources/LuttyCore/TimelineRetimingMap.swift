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

    /// Moves keyframes with their footage. Where the footage under a keyframe has gone, the footage on each side of the
    /// join gets a keyframe there with the value it already had, so what is left looks as it did.
    private func remap(_ track: KeyframedTrack) -> KeyframedTrack {
        guard !track.isEmpty, !pieces.isEmpty else { return track }
        var kept: [Keyframe] = []
        var lost: [Keyframe] = []
        for keyframe in track.keyframes {
            if let time = newTime(keyframe.time) {
                var updated = keyframe
                updated.time = time
                kept.append(updated)
            } else {
                lost.append(keyframe)
            }
        }
        guard !lost.isEmpty else { return KeyframedTrack(keyframes: kept) }

        for index in 0...pieces.count {
            let before = index > 0 ? pieces[index - 1] : nil
            let after = index < pieces.count ? pieces[index] : nil
            let goneFrom = before?.oldEnd ?? -.infinity
            let goneTo = after?.oldStart ?? .infinity
            guard lost.contains(where: { goneFrom < $0.time && $0.time < goneTo }) else { continue }
            let valueBefore = before.map { track.evaluate(at: $0.oldEnd, defaultValue: 0) }
            let valueAfter = after.map { track.evaluate(at: $0.oldStart, defaultValue: 0) }
            if let after, let valueAfter {
                // The new keyframe takes over the curve that was running there.
                let easing = track.keyframes.last { $0.time <= after.oldStart }?.easing ?? .smooth
                kept.removeAll { abs($0.time - after.newStart) <= Self.joinOffset }
                kept.append(Keyframe(time: after.newStart, value: valueAfter, easing: easing))
            }
            if let before, let valueBefore, valueAfter.map({ abs($0 - valueBefore) > 1e-9 }) ?? true {
                let time = after == nil ? before.newEnd : max(before.newStart, before.newEnd - Self.joinOffset)
                kept.removeAll { abs($0.time - time) < Self.joinOffset / 2 }
                kept.append(Keyframe(time: time, value: valueBefore, easing: .linear))
            }
        }
        return KeyframedTrack(keyframes: kept)
    }
}

// MARK: - Edits

public extension Grade {
    /// Whether anything is timed on the clip, so an edit that moves footage has something to keep in step with it.
    var hasTimedItems: Bool {
        if textOverlays.contains(where: { $0.start != nil || $0.end != nil }) { return true }
        if videoFX.contains(where: { $0.startTime != nil || $0.endTime != nil || !$0.intensityTrack.isEmpty }) { return true }
        if styleLayers.contains(where: { $0.isTimeRanged }) { return true }
        if retouch.contains(where: { $0.isTimed }) || retouchOperations.contains(where: { $0.isTimed }) { return true }
        if let reelCover, reelCover.sourceTimeSeconds == nil { return true }
        return clipMotion.hasKeyframes
    }

    /// Moves everything timed with the footage under it, after `timeline` has changed from `oldTimeline`. Every edit that moves footage in time calls this, in the app and in `lutty-cli`.
    mutating func keepTimedItemsInStep(from oldTimeline: TimelineEdits, sourceDuration: CMTime) {
        guard timeline != oldTimeline, hasTimedItems,
              sourceDuration.isNumeric, sourceDuration > .zero else { return }
        let map = TimelineRetimingMap(from: oldTimeline, to: timeline, sourceDuration: sourceDuration)
        textOverlays = map.remap(textOverlays)
        videoFX = map.remap(videoFX)
        clipMotion = map.remap(clipMotion)
        styleLayers = map.remap(styleLayers)
        retouch = map.remap(retouch)
        retouchOperations = map.remap(retouchOperations)
        reelCover = reelCover.map { map.remap($0) }
    }
}
