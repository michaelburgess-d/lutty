@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyCore
import MetalKit
import os
import SwiftUI

/// Route A live multi-source preview engine for Record › Composite (Plan 80 Stage 1).
///
/// Owns one `AVPlayer` + `AVPlayerItemVideoOutput` per active video source (plus a normalized still-image
/// cache and audio players for active `CompositePlan.audioVoices`), synchronised to `CompositePlan.clock`
/// (`MultiSourceTimelineClock`). Every decoded `CVPixelBuffer` passes through
/// `VideoFrameGeometry.present(pixels, using: engine, input: effectiveInput)` into `GradeEngine.rec709`
/// working space and renders through the **exact same** `CompositeRenderer.compose(...)` and
/// `CompositeRenderer.crossfade(...)` functions used by offline `CompositeRender.export(...)`.
@MainActor
final class CompositePlaybackEngine: ObservableObject {
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published private(set) var halfScaleActive = false
    @Published private(set) var thumbnailRevision: UInt64 = 0
    @Published private(set) var activeSceneID: String?

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let engine: GradeEngine

    private final class PlayerSlot {
        let sourceID: String
        let url: URL
        let role: CompositeSourceRole
        var inputProfile: InputProfile
        var prepared: MediaFormats.PreparedVideo?
        let player: AVPlayer
        let videoOutput: AVPlayerItemVideoOutput?
        let geometry: VideoFrameGeometry?
        let trackTransfer: VideoTransfer
        var lastNormalizedImage: CIImage?
        var lastFrameHadHDRTransform = false
        var lastFetchedSourceTime: CMTime?
        var hasAudio: Bool
        var audioActive = false
        var audioVolume: Float = 1.0

        init(
            sourceID: String,
            url: URL,
            role: CompositeSourceRole,
            inputProfile: InputProfile,
            prepared: MediaFormats.PreparedVideo?,
            player: AVPlayer,
            videoOutput: AVPlayerItemVideoOutput?,
            geometry: VideoFrameGeometry?,
            trackTransfer: VideoTransfer,
            hasAudio: Bool
        ) {
            self.sourceID = sourceID
            self.url = url
            self.role = role
            self.inputProfile = inputProfile
            self.prepared = prepared
            self.player = player
            self.videoOutput = videoOutput
            self.geometry = geometry
            self.trackTransfer = trackTransfer
            self.hasAudio = hasAudio
        }

        func tearDown() {
            player.pause()
            if let videoOutput, let item = player.currentItem {
                item.remove(videoOutput)
            }
            player.replaceCurrentItem(with: nil)
            lastNormalizedImage = nil
            lastFrameHadHDRTransform = false
            lastFetchedSourceTime = nil
            prepared = nil
        }
    }

    private struct SourceKey: Equatable {
        let url: URL
        let isStill: Bool
        let role: CompositeSourceRole
        let inputProfile: InputProfile
    }

    private struct LayoutThumbnailCacheKey: Hashable {
        let layout: CompositeLayout
        let width: Int
        let height: Int
        let focusSourceID: String?
        let secondarySourceID: String?
        let titleCard: CompositeTitleCard?
        let revision: UInt64
    }

    private var plan: CompositePlan?
    private var sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    private var baseDirectory: URL?
    private var tokenContext: TextTokenContext?

    private final class TeardownBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var timer: Timer?
        private var loadTask: Task<Void, Never>?

        func setTimer(_ newTimer: Timer?) {
            lock.lock()
            let previous = timer
            timer = newTimer
            lock.unlock()
            if previous !== newTimer { previous?.invalidate() }
        }

