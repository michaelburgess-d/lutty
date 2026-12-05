import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
import VideoToolbox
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
        let src = ShotMatchMatrix2x2(symmetric: 0.0030, b: 0.0008, c: 0.0020)
        let ref = ShotMatchMatrix2x2(symmetric: 0.0065, b: -0.0015, c: 0.0052)
        let rel = ShotMatchParameters.mklRelativeRegularization
        let floorEps = ShotMatchParameters.mklRegularizationFloor
        let epsU = rel * (src.m00 + src.m11) + floorEps
        let epsV = rel * (ref.m00 + ref.m11) + floorEps
        let t = ShotMatchMKL.solve(
            sourceCovariance: src,
            referenceCovariance: ref,
            eigenvalueRange: 0.0...2.2
        )
        let a = ShotMatchMatrix2x2(symmetric: src.m00 + epsU, b: src.m01, c: src.m11 + epsU)
        let b = ShotMatchMatrix2x2(symmetric: ref.m00 + epsV, b: ref.m01, c: ref.m11 + epsV)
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
            eigenvalueRange: 0.0...2.2
        )
        let (hi1, hi2, _, _) = boosted.symmetricEigen()
        #expect(hi1 <= 2.2 + 1e-9)
        #expect(hi2 >= 0.0 - 1e-9)
        #expect(hi1 >= 2.19)

        let shrunk = ShotMatchMKL.solve(
            sourceCovariance: hugeRef,
            referenceCovariance: tinySrc,
            eigenvalueRange: 0.0...2.2
        )
        let (lo1, lo2, _, _) = shrunk.symmetricEigen()
        #expect(lo1 <= 2.2 + 1e-9)
        #expect(lo2 >= 0.0 - 1e-9)
        #expect(lo2 < 0.05)
    }

    @Test func mklScaleAdaptiveBoostMonochromeAndNearGreyStability() {
        // 1. Self-match exact identity across typical Oklab scales.
        for sigma in [0.01, 0.02, 0.03, 0.06] {
            let v = sigma * sigma
            let cov = ShotMatchMatrix2x2(symmetric: v, b: 0.2 * v, c: 0.8 * v)
            let id = ShotMatchMKL.solve(sourceCovariance: cov, referenceCovariance: cov)
            #expect(id.frobeniusNormFromIdentity < 1e-12)
        }

        // 2. 2x chroma boost (sigma = 0.02 -> 0.04 and 0.03 -> 0.06) hits within < 5% of 2.0.
        for sigma in [0.02, 0.03] {
            let src = ShotMatchMatrix2x2(symmetric: sigma * sigma, b: 0, c: sigma * sigma)
            let ref = ShotMatchMatrix2x2(symmetric: (2 * sigma) * (2 * sigma), b: 0, c: (2 * sigma) * (2 * sigma))
            let t = ShotMatchMKL.solve(sourceCovariance: src, referenceCovariance: ref)
            let (l1, l2, _, _) = t.symmetricEigen()
            #expect(abs(l1 - 2.0) < 0.10, "Expected ~2.0 boost for sigma=\(sigma), got \(l1)")
            #expect(abs(l2 - 2.0) < 0.10, "Expected ~2.0 boost for sigma=\(sigma), got \(l2)")
        }

        // 3. Colour-to-monochrome transfer reaches < 5% residual saturation and survives ShotMatchParameters sanitization.
        let colorCov = ShotMatchMatrix2x2(symmetric: 0.0008, b: 0.0001, c: 0.0008) // traceU = 0.0016
        let monoCov = ShotMatchMatrix2x2(symmetric: 0, b: 0, c: 0)
        let toMono = ShotMatchMKL.solve(sourceCovariance: colorCov, referenceCovariance: monoCov)
        let (m1, m2, _, _) = toMono.symmetricEigen()
        #expect(m1 < 0.05 && m2 >= 0.0 && m2 < 0.05, "Expected < 5% residual saturation for mono, got (\(m1), \(m2))")
        let params = ShotMatchParameters(mklMatrix: toMono.rowMajor)
        let sanitized = ShotMatchMatrix2x2(m00: params.mklMatrix[0], m01: params.mklMatrix[1],
                                           m10: params.mklMatrix[2], m11: params.mklMatrix[3])
        let (sm1, sm2, _, _) = sanitized.symmetricEigen()
        #expect(sm1 < 0.05 && sm2 >= 0.0, "sanitizeMKLMatrix must allow monochrome floor 0.0: (\(sm1), \(sm2))")

        // 4. Near-grey source stability (traceU < 1e-5): grey-to-grey is identity, grey-to-colour shrinks smoothly to I.
        let zeroCov = ShotMatchMatrix2x2(symmetric: 0, b: 0, c: 0)
        let nearZero = ShotMatchMatrix2x2(symmetric: 1e-6, b: 0, c: 1e-6) // traceU = 2e-6
        #expect(ShotMatchMKL.solve(sourceCovariance: zeroCov, referenceCovariance: zeroCov) == .identity)
        #expect(ShotMatchMKL.solve(sourceCovariance: nearZero, referenceCovariance: nearZero) == .identity)
        let fromPureGrey = ShotMatchMKL.solve(sourceCovariance: zeroCov, referenceCovariance: colorCov)
        #expect(fromPureGrey.frobeniusNormFromIdentity < 1e-12)
        let fromNearGrey = ShotMatchMKL.solve(sourceCovariance: nearZero, referenceCovariance: colorCov)
        let (ng1, ng2, _, _) = fromNearGrey.symmetricEigen()
        // At traceU = 2e-6, alpha = 0.8 so max eigenvalue <= 0.2 * 2.2 + 0.8 * 1.0 = 1.24.
        #expect(ng1 <= 1.25 && ng2 >= 0.8, "Expected smooth shrink toward I for near-grey source, got (\(ng1), \(ng2))")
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
        #expect(clamped.parameters.warmth == -2.0)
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

        // Synthetic portrait with neutral lighting anchor: skin-hue central patch + neutral grey border +
        // strongly shifted cyan (target) vs magenta (reference) background.
        let skinLinear = SIMD3<Float>(0.48, 0.25, 0.16)
        let cyanLinear = SIMD3<Float>(0.06, 0.50, 0.58)
        let magentaLinear = SIMD3<Float>(0.58, 0.10, 0.46)
        let neutralLinear = SIMD3<Float>(0.35, 0.35, 0.35)

        let target = makePortraitPatchImage(
            width: 96, height: 64, skin: skinLinear, background: cyanLinear, neutralStrip: neutralLinear
        )
        let reference = makePortraitPatchImage(
            width: 96, height: 64, skin: skinLinear, background: magentaLinear, neutralStrip: neutralLinear
        )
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

    @Test func skinAwareColorCastCrossComplexionNeutralityAndDarkSkinAffinity() async throws {
        let engine = GradeEngine()
        let width = 96
        let height = 64

        // 1. Fitzpatrick V-VI dark-skin affinity (exposure-invariant chroma / L matches StyleKernels.skinKey).
        let darkSkinV = SIMD3<Float>(0.11, 0.055, 0.032)     // Fitzpatrick V (~L 0.40)
        let darkSkinVI = SIMD3<Float>(0.025, 0.012, 0.007)   // Fitzpatrick VI (~L 0.25)
        let shadedDarkVI = SIMD3<Float>(0.010, 0.005, 0.003) // Shaded Fitzpatrick VI (~L 0.18)
        for sample in [darkSkinV, darkSkinVI, shadedDarkVI] {
            let prior = VisionSkinMasker.skinHuePrior(linearRGB: sample)
            #expect(prior > 0.75, "Expected high skin prior for Fitzpatrick V-VI dark skin \(sample), got \(prior)")
        }
        // Verify dark skin is actually protected by GPU + CPU skinProtection under an MKL hue rotation.
        let mklShift = ShotMatchLayer(
            parameters: ShotMatchParameters(mklMatrix: [1.0, 0.4, -0.4, 1.0], meanSrcAB: [0, 0], meanRefAB: [-0.03, 0.03]),
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.9)
        )
        let mklNoProt = ShotMatchLayer(
            parameters: mklShift.parameters,
            options: ShotMatchOptions(strength: 1.0, skinAware: false, skinProtection: 0.0)
        )
        let darkImg = makeSolidRec709Image(encoded: ColourReference.display(darkSkinVI), width: 8, height: 8)
        let darkHueOrig = oklabHueDegrees(darkSkinVI)
        let darkGPUProt = ColourReference.linear(renderRec709Pixels(engine.applyShotMatch(darkImg, layer: mklShift), engine: engine)[0])
        let darkGPUNoProt = ColourReference.linear(renderRec709Pixels(engine.applyShotMatch(darkImg, layer: mklNoProt), engine: engine)[0])
        let darkCPUProt = ColourReference.linear(ShotMatchKernel.applyCPU(ColourReference.display(darkSkinVI), layer: mklShift))
        #expect(angularDifferenceDegrees(oklabHueDegrees(darkGPUProt), darkHueOrig)
                < angularDifferenceDegrees(oklabHueDegrees(darkGPUNoProt), darkHueOrig) * 0.4,
                "GPU smSkinAffinity must protect Fitzpatrick VI dark skin.")
        #expect(simd_distance(darkGPUProt, darkCPUProt) < 0.005)

        // 2. (a) Colour-cast portrait still gets clean scene WB correction with skin hue protected from MKL.
        let skinRef = SIMD3<Float>(0.48, 0.25, 0.16)
        let neutralRef = SIMD3<Float>(0.36, 0.36, 0.36)
        let bgRef = SIMD3<Float>(0.52, 0.14, 0.42)
        let coolCast = SIMD3<Float>(0.78, 1.0, 1.24)
        let castTarget = makePortraitPatchImage(
            width: width, height: height,
            skin: skinRef * coolCast,
            background: SIMD3<Float>(0.10, 0.46, 0.52) * coolCast,
            neutralStrip: neutralRef * coolCast
        )
        let cleanRef = makePortraitPatchImage(
            width: width, height: height, skin: skinRef, background: bgRef, neutralStrip: neutralRef
        )
        let castLinear = renderRec709Pixels(castTarget, engine: engine).map { ColourReference.linear($0) }
        let cleanLinear = renderRec709Pixels(cleanRef, engine: engine).map { ColourReference.linear($0) }
        let castSamples = zip(castLinear, VisionSkinMasker.oklabSkinPriorMask(linearPixels: castLinear))
            .map { ShotMatchSample(rgb: $0, skinWeight: $1) }
        let cleanSamples = zip(cleanLinear, VisionSkinMasker.oklabSkinPriorMask(linearPixels: cleanLinear))
            .map { ShotMatchSample(rgb: $0, skinWeight: $1) }
        let castParams = ShotMatcher.solve(
            targetSamples: castSamples,
            referenceSamples: cleanSamples,
            targetFacesDetected: 1,
            referenceFacesDetected: 1,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.85)
        )
        #expect(castParams.warmth > 0.35, "Cool-cast portrait must get warm scene WB correction: \(castParams.warmth)")
        var gCast = Grade(); gCast.autoMode = .off
        gCast.shotMatch = ShotMatchLayer(
            parameters: castParams,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.85)
        )
        let correctedSkin = centerPatchMeanLinear(engine.render(castTarget, with: gCast), width: width, height: height, engine: engine)
        #expect(angularDifferenceDegrees(oklabHueDegrees(correctedSkin), oklabHueDegrees(skinRef)) < 6.0,
                "WB-corrected portrait skin hue must stay aligned with reference skin hue.")

        // 3. (b) Two different-complexion portraits under identical neutral lighting must NOT cast the neutral background.
        let fairSkin = SIMD3<Float>(0.58, 0.38, 0.28)
        let neutralBg = SIMD3<Float>(0.36, 0.36, 0.36)
        let darkPortrait = makePortraitPatchImage(
            width: width, height: height, skin: darkSkinV, background: neutralBg, neutralStrip: neutralBg
        )
        let fairPortrait = makePortraitPatchImage(
            width: width, height: height, skin: fairSkin, background: neutralBg, neutralStrip: neutralBg
        )
        let darkLin = renderRec709Pixels(darkPortrait, engine: engine).map { ColourReference.linear($0) }
        let fairLin = renderRec709Pixels(fairPortrait, engine: engine).map { ColourReference.linear($0) }
        let darkSamples = zip(darkLin, VisionSkinMasker.oklabSkinPriorMask(linearPixels: darkLin))
            .map { ShotMatchSample(rgb: $0, skinWeight: $1) }
        let fairSamples = zip(fairLin, VisionSkinMasker.oklabSkinPriorMask(linearPixels: fairLin))
            .map { ShotMatchSample(rgb: $0, skinWeight: $1) }
        let crossParams = ShotMatcher.solve(
            targetSamples: darkSamples,
            referenceSamples: fairSamples,
            targetFacesDetected: 1,
            referenceFacesDetected: 1,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.65)
        )
        #expect(abs(crossParams.warmth) < 0.05, "Cross-complexion match must not cast WB warmth: \(crossParams.warmth)")
        #expect(abs(crossParams.tint) < 0.05, "Cross-complexion match must not cast WB tint: \(crossParams.tint)")
        var gCross = Grade(); gCross.autoMode = .off
        gCross.shotMatch = ShotMatchLayer(
            parameters: crossParams,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.65)
        )
        let crossPixels = renderRec709Pixels(engine.render(darkPortrait, with: gCross), engine: engine)
        let cornerLab = ShotMatchOklab.linearToOklab(ColourReference.linear(crossPixels[2 * width + 2]))
        let cornerChroma = hypot(cornerLab.y, cornerLab.z)
        #expect(cornerChroma < 0.02, "Neutral background must stay uncast across complexions: chroma=\(cornerChroma)")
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

    // MARK: - Expert Review Fixes (Stage 1 Pre-Existing Picture, Highlight Taper, Batch/PreparedRef, Stats/Sampling/WB/Strength)

    @Test func rendersSceneStage1AlignsWithPreExistingPictureControls() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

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
            let fy = Float(y) / Float(height - 1)
            for x in 0..<width {
                let fx = Float(x) / Float(width - 1)
                let base = 0.05 + 0.45 * fx + 0.15 * fy
                let r = encodeSLog3(base * 1.08)
                let g = encodeSLog3(base)
                let b = encodeSLog3(base * 0.92)
                let idx = (y * width + x) * 4
                floats[idx] = r
                floats[idx + 1] = g
                floats[idx + 2] = b
                floats[idx + 3] = 1.0
            }
        }
        let slogImage = makeCIImageFromRec709Floats(floats, width: width, height: height)

        // Pre-existing non-zero Picture exposure, contrast, warmth, highlights, shadows on an S-Log3 target.
        var gradedTarget = Grade()
        gradedTarget.input = .slog3Cine
        gradedTarget.autoMode = .off
        gradedTarget.picture.exposure = 1.15
        gradedTarget.picture.contrast = 0.40
        gradedTarget.picture.warmth = 0.25
        gradedTarget.picture.highlights = -0.35
        gradedTarget.picture.shadows = 0.25
        #expect(gradedTarget.rendersScene)

        // 1. Self-match with pre-existing Picture controls must solve near-zero EV & WB (no Stage 1/Stage 2 double-count).
        let selfLayer = try await matcher.match(
            targetImage: slogImage,
            targetGrade: gradedTarget,
            referenceImage: slogImage,
            referenceGrade: gradedTarget,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(abs(selfLayer.parameters.exposureEV) < 0.12,
                "Stage 1 must account for pre-existing Picture exposure/contrast: EV=\(selfLayer.parameters.exposureEV)")
        #expect(abs(selfLayer.parameters.warmth) < 0.10,
                "Stage 1 must account for pre-existing Picture warmth: warmth=\(selfLayer.parameters.warmth)")
        #expect(abs(selfLayer.parameters.tint) < 0.10)

        // 2. Cross-match S-Log3 target with pre-existing -1.2 EV + 0.35 contrast to a Rec.709 reference.
        var shiftedTarget = Grade()
        shiftedTarget.input = .slog3Cine
        shiftedTarget.autoMode = .off
        shiftedTarget.picture.exposure = -1.2
        shiftedTarget.picture.contrast = 0.35
        var neutralRefGrade = Grade()
        neutralRefGrade.input = .slog3Cine
        neutralRefGrade.autoMode = .off
        let refDisplay = engine.render(slogImage, with: neutralRefGrade)
        var displayGrade = Grade()
        displayGrade.input = .display
        displayGrade.autoMode = .off

        let crossLayer = try await matcher.match(
            targetImage: slogImage,
            targetGrade: shiftedTarget,
            referenceImage: refDisplay,
            referenceGrade: displayGrade,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(crossLayer.parameters.exposureEV > 0.7 && crossLayer.parameters.exposureEV < 1.7,
                "Expected Stage 1 EV to recover pre-existing -1.2 EV, got \(crossLayer.parameters.exposureEV)")
        var matched = shiftedTarget
        matched.shotMatch = crossLayer
        let beforeDe = meanOklabDeltaE(renderRec709Pixels(engine.render(slogImage, with: shiftedTarget), engine: engine),
                                       renderRec709Pixels(refDisplay, engine: engine))
        let afterDe = meanOklabDeltaE(renderRec709Pixels(engine.render(slogImage, with: matched), engine: engine),
                                      renderRec709Pixels(refDisplay, engine: engine))
        #expect(afterDe < beforeDe * 0.25 && afterDe < 0.03,
                "Expected accurate recovery without Stage 1/2 divergence: after=\(afterDe) before=\(beforeDe)")
    }

    @Test func highlightTaperResistsNearWhiteTintingCPUAndGPU() {
        let engine = GradeEngine()
        let bigOffsetLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(
                mklMatrix: [1.3, 0.15, 0.15, 1.2],
                meanSrcAB: [0.0, 0.0],
                meanRefAB: [0.18, -0.15]
            ),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )

        // Near-white neutral (linear 0.97 -> Oklab L ~ 0.99) and pure white (1.0 -> L = 1.0) vs mid-grey (0.18 -> L ~ 0.56).
        let nearWhiteLin = SIMD3<Float>(0.97, 0.97, 0.97)
        let pureWhiteLin = SIMD3<Float>(1.0, 1.0, 1.0)
        let midGreyLin = SIMD3<Float>(0.18, 0.18, 0.18)
        let colors = [nearWhiteLin, pureWhiteLin, midGreyLin]

        var floats = [Float](repeating: 0, count: colors.count * 4)
        for (i, lin) in colors.enumerated() {
            let enc = ColourReference.display(lin)
            floats[i * 4] = enc.x
            floats[i * 4 + 1] = enc.y
            floats[i * 4 + 2] = enc.z
            floats[i * 4 + 3] = 1.0
        }
        let strip = makeCIImageFromRec709Floats(floats, width: colors.count, height: 1)
        let gpuPixels = renderRec709Pixels(engine.applyShotMatch(strip, layer: bigOffsetLayer), engine: engine)

        for (i, lin) in colors.enumerated() {
            let cpuEnc = ShotMatchKernel.applyCPU(ColourReference.display(lin), layer: bigOffsetLayer)
            let gpuEnc = gpuPixels[i]
            #expect(abs(cpuEnc.x - gpuEnc.x) < 0.005)
            #expect(abs(cpuEnc.y - gpuEnc.y) < 0.005)
            #expect(abs(cpuEnc.z - gpuEnc.z) < 0.005)
        }

        let nearWhiteLab = ShotMatchOklab.linearToOklab(ColourReference.linear(gpuPixels[0]))
        let pureWhiteLab = ShotMatchOklab.linearToOklab(ColourReference.linear(gpuPixels[1]))
        let midGreyLab = ShotMatchOklab.linearToOklab(ColourReference.linear(gpuPixels[2]))
        let nearWhiteChroma = hypot(nearWhiteLab.y, nearWhiteLab.z)
        let pureWhiteChroma = hypot(pureWhiteLab.y, pureWhiteLab.z)
        let midGreyChroma = hypot(midGreyLab.y, midGreyLab.z)
        #expect(nearWhiteChroma < 0.01, "Near-white neutral must resist MKL tinting: chroma=\(nearWhiteChroma)")
        #expect(pureWhiteChroma < 1e-4, "Pure white must stay neutral: chroma=\(pureWhiteChroma)")
        #expect(midGreyChroma > 0.10, "Midtones must retain full MKL transfer: chroma=\(midGreyChroma)")
    }

    @Test func targetFacesDetectedCodableAndStrictValidation() throws {
        // Round-trip with explicit targetFacesDetected.
        let refWithTarget = ShotMatchReference(
            path: "/tmp/ref.png",
            referenceMode: .graded,
            sourceSummary: "ref.png",
            facesDetected: 0,
            targetFacesDetected: 2
        )
        let data = try JSONEncoder().encode(ShotMatchLayer(reference: refWithTarget))
        let decoded = try ShotMatchAutomation.decodeValidatedLayer(from: data)
        #expect(decoded.reference.facesDetected == 0)
        #expect(decoded.reference.targetFacesDetected == 2)

        // Legacy v11/v5 JSON omitting targetFacesDetected still decodes cleanly as nil.
        let legacyJSON = Data("""
        {
          "reference": { "path": "/tmp/ref.png", "referenceMode": "graded", "facesDetected": 1 },
          "parameters": { "exposureEV": 0.2 },
          "options": { "strength": 1.0 }
        }
        """.utf8)
        let legacyLayer = try ShotMatchAutomation.decodeValidatedLayer(from: legacyJSON)
        #expect(legacyLayer.reference.facesDetected == 1)
        #expect(legacyLayer.reference.targetFacesDetected == nil)

        // Negative targetFacesDetected is rejected by strict validation.
        let invalidJSON = Data("""
        {
          "reference": { "path": "/tmp/ref.png", "referenceMode": "graded", "targetFacesDetected": -1 }
        }
        """.utf8)
        #expect(throws: Error.self) {
            _ = try ShotMatchAutomation.decodeValidatedLayer(from: invalidJSON)
        }
    }

    @Test func preparedReferenceParityAndConcurrentBatchExecution() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-batch-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = GradeEngine()
        let refImage = makeRichColorImage(width: 64, height: 36)
        let refURL = dir.appending(path: "hero.png")
        try engine.context.writePNGRepresentation(of: refImage, to: refURL, format: .RGBA8, colorSpace: GradeEngine.sRGB)

        var targetURLs: [URL] = []
        for idx in 0..<4 {
            var p = PictureAdjustments()
            p.exposure = -0.8 + Double(idx) * 0.45
            p.warmth = -0.3 + Double(idx) * 0.2
            let shifted = engine.adjustPicture(refImage, with: p, includeVignette: false)
            let url = dir.appending(path: "tgt-\(idx).png")
            try engine.context.writePNGRepresentation(of: shifted, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            targetURLs.append(url)
        }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let matcher = ShotMatcher(engine: engine, cache: cache)
        let baseGrade: Grade = {
            var g = Grade()
            g.autoMode = .off
            return g
        }()
        let refInput = ShotMatchInput(url: refURL, grade: baseGrade)

        let preparedRef = try await matcher.prepareReference(refInput, referenceMode: .graded, useCache: true)
        #expect(preparedRef.cacheHit == false)

        // Concurrent batch execution on Sendable struct ShotMatcher with shared PreparedShotMatchReference.
        let batchResults: [(Int, ShotMatchResult)] = try await withThrowingTaskGroup(of: (Int, ShotMatchResult).self) { group in
            for (idx, url) in targetURLs.enumerated() {
                group.addTask {
                    let res = try await matcher.match(
                        target: ShotMatchInput(url: url, grade: baseGrade),
                        preparedReference: preparedRef,
                        options: ShotMatchOptions(skinAware: false),
                        useCache: true
                    )
                    return (idx, res)
                }
            }
            var out: [(Int, ShotMatchResult)] = []
            for try await pair in group { out.append(pair) }
            return out.sorted { $0.0 < $1.0 }
        }
        #expect(batchResults.count == 4)

        // Parity with match(target:reference:) for every target.
        for (idx, batchRes) in batchResults {
            let direct = try await matcher.matchWithResult(
                target: ShotMatchInput(url: targetURLs[idx], grade: baseGrade),
                reference: refInput,
                referenceMode: .graded,
                options: ShotMatchOptions(skinAware: false)
            )
            #expect(batchRes.layer.parameters == direct.layer.parameters)
            #expect(batchRes.layer.reference == direct.layer.reference)
            #expect(batchRes.layer.reference.targetFacesDetected == 0)
        }

        // Same-clip `.graded` self-match via PreparedShotMatchReference still strips target's own shotMatch.
        var selfGraded = baseGrade
        selfGraded.shotMatch = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 1.4, warmth: -0.5),
            options: ShotMatchOptions(skinAware: false)
        )
        let selfPrepared = try await matcher.prepareReference(
            ShotMatchInput(url: refURL, grade: selfGraded),
            referenceMode: .graded,
            useCache: true
        )
        let selfViaPrepared = try await matcher.match(
            target: ShotMatchInput(url: refURL, grade: selfGraded),
            preparedReference: selfPrepared,
            options: ShotMatchOptions(skinAware: false),
            useCache: true
        )
        #expect(abs(selfViaPrepared.layer.parameters.exposureEV) < 0.05,
                "Same-clip `.graded` match via PreparedShotMatchReference must strip own shotMatch.")
    }

    @Test func statsExclusionStratified2DSamplingWBLumaAndSafeStrengthExtrapolation() {
        let engine = GradeEngine()

        // 1. (13.1) Crushed blacks (Y <= 0.005), clipped channels (max >= 0.995), and HDR speculars (L > 1.0)
        //    are excluded from weightedChromaMoments and diffuseLightnessQuantiles.
        var samples: [ShotMatchSample] = []
        var labs: [SIMD3<Double>] = []
        let midRGB = SIMD3<Float>(0.30, 0.22, 0.16)
        let midLab = ShotMatchOklab.linearToOklab(SIMD3<Double>(Double(midRGB.x), Double(midRGB.y), Double(midRGB.z)))
        for _ in 0..<24 {
            samples.append(ShotMatchSample(rgb: midRGB, skinWeight: 0))
            labs.append(midLab)
        }
        // Pollute with crushed black, clipped red, and HDR cyan specular.
        let outliers: [SIMD3<Float>] = [
            SIMD3(0.0, 0.0, 0.0),
            SIMD3(0.002, 0.002, 0.002),
            SIMD3(1.0, 0.1, 0.1),
            SIMD3(0.996, 0.996, 0.996),
            SIMD3(0.2, 2.5, 3.0),
        ]
        for _ in 0..<10 {
            for o in outliers {
                samples.append(ShotMatchSample(rgb: o, skinWeight: 0))
                labs.append(ShotMatchOklab.linearToOklab(SIMD3<Double>(Double(o.x), Double(o.y), Double(o.z))))
            }
        }
        let weights = [Double](repeating: 1.0, count: samples.count)
        let (meanAB, _) = ShotMatcher.weightedChromaMoments(labs, weights: weights, samples: samples)
        #expect(abs(meanAB.x - midLab.y) < 1e-6 && abs(meanAB.y - midLab.z) < 1e-6,
                "Outliers must be excluded from weightedChromaMoments: got \(meanAB), expected (\(midLab.y), \(midLab.z))")
        let quantiles = ShotMatcher.diffuseLightnessQuantiles(labs, samples: samples)
        for q in quantiles {
            #expect(abs(q - midLab.x) < 1e-6, "Outliers must be excluded from diffuseLightnessQuantiles: \(q) vs \(midLab.x)")
        }

        // 2. (13.2) 2D stratified grid sampling eliminates 16-column aliasing on 256x256 and bumps statsRevision to 4.
        #expect(ShotMatcher.statsRevision == 4)
        let mask256 = [Bool](repeating: true, count: 256 * 256)
        let indices = ShotMatcher.stratifiedSampleIndices(width: 256, height: 256, validMask: mask256, budget: 4096)
        #expect(indices.count >= 4096)
        let uniqueCols = Set(indices.map { $0 % 256 })
        let uniqueRows = Set(indices.map { $0 / 256 })
        #expect(uniqueCols.count >= 200, "2D stratified sampler must eliminate 16-column aliasing: \(uniqueCols.count) cols")
        #expect(uniqueRows.count >= 200, "2D stratified sampler must cover rows evenly: \(uniqueRows.count) rows")

        // 3. (13.5) WB luma normalization, geometric WB interpolation, toneStrength == 0, safe strength > 1.0.
        for w in [-2.0, -0.8, 0.0, 0.8, 2.0] {
            for m in [-2.0, -0.6, 0.0, 0.6, 2.0] {
                let g = ShotMatchParameters.whiteBalanceGains(warmth: w, tint: m)
                let y = 0.2126 * g.x + 0.7152 * g.y + 0.0722 * g.z
                #expect(abs(y - 1.0) < 1e-4, "WB gains must be luma-normalized at w=\(w), m=\(m): y=\(y)")
            }
        }
        let wbLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(warmth: 0.9, tint: -0.7),
            options: ShotMatchOptions(strength: 1.0, toneStrength: 0.0, colorStrength: 0.5, skinAware: false)
        )
        let uniforms = ShotMatchKernel.Uniforms(layer: wbLayer)
        let fullWB = wbLayer.parameters.effectiveWhiteBalanceGains
        #expect(abs(uniforms.wbGains.x - pow(fullWB.x, 0.5)) < 1e-5)
        #expect(abs(uniforms.wbGains.y - pow(fullWB.y, 0.5)) < 1e-5)
        #expect(abs(uniforms.wbGains.z - pow(fullWB.z, 0.5)) < 1e-5)

        // toneStrength == 0 preserves original Oklab L cleanly even under strong WB on a saturated colour.
        let satBlue = SIMD3<Float>(0.08, 0.14, 0.55)
        let satBlueEnc = ColourReference.display(satBlue)
        let origL = ShotMatchOklab.linearToOklab(satBlue).x
        let toneZeroCPU = ColourReference.linear(ShotMatchKernel.applyCPU(satBlueEnc, layer: wbLayer))
        let toneZeroGPU = ColourReference.linear(renderRec709Pixels(
            engine.applyShotMatch(makeSolidRec709Image(encoded: satBlueEnc, width: 4, height: 4), layer: wbLayer),
            engine: engine
        )[0])
        #expect(abs(ShotMatchOklab.linearToOklab(toneZeroCPU).x - origL) < 0.01)
        #expect(abs(ShotMatchOklab.linearToOklab(toneZeroGPU).x - origL) < 0.01)

        // strength = 1.5 must not invert chroma sign on monochrome match (MKL = 0) or invert lightness.
        let monoLayer15 = ShotMatchLayer(
            parameters: ShotMatchParameters(
                exposureEV: 0.5,
                mklMatrix: [0, 0, 0, 0],
                meanSrcAB: [0, 0],
                meanRefAB: [0, 0]
            ),
            options: ShotMatchOptions(strength: 1.5, skinAware: false)
        )
        let vividRed = SIMD3<Float>(0.55, 0.10, 0.08)
        let vividRedEnc = ColourReference.display(vividRed)
        let origLab = ShotMatchOklab.linearToOklab(vividRed)
        let cpu15 = ShotMatchOklab.linearToOklab(ColourReference.linear(ShotMatchKernel.applyCPU(vividRedEnc, layer: monoLayer15)))
        let gpu15 = ShotMatchOklab.linearToOklab(ColourReference.linear(renderRec709Pixels(
            engine.applyShotMatch(makeSolidRec709Image(encoded: vividRedEnc, width: 4, height: 4), layer: monoLayer15),
            engine: engine
        )[0]))
        let dotCPU = origLab.y * cpu15.y + origLab.z * cpu15.z
        let dotGPU = origLab.y * gpu15.y + origLab.z * gpu15.z
        #expect(dotCPU >= -1e-4 && hypot(cpu15.y, cpu15.z) < 0.01, "strength=1.5 monochrome must not invert red to cyan (CPU): \(cpu15)")
        #expect(dotGPU >= -1e-4 && hypot(gpu15.y, gpu15.z) < 0.01, "strength=1.5 monochrome must not invert red to cyan (GPU): \(gpu15)")
        #expect(cpu15.x >= 0 && cpu15.x <= 1.001)
        #expect(abs(cpu15.x - gpu15.x) < 0.01 && abs(cpu15.y - gpu15.y) < 0.01 && abs(cpu15.z - gpu15.z) < 0.01)
    }

    @Test func explicitFrameTimeInTimelineGapIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-gap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clipURL = dir.appending(path: "gap-clip.mov")
        // 1.5s @ 30fps (45 frames): [0, 0.5) cool dark blue, [0.5, 1.0) mid green, [1.0, 1.5) warm bright.
        try await writeTestVideo(
            to: clipURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 45,
            colorForPixel: { frameIndex, _, _ in
                if frameIndex < 15 { return (40, 60, 110) }
                if frameIndex < 30 { return (70, 150, 80) }
                return (200, 160, 115)
            }
        )

        var gapGrade = Grade()
        gapGrade.autoMode = .off
        gapGrade.timeline.rippleDelete = false
        let rawMiddleID = gapGrade.splitTimeline(at: 0.5, sourceDuration: 1.5)
        let middleID = try #require(rawMiddleID)
        let rawThirdID = gapGrade.splitTimeline(at: 1.0, sourceDuration: 1.5)
        _ = try #require(rawThirdID)
        let deletedMiddle = gapGrade.deleteTimelineSegment(id: middleID, sourceDuration: 1.5)
        #expect(deletedMiddle)

        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // Confirm t = 0.75 is indeed a non-ripple timeline gap.
        let gapFrame = try await engine.editedVideoFrameWithOwner(from: clipURL, at: 0.75, with: gapGrade)
        #expect(gapFrame.isGap)

        // Explicit reference frameTime in a timeline gap must throw instead of falling back to t = 0.
        await #expect(throws: LuttyError.self) {
            _ = try await matcher.match(
                target: ShotMatchInput(url: clipURL, grade: gapGrade, frameTime: 0.25),
                reference: ShotMatchInput(url: clipURL, grade: gapGrade, frameTime: 0.75),
                referenceMode: .graded,
                options: ShotMatchOptions(skinAware: false)
            )
        }

        // Explicit target frameTime in a timeline gap must also throw instead of falling back to t = 0.
        await #expect(throws: LuttyError.self) {
            _ = try await matcher.match(
                target: ShotMatchInput(url: clipURL, grade: gapGrade, frameTime: 0.75),
                reference: ShotMatchInput(url: clipURL, grade: gapGrade, frameTime: 1.25),
                referenceMode: .graded,
                options: ShotMatchOptions(skinAware: false)
            )
        }

        // Visible frames on either side of the gap still match cleanly.
        let visibleMatch = try await matcher.match(
            target: ShotMatchInput(url: clipURL, grade: gapGrade, frameTime: 0.25),
            reference: ShotMatchInput(url: clipURL, grade: gapGrade, frameTime: 1.25),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        #expect(visibleMatch.parameters.exposureEV > 0.4)
    }

    // MARK: - Milestone 3A: HLG/PQ Transfer, 3-Zone Split-Toning MKL & Widened WB Basis

    @Test func hdrTransferRoundTripExtendedHighlightsCPUGPUParityAndHDRMatch() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // 1. HLG & PQ working-value round-trip (< 1e-4) in both CPU and GPU kernel, preserving extended highlights > 1.0.
        let hlgSignals: [SIMD3<Float>] = [
            SIMD3(0.0, 0.0, 0.0),
            SIMD3(0.25, 0.20, 0.15),
            SIMD3(0.38, 0.38, 0.38), // BT.2408 grey
            SIMD3(0.75, 0.75, 0.75), // BT.2408 203 cd/m² reference white
            SIMD3(0.92, 0.85, 0.78), // extended highlight (> 1.0 linear)
            SIMD3(1.0, 1.0, 1.0),    // 1000 cd/m² peak (1000/203 linear)
        ]
        let pqSignals: [SIMD3<Float>] = [
            SIMD3(repeating: HDRMath.pqSignal(nits: 26.1)),
            SIMD3(repeating: HDRMath.pqSignal(nits: 203.0)),
            SIMD3(HDRMath.pqSignal(nits: 600.0), HDRMath.pqSignal(nits: 420.0), HDRMath.pqSignal(nits: 280.0)),
            SIMD3(repeating: HDRMath.pqSignal(nits: 1000.0)),
        ]
        var workingSamples: [SIMD3<Float>] = []
        for s in hlgSignals {
            workingSamples.append(HDRToneMapping.workingValue(signal: s, transfer: .hlg))
        }
        for s in pqSignals {
            workingSamples.append(HDRToneMapping.workingValue(signal: s, transfer: .pq))
        }

        // Direct decodeHDR -> encodeHDR round-trip < 1e-4.
        for working in workingSamples {
            let decoded = ShotMatchKernel.decodeHDR(working)
            let reencoded = ShotMatchKernel.encodeHDR(decoded)
            let err = simd_reduce_max(simd_abs(reencoded - working))
            #expect(err < 1e-4, "HDR CPU decode/encode round-trip error \(err) for working \(working)")
        }

        // Near-identity layer forces kernel execution (not bypassed) and round-trips working values < 1e-4 on CPU & GPU.
        let nearIdentityLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 2e-6),
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        #expect(nearIdentityLayer.isEffective)
        var stripFloats = [Float](repeating: 0, count: workingSamples.count * 4)
        for (i, w) in workingSamples.enumerated() {
            stripFloats[i * 4] = w.x
            stripFloats[i * 4 + 1] = w.y
            stripFloats[i * 4 + 2] = w.z
            stripFloats[i * 4 + 3] = 1.0
        }
        let strip = makeCIImageFromRec709Floats(stripFloats, width: workingSamples.count, height: 1)
        let gpuIdentity = renderRec709Pixels(
            engine.applyShotMatch(strip, layer: nearIdentityLayer, sourceIsHDR: true),
            engine: engine
        )
        for (i, w) in workingSamples.enumerated() {
            let cpuOut = ShotMatchKernel.applyCPU(w, layer: nearIdentityLayer, sourceIsHDR: true)
            let cpuErr = simd_reduce_max(simd_abs(cpuOut - w))
            let gpuErr = simd_reduce_max(simd_abs(gpuIdentity[i] - w))
            #expect(cpuErr < 1e-4, "HDR near-identity CPU round-trip error \(cpuErr) at index \(i)")
            #expect(gpuErr < 1e-4, "HDR near-identity GPU round-trip error \(gpuErr) at index \(i)")
        }

        // 2. Extended highlights > 1.0 (e.g., 600 nits -> ~2.95 linear) are preserved after non-trivial HDR Shot Match
        //    and GPU CIKL matches CPU `applyCPU` bit-close across the full dynamic range.
        let hdrGradeLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(
                exposureEV: 0.45,
                warmth: -0.35,
                tint: 0.15,
                contrast: 0.2,
                toneCurveL: [0.0, 0.14, 0.31, 0.52, 0.72, 0.87, 1.0],
                mklMatrix: [1.12, -0.08, -0.08, 0.92],
                meanSrcAB: [0.01, -0.01],
                meanRefAB: [-0.02, 0.03]
            ),
            options: ShotMatchOptions(strength: 0.9, toneStrength: 0.95, colorStrength: 0.85,
                                      skinAware: true, skinProtection: 0.7)
        )
        let gpuGraded = renderRec709Pixels(
            engine.applyShotMatch(strip, layer: hdrGradeLayer, sourceIsHDR: true),
            engine: engine
        )
        for (i, w) in workingSamples.enumerated() {
            let cpuGraded = ShotMatchKernel.applyCPU(w, layer: hdrGradeLayer, sourceIsHDR: true)
            let diff = simd_reduce_max(simd_abs(cpuGraded - gpuGraded[i]))
            #expect(diff < 0.005, "HDR GPU vs CPU mismatch at \(i): cpu=\(cpuGraded) gpu=\(gpuGraded[i])")
        }
        // Check 600-nit PQ highlight (index 8) still decodes well above 1.0 linear after matching.
        let highlightRestored = HDRToneMapping.extendedLinear(working: gpuGraded[8], sourceIsHDR: true)
        #expect(highlightRestored.x > 2.5, "Expected extended HDR highlight > 2.5 linear, got \(highlightRestored)")

        // 3. Synthetic HDR exposure + WB match accuracy (`targetIsHDR: true, referenceIsHDR: true`):
        //    build two 64x36 HDR working images containing diffuse patches (0.1..0.7 linear) + 600-nit specular bar.
        let width = 64
        let height = 36
        func makeHDRWorkingScene(evScale: Float, wbGain: SIMD3<Float>) -> CIImage {
            let palette: [SIMD3<Float>] = [
                SIMD3(0.08, 0.08, 0.08), SIMD3(0.18, 0.18, 0.18), SIMD3(0.45, 0.45, 0.45), SIMD3(2.80, 2.60, 2.40),
                SIMD3(0.42, 0.14, 0.12), SIMD3(0.14, 0.40, 0.18), SIMD3(0.12, 0.22, 0.48), SIMD3(0.46, 0.38, 0.12),
            ]
            var floats = [Float](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                let row = y < height / 2 ? 0 : 1
                for x in 0..<width {
                    let col = min(3, x * 4 / width)
                    let lin = palette[row * 4 + col] * evScale * wbGain
                    let enc = ShotMatchKernel.encodeHDR(lin)
                    let idx = (y * width + x) * 4
                    floats[idx] = enc.x
                    floats[idx + 1] = enc.y
                    floats[idx + 2] = enc.z
                    floats[idx + 3] = 1.0
                }
            }
            return makeCIImageFromRec709Floats(floats, width: width, height: height)
        }

        let refHDR = makeHDRWorkingScene(evScale: 1.0, wbGain: .one)
        let warmGains = ShotMatchParameters.whiteBalanceGains(warmth: 0.65, tint: -0.25)
        let tgtHDR = makeHDRWorkingScene(evScale: Float(exp2(-1.1)), wbGain: warmGains)

        let matchedHDRLayer = try await matcher.match(
            targetImage: tgtHDR,
            targetIsHDR: true,
            referenceImage: refHDR,
            referenceIsHDR: true,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(abs(matchedHDRLayer.parameters.exposureEV - 1.1) < 0.15,
                "Expected HDR EV ~+1.1, got \(matchedHDRLayer.parameters.exposureEV)")
        #expect(matchedHDRLayer.parameters.warmth < -0.45,
                "Expected cool WB correction for warm HDR target, got \(matchedHDRLayer.parameters.warmth)")

        var hdrGrade = Grade()
        hdrGrade.autoMode = .off
        hdrGrade.shotMatch = matchedHDRLayer
        let outHDRPixels = renderRec709Pixels(engine.render(tgtHDR, with: hdrGrade, sourceIsHDR: true), engine: engine)
        let refHDRPixels = renderRec709Pixels(refHDR, engine: engine)
        let beforeHDRPixels = renderRec709Pixels(tgtHDR, engine: engine)
        // Measure Oklab ΔE in true extended-linear HDR space across diffuse pixels, and verify specular stays > 1.5 linear.
        func hdrMeanDeltaE(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Double {
            var sum = 0.0
            for (p, q) in zip(a, b) {
                let la = ShotMatchOklab.linearToOklab(ShotMatchKernel.decodeHDR(p))
                let lb = ShotMatchOklab.linearToOklab(ShotMatchKernel.decodeHDR(q))
                let d = la - lb
                sum += Double((d.x * d.x + d.y * d.y + d.z * d.z).squareRoot())
            }
            return sum / Double(a.count)
        }
        let beforeDE = hdrMeanDeltaE(beforeHDRPixels, refHDRPixels)
        let afterDE = hdrMeanDeltaE(outHDRPixels, refHDRPixels)
        #expect(afterDE < beforeDE * 0.25 && afterDE < 0.05,
                "Expected strong HDR ΔE recovery: after=\(afterDE) before=\(beforeDE)")
        // Top-right specular patch (col 3, row 0) stays well above 1.0 linear after matching.
        let specularIdx = (height / 4) * width + (width * 7 / 8)
        let specularLin = ShotMatchKernel.decodeHDR(outHDRPixels[specularIdx])
        #expect(specularLin.x > 1.8, "HDR specular patch must stay > 1.8 linear after match, got \(specularLin)")
    }

    @Test func splitToneThreeZoneAccuracySparseSafetyCPUGPUParityAndCodable() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // 1. Partition-of-unity check on zone weights across Oklab L in [0, 1.5].
        for step in 0...150 {
            let l = Double(step) / 100.0
            let w = ShotMatchSplitToneZones.zoneWeights(lightness: l)
            #expect(w.shadows >= 0 && w.midtones >= 0 && w.highlights >= 0)
            #expect(abs((w.shadows + w.midtones + w.highlights) - 1.0) < 1e-12)
        }

        // 2. 3-zone split-toning accuracy: neutral 3-band target (shadows L~0.26, midtones L~0.50, highlights L~0.76)
        //    matched to a split-toned reference (teal shadows + neutral midtones + warm golden highlights).
        let width = 64
        let height = 36
        func makeThreeZoneImage(shadowLab: SIMD3<Double>, midLab: SIMD3<Double>, highLab: SIMD3<Double>) -> CIImage {
            var floats = [Float](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                let band = min(2, y * 3 / height)
                let baseLab: SIMD3<Double> = band == 0 ? shadowLab : (band == 1 ? midLab : highLab)
                for x in 0..<width {
                    // Small chroma variation across x so each zone has non-degenerate covariance.
                    let fx = (Double(x) / Double(max(1, width - 1))) - 0.5
                    let lab = SIMD3(baseLab.x + 0.02 * fx, baseLab.y + 0.015 * fx, baseLab.z - 0.015 * fx)
                    let lin = ShotMatchOklab.oklabToLinear(lab)
                    let enc = ColourReference.display(SIMD3(Float(max(0, lin.x)), Float(max(0, lin.y)), Float(max(0, lin.z))))
                    let idx = (y * width + x) * 4
                    floats[idx] = enc.x
                    floats[idx + 1] = enc.y
                    floats[idx + 2] = enc.z
                    floats[idx + 3] = 1.0
                }
            }
            return makeCIImageFromRec709Floats(floats, width: width, height: height)
        }

        let neutralTarget = makeThreeZoneImage(
            shadowLab: SIMD3(0.28, 0.0, 0.0),
            midLab: SIMD3(0.50, 0.0, 0.0),
            highLab: SIMD3(0.76, 0.0, 0.0)
        )
        let splitReference = makeThreeZoneImage(
            shadowLab: SIMD3(0.28, -0.045, -0.030), // teal shadows
            midLab: SIMD3(0.50, 0.0, 0.0),         // neutral midtones
            highLab: SIMD3(0.76, 0.035, 0.065)     // warm golden highlights
        )

        let splitLayer = try await matcher.match(
            targetImage: neutralTarget,
            referenceImage: splitReference,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        let zones = try #require(splitLayer.parameters.splitToneZones)
        // Shadow zone targets teal (negative a & b); highlight zone targets warm (positive a & b).
        #expect(zones.shadows.meanRefAB[0] < -0.025 && zones.shadows.meanRefAB[1] < -0.015,
                "Expected teal shadow zone meanRefAB, got \(zones.shadows.meanRefAB)")
        #expect(zones.highlights.meanRefAB[0] > 0.02 && zones.highlights.meanRefAB[1] > 0.04,
                "Expected warm highlight zone meanRefAB, got \(zones.highlights.meanRefAB)")

        // Render with 3-zone split-toning vs single-zone global fallback (splitToneZones = nil).
        var splitGrade = Grade(); splitGrade.autoMode = .off; splitGrade.shotMatch = splitLayer
        var globalOnlyLayer = splitLayer
        globalOnlyLayer.parameters.splitToneZones = nil
        var globalGrade = Grade(); globalGrade.autoMode = .off; globalGrade.shotMatch = globalOnlyLayer

        let refPixels = renderRec709Pixels(splitReference, engine: engine)
        let splitOutPixels = renderRec709Pixels(engine.render(neutralTarget, with: splitGrade), engine: engine)
        let globalOutPixels = renderRec709Pixels(engine.render(neutralTarget, with: globalGrade), engine: engine)

        let splitDE = meanOklabDeltaE(splitOutPixels, refPixels)
        let globalDE = meanOklabDeltaE(globalOutPixels, refPixels)
        #expect(splitDE < 0.015, "3-zone split-tone match should hit < 0.015 ΔE, got \(splitDE)")
        #expect(splitDE < globalDE * 0.35, "3-zone split-tone (\(splitDE)) must beat global-only MKL (\(globalDE))")

        // Verify per-band chroma direction on rendered pixels.
        let shadowPixelLab = ShotMatchOklab.linearToOklab(ColourReference.linear(splitOutPixels[(height / 6) * width + width / 2]))
        let midPixelLab = ShotMatchOklab.linearToOklab(ColourReference.linear(splitOutPixels[(height / 2) * width + width / 2]))
        let highPixelLab = ShotMatchOklab.linearToOklab(ColourReference.linear(splitOutPixels[(height * 5 / 6) * width + width / 2]))
        #expect(shadowPixelLab.y < -0.025 && shadowPixelLab.z < -0.015, "Rendered shadows must be teal: \(shadowPixelLab)")
        #expect(hypot(midPixelLab.y, midPixelLab.z) < 0.015, "Rendered midtones must stay neutral: \(midPixelLab)")
        #expect(highPixelLab.y > 0.02 && highPixelLab.z > 0.04, "Rendered highlights must be warm: \(highPixelLab)")

        // 3. Sparse-zone safety on a flat midtone image (shadows & highlights have 0 pixels -> no invented color casts).
        let flatMidtone = makeSolidRec709Image(encoded: ColourReference.display(SIMD3(0.18, 0.18, 0.18)), width: width, height: height)
        let flatMatch = try await matcher.match(
            targetImage: flatMidtone,
            referenceImage: flatMidtone,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        let flatZones = try #require(flatMatch.parameters.splitToneZones)
        for z in [flatZones.shadows, flatZones.midtones, flatZones.highlights] {
            #expect(abs(z.meanSrcAB[0] - z.meanRefAB[0]) < 1e-4 && abs(z.meanSrcAB[1] - z.meanRefAB[1]) < 1e-4)
            #expect(ShotMatchMatrix2x2(m00: z.mklMatrix[0], m01: z.mklMatrix[1], m10: z.mklMatrix[2], m11: z.mklMatrix[3])
                .frobeniusNormFromIdentity < 1e-4)
        }
        // Also verify flat midtone target matched to a split-toned reference does NOT invent casts in its neutral midtone.
        let flatToSplit = try await matcher.match(
            targetImage: flatMidtone,
            referenceImage: splitReference,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        var gFlatToSplit = Grade(); gFlatToSplit.autoMode = .off; gFlatToSplit.shotMatch = flatToSplit
        let flatOut = renderRec709Pixels(engine.render(flatMidtone, with: gFlatToSplit), engine: engine)
        let flatOutLab = ShotMatchOklab.linearToOklab(ColourReference.linear(flatOut[flatOut.count / 2]))
        #expect(hypot(flatOutLab.y, flatOutLab.z) < 0.02,
                "Flat midtone target matched to split-toned reference with neutral midtones must stay neutral: \(flatOutLab)")

        // 4. GPU vs CPU parity with explicit 3-zone `splitToneZones`.
        let customZones = ShotMatchSplitToneZones(
            shadows: .init(mklMatrix: [1.15, -0.05, -0.05, 0.90], meanSrcAB: [0.01, 0.0], meanRefAB: [-0.04, -0.03]),
            midtones: .init(mklMatrix: [0.95, 0.04, 0.04, 1.08], meanSrcAB: [0.0, 0.01], meanRefAB: [0.01, -0.01]),
            highlights: .init(mklMatrix: [1.10, 0.06, 0.06, 1.05], meanSrcAB: [-0.01, 0.0], meanRefAB: [0.04, 0.05])
        )
        let customZoneLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.2, warmth: -0.15, tint: 0.1, splitToneZones: customZones),
            options: ShotMatchOptions(strength: 0.9, toneStrength: 0.85, colorStrength: 0.95, skinAware: true, skinProtection: 0.65)
        )
        let zoneTestLinear: [SIMD3<Float>] = [
            SIMD3(0.02, 0.025, 0.03), // shadows (wS ~ 1)
            SIMD3(0.07, 0.06, 0.05),  // shadow/mid transition
            SIMD3(0.18, 0.19, 0.17),  // midtones (wM = 1)
            SIMD3(0.48, 0.25, 0.16),  // skin in mid/high transition
            SIMD3(0.60, 0.58, 0.55),  // highlights (wH ~ 1)
        ]
        var zoneFloats = [Float](repeating: 0, count: zoneTestLinear.count * 4)
        for (i, lin) in zoneTestLinear.enumerated() {
            let enc = ColourReference.display(lin)
            zoneFloats[i * 4] = enc.x
            zoneFloats[i * 4 + 1] = enc.y
            zoneFloats[i * 4 + 2] = enc.z
            zoneFloats[i * 4 + 3] = 1.0
        }
        let zoneStrip = makeCIImageFromRec709Floats(zoneFloats, width: zoneTestLinear.count, height: 1)
        let gpuZonePixels = renderRec709Pixels(engine.applyShotMatch(zoneStrip, layer: customZoneLayer), engine: engine)
        for (i, lin) in zoneTestLinear.enumerated() {
            let cpuZone = ShotMatchKernel.applyCPU(ColourReference.display(lin), layer: customZoneLayer)
            let diff = simd_reduce_max(simd_abs(cpuZone - gpuZonePixels[i]))
            #expect(diff < 0.005, "3-zone GPU vs CPU mismatch at \(i): cpu=\(cpuZone) gpu=\(gpuZonePixels[i])")
        }

        // 5. Codable backward compatibility: nil `splitToneZones` is omitted from JSON; non-nil round-trips cleanly.
        let legacyLayer = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.3, mklMatrix: [1.1, 0, 0, 0.9], meanSrcAB: [0.01, 0], meanRefAB: [-0.01, 0.02])
        )
        let legacyData = try JSONEncoder().encode(legacyLayer)
        let legacyObj = try #require(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        let legacyParamsObj = try #require(legacyObj["parameters"] as? [String: Any])
        #expect(legacyParamsObj["splitToneZones"] == nil, "nil splitToneZones must be omitted from JSON")
        let decodedLegacy = try ShotMatchAutomation.decodeValidatedLayer(from: legacyData)
        #expect(decodedLegacy == legacyLayer && decodedLegacy.parameters.splitToneZones == nil)

        let zoneData = try JSONEncoder().encode(customZoneLayer)
        let decodedZone = try ShotMatchAutomation.decodeValidatedLayer(from: zoneData)
        #expect(decodedZone == customZoneLayer && decodedZone.parameters.splitToneZones == customZones)
    }

    @Test func widenedWhiteBalanceSolverHandlesTungstenDaylightShifts() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // 1. Direct round-trip of widened WB basis beyond |1.0| (warmth = ±1.65, tint = ±1.45) with zero NaN/cross-coupling.
        let neutral = SIMD3<Double>(0.36, 0.36, 0.36)
        for targetW in [-1.85, -1.5, 1.5, 1.85] {
            let gains = ShotMatchParameters.whiteBalanceGains(warmth: targetW, tint: 0.0)
            let shifted = SIMD3<Double>(neutral.x * Double(gains.x), neutral.y * Double(gains.y), neutral.z * Double(gains.z))
            let solved = ShotMatchOklab.solveWhiteBalance(sourceRGB: neutral, referenceRGB: shifted)
            #expect(solved.warmth.isFinite && solved.tint.isFinite)
            #expect(abs(solved.warmth - targetW) < 0.05, "Expected warmth ~\(targetW), got \(solved.warmth)")
            #expect(abs(solved.tint) < 0.02, "Expected near-zero tint cross-coupling at w=\(targetW), got \(solved.tint)")
        }

        // 2. Strong 2800K tungsten <-> 6500K daylight shift exceeds |1.0| cleanly in both directions.
        //    2800K Planckian chromaticity in linear Rec.709 (normalized to D65 Y=1): ~ (1.58, 0.88, 0.32).
        let tungsten2800K = SIMD3<Double>(1.58, 0.88, 0.32)
        let daylight6500K = SIMD3<Double>(1.0, 1.0, 1.0)
        let tungstenToDaylight = ShotMatchOklab.solveWhiteBalance(sourceRGB: tungsten2800K, referenceRGB: daylight6500K)
        let daylightToTungsten = ShotMatchOklab.solveWhiteBalance(sourceRGB: daylight6500K, referenceRGB: tungsten2800K)
        #expect(tungstenToDaylight.warmth < -1.2 && tungstenToDaylight.warmth >= -2.0,
                "Expected tungsten->daylight warmth < -1.2, got \(tungstenToDaylight.warmth)")
        #expect(daylightToTungsten.warmth > 1.2 && daylightToTungsten.warmth <= 2.0,
                "Expected daylight->tungsten warmth > 1.2, got \(daylightToTungsten.warmth)")
        #expect(tungstenToDaylight.tint.isFinite && daylightToTungsten.tint.isFinite)

        // 3. Full image match with strong tungsten cast solves baseline warmth < -1.1 and recovers neutral cleanly.
        let reference = makeRichColorImage(width: 64, height: 36)
        let strongWarmGains = ShotMatchParameters.whiteBalanceGains(warmth: 1.65, tint: 0.0)
        let refPixels = renderRec709Pixels(reference, engine: engine)
        var castFloats = [Float](repeating: 0, count: refPixels.count * 4)
        for (i, enc) in refPixels.enumerated() {
            let lin = ColourReference.linear(enc) * strongWarmGains
            let out = ColourReference.display(simd_clamp(lin, .zero, .one))
            castFloats[i * 4] = out.x
            castFloats[i * 4 + 1] = out.y
            castFloats[i * 4 + 2] = out.z
            castFloats[i * 4 + 3] = 1.0
        }
        let tungstenTarget = makeCIImageFromRec709Floats(castFloats, width: 64, height: 36)
        let layer = try await matcher.match(
            targetImage: tungstenTarget,
            referenceImage: reference,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(layer.parameters.warmth < -1.1,
                "Widened WB solver must exceed -1.0 on strong tungsten shift, got \(layer.parameters.warmth)")
        var grade = Grade(); grade.autoMode = .off; grade.shotMatch = layer
        let beforeDE = meanOklabDeltaE(renderRec709Pixels(tungstenTarget, engine: engine), refPixels)
        let afterDE = meanOklabDeltaE(renderRec709Pixels(engine.render(tungstenTarget, with: grade), engine: engine), refPixels)
        #expect(afterDE < beforeDE * 0.25 && afterDE < 0.035,
                "Expected strong tungsten recovery: after=\(afterDE) before=\(beforeDE)")

        // 4. Fine-tune delta spans full baseline (-2.0) to effective (+2.0) => warmthDelta == +4.0.
        var wideParams = ShotMatchParameters(warmth: -2.0, tint: 2.0)
        wideParams.effectiveWarmth = 2.0
        wideParams.effectiveTint = -2.0
        #expect(abs(wideParams.warmthDelta - 4.0) < 1e-9)
        #expect(abs(wideParams.tintDelta - (-4.0)) < 1e-9)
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
        background: SIMD3<Float>,
        neutralStrip: SIMD3<Float>? = nil
    ) -> CIImage {
        var floats = [Float](repeating: 0, count: width * height * 4)
        let cx = Float(width) * 0.5
        let cy = Float(height) * 0.5
        let rx = Float(width) * 0.18
        let ry = Float(height) * 0.28
        let stripWidth = neutralStrip != nil ? max(4, width / 8) : 0
        for y in 0..<height {
            for x in 0..<width {
                let dx = (Float(x) - cx) / rx
                let dy = (Float(y) - cy) / ry
                let isSkin = (dx * dx + dy * dy) <= 1.0
                let shade: Float = 0.90 + 0.18 * (Float(x) / Float(max(1, width - 1)))
                let base: SIMD3<Float> = if isSkin {
                    skin
                } else if x < stripWidth, let neutralStrip {
                    neutralStrip
                } else {
                    background
                }
                let lin = base * shade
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

    @Test func mixedHDRTargetToSDRReferenceAndPostSceneOnlyHDRParity() async throws {
        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)
        let width = 64
        let height = 36
        let palette: [SIMD3<Float>] = [
            SIMD3(0.08, 0.08, 0.08), SIMD3(0.20, 0.20, 0.20), SIMD3(0.45, 0.45, 0.45), SIMD3(2.80, 2.70, 2.50),
            SIMD3(0.44, 0.16, 0.14), SIMD3(0.16, 0.42, 0.20), SIMD3(0.14, 0.24, 0.48), SIMD3(0.46, 0.36, 0.14),
        ]
        var floats = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = y < height / 2 ? 0 : 1
            for x in 0..<width {
                let col = min(3, x * 4 / width)
                let enc = ShotMatchKernel.encodeHDR(palette[row * 4 + col] * 0.75)
                let idx = (y * width + x) * 4
                floats[idx] = enc.x
                floats[idx + 1] = enc.y
                floats[idx + 2] = enc.z
                floats[idx + 3] = 1.0
            }
        }
        let hdrTarget = makeCIImageFromRec709Floats(floats, width: width, height: height)
        let sdrRef = makeRichColorImage(width: width, height: height)

        // 1. Mixed HDR target -> SDR reference must solve finite parameters and preserve extended HDR highlights.
        let layer = try await matcher.match(
            targetImage: hdrTarget,
            targetIsHDR: true,
            referenceImage: sdrRef,
            referenceIsHDR: false,
            options: ShotMatchOptions(skinAware: false),
            allowVision: false
        )
        #expect(layer.parameters.exposureEV.isFinite && abs(layer.parameters.exposureEV) <= 3.0)
        #expect(layer.parameters.warmth.isFinite && layer.parameters.tint.isFinite)

        let matchedHDR = engine.applyShotMatch(hdrTarget, layer: layer, postSceneOnly: false, sourceIsHDR: true)
        let matchedPixels = renderRec709Pixels(matchedHDR, engine: engine)
        let hiIdx = (height / 4) * width + (width * 7 / 8)
        let hiLin = HDRToneMapping.extendedLinear(working: matchedPixels[hiIdx], sourceIsHDR: true)
        #expect(hiLin.x > 1.2, "Mixed HDR-target to SDR-reference match must preserve extended HDR highlight, got \(hiLin)")

        // 2. postSceneOnly: true with sourceIsHDR: true must decode/re-encode via HDRToneMapping.extendedLinear
        //    and match CPU reference without clipping highlights > 1.0 linear.
        let postParams = ShotMatchParameters(
            exposureEV: 1.5, // ignored in postSceneOnly
            warmth: 0.25,    // ignored in postSceneOnly
            tint: -0.20,     // ignored in postSceneOnly
            contrast: 0.12,
            toneCurveL: [0.0, 0.14, 0.30, 0.52, 0.72, 0.88, 1.0],
            mklMatrix: [1.08, 0.02, 0.02, 0.96]
        )
        let postLayer = ShotMatchLayer(
            parameters: postParams,
            options: ShotMatchOptions(strength: 1.0, skinAware: false)
        )
        let gpuPostHDR = renderRec709Pixels(
            engine.applyShotMatch(hdrTarget, layer: postLayer, postSceneOnly: true, sourceIsHDR: true),
            engine: engine
        )
        let gpuPostSDR = renderRec709Pixels(
            engine.applyShotMatch(hdrTarget, layer: postLayer, postSceneOnly: true, sourceIsHDR: false),
            engine: engine
        )
        let rawPixels = renderRec709Pixels(hdrTarget, engine: engine)
        let cpuPostHDR = rawPixels.map { ShotMatchKernel.applyCPU($0, layer: postLayer, postSceneOnly: true, sourceIsHDR: true) }

        let gpuVsCpuErr = meanChannelError(gpuPostHDR, cpuPostHDR)
        #expect(gpuVsCpuErr < 0.004, "postSceneOnly HDR GPU vs CPU diverged: \(gpuVsCpuErr)")
        let hdrHi = HDRToneMapping.extendedLinear(working: gpuPostHDR[hiIdx], sourceIsHDR: true)
        let sdrHi = HDRToneMapping.extendedLinear(working: gpuPostSDR[hiIdx], sourceIsHDR: true)
        #expect(hdrHi.x > 1.5 && abs(hdrHi.x - sdrHi.x) > 0.05,
                "postSceneOnly HDR should preserve extended linear highlight differently from SDR path: hdr=\(hdrHi) sdr=\(sdrHi)")
    }
}

