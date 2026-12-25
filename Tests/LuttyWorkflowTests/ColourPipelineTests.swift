import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyGeneration
@testable import LuttyWorkflow

// Picture controls, scene development, RAW light and grain.
// Fixtures are generated rows and small flat frames; only the RAW development test reads a sample file.

/// Deterministic colours spread over the encoded cube, plus named patches.
private let colourGrid: [SIMD3<Float>] = {
    var state: UInt64 = 0x2545_F491_4F6C_DD1D
    func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(state >> 40) / Float(1 << 24)
    }
    let random = (0..<40).map { _ in SIMD3(next(), next(), next()) }
    return random + [SIMD3(0.78, 0.57, 0.46), SIMD3(0.55, 0.47, 0.42), SIMD3(0.9, 0.25, 0.1), SIMD3(1, 0, 0),
                     SIMD3(0.2, 0.3, 0.75), SIMD3(0.5, 0.5, 0.5), SIMD3(0.02, 0.01, 0.03), SIMD3(0, 0, 0), SIMD3(1, 1, 1)]
}()

// MARK: - CPU reference parity

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureKernelMatchesItsCPUReferenceOnColours() async throws {
    let engine = GradeEngine()
    let source = pixelRow(colourGrid)
    let settings: [(contrast: Double, brilliance: Double, saturation: Double, blackPoint: Double,
                    highlights: Double, shadows: Double, vibrance: Double, warmth: Double, tint: Double)] = [
        (0, 0, 1, 0, 0, 0, 0, 0, 0), (0, 0, -1, 0, 0, 0, 0, 0, 0), (0, 0, 0.5, 0, 0, 0, 1, 0, 0),
        (1, -1, 0.3, 1, -1, 1, -0.5, 0, 0), (-1, 1, -0.4, -1, 1, -1, 1, 0.4, -0.3), (0, 0, 0, 0, 0, 0, -1, -1, 1),
    ]
    for setting in settings {
        var adjustments = PictureAdjustments()
        adjustments.contrast = setting.contrast
        adjustments.brilliance = setting.brilliance
        adjustments.saturation = setting.saturation
        adjustments.blackPoint = setting.blackPoint
        adjustments.highlights = setting.highlights
        adjustments.shadows = setting.shadows
        adjustments.vibrance = setting.vibrance
        adjustments.warmth = setting.warmth
        adjustments.tint = setting.tint
        let gpu = engine.readRow(engine.adjustPicture(source, with: adjustments))
        for (input, output) in zip(colourGrid, gpu) {
            let cpu = ColourReference.picture(input, adjustments)
            #expect(largestDifference(output, cpu) < 0.004, "\(setting) \(input): GPU \(output) CPU \(cpu)")
        }
    }

    // Only Warmth and Tint may colour a gray.
    let grays = pixelRow((0...64).map { SIMD3(repeating: Float($0) / 64) }, height: 32)
    let extremes = [-1.0, 0, 1]
    var cast: Float = 0
    for blackPoint in extremes { for vibrance in extremes { for saturation in extremes {
        for definition in [0.0, 1] { for contrast in [-1.0, 1] {
            var adjustments = PictureAdjustments()
            adjustments.blackPoint = blackPoint
            adjustments.vibrance = vibrance
            adjustments.saturation = saturation
            adjustments.definition = definition
            adjustments.contrast = contrast
            adjustments.exposure = 0.7
            adjustments.shadows = 0.6
            adjustments.highlights = -0.6
            adjustments.brilliance = 0.4
            for pixel in engine.readRow(engine.adjustPicture(grays, with: adjustments)) {
                cast = max(cast, pixel.max() - pixel.min())
            }
        } }
    } } }
    #expect(cast < 0.0015)

    func midGray(warmth: Double = 0, tint: Double = 0) -> SIMD3<Float> {
        var adjustments = PictureAdjustments()
        adjustments.warmth = warmth
        adjustments.tint = tint
        return engine.readRow(engine.adjustPicture(pixelRow([SIMD3(repeating: 0.5)]), with: adjustments))[0]
    }
    let magenta = midGray(tint: 1), green = midGray(tint: -1), warm = midGray(warmth: 1)
    #expect(abs(magenta.x - magenta.z) < 0.001 && magenta.x > magenta.y + 0.04)
    #expect(abs(green.x - green.z) < 0.001 && green.y > green.x + 0.04)
    #expect(warm.x > warm.y && warm.y > warm.z && abs(warm.y - 0.5) < 0.001)
    // Neither is an exposure control.
    let light = ColourReference.luma(ColourReference.linear(SIMD3(repeating: 0.5)))
    for output in [magenta, green, warm] {
        #expect(abs(ColourReference.luma(ColourReference.linear(output)) / light - 1) < 0.03)
    }

    // One colour changed by itself, and the brightness curve.
    func changed(_ hue: Double, by shift: Double = 0, saturation: Double = 0, brightness: Double = 0) -> ColourChange {
        ColourChange(sample: ColourSample(hue: hue, saturation: 0.8, brightness: 0.7), hue: shift, saturation: saturation, brightness: brightness)
    }
    func adjusted(_ pixels: [SIMD3<Float>], _ colours: [ColourChange] = [], curve: [(Double, Double)] = []) -> [SIMD3<Float>] {
        var adjustments = PictureAdjustments()
        adjustments.colours = colours
        if !curve.isEmpty { adjustments.curve = BrightnessCurve(points: curve.map { .init(x: $0.0, y: $0.1) }) }
        let output = engine.readRow(engine.adjustPicture(pixelRow(pixels), with: adjustments))
        let cpu = pixels.map { ColourReference.picture($0, adjustments) }
        #expect(largestDifference(output, cpu) < 0.004, "\(adjustments): GPU \(output) CPU \(cpu)")
        return output
    }
    let blue = SIMD3<Float>(0.2, 0.3, 0.75), skin = SIMD3<Float>(0.78, 0.57, 0.46), above = SIMD3<Float>(1.4, 1.2, 0.9)
    let greyRamp = (0...32).map { SIMD3(repeating: Float($0) / 32) }
    _ = adjusted(colourGrid, [changed(230, by: 0.4, saturation: 0.5, brightness: -0.6), changed(15, saturation: -1)], curve: [(0, 0.05), (0.4, 0.55), (1, 0.9)])
    // A darker sky leaves skin and greys alone.
    let sky = adjusted([blue, skin] + greyRamp, [changed(230, brightness: -0.8)])
    #expect(ColourReference.luma(sky[0]) < ColourReference.luma(blue) * 0.8)
    #expect(largestDifference(Array(sky.dropFirst()), [skin] + greyRamp) < 0.001)
    let almostGrey = [SIMD3<Float>(0.5, 0.49, 0.49), SIMD3(0.8, 0.785, 0.785)]
    #expect(largestDifference(adjusted(almostGrey, [changed(0, brightness: -0.8)]), almostGrey) < 0.001)
    // Reds on both sides of 0°.
    for red in adjusted([SIMD3(0.8, 0.1, 0.2), SIMD3(0.8, 0.2, 0.1)], [changed(358, saturation: -1)]) { #expect(red.max() - red.min() < 0.05) }
    // Blue that was turned red isn't taken for the red that was picked, and a change of nothing changes nothing.
    let turned = changed(230, by: 0.7)
    #expect(largestDifference(adjusted([blue], [turned, changed(0, saturation: -1)]), adjusted([blue], [turned])) < 0.001)
    #expect(largestDifference(adjusted([blue, above], [changed(230)]), [blue, above]) < 0.001)
    // P3 red with negative channels blends smoothly across the feather boundary and keeps weight-1 chroma scaling.
    let p3Red = SIMD3<Float>(1.0, -0.15, -0.10)
    let p3JustOutside = adjusted([p3Red], [changed(35, saturation: 0.5)])[0]
    let p3JustInside = adjusted([p3Red], [changed(34, saturation: 0.5)])[0]
    let p3FullWeight = adjusted([p3Red], [changed(0, saturation: 0.5)])[0]
    #expect(largestDifference(p3JustOutside, p3Red) < 0.001)
    #expect(largestDifference(p3JustInside, p3JustOutside) < 0.005, "P3 red jumped across feather: \(p3JustInside) vs \(p3JustOutside)")
    #expect(largestDifference(p3FullWeight, ColourReference.scaleChroma(p3Red, 1.5)) < 0.004)
    // The curve never swaps two tones, and light above white survives it.
    let tones = adjusted(greyRamp, curve: [(0, 0), (0.3, 0.02), (0.35, 0.9), (0.8, 0.92), (1, 1)]).map(\.x)
    #expect(zip(tones, tones.dropFirst()).allSatisfy { $1 >= $0 - 0.0003 } && tones[16] > 0.85)
    #expect(adjusted([above], curve: [(0, 0), (0.5, 0.6), (1, 1)])[0].x > 1.2)
    // Tight curve neighbours keep x unchanged rather than producing an invalid curve.
    let tightCurve = BrightnessCurve(points: [
        .init(x: 0, y: 0), .init(x: 0.49, y: 0.49), .init(x: 0.50, y: 0.50), .init(x: 0.51, y: 0.51), .init(x: 1, y: 1),
    ])
    let movedTight = tightCurve.movingPoint(at: 2, toX: 0.7, y: 0.65)
    #expect(movedTight.isValid && movedTight.points[2].x == 0.50 && movedTight.points[2].y == 0.65)
    // Only the plain two-point line normalises to nil; extra points on the straight line stay while rendering skips them.
    let straightWithPoint = BrightnessCurve(points: [.init(x: 0, y: 0), .init(x: 0.5, y: 0.5), .init(x: 1, y: 1)])
    #expect(BrightnessCurve.identity.isDefault && BrightnessCurve.identity.normalized() == nil)
    #expect(straightWithPoint.isIdentity && !straightWithPoint.isDefault && straightWithPoint.normalized() == straightWithPoint)
    var straightAdj = PictureAdjustments()
    straightAdj.curve = straightWithPoint
    #expect(straightAdj.withoutVignette.curve == straightWithPoint && !straightAdj.hasBrightnessCurve && !straightAdj.isIdentity)
    let roundTrippedAdj = try JSONDecoder().decode(PictureAdjustments.self, from: JSONEncoder().encode(straightAdj))
    #expect(roundTrippedAdj.curve == straightWithPoint)
    #expect(largestDifference(engine.readRow(engine.applyBrightnessCurve(pixelRow([blue]), with: straightWithPoint)), [blue]) < 0.0001)

    // The colour highlight uses the single render's entry image, so Personal Auto applies once and the highlight
    // marks the pixels the change really alters.
    let biasChange = ColourChange(sample: ColourSample(hue: 229, saturation: 0.4, brightness: 0.5), brightness: -0.8)
    var biasGrade = Grade()
    biasGrade.autoMode = .auto
    biasGrade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .still, sampleCount: 1, exposureStops: 0, gains: .one)
    biasGrade.autoBias = try AutoBias(offsets: [.saturation: -0.5])
    let biasSource = pixelRow([blue, skin], height: 4)
    let beforeBiasChange = engine.readRow(engine.render(biasSource, with: biasGrade))
    biasGrade.picture.colours = [biasChange]
    let afterBiasChange = engine.readRow(engine.render(biasSource, with: biasGrade))
    #expect(ColourReference.luma(afterBiasChange[0]) < ColourReference.luma(beforeBiasChange[0]) * 0.85)
    let biasHighlight = StyleMaskOverlay(
        layerID: biasChange.id,
        colourHighlight: ColourHighlightOverlay(change: biasChange, mode: .alpha)
    )
    let biasMask = engine.readRow(engine.render(biasSource, with: biasGrade, maskOverlay: biasHighlight))
    #expect(biasMask[0].x > 0.9 && biasMask[1].x < 0.05, "highlight mask with Personal Auto: \(biasMask)")
    // Show Area paints the changed colour red and leaves the rest alone.
    let shownArea = StyleMaskOverlay(layerID: biasChange.id, colourHighlight: ColourHighlightOverlay(change: biasChange))
    let painted = engine.readRow(engine.render(biasSource, with: biasGrade, maskOverlay: shownArea))
    #expect(painted[0].x > afterBiasChange[0].x + 0.05, "changed colour: \(painted[0]) from \(afterBiasChange[0])")
    #expect(largestDifference([painted[1]], [afterBiasChange[1]]) < 0.02, "unchanged colour: \(painted[1])")
    var localHighlightGrade = Grade()
    localHighlightGrade.autoMode = .off
    var localHighlightAdj = PictureAdjustments()
    localHighlightAdj.colours = [biasChange]
    let localHighlightLayer = StyleLayerDecision(name: "Local", mask: .whole, adjustments: localHighlightAdj)
    localHighlightGrade.styleLayers = [localHighlightLayer]
    let localOverlay = StyleMaskOverlay(
        layerID: biasChange.id,
        colourHighlight: ColourHighlightOverlay(change: biasChange, layerID: localHighlightLayer.id, mode: .alpha)
    )
    let localMask = engine.readRow(engine.render(biasSource, with: localHighlightGrade, maskOverlay: localOverlay))
    #expect(localMask[0].x > 0.9 && localMask[1].x < 0.05, "local layer highlight mask: \(localMask)")

    // A colour is picked where it is in the source, before it is changed and whatever the framing.
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appending(path: "patches.png")
    try writePicture(makePicture(width: 64, height: 36) { x, y in x >= 32 ? (128, 128, 128) : y < 18 ? (51, 77, 191) : (191, 77, 51) }, to: photo)
    var grade = Grade()
    grade.autoMode = .off
    grade.crop = .custom
    grade.cropRectangle = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    grade.geometry.flipHorizontal = true
    grade.picture.colours = [changed(230, by: 0.5)]
    let click = try await engine.sampleColour(source: photo, grade: grade, area: .point(CGPoint(x: 0.1, y: 0.1))).get()
    let patch = try await engine.sampleColour(source: photo, grade: grade, area: .patch(CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.3))).get()
    #expect(abs(click.hue - 229) < 3 && abs(patch.hue - 11) < 3, "\(click) \(patch)")
    let greyPatch = try await engine.sampleColour(source: photo, grade: grade, area: .patch(CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.3)))
    #expect(greyPatch == .failure(.nearlyGrey))
    // Thin zero-width and zero-height drags still sample the full strip rather than collapsing to a click.
    let thinVertical = try await engine.sampleColour(source: photo, grade: grade, area: .patch(CGRect(x: 0.2, y: 0.45, width: 0, height: 0.50))).get()
    let thinHorizontal = try await engine.sampleColour(source: photo, grade: grade, area: .patch(CGRect(x: 0.05, y: 0.75, width: 0.4, height: 0))).get()
    #expect(abs(thinVertical.hue - 11) < 8 && abs(thinHorizontal.hue - 11) < 3, "\(thinVertical) \(thinHorizontal)")

    // Local mask sampling sees the target layer's earlier adjustments in full, leaves out its complementary partner,
    // and keeps non-spatial optical colour corrections when unframed.
    var partnerAdj = PictureAdjustments()
    partnerAdj.warmth = -1.0
    let partnerLayer = StyleLayerDecision(
        name: "Subject", strength: 1, enabled: true, mask: .smart,
        smartMask: SmartMaskConfig(kind: .subject),
        adjustments: partnerAdj
    )
    var targetAdj = PictureAdjustments()
    targetAdj.rgb.all.green = 1.0
    targetAdj.colours = [changed(120, by: 0.5)]
    targetAdj.curve = BrightnessCurve(points: [.init(x: 0, y: 0), .init(x: 0.5, y: 0.8), .init(x: 1, y: 1)])
    let pairTarget = StyleLayerDecision(
        name: "Background", strength: 0.25, enabled: true, mask: .smart,
        smartMask: SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(invert: true)),
        adjustments: targetAdj
    )
    var pairSampleGrade = Grade()
    pairSampleGrade.autoMode = .off
    pairSampleGrade.geometry.flipHorizontal = true
    pairSampleGrade.geometry.removeVignetting = true
    pairSampleGrade.geometry.removeFringing = true
    pairSampleGrade.styleLayers = [partnerLayer, pairTarget]
    let pairEntryGrade = GradeEngine.gradeEnteringSelectiveColour(from: pairSampleGrade, forLayer: pairTarget.id)
    #expect(pairEntryGrade.styleLayers.count == 1 && pairEntryGrade.styleLayers[0].id == pairTarget.id)
    let preparedPairTarget = pairEntryGrade.styleLayers[0]
    #expect(preparedPairTarget.mask == .whole && preparedPairTarget.smartMask == nil && preparedPairTarget.strokes.isEmpty)
    #expect(preparedPairTarget.enabled && preparedPairTarget.strength == 1 && preparedPairTarget.blendMode == .normal)
    #expect(preparedPairTarget.adjustments?.colours.isEmpty == true && preparedPairTarget.adjustments?.curve == nil)
    #expect(preparedPairTarget.adjustments?.rgb.all.green == 1.0)
    let unframedGrade = GradeEngine.unframed(pairEntryGrade)
    #expect(!unframedGrade.geometry.flipHorizontal && unframedGrade.geometry.removeVignetting && unframedGrade.geometry.removeFringing)
    let pairSample = try await engine.sampleColour(
        source: photo, grade: pairSampleGrade, forLayer: pairTarget.id,
        area: .point(CGPoint(x: 0.75, y: 0.5))
    ).get()
    #expect(abs(pairSample.hue - 120) < 10, "expected green from complementary layer's own adjustments, got \(pairSample)")

    let disabledTimedTarget = StyleLayerDecision(
        name: "Disabled Timed Brush", strength: 0.15, enabled: false, mask: .brush,
        adjustments: targetAdj,
        startTime: 10, endTime: 20, fadeIn: 1, fadeOut: 1, blendMode: .screen
    )
    var disabledTimedGrade = Grade()
    disabledTimedGrade.autoMode = .off
    disabledTimedGrade.styleLayers = [disabledTimedTarget]
    let disabledTimedEntry = GradeEngine.gradeEnteringSelectiveColour(from: disabledTimedGrade, forLayer: disabledTimedTarget.id)
    let preparedDisabled = disabledTimedEntry.styleLayers[0]
    #expect(preparedDisabled.mask == .whole && preparedDisabled.enabled && preparedDisabled.strength == 1 && preparedDisabled.blendMode == .normal)
    #expect(preparedDisabled.startTime == nil && preparedDisabled.endTime == nil && preparedDisabled.fadeIn == 0 && preparedDisabled.fadeOut == 0)
    let disabledSample = try await engine.sampleColour(
        source: photo, grade: disabledTimedGrade, forLayer: disabledTimedTarget.id,
        area: .point(CGPoint(x: 0.75, y: 0.5))
    ).get()
    #expect(abs(disabledSample.hue - 120) < 10, "expected green from disabled/timed layer's full earlier adjustment, got \(disabledSample)")

    // Check Exposure warns about large areas that lost their detail, and offers only a change that brings it back.
    // `level` is the red of each pixel. Green and blue are `tint` lower.
    func exposure(_ name: String, _ picture: PictureAdjustments = PictureAdjustments(), tint: Int = 0,
                  space: CGColorSpace = GradeEngine.sRGB, _ level: (Int, Int) -> Int) async throws -> ExposureCheck {
        let url = folder.appending(path: name + ".png")
        if !FileManager.default.fileExists(atPath: url.path) {
            let pixels = try makePicture(width: 64, height: 36) { x, y in
                let red = level(x, y), other = UInt8(max(0, red - tint))
                return (UInt8(red), other, other)
            }
            try writePicture(try #require(pixels.copy(colorSpace: space)), to: url)
        }
        var grade = Grade()
        grade.autoMode = .off
        grade.picture = picture
        return try await engine.checkExposure(source: url, grade: grade)
    }
    // The right side runs from light grey to nearly white, and the edit pushes almost all of it to white.
    func paleSky(_ x: Int, _ y: Int) -> Int { x < 40 ? 128 : 238 + (x - 40) * 13 / 23 }
    var harsh = PictureAdjustments()
    harsh.highlights = 1
    harsh.contrast = 1
    let blown = try await exposure("sky", harsh, paleSky)
    #expect(blown.side == .bright && blown.lostBeforeEdit == false && blown.noFixReason == nil, "\(blown)")
    #expect(abs(blown.brightArea - 0.35) < 0.06 && blown.time == nil, "\(blown)")
    let fix = try #require(blown.fix)
    #expect(fix.control == .highlights && fix.value < 1, "\(blown)")
    var softer = harsh
    softer.highlights = fix.value
    let recovered = try await exposure("sky", softer, paleSky)
    #expect(recovered.brightArea < blown.brightArea * 0.3, "\(recovered)")
    let clipped = try await exposure("clipped") { x, _ in x < 40 ? 128 : 255 }
    #expect(clipped.side == .bright && clipped.lostBeforeEdit == true && clipped.noFixReason != nil && clipped.fix == nil, "\(clipped)")
    // One channel is enough to lose detail, but a vivid colour that Display P3 holds is not lost.
    let red = try await exposure("red", tint: 127) { x, _ in x < 40 ? 128 : 255 }
    #expect(red.side == .bright && red.brightArea > 0.3 && red.whiteArea == 0, "\(red)")
    let vivid = try await exposure("vivid", tint: 190, space: StillColorSpace.displayP3.cgColorSpace) { x, _ in x < 40 ? 128 : 250 }
    #expect(vivid.inDisplayP3 && vivid.side == nil && vivid.brightArea == 0, "\(vivid)")
    // Shadows that Black Point closed come back without it, also when they fill most of the picture.
    var crushed = PictureAdjustments()
    crushed.blackPoint = 1
    func shade(_ x: Int) -> Int { 5 + (x - 10) * 20 / 53 }
    let closed = try await exposure("shade", crushed) { x, _ in x < 10 ? 128 : shade(x) }
    #expect(closed.side == .dark && closed.darkArea > 0.6, "\(closed)")
    #expect(closed.fix?.control == .blackPoint && closed.fix?.value == 0, "\(closed)")
    // Black that is in the file is meant to be black, whatever the edit does.
    let night = try await exposure("night", crushed) { x, _ in x < 40 ? 0 : 128 }
    #expect(night.darkArea == 0 && night.side == nil && night.fix == nil, "\(night)")
    // A flat patch that turned white has lost nothing, and doesn't hide the shadows that did.
    var both = harsh
    both.blackPoint = 1
    let mixed = try await exposure("mixed", both) { x, _ in x < 20 ? 244 : x < 30 ? 128 : shade(x) }
    #expect(mixed.side == .dark && mixed.brightArea > 0.25 && mixed.darkArea > 0.4, "\(mixed)")
    let glint = try await exposure("glint") { x, y in (30..<34).contains(x) && (16..<20).contains(y) ? 255 : 128 }
    #expect(glint.brightArea > 0 && glint.brightArea < 0.02 && glint.side == nil, "\(glint)")
    // Show Area leaves the lost pixels as they are and tints the rest, with what was black before the edit.
    let patches = pixelRow([SIMD3(repeating: 0.5), SIMD3(repeating: 0), SIMD3(repeating: 0.05), SIMD3(repeating: 1)], height: 4)
    for (side, lost) in [(ExposureCheck.Side.bright, 3), (.dark, 2)] {
        var marking = Grade()
        marking.autoMode = .off
        marking.picture = crushed
        let overlay = StyleMaskOverlay(lostDetail: ExposureCheck(side: side))
        let marked = engine.readRow(engine.render(patches, with: marking, maskOverlay: overlay))
        for (index, pixel) in marked.enumerated() {
            #expect((pixel.x > pixel.y + 0.1) == (index != lost), "\(side): \(marked)")
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func sceneKernelMatchesItsCPUReferenceIncludingAutoAndPictureShape() throws {
    let engine = GradeEngine()
    // Scene light from 7 stops under to 6 stops over gray, in assorted colours, plus gray, black and the clip.
    var scene: [SIMD3<Float>] = []
    for index in 0..<36 {
        let level = 0.18 * exp2(Float(index % 13) - 7 + Float(index) / 36)
        let colour = SIMD3<Float>(0.4 + Float(index % 3) * 0.4, 0.3 + Float(index % 5) * 0.25, 0.2 + Float(index % 7) * 0.2)
        scene.append(colour * (level / dot(colour, ColourReference.lumaWeights)))
    }
    scene += [SIMD3(repeating: 0.18), SIMD3(repeating: 0), SIMD3(repeating: 11.6), SIMD3(repeating: 2)]
    let source = slog3Row(scene)
    let encoded = scene.map { SIMD3(slog3Code($0.x), slog3Code($0.y), slog3Code($0.z)) }

    struct Case {
        var rendering: LogRendering
        var auto: AutoAdjustment?
        var picture = PictureAdjustments()
    }
    var cases: [Case] = [Case(rendering: .standard, auto: nil)]
    var shaped = Case(rendering: .standard,
                      auto: AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 0.4,
                                           gains: SIMD3(0.95, 1, 1.06), blackPoint: 0.02))
    shaped.picture.exposure = 0.4
    shaped.picture.warmth = 0.3
    shaped.picture.tint = -0.2
    shaped.picture.contrast = 0.5
    shaped.picture.highlights = -1
    shaped.picture.shadows = 1
    cases.append(shaped)
    var punchy = Case(rendering: .punchy, auto: AutoAdjustment(mode: .tone, scope: .clip, sampleCount: 1,
                                                               exposureStops: -1, blackPoint: 0.05))
    punchy.picture.contrast = -1
    punchy.picture.highlights = 1
    punchy.picture.shadows = -1
    cases.append(punchy)
    var neutral = Case(rendering: .neutral, auto: AutoAdjustment(mode: .color, scope: .clip, sampleCount: 1,
                                                                 gains: SIMD3(1.08, 1, 0.9)))
    neutral.picture.exposure = -2
    neutral.picture.contrast = 1
    cases.append(neutral)

    for testCase in cases {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = testCase.rendering
        grade.autoMode = testCase.auto?.mode ?? .off
        grade.autoAdjustment = testCase.auto
        grade.picture = testCase.picture
        let development = SceneDevelopment(grade: grade, auto: testCase.auto)
        let gpu = engine.readRow(engine.render(source, with: grade))
        for (index, output) in gpu.enumerated() {
            let cpu = development.reference(encoded[index])
            #expect(largestDifference(output, cpu) < 0.005, "\(testCase.rendering) scene \(scene[index]): GPU \(output) CPU \(cpu)")
        }
    }

    // The kernel and its reference could share a mistake, so the rest is worked out by hand.
    func develop(_ light: [SIMD3<Float>], _ change: (inout Grade) -> Void = { _ in }) -> [SIMD3<Float>] {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        change(&grade)
        return engine.readRow(engine.render(slog3Row(light), with: grade))
    }
    // Auto takes its black off the light before Exposure scales it, so pulling exposure down doesn't crush shadows.
    let shadows: [Float] = [0.02, 0.035, 0.045, 0.09, 0.18]
    for stops in [-2.0, -1, 0, 2] {
        let output = develop(shadows.map { SIMD3(repeating: $0) }) {
            $0.autoMode = .tone
            $0.autoAdjustment = AutoAdjustment(mode: .tone, scope: .clip, sampleCount: 1, exposureStops: 0, gains: .one,
                                               blackPoint: 0.02)
            $0.picture.exposure = stops
        }
        let gain = Float(exp2(stops))
        let curve = SceneRendering(.standard, sceneWhite: SceneRendering.defaultWhite * min(1, gain))
        #expect(output[0].x > 0.001)
        for (light, pixel) in zip(shadows, output) {
            let depth = max(0, 1 - light / 0.18)
            let remaining = max(0, light - 0.02 * depth * depth) * gain
            #expect(abs(pixel.x - curve.display(SIMD3(repeating: remaining)).x) < 0.004, "\(stops) EV, light \(light)")
        }
    }
    // Two stops of Exposure are a scene two stops brighter, shoulder included.
    let lifted = develop([SIMD3(repeating: 2)]) { $0.picture.exposure = 2 }[0]
    #expect(abs(lifted.x - develop([SIMD3(repeating: 8)])[0].x) < 0.003 && lifted.x < 1)
    let warmed = develop([SIMD3(repeating: 0.18)]) { $0.picture.warmth = 1 }[0]
    #expect(warmed.x > warmed.y && warmed.y > warmed.z)
    // Warmth and Tint scale the light once, and the display controls don't apply them again.
    var balance = PictureAdjustments()
    balance.tint = 1
    balance.warmth = -0.5
    let gains = balance.sceneGains
    #expect(largestDifference(gains, SIMD3(0.9 * 1.2, 0.92, 1.11 * 1.2)) < 1e-5)
    let balanced = SceneRendering(.standard, sceneWhite: SceneRendering.defaultWhite * min(1, gains.min()))
    let levels: [Float] = [0.05, 0.18, 0.6]
    for (light, pixel) in zip(levels, develop(levels.map { SIMD3(repeating: $0) }) { $0.picture = balance }) {
        #expect(largestDifference(pixel, balanced.display(SIMD3(repeating: light) * gains)) < 0.004)
    }

    // Bright colours keep their hue through the shoulder, on the reference and in the kernel.
    for (name, colour, limit) in [("skin", SIMD3<Float>(0.45, 0.28, 0.20), Float(5)), ("fire", SIMD3(1, 0.35, 0.05), 14),
                                  ("sky", SIMD3(0.20, 0.35, 0.80), 5)] {
        let bright = colour * (0.18 * 8 / ColourReference.luma(colour))
        let turned = hueDistance(ColourReference.oklch(ColourReference.display(colour)).hue,
                                 ColourReference.oklch(SceneRendering(.standard).display(bright)).hue)
        #expect(turned < limit, "\(name) three stops over gray turns by \(turned) degrees")
    }
    let brightColours = [SIMD3<Float>(0.45, 0.28, 0.20), SIMD3(0.90, 0.56, 0.40), SIMD3(1.80, 0.63, 0.09), SIMD3(0.40, 0.70, 1.60)]
    for (light, pixel) in zip(brightColours, develop(brightColours)) {
        #expect(largestDifference(pixel, SonyColor.toRec709(light, input: .slog3Cine, rendering: .standard)) < 0.004)
    }

    // A conversion LUT develops the log picture itself, so Contrast is then the display control.
    var converted = Grade()
    converted.input = .slog3Cine
    converted.autoMode = .off
    converted.technicalLook = try Cube(text: "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n", name: "Identity")
    converted.picture.contrast = 1
    #expect(!converted.rendersScene)
    let ramp = [Float(0.1), 0.25, 0.409, 0.6, 0.9].map { SIMD3(repeating: $0) }
    for (input, output) in zip(ramp, engine.readRow(engine.render(pixelRow(ramp), with: converted))) {
        #expect(largestDifference(output, ColourReference.picture(input, converted.picture)) < 0.003)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func displayAutoKernelMatchesItsCPUReference() {
    let engine = GradeEngine()
    let source = pixelRow(colourGrid)
    let adjustments = [
        AutoAdjustment(mode: .auto, scope: .still, sampleCount: 1, exposureStops: 0.6, gains: SIMD3(1.05, 1, 0.93),
                       blackPoint: 0.03, whitePoint: 0.9, highlightPeak: 1.4),
        AutoAdjustment(mode: .color, scope: .still, sampleCount: 1, gains: SIMD3(0.94, 1, 1.07)),
        AutoAdjustment(mode: .tone, scope: .still, sampleCount: 1, exposureStops: -0.5, blackPoint: 0.1,
                       whitePoint: 0.3, highlightPeak: 0.34),
    ]
    for adjustment in adjustments {
        let gpu = engine.readRow(adjustment.apply(to: source))
        for (input, output) in zip(colourGrid, gpu) {
            let cpu = ColourReference.auto(input, adjustment)
            #expect(largestDifference(output, cpu) < 0.004 * max(1, cpu.max()), "\(adjustment.mode) \(input): GPU \(output) CPU \(cpu)")
        }
    }

    // Auto's tone curve holds black and middle gray, never reverses, has no kink where its parts meet and never
    // steepens enough to bring up noise, even for foggy pictures with hardly any range.
    for (black, white, peak) in [(Float(0.01), Float(1.1), Float(2)), (0.01, 0.8, 1), (0.10, 0.30, 0.34), (0.15, 0.26, 0.26),
                                 (0.002, 2, 6)] {
        let curve = AutoDisplayCurve(black: black, white: white, peak: peak)
        #expect(abs(curve.evaluate(0.18) - 0.18) < 0.0001 && curve.evaluate(0) == 0)
        let values = (0...2000).map { curve.evaluate(Float($0) * 0.001) }
        let slopes = zip(values, values.dropFirst()).map { ($1 - $0) * 1000 }
        #expect(slopes.allSatisfy { $0 >= 0 && $0 <= 1.85 }, "black \(black), white \(white)")
        for joint in [0.18, curve.x2] {
            let step: Float = 0.0001
            let left = (curve.evaluate(joint) - curve.evaluate(joint - step)) / step
            let right = (curve.evaluate(joint + step) - curve.evaluate(joint)) / step
            #expect(abs(left - right) < 0.02, "black \(black), white \(white) at \(joint)")
        }
    }
    let tone = AutoAdjustment(mode: .tone, scope: .still, sampleCount: 1, blackPoint: 0.10, whitePoint: 0.30, highlightPeak: 0.34)
    let light = (0...200).map { Float($0) * 0.005 }
    let toned = engine.readRow(tone.apply(to: pixelRow(light.map { SIMD3(repeating: ColourReference.to709($0)) })))
    for (input, output) in zip(light, toned) {
        #expect(abs(ColourReference.to709(tone.displayCurve.evaluate(input)) - output.x) < 0.003)
    }
    // Colour noise next to black isn't amplified.
    let normal = AutoAdjustment(mode: .tone, scope: .still, sampleCount: 1, exposureStops: 0, gains: .one, blackPoint: 0,
                                whitePoint: 1, highlightPeak: 1.5)
    let noise = pixelRow([SIMD3(ColourReference.to709(0.0006), ColourReference.to709(0.0001), 0)])
    let speck = engine.readRow(normal.apply(to: noise))[0]
    #expect(speck.x > 0.002 && speck.x - speck.z < 0.003)
}

// MARK: - Contrast, Highlights and Shadows on the scene curve

@Test(.fastTest, .timeLimit(.minutes(1))) func sceneContrastHighlightsAndShadowsHoldGrayBlackAndTheClip() {
    let engine = GradeEngine()
    let levels = (0...240).map { 0.18 * exp2(Float($0) / 16 - 9) } + [11.6]
    let source = slog3Row(levels.map { SIMD3(repeating: $0) })
    let gray = levels.firstIndex { abs($0 - 0.18) < 0.0001 }!
    func render(contrast: Double = 0, highlights: Double = 0, shadows: Double = 0,
                rendering: LogRendering = .standard) -> [Float] {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        grade.rendering = rendering
        grade.picture.contrast = contrast
        grade.picture.highlights = highlights
        grade.picture.shadows = shadows
        return engine.readRow(engine.render(source, with: grade)).map(\.x)
    }
    for rendering in LogRendering.allCases {
        for contrast in [-1.0, 0, 1] { for highlights in [-1.0, 0, 1] { for shadows in [-1.0, 0, 1] {
            let out = render(contrast: contrast, highlights: highlights, shadows: shadows, rendering: rendering)
            let label = "\(rendering) contrast \(contrast) highlights \(highlights) shadows \(shadows)"
            // Middle gray renders at encoded 0.409 and the sensor clip at display white, whatever the controls.
            #expect(abs(out[gray] - 0.409) < 0.004, "\(label): gray \(out[gray])")
            #expect(out[levels.count - 1] > 0.995, "\(label): clip \(out[levels.count - 1])")
            #expect(out[0] < 0.01, "\(label): black \(out[0])")
            for (lower, upper) in zip(out, out.dropFirst()) {
                #expect(upper >= lower - 0.002, "\(label): tone reversal")
            }
        } } }
    }
    let base = render()
    let index = { (stops: Float) in levels.firstIndex { abs(log2($0 / 0.18) - stops) < 0.01 }! }
    // Highlights act above gray, Shadows below it, each in its own direction.
    #expect(render(highlights: -1)[index(1.5)] < base[index(1.5)] - 0.08)
    #expect(render(highlights: 1)[index(1.5)] > base[index(1.5)] + 0.05)
    #expect(abs(render(highlights: -1)[index(-3)] - base[index(-3)]) < 0.002)
    #expect(render(shadows: 1)[index(-3)] > base[index(-3)] + 0.05)
    #expect(render(shadows: -1)[index(-3)] < base[index(-3)] - 0.02)
    #expect(abs(render(shadows: 1)[index(1.5)] - base[index(1.5)]) < 0.002)
    // Contrast steepens the curve about gray.
    func spread(_ out: [Float]) -> Float { out[index(1)] - out[index(-1)] }
    #expect(spread(render(contrast: 1)) > spread(base) + 0.1)
    #expect(spread(render(contrast: -1)) < spread(base) - 0.08)

    // Wherever scene white lies, the curve holds gray, reaches display white there and has the rendering's contrast at gray.
    for rendering in LogRendering.allCases {
        for white in [Float(0.25), 0.725, 2.9, 5.8, 11.6] {
            let curve = SceneRendering(rendering, sceneWhite: white)
            #expect(abs(curve.tone(0.18) - 0.18) < 0.00001 && abs(curve.tone(white) - 1) < 0.00001)
            let step: Float = 0.0001
            let slope = log(curve.tone(0.18 * (1 + step)) / curve.tone(0.18 * (1 - step))) / log((1 + step) / (1 - step))
            #expect(abs(slope - Float(rendering.contrast)) < 0.002)
        }
    }
    // Highlights roll off: each brighter step still shows, up to the sensor clip.
    let highlights = engine.readRow(engine.render(slog3Row([Float(1.25), 2, 6, 11.6, 30].map { SIMD3(repeating: $0) }),
                                                  with: { var grade = Grade(); grade.input = .slog3Cine; return grade }())).map(\.x)
    for (lower, upper) in zip(highlights.prefix(3), highlights.dropFirst()) { #expect(upper > lower + 0.002) }
    #expect(highlights[0] > 0.85 && highlights[2] < 1)
    #expect(abs(highlights[3] - 1) < 0.001 && abs(highlights[4] - 1) < 0.001)
    // A clipped highlight stays white, without a cast, when exposure is pulled down or the white balance moves.
    let clipped = slog3Row([SIMD3(repeating: 11.6)])
    for stops in [-1.0, -2, -4] {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = .neutral
        grade.picture.exposure = stops
        #expect(engine.readRow(engine.render(clipped, with: grade))[0].min() > 0.995, "\(stops) EV")
    }
    var corrected = Grade()
    corrected.input = .slog3Cine
    corrected.autoMode = .auto
    corrected.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: -1,
                                              gains: SIMD3(0.92, 1, 1.08), blackPoint: 0)
    let white = engine.readRow(engine.render(clipped, with: corrected))[0]
    #expect(white.min() > 0.995 && white.max() - white.min() < 0.002)
}

// MARK: - Oklab saturation, vibrance and the soft gamut knee

@Test(.fastTest, .timeLimit(.minutes(1))) func saturationAndVibranceScaleOklabChromaAtConstantLightnessAndHue() {
    let engine = GradeEngine()
    let muted = SIMD3<Float>(0.5, 0.45, 0.42)
    let vivid: [SIMD3<Float>] = [SIMD3(0.9, 0.25, 0.1), SIMD3(0.2, 0.3, 0.75), SIMD3(0.3, 0.7, 0.35), SIMD3(0.1, 0.9, 0.2)]
    let source = pixelRow([muted] + vivid)
    func render(_ amount: Double) -> [SIMD3<Float>] {
        var adjustments = PictureAdjustments()
        adjustments.saturation = amount
        return engine.readRow(engine.adjustPicture(source, with: adjustments))
    }
    let a = ColourReference.oklch(muted)
    for (amount, gain) in [(0.5, Float(1.5)), (1.0, 2.0)] {
        let b = ColourReference.oklch(render(amount)[0])
        #expect(abs(b.chroma / a.chroma - gain) < 0.03)
        #expect(abs(b.lightness - a.lightness) < 0.003 && hueDistance(a.hue, b.hue) < 1)
    }
    // Full desaturation lands on the neutral of equal Oklab lightness.
    for (input, output) in zip([muted] + vivid, render(-1)) {
        #expect(output.max() - output.min() < 0.003)
        #expect(abs(ColourReference.oklch(output).lightness - ColourReference.oklch(input).lightness) < 0.004)
    }
    // A boost on vivid colours approaches the gamut boundary along its hue line: in range, never less
    // chroma than before, and more chroma for more saturation.
    var previous = vivid.map { ColourReference.oklch($0).chroma }
    for step in 1...10 {
        let out = render(Double(step) / 10)
        for (index, colour) in vivid.enumerated() {
            let before = ColourReference.oklch(colour), after = ColourReference.oklch(out[index + 1])
            #expect(out[index + 1].min() >= -0.001 && out[index + 1].max() <= 1.001)
            #expect(after.chroma >= before.chroma * 0.995)
            #expect(after.chroma >= previous[index] - 0.002)
            #expect(hueDistance(before.hue, after.hue) < 1.5 && abs(after.lightness - before.lightness) < 0.004)
            previous[index] = after.chroma
        }
    }

    // Vibrance does the same by how muted a colour is. Skin gets 40% of the boost, vivid colours little, a primary none.
    let skin: [SIMD3<Float>] = [SIMD3(0.78, 0.57, 0.46), SIMD3(0.62, 0.44, 0.35), SIMD3(0.22, 0.15, 0.12)]
    let mutedColours: [SIMD3<Float>] = [SIMD3(0.42, 0.47, 0.55), SIMD3(0.45, 0.52, 0.42)]
    for value in skin { #expect(ColourReference.skinKey(value) > 0.95) }
    for value in mutedColours { #expect(ColourReference.skinKey(value) < 0.05) }
    let colours = skin + mutedColours + [SIMD3(0.9, 0.25, 0.1), SIMD3(1, 0, 0), SIMD3(0.2, 0.3, 0.75), SIMD3(0.3, 0.7, 0.35)]
    func vibrance(_ amount: Double, _ pixels: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var adjustments = PictureAdjustments()
        adjustments.vibrance = amount
        return engine.readRow(engine.adjustPicture(pixelRow(pixels), with: adjustments))
    }
    func gains(_ amount: Double) -> [Float] {
        zip(colours, vibrance(amount, colours)).map { colour, output in
            let before = ColourReference.oklch(colour), after = ColourReference.oklch(output)
            #expect(abs(before.lightness - after.lightness) < 0.004 && output.min() >= 0 && output.max() <= 1.001)
            if after.chroma > 0.02 { #expect(hueDistance(before.hue, after.hue) < 1.5, "\(colour) at \(amount)") }
            return after.chroma / before.chroma
        }
    }
    let boost = gains(1)
    for gain in boost[0..<3] { #expect(gain > 1.15 && gain < 1.3) }
    for gain in boost[3..<5] { #expect(gain > 1.65 && gain < 1.9) }
    #expect(boost[5] > 1 && boost[5] < 1.2 && abs(boost[6] - 1) < 0.01)
    // Reducing it doesn't protect skin.
    let cut = gains(-1)
    for gain in cut[0..<3] { #expect(gain < 0.5) }
    #expect(cut[3] < 0.25 && cut[5] > 0.8)
    // Along one hue, a more saturated colour stays the more saturated one.
    let sweep = (0...64).map { SIMD3(repeating: 0.5) + (SIMD3<Float>(0.95, 0.3, 0.12) - 0.5) * (Float($0) / 64) }
    for amount in [-1.0, -0.5, 0.5, 1] {
        let chroma = vibrance(amount, sweep).map { ColourReference.oklch($0).chroma }
        for (lower, upper) in zip(chroma, chroma.dropFirst()) { #expect(upper >= lower - 0.0015) }
    }
}

// MARK: - RAW scene development

@Test(.fastTest, .timeLimit(.minutes(1))) func linearRawLightRendersThroughTheSceneCurve() {
    let engine = GradeEngine()
    // Colour-managed linear light, as a developed RAW arrives (PreviewMedia keeps it in extended linear sRGB),
    // including deep shadow and light above 1. The scene kernel must read this light itself.
    let light: [SIMD3<Float>] = [SIMD3(repeating: 0.18), SIMD3(repeating: 0.005), SIMD3(repeating: 1.6),
                                 SIMD3(1.4, 0.9, 0.5), SIMD3(0.09, 0.05, 0.03), SIMD3(0.02, 0.06, 0.12),
                                 SIMD3(repeating: 0.7), SIMD3(repeating: 0.011)]
    let values: [Float] = light.flatMap { [$0.x, $0.y, $0.z, 1] }
    let source = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                         bytesPerRow: values.count * 4, size: CGSize(width: light.count, height: 1), format: .RGBAf,
                         colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
    // The working-space value of that light follows the CoreMedia709 profile (about gamma 1.96), so the camera
    // BT.709 inverse OETF misreads it: about twice the light at 0.011. The checks below separate the two readings.
    let working = engine.readRow(source)
    let misread = working.map(ColourReference.linear)
    #expect(misread[7].x > light[7].x * 1.6, "working code \(working[7].x) decodes to \(misread[7].x)")
    for (exposure, highlights) in [(0.0, 0.0), (0.7, -1.0), (-1.0, 1.0)] {
        var grade = Grade()
        grade.input = .cameraRaw
        grade.autoMode = .off
        grade.picture.exposure = exposure
        grade.picture.highlights = highlights
        let development = SceneDevelopment(grade: grade, auto: nil)
        let gpu = engine.readRow(engine.render(source, with: grade))
        for (index, output) in gpu.enumerated() {
            #expect(largestDifference(output, development.reference(light[index])) < 0.005, "\(index): \(output)")
        }
        // The misreading renders the 0.011 shadow visibly brighter than the light it carries.
        #expect(development.reference(misread[7]).x > development.reference(light[7]).x * 1.2)
        if exposure == 0, highlights == 0 {
            // Independent of the kernel mirror: the scene rendering of the original linear triples.
            let rendering = SceneRendering(grade.rendering, sceneWhite: SceneRendering.rawWhite)
            for (index, output) in gpu.enumerated() {
                #expect(largestDifference(output, rendering.display(light[index])) < 0.005, "\(index): \(output)")
            }
            #expect(abs(gpu[0].x - 0.409) < 0.004)
            // The RAW white renders as display white rather than light gray.
            #expect(gpu[2].min() > 0.995)
        }
    }
    // Control: S-Log3 code 420 is numerical camera code, and its 18% gray renders to the same 0.409.
    var log = Grade()
    log.input = .slog3Cine
    log.autoMode = .off
    #expect(abs(engine.readRow(engine.render(pixelRow([SIMD3(repeating: 420.0 / 1023)]), with: log))[0].x
                - 0.409) < 0.004)
    // Normalizing for Auto returns the scene light, which Auto reads with its documented working-code decode.
    var grade = Grade()
    grade.input = .cameraRaw
    let normalized = engine.readRow(engine.normalize(source, with: grade))
    for (index, value) in normalized.enumerated() where light[index].max() <= 1 {
        let decoded = ColourReference.linear(value)
        #expect(largestDifference(decoded, light[index]) < min(0.003, max(0.0005, 0.03 * light[index].max())), "\(index): \(decoded)")
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func sonyRawDevelopsToLinearSceneLight() throws {
    let url = repositoryRoot.appending(path: "Samples/Extra/Sony-RX100V-Flower.ARW")
    let engine = GradeEngine()
    let display = try engine.openStill(url, preview: true)
    let scene = try engine.openStill(url, preview: true, input: .cameraRaw)
    #expect(display.extent == scene.extent)
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    func luminance(_ image: CIImage) -> (median: Float, peak: Float) {
        let small = image.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": 256 / image.extent.width])
        let rect = small.extent.integral
        var pixels = [Float](repeating: 0, count: Int(rect.width) * Int(rect.height) * 4)
        engine.context.render(small, toBitmap: &pixels, rowBytes: Int(rect.width) * 16, bounds: rect, format: .RGBAf,
                              colorSpace: linear)
        var values: [Float] = []
        var peak: Float = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            values.append(0.2126 * pixels[index] + 0.7152 * pixels[index + 1] + 0.0722 * pixels[index + 2])
            peak = max(peak, pixels[index], pixels[index + 1], pixels[index + 2])
        }
        values.sort()
        return (values[values.count / 2], peak)
    }
    let boosted = luminance(display), sceneLight = luminance(scene)
    // Without the global tone curve the median is darker; probed 0.095 against 0.179 at a 600 px preview.
    #expect(sceneLight.median < boosted.median * 0.8)
    #expect(sceneLight.median > boosted.median * 0.3)
    // Extended range keeps some headroom (probed peak 1.56), well under twice display white. The lower bound
    // rejects a development clipped at display white.
    #expect(sceneLight.peak > 1.1, "peak \(sceneLight.peak)")
    #expect(sceneLight.peak < 2)

    var grade = Grade()
    grade.input = .cameraRaw
    grade.autoMode = .off
    let rendered = engine.render(scene, with: grade)
    let row = engine.readRow(rendered.cropped(to: CGRect(x: 0, y: rendered.extent.midY.rounded(.down),
                                                  width: rendered.extent.width, height: 1)))
    #expect(row.allSatisfy { $0.min() >= -0.001 && $0.max() <= 1.001 })
}

// MARK: - Grain

@Test(.fastTest, .timeLimit(.minutes(1))) func exportsAddGrainAtOutputResolution() throws {
    // A small picture enlarged six times into 1080p gets grain sized for 1080p, not enlarged source grain.
    let engine = GradeEngine()
    let source = flatPicture(SIMD3(repeating: 0.45), in: CGRect(x: 0, y: 0, width: 320, height: 180))
    var grade = Grade()
    grade.autoMode = .off
    grade.styleLayers = [.init(styleKey: "natural", texture: StyleTexture(grain: 1))]
    let plan = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/synthetic.mp4"), preset: "youtube-1080p",
                                                  settings: [:])
        .resolve(bounds: source.extent, grade: Grade(), aspect: "keep", ext: "mp4")
    #expect(plan.width == 1920 && plan.height == 1080)
    let frame = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true, time: 0.5)
    let values = engine.readPixels(frame, in: CGRect(x: 896, y: 540, width: 128, height: 1)).map(\.x)
    let mean = values.reduce(0, +) / Float(values.count)
    let centred = values.map { $0 - mean }
    let energy = centred.reduce(0) { $0 + $1 * $1 }
    let correlation = zip(centred, centred.dropFirst()).reduce(Float(0)) { $0 + $1.0 * $1.1 } / energy
    #expect(energy > 0)
    // Native 1080p grain measures 0.15-0.8; six-times enlarged grain exceeds 0.9.
    #expect(correlation < 0.8, "neighbour correlation \(correlation)")
    // The preview of the same plan places grain the same way.
    let preview = ProductionExport.renderPreview(source, plan: plan, grade: grade, engine: engine, time: 0.5)
    #expect(engine.readPixels(preview, in: CGRect(x: 0, y: 540, width: 1920, height: 1))
            == engine.readPixels(frame, in: CGRect(x: 0, y: 540, width: 1920, height: 1)))

    // Grain changes from frame to frame and is the same whenever a frame is drawn again, by any engine. A still has one pattern.
    let window = CGRect(x: 0, y: 540, width: 1920, height: 1)
    let row = engine.readPixels(frame, in: window)
    let other = GradeEngine()
    let again = ProductionExport.render(source, plan: plan, grade: grade, engine: other, opaque: true, time: 0.5)
    #expect(other.readPixels(again, in: window) == row)
    let next = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true, time: 0.5 + 1.0 / 24)
    #expect(zip(row, engine.readPixels(next, in: window)).count { abs($0.x - $1.x) > 0.005 } > row.count / 2)
    let line = CGRect(x: 0, y: 90, width: 320, height: 1)
    let still = engine.readPixels(engine.render(source, with: grade), in: line)
    #expect(still == other.readPixels(other.render(source, with: grade), in: line))
    // A layer that is switched off adds none.
    var off = grade
    off.styleLayers[0].enabled = false
    let clean = engine.readPixels(source, in: line)
    #expect(still != clean && engine.readPixels(engine.render(source, with: off), in: line) == clean)

    // Grain lies on the delivered frame: a crop gets the grain of a picture of the crop's size, and straightening
    // turns the picture but not its grain.
    let large = flatPicture(SIMD3(repeating: 0.45), in: CGRect(x: 0, y: 0, width: 800, height: 600))
    func worst(_ a: CIImage, _ b: CIImage, in rect: CGRect) -> Float {
        zip(engine.readPixels(a, in: rect), engine.readPixels(b, in: rect)).map { simd_reduce_max(simd_abs($0 - $1)) }.max()!
    }
    var cropped = grade
    cropped.cropRectangle = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    let small = flatPicture(SIMD3(repeating: 0.45), in: CGRect(x: 0, y: 0, width: 400, height: 300))
    #expect(worst(engine.render(large, with: cropped), engine.render(small, with: grade),
                  in: CGRect(x: 0, y: 140, width: 400, height: 20)) < 0.001)
    var straightened = grade
    straightened.geometry.straighten = 7
    let turned = engine.render(large, with: straightened)
    let upright = flatPicture(SIMD3(repeating: 0.45), in: CGRect(origin: .zero, size: turned.extent.size))
    #expect(worst(turned, engine.render(upright, with: grade),
                  in: CGRect(x: (turned.extent.midX - 64).rounded(), y: turned.extent.midY.rounded(), width: 128, height: 8)) < 0.002)
}
