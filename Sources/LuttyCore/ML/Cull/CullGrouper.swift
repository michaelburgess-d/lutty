import Foundation
import Vision

/// A burst / near-duplicate stack produced by `CullGrouper`.
public struct CullGroup: Equatable, Sendable {
    public let id: String
    /// Members ordered by descending `compositeScore` (best first).
    public let members: [URL]
    /// Top-ranked member of the group.
    public let bestURL: URL
    public let memberScores: [URL: Float]

    public init(id: String, members: [URL], bestURL: URL, memberScores: [URL: Float]) {
        self.id = id
        self.members = members
        self.bestURL = bestURL
        self.memberScores = memberScores
    }
}

/// Decoded `VNFeaturePrintObservation`s by file, so regrouping a folder (during analysis, or after a sensitivity
/// change) unarchives each feature print once rather than on every call. An entry is reused only while its archived
/// payload is unchanged. Thread-safe; grouping results are identical with or without it.
public final class CullFeaturePrintCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [URL: (data: Data, observation: VNFeaturePrintObservation?)] = [:]
    private var decodes = 0

    public init() {}

    /// Files with a decoded entry.
    public var count: Int { lock.withLock { entries.count } }

    /// How many payloads have been unarchived since the cache was made.
    public var decodeCount: Int { lock.withLock { decodes } }

    /// Keeps only entries for `urls`, as when the folder changes.
    public func retain(only urls: Set<URL>) {
        lock.withLock { entries = entries.filter { urls.contains($0.key) } }
    }

    public func removeAll() {
        lock.withLock { entries.removeAll() }
    }

    func observation(for url: URL, data: Data) -> VNFeaturePrintObservation? {
        if let hit = lock.withLock({ entries[url] }), hit.data == data { return hit.observation }
        let decoded = CullGrouper.decodeFeaturePrint(data)
        lock.withLock {
            entries[url] = (data, decoded)
            decodes += 1
        }
        return decoded
    }
}

/// Pure, deterministic burst and near-duplicate clustering on cached `CullAnalysis` results (Plan 51).
public enum CullGrouper {
    /// Injectable distance closure over serialized feature-print payloads (for deterministic unit tests).
    public typealias FeatureDistance = @Sendable (Data, Data) -> Float?

    public static let defaultTimeWindowSeconds: TimeInterval = 60.0
    private static let maxDatedNeighborsPerSide = 32
    private static let exactPairwiseLimit = 1_500

    /// Computes Vision feature-print distance between two archived `VNFeaturePrintObservation` payloads.
    public static func visionFeatureDistance(_ lhs: Data, _ rhs: Data) -> Float? {
        guard let obsA = decodeFeaturePrint(lhs), let obsB = decodeFeaturePrint(rhs) else {
            return nil
        }
        return visionDistance(obsA, obsB)
    }

