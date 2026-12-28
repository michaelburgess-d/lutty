import Foundation
import LuttyCollection
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyUnify

/// Why a file can't take the place of another, as a sentence for the person.
public struct ProjectRelinkRefusal: LocalizedError, Equatable, Sendable {
    public let reason: String
    public var errorDescription: String? { reason }
    public init(_ reason: String) { self.reason = reason }
}

/// Points a project at the files that take the place of missing ones, all of them or none.
///
/// A project names a file in its manifest, its edits database, its Reel, its Composite and its collections, which can't be written at
/// once. The manifest goes first, with the moves still to make in the rest (`ProjectManifest.pendingMoves`). A project
/// that closes halfway finishes them the next time it is opened, so edits never end up under a file it doesn't list.
public enum ProjectRelink {
    public struct Move: Equatable, Sendable {
        public let missing: URL
        public let replacement: URL

        public init(missing: URL, replacement: URL) {
            self.missing = missing.standardizedFileURL
            self.replacement = replacement.standardizedFileURL
        }
    }

    public static let kindProblem = "Choose a different file of the same kind."

    /// Why these files can't be relinked together, from the files alone.
    public static func problem(with moves: [Move]) -> String? {
        var targets: Set<String> = []
        let sources = Set(moves.map { LibraryPathKey.normalizedFilePath($0.missing.path) })
        for move in moves {
            if VirtualCopyKey.isCopy(move.missing.path) {
                return "A virtual copy can’t be relinked on its own. Relink its file instead."
            }
            guard let relink = LibraryRelink(from: move.missing, to: move.replacement),
                  MediaFiles.isMedia(move.replacement),
                  GradeEngine.isVideo(move.missing) == GradeEngine.isVideo(move.replacement) else { return kindProblem }
            let name = move.replacement.lastPathComponent
            guard targets.insert(relink.to).inserted, !sources.contains(relink.to) else {
                return "\(name) can’t take the place of two files."
            }
            guard (try? move.replacement.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  FileManager.default.isReadableFile(atPath: move.replacement.path) else {
                return "\(name) can’t be read."
            }
        }
        return nil
    }

    /// Where the listed files that are gone from their places are now, for those the project can still find. A file in
    /// the Trash was thrown away, not moved.
    public static func movedFiles(_ gone: [URL], in manifest: ProjectManifest, packageURL: URL) -> [Move] {
        let missing = Dictionary(gone.map { (LibraryPathKey.normalizedFilePath($0.path), $0) }) { first, _ in first }
        let refs = manifest.mediaItems.filter { missing[LibraryPathKey.normalizedFilePath($0.absolutePath)] != nil }
        return ProjectPathResolver.resolve(mediaRefs: refs, packageURL: packageURL).compactMap { item in
            guard let old = missing[LibraryPathKey.normalizedFilePath(item.ref.absolutePath)],
                  let new = item.resolvedURL, LibraryRelink(from: old, to: new) != nil,
                  !new.pathComponents.contains(".Trash"), !new.pathComponents.contains(".Trashes") else { return nil }
            return Move(missing: old, replacement: new)
        }
    }

    /// Why `replacement` can't be used because the project's Reel, Composite, Record setup or a collection uses it already.
    /// Undo could not tell the two files apart afterwards.
    public static func useProblem(
        _ replacement: URL, reel: UnifyCommit?, composite: CompositeProject?, compositeFolder: URL?,
        record: ProjectRecordState? = nil, collections: ProjectCollections? = nil, clips: ProjectClipSequences? = nil
    ) -> String? {
        let probe = ProjectPathRemap(files: [LibraryPathKey.normalizedFilePath(replacement.path): "/"])
        let place: String? = if let reel, (try? probe.updated(reel)) != nil {
            "the Reel"
        } else if let composite, (try? probe.updated(composite, relativeTo: compositeFolder)) != nil {
            "the Composite"
        } else if let record, (try? probe.updated(record)) != nil {
            "the Record setup"
        } else if let collections, (try? probe.updated(collections)) != nil {
            "a collection"
        } else if let clips, (try? probe.updated(clips)) != nil {
            "a clip sequence"
        } else {
            nil
        }
        return place.map { "\(replacement.lastPathComponent) is in \($0) already, so it can’t replace a missing file." }
    }

    public static func ownWorkProblem(_ replacement: URL) -> String {
        "\(replacement.lastPathComponent) already has edits or marks of its own, so it can’t replace a missing file."
    }

    /// Relinks in a project that is open for changing, and saves it. Throws `ProjectRelinkRefusal` with nothing changed
    /// when a file can't be used. Returns how many files had edits that moved.
    @discardableResult
    public static func perform(_ moves: [Move], in opened: inout OpenedProjectPackage) async throws -> Int {
        guard !moves.isEmpty else { return 0 }
        guard !opened.isReadOnly else { throw ProjectRelinkRefusal("This project is open read-only.") }
        if let problem = problem(with: moves) { throw ProjectRelinkRefusal(problem) }
        let relinks = moves.compactMap { LibraryRelink(from: $0.missing, to: $0.replacement) }
        var slice = try await opened.libraryStore.loadFiles(relinks.flatMap { [$0.from, $0.to] })
        for (move, relink) in zip(moves, relinks) {
            if relink.replacementHasOwnWork(in: slice, pending: LibraryMutationBatch(), saved: nil,
                                            movingDefaults: slice.inheritedDefaults[relink.from]) {
                throw ProjectRelinkRefusal(ownWorkProblem(move.replacement))
            }
            if let problem = useProblem(move.replacement, reel: opened.unifyState?.commit,
                                        composite: opened.compositeProject, compositeFolder: opened.compositeFolder,
                                         record: opened.recordState,
                                         collections: opened.collections, clips: opened.clips) {
                throw ProjectRelinkRefusal(problem)
            }
        }

        let files = ProjectPathRemap(files: Dictionary(relinks.map { ($0.from, $0.to) }, uniquingKeysWith: { $1 }))
        let refs = ProjectPathResolver.makeMediaRefs(for: moves.map(\.replacement), packageURL: opened.packageURL)
        var next = opened
        for (relink, ref) in zip(relinks, refs) { next.manifest.relink(relink.from, to: ref) }
        next.manifest.pendingMoves = files
        next.manifest.modifiedAt = Date()
        try files.applyRelink(to: &next)

        var batch = LibraryMutationBatch()
        for (relink, ref) in zip(relinks, refs) {
            relink.apply(to: &slice, pending: &batch, bookmark: ref.bookmarkData)
        }
        let moved = Set(
            Set(batch.upsertEdits.keys).union(batch.upsertMoments.keys).union(batch.upsertMarks.keys)
                .union(batch.upsertPostNotes.keys).union(batch.upsertEnhance.keys)
                .map(VirtualCopyKey.sourcePath)
        ).intersection(relinks.map(\.to)).count

        try ProjectPackageStore.saveManifest(next.manifest, in: opened.packageURL)
        do {
            try await opened.libraryStore.saveMutations(batch)
        } catch {
            // Nothing else has moved, so the project goes back to naming the missing files.
            try? ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)
            throw error
        }
        // From here the project opens with the files relinked, whatever happens.
        _ = try await files.apply(to: opened.libraryStore)
        next.manifest.pendingMoves = nil
        try next.sidecars.writeFinishingMoves(to: opened.packageURL)
        next.resolvedMedia = ProjectPathResolver.resolve(mediaRefs: next.manifest.mediaItems, packageURL: opened.packageURL)
        opened = next
        return moved
    }
}

