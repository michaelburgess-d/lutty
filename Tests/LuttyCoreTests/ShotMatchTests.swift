import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
import VideoToolbox
import simd
@testable import LuttyCore

@Suite("Shot Match", .fastTest, .timeLimit(.minutes(2)))
struct ShotMatchTests {
    private let engine = GradeEngine()

    // MARK: - Recovering a difference

    @Test func aKnownDifferenceIsUndoneMoreStronglyAtHigherStrength() async throws {
        let reference = colourChart(width: 96, height: 64)

        // A picture matched to itself doesn't change.
        let itself = try await match(reference, to: reference).parameters
        #expect(abs(itself.exposureEV) < 0.02 && abs(itself.warmth) < 0.02 && abs(itself.tint) < 0.02)
        #expect(distanceFromIdentity(itself.mklMatrix) < 0.02)
        let unchanged = pixels(engine.render(reference, with: matched(ShotMatchLayer(parameters: itself))))
        #expect(meanDifference(unchanged, pixels(reference)) < 0.5 / 255)

        var shift = PictureAdjustments()
        shift.exposure = -1.2
        shift.warmth = 0.45
        shift.saturation = -0.3
        let target = engine.adjustPicture(reference, with: shift, includeVignette: false)
        var layer = try await match(target, to: reference)
        #expect(abs(layer.parameters.exposureEV - 1.2) <= 0.12)
        #expect(layer.parameters.warmth < -0.15)
        let differences = [0, 0.25, 0.5, 0.75, 1].map { strength in
            layer.options.strength = strength
            return colourDifference(engine.render(target, with: matched(layer)), reference)
        }
        for (weaker, stronger) in zip(differences, differences.dropFirst()) { #expect(stronger <= weaker + 1e-4) }
        #expect(differences[0] > 0.12 && differences[4] < 0.035 && differences[4] < differences[0] * 0.25)

        // White balance reaches past ±1, as far as tungsten light to daylight, without moving Tint.
        let grey = SIMD3<Double>(repeating: 0.36)
        for warmth in [-1.85, -1.5, 1.5, 1.85] {
            let gains = SIMD3<Double>(ShotMatchParameters.whiteBalanceGains(warmth: warmth, tint: 0))
            let solved = ShotMatchOklab.solveWhiteBalance(sourceRGB: grey, referenceRGB: grey * gains)
            #expect(abs(solved.warmth - warmth) < 0.05 && abs(solved.tint) < 0.02)
        }
        let tungsten = SIMD3(1.58, 0.88, 0.32)
        let cooling = ShotMatchOklab.solveWhiteBalance(sourceRGB: tungsten, referenceRGB: .one).warmth
        let warming = ShotMatchOklab.solveWhiteBalance(sourceRGB: .one, referenceRGB: tungsten).warmth
        #expect((-2 ..< -1.2).contains(cooling) && warming > 1.2 && warming <= 2)
        let cast = ShotMatchParameters.whiteBalanceGains(warmth: 1.65, tint: 0)
        let warmTarget = colourChart(gains: cast), chart = colourChart()
        let correction = try await match(warmTarget, to: chart)
        #expect(correction.parameters.warmth < -1.1)
        let corrected = colourDifference(engine.render(warmTarget, with: matched(correction)), chart)
        #expect(corrected < 0.035 && corrected < colourDifference(warmTarget, chart) * 0.25)

        // Fine-tuning can cross the whole range.
        var tuned = ShotMatchParameters(warmth: -2, tint: 2)
        tuned.effectiveWarmth = 2
        tuned.effectiveTint = -2
        #expect(abs(tuned.warmthDelta - 4) < 1e-9 && abs(tuned.tintDelta + 4) < 1e-9)
    }

    /// Log and raw shots take exposure and white balance in scene light, before the tone curve.
    @Test func logShotsAreMatchedInSceneLightOnTopOfTheirPictureControls() async throws {
        var log = Grade()
        log.input = .slog3Cine
        log.autoMode = .off
        #expect(log.rendersScene)

        // Two stops over, with highlights far above display white. Matching to middle grey keeps them apart.
        let bright = slog3Picture { x, y in SIMD3(repeating: x < 32 ? 0.72 : (y < 18 ? 2.5 : 6)) }
        let itself = try await match(bright, log, to: bright, log).parameters
        #expect(abs(itself.exposureEV) < 0.25 && abs(itself.warmth) < 0.05 && abs(itself.tint) < 0.05)
        var recovered = log
        recovered.shotMatch = try await match(bright, log, to: picture { _, _ in SIMD3(repeating: 0.18) })
        #expect(try #require(recovered.shotMatch).parameters.exposureEV < -1)
        func levels(_ grade: Grade) -> (mid: Float, high: Float, highest: Float) {
            let rendered = pixels(engine.render(bright, with: grade))
            return (rendered[18 * 64 + 16].x, rendered[9 * 64 + 48].x, rendered[27 * 64 + 48].x)
        }
        let separated = levels(recovered)
        #expect(separated.highest > separated.high + 0.03)
        // Raising exposure rolls off instead of clipping.
        var raised = log
        raised.shotMatch = ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 2), options: plain)
        let rolled = levels(raised)
        #expect(rolled.mid < 0.99 && rolled.highest <= 1.001 && rolled.highest > rolled.mid)

