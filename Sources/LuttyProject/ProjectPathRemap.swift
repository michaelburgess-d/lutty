import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation

/// Where files a project names have gone. A project stores absolute paths in several places: its manifest, reel,
/// composite, record, batch and export files, and the edits database. When the package or a file in it moves, every
/// one of them has to follow, or edits and references point at the old copy.
public struct ProjectPathRemap: Codable, Equatable, Sendable {
    /// The package folder itself moved, so anything inside it moved with it.
    public struct PackageMove: Codable, Equatable, Sendable {
        public let from: String
        public let to: String

        /// Nil when the package is where it was.
        public init?(from: String, to: String) {
            let old = LibraryPathKey.normalizedFolderPath(from)
            let new = LibraryPathKey.normalizedFolderPath(to)
            guard old != new, old != "/", new != "/" else { return nil }
            self.from = old
            self.to = new
        }
    }

    /// Single files that moved, from normalised old path to normalised new path.
    public private(set) var files: [String: String]
    public private(set) var packageMove: PackageMove?

    public init(files: [String: String] = [:], packageMove: PackageMove? = nil) {
        self.files = files
        self.packageMove = packageMove
    }

    public var isEmpty: Bool { files.isEmpty && packageMove == nil }

    /// Whether making the single files' moves twice ends where making them once does. It doesn't when one file goes to
    /// where another left.
    public var isSafeToRepeat: Bool { files.values.allSatisfy { (files[$0] ?? $0) == $0 } }

    /// This move followed by `next`.
    public func followed(by next: ProjectPathRemap) -> ProjectPathRemap {
        var combined = next.files
        for (old, new) in files { combined[old] = next.newPath(for: new) ?? new }
        guard let packageMove else { return ProjectPathRemap(files: combined, packageMove: next.packageMove) }
        // Moved twice. A single file that left the package the second time is known by its first place too.
        for (old, new) in next.files where old.hasPrefix(packageMove.to + "/") {
            let first = packageMove.from + old.dropFirst(packageMove.to.count)
            if files[first] == nil { combined[first] = new }
        }
        let end = next.packageMove.flatMap { $0.from == packageMove.to ? $0.to : nil } ?? packageMove.to
        return ProjectPathRemap(files: combined, packageMove: PackageMove(from: packageMove.from, to: end))
    }

    /// The way back for the single files. When two old paths went to the same new one, a path in `preferred` wins.
    public func reversed(preferring preferred: Set<String> = []) -> ProjectPathRemap {
        var back: [String: String] = [:]
        for (old, new) in files.sorted(by: { $0.key < $1.key }) where back[new] == nil || preferred.contains(old) {
            back[new] = old
        }
        return ProjectPathRemap(files: back)
    }

    /// The new path, or nil when `path` did not move.
    public func newPath(for path: String) -> String? {
        guard !isEmpty, path.hasPrefix("/") else { return nil }
        let key = LibraryPathKey.normalizedFilePath(path)
        if let moved = files[key] { return moved == key ? nil : moved }
        if let copy = VirtualCopyKey.parts(of: key) {
            return newPath(for: copy.source).map { VirtualCopyKey.path(copying: $0, id: copy.id) }
        }
        guard let packageMove else { return nil }
        if key == packageMove.from { return packageMove.to }
        guard key.hasPrefix(packageMove.from + "/") else { return nil }
        return packageMove.to + key.dropFirst(packageMove.from.count)
    }

    public func newURL(for url: URL) -> URL {
        newPath(for: url.path).map { URL(fileURLWithPath: $0) } ?? url
    }

    /// `value` with every path in it updated, or nil when none of them moved. It goes through JSON so that a path
    /// added to a model later is not forgotten here.
    public func updated<Value: Codable>(_ value: Value) throws -> Value? { try updatedPaths(value) }

