import CoreGraphics
import Foundation
import Vision
import simd

/// Result of face/skin mask estimation on a small proxy frame.
struct VisionSkinMaskResult: Sendable {
    /// Per-pixel soft skin weight in `0...1`, row-major matching top-to-bottom bitmap order (`width * height`).
    let weights: [Float]
    let width: Int
    let height: Int
    let facesDetected: Int
    let usedVisionFaces: Bool
}

/// Estimates a soft face-skin weight mask on a small proxy buffer using Apple Vision face rectangles
/// and 76-point face landmarks, falling back cleanly to an Oklab skin-hue prior when Vision detects
/// no faces or returns an error.
enum VisionSkinMasker {
    /// Minimum proxy edge below which Vision face detection is skipped in favor of the Oklab hue prior.
    static let minimumVisionDimension = 24

    /// Builds a per-pixel soft skin mask aligned with `linearPixels` (`width * height`, top-to-bottom row order).
    static func buildMask(
        cgImage: CGImage?,
        linearPixels: [SIMD3<Float>],
        width: Int,
        height: Int,
        allowVision: Bool = true
    ) -> VisionSkinMaskResult {
        let count = width * height
        guard width > 0, height > 0, linearPixels.count == count else {
            return VisionSkinMaskResult(weights: [], width: max(0, width), height: max(0, height),
                                        facesDetected: 0, usedVisionFaces: false)
        }

        if allowVision,
           let cgImage,
           min(width, height) >= minimumVisionDimension,
           let visionResult = detectVisionFaceSkinMask(
               cgImage: cgImage,
               linearPixels: linearPixels,
               width: width,
               height: height
           ) {
            return visionResult
        }

        let prior = oklabSkinPriorMask(linearPixels: linearPixels)
        return VisionSkinMaskResult(
            weights: prior,
            width: width,
            height: height,
            facesDetected: 0,
            usedVisionFaces: false
        )
    }

    /// Smooth Oklab skin-hue prior weight in `0...1` for a single linear Rec.709 pixel:
    /// centered at `h in [25°, 65°]`, `C in [0.03, 0.16]`, `L in [0.25, 0.85]`.
    static func skinHuePrior(linearRGB rgb: SIMD3<Float>) -> Float {
        skinHuePrior(oklab: ShotMatchOklab.linearToOklab(rgb))
    }

    /// Smooth Oklab skin-hue prior weight in `0...1` from Oklab `(L, a, b)` using exposure-invariant
    /// `chroma / max(L, 0.05)` matching `StyleKernels.skinKey` so Fitzpatrick V–VI dark skin keys cleanly.
    static func skinHuePrior(oklab lab: SIMD3<Float>) -> Float {
        let l = lab.x
        let chroma = hypot(lab.y, lab.z)
        guard l.isFinite, chroma.isFinite, l > 0.08, chroma > 0.0005 else { return 0 }
        let hueDeg = atan2(lab.z, lab.y) * (180.0 / .pi)
        let hueWeight = smoothstep(18.0, 28.0, hueDeg) * (1.0 - smoothstep(62.0, 74.0, hueDeg))
        let relativeChroma = chroma / max(l, 0.05)
        let chromaWeight = smoothstep(0.015, 0.040, relativeChroma) * (1.0 - smoothstep(0.125, 0.165, relativeChroma))
        let lightWeight = smoothstep(0.08, 0.18, l) * (1.0 - smoothstep(0.82, 0.92, l))
        return hueWeight * chromaWeight * lightWeight
    }

    static func oklabSkinPriorMask(linearPixels: [SIMD3<Float>]) -> [Float] {
        var weights = [Float](repeating: 0, count: linearPixels.count)
        for i in linearPixels.indices {
            weights[i] = skinHuePrior(linearRGB: linearPixels[i])
        }
        return weights
    }

    // MARK: - Vision Face + Landmark Rasterization

    private static func detectVisionFaceSkinMask(
        cgImage: CGImage,
        linearPixels: [SIMD3<Float>],
        width: Int,
        height: Int
    ) -> VisionSkinMaskResult? {
        let rectRequest = VNDetectFaceRectanglesRequest()
        rectRequest.revision = VNDetectFaceRectanglesRequestRevision3

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([rectRequest])
        } catch {
            return nil
        }

        guard let faceRects = rectRequest.results, !faceRects.isEmpty else {
            return nil
        }

