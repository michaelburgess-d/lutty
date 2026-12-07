import Foundation

/// Shared free-disk-space helper that stops at mount-point boundaries so an unmounted volume path
/// (such as `/Volumes/<Drive>/...`) never walks up to `/` and misreports boot-disk capacity.
public enum VolumeSpace: Sendable {
    /// Directories whose immediate children represent independent volume mount points on macOS.
    package static let defaultMountParents: [String] = ["/Volumes", "/System/Volumes"]

    /// True when `url` targets a path under a mount parent (such as `/Volumes/<Drive>`) whose mount
    /// point is not currently present on disk.
    public static func isUnmountedVolumePath(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        isUnmountedVolumePath(
            url,
            mountParents: defaultMountParents,
            fileExists: { fileManager.fileExists(atPath: $0) },
            symlinkDestination: { try? fileManager.destinationOfSymbolicLink(atPath: $0) }
        )
    }

    /// Available bytes on the volume that holds `url`, or its nearest existing ancestor on the same
    /// volume. Returns `nil` when `url` lies on an unmounted volume or capacity cannot be read.
    /// Pass `includePurgeable: false` when conservative non-purgeable free space is required
    /// (for example, live capture headroom and out-of-space diagnostics).
    public static func availableBytes(
        for url: URL,
        includePurgeable: Bool = true,
        fileManager: FileManager = .default
    ) -> Int64? {
        guard let ancestor = nearestExistingAncestor(
            for: url,
            mountParents: defaultMountParents,
            fileExists: { fileManager.fileExists(atPath: $0) },
            symlinkDestination: { try? fileManager.destinationOfSymbolicLink(atPath: $0) }
        ) else {
            return nil
        }
        return volumeCapacity(at: ancestor, includePurgeable: includePurgeable)
    }

    package static func isUnmountedVolumePath(
        _ url: URL,
        mountParents: [String],
        fileExists: (String) -> Bool,
        symlinkDestination: (String) -> String? = { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) }
    ) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL.path
        if isMissingMountChild(standardized, mountParents: mountParents, fileExists: fileExists) {
            return true
        }
        let resolved = resolveFollowingDanglingSymlinks(
            url.resolvingSymlinksInPath().standardizedFileURL,
            symlinkDestination: symlinkDestination
        ).path
        if resolved != standardized,
           isMissingMountChild(resolved, mountParents: mountParents, fileExists: fileExists) {
            return true
        }
        return false
    }

    package static func nearestExistingAncestor(
        for url: URL,
        mountParents: [String] = defaultMountParents,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        symlinkDestination: (String) -> String? = { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) }
    ) -> URL? {
        guard url.isFileURL else { return nil }
        guard !isUnmountedVolumePath(
            url,
            mountParents: mountParents,
            fileExists: fileExists,
            symlinkDestination: symlinkDestination
        ) else {
            return nil
        }
        let normalizedMountParents = Set(mountParents.map(normalizeMountParent))
        var candidate = resolveFollowingDanglingSymlinks(
            url.resolvingSymlinksInPath().standardizedFileURL,
            symlinkDestination: symlinkDestination
        )
        while !fileExists(candidate.path) {
            let parent = candidate.deletingLastPathComponent().standardizedFileURL
            if parent.path == candidate.path { return nil }
            if normalizedMountParents.contains(parent.path) { return nil }
            candidate = parent
        }
        return candidate
    }

    private static func resolveFollowingDanglingSymlinks(
        _ url: URL,
        symlinkDestination: (String) -> String?
    ) -> URL {
        var current = url.standardizedFileURL
        for _ in 0..<8 {
            guard let destination = symlinkDestination(current.path) else { break }
            if destination.hasPrefix("/") {
                current = URL(fileURLWithPath: destination).standardizedFileURL
            } else {
                current = current.deletingLastPathComponent()
                    .appendingPathComponent(destination)
                    .standardizedFileURL
            }
        }
        return current
    }

    private static func isMissingMountChild(
        _ path: String,
        mountParents: [String],
        fileExists: (String) -> Bool
    ) -> Bool {
        for rawParent in mountParents {
            let mountParent = normalizeMountParent(rawParent)
            let prefix = mountParent == "/" ? "/" : mountParent + "/"
            guard path.hasPrefix(prefix) else { continue }
            let remainder = path.dropFirst(prefix.count)
            guard !remainder.isEmpty else { continue }
            guard let volumeName = remainder.split(
                separator: "/",
                maxSplits: 1,
                omittingEmptySubsequences: true
            ).first, !volumeName.isEmpty else { continue }
            let mountPoint = prefix + volumeName
            if !fileExists(mountPoint) {
                return true
            }
        }
        return false
    }

    private static func normalizeMountParent(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1, standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    private static func volumeCapacity(at url: URL, includePurgeable: Bool) -> Int64? {
        let keys: Set<URLResourceKey> = includePurgeable
            ? [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            : [.volumeAvailableCapacityKey]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return nil
        }
        let standard = values.volumeAvailableCapacity.map(Int64.init)
        guard includePurgeable else {
            return standard
        }
        let important = values.volumeAvailableCapacityForImportantUsage
        if let important, important > 0 {
            return important
        }
        if let standard {
            return standard
        }
        return important
    }
}
