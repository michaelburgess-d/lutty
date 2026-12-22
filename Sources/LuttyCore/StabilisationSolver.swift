import CoreGraphics
import CoreMedia
import Foundation
import simd

/// Pure, deterministic camera-path & crop-to-fill zoom solver for video stabilisation.
/// Contains zero Vision or AVFoundation dependencies so parameter drags and timeline edits
/// re-solve in a couple of milliseconds.
public enum StabilisationSolver {
    /// Solves per-frame stabilisation warps for `track` given `settings`, `grade` (crop & geometry),
    /// and optional `timeMap` (active timeline segments).
    public static func solve(
        track: StabilisationMotionTrack,
        settings: StabilisationSettings,
        grade: Grade,
        timeMap: TimelineTimeMap? = nil,
        sourceExtent: CGRect? = nil
    ) -> StabilisationSolution {
        let extent = sourceExtent ?? CGRect(origin: .zero, size: track.sourceDimensions)
        let clampedSettings = settings.clamped
        let framing = grade.framing(in: extent)
        let cropBounds = grade.cropBounds(in: extent)

        guard clampedSettings.enabled,
              extent.width > 0, extent.height > 0,
              track.frameCount > 0,
              track.deltas.count == track.frameCount else {
            return StabilisationSolution(
                settings: clampedSettings,
                sourceExtent: extent,
                segments: [],
                frameCount: track.frameCount,
                segmentCount: 0,
                minimumZoom: 1.0,
                effectiveSize: cropBounds.size,
                clampedFrameCount: 0,
                clampedRanges: [],
                safeAreaNormalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                usesCropMargin: false
            )
        }

        let slices = partitionSegments(track: track, timeMap: timeMap)
        guard !slices.isEmpty else {
            return StabilisationSolution(
                settings: clampedSettings,
                sourceExtent: extent,
                segments: [],
                frameCount: 0,
                segmentCount: 0,
                minimumZoom: 1.0,
                effectiveSize: cropBounds.size,
                clampedFrameCount: 0,
                clampedRanges: [],
                safeAreaNormalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                usesCropMargin: false
            )
        }

        let boundary = BoundaryProbe(
            sourceExtent: extent,
            framing: framing,
            geometry: grade.geometry,
            cropBounds: cropBounds
        )
        let sourceCenter = CGPoint(x: extent.midX, y: extent.midY)

        var solvedSegments: [StabilisationSolution.Segment] = []
        solvedSegments.reserveCapacity(slices.count)
        var allClampedRanges: [StabilisationSolution.ClampedRange] = []
        var totalFrames = 0
        var totalClamped = 0
        var overallMinZoom = 1.0

        for (sliceIndex, slice) in slices.enumerated() {
            let result = solveSegment(
                slice: slice,
                isLastSegment: sliceIndex == slices.count - 1,
                track: track,
                settings: clampedSettings,
                sourceExtent: extent,
                sourceCenter: sourceCenter,
                boundary: boundary
            )
            solvedSegments.append(result.segment)
            allClampedRanges.append(contentsOf: result.clampedRanges)
            totalFrames += result.segment.frameTimes.count
            totalClamped += result.segment.clampedFrameCount
            overallMinZoom = max(overallMinZoom, result.segment.minimumZoom)
        }

        let effectiveSize = CGSize(
            width: cropBounds.width / CGFloat(overallMinZoom),
            height: cropBounds.height / CGFloat(overallMinZoom)
        )

        let safeArea = computeSafeAreaNormalizedRect(
            segments: solvedSegments,
            sourceExtent: extent,
            framing: framing,
            cropBounds: cropBounds
        )

        let usesCropMargin = computeUsesCropMargin(
            segments: solvedSegments,
            settings: clampedSettings,
            sourceExtent: extent,
            framing: framing,
            geometry: grade.geometry,
            cropBounds: cropBounds,
            solvedMinimumZoom: overallMinZoom
        )

        return StabilisationSolution(
            settings: clampedSettings,
            sourceExtent: extent,
            segments: solvedSegments,
            frameCount: totalFrames,
            segmentCount: solvedSegments.count,
            minimumZoom: overallMinZoom,
            effectiveSize: effectiveSize,
            clampedFrameCount: totalClamped,
            clampedRanges: allClampedRanges,
            safeAreaNormalizedRect: safeArea,
            usesCropMargin: usesCropMargin
        )
    }

    // MARK: - Segment Partitioning

    private struct SegmentSlice {
        let indices: Range<Int>
        let sourceStart: CMTime
        let sourceEnd: CMTime
        let isFreeze: Bool
    }

    private static func partitionSegments(
        track: StabilisationMotionTrack,
        timeMap: TimelineTimeMap?
    ) -> [SegmentSlice] {
        let count = track.frameCount
        guard count > 0 else { return [] }
        let times = track.frameTimestamps.map(\.cmTime)
        let cuts = Array(Set(track.sceneCuts.filter { $0 > 0 && $0 < count })).sorted()

        func splitByCuts(
            range: Range<Int>,
            sourceStart: CMTime,
            sourceEnd: CMTime
        ) -> [SegmentSlice] {
            guard !range.isEmpty else { return [] }
            let innerCuts = cuts.filter { $0 > range.lowerBound && $0 < range.upperBound }
            if innerCuts.isEmpty {
                return [SegmentSlice(indices: range, sourceStart: sourceStart, sourceEnd: sourceEnd, isFreeze: false)]
            }
            var result: [SegmentSlice] = []
            var cursor = range.lowerBound
            for cut in innerCuts {
                let segStart = cursor == range.lowerBound ? sourceStart : times[cursor]
                let segEnd = times[cut]
                result.append(SegmentSlice(indices: cursor..<cut, sourceStart: segStart, sourceEnd: segEnd, isFreeze: false))
                cursor = cut
            }
            let tailStart = cursor == range.lowerBound ? sourceStart : times[cursor]
            result.append(SegmentSlice(indices: cursor..<range.upperBound, sourceStart: tailStart, sourceEnd: sourceEnd, isFreeze: false))
            return result
        }

        guard let timeMap else {
            let start = times[0]
            let end = max(times[count - 1], track.sourceDuration.cmTime)
            return splitByCuts(range: 0..<count, sourceStart: start, sourceEnd: end)
        }

        var clipSlices: [SegmentSlice] = []
        var freezeSegments: [TimelineSegment] = []
        let activeClips = timeMap.segments.filter { $0.kind != .gap }
        let lastClipOffset = activeClips.lastIndex { $0.kind == .clip }
        for (segOffset, seg) in activeClips.enumerated() {
            switch seg.kind {
            case .gap:
                continue
            case .freeze:
                freezeSegments.append(seg)
            case .clip:
                let isLastClip = segOffset == lastClipOffset
                let lower = firstIndex(where: times, atOrAfter: seg.sourceStartTime)
                var upper = firstIndex(where: times, atOrAfter: seg.sourceEndTime)
                if isLastClip, upper < count, times[upper] == seg.sourceEndTime {
                    upper += 1
                }
                if lower < upper {
                    clipSlices.append(contentsOf: splitByCuts(
                        range: lower..<upper,
                        sourceStart: seg.sourceStartTime,
                        sourceEnd: seg.sourceEndTime
                    ))
                } else {
                    // Segment narrower than frame spacing: bind nearest single frame as identity.
                    let nearest = nearestFrameIndex(to: seg.sourceStartTime, in: times)
                    clipSlices.append(SegmentSlice(
                        indices: nearest..<(nearest + 1),
                        sourceStart: seg.sourceStartTime,
                        sourceEnd: seg.sourceEndTime,
                        isFreeze: true
                    ))
                }
            }
        }
        var slices = clipSlices
        // Only emit a standalone `.freeze` segment when no `.clip` slice already covers its source timestamp.
        // Adjacent `.clip` segments naturally supply their solved warp & zoom at `sourceStartTime` without
        // double-counting frames or jumping to `.identity` at the freeze boundary.
        for seg in freezeSegments {
            let t = seg.sourceStartTime
            let coveredByClip = clipSlices.contains { clip in
                clip.sourceStart <= t && t <= clip.sourceEnd
            }
            if !coveredByClip {
                let nearest = nearestFrameIndex(to: t, in: times)
                let alreadyAdded = slices.contains { $0.isFreeze && $0.sourceStart == t && $0.sourceEnd == t }
                if !alreadyAdded {
                    slices.append(SegmentSlice(
                        indices: nearest..<(nearest + 1),
                        sourceStart: t,
                        sourceEnd: t,
                        isFreeze: true
                    ))
                }
            }
        }
        slices.sort { lhs, rhs in
            if lhs.sourceStart != rhs.sourceStart { return lhs.sourceStart < rhs.sourceStart }
            return lhs.sourceEnd < rhs.sourceEnd
        }
        return slices
    }

