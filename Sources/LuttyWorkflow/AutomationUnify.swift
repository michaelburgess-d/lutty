import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

// Unify steps in Automation workflows, the Unify tab's undo history, and the style-choice rules both clients share.
// A workflow with Unify steps is written as version 2. Workflows without them stay version 1, byte for byte.

// MARK: Style choice

extension UnifyOptions {
    /// Choose `style` and return pacing, transitions, motion, target length and clip audio to its recipe.
    /// An explicit Before / After or Beat Sync choice is kept, unless the chosen style is that feature, since choosing
    /// the Before / After or Beat Sync style asks for it. The Unify tab and replayed workflows use this.
    public func choosing(_ style: UnifyStyle) -> UnifyOptions {
        var next = self
        next.style = style
        let beforeAfter = style == .beforeAfter ? nil : next.beforeAfter
        let beatSync = style == .beatSync ? nil : next.beatSync
        next = next.withStyleDefaults()
        next.beforeAfter = beforeAfter
        next.beatSync = beatSync
        return next
    }

    /// Every template-owned option, including Before / After, Beat Sync, grading, and clip audio,
    /// returned to the current style's recipe.
    public func withStyleDefaults() -> UnifyOptions {
        var next = self
        next.resetTemplateOverrides()
        return next
    }

    public var usesStyleDefaults: Bool { !hasTemplateOverrides }
}

// MARK: Undo history

/// The Unify tab's undo and redo of its selection, order and options. Grades have their own history.
/// The app and the CLI's `ui action` share it, so both label and group steps the same way.
public struct UnifyHistory: Sendable {
    public static let limit = 100
    /// Changes closer together than this, with the same coalescing label, undo as one step, as a slider drag should.
    public static let coalescingWindow = 0.8
    public static let coalescedLabels: Set<String> = ["Adjust Unify Options", "Adjust Unify Audio", "Edit Unify Cards"]

    private struct Entry: Sendable {
        let state: UnifyCommit
        let label: String
        /// Seconds on any monotonic clock; `-infinity` never coalesces.
        let time: Double
        /// `canvasFollowsMedia` when the reel was in `state`.
        let canvasFollowsMedia: Bool
    }

    /// The reel is new and nobody has picked its shape, so its first media will. Undoing back to such a reel makes it
    /// follow its media again.
    public private(set) var canvasFollowsMedia = false
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// "Undo Choose Night Vibe", for the Edit menu and tooltips.
    public var undoTitle: String? { undoStack.last.map { "Undo \($0.label)" } }
    public var redoTitle: String? { redoStack.last.map { "Redo \($0.label)" } }
    /// Labels that can be undone or redone, most recent first.
    public var undoLabels: [String] { undoStack.reversed().map(\.label) }
    public var redoLabels: [String] { redoStack.reversed().map(\.label) }

    /// Record the change from `previous` to `current` at `time` (seconds). Returns its label, or nil when nothing
    /// changed. A change with the same coalescing label as the last one, within `coalescingWindow`, joins it.
    @discardableResult
    public mutating func record(from previous: UnifyCommit, to current: UnifyCommit, at time: Double) -> String? {
        guard current != previous else { return nil }
        let label = current.label(from: previous)
        let followed = canvasFollowsMedia
        // A shape someone chose is theirs: the first media no longer changes it.
        if current.options.canvas != previous.options.canvas { canvasFollowsMedia = false }
        redoStack.removeAll()
        if let last = undoStack.last, last.label == label, Self.coalescedLabels.contains(label),
           time - last.time < Self.coalescingWindow {
            undoStack[undoStack.count - 1] = Entry(state: last.state, label: label, time: time,
                                                   canvasFollowsMedia: last.canvasFollowsMedia)
            return label
        }
        push(Entry(state: previous, label: label, time: time, canvasFollowsMedia: followed))
        return label
    }

    /// Record a change with its own label that never joins another, such as applying a recipe or workflow. One that
    /// brings media brings its shape too.
    @discardableResult
    public mutating func record(from previous: UnifyCommit, to current: UnifyCommit, label: String) -> Bool {
        guard current != previous else { return false }
        redoStack.removeAll()
        push(Entry(state: previous, label: label, time: -.infinity, canvasFollowsMedia: canvasFollowsMedia))
        if !current.files.isEmpty || current.options.canvas != previous.options.canvas { canvasFollowsMedia = false }
        return true
    }

