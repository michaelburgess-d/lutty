import CoreGraphics
import CoreImage
import Foundation
import Vision
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// Zero-download on-device visual similarity engine powered by Apple Vision
/// `VNGenerateImageFeaturePrintRequest` (Revision 2) and backed by `AnalysisCache` (Plan 50 Stage 1).
///
/// Reuses `CullGrouper`'s `"LFP1"` feature-print codec and Euclidean distance helpers so feature prints
/// stay compact and consistent across Lutty's ML subsystems.
public final class VisionSimilarity: Sendable {
    public static let backend: SemanticBackend = .visionFeaturePrint
    public static let featureID = "media.feature-print"
    public static let modelID = "apple-vision"
    public static let modelVersion = "rev2"
    public static let schemaVersion = 1
    public static let defaultLongEdge = 320
    public static let featurePrintRevision = VNGenerateImageFeaturePrintRequestRevision2

    public static let shared = VisionSimilarity()

    private struct CacheParameters: Encodable {
        let format: String
        let longEdge: Int
        let revision: Int
    }

    private struct FlightKey: Hashable, Sendable {
        let url: URL
        let fingerprint: SourceFingerprint?
        let forceRefresh: Bool
    }

    private let cache: AnalysisCache?
    private let longEdge: Int
    private let maxConcurrency: Int
    private let flights = SingleFlightGroup<FlightKey, Data>()

    public init(longEdge: Int = defaultLongEdge, maxConcurrency: Int = 2) {
        self.cache = AnalysisCache.shared
        self.longEdge = max(1, longEdge)
        self.maxConcurrency = max(1, min(maxConcurrency, 2))
    }

    package init(
        cache: AnalysisCache?,
        longEdge: Int = defaultLongEdge,
        maxConcurrency: Int = 2
    ) {
        self.cache = cache
        self.longEdge = max(1, longEdge)
        self.maxConcurrency = max(1, min(maxConcurrency, 2))
    }

    /// Maps a non-negative Vision feature-print L2 distance to a monotonic similarity score in `(0, 1]`.
    ///
    /// Formula: `1 / (1 + max(0, distance))`.
    /// - `distance == 0` (identical prints) maps to `1.0`.
    /// - Larger distances decay smoothly toward `0.0`, preserving strict rank order (higher = more similar).
    /// - Non-finite distances map to `0.0`.
    public static func similarityScore(forDistance distance: Float) -> Float {
        guard distance.isFinite else { return 0 }
        let clamped = max(0, distance)
        return 1.0 / (1.0 + clamped)
    }

    /// Builds the `AnalysisCacheKey` for a cached Vision feature print of `fingerprint`.
    package static func cacheKey(
        for fingerprint: SourceFingerprint,
        longEdge: Int = defaultLongEdge
    ) -> AnalysisCacheKey? {
        let params = CacheParameters(
            format: "LFP1",
            longEdge: max(1, longEdge),
            revision: featurePrintRevision
        )
        return try? AnalysisCacheKey(
            source: fingerprint,
            featureID: featureID,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: schemaVersion
        )
    }

    /// Computes an encoded Vision feature-print payload (`"LFP1"` or fallback archive via `CullGrouper`)
    /// directly from a `CGImage` using `VNGenerateImageFeaturePrintRequestRevision2`.
    public static func computeFeaturePrint(for cgImage: CGImage) throws -> Data {
        try Task.checkCancellation()
        guard cgImage.width > 0, cgImage.height > 0 else {
            throw LuttyError.message("Image has empty dimensions.")
        }
        return try autoreleasepool {
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            let request = VNGenerateImageFeaturePrintRequest()
            request.revision = featurePrintRevision
            try handler.perform([request])
            guard let observation = request.results?.first as? VNFeaturePrintObservation,
                  let encoded = CullGrouper.encodeFeaturePrint(observation: observation) else {
                throw LuttyError.message("Vision feature print produced no observation.")
            }
            return encoded
        }
    }

    /// Returns the encoded Vision feature-print payload for a media URL.
    ///
    /// Reads from and writes to `AnalysisCache` when available (degrading transparently when
    /// `AnalysisCache.shared` is `nil`), and coalesces concurrent computations for the same file
    /// via `SingleFlightGroup`. Pass `forceRefresh: true` to skip cache reads and recompute
    /// (still writing the refreshed print back to the cache).
    public func featurePrint(for url: URL, forceRefresh: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        let fingerprint = SourceFingerprint(standardized)
        let key = fingerprint.flatMap { Self.cacheKey(for: $0, longEdge: longEdge) }

        if !forceRefresh,
           let cache, let key,
           let snapshot = try? cache.get([key]),
           let cached = snapshot.hits[key],
           !cached.isEmpty {
            return cached
        }

        let flightKey = FlightKey(url: standardized, fingerprint: fingerprint, forceRefresh: forceRefresh)
        let cache = self.cache
        let longEdge = self.longEdge

        return try await flights.run(key: flightKey, priority: Task.currentPriority) {
            try Task.checkCancellation()

            let generation: String?
            if let cache, let key {
                if !forceRefresh, let snapshot = try? cache.get([key]) {
                    generation = snapshot.generation
                    if let cached = snapshot.hits[key], !cached.isEmpty {
                        return cached
                    }
                } else {
                    generation = try? cache.generation()
                }
            } else {
                generation = nil
            }

            try Task.checkCancellation()
            let poster = try await PreviewMedia.poster(from: standardized, longEdge: longEdge)
            try Task.checkCancellation()

            let encoded: Data = try autoreleasepool {
                guard let cgImage = Self.renderToSRGBCGImage(poster.image) else {
                    throw LuttyError.message("Could not render preview image for \(standardized.lastPathComponent).")
                }
                return try Self.computeFeaturePrint(for: cgImage)
            }

            try Task.checkCancellation()
            if let cache, let key, SourceFingerprint(standardized) == fingerprint {
                try? cache.put(encoded, for: key, generation: generation)
            }
            return encoded
        }
    }

