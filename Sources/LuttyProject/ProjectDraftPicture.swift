import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyUnify

/// Renders and caches small preview pictures for drafts outside the `.luttyproj` package,
/// showing the draft's current edits rather than the untouched source.
public enum ProjectDraftPicture: Sendable {
    public struct Result: Equatable, Sendable {
        public let url: URL?
        public let note: String?
        public init(url: URL?, note: String? = nil) { self.url = url; self.note = note }
    }

    public static let maxLongEdge: CGFloat = 480

    /// Returns a cached JPEG path for `packageURL`, rendering it read-only if needed.
    /// Never modifies `packageURL` and never throws; when no picture can be made, `note` explains why.
    public static func cachedPicture(
        for packageURL: URL,
        cacheDirectory: URL = ProjectFolders.draftPictureCacheDirectory()
    ) async -> Result {
        let standardized = packageURL.standardizedFileURL
        let cacheDir = cacheDirectory.standardizedFileURL
        let cachedURL = cacheDir.appending(path: "\(cacheKey(for: standardized)).jpg").standardizedFileURL
        if let existing = FileStatIdentity.stat(at: cachedURL),
           (existing.mode & S_IFMT) == S_IFREG, existing.size > 0 {
            return Result(url: cachedURL)
        }

        let opened: OpenedProjectPackage
        do { opened = try await ProjectPackageStore.open(at: standardized, readOnly: true, isInUse: true) }
        catch { return Result(url: nil, note: "No picture could be made: \(error.localizedDescription)") }

        let snapshot: LibrarySnapshot
        do { snapshot = try await opened.libraryStore.loadSnapshot() }
        catch {
            await opened.libraryStore.close()
            return Result(url: nil, note: "No picture could be made: \(error.localizedDescription)")
        }
        await opened.libraryStore.close()

        let engine = GradeEngine(context: SharedCIContexts.working)
        let rendered = await renderPreviewImage(opened: opened, snapshot: snapshot, engine: engine)
        if let ciImage = rendered.image, let jpegData = encodeThumbnailJPEG(ciImage, context: engine.context) {
            return writeCachedJPEG(jpegData, to: cachedURL, in: cacheDir)
        }

        // Fall back to a saved package thumbnail copied into the cache (never returned from inside the package).
        let savedThumb = standardized.appending(path: ProjectPackageLayout.thumbnailFileName)
        if let thumbData = try? ProjectPackageStore.readRegularFileNoFollowIfPresent(
            at: savedThumb, fileName: ProjectPackageLayout.thumbnailFileName
        ), !thumbData.isEmpty {
            return writeCachedJPEG(thumbData, to: cachedURL, in: cacheDir)
        }
        return Result(url: nil, note: rendered.reason ?? "No picture could be made for this draft.")
    }

