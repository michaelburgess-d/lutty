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

    fileprivate enum DecisionDomain: CaseIterable, Hashable {
        case input, auto, autoBias, styles, picture, shotGrades, retouch, crop, text, timeline, audio

        func equals(_ lhs: Decision, _ rhs: Decision) -> Bool {
            switch self {
            case .input:
                lhs.input == rhs.input && lhs.inputLut == rhs.inputLut && lhs.rendering == rhs.rendering
            case .auto:
                lhs.auto == rhs.auto && lhs.autoBiasBaseline == rhs.autoBiasBaseline
            case .autoBias:
                lhs.autoBias == rhs.autoBias
            case .styles:
                lhs.look == rhs.look && lhs.strength == rhs.strength && lhs.styleLayers == rhs.styleLayers
            case .picture:
                lhs.picture == rhs.picture
            case .shotGrades:
                lhs.shotGrades == rhs.shotGrades
            case .retouch:
                lhs.retouch == rhs.retouch
            case .crop:
                lhs.crop == rhs.crop && lhs.rectangle == rhs.rectangle &&
                    lhs.customCropRatio == rhs.customCropRatio &&
                    lhs.cropVariants == rhs.cropVariants && lhs.geometry == rhs.geometry
            case .text:
                lhs.textOverlays == rhs.textOverlays
            case .timeline:
                lhs.timeline == rhs.timeline
            case .audio:
                lhs.audio == rhs.audio
            }
        }

        func copy(from source: Decision, to target: inout Decision) {
            switch self {
            case .input:
                target.input = source.input
                target.inputLut = source.inputLut
                target.rendering = source.rendering
            case .auto:
                target.auto = source.auto
                target.autoBiasBaseline = source.autoBiasBaseline
            case .autoBias:
                target.autoBias = source.autoBias
            case .styles:
                target.look = source.look
                target.strength = source.strength
                target.styleLayers = source.styleLayers
            case .picture:
                target.picture = source.picture
            case .shotGrades:
                target.shotGrades = source.shotGrades
            case .retouch:
                target.retouch = source.retouch
            case .crop:
                target.crop = source.crop
                target.rectangle = source.rectangle
                target.customCropRatio = source.customCropRatio
                target.cropVariants = source.cropVariants
                target.geometry = source.geometry
            case .text:
                target.textOverlays = source.textOverlays
            case .timeline:
                target.timeline = source.timeline
            case .audio:
                target.audio = source.audio
            }
        }
    }

    private struct FileFootprint {
        let domains: Set<DecisionDomain>
        let touchesMoments: Bool
        let touchesMarks: Bool
        let changesTimedText: Bool
        let isFullReset: Bool

        func conflicts(with other: Self) -> Bool {
            if touchesMoments && other.touchesMoments { return true }
            if touchesMarks && other.touchesMarks { return true }
            if isFullReset && (!other.domains.isEmpty || other.isFullReset) { return true }
            if other.isFullReset && (!domains.isEmpty || isFullReset) { return true }
            if !domains.isDisjoint(with: other.domains) { return true }
            if domains.contains(.timeline) && (other.domains.contains(.shotGrades) || other.changesTimedText) {
                return true
            }
            if other.domains.contains(.timeline) && (domains.contains(.shotGrades) || changesTimedText) {
                return true
            }
            return false
        }
    }

    enum Field: String, Codable {
        case picture, retouch, crop, text, styles, audio, timeline, shotGrades, moments, mark

        var scope: EditScope {
            switch self {
            case .picture, .styles, .shotGrades: .styles
            case .retouch, .crop: .picture
            case .text: .text
            case .audio: .audio
            case .timeline, .moments: .timeline
            case .mark: .media
            }
        }

        fileprivate var domain: DecisionDomain? {
            switch self {
            case .picture: .picture
            case .retouch: .retouch
            case .crop: .crop
            case .text: .text
            case .styles: .styles
            case .audio: .audio
            case .timeline: .timeline
            case .shotGrades: .shotGrades
            case .moments, .mark: nil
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

    struct CompoundPatch: Codable {
        var file: String
        let before: Decision
        let after: Decision
        let hadDecision: Bool
        var beforeMoments: ClipMoments? = nil
        var afterMoments: ClipMoments? = nil

        var changesMoments: Bool { beforeMoments != nil || afterMoments != nil }

        fileprivate var changedDomains: [DecisionDomain] {
            DecisionDomain.allCases.filter { !$0.equals(before, after) }
        }
    }

    enum Kind {
        case field(Field, [Patch])
        case compound(scope: EditScope, label: String, patches: [CompoundPatch])
    }

    struct Entry: Codable {
        let sequence: Int
        let command: String
        var kind: Kind

        private enum CodingKeys: String, CodingKey {
            case sequence, command, field, patches, scope, label, compoundPatches
        }

        init(sequence: Int, command: String, field: Field, patches: [Patch]) {
            self.sequence = sequence
            self.command = command
            kind = .field(field, patches)
        }

        init(sequence: Int, command: String, scope: EditScope, label: String, patches: [CompoundPatch]) {
            self.sequence = sequence
            self.command = command
            kind = .compound(scope: scope, label: label, patches: patches)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sequence = try container.decode(Int.self, forKey: .sequence)
            command = try container.decode(String.self, forKey: .command)
            if let compoundPatches = try container.decodeIfPresent([CompoundPatch].self, forKey: .compoundPatches) {
                let rawScope = try container.decodeIfPresent(String.self, forKey: .scope)
                let scope = rawScope.flatMap(EditScope.init(rawValue:)) ?? .media
                let label = try container.decodeIfPresent(String.self, forKey: .label) ?? command
                kind = .compound(scope: scope, label: label, patches: compoundPatches)
            } else {
                let field = try container.decode(Field.self, forKey: .field)
                let patches = try container.decode([Patch].self, forKey: .patches)
                kind = .field(field, patches)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sequence, forKey: .sequence)
            try container.encode(command, forKey: .command)
            switch kind {
            case .field(let field, let patches):
                try container.encode(field, forKey: .field)
                try container.encode(patches, forKey: .patches)
            case .compound(let scope, let label, let patches):
                try container.encode(scope.rawValue, forKey: .scope)
                try container.encode(label, forKey: .label)
                try container.encode(patches, forKey: .compoundPatches)
            }
        }

        var scope: EditScope {
            switch kind {
            case .field(let field, _): field.scope
            case .compound(let scope, _, _): scope
            }
        }

        var files: [String] {
            switch kind {
            case .field(_, let patches): patches.map(\.file)
            case .compound(_, _, let patches): patches.map(\.file)
            }
        }

        var isFullReset: Bool { command == "edit reset" }

        var isMark: Bool {
            if case .field(.mark, _) = kind { return true }
            return false
        }

        var summary: [String: Any] {
            switch kind {
            case .field(let field, let patches):
                ["sequence": sequence, "command": command, "scope": field.scope.rawValue, "files": patches.map(\.file)]
            case .compound(let scope, let label, let patches):
                ["sequence": sequence, "command": command, "label": label, "scope": scope.rawValue,
                 "files": patches.map(\.file)]
            }
        }

        mutating func relink(from old: String, to new: String) {
            switch kind {
            case .field(let field, var patches):
                for index in patches.indices where patches[index].file == old {
                    patches[index].file = new
                }
                kind = .field(field, patches)
            case .compound(let scope, let label, var patches):
                for index in patches.indices where patches[index].file == old {
                    patches[index].file = new
                }
                kind = .compound(scope: scope, label: label, patches: patches)
            }
        }

        func changesTimeline(for file: String) -> Bool {
            switch kind {
            case .field(let field, let patches):
                field == .timeline && patches.contains { $0.file == file }
            case .compound(_, _, let patches):
                patches.contains { $0.file == file && $0.before.timeline != $0.after.timeline }
            }
        }

        private func footprint(for file: String) -> FileFootprint? {
            switch kind {
            case .field(let field, let patches):
                guard let patch = patches.first(where: { $0.file == file }) else { return nil }
                var domains = Set<DecisionDomain>()
                if let domain = field.domain { domains.insert(domain) }
                if patch.companionShotGrades != nil { domains.insert(.shotGrades) }
                let changesTimedText: Bool
                if case .text(let before) = patch.before, case .text(let after) = patch.after {
                    changesTimedText = WorkspaceHistory.timedOverlaysChanged(before, after)
                } else {
                    changesTimedText = false
                }
                return FileFootprint(domains: domains, touchesMoments: field == .moments,
                                     touchesMarks: field == .mark,
                                     changesTimedText: changesTimedText, isFullReset: false)
            case .compound(_, _, let patches):
                guard let patch = patches.first(where: { $0.file == file }) else { return nil }
                let domains = isFullReset ? Set(DecisionDomain.allCases) : Set(patch.changedDomains)
                let changesTimedText = domains.contains(.text) &&
                    WorkspaceHistory.timedOverlaysChanged(patch.before.textOverlays, patch.after.textOverlays)
                return FileFootprint(domains: domains, touchesMoments: patch.changesMoments,
                                     touchesMarks: false,
                                     changesTimedText: changesTimedText, isFullReset: isFullReset)
            }
        }

        func conflicts(with other: Entry, on file: String) -> Bool {
            if case .field(let ours, let ourPatches) = kind, case .field(let theirs, let theirPatches) = other.kind {
                guard ourPatches.contains(where: { $0.file == file }),
                      theirPatches.contains(where: { $0.file == file }) else { return false }
                return ours.conflicts(with: theirs)
            }
            guard let ours = footprint(for: file), let theirs = other.footprint(for: file) else { return false }
            return ours.conflicts(with: theirs)
        }
    }

    private var applied: [Entry] = []
    private var undone: [Entry] = []
    private var sequence = 0

    var listing: [String: Any] {
        ["undo": applied.reversed().map(\.summary), "redo": undone.reversed().map(\.summary)]
    }

    func references(_ file: String) -> Bool {
        applied.contains { $0.files.contains(file) } || undone.contains { $0.files.contains(file) }
    }

    mutating func relink(from old: String, to new: String) {
        for index in applied.indices { applied[index].relink(from: old, to: new) }
        for index in undone.indices { undone[index].relink(from: old, to: new) }
    }

    private static let compoundCommands: Set<String> = [
        "edit reset", "edit recipe", "edit copy-from", "edit enhance",
        "look apply", "look select", "look remove",
        "grade input", "grade auto", "style auto",
        "automation apply", "auto bias update",
    ]

    private static func timedOverlaysChanged(_ before: [TextOverlay]?, _ after: [TextOverlay]?) -> Bool {
        let beforeTimed = (before ?? []).filter { $0.start != nil || $0.end != nil }
        let afterTimed = (after ?? []).filter { $0.start != nil || $0.end != nil }
        return beforeTimed != afterTimed
    }

    private static func conflictMessage(for later: Entry) -> String {
        switch later.kind {
        case .field(let field, _):
            "The saved \(field.scope.title) values changed after this edit."
        case .compound(_, let label, _):
            "Undo “\(label)” first because it changes the same edits."
        }
    }

    private static func compoundSpec(
        for command: Invocation, output: Any, after: WorkspaceState, patches: [CompoundPatch]
    ) -> (scope: EditScope, label: String) {
        switch command.command.id {
        case "edit reset":
            (.media, "Reset Edits")
        case "edit recipe":
            (.batch, "Apply Recipe")
        case "edit copy-from":
            (.batch, command["groups"] != nil ? "Paste Edits Special" : "Paste Edits")
        case "edit enhance":
            patches.count > 1 ? (.batch, "Enhance Selection") : (.media, "Enhance")
        case "look apply":
            (.styles, "Apply Styles to Media")
        case "look select":
            (.styles, lookSelectLabel(after: after, patches: patches))
        case "look remove":
            (.styles, "Remove Style")
        case "grade input":
            (.styles, gradeInputLabel(patches: patches))
        case "grade auto":
            (.styles, "Change Auto")
        case "style auto":
            (.styles, styleAutoLabel(command["controls"]))
        case "automation apply":
            (.batch, automationApplyLabel(output: output))
        case "auto bias update":
            (.styles, "Update to Current My Auto")
        default:
            (.media, command.command.id)
        }
    }

    private static func lookSelectLabel(after: WorkspaceState, patches: [CompoundPatch]) -> String {
        guard patches.count == 1, let patch = patches.first else { return "Adjust Style" }
        if patch.before.look == patch.after.look { return "Adjust Style" }
        guard let key = patch.after.look else { return "Clear Style" }
        if let stock = StockLook(rawValue: key) { return "Choose \(stock.title)" }
        if let imported = after.looks.first(where: { $0.path == key }) { return "Choose \(imported.title)" }
        return "Choose Style"
    }

    private static func gradeInputLabel(patches: [CompoundPatch]) -> String {
        guard patches.count == 1, let patch = patches.first else { return "Change Input Profile" }
        let raw = InputProfile.cameraRaw.rawValue
        if patch.before.input != patch.after.input, patch.before.input == raw || patch.after.input == raw {
            return "Change RAW Rendering"
        }
        if patch.before.input == patch.after.input, patch.before.inputLut == patch.after.inputLut,
           patch.before.rendering != patch.after.rendering {
            return patch.after.input == raw ? "Change RAW Rendering" : "Change Log Rendering"
        }
        return "Change Input Profile"
    }

    private static func styleAutoLabel(_ rawControls: String?) -> String {
        let controls = (try? rawControls.map(StyleAutoControl.parse)) ?? StyleAutoControl.all
        if controls == StyleAutoControl.all { return "Auto Style Controls" }
        if controls == StyleAutoControl.temperature { return "Auto Temperature" }
        if controls == StyleAutoControl.tone { return "Auto Tone" }
        if controls.count == 1, let control = controls.first { return "Auto \(control.title)" }
        return "Auto Style Controls"
    }

    private static func automationApplyLabel(output: Any) -> String {
        if let dict = output as? [String: Any],
           let workflow = dict["workflow"] as? [String: Any],
           let name = workflow["name"] as? String, !name.isEmpty {
            return "Apply \(name)"
        }
        return "Apply Workflow"
    }

    private mutating func append(_ entry: Entry) {
        applied.append(entry)
        var markExcess = applied.count(where: \.isMark) - Self.markLimit
        if markExcess > 0 {
            applied.removeAll { entry in
                guard markExcess > 0, entry.isMark else { return false }
                markExcess -= 1
                return true
            }
        }
        var editExcess = applied.count(where: { !$0.isMark }) - Self.limit
        if editExcess > 0 {
            applied.removeAll { entry in
                guard editExcess > 0, !entry.isMark else { return false }
                editExcess -= 1
                return true
            }
        }
        undone.removeAll()
    }

    static func recording(command: Invocation, output: Any, before: WorkspaceState, after: inout WorkspaceState) throws {
        let id = command.command.id
        // Relink already migrated every reference while the workspace was locked.
        if id == "workspace relink" || command["dry-run"] != nil { return }

        if let field = Field(command: id) {
            var files = Set(before.decisions.keys).union(after.decisions.keys)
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
            history.append(Entry(sequence: history.sequence, command: id, field: field, patches: patches))
            after.history = history
            return
        }

        if compoundCommands.contains(id) {
            var files = Set(before.decisions.keys).union(after.decisions.keys)
            if let beforeMoments = before.momentsByFile { files.formUnion(beforeMoments.keys) }
            if let afterMoments = after.momentsByFile { files.formUnion(afterMoments.keys) }
            let patches = files.sorted().compactMap { file -> CompoundPatch? in
                var oldDecision = before.decision(file)
                var newDecision = after.decision(file)
                // Moments are tracked separately via momentsByFile so legacy Decision.moments never causes a diff.
                oldDecision.moments = nil
                newDecision.moments = nil
                let oldMoments = before.moments(for: file)
                let newMoments = after.moments(for: file)
                let decisionChanged = DecisionDomain.allCases.contains { !$0.equals(oldDecision, newDecision) }
                let momentsChanged = oldMoments != newMoments
                guard decisionChanged || momentsChanged else { return nil }
                return CompoundPatch(
                    file: file,
                    before: oldDecision,
                    after: newDecision,
                    hadDecision: before.decisions[file] != nil,
                    beforeMoments: momentsChanged ? oldMoments : nil,
                    afterMoments: momentsChanged ? newMoments : nil
                )
            }
            guard !patches.isEmpty else { return }
            let (scope, label) = compoundSpec(for: command, output: output, after: after, patches: patches)
            var history = before.history ?? WorkspaceHistory()
            let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
            guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
            history.sequence = nextSequence
            history.append(Entry(sequence: history.sequence, command: id, scope: scope, label: label, patches: patches))
            after.history = history
            return
        }

        // A change outside this journal can invalidate the assumptions of a pending redo.
        if after.history?.undone.isEmpty == false,
           before.decisions != after.decisions || before.momentsByFile != after.momentsByFile || before.marks != after.marks {
            after.history?.undone.removeAll()
        }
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
            let candidates = history.applied.filter { scope == nil || $0.scope == scope }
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
            switch entry.kind {
            case .field(let field, let patches):
                for patch in patches {
                    guard registered.contains(patch.file) else {
                        throw CLIError.failed("E_HISTORY", "An item in this edit is outside the open workspace.")
                    }
                    if direction == .undo,
                       let later = history.applied.first(where: {
                           $0.sequence > entry.sequence && !sequences.contains($0.sequence)
                               && entry.conflicts(with: $0, on: patch.file)
                       }) {
                        throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                    }
                    let expected = direction == .undo ? patch.after : patch.before
                    guard field.value(for: patch.file, in: next) == expected else {
                        throw CLIError.failed("E_HISTORY", "The saved \(field.scope.title) values changed after this edit.")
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
            case .compound(let scope, _, let patches):
                for patch in patches {
                    guard registered.contains(patch.file) else {
                        throw CLIError.failed("E_HISTORY", "An item in this edit is outside the open workspace.")
                    }
                    if direction == .undo,
                       let later = history.applied.first(where: {
                           $0.sequence > entry.sequence && !sequences.contains($0.sequence)
                               && entry.conflicts(with: $0, on: patch.file)
                       }) {
                        throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                    }
                    let domains = entry.isFullReset ? DecisionDomain.allCases : patch.changedDomains
                    let expectedDecision = direction == .undo ? patch.after : patch.before
                    let targetDecision = direction == .undo ? patch.before : patch.after
                    if !domains.isEmpty {
                        let currentDecision = next.decision(patch.file)
                        guard domains.allSatisfy({ $0.equals(currentDecision, expectedDecision) }) else {
                            throw CLIError.failed("E_HISTORY", "The saved \(scope.title) values changed after this edit.")
                        }
                    }
                    if patch.changesMoments {
                        let expectedMoments = (direction == .undo ? patch.afterMoments : patch.beforeMoments) ?? ClipMoments()
                        guard next.moments(for: patch.file) == expectedMoments else {
                            throw CLIError.failed("E_HISTORY", "The saved \(EditScope.timeline.title) values changed after this edit.")
                        }
                    }
                    if !domains.isEmpty {
                        var updated = next.decision(patch.file)
                        for domain in domains { domain.copy(from: targetDecision, to: &updated) }
                        if direction == .undo, !patch.hadDecision,
                           updated == AdditionalCommands.defaultDecision(patch.file, state: next) {
                            next.decisions[patch.file] = nil
                        } else {
                            next.decisions[patch.file] = updated
                        }
                    }
                    if patch.changesMoments {
                        let targetMoments = (direction == .undo ? patch.beforeMoments : patch.afterMoments) ?? ClipMoments()
                        next.setMoments(targetMoments, for: patch.file)
                    }
                }
            }
        }
        if let current = next.current, entries.contains(where: { $0.changesTimeline(for: current) }) {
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
