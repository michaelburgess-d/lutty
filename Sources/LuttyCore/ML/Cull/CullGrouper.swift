import Accelerate
import Foundation
import os
import Vision

/// A burst / near-duplicate stack produced by `CullGrouper`.
public struct CullGroup: Equatable, Sendable {
    public let id: String
    /// Members ordered by descending Best Moment score (best first).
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

private struct DecodedFeaturePrint: @unchecked Sendable {
    let vector: [Float]?
    let normSq: Float
    /// Legacy fallback used only if an archived `VNFeaturePrintObservation` has a non-float `elementType`.
    let legacyObservation: VNFeaturePrintObservation?

    static var empty: DecodedFeaturePrint {
        DecodedFeaturePrint(vector: nil, normSq: 0, legacyObservation: nil)
    }
}

/// Decoded feature-print vectors by file, so regrouping a folder (during analysis, or after a sensitivity change)
/// parses `"LFP1"` raw float buffers or unarchives legacy `VNFeaturePrintObservation` payloads once rather than on
/// every call. An entry is reused only while its payload bytes are unchanged. Thread-safe; grouping results are
/// identical with or without it.
public final class CullFeaturePrintCache: Sendable {
    private struct PackedMatrix: Sendable {
        let urls: [URL]
        let payloads: [Data]
        let dim: Int
        let matrix: [Float]
        let normSq: [Float]
    }

    private struct State: Sendable {
        var entries: [URL: (data: Data, decoded: DecodedFeaturePrint)] = [:]
        var decodes = 0
        var packedMatrix: PackedMatrix?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Files with a decoded entry.
    public var count: Int { state.withLock { $0.entries.count } }

    /// How many payloads have been decoded since the cache was made.
    public var decodeCount: Int { state.withLock { $0.decodes } }

    /// Keeps only entries for `urls`, as when the folder changes.
    public func retain(only urls: Set<URL>) {
        state.withLock { state in
            state.entries = state.entries.filter { urls.contains($0.key) }
            state.packedMatrix = nil
        }
    }

    public func removeAll() {
        state.withLock { state in
            state.entries.removeAll()
            state.packedMatrix = nil
        }
    }

    private static func sameBytes(_ lhs: Data, _ rhs: Data) -> Bool {
        let count = lhs.count
        guard count == rhs.count else { return false }
        if count == 0 { return true }
        return lhs.withUnsafeBytes { a in
            rhs.withUnsafeBytes { b in
                guard let pa = a.baseAddress, let pb = b.baseAddress else { return false }
                return pa == pb || memcmp(pa, pb, count) == 0
            }
        }
    }

    fileprivate func decodedBatch(for urls: [URL], payloads: [Data?]) -> [DecodedFeaturePrint] {
        var (results, misses) = state.withLock { state -> ([DecodedFeaturePrint], [(index: Int, url: URL, data: Data)]) in
            var hits = Array(repeating: DecodedFeaturePrint.empty, count: urls.count)
            var missing: [(index: Int, url: URL, data: Data)] = []
            for index in 0..<urls.count {
                guard let data = payloads[index] else { continue }
                let url = urls[index]
                if let hit = state.entries[url], Self.sameBytes(hit.data, data) {
                    hits[index] = hit.decoded
                } else {
                    missing.append((index, url, data))
                }
            }
            return (hits, missing)
        }

        guard !misses.isEmpty else { return results }

        let newlyDecoded: [(url: URL, data: Data, decoded: DecodedFeaturePrint)] = misses.map { miss in
            let decoded = CullGrouper.decodeFeaturePrint(miss.data)
            results[miss.index] = decoded
            return (miss.url, miss.data, decoded)
        }

        state.withLock { state in
            for item in newlyDecoded {
                state.entries[item.url] = (item.data, item.decoded)
                state.decodes += 1
            }
            state.packedMatrix = nil
        }
        return results
    }

    fileprivate func fastPackedUndated(
        urls: [URL],
        payloads: [Data?]
    ) -> (dim: Int, matrix: [Float], normSq: [Float])? {
        let count = urls.count
        guard count >= 2 else { return nil }
        return state.withLock { state in
            guard let packed = state.packedMatrix,
                  packed.urls.count == count else { return nil }
            for i in 0..<count {
                guard packed.urls[i] == urls[i],
                      let data = payloads[i],
                      Self.sameBytes(packed.payloads[i], data) else {
                    return nil
                }
            }
            return (packed.dim, packed.matrix, packed.normSq)
        }
    }

    fileprivate func storePackedUndated(
        urls: [URL],
        payloads: [Data?],
        dim: Int,
        matrix: [Float],
        normSq: [Float]
    ) {
        let count = urls.count
        var packedPayloads: [Data] = []
        packedPayloads.reserveCapacity(count)
        for i in 0..<count {
            guard let data = payloads[i] else { return }
            packedPayloads.append(data)
        }
        let immutablePayloads = packedPayloads
        state.withLock { state in
            state.packedMatrix = PackedMatrix(
                urls: urls,
                payloads: immutablePayloads,
                dim: dim,
                matrix: matrix,
                normSq: normSq
            )
        }
    }
}

/// Pure, deterministic burst and near-duplicate clustering on cached `CullAnalysis` results (Plan 51).
public enum CullGrouper {
    /// Injectable distance closure over serialized feature-print payloads (for deterministic unit tests).
    public typealias FeatureDistance = @Sendable (Data, Data) -> Float?

    /// 4-byte ASCII magic header `"LFP1"` for raw `Float32` Vision feature-print payloads.
    public static let rawFeaturePrintMagic: [UInt8] = [0x4C, 0x46, 0x50, 0x31]
    private static let rawFeaturePrintHeaderBytes = 8
    private static let maxFeaturePrintElements = 65_536

    public static let defaultTimeWindowSeconds: TimeInterval = 60.0
    private static let maxDatedNeighborsPerSide = 32
    private static let blasPairwiseLimit = 5_000
    private static let exactCustomDistanceLimit = 1_500
    private static let blasRowTileSize = 512
    /// Threshold in squared Euclidean distance below which Float32 `||a||² + ||b||² - 2 a·b`
    /// is refined with exact `vDSP_distancesq` to avoid near-zero cancellation.
    private static let exactRefinementDistanceSq: Float = 0.04

    // MARK: - Feature-Print Codec ("LFP1" + Legacy NSKeyedArchiver Fallback)

    /// Encodes a raw `Float32` feature-print vector into Lutty's compact deterministic `"LFP1"` binary layout:
    /// 4-byte magic `"LFP1"` + little-endian `UInt32` element count + little-endian IEEE 754 `Float32` elements.
    public static func encodeFeaturePrint(floats: [Float]) -> Data {
        var data = Data()
        data.reserveCapacity(rawFeaturePrintHeaderBytes + floats.count * MemoryLayout<Float>.stride)
        data.append(contentsOf: rawFeaturePrintMagic)
        var countLE = UInt32(floats.count).littleEndian
        withUnsafeBytes(of: &countLE) { data.append(contentsOf: $0) }
        #if _endian(little)
        floats.withUnsafeBytes { data.append(contentsOf: $0) }
        #else
        for value in floats {
            var bitsLE = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bitsLE) { data.append(contentsOf: $0) }
        }
        #endif
        return data
    }

