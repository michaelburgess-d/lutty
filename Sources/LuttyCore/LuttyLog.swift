import CryptoKit
import Foundation
import OSLog

/// Shared structured logging (`os.Logger`), privacy-preserving path redaction, and recent-entry
/// retrieval for diagnostic exports.
public enum LuttyLog: Sendable {
    public static let subsystem = "d.michaelburgess.lutty"

    public static let parse = Logger(subsystem: subsystem, category: "parse")
    public static let grade = Logger(subsystem: subsystem, category: "grade")
    public static let decode = Logger(subsystem: subsystem, category: "decode")
    public static let export = Logger(subsystem: subsystem, category: "export")
    public static let models = Logger(subsystem: subsystem, category: "models")
    public static let record = Logger(subsystem: subsystem, category: "record")
    public static let library = Logger(subsystem: subsystem, category: "library")
    public static let cache = Logger(subsystem: subsystem, category: "cache")
    public static let app = Logger(subsystem: subsystem, category: "app")

    /// Returns a privacy-safe representation of a filesystem URL: strips the user's home directory
    /// and intermediate directories, exposing only a safe basename (when not the username itself)
    /// paired with a stable 12-character SHA-256 hash of the standardized path.
    public static func redactedPath(_ url: URL) -> String {
        redactedPath(url.path)
    }

    /// Returns a privacy-safe representation of a filesystem path without leaking `/Users/<name>`
    /// or personal directory structure.
    public static func redactedPath(_ path: String, homeDirectory: String? = nil) -> String {
        guard !path.isEmpty else { return "" }
        let home = normalizedDirectory(homeDirectory ?? NSHomeDirectory())
        let expanded: String
        if path == "~" {
            expanded = home
        } else if path.hasPrefix("~/") {
            expanded = home + String(path.dropFirst())
        } else {
            expanded = path
        }
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let hash = shortHash(standardized)

        let components = URL(fileURLWithPath: standardized).pathComponents
        let isUsersRoot = components.count == 3 && components[0] == "/" && components[1] == "Users"
        if (home != "/" && standardized == home) || isUsersRoot {
            return "~#\(hash)"
        }

        let isInsideHome = home != "/" && standardized.hasPrefix(home + "/")
        let isInsideUsers = components.count > 3 && components[0] == "/" && components[1] == "Users"
        if isInsideHome || isInsideUsers {
            let basename = (standardized as NSString).lastPathComponent
            return "~/…/\(basename)#\(hash)"
        }

        if standardized == "/" {
            return "/#\(hash)"
        }

        let basename = (standardized as NSString).lastPathComponent
        return "\(basename)#\(hash)"
    }

    /// Scrubs `/Users/<name>` and the active home directory from free-form diagnostic text so
    /// exported log lines never expose local usernames.
    public static func redactPaths(in text: String, homeDirectory: String? = nil) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        let home = normalizedDirectory(homeDirectory ?? NSHomeDirectory())
        if home != "/", !home.isEmpty {
            result = replacePathPrefix(home, with: "~", in: result)
        }
        result = replaceUsersSegments(in: result)
        return result
    }

    /// Reads up to the most recent `limit` log entries recorded by this process for `subsystem`,
    /// scrubbing any user home paths. Returns an empty array if `OSLogStore` is unavailable.
    public static func recentEntries(
        limit: Int = 200,
        subsystem: String = subsystem
    ) -> [String] {
        guard limit > 0 else { return [] }
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let predicate = NSPredicate(format: "subsystem == %@", subsystem)
            let entries = try store.getEntries(with: [], at: nil, matching: predicate)
            var ring: [String] = []
            ring.reserveCapacity(min(limit, 256))
            var writeIndex = 0
            var filled = false
            for entry in entries {
                guard let logEntry = entry as? OSLogEntryLog else { continue }
                let line = formatEntry(
                    date: logEntry.date,
                    category: logEntry.category,
                    level: logEntry.level,
                    message: logEntry.composedMessage
                )
                if ring.count < limit {
                    ring.append(line)
                } else {
                    ring[writeIndex] = line
                    writeIndex = (writeIndex + 1) % limit
                    filled = true
                }
            }
            if filled && writeIndex > 0 {
                return Array(ring[writeIndex...]) + Array(ring[..<writeIndex])
            }
            return ring
        } catch {
            return []
        }
    }

    /// Formats a single log entry into a single-line redacted string for debug exports.
    public static func formatEntry(
        date: Date,
        category: String,
        level: OSLogEntryLog.Level,
        message: String,
        homeDirectory: String? = nil
    ) -> String {
        let timestamp = date.ISO8601Format()
        let sanitized = redactPaths(in: message, homeDirectory: homeDirectory)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return "\(timestamp) [\(category)] [\(levelLabel(level))] \(sanitized)"
    }

    private static func levelLabel(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .undefined: "default"
        @unknown default: "default"
        }
    }

    private static func shortHash(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    private static func normalizedDirectory(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    private static func replacePathPrefix(_ prefix: String, with replacement: String, in text: String) -> String {
        var output = ""
        var index = text.startIndex
        while let match = text.range(of: prefix, range: index..<text.endIndex) {
            let boundaryOK: Bool
            if match.upperBound == text.endIndex {
                boundaryOK = true
            } else {
                let next = text[match.upperBound]
                boundaryOK = next == "/" || isPathTerminator(next)
            }
            if boundaryOK {
                output.append(contentsOf: text[index..<match.lowerBound])
                output.append(replacement)
                index = match.upperBound
            } else {
                output.append(contentsOf: text[index..<match.upperBound])
                index = match.upperBound
            }
        }
        output.append(contentsOf: text[index..<text.endIndex])
        return output
    }

    private static func replaceUsersSegments(in text: String) -> String {
        let marker = "/Users/"
        var output = ""
        var index = text.startIndex
        while let match = text.range(of: marker, range: index..<text.endIndex) {
            var userEnd = match.upperBound
            while userEnd < text.endIndex {
                let ch = text[userEnd]
                if ch == "/" || isPathTerminator(ch) { break }
                userEnd = text.index(after: userEnd)
            }
            if userEnd > match.upperBound {
                output.append(contentsOf: text[index..<match.lowerBound])
                output.append("~")
                index = userEnd
            } else {
                output.append(contentsOf: text[index..<match.upperBound])
                index = match.upperBound
            }
        }
        output.append(contentsOf: text[index..<text.endIndex])
        return output
    }

    private static func isPathTerminator(_ ch: Character) -> Bool {
        ch.isWhitespace || ch == "\"" || ch == "'" || ch == ")" || ch == "]" || ch == "}"
            || ch == ">" || ch == "," || ch == ";" || ch == ":"
    }
}