        // Picture settings already on the shot aren't counted twice.
        let ramp = slog3Picture { x, y in
            let light = 0.05 + 0.45 * Float(x) / 63 + 0.15 * Float(y) / 35
            return SIMD3(light * 1.08, light, light * 0.92)
        }
        var graded = log
        graded.picture.exposure = 1.15
        graded.picture.contrast = 0.4
        graded.picture.warmth = 0.25
        graded.picture.highlights = -0.35
        graded.picture.shadows = 0.25
        let alreadyGraded = try await match(ramp, graded, to: ramp, graded).parameters
        #expect(abs(alreadyGraded.exposureEV) < 0.12 && abs(alreadyGraded.warmth) < 0.1 && abs(alreadyGraded.tint) < 0.1)
        var dark = log
        dark.picture.exposure = -1.2
        dark.picture.contrast = 0.35
        let reference = engine.render(ramp, with: log)
        let before = colourDifference(engine.render(ramp, with: dark), reference)
        dark.shotMatch = try await match(ramp, dark, to: reference)
        #expect((0.7...1.7).contains(try #require(dark.shotMatch).parameters.exposureEV))
        let after = colourDifference(engine.render(ramp, with: dark), reference)
        #expect(after < before * 0.25 && after < 0.03)
    }

    @Test func hdrShotsKeepTheirHighlightsAndSplitTonesAreMatchedByZone() async throws {
        // An HDR shot 1.1 stops under and warm. The 600-nit patch is in the top right corner.
        let reference = hdrPatches()
        let target = hdrPatches(gains: ShotMatchParameters.whiteBalanceGains(warmth: 0.65, tint: -0.25) * Float(exp2(-1.1)))
        let layer = try await match(target, to: reference, targetIsHDR: true, referenceIsHDR: true)
        #expect(abs(layer.parameters.exposureEV - 1.1) < 0.15 && layer.parameters.warmth < -0.45)
        let rendered = engine.render(target, with: matched(layer), sourceIsHDR: true)
        let after = colourDifference(rendered, reference, hdr: true)
        #expect(after < 0.05 && after < colourDifference(target, reference, hdr: true) * 0.25)
        #expect(highlight(pixels(rendered)) > 1.8)

        // Matched to an SDR picture it stays HDR.
        let toSDR = try await match(hdrPatches(gains: SIMD3(repeating: 0.75)), to: colourChart(), targetIsHDR: true)
        #expect(abs(toSDR.parameters.exposureEV) <= 3)
        let stillHDR = engine.applyShotMatch(hdrPatches(gains: SIMD3(repeating: 0.75)), layer: toSDR, sourceIsHDR: true)
        #expect(highlight(pixels(stillHDR)) > 1.2)

        // The zones share out every lightness exactly.
        for step in 0...150 {
            let zones = ShotMatchSplitToneZones.zoneWeights(lightness: Double(step) / 100)
            #expect(min(zones.shadows, zones.midtones, zones.highlights) >= 0)
            #expect(abs(zones.shadows + zones.midtones + zones.highlights - 1) < 1e-12)
        }
        // Dark, middle and light bands, each with a little colour variation.
        func bands(_ shadows: SIMD2<Double>, _ highlights: SIMD2<Double>) -> CIImage {
            picture { x, y in
                let band = [(0.28, shadows), (0.5, .zero), (0.76, highlights)][min(2, y / 12)]
                let across = Double(x) / 63 - 0.5
                let light = ShotMatchOklab.oklabToLinear(SIMD3(band.0 + 0.02 * across, band.1.x + 0.015 * across,
                                                               band.1.y - 0.015 * across))
                return SIMD3<Float>(light)
            }
        }
        let neutral = bands(.zero, .zero)
        let tealAndGold = bands(SIMD2(-0.045, -0.03), SIMD2(0.035, 0.065))
        let split = try await match(neutral, to: tealAndGold)
        let zones = try #require(split.parameters.splitToneZones)
        #expect(zones.shadows.meanRefAB[0] < -0.025 && zones.shadows.meanRefAB[1] < -0.015)
        #expect(zones.highlights.meanRefAB[0] > 0.02 && zones.highlights.meanRefAB[1] > 0.04)
        let output = engine.render(neutral, with: matched(split))
        var single = split
        single.parameters.splitToneZones = nil
        let byZone = colourDifference(output, tealAndGold)
        #expect(byZone < 0.015)
        #expect(byZone < colourDifference(engine.render(neutral, with: matched(single)), tealAndGold) * 0.35)
        let tones = [6, 18, 30].map { oklab(pixels(output)[$0 * 64 + 32]) }
        #expect(tones[0].y < -0.025 && tones[0].z < -0.015)
        #expect(hypot(tones[1].y, tones[1].z) < 0.015)
        #expect(tones[2].y > 0.02 && tones[2].z > 0.04)

        // A zone the picture has no pixels in invents no colour.
        let flat = picture { _, _ in SIMD3(repeating: 0.18) }
        let empty = try #require(try await match(flat, to: flat).parameters.splitToneZones)
        for zone in [empty.shadows, empty.midtones, empty.highlights] {
            #expect(zip(zone.meanSrcAB, zone.meanRefAB).allSatisfy { abs($0 - $1) < 1e-4 })
            #expect(distanceFromIdentity(zone.mklMatrix) < 1e-4)
        }
        let flatToSplit = try await match(flat, to: tealAndGold)
        let stillGrey = oklab(engine.readPixel(engine.render(flat, with: matched(flatToSplit)), x: 32, y: 18))
        #expect(hypot(stillGrey.y, stillGrey.z) < 0.02)
    }

    // MARK: - Skin

    @Test func skinKeepsItsHueAndNeutralsStayNeutralAcrossComplexions() async throws {
        let light = SIMD3<Float>(0.48, 0.25, 0.16), fair = SIMD3<Float>(0.58, 0.38, 0.28)
        let dark = SIMD3<Float>(0.11, 0.055, 0.032), darkest = SIMD3<Float>(0.025, 0.012, 0.007)
        let grey = SIMD3<Float>(repeating: 0.36)
        let cyan = SIMD3<Float>(0.06, 0.5, 0.58), magenta = SIMD3<Float>(0.58, 0.1, 0.46)
        func options(protection: Double) -> ShotMatchOptions {
            ShotMatchOptions(strength: 1, skinAware: protection > 0, skinProtection: protection)
        }
        // Matches portraits as if a face had been found in each.
        func matchFaces(_ target: CIImage, to reference: CIImage, protection: Double) -> ShotMatchLayer {
            func samples(_ image: CIImage) -> [ShotMatchSample] {
                let linear = pixels(image).map(ColourReference.linear)
                return zip(linear, VisionSkinMasker.oklabSkinPriorMask(linearPixels: linear))
                    .map { ShotMatchSample(rgb: $0, skinWeight: $1) }
            }
            return ShotMatchLayer(
                parameters: ShotMatcher.solve(targetSamples: samples(target), referenceSamples: samples(reference),
                                              targetFacesDetected: 1, referenceFacesDetected: 1,
                                              options: options(protection: protection)),
                options: options(protection: protection))
        }
        func skinDrift(_ image: CIImage, _ layer: ShotMatchLayer, from skin: SIMD3<Float>) -> Float {
            let face = CGRect(x: 40, y: 27, width: 16, height: 10)
            let rendered = engine.readPixels(engine.render(image, with: matched(layer)), in: face)
                .map { ColourReference.linear(SIMD3($0.x, $0.y, $0.z)) }
            return hueDistance(hue(rendered.reduce(.zero, +) / Float(rendered.count)), hue(skin))
        }

        // The background turns from cyan to magenta, and the skin doesn't follow it.
        let onCyan = portrait(light, on: cyan, beside: grey), onMagenta = portrait(light, on: magenta, beside: grey)
        #expect(skinDrift(onCyan, matchFaces(onCyan, to: onMagenta, protection: 0), from: light) > 12)
        #expect(skinDrift(onCyan, matchFaces(onCyan, to: onMagenta, protection: 0.85), from: light) < 4)
        // Protection also works where no face was found.
        let turn = ShotMatchParameters(mklMatrix: [1, 0.35, -0.35, 1], meanSrcAB: [0, 0], meanRefAB: [-0.04, 0.03], skinWeight: 0)
        let unprotected = ShotMatchLayer(parameters: turn, options: ShotMatchOptions(strength: 1, skinAware: true, skinProtection: 0))
        let drift = skinDrift(onCyan, unprotected, from: light)
        #expect(drift > 10)
        #expect(skinDrift(onCyan, ShotMatchLayer(parameters: turn, options: options(protection: 1)), from: light) < drift * 0.25)
        // Warmth still moves protected skin as much as any other colour.
        func warmed(protection: Double) -> SIMD3<Float> {
            ColourReference.linear(ShotMatchKernel.applyCPU(ColourReference.display(light), layer: ShotMatchLayer(
                parameters: ShotMatchParameters(warmth: 0.6, skinWeight: 0), options: options(protection: protection))))
        }
        #expect(largestDifference(warmed(protection: 1), warmed(protection: 0)) < 1e-4)
        #expect(largestDifference(warmed(protection: 1), light) > 0.02)

        // Dark skin counts as skin, also in shade, and is protected like light skin.
        for skin in [dark, darkest, SIMD3<Float>(0.01, 0.005, 0.003)] {
            #expect(VisionSkinMasker.skinHuePrior(linearRGB: skin) > 0.75)
        }
        let rotation = ShotMatchParameters(mklMatrix: [1, 0.4, -0.4, 1], meanSrcAB: [0, 0], meanRefAB: [-0.03, 0.03])
        func rotated(protection: Double) -> Float {
            let layer = ShotMatchLayer(parameters: rotation, options: options(protection: protection))
            return hueDistance(hue(ColourReference.linear(kernelRow([ColourReference.display(darkest)], layer)[0])), hue(darkest))
        }
        #expect(rotated(protection: 0.9) < rotated(protection: 0) * 0.4)

        // A cool cast on a portrait is corrected.
        let cool = SIMD3<Float>(0.78, 1, 1.24)
        let castPortrait = portrait(light * cool, on: SIMD3(0.1, 0.46, 0.52) * cool, beside: grey * cool)
        let correction = matchFaces(castPortrait, to: portrait(light, on: SIMD3(0.52, 0.14, 0.42), beside: grey), protection: 0.85)
        #expect(correction.parameters.warmth > 0.35)
        #expect(skinDrift(castPortrait, correction, from: light) < 6)

        // Two people of different complexion in the same light: the difference is theirs, not the light's.
        let darkPortrait = portrait(dark, on: grey, beside: grey)
        let across = matchFaces(darkPortrait, to: portrait(fair, on: grey, beside: grey), protection: 0.65)
        #expect(abs(across.parameters.warmth) < 0.05 && abs(across.parameters.tint) < 0.05)
        let background = oklab(engine.readPixel(engine.render(darkPortrait, with: matched(across)), x: 2, y: 2))
        #expect(hypot(background.y, background.z) < 0.02)

        // Orange wood without a face is neither taken for the light's colour nor protected as skin.
        func room(_ wood: SIMD3<Float>) -> CIImage { picture { x, _ in x < 16 ? SIMD3(repeating: 0.35) : wood } }
        let target = room(SIMD3(0.46, 0.26, 0.08)), reference = room(SIMD3(0.56, 0.18, 0.08))
        let wood = try await ShotMatcher(engine: engine, cache: nil).match(targetImage: target, referenceImage: reference)
        #expect(!wood.options.skinAware)
        #expect(abs(wood.parameters.warmth) < 0.08 && abs(wood.parameters.tint) < 0.08)
        #expect(colourDifference(engine.render(target, with: matched(wood)), reference) < colourDifference(target, reference) * 0.4)
    }

    // MARK: - Which match applies

    @Test func aShotsOwnMatchReplacesTheClipsAndOffOrZeroChangesNothing() {
        let image = colourChart()
        func exposure(_ stops: Double, enabled: Bool = true) -> ShotMatchLayer {
            ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: stops),
                           options: ShotMatchOptions(strength: 1, skinAware: false, enabled: enabled))
        }
        let inheriting = UUID(), own = UUID(), off = UUID()
        var grade = matched(exposure(1))
        grade.shotGrades.setShotMatch(exposure(-1), for: own)
        grade.shotGrades.setShotMatch(exposure(1, enabled: false), for: off)
        #expect(grade.effectiveShotMatch(for: nil) == exposure(1) && grade.effectiveShotMatch(for: inheriting) == exposure(1))
        #expect(grade.effectiveShotMatch(for: own) == exposure(-1) && grade.effectiveShotMatch(for: off) == exposure(1, enabled: false))
        let ungraded = luma(engine.render(image, with: matched(nil)))
        #expect(luma(engine.render(image, with: grade, pictureOwner: inheriting)) > ungraded * 1.4)
        #expect(luma(engine.render(image, with: grade, pictureOwner: own)) < ungraded * 0.7)
        let resolved = grade.resolvingShotPicture(for: own)
        #expect(resolved.shotMatch == exposure(-1) && resolved.shotGrades.isEmpty)

        // Off and strength 0 leave every pixel exactly as it was.
        let strong = ShotMatchParameters(exposureEV: 1.5, warmth: -0.6, tint: 0.4, contrast: 0.3, mklMatrix: [1.3, 0.1, 0.1, 0.8],
                                         meanSrcAB: [0.02, -0.01], meanRefAB: [-0.02, 0.03])
        let original = pixels(engine.render(image, with: matched(nil)))
        #expect(pixels(engine.render(image, with: grade, pictureOwner: off)) == original)
        #expect(pixels(engine.render(image, with: matched(ShotMatchLayer(parameters: strong)))) != original)
        for options in [ShotMatchOptions(strength: 0, enabled: true), ShotMatchOptions(strength: 1, enabled: false)] {
            let layer = ShotMatchLayer(parameters: strong, options: options)
            #expect(layer.isIdentity)
            #expect(pixels(engine.render(image, with: matched(layer))) == original)
        }
    }

    // MARK: - Reusing measurements

    /// The same hash marks a match out of date and keys the measurement cache, so a miss here matches the wrong picture.
    @Test func editingTheReferenceMakesAMatchOutOfDateAndMeasuresAgain() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-match") { folder in
            let referenceURL = folder.appending(path: "reference.png"), targetURL = folder.appending(path: "target.png")
            var shift = PictureAdjustments()
            shift.exposure = -0.8
            shift.warmth = 0.3
            for (url, image) in [(referenceURL, colourChart()),
                                 (targetURL, engine.adjustPicture(colourChart(), with: shift, includeVignette: false))] {
                try engine.context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            }
            let styleURL = folder.appending(path: "style.cube")
            func writeStyle(white: String) throws {
                try Data("LUT_1D_SIZE 2\n0 0 0\n\(white)\n".utf8).write(to: styleURL)
            }
            try writeStyle(white: "1 0.9 0.8")

            let cache = AnalysisCache(directory: folder.appending(path: "cache", directoryHint: .isDirectory))
            let matcher = ShotMatcher(engine: engine, cache: cache)
            func matchFiles(_ reference: Grade) async throws -> ShotMatchResult {
                try await matcher.matchWithResult(target: ShotMatchInput(url: targetURL, grade: matched(nil)),
                                                  reference: ShotMatchInput(url: referenceURL, grade: reference),
                                                  referenceMode: .graded, options: plain)
            }
            func hash(_ grade: Grade, _ url: URL, shot: UUID? = nil) -> String {
                GradeEngine.shotMatchGradeHash(for: grade, sourceURL: url, role: .reference, referenceMode: .graded, pictureOwner: shot)
            }

            // Two layers of one style, so its key appears twice.
            let style = try Cube(file: styleURL)
            var grade = Grade()
            grade.autoMode = .folderDefault
            grade.look = Cube(stock: .warm)
            grade.strength = 0.7
            grade.layerStyles[styleURL.path] = style
            grade.styleLayers = [StyleLayerDecision(name: "A", styleKey: styleURL.path, strength: 0.4),
                                 StyleLayerDecision(name: "B", styleKey: styleURL.path, strength: 0.6)]
            let first = try await matchFiles(grade)
            #expect(!first.referenceCacheHit && !first.targetCacheHit)
            let recorded = try #require(first.layer.reference.referenceGradeHash)
            #expect(hash(grade, referenceURL) == recorded)
            #expect(hash(try await engine.preparedGrade(for: referenceURL, with: grade), referenceURL) == recorded)

            // Match Light: both have the look already, so it is not matched too and then put on twice.
            var styled = matched(nil)
            styled.look = Cube(stock: .warm)
            let targets = try #require(CIImage(contentsOf: targetURL)), references = try #require(CIImage(contentsOf: referenceURL))
            var left: [ShotMatchReference.Mode: Double] = [:]
            for mode in [ShotMatchReference.Mode.light, .graded] {
                let layer = try await ShotMatcher(engine: engine, cache: nil).match(target: ShotMatchInput(url: targetURL, grade: styled),
                                                    reference: ShotMatchInput(url: referenceURL, grade: styled),
                                                    referenceMode: mode, options: plain)
                var result = styled
                result.shotMatch = layer
                left[mode] = colourDifference(engine.render(targets, with: result), engine.render(references, with: styled))
            }
            let light = try #require(left[.light]), graded = try #require(left[.graded])
            #expect(light < 0.035 && light < graded * 0.5, "\(light), \(graded)")

            // It takes the light, not the subject: a grey sea stays grey beside green grass, and is left out.
            let grass = picture { x, y in
                (x / 8 + y / 6) % 5 == 0 ? SIMD3(0.31, 0.35, 0.28) : SIMD3(0.07, 0.20, 0.05) * (0.7 + 0.6 * Float(x) / 63)
            }
            let sea = picture { x, y in SIMD3(repeating: 0.12 + 0.4 * Float(y) / 35 + 0.05 * Float(x % 4)) }
            func cast(_ layer: ShotMatchLayer) -> Float {
                pixels(engine.render(sea, with: matched(layer))).map { $0.max() - $0.min() }.max() ?? 1
            }
            for isChecked in [true, false] {
                let (layer, reason) = try await ShotMatcher(engine: engine, cache: nil).matchWithOutcome(
                    targetImage: sea, targetGrade: matched(nil), referenceImage: grass, referenceGrade: matched(nil),
                    reference: ShotMatchReference(referenceMode: .light), options: plain, allowVision: false,
                    checkSceneMismatch: isChecked)
                #expect((reason != nil) == isChecked)
                #expect(cast(layer) < 0.05, "\(cast(layer))")
                #expect(abs(layer.parameters.exposureEV) <= ShotMatchLightLimits.maxExposureEV)
            }
            #expect(cast(try await match(sea, matched(nil), to: grass)) > 0.1)

            // The limits hold on their own, and Strength can't push past them.
            let neutral = [ShotMatchSample(rgb: SIMD3(repeating: 0.2), skinWeight: 0)]
            let limited = ShotMatcher.finalizeLightMatch(
                rawExposureEV: -2, rawWarmth: 1, rawTint: 0.4, targetPostEVSamples: neutral, referenceSamples: neutral,
                checkSceneMismatch: false).parameters
            #expect(limited.exposureEV == -1.5 && limited.warmth == 0.6 && limited.tint == 0.15)
            var strong = ShotMatchLayer(reference: ShotMatchReference(referenceMode: .light), parameters: limited, options: plain)
            let atFull = strong.sceneReferredGains
            strong.options.strength = 1.5
            #expect(strong.sceneReferredGains == atFull)
            strong.reference.referenceMode = .graded
            #expect(strong.sceneReferredGains.x < atFull.x)

            // Styles loaded again after a relaunch are the same styles.
            var relaunched = grade
            relaunched.look = Cube(stock: .warm)
            let loadedAgain = try Cube(file: styleURL)
            #expect(loadedAgain.id != style.id)
            relaunched.layerStyles[styleURL.path] = loadedAgain
            #expect(hash(relaunched, referenceURL) == recorded)
            let second = try await matchFiles(relaunched)
            #expect(second.referenceCacheHit && second.targetCacheHit)
            #expect(second.layer.parameters == first.layer.parameters)

            // A style file edited on disk keeps its identity but not its measurement.
            try writeStyle(white: "0.8 0.95 1")
            let reloaded = try await style.reloaded(from: styleURL)
            #expect(reloaded.id == style.id)
            var restyled = grade
            restyled.layerStyles[styleURL.path] = reloaded
            #expect(hash(restyled, referenceURL) != recorded)
            let third = try await matchFiles(restyled)
            #expect(!third.referenceCacheHit && third.targetCacheHit)

            var brighter = grade
            brighter.picture.exposure = 0.6
            #expect(hash(brighter, referenceURL) != recorded)
            let fourth = try await matchFiles(brighter)
            #expect(!fourth.referenceCacheHit && fourth.targetCacheHit)
            #expect(fourth.layer.parameters.exposureEV > first.layer.parameters.exposureEV + 0.3)
            #expect(try cache.stats(feature: ShotMatcher.cacheFeatureID).entries == 4)

            // For a log target, a style that glows in scene light counts too.
            var log = Grade()
            log.input = .slog3Cine
            var glowing = log
            var glow = StyleLayerDecision(name: "Glow", styleKey: StockLook.warm.rawValue, strength: 0.6)
            glow.texture = StyleTexture(glow: 0.5)
            glowing.styleLayers = [glow]
            #expect(GradeEngine.shotMatchGradeHash(for: glowing, role: .target, referenceMode: nil)
                != GradeEngine.shotMatchGradeHash(for: log, role: .target, referenceMode: nil))

            // Cuts and shot grades change a clip. A shot of it depends only on its own grade.
            let clipURL = folder.appending(path: "clip.mov")
            var clip = matched(nil)
            let uncut = hash(clip, clipURL)
            let split = clip.splitTimeline(at: 0.5, sourceDuration: 1)
            let secondShot = try #require(split)
            let firstShot = try #require(clip.timeline.keptSectionIDs.first { $0 != secondShot })
            #expect(hash(clip, clipURL) != uncut)
            var other = clip
            try other.shotGrades.setPictureDelta(ShotPictureDelta(offsets: [.exposure: 0.4]), for: secondShot)
            #expect(hash(other, clipURL) != hash(clip, clipURL))
            other.shotGrades.setShotMatch(ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 0.3)), for: secondShot)
            #expect(hash(other, clipURL, shot: firstShot) == hash(clip, clipURL, shot: firstShot))
            try other.shotGrades.setPictureDelta(ShotPictureDelta(offsets: [.warmth: 0.3]), for: firstShot)
            #expect(hash(other, clipURL, shot: firstShot) != hash(clip, clipURL, shot: firstShot))

            // A clip matched to one of its own frames is measured without the match it already has.
            try await writeTestVideo(to: clipURL, frameCount: 15) { $0 == 0 ? (0, 0, 0) : (150, 140, 130) }
            var ownFrame = matched(nil)
            ownFrame.picture.warmth = 0.25
            func matchOwnFrame(_ grade: Grade) async throws -> ShotMatchLayer {
                try await matcher.match(target: ShotMatchInput(url: clipURL, grade: grade),
                                        reference: ShotMatchInput(url: clipURL, grade: grade, frameTime: 0.25),
                                        referenceMode: .graded, options: plain)
            }
            let once = try await matchOwnFrame(ownFrame)
            var alreadyMatched = ownFrame
            alreadyMatched.shotMatch = ShotMatchLayer(reference: once.reference, options: plain)
            alreadyMatched.shotMatch?.parameters = ShotMatchParameters(exposureEV: 1.4, warmth: -0.6)
            let twice = try await matchOwnFrame(alreadyMatched)
            #expect(twice.reference.referenceGradeHash == once.reference.referenceGradeHash)
            #expect(abs(twice.parameters.exposureEV - once.parameters.exposureEV) < 0.05)
            // Nor does one black frame, or one flash, change what the clip is measured as. The clip is sampled in
            // five places, at frames 1, 4, 7, 10 and 13.
            @Sendable func colour(_ frame: Int, _ odd: [Int: UInt8]) -> (UInt8, UInt8, UInt8) {
                odd[frame].map { ($0, $0, $0) } ?? (110, 100, 90)
            }
            var logGlow = log
            logGlow.autoMode = .off
            logGlow.styleLayers = [glow]
            func measured(_ name: String, _ grade: Grade, odd: [Int: UInt8]) async throws -> ShotMatchParameters {
                let url = folder.appending(path: name)
                try await writeTestVideo(to: url, frameCount: 15) { colour($0, odd) }
                return try await matcher.match(target: ShotMatchInput(url: url, grade: grade),
                                               reference: ShotMatchInput(url: referenceURL, grade: matched(nil)),
                                               referenceMode: .graded, options: plain).parameters
            }
            // Not pure black or white, which are never measured. Log keeps both nearer the middle.
            for (kind, target, dark, bright) in [("display", matched(nil), UInt8(10), UInt8(235)), ("log", logGlow, 45, 150)] {
                let blackout = [6: dark, 7: dark, 8: dark], flash = [9: bright, 10: bright, 11: bright]
                let steady = try await measured("\(kind)-steady.mov", target, odd: [:])
                for (name, odd) in [("black", blackout), ("flash", flash)] {
                    let other = try await measured("\(kind)-\(name).mov", target, odd: odd)
                    #expect(abs(other.exposureEV - steady.exposureEV) < 0.05, "\(kind) \(name)")
                    for (one, two) in zip(other.toneCurveL, steady.toneCurveL) { #expect(abs(one - two) < 0.02, "\(kind) \(name)") }
                }
            }
            // Some frames are always left. A dim shot keeps them all, and so does a shot in two halves.
            func grey(_ levels: Double...) -> [SIMD3<Double>] { levels.map { SIMD3(repeating: $0) } }
            #expect(ShotMatcher.representativeFrames(grey(0, 0, 0)) == [0, 1, 2])
            #expect(ShotMatcher.representativeFrames(grey(0, 0, 0, 0, 0.2)) == [4])
            #expect(ShotMatcher.representativeFrames(grey(0.0015, 0.0025, 0.003)) == [0, 1, 2])
            #expect(ShotMatcher.representativeFrames(grey(0.4, 0.4, 0.05, 0.05, 0.05)) == [0, 1, 2, 3, 4])
            #expect(ShotMatcher.representativeFrames(grey(0.2, 0.2, 0.2) + [SIMD3(0.8, 0.05, 0.05)]) == [0, 1, 2])

            // One imported style is the same look whether it is the base or a layer, on both shots.
            func shared(_ target: Grade, _ mode: ShotMatchReference.Mode = .graded) -> String? {
                ShotMatchReferenceDiagnostics.sharedCreativeStyleName(targetGrade: target, referenceGrade: grade, referenceMode: mode)
            }
            var based = Grade()
            based.look = try Cube(file: styleURL)
            #expect(shared(based) == style.title && shared(based, .source) == nil)
            var layered = Grade()
            layered.layerStyles[styleURL.path] = style
            layered.styleLayers = [StyleLayerDecision(name: "Mine", styleKey: styleURL.path)]
            #expect(shared(layered) == "Mine")
            #expect(ShotMatchReferenceDiagnostics.sharedCreativeStyleName(
                targetGrade: layered, referenceGrade: based, referenceMode: .graded) == "Mine")
            layered.styleLayers[0].enabled = false
            #expect(shared(layered) == nil)
            based.look = Cube(stock: .cool)
            #expect(shared(based) == nil)

            // The first frame, often black, doesn't stand for the clip.
            let sampled = try await ShotMatcher.representativeVideoSampleTimes(url: clipURL, grade: ownFrame)
            #expect((0.1..<0.45).contains(try #require(sampled.first)))
        }
    }

    // MARK: - The kernel

    @Test func theKernelEqualsItsReferenceForHDRWideColourShadowsAndZones() {
        func linear(_ light: SIMD3<Float>, _ parameters: ShotMatchParameters, strength: Double = 1) -> SIMD3<Float> {
            ColourReference.linear(kernelRow([ColourReference.display(light)], ShotMatchLayer(
                parameters: parameters, options: ShotMatchOptions(strength: strength, skinAware: false)))[0])
        }
        // Light above display white and negative wide-gamut values pass through a weak match.
        let bright = SIMD3<Float>(4, 3.2, 2.4)
        #expect(linear(bright, ShotMatchParameters(exposureEV: -1, warmth: 0.4), strength: 0.01).x > 3.85)
        #expect(linear(bright, ShotMatchParameters(warmth: 0.8)).x > 4.4)
        #expect(linear(SIMD3(-0.12, 0.55, 0.08), ShotMatchParameters(exposureEV: 0.1), strength: 0.05).x < -0.08)

        // A large colour shift tints middle grey, but not black or white.
        let tint = ShotMatchParameters(mklMatrix: [1.3, 0.2, 0.2, 1.2], meanSrcAB: [0, 0], meanRefAB: [0.18, -0.15])
        func chroma(_ grey: Float) -> Float {
            let lab = ShotMatchOklab.linearToOklab(linear(SIMD3(repeating: grey), tint))
            return hypot(lab.y, lab.z)
        }
        #expect(simd_reduce_max(simd_abs(linear(.zero, tint))) < 1e-4)
        #expect(chroma(0.18) > 0.1 && chroma(0.97) < 0.01 && chroma(1) < 1e-4)

        // Every part of the match at once, on display and wide-gamut colours, the highlights above white included.
        let everything = ShotMatchLayer(
            parameters: ShotMatchParameters(exposureEV: 0.35, warmth: -0.25, tint: 0.18, contrast: 0.28,
                                            toneCurveL: [0.02, 0.14, 0.32, 0.54, 0.74, 0.89, 0.99],
                                            mklMatrix: [1.18, -0.12, -0.12, 0.86], meanSrcAB: [0.02, -0.01], meanRefAB: [-0.03, 0.04]),
            options: ShotMatchOptions(strength: 0.85, toneStrength: 0.9, colorStrength: 0.8, skinAware: true, skinProtection: 0.75))
        let colours: [SIMD3<Float>] = [
            .zero, SIMD3(0.04, 0.04, 0.05), SIMD3(0.48, 0.25, 0.16), SIMD3(0.18, 0.45, 0.62), SIMD3(0.75, 0.65, 0.2),
            SIMD3(-0.1, 0.5, 0.06), SIMD3(2.8, 2.1, 1.4),
        ].map(ColourReference.display)
        for postSceneOnly in [false, true] {
            #expect(largestDifference(kernelRow(colours, everything, postSceneOnly: postSceneOnly, within: 0.01), colours) > 0.05)
        }
        var zoned = everything
        zoned.parameters.splitToneZones = ShotMatchSplitToneZones(
            shadows: .init(mklMatrix: [1.15, -0.05, -0.05, 0.9], meanSrcAB: [0.01, 0], meanRefAB: [-0.04, -0.03]),
            midtones: .init(mklMatrix: [0.95, 0.04, 0.04, 1.08], meanSrcAB: [0, 0.01], meanRefAB: [0.01, -0.01]),
            highlights: .init(mklMatrix: [1.1, 0.06, 0.06, 1.05], meanSrcAB: [-0.01, 0], meanRefAB: [0.04, 0.05]))
        let tones = [SIMD3<Float>(0.02, 0.025, 0.03), SIMD3(0.07, 0.06, 0.05), SIMD3(0.18, 0.19, 0.17), SIMD3(0.48, 0.25, 0.16),
                     SIMD3(0.6, 0.58, 0.55)].map(ColourReference.display)
        #expect(largestDifference(kernelRow(tones, zoned), kernelRow(tones, everything)) > 0.01)

        // HLG and PQ pictures, up to 1000 nits. Their working values survive decoding and encoding.
        let hlg: [SIMD3<Float>] = [.zero, SIMD3(0.25, 0.2, 0.15), SIMD3(repeating: 0.38), SIMD3(repeating: 0.75),
                                   SIMD3(0.92, 0.85, 0.78), .one]
        let pq: [SIMD3<Float>] = [SIMD3(repeating: 26.1), SIMD3(repeating: 203), SIMD3(600, 420, 280), SIMD3(repeating: 1000)]
            .map { SIMD3(HDRMath.pqSignal(nits: $0.x), HDRMath.pqSignal(nits: $0.y), HDRMath.pqSignal(nits: $0.z)) }
        let working = hlg.map { HDRToneMapping.workingValue(signal: $0, transfer: .hlg) }
            + pq.map { HDRToneMapping.workingValue(signal: $0, transfer: .pq) }
        #expect(largestDifference(working.map { ShotMatchKernel.encodeHDR(ShotMatchKernel.decodeHDR($0)) }, working) < 1e-4)
        let almostNothing = ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 2e-6), options: plain)
        #expect(almostNothing.isEffective)
        #expect(largestDifference(kernelRow(working, almostNothing, hdr: true, within: 1e-4), working) < 1e-4)
        let gradedHDR = kernelRow(working, everything, hdr: true)
        #expect(HDRToneMapping.extendedLinear(working: gradedHDR[8], sourceIsHDR: true).x > 2.5)
        // The pass after the scene stage also decodes HDR.
        let afterScene = kernelRow(working, everything, hdr: true, postSceneOnly: true)
        #expect(HDRToneMapping.extendedLinear(working: afterScene[8], sourceIsHDR: true).x > 1.5)
        #expect(largestDifference(afterScene, kernelRow(working, everything, postSceneOnly: true, within: 0.01)) > 0.02)
    }

    // MARK: - Preview and export

    @Test func previewEqualsExportWithClipAndPerShotMatches() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-match-export") { folder in
            func export(_ source: URL, _ grade: Grade, to name: String, preset: String) async throws -> URL {
                let destination = folder.appending(path: name)
                _ = try await ProductionExport.runVerified(source: source, grade: grade, destination: destination, preset: preset,
                                                           aspect: "keep", includeLocation: false, settings: [:])
                return destination
            }
            let still = folder.appending(path: "still.png")
            try engine.context.writePNGRepresentation(of: colourChart(), to: still, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            let grade = matched(ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 0.45, warmth: -0.3, tint: 0.12),
                                               options: ShotMatchOptions(strength: 0.9, skinAware: false)))
            func open(_ url: URL) throws -> CIImage { try engine.openStill(url, preview: false, lensCorrection: true, input: .display) }
            let preview = pixels(engine.render(try open(still), with: grade))
            let exported = pixels(try open(try await export(still, grade, to: "still.tiff", preset: "high-def-image")))
            #expect(meanDifference(preview, exported) <= 1 / 255 + 1e-3)
            #expect(meanDifference(preview, pixels(try open(still))) > 0.05)

            // Two shots of one clip, one darkened and one brightened.
            let clip = folder.appending(path: "clip.mov")
            try await writeTestVideo(to: clip, frameCount: 12) { _ in (128, 128, 128) }
            let frames = try await VideoFrameTimeline.load(from: clip)
            var cut = matched(nil)
            let split = try await cut.splitTimeline(at: 6.0 / 30, using: frames)
            let second = try #require(split).id
            let shots = try await frames.snappedSegments(for: cut.timeline).map(\.sectionID)
            #expect(shots.count == 2 && shots.last == second && !cut.timeline.changesPlayback)
            for (shot, stops) in zip(shots, [-0.9, 0.9]) {
                cut.shotGrades.setShotMatch(ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: stops), options: plain), for: shot)
            }
            let delivered = try await VideoFrameTimeline.load(from: try await export(clip, cut, to: "clip.mp4", preset: "prototype"))
            let ungraded = luma(try await frames.frameWithTimestamp(at: 2.0 / 30, input: .display).image)
            for (time, shot, brighter) in [(2.0 / 30, shots[0], false), (9.0 / 30, second, true)] {
                let source = try await frames.frameWithTimestamp(at: time, input: .display).image
                let shown = luma(engine.render(source, with: cut, at: time, pictureOwner: shot))
                let written = luma(try await delivered.frameWithTimestamp(at: time, input: .display).image)
                #expect(abs(shown - written) < 0.03)
                #expect(brighter ? shown > ungraded * 1.4 : shown < ungraded * 0.7)
            }
        }
    }

    // MARK: - Helpers

    /// Solves without looking for faces.
    private func match(_ target: CIImage, _ grade: Grade = Grade(), to reference: CIImage, _ referenceGrade: Grade? = nil,
                       targetIsHDR: Bool = false, referenceIsHDR: Bool = false) async throws -> ShotMatchLayer {
        var displayed = Grade()
        displayed.input = .display
        displayed.autoMode = .off
        return try await ShotMatcher(engine: engine, cache: nil).match(
            targetImage: target, targetGrade: grade, targetIsHDR: targetIsHDR,
            referenceImage: reference, referenceGrade: referenceGrade ?? displayed, referenceIsHDR: referenceIsHDR,
            options: plain, allowVision: false)
    }

    /// Runs the kernel on encoded colours, requiring the GPU and the reference to agree.
    private func kernelRow(_ colours: [SIMD3<Float>], _ layer: ShotMatchLayer, hdr: Bool = false, postSceneOnly: Bool = false,
                           within tolerance: Float = 0.005, sourceLocation: SourceLocation = #_sourceLocation) -> [SIMD3<Float>] {
        let gpu = engine.readRow(engine.applyShotMatch(pixelRow(colours), layer: layer, postSceneOnly: postSceneOnly, sourceIsHDR: hdr))
        let cpu = colours.map { ShotMatchKernel.applyCPU($0, layer: layer, postSceneOnly: postSceneOnly, sourceIsHDR: hdr) }
        #expect(largestDifference(gpu, cpu) < tolerance, sourceLocation: sourceLocation)
        return gpu
    }

    private func pixels(_ image: CIImage) -> [SIMD3<Float>] { engine.readAll(image) }

    private func luma(_ image: CIImage) -> Float {
        let values = pixels(image).map { simd_dot(ColourReference.linear($0), SIMD3(0.2126, 0.7152, 0.0722)) }
        return values.reduce(0, +) / Float(values.count)
    }

    /// The mean Oklab distance between two pictures.
    private func colourDifference(_ a: CIImage, _ b: CIImage, hdr: Bool = false) -> Double {
        let decode = hdr ? ShotMatchKernel.decodeHDR : ColourReference.linear
        let distances = zip(pixels(a), pixels(b)).map {
            simd_distance(ShotMatchOklab.linearToOklab(decode($0)), ShotMatchOklab.linearToOklab(decode($1)))
        }
        return Double(distances.reduce(0, +)) / Double(distances.count)
    }

    private func distanceFromIdentity(_ matrix: [Double]) -> Double {
        ShotMatchMatrix2x2(m00: matrix[0], m01: matrix[1], m10: matrix[2], m11: matrix[3]).frobeniusNormFromIdentity
    }

    private func oklab(_ encoded: SIMD3<Float>) -> SIMD3<Float> { ShotMatchOklab.linearToOklab(ColourReference.linear(encoded)) }

    private func hue(_ linear: SIMD3<Float>) -> Float {
        let lab = ShotMatchOklab.linearToOklab(linear)
        return atan2(lab.z, lab.y) * 180 / .pi
    }

    private func slog3Picture(_ light: (Int, Int) -> SIMD3<Float>) -> CIImage {
        picture(encode: { SIMD3(slog3Code($0.x), slog3Code($0.y), slog3Code($0.z)) }, light)
    }

    /// A lit oval face, a neutral strip down the left edge and a background.
    private func portrait(_ skin: SIMD3<Float>, on background: SIMD3<Float>, beside neutral: SIMD3<Float>) -> CIImage {
        picture(width: 96, height: 64) { x, y in
            let across = (Float(x) - 48) / 17.28, down = (Float(y) - 32) / 17.92
            let colour = across * across + down * down <= 1 ? skin : (x < 12 ? neutral : background)
            return colour * (0.9 + 0.18 * Float(x) / 95)
        }
    }
}

