import Foundation
import LuttyCore
import LuttyUnify
import LuttyWorkflow

/// The Unify tab for `ui action`: the reel's ordered media and options, changed as the app's browser, storyboard and
/// inspector change them, with the same `UnifyHistory` behind ⌘Z and ⇧⌘Z. Like the app, it starts empty.
///
///     ui action unify --value '{"add": ["a.jpg", "b.mov"]}'
///     ui action sequence --value '[{"action": "unify", "value": {"style": "noir"}},
///                                  {"action": "key", "value": {"key": "z", "command": true}}]'
///
/// One change per value: `add` or `remove` (paths), `clear: true`, `move: {"file", "before"}` (no `before` moves to
/// the end), `style`, `defaults: true`, `options` (a partial options object; `null` returns a field to its default),
/// `recipe` (a folder with files.json and options.json) or `workflow` (a portable workflow file; its Unify steps).
struct HeadlessUnifyReel {
    private(set) var commit = UnifyCommit(files: [], options: UnifyOptions())
    private var history = UnifyHistory()
    /// Each UI action is a separate gesture, so no two of them coalesce into one undo step.
    private var clock = 0.0

    var isChanged: Bool { !commit.files.isEmpty || history.canUndo || history.canRedo }

    var snapshot: UnifyReelSnapshot {
        UnifyReelSnapshot(files: commit.files.map(\.path), options: commit.options,
                          undo: history.undoLabels, redo: history.redoLabels)
    }

    mutating func undo() {
        if let step = history.undo(from: commit) { commit = step.state }
    }

    mutating func redo() {
        if let step = history.redo(from: commit) { commit = step.state }
    }

    mutating func perform(_ edit: WorkspaceInteraction.UnifyEdit) throws {
        let next: UnifyCommit
        switch edit {
        case .add(let paths):
            let urls = try paths.map(Self.source)
            let added = urls.filter { url in !commit.files.contains { $0.path == url.path } }
            next = commit.appending(added)
        case .remove(let paths):
            let removed = Set(paths.map { Self.normalized($0).path })
            next = commit.removing(paths: removed)
        case .clear:
            next = UnifyCommit(files: [], options: commit.options)
        case .move(let file, let before):
            // As the storyboard's drop does: just before `before`, or at the end.
            let path = Self.normalized(file).path
            let target = before.map { Self.normalized($0).path }
            guard target != path else { return }
            guard let from = commit.files.firstIndex(where: { $0.path == path }) else {
                throw CLIError.usage("Move needs a file in the Unify reel.")
            }
            var remaining = commit.files
            remaining.remove(at: from)
            let slot = target.flatMap { target in remaining.firstIndex { $0.path == target } }
            if target != nil, slot == nil { throw CLIError.usage("Move before needs a file in the Unify reel.") }
            next = commit.movingShot(from: from, to: slot ?? (commit.files.count - 1))
        case .style(let style):
            next = UnifyCommit(files: commit.files, options: commit.options.choosing(style))
        case .defaults:
            next = UnifyCommit(files: commit.files, options: commit.options.withStyleDefaults())
        case .options(let patch):
            next = UnifyCommit(files: commit.files, options: try Self.merging(patch, into: commit.options))
        case .recipe(let folder):
            let recipe: UnifyCommit
            do { recipe = try UnifyCommit.read(from: URL(fileURLWithPath: WorkspaceState.path(folder), isDirectory: true)) }
            catch { throw CLIError.failed("E_UNIFY", "Could not read the reel recipe. \(error.localizedDescription)") }
            history.record(from: commit, to: recipe, label: "Open Reel Recipe")
            commit = recipe
            return
        case .workflow(let reference):
            let workflow = try AutomationCommands.resolve(reference, saved: false, libraryPath: nil)
            let result: UnifyCommit
            do { result = try workflow.applyingUnify(to: commit) }
            catch { throw CLIError.failed("E_AUTOMATION", error.localizedDescription) }
            history.record(from: commit, to: result, label: "Apply \(workflow.name)")
            commit = result
            return
        }
        clock += 10
        if history.record(from: commit, to: next, at: clock) != nil { commit = next }
    }

