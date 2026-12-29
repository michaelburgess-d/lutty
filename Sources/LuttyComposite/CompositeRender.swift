@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Probed media metadata for one `CompositeSource`.
public struct CompositeSourceProbe: Equatable, Sendable {
    public let sourceID: String
    public let url: URL
    public let isStillImage: Bool
    public let duration: CMTime?
    public let naturalSize: CGSize?
    public let hasVideo: Bool
    public let hasAudio: Bool
    public let nominalFrameRate: Double?
    public let transfer: VideoTransfer?

    public init(
        sourceID: String,
        url: URL,
        isStillImage: Bool,
        duration: CMTime? = nil,
        naturalSize: CGSize? = nil,
        hasVideo: Bool = false,
        hasAudio: Bool = false,
        nominalFrameRate: Double? = nil,
        transfer: VideoTransfer? = nil
    ) {
        self.sourceID = sourceID
        self.url = url
        self.isStillImage = isStillImage
        self.duration = duration
        self.naturalSize = naturalSize
        self.hasVideo = hasVideo
        self.hasAudio = hasAudio
        self.nominalFrameRate = nominalFrameRate
        self.transfer = transfer
    }
}

/// Offline frame rendering and multi-source export engine for `CompositePlan`,
/// built directly on `CompositionSourceReaderPool`, `CompositionAudioMixer`, `CompositionExportPipeline`,
/// and `CompositeRenderer`.
public enum CompositeRender {
    /// Inspects a single `CompositeSource` on disk for duration, still-image classification,
    /// dimensions, audio tracks, frame rate, and video transfer metadata.
    public static func probeSource(
        _ source: CompositeSource,
        baseDirectory: URL? = nil
    ) async throws -> CompositeSourceProbe {
        try Task.checkCancellation()
        let url = source.resolvedURL(relativeTo: baseDirectory)
        let isStill = source.isStillImage || MediaFormats.isStill(url)
        if isStill {
            let imageSize = probeStillSize(at: url)
            return CompositeSourceProbe(
                sourceID: source.id,
                url: url,
                isStillImage: true,
                duration: source.durationSeconds.map { TimelineEdits.roundedTime($0) },
                naturalSize: imageSize,
                hasVideo: imageSize != nil,
                hasAudio: false,
                nominalFrameRate: nil,
                transfer: nil
            )
        }

        let asset: AVURLAsset
        if MediaFormats.isVideo(url) {
            let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
            asset = prepared.makeAsset(preciseTiming: true)
        } else {
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }

        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        var naturalSize: CGSize?
        var nominalFPS: Double?
        var transfer: VideoTransfer?

        if let videoTrack = videoTracks.first {
            let (size, transform, descriptions, rate) = try await videoTrack.load(
                .naturalSize, .preferredTransform, .formatDescriptions, .nominalFrameRate
            )
            let geometry = VideoFrameGeometry(naturalSize: size, orientation: transform)
            naturalSize = geometry.bounds.size
            nominalFPS = (rate.isFinite && rate > 0) ? Double(rate) : nil
            transfer = VideoTransfer.of(descriptions)
        }

        let validDuration = (duration.isNumeric && duration > .zero) ? duration : nil
        return CompositeSourceProbe(
            sourceID: source.id,
            url: url,
            isStillImage: false,
            duration: validDuration,
            naturalSize: naturalSize,
            hasVideo: !videoTracks.isEmpty,
            hasAudio: !audioTracks.isEmpty,
            nominalFrameRate: nominalFPS,
            transfer: transfer
        )
    }