/// HDR clips read, shown, captured and exported, so these need the media tier.
@Suite("Shot Match HDR Media", .serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct ShotMatchHDRMediaTests {
    private let engine = GradeEngine()

    @Test(arguments: [VideoTransfer.hlg, .pq])
    func hdrClipsMatchTheSameInPreviewCaptureAndExport(_ transfer: VideoTransfer) async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-match-hdr") { folder in
            // The HLG pair differs in exposure and white balance, the PQ pair is grey at exactly half the light.
            let reference: CIImage, target: CIImage, stops: Double, highlightFloor: Float
            if transfer == .hlg {
                let cast = ShotMatchParameters.whiteBalanceGains(warmth: 0.55, tint: -0.15) * Float(exp2(-0.9))
                reference = HDRTransform.hlgSignal(hdrPatches(), sourceIsHDR: true)
                target = HDRTransform.hlgSignal(hdrPatches(gains: cast), sourceIsHDR: true)
                (stops, highlightFloor) = (0.9, 1.8)
            } else {
                func greys(_ nits: Float, highlight: Float) -> CIImage {
                    picture(encode: { $0 }) { x, _ in SIMD3(repeating: HDRMath.pqSignal(nits: x < 48 ? nits : highlight)) }
                }
                (reference, target) = (greys(100, highlight: 600), greys(50, highlight: 350))
                (stops, highlightFloor) = (1, 2)
            }
            let referenceURL = folder.appending(path: "reference.mov"), targetURL = folder.appending(path: "target.mov")
            try await writeClip(of: reference, transfer: transfer, to: referenceURL)
            try await writeClip(of: target, transfer: transfer, to: targetURL)
            #expect(try await deliveredTransfer(targetURL) == transfer)

            var grade = matched(nil)
            let time = 0.05
            let layer = try await ShotMatcher(engine: engine, cache: nil).match(
                target: ShotMatchInput(url: targetURL, grade: grade, frameTime: time),
                reference: ShotMatchInput(url: referenceURL, grade: grade, frameTime: time),
                referenceMode: .graded, options: plain)
            #expect(abs(layer.parameters.exposureEV - stops) < 0.2)
            #expect(transfer == .pq || layer.parameters.warmth < -0.35)
            grade.shotMatch = layer

            let timeline = try await VideoFrameTimeline.load(from: targetURL)
            #expect(await timeline.hasHDRTransfer)
            let source = try await timeline.frameWithTimestamp(at: time, input: .display)
            let shown = engine.readAll(ViewerRenderFrame(
                source: source.image, grade: grade, time: time, bounds: CGRect(x: 0, y: 0, width: 64, height: 36), zoom: 1, pan: .zero,
                usesLanczos: true, exportPlan: nil, sourceTime: source.time, sourceIsHDR: true).image(using: engine))
            let captured = engine.readAll(try await engine.captureVideoFrame(from: targetURL, at: time, with: grade).image)
            #expect(meanDifference(shown, captured) < 0.002)
            #expect(meanDifference(shown, engine.readAll(source.image)) > 0.02)

            let exportURL = folder.appending(path: "export.mov")
            _ = try await ProductionExport.runVerified(source: targetURL, grade: grade, destination: exportURL, preset: "high-def-video",
                                                       aspect: "keep", includeLocation: false, settings: ["dynamicRange": "hlg"])
            #expect(try await deliveredTransfer(exportURL) == .hlg)
            let exported = engine.readAll(try await VideoFrameTimeline.load(from: exportURL)
                .frameWithTimestamp(at: time, input: .display).image)
            #expect(meanDifference(shown, exported) < 0.02)
            #expect(highlight(shown) > highlightFloor && highlight(exported) > highlightFloor)
        }
    }

    private func deliveredTransfer(_ url: URL) async throws -> VideoTransfer {
        try await VideoTransfer.of(try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first))
    }

    /// Six frames of 10-bit HEVC at 30 fps, `signal` being the encoded BT.2020 values.
    private func writeClip(of signal: CIImage, transfer: VideoTransfer, to url: URL) async throws {
        let isPQ = transfer == .pq
        var colour = DynamicRange.hlg.videoColorProperties
        if isPQ { colour[AVVideoTransferFunctionKey] = AVVideoTransferFunction_SMPTE_ST_2084_PQ }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 64, AVVideoHeightKey: 36,
            AVVideoColorPropertiesKey: colour,
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoAverageBitRateKey: 4_000_000,
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<6 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var created: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &created) == kCVReturnSuccess)
            let buffer = try #require(created)
            DynamicRange.hlg.tag(buffer)
            if isPQ {
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
                                      .shouldPropagate)
            }
            // Rendering in the working colour space keeps the values as they are.
            engine.context.render(signal, to: buffer, bounds: signal.extent, colorSpace: GradeEngine.rec709)
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
    }
}

