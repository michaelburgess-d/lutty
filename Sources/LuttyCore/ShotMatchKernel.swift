import CoreImage
import Foundation
import simd

/// Uniforms and CPU reference mirror for the `StyleKernels.shotMatch` Core Image colour kernel.
enum ShotMatchKernel {
    struct ZoneUniforms: Sendable {
        let mkl: SIMD4<Float>
        let meanSrcAB: SIMD2<Float>
        let meanRefAB: SIMD2<Float>

        init(mklMatrix: [Double], meanSrcAB: [Double], meanRefAB: [Double]) {
            self.mkl = SIMD4(
                Float(mklMatrix[0]),
                Float(mklMatrix[1]),
                Float(mklMatrix[2]),
                Float(mklMatrix[3])
            )
            self.meanSrcAB = SIMD2(Float(meanSrcAB[0]), Float(meanSrcAB[1]))
            self.meanRefAB = SIMD2(Float(meanRefAB[0]), Float(meanRefAB[1]))
        }

        init(zone: ShotMatchSplitToneZones.Zone) {
            self.init(mklMatrix: zone.mklMatrix, meanSrcAB: zone.meanSrcAB, meanRefAB: zone.meanRefAB)
        }
    }

    struct Uniforms: Sendable {
        let evGain: Float
        let wbGains: SIMD3<Float>
        let strength: Float
        let toneStrength: Float
        let colorStrength: Float
        let contrastSlope: Float
        let curveY: [Float] // 7 values
        let curveM: [Float] // 7 PCHIP tangents
        let mkl: SIMD4<Float>
        let meanSrcAB: SIMD2<Float>
        let meanRefAB: SIMD2<Float>
        let shadows: ZoneUniforms
        let midtones: ZoneUniforms
        let highlights: ZoneUniforms
        let skinProtection: Float
        let sourceIsHDR: Bool

        init(layer: ShotMatchLayer, postSceneOnly: Bool = false, sourceIsHDR: Bool = false) {
            let params = layer.parameters
            let opts = layer.options
            let tone = Float(opts.toneStrength)
            let color = Float(opts.colorStrength)
            if postSceneOnly {
                self.evGain = 1
                self.wbGains = .one
            } else {
                self.evGain = Float(exp2(params.effectiveExposureEV * Double(tone)))
                let fullWB = params.effectiveWhiteBalanceGains
                self.wbGains = SIMD3(
                    pow(max(fullWB.x, 0.05), color),
                    pow(max(fullWB.y, 0.05), color),
                    pow(max(fullWB.z, 0.05), color)
                )
            }
            self.strength = Float(layer.renderStrength)
            self.toneStrength = tone
            self.colorStrength = color
            self.contrastSlope = Float(exp2(params.effectiveContrast * 0.85))
            let spline = ShotMatchPCHIP(
                x: ShotMatchParameters.toneCurveKnotPositions,
                y: params.toneCurveL,
                slopeRange: ShotMatchParameters.toneCurveSlopeRange
            )
            self.curveY = spline.y.map(Float.init)
            self.curveM = spline.tangents.map(Float.init)
            let globalZone = ZoneUniforms(
                mklMatrix: params.mklMatrix,
                meanSrcAB: params.meanSrcAB,
                meanRefAB: params.meanRefAB
            )
            self.mkl = globalZone.mkl
            self.meanSrcAB = globalZone.meanSrcAB
            self.meanRefAB = globalZone.meanRefAB
            if let zones = params.splitToneZones {
                self.shadows = ZoneUniforms(zone: zones.shadows)
                self.midtones = ZoneUniforms(zone: zones.midtones)
                self.highlights = ZoneUniforms(zone: zones.highlights)
            } else {
                self.shadows = globalZone
                self.midtones = globalZone
                self.highlights = globalZone
            }
            self.skinProtection = opts.skinAware ? Float(opts.skinProtection) : 0
            self.sourceIsHDR = sourceIsHDR
        }

