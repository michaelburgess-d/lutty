import Darwin
import Foundation
import LuttyFoundation
import LuttyCore
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Which resolution tier located a media file or folder reference when opening a `.luttyproj` package.
public enum ProjectResolutionTier: String, Codable, Equatable, Sendable {
    case packageRelative
    case siblingRelative
    case bookmark
    case absolute
    case missing
}

/// Resolution outcome for a single `ProjectMediaRef` inside a `.luttyproj` package.
public struct ResolvedMediaRef: Equatable, Sendable {
    public let ref: ProjectMediaRef
    public let resolvedURL: URL?
    public let tier: ProjectResolutionTier
    public let didRelocate: Bool
    public let updatedRef: ProjectMediaRef

    public init(
        ref: ProjectMediaRef,
        resolvedURL: URL?,
        tier: ProjectResolutionTier,
        didRelocate: Bool,
        updatedRef: ProjectMediaRef
    ) {
        self.ref = ref
        self.resolvedURL = resolvedURL
        self.tier = tier
        self.didRelocate = didRelocate
        self.updatedRef = updatedRef
    }
}

/// Resilient multi-tier path builder and resolver for media files and linked folders in `.luttyproj` packages.
public struct ProjectPathResolver: Sendable {
    private static let maxParentHops = 4

    public init() {}

    /// Builds a `ProjectMediaRef` for `url`, computing package-relative or sibling-relative paths,
    /// an optional minimal macOS bookmark, and a stat-based file fingerprint.
    public static func makeMediaRef(
        for url: URL,
        packageURL: URL?,
        id: UUID = UUID(),
        roleHint: String? = nil,
        createBookmark: Bool = true
    ) -> ProjectMediaRef {
        let standardized = url.standardizedFileURL
        let absolutePath = LibraryPathKey.normalizedFilePath(standardized.path)

        var packageRelativePath: String?
        var siblingRelativePath: String?
        if let packageURL {
            let standardizedPackage = packageURL.standardizedFileURL
            if let pkgRel = relativePath(from: standardizedPackage, to: standardized),
               isSafePackageRelativePath(pkgRel) {
                packageRelativePath = pkgRel
            } else {
                siblingRelativePath = relativePath(
                    from: standardizedPackage.deletingLastPathComponent(),
                    to: standardized
                )
            }
        }

        let bookmarkData: Data? = createBookmark
            ? (try? standardized.bookmarkData(options: .minimalBookmark))
            : nil
        let fingerprint = UnifyFileFingerprint.resolved(standardized)

        return ProjectMediaRef(
            id: id,
            packageRelativePath: packageRelativePath,
            siblingRelativePath: siblingRelativePath,
            absolutePath: absolutePath,
            bookmarkData: bookmarkData,
            fingerprint: fingerprint,
            roleHint: roleHint
        )
    }

    /// `makeMediaRef` for many files. Creating the bookmarks takes nearly all the time, and overlaps only partly.
    public static func makeMediaRefs(for urls: [URL], packageURL: URL?) -> [ProjectMediaRef] {
        concurrentMap(urls, width: 4) { makeMediaRef(for: $0, packageURL: packageURL) }
    }

    /// Builds a `ProjectFolderRef` for `folderURL`, computing a sibling-relative path and optional bookmark.
    public static func makeFolderRef(
        for folderURL: URL,
        packageURL: URL?,
        includeSubfolders: Bool = false,
        createBookmark: Bool = true
    ) -> ProjectFolderRef {
        let standardized = folderURL.standardizedFileURL
        let absolutePath = LibraryPathKey.normalizedFolderPath(standardized.path)
        let siblingRelativePath = packageURL.flatMap {
            relativePath(from: $0.standardizedFileURL.deletingLastPathComponent(), to: standardized)
        }
        let bookmarkData: Data? = createBookmark
            ? (try? standardized.bookmarkData(options: .minimalBookmark))
            : nil

        return ProjectFolderRef(
            absolutePath: absolutePath,
            siblingRelativePath: siblingRelativePath,
            bookmarkData: bookmarkData,
            includeSubfolders: includeSubfolders
        )
    }

    /// Computes a clean POSIX relative path from `baseDirectory` to `targetURL` using standardized path
    /// components (for example `"../Footage/IMG_001.ARW"` or `"media/IMG_001.ARW"`).
    /// Returns `nil` when the paths have unrelated roots, lie on different volumes, or require more than
    /// 4 parent directory hops.
    public static func relativePath(from baseDirectory: URL, to targetURL: URL) -> String? {
        guard baseDirectory.isFileURL, targetURL.isFileURL else { return nil }
        let baseComponents = normalizedPathComponents(for: baseDirectory)
        let targetComponents = normalizedPathComponents(for: targetURL)
        guard !baseComponents.isEmpty, !targetComponents.isEmpty,
              baseComponents[0] == "/", targetComponents[0] == "/" else {
            return nil
        }

        let limit = min(baseComponents.count, targetComponents.count)
        var commonCount = 0
        while commonCount < limit && baseComponents[commonCount] == targetComponents[commonCount] {
            commonCount += 1
        }

        // Unrelated roots (only "/" in common) or different volume mounts under /Volumes or /System/Volumes.
        guard commonCount > 1 else { return nil }
        if commonCount == 2 && baseComponents[1] == "Volumes" {
            return nil
        }
        if commonCount == 3 && baseComponents[1] == "System" && baseComponents[2] == "Volumes" {
            return nil
        }

        let parentHops = baseComponents.count - commonCount
        guard parentHops <= maxParentHops else { return nil }

        let remainingTarget = targetComponents.dropFirst(commonCount)
        if parentHops == 0 && remainingTarget.isEmpty {
            return "."
        }
        let parts = Array(repeating: "..", count: parentHops) + Array(remainingTarget)
        return parts.joined(separator: "/")
    }