extension ProjectManifest {
    /// Puts `replacement` in place of the file at `path`, which keeps its identity: when it was added, how, and whatever
    /// refers to it. A second entry for the replacement goes, so no file is listed twice.
    public mutating func relink(_ path: String, to replacement: ProjectMediaRef) {
        let missing = LibraryPathKey.normalizedFilePath(path)
        let target = LibraryPathKey.normalizedFilePath(replacement.absolutePath)
        guard missing != target,
              let index = mediaItems.firstIndex(where: {
                  LibraryPathKey.normalizedFilePath($0.absolutePath) == missing
              }) else { return }
        let kept = mediaItems[index]
        mediaItems[index] = replacement
        mediaItems[index].id = kept.id
        mediaItems[index].addedAt = kept.addedAt
        mediaItems[index].roleHint = kept.roleHint
        mediaItems[index].addedIndividually = kept.addedIndividually
        let doubles = Set(mediaItems.filter {
            $0.id != kept.id && LibraryPathKey.normalizedFilePath($0.absolutePath) == target
        }.map(\.id))
        mediaItems.removeAll { doubles.contains($0.id) }
        if !doubles.isEmpty {
            for i in mediaItems.indices {
                if let parent = mediaItems[i].developedPictureID, doubles.contains(parent) {
                    mediaItems[i].developedPictureID = kept.id
                }
            }
        }
        if let selected = viewState.selectedMediaID, doubles.contains(selected) { viewState.selectedMediaID = kept.id }
        removedMedia.removeAll { $0.path == target }
    }
}

extension OpenedProjectPackage {
    /// The folder a Composite's sources are named from when they aren't full paths: the take they came from.
    public var compositeFolder: URL {
        ProjectPackageStore.compositeFolder(of: compositeProject, in: packageURL)
    }
}

extension ProjectPathRemap {
    /// `apply(to:)` for relinked files, which a Composite may name by their place in a take.
    func applyRelink(to project: inout OpenedProjectPackage) throws {
        let composite = try project.compositeProject.flatMap { try updated($0, relativeTo: project.compositeFolder) }
        try apply(to: &project)
        if let composite { project.compositeProject = composite }
    }
}

extension ProjectSidecars {
    /// Saves a project whose edits already follow every pending move. The manifest says so only once everything else
    /// is written too.
    public func writeFinishingMoves(to packageURL: URL) throws {
        if let unify { try ProjectPackageStore.saveUnifyState(unify, in: packageURL) }
        if let composite { try ProjectPackageStore.saveCompositeProject(composite, in: packageURL) }
        if let record { try ProjectPackageStore.saveRecordState(record, in: packageURL) }
        if let batch { try ProjectPackageStore.saveBatchState(batch, in: packageURL) }
        if let collections { try ProjectPackageStore.saveCollections(collections, in: packageURL) }
        if let clips { try ProjectPackageStore.saveClipSequences(clips, in: packageURL) }
        try ProjectPackageStore.saveExportConfiguration(exportConfiguration, in: packageURL)
        var manifest = manifest
        manifest.pendingMoves = nil
        try ProjectPackageStore.saveManifest(manifest, in: packageURL)
    }
}
