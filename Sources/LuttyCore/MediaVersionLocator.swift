import Accelerate
@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreMedia
import Foundation
import ShazamKit

/// Confirms metadata-candidate duplicate and trim relationships using single-track audio matching
/// (ShazamKit custom catalogue + 50 ms RMS envelope cross-correlation fallback) and 3-frame visual checks.
public enum MediaVersionLocator {
    public enum Strategy: String, CaseIterable, Sendable {
        case auto
        case envelopeOnly = "envelope-only"
        case shazamOnly = "shazam-only"
    }

    public struct EnvelopeMatch: Equatable, Sendable {
        public let offsetSeconds: Double
        public let correlation: Double

        public init(offsetSeconds: Double, correlation: Double) {
            self.offsetSeconds = offsetSeconds
            self.correlation = correlation
        }
    }

    package static let envelopeBinDuration: Double = 0.05
    package static let envelopeSampleRate: Double = 16_000
    package static let shazamSampleRate: Double = 44_100
    package static let minimumAudioCorrelation: Double = 0.75
    package static let maximumFrameMeanDiff: Double = 18.0
    package static let minimumEnvelopeRMS: Float = 0.001
    package static let minimumEnvelopeStdDev: Float = 0.0005
    package static let maxShazamExcerptSeconds: Double = 30.0
    package static let maxShazamReferenceSeconds: Double = 1200.0

    private static let cacheFeatureID = "media.version-confirm"
    private static let cacheModelID = "version-locator"
    private static let cacheModelVersion = "rev1"
    private static let cacheSchemaVersion = 1

    /// Confirms candidate stacks using the shared `AnalysisCache`.
    public static func confirm(
        _ stacks: [MediaVersions.Stack],
        strategy: Strategy = .auto,
        pairTimeout: Duration = .seconds(15)
    ) async throws -> [MediaVersions.Stack] {
        try await confirm(stacks, strategy: strategy, cache: .shared, pairTimeout: pairTimeout, onProgress: nil)
    }