    /// Inspects every source in `project` on disk for duration, still-image classification,
    /// dimensions, audio tracks, frame rate, and video transfer metadata.
    /// Sibling virtual region sources pointing to the same canonical file are probed only once.
    public static func probeSourceMetadata(
        for project: CompositeProject,
        baseDirectory: URL? = nil
    ) async throws -> [String: CompositeSourceProbe] {
        let effectiveBase = effectiveBaseDirectory(for: project, override: baseDirectory)
        var probes: [String: CompositeSourceProbe] = [:]
        probes.reserveCapacity(project.sources.count)
        var cacheByCanonicalPath: [String: CompositeSourceProbe] = [:]

        for source in project.sources {
            try Task.checkCancellation()
            let url = source.resolvedURL(relativeTo: effectiveBase)
            let key = "\(url.standardizedFileURL.path)|\(source.isStillImage)"
            if let cached = cacheByCanonicalPath[key] {
                probes[source.id] = CompositeSourceProbe(
                    sourceID: source.id,
                    url: cached.url,
                    isStillImage: cached.isStillImage,
                    duration: cached.isStillImage
                        ? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
                        : cached.duration,
                    naturalSize: cached.naturalSize,
                    hasVideo: cached.hasVideo,
                    hasAudio: cached.hasAudio,
                    nominalFrameRate: cached.nominalFrameRate,
                    transfer: cached.transfer
                )
            } else {
                let probed = try await probeSource(source, baseDirectory: effectiveBase)
                cacheByCanonicalPath[key] = probed
                probes[source.id] = probed
            }
        }

        return probes
    }

    /// Inspects every source in `project` individually so a missing or corrupt file does not discard
    /// probed metadata for valid sibling sources. Sibling regions sharing one canonical file probe once.
    public static func probeSourceMetadataResilient(
        for project: CompositeProject,
        baseDirectory: URL? = nil
    ) async -> (probes: [String: CompositeSourceProbe], failures: [(sourceID: String, errorDescription: String)]) {
        let effectiveBase = effectiveBaseDirectory(for: project, override: baseDirectory)
        var probes: [String: CompositeSourceProbe] = [:]
        probes.reserveCapacity(project.sources.count)
        var failures: [(sourceID: String, errorDescription: String)] = []
        var cacheByCanonicalPath: [String: CompositeSourceProbe] = [:]
        var failedByCanonicalPath: [String: String] = [:]

        for source in project.sources {
            if Task.isCancelled { break }
            let url = source.resolvedURL(relativeTo: effectiveBase)
            let key = "\(url.standardizedFileURL.path)|\(source.isStillImage)"
            if let cached = cacheByCanonicalPath[key] {
                probes[source.id] = CompositeSourceProbe(
                    sourceID: source.id,
                    url: cached.url,
                    isStillImage: cached.isStillImage,
                    duration: cached.isStillImage
                        ? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
                        : cached.duration,
                    naturalSize: cached.naturalSize,
                    hasVideo: cached.hasVideo,
                    hasAudio: cached.hasAudio,
                    nominalFrameRate: cached.nominalFrameRate,
                    transfer: cached.transfer
                )
                continue
            }
            if let err = failedByCanonicalPath[key] {
                failures.append((source.id, err))
                continue
            }
            do {
                let probed = try await probeSource(source, baseDirectory: effectiveBase)
                cacheByCanonicalPath[key] = probed
                probes[source.id] = probed
            } catch is CancellationError {
                break
            } catch {
                let reason = FailureText.loggedReason(for: error, doing: "read a Composite source")
                failedByCanonicalPath[key] = reason
                failures.append((source.id, reason))
            }
        }

        return (probes, failures)
    }

    /// Refuses a replaced screen while Hide Participants is on. It is another recording, drawn after everything is covered, and
    /// nobody has looked for people in it.
    private static func refuseUncheckedReplacements(
        in project: CompositeProject, sourceEdits: [String: CompositeSourceEditOverrides]
    ) throws {
        guard project.hideIgnoredRegions else { return }
        for source in project.sources where source.role.isVisual {
            guard sourceEdits[source.id]?.grade?.pictureReplacements.isEmpty == false else { continue }
            let name = URL(fileURLWithPath: source.path).itemName
            throw LuttyError.message("“\(name)” has a replaced screen, which Hide Participants can’t check for people. "
                + "Export “\(name)” from Video and use that movie here, or turn off Hide Participants.")
        }
    }

