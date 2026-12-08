import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

// MARK: - StyleSuggestionEngine (Plan 50 Stage 4 Core, Inert)
//
// Pure, deterministic ranking engine for on-device "Suggested for this shot" style recommendations.
// Operates exclusively over caller-supplied embeddings, scene prototype sets, and usage history:
// performs no disk I/O, no SQLite access, no network calls, and no model loading.
//
// ### `StyleScenePrototypes.json` Schema (Contract for Post-Gate Generator Script)
//
// The offline prototype generator script (run once the semantic encoder passes owner approval)
// must emit UTF-8 JSON matching this exact structure:
//
// ```json
// {
//   "schemaVersion": 1,
//   "embeddingSpaceID": "openclip-vit-b32@1.0",
//   "prototypes": [
//     {
//       "id": "golden_hour_sunset",
//       "title": "Golden-hour light",
//       "vector": [0.0123, -0.0456, ...]
//     }
//   ],
//   "affinities": {
//     "golden_hour_sunset": {
//       "amber": 1.0,
//       "warm": 0.85,
//       "rose-gold": 0.65
//     }
//   }
// }
// ```
//
// Schema invariants enforced by `ScenePrototypeSet.init(jsonData:)` and `Decodable`:
// - `schemaVersion` (optional on decode, defaults to `1`; must equal `1` if present).
// - `embeddingSpaceID`: non-empty string identifying model, preprocessing, and normalization space.
// - `prototypes`: non-empty array of `{ id, title, vector }` objects with distinct non-empty `id`s,
//   non-empty `title`s, consistent positive vector dimensionality, finite elements, and non-zero L2
//   norm. Vectors are L2-normalized on load.
// - `affinities`: dictionary mapping `prototypeID` → `[styleToken: Float]` where every weight is
//   finite. Missing prototype or style entries default to `0`.

/// One historical application of a style to a shot embedded in a tagged embedding space.
///
/// `styleToken` is opaque to the ranking engine: it may be a `StockLook.rawValue` (e.g. `"amber"`)
/// or an imported-style identifier string.
public struct StyleUsageRecord: Hashable, Codable, Sendable {
    public let embeddingSpaceID: String
    public let embedding: [Float]
    public let styleToken: String
    public let timestamp: TimeInterval

    public init(
        embeddingSpaceID: String,
        embedding: [Float],
        styleToken: String,
        timestamp: TimeInterval
    ) {
        self.embeddingSpaceID = embeddingSpaceID
        self.embedding = embedding
        self.styleToken = styleToken
        self.timestamp = timestamp
    }
}

/// A validated set of L2-normalized scene prototype vectors and prototype-to-style affinities
/// tied to a specific embedding space (`embeddingSpaceID`).
public struct ScenePrototypeSet: Hashable, Codable, Sendable {
    /// Current JSON schema version supported by `ScenePrototypeSet`.
    public static let currentSchemaVersion: Int = 1

    /// A single named scene prototype vector (stored L2-normalized).
    public struct Prototype: Hashable, Codable, Sendable {
        public let id: String
        public let title: String
        public let vector: [Float]

        public init(id: String, title: String, vector: [Float]) {
            self.id = id
            self.title = title
            self.vector = vector
        }
    }

    public let schemaVersion: Int
    public let embeddingSpaceID: String
    public let prototypes: [Prototype]
    /// Mapping `[prototypeID: [styleToken: affinityWeight]]`.
    public let affinities: [String: [String: Float]]

