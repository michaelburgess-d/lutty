import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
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

    // MARK: 1. Tonal RGB math, weights, SDR/HDR ramps, GPU vs ColourReference, JSON

    @Test(.fastTest) func tonalRGBWeightsPartitionUnityAndRemainSmooth() {
        var previousS: Float = 1
        var previousH: Float = 0
        for step in 0...200 {
            let y = Float(step) / 100.0 - 0.25 // -0.25 ... 1.75 (includes negative P3 & HDR > 1)
            let (wS, wM, wH) = TonalRGBAdjustments.weights(forLuminance: y)
            #expect(wS >= 0 && wS <= 1)
            #expect(wM >= 0 && wM <= 1)
            #expect(wH >= 0 && wH <= 1)
            #expect(abs((wS + wM + wH) - 1.0) < 1e-6)
            if y >= 0 && y <= 1 {
                #expect(wS <= previousS + 1e-6)
                #expect(wH >= previousH - 1e-6)
                previousS = wS
                previousH = wH
            }
        }
        let hdr = TonalRGBAdjustments.weights(forLuminance: 2.5)
        #expect(hdr.shadows == 0 && hdr.midtones == 0 && hdr.highlights == 1)
        let dark = TonalRGBAdjustments.weights(forLuminance: -0.1)
        #expect(dark.shadows == 1 && dark.midtones == 0 && dark.highlights == 0)
    }

    @Test(.fastTest) func tonalRGBIdentityEquivalenceAndResponses() {
        let engine = GradeEngine()
        let patches: [SIMD3<Float>] = [
            SIMD3(0, 0, 0),
            SIMD3(0.12, 0.12, 0.12),
            SIMD3(0.18, 0.18, 0.18),
            SIMD3(0.45, 0.45, 0.45),
            SIMD3(0.85, 0.85, 0.85),
            SIMD3(1.0, 1.0, 1.0),
            SIMD3(1.5, 1.3, 1.1),       // HDR > 1
            SIMD3(-0.08, 0.45, 0.82),   // wide-gamut negative P3 channel
        ]
        let source = makePatchImage(patches)
        let untouched = readRowPixels(source, engine: engine)

        // Neutral identity (SDR, HDR > 1, negative P3).
        let neutralRendered = readRowPixels(engine.applyTonalRGB(source, with: TonalRGBAdjustments()), engine: engine)
        #expect(maxChannelDiff(neutralRendered, untouched) == 0)

        // Equal(Shadows, Midtones, Highlights) == All (< 1e-5).
        let offsets = TonalRGBChannelOffsets(red: 0.45, green: -0.25, blue: 0.30)
        let allOnly = TonalRGBAdjustments(all: offsets)
        let splitEqual = TonalRGBAdjustments(shadows: offsets, midtones: offsets, highlights: offsets)
        let renderedAll = readRowPixels(engine.applyTonalRGB(source, with: allOnly), engine: engine)
        let renderedSplit = readRowPixels(engine.applyTonalRGB(source, with: splitEqual), engine: engine)
        #expect(maxChannelDiff(renderedAll, renderedSplit) < 1e-5)

        // Dark neutral patch (0.12) picks up red with +shadows.red and goes cyan with -shadows.red.
        var warmShadow = TonalRGBAdjustments()
        warmShadow.shadows.red = 0.8
        let warmPixels = readRowPixels(engine.applyTonalRGB(source, with: warmShadow), engine: engine)
        #expect(warmPixels[1].x > warmPixels[1].y + 0.03)
        #expect(abs(warmPixels[1].y - untouched[1].y) < 1e-4)

        var coolShadow = TonalRGBAdjustments()
        coolShadow.shadows.red = -0.8
        let coolPixels = readRowPixels(engine.applyTonalRGB(source, with: coolShadow), engine: engine)
        #expect(coolPixels[1].x < coolPixels[1].y - 0.02)

        // Highlight red pull-down reduces red in bright patches while leaving dark shadows unchanged.
        var highlightRedDown = TonalRGBAdjustments()
        highlightRedDown.highlights.red = -0.7
        let hlPixels = readRowPixels(engine.applyTonalRGB(source, with: highlightRedDown), engine: engine)
        #expect(hlPixels[4].x < untouched[4].x - 0.1)
        #expect(abs(hlPixels[1].x - untouched[1].x) < 1e-4)
        #expect(hlPixels[6].x < untouched[6].x - 0.2)
    }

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
    }

    @Test(.fastTest) func tonalRGBBackwardCompatibleJSONEncodingAndDecoding() throws {
        // Untouched PictureAdjustments omits "rgb" so legacy JSON stays identical.
        let untouched = PictureAdjustments()
        let untouchedData = try JSONEncoder().encode(untouched)
        let untouchedObj = try #require(JSONSerialization.jsonObject(with: untouchedData) as? [String: Any])
        #expect(untouchedObj["rgb"] == nil)

        // Legacy JSON without "rgb" decodes with neutral rgb.
        let legacy = try JSONDecoder().decode(PictureAdjustments.self, from: Data(#"{"exposure":0.5}"#.utf8))
        #expect(legacy.exposure == 0.5 && legacy.rgb.isIdentity)

        // Partial rgb JSON decodes missing ranges and channels as 0.
        let partial = try JSONDecoder().decode(
            PictureAdjustments.self,
            from: Data(#"{"rgb":{"shadows":{"red":0.4}}}"#.utf8)
        )
        #expect(partial.rgb.shadows.red == 0.4)
        #expect(partial.rgb.shadows.green == 0 && partial.rgb.shadows.blue == 0)
        #expect(partial.rgb.all.isIdentity && partial.rgb.midtones.isIdentity && partial.rgb.highlights.isIdentity)

        // Encoded rgb omits neutral ranges.
        let encoded = try JSONEncoder().encode(partial)
        let obj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let rgbObj = try #require(obj["rgb"] as? [String: Any])
        #expect(Set(rgbObj.keys) == ["shadows"])
        let roundTripped = try JSONDecoder().decode(PictureAdjustments.self, from: encoded)
        #expect(roundTripped == partial)
    }

    // MARK: 2. Adjustment brush layers & Smart Mask compatibility

    @Test(.fastTest) func adjustmentBrushLayerMasksStrengthAndExtendedRange() {
        let engine = GradeEngine()
        let baseColor = SIMD3<Float>(0.5, 0.5, 0.5)
        let source = makeUniformImage(baseColor, width: 64, height: 36)

        var adj = PictureAdjustments()
        adj.exposure = 0.8
        adj.rgb.shadows.red = 0.5

        // .brush with stroke at lower-left changes inside and leaves upper-right untouched (0.0 diff).
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.25, hardness: 1.0)
        var brushLayer = StyleLayerDecision.adjustmentBrush(name: "Local", adjustments: adj, mask: .brush)
        brushLayer.strokes = [stroke]
        let brushed = engine.applyStyleLayers(source, layers: [brushLayer], resolve: { _ in nil })
        let inside = readFloatPixel(brushed, x: 16, y: 9, engine: engine)
        let outside = readFloatPixel(brushed, x: 52, y: 28, engine: engine)
        #expect(inside.x > baseColor.x + 0.15)
        #expect(simd_reduce_max(simd_abs(outside - baseColor)) == 0)

        // .inverseBrush covers full frame by default; stroke brushes out the lower-left corner.
        var inverseLayer = StyleLayerDecision.adjustmentBrush(name: "Inverse", adjustments: adj, mask: .inverseBrush)
        let fullInverse = engine.applyStyleLayers(source, layers: [inverseLayer], resolve: { _ in nil })
        let fullDirect = engine.adjustPicture(source, with: adj, includeVignette: false)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(fullInverse, x: 16, y: 9, engine: engine) -
            readFloatPixel(fullDirect, x: 16, y: 9, engine: engine)
        )) < 1e-5)

        inverseLayer.strokes = [stroke]
        let brushedOut = engine.applyStyleLayers(source, layers: [inverseLayer], resolve: { _ in nil })
        let clearedSpot = readFloatPixel(brushedOut, x: 16, y: 9, engine: engine)
        let keptSpot = readFloatPixel(brushedOut, x: 52, y: 28, engine: engine)
        #expect(simd_reduce_max(simd_abs(clearedSpot - baseColor)) < 1e-4)
        #expect(keptSpot.x > baseColor.x + 0.15)

        // Strength 0 / 0.5 / 1.0 preserving HDR > 1 and negative P3 channels.
        let extendedPatches: [SIMD3<Float>] = [
            SIMD3(1.5, 1.2, 0.9),
            SIMD3(-0.08, 0.45, 0.85),
        ]
        let extendedSource = makePatchImage(extendedPatches, height: 4)
        var rgbOnly = PictureAdjustments()
        rgbOnly.rgb.all.red = 0.6
        let fullExt = readRowPixels(engine.adjustPicture(extendedSource, with: rgbOnly, includeVignette: false), engine: engine)
        for s in [0.0, 0.5, 1.0] {
            let layer = StyleLayerDecision.adjustmentBrush(adjustments: rgbOnly, mask: .whole, strength: s)
            let out = readRowPixels(engine.applyStyleLayers(extendedSource, layers: [layer], resolve: { _ in nil }), engine: engine)
            for i in 0..<extendedPatches.count {
                let expected = extendedPatches[i] + (fullExt[i] - extendedPatches[i]) * Float(s)
                #expect(simd_reduce_max(simd_abs(out[i] - expected)) < 0.002)
            }
            if s == 0.5 {
                #expect(out[0].x > 1.5) // HDR preserved
                #expect(out[1].x < 0)   // negative P3 preserved
            }
        }

        // Smart Mask compatibility via hasActiveContent.
        var smartAdjustment = StyleLayerDecision.adjustmentBrush(adjustments: adj, mask: .smart)
        smartAdjustment.smartMask = SmartMaskConfig(kind: .subject)
        #expect(smartAdjustment.hasActiveContent)
        #expect(SmartMatteSet.activeIdentities(in: [smartAdjustment]).count == 1)

        // StyleStackEditing summary & audition preserve adjustment layers.
        let neutralLayer = StyleLayerDecision.adjustmentBrush(name: "Face", mask: .brush)
        #expect(StyleStackEditing.summary(neutralLayer).contains("Adjustment"))
        #expect(StyleStackEditing.summary(neutralLayer).contains("neutral"))
        #expect(!StyleStackEditing.summary(neutralLayer).contains("No style"))

        let previewID = UUID()
        // While actively brushing an adjustment layer, hovering a style tile auditions that style
        // inside the mask while preserving existing local adjustments (hybrid preview).
        let auditionedWhileBrushing = StyleStackEditing.audition(
            key: StockLook.warm.rawValue,
            name: "Warm",
            previewID: previewID,
            brushTarget: brushLayer.id,
            in: [brushLayer]
        )
        #expect(auditionedWhileBrushing.count == 1)
        #expect(auditionedWhileBrushing[0].styleKey == StockLook.warm.rawValue)
        #expect(auditionedWhileBrushing[0].adjustments == brushLayer.adjustments)
        #expect(auditionedWhileBrushing[0].isHybrid)

        // Hovering Original while brushing a hybrid adjustment layer clears its style/texture while keeping adjustments.
        let originalWhileBrushing = StyleStackEditing.audition(
            key: nil,
            name: "Original",
            previewID: previewID,
            brushTarget: brushLayer.id,
            in: auditionedWhileBrushing
        )
        #expect(originalWhileBrushing.count == 1)
        #expect(originalWhileBrushing[0].styleKey == nil && originalWhileBrushing[0].texture == nil)
        #expect(originalWhileBrushing[0].adjustments == brushLayer.adjustments && originalWhileBrushing[0].enabled)

        // When not actively brushing (`brushTarget: nil`), auditioning still preserves the adjustment layer.
        let auditioned = StyleStackEditing.audition(
            key: StockLook.warm.rawValue,
            name: "Warm",
            previewID: previewID,
            brushTarget: nil,
            in: [brushLayer]
        )
        #expect(auditioned.count == 2)
        #expect(auditioned[0].styleKey == nil && auditioned[0].adjustments == brushLayer.adjustments)
        #expect(auditioned[1].styleKey == StockLook.warm.rawValue)
    }

    // MARK: 3. AdjustmentBrushTransfer pixel equivalence, scene rules, rejections & undo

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
    }

    // MARK: 4. CustomAdjustmentStyle independence

    @Test(.fastTest) func customAdjustmentStyleSavesSnapshotWithoutStrokesAndRemainsIndependent() throws {
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.4
        adjustments.vignette = 0.7
        adjustments.rgb.shadows.red = 0.5

        let validName = try CustomAdjustmentStyle.validatedName("  Warm Shadows  ")
        #expect(validName == "Warm Shadows")
        #expect(throws: LuttyError.self) { _ = try CustomAdjustmentStyle.validatedName("   ") }

        var library = [CustomAdjustmentStyle(name: validName, adjustments: adjustments)]
        #expect(library[0].adjustments.vignette == 0)
        #expect(library[0].adjustments.rgb.shadows.red == 0.5)

        let applied = library[0].makeLayer(mask: .brush, strength: 0.8)
        #expect(applied.strokes.isEmpty)
        #expect(applied.mask == .brush && applied.strength == 0.8)
        #expect(applied.adjustments?.exposure == 0.4)
        #expect(applied.adjustments?.vignette == 0)
        #expect(applied.adjustments?.rgb.shadows.red == 0.5)

        // Modifying and deleting the library entry leaves previously applied layer unchanged.
        library[0].adjustments.exposure = -1.5
        library[0].adjustments.rgb.shadows.red = -0.9
        library.removeAll()
        #expect(applied.adjustments?.exposure == 0.4)
        #expect(applied.adjustments?.rgb.shadows.red == 0.5)
    }

    // MARK: 5. PortableEditRecipe v6 round-trip, compatibility & rejection

    @Test(.fastTest) func portableEditRecipeVersion6RoundTripAndBackwardCompatibility() throws {
        // Legacy grade without adjustment layers or tonal RGB emits v1.
        var plain = Grade()
        plain.picture.exposure = 0.4
        let plainRecipe = try PortableEditRecipe(name: "Plain", grade: plain, groups: [.picture])
        #expect(plainRecipe.version == 1)

        // Grade with tonal RGB and adjustment brush layer emits v6.
        var v6Grade = Grade()
        v6Grade.picture.exposure = 0.2
        v6Grade.picture.rgb.highlights.red = -0.35
        var layerAdj = PictureAdjustments()
        layerAdj.contrast = 0.3
        layerAdj.rgb.shadows.blue = 0.25
        var brush = StyleLayerDecision.adjustmentBrush(name: "Face", adjustments: layerAdj, mask: .brush)
        brush.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.2)]
        v6Grade.styleLayers = [brush]

        let saved = try PortableEditRecipe(name: "Tonal Brush", grade: v6Grade, groups: [.styles, .picture])
        #expect(saved.version == 6)
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(PortableEditRecipe.self, from: data)
        #expect(decoded.version == 6)
        let applied = try decoded.applying(to: Grade(), groups: [.styles, .picture], availableStyles: [:])
        #expect(applied.picture == v6Grade.picture)
        var expectedSavedLayers = v6Grade.styleLayers
        expectedSavedLayers[0].strokes = []
        #expect(applied.styleLayers == expectedSavedLayers)

        // Copy-edits omits static brush layers instead of promoting local adjustments to .whole,
        // while still preserving v6 tonal RGB picture adjustments.
        let copy = try PortableEditRecipe(copyingEditsFrom: v6Grade, groups: [.styles, .picture])
        #expect(copy.version == 6)
        let pasted = try copy.applying(to: Grade(), groups: [.styles, .picture], availableStyles: [:])
        #expect(pasted.styleLayers.isEmpty)
        #expect(pasted.picture == v6Grade.picture)

        // Downgrading v6 envelope without v6 features drops back to v1.
        var downgradedObj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plainRecipe)) as? [String: Any])
        downgradedObj["version"] = 6
        let downgraded = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: downgradedObj))
        #expect(downgraded.version == 1)

        // v5 claiming adjustment layers or tonal RGB is rejected by prepared(...).
        var mislabelled = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        mislabelled["version"] = 5
        let badV5 = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: mislabelled))
        #expect(throws: LuttyError.self) {
            _ = try badV5.prepared(groups: [.styles, .picture], availableStyles: [:])
        }

        // Non-zero vignette on adjustment layer is rejected.
        var badLayerObj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rawLayers = try #require(badLayerObj["styleLayers"] as? [[String: Any]])
        var rawAdj = try #require(rawLayers[0]["adjustments"] as? [String: Any])
        rawAdj["vignette"] = 0.4
        rawLayers[0]["adjustments"] = rawAdj
        badLayerObj["styleLayers"] = rawLayers
        let badVignette = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: badLayerObj))
        #expect(throws: LuttyError.self) {
            _ = try badVignette.prepared(groups: [.styles], availableStyles: [:])
        }
    }

    // MARK: 6. AutomationWorkflow v12 record/replay/validation & rejection

    @Test(.fastTest) func automationWorkflowVersion12RecordReplayAndBackwardCompatibility() throws {
        // Pre-v12 workflow without v12 features stays v1.
        var plain = Grade()
        plain.picture.exposure = 0.3
        let plainStep = try #require(try AutomationStep.capture(before: Grade(), after: plain, title: "Lift"))
        let plainWorkflow = AutomationWorkflow(name: "Plain", steps: [plainStep])
        #expect(plainWorkflow.version == 1)

        // Step 1: Tonal RGB picture edit (sparse).
        var withRGB = Grade()
        withRGB.picture.rgb.shadows.red = 0.45
        let rgbStep = try #require(try AutomationStep.capture(before: Grade(), after: withRGB, title: "Warm Shadows"))

        // Step 2: Add adjustment brush layer + tweak its adjustments.
        var withLayer = withRGB
        var adj = PictureAdjustments()
        adj.exposure = 0.5
        adj.rgb.highlights.blue = -0.25
        let layer = StyleLayerDecision.adjustmentBrush(name: "Subject Lift", adjustments: adj, mask: .inverseBrush)
        withLayer.styleLayers = [layer]
        let addStep = try #require(try AutomationStep.capture(before: withRGB, after: withLayer, title: "Add Brush"))

        var tweaked = withLayer
        tweaked.styleLayers[0].adjustments?.contrast = 0.2
        let tweakStep = try #require(try AutomationStep.capture(before: withLayer, after: tweaked, title: "Tweak Brush"))

        let workflow = AutomationWorkflow(name: "RGB Brush", steps: [rgbStep, addStep, tweakStep])
        #expect(workflow.version == 12)

        let data = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try decoded.validate()
        #expect(decoded.version == 12)

        var target = Grade()
        target.picture.saturation = 0.15
        target.picture.rgb.midtones.green = 0.1
        let replayed = try decoded.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
        #expect(replayed.picture.saturation == 0.15)
        #expect(replayed.picture.rgb.midtones.green == 0.1)
        #expect(replayed.picture.rgb.shadows.red == 0.45)
        #expect(replayed.styleLayers.count == 1)
        #expect(replayed.styleLayers[0].adjustments?.exposure == 0.5)
        #expect(replayed.styleLayers[0].adjustments?.contrast == 0.2)
        #expect(replayed.styleLayers[0].adjustments?.rgb.highlights.blue == -0.25)

        // v11 mislabelled workflow containing v12 features is rejected by validate().
        var mislabelled = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        mislabelled["version"] = 11
        let badV11 = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: mislabelled))
        #expect(throws: LuttyError.self) { try badV11.validate() }
    }

    // MARK: 7. Preview vs Exported Still & Video parity inside/outside partial brush mask

    @Test(.fastTest) func previewMatchesExportedStillWithPartialAdjustmentBrushAndTonalRGB() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-adj-still-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = GradeEngine()
        let sourceImage = makeUniformImage(SIMD3(0.45, 0.42, 0.40), width: 64, height: 36)
        let sourceURL = dir.appending(path: "source.png")
        try writeSyntheticPNG(to: sourceURL, image: sourceImage, engine: engine)

        var grade = Grade()
        grade.autoMode = .off
        grade.picture.rgb.shadows.red = 0.35
        grade.picture.rgb.highlights.blue = -0.2
        var local = PictureAdjustments()
        local.exposure = 0.65
        local.rgb.midtones.red = 0.45
        var layer = StyleLayerDecision.adjustmentBrush(name: "Local Lift", adjustments: local, mask: .brush, strength: 0.85)
        layer.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.24, hardness: 1.0)]
        grade.styleLayers = [layer]

        let opened = try engine.openStill(sourceURL)
        let preview = engine.render(opened, with: grade)

        let exportedURL = dir.appending(path: "exported.png")
        try await ProductionExport.run(
            source: sourceURL,
            grade: grade,
            destination: exportedURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: ["format": "png"]
        )
        let exportedImage = try engine.openStill(exportedURL)

        let insidePreview = readFloatPixel(preview, x: 16, y: 9, engine: engine)
        let insideExport = readFloatPixel(exportedImage, x: 16, y: 9, engine: engine)
        let outsidePreview = readFloatPixel(preview, x: 52, y: 28, engine: engine)
        let outsideExport = readFloatPixel(exportedImage, x: 52, y: 28, engine: engine)

        #expect(insidePreview.x > outsidePreview.x + 0.1)
        #expect(simd_reduce_max(simd_abs(insidePreview - insideExport)) < 0.015)
        #expect(simd_reduce_max(simd_abs(outsidePreview - outsideExport)) < 0.015)
    }

    @Test(.tags(.media), .mediaTest) func previewMatchesExportedVideoWithPartialAdjustmentBrushAndTonalRGB() async throws {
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
            colorForFrame: { _ in (128, 122, 118) }
        )

        var grade = Grade()
        grade.autoMode = .off
        grade.picture.rgb.shadows.red = 0.3
        var local = PictureAdjustments()
        local.exposure = 0.6
        local.rgb.midtones.red = 0.4
        var layer = StyleLayerDecision.adjustmentBrush(name: "Brush", adjustments: local, mask: .brush, strength: 0.9)
        layer.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.24, hardness: 1.0)]
        grade.styleLayers = [layer]

        let engine = GradeEngine()
        let sourceFrames = try await VideoFrameTimeline.load(from: sourceURL)
        let decodedSource = try await sourceFrames.frameWithTimestamp(at: 0.1, input: grade.input)
        let preview = engine.render(decodedSource.image, with: grade, at: decodedSource.time.seconds)

        let exportedURL = dir.appending(path: "exported.mov")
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

        #expect(insidePreview.x > outsidePreview.x + 0.1)
        #expect(simd_reduce_max(simd_abs(insidePreview - insideExport)) < 0.03)
        #expect(simd_reduce_max(simd_abs(outsidePreview - outsideExport)) < 0.03)
    }

    // MARK: 8. Review regression coverage (#1-#3, #9, #13, #19)

    @Test(.fastTest) func transferBlocksAutoBiasShotGradesUnresolvedStyleAndPreservesCustomLUT() throws {
        // 8a. Active autoBias forces modified controls, earlier stages, and coupled stage-3 controls global.
        var biased = Grade()
        biased.autoMode = .auto
        biased.autoBias = try AutoBias(offsets: [.contrast: 0.25]) // stage 4
        biased.picture.exposure = 0.4        // stage 2 (< 4 -> blocked)
        biased.picture.contrast = 0.1        // directly modified -> blocked
        biased.picture.saturation = 0.2      // stage 6 (> 4 -> eligible)
        biased.picture.rgb.all.red = 0.15    // stage 8 (> 4 -> eligible)

        let biasPlan = AdjustmentBrushTransfer.plan(for: biased)
        #expect(Set(biasPlan.globalOnlyControls.map(\.control)) == [.exposure, .contrast])
        #expect(Set(biasPlan.eligibleControls) == [.saturation, .rgb])
        #expect(AdjustmentBrushTransfer.validateSelection([.exposure], in: biased) != nil)
        #expect(AdjustmentBrushTransfer.validateSelection([.contrast], in: biased) != nil)
        #expect(AdjustmentBrushTransfer.validateSelection([.saturation, .rgb], in: biased) == nil)

        // Coupled stage-3 autoBias (shadows) blocks active highlights even when shadows is 0 in grade.picture.
        var coupledBias = Grade()
        coupledBias.autoMode = .auto
        coupledBias.autoBias = try AutoBias(offsets: [.shadows: 0.2])
        coupledBias.picture.highlights = -0.3
        coupledBias.picture.saturation = 0.2
        let coupledPlan = AdjustmentBrushTransfer.plan(for: coupledBias)
        #expect(Set(coupledPlan.globalOnlyControls.map(\.control)) == [.highlights])
        #expect(Set(coupledPlan.eligibleControls) == [.saturation])
        #expect(AdjustmentBrushTransfer.validateSelection([.highlights], in: coupledBias) != nil)

        // autoMode == .off ignores autoBias.
        coupledBias.autoMode = .off
        #expect(Set(AdjustmentBrushTransfer.plan(for: coupledBias).eligibleControls) == [.highlights, .saturation])

        // 8b. Per-shot ShotPictureDelta forces modified controls and earlier stages global.
        let shotID = UUID()
        var shotGrade = Grade()
        shotGrade.autoMode = .off
        shotGrade.picture.exposure = 0.3     // stage 2 (< 5 -> blocked)
        shotGrade.picture.blackPoint = 0.1   // stage 5 (modified -> blocked)
        shotGrade.picture.rgb.all.blue = 0.2 // stage 8 (> 5 -> eligible)
        var delta = ShotPictureDelta()
        try delta.set(0.15, for: .blackPoint)
        try shotGrade.shotGrades.setPictureDelta(delta, for: shotID)

        let shotPlan = AdjustmentBrushTransfer.plan(for: shotGrade)
        #expect(Set(shotPlan.globalOnlyControls.map(\.control)) == [.exposure, .blackPoint])
        #expect(Set(shotPlan.eligibleControls) == [.rgb])
        #expect(AdjustmentBrushTransfer.validateSelection([.exposure], in: shotGrade) != nil)
        #expect(AdjustmentBrushTransfer.validateSelection([.rgb], in: shotGrade) == nil)

        // Pixel equivalence for moved shot-grade subset rendered with pictureOwner.
        let engine = GradeEngine()
        let patchSource = makePatchImage([SIMD3(0.15, 0.2, 0.25), SIMD3(0.55, 0.5, 0.45)], height: 4)
        let beforeShot = readRowPixels(engine.render(patchSource, with: shotGrade, pictureOwner: shotID), engine: engine)
        let (movedShot, _) = try AdjustmentBrushTransfer.move([.rgb], in: shotGrade, fillMask: true)
        let afterShot = readRowPixels(engine.render(patchSource, with: movedShot, pictureOwner: shotID), engine: engine)
        #expect(maxChannelDiff(beforeShot, afterShot) < 0.002)

        // 8c. Unresolved creative style blocks all active controls.
        var unresolved = Grade()
        unresolved.autoMode = .off
        unresolved.unresolvedCreativeStyle = "/missing/custom.cube"
        unresolved.picture.saturation = 0.3
        let unresolvedPlan = AdjustmentBrushTransfer.plan(for: unresolved)
        #expect(!unresolvedPlan.canMoveAny)
        #expect(unresolvedPlan.globalOnlyControls.count == 1)
        #expect(unresolvedPlan.globalOnlyControls[0].reason?.contains("missing creative style") == true)

        // 8d. Promoting a custom LUT via explicit lookStyleKey populates layerStyles and clears unresolvedCreativeStyle.
        let cubeText = """
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let customLUT = try Cube(text: cubeText, name: "Identity Custom")
        let customKey = "/tmp/custom-identity.cube"
        var customGrade = Grade()
        customGrade.autoMode = .off
        customGrade.look = customLUT
        customGrade.strength = 0.8
        customGrade.picture.exposure = 0.35
        let (promoted, _) = try AdjustmentBrushTransfer.move([.exposure], in: customGrade, fillMask: true, lookStyleKey: customKey)
        #expect(promoted.look == nil)
        #expect(promoted.unresolvedCreativeStyle == nil)
        #expect(promoted.layerStyles[customKey]?.id == customLUT.id)
        #expect(promoted.styleLayers.count == 2)
        #expect(promoted.styleLayers[1].styleKey == customKey)

        // 8e. StyleStackEditing.assign upgrades an adjustment layer into a hybrid layer while preserving adjustments.
        var stack = [StyleLayerDecision.adjustmentBrush(name: "Adj", adjustments: PictureAdjustments())]
        let assigned = StyleStackEditing.assign(key: StockLook.warm.rawValue, name: "Warm", toLayer: stack[0].id, in: &stack)
        #expect(assigned)
        #expect(stack[0].styleKey == StockLook.warm.rawValue && stack[0].isAdjustmentLayer && stack[0].isHybrid)
        #expect(stack[0].name == "Adj")
    }

    @Test(.fastTest) func allowsHybridLayersAndRejectsOutOfBoundsVignetteAndDepthInRecipesAndWorkflows() throws {
        var validAdj = PictureAdjustments()
        validAdj.exposure = 0.35

        var hybridStyleGrade = Grade()
        hybridStyleGrade.styleLayers = [
            StyleLayerDecision(name: "Hybrid", styleKey: StockLook.warm.rawValue, adjustments: validAdj)
        ]
        #expect(hybridStyleGrade.styleLayers[0].isHybrid)
        try hybridStyleGrade.styleLayers[0].validateAdjustmentLayer()
        let hybridRecipe = try PortableEditRecipe(name: "Hybrid", grade: hybridStyleGrade, groups: [.styles])
        let decodedHybridRecipe = try JSONDecoder().decode(
            PortableEditRecipe.self,
            from: JSONEncoder().encode(hybridRecipe)
        )
        let appliedHybrid = try decodedHybridRecipe.applying(to: Grade(), groups: [.styles], availableStyles: [:])
        #expect(appliedHybrid.styleLayers.count == 1)
        #expect(appliedHybrid.styleLayers[0].styleKey == StockLook.warm.rawValue)
        #expect(appliedHybrid.styleLayers[0].adjustments == validAdj)

        var hybridTextureGrade = Grade()
        hybridTextureGrade.styleLayers = [
            StyleLayerDecision(name: "HybridTex", texture: StyleTexture(glow: 0.4), adjustments: validAdj)
        ]
        #expect(hybridTextureGrade.styleLayers[0].isHybrid)
        try hybridTextureGrade.styleLayers[0].validateAdjustmentLayer()
        let hybridTexRecipe = try PortableEditRecipe(name: "HybridTex", grade: hybridTextureGrade, groups: [.styles])
        let appliedHybridTex = try hybridTexRecipe.applying(to: Grade(), groups: [.styles], availableStyles: [:])
        #expect(appliedHybridTex.styleLayers[0].texture == StyleTexture(glow: 0.4))
        #expect(appliedHybridTex.styleLayers[0].adjustments == validAdj)

        // Out-of-bounds scalars, non-zero vignette, and depth effects on adjustment layers are still rejected.
        var outOfBoundsAdj = PictureAdjustments()
        outOfBoundsAdj.exposure = 6.0
        #expect(!outOfBoundsAdj.hasValidBounds)
        var outOfBoundsGrade = Grade()
        outOfBoundsGrade.styleLayers = [
            StyleLayerDecision(name: "OOB", adjustments: outOfBoundsAdj)
        ]
        #expect(throws: LuttyError.self) {
            _ = try PortableEditRecipe(name: "OOB", grade: outOfBoundsGrade, groups: [.styles])
        }

        var depthAdj = PictureAdjustments()
        depthAdj.depth = DepthAdjustments(blur: LensBlurSettings(amount: 0.5))
        let depthLayer = StyleLayerDecision(name: "DepthAdj", styleKey: StockLook.warm.rawValue, adjustments: depthAdj)
        #expect(throws: LuttyError.self) { try depthLayer.validateAdjustmentLayer() }

        // Hybrid layer validates and replays cleanly in AutomationWorkflow.
        let hybridWorkflowJSON = """
        {
          "id": "\(UUID().uuidString)",
          "version": 12,
          "name": "Valid Hybrid",
          "steps": [{
            "id": "\(UUID().uuidString)",
            "title": "Hybrid",
            "dependencyNames": {},
            "styles": {
              "upserts": [{
                "id": "\(UUID().uuidString)",
                "name": "Hybrid",
                "styleKey": "warm",
                "strength": 0.8,
                "enabled": true,
                "mask": "whole",
                "strokes": [],
                "texture": {"glow": 0.25, "grain": 0.2},
                "adjustments": {"exposure": 0.2}
              }],
              "removes": []
            }
          }]
        }
        """
        let hybridWorkflow = try JSONDecoder().decode(AutomationWorkflow.self, from: Data(hybridWorkflowJSON.utf8))
        try hybridWorkflow.validate()
        let replayedHybrid = try hybridWorkflow.prepared(availableStyles: [:]).apply(to: Grade(), isVideo: false)
        #expect(replayedHybrid.styleLayers.count == 1)
        #expect(replayedHybrid.styleLayers[0].isHybrid)
        #expect(replayedHybrid.styleLayers[0].styleKey == "warm")
        #expect(replayedHybrid.styleLayers[0].adjustments?.exposure == 0.2)
        #expect(replayedHybrid.styleLayers[0].texture?.glow == 0.25)

        let oobWorkflowJSON = """
        {
          "id": "\(UUID().uuidString)",
          "version": 12,
          "name": "Bad OOB",
          "steps": [{
            "id": "\(UUID().uuidString)",
            "title": "OOB",
            "dependencyNames": {},
            "styles": {
              "upserts": [{
                "id": "\(UUID().uuidString)",
                "name": "Bad",
                "strength": 1,
                "enabled": true,
                "mask": "whole",
                "strokes": [],
                "adjustments": {"contrast": 2.5}
              }],
              "removes": []
            }
          }]
        }
        """
        let oobWorkflow = try JSONDecoder().decode(AutomationWorkflow.self, from: Data(oobWorkflowJSON.utf8))
        #expect(throws: LuttyError.self) { try oobWorkflow.validate() }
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
    }

    @Test(.fastTest) func negativeP3TonalRGBIsMonotoneInKForGPUAndReference() {
        let engine = GradeEngine()
        let p3Color = SIMD3<Float>(-0.12, 0.45, 0.85)
        let source = makePatchImage([p3Color])

        func renderRed(offset: Double) -> (gpu: Float, cpu: Float) {
            var rgb = TonalRGBAdjustments()
            rgb.all.red = offset
            let gpu = readRowPixels(engine.applyTonalRGB(source, with: rgb), engine: engine)[0].x
            let cpu = ColourReference.tonalRGB(p3Color, rgb).x
            return (gpu, cpu)
        }

        let neg = renderRed(offset: -1.0)
        let zero = renderRed(offset: 0.0)
        let pos = renderRed(offset: 1.0)

        #expect(neg.gpu < zero.gpu && zero.gpu < pos.gpu)
        #expect(neg.cpu < zero.cpu && zero.cpu < pos.cpu)
        #expect(abs(neg.gpu - neg.cpu) < 0.002)
        #expect(abs(pos.gpu - pos.cpu) < 0.002)
    }

    @Test(.fastTest) func premultipliedAlphaPreservedInTonalRGBAndMaskedBlend() {
        let engine = GradeEngine()
        // Two pixels: fully transparent (alpha=0) and semi-transparent (alpha=0.5, straight RGB=(0.4, 0.4, 0.4) -> premul=(0.2, 0.2, 0.2, 0.5)).
        let floats: [Float] = [
            0, 0, 0, 0,
            0.2, 0.2, 0.2, 0.5,
        ]
        let source = CIImage(
            bitmapData: floats.withUnsafeBufferPointer { Data(buffer: $0) },
            bytesPerRow: 2 * 16,
            size: CGSize(width: 2, height: 1),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        var rgb = TonalRGBAdjustments()
        rgb.all.red = 0.6

        func readRGBA(_ image: CIImage) -> [SIMD4<Float>] {
            var out = [Float](repeating: 0, count: 8)
            engine.context.render(image, toBitmap: &out, rowBytes: 32,
                                  bounds: CGRect(x: 0, y: 0, width: 2, height: 1),
                                  format: .RGBAf, colorSpace: GradeEngine.rec709)
            return [
                SIMD4(out[0], out[1], out[2], out[3]),
                SIMD4(out[4], out[5], out[6], out[7]),
            ]
        }

        let tonalOut = readRGBA(engine.applyTonalRGB(source, with: rgb))
        #expect(simd_reduce_max(simd_abs(tonalOut[0])) < 1e-5) // alpha=0 stays 0
        #expect(abs(tonalOut[1].w - 0.5) < 1e-4)
        let expectedStraight = ColourReference.tonalRGB(SIMD3(0.4, 0.4, 0.4), rgb)
        #expect(abs(tonalOut[1].x - expectedStraight.x * 0.5) < 0.002)

        // Masked blend with partial alpha via adjustment layer brush stroke covering pixel 1.
        var adj = PictureAdjustments()
        adj.rgb = rgb
        var layer = StyleLayerDecision.adjustmentBrush(name: "AlphaMask", adjustments: adj, mask: .inverseBrush, strength: 0.5)
        layer.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.0, y: 0.0)], radius: 0.01, hardness: 1.0)]
        let maskedOut = readRGBA(engine.applyStyleLayers(source, layers: [layer], resolve: { _ in nil }))
        #expect(simd_reduce_max(simd_abs(maskedOut[0])) < 1e-5)
        #expect(abs(maskedOut[1].w - 0.5) < 1e-4)
        let blendedStraight = SIMD3<Float>(0.4, 0.4, 0.4) + (expectedStraight - SIMD3<Float>(0.4, 0.4, 0.4)) * 0.5
        #expect(abs(maskedOut[1].x - blendedStraight.x * 0.5) < 0.003)
    }

    @Test(.fastTest) func smartMaskAdjustmentLayerRendersInsideMatteAndLeavesOutsideUntouched() throws {
        let engine = GradeEngine()
        let width = 64
        let height = 36
        let base = SIMD3<Float>(0.42, 0.42, 0.42)
        let source = makeUniformImage(base, width: width, height: height)

        // Synthetic matte: left half white (255), right half black (0).
        var mattePixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<(width / 2) {
                mattePixels[y * width + x] = 255
            }
        }
        let matteImage = try #require(SmartMatteResult.makeGray8Image(pixels: mattePixels, width: width, height: height))
        let config = SmartMaskConfig(kind: .subject)
        var mattes = SmartMatteSet()
        mattes.insert(SmartMatte(key: "synthetic-half", image: matteImage, instanceCount: 1, coverage: 0.5), for: config.identity)

        var adj = PictureAdjustments()
        adj.exposure = 0.7
        adj.rgb.midtones.red = 0.45
        var layer = StyleLayerDecision.adjustmentBrush(name: "Subject Lift", adjustments: adj, mask: .smart, strength: 1.0)
        layer.smartMask = config

        let rendered = engine.applyStyleLayers(source, layers: [layer], mattes: mattes, resolve: { _ in nil })
        let inside = readFloatPixel(rendered, x: 10, y: 18, engine: engine)
        let outside = readFloatPixel(rendered, x: 54, y: 18, engine: engine)
        #expect(inside.x > base.x + 0.15)
        #expect(simd_reduce_max(simd_abs(outside - base)) < 1e-4)
    }

    @Test(.fastTest) func logCameraRawAndHDRPartialBrushPreviewExportParity() {
        let engine = GradeEngine()
        var local = PictureAdjustments()
        local.exposure = 0.55
        local.rgb.highlights.red = 0.35
        var brush = StyleLayerDecision.adjustmentBrush(name: "Local", adjustments: local, mask: .brush, strength: 0.9)
        brush.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.25, hardness: 1.0)]

        // Scene-referred RAW (cameraRaw) preview scale (0.5) vs full-resolution export scale (1.0).
        let rawFull = makeUniformImage(SIMD3(0.35, 0.30, 0.28), width: 64, height: 36)
        let rawPreview = makeUniformImage(SIMD3(0.35, 0.30, 0.28), width: 32, height: 18)
        var rawGrade = Grade()
        rawGrade.input = .cameraRaw
        rawGrade.autoMode = .off
        rawGrade.picture.exposure = 0.3
        rawGrade.styleLayers = [brush]

        let rawRenderedFull = engine.render(rawFull, with: rawGrade, sourceScale: 1.0)
        let rawRenderedPrev = engine.render(rawPreview, with: rawGrade, sourceScale: 0.5)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(rawRenderedFull, x: 16, y: 9, engine: engine) -
            readFloatPixel(rawRenderedPrev, x: 8, y: 4, engine: engine)
        )) < 0.005)
        #expect(simd_reduce_max(simd_abs(
            readFloatPixel(rawRenderedFull, x: 52, y: 28, engine: engine) -
            readFloatPixel(rawRenderedPrev, x: 26, y: 14, engine: engine)
        )) < 0.005)
        #expect(readFloatPixel(rawRenderedFull, x: 16, y: 9, engine: engine).x >
                readFloatPixel(rawRenderedFull, x: 52, y: 28, engine: engine).x + 0.05)

        // HDR (> 1.0 floating-point) preview vs export render parity inside & outside partial brush mask.
        let hdrColor = SIMD3<Float>(1.45, 1.25, 1.05)
        let hdrFull = makeUniformImage(hdrColor, width: 64, height: 36)
        let hdrPreview = makeUniformImage(hdrColor, width: 32, height: 18)
        var hdrGrade = Grade()
        hdrGrade.autoMode = .off
        hdrGrade.styleLayers = [brush]

        let hdrRenderedFull = engine.render(hdrFull, with: hdrGrade, sourceScale: 1.0)
        let hdrRenderedPrev = engine.render(hdrPreview, with: hdrGrade, sourceScale: 0.5)
        let hdrInsideFull = readFloatPixel(hdrRenderedFull, x: 16, y: 9, engine: engine)
        let hdrInsidePrev = readFloatPixel(hdrRenderedPrev, x: 8, y: 4, engine: engine)
        let hdrOutsideFull = readFloatPixel(hdrRenderedFull, x: 52, y: 28, engine: engine)
        #expect(hdrInsideFull.x > hdrColor.x + 0.2) // HDR boosted above 1.45
        #expect(simd_reduce_max(simd_abs(hdrOutsideFull - hdrColor)) < 1e-4)
        #expect(simd_reduce_max(simd_abs(hdrInsideFull - hdrInsidePrev)) < 0.005)
    }

    @Test(.tags(.media), .mediaTest) func slog3VideoPreviewMatchesExportWithPartialAdjustmentBrush() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-adj-slog3-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appending(path: "slog3.mov")
        try await writeTestVideo(
            to: sourceURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 15,
            colorForFrame: { _ in (110, 108, 106) }
        )

        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        grade.picture.exposure = 0.4
        grade.picture.rgb.shadows.red = 0.25
        var local = PictureAdjustments()
        local.exposure = 0.5
        local.rgb.midtones.red = 0.35
        var layer = StyleLayerDecision.adjustmentBrush(name: "SLog Brush", adjustments: local, mask: .brush, strength: 0.85)
        layer.strokes = [StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.24, hardness: 1.0)]
        grade.styleLayers = [layer]

        let engine = GradeEngine()
        let sourceFrames = try await VideoFrameTimeline.load(from: sourceURL)
        let decodedSource = try await sourceFrames.frameWithTimestamp(at: 0.1, input: grade.input)
        let preview = engine.render(decodedSource.image, with: grade, at: decodedSource.time.seconds)

        let exportedURL = dir.appending(path: "slog3-export.mov")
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

    @Test(.fastTest) func automationCapturesAndReplaysMoveAdjustmentsToBrush() throws {
        var before = Grade()
        before.autoMode = .off
        before.look = Cube(stock: .warm)
        before.strength = 0.75
        before.picture.exposure = 0.45
        before.picture.contrast = 0.2
        before.picture.rgb.shadows.red = 0.35
        before.picture.vignette = 0.3

        let (after, brushID) = try AdjustmentBrushTransfer.move(
            [.exposure, .contrast, .rgb],
            in: before,
            fillMask: true,
            layerName: "Moved Brush"
        )
        let step = try #require(try AutomationStep.capture(before: before, after: after, title: "Move Adjustments to Brush"))
        let workflow = AutomationWorkflow(name: "Move Workflow", steps: [step])
        #expect(workflow.version == 12)
        try workflow.validate()

        var target = Grade()
        target.autoMode = .off
        target.look = Cube(stock: .cool)
        target.picture.exposure = 0.8
        target.picture.saturation = 0.15
        let replayed = try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
        #expect(replayed.look == nil)
        #expect(replayed.picture.exposure == 0 && replayed.picture.contrast == 0 && replayed.picture.rgb.isIdentity)
        #expect(replayed.picture.saturation == 0.15) // untouched control preserved
        #expect(replayed.styleLayers.count == 2)
        #expect(replayed.styleLayers[0].id == brushID && replayed.styleLayers[0].isAdjustmentLayer)
        #expect(replayed.styleLayers[0].adjustments?.exposure == 0.45)
        #expect(replayed.styleLayers[1].styleKey == StockLook.warm.rawValue && replayed.styleLayers[1].strength == 0.75)
    }

    @Test(.fastTest) func customAdjustmentStyleCodableRoundTripStripsVignette() throws {
        let json = """
        {
          "id": "\(UUID().uuidString)",
          "name": "Warm Glow",
          "adjustments": {
            "exposure": 0.35,
            "vignette": 0.65,
            "rgb": {"shadows": {"red": 0.4}}
          },
          "createdAt": 1000,
          "updatedAt": 2000
        }
        """
        let decoded = try JSONDecoder().decode(CustomAdjustmentStyle.self, from: Data(json.utf8))
        #expect(decoded.name == "Warm Glow")
        #expect(decoded.adjustments.exposure == 0.35)
        #expect(decoded.adjustments.vignette == 0)
        #expect(decoded.adjustments.rgb.shadows.red == 0.4)

        let reencoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(CustomAdjustmentStyle.self, from: reencoded)
        #expect(roundTripped == decoded)
        #expect(roundTripped.adjustments.vignette == 0)
    }
}