    private static func writeCachedJPEG(_ data: Data, to cachedURL: URL, in cacheDir: URL) -> Result {
        do {
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: cacheDir)
            try ProjectPackageStore.writePrivateAtomicData(data, to: cachedURL, in: cacheDir)
            return Result(url: cachedURL)
        } catch {
            return Result(url: nil, note: "Could not cache draft picture: \(error.localizedDescription)")
        }
    }

    // MARK: - Rendering by Project Kind

    private static func renderPreviewImage(
        opened: OpenedProjectPackage, snapshot: LibrarySnapshot, engine: GradeEngine
    ) async -> (image: CIImage?, reason: String?) {
        switch opened.manifest.kind {
        case .reel:
            if let img = await renderReelFrame(opened: opened, snapshot: snapshot, engine: engine) { return (img, nil) }
            return await renderRepresentativeMediaFrame(opened: opened, snapshot: snapshot, engine: engine)
        case .composite:
            if let img = await renderCompositeFrame(opened: opened, snapshot: snapshot, engine: engine) { return (img, nil) }
            return await renderRepresentativeMediaFrame(opened: opened, snapshot: snapshot, engine: engine)
        case .mediaEdit:
            return await renderRepresentativeMediaFrame(opened: opened, snapshot: snapshot, engine: engine)
        case .stream:
            if !opened.resolvedMedia.isEmpty {
                return await renderRepresentativeMediaFrame(opened: opened, snapshot: snapshot, engine: engine)
            }
            return (nil, "Live Stream drafts have no media to show until saved in Lutty.")
        }
    }

    private static func renderReelFrame(
        opened: OpenedProjectPackage, snapshot: LibrarySnapshot, engine: GradeEngine
    ) async -> CIImage? {
        let options = opened.unifyState?.commit.options ?? UnifyOptions()
        let committed = opened.unifyState?.commit.files ?? []
        let files = committed.isEmpty
            ? opened.resolvedMedia.compactMap(\.resolvedURL)
            : committed.filter { FileManager.default.fileExists(atPath: $0.mediaFile.path) }
        guard !files.isEmpty else { return nil }
        let styles = snapshot.styles.map { URL(fileURLWithPath: LibraryPathKey.normalizedFilePath($0)) }
        let edits = normalizedEdits(from: snapshot)
        let sources = files.map { url in
            UnifySource(url: url, grade: edits[LibraryPathKey.normalizedFilePath(url.path)].map { buildGrade(from: $0, for: url, styles: styles) } ?? Grade())
        }
        guard let project = try? await Unify.prepare(sources, options: options, measuresSpeech: false) else { return nil }
        let time = project.plan.segments.first.map { $0.start + $0.duration / 2 } ?? 0
        return try? await Unify.frame(sources: sources, plan: project.plan, options: options, at: time, engine: engine)
    }

    private static func renderCompositeFrame(
        opened: OpenedProjectPackage, snapshot: LibrarySnapshot, engine: GradeEngine
    ) async -> CIImage? {
        guard let composite = opened.compositeProject, !composite.sources.isEmpty || !composite.scenes.isEmpty else { return nil }
        let baseDir = ProjectPackageStore.compositeFolder(of: composite, in: opened.packageURL)
        let (probes, _) = await CompositeRender.probeSourceMetadataResilient(for: composite, baseDirectory: baseDir)
        let styles = snapshot.styles.map { URL(fileURLWithPath: LibraryPathKey.normalizedFilePath($0)) }
        let edits = normalizedEdits(from: snapshot)
        var overrides: [String: CompositeSourceEditOverrides] = [:]
        for source in composite.sources {
            let url = source.resolvedURL(relativeTo: baseDir)
            if let edit = edits[LibraryPathKey.normalizedFilePath(url.path)] {
                overrides[source.id] = CompositeSourceEditOverrides.from(
                    grade: buildGrade(from: edit, for: url, styles: styles), sourceDuration: probes[source.id]?.duration
                )
            }
        }
        guard let plan = try? CompositePlanner.plan(composite, sourceDurations: probes.mapValues(\.duration), sourceEdits: overrides) else { return nil }
        return try? await CompositeRender.renderFrame(plan: plan, at: .zero, baseDirectory: baseDir, sourceEdits: overrides, engine: engine)
    }

    private static func renderRepresentativeMediaFrame(
        opened: OpenedProjectPackage, snapshot: LibrarySnapshot, engine: GradeEngine
    ) async -> (image: CIImage?, reason: String?) {
        guard !opened.manifest.mediaItems.isEmpty else { return (nil, "No media in this draft yet.") }
        let styles = snapshot.styles.map { URL(fileURLWithPath: LibraryPathKey.normalizedFilePath($0)) }
        let edits = normalizedEdits(from: snapshot)
        let marks = Dictionary((snapshot.marks ?? [:]).map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }, uniquingKeysWith: { _, latest in latest })
        let resolved = opened.resolvedMedia.compactMap { item in item.resolvedURL.map { (id: item.ref.id, url: $0) } }
        guard let targetURL = opened.manifest.viewState.selectedMediaID.flatMap({ id in resolved.first(where: { $0.id == id })?.url })
            ?? resolved.first(where: { marks[LibraryPathKey.normalizedFilePath($0.url.path)] == .pick })?.url
            ?? resolved.first(where: { edits[LibraryPathKey.normalizedFilePath($0.url.path)] != nil })?.url
            ?? resolved.first?.url else {
            return (nil, "Media files for this draft are missing.")
        }

        let key = LibraryPathKey.normalizedFilePath(targetURL.path)
        var grade = edits[key].map { buildGrade(from: $0, for: targetURL, styles: styles) } ?? Grade()
        if edits[key] == nil { grade.input = PreviewMedia.defaultInput(for: targetURL, inherited: nil) }
        do {
            grade = try await engine.preparedGrade(for: targetURL, with: grade)
            if GradeEngine.isVideo(targetURL) {
                let time = grade.reelCover?.time ?? 0
                if grade.timeline.changesPlayback || !grade.shotGrades.isEmpty || grade.stabilisation.enabled {
                    let frame = try await engine.editedVideoFrameWithHDR(from: targetURL, at: time, with: grade)
                    let isHDR = !frame.isGap && ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: frame.hasHDRTransfer, input: grade.input)
                    return (engine.render(frame.image, with: grade, at: frame.time, includeText: true,
                                          pictureOwner: frame.isGap ? nil : frame.pictureOwner,
                                          sourceTime: frame.isGap ? .invalid : frame.sourceTime, sourceIsHDR: isHDR), nil)
                }
                let frame = try await engine.videoFrameWithHDR(from: targetURL, at: time, input: grade.input)
                let isHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: frame.hasHDRTransfer, input: grade.input)
                return (engine.render(frame.image, with: grade, at: frame.time, includeText: true,
                                      sourceTime: CMTime(seconds: frame.time, preferredTimescale: TimelineEdits.timeScale), sourceIsHDR: isHDR), nil)
            }
            grade.input = grade.input.supported(for: targetURL)
            let still = try engine.openStill(targetURL, preview: true, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input)
            return (engine.render(still, with: grade, at: nil, includeText: true), nil)
        } catch {
            return (nil, "Could not render a picture for \(targetURL.lastPathComponent).")
        }
    }

    // MARK: - Grade Hydration & Cache Key

    private static func normalizedEdits(from snapshot: LibrarySnapshot) -> [String: LibrarySnapshot.Edit] {
        Dictionary(snapshot.edits.map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }, uniquingKeysWith: { _, latest in latest })
    }

    private static func buildGrade(from edit: LibrarySnapshot.Edit, for file: URL, styles: [URL]) -> Grade {
        var g = Grade()
        if let look = edit.look {
            if let stock = StockLook(rawValue: look) { g.look = Cube(stock: stock) }
            else if let cube = try? Cube(file: URL(fileURLWithPath: look), library: styles) { g.look = cube; g.layerStyles[look] = cube }
        }
        if let tech = edit.technical, let cube = try? Cube(file: URL(fileURLWithPath: tech), library: styles) {
            g.technicalLook = cube; g.layerStyles[tech] = cube
        }
        g.autoMode = AutoMode(rawValue: edit.auto) ?? .folderDefault
        g.autoBias = edit.autoBias; g.shotMatch = edit.shotMatch
        g.retouch = edit.retouch ?? []; g.retouchOperations = edit.retouchOperations ?? []
        g.input = InputProfile(rawValue: edit.input) ?? PreviewMedia.defaultInput(for: file, inherited: nil)
        g.rendering = edit.rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
        g.strength = edit.strength; g.lookLink = edit.lookLink
        if let named = FrameCrop(rawValue: edit.crop == "original" ? "Original" : edit.crop) { g.crop = named }
        else if let ratio = FrameCrop.parseRatio(edit.crop) { g.crop = .custom; g.customCropRatio = ratio }
        if let r = edit.customCropRatio { g.customCropRatio = r }
        g.cropRectangle = edit.rectangle
        if let v = edit.cropVariants { g.cropVariants = v }
        if let v = edit.geometry { g.geometry = v }
        if let v = edit.stabilisation { g.stabilisation = v }
        if let v = edit.clipMotion { g.clipMotion = v }
        if let v = edit.videoFX { g.videoFX = v }
        if let v = edit.picture { g.picture = v }
        if let layers = edit.styleLayers {
            g.styleLayers = layers
            for key in Set(layers.compactMap(\.styleKey)) where StockLook(rawValue: key) == nil && g.layerStyles[key] == nil {
                if let cube = try? Cube(file: URL(fileURLWithPath: key), library: styles) { g.layerStyles[key] = cube }
            }
        }
        if let v = edit.textOverlays { g.textOverlays = v }
        if let v = edit.timeline { g.timeline = v }
        if let v = edit.shotGrades { g.shotGrades = v }
        if let v = edit.audio { g.audio = v }
        g.reelCover = edit.reelCover
        return g
    }

    private static func encodeThumbnailJPEG(_ image: CIImage, context: CIContext) -> Data? {
        let extent = image.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite, extent.width > 0, extent.height > 0 else { return nil }
        let longEdge = max(extent.width, extent.height)
        let sized: CIImage
        if longEdge > maxLongEdge {
            let scale = maxLongEdge / longEdge
            sized = PreviewMedia.downscale(
                image, scaleX: scale, scaleY: scale,
                targetSize: CGSize(width: max(1, (extent.width * scale).rounded()), height: max(1, (extent.height * scale).rounded()))
            )
        } else {
            sized = image
        }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: sized.withoutFileDetails, colorSpace: GradeEngine.sRGB, options: [quality: 0.8])
    }

    private static func cacheKey(for packageURL: URL) -> String {
        let watched = [
            ProjectPackageLayout.manifestFileName, ProjectPackageLayout.editsDatabaseFileName,
            "\(ProjectPackageLayout.editsDatabaseFileName)-wal", ProjectPackageLayout.unifyStateFileName,
            ProjectPackageLayout.compositeProjectFileName, ProjectPackageLayout.thumbnailFileName,
        ]
        var parts = ["v1", LibraryPathKey.normalizedFolderPath(packageURL.path)]
        for name in watched {
            if let info = FileStatIdentity.stat(at: packageURL.appending(path: name)) {
                parts.append("\(name):\(info.device):\(info.inode):\(info.size):\(info.mtimeSeconds).\(info.mtimeNanoseconds)")
            } else {
                parts.append("\(name):absent")
            }
        }
        return SHA256Hex.hash(Data(parts.joined(separator: "|").utf8))
    }
}
