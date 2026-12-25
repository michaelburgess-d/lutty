import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import LuttyCore
import Metal
import os
import QuartzCore
import SwiftUI
import LuttyRecord
import LuttyComposite
import LuttyDesignSystem

// MARK: - Sendable Frame Boxes

/// `@unchecked Sendable` carrier for a `CVPixelBuffer` crossing capture and compositor queues.
package final class StreamPixelBufferBox: @unchecked Sendable {
    package let pixelBuffer: CVPixelBuffer

    package init(_ pixelBuffer: CVPixelBuffer) {
        self.pixelBuffer = pixelBuffer
    }
}

/// `@unchecked Sendable` carrier for a composed `IOSurfaceRef` backed by its owning `CVPixelBuffer`
/// so the pool never recycles the surface while `CALayer.contents` still presents it.
package final class StreamIOSurfaceBox: @unchecked Sendable {
    package let surface: IOSurfaceRef
    private let backingBuffer: CVPixelBuffer

    package init(surface: IOSurfaceRef, backingBuffer: CVPixelBuffer) {
        self.surface = surface
        self.backingBuffer = backingBuffer
    }
}

// MARK: - Live Compositor

/// Isolated, single-pass live compositor driving Lutty Stream's Programme preview and Output Window.
///
/// Architectural guarantees (Plan 83):
/// - Zero `@MainActor` `Timer` and zero `@Published` per-frame updates.
/// - All `CompositeRenderer.compose(...)` + Metal `CIContext` rendering runs exclusively on a dedicated
///   serial `renderQueue` (`lutty.stream.live-compositor.render`) fed by coalesced `CADisplayLink` ticks
///   (with a `DispatchSourceTimer` fallback on `renderQueue` in headless environments).
/// - Each composed `IOSurface` frame is rendered **once** and fanned out via `StreamFrameDeliveryHub`
///   to both `programmeHub` (Stream Stage preview) and `outputHub` (Virtual Display / Output Window).
package final class LiveCompositor: @unchecked Sendable {
    /// Immutable render snapshot written from `@MainActor` and read lock-free-style on `renderQueue`.
    package struct RenderConfiguration: Equatable, Sendable {
        package var layout: CompositeLayout
        package var canvasSize: StreamDisplaySize
        package var frameRate: StreamFrameRate
        package var focusRegions: [CompositeSlotRole: CompositeRect]
        package var focusedRole: CompositeSlotRole
        package var hasSelectedCamera: Bool
        package var hasSelectedScreen: Bool
        package var backgroundURL: URL?
        package var contentURL: URL?
        package var secondaryContentURL: URL?
        package var isContentPlaying: Bool
        package var tokenContext: TextTokenContext?

        package init(
            layout: CompositeLayout = CompositeLayout.builtIn[0],
            canvasSize: StreamDisplaySize = .fullHD,
            frameRate: StreamFrameRate = .fps30,
            focusRegions: [CompositeSlotRole: CompositeRect] = [:],
            focusedRole: CompositeSlotRole = .focus,
            hasSelectedCamera: Bool = true,
            hasSelectedScreen: Bool = false,
            backgroundURL: URL? = nil,
            contentURL: URL? = nil,
            secondaryContentURL: URL? = nil,
            isContentPlaying: Bool = false,
            tokenContext: TextTokenContext? = nil
        ) {
            self.layout = layout
            self.canvasSize = canvasSize
            self.frameRate = frameRate
            self.focusRegions = focusRegions
            self.focusedRole = focusedRole
            self.hasSelectedCamera = hasSelectedCamera
            self.hasSelectedScreen = hasSelectedScreen
            self.backgroundURL = backgroundURL
            self.contentURL = contentURL
            self.secondaryContentURL = secondaryContentURL
            self.isContentPlaying = isContentPlaying
            self.tokenContext = tokenContext
        }
    }

    /// Thread-safe subscriber hub publishing composed `IOSurface` frames directly onto `CALayer.contents`
    /// on the main thread with automatic coalescing and zero SwiftUI body invalidations.
    package final class SurfaceHub: @unchecked Sendable {
        private final class WeakLayer {
            weak var layer: CALayer?
            init(_ layer: CALayer) { self.layer = layer }
        }

        private struct State: @unchecked Sendable {
            var latestBox: StreamIOSurfaceBox?
            var pendingMainFlush = false
        }

        private let state = OSAllocatedUnfairLock<State>(initialState: State())
        // Accessed exclusively on the main thread.
        private var layers: [WeakLayer] = []
        private var displayedBox: StreamIOSurfaceBox?
        private var previousDisplayedBox: StreamIOSurfaceBox?

        @MainActor
        package func attach(_ layer: CALayer) {
            pruneOnMain()
            if !layers.contains(where: { $0.layer === layer }) {
                layers.append(WeakLayer(layer))
            }
            if let latest = state.withLock({ $0.latestBox }) {
                if displayedBox == nil {
                    displayedBox = latest
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.contents = latest.surface
                CATransaction.commit()
            }
        }

        @MainActor
        package func detach(_ layer: CALayer) {
            layers.removeAll { $0.layer == nil || $0.layer === layer }
        }

        package func publish(_ box: StreamIOSurfaceBox) {
            let shouldSchedule = state.withLock { storage -> Bool in
                storage.latestBox = box
                if storage.pendingMainFlush {
                    return false
                }
                storage.pendingMainFlush = true
                return true
            }
            guard shouldSchedule else { return }
            DispatchQueue.main.async { [weak self] in
                self?.flushOnMain()
            }
        }

        package func clear() {
            state.withLock { storage in
                storage.latestBox = nil
                storage.pendingMainFlush = false
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.clearLayersOnMain()
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.clearLayersOnMain()
                    }
                }
            }
        }

        private func flushOnMain() {
            MainActor.assumeIsolated {
                let surfaceBox = state.withLock { storage -> StreamIOSurfaceBox? in
                    storage.pendingMainFlush = false
                    return storage.latestBox
                }
                previousDisplayedBox = displayedBox
                displayedBox = surfaceBox
                pruneOnMain()
                guard !layers.isEmpty else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for entry in layers {
                    entry.layer?.contents = surfaceBox?.surface
                }
                CATransaction.commit()
            }
        }

        @MainActor
        private func clearLayersOnMain() {
            displayedBox = nil
            previousDisplayedBox = nil
            pruneOnMain()
            guard !layers.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for entry in layers {
                entry.layer?.contents = nil
            }
            CATransaction.commit()
        }

        @MainActor
        private func pruneOnMain() {
            layers.removeAll { $0.layer == nil }
        }
    }

    /// Lightweight Objective-C target forwarding `CADisplayLink` ticks into `LiveCompositor`.
    private final class DisplayLinkTarget: NSObject, @unchecked Sendable {
        private let onTick: @Sendable () -> Void

        init(onTick: @escaping @Sendable () -> Void) {
            self.onTick = onTick
        }

        @objc func handleTick(_ link: CADisplayLink) {
            onTick()
        }
    }

    /// Manages one `AVPlayer` + `AVPlayerItemVideoOutput` pair for video background or Content playback.
    /// Audio plays directly through macOS default audio output (never microphone).
    private final class VideoMediaSource: @unchecked Sendable {
        struct SampledFrame {
            let pixelBuffer: CVPixelBuffer
            let geometry: VideoFrameGeometry?
            let trackTransfer: VideoTransfer
        }

        private let lock = OSAllocatedUnfairLock()
        private var url: URL?
        private var player: AVPlayer?
        private var videoOutput: AVPlayerItemVideoOutput?
        private var lastBox: StreamPixelBufferBox?
        private var geometry: VideoFrameGeometry?
        private var trackTransfer: VideoTransfer = .sdr
        private var metadataGeneration: UInt64 = 0
        private var metadataTask: Task<Void, Never>?
        private let isMuted: Bool
        private let shouldLoop: Bool
        private var isPlaying = false
        private var endObserver: NSObjectProtocol?
        private let onPlaybackEnded: (@Sendable () -> Void)?
        private let onMetadataReady: (@Sendable () -> Void)?

        init(
            isMuted: Bool,
            shouldLoop: Bool,
            onPlaybackEnded: (@Sendable () -> Void)? = nil,
            onMetadataReady: (@Sendable () -> Void)? = nil
        ) {
            self.isMuted = isMuted
            self.shouldLoop = shouldLoop
            self.onPlaybackEnded = onPlaybackEnded
            self.onMetadataReady = onMetadataReady
        }

        deinit {
            stopAndClear()
        }

        var isCurrentlyPlaying: Bool {
            lock.lock()
            let active = isPlaying
            lock.unlock()
            return active
        }

        func configure(url: URL?, playing: Bool) {
            let normalizedURL = url?.standardizedFileURL
            lock.lock()
            let needsReload = (self.url != normalizedURL)
            lock.unlock()

            if !needsReload {
                setPlaying(playing)
                return
            }

            stopAndClear()
            guard let normalizedURL, MediaFormats.isVideo(normalizedURL) else { return }

            let asset = AVURLAsset(url: normalizedURL)
            let item = AVPlayerItem(asset: asset)
            let attributes: [String: any Sendable] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: any Sendable](),
            ]
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
            output.suppressesPlayerRendering = true
            item.add(output)

            let player = AVPlayer(playerItem: item)
            player.isMuted = isMuted
            player.actionAtItemEnd = .none

            let observer = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                let activePlayer = self.player
                let loop = self.shouldLoop
                if !loop {
                    self.isPlaying = false
                }
                self.lock.unlock()
                guard let activePlayer else { return }
                if loop {
                    activePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    activePlayer.play()
                } else {
                    activePlayer.pause()
                    self.onPlaybackEnded?()
                }
            }

            lock.lock()
            self.metadataGeneration &+= 1
            let generation = self.metadataGeneration
            self.url = normalizedURL
            self.player = player
            self.videoOutput = output
            self.lastBox = nil
            self.geometry = nil
            self.trackTransfer = .sdr
            self.endObserver = observer
            self.isPlaying = playing
            let previousMetadataTask = self.metadataTask
            let task = Task { [weak self] in
                guard let tracks = try? await asset.loadTracks(withMediaType: .video),
                      let videoTrack = tracks.first else {
                    return
                }
                guard let (naturalSize, preferredTransform, descriptions) = try? await videoTrack.load(
                    .naturalSize, .preferredTransform, .formatDescriptions
                ) else {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                let loadedGeometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
                let loadedTransfer = VideoTransfer.of(descriptions)
                let applied: Bool = self.lock.withLock {
                    guard self.metadataGeneration == generation else { return false }
                    self.geometry = loadedGeometry
                    self.trackTransfer = loadedTransfer
                    return true
                }
                if applied {
                    self.onMetadataReady?()
                }
            }
            self.metadataTask = task
            lock.unlock()
            previousMetadataTask?.cancel()

            if playing {
                player.play()
            } else {
                player.pause()
            }
        }

        func setPlaying(_ playing: Bool) {
            lock.lock()
            let changed = (self.isPlaying != playing)
            self.isPlaying = playing
            let activePlayer = changed ? self.player : nil
            lock.unlock()

            guard let activePlayer else { return }
            if playing {
                if let item = activePlayer.currentItem,
                   item.duration.isNumeric,
                   item.currentTime() >= item.duration - CMTime(seconds: 0.05, preferredTimescale: 600) {
                    activePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                activePlayer.play()
            } else {
                activePlayer.pause()
            }
        }

        func stopAndClear() {
            lock.lock()
            self.metadataGeneration &+= 1
            let oldPlayer = self.player
            let oldObserver = self.endObserver
            let oldTask = self.metadataTask
            self.url = nil
            self.player = nil
            self.videoOutput = nil
            self.lastBox = nil
            self.geometry = nil
            self.trackTransfer = .sdr
            self.isPlaying = false
            self.endObserver = nil
            self.metadataTask = nil
            lock.unlock()

            oldTask?.cancel()
            if let oldObserver {
                NotificationCenter.default.removeObserver(oldObserver)
            }
            oldPlayer?.pause()
            oldPlayer?.replaceCurrentItem(with: nil)
        }

        func currentFrame() -> SampledFrame? {
            lock.lock()
            let output = self.videoOutput
            let activePlayer = self.player
            let cached = self.lastBox
            let geom = self.geometry
            let transfer = self.trackTransfer
            lock.unlock()

            guard let output else {
                return cached.map { SampledFrame(pixelBuffer: $0.pixelBuffer, geometry: geom, trackTransfer: transfer) }
            }
            let hostItemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            let queryTime: CMTime
            if hostItemTime.isValid {
                queryTime = hostItemTime
            } else if let playerTime = activePlayer?.currentTime(), playerTime.isValid {
                queryTime = playerTime
            } else {
                queryTime = .invalid
            }

            if queryTime.isValid {
                if output.hasNewPixelBuffer(forItemTime: queryTime),
                   let buffer = output.copyPixelBuffer(forItemTime: queryTime, itemTimeForDisplay: nil) {
                    let box = StreamPixelBufferBox(buffer)
                    lock.lock()
                    self.lastBox = box
                    lock.unlock()
                    return SampledFrame(pixelBuffer: buffer, geometry: geom, trackTransfer: transfer)
                }
                if cached == nil,
                   let buffer = output.copyPixelBuffer(forItemTime: queryTime, itemTimeForDisplay: nil) {
                    let box = StreamPixelBufferBox(buffer)
                    lock.lock()
                    self.lastBox = box
                    lock.unlock()
                    return SampledFrame(pixelBuffer: buffer, geometry: geom, trackTransfer: transfer)
                }
            }
            return cached.map { SampledFrame(pixelBuffer: $0.pixelBuffer, geometry: geom, trackTransfer: transfer) }
        }
    }

    /// The live frames sampled for one tick. Holding them also keeps capture from reusing their buffers, so the
    /// same object always means the same picture.
    private struct SourceFrames {
        let camera: StreamPixelBufferBox?
        let screen: StreamPixelBufferBox?
        let background: VideoMediaSource.SampledFrame?
        let content: VideoMediaSource.SampledFrame?

        func isSame(as other: SourceFrames) -> Bool {
            camera === other.camera && screen === other.screen
                && Self.isSame(background, other.background) && Self.isSame(content, other.content)
        }

        private static func isSame(
            _ lhs: VideoMediaSource.SampledFrame?,
            _ rhs: VideoMediaSource.SampledFrame?
        ) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            return lhs.pixelBuffer === rhs.pixelBuffer && lhs.geometry == rhs.geometry
                && lhs.trackTransfer == rhs.trackTransfer
        }
    }

    /// Everything that decides the picture of a composed frame, and up to two surfaces that show it.
    private struct KeptFrame {
        let configuration: RenderConfiguration
        let sources: SourceFrames
        let registeredFontCount: Int
        var surfaces: [StreamIOSurfaceBox] = []
        /// Whether a picture or font wasn't there when it was composed.
        var isIncomplete = false

        func isSame(as other: KeptFrame) -> Bool {
            sources.isSame(as: other.sources) && registeredFontCount == other.registeredFontCount
                && configuration == other.configuration
        }
    }

    /// Resources accessed strictly on `renderQueue`.
    private final class RenderState: @unchecked Sendable {
        let engine: GradeEngine
        let ciContext: CIContext
        var pool: CVPixelBufferPool?
        var poolSize: StreamDisplaySize?
        var stillImageCache: [URL: CIImage] = [:]
        var cachedAssetsKey: Set<String> = []
        var preloadedBorderImages: [String: CIImage] = [:]
        var preloadedPartImages: [String: CIImage] = [:]
        var keptFrame: KeptFrame?
        /// When to look again for a picture or font that wasn't there. `nil` when everything loaded.
        var retryTime: CFTimeInterval?

        /// A missing file may come back, so it is looked for once a second, not on every frame.
        func retryMissingAssets() {
            guard let retryTime, CACurrentMediaTime() >= retryTime else { return }
            self.retryTime = nil
            keptFrame = nil
            let hasReturned = cachedAssetsKey.contains { key in
                let path = String(key.drop(while: { $0 != ":" }).dropFirst())
                let isMissing = key.hasPrefix("border:") ? preloadedBorderImages[path] == nil
                    : key.hasPrefix("part:") && preloadedPartImages[path] == nil
                return isMissing && FileManager.default.fileExists(atPath: RecordLayoutAssetStore.resolveAssetURL(path).path)
            }
            if hasReturned { cachedAssetsKey = [] }
        }

        init() {
            if let device = MTLCreateSystemDefaultDevice(),
               let queue = device.makeCommandQueue() {
                let context = CIContext(mtlCommandQueue: queue, options: GradeEngine.contextOptions)
                self.ciContext = context
                self.engine = GradeEngine(context: context)
            } else {
                let context = CIContext(options: GradeEngine.contextOptions)
                self.ciContext = context
                self.engine = GradeEngine(context: context)
            }
        }

        func preloadedAssets(for layout: CompositeLayout) -> (borderImages: [String: CIImage], partImages: [String: CIImage]) {
            let key = Self.referencedAssetKey(for: layout)
            if key != cachedAssetsKey {
                cachedAssetsKey = key
                if key.isEmpty {
                    preloadedBorderImages.removeAll()
                    preloadedPartImages.removeAll()
                } else {
                    let loaded = CompositeRender.preloadLayoutAssets(
                        for: [layout],
                        baseDirectory: nil,
                        engine: engine
                    )
                    preloadedBorderImages = loaded.borderImages
                    preloadedPartImages = loaded.partImages
                }
            }
            return (preloadedBorderImages, preloadedPartImages)
        }

        private static func referencedAssetKey(for layout: CompositeLayout) -> Set<String> {
            var keys: Set<String> = []
            for slot in layout.slots {
                if let p = slot.visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                    keys.insert("border:\(p)")
                }
            }
            if let variants = layout.aspectVariants {
                for variantSlots in variants.values {
                    for slot in variantSlots {
                        if let p = slot.visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                            keys.insert("border:\(p)")
                        }
                    }
                }
            }
            if let parts = layout.customParts {
                for part in parts {
                    if let p = part.visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                        keys.insert("border:\(p)")
                    }
                    switch part.content {
                    case let .image(path, _):
                        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { keys.insert("part:\(trimmed)") }
                    case let .text(spec):
                        if let fp = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines), !fp.isEmpty {
                            keys.insert("font:\(fp)")
                        }
                    }
                }
            }
            return keys
        }

        /// False while a still, border, part image or font hasn't loaded. Composing tries those again.
        func hasLoadedEverything(for configuration: RenderConfiguration) -> Bool {
            for url in [configuration.backgroundURL, configuration.contentURL, configuration.secondaryContentURL] {
                guard let url = url?.standardizedFileURL, MediaFormats.isStill(url) else { continue }
                if stillImageCache[url] == nil { return false }
            }
            return cachedAssetsKey.allSatisfy { key in
                let path = String(key.drop(while: { $0 != ":" }).dropFirst())
                if key.hasPrefix("border:") { return preloadedBorderImages[path] != nil }
                if key.hasPrefix("part:") { return preloadedPartImages[path] != nil }
                return RecordLayoutAssetStore.registerFontIfNeeded(at: RecordLayoutAssetStore.resolveAssetURL(path))
            }
        }

        func ensurePixelBufferPool(for size: StreamDisplaySize) -> CVPixelBufferPool? {
            if poolSize == size, let pool {
                return pool
            }
            let poolAttributes: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
            ]
            let bufferAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: size.width,
                kCVPixelBufferHeightKey as String: size.height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ]
            var created: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                poolAttributes as CFDictionary,
                bufferAttributes as CFDictionary,
                &created
            )
            guard status == kCVReturnSuccess, let created else {
                pool = nil
                poolSize = nil
                return nil
            }
            pool = created
            poolSize = size
            return created
        }

        func stillImage(for url: URL?) -> CIImage? {
            guard let url = url?.standardizedFileURL, MediaFormats.isStill(url) else { return nil }
            if let cached = stillImageCache[url] {
                return cached
            }
            guard let loaded = CompositeRender.loadNormalizedStill(
                url: url,
                inputProfile: .display,
                engine: engine
            ), !loaded.extent.isEmpty else {
                return nil
            }
            if stillImageCache.count > 12 {
                stillImageCache.removeAll()
            }
            stillImageCache[url] = loaded
            return loaded
        }
    }

    package let programmeHub = SurfaceHub()
    package let outputHub = SurfaceHub()

    private let renderQueue = DispatchQueue(label: "lutty.stream.live-compositor.render", qos: .userInteractive)
    private let configLock: OSAllocatedUnfairLock<RenderConfiguration>
    private let lifecycleLock = OSAllocatedUnfairLock()
    private var runningFlag = false
    private var renderToOutputWindowFlag = false
    private var isRenderingFrameFlag = false
    private var lastDispatchedHostTime: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var displayLinkTarget: DisplayLinkTarget?
    private var fallbackTimer: DispatchSourceTimer?
    private var screenObserver: NSObjectProtocol?
    private let sourceHub = StreamFrameDeliveryHub<StreamPixelBufferBox>()
    private let deliveryHub = StreamFrameDeliveryHub<StreamIOSurfaceBox>()
    private let renderState = RenderState()
    private var backgroundVideo: VideoMediaSource!
    private var contentVideo: VideoMediaSource!
    private let onContentPlaybackEndedLock = OSAllocatedUnfairLock<(@MainActor @Sendable () -> Void)?>(initialState: nil)

    package init(configuration: RenderConfiguration = RenderConfiguration()) {
        self.configLock = OSAllocatedUnfairLock(initialState: configuration)
        let cfgLock = configLock
        let endedLock = onContentPlaybackEndedLock
        self.backgroundVideo = VideoMediaSource(isMuted: true, shouldLoop: true) { [weak self] in
            self?.scheduleImmediateFrame()
        }
        self.contentVideo = VideoMediaSource(
            isMuted: false,
            shouldLoop: false,
            onPlaybackEnded: {
                cfgLock.withLock { $0.isContentPlaying = false }
                let callback = endedLock.withLock { $0 }
                guard let callback else { return }
                Task { @MainActor in
                    callback()
                }
            },
            onMetadataReady: { [weak self] in
                self?.scheduleImmediateFrame()
            }
        )

        let progHub = programmeHub
        deliveryHub.registerOutput(id: "programme") { _, box in
            progHub.publish(box)
        }
    }

    deinit {
        stop()
    }

    package var isRunning: Bool {
        lifecycleLock.lock()
        let active = runningFlag
        lifecycleLock.unlock()
        return active
    }

    package func setOnContentPlaybackEnded(_ callback: (@MainActor @Sendable () -> Void)?) {
        onContentPlaybackEndedLock.withLock { $0 = callback }
    }

    package func updateConfiguration(_ configuration: RenderConfiguration) {
        let previous = configLock.withLock { current -> RenderConfiguration in
            let old = current
            current = configuration
            return old
        }

        if previous.backgroundURL != configuration.backgroundURL {
            if let bg = configuration.backgroundURL, MediaFormats.isVideo(bg) {
                backgroundVideo.configure(url: bg, playing: isRunning)
            } else {
                backgroundVideo.stopAndClear()
            }
        }

        if previous.contentURL != configuration.contentURL
            || previous.isContentPlaying != configuration.isContentPlaying
            || contentVideo.isCurrentlyPlaying != configuration.isContentPlaying {
            if let content = configuration.contentURL, MediaFormats.isVideo(content) {
                contentVideo.configure(url: content, playing: configuration.isContentPlaying)
            } else {
                contentVideo.stopAndClear()
            }
        }

        if previous.frameRate != configuration.frameRate, isRunning {
            updateCadenceFrameRate(configuration.frameRate)
        }

        if isRunning {
            scheduleImmediateFrame()
        }
    }

    package func start(renderToOutputWindow: Bool) {
        setOutputWindowActive(renderToOutputWindow)

        lifecycleLock.lock()
        let shouldStart = !runningFlag
        if shouldStart {
            runningFlag = true
            lastDispatchedHostTime = 0
        }
        lifecycleLock.unlock()

        guard shouldStart else {
            scheduleImmediateFrame()
            return
        }

        let config = configLock.withLock { $0 }
        if let bg = config.backgroundURL, MediaFormats.isVideo(bg) {
            backgroundVideo.configure(url: bg, playing: true)
        }
        if let content = config.contentURL, MediaFormats.isVideo(content) {
            contentVideo.configure(url: content, playing: config.isContentPlaying)
        }

        startCadence()
        scheduleImmediateFrame()
    }

    package func setOutputWindowActive(_ active: Bool) {
        lifecycleLock.lock()
        let changed = (renderToOutputWindowFlag != active)
        renderToOutputWindowFlag = active
        lifecycleLock.unlock()
        guard changed else { return }

        if active {
            let outHub = outputHub
            deliveryHub.registerOutput(id: "outputWindow") { _, box in
                outHub.publish(box)
            }
            if isRunning {
                scheduleImmediateFrame()
            }
        } else {
            deliveryHub.unregisterOutput(id: "outputWindow")
            outputHub.clear()
        }
    }

    package func stop() {
        lifecycleLock.lock()
        runningFlag = false
        renderToOutputWindowFlag = false
        let link = displayLink
        let timer = fallbackTimer
        let observer = screenObserver
        displayLink = nil
        displayLinkTarget = nil
        fallbackTimer = nil
        screenObserver = nil
        lifecycleLock.unlock()

        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let link {
            invalidateDisplayLink(link)
        }
        timer?.cancel()

        backgroundVideo.stopAndClear()
        contentVideo.stopAndClear()
        deliveryHub.unregisterOutput(id: "outputWindow")
        outputHub.clear()
        renderQueue.async { [renderState] in renderState.keptFrame = nil }
    }

    // MARK: - Live Source Frame Ingestion (Any Thread)

    package func ingestCameraPixelBuffer(_ buffer: CVPixelBuffer) {
        sourceHub.updateSourceFrame(StreamPixelBufferBox(buffer), for: .camera)
    }

    package func ingestScreenPixelBuffer(_ buffer: CVPixelBuffer) {
        sourceHub.updateSourceFrame(StreamPixelBufferBox(buffer), for: .focus)
    }

    package func clearCameraFrame() {
        sourceHub.clearSourceFrame(for: .camera)
    }

    package func clearScreenFrame() {
        sourceHub.clearSourceFrame(for: .focus)
    }

    package func clearAllLiveFrames() {
        sourceHub.clearAllSources()
    }

    // MARK: - Display-Linked Cadence

    private func startCadence() {
        let setupDisplayLink: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            guard self.isRunning else { return }

            self.installScreenObserverIfNeeded()
            let activeRate = self.configLock.withLock { $0.frameRate }

            let screen: NSScreen? = autoreleasepool { NSScreen.main ?? NSScreen.screens.first }
            if let screen {
                let target = DisplayLinkTarget { [weak self] in
                    self?.handleCadenceTick()
                }
                let link = screen.displayLink(target: target, selector: #selector(DisplayLinkTarget.handleTick(_:)))
                let fps = Float(activeRate.rawValue)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)

                self.lifecycleLock.lock()
                let installed: Bool
                let oldLink = self.displayLink
                let oldTimer = self.fallbackTimer
                if self.runningFlag {
                    self.displayLink = link
                    self.displayLinkTarget = target
                    self.fallbackTimer = nil
                    installed = true
                } else {
                    installed = false
                }
                self.lifecycleLock.unlock()

                oldLink?.invalidate()
                oldTimer?.cancel()
                if installed {
                    link.add(to: .main, forMode: .common)
                } else {
                    link.invalidate()
                }
            } else {
                self.startFallbackTimer(frameRate: activeRate)
            }
        }

        if Thread.isMainThread {
            setupDisplayLink()
        } else {
            DispatchQueue.main.async(execute: setupDisplayLink)
        }
    }

    private func installScreenObserverIfNeeded() {
        lifecycleLock.lock()
        let needsObserver = runningFlag && screenObserver == nil
        lifecycleLock.unlock()
        guard needsObserver else { return }

        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.startCadence()
        }

        lifecycleLock.lock()
        let keep = runningFlag && screenObserver == nil
        if keep {
            screenObserver = observer
        }
        lifecycleLock.unlock()

        if !keep {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func startFallbackTimer(frameRate: StreamFrameRate) {
        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        let interval = frameRate.frameIntervalSeconds
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.handleCadenceTick()
        }

        lifecycleLock.lock()
        let installed = runningFlag
        let oldTimer = fallbackTimer
        if installed {
            fallbackTimer = timer
        }
        lifecycleLock.unlock()

        oldTimer?.cancel()
        if installed {
            timer.resume()
        } else {
            timer.cancel()
        }
    }

    private func updateCadenceFrameRate(_ frameRate: StreamFrameRate) {
        let fps = Float(frameRate.rawValue)
        lifecycleLock.lock()
        let existingLink = displayLink
        let hasFallback = fallbackTimer != nil
        lifecycleLock.unlock()

        if let existingLink {
            final class LinkCarrier: @unchecked Sendable {
                let link: CADisplayLink
                init(_ link: CADisplayLink) { self.link = link }
            }
            let carrier = LinkCarrier(existingLink)
            let updateBlock: @Sendable () -> Void = {
                carrier.link.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
            }
            if Thread.isMainThread {
                updateBlock()
            } else {
                DispatchQueue.main.async(execute: updateBlock)
            }
        } else if hasFallback {
            startFallbackTimer(frameRate: frameRate)
        }
    }

    private func invalidateDisplayLink(_ link: CADisplayLink) {
        final class LinkCarrier: @unchecked Sendable {
            let link: CADisplayLink
            init(_ link: CADisplayLink) { self.link = link }
        }
        let carrier = LinkCarrier(link)
        if Thread.isMainThread {
            carrier.link.invalidate()
        } else {
            DispatchQueue.main.async {
                carrier.link.invalidate()
            }
        }
    }

    private func handleCadenceTick() {
        let config = configLock.withLock { $0 }
        let now = CACurrentMediaTime()
        let minInterval = config.frameRate.frameIntervalSeconds * 0.85

        lifecycleLock.lock()
        let shouldRender: Bool
        if runningFlag && !isRenderingFrameFlag && (lastDispatchedHostTime == 0 || (now - lastDispatchedHostTime) >= minInterval) {
            lastDispatchedHostTime = now
            isRenderingFrameFlag = true
            shouldRender = true
        } else {
            shouldRender = false
        }
        lifecycleLock.unlock()
        guard shouldRender else { return }

        renderQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lifecycleLock.lock()
                self.isRenderingFrameFlag = false
                self.lifecycleLock.unlock()
            }
            self.renderOneFrameOnRenderQueue()
        }
    }

    private func scheduleImmediateFrame() {
        lifecycleLock.lock()
        let shouldRender: Bool
        if runningFlag && !isRenderingFrameFlag {
            lastDispatchedHostTime = CACurrentMediaTime()
            isRenderingFrameFlag = true
            shouldRender = true
        } else {
            shouldRender = false
        }
        lifecycleLock.unlock()
        guard shouldRender else { return }

        renderQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lifecycleLock.lock()
                self.isRenderingFrameFlag = false
                self.lifecycleLock.unlock()
            }
            self.renderOneFrameOnRenderQueue()
        }
    }

    // MARK: - Single-Pass Core Image Composition (`renderQueue` only)

    private func renderOneFrameOnRenderQueue() {
        guard isRunning else { return }
        let config = configLock.withLock { $0 }
        let sources = sampleSources(config: config)
        var frame = KeptFrame(
            configuration: config,
            sources: sources,
            registeredFontCount: RecordLayoutAssetStore.registeredFontCount
        )
        renderState.retryMissingAssets()
        var needsPair = false
        if let kept = renderState.keptFrame, kept.isSame(as: frame) {
            frame.surfaces = kept.surfaces
            frame.isIncomplete = kept.isIncomplete
            if frame.surfaces.count == 2 {
                // Outputs still get a frame every tick. Taking turns gives layers a surface they aren't showing, as
                // composing again would.
                frame.surfaces.swapAt(0, 1)
                renderState.keptFrame = frame
                deliveryHub.publishComposedFrame(frame.surfaces[1])
                return
            }
            // A missing file may have come back since the first surface, and two that differ would flicker.
            needsPair = kept.isIncomplete
        } else {
            // It holds a screen capture surface, and capture has only three to fill.
            renderState.keptFrame = nil
        }
        guard let pool = renderState.ensurePixelBufferPool(for: config.canvasSize) else { return }

        var outputBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outputBuffer) == kCVReturnSuccess,
              let pixelBuffer = outputBuffer,
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return
        }

        let canvas = CGRect(origin: .zero, size: config.canvasSize.cgSize)
        let slotImages = buildSlotImages(config: config, sources: sources)
        let titleCard: CompositeTitleCard? = config.layout.id == "title-card"
            ? CompositeTitleCard(title: config.tokenContext?.title ?? StreamFormatConfiguration.defaultDisplayName)
            : nil
        let layoutAssets = renderState.preloadedAssets(for: config.layout)

        let composed = CompositeRenderer.compose(
            layout: config.layout,
            sources: slotImages,
            canvas: canvas,
            focusRegions: config.focusRegions,
            titleCard: titleCard,
            tokenContext: config.tokenContext,
            preloadedBorderImages: layoutAssets.borderImages,
            preloadedPartImages: layoutAssets.partImages,
            baseDirectory: nil,
            drawShadows: true,
            engine: renderState.engine
        )

        renderState.ciContext.render(
            composed,
            to: pixelBuffer,
            bounds: canvas,
            colorSpace: GradeEngine.sRGB
        )

        guard isRunning else { return }
        let surfaceBox = StreamIOSurfaceBox(surface: surface, backingBuffer: pixelBuffer)
        if needsPair {
            frame.surfaces = []
            var second: CVPixelBuffer?
            if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &second) == kCVReturnSuccess,
               let second, let secondSurface = CVPixelBufferGetIOSurface(second)?.takeUnretainedValue() {
                renderState.ciContext.render(composed, to: second, bounds: canvas, colorSpace: GradeEngine.sRGB)
                frame.surfaces.append(StreamIOSurfaceBox(surface: secondSurface, backingBuffer: second))
            }
        }
        frame.surfaces.append(surfaceBox)
        frame.isIncomplete = !renderState.hasLoadedEverything(for: config)
        if !frame.isIncomplete {
            renderState.retryTime = nil
        } else if renderState.retryTime == nil {
            renderState.retryTime = CACurrentMediaTime() + 1
        }
        renderState.keptFrame = frame
        deliveryHub.publishComposedFrame(surfaceBox)
    }

    private func sampleSources(config: RenderConfiguration) -> SourceFrames {
        func videoFrame(_ url: URL?, from source: VideoMediaSource) -> VideoMediaSource.SampledFrame? {
            guard let url, !MediaFormats.isStill(url), MediaFormats.isVideo(url) else { return nil }
            return source.currentFrame()
        }
        let live = sourceHub.currentSourceFrames()
        return SourceFrames(
            camera: config.hasSelectedCamera ? live[.camera] : nil,
            screen: config.hasSelectedScreen ? live[.focus] : nil,
            background: videoFrame(config.backgroundURL, from: backgroundVideo),
            content: videoFrame(config.contentURL, from: contentVideo)
        )
    }

    private func buildSlotImages(config: RenderConfiguration, sources: SourceFrames) -> [CompositeSlotRole: CIImage] {
        var slotImages: [CompositeSlotRole: CIImage] = [:]

        if let bgImage = resolveMediaImage(url: config.backgroundURL, videoFrame: sources.background) {
            slotImages[.background] = bgImage
        }

        let cameraImage = sources.camera.map { Self.normalizedImage(from: $0.pixelBuffer) }
        let screenImage = sources.screen.map { Self.normalizedImage(from: $0.pixelBuffer) }
        let primaryContentImage = resolveMediaImage(url: config.contentURL, videoFrame: sources.content)
        let secondaryStillImage = renderState.stillImage(for: config.secondaryContentURL)

        let baseFocus: CIImage?
        let baseSecondary: CIImage?
        if config.hasSelectedScreen {
            baseFocus = screenImage ?? primaryContentImage
            baseSecondary = primaryContentImage
        } else {
            baseFocus = primaryContentImage
            baseSecondary = secondaryStillImage
        }

        switch config.focusedRole {
        case .secondary:
            if let secondary = baseSecondary {
                slotImages[.focus] = secondary
                if let focus = baseFocus { slotImages[.secondary] = focus }
            } else if let focus = baseFocus {
                slotImages[.focus] = focus
            }
            if let cameraImage { slotImages[.camera] = cameraImage }

        case .camera:
            if let cameraImage {
                let hasFocusSlot = config.layout.slots.contains { $0.role == .focus && !$0.isHidden }
                let hasCameraSlot = config.layout.slots.contains { $0.role == .camera && !$0.isHidden }
                if hasFocusSlot && hasCameraSlot, let focus = baseFocus {
                    slotImages[.focus] = cameraImage
                    slotImages[.camera] = focus
                } else {
                    slotImages[.camera] = cameraImage
                    if let focus = baseFocus { slotImages[.focus] = focus }
                }
            } else if let focus = baseFocus {
                slotImages[.focus] = focus
            }
            if let secondary = baseSecondary { slotImages[.secondary] = secondary }

        default:
            if let focus = baseFocus { slotImages[.focus] = focus }
            if let secondary = baseSecondary { slotImages[.secondary] = secondary }
            if let cameraImage { slotImages[.camera] = cameraImage }
        }

        return slotImages
    }

    private func resolveMediaImage(url: URL?, videoFrame: VideoMediaSource.SampledFrame?) -> CIImage? {
        guard let url else { return nil }
        if MediaFormats.isStill(url) {
            return renderState.stillImage(for: url)
        }
        if let frame = videoFrame {
            if let geometry = frame.geometry {
                let effectiveInput = Self.resolvedInputProfile(
                    for: frame.pixelBuffer,
                    trackTransfer: frame.trackTransfer
                )
                var presented = geometry.present(
                    frame.pixelBuffer,
                    using: renderState.engine,
                    input: effectiveInput
                )
                if presented.extent.origin != .zero, !presented.extent.isInfinite {
                    presented = presented.transformed(
                        by: CGAffineTransform(translationX: -presented.extent.minX, y: -presented.extent.minY)
                    )
                }
                return presented
            }
            return Self.normalizedImage(from: frame.pixelBuffer)
        }
        return nil
    }

    private static func resolvedInputProfile(
        for pixels: CVPixelBuffer,
        trackTransfer: VideoTransfer
    ) -> InputProfile {
        let bufferTransfer = VideoTransfer.of(pixels)
        if bufferTransfer == .sdr, trackTransfer.isHDR {
            return trackTransfer == .pq ? .pq : .hlg
        }
        return .display
    }

    private static func normalizedImage(from pixelBuffer: CVPixelBuffer) -> CIImage {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        if image.extent.origin != .zero, !image.extent.isInfinite {
            image = image.transformed(
                by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
            )
        }
        return image
    }
}

