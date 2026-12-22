@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import LuttyCore
import MetalKit
import Observation
import os
import SwiftUI
import LuttyComposite

/// Isolated 60 Hz playback clock for `CompositePlaybackEngine` (mirroring `Workspace`'s `PlaybackPosition`).
///
/// SwiftUI views reading `playback.currentTime` automatically observe `clock.currentTime` via Swift
/// Observation, while `CompositeCanvasView` and other `CompositePlaybackEngine` observers stop
/// re-evaluating at 60–120 Hz during playback.
@MainActor @Observable
final class CompositePlaybackClock {
    var currentTime: Double = 0
}

/// Route A live multi-source preview engine for Record › Composite (Plan 80 Stage 1 & Plan 81).
///
/// Deduplicates `AVPlayer` + `AVPlayerItemVideoOutput` decode channels by canonical file URL, input profile,
/// and timing offset/trim so sibling virtual regions carved from a single recording share ONE decoder and ONE
/// decoded `CVPixelBuffer` per tick with zero sync drift. Every decoded frame passes through
/// `VideoFrameGeometry.present(pixels, using: engine, input: effectiveInput)` into `GradeEngine.rec709`
/// working space, then `CompositeRenderer.prepareSourceImage(...)` per virtual source, then the **exact same**
/// `CompositeRenderer.compose(...)` and `CompositeRenderer.crossfade(...)` used by offline `CompositeRender.export(...)`.
@MainActor
final class CompositePlaybackEngine: ObservableObject {
    let clock = CompositePlaybackClock()
    private(set) var currentTime: Double {
        get { clock.currentTime }
        set {
            if clock.currentTime != newValue {
                clock.currentTime = newValue
            }
        }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false {
        didSet {
            if oldValue != isPlaying {
                AnalysisPlaybackTracker.shared.setActive(isPlaying, for: .recordComposite(ObjectIdentifier(self)))
            }
        }
    }
    @Published private(set) var playbackRate: Double = 1.0
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published private(set) var halfScaleActive = false
    @Published private(set) var thumbnailRevision: UInt64 = 0
    @Published private(set) var activeSceneID: String?

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let engine: GradeEngine

    /// Shared decode channel key so sibling virtual regions from one recording share a single `AVPlayer`
    /// and decode a single `CVPixelBuffer` per tick while independent offsets/trims stay isolated.
    private struct DecodeChannelKey: Hashable {
        let canonicalPath: String
        let inputProfile: InputProfile
        let needsVideo: Bool
        let offsetMillis: Int64
        let trimStartMillis: Int64?
        let trimEndMillis: Int64?
        let hasCustomTimeMap: Bool
    }

    private struct StillSourceKey: Hashable {
        let canonicalPath: String
        let inputProfile: InputProfile
    }

    private final class PlayerChannel {
        let key: DecodeChannelKey
        let url: URL
        var inputProfile: InputProfile
        var prepared: MediaFormats.PreparedVideo?
        let player: AVPlayer
        let videoOutput: AVPlayerItemVideoOutput?
        let geometry: VideoFrameGeometry?
        let trackTransfer: VideoTransfer
        var lastNormalizedImage: CIImage?
        var lastFrameHadHDRTransform = false
        var lastFetchedSourceTime: CMTime?
        var lastDecodedFrameSequence: UInt64 = 0
        var hasAudio: Bool
        var boundSourceIDs: [String] = []
        var audioVoiceSourceID: String?
        var audioActive = false
        var audioVolume: Float = 1.0

        init(
            key: DecodeChannelKey,
            url: URL,
            inputProfile: InputProfile,
            prepared: MediaFormats.PreparedVideo?,
            player: AVPlayer,
            videoOutput: AVPlayerItemVideoOutput?,
            geometry: VideoFrameGeometry?,
            trackTransfer: VideoTransfer,
            hasAudio: Bool
        ) {
            self.key = key
            self.url = url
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

    private struct LayoutThumbnailCacheKey: Hashable {
        let layout: CompositeLayout
        let width: Int
        let height: Int
        let focusSourceID: String?
        let secondarySourceID: String?
        let cameraSourceID: String?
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

    private var channels: [DecodeChannelKey: PlayerChannel] = [:]
    private var channelKeyBySourceID: [String: DecodeChannelKey] = [:]
    private var stillImages: [StillSourceKey: CIImage] = [:]
    private var stillKeyBySourceID: [String: StillSourceKey] = [:]
    private var preloadedCardImages: [String: CIImage] = [:]
    private var preloadedBorderImages: [String: CIImage] = [:]
    private var preloadedPartImages: [String: CIImage] = [:]
    private var loadedLayoutAssetPaths: Set<String> = []
    private var layoutThumbnailCache: [LayoutThumbnailCacheKey: NSImage] = [:]
    private var lastThumbnailCacheRevision: UInt64 = 0
    private var lastRegionStateHash: Int = 0
    private var frameSequence: UInt64 = 0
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
    /// The sound of clips whose cuts have a transition, which the picture players can't mix.
    private let editedSound = CompositeEditedSoundPlayer()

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
        editedSound.onReady = { [weak self] in
            guard let self, self.isPlaying, self.playbackRate > 0 else { return }
            self.syncPlayersDuringPlayback(at: self.currentTime)
        }
        editedSound.onFailure = { [weak self] text in
            guard let self, self.loadError == nil else { return }
            self.loadError = text
        }
    }

    deinit {
        let id = ObjectIdentifier(self)
        Task { @MainActor in
            AnalysisPlaybackTracker.shared.setActive(false, for: .recordComposite(id))
        }
        teardownBox.tearDown()
    }

    // MARK: - Plan & Source Sync

    /// Updates the engine with a newly compiled `CompositePlan`.
    /// Existing shared `AVPlayer` channels whose file/profile/timing did not change are preserved so
    /// layout switches, scene cuts, focus cycling, region tweaks, and title card edits happen instantaneously
    /// with zero decode teardown.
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
            tearDownAllChannels()
            if duration != 0 { duration = 0 }
            currentTime = 0
            if halfScaleActive { halfScaleActive = false }
            if activeSceneID != nil { activeSceneID = nil }
            if loadError != nil { loadError = nil }
            requestRedraw()
            return
        }

        let newDuration = plan.duration.isNumeric && plan.duration.seconds.isFinite
            ? max(0, plan.duration.seconds)
            : 0
        if duration != newDuration {
            duration = newDuration
        }
        if currentTime > newDuration {
            currentTime = newDuration
        }
        updateActiveSceneID(for: currentTime, in: plan)
        let nextHalfScale = plan.project.output.halfScalePreview && isPlaying
        if halfScaleActive != nextHalfScale {
            halfScaleActive = nextHalfScale
        }

        let effectiveBase = baseDirectory ?? plan.project.sourceSessionDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        }

        // Track region & ignore-region changes so layout thumbnails invalidate immediately.
        let regionHash = Self.regionStateHash(for: plan.project)
        if regionHash != lastRegionStateHash {
            lastRegionStateHash = regionHash
            layoutThumbnailCache.removeAll(keepingCapacity: true)
        }

        let voicesByID = Dictionary(uniqueKeysWithValues: plan.audioVoices.map { ($0.sourceID, $0) })
        editedSound.update(voices: plan.audioVoices, urls: Dictionary(
            plan.project.sources.map { ($0.id, $0.resolvedURL(relativeTo: effectiveBase)) },
            uniquingKeysWith: { first, _ in first }
        ))

        // First pass: determine which shared non-still file groups need a video output.
        struct BaseChannelGroup: Hashable {
            let canonicalPath: String
            let inputProfile: InputProfile
            let offsetMillis: Int64
            let trimStartMillis: Int64?
            let trimEndMillis: Int64?
            let hasCustomTimeMap: Bool
        }
        var groupNeedsVideo: [BaseChannelGroup: Bool] = [:]
        var sourceBaseInfo: [(source: CompositeSource, url: URL, isStill: Bool, profile: InputProfile, baseGroup: BaseChannelGroup)] = []
        sourceBaseInfo.reserveCapacity(plan.project.sources.count)

        for source in plan.project.sources {
            let url = source.resolvedURL(relativeTo: effectiveBase)
            let isStill = source.isStillImage || MediaFormats.isStill(url)
            let profile = sourceEdits[source.id]?.inputProfile ?? source.inputProfile ?? .display
            let offsetMillis = Int64((source.offsetSeconds * 1000.0).rounded())
            let trimStartMillis = source.trimStartSeconds.map { Int64(($0 * 1000.0).rounded()) }
            let trimEndMillis = source.trimEndSeconds.map { Int64(($0 * 1000.0).rounded()) }
            let hasCustomTimeMap = sourceEdits[source.id]?.timeMap != nil
            let group = BaseChannelGroup(
                canonicalPath: url.standardizedFileURL.path,
                inputProfile: profile,
                offsetMillis: offsetMillis,
                trimStartMillis: trimStartMillis,
                trimEndMillis: trimEndMillis,
                hasCustomTimeMap: hasCustomTimeMap
            )
            if !isStill && source.role.isVisual {
                groupNeedsVideo[group] = true
            }
            sourceBaseInfo.append((source, url, isStill, profile, group))
        }

        // Second pass: compute desired channels and stills, deduplicated across virtual regions.
        var newChannelKeyBySourceID: [String: DecodeChannelKey] = [:]
        var newStillKeyBySourceID: [String: StillSourceKey] = [:]
        var boundIDsByChannel: [DecodeChannelKey: [String]] = [:]
        var channelsNeedingLoad: [(key: DecodeChannelKey, url: URL)] = []
        var queuedChannelKeys: Set<DecodeChannelKey> = []
        var stillsNeedingLoad: [(key: StillSourceKey, url: URL)] = []
        var queuedStillKeys: Set<StillSourceKey> = []

        for item in sourceBaseInfo {
            if item.isStill {
                let stillKey = StillSourceKey(canonicalPath: item.url.standardizedFileURL.path, inputProfile: item.profile)
                newStillKeyBySourceID[item.source.id] = stillKey
                if stillImages[stillKey] == nil && queuedStillKeys.insert(stillKey).inserted {
                    stillsNeedingLoad.append((stillKey, item.url))
                }
            } else {
                let needsVideo = groupNeedsVideo[item.baseGroup] == true
                let channelKey = DecodeChannelKey(
                    canonicalPath: item.baseGroup.canonicalPath,
                    inputProfile: item.baseGroup.inputProfile,
                    needsVideo: needsVideo,
                    offsetMillis: item.baseGroup.offsetMillis,
                    trimStartMillis: item.baseGroup.trimStartMillis,
                    trimEndMillis: item.baseGroup.trimEndMillis,
                    hasCustomTimeMap: item.baseGroup.hasCustomTimeMap
                )
                newChannelKeyBySourceID[item.source.id] = channelKey
                boundIDsByChannel[channelKey, default: []].append(item.source.id)

                if channels[channelKey] == nil && queuedChannelKeys.insert(channelKey).inserted {
                    channelsNeedingLoad.append((channelKey, item.url))
                }
            }
        }

        // Remove stale channels & stills no longer referenced by any active source.
        let activeChannelKeys = Set(boundIDsByChannel.keys)
        for existingKey in Array(channels.keys) where !activeChannelKeys.contains(existingKey) {
            channels[existingKey]?.tearDown()
            channels.removeValue(forKey: existingKey)
        }
        let activeStillKeys = Set(newStillKeyBySourceID.values)
        for existingStillKey in Array(stillImages.keys) where !activeStillKeys.contains(existingStillKey) {
            stillImages.removeValue(forKey: existingStillKey)
        }

        channelKeyBySourceID = newChannelKeyBySourceID
        stillKeyBySourceID = newStillKeyBySourceID

        // Update bound source IDs and single-voice audio routing on already-loaded channels.
        for (key, channel) in channels {
            let boundIDs = boundIDsByChannel[key] ?? []
            channel.boundSourceIDs = boundIDs
            let activeVoiceID = boundIDs.first { voicesByID[$0] != nil }
            channel.audioVoiceSourceID = activeVoiceID
            applyAudioSettings(to: channel, voice: activeVoiceID.flatMap { voicesByID[$0] })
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
        if isLoading { isLoading = false }

        if channelsNeedingLoad.isEmpty && stillsNeedingLoad.isEmpty && cardImagesNeedingLoad.isEmpty && !layoutAssetsNeedLoad {
            if !isPlaying {
                syncPlayersForScrub(at: currentTime)
            }
            bumpThumbnailRevision()
            requestRedraw()
            return
        }

        if !isLoading { isLoading = true }
        if loadError != nil { loadError = nil }

        let engineRef = engine
        let voicesSnapshot = voicesByID
        let boundSnapshot = boundIDsByChannel
        let layoutsToPreload = layoutAssetsNeedLoad ? allLayouts : []

        loadTask = Task { [weak self] in
            var loadedStills: [(StillSourceKey, CIImage)] = []
            var loadedChannels: [(DecodeChannelKey, PlayerChannel)] = []
            var loadedCardImages: [(String, String, CIImage)] = []
            var preloadedLayoutAssets: (borderImages: [String: CIImage], partImages: [String: CIImage])?
            var firstError: String?

            func tearDownLoadedChannels() {
                for (_, channel) in loadedChannels { channel.tearDown() }
                loadedChannels.removeAll()
            }

            for (stillKey, url) in stillsNeedingLoad {
                if Task.isCancelled {
                    tearDownLoadedChannels()
                    return
                }
                guard FileManager.default.fileExists(atPath: url.path) else {
                    if firstError == nil {
                        firstError = "Missing source file: \(url.lastPathComponent)"
                    }
                    continue
                }
                if let image = CompositeRender.loadNormalizedStill(url: url, inputProfile: stillKey.inputProfile, engine: engineRef) {
                    loadedStills.append((stillKey, image))
                } else if firstError == nil {
                    firstError = "Couldn’t open \(url.lastPathComponent). It is damaged or isn’t in a form Lutty can read."
                }
            }

            for (channelKey, url) in channelsNeedingLoad {
                if Task.isCancelled {
                    tearDownLoadedChannels()
                    return
                }
                guard FileManager.default.fileExists(atPath: url.path) else {
                    if firstError == nil {
                        firstError = "Missing source file: \(url.lastPathComponent)"
                    }
                    continue
                }
                do {
                    let channel = try await Self.makePlayerChannel(
                        key: channelKey,
                        url: url,
                        needsVideo: channelKey.needsVideo,
                        inputProfile: channelKey.inputProfile
                    )
                    if Task.isCancelled {
                        channel.tearDown()
                        tearDownLoadedChannels()
                        return
                    }
                    loadedChannels.append((channelKey, channel))
                } catch {
                    if firstError == nil {
                        firstError = FailureText(doing: "open \(url.lastPathComponent)", error: error).text
                    }
                }
            }

            for (rawPath, url) in cardImagesNeedingLoad {
                if Task.isCancelled {
                    tearDownLoadedChannels()
                    return
                }
                if let image = CompositeRender.loadNormalizedStill(url: url, inputProfile: .display, engine: engineRef) {
                    loadedCardImages.append((rawPath, url.path, image))
                }
            }

            if !layoutsToPreload.isEmpty {
                if Task.isCancelled {
                    tearDownLoadedChannels()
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
                tearDownLoadedChannels()
                return
            }

            for (stillKey, image) in loadedStills {
                self.stillImages[stillKey] = image
            }
            for (channelKey, channel) in loadedChannels {
                let boundIDs = boundSnapshot[channelKey] ?? []
                channel.boundSourceIDs = boundIDs
                let activeVoiceID = boundIDs.first { voicesSnapshot[$0] != nil }
                channel.audioVoiceSourceID = activeVoiceID
                self.applyAudioSettings(to: channel, voice: activeVoiceID.flatMap { voicesSnapshot[$0] })
                self.channels[channelKey] = channel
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

            if self.isLoading { self.isLoading = false }
            let shownError = firstError ?? self.editedSound.failure
            if self.loadError != shownError { self.loadError = shownError }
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

    static let speedSteps: [Double] = [0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0]

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard let plan, duration > 0 else { return }
        if playbackRate == 0 || !playbackRate.isFinite {
            playbackRate = 1.0
        }
        if playbackRate > 0 && currentTime >= duration - 1e-3 {
            currentTime = 0
        } else if playbackRate < 0 && currentTime <= 1e-3 {
            currentTime = duration
        }
        if !isPlaying { isPlaying = true }
        let nextHalfScale = plan.project.output.halfScalePreview
        if halfScaleActive != nextHalfScale {
            halfScaleActive = nextHalfScale
        }
        playAnchorHostTime = CACurrentMediaTime()
        playAnchorMasterTime = currentTime
        if playbackRate > 0 {
            syncPlayersDuringPlayback(at: currentTime, forceSeek: true)
        } else {
            syncPlayersForReverseShuttle(at: currentTime)
        }
        startTimer()
        requestRedraw()
    }

    func pause() {
        guard isPlaying || playbackTimer != nil else { return }
        if isPlaying { isPlaying = false }
        if halfScaleActive { halfScaleActive = false }
        playbackTimer?.invalidate()
        playbackTimer = nil
        for channel in channels.values {
            channel.player.pause()
        }
        editedSound.pause()
        // Switch back to full-resolution paused frame immediately (Plan 80 line 207).
        syncPlayersForScrub(at: currentTime)
        requestRedraw()
    }

    func stop() {
        pause()
        if playbackRate != 1.0 {
            playbackRate = 1.0
        }
    }

    func changeSpeed(by steps: Int) {
        let currentAbs = abs(playbackRate)
        let closestIndex = Self.speedSteps.enumerated().min {
            abs($0.element - currentAbs) < abs($1.element - currentAbs)
        }?.offset ?? 2
        let nextIndex = min(Self.speedSteps.count - 1, max(0, closestIndex + steps))
        let sign = playbackRate < 0 ? -1.0 : 1.0
        let nextRate = sign * Self.speedSteps[nextIndex]
        if playbackRate != nextRate {
            playbackRate = nextRate
        }
        if isPlaying {
            playAnchorHostTime = CACurrentMediaTime()
            playAnchorMasterTime = currentTime
            if nextRate > 0 {
                syncPlayersDuringPlayback(at: currentTime, forceSeek: true)
            } else {
                syncPlayersForReverseShuttle(at: currentTime)
            }
        }
    }

    func shuttle(direction: Double, fast: Bool) {
        guard duration > 0 else { return }
        let rates = fast ? [4.0, 8.0] : [1.0, 1.5, 2.0, 3.0]
        let current = isPlaying ? (playbackRate * direction) : 0
        let nextMagnitude = rates.first { $0 > current + 0.01 } ?? rates[0]
        let nextRate = direction * nextMagnitude
        if playbackRate != nextRate {
            playbackRate = nextRate
        }
        if isPlaying {
            playAnchorHostTime = CACurrentMediaTime()
            playAnchorMasterTime = currentTime
            if nextRate > 0 {
                syncPlayersDuringPlayback(at: currentTime, forceSeek: true)
            } else {
                syncPlayersForReverseShuttle(at: currentTime)
            }
        } else {
            play()
        }
    }

    /// Invalidates cached stills, layout thumbnails, and last decoded video frames so per-file edits made
    /// in Styles/Picture/Audio appear immediately upon returning to `Record › Composite`.
    func invalidateSourceCaches(for urls: Set<URL>? = nil) {
        let targetPaths: Set<String>? = urls.map { Set($0.map { $0.standardizedFileURL.path }) }
        if let targetPaths {
            for key in Array(stillImages.keys) where targetPaths.contains(key.canonicalPath) {
                stillImages.removeValue(forKey: key)
            }
            for channel in channels.values where targetPaths.contains(channel.key.canonicalPath) {
                channel.lastNormalizedImage = nil
                channel.lastFetchedSourceTime = nil
            }
        } else {
            stillImages.removeAll(keepingCapacity: true)
            for channel in channels.values {
                channel.lastNormalizedImage = nil
                channel.lastFetchedSourceTime = nil
            }
        }
        layoutThumbnailCache.removeAll(keepingCapacity: true)
        bumpThumbnailRevision()
        if !isPlaying {
            syncPlayersForScrub(at: currentTime)
        }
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

    /// Renders (or returns a cached) small preview thumbnail of `layout` using the currently decoded preview frames
    /// preprocessed through `CompositeRenderer.prepareSourceImage(...)`, so layout tiles in `CompositePanel` show
    /// cropped virtual regions and Hide Others without GPU readback on 60 Hz ticks (Plan 80 line 48 & Plan 81).
    func renderLayoutThumbnail(
        for layout: CompositeLayout,
        size: CGSize = CGSize(width: 160, height: 90),
        focusSourceID: String? = nil,
        secondarySourceID: String? = nil,
        cameraSourceID: String? = nil,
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

        let resolvedFocus = focusSourceID ?? project.defaultFocusSourceID(at: currentTime)
        let resolvedCamera = cameraSourceID ?? project.defaultCameraSourceID(at: currentTime)
        let resolvedSecondary = secondarySourceID ?? project.defaultSecondarySourceID(excluding: resolvedFocus, at: currentTime)

        let cacheKey = LayoutThumbnailCacheKey(
            layout: layout,
            width: Int(size.width.rounded()),
            height: Int(size.height.rounded()),
            focusSourceID: resolvedFocus,
            secondarySourceID: resolvedSecondary,
            cameraSourceID: resolvedCamera,
            titleCard: card,
            revision: thumbnailRevision
        )
        if let cached = layoutThumbnailCache[cacheKey] {
            return cached
        }

        let canvas = CGRect(origin: .zero, size: size)
        let backgroundID = project.sources.first(where: { $0.role == .background })?.id
        let effectiveBase = effectiveBaseDirectory(for: plan)
        let masterCMTime = TimelineEdits.roundedTime(currentTime)

        var slotImages: [CompositeSlotRole: CIImage] = [:]
        if let bgID = backgroundID, let img = cachedVisualImage(for: bgID, at: masterCMTime, plan: plan, baseDirectory: effectiveBase) {
            slotImages[.background] = img
        }
        if let camID = resolvedCamera, let img = cachedVisualImage(for: camID, at: masterCMTime, plan: plan, baseDirectory: effectiveBase) {
            slotImages[.camera] = img
        }
        if let fID = resolvedFocus, let img = cachedVisualImage(for: fID, at: masterCMTime, plan: plan, baseDirectory: effectiveBase) {
            slotImages[.focus] = img
        }
        if let sID = resolvedSecondary, let img = cachedVisualImage(for: sID, at: masterCMTime, plan: plan, baseDirectory: effectiveBase) {
            slotImages[.secondary] = img
        }

        var blurredSources: [String: CIImage] = [:]
        if case let .blurredSource(blurredID) = card?.background,
           let img = cachedVisualImage(for: blurredID, at: masterCMTime, plan: plan, baseDirectory: effectiveBase) {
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
            baseDirectory: effectiveBase,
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
        tearDownAllChannels()
    }

    /// Extracts a single display-ready `NSImage` frame from `url` at `timeSeconds` for the interactive
    /// Regions canvas overlay (Plan 81), running decode work off the main actor.
    static func loadPreviewFrame(
        from url: URL,
        at timeSeconds: Double,
        maxSize: CGSize = CGSize(width: 1280, height: 720)
    ) async -> NSImage? {
        await loadPreviewFrameWithNaturalSize(from: url, at: timeSeconds, maxSize: maxSize)?.image
    }

    /// Extracts a single EXIF/transform-oriented display-ready `NSImage` frame along with the recording's
    /// true oriented `naturalSize` for the interactive Regions canvas overlay (Plan 81).
    static func loadPreviewFrameWithNaturalSize(
        from url: URL,
        at timeSeconds: Double,
        maxSize: CGSize = CGSize(width: 1280, height: 720)
    ) async -> (image: NSImage, naturalSize: CGSize)? {
        let standardized = url.standardizedFileURL
        let clampedTime = timeSeconds.isFinite ? max(0, timeSeconds) : 0
        let decoded: (cgImage: CGImage, naturalSize: CGSize)? = await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: standardized.path) else { return nil }
            if MediaFormats.isStill(standardized) {
                let ext = standardized.pathExtension.lowercased()
                if (ext == "svg" || ext == "pdf"),
                   let vectorCG = RecordLayoutAssetStore.rasterizeVectorAsset(at: standardized) {
                    return (vectorCG, CGSize(width: vectorCG.width, height: vectorCG.height))
                }
                if let ci = CIImage(contentsOf: standardized, options: [.applyOrientationProperty: true]),
                   !ci.extent.isEmpty, !ci.extent.isInfinite {
                    let orientedSize = ci.extent.size
                    var normalized = ci.extent.origin == .zero
                        ? ci
                        : ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
                    let scale = min(
                        1.0,
                        min(maxSize.width / max(1, orientedSize.width), maxSize.height / max(1, orientedSize.height))
                    )
                    if scale < 0.999 {
                        normalized = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    }
                    let ctx = CIContext(options: nil)
                    if let cg = ctx.createCGImage(normalized, from: normalized.extent) {
                        return (cg, orientedSize)
                    }
                }
                guard let source = CGImageSourceCreateWithURL(standardized as CFURL, nil),
                      let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    return nil
                }
                return (cg, CGSize(width: cg.width, height: cg.height))
            }
            let prepared: MediaFormats.PreparedVideo?
            let asset: AVURLAsset
            if MediaFormats.isVideo(standardized) {
                if let prep = try? await MediaFormats.prepareVideoWithWarnings(standardized) {
                    prepared = prep
                    asset = prep.makeAsset(preciseTiming: true)
                } else {
                    prepared = nil
                    asset = AVURLAsset(url: standardized, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                }
            } else {
                prepared = nil
                asset = AVURLAsset(url: standardized, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            }
            defer { _ = prepared }

            var orientedNaturalSize: CGSize?
            if let videoTracks = try? await asset.loadTracks(withMediaType: .video),
               let videoTrack = videoTracks.first,
               let (rawSize, preferredTransform) = try? await videoTrack.load(.naturalSize, .preferredTransform) {
                let geom = VideoFrameGeometry(naturalSize: rawSize, orientation: preferredTransform)
                if geom.bounds.width > 0 && geom.bounds.height > 0 {
                    orientedNaturalSize = geom.bounds.size
                }
            }

            let duration = try? await asset.load(.duration)
            let maxSec = (duration?.isNumeric == true && duration!.seconds.isFinite && duration!.seconds > 0)
                ? max(0, duration!.seconds - 0.02)
                : clampedTime
            let targetSec = min(clampedTime, maxSec)

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = maxSize
            let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance

            let requested = CMTime(seconds: targetSec, preferredTimescale: 600)
            if let (img, _) = try? await generator.image(at: requested) {
                let nat = orientedNaturalSize ?? CGSize(width: img.width, height: img.height)
                return (img, nat)
            }
            if targetSec > 0, let (fallback, _) = try? await generator.image(at: .zero) {
                let nat = orientedNaturalSize ?? CGSize(width: fallback.width, height: fallback.height)
                return (fallback, nat)
            }
            return nil
        }.value

        guard let decoded else { return nil }
        let nsImage = NSImage(
            cgImage: decoded.cgImage,
            size: CGSize(width: decoded.cgImage.width, height: decoded.cgImage.height)
        )
        return (nsImage, decoded.naturalSize)
    }

    // MARK: - Live Frame Composition (Exact Export Parity)

    /// Composes the current preview frame using `CompositeRenderer.compose(...)` and `crossfade(...)`
    /// in `GradeEngine.rec709` working space, returning both the composed `CIImage` and its logical canvas rect.
    func composeCurrentFrame() -> (image: CIImage, canvas: CGRect)? {
        guard let plan else { return nil }
        let fullSize = plan.canvasSize
        guard fullSize.width > 0, fullSize.height > 0 else { return nil }

        frameSequence &+= 1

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
        let effectiveBase = effectiveBaseDirectory(for: plan)
        var slotImages: [CompositeSlotRole: CIImage] = [:]
        slotImages.reserveCapacity(slotSamples.count)

        for (role, sample) in slotSamples {
            if let image = fetchVisualImage(
                sourceID: sample.sourceID,
                at: sample.sampleTime.sourceTime,
                plan: plan,
                baseDirectory: effectiveBase
            ) {
                slotImages[role] = image
            }
        }

        var blurredSources: [String: CIImage] = [:]
        if case let .blurredSource(blurredID) = scene.titleCard?.background {
            let sampleTime = plan.clock.sampleTime(for: SourceSlotID(blurredID), at: masterTime)?.sourceTime ?? .zero
            if let image = fetchVisualImage(
                sourceID: blurredID,
                at: sampleTime,
                plan: plan,
                baseDirectory: effectiveBase
            ) {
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
            baseDirectory: effectiveBase,
            drawShadows: true,
            engine: engine
        )
    }

    private func fetchVisualImage(
        sourceID: String,
        at sourceTime: CMTime,
        plan: CompositePlan,
        baseDirectory: URL?
    ) -> CIImage? {
        let rawImage: CIImage?
        if let stillKey = stillKeyBySourceID[sourceID], let still = stillImages[stillKey] {
            rawImage = still
        } else if let channelKey = channelKeyBySourceID[sourceID], let channel = channels[channelKey] {
            rawImage = decodeNormalizedChannelImage(channel: channel, at: sourceTime)
        } else {
            rawImage = nil
        }

        guard var image = rawImage else { return nil }

        // Preprocess virtual source region crop + Hide Others identically to `CompositeRender.renderFrame` / `export`.
        if let source = plan.project.source(forID: sourceID) {
            let timeSeconds = sourceTime.isNumeric ? sourceTime.seconds : 0
            image = CompositeRenderer.prepareSourceImage(
                image,
                source: source,
                at: timeSeconds,
                ignoreRegions: plan.project.ignoreRegions,
                hideIgnoredRegions: plan.project.hideIgnoredRegions,
                baseDirectory: baseDirectory
            )
        }

        if let overrides = sourceEdits[sourceID], let grade = overrides.effectiveVisualGrade() {
            let timeSeconds = sourceTime.isNumeric ? sourceTime.seconds : nil
            let isStill = stillKeyBySourceID[sourceID].flatMap { stillImages[$0] } != nil
            let channel = channelKeyBySourceID[sourceID].flatMap { channels[$0] }
            let sourceIsHDR = !isStill && (channel.map {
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

    /// Decodes at most one `CVPixelBuffer` per shared channel per `composeCurrentFrame()` tick so sibling
    /// virtual regions carved from one recording always sample the exact same frame pixels.
    private func decodeNormalizedChannelImage(channel: PlayerChannel, at sourceTime: CMTime) -> CIImage? {
        if channel.lastDecodedFrameSequence == frameSequence, let cached = channel.lastNormalizedImage {
            return cached
        }
        guard let output = channel.videoOutput, let geometry = channel.geometry else {
            return channel.lastNormalizedImage
        }

        let queryTime: CMTime
        if isPlaying && channel.player.rate != 0 {
            let hostItemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            queryTime = hostItemTime.isValid ? hostItemTime : sourceTime
        } else {
            queryTime = sourceTime
        }

        if queryTime.isValid {
            let shouldPull = channel.lastNormalizedImage == nil || output.hasNewPixelBuffer(forItemTime: queryTime)
            if shouldPull,
               let pixels = output.copyPixelBuffer(forItemTime: queryTime, itemTimeForDisplay: nil) {
                let effectiveInput = Self.resolvedInputProfile(
                    for: pixels,
                    configured: channel.inputProfile,
                    trackTransfer: channel.trackTransfer
                )
                var presented = geometry.present(pixels, using: engine, input: effectiveInput)
                if presented.extent.origin != .zero, !presented.extent.isInfinite {
                    presented = presented.transformed(
                        by: CGAffineTransform(translationX: -presented.extent.minX, y: -presented.extent.minY)
                    )
                }
                channel.lastNormalizedImage = presented
                channel.lastFrameHadHDRTransform = GradeEngine.receivesHDRInputTransform(pixels, input: effectiveInput)
                channel.lastFetchedSourceTime = queryTime
            }
        }
        channel.lastDecodedFrameSequence = frameSequence
        return channel.lastNormalizedImage
    }

    private func cachedVisualImage(
        for sourceID: String,
        at masterTime: CMTime,
        plan: CompositePlan,
        baseDirectory: URL?
    ) -> CIImage? {
        let raw: CIImage?
        if let stillKey = stillKeyBySourceID[sourceID], let still = stillImages[stillKey] {
            raw = still
        } else if let channelKey = channelKeyBySourceID[sourceID], let channel = channels[channelKey] {
            raw = channel.lastNormalizedImage
        } else {
            raw = nil
        }
        guard let raw else { return nil }
        guard let source = plan.project.source(forID: sourceID) else { return raw }
        let nativeSeconds: Double
        if let sample = plan.clock.sampleTime(for: SourceSlotID(sourceID), at: masterTime),
           sample.sourceTime.isNumeric {
            nativeSeconds = sample.sourceTime.seconds
        } else {
            let masterSeconds = masterTime.isNumeric ? masterTime.seconds : currentTime
            nativeSeconds = CompositeProject.nativeTime(for: source, atMasterSeconds: masterSeconds)
        }
        return CompositeRenderer.prepareSourceImage(
            raw,
            source: source,
            at: nativeSeconds,
            ignoreRegions: plan.project.ignoreRegions,
            hideIgnoredRegions: plan.project.hideIgnoredRegions,
            baseDirectory: baseDirectory
        )
    }

    private func effectiveBaseDirectory(for plan: CompositePlan) -> URL? {
        baseDirectory ?? plan.project.sourceSessionDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        }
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
        let rate = playbackRate.isFinite && playbackRate != 0 ? playbackRate : 1.0
        let nextTime = playAnchorMasterTime + (now - playAnchorHostTime) * rate
        if rate > 0 && duration > 0 && nextTime >= duration {
            currentTime = duration
            pause()
            return
        }
        if rate < 0 && nextTime <= 0 {
            currentTime = 0
            pause()
            return
        }
        currentTime = min(max(0, duration), max(0, nextTime))
        updateActiveSceneID(for: currentTime, in: plan)
        let nextHalfScale = plan.project.output.halfScalePreview
        if halfScaleActive != nextHalfScale {
            halfScaleActive = nextHalfScale
        }
        if rate > 0 {
            syncPlayersDuringPlayback(at: currentTime)
        } else {
            syncPlayersForReverseShuttle(at: currentTime)
        }
        requestRedraw()
    }

    private func syncPlayersForReverseShuttle(at masterSeconds: Double) {
        guard let plan else { return }
        let masterTime = TimelineEdits.roundedTime(masterSeconds)
        let tolerance = CMTime(seconds: 0.04, preferredTimescale: 600)
        editedSound.pause()
        for (channelKey, channel) in channels {
            if channel.player.rate != 0 {
                channel.player.pause()
            }
            channel.player.isMuted = true
            guard let sample = sampleTime(for: channel, in: plan, at: masterTime) else { continue }
            let targetTime = sample.sourceTime
            let currentSec = channel.player.currentTime().seconds
            if !currentSec.isFinite || abs(currentSec - targetTime.seconds) > 0.025 {
                let key = channelKey
                channel.player.seek(to: targetTime, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
                    guard finished else { return }
                    Task { @MainActor [weak self] in
                        self?.channels[key]?.lastNormalizedImage = nil
                        self?.requestRedraw()
                    }
                }
            }
        }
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

    private func sampleTime(for channel: PlayerChannel, in plan: CompositePlan, at masterTime: CMTime) -> SourceSampleTime? {
        for sourceID in channel.boundSourceIDs {
            if let sample = plan.clock.sampleTime(for: SourceSlotID(sourceID), at: masterTime) {
                return sample
            }
        }
        return nil
    }

    private func syncPlayersDuringPlayback(at masterSeconds: Double, forceSeek: Bool = false) {
        guard let plan else { return }
        let masterTime = TimelineEdits.roundedTime(masterSeconds)
        let voicesByID = Dictionary(uniqueKeysWithValues: plan.audioVoices.map { ($0.sourceID, $0) })
        let blurredIDs = activeBlurredSourceIDs(in: plan, at: masterTime)
        editedSound.play(plan.audioVoices, at: masterSeconds, rate: playbackRate, forceSeek: forceSeek)

        for (channelKey, channel) in channels {
            guard let sample = sampleTime(for: channel, in: plan, at: masterTime) else {
                if channel.player.rate != 0 { channel.player.pause() }
                channel.player.isMuted = true
                if channel.boundSourceIDs.contains(where: { blurredIDs.contains($0) }) {
                    let currentSec = channel.player.currentTime().seconds
                    if forceSeek || channel.lastNormalizedImage == nil || !currentSec.isFinite || abs(currentSec) > 0.05 {
                        channel.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                            Task { @MainActor [weak self] in
                                self?.channels[channelKey]?.lastNormalizedImage = nil
                                self?.requestRedraw()
                            }
                        }
                    }
                }
                continue
            }

            let targetTime = sample.sourceTime
            let shouldPlay = !sample.isHeld && !sample.isFrozen && sample.instantaneousRate > 0

            if let voiceID = channel.audioVoiceSourceID, let voice = voicesByID[voiceID], shouldPlay,
               !editedSound.carries(voiceID) {
                let clampedVolume = voice.previewVolume(atMasterTime: masterSeconds)
                channel.player.isMuted = clampedVolume <= 0
                channel.player.volume = clampedVolume
            } else {
                channel.player.isMuted = true
            }

            if !shouldPlay {
                if channel.player.rate != 0 { channel.player.pause() }
                if forceSeek || abs(channel.player.currentTime().seconds - targetTime.seconds) > 0.08 {
                    channel.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                continue
            }

            let playerSeconds = channel.player.currentTime().seconds
            let targetSeconds = targetTime.seconds
            let drift = playerSeconds.isFinite && targetSeconds.isFinite ? abs(playerSeconds - targetSeconds) : .infinity

            if forceSeek || drift > 0.14 {
                channel.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            let effectivePlaybackRate = playbackRate.isFinite && playbackRate > 0 ? playbackRate : 1.0
            let targetRate = Float(sample.instantaneousRate * effectivePlaybackRate)
            if abs(channel.player.rate - targetRate) > 0.01 {
                channel.player.rate = targetRate
            }
        }
    }

    private func syncPlayersForScrub(at masterSeconds: Double) {
        guard let plan else { return }
        let masterTime = TimelineEdits.roundedTime(masterSeconds)
        seekRevision &+= 1
        let revision = seekRevision
        let blurredIDs = activeBlurredSourceIDs(in: plan, at: masterTime)

        for (channelKey, channel) in channels {
            channel.player.pause()
            let targetTime: CMTime
            if let sample = sampleTime(for: channel, in: plan, at: masterTime) {
                targetTime = sample.sourceTime
            } else if channel.boundSourceIDs.contains(where: { blurredIDs.contains($0) }) {
                targetTime = .zero
            } else {
                continue
            }
            let key = channelKey
            channel.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.seekRevision == revision else { return }
                    self.channels[key]?.lastNormalizedImage = nil
                    self.bumpThumbnailRevision()
                    self.requestRedraw()
                }
            }
        }
    }

    private func applyAudioSettings(to channel: PlayerChannel, voice: CompositePlannedAudioVoice?) {
        if let voice {
            channel.audioActive = true
            channel.audioVolume = Float(min(2.0, max(0.0, voice.baseGain)))
            channel.player.isMuted = false
            channel.player.volume = channel.audioVolume
        } else {
            channel.audioActive = false
            channel.audioVolume = 0
            channel.player.isMuted = true
        }
    }

    private func tearDownAllChannels() {
        editedSound.tearDown()
        for channel in channels.values {
            channel.tearDown()
        }
        channels = [:]
        channelKeyBySourceID = [:]
        stillImages = [:]
        stillKeyBySourceID = [:]
        preloadedCardImages = [:]
        preloadedBorderImages = [:]
        preloadedPartImages = [:]
        loadedLayoutAssetPaths = []
        layoutThumbnailCache.removeAll()
        lastRegionStateHash = 0
        bumpThumbnailRevision()
    }

    private static func regionStateHash(for project: CompositeProject) -> Int {
        var hasher = Hasher()
        hasher.combine(project.hideIgnoredRegions)
        hasher.combine(project.ignoreRegions)
        for source in project.sources {
            hasher.combine(source.id)
            hasher.combine(source.region)
        }
        return hasher.finalize()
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

    private static func makePlayerChannel(
        key: DecodeChannelKey,
        url: URL,
        needsVideo: Bool,
        inputProfile: InputProfile
    ) async throws -> PlayerChannel {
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

        if let videoTrack = videoTracks.first, needsVideo {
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

        return PlayerChannel(
            key: key,
            url: url,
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
