import CoreMedia
import CryptoKit
import Foundation
import LuttyCore
import LuttyFoundation

/// What a source's contents were when it was chosen. It goes by the bytes, so moving or copying a film keeps it, and
/// another edition of the film never passes for the one that was chosen.
public struct CollectionRevision: Codable, Equatable, Hashable, Sendable {
    public let bytes: Int64
    public let digest: String

    /// Reads the start, middle and end of the file, so a feature film takes no longer than a photo.
    public static func of(_ file: URL) throws -> CollectionRevision {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let part: UInt64 = 1 << 20
        var hash = SHA256()
        withUnsafeBytes(of: size.littleEndian) { hash.update(bufferPointer: $0) }
        let starts = size <= part * 3 ? [0] : [0, (size - part) / 2, size - part]
        for start in starts {
            try handle.seek(toOffset: start)
            if let data = try handle.read(upToCount: Int(size <= part * 3 ? size : part)) { hash.update(data: data) }
        }
        return CollectionRevision(bytes: Int64(size), digest: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

/// A photo or film a collection uses, listed once however often it appears.
public struct CollectionSource: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case photo, film }

    public let id: UUID
    public var path: String
    public let kind: Kind
    public var revision: CollectionRevision
    /// This film's or photo's own look. It never affects another source.
    public var look: FrameLook?
    /// Title and subtitles, drawn only on labelled copies.
    public var credit: FrameCredit?

    public init(id: UUID = UUID(), path: String, kind: Kind, revision: CollectionRevision,
                look: FrameLook? = nil, credit: FrameCredit? = nil) {
        self.id = id
        self.path = path
        self.kind = kind
        self.revision = revision
        self.look = look
        self.credit = credit
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
}

/// One frame of a film by its exact presentation time in the original file.
public struct CollectionFrame: Codable, Equatable, Hashable, Sendable {
    public var value: Int64
    public var timescale: Int32
    /// Where it was in the edited video when it was chosen there. An edit can show the same frame twice.
    public var editedTime: Double?
    public var cueIDs: [Int]
    /// The subtitle track or file the cue IDs belong to.
    public var track: String?

    public init(value: Int64, timescale: Int32, editedTime: Double? = nil, cueIDs: [Int] = [], track: String? = nil) {
        self.value = value
        self.timescale = timescale
        self.editedTime = editedTime
        self.cueIDs = cueIDs
        self.track = track
    }

    public var time: CMTime { CMTime(value: value, timescale: timescale) }
    public var seconds: Double { time.seconds }
}

/// Normalised focal point for Fill crops in a PDF proof, from 0 to 1 on each axis.
/// `(0, 0)` is top-left, `(0.5, 0.5)` is centre, `(1, 1)` is bottom-right.
public struct CollectionFocalPoint: Codable, Equatable, Hashable, Sendable {
    public static let centre = CollectionFocalPoint(x: 0.5, y: 0.5)
    public static let range: ClosedRange<Double> = 0...1

    public var x: Double {
        didSet { x = Self.clamp(x) }
    }
    public var y: Double {
        didSet { y = Self.clamp(y) }
    }

    public init(x: Double, y: Double) {
        self.x = Self.clamp(x)
        self.y = Self.clamp(y)
    }

    public var isCentre: Bool {
        abs(x - 0.5) < 1e-6 && abs(y - 0.5) < 1e-6
    }

    /// Returns `nil` when at the centre so default values omit redundant saved state.
    public var normalized: CollectionFocalPoint? {
        isCentre ? nil : self
    }

    public static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawX = try container.decode(Double.self, forKey: .x)
        let rawY = try container.decode(Double.self, forKey: .y)
        self.init(x: rawX, y: rawY)
    }
}

/// One appearance of a picture in a collection. The same frame can appear more than once.
public struct CollectionPlacement: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var sourceID: UUID
    /// Nil for a photo.
    public var frame: CollectionFrame?
    /// Shows the project's edits. Otherwise the original.
    public var showsEdits: Bool
    /// Replaces the source's look here only. Nil follows the source; "original" is no look.
    public var look: FrameLook?
    /// Replaces the collection's look here only.
    public var collectionLook: FrameLook?
    /// Keeps its place while others move.
    public var isPinned: Bool
    public var rating: Int
    /// Private. Never written to an export.
    public var note: String
    /// Focal point for Fill crops in the PDF proof. Nil means centre.
    public var focalPoint: CollectionFocalPoint?