    private func updatedPaths<Value: Codable>(_ value: Value) throws -> Value? {
        guard !isEmpty else { return nil }
        let json = try JSONDecoder().decode(LibraryJSONValue.self, from: JSONEncoder().encode(value))
        guard let next = moved(json) else { return nil }
        return try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(next))
    }

    /// The same for a Composite, whose sources may be named by their place in `folder`, the take they came from.
    /// Replacing or relinking a file resets every saved privacy check, presenter confirmation and checked range for
    /// that file so reviews from one recording never carry over to another.
    public func updated(_ composite: CompositeProject, relativeTo folder: URL?) throws -> CompositeProject? {
        guard !isEmpty else { return nil }
        var next = try updated(composite) ?? composite
        for index in next.sources.indices where !next.sources[index].path.hasPrefix("/") {
            if let path = newPath(for: next.sources[index].resolvedURL(relativeTo: folder).path) {
                next.sources[index].path = path
            }
        }
        for index in next.sources.indices where next.sources[index].pointerLogPath?.hasPrefix("/") == false {
            if let log = next.sources[index].resolvedPointerLogURL(relativeTo: folder), let path = newPath(for: log.path) {
                next.sources[index].pointerLogPath = path
            }
        }
        for index in next.ignoreRegions.indices where !next.ignoreRegions[index].sourcePath.hasPrefix("/") {
            let resolved = CompositeSource.resolveFilePath(next.ignoreRegions[index].sourcePath, relativeTo: folder).path
            if let path = newPath(for: resolved) {
                next.ignoreRegions[index].sourcePath = path
            }
        }
        for index in next.regionStretches.indices where !next.regionStretches[index].sourcePath.hasPrefix("/") {
            let resolved = CompositeSource.resolveFilePath(next.regionStretches[index].sourcePath, relativeTo: folder).path
            if let path = newPath(for: resolved) {
                next.regionStretches[index].sourcePath = path
            }
        }
        if var checked = next.checkedRanges {
            for index in checked.indices where !checked[index].sourcePath.hasPrefix("/") {
                let resolved = CompositeSource.resolveFilePath(checked[index].sourcePath, relativeTo: folder).path
                if let path = newPath(for: resolved) {
                    checked[index].sourcePath = path
                }
            }
            next.checkedRanges = checked
        }

        if !files.isEmpty {
            var replacedPaths: Set<String> = []
            let singleFiles = ProjectPathRemap(files: files)
            for source in composite.sources {
                let oldResolved = LibraryPathKey.normalizedFilePath(source.resolvedURL(relativeTo: folder).path)
                if let moved = singleFiles.newPath(for: oldResolved) {
                    // The same file in another place, such as a copy made in the project, keeps its answers.
                    if let revision = CompositeRegions.checkedFileRevision(in: composite, sourcePath: source.path, baseDirectory: folder),
                       revision == CompositeRegions.fileRevision(at: moved) { continue }
                    replacedPaths.insert(oldResolved)
                    replacedPaths.insert(moved)
                }
            }
            if !replacedPaths.isEmpty {
                next = CompositeRegions.resettingPrivacyChecks(
                    in: next,
                    forSourcePaths: replacedPaths,
                    baseDirectory: folder
                )
            }
        }
        return next == composite ? nil : next
    }

    /// The same for a Record setup. What else would find a file at its old place goes, or it would be found there first.
    public func updated(_ state: ProjectRecordState) throws -> ProjectRecordState? {
        guard var next: ProjectRecordState = try updatedPaths(state) else { return nil }
        for (key, ref) in next.attachments where ref.absolutePath != state.attachments[key]?.absolutePath {
            if let oldPath = state.attachments[key].map({ LibraryPathKey.normalizedFilePath($0.absolutePath) }),
               files[oldPath] != nil {
                next.attachments[key]?.packageRelativePath = nil
            }
            next.attachments[key]?.siblingRelativePath = nil
            next.attachments[key]?.bookmarkData = nil
        }
        return next
    }

    private func moved(_ value: LibraryJSONValue) -> LibraryJSONValue? {
        switch value {
        case .string(let text):
            return movedText(text).map { LibraryJSONValue.string($0) }
        case .array(let items):
            var changed = false
            let next = items.map { item -> LibraryJSONValue in
                guard let new = moved(item) else { return item }
                changed = true
                return new
            }
            return changed ? .array(next) : nil
        case .object(let fields):
            var changed = false
            var next: [String: LibraryJSONValue] = [:]
            var movedKeys: [(key: String, value: LibraryJSONValue)] = []
            for (key, field) in fields {
                let new = moved(field)
                if new != nil { changed = true }
                if let newKey = newPath(for: key) {
                    changed = true
                    movedKeys.append((newKey, new ?? field))
                } else {
                    next[key] = new ?? field
                }
            }
            for entry in movedKeys where next[entry.key] == nil { next[entry.key] = entry.value }
            return changed ? .object(next) : nil
        case .bool, .int, .double, .null:
            return nil
        }
    }

    private func movedText(_ text: String) -> String? {
        if text.hasPrefix("/") { return newPath(for: text) }
        if text.hasPrefix("file:///"), let url = URL(string: text), let path = newPath(for: url.path) {
            return URL(fileURLWithPath: path, isDirectory: text.hasSuffix("/")).absoluteString
        }
        // Some models keep a whole layout as JSON in one string.
        if text.hasPrefix("{"),
           let nested = try? JSONDecoder().decode(LibraryJSONValue.self, from: Data(text.utf8)),
           let new = moved(nested),
           let data = try? JSONEncoder().encode(new) {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }
}

