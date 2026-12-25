import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

/// CPU mirror of the picture kernel's neutral tone path: highlights, shadows and brilliance,
/// then pivoted contrast, then the Black Point toe.
private func referenceTone(_ input: Double, contrast: Double, brilliance: Double, highlights: Double,
                           shadows: Double, blackPoint: Double) -> Double {
    var x = input
    if x > 0, x < 1 {
        let inv = 1 - x
        x += 0.85 * shadows * x * inv * inv * inv + 0.85 * highlights * x * x * x * inv
            + 1.80 * brilliance * x * x * inv * inv
    }
    let slope = exp2(contrast * 0.85)
    let pivot = 0.409
    if x > 0, x < 1 {
        x = x < pivot ? pivot * pow(x / pivot, slope) : 1 - (1 - pivot) * pow((1 - x) / (1 - pivot), slope)
    }
    if x < pivot {
        let weight = 1 - max(0, x) / pivot
        x = max(0, x - 0.15 * blackPoint * weight * weight)
    }
    return x
}

private let extremes: [Double] = [-1, 0, 1]

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureKernelMatchesItsToneReferenceForEveryExtremeCombination() {
    let engine = GradeEngine()
    // Sliders at zero change nothing, colours over white included, and a value that isn't a number counts as zero.
    let patches: [SIMD3<Float>] = [
        .zero, SIMD3(repeating: 0.02), SIMD3(repeating: 0.409), SIMD3(repeating: 1), SIMD3(0.8, 0.2, 0.1),
        SIMD3(0.1, 0.5, 0.9), SIMD3(0.31, 0.3, 0.29), SIMD3(1.4, 1.2, 0.9),
    ]
    var invalid = PictureAdjustments()
    invalid.blackPoint = .nan
    invalid.vibrance = .infinity
    invalid.tint = -.infinity
    invalid.definition = .nan
    let picture = pixelRow(patches, height: 16)
    let untouched = engine.readRow(picture)
    #expect(largestDifference(untouched, patches) < 0.001)
    for adjustment in [PictureAdjustments(), invalid] {
        #expect(engine.readRow(engine.adjustPicture(picture, with: adjustment)) == untouched)
    }

    var corners: [[Double]] = []
    for contrast in extremes { for brilliance in extremes { for highlights in extremes {
        for shadows in extremes { for blackPoint in extremes {
            corners.append([contrast, brilliance, highlights, shadows, blackPoint])
        } }
    } } }
    func reference(_ x: Double, _ sliders: [Double]) -> Double {
        referenceTone(x, contrast: sliders[0], brilliance: sliders[1], highlights: sliders[2], shadows: sliders[3],
                      blackPoint: sliders[4])
    }

    let steps = 256
    let ramp = (0...steps).map { Float($0) / Float(steps) }
    let source = pixelRow(ramp.map(grey))
    var worstError: Float = 0, worstDrop: Float = 0
    for sliders in corners {
        for vibrance in [-1.0, 1.0] {
            var adjustment = PictureAdjustments()
            adjustment.contrast = sliders[0]
            adjustment.brilliance = sliders[1]
            adjustment.highlights = sliders[2]
            adjustment.shadows = sliders[3]
            adjustment.blackPoint = sliders[4]
            adjustment.vibrance = vibrance
            let output = engine.readRow(engine.adjustPicture(source, with: adjustment)).map(\.x)
            for (input, value) in zip(ramp, output) {
                worstError = max(worstError, abs(value - Float(reference(Double(input), sliders))))
            }
            for (lower, upper) in zip(output, output.dropFirst()) { worstDrop = max(worstDrop, lower - upper) }
            // White never moves. Black moves only when Black Point lifts it.
            #expect(abs(output[steps] - 1) < 0.002)
            #expect(abs(output[0] - (sliders[4] < 0 ? 0.15 : 0)) < 0.002)
        }
    }
    #expect(worstError < 0.002)
    #expect(worstDrop < 0.0003)

    // The reference itself always rises, also between the extremes: no combination of sliders swaps two tones.
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53) * 2 - 1
    }
    let fine = 1024
    var minimumSlope = Double.infinity
    for sliders in corners + (0..<150).map({ _ in (0..<5).map { _ in next() } }) {
        let tones = (0...fine).map { reference(Double($0) / Double(fine), sliders) }
        // Deepened blacks rest at zero below the new black point.
        let rises = zip(tones, tones.dropFirst()).allSatisfy { $0 < $1 || $0 == 0 && $1 == 0 }
        #expect(rises, "tone inversion for contrast, brilliance, highlights, shadows, black point \(sliders)")
        for index in fine / 5..<fine * 4 / 5 where tones[index] > 0 {
            minimumSlope = min(minimumSlope, (tones[index + 1] - tones[index]) * Double(fine))
        }
    }
    // Measured minimum is 0.054, at contrast -1 with the other sliders pulling the same way.
    #expect(minimumSlope > 0.03)
}