        // Chain 76-point landmark detection on detected faces; fall back to bounding boxes if landmarks fail.
        var landmarkFaces: [VNFaceObservation] = faceRects
        let landmarksRequest = VNDetectFaceLandmarksRequest()
        landmarksRequest.revision = VNDetectFaceLandmarksRequestRevision3
        landmarksRequest.constellation = .constellation76Points
        landmarksRequest.inputFaceObservations = faceRects
        do {
            try handler.perform([landmarksRequest])
            if let results = landmarksRequest.results, !results.isEmpty {
                landmarkFaces = results
            }
        } catch {
            // Keep `faceRects` and rasterize elliptical face fallbacks below.
        }

        guard let rawMask = rasterizeFaces(landmarkFaces, width: width, height: height) else {
            return nil
        }

        let radius = max(1, min(width, height) / 80)
        let softened = separableBoxBlur(rawMask, width: width, height: height, radius: radius)

        // Gate out pure-black or clipped-white pixels inside the mask so specular highlights / borders don't bias skin stats.
        var weights = [Float](repeating: 0, count: width * height)
        var nonZero = 0
        for i in 0..<weights.count {
            let m = softened[i]
            guard m > 0.001 else { continue }
            let l = ShotMatchOklab.linearToOklab(linearPixels[i]).x
            let validLuma = smoothstep(0.05, 0.12, l) * (1.0 - smoothstep(0.92, 0.99, l))
            let w = m * validLuma
            weights[i] = w
            if w > 0.05 { nonZero += 1 }
        }
        guard nonZero > 0 else { return nil }