    /// The state to restore for Undo from `current`, and its label.
    public mutating func undo(from current: UnifyCommit) -> (state: UnifyCommit, label: String)? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(Entry(state: current, label: entry.label, time: -.infinity,
                               canvasFollowsMedia: canvasFollowsMedia))
        canvasFollowsMedia = entry.canvasFollowsMedia
        return (entry.state, entry.label)
    }

    public mutating func redo(from current: UnifyCommit) -> (state: UnifyCommit, label: String)? {
        guard let entry = redoStack.popLast() else { return nil }
        push(Entry(state: current, label: entry.label, time: -.infinity, canvasFollowsMedia: canvasFollowsMedia))
        canvasFollowsMedia = entry.canvasFollowsMedia
        return (entry.state, entry.label)
    }

    /// The reel is new and empty, so its first media sets its shape.
    public mutating func beginNewReel() { canvasFollowsMedia = true }

    /// Someone picked the shape the reel already has.
    public mutating func keepCanvas() { canvasFollowsMedia = false }

    /// The first media has set the shape. That belongs to the step that added it, so it is no step of its own, and
    /// undoing a later change keeps it.
    public mutating func settleCanvas(_ canvas: UnifyCanvas) {
        guard canvasFollowsMedia else { return }
        canvasFollowsMedia = false
        func settled(_ entry: Entry) -> Entry {
            guard entry.canvasFollowsMedia, !entry.state.files.isEmpty else { return entry }
            var options = entry.state.options
            options.canvas = canvas
            return Entry(state: UnifyCommit(files: entry.state.files, options: options), label: entry.label,
                         time: entry.time, canvasFollowsMedia: false)
        }
        undoStack = undoStack.map(settled)
        redoStack = redoStack.map(settled)
    }

    /// Files the reel uses have been relinked. That is no step of its own, and undoing an earlier change doesn't bring
    /// a missing file back.
    public mutating func relink(_ relinked: (UnifyCommit) -> UnifyCommit) {
        func moved(_ entry: Entry) -> Entry {
            Entry(state: relinked(entry.state), label: entry.label, time: entry.time,
                  canvasFollowsMedia: entry.canvasFollowsMedia)
        }
        undoStack = undoStack.map(moved)
        redoStack = redoStack.map(moved)
    }

    private mutating func push(_ entry: Entry) {
        undoStack.append(entry)
        if undoStack.count > Self.limit { undoStack.removeFirst(undoStack.count - Self.limit) }
    }
}

// MARK: Workflow steps