    private static func firstIndex(where times: [CMTime], atOrAfter target: CMTime) -> Int {
        var low = 0
        var high = times.count
        while low < high {
            let mid = low + (high - low) / 2
            if times[mid] < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func nearestFrameIndex(to target: CMTime, in times: [CMTime]) -> Int {
        guard !times.isEmpty else { return 0 }
        let idx = firstIndex(where: times, atOrAfter: target)
        if idx == 0 { return 0 }
        if idx >= times.count { return times.count - 1 }
        let distPrev = abs((target - times[idx - 1]).seconds)
        let distCurr = abs((times[idx] - target).seconds)
        return distPrev <= distCurr ? idx - 1 : idx
    }

    // MARK: - Per-Segment Solver

    private struct SegmentResult {
        let segment: StabilisationSolution.Segment
        let clampedRanges: [StabilisationSolution.ClampedRange]
    }

    private static func solveSegment(
        slice: SegmentSlice,
        isLastSegment: Bool,
        track: StabilisationMotionTrack,
        settings: StabilisationSettings,
        sourceExtent: CGRect,
        sourceCenter: CGPoint,
        boundary: BoundaryProbe
    ) -> SegmentResult {
        let a = slice.indices.lowerBound
        let n = slice.indices.count
        let frameTimes = (0..<n).map { track.frameTimestamps[a + $0].cmTime }

        if slice.isFreeze || n <= 1 || (settings.mode == .smooth && settings.strength <= 1e-6 && settings.rollingShutter == .off) {
            let warps = [StabilisationFrameWarp](repeating: .identity, count: n)
            return SegmentResult(
                segment: StabilisationSolution.Segment(
                    sourceStart: slice.sourceStart,
                    sourceEnd: slice.sourceEnd,
                    frameTimes: frameTimes,
                    warps: warps,
                    minimumZoom: 1.0,
                    clampedFrameCount: 0
                ),
                clampedRanges: []
            )
        }

        let seconds = frameTimes.map(\.seconds)
        let toOrigin = StabilisationMath.translation(-Double(sourceCenter.x), -Double(sourceCenter.y))
        let fromOrigin = StabilisationMath.translation(Double(sourceCenter.x), Double(sourceCenter.y))

        // 1. Compose cumulative centered similarity poses C_sim[k] = Delta_sim[k] * C_sim[k-1]
        // directly in scalar similarity coordinates (exact and avoids per-frame 3x3 decompose/atan2).
        var tx = [Double](repeating: 0, count: n)
        var ty = [Double](repeating: 0, count: n)
        var angle = [Double](repeating: 0, count: n)
        var logScale = [Double](repeating: 0, count: n)

        // Full homography chain & similarity matrices for Tripod mode.
        let isTripod = settings.mode == .tripod
        var simPoses: [simd_double3x3] = isTripod
            ? [simd_double3x3](repeating: matrix_identity_double3x3, count: n)
            : []
        var fullPoses: [simd_double3x3] = isTripod
            ? [simd_double3x3](repeating: matrix_identity_double3x3, count: n)
            : []

        // Optional cumulative rolling-shutter shear S[k]. The camera's own motion data holds the exact correction.
        let useShear = settings.rollingShutter != .off && track.shearSlopes != nil && track.camera == nil
        let shearMultiplier = settings.rollingShutter.shearMultiplier
        var cumShear = useShear ? [Double](repeating: 0, count: n) : []

        for k in 1..<n {
            let delta = track.deltas[a + k]
            let dScale = exp(delta.dLogScale)
            let c = dScale * cos(delta.dAngle)
            let sn = dScale * sin(delta.dAngle)
            tx[k] = c * tx[k - 1] - sn * ty[k - 1] + delta.dx
            ty[k] = sn * tx[k - 1] + c * ty[k - 1] + delta.dy
            angle[k] = angle[k - 1] + delta.dAngle
            logScale[k] = logScale[k - 1] + delta.dLogScale

            if isTripod {
                let deltaSim = StabilisationMath.rows(c, -sn, delta.dx, sn, c, delta.dy)
                simPoses[k] = deltaSim * simPoses[k - 1]
                fullPoses[k] = StabilisationMath.normalizedHomography(delta.matrix * fullPoses[k - 1])
            }
            if useShear, let slopes = track.shearSlopes, a + k < slopes.count {
                let ds = Double(slopes[a + k])
                cumShear[k] = cumShear[k - 1] + (ds.isFinite ? ds : 0)
            }
        }

        // 2. Compute raw corrective warps E[k] (in full source pixel coords) & raw corrective shear alpha[k].
        // Keep similarity parameters for Smooth mode so damping interpolation is exact and always well-conditioned.
        var rawSimCorrections: [StabilisationMath.Similarity]? = nil
        var cameraPath: StabilisationCameraPath? = nil
        var rawHomographies = [simd_double3x3](repeating: matrix_identity_double3x3, count: n)
        var rawShears = [Double](repeating: 0, count: n)

        switch settings.mode {
        case .smooth:
            let sigma = smoothingSigmaSeconds(forStrength: settings.strength)
            if let camera = track.camera, camera.count == track.frameCount {
                let path = StabilisationCameraPath(Array(camera[slice.indices]), sigma: sigma) {
                    gaussianSmooth($0, times: seconds, sigmaSeconds: $1, boundary: .linearExtrapolate)
                }
                rawHomographies = path.homographies
                cameraPath = path
            } else if sigma > 0 {
                let smoothTX = gaussianSmooth(tx, times: seconds, sigmaSeconds: sigma, boundary: .linearExtrapolate)
                let smoothTY = gaussianSmooth(ty, times: seconds, sigmaSeconds: sigma, boundary: .linearExtrapolate)
                let smoothAngle = gaussianSmooth(angle, times: seconds, sigmaSeconds: sigma, boundary: .linearExtrapolate)
                let smoothLogScale = gaussianSmooth(logScale, times: seconds, sigmaSeconds: sigma, boundary: .linearExtrapolate)

                let cx = Double(sourceCenter.x)
                let cy = Double(sourceCenter.y)
                var simCorr = [StabilisationMath.Similarity](repeating: .init(), count: n)
                for k in 0..<n {
                    // Direct scalar composition for E_c[k] = C_tilde[k] * C[k]^{-1} around sourceCenter:
                    // C(p) = s * R(a) * p + t, C_tilde(p) = sT * R(aT) * p + tT
                    // => E_c(p) = (sT/s) * R(aT - a) * p + (tT - (sT/s) * R(aT - a) * t)
                    let dAngle = smoothAngle[k] - angle[k]
                    let dLogScale = smoothLogScale[k] - logScale[k]
                    let dScale = exp(dLogScale)
                    let c = dScale * cos(dAngle)
                    let sn = dScale * sin(dAngle)
                    let rx = c * tx[k] - sn * ty[k]
                    let ry = sn * tx[k] + c * ty[k]
                    let etx = smoothTX[k] - rx
                    let ety = smoothTY[k] - ry
                    simCorr[k] = StabilisationMath.Similarity(
                        tx: etx,
                        ty: ety,
                        angle: dAngle,
                        logScale: dLogScale
                    )
                    // Conjugate by translation(cx, cy): p' = c*(p - center) + center + (etx, ety)
                    let m02 = cx + etx - (c * cx - sn * cy)
                    let m12 = cy + ety - (sn * cx + c * cy)
                    rawHomographies[k] = StabilisationMath.rows(c, -sn, m02, sn, c, m12)
                }
                rawSimCorrections = simCorr

                if useShear {
                    let smoothShear = gaussianSmooth(cumShear, times: seconds, sigmaSeconds: sigma, boundary: .linearExtrapolate)
                    for k in 0..<n {
                        let homographyTilt = verticalLineHorizontalTilt(of: rawHomographies[k], in: sourceExtent)
                        rawShears[k] = ((cumShear[k] - smoothShear[k]) + homographyTilt) * shearMultiplier
                    }
                }
            } else if useShear {
                let smoothShear = gaussianSmooth(cumShear, times: seconds, sigmaSeconds: 0.35, boundary: .linearExtrapolate)
                for k in 0..<n {
                    rawShears[k] = (cumShear[k] - smoothShear[k]) * shearMultiplier
                }
            }

        case .tripod:
            let refIndex: Int
            if let refSeconds = settings.tripodReferenceSourceTime {
                let refTime = CMTime(seconds: refSeconds, preferredTimescale: TimelineEdits.timeScale)
                let inSegment = refTime >= slice.sourceStart
                    && (refTime < slice.sourceEnd || (isLastSegment && refTime <= slice.sourceEnd))
                refIndex = inSegment ? nearestFrameIndex(to: refTime, in: frameTimes) : 0
            } else {
                refIndex = 0
            }
            let refFull = fullPoses[refIndex]
            let refSim = simPoses[refIndex]

            for k in 0..<n {
                if k == refIndex {
                    rawHomographies[k] = matrix_identity_double3x3
                    rawShears[k] = 0
                    continue
                }
                let invFull = fullPoses[k].inverse
                let candidateFull = StabilisationMath.normalizedHomography(refFull * invFull)
                if StabilisationMath.isWellConditioned(
                    candidateFull,
                    in: sourceExtent,
                    detRange: 0.4...2.5,
                    minW: 0.25,
                    maxCornerShiftFraction: 0.65
                ) {
                    rawHomographies[k] = candidateFull
                } else {
                    let ec = refSim * simPoses[k].inverse
                    rawHomographies[k] = StabilisationMath.normalizedHomography(fromOrigin * ec * toOrigin)
                }
                if useShear {
                    let homographyTilt = verticalLineHorizontalTilt(of: rawHomographies[k], in: sourceExtent)
                    rawShears[k] = ((cumShear[k] - cumShear[refIndex]) + homographyTilt) * shearMultiplier
                }
            }
        }

        // Helper to evaluate damped warp at weight w in [0, 1] for frame k.
        func dampedWarp(k: Int, weight w: Double) -> (homography: simd_double3x3, shear: Double) {
            if w >= 1.0 - 1e-12 {
                return (rawHomographies[k], rawShears[k])
            }
            if w <= 1e-12 {
                return (matrix_identity_double3x3, 0)
            }
            let shear = rawShears[k] * w
            if let simCorr = rawSimCorrections {
                let s = simCorr[k]
                let scaled = StabilisationMath.Similarity(
                    tx: s.tx * w,
                    ty: s.ty * w,
                    angle: s.angle * w,
                    logScale: s.logScale * w
                )
                return (StabilisationMath.similarityMatrix(scaled, around: sourceCenter), shear)
            }
            let h = StabilisationMath.lerpHomography(matrix_identity_double3x3, rawHomographies[k], t: w)
            return (h, shear)
        }

        // 3. Keep Full Frame skips border clamping and applies zoom == 1.0.
        if settings.framing == .keepFullFrame {
            let warps = (0..<n).map { k in
                StabilisationFrameWarp(
                    homography: rawHomographies[k],
                    rollingShutterShear: rawShears[k],
                    zoom: 1.0,
                    zoomCenter: boundary.zoomCenter
                )
            }
            return SegmentResult(
                segment: StabilisationSolution.Segment(
                    sourceStart: slice.sourceStart,
                    sourceEnd: slice.sourceEnd,
                    frameTimes: frameTimes,
                    warps: warps,
                    minimumZoom: 1.0,
                    clampedFrameCount: 0
                ),
                clampedRanges: []
            )
        }

        // 4. Crop-to-Fill: exact required zoom + soft border clamping under settings.maxZoom.
        let maxZoom = settings.maxZoom
        var limited = [Bool](repeating: false, count: n)
        if let cameraPath, rawHomographies.contains(where: { boundary.requiredZoom(homography: $0, shear: 0) > maxZoom }) {
            (rawHomographies, limited) = cameraPath.homographies(within: maxZoom) { boundary.requiredZoom(homography: $0, shear: 0) }
        }
        var weightsRaw = [Double](repeating: 1.0, count: n)
        var rawZooms = [Double](repeating: 1.0, count: n)
        var anyClamped = false

        for k in 0..<n {
            let z = boundary.requiredZoom(homography: rawHomographies[k], shear: rawShears[k])
            rawZooms[k] = z
            if z > maxZoom {
                anyClamped = true
                var lo = 0.0
                var hi = 1.0
                for _ in 0..<24 {
                    let mid = 0.5 * (lo + hi)
                    let candidate = dampedWarp(k: k, weight: mid)
                    if boundary.requiredZoom(homography: candidate.homography, shear: candidate.shear) <= maxZoom {
                        lo = mid
                    } else {
                        hi = mid
                    }
                }
                weightsRaw[k] = lo
            }
        }

        if !anyClamped {
            var segmentZoom = 1.0
            for k in 0..<n {
                let z = rawZooms[k]
                if z.isFinite, z > segmentZoom {
                    segmentZoom = min(maxZoom, z)
                }
            }
            var warps: [StabilisationFrameWarp] = []
            warps.reserveCapacity(n)
            for k in 0..<n {
                warps.append(StabilisationFrameWarp(
                    homography: rawHomographies[k],
                    rollingShutterShear: rawShears[k],
                    zoom: segmentZoom,
                    zoomCenter: boundary.zoomCenter
                ))
            }
            return SegmentResult(
                segment: StabilisationSolution.Segment(
                    sourceStart: slice.sourceStart,
                    sourceEnd: slice.sourceEnd,
                    frameTimes: frameTimes,
                    warps: warps,
                    minimumZoom: segmentZoom,
                    clampedFrameCount: limited.filter { $0 }.count
                ),
                clampedRanges: clampedRanges(limited, seconds: seconds)
            )
        }

        var weightsFinal = weightsRaw
        let smoothed = gaussianSmooth(weightsRaw, times: seconds, sigmaSeconds: 0.25, boundary: .clamp)
        for k in 0..<n {
            weightsFinal[k] = min(weightsRaw[k], max(0.0, min(1.0, smoothed[k])))
        }

        var finalHomographies = [simd_double3x3](repeating: matrix_identity_double3x3, count: n)
        var finalShears = [Double](repeating: 0, count: n)
        var segmentZoom = 1.0

        for k in 0..<n {
            var w = weightsFinal[k]
            var damped = dampedWarp(k: k, weight: w)
            var z = boundary.requiredZoom(homography: damped.homography, shear: damped.shear)
            // Guarantee invariant z <= maxZoom even under non-linear projective damping.
            if z > maxZoom {
                var lo = 0.0
                var hi = w
                for _ in 0..<20 {
                    let mid = 0.5 * (lo + hi)
                    let candidate = dampedWarp(k: k, weight: mid)
                    if boundary.requiredZoom(homography: candidate.homography, shear: candidate.shear) <= maxZoom {
                        lo = mid
                    } else {
                        hi = mid
                    }
                }
                w = lo
                weightsFinal[k] = w
                damped = dampedWarp(k: k, weight: w)
                z = boundary.requiredZoom(homography: damped.homography, shear: damped.shear)
            }
            finalHomographies[k] = damped.homography
            finalShears[k] = damped.shear
            if z.isFinite {
                segmentZoom = max(segmentZoom, min(maxZoom, z))
            }
            limited[k] = w < 1.0 - 1e-4
        }

        let warps = (0..<n).map { k in
            StabilisationFrameWarp(
                homography: finalHomographies[k],
                rollingShutterShear: finalShears[k],
                zoom: segmentZoom,
                zoomCenter: boundary.zoomCenter
            )
        }

        return SegmentResult(
            segment: StabilisationSolution.Segment(
                sourceStart: slice.sourceStart,
                sourceEnd: slice.sourceEnd,
                frameTimes: frameTimes,
                warps: warps,
                minimumZoom: segmentZoom,
                clampedFrameCount: limited.filter { $0 }.count
            ),
            clampedRanges: clampedRanges(limited, seconds: seconds)
        )
    }

    /// The times of the first and last frame in every run of limited frames.
    private static func clampedRanges(_ limited: [Bool], seconds: [Double]) -> [StabilisationSolution.ClampedRange] {
        var ranges: [StabilisationSolution.ClampedRange] = []
        var start: Double?
        for k in limited.indices {
            if limited[k] {
                start = start ?? seconds[k]
            } else if let from = start {
                ranges.append(.init(startSeconds: from, endSeconds: seconds[k - 1]))
                start = nil
            }
        }
        if let start, let last = seconds.last { ranges.append(.init(startSeconds: start, endSeconds: last)) }
        return ranges
    }

    /// Horizontal displacement (top minus bottom in pixels) that `homography` applies to the
    /// vertical center line of `sourceExtent`. Used to decouple rolling-shutter shear from
    /// shear/rotation already applied by `homography`.
    private static func verticalLineHorizontalTilt(of homography: simd_double3x3, in sourceExtent: CGRect) -> Double {
        guard homography != matrix_identity_double3x3, sourceExtent.height > 0 else { return 0 }
        let cx = Double(sourceExtent.midX)
        let topH = homography * SIMD3(cx, Double(sourceExtent.maxY), 1)
        let botH = homography * SIMD3(cx, Double(sourceExtent.minY), 1)
        guard abs(topH.z) > 1e-9, abs(botH.z) > 1e-9 else { return 0 }
        let diff = (topH.x / topH.z) - (botH.x / botH.z)
        return diff.isFinite ? diff : 0
    }

    // MARK: - Exact Inscribed Zoom Boundary Probe

    private struct BoundaryProbe {
        let sourceExtent: CGRect
        let validSource: CGRect
        let zoomCenter: CGPoint
        let affineRays: [SIMD2<Double>]
        let boundaryRays: [SIMD2<Double>]

        init(sourceExtent: CGRect, framing: PictureFraming, geometry: PictureGeometry, cropBounds: CGRect) {
            self.sourceExtent = sourceExtent
            let normGeom = geometry.normalized
            let stage2Resamples = !framing.isRectilinear
                || normGeom.distortion != 0
                || abs(normGeom.stretch - 1.0) > 1e-6
                || normGeom.straighten != 0
                || normGeom.hasPerspective
            // Keep resampleStabilisation's 0.5 px edge feather strictly inside cover == 1.0.
            // When Stage 2 triggers Catmull-Rom / Lanczos resampling, widen the inset so filter
            // taps never bleed dark/translucent fringes from the Stage 1 edge.
            let baseInsetX: CGFloat
            let baseInsetY: CGFloat
            if stage2Resamples {
                let stretchScale = normGeom.stretch < 1.0 ? (1.0 / max(0.5, normGeom.stretch)) : 1.0
                baseInsetX = max(2.25, CGFloat(2.5 * stretchScale))
                baseInsetY = 2.25
            } else {
                baseInsetX = 0.75
                baseInsetY = 0.75
            }
            let srcInsetX = min(baseInsetX, sourceExtent.width * 0.25)
            let srcInsetY = min(baseInsetY, sourceExtent.height * 0.25)
            self.validSource = sourceExtent.insetBy(dx: srcInsetX, dy: srcInsetY)

            let cropCenter = CGPoint(x: cropBounds.midX, y: cropBounds.midY)
            self.zoomCenter = framing.sourcePoint(cropCenter)

            let corners = [
                CGPoint(x: cropBounds.minX, y: cropBounds.minY),
                CGPoint(x: cropBounds.maxX, y: cropBounds.minY),
                CGPoint(x: cropBounds.maxX, y: cropBounds.maxY),
                CGPoint(x: cropBounds.minX, y: cropBounds.maxY),
            ]
            // 4 corners + 3 evenly spaced interior points per edge (16 boundary samples).
            var samples: [CGPoint] = []
            samples.reserveCapacity(16)
            for i in 0..<4 {
                let p0 = corners[i]
                let p1 = corners[(i + 1) % 4]
                samples.append(p0)
                for step in 1...3 {
                    let t = CGFloat(step) * 0.25
                    samples.append(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                }
            }

            let cx = Double(zoomCenter.x)
            let cy = Double(zoomCenter.y)
            let cornerRayList = corners.map { canvasPt in
                let stabPt = framing.sourcePoint(canvasPt)
                return SIMD2(Double(stabPt.x) - cx, Double(stabPt.y) - cy)
            }
            let allRays = samples.map { canvasPt in
                let stabPt = framing.sourcePoint(canvasPt)
                return SIMD2(Double(stabPt.x) - cx, Double(stabPt.y) - cy)
            }
            // Without radial distortion, crop edges map to straight segments so an affine warp attains
            // its extrema at the 4 corners; with distortion != 0, curved edges require all 16 boundary rays.
            self.affineRays = normGeom.distortion != 0 ? allRays : cornerRayList
            self.boundaryRays = allRays
        }

        /// Exact minimum zoom `z >= 1.0` around `zoomCenter` keeping every boundary sample
        /// strictly inside `validSource` (`cover == 1.0` in `FrameTransformStack.resampleStabilisation`).
        func requiredZoom(homography: simd_double3x3, shear: Double) -> Double {
            let isIdentityH = homography == matrix_identity_double3x3
            if isIdentityH && abs(shear) < 1e-12 {
                return 1.0
            }
            let minX = Double(validSource.minX)
            let maxX = Double(validSource.maxX)
            let minY = Double(validSource.minY)
            let maxY = Double(validSource.maxY)
            let zcx = Double(zoomCenter.x)
            let zcy = Double(zoomCenter.y)

            // Fast zero-allocation affine path when projective row is (0, 0, 1).
            let m20 = homography.columns.0.z
            let m21 = homography.columns.1.z
            let m22 = homography.columns.2.z
            if abs(m20) < 1e-12 && abs(m21) < 1e-12 && abs(m22 - 1.0) < 1e-12 {
                let a00 = homography.columns.0.x
                let a01 = homography.columns.1.x
                let a02 = homography.columns.2.x
                let a10 = homography.columns.0.y
                let a11 = homography.columns.1.y
                let a12 = homography.columns.2.y
                let det = a00 * a11 - a01 * a10
                guard det.isFinite, abs(det) > 1e-12 else { return .infinity }
                let invDet = 1.0 / det
                var i00 = a11 * invDet
                var i01 = -a01 * invDet
                var i02 = (a01 * a12 - a11 * a02) * invDet
                let i10 = -a10 * invDet
                let i11 = a00 * invDet
                let i12 = (a10 * a02 - a00 * a12) * invDet
                if abs(shear) > 1e-12, sourceExtent.height > 0 {
                    let slope = shear / Double(sourceExtent.height)
                    i00 += slope * i10
                    i01 += slope * i11
                    i02 += slope * (i12 - Double(sourceExtent.midY))
                }
                let ax = i00 * zcx + i01 * zcy + i02
                let ay = i10 * zcx + i11 * zcy + i12
                let uMinX = ax - minX
                let uMaxX = maxX - ax
                let uMinY = ay - minY
                let uMaxY = maxY - ay
                if uMinX < -1e-9 || uMaxX < -1e-9 || uMinY < -1e-9 || uMaxY < -1e-9 {
                    return .infinity
                }
                var sMax = 1.0
                for ray in affineRays {
                    let bx = i00 * ray.x + i01 * ray.y
                    let by = i10 * ray.x + i11 * ray.y
                    if bx < 0 {
                        let b = max(0, uMinX) / (-bx)
                        if b < sMax { sMax = b }
                    } else if bx > 0 {
                        let b = max(0, uMaxX) / bx
                        if b < sMax { sMax = b }
                    }
                    if by < 0 {
                        let b = max(0, uMinY) / (-by)
                        if b < sMax { sMax = b }
                    } else if by > 0 {
                        let b = max(0, uMaxY) / by
                        if b < sMax { sMax = b }
                    }
                    if sMax <= 1e-6 { return .infinity }
                }
                if sMax >= 1.0 - 1e-12 { return 1.0 }
                return (1.0 / sMax) * (1.0 + 1e-4)
            }

            guard StabilisationMath.isFiniteMatrix(homography), abs(homography.determinant) > 1e-12 else {
                return .infinity
            }
            var invH = homography.inverse
            guard StabilisationMath.isFiniteMatrix(invH) else { return .infinity }
            if (invH * SIMD3(Double(sourceExtent.midX), Double(sourceExtent.midY), 1)).z < 0 {
                invH = -invH
            }

            let invM: simd_double3x3
            if abs(shear) > 1e-12, sourceExtent.height > 0 {
                let slope = shear / Double(sourceExtent.height)
                let invShear = StabilisationMath.rows(1, slope, -slope * Double(sourceExtent.midY), 0, 1, 0)
                invM = invShear * invH
            } else {
                invM = invH
            }

            let epsW = 1e-3
            // Pre-zoom point along ray is q(s) = zoomCenter + s * ray, where s = 1 / z in (0, 1].
            let a = invM * SIMD3(zcx, zcy, 1)
            let uW = a.z - epsW
            let uMinX = a.x - minX * a.z
            let uMaxX = maxX * a.z - a.x
            let uMinY = a.y - minY * a.z
            let uMaxY = maxY * a.z - a.y

            if uW < 0 || uMinX < -1e-9 || uMaxX < -1e-9 || uMinY < -1e-9 || uMaxY < -1e-9 {
                return .infinity
            }

            var sMax = 1.0
            for ray in boundaryRays {
                let b = invM * SIMD3(ray.x, ray.y, 0)
                let vW = b.z
                let vMinX = b.x - minX * b.z
                let vMaxX = maxX * b.z - b.x
                let vMinY = b.y - minY * b.z
                let vMaxY = maxY * b.z - b.y
                if vW < 0 {
                    let bound = max(0, uW) / (-vW)
                    if bound < sMax { sMax = bound }
                }
                if vMinX < 0 {
                    let bound = max(0, uMinX) / (-vMinX)
                    if bound < sMax { sMax = bound }
                }
                if vMaxX < 0 {
                    let bound = max(0, uMaxX) / (-vMaxX)
                    if bound < sMax { sMax = bound }
                }
                if vMinY < 0 {
                    let bound = max(0, uMinY) / (-vMinY)
                    if bound < sMax { sMax = bound }
                }
                if vMaxY < 0 {
                    let bound = max(0, uMaxY) / (-vMaxY)
                    if bound < sMax { sMax = bound }
                }
                if sMax <= 1e-6 {
                    return .infinity
                }
            }

            if sMax >= 1.0 - 1e-12 {
                return 1.0
            }
            // Tiny 1e-4 safety margin ensures floating-point rounding never drops cover below 1.0.
            return (1.0 / sMax) * (1.0 + 1e-4)
        }
    }

    // MARK: - Safe Area & Crop Margin Readouts

    private static func computeSafeAreaNormalizedRect(
        segments: [StabilisationSolution.Segment],
        sourceExtent: CGRect,
        framing: PictureFraming,
        cropBounds: CGRect
    ) -> CGRect {
        let canvas = framing.canvas
        guard canvas.width > 0, canvas.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let sampledWarps = representativeWarps(from: segments, maxSamples: 120)
        guard !sampledWarps.isEmpty else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }

        let sourceCorners = [
            CGPoint(x: sourceExtent.minX, y: sourceExtent.minY),
            CGPoint(x: sourceExtent.maxX, y: sourceExtent.minY),
            CGPoint(x: sourceExtent.maxX, y: sourceExtent.maxY),
            CGPoint(x: sourceExtent.minX, y: sourceExtent.maxY),
        ]

        // Start from full canvas and intersect with each frame's inscribed valid bounds around crop center.
        let center = CGPoint(x: cropBounds.midX, y: cropBounds.midY)
        var leftBound = Double(canvas.minX)
        var rightBound = Double(canvas.maxX)
        var bottomBound = Double(canvas.minY)
        var topBound = Double(canvas.maxY)

        for warp in sampledWarps {
            let preZoomWarp = StabilisationFrameWarp(
                homography: warp.homography,
                rollingShutterShear: warp.rollingShutterShear,
                zoom: 1.0,
                zoomCenter: warp.zoomCenter
            )
            guard !preZoomWarp.isIdentity else { continue }
            let stack = FrameTransformStack(
                sourceExtent: sourceExtent,
                stabilisation: preZoomWarp,
                pictureTransform: framing,
                cropBounds: canvas
            )
            let quad = sourceCorners.map { framing.point(stack.sourceToStabilised($0)) }
            guard quad.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { continue }

            // Compute inward half-planes of the pre-zoom warped quad.
            let quadCenter = CGPoint(
                x: (quad[0].x + quad[1].x + quad[2].x + quad[3].x) * 0.25,
                y: (quad[0].y + quad[1].y + quad[2].y + quad[3].y) * 0.25
            )
            var planes: [(normal: SIMD2<Double>, offset: Double)] = []
            planes.reserveCapacity(4)
            for i in 0..<4 {
                let p0 = SIMD2(Double(quad[i].x), Double(quad[i].y))
                let p1 = SIMD2(Double(quad[(i + 1) % 4].x), Double(quad[(i + 1) % 4].y))
                let edge = p1 - p0
                let len = simd_length(edge)
                guard len > 1e-9 else { continue }
                var n = SIMD2(-edge.y / len, edge.x / len)
                if simd_dot(n, SIMD2(Double(quadCenter.x), Double(quadCenter.y)) - p0) < 0 {
                    n = -n
                }
                planes.append((n, simd_dot(n, p0)))
            }
            guard planes.count == 4 else { continue }

            // Clamp axis-aligned edges directly so pure horizontal/vertical shake doesn't
            // artificially shrink the orthogonal axis (preserving visibility of borrowed crop margins).
            var obliquePlanes: [(normal: SIMD2<Double>, offset: Double)] = []
            for plane in planes {
                if abs(plane.normal.y) < 1e-6 && abs(plane.normal.x) > 1e-6 {
                    let xBound = plane.offset / plane.normal.x
                    if plane.normal.x > 0 {
                        leftBound = max(leftBound, xBound)
                    } else {
                        rightBound = min(rightBound, xBound)
                    }
                } else if abs(plane.normal.x) < 1e-6 && abs(plane.normal.y) > 1e-6 {
                    let yBound = plane.offset / plane.normal.y
                    if plane.normal.y > 0 {
                        bottomBound = max(bottomBound, yBound)
                    } else {
                        topBound = min(topBound, yBound)
                    }
                } else {
                    obliquePlanes.append(plane)
                }
            }
            if leftBound >= rightBound || bottomBound >= topBound {
                return CGRect(x: 0.5, y: 0.5, width: 0, height: 0)
            }
            guard !obliquePlanes.isEmpty else { continue }

            // Shrink current rect uniformly toward `center` if any corner violates an oblique half-plane.
            let rectCorners = [
                SIMD2(leftBound, bottomBound),
                SIMD2(rightBound, bottomBound),
                SIMD2(rightBound, topBound),
                SIMD2(leftBound, topBound),
            ]
            let cVec = SIMD2(
                min(rightBound, max(leftBound, Double(center.x))),
                min(topBound, max(bottomBound, Double(center.y)))
            )
            var scaleMax = 1.0
            for corner in rectCorners {
                let d = corner - cVec
                for plane in obliquePlanes {
                    let u = simd_dot(plane.normal, cVec) - plane.offset
                    let v = simd_dot(plane.normal, d)
                    if u < 0 {
                        scaleMax = 0
                        break
                    }
                    if v < 0 {
                        scaleMax = min(scaleMax, u / (-v))
                    }
                }
            }
            if scaleMax < 1.0, scaleMax > 0 {
                leftBound = cVec.x + (leftBound - cVec.x) * scaleMax
                rightBound = cVec.x + (rightBound - cVec.x) * scaleMax
                bottomBound = cVec.y + (bottomBound - cVec.y) * scaleMax
                topBound = cVec.y + (topBound - cVec.y) * scaleMax
            }
        }

        let nx = max(0, min(1, (leftBound - Double(canvas.minX)) / Double(canvas.width)))
        let ny = max(0, min(1, (bottomBound - Double(canvas.minY)) / Double(canvas.height)))
        let nw = max(0, min(1 - nx, (rightBound - leftBound) / Double(canvas.width)))
        let nh = max(0, min(1 - ny, (topBound - bottomBound) / Double(canvas.height)))
        return CGRect(x: nx, y: ny, width: nw, height: nh)
    }

    private static func computeUsesCropMargin(
        segments: [StabilisationSolution.Segment],
        settings: StabilisationSettings,
        sourceExtent: CGRect,
        framing: PictureFraming,
        geometry: PictureGeometry,
        cropBounds: CGRect,
        solvedMinimumZoom: Double
    ) -> Bool {
        guard settings.framing == .cropToFill else { return false }
        let canvas = framing.canvas
        let isCropped = cropBounds.width < canvas.width - 1 || cropBounds.height < canvas.height - 1
        guard isCropped else { return false }

        let fullProbe = BoundaryProbe(
            sourceExtent: sourceExtent,
            framing: framing,
            geometry: geometry,
            cropBounds: canvas
        )
        let sampledWarps = representativeWarps(from: segments, maxSamples: 96)
        var fullZoom = 1.0
        for warp in sampledWarps where !warp.isIdentity {
            let z = fullProbe.requiredZoom(homography: warp.homography, shear: warp.rollingShutterShear)
            if z.isFinite {
                fullZoom = max(fullZoom, z)
            } else {
                fullZoom = max(fullZoom, settings.maxZoom + 0.1)
            }
        }
        return fullZoom > solvedMinimumZoom + 0.005
    }

    private static func representativeWarps(
        from segments: [StabilisationSolution.Segment],
        maxSamples: Int
    ) -> [StabilisationFrameWarp] {
        let total = segments.reduce(0) { $0 + $1.warps.count }
        guard total > 0 else { return [] }
        let strideStep = max(1, total / max(1, maxSamples))
        var result: [StabilisationFrameWarp] = []
        result.reserveCapacity(min(total, maxSamples + segments.count * 2))
        for seg in segments where !seg.warps.isEmpty {
            for idx in stride(from: 0, to: seg.warps.count, by: strideStep) {
                result.append(seg.warps[idx])
            }
            if let last = seg.warps.last {
                result.append(last)
            }
        }
        return result
    }

    // MARK: - O(N) Time-Aware Gaussian Smoother

    private enum BoundaryMode {
        case linearExtrapolate
        case clamp
    }

    private struct LinearBoundaries {
        let aL: Double
        let bL: Double
        let aR: Double
        let bR: Double

        /// Fits least-squares lines on the leading and trailing `window` samples of `values` so
        /// constant-velocity pans extrapolate with 0% drift without locking to single-frame endpoint jitter.
        static func fit(_ values: [Double], window: Int) -> LinearBoundaries {
            let n = values.count
            let m = min(n, max(2, window))
            guard m >= 2 else {
                let v = values.first ?? 0
                return LinearBoundaries(aL: v, bL: 0, aR: v, bR: 0)
            }
            let mf = Double(m)
            let meanX = 0.5 * Double(m - 1)
            let varX = mf * Double(m * m - 1) / 12.0

            var sumYL = 0.0
            var sumXYL = 0.0
            for i in 0..<m {
                let y = values[i]
                sumYL += y
                sumXYL += Double(i) * y
            }
            let meanYL = sumYL / mf
            let bL = varX > 1e-12 ? (sumXYL - mf * meanX * meanYL) / varX : 0
            let aL = meanYL - bL * meanX

            let startR = n - m
            var sumYR = 0.0
            var sumXYR = 0.0
            for i in 0..<m {
                let y = values[startR + i]
                sumYR += y
                sumXYR += Double(i) * y
            }
            let meanYR = sumYR / mf
            let bR = varX > 1e-12 ? (sumXYR - mf * meanX * meanYR) / varX : 0
            // Evaluate right line relative to index `n - 1` (which is local x = m - 1).
            let aR = meanYR + bR * (Double(m - 1) - meanX)
            return LinearBoundaries(aL: aL, bL: bL, aR: aR, bR: bR)
        }

        /// Fits least-squares lines against actual time offsets `(t - t0)` and `(t - t_{n-1})`
        /// for variable-frame-rate trajectories.
        static func fit(_ values: [Double], times: [Double], windowSeconds: Double) -> LinearBoundaries {
            let n = values.count
            guard n >= 2, times.count == n else {
                let v = values.first ?? 0
                return LinearBoundaries(aL: v, bL: 0, aR: v, bR: 0)
            }
            let minSamples = min(n, 3)

            // Leading window: samples within `windowSeconds` of times[0] (at least `minSamples`).
            let t0 = times[0]
            var leftCount = minSamples
            while leftCount < n && (times[leftCount] - t0) <= windowSeconds {
                leftCount += 1
            }
            var sumXL = 0.0
            var sumYL = 0.0
            for i in 0..<leftCount {
                sumXL += times[i] - t0
                sumYL += values[i]
            }
            let meanXL = sumXL / Double(leftCount)
            let meanYL = sumYL / Double(leftCount)
            var varXL = 0.0
            var covXYL = 0.0
            for i in 0..<leftCount {
                let dx = (times[i] - t0) - meanXL
                let dy = values[i] - meanYL
                varXL += dx * dx
                covXYL += dx * dy
            }
            let bL = varXL > 1e-12 ? covXYL / varXL : 0
            let aL = meanYL - bL * meanXL

            // Trailing window: samples within `windowSeconds` of times[n - 1] (at least `minSamples`).
            let tEnd = times[n - 1]
            var rightStart = n - minSamples
            while rightStart > 0 && (tEnd - times[rightStart - 1]) <= windowSeconds {
                rightStart -= 1
            }
            let rightCount = n - rightStart
            var sumXR = 0.0
            var sumYR = 0.0
            for i in rightStart..<n {
                sumXR += times[i] - tEnd
                sumYR += values[i]
            }
            let meanXR = sumXR / Double(rightCount)
            let meanYR = sumYR / Double(rightCount)
            var varXR = 0.0
            var covXYR = 0.0
            for i in rightStart..<n {
                let dx = (times[i] - tEnd) - meanXR
                let dy = values[i] - meanYR
                varXR += dx * dx
                covXYR += dx * dy
            }
            let bR = varXR > 1e-12 ? covXYR / varXR : 0
            let aR = meanYR - bR * meanXR

            return LinearBoundaries(aL: aL, bL: bL, aR: aR, bR: bR)
        }
    }

    /// Maps `strength` in `0...1` to a Gaussian standard deviation in seconds.
    /// At 10% -> ~0.11 s, at 50% -> ~0.37 s, at 70% -> ~0.53 s, at 100% -> ~0.80 s.
    static func smoothingSigmaSeconds(forStrength strength: Double) -> Double {
        let s = max(0, min(1, strength))
        guard s > 1e-6 else { return 0 }
        return 0.08 + 0.72 * pow(s, 1.3)
    }

    /// 3-pass sliding-window Gaussian approximation in O(N) time regardless of filter radius.
    /// Uses antisymmetric point-reflection for camera trajectories so constant-velocity pans have
    /// ~0% endpoint drift, and flat clamping for clamping weights in `[0, 1]`.
    private static func gaussianSmooth(
        _ values: [Double],
        times: [Double],
        sigmaSeconds: Double,
        boundary: BoundaryMode
    ) -> [Double] {
        let n = values.count
        guard n > 1, sigmaSeconds > 0 else { return values }

        // Inspect frame intervals to pick fast CFR prefix-sum path vs VFR two-pointer path.
        var minDt = Double.infinity
        var maxDt = 0.0
        var dtSum = 0.0
        var dtCount = 0
        for i in 1..<n {
            let dt = times[i] - times[i - 1]
            if dt > 1e-6, dt.isFinite {
                minDt = min(minDt, dt)
                maxDt = max(maxDt, dt)
                dtSum += dt
                dtCount += 1
            }
        }
        guard dtCount > 0 else { return values }
        let meanDt = dtSum / Double(dtCount)
        let isUniformRate = maxDt <= minDt * 1.15

        if isUniformRate {
            let sigmaFrames = sigmaSeconds / meanDt
            // 3 passes of box width (2h + 1) has variance h * (h + 1).
            let exactH = sqrt(sigmaFrames * sigmaFrames + 0.25) - 0.5
            let h = max(1, Int(exactH.rounded()))
            let smoothed = threePassBoxFilterUniform(values, halfWidth: h, boundary: boundary)
            if exactH < 1.0 {
                let blend = max(0.0, min(1.0, exactH))
                return zip(values, smoothed).map { $0 + ($1 - $0) * blend }
            }
            return smoothed
        }

        // Variable frame rate: 3-pass O(N) time-windowed Voronoi-weighted sliding average with halfWindow = sigmaSeconds.
        // 3 passes of uniform [-r, +r] have standard deviation r.
        return threePassBoxFilterVFR(
            values,
            times: times,
            halfWindowSeconds: sigmaSeconds,
            meanDt: meanDt,
            boundary: boundary
        )
    }

    @inline(__always)
    private static func sampleExtended(
        _ values: [Double],
        at index: Int,
        boundary: BoundaryMode,
        lines: LinearBoundaries
    ) -> Double {
        let n = values.count
        if index >= 0 && index < n { return values[index] }
        let last = n - 1
        switch boundary {
        case .clamp:
            return index < 0 ? values[0] : values[last]
        case .linearExtrapolate:
            return index < 0
                ? lines.aL + lines.bL * Double(index)
                : lines.aR + lines.bR * Double(index - last)
        }
    }

    private static func threePassBoxFilterUniform(
        _ input: [Double],
        halfWidth h: Int,
        boundary: BoundaryMode
    ) -> [Double] {
        let n = input.count
        let invWindow = 1.0 / Double(2 * h + 1)
        let fitWindow = max(3, 2 * h + 1)
        var current = input
        var next = [Double](repeating: 0, count: n)

        for _ in 0..<3 {
            let lines = boundary == .linearExtrapolate
                ? LinearBoundaries.fit(current, window: fitWindow)
                : LinearBoundaries(aL: 0, bL: 0, aR: 0, bR: 0)
            var sum = 0.0
            for j in -h...h {
                sum += sampleExtended(current, at: j, boundary: boundary, lines: lines)
            }
            next[0] = sum * invWindow
            let interiorStart = min(n, h + 1)
            let interiorEnd = max(interiorStart, n - h)
            if interiorStart > 1 {
                for i in 1..<interiorStart {
                    sum += sampleExtended(current, at: i + h, boundary: boundary, lines: lines)
                    sum -= sampleExtended(current, at: i - 1 - h, boundary: boundary, lines: lines)
                    next[i] = sum * invWindow
                }
            }
            if interiorStart < interiorEnd {
                for i in interiorStart..<interiorEnd {
                    sum += current[i + h] - current[i - 1 - h]
                    next[i] = sum * invWindow
                }
            }
            if interiorEnd < n {
                for i in interiorEnd..<n {
                    sum += sampleExtended(current, at: i + h, boundary: boundary, lines: lines)
                    sum -= sampleExtended(current, at: i - 1 - h, boundary: boundary, lines: lines)
                    next[i] = sum * invWindow
                }
            }
            swap(&current, &next)
        }
        return current
    }

    package static func threePassBoxFilterVFR(
        _ input: [Double],
        times: [Double],
        halfWindowSeconds r: Double,
        meanDt: Double? = nil,
        linearBoundary: Bool = true
    ) -> [Double] {
        var dtSum = 0.0
        var dtCount = 0
        for i in 1..<times.count {
            let dt = times[i] - times[i - 1]
            if dt > 1e-6, dt.isFinite {
                dtSum += dt
                dtCount += 1
            }
        }
        let resolvedMeanDt = meanDt ?? (dtCount > 0 ? dtSum / Double(dtCount) : 1.0 / 30.0)
        return threePassBoxFilterVFR(
            input,
            times: times,
            halfWindowSeconds: r,
            meanDt: resolvedMeanDt,
            boundary: linearBoundary ? .linearExtrapolate : .clamp
        )
    }

    private static func threePassBoxFilterVFR(
        _ input: [Double],
        times: [Double],
        halfWindowSeconds r: Double,
        meanDt: Double,
        boundary: BoundaryMode
    ) -> [Double] {
        let n = input.count
        guard n > 1, r > 0 else { return input }

        let safeMeanDt = max(1e-4, meanDt.isFinite ? meanDt : 1.0 / 30.0)
        let minStep = max(1e-4, 0.25 * safeMeanDt)
        let maxPad = 2048

        // Walk reflected timestamps until reaching strictly past `times[0] - r` and `times[n - 1] + r`,
        // floored by `minStep` and bounded by `maxPad` so duplicate or tiny dt never explodes padding.
        var leftRev: [Double] = []
        let targetLeft = times[0] - r
        var cursorLeft = times[0]
        var stepIdx = 0
        while cursorLeft > targetLeft && leftRev.count < maxPad {
            let rawDt = (stepIdx < n - 1) ? (times[stepIdx + 1] - times[stepIdx]) : safeMeanDt
            let dt = max(minStep, rawDt.isFinite ? rawDt : safeMeanDt)
            cursorLeft -= dt
            leftRev.append(cursorLeft)
            stepIdx += 1
        }
        if cursorLeft > targetLeft {
            cursorLeft = targetLeft - minStep
            leftRev.append(cursorLeft)
        }
        // One extra guard sample beyond `targetLeft` so the boundary Voronoi cell is well-defined.
        leftRev.append(cursorLeft - minStep)
        let padLeft = leftRev.count

        var rightTimes: [Double] = []
        let targetRight = times[n - 1] + r
        var cursorRight = times[n - 1]
        stepIdx = 0
        while cursorRight < targetRight && rightTimes.count < maxPad {
            let rawDt = (stepIdx < n - 1) ? (times[n - 1 - stepIdx] - times[n - 2 - stepIdx]) : safeMeanDt
            let dt = max(minStep, rawDt.isFinite ? rawDt : safeMeanDt)
            cursorRight += dt
            rightTimes.append(cursorRight)
            stepIdx += 1
        }
        if cursorRight < targetRight {
            cursorRight = targetRight + minStep
            rightTimes.append(cursorRight)
        }
        rightTimes.append(cursorRight + minStep)
        let padRight = rightTimes.count

        let total = padLeft + n + padRight
        var extTimes = [Double](repeating: 0, count: total)
        for j in 0..<padLeft {
            extTimes[j] = leftRev[padLeft - 1 - j]
        }
        for i in 0..<n {
            extTimes[padLeft + i] = times[i]
        }
        for j in 0..<padRight {
            extTimes[padLeft + n + j] = rightTimes[j]
        }

        // Voronoi intervals `[cellStart[k], cellEnd[k]]` partition time with zero gaps and zero overlaps.
        // Interior width is `0.5 * (t_{k+1} - t_{k-1})`, eliminating density bias across VFR rate transitions.
        var cellStart = [Double](repeating: 0, count: total)
        var cellEnd = [Double](repeating: 0, count: total)
        var weights = [Double](repeating: 0, count: total)
        var prefixW = [Double](repeating: 0, count: total + 1)
        for k in 0..<total {
            let lo = k == 0
                ? extTimes[0] - 0.5 * max(0, extTimes[1] - extTimes[0])
                : 0.5 * (extTimes[k - 1] + extTimes[k])
            let hi = k == total - 1
                ? extTimes[total - 1] + 0.5 * max(0, extTimes[total - 1] - extTimes[total - 2])
                : 0.5 * (extTimes[k] + extTimes[k + 1])
            let w = max(0, hi - lo)
            cellStart[k] = lo
            cellEnd[k] = hi
            weights[k] = w
            prefixW[k + 1] = prefixW[k] + w
        }

        let fitWindowSeconds = max(2.0 * r, 3.0 * safeMeanDt)
        var current = input
        var extValues = [Double](repeating: 0, count: total)
        var prefixWV = [Double](repeating: 0, count: total + 1)
        var next = [Double](repeating: 0, count: n)

        for _ in 0..<3 {
            let lines = boundary == .linearExtrapolate
                ? LinearBoundaries.fit(current, times: times, windowSeconds: fitWindowSeconds)
                : LinearBoundaries(aL: 0, bL: 0, aR: 0, bR: 0)
            for j in 0..<padLeft {
                extValues[j] = boundary == .linearExtrapolate
                    ? lines.aL + lines.bL * (extTimes[j] - times[0])
                    : current[0]
            }
            for i in 0..<n {
                extValues[padLeft + i] = current[i]
            }
            for j in 0..<padRight {
                let idx = padLeft + n + j
                extValues[idx] = boundary == .linearExtrapolate
                    ? lines.aR + lines.bR * (extTimes[idx] - times[n - 1])
                    : current[n - 1]
            }

            prefixWV[0] = 0
            for k in 0..<total {
                prefixWV[k + 1] = prefixWV[k] + weights[k] * extValues[k]
            }

            var left = 0
            var right = 0
            for i in 0..<n {
                let centerT = times[i]
                let loT = centerT - r
                let hiT = centerT + r
                while left < total && cellEnd[left] <= loT {
                    left += 1
                }
                if right < left { right = left }
                while right < total && cellStart[right] < hiT {
                    right += 1
                }
                if left >= right {
                    next[i] = current[i]
                } else if right == left + 1 {
                    next[i] = extValues[left]
                } else {
                    var num = prefixWV[right - 1] - prefixWV[left + 1]
                    var den = prefixW[right - 1] - prefixW[left + 1]
                    let wL = max(0, min(cellEnd[left], hiT) - max(cellStart[left], loT))
                    num += wL * extValues[left]
                    den += wL
                    let rIdx = right - 1
                    let wR = max(0, min(cellEnd[rIdx], hiT) - max(cellStart[rIdx], loT))
                    num += wR * extValues[rIdx]
                    den += wR
                    next[i] = den > 1e-12 ? num / den : current[i]
                }
            }
            swap(&current, &next)
        }
        return current
    }
}
