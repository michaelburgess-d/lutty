import Foundation
import LuttyCore

enum PictureCommands {
    static func run(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        let id = command.command.id
        if id == "picture show" {
            let file = try state.item(command["file"])
            return (["file": file, "picture": try json(state.decision(file).picture ?? PictureAdjustments())], nil)
        }

        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let changes: [String: Any]
        if id == "picture set" {
            let data = Data(command.arguments[0].utf8)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Picture settings must be a JSON object.")
            }
            // Validate even when the selected scope currently has no items.
            _ = try EditRecipe.updatingPicture(PictureAdjustments(), with: object)
            changes = object
        } else {
            changes = [:]
        }

        let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
        let dryRun = command["dry-run"] != nil
        var next = state
        var updated = false
        var rows: [[String: Any]] = []
        rows.reserveCapacity(files.count)
        for file in files {
            var decision = state.decision(file)
            let original = decision.picture ?? PictureAdjustments()
            let picture = id == "picture reset" ? PictureAdjustments() : try EditRecipe.updatingPicture(original, with: changes)
            if picture != original {
                decision.picture = picture == PictureAdjustments() ? nil : picture
                next.decisions[file] = decision
                updated = true
            }
            rows.append(["file": file, "picture": try json(picture)])
        }
        return (["files": files, "edits": rows, "dryRun": dryRun], updated && !dryRun ? next : nil)
    }
}
