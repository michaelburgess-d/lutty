import Darwin
import Foundation

/// Allocate names against both the current queue and the destination filesystem.
public struct ExportNames {
    private var reserved: Set<String> = []
    private var nextSuffix: [String: Int] = [:]
    private var directories: [String: (path: String, caseSensitive: Bool)] = [:]

    public init(reserving outputs: [URL] = []) {
        for output in outputs {
            let key = key(for: output)
            reserved.insert(key)
        }
    }

    private mutating func key(for url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        let directory: (path: String, caseSensitive: Bool)
        if let cached = directories[parent.path] {
            directory = cached
        } else {
            // A dry run can target a directory that does not exist yet.
            var ancestor = parent.standardizedFileURL
            var missingComponents: [String] = []
            while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
                missingComponents.append(ancestor.lastPathComponent)
                ancestor.deleteLastPathComponent()
            }
            let values = try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            var resolved = ancestor.resolvingSymlinksInPath()
            for component in missingComponents.reversed() {
                resolved.appendPathComponent(component, isDirectory: true)
            }
            directory = (resolved.path, values?.volumeSupportsCaseSensitiveNames ?? false)
            directories[parent.path] = directory
        }
        let path = directory.path + "/" + url.lastPathComponent
        return directory.caseSensitive ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    public mutating func allocate(_ original: URL, overwritingExisting: Bool = false) -> URL {
        let baseKey = key(for: original)
        var suffix = nextSuffix[baseKey] ?? 0
        let parent = original.deletingLastPathComponent()
        let stem = original.deletingPathExtension().lastPathComponent
        while true {
            let candidate = suffix == 0 ? original : parent.appending(path: "\(stem)-\(suffix).\(original.pathExtension)")
            let key = suffix == 0 ? baseKey : key(for: candidate)
            suffix += 1
            var info = stat()
            if !reserved.contains(key), overwritingExisting || lstat(candidate.path, &info) != 0 {
                reserved.insert(key)
                nextSuffix[baseKey] = suffix
                return candidate
            }
        }
    }

    /// Zero-padded prefix for ordered carousel outputs (`01_`, `02_`, …, or 3+ digits when `total >= 100`).
    public static func numberedPrefix(index: Int, total: Int) -> String {
        let clampedIndex = max(1, index)
        let width = max(2, String(max(clampedIndex, total)).count)
        return String(format: "%0\(width)d_", locale: Locale(identifier: "en_US_POSIX"), clampedIndex)
    }

    /// Allocates a collision-safe numbered filename (`01_<stem>.<ext>`, `02_<stem>.<ext>`, …) inside `directory`.
    public mutating func allocateNumbered(in directory: URL, index: Int, total: Int, stem: String, ext: String) -> URL {
        let prefix = Self.numberedPrefix(index: index, total: total)
        return allocate(directory.appending(path: "\(prefix)\(stem).\(ext)"))
    }

    /// Allocates a unique non-existing directory URL (`foo`, `foo-1`, `foo-2`, …), preserving case-insensitive and
    /// filesystem collision safety.
    public mutating func allocateDirectory(_ original: URL) -> URL {
        let normalized = URL(fileURLWithPath: original.standardizedFileURL.path, isDirectory: false)
        let baseKey = key(for: normalized)
        var suffix = nextSuffix[baseKey] ?? 0
        let parent = normalized.deletingLastPathComponent()
        let name = normalized.lastPathComponent
        while true {
            let candidate = suffix == 0 ? normalized : parent.appending(path: "\(name)-\(suffix)")
            let candidateKey = suffix == 0 ? baseKey : key(for: candidate)
            suffix += 1
            var info = stat()
            if !reserved.contains(candidateKey), lstat(candidate.path, &info) != 0 {
                reserved.insert(candidateKey)
                nextSuffix[baseKey] = suffix
                return URL(fileURLWithPath: candidate.path, isDirectory: true)
            }
        }
    }
}
