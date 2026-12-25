import Foundation
import LuttyCore
import LuttyProject

extension WorkspaceOperation {
    /// `media copy list|create|delete`: second versions of a file, each with an edit of its own. The `file` of a copy
    /// goes wherever another command takes a file of the project.
    mutating func virtualCopies() throws -> (Any, WorkspaceState?) {
        guard state.isProject else { throw CLIError.usage("Virtual copies need a project. Add --project PATH.") }
        let file = VirtualCopyKey.sourcePath(of: try state.item(command["file"]))
        func reply() -> [String: Any] {
            ["file": file, "copies": state.virtualCopyPaths(of: file).map { path in
                let copy = state.virtualCopies?[path]
                return ["file": path, "name": copy?.name ?? "", "created": copy?.createdAt.formatted(.iso8601) ?? ""]
            }]
        }
        if id == "media copy list" { return (reply(), nil) }
        let copies = state.virtualCopyPaths(of: file).compactMap { path in state.virtualCopies?[path].map { (path, $0) } }
        if id == "media copy create" {
            let taken = copies.map(\.1.name)
            let copy: VirtualCopy
            do {
                copy = try VirtualCopy(name: command["name"] ?? VirtualCopy.freeName(taken: taken), taken: taken)
            } catch {
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            }
            let from = try state.item(command["file"])
            let path = VirtualCopyKey.path(copying: file, id: UUID())
            var decision = state.decision(from)
            decision.file = path
            state.decisions[path] = decision
            if let defaults = state.inheritedDefaults?[from] { state.inheritedDefaults?[path] = defaults }
            state.virtualCopies = (state.virtualCopies ?? [:]).merging([path: copy]) { $1 }
            state.showVirtualCopies()
            return (reply(), state)
        }
        guard let name = command["name"] else { throw CLIError.usage("Provide --name.") }
        guard let found = copies.first(where: { $0.1.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw CLIError.failed("E_INVALID", "This file has no copy called “\(name)”.")
        }
        AdditionalCommands.forget(found.0, in: &state)
        return (reply(), state)
    }
}

extension WorkspaceState {
    /// The copies of `file`, oldest first.
    func virtualCopyPaths(of file: String) -> [String] {
        (virtualCopies ?? [:]).filter { VirtualCopyKey.sourcePath(of: $0.key) == file }
            .sorted { ($0.value.createdAt, $0.value.name) < ($1.value.createdAt, $1.value.name) }.map(\.key)
    }

    /// Lists each copy after its file. The copies of a file that isn't in the project stay saved and aren't listed.
    mutating func showVirtualCopies() {
        guard let copies = virtualCopies, !copies.isEmpty else { return }
        for (path, copy) in copies { VirtualCopyNames.set(copy.name, for: path) }
        let bySource = Dictionary(grouping: copies.sorted {
            ($0.value.createdAt, $0.value.name) < ($1.value.createdAt, $1.value.name)
        }.map(\.key), by: VirtualCopyKey.sourcePath)
        files = files.filter { copies[$0] == nil }.flatMap { [$0] + (bySource[$0] ?? []) }
    }
}