    /// Returns `true` when `relativePath` is safe to resolve inside a `.luttyproj` package:
    /// non-empty, not starting with `/` or `~`, no NUL bytes, and no empty, `.`, or `..` path components.
    public static func isSafePackageRelativePath(_ relativePath: String) -> Bool {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasPrefix("~"),
              !relativePath.utf8.contains(0) else {
            return false
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        return true
    }

    /// Resolves `mediaRef` against `packageURL` using the canonical 5-tier priority:
    /// 1. `packageRelativePath` inside `packageURL` (rejecting unsafe paths and symlink escapes)
    /// 2. `siblingRelativePath` relative to `packageURL.deletingLastPathComponent()`
    /// 3. `bookmarkData` (non-interactive, without mounting)
    /// 4. `absolutePath` (skipping unmounted volumes)
    /// 5. `.missing`
    public static func resolve(
        mediaRef: ProjectMediaRef,
        packageURL: URL,
        checkSymlinkEscape: Bool = true
    ) -> ResolvedMediaRef {
        let standardizedPackage = packageURL.standardizedFileURL

        // Tier 1: package-relative path
        if let pkgRel = mediaRef.packageRelativePath {
            guard isSafePackageRelativePath(pkgRel) else {
                return ResolvedMediaRef(
                    ref: mediaRef,
                    resolvedURL: nil,
                    tier: .missing,
                    didRelocate: false,
                    updatedRef: mediaRef
                )
            }
            let candidate = standardizedPackage.appendingPathComponent(pkgRel).standardizedFileURL
            if FileStatIdentity.stat(at: candidate) != nil {
                if checkSymlinkEscape && !isContainedInsidePackage(candidate, packageURL: standardizedPackage) {
                    return ResolvedMediaRef(
                        ref: mediaRef,
                        resolvedURL: nil,
                        tier: .missing,
                        didRelocate: false,
                        updatedRef: mediaRef
                    )
                }
                if isRegularFile(at: candidate) {
                    return makeResolved(
                        ref: mediaRef,
                        resolvedURL: candidate,
                        tier: .packageRelative,
                        packageURL: standardizedPackage,
                        bookmarkWasStale: false
                    )
                }
            }
        }

        // Tier 2: sibling-relative path
        if let sibRel = mediaRef.siblingRelativePath,
           !sibRel.isEmpty,
           !sibRel.hasPrefix("/"),
           !sibRel.utf8.contains(0) {
            let candidate = standardizedPackage
                .deletingLastPathComponent()
                .appendingPathComponent(sibRel)
                .standardizedFileURL
            if !VolumeSpace.isUnmountedVolumePath(candidate), isRegularFile(at: candidate) {
                return makeResolved(
                    ref: mediaRef,
                    resolvedURL: candidate,
                    tier: .siblingRelative,
                    packageURL: standardizedPackage,
                    bookmarkWasStale: false
                )
            }
        }

        // Tier 3: macOS bookmark
        if let bookmarkData = mediaRef.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let candidate = resolved.standardizedFileURL
                if !VolumeSpace.isUnmountedVolumePath(candidate), isRegularFile(at: candidate) {
                    return makeResolved(
                        ref: mediaRef,
                        resolvedURL: candidate,
                        tier: .bookmark,
                        packageURL: standardizedPackage,
                        bookmarkWasStale: isStale
                    )
                }
            }
        }

        // Tier 4: absolute path fallback
        if !mediaRef.absolutePath.isEmpty {
            let candidate = URL(fileURLWithPath: mediaRef.absolutePath).standardizedFileURL
            if !VolumeSpace.isUnmountedVolumePath(candidate), isRegularFile(at: candidate) {
                return makeResolved(
                    ref: mediaRef,
                    resolvedURL: candidate,
                    tier: .absolute,
                    packageURL: standardizedPackage,
                    bookmarkWasStale: false
                )
            }
        }

