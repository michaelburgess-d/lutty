import Darwin
import Foundation
import LuttyCore

enum BatchInput {
    static func paths(from value: String) throws -> [String] {
        try paths(from: value, interruptible: false, deduplicate: true)
    }

    static func paths(from value: String, interruptible: Bool, deduplicate: Bool = true) throws -> [String] {
        let (data, base): (Data, URL)
        let limitMessage = "The file manifest must be 16 MiB or smaller."
        if value == "-" {
            data = try readBounded(from: FileHandle.standardInput, limit: BoundedInput.manifestByteLimit, message: limitMessage,
                                   interruptible: interruptible)
            base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        } else {
            let manifest = URL(fileURLWithPath: WorkspaceState.path(value))
            data = try readBounded(from: manifest, limit: BoundedInput.manifestByteLimit, message: limitMessage)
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
        if !deduplicate {
            return entries.map { URL(fileURLWithPath: $0, relativeTo: base).standardizedFileURL.path }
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
        let data = try readBounded(from: url, limit: BoundedInput.jsonOptionByteLimit,
                                   message: "--\(name)-file must be 4 MiB or smaller.")
        guard let text = String(data: data, encoding: .utf8) else {
            throw CLIError.usage("--\(name)-file must use UTF-8.")
        }
        return text
    }

    private static func readBounded(from url: URL, limit: Int, message: String) throws -> Data {
        do {
            return try BoundedInput.readRegularFile(url, limit: limit, limitMessage: message)
        } catch let invalid as BoundedInput.Invalid {
            throw CLIError.usage(invalid.message)
        }
    }

    private static func readBounded(from handle: FileHandle, limit: Int, message: String,
                                    interruptible: Bool = false) throws -> Data {
        var data = Data()
        while data.count <= limit {
            let remaining = limit + 1 - data.count
            let count = min(remaining, BoundedInput.chunkSize)
            let chunk = if interruptible { try readAvailable(from: handle.fileDescriptor, count: count) }
                else { try handle.read(upToCount: count) ?? Data() }
            guard !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= limit else {
            throw CLIError.usage(message)
        }
        return data
    }

    /// Poll a streamed Unify manifest so an idle producer cannot prevent signal cancellation.
    private static func readAvailable(from descriptor: Int32, count: Int) throws -> Data {
        var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while true {
            try Task.checkCancellation()
            let result = poll(&ready, 1, 50)
            if result == 0 { continue }
            if result < 0 {
                let code = errno
                if code == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            var chunk = Data(count: count)
            let length = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, count) }
            if length >= 0 { return chunk.prefix(length) }
            let code = errno
            if code != EINTR && code != EAGAIN { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
    }
}