        var arguments: [Any] {
            [
                CIVector(x: CGFloat(evGain), y: CGFloat(wbGains.x), z: CGFloat(wbGains.y), w: CGFloat(wbGains.z)),
                CIVector(x: CGFloat(strength), y: CGFloat(toneStrength), z: CGFloat(colorStrength), w: CGFloat(contrastSlope)),
                CIVector(x: CGFloat(curveY[0]), y: CGFloat(curveY[1]), z: CGFloat(curveY[2]), w: CGFloat(curveY[3])),
                CIVector(x: CGFloat(curveY[4]), y: CGFloat(curveY[5]), z: CGFloat(curveY[6]), w: CGFloat(skinProtection)),
                CIVector(x: CGFloat(curveM[0]), y: CGFloat(curveM[1]), z: CGFloat(curveM[2]), w: CGFloat(curveM[3])),
                CIVector(x: CGFloat(curveM[4]), y: CGFloat(curveM[5]), z: CGFloat(curveM[6]), w: 0),
                CIVector(x: CGFloat(shadows.mkl.x), y: CGFloat(shadows.mkl.y), z: CGFloat(shadows.mkl.z), w: CGFloat(shadows.mkl.w)),
                CIVector(x: CGFloat(shadows.meanSrcAB.x), y: CGFloat(shadows.meanSrcAB.y), z: CGFloat(shadows.meanRefAB.x), w: CGFloat(shadows.meanRefAB.y)),
                CIVector(x: CGFloat(midtones.mkl.x), y: CGFloat(midtones.mkl.y), z: CGFloat(midtones.mkl.z), w: CGFloat(midtones.mkl.w)),
                CIVector(x: CGFloat(midtones.meanSrcAB.x), y: CGFloat(midtones.meanSrcAB.y), z: CGFloat(midtones.meanRefAB.x), w: CGFloat(midtones.meanRefAB.y)),
                CIVector(x: CGFloat(highlights.mkl.x), y: CGFloat(highlights.mkl.y), z: CGFloat(highlights.mkl.z), w: CGFloat(highlights.mkl.w)),
                CIVector(x: CGFloat(highlights.meanSrcAB.x), y: CGFloat(highlights.meanSrcAB.y), z: CGFloat(highlights.meanRefAB.x), w: CGFloat(highlights.meanRefAB.y)),
                CIVector(
                    x: CGFloat(HDRToneMapping.knee),
                    y: CGFloat(HDRToneMapping.whiteT),
                    z: CGFloat(HDRToneMapping.displayGamma),
                    w: sourceIsHDR ? 1.0 : 0.0
                ),
            ]
        }
    }