// MARK: - Media Tier: HDR HLG/PQ Shot Match & Preview/Export Parity

@Suite("Shot Match HDR Media", .serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct ShotMatchHDRMediaTests {
    @Test func hlgShotMatchPreservesHighlightsAndMatchesPreviewWithExportAndFrameCapture() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-hdr-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = GradeEngine()
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let matcher = ShotMatcher(engine: engine, cache: cache)

        let width = 64
        let height = 36
        let refURL = dir.appending(path: "ref-hlg.mov")
        let tgtURL = dir.appending(path: "tgt-hlg.mov")

        // Generate two tiny 64x36, 6-frame (0.2s @ 30fps) HLG 10-bit HEVC clips with diffuse patches + 600-nit HDR bar.
        let refWorking = makeHDRWorkingTestFrame(width: width, height: height, evScale: 1.0, wbGain: .one)
        let tgtWorking = makeHDRWorkingTestFrame(
            width: width,
            height: height,
            evScale: Float(exp2(-0.9)),
            wbGain: ShotMatchParameters.whiteBalanceGains(warmth: 0.55, tint: -0.15)
        )
        try await writeHLGVideo(workingFrame: refWorking, to: refURL, width: width, height: height, frameCount: 6, engine: engine)
        try await writeHLGVideo(workingFrame: tgtWorking, to: tgtURL, width: width, height: height, frameCount: 6, engine: engine)

        // Confirm clips decode as HLG HDR.
        let tgtTrack = try #require(try await AVURLAsset(url: tgtURL).loadTracks(withMediaType: .video).first)
        #expect(try await VideoTransfer.of(tgtTrack) == .hlg)

        var baseGrade = Grade()
        baseGrade.autoMode = .off

        // 1. URL-based ShotMatcher solves HDR exposure & WB accurately and populates cache under statsRevision 4.
        let matchResult = try await matcher.matchWithResult(
            target: ShotMatchInput(url: tgtURL, grade: baseGrade, frameTime: 0.05),
            reference: ShotMatchInput(url: refURL, grade: baseGrade, frameTime: 0.05),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        #expect(abs(matchResult.layer.parameters.exposureEV - 0.9) < 0.2,
                "Expected HLG URL match EV ~+0.9, got \(matchResult.layer.parameters.exposureEV)")
        #expect(matchResult.layer.parameters.warmth < -0.35,
                "Expected HLG URL match cool warmth, got \(matchResult.layer.parameters.warmth)")

        var matchedGrade = baseGrade
        matchedGrade.shotMatch = matchResult.layer

        // 2. Preview (`ViewerRenderFrame(..., sourceIsHDR: true)`) matches `captureVideoFrame` and HLG export
        //    (`ProductionExport.run(..., dynamicRange: hlg)`) while preserving extended highlights > 1.0 linear!
        let timeline = try await VideoFrameTimeline.load(from: tgtURL)
        #expect(await timeline.hasHDRTransfer == true)
        let decodedSrc = try await timeline.frameWithTimestamp(at: 0.05, input: .display)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let viewerFrame = ViewerRenderFrame(
            source: decodedSrc.image,
            grade: matchedGrade,
            time: 0.05,
            bounds: bounds,
            zoom: 1,
            pan: .zero,
            usesLanczos: true,
            exportPlan: nil,
            sourceTime: decodedSrc.time,
            sourceIsHDR: true
        )
        let viewerWorking = renderRec709Pixels(viewerFrame.image(using: engine), engine: engine)
        let captured = try await engine.captureVideoFrame(from: tgtURL, at: 0.05, with: matchedGrade)
        let capturedWorking = renderRec709Pixels(captured.image, engine: engine)

        let previewVsCaptureDiff = meanChannelError(viewerWorking, capturedWorking)
        #expect(previewVsCaptureDiff < 0.002,
                "Viewer HDR preview must match captureVideoFrame: diff=\(previewVsCaptureDiff)")

        // Export HLG 10-bit HEVC via ProductionExport and re-decode the exported HLG frame.
        let exportedURL = dir.appending(path: "matched-hlg.mov")
        _ = try await ProductionExport.runVerified(
            source: tgtURL,
            grade: matchedGrade,
            destination: exportedURL,
            preset: "high-def-video",
            aspect: "keep",
            includeLocation: false,
            settings: ["dynamicRange": "hlg"]
        )
        let exportedTrack = try #require(try await AVURLAsset(url: exportedURL).loadTracks(withMediaType: .video).first)
        #expect(try await VideoTransfer.of(exportedTrack) == .hlg)
        let exportedTimeline = try await VideoFrameTimeline.load(from: exportedURL)
        let exportedFrame = try await exportedTimeline.frameWithTimestamp(at: 0.05, input: .display)
        let exportedWorking = renderRec709Pixels(exportedFrame.image, engine: engine)

        let previewVsExportDiff = meanChannelError(viewerWorking, exportedWorking)
        #expect(previewVsExportDiff < 0.02,
                "HDR preview vs HLG export must match closely: diff=\(previewVsExportDiff)")

        // Verify extended HDR highlight bar (rightmost column, top half) stays well above 1.0 linear after export!
        let highlightIdx = (height / 4) * width + (width * 7 / 8)
        let previewHighlightLin = HDRToneMapping.extendedLinear(working: viewerWorking[highlightIdx], sourceIsHDR: true)
        let exportHighlightLin = HDRToneMapping.extendedLinear(working: exportedWorking[highlightIdx], sourceIsHDR: true)
        #expect(previewHighlightLin.x > 1.8 && exportHighlightLin.x > 1.8,
                "Extended HDR highlight must survive preview & HLG export: preview=\(previewHighlightLin) export=\(exportHighlightLin)")
    }

    @Test(.enabled(if: MediaFormats.capabilities.ffmpegAvailable))
    func pqEncodedClipShotMatchPreservesHighlightsAndMatchesPreviewWithExport() async throws {
        let tools = try FFmpegTools()
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shotmatch-pq-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let width = 64
        let height = 36
        func encodePQClip(diffuseNits: Float, highlightNits: Float, to url: URL) async throws {
            // 10-bit video-range BT.2020 neutral PQ luma: left 3/4 diffuse, right 1/4 bright HDR highlight.
            func pqCode10(_ nits: Float) -> UInt16 {
                let s = HDRMath.pqSignal(nits: nits)
                return UInt16(min(940, max(64, Int((64.0 + s * 876.0).rounded()))))
            }
            let diffCode = pqCode10(diffuseNits)
            let highCode = pqCode10(highlightNits)
            var luma = Data(capacity: width * height * 2)
            for _ in 0..<height {
                for x in 0..<width {
                    var code = (x < (width * 3) / 4 ? diffCode : highCode).littleEndian
                    withUnsafeBytes(of: &code) { luma.append(contentsOf: $0) }
                }
            }
            var neutral = UInt16(512).littleEndian
            let chromaSample = withUnsafeBytes(of: &neutral) { Data($0) }
            var chroma = Data(capacity: (width / 2) * (height / 2) * 2)
            for _ in 0..<((width / 2) * (height / 2)) { chroma.append(chromaSample) }
            var raw = Data()
            for _ in 0..<4 {
                raw.append(luma)
                raw.append(chroma)
                raw.append(chroma)
            }
            let yuv = dir.appending(path: "\(url.deletingPathExtension().lastPathComponent).yuv")
            try raw.write(to: yuv)
            _ = try await FFmpegCall.run(tools.ffmpeg, arguments: [
                "-v", "error", "-nostdin", "-y", "-f", "rawvideo", "-pix_fmt", "yuv420p10le",
                "-s", "\(width)x\(height)", "-r", "25", "-i", yuv.path,
                "-vf", "setparams=range=tv:colorspace=bt2020nc:color_primaries=bt2020:color_trc=smpte2084",
                "-c:v", "libx265", "-pix_fmt", "yuv420p10le",
                "-x265-params", "lossless=1:log-level=error:range=limited:colormatrix=bt2020nc:colorprim=bt2020:transfer=smpte2084",
                "-tag:v", "hvc1", url.path,
            ], title: "encode PQ Shot Match fixture")
        }

        let refPQ = dir.appending(path: "ref-pq.mp4")
        let tgtPQ = dir.appending(path: "tgt-pq.mp4")
        try await encodePQClip(diffuseNits: 100, highlightNits: 600, to: refPQ)
        try await encodePQClip(diffuseNits: 50, highlightNits: 350, to: tgtPQ)

        let tgtTrack = try #require(try await AVURLAsset(url: tgtPQ).loadTracks(withMediaType: .video).first)
        #expect(try await VideoTransfer.of(tgtTrack) == .pq)

        let engine = GradeEngine()
        let matcher = ShotMatcher(engine: engine, cache: nil)
        var baseGrade = Grade(); baseGrade.autoMode = .off

        let layer = try await matcher.match(
            target: ShotMatchInput(url: tgtPQ, grade: baseGrade, frameTime: 0.04),
            reference: ShotMatchInput(url: refPQ, grade: baseGrade, frameTime: 0.04),
            referenceMode: .graded,
            options: ShotMatchOptions(skinAware: false)
        )
        // Target diffuse 50 nits vs ref 100 nits -> +1.0 EV shift in true extended-linear PQ space.
        #expect(abs(layer.parameters.exposureEV - 1.0) < 0.2,
                "Expected PQ match EV ~+1.0, got \(layer.parameters.exposureEV)")

        var matchedGrade = baseGrade
        matchedGrade.shotMatch = layer
        let timeline = try await VideoFrameTimeline.load(from: tgtPQ)
        let decoded = try await timeline.frameWithTimestamp(at: 0.04, input: .display)
        let viewerWorking = renderRec709Pixels(
            ViewerRenderFrame(
                source: decoded.image,
                grade: matchedGrade,
                time: 0.04,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                zoom: 1,
                pan: .zero,
                usesLanczos: true,
                exportPlan: nil,
                sourceTime: decoded.time,
                sourceIsHDR: true
            ).image(using: engine),
            engine: engine
        )
        let captured = try await engine.captureVideoFrame(from: tgtPQ, at: 0.04, with: matchedGrade)
        let capturedWorking = renderRec709Pixels(captured.image, engine: engine)
        #expect(meanChannelError(viewerWorking, capturedWorking) < 0.002)

        // Export PQ source matched to HLG 10-bit and verify preview vs export parity + preserved HDR highlight > 2.0 linear.
        let exportedURL = dir.appending(path: "pq-matched-hlg.mov")
        _ = try await ProductionExport.runVerified(
            source: tgtPQ,
            grade: matchedGrade,
            destination: exportedURL,
            preset: "high-def-video",
            aspect: "keep",
            includeLocation: false,
            settings: ["dynamicRange": "hlg"]
        )
        let exportedTimeline = try await VideoFrameTimeline.load(from: exportedURL)
        let exportedWorking = renderRec709Pixels(
            try await exportedTimeline.frameWithTimestamp(at: 0.04, input: .display).image,
            engine: engine
        )
        #expect(meanChannelError(viewerWorking, exportedWorking) < 0.02)
        let hiIdx = (height / 2) * width + (width * 7 / 8)
        let hiLin = HDRToneMapping.extendedLinear(working: exportedWorking[hiIdx], sourceIsHDR: true)
        #expect(hiLin.x > 2.0, "PQ matched highlight should stay > 2.0 linear after HLG export, got \(hiLin)")
    }

    private func makeHDRWorkingTestFrame(width: Int, height: Int, evScale: Float, wbGain: SIMD3<Float>) -> CIImage {
        let palette: [SIMD3<Float>] = [
            SIMD3(0.08, 0.08, 0.08), SIMD3(0.20, 0.20, 0.20), SIMD3(0.45, 0.45, 0.45), SIMD3(2.80, 2.70, 2.50),
            SIMD3(0.44, 0.16, 0.14), SIMD3(0.16, 0.42, 0.20), SIMD3(0.14, 0.24, 0.48), SIMD3(0.46, 0.36, 0.14),
        ]
        var floats = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = y < height / 2 ? 0 : 1
            for x in 0..<width {
                let col = min(3, x * 4 / width)
                let lin = palette[row * 4 + col] * evScale * wbGain
                let enc = ShotMatchKernel.encodeHDR(lin)
                let idx = (y * width + x) * 4
                floats[idx] = enc.x
                floats[idx + 1] = enc.y
                floats[idx + 2] = enc.z
                floats[idx + 3] = 1.0
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: width * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
    }

    private func writeHLGVideo(
        workingFrame: CIImage,
        to url: URL,
        width: Int,
        height: Int,
        frameCount: Int,
        engine: GradeEngine
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: DynamicRange.hlg.videoColorProperties,
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoAverageBitRateKey: 4_000_000,
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
        )
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let hlgSignal = HDRTransform.hlgSignal(workingFrame, sourceIsHDR: true)
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        for index in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var created: CVPixelBuffer?
            let pool = try #require(adaptor.pixelBufferPool)
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess)
            let buffer = try #require(created)
            DynamicRange.hlg.tag(buffer)
            engine.context.render(hlgSignal, to: buffer, bounds: extent, colorSpace: GradeEngine.rec709)
            let pts = CMTime(value: CMTimeValue(index), timescale: 30)
            #expect(adaptor.append(buffer, withPresentationTime: pts))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "HLG fixture write failed: \(String(describing: writer.error))")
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

    private func meanChannelError(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var sum = 0.0
        for (p, q) in zip(a, b) {
            sum += Double(abs(p.x - q.x) + abs(p.y - q.y) + abs(p.z - q.z))
        }
        return sum / Double(a.count * 3)
    }
}
