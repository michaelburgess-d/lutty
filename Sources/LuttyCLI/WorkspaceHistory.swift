import Foundation
import LuttyCore

/// CLI history stays with the workspace so separate invocations share the same edit journal.
struct WorkspaceHistory: Codable {
    private static let limit = 100
    private static let markLimit = 500

    struct CropState: Codable, Equatable {
        let crop: String
        let rectangle: [Double]?
        let customCropRatio: Double?
        let cropVariants: [String: [Double]]?
        let geometry: PictureGeometry?

        init(_ decision: Decision) {
            crop = decision.crop
            rectangle = decision.rectangle
            customCropRatio = decision.customCropRatio
            cropVariants = decision.cropVariants
            geometry = decision.geometry
        }

        func apply(to decision: inout Decision) {
            decision.crop = crop
            decision.rectangle = rectangle
            decision.customCropRatio = customCropRatio
            decision.cropVariants = cropVariants
            decision.geometry = geometry
        }
    }

    enum Field: String, Codable {
        case picture, retouch, crop, text, styles, audio, timeline, shotGrades, shotMatch, moments, mark

        var scope: EditScope {
            switch self {
            case .picture, .styles, .shotGrades, .shotMatch: .styles
            case .retouch, .crop: .picture
            case .text: .text
            case .audio: .audio
            case .timeline, .moments: .timeline
            case .mark: .media
            }
        }

        func conflicts(with other: Field) -> Bool {
            (self == .timeline && other == .shotGrades) || (self == .shotGrades && other == .timeline)
        }

        init?(command: String) {
            switch command {
            case "picture set", "picture reset": self = .picture
            case "picture retouch add", "picture retouch set", "picture retouch remove", "picture retouch clear": self = .retouch
            case "picture crop", "picture nudge", "picture rotate", "picture flip", "picture auto-frame",
                 "picture straighten", "picture perspective", "picture stretch", "picture distortion",
                 "picture lens", "picture swap-orientation", "picture variant", "picture geometry":
                self = .crop
            case "text add", "text set", "text remove": self = .text
            case "style layers add", "style layers set", "style layers move", "style layers remove": self = .styles
            case "audio set", "audio preset", "audio match": self = .audio
            case "timeline split", "timeline speed", "timeline freeze", "timeline delete", "timeline reset", "shots split": self = .timeline
            case "shots grade set", "shots grade reset": self = .shotGrades
            case "grade match apply", "grade match set", "grade match remove": self = .shotMatch
            case "media moments add", "media moments set", "media moments remove": self = .moments
            case "media mark", "media cull auto-pick", "media cull reject-flagged": self = .mark
            default: return nil
            }
        }

        func value(for file: String, in state: WorkspaceState) -> Value {
            let decision = state.decision(file)
            return switch self {
            case .picture: .picture(decision.picture)
            case .retouch: .retouch(decision.retouch)
            case .crop: .crop(CropState(decision))
            case .text: .text(decision.textOverlays)
            case .styles: .styles(decision.styleLayers)
            case .audio: .audio(decision.audio)
            case .timeline: .timeline(decision.timeline)
            case .shotGrades: .shotGrades(decision.shotGrades)
            case .shotMatch: .shotMatch(decision.shotMatch)
            case .moments: .moments(state.moments(for: file))
            case .mark: .mark(state.mark(for: file))
            }
        }
    }

    enum Value: Codable, Equatable {
        case picture(PictureAdjustments?)
        case retouch([RetouchSpot]?)
        case crop(CropState)
        case text([TextOverlay]?)
        case styles([StyleLayerDecision]?)
        case audio(AudioEdits?)
        case timeline(TimelineEdits?)
        case shotGrades(ShotGrades?)
        case shotMatch(ShotMatchLayer?)
        case moments(ClipMoments)
        case mark(MediaMark)