    /// Renders a single composited frame of `plan` at `masterTime` in `GradeEngine.rec709` working space.
    public static func renderFrame(
        plan: CompositePlan,
        at masterTime: CMTime,
        baseDirectory: URL? = nil,
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        tokenContext: TextTokenContext? = nil,
        engine: GradeEngine = GradeEngine()
    ) async throws -> CIImage {
        let canvas = CGRect(origin: .zero, size: plan.canvasSize)
        guard let state = plan.frameState(at: masterTime) else {
            return CIImage(color: .black).cropped(to: canvas)
        }

        try refuseUncheckedReplacements(in: plan.project, sourceEdits: sourceEdits)
        let effectiveBase = effectiveBaseDirectory(for: plan.project, override: baseDirectory)
        var neededSourceIDs: Set<String> = []
        for sample in state.slotSamples.values {
            neededSourceIDs.insert(sample.sourceID)
        }
        for sample in state.outgoingSlotSamples.values {
            neededSourceIDs.insert(sample.sourceID)
        }
        if case let .blurredSource(id) = state.scene.titleCard?.background {
            neededSourceIDs.insert(id)
        }
        if case let .blurredSource(id) = state.outgoingScene?.titleCard?.background {
            neededSourceIDs.insert(id)
        }

        let neededSources = neededSourceIDs.sorted().compactMap { plan.project.source(forID: $0) }
        let replacementSessions = try await openPictureReplacementSessions(for: neededSources, baseDirectory: effectiveBase, sourceEdits: sourceEdits)
        defer { replacementSessions.values.forEach { $0.close() } }

        let prefer422 = plan.project.output.codec.isProRes
        let (descriptors, decodeSlotBySourceID, stillImages) = try buildSharedMediaBindings(
            for: neededSources,
            baseDirectory: effectiveBase,
            sourceEdits: sourceEdits,
            prefer422: prefer422,
            engine: engine
        )

        let preloadedCardImages = preloadTitleCardImages(
            for: [state.scene, state.outgoingScene].compactMap { $0 },
            baseDirectory: effectiveBase,
            engine: engine
        )
        let activeLayouts = [state.scene.layout, state.outgoingScene?.layout].compactMap { $0 } + plan.project.customLayouts
        let preloadedLayoutAssets = preloadLayoutAssets(
            for: activeLayouts,
            baseDirectory: effectiveBase,
            engine: engine
        )

        let pool: CompositionSourceReaderPool? = descriptors.isEmpty
            ? nil
            : try await CompositionSourceReaderPool.open(sources: descriptors, engine: engine)
        defer { pool?.close() }

        let renderer = CompositePlanFrameRenderer(
            plan: plan,
            pool: pool,
            decodeSlotBySourceID: decodeSlotBySourceID,
            stillImages: stillImages,
            preloadedCardImages: preloadedCardImages,
            preloadedBorderImages: preloadedLayoutAssets.borderImages,
            preloadedPartImages: preloadedLayoutAssets.partImages,
            sourceEdits: sourceEdits,
            pictureReplacementSessions: replacementSessions,
            tokenContext: tokenContext,
            baseDirectory: effectiveBase,
            engine: engine
        )
        return try renderer.renderFrame(at: masterTime, frameIndex: 0)
    }