    private static func source(_ path: String) throws -> URL {
        try UnifyCommands.checkSource(WorkspaceState.path(path))
        return normalized(path)
    }

    /// The URL form UnifyCommit keeps, so equal paths compare equal.
    private static func normalized(_ path: String) -> URL {
        URL(fileURLWithPath: URL(fileURLWithPath: WorkspaceState.path(path)).standardizedFileURL.path)
    }

    /// Merge a partial options object into `options`, one level deep for `audio` and `trim`, as the inspector
    /// changes one control at a time. Strict decoding refuses unknown fields and wrong types.
    static func merging(_ patch: [String: Any], into options: UnifyOptions) throws -> UnifyOptions {
        guard patch["style"] == nil, patch["draft"] == nil else {
            throw CLIError.usage("Choose a style with {\"style\": ID}; drafts are not part of the reel.")
        }
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any] ?? [:]
        for (key, value) in patch {
            if value is NSNull {
                object[key] = nil
            } else if ["audio", "trim"].contains(key), let nested = value as? [String: Any],
                      var current = object[key] as? [String: Any] {
                for (field, fieldValue) in nested { current[field] = fieldValue is NSNull ? nil : fieldValue }
                object[key] = current
            } else {
                object[key] = value
            }
        }
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let merged = try UnifyCommands.decodeOptions(JSONSerialization.data(withJSONObject: object), base: base)
        do { try merged.validate() } catch { throw CLIError.usage(error.localizedDescription) }
        try UnifyCommands.checkSoundtrack(merged)
        return merged
    }

    static func edit(from data: Data) throws -> WorkspaceInteraction.UnifyEdit {
        let usage = CLIError.usage("Unify needs one of add, remove, clear, move, style, defaults, options, recipe or workflow.")
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], object.count == 1,
              let entry = object.first else { throw usage }
        let (key, value) = entry
        func paths() throws -> [String] {
            guard let paths = value as? [String], (1...MediaFiles.limit).contains(paths.count),
                  paths.allSatisfy({ !$0.isEmpty }) else {
                throw CLIError.usage("Unify \(key) needs a JSON array of one or more paths.")
            }
            return paths
        }
        switch key {
        case "add": return .add(try paths())
        case "remove": return .remove(try paths())
        case "clear":
            guard value as? Bool == true else { throw usage }
            return .clear
        case "defaults":
            guard value as? Bool == true else { throw usage }
            return .defaults
        case "move":
            guard let move = value as? [String: Any], let file = move["file"] as? String, !file.isEmpty,
                  Set(move.keys).isSubset(of: ["file", "before"]),
                  move["before"] == nil || (move["before"] as? String).map({ !$0.isEmpty }) == true else {
                throw CLIError.usage("Unify move needs {\"file\": PATH} and an optional \"before\": PATH.")
            }
            return .move(file: file, before: move["before"] as? String)
        case "style":
            guard let id = value as? String, let style = UnifyStyle(rawValue: id) else {
                throw CLIError.usage("Unify style must be one of \(UnifyStyle.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            return .style(style)
        case "options":
            guard let patch = value as? [String: Any], !patch.isEmpty else {
                throw CLIError.usage("Unify options needs a nonempty JSON object.")
            }
            return .options(patch)
        case "recipe", "workflow":
            guard let path = value as? String, !path.isEmpty else { throw CLIError.usage("Unify \(key) needs a path.") }
            return key == "recipe" ? .recipe(path) : .workflow(path)
        default:
            throw usage
        }
    }
}

struct UnifyReelSnapshot: Encodable {
    let files: [String]
    let options: UnifyOptions
    /// Undo and redo labels, most recent first.
    let undo: [String]
    let redo: [String]
}
