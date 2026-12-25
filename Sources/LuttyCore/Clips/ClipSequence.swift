import Foundation
import LuttyFoundation

/// One clip in a film's sequence, addressed in seconds of the original file.
public struct SequenceClip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var start: Double
    public var end: Double
    /// May be empty; shown and named as "Clip N".
    public var title: String
    public var isIncluded: Bool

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
    public private(set) var clips: [SequenceClip]

    public init(path: String, split: ClipSplit = .manual, rules: ClipRules = .init(), clips: [SequenceClip] = []) {
        self.path = CanonicalPath.standardized(path)
        self.split = split
        self.rules = rules
        self.namePattern = Self.defaultNamePattern
        self.clips = clips
    }

    public func displayTitle(_ clip: SequenceClip) -> String {
        let trimmed = clip.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let number = clips.firstIndex(where: { $0.id == clip.id }).map { $0 + 1 } ?? 1
        return "Clip \(number)"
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
        let firstTitle = first.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var merged = first
        merged.start = first.start
        merged.end = second.end
        merged.title = firstTitle.isEmpty ? second.title : first.title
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
