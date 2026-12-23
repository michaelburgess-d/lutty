import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

private func makePatchImage(_ patches: [SIMD3<Float>], height: Int = 4) -> CIImage {
    let width = patches.count
    var floats: [Float] = []
    floats.reserveCapacity(width * height * 4)
    for _ in 0..<height {
        for p in patches {
            floats.append(contentsOf: [p.x, p.y, p.z, 1])
        }
    }
    return CIImage(
        bitmapData: floats.withUnsafeBufferPointer { Data(buffer: $0) },
        bytesPerRow: width * 16,
        size: CGSize(width: width, height: height),
        format: .RGBAf,
        colorSpace: GradeEngine.rec709
    )
}

private func makeUniformImage(_ color: SIMD3<Float>, width: Int = 64, height: Int = 36) -> CIImage {
    let row = [Float](repeating: 0, count: width * 4)
    var floats = [Float]()
    floats.reserveCapacity(row.count * height)
    for _ in 0..<(width * height) {
        floats.append(contentsOf: [color.x, color.y, color.z, 1])
    }
    return CIImage(
        bitmapData: floats.withUnsafeBufferPointer { Data(buffer: $0) },
        bytesPerRow: width * 16,
        size: CGSize(width: width, height: height),
        format: .RGBAf,
        colorSpace: GradeEngine.rec709
    )
}

private func readRowPixels(_ image: CIImage, row: Int = 0, engine: GradeEngine) -> [SIMD3<Float>] {
    let width = Int(image.extent.width)
    var floats = [Float](repeating: 0, count: width * 4)
    let rect = CGRect(x: image.extent.minX, y: image.extent.minY + CGFloat(row), width: CGFloat(width), height: 1)
    engine.context.render(image, toBitmap: &floats, rowBytes: width * 16, bounds: rect,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<width).map { SIMD3(floats[$0 * 4], floats[$0 * 4 + 1], floats[$0 * 4 + 2]) }
}

private func readFloatPixel(_ image: CIImage, x: Int, y: Int, engine: GradeEngine) -> SIMD3<Float> {
    var floats = [Float](repeating: 0, count: 4)
    let rect = CGRect(x: image.extent.minX + CGFloat(x), y: image.extent.minY + CGFloat(y), width: 1, height: 1)
    engine.context.render(image, toBitmap: &floats, rowBytes: 16, bounds: rect,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return SIMD3(floats[0], floats[1], floats[2])
}

private func maxChannelDiff(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
    zip(a, b).map { simd_reduce_max(simd_abs($0 - $1)) }.max() ?? .infinity
}

private func darktableExposureStyle(ev: Float = 1) throws -> Cube {
    var params = Data()
    for word in [UInt32(0), Float(0).bitPattern, ev.bitPattern, Float(50).bitPattern, Float(-4).bitPattern, 0] {
        withUnsafeBytes(of: word.littleEndian) { params.append(contentsOf: $0) }
    }
    let hex = params.map { String(format: "%02x", $0) }.joined()
    let xml = """
    <darktable_style version="1.0"><info><name>Scene Exposure</name></info><style>
    <plugin><num>0</num><module>6</module><operation>exposure</operation><op_params>\(hex)</op_params>
    <enabled>1</enabled><blendop_params></blendop_params><multi_priority>0</multi_priority></plugin>
    </style></darktable_style>
    """
    return try StylePresets.darktable(Data(xml.utf8), name: "Scene Exposure", library: [])
}

private func writeSyntheticPNG(to url: URL, image: CIImage, engine: GradeEngine) throws {
    guard let cgImage = engine.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw LuttyError.message("Could not write synthetic PNG.")
    }
    CGImageDestinationAddImage(destination, cgImage, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw LuttyError.message("Could not finalize synthetic PNG.")
    }
}

@Suite(.timeLimit(.minutes(2)))
struct AdjustmentBrushTests {

