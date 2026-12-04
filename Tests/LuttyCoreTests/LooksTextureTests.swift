import CoreImage
import Foundation
import Testing
@testable import LuttyCore

// MARK: - Grain (#1)

@Test(.fastTest, .timeLimit(.minutes(1))) func grainAnimatesPerFrameAndIsDeterministicForSameTime() {
    let previewEngine = GradeEngine()
    let exportEngine = GradeEngine()
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
    let source = patch(SIMD3(repeating: 0.45), in: bounds)
    var grade = Grade()
    grade.styleLayers = [.init(styleKey: "natural", texture: StyleTexture(grain: 0.85))]
    let plan = ProductionExport.Plan(
        width: 64, height: 64, crop: bounds, normalizedCrop: CropGeometry.full, codec: "h264", container: "mp4",
        backend: "avfoundation", preservesAlpha: false, jpegBackground: nil, framesPerSecond: 24, frameRate: nil,
        regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
        jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
    )

    let pts = 1.0 / 24.0
    let preview = ProductionExport.renderPreview(source, plan: plan, grade: grade, engine: previewEngine, time: pts)
    let export = ProductionExport.render(source, plan: plan, grade: grade, engine: exportEngine, opaque: true, time: pts)
    let next = ProductionExport.render(source, plan: plan, grade: grade, engine: exportEngine, opaque: true, time: 2 * pts)
    let previewPixels = renderRGBAf(preview, rect: bounds, using: previewEngine)
    #expect(previewPixels == renderRGBAf(export, rect: bounds, using: exportEngine))
    let nextPixels = renderRGBAf(next, rect: bounds, using: exportEngine)
    let changed = zip(previewPixels, nextPixels).filter { abs($0.0.x - $0.1.x) > 0.005 }.count
    #expect(changed > previewPixels.count / 2)

    let stillA = renderRGBAf(previewEngine.render(source, with: grade), rect: bounds, using: previewEngine)
    let stillB = renderRGBAf(exportEngine.render(source, with: grade), rect: bounds, using: exportEngine)
    #expect(stillA == stillB)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func grainHasNoPixelLatticeIsLuminanceWeightedAndFilmLike() {
    let engine = GradeEngine()

    // 1. Check 1080p scale for absence of integer-grid column repeats (old code repeated columns ~21% of the time).
    let hdBounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let midGrayHD = patch(SIMD3(repeating: 0.45), in: hdBounds)
    let grainedHD = StyleTexture(grain: 1.0).apply(to: midGrayHD, strength: 1.0, at: 0.5)
    let hdFloats = renderRGBAf(grainedHD, rect: CGRect(x: 320, y: 320, width: 256, height: 1), using: engine)
    var exactRepeats = 0
    for col in 0..<255 {
        let a = hdFloats[col]
        let b = hdFloats[col + 1]
        if abs(a.x - b.x) < 1e-5 && abs(a.y - b.y) < 1e-5 && abs(a.z - b.z) < 1e-5 {
            exactRepeats += 1
        }
    }
    #expect(exactRepeats <= 2, "Expected no repeated-column lattice at 1080p, saw \(exactRepeats) exact repeats")

    // 2. Check luminance weighting: strongest in midtones, vanishing at clipped black and white.
    let patchRect = CGRect(x: 0, y: 0, width: 96, height: 96)
    func grainSamples(level: Double) -> [SIMD4<Float>] {
        let img = patch(SIMD3(repeating: level), in: patchRect)
        let out = StyleTexture(grain: 1.0).apply(to: img, strength: 1.0, at: 1.25)
        return renderRGBAf(out, rect: patchRect, using: engine)
    }
    func grainStdDev(level: Double) -> Double {
        let samples = grainSamples(level: level)
        let values = samples.map { Double($0.x) }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return variance.squareRoot()
    }
    let black = grainSamples(level: 0.0)
    let white = grainSamples(level: 1.0)
    let shadowSD = grainStdDev(level: 0.08)
    let midSD = grainStdDev(level: 0.45)
    let highSD = grainStdDev(level: 0.92)

    #expect(black.allSatisfy { abs($0.x) < 0.001 && abs($0.y) < 0.001 && abs($0.z) < 0.001 })
    #expect(white.allSatisfy { abs($0.x - 1) < 0.001 && abs($0.y - 1) < 0.001 && abs($0.z - 1) < 0.001 })
    #expect(midSD > 0.015)
    #expect(midSD > shadowSD * 1.5)
    #expect(midSD > highSD * 1.5)

    // 3. Check Gaussian-ish distribution (non-uniform tails beyond ±1.8σ) and subtle per-channel decorrelation.
    let midImg = patch(SIMD3(repeating: 0.45), in: patchRect)
    let midOut = StyleTexture(grain: 1.0).apply(to: midImg, strength: 1.0, at: 2.5)
    let midSamples = renderRGBAf(midOut, rect: patchRect, using: engine)
    let reds = midSamples.map { Double($0.x) }
    let meanR = reds.reduce(0, +) / Double(reds.count)
    let sdR = (reds.reduce(0) { $0 + ($1 - meanR) * ($1 - meanR) } / Double(reds.count)).squareRoot()
    let beyond18Sigma = reds.filter { abs($0 - meanR) > 1.8 * sdR }.count
    #expect(abs(meanR - 0.45) < 0.003)
    #expect((0.04...0.10).contains(Double(beyond18Sigma) / Double(reds.count)))
    let channelDiffs = midSamples.filter { abs($0.x - $0.z) > 0.003 }.count
    #expect(channelDiffs > midSamples.count / 4, "Film grain should have slight per-channel decorrelation")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func grainSoftensWithOutputResolution() {
    let engine = GradeEngine()
    let scan = CGRect(x: 96, y: 96, width: 128, height: 64)
    func neighborCorrelation(shortEdge: CGFloat) -> Float {
        let extent = CGRect(x: 0, y: 0, width: shortEdge * 16 / 9, height: shortEdge)
        let source = patch(SIMD3(repeating: 0.45), in: extent)
        let rendered = StyleTexture(grain: 1).apply(to: source, strength: 1, at: 1)
        let values = renderRGBAf(rendered, rect: scan, using: engine).map(\.x)
        let mean = values.reduce(0, +) / Float(values.count)
        let centered = values.map { $0 - mean }
        let energy = centered.reduce(0) { $0 + $1 * $1 }
        let crossEnergy = zip(centered, centered.dropFirst()).reduce(Float(0)) { sum, pair in
            sum + pair.0 * pair.1
        }
        return crossEnergy / energy
    }
    let hd = neighborCorrelation(shortEdge: 1080)
    let ultraHD = neighborCorrelation(shortEdge: 2160)
    #expect(hd > 0.15 && hd < 0.8)
    #expect(ultraHD > hd + 0.1)
}