    /// Extracts raw `Float32` bytes from a `VNFeaturePrintObservation` into `"LFP1"` format, falling back to
    /// `NSKeyedArchiver` only if Vision produces a non-float element type.
    public static func encodeFeaturePrint(observation: VNFeaturePrintObservation) -> Data? {
        if observation.elementType == .float {
            let count = observation.elementCount
            let byteCount = count * MemoryLayout<Float>.stride
            if count > 0, count <= maxFeaturePrintElements, observation.data.count == byteCount {
                let rawBytes = observation.data
                var normSq: Float = 0
                rawBytes.withUnsafeBytes { ptr in
                    if let base = ptr.bindMemory(to: Float.self).baseAddress {
                        vDSP_svesq(base, 1, &normSq, vDSP_Length(count))
                    }
                }
                if normSq.isFinite {
                    var data = Data()
                    data.reserveCapacity(rawFeaturePrintHeaderBytes + byteCount)
                    data.append(contentsOf: rawFeaturePrintMagic)
                    var countLE = UInt32(count).littleEndian
                    withUnsafeBytes(of: &countLE) { data.append(contentsOf: $0) }
                    #if _endian(little)
                    data.append(rawBytes)
                    #else
                    rawBytes.withUnsafeBytes { ptr in
                        let floats = ptr.bindMemory(to: Float.self)
                        for i in 0..<count {
                            var bitsLE = floats[i].bitPattern.littleEndian
                            withUnsafeBytes(of: &bitsLE) { data.append(contentsOf: $0) }
                        }
                    }
                    #endif
                    return data
                }
            }
        }
        return try? NSKeyedArchiver.archivedData(
            withRootObject: observation,
            requiringSecureCoding: true
        )
    }

    /// Decodes a raw `"LFP1"` payload or legacy archived `VNFeaturePrintObservation` into `[Float]`.
    public static func decodeFeaturePrintVector(_ data: Data) -> [Float]? {
        decodeFeaturePrint(data).vector
    }

    /// Computes Euclidean L2 distance between two `"LFP1"` or legacy archived `VNFeaturePrintObservation` payloads.
    public static func visionFeatureDistance(_ lhs: Data, _ rhs: Data) -> Float? {
        let a = decodeFeaturePrint(lhs)
        let b = decodeFeaturePrint(rhs)
        return decodedDistance(a, b)
    }

    /// Computes an `N × N` symmetric pairwise Euclidean distance matrix over equal-length float vectors using
    /// tiled Accelerate `cblas_sgemm` (`d² = max(0, ||a||² + ||b||² - 2 a·b)`) with exact `vDSP_distancesq`
    /// refinement for near-zero pairs so maximum error stays strictly below `1e-5` down to `d = 0`.
    package static func sgemmPairwiseDistances(vectors: [[Float]], rowTileSize: Int = blasRowTileSize) -> [Float] {
        let count = vectors.count
        guard count > 0 else { return [] }
        let dim = vectors[0].count
        guard dim > 0, vectors.allSatisfy({ $0.count == dim }) else { return [] }

        var matrix = [Float](repeating: 0, count: count * dim)
        var normSq = [Float](repeating: 0, count: count)
        matrix.withUnsafeMutableBufferPointer { matBuf in
            guard let matBase = matBuf.baseAddress else { return }
            for i in 0..<count {
                let dst = matBase + i * dim
                vectors[i].withUnsafeBufferPointer { srcBuf in
                    if let srcBase = srcBuf.baseAddress {
                        dst.update(from: srcBase, count: dim)
                    }
                }
                vDSP_svesq(dst, 1, &normSq[i], vDSP_Length(dim))
            }
        }

        var result = [Float](repeating: 0, count: count * count)
        let tile = max(1, min(rowTileSize, count))
        var tileBuf = [Float](repeating: 0, count: tile * count)

        matrix.withUnsafeBufferPointer { matBuf in
            guard let matBase = matBuf.baseAddress else { return }
            normSq.withUnsafeBufferPointer { normBuf in
                guard let normBase = normBuf.baseAddress else { return }
                tileBuf.withUnsafeMutableBufferPointer { buf in
                    guard let bufBase = buf.baseAddress else { return }
                    for rowStart in stride(from: 0, to: count, by: tile) {
                        let rows = min(tile, count - rowStart)
                        let colStart = rowStart
                        let cols = count - colStart
                        cblas_sgemm(
                            CblasRowMajor, CblasNoTrans, CblasTrans,
                            Int32(rows), Int32(cols), Int32(dim),
                            -2.0,
                            matBase + rowStart * dim, Int32(dim),
                            matBase + colStart * dim, Int32(dim),
                            0.0,
                            bufBase, Int32(cols)
                        )
                        for r in 0..<rows {
                            let i = rowStart + r
                            let ni = normBase[i]
                            let rowOff = r * cols
                            for c in (r + 1)..<cols {
                                let j = colStart + c
                                let rawD2 = ni + normBase[j] + bufBase[rowOff + c]
                                let dist: Float
                                if rawD2 < exactRefinementDistanceSq {
                                    dist = exactVectorDistance(matBase + i * dim, matBase + j * dim, dim: dim)
                                } else {
                                    dist = sqrt(rawD2)
                                }
                                result[i * count + j] = dist
                                result[j * count + i] = dist
                            }
                        }
                    }
                }
            }
        }
        return result
    }

    fileprivate static func decodeFeaturePrint(_ data: Data) -> DecodedFeaturePrint {
        if let raw = decodeRawLFP1(data) {
            return raw
        }
        guard let observation = try? NSKeyedUnarchiver.unarchivedObject(
            ofClass: VNFeaturePrintObservation.self,
            from: data
        ) else {
            return .empty
        }
        if observation.elementType == .float {
            let count = observation.elementCount
            let byteCount = count * MemoryLayout<Float>.stride
            if count > 0, count <= maxFeaturePrintElements, observation.data.count == byteCount {
                var floats = [Float](repeating: 0, count: count)
                var normSq: Float = 0
                observation.data.withUnsafeBytes { rawPtr in
                    if let src = rawPtr.bindMemory(to: Float.self).baseAddress {
                        floats.withUnsafeMutableBufferPointer { dstBuf in
                            if let dst = dstBuf.baseAddress {
                                dst.update(from: src, count: count)
                                vDSP_svesq(dst, 1, &normSq, vDSP_Length(count))
                            }
                        }
                    }
                }
                if normSq.isFinite {
                    return DecodedFeaturePrint(vector: floats, normSq: normSq, legacyObservation: observation)
                }
            }
        }
        return DecodedFeaturePrint(vector: nil, normSq: 0, legacyObservation: observation)
    }

