import Foundation
import LuttyFoundation

/// Output frame shape for clips in a sequence.
public enum ClipShape: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case original = "original"
    case vertical = "9x16"
    case square = "1x1"
    case portrait = "4x5"

    public var id: Self { self }

    public var title: String {
        switch self {
        case .original: "Original"
        case .vertical: "9:16"
        case .square: "1:1"
        case .portrait: "4:5"
        }
    }

    public var aspectString: String? {
        switch self {
        case .original: nil
        case .vertical: "9:16"
        case .square: "1:1"
        case .portrait: "4:5"
        }
    }

    public var ratio: Double? {
        switch self {
        case .original: nil
        case .vertical: 9.0 / 16.0
        case .square: 1.0
        case .portrait: 4.0 / 5.0
        }
    }

    public var frameCrop: FrameCrop {
        switch self {
        case .original: .original
        case .vertical: .vertical
        case .square: .square
        case .portrait: .portrait
        }
    }

    /// Deduplicates while preserving order, falling back to `[.original]` when empty.
    public static func normalized(_ shapes: [ClipShape]) -> [ClipShape] {
        var seen: Set<ClipShape> = []
        var result: [ClipShape] = []
        result.reserveCapacity(shapes.count)
        for shape in shapes where seen.insert(shape).inserted {
            result.append(shape)
        }
        return result.isEmpty ? [.original] : result
    }
}

/// One clip in a film's sequence, addressed in seconds of the original file.
public struct SequenceClip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var start: Double
    public var end: Double
    /// May be empty; shown and named as "Clip N".
    public var title: String
    /// The title Suggest Titles last gave this clip. Once a title is typed, it no longer matches.
    public var suggestedTitle: String?
    public var isIncluded: Bool

    /// True when Suggest Titles may name this clip: it has no title, or still has the one it was given.
    public var hasAutomaticTitle: Bool {
        !hasTitle || title == suggestedTitle
    }

    /// False when the clip is shown and named as "Clip N".
    public var hasTitle: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(id: UUID = UUID(), start: Double, end: Double, title: String = "", isIncluded: Bool = true) {
        self.id = id
        self.start = start
        self.end = end
        self.title = title
        self.isIncluded = isIncluded
    }
}

public enum ClipSplit: String, Codable, CaseIterable, Sendable {
    case moments, silence, manual
}

public struct ClipRules: Codable, Equatable, Sendable {
    public enum ShortClips: String, Codable, CaseIterable, Sendable {
        case merge, drop
    }

    /// Seconds kept around what was found.
    public var leadIn = 0.4
    public var leadOut = 0.4
    public var minimumLength = 2.0
    public var shortClips = ShortClips.merge

    public init() {}
}

/// Ordered clips carved from one film, stored without editing the film itself.
public struct ClipSequence: Codable, Equatable, Sendable {
    public static let defaultNamePattern = "{index:02} - {title}"

    /// The film, standardised with `CanonicalPath`.
    public var path: String
    public var split: ClipSplit
    public var rules: ClipRules
    public var namePattern: String
    /// Non-empty ordered set of shapes exported for each clip.
    public var shapes: [ClipShape] {
        didSet {
            let normalized = ClipShape.normalized(shapes)
            if shapes != normalized {
                shapes = normalized
            }
        }
    }
    /// When true, writes an `.srt` file beside each exported clip from the film's subtitles.
    public var captions: Bool
    /// Preferred embedded subtitle stream index when there is no subtitle file beside the film.
    public var captionTrack: Int?
    /// When true, each exported clip with a title opens with it on a card over its own picture.
    public var titleCard: Bool
    /// How the title card looks: one of `ClipTitleCard.styles`.
    public var titleStyle: TextPreset
    public private(set) var clips: [SequenceClip]

    private enum CodingKeys: String, CodingKey {
        case path, split, rules, namePattern, shapes, captions, captionTrack, titleCard, titleStyle, clips
    }

    public init(
        path: String,
        split: ClipSplit = .manual,
        rules: ClipRules = .init(),
        namePattern: String = ClipSequence.defaultNamePattern,
        shapes: [ClipShape] = [.original],
        captions: Bool = false,
        captionTrack: Int? = nil,
        titleCard: Bool = false,
        titleStyle: TextPreset = ClipTitleCard.defaultStyle,
        clips: [SequenceClip] = []
    ) {
        self.path = CanonicalPath.standardized(path)
        self.split = split
        self.rules = rules
        self.namePattern = namePattern
        self.shapes = ClipShape.normalized(shapes)
        self.captions = captions
        self.captionTrack = captionTrack
        self.titleCard = titleCard
        self.titleStyle = titleStyle
        self.clips = clips
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        split = try container.decodeIfPresent(ClipSplit.self, forKey: .split) ?? .manual
        rules = try container.decodeIfPresent(ClipRules.self, forKey: .rules) ?? ClipRules()
        namePattern = try container.decodeIfPresent(String.self, forKey: .namePattern) ?? Self.defaultNamePattern
        let decodedShapes = try container.decodeIfPresent([ClipShape].self, forKey: .shapes) ?? [.original]
        shapes = ClipShape.normalized(decodedShapes)
        captions = try container.decodeIfPresent(Bool.self, forKey: .captions) ?? false
        captionTrack = try container.decodeIfPresent(Int.self, forKey: .captionTrack)
        titleCard = try container.decodeIfPresent(Bool.self, forKey: .titleCard) ?? false
        titleStyle = try container.decodeIfPresent(String.self, forKey: .titleStyle)
            .flatMap(ClipTitleCard.style(id:)) ?? ClipTitleCard.defaultStyle
        clips = try container.decodeIfPresent([SequenceClip].self, forKey: .clips) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(split, forKey: .split)
        try container.encode(rules, forKey: .rules)
        try container.encode(namePattern, forKey: .namePattern)
        try container.encode(ClipShape.normalized(shapes), forKey: .shapes)
        try container.encode(captions, forKey: .captions)
        try container.encodeIfPresent(captionTrack, forKey: .captionTrack)
        try container.encode(titleCard, forKey: .titleCard)
        try container.encode(titleStyle.rawValue, forKey: .titleStyle)
        try container.encode(clips, forKey: .clips)
    }

