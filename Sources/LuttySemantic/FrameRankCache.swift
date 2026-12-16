import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime
import Vision

/// Persistent bucketed cache for movie-wide sparse frame analysis backed by `AnalysisCache`.
///
/// Each 60-second time bucket stores up to `maxSamplesPerBucket` `FrameRankSample` entries under a
/// deterministic `AnalysisCacheKey` scoped to `SourceFingerprint`, `InputProfile`, analysis resolution,
/// and Vision model versions. Repeated whole-film or sub-range queries across different pick modes
/// reuse cached samples in one bulk SQLite read without re-decoding video frames.
package struct FrameRankCache: Sendable {
    package static let featureID = "frames.rank.samples"
    package static let modelID = "apple-vision-frame-rank"
    package static let schemaVersion = FrameRankSample.currentSchemaVersion
    package static let bucketDurationSeconds: Double = 60.0
    package static let maxSamplesPerBucket = 256
    // Every probe is already snapped to a sample. Nominal frame rate cannot
    // tell us whether two nearby presentation times are the same VFR sample.
    package static let timestampTolerance: Double = 1e-9

    private static let modelVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let aes = CullScoring.isAestheticsAvailable ? 1 : 0
        return "macOS-\(os.majorVersion).\(os.minorVersion)-cull\(CullAnalysis.currentVersion)-fp2-fr3-fcq3-fl3-sal1-aes\(aes)"
    }()

    private struct BucketParameters: Encodable {
        let bucketIndex: Int
        let bucketDuration: Double
        let longEdge: Int
        let inputProfile: String
        let featurePrintRevision: Int
        let faceRectanglesRevision: Int
        let faceQualityRevision: Int
        let faceLandmarksRevision: Int
        let cullVersion: Int
        let schemaVersion: Int
    }

    private struct BucketPayload: Codable {
        let schemaVersion: Int
        let samples: [FrameRankSample]
    }

    package struct LoadedBuckets: Sendable {
        package let generation: String?
        package var buckets: [Int: [FrameRankSample]]

        package init(generation: String?, buckets: [Int: [FrameRankSample]]) {
            self.generation = generation
            self.buckets = buckets
        }
    }

    private let cache: AnalysisCache?

    package init(cache: AnalysisCache? = AnalysisCache.shared) {
        self.cache = cache
    }

    package var isEnabled: Bool {
        cache != nil
    }

    package static func bucketIndex(for timeSeconds: Double) -> Int {
        guard timeSeconds.isFinite, timeSeconds > 0 else { return 0 }
        return Int(floor(timeSeconds / bucketDurationSeconds))
    }

    package static func bucketRange(start: Double, end: Double) -> [Int] {
        let lo = bucketIndex(for: max(0, start))
        let hi = bucketIndex(for: max(start, end))
        guard lo <= hi else { return [lo] }
        return Array(lo...hi)
    }

    package static func cacheKey(
        for fingerprint: SourceFingerprint,
        bucketIndex: Int,
        inputProfile: InputProfile,
        longEdge: Int
    ) -> AnalysisCacheKey? {
        let params = BucketParameters(
            bucketIndex: max(0, bucketIndex),
            bucketDuration: bucketDurationSeconds,
            longEdge: max(1, longEdge),
            inputProfile: inputProfile.rawValue,
            featurePrintRevision: VNGenerateImageFeaturePrintRequestRevision2,
            faceRectanglesRevision: VNDetectFaceRectanglesRequestRevision3,
            faceQualityRevision: VNDetectFaceCaptureQualityRequestRevision3,
            faceLandmarksRevision: VNDetectFaceLandmarksRequestRevision3,
            cullVersion: CullAnalysis.currentVersion,
            schemaVersion: schemaVersion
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

    /// Reads all buckets overlapping `bucketIndices` in a single `AnalysisCache.get` transaction.
    package func loadBuckets(
        fingerprint: SourceFingerprint,
        inputProfile: InputProfile,
        longEdge: Int,
        bucketIndices: [Int]
    ) throws -> LoadedBuckets {
        try Task.checkCancellation()
        guard let cache, !bucketIndices.isEmpty else {
            return LoadedBuckets(generation: nil, buckets: [:])
        }

        var keysByBucket: [Int: AnalysisCacheKey] = [:]
        keysByBucket.reserveCapacity(bucketIndices.count)
        for index in Set(bucketIndices) {
            if let key = Self.cacheKey(
                for: fingerprint,
                bucketIndex: index,
                inputProfile: inputProfile,
                longEdge: longEdge
            ) {
                keysByBucket[index] = key
            }
        }
        guard !keysByBucket.isEmpty else {
            return LoadedBuckets(generation: nil, buckets: [:])
        }

        guard let snapshot = try? cache.get(Array(keysByBucket.values)) else {
            return LoadedBuckets(generation: try? cache.generation(), buckets: [:])
        }

        let decoder = JSONDecoder()
        var loaded: [Int: [FrameRankSample]] = [:]
        loaded.reserveCapacity(snapshot.hits.count)

        for (bucketIndex, key) in keysByBucket {
            try Task.checkCancellation()
            guard let data = snapshot.hits[key],
                  let decoded = try? decoder.decode(BucketPayload.self, from: data),
                  decoded.schemaVersion == Self.schemaVersion else {
                continue
            }
            let valid = decoded.samples
                .filter { $0.time.isFinite && $0.time >= 0 && $0.cull.version == CullAnalysis.currentVersion && !$0.cull.analysisFailed }
                .sorted { $0.time < $1.time }
            if !valid.isEmpty {
                loaded[bucketIndex] = valid
            }
        }
        return LoadedBuckets(generation: snapshot.generation, buckets: loaded)
    }

    /// Persists updated time buckets atomically after re-verifying the source file fingerprint.
    package func saveBuckets(
        _ dirtyBuckets: [Int: [FrameRankSample]],
        source: URL,
        fingerprint: SourceFingerprint,
        inputProfile: InputProfile,
        longEdge: Int,
        generation: String?
    ) {
        guard !Task.isCancelled,
              let cache,
              !dirtyBuckets.isEmpty,
              SourceFingerprint(source) == fingerprint else {
            return
        }

        let resolvedGeneration: String
        if let generation {
            resolvedGeneration = generation
        } else if let current = try? cache.generation() {
            resolvedGeneration = current
        } else {
            return
        }

        let encoder = JSONEncoder()
        var entries: [(key: AnalysisCacheKey, payload: Data)] = []
        entries.reserveCapacity(dirtyBuckets.count)

        for (bucketIndex, rawSamples) in dirtyBuckets {
            guard !Task.isCancelled else { return }
            let merged = Self.normalizedBucketSamples(rawSamples)
            guard !merged.isEmpty,
                  let key = Self.cacheKey(
                      for: fingerprint,
                      bucketIndex: bucketIndex,
                      inputProfile: inputProfile,
                      longEdge: longEdge
                  ),
                  let data = try? encoder.encode(BucketPayload(schemaVersion: Self.schemaVersion, samples: merged)),
                  Int64(data.count) <= AnalysisCache.maximumPayloadBytes else {
                continue
            }
            entries.append((key, data))
        }

        guard !entries.isEmpty, !Task.isCancelled, SourceFingerprint(source) == fingerprint else {
            return
        }
        try? cache.put(entries, generation: resolvedGeneration)
    }

    /// Binary-searches sorted `samples` for an existing cached sample within `tolerance` seconds of `time`.
    package static func findCachedSample(
        near time: Double,
        in samples: [FrameRankSample],
        tolerance: Double
    ) -> FrameRankSample? {
        guard !samples.isEmpty, time.isFinite, tolerance >= 0 else { return nil }
        var lo = 0
        var hi = samples.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if samples[mid].time < time {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var best: FrameRankSample?
        var bestDelta = Double.infinity
        for idx in [lo - 1, lo] where samples.indices.contains(idx) {
            let delta = abs(samples[idx].time - time)
            if delta <= tolerance, delta < bestDelta {
                bestDelta = delta
                best = samples[idx]
            }
        }
        return best
    }

    /// Inserts `sample` into a sorted bucket array, replacing any near-duplicate entry within `timestampTolerance`.
    package static func insert(_ sample: FrameRankSample, into bucket: inout [FrameRankSample]) {
        if let existingIdx = bucket.firstIndex(where: { abs($0.time - sample.time) <= timestampTolerance }) {
            bucket[existingIdx] = sample
        } else {
            bucket.append(sample)
        }
    }

    /// Deduplicates, sorts by time, and bounds a bucket to `maxSamplesPerBucket` entries.
    package static func normalizedBucketSamples(_ samples: [FrameRankSample]) -> [FrameRankSample] {
        let sorted = samples
            .filter { $0.time.isFinite && $0.time >= 0 && !$0.cull.analysisFailed }
            .sorted { $0.time < $1.time }
        guard !sorted.isEmpty else { return [] }

        var deduped: [FrameRankSample] = []
        deduped.reserveCapacity(sorted.count)
        for sample in sorted {
            if let last = deduped.last, abs(sample.time - last.time) <= timestampTolerance {
                deduped[deduped.count - 1] = sample
            } else {
                deduped.append(sample)
            }
        }

        guard deduped.count > maxSamplesPerBucket else { return deduped }
        var thinned: [FrameRankSample] = []
        thinned.reserveCapacity(maxSamplesPerBucket)
        let lastIndex = deduped.count - 1
        for slot in 0..<maxSamplesPerBucket {
            let idx = (slot * lastIndex) / (maxSamplesPerBucket - 1)
            thinned.append(deduped[idx])
        }
        return thinned
    }
}
