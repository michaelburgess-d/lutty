import CoreGraphics
import CoreImage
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
        let matcher = ShotMatcher(engine: engine, cache: nil)

        // Synthetic portrait: skin-hue central patch + strongly shifted cyan (target) vs magenta (reference) background.
        let skinLinear = SIMD3<Float>(0.48, 0.25, 0.16)
        let cyanLinear = SIMD3<Float>(0.06, 0.50, 0.58)
        let magentaLinear = SIMD3<Float>(0.58, 0.10, 0.46)

        let target = makePortraitPatchImage(width: 96, height: 64, skin: skinLinear, background: cyanLinear)
        let reference = makePortraitPatchImage(width: 96, height: 64, skin: skinLinear, background: magentaLinear)
        let refSkinHue = oklabHueDegrees(skinLinear)

        let unprotectedLayer = try await matcher.match(
            targetImage: target,
            referenceImage: reference,
            options: ShotMatchOptions(strength: 1.0, skinAware: false, skinProtection: 0.0),
            allowVision: false
        )
        let protectedLayer = try await matcher.match(
            targetImage: target,
            referenceImage: reference,
            options: ShotMatchOptions(strength: 1.0, skinAware: true, skinProtection: 0.85),
            allowVision: false
        )

        var gUnprot = Grade(); gUnprot.autoMode = .off; gUnprot.shotMatch = unprotectedLayer
        var gProt = Grade(); gProt.autoMode = .off; gProt.shotMatch = protectedLayer

        let unprotCenter = centerPatchMeanLinear(engine.render(target, with: gUnprot), width: 96, height: 64, engine: engine)
        let protCenter = centerPatchMeanLinear(engine.render(target, with: gProt), width: 96, height: 64, engine: engine)

        let driftUnprotected = angularDifferenceDegrees(oklabHueDegrees(unprotCenter), refSkinHue)
        let driftProtected = angularDifferenceDegrees(oklabHueDegrees(protCenter), refSkinHue)

        #expect(driftProtected < 4.0, "Expected skin-aware hue drift < 4°, got \(driftProtected)°")
        #expect(driftUnprotected > 12.0, "Expected unprotected hue drift > 12°, got \(driftUnprotected)°")

        // Increasing skinProtection from 0 -> 1 on the same layer reduces hue drift monotonically.
        var layerNoProt = unprotectedLayer
        layerNoProt.options.skinAware = true
        layerNoProt.options.skinProtection = 0.0
        var layerFullProt = unprotectedLayer
        layerFullProt.options.skinAware = true
        layerFullProt.options.skinProtection = 1.0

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
        #expect(drift1 < drift0 * 0.25, "Expected skinProtection=1 to suppress drift: \(drift1)° vs \(drift0)°")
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