/// Full strength without skin protection, so only the match itself acts.
private let plain = ShotMatchOptions(strength: 1, skinAware: false)

/// A grade that has only this match.
private func matched(_ layer: ShotMatchLayer?) -> Grade {
    var grade = Grade()
    grade.autoMode = .off
    grade.shotMatch = layer
    return grade
}

/// A generated picture of linear light, `x` and `y` counted from the top left.
private func picture(width: Int = 64, height: Int = 36,
                     encode: (SIMD3<Float>) -> SIMD3<Float> = { ColourReference.display(simd_clamp($0, .zero, .one)) },
                     _ light: (Int, Int) -> SIMD3<Float>) -> CIImage {
    var values: [Float] = []
    values.reserveCapacity(width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let colour = encode(light(x, y))
            values += [colour.x, colour.y, colour.z, 1]
        }
    }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                   size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.rec709)
}

/// Neutrals, saturated colours and skin tones under a gentle light falloff, so every tone has pixels.
private func colourChart(width: Int = 64, height: Int = 36, gains: SIMD3<Float> = .one) -> CIImage {
    let palette: [SIMD3<Float>] = [
        SIMD3(0.06, 0.06, 0.06), SIMD3(0.18, 0.18, 0.18), SIMD3(0.42, 0.42, 0.42), SIMD3(0.72, 0.72, 0.72),
        SIMD3(0.55, 0.12, 0.10), SIMD3(0.14, 0.48, 0.16), SIMD3(0.12, 0.20, 0.56), SIMD3(0.58, 0.48, 0.10),
        SIMD3(0.48, 0.16, 0.46), SIMD3(0.10, 0.44, 0.48), SIMD3(0.52, 0.30, 0.20), SIMD3(0.28, 0.36, 0.22),
    ]
    return picture(width: width, height: height) { x, y in
        let falloff = 0.78 + 0.175 * (Float(x) / Float(width - 1) + Float(y) / Float(height - 1))
        return palette[y * 3 / height * 4 + x * 4 / width] * falloff * gains
    }
}

