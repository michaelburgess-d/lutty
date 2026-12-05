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

    public init(
        sourceExtent: CGRect,
        stabilisation: StabilisationFrameWarp = .identity,
        pictureTransform: PictureTransform,
        cropBounds: CGRect,
        viewportFit: PictureFit? = nil
    ) {
        self.sourceExtent = sourceExtent
        self.stabilisation = stabilisation
        self.pictureTransform = pictureTransform
        self.cropBounds = cropBounds
        self.viewportFit = viewportFit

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
    }

    public init(
        sourceExtent: CGRect,
        stabilisation: StabilisationFrameWarp = .identity,
        geometry: PictureGeometry = PictureGeometry(),
        cropBounds: CGRect? = nil,
        viewportFit: PictureFit? = nil
    ) {
        let framing = PictureFraming(source: sourceExtent, geometry: geometry)
        self.init(
            sourceExtent: sourceExtent,
            stabilisation: stabilisation,
            pictureTransform: framing,
            cropBounds: cropBounds ?? framing.canvas,
            viewportFit: viewportFit
        )
    }

    public init(
        sourceExtent: CGRect,
        grade: Grade,
        stabilisation: StabilisationFrameWarp = .identity,
        showFullCanvas: Bool = false,
        viewportFit: PictureFit? = nil
    ) {
        let framing = grade.framing(in: sourceExtent)
        let crop = showFullCanvas ? framing.canvas : grade.cropBounds(in: sourceExtent)
        self.init(
            sourceExtent: sourceExtent,
            stabilisation: stabilisation,
            pictureTransform: framing,
            cropBounds: crop,
            viewportFit: viewportFit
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
        return CGPoint(x: canvasPoint.x - cropBounds.minX, y: canvasPoint.y - cropBounds.minY)
    }

    /// Inverse: cropped output pixels -> oriented source pixels, or `nil` when outside the valid warped source.
    public func outputToSource(_ p: CGPoint) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite, Self.isValidRect(sourceExtent), Self.isValidRect(cropBounds) else {
            return nil
        }
        let canvasPoint = CGPoint(x: p.x + cropBounds.minX, y: p.y + cropBounds.minY)
        guard let stabilised = pictureTransform.checkedSourcePoint(canvasPoint, requireInsideSource: true) else {
            return nil
        }
        return checkedStabilisedToSource(stabilised)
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
    /// Stage 2 (picture geometry), and optionally Stage 3 (crop + origin translation), guaranteeing sub-pixel
    /// identical alignment across all source-space assets.
    public func warpSourceImage(_ image: CIImage, cropToOutput: Bool = true) -> CIImage {
        guard Self.isValidRect(sourceExtent) else { return image }
        var result = image.extent.isInfinite ? image.cropped(to: sourceExtent) : image
        if !stabilisation.isIdentity {
            result = applyStabilisation(to: result)
        }
        result = pictureTransform.apply(to: result)
        if cropToOutput, Self.isValidRect(cropBounds) {
            let toOrigin = CGAffineTransform(translationX: -cropBounds.minX, y: -cropBounds.minY)
            result = result.cropped(to: cropBounds).transformed(by: toOrigin)
        }
        return result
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

    /// Single-pass Catmull-Rom bicubic kernel matching `PictureFraming.resampleKernel`'s pixel-center
    /// convention and antialiased source-extent coverage.
    private static let stabiliseKernel = CIKernel(source: """
        kernel vec4 resampleStabilisation(sampler image, vec3 row0, vec3 row1, vec3 row2, vec2 centre, vec4 bounds) {
            vec2 d = destCoord() - centre;
            vec3 p = vec3(d.x, d.y, 1.0);
            float w = dot(row2, p);
            vec2 src = centre + vec2(dot(row0, p), dot(row1, p)) / max(w, 0.0001);
            float inside = min(min(src.x - bounds.x, bounds.z - src.x), min(src.y - bounds.y, bounds.w - src.y));
            float cover = clamp(inside + 0.5, 0.0, 1.0) * step(0.0001, w);
            vec2 base = floor(src - 0.5) + 0.5;
            vec2 t = src - base;
            vec4 wx = vec4(((-0.5 * t.x + 1.0) * t.x - 0.5) * t.x, (1.5 * t.x - 2.5) * t.x * t.x + 1.0,
                           ((-1.5 * t.x + 2.0) * t.x + 0.5) * t.x, (0.5 * t.x - 0.5) * t.x * t.x);
            vec4 wy = vec4(((-0.5 * t.y + 1.0) * t.y - 0.5) * t.y, (1.5 * t.y - 2.5) * t.y * t.y + 1.0,
                           ((-1.5 * t.y + 2.0) * t.y + 0.5) * t.y, (0.5 * t.y - 0.5) * t.y * t.y);
            vec4 r0 = sample(image, samplerTransform(image, base + vec2(-1.0, -1.0))) * wx.x
                + sample(image, samplerTransform(image, base + vec2(0.0, -1.0))) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, -1.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, -1.0))) * wx.w;
            vec4 r1 = sample(image, samplerTransform(image, base + vec2(-1.0, 0.0))) * wx.x
                + sample(image, samplerTransform(image, base)) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, 0.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, 0.0))) * wx.w;
            vec4 r2 = sample(image, samplerTransform(image, base + vec2(-1.0, 1.0))) * wx.x
                + sample(image, samplerTransform(image, base + vec2(0.0, 1.0))) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, 1.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, 1.0))) * wx.w;
            vec4 r3 = sample(image, samplerTransform(image, base + vec2(-1.0, 2.0))) * wx.x
                + sample(image, samplerTransform(image, base + vec2(0.0, 2.0))) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, 2.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, 2.0))) * wx.w;
            vec4 value = r0 * wy.x + r1 * wy.y + r2 * wy.z + r3 * wy.w;
            value.a = clamp(value.a, 0.0, 1.0);
            return value * cover;
        }
        """)
}
