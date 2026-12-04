import CoreImage
import Foundation
import Testing
@testable import LuttyCore

private let frame = CGRect(x: 0, y: 0, width: 120, height: 80)

/// Four coloured quadrants: red lower-left, green lower-right, blue upper-right, white upper-left.
private func quadrants(in rect: CGRect = frame) -> CIImage {
    func block(_ color: CIColor, _ x: CGFloat, _ y: CGFloat) -> CIImage {
        CIImage(color: color).cropped(to: CGRect(x: rect.minX + x * rect.width / 2, y: rect.minY + y * rect.height / 2,
                                                 width: rect.width / 2, height: rect.height / 2))
    }
    return block(.red, 0, 0).composited(over: block(.green, 1, 0)).composited(over: block(.blue, 1, 1))
        .composited(over: block(.white, 0, 1))
}

private func bitmap(_ image: CIImage, engine: GradeEngine) -> [UInt8] {
    let extent = image.extent.integral
    var pixels = [UInt8](repeating: 0, count: Int(extent.width) * Int(extent.height) * 4)
    engine.context.render(image, toBitmap: &pixels, rowBytes: Int(extent.width) * 4, bounds: extent,
                          format: .RGBA8, colorSpace: GradeEngine.sRGB)
    return pixels
}

private func pixel(_ image: CIImage, x: CGFloat, y: CGFloat, engine: GradeEngine) -> [UInt8] {
    var value = [UInt8](repeating: 0, count: 4)
    engine.context.render(image, toBitmap: &value, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                          format: .RGBA8, colorSpace: GradeEngine.sRGB)
    return value
}

/// A bitmap-backed image in the working space, from a function of pixel column and row (row 0 at the bottom).
private func pixels(width: Int, height: Int, _ value: (Int, Int) -> (Float, Float, Float)) -> CIImage {
    var data = [Float](repeating: 1, count: width * height * 4)
    for row in 0..<height {
        for column in 0..<width {
            let colour = value(column, height - 1 - row)
            let index = (row * width + column) * 4
            (data[index], data[index + 1], data[index + 2]) = colour
        }
    }
    return CIImage(bitmapData: Data(bytes: data, count: data.count * 4), bytesPerRow: width * 16,
                   size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.rec709)
}

