import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

/// Shared locations for Lutty projects, agent drafts, state files, and isolated test Trash.
public enum ProjectFolders: Sendable {
    public static let defaultProjectsFolderName = "Lutty Projects"
    public static let draftsFolderName = "Drafts"

    /// Default folder where saved `.luttyproj` packages live: `~/Documents/Lutty Projects/`,
    /// or `LUTTY_PROJECTS_DIR` when set by tests or scenarios.
    public static func defaultProjectsDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let path = nonEmptyEnv("LUTTY_PROJECTS_DIR", in: environment) {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Documents", directoryHint: .isDirectory)
        return docs.appending(path: defaultProjectsFolderName, directoryHint: .isDirectory).standardizedFileURL
    }

    /// Folder where agent drafts wait for review: `<defaultProjectsDirectory>/Drafts/`.
    public static func draftsDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        defaultProjectsDirectory(environment: environment)
            .appending(path: draftsFolderName, directoryHint: .isDirectory).standardizedFileURL
    }

    /// Cache folder for small draft preview pictures (`~/Library/Caches/Lutty/Drafts/` or `<LUTTY_CACHE_DIR>/Drafts/`).
    public static func draftPictureCacheDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base = nonEmptyEnv("LUTTY_CACHE_DIR", in: environment).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.cachesDirectory.appending(path: "Lutty", directoryHint: .isDirectory)
        return base.appending(path: draftsFolderName, directoryHint: .isDirectory).standardizedFileURL
    }

    /// App-global state directory (`~/Library/Application Support/Lutty/`), or `LUTTY_STATE_DIR` when set.
    public static func stateDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = nonEmptyEnv("LUTTY_STATE_DIR", in: environment) {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return URL.applicationSupportDirectory.appending(path: "Lutty", directoryHint: .isDirectory).standardizedFileURL
    }

    /// Returns `true` when `packageURL` is a direct child of the Drafts folder.
    public static func isInDraftsDirectory(
        _ packageURL: URL,
        draftsDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let root = (draftsDirectory ?? Self.draftsDirectory(environment: environment)).standardizedFileURL
        return LibraryPathKey.normalizedFolderPath(packageURL.standardizedFileURL.deletingLastPathComponent().path)
            == LibraryPathKey.normalizedFolderPath(root.path)
    }

    /// Trash mover honouring `LUTTY_TRASH_DIR` in tests and CLI scenarios so they never touch the real Trash.
    public static func defaultTrashOperation(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScratchProjectManager.TrashOperation {
        guard let path = nonEmptyEnv("LUTTY_TRASH_DIR", in: environment) else { return ScratchProjectManager.systemTrash }
        let trashRoot = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return { url in
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: trashRoot)
            let target = uniquePackageURL(stem: url.deletingPathExtension().lastPathComponent, in: trashRoot).url
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    /// Strips path separators and unsafe leading/trailing dots from a project package stem.
    public static func sanitisedPackageStem(_ name: String, fallback: String = "Untitled Project") -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(120))
    }

    /// Picks `<stem>.luttyproj` inside `directory`, or `<stem> 2.luttyproj`, `<stem> 3.luttyproj`, … if taken.
    public static func uniquePackageURL(stem: String, in directory: URL) -> (url: URL, didCollide: Bool) {
        let safeStem = sanitisedPackageStem(stem)
        let folder = directory.standardizedFileURL
        let ext = ProjectPackageLayout.fileExtension
        let first = folder.appending(path: "\(safeStem).\(ext)", directoryHint: .isDirectory).standardizedFileURL
        if FileStatIdentity.stat(at: first) == nil { return (first, false) }
        var suffix = 2
        while true {
            let candidate = folder.appending(path: "\(safeStem) \(suffix).\(ext)", directoryHint: .isDirectory).standardizedFileURL
            if FileStatIdentity.stat(at: candidate) == nil { return (candidate, true) }
            suffix += 1
        }
    }

    private static func nonEmptyEnv(_ key: String, in env: [String: String]) -> String? {
        let trimmed = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
