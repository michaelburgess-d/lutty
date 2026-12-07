import CoreGraphics
import CoreImage
import Foundation

/// Deterministic Core Image pixel renderer for creative `VideoFXSpan` effects.
/// All kernels operate in working linear/Rec.709 light and strictly crop their output to `canvasExtent`.
public enum VideoFXRenderer {
    public static func apply(
        spans: [VideoFXSpan],
        to image: CIImage,
        at time: Double,
        clipDuration: Double? = nil,
        canvasExtent: CGRect
    ) -> CIImage {
        guard !spans.isEmpty,
              time.isFinite,
              !canvasExtent.isEmpty, !canvasExtent.isInfinite,
              canvasExtent.width.isFinite, canvasExtent.height.isFinite else {
            return image
        }

        var result = image
        for span in spans where span.kind.hasPixelFX {
            let eff = span.effectiveIntensity(at: time, clipDuration: clipDuration)
            guard eff > 1e-6 else { continue }
            switch span.kind {
            case .cameraShake, .zoomPulse:
                break
            case .lightLeak:
                result = applyLightLeak(to: result, intensity: eff, rate: span.clampedRate, seed: span.seed, time: time, extent: canvasExtent)
            case .prismSplit:
                result = applyPrismSplit(to: result, intensity: eff, rate: span.clampedRate, seed: span.seed, time: time, extent: canvasExtent)
            case .blur:
                result = applyBlur(to: result, style: span.blurStyle, intensity: eff, rate: span.clampedRate, seed: span.seed, time: time, extent: canvasExtent)
            case .vhsRetro:
                result = applyVHSRetro(to: result, intensity: eff, rate: span.clampedRate, seed: span.seed, time: time, extent: canvasExtent)
            case .glitch:
                result = applyGlitch(to: result, intensity: eff, rate: span.clampedRate, seed: span.seed, time: time, extent: canvasExtent)
            case .glowPulse:
                result = applyGlowPulse(to: result, intensity: eff, rate: span.clampedRate, seed: span.seed, time: time, extent: canvasExtent)
            case .freezePop:
                let localT = max(0.0, time - (span.startTime ?? 0.0))
                result = applyFreezePop(to: result, intensity: eff, rate: span.clampedRate, localTime: localT, extent: canvasExtent)
            }
        }
        return result.cropped(to: canvasExtent)
    }

    // MARK: - Individual Pixel FX

