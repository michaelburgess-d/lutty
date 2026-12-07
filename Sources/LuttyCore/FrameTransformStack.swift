import CoreGraphics
import CoreImage
import Foundation
import simd

/// Per-frame stabilisation warp in oriented clean-aperture source pixels (identity when off).
public struct StabilisationFrameWarp: Equatable, Sendable {
    public static let identity = Self(
        homography: matrix_identity_double3x3,
        rollingShutterShear: 0,
        zoom: 1,
        zoomCenter: .zero
    )

    /// Projective warp mapping post-shear source pixels to stabilised pixels before zoom.
    public let homography: simd_double3x3
    /// Horizontal rolling-shutter shear `alpha(t)`: `x' = x - alpha * (y - midY) / height`.
    public let rollingShutterShear: Double
    /// Segment constant zoom `Z_seg >= 1.0` applied about `zoomCenter`.
    public let zoom: Double
    /// Center of the user crop in source pixels about which `zoom` scales.
    public let zoomCenter: CGPoint

    public init(
        homography: simd_double3x3 = matrix_identity_double3x3,
        rollingShutterShear: Double = 0,
        zoom: Double = 1,
        zoomCenter: CGPoint = .zero
    ) {
        self.homography = homography
        self.rollingShutterShear = rollingShutterShear
        self.zoom = zoom
        self.zoomCenter = zoomCenter
    }

    public var isIdentity: Bool {
        homography == matrix_identity_double3x3 && rollingShutterShear == 0 && zoom == 1
    }
}

/// Single source of truth for spatial coordinate conversion across Preview, Export,
/// Stabilisation, Smart Masks, Depth, Retouch, Crop, and Text.
/// All coordinates use lower-left origin (y up); pass `topLeftOrigin: true` at SwiftUI edges
/// (which applies `PictureFit.flipped(_:height:)`).
public struct FrameTransformStack: Sendable {
    /// Oriented, clean-aperture source pixels.
    public let sourceExtent: CGRect
    /// Stage 1: source -> stabilised pixels.
    public let stabilisation: StabilisationFrameWarp
    /// Stage 2: stabilised -> geometry canvas (`Geometry.swift`).
    public let pictureTransform: PictureTransform
    /// Stage 3: crop rectangle in geometry canvas pixels -> cropped output pixels at origin `(0, 0)`.
    public let cropBounds: CGRect
    /// Stage 3b (optional): per-frame clip motion (scale, pan, rotation, opacity) in cropped output space.
    public let clipMotion: ClipMotionSample
    /// Effective clip-motion scale after applying `autoEdgeClamp` (equals `clipMotion.scale` when clamping is off or unnecessary).
    public let effectiveClipMotionScale: Double
    /// Stage 4 (optional): cropped output -> viewport units.
    public let viewportFit: PictureFit?

    /// Output pixel extent after cropping to `cropBounds` and translating to `(0, 0)`.
    public var outputExtent: CGRect { CGRect(origin: .zero, size: cropBounds.size) }

    private let effectiveZoom: Double
    private let effectiveShear: Double
    private let effectiveZoomCenter: CGPoint
    private let homographyIsIdentity: Bool
    private let homographyInverse: simd_double3x3?
    private let inverseStabilisationMatrix: simd_double3x3?
    private let motionPanPixels: SIMD2<Double>
    private let motionRadians: Double
    private let hasSpatialClipMotion: Bool
    private let inverseClipMotionMatrix: simd_double3x3
    private let inverseProjectivePictureMatrix: simd_double3x3?