        func setLoadTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = loadTask
            loadTask = task
            lock.unlock()
            previous?.cancel()
        }

        func tearDown() {
            lock.lock()
            let existingTimer = timer
            let existingTask = loadTask
            timer = nil
            loadTask = nil
            lock.unlock()
            existingTask?.cancel()
            if let existingTimer {
                if Thread.isMainThread {
                    existingTimer.invalidate()
                } else {
                    DispatchQueue.main.async { existingTimer.invalidate() }
                }
            }
        }
    }

    private var slots: [String: PlayerSlot] = [:]
    private var stillImages: [String: CIImage] = [:]
    private var preloadedCardImages: [String: CIImage] = [:]
    private var preloadedBorderImages: [String: CIImage] = [:]
    private var preloadedPartImages: [String: CIImage] = [:]
    private var loadedLayoutAssetPaths: Set<String> = []
    private var loadedKeys: [String: SourceKey] = [:]
    private var layoutThumbnailCache: [LayoutThumbnailCacheKey: NSImage] = [:]
    private var lastThumbnailCacheRevision: UInt64 = 0
    private var loadTask: Task<Void, Never>? {
        didSet { teardownBox.setLoadTask(loadTask) }
    }
    private var loadGeneration: UInt64 = 0

    private var playbackTimer: Timer? {
        didSet { teardownBox.setTimer(playbackTimer) }
    }
    private let teardownBox = TeardownBox()
    private var playAnchorHostTime: CFTimeInterval = 0
    private var playAnchorMasterTime: Double = 0
    private var seekRevision: UInt64 = 0

    weak var metalView: CompositeCanvasMTKView?

    init() {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        let queue = mtlDevice?.makeCommandQueue()
        self.device = mtlDevice
        self.commandQueue = queue
        if let queue {
            self.engine = GradeEngine(context: CIContext(mtlCommandQueue: queue, options: GradeEngine.contextOptions))
        } else {
            self.engine = GradeEngine()
        }
    }

    deinit {
        teardownBox.tearDown()
    }

    // MARK: - Plan & Source Sync

    /// Updates the engine with a newly compiled `CompositePlan`.
    /// Existing `AVPlayer`s whose source URL did not change are preserved so layout switches, scene cuts,
    /// focus cycling, and title card edits happen instantaneously with zero decode teardown.
    func update(
        plan: CompositePlan?,
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        baseDirectory: URL? = nil,
        tokenContext: TextTokenContext? = nil
    ) {
        self.plan = plan
        self.sourceEdits = sourceEdits
        self.baseDirectory = baseDirectory
        self.tokenContext = tokenContext

        guard let plan else {
            pause()
            tearDownAllSlots()
            duration = 0
            currentTime = 0
            halfScaleActive = false
            activeSceneID = nil
            loadError = nil
            requestRedraw()
            return
        }

        let newDuration = plan.duration.isNumeric && plan.duration.seconds.isFinite
            ? max(0, plan.duration.seconds)
            : 0
        duration = newDuration
        if currentTime > newDuration {
            currentTime = newDuration
        }
        updateActiveSceneID(for: currentTime, in: plan)
        halfScaleActive = plan.project.output.halfScalePreview && isPlaying

        let effectiveBase = baseDirectory ?? plan.project.sourceSessionDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        }

        // Remove stale sources no longer in the project.
        let activeIDs = Set(plan.project.sources.map(\.id))
        for existingID in Array(loadedKeys.keys) where !activeIDs.contains(existingID) {
            slots[existingID]?.tearDown()
            slots.removeValue(forKey: existingID)
            stillImages.removeValue(forKey: existingID)
            loadedKeys.removeValue(forKey: existingID)
        }

        // Update input profiles and audio routing on already-loaded slots without reloading players.
        let voicesByID = Dictionary(uniqueKeysWithValues: plan.audioVoices.map { ($0.sourceID, $0) })
        var sourcesNeedingLoad: [CompositeSource] = []

        for source in plan.project.sources {
            let url = source.resolvedURL(relativeTo: effectiveBase)
            let isStill = source.isStillImage || MediaFormats.isStill(url)
            let desiredProfile = sourceEdits[source.id]?.inputProfile ?? source.inputProfile ?? .display
            let desiredKey = SourceKey(url: url, isStill: isStill, role: source.role, inputProfile: desiredProfile)

            if loadedKeys[source.id] == desiredKey {
                if let slot = slots[source.id] {
                    applyAudioSettings(to: slot, voice: voicesByID[source.id])
                }
            } else if !isStill,
                      let existingKey = loadedKeys[source.id],
                      existingKey.url == url,
                      existingKey.isStill == false,
                      existingKey.role == source.role,
                      let slot = slots[source.id] {
                slot.inputProfile = desiredProfile
                slot.lastNormalizedImage = nil
                loadedKeys[source.id] = desiredKey
                applyAudioSettings(to: slot, voice: voicesByID[source.id])
            } else {
                slots[source.id]?.tearDown()
                slots.removeValue(forKey: source.id)
                stillImages.removeValue(forKey: source.id)
                loadedKeys.removeValue(forKey: source.id)
                sourcesNeedingLoad.append(source)
            }
        }

        // Track `.image(path)` title-card backgrounds referenced by scenes in this plan.
        var desiredCardImagePaths: Set<String> = []
        var cardImagesNeedingLoad: [(rawPath: String, url: URL)] = []
        var seenCardURLs: Set<String> = []
        for scene in plan.scenes {
            guard case let .image(path) = scene.titleCard?.background else { continue }
            let url = CompositeSource.resolveFilePath(path, relativeTo: effectiveBase)
            desiredCardImagePaths.insert(path)
            desiredCardImagePaths.insert(url.path)
            if preloadedCardImages[path] == nil && preloadedCardImages[url.path] == nil && seenCardURLs.insert(url.path).inserted {
                cardImagesNeedingLoad.append((path, url))
            }
        }
        for existingPath in Array(preloadedCardImages.keys) where !desiredCardImagePaths.contains(existingPath) {
            preloadedCardImages.removeValue(forKey: existingPath)
        }

        // Preload layout studio visual borders, custom overlay images, and custom fonts via Route A parity helper.
        let allLayouts = plan.scenes.map(\.layout) + plan.project.customLayouts
        let desiredLayoutAssetPaths = Self.referencedLayoutAssetPaths(in: allLayouts, baseDirectory: effectiveBase)
        let layoutAssetsNeedLoad = desiredLayoutAssetPaths != loadedLayoutAssetPaths
        if desiredLayoutAssetPaths.isEmpty {
            preloadedBorderImages.removeAll()
            preloadedPartImages.removeAll()
            loadedLayoutAssetPaths.removeAll()
        }

        // Always advance generation and cancel any in-flight load before deciding whether a new load is needed.
        loadGeneration &+= 1
        let generation = loadGeneration
        loadTask?.cancel()
        loadTask = nil
        isLoading = false

        if sourcesNeedingLoad.isEmpty && cardImagesNeedingLoad.isEmpty && !layoutAssetsNeedLoad {
            if !isPlaying {
                syncPlayersForScrub(at: currentTime)
            }
            bumpThumbnailRevision()
            requestRedraw()
            return
        }

        isLoading = true
        loadError = nil

        let engineRef = engine
        let editsSnapshot = sourceEdits
        let voicesSnapshot = voicesByID
        let layoutsToPreload = layoutAssetsNeedLoad ? allLayouts : []

        loadTask = Task { [weak self] in
            var loadedStills: [(String, SourceKey, CIImage)] = []
            var loadedSlots: [(String, SourceKey, PlayerSlot)] = []
            var loadedCardImages: [(String, String, CIImage)] = []
            var preloadedLayoutAssets: (borderImages: [String: CIImage], partImages: [String: CIImage])?
            var firstError: String?

            func tearDownLoadedSlots() {
                for (_, _, slot) in loadedSlots { slot.tearDown() }
                loadedSlots.removeAll()
            }

            for source in sourcesNeedingLoad {
                if Task.isCancelled {
                    tearDownLoadedSlots()
                    return
                }
                let url = source.resolvedURL(relativeTo: effectiveBase)
                let isStill = source.isStillImage || MediaFormats.isStill(url)
                let profile = editsSnapshot[source.id]?.inputProfile ?? source.inputProfile ?? .display
                let key = SourceKey(url: url, isStill: isStill, role: source.role, inputProfile: profile)

                guard FileManager.default.fileExists(atPath: url.path) else {
                    if firstError == nil {
                        firstError = "Missing source file: \(url.lastPathComponent)"
                    }
                    continue
                }

                if isStill {
                    if let image = CompositeRender.loadNormalizedStill(url: url, inputProfile: profile, engine: engineRef) {
                        loadedStills.append((source.id, key, image))
                    } else if firstError == nil {
                        firstError = "Could not load still \(url.lastPathComponent)."
                    }
                    continue
                }

                do {
                    let slot = try await Self.makePlayerSlot(
                        source: source,
                        url: url,
                        inputProfile: profile
                    )
                    if Task.isCancelled {
                        slot.tearDown()
                        tearDownLoadedSlots()
                        return
                    }
                    loadedSlots.append((source.id, key, slot))
                } catch {
                    if firstError == nil {
                        firstError = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
                    }
                }
            }

            for (rawPath, url) in cardImagesNeedingLoad {
                if Task.isCancelled {
                    tearDownLoadedSlots()
                    return
                }
                if let image = CompositeRender.loadNormalizedStill(url: url, inputProfile: .display, engine: engineRef) {
                    loadedCardImages.append((rawPath, url.path, image))
                }
            }

            if !layoutsToPreload.isEmpty {
                if Task.isCancelled {
                    tearDownLoadedSlots()
                    return
                }
                let preloadWork = Task.detached(priority: .userInitiated) {
                    CompositeRender.preloadLayoutAssets(
                        for: layoutsToPreload,
                        baseDirectory: effectiveBase,
                        engine: GradeEngine()
                    )
                }
                preloadedLayoutAssets = await withTaskCancellationHandler(
                    operation: { await preloadWork.value },
                    onCancel: { preloadWork.cancel() }
                )
            }

            guard !Task.isCancelled, let self, self.loadGeneration == generation else {
                tearDownLoadedSlots()
                return
            }

            for (id, key, image) in loadedStills {
                self.stillImages[id] = image
                self.loadedKeys[id] = key
            }
            for (id, key, slot) in loadedSlots {
                self.applyAudioSettings(to: slot, voice: voicesSnapshot[id])
                self.slots[id] = slot
                self.loadedKeys[id] = key
            }
            for (rawPath, resolvedPath, image) in loadedCardImages {
                self.preloadedCardImages[rawPath] = image
                self.preloadedCardImages[resolvedPath] = image
            }
            if let preloadedLayoutAssets {
                self.preloadedBorderImages = preloadedLayoutAssets.borderImages
                self.preloadedPartImages = preloadedLayoutAssets.partImages
                self.loadedLayoutAssetPaths = desiredLayoutAssetPaths
            }

            self.isLoading = false
            self.loadError = firstError
            if self.isPlaying {
                self.syncPlayersDuringPlayback(at: self.currentTime)
            } else {
                self.syncPlayersForScrub(at: self.currentTime)
            }
            self.bumpThumbnailRevision()
            self.requestRedraw()
        }
    }

    // MARK: - Transport Controls

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard let plan, duration > 0 else { return }
        if currentTime >= duration - 1e-3 {
            currentTime = 0
        }
        isPlaying = true
        halfScaleActive = plan.project.output.halfScalePreview
        playAnchorHostTime = CACurrentMediaTime()
        playAnchorMasterTime = currentTime
        syncPlayersDuringPlayback(at: currentTime, forceSeek: true)
        startTimer()
        requestRedraw()
    }

    func pause() {
        guard isPlaying || playbackTimer != nil else { return }
        isPlaying = false
        halfScaleActive = false
        playbackTimer?.invalidate()
        playbackTimer = nil
        for slot in slots.values {
            slot.player.pause()
        }
        // Switch back to full-resolution paused frame immediately (Plan 80 line 207).
        syncPlayersForScrub(at: currentTime)
        requestRedraw()
    }

    func seek(to seconds: Double) {
        let clamped = seconds.isFinite ? min(max(0, seconds), max(0, duration)) : 0
        currentTime = clamped
        if let plan {
            updateActiveSceneID(for: clamped, in: plan)
        }
        if isPlaying {
            playAnchorHostTime = CACurrentMediaTime()
            playAnchorMasterTime = clamped
            syncPlayersDuringPlayback(at: clamped, forceSeek: true)
        } else {
            syncPlayersForScrub(at: clamped)
        }
        requestRedraw()
    }

    func stepFrames(_ deltaFrames: Int) {
        guard let plan else { return }
        pause()
        let frameDur = plan.frameRate.frameDuration.seconds
        guard frameDur.isFinite, frameDur > 0 else { return }
        seek(to: currentTime + Double(deltaFrames) * frameDur)
    }

    /// Renders (or returns a cached) small preview thumbnail of `layout` using the currently decoded preview frames,
    /// so layout tiles in `CompositePanel` show the user's real sources without GPU readback on 60 Hz ticks (Plan 80 line 48).
    func renderLayoutThumbnail(
        for layout: CompositeLayout,
        size: CGSize = CGSize(width: 160, height: 90),
        focusSourceID: String? = nil,
        secondarySourceID: String? = nil,
        titleCard: CompositeTitleCard? = nil
    ) -> NSImage? {
        guard let plan else { return nil }
        let project = plan.project
        let card: CompositeTitleCard? = layout.id == "title-card"
            ? (titleCard ?? CompositeTitleCard(title: project.name))
            : nil

        if lastThumbnailCacheRevision != thumbnailRevision {
            layoutThumbnailCache.removeAll(keepingCapacity: true)
            lastThumbnailCacheRevision = thumbnailRevision
        }

        let cacheKey = LayoutThumbnailCacheKey(
            layout: layout,
            width: Int(size.width.rounded()),
            height: Int(size.height.rounded()),
            focusSourceID: focusSourceID,
            secondarySourceID: secondarySourceID,
            titleCard: card,
            revision: thumbnailRevision
        )
        if let cached = layoutThumbnailCache[cacheKey] {
            return cached
        }

        let canvas = CGRect(origin: .zero, size: size)
        let resolvedFocus = focusSourceID ?? project.sources.first(where: { $0.role == .screen || $0.role == .content })?.id
        let resolvedSecondary = secondarySourceID ?? project.sources.first(where: {
            ($0.role == .content || $0.role == .screen) && $0.id != resolvedFocus
        })?.id
        let cameraID = project.sources.first(where: { $0.role == .camera })?.id
        let backgroundID = project.sources.first(where: { $0.role == .background })?.id

        var slotImages: [CompositeSlotRole: CIImage] = [:]
        if let bgID = backgroundID, let img = cachedVisualImage(for: bgID) {
            slotImages[.background] = img
        }
        if let camID = cameraID, let img = cachedVisualImage(for: camID) {
            slotImages[.camera] = img
        }
        if let fID = resolvedFocus, let img = cachedVisualImage(for: fID) {
            slotImages[.focus] = img
        }
        if let sID = resolvedSecondary, let img = cachedVisualImage(for: sID) {
            slotImages[.secondary] = img
        }

        var blurredSources: [String: CIImage] = [:]
        if case let .blurredSource(blurredID) = card?.background, let img = cachedVisualImage(for: blurredID) {
            blurredSources[blurredID] = img
        }

        let composed = CompositeRenderer.compose(
            layout: layout,
            sources: slotImages,
            canvas: canvas,
            titleCard: card,
            tokenContext: tokenContext,
            blurredBackgroundSources: blurredSources,
            preloadedCardImages: preloadedCardImages,
            preloadedBorderImages: preloadedBorderImages,
            preloadedPartImages: preloadedPartImages,
            baseDirectory: baseDirectory,
            drawShadows: false,
            engine: engine
        )
        guard let cgImage = engine.context.createCGImage(composed, from: canvas, format: .RGBA8, colorSpace: GradeEngine.sRGB) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: size)
        layoutThumbnailCache[cacheKey] = image
        return image
    }

    private func bumpThumbnailRevision() {
        thumbnailRevision &+= 1
    }

    func tearDown() {
        pause()
        loadTask?.cancel()
        loadTask = nil
        tearDownAllSlots()
    }

    // MARK: - Live Frame Composition (Exact Export Parity)

    /// Composes the current preview frame using `CompositeRenderer.compose(...)` and `crossfade(...)`
    /// in `GradeEngine.rec709` working space, returning both the composed `CIImage` and its logical canvas rect.
    func composeCurrentFrame() -> (image: CIImage, canvas: CGRect)? {
        guard let plan else { return nil }
        let fullSize = plan.canvasSize
        guard fullSize.width > 0, fullSize.height > 0 else { return nil }

        let useHalfScale = plan.project.output.halfScalePreview && isPlaying
        let renderSize: CGSize
        if useHalfScale {
            let hw = max(2, Int((fullSize.width * 0.5).rounded()) / 2 * 2)
            let hh = max(2, Int((fullSize.height * 0.5).rounded()) / 2 * 2)
            renderSize = CGSize(width: hw, height: hh)
        } else {
            renderSize = fullSize
        }
        let canvas = CGRect(origin: .zero, size: renderSize)
        let masterCMTime = TimelineEdits.roundedTime(currentTime)

        guard let state = plan.frameState(at: masterCMTime) else {
            return (CIImage(color: .black).cropped(to: canvas), canvas)
        }

        let incoming = renderPlannedScene(
            state.scene,
            slotSamples: state.slotSamples,
            masterTime: masterCMTime,
            canvas: canvas,
            plan: plan
        )

        if let outgoingScene = state.outgoingScene, state.transitionProgress < 1.0 {
            let outgoing = renderPlannedScene(
                outgoingScene,
                slotSamples: state.outgoingSlotSamples,
                masterTime: masterCMTime,
                canvas: canvas,
                plan: plan
            )
            let blended = CompositeRenderer.crossfade(
                from: outgoing,
                to: incoming,
                progress: state.transitionProgress,
                canvas: canvas
            )
            return (blended, canvas)
        }

        return (incoming, canvas)
    }

    private func renderPlannedScene(
        _ scene: CompositePlannedScene,
        slotSamples: [CompositeSlotRole: CompositeSlotSample],
        masterTime: CMTime,
        canvas: CGRect,
        plan: CompositePlan
    ) -> CIImage {
        var slotImages: [CompositeSlotRole: CIImage] = [:]
        slotImages.reserveCapacity(slotSamples.count)

        for (role, sample) in slotSamples {
            if let image = fetchVisualImage(sourceID: sample.sourceID, at: sample.sampleTime.sourceTime) {
                slotImages[role] = image
            }
        }

        var blurredSources: [String: CIImage] = [:]
        if case let .blurredSource(blurredID) = scene.titleCard?.background {
            let sampleTime = plan.clock.sampleTime(for: SourceSlotID(blurredID), at: masterTime)?.sourceTime ?? .zero
            if let image = fetchVisualImage(sourceID: blurredID, at: sampleTime) {
                blurredSources[blurredID] = image
            }
        }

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
            baseDirectory: baseDirectory ?? plan.project.sourceSessionDirectory.map {
                URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
            },
            drawShadows: true,
            engine: engine
        )
    }

    private func fetchVisualImage(sourceID: String, at sourceTime: CMTime) -> CIImage? {
        var rawImage: CIImage?
        if let still = stillImages[sourceID] {
            rawImage = still
        } else if let slot = slots[sourceID], let output = slot.videoOutput, let geometry = slot.geometry {
            let queryTime: CMTime
            if isPlaying && slot.player.rate != 0 {
                let hostItemTime = output.itemTime(forHostTime: CACurrentMediaTime())
                queryTime = hostItemTime.isValid ? hostItemTime : sourceTime
            } else {
                queryTime = sourceTime
            }

            if queryTime.isValid {
                let shouldPull = slot.lastNormalizedImage == nil || output.hasNewPixelBuffer(forItemTime: queryTime)
                if shouldPull,
                   let pixels = output.copyPixelBuffer(forItemTime: queryTime, itemTimeForDisplay: nil) {
                    let effectiveInput = Self.resolvedInputProfile(
                        for: pixels,
                        configured: slot.inputProfile,
                        trackTransfer: slot.trackTransfer
                    )
                    var presented = geometry.present(pixels, using: engine, input: effectiveInput)
                    if presented.extent.origin != .zero, !presented.extent.isInfinite {
                        presented = presented.transformed(
                            by: CGAffineTransform(translationX: -presented.extent.minX, y: -presented.extent.minY)
                        )
                    }
                    slot.lastNormalizedImage = presented
                    slot.lastFrameHadHDRTransform = GradeEngine.receivesHDRInputTransform(pixels, input: effectiveInput)
                    slot.lastFetchedSourceTime = queryTime
                }
            }
            rawImage = slot.lastNormalizedImage
        }

        guard var image = rawImage else { return nil }
        if let overrides = sourceEdits[sourceID], let grade = overrides.effectiveVisualGrade() {
            let timeSeconds = sourceTime.isNumeric ? sourceTime.seconds : nil
            let sourceIsHDR = stillImages[sourceID] == nil && (slots[sourceID].map {
                $0.lastFrameHadHDRTransform && ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: $0.trackTransfer.isHDR,
                    input: grade.input
                )
            } ?? false)
            image = engine.render(image, with: grade, at: timeSeconds, sourceIsHDR: sourceIsHDR)
            if image.extent.origin != .zero, !image.extent.isInfinite {
                image = image.transformed(
                    by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
                )
            }
        }
        return image
    }

    private func cachedVisualImage(for sourceID: String) -> CIImage? {
        if let still = stillImages[sourceID] { return still }
        return slots[sourceID]?.lastNormalizedImage
    }

    // MARK: - Playback Clock & Synchronization

    private func startTimer() {
        playbackTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playbackTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
    }

    private func playbackTick() {
        guard isPlaying, let plan else { return }
        let now = CACurrentMediaTime()
        let nextTime = playAnchorMasterTime + (now - playAnchorHostTime)
        if duration > 0 && nextTime >= duration {
            currentTime = duration
            pause()
            return
        }
        currentTime = max(0, nextTime)
        updateActiveSceneID(for: currentTime, in: plan)
        halfScaleActive = plan.project.output.halfScalePreview
        syncPlayersDuringPlayback(at: currentTime)
        requestRedraw()
    }

    private func updateActiveSceneID(for masterSeconds: Double, in plan: CompositePlan) {
        let next = plan.scene(at: TimelineEdits.roundedTime(masterSeconds))?.sceneID
        if activeSceneID != next {
            activeSceneID = next
        }
    }

    private func activeBlurredSourceIDs(in plan: CompositePlan, at masterTime: CMTime) -> Set<String> {
        guard let state = plan.frameState(at: masterTime) else { return [] }
        var ids: Set<String> = []
        if case let .blurredSource(id) = state.scene.titleCard?.background {
            ids.insert(id)
        }
        if case let .blurredSource(id) = state.outgoingScene?.titleCard?.background {
            ids.insert(id)
        }
        return ids
    }

    private func syncPlayersDuringPlayback(at masterSeconds: Double, forceSeek: Bool = false) {
        guard let plan else { return }
        let masterTime = TimelineEdits.roundedTime(masterSeconds)
        let voicesByID = Dictionary(uniqueKeysWithValues: plan.audioVoices.map { ($0.sourceID, $0) })
        let blurredIDs = activeBlurredSourceIDs(in: plan, at: masterTime)

        for (sourceID, slot) in slots {
            guard let sample = plan.clock.sampleTime(for: SourceSlotID(sourceID), at: masterTime) else {
                if slot.player.rate != 0 { slot.player.pause() }
                slot.player.isMuted = true
                if blurredIDs.contains(sourceID) {
                    let currentSec = slot.player.currentTime().seconds
                    if forceSeek || slot.lastNormalizedImage == nil || !currentSec.isFinite || abs(currentSec) > 0.05 {
                        slot.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                            Task { @MainActor [weak self] in
                                self?.slots[sourceID]?.lastNormalizedImage = nil
                                self?.requestRedraw()
                            }
                        }
                    }
                }
                continue
            }

            let targetTime = sample.sourceTime
            let shouldPlay = !sample.isHeld && !sample.isFrozen && sample.instantaneousRate > 0

            if let voice = voicesByID[sourceID], shouldPlay {
                let effectiveGain = CompositionAudioVoice.evaluateEffectiveGain(
                    atMasterTime: masterSeconds,
                    voiceStartSeconds: voice.masterOffset.seconds,
                    editedDurationSeconds: voice.editedDuration.seconds,
                    baseGain: voice.baseGain,
                    gainEnvelope: voice.gainEnvelope,
                    fadeInDuration: voice.fadeInDuration,
                    fadeOutDuration: voice.fadeOutDuration
                )
                let clampedVolume = Float(min(1.0, max(0.0, effectiveGain)))
                slot.player.isMuted = clampedVolume <= 0
                slot.player.volume = clampedVolume
            } else {
                slot.player.isMuted = true
            }

            if !shouldPlay {
                if slot.player.rate != 0 { slot.player.pause() }
                if forceSeek || abs(slot.player.currentTime().seconds - targetTime.seconds) > 0.08 {
                    slot.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                continue
            }

            let playerSeconds = slot.player.currentTime().seconds
            let targetSeconds = targetTime.seconds
            let drift = playerSeconds.isFinite && targetSeconds.isFinite ? abs(playerSeconds - targetSeconds) : .infinity

            if forceSeek || drift > 0.14 {
                slot.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            let targetRate = Float(sample.instantaneousRate)
            if abs(slot.player.rate - targetRate) > 0.01 {
                slot.player.rate = targetRate
            }
        }
    }

    private func syncPlayersForScrub(at masterSeconds: Double) {
        guard let plan else { return }
        let masterTime = TimelineEdits.roundedTime(masterSeconds)
        seekRevision &+= 1
        let revision = seekRevision
        let blurredIDs = activeBlurredSourceIDs(in: plan, at: masterTime)

        for (sourceID, slot) in slots {
            slot.player.pause()
            let targetTime: CMTime
            if let sample = plan.clock.sampleTime(for: SourceSlotID(sourceID), at: masterTime) {
                targetTime = sample.sourceTime
            } else if blurredIDs.contains(sourceID) {
                targetTime = .zero
            } else {
                continue
            }
            let id = sourceID
            slot.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.seekRevision == revision else { return }
                    self.slots[id]?.lastNormalizedImage = nil
                    self.bumpThumbnailRevision()
                    self.requestRedraw()
                }
            }
        }
    }

    private func applyAudioSettings(to slot: PlayerSlot, voice: CompositePlannedAudioVoice?) {
        if let voice {
            slot.audioActive = true
            slot.audioVolume = Float(min(2.0, max(0.0, voice.baseGain)))
            slot.player.isMuted = false
            slot.player.volume = slot.audioVolume
        } else {
            slot.audioActive = false
            slot.audioVolume = 0
            slot.player.isMuted = true
        }
    }

    private func tearDownAllSlots() {
        for slot in slots.values {
            slot.tearDown()
        }
        slots = [:]
        stillImages = [:]
        preloadedCardImages = [:]
        preloadedBorderImages = [:]
        preloadedPartImages = [:]
        loadedLayoutAssetPaths = []
        loadedKeys = [:]
        layoutThumbnailCache.removeAll()
        bumpThumbnailRevision()
    }

    private static func referencedLayoutAssetPaths(
        in layouts: [CompositeLayout],
        baseDirectory: URL?
    ) -> Set<String> {
        var paths: Set<String> = []
        func resolvedPath(_ raw: String) -> String {
            RecordLayoutAssetStore.resolveAssetURL(raw, relativeTo: baseDirectory).path
        }
        for layout in layouts {
            for slot in layout.slots {
                if let p = slot.visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                    paths.insert("border:\(resolvedPath(p))")
                }
            }
            if let variants = layout.aspectVariants {
                for variantSlots in variants.values {
                    for slot in variantSlots {
                        if let p = slot.visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                            paths.insert("border:\(resolvedPath(p))")
                        }
                    }
                }
            }
            if let parts = layout.customParts {
                for part in parts {
                    if let p = part.visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                        paths.insert("border:\(resolvedPath(p))")
                    }
                    switch part.content {
                    case let .image(p, _):
                        let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { paths.insert("part:\(resolvedPath(trimmed))") }
                    case let .text(spec):
                        if let fp = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines), !fp.isEmpty {
                            paths.insert("font:\(resolvedPath(fp))")
                        }
                    }
                }
            }
        }
        return paths
    }

    func requestRedraw() {
        metalView?.needsDisplay = true
    }

    // MARK: - Source Loading & Working-Space Normalization

    private nonisolated static func resolvedInputProfile(
        for pixels: CVPixelBuffer,
        configured: InputProfile,
        trackTransfer: VideoTransfer
    ) -> InputProfile {
        guard configured == .display else { return configured }
        let bufferTransfer = VideoTransfer.of(pixels)
        if bufferTransfer == .sdr, trackTransfer.isHDR {
            return trackTransfer == .pq ? .pq : .hlg
        }
        return .display
    }

    private static func makePlayerSlot(
        source: CompositeSource,
        url: URL,
        inputProfile: InputProfile
    ) async throws -> PlayerSlot {
        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isVideo(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset(preciseTiming: true)
        } else {
            prepared = nil
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        var geometry: VideoFrameGeometry?
        var trackTransfer: VideoTransfer = .sdr
        var videoOutput: AVPlayerItemVideoOutput?

        if let videoTrack = videoTracks.first, source.role.isVisual {
            let (naturalSize, preferredTransform, descriptions) = try await videoTrack.load(
                .naturalSize, .preferredTransform, .formatDescriptions
            )
            geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
            trackTransfer = VideoTransfer.of(descriptions)
            let pixelSettings = GradeEngine.videoPixelSettings(for: descriptions)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelSettings)
            output.suppressesPlayerRendering = true
            videoOutput = output
        }

        let item = AVPlayerItem(asset: asset)
        if let videoOutput {
            item.add(videoOutput)
        }
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        player.isMuted = true

        return PlayerSlot(
            sourceID: source.id,
            url: url,
            role: source.role,
            inputProfile: inputProfile,
            prepared: prepared,
            player: player,
            videoOutput: videoOutput,
            geometry: geometry,
            trackTransfer: trackTransfer,
            hasAudio: !audioTracks.isEmpty
        )
    }
}