    @Test(.fastTest) func tonalRGBMonotonicRampsAndGPUReferenceParity() {
        let engine = GradeEngine()
        let ramp = (0...160).map { Float($0) / 100.0 } // 0.00 ... 1.60 (SDR + HDR)
        let source = makePatchImage(ramp.map { SIMD3(repeating: $0) })

        var rgb = TonalRGBAdjustments()
        rgb.all = TonalRGBChannelOffsets(red: 0.2, green: -0.1, blue: 0.15)
        rgb.shadows = TonalRGBChannelOffsets(red: 0.6, green: 0.1, blue: -0.4)
        rgb.midtones = TonalRGBChannelOffsets(red: -0.25, green: 0.35, blue: 0.1)
        rgb.highlights = TonalRGBChannelOffsets(red: 0.5, green: -0.5, blue: 0.4)

        var picture = PictureAdjustments()
        picture.exposure = 0.25
        picture.contrast = 0.2
        picture.vibrance = 0.3
        picture.rgb = rgb

        let gpuTonal = readRowPixels(engine.applyTonalRGB(source, with: rgb), engine: engine)
        let cpuTonal = ramp.map { ColourReference.tonalRGB(SIMD3(repeating: $0), rgb) }
        #expect(maxChannelDiff(gpuTonal, cpuTonal) < 0.002)

        let gpuPicture = readRowPixels(engine.adjustPicture(source, with: picture, includeVignette: false), engine: engine)
        let cpuPicture = ramp.map { ColourReference.picture(SIMD3(repeating: $0), picture) }
        #expect(maxChannelDiff(gpuPicture, cpuPicture) < 0.002)

        // Smooth monotonic ramp for both positive and negative extreme RGB boosts, preserving HDR > 1.
        for boost in [1.0, -1.0] {
            var extreme = TonalRGBAdjustments()
            extreme.all.red = boost
            extreme.highlights.red = boost * 0.5
            let out = readRowPixels(engine.applyTonalRGB(source, with: extreme), engine: engine)
            for i in 1..<out.count {
                #expect(out[i].x >= out[i - 1].x - 1e-4)
            }
            if boost > 0 {
                #expect(out.last!.x > 1.5)
            }
        }

        // A colour outside sRGB has a channel below zero, which still goes up and down with the slider.
        let wide = SIMD3<Float>(-0.12, 0.45, 0.85)
        var reds: [Float] = []
        for offset in [-1.0, 0, 1] {
            var shifted = TonalRGBAdjustments()
            shifted.all.red = offset
            let gpu = readRowPixels(engine.applyTonalRGB(makePatchImage([wide]), with: shifted), engine: engine)[0].x
            #expect(abs(gpu - ColourReference.tonalRGB(wide, shifted).x) < 0.002, "Offset \(offset)")
            reds.append(gpu)
        }
        #expect(reds[0] < reds[1] && reds[1] < reds[2])
    }

