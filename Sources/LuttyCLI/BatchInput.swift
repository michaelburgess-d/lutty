import Foundation
import LuttyCore

enum BatchInput {
    private static let manifestByteLimit = 16 * 1024 * 1024
    private static let jsonOptionByteLimit = 4 * 1024 * 1024
    private static let readChunkSize = 64 * 1024

    static func paths(from value: String) throws -> [String] {
        let (data, base): (Data, URL)
        let limitMessage = "The file manifest must be 16 MiB or smaller."
        if value == "-" {
            data = try readBounded(from: FileHandle.standardInput, limit: manifestByteLimit, message: limitMessage)
            base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        } else {
            let manifest = URL(fileURLWithPath: WorkspaceState.path(value))
            data = try readBounded(from: manifest, limit: manifestByteLimit, message: limitMessage)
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
        let url = URL(fileURLWithPath: WorkspaceState.path(file))
        let data = try readBounded(from: url, limit: jsonOptionByteLimit,
                                   message: "--\(name)-file must be 4 MiB or smaller.")
        guard let text = String(data: data, encoding: .utf8) else {
            throw CLIError.usage("--\(name)-file must use UTF-8.")
        }
        return text
    }

    private static func readBounded(from url: URL, limit: Int, message: String) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try readBounded(from: handle, limit: limit, message: message)
    }

    private static func readBounded(from handle: FileHandle, limit: Int, message: String) throws -> Data {
        var data = Data()
        while data.count <= limit {
            let remaining = limit + 1 - data.count
            guard let chunk = try handle.read(upToCount: min(remaining, readChunkSize)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= limit else {
            throw CLIError.usage(message)
        }
        return data
    }
}