    /// Exports `plan` atomically to `destination` using `CompositionSourceReaderPool`, `CompositeRenderer`,
    /// `CompositionAudioMixer`, and `CompositionExportPipeline`.
    public static func export(
        plan: CompositePlan,
        to destination: URL,
        baseDirectory: URL? = nil,
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        tokenContext: TextTokenContext? = nil,
        includeChapters: Bool = true,
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> CompositionExportResult {
        try Task.checkCancellation()
        let effectiveBase = effectiveBaseDirectory(for: plan.project, override: baseDirectory)
        if let blocker = CompositeRegions.exportPrivacyBlocker(for: plan, baseDirectory: effectiveBase) {
            throw CompositeExportPrivacyRefusedError(blocker: blocker)
        }
        try CompositePlanner.requireRecordedSync(plan, sourceEdits: sourceEdits)
        try refuseUncheckedReplacements(in: plan.project, sourceEdits: sourceEdits)
        let engine = GradeEngine(context: GradeEngine.overlappedContext())

        // 1. Refuse clips with replaced voice, validate screen replacements, and open shared readers.
        for source in plan.project.sources {
            if let audio = sourceEdits[source.id]?.audioEdits {
                let url = source.resolvedURL(relativeTo: effectiveBase)
                try VoiceReplacementMixer.refuseUnsupportedExport(
                    clipName: url.itemName, audio: audio, exportKind: "Composite"
                )
            }
        }
        let visualSources = plan.project.sources.filter(\.role.isVisual)
        let replacementSessions = try await openPictureReplacementSessions(for: visualSources, baseDirectory: effectiveBase, sourceEdits: sourceEdits)
        defer { replacementSessions.values.forEach { $0.close() } }

        let prefer422 = plan.project.output.codec.isProRes
        let (descriptors, decodeSlotBySourceID, stillImages) = try buildSharedMediaBindings(
            for: visualSources,
            baseDirectory: effectiveBase,
            sourceEdits: sourceEdits,
            prefer422: prefer422,
            engine: engine
        )

        let preloadedCardImages = preloadTitleCardImages(
            for: plan.scenes,
            baseDirectory: effectiveBase,
            engine: engine
        )
        let allLayouts = plan.scenes.map(\.layout) + plan.project.customLayouts
        let preloadedLayoutAssets = preloadLayoutAssets(
            for: allLayouts,
            baseDirectory: effectiveBase,
            engine: engine
        )

        let pool: CompositionSourceReaderPool? = descriptors.isEmpty
            ? nil
            : try await CompositionSourceReaderPool.open(sources: descriptors, engine: engine)
        defer { pool?.close() }

        // 2. Open `CompositionAudioMixer` when active audio voices exist. Speech is measured here, so every export
        // sounds the same however its plan was made. The preview has usually cached it.
        let speechRanges = try await CompositeAnalysis.measurePrimaryVoiceSpeechRanges(
            for: plan.project, sourceDurations: plan.sourceDurations, sourceEdits: sourceEdits, baseDirectory: effectiveBase)
        let plannedVoices = CompositePlanner.audioVoices(of: plan, sourceEdits: sourceEdits, speechRanges: speechRanges)
        let audioVoices: [CompositionAudioVoice] = plannedVoices.compactMap { planned in
            guard let source = plan.project.source(forID: planned.sourceID) else { return nil }
            let url = source.resolvedURL(relativeTo: effectiveBase)
            return CompositionAudioVoice(
                id: SourceSlotID(planned.sourceID),
                url: url,
                timeMap: planned.timeMap,
                masterOffset: planned.masterOffset,
                audioEdits: planned.audioEdits,
                gainEnvelope: planned.gainEnvelope,
                baseGain: planned.baseGain,
                fadeInDuration: planned.fadeInDuration,
                fadeOutDuration: planned.fadeOutDuration
            )
        }

        let mixer: CompositionAudioMixer? = audioVoices.isEmpty
            ? nil
            : try await CompositionAudioMixer.open(
                voices: audioVoices,
                duration: plan.duration,
                ceilingDB: plan.ceilingDB
            )
        defer { mixer?.close() }

        // 3. Export via `CompositionExportPipeline` driving `CompositeRenderer.compose(...)`.
        let frameRenderer = CompositePlanFrameRenderer(
            plan: plan,
            pool: pool,
            decodeSlotBySourceID: decodeSlotBySourceID,
            stillImages: stillImages,
            preloadedCardImages: preloadedCardImages,
            preloadedBorderImages: preloadedLayoutAssets.borderImages,
            preloadedPartImages: preloadedLayoutAssets.partImages,
            sourceEdits: sourceEdits,
            pictureReplacementSessions: replacementSessions,
            tokenContext: tokenContext,
            baseDirectory: effectiveBase,
            engine: engine
        )

        return try await CompositionExportPipeline.export(
            duration: plan.duration,
            frameRate: plan.frameRate,
            canvasSize: plan.canvasSize,
            delivery: plan.project.output.deliverySettings,
            video: frameRenderer,
            audio: mixer,
            chapters: includeChapters ? plan.exportChapters : [],
            to: destination,
            engine: engine,
            progress: progress
        )
    }

    // MARK: - Private Helpers

    private static func openPictureReplacementSessions(
        for sources: [CompositeSource], baseDirectory: URL?, sourceEdits: [String: CompositeSourceEditOverrides]
    ) async throws -> [String: PictureReplacementSession] {
        var sessions: [String: PictureReplacementSession] = [:], ok = false
        defer { if !ok { sessions.values.forEach { $0.close() } } }
        for source in sources where source.role.isVisual {
            let url = source.resolvedURL(relativeTo: baseDirectory)
            if GradeEngine.isVideo(url), let g = sourceEdits[source.id]?.effectiveVisualGrade(),
               let s = try await PictureReplacementRenderer.openForExport(of: g, clipURL: url) { sessions[source.id] = s }
        }
        ok = true; return sessions
    }

    private struct SharedDecodeKey: Hashable {
        let canonicalPath: String
        let inputProfile: InputProfile
        let prefer422: Bool
        let offsetMillis: Int64
        let trimStartMillis: Int64?
        let trimEndMillis: Int64?
        let removedRanges: [CompositeRemovedRange]
        let hasCustomTimeMap: Bool
    }

    private struct SharedStillKey: Hashable {
        let canonicalPath: String
        let inputProfile: InputProfile
    }

    /// Deduplicates `CompositionSourceDescriptor` entries and still-image loads by canonical parent file path
    /// so multiple virtual regions carved from one recording share a single decoder in `CompositionSourceReaderPool`.
    private static func buildSharedMediaBindings(
        for sources: [CompositeSource],
        baseDirectory: URL?,
        sourceEdits: [String: CompositeSourceEditOverrides],
        prefer422: Bool,
        engine: GradeEngine
    ) throws -> (
        descriptors: [CompositionSourceDescriptor],
        decodeSlotBySourceID: [String: SourceSlotID],
        stillImages: [String: CIImage]
    ) {
        var descriptors: [CompositionSourceDescriptor] = []
        var decodeSlotBySourceID: [String: SourceSlotID] = [:]
        var slotByKey: [SharedDecodeKey: SourceSlotID] = [:]
        var stillImages: [String: CIImage] = [:]
        var stillByKey: [SharedStillKey: CIImage] = [:]

        for source in sources {
            try Task.checkCancellation()
            let url = source.resolvedURL(relativeTo: baseDirectory)
            let canonicalPath = url.standardizedFileURL.path
            let profile = sourceEdits[source.id]?.inputProfile ?? source.inputProfile ?? .display

            if source.isStillImage || MediaFormats.isStill(url) {
                let key = SharedStillKey(canonicalPath: canonicalPath, inputProfile: profile)
                if let cached = stillByKey[key] {
                    stillImages[source.id] = cached
                } else {
                    guard let image = loadNormalizedStill(url: url, inputProfile: profile, engine: engine) else {
                        throw LuttyError.message("Could not decode \(url.itemName).")
                    }
                    stillByKey[key] = image
                    stillImages[source.id] = image
                }
            } else if source.role.isVisual {
                let offsetMillis = Int64((source.offsetSeconds * 1000.0).rounded())
                let trimStartMillis = source.trimStartSeconds.map { Int64(($0 * 1000.0).rounded()) }
                let trimEndMillis = source.trimEndSeconds.map { Int64(($0 * 1000.0).rounded()) }
                let hasCustomTimeMap = sourceEdits[source.id]?.timeMap != nil
                let key = SharedDecodeKey(
                    canonicalPath: canonicalPath,
                    inputProfile: profile,
                    prefer422: prefer422,
                    offsetMillis: offsetMillis,
                    trimStartMillis: trimStartMillis,
                    trimEndMillis: trimEndMillis,
                    removedRanges: source.removedRanges,
                    hasCustomTimeMap: hasCustomTimeMap
                )
                if let sharedSlot = slotByKey[key] {
                    decodeSlotBySourceID[source.id] = sharedSlot
                } else {
                    let slot = SourceSlotID(source.id)
                    slotByKey[key] = slot
                    decodeSlotBySourceID[source.id] = slot
                    descriptors.append(CompositionSourceDescriptor(
                        slotID: slot,
                        url: url,
                        inputProfile: profile,
                        prefer422PixelFormat: prefer422
                    ))
                }
            }
        }

        return (descriptors, decodeSlotBySourceID, stillImages)
    }

    private static func effectiveBaseDirectory(for project: CompositeProject, override: URL?) -> URL? {
        if let override {
            return override.standardizedFileURL
        }
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return nil
    }

    private static func probeStillSize(at url: URL) -> CGSize? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = props[kCGImagePropertyPixelHeight] as? CGFloat,
           width > 0, height > 0 {
            if let orientationRaw = props[kCGImagePropertyOrientation] as? UInt32,
               [5, 6, 7, 8].contains(orientationRaw) {
                return CGSize(width: height, height: width)
            }
            return CGSize(width: width, height: height)
        }
        let ext = url.pathExtension.lowercased()
        if (ext == "svg" || ext == "pdf"),
           let cgImage = RecordLayoutAssetStore.rasterizeVectorAsset(at: url) {
            return CGSize(width: cgImage.width, height: cgImage.height)
        }
        return nil
    }