    @Test(.fastTest) func moveAdjustmentsPixelEquivalenceLegacyLookSceneAndUndo() throws {
        let engine = GradeEngine()
        let patches: [SIMD3<Float>] = [
            SIMD3(0.08, 0.08, 0.08),
            SIMD3(0.25, 0.35, 0.45),
            SIMD3(0.50, 0.42, 0.36),
            SIMD3(0.82, 0.78, 0.70),
        ]
        let source = makePatchImage(patches, height: 8)

        // 3a. Display SDR + RGB + legacy non-scene look promotion.
        var displayGrade = Grade()
        displayGrade.autoMode = .off
        displayGrade.picture.exposure = 0.5
        displayGrade.picture.contrast = 0.25
        displayGrade.picture.saturation = 0.2
        displayGrade.picture.rgb.shadows.red = 0.4
        displayGrade.picture.rgb.highlights.blue = -0.3
        displayGrade.picture.vignette = 0.3
        displayGrade.look = Cube(stock: .warm)
        displayGrade.strength = 0.7
        displayGrade.styleLayers = [StyleLayerDecision(name: "Cool", styleKey: StockLook.cool.rawValue, strength: 0.25)]

        let displayPlan = AdjustmentBrushTransfer.plan(for: displayGrade)
        #expect(displayPlan.canMoveAny)
        #expect(displayPlan.globalOnlyControls.map(\.control) == [.vignette])
        #expect(Set(displayPlan.eligibleControls) == [.exposure, .contrast, .saturation, .rgb])

        let beforePixels = readRowPixels(engine.render(source, with: displayGrade), row: 4, engine: engine)
        let (movedDisplay, brushID) = try AdjustmentBrushTransfer.move(
            Set(displayPlan.eligibleControls),
            in: displayGrade,
            fillMask: true,
            layerName: "Moved"
        )
        #expect(movedDisplay.look == nil)
        #expect(movedDisplay.picture.exposure == 0 && movedDisplay.picture.contrast == 0 && movedDisplay.picture.rgb.isIdentity)
        #expect(movedDisplay.picture.vignette == 0.3)
        #expect(movedDisplay.styleLayers.count == 3)
        #expect(movedDisplay.styleLayers[0].id == brushID && movedDisplay.styleLayers[0].mask == .inverseBrush)
        #expect(movedDisplay.styleLayers[1].styleKey == StockLook.warm.rawValue && movedDisplay.styleLayers[1].strength == 0.7)

        let afterPixels = readRowPixels(engine.render(source, with: movedDisplay), row: 4, engine: engine)
        #expect(maxChannelDiff(beforePixels, afterPixels) < 0.002)

        // Single-step EditHistory undo restores global picture, stack and legacy look.
        var history = EditHistory()
        let mediaURL = URL(fileURLWithPath: "/tmp/test-move.png")
        let recorded = history.record(
            [EditHistoryChange(media: mediaURL, before: displayGrade, after: movedDisplay)],
            label: "Move Adjustments to Brush",
            scope: .styles
        )
        #expect(recorded)
        let performed = history.perform(.undo, current: { _ in movedDisplay }, currentMark: { _ in .unmarked })
        let undone = try #require(performed)
        let restored = try #require(undone.grades[mediaURL])
        #expect(restored.picture == displayGrade.picture)
        #expect(restored.styleLayers == displayGrade.styleLayers)
        #expect(restored.look?.id == displayGrade.look?.id && restored.strength == displayGrade.strength)

        // 3b. Rejection of non-commuting subsets & coupled stage-3 splits.
        #expect(AdjustmentBrushTransfer.validateSelection([.exposure], in: displayGrade) != nil) // contrast runs later
        #expect(AdjustmentBrushTransfer.validateSelection([.rgb], in: displayGrade) == nil)     // rgb runs last among active

        var coupledGrade = Grade()
        coupledGrade.picture.highlights = -0.4
        coupledGrade.picture.shadows = 0.5
        #expect(AdjustmentBrushTransfer.validateSelection([.highlights], in: coupledGrade) != nil)
        #expect(AdjustmentBrushTransfer.validateSelection([.highlights, .shadows], in: coupledGrade) == nil)

        // 3c. rendersScene (S-Log3) keeps 6 scene controls + vignette global and moves post-render controls cleanly.
        var logGrade = Grade()
        logGrade.input = .slog3Cine
        logGrade.autoMode = .off
        logGrade.picture.exposure = 0.4
        logGrade.picture.warmth = 0.2
        logGrade.picture.tint = -0.1
        logGrade.picture.contrast = 0.2
        logGrade.picture.highlights = -0.3
        logGrade.picture.shadows = 0.3
        logGrade.picture.vignette = 0.2
        logGrade.picture.brilliance = 0.3
        logGrade.picture.saturation = 0.25
        logGrade.picture.rgb.midtones.red = 0.35

        let logPlan = AdjustmentBrushTransfer.plan(for: logGrade)
        #expect(Set(logPlan.globalOnlyControls.map(\.control)) == [.exposure, .warmth, .tint, .contrast, .highlights, .shadows, .vignette])
        #expect(Set(logPlan.eligibleControls) == [.brilliance, .saturation, .rgb])

        let logBefore = readRowPixels(engine.render(source, with: logGrade), row: 4, engine: engine)
        let (logMoved, _) = try AdjustmentBrushTransfer.move(Set(logPlan.eligibleControls), in: logGrade, fillMask: true)
        let logAfter = readRowPixels(engine.render(source, with: logMoved), row: 4, engine: engine)
        #expect(maxChannelDiff(logBefore, logAfter) < 0.002)

        // 3d. Creative slot with sceneLookGain rejects all controls.
        let sceneStyle = try darktableExposureStyle(ev: 1)
        var sceneSlotGrade = Grade()
        sceneSlotGrade.input = .slog3Cine
        sceneSlotGrade.autoMode = .off
        sceneSlotGrade.look = sceneStyle
        sceneSlotGrade.strength = 1
        sceneSlotGrade.picture.saturation = 0.3
        sceneSlotGrade.picture.rgb.all.red = 0.2
        let blockedPlan = AdjustmentBrushTransfer.plan(for: sceneSlotGrade)
        #expect(!blockedPlan.canMoveAny)
        #expect(blockedPlan.globalOnlyControls.count == 2)
        #expect(AdjustmentBrushTransfer.validateSelection([.saturation], in: sceneSlotGrade) != nil)

        // 3e. What Auto or a shot's own grade changes has to stay on the whole picture, with everything that runs before it.
        var biased = Grade()
        biased.autoMode = .auto
        biased.autoBias = try AutoBias(offsets: [.contrast: 0.25])
        biased.picture.exposure = 0.4
        biased.picture.contrast = 0.1
        biased.picture.saturation = 0.2
        biased.picture.rgb.all.red = 0.15
        // Highlights and shadows are one step, so a change to either holds both back.
        var paired = Grade()
        paired.autoMode = .auto
        paired.autoBias = try AutoBias(offsets: [.shadows: 0.2])
        paired.picture.highlights = -0.3
        paired.picture.saturation = 0.2
        var switchedOff = paired
        switchedOff.autoMode = .off
        let shot = UUID()
        var perShot = Grade()
        perShot.autoMode = .off
        perShot.picture.exposure = 0.3
        perShot.picture.blackPoint = 0.1
        perShot.picture.rgb.all.blue = 0.2
        var delta = ShotPictureDelta()
        try delta.set(0.15, for: .blackPoint)
        try perShot.shotGrades.setPictureDelta(delta, for: shot)
        var missingStyle = Grade()
        missingStyle.autoMode = .off
        missingStyle.unresolvedCreativeStyle = "/missing/custom.cube"
        missingStyle.picture.saturation = 0.3
        let held: [(name: String, grade: Grade, stays: Set<AdjustmentBrushTransfer.Control>, moves: Set<AdjustmentBrushTransfer.Control>)] = [
            ("Auto", biased, [.exposure, .contrast], [.saturation, .rgb]),
            ("Auto on one of a pair", paired, [.highlights], [.saturation]),
            ("Auto switched off", switchedOff, [], [.highlights, .saturation]),
            ("a shot's own grade", perShot, [.exposure, .blackPoint], [.rgb]),
            ("a missing style", missingStyle, [.saturation], []),
        ]
        for (name, grade, stays, moves) in held {
            let plan = AdjustmentBrushTransfer.plan(for: grade)
            #expect(Set(plan.globalOnlyControls.map(\.control)) == stays, "\(name)")
            #expect(Set(plan.eligibleControls) == moves, "\(name)")
            for control in stays { #expect(AdjustmentBrushTransfer.validateSelection([control], in: grade) != nil, "\(name): \(control)") }
            if !moves.isEmpty { #expect(AdjustmentBrushTransfer.validateSelection(moves, in: grade) == nil, "\(name)") }
        }
        let shotMoved = try AdjustmentBrushTransfer.move([.rgb], in: perShot, fillMask: true).grade
        #expect(maxChannelDiff(readRowPixels(engine.render(source, with: perShot, pictureOwner: shot), engine: engine),
                               readRowPixels(engine.render(source, with: shotMoved, pictureOwner: shot), engine: engine)) < 0.002)

        // 3f. A style from a file moves into the stack with its strength and its file.
        let lut = try Cube(text: "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n", name: "Custom")
        var custom = Grade()
        custom.autoMode = .off
        custom.look = lut
        custom.strength = 0.8
        custom.picture.exposure = 0.35
        let promoted = try AdjustmentBrushTransfer.move([.exposure], in: custom, fillMask: true, lookStyleKey: "/tmp/custom.cube").grade
        #expect(promoted.look == nil && promoted.unresolvedCreativeStyle == nil)
        #expect(promoted.layerStyles["/tmp/custom.cube"]?.id == lut.id)
        #expect(promoted.styleLayers.map(\.styleKey) == [nil, "/tmp/custom.cube"])
        #expect(promoted.styleLayers.last?.strength == 0.8)
    }