        // Tier 5: missing
        return ResolvedMediaRef(
            ref: mediaRef,
            resolvedURL: nil,
            tier: .missing,
            didRelocate: false,
            updatedRef: mediaRef
        )
    }

    /// `resolve(mediaRef:packageURL:)` for a whole project, in order.
    public static func resolve(mediaRefs: [ProjectMediaRef], packageURL: URL) -> [ResolvedMediaRef] {
        concurrentMap(mediaRefs) { resolve(mediaRef: $0, packageURL: packageURL, checkSymlinkEscape: true) }
    }

    /// Resolves a linked folder reference using sibling-relative, bookmark, and absolute tiers.
    public static func resolve(
        folderRef: ProjectFolderRef,
        packageURL: URL
    ) -> (url: URL?, tier: ProjectResolutionTier) {
        let standardizedPackage = packageURL.standardizedFileURL

        if let sibRel = folderRef.siblingRelativePath,
           !sibRel.isEmpty,
           !sibRel.hasPrefix("/"),
           !sibRel.utf8.contains(0) {
            let candidate = standardizedPackage
                .deletingLastPathComponent()
                .appendingPathComponent(sibRel)
                .standardizedFileURL
            if !VolumeSpace.isUnmountedVolumePath(candidate), isDirectory(at: candidate) {
                return (candidate, .siblingRelative)
            }
        }

        if let bookmarkData = folderRef.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let candidate = resolved.standardizedFileURL
                if !VolumeSpace.isUnmountedVolumePath(candidate), isDirectory(at: candidate) {
                    return (candidate, .bookmark)
                }
            }
        }

        if !folderRef.absolutePath.isEmpty {
            let candidate = URL(fileURLWithPath: folderRef.absolutePath).standardizedFileURL
            if !VolumeSpace.isUnmountedVolumePath(candidate), isDirectory(at: candidate) {
                return (candidate, .absolute)
            }
        }

        return (nil, .missing)
    }

    /// Builds an `oldNormalizedPath -> newNormalizedPath` dictionary for every relocated media reference.
    public static func pathRemapping(from resolved: [ResolvedMediaRef]) -> [String: String] {
        var mapping: [String: String] = [:]
        for item in resolved where item.didRelocate {
            guard let resolvedURL = item.resolvedURL else { continue }
            let oldPath = LibraryPathKey.normalizedFilePath(item.ref.absolutePath)
            let newPath = LibraryPathKey.normalizedFilePath(resolvedURL.path)
            if !oldPath.isEmpty, !newPath.isEmpty, oldPath != newPath {
                mapping[oldPath] = newPath
            }
        }
        return mapping
    }

    // MARK: - Internal Helpers

    /// Verifies via POSIX `realpath` that `candidateURL` resolves strictly inside `packageURL`.
    internal static func isContainedInsidePackage(_ candidateURL: URL, packageURL: URL) -> Bool {
        guard let realPackage = realPath(of: packageURL),
              let realCandidate = realPath(of: candidateURL) else {
            return false
        }
        let prefix = realPackage == "/" ? "/" : realPackage + "/"
        return realCandidate.hasPrefix(prefix)
    }

    /// Resolves `url` via POSIX `realpath(3)`, returning `nil` if the path does not exist or cannot be resolved.
    internal static func realPath(of url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { ptr -> String? in
            guard let ptr else { return nil }
            guard let resolved = Darwin.realpath(ptr, nil) else { return nil }
            defer { Darwin.free(resolved) }
            return String(cString: resolved)
        }
    }

    // MARK: - Private Helpers

    private static func makeResolved(
        ref: ProjectMediaRef,
        resolvedURL: URL,
        tier: ProjectResolutionTier,
        packageURL: URL,
        bookmarkWasStale: Bool
    ) -> ResolvedMediaRef {
        let originalPath = LibraryPathKey.normalizedFilePath(ref.absolutePath)
        let resolvedPath = LibraryPathKey.normalizedFilePath(resolvedURL.path)
        let didRelocate = originalPath != resolvedPath

        var updated = ref
        if didRelocate || bookmarkWasStale {
            updated.absolutePath = resolvedPath
            if tier == .packageRelative {
                updated.siblingRelativePath = nil
            } else {
                updated.siblingRelativePath = relativePath(
                    from: packageURL.deletingLastPathComponent(),
                    to: resolvedURL
                )
            }
            if let refreshed = try? resolvedURL.bookmarkData(options: .minimalBookmark) {
                updated.bookmarkData = refreshed
            }
            if let fingerprint = UnifyFileFingerprint.resolved(resolvedURL) {
                updated.fingerprint = fingerprint
            }
        }

        return ResolvedMediaRef(
            ref: ref,
            resolvedURL: resolvedURL,
            tier: tier,
            didRelocate: didRelocate,
            updatedRef: updated
        )
    }

    private static func normalizedPathComponents(for url: URL) -> [String] {
        var components = url.standardizedFileURL.pathComponents.filter { !$0.isEmpty }
        // Collapse macOS /private/{var,tmp,etc} aliases so standardized URLs from temporaryDirectory
        // match URLs canonicalized via resolvingSymlinksInPath() without touching the filesystem.
        if components.count >= 3,
           components[0] == "/",
           components[1] == "private",
           (components[2] == "var" || components[2] == "tmp" || components[2] == "etc") {
            components.remove(at: 1)
        }
        return components
    }

    private static func isRegularFile(at url: URL) -> Bool {
        var info = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return stat(path, &info)
        }
        return rc == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func isDirectory(at url: URL) -> Bool {
        var info = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return stat(path, &info)
        }
        return rc == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }
}