/// Working-space values of a region, four floats per pixel with the top row first.
private func values(_ image: CIImage, in rect: CGRect? = nil, engine: GradeEngine) -> [Float] {
    let bounds = (rect ?? image.extent).integral
    var result = [Float](repeating: 0, count: Int(bounds.width) * Int(bounds.height) * 4)
    engine.context.render(image, toBitmap: &result, rowBytes: Int(bounds.width) * 16, bounds: bounds,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return result
}

private func geometry(_ edit: (inout PictureGeometry) -> Void) -> PictureGeometry {
    var value = PictureGeometry()
    edit(&value)
    return value
}

@Test(.fastTest, .timeLimit(.minutes(1))) func identityGeometryLeavesTheFrameAndCropUntouched() {
    var grade = Grade()
    grade.crop = .square
    let source = CGRect(x: 16, y: 32, width: 120, height: 80)
    let framing = grade.framing(in: source)
    #expect(framing.canvas == source)
    #expect(framing.isRectilinear)
    #expect(grade.cropBounds(in: source) == FrameCrop.square.rectangle(in: source))
    grade.cropRectangle = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
    #expect(grade.cropBounds(in: source) == CropGeometry.pixels(grade.cropRectangle!, in: source))
    #expect(grade.normalizedCrop(for: source.size) == grade.cropRectangle)
    grade.geometry.focalLength35 = 50
    #expect(grade.geometry.isIdentity)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func quarterTurnsAndFlipsMovePixelsExactly() {
    let engine = GradeEngine()
    let source = quadrants()
    var grade = Grade()
    grade.geometry.turn(clockwise: true)
    let turned = engine.render(source, with: grade)
    #expect(turned.extent == CGRect(x: 0, y: 0, width: 80, height: 120))
    // A clockwise turn carries the upper-left quadrant to the upper-right.
    #expect(pixel(turned, x: 60, y: 90, engine: engine) == [255, 255, 255, 255])
    #expect(pixel(turned, x: 20, y: 90, engine: engine) == [255, 0, 0, 255])
    #expect(pixel(turned, x: 60, y: 30, engine: engine) == [0, 0, 255, 255])

    for _ in 0..<3 { grade.geometry.turn(clockwise: true) }
    #expect(grade.geometry == PictureGeometry())
    grade.geometry.turn(clockwise: false)
    #expect(grade.geometry.quarterTurns == 3)

    var mirrored = Grade()
    mirrored.geometry.flip(horizontal: true)
    let flipped = engine.render(source, with: mirrored)
    #expect(pixel(flipped, x: 30, y: 20, engine: engine) == [0, 255, 0, 255])
    #expect(pixel(flipped, x: 90, y: 60, engine: engine) == [255, 255, 255, 255])
    mirrored.geometry.flip(horizontal: true)
    #expect(mirrored.geometry.isIdentity)

    var both = Grade()
    both.geometry.flip(horizontal: true)
    both.geometry.flip(horizontal: false)
    both.geometry.turn(clockwise: true)
    both.geometry.turn(clockwise: true)
    #expect(bitmap(engine.render(source, with: both), engine: engine) == bitmap(source, engine: engine))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func perspectiveAndStraightenFollowTheirDocumentedDirections() {
    func width(_ quad: [CGPoint], top: Bool) -> Double { top ? abs(quad[2].x - quad[3].x) : abs(quad[1].x - quad[0].x) }
    func height(_ quad: [CGPoint], right: Bool) -> Double { right ? abs(quad[2].y - quad[1].y) : abs(quad[3].y - quad[0].y) }

    let tilted = PictureFraming(source: frame, geometry: geometry { $0.vertical = 12 }).quad
    #expect(width(tilted, top: true) > width(tilted, top: false) + 4)
    let panned = PictureFraming(source: frame, geometry: geometry { $0.horizontal = 12 }).quad
    #expect(height(panned, right: true) > height(panned, right: false) + 4)

    // Positive straighten turns the picture counter-clockwise: the bottom edge rises to the right.
    let rotated = PictureFraming(source: frame, geometry: geometry { $0.straighten = 10 })
    #expect(rotated.quad[1].y > rotated.quad[0].y + 10)
    #expect(!rotated.isRectilinear)
    #expect(rotated.canvas.width > frame.width && rotated.canvas.height > frame.height)

    let framing = PictureFraming(source: frame, geometry: geometry {
        $0.straighten = -7.5; $0.vertical = 9; $0.horizontal = -6; $0.stretch = 1.25; $0.quarterTurns = 1
    })
    for point in [CGPoint(x: 0, y: 0), CGPoint(x: 37, y: 61), CGPoint(x: 120, y: 80)] {
        let back = framing.sourcePoint(framing.point(point))
        #expect(abs(back.x - point.x) < 1e-6 && abs(back.y - point.y) < 1e-6)
    }
    #expect(abs(framing.baseAspect - 80.0 / 150.0) < 1e-9)

    // Extreme perspective on an ultra-wide lens is reduced instead of folding the frame over.
    let extreme = PictureFraming(source: frame, geometry: geometry {
        $0.vertical = 30; $0.horizontal = 30; $0.focalLength35 = 12
    })
    #expect(extreme.quad.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    #expect(extreme.canvas.width < 4000 && extreme.canvas.height < 4000)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func turnsAndFlipsCarryCorrectionsWithThePicture() {
    func normalizedSet(_ framing: PictureFraming) -> [CGPoint] {
        framing.normalizedQuad.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    }
    for start in [geometry { $0.vertical = 11 }, geometry { $0.horizontal = -8 }, geometry { $0.straighten = 6 }] {
        var turned = start
        turned.turn(clockwise: true)
        // The output of the turned edit is the previous output rotated clockwise: (x, y) → (y, 1 − x).
        let expected = PictureFraming(source: frame, geometry: start).normalizedQuad
            .map { CGPoint(x: $0.y, y: 1 - $0.x) }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        let actual = normalizedSet(PictureFraming(source: frame, geometry: turned))
        for (a, b) in zip(actual, expected) { #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01) }
        var back = turned
        back.turn(clockwise: false)
        #expect(abs(back.vertical - start.vertical) < 1e-12 && abs(back.horizontal - start.horizontal) < 1e-12)
    }
    let start = geometry { $0.vertical = 7; $0.horizontal = 5; $0.straighten = 4 }
    var mirrored = start
    mirrored.flip(horizontal: true)
    let expected = PictureFraming(source: frame, geometry: start).normalizedQuad
        .map { CGPoint(x: 1 - $0.x, y: $0.y) }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    let actual = normalizedSet(PictureFraming(source: frame, geometry: mirrored))
    for (a, b) in zip(actual, expected) { #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cropsNeverLeaveThePicture() {
    let engine = GradeEngine()
    // A generated colour has no edge to sample past, so use real pixels.
    let source = pixels(width: 240, height: 160) { _, _ in (1, 0, 0) }
    let extremes: [PictureGeometry] = [
        geometry { $0.straighten = 45 }, geometry { $0.straighten = -45 }, geometry { $0.straighten = 0.3 },
        geometry { $0.vertical = 30 }, geometry { $0.horizontal = -30 },
        geometry { $0.vertical = -30; $0.horizontal = 30; $0.straighten = 31 },
        geometry { $0.stretch = 2; $0.straighten = -12; $0.quarterTurns = 1; $0.flipHorizontal = true },
        geometry { $0.stretch = 0.5; $0.vertical = 18; $0.flipVertical = true },
        geometry { $0.stretch = 2 }, geometry { $0.stretch = 0.6 }, geometry { $0.stretch = 1.33; $0.quarterTurns = 3 },
        geometry { $0.distortion = 1 }, geometry { $0.distortion = -1 },
        geometry { $0.distortion = -0.6; $0.straighten = 9; $0.horizontal = 12 },
        geometry { $0.distortion = 0.8; $0.straighten = -20; $0.stretch = 0.7 },
    ]
    for edit in extremes {
        for preset in [FrameCrop.original, .square, .vertical, .cinema] {
            var grade = Grade()
            grade.geometry = edit
            grade.crop = preset
            let output = engine.render(source, with: grade)
            #expect(output.extent.width >= 1 && output.extent.height >= 1)
            // Any sample off the picture would be transparent, so every pixel must be opaque red.
            let values = bitmap(output, engine: engine)
            var clean = true
            for index in stride(from: 0, to: values.count, by: 4) where values[index] < 250 || values[index + 3] < 255 {
                clean = false
                break
            }
            #expect(clean, "\(edit) \(preset)")
            if let ratio = preset.ratio {
                #expect(abs(output.extent.width / output.extent.height - ratio) < 0.06 * max(1, ratio))
            }
        }
        // A stored rectangle that no longer fits is pulled back onto the picture.
        var stored = Grade()
        stored.geometry = edit
        stored.cropRectangle = CGRect(x: 0, y: 0, width: 1, height: 1)
        let framing = stored.framing(in: source.extent)
        #expect(framing.contains(stored.normalizedCrop(in: framing)))
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cropHelpersShrinkConstrainAndPlaceInsideTheQuad() {
    let framing = PictureFraming(source: CGRect(x: 0, y: 0, width: 1200, height: 800),
                                 geometry: geometry { $0.straighten = 12 })
    let full = CropGeometry.full
    #expect(!framing.contains(full))
    let fitted = framing.fit(full)
    #expect(framing.contains(fitted, tolerance: 0))
    #expect(abs(fitted.midX - 0.5) < 1e-6 && abs(fitted.midY - 0.5) < 1e-6)
    #expect(framing.fit(fitted) == fitted)

    let largest = framing.largest(aspect: 1.5)
    #expect(framing.contains(largest, tolerance: 0))
    let pixels = framing.pixels(largest)
    #expect(abs(pixels.width / pixels.height - 1.5) < 0.01)
    // Nothing of the same shape and centre that is noticeably larger still fits.
    let bigger = largest.insetBy(dx: -largest.width * 0.01, dy: -largest.height * 0.01)
    #expect(!framing.contains(bigger, tolerance: 0))

    // A drag that would leave the picture stops at its edge.
    let start = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    let target = CGRect(x: 0.0, y: 0.4, width: 0.2, height: 0.2)
    let stopped = framing.constrain(from: start, to: target)
    #expect(framing.contains(stopped, tolerance: 0))
    #expect(stopped.minX < start.minX && stopped.minX > target.minX)
    #expect(framing.constrain(from: start, to: start.offsetBy(dx: 0.01, dy: 0)) == start.offsetBy(dx: 0.01, dy: 0))

    let placed = framing.place(size: CGSize(width: 0.3, height: 0.3), near: CGPoint(x: 0.02, y: 0.02))
    #expect(framing.contains(placed, tolerance: 0))
    #expect(abs(placed.width - 0.3) < 1e-9 && abs(placed.height - 0.3) < 1e-9)

    // Rectilinear edits accept the whole canvas.
    let turned = PictureFraming(source: CGRect(x: 0, y: 0, width: 1200, height: 800), geometry: geometry { $0.quarterTurns = 1 })
    #expect(turned.canvas.size == CGSize(width: 800, height: 1200))
    #expect(turned.fit(full) == full)
    #expect(turned.contains(full))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func geometryCodingOmitsDefaultsAndReadsOlderEdits() throws {
    #expect(String(data: try JSONEncoder().encode(PictureGeometry()), encoding: .utf8) == "{}")
    #expect(try JSONDecoder().decode(PictureGeometry.self, from: Data("{}".utf8)) == PictureGeometry())
    let edit = geometry {
        $0.quarterTurns = 3; $0.flipVertical = true; $0.stretch = 1.33; $0.vertical = -4.5
        $0.focalLength35 = 35; $0.straighten = 2.25
    }
    #expect(try JSONDecoder().decode(PictureGeometry.self, from: JSONEncoder().encode(edit)) == edit)
    #expect(edit.isValid)
    let stray = geometry { $0.quarterTurns = 7; $0.straighten = 400; $0.stretch = .nan; $0.vertical = -90 }
    #expect(!stray.isValid)
    #expect(stray.normalized.isValid)
    #expect(stray.normalized.quarterTurns == 3 && stray.normalized.straighten == 45 && stray.normalized.stretch == 1)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func vignetteCentresOnTheDeliveredFrame() {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.7, green: 0.7, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 240))
    var grade = Grade()
    grade.picture.vignette = 1
    // Uncropped renders are the same bytes as the vignette applied to the bare image.
    #expect(bitmap(engine.render(source, with: grade), engine: engine)
        == bitmap(engine.adjustPicture(source, with: grade.picture), engine: engine))

    grade.cropRectangle = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    let cropped = engine.render(source, with: grade)
    let left = pixel(cropped, x: 4, y: 120, engine: engine)[0]
    let right = pixel(cropped, x: 195, y: 120, engine: engine)[0]
    let middle = pixel(cropped, x: 100, y: 120, engine: engine)[0]
    #expect(abs(Int(left) - Int(right)) <= 2)
    #expect(Int(middle) > Int(left) + 20)

    // A straightened crop keeps the vignette centred on its own middle too.
    grade.geometry.straighten = 20
    let rotated = engine.render(source, with: grade)
    let a = pixel(rotated, x: 2, y: rotated.extent.midY, engine: engine)[0]
    let b = pixel(rotated, x: rotated.extent.maxX - 3, y: rotated.extent.midY, engine: engine)[0]
    #expect(abs(Int(a) - Int(b)) <= 3)
}

// MARK: Resampling

@Test(.fastTest, .timeLimit(.minutes(1))) func resamplingKeepsFineDetailAndExactQuarterTurns() {
    let engine = GradeEngine()
    // Stripes four and eight pixels wide per cycle. A bilinear filter loses about a fifth of the finer set
    // at these angles; the bicubic filter must keep at least nine tenths.
    for (period, floor) in [(4, 0.90), (8, 0.95)] {
        let source = pixels(width: 400, height: 300) { x, _ in (x / (period / 2)) % 2 == 0 ? (0.8, 0.8, 0.8) : (0.2, 0.2, 0.2) }
        for angle in [0.5, 2.0, -7.0] {
            var grade = Grade()
            grade.geometry.straighten = angle
            let output = engine.render(source, with: grade)
            let patch = values(output, in: CGRect(x: output.extent.midX - 50, y: output.extent.midY - 50, width: 100, height: 100),
                               engine: engine)
            var sum = 0.0, squares = 0.0, count = 0.0
            for index in stride(from: 0, to: patch.count, by: 4) {
                sum += Double(patch[index]); squares += Double(patch[index]) * Double(patch[index]); count += 1
            }
            let mean = sum / count
            let contrast = (squares / count - mean * mean).squareRoot() / 0.3
            #expect(contrast > floor, "period \(period) at \(angle)°: \(contrast)")
            #expect(abs(mean - 0.5) < 0.01)
        }
    }

    // Odd sizes turn about a half-pixel centre and must still land on whole pixels, with every value intact.
    let odd = pixels(width: 121, height: 81) { x, y in (Float(x) / 121, Float(y) / 81, Float((x + y) % 2)) }
    var grade = Grade()
    grade.geometry.turn(clockwise: true)
    let turned = engine.render(odd, with: grade)
    #expect(turned.extent == CGRect(x: 0, y: 0, width: 81, height: 121))
    let original = values(odd, engine: engine), rotated = values(turned, engine: engine)
    var exact = true
    for y in 0..<81 {
        for x in 0..<121 {
            // Source (x, y) from the top-left lands at column 80 − y, row x after a clockwise turn.
            let from = (y * 121 + x) * 4, to = (x * 81 + (80 - y)) * 4
            if original[from] != rotated[to] || original[from + 1] != rotated[to + 1] || original[from + 2] != rotated[to + 2] {
                exact = false
            }
        }
    }
    #expect(exact)
    for _ in 0..<3 { grade.geometry.turn(clockwise: true) }
    grade.geometry.flip(horizontal: true)
    grade.geometry.flip(horizontal: true)
    #expect(values(engine.render(odd, with: grade), engine: engine) == original)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func narrowingStretchFiltersDetailInsteadOfAliasing() {
    let engine = GradeEngine()
    // One-pixel stripes squeezed to 0.7× are finer than the narrower picture can hold. Interpolating
    // alone turns them into broad false bands; the filtered result is close to even grey.
    let source = pixels(width: 600, height: 60) { x, _ in x % 2 == 0 ? (0.8, 0.8, 0.8) : (0.2, 0.2, 0.2) }
    for edit in [geometry { $0.stretch = 0.7 }, geometry { $0.stretch = 0.7; $0.straighten = 1.5 },
                 geometry { $0.stretch = 0.7; $0.quarterTurns = 1 }] {
        var grade = Grade()
        grade.geometry = edit
        let output = engine.render(source, with: grade)
        let row = values(output, engine: engine)
        var sum = 0.0, squares = 0.0, count = 0.0, opaque = true
        for index in stride(from: 0, to: row.count, by: 4) {
            sum += Double(row[index]); squares += Double(row[index]) * Double(row[index]); count += 1
            if row[index + 3] < 0.999 { opaque = false }
        }
        let mean = sum / count
        #expect(opaque)
        #expect(abs(mean - 0.5) < 0.02, "\(mean)")
        #expect((squares / count - mean * mean).squareRoot() < 0.06, "\(edit)")
    }
    let narrowed = engine.render(source, with: { var grade = Grade(); grade.geometry.stretch = 0.7; return grade }())
    #expect(narrowed.extent == CGRect(x: 0, y: 0, width: 420, height: 60))
}

@Test(.fastTest, .timeLimit(.minutes(1))) func tilesOfAWarpedRenderMatchTheWholeRender() {
    let engine = GradeEngine()
    let source = pixels(width: 700, height: 500) { x, y in
        (Float(x % 37) / 36, Float(y % 29) / 28, Float((x / 16 + y / 16) % 2))
    }
    for edit in [geometry { $0.straighten = 11; $0.vertical = 14; $0.horizontal = -9 },
                 geometry { $0.distortion = 0.9; $0.straighten = -6 }, geometry { $0.distortion = -0.8 },
                 geometry { $0.stretch = 0.6; $0.distortion = 0.5; $0.straighten = 3; $0.quarterTurns = 1 }] {
        var grade = Grade()
        grade.geometry = edit
        let output = engine.render(source, with: grade, showFullCanvas: true)
        let extent = output.extent
        let whole = values(output, engine: engine)
        let width = Int(extent.width), height = Int(extent.height)
        // Each tile asks the kernel for its own slice of the source. A slice that is too small shows as a mismatch.
        let midX = (extent.midX).rounded(.down), midY = (extent.midY).rounded(.down)
        for tile in [CGRect(x: 0, y: 0, width: 96, height: 80), CGRect(x: extent.maxX - 96, y: extent.maxY - 80, width: 96, height: 80),
                     CGRect(x: midX - 48, y: 0, width: 96, height: 80), CGRect(x: 0, y: midY - 40, width: 96, height: 80),
                     CGRect(x: midX - 20, y: midY - 30, width: 96, height: 80)] {
            let part = values(output, in: tile, engine: engine)
            var worst: Float = 0
            for row in 0..<80 {
                for column in 0..<96 {
                    let wholeRow = height - Int(tile.maxY) + row
                    let a = (wholeRow * width + Int(tile.minX) + column) * 4, b = (row * 96 + column) * 4
                    for channel in 0..<4 { worst = max(worst, abs(whole[a + channel] - part[b + channel])) }
                }
            }
            #expect(worst < 0.002, "\(edit) \(tile): \(worst)")
        }
    }
}

// MARK: Lens distortion

@Test(.fastTest, .timeLimit(.minutes(1))) func barrelDistortionIsStraightenedToWithinAPixel() {
    let engine = GradeEngine()
    let width = 600, height = 400
    let centre = SIMD2(Double(width) / 2, Double(height) / 2)
    let radius = (centre.x * centre.x + centre.y * centre.y).squareRoot()
    let amount = 0.5, k1 = -0.30 * amount
    let lines = [-250.0, -120, 0, 120, 250]
    // Brown–Conrady, first radial term: an ideal point u (in half-diagonals) is imaged at u · (1 + k₁|u|²).
    // The fixture is built from that model alone, by iterating for the ideal point behind each pixel.
    let source = pixels(width: width, height: height) { x, y in
        let seen = (SIMD2(Double(x) + 0.5, Double(y) + 0.5) - centre) / radius
        var ideal = seen
        for _ in 0..<40 { ideal = seen / (1 + k1 * (ideal.x * ideal.x + ideal.y * ideal.y)) }
        let offset = ideal.x * radius
        var light = 0.0
        for line in lines { light += exp(-(offset - line) * (offset - line) / (2 * 1.5 * 1.5)) }
        return (Float(light), Float(light), Float(light))
    }
    func bow(_ image: CIImage) -> (bow: Double, worst: Double) {
        let data = values(image, engine: engine)
        var bow = 0.0, worst = 0.0
        for line in lines {
            var found: [Double] = []
            for y in stride(from: 30, through: height - 30, by: 34) {
                let row = height - 1 - y
                var weight = 0.0, moment = 0.0
                for x in max(0, Int(centre.x + line) - 40)...min(width - 1, Int(centre.x + line) + 40) {
                    let value = Double(data[(row * width + x) * 4])
                    weight += value; moment += value * (Double(x) + 0.5)
                }
                if weight > 0.5 { found.append(moment / weight) }
            }
            guard let low = found.min(), let high = found.max() else { continue }
            bow = max(bow, high - low)
            worst = max(worst, found.map { abs($0 - (centre.x + line)) }.max() ?? 0)
        }
        return (bow, worst)
    }
    #expect(bow(source).bow > 5)

    var grade = Grade()
    grade.geometry.distortion = amount
    let corrected = engine.render(source, with: grade)
    // Barrel correction pushes the corners outward, so the whole frame stays picture.
    #expect(corrected.extent == source.extent)
    #expect(grade.framing(in: source.extent).isRectilinear)
    let result = bow(corrected)
    #expect(result.bow < 1, "\(result)")
    #expect(result.worst < 1, "\(result)")

    // The point maps agree with the pixels and invert each other wherever the picture is shown.
    let framing = grade.framing(in: source.extent)
    for point in [CGPoint(x: 300, y: 200), CGPoint(x: 80, y: 60), CGPoint(x: 599, y: 399), CGPoint(x: 0, y: 200)] {
        let back = framing.point(framing.sourcePoint(point))
        #expect(abs(back.x - point.x) < 1e-6 && abs(back.y - point.y) < 1e-6)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func fullCanvasShowsNothingPastTheFoldOfAStrongCorrection() {
    let engine = GradeEngine()
    let source = pixels(width: 300, height: 200) { _, _ in (1, 0, 0) }
    var grade = Grade()
    grade.geometry.distortion = 1
    grade.geometry.straighten = 45
    let framing = grade.framing(in: source.extent)
    let output = engine.render(source, with: grade, showFullCanvas: true)
    #expect(output.extent == framing.canvas)
    // Far outside the picture the radial term turns back on itself. Nothing may be drawn there.
    #expect(values(output, in: CGRect(x: 2, y: 2, width: 1, height: 1), engine: engine)[3] == 0)
    #expect(values(output, in: CGRect(x: framing.canvas.maxX - 3, y: framing.canvas.maxY - 3, width: 1, height: 1), engine: engine)[3] == 0)
    let middle = values(output, in: CGRect(x: framing.canvas.midX, y: framing.canvas.midY, width: 1, height: 1), engine: engine)
    #expect(middle[0] > 0.999 && middle[3] > 0.999)
    // Source pixels the correction pushes out of view map to the edge of what is shown, never to nonsense.
    let corner = framing.point(CGPoint(x: 0, y: 0))
    #expect(corner.x.isFinite && corner.y.isFinite)

    // Pincushion correction pulls the corners in, so the crop has to shrink inside the curved outline.
    grade.geometry = geometry { $0.distortion = -1 }
    let pulled = grade.framing(in: source.extent)
    #expect(!pulled.isRectilinear)
    let crop = grade.normalizedCrop(in: pulled)
    #expect(crop.width < 0.9 && pulled.contains(crop, tolerance: 0))
    #expect(!pulled.contains(CropGeometry.full))
}

// MARK: Optical corrections

@Test(.fastTest, .timeLimit(.minutes(1))) func vignettingRemovalFollowsTheCosineFourthLawInLinearLight() {
    let engine = GradeEngine()
    let width = 300, height = 200
    let centre = SIMD2(Double(width) / 2, Double(height) / 2)
    let radius = (centre.x * centre.x + centre.y * centre.y).squareRoot()
    func encode(_ light: Double) -> Float { Float(light < 0.018 ? 4.5 * light : 1.099 * pow(light, 0.45) - 0.099) }
    func decode(_ value: Float) -> Double { value < 0.081 ? Double(value) / 4.5 : pow((Double(value) + 0.099) / 1.099, 1 / 0.45) }
    // An evenly lit wall of linear value 0.3, darkened by cos⁴ falloff that reaches one stop at the corners.
    let source = pixels(width: width, height: height) { x, y in
        let offset = (SIMD2(Double(x) + 0.5, Double(y) + 0.5) - centre) / radius
        let falloff = 1 + 0.414 * (offset.x * offset.x + offset.y * offset.y)
        let value = encode(0.3 / (falloff * falloff))
        return (value, value, value)
    }
    var grade = Grade()
    grade.geometry.removeVignetting = true
    let output = values(engine.render(source, with: grade), engine: engine)
    let before = values(source, engine: engine)
    #expect(decode(before[0]) < 0.155)
    for (x, y) in [(0, 0), (width - 1, height - 1), (width / 2, 0), (0, height / 2), (width / 2, height / 2), (70, 150)] {
        let light = decode(output[(y * width + x) * 4])
        #expect(abs(light - 0.3) < 0.006, "(\(x), \(y)): \(light)")
    }

    // A bright coloured corner is lifted only until its strongest channel reaches white, keeping its hue.
    let sky = pixels(width: width, height: height) { _, _ in (0.5, 0.65, 0.8) }
    let lifted = values(engine.render(sky, with: grade), engine: engine)
    let corner = (decode(lifted[0]), decode(lifted[1]), decode(lifted[2]))
    #expect(lifted[2] <= 1.0001 && lifted[2] > 0.99)
    #expect(abs(corner.0 / corner.2 - decode(0.5) / decode(0.8)) < 0.01)
    #expect(abs(corner.1 / corner.2 - decode(0.65) / decode(0.8)) < 0.01)
    let middle = (height / 2 * width + width / 2) * 4
    #expect(abs(lifted[middle] - 0.5) < 0.002 && abs(lifted[middle + 2] - 0.8) < 0.002)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func fringingRemovalLeavesCleanPicturesAloneAndCalmsColouredEdges() {
    let engine = GradeEngine()
    let width = 1200, height = 800
    func scene(_ x: Double, _ y: Double) -> Float {
        (Int(floor(x / 40)) + Int(floor(y / 40))) % 2 == 0 ? 0.9 : 0.1
    }
    var grade = Grade()
    grade.geometry.removeFringing = true

    // No fringes in, none out: neutral edges, flat colour, a soft gradient, and coloured objects with hard
    // edges against white, black and a dark neutral are all untouched.
    func disc(_ inside: (Float, Float, Float), on outside: (Float, Float, Float)) -> CIImage {
        pixels(width: width, height: height) { x, y in
            (x - 600) * (x - 600) + (y - 400) * (y - 400) < 200 * 200 ? inside : outside
        }
    }
    for clean in [pixels(width: width, height: height) { x, y in let v = scene(Double(x), Double(y)); return (v, v, v) },
                  pixels(width: width, height: height) { _, _ in (0.9, 0.2, 0.1) },
                  pixels(width: width, height: height) { x, y in (Float(x) / 1200, 0.5, Float(y) / 800) },
                  disc((0.8, 0.15, 0.1), on: (0.9, 0.9, 0.9)), disc((0.8, 0.15, 0.1), on: (0.05, 0.05, 0.05)),
                  disc((0.45, 0.6, 0.9), on: (0.08, 0.07, 0.06))] {
        let before = values(clean, engine: engine), after = values(engine.render(clean, with: grade), engine: engine)
        var worst: Float = 0
        for index in before.indices { worst = max(worst, abs(before[index] - after[index])) }
        #expect(worst < 0.004, "\(worst)")
    }

    // Lateral chromatic aberration: red drawn slightly larger than green, blue slightly smaller.
    let fringed = pixels(width: width, height: height) { x, y in
        // 0.2% of the radius, about a pixel and a half at these corners.
        let dx = Double(x) + 0.5 - 600, dy = Double(y) + 0.5 - 400
        return (scene(600 + dx / 1.002, 400 + dy / 1.002), scene(600 + dx, 400 + dy), scene(600 + dx / 0.998, 400 + dy / 0.998))
    }
    func colour(_ data: [Float]) -> Double {
        var total = 0.0
        for index in stride(from: 0, to: data.count, by: 4) {
            let luma = 0.2126 * data[index] + 0.7152 * data[index + 1] + 0.0722 * data[index + 2]
            total += Double(abs(data[index] - luma) + abs(data[index + 1] - luma) + abs(data[index + 2] - luma))
        }
        return total
    }
    let before = values(fringed, engine: engine), after = values(engine.render(fringed, with: grade), engine: engine)
    #expect(colour(after) < 0.25 * colour(before), "\(colour(after) / colour(before))")
    // Brightness is kept: only colour moves.
    var worstLuma: Float = 0
    for index in stride(from: 0, to: before.count, by: 4) {
        let a = 0.2126 * before[index] + 0.7152 * before[index + 1] + 0.0722 * before[index + 2]
        let b = 0.2126 * after[index] + 0.7152 * after[index + 1] + 0.0722 * after[index + 2]
        worstLuma = max(worstLuma, abs(a - b))
    }
    #expect(worstLuma < 0.004)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func rawLensProfileIsOnByDefaultAndCanBeTurnedOff() throws {
    // Core Image applies the embedded profile unless told otherwise, so "on" has to be the stored default.
    #expect(PictureGeometry().rawLensCorrection)
    #expect(PictureGeometry().isIdentity)
    let off = geometry { $0.rawLensCorrection = false }
    #expect(!off.isIdentity && off.isSpatialIdentity)
    #expect(String(data: try JSONEncoder().encode(off), encoding: .utf8) == #"{"rawLensCorrection":false}"#)
    #expect(try JSONDecoder().decode(PictureGeometry.self, from: JSONEncoder().encode(off)) == off)
    #expect(try JSONDecoder().decode(PictureGeometry.self, from: Data(#"{"rawLensCorrection":true}"#.utf8)) == PictureGeometry())
    // Turning the profile off changes no pixel positions, so the crop is the same as with it on.
    var grade = Grade()
    grade.crop = .square
    let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
    let expected = grade.cropBounds(in: bounds)
    grade.geometry = off
    #expect(grade.cropBounds(in: bounds) == expected)

    let raw = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Samples/Extra/Sony-RX100V-Flower.ARW")
    guard FileManager.default.fileExists(atPath: raw.path) else { return }
    let engine = GradeEngine()
    func corner(_ image: CIImage) -> [Float] {
        let rect = CGRect(x: 0, y: 0, width: 96, height: 96)
        let mean = image.cropped(to: rect).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        return values(mean, in: CGRect(x: 0, y: 0, width: 1, height: 1), engine: engine)
    }
    let standard = try engine.openStill(raw, preview: true)
    let profiled = try engine.openStill(raw, preview: true, lensCorrection: true)
    let bare = try engine.openStill(raw, preview: true, lensCorrection: false)
    #expect(standard.extent == bare.extent)
    #expect(corner(standard) == corner(profiled))
    let a = corner(profiled), b = corner(bare)
    #expect(abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]) > 0.01)
    // The preview cache keeps the two developments apart and matches the direct development for each.
    let cache = PreviewMedia.RawPreviewCache()
    #expect(corner(try cache.openStill(raw, using: engine, lensCorrection: false)) != corner(try cache.openStill(raw, using: engine)))
    let cachedBare = corner(try cache.openStill(raw, using: engine, lensCorrection: false))
    #expect(abs(cachedBare[0] - b[0]) < 0.004 && abs(cachedBare[1] - b[1]) < 0.004 && abs(cachedBare[2] - b[2]) < 0.004)
}

// MARK: Carrying the crop

@Test(.fastTest, .timeLimit(.minutes(1))) func carryingACropKeepsItsSubjectAndIsReversible() {
    let source = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let reference = PictureFraming(source: source, geometry: PictureGeometry())
    let crop = CGRect(x: 0.55, y: 0.5, width: 0.3, height: 0.3)
    for edit in [geometry { $0.straighten = 10 }, geometry { $0.straighten = -31; $0.vertical = 8 },
                 geometry { $0.horizontal = 14 }, geometry { $0.distortion = -0.6 }] {
        let framing = PictureFraming(source: source, geometry: edit)
        let carried = framing.carry(crop, from: reference)
        #expect(framing.contains(carried, tolerance: 0))
        // The centre stays on the same source pixel.
        let anchor = framing.normalizedSourcePoint(for: CGPoint(x: carried.midX, y: carried.midY))
        #expect(abs(anchor.x - crop.midX) * 1200 < 1 && abs(anchor.y - crop.midY) * 800 < 1, "\(edit)")
        // The shape is kept.
        let before = crop.width * 1200 / (crop.height * 800)
        let after = carried.width * framing.canvas.width / (carried.height * framing.canvas.height)
        #expect(abs(after - before) < 0.01 * before)
        // Back at the reference value the crop is exactly what it was, however far the slider travelled.
        #expect(reference.carry(crop, from: reference) == crop)
        #expect(PictureFraming(source: source, geometry: PictureGeometry()).carry(crop, from: reference) == crop)
        // Carrying from the reference at each step never accumulates shrinkage.
        let further = PictureFraming(source: source, geometry: geometry { $0 = edit; $0.straighten += 5 })
        let direct = further.carry(crop, from: reference)
        #expect(direct.width > 0.02)
    }

    // A full-frame crop that is free to change shape follows a de-squeeze and stays the whole frame.
    let squeezed = PictureFraming(source: source, geometry: geometry { $0.stretch = 2 })
    let whole = squeezed.carry(CropGeometry.full, from: reference, keepingAspect: false)
    #expect(abs(whole.minX) < 1e-9 && abs(whole.minY) < 1e-9 && abs(whole.width - 1) < 1e-9 && abs(whole.height - 1) < 1e-9)
    // A locked shape keeps its shape instead.
    let locked = squeezed.carry(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), from: reference)
    #expect(abs(locked.width * 2400 / (locked.height * 800) - 1.5) < 0.01)

    // A stored crop that has drifted off the picture moves back onto it instead of collapsing to a sliver.
    let rotated = PictureFraming(source: source, geometry: geometry { $0.straighten = 20 })
    let adrift = rotated.fit(CGRect(x: 0.0, y: 0.0, width: 0.3, height: 0.3))
    #expect(rotated.contains(adrift, tolerance: 0))
    #expect(adrift.width >= 0.15 - 1e-9)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func draggingACropSlidesAlongThePictureEdge() {
    let framing = PictureFraming(source: CGRect(x: 0, y: 0, width: 1200, height: 800), geometry: geometry { $0.straighten = 12 })
    let start = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    // Pushed hard to the left and a little upward: the leftward travel stops at the edge, the upward travel carries on.
    let target = CGRect(x: -0.2 + 0.2, y: 0.46, width: 0.2, height: 0.2).offsetBy(dx: -0.0, dy: 0)
    let slid = framing.constrain(from: start, to: CGRect(x: 0.0, y: target.minY, width: 0.2, height: 0.2))
    #expect(framing.contains(slid, tolerance: 0))
    #expect(slid.minX < start.minX)
    #expect(slid.minY > start.minY + 0.03, "\(slid)")
    // A resize that keeps its shape still stops as one.
    let grown = framing.constrain(from: start, to: CGRect(x: 0.0, y: 0.0, width: 1, height: 1))
    #expect(framing.contains(grown, tolerance: 0))
    #expect(abs(grown.width / grown.height - 1) < 1e-6)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func turnsAndSwapsCarryCropsTilesAndSavedCrops() {
    let size = CGSize(width: 1200, height: 800)
    var grade = Grade()
    grade.crop = .portrait5x7
    grade.cropRectangle = CGRect(x: 0.1, y: 0.05, width: 0.375, height: 0.7875)
    grade.cropVariants = ["16:9": CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.675),
                          "2.39:1": CGRect(x: 0, y: 0.3, width: 1, height: 0.6276)]
    let start = grade
    grade.turnPicture(clockwise: true, sourceSize: size)
    // 5:7 has no named counterpart, so it becomes a 7:5 custom ratio. The saved crops turn with the picture.
    #expect(grade.crop == .custom && abs((grade.customCropRatio ?? 0) - 1.4) < 1e-9)
    #expect(Set(grade.cropVariants.keys) == ["9:16", "5:12"])
    let turnedVariant = grade.cropVariants["9:16"]!
    #expect(abs(turnedVariant.width * 800 / (turnedVariant.height * 1200) - 9.0 / 16) < 0.001)
    grade.turnPicture(clockwise: true, sourceSize: size)
    #expect(grade.crop == .portrait5x7 && grade.customCropRatio == nil)
    for _ in 0..<2 { grade.turnPicture(clockwise: true, sourceSize: size) }
    #expect(grade.geometry == start.geometry && grade.crop == start.crop)
    #expect(Set(grade.cropVariants.keys) == Set(start.cropVariants.keys))
    func close(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.minX - b.minX) < 1e-9 && abs(a.minY - b.minY) < 1e-9 && abs(a.width - b.width) < 1e-9 && abs(a.height - b.height) < 1e-9
    }
    #expect(close(grade.cropRectangle, start.cropRectangle))
    for key in start.cropVariants.keys { #expect(close(grade.cropVariants[key], start.cropVariants[key]), "\(key)") }
    grade.flipPicture(horizontal: true)
    #expect(close(grade.cropVariants["16:9"], CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.675)))
    #expect(close(grade.cropVariants["2.39:1"], CGRect(x: 0, y: 0.3, width: 1, height: 0.6276)))
    #expect(close(grade.cropRectangle, CGRect(x: 0.525, y: 0.05, width: 0.375, height: 0.7875)))

    // Swapping a full-frame crop gives the largest crop of the other orientation, and swapping back restores it.
    for edit in [PictureGeometry(), geometry { $0.straighten = 8 }, geometry { $0.quarterTurns = 1 }] {
        for tile in [FrameCrop.photo, .original, .cinema, .portrait5x7] {
            var swapped = Grade()
            swapped.geometry = edit
            swapped.crop = tile
            let framing = swapped.framing(in: CGRect(origin: .zero, size: size))
            let before = swapped.normalizedCrop(in: framing)
            let aspect = before.width * framing.canvas.width / (before.height * framing.canvas.height)
            swapped.swapCropOrientation(sourceSize: size)
            let middle = swapped.normalizedCrop(in: framing)
            let turned = middle.width * framing.canvas.width / (middle.height * framing.canvas.height)
            #expect(abs(turned - 1 / aspect) < 0.02 / aspect, "\(tile) \(edit)")
            #expect(framing.contains(middle))
            // Nothing noticeably larger of that shape fits about the same centre.
            let largest = framing.largest(aspect: turned, centre: CGPoint(x: middle.midX, y: middle.midY))
            #expect(middle.width > largest.width * 0.98)
            swapped.swapCropOrientation(sourceSize: size)
            let after = swapped.normalizedCrop(in: framing)
            #expect(swapped.crop == tile)
            #expect(abs(after.minX - before.minX) * framing.canvas.width < 1.5 && abs(after.width - before.width) * framing.canvas.width < 1.5 &&
                abs(after.minY - before.minY) * framing.canvas.height < 1.5 && abs(after.height - before.height) * framing.canvas.height < 1.5,
                    "\(tile) \(edit): \(before) → \(after)")
        }
    }
    // A smaller crop keeps its share of what fits, so two swaps return it too.
    var partial = Grade()
    partial.crop = .wide
    partial.cropRectangle = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.3375)
    partial.swapCropOrientation(sourceSize: size)
    #expect(partial.crop == .vertical)
    partial.swapCropOrientation(sourceSize: size)
    #expect(partial.crop == .wide && close(partial.cropRectangle, CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.3375)))
}

// MARK: Export framing

@Test(.fastTest, .timeLimit(.minutes(1))) func exportFramingKeepsItsRulesUnderGeometry() throws {
    let video = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/tmp/clip.mov"), preset: "custom", settings: [:])
    let story = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/tmp/clip.mov"), preset: "instagram-story", settings: [:])
    let engine = GradeEngine()
    // Odd source sizes, with every kind of geometry: an unscaled video plan is even, lies on picture,
    // and renders the plan's own size without a transparent or dark pixel.
    for bounds in [CGRect(x: 0, y: 0, width: 1921, height: 1081), CGRect(x: 0, y: 0, width: 1081, height: 1921)] {
        let source = pixels(width: Int(bounds.width), height: Int(bounds.height)) { _, _ in (1, 1, 1) }
        for edit in [geometry { $0.quarterTurns = 1 }, geometry { $0.straighten = 3.7 }, geometry { $0.stretch = 1.33 },
                     geometry { $0.vertical = 9; $0.straighten = -2 }, geometry { $0.distortion = -0.4 },
                     geometry { $0.quarterTurns = 3; $0.flipHorizontal = true; $0.straighten = 12 }] {
            var grade = Grade()
            grade.geometry = edit
            let framing = grade.framing(in: bounds)
            let plan = try video.resolve(bounds: bounds, grade: grade, aspect: "keep", ext: "mp4")
            #expect(plan.width % 2 == 0 && plan.height % 2 == 0)
            #expect(CGFloat(plan.width) == plan.crop.width && CGFloat(plan.height) == plan.crop.height, "\(edit)")
            #expect(framing.contains(plan.normalizedCrop, tolerance: 0.01), "\(edit)")
            let rendered = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
            #expect(rendered.extent == CGRect(x: 0, y: 0, width: plan.width, height: plan.height))
            let data = bitmap(rendered, engine: engine)
            var clean = true
            for index in stride(from: 0, to: data.count, by: 4) where data[index] < 254 || data[index + 3] < 255 { clean = false; break }
            #expect(clean, "\(edit) \(bounds.size)")
        }
    }

    // A saved crop is used for its ratio; one whose shape has drifted a little is trimmed to the ratio;
    // one that no longer resembles the ratio, because the picture was turned under it, is passed over.
    let bounds = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    var grade = Grade()
    grade.cropVariants = ["9:16": CGRect(x: 0.6, y: 0, width: 0.31640625, height: 1)]
    let saved = try story.resolve(bounds: bounds, grade: grade, aspect: "set", ext: "mp4")
    #expect(saved.crop == CGRect(x: 2304, y: 0, width: 1215, height: 2160))
    let centred = try story.resolve(bounds: bounds, grade: Grade(), aspect: "set", ext: "mp4")
    #expect(abs(centred.crop.midX - 1920) <= 1)

    grade.geometry.straighten = 2
    let drifted = try story.resolve(bounds: bounds, grade: grade, aspect: "set", ext: "mp4")
    #expect(abs(drifted.crop.width / drifted.crop.height - 9.0 / 16) < 0.002)
    #expect(drifted.crop.midX > 2100)
    #expect(grade.framing(in: bounds).contains(drifted.normalizedCrop, tolerance: 0.01))

    grade.geometry = geometry { $0.quarterTurns = 1 }
    let stale = try story.resolve(bounds: bounds, grade: grade, aspect: "set", ext: "mp4")
    let fallback = try story.resolve(bounds: bounds, grade: { var plain = Grade(); plain.geometry = grade.geometry; return plain }(),
                                     aspect: "set", ext: "mp4")
    #expect(stale.crop == fallback.crop)

    // Two saved crops close to the target resolve to the nearer one, on every run.
    var close = Grade()
    close.cropVariants = ["16:9": CGRect(x: 0, y: 0, width: 0.5, height: 0.5), "1.8:1": CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.49)]
    for _ in 0..<20 { #expect(close.cropVariant(matchingAspect: 16.0 / 9) == CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func fringingRemovalTurnsAPurpleFringeTowardTheSkyBehindIt() {
    let engine = GradeEngine()
    // A dark twig against blue sky with a two-pixel purple fringe on each side.
    let image = pixels(width: 1200, height: 800) { x, _ in
        abs(x - 600) <= 1 ? (0.08, 0.07, 0.06) : (abs(x - 600) <= 3 ? (0.6, 0.3, 0.8) : (0.45, 0.6, 0.9))
    }
    var grade = Grade()
    grade.geometry.removeFringing = true
    let before = values(image, engine: engine), after = values(engine.render(image, with: grade), engine: engine)
    let row = 400 * 1200
    for x in [597, 598, 602, 603] {
        let index = (row + x) * 4
        // Purple has more red than green. Sky, and every mixture of sky and twig, has less.
        #expect(before[index] > before[index + 1] + 0.2)
        #expect(after[index] < after[index + 1] + 0.1, "x \(x): \(after[index]) \(after[index + 1]) \(after[index + 2])")
        let lumaBefore = 0.2126 * before[index] + 0.7152 * before[index + 1] + 0.0722 * before[index + 2]
        let lumaAfter = 0.2126 * after[index] + 0.7152 * after[index + 1] + 0.0722 * after[index + 2]
        #expect(abs(lumaBefore - lumaAfter) < 0.004)
    }
    // Open sky and the middle of the twig are as they were.
    for x in [300, 590, 600, 610, 900] {
        let index = (row + x) * 4
        #expect(abs(before[index] - after[index]) < 0.004 && abs(before[index + 2] - after[index + 2]) < 0.004, "x \(x)")
    }
}

// MARK: Brush masks and text

@Test(.fastTest, .timeLimit(.minutes(1))) func brushStrokesStayOnThePixelsTheyWerePaintedOn() {
    let engine = GradeEngine()
    let source = pixels(width: 400, height: 300) { _, _ in (0.8, 0.2, 0.12) }
    for edit in [PictureGeometry(), geometry { $0.quarterTurns = 1 }, geometry { $0.flipHorizontal = true; $0.straighten = 14 },
                 geometry { $0.vertical = 12; $0.horizontal = -8; $0.straighten = -6 }, geometry { $0.stretch = 1.5; $0.quarterTurns = 3 },
                 geometry { $0.distortion = -0.5; $0.straighten = 4 }, geometry { $0.distortion = 0.7 }] {
        var grade = Grade()
        grade.geometry = edit
        let framing = grade.framing(in: source.extent)
        // The brush canvas sits over the full canvas and sends each pointer position back through the geometry.
        let pointer = CGPoint(x: framing.centre.x + 0.08, y: framing.centre.y - 0.06)
        let onSource = framing.normalizedSourcePoint(for: pointer)
        grade.styleLayers = [StyleLayerDecision(styleKey: "mono", mask: .brush, strokes: [
            StyleBrushStroke(points: [StyleMaskPoint(x: onSource.x, y: onSource.y)], radius: 0.06, hardness: 1),
        ])]
        let output = engine.render(source, with: grade, showFullCanvas: true)
        #expect(output.extent.size == framing.canvas.size)
        func sample(_ normalized: CGPoint) -> [Float] {
            values(output, in: CGRect(x: (normalized.x * framing.canvas.width).rounded(.down),
                                      y: (normalized.y * framing.canvas.height).rounded(.down), width: 1, height: 1), engine: engine)
        }
        let painted = sample(pointer)
        #expect(abs(painted[0] - painted[1]) < 0.02 && painted[3] > 0.99, "\(edit): \(painted)")
        // The same distance the other way from the centre is outside the dab and keeps its colour.
        let untouched = sample(CGPoint(x: framing.centre.x - 0.08, y: framing.centre.y + 0.06))
        #expect(untouched[0] > untouched[1] + 0.4, "\(edit): \(untouched)")
        // A point on the source lands where the forward map says, to within a pixel.
        let forward = framing.normalizedPoint(forSource: onSource)
        #expect(abs(forward.x - pointer.x) * framing.canvas.width < 1 && abs(forward.y - pointer.y) * framing.canvas.height < 1)

        // The delivered crop shows the same dab at the same place on the picture.
        let crop = grade.normalizedCrop(in: framing)
        if crop.contains(pointer) {
            let delivered = engine.render(source, with: grade)
            let pixels = framing.pixels(crop)
            let inside = values(delivered, in: CGRect(x: (pointer.x * framing.canvas.width - (pixels.minX - framing.canvas.minX)).rounded(.down),
                                                      y: (pointer.y * framing.canvas.height - (pixels.minY - framing.canvas.minY)).rounded(.down),
                                                      width: 1, height: 1), engine: engine)
            #expect(abs(inside[0] - inside[1]) < 0.02, "\(edit)")
        }
    }
}

// MARK: Brush support, warp fallback and text while editing

@Test(.fastTest, .timeLimit(.minutes(1))) func brushStrokesBesideThePictureAreDroppedAndCutAtItsEdge() {
    let framing = PictureFraming(source: frame, geometry: geometry { $0.straighten = 20 })
    // A straightened picture leaves empty corners on its canvas.
    #expect(framing.visibleSourcePoint(for: CGPoint(x: 0.01, y: 0.01)) == nil)
    let middle = framing.visibleSourcePoint(for: framing.centre)
    #expect(middle.map { abs($0.x - 0.5) < 1e-6 && abs($0.y - 0.5) < 1e-6 } == true)

    // A dab or a drag entirely over empty canvas paints nothing, instead of a line along the picture's edge.
    #expect(framing.sourceStrokes(forCanvas: [CGPoint(x: 0.01, y: 0.01)]).isEmpty)
    #expect(framing.sourceStrokes(forCanvas: [CGPoint(x: 0.01, y: 0.01), CGPoint(x: 0.03, y: 0.02)]).isEmpty)

    // A drag that leaves the picture ends on its edge.
    let leaving = framing.sourceStrokes(forCanvas: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.01, y: 0.01)])
    #expect(leaving.count == 1)
    if let last = leaving.first?.last {
        let toEdge = min(last.x, last.y, 1 - last.x, 1 - last.y)
        #expect(toEdge < 0.002)
    }
    // Out and back in again is two strokes, each touching the edge where it crosses.
    let returning = framing.sourceStrokes(forCanvas: [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.01, y: 0.01), CGPoint(x: 0.4, y: 0.45)])
    #expect(returning.count == 2)
    #expect(returning.flatMap { $0 }.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })

    // Without geometry, every canvas point is a source point.
    let plain = PictureFraming(source: frame, geometry: PictureGeometry())
    #expect(plain.sourceStrokes(forCanvas: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]) == [[CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func warpFallbackKeepsThePictureRegisteredWithItsCrops() {
    // If the resampling kernel cannot be used, the fallback must still put each source pixel where crops,
    // brush masks and text expect it, rather than drop the warp.
    let engine = GradeEngine()
    let source = quadrants()
    let framing = PictureFraming(source: frame, geometry: geometry {
        $0.straighten = 9
        $0.vertical = 12
        $0.horizontal = -6
    })
    #expect(PictureFraming.resamplesWithKernel)
    let kernel = framing.apply(to: source)
    let fallback = framing.fallbackWarp(source)
    #expect(fallback.extent == framing.canvas)
    // Sample well inside each quadrant, away from the colour boundaries and the picture's edge.
    for point in [CGPoint(x: 30, y: 20), CGPoint(x: 90, y: 20), CGPoint(x: 90, y: 60), CGPoint(x: 30, y: 60)] {
        let canvasPoint = framing.point(point)
        let a = pixel(kernel, x: canvasPoint.x.rounded(.down), y: canvasPoint.y.rounded(.down), engine: engine)
        let b = pixel(fallback, x: canvasPoint.x.rounded(.down), y: canvasPoint.y.rounded(.down), engine: engine)
        #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "\(point): \(a) vs \(b)")
    }
    // The empty corners of the canvas stay transparent.
    #expect(pixel(fallback, x: framing.canvas.minX + 1, y: framing.canvas.minY + 1, engine: engine)[3] == 0)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func textStaysInTheDraftCropWhileTheWholeCanvasIsShown() {
    let engine = GradeEngine()
    let source = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 240, height: 120))
    var grade = Grade()
    grade.cropRectangle = CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
    var caption = TextOverlay(kind: .text)
    caption.content = "MARK"
    caption.fontScale = 0.2
    grade.textOverlays = [caption]

    /// Bounds of the bright pixels, in the rendered image's coordinates.
    func brightBounds(_ image: CIImage) -> CGRect? {
        let extent = image.extent.integral
        let data = bitmap(image, engine: engine)
        var box = CGRect.null
        for row in 0..<Int(extent.height) {
            for column in 0..<Int(extent.width) where data[(row * Int(extent.width) + column) * 4] > 128 {
                // Bitmap rows run from the top.
                box = box.union(CGRect(x: column, y: Int(extent.height) - 1 - row, width: 1, height: 1))
            }
        }
        return box.isNull ? nil : box
    }
    let delivered = brightBounds(engine.render(source, with: grade))
    let editing = brightBounds(engine.render(source, with: grade, showFullCanvas: true))
    #expect(delivered != nil)
    if let delivered, let editing {
        // The crop starts at (120, 30) on the canvas, so the text sits that much further in.
        #expect(abs(editing.minX - (delivered.minX + 120)) <= 1 && abs(editing.minY - (delivered.minY + 30)) <= 1)
        #expect(abs(editing.width - delivered.width) <= 1 && abs(editing.height - delivered.height) <= 1)
    } else {
        Issue.record("The text was not drawn while editing.")
    }
}