    /// CIKL source fragment for `StyleKernels.shotMatch`, appended after `StyleKernels.rec709`.
    static let kernelSource = """
        float smSignedCubeRoot(float x) {
            if (abs(x) < 1e-12) { return 0.0; }
            return x > 0.0 ? pow(x, 1.0 / 3.0) : (0.0 - pow(0.0 - x, 1.0 / 3.0));
        }

        vec3 smLinearToOklab(vec3 rgb) {
            float l = smSignedCubeRoot(dot(rgb, vec3(0.4122214708, 0.5363325363, 0.0514459929)));
            float m = smSignedCubeRoot(dot(rgb, vec3(0.2119034982, 0.6806995451, 0.1073969566)));
            float s = smSignedCubeRoot(dot(rgb, vec3(0.0883024619, 0.2817188376, 0.6299787005)));
            return vec3(
                0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            );
        }

        vec3 smOklabToLinear(vec3 lab) {
            float l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
            float m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
            float s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
            float l = l_ * l_ * l_;
            float m = m_ * m_ * m_;
            float s = s_ * s_ * s_;
            return vec3(
                 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
            );
        }

        float smEvalToneCurve(float x, vec4 y03, vec4 y46, vec4 m03, vec4 m46) {
            if (x <= 0.0) { return y03.x + m03.x * x; }
            if (x >= 1.0) { return y46.z + m46.z * (x - 1.0); }
            float u = x * 6.0;
            float yA = y03.x;
            float yB = y03.y;
            float mA = m03.x;
            float mB = m03.y;
            float t = u;
            if (u < 1.0) {
                t = u; yA = y03.x; yB = y03.y; mA = m03.x; mB = m03.y;
            } else if (u < 2.0) {
                t = u - 1.0; yA = y03.y; yB = y03.z; mA = m03.y; mB = m03.z;
            } else if (u < 3.0) {
                t = u - 2.0; yA = y03.z; yB = y03.w; mA = m03.z; mB = m03.w;
            } else if (u < 4.0) {
                t = u - 3.0; yA = y03.w; yB = y46.x; mA = m03.w; mB = m46.x;
            } else if (u < 5.0) {
                t = u - 4.0; yA = y46.x; yB = y46.y; mA = m46.x; mB = m46.y;
            } else {
                t = u - 5.0; yA = y46.y; yB = y46.z; mA = m46.y; mB = m46.z;
            }
            float h = 1.0 / 6.0;
            float t2 = t * t;
            float t3 = t2 * t;
            return (2.0 * t3 - 3.0 * t2 + 1.0) * yA
                 + (t3 - 2.0 * t2 + t) * h * mA
                 + (3.0 * t2 - 2.0 * t3) * yB
                 + (t3 - t2) * h * mB;
        }

        float smPivotContrastL(float L, float slope) {
            if (L <= 0.0 || L >= 1.0) { return L; }
            if (L < 0.5) { return 0.5 * pow(L / 0.5, slope); }
            return 1.0 - 0.5 * pow((1.0 - L) / 0.5, slope);
        }

        float smSkinAffinity(vec3 lab) {
            float chroma = length(lab.yz);
            if (lab.x <= 0.08 || chroma <= 0.0005) { return 0.0; }
            float hue = atan(lab.z, lab.y) * 57.2957795;
            float hueWeight = smoothstep(18.0, 28.0, hue) * (1.0 - smoothstep(62.0, 74.0, hue));
            float relativeChroma = chroma / max(lab.x, 0.05);
            float chromaWeight = smoothstep(0.015, 0.040, relativeChroma) * (1.0 - smoothstep(0.125, 0.165, relativeChroma));
            float lightWeight = smoothstep(0.08, 0.18, lab.x) * (1.0 - smoothstep(0.82, 0.92, lab.x));
            return hueWeight * chromaWeight * lightWeight;
        }

        vec2 smGamutBisectStep(vec3 lab, float lowerBound, float upperBound, vec2 range) {
            float mid = 0.5 * (range.x + range.y);
            vec3 c = smOklabToLinear(vec3(lab.x, lab.y * mid, lab.z * mid));
            float lowC = min(c.r, min(c.g, c.b));
            float highC = max(c.r, max(c.g, c.b));
            return (lowC >= lowerBound && highC <= upperBound) ? vec2(mid, range.y) : vec2(range.x, mid);
        }

        vec3 smOklabToLinearGamutSafe(vec3 lab, float lowerBound, float upperBound) {
            vec3 rgb = smOklabToLinear(lab);
            float lowC = min(rgb.r, min(rgb.g, rgb.b));
            float highC = max(rgb.r, max(rgb.g, rgb.b));
            if (lowC >= lowerBound - 0.000001 && highC <= upperBound + 0.000001) {
                return clamp(rgb, vec3(lowerBound), vec3(upperBound));
            }
            if (lab.x <= 0.0 && lowerBound >= 0.0) { return vec3(0.0); }
            vec2 range = vec2(0.0, 1.0);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            range = smGamutBisectStep(lab, lowerBound, upperBound, range);
            vec3 clipped = smOklabToLinear(vec3(lab.x, lab.y * range.x, lab.z * range.x));
            return clamp(clipped, vec3(lowerBound), vec3(upperBound));
        }

        float smSafePow(float x, float g) {
            return x > 0.0 ? pow(x, g) : 0.0;
        }

        // hdrTone holds (knee, whiteT, displayGamma, sourceIsHDR).
        float smHDRFromSDR(float sdr, vec4 hdrTone) {
            if (sdr <= hdrTone.x) { return max(sdr, 0.0); }
            float s = min(1.0, (sdr - hdrTone.x) / (1.0 - hdrTone.x));
            float w2 = hdrTone.y * hdrTone.y;
            float oneMinusS = 1.0 - s;
            float t = (sqrt(oneMinusS * oneMinusS + 4.0 * s / w2) - oneMinusS) * w2 * 0.5;
            return hdrTone.x + (1.0 - hdrTone.x) * t;
        }

        float smHDRToSDR(float light, vec4 hdrTone) {
            if (light <= hdrTone.x) { return max(light, 0.0); }
            float t = (light - hdrTone.x) / (1.0 - hdrTone.x);
            float w2 = hdrTone.y * hdrTone.y;
            float s = min(1.0, t * (1.0 + t / w2) / (1.0 + t));
            return hdrTone.x + (1.0 - hdrTone.x) * s;
        }

        vec3 smDecodeHDR(vec3 working, vec4 hdrTone) {
            vec3 light = vec3(smSafePow(working.r, hdrTone.z),
                              smSafePow(working.g, hdrTone.z),
                              smSafePow(working.b, hdrTone.z));
            float peak = max(light.r, max(light.g, light.b));
            if (peak > hdrTone.x) {
                light *= smHDRFromSDR(min(peak, 1.0), hdrTone) / peak;
            }
            return light;
        }

        vec3 smEncodeHDR(vec3 light, vec4 hdrTone) {
            vec3 rgb = max(light, vec3(0.0));
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            if (peak > hdrTone.x) {
                rgb *= smHDRToSDR(peak, hdrTone) / peak;
            }
            float invGamma = 1.0 / hdrTone.z;
            return vec3(smSafePow(rgb.r, invGamma),
                        smSafePow(rgb.g, invGamma),
                        smSafePow(rgb.b, invGamma));
        }

        vec2 smApplyMKL(vec2 ab, vec4 mkl, vec4 means) {
            vec2 centered = ab - means.xy;
            return vec2(mkl.x * centered.x + mkl.y * centered.y,
                        mkl.z * centered.x + mkl.w * centered.y) + means.zw;
        }

        kernel vec4 luttyShotMatch(__sample pixel, vec4 evWb, vec4 strengths,
                                   vec4 curveY0, vec4 curveY1, vec4 curveM0, vec4 curveM1,
                                   vec4 mklS, vec4 meansS, vec4 mklM, vec4 meansM,
                                   vec4 mklH, vec4 meansH, vec4 hdrTone) {
            vec4 p = unpremultiply(pixel);
            bool isHDR = hdrTone.w > 0.5;
            vec3 lightOrig = isHDR ? smDecodeHDR(p.rgb, hdrTone) : linearRGB(p.rgb);
            vec3 labOrig = smLinearToOklab(lightOrig);

            vec3 lightEV = lightOrig * evWb.x;
            vec3 lightWB = lightEV * evWb.yzw;
            vec3 labWB = smLinearToOklab(lightWB);

            float Lcurved = smEvalToneCurve(labWB.x, curveY0, curveY1, curveM0, curveM1);
            float Lbase = mix(labOrig.x, labWB.x, smoothstep(0.0, 0.05, strengths.y));
            float Ltoned = mix(Lbase, Lcurved, strengths.y);
            if (abs(strengths.w - 1.0) > 0.0001) {
                Ltoned = mix(Ltoned, smPivotContrastL(Ltoned, strengths.w), strengths.y);
            }

            vec2 abSrc = labWB.yz;
            float wS = 1.0 - smoothstep(0.18, 0.45, Ltoned);
            float wH = smoothstep(0.55, 0.82, Ltoned);
            float wM = max(0.0, 1.0 - wS - wH);
            vec2 mapped = wS * smApplyMKL(abSrc, mklS, meansS)
                        + wM * smApplyMKL(abSrc, mklM, meansM)
                        + wH * smApplyMKL(abSrc, mklH, meansH);
            float shadowFade = smoothstep(0.0, 0.15, Ltoned);
            float highlightFade = 1.0 - smoothstep(0.85, 1.0, Ltoned);
            vec2 abColored = mix(abSrc, mapped, strengths.z * shadowFade * highlightFade);

            float skinProtection = curveY1.w;
            if (skinProtection > 0.0) {
                float wSkin = smSkinAffinity(labWB);
                float prot = skinProtection * wSkin;
                if (prot > 0.0001) {
                    vec2 anchorAB = labWB.yz;
                    float cAnchor = length(anchorAB);
                    float cAfter = length(abColored);
                    if (cAnchor > 0.005 && cAfter > 0.005) {
                        vec2 uAfter = abColored / cAfter;
                        vec2 uAnchor = anchorAB / cAnchor;
                        // Signed hue shift from post-WB anchor to post-MKL chroma, soft-limited by skin protection.
                        float crossZ = uAnchor.x * uAfter.y - uAnchor.y * uAfter.x;
                        float dotV = clamp(dot(uAnchor, uAfter), -1.0, 1.0);
                        float shiftAngle = atan(crossZ, dotV);
                        float keptAngle = shiftAngle * (1.0 - prot) / (1.0 + 10.0 * prot * abs(shiftAngle));
                        float rot = keptAngle - shiftAngle;
                        float ca = cos(rot);
                        float sa = sin(rot);
                        vec2 rotated = vec2(abColored.x * ca - abColored.y * sa,
                                            abColored.x * sa + abColored.y * ca);
                        float safeChroma = mix(cAfter, min(cAfter, cAnchor * 1.35), prot * 0.7);
                        abColored = rotated * (safeChroma / cAfter);
                    }
                }
            }

            vec3 labFinal = vec3(Ltoned, abColored.x, abColored.y);
            float lOut = mix(labOrig.x, labFinal.x, strengths.x);
            float maxL = max(1.0, max(labOrig.x, labFinal.x));
            if (labOrig.x >= 0.0) {
                lOut = clamp(lOut, 0.0, maxL);
            } else {
                lOut = min(lOut, maxL);
            }
            vec2 abOut = mix(labOrig.yz, labFinal.yz, strengths.x);
            if (strengths.x > 1.0) {
                if (dot(labOrig.yz, labFinal.yz) < 0.0) {
                    abOut = labFinal.yz;
                } else if (dot(abOut, labOrig.yz) < 0.0) {
                    float denom = dot(labOrig.yz, labOrig.yz - labFinal.yz);
                    float safeStrength = denom > 1e-8 ? clamp(dot(labOrig.yz, labOrig.yz) / denom, 1.0, strengths.x) : 1.0;
                    abOut = mix(labOrig.yz, labFinal.yz, safeStrength);
                }
            }
            vec3 labOut = vec3(lOut, abOut.x, abOut.y);

            float neutral = labOut.x * labOut.x * labOut.x;
            float origPeak = max(lightOrig.r, max(lightOrig.g, lightOrig.b));
            float evPeak = max(lightEV.r, max(lightEV.g, lightEV.b));
            float wbPeak = max(lightWB.r, max(lightWB.g, lightWB.b));
            float upperBound = max(1.0, max(neutral, max(origPeak, max(evPeak, wbPeak))));
            float origLow = min(lightOrig.r, min(lightOrig.g, lightOrig.b));
            float evLow = min(lightEV.r, min(lightEV.g, lightEV.b));
            float wbLow = min(lightWB.r, min(lightWB.g, lightWB.b));
            float lowerBound = min(0.0, min(origLow, min(evLow, wbLow)));
            vec3 rgbLin = smOklabToLinearGamutSafe(labOut, lowerBound, upperBound);
            vec3 encodedOut = isHDR ? smEncodeHDR(rgbLin, hdrTone) : displayRGB(rgbLin);
            return premultiply(vec4(encodedOut, p.a));
        }
        """