    public init(
        sourceExtent: CGRect,
        stabilisation: StabilisationFrameWarp = .identity,
        pictureTransform: PictureTransform,
        cropBounds: CGRect,
        viewportFit: PictureFit? = nil,
        clipMotion: ClipMotionSample? = nil
    ) {
        self.sourceExtent = sourceExtent
        self.stabilisation = stabilisation
        self.pictureTransform = pictureTransform
        self.cropBounds = cropBounds
        self.viewportFit = viewportFit

        let resolvedMotion = clipMotion ?? .identity
        self.clipMotion = resolvedMotion

        let outExtent = CGRect(origin: .zero, size: cropBounds.size)
        let rawScale = ClipMotion.clamp(resolvedMotion.scale, to: ClipMotion.scaleRange, default: 1.0)
        let panX = ClipMotion.clamp(resolvedMotion.panX, to: ClipMotion.panRange, default: 0.0)
        let panY = ClipMotion.clamp(resolvedMotion.panY, to: ClipMotion.panRange, default: 0.0)
        let rotDeg = ClipMotion.clamp(resolvedMotion.rotationDegrees, to: ClipMotion.rotationRange, default: 0.0)
        let rad = rotDeg * .pi / 180.0
        let panPx = Self.isValidRect(outExtent)
            ? SIMD2<Double>(panX * Double(outExtent.width), panY * Double(outExtent.height))
            : .zero

        let computedScale: Double
        if resolvedMotion.autoEdgeClamp && !resolvedMotion.isSpatialIdentity && Self.isValidRect(outExtent) {
            computedScale = max(
                rawScale,
                Self.minimumEdgeClampedScale(outputSize: outExtent.size, panPixels: panPx, radians: rad)
            )
        } else {
            computedScale = rawScale
        }
        effectiveClipMotionScale = computedScale
        motionPanPixels = panPx
        motionRadians = rad
        let spatialActive = abs(computedScale - 1.0) > 1e-6 ||
            abs(panPx.x) > 1e-6 ||
            abs(panPx.y) > 1e-6 ||
            abs(rad) > 1e-6
        hasSpatialClipMotion = spatialActive

        if spatialActive && Self.isValidRect(outExtent) {
            let cx = Double(outExtent.midX)
            let cy = Double(outExtent.midY)
            let invScale = 1.0 / computedScale
            let cosNeg = cos(-rad) * invScale
            let sinNeg = sin(-rad) * invScale
            let rotScale = Self.rows(cosNeg, -sinNeg, 0, sinNeg, cosNeg, 0)
            inverseClipMotionMatrix = Self.translation(cx, cy)
                * rotScale
                * Self.translation(-(cx + panPx.x), -(cy + panPx.y))
        } else {
            inverseClipMotionMatrix = matrix_identity_double3x3
        }

        let zoom = stabilisation.zoom.isFinite && stabilisation.zoom > 0 ? stabilisation.zoom : 1
        let shear = stabilisation.rollingShutterShear.isFinite ? stabilisation.rollingShutterShear : 0
        let center = stabilisation.zoomCenter.x.isFinite && stabilisation.zoomCenter.y.isFinite
            ? stabilisation.zoomCenter
            : CGPoint(x: sourceExtent.midX, y: sourceExtent.midY)
        effectiveZoom = zoom
        effectiveShear = shear
        effectiveZoomCenter = center
        homographyIsIdentity = stabilisation.homography == matrix_identity_double3x3

        if homographyIsIdentity {
            homographyInverse = matrix_identity_double3x3
        } else if Self.isFiniteMatrix(stabilisation.homography),
                  abs(stabilisation.homography.determinant) > 1e-12 {
            var inv = stabilisation.homography.inverse
            if Self.isFiniteMatrix(inv) {
                let probeX = Self.isValidRect(sourceExtent) ? Double(sourceExtent.midX) : Double(center.x)
                let probeY = Self.isValidRect(sourceExtent) ? Double(sourceExtent.midY) : Double(center.y)
                if (inv * SIMD3(probeX, probeY, 1)).z < 0 {
                    inv = -inv
                }
                homographyInverse = inv
            } else {
                homographyInverse = nil
            }
        } else {
            homographyInverse = nil
        }

        if stabilisation.isIdentity {
            inverseStabilisationMatrix = matrix_identity_double3x3
        } else if let invH = homographyInverse, Self.isValidRect(sourceExtent) {
            let invZoom = Self.rows(1 / zoom, 0, Double(center.x) * (1 - 1 / zoom),
                                    0, 1 / zoom, Double(center.y) * (1 - 1 / zoom))
            let shearSlope = shear / Double(sourceExtent.height)
            let invShear = Self.rows(1, shearSlope, -shearSlope * Double(sourceExtent.midY),
                                     0, 1, 0)
            let combined = invShear * invH * invZoom
            inverseStabilisationMatrix = Self.isFiniteMatrix(combined) ? combined : nil
        } else {
            inverseStabilisationMatrix = nil
        }

        if spatialActive {
            inverseProjectivePictureMatrix = Self.resolveInverseProjectiveMatrix(
                pictureTransform: pictureTransform,
                sourceExtent: sourceExtent
            )
        } else {
            inverseProjectivePictureMatrix = nil
        }
    }

    public init(
        sourceExtent: CGRect,
        stabilisation: StabilisationFrameWarp = .identity,
        geometry: PictureGeometry = PictureGeometry(),
        cropBounds: CGRect? = nil,
        viewportFit: PictureFit? = nil,
        clipMotion: ClipMotionSample? = nil
    ) {
        let framing = PictureFraming(source: sourceExtent, geometry: geometry)
        self.init(
            sourceExtent: sourceExtent,
            stabilisation: stabilisation,
            pictureTransform: framing,
            cropBounds: cropBounds ?? framing.canvas,
            viewportFit: viewportFit,
            clipMotion: clipMotion
        )
    }

    public init(
        sourceExtent: CGRect,
        grade: Grade,
        stabilisation: StabilisationFrameWarp = .identity,
        showFullCanvas: Bool = false,
        viewportFit: PictureFit? = nil,
        clipMotion: ClipMotionSample? = nil
    ) {
        let framing = grade.framing(in: sourceExtent)
        let crop = showFullCanvas ? framing.canvas : grade.cropBounds(in: sourceExtent)
        self.init(
            sourceExtent: sourceExtent,
            stabilisation: stabilisation,
            pictureTransform: framing,
            cropBounds: crop,
            viewportFit: viewportFit,
            clipMotion: clipMotion
        )
    }

    // MARK: Point transforms

