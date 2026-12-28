import Foundation
import LuttyCore
import LuttyFoundation
import LuttyUnify

public struct SharedReelInput: Sendable {
    public let url: URL
    public let edit: LibrarySnapshot.Edit
    public let moments: ClipMoments

    public init(_ source: UnifySource, edit: LibrarySnapshot.Edit? = nil) {
        url = source.url
        self.edit = edit ?? SharedHistoryStore.libraryEdit(from: source.grade)
        moments = source.moments
    }
}

/// Resolve every source before creating a project. Repeated shots share one restored file.
public struct SharedVersion: Sendable {
    public let media: [URL]
    public let edits: [LibrarySnapshot.Edit]
    public let reel: ProjectUnifyState?
    public let sequence: ClipSequence?
    public let restored: [URL]
    public var kind: ProjectKind { reel == nil ? .mediaEdit : .reel }

    public init(_ item: SharedItem, resolved: [ResolvedSharedItem], replacements: [UUID: URL] = [:],
                restoreDirectory: URL? = nil) throws {
        let sources = item.sources
        guard resolved.map(\.id) == sources.map(\.id) else {
            throw LuttyError.message("The Shared sources have changed. Open the item again.")
        }
        for entry in resolved {
            if let url = replacements[entry.id] ?? entry.resolvedOriginalURL {
                guard !SharedHistoryStore.isFinishedCopy(url, of: item),
                      let stat = SharedHistoryStore.regularFileStat(at: url),
                      entry.item.originalFileSize.map({ $0 == stat.size }) ?? true else {
                    throw LuttyError.message("Choose the original file for ‘\(entry.item.displayName)’.")
                }
            } else if entry.keptCopyURL == nil {
                throw LuttyError.message("Missing original ‘\(entry.item.displayName)’. Reconnect the drive or relink it in Shared.")
            }
        }
        var urls: [URL] = []
        var copies: [URL] = []
        var paths: [String: String] = [:]
        for entry in resolved {
            try Task.checkCancellation()
            let url: URL
            if let found = replacements[entry.id] ?? entry.resolvedOriginalURL {
                url = found
            } else if let copy = entry.keptCopyURL {
                url = try SharedOriginalCopies.restoreFromKeptCopy(
                    item: entry.item, copyURL: copy, baseDirectoryOverride: restoreDirectory
                ).url
                copies.append(url)
            } else {
                throw LuttyError.message("The original could not be restored.")
            }
            guard !urls.contains(url) else { throw LuttyError.message("Choose a different original for each source.") }
            urls.append(url)
            if let old = entry.item.normalizedOriginalPath, old != url.path { paths[old] = url.path }
        }
        let remap = ProjectPathRemap(files: paths)
        media = urls
        restored = copies
        edits = try sources.map { try remap.updated($0.edit) ?? $0.edit }
        sequence = try item.clipSequence.map { try remap.updated($0) ?? $0 }
        reel = try item.reel.map { try remap.updated($0) ?? $0 }
        let available = Set(urls.map(\.standardizedFileURL.path))
        if let reel, !reel.commit.files.allSatisfy({ available.contains($0.standardizedFileURL.path) }) {
            throw LuttyError.message("The Reel is missing a source. Reconnect its originals and try again.")
        }
    }
}

public extension SharedItem {
    var versionConfiguration: ProjectExportConfiguration {
        var configuration = ProjectExportConfiguration.newProject(reel == nil ? .mediaEdit : .reel)
        if reel == nil, let destinationID {
            let id = ExportPresetCatalog.canonicalID(for: destinationID, isVideo: isVideo)
            if ExportPresetCatalog.presets(for: isVideo ? .video : .photo).contains(where: { $0.id == id }) {
                configuration.mediaEdit.activePresetID = id
                if isVideo { configuration.mediaEdit.videoPresetID = id }
                else { configuration.mediaEdit.photoPresetID = id }
            }
        }
        return configuration
    }
}

public extension SharedHistoryStore {
    nonisolated func resolveSources(_ item: SharedItem) async -> [ResolvedSharedItem] {
        var result: [ResolvedSharedItem] = []
        for source in item.sources { result.append(await resolveForOpen(source)) }
        return result
    }
}