    private static func applyLightLeak(
        to image: CIImage,
        intensity: Double,
        rate: Double,
        seed: UInt32,
        time: Double,
        extent: CGRect
    ) -> CIImage {
        guard let kernel = lightLeakKernel else { return image }
        let phase = VideoFXSpan.seedPhase(seed, salt: 0x243f_6a88)
        let t = time * rate
        return kernel.apply(
            extent: extent,
            arguments: [
                image,
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: intensity, y: t, z: phase, w: Double(seed % 997) / 997.0),
            ]
        )?.cropped(to: extent) ?? image
    }

    private static func applyPrismSplit(
        to image: CIImage,
        intensity: Double,
        rate: Double,
        seed: UInt32,
        time: Double,
        extent: CGRect
    ) -> CIImage {
        guard let kernel = prismSplitKernel else { return image }
        let shortEdge = max(1.0, Double(min(extent.width, extent.height)))
        let maxShift = max(1.0, intensity * shortEdge * 0.022)
        let angle = VideoFXSpan.seedPhase(seed, salt: 0x1319_8a2e) + time * rate * 0.45
        let dirX = cos(angle)
        let dirY = sin(angle)
        let pad = CGFloat(ceil(maxShift * 1.5) + 2.0)
        return kernel.apply(
            extent: extent,
            roiCallback: { _, rect in
                rect.insetBy(dx: -pad, dy: -pad).intersection(extent.insetBy(dx: -pad, dy: -pad))
            },
            arguments: [
                image.clampedToExtent(),
                CIVector(x: extent.midX, y: extent.midY, z: extent.width, w: extent.height),
                CIVector(x: maxShift, y: dirX, z: dirY, w: intensity),
            ]
        )?.cropped(to: extent) ?? image
    }

    private static func applyBlur(
        to image: CIImage,
        style: VideoBlurStyle,
        intensity: Double,
        rate: Double,
        seed: UInt32,
        time: Double,
        extent: CGRect
    ) -> CIImage {
        let shortEdge = max(1.0, Double(min(extent.width, extent.height)))
        let clamped = image.clampedToExtent()
        switch style {
        case .gaussian:
            let radius = max(0.5, intensity * shortEdge * 0.04)
            return clamped
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: extent)
        case .directional:
            let radius = max(1.0, intensity * shortEdge * 0.05)
            let angle = VideoFXSpan.seedPhase(seed, salt: 0x0370_7344) + 0.15 * sin(time * rate)
            return clamped
                .applyingFilter("CIMotionBlur", parameters: [
                    kCIInputRadiusKey: radius,
                    kCIInputAngleKey: angle,
                ])
                .cropped(to: extent)
        case .radial:
            let amount = max(1.0, intensity * shortEdge * 0.045)
            if let zoomFilter = CIFilter(name: "CIZoomBlur", parameters: [
                kCIInputImageKey: clamped,
                kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY),
                "inputAmount": amount,
            ]), let output = zoomFilter.outputImage {
                return output.cropped(to: extent)
            }
            let fallbackRadius = max(0.5, intensity * shortEdge * 0.03)
            return clamped
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: fallbackRadius])
                .cropped(to: extent)
        }
    }

    private static func applyVHSRetro(
        to image: CIImage,
        intensity: Double,
        rate: Double,
        seed: UInt32,
        time: Double,
        extent: CGRect
    ) -> CIImage {
        guard let kernel = vhsRetroKernel else { return image }
        let shortEdge = max(1.0, Double(min(extent.width, extent.height)))
        let chromaShift = max(1.0, intensity * shortEdge * 0.012)
        let jitterAmp = max(0.5, intensity * shortEdge * 0.014)
        let pad = CGFloat(ceil(chromaShift + jitterAmp) + 2.0)
        let tick = floor(time * rate * 24.0)
        let phase = VideoFXSpan.seedPhase(seed, salt: 0xa409_3822)
        return kernel.apply(
            extent: extent,
            roiCallback: { _, rect in
                rect.insetBy(dx: -pad, dy: -2).intersection(extent.insetBy(dx: -pad, dy: -2))
            },
            arguments: [
                image.clampedToExtent(),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: intensity, y: chromaShift, z: jitterAmp, w: tick + phase * 10.0),
            ]
        )?.cropped(to: extent) ?? image
    }

    private static func applyGlitch(
        to image: CIImage,
        intensity: Double,
        rate: Double,
        seed: UInt32,
        time: Double,
        extent: CGRect
    ) -> CIImage {
        guard let kernel = glitchKernel else { return image }
        let maxShift = max(1.5, intensity * Double(extent.width) * 0.06)
        let rgbSplit = max(1.0, intensity * Double(extent.width) * 0.025)
        let pad = CGFloat(ceil(maxShift + rgbSplit) + 2.0)
        let step = floor(time * rate * 8.0)
        let seedVal = Double(seed % 10_000) * 0.137 + 1.0
        return kernel.apply(
            extent: extent,
            roiCallback: { _, rect in
                rect.insetBy(dx: -pad, dy: -2).intersection(extent.insetBy(dx: -pad, dy: -2))
            },
            arguments: [
                image.clampedToExtent(),
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: intensity, y: maxShift, z: rgbSplit, w: step + seedVal),
            ]
        )?.cropped(to: extent) ?? image
    }

    private static func applyGlowPulse(
        to image: CIImage,
        intensity: Double,
        rate: Double,
        seed: UInt32,
        time: Double,
        extent: CGRect
    ) -> CIImage {
        let phase = VideoFXSpan.seedPhase(seed, salt: 0x299f_31d0)
        let pulse = 0.55 + 0.45 * sin(2.0 * .pi * time * rate + phase)
        let glowAmount = min(1.0, intensity * pulse)
        let halationAmount = min(1.0, intensity * pulse * 0.55)
        let texture = StyleTexture(glow: glowAmount, grain: 0, halation: halationAmount)
        return texture.applyBloom(to: image, strength: 1.0, referenceBounds: extent).cropped(to: extent)
    }

    private static func applyFreezePop(
        to image: CIImage,
        intensity: Double,
        rate: Double,
        localTime: Double,
        extent: CGRect
    ) -> CIImage {
        guard let kernel = freezePopKernel else { return image }
        let flash = exp(-localTime * 10.0 * rate) * intensity * 0.65
        return kernel.apply(
            extent: extent,
            arguments: [
                image,
                CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height),
                CIVector(x: intensity, y: flash, z: 0, w: 0),
            ]
        )?.cropped(to: extent) ?? image
    }

    // MARK: - Cached Linear-Light Core Image Kernels

    private static let lightLeakKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 videoFXLightLeak(__sample pixel, vec4 rect, vec4 params) {
            vec4 val = unpremultiply(pixel);
            vec2 uv = (destCoord() - rect.xy) / max(rect.zw, vec2(1.0));
            float intensity = params.x;
            float t = params.y;
            float phase = params.z;
            float warmCool = params.w;

            vec2 c1 = vec2(0.18 + 0.22 * sin(t * 0.7 + phase), 0.75 + 0.18 * cos(t * 0.53 + phase));
            vec2 c2 = vec2(0.84 + 0.16 * cos(t * 0.61 + phase * 1.4), 0.28 + 0.22 * sin(t * 0.47 + phase));
            vec2 c3 = vec2(0.50 + 0.30 * sin(t * 0.39 + phase * 2.1), 0.50 + 0.25 * cos(t * 0.43 + phase));

            float d1 = length((uv - c1) * vec2(0.85, 1.15));
            float d2 = length((uv - c2) * vec2(1.10, 0.85));
            float d3 = length((uv - c3) * vec2(0.95, 1.25));

            float g1 = exp(-d1 * d1 * 4.5);
            float g2 = exp(-d2 * d2 * 5.2);
            float g3 = exp(-d3 * d3 * 7.0) * 0.45;

            vec3 amber = vec3(1.15, 0.48, 0.10);
            vec3 magenta = vec3(0.95, 0.22, 0.48);
            vec3 cool = vec3(0.28, 0.52, 1.05);
            vec3 lobe2Col = mix(magenta, cool, warmCool * 0.65);

            vec3 leakLinear = (amber * g1 + lobe2Col * g2 + vec3(1.0, 0.72, 0.35) * g3) * (intensity * 0.85);
            vec3 lin = linearRGB(val.rgb);
            // Soft screen-like additive highlight blend in linear light.
            vec3 combined = lin + leakLinear * (vec3(1.0) - clamp(lin, 0.0, 0.85) * 0.35);
            return premultiply(vec4(displayRGB(max(vec3(0.0), combined)), val.a));
        }
        """)

    private static let prismSplitKernel = CIKernel(source: """
        kernel vec4 videoFXPrismSplit(sampler image, vec4 centreSize, vec4 params) {
            vec2 pos = destCoord();
            vec2 centre = centreSize.xy;
            vec2 halfSize = max(centreSize.zw * 0.5, vec2(1.0));
            vec2 rel = (pos - centre) / halfSize;
            float dist = length(rel);
            vec2 radial = dist > 0.0001 ? rel / dist : vec2(params.y, params.z);
            vec2 dir = normalize(mix(vec2(params.y, params.z), radial, 0.65));
            float shift = params.x * (0.35 + 0.65 * clamp(dist, 0.0, 1.4));
            vec2 offset = dir * shift;

            vec4 rSample = unpremultiply(sample(image, samplerTransform(image, pos + offset)));
            vec4 gSample = unpremultiply(sample(image, samplerTransform(image, pos)));
            vec4 bSample = unpremultiply(sample(image, samplerTransform(image, pos - offset)));

            vec3 splitRGB = vec3(rSample.r, gSample.g, bSample.b);
            vec3 outRGB = mix(gSample.rgb, splitRGB, clamp(params.w, 0.0, 1.0));
            return premultiply(vec4(outRGB, gSample.a));
        }
        """)

    private static let vhsRetroKernel = CIKernel(source: """
        float vhsHash(float x) {
            return fract(sin(x * 127.1 + 311.7) * 43758.5453);
        }
        float vhsHash2(vec2 p) {
            return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
        }
        kernel vec4 videoFXVHSRetro(sampler image, vec4 rect, vec4 params) {
            vec2 pos = destCoord();
            vec2 uv = (pos - rect.xy) / max(rect.zw, vec2(1.0));
            float intensity = params.x;
            float chromaShift = params.y;
            float jitterAmp = params.z;
            float frameSeed = params.w;

            float band = floor(uv.y * 28.0);
            float jitterNoise = vhsHash(band * 1.7 + frameSeed * 0.37) * 2.0 - 1.0;
            float trackingBand = smoothstep(0.82, 1.0, sin(uv.y * 14.0 + frameSeed * 0.21));
            float dx = (jitterNoise * 0.35 + trackingBand * jitterNoise * 0.9) * jitterAmp;

            vec2 lumaPos = pos + vec2(dx, 0.0);
            vec4 base = unpremultiply(sample(image, samplerTransform(image, lumaPos)));
            vec4 cLeft = unpremultiply(sample(image, samplerTransform(image, lumaPos + vec2(-chromaShift, 0.0))));
            vec4 cRight = unpremultiply(sample(image, samplerTransform(image, lumaPos + vec2(chromaShift, 0.0))));

            float y = dot(base.rgb, vec3(0.299, 0.587, 0.114));
            vec3 chromaAvg = (cLeft.rgb + cRight.rgb) * 0.5;
            float yChroma = dot(chromaAvg, vec3(0.299, 0.587, 0.114));
            vec3 vhsRGB = vec3(y) + (chromaAvg - vec3(yChroma)) * (1.0 + 0.15 * intensity);

            // Subtle scanlines + tape grain + slight black-level lift.
            float scanline = 1.0 - 0.10 * intensity * (0.5 + 0.5 * sin(pos.y * 3.14159265));
            float grain = (vhsHash2(floor(pos) + vec2(frameSeed * 3.1, frameSeed * 1.7)) - 0.5) * 0.08 * intensity;
            vec3 styled = vhsRGB * scanline + vec3(grain) + vec3(0.015 * intensity);
            vec3 finalRGB = mix(base.rgb, clamp(styled, 0.0, 1.0), intensity);
            return premultiply(vec4(finalRGB, base.a));
        }
        """)

    private static let glitchKernel = CIKernel(source: """
        float glitchHash(float n) {
            return fract(sin(n * 91.3458 + 47.123) * 47453.5453);
        }
        kernel vec4 videoFXGlitch(sampler image, vec4 rect, vec4 params) {
            vec2 pos = destCoord();
            vec2 uv = (pos - rect.xy) / max(rect.zw, vec2(1.0));
            float intensity = params.x;
            float maxShift = params.y;
            float rgbSplit = params.z;
            float stepSeed = params.w;

            float slice = floor(uv.y * 18.0);
            float r1 = glitchHash(slice * 3.17 + stepSeed * 1.93);
            float bandActive = step(1.0 - (0.30 + 0.45 * intensity), r1);
            float dir = glitchHash(slice * 7.13 + stepSeed * 2.41) * 2.0 - 1.0;
            float shiftX = bandActive * dir * maxShift;

            float splitDir = (glitchHash(slice * 5.29 + stepSeed) * 2.0 - 1.0) * rgbSplit * (0.4 + 0.6 * bandActive);

            vec4 rS = unpremultiply(sample(image, samplerTransform(image, pos + vec2(shiftX + splitDir, 0.0))));
            vec4 gS = unpremultiply(sample(image, samplerTransform(image, pos + vec2(shiftX, 0.0))));
            vec4 bS = unpremultiply(sample(image, samplerTransform(image, pos + vec2(shiftX - splitDir, 0.0))));

            vec3 glitched = vec3(rS.r, gS.g, bS.b);
            vec4 orig = unpremultiply(sample(image, samplerTransform(image, pos)));
            vec3 outRGB = mix(orig.rgb, glitched, intensity);
            return premultiply(vec4(outRGB, orig.a));
        }
        """)

    private static let freezePopKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 videoFXFreezePop(__sample pixel, vec4 rect, vec4 params) {
            vec4 val = unpremultiply(pixel);
            vec2 uv = (destCoord() - rect.xy) / max(rect.zw, vec2(1.0));
            float intensity = params.x;
            float flash = params.y;

            vec3 lin = linearRGB(val.rgb);
            float lum = luma(lin);
            // Punchy S-curve monochrome contrast in linear/display light.
            float dispLum = clamp(to709(max(0.0, lum)), 0.0, 1.0);
            float contrasted = clamp((dispLum - 0.5) * (1.0 + 0.55 * intensity) + 0.5, 0.0, 1.0);
            vec3 bwLin = linearRGB(vec3(contrasted));

            vec2 centered = (uv - vec2(0.5)) * 2.0;
            float r2 = dot(centered, centered);
            float vignette = 1.0 - clamp(r2 * 0.35 * intensity, 0.0, 0.72);

            vec3 styled = mix(lin, bwLin, intensity) * vignette + vec3(flash);
            return premultiply(vec4(displayRGB(max(vec3(0.0), styled)), val.a));
        }
        """)
}
