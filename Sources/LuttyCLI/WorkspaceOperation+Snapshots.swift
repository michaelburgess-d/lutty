import Foundation
import LuttyCore
import LuttyProject

extension WorkspaceOperation {
    /// `edit snapshot list|create|restore|delete`: named copies of one file's edit.
    mutating func editSnapshots() throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let saved = state.snapshots(for: file)
        func reply(_ snapshots: [EditSnapshot]) -> [String: Any] {
            ["file": file, "snapshots": snapshots.map {
                ["name": $0.name, "created": $0.createdAt.formatted(.iso8601)]
            }]
        }
        if id == "edit snapshot list" { return (reply(saved), nil) }
        guard let name = command["name"] else { throw CLIError.usage("Provide --name.") }
        if id == "edit snapshot create" {
            let edit = ProjectWorkspaceBridge.libraryEdit(from: state.decision(file), preserving: nil)
            do {
                state.setSnapshots(try saved.adding(name, edit: edit), for: file)
            } catch {
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            }
            return (reply(state.snapshots(for: file)), state)
        }
        guard let snapshot = saved.named(name) else {
            throw CLIError.failed("E_INVALID", "This file has no snapshot called “\(name)”.")
        }
        if id == "edit snapshot delete" {
            state.setSnapshots(saved.filter { $0.id != snapshot.id }, for: file)
            return (reply(state.snapshots(for: file)), state)
        }
        let current = state.decision(file)
        var restored = ProjectWorkspaceBridge.decision(from: snapshot.edit)
        // Tweaks still on the restored sliders can be turned off, and aren't counted again by Normalise Source.
        restored.autoBiasSliderRecord = current.autoBiasSliderRecord
        // A snapshot doesn't hold where the Picture controls stood when Auto was turned on.
        if restored.auto == current.auto {
            restored.autoBiasBaseline = current.autoBiasBaseline
        } else if restored.auto != AutoMode.off.rawValue {
            restored.autoBiasBaseline = restored.picture ?? PictureAdjustments()
        }
        restored.lookLink = LinkedLooks.linkAfterRestoring(restored.lookGrade(), over: current.lookGrade())
        guard !WorkspaceHistory.decisionsEqual(current, restored) else {
            return (try json(restored), nil)
        }
        // A different cut can end before the playhead.
        let cut = current.timeline ?? TimelineEdits()
        var restoredCut = restored.timeline ?? TimelineEdits()
        restoredCut.rippleDelete = cut.rippleDelete
        if file == state.current, cut != restoredCut {
            state.transport.time = 0
            state.transport.playing = false
        }
        state.decisions[file] = restored
        return (try json(restored), state)
    }
}