    /// Confirms candidate stacks with optional caching (`cache: nil` writes zero bytes) and progress reporting.
    package static func confirm(
        _ stacks: [MediaVersions.Stack],
        strategy: Strategy = .auto,
        cache: AnalysisCache? = .shared,
        pairTimeout: Duration = .seconds(15),
        beforePair: (@Sendable () async -> Void)? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [MediaVersions.Stack] {
        try Task.checkCancellation()
        let totalPairs = stacks.reduce(0) { $0 + $1.members.count }
        guard totalPairs > 0 else { return stacks }

        var completedPairs = 0
        var confirmedStacks: [MediaVersions.Stack] = []
        confirmedStacks.reserveCapacity(stacks.count)

        for stack in stacks {
            try Task.checkCancellation()
            let keeperURL = stack.keeperURL
            let keeperAsset = makeAsset(url: keeperURL)
            var keeperDurationLoaded = false
            var keeperDuration: Double = 0
            var keeperDurationFailed = false

            // Lazy-loaded per-keeper audio resources shared across members in this stack.
            var keeperAudioLoaded = false
            var keeperEnvelope: AudioEnvelope?
            var keeperEnvelopeFailed = false
            var keeperSignatureAttempted = false
            var keeperSignature: SHSignature?

            var updatedMembers: [MediaVersions.Member] = []
            updatedMembers.reserveCapacity(stack.members.count)

            for member in stack.members {
                try Task.checkCancellation()
                if let beforePair {
                    await beforePair()
                    try Task.checkCancellation()
                }
                let confirmed: MediaVersions.Member
                if let cached = readCachedMember(
                    keeperURL: keeperURL,
                    member: member,
                    strategy: strategy,
                    cache: cache
                ) {
                    confirmed = cached
                } else {
                    if !keeperDurationLoaded {
                        keeperDurationLoaded = true
                        do {
                            keeperDuration = try await withDeadline(pairTimeout) {
                                try await loadDurationSeconds(keeperAsset)
                            }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            keeperDuration = 0
                            keeperDurationFailed = true
                        }
                    }
                    if !keeperAudioLoaded {
                        keeperAudioLoaded = true
                        do {
                            keeperEnvelope = try await withDeadline(pairTimeout) {
                                try await extractEnvelope(asset: keeperAsset)
                            }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            keeperEnvelope = nil
                            keeperEnvelopeFailed = true
                        }
                    }
                    if strategy != .envelopeOnly, !keeperSignatureAttempted,
                       keeperDuration >= 1.0, keeperDuration <= maxShazamReferenceSeconds,
                       keeperEnvelope?.isSilent == false {
                        keeperSignatureAttempted = true
                        keeperSignature = try? await withDeadline(pairTimeout) {
                            try await generateSingleTrackSignature(
                                asset: keeperAsset,
                                maxSeconds: maxShazamReferenceSeconds
                            )
                        }
                    }

                    let keeperContext = KeeperContext(
                        url: keeperURL,
                        asset: keeperAsset,
                        duration: keeperDuration,
                        durationFailed: keeperDurationFailed,
                        envelope: keeperEnvelope,
                        envelopeFailed: keeperEnvelopeFailed,
                        signature: keeperSignature
                    )
                    let outcome = try await confirmPair(
                        keeper: keeperContext,
                        member: member,
                        strategy: strategy,
                        pairTimeout: pairTimeout
                    )
                    confirmed = outcome.member
                    if outcome.cacheable {
                        writeCachedMember(
                            confirmed,
                            keeperURL: keeperURL,
                            originalRelation: member.relation,
                            strategy: strategy,
                            cache: cache
                        )
                    }
                }

                updatedMembers.append(confirmed)
                completedPairs += 1
                onProgress?(completedPairs, totalPairs)
            }

            let strongestEvidence = updatedMembers
                .filter(\.isConfirmed)
                .compactMap(\.evidence)
                .max(by: { $0.strength < $1.strength }) ?? .metadataOnly

            confirmedStacks.append(MediaVersions.Stack(
                keeper: stack.keeper,
                members: updatedMembers,
                evidence: strongestEvidence
            ))
        }

        return confirmedStacks
    }

    /// Read-only cache lookup that applies any previously cached confirmations to `stacks`
    /// without decoding any media or writing to `cache`.
    package static func cachedConfirmations(
        for stacks: [MediaVersions.Stack],
        strategy: Strategy = .auto,
        cache: AnalysisCache? = .shared
    ) -> [MediaVersions.Stack] {
        guard let cache, !stacks.isEmpty else { return stacks }

        var keysByPair: [(stackIndex: Int, memberIndex: Int, key: AnalysisCacheKey)] = []
        var uniqueKeys: [AnalysisCacheKey] = []
        var seenKeys: Set<AnalysisCacheKey> = []

        for (stackIndex, stack) in stacks.enumerated() {
            let keeperURL = stack.keeperURL
            for (memberIndex, member) in stack.members.enumerated() {
                guard let lookup = cacheKey(
                    keeperURL: keeperURL,
                    memberURL: member.url,
                    candidateRelation: member.relation,
                    strategy: strategy
                ) else { continue }
                keysByPair.append((stackIndex, memberIndex, lookup.key))
                if seenKeys.insert(lookup.key).inserted {
                    uniqueKeys.append(lookup.key)
                }
            }
        }

        guard !uniqueKeys.isEmpty,
              let snapshot = try? cache.get(uniqueKeys),
              !snapshot.hits.isEmpty else {
            return stacks
        }

        var decodedByKey: [AnalysisCacheKey: CachedOutcome] = [:]
        let decoder = JSONDecoder()
        for (key, data) in snapshot.hits {
            if let outcome = try? decoder.decode(CachedOutcome.self, from: data) {
                decodedByKey[key] = outcome
            }
        }
        guard !decodedByKey.isEmpty else { return stacks }

        var memberOverrides: [Int: [Int: CachedOutcome]] = [:]
        for entry in keysByPair {
            if let outcome = decodedByKey[entry.key] {
                memberOverrides[entry.stackIndex, default: [:]][entry.memberIndex] = outcome
            }
        }

        return stacks.enumerated().map { stackIndex, stack in
            guard let overrides = memberOverrides[stackIndex], !overrides.isEmpty else { return stack }
            let updatedMembers = stack.members.enumerated().map { memberIndex, member -> MediaVersions.Member in
                guard let outcome = overrides[memberIndex] else { return member }
                return MediaVersions.Member(
                    file: member.file,
                    relation: outcome.relation,
                    range: outcome.range,
                    evidence: outcome.evidence,
                    audioCorrelation: outcome.audioCorrelation,
                    frameMeanDiff: outcome.frameMeanDiff
                )
            }
            let allEvaluated = updatedMembers.allSatisfy { $0.evidence != nil }
            let strongestEvidence: MediaVersions.Evidence = allEvaluated
                ? (updatedMembers.filter(\.isConfirmed).compactMap(\.evidence).max(by: { $0.strength < $1.strength }) ?? .metadataOnly)
                : .metadataOnly
            return MediaVersions.Stack(
                keeper: stack.keeper,
                members: updatedMembers,
                evidence: strongestEvidence
            )
        }
    }

    // MARK: - Pure Envelope Cross-Correlation

    /// Sliding zero-mean Pearson correlation of `excerpt` across `reference` RMS bins with sub-bin parabolic refinement.
    /// Returns `nil` when the excerpt is silent, constant-amplitude, or longer than `reference`.
    package static func correlateEnvelopes(
        reference: [Float],
        excerpt: [Float],
        binDuration: Double = envelopeBinDuration
    ) -> EnvelopeMatch? {
        let refCount = reference.count
        let excCount = excerpt.count
        guard excCount >= 4, refCount >= excCount, binDuration.isFinite, binDuration > 0 else { return nil }
        guard reference.allSatisfy(\.isFinite), excerpt.allSatisfy(\.isFinite) else { return nil }

        guard let stats = envelopeStats(excerpt),
              stats.rms >= minimumEnvelopeRMS,
              stats.stdDev >= minimumEnvelopeStdDev,
              stats.norm > 0 else { return nil }

        let zeroMeanExcerpt = stats.zeroMean
        let lags = refCount - excCount + 1

        // Slide zeroMeanExcerpt over reference using vDSP_conv (cross-correlation mode: strideF = +1).
        var dots = [Float](repeating: 0, count: lags)
        reference.withUnsafeBufferPointer { refPtr in
            zeroMeanExcerpt.withUnsafeBufferPointer { excPtr in
                dots.withUnsafeMutableBufferPointer { dotPtr in
                    guard let rBase = refPtr.baseAddress,
                          let eBase = excPtr.baseAddress,
                          let dBase = dotPtr.baseAddress else { return }
                    vDSP_conv(rBase, 1, eBase, 1, dBase, 1, vDSP_Length(lags), vDSP_Length(excCount))
                }
            }
        }

        // Cumulative sums in Double for numerically stable sliding window mean/variance.
        var prefixSum = [Double](repeating: 0, count: refCount + 1)
        var prefixSumSq = [Double](repeating: 0, count: refCount + 1)
        for i in 0..<refCount {
            let v = Double(reference[i])
            prefixSum[i + 1] = prefixSum[i] + v
            prefixSumSq[i + 1] = prefixSumSq[i] + v * v
        }

        let invM = 1.0 / Double(excCount)
        let minRMS = Double(minimumEnvelopeRMS)
        let minVar = Double(excCount) * Double(minimumEnvelopeStdDev) * Double(minimumEnvelopeStdDev)
        let excNorm = Double(stats.norm)

        var correlations = [Double?](repeating: nil, count: lags)
        var bestLag = -1
        var bestCorr = -Double.infinity

        for lag in 0..<lags {
            let sum = prefixSum[lag + excCount] - prefixSum[lag]
            let sumSq = prefixSumSq[lag + excCount] - prefixSumSq[lag]
            let rms = sqrt(max(0, sumSq * invM))
            let varianceSum = sumSq - (sum * sum) * invM
            guard rms >= minRMS, varianceSum > minVar else { continue }
            let denom = sqrt(varianceSum) * excNorm
            guard denom.isFinite, denom > 0 else { continue }
            let rawCorr = Double(dots[lag]) / denom
            guard rawCorr.isFinite else { continue }
            let corr = max(-1.0, min(1.0, rawCorr))
            correlations[lag] = corr
            if corr > bestCorr {
                bestCorr = corr
                bestLag = lag
            }
        }

        guard bestLag >= 0, bestCorr.isFinite else { return nil }

        var refinedLag = Double(bestLag)
        if bestLag > 0, bestLag + 1 < lags,
           let y0 = correlations[bestLag - 1],
           let y1 = correlations[bestLag],
           let y2 = correlations[bestLag + 1] {
            let denom = y0 - 2.0 * y1 + y2
            if y0.isFinite, y1.isFinite, y2.isFinite, denom < -1e-9 {
                let delta = max(-0.5, min(0.5, 0.5 * (y0 - y2) / denom))
                refinedLag += delta
            }
        }

        let offset = max(0, refinedLag * binDuration)
        return EnvelopeMatch(offsetSeconds: offset, correlation: bestCorr)
    }

    /// Lag-0 Pearson correlation between two equal/near-equal length envelopes, allowing a small `maxShiftBins`
    /// tolerance (default ±2 bins = ±100 ms) for AAC encoder priming shifts.
    package static func zeroLagCorrelation(
        reference: [Float],
        excerpt: [Float],
        maxShiftBins: Int = 2
    ) -> Double? {
        let minLen = min(reference.count, excerpt.count)
        guard minLen >= 4, reference.allSatisfy(\.isFinite), excerpt.allSatisfy(\.isFinite) else { return nil }
        let shiftLimit = max(0, min(maxShiftBins, minLen - 4))
        var best: Double?

        for shift in -shiftLimit...shiftLimit {
            let refStart = max(0, shift)
            let excStart = max(0, -shift)
            let count = min(reference.count - refStart, excerpt.count - excStart)
            guard count >= 4 else { continue }
            let refSlice = Array(reference[refStart..<(refStart + count)])
            let excSlice = Array(excerpt[excStart..<(excStart + count)])
            guard let refStats = envelopeStats(refSlice),
                  let excStats = envelopeStats(excSlice) else { continue }

            // If both are non-silent and have real envelope modulation, compute zero-mean Pearson.
            if refStats.rms >= minimumEnvelopeRMS, excStats.rms >= minimumEnvelopeRMS {
                if refStats.stdDev >= minimumEnvelopeStdDev, excStats.stdDev >= minimumEnvelopeStdDev {
                    var dot: Float = 0
                    vDSP_dotpr(refStats.zeroMean, 1, excStats.zeroMean, 1, &dot, vDSP_Length(count))
                    let denom = Double(refStats.norm) * Double(excStats.norm)
                    guard denom.isFinite, denom > 0 else { continue }
                    let rawCorr = Double(dot) / denom
                    if rawCorr.isFinite {
                        let corr = max(-1.0, min(1.0, rawCorr))
                        best = best.map { max($0, corr) } ?? corr
                    }
                } else if refStats.stdDev < minimumEnvelopeStdDev, excStats.stdDev < minimumEnvelopeStdDev {
                    // Both clips have steady non-silent amplitude (e.g., constant tone): compare RMS similarity.
                    let maxRMS = max(refStats.rms, excStats.rms)
                    if maxRMS > 0 {
                        let score = Double(min(refStats.rms, excStats.rms) / maxRMS)
                        if score.isFinite {
                            best = best.map { max($0, score) } ?? score
                        }
                    }
                }
            }
        }
        return best
    }

    private struct EnvelopeStats {
        let rms: Float
        let stdDev: Float
        let norm: Float
        let zeroMean: [Float]
    }

    private static func envelopeStats(_ values: [Float]) -> EnvelopeStats? {
        guard !values.isEmpty else { return nil }
        var rms: Float = 0
        vDSP_rmsqv(values, 1, &rms, vDSP_Length(values.count))
        var mean: Float = 0
        vDSP_meanv(values, 1, &mean, vDSP_Length(values.count))
        var negMean = -mean
        var zeroMean = [Float](repeating: 0, count: values.count)
        vDSP_vsadd(values, 1, &negMean, &zeroMean, 1, vDSP_Length(values.count))
        var sumSq: Float = 0
        vDSP_svesq(zeroMean, 1, &sumSq, vDSP_Length(values.count))
        let norm = sqrt(max(0, sumSq))
        let stdDev = sqrt(max(0, sumSq / Float(values.count)))
        guard rms.isFinite, stdDev.isFinite, norm.isFinite else { return nil }
        return EnvelopeStats(rms: rms, stdDev: stdDev, norm: norm, zeroMean: zeroMean)
    }

    // MARK: - Pair Confirmation

    private struct KeeperContext: @unchecked Sendable {
        let url: URL
        let asset: AVURLAsset
        let duration: Double
        let durationFailed: Bool
        let envelope: AudioEnvelope?
        let envelopeFailed: Bool
        let signature: SHSignature?
    }

    private struct AudioEnvelope: Sendable {
        let bins: [Float]
        let hasAudioTrack: Bool
        let rms: Float

        var isSilent: Bool {
            !hasAudioTrack || bins.count < 4 || rms < MediaVersionLocator.minimumEnvelopeRMS
        }
    }

    private static func confirmPair(
        keeper: KeeperContext,
        member: MediaVersions.Member,
        strategy: Strategy,
        pairTimeout: Duration
    ) async throws -> (member: MediaVersions.Member, cacheable: Bool) {
        try Task.checkCancellation()
        let memberURL = member.url
        let memberAsset = makeAsset(url: memberURL)
        do {
            return try await withDeadline(pairTimeout) {
                try await evaluatePair(
                    keeper: keeper,
                    member: member,
                    memberAsset: memberAsset,
                    strategy: strategy
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Corrupt/timed-out clips never fail the whole batch; leave unconfirmed and uncached.
            return (
                MediaVersions.Member(
                    file: member.file,
                    relation: member.relation,
                    range: nil,
                    evidence: .metadataOnly
                ),
                false
            )
        }
    }

    private static func evaluatePair(
        keeper: KeeperContext,
        member: MediaVersions.Member,
        memberAsset: AVURLAsset,
        strategy: Strategy
    ) async throws -> (member: MediaVersions.Member, cacheable: Bool) {
        try Task.checkCancellation()
        guard !keeper.durationFailed, !keeper.envelopeFailed else {
            return (MediaVersions.Member(file: member.file, relation: member.relation, evidence: .metadataOnly), false)
        }
        let memberDuration = try await loadDurationSeconds(memberAsset)
        guard keeper.duration.isFinite, keeper.duration > 0,
              memberDuration.isFinite, memberDuration > 0 else {
            return (MediaVersions.Member(file: member.file, relation: member.relation, evidence: .metadataOnly), false)
        }

        let memberEnvelope: AudioEnvelope
        do {
            memberEnvelope = try await extractEnvelope(asset: memberAsset)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return (MediaVersions.Member(file: member.file, relation: member.relation, evidence: .metadataOnly), false)
        }
        try Task.checkCancellation()

        let result: MediaVersions.Member
        switch member.relation {
        case .duplicateCandidate, .duplicate:
            result = try await confirmDuplicate(
                keeper: keeper,
                member: member,
                memberAsset: memberAsset,
                memberDuration: memberDuration,
                memberEnvelope: memberEnvelope,
                strategy: strategy
            )
        case .trimCandidate, .trim:
            result = try await confirmTrim(
                keeper: keeper,
                member: member,
                memberAsset: memberAsset,
                memberDuration: memberDuration,
                memberEnvelope: memberEnvelope,
                strategy: strategy
            )
        }
        return (result, true)
    }

    private static func confirmDuplicate(
        keeper: KeeperContext,
        member: MediaVersions.Member,
        memberAsset: AVURLAsset,
        memberDuration: Double,
        memberEnvelope: AudioEnvelope?,
        strategy: Strategy
    ) async throws -> MediaVersions.Member {
        let compareDuration = min(keeper.duration, memberDuration)
        let frameDiff = try await threeFrameMeanDiff(
            keeperAsset: keeper.asset,
            keeperDuration: keeper.duration,
            excerptAsset: memberAsset,
            excerptDuration: compareDuration,
            offset: 0
        )
        try Task.checkCancellation()
        let framesMatch = frameDiff.map { $0 <= maximumFrameMeanDiff } ?? false

        let keeperSilent = keeper.envelope?.isSilent ?? true
        let memberSilent = memberEnvelope?.isSilent ?? true

        if keeperSilent && memberSilent {
            if framesMatch {
                return MediaVersions.Member(
                    file: member.file,
                    relation: .duplicate,
                    range: nil,
                    evidence: .framesOnly,
                    audioCorrelation: nil,
                    frameMeanDiff: frameDiff
                )
            }
            return MediaVersions.Member(
                file: member.file,
                relation: .duplicateCandidate,
                range: nil,
                evidence: .metadataOnly,
                audioCorrelation: nil,
                frameMeanDiff: frameDiff
            )
        }

        // At least one side has audible audio — both must match.
        guard !keeperSilent, !memberSilent else {
            return MediaVersions.Member(
                file: member.file,
                relation: .duplicateCandidate,
                range: nil,
                evidence: .metadataOnly,
                audioCorrelation: nil,
                frameMeanDiff: frameDiff
            )
        }

        var shazamMatched = false
        if strategy != .envelopeOnly, let keeperSignature = keeper.signature, memberDuration >= 1.0 {
            if let shazamOffset = try? await matchShazam(
                keeperSignature: keeperSignature,
                excerptAsset: memberAsset,
                keeperDuration: keeper.duration,
                excerptDuration: memberDuration
            ), abs(shazamOffset) <= 0.25 {
                shazamMatched = true
            }
        }

        var correlation: Double?
        if strategy != .shazamOnly,
           let refBins = keeper.envelope?.bins,
           let excBins = memberEnvelope?.bins {
            correlation = zeroLagCorrelation(reference: refBins, excerpt: excBins)
        }

        let audioMatch: Bool = switch strategy {
        case .auto:
            shazamMatched || (correlation.map { $0 >= minimumAudioCorrelation } ?? false)
        case .envelopeOnly:
            correlation.map { $0 >= minimumAudioCorrelation } ?? false
        case .shazamOnly:
            shazamMatched
        }

        if framesMatch && audioMatch {
            let evidence: MediaVersions.Evidence = shazamMatched ? .shazamAndFrames : .audioEnvelopeAndFrames
            return MediaVersions.Member(
                file: member.file,
                relation: .duplicate,
                range: nil,
                evidence: evidence,
                audioCorrelation: correlation,
                frameMeanDiff: frameDiff
            )
        }
        return MediaVersions.Member(
            file: member.file,
            relation: .duplicateCandidate,
            range: nil,
            evidence: .metadataOnly,
            audioCorrelation: correlation,
            frameMeanDiff: frameDiff
        )
    }

    private static func confirmTrim(
        keeper: KeeperContext,
        member: MediaVersions.Member,
        memberAsset: AVURLAsset,
        memberDuration: Double,
        memberEnvelope: AudioEnvelope?,
        strategy: Strategy
    ) async throws -> MediaVersions.Member {
        // Silent or audio-less trims stay unlocated metadata-only candidates.
        guard let refEnv = keeper.envelope, !refEnv.isSilent,
              let excEnv = memberEnvelope, !excEnv.isSilent else {
            return MediaVersions.Member(
                file: member.file,
                relation: .trimCandidate,
                range: nil,
                evidence: .metadataOnly
            )
        }

        var locatedOffset: Double?
        var usedShazam = false
        var correlation: Double?

        if strategy != .envelopeOnly, let keeperSignature = keeper.signature, memberDuration >= 1.0 {
            if let shazamOffset = try? await matchShazam(
                keeperSignature: keeperSignature,
                excerptAsset: memberAsset,
                keeperDuration: keeper.duration,
                excerptDuration: memberDuration
            ) {
                locatedOffset = shazamOffset
                usedShazam = true
            }
        }

        var envMatch: EnvelopeMatch?
        if strategy != .shazamOnly {
            envMatch = correlateEnvelopes(reference: refEnv.bins, excerpt: excEnv.bins)
            correlation = envMatch?.correlation
            if locatedOffset == nil, let envMatch, envMatch.correlation >= minimumAudioCorrelation {
                locatedOffset = envMatch.offsetSeconds
                usedShazam = false
            }
        }

        guard let rawOffset = locatedOffset, rawOffset.isFinite else {
            return MediaVersions.Member(
                file: member.file,
                relation: .trimCandidate,
                range: nil,
                evidence: .metadataOnly,
                audioCorrelation: correlation
            )
        }

        let maxStart = max(0, keeper.duration - memberDuration)
        let clampedStart = max(0, min(rawOffset, maxStart))
        let clampedEnd = min(keeper.duration, clampedStart + memberDuration)
        guard clampedEnd > clampedStart + 0.01 else {
            return MediaVersions.Member(
                file: member.file,
                relation: .trimCandidate,
                range: nil,
                evidence: .metadataOnly,
                audioCorrelation: correlation
            )
        }

        let frameDiff = try await threeFrameMeanDiff(
            keeperAsset: keeper.asset,
            keeperDuration: keeper.duration,
            excerptAsset: memberAsset,
            excerptDuration: memberDuration,
            offset: clampedStart
        )
        try Task.checkCancellation()

        if let frameDiff, frameDiff <= maximumFrameMeanDiff {
            let evidence: MediaVersions.Evidence = usedShazam ? .shazamAndFrames : .audioEnvelopeAndFrames
            return MediaVersions.Member(
                file: member.file,
                relation: .trim,
                range: MediaVersions.ConfirmedRange(start: clampedStart, end: clampedEnd),
                evidence: evidence,
                audioCorrelation: correlation,
                frameMeanDiff: frameDiff
            )
        }

        // If Shazam matched an offset that failed 3-frame verification in `.auto` mode, reuse envelope fallback.
        if strategy == .auto, usedShazam,
           let envMatch,
           envMatch.correlation >= minimumAudioCorrelation {
            let envStart = max(0, min(envMatch.offsetSeconds, maxStart))
            let envEnd = min(keeper.duration, envStart + memberDuration)
            if envEnd > envStart + 0.01, abs(envStart - clampedStart) > 0.1 {
                let envDiff = try await threeFrameMeanDiff(
                    keeperAsset: keeper.asset,
                    keeperDuration: keeper.duration,
                    excerptAsset: memberAsset,
                    excerptDuration: memberDuration,
                    offset: envStart
                )
                if let envDiff, envDiff <= maximumFrameMeanDiff {
                    return MediaVersions.Member(
                        file: member.file,
                        relation: .trim,
                        range: MediaVersions.ConfirmedRange(start: envStart, end: envEnd),
                        evidence: .audioEnvelopeAndFrames,
                        audioCorrelation: envMatch.correlation,
                        frameMeanDiff: envDiff
                    )
                }
            }
        }

        return MediaVersions.Member(
            file: member.file,
            relation: .trimCandidate,
            range: nil,
            evidence: .metadataOnly,
            audioCorrelation: correlation,
            frameMeanDiff: frameDiff
        )
    }

    // MARK: - Single-Track Audio Extraction & ShazamKit

    private static func selectPrimaryAudioTrack(in asset: AVAsset) async throws -> AVAssetTrack? {
        let selection = try await AudioTrackSelection.select(in: asset)
        switch selection.decision {
        case .selected:
            return selection.track
        case .ambiguous(let candidates, _):
            // Never mix spatial + stereo tracks: prefer an enabled non-spatial mono/stereo candidate first.
            guard let chosen = candidates.first(where: { $0.isNonSpatialMonoOrStereo && $0.isEnabled })
                ?? candidates.first(where: \.isNonSpatialMonoOrStereo) else { return nil }
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            return tracks.first { $0.trackID == chosen.trackID }
        case .noAudio, .invalidPreferredTrack:
            return nil
        }
    }

    private static func extractEnvelope(asset: AVAsset) async throws -> AudioEnvelope {
        try Task.checkCancellation()
        guard let track = try await selectPrimaryAudioTrack(in: asset) else {
            return AudioEnvelope(bins: [], hasAudioTrack: false, rms: 0)
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: envelopeSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return AudioEnvelope(bins: [], hasAudioTrack: true, rms: 0)
        }
        reader.add(output)
        guard reader.startReading() else {
            return AudioEnvelope(bins: [], hasAudioTrack: true, rms: 0)
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        let samplesPerBin = max(1, Int((envelopeSampleRate * envelopeBinDuration).rounded()))
        var bins: [Float] = []
        var binSumSq: Double = 0
        var binCount = 0
        var totalSumSq: Double = 0
        var totalSamples = 0
        var scratch: [Float] = []

        func accumulate(_ floats: UnsafePointer<Float>, count floatCount: Int) {
            var index = 0
            while index < floatCount {
                let needed = samplesPerBin - binCount
                let take = min(needed, floatCount - index)
                var chunkSumSq: Float = 0
                vDSP_svesq(floats.advanced(by: index), 1, &chunkSumSq, vDSP_Length(take))
                if chunkSumSq.isFinite {
                    binSumSq += Double(chunkSumSq)
                    totalSumSq += Double(chunkSumSq)
                }
                binCount += take
                totalSamples += take
                index += take
                if binCount == samplesPerBin {
                    bins.append(Float(sqrt(max(0, binSumSq / Double(samplesPerBin)))))
                    binSumSq = 0
                    binCount = 0
                }
            }
        }

        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sampleBuffer) }
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var lengthAtOffset = 0
            var totalLength = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(
                block,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &pointer
            ) == kCMBlockBufferNoErr, totalLength >= MemoryLayout<Float>.size else { continue }

            let floatCount = totalLength / MemoryLayout<Float>.size
            if let pointer,
               lengthAtOffset == totalLength,
               UInt(bitPattern: pointer) % UInt(MemoryLayout<Float>.alignment) == 0 {
                pointer.withMemoryRebound(to: Float.self, capacity: floatCount) { floats in
                    accumulate(floats, count: floatCount)
                }
            } else {
                let requiredFloats = (totalLength + MemoryLayout<Float>.size - 1) / MemoryLayout<Float>.size
                if scratch.count < requiredFloats {
                    scratch = [Float](repeating: 0, count: requiredFloats)
                }
                let copyStatus = scratch.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: totalLength, destination: base)
                }
                guard copyStatus == kCMBlockBufferNoErr else { continue }
                scratch.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    accumulate(base, count: floatCount)
                }
            }
        }

        if binCount >= samplesPerBin / 2 {
            bins.append(Float(sqrt(max(0, binSumSq / Double(binCount)))))
        }
        let overallRMS = totalSamples > 0 ? Float(sqrt(max(0, totalSumSq / Double(totalSamples)))) : 0
        return AudioEnvelope(bins: bins, hasAudioTrack: true, rms: overallRMS)
    }

    private static func generateSingleTrackSignature(
        asset: AVAsset,
        maxSeconds: Double,
        minSeconds: Double = 1.0
    ) async throws -> SHSignature? {
        try Task.checkCancellation()
        guard let track = try await selectPrimaryAudioTrack(in: asset) else { return nil }
        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: shazamSampleRate,
            channels: 1,
            interleaved: false
        ) else { return nil }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: shazamSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { if reader.status == .reading { reader.cancelReading() } }

        let generator = SHSignatureGenerator()
        let maxFrames = Int((maxSeconds * shazamSampleRate).rounded(.down))
        var appendedFrames = 0
        var scratch: [Float] = []

        while reader.status == .reading, appendedFrames < maxFrames {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sampleBuffer) }
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var lengthAtOffset = 0
            var totalLength = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(
                block,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &pointer
            ) == kCMBlockBufferNoErr, totalLength >= MemoryLayout<Float>.size else { continue }

            let available = totalLength / MemoryLayout<Float>.size
            let count = min(available, maxFrames - appendedFrames)
            guard count > 0,
                  let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(count)),
                  let dest = pcmBuffer.floatChannelData?[0] else { continue }
            pcmBuffer.frameLength = AVAudioFrameCount(count)
            if let pointer,
               lengthAtOffset == totalLength,
               UInt(bitPattern: pointer) % UInt(MemoryLayout<Float>.alignment) == 0 {
                pointer.withMemoryRebound(to: Float.self, capacity: available) { src in
                    dest.update(from: src, count: count)
                }
            } else {
                let requiredFloats = (totalLength + MemoryLayout<Float>.size - 1) / MemoryLayout<Float>.size
                if scratch.count < requiredFloats {
                    scratch = [Float](repeating: 0, count: requiredFloats)
                }
                let copyStatus = scratch.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: totalLength, destination: base)
                }
                guard copyStatus == kCMBlockBufferNoErr else { continue }
                scratch.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    dest.update(from: base, count: count)
                }
            }
            try generator.append(pcmBuffer, at: nil)
            appendedFrames += count
        }

        // ShazamKit needs at least `minSeconds` of audio to produce a matchable signature.
        guard Double(appendedFrames) / shazamSampleRate >= minSeconds else { return nil }
        return generator.signature()
    }

    private static func matchShazam(
        keeperSignature: SHSignature,
        excerptAsset: AVAsset,
        keeperDuration: Double,
        excerptDuration: Double
    ) async throws -> Double? {
        try Task.checkCancellation()
        let catalog = SHCustomCatalog()
        let minDur = catalog.minimumQuerySignatureDuration
        let maxDur = catalog.maximumQuerySignatureDuration
        guard minDur.isFinite, maxDur.isFinite, minDur > 0, maxDur >= minDur else { return nil }
        guard excerptDuration >= minDur else { return nil }

        let queryCeiling = max(minDur, maxDur - 0.1)
        let targetSeconds = min(excerptDuration, queryCeiling)
        guard targetSeconds >= minDur else { return nil }

        guard let excerptSignature = try await generateSingleTrackSignature(
            asset: excerptAsset,
            maxSeconds: targetSeconds,
            minSeconds: minDur
        ) else { return nil }
        try Task.checkCancellation()

        try catalog.addReferenceSignature(keeperSignature, representing: [SHMediaItem(properties: [.title: "Keeper"])])
        let session = SHSession(catalog: catalog)
        switch await session.result(from: excerptSignature) {
        case .match(let match):
            guard let offset = match.mediaItems.first?.matchOffset, offset.isFinite else { return nil }
            let upperBound = max(0, keeperDuration - excerptDuration) + 0.5
            guard offset >= -0.1, offset <= upperBound else { return nil }
            return max(0, min(offset, max(0, keeperDuration - excerptDuration)))
        case .noMatch, .error:
            return nil
        }
    }

    // MARK: - 3-Frame Visual Confirmation

    private static func threeFrameMeanDiff(
        keeperAsset: AVAsset,
        keeperDuration: Double,
        excerptAsset: AVAsset,
        excerptDuration: Double,
        offset: Double
    ) async throws -> Double? {
        try Task.checkCancellation()
        let keeperGen = makeImageGenerator(for: keeperAsset)
        let excerptGen = makeImageGenerator(for: excerptAsset)
        defer {
            keeperGen.cancelAllCGImageGeneration()
            excerptGen.cancelAllCGImageGeneration()
        }

        let fractions: [Double] = [0.20, 0.50, 0.80]
        var totalDiff = 0.0

        for fraction in fractions {
            try Task.checkCancellation()
            let excTime = max(0, min(excerptDuration * fraction, max(0, excerptDuration - 0.01)))
            let keepTime = max(0, min(offset + excTime, max(0, keeperDuration - 0.01)))

            guard let excImage = await copyFrame(from: excerptGen, at: excTime),
                  let keepImage = await copyFrame(from: keeperGen, at: keepTime),
                  let diff = meanAbsoluteRGBDiff(keepImage, excImage) else {
                return nil
            }
            totalDiff += diff
        }

        return totalDiff / Double(fractions.count)
    }

    private static func makeImageGenerator(for asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 64, height: 36)
        let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        return generator
    }

    private static func copyFrame(from generator: AVAssetImageGenerator, at seconds: Double) async -> CGImage? {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }

    private static func meanAbsoluteRGBDiff(_ first: CGImage, _ second: CGImage) -> Double? {
        let width = 64
        let height = 36
        guard let a = renderRGB8(first, width: width, height: height),
              let b = renderRGB8(second, width: width, height: height) else { return nil }
        var sum: Int = 0
        let pixelCount = width * height
        for pixel in 0..<pixelCount {
            let base = pixel * 4
            sum += abs(Int(a[base]) - Int(b[base]))
            sum += abs(Int(a[base + 1]) - Int(b[base + 1]))
            sum += abs(Int(a[base + 2]) - Int(b[base + 2]))
        }
        return Double(sum) / Double(pixelCount * 3)
    }

    private static func renderRGB8(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? bytes : nil
    }

    // MARK: - Asset & Deadline Helpers

    private static func makeAsset(url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
    }

    private static func loadDurationSeconds(_ asset: AVAsset) async throws -> Double {
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 else { return 0 }
        return duration.seconds
    }

    private static func withDeadline<Value: Sendable>(
        _ timeout: Duration,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let timeoutError = LuttyError.message("Version confirmation timed out.")
        guard clock.now < deadline else { throw timeoutError }

        let (results, continuation) = AsyncThrowingStream<Value, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task.detached(priority: .utility) {
            defer { continuation.finish() }
            guard !Task.isCancelled, clock.now < deadline else { return }
            do {
                let value = try await operation()
                guard !Task.isCancelled, clock.now < deadline else { return }
                continuation.yield(value)
            } catch {
                guard !Task.isCancelled, clock.now < deadline else { return }
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            try await clock.sleep(until: deadline)
            worker.cancel()
            continuation.finish()
        }
        defer {
            continuation.finish()
            worker.cancel()
            timer.cancel()
        }

        let value = try await withTaskCancellationHandler {
            var iterator = results.makeAsyncIterator()
            return try await iterator.next()
        } onCancel: {
            worker.cancel()
            timer.cancel()
            continuation.finish()
        }
        try Task.checkCancellation()
        guard let value else { throw timeoutError }
        return value
    }

    // MARK: - AnalysisCache Integration

    private struct CacheParameters: Encodable {
        let member: SourceFingerprint
        let candidateRelation: String
        let strategy: String
    }

    private struct CachedOutcome: Codable {
        let relation: MediaVersions.Relation
        let range: MediaVersions.ConfirmedRange?
        let evidence: MediaVersions.Evidence?
        let audioCorrelation: Double?
        let frameMeanDiff: Double?
    }

    private static func normalizedCandidateRelation(_ relation: MediaVersions.Relation) -> String {
        switch relation {
        case .duplicateCandidate, .duplicate:
            MediaVersions.Relation.duplicateCandidate.rawValue
        case .trimCandidate, .trim:
            MediaVersions.Relation.trimCandidate.rawValue
        }
    }

    private static func cacheKey(
        keeperURL: URL,
        memberURL: URL,
        candidateRelation: MediaVersions.Relation,
        strategy: Strategy
    ) -> (keeper: SourceFingerprint, member: SourceFingerprint, key: AnalysisCacheKey)? {
        guard let keeperFP = SourceFingerprint(keeperURL),
              let memberFP = SourceFingerprint(memberURL),
              let key = try? AnalysisCacheKey(
                source: keeperFP,
                featureID: cacheFeatureID,
                modelID: cacheModelID,
                modelVersion: cacheModelVersion,
                parameters: CacheParameters(
                    member: memberFP,
                    candidateRelation: normalizedCandidateRelation(candidateRelation),
                    strategy: strategy.rawValue
                ),
                schemaVersion: cacheSchemaVersion
              ) else { return nil }
        return (keeperFP, memberFP, key)
    }

    private static func readCachedMember(
        keeperURL: URL,
        member: MediaVersions.Member,
        strategy: Strategy,
        cache: AnalysisCache?
    ) -> MediaVersions.Member? {
        guard let cache,
              let lookup = cacheKey(
                keeperURL: keeperURL,
                memberURL: member.url,
                candidateRelation: member.relation,
                strategy: strategy
              ),
              let snapshot = try? cache.get([lookup.key]),
              let data = snapshot.hits[lookup.key],
              let decoded = try? JSONDecoder().decode(CachedOutcome.self, from: data) else {
            return nil
        }
        return MediaVersions.Member(
            file: member.file,
            relation: decoded.relation,
            range: decoded.range,
            evidence: decoded.evidence,
            audioCorrelation: decoded.audioCorrelation,
            frameMeanDiff: decoded.frameMeanDiff
        )
    }

    private static func writeCachedMember(
        _ confirmed: MediaVersions.Member,
        keeperURL: URL,
        originalRelation: MediaVersions.Relation,
        strategy: Strategy,
        cache: AnalysisCache?
    ) {
        guard let cache,
              let lookup = cacheKey(
                keeperURL: keeperURL,
                memberURL: confirmed.url,
                candidateRelation: originalRelation,
                strategy: strategy
              ),
              SourceFingerprint(keeperURL) == lookup.keeper,
              SourceFingerprint(confirmed.url) == lookup.member else { return }
        let outcome = CachedOutcome(
            relation: confirmed.relation,
            range: confirmed.range,
            evidence: confirmed.evidence,
            audioCorrelation: confirmed.audioCorrelation,
            frameMeanDiff: confirmed.frameMeanDiff
        )
        guard let data = try? JSONEncoder().encode(outcome) else { return }
        try? cache.put(data, for: lookup.key)
    }
}