    /// Loads a still image from `url`, translates its extent origin to `(0, 0)`, and normalizes untagged
    /// images from sRGB into `GradeEngine.rec709` working space so live preview and offline export match.
    /// Vector `.svg` and `.pdf` files are rasterized via `RecordLayoutAssetStore.rasterizeVectorAsset` with alpha preserved.
    public static func loadNormalizedStill(
        url: URL,
        inputProfile: InputProfile = .display,
        engine: GradeEngine = GradeEngine()
    ) -> CIImage? {
        let ext = url.pathExtension.lowercased()
        var image: CIImage
        if ext == "svg" || ext == "pdf" {
            guard let cgImage = RecordLayoutAssetStore.rasterizeVectorAsset(at: url) else {
                return nil
            }
            image = CIImage(cgImage: cgImage)
        } else {
            let supportedProfile = inputProfile.supported(for: url)
            guard let opened = try? engine.openStill(url, preview: false, input: supportedProfile),
                  !opened.extent.isEmpty else {
                return nil
            }
            image = opened
        }
        guard !image.extent.isEmpty else { return nil }
        if image.extent.origin != .zero, !image.extent.isInfinite {
            image = image.transformed(
                by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
            )
        }
        // Normalize untagged still images as sRGB into the working `GradeEngine.rec709` space;
        // tagged sRGB/P3 images color-match directly into `GradeEngine.rec709` through `engine.context`.
        if image.colorSpace == nil {
            image = image.matchedToWorkingSpace(from: GradeEngine.sRGB) ?? image
        }
        return image
    }

