import CoreGraphics
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// Pure, deterministic smart frame scoring, diversity selection (MMR), per-shot/storyboard selection,
/// and human-readable score reason generation. Performs no I/O, decoding, or Vision calls.
package enum FrameRankScoring {
    private struct EvaluatedCandidates {
        let samples: [FrameRankSample]
        let vectors: [[Float]?]
        let pairwiseFPMatrix: [Float]?
        let shotAnalysis: FrameRankShotAnalysis
        let quality: [Double]
        let relevance: [Double]
        let proximity: [Double]
        let baseScore: [Double]
        let reactionDelta: [Double]
        let textSim: [Double?]
        let refSim: [Double?]
        let personalSim: [Double?]
        let hasFace: [Bool]
    }

    // MARK: - Public Package Entry Points

    /// Evaluates `samples` (which must be sorted ascending by `time`), selects picks according to
    /// `context.mode` and `context.weights`, and returns `[RankedTime]` sorted in chronological order.
    package static func select(
        samples: [FrameRankSample],
        context: FrameRankContext
    ) -> [RankedTime] {
        guard !samples.isEmpty else { return [] }
        if context.desiredCount <= 0 && context.mode != .perShot {
            return []
        }

        let eval = evaluate(samples: samples, context: context)
        let selected: [(index: Int, diversityScore: Double, isShotRep: Bool, isBeatRep: Bool)]

        switch context.mode {
        case .perShot:
            selected = selectPerShot(eval: eval, context: context)
        case .storyboard:
            selected = selectStoryboard(eval: eval, context: context)
        case .best, .diverse, .portrait, .cinematic, .reaction, .visual, .reference, .personal:
            let count = min(max(0, context.desiredCount), samples.count)
            selected = selectMMR(
                candidateIndices: Array(0..<samples.count),
                targetCount: count,
                eval: eval,
                diversityWeight: context.weights.diversity
            ).map { ($0.index, $0.diversityScore, false, false) }
        }

        var results: [RankedTime] = []
        results.reserveCapacity(selected.count)
        let w = context.weights
        for item in selected {
            let i = item.index
            let rawScore = w.quality * eval.quality[i]
                + w.relevance * eval.relevance[i]
                + w.proximity * eval.proximity[i]
                + w.diversity * item.diversityScore
            let finalScore = clamp01(rawScore)
            let reasons = buildReasons(
                index: i,
                eval: eval,
                context: context,
                diversityScore: item.diversityScore,
                isShotRep: item.isShotRep,
                isBeatRep: item.isBeatRep
            )
            results.append(RankedTime(
                time: eval.samples[i].time,
                score: finalScore,
                reasons: reasons
            ))
        }

        results.sort { lhs, rhs in
            if lhs.time != rhs.time { return lhs.time < rhs.time }
            return lhs.score > rhs.score
        }
        return results
    }

    /// Selects up to `maxAnchors` diverse, high-potential coarse timestamps to refine in Stage 2.
    package static func preliminaryAnchorTimes(
        samples: [FrameRankSample],
        context: FrameRankContext,
        maxAnchors: Int
    ) -> [Double] {
        guard maxAnchors > 0, !samples.isEmpty else { return [] }
        let eval = evaluate(samples: samples, context: context)
        let count = min(maxAnchors, samples.count)

        if context.mode == .perShot {
            let reps = bestIndexPerShot(eval: eval)
            let picked = selectMMR(
                candidateIndices: reps,
                targetCount: min(count, reps.count),
                eval: eval,
                diversityWeight: max(0.20, context.weights.diversity)
            )
            return picked.map { eval.samples[$0.index].time }.sorted()
        }

        // Blend base score with moderate diversity so refinement explores multiple distinct peaks.
        let refineDiversity = max(0.25, min(0.55, context.weights.diversity + 0.15))
        let picked = selectMMR(
            candidateIndices: Array(0..<samples.count),
            targetCount: count,
            eval: eval,
            diversityWeight: refineDiversity
        )
        return picked.map { eval.samples[$0.index].time }.sorted()
    }

    // MARK: - Candidate Evaluation

    private static func evaluate(
        samples: [FrameRankSample],
        context: FrameRankContext
    ) -> EvaluatedCandidates {
        let n = samples.count
        let vectors: [[Float]?] = samples.map { sample in
            sample.cull.featurePrintData.flatMap(CullGrouper.decodeFeaturePrintVector)
        }
        let pairwiseFPMatrix = buildPairwiseFPMatrix(vectors: vectors)
        let shotAnalysis = FrameRankAnalysis.detectShotsAndTransitions(
            samples: samples,
            featureVectors: vectors
        )

        // Precompute optional CLIP text similarities (normalized cleanly when batch has spread).
        var textSim = computeTextSimilarities(
            query: context.textQueryEmbedding,
            candidates: context.candidateClipEmbeddings,
            count: n
        )

        for i in samples.indices {
            if let score = samples[i].localScore { textSim[i] = score }
        }
        var refSim = [Double?](repeating: nil, count: n)
        var personalSim = [Double?](repeating: nil, count: n)
        var quality = [Double](repeating: 0, count: n)
        var relevance = [Double](repeating: 0, count: n)
        var proximity = [Double](repeating: 0, count: n)
        var reactionDelta = [Double](repeating: 0, count: n)
        var hasFace = [Bool](repeating: false, count: n)

        // Shot centroids for storyboard representativeness.
        let shotCentroids = computeShotCentroids(
            shots: shotAnalysis.shots,
            vectors: vectors
        )

        // Global average visual distance for `diverse` mode relevance.
        let globalDistinctiveness: [Double] = context.mode == .diverse
            ? computeGlobalDistinctiveness(samples: samples, vectors: vectors, pairwiseFPMatrix: pairwiseFPMatrix)
            : [Double](repeating: 0, count: n)

        for i in 0..<n {
            let sample = samples[i]
            let penalty = shotAnalysis.transitionPenalties[i]
            hasFace[i] = !sample.cull.faces.isEmpty

            quality[i] = qualityScore(for: sample, transitionPenalty: penalty)
            proximity[i] = proximityScore(
                time: sample.time,
                targetTime: context.targetTime,
                rangeStart: context.rangeStart,
                rangeEnd: context.rangeEnd,
                sigma: context.sigma
            )

            let candidateClip = i < context.candidateClipEmbeddings.count ? context.candidateClipEmbeddings[i] : nil
            if let reference = context.reference {
                refSim[i] = referenceSimilarity(
                    sample: sample,
                    sampleFP: vectors[i],
                    sampleClip: candidateClip,
                    reference: reference
                )
            }
            if let personal = context.personal {
                personalSim[i] = personalAffinity(
                    sample: sample,
                    sampleFP: vectors[i],
                    sampleClip: candidateClip,
                    personal: personal
                )
            }

            let reaction = computeReactionScore(
                index: i,
                samples: samples,
                vectors: vectors,
                shotAnalysis: shotAnalysis
            )
            reactionDelta[i] = reaction.changePeak

            let modeRel: Double
            switch context.mode {
            case .best:
                modeRel = bestRelevance(sample: sample, transitionPenalty: penalty)
            case .diverse:
                modeRel = clamp01(
                    0.55 * globalDistinctiveness[i]
                        + 0.25 * Double(sample.visual.compositionScore)
                        + 0.20 * Double(sample.cull.sharpnessScore)
                )
            case .perShot:
                modeRel = clamp01(
                    0.50 * (1.0 - penalty)
                        + 0.30 * Double(sample.visual.compositionScore)
                        + 0.20 * Double(sample.cull.sharpnessScore)
                )
            case .portrait:
                modeRel = portraitRelevance(sample: sample)
            case .cinematic:
                modeRel = cinematicRelevance(sample: sample, transitionPenalty: penalty)
            case .reaction:
                modeRel = reaction.score
            case .storyboard:
                let shotID = shotAnalysis.shotIDBySample[i]
                let repScore = shotRepresentativeness(
                    index: i,
                    sample: sample,
                    sampleFP: vectors[i],
                    centroid: shotCentroids[shotID]
                )
                modeRel = clamp01(
                    0.45 * repScore
                        + 0.30 * Double(sample.visual.compositionScore)
                        + 0.25 * (1.0 - penalty)
                )
            case .visual:
                if let ts = textSim[i], let rs = refSim[i] {
                    modeRel = clamp01(0.55 * ts + 0.45 * rs)
                } else if let ts = textSim[i] {
                    modeRel = ts
                } else if let rs = refSim[i] {
                    modeRel = rs
                } else {
                    modeRel = bestRelevance(sample: sample, transitionPenalty: penalty)
                }
            case .reference:
                modeRel = refSim[i] ?? bestRelevance(sample: sample, transitionPenalty: penalty)
            case .personal:
                modeRel = personalSim[i] ?? bestRelevance(sample: sample, transitionPenalty: penalty)
            }

            // Allow composable external relevance signals (e.g. --pick diverse --reference ref.jpg).
            if context.mode != .visual && context.mode != .reference && context.mode != .personal {
                let externalSignals = [textSim[i], refSim[i], personalSim[i]].compactMap { $0 }
                if !externalSignals.isEmpty {
                    let externalAvg = externalSignals.reduce(0, +) / Double(externalSignals.count)
                    relevance[i] = clamp01(0.55 * externalAvg + 0.45 * modeRel)
                } else {
                    relevance[i] = modeRel
                }
            } else {
                relevance[i] = modeRel
            }
        }

        let w = context.weights
        let nonDivSum = w.nonDiversitySum
        var baseScore = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if nonDivSum > 1e-12 {
                baseScore[i] = clamp01(
                    (w.quality * quality[i] + w.relevance * relevance[i] + w.proximity * proximity[i]) / nonDivSum
                )
            } else {
                baseScore[i] = quality[i]
            }
        }

        return EvaluatedCandidates(
            samples: samples,
            vectors: vectors,
            pairwiseFPMatrix: pairwiseFPMatrix,
            shotAnalysis: shotAnalysis,
            quality: quality,
            relevance: relevance,
            proximity: proximity,
            baseScore: baseScore,
            reactionDelta: reactionDelta,
            textSim: textSim,
            refSim: refSim,
            personalSim: personalSim,
            hasFace: hasFace
        )
    }

    // MARK: - Mode Sub-Scores

    package static func qualityScore(for sample: FrameRankSample, transitionPenalty: Double) -> Double {
        let base = Double(CullScoring.clamp01(sample.cull.compositeScore))
        let stability = 1.0 - 0.65 * clamp01(transitionPenalty)
        let blankFactor = sample.visual.isNearBlankFrame ? 0.35 : 1.0
        return clamp01(base * stability * blankFactor)
    }

    package static func proximityScore(
        time: Double,
        targetTime: Double,
        rangeStart: Double,
        rangeEnd: Double,
        sigma: Double?
    ) -> Double {
        guard time.isFinite, targetTime.isFinite else { return 0.5 }
        let span = max(0, rangeEnd - rangeStart)
        let effectiveSigma: Double
        if let sigma, sigma.isFinite, sigma > 1e-4 {
            effectiveSigma = sigma
        } else {
            effectiveSigma = max(0.5, span / 3.0)
        }
        let d = (time - targetTime) / effectiveSigma
        return clamp01(exp(-0.5 * d * d))
    }

    private static func bestRelevance(sample: FrameRankSample, transitionPenalty: Double) -> Double {
        let sharpness = Double(CullScoring.clamp01(sample.cull.sharpnessScore))
        let comp = Double(CullScoring.clamp01(sample.visual.compositionScore))
        let aestheticsNorm: Double
        if let aes = sample.cull.aestheticsScore, aes.isFinite {
            aestheticsNorm = clamp01((Double(aes) + 1.0) * 0.5)
        } else {
            aestheticsNorm = 0.55 * sharpness + 0.45 * comp
        }
        let utilityFactor = sample.cull.isUtility == true ? 0.40 : 1.0
        return clamp01((0.45 * aestheticsNorm + 0.30 * sharpness + 0.15 * comp + 0.10 * (1.0 - transitionPenalty)) * utilityFactor)
    }

    package static func portraitRelevance(sample: FrameRankSample) -> Double {
        let faces = sample.cull.faces
        guard !faces.isEmpty else {
            // Gracefully fall back below face-bearing frames while preserving quality order.
            return clamp01(0.12 * Double(CullScoring.clamp01(sample.cull.compositeScore)))
        }

        let primary = CullScoring.primaryFaces(in: faces).first ?? faces[0]
        let box = primary.boundingBox
        let faceQuality = Double(CullScoring.clamp01(primary.captureQuality ?? 0.55))
        let faceSharpness = Double(CullScoring.clamp01(sample.cull.faceSharpnessScore ?? sample.cull.sharpnessScore))

        // Ideal portrait face height lies roughly in 14%–62% of frame height.
        let h = Double(max(0, box.height))
        let sizeFactor: Double
        if h < 0.14 {
            sizeFactor = clamp01(h / 0.14)
        } else if h <= 0.62 {
            sizeFactor = 1.0
        } else {
            sizeFactor = clamp01(1.0 - (h - 0.62) * 0.9)
        }
        let touchesEdge = box.minX < 0.02 || box.maxX > 0.98 || box.minY < 0.02 || box.maxY > 0.98
        let framingScore = sizeFactor * (touchesEdge ? 0.78 : 1.0)

        let yawFactor: Double
        if let yaw = primary.yawDegrees, yaw.isFinite {
            yawFactor = clamp01(1.0 - min(1.0, Double(abs(yaw)) / 55.0) * 0.45)
        } else {
            yawFactor = 0.75
        }
        let pitchFactor: Double
        if let pitch = primary.pitchDegrees, pitch.isFinite {
            pitchFactor = clamp01(1.0 - min(1.0, Double(abs(pitch)) / 40.0) * 0.35)
        } else {
            pitchFactor = 0.80
        }
        let poseScore = 0.65 * yawFactor + 0.35 * pitchFactor

        let faceExposureScore: Double
        if let faceLuma = sample.cull.faceMedianLuminance, faceLuma.isFinite {
            let lumaDev = abs(Double(CullScoring.clamp01(faceLuma)) - 0.54)
            let clip = Double(CullScoring.clamp01(sample.cull.faceClippedHighlights ?? 0))
            faceExposureScore = clamp01(1.0 - lumaDev * 1.4 - clip * 4.0)
        } else {
            faceExposureScore = (sample.cull.isOverexposed || sample.cull.isUnderexposed) ? 0.45 : 0.85
        }

        // Mild open-eye bonus when EAR is comfortably open; strong penalty when eyes are closed.
        let earBonus: Double
        let ears = [primary.leftEyeEAR, primary.rightEyeEAR].compactMap { $0 }.filter(\.isFinite)
        if !ears.isEmpty && !sample.cull.eyesClosed {
            let meanEAR = Double(ears.reduce(0, +) / Float(ears.count))
            earBonus = clamp01((meanEAR - 0.18) / 0.14) * 0.08
        } else {
            earBonus = 0
        }

        var score = 0.30 * faceQuality
            + 0.25 * faceSharpness
            + 0.20 * framingScore
            + 0.15 * poseScore
            + 0.10 * faceExposureScore
            + earBonus
        if sample.cull.eyesClosed {
            score *= 0.32
        }
        return clamp01(score)
    }

    package static func cinematicRelevance(sample: FrameRankSample, transitionPenalty: Double) -> Double {
        let aestheticsNorm: Double
        if let aes = sample.cull.aestheticsScore, aes.isFinite {
            aestheticsNorm = clamp01((Double(aes) + 1.0) * 0.5)
        } else {
            aestheticsNorm = Double(CullScoring.clamp01(sample.cull.compositeScore))
        }
        let composition = Double(CullScoring.clamp01(sample.visual.compositionScore))
        let dr = clamp01(Double(sample.visual.dynamicRange) / 0.65)
        let contrast = clamp01(Double(sample.visual.lumaStdDev) / 0.24)
        let color = clamp01(1.0 - abs(Double(sample.visual.colorfulness) - 0.45) * 0.55)
        let utilityFactor = sample.cull.isUtility == true ? 0.35 : 1.0
        let stability = 1.0 - 0.55 * clamp01(transitionPenalty)

        let raw = (0.34 * aestheticsNorm + 0.24 * composition + 0.18 * dr + 0.14 * contrast + 0.10 * color)
            * utilityFactor * stability
        return clamp01(raw)
    }

    private static func computeReactionScore(
        index: Int,
        samples: [FrameRankSample],
        vectors: [[Float]?],
        shotAnalysis: FrameRankShotAnalysis
    ) -> (score: Double, changePeak: Double) {
        let sample = samples[index]
        let shotID = shotAnalysis.shotIDBySample[index]
        let penalty = shotAnalysis.transitionPenalties[index]

        // Look back up to 3 samples within the same shot to detect expressive / action change peaks.
        var maxVisualChange = 0.0
        var maxFaceChange = 0.0
        let lookbackStart = max(0, index - 3)
        if lookbackStart < index {
            for prev in lookbackStart..<index where shotAnalysis.shotIDBySample[prev] == shotID {
                let rawDelta = FrameRankAnalysis.pairVisualDelta(
                    lhsSample: samples[prev], lhsVec: vectors[prev],
                    rhsSample: sample, rhsVec: vectors[index]
                )
                // Peak around moderate-high intra-shot change; massive deltas indicate cuts/blur.
                let change = clamp01(rawDelta / 0.35) * (rawDelta > 0.55 ? 0.70 : 1.0)
                if change > maxVisualChange { maxVisualChange = change }

                let faceDelta = faceExpressionDelta(previous: samples[prev].cull.faces, current: sample.cull.faces)
                if faceDelta > maxFaceChange { maxFaceChange = faceDelta }
            }
        }

        let changePeak = max(maxVisualChange, maxFaceChange)
        let sharpness = Double(CullScoring.clamp01(sample.cull.sharpnessScore))
        let eyeFactor = sample.cull.eyesClosed ? 0.35 : 1.0
        let settledClarity = sharpness * eyeFactor * (1.0 - 0.70 * penalty)
        let faceBoost = sample.cull.faces.isEmpty ? 0.85 : 1.0

        let score = clamp01((0.55 * changePeak + 0.45 * settledClarity) * faceBoost)
        return (score, changePeak)
    }

    private static func faceExpressionDelta(previous: [CullFace], current: [CullFace]) -> Double {
        guard let cur = CullScoring.primaryFaces(in: current).first else { return 0 }
        guard let prev = CullScoring.primaryFaces(in: previous).first else {
            // A face newly appearing in-shot is a strong reaction moment.
            return 0.75
        }

        let dx = Double(abs(cur.boundingBox.midX - prev.boundingBox.midX))
        let dy = Double(abs(cur.boundingBox.midY - prev.boundingBox.midY))
        let dh = Double(abs(cur.boundingBox.height - prev.boundingBox.height))
        let boxShift = clamp01((dx + dy + dh * 1.5) / 0.18)

        let yawShift: Double
        if let y1 = prev.yawDegrees, let y2 = cur.yawDegrees, y1.isFinite, y2.isFinite {
            yawShift = clamp01(Double(abs(y2 - y1)) / 25.0)
        } else {
            yawShift = 0
        }

        let earShift: Double
        let prevEARs = [prev.leftEyeEAR, prev.rightEyeEAR].compactMap { $0 }.filter(\.isFinite)
        let curEARs = [cur.leftEyeEAR, cur.rightEyeEAR].compactMap { $0 }.filter(\.isFinite)
        if !prevEARs.isEmpty, !curEARs.isEmpty {
            let mPrev = Double(prevEARs.reduce(0, +) / Float(prevEARs.count))
            let mCur = Double(curEARs.reduce(0, +) / Float(curEARs.count))
            earShift = clamp01(abs(mCur - mPrev) / 0.12)
        } else {
            earShift = 0
        }

        let qualShift: Double
        if let q1 = prev.captureQuality, let q2 = cur.captureQuality, q1.isFinite, q2.isFinite {
            qualShift = clamp01(Double(max(0, q2 - q1)) / 0.25)
        } else {
            qualShift = 0
        }

        return clamp01(max(max(boxShift, yawShift), max(earShift, qualShift)))
    }

    // MARK: - External Relevance (OpenCLIP Text, Vision Reference, Personal Favourites)

    private static func computeTextSimilarities(
        query: [Float]?,
        candidates: [[Float]?],
        count: Int
    ) -> [Double?] {
        guard let query, !query.isEmpty else {
            return [Double?](repeating: nil, count: count)
        }
        var rawCosines = [Double?](repeating: nil, count: count)
        var minCos = Double.infinity
        var maxCos = -Double.infinity
        var validCount = 0

        for i in 0..<min(count, candidates.count) {
            guard let vec = candidates[i], vec.count == query.count else { continue }
            let cos = Double(SemanticRanking.cosineSimilarity(query, vec))
            guard cos.isFinite else { continue }
            rawCosines[i] = cos
            if cos < minCos { minCos = cos }
            if cos > maxCos { maxCos = cos }
            validCount += 1
        }

        let spread = validCount >= 2 ? (maxCos - minCos) : 0
        return rawCosines.map { raw -> Double? in
            guard let cos = raw else { return nil }
            // OpenCLIP image-text cosine scores typically live in [0.12, 0.38].
            let absolute = clamp01((cos - 0.12) / 0.26)
            if spread > 0.015 {
                let relative = clamp01((cos - minCos) / spread)
                return clamp01(0.55 * absolute + 0.45 * relative)
            }
            return absolute
        }
    }

    package static func referenceSimilarity(
        sample: FrameRankSample,
        sampleFP: [Float]?,
        sampleClip: [Float]?,
        reference: FrameRankReferenceProfile
    ) -> Double {
        var weightedSum = 0.0
        var totalWeight = 0.0

        if let sampleFP,
           let dist = FrameRankAnalysis.euclideanDistance(sampleFP, reference.featurePrint) {
            let visionSim = Double(VisionSimilarity.similarityScore(forDistance: dist))
            weightedSum += 0.65 * visionSim
            totalWeight += 0.65
        }

        if let sampleClip, let refClip = reference.clipEmbedding,
           sampleClip.count == refClip.count, !refClip.isEmpty {
            let cos = Double(SemanticRanking.cosineSimilarity(sampleClip, refClip))
            let clipSim = clamp01((cos + 1.0) * 0.5)
            weightedSum += 0.25 * clipSim
            totalWeight += 0.25
        }

        let spatialSim = 1.0 - sample.visual.spatialDifference(from: reference.visual).score
        let lumaSim = 1.0 - min(1.0, Double(abs(sample.cull.meanLuminance - reference.meanLuminance)) / 0.5)
        let colorCompSim = 0.70 * spatialSim + 0.30 * lumaSim
        weightedSum += 0.15 * colorCompSim
        totalWeight += 0.15

        return totalWeight > 0 ? clamp01(weightedSum / totalWeight) : 0.5
    }

    package static func personalAffinity(
        sample: FrameRankSample,
        sampleFP: [Float]?,
        sampleClip: [Float]?,
        personal: FrameRankPersonalProfile
    ) -> Double {
        var visualAffinity = 0.5
        var hasVisualMatch = false

        if let sampleFP, !personal.featurePrints.isEmpty {
            var sims: [Double] = []
            sims.reserveCapacity(personal.featurePrints.count)
            for favFP in personal.featurePrints {
                if let dist = FrameRankAnalysis.euclideanDistance(sampleFP, favFP) {
                    sims.append(Double(VisionSimilarity.similarityScore(forDistance: dist)))
                }
            }
            if !sims.isEmpty {
                sims.sort(by: >)
                let topK = sims.prefix(3)
                let topKMean = topK.reduce(0, +) / Double(topK.count)
                if let centroid = personal.centroidFeaturePrint,
                   let cDist = FrameRankAnalysis.euclideanDistance(sampleFP, centroid) {
                    let centroidSim = Double(VisionSimilarity.similarityScore(forDistance: cDist))
                    visualAffinity = 0.65 * topKMean + 0.35 * centroidSim
                } else {
                    visualAffinity = topKMean
                }
                hasVisualMatch = true
            }
        }

        if let sampleClip, !personal.clipEmbeddings.isEmpty {
            var clipSims: [Double] = []
            clipSims.reserveCapacity(personal.clipEmbeddings.count)
            for favClip in personal.clipEmbeddings where favClip.count == sampleClip.count {
                let cos = Double(SemanticRanking.cosineSimilarity(sampleClip, favClip))
                if cos.isFinite {
                    clipSims.append(clamp01((cos + 1.0) * 0.5))
                }
            }
            if !clipSims.isEmpty {
                clipSims.sort(by: >)
                let topClip = clipSims.prefix(3)
                let clipMean = topClip.reduce(0, +) / Double(topClip.count)
                visualAffinity = hasVisualMatch ? (0.50 * visualAffinity + 0.50 * clipMean) : clipMean
                hasVisualMatch = true
            }
        }

        // Learned tonal & subject taste alignment from the favourite stills.
        let lumaMatch = 1.0 - min(1.0, Double(abs(sample.cull.meanLuminance - personal.meanLuminance)) / 0.45)
        let drMatch = 1.0 - min(1.0, Double(abs(sample.visual.dynamicRange - personal.meanDynamicRange)) / 0.50)
        let colorMatch = 1.0 - min(1.0, Double(abs(sample.visual.colorfulness - personal.meanColorfulness)) / 0.50)

        let faceMatch: Double
        if let primaryFace = CullScoring.primaryFaces(in: sample.cull.faces).first,
           primaryFace.boundingBox.height >= CullScoring.primaryFaceMinHeightForBlur {
            let sizeMatch = 1.0 - min(1.0, abs(Double(primaryFace.boundingBox.height) - Double(personal.typicalFaceHeight)) / 0.40)
            faceMatch = 0.40 + 0.60 * Double(personal.facePreference) * sizeMatch
        } else {
            faceMatch = 0.40 + 0.60 * (1.0 - Double(personal.facePreference))
        }

        let tasteScore = clamp01(0.30 * lumaMatch + 0.25 * drMatch + 0.20 * colorMatch + 0.25 * faceMatch)
        return clamp01(0.70 * visualAffinity + 0.30 * tasteScore)
    }

    // MARK: - Selection Algorithms (MMR, Per-Shot, Storyboard)

    private static func selectMMR(
        candidateIndices: [Int],
        targetCount: Int,
        eval: EvaluatedCandidates,
        diversityWeight: Double,
        preselected: [Int] = []
    ) -> [(index: Int, diversityScore: Double)] {
        guard targetCount > 0, !candidateIndices.isEmpty else { return [] }
        let k = min(targetCount, candidateIndices.count)
        let lambda = clamp01(diversityWeight)

        var remaining = candidateIndices
        var chosen: [Int] = preselected
        chosen.reserveCapacity(preselected.count + k)
        var picked: [(index: Int, diversityScore: Double)] = []
        picked.reserveCapacity(k)

        while picked.count < k, !remaining.isEmpty {
            var bestPos = 0
            var bestObjective = -Double.infinity
            var bestBase = -Double.infinity
            var bestDiv = 1.0
            var bestTime = Double.infinity

            for (pos, idx) in remaining.enumerated() {
                let base = eval.baseScore[idx]
                let divScore: Double
                if chosen.isEmpty {
                    divScore = 1.0
                } else {
                    var minDist = Double.infinity
                    for prevIdx in chosen {
                        let d = visualDistance(idx, prevIdx, eval: eval)
                        if d < minDist { minDist = d }
                    }
                    divScore = minDist.isFinite ? minDist : 1.0
                }

                let objective = (1.0 - lambda) * base + lambda * divScore
                let t = eval.samples[idx].time

                let isBetter: Bool
                if abs(objective - bestObjective) > 1e-9 {
                    isBetter = objective > bestObjective
                } else if abs(base - bestBase) > 1e-9 {
                    isBetter = base > bestBase
                } else {
                    isBetter = t < bestTime
                }

                if isBetter {
                    bestPos = pos
                    bestObjective = objective
                    bestBase = base
                    bestDiv = divScore
                    bestTime = t
                }
            }

            let chosenIdx = remaining.remove(at: bestPos)
            chosen.append(chosenIdx)
            picked.append((chosenIdx, bestDiv))
        }
        return picked
    }

    private static func selectPerShot(
        eval: EvaluatedCandidates,
        context: FrameRankContext
    ) -> [(index: Int, diversityScore: Double, isShotRep: Bool, isBeatRep: Bool)] {
        let reps = bestIndexPerShot(eval: eval)
        guard !reps.isEmpty else { return [] }

        // count == 0 means uncapped: return the best frame from every detected shot.
        if context.desiredCount == 0 {
            var selected: [(index: Int, diversityScore: Double, isShotRep: Bool, isBeatRep: Bool)] = []
            selected.reserveCapacity(reps.count)
            var chosen: [Int] = []
            for idx in reps {
                let div: Double
                if chosen.isEmpty {
                    div = 1.0
                } else {
                    div = chosen.map { visualDistance(idx, $0, eval: eval) }.min() ?? 1.0
                }
                chosen.append(idx)
                selected.append((idx, div, true, false))
            }
            return selected
        }

        let targetCount = min(context.desiredCount, eval.samples.count)
        if reps.count >= targetCount {
            return selectMMR(
                candidateIndices: reps,
                targetCount: targetCount,
                eval: eval,
                diversityWeight: context.weights.diversity
            ).map { ($0.index, $0.diversityScore, true, false) }
        }

        // Fewer shots than requested count: take every shot's best representative first,
        // then fill remaining slots across remaining candidates via MMR.
        var results: [(index: Int, diversityScore: Double, isShotRep: Bool, isBeatRep: Bool)] = []
        results.reserveCapacity(targetCount)
        var chosenSet: Set<Int> = []
        var chosenOrder: [Int] = []
        for idx in reps {
            let div = chosenOrder.isEmpty
                ? 1.0
                : (chosenOrder.map { visualDistance(idx, $0, eval: eval) }.min() ?? 1.0)
            chosenSet.insert(idx)
            chosenOrder.append(idx)
            results.append((idx, div, true, false))
        }

        let remainingCount = targetCount - results.count
        if remainingCount > 0 {
            let leftovers = (0..<eval.samples.count).filter { !chosenSet.contains($0) }
            let extra = selectMMR(
                candidateIndices: leftovers,
                targetCount: remainingCount,
                eval: eval,
                diversityWeight: max(0.35, context.weights.diversity),
                preselected: chosenOrder
            )
            for item in extra {
                results.append((item.index, item.diversityScore, false, false))
            }
        }
        return results
    }

    private static func selectStoryboard(
        eval: EvaluatedCandidates,
        context: FrameRankContext
    ) -> [(index: Int, diversityScore: Double, isShotRep: Bool, isBeatRep: Bool)] {
        let n = eval.samples.count
        let targetCount = min(max(0, context.desiredCount), n)
        guard targetCount > 0 else { return [] }
        if targetCount == 1 {
            return selectMMR(
                candidateIndices: Array(0..<n),
                targetCount: 1,
                eval: eval,
                diversityWeight: context.weights.diversity
            ).map { ($0.index, $0.diversityScore, false, true) }
        }

        let start = eval.samples.first?.time ?? context.rangeStart
        let end = max(start, eval.samples.last?.time ?? context.rangeEnd)
        let span = end - start
        guard span > 1e-6 else {
            return selectMMR(
                candidateIndices: Array(0..<n),
                targetCount: targetCount,
                eval: eval,
                diversityWeight: context.weights.diversity
            ).map { ($0.index, $0.diversityScore, false, true) }
        }

        let beatWidth = span / Double(targetCount)
        let lambda = context.weights.diversity
        var chosen: [Int] = []
        var chosenSet: Set<Int> = []
        var results: [(index: Int, diversityScore: Double, isShotRep: Bool, isBeatRep: Bool)] = []
        results.reserveCapacity(targetCount)

        for beat in 0..<targetCount {
            let lo = start + Double(beat) * beatWidth
            let hi = (beat == targetCount - 1) ? (end + 1e-6) : (start + Double(beat + 1) * beatWidth)
            let beatCandidates = (0..<n).filter { idx in
                !chosenSet.contains(idx) && eval.samples[idx].time >= lo && eval.samples[idx].time < hi
            }
            guard !beatCandidates.isEmpty else { continue }

            let pick = selectMMR(
                candidateIndices: beatCandidates,
                targetCount: 1,
                eval: eval,
                diversityWeight: lambda,
                preselected: chosen
            )
            if let first = pick.first {
                chosen.append(first.index)
                chosenSet.insert(first.index)
                results.append((first.index, first.diversityScore, false, true))
            }
        }

        // Fill any empty beats from remaining unselected candidates via MMR.
        if results.count < targetCount {
            let leftovers = (0..<n).filter { !chosenSet.contains($0) }
            let extra = selectMMR(
                candidateIndices: leftovers,
                targetCount: targetCount - results.count,
                eval: eval,
                diversityWeight: lambda,
                preselected: chosen
            )
            for item in extra {
                results.append((item.index, item.diversityScore, false, true))
            }
        }
        return results
    }

    private static func bestIndexPerShot(eval: EvaluatedCandidates) -> [Int] {
        var reps: [Int] = []
        reps.reserveCapacity(eval.shotAnalysis.shots.count)
        for shot in eval.shotAnalysis.shots {
            guard shot.startIndex <= shot.endIndex else { continue }
            var bestIdx = shot.startIndex
            var bestScore = -Double.infinity
            for idx in shot.startIndex...shot.endIndex {
                let s = eval.baseScore[idx]
                if s > bestScore {
                    bestScore = s
                    bestIdx = idx
                }
            }
            reps.append(bestIdx)
        }
        return reps
    }

    // MARK: - Distance & Shot Centroid Helpers

    private static func buildPairwiseFPMatrix(vectors: [[Float]?]) -> [Float]? {
        let n = vectors.count
        guard n >= 2, let first = vectors[0], !first.isEmpty else { return nil }
        let dim = first.count
        var concrete: [[Float]] = []
        concrete.reserveCapacity(n)
        for vec in vectors {
            guard let v = vec, v.count == dim else { return nil }
            concrete.append(v)
        }
        let matrix = CullGrouper.sgemmPairwiseDistances(vectors: concrete)
        return matrix.count == n * n ? matrix : nil
    }

    private static func visualDistance(_ i: Int, _ j: Int, eval: EvaluatedCandidates) -> Double {
        if i == j { return 0 }
        let n = eval.samples.count
        let spatial = eval.samples[i].visual.spatialDifference(from: eval.samples[j].visual).score

        let fpNorm: Double?
        if let matrix = eval.pairwiseFPMatrix {
            let d = matrix[i * n + j]
            fpNorm = d.isFinite ? min(1.0, Double(max(0, d)) / 0.70) : nil
        } else if let a = eval.vectors[i], let b = eval.vectors[j],
                  let d = FrameRankAnalysis.euclideanDistance(a, b) {
            fpNorm = min(1.0, Double(max(0, d)) / 0.70)
        } else {
            fpNorm = nil
        }

        var dist = fpNorm.map { min(1.0, 0.75 * $0 + 0.25 * spatial) } ?? spatial
        // Near-duplicate temporal guard: strongly discourage adjacent identical frames.
        let timeGap = abs(eval.samples[i].time - eval.samples[j].time)
        if timeGap < 0.15 && dist < 0.10 {
            dist *= 0.35
        }
        return clamp01(dist)
    }

    private static func computeGlobalDistinctiveness(
        samples: [FrameRankSample],
        vectors: [[Float]?],
        pairwiseFPMatrix: [Float]?
    ) -> [Double] {
        let n = samples.count
        guard n >= 2 else { return [Double](repeating: 1.0, count: n) }
        var avgDist = [Double](repeating: 0, count: n)
        let denom = Double(n - 1)
        for i in 0..<n {
            var sum = 0.0
            for j in 0..<n where j != i {
                let sp = samples[i].visual.spatialDifference(from: samples[j].visual).score
                if let matrix = pairwiseFPMatrix {
                    let fp = min(1.0, Double(max(0, matrix[i * n + j])) / 0.70)
                    sum += 0.75 * fp + 0.25 * sp
                } else if let a = vectors[i], let b = vectors[j],
                          let d = FrameRankAnalysis.euclideanDistance(a, b) {
                    sum += 0.75 * min(1.0, Double(d) / 0.70) + 0.25 * sp
                } else {
                    sum += sp
                }
            }
            avgDist[i] = clamp01(sum / denom)
        }
        return avgDist
    }

    private static func computeShotCentroids(
        shots: [FrameRankShotSegment],
        vectors: [[Float]?]
    ) -> [[Float]?] {
        shots.map { shot in
            let shotVecs = (shot.startIndex...shot.endIndex).compactMap { vectors[$0] }
            return FrameRankAnalysis.meanVector(of: shotVecs)
        }
    }

    private static func shotRepresentativeness(
        index: Int,
        sample: FrameRankSample,
        sampleFP: [Float]?,
        centroid: [Float]?
    ) -> Double {
        if let fp = sampleFP, let centroid,
           let dist = FrameRankAnalysis.euclideanDistance(fp, centroid) {
            return Double(VisionSimilarity.similarityScore(forDistance: dist))
        }
        return Double(CullScoring.clamp01(sample.cull.compositeScore))
    }

    // MARK: - Human-Readable Score Reasons

    private static func buildReasons(
        index: Int,
        eval: EvaluatedCandidates,
        context: FrameRankContext,
        diversityScore: Double,
        isShotRep: Bool,
        isBeatRep: Bool
    ) -> [String] {
        let sample = eval.samples[index]
        let cull = sample.cull
        let visual = sample.visual
        let penalty = eval.shotAnalysis.transitionPenalties[index]

        var reasons: [String] = []
        reasons.reserveCapacity(4)

        func add(_ tag: String) {
            guard reasons.count < 4, !reasons.contains(tag) else { return }
            reasons.append(tag)
        }

        // 1. Primary mode-specific rationale first.
        if let labels = sample.localReasons {
            for label in labels { add("Vision: " + label) }
        } else if let ts = eval.textSim[index], ts >= 0.45 {
            add("matches text query")
        }
        if let rs = eval.refSim[index], rs >= 0.45 {
            add("matches reference")
        }
        if let ps = eval.personalSim[index], ps >= 0.45 {
            add("matches favourites")
        }

        switch context.mode {
        case .perShot:
            if isShotRep { add("shot representative") }
        case .storyboard:
            if isBeatRep { add("narrative beat") }
        case .portrait:
            if !cull.faces.isEmpty {
                add("clear portrait")
                if !cull.eyesClosed { add("eyes open") }
            }
        case .cinematic:
            if visual.compositionScore >= 0.58 { add("cinematic framing") }
            if visual.dynamicRange >= 0.45 { add("rich contrast") }
        case .reaction:
            if eval.reactionDelta[index] >= 0.35 {
                add("peak reaction")
            } else if !cull.faces.isEmpty {
                add("expressive moment")
            }
        case .diverse:
            if diversityScore >= 0.35 { add("visually distinct") }
        case .best, .visual, .reference, .personal:
            break
        }

        // 2. Technical quality highlights.
        if let faceSharp = cull.faceSharpnessScore, faceSharp >= 0.50, !cull.faces.isEmpty {
            add("sharp face")
        } else if cull.sharpnessScore >= 0.50 && !cull.isBlurry {
            add("sharp focus")
        }

        if let aes = cull.aestheticsScore, aes >= 0.20 {
            add("high aesthetics")
        }

        if !cull.isOverexposed && !cull.isUnderexposed && !visual.isNearBlankFrame {
            add("balanced exposure")
        }

        if diversityScore >= 0.50 && context.weights.diversity >= 0.25 {
            add("visually distinct")
        }

        if eval.proximity[index] >= 0.85 && context.weights.proximity >= 0.08 {
            add("near anchor")
        }

        // 3. Caveats when forced to select a suboptimal frame.
        if cull.eyesClosed {
            add("eyes closed")
        } else if cull.isBlurry {
            add("soft focus")
        } else if cull.isOverexposed {
            add("high exposure")
        } else if cull.isUnderexposed {
            add("low light")
        } else if penalty >= 0.45 {
            add("near transition")
        }

        if reasons.isEmpty {
            reasons.append("clean frame")
        }
        return reasons
    }

    private static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1.0, max(0.0, value))
    }
}
