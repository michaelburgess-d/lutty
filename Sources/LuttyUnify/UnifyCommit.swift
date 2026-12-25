import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// One committed state of a Unify reel: its ordered sources and its options. The Unify tab records these for undo
/// and redo, and the CLI replays one with
/// `lutty-cli unify run OUT.mp4 --files-from files.json --options-file options.json` after `write(to:)`.
/// Grades are not part of a commit: the app reads them from the library and the CLI from `--workspace`.
public struct UnifyCommit: Codable, Equatable, Sendable {
    public static let filesName = "files.json"
    public static let optionsName = "options.json"

    /// Absolute file URLs in reel order. A file may appear more than once, each with its own shot ID and settings.
    public private(set) var files: [URL]
    /// Options as exported, never the half-size draft variant.
    public private(set) var options: UnifyOptions

    public init(files: [URL], options: UnifyOptions) {
        // Rebuilt from the standardized path so equal files compare equal whatever base URL they were made with.
        let normalized = files.map { URL(fileURLWithPath: $0.standardizedFileURL.path) }
        self.files = normalized
        var options = options
        options.draft = false

        let hasRepeats = Set(normalized.map(\.path)).count < normalized.count
        if hasRepeats {
            let ids: [String]
            if let existing = options.shotIDs, existing.count == normalized.count,
               Set(existing).count == existing.count, existing.allSatisfy({ !$0.isEmpty }) {
                ids = existing.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0).standardizedFileURL.path : $0 }
            } else {
                var used: Set<String> = []
                ids = normalized.map { url in
                    if used.insert(url.path).inserted { return url.path }
                    let synthetic = UnifyOptions.nextShotID(existing: used)
                    used.insert(synthetic)
                    return synthetic
                }
            }
            let liveIDs = Set(ids)
            options.shotIDs = ids
            options.shots = options.shots.filter { liveIDs.contains($0.key) }
        } else {
            // No file repeats: canonicalise any surviving synthetic ID back to the file's path so a single-use Reel
            // encodes identically to before without writing `shotIDs`.
            if let existing = options.shotIDs, existing.count == normalized.count {
                var migrated: [String: UnifyShotSettings] = [:]
                for (url, id) in zip(normalized, existing) {
                    let key = id.hasPrefix("/") ? URL(fileURLWithPath: id).standardizedFileURL.path : id
                    if let settings = options.shots[key] ?? options.shots[url.path], !settings.isEmpty {
                        migrated[url.path] = settings
                    }
                }
                options.shots = migrated
            } else {
                let livePaths = Set(normalized.map(\.path))
                options.shots = options.shots.filter { livePaths.contains($0.key) }
            }
            options.shotIDs = nil
        }
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case files, options
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let paths = try container.decode([String].self, forKey: .files)
        guard paths.allSatisfy({ $0.hasPrefix("/") }) else {
            throw LuttyError.message("Reel files must be absolute paths.")
        }
        let options = try container.decodeIfPresent(UnifyOptions.self, forKey: .options) ?? UnifyOptions()
        try options.validate()
        self.init(files: paths.map { URL(fileURLWithPath: $0) }, options: options)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(files.map(\.path), forKey: .files)
        try container.encode(options, forKey: .options)
    }

    /// A short name for the change from `previous` to this commit, as undo and redo show it.
    public func label(from previous: UnifyCommit) -> String {
        if files != previous.files {
            let (now, before) = (Set(files), Set(previous.files))
            if files.count == previous.files.count && now == before { return "Reorder Unify Media" }
            if files.count > previous.files.count && before.isSubset(of: now) { return "Add Unify Media" }
            if files.count < previous.files.count && now.isSubset(of: before) { return "Remove Unify Media" }
            return "Change Unify Media"
        }
        let old = previous.options
        if options.style != old.style { return "Choose \(options.style.title)" }
        if options.title != old.title || options.endCard != old.endCard { return "Edit Unify Cards" }
        if options.audio != old.audio { return "Adjust Unify Audio" }
        if options.beforeAfter != old.beforeAfter || options.beatSync != old.beatSync { return "Change Unify Overrides" }
        var shotsAside = options
        shotsAside.shots = old.shots
        if options.shots != old.shots, shotsAside == old {
            let keptNow = options.shots.values.count(where: \.kept)
            let keptBefore = old.shots.values.count(where: \.kept)
            if keptNow > keptBefore { return "Keep Shot" }
            if keptNow < keptBefore { return "Unpin Shot" }
            return "Edit Shot"
        }
        return "Adjust Unify Options"
    }

    /// The contents of `files.json` (a JSON array of paths, which `--files-from` accepts) and `options.json`.
    public func encoded() throws -> (files: Data, options: Data) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try encoder.encode(files.map(\.path)), try encoder.encode(options))
    }

    /// Write `files.json` and `options.json` into `folder`. With `replacing` false, an existing file is an error and
    /// nothing is written over it. Set `waitingForLock` to false for a prompt busy result.
    public func write(to folder: URL, replacing: Bool = true, waitingForLock: Bool = true) throws {
        try write(to: folder, replacing: replacing, waitingForLock: waitingForLock, beforePublishing: { _ in })
    }

    func write(to folder: URL, replacing: Bool, waitingForLock: Bool = true,
               beforePublishing: (URL) throws -> Void) throws {
        let (filesData, optionsData) = try encoded()
        try UnifyRecipeTransaction.write([(Self.filesName, filesData), (Self.optionsName, optionsData)],
                                         in: folder, replacing: replacing, waitingForLock: waitingForLock,
                                         beforePublishing: beforePublishing)
    }

    /// Read the two recipe files under the same shared lease as the CLI's manifest/options pair.
    public static func read(from folder: URL, waitingForLock: Bool = true) throws -> Self {
        try withRecipeRead(in: folder, waitingForLock: waitingForLock) {
            let manifest = try BoundedInput.readRegularFile(folder.appending(path: filesName),
                                                            limit: BoundedInput.manifestByteLimit,
                                                            limitMessage: "The file manifest must be 16 MiB or smaller.")
            let settings = try BoundedInput.readRegularFile(folder.appending(path: optionsName),
                                                            limit: BoundedInput.jsonOptionByteLimit,
                                                            limitMessage: "The options file must be 4 MiB or smaller.")
            let paths = try JSONDecoder().decode([String].self, from: manifest)
            let options = try decodeOptions(settings, base: folder)
            try options.validate()
            let files = paths.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : folder.appending(path: $0) }
            return Self(files: files, options: options)
        }
    }

    package static func withRecipeRead<T>(in folder: URL, waitingForLock: Bool = true,
                                          _ read: () throws -> T) throws -> T {
        try UnifyRecipeTransaction.withDirectory(folder, lock: LOCK_SH, waitingForLock: waitingForLock) { _ in
            try read()
        }
    }

    /// Decode partial options. Callers validate after applying any overrides of their own.
    package static func decodeOptions(_ data: Data, base: URL) throws -> UnifyOptions {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LuttyError.message("Reel options must be a JSON object.")
        }
        let directory = URL(fileURLWithPath: base.path, isDirectory: true)
        if var audio = object["audio"] as? [String: Any], let path = audio["soundtrack"] as? String, !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            audio["soundtrack"] = URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL.path
            object["audio"] = audio
        }
        if let rawShotIDs = object["shotIDs"] as? [String] {
            object["shotIDs"] = rawShotIDs.map { id -> String in
                guard !id.isEmpty, !UnifyOptions.isSyntheticShotID(id) else { return id }
                let expanded = (id as NSString).expandingTildeInPath
                return URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL.path
            }
        }
        if let rawShots = object["shots"] as? [String: Any] {
            var resolved: [String: Any] = [:]
            for (path, value) in rawShots where !path.isEmpty {
                if UnifyOptions.isSyntheticShotID(path) {
                    resolved[path] = value
                } else {
                    let expanded = (path as NSString).expandingTildeInPath
                    let absolute = URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL.path
                    resolved[absolute] = value
                }
            }
            object["shots"] = resolved
        }
        return try JSONDecoder().decode(UnifyOptions.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
