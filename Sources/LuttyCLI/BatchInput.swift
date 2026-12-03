import Foundation
import LuttyCore

enum BatchInput {
    static func paths(from value: String) throws -> [String] {
        let (data, base): (Data, URL)
        if value == "-" {
            data = FileHandle.standardInput.readDataToEndOfFile()
            base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        } else {
            let manifest = URL(fileURLWithPath: WorkspaceState.path(value))
            data = try Data(contentsOf: manifest)
            base = manifest.deletingLastPathComponent()
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CLIError.usage("The file manifest must use UTF-8.")
        }
        let entries: [String]
        if let jsonPaths = try? JSONDecoder().decode([String].self, from: data) {
            entries = jsonPaths
        } else if text.contains("\0") {
            entries = text.split(separator: "\0").map(String.init)
        } else {
            entries = text.split(whereSeparator: \.isNewline).map(String.init)
        }
        guard !entries.isEmpty, entries.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }) else {
            throw CLIError.usage("The batch manifest needs at least one nonempty media path.")
        }
        var seen: Set<String> = []
        return entries.compactMap { entry in
            let path = URL(fileURLWithPath: entry, relativeTo: base).standardizedFileURL.path
            return seen.insert(path).inserted ? path : nil
        }
    }

    static func jsonOption(_ command: Invocation, name: String) throws -> String? {
        let inline = command[name]
        guard let file = command[name + "-file"] else { return inline }
        guard inline == nil else {
            throw CLIError.usage("Use either --\(name) or --\(name)-file.")
        }
        return try String(contentsOfFile: WorkspaceState.path(file), encoding: .utf8)
    }
}