    /// Decodes a working Rec.709 HDR pixel into extended-linear Rec.709 light (1.0 = 203 cd/m² reference white,
    /// highlights restored up to `1000 / 203`), matching `HDRToneMapping.extendedLinear` and `smDecodeHDR`.
    static func decodeHDR(_ working: SIMD3<Float>) -> SIMD3<Float> {
        HDRToneMapping.extendedLinear(working: working, sourceIsHDR: true)
    }

    /// Re-encodes extended-linear Rec.709 light into working Rec.709 using the exact inverse of `decodeHDR`
    /// (`toSDR(peak) / peak` above `HDRToneMapping.knee` + `pow(max(c, 0), 1 / 2.4)`), matching `HDRKernels.input`.
    static func encodeHDR(_ light: SIMD3<Float>) -> SIMD3<Float> {
        var rgb = simd_max(light, .zero)
        let peak = rgb.max()
        if peak > HDRToneMapping.knee {
            rgb *= HDRToneMapping.toSDR(peak) / peak
        }
        let invGamma: Float = 1.0 / HDRToneMapping.displayGamma
        return SIMD3(
            rgb.x > 0 ? pow(rgb.x, invGamma) : 0,
            rgb.y > 0 ? pow(rgb.y, invGamma) : 0,
            rgb.z > 0 ? pow(rgb.z, invGamma) : 0
        )
    }