    /// Stage 1 forward: oriented clean-aperture source pixels -> stabilised pixels.
    public func sourceToStabilised(_ p: CGPoint) -> CGPoint {
        guard !stabilisation.isIdentity else { return p }
        var x = Double(p.x)
        var y = Double(p.y)
        if effectiveShear != 0, sourceExtent.height > 0, sourceExtent.height.isFinite {
            x -= effectiveShear * (y - Double(sourceExtent.midY)) / Double(sourceExtent.height)
        }
        if !homographyIsIdentity {
            let v = stabilisation.homography * SIMD3(x, y, 1)
            if v.z.isFinite, abs(v.z) > 1e-12 {
                x = v.x / v.z
                y = v.y / v.z
            }
        }
        if effectiveZoom != 1 {
            x = Double(effectiveZoomCenter.x) + (x - Double(effectiveZoomCenter.x)) * effectiveZoom
            y = Double(effectiveZoomCenter.y) + (y - Double(effectiveZoomCenter.y)) * effectiveZoom
        }
        return CGPoint(x: x, y: y)
    }

    /// Stage 1 inverse: stabilised pixels -> oriented clean-aperture source pixels.
    public func stabilisedToSource(_ p: CGPoint) -> CGPoint {
        guard !stabilisation.isIdentity else { return p }
        var x = Double(p.x)
        var y = Double(p.y)
        if effectiveZoom != 1 {
            x = Double(effectiveZoomCenter.x) + (x - Double(effectiveZoomCenter.x)) / effectiveZoom
            y = Double(effectiveZoomCenter.y) + (y - Double(effectiveZoomCenter.y)) / effectiveZoom
        }
        if !homographyIsIdentity, let inv = homographyInverse {
            let v = inv * SIMD3(x, y, 1)
            if v.z.isFinite, abs(v.z) > 1e-12 {
                x = v.x / v.z
                y = v.y / v.z
            }
        }
        if effectiveShear != 0, sourceExtent.height > 0, sourceExtent.height.isFinite {
            x += effectiveShear * (y - Double(sourceExtent.midY)) / Double(sourceExtent.height)
        }
        return CGPoint(x: x, y: y)
    }

    /// Forward: oriented source pixels -> cropped output pixels (origin `(0, 0)` at `cropBounds.origin`).
    public func sourceToOutput(_ p: CGPoint) -> CGPoint {
        let stabilised = sourceToStabilised(p)
        let canvasPoint = pictureTransform.point(stabilised)
        let cropped = CGPoint(x: canvasPoint.x - cropBounds.minX, y: canvasPoint.y - cropBounds.minY)
        return applyClipMotion(to: cropped)
    }