    fileprivate static func decodeFeaturePrint(_ data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    private static func visionDistance(
        _ lhs: VNFeaturePrintObservation,
        _ rhs: VNFeaturePrintObservation
    ) -> Float? {
        var distance: Float = 0
        do {
            try lhs.computeDistance(&distance, to: rhs)
            return distance.isFinite ? distance : nil
        } catch {
            return nil
        }
    }

    /// Groups near-duplicate items into deterministic burst stacks.
    ///
    /// - Dated items (`captureDate != nil`) are sorted by capture date and clustered with single-linkage
    ///   within `±timeWindowSeconds` (default 60 s) at `sensitivity.distanceThreshold`, with a cluster
    ///   diameter cap of `1.25 × threshold` to prevent chaining.
    /// - Undated items (`captureDate == nil`) run a visual-only pass with the same threshold and diameter cap.
    /// - By default, only multi-member bursts (`members.count >= 2`) are returned, matching Plan 51's
    ///   group stacks and Auto-Pick semantics. Pass `includeSingletons: true` to include isolated items.
    /// - `featurePrints` reuses decoded Vision feature prints across calls; it never changes the result.
    public static func group(
        urls: [URL],
        analyses: [URL: CullAnalysis],
        sensitivity: CullSensitivity = .normal,
        timeWindowSeconds: TimeInterval = defaultTimeWindowSeconds,
        includeSingletons: Bool = false,
        distance: FeatureDistance? = nil,
        featurePrints: CullFeaturePrintCache? = nil
    ) -> [CullGroup] {
        // Deduplicate while preserving first-seen order.
        var seen: Set<URL> = []
        var uniqueURLs: [URL] = []
        uniqueURLs.reserveCapacity(urls.count)
        for url in urls where seen.insert(url).inserted {
            uniqueURLs.append(url)
        }
        guard !uniqueURLs.isEmpty else { return [] }

        let threshold = sensitivity.distanceThreshold
        let maxDiameter = sensitivity.maxClusterDiameter

        // Partition into dated and undated items.
        var dated: [(url: URL, date: Date)] = []
        var undated: [URL] = []
        for url in uniqueURLs {
            if let date = analyses[url]?.captureDate {
                dated.append((url, date))
            } else {
                undated.append(url)
            }
        }

        dated.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.url.path < rhs.url.path
        }
        undated.sort { $0.path < $1.path }

        var rawClusters: [[URL]] = []

        if !dated.isEmpty {
            let datedURLs = dated.map(\.url)
            var evaluator = IndexedDistanceEvaluator(urls: datedURLs, analyses: analyses, customDistance: distance,
                                                     featurePrints: featurePrints)
            let datedEdges = candidateDatedEdges(
                dated: dated,
                timeWindow: timeWindowSeconds,
                threshold: threshold,
                evaluator: &evaluator
            )
            rawClusters.append(contentsOf: mergeClusters(
                items: datedURLs,
                edges: datedEdges,
                maxDiameter: maxDiameter,
                evaluator: &evaluator
            ))
        }

        if !undated.isEmpty {
            var evaluator = IndexedDistanceEvaluator(urls: undated, analyses: analyses, customDistance: distance,
                                                     featurePrints: featurePrints)
            let undatedEdges = candidateUndatedEdges(
                undated: undated,
                analyses: analyses,
                threshold: threshold,
                evaluator: &evaluator
            )
            rawClusters.append(contentsOf: mergeClusters(
                items: undated,
                edges: undatedEdges,
                maxDiameter: maxDiameter,
                evaluator: &evaluator
            ))
        }

        // Filter singletons unless requested.
        let filtered = includeSingletons ? rawClusters : rawClusters.filter { $0.count >= 2 }

        // Sort clusters deterministically by earliest capture date (nil last), then lexicographically by earliest member path.
        let orderedClusters = filtered.sorted { lhs, rhs in
            let lhsDate = lhs.compactMap { analyses[$0]?.captureDate }.min()
            let rhsDate = rhs.compactMap { analyses[$0]?.captureDate }.min()
            switch (lhsDate, rhsDate) {
            case let (a?, b?) where a != b:
                return a < b
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                let lhsKey = lhs.map(\.path).min() ?? ""
                let rhsKey = rhs.map(\.path).min() ?? ""
                return lhsKey < rhsKey
            }
        }

        return orderedClusters.enumerated().map { index, clusterURLs in
            let sortedMembers = clusterURLs.sorted { lhs, rhs in
                let scoreA = analyses[lhs]?.compositeScore ?? -1
                let scoreB = analyses[rhs]?.compositeScore ?? -1
                if scoreA != scoreB { return scoreA > scoreB }
                let dateA = analyses[lhs]?.captureDate
                let dateB = analyses[rhs]?.captureDate
                switch (dateA, dateB) {
                case let (a?, b?) where a != b: return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.path < rhs.path
                }
            }
            let best = sortedMembers[0]
            var scores: [URL: Float] = [:]
            scores.reserveCapacity(sortedMembers.count)
            for member in sortedMembers {
                scores[member] = analyses[member]?.compositeScore ?? 0
            }
            return CullGroup(
                id: "group-\(index + 1)",
                members: sortedMembers,
                bestURL: best,
                memberScores: scores
            )
        }
    }

    // MARK: - Internal Clustering Helpers

    /// Integer-indexed distance evaluator with a packed `(lo, hi)` `UInt64` memoization cache.
    private struct IndexedDistanceEvaluator {
        private let observations: [VNFeaturePrintObservation?]
        private let payloads: [Data?]
        private let customDistance: FeatureDistance?
        private var cache: [UInt64: Float] = [:]

        init(urls: [URL], analyses: [URL: CullAnalysis], customDistance: FeatureDistance?,
             featurePrints: CullFeaturePrintCache?) {
            self.customDistance = customDistance
            if customDistance == nil {
                observations = urls.map { url in
                    guard let analysis = analyses[url], !analysis.analysisFailed,
                          let data = analysis.featurePrintData else { return nil }
                    if let featurePrints { return featurePrints.observation(for: url, data: data) }
                    return CullGrouper.decodeFeaturePrint(data)
                }
                payloads = []
            } else {
                observations = []
                payloads = urls.map { url in
                    guard let analysis = analyses[url], !analysis.analysisFailed else { return nil }
                    return analysis.featurePrintData
                }
            }
        }

