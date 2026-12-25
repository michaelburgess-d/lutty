import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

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
        /// Tells shots of one file apart when they change places; nil for cards.
        public var shotID: String?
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
        /// Detected speech-active ranges in segment-local seconds, or nil when speech was not measured.
        public var speechRanges: [SpeechActivityRange]?
        /// Short plain-English reason shown in shot details when Edit for Me chose this shot.
        public var reason: String?
        /// Whether this shot is pinned (Kept) across future Edit for Me runs.
        public var kept: Bool

        /// Overlap with the previous segment.
        public var overlapIn: Double { index > 0 && transition.overlaps ? transitionSeconds : 0 }

        public init(
            index: Int,
            kind: Kind,
            item: Int? = nil,
            source: String? = nil,
            shotID: String? = nil,
            start: Double,
            duration: Double,
            transition: UnifyTransition,
            transitionSeconds: Double,
            fadeIn: Double,
            fadeOut: Double,
            sourceStart: Double? = nil,
            sourceDuration: Double? = nil,
            motion: Motion? = nil,
            grading: Grading? = nil,
            look: UnifyLook? = nil,
            lookTitle: String,
            brightness: UnifyBrightness? = nil,
            caption: String? = nil,
            card: UnifyCard? = nil,
            backdropItem: Int? = nil,
            playsAudio: Bool,
            audio: AudioEdits? = nil,
            comparison: Comparison? = nil,
            beats: Int? = nil,
            speechRanges: [SpeechActivityRange]? = nil,
            reason: String? = nil,
            kept: Bool = false
        ) {
            self.index = index
            self.kind = kind
            self.item = item
            self.source = source
            self.shotID = shotID
            self.start = start
            self.duration = duration
            self.transition = transition
            self.transitionSeconds = transitionSeconds
            self.fadeIn = fadeIn
            self.fadeOut = fadeOut
            self.sourceStart = sourceStart
            self.sourceDuration = sourceDuration
            self.motion = motion
            self.grading = grading
            self.look = look
            self.lookTitle = lookTitle
            self.brightness = brightness
            self.caption = caption
            self.card = card
            self.backdropItem = backdropItem
            self.playsAudio = playsAudio
            self.audio = audio
            self.comparison = comparison
            self.beats = beats
            self.speechRanges = speechRanges
            self.reason = reason
            self.kept = kept
        }

        private enum CodingKeys: String, CodingKey {
            case index, kind, item, source, shotID, start, duration, transition, transitionSeconds
            case fadeIn, fadeOut, sourceStart, sourceDuration, motion, grading, look, lookTitle
            case brightness, caption, card, backdropItem, playsAudio, audio, comparison, beats
            case speechRanges, reason, kept
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                index: try values.decode(Int.self, forKey: .index),
                kind: try values.decode(Kind.self, forKey: .kind),
                item: try values.decodeIfPresent(Int.self, forKey: .item),
                source: try values.decodeIfPresent(String.self, forKey: .source),
                shotID: try values.decodeIfPresent(String.self, forKey: .shotID),
                start: try values.decode(Double.self, forKey: .start),
                duration: try values.decode(Double.self, forKey: .duration),
                transition: try values.decode(UnifyTransition.self, forKey: .transition),
                transitionSeconds: try values.decode(Double.self, forKey: .transitionSeconds),
                fadeIn: try values.decode(Double.self, forKey: .fadeIn),
                fadeOut: try values.decode(Double.self, forKey: .fadeOut),
                sourceStart: try values.decodeIfPresent(Double.self, forKey: .sourceStart),
                sourceDuration: try values.decodeIfPresent(Double.self, forKey: .sourceDuration),
                motion: try values.decodeIfPresent(Motion.self, forKey: .motion),
                grading: try values.decodeIfPresent(Grading.self, forKey: .grading),
                look: try values.decodeIfPresent(UnifyLook.self, forKey: .look),
                lookTitle: try values.decode(String.self, forKey: .lookTitle),
                brightness: try values.decodeIfPresent(UnifyBrightness.self, forKey: .brightness),
                caption: try values.decodeIfPresent(String.self, forKey: .caption),
                card: try values.decodeIfPresent(UnifyCard.self, forKey: .card),
                backdropItem: try values.decodeIfPresent(Int.self, forKey: .backdropItem),
                playsAudio: try values.decode(Bool.self, forKey: .playsAudio),
                audio: try values.decodeIfPresent(AudioEdits.self, forKey: .audio),
                comparison: try values.decodeIfPresent(Comparison.self, forKey: .comparison),
                beats: try values.decodeIfPresent(Int.self, forKey: .beats),
                speechRanges: try values.decodeIfPresent([SpeechActivityRange].self, forKey: .speechRanges),
                reason: try values.decodeIfPresent(String.self, forKey: .reason),
                kept: try values.decodeIfPresent(Bool.self, forKey: .kept) ?? false
            )
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(index, forKey: .index)
            try container.encode(kind, forKey: .kind)
            try container.encodeIfPresent(item, forKey: .item)
            try container.encodeIfPresent(source, forKey: .source)
            try container.encodeIfPresent(shotID, forKey: .shotID)
            try container.encode(start, forKey: .start)
            try container.encode(duration, forKey: .duration)
            try container.encode(transition, forKey: .transition)
            try container.encode(transitionSeconds, forKey: .transitionSeconds)
            try container.encode(fadeIn, forKey: .fadeIn)
            try container.encode(fadeOut, forKey: .fadeOut)
            try container.encodeIfPresent(sourceStart, forKey: .sourceStart)
            try container.encodeIfPresent(sourceDuration, forKey: .sourceDuration)
            try container.encodeIfPresent(motion, forKey: .motion)
            try container.encodeIfPresent(grading, forKey: .grading)
            try container.encodeIfPresent(look, forKey: .look)
            try container.encode(lookTitle, forKey: .lookTitle)
            try container.encodeIfPresent(brightness, forKey: .brightness)
            try container.encodeIfPresent(caption, forKey: .caption)
            try container.encodeIfPresent(card, forKey: .card)
            try container.encodeIfPresent(backdropItem, forKey: .backdropItem)
            try container.encode(playsAudio, forKey: .playsAudio)
            try container.encodeIfPresent(audio, forKey: .audio)
            try container.encodeIfPresent(comparison, forKey: .comparison)
            try container.encodeIfPresent(beats, forKey: .beats)
            try container.encodeIfPresent(speechRanges, forKey: .speechRanges)
            try container.encodeIfPresent(reason, forKey: .reason)
            if kept {
                try container.encode(kept, forKey: .kept)
            }
        }
    }

    /// An isolated read error for one input file, reported alongside global warnings (UX-292).
    public struct ItemIssue: Codable, Equatable, Sendable {
        public let file: String
        public let readError: String

        public init(file: String, readError: String) {
            self.file = file
            self.readError = readError
        }
    }

    public var style: UnifyStyle
    public var width: Int
    public var height: Int
    public var fps: Int
    public var duration: Double
    public var frameCount: Int
    public var segments: [Segment] {
        didSet { hasOrderedBoundaries = Self.ordered(segments) }
    }

    // Derived once per edit or decode. Kept out of the encoded storyboard.
    private(set) var hasOrderedBoundaries: Bool
    public var warnings: [String]
    public var hasAudio: Bool
    public var letterbox: Bool
    /// Soundtrack tempo when known.
    public var tempo: Double?
    /// Cuts were snapped to soundtrack beats.
    public var beatSynced: Bool
    /// Isolated per-file read errors reported alongside global warnings (UX-292).
    public var itemIssues: [ItemIssue]

    private enum CodingKeys: String, CodingKey {
        case style, width, height, fps, duration, frameCount, segments, warnings, hasAudio, letterbox, tempo, beatSynced
        case itemIssues
    }

    init(style: UnifyStyle, width: Int, height: Int, fps: Int, duration: Double, frameCount: Int,
         segments: [Segment], warnings: [String], hasAudio: Bool, letterbox: Bool, tempo: Double?, beatSynced: Bool,
         itemIssues: [ItemIssue] = []) {
        self.style = style
        self.width = width
        self.height = height
        self.fps = fps
        self.duration = duration
        self.frameCount = frameCount
        self.segments = segments
        self.warnings = warnings
        self.hasAudio = hasAudio
        self.letterbox = letterbox
        self.tempo = tempo
        self.beatSynced = beatSynced
        self.itemIssues = itemIssues
        hasOrderedBoundaries = Self.ordered(segments)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(style: values.decode(UnifyStyle.self, forKey: .style),
                      width: values.decode(Int.self, forKey: .width),
                      height: values.decode(Int.self, forKey: .height),
                      fps: values.decode(Int.self, forKey: .fps),
                      duration: values.decode(Double.self, forKey: .duration),
                      frameCount: values.decode(Int.self, forKey: .frameCount),
                      segments: values.decode([Segment].self, forKey: .segments),
                      warnings: values.decode([String].self, forKey: .warnings),
                      hasAudio: values.decode(Bool.self, forKey: .hasAudio),
                      letterbox: values.decode(Bool.self, forKey: .letterbox),
                      tempo: values.decodeIfPresent(Double.self, forKey: .tempo),
                      beatSynced: values.decode(Bool.self, forKey: .beatSynced),
                      itemIssues: values.decodeIfPresent([ItemIssue].self, forKey: .itemIssues) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(style, forKey: .style)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(fps, forKey: .fps)
        try container.encode(duration, forKey: .duration)
        try container.encode(frameCount, forKey: .frameCount)
        try container.encode(segments, forKey: .segments)
        try container.encode(warnings, forKey: .warnings)
        try container.encode(hasAudio, forKey: .hasAudio)
        try container.encode(letterbox, forKey: .letterbox)
        try container.encodeIfPresent(tempo, forKey: .tempo)
        try container.encode(beatSynced, forKey: .beatSynced)
        if !itemIssues.isEmpty {
            try container.encode(itemIssues, forKey: .itemIssues)
        }
    }

    /// Reports when a strict majority of at least two items clashes with the active canvas orientation (UX-045).
    public static func orientationMismatch(items: [UnifyItem], canvas: UnifyCanvas)
        -> (mismatchedCount: Int, totalCount: Int, suggestedCanvas: UnifyCanvas)? {
        let total = items.count
        guard total >= 2 else { return nil }
        if canvas.isLandscape {
            let portraitCount = items.filter { $0.height > $0.width && $0.width > 0 }.count
            guard portraitCount >= 2, portraitCount * 2 > total else { return nil }
            return (mismatchedCount: portraitCount, totalCount: total, suggestedCanvas: .portrait1080)
        }
        if canvas.isPortrait {
            let landscapeCount = items.filter { $0.width > $0.height && $0.height > 0 }.count
            guard landscapeCount >= 2, landscapeCount * 2 > total else { return nil }
            return (mismatchedCount: landscapeCount, totalCount: total, suggestedCanvas: .landscape1080)
        }
        return nil
    }

    private static func ordered(_ segments: [Segment]) -> Bool {
        var start = -Double.infinity
        var end = -Double.infinity
        for segment in segments {
            guard segment.start.isFinite, segment.end.isFinite, segment.duration > 0,
                  start <= segment.start, end <= segment.end else { return false }
            start = segment.start
            end = segment.end
        }
        return true
    }

    /// Segments visible at `seconds`, in timeline order (at most two).
    public func activeSegments(at seconds: Double) -> [Segment] {
        let time = max(0, seconds)
        guard hasOrderedBoundaries else { return scanSegments(at: time) }
        return activeSegments(at: time, through: startBoundary(time + 1e-9))
    }

    // One start boundary lookup per monotonic render frame. A backward seek repositions it by binary search.
    func activeSegments(at seconds: Double, cursor: inout UnifyTimelineBoundary, previousTime: Double?) -> [Segment] {
        let time = max(0, seconds)
        guard hasOrderedBoundaries else { return scanSegments(at: time) }
        if let previousTime, time >= previousTime {
            cursor.advance(upTo: segments.count) { segments[$0].start <= time + 1e-9 }
        } else {
            cursor.index = startBoundary(time + 1e-9)
        }
        return activeSegments(at: time, through: cursor.index)
    }

    private func activeSegments(at time: Double, through boundary: Int) -> [Segment] {
        let candidates = segments[max(0, boundary - 2)..<boundary]
        UnifyTimelineWork.observe?(.pictureCandidates(candidates.count))
        let active = candidates.filter { time < $0.end - 1e-9 }
        if !active.isEmpty { return active }
        let fallback = boundary > 0 && segments[boundary - 1].start > time ? startBoundary(time) : boundary
        return fallback > 0 ? [segments[fallback - 1]] : []
    }

    private func startBoundary(_ time: Double) -> Int {
        var low = 0
        var high = segments.count
        var probes = 0
        while low < high {
            probes += 1
            let mid = low + (high - low) / 2
            if segments[mid].start <= time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        UnifyTimelineWork.observe?(.pictureBoundaryProbes(probes))
        return low
    }

    /// Retain the legacy behavior of old or externally edited plans without ordered boundaries.
    private func scanSegments(at time: Double) -> [Segment] {
        UnifyTimelineWork.observe?(.pictureCandidates(segments.count))
        let active = segments.filter { $0.start <= time + 1e-9 && time < $0.end - 1e-9 }.suffix(2)
        if active.isEmpty, let last = segments.last(where: { $0.start <= time }) { return [last] }
        return Array(active)
    }
}

/// First segment past a boundary that moves forward on the timeline. Each retired segment is visited once.
struct UnifyTimelineBoundary {
    var index = 0

    mutating func advance(upTo end: Int, while matches: (Int) -> Bool) {
        let start = index
        while index < end, matches(index) { index += 1 }
        if let observe = UnifyTimelineWork.observe {
            // Each successful predicate advances one position. A failed predicate stops before end.
            observe(.advance(index: index, probes: index - start + (index < end ? 1 : 0)))
        }
    }
}

/// Operation counts collected only when a qualification test observes this task.
enum UnifyTimelineWork {
    enum Event: Sendable {
        case validation
        case validatedSegment
        case pictureCandidates(Int)
        case pictureBoundaryProbes(Int)
        case advance(index: Int, probes: Int)
    }

    @TaskLocal static var observe: (@Sendable (Event) -> Void)?
}