    /// Ranks `candidates` by visual similarity to `anchor` using Apple Vision feature prints.
    ///
    /// - Excludes `anchor` itself (matching by resolved canonical file URL).
    /// - Scores each candidate via `CullGrouper.visionFeatureDistance(_:_:)` mapped through
    ///   `similarityScore(forDistance:)` (higher = more similar), sorting by descending score with
    ///   deterministic tie-breaking on ascending `url.path`.
    /// - Skips unreadable or undecodable files rather than throwing.
    /// - Honours cooperative task cancellation and bounds parallel decoding to `maxConcurrency` (≤ 2).
    public func findSimilar(
        to anchor: URL,
        among candidates: [URL],
        limit: Int? = nil
    ) async -> [SemanticMatch] {
        guard !Task.isCancelled else { return [] }
        if let limit, limit <= 0 { return [] }
        guard !candidates.isEmpty else { return [] }

        let anchorCanonical = Self.canonicalURL(anchor)
        var filteredCandidates: [URL] = []
        filteredCandidates.reserveCapacity(candidates.count)
        var seenCanonical: Set<URL> = [anchorCanonical]
        seenCanonical.reserveCapacity(candidates.count + 1)

        for candidate in candidates {
            if Task.isCancelled { return [] }
            let canonical = Self.canonicalURL(candidate)
            if seenCanonical.insert(canonical).inserted {
                filteredCandidates.append(candidate)
            }
        }
        guard !filteredCandidates.isEmpty else { return [] }

        guard let anchorData = try? await featurePrint(for: anchor) else {
            return []
        }
        guard !Task.isCancelled else { return [] }

        // Resolve cached candidate prints in one bulk read before scheduling bounded decode workers.
        var candidatePrints: [URL: Data] = [:]
        candidatePrints.reserveCapacity(filteredCandidates.count)
        var misses: [URL] = []
        misses.reserveCapacity(filteredCandidates.count)

        if let cache {
            var keysByURL: [URL: AnalysisCacheKey] = [:]
            keysByURL.reserveCapacity(filteredCandidates.count)
            for candidate in filteredCandidates {
                if Task.isCancelled { return [] }
                let standardized = candidate.standardizedFileURL
                if let fp = SourceFingerprint(standardized),
                   let key = Self.cacheKey(for: fp, longEdge: longEdge) {
                    keysByURL[candidate] = key
                }
            }
            let snapshot = keysByURL.isEmpty ? nil : (try? cache.get(Array(keysByURL.values)))
            for candidate in filteredCandidates {
                if Task.isCancelled { return [] }
                if let key = keysByURL[candidate],
                   let cached = snapshot?.hits[key],
                   !cached.isEmpty {
                    candidatePrints[candidate] = cached
                } else {
                    misses.append(candidate)
                }
            }
        } else {
            misses = filteredCandidates
        }

        if !misses.isEmpty {
            let workerLimit = maxConcurrency
            let computed: [(URL, Data)] = await withTaskGroup(of: (URL, Data?).self) { group in
                var nextIndex = 0
                var collected: [(URL, Data)] = []
                collected.reserveCapacity(misses.count)

                while nextIndex < min(workerLimit, misses.count) && !Task.isCancelled {
                    let candidate = misses[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (candidate, nil) }
                        let data = try? await self.featurePrint(for: candidate)
                        return (candidate, data)
                    }
                }

                while let (candidate, data) = await group.next() {
                    if Task.isCancelled {
                        group.cancelAll()
                        return []
                    }
                    if let data, !data.isEmpty {
                        collected.append((candidate, data))
                    }
                    if nextIndex < misses.count && !Task.isCancelled {
                        let nextCandidate = misses[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            guard !Task.isCancelled else { return (nextCandidate, nil) }
                            let nextData = try? await self.featurePrint(for: nextCandidate)
                            return (nextCandidate, nextData)
                        }
                    }
                }
                return collected
            }

            guard !Task.isCancelled else { return [] }
            for (candidate, data) in computed {
                candidatePrints[candidate] = data
            }
        }

        guard !Task.isCancelled else { return [] }

        var matches: [SemanticMatch] = []
        matches.reserveCapacity(candidatePrints.count)
        for candidate in filteredCandidates {
            guard !Task.isCancelled else { return [] }
            guard let printData = candidatePrints[candidate],
                  let distance = CullGrouper.visionFeatureDistance(anchorData, printData) else {
                continue
            }
            matches.append(SemanticMatch(
                url: candidate,
                score: Self.similarityScore(forDistance: distance),
                bestTime: nil,
                source: .similarity
            ))
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.url.path < rhs.url.path
        }

        if let limit, matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    // MARK: - Helpers

    private static func canonicalURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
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