// MARK: - Metal Canvas View

/// SwiftUI wrapper hosting the Metal-backed `CompositeCanvasMTKView` driven by `CompositePlaybackEngine`.
struct CompositeCanvasView: NSViewRepresentable {
    @ObservedObject var playback: CompositePlaybackEngine

    func makeNSView(context: Context) -> CompositeCanvasMTKView {
        let view = CompositeCanvasMTKView(frame: .zero, device: playback.device)
        view.playback = playback
        playback.metalView = view
        return view
    }

    func updateNSView(_ view: CompositeCanvasMTKView, context: Context) {
        if view.playback !== playback {
            view.playback = playback
            playback.metalView = view
        }
        view.needsDisplay = true
    }

    static func dismantleNSView(_ view: CompositeCanvasMTKView, coordinator: ()) {
        if view.playback?.metalView === view {
            view.playback?.metalView = nil
        }
        view.playback = nil
    }
}

/// On-demand `MTKView` drawing the `CIImage` composed by `CompositeRenderer.compose(...)` in `GradeEngine.rec709`.
@MainActor
final class CompositeCanvasMTKView: MTKView, MTKViewDelegate {
    weak var playback: CompositePlaybackEngine?

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        clearColor = MTLClearColor(red: 0.02, green: 0.02, blue: 0.025, alpha: 1.0)
        colorPixelFormat = .bgra8Unorm
        colorspace = GradeEngine.sRGB
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        Task { @MainActor in
            self.needsDisplay = true
        }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            renderFrame()
        }
    }

    private func renderFrame() {
        guard let playback,
              let commandQueue = playback.commandQueue,
              let drawable = currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let drawableBounds = CGRect(origin: .zero, size: drawableSize)
        guard drawableBounds.width >= 1, drawableBounds.height >= 1 else { return }

        let background = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.025, alpha: 1.0))
            .cropped(to: drawableBounds)

        let outputImage: CIImage
        if let (composed, canvas) = playback.composeCurrentFrame(),
           canvas.width > 0, canvas.height > 0 {
            let scaleX = drawableBounds.width / canvas.width
            let scaleY = drawableBounds.height / canvas.height
            let scale = min(scaleX, scaleY)
            let scaledW = canvas.width * scale
            let scaledH = canvas.height * scale
            let offsetX = ((drawableBounds.width - scaledW) * 0.5).rounded()
            let offsetY = ((drawableBounds.height - scaledH) * 0.5).rounded()
            let transform = CGAffineTransform(translationX: -canvas.minX, y: -canvas.minY)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: offsetX / scale, y: offsetY / scale)
            let fitted = composed.transformed(by: transform).cropped(to: drawableBounds)
            outputImage = fitted.composited(over: background).cropped(to: drawableBounds)
        } else {
            outputImage = background
        }

        let destination = CIRenderDestination(
            width: Int(drawableBounds.width),
            height: Int(drawableBounds.height),
            pixelFormat: colorPixelFormat,
            commandBuffer: commandBuffer,
            mtlTextureProvider: { drawable.texture }
        )
        destination.colorSpace = GradeEngine.sRGB
        destination.isClamped = true
        destination.isDithered = true

        _ = try? playback.engine.context.startTask(
            toRender: outputImage,
            from: drawableBounds,
            to: destination,
            at: .zero
        )
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
