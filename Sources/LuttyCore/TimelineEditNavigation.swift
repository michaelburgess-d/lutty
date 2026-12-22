import Foundation

/// The previous and next edits on a clip's timeline: where each shot, freeze frame or gap starts, and the clip's end.
public enum TimelineEditNavigation {
    /// The nearest edit before or after `time`, or nil when there is none. An edit within half a frame of `time`
    /// counts as the one you are at.
    public static func target(from time: Double, forward: Bool, segments: [TimelineSegment],
                              frameRate: Double) -> Double? {
        guard time.isFinite, let last = segments.last else { return nil }
        let tolerance = 0.5 / (frameRate.isFinite && frameRate > 0 ? frameRate : 30)
        let edits = segments.map(\.start) + [last.end]
        return forward ? edits.first { $0 > time + tolerance } : edits.last { $0 < time - tolerance }
    }

    /// The nearest cut to `time` among `cuts`, given as (incoming section, edited time). The earlier one wins a tie.
    public static func nearestCut(to time: Double, in cuts: [(sectionID: UUID, time: Double)]) -> UUID? {
        cuts.min { abs($0.time - time) < abs($1.time - time) }?.sectionID
    }
}

public extension TimelineSegment {
    /// Where the playhead shows this shot's last frame. Its end is already the next shot's first frame.
    func lastFrameTime(frameRate: Double) -> Double {
        max(start, end - 0.5 / (frameRate.isFinite && frameRate > 0 ? frameRate : 30))
    }
}

public extension TimelineEdits {
    /// Which side of a shot a trim takes away.
    enum TrimSide: String, Sendable { case start, end }

    /// Finishes a trim to the playhead. `cutID` is the section that starts at a cut just made there: drops the part
    /// of the shot before it, or that part itself, and returns the kept part's identifier. The dropped part closes
    /// up or leaves a gap as `rippleDelete` says. When it closes up, a transition into the shot, or its early or late
    /// sound, moves to the part that is kept. Returns nil, changing nothing, when `cutID` isn't such a cut.
    mutating func dropShotPart(_ side: TrimSide, atCut cutID: UUID, sourceDuration: Double) -> UUID? {
        let shots = segments(sourceDuration: sourceDuration)
        guard let index = shots.firstIndex(where: { $0.id == cutID }), index > 0,
              shots[index].kind == .clip, shots[index - 1].kind == .clip else { return nil }
        let earlier = shots[index - 1].id
        let entry = side == .start ? transitions.first { $0.incomingSectionID == earlier } : nil
        var trimmed = self
        guard trimmed.delete(segmentID: side == .start ? earlier : cutID, sourceDuration: sourceDuration) else { return nil }
        if var entry {
            entry.incomingSectionID = cutID
            // Refused when a gap was left, because there is no cut to play it on.
            trimmed.setTransition(entry)
        }
        self = trimmed
        return side == .start ? cutID : earlier
    }
}