        static func pairKey(_ a: Int, _ b: Int) -> UInt64 {
            let lo = UInt64(UInt32(truncatingIfNeeded: min(a, b)))
            let hi = UInt64(UInt32(truncatingIfNeeded: max(a, b)))
            return (lo << 32) | hi
        }

        mutating func distance(_ a: Int, _ b: Int, storeInCache: Bool = true) -> Float? {
            if a == b { return 0 }
            let key = Self.pairKey(a, b)
            if let cached = cache[key] {
                return cached.isNaN ? nil : cached
            }
            let computed: Float?
            if let customDistance {
                if let dataA = payloads[a], let dataB = payloads[b],
                   let value = customDistance(dataA, dataB), value.isFinite {
                    computed = value
                } else {
                    computed = nil
                }
            } else if let obsA = observations[a], let obsB = observations[b] {
                computed = CullGrouper.visionDistance(obsA, obsB)
            } else {
                computed = nil
            }
            if storeInCache {
                cache[key] = computed ?? .nan
            }
            return computed
        }
    }

    private struct Edge {
        let i: Int
        let j: Int
        let distance: Float
    }

    private static func candidateDatedEdges(
        dated: [(url: URL, date: Date)],
        timeWindow: TimeInterval,
        threshold: Float,
        evaluator: inout IndexedDistanceEvaluator
    ) -> [Edge] {
        var edges: [Edge] = []
        let count = dated.count
        for i in 0..<count {
            let startDate = dated[i].date
            // Bound comparisons to at most `maxDatedNeighborsPerSide` nearest neighbours forward in sorted
            // `(date, path)` order; by symmetry each item is compared with at most that many on each side.
            let upper = min(count, i + 1 + maxDatedNeighborsPerSide)
            for j in (i + 1)..<upper {
                if dated[j].date.timeIntervalSince(startDate) > timeWindow {
                    break
                }
                if let dist = evaluator.distance(i, j), dist <= threshold {
                    edges.append(Edge(i: i, j: j, distance: dist))
                }
            }
        }
        return edges
    }

    private static func candidateUndatedEdges(
        undated: [URL],
        analyses: [URL: CullAnalysis],
        threshold: Float,
        evaluator: inout IndexedDistanceEvaluator
    ) -> [Edge] {
        let count = undated.count
        guard count >= 2 else { return [] }

        var edges: [Edge] = []
        if count <= exactPairwiseLimit {
            for i in 0..<count {
                for j in (i + 1)..<count {
                    if let dist = evaluator.distance(i, j), dist <= threshold {
                        edges.append(Edge(i: i, j: j, distance: dist))
                    }
                }
            }
            return edges
        }

        // Large undated set (> 1,500): coarse bucketing by luminance + sharpness quantiles so runtime stays bounded.
        let sortedIndices = (0..<count).sorted { a, b in
            let lumA = analyses[undated[a]]?.meanLuminance ?? 0
            let lumB = analyses[undated[b]]?.meanLuminance ?? 0
            if lumA != lumB { return lumA < lumB }
            return undated[a].path < undated[b].path
        }
        let neighborWindow = 64
        for pos in 0..<sortedIndices.count {
            let i = sortedIndices[pos]
            let end = min(sortedIndices.count, pos + 1 + neighborWindow)
            for nextPos in (pos + 1)..<end {
                let j = sortedIndices[nextPos]
                let lo = min(i, j)
                let hi = max(i, j)
                if let dist = evaluator.distance(lo, hi), dist <= threshold {
                    edges.append(Edge(i: lo, j: hi, distance: dist))
                }
            }
        }
        return edges
    }

