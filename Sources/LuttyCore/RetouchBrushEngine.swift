import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import simd

// MARK: - Dab Spacing Interpolator

/// One interpolated circular dab along a continuous brush stroke in image pixel coordinates.
public struct RetouchDab: Equatable, Sendable {
    public let center: CGPoint
    public let radius: CGFloat
    public let pressure: Double

    public init(center: CGPoint, radius: CGFloat, pressure: Double) {
        self.center = center
        self.radius = radius
        self.pressure = pressure
    }
}

/// Arc-length Catmull-Rom dab placement guaranteeing gap-free continuous brush coverage.
public enum RetouchDabInterpolator {
    public static let maximumDabCount = 4_096

    public static func dabs(for stroke: RetouchStroke, in extent: CGRect) -> [RetouchDab] {
        dabs(points: stroke.points, radius: stroke.radius, spacing: stroke.spacing, in: extent)
    }

    public static func dabs(points: [RetouchPoint], radius: Double, spacing: Double, in extent: CGRect) -> [RetouchDab] {
        guard !points.isEmpty, RetouchRegion.supports(extent), radius.isFinite, radius > 0 else { return [] }
        let longEdge = max(extent.width, extent.height)
        let baseRadius = CGFloat(radius) * longEdge
        guard baseRadius >= 0.5 else { return [] }
        let clampedSpacing = min(1.0, max(0.05, spacing.isFinite ? spacing : 0.15))
        let step = max(0.75, baseRadius * CGFloat(clampedSpacing))

        struct PixelNode {
            let x: Double
            let y: Double
            let pressure: Double
        }

        let nodes = points.map { p in
            PixelNode(
                x: Double(extent.minX) + p.x * Double(extent.width),
                y: Double(extent.minY) + p.y * Double(extent.height),
                pressure: min(2.0, max(0.1, p.pressure.isFinite ? p.pressure : 1.0))
            )
        }

        func makeDab(_ x: Double, _ y: Double, _ pressure: Double) -> RetouchDab {
            RetouchDab(
                center: CGPoint(x: x, y: y),
                radius: max(0.75, baseRadius * CGFloat(pressure)),
                pressure: pressure
            )
        }

        if nodes.count == 1 {
            return [makeDab(nodes[0].x, nodes[0].y, nodes[0].pressure)]
        }

        // Dense Catmull-Rom polyline sampling followed by uniform arc-length dab stepping.
        var samples: [PixelNode] = [nodes[0]]
        samples.reserveCapacity(nodes.count * 8)

        for i in 0..<(nodes.count - 1) {
            let p0 = nodes[max(0, i - 1)]
            let p1 = nodes[i]
            let p2 = nodes[i + 1]
            let p3 = nodes[min(nodes.count - 1, i + 2)]
            let chord = hypot(p2.x - p1.x, p2.y - p1.y)
            let subdivisions = max(1, min(64, Int(ceil(chord / max(0.5, Double(step) * 0.25)))))
            for s in 1...subdivisions {
                let t = Double(s) / Double(subdivisions)
                let t2 = t * t
                let t3 = t2 * t
                let x = 0.5 * ((2 * p1.x)
                    + (-p0.x + p2.x) * t
                    + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2
                    + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y)
                    + (-p0.y + p2.y) * t
                    + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2
                    + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                let pressure = p1.pressure + (p2.pressure - p1.pressure) * t
                samples.append(PixelNode(x: x, y: y, pressure: pressure))
            }
        }

        var result: [RetouchDab] = [makeDab(samples[0].x, samples[0].y, samples[0].pressure)]
        var carry: Double = 0
        let stepLength = Double(step)

        for i in 1..<samples.count {
            if result.count >= maximumDabCount { break }
            let a = samples[i - 1]
            let b = samples[i]
            let segLen = hypot(b.x - a.x, b.y - a.y)
            guard segLen > 1e-6 else { continue }
            var dist = stepLength - carry
            while dist <= segLen && result.count < maximumDabCount {
                let f = dist / segLen
                let x = a.x + (b.x - a.x) * f
                let y = a.y + (b.y - a.y) * f
                let p = a.pressure + (b.pressure - a.pressure) * f
                result.append(makeDab(x, y, p))
                dist += stepLength
            }
            carry = segLen - (dist - stepLength)
        }

        if result.count < maximumDabCount, let last = samples.last, let prev = result.last {
            if hypot(last.x - Double(prev.center.x), last.y - Double(prev.center.y)) > stepLength * 0.25 {
                result.append(makeDab(last.x, last.y, last.pressure))
            }
        }

        return result
    }
}

// MARK: - Core Image Retouch Brush & Patch Engine

/// Shared Core Image rendering engine for all Plan 14 retouch brush and patch tools.
/// Viewer preview, interactive drag cache, still export, and video export all invoke this path.
public enum RetouchBrushEngine {
    static func apply(
        _ operation: RetouchOperation,
        to image: CIImage,
        engine: GradeEngine,
        avoidingSpots: [RetouchSpot]
    ) -> CIImage? {
        guard (try? operation.validate()) != nil else { return nil }
        switch operation {
        case .spot(let spot):
            guard let region = RetouchRegion(spot: spot, extent: image.extent),
                  let patch = RetouchKernels.patch(in: image, spot: spot, region: region) else { return nil }
            return patch.composited(over: image).cropped(to: image.extent)
        case .stroke(let stroke):
            return applyStroke(stroke, to: image, engine: engine, avoidingSpots: avoidingSpots)
        case .patch(let patch):
            return applyPatch(patch, to: image)
        }
    }

    // MARK: - Stroke Rendering

