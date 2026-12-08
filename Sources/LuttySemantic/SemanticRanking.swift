import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// Pure, deterministic vector math, similarity ranking, and hybrid filename-first merging (Plan 50).
public enum SemanticRanking {
    /// Default minimum cosine similarity threshold for semantic matches.
    public static let defaultThreshold: Float = 0.22

    /// A candidate embedding vector associated with a media URL (and optional video timestamp).
    public struct Candidate: Hashable, Sendable {
        public let url: URL
        public let vector: [Float]
        public let bestTime: Double?

        public init(url: URL, vector: [Float], bestTime: Double? = nil) {
            self.url = url
            self.vector = vector
            self.bestTime = bestTime
        }
    }

    /// Returns the L2-normalized unit vector for `vector`.
    ///
    /// Returns an empty array for empty input, or a zero vector of the same length when the input
    /// has zero norm or contains non-finite elements. Accumulation uses `Double` to avoid `Float`
    /// overflow/underflow on extreme magnitudes.
    public static func l2Normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var normSq: Double = 0
        for value in vector {
            guard value.isFinite else {
                return [Float](repeating: 0, count: vector.count)
            }
            let d = Double(value)
            normSq += d * d
        }
        guard normSq > 0, normSq.isFinite else {
            return [Float](repeating: 0, count: vector.count)
        }
        let invNorm = 1.0 / sqrt(normSq)
        return vector.map { Float(Double($0) * invNorm) }
    }

    /// Computes cosine similarity in `[-1, 1]` between two equal-length `[Float]` vectors.
    ///
    /// Returns `0` if either vector is empty, lengths differ, either vector has zero norm,
    /// or any element is non-finite.
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard let score = validCosineSimilarity(lhs, rhs) else { return 0 }
        return score
    }

    /// Ranks `candidates` against `query` by descending cosine similarity, filtering by `threshold`
    /// and breaking ties deterministically by ascending `url.path`.
    ///
    /// Multiple candidates sharing the same standardized URL (for example, sampled video frames)
    /// are collapsed to their highest-scoring entry. Invalid vectors (empty, mismatched dimension,
    /// zero norm, or non-finite) are skipped.
    public static func rank(
        query: [Float],
        candidates: [Candidate],
        threshold: Float = defaultThreshold,
        limit: Int? = nil
    ) -> [SemanticMatch] {
        if let limit, limit <= 0 { return [] }
        guard threshold.isFinite, !query.isEmpty, !candidates.isEmpty else { return [] }

        let normalizedQuery = l2Normalize(query)
        guard hasPositiveFiniteNorm(normalizedQuery) else { return [] }

        let expectedDim = normalizedQuery.count
        var bestByURL: [URL: SemanticMatch] = [:]
        bestByURL.reserveCapacity(candidates.count)

        for candidate in candidates {
            guard candidate.vector.count == expectedDim,
                  let score = validCosineSimilarity(normalizedQuery, candidate.vector),
                  score >= threshold else {
                continue
            }
            let key = candidate.url.standardizedFileURL
            let match = SemanticMatch(
                url: candidate.url,
                score: score,
                bestTime: candidate.bestTime,
                source: .semantic
            )
            if let existing = bestByURL[key] {
                if shouldReplace(existing: existing, with: match) {
                    bestByURL[key] = match
                }
            } else {
                bestByURL[key] = match
            }
        }

        var sorted = Array(bestByURL.values)
        sorted.sort(by: compareByScoreThenPath)
        if let limit, sorted.count > limit {
            return Array(sorted.prefix(limit))
        }
        return sorted
    }

    /// Merges filename matches and semantic matches using Lutty's filename-first hybrid rule:
    ///
    /// 1. Filename matches appear first in their exact stable input order (deduplicated by standardized URL).
    /// 2. Items present in both `filenameMatches` and `semanticMatches` appear once in the filename group
    ///    with `source == .both`, retaining their best semantic `score` and `bestTime`.
    /// 3. Remaining semantic-only matches follow, sorted by descending `score` with ties broken by
    ///    ascending `url.path`.
    public static func mergeHybrid(
        filenameMatches: [URL],
        semanticMatches: [SemanticMatch],
        limit: Int? = nil
    ) -> [SemanticMatch] {
        if let limit, limit <= 0 { return [] }

        var bestSemanticByURL: [URL: SemanticMatch] = [:]
        bestSemanticByURL.reserveCapacity(semanticMatches.count)
        for match in semanticMatches where match.score.isFinite {
            let key = match.url.standardizedFileURL
            if let existing = bestSemanticByURL[key] {
                if shouldReplace(existing: existing, with: match) {
                    bestSemanticByURL[key] = match
                }
            } else {
                bestSemanticByURL[key] = match
            }
        }

        var merged: [SemanticMatch] = []
        merged.reserveCapacity(filenameMatches.count + bestSemanticByURL.count)
        var seenURLs: Set<URL> = []
        seenURLs.reserveCapacity(filenameMatches.count)

        for url in filenameMatches {
            let key = url.standardizedFileURL
            guard seenURLs.insert(key).inserted else { continue }
            if let semantic = bestSemanticByURL[key] {
                merged.append(SemanticMatch(
                    url: url,
                    score: semantic.score,
                    bestTime: semantic.bestTime,
                    source: .both
                ))
            } else {
                merged.append(SemanticMatch(
                    url: url,
                    score: 1.0,
                    bestTime: nil,
                    source: .filename
                ))
            }
        }

        var semanticOnly: [SemanticMatch] = []
        semanticOnly.reserveCapacity(bestSemanticByURL.count)
        for (key, match) in bestSemanticByURL where !seenURLs.contains(key) {
            let source: SemanticMatch.Source = match.source == .similarity ? .similarity : .semantic
            semanticOnly.append(SemanticMatch(
                url: match.url,
                score: match.score,
                bestTime: match.bestTime,
                source: source
            ))
        }
        semanticOnly.sort(by: compareByScoreThenPath)
        merged.append(contentsOf: semanticOnly)

        if let limit, merged.count > limit {
            return Array(merged.prefix(limit))
        }
        return merged
    }

    // MARK: - Internal Helpers

    private static func validCosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float? {
        let count = lhs.count
        guard count > 0, count == rhs.count else { return nil }
        var dot: Double = 0
        var normA: Double = 0
        var normB: Double = 0
        for i in 0..<count {
            let a = lhs[i]
            let b = rhs[i]
            guard a.isFinite, b.isFinite else { return nil }
            let da = Double(a)
            let db = Double(b)
            dot += da * db
            normA += da * da
            normB += db * db
        }
        guard normA > 0, normB > 0, normA.isFinite, normB.isFinite, dot.isFinite else {
            return nil
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 0, denom.isFinite else { return nil }
        let clamped = max(-1.0, min(1.0, dot / denom))
        return Float(clamped)
    }

    private static func hasPositiveFiniteNorm(_ vector: [Float]) -> Bool {
        var normSq: Double = 0
        for value in vector {
            guard value.isFinite else { return false }
            let d = Double(value)
            normSq += d * d
        }
        return normSq > 0 && normSq.isFinite
    }

    private static func shouldReplace(existing: SemanticMatch, with candidate: SemanticMatch) -> Bool {
        if candidate.score != existing.score {
            return candidate.score > existing.score
        }
        switch (existing.bestTime, candidate.bestTime) {
        case (let lhs?, let rhs?):
            return rhs < lhs
        case (nil, _?):
            return true
        default:
            return false
        }
    }

    private static func compareByScoreThenPath(_ lhs: SemanticMatch, _ rhs: SemanticMatch) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        return lhs.url.path < rhs.url.path
    }
}
