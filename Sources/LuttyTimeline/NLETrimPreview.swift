import Foundation
import LuttyCore

/// What dragging one edge of a shot would do if it were let go now. Nothing is changed until then.
public struct NLETrimPreview: Equatable, Sendable {
    public let itemID: String
    public let edge: NLETrimEdge
    /// How far the edge has moved along the timeline as it is drawn now, after the edit's own limits.
    public let deltaSeconds: Double
    /// Where the edge is, on the timeline as it is drawn now. Below zero while putting back footage before the start.
    public let edgeTime: Double
    /// The item's length once trimmed.
    public let newDuration: Double
    /// Footage that would go: from this item, or from its neighbour when the cut between them moves.
    public let removedRange: NLETimeRange?
    /// Where footage that was trimmed earlier would come back. Nil before the start of the timeline, where there is
    /// no room to draw it.
    public let addedRange: NLETimeRange?
    /// The new first or last frame, in seconds of the source file. Nil when there is no frame to show.
    public let sourceTime: Double?
    /// The same frame's place on the timeline as it is now. Nil when it is outside this shot.
    public let shownTime: Double?
    /// Whether the item's own sound is trimmed with it.
    public let includesAudio: Bool

    /// The cut between this item and its neighbour moves, so one of them gives up what the other gains.
    public struct CutMove: Equatable, Sendable {
        /// Where the cut lands, less where it is now. The item's own length changes by another amount when the two
        /// play at different speeds.
        public let shift: Double
        /// The footage that goes, from whichever of the two gives it up, as it is drawn now.
        public let removed: NLETimeRange

        public init(shift: Double, removed: NLETimeRange) {
            self.shift = shift
            self.removed = removed
        }
    }

    public init(itemID: String, edge: NLETrimEdge, range: NLETimeRange, newDuration: Double,
                cutMove: CutMove? = nil, sourceTime: Double? = nil, shownTime: Double? = nil,
                includesAudio: Bool = false) {
        let length = newDuration.isFinite ? max(0, newDuration) : range.duration
        let change = length - range.duration
        let moved = cutMove?.shift ?? (edge == .leading ? -change : change)
        let from = edge == .leading ? range.start : range.end
        self.itemID = itemID
        self.edge = edge
        self.deltaSeconds = moved
        self.edgeTime = from + moved
        self.newDuration = length
        self.sourceTime = sourceTime
        self.shownTime = shownTime
        self.includesAudio = includesAudio
        let span = NLETimeRange(start: min(from, from + moved), end: max(from, from + moved))
        let hasMoved = abs(moved) > 1e-4
        if let cutMove {
            removedRange = hasMoved ? cutMove.removed : nil
            addedRange = nil
        } else {
            removedRange = hasMoved && change < 0 ? span : nil
            addedRange = hasMoved && change > 0 && !span.isEmpty ? span : nil
        }
    }

    /// Whether letting go would change anything.
    public var changesItem: Bool { abs(deltaSeconds) > 1e-4 }
}

extension SingleClipTimelineOperations {
    /// Runs the real trim and reports what it would do, so the drag shows exactly what letting go commits.
    /// Nil only when there is no such shot. A drag past a limit reports the edge at that limit.
    public static func trimPreview(
        from start: TrimSource,
        segments: [TimelineSegment],
        segmentID: UUID,
        edge: NLETrimEdge,
        deltaSeconds: Double,
        sourceDuration: Double,
        frameRate: Double = 30.0
    ) -> NLETrimPreview? {
        let timeline = start.timeline
        guard let segment = segments.first(where: { $0.id == segmentID }), !segment.isGap,
              sourceDuration.isFinite, sourceDuration > 0 else { return nil }
        let outcome = trimEdge(
            in: start, segmentID: segmentID, edge: edge, deltaSeconds: deltaSeconds,
            sourceDuration: TimelineEdits.roundedTime(sourceDuration), frameRate: frameRate,
            rippleDelete: timeline.rippleDelete
        )
        let trimmed = outcome?.timeline ?? timeline
        let after = trimmed.segments(sourceDuration: sourceDuration)
        let result = after.first(where: { $0.id == segmentID })
            ?? after.first(where: { $0.sectionID == segment.sectionID && $0.kind == segment.kind })
            ?? segment
        let halfFrame = 0.5 / (frameRate.isFinite && frameRate > 0 ? frameRate : 30)

        var source = result.sourceStart
        if !segment.isFreeze {
            if edge == .leading {
                // A touch inside the frame, so rounding can't land on the one before it.
                source += min(1e-4, max(0, result.sourceEnd - result.sourceStart) / 2)
            } else {
                source = trimmed.sourceTime(at: max(result.start, result.end - halfFrame), sourceDuration: sourceDuration)
                    ?? result.sourceStart
            }
        }
        let shown: Double? = segment.isFreeze ? segment.start
            : timeline.editedTime(forSourceTime: source, sourceDuration: sourceDuration)
                .flatMap { $0 >= segment.start - 1e-6 && $0 < segment.end ? $0 : nil }
        var cutMove: NLETrimPreview.CutMove?
        if outcome?.kind == .interiorRoll {
            let cut = edge == .leading ? segment.start : segment.end
            // The new cut's own frame, found where it is drawn now: everything between the two cuts goes.
            let footage = timeline.editedTime(forSourceTime: edge == .leading ? result.sourceStart : result.sourceEnd,
                                              sourceDuration: sourceDuration) ?? cut
            cutMove = .init(shift: (edge == .leading ? result.start : result.end) - cut,
                            removed: NLETimeRange(start: min(cut, footage), end: max(cut, footage)))
        }
        return NLETrimPreview(
            itemID: segmentID.uuidString, edge: edge, range: NLETimeRange(start: segment.start, end: segment.end),
            newDuration: result.end - result.start, cutMove: cutMove,
            sourceTime: source, shownTime: shown, includesAudio: !segment.isFreeze
        )
    }
}

extension NLETimelineGeometry {
    /// Snaps something being dragged. It never snaps back to where it started, given in `origins`, and does snap to
    /// the playhead. Pass `enabled` false while ⌘ is held.
    public static func dragSnap(time: Double, from origins: [Double], targets: [NLESnapTarget], playhead: Double?,
                                pixelsPerSecond: Double, enabled: Bool) -> NLESnapResult? {
        guard enabled else { return nil }
        let candidates = playhead.map { targets + [NLESnapTarget(time: $0, kind: .playhead, label: "Playhead")] } ?? targets
        return snap(
            time: time,
            targets: candidates.filter { target in !origins.contains { abs($0 - target.time) < 1e-3 } },
            pixelsPerSecond: pixelsPerSecond
        )
    }

    public static let trimHandleTargetWidth: Double = 24

    /// How wide each trim handle is, inside whatever transitions and cuts cover at the item's ends. The full 24 pt is
    /// used only where the middle keeps as much for clicking. Nil when there isn't room for handles.
    public static func trimHandleWidth(itemWidth: Double, leadingCover: Double = 0, trailingCover: Double = 0) -> Double? {
        let open = itemWidth - max(0, leadingCover) - max(0, trailingCover)
        guard open >= defaultMinimumTrimItemWidth else { return nil }
        return min(trimHandleTargetWidth, max(8, (open - trimHandleTargetWidth) / 2))
    }

    /// The left edge of a tooltip centred on `center`, moved only as far as needed to stay inside what is on screen.
    public static func tooltipOrigin(center: Double, width: Double, visibleStart: Double, visibleEnd: Double) -> Double {
        max(visibleStart, min(center - width / 2, visibleEnd - width))
    }
}
