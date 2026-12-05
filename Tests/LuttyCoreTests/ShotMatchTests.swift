import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
import simd
@testable import LuttyCore

@Suite("Shot Match", .fastTest, .timeLimit(.minutes(2)))
struct ShotMatchTests {
    // MARK: - Pure Math: 2x2 MKL

    @Test func mklIdentityWhenCovariancesMatch() {
        let cov = ShotMatchMatrix2x2(symmetric: 0.0045, b: -0.0012, c: 0.0031)
        let t = ShotMatchMKL.solve(sourceCovariance: cov, referenceCovariance: cov)
        #expect(t.frobeniusNormFromIdentity < 1e-12)
        #expect(abs(t.m01 - t.m10) < 1e-12)
    }

    @Test func mklMapsCovarianceWithinUnclampedRange() {
        let eps = 0.002
        let src = ShotMatchMatrix2x2(symmetric: 0.0030, b: 0.0008, c: 0.0020)
        let ref = ShotMatchMatrix2x2(symmetric: 0.0065, b: -0.0015, c: 0.0052)
        let t = ShotMatchMKL.solve(
            sourceCovariance: src,
            referenceCovariance: ref,
            regularization: eps,
            eigenvalueRange: 0.45...2.2
        )
        let a = ShotMatchMatrix2x2(symmetric: src.m00 + eps, b: src.m01, c: src.m11 + eps)
        let b = ShotMatchMatrix2x2(symmetric: ref.m00 + eps, b: ref.m01, c: ref.m11 + eps)
        let mapped = t * a * t
        #expect(abs(mapped.m00 - b.m00) < 1e-9)
        #expect(abs(mapped.m01 - b.m01) < 1e-9)
        #expect(abs(mapped.m10 - b.m10) < 1e-9)
        #expect(abs(mapped.m11 - b.m11) < 1e-9)
    }

    @Test func mklClampsExtremeEigenvalues() {
        let tinySrc = ShotMatchMatrix2x2(symmetric: 0.00001, b: 0, c: 0.00001)
        let hugeRef = ShotMatchMatrix2x2(symmetric: 0.15, b: 0.04, c: 0.12)
        let boosted = ShotMatchMKL.solve(
            sourceCovariance: tinySrc,
            referenceCovariance: hugeRef,
            regularization: 0.002,
            eigenvalueRange: 0.45...2.2
        )
        let (hi1, hi2, _, _) = boosted.symmetricEigen()
        #expect(hi1 <= 2.2 + 1e-9)
        #expect(hi2 >= 0.45 - 1e-9)
        #expect(hi1 >= 2.19)

        let shrunk = ShotMatchMKL.solve(
            sourceCovariance: hugeRef,
            referenceCovariance: tinySrc,
            regularization: 0.002,
            eigenvalueRange: 0.45...2.2
        )
        let (lo1, lo2, _, _) = shrunk.symmetricEigen()
        #expect(lo1 <= 2.2 + 1e-9)
        #expect(lo2 >= 0.45 - 1e-9)
        #expect(lo2 <= 0.46)
    }

    // MARK: - Pure Math: PCHIP Monotonicity & HDR Extrapolation

    @Test func pchipMonotonicityAndSlopeBounds() {
        // Extreme target vs reference quantiles (dark shot matched to bright high-contrast reference).
        let targetQ = [0.05, 0.08, 0.12, 0.22, 0.35, 0.48, 0.55]
        let refQ = [0.02, 0.18, 0.42, 0.68, 0.84, 0.94, 0.98]
        let curve = ShotMatchPCHIP.fitUniformToneCurve(
            targetQuantiles: targetQ,
            referenceQuantiles: refQ,
            slopeRange: ShotMatchParameters.toneCurveSlopeRange
        )
        #expect(curve.count == 7)

        let spline = ShotMatchPCHIP(
            x: ShotMatchParameters.toneCurveKnotPositions,
            y: curve,
            slopeRange: ShotMatchParameters.toneCurveSlopeRange
        )
        var prev = spline.evaluate(0.0)
        #expect(prev >= 0 && prev <= 1)
        for step in 1...200 {
            let x = Double(step) / 200.0
            let y = spline.evaluate(x)
            #expect(y > prev, "Expected strict monotonicity at x=\(x): \(y) <= \(prev)")
            let slope = (y - prev) / (1.0 / 200.0)
            #expect(slope >= 0.20, "Slope collapsed at x=\(x): \(slope)")
            #expect(slope <= 3.5, "Slope overshot at x=\(x): \(slope)")
            prev = y
        }

        // Extended HDR extrapolation (L > 1.0) remains strictly increasing and unclamped.
        let at1 = spline.evaluate(1.0)
        let at15 = spline.evaluate(1.5)
        let at20 = spline.evaluate(2.0)
        #expect(at15 > at1)
        #expect(at20 > at15)
        #expect(abs((at20 - at15) - (at15 - at1)) < 1e-9)

        // Identity quantiles produce exact identity curve.
        let id = ShotMatchPCHIP.fitUniformToneCurve(targetQuantiles: refQ, referenceQuantiles: refQ)
        for i in 0..<7 {
            #expect(abs(id[i] - ShotMatchParameters.identityToneCurveL[i]) < 1e-9)
        }
    }

    // MARK: - Self-Match Identity