    public func displayTitle(_ clip: SequenceClip, number: Int) -> String {
        let trimmed = clip.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return "Clip \(max(1, number))"
    }

    public func displayTitle(_ clip: SequenceClip) -> String {
        let trimmed = clip.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let number = clips.firstIndex(where: { $0.id == clip.id }).map { $0 + 1 } ?? 1
        return displayTitle(clip, number: number)
    }

    public mutating func add(_ clip: SequenceClip, duration: Double) throws {
        guard !clips.contains(where: { $0.id == clip.id }) else {
            throw LuttyError.message("That clip is already in the sequence.")
        }
        var validated = clip
        try Self.validate(&validated, duration: duration)
        clips.append(validated)
    }

    public mutating func update(_ id: UUID, duration: Double, _ change: (inout SequenceClip) -> Void) throws {
        guard let index = clips.firstIndex(where: { $0.id == id }) else {
            throw LuttyError.message("That clip is no longer in the sequence.")
        }
        var updated = clips[index]
        change(&updated)
        try Self.validate(&updated, duration: duration)
        clips[index] = updated
    }

    /// Names the clips in `titles`, leaving alone any clip whose title was typed.
    public mutating func applySuggestedTitles(_ titles: [UUID: String]) {
        for index in clips.indices where clips[index].hasAutomaticTitle {
            guard let title = titles[clips[index].id], !title.isEmpty else { continue }
            clips[index].title = title
            clips[index].suggestedTitle = title
        }
    }

    /// Moves clips, in their current order, to `index` among the remaining clips, like `MediaCollection.move`.
    public mutating func move(_ ids: Set<UUID>, to index: Int) throws {
        try require(ids)
        let moving = clips.filter { ids.contains($0.id) }
        var rest = clips.filter { !ids.contains($0.id) }
        let target = min(max(0, index), rest.count)
        rest.insert(contentsOf: moving, at: target)
        clips = rest
    }

    public mutating func remove(_ ids: Set<UUID>) throws {
        try require(ids)
        clips.removeAll { ids.contains($0.id) }
    }

    public mutating func split(_ id: UUID, at seconds: Double) throws {
        guard let index = clips.firstIndex(where: { $0.id == id }) else {
            throw LuttyError.message("That clip is no longer in the sequence.")
        }
        let clip = clips[index]
        guard seconds.isFinite, seconds > clip.start + 1e-6, seconds < clip.end - 1e-6 else {
            throw LuttyError.message("Choose a split point inside the clip.")
        }
        var first = clip
        first.end = seconds
        let second = SequenceClip(start: seconds, end: clip.end, title: "", isIncluded: clip.isIncluded)
        clips[index] = first
        clips.insert(second, at: index + 1)
    }

    /// Combines this clip with the one after it. Refused when the two are not consecutive in the film.
    public mutating func mergeWithNext(_ id: UUID) throws {
        guard let index = clips.firstIndex(where: { $0.id == id }) else {
            throw LuttyError.message("That clip is no longer in the sequence.")
        }
        guard index + 1 < clips.count else {
            throw LuttyError.message("There is no next clip to merge with.")
        }
        let first = clips[index]
        let second = clips[index + 1]
        guard first.start <= second.start, first.end <= second.end else {
            throw LuttyError.message("Only clips that follow one another in the film can be merged.")
        }
        // Check that no other clip lies between these two in film order.
        let ordered = clips.enumerated().sorted { lhs, rhs in
            if lhs.element.start != rhs.element.start { return lhs.element.start < rhs.element.start }
            if lhs.element.end != rhs.element.end { return lhs.element.end < rhs.element.end }
            return lhs.offset < rhs.offset
        }
        guard let firstOrder = ordered.firstIndex(where: { $0.element.id == first.id }),
              firstOrder + 1 < ordered.count,
              ordered[firstOrder + 1].element.id == second.id else {
            throw LuttyError.message("Only clips that follow one another in the film can be merged.")
        }
        var merged = first
        merged.start = first.start
        merged.end = second.end
        // A typed title is kept before a suggested one.
        if !first.hasTitle || (first.hasAutomaticTitle && !second.hasAutomaticTitle) {
            merged.title = second.title
            merged.suggestedTitle = second.suggestedTitle
        }
        merged.isIncluded = first.isIncluded || second.isIncluded
        clips[index] = merged
        clips.remove(at: index + 1)
    }

    private func require(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty, ids.isSubset(of: Set(clips.map(\.id))) else {
            throw LuttyError.message("That clip is no longer in the sequence.")
        }
    }

    private static func validate(_ clip: inout SequenceClip, duration: Double) throws {
        guard duration.isFinite, duration > 0 else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        guard clip.start.isFinite, clip.end.isFinite else {
            throw LuttyError.message("Clip times must be valid numbers.")
        }
        if clip.end > duration, clip.end <= duration + 1e-6 {
            clip.end = duration
        }
        guard clip.start >= 0, clip.end <= duration, clip.end > clip.start else {
            throw LuttyError.message("A clip’s start and end must lie within the film, with the end after the start.")
        }
    }
}