    public init(id: UUID = UUID(), sourceID: UUID, frame: CollectionFrame? = nil, showsEdits: Bool = false,
                look: FrameLook? = nil, collectionLook: FrameLook? = nil, isPinned: Bool = false,
                rating: Int = 0, note: String = "", focalPoint: CollectionFocalPoint? = nil) {
        self.id = id
        self.sourceID = sourceID
        self.frame = frame
        self.showsEdits = showsEdits
        self.look = look
        self.collectionLook = collectionLook
        self.isPinned = isPinned
        self.rating = rating
        self.note = note
        self.focalPoint = focalPoint?.normalized
    }

    /// The same picture, whatever its looks, rating or note.
    func shows(sameAs other: CollectionPlacement) -> Bool {
        guard sourceID == other.sourceID, showsEdits == other.showsEdits else { return false }
        guard let frame, let match = other.frame else { return frame == nil && other.frame == nil }
        guard frame.time == match.time else { return false }
        // An edit can show one frame twice, and each showing is its own picture.
        guard showsEdits, let shown = frame.editedTime, let otherShown = match.editedTime else { return true }
        return abs(shown - otherShown) < 0.001
    }
}

/// A named, ordered choice of photos and film frames. It has its own sources and looks, so a change here never reaches
/// a film, a photo's edits or another collection.
public struct MediaCollection: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    /// Goes over every picture, after its source's own look.
    public var look: FrameLook?
    /// Saved PDF proof page setup and credit typography. Nil uses the defaults.
    public var pageStyle: CollectionPageStyle?
    public internal(set) var sources: [CollectionSource]
    public internal(set) var placements: [CollectionPlacement]

    public init(id: UUID = UUID(), name: String, look: FrameLook? = nil,
                pageStyle: CollectionPageStyle? = nil,
                sources: [CollectionSource] = [], placements: [CollectionPlacement] = []) {
        self.id = id
        self.name = name
        self.look = look
        self.pageStyle = pageStyle
        self.sources = sources
        self.placements = placements
    }

    public func source(of placement: CollectionPlacement) -> CollectionSource? {
        sources.first { $0.id == placement.sourceID }
    }

    /// The looks a placement is drawn with, in order: its source's, then the collection's.
    public func looks(for placement: CollectionPlacement) -> (source: FrameLook?, collection: FrameLook?) {
        (placement.look ?? source(of: placement)?.look, placement.collectionLook ?? look)
    }

    /// Page setup and credit typography for saving as a reusable page style.
    /// Picks up credit fonts and scale from the collection's films when any have credits.
    public func effectivePageStyle() -> CollectionPageStyle {
        var style = pageStyle ?? CollectionPageStyle()
        let credits = sources.compactMap(\.credit)
        guard let first = credits.first else { return style }
        if let titled = credits.first(where: { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            style.creditTypography.creditFont = titled.creditFont
        } else if let font = first.creditFont {
            style.creditTypography.creditFont = font
        }
        if let subtitled = credits.first(where: \.hasSubtitles) {
            style.creditTypography.subtitleFont = subtitled.subtitleFont
        } else if let font = first.subtitleFont {
            style.creditTypography.subtitleFont = font
        }
        style.creditTypography.scale = first.scale
        return style
    }

    /// Applies a page style's layout and copies its credit typography onto every film credit in this collection,
    /// leaving film titles, subtitle files, tracks and offsets untouched.
    public mutating func applyPageStyle(
        _ style: CollectionPageStyle,
        creditFontOverride: String? = nil,
        subtitleFontOverride: String? = nil
    ) throws {
        var resolved = try style.validated()
        if let creditFontOverride {
            resolved.creditTypography.creditFont = creditFontOverride == FrameCredit.defaultFont ? nil : creditFontOverride
        }
        if let subtitleFontOverride {
            resolved.creditTypography.subtitleFont = subtitleFontOverride == FrameCredit.defaultFont ? nil : subtitleFontOverride
        }
        resolved = try resolved.validated()
        pageStyle = resolved == CollectionPageStyle() ? nil : resolved
        for index in sources.indices where sources[index].kind == .film && sources[index].credit != nil {
            sources[index].credit?.creditFont = resolved.creditTypography.creditFont
            sources[index].credit?.subtitleFont = resolved.creditTypography.subtitleFont
            sources[index].credit?.scale = resolved.creditTypography.scale
        }
    }

    /// `placements` keeps its order. Pinned placements stay at their number, or as near as the count allows.
    private static func arrange(_ loose: [CollectionPlacement],
                                around pinned: [(index: Int, placement: CollectionPlacement)]) -> [CollectionPlacement] {
        var result: [CollectionPlacement] = []
        result.reserveCapacity(loose.count + pinned.count)
        var pins = pinned.sorted { $0.index < $1.index }[...]
        for placement in loose {
            while let pin = pins.first, pin.index <= result.count { result.append(pin.placement); pins.removeFirst() }
            result.append(placement)
        }
        return result + pins.map(\.placement)
    }

    private var pinned: [(index: Int, placement: CollectionPlacement)] {
        placements.enumerated().filter { $0.element.isPinned }.map { ($0.offset, $0.element) }
    }

    /// Adds pictures at `index`, or at the end, and returns the new placements' IDs. A source already here is used
    /// again and keeps its look; a picture that came with a different one keeps that for itself. Pictures already here
    /// are left out unless `repeats` is set.
    @discardableResult
    public mutating func add(_ additions: [CollectionAddition], at index: Int? = nil,
                             repeats: Bool = false) throws -> [UUID] {
        var updated = self
        let added = try updated.insert(additions, at: index, repeats: repeats)
        // Nothing changes when every picture was already here, or when one of them can't be added.
        if !added.isEmpty { self = updated }
        return added
    }

    private mutating func insert(_ additions: [CollectionAddition], at index: Int?, repeats: Bool) throws -> [UUID] {
        // The first pictures to arrive with one shared look give it to the whole collection.
        if placements.isEmpty, look == nil, let shared = additions.first?.placement.collectionLook,
           additions.allSatisfy({ $0.placement.collectionLook == shared }) {
            look = shared
        }
        var added: [CollectionPlacement] = []
        for addition in additions {
            var placement = addition.placement
            if placement.collectionLook == look { placement.collectionLook = nil }
            if let index = sources.firstIndex(where: { $0.path == addition.source.path }) {
                guard sources[index].revision == addition.source.revision else {
                    throw LuttyError.message("\(sources[index].name) changed since it was added to \(name).")
                }
                placement.sourceID = sources[index].id
                if sources[index].credit == nil { sources[index].credit = addition.source.credit }
                if let look = addition.source.look, look != sources[index].look { placement.look = look }
            } else {
                placement.sourceID = addition.source.id
                sources.append(addition.source)
            }
            if !repeats, (placements + added).contains(where: { $0.shows(sameAs: placement) }) { continue }
            added.append(placement)
        }
        let used = Set((placements + added).map(\.sourceID))
        sources.removeAll { !used.contains($0.id) }
        let pins = pinned
        var loose = placements.filter { !$0.isPinned }
        let at = min(max(0, index ?? placements.count), placements.count)
        loose.insert(contentsOf: added, at: placements[..<at].filter { !$0.isPinned }.count)
        placements = Self.arrange(loose, around: pins)
        return added.map(\.id)
    }

    /// Moves pictures, in their current order, so that the first of them has position `index`.
    public mutating func move(_ ids: Set<UUID>, to index: Int) throws {
        try require(ids)
        guard !placements.contains(where: { ids.contains($0.id) && $0.isPinned }) else {
            throw LuttyError.message("A pinned picture keeps its place. Unpin it to move it.")
        }
        let moving = placements.filter { ids.contains($0.id) }
        var rest = placements.filter { !$0.isPinned && !ids.contains($0.id) }
        // Pins hold their slots, so count only the free ones before the target.
        let target = min(max(0, index), placements.count)
        let free = target - placements[..<target].filter(\.isPinned).count
        rest.insert(contentsOf: moving, at: min(free, rest.count))
        placements = Self.arrange(rest, around: pinned)
    }

    /// Takes pictures out. The files, and the same pictures elsewhere, stay.
    public mutating func remove(_ ids: Set<UUID>) throws {
        try require(ids)
        let pins = pinned.filter { !ids.contains($0.placement.id) }
        placements = Self.arrange(placements.filter { !$0.isPinned && !ids.contains($0.id) }, around: pins)
        let used = Set(placements.map(\.sourceID))
        sources.removeAll { !used.contains($0.id) }
    }

    public mutating func update(_ ids: Set<UUID>, _ change: (inout CollectionPlacement) throws -> Void) throws {
        try require(ids)
        for index in placements.indices where ids.contains(placements[index].id) { try change(&placements[index]) }
    }

    public mutating func updateSource(_ id: UUID, _ change: (inout CollectionSource) throws -> Void) throws {
        guard let index = sources.firstIndex(where: { $0.id == id }) else {
            throw LuttyError.message("That file is not in \(name).")
        }
        try change(&sources[index])
    }

    private func require(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty, ids.isSubset(of: placements.map(\.id)) else {
            throw LuttyError.message("That picture is not in \(name).")
        }
    }
}

/// A picture on its way into a collection, with the source it comes from.
public struct CollectionAddition: Equatable, Sendable {
    public var source: CollectionSource
    public var placement: CollectionPlacement

    public init(source: CollectionSource, placement: CollectionPlacement) {
        self.source = source
        self.placement = placement
    }
}