    /// Preloads `.image(path)` title-card backgrounds once per render/export pass using `loadNormalizedStill`.
    public static func preloadTitleCardImages(
        for scenes: [CompositePlannedScene],
        baseDirectory: URL?,
        engine: GradeEngine
    ) -> [String: CIImage] {
        var result: [String: CIImage] = [:]
        for scene in scenes {
            guard case let .image(path) = scene.titleCard?.background else { continue }
            if result[path] != nil { continue }
            let url = CompositeSource.resolveFilePath(path, relativeTo: baseDirectory)
            if let existing = result[url.path] {
                result[path] = existing
                continue
            }
            if let loaded = loadNormalizedStill(url: url, inputProfile: .display, engine: engine) {
                result[path] = loaded
                result[url.path] = loaded
            }
        }
        return result
    }

    /// Preloads `visualBorder` image assets and `.image` `customParts` across `layouts` once per render/export
    /// pass (preserving PNG/HEIC/WebP alpha channels) and registers any referenced custom overlay fonts.
    public static func preloadLayoutAssets(
        for layouts: [CompositeLayout],
        baseDirectory: URL?,
        engine: GradeEngine
    ) -> (borderImages: [String: CIImage], partImages: [String: CIImage]) {
        var borderImages: [String: CIImage] = [:]
        var partImages: [String: CIImage] = [:]

        func preloadBorder(_ spec: VisualBorderSpec?) {
            guard let rawPath = spec?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPath.isEmpty else {
                return
            }
            if borderImages[rawPath] != nil { return }
            let url = RecordLayoutAssetStore.resolveAssetURL(rawPath, relativeTo: baseDirectory)
            if let existing = borderImages[url.path] {
                borderImages[rawPath] = existing
                return
            }
            if let loaded = loadNormalizedStill(url: url, inputProfile: .display, engine: engine) {
                borderImages[rawPath] = loaded
                borderImages[url.path] = loaded
            }
        }

        for layout in layouts {
            for slot in layout.slots {
                preloadBorder(slot.visualBorder)
            }
            if let aspectVariants = layout.aspectVariants {
                for variantSlots in aspectVariants.values {
                    for slot in variantSlots {
                        preloadBorder(slot.visualBorder)
                    }
                }
            }
            if let customParts = layout.customParts {
                for part in customParts {
                    preloadBorder(part.visualBorder)
                    switch part.content {
                    case let .image(rawPath, _):
                        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, partImages[trimmed] == nil else { continue }
                        let url = RecordLayoutAssetStore.resolveAssetURL(trimmed, relativeTo: baseDirectory)
                        if let existing = partImages[url.path] {
                            partImages[trimmed] = existing
                            continue
                        }
                        if let loaded = loadNormalizedStill(url: url, inputProfile: .display, engine: engine) {
                            partImages[trimmed] = loaded
                            partImages[url.path] = loaded
                        }
                    case let .text(spec):
                        if let fontPath = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !fontPath.isEmpty {
                            let fontURL = RecordLayoutAssetStore.resolveAssetURL(fontPath, relativeTo: baseDirectory)
                            _ = RecordLayoutAssetStore.registerFontIfNeeded(at: fontURL)
                        }
                    }
                }
            }
        }

        return (borderImages, partImages)
    }