/// Their radius follows the picture's size, so a small preview shows what the full picture gets.
@Test(.fastTest, .timeLimit(.minutes(1))) func definitionAndNoiseReductionMatchBetweenPreviewAndFullResolution() {
    let engine = GradeEngine()
    var definition = PictureAdjustments()
    definition.definition = 1
    var denoise = PictureAdjustments()
    denoise.noiseReduction = 1
    func adjusted(_ line: [Float], _ adjustment: PictureAdjustments) -> [SIMD3<Float>] {
        engine.readRow(engine.adjustPicture(pixelRow(line.map(grey), height: 24), with: adjustment))
    }
    // Broad shading with finer structure on top for Definition. Low ripple for Noise Reduction, with alternating
    // detail in the full picture that the preview is too small to hold.
    func shading(_ x: Float) -> Float { 0.45 + 0.12 * sin(x * 2 * .pi / 900) + 0.06 * sin(x * 2 * .pi / 70) }
    func ripple(_ x: Float) -> Float { 0.45 + 0.025 * sin(x * 2 * .pi / 8) }
    for (adjustment, signal, detail, probes, leastEffect, tolerance) in [
        (definition, shading, Float(0), 300..<2100, Float(0.02), Float(0.004)),
        (denoise, ripple, 0.01, 32..<128, 0.002, 0.008),
    ] {
        let preview = (0..<2400).map { signal(Float($0) + 0.5) }
        let full = (0..<4800).map { signal((Float($0) + 0.5) / 2) + ($0.isMultiple(of: 2) ? detail : -detail) }
        let small = adjusted(preview, adjustment).map(\.x), large = adjusted(full, adjustment).map(\.x)
        #expect(probes.map { abs(small[$0] - preview[$0]) }.max()! > leastEffect)
        #expect(probes.map { abs(large[2 * $0] - full[2 * $0]) }.max()! > leastEffect)
        #expect(probes.map { abs(small[$0] - (large[2 * $0] + large[2 * $0 + 1]) / 2) }.max()! < tolerance)
        // Noise reduction keeps the finest detail.
        if detail > 0 { #expect(large[64] - large[65] > 0.012) }
    }

    // Definition around a hard black-to-white edge with grey texture on both sides: no colour, halo or clipping.
    let line = (0..<1200).map { index -> Float in
        let base: Float = index < 600 ? 0 : 1
        return (index / 40).isMultiple(of: 3) ? base : (index < 600 ? 0.25 : 0.75)
    }
    let result = adjusted(line, definition)
    for (before, after) in zip(line, result) {
        #expect(after.max() - after.min() < 0.001 && after.x >= 0 && after.x <= 1.0005)
        if before == 0 || before == 1 { #expect(abs(after.x - before) < 0.001) }
    }
    // Midtones move away from their surround, and a flat field stays as it was.
    #expect(result[590].x < 0.23 && result[520].x > 0.27)
    #expect(adjusted([Float](repeating: 0.4, count: 600), definition).allSatisfy { abs($0.x - 0.4) < 0.0006 })
    // Only the luminance changes, so the differences between channels survive.
    let tinted = pixelRow([SIMD3<Float>](repeating: SIMD3(0.6, 0.4, 0.3), count: 300)
        + [SIMD3<Float>](repeating: SIMD3(0.3, 0.2, 0.15), count: 300), height: 24)
    let edge = engine.readRow(engine.adjustPicture(tinted, with: definition))[295]
    #expect(edge.x > 0.61 && abs(edge.x - edge.y - 0.2) < 0.002 && abs(edge.y - edge.z - 0.1) < 0.002)
}

/// An sRGB bitmap with its origin at the top left.
private struct Bitmap {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(_ image: CIImage, engine: GradeEngine) {
        width = Int(image.extent.width.rounded())
        height = Int(image.extent.height.rounded())
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        engine.context.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: image.extent, format: .RGBA8,
                              colorSpace: GradeEngine.sRGB)
        pixels = bytes
    }

    func pixel(_ x: Int, _ y: Int) -> SIMD4<Int> {
        let offset = (y * width + x) * 4
        return SIMD4(Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]), Int(pixels[offset + 3]))
    }

    func green(_ x: Int, _ y: Int) -> Int { pixel(x, y).y }

    var darkestBorder: Int {
        let rows = (0..<width).map { min(green($0, 0), green($0, height - 1)) }
        let columns = (0..<height).map { min(green(0, $0), green(width - 1, $0)) }
        return (rows + columns).min()!
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1))) struct ExportFillTests {
    private static let video = URL(fileURLWithPath: "/synthetic.mp4")
    private static let still = URL(fileURLWithPath: "/synthetic.jpg")
    private let engine = GradeEngine()

    private func plan(source: URL = video, preset: String, settings: [String: String] = [:], bounds: CGRect,
                      grade: Grade = Grade(), ext: String? = nil) throws -> ProductionExport.Plan {
        try ProductionExport.Configuration(source: source, preset: preset, settings: settings)
            .resolve(bounds: bounds, grade: grade, aspect: "keep", ext: ext ?? (source == Self.video ? "mp4" : "jpg"))
    }

    private func exported(_ image: CIImage, _ plan: ProductionExport.Plan, _ grade: Grade = Grade()) -> Bitmap {
        Bitmap(ProductionExport.render(image, plan: plan, grade: grade, engine: engine, opaque: true, time: 0.5), engine: engine)
    }

    private func flat(_ level: Double, _ width: Int, _ height: Int) -> CIImage {
        flatPicture(SIMD3(repeating: level), in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    @Test func picturesMeetTheirFillOnWholePixelsWithoutEdgeLines() throws {
        func fitted(_ width: Double, _ height: Double, in frame: CGRect) -> CGRect? {
            ProductionExport.fittedRect(for: CGSize(width: width, height: height), in: frame)
        }
        func frame(_ width: Double, _ height: Double) -> CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
        #expect(fitted(1920, 1080, in: frame(1080, 1920)) == CGRect(x: 0, y: 656, width: 1080, height: 608))
        // An odd picture in an odd frame still has equal, whole margins.
        let odd = try #require(fitted(1501, 1000, in: frame(1001, 1001)))
        #expect(odd.minX == 0 && odd.width == 1001 && abs(odd.height - 1001 * 1000.0 / 1501) <= 1)
        #expect(odd.minY == 1001 - odd.maxY && odd.minY == odd.minY.rounded())
        // A mismatch under a pixel fills the frame. A frame's offset carries through, and an empty one has no fit.
        #expect(fitted(6000, 4000, in: frame(1280, 853)) == frame(1280, 853))
        let window = CGRect(x: 43, y: 43, width: 994, height: 1264)
        #expect(fitted(100, 100, in: window) == CGRect(x: 43, y: 178, width: 994, height: 994))
        #expect(fitted(100, 100, in: frame(0.5, 9)) == nil && fitted(0, 0, in: frame(10, 10)) == nil)
        let sliver = try #require(fitted(10_000, 1, in: frame(100, 100)))
        #expect(sliver.height >= 1 && sliver.width == 100)

        // 6000 x 4000 to a 1280 long edge is 1280 x 853.33, which must not leave a dark line in the still.
        let large = flat(1, 6000, 4000)
        let still = try plan(source: Self.still, preset: "custom", settings: ["longEdge": "1280"], bounds: large.extent)
        #expect(still.width == 1280 && still.height == 853)
        #expect(Bitmap(ProductionExport.renderPreview(large, plan: still, grade: Grade(), engine: engine),
                       engine: engine).darkestBorder >= 254)
        // A video of nearly the frame's shape covers it and is cropped.
        let hd = flat(1, 1920, 1080)
        for fill in ["color", "blur"] {
            let near = try plan(preset: "whatsapp-480p", settings: ["fill": fill], bounds: hd.extent)
            #expect(near.width == 854 && near.height == 480)
            #expect(exported(hd, near).darkestBorder >= 250)
        }

        // A 4:5 crop lands on whole pixels, up to two off the frame's shape. It fills the frame in the photo and in a
        // smaller preview, and only a crop of another shape is padded.
        for (width, height, fills) in [(1500, 1873, true), (900, 1123, true), (700, 874, true), (900, 1110, false)] {
            var grade = Grade()
            grade.cropRectangle = CGRect(x: 0.1, y: 0.1, width: Double(width) / 6000, height: Double(height) / 4000)
            let feed = try plan(source: Self.still, preset: "instagram-feed", bounds: large.extent, grade: grade)
            #expect(feed.crop.size == CGSize(width: width, height: height) && feed.padsPicture == !fills)
            let preview = ProductionExport.renderPreview(large, plan: feed, grade: grade, engine: engine,
                                                         size: CGSize(width: 540, height: 675))
            for picture in [exported(large, feed, grade), Bitmap(preview, engine: engine)] {
                #expect((picture.darkestBorder >= 250) == fills, "\(width) x \(height) in \(picture.width)")
            }
            #expect(InstagramPreflight.contentRect(sourceCropSize: feed.crop.size, outputSize: CGSize(width: 1080, height: 1350),
                                                   aspect: "keep", fill: feed.fill).height == (fills ? 1350 : 1332))
        }

        // A dark picture, enlarged or reduced: its first and last pixels are as dark as its middle, next to pure fill.
        let enlarged = flat(0.1, 640, 360), sameSize = flat(0.1, 1080, 1350)
        let cases: [(CIImage, [String: String], CGFloat)] = [
            (enlarged, ["fill": "matte"], 43), (enlarged, ["fillColor": "ffffff"], 0),
            (sameSize, ["fill": "matte"], 43), (sameSize, ["fill": "matte", "matteWidth": "0"], 0),
        ]
        for (picture, settings, inset) in cases {
            let feed = try plan(preset: "instagram-feed", settings: settings, bounds: picture.extent)
            if feed.fill == .matte {
                let border = ProductionExport.matteBorder(for: CGSize(width: 1080, height: 1350), plan: feed)
                #expect(border == inset)
            }
            let output = exported(picture, feed)
            let area = try #require(ProductionExport.fittedRect(for: picture.extent.size,
                                                                in: frame(1080, 1350).insetBy(dx: inset, dy: inset)))
            let columns = Int(area.minX)..<Int(area.maxX), rows = Int(area.minY)..<Int(area.maxY)
            let centre = output.green(540, 675)
            #expect(centre < 140)
            for x in 0..<1080 { #expect(output.green(x, 675) == (columns.contains(x) ? centre : 255), "\(settings) at \(x)") }
            for y in 0..<1350 { #expect(output.green(540, y) == (rows.contains(y) ? centre : 255), "\(settings) at \(y)") }
        }
    }

    @Test func paddingUsesTheFillColourAndTransparencyTheJPEGBackground() throws {
        let source = flat(1, 1920, 1080)
        let story = try plan(preset: "instagram-story", settings: ["fillColor": "#336699"], bounds: source.extent)
        #expect(story.fill == nil && story.fillColor == "336699")
        #expect(try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONEncoder().encode(story)).fillColor == "336699")
        let frame = exported(source, story)
        let padding = frame.pixel(540, 100)
        #expect(abs(padding.x - 0x33) <= 1 && abs(padding.y - 0x66) <= 1 && abs(padding.z - 0x99) <= 1)
        #expect(frame.pixel(540, 960) == SIMD4(255, 255, 255, 255))
        // Without a colour the padding is black, up to a hard edge.
        let plain = try plan(preset: "instagram-story", bounds: source.extent)
        #expect(plain.fillColor == nil)
        let black = exported(source, plain)
        #expect(black.pixel(540, 655) == SIMD4(0, 0, 0, 255) && black.pixel(540, 1264) == SIMD4(0, 0, 0, 255))
        #expect(black.green(540, 656) == 255 && black.green(540, 1263) == 255)

        // The colour belongs to Color fill on opaque outputs, and must have six digits.
        #expect(try plan(preset: "instagram-story", settings: ["fill": "blur", "fillColor": "336699"],
                         bounds: source.extent).fillColor == nil)
        #expect(try plan(source: Self.still, preset: "custom",
                         settings: ["format": "png", "aspect": "1:1", "fillColor": "336699"],
                         bounds: source.extent, ext: "png").fillColor == nil)
        for (preset, colour) in [("instagram-story", "blue"), ("prototype", "336699")] {
            #expect(throws: LuttyError.self) {
                try ProductionExport.Configuration(source: Self.video, preset: preset, settings: ["fillColor": colour])
            }
        }

        // A picture transparent on its left half shows the JPEG background there, and the fill around it.
        let half = flatPicture(SIMD3(repeating: 0.2), in: CGRect(x: 500, y: 0, width: 500, height: 1000))
            .composited(over: CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        let wide = try plan(source: Self.still, preset: "custom",
                            settings: ["aspect": "2:1", "longEdge": "1000", "jpegBackground": "ffffff", "fillColor": "ff0000"],
                            bounds: half.extent)
        #expect(wide.width == 1000 && wide.height == 500)
        let jpeg = Bitmap(ProductionExport.renderPreview(half, plan: wide, grade: Grade(), engine: engine), engine: engine)
        #expect(jpeg.pixel(100, 250) == SIMD4(255, 0, 0, 255))
        #expect(jpeg.pixel(300, 250) == SIMD4(255, 255, 255, 255))
        #expect(jpeg.pixel(700, 250).x < 140)
    }

    /// Bilinear reduction turns fine stripes into moiré, a deviation of 0.17. Lanczos averages them to grey.
    @Test func reducedPicturesUseLanczosForVideosStillsAndPreviews() throws {
        func stripes(_ width: Int, _ height: Int, every size: Int) throws -> CIImage {
            let generator = try #require(CIFilter(name: "CIStripesGenerator", parameters: [
                "inputColor0": CIColor.white, "inputColor1": CIColor.black, "inputWidth": size, "inputSharpness": 1,
            ])?.outputImage)
            return generator.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        }
        func middleRow(_ frame: Bitmap) -> [Double] {
            (frame.width / 4..<frame.width * 3 / 4).map { Double(frame.green($0, frame.height / 2)) / 255 }
        }
        func deviation(_ values: [Double]) -> Double {
            let mean = values.reduce(0, +) / Double(values.count)
            return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
        }
        let wide = try stripes(4300, 2000, every: 3)
        for fill in ["blur", "matte"] {
            let story = try plan(preset: "instagram-story", settings: ["fill": fill], bounds: wide.extent)
            let preview = ProductionExport.renderPreview(wide, plan: story, grade: Grade(), engine: engine)
            #expect(deviation(middleRow(Bitmap(preview, engine: engine))) < 0.03, "\(fill)")
        }
        let small = try stripes(256, 144, every: 1)
        let settings = ["longEdge": "60"]
        let video = try plan(preset: "custom", settings: settings, bounds: small.extent)
        let png = try plan(source: Self.still, preset: "custom", settings: settings.merging(["format": "png"]) { $1 },
                           bounds: small.extent, ext: "png")
        #expect(video.width == 60 && png.width == video.width && png.height == video.height)
        let frame = middleRow(exported(small, video)), picture = middleRow(exported(small, png))
        #expect(deviation(frame) < 0.03)
        #expect(zip(frame, picture).allSatisfy { abs($0 - $1) < 0.01 })
    }

    @Test func previewMatchesTheExportOfAGradedPictureForEveryFill() throws {
        // A light field with a dark band and a coloured block, graded with everything that isn't one colour table.
        let field = flatPicture(SIMD3(0.8, 0.75, 0.7), in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let band = flatPicture(SIMD3(0.1, 0.15, 0.3), in: CGRect(x: 0, y: 0, width: 1920, height: 300))
        let block = flatPicture(SIMD3(0.9, 0.2, 0.1), in: CGRect(x: 1300, y: 500, width: 620, height: 580))
        let source = block.composited(over: band.composited(over: field))
        var grade = Grade()
        grade.look = Cube(stock: .tealAmber)
        grade.picture.exposure = -0.2
        grade.picture.contrast = 0.2
        grade.picture.warmth = 0.3
        grade.picture.vignette = 0.6
        grade.picture.colours = [ColourChange(sample: ColourSample(hue: 8, saturation: 0.9, brightness: 0.9), hue: 0.5, brightness: -0.3)]
        grade.picture.curve = BrightnessCurve(points: [.init(x: 0, y: 0.04), .init(x: 0.5, y: 0.6), .init(x: 1, y: 1)])
        grade.styleLayers = [StyleLayerDecision(styleKey: "mono", strength: 0.6)]
        var detailed = grade
        detailed.picture.definition = 0.5
        detailed.styleLayers[0].texture = StyleTexture(glow: 0.4, grain: 0.6, halation: 0.4)

        let fills = [[:], ["fill": "blur"], ["fill": "matte"], ["fill": "matte", "matteWidth": "0.15", "matteColor": "808080"]]
        for settings in fills {
            // At the same size the pixels are the same, grain included.
            let feed = try plan(preset: "instagram-feed", settings: settings, bounds: source.extent)
            let output = exported(source, feed, detailed)
            let same = ProductionExport.renderPreview(source, plan: feed, grade: detailed, engine: engine, time: 0.5)
            let isSame = Bitmap(same, engine: engine).pixels == output.pixels
            #expect(isSame, "\(settings)")

            // The app previews a small copy of the picture in a frame smaller than the output.
            let proxy = source.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
            for preset in ["instagram-story", "instagram-feed", "whatsapp-480p", "youtube-1080p"] {
                let plan = try plan(preset: preset, settings: settings, bounds: source.extent)
                let output = exported(source, plan, grade)
                let size = CGSize(width: plan.width / 2, height: plan.height / 2)
                let preview = ProductionExport.renderPreview(proxy, plan: plan, grade: grade, engine: engine, size: size)
                #expect(preview.extent == CGRect(origin: .zero, size: size))
                let worst = largestDifference(output, Bitmap(preview, engine: engine))
                #expect(largestDifference(output, exported(source, plan)) > 40)
                #expect(worst <= 10, "\(preset) \(settings): preview differs from export by \(worst)")
            }
        }
    }

    /// Placement on whole pixels at two scales can differ by a preview pixel, so each sample of the export is matched
    /// with the preview pixel at the same place or one next to it.
    private func largestDifference(_ output: Bitmap, _ preview: Bitmap) -> Int {
        var worst = 0
        for v in stride(from: 0.02, through: 0.98, by: 0.04) {
            for u in stride(from: 0.02, through: 0.98, by: 0.04) {
                let a = output.pixel(Int(u * Double(output.width)), Int(v * Double(output.height)))
                let x = Int(u * Double(preview.width)), y = Int(v * Double(preview.height))
                var closest = Int.max
                for dy in -1...1 { for dx in -1...1 {
                    let b = preview.pixel(min(preview.width - 1, max(0, x + dx)), min(preview.height - 1, max(0, y + dy)))
                    closest = min(closest, max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)))
                } }
                worst = max(worst, closest)
            }
        }
        return worst
    }
}
