import Foundation
import LuttyCollection
import LuttyComposite
import LuttyCore

/// Everything one project save writes, captured as values. A nil sidecar is left as it is on disk.
public struct ProjectSidecars: Sendable {
    public var manifest: ProjectManifest
    public var exportConfiguration: ProjectExportConfiguration
    public var unify: ProjectUnifyState?
    public var composite: CompositeProject?
    public var record: ProjectRecordState?
    public var batch: ProjectBatchState?
    public var collections: ProjectCollections?
    public var clips: ProjectClipSequences?

    public init(manifest: ProjectManifest, exportConfiguration: ProjectExportConfiguration) {
        self.manifest = manifest
        self.exportConfiguration = exportConfiguration
    }

    /// Turns the project into another type. Everything made in the old one stays, so changing back brings it all back.
    public mutating func changeKind(to kind: ProjectKind) {
        let allowed = Set(ProjectTabPolicy.toggleableOptionalTabs(for: kind))
        manifest.kind = kind
        manifest.tabOverrides = ProjectTabOverrides(
            enabled: manifest.tabOverrides.enabled.intersection(allowed),
            disabled: manifest.tabOverrides.disabled.intersection(allowed))
        manifest.viewState.lastPage = kind.startingPageName
        manifest.viewState.composeSection = kind.defaultComposeSectionName
        manifest.viewState.recordSection = kind.defaultRecordSection?.rawValue
        manifest.modifiedAt = Date()
    }

    public func write(to packageURL: URL) throws {
        try ProjectPackageStore.saveManifest(manifest, in: packageURL)
        try ProjectPackageStore.saveExportConfiguration(exportConfiguration, in: packageURL)
        if let unify { try ProjectPackageStore.saveUnifyState(unify, in: packageURL) }
        if let composite { try ProjectPackageStore.saveCompositeProject(composite, in: packageURL) }
        if let record { try ProjectPackageStore.saveRecordState(record, in: packageURL) }
        if let batch { try ProjectPackageStore.saveBatchState(batch, in: packageURL) }
        if let collections { try ProjectPackageStore.saveCollections(collections, in: packageURL) }
        if let clips { try ProjectPackageStore.saveClipSequences(clips, in: packageURL) }
    }
}

// MARK: - Work done while a project is copied

extension OpenedProjectPackage {
    /// Brings changes made to the original while it was being copied into the copy, so nothing done during Save As is
    /// left behind. The copy keeps its own identity, name and place; everything a person can change comes from `live`.
    /// Returns `edits` addressed to the copy, for its edits database.
    ///
    /// - Parameters:
    ///   - live: what the original would save now.
    ///   - edits: every change to the edits database since just before the copy started, written or not.
    public mutating func carry(_ live: ProjectSidecars, edits: LibraryMutationBatch) throws -> LibraryMutationBatch {
        // Built first, so a failure leaves the copy as it was.
        var next = self
        next.exportConfiguration = live.exportConfiguration
        next.unifyState = live.unify ?? unifyState
        next.compositeProject = live.composite ?? compositeProject
        next.recordState = live.record ?? recordState
        next.batchState = live.batch ?? batchState
        next.collections = live.collections ?? collections
        next.clips = live.clips ?? clips
        next.manifest.removedMedia = live.manifest.removedMedia
        // Paths already pointing into the copy are left alone, so this is safe for parts that came from the copy.
        try pathRemap.apply(to: &next)
        let movedEdits = try pathRemap.updated(edits)

        next.manifest.kind = live.manifest.kind
        next.manifest.tabOverrides = live.manifest.tabOverrides
        next.manifest.viewState = live.manifest.viewState
        pathRemap.apply(to: &next.manifest.viewState)
        next.manifest.includesExamples = live.manifest.includesExamples
        next.manifest.modifiedAt = max(live.manifest.modifiedAt, manifest.modifiedAt)
        if live.manifest.linkedFolder?.absolutePath != manifest.linkedFolder?.absolutePath {
            next.manifest.linkedFolder = live.manifest.linkedFolder.map { folder in
                var folder = folder
                folder.siblingRelativePath = ProjectPathResolver.relativePath(
                    from: packageURL.deletingLastPathComponent(), to: URL(fileURLWithPath: folder.absolutePath))
                return folder
            }
            next.resolvedLinkedFolder = next.manifest.linkedFolder.flatMap {
                ProjectPathResolver.resolve(folderRef: $0, packageURL: packageURL).url
            }
        }

        let copied = Dictionary(resolvedMedia.map { ($0.ref.id, $0) }, uniquingKeysWith: { first, _ in first })
        next.resolvedMedia = live.manifest.mediaItems.map { ref in
            if let existing = copied[ref.id],
               pathRemap.newPath(for: ref.absolutePath) ?? ref.absolutePath == existing.updatedRef.absolutePath {
                return existing
            }
            // Added or relinked while the copy was being made.
            var added = ref
            if let path = pathRemap.newPath(for: ref.absolutePath) { added.absolutePath = path }
            added.packageRelativePath = ProjectPathResolver.relativePath(
                from: packageURL, to: URL(fileURLWithPath: added.absolutePath))
                .flatMap { ProjectPathResolver.isSafePackageRelativePath($0) ? $0 : nil }
            added.siblingRelativePath = added.packageRelativePath == nil
                ? ProjectPathResolver.relativePath(
                    from: packageURL.deletingLastPathComponent(), to: URL(fileURLWithPath: added.absolutePath))
                : nil
            return ProjectPathResolver.resolve(mediaRef: added, packageURL: packageURL)
        }
        next.manifest.mediaItems = next.resolvedMedia.map(\.updatedRef)
        self = next
        return movedEdits
    }

    /// Whether anything `live` names is somewhere else in the copy, because it is inside the package or was copied in.
    /// When nothing is, whoever is editing the original can go on with the copy without loading any file again.
    public func movesFiles(of live: ProjectSidecars) throws -> Bool {
        if remappedEditCount > 0 { return true }
        if live.manifest.mediaItems.contains(where: { pathRemap.newPath(for: $0.absolutePath) != nil }) { return true }
        if live.manifest.removedMedia.contains(where: { pathRemap.newPath(for: $0.path) != nil }) { return true }
        if try pathRemap.updated(live.exportConfiguration) != nil { return true }
        if let state = live.unify, try pathRemap.updated(state) != nil { return true }
        if let composite = live.composite, try pathRemap.updated(composite) != nil { return true }
        if let state = live.record, try pathRemap.updated(state) != nil { return true }
        if let state = live.collections, try pathRemap.updated(state) != nil { return true }
        if let state = live.clips, try pathRemap.updated(state) != nil { return true }
        if case .string(let path) = live.manifest.viewState.unknownFields["clipsFilmPath"],
           pathRemap.newPath(for: path) != nil { return true }
        return false
    }

    /// What this package saves.
    public var sidecars: ProjectSidecars {
        var sidecars = ProjectSidecars(manifest: manifest, exportConfiguration: exportConfiguration)
        sidecars.unify = unifyState
        sidecars.composite = compositeProject
        sidecars.record = recordState
        sidecars.batch = batchState
        sidecars.collections = collections
        sidecars.clips = clips
        return sidecars
    }
}