        func apply(to state: inout WorkspaceState, file: String, removeIfDefault: Bool,
                   companionShotGrades: ShotGrades?? = nil) {
            var decision = state.decision(file)
            switch self {
            case .picture(let picture): decision.picture = picture
            case .retouch(let retouch): decision.retouch = retouch
            case .crop(let crop): crop.apply(to: &decision)
            case .text(let overlays): decision.textOverlays = overlays
            case .styles(let layers): decision.styleLayers = layers
            case .audio(let audio): decision.audio = audio
            case .timeline(let timeline):
                decision.timeline = timeline
                if let companionShotGrades { decision.shotGrades = companionShotGrades }
            case .shotGrades(let shotGrades): decision.shotGrades = shotGrades
            case .shotMatch(let shotMatch): decision.shotMatch = shotMatch
            case .moments(let moments):
                state.setMoments(moments, for: file)
                return
            case .mark(let mark):
                state.setMark(mark, files: [file])
                return
            }
            if removeIfDefault, decision == AdditionalCommands.defaultDecision(file, state: state) {
                state.decisions[file] = nil
            } else {
                state.decisions[file] = decision
            }
        }
    }

    struct CompanionShotGrades: Codable, Equatable {
        let before: ShotGrades?
        let after: ShotGrades?
    }

    struct Patch: Codable {
        var file: String
        let before: Value
        let after: Value
        let hadDecision: Bool
        var companionShotGrades: CompanionShotGrades? = nil
    }

    struct Entry: Codable {
        let sequence: Int
        let command: String
        let field: Field
        var patches: [Patch]

        var summary: [String: Any] {
            ["sequence": sequence, "command": command, "scope": field.scope.rawValue, "files": patches.map(\.file)]
        }
    }

    private var applied: [Entry] = []
    private var undone: [Entry] = []
    private var sequence = 0

    var listing: [String: Any] {
        ["undo": applied.reversed().map(\.summary), "redo": undone.reversed().map(\.summary)]
    }

    func references(_ file: String) -> Bool {
        applied.contains { entry in entry.patches.contains { $0.file == file } }
            || undone.contains { entry in entry.patches.contains { $0.file == file } }
    }

    mutating func relink(from old: String, to new: String) {
        func relink(_ entries: inout [Entry]) {
            for index in entries.indices {
                for patch in entries[index].patches.indices where entries[index].patches[patch].file == old {
                    entries[index].patches[patch].file = new
                }
            }
        }
        relink(&applied)
        relink(&undone)
    }