/// HDR working values: neutrals and colours, with a 600-nit patch in the top right corner.
private func hdrPatches(gains: SIMD3<Float> = .one) -> CIImage {
    let palette: [SIMD3<Float>] = [
        SIMD3(0.08, 0.08, 0.08), SIMD3(0.20, 0.20, 0.20), SIMD3(0.45, 0.45, 0.45), SIMD3(2.80, 2.70, 2.50),
        SIMD3(0.44, 0.16, 0.14), SIMD3(0.16, 0.42, 0.20), SIMD3(0.14, 0.24, 0.48), SIMD3(0.46, 0.36, 0.14),
    ]
    return picture(encode: ShotMatchKernel.encodeHDR) { x, y in palette[y / 18 * 4 + x / 16] * gains }
}

/// The light in the middle of the top right patch, where 1 is display white.
private func highlight(_ working: [SIMD3<Float>]) -> Float {
    HDRToneMapping.extendedLinear(working: working[9 * 64 + 56], sourceIsHDR: true).x
}

private func meanDifference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return .infinity }
    return zip(a, b).reduce(0) { $0 + simd_reduce_add(simd_abs($1.0 - $1.1)) } / Float(a.count * 3)
}

private extension GradeEngine {
    func readAll(_ image: CIImage) -> [SIMD3<Float>] {
        readPixels(image, in: image.extent.integral).map { SIMD3($0.x, $0.y, $0.z) }
    }
}