    @Test(.fastTest) func hybridLocalMaskRenderingStrengthSmartPairSceneBloomAndExportParity() async throws {
        let engine = GradeEngine()
        let width = 64
        let height = 36
        let base = SIMD3<Float>(0.42, 0.40, 0.38)
        let source = makeUniformImage(base, width: width, height: height)
        let resolve: (String) -> Cube? = { StockLook(rawValue: $0).map(Cube.init(stock:)) }

        var localAdj = PictureAdjustments()
        localAdj.exposure = 0.6
        localAdj.saturation = 0.25

        // 1. Whole-frame hybrid combines adjustments + style + texture and scales smoothly with strength.
        let adjOnly = StyleLayerDecision(name: "Adj", adjustments: localAdj)
        let styleOnly = StyleLayerDecision(name: "Warm", styleKey: StockLook.warm.rawValue)
        let hybridFull = StyleLayerDecision(
            name: "Hybrid",
            styleKey: StockLook.warm.rawValue,
            strength: 1.0,
            texture: StyleTexture(grain: 0.4),
            adjustments: localAdj
        )
        let hybridHalf = StyleLayerDecision(
            name: "HybridHalf",
            styleKey: StockLook.warm.rawValue,
            strength: 0.5,
            texture: StyleTexture(grain: 0.4),
            adjustments: localAdj
        )
        let hybridZero = StyleLayerDecision(
            name: "HybridZero",
            styleKey: StockLook.warm.rawValue,
            strength: 0.0,
            texture: StyleTexture(grain: 0.4),
            adjustments: localAdj
        )

        let pAdjOnly = readFloatPixel(engine.applyStyleLayers(source, layers: [adjOnly], resolve: resolve), x: 32, y: 18, engine: engine)
        let pStyleOnly = readFloatPixel(engine.applyStyleLayers(source, layers: [styleOnly], resolve: resolve), x: 32, y: 18, engine: engine)
        let fullResult = engine.applyStyleLayers(source, layers: [hybridFull], bloomsFromSceneLight: false, resolve: resolve)
        let halfResult = engine.applyStyleLayers(source, layers: [hybridHalf], bloomsFromSceneLight: false, resolve: resolve)
        let zeroResult = engine.applyStyleLayers(source, layers: [hybridZero], bloomsFromSceneLight: false, resolve: resolve)
        let pHybridFull = readFloatPixel(fullResult.image, x: 32, y: 18, engine: engine)
        let pHybridHalf = readFloatPixel(halfResult.image, x: 32, y: 18, engine: engine)
        let pHybridZero = readFloatPixel(zeroResult.image, x: 32, y: 18, engine: engine)

        #expect(simd_reduce_max(simd_abs(pHybridFull - pAdjOnly)) > 0.02)
        #expect(simd_reduce_max(simd_abs(pHybridFull - pStyleOnly)) > 0.05)
        #expect(simd_reduce_max(simd_abs(pHybridZero - base)) < 1e-5)
        let expectedHalf = base + (pHybridFull - base) * 0.5
        #expect(simd_reduce_max(simd_abs(pHybridHalf - expectedHalf)) < 0.002)
        #expect(fullResult.grain != nil && halfResult.grain != nil && zeroResult.grain == nil)

        // 2. Brush-masked hybrid edits inside the stroke and leaves outside untouched (0 diff).
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.24, hardness: 1.0)
        let brushedHybrid = StyleLayerDecision(
            name: "Brushed Hybrid",
            styleKey: StockLook.warm.rawValue,
            strength: 0.85,
            mask: .brush,
            strokes: [stroke],
            adjustments: localAdj
        )
        let brushedRendered = engine.applyStyleLayers(source, layers: [brushedHybrid], resolve: resolve)
        let brushedInside = readFloatPixel(brushedRendered, x: 16, y: 9, engine: engine)
        let brushedOutside = readFloatPixel(brushedRendered, x: 52, y: 28, engine: engine)
        #expect(simd_reduce_max(simd_abs(brushedInside - base)) > 0.1)
        #expect(simd_reduce_max(simd_abs(brushedOutside - base)) == 0)
        // The other way round the stroke takes the edit off.
        var brushedOut = brushedHybrid
        brushedOut.mask = .inverseBrush
        let around = engine.applyStyleLayers(source, layers: [brushedOut], resolve: resolve)
        #expect(simd_reduce_max(simd_abs(readFloatPixel(around, x: 16, y: 9, engine: engine) - base)) < 1e-4)
        #expect(simd_reduce_max(simd_abs(readFloatPixel(around, x: 52, y: 28, engine: engine) - brushedInside)) < 0.002)