        return VisionSkinMaskResult(
            weights: weights,
            width: width,
            height: height,
            facesDetected: landmarkFaces.count,
            usedVisionFaces: true
        )
    }

    private static func rasterizeFaces(_ faces: [VNFaceObservation], width: Int, height: Int) -> [Float]? {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let w = CGFloat(width)
        let h = CGFloat(height)

        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))

            for face in faces {
                let bbox = face.boundingBox
                let faceRect = CGRect(x: bbox.minX * w, y: bbox.minY * h, width: bbox.width * w, height: bbox.height * h)
                guard faceRect.width >= 2, faceRect.height >= 2 else { continue }

                // 1. Fill face skin contour (polygon from landmarks, or inscribed ellipse if unavailable).
                //    Forehead extension follows the head tilt (eye-line angle, falling back to
                //    Vision `face.roll`) instead of assuming an axis-aligned face.
                let rollAngle = faceRollAngle(face: face, bbox: bbox, width: w, height: h)
                let faceCenter = CGPoint(x: faceRect.midX, y: faceRect.midY)
                context.setFillColor(gray: 1, alpha: 1)
                if let contour = face.landmarks?.faceContour, contour.pointCount >= 3 {
                    let points = imagePoints(for: contour, in: bbox, width: w, height: h)
                    let foreheadLeft = rotated(
                        CGPoint(x: faceRect.minX + faceRect.width * 0.22,
                                y: faceRect.maxY - faceRect.height * 0.06),
                        around: faceCenter, angle: rollAngle
                    )
                    let foreheadCenter = rotated(
                        CGPoint(x: faceRect.midX, y: faceRect.maxY - faceRect.height * 0.02),
                        around: faceCenter, angle: rollAngle
                    )
                    let foreheadRight = rotated(
                        CGPoint(x: faceRect.maxX - faceRect.width * 0.22,
                                y: faceRect.maxY - faceRect.height * 0.06),
                        around: faceCenter, angle: rollAngle
                    )
                    let polygon = points + [foreheadRight, foreheadCenter, foreheadLeft]
                    fillPolygon(polygon, in: context)
                } else {
                    let ellipse = faceRect.insetBy(dx: faceRect.width * 0.10, dy: faceRect.height * 0.08)
                    if abs(rollAngle) > 0.001 {
                        context.saveGState()
                        context.translateBy(x: faceCenter.x, y: faceCenter.y)
                        context.rotate(by: rollAngle)
                        context.translateBy(x: -faceCenter.x, y: -faceCenter.y)
                        context.fillEllipse(in: ellipse)
                        context.restoreGState()
                    } else {
                        context.fillEllipse(in: ellipse)
                    }
                }

                // 2. Subtract non-skin features: eyes, eyebrows, inner lips.
                context.setFillColor(gray: 0, alpha: 1)
                context.setStrokeColor(gray: 0, alpha: 1)
                let strokeWidth = max(1.5, min(faceRect.width, faceRect.height) * 0.06)
                context.setLineWidth(strokeWidth)
                context.setLineCap(.round)
                context.setLineJoin(.round)

                if let landmarks = face.landmarks {
                    for region in [landmarks.leftEye, landmarks.rightEye, landmarks.innerLips] {
                        guard let region, region.pointCount >= 3 else { continue }
                        let pts = imagePoints(for: region, in: bbox, width: w, height: h)
                        fillAndStrokeClosedPolygon(pts, in: context)
                    }
                    for brow in [landmarks.leftEyebrow, landmarks.rightEyebrow] {
                        guard let brow, brow.pointCount >= 2 else { continue }
                        let pts = imagePoints(for: brow, in: bbox, width: w, height: h)
                        strokeOpenPath(pts, in: context)
                    }
                }
            }
            return true
        }
        guard drawn else { return nil }
        return bytes.map { Float($0) / 255.0 }
    }

    /// Head tilt in radians (CCW positive, matching Vision `roll` and the y-up bitmap):
    /// the eye-line angle when both eye landmarks exist, else `face.roll`, else `0`.
    private static func faceRollAngle(
        face: VNFaceObservation,
        bbox: CGRect,
        width w: CGFloat,
        height h: CGFloat
    ) -> CGFloat {
        if let landmarks = face.landmarks,
           let leftEye = landmarks.leftEye, leftEye.pointCount > 0,
           let rightEye = landmarks.rightEye, rightEye.pointCount > 0 {
            func center(_ region: VNFaceLandmarkRegion2D) -> CGPoint {
                let pts = imagePoints(for: region, in: bbox, width: w, height: h)
                let n = CGFloat(max(1, pts.count))
                return CGPoint(
                    x: pts.reduce(CGFloat(0)) { $0 + $1.x } / n,
                    y: pts.reduce(CGFloat(0)) { $0 + $1.y } / n
                )
            }
            let left = center(leftEye)
            let right = center(rightEye)
            let dx = right.x - left.x
            if abs(dx) > 0.5 || abs(right.y - left.y) > 0.5 {
                return atan2(right.y - left.y, dx)
            }
        }
        if let roll = face.roll {
            return CGFloat(roll.doubleValue)
        }
        return 0
    }

    private static func rotated(_ point: CGPoint, around center: CGPoint, angle: CGFloat) -> CGPoint {
        guard abs(angle) > 0.001 else { return point }
        let c = cos(angle)
        let s = sin(angle)
        let dx = point.x - center.x
        let dy = point.y - center.y
        return CGPoint(x: center.x + dx * c - dy * s, y: center.y + dx * s + dy * c)
    }

    private static func imagePoints(
        for region: VNFaceLandmarkRegion2D,
        in boundingBox: CGRect,
        width: CGFloat,
        height: CGFloat
    ) -> [CGPoint] {
        region.normalizedPoints.map { pt in
            CGPoint(
                x: (boundingBox.origin.x + pt.x * boundingBox.size.width) * width,
                y: (boundingBox.origin.y + pt.y * boundingBox.size.height) * height
            )
        }
    }

    private static func fillPolygon(_ points: [CGPoint], in context: CGContext) {
        guard points.count >= 3 else { return }
        context.beginPath()
        context.move(to: points[0])
        for pt in points.dropFirst() { context.addLine(to: pt) }
        context.closePath()
        context.fillPath()
    }

    private static func fillAndStrokeClosedPolygon(_ points: [CGPoint], in context: CGContext) {
        guard points.count >= 3 else { return }
        context.beginPath()
        context.move(to: points[0])
        for pt in points.dropFirst() { context.addLine(to: pt) }
        context.closePath()
        context.drawPath(using: .fillStroke)
    }

    private static func strokeOpenPath(_ points: [CGPoint], in context: CGContext) {
        guard points.count >= 2 else { return }
        context.beginPath()
        context.move(to: points[0])
        for pt in points.dropFirst() { context.addLine(to: pt) }
        context.strokePath()
    }

    private static func separableBoxBlur(_ input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        guard radius > 0, width > 1, height > 1 else { return input }
        var horizontal = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let rowStart = y * width
            for x in 0..<width {
                let x0 = max(0, x - radius)
                let x1 = min(width - 1, x + radius)
                var sum: Float = 0
                for xi in x0...x1 { sum += input[rowStart + xi] }
                horizontal[rowStart + x] = sum / Float(x1 - x0 + 1)
            }
        }
        var output = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let y0 = max(0, y - radius)
            let y1 = min(height - 1, y + radius)
            let inv = 1.0 / Float(y1 - y0 + 1)
            for x in 0..<width {
                var sum: Float = 0
                for yi in y0...y1 { sum += horizontal[yi * width + x] }
                output[y * width + x] = sum * inv
            }
        }
        return output
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}
