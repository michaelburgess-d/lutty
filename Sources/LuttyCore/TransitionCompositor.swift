import CoreGraphics
import CoreImage
import Foundation

/// Deterministic linear-light HDR-safe Core Image transition compositor shared identically
/// by live preview (`Viewer`) and export (`VideoExport`).
public enum TransitionCompositor {
    private static let extendedLinearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)

    private static let linearMixKernel = CIColorKernel(source: """
        kernel vec4 luttyTransitionMix(__sample outgoing, __sample incoming, float mixFactor) {
            vec4 blended = mix(outgoing, incoming, mixFactor);
            return vec4(blended.rgb, clamp(blended.a, 0.0, 1.0));
        }
        """)!

    private static let dipKernel = CIColorKernel(source: """
        kernel vec4 luttyTransitionDip(__sample image, vec3 targetColor, float factor) {
            vec3 rgb = mix(image.rgb, targetColor, factor);
            return vec4(rgb, clamp(image.a, 0.0, 1.0));
        }
        """)!

    private static let wipeKernel = CIColorKernel(source: """
        kernel vec4 luttyTransitionWipe(
            __sample outgoing,
            __sample incoming,
            vec4 extent,
            float directionCode,
            float progress,
            float feather
        ) {
            vec2 pos = destCoord();
            float nx = (pos.x - extent.x) / max(extent.z, 1.0);
            float ny = (pos.y - extent.y) / max(extent.w, 1.0);
            float coord = (directionCode < 0.5) ? (1.0 - nx)
                        : (directionCode < 1.5) ? nx
                        : (directionCode < 2.5) ? ny
                        : (1.0 - ny);
            float f = max(0.001, feather * 0.5);
            float edge = progress * (1.0 + 2.0 * f) - f;
            float mask = 1.0 - smoothstep(edge - f, edge + f, coord);
            vec4 blended = mix(outgoing, incoming, mask);
            return vec4(blended.rgb, clamp(blended.a, 0.0, 1.0));
        }
        """)!

    private static let flashKernel = CIColorKernel(source: """
        kernel vec4 luttyTransitionFlash(__sample base, __sample bloom, float bell) {
            vec3 warmFlash = vec3(1.05, 1.00, 0.92) * (bell * 1.35);
            vec3 glow = max(bloom.rgb, vec3(0.0)) * (bell * 0.65);
            vec3 rgb = base.rgb + warmFlash + glow;
            return vec4(rgb, clamp(base.a, 0.0, 1.0));
        }
        """)!

    private static let filmBurnKernel = CIColorKernel(source: """
        kernel vec4 luttyTransitionFilmBurn(__sample base, vec4 extent, float t, float bell) {
            vec2 uv = (destCoord() - extent.xy) / max(extent.zw, vec2(1.0));
            float sweep = uv.x * 1.15 + uv.y * 0.35 - (t * 1.9 - 0.45);
            float wave1 = exp(-sweep * sweep * 5.0);
            float flareX = uv.x - (0.15 + 0.70 * t);
            float flareY = uv.y - (0.65 - 0.25 * sin(t * 3.14159265));
            float halo = exp(-(flareX * flareX * 4.5 + flareY * flareY * 3.0));
            float organic = 0.65 + 0.35 * sin(uv.x * 7.0 + uv.y * 4.5 + t * 5.0) * cos(uv.y * 5.5 - t * 3.5);
            float leak = clamp((wave1 * 0.75 + halo * 0.85) * organic, 0.0, 1.8) * bell;

            vec3 deepRed = vec3(0.95, 0.14, 0.02);
            vec3 warmAmber = vec3(1.25, 0.52, 0.06);
            vec3 hotCore = vec3(1.45, 1.05, 0.48);

            vec3 burn = deepRed * smoothstep(0.0, 0.45, leak) * 0.75
                      + warmAmber * smoothstep(0.20, 0.85, leak) * 0.95
                      + hotCore * smoothstep(0.55, 1.35, leak) * 0.85;

            vec3 rgb = base.rgb + burn - min(max(base.rgb, vec3(0.0)), vec3(1.0)) * min(burn, vec3(1.0)) * 0.30;
            return vec4(rgb, clamp(base.a, 0.0, 1.0));
        }
        """)!

    /// Composites `outgoing` and `incoming` according to `transition` at normalized `progress` (`0...1`),
    /// operating in extended linear light and bounding the output strictly to `canvasExtent`.
    public static func composite(
        outgoing: CIImage,
        incoming: CIImage,
        transition: TimelineTransition,
        progress: Double,
        canvasExtent: CGRect
    ) -> CIImage {
        let extent: CGRect
        if canvasExtent.isEmpty || canvasExtent.isInfinite {
            let union = outgoing.extent.union(incoming.extent)
            extent = (union.isEmpty || union.isInfinite) ? outgoing.extent : union
        } else {
            extent = canvasExtent
        }

        let t = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        if t <= 0.0001 {
            return outgoing.cropped(to: extent)
        }
        if t >= 0.9999 {
            return incoming.cropped(to: extent)
        }

        let outCropped = outgoing.cropped(to: extent)
        let inCropped = incoming.cropped(to: extent)
        let outLin = toExtendedLinear(outCropped)
        let inLin = toExtendedLinear(inCropped)

        let linearResult: CIImage
        switch transition.kind {
        case .dissolve:
            linearResult = linearMix(outLin, inLin, mix: t, extent: extent)

        case .dipBlack:
            linearResult = dip(outgoing: outLin, incoming: inLin, target: CIVector(x: 0, y: 0, z: 0), progress: t, extent: extent)

        case .dipWhite:
            linearResult = dip(outgoing: outLin, incoming: inLin, target: CIVector(x: 1, y: 1, z: 1), progress: t, extent: extent)

        case .slide:
            linearResult = slide(outgoing: outLin, incoming: inLin, direction: transition.direction, progress: t, extent: extent)

        case .wipe:
            linearResult = wipe(outgoing: outLin, incoming: inLin, direction: transition.direction, feather: transition.feather, progress: t, extent: extent)

        case .whipBlur:
            linearResult = whipBlur(outgoing: outLin, incoming: inLin, direction: transition.direction, progress: t, extent: extent)

        case .zoomCut:
            linearResult = zoomCut(outgoing: outLin, incoming: inLin, progress: t, extent: extent)

        case .flash:
            linearResult = flash(outgoing: outLin, incoming: inLin, progress: t, extent: extent)

        case .filmBurn:
            linearResult = filmBurn(outgoing: outLin, incoming: inLin, progress: t, extent: extent)
        }

        return fromExtendedLinear(linearResult.cropped(to: extent)).cropped(to: extent)
    }

    // MARK: - Transition Implementations

    private static func linearMix(_ outgoing: CIImage, _ incoming: CIImage, mix: Double, extent: CGRect) -> CIImage {
        let clamped = min(1.0, max(0.0, mix))
        return linearMixKernel.apply(
            extent: extent,
            arguments: [outgoing, incoming, Float(clamped)]
        ) ?? outgoing.cropped(to: extent)
    }

    private static func dip(
        outgoing: CIImage,
        incoming: CIImage,
        target: CIVector,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        if t < 0.5 {
            let factor = smoothstep(t * 2.0)
            return dipKernel.apply(extent: extent, arguments: [outgoing, target, Float(factor)])
                ?? outgoing.cropped(to: extent)
        } else {
            let factor = 1.0 - smoothstep((t - 0.5) * 2.0)
            return dipKernel.apply(extent: extent, arguments: [incoming, target, Float(factor)])
                ?? incoming.cropped(to: extent)
        }
    }

    private static func slide(
        outgoing: CIImage,
        incoming: CIImage,
        direction: TransitionDirection,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        let u = smoothstep(t)
        let w = extent.width
        let h = extent.height
        let outOffset: CGPoint
        let inOffset: CGPoint
        switch direction {
        case .left:
            outOffset = CGPoint(x: -u * w, y: 0)
            inOffset = CGPoint(x: (1.0 - u) * w, y: 0)
        case .right:
            outOffset = CGPoint(x: u * w, y: 0)
            inOffset = CGPoint(x: -(1.0 - u) * w, y: 0)
        case .up:
            outOffset = CGPoint(x: 0, y: u * h)
            inOffset = CGPoint(x: 0, y: -(1.0 - u) * h)
        case .down:
            outOffset = CGPoint(x: 0, y: -u * h)
            inOffset = CGPoint(x: 0, y: (1.0 - u) * h)
        }
        let shiftedOut = outgoing
            .cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: outOffset.x, y: outOffset.y))
        let shiftedIn = incoming
            .cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: inOffset.x, y: inOffset.y))
        return shiftedIn.composited(over: shiftedOut).cropped(to: extent)
    }

    private static func wipe(
        outgoing: CIImage,
        incoming: CIImage,
        direction: TransitionDirection,
        feather: Double,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        let u = smoothstep(t)
        let dirCode: Float
        switch direction {
        case .left: dirCode = 0.0
        case .right: dirCode = 1.0
        case .up: dirCode = 2.0
        case .down: dirCode = 3.0
        }
        let extentVec = CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height)
        return wipeKernel.apply(
            extent: extent,
            arguments: [outgoing, incoming, extentVec, dirCode, Float(u), Float(feather)]
        ) ?? outgoing.cropped(to: extent)
    }

    private static func whipBlur(
        outgoing: CIImage,
        incoming: CIImage,
        direction: TransitionDirection,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        let u = smoothstep(t)
        let bell = sin(t * .pi)
        let w = extent.width
        let h = extent.height
        let radius = min(120.0, max(w, h) * 0.08 * bell)
        let angle: Double
        let outShift: CGPoint
        let inShift: CGPoint
        let travel = 0.35
        switch direction {
        case .left:
            angle = 0
            outShift = CGPoint(x: -u * travel * w, y: 0)
            inShift = CGPoint(x: (1.0 - u) * travel * w, y: 0)
        case .right:
            angle = 0
            outShift = CGPoint(x: u * travel * w, y: 0)
            inShift = CGPoint(x: -(1.0 - u) * travel * w, y: 0)
        case .up:
            angle = .pi * 0.5
            outShift = CGPoint(x: 0, y: u * travel * h)
            inShift = CGPoint(x: 0, y: -(1.0 - u) * travel * h)
        case .down:
            angle = .pi * 0.5
            outShift = CGPoint(x: 0, y: -u * travel * h)
            inShift = CGPoint(x: 0, y: (1.0 - u) * travel * h)
        }

        let movedOut = outgoing
            .cropped(to: extent)
            .clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: outShift.x, y: outShift.y))
        let movedIn = incoming
            .cropped(to: extent)
            .clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: inShift.x, y: inShift.y))

        let blurredOut: CIImage
        let blurredIn: CIImage
        if radius > 0.25 {
            blurredOut = movedOut.applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: radius,
                kCIInputAngleKey: angle,
            ]).cropped(to: extent)
            blurredIn = movedIn.applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: radius,
                kCIInputAngleKey: angle,
            ]).cropped(to: extent)
        } else {
            blurredOut = movedOut.cropped(to: extent)
            blurredIn = movedIn.cropped(to: extent)
        }

        let blendPhase = smoothstep(min(1.0, max(0.0, (t - 0.15) / 0.70)))
        return linearMix(blurredOut, blurredIn, mix: blendPhase, extent: extent)
    }

    private static func zoomCut(
        outgoing: CIImage,
        incoming: CIImage,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        let u = smoothstep(t)
        let bell = sin(t * .pi)
        let center = CGPoint(x: extent.midX, y: extent.midY)

        // Outgoing punches in (1.0 -> 1.32x); incoming settles (0.82 -> 1.0x).
        let outScale = 1.0 + 0.32 * u
        let inScale = 0.82 + 0.18 * u

        let scaledOut = scaleAroundCenter(outgoing.cropped(to: extent).clampedToExtent(), scale: outScale, center: center)
        let scaledIn = scaleAroundCenter(incoming.cropped(to: extent).clampedToExtent(), scale: inScale, center: center)

        let zoomAmount = min(20.0, min(extent.width, extent.height) * 0.03 * bell)
        let centerVec = CIVector(x: center.x, y: center.y)
        let processedOut: CIImage
        let processedIn: CIImage
        if zoomAmount > 0.25 {
            processedOut = scaledOut.applyingFilter("CIZoomBlur", parameters: [
                kCIInputCenterKey: centerVec,
                "inputAmount": zoomAmount,
            ]).cropped(to: extent)
            processedIn = scaledIn.applyingFilter("CIZoomBlur", parameters: [
                kCIInputCenterKey: centerVec,
                "inputAmount": zoomAmount,
            ]).cropped(to: extent)
        } else {
            processedOut = scaledOut.cropped(to: extent)
            processedIn = scaledIn.cropped(to: extent)
        }

        return linearMix(processedOut, processedIn, mix: u, extent: extent)
    }

    private static func flash(
        outgoing: CIImage,
        incoming: CIImage,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        let mixPhase = smoothstep(min(1.0, max(0.0, (t - 0.15) / 0.70)))
        let base = linearMix(outgoing, incoming, mix: mixPhase, extent: extent)
        let bell = pow(max(0.0, sin(t * .pi)), 1.6)
        let blurRadius = max(1.0, min(48.0, min(extent.width, extent.height) * 0.04 * bell))
        let bloom = base
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
            .cropped(to: extent)
        return flashKernel.apply(extent: extent, arguments: [base, bloom, Float(bell)]) ?? base
    }

    private static func filmBurn(
        outgoing: CIImage,
        incoming: CIImage,
        progress t: Double,
        extent: CGRect
    ) -> CIImage {
        let base = linearMix(outgoing, incoming, mix: smoothstep(t), extent: extent)
        let bell = pow(max(0.0, sin(t * .pi)), 1.2)
        let extentVec = CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height)
        return filmBurnKernel.apply(extent: extent, arguments: [base, extentVec, Float(t), Float(bell)]) ?? base
    }

    // MARK: - Helpers

    private static func smoothstep(_ x: Double) -> Double {
        let c = min(1.0, max(0.0, x))
        return c * c * (3.0 - 2.0 * c)
    }

    private static func scaleAroundCenter(_ image: CIImage, scale: Double, center: CGPoint) -> CIImage {
        let s = CGFloat(scale)
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: s, y: s)
            .translatedBy(x: -center.x, y: -center.y)
        return image.transformed(by: transform)
    }

    private static func toExtendedLinear(_ image: CIImage) -> CIImage {
        extendedLinearSRGB.flatMap { image.matchedFromWorkingSpace(to: $0) } ?? image
    }

    private static func fromExtendedLinear(_ image: CIImage) -> CIImage {
        extendedLinearSRGB.flatMap { image.matchedToWorkingSpace(from: $0) } ?? image
    }
}