    static func recording(command: String, before: WorkspaceState, after: inout WorkspaceState) throws {
        // Relink already migrated every reference while the workspace was locked.
        if command == "workspace relink" { return }
        guard var field = Field(command: command) else {
            // A change outside this journal can invalidate the assumptions of a pending redo.
            if after.history?.undone.isEmpty == false,
               before.decisions != after.decisions || before.momentsByFile != after.momentsByFile || before.marks != after.marks {
                after.history?.undone.removeAll()
            }
            return
        }
        var files = Set(before.decisions.keys).union(after.decisions.keys)
        // Per-shot `grade match` commands mutate `shotGrades` rather than clip-level `shotMatch`.
        if field == .shotMatch,
           files.contains(where: { before.decision($0).shotGrades != after.decision($0).shotGrades }) {
            field = .shotGrades
        }
        if field == .moments {
            if let before = before.momentsByFile { files.formUnion(before.keys) }
            if let after = after.momentsByFile { files.formUnion(after.keys) }
        }
        if field == .mark {
            if let before = before.marks { files.formUnion(before.keys) }
            if let after = after.marks { files.formUnion(after.keys) }
        }
        let patches = files.sorted().compactMap { file -> Patch? in
            let old = field.value(for: file, in: before)
            let new = field.value(for: file, in: after)
            let companion: CompanionShotGrades?
            if field == .timeline {
                let oldShots = before.decision(file).shotGrades
                let newShots = after.decision(file).shotGrades
                companion = oldShots != newShots ? CompanionShotGrades(before: oldShots, after: newShots) : nil
            } else {
                companion = nil
            }
            guard old != new || companion != nil else { return nil }
            return Patch(file: file, before: old, after: new, hadDecision: before.decisions[file] != nil,
                         companionShotGrades: companion)
        }
        guard !patches.isEmpty else { return }
        var history = before.history ?? WorkspaceHistory()
        let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
        guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
        history.sequence = nextSequence
        history.applied.append(Entry(sequence: history.sequence, command: command, field: field, patches: patches))
        var markExcess = history.applied.count(where: { $0.field == .mark }) - markLimit
        if markExcess > 0 {
            history.applied.removeAll { entry in
                guard markExcess > 0, entry.field == .mark else { return false }
                markExcess -= 1
                return true
            }
        }
        var editExcess = history.applied.count(where: { $0.field != .mark }) - limit
        if editExcess > 0 {
            history.applied.removeAll { entry in
                guard editExcess > 0, entry.field != .mark else { return false }
                editExcess -= 1
                return true
            }
        }
        history.undone.removeAll()
        after.history = history
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        var history = state.history ?? WorkspaceHistory()
        let action = command.command.id
        if action == "history list" { return (history.listing, nil) }

        let direction: EditDirection = action == "history undo" ? .undo : .redo
        let entries: [Entry]
        if direction == .undo {
            let scope = try command["scope"].map { raw in
                guard let scope = EditScope(rawValue: raw) else { throw CLIError.usage("Choose a valid edit scope.") }
                return scope
            }
            let candidates = history.applied.filter { scope == nil || $0.field.scope == scope }
            if let raw = command["to"] {
                let target = try command.integer(raw, in: 1...Int.max, label: "to")
                guard candidates.contains(where: { $0.sequence == target }) else {
                    throw CLIError.failed("E_HISTORY", "Choose an applied edit in this scope.")
                }
                entries = Array(candidates.filter { $0.sequence >= target }.reversed())
            } else {
                entries = candidates.last.map { [$0] } ?? []
            }
        } else {
            entries = history.undone.last.map { [$0] } ?? []
        }
        guard !entries.isEmpty else { throw CLIError.failed("E_HISTORY", "Nothing to \(direction.title.lowercased()).") }

        var next = state
        let registered = Set(state.files)
        let sequences = Set(entries.map(\.sequence))
        for entry in entries {
            for patch in entry.patches {
                guard registered.contains(patch.file) else {
                    throw CLIError.failed("E_HISTORY", "An item in this edit is outside the open workspace.")
                }
                if direction == .undo,
                   let later = history.applied.first(where: {
                       $0.sequence > entry.sequence && !sequences.contains($0.sequence)
                           && entry.field.conflicts(with: $0.field)
                           && $0.patches.contains(where: { $0.file == patch.file })
                   }) {
                    throw CLIError.failed("E_HISTORY", "The saved \(later.field.scope.title) values changed after this edit.")
                }
                let expected = direction == .undo ? patch.after : patch.before
                guard entry.field.value(for: patch.file, in: next) == expected else {
                    throw CLIError.failed("E_HISTORY", "The saved \(entry.field.scope.title) values changed after this edit.")
                }
                if let companion = patch.companionShotGrades {
                    let expectedShots = direction == .undo ? companion.after : companion.before
                    guard next.decision(patch.file).shotGrades == expectedShots else {
                        throw CLIError.failed("E_HISTORY", "The saved \(EditScope.styles.title) values changed after this edit.")
                    }
                }
                let value = direction == .undo ? patch.before : patch.after
                let companionValue: ShotGrades?? = patch.companionShotGrades.map { direction == .undo ? $0.before : $0.after }
                value.apply(to: &next, file: patch.file, removeIfDefault: direction == .undo && !patch.hadDecision,
                            companionShotGrades: companionValue)
            }
        }
        if let current = next.current, entries.contains(where: { entry in
            entry.field == .timeline && entry.patches.contains { $0.file == current }
        }) {
            next.transport.playing = false
            if next.transport.time > 0 {
                let url = URL(fileURLWithPath: current)
                let timeline = next.decision(current).timeline ?? TimelineEdits()
                let duration: Double? = if let frames = try? await VideoFrameTimeline.load(from: url) {
                    if timeline.hasRetimeEdits {
                        try? await frames.retimedSegments(for: timeline).last?.end
                    } else {
                        await timeline.duration(sourceDuration: frames.duration)
                    }
                } else { nil }
                try Task.checkCancellation()
                if let duration { next.transport.time = min(next.transport.time, duration) }
            }
        }
        if direction == .undo {
            history.applied.removeAll { sequences.contains($0.sequence) }
            history.undone.append(contentsOf: entries)
        } else {
            history.undone.removeLast()
            history.applied.append(contentsOf: entries)
            history.applied.sort { $0.sequence < $1.sequence }
        }
        next.history = history
        return (["action": direction.title.lowercased(), "edits": entries.map(\.summary)], next)
    }
}