// MARK: - Zero-Copy Surface Views

/// Zero-copy `CALayer` host view displaying `LiveCompositor.SurfaceHub` `IOSurface` frames with `.resizeAspect`.
@MainActor
package final class LiveCompositorSurfaceNSView: NSView {
    package let surfaceLayer = CALayer()
    private weak var attachedHub: LiveCompositor.SurfaceHub?

    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        layer = root

        surfaceLayer.contentsGravity = .resizeAspect
        surfaceLayer.backgroundColor = NSColor.clear.cgColor
        surfaceLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        surfaceLayer.frame = bounds
        root.addSublayer(surfaceLayer)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    package override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceLayer.frame = bounds
        CATransaction.commit()
    }

    package func attach(to hub: LiveCompositor.SurfaceHub) {
        guard attachedHub !== hub else { return }
        attachedHub?.detach(surfaceLayer)
        attachedHub = hub
        hub.attach(surfaceLayer)
    }

    package func detach() {
        attachedHub?.detach(surfaceLayer)
        attachedHub = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceLayer.contents = nil
        CATransaction.commit()
    }
}

/// SwiftUI wrapper around `LiveCompositorSurfaceNSView` for the Stream Stage Programme viewer.
package struct LiveCompositorSurfaceView: NSViewRepresentable {
    package let hub: LiveCompositor.SurfaceHub

    package func makeNSView(context: Context) -> LiveCompositorSurfaceNSView {
        let view = LiveCompositorSurfaceNSView(frame: .zero)
        view.attach(to: hub)
        return view
    }

    package func updateNSView(_ view: LiveCompositorSurfaceNSView, context: Context) {
        view.attach(to: hub)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.surfaceLayer.frame = view.bounds
        CATransaction.commit()
    }

    package static func dismantleNSView(_ view: LiveCompositorSurfaceNSView, coordinator: ()) {
        view.detach()
    }

    package init(hub: LiveCompositor.SurfaceHub) {
        self.hub = hub
    }
}
