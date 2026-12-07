import CoreGraphics
import CoreImage
import Foundation

/// Backing container rendered behind text and title overlays.
public enum TextBackingStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case pill
    case lowerThirdBar
    case frosted

    public var displayName: String {
        switch self {
        case .none: "None"
        case .pill: "Pill"
        case .lowerThirdBar: "Lower Third Bar"
        case .frosted: "Frosted"
        }
    }
}

/// GPU-accelerated enter/exit motion style for timed text overlays and titles.
public enum TextAnimationKind: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case fade
    case slideUp
    case slideDown
    case slideLeft
    case slideRight
    case pop
    case blurReveal
    case typewriter

    public var displayName: String {
        switch self {
        case .none: "None"
        case .fade: "Fade"
        case .slideUp: "Slide Up"
        case .slideDown: "Slide Down"
        case .slideLeft: "Slide Left"
        case .slideRight: "Slide Right"
        case .pop: "Pop"
        case .blurReveal: "Blur Reveal"
        case .typewriter: "Typewriter"
        }
    }
}

/// Evaluated per-frame animation state for a `TextOverlay`.
/// `offsetX` and `offsetY` are normalized fractions of canvas width/height in Core Image y-up coordinates.
/// `blurRadius` is in logical 1080p-reference pixels (scaled proportionally to frame short edge at render time).
public struct TextAnimationSample: Equatable, Sendable {
    public static let identity = TextAnimationSample()

    public var opacity: Double
    public var offsetX: Double
    public var offsetY: Double
    public var scale: Double
    public var blurRadius: Double
    public var visibleCharacterFraction: Double

    public init(
        opacity: Double = 1.0,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0,
        scale: Double = 1.0,
        blurRadius: Double = 0.0,
        visibleCharacterFraction: Double = 1.0
    ) {
        self.opacity = opacity
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.scale = scale
        self.blurRadius = blurRadius
        self.visibleCharacterFraction = visibleCharacterFraction
    }
}

/// Pure, deterministic evaluator for `TextOverlay` enter and exit animations.
public enum TextAnimationEvaluator {
    public static func evaluate(
        overlay: TextOverlay,
        at time: Double?,
        clipDuration: Double? = nil
    ) -> TextAnimationSample {
        guard overlay.enterAnimation != .none || overlay.exitAnimation != .none else {
            return .identity
        }
        // Stills (`time == nil`) always show the fully entered overlay at rest.
        guard let time, time.isFinite else {
            return .identity
        }

        let winStart = overlay.start.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
        let winEnd: Double? = overlay.end.flatMap { $0.isFinite ? $0 : nil }
            ?? clipDuration.flatMap { ($0.isFinite && $0 > winStart) ? $0 : nil }

        var enterDur = overlay.enterAnimation == .none
            ? 0.0
            : max(0.0, overlay.enterDuration.isFinite ? overlay.enterDuration : 0.35)
        var exitDur = overlay.exitAnimation == .none
            ? 0.0
            : max(0.0, overlay.exitDuration.isFinite ? overlay.exitDuration : 0.30)

        if let winEnd {
            let span = max(0.0, winEnd - winStart)
            if span <= 1e-9 {
                return TextAnimationSample(opacity: 0.0, visibleCharacterFraction: 0.0)
            }
            let total = enterDur + exitDur
            if total > span && total > 1e-9 {
                let ratio = span / total
                enterDur *= ratio
                exitDur *= ratio
            }
        }

        var sample = TextAnimationSample.identity

        // Enter window: [winStart, winStart + enterDur)
        if overlay.enterAnimation != .none, enterDur > 1e-9, time < winStart + enterDur {
            let p = clamp((time - winStart) / enterDur, 0.0, 1.0)
            applyEnter(overlay.enterAnimation, progress: p, to: &sample)
        }

        // Exit window: (winEnd - exitDur, winEnd]
        if overlay.exitAnimation != .none, let winEnd, exitDur > 1e-9, time > winEnd - exitDur {
            let q = clamp((time - (winEnd - exitDur)) / exitDur, 0.0, 1.0)
            applyExit(overlay.exitAnimation, progress: q, to: &sample)
        } else if let winEnd, time >= winEnd {
            // Past end without an explicit exit curve: fully hidden.
            sample.opacity = 0.0
        }

        return sample
    }