        // 3. Complementary inverted smart-mask pair with hybrid layers.
        var mattePixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<(width / 2) {
                mattePixels[y * width + x] = 255
            }
        }
        let matteImage = try #require(SmartMatteResult.makeGray8Image(pixels: mattePixels, width: width, height: height))
        let subjectConfig = SmartMaskConfig(kind: .subject)
        let bgConfig = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(invert: true))
        var mattes = SmartMatteSet()
        mattes.insert(SmartMatte(key: "half", image: matteImage, instanceCount: 1, coverage: 0.5), for: subjectConfig.identity)

        var bgAdj = PictureAdjustments()
        bgAdj.exposure = -0.5
        let fgHybrid = StyleLayerDecision(
            name: "FG Hybrid",
            styleKey: StockLook.warm.rawValue,
            strength: 0.9,
            mask: .smart,
            smartMask: subjectConfig,
            adjustments: localAdj
        )
        let bgHybrid = StyleLayerDecision(
            name: "BG Hybrid",
            styleKey: StockLook.cool.rawValue,
            strength: 0.8,
            mask: .smart,
            smartMask: bgConfig,
            adjustments: bgAdj
        )
        #expect(GradeEngine.areComplementarySmartPair(fgHybrid, bgHybrid))
        let paired = engine.applyStyleLayers(source, layers: [fgHybrid, bgHybrid], mattes: mattes, resolve: resolve)
        let soloFG = engine.applyStyleLayers(source, layers: [fgHybrid], mattes: mattes, resolve: resolve)
        let soloBG = engine.applyStyleLayers(source, layers: [bgHybrid], mattes: mattes, resolve: resolve)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(paired, x: 10, y: 18, engine: engine) -
            readFloatPixel(soloFG, x: 10, y: 18, engine: engine)
        )) < 0.002)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(paired, x: 54, y: 18, engine: engine) -
            readFloatPixel(soloBG, x: 54, y: 18, engine: engine)
        )) < 0.002)

        // Where such a pair meets there is no seam. The two masks add up to the whole picture, with soft edges and strokes
        // on both of them, and each layer changes the original picture and not the other layer's result.
        let strokes = [
            StyleBrushStroke(points: [StyleMaskPoint(x: 0.80, y: 0.50)], radius: 0.14, hardness: 0.7),
            StyleBrushStroke(points: [StyleMaskPoint(x: 0.35, y: 0.50)], radius: 0.12, hardness: 0.7, erases: true),
        ]
        let guide = ViewerParityFixtures.chart(width: width, height: height)
        for fineEdges in [false, true] {
            let coverage = try [false, true].map { invert in
                var layer = fgHybrid
                layer.strokes = strokes
                layer.smartMask?.refinement = SmartMaskRefinement(invert: invert, feather: 0.25, expand: 0.08, fineEdges: fineEdges,
                                                                  cleanBlack: 0.05, cleanWhite: 0.05)
                guard case .mask(let mask) = GradeEngine.coverage(of: layer, extent: guide.extent, mattes: mattes, guideSource: guide) else {
                    throw LuttyError.message("No mask")
                }
                return ViewerParityFixtures.pixels(mask, in: guide.extent, engine: engine).map(\.x)
            }
            #expect(coverage[0].contains { $0 > 0.2 && $0 < 0.8 })
            #expect(zip(coverage[0], coverage[1]).allSatisfy { abs($0 + $1 - 1) < 0.01 }, "Fine edges: \(fineEdges)")
        }
        let halfway = try #require(SmartMatteResult.makeGray8Image(pixels: [UInt8](repeating: 128, count: width * height),
                                                                   width: width, height: height))
        var softMattes = SmartMatteSet()
        softMattes.insert(SmartMatte(key: "halfway", image: halfway, instanceCount: 1, coverage: 0.5), for: subjectConfig.identity)
        var up = PictureAdjustments(), down = PictureAdjustments()
        up.exposure = 1.5
        down.exposure = -1.5
        let mixed = engine.applyStyleLayers(source, layers: [
            StyleLayerDecision(name: "Up", mask: .smart, smartMask: subjectConfig, adjustments: up),
            StyleLayerDecision(name: "Down", mask: .smart, smartMask: bgConfig, adjustments: down),
        ], mattes: softMattes, resolve: resolve)
        let sides = [up, down].map { readFloatPixel(engine.adjustPicture(source, with: $0, includeVignette: false), x: 30, y: 16, engine: engine).x }
        #expect(abs(readFloatPixel(mixed, x: 30, y: 16, engine: engine).x - (sides[0] * 128 + sides[1] * 127) / 255) < 0.015)

        // 4. sceneBloom evaluates on a hybrid layer with adjustments + texture even when styleKey is nil.
        var bloomGrade = Grade()
        bloomGrade.input = .slog3Cine
        bloomGrade.autoMode = .off
        bloomGrade.styleLayers = [
            StyleLayerDecision(
                name: "Glow Adj",
                styleKey: nil,
                strength: 0.9,
                texture: StyleTexture(glow: 0.8),
                adjustments: localAdj
            )
        ]
        let brightScene = makeUniformImage(SIMD3(0.95, 0.95, 0.95), width: width, height: height)
        let sceneBloom = engine.sceneBloom(
            brightScene,
            with: bloomGrade,
            auto: nil,
            at: nil,
            referenceBounds: brightScene.extent,
            resolve: resolve
        )
        #expect(sceneBloom != nil)
        #expect(bloomGrade.hasActiveSceneBloom)

        // 5. Preview vs Export parity on a 64×36 still with a brushed hybrid layer.
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-hybrid-still-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appending(path: "source.png")
        try writeSyntheticPNG(to: sourceURL, image: source, engine: engine)

        var exportGrade = Grade()
        exportGrade.autoMode = .off
        exportGrade.styleLayers = [brushedHybrid]

        let opened = try engine.openStill(sourceURL)
        let preview = engine.render(opened, with: exportGrade)
        let exportedURL = dir.appending(path: "exported.png")
        try await ProductionExport.run(
            source: sourceURL,
            grade: exportGrade,
            destination: exportedURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: ["format": "png"]
        )
        let exported = try engine.openStill(exportedURL)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(preview, x: 16, y: 9, engine: engine) -
            readFloatPixel(exported, x: 16, y: 9, engine: engine)
        )) < 0.015)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(preview, x: 52, y: 28, engine: engine) -
            readFloatPixel(exported, x: 52, y: 28, engine: engine)
        )) < 0.015)

        // 6. The preview is drawn at half size and the file at full size. Both change the same area by the same amount, for a
        //    raw photo and for one with highlights above white.
        for (input, colour) in [(InputProfile.cameraRaw, SIMD3<Float>(0.35, 0.30, 0.28)), (.display, SIMD3(1.45, 1.25, 1.05))] {
            var grade = Grade()
            grade.input = input
            grade.autoMode = .off
            grade.styleLayers = [StyleLayerDecision(name: "Local", strength: 0.9, mask: .brush, strokes: [stroke], adjustments: localAdj)]
            let full = engine.render(makeUniformImage(colour, width: 64, height: 36), with: grade, sourceScale: 1)
            let half = engine.render(makeUniformImage(colour, width: 32, height: 18), with: grade, sourceScale: 0.5)
            let inside = readFloatPixel(full, x: 16, y: 9, engine: engine), outside = readFloatPixel(full, x: 52, y: 28, engine: engine)
            #expect(simd_reduce_max(simd_abs(inside - readFloatPixel(half, x: 8, y: 4, engine: engine))) < 0.005, "\(input)")
            #expect(simd_reduce_max(simd_abs(outside - readFloatPixel(half, x: 26, y: 14, engine: engine))) < 0.005, "\(input)")
            #expect(inside.x > outside.x + 0.05, "\(input)")
            if input == .display { #expect(inside.x > colour.x + 0.2 && simd_reduce_max(simd_abs(outside - colour)) < 1e-4) }
        }

        // 7. See-through pixels keep their transparency under a brush at half strength.
        let clear: [SIMD4<Float>] = [.zero, SIMD4(0.2, 0.2, 0.2, 0.5)]
        let glass = CIImage(bitmapData: clear.withUnsafeBytes { Data($0) }, bytesPerRow: 32, size: CGSize(width: 2, height: 1),
                            format: .RGBAf, colorSpace: GradeEngine.rec709)
        var red = PictureAdjustments()
        red.rgb.all.red = 0.6
        let tinted = StyleLayerDecision(name: "Tint", strength: 0.5, mask: .inverseBrush, adjustments: red)
        let glassOut = ViewerParityFixtures.pixels(engine.applyStyleLayers(glass, layers: [tinted], resolve: resolve), in: glass.extent, engine: engine)
        let opaqueRed = (0.4 + ColourReference.tonalRGB(SIMD3(repeating: 0.4), red.rgb).x) / 2
        #expect(simd_reduce_max(simd_abs(glassOut[0])) < 1e-5)
        #expect(abs(glassOut[1].w - 0.5) < 1e-4 && abs(glassOut[1].x - opaqueRed / 2) < 0.003, "\(glassOut[1])")
    }

    @Test(.tags(.media), .mediaTest, arguments: [InputProfile.display, .slog3Cine])
    func aBrushedVideoIsExportedAsPreviewed(input: InputProfile) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-adj-video-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appending(path: "source.mov")
        try await writeTestVideo(
            to: sourceURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 15,
            colorForFrame: { _ in (110, 108, 106) }
        )

        var grade = Grade()
        grade.input = input
        grade.autoMode = .off
        grade.picture.exposure = 0.4
        grade.picture.rgb.shadows.red = 0.25
        var local = PictureAdjustments()
        local.exposure = 0.5
        local.rgb.midtones.red = 0.35
        var layer = StyleLayerDecision.adjustmentBrush(name: "Brush", adjustments: local, mask: .brush, strength: 0.85)
        layer.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.24, hardness: 1.0)]
        grade.styleLayers = [layer]

        let engine = GradeEngine()
        let sourceFrames = try await VideoFrameTimeline.load(from: sourceURL)
        let decodedSource = try await sourceFrames.frameWithTimestamp(at: 0.1, input: grade.input)
        let preview = engine.render(decodedSource.image, with: grade, at: decodedSource.time.seconds)

        let exportedURL = dir.appending(path: "export.mov")
        try await ProductionExport.run(
            source: sourceURL,
            grade: grade,
            destination: exportedURL,
            preset: "high-def-video",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        let exportedFrames = try await VideoFrameTimeline.load(from: exportedURL)
        let decodedExport = try await exportedFrames.frameWithTimestamp(at: 0.1, input: .display)

        let insidePreview = readFloatPixel(preview, x: 16, y: 9, engine: engine)
        let insideExport = readFloatPixel(decodedExport.image, x: 16, y: 9, engine: engine)
        let outsidePreview = readFloatPixel(preview, x: 52, y: 28, engine: engine)
        let outsideExport = readFloatPixel(decodedExport.image, x: 52, y: 28, engine: engine)

        #expect(insidePreview.x > outsidePreview.x + 0.08)
        #expect(simd_reduce_max(simd_abs(insidePreview - insideExport)) < 0.03)
        #expect(simd_reduce_max(simd_abs(outsidePreview - outsideExport)) < 0.03)
    }
}