    private static func applyStroke(
        _ stroke: RetouchStroke,
        to image: CIImage,
        engine: GradeEngine,
        avoidingSpots: [RetouchSpot]
    ) -> CIImage? {
        let extent = image.extent
        guard stroke.opacity > 0, stroke.flow > 0,
              let mask = RetouchMaskCache.shared.mask(for: .stroke(
                  points: stroke.points, radius: stroke.radius, spacing: stroke.spacing,
                  hardness: stroke.hardness, flow: stroke.flow, extent: .init(extent)
              ), make: {
                  rasterizeStrokeMask(
                      dabs: RetouchDabInterpolator.dabs(for: stroke, in: extent),
                      hardness: stroke.hardness,
                      flow: stroke.flow,
                      extent: extent
                  )
              }) else { return nil }
        let maskImage = mask.image
        let dirtyRect = mask.dirtyRect

        let editedDirty: CIImage?
        switch stroke.tool {
        case .clone:
            editedDirty = renderClone(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .heal, .spotHeal:
            editedDirty = renderHealStroke(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect,
                engine: engine,
                avoidingSpots: avoidingSpots
            )
        case .dodge, .burn:
            editedDirty = renderDodgeBurn(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .sponge:
            editedDirty = renderSponge(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .blur:
            editedDirty = renderBlur(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .sharpen:
            editedDirty = renderSharpen(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .clarity:
            editedDirty = renderClarity(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .smooth:
            editedDirty = renderSmooth(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .redEye:
            editedDirty = renderRedEye(
                stroke: stroke,
                source: image,
                mask: maskImage,
                dirtyRect: dirtyRect
            )
        case .patch:
            return nil
        }

        guard let patched = editedDirty?.cropped(to: dirtyRect) else { return nil }
        return replaceDirtyRect(patched, in: image, dirtyRect: dirtyRect, extent: extent)
    }

    // MARK: - Patch Rendering

    private static func applyPatch(_ patch: RetouchPatch, to image: CIImage) -> CIImage? {
        let extent = image.extent
        let shiftPx = CGPoint(
            x: (patch.sourceOffset.x * extent.width).rounded(),
            y: (patch.sourceOffset.y * extent.height).rounded()
        )
        guard shiftPx != .zero else { return nil }

        let contourPx = patch.contour.map { RetouchRegion.pixelPoint($0, in: extent) }
        let destContour: [CGPoint]
        let donorOffsetPx: CGPoint
        switch patch.mode {
        case .sourceToDestination:
            // Drawn contour is the damaged destination; sample donor from contour + offset.
            destContour = contourPx
            donorOffsetPx = shiftPx
        case .destinationToSource:
            // Drawn contour is clean donor; repair destination at contour + offset.
            destContour = contourPx.map { CGPoint(x: $0.x + shiftPx.x, y: $0.y + shiftPx.y) }
            donorOffsetPx = CGPoint(x: -shiftPx.x, y: -shiftPx.y)
        }

        guard patch.opacity > 0,
              let mask = RetouchMaskCache.shared.mask(for: .polygon(
                  vertices: destContour.map { SIMD2(Double($0.x), Double($0.y)) }, feather: patch.feather,
                  extent: .init(extent)
              ), make: {
                  rasterizePolygonMask(vertices: destContour, feather: patch.feather, extent: extent)
              }) else { return nil }
        let maskImage = mask.image
        let dirtyRect = mask.dirtyRect

        let donorImage = image
            .clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -donorOffsetPx.x, y: -donorOffsetPx.y))

        guard let healed = applyBorderMatchedHeal(
            destination: image,
            donor: donorImage,
            mask: maskImage,
            dirtyRect: dirtyRect,
            featureRadius: mask.polygonRadius,
            blendMode: .normal,
            opacity: patch.opacity
        ) else { return nil }

        return replaceDirtyRect(healed.cropped(to: dirtyRect), in: image, dirtyRect: dirtyRect, extent: extent)
    }

    /// Replaces `image` pixels inside `dirtyRect` with `patched` directly (no SourceOver alpha double-compositing).
    private static func replaceDirtyRect(
        _ patched: CIImage,
        in image: CIImage,
        dirtyRect: CGRect,
        extent: CGRect
    ) -> CIImage {
        let rectVec = CIVector(x: dirtyRect.minX, y: dirtyRect.minY, z: dirtyRect.maxX, w: dirtyRect.maxY)
        return BrushKernels.replaceDirtyRect?.apply(
            extent: extent,
            arguments: [image, patched, rectVec]
        )?.cropped(to: extent) ?? patched.composited(over: image).cropped(to: extent)
    }

    // MARK: - Tool Shaders & Composition

    private static func alignedDonorImage(
        for stroke: RetouchStroke,
        source: CIImage,
        resolvedOffset: CGPoint
    ) -> CIImage {
        let extent = source.extent
        let destOrigin = RetouchRegion.pixelPoint(stroke.points[0].cgPoint, in: extent)
        let transform = stroke.sourceTransform
        if transform.isIdentity {
            let dx = (resolvedOffset.x * extent.width).rounded()
            let dy = (resolvedOffset.y * extent.height).rounded()
            return source
                .clampedToExtent()
                .samplingNearest()
                .transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
        }
        let donorOrigin = CGPoint(
            x: destOrigin.x + resolvedOffset.x * extent.width,
            y: destOrigin.y + resolvedOffset.y * extent.height
        )
        let affine = transform.donorToDestinationPixelTransform(destinationOrigin: destOrigin, donorOrigin: donorOrigin)
        return source.clampedToExtent().transformed(by: affine)
    }

    private static func renderClone(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        guard let offset = stroke.sourceOffset, offset != .zero else { return nil }
        let donor = alignedDonorImage(for: stroke, source: source, resolvedOffset: offset)
        return BrushKernels.blendMasked?.apply(
            extent: dirtyRect,
            arguments: [source, donor, mask, NSNumber(value: Float(stroke.opacity))]
        )
    }

    private static func renderHealStroke(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect,
        engine: GradeEngine,
        avoidingSpots: [RetouchSpot]
    ) -> CIImage? {
        let extent = source.extent
        let resolvedOffset: CGPoint
        if let explicit = stroke.sourceOffset, explicit != .zero {
            resolvedOffset = explicit
        } else if stroke.tool == .spotHeal {
            guard let autoOffset = resolveSpotHealOffset(
                for: stroke,
                in: source,
                engine: engine,
                avoidingSpots: avoidingSpots
            ) else { return nil }
            resolvedOffset = autoOffset
        } else {
            return nil
        }

        let donor = alignedDonorImage(for: stroke, source: source, resolvedOffset: resolvedOffset)
        let radiusPx = CGFloat(stroke.radius) * max(extent.width, extent.height)
        return applyBorderMatchedHeal(
            destination: source,
            donor: donor,
            mask: mask,
            dirtyRect: dirtyRect,
            featureRadius: max(2.0, radiusPx),
            blendMode: stroke.blendMode,
            opacity: stroke.opacity
        )
    }

    public static func resolveSpotHealOffset(
        for stroke: RetouchStroke,
        in image: CIImage,
        engine: GradeEngine,
        avoidingSpots: [RetouchSpot]
    ) -> CGPoint? {
        let count = Double(stroke.points.count)
        let cx = stroke.points.reduce(0.0) { $0 + $1.x } / count
        let cy = stroke.points.reduce(0.0) { $0 + $1.y } / count
        let center = CGPoint(x: cx, y: cy)
        let searchRadius = min(RetouchSpot.radiusRange.upperBound, max(RetouchSpot.radiusRange.lowerBound, stroke.radius))
        if let candidates = try? engine.retouchSourceOffsets(
            in: image,
            center: center,
            radius: searchRadius,
            mode: .heal,
            avoiding: avoidingSpots
        ), let best = candidates.first {
            return best
        }
        // Deterministic in-frame fallback offset if stroke sits near an edge or exceeds spot search bounds.
        let step = max(0.04, min(0.2, stroke.radius * 2.5))
        let fallbacks = [
            CGPoint(x: step, y: 0),
            CGPoint(x: -step, y: 0),
            CGPoint(x: 0, y: step),
            CGPoint(x: 0, y: -step),
        ]
        for candidate in fallbacks {
            let p = CGPoint(x: center.x + candidate.x, y: center.y + candidate.y)
            if RetouchSpot.isInFrame(p) { return candidate }
        }
        return nil
    }

    /// Multi-scale border-normalized healing: extracts high-frequency texture from `donor` while adapting
    /// smoothly to the unmasked border luminance and colour surrounding `dirtyRect` in `destination`.
    private static func applyBorderMatchedHeal(
        destination: CIImage,
        donor: CIImage,
        mask: CIImage,
        dirtyRect: CGRect,
        featureRadius: CGFloat,
        blendMode: RetouchBlendMode,
        opacity: Double
    ) -> CIImage? {
        let extent = destination.extent
        let sigmaFine = min(20.0, max(2.0, featureRadius * 0.9))
        let sigmaWide = min(48.0, max(8.0, featureRadius * 2.5))
        let pad = ceil(sigmaWide * 3.0)
        let workRect = dirtyRect.insetBy(dx: -pad, dy: -pad).intersection(extent)
        guard !workRect.isEmpty else { return nil }

        // Expand mask with zero outside dirtyRect over workRect.
        let zeroMask = CIImage(color: .black).cropped(to: workRect)
        let fullMask = mask.cropped(to: dirtyRect).composited(over: zeroMask).cropped(to: workRect)

        // Build border-weighted images: weight W = 1 outside mask & inside workRect, W = 0 inside mask & outside workRect.
        guard let destWeighted = BrushKernels.borderWeighted?.apply(extent: workRect, arguments: [destination, fullMask]),
              let donorWeighted = BrushKernels.borderWeighted?.apply(extent: workRect, arguments: [donor, fullMask]) else {
            return nil
        }

        let destFine = destWeighted
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaFine])
            .cropped(to: dirtyRect)
        let donorFine = donorWeighted
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaFine])
            .cropped(to: dirtyRect)

        let destWide = destWeighted
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaWide])
            .cropped(to: dirtyRect)
        let donorWide = donorWeighted
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaWide])
            .cropped(to: dirtyRect)

        let replaceFlag: Float = blendMode == .replace ? 1.0 : 0.0
        return BrushKernels.borderMatchedHeal?.apply(
            extent: dirtyRect,
            arguments: [
                destination, donor, mask, destFine, donorFine, destWide, donorWide,
                NSNumber(value: replaceFlag),
                NSNumber(value: Float(opacity)),
            ]
        )
    }

    private static func renderDodgeBurn(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        let isBurn: Float = stroke.tool == .burn ? 1.0 : 0.0
        let rangeCode: Float = switch stroke.toneRange {
        case .shadows: 0.0
        case .midtones: 1.0
        case .highlights: 2.0
        }
        let protect: Float = stroke.protectTones ? 1.0 : 0.0
        return BrushKernels.dodgeBurn?.apply(
            extent: dirtyRect,
            arguments: [
                source, mask,
                CIVector(x: CGFloat(isBurn), y: CGFloat(rangeCode), z: CGFloat(stroke.strength * stroke.opacity), w: CGFloat(protect)),
            ]
        )
    }

    private static func renderSponge(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        let desaturateFlag: Float = stroke.polarity == .desaturate ? 1.0 : 0.0
        return BrushKernels.sponge?.apply(
            extent: dirtyRect,
            arguments: [source, mask, NSNumber(value: desaturateFlag), NSNumber(value: Float(stroke.strength * stroke.opacity))]
        )
    }

    private static func renderBlur(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        let radiusPx = CGFloat(stroke.radius) * max(source.extent.width, source.extent.height)
        let sigma = max(1.0, CGFloat(stroke.strength) * min(24.0, max(2.0, radiusPx * 0.35)))
        let blurred = source
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigma])
            .cropped(to: dirtyRect)
        return BrushKernels.blendMasked?.apply(
            extent: dirtyRect,
            arguments: [source, blurred, mask, NSNumber(value: Float(stroke.opacity))]
        )
    }

    private static func renderSharpen(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        let blurred = source
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.5])
            .cropped(to: dirtyRect)
        return BrushKernels.detailBoost?.apply(
            extent: dirtyRect,
            arguments: [source, blurred, mask, NSNumber(value: Float(stroke.strength * 2.0 * stroke.opacity)), NSNumber(value: Float(0.0))]
        )
    }

    private static func renderClarity(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        let radiusPx = CGFloat(stroke.radius) * max(source.extent.width, source.extent.height)
        let sigma = max(3.0, min(16.0, radiusPx * 0.5))
        let blurred = source
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigma])
            .cropped(to: dirtyRect)
        return BrushKernels.detailBoost?.apply(
            extent: dirtyRect,
            arguments: [source, blurred, mask, NSNumber(value: Float(stroke.strength * 1.5 * stroke.opacity)), NSNumber(value: Float(1.0))]
        )
    }

    private static func renderSmooth(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        let extent = source.extent
        let sigmaColor = Float(0.08 + 0.14 * stroke.strength)
        let stepPx = Float(max(1.0, min(3.0, CGFloat(stroke.radius) * max(extent.width, extent.height) * 0.15)))
        let pad = CGFloat(ceil(stepPx * 2.0)) + 1
        let clamped = source.clampedToExtent()
        return BrushKernels.bilateralSmooth?.apply(
            extent: dirtyRect,
            roiCallback: { index, rect in
                index == 0 ? rect.insetBy(dx: -pad, dy: -pad) : rect
            },
            arguments: [
                clamped, mask,
                CIVector(x: CGFloat(sigmaColor), y: CGFloat(stepPx), z: CGFloat(stroke.strength * stroke.opacity), w: 0),
            ]
        )
    }

    private static func renderRedEye(
        stroke: RetouchStroke,
        source: CIImage,
        mask: CIImage,
        dirtyRect: CGRect
    ) -> CIImage? {
        return BrushKernels.redEye?.apply(
            extent: dirtyRect,
            arguments: [source, mask, NSNumber(value: Float(stroke.strength)), NSNumber(value: Float(stroke.opacity))]
        )
    }

    // MARK: - Mask Rasterization

    private static func rasterizeStrokeMask(
        dabs: [RetouchDab],
        hardness: Double,
        flow: Double,
        extent: CGRect
    ) -> RetouchMask? {
        guard !dabs.isEmpty else { return nil }
        var minX = CGFloat.infinity
        var minY = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var maxY = -CGFloat.infinity
        for dab in dabs {
            minX = min(minX, dab.center.x - dab.radius - 1)
            minY = min(minY, dab.center.y - dab.radius - 1)
            maxX = max(maxX, dab.center.x + dab.radius + 1)
            maxY = max(maxY, dab.center.y + dab.radius + 1)
        }
        let rawRect = CGRect(
            x: floor(minX),
            y: floor(minY),
            width: ceil(maxX) - floor(minX),
            height: ceil(maxY) - floor(minY)
        )
        let dirtyRect = rawRect.intersection(extent)
        guard !dirtyRect.isEmpty, dirtyRect.width >= 1, dirtyRect.height >= 1 else { return nil }

        let maxDim: CGFloat = 1024
        let longEdge = max(dirtyRect.width, dirtyRect.height)
        let scale = longEdge > maxDim ? maxDim / longEdge : 1.0
        let width = max(1, Int((dirtyRect.width * scale).rounded()))
        let height = max(1, Int((dirtyRect.height * scale).rounded()))

        let accum = strokeCoverage(dabs: dabs, hardness: hardness, flow: flow, dirtyRect: dirtyRect,
                                   width: width, height: height)

        // Store unscaled footprint coverage (0...1) so border-weighted healing classifies interior vs exterior
        // independently of stroke opacity; opacity is passed as a uniform to every tool kernel.
        var rgba = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, 1), count: width * height)
        for i in 0..<accum.count {
            let c = min(1.0, max(0.0, accum[i]))
            rgba[i] = SIMD4(c, c, c, 1.0)
        }
        let data = rgba.withUnsafeBytes { Data($0) }
        var maskImage = CIImage(
            bitmapData: data,
            bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: nil
        )
        if width != Int(dirtyRect.width) || height != Int(dirtyRect.height) {
            maskImage = maskImage
                .clampedToExtent()
                .transformed(by: CGAffineTransform(
                    scaleX: dirtyRect.width / CGFloat(width),
                    y: dirtyRect.height / CGFloat(height)
                ))
                .cropped(to: CGRect(origin: .zero, size: dirtyRect.size))
        }
        maskImage = maskImage.transformed(by: CGAffineTransform(translationX: dirtyRect.minX, y: dirtyRect.minY))
            .cropped(to: dirtyRect)
        return RetouchMask(image: maskImage, dirtyRect: dirtyRect, bytes: data.count)
    }

    /// Accumulated coverage of `dabs` over a `width` × `height` bitmap of `dirtyRect`, top row first.
    static func strokeCoverage(
        dabs: [RetouchDab],
        hardness: Double,
        flow: Double,
        dirtyRect: CGRect,
        width: Int,
        height: Int
    ) -> [Float] {
        let sx = Double(width) / Double(dirtyRect.width)
        let sy = Double(height) / Double(dirtyRect.height)
        let hard = min(1.0, max(0.0, hardness))
        let flowF = Float(min(1.0, max(0.0, flow)))

        var accum = [Float](repeating: 0, count: width * height)
        accum.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            nonisolated(unsafe) let pixels = base
            // Rows are independent, and each one still blends the dabs in stroke order.
            concurrentRows(height) { rows in
                for dab in dabs {
                    let cx = Double(dab.center.x - dirtyRect.minX) * sx
                    let cy = Double(dab.center.y - dirtyRect.minY) * sy
                    let rx = Double(dab.radius) * sx
                    let ry = Double(dab.radius) * sy
                    let r = max(0.5, 0.5 * (rx + ry))
                    let inner = r * hard
                    let span = max(1e-5, r - inner)

                    let x0 = max(0, Int(floor(cx - rx - 1)))
                    let x1 = min(width - 1, Int(ceil(cx + rx + 1)))
                    let y0 = max(rows.lowerBound, Int(floor(cy - ry - 1)))
                    let y1 = min(rows.upperBound - 1, Int(ceil(cy + ry + 1)))
                    guard x0 <= x1, y0 <= y1 else { continue }

                    // Most pixels are plainly outside the dab or inside its solid core. The margins are far wider
                    // than the rounding error, so only the feathered ring needs `hypot`, with the same result.
                    let outside = r * r * (1 + 1e-9)
                    let solid = hard >= 0.999 ? r : inner
                    let core = solid * solid * (1 - 1e-9)

                    for py in y0...y1 {
                        let dy = (Double(py) + 0.5) - cy
                        let dy2 = dy * dy
                        if dy2 > outside { continue }
                        let row = pixels + (height - 1 - py) * width
                        for px in x0...x1 {
                            let covered = row[px]
                            // Full coverage stays exactly 1 whatever is blended on top.
                            if covered == 1 { continue }
                            let dx = (Double(px) + 0.5) - cx
                            let d2 = dx * dx + dy2
                            if d2 > outside { continue }
                            let falloff: Float
                            if d2 < core {
                                falloff = 1.0
                            } else {
                                let d = hypot(dx, dy)
                                if d >= r { continue }
                                if hard >= 0.999 || d <= inner {
                                    falloff = 1.0
                                } else {
                                    let t = Float((d - inner) / span)
                                    let smooth = t * t * (3.0 - 2.0 * t)
                                    falloff = 1.0 - smooth
                                }
                            }
                            let dabAlpha = falloff * flowF
                            row[px] = 1.0 - (1.0 - covered) * (1.0 - dabAlpha)
                        }
                    }
                }
            }
        }
        return accum
    }

    private static func rasterizePolygonMask(
        vertices: [CGPoint],
        feather: Double,
        extent: CGRect
    ) -> RetouchMask? {
        guard vertices.count >= 3 else { return nil }
        var minX = CGFloat.infinity
        var minY = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var maxY = -CGFloat.infinity
        for v in vertices {
            minX = min(minX, v.x)
            minY = min(minY, v.y)
            maxX = max(maxX, v.x)
            maxY = max(maxY, v.y)
        }
        let polyW = max(1, maxX - minX)
        let polyH = max(1, maxY - minY)
        let polyRadius = max(2.0, 0.5 * min(polyW, polyH))
        let featherSigma = feather > 0 ? CGFloat(feather) * max(1.0, min(polyW, polyH) * 0.25) : 0
        let pad = ceil(featherSigma * 3.0) + 2
        let dirtyRect = CGRect(
            x: floor(minX - pad),
            y: floor(minY - pad),
            width: ceil(maxX + pad) - floor(minX - pad),
            height: ceil(maxY + pad) - floor(minY - pad)
        ).intersection(extent)
        guard !dirtyRect.isEmpty, dirtyRect.width >= 1, dirtyRect.height >= 1 else { return nil }

        let maxDim: CGFloat = 1024
        let longEdge = max(dirtyRect.width, dirtyRect.height)
        let scale = longEdge > maxDim ? maxDim / longEdge : 1.0
        let width = max(1, Int((dirtyRect.width * scale).rounded()))
        let height = max(1, Int((dirtyRect.height * scale).rounded()))
        let sx = Double(width) / Double(dirtyRect.width)
        let sy = Double(height) / Double(dirtyRect.height)

        let localVerts = vertices.map { v in
            (x: Double(v.x - dirtyRect.minX) * sx, y: Double(v.y - dirtyRect.minY) * sy)
        }

        // Store unscaled polygon footprint (1.0 inside, 0.0 outside) so border-weighted healing stays independent of opacity.
        var rgba = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, 1), count: width * height)
        var crossings: [Double] = []
        crossings.reserveCapacity(localVerts.count)

        for py in 0..<height {
            let y = Double(py) + 0.5
            crossings.removeAll(keepingCapacity: true)
            for i in localVerts.indices {
                let a = localVerts[i]
                let b = localVerts[(i + 1) % localVerts.count]
                if (a.y <= y && b.y > y) || (b.y <= y && a.y > y) {
                    let t = (y - a.y) / (b.y - a.y)
                    crossings.append(a.x + t * (b.x - a.x))
                }
            }
            guard crossings.count >= 2 else { continue }
            crossings.sort()
            let rowBase = (height - 1 - py) * width
            var idx = 0
            while idx + 1 < crossings.count {
                let startX = max(0, Int(ceil(crossings[idx] - 0.5)))
                let endX = min(width - 1, Int(floor(crossings[idx + 1] - 0.5)))
                if startX <= endX {
                    for px in startX...endX {
                        rgba[rowBase + px] = SIMD4(1.0, 1.0, 1.0, 1.0)
                    }
                }
                idx += 2
            }
        }

        let data = rgba.withUnsafeBytes { Data($0) }
        var maskImage = CIImage(
            bitmapData: data,
            bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: nil
        )
        if width != Int(dirtyRect.width) || height != Int(dirtyRect.height) {
            maskImage = maskImage
                .clampedToExtent()
                .transformed(by: CGAffineTransform(
                    scaleX: dirtyRect.width / CGFloat(width),
                    y: dirtyRect.height / CGFloat(height)
                ))
                .cropped(to: CGRect(origin: .zero, size: dirtyRect.size))
        }
        maskImage = maskImage.transformed(by: CGAffineTransform(translationX: dirtyRect.minX, y: dirtyRect.minY))
            .cropped(to: dirtyRect)
        if featherSigma > 0.25 {
            maskImage = maskImage
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: featherSigma])
                .cropped(to: dirtyRect)
        }
        return RetouchMask(image: maskImage, dirtyRect: dirtyRect, polygonRadius: polyRadius, bytes: data.count)
    }
}