    /// Slices `text` cleanly to the integer visible character prefix for `.typewriter` progress.
    public static func visibleCharacterCount(total: Int, fraction: Double) -> Int {
        guard total > 0, fraction.isFinite else { return 0 }
        if fraction >= 1.0 - 1e-9 { return total }
        if fraction <= 1e-9 { return 0 }
        return max(0, min(total, Int((Double(total) * fraction).rounded(.down))))
    }

    public static func visibleText(_ text: String, fraction: Double) -> String {
        let count = visibleCharacterCount(total: text.count, fraction: fraction)
        if count >= text.count { return text }
        if count <= 0 { return "" }
        return String(text.prefix(count))
    }

    // MARK: - Curves

    private static func applyEnter(
        _ kind: TextAnimationKind,
        progress p: Double,
        to sample: inout TextAnimationSample
    ) {
        let smooth = smoothstep(p)
        let easeOut = easeOutCubic(p)
        switch kind {
        case .none:
            break
        case .fade:
            sample.opacity *= smooth
        case .slideUp:
            sample.opacity *= clamp(p * 2.5, 0.0, 1.0)
            sample.offsetY -= (1.0 - easeOut) * 0.055
        case .slideDown:
            sample.opacity *= clamp(p * 2.5, 0.0, 1.0)
            sample.offsetY += (1.0 - easeOut) * 0.055
        case .slideLeft:
            sample.opacity *= clamp(p * 2.5, 0.0, 1.0)
            sample.offsetX += (1.0 - easeOut) * 0.065
        case .slideRight:
            sample.opacity *= clamp(p * 2.5, 0.0, 1.0)
            sample.offsetX -= (1.0 - easeOut) * 0.065
        case .pop:
            // Spring-like easeOutBack overshoot: 0.65 -> ~1.06 -> 1.0.
            let back = easeOutBack(p)
            sample.scale *= max(0.2, 0.65 + 0.35 * back)
            sample.opacity *= clamp(p * 3.0, 0.0, 1.0)
        case .blurReveal:
            sample.opacity *= smooth
            sample.blurRadius += (1.0 - easeOut) * 18.0
            sample.scale *= 1.0 + (1.0 - easeOut) * 0.04
        case .typewriter:
            sample.visibleCharacterFraction = min(sample.visibleCharacterFraction, p)
        }
    }

    private static func applyExit(
        _ kind: TextAnimationKind,
        progress q: Double,
        to sample: inout TextAnimationSample
    ) {
        let smooth = smoothstep(q)
        let easeIn = easeInCubic(q)
        switch kind {
        case .none:
            break
        case .fade:
            sample.opacity *= (1.0 - smooth)
        case .slideUp:
            sample.opacity *= (1.0 - smooth)
            sample.offsetY += easeIn * 0.055
        case .slideDown:
            sample.opacity *= (1.0 - smooth)
            sample.offsetY -= easeIn * 0.055
        case .slideLeft:
            sample.opacity *= (1.0 - smooth)
            sample.offsetX -= easeIn * 0.065
        case .slideRight:
            sample.opacity *= (1.0 - smooth)
            sample.offsetX += easeIn * 0.065
        case .pop:
            sample.opacity *= (1.0 - smooth)
            sample.scale *= max(0.5, 1.0 - 0.35 * easeIn)
        case .blurReveal:
            sample.opacity *= (1.0 - smooth)
            sample.blurRadius += easeIn * 18.0
        case .typewriter:
            sample.visibleCharacterFraction = min(sample.visibleCharacterFraction, 1.0 - q)
        }
    }

