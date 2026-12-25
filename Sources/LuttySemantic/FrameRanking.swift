import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime
import os

public extension FrameRanking {
    /// Selects and ranks smart candidate frames inside `target` (in source seconds) using
    /// bounded coarse-to-fine analysis over `timeline`, Apple Vision/Cull quality metrics,
    /// container-agnostic transition detection, visual diversity, and optional local OpenCLIP,
    /// reference-still, or favourite-still matching.
    ///
    /// - Returns: Ranked source timestamps sorted in ascending chronological order.
    static func rank(
        source: URL,
        timeline: VideoFrameTimeline,
        grade: Grade,
        target: FrameTarget,
        options: FrameOptions
    ) async throws -> [RankedTime] {
        try await rank(
            source: source,
            timeline: timeline,
            grade: grade,
            target: target,
            options: options,
            cache: AnalysisCache.shared,
            semanticModel: nil
        )
    }
}

package extension FrameRanking {
    /// Internal test-injectable entry point allowing isolated `AnalysisCache` and optional `SemanticModel`.
    static func rank(
        source: URL,
        timeline: VideoFrameTimeline,
        grade: Grade,
        target: FrameTarget,
        options: FrameOptions,
        cache: AnalysisCache?,
        semanticModel: SemanticModel?
    ) async throws -> [RankedTime] {
        try Task.checkCancellation()

        let mode = try FrameRankPickMode.parse(options.pick)
        let weights = try FrameRankWeights.resolve(for: mode, overrides: options.weights)
        guard options.count >= 0 else {
            throw LuttyError.message("Frame count must be non-negative.")
        }
        guard options.limit > 0 else {
            throw LuttyError.message("Candidate limit must be positive.")
        }
        if options.count == 0 && mode != .perShot {
            return []
        }

        let resolvedRange = try FrameRankAnalysis.resolveRange(target: target, duration: await timeline.duration)
        guard !resolvedRange.isEmpty else {
            return []
        }

        // Validate mode-specific inputs and optional local OpenCLIP encoder (zero automatic downloads).
        let trimmedVisual = options.visual?.trimmingCharacters(in: .whitespacesAndNewlines)
        let visualQuery = (trimmedVisual?.isEmpty == false) ? trimmedVisual : nil

        let candidateModel: SemanticModel?
        if let injected = semanticModel {
            candidateModel = injected.isAvailable ? injected : nil
        } else if visualQuery != nil || mode == .visual || mode == .personal {
            candidateModel = SemanticModel.fromEnvironment()
        } else {
            candidateModel = nil
        }

        if mode == .visual && visualQuery == nil && options.reference == nil {
            throw LuttyError.message(
                "Visual pick mode requires a visual text query (--visual) or a reference image (--reference)."
            )
        }
        if mode == .reference && options.reference == nil {
            throw LuttyError.message("Reference pick mode requires a reference image (--reference).")
        }
        if mode == .personal && options.favourites.isEmpty {
            throw LuttyError.message("Personal pick mode requires at least one favourite still (--favourites).")
        }
        let localQuery = candidateModel == nil ? visualQuery.map(FrameVisualQuery.init) : nil

        try Task.checkCancellation()

        // Embed optional text query, reference still, and favourite stills before decoding video frames.
        var textQueryEmbedding: [Float]?
        if let visualQuery, let model = candidateModel {
            textQueryEmbedding = try await model.embedQuery(visualQuery)
            try Task.checkCancellation()
        }

        var referenceProfile: FrameRankReferenceProfile?
        if let referenceURL = options.reference {
            referenceProfile = try await FrameRankAnalysis.loadReferenceProfile(
                from: referenceURL,
                semanticModel: candidateModel
            )
            try Task.checkCancellation()
        }

        var personalProfile: FrameRankPersonalProfile?
        if !options.favourites.isEmpty {
            personalProfile = try await FrameRankAnalysis.loadPersonalProfile(
                from: options.favourites,
                semanticModel: candidateModel
            )
            try Task.checkCancellation()
        }

        let needsFrameCLIP = textQueryEmbedding != nil
            || referenceProfile?.clipEmbedding != nil
            || !(personalProfile?.clipEmbeddings.isEmpty ?? true)
        let frameCLIPModel: SemanticModel? = needsFrameCLIP ? candidateModel : nil

        // Persistent movie-wide cache is active for unedited source-clock analysis.
        let standardizedSource = source.standardizedFileURL
        let fingerprint: SourceFingerprint? = options.edited ? nil : SourceFingerprint(standardizedSource)
        let rankCache = FrameRankCache(cache: options.edited || localQuery != nil ? nil : cache)
        let fps = await timeline.fps
        let dedupeTol = FrameRankCache.timestampTolerance

        let overlappingBuckets = FrameRankCache.bucketRange(start: resolvedRange.start, end: resolvedRange.end)
        var loadedBuckets: FrameRankCache.LoadedBuckets
        if let fingerprint, rankCache.isEnabled {
            loadedBuckets = try rankCache.loadBuckets(
                fingerprint: fingerprint,
                inputProfile: grade.input,
                longEdge: FrameRankAnalysis.analysisLongEdge,
                bucketIndices: overlappingBuckets
            )
        } else {
            loadedBuckets = FrameRankCache.LoadedBuckets(generation: nil, buckets: [:])
        }
        var dirtyBucketIndices: Set<Int> = []

        // Stage 1: Bounded coarse sparse pass (canonical grid-aligned on long spans for cache reuse).
        let maxBudget = min(options.limit, FrameRankAnalysis.maxCandidateHardCap)
        let plan = FrameRankAnalysis.makeCoarsePlan(
            rangeStart: resolvedRange.start,
            rangeEnd: resolvedRange.end,
            fps: fps,
            maxBudget: maxBudget
        )
        let map = options.edited && grade.timeline.changesPlayback
            ? try await timeline.frameMap(for: grade.timeline) : nil
        // Allocate the coarse budget over surviving footage, including very short kept sections.
        var requests = plan.coarseTimes
        if let map, !resolvedRange.isPoint {
            let spans = map.segments.compactMap { segment -> Range<Double>? in
                let lo = max(segment.sourceStart, resolvedRange.start)
                let hi = min(segment.sourceEnd, resolvedRange.end)
                return !segment.isGap && lo < hi ? lo..<hi : nil
            }
            let total = spans.reduce(0.0) { $0 + ($1.upperBound - $1.lowerBound) }
            let step = total / Double(max(1, requests.count))
            requests = requests.indices.compactMap { index in
                var offset = (Double(index) + 0.5) * step
                for span in spans {
                    let width = span.upperBound - span.lowerBound
                    if offset < width { return span.lowerBound + offset }
                    offset -= width
                }
                return nil
            }
        }
        @Sendable func visible(_ seconds: Double) async throws -> Bool {
            guard let map else { return true }
            let pts = try await timeline.steppedTimestamp(from: seconds, by: 0)
            let times = map.editedTimes(forSourceTime: pts)
            guard times.count == 1, let time = times.first, time < map.editedDuration,
                  map.activeTransition(atEditedTime: time) == nil else { return false }
            if grade.timeline.hasRetimeEdits {
                guard let tick = try await timeline.resolvedTick(at: time.seconds, map: map),
                      map.activeTransition(atEditedTime: tick.time) == nil else { return false }
                return tick.source == pts
            }
            return true
        }
        let coarseSnapped = try await FrameRankAnalysis.snapUniqueTimestamps(
            requests,
            rangeStart: resolvedRange.start,
            rangeEnd: resolvedRange.end,
            isPoint: resolvedRange.isPoint,
            timeline: timeline
        )
        guard !coarseSnapped.isEmpty else {
            return []
        }

        let engine = GradeEngine()
        var drawn = grade
        if options.edited {
            drawn.pictureReplacementSession = try await PictureReplacementRenderer.openForExport(of: grade, clipURL: source)
        }
        let drawnGrade = drawn
        var analyzed: [(sample: FrameRankSample, clipEmbedding: [Float]?)] = []
        analyzed.reserveCapacity(min(maxBudget, coarseSnapped.count + plan.fineBudget))

        /// Adds the frames at `times`, in order. Decoding runs ahead and up to three frames are measured at once.
        /// What was found in earlier frames decides whether a frame counts, so that is checked in order.
        func analyze(_ times: [Double]) async throws {
            let knownTimes = analyzed.map(\.sample.time)
            let next = OSAllocatedUnfairLock(initialState: times.filter { t in
                !knownTimes.contains { abs($0 - t) <= dedupeTol }
            }[...])
            let knownBuckets = loadedBuckets.buckets
            let needsImage = frameCLIPModel != nil
            try await withOrderedAnalysis(limit: 3) { () -> RankCandidate? in
                while let t = next.withLock({ $0.popFirst() }) {
                    try Task.checkCancellation()
                    do {
                        guard try await visible(t) else { continue }
                        let cached = knownBuckets[FrameRankCache.bucketIndex(for: t)].flatMap { bucket in
                            FrameRankCache.findCachedSample(near: t, in: bucket, tolerance: dedupeTol)
                        }
                        if let cached, !needsImage, localQuery == nil {
                            return RankCandidate(time: t, cached: cached, decoded: nil)
                        }
                        let decoded = try await FrameRankAnalysis.decodeFrame(at: t, timeline: timeline, grade: drawnGrade, map: map)
                        return RankCandidate(time: t, cached: cached, decoded: .success(decoded))
                    } catch {
                        try Task.checkCancellation()
                        return RankCandidate(time: t, cached: nil, decoded: .failure(error))
                    }
                }
                return nil
            } analyse: { (candidate: RankCandidate) -> MeasuredCandidate in
                let measured: Result<MeasuredCandidate.Frame?, any Error> = Result {
                    guard let decoded = try candidate.decoded?.get() else {
                        return candidate.cached.map { MeasuredCandidate.Frame(sample: $0, image: nil) }
                    }
                    return try FrameRankAnalysis.measureFrame(
                        decoded, grade: drawnGrade, edited: options.edited, engine: engine, keepsImage: needsImage,
                        localQuery: localQuery, existingCached: candidate.cached
                    ).map { MeasuredCandidate.Frame(sample: $0.sample, image: $0.cgImageForCLIP) }
                }
                return MeasuredCandidate(time: candidate.time, cached: candidate.cached, frame: measured)
            } consume: { candidate in
                let t = candidate.time
                if analyzed.count >= maxBudget { return false }
                try Task.checkCancellation()
                guard !analyzed.contains(where: { abs($0.sample.time - t) <= dedupeTol }) else {
                    return true
                }

                let bucketIdx = FrameRankCache.bucketIndex(for: t)
                let cachedHit = loadedBuckets.buckets[bucketIdx].flatMap { bucket in
                    FrameRankCache.findCachedSample(near: t, in: bucket, tolerance: dedupeTol)
                }
                let measured = try candidate.frame.get()
                let result: (sample: FrameRankSample, clipEmbedding: [Float]?)?
                if cachedHit?.time != candidate.cached?.time {
                    // An earlier frame of this run was stored close enough to stand in for this one.
                    result = try await FrameRankAnalysis.analyzeFrame(
                        at: t, timeline: timeline, grade: drawnGrade, edited: options.edited, engine: engine,
                        semanticModel: frameCLIPModel, localQuery: localQuery, existingCached: cachedHit, map: map
                    )
                } else if let measured {
                    var clipEmbedding: [Float]?
                    if let frameCLIPModel, let image = measured.image {
                        clipEmbedding = try await frameCLIPModel.embed(image: image)
                    }
                    result = (measured.sample, clipEmbedding)
                } else {
                    result = nil
                }
                guard let result else { return true }

                if !analyzed.contains(where: { abs($0.sample.time - result.sample.time) <= dedupeTol }) {
                    analyzed.append((result.sample, result.clipEmbedding))
                }

                if cachedHit == nil, fingerprint != nil, rankCache.isEnabled {
                    let actualBucket = FrameRankCache.bucketIndex(for: result.sample.time)
                    var list = loadedBuckets.buckets[actualBucket] ?? []
                    FrameRankCache.insert(result.sample, into: &list)
                    loadedBuckets.buckets[actualBucket] = list
                    dirtyBucketIndices.insert(actualBucket)
                }
                return true
            }
        }

        try await analyze(coarseSnapped)

        flushDirtyBuckets(
            dirtyIndices: &dirtyBucketIndices,
            loadedBuckets: loadedBuckets,
            rankCache: rankCache,
            source: standardizedSource,
            fingerprint: fingerprint,
            inputProfile: grade.input
        )
        try Task.checkCancellation()

        // Stage 2: Bounded fine local refinement around top coarse peaks / shot representatives.
        let remainingBudget = min(plan.fineBudget, max(0, maxBudget - analyzed.count))
        if remainingBudget > 0 && analyzed.count >= 2 && !resolvedRange.isPoint {
            analyzed.sort { $0.sample.time < $1.sample.time }
            let coarseContext = FrameRankContext(
                mode: mode,
                weights: weights,
                targetTime: resolvedRange.anchor,
                rangeStart: resolvedRange.start,
                rangeEnd: resolvedRange.end,
                desiredCount: options.count,
                sigma: options.sigma,
                textQueryEmbedding: textQueryEmbedding,
                candidateClipEmbeddings: analyzed.map(\.clipEmbedding),
                reference: referenceProfile,
                personal: personalProfile
            )
            let anchorCap = min(
                max(options.count > 0 ? options.count * 2 : 8, 6),
                max(1, remainingBudget / 2)
            )
            let anchorTimes = FrameRankScoring.preliminaryAnchorTimes(
                samples: analyzed.map(\.sample),
                context: coarseContext,
                maxAnchors: anchorCap
            )
            let fineRequested = FrameRankAnalysis.makeFineProbeTimes(
                anchorTimes: anchorTimes,
                existingTimes: analyzed.map(\.sample.time),
                rangeStart: resolvedRange.start,
                rangeEnd: resolvedRange.end,
                coarseStep: plan.coarseStep,
                fps: fps,
                maxAdditional: remainingBudget
            )
            let fineSnapped = try await FrameRankAnalysis.snapUniqueTimestamps(
                fineRequested,
                rangeStart: resolvedRange.start,
                rangeEnd: resolvedRange.end,
                isPoint: false,
                timeline: timeline
            )
            try await analyze(fineSnapped)
            flushDirtyBuckets(
                dirtyIndices: &dirtyBucketIndices,
                loadedBuckets: loadedBuckets,
                rankCache: rankCache,
                source: standardizedSource,
                fingerprint: fingerprint,
                inputProfile: grade.input
            )
        }

        try Task.checkCancellation()
        guard !analyzed.isEmpty else {
            return []
        }

        analyzed.sort { $0.sample.time < $1.sample.time }
        if localQuery != nil && options.reference == nil {
            analyzed.removeAll { ($0.sample.localScore ?? 0) <= 0 }
        }
        let finalContext = FrameRankContext(
            mode: mode,
            weights: weights,
            targetTime: resolvedRange.anchor,
            rangeStart: resolvedRange.start,
            rangeEnd: resolvedRange.end,
            desiredCount: options.count,
            sigma: options.sigma,
            textQueryEmbedding: textQueryEmbedding,
            candidateClipEmbeddings: analyzed.map(\.clipEmbedding),
            reference: referenceProfile,
            personal: personalProfile
        )
        return FrameRankScoring.select(
            samples: analyzed.map(\.sample),
            context: finalContext
        )
    }

    /// A frame time on its way through `rank`, with the stored sample near it if there was one.
    private struct RankCandidate: Sendable {
        let time: Double
        let cached: FrameRankSample?
        /// Nil when `cached` is all that is needed.
        let decoded: Result<FrameRankAnalysis.DecodedFrame, any Error>?
    }

    private struct MeasuredCandidate: Sendable {
        struct Frame: @unchecked Sendable {
            let sample: FrameRankSample
            let image: CGImage?
        }

        let time: Double
        let cached: FrameRankSample?
        let frame: Result<Frame?, any Error>
    }

    private static func flushDirtyBuckets(
        dirtyIndices: inout Set<Int>,
        loadedBuckets: FrameRankCache.LoadedBuckets,
        rankCache: FrameRankCache,
        source: URL,
        fingerprint: SourceFingerprint?,
        inputProfile: InputProfile
    ) {
        guard let fingerprint, rankCache.isEnabled, !dirtyIndices.isEmpty, !Task.isCancelled else {
            return
        }
        var toWrite: [Int: [FrameRankSample]] = [:]
        toWrite.reserveCapacity(dirtyIndices.count)
        for idx in dirtyIndices {
            if let list = loadedBuckets.buckets[idx] {
                toWrite[idx] = list
            }
        }
        rankCache.saveBuckets(
            toWrite,
            source: source,
            fingerprint: fingerprint,
            inputProfile: inputProfile,
            longEdge: FrameRankAnalysis.analysisLongEdge,
            generation: loadedBuckets.generation
        )
        dirtyIndices.removeAll(keepingCapacity: true)
    }
}
