import Foundation

/// Unify packages many photos and videos into one finished video.
/// Analyze sources, plan the reel (pure and deterministic), then render the plan.
public enum Unify {}

/// The complete storyboard of a Unify reel. The renderer needs only this, the sources and the options.
public struct UnifyPlan: Codable, Equatable, Sendable {
    /// Camera movement over a photo, evaluated deterministically per frame.
    public struct Motion: Codable, Equatable, Sendable {
        public var kind: UnifyMotion
        public var startZoom: Double
        public var endZoom: Double
        /// Pan offsets as fractions (−1...1) of the slack the zoom leaves on each axis.
        public var startX: Double
        public var startY: Double
        public var endX: Double
        public var endY: Double

        /// Zoom (≥ 1) and pan at `seconds` into a segment of `duration` seconds.
        public func state(at seconds: Double, duration: Double) -> (zoom: Double, x: Double, y: Double) {
            let progress: Double
            if kind == .punch {
                let kick = min(0.45, max(0.05, duration * 0.5))
                let q = min(1, max(0, seconds / kick))
                progress = 1 - pow(1 - q, 3)
            } else {
                let q = duration > 0 ? min(1, max(0, seconds / duration)) : 1
                progress = q * q * (3 - 2 * q)
            }
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * progress }
            return (max(1, mix(startZoom, endZoom)), mix(startX, endX), mix(startY, endY))
        }
    }

    /// A Before / After reveal within one segment.
    public struct Comparison: Codable, Equatable, Sendable {
        /// Seconds from the segment start during which only "before" shows.
        public var beforeEnd: Double
        /// Seconds from the segment start at which the wipe has fully revealed "after".
        public var wipeEnd: Double

        /// Eased wipe position: 0 shows only "before", 1 only "after".
        public func wipe(at seconds: Double) -> Double {
            guard wipeEnd > beforeEnd else { return seconds >= wipeEnd ? 1 : 0 }
            let q = min(1, max(0, (seconds - beforeEnd) / (wipeEnd - beforeEnd)))
            return q * q * (3 - 2 * q)
        }
    }

    /// How a segment's finished picture is graded from its base grade.
    public enum Grading: String, Codable, Sendable {
        /// The base grade exactly as given.
        case edits
        /// The base grade with the segment's look in place of its own and the look's picture deltas added.
        case vibe
        /// Like `vibe`, with Auto turned on: the Before / After fallback for unedited items.
        case enhance
    }

    public struct Segment: Codable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case title
            case photo
            case clip
            case end
        }

        public var index: Int
        public var id: Int { index }
        public var kind: Kind
        /// Index into the analyzed items; nil for cards.
        public var item: Int?
        public var source: String?
        public var start: Double
        public var duration: Double
        public var end: Double { start + duration }
        /// How this segment arrives from the previous one (the first segment fades in from black).
        public var transition: UnifyTransition
        public var transitionSeconds: Double
        /// Fade from black at the segment start and to black at its end.
        public var fadeIn: Double
        public var fadeOut: Double
        /// Clip window on the clip's edited timeline.
        public var sourceStart: Double?
        public var sourceDuration: Double?
        public var motion: Motion?
        public var grading: Grading?
        public var look: UnifyLook?
        public var lookTitle: String
        public var brightness: UnifyBrightness?
        public var caption: String?
        public var card: UnifyCard?
        /// The item whose blurred frame backs a picture card.
        public var backdropItem: Int?
        public var playsAudio: Bool
        /// The vibe's audio treatment, combined with the base grade's audio edits when rendering.
        public var audio: AudioEdits?
        public var comparison: Comparison?
        /// Whole beats this segment's slot spans when Beat Sync is applied.
        public var beats: Int?

        /// Overlap with the previous segment.
        public var overlapIn: Double { index > 0 && transition.overlaps ? transitionSeconds : 0 }
    }

    public var style: UnifyStyle
    public var width: Int
    public var height: Int
    public var fps: Int
    public var duration: Double
    public var frameCount: Int
    public var segments: [Segment]
    public var warnings: [String]
    public var hasAudio: Bool
    public var letterbox: Bool
    /// Soundtrack tempo when known.
    public var tempo: Double?
    /// Cuts were snapped to soundtrack beats.
    public var beatSynced: Bool

    /// Segments visible at `seconds`, in timeline order (at most two).
    public func activeSegments(at seconds: Double) -> [Segment] {
        let time = max(0, seconds)
        let active = segments.filter { $0.start <= time + 1e-9 && time < $0.end - 1e-9 }.suffix(2)
        if active.isEmpty, let last = segments.last(where: { $0.start <= time }) { return [last] }
        return Array(active)
    }
}
