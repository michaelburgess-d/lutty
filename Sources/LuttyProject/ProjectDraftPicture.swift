import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyUnify

/// Renders and caches small preview pictures for drafts outside the `.luttyproj` package,
/// using Lutty's shared edit-to-grade conversion and thumbnail/frame renderers.
public enum ProjectDraftPicture: Sendable {
    public static let maxLongEdge = 480

    /// Returns a cached JPEG path for `packageURL`, rendering read-only if needed. Never modifies `packageURL`.
    public static func cachedPicture(
        for packageURL: URL,
        cacheKey precomputedKey: String? = nil,
        opened preopened: OpenedProjectPackage? = nil,
        snapshot presnapshot: LibrarySnapshot? = nil,
        cacheDirectory: URL = ProjectDraftStore.pictureCacheDirectory()
    ) async -> URL? {
        let standardized = packageURL.standardizedFileURL
        let cacheDir = cacheDirectory.standardizedFileURL
        // Compute the cache key before reading any snapshot so an older picture is never stored under a newer key.
        let key = precomputedKey ?? cacheKey(for: standardized)
        let cachedURL = cacheDir.appending(path: "\(key).jpg").standardizedFileURL
        if let existing = FileStatIdentity.stat(at: cachedURL),
           (existing.mode & S_IFMT) == S_IFREG, existing.size > 0 {
            return cachedURL
        }

        let opened: OpenedProjectPackage
        let snapshot: LibrarySnapshot
        if let preopened, let presnapshot {
            opened = preopened; snapshot = presnapshot
        } else {
            guard let pkg = try? await ProjectPackageStore.open(at: standardized, readOnly: true, isInUse: true),
                  let loaded = try? await ProjectDraftStore.loadIsolatedSnapshot(in: standardized, pathRemap: pkg.pathRemap) else {
                return nil
            }
            opened = pkg; snapshot = loaded
        }

        let engine = GradeEngine(context: SharedCIContexts.working)
        let image = await renderPreview(opened: opened, snapshot: snapshot, engine: engine)
        let jpegData: Data?
        if let image {
            jpegData = encodeJPEG(image, context: engine.context)
        } else if opened.compositeProject?.hideIgnoredRegions == true {
            return nil
        } else {
            jpegData = (try? ProjectPackageStore.readRegularFileNoFollowIfPresent(
                at: standardized.appending(path: ProjectPackageLayout.thumbnailFileName),
                fileName: ProjectPackageLayout.thumbnailFileName
            )) ?? nil
        }
        guard let jpegData, !jpegData.isEmpty else { return nil }
        do {
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: cacheDir)
            try ProjectPackageStore.writePrivateAtomicData(jpegData, to: cachedURL, in: cacheDir)
            return cachedURL
        } catch {
            return nil
        }
    }

    private static func renderPreview(
        opened: OpenedProjectPackage, snapshot: LibrarySnapshot, engine: GradeEngine
    ) async -> CIImage? {
        let styles = snapshot.styles.map { URL(fileURLWithPath: LibraryPathKey.normalizedFilePath($0)) }
        let edits = Dictionary(snapshot.edits.map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }, uniquingKeysWith: { _, latest in latest })
        func grade(for url: URL) -> Grade {
            if let edit = edits[LibraryPathKey.normalizedFilePath(url.path)] {
                return edit.grade(for: url) { token in
                    StockLook(rawValue: token).map(Cube.init(stock:))
                        ?? (try? Cube(file: URL(fileURLWithPath: token), library: styles))
                }
            }
            var g = Grade(); g.input = PreviewMedia.defaultInput(for: url, inherited: nil); return g
        }

        if opened.manifest.kind == .reel {
            let options = opened.unifyState?.commit.options ?? UnifyOptions()
            let committed = opened.unifyState?.commit.files ?? []
            let files = committed.isEmpty ? opened.resolvedMedia.compactMap(\.resolvedURL)
                : committed.filter { FileManager.default.fileExists(atPath: $0.mediaFile.path) }
            if !files.isEmpty {
                let sources = files.map { UnifySource(url: $0, grade: grade(for: $0)) }
                if let project = try? await Unify.prepare(sources, options: options, measuresSpeech: false),
                   let frame = try? await Unify.frame(
                       sources: sources, plan: project.plan, options: options,
                       at: project.plan.segments.first.map { $0.start + $0.duration / 2 } ?? 0, engine: engine) {
                    return frame
                }
            }
        } else if opened.manifest.kind == .composite, let composite = opened.compositeProject,
                  !composite.sources.isEmpty || !composite.scenes.isEmpty {
            let baseDir = ProjectPackageStore.compositeFolder(of: composite, in: opened.packageURL)
            let (probes, _) = await CompositeRender.probeSourceMetadataResilient(for: composite, baseDirectory: baseDir)
            var overrides: [String: CompositeSourceEditOverrides] = [:]
            for source in composite.sources {
                let url = source.resolvedURL(relativeTo: baseDir)
                if edits[LibraryPathKey.normalizedFilePath(url.path)] != nil {
                    overrides[source.id] = CompositeSourceEditOverrides.from(grade: grade(for: url), sourceDuration: probes[source.id]?.duration)
                }
            }
            if let plan = try? CompositePlanner.plan(composite, sourceDurations: probes.compactMapValues(\.duration), sourceEdits: overrides),
               let frame = try? await CompositeRender.renderFrame(plan: plan, at: .zero, baseDirectory: baseDir, sourceEdits: overrides, engine: engine) {
                return frame
            }
        }

        // Never the recording itself in place of a Composite that hides people.
        if opened.compositeProject?.hideIgnoredRegions == true { return nil }

        let marks = Dictionary((snapshot.marks ?? [:]).map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }, uniquingKeysWith: { _, latest in latest })
        let resolved = opened.resolvedMedia.compactMap { item in item.resolvedURL.map { (id: item.ref.id, url: $0) } }
        guard let target = opened.manifest.viewState.selectedMediaID.flatMap({ id in resolved.first(where: { $0.id == id })?.url })
            ?? resolved.first(where: { marks[LibraryPathKey.normalizedFilePath($0.url.path)] == .pick })?.url
            ?? resolved.first(where: { edits[LibraryPathKey.normalizedFilePath($0.url.path)] != nil })?.url
            ?? resolved.first?.url,
              let cgImage = try? await FinishPictures(engine: engine).draw(target, with: grade(for: target)) else {
            return nil
        }
        return CIImage(cgImage: cgImage)
    }

    private static func encodeJPEG(_ image: CIImage, context: CIContext) -> Data? {
        let sized = PreviewMedia.scaled(image, longEdge: maxLongEdge)
        guard !sized.extent.isEmpty, sized.extent.width.isFinite, sized.extent.height.isFinite else { return nil }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: sized.withoutFileDetails, colorSpace: GradeEngine.sRGB, options: [quality: 0.8])
    }

    static func cacheKey(for packageURL: URL) -> String {
        let watched = [
            ProjectPackageLayout.manifestFileName, ProjectPackageLayout.editsDatabaseFileName,
            "\(ProjectPackageLayout.editsDatabaseFileName)-wal", ProjectPackageLayout.unifyStateFileName,
            ProjectPackageLayout.compositeProjectFileName, ProjectPackageLayout.thumbnailFileName,
        ]
        let parts = ["v2", LibraryPathKey.normalizedFolderPath(packageURL.path)] + watched.map { name in
            if let info = FileStatIdentity.stat(at: packageURL.appending(path: name)) {
                return "\(name):\(info.device):\(info.inode):\(info.size):\(info.mtimeSeconds).\(info.mtimeNanoseconds)"
            }
            return "\(name):absent"
        }
        return SHA256Hex.hash(Data(parts.joined(separator: "|").utf8))
    }
}