    private static func smoothstep(_ t: Double) -> Double {
        let u = clamp(t, 0.0, 1.0)
        return u * u * (3.0 - 2.0 * u)
    }

    private static func easeOutCubic(_ t: Double) -> Double {
        let inv = 1.0 - clamp(t, 0.0, 1.0)
        return 1.0 - inv * inv * inv
    }

    private static func easeInCubic(_ t: Double) -> Double {
        let u = clamp(t, 0.0, 1.0)
        return u * u * u
    }

    private static func easeOutBack(_ t: Double) -> Double {
        let u = clamp(t, 0.0, 1.0) - 1.0
        let c1 = 1.70158
        let c3 = c1 + 1.0
        return 1.0 + c3 * u * u * u + c1 * u * u
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }
}

/// Deterministic Core Image backing renderer for `.pill`, `.lowerThirdBar`, and `.frosted` text containers.
public enum TextBackingRenderer {
    public static let defaultBackingColor = OverlayColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
    public static let defaultAccentColor = OverlayColor(red: 0.96, green: 0.62, blue: 0.16, alpha: 1.0)

    /// Renders a standalone premultiplied backing image (transparent outside the shape) for `.pill` or `.lowerThirdBar`.
    public static func renderSolidBacking(
        style: TextBackingStyle,
        textRect: CGRect,
        canvasExtent: CGRect,
        backingColor: OverlayColor = defaultBackingColor,
        backingOpacity: Double = 0.78,
        accentColor: OverlayColor = defaultAccentColor
    ) -> CIImage? {
        guard style == .pill || style == .lowerThirdBar,
              !textRect.isEmpty, !canvasExtent.isEmpty, !canvasExtent.isInfinite,
              let kernel = roundedBackingKernel else {
            return nil
        }

        let metrics = TextOverlayLayout.backingMetrics(for: style, textRect: textRect)
        let boxRect = metrics.rect
        let radius: CGFloat = style == .pill
            ? boxRect.height * 0.5
            : min(boxRect.height * 0.28, max(4.0, boxRect.height * 0.22))
        let alpha = min(1.0, max(0.0, backingOpacity.isFinite ? backingOpacity : 0.78))
            * min(1.0, max(0.0, backingColor.alpha.isFinite ? backingColor.alpha : 1.0))
        guard alpha > 1e-5 else { return nil }

        let stripeW: CGFloat = style == .lowerThirdBar ? metrics.stripeWidth : 0.0
        let renderBounds = boxRect.insetBy(dx: -4, dy: -4).integral
        let canvas = CIImage(color: .clear).cropped(to: renderBounds)
        return kernel.apply(
            extent: renderBounds,
            arguments: [
                canvas,
                CIVector(x: boxRect.midX, y: boxRect.midY, z: boxRect.width * 0.5, w: boxRect.height * 0.5),
                CIVector(x: radius, y: stripeW, z: boxRect.minX, w: 0),
                CIVector(x: backingColor.red, y: backingColor.green, z: backingColor.blue, w: alpha),
                CIVector(x: accentColor.red, y: accentColor.green, z: accentColor.blue, w: min(1.0, max(0.0, accentColor.alpha))),
            ]
        )?.cropped(to: renderBounds)
    }