    private static func decodeRawLFP1(_ data: Data) -> DecodedFeaturePrint? {
        guard data.count >= rawFeaturePrintHeaderBytes else { return nil }
        return data.withUnsafeBytes { raw -> DecodedFeaturePrint? in
            guard raw.count >= rawFeaturePrintHeaderBytes,
                  raw[0] == rawFeaturePrintMagic[0],
                  raw[1] == rawFeaturePrintMagic[1],
                  raw[2] == rawFeaturePrintMagic[2],
                  raw[3] == rawFeaturePrintMagic[3] else {
                return nil
            }
            let elementCount = Int(
                UInt32(raw[4])
                | (UInt32(raw[5]) << 8)
                | (UInt32(raw[6]) << 16)
                | (UInt32(raw[7]) << 24)
            )
            guard elementCount > 0,
                  elementCount <= maxFeaturePrintElements,
                  raw.count == rawFeaturePrintHeaderBytes + elementCount * MemoryLayout<Float>.stride,
                  let basePtr = raw.baseAddress else {
                return nil
            }

            var normSq: Float = 0
            let floats = [Float](unsafeUninitializedCapacity: elementCount) { dstBuf, initializedCount in
                guard let dst = dstBuf.baseAddress else {
                    initializedCount = 0
                    return
                }
                #if _endian(little)
                memcpy(dst, basePtr.advanced(by: rawFeaturePrintHeaderBytes), elementCount * MemoryLayout<Float>.stride)
                #else
                let bytes = basePtr.advanced(by: rawFeaturePrintHeaderBytes).assumingMemoryBound(to: UInt8.self)
                for i in 0..<elementCount {
                    let o = i * 4
                    let bits = UInt32(bytes[o])
                        | (UInt32(bytes[o + 1]) << 8)
                        | (UInt32(bytes[o + 2]) << 16)
                        | (UInt32(bytes[o + 3]) << 24)
                    dst[i] = Float(bitPattern: bits)
                }
                #endif
                initializedCount = elementCount
                vDSP_svesq(dst, 1, &normSq, vDSP_Length(elementCount))
            }
            guard normSq.isFinite else { return nil }
            return DecodedFeaturePrint(vector: floats, normSq: normSq, legacyObservation: nil)
        }
    }

    private static func exactVectorDistance(
        _ a: UnsafePointer<Float>,
        _ b: UnsafePointer<Float>,
        dim: Int
    ) -> Float {
        var distSq: Float = 0
        vDSP_distancesq(a, 1, b, 1, &distSq, vDSP_Length(dim))
        return distSq > 0 ? sqrt(distSq) : 0
    }