// MARK: - Mask Cache

/// A rasterised brush or patch footprint in image pixel coordinates.
struct RetouchMask {
    let image: CIImage
    let dirtyRect: CGRect
    /// Feature radius of a patch; unused for strokes.
    var polygonRadius: CGFloat = 0
    let bytes: Int
}

/// Keeps rasterised masks between renders, so a retouched video or a redrawn picture doesn't rebuild every
/// stroke for each frame. Preview and export share it.
final class RetouchMaskCache: Sendable {
    static let shared = RetouchMaskCache(
        byteLimit: ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 96 << 20 : 256 << 20
    )

    /// Everything the pixels depend on. Dabs, dirty rect and scale all follow from these.
    enum Key: Hashable {
        case stroke(points: [RetouchPoint], radius: Double, spacing: Double, hardness: Double, flow: Double, extent: Rect)
        case polygon(vertices: [SIMD2<Double>], feather: Double, extent: Rect)

        /// `CGRect` is Hashable only from macOS 15.
        struct Rect: Hashable {
            let origin: SIMD2<Double>
            let size: SIMD2<Double>

            init(_ rect: CGRect) {
                origin = SIMD2(Double(rect.origin.x), Double(rect.origin.y))
                size = SIMD2(Double(rect.size.width), Double(rect.size.height))
            }
        }
    }