/// One recorded change to a Unify reel. Each step holds exactly one change:
///
/// - `style`: choose a style, with the Unify tab's rules for overrides.
/// - `styleDefaults: true`: return style-driven options to the style's recipe.
/// - `options` and `fields`: copy only the named fields from `options`, leaving every other option as it was. As in
///   the Unify tab, a new pace releases the shots that aren't kept.
/// - `sources`: set the reel to these absolute paths, in order. Such a step names specific files.
public struct AutomationUnifyStep: Codable, Identifiable, Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case style(UnifyStyle)
        case styleDefaults
        case options(UnifyOptions, fields: [String])
        case sources([URL])
    }

    public let id: UUID
    public var title: String
    public let change: Change

    public init(id: UUID = UUID(), title: String, change: Change) {
        self.id = id
        self.title = title
        if case let .options(options, fields) = change {
            var exported = options
            exported.draft = false
            self.change = .options(exported, fields: fields)
        } else if case let .sources(files) = change {
            self.change = .sources(files.map { URL(fileURLWithPath: $0.standardizedFileURL.path) })
        } else {
            self.change = change
        }
    }

    /// This step sets the reel to specific files, so it does not carry over to other media.
    public var namesFiles: Bool {
        switch change {
        case .sources: true
        case let .options(options, names):
            (names.contains("shots") && !options.shots.isEmpty)
                || (names.contains("shotIDs") && options.shotIDs != nil)
        case .style, .styleDefaults: false
        }
    }

    /// Option fields a step can carry. `style` has its own step and `draft` is never recorded.
    public static var fieldNames: [String] { fields.map(\.name) }

    // MARK: Capture

    /// The steps that turn `before` into `after`, as a recording on the Unify tab captures them. The first step takes
    /// `title`; when one change needs several steps, the others take titles describing their own part.
    public static func capture(before: UnifyCommit, after: UnifyCommit, title: String) -> [Self] {
        var changes: [(Change, String)] = []
        if before.files != after.files {
            changes.append((.sources(after.files), after.label(from: before)))
        }
        // Shots that left with their files need no step of their own.
        var base = UnifyCommit(files: after.files, options: before.options).options
        let target = after.options
        if target.style != base.style {
            base = base.choosing(target.style)
            changes.append((.style(target.style), "Choose \(target.style.title)"))
        } else if base != target, base.withStyleDefaults() == target {
            base = target
            changes.append((.styleDefaults, "Use \(target.style.title) Defaults"))
        }
        var changed = fields.filter { $0.differs(base, target) }.map(\.name)
        if changed.contains("shots") {
            // A new pace releases shots by itself.
            let others = changed.filter { $0 != "shots" }
            if copying(others, from: target, to: base).shots == target.shots { changed = others }
        }
        if !changed.isEmpty {
            changes.append((.options(target, fields: changed), "Adjust Unify Options"))
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return changes.enumerated().map { index, entry in
            Self(title: index == 0 && !trimmed.isEmpty ? title : entry.1, change: entry.0)
        }
    }

    // MARK: Replay

    /// The reel after this step. Option ranges are checked, and files a `sources` step names must exist.
    public func applying(to commit: UnifyCommit) throws -> UnifyCommit {
        var files = commit.files
        var options = commit.options
        switch change {
        case let .style(style):
            options = options.choosing(style)
        case .styleDefaults:
            options = options.withStyleDefaults()
        case let .options(source, names):
            options = Self.copying(names, from: source, to: options)
        case let .sources(urls):
            let missing = urls.filter { url in
                var folder: ObjCBool = false
                return !FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) || folder.boolValue
            }
            guard missing.isEmpty else {
                let names = missing.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
                throw LuttyError.message("The recorded media is missing: \(names)\(missing.count > 3 ? ", …" : "").")
            }
            files = urls
        }
        try options.validate()
        return UnifyCommit(files: files, options: options)
    }

    private static func copying(_ names: [String], from source: UnifyOptions, to options: UnifyOptions) -> UnifyOptions {
        var result = options
        for field in fields where names.contains(field.name) && field.name != "shots" && field.name != "shotIDs" {
            field.copy(&result, source)
        }
        result.releaseShots(ifPacingChangedFrom: options)
        if names.contains("shotIDs") { result.shotIDs = source.shotIDs }
        if names.contains("shots") { result.shots = source.shots }
        return result
    }

    // MARK: Validation

    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512 else {
            throw LuttyError.message("The workflow contains an invalid Reel step.")
        }
        switch change {
        case .style, .styleDefaults:
            break
        case let .options(options, names):
            let known = Set(Self.fieldNames)
            guard !names.isEmpty, Set(names).count == names.count, Set(names).isSubset(of: known), !options.draft else {
                throw LuttyError.message("The workflow contains invalid Reel options.")
            }
            try options.validate()
            if names.contains("audio.soundtrack"), let soundtrack = options.audio.soundtrack, !soundtrack.path.hasPrefix("/") {
                throw LuttyError.message("A Reel soundtrack in a workflow must be an absolute path.")
            }
            if names.contains("shots"),
               !options.shots.keys.allSatisfy({ $0.hasPrefix("/") || UnifyOptions.isSyntheticShotID($0) }) {
                throw LuttyError.message("Reel shots in a workflow must be absolute paths or shot identifiers.")
            }
            if names.contains("shotIDs"), let ids = options.shotIDs,
               !ids.allSatisfy({ $0.hasPrefix("/") || UnifyOptions.isSyntheticShotID($0) }) {
                throw LuttyError.message("Reel shot identifiers in a workflow must be absolute paths or shot identifiers.")
            }
        case let .sources(urls):
            guard urls.count <= MediaFiles.limit, urls.allSatisfy({ $0.isFileURL && $0.path.hasPrefix("/") }) else {
                throw LuttyError.message("Reel media in a workflow must be absolute paths.")
            }
        }
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case id, title, style, styleDefaults, options, fields, sources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        let present = [CodingKeys.style, .styleDefaults, .options, .sources].filter { container.contains($0) }
        guard present.count == 1, container.contains(.fields) == (present == [.options]) else {
            throw LuttyError.message("Each Reel step needs exactly one change.")
        }
        switch present[0] {
        case .style:
            change = .style(try container.decode(UnifyStyle.self, forKey: .style))
        case .styleDefaults:
            guard try container.decode(Bool.self, forKey: .styleDefaults) else {
                throw LuttyError.message("A Reel style defaults step must be true.")
            }
            change = .styleDefaults
        case .options:
            change = .options(try container.decode(UnifyOptions.self, forKey: .options),
                              fields: try container.decode([String].self, forKey: .fields))
        default:
            let paths = try container.decode([String].self, forKey: .sources)
            guard paths.allSatisfy({ $0.hasPrefix("/") }) else {
                throw LuttyError.message("Reel media in a workflow must be absolute paths.")
            }
            change = .sources(paths.map { URL(fileURLWithPath: $0) })
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        switch change {
        case let .style(style): try container.encode(style, forKey: .style)
        case .styleDefaults: try container.encode(true, forKey: .styleDefaults)
        case let .options(options, names):
            try container.encode(options, forKey: .options)
            try container.encode(names, forKey: .fields)
        case let .sources(urls): try container.encode(urls.map(\.path), forKey: .sources)
        }
    }

    // MARK: Fields

    private struct Field {
        let name: String
        let differs: (UnifyOptions, UnifyOptions) -> Bool
        let copy: (inout UnifyOptions, UnifyOptions) -> Void

        init<Value: Equatable>(_ name: String, _ keyPath: WritableKeyPath<UnifyOptions, Value>) {
            self.name = name
            differs = { $0[keyPath: keyPath] != $1[keyPath: keyPath] }
            copy = { $0[keyPath: keyPath] = $1[keyPath: keyPath] }
        }
    }

    private static var fields: [Field] {
        [
            Field("canvas", \.canvas), Field("fps", \.fps), Field("framing", \.framing),
            Field("photoSeconds", \.photoSeconds), Field("maxClipSeconds", \.maxClipSeconds),
            Field("fullClips", \.fullClips), Field("trim", \.trim), Field("transition", \.transition),
            Field("transitionSeconds", \.transitionSeconds), Field("motion", \.motion), Field("order", \.order),
            Field("seed", \.seed), Field("styling", \.styling), Field("vibeStrength", \.vibeStrength),
            Field("beforeAfter", \.beforeAfter), Field("beatSync", \.beatSync), Field("title", \.title),
            Field("endCard", \.endCard), Field("captions", \.captions), Field("targetSeconds", \.targetSeconds),
            Field("codec", \.codec), Field("shots", \.shots), Field("shotIDs", \.shotIDs),
            Field("audio.clipAudio", \.audio.clipAudio), Field("audio.normalize", \.audio.normalize),
            Field("audio.noiseReduction", \.audio.noiseReduction), Field("audio.soundtrack", \.audio.soundtrack),
            Field("audio.soundtrackVolume", \.audio.soundtrackVolume), Field("audio.duck", \.audio.duck),
            Field("audio.fadeOutSeconds", \.audio.fadeOutSeconds),
        ]
    }
}

// MARK: Workflows

extension AutomationWorkflow {
    public var hasUnifySteps: Bool { !unify.isEmpty }
    /// Grade, Unify, Match Audio, and Composite steps together.
    public var stepCount: Int { steps.count + unify.count + audioMatch.count + composite.count }

    /// The reel after this workflow's Unify steps, in order, starting from `commit`. Grade steps are not applied
    /// here; they change each file's grade and are replayed per file.
    public func applyingUnify(to commit: UnifyCommit) throws -> UnifyCommit {
        try validate()
        var result = commit
        for (index, step) in unify.enumerated() {
            try Task.checkCancellation()
            do { result = try step.applying(to: result) }
            catch is CancellationError { throw CancellationError() }
            catch { throw LuttyError.message("Reel step \(index + 1) (\(step.title)): \(error.localizedDescription)") }
        }
        return result
    }
}