// MARK: - Skin-Protection Key (#9)

@Test(.fastTest, .timeLimit(.minutes(1))) func skinProtectionKeyIncludesDarkSkinAndExcludesFoliage() {
    let engine = GradeEngine()
    let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var unprotected = CreativePreset(detail: "")
    unprotected.shadows = SIMD3(0, 0, 0.12)
    unprotected.highlights = unprotected.shadows
    var protected = unprotected
    protected.protectSkin = 1

    // Measure the fraction of a blue tint withheld by the production kernel.
    func skinKey(_ rgb: SIMD3<Double>) -> Float {
        let input = patch(rgb, in: rect)
        let originalBlue = renderRGBAf(input, rect: rect, using: engine)[0].z
        let tintedBlue = renderRGBAf(unprotected.apply(to: input, strength: 1), rect: rect, using: engine)[0].z
        let protectedBlue = renderRGBAf(protected.apply(to: input, strength: 1), rect: rect, using: engine)[0].z
        let tint = tintedBlue - originalBlue
        #expect(tint > 0.02)
        return (tintedBlue - protectedBlue) / tint
    }

    // The report's colors are encoded Rec.709.
    #expect(skinKey(SIMD3(0.80, 0.62, 0.52)) > 0.97) // Light skin
    #expect(skinKey(SIMD3(0.62, 0.44, 0.35)) > 0.97) // Medium skin
    #expect(skinKey(SIMD3(0.36, 0.24, 0.19)) > 0.97) // Deep skin
    #expect(skinKey(SIMD3(0.22, 0.15, 0.12)) > 0.97) // Deep skin in shade
    let pinkHighlight = SIMD3(0.92, 0.80, 0.78)
    let pinkKey = skinKey(pinkHighlight)
    #expect((0.65...0.77).contains(pinkKey))

    #expect(abs(skinKey(SIMD3(0.40, 0.60, 0.20))) < 0.02) // Grass
    #expect(abs(skinKey(SIMD3(0.55, 0.85, 0.25))) < 0.02) // Lime green
    #expect(abs(skinKey(SIMD3(0.90, 0.85, 0.20))) < 0.02) // Yellow
    #expect(abs(skinKey(SIMD3(0.85, 0.15, 0.15))) < 0.02) // Pure red
    #expect(abs(skinKey(SIMD3(0.70, 0.60, 0.45))) < 0.02) // Sand / wood
    #expect(abs(skinKey(SIMD3(0.85, 0.80, 0.72))) < 0.02) // Warm white wall
    #expect(abs(skinKey(SIMD3(0.95, 0.60, 0.30))) < 0.02) // Orange sunset
    #expect(abs(skinKey(SIMD3(repeating: 0.50))) < 0.02) // Neutral

    // Check exposure invariance on the soft edge of the key, where it cannot
    // pass just because two different weights both reach full protection.
    func underexpose(_ code: Double) -> Double {
        let linear = pow((code + 0.099) / 1.099, 1 / 0.45) / 16
        return linear < 0.018 ? 4.5 * linear : 1.099 * pow(linear, 0.45) - 0.099
    }
    let darker = SIMD3(underexpose(pinkHighlight.x), underexpose(pinkHighlight.y), underexpose(pinkHighlight.z))
    #expect(abs(pinkKey - skinKey(darker)) < 0.02)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func creativeLookKernelProtectsShadedDarkSkinButNotGrass() throws {
    let engine = GradeEngine()
    let protected = try #require(StockLook.orangeBlue.creativePreset)
    var unprotected = protected
    unprotected.protectSkin = 0

    func renderColor(_ rgb: SIMD3<Double>, preset: CreativePreset) -> SIMD4<Float> {
        let color = CIColor(red: rgb.x, green: rgb.y, blue: rgb.z, colorSpace: GradeEngine.rec709)!
        let src = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        let out = preset.apply(to: src, strength: 1.0)
        return renderRGBAf(out, rect: CGRect(x: 1, y: 1, width: 1, height: 1), using: engine)[0]
    }
    func distance(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        let d = SIMD3(a.x - b.x, a.y - b.y, a.z - b.z)
        return (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
    }

    let grassRGB = SIMD3(0.40, 0.60, 0.20)
    let shadedDarkSkinRGB = SIMD3(0.22, 0.15, 0.12)
    let mediumSkinRGB = SIMD3(0.62, 0.44, 0.35)

    let grassDelta = distance(renderColor(grassRGB, preset: protected),
                              renderColor(grassRGB, preset: unprotected))
    let darkSkinDelta = distance(renderColor(shadedDarkSkinRGB, preset: protected),
                                 renderColor(shadedDarkSkinRGB, preset: unprotected))
    let medSkinDelta = distance(renderColor(mediumSkinRGB, preset: protected),
                                renderColor(mediumSkinRGB, preset: unprotected))

    #expect(grassDelta < 0.002, "Grass should not be withheld from split-tone (delta=\(grassDelta))")
    #expect(darkSkinDelta > 0.025, "Shaded dark skin should be protected from cobalt cast (delta=\(darkSkinDelta))")
    // The opposing tints mostly cancel at this luminance, leaving a smaller change.
    #expect(abs(medSkinDelta - 0.0085) < 0.002, "Medium skin should be protected (delta=\(medSkinDelta))")
}

// MARK: - Soft Brush Edges (#10)

@Test(.fastTest, .timeLimit(.minutes(1))) func softBrushFalloffIsMonotonicWithManyDistinctLevels() throws {
    let engine = GradeEngine()
    let extent = CGRect(x: 0, y: 0, width: 400, height: 400)
    let stroke = StyleBrushStroke(
        points: [StyleMaskPoint(x: 0.5, y: 0.5)],
        radius: 0.25,
        hardness: 0.0,
        erases: false,
        feather: 0.5
    )
    let layer = StyleLayerDecision(styleKey: "mono", mask: .brush, strokes: [stroke])
    let mask = try #require(StyleMaskCache.shared.mask(for: layer, extent: extent))

    // Sample radial line from center (x=200) to right edge (x=399) at y=200.
    let row = renderRGBAf(mask, rect: CGRect(x: 200, y: 200, width: 200, height: 1), using: engine)
    let values = row.map { $0.x }

    #expect(values[0] > 0.99)
    #expect(values[199] < 0.001)

    // Monotonically non-increasing with no staircase steps.
    var maxStep: Float = 0
    for idx in 0..<(values.count - 1) {
        #expect(values[idx + 1] <= values[idx] + 1e-4, "Falloff must be monotonic at offset \(idx)")
        let step = values[idx] - values[idx + 1]
        if step > maxStep { maxStep = step }
    }
    #expect(maxStep < 0.03, "Expected smooth per-pixel falloff without staircase jumps, maxStep=\(maxStep)")

    // Count distinct quantization levels in the transition band (0.01, 0.99).
    let transition = values.filter { $0 > 0.01 && $0 < 0.99 }
    let distinctLevels = Set(transition.map { Int(($0 * 1000).rounded()) }).count
    #expect(distinctLevels > 80, "Expected continuous falloff with many distinct levels, got \(distinctLevels)")

    // Check that the continuous coverage carries through to the blended grade.
    let source = CIImage(color: CIColor(red: 0.85, green: 0.15, blue: 0.15)).cropped(to: extent)
    let blended = engine.applyStyleLayers(source, layers: [layer]) { StockLook(rawValue: $0).map(Cube.init(stock:)) }
    let blendedRow = renderRGBAf(blended, rect: CGRect(x: 200, y: 200, width: 200, height: 1), using: engine)
    let redChannel = blendedRow.map { $0.x }
    // Mono lowers the red channel at center and transitions smoothly back up to 0.85 outside the brush.
    #expect(redChannel[0] < 0.50)
    #expect(redChannel[199] > 0.80)
    let distinctRed = Set(redChannel.map { Int(($0 * 255).rounded()) }).count
    #expect(distinctRed > 50, "Blended soft brush should have smooth levels without contour rings, got \(distinctRed)")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func brushPolylineAppliesCoverageOnceAndSupportsSoftErasing() throws {
    let engine = GradeEngine()
    let extent = CGRect(x: 12, y: 30, width: 128, height: 128)
    let left = StyleMaskPoint(x: 0.2, y: 0.4)
    let right = StyleMaskPoint(x: 0.8, y: 0.4)
    let stroke = StyleBrushStroke(points: [left, right], radius: 0.2, hardness: 0.4)
    var layer = StyleLayerDecision(mask: .brush, strokes: [stroke])
    let scan = CGRect(x: 76, y: 81, width: 1, height: 32)

    func opacity() throws -> [Float] {
        let mask = try #require(StyleMaskCache.shared.mask(for: layer, extent: extent))
        // Core Image writes bitmap rows from the top, so reverse this vertical scan.
        return renderRGBAf(mask, rect: scan, using: engine).reversed().map(\.x)
    }

    let painted = try opacity()
    #expect(painted[0] > 0.99)
    #expect(painted[16] > 0.4 && painted[16] < 0.8)
    #expect(painted[31] < 0.001)
    layer.strokes[0].points = [left, right, left, right]
    #expect(try opacity() == painted)

    var eraser = stroke
    eraser.erases = true
    layer.strokes.append(eraser)
    let erased = try opacity()
    #expect(erased[0] < 0.001)
    #expect(abs(erased[16] - painted[16] * (1 - painted[16])) < 0.002)
}

// MARK: - Highlight Bloom Glow (#11)

@Test(.fastTest, .timeLimit(.minutes(1))) func glowBloomsBrightHighlightsWithoutHazingMidtones() {
    let engine = GradeEngine()
    let rect = CGRect(x: 0, y: 0, width: 128, height: 128)

    // 1. Midtone-only frame should remain essentially haze-free (unlike whole-image CIBloom).
    let midGray = CIImage(color: CIColor(red: 0.45, green: 0.45, blue: 0.45, colorSpace: GradeEngine.rec709)!)
        .cropped(to: rect)
    let glowedMid = StyleTexture(glow: 1.0).apply(to: midGray, strength: 1.0)
    let beforeMid = renderRGBAf(midGray, rect: CGRect(x: 64, y: 64, width: 1, height: 1), using: engine)[0]
    let afterMid = renderRGBAf(glowedMid, rect: CGRect(x: 64, y: 64, width: 1, height: 1), using: engine)[0]
    #expect(abs(afterMid.x - beforeMid.x) < 0.005, "Midtones must not haze over under highlight bloom")

    // 2. Bright highlight over dark background should cast a decaying optical halo into surrounding pixels.
    let dark = CIImage(color: CIColor(red: 0.08, green: 0.08, blue: 0.08, colorSpace: GradeEngine.rec709)!)
        .cropped(to: rect)
    let lamp = CIImage(color: CIColor(red: 1.0, green: 1.0, blue: 1.0, colorSpace: GradeEngine.rec709)!)
        .cropped(to: CGRect(x: 56, y: 56, width: 16, height: 16))
    let scene = lamp.composited(over: dark).cropped(to: rect)
    let bloomed = StyleTexture(glow: 1.0).apply(to: scene, strength: 1.0)

    let nearHalo = renderRGBAf(bloomed, rect: CGRect(x: 74, y: 64, width: 1, height: 1), using: engine)[0].x
    let midHalo = renderRGBAf(bloomed, rect: CGRect(x: 82, y: 64, width: 1, height: 1), using: engine)[0].x
    let farDark = renderRGBAf(bloomed, rect: CGRect(x: 120, y: 64, width: 1, height: 1), using: engine)[0].x

    #expect(nearHalo > 0.14, "Pixels near bright highlight should bloom (got \(nearHalo))")
    #expect(nearHalo > midHalo, "Bloom halo should decay with distance")
    #expect(midHalo > farDark, "Mid halo should remain above dark background")
    #expect(farDark < 0.11, "Far dark background should stay dark")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func glowUsesALinearLightSoftKnee() {
    let engine = GradeEngine()
    let extent = CGRect(x: 0, y: 0, width: 32, height: 32)
    let center = CGRect(x: 16, y: 16, width: 1, height: 1)
    func encode(_ linear: Double) -> Double { 1.099 * pow(linear, 0.45) - 0.099 }
    func glow(_ linear: Double, strength: Double = 1) -> Double {
        let source = patch(SIMD3(repeating: encode(linear)), in: extent)
        let rendered = StyleTexture(glow: 1).apply(to: source, strength: strength)
        return Double(renderRGBAf(rendered, rect: center, using: engine)[0].x)
    }

    #expect(abs(glow(0.35) - encode(0.35)) < 0.002)
    // At the midpoint of the knee, the extracted energy is knee / 4.
    #expect(abs(glow(0.65) - encode(0.65 + 1.4 * 0.25 / 4)) < 0.002)
    // Bright values above the knee contribute the excess above threshold.
    #expect(abs(glow(0.92, strength: 0.1) - encode(0.92 + 0.14 * (0.92 - 0.65))) < 0.002)
}

// MARK: - Pre-Crop Vignette (#12)

@Test(.fastTest, .timeLimit(.minutes(1))) func vignetteIsCenteredAndSizedOnCropRectWhileBrushMaskStaysUncropped() {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.72, green: 0.72, blue: 0.72, colorSpace: GradeEngine.rec709)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))

    // Asymmetric crop: top-right quadrant (x: 200..400, y: 150..300 -> 200x150 output).
    var grade = Grade()
    grade.cropRectangle = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    grade.picture.vignette = 1.0

    let rendered = engine.render(source, with: grade)
    #expect(rendered.extent.size == CGSize(width: 200, height: 150))

    func lumaAt(_ x: CGFloat, _ y: CGFloat) -> Float {
        renderRGBAf(rendered, rect: CGRect(x: x, y: y, width: 1, height: 1), using: engine)[0].x
    }
    let center = lumaAt(100, 75)
    let bl = lumaAt(4, 4)
    let br = lumaAt(195, 4)
    let tl = lumaAt(4, 145)
    let tr = lumaAt(195, 145)

    // Center must be brightest and all four corners must be darkened symmetrically.
    #expect(center > bl + 0.08)
    #expect(center > br + 0.08)
    #expect(center > tl + 0.08)
    #expect(center > tr + 0.08)
    let corners = [bl, br, tl, tr]
    let spread = (corners.max() ?? 0) - (corners.min() ?? 0)
    #expect(spread < 0.02, "Vignette corners on an asymmetric crop must be symmetric, spread=\(spread)")

    // The same field on a source already at the crop size should have the
    // same rolloff. Probe the transition where an oversized radius is visible.
    let cropSizedSource = source.cropped(to: CGRect(origin: .zero, size: rendered.extent.size))
    var uncroppedGrade = grade
    uncroppedGrade.cropRectangle = nil
    let uncropped = engine.render(cropSizedSource, with: uncroppedGrade)
    let rolloff = CGRect(x: 100, y: 75, width: 100, height: 1)
    #expect(renderRGBAf(rendered, rect: rolloff, using: engine) ==
            renderRGBAf(uncropped, rect: rolloff, using: engine))

    // Verify brush masks remain normalized to the uncropped frame (0.75, 0.75 maps to crop center 100, 75).
    let redSource = CIImage(color: CIColor(red: 0.85, green: 0.2, blue: 0.15, colorSpace: GradeEngine.rec709)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
    var brushGrade = Grade()
    brushGrade.cropRectangle = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    brushGrade.styleLayers = [
        StyleLayerDecision(
            styleKey: "mono",
            mask: .brush,
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.75, y: 0.75)], radius: 0.08, hardness: 1.0)]
        )
    ]
    let brushed = engine.render(redSource, with: brushGrade)
    let cropCenter = renderRGBAf(brushed, rect: CGRect(x: 100, y: 75, width: 1, height: 1), using: engine)[0]
    let cropCorner = renderRGBAf(brushed, rect: CGRect(x: 10, y: 10, width: 1, height: 1), using: engine)[0]
    // Center of crop received the mono brush (R ≈ G ≈ B), corner stayed red (R >> B).
    #expect(abs(cropCenter.x - cropCenter.z) < 0.02)
    #expect(cropCorner.x - cropCorner.z > 0.50)
}

// MARK: - Helpers

private func patch(_ rgb: SIMD3<Double>, in rect: CGRect) -> CIImage {
    let color = CIColor(red: rgb.x, green: rgb.y, blue: rgb.z, colorSpace: GradeEngine.rec709)!
    return CIImage(color: color).cropped(to: rect)
}

private func renderRGBAf(_ image: CIImage, rect: CGRect, using engine: GradeEngine) -> [SIMD4<Float>] {
    let width = max(1, Int(rect.width.rounded()))
    let height = max(1, Int(rect.height.rounded()))
    var output = [SIMD4<Float>](repeating: .zero, count: width * height)
    engine.context.render(
        image,
        toBitmap: &output,
        rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
        bounds: rect,
        format: .RGBAf,
        colorSpace: GradeEngine.rec709
    )
    return output
}