    private final class KeyBox: NSObject {
        let key: Key

        init(_ key: Key) { self.key = key }

        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? KeyBox)?.key == key }
    }

    private final class Entry {
        let mask: RetouchMask

        init(_ mask: RetouchMask) { self.mask = mask }
    }

    // NSCache is documented as thread-safe, and drops entries under memory pressure.
    private nonisolated(unsafe) let storage = NSCache<KeyBox, Entry>()

    init(byteLimit: Int) {
        storage.totalCostLimit = byteLimit
    }

    func mask(for key: Key, make: () -> RetouchMask?) -> RetouchMask? {
        let box = KeyBox(key)
        if let hit = storage.object(forKey: box) { return hit.mask }
        guard let mask = make() else { return nil }
        storage.setObject(Entry(mask), forKey: box, cost: mask.bytes)
        return mask
    }
}

// MARK: - Core Image Kernels

private enum BrushKernels {
    static let replaceDirtyRect = CIColorKernel(source: """
        kernel vec4 retouchReplaceDirtyRect(__sample base, __sample patched, vec4 rect) {
            vec2 p = destCoord();
            if (p.x >= rect.x && p.y >= rect.y && p.x < rect.z && p.y < rect.w) {
                return patched;
            }
            return base;
        }
        """)

    static let blendMasked = CIColorKernel(source: """
        kernel vec4 retouchBlendMasked(__sample dst, __sample src, __sample mask, float opacity) {
            float donorAlpha = clamp(src.a, 0.0, 1.0);
            float cov = clamp(mask.r, 0.0, 1.0) * clamp(opacity, 0.0, 1.0) * donorAlpha;
            if (cov <= 0.0) { return dst; }
            vec3 dRGB = dst.a > 0.0001 ? dst.rgb / dst.a : vec3(0.0);
            vec3 sRGB = src.a > 0.0001 ? src.rgb / src.a : vec3(0.0);
            vec3 outRGB = mix(dRGB, sRGB, cov);
            return vec4(outRGB * dst.a, dst.a);
        }
        """)

    // Stores (unpremultiplied RGB * W, W) where W = 1 outside mask, 0 inside mask.
    // Blurring all 4 channels yields (Blur(RGB * W), Blur(W)) for exact border-normalized tone estimation.
    static let borderWeighted = CIColorKernel(source: """
        kernel vec4 retouchBorderWeighted(__sample img, __sample mask) {
            float m = clamp(mask.r, 0.0, 1.0);
            float w = (m < 0.05 && img.a >= 0.01) ? 1.0 : 0.0;
            vec3 rgb = img.a > 0.0001 ? img.rgb / img.a : vec3(0.0);
            return vec4(rgb * w, w);
        }
        """)

    static let borderMatchedHeal = CIColorKernel(source: RetouchKernels.healInRange + """
        kernel vec4 retouchBorderMatchedHeal(__sample dst, __sample donor, __sample mask,
                                             __sample dFine, __sample sFine,
                                             __sample dWide, __sample sWide,
                                             float replaceMode, float opacity) {
            float rawCov = clamp(mask.r, 0.0, 1.0);
            float donorAlpha = clamp(donor.a, 0.0, 1.0);
            float shapedCov = replaceMode > 0.5 ? smoothstep(0.05, 0.35, rawCov) : rawCov;
            float effCov = shapedCov * clamp(opacity, 0.0, 1.0) * donorAlpha;
            if (effCov <= 0.0) { return dst; }
            vec3 dRGB = dst.a > 0.0001 ? dst.rgb / dst.a : vec3(0.0);
            vec3 sRGB = donor.a > 0.0001 ? donor.rgb / donor.a : vec3(0.0);

            float fineW = min(dFine.a, sFine.a);
            float wideW = min(dWide.a, sWide.a);
            vec3 dSmoothFine = dFine.a > 0.0001 ? dFine.rgb / dFine.a : dRGB;
            vec3 sSmoothFine = sFine.a > 0.0001 ? sFine.rgb / sFine.a : sRGB;
            vec3 dSmoothWide = dWide.a > 0.0001 ? dWide.rgb / dWide.a : dRGB;
            vec3 sSmoothWide = sWide.a > 0.0001 ? sWide.rgb / sWide.a : sRGB;

            float fineBlend = smoothstep(0.02, 0.25, fineW);
            vec3 dSmooth = mix(dSmoothWide, dSmoothFine, fineBlend);
            vec3 sSmooth = mix(sSmoothWide, sSmoothFine, fineBlend);
            if (wideW <= 0.0001 && fineW <= 0.0001) {
                dSmooth = dRGB;
                sSmooth = sRGB;
            }

            vec3 healed = healInRange(dSmooth + (sRGB - sSmooth), min(min(sRGB, dSmooth), vec3(0.0)));
            vec3 outRGB = mix(dRGB, healed, effCov);
            return vec4(outRGB * dst.a, dst.a);
        }
        """)

