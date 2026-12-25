import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject

extension WorkspaceOperation {
    /// `media copy list|create|rename|delete`: second versions of a file, each with an edit of its own. The `file` of a copy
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
            let from = try state.item(command["file"])
            let startingDecision: Decision
            let suggestedName: String?
            if let snapshotName = command["from-snapshot"] {
                guard let snapshot = state.snapshots(for: from).named(snapshotName) else {
                    throw CLIError.failed("E_INVALID", "This file has no snapshot called “\(snapshotName)”.")
                }
                let restoreCommand = try Invocation(
                    Command.byID["edit snapshot restore"]!,
                    tokens: ["--name", snapshot.name, "--file", from][...]
                )
                var restoreOp = WorkspaceOperation(command: restoreCommand, state: state)
                _ = try restoreOp.editSnapshots()
                startingDecision = restoreOp.state.decision(from)
                suggestedName = snapshot.name
            } else {
                startingDecision = state.decision(from)
                suggestedName = nil
            }
            let taken = copies.map(\.1.name)
            let copy: VirtualCopy
            do {
                if let explicit = command["name"] {
                    copy = try VirtualCopy(name: explicit, taken: taken)
                } else if let suggestedName, let fromSnapshot = try? VirtualCopy(name: suggestedName, taken: taken) {
                    copy = fromSnapshot
                } else {
                    copy = try VirtualCopy(name: VirtualCopy.freeName(taken: taken), taken: taken)
                }
            } catch {
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            }
            let path = VirtualCopyKey.path(copying: file, id: UUID())
            state.decisions[path] = startingDecision
            // A copy starts unlinked, or changing its look would change the original's too.
            state.decisions[path]?.lookLink = nil
            if let defaults = state.inheritedDefaults?[from] { state.inheritedDefaults?[path] = defaults }
            state.virtualCopies = (state.virtualCopies ?? [:]).merging([path: copy]) { $1 }
            state.showVirtualCopies()
            return (reply(), state)
        }
        guard let name = command["name"] else { throw CLIError.usage("Provide --name.") }
        guard let found = copies.first(where: { $0.1.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw CLIError.failed("E_INVALID", "This file has no copy called “\(name)”.")
        }
        if id == "media copy rename" {
            guard let newName = command["to"] else { throw CLIError.usage("Provide --to.") }
            var copy = found.1
            let taken = copies.filter { $0.0 != found.0 }.map(\.1.name)
            do {
                try copy.rename(newName, taken: taken)
            } catch {
                throw CLIError.failed("E_INVALID", error.localizedDescription)
            }
            guard copy.name != found.1.name else { return (reply(), nil) }
            state.virtualCopies?[found.0] = copy
            VirtualCopyNames.set(copy.name, for: found.0)
            return (reply(), state)
        }
        AdditionalCommands.forget(found.0, in: &state)
        return (reply(), state)
    }
}

extension WorkspaceState {
    /// Whether the workspace lists `file` or keeps any work for it or its virtual copies.
    func hasReference(to file: String) -> Bool {
        let matches: (String) -> Bool = { VirtualCopyKey.sourcePath(of: $0) == file }
        return files.contains(where: matches)
            || decisions.keys.contains(where: matches)
            || inheritedDefaults?.keys.contains(where: matches) == true
            || momentsByFile?.keys.contains(where: matches) == true
            || enhanceByFile?.keys.contains(where: matches) == true
            || marks?.keys.contains(where: matches) == true
            || postNotes?.keys.contains(where: matches) == true
            || editSnapshots?.keys.contains(where: matches) == true
            || virtualCopies?.keys.contains(where: matches) == true
    }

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
