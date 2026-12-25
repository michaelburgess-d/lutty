import Foundation
import os

/// Electronic image stabilisation already applied by the camera or drone, read from the container's comment
/// metadata (such as `EIS:RS;FOV:Linear;` or `EIS:HS;FOV:Linear;`). Anything else, missing or damaged, counts
/// as not known (`nil`).
public enum CameraStabilisation: String, Codable, Equatable, Hashable, Sendable {
    /// DJI RockSteady (`EIS:RS`).
    case rockSteady = "rocksteady"
    /// DJI HorizonSteady (`EIS:HS`).
    case horizonSteady = "horizonsteady"

    /// Plain-English notice shown where stabilisation is offered for a clip already steadied by the drone.
    public static let alreadyStabilisedNotice =
        "Already stabilised by the drone. Doing it again crops the picture and can add wobble."

    public var title: String {
        switch self {
        case .rockSteady: "RockSteady"
        case .horizonSteady: "HorizonSteady"
        }
    }

    public var token: String {
        switch self {
        case .rockSteady: "EIS:RS"
        case .horizonSteady: "EIS:HS"
        }
    }

    /// Parses a container comment such as `"EIS:RS;FOV:Linear;"`. Unrecognised or unsteadied values (such as
    /// `"EIS:Off"` or empty text) return `nil`.
    public static func parse(comment: String) -> CameraStabilisation? {
        let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))
        for part in comment.split(separator: ";") {
            let token = part.trimmingCharacters(in: trimChars)
            switch token {
            case "EIS:RS": return .rockSteady
            case "EIS:HS": return .horizonSteady
            default: continue
            }
        }
        return nil
    }

    /// Reads in-camera stabilisation metadata off the caller's actor, bounded to 64 KB and cached once per file
    /// revision (`SourceFingerprint`). Uses a per-call reader queue so a slow card or mount never blocks a local
    /// clip. Returns `nil` for stills, Matroska files, missing/damaged files, or clips without `EIS:RS` / `EIS:HS`.
    public static func read(_ source: URL) async -> CameraStabilisation? {
        guard !Task.isCancelled, source.isFileURL,
              MediaFormats.isVideo(source), !MediaFormats.isMatroska(source) else { return nil }
        return await readOnQueue(source, on: MediaReaderQueue("camera.stabilisation"))
    }

    /// Synchronous lock-only lookup of what was already read for `source`, without touching disk.
    /// Returns `nil` when not yet inspected, `.some(nil)` when inspected and not known to be stabilised.
    public static func cached(for source: URL) -> CameraStabilisation?? {
        let key = source.standardizedFileURL
        return cache.withLock { $0.records[key].map(\.value) }
    }

    /// Seeds the in-memory cache from a disk `AnalysisCache` hit so subsequent calls skip file I/O.
    package static func seed(_ value: CameraStabilisation?, for source: URL, revision: SourceFingerprint) {
        let key = source.standardizedFileURL
        cache.withLock { state in
            if state.records[key]?.revision == revision { return }
            state.store(Entry(revision: revision, value: value), for: key)
        }
    }

    /// Clears the in-memory cache (for tests).
    public static func clearCache() {
        cache.withLock { state in
            state.records.removeAll()
            state.order.removeAll()
            state.head = 0
        }
    }

    // MARK: - Reader & Cache Internals

    private struct Entry: Sendable {
        let revision: SourceFingerprint
        let value: CameraStabilisation?
    }

    private struct CacheState: Sendable {
        static let limit = 2 * MediaFiles.limit
        var records: [URL: Entry] = [:]
        var order: [URL] = []
        var head = 0

        mutating func store(_ entry: Entry, for key: URL) {
            if records[key] == nil {
                order.append(key)
            }
            records[key] = entry
            while records.count > Self.limit, head < order.count {
                let oldest = order[head]
                head += 1
                if oldest != key {
                    records.removeValue(forKey: oldest)
                }
            }
            if head > 256, head * 2 >= order.count {
                order.removeFirst(head)
                head = 0
            }
        }
    }

    private static let cache = OSAllocatedUnfairLock(initialState: CacheState())
    private static let readLimit = 64 << 10

    private static func readOnQueue(_ source: URL, on queue: isolated MediaReaderQueue) -> CameraStabilisation? {
        guard !Task.isCancelled else { return nil }
        let key = source.standardizedFileURL
        guard let revision = SourceFingerprint(source) else {
            cache.withLock { _ = $0.records.removeValue(forKey: key) }
            return nil
        }
        if let hit = cache.withLock({ state -> CameraStabilisation?? in
            guard let entry = state.records[key], entry.revision == revision else { return nil }
            return .some(entry.value)
        }) {
            return hit
        }
        guard !Task.isCancelled else { return nil }
        let file = key.resolvingSymlinksInPath()
        let value = readFromFile(file)
        if !Task.isCancelled, SourceFingerprint(source) == revision {
            cache.withLock { $0.store(Entry(revision: revision, value: value), for: key) }
        }
        return value
    }

    private static func readFromFile(_ file: URL) -> CameraStabilisation? {
        do {
            guard let source = try SonyByteSource.open(file, limit: readLimit),
                  let movie = try SonyMP4(source),
                  let comment = try movie.comment() else {
                return nil
            }
            return parse(comment: comment)
        } catch {
            return nil
        }
    }
}