    /// Renders a `.frosted` blurred-backdrop container cropped to a rounded rectangle and composites it over `background`.
    public static func compositeFrostedBacking(
        over background: CIImage,
        textRect: CGRect,
        canvasExtent: CGRect,
        backingColor: OverlayColor = defaultBackingColor,
        backingOpacity: Double = 0.78,
        layerOpacity: Double = 1.0
    ) -> CIImage {
        let clampedLayerOpacity = min(1.0, max(0.0, layerOpacity.isFinite ? layerOpacity : 1.0))
        guard clampedLayerOpacity > 1e-5,
              !textRect.isEmpty, !canvasExtent.isEmpty, !canvasExtent.isInfinite,
              let maskKernel = frostedCompositeKernel else {
            return background
        }

        let metrics = TextOverlayLayout.backingMetrics(for: .frosted, textRect: textRect)
        let boxRect = metrics.rect
        let radius = min(boxRect.height * 0.36, max(6.0, boxRect.height * 0.30))
        let shortEdge = max(1.0, min(canvasExtent.width, canvasExtent.height))
        let blurRadius = max(4.0, shortEdge * 0.018)

        let blurred = background.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
            .cropped(to: canvasExtent)

        let tintAlpha = min(1.0, max(0.0, backingOpacity.isFinite ? backingOpacity : 0.78)) * 0.55
        return maskKernel.apply(
            extent: canvasExtent,
            arguments: [
                background,
                blurred,
                CIVector(x: boxRect.midX, y: boxRect.midY, z: boxRect.width * 0.5, w: boxRect.height * 0.5),
                CIVector(x: radius, y: clampedLayerOpacity, z: tintAlpha, w: 0),
                CIVector(x: backingColor.red, y: backingColor.green, z: backingColor.blue, w: 1.0),
            ]
        )?.cropped(to: canvasExtent) ?? background
    }

    // MARK: - Cached Antialiased SDF Kernels

    private static let roundedBackingKernel = CIColorKernel(source: """
        kernel vec4 textRoundedBacking(
            __sample ignored,
            vec4 centreHalf,
            vec4 shapeParams,
            vec4 fillCol,
            vec4 accentCol
        ) {
            vec2 pos = destCoord();
            vec2 centre = centreHalf.xy;
            vec2 halfSize = max(centreHalf.zw, vec2(1.0));
            float radius = min(shapeParams.x, min(halfSize.x, halfSize.y));
            float stripeW = shapeParams.y;
            float leftEdge = shapeParams.z;

            vec2 q = abs(pos - centre) - (halfSize - vec2(radius));
            float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
            float coverage = clamp(0.5 - dist, 0.0, 1.0);
            if (coverage <= 0.0001) {
                return vec4(0.0);
            }

            vec3 rgb = fillCol.rgb;
            float a = fillCol.a;
            if (stripeW > 0.5) {
                float stripeMix = clamp((leftEdge + stripeW) - pos.x + 0.5, 0.0, 1.0);
                rgb = mix(rgb, accentCol.rgb, stripeMix);
                a = mix(a, max(a, accentCol.a), stripeMix);
            }
            return premultiply(vec4(rgb, a * coverage));
        }
        """)

    private static let frostedCompositeKernel = CIColorKernel(source: """
        kernel vec4 textFrostedBacking(
            __sample bg,
            __sample blurred,
            vec4 centreHalf,
            vec4 params,
            vec4 tintCol
        ) {
            vec2 pos = destCoord();
            vec2 centre = centreHalf.xy;
            vec2 halfSize = max(centreHalf.zw, vec2(1.0));
            float radius = min(params.x, min(halfSize.x, halfSize.y));
            float layerOpacity = params.y;
            float tintAlpha = params.z;

            vec2 q = abs(pos - centre) - (halfSize - vec2(radius));
            float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
            float coverage = clamp(0.5 - dist, 0.0, 1.0) * layerOpacity;
            if (coverage <= 0.0001) {
                return bg;
            }

            vec4 bgU = unpremultiply(bg);
            vec4 blU = unpremultiply(blurred);
            // Frosted glass tint + subtle 1px bright edge rim.
            float rim = clamp(1.0 - abs(dist + 0.75), 0.0, 1.0) * 0.16;
            vec3 glassRGB = mix(blU.rgb, tintCol.rgb, tintAlpha) + vec3(rim);
            vec3 outRGB = mix(bgU.rgb, clamp(glassRGB, 0.0, 1.0), coverage);
            return premultiply(vec4(outRGB, bgU.a));
        }
        """)
}