    fileprivate static func decodedDistance(
        _ lhs: DecodedFeaturePrint,
        _ rhs: DecodedFeaturePrint
    ) -> Float? {
        if let vecA = lhs.vector, let vecB = rhs.vector, vecA.count == vecB.count, !vecA.isEmpty {
            let count = vecA.count
            let dist: Float = vecA.withUnsafeBufferPointer { bufA in
                vecB.withUnsafeBufferPointer { bufB in
                    guard let baseA = bufA.baseAddress, let baseB = bufB.baseAddress else { return .nan }
                    return exactVectorDistance(baseA, baseB, dim: count)
                }
            }
            return dist.isFinite ? dist : nil
        }
        if let obsA = lhs.legacyObservation, let obsB = rhs.legacyObservation {
            return visionDistance(obsA, obsB)
        }
        return nil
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
    /// - Undated items (`captureDate == nil`) run a visual-only pass with the same threshold and diameter cap,
    ///   accelerated via tiled `cblas_sgemm` up to 5,000 items and deterministic multi-probe LSH beyond 5,000.
    /// - By default, only multi-member bursts (`members.count >= 2`) are returned, matching Plan 51's
    ///   group stacks and Auto-Pick semantics. Pass `includeSingletons: true` to include isolated items.
    /// - `featurePrints` reuses decoded feature-print vectors across calls; it never changes the result.
    public static func group(
        urls: [URL],
        analyses: [URL: CullAnalysis],
        sensitivity: CullSensitivity = .normal,
        timeWindowSeconds: TimeInterval = defaultTimeWindowSeconds,
        includeSingletons: Bool = false,
        distance: FeatureDistance? = nil,
        featurePrints: CullFeaturePrintCache? = nil, cameraStars: [URL: Int] = [:]
    ) -> [CullGroup] {
        // Deduplicate, read each analysis once, and partition into dated vs undated.
        var seen: Set<URL> = []
        seen.reserveCapacity(urls.count)
        var dated: [(url: URL, date: Date, path: String, payload: Data?)] = []
        var undatedKeyed: [(url: URL, path: String, payload: Data?)] = []
        for url in urls where seen.insert(url).inserted {
            let path = url.path
            // A virtual copy is the same picture as its file, not another one from the burst.
            if VirtualCopyKey.isCopy(path) { continue }
            let analysis = analyses[url]
            let payload: Data? = (analysis != nil && analysis?.analysisFailed == false) ? analysis?.featurePrintData : nil
            if let date = analysis?.captureDate {
                dated.append((url, date, path, payload))
            } else {
                undatedKeyed.append((url, path, payload))
            }
        }
        guard !dated.isEmpty || !undatedKeyed.isEmpty else { return [] }

        let threshold = sensitivity.distanceThreshold
        let maxDiameter = sensitivity.maxClusterDiameter

        if dated.count > 1 {
            var alreadySorted = true
            for i in 1..<dated.count {
                let a = dated[i - 1], b = dated[i]
                if a.date > b.date || (a.date == b.date && a.path > b.path) {
                    alreadySorted = false
                    break
                }
            }
            if !alreadySorted {
                dated.sort { lhs, rhs in
                    if lhs.date != rhs.date { return lhs.date < rhs.date }
                    return lhs.path < rhs.path
                }
            }
        }
        if undatedKeyed.count > 1 {
            var alreadySorted = true
            for i in 1..<undatedKeyed.count where undatedKeyed[i - 1].path > undatedKeyed[i].path {
                alreadySorted = false
                break
            }
            if !alreadySorted {
                undatedKeyed.sort { $0.path < $1.path }
            }
        }

        var rawClusters: [[URL]] = []

        if !dated.isEmpty {
            let datedURLs = dated.map(\.url)
            let datedPayloads = dated.map(\.payload)
            var evaluator = IndexedDistanceEvaluator(urls: datedURLs, payloads: datedPayloads, customDistance: distance,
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
                includeSingletons: includeSingletons,
                evaluator: &evaluator
            ))
        }

        if !undatedKeyed.isEmpty {
            let undated = undatedKeyed.map(\.url)
            let undatedPayloads = undatedKeyed.map(\.payload)
            if distance == nil,
               undated.count <= blasPairwiseLimit,
               let cachedPacked = featurePrints?.fastPackedUndated(urls: undated, payloads: undatedPayloads) {
                var evaluator = IndexedDistanceEvaluator(
                    packedMatrix: cachedPacked.matrix,
                    dim: cachedPacked.dim
                )
                let undatedEdges = blasUndatedEdgesFromPacked(
                    indices: nil,
                    count: undated.count,
                    dim: cachedPacked.dim,
                    matrix: cachedPacked.matrix,
                    normSq: cachedPacked.normSq,
                    threshold: threshold
                )
                rawClusters.append(contentsOf: mergeClusters(
                    items: undated,
                    edges: undatedEdges,
                    maxDiameter: maxDiameter,
                    includeSingletons: includeSingletons,
                    evaluator: &evaluator
                ))
            } else {
                var evaluator = IndexedDistanceEvaluator(urls: undated, payloads: undatedPayloads, customDistance: distance,
                                                         featurePrints: featurePrints)
                let undatedEdges = candidateUndatedEdges(
                    undated: undated,
                    payloads: undatedPayloads,
                    threshold: threshold,
                    featurePrints: featurePrints,
                    evaluator: &evaluator
                )
                rawClusters.append(contentsOf: mergeClusters(
                    items: undated,
                    edges: undatedEdges,
                    maxDiameter: maxDiameter,
                    includeSingletons: includeSingletons,
                    evaluator: &evaluator
                ))
            }
        }

        // Filter singletons unless requested.
        let filtered = includeSingletons ? rawClusters : rawClusters.filter { $0.count >= 2 }

        // Sort clusters deterministically by earliest capture date (nil last), then lexicographically by earliest member path.
        let keyedClusters: [(urls: [URL], minDate: Date?, minPath: String)] = filtered.map { cluster in
            var minDate: Date?
            var minPath = ""
            for (idx, member) in cluster.enumerated() {
                if let d = analyses[member]?.captureDate {
                    if let cur = minDate {
                        if d < cur { minDate = d }
                    } else {
                        minDate = d
                    }
                }
                let p = member.path
                if idx == 0 || p < minPath { minPath = p }
            }
            return (cluster, minDate, minPath)
        }
        let orderedClusters = keyedClusters.sorted { lhs, rhs in
            switch (lhs.minDate, rhs.minDate) {
            case let (a?, b?) where a != b:
                return a < b
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.minPath < rhs.minPath
            }
        }

        return orderedClusters.enumerated().map { index, entry in
            var scores: [URL: Float] = [:]
            for member in entry.urls {
                scores[member] = analyses[member].map { BestMoment.score($0, stars: cameraStars[member] ?? 0) } ?? -1
            }
            let sortedMembers = entry.urls.sorted { lhs, rhs in
                let scoreA = scores[lhs] ?? -1
                let scoreB = scores[rhs] ?? -1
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
        let decoded: [DecodedFeaturePrint]
        private let packedMatrix: [Float]
        private let packedDim: Int
        private let payloads: [Data?]
        private let customDistance: FeatureDistance?
        private var cache: [UInt64: Float] = [:]

        var usesVectorFastPath: Bool { customDistance == nil }

        init(packedMatrix: [Float], dim: Int) {
            self.decoded = []
            self.packedMatrix = packedMatrix
            self.packedDim = dim
            self.payloads = []
            self.customDistance = nil
        }

        init(urls: [URL], payloads inputPayloads: [Data?], customDistance: FeatureDistance?,
             featurePrints: CullFeaturePrintCache?) {
            self.customDistance = customDistance
            self.packedMatrix = []
            self.packedDim = 0
            if customDistance == nil {
                if let featurePrints {
                    decoded = featurePrints.decodedBatch(for: urls, payloads: inputPayloads)
                } else {
                    decoded = inputPayloads.map { data in
                        guard let data else { return .empty }
                        return CullGrouper.decodeFeaturePrint(data)
                    }
                }
                payloads = []
            } else {
                decoded = []
                payloads = inputPayloads
            }
        }

        static func pairKey(_ a: Int, _ b: Int) -> UInt64 {
            let lo = UInt64(UInt32(truncatingIfNeeded: min(a, b)))
            let hi = UInt64(UInt32(truncatingIfNeeded: max(a, b)))
            return (lo << 32) | hi
        }

        mutating func distance(_ a: Int, _ b: Int, storeInCache: Bool = true) -> Float? {
            if a == b { return 0 }
            if packedDim > 0 {
                let dim = packedDim
                let d: Float = packedMatrix.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return .nan }
                    return CullGrouper.exactVectorDistance(base + a * dim, base + b * dim, dim: dim)
                }
                return d.isFinite ? d : nil
            }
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
            } else {
                computed = CullGrouper.decodedDistance(decoded[a], decoded[b])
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
        dated: [(url: URL, date: Date, path: String, payload: Data?)],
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
        payloads: [Data?],
        threshold: Float,
        featurePrints: CullFeaturePrintCache?,
        evaluator: inout IndexedDistanceEvaluator
    ) -> [Edge] {
        let count = undated.count
        guard count >= 2 else { return [] }

        if evaluator.usesVectorFastPath {
            // Fast path: check if all items have a uniform non-empty float vector dimension (e.g., 768-D Rev 2).
            let firstDim = evaluator.decoded[0].vector?.count ?? 0
            var allUniform = firstDim > 0
            if allUniform {
                for i in 1..<count {
                    if evaluator.decoded[i].vector?.count != firstDim {
                        allUniform = false
                        break
                    }
                }
            }

            if allUniform {
                if count <= blasPairwiseLimit {
                    let built = packMatrix(indices: nil, count: count, dim: firstDim, decoded: evaluator.decoded)
                    featurePrints?.storePackedUndated(
                        urls: undated,
                        payloads: payloads,
                        dim: firstDim,
                        matrix: built.matrix,
                        normSq: built.normSq
                    )
                    return blasUndatedEdgesFromPacked(
                        indices: nil,
                        count: count,
                        dim: firstDim,
                        matrix: built.matrix,
                        normSq: built.normSq,
                        threshold: threshold
                    )
                } else {
                    return multiProbeLSHUndatedEdges(
                        indices: Array(0..<count),
                        dim: firstDim,
                        threshold: threshold,
                        decoded: evaluator.decoded
                    )
                }
            }

            var indicesByDim: [Int: [Int]] = [:]
            var legacyOnlyIndices: [Int] = []
            for i in 0..<count {
                let entry = evaluator.decoded[i]
                if let vec = entry.vector, !vec.isEmpty {
                    indicesByDim[vec.count, default: []].append(i)
                } else if entry.legacyObservation != nil {
                    legacyOnlyIndices.append(i)
                }
            }

            var edges: [Edge] = []
            for dim in indicesByDim.keys.sorted() {
                guard let groupIndices = indicesByDim[dim], groupIndices.count >= 2 else { continue }
                if groupIndices.count <= blasPairwiseLimit {
                    let built = packMatrix(indices: groupIndices, count: groupIndices.count, dim: dim, decoded: evaluator.decoded)
                    edges.append(contentsOf: blasUndatedEdgesFromPacked(
                        indices: groupIndices,
                        count: groupIndices.count,
                        dim: dim,
                        matrix: built.matrix,
                        normSq: built.normSq,
                        threshold: threshold
                    ))
                } else {
                    edges.append(contentsOf: multiProbeLSHUndatedEdges(
                        indices: groupIndices,
                        dim: dim,
                        threshold: threshold,
                        decoded: evaluator.decoded
                    ))
                }
            }

            if legacyOnlyIndices.count >= 2 {
                let limit = min(legacyOnlyIndices.count, exactCustomDistanceLimit)
                for a in 0..<limit {
                    let i = legacyOnlyIndices[a]
                    for b in (a + 1)..<legacyOnlyIndices.count {
                        let j = legacyOnlyIndices[b]
                        if let dist = evaluator.distance(i, j), dist <= threshold {
                            edges.append(Edge(i: i, j: j, distance: dist))
                        }
                    }
                }
            }
            return edges
        }

        // Injectable customDistance closure (unit tests).
        var edges: [Edge] = []
        if count <= exactCustomDistanceLimit {
            for i in 0..<count {
                for j in (i + 1)..<count {
                    if let dist = evaluator.distance(i, j), dist <= threshold {
                        edges.append(Edge(i: i, j: j, distance: dist))
                    }
                }
            }
            return edges
        }

        let neighborWindow = 64
        for i in 0..<count {
            let end = min(count, i + 1 + neighborWindow)
            for j in (i + 1)..<end {
                if let dist = evaluator.distance(i, j), dist <= threshold {
                    edges.append(Edge(i: i, j: j, distance: dist))
                }
            }
        }
        return edges
    }

    fileprivate static func packMatrix(
        indices: [Int]?,
        count: Int,
        dim: Int,
        decoded: [DecodedFeaturePrint]
    ) -> (matrix: [Float], normSq: [Float]) {
        var normSq = [Float](unsafeUninitializedCapacity: count) { _, ic in ic = count }
        let byteCount = dim * MemoryLayout<Float>.stride
        let matrix = [Float](unsafeUninitializedCapacity: count * dim) { dstBuf, initializedCount in
            guard let dstBase = dstBuf.baseAddress else {
                initializedCount = 0
                return
            }
            for localIdx in 0..<count {
                let globalIdx = indices?[localIdx] ?? localIdx
                let entry = decoded[globalIdx]
                normSq[localIdx] = entry.normSq
                if let vec = entry.vector {
                    vec.withUnsafeBufferPointer { srcBuf in
                        if let srcBase = srcBuf.baseAddress {
                            _ = memcpy(dstBase + localIdx * dim, srcBase, byteCount)
                        }
                    }
                }
            }
            initializedCount = count * dim
        }
        return (matrix, normSq)
    }

    /// Tiled Accelerate `cblas_sgemm` batch pairwise screening (`d² = ||a||² + ||b||² - 2 a·b`)
    /// with SIMD `vDSP_minvi` extraction and exact `vDSP_distancesq` verification on surviving candidates.
    private static func blasUndatedEdgesFromPacked(
        indices: [Int]?,
        count: Int,
        dim: Int,
        matrix: [Float],
        normSq: [Float],
        threshold: Float
    ) -> [Edge] {
        guard count >= 2 else { return [] }

        let tile = min(blasRowTileSize, count)
        var tileBuf = [Float](unsafeUninitializedCapacity: tile * count) { _, ic in ic = tile * count }
        let screenCutoff = threshold + 0.01
        let screenThresholdSq = screenCutoff * screenCutoff
        var edges: [Edge] = []

        matrix.withUnsafeBufferPointer { matBuf in
            guard let matBase = matBuf.baseAddress else { return }
            normSq.withUnsafeBufferPointer { normBuf in
                guard let normBase = normBuf.baseAddress else { return }
                tileBuf.withUnsafeMutableBufferPointer { buf in
                    guard let bufBase = buf.baseAddress else { return }
                    for rowStart in stride(from: 0, to: count, by: tile) {
                        let rows = min(tile, count - rowStart)
                        let colStart = rowStart
                        let cols = count - colStart
                        cblas_sgemm(
                            CblasRowMajor, CblasNoTrans, CblasTrans,
                            Int32(rows), Int32(cols), Int32(dim),
                            -2.0,
                            matBase + rowStart * dim, Int32(dim),
                            matBase + colStart * dim, Int32(dim),
                            0.0,
                            bufBase, Int32(cols)
                        )

                        for r in 0..<rows {
                            let remaining = cols - (r + 1)
                            guard remaining > 0 else { continue }
                            let localI = rowStart + r
                            let rowPtr = bufBase + r * cols + (r + 1)
                            let colNormPtr = normBase + colStart + (r + 1)
                            // In-place: rowPtr[k] = -2 * (a_i · a_j) + ||a_j||²
                            vDSP_vadd(rowPtr, 1, colNormPtr, 1, rowPtr, 1, vDSP_Length(remaining))

                            let rowLimit = screenThresholdSq - normBase[localI]
                            let globalI = indices?[localI] ?? localI
                            let vecI = matBase + localI * dim
                            let vLen = vDSP_Length(remaining)

                            // Repeated SIMD vDSP_minvi extracts sparse matches directly by index without Swift loops.
                            var extracted = 0
                            while extracted < 32 {
                                var minVal: Float = 0
                                var minIdx: vDSP_Length = 0
                                vDSP_minvi(rowPtr, 1, &minVal, &minIdx, vLen)
                                guard minVal <= rowLimit else { break }
                                let k = Int(minIdx)
                                rowPtr[k] = Float.infinity
                                extracted += 1
                                let localJ = colStart + r + 1 + k
                                let exact = exactVectorDistance(vecI, matBase + localJ * dim, dim: dim)
                                if exact <= threshold {
                                    edges.append(Edge(i: globalI, j: indices?[localJ] ?? localJ, distance: exact))
                                }
                            }
                            if extracted == 32 {
                                // Pathological dense-duplicate row: finish remaining matches linearly.
                                for k in 0..<remaining where rowPtr[k] <= rowLimit {
                                    let localJ = colStart + r + 1 + k
                                    let exact = exactVectorDistance(vecI, matBase + localJ * dim, dim: dim)
                                    if exact <= threshold {
                                        edges.append(Edge(i: globalI, j: indices?[localJ] ?? localJ, distance: exact))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return edges
    }

    /// Deterministic multi-probe random-projection LSH for large undated libraries (`N > 5,000`).
    ///
    /// Projects all `N` embeddings onto `numTables × bitsPerTable` fixed-seed Gaussian hyperplanes in one
    /// `cblas_sgemm` pass, then probes each item's exact hash bucket plus `±1` Hamming bit-flip neighbor buckets
    /// so exposure-bracketed duplicates collide regardless of luminance.
    private static func multiProbeLSHUndatedEdges(
        indices: [Int],
        dim: Int,
        threshold: Float,
        decoded: [DecodedFeaturePrint]
    ) -> [Edge] {
        let count = indices.count
        guard count >= 2 else { return [] }

        let numTables = 8
        let bitsPerTable = 12
        let bucketCount = 1 << bitsPerTable
        let totalPlanes = numTables * bitsPerTable
        let maxBucketNeighbors = 64

        // Pack contiguous N × D matrix once.
        let matrix = [Float](unsafeUninitializedCapacity: count * dim) { dstBuf, initializedCount in
            guard let dstBase = dstBuf.baseAddress else {
                initializedCount = 0
                return
            }
            for localIdx in 0..<count {
                if let vec = decoded[indices[localIdx]].vector {
                    vec.withUnsafeBufferPointer { srcBuf in
                        if let srcBase = srcBuf.baseAddress {
                            (dstBase + localIdx * dim).update(from: srcBase, count: dim)
                        }
                    }
                }
            }
            initializedCount = count * dim
        }

        // Generate deterministic Gaussian hyperplanes using SplitMix64 + Box-Muller.
        var rngState: UInt64 = 0x4C55_5454_594C_5348 // "LUTTYLSH"
        func nextUniform() -> Double {
            rngState &+= 0x9E37_79B9_7F4A_7C15
            var z = rngState
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(1 << 53)
        }

        var planes = [Float](repeating: 0, count: totalPlanes * dim)
        var planeIdx = 0
        while planeIdx < planes.count {
            let u1 = max(1e-12, nextUniform())
            let u2 = nextUniform()
            let r = sqrt(-2.0 * log(u1))
            let theta = 2.0 * Double.pi * u2
            planes[planeIdx] = Float(r * cos(theta))
            if planeIdx + 1 < planes.count {
                planes[planeIdx + 1] = Float(r * sin(theta))
            }
            planeIdx += 2
        }

        // Mean-center feature vectors before random-projection hashing so non-zero-mean embeddings
        // (such as positive-orthant Vision vectors) split cleanly across hyperplanes. Keep uncentered
        // `matrix` untouched for exact Euclidean distance checks below.
        var meanDouble = [Double](repeating: 0, count: dim)
        matrix.withUnsafeBufferPointer { matBuf in
            guard let matBase = matBuf.baseAddress else { return }
            for localIdx in 0..<count {
                let row = matBase + localIdx * dim
                for d in 0..<dim {
                    meanDouble[d] += Double(row[d])
                }
            }
        }
        let invCount = 1.0 / Double(count)
        let negMean = meanDouble.map { -Float($0 * invCount) }

        // Project mean-centered vectors onto all hyperplanes in one BLAS call:
        // projections = centeredMatrix * planesᵀ (count × totalPlanes).
        var projections = [Float](repeating: 0, count: count * totalPlanes)
        do {
            let centeredMatrix = [Float](unsafeUninitializedCapacity: count * dim) { dstBuf, initializedCount in
                guard let dstBase = dstBuf.baseAddress else {
                    initializedCount = 0
                    return
                }
                matrix.withUnsafeBufferPointer { matBuf in
                    negMean.withUnsafeBufferPointer { negMeanBuf in
                        guard let matBase = matBuf.baseAddress,
                              let negMeanBase = negMeanBuf.baseAddress else { return }
                        for localIdx in 0..<count {
                            let offset = localIdx * dim
                            vDSP_vadd(matBase + offset, 1, negMeanBase, 1, dstBase + offset, 1, vDSP_Length(dim))
                        }
                    }
                }
                initializedCount = count * dim
            }

            centeredMatrix.withUnsafeBufferPointer { matBuf in
                planes.withUnsafeBufferPointer { planeBuf in
                    projections.withUnsafeMutableBufferPointer { projBuf in
                        guard let matBase = matBuf.baseAddress,
                              let planeBase = planeBuf.baseAddress,
                              let projBase = projBuf.baseAddress else { return }
                        cblas_sgemm(
                            CblasRowMajor, CblasNoTrans, CblasTrans,
                            Int32(count), Int32(totalPlanes), Int32(dim),
                            1.0,
                            matBase, Int32(dim),
                            planeBase, Int32(dim),
                            0.0,
                            projBase, Int32(totalPlanes)
                        )
                    }
                }
            }
        }

        func hashRotatedStart(localIdx: Int, table: Int, bucketHash: Int, bucketSize: Int) -> Int {
            var z = UInt64(bitPattern: Int64(localIdx)) &* 0x9E37_79B9_7F4A_7C15
            z ^= UInt64(bitPattern: Int64(table)) &* 0xBF58_476D_1CE4_E5B9
            z ^= UInt64(bitPattern: Int64(bucketHash)) &* 0x94D0_49BB_1331_11EB
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return Int(z % UInt64(bucketSize))
        }

        func coprimeStride(bucketSize: Int, sampleCount: Int) -> Int {
            var step = max(1, bucketSize / max(1, sampleCount))
            while true {
                var a = step
                var b = bucketSize
                while b != 0 {
                    let t = a % b
                    a = b
                    b = t
                }
                if a == 1 { return step }
                step += 1
            }
        }

        var seenPairs: Set<UInt64> = []
        var edges: [Edge] = []

        matrix.withUnsafeBufferPointer { matBuf in
            guard let matBase = matBuf.baseAddress else { return }
            projections.withUnsafeBufferPointer { projBuf in
                guard let projBase = projBuf.baseAddress else { return }

                for table in 0..<numTables {
                    let planeOffset = table * bitsPerTable
                    var hashes = [Int](repeating: 0, count: count)
                    var slotInBucket = [Int](repeating: 0, count: count)
                    var buckets = [[Int]](repeating: [], count: bucketCount)

                    for localIdx in 0..<count {
                        let row = projBase + localIdx * totalPlanes + planeOffset
                        var hash = 0
                        for bit in 0..<bitsPerTable {
                            if row[bit] >= 0 {
                                hash |= (1 << bit)
                            }
                        }
                        hashes[localIdx] = hash
                        slotInBucket[localIdx] = buckets[hash].count
                        buckets[hash].append(localIdx)
                    }

                    func considerCandidate(_ other: Int, for localIdx: Int) {
                        if other == localIdx { return }
                        let lo = min(localIdx, other)
                        let hi = max(localIdx, other)
                        let key = IndexedDistanceEvaluator.pairKey(lo, hi)
                        guard seenPairs.insert(key).inserted else { return }
                        let dist = exactVectorDistance(
                            matBase + lo * dim,
                            matBase + hi * dim,
                            dim: dim
                        )
                        if dist <= threshold {
                            edges.append(Edge(i: indices[lo], j: indices[hi], distance: dist))
                        }
                    }

                    func probeBucket(_ bucket: [Int], bucketHash: Int, for localIdx: Int, ownSlot: Int?) {
                        let bucketSize = bucket.count
                        guard bucketSize > 0 else { return }
                        if bucketSize <= maxBucketNeighbors {
                            for other in bucket {
                                considerCandidate(other, for: localIdx)
                            }
                            return
                        }
                        // For overflowed buckets (> maxBucketNeighbors), avoid O(|bucket|) `firstIndex` scans and
                        // fixed `0..<64` prefixes: combine a short local ring around `ownSlot` (preserving burst
                        // chain connectivity) with a deterministic hash-rotated coprime-strided sweep across the
                        // entire bucket so distant entries and neighbor-bucket items are sampled uniformly.
                        let stridedCount: Int
                        if let ownSlot {
                            let localHalf = 8
                            for delta in -localHalf...localHalf where delta != 0 {
                                let pos = (ownSlot + delta + bucketSize) % bucketSize
                                considerCandidate(bucket[pos], for: localIdx)
                            }
                            stridedCount = maxBucketNeighbors - (localHalf * 2)
                        } else {
                            stridedCount = maxBucketNeighbors
                        }
                        let start = hashRotatedStart(localIdx: localIdx, table: table, bucketHash: bucketHash, bucketSize: bucketSize)
                        let strideStep = coprimeStride(bucketSize: bucketSize, sampleCount: stridedCount)
                        var pos = start
                        for _ in 0..<stridedCount {
                            considerCandidate(bucket[pos], for: localIdx)
                            pos += strideStep
                            if pos >= bucketSize { pos %= bucketSize }
                        }
                    }

                    for localIdx in 0..<count {
                        let hash = hashes[localIdx]
                        probeBucket(buckets[hash], bucketHash: hash, for: localIdx, ownSlot: slotInBucket[localIdx])
                        for bit in 0..<bitsPerTable {
                            let neighborHash = hash ^ (1 << bit)
                            probeBucket(buckets[neighborHash], bucketHash: neighborHash, for: localIdx, ownSlot: nil)
                        }
                    }
                }
            }
        }

        return edges
    }

    private static func mergeClusters(
        items: [URL],
        edges: [Edge],
        maxDiameter: Float,
        includeSingletons: Bool,
        evaluator: inout IndexedDistanceEvaluator
    ) -> [[URL]] {
        if edges.isEmpty {
            return includeSingletons ? items.map { [$0] } : []
        }

        let sortedEdges = edges.sorted { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.i != rhs.i { return lhs.i < rhs.i }
            return lhs.j < rhs.j
        }

        // Flat array indexed by root cluster id; empty `[]` means untouched singleton (zero heap allocs).
        var clusterOf = Array(0..<items.count)
        var membersByCluster = [[Int]](repeating: [], count: items.count)
        var touchedRoots: [Int] = []
        var failedMerges: Set<UInt64> = []

        for edge in sortedEdges {
            let cA = clusterOf[edge.i]
            let cB = clusterOf[edge.j]
            if cA == cB { continue }
            let mergeKey = IndexedDistanceEvaluator.pairKey(cA, cB)
            if failedMerges.contains(mergeKey) { continue }

            let membersA = membersByCluster[cA]
            let membersB = membersByCluster[cB]
            let countA = membersA.isEmpty ? 1 : membersA.count
            let countB = membersB.isEmpty ? 1 : membersB.count

            // Enforce diameter cap: every cross-pair must stay within maxDiameter (1.25x threshold).
            var withinDiameter = true
            outer: for aIdx in 0..<countA {
                let u = membersA.isEmpty ? cA : membersA[aIdx]
                for bIdx in 0..<countB {
                    let v = membersB.isEmpty ? cB : membersB[bIdx]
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
            if membersByCluster[target].isEmpty {
                membersByCluster[target] = [target]
                touchedRoots.append(target)
            }
            if membersByCluster[merged].isEmpty {
                clusterOf[merged] = target
                membersByCluster[target].append(merged)
            } else {
                let moved = membersByCluster[merged]
                for idx in moved {
                    clusterOf[idx] = target
                }
                membersByCluster[target].append(contentsOf: moved)
                membersByCluster[merged].removeAll(keepingCapacity: false)
            }
        }

        if includeSingletons {
            var clusters: [[URL]] = []
            clusters.reserveCapacity(items.count)
            for idx in 0..<items.count where clusterOf[idx] == idx {
                let members = membersByCluster[idx]
                if members.isEmpty {
                    clusters.append([items[idx]])
                } else {
                    clusters.append(members.map { items[$0] })
                }
            }
            return clusters
        }

        var clusters: [[URL]] = []
        clusters.reserveCapacity(touchedRoots.count)
        for root in touchedRoots {
            let members = membersByCluster[root]
            if members.count >= 2 {
                clusters.append(members.map { items[$0] })
            }
        }
        return clusters
    }
}

/// Pure bulk-marking decision helpers shared by the CLI and App UI (Plan 51).
public enum CullActions {
    /// Default technical issues rejected when no explicit flags are passed.
    /// Deliberately excludes `.eyesClosed` unless explicitly requested.
    public static let defaultRejectIssues: Set<CullIssue> = [.blurry, .utility]

    /// Gives the best picture of each burst five stars. The rest of the burst is settled by that and gets no mark.
    ///
    /// A burst that already has a five-star picture is left alone. With `overwrite` it is chosen again,
    /// and the other five-star pictures in it are cleared. Rejected pictures stay rejected.
    /// - Returns: Only pictures whose mark would actually change.
    public static func autoPickChanges(_ pictures: [PickCandidate<URL>], overwrite: Bool = false) -> [URL: MediaMark] {
        var asked = pictures
        if overwrite { for index in asked.indices where asked[index].mark == .pick { asked[index].mark = .unmarked } }
        let bursts = Set(asked.compactMap(\.burst))
        guard !bursts.isEmpty else { return [:] }
        let burst = Dictionary(asked.map { ($0.id, $0.burst) }) { first, _ in first }
        var changes: [URL: MediaMark] = [:]
        for row in PickOrder.rows(.review, of: asked) where burst[row.id] != .some(nil) {
            for member in row.members { changes[member] = member == row.id ? .pick : .unmarked }
        }
        let marks = Dictionary(pictures.map { ($0.id, $0.mark) }) { first, _ in first }
        return changes.filter { marks[$0.key] != $0.value }
    }

    /// Default number of five-star photos `suggestChanges` aims for (enough for a carousel).
    public static let defaultSuggestCount = 10
    /// Quality lift per camera star (1–5): raises camera-starred photos clearly above unstarred peers,
    /// while staying well below `suggestVisualPenalty` so near copies don't fill the set.
    public static let suggestCameraStarBoost: Float = 0.06
    /// Vision feature-print distance at which two photos count as visually distinct
    /// (twice `CullSensitivity.normal.distanceThreshold`, so bursts and same-angle shots pay a penalty).
    public static let suggestVisualRadius: Float = 0.90
    /// Maximum deduction for a visually identical photo (`distance = 0`); outweighs camera stars
    /// and typical quality gaps so near copies lose to distinct shots and aren't added as filler.
    public static let suggestVisualPenalty: Float = 0.80
    /// Capture-time gap (10 minutes) beyond which two photos count as separate moments of a shoot.
    public static let suggestTimeWindow: TimeInterval = 600
    /// Maximum deduction for a photo taken at the same moment (`dt = 0`): spreads picks across
    /// a shoot without blocking a strong, visually distinct photo taken at the same stop.
    public static let suggestTimePenalty: Float = 0.15
    /// The lowest quality worth suggesting. Weak photos and near copies are never used to make up the number.
    public static let suggestMinimumScore: Float = 0.20

    /// Whether an unmarked photo can be considered by `suggestChanges` before comparing it with chosen shots.
    /// Shared with the Cull UI so the button's disabled state stays fast on 2,000-photo shoots without decoding prints.
    public static func isSuggestiblePhoto(
        url: URL,
        mark: MediaMark,
        cameraStars: Int,
        burst: String?,
        analysis: CullAnalysis?,
        settledBursts: Set<String>
    ) -> Bool {
        guard MediaFormats.isStill(url), mark == .unmarked else { return false }
        if let burst, settledBursts.contains(burst) { return false }
        guard let analysis, !analysis.analysisFailed else { return false }
        guard defaultRejectIssues.isDisjoint(with: analysis.issues) else { return false }
        return suggestBaseScore(compositeScore: analysis.compositeScore, cameraStars: cameraStars) >= suggestMinimumScore
    }

    private static func suggestBaseScore(compositeScore: Float, cameraStars: Int) -> Float {
        let quality = CullScoring.clamp01(compositeScore)
        let stars = min(5, max(0, cameraStars))
        return quality + Float(stars) * suggestCameraStarBoost
    }

    /// Suggests up to `count` varied, sharp photos to give five stars, keeping existing five-star photos
    /// and counting them towards `count`.
    ///
    /// - Photos only (`MediaFormats.isStill`); videos, rejected photos, unanalysed or failed photos, and
    ///   photos flagged with `defaultRejectIssues` (blurry, screenshots/documents) are left out.
    ///   Closed eyes and bad exposure already lower `compositeScore` and are not penalised twice.
    /// - Each unsettled burst contributes at most one candidate: the member with the most camera stars,
    ///   then highest `compositeScore`, then earliest library order. Bursts with a five-star photo add nothing.
    /// - Picks greedily one at a time by `baseScore - visualPenalty - timePenalty`, where penalties come from
    ///   the closest already-chosen photo (including existing five-star photos). Missing feature prints or dates
    ///   are neutral. Ties go by library order.
    /// - Decodes each needed feature print at most once (reusing `featurePrints` when supplied) and compares
    ///   candidates only against chosen photos.
    public static func suggestChanges(
        _ pictures: [PickCandidate<URL>],
        analyses: [URL: CullAnalysis],
        count: Int = defaultSuggestCount,
        featurePrints: CullFeaturePrintCache? = nil,
        distance: CullGrouper.FeatureDistance? = nil
    ) -> [URL: MediaMark] {
        guard count > 0, !pictures.isEmpty else { return [:] }

        var seen: Set<URL> = []
        seen.reserveCapacity(pictures.count)
        var existingPicks: [URL] = []
        var settledBursts: Set<String> = []
        var photos: [(libraryIndex: Int, picture: PickCandidate<URL>)] = []
        photos.reserveCapacity(pictures.count)

        for picture in pictures {
            guard MediaFormats.isStill(picture.id), seen.insert(picture.id).inserted else { continue }
            let libraryIndex = photos.count
            photos.append((libraryIndex, picture))
            if picture.mark == .pick {
                existingPicks.append(picture.id)
                if let burst = picture.burst {
                    settledBursts.insert(burst)
                }
            }
        }

        let needed = count - existingPicks.count
        guard needed > 0 else { return [:] }

        struct Candidate {
            let url: URL
            let libraryIndex: Int
            let cameraStars: Int
            let quality: Float
            let momentScore: Float?
            let baseScore: Float
            let captureDate: Date?
            let featurePrintData: Data?
        }

        var standalone: [Candidate] = []
        var burstBest: [String: Candidate] = [:]

        for (libraryIndex, picture) in photos {
            let analysis = analyses[picture.id]
            guard isSuggestiblePhoto(
                url: picture.id,
                mark: picture.mark,
                cameraStars: picture.cameraStars,
                burst: picture.burst,
                analysis: analysis,
                settledBursts: settledBursts
            ), let analysis else { continue }

            let quality = CullScoring.clamp01(analysis.compositeScore)
            let stars = min(5, max(0, picture.cameraStars))
            let candidate = Candidate(
                url: picture.id,
                libraryIndex: libraryIndex,
                cameraStars: stars,
                quality: quality, momentScore: picture.momentScore,
                baseScore: suggestBaseScore(compositeScore: quality, cameraStars: stars),
                captureDate: analysis.captureDate,
                featurePrintData: analysis.featurePrintData
            )

            if let burst = picture.burst {
                if let current = burstBest[burst] {
                    let isBetter: Bool
                    if let a = picture.momentScore, let b = current.momentScore, a != b {
                        isBetter = a > b
                    } else if candidate.cameraStars != current.cameraStars {
                        isBetter = candidate.cameraStars > current.cameraStars
                    } else if candidate.quality != current.quality {
                        isBetter = candidate.quality > current.quality
                    } else {
                        isBetter = false
                    }
                    if isBetter {
                        burstBest[burst] = candidate
                    }
                } else {
                    burstBest[burst] = candidate
                }
            } else {
                standalone.append(candidate)
            }
        }

        var candidates = standalone + burstBest.values
        guard !candidates.isEmpty else { return [:] }
        candidates.sort { $0.libraryIndex < $1.libraryIndex }

        struct Reference {
            let captureDate: Date?
            let featurePrintData: Data?
            let decoded: DecodedFeaturePrint
        }

        let existingPayloads: [Data?] = existingPicks.map { url in
            guard let analysis = analyses[url], !analysis.analysisFailed else { return nil }
            return analysis.featurePrintData
        }
        let candidatePayloads: [Data?] = candidates.map(\.featurePrintData)

        let decodedExisting: [DecodedFeaturePrint]
        let decodedCandidates: [DecodedFeaturePrint]
        if distance == nil {
            let allURLs = existingPicks + candidates.map(\.url)
            let allPayloads = existingPayloads + candidatePayloads
            let decodedAll: [DecodedFeaturePrint]
            if let featurePrints {
                decodedAll = featurePrints.decodedBatch(for: allURLs, payloads: allPayloads)
            } else {
                decodedAll = allPayloads.map { data in
                    guard let data else { return .empty }
                    return CullGrouper.decodeFeaturePrint(data)
                }
            }
            decodedExisting = Array(decodedAll.prefix(existingPicks.count))
            decodedCandidates = Array(decodedAll.dropFirst(existingPicks.count))
        } else {
            decodedExisting = Array(repeating: .empty, count: existingPicks.count)
            decodedCandidates = Array(repeating: .empty, count: candidates.count)
        }

        func visualCloseness(candidateIndex: Int, to ref: Reference) -> Float {
            let rawDistance: Float?
            if let distance {
                if let lhs = candidates[candidateIndex].featurePrintData, let rhs = ref.featurePrintData {
                    rawDistance = distance(lhs, rhs)
                } else {
                    rawDistance = nil
                }
            } else {
                rawDistance = CullGrouper.decodedDistance(decodedCandidates[candidateIndex], ref.decoded)
            }
            guard let rawDistance, rawDistance.isFinite, rawDistance >= 0 else { return 0 }
            let ratio = rawDistance / suggestVisualRadius
            return ratio >= 1 ? 0 : (1 - ratio)
        }

        func timeCloseness(candidateDate: Date?, to refDate: Date?) -> Float {
            guard let candidateDate, let refDate else { return 0 }
            let dt = abs(candidateDate.timeIntervalSince(refDate))
            guard dt.isFinite, dt < suggestTimeWindow else { return 0 }
            return Float(1 - dt / suggestTimeWindow)
        }

        var maxVisual = [Float](repeating: 0, count: candidates.count)
        var maxTime = [Float](repeating: 0, count: candidates.count)
        var chosen = [Bool](repeating: false, count: candidates.count)

        func applyPenalty(from ref: Reference) {
            for idx in 0..<candidates.count where !chosen[idx] {
                let v = visualCloseness(candidateIndex: idx, to: ref)
                if v > maxVisual[idx] { maxVisual[idx] = v }
                let t = timeCloseness(candidateDate: candidates[idx].captureDate, to: ref.captureDate)
                if t > maxTime[idx] { maxTime[idx] = t }
            }
        }

        for i in 0..<existingPicks.count {
            let url = existingPicks[i]
            let validAnalysis = analyses[url].flatMap { $0.analysisFailed ? nil : $0 }
            let ref = Reference(
                captureDate: validAnalysis?.captureDate,
                featurePrintData: existingPayloads[i],
                decoded: decodedExisting[i]
            )
            applyPenalty(from: ref)
        }

        var changes: [URL: MediaMark] = [:]
        changes.reserveCapacity(min(needed, candidates.count))

        for _ in 0..<needed {
            var bestIndex: Int?
            var bestScore: Float = -.infinity
            // A photo closer to a chosen one than half the radius is a near copy.
            for idx in 0..<candidates.count where !chosen[idx] && maxVisual[idx] < 0.5 {
                let score = candidates[idx].baseScore
                    - maxVisual[idx] * suggestVisualPenalty
                    - maxTime[idx] * suggestTimePenalty
                if score > bestScore {
                    bestScore = score
                    bestIndex = idx
                }
            }
            guard let pickIdx = bestIndex else { break }
            chosen[pickIdx] = true
            changes[candidates[pickIdx].url] = .pick
            if changes.count < needed {
                let picked = candidates[pickIdx]
                let ref = Reference(
                    captureDate: picked.captureDate,
                    featurePrintData: picked.featurePrintData,
                    decoded: decodedCandidates[pickIdx]
                )
                applyPenalty(from: ref)
            }
        }

        return changes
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
            if rejects(analysis.issues, for: issues, mark: existingMarks(url), overwrite: overwrite) {
                changes[url] = .reject
            }
        }
        return changes
    }

    /// Whether rejecting pictures with any of `issues` changes one that has the issues `found` and `mark`.
    public static func rejects(_ found: [CullIssue], for issues: Set<CullIssue>, mark: MediaMark,
                               overwrite: Bool = false) -> Bool {
        !issues.isDisjoint(with: found) && (overwrite ? mark != .reject : mark == .unmarked)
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

    /// Dry-run count for `Reject Blurred and Screenshots` (`UX-094`), derived from the
    /// exact same `rejectFlaggedChanges` logic used by execution and `lutty-cli media cull reject-flagged --dry-run`.
    public static func rejectFlaggedCount(
        urls: [URL],
        analyses: [URL: CullAnalysis],
        issues: Set<CullIssue> = defaultRejectIssues,
        existingMarks: (URL) -> MediaMark,
        overwrite: Bool = false
    ) -> Int {
        rejectFlaggedChanges(
            urls: urls,
            analyses: analyses,
            issues: issues,
            existingMarks: existingMarks,
            overwrite: overwrite
        ).count
    }
}
