import Foundation

/// One committed state of a Unify reel: its ordered sources and its options. The Unify tab records these for undo
/// and redo, and the CLI replays one with
/// `lutty-cli unify run OUT.mp4 --files-from files.json --options-file options.json` after `write(to:)`.
/// Grades are not part of a commit: the app reads them from the library and the CLI from `--workspace`.
public struct UnifyCommit: Codable, Equatable, Sendable {
    public static let filesName = "files.json"
    public static let optionsName = "options.json"

    /// Absolute file URLs in reel order, without repeats (the manifest convention).
    public private(set) var files: [URL]
    /// Options as exported, never the half-size draft variant.
    public private(set) var options: UnifyOptions

    public init(files: [URL], options: UnifyOptions) {
        var seen: Set<String> = []
        // Rebuilt from the standardized path so equal files compare equal whatever base URL they were made with.
        self.files = files.map { URL(fileURLWithPath: $0.standardizedFileURL.path) }.filter { seen.insert($0.path).inserted }
        var options = options
        options.draft = false
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case files, options
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let paths = try container.decode([String].self, forKey: .files)
        guard paths.allSatisfy({ $0.hasPrefix("/") }) else {
            throw LuttyError.message("Unify commit files must be absolute paths.")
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
            if now == before { return "Reorder Unify Media" }
            if before.isSubset(of: now) { return "Add Unify Media" }
            if now.isSubset(of: before) { return "Remove Unify Media" }
            return "Change Unify Media"
        }
        let old = previous.options
        if options.style != old.style { return "Choose \(options.style.title)" }
        if options.title != old.title || options.endCard != old.endCard { return "Edit Unify Cards" }
        if options.audio != old.audio { return "Adjust Unify Audio" }
        if options.beforeAfter != old.beforeAfter || options.beatSync != old.beatSync { return "Change Unify Overrides" }
        return "Adjust Unify Options"
    }

    /// The contents of `files.json` (a JSON array of paths, which `--files-from` accepts) and `options.json`.
    public func encoded() throws -> (files: Data, options: Data) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try encoder.encode(files.map(\.path)), try encoder.encode(options))
    }

    /// Write `files.json` and `options.json` into `folder`. With `replacing` false, an existing file is an error and
    /// nothing is written over it.
    public func write(to folder: URL, replacing: Bool = true) throws {
        let (filesData, optionsData) = try encoded()
        let targets = [folder.appending(path: Self.filesName), folder.appending(path: Self.optionsName)]
        if !replacing, let existing = targets.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            throw LuttyError.message("\(existing.lastPathComponent) already exists in \(folder.path).")
        }
        let mode: Data.WritingOptions = replacing ? .atomic : .withoutOverwriting
        try filesData.write(to: targets[0], options: mode)
        try optionsData.write(to: targets[1], options: mode)
    }

    /// Read a commit written by `write(to:)`. A relative soundtrack path resolves against `folder`, as the CLI does.
    public static func read(from folder: URL) throws -> Self {
        let decoder = JSONDecoder()
        let paths = try decoder.decode([String].self, from: Data(contentsOf: folder.appending(path: filesName)))
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: optionsName)))
            as? [String: Any] ?? [:]
        if var audio = object["audio"] as? [String: Any], let path = audio["soundtrack"] as? String, !path.isEmpty,
           !path.hasPrefix("/") {
            audio["soundtrack"] = folder.appending(path: path).standardizedFileURL.path
            object["audio"] = audio
        }
        let options = try decoder.decode(UnifyOptions.self, from: JSONSerialization.data(withJSONObject: object))
        try options.validate()
        let files = paths.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : folder.appending(path: $0) }
        return Self(files: files, options: options)
    }
}