// MARK: - Edits

extension ProjectPathRemap {
    /// Edits not written yet, addressed to where their files are now.
    public func updated(_ batch: LibraryMutationBatch) throws -> LibraryMutationBatch {
        guard !isEmpty else { return batch }
        var next = LibraryMutationBatch(extraRequiredCapabilities: batch.extraRequiredCapabilities)
        next.upsertEdits = try records(batch.upsertEdits)
        next.deleteEdits = paths(batch.deleteEdits)
        next.updateEditBookmarks = keyed(batch.updateEditBookmarks)
        next.upsertMoments = try records(batch.upsertMoments)
        next.deleteMoments = paths(batch.deleteMoments)
        next.updateMomentsBookmarks = keyed(batch.updateMomentsBookmarks)
        next.upsertMarks = keyed(batch.upsertMarks)
        next.deleteMarks = paths(batch.deleteMarks)
        next.upsertEnhance = try records(batch.upsertEnhance)
        next.deleteEnhance = paths(batch.deleteEnhance)
        next.upsertInheritedDefaults = try records(batch.upsertInheritedDefaults)
        next.deleteInheritedDefaults = paths(batch.deleteInheritedDefaults)
        next.upsertPostNotes = keyed(batch.upsertPostNotes)
        next.deletePostNotes = paths(batch.deletePostNotes)
        next.upsertCameraFacts = keyed(batch.upsertCameraFacts)
        next.deleteCameraFacts = paths(batch.deleteCameraFacts)
        next.upsertFolderDefaults = try records(batch.upsertFolderDefaults)
        next.deleteFolderDefaults = paths(batch.deleteFolderDefaults)
        next.replacePlaceNames = batch.replacePlaceNames
        next.recentFolders = batch.recentFolders
        if let folders = batch.recentFolders, let moved = try updated(folders) { next.recentFolders = moved }
        next.styles = batch.styles
        if let styles = batch.styles, let moved = try updated(styles) { next.styles = moved }
        next.page = batch.page
        next.profileGridOrder = batch.profileGridOrder
        if case .some(.some(let order)) = batch.profileGridOrder, let moved = try updated(order) {
            next.profileGridOrder = .some(.some(moved))
        }
        next.cameraClocks = batch.cameraClocks
        return next
    }

    /// Updates every row in a project's edits database: the files they belong to, and the paths inside them.
    /// Returns how many files moved.
    func apply(to store: LibraryStore) async throws -> Int {
        guard !isEmpty else { return 0 }
        let saved = try await store.loadSnapshot()
        var keys = Set(saved.edits.keys)
        keys.formUnion((saved.momentsByFile ?? [:]).keys)
        keys.formUnion((saved.marks ?? [:]).keys)
        keys.formUnion((saved.enhanceByFile ?? [:]).keys)
        keys.formUnion((saved.inheritedDefaults ?? [:]).keys)
        keys.formUnion((saved.postNotes ?? [:]).keys)
        keys.formUnion((saved.cameraFacts ?? [:]).keys)
        var moves = files
        for key in keys {
            if let moved = newPath(for: key) { moves[key] = moved }
        }
        let movedCount = moves.isEmpty ? 0 : try await store.remapFilePaths(moves)

        // The rows now sit under their new paths; what is left are paths inside their values.
        var batch = LibraryMutationBatch()
        batch.upsertEdits = try changedValues(saved.edits)
        batch.upsertMoments = try changedValues(saved.momentsByFile ?? [:])
        batch.upsertEnhance = try changedValues(saved.enhanceByFile ?? [:])
        batch.upsertInheritedDefaults = try changedValues(saved.inheritedDefaults ?? [:])
        for (folder, settings) in saved.defaults {
            guard let moved = newPath(for: folder), saved.defaults[moved] == nil else { continue }
            batch.removeFolderDefaults(forFolderPath: folder)
            batch.setFolderDefaults(settings, forFolderPath: moved)
        }
        batch.recentFolders = try updated(saved.recentFolders)
        batch.styles = try updated(saved.styles)
        if let order = saved.profileGridOrder, let moved = try updated(order) {
            batch.profileGridOrder = .some(.some(moved))
        }
        if !batch.isEmpty { try await store.saveMutations(batch) }
        return movedCount > 0 ? movedCount : batch.upsertEdits.count
    }