    // params: x = isBurn (0 dodge, 1 burn), y = range (0 shadows, 1 midtones, 2 highlights),
    //         z = strength * opacity (0...1), w = protectTones (0/1).
    static let dodgeBurn = CIColorKernel(source: """
        kernel vec4 retouchDodgeBurn(__sample dst, __sample mask, vec4 params) {
            float cov = clamp(mask.r, 0.0, 1.0);
            if (cov <= 0.0 || params.z <= 0.0) { return dst; }
            vec3 rgb = dst.a > 0.0001 ? dst.rgb / dst.a : vec3(0.0);
            float luma = dot(max(rgb, vec3(0.0)), vec3(0.2126, 0.7152, 0.0722));
            float l = clamp(luma, 0.0, 1.0);
            float w = 1.0;
            if (params.y < 0.5) {
                w = 1.0 - smoothstep(0.0, 0.55, l);
            } else if (params.y < 1.5) {
                w = smoothstep(0.02, 0.30, l) * (1.0 - smoothstep(0.70, 0.98, l));
            } else {
                w = smoothstep(0.45, 1.0, l);
            }
            float amt = cov * params.z * w;
            if (amt <= 0.00001) { return dst; }

            vec3 outRGB = rgb;
            if (params.x < 0.5) {
                // Dodge: lift exposure smoothly with highlight headroom protection and wide-gamut preservation.
                float k = 1.0 - exp(-amt * 1.25);
                if (params.w > 0.5) {
                    if (luma <= 1.0) {
                        float newLuma = luma + (1.0 - luma) * k;
                        if (luma > 0.0001) {
                            vec3 scaled = rgb * (newLuma / luma);
                            float peak = max(scaled.r, max(scaled.g, scaled.b));
                            if (peak > 1.0 && luma < 0.999) {
                                float excess = (peak - 1.0) / max(peak - newLuma, 0.0001);
                                scaled = mix(scaled, vec3(newLuma), clamp(excess, 0.0, 1.0));
                            }
                            outRGB = scaled;
                        } else {
                            outRGB = vec3(newLuma);
                        }
                    } else {
                        outRGB = rgb * exp2(amt * 0.5);
                    }
                } else {
                    float hdrGain = exp2(amt * 0.5);
                    vec3 sdrLift = rgb + (vec3(1.0) - rgb) * k;
                    vec3 hdrLift = rgb * hdrGain;
                    outRGB = vec3(
                        rgb.r < 0.0 ? rgb.r : (rgb.r > 1.0 ? hdrLift.r : sdrLift.r),
                        rgb.g < 0.0 ? rgb.g : (rgb.g > 1.0 ? hdrLift.g : sdrLift.g),
                        rgb.b < 0.0 ? rgb.b : (rgb.b > 1.0 ? hdrLift.b : sdrLift.b)
                    );
                }
            } else {
                // Burn: darken monotonically across SDR and extended-linear HDR (>1) while preserving negative P3 channels.
                if (params.w > 0.5) {
                    float factor = exp(-amt * 1.4);
                    outRGB = rgb * factor;
                } else {
                    float burnScale = exp(-amt * 0.6);
                    float gamma = 1.0 + amt * 0.8;
                    vec3 sdr = pow(clamp(rgb, vec3(0.0), vec3(1.0)), vec3(gamma)) * burnScale;
                    vec3 ext = rgb * burnScale;
                    outRGB = vec3(
                        (rgb.r >= 0.0 && rgb.r <= 1.0) ? sdr.r : ext.r,
                        (rgb.g >= 0.0 && rgb.g <= 1.0) ? sdr.g : ext.g,
                        (rgb.b >= 0.0 && rgb.b <= 1.0) ? sdr.b : ext.b
                    );
                }
            }
            return vec4(outRGB * dst.a, dst.a);
        }
        """)

    static let sponge = CIColorKernel(source: """
        kernel vec4 retouchSponge(__sample dst, __sample mask, float desaturate, float strength) {
            float cov = clamp(mask.r, 0.0, 1.0);
            if (cov <= 0.0 || strength <= 0.0) { return dst; }
            vec3 rgb = dst.a > 0.0001 ? dst.rgb / dst.a : vec3(0.0);
            float y = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
            vec3 chroma = rgb - vec3(y);
            float amt = cov * strength;
            float factor = 1.0;
            if (desaturate > 0.5) {
                factor = max(0.0, 1.0 - amt);
            } else {
                float maxC = max(rgb.r, max(rgb.g, rgb.b));
                float minC = min(rgb.r, min(rgb.g, rgb.b));
                float sat = (maxC - minC) / max(maxC, 0.0001);
                float warm = (rgb.r > rgb.g && rgb.g > rgb.b)
                    ? smoothstep(0.15, 0.35, (rgb.r - rgb.g) / max(rgb.r - rgb.b, 0.0001))
                      * (1.0 - smoothstep(0.65, 0.85, (rgb.r - rgb.g) / max(rgb.r - rgb.b, 0.0001)))
                    : 0.0;
                float skinGuard = 1.0 - 0.45 * warm;
                factor = 1.0 + amt * 1.2 * skinGuard * (1.0 - 0.4 * clamp(sat, 0.0, 1.0));
            }
            vec3 outRGB = vec3(y) + chroma * factor;
            if (min(rgb.r, min(rgb.g, rgb.b)) >= 0.0) {
                outRGB = max(outRGB, vec3(0.0));
            }
            return vec4(outRGB * dst.a, dst.a);
        }
        """)

    static let detailBoost = CIColorKernel(source: """
        kernel vec4 retouchDetailBoost(__sample dst, __sample blurred, __sample mask, float gain, float midtoneOnly) {
            float cov = clamp(mask.r, 0.0, 1.0);
            if (cov <= 0.0 || gain <= 0.0) { return dst; }
            vec3 dRGB = dst.a > 0.0001 ? dst.rgb / dst.a : vec3(0.0);
            vec3 bRGB = blurred.a > 0.0001 ? blurred.rgb / blurred.a : vec3(0.0);
            float weight = cov * gain;
            if (midtoneOnly > 0.5) {
                float y = clamp(dot(dRGB, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
                weight *= smoothstep(0.05, 0.30, y) * (1.0 - smoothstep(0.70, 0.95, y));
            }
            vec3 outRGB = dRGB + (dRGB - bRGB) * weight;
            if (min(dRGB.r, min(dRGB.g, dRGB.b)) >= 0.0) {
                outRGB = max(outRGB, vec3(0.0));
            }
            return vec4(outRGB * dst.a, dst.a);
        }
        """)

    // 5x5 edge-preserving bilateral smooth for frequency-aware skin smoothing.
    static let bilateralSmooth = CIKernel(source: """
        kernel vec4 retouchBilateralSmooth(sampler src, sampler mask, vec4 params) {
            vec2 pos = destCoord();
            vec4 centerP = sample(src, samplerTransform(src, pos));
            vec4 maskP = sample(mask, samplerTransform(mask, pos));
            float cov = clamp(maskP.r, 0.0, 1.0) * params.z;
            if (cov <= 0.0) { return centerP; }
            vec3 cRGB = centerP.a > 0.0001 ? centerP.rgb / centerP.a : vec3(0.0);
            float invColor2 = 1.0 / max(2.0 * params.x * params.x, 0.0002);
            float stepPx = params.y;
            vec3 acc = vec3(0.0);
            float wSum = 0.0;
            for (int dy = -2; dy <= 2; dy++) {
                for (int dx = -2; dx <= 2; dx++) {
                    vec2 qPos = pos + vec2(float(dx), float(dy)) * stepPx;
                    vec4 qP = sample(src, samplerTransform(src, qPos));
                    vec3 qRGB = qP.a > 0.0001 ? qP.rgb / qP.a : cRGB;
                    vec3 diff = qRGB - cRGB;
                    float spatialW = exp(-float(dx * dx + dy * dy) * 0.25);
                    float rangeW = exp(-dot(diff, diff) * invColor2);
                    float w = spatialW * rangeW;
                    acc += qRGB * w;
                    wSum += w;
                }
            }
            vec3 smoothed = wSum > 0.0001 ? acc / wSum : cRGB;
            vec3 outRGB = mix(cRGB, smoothed, cov);
            return vec4(outRGB * centerP.a, centerP.a);
        }
        """)

