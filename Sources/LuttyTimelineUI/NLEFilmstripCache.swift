import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import LuttyCore
import os
import SwiftUI
import LuttyDesignSystem

/// Bounded, actor-isolated asynchronous thumbnail cache for `NLETimelineView` filmstrips and stills.
///
/// Stores `CGImage` values directly (Sendable across Apple platforms) with a bounded LRU eviction policy,
/// quantized time buckets (50 ms), bounded video decode concurrency, cached generators, and token-safe
/// in-flight request deduplication.
package actor NLEFilmstripCache {
    package static let shared = NLEFilmstripCache()

    package static let thumbnailMaxSize = CGSize(width: 160, height: 90)
    package static let timeBucketMilliseconds: Int = 50
    package static let maxEntries: Int = 240
    package static let maxConcurrentVideoDecodes: Int = 3
    package static let maxCachedGenerators: Int = 8

    package struct Key: Hashable, Sendable {
        package let urlPath: String
        /// Quantized source timestamp in milliseconds, or `-1` for still images.
        package let bucketMs: Int
        package let isStill: Bool

        package init(url: URL, timeSeconds: Double?, isStill: Bool) {
            self.init(urlPath: url.standardizedFileURL.path, timeSeconds: timeSeconds, isStill: isStill)
        }

        /// `urlPath` is the file's `standardizedFileURL.path`. Standardizing is slow, so a caller with many tiles of
        /// one file does it once.
        package init(urlPath: String, timeSeconds: Double?, isStill: Bool) {
            self.urlPath = urlPath
            self.isStill = isStill
            if isStill {
                self.bucketMs = -1
            } else {
                self.bucketMs = NLEFilmstripCache.quantizeTimeMs(timeSeconds ?? 0)
            }
        }
    }

    private struct InFlightEntry {
        let token: UUID
        let task: Task<CGImage?, Never>
        var waiters: Int
    }

    private final class GeneratorBox: @unchecked Sendable {
        let generator: AVAssetImageGenerator

        init(url: URL, maxSize: CGSize) {
            let asset = AVURLAsset(url: url.mediaFile)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = maxSize
            let tolerance = CMTime(value: 1, timescale: 20)
            gen.requestedTimeToleranceBefore = tolerance
            gen.requestedTimeToleranceAfter = tolerance
            self.generator = gen
        }

        func image(at time: CMTime) async throws -> CGImage {
            let (cgImage, _) = try await generator.image(at: time)
            return cgImage
        }

        func cancelAll() {
            generator.cancelAllCGImageGeneration()
        }
    }

    private var storage: [Key: CGImage] = [:]
    private var lruOrder: [Key] = []
    private var inFlight: [Key: InFlightEntry] = [:]
    private var activeVideoDecodes: Int = 0
    private var decodeWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var generators: [String: GeneratorBox] = [:]
    private var generatorLRU: [String] = []

    package static func quantizeTimeMs(_ seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let bounded = min(seconds, 86_400.0 * 365.0)
        let step = Double(timeBucketMilliseconds)
        return Int(((bounded * 1000.0) / step).rounded()) * timeBucketMilliseconds
    }

    package func cachedImage(for key: Key) -> CGImage? {
        guard let image = storage[key] else { return nil }
        touchLRU(key)
        return image
    }

    package func clear() {
        for entry in inFlight.values {
            entry.task.cancel()
        }
        inFlight.removeAll()
        for waiter in decodeWaiters {
            waiter.continuation.resume(returning: false)
        }
        decodeWaiters.removeAll()
        for gen in generators.values {
            gen.cancelAll()
        }
        generators.removeAll()
        generatorLRU.removeAll()
        storage.removeAll()
        lruOrder.removeAll()
    }

    /// Returns a cached thumbnail or generates one asynchronously with bounded LRU eviction and deduplication.
    package func thumbnail(url: URL, timeSeconds: Double?, isStill: Bool) async -> CGImage? {
        let key = Key(url: url, timeSeconds: timeSeconds, isStill: isStill)
        if let hit = storage[key] {
            touchLRU(key)
            return hit
        }

        let token: UUID
        let task: Task<CGImage?, Never>
        if var existing = inFlight[key], !existing.task.isCancelled {
            existing.waiters += 1
            inFlight[key] = existing
            token = existing.token
            task = existing.task
        } else {
            let bucketSeconds = isStill ? 0 : Double(key.bucketMs) / 1000.0
            let created = Task(priority: .utility) { [weak self] () -> CGImage? in
                guard let self, !Task.isCancelled else { return nil }
                if isStill {
                    return await Task.detached(priority: .utility) {
                        Self.generateStillThumbnail(url: url)
                    }.value
                } else {
                    return await self.decodeVideoThumbnail(url: url, seconds: bucketSeconds)
                }
            }
            let newToken = UUID()
            inFlight[key] = InFlightEntry(token: newToken, task: created, waiters: 1)
            token = newToken
            task = created
        }

        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.releaseWaiter(for: key, token: token) }
        }

        if !Task.isCancelled {
            finishWaiter(for: key, token: token, result: image)
        }
        return Task.isCancelled ? nil : image
    }

    private func releaseWaiter(for key: Key, token: UUID) {
        guard var entry = inFlight[key], entry.token == token else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            entry.task.cancel()
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
        }
    }

    private func finishWaiter(for key: Key, token: UUID, result: CGImage?) {
        if let result {
            insert(result, for: key)
        }
        guard var entry = inFlight[key], entry.token == token else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
        }
    }

    private func acquireDecodeSlot() async -> Bool {
        guard !Task.isCancelled else { return false }
        if activeVideoDecodes < Self.maxConcurrentVideoDecodes {
            activeVideoDecodes += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if activeVideoDecodes < Self.maxConcurrentVideoDecodes {
                    activeVideoDecodes += 1
                    continuation.resume(returning: true)
                } else {
                    decodeWaiters.append((id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelDecodeWaiter(id: waiterID) }
        }
    }

    private func cancelDecodeWaiter(id: UUID) {
        if let idx = decodeWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = decodeWaiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    private func releaseDecodeSlot() {
        if !decodeWaiters.isEmpty {
            let next = decodeWaiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeVideoDecodes = max(0, activeVideoDecodes - 1)
    }

    private func generator(for url: URL) -> GeneratorBox {
        let path = url.standardizedFileURL.path
        if let existing = generators[path] {
            touchGeneratorLRU(path)
            return existing
        }
        let gen = GeneratorBox(url: url, maxSize: Self.thumbnailMaxSize)
        generators[path] = gen
        touchGeneratorLRU(path)
        while generatorLRU.count > Self.maxCachedGenerators {
            let oldest = generatorLRU.removeFirst()
            if let evicted = generators.removeValue(forKey: oldest) {
                evicted.cancelAll()
            }
        }
        return gen
    }

    private func touchGeneratorLRU(_ path: String) {
        if let idx = generatorLRU.firstIndex(of: path) {
            generatorLRU.remove(at: idx)
        }
        generatorLRU.append(path)
    }

    private func decodeVideoThumbnail(url: URL, seconds: Double) async -> CGImage? {
        guard await acquireDecodeSlot() else { return nil }
        defer { releaseDecodeSlot() }
        guard !Task.isCancelled else { return nil }
        let gen = generator(for: url)
        let requested = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        do {
            let cgImage = try await gen.image(at: requested)
            return Task.isCancelled ? nil : cgImage
        } catch {
            return nil
        }
    }

    private func insert(_ image: CGImage, for key: Key) {
        storage[key] = image
        touchLRU(key)
        while lruOrder.count > Self.maxEntries {
            let oldest = lruOrder.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }

    private func touchLRU(_ key: Key) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private static func generateStillThumbnail(url: URL) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        guard let source = CGImageSourceCreateWithURL(url.mediaFile as CFURL, nil) else { return nil }
        let maxDim = Int(max(thumbnailMaxSize.width, thumbnailMaxSize.height))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDim,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Main-actor observable bridge driving asynchronous filmstrip thumbnail loads for `NLEVideoLaneView`.
@MainActor
package final class NLEFilmstripLoader: ObservableObject {
    package struct TileRequest: Hashable, Sendable {
        package let key: NLEFilmstripCache.Key
        package let url: URL
        package let timeSeconds: Double?
        package let isStill: Bool

        package init(url: URL, urlPath: String, timeSeconds: Double?, isStill: Bool) {
            self.url = url
            self.timeSeconds = timeSeconds
            self.isStill = isStill
            self.key = NLEFilmstripCache.Key(urlPath: urlPath, timeSeconds: timeSeconds, isStill: isStill)
        }
    }

    @Published package private(set) var thumbnails: [NLEFilmstripCache.Key: CGImage] = [:]

    private let cache: NLEFilmstripCache
    private let taskStore = OSAllocatedUnfairLock<[NLEFilmstripCache.Key: Task<Void, Never>]>(initialState: [:])
    private let flushTaskStore = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    private var pendingThumbnails: [NLEFilmstripCache.Key: CGImage] = [:]
    private var activeKeys: Set<NLEFilmstripCache.Key> = []
    private var sourceSignature: String = ""

    package init(cache: NLEFilmstripCache = .shared) {
        self.cache = cache
    }

    deinit {
        let tasks = taskStore.withLock { store -> [Task<Void, Never>] in
            let values = Array(store.values)
            store.removeAll()
            return values
        }
        for task in tasks {
            task.cancel()
        }
        let flush = flushTaskStore.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = nil
            return existing
        }
        flush?.cancel()
    }

    package func image(for key: NLEFilmstripCache.Key) -> CGImage? {
        thumbnails[key]
    }

    package func updateVisibleTiles(_ requests: [TileRequest], sourceSignature: String) {
        if self.sourceSignature != sourceSignature {
            cancelAll()
            thumbnails.removeAll()
            self.sourceSignature = sourceSignature
        }

        let nextKeys = Set(requests.map(\.key))
        let cancelledTasks = taskStore.withLock { store -> [Task<Void, Never>] in
            var toCancel: [Task<Void, Never>] = []
            for (key, task) in store where !nextKeys.contains(key) {
                toCancel.append(task)
                store.removeValue(forKey: key)
            }
            return toCancel
        }
        for task in cancelledTasks {
            task.cancel()
        }

        if thumbnails.count > 160 {
            thumbnails = thumbnails.filter { nextKeys.contains($0.key) }
        }
        if !pendingThumbnails.isEmpty {
            pendingThumbnails = pendingThumbnails.filter { nextKeys.contains($0.key) }
        }

        activeKeys = nextKeys

        for request in requests {
            let alreadyQueued = taskStore.withLock { $0[request.key] != nil }
            guard thumbnails[request.key] == nil, pendingThumbnails[request.key] == nil, !alreadyQueued else { continue }
            let cacheRef = cache
            let key = request.key
            let url = request.url
            let timeSeconds = request.timeSeconds
            let isStill = request.isStill
            let task = Task { [weak self] in
                let cgImage = await cacheRef.thumbnail(url: url, timeSeconds: timeSeconds, isStill: isStill)
                guard !Task.isCancelled, let self else { return }
                let remaining = self.taskStore.withLock { store -> Int in
                    store.removeValue(forKey: key)
                    return store.count
                }
                if self.activeKeys.contains(key), let cgImage {
                    self.pendingThumbnails[key] = cgImage
                }
                if remaining == 0 {
                    self.flushPendingThumbnails()
                } else {
                    self.scheduleFlushIfNeeded()
                }
            }
            taskStore.withLock { $0[key] = task }
        }
    }

    package func cancelAll() {
        let tasks = taskStore.withLock { store -> [Task<Void, Never>] in
            let values = Array(store.values)
            store.removeAll()
            return values
        }
        for task in tasks {
            task.cancel()
        }
        let flush = flushTaskStore.withLock { current -> Task<Void, Never>? in
            let existing = current
            current = nil
            return existing
        }
        flush?.cancel()
        pendingThumbnails.removeAll()
        activeKeys.removeAll()
    }

    private func scheduleFlushIfNeeded() {
        let alreadyScheduled = flushTaskStore.withLock { $0 != nil }
        guard !alreadyScheduled else { return }
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(32))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.flushPendingThumbnails()
        }
        flushTaskStore.withLock { $0 = task }
    }

    private func flushPendingThumbnails() {
        let existingFlush = flushTaskStore.withLock { current -> Task<Void, Never>? in
            let old = current
            current = nil
            return old
        }
        existingFlush?.cancel()
        guard !pendingThumbnails.isEmpty else { return }
        var next = thumbnails
        for (key, image) in pendingThumbnails where activeKeys.contains(key) {
            next[key] = image
        }
        pendingThumbnails.removeAll()
        thumbnails = next
    }
}