    /// `CompositionFrameRenderer` adapter pulling frames from `CompositionSourceReaderPool` + still cache
    /// and composing through `CompositeRenderer.compose(...)` (and `crossfade` during transitions).
    private final class CompositePlanFrameRenderer: CompositionFrameRenderer, @unchecked Sendable {
        private struct DecodedFrameKey: Hashable {
            let slotID: SourceSlotID
            let value: CMTimeValue
            let timescale: CMTimeScale
        }

        let plan: CompositePlan
        let pool: CompositionSourceReaderPool?
        let decodeSlotBySourceID: [String: SourceSlotID]
        let stillImages: [String: CIImage]
        let preloadedCardImages: [String: CIImage]
        let preloadedBorderImages: [String: CIImage]
        let preloadedPartImages: [String: CIImage]
        let sourceEdits: [String: CompositeSourceEditOverrides]
        let pictureReplacementSessions: [String: PictureReplacementSession]
        let tokenContext: TextTokenContext?
        let baseDirectory: URL?
        let engine: GradeEngine

        init(
            plan: CompositePlan,
            pool: CompositionSourceReaderPool?,
            decodeSlotBySourceID: [String: SourceSlotID] = [:],
            stillImages: [String: CIImage],
            preloadedCardImages: [String: CIImage],
            preloadedBorderImages: [String: CIImage] = [:],
            preloadedPartImages: [String: CIImage] = [:],
            sourceEdits: [String: CompositeSourceEditOverrides],
            pictureReplacementSessions: [String: PictureReplacementSession] = [:],
            tokenContext: TextTokenContext?,
            baseDirectory: URL?,
            engine: GradeEngine
        ) {
            self.plan = plan
            self.pool = pool
            self.decodeSlotBySourceID = decodeSlotBySourceID
            self.stillImages = stillImages
            self.preloadedCardImages = preloadedCardImages
            self.preloadedBorderImages = preloadedBorderImages
            self.preloadedPartImages = preloadedPartImages
            self.sourceEdits = sourceEdits
            self.pictureReplacementSessions = pictureReplacementSessions
            self.tokenContext = tokenContext
            self.baseDirectory = baseDirectory
            self.engine = engine
        }

        func renderFrame(at masterTime: CMTime, frameIndex: Int) throws -> CIImage {
            let canvas = CGRect(origin: .zero, size: plan.canvasSize)
            guard let state = plan.frameState(at: masterTime) else {
                return CIImage(color: .black).cropped(to: canvas)
            }

            var frameCache: [DecodedFrameKey: (image: CIImage, start: CMTime)] = [:]

            let incomingImage = try renderScene(
                state.scene,
                slotSamples: state.slotSamples,
                masterTime: masterTime,
                canvas: canvas,
                frameCache: &frameCache
            )

            if let outgoingScene = state.outgoingScene, state.transitionProgress < 1.0 {
                let outgoingImage = try renderScene(
                    outgoingScene,
                    slotSamples: state.outgoingSlotSamples,
                    masterTime: masterTime,
                    canvas: canvas,
                    frameCache: &frameCache
                )
                return CompositeRenderer.crossfade(
                    from: outgoingImage,
                    to: incomingImage,
                    progress: state.transitionProgress,
                    canvas: canvas
                )
            }

            return incomingImage
        }

