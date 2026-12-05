import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import LuttyCore
import SwiftUI

/// Bounded, actor-isolated asynchronous thumbnail cache for `NLETimelineView` filmstrips and stills.
///
/// Stores `CGImage` values directly (Sendable across Apple platforms) with a bounded LRU eviction policy,
/// quantized time buckets (50 ms), and in-flight request deduplication.
actor NLEFilmstripCache {
    static let shared = NLEFilmstripCache()

    static let thumbnailMaxSize = CGSize(width: 160, height: 90)
    static let timeBucketMilliseconds: Int = 50
    static let maxEntries: Int = 240

    struct Key: Hashable, Sendable {
        let urlPath: String
        /// Quantized source timestamp in milliseconds, or `-1` for still images.
        let bucketMs: Int
        let isStill: Bool

        init(url: URL, timeSeconds: Double?, isStill: Bool) {
            self.urlPath = url.standardizedFileURL.path
            self.isStill = isStill
            if isStill {
                self.bucketMs = -1
            } else {
                self.bucketMs = NLEFilmstripCache.quantizeTimeMs(timeSeconds ?? 0)
            }
        }
    }

    private struct InFlightEntry {
        let task: Task<CGImage?, Never>
        var waiters: Int
    }

    private var storage: [Key: CGImage] = [:]
    private var lruOrder: [Key] = []
    private var inFlight: [Key: InFlightEntry] = [:]

    static func quantizeTimeMs(_ seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let step = Double(timeBucketMilliseconds)
        return Int(((seconds * 1000.0) / step).rounded()) * timeBucketMilliseconds
    }

    func cachedImage(for key: Key) -> CGImage? {
        guard let image = storage[key] else { return nil }
        touchLRU(key)
        return image
    }

    func clear() {
        for entry in inFlight.values {
            entry.task.cancel()
        }
        inFlight.removeAll()
        storage.removeAll()
        lruOrder.removeAll()
    }

    /// Returns a cached thumbnail or generates one asynchronously with bounded LRU eviction and deduplication.
    func thumbnail(url: URL, timeSeconds: Double?, isStill: Bool) async -> CGImage? {
        let key = Key(url: url, timeSeconds: timeSeconds, isStill: isStill)
        if let hit = storage[key] {
            touchLRU(key)
            return hit
        }

        let task: Task<CGImage?, Never>
        if var existing = inFlight[key] {
            existing.waiters += 1
            inFlight[key] = existing
            task = existing.task
        } else {
            let bucketSeconds = isStill ? 0 : Double(key.bucketMs) / 1000.0
            let created = Task.detached(priority: .utility) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                if isStill {
                    return Self.generateStillThumbnail(url: url)
                } else {
                    return await Self.generateVideoThumbnail(url: url, seconds: bucketSeconds)
                }
            }
            inFlight[key] = InFlightEntry(task: created, waiters: 1)
            task = created
        }

        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.releaseWaiter(for: key) }
        }

        if !Task.isCancelled {
            finishWaiter(for: key, result: image)
        }
        return Task.isCancelled ? nil : image
    }

    private func releaseWaiter(for key: Key) {
        guard var entry = inFlight[key] else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            entry.task.cancel()
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
        }
    }

    private func finishWaiter(for key: Key, result: CGImage?) {
        if let result {
            insert(result, for: key)
        }
        guard var entry = inFlight[key] else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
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
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let maxDim = Int(max(thumbnailMaxSize.width, thumbnailMaxSize.height))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDim,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func generateVideoThumbnail(url: URL, seconds: Double) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = thumbnailMaxSize
        let tolerance = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let requested = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        do {
            let (cgImage, _) = try await generator.image(at: requested)
            return Task.isCancelled ? nil : cgImage
        } catch {
            return nil
        }
    }
}

/// Main-actor observable bridge driving asynchronous filmstrip thumbnail loads for `NLEVideoLaneView`.
@MainActor
final class NLEFilmstripLoader: ObservableObject {
    struct TileRequest: Hashable, Sendable {
        let key: NLEFilmstripCache.Key
        let url: URL
        let timeSeconds: Double?
        let isStill: Bool

        init(url: URL, timeSeconds: Double?, isStill: Bool) {
            self.url = url
            self.timeSeconds = timeSeconds
            self.isStill = isStill
            self.key = NLEFilmstripCache.Key(url: url, timeSeconds: timeSeconds, isStill: isStill)
        }
    }

    @Published private(set) var thumbnails: [NLEFilmstripCache.Key: CGImage] = [:]

    private let cache: NLEFilmstripCache
    private var tasks: [NLEFilmstripCache.Key: Task<Void, Never>] = [:]
    private var activeKeys: Set<NLEFilmstripCache.Key> = []
    private var sourceSignature: String = ""

    init(cache: NLEFilmstripCache = .shared) {
        self.cache = cache
    }

    func image(for key: NLEFilmstripCache.Key) -> CGImage? {
        thumbnails[key]
    }

    func updateVisibleTiles(_ requests: [TileRequest], sourceSignature: String) {
        if self.sourceSignature != sourceSignature {
            cancelAll()
            thumbnails.removeAll()
            self.sourceSignature = sourceSignature
        }

        let nextKeys = Set(requests.map(\.key))
        for (key, task) in tasks where !nextKeys.contains(key) {
            task.cancel()
            tasks.removeValue(forKey: key)
        }

        if thumbnails.count > 160 {
            thumbnails = thumbnails.filter { nextKeys.contains($0.key) }
        }

        activeKeys = nextKeys

        for request in requests {
            guard thumbnails[request.key] == nil, tasks[request.key] == nil else { continue }
            let cacheRef = cache
            let key = request.key
            let url = request.url
            let timeSeconds = request.timeSeconds
            let isStill = request.isStill
            tasks[key] = Task { [weak self] in
                let cgImage = await cacheRef.thumbnail(url: url, timeSeconds: timeSeconds, isStill: isStill)
                guard !Task.isCancelled, let self else { return }
                self.tasks.removeValue(forKey: key)
                guard self.activeKeys.contains(key), let cgImage else { return }
                self.thumbnails[key] = cgImage
            }
        }
    }

    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        activeKeys.removeAll()
    }
}