    private static func mergeClusters(
        items: [URL],
        edges: [Edge],
        maxDiameter: Float,
        evaluator: inout IndexedDistanceEvaluator
    ) -> [[URL]] {
        let sortedEdges = edges.sorted { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.i != rhs.i { return lhs.i < rhs.i }
            return lhs.j < rhs.j
        }

        // Each item starts in its own cluster.
        var clusterOf = Array(0..<items.count)
        var membersByCluster: [[Int]] = (0..<items.count).map { [$0] }
        var failedMerges: Set<UInt64> = []

        for edge in sortedEdges {
            let cA = clusterOf[edge.i]
            let cB = clusterOf[edge.j]
            if cA == cB { continue }
            let mergeKey = IndexedDistanceEvaluator.pairKey(cA, cB)
            if failedMerges.contains(mergeKey) { continue }

            let membersA = membersByCluster[cA]
            let membersB = membersByCluster[cB]

            // Enforce diameter cap: every cross-pair must stay within maxDiameter (1.25x threshold).
            var withinDiameter = true
            outer: for u in membersA {
                for v in membersB {
                    guard let d = evaluator.distance(u, v, storeInCache: false), d <= maxDiameter else {
                        withinDiameter = false
                        break outer
                    }
                }
            }
            guard withinDiameter else {
                failedMerges.insert(mergeKey)
                continue
            }

            let target = min(cA, cB)
            let merged = max(cA, cB)
            for idx in membersByCluster[merged] {
                clusterOf[idx] = target
            }
            membersByCluster[target].append(contentsOf: membersByCluster[merged])
            membersByCluster[merged].removeAll(keepingCapacity: false)
        }

        return membersByCluster.compactMap { indices in
            guard !indices.isEmpty else { return nil }
            return indices.map { items[$0] }
        }
    }
}

/// Pure bulk-marking decision helpers shared by the CLI and App UI (Plan 51).
public enum CullActions {
    /// Default technical issues rejected when no explicit flags are passed.
    /// Deliberately excludes `.eyesClosed` unless explicitly requested.
    public static let defaultRejectIssues: Set<CullIssue> = [.blurry, .utility]

    /// Computes mark changes that mark each burst group's `bestURL` as `.pick` and all other members as `.reject`.
    ///
    /// - Parameters:
    ///   - groups: Burst groups from `CullGrouper.group(...)`.
    ///   - existingMarks: Lookup returning the current `MediaMark` for a URL.
    ///   - overwrite: When `false`, items that already have a non-`.unmarked` mark are left untouched.
    /// - Returns: Only URLs whose mark would actually change.
    public static func autoPickChanges(
        groups: [CullGroup],
        existingMarks: (URL) -> MediaMark,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        var changes: [URL: MediaMark] = [:]
        for group in groups where group.members.count >= 2 {
            for url in group.members {
                let target: MediaMark = (url == group.bestURL) ? .pick : .reject
                let current = existingMarks(url)
                if !overwrite && current != .unmarked { continue }
                if current != target {
                    changes[url] = target
                }
            }
        }
        return changes
    }

    public static func autoPickChanges(
        groups: [CullGroup],
        markTable: MediaMarkTable,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        autoPickChanges(groups: groups, existingMarks: { markTable.mark(for: $0) }, overwrite: overwrite)
    }

    /// Computes mark changes that mark items flagged with any of `issues` as `.reject`.
    ///
    /// - Parameters:
    ///   - urls: Candidate media URLs.
    ///   - analyses: Per-URL `CullAnalysis` map.
    ///   - issues: Issue types to reject (e.g. `[.blurry, .utility]`; include `.eyesClosed` only when requested).
    ///   - existingMarks: Lookup returning the current `MediaMark` for a URL.
    ///   - overwrite: When `false`, items that already have a non-`.unmarked` mark are left untouched.
    /// - Returns: Only URLs whose mark would actually change.
    public static func rejectFlaggedChanges(
        urls: [URL],
        analyses: [URL: CullAnalysis],
        issues: Set<CullIssue> = defaultRejectIssues,
        existingMarks: (URL) -> MediaMark,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        guard !issues.isEmpty else { return [:] }
        var changes: [URL: MediaMark] = [:]
        for url in urls {
            guard let analysis = analyses[url], !analysis.analysisFailed else { continue }
            guard !issues.isDisjoint(with: analysis.issues) else { continue }
            let current = existingMarks(url)
            if !overwrite && current != .unmarked { continue }
            if current != .reject {
                changes[url] = .reject
            }
        }
        return changes
    }

    public static func rejectFlaggedChanges(
        urls: [URL],
        analyses: [URL: CullAnalysis],
        issues: Set<CullIssue> = defaultRejectIssues,
        markTable: MediaMarkTable,
        overwrite: Bool = false
    ) -> [URL: MediaMark] {
        rejectFlaggedChanges(
            urls: urls,
            analyses: analyses,
            issues: issues,
            existingMarks: { markTable.mark(for: $0) },
            overwrite: overwrite
        )
    }
}