    @Test func selfMatchProducesIdentityAndPreservesPixels() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)
        let image = makeRichColorImage(width: 96, height: 64)

        let layer = try await matcher.match(
            targetImage: image,
            referenceImage: image,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )

        #expect(abs(layer.parameters.exposureEV) < 0.02)
        #expect(abs(layer.parameters.warmth) < 0.5)
        #expect(abs(layer.parameters.warmth) < 0.02)
        #expect(abs(layer.parameters.tint) < 0.5)
        #expect(abs(layer.parameters.tint) < 0.02)
        let m = ShotMatchMatrix2x2(
            m00: layer.parameters.mklMatrix[0],
            m01: layer.parameters.mklMatrix[1],
            m10: layer.parameters.mklMatrix[2],
            m11: layer.parameters.mklMatrix[3]
        )
        #expect(m.frobeniusNormFromIdentity < 0.02)

        var grade = Grade()
        grade.autoMode = .off
        grade.shotMatch = layer
        let originalPixels = renderRec709Pixels(image, engine: engine)
        let matchedPixels = renderRec709Pixels(engine.render(image, with: grade), engine: engine)
        let meanDelta = meanChannelError(originalPixels, matchedPixels)
        #expect(meanDelta < 0.5 / 255.0)
    }

    // MARK: - Known Perturbation Recovery & Monotone Strength

    @Test func knownPerturbationRecoveryAndMonotoneStrength() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)
        let reference = makeRichColorImage(width: 96, height: 64)

        // Synthesize shifted target: -1.2 EV, warmth shift (+0.45), 0.7x saturation.
        var perturb = PictureAdjustments()
        perturb.exposure = -1.2
        perturb.warmth = 0.45
        perturb.saturation = -0.30
        let shiftedTarget = engine.adjustPicture(reference, with: perturb, includeVignette: false)

        let layer = try await matcher.match(
            targetImage: shiftedTarget,
            referenceImage: reference,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )

        #expect(abs(layer.parameters.exposureEV - 1.2) <= 0.12,
                "Expected EV within ±0.12 of +1.2, got \(layer.parameters.exposureEV)")
        #expect(layer.parameters.warmth < -0.15,
                "Expected negative warmth correction for warm-shifted target, got \(layer.parameters.warmth)")

        let refPixels = renderRec709Pixels(reference, engine: engine)
        var previousDeltaE = Double.infinity
        let strengths = [0.0, 0.25, 0.50, 0.75, 1.0]
        var deltaEs: [Double] = []
        for s in strengths {
            var g = Grade()
            g.autoMode = .off
            var adjustedLayer = layer
            adjustedLayer.options.strength = s
            g.shotMatch = adjustedLayer
            let outPixels = renderRec709Pixels(engine.render(shiftedTarget, with: g), engine: engine)
            let de = meanOklabDeltaE(outPixels, refPixels)
            deltaEs.append(de)
            #expect(de <= previousDeltaE + 1e-4,
                    "Expected ΔE to decrease monotonically at strength \(s): \(de) > \(previousDeltaE)")
            previousDeltaE = de
        }

        let beforeDeltaE = deltaEs.first!
        let afterDeltaE = deltaEs.last!
        #expect(beforeDeltaE > 0.12)
        #expect(afterDeltaE < 0.035, "Expected strong ΔE recovery, got \(afterDeltaE) (before \(beforeDeltaE))")
        #expect(afterDeltaE < beforeDeltaE * 0.25)
    }

    // MARK: - Strength 0 & Disabled Bit-Identity

    @Test func strengthZeroAndDisabledAreBitIdenticalToNil() {
        let engine = GradeEngine()
        let image = makeRichColorImage(width: 64, height: 36)

        var baseGrade = Grade()
        baseGrade.autoMode = .off
        let baselineBytes = renderRGBA8Bytes(engine.render(image, with: baseGrade), engine: engine)

        let strongParams = ShotMatchParameters(
            exposureEV: 1.5,
            warmth: -0.6,
            tint: 0.4,
            contrast: 0.3,
            mklMatrix: [1.3, 0.1, 0.1, 0.8],
            meanSrcAB: [0.02, -0.01],
            meanRefAB: [-0.02, 0.03]
        )

        var zeroStrengthGrade = baseGrade
        zeroStrengthGrade.shotMatch = ShotMatchLayer(
            parameters: strongParams,
            options: ShotMatchOptions(strength: 0, enabled: true)
        )
        #expect(zeroStrengthGrade.shotMatch?.isIdentity == true)
        let zeroBytes = renderRGBA8Bytes(engine.render(image, with: zeroStrengthGrade), engine: engine)
        #expect(zeroBytes == baselineBytes)

        var disabledGrade = baseGrade
        disabledGrade.shotMatch = ShotMatchLayer(
            parameters: strongParams,
            options: ShotMatchOptions(strength: 1.0, enabled: false)
        )
        #expect(disabledGrade.shotMatch?.isIdentity == true)
        let disabledBytes = renderRGBA8Bytes(engine.render(image, with: disabledGrade), engine: engine)
        #expect(disabledBytes == baselineBytes)
    }

    // MARK: - HDR / Extended-Range Preservation & CPU/GPU Parity

    @Test func extendedRangeHDRPreservedWithoutClamping() {
        let engine = GradeEngine()
        // Build a 16x16 half-float extended-linear HDR image with linear RGB = (2.5, 2.0, 1.5).
        let hdrLinear = SIMD3<Float>(2.5, 2.0, 1.5)
        let hdrEncoded = ColourReference.display(hdrLinear)
        let hdrImage = makeSolidRec709Image(encoded: hdrEncoded, width: 16, height: 16)

        let layer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.5, warmth: 0.1),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        let out = engine.applyShotMatch(hdrImage, layer: layer)
        let pixels = renderRec709Pixels(out, engine: engine)
        let centerLinear = ColourReference.linear(pixels[pixels.count / 2])

        // Must stay well above 1.0 linear (unclamped HDR headroom).
        #expect(centerLinear.x > 2.5, "Expected extended HDR red > 2.5, got \(centerLinear.x)")
        #expect(centerLinear.y > 2.0, "Expected extended HDR green > 2.0, got \(centerLinear.y)")
        #expect(centerLinear.z > 1.4, "Expected extended HDR blue > 1.4, got \(centerLinear.z)")

        // Verify CPU/GPU parity on the HDR pixel as well.
        let cpuEncoded = ShotMatchKernel.applyCPU(hdrEncoded, layer: layer)
        let gpuEncoded = pixels[pixels.count / 2]
        #expect(abs(cpuEncoded.x - gpuEncoded.x) < 0.01)
        #expect(abs(cpuEncoded.y - gpuEncoded.y) < 0.01)
        #expect(abs(cpuEncoded.z - gpuEncoded.z) < 0.01)
    }

    // MARK: - Codable Round-Trip & Backward Compatibility

    @Test func codableRoundTripClampingAndBackwardCompatibility() throws {
        let original = ShotMatchLayer(
            reference: ShotMatchReference(
                path: "/tmp/hero.arw",
                frameTime: 3.14,
                referenceMode: .graded,
                sourceSummary: "hero.arw",
                facesDetected: 2,
                referenceGradeHash: "abc123"
            ),
            parameters: ShotMatchParameters(
                exposureEV: 0.75,
                warmth: -0.22,
                tint: 0.14,
                contrast: 0.1,
                toneCurveL: [0.0, 0.15, 0.34, 0.53, 0.70, 0.86, 1.0],
                mklMatrix: [1.12, -0.04, -0.04, 0.91],
                meanSrcAB: [0.01, -0.02],
                meanRefAB: [-0.01, 0.03],
                skinCenterLab: [0.64, 0.07, 0.06],
                skinWeight: 0.8,
                exposureEVDelta: -0.15,
                warmthDelta: 0.05
            ),
            options: ShotMatchOptions(
                strength: 0.85,
                toneStrength: 0.9,
                colorStrength: 0.75,
                skinAware: true,
                skinProtection: 0.7,
                enabled: true
            )
        )

        let encoded = try JSONEncoder().encode(original)
        #expect(encoded.count < 700, "Expected compact JSON < 700 bytes, got \(encoded.count)")
        let decoded = try JSONDecoder().decode(ShotMatchLayer.self, from: encoded)
        #expect(decoded == original)

        // Decode legacy/partial JSON with missing optional fields and out-of-range values -> clamps cleanly.
        let partialJSON = Data("""
        {
          "parameters": { "exposureEV": 9.5, "warmth": -5.0 },
          "options": { "strength": 3.0, "skinProtection": -2.0 }
        }
        """.utf8)
        let clamped = try JSONDecoder().decode(ShotMatchLayer.self, from: partialJSON)
        #expect(clamped.parameters.exposureEV == 3.5)
        #expect(clamped.parameters.warmth == -1.0)
        #expect(clamped.options.strength == 1.5)
        #expect(clamped.options.skinProtection == 0.0)
        #expect(clamped.options.enabled == true)
        #expect(clamped.reference.referenceMode == .graded)

        // Old ShotGradeOverride JSON without `shotMatch` still decodes cleanly.
        let legacyOverrideJSON = Data("""
        { "pictureDelta": { "exposure": 0.5 } }
        """.utf8)
        let legacyOverride = try JSONDecoder().decode(ShotGradeOverride.self, from: legacyOverrideJSON)
        #expect(legacyOverride.pictureDelta?[.exposure] == 0.5)
        #expect(legacyOverride.shotMatch == nil)

        // ShotGradeOverride with `shotMatch` round-trips cleanly.
        let overrideWithMatch = ShotGradeOverride(pictureDelta: legacyOverride.pictureDelta, shotMatch: original)
        let overrideData = try JSONEncoder().encode(overrideWithMatch)
        let overrideDecoded = try JSONDecoder().decode(ShotGradeOverride.self, from: overrideData)
        #expect(overrideDecoded == overrideWithMatch)
    }

    // MARK: - Per-Shot Override Precedence

    @Test func perShotOverrideTakesPrecedenceOverClipMatch() {
        let engine = GradeEngine()
        let image = makeRichColorImage(width: 64, height: 36)
        let shotA = UUID()
        let shotB = UUID()
        let shotC = UUID()

        let clipMatch = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 1.0),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        let shotBMatch = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: -1.0),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        let shotCDisabled = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 1.0),
            options: ShotMatchOptions(strength: 1.0, enabled: false)
        )

        var grade = Grade()
        grade.autoMode = .off
        grade.shotMatch = clipMatch
        grade.shotGrades.setShotMatch(shotBMatch, for: shotB)
        grade.shotGrades.setShotMatch(shotCDisabled, for: shotC)

        #expect(grade.effectiveShotMatch(for: nil) == clipMatch)
        #expect(grade.effectiveShotMatch(for: shotA) == clipMatch)
        #expect(grade.effectiveShotMatch(for: shotB) == shotBMatch)
        #expect(grade.effectiveShotMatch(for: shotC) == shotCDisabled)

        let baseLuma = meanLinearLuma(renderRec709Pixels(engine.render(image, with: {
            var g = Grade(); g.autoMode = .off; return g
        }()), engine: engine))
        let lumaA = meanLinearLuma(renderRec709Pixels(engine.render(image, with: grade, pictureOwner: shotA), engine: engine))
        let lumaB = meanLinearLuma(renderRec709Pixels(engine.render(image, with: grade, pictureOwner: shotB), engine: engine))
        let lumaC = meanLinearLuma(renderRec709Pixels(engine.render(image, with: grade, pictureOwner: shotC), engine: engine))

        #expect(lumaA > baseLuma * 1.4)
        #expect(lumaB < baseLuma * 0.7)
        #expect(abs(lumaC - baseLuma) < 1e-4)

        // resolvingShotPicture also bakes in the per-shot ShotMatch override.
        let resolvedB = grade.resolvingShotPicture(for: shotB)
        #expect(resolvedB.shotMatch == shotBMatch)
        #expect(resolvedB.shotGrades.isEmpty)
    }

    // MARK: - Skin Protection Effect

    @Test func skinProtectionPreservesSkinHueAgainstShiftedBackground() async throws {
        let engine = GradeEngine()

        // Synthetic portrait: skin-hue central patch + strongly shifted cyan (target) vs magenta (reference) background.
        let skinLinear = SIMD3<Float>(0.48, 0.25, 0.16)
        let cyanLinear = SIMD3<Float>(0.06, 0.50, 0.58)
        let magentaLinear = SIMD3<Float>(0.58, 0.10, 0.46)

        let target = makePortraitPatchImage(width: 96, height: 64, skin: skinLinear, background: cyanLinear)
        let reference = makePortraitPatchImage(width: 96, height: 64, skin: skinLinear, background: magentaLinear)
        let refSkinHue = oklabHueDegrees(skinLinear)

        // Build proxy samples with simulated Vision face mask weights (facesDetected = 1 in both frames).
        let tgtLinear = renderRec709Pixels(target, engine: engine).map { ColourReference.linear($0) }
        let refLinear = renderRec709Pixels(reference, engine: engine).map { ColourReference.linear($0) }
        let tgtMask = VisionSkinMasker.oklabSkinPriorMask(linearPixels: tgtLinear)
        let refMask = VisionSkinMasker.oklabSkinPriorMask(linearPixels: refLinear)
        let tgtSamples = zip(tgtLinear, tgtMask).map { ShotMatchSample(rgb: $0, skinWeight: $1) }
        let refSamples = zip(refLinear, refMask).map { ShotMatchSample(rgb: $0, skinWeight: $1) }

        let unprotectedParams = ShotMatcher.solve(
            targetSamples: tgtSamples,
            referenceSamples: refSamples,
            targetFacesDetected: 1,
            referenceFacesDetected: 1,
            options: ShotMatchOptions(strength: 1.0, skinAware: false, skinProtection: 0.0)
        )
        let protectedParams = ShotMatcher.solve(
            targetSamples: tgtSamples,
            referenceSamples: refSamples,
            targetFacesDetected: 1,
            referenceFacesDetected: 1,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.85)
        )

        let unprotectedLayer = ShotMatchLayer(
            parameters: unprotectedParams,
            options: ShotMatchOptions(strength: 1.0, skinAware: false, skinProtection: 0.0)
        )
        let protectedLayer = ShotMatchLayer(
            parameters: protectedParams,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.85)
        )

        var gUnprot = Grade(); gUnprot.autoMode = .off; gUnprot.shotMatch = unprotectedLayer
        var gProt = Grade(); gProt.autoMode = .off; gProt.shotMatch = protectedLayer

        let unprotCenter = centerPatchMeanLinear(engine.render(target, with: gUnprot), width: 96, height: 64, engine: engine)
        let protCenter = centerPatchMeanLinear(engine.render(target, with: gProt), width: 96, height: 64, engine: engine)

        let driftUnprotected = angularDifferenceDegrees(oklabHueDegrees(unprotCenter), refSkinHue)
        let driftProtected = angularDifferenceDegrees(oklabHueDegrees(protCenter), refSkinHue)

        #expect(driftProtected < 4.0, "Expected skin-aware hue drift < 4°, got \(driftProtected)°")
        #expect(driftUnprotected > 12.0, "Expected unprotected hue drift > 12°, got \(driftUnprotected)°")

        // Render-time hue-prior protection (even with skinWeight == 0, i.e. user explicitly enables Skin-Aware
        // with no faces) suppresses MKL hue drift monotonically while remaining anchored to post-WB Lab so
        // Warmth/Tint fine-tuning still affects skin.
        let mklShiftParams = ShotMatchParameters(
            exposureEV: 0,
            warmth: 0,
            tint: 0,
            mklMatrix: [1.0, 0.35, -0.35, 1.0],
            meanSrcAB: [0, 0],
            meanRefAB: [-0.04, 0.03],
            skinWeight: 0
        )
        var layerNoProt = ShotMatchLayer(parameters: mklShiftParams,
                                         options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.0))
        var layerFullProt = ShotMatchLayer(parameters: mklShiftParams,
                                           options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 1.0))

        var g0 = Grade(); g0.autoMode = .off; g0.shotMatch = layerNoProt
        var g1 = Grade(); g1.autoMode = .off; g1.shotMatch = layerFullProt
        let drift0 = angularDifferenceDegrees(
            oklabHueDegrees(centerPatchMeanLinear(engine.render(target, with: g0), width: 96, height: 64, engine: engine)),
            refSkinHue
        )
        let drift1 = angularDifferenceDegrees(
            oklabHueDegrees(centerPatchMeanLinear(engine.render(target, with: g1), width: 96, height: 64, engine: engine)),
            refSkinHue
        )
        #expect(drift0 > 10.0)
        #expect(drift1 < drift0 * 0.25, "Expected skinProtection=1 to suppress drift: \(drift1)° vs \(drift0)°")

        // Post-WB anchor check: Warmth fine-tune moves skin chroma even with skinProtection = 1.0 and skinWeight = 0.
        layerNoProt.parameters.warmth = 0
        layerFullProt.parameters = ShotMatchParameters(warmth: 0.6, skinWeight: 0)
        layerFullProt.options = ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 1.0)
        let skinEncoded = ColourReference.display(skinLinear)
        let skinAfterWarmProt = ColourReference.linear(ShotMatchKernel.applyCPU(skinEncoded, layer: layerFullProt))
        var layerWarmUnprot = layerFullProt
        layerWarmUnprot.options.skinAware = false
        let skinAfterWarmUnprot = ColourReference.linear(ShotMatchKernel.applyCPU(skinEncoded, layer: layerWarmUnprot))
        #expect(simd_distance(skinAfterWarmProt, skinAfterWarmUnprot) < 1e-4,
                "Post-WB skin protection must not fight WB/Warmth fine-tune on skin.")
    }

    @Test func defaultOptionsOnFaceFreeWarmImageDoNotAnchorWBOrFreezeOrange() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // Face-free warm/orange wood-like scene with neutral grey border patches:
        // Target has neutral grey + cool-shifted orange; reference has neutral grey + warm orange.
        // Without Vision faces, default ShotMatchOptions() must leave skinAware=false, anchor WB on
        // the neutral greys (not 70% on orange), and must not freeze orange hues in the kernel.
        let width = 64
        let height = 36
        func makeWarmWoodScene(wood: SIMD3<Float>, neutral: SIMD3<Float>) -> CIImage {
            var floats = [Float](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let isNeutral = x < 16
                    let lin = isNeutral ? neutral : wood
                    let enc = ColourReference.display(simd_clamp(lin, .zero, .one))
                    let idx = (y * width + x) * 4
                    floats[idx] = enc.x
                    floats[idx + 1] = enc.y
                    floats[idx + 2] = enc.z
                    floats[idx + 3] = 1.0
                }
            }
            return makeCIImageFromRec709Floats(floats, width: width, height: height)
        }

        // Identical neutral grey (0.35), distinct saturated warm wood/orange hues (inside skin hue prior [18°, 74°],
        // with chroma > 0.08 so they do not contaminate the neutral chroma bucket).
        let target = makeWarmWoodScene(wood: SIMD3(0.46, 0.26, 0.08), neutral: SIMD3(0.35, 0.35, 0.35))
        let reference = makeWarmWoodScene(wood: SIMD3(0.56, 0.18, 0.08), neutral: SIMD3(0.35, 0.35, 0.35))

        let layer = try await matcher.match(
            targetImage: target,
            referenceImage: reference,
            options: ShotMatchOptions(),
            allowVision: true
        )
        #expect(layer.options.skinAware == false, "Face-free default match must turn Skin-Aware off automatically.")
        #expect(abs(layer.parameters.warmth) < 0.08, "WB must anchor on neutrals, not orange wood: warmth=\(layer.parameters.warmth)")
        #expect(abs(layer.parameters.tint) < 0.08, "WB must anchor on neutrals, not orange wood: tint=\(layer.parameters.tint)")

        // Rendered orange patch moves cleanly toward the reference orange hue (not frozen by skin protection).
        var g = Grade(); g.autoMode = .off; g.shotMatch = layer
        let beforeDe = meanOklabDeltaE(renderRec709Pixels(target, engine: engine), renderRec709Pixels(reference, engine: engine))
        let afterDe = meanOklabDeltaE(renderRec709Pixels(engine.render(target, with: g), engine: engine),
                                      renderRec709Pixels(reference, engine: engine))
        #expect(afterDe < beforeDe * 0.4, "Expected orange wood colour to match cleanly without being frozen: \(afterDe) vs \(beforeDe)")
    }

    // MARK: - AnalysisCache Wiring (`shots.match-stats`)

    @Test func analysisCacheReusesStatsAndInvalidatesOnGradeChange() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = GradeEngine()
        let refURL = tempDir.appending(path: "ref.png")
        let tgtURL = tempDir.appending(path: "tgt.png")

        let refImage = makeRichColorImage(width: 64, height: 36)
        var shift = PictureAdjustments(); shift.exposure = -0.8; shift.warmth = 0.3
        let tgtImage = engine.adjustPicture(refImage, with: shift, includeVignette: false)
        try engine.context.writePNGRepresentation(of: refImage, to: refURL, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        try engine.context.writePNGRepresentation(of: tgtImage, to: tgtURL, format: .RGBA8, colorSpace: GradeEngine.sRGB)

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache", directoryHint: .isDirectory))
        let matcher = ShotMatcher(engine: engine, cache: cache)

        var refGrade = Grade(); refGrade.autoMode = .off
        var tgtGrade = Grade(); tgtGrade.autoMode = .off

        let first = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: tgtGrade),
            reference: ShotMatchInput(url: refURL, grade: refGrade),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        #expect(first.referenceCacheHit == false)
        #expect(first.targetCacheHit == false)

        let second = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: tgtGrade),
            reference: ShotMatchInput(url: refURL, grade: refGrade),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        #expect(second.referenceCacheHit == true)
        #expect(second.targetCacheHit == true)
        #expect(second.layer.parameters == first.layer.parameters)

        // Changing reference grade in `.graded` mode invalidates the reference cache entry (target stays cached).
        var editedRefGrade = refGrade
        editedRefGrade.picture.exposure = 0.6
        let third = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: tgtGrade),
            reference: ShotMatchInput(url: refURL, grade: editedRefGrade),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        #expect(third.referenceCacheHit == false)
        #expect(third.targetCacheHit == true)
        #expect(third.layer.parameters.exposureEV > first.layer.parameters.exposureEV + 0.3)

        let stats = try cache.stats(feature: ShotMatcher.cacheFeatureID)
        #expect(stats.entries == 3)
    }

    // MARK: - VisionSkinMasker Fallback & rendersScene Integration

    @Test func visionSkinMaskerFallsBackToHuePriorWithoutFaces() {
        let engine = GradeEngine()
        let width = 64
        let height = 36
        let skin = SIMD3<Float>(0.48, 0.25, 0.16)
        let cyan = SIMD3<Float>(0.06, 0.50, 0.58)
        let image = makePortraitPatchImage(width: width, height: height, skin: skin, background: cyan)
        let encoded = renderRec709Pixels(image, engine: engine)
        let linear = encoded.map { ColourReference.linear($0) }
        let cgImage = engine.context.createCGImage(
            image,
            from: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )

        let mask = VisionSkinMasker.buildMask(
            cgImage: cgImage,
            linearPixels: linear,
            width: width,
            height: height,
            allowVision: true
        )
        #expect(mask.facesDetected == 0)
        #expect(mask.usedVisionFaces == false)
        #expect(mask.weights.count == width * height)
        let centerWeight = mask.weights[(height / 2) * width + (width / 2)]
        let cornerWeight = mask.weights[0]
        #expect(centerWeight > 0.7, "Expected high skin prior at center patch, got \(centerWeight)")
        #expect(cornerWeight < 0.05, "Expected near-zero skin prior on cyan corner, got \(cornerWeight)")
    }

    @Test func rendersScenePathAppliesShotMatchConsistentlyWithSampling() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)
        let reference = makeRichColorImage(width: 64, height: 36)
        // Use a synthetic S-Log3-encoded dark frame on the `rendersScene` path and match it to a Rec.709 display reference.
        let slogTarget = makeSolidRec709Image(encoded: SIMD3(0.38, 0.41, 0.44), width: 64, height: 36)

        var targetGrade = Grade()
        targetGrade.input = .slog3Cine
        targetGrade.autoMode = .off
        #expect(targetGrade.rendersScene == true)

        var refGrade = Grade()
        refGrade.input = .display
        refGrade.autoMode = .off

        let layer = try await matcher.match(
            targetImage: slogTarget,
            targetGrade: targetGrade,
            referenceImage: reference,
            referenceGrade: refGrade,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(layer.isEffective)

        let before = renderRec709Pixels(engine.render(slogTarget, with: targetGrade), engine: engine)
        var matchedGrade = targetGrade
        matchedGrade.shotMatch = layer
        let after = renderRec709Pixels(engine.render(slogTarget, with: matchedGrade), engine: engine)
        let refPixels = renderRec709Pixels(engine.render(reference, with: refGrade), engine: engine)

        // Matching moves the S-Log3 rendered target noticeably closer in mean lightness to the reference.
        let beforeL = meanLinearLuma(before)
        let afterL = meanLinearLuma(after)
        let refL = meanLinearLuma(refPixels)
        #expect(abs(afterL - refL) < abs(beforeL - refL))
    }

    // MARK: - Canonical Grade Hash, Duplicate Style Keys, Stale Detection & Cache Invalidation

    @Test func canonicalGradeHashHandlesDuplicateKeysRelaunchAndInvalidation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-hash-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = GradeEngine()
        let refURL = tempDir.appending(path: "ref.png")
        let tgtURL = tempDir.appending(path: "tgt.png")
        let lutURL = tempDir.appending(path: "custom.cube")

        let cubeV1 = """
        TITLE "Custom V1"
        LUT_1D_SIZE 2
        0.0 0.0 0.0
        1.0 0.9 0.8
        """
        let cubeV2 = """
        TITLE "Custom V2"
        LUT_1D_SIZE 2
        0.0 0.0 0.0
        0.8 0.95 1.0
        """
        try Data(cubeV1.utf8).write(to: lutURL)

        let refImage = makeRichColorImage(width: 64, height: 36)
        try engine.context.writePNGRepresentation(of: refImage, to: refURL, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        try engine.context.writePNGRepresentation(of: refImage, to: tgtURL, format: .RGBA8, colorSpace: GradeEngine.sRGB)

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache", directoryHint: .isDirectory))
        let matcher = ShotMatcher(engine: engine, cache: cache)

        let look1 = try Cube(file: lutURL)
        var refGrade = Grade()
        refGrade.autoMode = .folderDefault
        refGrade.look = Cube(stock: .warm)
        refGrade.strength = 0.7
        refGrade.layerStyles[lutURL.path] = look1
        // Duplicate styleKey layers must not trap.
        refGrade.styleLayers = [
            StyleLayerDecision(name: "Layer A", styleKey: lutURL.path, strength: 0.4),
            StyleLayerDecision(name: "Layer B", styleKey: lutURL.path, strength: 0.6),
        ]

        // (a) Reference is NOT stale immediately after matching (raw `.folderDefault` + nil autoAdjustment vs preparedGrade).
        let matched = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: Grade()),
            reference: ShotMatchInput(url: refURL, grade: refGrade),
            referenceMode: .graded
        )
        let recordedHash = try #require(matched.layer.reference.referenceGradeHash)
        let immediateCheckHash = GradeEngine.shotMatchGradeHash(
            for: refGrade,
            sourceURL: refURL,
            role: .reference,
            referenceMode: .graded,
            pictureOwner: matched.layer.reference.shotSectionID
        )
        #expect(immediateCheckHash == recordedHash, "Reference must not be stale immediately after matching.")

        // Also matches an explicitly prepared grade (resolved autoMode + attached autoAdjustment).
        let preparedRef = try await engine.preparedGrade(for: refURL, with: refGrade)
        let preparedHash = GradeEngine.shotMatchGradeHash(
            for: preparedRef,
            sourceURL: refURL,
            role: .reference,
            referenceMode: .graded,
            pictureOwner: nil
        )
        #expect(preparedHash == recordedHash)

        // (b) Not stale after simulated relaunch (fresh Cube instances for the same stock look and .cube file).
        var relaunchedRefGrade = refGrade
        relaunchedRefGrade.look = Cube(stock: .warm)
        let freshLook = try Cube(file: lutURL)
        #expect(freshLook.id != look1.id)
        relaunchedRefGrade.layerStyles[lutURL.path] = freshLook
        let relaunchHash = GradeEngine.shotMatchGradeHash(
            for: relaunchedRefGrade,
            sourceURL: refURL,
            role: .reference,
            referenceMode: .graded,
            pictureOwner: nil
        )
        #expect(relaunchHash == recordedHash, "Fresh Cube instances for the same stock/file must hash identically.")

        // Repeat match with fresh Cube instances hits AnalysisCache.
        let relaunchMatch = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: Grade()),
            reference: ShotMatchInput(url: refURL, grade: relaunchedRefGrade),
            referenceMode: .graded
        )
        #expect(relaunchMatch.referenceCacheHit == true)

        // In-place reload of an edited .cube file keeps Cube.id but MUST change the canonical hash and miss the cache.
        try Data(cubeV2.utf8).write(to: lutURL)
        let reloadedLook = try await look1.reloaded(from: lutURL)
        #expect(reloadedLook.id == look1.id)
        var editedLUTGrade = refGrade
        editedLUTGrade.layerStyles[lutURL.path] = reloadedLook
        let editedLUTHash = GradeEngine.shotMatchGradeHash(
            for: editedLUTGrade,
            sourceURL: refURL,
            role: .reference,
            referenceMode: .graded,
            pictureOwner: nil
        )
        #expect(editedLUTHash != recordedHash, "Editing a .cube file on disk must invalidate the canonical hash.")
        let afterLUTEdit = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: Grade()),
            reference: ShotMatchInput(url: refURL, grade: editedLUTGrade),
            referenceMode: .graded
        )
        #expect(afterLUTEdit.referenceCacheHit == false)

        // (c) Editing the reference's grade, its shot grade, or its timeline makes it stale and misses the cache.
        var editedPicture = refGrade
        editedPicture.picture.warmth = 0.25
        #expect(GradeEngine.shotMatchGradeHash(for: editedPicture, sourceURL: refURL, role: .reference,
                                               referenceMode: .graded, pictureOwner: nil) != recordedHash)

        let videoURL = tempDir.appending(path: "clip.mov")
        var videoGrade = Grade()
        videoGrade.autoMode = .off
        let baseVideoHash = GradeEngine.shotMatchGradeHash(for: videoGrade, sourceURL: videoURL, role: .reference,
                                                           referenceMode: .graded, pictureOwner: nil)
        // Editing timeline (split + trim) changes hash.
        let rawShot2ID = videoGrade.splitTimeline(at: 0.5, sourceDuration: 1.0)
        let shot2ID = try #require(rawShot2ID)
        let afterSplitHash = GradeEngine.shotMatchGradeHash(for: videoGrade, sourceURL: videoURL, role: .reference,
                                                            referenceMode: .graded, pictureOwner: nil)
        #expect(afterSplitHash != baseVideoHash)

        // Editing a shot's grade changes the clip-level reference hash.
        var editedShotGrade = videoGrade
        try editedShotGrade.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.exposure: 0.4]), for: shot2ID)
        let afterShotEditHash = GradeEngine.shotMatchGradeHash(for: editedShotGrade, sourceURL: videoURL, role: .reference,
                                                               referenceMode: .graded, pictureOwner: nil)
        #expect(afterShotEditHash != afterSplitHash)

        // Same-clip shot reference (shotSectionID = shot1ID): adding a match to shot2ID does NOT invalidate shot1ID!
        let shot1ID = try #require(videoGrade.timeline.keptSectionIDs.first { $0 != shot2ID })
        let shot1RefHash = GradeEngine.shotMatchGradeHash(for: videoGrade, sourceURL: videoURL, role: .reference,
                                                          referenceMode: .graded, pictureOwner: shot1ID)
        var withShot2Match = videoGrade
        withShot2Match.shotGrades.setShotMatch(ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 0.3)), for: shot2ID)
        #expect(GradeEngine.shotMatchGradeHash(for: withShot2Match, sourceURL: videoURL, role: .reference,
                                               referenceMode: .graded, pictureOwner: shot1ID) == shot1RefHash)
        var withShot1Edit = withShot2Match
        try withShot1Edit.shotGrades.setPictureDelta(try ShotPictureDelta(offsets: [.warmth: 0.3]), for: shot1ID)
        #expect(GradeEngine.shotMatchGradeHash(for: withShot1Edit, sourceURL: videoURL, role: .reference,
                                               referenceMode: .graded, pictureOwner: shot1ID) != shot1RefHash)
    }

    // MARK: - Scene-Referred Split (Highlight Recovery, Roll-off & Target Look/Bloom Parity)

    @Test func sceneReferredSplitRecoversAndRollsHighlights() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // Build an S-Log3 image with two distinct bright highlight bands above display white (~1.5 and ~3.5 scene linear).
        func encodeSLog3(_ linear: Float) -> Float {
            if linear >= 0.01125 {
                return Float((420.0 + log10((Double(linear) + 0.01) / 0.19) * 261.5) / 1023.0)
            }
            return Float((Double(linear) * (171.2102946929 - 95.0) / 0.01125 + 95.0) / 1023.0)
        }

        let width = 64
        let height = 36
        var floats = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                // Left half: midtones (0.72, overexposed +2 EV); top-right: 2.5 linear; bottom-right: 6.0 linear.
                let sceneVal: Float = if x < width / 2 {
                    0.72
                } else if y < height / 2 {
                    2.5
                } else {
                    6.0
                }
                let code = encodeSLog3(sceneVal)
                let idx = (y * width + x) * 4
                floats[idx] = code
                floats[idx + 1] = code
                floats[idx + 2] = code
                floats[idx + 3] = 1.0
            }
        }
        let slogOverexposed = makeCIImageFromRec709Floats(floats, width: width, height: height)

        var targetGrade = Grade()
        targetGrade.input = .slog3Cine
        targetGrade.autoMode = .off
        #expect(targetGrade.rendersScene)

        // 1. Self-match on rendersScene produces near-identity parameters.
        let selfLayer = try await matcher.match(
            targetImage: slogOverexposed,
            targetGrade: targetGrade,
            referenceImage: slogOverexposed,
            referenceGrade: targetGrade,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(abs(selfLayer.parameters.exposureEV) < 0.25)
        #expect(abs(selfLayer.parameters.warmth) < 0.05)
        #expect(abs(selfLayer.parameters.tint) < 0.05)

        // 2. Match overexposed S-Log3 (+2 EV) to a middle-gray (0.18) reference -> negative EV runs in scene light
        //    so the two bright highlight bands (2.5 vs 6.0) stay clearly separated (not crushed to the same flat level).
        let midGrayRef = makeSolidRec709Image(encoded: ColourReference.display(SIMD3(0.18, 0.18, 0.18)),
                                              width: width, height: height)
        var refGrade = Grade()
        refGrade.input = .display
        refGrade.autoMode = .off
        let recoveredLayer = try await matcher.match(
            targetImage: slogOverexposed,
            targetGrade: targetGrade,
            referenceImage: midGrayRef,
            referenceGrade: refGrade,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(recoveredLayer.parameters.exposureEV < -1.0,
                "Expected strong negative scene EV, got \(recoveredLayer.parameters.exposureEV)")
        var matchedGrade = targetGrade
        matchedGrade.shotMatch = recoveredLayer
        let outPixels = renderRec709Pixels(engine.render(slogOverexposed, with: matchedGrade), engine: engine)
        let band1 = outPixels[(height / 4) * width + (width * 3 / 4)].x
        let band2 = outPixels[(height * 3 / 4) * width + (width * 3 / 4)].x
        #expect(band2 > band1 + 0.03,
                "Scene-referred negative EV must preserve highlight separation (band1=\(band1), band2=\(band2)).")

        // 3. Positive EV (+2 EV) on an S-Log3 image rolls smoothly through SceneRendering (stays <= 1.0, monotonic)
        //    instead of hard-clipping bright bands to identical 1.0.
        let positiveLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 2.0),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        var boostedGrade = targetGrade
        boostedGrade.shotMatch = positiveLayer
        let boostedPixels = renderRec709Pixels(engine.render(slogOverexposed, with: boostedGrade), engine: engine)
        let midBoosted = boostedPixels[(height / 2) * width + (width / 4)].x
        let hiBoosted = boostedPixels[(height * 3 / 4) * width + (width * 3 / 4)].x
        #expect(midBoosted < 0.99 && hiBoosted <= 1.001 && hiBoosted > midBoosted)

        // 4. Target hash on rendersScene invalidates when sceneLookGain or blooming style layers change.
        let baseTargetHash = GradeEngine.shotMatchGradeHash(for: targetGrade, role: .target, referenceMode: nil)
        var bloomGrade = targetGrade
        var bloomLayer = StyleLayerDecision(name: "Glow", styleKey: StockLook.warm.rawValue, strength: 0.6)
        bloomLayer.texture = StyleTexture(glow: 0.5)
        bloomGrade.styleLayers = [bloomLayer]
        let bloomTargetHash = GradeEngine.shotMatchGradeHash(for: bloomGrade, role: .target, referenceMode: nil)
        #expect(bloomTargetHash != baseTargetHash)
    }

    // MARK: - Kernel HDR Continuity, Wide-Gamut P3, Shadow Safety & Full CPU/GPU Parity

    @Test func kernelHDRWideGamutShadowsAndFullCPUGPUParity() {
        let engine = GradeEngine()

        // 1. HDR evGain < 1 at low strength (0.01) must stay continuous with strength 0 (no sudden clamp to ~2.0).
        let hdrLinear = SIMD3<Float>(4.0, 3.2, 2.4)
        let hdrEncoded = ColourReference.display(hdrLinear)
        let lowStrengthLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: -1.0, warmth: 0.4),
            options: ShotMatchOptions(strength: 0.01, skinAware: false)
        )
        let lowCPU = ColourReference.linear(ShotMatchKernel.applyCPU(hdrEncoded, layer: lowStrengthLayer))
        #expect(lowCPU.x > 3.85, "Strength 0.01 must stay close to 4.0 HDR peak without clamping, got \(lowCPU.x)")

        // Warm WB on HDR red must not clip HDR red below its post-WB peak.
        let warmHDRLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.0, warmth: 0.8),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        let warmHDRCPU = ColourReference.linear(ShotMatchKernel.applyCPU(hdrEncoded, layer: warmHDRLayer))
        #expect(warmHDRCPU.x > 4.4, "Warm WB on HDR red must preserve WB peak > 4.4, got \(warmHDRCPU.x)")

        // 2. Wide-gamut P3 input with negative linear Rec.709 channel must not be crushed to >= 0.
        let p3GreenLinear = SIMD3<Float>(-0.12, 0.55, 0.08)
        let p3GreenEncoded = ColourReference.display(p3GreenLinear)
        let gentleLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.1),
            options: ShotMatchOptions(strength: 0.05, skinAware: false)
        )
        let p3Out = ColourReference.linear(ShotMatchKernel.applyCPU(p3GreenEncoded, layer: gentleLayer))
        #expect(p3Out.x < -0.08, "Negative wide-gamut channel must not be crushed to 0, got \(p3Out.x)")

        // 3. Near-black neutral with large MKL chroma offset stays neutral black (no neon shadows).
        let blackEncoded = SIMD3<Float>(0, 0, 0)
        let offsetLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(
                mklMatrix: [1.3, 0.2, 0.2, 1.2],
                meanSrcAB: [0.0, 0.0],
                meanRefAB: [0.18, -0.15]
            ),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        let blackOut = ColourReference.linear(ShotMatchKernel.applyCPU(blackEncoded, layer: offsetLayer))
        #expect(blackOut.max() < 1e-4 && abs(blackOut.x - blackOut.y) < 1e-4 && abs(blackOut.y - blackOut.z) < 1e-4,
                "Pure black must stay neutral black even with large MKL offset: \(blackOut)")

        // 4. Full CPU vs GPU parity with non-identity toneCurveL, contrast, MKL matrix + offset, AND skinProtection.
        let complexLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(
                exposureEV: 0.35,
                warmth: -0.25,
                tint: 0.18,
                contrast: 0.28,
                toneCurveL: [0.02, 0.14, 0.32, 0.54, 0.74, 0.89, 0.99],
                mklMatrix: [1.18, -0.12, -0.12, 0.86],
                meanSrcAB: [0.02, -0.01],
                meanRefAB: [-0.03, 0.04]
            ),
            options: ShotMatchOptions(strength: 0.85, toneStrength: 0.9, colorStrength: 0.8,
                                      skinAware: true, skinProtection: 0.75)
        )
        let testColors: [SIMD3<Float>] = [
            SIMD3(0.0, 0.0, 0.0),
            SIMD3(0.04, 0.04, 0.05),
            SIMD3(0.48, 0.25, 0.16), // skin hue
            SIMD3(0.18, 0.45, 0.62), // cool blue
            SIMD3(0.75, 0.65, 0.20), // warm yellow
            SIMD3(-0.10, 0.50, 0.06), // wide-gamut P3 negative red
            SIMD3(2.8, 2.1, 1.4),    // HDR extended range
        ]
        var floats = [Float](repeating: 0, count: testColors.count * 4)
        for (i, lin) in testColors.enumerated() {
            let enc = ColourReference.display(lin)
            floats[i * 4] = enc.x
            floats[i * 4 + 1] = enc.y
            floats[i * 4 + 2] = enc.z
            floats[i * 4 + 3] = 1.0
        }
        let strip = makeCIImageFromRec709Floats(floats, width: testColors.count, height: 1)

        for postSceneOnly in [false, true] {
            let gpuPixels = renderRec709Pixels(
                engine.applyShotMatch(strip, layer: complexLayer, postSceneOnly: postSceneOnly),
                engine: engine
            )
            for (i, lin) in testColors.enumerated() {
                let cpu = ShotMatchKernel.applyCPU(ColourReference.display(lin), layer: complexLayer,
                                                   postSceneOnly: postSceneOnly)
                let gpu = gpuPixels[i]
                #expect(abs(cpu.x - gpu.x) < 0.01, "CPU/GPU R mismatch at \(i) (postScene=\(postSceneOnly)): \(cpu) vs \(gpu)")
                #expect(abs(cpu.y - gpu.y) < 0.01, "CPU/GPU G mismatch at \(i) (postScene=\(postSceneOnly)): \(cpu) vs \(gpu)")
                #expect(abs(cpu.z - gpu.z) < 0.01, "CPU/GPU B mismatch at \(i) (postScene=\(postSceneOnly)): \(cpu) vs \(gpu)")
            }
        }
    }

    // MARK: - Fine-Tune Setters, WB Decoupling & Active-Component Identity

    @Test func fineTuneSettersWBDecouplingAndLayerIdentity() {
        // Fine-tune setters reach the full effective range without mid-range delta clamping.
        var params = ShotMatchParameters(exposureEV: -3.5, warmth: -0.8, tint: 0.9, contrast: -0.8)
        params.effectiveWarmth = 0.5
        #expect(abs(params.effectiveWarmth - 0.5) < 1e-9)
        #expect(abs(params.warmthDelta - 1.3) < 1e-9)

        params.effectiveTint = -1.2
        #expect(abs(params.effectiveTint - (-1.2)) < 1e-9)
        #expect(abs(params.tintDelta - (-2.1)) < 1e-9)

        params.effectiveExposureEV = 4.0
        #expect(abs(params.effectiveExposureEV - 4.0) < 1e-9)
        #expect(abs(params.exposureEVDelta - 7.5) < 1e-9)

        params.effectiveContrast = 0.5
        #expect(abs(params.effectiveContrast - 0.5) < 1e-9)
        #expect(abs(params.contrastDelta - 1.3) < 1e-9)

        // Warmth solve does not cross-couple into tint.
        let pureWarmGains = ShotMatchParameters.whiteBalanceGains(warmth: 0.8, tint: 0.0)
        let neutral = SIMD3<Double>(0.4, 0.4, 0.4)
        let warmed = SIMD3<Double>(0.4 * Double(pureWarmGains.x), 0.4 * Double(pureWarmGains.y), 0.4 * Double(pureWarmGains.z))
        let solved = ShotMatchOklab.solveWhiteBalance(sourceRGB: neutral, referenceRGB: warmed)
        #expect(abs(solved.warmth - 0.8) < 0.02, "Expected warmth ~0.8, got \(solved.warmth)")
        #expect(abs(solved.tint) < 0.005, "Warmth must not cross-couple into tint, got \(solved.tint)")

        // ShotMatchLayer.isIdentity skips kernel when only the zero-strength component is non-identity.
        let toneOnlyLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 1.2, contrast: 0.3),
            options: ShotMatchOptions(strength: 1.0, toneStrength: 0.0, colorStrength: 1.0)
        )
        #expect(toneOnlyLayer.isIdentity == true)

        let colorOnlyLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(warmth: 0.5, tint: -0.3, mklMatrix: [1.2, 0, 0, 0.8]),
            options: ShotMatchOptions(strength: 1.0, toneStrength: 1.0, colorStrength: 0.0)
        )
        #expect(colorOnlyLayer.isIdentity == true)
    }

    // MARK: - Preview vs Export Parity (Clip & Per-Shot, Including Prototype Preset)

    @Test func previewVsExportParityForClipAndPerShotShotMatch() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = GradeEngine()

        // 1. Still preview vs ProductionExport parity.
        let stillSrc = dir.appending(path: "still.png")
        let stillOut = dir.appending(path: "still-export.tiff")
        let rich = makeRichColorImage(width: 64, height: 36)
        try engine.context.writePNGRepresentation(of: rich, to: stillSrc, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        var stillGrade = Grade()
        stillGrade.autoMode = .off
        stillGrade.shotMatch = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.45, warmth: -0.3, tint: 0.12),
            options: ShotMatchOptions(strength: 0.9, skinAware: false)
        )
        _ = try await ProductionExport.runVerified(
            source: stillSrc,
            grade: stillGrade,
            destination: stillOut,
            preset: "high-def-image",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )
        let openedStill = try engine.openStill(stillSrc, preview: false, lensCorrection: true, input: .display)
        let previewStillPixels = renderRec709Pixels(engine.render(openedStill, with: stillGrade), engine: engine)
        let exportedStill = try engine.openStill(stillOut, preview: false, lensCorrection: true, input: .display)
        let exportedStillPixels = renderRec709Pixels(exportedStill, engine: engine)
        let stillDiff = meanChannelError(previewStillPixels, exportedStillPixels)
        #expect(stillDiff <= 1.0 / 255.0 + 1e-3, "Still preview vs export mismatch: \(stillDiff)")

        // 2. Split-only video clip with per-shot Shot Match exported via `prototype` preset through ProductionExport.
        let videoSrc = dir.appending(path: "two-shot.mov")
        let videoOut = dir.appending(path: "two-shot-proto.mp4")
        try await writeTestVideo(
            to: videoSrc,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 12,
            colorForPixel: { _, _, _ in (128, 128, 128) }
        )
        let frames = try await VideoFrameTimeline.load(from: videoSrc)
        var videoGrade = Grade()
        videoGrade.autoMode = .off
        let rawSplit = try await videoGrade.splitTimeline(at: 6.0 / 30.0, using: frames)
        let split = try #require(rawSplit)
        #expect(!videoGrade.timeline.changesPlayback)
        let segments = try await frames.snappedSegments(for: videoGrade.timeline)
        #expect(segments.count == 2)
        let shot1ID = segments[0].sectionID
        let shot2ID = split.id

        videoGrade.shotGrades.setShotMatch(
            ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: -0.9), options: ShotMatchOptions(skinAware: false)),
            for: shot1ID
        )
        videoGrade.shotGrades.setShotMatch(
            ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 0.9), options: ShotMatchOptions(skinAware: false)),
            for: shot2ID
        )

        _ = try await ProductionExport.runVerified(
            source: videoSrc,
            grade: videoGrade,
            destination: videoOut,
            preset: "prototype",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        // Decode exported frames at shot 1 (frame 2) and shot 2 (frame 9) and compare against preview render.
        let exportedFrames = try await VideoFrameTimeline.load(from: videoOut)
        for (frameIndex, expectedOwner) in [(2, shot1ID), (9, shot2ID)] {
            let t = Double(frameIndex) / 30.0
            let srcFrame = try await frames.frameWithTimestamp(at: t, input: .display)
            let previewRendered = engine.render(srcFrame.image, with: videoGrade, at: t, pictureOwner: expectedOwner)
            let expFrame = try await exportedFrames.frameWithTimestamp(at: t, input: .display)
            let previewLuma = meanLinearLuma(renderRec709Pixels(previewRendered, engine: engine))
            let exportedLuma = meanLinearLuma(renderRec709Pixels(expFrame.image, engine: engine))
            #expect(abs(previewLuma - exportedLuma) < 0.03,
                    "Prototype export per-shot Shot Match mismatch at frame \(frameIndex): preview=\(previewLuma) export=\(exportedLuma)")
        }
    }

    @Test func selfMatchStripsOwnShotMatchAndRepresentativeVideoPreviewAvoidsFrameZero() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-self-rep-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // 1. Self-match in `.graded` mode strips the target's own shotMatch so recompute does not compound
        //    and stale checks using the stripped reference grade match the recorded hash.
        let clipURL = dir.appending(path: "self.mov")
        try await writeTestVideo(
            to: clipURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 15,
            colorForPixel: { frameIndex, _, _ in
                // Frame 0 is black fade-in; interior frames are bright mid-grey.
                frameIndex == 0 ? (0, 0, 0) : (150, 140, 130)
            }
        )
        var graded = Grade()
        graded.autoMode = .off
        graded.picture.warmth = 0.25
        let first = try await matcher.match(
            target: ShotMatchInput(url: clipURL, grade: graded),
            reference: ShotMatchInput(url: clipURL, grade: graded, frameTime: 0.25),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        var afterApply = graded
        afterApply.shotMatch = ShotMatchLayer(
            reference: first.reference,
            parameters: ShotMatchParameters(exposureEV: 1.4, warmth: -0.6),
            options: ShotMatchOptions(skinAware: false)
        )
        let recomputed = try await matcher.match(
            target: ShotMatchInput(url: clipURL, grade: afterApply),
            reference: ShotMatchInput(url: clipURL, grade: afterApply, frameTime: 0.25),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        #expect(recomputed.reference.referenceGradeHash == first.reference.referenceGradeHash)
        #expect(abs(recomputed.parameters.exposureEV - first.parameters.exposureEV) < 0.05)

        // 2. Representative video preview timestamps start at an interior frame rather than frame 0.
        let sampleTimes = try await ShotMatcher.representativeVideoSampleTimes(url: clipURL, grade: graded)
        let firstTime = try #require(sampleTimes.first)
        #expect(firstTime > 0.1 && firstTime < 0.45, "Expected interior preview timestamp, got \(firstTime)")
    }

    // MARK: - Synthetic Image & Metric Helpers

    /// Generates a rich multi-patch + gradient synthetic test image with neutrals, midtones, shadows, highlights, and vivid colours.
    private func makeRichColorImage(width: Int, height: Int) -> CIImage {
        let palette: [SIMD3<Float>] = [
            SIMD3(0.06, 0.06, 0.06), SIMD3(0.18, 0.18, 0.18), SIMD3(0.42, 0.42, 0.42), SIMD3(0.72, 0.72, 0.72),
            SIMD3(0.55, 0.12, 0.10), SIMD3(0.14, 0.48, 0.16), SIMD3(0.12, 0.20, 0.56), SIMD3(0.58, 0.48, 0.10),
            SIMD3(0.48, 0.16, 0.46), SIMD3(0.10, 0.44, 0.48), SIMD3(0.52, 0.30, 0.20), SIMD3(0.28, 0.36, 0.22),
        ]
        var floats = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let fy = Float(y) / Float(max(1, height - 1))
            let row = min(2, y * 3 / height)
            for x in 0..<width {
                let fx = Float(x) / Float(max(1, width - 1))
                let col = min(3, x * 4 / width)
                let baseLin = palette[row * 4 + col]
                // Add subtle spatial gradient so tonal quantiles are smoothly populated.
                let ramp: Float = 0.78 + 0.35 * (0.5 * fx + 0.5 * fy)
                let enc = ColourReference.display(simd_clamp(baseLin * ramp, .zero, .one))
                let idx = (y * width + x) * 4
                floats[idx] = enc.x
                floats[idx + 1] = enc.y
                floats[idx + 2] = enc.z
                floats[idx + 3] = 1.0
            }
        }
        return makeCIImageFromRec709Floats(floats, width: width, height: height)
    }

    private func makePortraitPatchImage(
        width: Int,
        height: Int,
        skin: SIMD3<Float>,
        background: SIMD3<Float>
    ) -> CIImage {
        var floats = [Float](repeating: 0, count: width * height * 4)
        let cx = Float(width) * 0.5
        let cy = Float(height) * 0.5
        let rx = Float(width) * 0.18
        let ry = Float(height) * 0.28
        for y in 0..<height {
            for x in 0..<width {
                let dx = (Float(x) - cx) / rx
                let dy = (Float(y) - cy) / ry
                let isSkin = (dx * dx + dy * dy) <= 1.0
                let shade: Float = 0.90 + 0.18 * (Float(x) / Float(max(1, width - 1)))
                let lin = (isSkin ? skin : background) * shade
                let enc = ColourReference.display(simd_clamp(lin, .zero, .one))
                let idx = (y * width + x) * 4
                floats[idx] = enc.x
                floats[idx + 1] = enc.y
                floats[idx + 2] = enc.z
                floats[idx + 3] = 1.0
            }
        }
        return makeCIImageFromRec709Floats(floats, width: width, height: height)
    }

    private func makeSolidRec709Image(encoded: SIMD3<Float>, width: Int, height: Int) -> CIImage {
        var floats = [Float](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let idx = i * 4
            floats[idx] = encoded.x
            floats[idx + 1] = encoded.y
            floats[idx + 2] = encoded.z
            floats[idx + 3] = 1.0
        }
        return makeCIImageFromRec709Floats(floats, width: width, height: height)
    }

    private func makeCIImageFromRec709Floats(_ floats: [Float], width: Int, height: Int) -> CIImage {
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: width * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
    }

    private func renderRec709Pixels(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
        let extent = image.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        var rgba = [Float](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { buf in
            engine.context.render(
                image,
                toBitmap: buf.baseAddress!,
                rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: extent,
                format: .RGBAf,
                colorSpace: GradeEngine.rec709
            )
        }
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(width * height)
        for i in 0..<(width * height) {
            let b = i * 4
            let a = max(rgba[b + 3], 1e-6)
            out.append(SIMD3(rgba[b] / a, rgba[b + 1] / a, rgba[b + 2] / a))
        }
        return out
    }

    private func renderRGBA8Bytes(_ image: CIImage, engine: GradeEngine) -> [UInt8] {
        let extent = image.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buf in
            engine.context.render(
                image,
                toBitmap: buf.baseAddress!,
                rowBytes: width * 4,
                bounds: extent,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
        return bytes
    }

    private func meanChannelError(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var sum = 0.0
        for (p, q) in zip(a, b) {
            sum += Double(abs(p.x - q.x) + abs(p.y - q.y) + abs(p.z - q.z))
        }
        return sum / Double(a.count * 3)
    }

    private func meanOklabDeltaE(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var sum = 0.0
        for (p, q) in zip(a, b) {
            let labA = ShotMatchOklab.linearToOklab(ColourReference.linear(p))
            let labB = ShotMatchOklab.linearToOklab(ColourReference.linear(q))
            let d = labA - labB
            sum += Double((d.x * d.x + d.y * d.y + d.z * d.z).squareRoot())
        }
        return sum / Double(a.count)
    }

    private func meanLinearLuma(_ encoded: [SIMD3<Float>]) -> Double {
        guard !encoded.isEmpty else { return 0 }
        var sum = 0.0
        for p in encoded {
            let lin = ColourReference.linear(p)
            sum += 0.2126 * Double(lin.x) + 0.7152 * Double(lin.y) + 0.0722 * Double(lin.z)
        }
        return sum / Double(encoded.count)
    }

    private func centerPatchMeanLinear(_ image: CIImage, width: Int, height: Int, engine: GradeEngine) -> SIMD3<Float> {
        let pixels = renderRec709Pixels(image, engine: engine)
        var sum = SIMD3<Double>.zero
        var count = 0.0
        let x0 = Int(Double(width) * 0.42)
        let x1 = Int(Double(width) * 0.58)
        let y0 = Int(Double(height) * 0.42)
        let y1 = Int(Double(height) * 0.58)
        for y in y0..<y1 {
            for x in x0..<x1 {
                let lin = ColourReference.linear(pixels[y * width + x])
                sum += SIMD3<Double>(Double(lin.x), Double(lin.y), Double(lin.z))
                count += 1
            }
        }
        let avg = sum / max(1, count)
        return SIMD3(Float(avg.x), Float(avg.y), Float(avg.z))
    }

    private func oklabHueDegrees(_ linearRGB: SIMD3<Float>) -> Double {
        let lab = ShotMatchOklab.linearToOklab(linearRGB)
        return Double(atan2(lab.z, lab.y)) * 180.0 / .pi
    }

    private func angularDifferenceDegrees(_ a: Double, _ b: Double) -> Double {
        var diff = (a - b).truncatingRemainder(dividingBy: 360.0)
        if diff > 180.0 { diff -= 360.0 }
        if diff < -180.0 { diff += 360.0 }
        return abs(diff)
    }
}