    /// Saved edits as they would read if the project could be written to and its rows had moved.
    func updated(_ saved: LibrarySnapshot) throws -> LibrarySnapshot {
        guard !isEmpty else { return saved }
        var next = saved
        next.edits = try movedRows(saved.edits)
        next.momentsByFile = try saved.momentsByFile.map(movedRows)
        next.marks = try saved.marks.map(movedRows)
        next.enhanceByFile = try saved.enhanceByFile.map(movedRows)
        next.inheritedDefaults = try saved.inheritedDefaults.map(movedRows)
        next.postNotes = try saved.postNotes.map(movedRows)
        next.cameraFacts = try saved.cameraFacts.map(movedRows)
        next.defaults = try movedRows(saved.defaults)
        next.recentFolders = try updated(saved.recentFolders) ?? saved.recentFolders
        next.styles = try updated(saved.styles) ?? saved.styles
        next.profileGridOrder = try saved.profileGridOrder.map { try updated($0) ?? $0 }
        return next
    }

    /// The same for what belongs to the whole project.
    func updated(_ saved: LibraryGlobalState) throws -> LibraryGlobalState {
        guard !isEmpty else { return saved }
        var next = saved
        next.defaults = try movedRows(saved.defaults)
        next.recentFolders = try updated(saved.recentFolders) ?? saved.recentFolders
        next.styles = try updated(saved.styles) ?? saved.styles
        next.profileGridOrder = try saved.profileGridOrder.map { try updated($0) ?? $0 }
        return next
    }

    /// Every row under its new path. One already there is newer, so it wins.
    private func movedRows<Value: Codable>(_ values: [String: Value]) throws -> [String: Value] {
        var next: [String: Value] = [:]
        next.reserveCapacity(values.count)
        var moved: [(path: String, value: Value)] = []
        for (path, value) in values {
            let changed = try updated(value) ?? value
            if let target = newPath(for: path) { moved.append((target, changed)) } else { next[path] = changed }
        }
        for row in moved where next[row.path] == nil { next[row.path] = row.value }
        return next
    }

    private func paths(_ set: Set<String>) -> Set<String> {
        Set(set.map { newPath(for: $0) ?? $0 })
    }

    private func keyed<Value>(_ values: [String: Value]) -> [String: Value] {
        var next: [String: Value] = [:]
        next.reserveCapacity(values.count)
        for (path, value) in values { next[newPath(for: path) ?? path] = value }
        return next
    }

    private func records<Value: Codable>(_ values: [String: Value]) throws -> [String: Value] {
        var next: [String: Value] = [:]
        next.reserveCapacity(values.count)
        for (path, value) in values { next[newPath(for: path) ?? path] = try updated(value) ?? value }
        return next
    }

    /// Records whose own contents name something that moved, under their new paths. A row already at the new path
    /// is newer, so it is left alone.
    private func changedValues<Value: Codable>(_ values: [String: Value]) throws -> [String: Value] {
        var next: [String: Value] = [:]
        for (path, value) in values {
            guard let changed = try updated(value) else { continue }
            let target = newPath(for: path)
            if let target, values[target] != nil { continue }
            next[target ?? path] = changed
        }
        return next
    }
}

// MARK: - Project files

extension ProjectPathRemap {
    /// Updates file paths kept in `viewState.unknownFields`, such as `clipsFilmPath`.
    func apply(to viewState: inout ProjectViewState) {
        guard !isEmpty else { return }
        if case .string(let path) = viewState.unknownFields["clipsFilmPath"],
           let moved = newPath(for: path) {
            viewState.unknownFields["clipsFilmPath"] = .string(moved)
        }
    }

    /// Updates everything in memory that names a file in a project, except its manifest.
    func apply(to project: inout OpenedProjectPackage) throws {
        guard !isEmpty else { return }
        project.manifest.removedMedia = project.manifest.removedMedia.map { $0.following(self) }
        apply(to: &project.manifest.viewState)
        if let changed = try updated(project.exportConfiguration) { project.exportConfiguration = changed }
        if let state = project.unifyState, let changed = try updated(state) { project.unifyState = changed }
        if let composite = project.compositeProject,
           let changed = try updated(composite, relativeTo: project.compositeFolder) {
            project.compositeProject = changed
        }
        if let state = project.recordState, let changed = try updated(state) { project.recordState = changed }
        if let state = project.batchState, let changed = try updated(state) { project.batchState = changed }
        if let state = project.collections, let changed = try updated(state) { project.collections = changed }
        if let state = project.clips, let changed = try updated(state) { project.clips = changed }
    }
}