        private func renderScene(
            _ scene: CompositePlannedScene,
            slotSamples: [CompositeSlotRole: CompositeSlotSample],
            masterTime: CMTime,
            canvas: CGRect,
            frameCache: inout [DecodedFrameKey: (image: CIImage, start: CMTime)]
        ) throws -> CIImage {
            var slotImages: [CompositeSlotRole: CIImage] = [:]
            slotImages.reserveCapacity(slotSamples.count)

            for (role, sample) in slotSamples {
                if let image = try fetchSourceImage(
                    sourceID: sample.sourceID,
                    sample: sample.sampleTime,
                    frameCache: &frameCache
                ) {
                    slotImages[role] = image
                }
            }

            var blurredSources: [String: CIImage] = [:]
            if case let .blurredSource(blurredID) = scene.titleCard?.background {
                let sampleTime = plan.blurredCardSample(forSourceID: blurredID, at: masterTime)
                if let image = try fetchSourceImage(sourceID: blurredID, sample: sampleTime, frameCache: &frameCache) {
                    blurredSources[blurredID] = image
                }
            }

            let annotationContext = CompositeAnnotationRenderContext.make(
                plan: plan,
                slotSamples: slotSamples,
                masterTime: masterTime
            )

            return CompositeRenderer.compose(
                layout: scene.layout,
                sources: slotImages,
                canvas: canvas,
                focusRegions: scene.focusRegionsByRole,
                titleCard: scene.titleCard,
                tokenContext: tokenContext,
                blurredBackgroundSources: blurredSources,
                preloadedCardImages: preloadedCardImages,
                preloadedBorderImages: preloadedBorderImages,
                preloadedPartImages: preloadedPartImages,
                baseDirectory: baseDirectory,
                drawShadows: true,
                annotationContext: annotationContext,
                engine: engine
            )
        }

        private func fetchSourceImage(
            sourceID: String,
            sample: SourceSampleTime,
            frameCache: inout [DecodedFrameKey: (image: CIImage, start: CMTime)]
        ) throws -> CIImage? {
            let sourceTime = sample.sourceTime
            let rawImage: CIImage?
            var frameStart: CMTime?
            if let still = stillImages[sourceID] {
                rawImage = still
            } else if let pool {
                let sharedSlotID = decodeSlotBySourceID[sourceID] ?? SourceSlotID(sourceID)
                let cacheKey = DecodedFrameKey(
                    slotID: sharedSlotID,
                    value: sourceTime.value,
                    timescale: sourceTime.timescale
                )
                if let cached = frameCache[cacheKey] {
                    (rawImage, frameStart) = (cached.image, cached.start)
                } else if let decoded = try pool.timedFrame(for: sharedSlotID, at: sourceTime) {
                    frameCache[cacheKey] = decoded
                    (rawImage, frameStart) = (decoded.image, decoded.start)
                } else {
                    rawImage = nil
                }
            } else {
                rawImage = nil
            }
            guard var image = rawImage, let source = plan.project.source(forID: sourceID) else { return nil }

            let overrides = sourceEdits[sourceID]
            var visualGrade = overrides?.effectiveVisualGrade()
            visualGrade?.pictureReplacementSession = pictureReplacementSessions[sourceID]
            let gradeTime = overrides?.gradeTime(
                for: sample, cutMap: plan.cutMap(forSourceID: sourceID))
            var isReplaced = false
            if var grade = visualGrade {
                isReplaced = CompositeSourceEditOverrides.drawReplacedScreen(on: &image, grade: &grade, at: gradeTime, engine: engine)
                visualGrade = grade
            }

            image = CompositeRenderer.prepareSourceImage(
                image,
                source: source,
                in: plan.project,
                at: sourceTime.isNumeric ? sourceTime.seconds : -1,
                frameStart: frameStart?.seconds,
                baseDirectory: baseDirectory
            )

            if let grade = visualGrade {
                let sharedSlotID = decodeSlotBySourceID[sourceID] ?? SourceSlotID(sourceID)
                let hasHDRTransfer = !isReplaced && stillImages[sourceID] == nil
                    && (pool?.info(for: sharedSlotID)?.transfer.isHDR == true)
                let sourceIsHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: hasHDRTransfer, input: grade.input)
                image = engine.render(image, with: grade, at: gradeTime, sourceTime: sourceTime, sourceIsHDR: sourceIsHDR)
                try grade.pictureReplacementSession?.checkFailure()
                if image.extent.origin != .zero, !image.extent.isInfinite {
                    image = image.transformed(
                        by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
                    )
                }
            }
            return image
        }
    }
}