    static let redEye = CIColorKernel(source: """
        kernel vec4 retouchRedEye(__sample dst, __sample mask, float strength, float opacity) {
            float cov = clamp(mask.r, 0.0, 1.0) * clamp(opacity, 0.0, 1.0);
            if (cov <= 0.0) { return dst; }
            vec3 rgb = dst.a > 0.0001 ? dst.rgb / dst.a : vec3(0.0);
            float otherMax = max(rgb.g, rgb.b);
            float otherMean = 0.5 * (rgb.g + rgb.b);
            float excessGate = smoothstep(0.15, 0.32, rgb.r - otherMax);
            float ratioGate = smoothstep(1.75, 2.40, rgb.r / max(otherMean, 0.02));
            float crimsonHue = smoothstep(1.20, 2.20, (rgb.r - rgb.g) / max(abs(rgb.g - rgb.b), 0.05));
            float redMask = excessGate * ratioGate * crimsonHue * cov;
            if (redMask <= 0.0001) { return dst; }
            float darkened = max(0.015, otherMean * (1.0 - 0.65 * clamp(strength, 0.0, 1.0)));
            vec3 outRGB = mix(rgb, vec3(darkened), redMask);
            return vec4(outRGB * dst.a, dst.a);
        }
        """)
}

// MARK: - Incremental Retouch Bake Cache

/// Thread-safe bounded LRU cache baking completed retouch operations into an intermediate image
/// so interactive brush strokes only evaluate the active stroke's dirty rect.
public final class RetouchBakeCache: @unchecked Sendable {
    public static let shared: RetouchBakeCache = {
        let cache = RetouchBakeCache()
        cache.trimUnderMemoryPressure()
        return cache
    }()

    public struct Key: Hashable, Sendable {
        public let sourceFingerprint: String
        public let width: Int
        public let height: Int
        public let originX: Int
        public let originY: Int
        public let operationsDigest: String
        public let isOpaque: Bool

        private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

        public init?(
            sourceFingerprint: String,
            extent: CGRect,
            spots: [RetouchSpot],
            operations: [RetouchOperation],
            time: Double?,
            isOpaque: Bool
        ) {
            guard let operationsDigest = Self.digest(spots: spots, operations: operations, time: time) else {
                return nil
            }
            self.sourceFingerprint = sourceFingerprint
            self.width = Int(extent.width.rounded())
            self.height = Int(extent.height.rounded())
            self.originX = Int(extent.minX.rounded())
            self.originY = Int(extent.minY.rounded())
            self.isOpaque = isOpaque
            self.operationsDigest = operationsDigest
        }

        private static func digest(spots: [RetouchSpot], operations: [RetouchOperation], time: Double?) -> String? {
            struct Payload: Encodable {
                let spots: [RetouchSpot]
                let operations: [RetouchOperation]
                let timeMs: Int64?
            }
            let activeSpots = spots.filter { $0.isActive(at: time) }
            let activeOps = operations.filter { $0.isActive(at: time) }
            let timeMs: Int64? = time.flatMap { $0.isFinite ? Int64(($0 * 1000.0).rounded()) : nil }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(Payload(spots: activeSpots, operations: activeOps, timeMs: timeMs)) else {
                return nil
            }
            return SHA256.hash(data: data).withUnsafeBytes { bytes in
                let count = bytes.count * 2
                return String(unsafeUninitializedCapacity: count) { utf8 in
                    for (index, byte) in bytes.enumerated() {
                        utf8[index * 2] = hexDigits[Int(byte >> 4)]
                        utf8[index * 2 + 1] = hexDigits[Int(byte & 0x0f)]
                    }
                    return count
                }
            }
        }
    }

    private struct Entry {
        let key: Key
        let image: CIImage
        var lastAccess: UInt64

        var bytes: Int { key.width * key.height * 8 }
    }

    /// Donor offset shown for the Spot Heal stroke being drawn.
    private struct LiveSpotHeal {
        let strokeID: UUID
        let sourceFingerprint: String
        var points: [RetouchPoint]
        var offset: CGPoint
        var isSearching = false
    }

    private let lock = NSLock()
    private let capacity: Int
    private let byteLimit: Int
    private var entries: [Key: Entry] = [:]
    private var liveSpotHeal: LiveSpotHeal?
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?
    private var clock: UInt64 = 0
    private var _hitCount: Int = 0
    private var _missCount: Int = 0

    /// `byteLimit` defaults to 512 MB, or 256 MB on Macs with 8 GB of memory. The newest image is kept even if it
    /// is larger than that.
    public init(capacity: Int = 8, byteLimit: Int? = nil) {
        self.capacity = max(1, capacity)
        self.byteLimit = byteLimit ?? (ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 256 << 20 : 512 << 20)
    }

    private func trimUnderMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.evict(maxEntries: 1) }
        }
        memoryPressureSource = source
        source.activate()
    }

    /// Drops the least recently used images until the rest fit. Call with the lock held.
    private func evict(maxEntries: Int) {
        var bytes = entries.values.reduce(0) { $0 + $1.bytes }
        while entries.count > 1, entries.count > maxEntries || bytes > byteLimit {
            guard let oldest = entries.values.min(by: { $0.lastAccess < $1.lastAccess }) else { break }
            entries.removeValue(forKey: oldest.key)
            bytes -= oldest.bytes
        }
    }

    public var entryCount: Int {
        lock.withLock { entries.count }
    }

    public var hitCount: Int {
        lock.withLock { _hitCount }
    }

    public var missCount: Int {
        lock.withLock { _missCount }
    }

    public func invalidate(sourceFingerprint: String? = nil) {
        lock.withLock {
            if let sourceFingerprint {
                entries = entries.filter { $0.key.sourceFingerprint != sourceFingerprint }
            } else {
                entries.removeAll()
            }
        }
    }

    /// Returns a baked intermediate `CIImage` with `spots` and `operations` applied, caching the result.
    public func bakedImage(
        source: CIImage,
        sourceFingerprint: String,
        spots: [RetouchSpot],
        operations: [RetouchOperation],
        at time: Double? = nil,
        engine: GradeEngine
    ) -> CIImage {
        let extent = source.extent
        guard RetouchRegion.supports(extent) else { return source }
        if spots.isEmpty && operations.isEmpty { return source }

        guard let key = Key(
            sourceFingerprint: sourceFingerprint,
            extent: extent,
            spots: spots,
            operations: operations,
            time: time,
            isOpaque: source.isOpaque
        ) else {
            lock.withLock { _missCount += 1 }
            return engine.retouched(source, spots: spots, operations: operations, at: time)
        }

        if let hit = lock.withLock({ () -> CIImage? in
            guard var entry = entries[key] else { return nil }
            clock += 1
            entry.lastAccess = clock
            entries[key] = entry
            _hitCount += 1
            return entry.image
        }) {
            return hit
        }

        let evaluated = engine.retouched(source, spots: spots, operations: operations, at: time)
        let baked: CIImage
        if let cg = engine.context.createCGImage(evaluated, from: extent, format: .RGBAh, colorSpace: GradeEngine.rec709) {
            baked = CIImage(cgImage: cg, options: [.colorSpace: GradeEngine.rec709])
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
                .cropped(to: extent)
        } else {
            baked = evaluated
        }

        lock.withLock {
            _missCount += 1
            clock += 1
            entries[key] = Entry(key: key, image: baked, lastAccess: clock)
            evict(maxEntries: capacity)
        }
        return baked
    }

    /// Bakes all completed operations once via the cache, then evaluates only `activeOperation` on top.
    public func renderWithActiveOperation(
        source: CIImage,
        sourceFingerprint: String,
        spots: [RetouchSpot],
        completedOperations: [RetouchOperation],
        activeOperation: RetouchOperation?,
        at time: Double? = nil,
        engine: GradeEngine
    ) -> CIImage {
        let base = bakedImage(
            source: source,
            sourceFingerprint: sourceFingerprint,
            spots: spots,
            operations: completedOperations,
            at: time,
            engine: engine
        )
        guard var activeOperation else { return base }
        if case .stroke(var stroke) = activeOperation, stroke.tool == .spotHeal,
           stroke.sourceOffset == nil || stroke.sourceOffset == .zero,
           RetouchRegion.supports(base.extent), (try? stroke.validate()) != nil, activeOperation.isActive(at: time) {
            // The engine would find nothing either, so the stroke has no effect.
            guard let offset = liveSpotHealOffset(for: stroke, in: base, sourceFingerprint: sourceFingerprint,
                                                  spots: spots, engine: engine) else { return base }
            stroke.sourceOffset = offset
            activeOperation = .stroke(stroke)
        }
        return engine.applyRetouchOperations([activeOperation], to: base, avoidingSpots: spots, at: time)
    }

    /// The donor search waits for a GPU readback, so only a stroke's first frame waits for it. Later frames show the
    /// last offset found while a new search runs. Committing the stroke searches again with all its points.
    private func liveSpotHealOffset(
        for stroke: RetouchStroke,
        in base: CIImage,
        sourceFingerprint: String,
        spots: [RetouchSpot],
        engine: GradeEngine
    ) -> CGPoint? {
        let known = lock.withLock { () -> (offset: CGPoint, needsSearch: Bool)? in
            guard var live = liveSpotHeal, live.strokeID == stroke.id,
                  live.sourceFingerprint == sourceFingerprint else { return nil }
            let needsSearch = !live.isSearching && live.points != stroke.points
            if needsSearch {
                live.isSearching = true
                live.points = stroke.points
                liveSpotHeal = live
            }
            return (live.offset, needsSearch)
        }
        guard let known else {
            guard let offset = RetouchBrushEngine.resolveSpotHealOffset(
                for: stroke, in: base, engine: engine, avoidingSpots: spots
            ) else { return nil }
            lock.withLock {
                liveSpotHeal = LiveSpotHeal(strokeID: stroke.id, sourceFingerprint: sourceFingerprint,
                                            points: stroke.points, offset: offset)
            }
            return offset
        }
        if known.needsSearch {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let found = RetouchBrushEngine.resolveSpotHealOffset(
                    for: stroke, in: base, engine: engine, avoidingSpots: spots
                )
                lock.withLock {
                    guard liveSpotHeal?.strokeID == stroke.id,
                          liveSpotHeal?.sourceFingerprint == sourceFingerprint else { return }
                    if let found { liveSpotHeal?.offset = found }
                    liveSpotHeal?.isSearching = false
                }
            }
        }
        return known.offset
    }
}

