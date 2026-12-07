import CoreGraphics
import CoreMedia
import Foundation
import Vision

/// ROI-zoomed SAM 2.1 + `VNTrackObjectRequest` + discriminative color/appearance tracker
/// for Click smart masks on real video (`>= 256 px`).
///
/// Why this exists alongside the optical-flow fallback:
/// - Small moving targets (e.g., a 40×55 px bumblebee in 720p/4K footage) occupy ~1–2 feature
///   cells in full-frame SAM 2.1's `64×64` embedding and wash out under coarse full-frame
///   optical flow.
/// - Cropping a native-resolution square ROI (`3.5–4.5×` target size, min `224 px`) around the
///   tracked box magnifies small targets to ~200–300 px inside SAM 2.1's `1024×1024` input.
/// - Combining `VNTrackObjectRequest` (~1.5 ms/frame), an O(1) integral-image discriminative
///   foreground-vs-background color appearance searcher (automatically recovering after multi-frame
///   occlusions without permanently killing the track), and periodic ROI-cropped SAM 2.1 keyframes
///   tracks small and medium objects continuously across full clips in seconds rather than minutes.
package enum ClickROIVideoTracker {

    /// Minimum frame dimension required to activate the ROI/Vision/Appearance tracker.
    /// Tiny synthetic unit-test clips (`64×36`) continue using the lightweight flow path.
    package static let minimumFrameDimension = 256

    /// Normalised box side threshold below which SAM 2.1 runs on a zoomed ROI crop instead of
    /// the full frame.
    private static let roiZoomBoxThreshold: Double = 0.38

    /// Minimum square ROI crop side in pixels.
    private static let minimumROISide: Int = 224

    /// Run ROI SAM 2.1 silhouette refinement every N frames (or immediately on large displacement / recovery).
    /// 24 frames (~0.8s at 30fps) keeps Vision + Appearance tracking fast (~10-15s for 240 frames)
    /// while refreshing the silhouette often enough to stay crisp through pose changes and takeoff.
    private static let samKeyframeInterval: Int = 24

    /// Number of consecutive occluded frames to coast smoothly before emitting empty masks
    /// while continuing local re-acquisition search on every subsequent frame.
    private static let coastOcclusionFrames: Int = 3

    // MARK: - Appearance Model

    /// Multi-cue discriminative colour & luminance model extracted from the clean anchor mask.
    package struct AppearanceModel: Sendable {
        static let histSide = 8
        static let histSize = histSide * histSide * histSide // 512 bins
        static let patchSide = 12

        let anchorBox: CGRect       // top-left normalised [0, 1]
        let anchorArea: Int         // pixel count >= 128 at tracking resolution
        let fgHist: [Float]         // L1-normalised 8×8×8 RGB histogram of foreground pixels
        let discWeights: [Float]    // per-bin foreground likelihood in [0, 1]: fg / (fg + bg)
        let fgMeanLuma: Float
        let bgMeanLuma: Float
        let lumaPatch: [Float]      // 12×12 zero-mean unit-norm luminance patch of anchorBox
        let anchorSelfScore: Double // scoreBox(anchorBox, mask: anchorMask) baseline for relative gating

        static func extract(
            from rgba: [UInt8],
            width: Int,
            height: Int,
            mask: [UInt8]
        ) -> AppearanceModel? {
            guard width > 0, height > 0,
                  rgba.count >= width * height * 4,
                  mask.count >= width * height else { return nil }

            guard let (box, area) = tightBoundsAndArea(of: mask, width: width, height: height),
                  area >= 12 else { return nil }

            let minX = Int(floor(box.minX * Double(width)))
            let maxX = min(width - 1, Int(ceil(box.maxX * Double(width))))
            let minY = Int(floor(box.minY * Double(height)))
            let maxY = min(height - 1, Int(ceil(box.maxY * Double(height))))

            // Background ring: expand box by 1.25× on each side, excluding foreground pixels.
            let padX = max(12, Int(Double(maxX - minX + 1) * 1.25))
            let padY = max(12, Int(Double(maxY - minY + 1) * 1.25))
            let ringMinX = max(0, minX - padX)
            let ringMaxX = min(width - 1, maxX + padX)
            let ringMinY = max(0, minY - padY)
            let ringMaxY = min(height - 1, maxY + padY)

            var fgCounts = [Float](repeating: 0, count: histSize)
            var bgCounts = [Float](repeating: 0, count: histSize)
            var fgTotal: Float = 0
            var bgTotal: Float = 0
            var fgLumaSum: Double = 0
            var bgLumaSum: Double = 0

            for y in ringMinY...ringMaxY {
                let rowOff = y * width
                for x in ringMinX...ringMaxX {
                    let idx = rowOff + x
                    let pOff = idx * 4
                    let r = rgba[pOff]
                    let g = rgba[pOff + 1]
                    let b = rgba[pOff + 2]
                    let bin = ((Int(r >> 5) << 6) | (Int(g >> 5) << 3) | Int(b >> 5))
                    let luma = 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
                    if mask[idx] >= 128 {
                        fgCounts[bin] += 1
                        fgTotal += 1
                        fgLumaSum += luma
                    } else if mask[idx] < 32 {
                        bgCounts[bin] += 1
                        bgTotal += 1
                        bgLumaSum += luma
                    }
                }
            }
            guard fgTotal >= 12 else { return nil }

            var fgHist = [Float](repeating: 0, count: histSize)
            var discWeights = [Float](repeating: 0, count: histSize)
            let invFg = 1.0 / fgTotal
            let invBg = bgTotal > 0 ? (1.0 / bgTotal) : 0
            for i in 0..<histSize {
                let pFg = fgCounts[i] * invFg
                let pBg = bgCounts[i] * invBg
                fgHist[i] = pFg
                // Emphasise bins that are genuinely characteristic of the object vs its surroundings.
                let denom = pFg + pBg + 1e-4
                let raw = pFg / denom
                // Softly lift strong foreground bins and suppress background-dominated bins.
                discWeights[i] = pFg > 1e-5 ? raw : 0
            }

            let patch = extractNormalizedLumaPatch(
                rgba: rgba, width: width, height: height, box: box
            )
            let preliminary = AppearanceModel(
                anchorBox: box,
                anchorArea: area,
                fgHist: fgHist,
                discWeights: discWeights,
                fgMeanLuma: Float(fgLumaSum / Double(fgTotal)),
                bgMeanLuma: bgTotal > 0 ? Float(bgLumaSum / Double(bgTotal)) : 128,
                lumaPatch: patch,
                anchorSelfScore: 1.0
            )
            let selfScore = max(0.35, preliminary.scoreBox(box, in: rgba, width: width, height: height))
            return AppearanceModel(
                anchorBox: box,
                anchorArea: area,
                fgHist: fgHist,
                discWeights: discWeights,
                fgMeanLuma: preliminary.fgMeanLuma,
                bgMeanLuma: preliminary.bgMeanLuma,
                lumaPatch: patch,
                anchorSelfScore: selfScore
            )
        }

        /// Scores a candidate bounding box on `rgba` in `[0, 1]`.
        /// Combines interior Bhattacharyya colour-histogram similarity, discriminative
        /// foreground-vs-background colour ratio, luminance match, and patch correlation
        /// so an empty flower/background left behind by a departing object scores low.
        func scoreBox(_ box: CGRect, in rgba: [UInt8], width: Int, height: Int, mask: [UInt8]? = nil) -> Double {
            // When evaluating an unmasked box, inset 12% so surrounding background clutter at box corners
            // doesn't dilute foreground purity (e.g. bright lavender petals around a dark bee).
            let evalBox: CGRect
            if mask == nil {
                let ix = box.width * 0.12
                let iy = box.height * 0.12
                evalBox = CGRect(
                    x: box.minX + ix,
                    y: box.minY + iy,
                    width: max(0.004, box.width - 2 * ix),
                    height: max(0.004, box.height - 2 * iy)
                )
            } else {
                evalBox = box
            }
            let x0 = max(0, min(width - 1, Int(floor(evalBox.minX * Double(width)))))
            let x1 = max(x0, min(width - 1, Int(ceil(evalBox.maxX * Double(width)))))
            let y0 = max(0, min(height - 1, Int(floor(evalBox.minY * Double(height)))))
            let y1 = max(y0, min(height - 1, Int(ceil(evalBox.maxY * Double(height)))))

            let stepX = max(1, (x1 - x0) / 20)
            let stepY = max(1, (y1 - y0) / 20)
            var candHist = [Float](repeating: 0, count: Self.histSize)
            var count: Float = 0
            var discSum: Float = 0
            var lumaSum: Float = 0

            var y = y0
            while y <= y1 {
                let rowOff = y * width
                var x = x0
                while x <= x1 {
                    let idx = rowOff + x
                    if let mask, mask[idx] < 128 {
                        x += stepX
                        continue
                    }
                    let pOff = idx * 4
                    let r = rgba[pOff]
                    let g = rgba[pOff + 1]
                    let b = rgba[pOff + 2]
                    let bin = ((Int(r >> 5) << 6) | (Int(g >> 5) << 3) | Int(b >> 5))
                    candHist[bin] += 1
                    discSum += discWeights[bin]
                    lumaSum += 0.2126 * Float(r) + 0.7152 * Float(g) + 0.0722 * Float(b)
                    count += 1
                    x += stepX
                }
                y += stepY
            }
            guard count >= 4 else { return 0 }

            let invCount = 1.0 / count
            var bhattacharyya: Float = 0
            for i in 0..<Self.histSize {
                let c = candHist[i] * invCount
                if c > 0 && fgHist[i] > 0 {
                    bhattacharyya += sqrt(c * fgHist[i])
                }
            }
            let meanDisc = discSum * invCount
            let candMeanLuma = lumaSum * invCount
            // Strong luminance-contrast gate when foreground and background differ in brightness.
            let fgBgContrast = abs(fgMeanLuma - bgMeanLuma)
            let lumaPenalty: Double
            if fgBgContrast > 25 {
                let lumaErr = abs(Double(candMeanLuma - fgMeanLuma))
                lumaPenalty = exp(-lumaErr / max(38.0, Double(fgBgContrast) * 0.75))
            } else {
                lumaPenalty = 1.0
            }

            let candPatch = Self.extractNormalizedLumaPatch(rgba: rgba, width: width, height: height, box: box)
            var ncc: Float = 0
            for i in 0..<lumaPatch.count {
                ncc += lumaPatch[i] * candPatch[i]
            }
            let nccNorm = Double(max(0, (ncc + 1) * 0.5))

            // Weighted blend modulated by luminance match so an empty bright background never scores like a dark subject.
            let colorCue = 0.45 * Double(bhattacharyya) + 0.45 * Double(meanDisc) + 0.10 * nccNorm
            return colorCue * (0.35 + 0.65 * lumaPenalty)
        }

        /// Fast O(1)-per-window local re-acquisition search using a 2D summed-area table over
        /// `discWeights` inside `[predictedCenter ± searchRadius]`, followed by full multi-cue
        /// re-ranking of the top spatial peaks.
        func searchLocal(
            in rgba: [UInt8],
            width: Int,
            height: Int,
            predictedCenter: CGPoint,
            referenceBox: CGRect,
            searchRadiusNorm: Double
        ) -> (box: CGRect, score: Double)? {
            let boxW = max(8, Int((referenceBox.width * Double(width)).rounded()))
            let boxH = max(8, Int((referenceBox.height * Double(height)).rounded()))
            let radX = max(boxW * 2, Int((searchRadiusNorm * Double(width)).rounded()))
            let radY = max(boxH * 2, Int((searchRadiusNorm * Double(height)).rounded()))
            let cx = Int((predictedCenter.x * Double(width)).rounded())
            let cy = Int((predictedCenter.y * Double(height)).rounded())

            let roiMinX = max(0, cx - radX)
            let roiMaxX = min(width, cx + radX)
            let roiMinY = max(0, cy - radY)
            let roiMaxY = min(height, cy + radY)
            let roiW = roiMaxX - roiMinX
            let roiH = roiMaxY - roiMinY
            guard roiW > boxW + 2, roiH > boxH + 2 else { return nil }

            // Build 2D integral image of discriminative foreground weights inside the search ROI.
            let satW = roiW + 1
            var sat = [Float](repeating: 0, count: (roiH + 1) * satW)
            for ry in 0..<roiH {
                let srcRow = (roiMinY + ry) * width + roiMinX
                let dstRow = (ry + 1) * satW
                let prevRow = ry * satW
                var rowSum: Float = 0
                for rx in 0..<roiW {
                    let pOff = (srcRow + rx) * 4
                    let bin = ((Int(rgba[pOff] >> 5) << 6) | (Int(rgba[pOff + 1] >> 5) << 3) | Int(rgba[pOff + 2] >> 5))
                    rowSum += discWeights[bin]
                    sat[dstRow + rx + 1] = sat[prevRow + rx + 1] + rowSum
                }
            }

            // Evaluate sliding windows across 3 compact scales (0.85×, 1.0×, 1.2×) to keep
            // well-separated candidate peaks.
            let scales: [Double] = [0.85, 1.0, 1.2]
            struct Peak { let box: CGRect; let fastScore: Double }
            var topPeaks: [Peak] = []
            topPeaks.reserveCapacity(12)

            let invRad = 1.0 / max(1e-4, searchRadiusNorm)
            for scale in scales {
                let sw = max(8, min(roiW - 1, Int((Double(boxW) * scale).rounded())))
                let sh = max(8, min(roiH - 1, Int((Double(boxH) * scale).rounded())))
                let strideX = max(3, sw / 5)
                let strideY = max(3, sh / 5)
                let invArea = 1.0 / Float(sw * sh)

                var sy = 0
                while sy + sh <= roiH {
                    let rowTop = sy * satW
                    let rowBot = (sy + sh) * satW
                    var sx = 0
                    while sx + sw <= roiW {
                        let sum = sat[rowBot + sx + sw] - sat[rowTop + sx + sw] - sat[rowBot + sx] + sat[rowTop + sx]
                        let mean = Double(sum * invArea)
                        if mean > 0.14 {
                            let gx = Double(roiMinX + sx) / Double(width)
                            let gy = Double(roiMinY + sy) / Double(height)
                            let gw = Double(sw) / Double(width)
                            let gh = Double(sh) / Double(height)
                            let candCenter = CGPoint(x: gx + gw * 0.5, y: gy + gh * 0.5)
                            let dist = hypot(candCenter.x - predictedCenter.x, candCenter.y - predictedCenter.y) * invRad
                            // Mild spatial proximity prior keeps lock on the chosen bee when a second bee enters.
                            let fast = mean * (1.0 - 0.18 * min(1.0, dist))
                            if topPeaks.count < 10 || fast > (topPeaks.last?.fastScore ?? 0) {
                                let candBox = CGRect(x: gx, y: gy, width: gw, height: gh)
                                // Non-max suppress overlapping peaks from the same object.
                                if let existingIdx = topPeaks.firstIndex(where: { boxIoU($0.box, candBox) > 0.35 }) {
                                    if fast > topPeaks[existingIdx].fastScore {
                                        topPeaks[existingIdx] = Peak(box: candBox, fastScore: fast)
                                        topPeaks.sort { $0.fastScore > $1.fastScore }
                                    }
                                } else {
                                    topPeaks.append(Peak(box: candBox, fastScore: fast))
                                    topPeaks.sort { $0.fastScore > $1.fastScore }
                                    if topPeaks.count > 10 { topPeaks.removeLast() }
                                }
                            }
                        }
                        sx += strideX
                    }
                    sy += strideY
                }
            }

            var bestBox: CGRect?
            var bestScore: Double = 0
            for peak in topPeaks {
                let fullScore = scoreBox(peak.box, in: rgba, width: width, height: height)
                let candCenter = CGPoint(x: peak.box.midX, y: peak.box.midY)
                let dist = hypot(candCenter.x - predictedCenter.x, candCenter.y - predictedCenter.y) * invRad
                let combined = fullScore * (1.0 - 0.15 * min(1.0, dist))
                if combined > bestScore {
                    bestScore = combined
                    bestBox = peak.box
                }
            }
            guard let bestBox else { return nil }
            return (bestBox, bestScore)
        }

        private static func extractNormalizedLumaPatch(
            rgba: [UInt8], width: Int, height: Int, box: CGRect
        ) -> [Float] {
            let n = patchSide
            var patch = [Float](repeating: 0, count: n * n)
            var sum: Float = 0
            for py in 0..<n {
                let ny = box.minY + (Double(py) + 0.5) / Double(n) * box.height
                let y = max(0, min(height - 1, Int((ny * Double(height)).rounded(.down))))
                let rowOff = y * width
                for px in 0..<n {
                    let nx = box.minX + (Double(px) + 0.5) / Double(n) * box.width
                    let x = max(0, min(width - 1, Int((nx * Double(width)).rounded(.down))))
                    let pOff = (rowOff + x) * 4
                    let luma = 0.2126 * Float(rgba[pOff]) + 0.7152 * Float(rgba[pOff + 1]) + 0.0722 * Float(rgba[pOff + 2])
                    patch[py * n + px] = luma
                    sum += luma
                }
            }
            let mean = sum / Float(patch.count)
            var normSq: Float = 0
            for i in patch.indices {
                let d = patch[i] - mean
                patch[i] = d
                normSq += d * d
            }
            let invNorm = normSq > 1e-4 ? (1.0 / sqrt(normSq)) : 0
            for i in patch.indices {
                patch[i] *= invNorm
            }
            return patch
        }
    }

    // MARK: - Image / Geometry Helpers

    package static func extractRGBA(from image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let ok = rgba.withUnsafeMutableBytes { dst -> Bool in
            guard let ctx = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? rgba : nil
    }

    package static func tightBoundsAndArea(
        of mask: [UInt8], width: Int, height: Int, threshold: UInt8 = 128
    ) -> (box: CGRect, area: Int)? {
        guard width > 0, height > 0, mask.count >= width * height else { return nil }
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        var area = 0
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                if mask[row + x] >= threshold {
                    area += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard area > 0, maxX >= minX, maxY >= minY else { return nil }
        let box = CGRect(
            x: Double(minX) / Double(width),
            y: Double(minY) / Double(height),
            width: Double(maxX - minX + 1) / Double(width),
            height: Double(maxY - minY + 1) / Double(height)
        )
        return (box, area)
    }

    /// Shifts and scales `sourceMask` from `fromBox` into `toBox` (both top-left normalised)
    /// using bilinear interpolation in <0.5 ms.
    package static func warpMaskByBox(
        _ sourceMask: [UInt8],
        width: Int,
        height: Int,
        from fromBox: CGRect,
        to toBox: CGRect
    ) -> [UInt8] {
        guard fromBox.width > 1e-5, fromBox.height > 1e-5,
              toBox.width > 1e-5, toBox.height > 1e-5 else {
            return sourceMask
        }
        var out = [UInt8](repeating: 0, count: width * height)
        let dstMinX = max(0, Int(floor(toBox.minX * Double(width))) - 2)
        let dstMaxX = min(width - 1, Int(ceil(toBox.maxX * Double(width))) + 2)
        let dstMinY = max(0, Int(floor(toBox.minY * Double(height))) - 2)
        let dstMaxY = min(height - 1, Int(ceil(toBox.maxY * Double(height))) + 2)
        guard dstMaxX >= dstMinX, dstMaxY >= dstMinY else { return out }

        let invDstW = 1.0 / (toBox.width * Double(width))
        let invDstH = 1.0 / (toBox.height * Double(height))
        let srcOriginX = fromBox.minX * Double(width)
        let srcOriginY = fromBox.minY * Double(height)
        let srcSpanW = fromBox.width * Double(width)
        let srcSpanH = fromBox.height * Double(height)
        let dstOriginX = toBox.minX * Double(width)
        let dstOriginY = toBox.minY * Double(height)

        for dy in dstMinY...dstMaxY {
            let v = (Double(dy) + 0.5 - dstOriginY) * invDstH
            let syF = srcOriginY + v * srcSpanH - 0.5
            let sy0 = Int(floor(syF))
            let sy1 = sy0 + 1
            guard sy1 >= 0, sy0 < height else { continue }
            let fy = syF - Double(sy0)
            let cy0 = max(0, min(height - 1, sy0))
            let cy1 = max(0, min(height - 1, sy1))
            let r0 = cy0 * width
            let r1 = cy1 * width
            let dstRow = dy * width

            for dx in dstMinX...dstMaxX {
                let u = (Double(dx) + 0.5 - dstOriginX) * invDstW
                let sxF = srcOriginX + u * srcSpanW - 0.5
                let sx0 = Int(floor(sxF))
                let sx1 = sx0 + 1
                guard sx1 >= 0, sx0 < width else { continue }
                let fx = sxF - Double(sx0)
                let cx0 = max(0, min(width - 1, sx0))
                let cx1 = max(0, min(width - 1, sx1))
                let top = Double(sourceMask[r0 + cx0]) * (1 - fx) + Double(sourceMask[r0 + cx1]) * fx
                let bot = Double(sourceMask[r1 + cx0]) * (1 - fx) + Double(sourceMask[r1 + cx1]) * fx
                let val = top * (1 - fy) + bot * fy
                out[dstRow + dx] = UInt8(min(255, max(0, Int(val.rounded()))))
            }
        }
        return out
    }

    private static func boxIoU(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = a.width * a.height + b.width * b.height - interArea
        return unionArea > 1e-9 ? interArea / unionArea : 0
    }

    private static func topLeftToVision(_ box: CGRect) -> CGRect {
        let x = max(0.0, min(0.99, box.minX))
        let yTop = max(0.0, min(0.99, box.minY))
        let w = max(0.01, min(1.0 - x, box.width))
        let h = max(0.01, min(1.0 - yTop, box.height))
        return CGRect(x: x, y: max(0.0, 1.0 - (yTop + h)), width: w, height: h)
    }

    private static func visionToTopLeft(_ box: CGRect) -> CGRect {
        let x = max(0.0, min(0.99, box.minX))
        let w = max(0.005, min(1.0 - x, box.width))
        let h = max(0.005, min(1.0, box.height))
        let yTop = max(0.0, min(1.0 - h, 1.0 - (box.minY + h)))
        return CGRect(x: x, y: yTop, width: w, height: h)
    }

    private static func paddedBox(_ box: CGRect, factor: Double) -> CGRect {
        let dw = box.width * factor
        let dh = box.height * factor
        let x0 = max(0.0, box.minX - dw)
        let y0 = max(0.0, box.minY - dh)
        let x1 = min(1.0, box.maxX + dw)
        let y1 = min(1.0, box.maxY + dh)
        return CGRect(x: x0, y: y0, width: max(0.005, x1 - x0), height: max(0.005, y1 - y0))
    }

    // MARK: - ROI-Cropped SAM 2.1 Helper

    /// Runs SAM 2.1 on a zoomed native-resolution square ROI around `focusBox` when the target is
    /// small (`max(w, h) < 0.38`), pasting the crisp high-resolution ROI matte back into full frame.
    /// Falls back to full-frame SAM 2.1 for large targets.
    package static func samPixelsWithROI(
        prompts: [SmartMaskPrompt],
        focusBox: CGRect?,
        image: CGImage,
        imageKey: String,
        samProvider: SAM2MatteProvider
    ) async throws -> [UInt8]? {
        let width = image.width
        let height = image.height
        let valid = prompts.filter { $0.isValid }
        guard !valid.isEmpty else { return nil }

        if let box = focusBox,
           max(box.width, box.height) < roiZoomBoxThreshold,
           width >= minimumFrameDimension,
           height >= minimumFrameDimension {
            let maxSidePx = max(box.width * Double(width), box.height * Double(height))
            let desiredSide = max(minimumROISide, Int((maxSidePx * 4.5).rounded()))
            let cropSide = min(min(width, height), desiredSide)
            let centerX = box.midX * Double(width)
            let centerY = box.midY * Double(height)
            let rx = max(0, min(width - cropSide, Int((centerX - Double(cropSide) * 0.5).rounded())))
            let ry = max(0, min(height - cropSide, Int((centerY - Double(cropSide) * 0.5).rounded())))
            let cropRect = CGRect(x: rx, y: ry, width: cropSide, height: cropSide)

            if let roiCG = image.cropping(to: cropRect) {
                var roiPrompts: [SmartMaskPrompt] = []
                roiPrompts.reserveCapacity(valid.count)
                let invSide = 1.0 / Double(cropSide)
                for p in valid {
                    switch p.kind {
                    case let .point(x, y, positive):
                        let px = x * Double(width) - Double(rx)
                        let py = y * Double(height) - Double(ry)
                        if px >= 0, px <= Double(cropSide), py >= 0, py <= Double(cropSide) {
                            let nx = min(0.99, max(0.01, px * invSide))
                            let ny = min(0.99, max(0.01, py * invSide))
                            roiPrompts.append(SmartMaskPrompt(kind: .point(x: nx, y: ny, positive: positive)))
                        }
                    case let .box(x, y, w, h):
                        let bx0 = max(0.0, x * Double(width) - Double(rx))
                        let by0 = max(0.0, y * Double(height) - Double(ry))
                        let bx1 = min(Double(cropSide), (x + w) * Double(width) - Double(rx))
                        let by1 = min(Double(cropSide), (y + h) * Double(height) - Double(ry))
                        if bx1 > bx0 + 2, by1 > by0 + 2 {
                            let nx = min(0.98, max(0.01, bx0 * invSide))
                            let ny = min(0.98, max(0.01, by0 * invSide))
                            let nw = min(0.98, max(0.01, (bx1 - bx0) * invSide))
                            let nh = min(0.98, max(0.01, (by1 - by0) * invSide))
                            roiPrompts.append(SmartMaskPrompt(kind: .box(x: nx, y: ny, width: nw, height: nh)))
                        }
                    }
                }
                if !roiPrompts.isEmpty {
                    let roiKey = "\(imageKey)|roi:\(rx),\(ry),\(cropSide)"
                    let result = try await samProvider.matte(
                        prompts: roiPrompts, image: roiCG, imageCacheKey: roiKey
                    )
                    if let roiBytes = SmartMatteRefinement.extractGray8(from: result.image),
                       roiBytes.count == cropSide * cropSide {
                        var full = [UInt8](repeating: 0, count: width * height)
                        for y in 0..<cropSide {
                            let dstOff = (ry + y) * width + rx
                            let srcOff = y * cropSide
                            full.replaceSubrange(dstOff..<(dstOff + cropSide), with: roiBytes[srcOff..<(srcOff + cropSide)])
                        }
                        return full
                    }
                }
            }
        }

        // Full-frame fallback for large objects.
        let result = try await samProvider.matte(
            prompts: valid, image: image, imageCacheKey: imageKey
        )
        return SmartMatteRefinement.extractGray8(from: result.image)
    }

    // MARK: - Per-Direction Pass Engine

    /// Stateful directional tracker (`forward` or `backward`) combining `VNTrackObjectRequest`,
    /// discriminative appearance verification / integral-image re-acquisition, and ROI-cropped SAM 2.1.
    package final class DirectionalPass {
        private let width: Int
        private let height: Int
        private let appearance: AppearanceModel
        private var sequenceHandler = VNSequenceRequestHandler()
        private var visionObs: VNDetectedObjectObservation?
        private var lastGoodBox: CGRect
        private var lastGoodPixels: [UInt8]
        private var lastCenter: CGPoint
        private var vx: Double = 0
        private var vy: Double = 0
        private var stepsSinceSAM: Int = 0
        private var occlusionFrames: Int = 0
        private var isOccluded: Bool = false

        init(width: Int, height: Int, appearance: AppearanceModel, anchorPixels: [UInt8]) {
            self.width = width
            self.height = height
            self.appearance = appearance
            self.lastGoodBox = appearance.anchorBox
            self.lastGoodPixels = anchorPixels
            self.lastCenter = CGPoint(x: appearance.anchorBox.midX, y: appearance.anchorBox.midY)
            self.visionObs = VNDetectedObjectObservation(
                boundingBox: ClickROIVideoTracker.topLeftToVision(
                    ClickROIVideoTracker.paddedBox(appearance.anchorBox, factor: 0.15)
                )
            )
        }

        func reseed(box: CGRect, pixels: [UInt8]) {
            lastGoodBox = box
            lastGoodPixels = pixels
            lastCenter = CGPoint(x: box.midX, y: box.midY)
            vx = 0
            vy = 0
            stepsSinceSAM = 0
            occlusionFrames = 0
            isOccluded = false
            sequenceHandler = VNSequenceRequestHandler()
            visionObs = VNDetectedObjectObservation(
                boundingBox: ClickROIVideoTracker.topLeftToVision(
                    ClickROIVideoTracker.paddedBox(box, factor: 0.15)
                )
            )
        }

        func step(
            frame: SmartMaskTracker.DecodedVideoFrame,
            prompts: [SmartMaskPrompt],
            keyframeTolerance: Double,
            samProvider: SAM2MatteProvider,
            imageKey: String
        ) async throws -> [UInt8] {
            let currTime = frame.pts.seconds
            let emptyPixels = [UInt8](repeating: 0, count: width * height)

            // 1. Explicit user correction keyframe always wins.
            if let correction = SmartMaskResolver.keyframePrompts(
                prompts, atFrameTime: currTime, tolerance: keyframeTolerance
            ), !correction.isEmpty {
                let focus = correction.compactMap { p -> CGRect? in
                    switch p.kind {
                    case let .box(x, y, w, h): return CGRect(x: x, y: y, width: w, height: h)
                    case let .point(x, y, positive) where positive:
                        return CGRect(x: max(0, x - lastGoodBox.width * 0.5),
                                      y: max(0, y - lastGoodBox.height * 0.5),
                                      width: lastGoodBox.width, height: lastGoodBox.height)
                    default: return nil
                    }
                }.first
                if let corrected = try await ClickROIVideoTracker.samPixelsWithROI(
                    prompts: correction, focusBox: focus, image: frame.image,
                    imageKey: imageKey, samProvider: samProvider
                ), let (cBox, cArea) = ClickROIVideoTracker.tightBoundsAndArea(of: corrected, width: width, height: height),
                   cArea > 0 {
                    reseed(box: cBox, pixels: corrected)
                    return corrected
                }
            }

            guard let rgba = ClickROIVideoTracker.extractRGBA(from: frame.image) else {
                return isOccluded ? emptyPixels : lastGoodPixels
            }

            let predictedCenter = CGPoint(
                x: min(0.98, max(0.02, lastCenter.x + vx)),
                y: min(0.98, max(0.02, lastCenter.y + vy))
            )

            // 2. Fast Vision object-box tracker (~1.5 ms).
            var trackedBox: CGRect?
            var visionConf: Double = 0
            if !isOccluded, let obs = visionObs {
                let req = VNTrackObjectRequest(detectedObjectObservation: obs)
                req.trackingLevel = .accurate
                do {
                    try sequenceHandler.perform([req], on: frame.image)
                    if let res = req.results?.first as? VNDetectedObjectObservation {
                        visionConf = Double(res.confidence)
                        let rawTL = ClickROIVideoTracker.visionToTopLeft(res.boundingBox)
                        // Remove the 15% Vision context padding to get the tight object estimate.
                        let unpaddedW = rawTL.width / 1.30
                        let unpaddedH = rawTL.height / 1.30
                        let tightEst = CGRect(
                            x: max(0, min(1 - unpaddedW, rawTL.midX - unpaddedW * 0.5)),
                            y: max(0, min(1 - unpaddedH, rawTL.midY - unpaddedH * 0.5)),
                            width: unpaddedW,
                            height: unpaddedH
                        )
                        // Reject wild scale explosions or collapses.
                        let wRatio = tightEst.width / max(1e-4, appearance.anchorBox.width)
                        let hRatio = tightEst.height / max(1e-4, appearance.anchorBox.height)
                        if visionConf >= 0.30,
                           wRatio >= 0.30, wRatio <= 3.2,
                           hRatio >= 0.30, hRatio <= 3.2 {
                            trackedBox = tightEst
                            visionObs = res
                        }
                    }
                } catch {
                    // Fall through to appearance search.
                }
            }

            // 3. Appearance verification + fast O(1) integral-image local re-acquisition search.
            // Compare against the anchor's own appearance score so a stationary background/flower
            // left behind when the object jumps away triggers immediate re-acquisition (<1 ms).
            var visionAppScore: Double = 0
            if let tb = trackedBox {
                visionAppScore = appearance.scoreBox(tb, in: rgba, width: width, height: height)
            }
            let relScore = visionAppScore / max(0.35, appearance.anchorSelfScore)

            var reacquired = false
            let periodicDriftCheck = (stepsSinceSAM > 0 && stepsSinceSAM % 10 == 0) && relScore < 0.72
            let needsSearch = isOccluded || trackedBox == nil || visionConf < 0.35 || relScore < 0.56 || periodicDriftCheck
            if needsSearch {
                let baseRad = relScore < 0.52 ? 0.22 : 0.14
                let searchRad = min(0.38, max(baseRad, baseRad + 0.015 * Double(occlusionFrames)))
                if let found = appearance.searchLocal(
                    in: rgba,
                    width: width,
                    height: height,
                    predictedCenter: predictedCenter,
                    referenceBox: appearance.anchorBox,
                    searchRadiusNorm: searchRad
                ) {
                    let foundRel = found.score / max(0.35, appearance.anchorSelfScore)
                    let accept: Bool
                    if isOccluded || trackedBox == nil {
                        accept = foundRel >= 0.54 && found.score >= 0.30
                    } else if relScore < 0.52 {
                        accept = foundRel >= 0.54 && found.score >= visionAppScore + 0.05
                    } else {
                        // Drift check: only jump if the found candidate is substantially stronger.
                        accept = foundRel >= 0.65 && found.score >= visionAppScore + 0.12
                    }
                    if accept {
                        trackedBox = found.box
                        visionAppScore = found.score
                        reacquired = true
                        sequenceHandler = VNSequenceRequestHandler()
                        visionObs = VNDetectedObjectObservation(
                            boundingBox: ClickROIVideoTracker.topLeftToVision(
                                ClickROIVideoTracker.paddedBox(found.box, factor: 0.15)
                            )
                        )
                    }
                }
            }

            // If Vision's box failed appearance verification and local re-acquisition also
            // found no matching candidate, treat the target as occluded/out-of-frame rather
            // than warping a stale silhouette onto empty background.
            let finalRelScore = visionAppScore / max(0.35, appearance.anchorSelfScore)
            if !reacquired, trackedBox != nil, (visionAppScore < 0.24 || finalRelScore < 0.42) {
                trackedBox = nil
            }

            // If we're occluded and appearance search didn't find the object yet, keep coasting/searching.
            guard let activeBox = trackedBox else {
                occlusionFrames += 1
                if occlusionFrames <= ClickROIVideoTracker.coastOcclusionFrames {
                    let coastBox = CGRect(
                        x: max(0, min(1 - lastGoodBox.width, predictedCenter.x - lastGoodBox.width * 0.5)),
                        y: max(0, min(1 - lastGoodBox.height, predictedCenter.y - lastGoodBox.height * 0.5)),
                        width: lastGoodBox.width,
                        height: lastGoodBox.height
                    )
                    lastCenter = CGPoint(x: coastBox.midX, y: coastBox.midY)
                    vx *= 0.7
                    vy *= 0.7
                    return ClickROIVideoTracker.warpMaskByBox(
                        lastGoodPixels, width: width, height: height, from: lastGoodBox, to: coastBox
                    )
                }
                isOccluded = true
                vx *= 0.5
                vy *= 0.5
                return emptyPixels
            }

            stepsSinceSAM += 1
            let shiftDist = hypot(activeBox.midX - lastGoodBox.midX, activeBox.midY - lastGoodBox.midY)
            let boxSpan = max(lastGoodBox.width, lastGoodBox.height)
            let movedSignificantly = shiftDist > max(0.085, boxSpan * 1.5)
            let needsSAM = reacquired || isOccluded || stepsSinceSAM >= ClickROIVideoTracker.samKeyframeInterval || movedSignificantly

            if needsSAM {
                let promptBox = ClickROIVideoTracker.paddedBox(activeBox, factor: 0.06)
                let samPrompts: [SmartMaskPrompt] = [
                    SmartMaskPrompt(kind: .box(x: promptBox.minX, y: promptBox.minY, width: promptBox.width, height: promptBox.height)),
                    SmartMaskPrompt(kind: .point(x: activeBox.midX, y: activeBox.midY, positive: true)),
                ]
                if let samBytes = try await ClickROIVideoTracker.samPixelsWithROI(
                    prompts: samPrompts,
                    focusBox: activeBox,
                    image: frame.image,
                    imageKey: imageKey,
                    samProvider: samProvider
                ), let (samBox, samArea) = ClickROIVideoTracker.tightBoundsAndArea(of: samBytes, width: width, height: height) {
                    let areaRatio = Double(samArea) / Double(max(1, appearance.anchorArea))
                    let samAppScore = appearance.scoreBox(samBox, in: rgba, width: width, height: height, mask: samBytes)
                    if areaRatio >= 0.22, areaRatio <= 3.2, samAppScore >= 0.30 {
                        // High-confidence SAM lock: update silhouette, velocity, and re-center Vision tightly.
                        let newCenter = CGPoint(x: samBox.midX, y: samBox.midY)
                        if !isOccluded {
                            vx = 0.55 * vx + 0.45 * (newCenter.x - lastCenter.x)
                            vy = 0.55 * vy + 0.45 * (newCenter.y - lastCenter.y)
                        } else {
                            vx = 0
                            vy = 0
                        }
                        lastCenter = newCenter
                        lastGoodBox = samBox
                        lastGoodPixels = samBytes
                        stepsSinceSAM = 0
                        occlusionFrames = 0
                        isOccluded = false
                        // Refresh Vision observation on SAM keyframes so box drift stays zero.
                        sequenceHandler = VNSequenceRequestHandler()
                        visionObs = VNDetectedObjectObservation(
                            boundingBox: ClickROIVideoTracker.topLeftToVision(
                                ClickROIVideoTracker.paddedBox(samBox, factor: 0.15)
                            )
                        )
                        return samBytes
                    }
                }

                // SAM rejected (e.g., object dipped behind a stalk or left the frame).
                // Keep stepsSinceSAM saturated so the next frame cannot silently reset
                // occlusionFrames and coast a stale mask indefinitely.
                occlusionFrames += 1
                stepsSinceSAM = ClickROIVideoTracker.samKeyframeInterval
                if occlusionFrames <= ClickROIVideoTracker.coastOcclusionFrames {
                    let warped = ClickROIVideoTracker.warpMaskByBox(
                        lastGoodPixels, width: width, height: height, from: lastGoodBox, to: activeBox
                    )
                    lastCenter = CGPoint(x: activeBox.midX, y: activeBox.midY)
                    return warped
                }
                isOccluded = true
                visionObs = nil
                vx *= 0.5
                vy *= 0.5
                return emptyPixels
            }

            // Fast intermediate frame (4 out of 5 frames): warp clean silhouette by tracked box transform.
            let newCenter = CGPoint(x: activeBox.midX, y: activeBox.midY)
            vx = 0.6 * vx + 0.4 * (newCenter.x - lastCenter.x)
            vy = 0.6 * vy + 0.4 * (newCenter.y - lastCenter.y)
            lastCenter = newCenter
            occlusionFrames = 0
            return ClickROIVideoTracker.warpMaskByBox(
                lastGoodPixels, width: width, height: height, from: lastGoodBox, to: activeBox
            )
        }
    }
}
