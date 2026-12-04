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

private func geometry(_ edit: (inout PictureGeometry) -> Void) -> PictureGeometry {
    var value = PictureGeometry()
    edit(&value)
    return value
}

@Test func identityGeometryLeavesTheFrameAndCropUntouched() {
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

@Test func quarterTurnsAndFlipsMovePixelsExactly() {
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

@Test func perspectiveAndStraightenFollowTheirDocumentedDirections() {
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

@Test func turnsAndFlipsCarryCorrectionsWithThePicture() {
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

@Test func cropsNeverLeaveThePicture() {
    let engine = GradeEngine()
    let source = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 240, height: 160))
    let extremes: [PictureGeometry] = [
        geometry { $0.straighten = 45 }, geometry { $0.straighten = -45 }, geometry { $0.straighten = 0.3 },
        geometry { $0.vertical = 30 }, geometry { $0.horizontal = -30 },
        geometry { $0.vertical = -30; $0.horizontal = 30; $0.straighten = 31 },
        geometry { $0.stretch = 2; $0.straighten = -12; $0.quarterTurns = 1; $0.flipHorizontal = true },
        geometry { $0.stretch = 0.5; $0.vertical = 18; $0.flipVertical = true },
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

@Test func cropHelpersShrinkConstrainAndPlaceInsideTheQuad() {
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

@Test func geometryCodingOmitsDefaultsAndReadsOlderEdits() throws {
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

@Test func vignetteCentresOnTheDeliveredFrame() {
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
