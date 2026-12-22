import CoreImage
import Foundation
import LuttyMLRuntime
import os

/// Developed RAW previews shared by the viewer, Multi, Cull and neighbour prefetching. Entries are the pictures
/// `PreviewMedia.RawPreviewCache` develops. Callers that ask for one picture at the same time share one
/// development, and the least recently used entries leave when the store passes its byte limit.
public final class RawPreviewStore: @unchecked Sendable {
    package typealias Develop = @Sendable (_ url: URL, _ engine: GradeEngine, _ lensCorrection: Bool,
                                           _ input: InputProfile) throws -> CIImage

    /// The current picture and one neighbour stay whatever they weigh.
    static let minimumEntryCount = 2

    private final class Development: @unchecked Sendable {
        /// Held by the caller that develops, so its waiters lend it their priority.
        let lock = OSAllocatedUnfairLock()
        /// Guarded by the store's lock.
        var users = 0
    }

    private let byteLimit: Int
    private let develop: Develop
    private let lock = NSLock()
    private var entries: [(key: PreviewCache.Key, image: CIImage, bytes: Int)] = []
    private var developments: [PreviewCache.Key: Development] = [:]
    private var generation = 0

    public convenience init() {
        self.init(byteLimit: ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 128 << 20 : 256 << 20) {
            try PreviewMedia.RawPreviewCache().openStill($0, using: $1, lensCorrection: $2, input: $3)
        }
    }

    package init(byteLimit: Int, develop: @escaping Develop) {
        self.byteLimit = byteLimit
        self.develop = develop
        ModelRuntime.addMemoryPressureObserver { [weak self] event in
            guard event.contains(.warning) || event.contains(.critical) else { return }
            self?.clear()
        }
    }

    public func clear() {
        lock.withLock {
            generation += 1
            entries.removeAll()
        }
    }

    /// Same picture as `PreviewMedia.RawPreviewCache.openStill`. Only RAW files are kept.
    public func openStill(_ url: URL, using engine: GradeEngine, lensCorrection: Bool = true,
                          input: InputProfile = .display) throws -> CIImage {
        let input: InputProfile = input == .cameraRaw ? .cameraRaw : .display
        let variant = "\(input.rawValue)|\(lensCorrection)"
        guard url.pathExtension.lowercased() == "arw",
              let key = try? PreviewCache.Key(source: url, variant: variant,
                                              longEdge: Int(GradeEngine.rawPreviewLongEdge)) else {
            return try develop(url, engine, lensCorrection, input)
        }
        let cached = lock.withLock { cachedImage(for: key) }
        if let cached { return cached }

        let development = enter(key)
        defer { leave(development, for: key) }
        development.lock.lock()
        defer { development.lock.unlock() }
        // The previous holder stored the picture, or failed or was cancelled and leaves the work to this caller.
        let (stored, revision) = lock.withLock { (cachedImage(for: key), generation) }
        if let stored { return stored }
        try Task.checkCancellation()
        let image = try develop(url, engine, lensCorrection, input)
        lock.withLock {
            guard revision == generation else { return }
            let extent = image.extent.integral
            guard !extent.isEmpty, !extent.isInfinite else { return }
            entries.append((key, image, Int(extent.width) * Int(extent.height) * 8))
            var bytes = entries.reduce(0) { $0 + $1.bytes }
            while bytes > byteLimit, entries.count > Self.minimumEntryCount { bytes -= entries.removeFirst().bytes }
        }
        return image
    }

    private func enter(_ key: PreviewCache.Key) -> Development {
        lock.withLock {
            let development = developments[key] ?? Development()
            development.users += 1
            developments[key] = development
            return development
        }
    }

    private func leave(_ development: Development, for key: PreviewCache.Key) {
        lock.withLock {
            development.users -= 1
            if development.users == 0 { developments[key] = nil }
        }
    }

    private func cachedImage(for key: PreviewCache.Key) -> CIImage? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.image
    }
}
