import CoreGraphics
import Foundation
import LuttyFoundation
@preconcurrency import QuickLookThumbnailing

/// Abstracts Quick Look thumbnail generation so tests can verify timeouts, cancellation, and fallbacks deterministically.
public protocol QuickLookThumbnailProvider: Sendable {
    func thumbnail(for url: URL, longEdge: Int, scale: CGFloat) async -> CGImage?
}

/// Live Quick Look thumbnail provider backed by `QLThumbnailGenerator` (strictly `.thumbnail`, never `.icon`).
public struct SystemQuickLookThumbnailProvider: QuickLookThumbnailProvider {
    public init() {}

    public func thumbnail(for url: URL, longEdge: Int, scale: CGFloat) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let size = CGSize(width: longEdge, height: longEdge)
        let request = QLThumbnailGenerator.Request(
            fileAt: url.mediaFile,
            size: size,
            scale: max(1, scale),
            representationTypes: .thumbnail
        )
        return await withTaskCancellationHandler {
            do {
                let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                guard !Task.isCancelled else { return nil }
                return representation.cgImage
            } catch {
                return nil
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
    }
}

/// Fast provisional system thumbnails for instant media grid tiles while Lutty's authoritative poster decodes (Plan 94).
public enum QuickLookThumbnails {
    /// Requests a Quick Look `.thumbnail` representation for `url`, bounded by `timeout`.
    /// Skips Matroska containers (`.mkv`/`.webm`) and non-file URLs, and returns `nil` gracefully on miss/error/timeout.
    public static func thumbnail(
        for url: URL,
        longEdge: Int = 160,
        scale: CGFloat = 2,
        timeout: Duration = .milliseconds(400),
        provider: any QuickLookThumbnailProvider = SystemQuickLookThumbnailProvider()
    ) async -> CGImage? {
        guard !Task.isCancelled,
              url.isFileURL,
              longEdge > 0,
              !MediaFormats.isMatroska(url),
              url.pathExtension.lowercased() != "webm" else { return nil }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        guard clock.now < deadline else { return nil }

        let (stream, continuation) = AsyncStream<CGImage?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task.detached(priority: .utility) {
            defer { continuation.finish() }
            let image = await provider.thumbnail(for: url, longEdge: longEdge, scale: scale)
            guard !Task.isCancelled, clock.now < deadline else { return }
            continuation.yield(image)
        }
        let timer = Task {
            try? await clock.sleep(until: deadline)
            worker.cancel()
            continuation.finish()
        }
        defer {
            continuation.finish()
            worker.cancel()
            timer.cancel()
        }

        let result = await withTaskCancellationHandler {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next() ?? nil
        } onCancel: {
            worker.cancel()
            timer.cancel()
            continuation.finish()
        }
        return Task.isCancelled ? nil : result
    }
}