    /// Inverse: cropped output pixels -> oriented source pixels, or `nil` when outside the valid warped source.
    public func outputToSource(_ p: CGPoint) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite, Self.isValidRect(sourceExtent), Self.isValidRect(cropBounds) else {
            return nil
        }
        let unmoved = invertClipMotion(from: p)
        if hasSpatialClipMotion {
            let slackX = 1e-5 * max(1, outputExtent.width)
            let slackY = 1e-5 * max(1, outputExtent.height)
            guard unmoved.x >= -slackX, unmoved.x <= outputExtent.width + slackX,
                  unmoved.y >= -slackY, unmoved.y <= outputExtent.height + slackY else {
                return nil
            }
        }
        let canvasPoint = CGPoint(x: unmoved.x + cropBounds.minX, y: unmoved.y + cropBounds.minY)
        guard let stabilised = pictureTransform.checkedSourcePoint(canvasPoint, requireInsideSource: true) else {
            return nil
        }
        return checkedStabilisedToSource(stabilised)
    }

    private func applyClipMotion(to cropped: CGPoint) -> CGPoint {
        guard hasSpatialClipMotion else { return cropped }
        let cx = Double(outputExtent.midX)
        let cy = Double(outputExtent.midY)
        let dx = (Double(cropped.x) - cx) * effectiveClipMotionScale
        let dy = (Double(cropped.y) - cy) * effectiveClipMotionScale
        let c = cos(motionRadians)
        let s = sin(motionRadians)
        let rx = c * dx - s * dy
        let ry = s * dx + c * dy
        return CGPoint(x: cx + rx + motionPanPixels.x, y: cy + ry + motionPanPixels.y)
    }

    private func invertClipMotion(from output: CGPoint) -> CGPoint {
        guard hasSpatialClipMotion else { return output }
        let v = inverseClipMotionMatrix * SIMD3(Double(output.x), Double(output.y), 1)
        return CGPoint(x: v.x, y: v.y)
    }

    /// Forward: normalized source `[0, 1]^2` -> normalized cropped output `[0, 1]^2`.
    public func normalizedSourceToOutput(_ uv: CGPoint) -> CGPoint {
        guard Self.isValidRect(sourceExtent), Self.isValidRect(cropBounds) else { return .zero }
        let sourcePoint = CGPoint(
            x: sourceExtent.minX + uv.x * sourceExtent.width,
            y: sourceExtent.minY + uv.y * sourceExtent.height
        )
        let outputPoint = sourceToOutput(sourcePoint)
        return CGPoint(x: outputPoint.x / cropBounds.width, y: outputPoint.y / cropBounds.height)
    }

    /// Inverse: normalized cropped output `[0, 1]^2` -> normalized source `[0, 1]^2`,
    /// or `nil` when outside the valid warped source.
    public func normalizedOutputToSource(_ uv: CGPoint) -> CGPoint? {
        guard uv.x.isFinite, uv.y.isFinite, Self.isValidRect(sourceExtent), Self.isValidRect(cropBounds) else {
            return nil
        }
        let outputPoint = CGPoint(x: uv.x * cropBounds.width, y: uv.y * cropBounds.height)
        guard let sourcePoint = outputToSource(outputPoint) else { return nil }
        let nx = (sourcePoint.x - sourceExtent.minX) / sourceExtent.width
        let ny = (sourcePoint.y - sourceExtent.minY) / sourceExtent.height
        guard nx.isFinite, ny.isFinite else { return nil }
        return CGPoint(x: min(1, max(0, nx)), y: min(1, max(0, ny)))
    }

    /// Inverse: viewport coordinates -> normalized source `[0, 1]^2`, or `nil` if no `viewportFit` is set,
    /// the point falls outside the displayed picture frame, or the warped pixel lies outside the valid source.
    public func viewportToNormalizedSource(_ viewPoint: CGPoint, topLeftOrigin: Bool = false) -> CGPoint? {
        guard let fit = viewportFit,
              viewPoint.x.isFinite, viewPoint.y.isFinite,
              Self.isValidRect(fit.frame) else { return nil }
        let yUp = topLeftOrigin ? PictureFit.flipped(viewPoint, height: fit.viewSize.height) : viewPoint
        let u = (yUp.x - fit.frame.minX) / fit.frame.width
        let v = (yUp.y - fit.frame.minY) / fit.frame.height
        let slack = 1e-9
        guard u >= -slack, u <= 1 + slack, v >= -slack, v <= 1 + slack else { return nil }
        return normalizedOutputToSource(CGPoint(x: min(1, max(0, u)), y: min(1, max(0, v))))
    }

    /// Forward: normalized source `[0, 1]^2` -> viewport coordinates, or `nil` when `viewportFit` is nil
    /// or extents are degenerate.
    public func normalizedSourceToViewport(_ uv: CGPoint, topLeftOrigin: Bool = false) -> CGPoint? {
        guard let fit = viewportFit,
              uv.x.isFinite, uv.y.isFinite,
              Self.isValidRect(sourceExtent), Self.isValidRect(cropBounds), Self.isValidRect(fit.frame) else {
            return nil
        }
        let outUV = normalizedSourceToOutput(uv)
        guard outUV.x.isFinite, outUV.y.isFinite else { return nil }
        let yUp = CGPoint(
            x: fit.frame.minX + outUV.x * fit.frame.width,
            y: fit.frame.minY + outUV.y * fit.frame.height
        )
        return topLeftOrigin ? PictureFit.flipped(yUp, height: fit.viewSize.height) : yUp
    }

    // MARK: Image / matte transform

    /// Warps a source-space image (picture, smart mask matte, or depth map) through Stage 1 (stabilisation),
    /// Stage 2 (picture geometry), Stage 3 (crop + origin translation), and Stage 3b (`clipMotion`), guaranteeing
    /// sub-pixel identical alignment across all source-space assets in a single projective resampling pass whenever
    /// lens distortion is absent. Pass `applyOpacity: true` on picture frames when `clipMotion.opacity` should fade
    /// the frame (leave `false` for mattes and depth maps).
    public func warpSourceImage(_ image: CIImage, cropToOutput: Bool = true, applyOpacity: Bool = false) -> CIImage {
        guard Self.isValidRect(sourceExtent) else { return image }
        var result = image.extent.isInfinite ? image.cropped(to: sourceExtent) : image

        if cropToOutput, hasSpatialClipMotion, Self.isValidRect(cropBounds) {
            if let invStab = inverseStabilisationMatrix,
               let invPic = inverseProjectivePictureMatrix,
               let singlePass = applyCombinedSinglePassWarp(
                   to: result,
                   inverseStabilisation: invStab,
                   inversePicture: invPic
               ) {
                return applyOpacity ? applyMotionOpacity(to: singlePass) : singlePass
            }
            // Fallback when radial lens distortion or narrowing prescale requires PictureTransform's dedicated kernel.
            if !stabilisation.isIdentity {
                result = applyStabilisation(to: result)
            }
            result = pictureTransform.apply(to: result)
            let toOrigin = CGAffineTransform(translationX: -cropBounds.minX, y: -cropBounds.minY)
            let cropped = result.cropped(to: cropBounds).transformed(by: toOrigin)
            let moved = applyClipMotionWarp(to: cropped)
            return applyOpacity ? applyMotionOpacity(to: moved) : moved
        }

        if !stabilisation.isIdentity {
            result = applyStabilisation(to: result)
        }
        result = pictureTransform.apply(to: result)
        if cropToOutput, Self.isValidRect(cropBounds) {
            let toOrigin = CGAffineTransform(translationX: -cropBounds.minX, y: -cropBounds.minY)
            result = result.cropped(to: cropBounds).transformed(by: toOrigin)
        }
        return applyOpacity ? applyMotionOpacity(to: result) : result
    }

    /// Applies `clipMotion.opacity` to a rendered picture frame (no-op when opacity is `1.0`).
    public func applyMotionOpacity(to image: CIImage) -> CIImage {
        let alpha = ClipMotion.clamp(clipMotion.opacity, to: ClipMotion.opacityRange, default: 1.0)
        guard alpha < 1.0 - 1e-6 else { return image }
        let scale = CGFloat(alpha)
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).cropped(to: image.extent)
    }

    // MARK: Internals

    private func checkedStabilisedToSource(_ p: CGPoint) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite, Self.isValidRect(sourceExtent) else { return nil }
        if stabilisation.isIdentity {
            return Self.clampedToExtent(p, extent: sourceExtent)
        }
        var x = Double(p.x)
        var y = Double(p.y)
        if effectiveZoom != 1 {
            x = Double(effectiveZoomCenter.x) + (x - Double(effectiveZoomCenter.x)) / effectiveZoom
            y = Double(effectiveZoomCenter.y) + (y - Double(effectiveZoomCenter.y)) / effectiveZoom
        }
        if !homographyIsIdentity {
            guard let inv = homographyInverse else { return nil }
            let v = inv * SIMD3(x, y, 1)
            guard v.z.isFinite, v.z > 1e-4 else { return nil }
            x = v.x / v.z
            y = v.y / v.z
        }
        if effectiveShear != 0 {
            x += effectiveShear * (y - Double(sourceExtent.midY)) / Double(sourceExtent.height)
        }
        guard x.isFinite, y.isFinite else { return nil }
        return Self.clampedToExtent(CGPoint(x: x, y: y), extent: sourceExtent)
    }

    private func applyStabilisation(to image: CIImage) -> CIImage {
        guard let invMatrix = inverseStabilisationMatrix else {
            return CIImage(color: .clear).cropped(to: sourceExtent)
        }
        guard let kernel = Self.stabiliseKernel else {
            return fallbackStabilisationWarp(image)
        }
        let centred = Self.translation(-Double(sourceExtent.midX), -Double(sourceExtent.midY))
            * invMatrix
            * Self.translation(Double(sourceExtent.midX), Double(sourceExtent.midY))
        let c0 = centred.columns.0, c1 = centred.columns.1, c2 = centred.columns.2
        let extent = sourceExtent
        let warped = kernel.apply(
            extent: extent,
            roiCallback: { _, rect in
                Self.stabilisationRegion(for: rect, inverseMatrix: invMatrix, sourceExtent: extent)
            },
            arguments: [
                image.clampedToExtent(),
                CIVector(x: c0.x, y: c1.x, z: c2.x),
                CIVector(x: c0.y, y: c1.y, z: c2.y),
                CIVector(x: c0.z, y: c1.z, z: c2.z),
                CIVector(x: extent.midX, y: extent.midY),
                CIVector(x: extent.minX, y: extent.minY, z: extent.maxX, w: extent.maxY),
            ]
        )
        return warped ?? fallbackStabilisationWarp(image)
    }

    private func fallbackStabilisationWarp(_ image: CIImage) -> CIImage {
        guard let filter = CIFilter(name: "CIPerspectiveTransformWithExtent") else {
            return CIImage(color: .clear).cropped(to: sourceExtent)
        }
        let bl = sourceToStabilised(CGPoint(x: sourceExtent.minX, y: sourceExtent.minY))
        let br = sourceToStabilised(CGPoint(x: sourceExtent.maxX, y: sourceExtent.minY))
        let tr = sourceToStabilised(CGPoint(x: sourceExtent.maxX, y: sourceExtent.maxY))
        let tl = sourceToStabilised(CGPoint(x: sourceExtent.minX, y: sourceExtent.maxY))
        filter.setValue(image.cropped(to: sourceExtent), forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: sourceExtent), forKey: kCIInputExtentKey)
        filter.setValue(CIVector(cgPoint: tl), forKey: "inputTopLeft")
        filter.setValue(CIVector(cgPoint: tr), forKey: "inputTopRight")
        filter.setValue(CIVector(cgPoint: br), forKey: "inputBottomRight")
        filter.setValue(CIVector(cgPoint: bl), forKey: "inputBottomLeft")
        let warped = filter.outputImage ?? CIImage(color: .clear)
        return warped.composited(over: CIImage(color: .clear)).cropped(to: sourceExtent)
    }

    private static func stabilisationRegion(for rect: CGRect, inverseMatrix: simd_double3x3,
                                            sourceExtent: CGRect) -> CGRect {
        let full = sourceExtent.insetBy(dx: -3, dy: -3)
        guard !rect.isInfinite, !rect.isNull, rect.width > 0, rect.height > 0 else { return full }
        var low = SIMD2(Double.infinity, Double.infinity)
        var high = -low
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY),
        ]
        for corner in corners {
            let v = inverseMatrix * SIMD3(Double(corner.x), Double(corner.y), 1)
            guard v.z.isFinite, v.z > 1e-4 else { return full }
            let mapped = SIMD2(v.x / v.z, v.y / v.z)
            low = simd_min(low, mapped)
            high = simd_max(high, mapped)
        }
        let pad = 3.0
        let region = CGRect(
            x: low.x - pad,
            y: low.y - pad,
            width: high.x - low.x + 2 * pad,
            height: high.y - low.y + 2 * pad
        ).intersection(full)
        return region.isNull || region.isEmpty
            ? CGRect(x: full.minX, y: full.minY, width: 1, height: 1)
            : region
    }

    private static func clampedToExtent(_ point: CGPoint, extent: CGRect) -> CGPoint? {
        let slackX = 1e-5 * max(1, extent.width)
        let slackY = 1e-5 * max(1, extent.height)
        guard point.x >= extent.minX - slackX, point.x <= extent.maxX + slackX,
              point.y >= extent.minY - slackY, point.y <= extent.maxY + slackY else {
            return nil
        }
        return CGPoint(
            x: min(extent.maxX, max(extent.minX, point.x)),
            y: min(extent.maxY, max(extent.minY, point.y))
        )
    }

    private static func isValidRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite &&
            rect.minX.isFinite && rect.minY.isFinite &&
            rect.width.isFinite && rect.height.isFinite &&
            rect.width > 0 && rect.height > 0
    }

    private static func isFiniteMatrix(_ matrix: simd_double3x3) -> Bool {
        let c0 = matrix.columns.0, c1 = matrix.columns.1, c2 = matrix.columns.2
        return c0.x.isFinite && c0.y.isFinite && c0.z.isFinite &&
            c1.x.isFinite && c1.y.isFinite && c1.z.isFinite &&
            c2.x.isFinite && c2.y.isFinite && c2.z.isFinite
    }

    private static func rows(_ a: Double, _ b: Double, _ c: Double,
                             _ d: Double, _ e: Double, _ f: Double) -> simd_double3x3 {
        simd_double3x3(rows: [SIMD3(a, b, c), SIMD3(d, e, f), SIMD3(0, 0, 1)])
    }

    private static func translation(_ x: Double, _ y: Double) -> simd_double3x3 {
        rows(1, 0, x, 0, 1, y)
    }

    private func applyCombinedSinglePassWarp(
        to image: CIImage,
        inverseStabilisation: simd_double3x3,
        inversePicture: simd_double3x3
    ) -> CIImage? {
        guard let kernel = Self.combinedWarpKernel else { return nil }
        let outExtent = outputExtent
        let toCrop = Self.translation(Double(cropBounds.minX), Double(cropBounds.minY))
        var invTotal = inverseStabilisation * inversePicture * toCrop * inverseClipMotionMatrix
        guard Self.isFiniteMatrix(invTotal) else { return nil }
        if (invTotal * SIMD3(Double(outExtent.midX), Double(outExtent.midY), 1)).z < 0 {
            invTotal = -invTotal
        }

        // Centre both matrices around output/source centres to preserve 32-bit float precision on large frames.
        let centredTotal = Self.translation(-Double(sourceExtent.midX), -Double(sourceExtent.midY))
            * invTotal
            * Self.translation(Double(outExtent.midX), Double(outExtent.midY))
        let tc0 = centredTotal.columns.0, tc1 = centredTotal.columns.1, tc2 = centredTotal.columns.2

        let centredMotion = Self.translation(-Double(outExtent.midX), -Double(outExtent.midY))
            * inverseClipMotionMatrix
            * Self.translation(Double(outExtent.midX), Double(outExtent.midY))
        let mc0 = centredMotion.columns.0, mc1 = centredMotion.columns.1, mc2 = centredMotion.columns.2

        let srcExt = sourceExtent
        return kernel.apply(
            extent: outExtent,
            roiCallback: { _, rect in
                Self.stabilisationRegion(for: rect, inverseMatrix: invTotal, sourceExtent: srcExt)
            },
            arguments: [
                image.clampedToExtent(),
                CIVector(x: tc0.x, y: tc1.x, z: tc2.x),
                CIVector(x: tc0.y, y: tc1.y, z: tc2.y),
                CIVector(x: tc0.z, y: tc1.z, z: tc2.z),
                CIVector(x: outExtent.midX, y: outExtent.midY, z: srcExt.midX, w: srcExt.midY),
                CIVector(x: srcExt.minX, y: srcExt.minY, z: srcExt.maxX, w: srcExt.maxY),
                CIVector(x: mc0.x, y: mc1.x, z: mc2.x),
                CIVector(x: mc0.y, y: mc1.y, z: mc2.y),
                CIVector(x: outExtent.minX, y: outExtent.minY, z: outExtent.maxX, w: outExtent.maxY),
            ]
        )
    }

    private func applyClipMotionWarp(to croppedImage: CIImage) -> CIImage {
        let outExtent = outputExtent
        guard let kernel = Self.stabiliseKernel else {
            return croppedImage
        }
        let centred = Self.translation(-Double(outExtent.midX), -Double(outExtent.midY))
            * inverseClipMotionMatrix
            * Self.translation(Double(outExtent.midX), Double(outExtent.midY))
        let c0 = centred.columns.0, c1 = centred.columns.1, c2 = centred.columns.2
        let invMotion = inverseClipMotionMatrix
        return kernel.apply(
            extent: outExtent,
            roiCallback: { _, rect in
                Self.stabilisationRegion(for: rect, inverseMatrix: invMotion, sourceExtent: outExtent)
            },
            arguments: [
                croppedImage.clampedToExtent(),
                CIVector(x: c0.x, y: c1.x, z: c2.x),
                CIVector(x: c0.y, y: c1.y, z: c2.y),
                CIVector(x: c0.z, y: c1.z, z: c2.z),
                CIVector(x: outExtent.midX, y: outExtent.midY),
                CIVector(x: outExtent.minX, y: outExtent.minY, z: outExtent.maxX, w: outExtent.maxY),
            ]
        ) ?? croppedImage
    }

    private static func minimumEdgeClampedScale(
        outputSize: CGSize,
        panPixels: SIMD2<Double>,
        radians: Double
    ) -> Double {
        let halfW = Double(outputSize.width) * 0.5
        let halfH = Double(outputSize.height) * 0.5
        guard halfW > 1e-9, halfH > 1e-9 else { return 1.0 }
        // Inset by 0.5 px so corner pixel centres land at least 0.5 px inside source/crop bounds
        // where the antialiased edge-coverage feather reaches full 1.0 opacity.
        let safeHalfW = max(1e-6, halfW - 0.5)
        let safeHalfH = max(1e-6, halfH - 0.5)
        let cosNeg = cos(-radians)
        let sinNeg = sin(-radians)
        var required = 1.0
        for sx in [-1.0, 1.0] {
            for sy in [-1.0, 1.0] {
                let vx = sx * safeHalfW - panPixels.x
                let vy = sy * safeHalfH - panPixels.y
                let rx = abs(cosNeg * vx - sinNeg * vy)
                let ry = abs(sinNeg * vx + cosNeg * vy)
                required = max(required, max(rx / safeHalfW, ry / safeHalfH))
            }
        }
        return min(ClipMotion.scaleRange.upperBound, required)
    }

    /// Reconstructs the exact 3x3 inverse projective matrix for `pictureTransform` when it has no radial
    /// lens distortion and no horizontal narrowing prescale, allowing single-pass Catmull-Rom concatenation.
    private static func resolveInverseProjectiveMatrix(
        pictureTransform: PictureTransform,
        sourceExtent: CGRect
    ) -> simd_double3x3? {
        guard isValidRect(sourceExtent), pictureTransform.quad.count == 4 else { return nil }
        let s0 = CGPoint(x: sourceExtent.minX, y: sourceExtent.minY)
        let s1 = CGPoint(x: sourceExtent.maxX, y: sourceExtent.minY)
        let s2 = CGPoint(x: sourceExtent.maxX, y: sourceExtent.maxY)
        let s3 = CGPoint(x: sourceExtent.minX, y: sourceExtent.maxY)
        let q = pictureTransform.quad

        if abs(q[0].x - s0.x) < 1e-9 && abs(q[0].y - s0.y) < 1e-9 &&
            abs(q[1].x - s1.x) < 1e-9 && abs(q[1].y - s1.y) < 1e-9 &&
            abs(q[2].x - s2.x) < 1e-9 && abs(q[2].y - s2.y) < 1e-9 &&
            abs(q[3].x - s3.x) < 1e-9 && abs(q[3].y - s3.y) < 1e-9 &&
            pictureTransform.source == pictureTransform.canvas {
            // Confirm no radial distortion on interior probe point.
            let probe = CGPoint(x: sourceExtent.minX + 0.25 * sourceExtent.width,
                                y: sourceExtent.minY + 0.37 * sourceExtent.height)
            let mapped = pictureTransform.point(probe)
            if hypot(mapped.x - probe.x, mapped.y - probe.y) < 1e-5 {
                return matrix_identity_double3x3
            }
            return nil
        }

        // Preserve Lanczos horizontal prescale when stretch narrows the picture.
        let topEdge = hypot(Double(q[2].x - q[3].x), Double(q[2].y - q[3].y))
        let bottomEdge = hypot(Double(q[1].x - q[0].x), Double(q[1].y - q[0].y))
        if min(topEdge, bottomEdge) < Double(sourceExtent.width) - 0.5 && pictureTransform.isRectilinear {
            return nil
        }

        guard let unitToQuad = unitSquareToQuad(q[0], q[1], q[2], q[3]),
              abs(unitToQuad.determinant) > 1e-12 else {
            return nil
        }
        let unitToSource = rows(
            Double(sourceExtent.width), 0, Double(sourceExtent.minX),
            0, Double(sourceExtent.height), Double(sourceExtent.minY)
        )
        let invPic = unitToSource * unitToQuad.inverse
        guard isFiniteMatrix(invPic) else { return nil }

        // Verify exact projective match (rejects radial lens distortion).
        let probes = [
            CGPoint(x: sourceExtent.minX + 0.25 * sourceExtent.width,
                    y: sourceExtent.minY + 0.37 * sourceExtent.height),
            CGPoint(x: sourceExtent.minX + 0.73 * sourceExtent.width,
                    y: sourceExtent.minY + 0.68 * sourceExtent.height),
        ]
        for probe in probes {
            let mapped = pictureTransform.point(probe)
            let v = invPic * SIMD3(Double(mapped.x), Double(mapped.y), 1)
            guard v.z.isFinite, abs(v.z) > 1e-9 else { return nil }
            let back = CGPoint(x: v.x / v.z, y: v.y / v.z)
            if hypot(back.x - probe.x, back.y - probe.y) > 1e-3 {
                return nil
            }
        }
        return invPic
    }

    /// Projective matrix mapping the unit square `(0,0),(1,0),(1,1),(0,1)` to `(p0, p1, p2, p3)`.
    private static func unitSquareToQuad(
        _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint
    ) -> simd_double3x3? {
        let x0 = Double(p0.x), y0 = Double(p0.y)
        let x1 = Double(p1.x), y1 = Double(p1.y)
        let x2 = Double(p2.x), y2 = Double(p2.y)
        let x3 = Double(p3.x), y3 = Double(p3.y)

        let dx1 = x1 - x2, dy1 = y1 - y2
        let dx2 = x3 - x2, dy2 = y3 - y2
        let sx = x0 - x1 + x2 - x3
        let sy = y0 - y1 + y2 - y3
        let det = dx1 * dy2 - dx2 * dy1
        guard det.isFinite, abs(det) > 1e-12 else { return nil }

        let g = (sx * dy2 - sy * dx2) / det
        let h = (dx1 * sy - dy1 * sx) / det
        let a = x1 - x0 + g * x1
        let b = x3 - x0 + h * x3
        let c = x0
        let d = y1 - y0 + g * y1
        let e = y3 - y0 + h * y3
        let f = y0
        let m = simd_double3x3(rows: [SIMD3(a, b, c), SIMD3(d, e, f), SIMD3(g, h, 1)])
        return isFiniteMatrix(m) ? m : nil
    }

    /// Single-pass Catmull-Rom bicubic kernel matching `PictureFraming.resampleKernel`'s pixel-center
    /// convention and antialiased source-extent coverage.
    private static let stabiliseKernel = CIKernel(source: ResampleKernels.catmullRom16Tap + """
        kernel vec4 resampleStabilisation(sampler image, vec3 row0, vec3 row1, vec3 row2, vec2 centre, vec4 bounds) {
            vec2 d = destCoord() - centre;
            vec3 p = vec3(d.x, d.y, 1.0);
            float w = dot(row2, p);
            vec2 src = centre + vec2(dot(row0, p), dot(row1, p)) / max(w, 0.0001);
            float inside = min(min(src.x - bounds.x, bounds.z - src.x), min(src.y - bounds.y, bounds.w - src.y));
            float cover = clamp(inside + 0.5, 0.0, 1.0) * step(0.0001, w);
            return sampleCatmullRom16Tap(image, src) * cover;
        }
        """)

    /// Single-pass concatenated Catmull-Rom kernel folding Stabilisation + PictureTransform + Crop + ClipMotion
    /// into one 16-tap resample while masking both source bounds and cropped-frame bounds cleanly.
    private static let combinedWarpKernel = CIKernel(source: ResampleKernels.catmullRom16Tap + """
        kernel vec4 resampleCombinedWarp(
            sampler image,
            vec3 row0, vec3 row1, vec3 row2,
            vec4 centres,
            vec4 srcBounds,
            vec3 motionRow0, vec3 motionRow1,
            vec4 cropFrameBounds
        ) {
            vec2 d = destCoord() - centres.xy;
            vec3 p = vec3(d.x, d.y, 1.0);
            float w = dot(row2, p);
            vec2 src = centres.zw + vec2(dot(row0, p), dot(row1, p)) / max(w, 0.0001);
            float insideSrc = min(min(src.x - srcBounds.x, srcBounds.z - src.x),
                                  min(src.y - srcBounds.y, srcBounds.w - src.y));
            vec2 unmoved = centres.xy + vec2(dot(motionRow0, p), dot(motionRow1, p));
            float insideCrop = min(min(unmoved.x - cropFrameBounds.x, cropFrameBounds.z - unmoved.x),
                                   min(unmoved.y - cropFrameBounds.y, cropFrameBounds.w - unmoved.y));
            float cover = clamp(min(insideSrc, insideCrop) + 0.5, 0.0, 1.0) * step(0.0001, w);
            return sampleCatmullRom16Tap(image, src) * cover;
        }
        """)
}