// MARK: - Automated Sensor Dust Detector (Plan 13 Stage 3 / Plan 14 Stage 3)

/// One candidate sensor dust speck detected on flat sky or studio tones.
public struct RetouchDustCandidate: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public var center: CGPoint
    public var radius: Double
    public var confidence: Double
    public var sourceOffset: CGPoint?

    public init(id: UUID = UUID(), center: CGPoint, radius: Double, confidence: Double, sourceOffset: CGPoint? = nil) {
        self.id = id
        self.center = center
        self.radius = radius
        self.confidence = confidence
        self.sourceOffset = sourceOffset
    }
}

/// Scans flat sky/studio-like regions for localized dark circular sensor dust specks.
public enum RetouchDustDetector {
    public static func detect(
        in image: CIImage,
        sensitivity: Double = 0.5,
        maxResults: Int = 32,
        avoiding: [RetouchSpot] = [],
        avoidingOperations: [RetouchOperation] = [],
        engine: GradeEngine = GradeEngine()
    ) throws -> [RetouchDustCandidate] {
        try Task.checkCancellation()
        guard sensitivity.isFinite, (0...1).contains(sensitivity) else {
            throw LuttyError.message("Dust detection sensitivity must be in 0...1.")
        }
        guard maxResults >= 1 else { return [] }
        let extent = image.extent
        guard RetouchRegion.supports(extent) else { return [] }

        let longEdge = max(extent.width, extent.height)
        guard longEdge >= 16 else { return [] }
        let analysisLimit: CGFloat = 512
        let scale = min(1.0, analysisLimit / longEdge)
        let width = max(16, Int((extent.width * scale).rounded()))
        let height = max(16, Int((extent.height * scale).rounded()))
        let sx = CGFloat(width) / extent.width
        let sy = CGFloat(height) / extent.height

        let aligned = image
            .cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy), highQualityDownsample: true)

        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        pixels.withUnsafeMutableBytes { buf in
            engine.context.render(
                aligned,
                toBitmap: buf.baseAddress!,
                rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBAf,
                colorSpace: nil
            )
        }
        try Task.checkCancellation()

        // Extract linear luminance grid (y = 0 at bottom to match Core Image).
        var luma = [Float](repeating: 0, count: width * height)
        var opaque = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            let srcRow = (height - 1 - y) * width
            let dstRow = y * width
            for x in 0..<width {
                let p = pixels[srcRow + x]
                guard p.w >= 0.99, p.x.isFinite, p.y.isFinite, p.z.isFinite else { continue }
                let rgb = SIMD3(p.x, p.y, p.z) / p.w
                luma[dstRow + x] = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
                opaque[dstRow + x] = true
            }
        }

        // Compute local background via separable box blur.
        let analysisLong = max(width, height)
        let bgRadius = max(4, min(16, Int((Double(analysisLong) * 0.04).rounded())))
        let bg = boxBlur(luma, width: width, height: height, radius: bgRadius)

        let minDeficit = Float(0.16 - 0.12 * sensitivity) // 0.16 at sens=0, 0.10 at 0.5, 0.04 at 1.0
        let maxSurroundStd = Float(0.03 + 0.05 * sensitivity)
        let margin = max(3, bgRadius / 2)

        // Flag candidate dust pixels where luminance drops below smooth surround.
        var deficitMap = [Float](repeating: 0, count: width * height)
        for y in margin..<(height - margin) {
            let row = y * width
            for x in margin..<(width - margin) {
                let idx = row + x
                guard opaque[idx] else { continue }
                let localBg = bg[idx]
                guard localBg >= 0.15 else { continue } // Ignore deep black shadows
                let deficit = localBg - luma[idx]
                if deficit >= minDeficit {
                    deficitMap[idx] = deficit
                }
            }
        }

        // Connected-component flood fill on flagged pixels.
        var visited = [Bool](repeating: false, count: width * height)
        var rawCandidates: [(center: CGPoint, radius: Double, confidence: Double)] = []
        let maxClusterPixels = max(16, Int(Double(width * height) * 0.015))
        var stack: [Int] = []

        for y in margin..<(height - margin) {
            for x in margin..<(width - margin) {
                let start = y * width + x
                guard deficitMap[start] > 0, !visited[start] else { continue }
                try Task.checkCancellation()

                stack.removeAll(keepingCapacity: true)
                stack.append(start)
                visited[start] = true

                var minX = x, maxX = x, minY = y, maxY = y
                var sumX = 0.0, sumY = 0.0, sumW = 0.0
                var peakDeficit: Float = 0
                var minClusterLuma = Float.greatestFiniteMagnitude
                var pixelCount = 0

                while let cur = stack.popLast() {
                    let cy = cur / width
                    let cx = cur % width
                    let d = deficitMap[cur]
                    pixelCount += 1
                    minX = min(minX, cx); maxX = max(maxX, cx)
                    minY = min(minY, cy); maxY = max(maxY, cy)
                    sumX += (Double(cx) + 0.5) * Double(d)
                    sumY += (Double(cy) + 0.5) * Double(d)
                    sumW += Double(d)
                    peakDeficit = max(peakDeficit, d)
                    minClusterLuma = min(minClusterLuma, luma[cur])

                    for (nx, ny) in [(cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)] {
                        guard nx >= margin, nx < width - margin, ny >= margin, ny < height - margin else { continue }
                        let nIdx = ny * width + nx
                        if !visited[nIdx] && deficitMap[nIdx] > 0 {
                            visited[nIdx] = true
                            stack.append(nIdx)
                        }
                    }
                }

                guard pixelCount >= 1, pixelCount <= maxClusterPixels, sumW > 0 else { continue }
                let spanX = Double(maxX - minX + 1)
                let spanY = Double(maxY - minY + 1)
                let aspect = max(spanX, spanY) / max(1.0, min(spanX, spanY))
                // Reject long linear edges or stripes; dust specks are roughly compact/round.
                guard aspect <= 2.4 else { continue }

                let cx = sumX / sumW
                let cy = sumY / sumW
                let estRadiusPx = max(1.5, max(sqrt(Double(pixelCount) / .pi), 0.5 * max(spanX, spanY)) * 1.35)
                let normRadius = estRadiusPx / Double(analysisLong)
                guard RetouchSpot.radiusRange.contains(normRadius) else { continue }

                // Check surround flatness on an annulus just outside the speck.
                let ringR = max(estRadiusPx + 2.0, estRadiusPx * 1.8)
                var ringSamples: [Float] = []
                ringSamples.reserveCapacity(16)
                for k in 0..<16 {
                    let angle = Double(k) * (.pi / 8.0)
                    let rx = Int((cx + cos(angle) * ringR).rounded(.down))
                    let ry = Int((cy + sin(angle) * ringR).rounded(.down))
                    guard rx >= 0, rx < width, ry >= 0, ry < height else { continue }
                    let rIdx = ry * width + rx
                    if opaque[rIdx] { ringSamples.append(luma[rIdx]) }
                }
                guard ringSamples.count >= 10 else { continue }
                let ringMean = ringSamples.reduce(0, +) / Float(ringSamples.count)
                let ringVar = ringSamples.reduce(0) { $0 + ($1 - ringMean) * ($1 - ringMean) } / Float(ringSamples.count)
                let ringStd = sqrt(ringVar)
                guard ringStd <= maxSurroundStd else { continue }

                // Verify speck is meaningfully darker than its own clean ring.
                let ringDeficit = ringMean - minClusterLuma
                guard ringDeficit >= minDeficit else { continue }

                let contrastScore = min(1.0, Double(ringDeficit) / max(0.05, Double(ringMean) * 0.6))
                let flatnessScore = max(0.0, 1.0 - Double(ringStd / max(maxSurroundStd, 1e-4)))
                let confidence = min(1.0, max(0.05, 0.65 * contrastScore + 0.35 * flatnessScore))

                let normCenter = CGPoint(x: cx / Double(width), y: cy / Double(height))
                guard RetouchSpot.isInFrame(normCenter) else { continue }
                rawCandidates.append((normCenter, normRadius, confidence))
            }
        }

        rawCandidates.sort { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            if lhs.center.y != rhs.center.y { return lhs.center.y < rhs.center.y }
            return lhs.center.x < rhs.center.x
        }

        // Deduplicate overlapping candidates in aspect-normalized units and resolve clean donor offsets.
        let aspectX = Double(extent.width) / Double(longEdge)
        let aspectY = Double(extent.height) / Double(longEdge)
        let coverage = existingCoverage(
            spots: avoiding,
            operations: avoidingOperations,
            aspectX: aspectX,
            aspectY: aspectY
        )
        var results: [RetouchDustCandidate] = []
        for candidate in rawCandidates {
            if results.count >= maxResults { break }
            try Task.checkCancellation()
            if overlapsExistingCoverage(
                center: candidate.center,
                radius: candidate.radius,
                coverage: coverage,
                aspectX: aspectX,
                aspectY: aspectY
            ) {
                continue
            }
            let overlaps = results.contains { existing in
                let d = hypot(Double(existing.center.x - candidate.center.x) * aspectX,
                              Double(existing.center.y - candidate.center.y) * aspectY)
                return d < max(existing.radius, candidate.radius) * 1.25
            }
            if overlaps { continue }
            let offset = (try? engine.retouchSourceOffsets(
                in: image,
                center: candidate.center,
                radius: candidate.radius,
                mode: .heal,
                avoiding: avoiding
            ).first) ?? nil
            results.append(RetouchDustCandidate(
                center: candidate.center,
                radius: candidate.radius,
                confidence: candidate.confidence,
                sourceOffset: offset
            ))
        }

        return results
    }

    /// Converts a single detected dust candidate into a validated `.spotHeal` `RetouchOperation`.
    public static func makeSpotHealOperation(from candidate: RetouchDustCandidate) -> RetouchOperation? {
        let clampedRadius = min(
            RetouchStroke.radiusRange.upperBound,
            max(RetouchStroke.radiusRange.lowerBound, candidate.radius)
        )
        var offset = candidate.sourceOffset
        var origin: CGPoint?
        if let off = offset,
           off.x.isFinite, off.y.isFinite, off != .zero,
           (-1...1).contains(off.x), (-1...1).contains(off.y) {
            let donor = CGPoint(x: candidate.center.x + off.x, y: candidate.center.y + off.y)
            if (0...1).contains(donor.x), (0...1).contains(donor.y) {
                origin = donor
            } else {
                offset = nil
            }
        } else {
            offset = nil
        }
        guard let stroke = try? RetouchStroke(
            tool: .spotHeal,
            points: [RetouchPoint(point: candidate.center)],
            radius: clampedRadius,
            hardness: 0.6,
            spacing: 0.15,
            opacity: 1.0,
            flow: 1.0,
            aligned: false,
            blendMode: .normal,
            sourceOrigin: origin,
            sourceOffset: offset
        ) else {
            return nil
        }
        return .stroke(stroke)
    }

    /// Converts up to `limit` detected dust candidates into validated `.spotHeal` `RetouchOperation` values.
    public static func makeSpotHealOperations(
        from candidates: [RetouchDustCandidate],
        limit: Int = RetouchOperation.maximumCount
    ) -> [RetouchOperation] {
        guard limit > 0 else { return [] }
        var operations: [RetouchOperation] = []
        operations.reserveCapacity(min(candidates.count, limit))
        for candidate in candidates {
            if operations.count >= limit { break }
            if let op = makeSpotHealOperation(from: candidate) {
                operations.append(op)
            }
        }
        return operations
    }

    private struct CoverageCircle {
        let center: CGPoint
        let radius: Double
    }

    private static let maxCoveragePointsPerStroke = 256

    private static func existingCoverage(
        spots: [RetouchSpot],
        operations: [RetouchOperation],
        aspectX: Double,
        aspectY: Double
    ) -> [CoverageCircle] {
        var coverage: [CoverageCircle] = []
        coverage.reserveCapacity(spots.count + operations.count)
        for spot in spots where spot.opacity > 0 && spot.radius.isFinite && spot.radius >= 0
            && spot.center.x.isFinite && spot.center.y.isFinite {
            coverage.append(CoverageCircle(center: spot.center, radius: spot.radius))
        }
        // Only donor-based edits (spot heal/heal/clone/patch, incl. circular spots) remove a speck;
        // direct brushes (dodge, sponge, …) must not suppress a dust suggestion.
        for operation in operations where operation.visible && operation.opacity > 0 && operation.tool.usesDonor {
            switch operation {
            case .spot(let spot):
                guard spot.radius.isFinite, spot.radius >= 0,
                      spot.center.x.isFinite, spot.center.y.isFinite else { continue }
                coverage.append(CoverageCircle(center: spot.center, radius: spot.radius))
            case .stroke(let stroke):
                let points = stroke.points
                guard !points.isEmpty, stroke.radius.isFinite, stroke.radius >= 0 else { continue }
                if points.count <= maxCoveragePointsPerStroke {
                    for point in points where point.x.isFinite && point.y.isFinite {
                        coverage.append(CoverageCircle(center: point.cgPoint, radius: stroke.radius))
                    }
                } else {
                    let lastIndex = points.count - 1
                    let denominator = maxCoveragePointsPerStroke - 1
                    for i in 0..<maxCoveragePointsPerStroke {
                        let point = points[(i * lastIndex) / denominator]
                        guard point.x.isFinite, point.y.isFinite else { continue }
                        coverage.append(CoverageCircle(center: point.cgPoint, radius: stroke.radius))
                    }
                }
            case .patch(let patch):
                guard !patch.contour.isEmpty else { continue }
                let centroid = patch.centroid
                guard centroid.x.isFinite, centroid.y.isFinite else { continue }
                var maxRadius = 0.0
                for vertex in patch.contour where vertex.x.isFinite && vertex.y.isFinite {
                    let d = hypot(Double(vertex.x - centroid.x) * aspectX,
                                  Double(vertex.y - centroid.y) * aspectY)
                    if d > maxRadius { maxRadius = d }
                }
                coverage.append(CoverageCircle(center: centroid, radius: maxRadius))
            }
        }
        return coverage
    }

    private static func overlapsExistingCoverage(
        center: CGPoint,
        radius: Double,
        coverage: [CoverageCircle],
        aspectX: Double,
        aspectY: Double
    ) -> Bool {
        coverage.contains { circle in
            let d = hypot(Double(circle.center.x - center.x) * aspectX,
                          Double(circle.center.y - center.y) * aspectY)
            return d < max(circle.radius, radius) * 1.25
        }
    }

    private static func boxBlur(_ input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var temp = [Float](repeating: 0, count: width * height)
        var output = [Float](repeating: 0, count: width * height)

        // Horizontal pass with running prefix sums.
        for y in 0..<height {
            let row = y * width
            var prefix = [Float](repeating: 0, count: width + 1)
            for x in 0..<width { prefix[x + 1] = prefix[x] + input[row + x] }
            for x in 0..<width {
                let x0 = max(0, x - radius)
                let x1 = min(width - 1, x + radius)
                temp[row + x] = (prefix[x1 + 1] - prefix[x0]) / Float(x1 - x0 + 1)
            }
        }

        // Vertical pass with running prefix sums.
        var colPrefix = [Float](repeating: 0, count: height + 1)
        for x in 0..<width {
            colPrefix[0] = 0
            for y in 0..<height { colPrefix[y + 1] = colPrefix[y] + temp[y * width + x] }
            for y in 0..<height {
                let y0 = max(0, y - radius)
                let y1 = min(height - 1, y + radius)
                output[y * width + x] = (colPrefix[y1 + 1] - colPrefix[y0]) / Float(y1 - y0 + 1)
            }
        }
        return output
    }
}
