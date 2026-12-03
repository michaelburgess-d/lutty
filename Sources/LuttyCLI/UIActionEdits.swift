import Foundation
import LuttyCore

struct UIActionEdits {
    struct HistoryEntry: Encodable {
        let sequence: UInt64
        let scope: String
        let label: String
        let isApplied: Bool
    }

    private(set) var history = EditHistory()
    private var grades: [URL: Grade] = [:]
    private var lengths: [URL: Double] = [:]

    var entries: [HistoryEntry] {
        history.entries.map { .init(sequence: $0.sequence, scope: $0.scope.rawValue,
                                    label: $0.label, isApplied: $0.isApplied) }
    }

    func grade(for file: URL, in state: WorkspaceState) throws -> Grade {
        try grades[file] ?? state.decision(file.path).grade(library: state.styleURLs)
    }

    func editedGrade(for file: URL) -> Grade? { grades[file] }

    func duration(for file: URL, in state: WorkspaceState) -> Double? {
        guard let length = lengths[file], let grade = try? grade(for: file, in: state) else { return nil }
        return grade.timeline.duration(sourceDuration: length)
    }

    @discardableResult
    mutating func style(_ name: String, clicks: Int, in state: WorkspaceState) throws -> Bool {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = previous
        if let legacy = next.look, let token = state.decision(file.path).look {
            next.styleLayers.insert(.init(name: legacy.title, styleKey: token, strength: next.strength), at: 0)
            next.look = nil
        }
        let token: String?
        let title: String
        if ["original", "natural"].contains(name.lowercased()) {
            guard clicks == 1 else { return false }
            token = nil
            title = "Original"
        } else if let stock = StockLook(name: name) {
            token = stock.rawValue
            title = stock.title
        } else {
            let imported = try state.look(name)
            guard ["ready", "partial"].contains(imported.status), imported.role != "input" else {
                throw CLIError.failed("E_LOOK", imported.reason ?? "Choose an available creative style.")
            }
            token = imported.path
            title = imported.title
            if next.layerStyles[imported.path] == nil {
                next.layerStyles[imported.path] = try Cube(file: URL(fileURLWithPath: imported.path), library: state.styleURLs)
            }
        }
        let mode: StyleTileSelection = clicks == 1 ? .only : .toggle
        mode.apply(key: token, name: title, to: &next.styleLayers)
        return record(file, previous: previous, next: next, label: clicks == 1 ? "Choose \(title)" : "Toggle \(title)", scope: .styles)
    }

    mutating func reset(in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        var next = Grade()
        next.input = InputProfile(rawValue: AdditionalCommands.defaultDecision(file.path, state: state).input) ?? .display
        next.autoMode = .off
        next.timeline.rippleDelete = previous.timeline.rippleDelete
        record(file, previous: previous, next: next, label: "Reset Edits", scope: .media)
    }

    mutating func deleteOverlay(index: Int, in state: WorkspaceState) throws {
        let file = URL(fileURLWithPath: try state.item())
        let previous = try grade(for: file, in: state)
        guard previous.textOverlays.indices.contains(index) else { throw CLIError.usage("Choose an existing text overlay index.") }
        var next = previous
        next.textOverlays.remove(at: index)
        record(file, previous: previous, next: next, label: "Delete Overlay", scope: .text)
    }

    mutating func cut(at time: Double, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let frames = try await VideoFrameTimeline.load(from: file)
        let length = await frames.duration
        lengths[file] = length
        let previous = try grade(for: file, in: state)
        var next = previous
        guard let cut = try await frames.nearestCut(to: time, edits: next.timeline, sourceDuration: length),
              next.timeline.split(at: cut, sourceDuration: length) != nil else { return nil }
        record(file, previous: previous, next: next, label: "Split Section", scope: .timeline)
        return cut
    }

    mutating func deleteSection(at time: Double, ripple: Bool, in state: WorkspaceState) async throws -> Double? {
        let file = try state.video()
        let length: Double
        if let known = lengths[file] { length = known }
        else { length = try await GradeEngine.videoInfo(file).duration; lengths[file] = length }
        let previous = try grade(for: file, in: state)
        var next = previous
        next.timeline.rippleDelete = ripple
        guard let section = next.timeline.segments(sourceDuration: length).first(where: { $0.start <= time && time < $0.end }),
              next.timeline.delete(segmentID: section.id, sourceDuration: length) else { return nil }
        record(file, previous: previous, next: next, label: section.isGap ? "Close Gap" : "Delete Section", scope: .timeline)
        return ripple ? min(section.start, next.timeline.duration(sourceDuration: length)) : nil
    }

    mutating func apply(_ direction: EditDirection, scope: EditScope?, through selection: UInt64?) throws {
        let target = selection.flatMap { number in history.entries.first(where: { $0.sequence == number })?.id }
        guard selection == nil || target != nil else { throw CLIError.usage("Choose an existing edit history sequence.") }
        let current = grades
        if let result = history.perform(direction, scope: scope, through: target, current: { current[$0] }) {
            grades.merge(result.grades) { _, new in new }
        }
    }

    @discardableResult
    private mutating func record(_ file: URL, previous: Grade, next: Grade, label: String, scope: EditScope) -> Bool {
        let recorded = history.record([.init(media: file, before: previous, after: next)], label: label, scope: scope)
        if recorded { grades[file] = next }
        return recorded
    }
}
