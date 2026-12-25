@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
@preconcurrency import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// Background incremental indexer that decodes stills and sampled video frames, computes OpenCLIP
/// embeddings via `SemanticModel`, and persists them to `SemanticIndexStore` (Plan 50 Stage 3 Core).
///
/// ### Frame extraction & S-Log3 TODO
/// - Stills decode at 320 px long edge via `PreviewMedia.poster(from:longEdge:)` (using fast embedded
///   EXIF thumbnails for RAW/JPEG when available).
/// - Videos sample `sampleTimes(duration:)` timestamps (1 frame / 2.0 s, clamped to `3...600`, strictly
///   inside `(0, duration)`) via `AVAssetImageGenerator` at 320 px max size.
/// - **Stage-3-shipping TODO:** Video frames are currently extracted directly as raw decoded frames
///   without running `GradeEngine` S-Log3-to-Rec.709 normalization (`MediaFiles.input(for:)` only
///   identifies the input profile; no lightweight standalone CI transform helper exists yet). Note
///   that Stage 2 spike measurements (`Scripts/openclip-spike-results.md`) did not observe log-footage
///   degradation on the bundled S-Log3 lavender sample, but full multi-clip evaluation before shipping
///   Stage 3 should decide whether to insert `GradeEngine`'s default log rendering here.
public actor SemanticIndexer {
    public static let defaultLongEdge: Int = 320
    public static let defaultMaxConcurrency: Int = 2
    public static let minVideoSampleFrames: Int = 3
    public static let maxVideoSampleFrames: Int = 600
    public static let secondsPerVideoSample: Double = 2.0

    /// Outcome summary for one indexing pass.
    public struct Summary: Hashable, Sendable {
        public let total: Int
        public let indexed: Int
        public let skipped: Int
        public let failed: Int

        public init(total: Int, indexed: Int, skipped: Int, failed: Int) {
            self.total = total
            self.indexed = indexed
            self.skipped = skipped
            self.failed = failed
        }
    }

    private enum FileOutcome: Sendable {
        case indexed
        case skipped
        case failed
    }

    public nonisolated let longEdge: Int
    public nonisolated let maxConcurrency: Int

    public init(
        longEdge: Int = defaultLongEdge,
        maxConcurrency: Int = defaultMaxConcurrency
    ) {
        self.longEdge = max(1, longEdge)
        self.maxConcurrency = max(1, min(maxConcurrency, 2))
    }

    // MARK: - Pure Sampling & Pooling Math

    /// Computes evenly spaced sample timestamps strictly inside `(0, duration)` at a nominal rate of
    /// 1 frame per 2.0 seconds, clamped to `3...600` frames, so a half-hour talk is seen every 3 seconds.
    ///
    /// Returns `[0]` when `duration <= 0` or non-finite.
    public static func sampleTimes(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [0] }
        let rawCount = Int((duration / secondsPerVideoSample).rounded())
        let count = max(minVideoSampleFrames, min(maxVideoSampleFrames, rawCount))
        let step = duration / Double(count + 1)
        var times: [Double] = []
        times.reserveCapacity(count)
        for index in 1...count {
            times.append(step * Double(index))
        }
        return times
    }

    /// Computes the L2-normalized elementwise mean of `vectors` (accumulated in `Double`).
    /// Returns an empty array if `vectors` is empty or contains mismatched dimensions.
    public static func meanEmbedding(of vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first, !first.isEmpty else { return [] }
        let dim = first.count
        var sums = [Double](repeating: 0, count: dim)
        var validCount = 0
        for vector in vectors {
            guard vector.count == dim, vector.allSatisfy(\.isFinite) else { continue }
            for index in 0..<dim {
                sums[index] += Double(vector[index])
            }
            validCount += 1
        }
        guard validCount > 0 else { return [] }
        let invCount = 1.0 / Double(validCount)
        let mean = sums.map { Float($0 * invCount) }
        return SemanticRanking.l2Normalize(mean)
    }

    // MARK: - Indexing

    /// Indexes `urls` incrementally into `store` using `model`.
    ///
    /// - Fails fast before touching any media file or `store` if `model` artifacts are unavailable.
    /// - Skips files whose current `SourceFingerprint` + `(modelID, modelVersion)` is already stored.
    /// - Bounds parallel file work to `maxConcurrency` (≤ 2).
    /// - Counts per-file decode/embedding failures instead of aborting the batch.
    /// - Reports `(done, total)` via `progress` after each file completes.
    /// - Honours cooperative task cancellation between files.
    @discardableResult
    public func index(
        urls: [URL],
        model: SemanticModel,
        store: SemanticIndexStore,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> Summary {
        try Task.checkCancellation()
        // Fail fast before inspecting files or touching the store if the model is unavailable.
        try model.validateAvailability()

        let total = urls.count
        guard total > 0 else {
            return Summary(total: 0, indexed: 0, skipped: 0, failed: 0)
        }

        let workerLimit = maxConcurrency
        let targetLongEdge = longEdge
        let modelID = model.modelID
        let modelVersion = model.modelVersion

        var indexedCount = 0
        var skippedCount = 0
        var failedCount = 0
        var doneCount = 0

        try await withThrowingTaskGroup(of: FileOutcome.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < total, !Task.isCancelled else { return }
                let url = urls[nextIndex]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    return try await Self.processFile(
                        url: url,
                        model: model,
                        modelID: modelID,
                        modelVersion: modelVersion,
                        store: store,
                        longEdge: targetLongEdge
                    )
                }
            }

            for _ in 0..<min(workerLimit, total) {
                enqueueNext()
            }

            while let outcome = try await group.next() {
                switch outcome {
                case .indexed: indexedCount += 1
                case .skipped: skippedCount += 1
                case .failed: failedCount += 1
                }
                doneCount += 1
                progress?(doneCount, total)

                if Task.isCancelled {
                    group.cancelAll()
                    throw CancellationError()
                }
                enqueueNext()
            }
        }

        try Task.checkCancellation()
        return Summary(
            total: total,
            indexed: indexedCount,
            skipped: skippedCount,
            failed: failedCount
        )
    }

    // MARK: - Per-File Pipeline

    private static func processFile(
        url: URL,
        model: SemanticModel,
        modelID: String,
        modelVersion: String,
        store: SemanticIndexStore,
        longEdge: Int
    ) async throws -> FileOutcome {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        guard let fingerprint = SourceFingerprint(standardized) else {
            return .failed
        }

        if (try? store.contains(fingerprint: fingerprint, modelID: modelID, modelVersion: modelVersion)) == true {
            return .skipped
        }

        do {
            try Task.checkCancellation()
            if GradeEngine.isVideo(standardized) {
                return try await indexVideo(
                    url: standardized,
                    fingerprint: fingerprint,
                    model: model,
                    modelID: modelID,
                    modelVersion: modelVersion,
                    store: store,
                    longEdge: longEdge
                )
            } else if GradeEngine.isStill(standardized) {
                return try await indexStill(
                    url: standardized,
                    fingerprint: fingerprint,
                    model: model,
                    modelID: modelID,
                    modelVersion: modelVersion,
                    store: store,
                    longEdge: longEdge
                )
            } else {
                return .failed
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Per-file decode or embedding failure: count and continue the batch.
            return .failed
        }
    }

    private static func indexStill(
        url: URL,
        fingerprint: SourceFingerprint,
        model: SemanticModel,
        modelID: String,
        modelVersion: String,
        store: SemanticIndexStore,
        longEdge: Int
    ) async throws -> FileOutcome {
        let poster = try await PreviewMedia.poster(from: url, longEdge: longEdge)
        try Task.checkCancellation()

        guard let cgImage = renderToSRGBCGImage(poster.image) else {
            return .failed
        }
        let vector = try await model.embed(image: cgImage)
        try Task.checkCancellation()

        // Only persist if the file did not change on disk mid-embed.
        guard SourceFingerprint(url) == fingerprint else {
            return .failed
        }
        try store.upsert(
            url: url,
            fingerprint: fingerprint,
            modelID: modelID,
            modelVersion: modelVersion,
            meanEmbedding: vector,
            frames: []
        )
        return .indexed
    }

    private static func indexVideo(
        url: URL,
        fingerprint: SourceFingerprint,
        model: SemanticModel,
        modelID: String,
        modelVersion: String,
        store: SemanticIndexStore,
        longEdge: Int
    ) async throws -> FileOutcome {
        // Hold any prepared Matroska lease alive for the duration of decoding.
        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isMatroska(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset()
        } else {
            prepared = nil
            asset = AVURLAsset(url: url.mediaFile, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
        }
        defer { _ = prepared }

        let durationSeconds: Double = try await withTaskCancellationHandler {
            let cmDuration = try await asset.load(.duration)
            guard cmDuration.isNumeric, cmDuration.seconds.isFinite, cmDuration.seconds > 0 else {
                return 0
            }
            return cmDuration.seconds
        } onCancel: {
            asset.cancelLoading()
        }
        try Task.checkCancellation()

        let times = sampleTimes(duration: durationSeconds)
        let generator = makeImageGenerator(for: asset, longEdge: longEdge)
        defer { generator.cancelAllCGImageGeneration() }

        var frameEmbeddings: [SemanticIndexStore.FrameEmbedding] = []
        frameEmbeddings.reserveCapacity(times.count)

        for seconds in times {
            try Task.checkCancellation()
            guard let frameImage = await copyFrame(from: generator, at: seconds) else {
                continue
            }
            try Task.checkCancellation()
            let vector = try await model.embed(image: frameImage)
            frameEmbeddings.append(
                SemanticIndexStore.FrameEmbedding(timeSeconds: seconds, vector: vector)
            )
        }

        guard !frameEmbeddings.isEmpty else {
            return .failed
        }

        let mean = meanEmbedding(of: frameEmbeddings.map(\.vector))
        guard !mean.isEmpty else {
            return .failed
        }

        guard SourceFingerprint(url) == fingerprint else {
            return .failed
        }
        try store.upsert(
            url: url,
            fingerprint: fingerprint,
            modelID: modelID,
            modelVersion: modelVersion,
            meanEmbedding: mean,
            frames: frameEmbeddings
        )
        return .indexed
    }

    // MARK: - Helpers

    private static func makeImageGenerator(for asset: AVAsset, longEdge: Int) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longEdge, height: longEdge)
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return generator
    }

    private static func copyFrame(from generator: AVAssetImageGenerator, at seconds: Double) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        return await withTaskCancellationHandler {
            try? await generator.image(at: time).image
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    private static func renderToSRGBCGImage(_ ciImage: CIImage) -> CGImage? {
        let extent = ciImage.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let aligned = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let targetBounds = CGRect(origin: .zero, size: extent.size)
        return SharedCIContexts.sRGBNoCache.createCGImage(
            aligned,
            from: targetBounds,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
    }
}
