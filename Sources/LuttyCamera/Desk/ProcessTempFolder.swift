import Darwin
import Foundation
import os

/// Per-process temporary folders for simulated and pretend cameras, cleaned up on normal exit and when a later process
/// finds leftover folders from processes that no longer exist.
public enum ProcessTempFolder {
    public static let simulatedCameraPrefix = "lutty-simulated-camera-"
    public static let pretendCameraPrefix = "LuttyPretendCamera-"
    public static let stalePrefixes = [simulatedCameraPrefix, pretendCameraPrefix]

    private struct State: Sendable {
        var folders: [String: URL] = [:]
        var ownedPaths: Set<String> = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let installedExit: Void = {
        atexit {
            ProcessTempFolder.removeOwned()
        }
    }()

    /// Returns this process's folder for `prefix` inside `base`, creating it once, registering normal-exit removal,
    /// and cleaning up stale folders from dead processes in the same directory.
    public static func folder(prefix: String, in base: URL = FileManager.default.temporaryDirectory) -> URL {
        let basePath = base.standardizedFileURL.path(percentEncoded: false)
        let cacheKey = "\(basePath)\0\(prefix)"
        if let existing = state.withLock({ $0.folders[cacheKey] }) {
            return existing
        }
        cleanStale(in: base)
        let target = base.appending(path: "\(prefix)\(getpid())", directoryHint: .isDirectory)
        let path = normalizedPath(target.path(percentEncoded: false))
        var info = stat()
        if lstat(path, &info) != 0 {
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }
        if isRealDirectory(path) {
            _ = Self.installedExit
            state.withLock {
                $0.folders[cacheKey] = target
                $0.ownedPaths.insert(path)
            }
        }
        return target
    }

    /// Parses a plain positive decimal PID after one of `prefixes`, rejecting zero, signs, leading zeros and garbage.
    static func parsePID(of name: String, prefixes: [String] = stalePrefixes) -> pid_t? {
        for prefix in prefixes where name.hasPrefix(prefix) {
            let suffix = name.dropFirst(prefix.count)
            guard !suffix.isEmpty, suffix.first != "0",
                  suffix.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                  let value = pid_t(suffix), value > 0 else { return nil }
            return value
        }
        return nil
    }

    /// True only when `kill(pid, 0)` reports `ESRCH`. Both `0` and `EPERM` mean the process is alive.
    static func isProcessGone(_ pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid() else { return false }
        errno = 0
        if Darwin.kill(pid, 0) == 0 { return false }
        return errno == ESRCH
    }

    /// Strips trailing slashes (keeping `"/"`) so POSIX `lstat` never follows a symlink via a trailing slash.
    private static func normalizedPath(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// True only for an actual directory (never follows a symbolic link).
    static func isRealDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(normalizedPath(path), &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Removes real directories in `base` matching `prefixes` whose owning process no longer exists.
    static func cleanStale(in base: URL, prefixes: [String] = stalePrefixes,
                           isGone: (pid_t) -> Bool = isProcessGone) {
        let basePath = base.path(percentEncoded: false)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: basePath) else { return }
        let currentPID = getpid()
        for name in names {
            guard let pid = parsePID(of: name, prefixes: prefixes), pid != currentPID, isGone(pid) else { continue }
            let path = normalizedPath(base.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false))
            guard isRealDirectory(path) else { continue }
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private static func removeOwned() {
        let paths = state.withLock { state -> [String] in
            let list = Array(state.ownedPaths)
            state.ownedPaths.removeAll()
            state.folders.removeAll()
            return list
        }
        for path in paths where isRealDirectory(path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