    /// Vector dimensionality shared by every prototype in this set.
    public var dimension: Int { prototypes.first?.vector.count ?? 0 }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case embeddingSpaceID
        case prototypes
        case affinities
    }

    /// Validates `prototypes` and `affinities`, L2-normalizes every prototype vector, and constructs
    /// an immutable `ScenePrototypeSet`.
    public init(
        embeddingSpaceID: String,
        prototypes: [Prototype],
        affinities: [String: [String: Float]],
        schemaVersion: Int = ScenePrototypeSet.currentSchemaVersion
    ) throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw LuttyError.message(
                "Unsupported scene prototype schema version \(schemaVersion); expected \(Self.currentSchemaVersion)."
            )
        }
        guard !embeddingSpaceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LuttyError.message("Scene prototype set requires a non-empty embeddingSpaceID.")
        }
        guard !prototypes.isEmpty else {
            throw LuttyError.message("Scene prototype set must contain at least one prototype.")
        }

        let expectedDimension = prototypes[0].vector.count
        guard expectedDimension > 0 else {
            throw LuttyError.message("Scene prototype vectors must be non-empty.")
        }

        var seenIDs: Set<String> = []
        seenIDs.reserveCapacity(prototypes.count)
        var normalizedPrototypes: [Prototype] = []
        normalizedPrototypes.reserveCapacity(prototypes.count)

        for prototype in prototypes {
            guard !prototype.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LuttyError.message("Scene prototype id must be non-empty.")
            }
            guard seenIDs.insert(prototype.id).inserted else {
                throw LuttyError.message("Duplicate scene prototype id '\(prototype.id)'.")
            }
            guard !prototype.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LuttyError.message("Scene prototype '\(prototype.id)' title must be non-empty.")
            }
            guard prototype.vector.count == expectedDimension else {
                throw LuttyError.message(
                    "Scene prototype '\(prototype.id)' has dimension \(prototype.vector.count); expected \(expectedDimension)."
                )
            }
            guard prototype.vector.allSatisfy(\.isFinite) else {
                throw LuttyError.message("Scene prototype '\(prototype.id)' vector contains non-finite values.")
            }
            let normalized = SemanticRanking.l2Normalize(prototype.vector)
            guard normalized.contains(where: { $0 != 0 }) else {
                throw LuttyError.message("Scene prototype '\(prototype.id)' vector must have positive finite norm.")
            }
            normalizedPrototypes.append(Prototype(id: prototype.id, title: prototype.title, vector: normalized))
        }

        for (prototypeID, styleWeights) in affinities {
            for (styleToken, weight) in styleWeights {
                guard weight.isFinite else {
                    throw LuttyError.message(
                        "Scene prototype affinity for '\(prototypeID)' -> '\(styleToken)' must be finite."
                    )
                }
            }
        }

        self.schemaVersion = schemaVersion
        self.embeddingSpaceID = embeddingSpaceID
        self.prototypes = normalizedPrototypes
        self.affinities = affinities
    }

    /// Decodes and validates a `ScenePrototypeSet` from UTF-8 JSON bytes, normalizing all prototype
    /// vectors on load.
    public init(jsonData: Data) throws {
        do {
            self = try JSONDecoder().decode(ScenePrototypeSet.self, from: jsonData)
        } catch let error as LuttyError {
            throw error
        } catch {
            throw LuttyError.message("Failed to decode scene prototype set: \(error.localizedDescription)")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? Self.currentSchemaVersion
        let spaceID = try container.decode(String.self, forKey: .embeddingSpaceID)
        let rawPrototypes = try container.decode([Prototype].self, forKey: .prototypes)
        let rawAffinities = try container.decode([String: [String: Float]].self, forKey: .affinities)
        try self.init(
            embeddingSpaceID: spaceID,
            prototypes: rawPrototypes,
            affinities: rawAffinities,
            schemaVersion: version
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(embeddingSpaceID, forKey: .embeddingSpaceID)
        try container.encode(prototypes, forKey: .prototypes)
        try container.encode(affinities, forKey: .affinities)
    }
}

/// One ranked style recommendation returned by `StyleSuggestionEngine`.
public struct StyleSuggestion: Hashable, Codable, Sendable {
    public let styleToken: String
    public let title: String
    public let score: Float
    public let reason: String

    public init(styleToken: String, title: String, score: Float, reason: String) {
        self.styleToken = styleToken
        self.title = title
        self.score = score
        self.reason = reason
    }
}

/// Pure, deterministic style suggestion ranker combining zero-shot scene prototype affinities with
/// personalized k-NN style usage history (Plan 50 Stage 4).
public struct StyleSuggestionEngine: Sendable {
    /// Default maximum number of suggestions returned.
    public static let defaultLimit: Int = 5

    /// Number of highest-similarity scene prototypes included in the scene softmax.
    public static let topPrototypeCount: Int = 3

    /// Maximum number of compatible history neighbours included in k-NN personalization.
    public static let maxHistoryNeighbours: Int = 12

    /// Minimum cosine similarity required for a history record to count as a similar shot.
    public static let historySimilarityThreshold: Float = 0.65

    /// Exponential recency decay half-life in days (`recencyDecay = 0.5 ^ (ageDays / 90)`).
    public static let recencyHalfLifeDays: Double = 90.0

    /// Maximum blend weight `α` allocated to personalized history (`0.75`).
    public static let maxHistoryBlendWeight: Double = 0.75

    /// Number of similar history neighbours at which `α` reaches `maxHistoryBlendWeight` (`6`).
    public static let fullBlendNeighbourCount: Double = 6.0

    private static let secondsPerDay: Double = 86_400.0

    public init() {}

    /// Returns all selectable built-in stock styles as `(token, title)` pairs.
    ///
    /// Excludes `StockLook.natural`, which is Lutty's explicit identity / no-look case
    /// (`StockLook.apply(to:strength:)` returns the input image untouched and `Workspace.stockStyles`
    /// excludes `.natural` from selectable styles).
    public static func availableStockStyles() -> [(token: String, title: String)] {
        StockLook.allCases
            .filter { $0 != .natural }
            .map { (token: $0.rawValue, title: $0.title) }
    }

    /// Ranks styles from `availableStyles` for a target shot `embedding` in `embeddingSpaceID`.
    ///
    /// ### Algorithm (Plan 50)
    /// 1. **Embedding-space compatibility:**
    ///    - `prototypes` is ignored unless `prototypes.embeddingSpaceID == embeddingSpaceID` and
    ///      `prototypes.dimension == embedding.count`.
    ///    - Each `StyleUsageRecord` is ignored unless `record.embeddingSpaceID == embeddingSpaceID`,
    ///      `record.embedding.count == embedding.count`, and `record.timestamp.isFinite`.
    /// 2. **Scene signal (`sceneScore`):**
    ///    - Computes cosine similarity against every prototype, sorts descending (ties by ascending
    ///      `prototype.id`), keeps the top 3, and applies numerically stable softmax over those 3
    ///      cosine scores.
    ///    - For each style `s`: `sceneScore(s) = Σ_i softmaxWeight_i * affinity_i[s]` (missing = `0`).
    ///    - Scene reason for style `s` is the title of the top-3 prototype with the largest
    ///      `softmaxWeight_i * affinity_i[s]` contribution (ties broken by prototype rank).
    /// 3. **History signal (`historyScore`):**
    ///    - Filters compatible history to `cosine >= 0.65`, sorts by descending cosine (ties by
    ///      descending `timestamp`, then ascending `styleToken`), and keeps the top 12 neighbours.
    ///    - For each neighbour `j`:
    ///      `ageDays_j = max(0, now - timestamp_j) / 86_400`
    ///      `recencyDecay_j = 0.5 ^ (ageDays_j / 90)`
    ///      `weight_j = Double(cosine_j) * recencyDecay_j`
    ///    - **Exact normalization:** Let `totalWeight = Σ_j weight_j` summed across **all** selected
    ///      top-12 neighbours (before filtering to `availableStyles`). Then
    ///      `historyScore(s) = (Σ_{j : style_j == s} weight_j) / totalWeight`, placing `historyScore`
    ///      in `[0, 1]` with `Σ_s historyScore(s) == 1`.
    /// 4. **Blend:**
    ///    - When both scene and history signals exist:
    ///      `α = min(0.75, Double(similarCount) / 6.0 * 0.75)`
    ///      `score(s) = (1 - α) * sceneScore(s) + α * historyScore(s)`
    ///    - Scene only (no compatible neighbours): `α = 0` (`score = sceneScore`).
    ///    - History only (no compatible prototypes): `α = 1` (`score = historyScore`).
    ///    - Neither signal present: returns `[]`.
    /// 5. **Reasons, filtering, and ordering:**
    ///    - Dominant source wins per style: if `historyCount(s) > 0` and
    ///      `α * historyScore(s) >= (1 - α) * sceneScore(s)`, reason is
    ///      `"Used on N similar shot"` (`N == 1`) or `"Used on N similar shots"` (`N > 1`);
    ///      otherwise reason is the top contributing prototype title.
    ///    - Output is restricted to `availableStyles` (deduplicated by `token`, keeping first title),
    ///      excludes any style with `score <= 0` (always, deterministically), sorts by descending
    ///      `score` with ties broken by ascending `styleToken`, and caps to `limit`.
    public func suggest(
        for embedding: [Float],
        embeddingSpaceID: String,
        prototypes: ScenePrototypeSet?,
        history: [StyleUsageRecord],
        availableStyles: [(token: String, title: String)],
        now: TimeInterval,
        limit: Int = StyleSuggestionEngine.defaultLimit
    ) -> [StyleSuggestion] {
        guard limit > 0,
              now.isFinite,
              !embedding.isEmpty,
              !availableStyles.isEmpty,
              !embeddingSpaceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let normalizedQuery = SemanticRanking.l2Normalize(embedding)
        guard normalizedQuery.contains(where: { $0 != 0 }) else {
            return []
        }
        let expectedDimension = normalizedQuery.count

        // Deduplicate available styles while preserving first-seen title per token.
        var uniqueAvailable: [(token: String, title: String)] = []
        uniqueAvailable.reserveCapacity(availableStyles.count)
        var seenTokens: Set<String> = []
        seenTokens.reserveCapacity(availableStyles.count)
        for entry in availableStyles {
            if seenTokens.insert(entry.token).inserted {
                uniqueAvailable.append(entry)
            }
        }

        // 1. Scene signal (compatible spaceID & dimension only).
        struct WeightedPrototype {
            let id: String
            let title: String
            let weight: Double
        }

        var topWeightedPrototypes: [WeightedPrototype] = []
        var compatiblePrototypes: ScenePrototypeSet?
        if let prototypes,
           prototypes.embeddingSpaceID == embeddingSpaceID,
           prototypes.dimension == expectedDimension,
           !prototypes.prototypes.isEmpty {
            compatiblePrototypes = prototypes
            var scored: [(prototype: ScenePrototypeSet.Prototype, similarity: Float)] = []
            scored.reserveCapacity(prototypes.prototypes.count)
            for prototype in prototypes.prototypes {
                let similarity = SemanticRanking.cosineSimilarity(normalizedQuery, prototype.vector)
                scored.append((prototype: prototype, similarity: similarity))
            }
            scored.sort { lhs, rhs in
                if lhs.similarity != rhs.similarity {
                    return lhs.similarity > rhs.similarity
                }
                return lhs.prototype.id < rhs.prototype.id
            }

            let topSlice = scored.prefix(Self.topPrototypeCount)
            if let first = topSlice.first {
                let maxSimilarity = Double(first.similarity)
                let expScores = topSlice.map { exp(Double($0.similarity) - maxSimilarity) }
                let expSum = expScores.reduce(0.0, +)
                if expSum > 0, expSum.isFinite {
                    topWeightedPrototypes.reserveCapacity(topSlice.count)
                    for (entry, expScore) in zip(topSlice, expScores) {
                        topWeightedPrototypes.append(
                            WeightedPrototype(
                                id: entry.prototype.id,
                                title: entry.prototype.title,
                                weight: expScore / expSum
                            )
                        )
                    }
                }
            }
        }

        // 2. History signal (compatible spaceID & dimension, cosine >= 0.65, top 12 neighbours).
        struct ScoredNeighbour {
            let styleToken: String
            let similarity: Float
            let timestamp: TimeInterval
        }

        var matchingNeighbours: [ScoredNeighbour] = []
        matchingNeighbours.reserveCapacity(min(history.count, Self.maxHistoryNeighbours))
        for record in history {
            guard record.embeddingSpaceID == embeddingSpaceID,
                  record.embedding.count == expectedDimension,
                  record.timestamp.isFinite else {
                continue
            }
            let similarity = SemanticRanking.cosineSimilarity(normalizedQuery, record.embedding)
            guard similarity >= Self.historySimilarityThreshold else {
                continue
            }
            matchingNeighbours.append(
                ScoredNeighbour(
                    styleToken: record.styleToken,
                    similarity: similarity,
                    timestamp: record.timestamp
                )
            )
        }

        matchingNeighbours.sort { lhs, rhs in
            if lhs.similarity != rhs.similarity {
                return lhs.similarity > rhs.similarity
            }
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp > rhs.timestamp
            }
            return lhs.styleToken < rhs.styleToken
        }

        let selectedNeighbours = matchingNeighbours.prefix(Self.maxHistoryNeighbours)

        var historyWeightByStyle: [String: Double] = [:]
        var historyCountByStyle: [String: Int] = [:]
        var totalHistoryWeight: Double = 0
        var similarCount: Int = 0
        for neighbour in selectedNeighbours {
            let ageSeconds = max(0.0, now - neighbour.timestamp)
            let ageDays = ageSeconds / Self.secondsPerDay
            let recencyDecay = pow(0.5, ageDays / Self.recencyHalfLifeDays)
            let weight = Double(neighbour.similarity) * recencyDecay
            guard weight.isFinite, weight > 0 else { continue }
            totalHistoryWeight += weight
            similarCount += 1
            historyWeightByStyle[neighbour.styleToken, default: 0] += weight
            historyCountByStyle[neighbour.styleToken, default: 0] += 1
        }

        let hasSceneSignal = !topWeightedPrototypes.isEmpty
        let hasHistorySignal = similarCount > 0 && totalHistoryWeight > 0
        guard hasSceneSignal || hasHistorySignal else {
            return []
        }

        // 3. Compute blend weight α.
        let alpha: Double
        switch (hasSceneSignal, hasHistorySignal) {
        case (true, true):
            alpha = min(
                Self.maxHistoryBlendWeight,
                (Double(similarCount) / Self.fullBlendNeighbourCount) * Self.maxHistoryBlendWeight
            )
        case (true, false):
            alpha = 0.0
        case (false, true):
            alpha = 1.0
        case (false, false):
            return []
        }

        // 4. Score every available style and select its dominant reason.
        let fallbackSceneTitle = topWeightedPrototypes.first?.title ?? ""
        var suggestions: [StyleSuggestion] = []
        suggestions.reserveCapacity(uniqueAvailable.count)

        for style in uniqueAvailable {
            var sceneScore: Double = 0
            var bestSceneContribution: Double = -.infinity
            var bestSceneTitle = fallbackSceneTitle

            if hasSceneSignal, let compatiblePrototypes {
                for proto in topWeightedPrototypes {
                    let affinity = Double(compatiblePrototypes.affinities[proto.id]?[style.token] ?? 0)
                    let contribution = proto.weight * affinity
                    sceneScore += contribution
                    if contribution > bestSceneContribution {
                        bestSceneContribution = contribution
                        bestSceneTitle = proto.title
                    }
                }
            }

            let historyScore: Double
            if hasHistorySignal {
                historyScore = (historyWeightByStyle[style.token] ?? 0) / totalHistoryWeight
            } else {
                historyScore = 0
            }

            let scenePart = (1.0 - alpha) * sceneScore
            let historyPart = alpha * historyScore
            let finalScore = Float(scenePart + historyPart)

            // Always exclude non-positive or non-finite scores deterministically.
            guard finalScore.isFinite, finalScore > 0 else {
                continue
            }

            let styleHistoryCount = historyCountByStyle[style.token] ?? 0
            let reason: String
            if styleHistoryCount > 0 && historyPart >= scenePart {
                reason = Self.historyReason(count: styleHistoryCount)
            } else {
                reason = bestSceneTitle
            }

            suggestions.append(
                StyleSuggestion(
                    styleToken: style.token,
                    title: style.title,
                    score: finalScore,
                    reason: reason
                )
            )
        }

        suggestions.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.styleToken < rhs.styleToken
        }

        if suggestions.count > limit {
            return Array(suggestions.prefix(limit))
        }
        return suggestions
    }

    private static func historyReason(count: Int) -> String {
        count == 1 ? "Used on 1 similar shot" : "Used on \(count) similar shots"
    }
}