    /// Exact CPU reference mirror of `luttyShotMatch`, operating on one encoded Rec.709 pixel.
    static func applyCPU(
        _ encoded: SIMD3<Float>,
        layer: ShotMatchLayer,
        postSceneOnly: Bool = false,
        sourceIsHDR: Bool = false
    ) -> SIMD3<Float> {
        let active = postSceneOnly ? layer.hasPostSceneEffect : layer.isEffective
        guard active else { return encoded }
        let u = Uniforms(layer: layer, postSceneOnly: postSceneOnly, sourceIsHDR: sourceIsHDR)
        let lightOrig = sourceIsHDR ? decodeHDR(encoded) : ColourReference.linear(encoded)
        let labOrig = ShotMatchOklab.linearToOklab(lightOrig)

        let lightEV = lightOrig * u.evGain
        let lightWB = lightEV * u.wbGains
        let labWB = ShotMatchOklab.linearToOklab(lightWB)

        let lCurved = evalToneCurveCPU(labWB.x, y: u.curveY, m: u.curveM)
        let lBase = labOrig.x + (labWB.x - labOrig.x) * smoothstepCPU(0, 0.05, u.toneStrength)
        var lToned = lBase + (lCurved - lBase) * u.toneStrength
        if abs(u.contrastSlope - 1.0) > 0.0001 {
            let contrasted = pivotContrastLCPU(lToned, slope: u.contrastSlope)
            lToned = lToned + (contrasted - lToned) * u.toneStrength
        }

        let abSrc = SIMD2<Float>(labWB.y, labWB.z)
        let (wS, wM, wH) = ShotMatchSplitToneZones.zoneWeights(lightness: lToned)
        let mapped = applyMKLCPU(abSrc, zone: u.shadows) * wS
            + applyMKLCPU(abSrc, zone: u.midtones) * wM
            + applyMKLCPU(abSrc, zone: u.highlights) * wH
        let shadowFade = smoothstepCPU(0, 0.15, lToned)
        let highlightFade = 1.0 - smoothstepCPU(0.85, 1.0, lToned)
        var abColored = abSrc + (mapped - abSrc) * (u.colorStrength * shadowFade * highlightFade)

        if u.skinProtection > 0 {
            let wSkin = VisionSkinMasker.skinHuePrior(oklab: labWB)
            let prot = u.skinProtection * wSkin
            if prot > 0.0001 {
                let anchorAB = SIMD2<Float>(labWB.y, labWB.z)
                let cAnchor = hypot(anchorAB.x, anchorAB.y)
                let cAfter = hypot(abColored.x, abColored.y)
                if cAnchor > 0.005 && cAfter > 0.005 {
                    let uAfter = abColored / cAfter
                    let uAnchor = anchorAB / cAnchor
                    let crossZ = uAnchor.x * uAfter.y - uAnchor.y * uAfter.x
                    let dotV = min(1, max(-1, simd_dot(uAnchor, uAfter)))
                    let shiftAngle = atan2(crossZ, dotV)
                    let keptAngle = shiftAngle * (1.0 - prot) / (1.0 + 10.0 * prot * abs(shiftAngle))
                    let rot = keptAngle - shiftAngle
                    let ca = cos(rot)
                    let sa = sin(rot)
                    let rotated = SIMD2(abColored.x * ca - abColored.y * sa,
                                        abColored.x * sa + abColored.y * ca)
                    let safeChroma = cAfter + (min(cAfter, cAnchor * 1.35) - cAfter) * (prot * 0.7)
                    abColored = rotated * (safeChroma / cAfter)
                }
            }
        }

        let labFinal = SIMD3<Float>(lToned, abColored.x, abColored.y)
        var lOut = labOrig.x + (labFinal.x - labOrig.x) * u.strength
        let maxL = max(Float(1.0), max(labOrig.x, labFinal.x))
        if labOrig.x >= 0 {
            lOut = min(maxL, max(0, lOut))
        } else {
            lOut = min(maxL, lOut)
        }
        let abOrig = SIMD2<Float>(labOrig.y, labOrig.z)
        let abFin = SIMD2<Float>(labFinal.y, labFinal.z)
        var abOut = abOrig + (abFin - abOrig) * u.strength
        if u.strength > 1.0 {
            if simd_dot(abOrig, abFin) < 0 {
                abOut = abFin
            } else if simd_dot(abOut, abOrig) < 0 {
                let denom = simd_dot(abOrig, abOrig - abFin)
                let safeStrength = denom > 1e-8
                    ? min(u.strength, max(Float(1.0), simd_dot(abOrig, abOrig) / denom))
                    : Float(1.0)
                abOut = abOrig + (abFin - abOrig) * safeStrength
            }
        }
        let labOut = SIMD3<Float>(lOut, abOut.x, abOut.y)

        let neutral = labOut.x * labOut.x * labOut.x
        let upperBound = max(Float(1.0), max(neutral, max(lightOrig.max(), max(lightEV.max(), lightWB.max()))))
        let lowerBound = min(Float(0.0), min(lightOrig.min(), min(lightEV.min(), lightWB.min())))
        let rgbLin = oklabToLinearGamutSafeCPU(labOut, lowerBound: lowerBound, upperBound: upperBound)
        return sourceIsHDR ? encodeHDR(rgbLin) : ColourReference.display(rgbLin)
    }

    private static func applyMKLCPU(_ ab: SIMD2<Float>, zone: ZoneUniforms) -> SIMD2<Float> {
        let centered = ab - zone.meanSrcAB
        return SIMD2<Float>(
            zone.mkl.x * centered.x + zone.mkl.y * centered.y,
            zone.mkl.z * centered.x + zone.mkl.w * centered.y
        ) + zone.meanRefAB
    }

    private static func smoothstepCPU(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(Float(1), max(Float(0), (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    private static func evalToneCurveCPU(_ x: Float, y: [Float], m: [Float]) -> Float {
        if x <= 0 { return y[0] + m[0] * x }
        if x >= 1 { return y[6] + m[6] * (x - 1) }
        let u = x * 6
        let idx = min(5, max(0, Int(floor(u))))
        let t = u - Float(idx)
        let h: Float = 1.0 / 6.0
        let t2 = t * t
        let t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * y[idx]
            + (t3 - 2 * t2 + t) * h * m[idx]
            + (3 * t2 - 2 * t3) * y[idx + 1]
            + (t3 - t2) * h * m[idx + 1]
    }

    private static func pivotContrastLCPU(_ l: Float, slope: Float) -> Float {
        if l <= 0 || l >= 1 { return l }
        if l < 0.5 { return 0.5 * pow(l / 0.5, slope) }
        return 1 - 0.5 * pow((1 - l) / 0.5, slope)
    }

    private static func oklabToLinearGamutSafeCPU(_ lab: SIMD3<Float>, lowerBound: Float, upperBound: Float) -> SIMD3<Float> {
        let lowVec = SIMD3<Float>(repeating: lowerBound)
        let highVec = SIMD3<Float>(repeating: upperBound)
        let rgb = ShotMatchOklab.oklabToLinear(lab)
        if rgb.min() >= lowerBound - 1e-6 && rgb.max() <= upperBound + 1e-6 {
            return simd_clamp(rgb, lowVec, highVec)
        }
        if lab.x <= 0 && lowerBound >= 0 { return .zero }
        var lo: Float = 0
        var hi: Float = 1
        for _ in 0..<10 {
            let mid = 0.5 * (lo + hi)
            let c = ShotMatchOklab.oklabToLinear(SIMD3(lab.x, lab.y * mid, lab.z * mid))
            if c.min() >= lowerBound && c.max() <= upperBound {
                lo = mid
            } else {
                hi = mid
            }
        }
        let clipped = ShotMatchOklab.oklabToLinear(SIMD3(lab.x, lab.y * lo, lab.z * lo))
        return simd_clamp(clipped, lowVec, highVec)
    }
}

public extension GradeEngine {
    /// Applies an editable `ShotMatchLayer` in a single GPU pass.
    /// When `postSceneOnly` is true (used after `renderScene` on `rendersScene` inputs), EV and WB gains have already
    /// run in scene-referred light so only the Oklab tone curve, contrast, MKL chroma, and skin protection execute here.
    /// When `sourceIsHDR` is true (HLG/PQ video decoded through `HDRTransform.working`), working values are decoded
    /// into extended-linear Rec.709 light via `HDRToneMapping.extendedLinear` and re-encoded via its exact inverse.
    /// Returns `image` untouched when `layer` is nil, disabled, strength 0, or numerically identity.
    func applyShotMatch(
        _ image: CIImage,
        layer: ShotMatchLayer?,
        postSceneOnly: Bool = false,
        sourceIsHDR: Bool = false
    ) -> CIImage {
        guard let layer else { return image }
        let active = postSceneOnly ? layer.hasPostSceneEffect : layer.isEffective
        guard active else { return image }
        let uniforms = ShotMatchKernel.Uniforms(layer: layer, postSceneOnly: postSceneOnly, sourceIsHDR: sourceIsHDR)
        return StyleKernels.apply(StyleKernels.shotMatch, to: image, arguments: uniforms.arguments)
    }
}
