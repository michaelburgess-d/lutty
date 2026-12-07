import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RetouchTests {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private let engine = GradeEngine(context: CIContext(options: [
        .workingColorSpace: colorSpace, .workingFormat: CIFormat.RGBAf.rawValue, .cacheIntermediates: false,
    ]))

    @Test func recordValidationAndRoundTrip() throws {
        let center = CGPoint(x: 0.4, y: 0.6)
        let offset = CGPoint(x: 0.2, y: -0.25)
        let spot = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset)
        let data = try JSONEncoder().encode(spot)
        #expect(try JSONDecoder().decode(RetouchSpot.self, from: data) == spot)
        #expect(spot.mode == .heal)
        #expect(spot.feather == 0.4)
        #expect(spot.opacity == 1)

        #expect(throws: LuttyError.self) {
            try RetouchSpot(center: center, radius: 0.0751, sourceOffset: offset)
        }
        #expect(throws: LuttyError.self) {
            try RetouchSpot(center: center, radius: 0.04, feather: .nan, sourceOffset: offset)
        }
        #expect(throws: LuttyError.self) {
            try RetouchSpot(center: center, radius: 0.04, sourceOffset: CGPoint(x: 0.8, y: 0))
        }
        #expect(throws: LuttyError.self) {
            try RetouchSpot(center: center, radius: 0.04, sourceOffset: .zero)
        }
    }

    @Test func cloneRoundsTheDonorAndFeathersWithoutChangingAlphaOrOutsidePixels() throws {
        let source = image(width: 64, height: 36, origin: CGPoint(x: 11, y: -7)) { x, y in
            let alpha: Float = x < 26 ? 0.5 : 1
            return SIMD4(Float(x) / 64 * alpha, Float(y) / 64 * alpha, 0.25 * alpha, alpha)
        }
        let spot = try spot(in: source, x: 18.5, y: 9.5, radius: 4,
                            dx: 22.4, dy: 1.6, feather: 0.5, opacity: 0.5)
        try engine.validateRetouchDonor(spot, in: source)
        let result = engine.retouched(source, spots: [spot])
        #expect(result.extent == source.extent)

        let atCenter = pixel(result, x: 18, y: 9)
        #expect(atCenter == SIMD4<Float>((18 + 11) / 128.0, 10 / 128.0, 0.125, 0.5))
        let feathered = pixel(result, x: 21, y: 9)
        #expect(feathered == SIMD4<Float>((21 + 5.5) / 128.0, 9.5 / 128.0, 0.125, 0.5))
        let before = values(source, in: source.extent)
        let after = values(result, in: result.extent)
        for y in 0..<36 {
            for x in 0..<64 {
                let index = (35 - y) * 64 + x
                #expect(after[index].w == before[index].w)
                if (x - 18) * (x - 18) + (y - 9) * (y - 9) >= 16 {
                    #expect(after[index] == before[index])
                }
            }
        }
    }

    @Test func laterTargetsWinAndClonesSampleTheUneditedSource() throws {
        let source = image(width: 64, height: 36) { x, _ in Self.gray(Float(x) / 64) }
        let first = try spot(in: source, x: 18.5, y: 16.5, radius: 4, dx: 20)
        let second = try spot(in: source, x: 24.5, y: 16.5, radius: 4, dx: -6)
        let result = engine.retouched(source, spots: [first, second])
        #expect(pixel(result, x: 18, y: 16).x == 38 / 64.0)
        #expect(pixel(result, x: 21, y: 16).x == 15 / 64.0)
        #expect(pixel(result, x: 24, y: 16).x == 18 / 64.0)

        var invisible = first
        invisible.opacity = 0
        let limit = Array(repeating: invisible, count: RetouchSpot.maximumCount)
        #expect(pixel(engine.retouched(source, spots: limit + [first]), x: 18, y: 16)
                == pixel(source, x: 18, y: 16))
    }

    @Test func cloneCoordinatesScaleWithTheOrientedFrame() throws {
        var readings: [[SIMD4<Float>]] = []
        for scale in [1, 2] {
            let source = image(width: 64 * scale, height: 36 * scale, origin: CGPoint(x: -5, y: 13)) { x, y in
                Self.gray(Float(x / scale + y / scale) / 128)
            }
            let spot = try RetouchSpot(mode: .clone, center: CGPoint(x: 18.5 / 64, y: 21.5 / 36),
                                       radius: 4 / 64, feather: 0, sourceOffset: CGPoint(x: 20.0 / 64, y: -5.0 / 36))
            try engine.validateRetouchDonor(spot, in: source)
            let result = engine.retouched(source, spots: [spot])
            readings.append([16, 18, 24].map { pixel(result, x: $0 * scale, y: 21 * scale) })
        }
        #expect(readings[0] == readings[1])
        let expected: [Float] = [52.0 / 128, 54.0 / 128, 45.0 / 128]
        #expect(readings[0].map(\.x) == expected)
    }

    @Test func healRepairsOneDarkDotOnAGradient() throws {
        let source = image(width: 64, height: 64) { x, y in
            Self.gray(x == 18 && y == 36 ? 0.03125 : 0.25 + Float(x + y) / 256)
        }
        let spot = try spot(in: source, mode: .heal, x: 18.5, y: 36.5, radius: 4, dx: 24)
        try engine.validateRetouchDonor(spot, in: source)
        let result = engine.retouched(source, spots: [spot])
        #expect(abs(pixel(result, x: 18, y: 36).x - (0.25 + 54 / 256.0)) < 0.002)
        #expect(pixel(result, x: 42, y: 36) == pixel(source, x: 42, y: 36))
    }

    @Test func healKeepsDestinationToneAndExtendedDonorDetail() throws {
        let source = image(width: 64, height: 36) { x, y in
            if x == 45 && y == 19 { return SIMD4(1.125, 1, 0.75, 1) }
            if x >= 32 { return SIMD4(0.5, 0.5, 0.5, 1) }
            return SIMD4(1.5, 1.25, 0.75, 1)
        }
        var spot = try spot(in: source, mode: .heal, x: 18.5, y: 19.5, radius: 4, dx: 27)
        let healed = engine.retouched(source, spots: [spot])
        #expect(pixel(healed, x: 18, y: 19) == SIMD4(2.125, 1.75, 1, 1))
        #expect(pixel(healed, x: 19, y: 19) == SIMD4(1.5, 1.25, 0.75, 1))
        spot.mode = .clone
        #expect(pixel(engine.retouched(source, spots: [spot]), x: 18, y: 19) == SIMD4(1.125, 1, 0.75, 1))
    }

    @Test func rejectsUnsafeDonorsAndRendersSmallOrInvalidSpotsAsNoOps() throws {
        let source = image(width: 64, height: 36) { x, y in
            if x == 32 && y == 18 || x == 46 && y == 22 { return .zero }
            return Self.gray(Float(x) / 64)
        }
        let targetX = 0.5
        let safe = try spot(in: source, x: targetX, y: 18.5, radius: 4, dx: 42)
        // A transparent corner of the bounding square is outside the donor disk.
        try engine.validateRetouchDonor(safe, in: source)
        #expect(pixel(engine.retouched(source, spots: [safe]), x: 0, y: 18).x == 42 / 64.0)
        let transparent = try spot(in: source, x: targetX, y: 18.5, radius: 4, dx: 32)
        let outside = try spot(in: source, x: targetX, y: 18.5, radius: 4, dx: 62)
        let subpixel = try spot(in: source, x: targetX, y: 18.5, radius: 0.3, dx: 42)
        var invalid = safe
        invalid.feather = .infinity
        for spot in [transparent, outside, subpixel, invalid] {
            #expect(throws: LuttyError.self) { try engine.validateRetouchDonor(spot, in: source) }
            let result = engine.retouched(source, spots: [spot])
            #expect(values(result, in: source.extent) == values(source, in: source.extent))
        }
    }

    @Test func searchPrefersMatchingRingAndExcludesOtherTargets() throws {
        let source = image(width: 64, height: 64, origin: CGPoint(x: 7, y: -13)) { x, y in
            let target = hypot(Double(x - 20), Double(y - 20))
            let good = hypot(Double(x - 20), Double(y - 35))
            return Self.gray(min(target, good) <= 6.5 ? 0.75 : 0.125)
        }
        let center = CGPoint(x: 20.5 / 64, y: 20.5 / 64)
        let choose = try engine.retouchSourceOffsets(in: source, center: center, radius: 4 / 64,
                                                     mode: .clone, avoiding: [])
        let best = try #require(choose.first)
        #expect(best == CGPoint(x: 0, y: 15 / 64.0))
        #expect(choose.contains(CGPoint(x: 10 / 64.0, y: 0)))
        #expect(try engine.retouchSourceOffsets(in: source, center: center, radius: 4 / 64,
                                               mode: .clone, avoiding: []) == choose)
        let occupied = try spot(in: source, x: 20.5, y: 35.5, radius: 4, dx: -10)
        let others = try engine.retouchSourceOffsets(in: source, center: center, radius: 4 / 64,
                                                     mode: .clone, avoiding: [occupied])
        #expect(!others.isEmpty)
        for offset in others {
            #expect(hypot(offset.x * 64, offset.y * 64) >= 8)
            #expect(hypot(offset.x * 64, offset.y * 64 - 15) >= 8)
        }
        let next = try #require(others.first)
        let candidate = try RetouchSpot(mode: .clone, center: center, radius: 4 / 64, sourceOffset: next)
        try engine.validateRetouchDonor(candidate, in: source)
    }

    @Test func cancelledSearchThrowsBeforeSampling() async {
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let source = image(width: 64, height: 36) { _, _ in Self.gray(0.5) }
            return try engine.retouchSourceOffsets(in: source, center: CGPoint(x: 0.5, y: 0.5),
                                                    radius: 4 / 64, mode: .heal, avoiding: [])
        }.result
        switch result {
        case .success: Issue.record("A cancelled retouch search returned offsets.")
        case .failure(let error): #expect(error is CancellationError)
        }
    }

    @Test func legacyJSONDecodesWithoutTimeRangeAndTimedSpotRoundTrips() throws {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let legacyJSON = """
        {
          "id": "\(id.uuidString)",
          "mode": "clone",
          "center": [0.4, 0.6],
          "radius": 0.04,
          "feather": 0.35,
          "opacity": 0.8,
          "sourceOffset": [0.2, -0.25]
        }
        """
        let decodedLegacy = try JSONDecoder().decode(RetouchSpot.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.id == id)
        #expect(decodedLegacy.mode == .clone)
        #expect(decodedLegacy.center == CGPoint(x: 0.4, y: 0.6))
        #expect(decodedLegacy.radius == 0.04)
        #expect(decodedLegacy.feather == 0.35)
        #expect(decodedLegacy.opacity == 0.8)
        #expect(decodedLegacy.sourceOffset == CGPoint(x: 0.2, y: -0.25))
        #expect(decodedLegacy.start == nil)
        #expect(decodedLegacy.end == nil)
        #expect(!decodedLegacy.isTimed)
        try decodedLegacy.validate()

        let timed = try RetouchSpot(
            id: id,
            mode: .heal,
            center: CGPoint(x: 0.4, y: 0.6),
            radius: 0.04,
            feather: 0.25,
            opacity: 0.9,
            sourceOffset: CGPoint(x: 0.2, y: -0.25),
            start: 1.25,
            end: 4.5
        )
        #expect(timed.isTimed)
        let encoded = try JSONEncoder().encode(timed)
        let decodedTimed = try JSONDecoder().decode(RetouchSpot.self, from: encoded)
        #expect(decodedTimed == timed)
        #expect(decodedTimed.start == 1.25)
        #expect(decodedTimed.end == 4.5)
    }

    @Test func timedSpotValidationRejectsInvalidTimeRanges() throws {
        let center = CGPoint(x: 0.4, y: 0.6)
        let offset = CGPoint(x: 0.2, y: -0.25)

        // Valid one-sided and bounded ranges
        _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 0, end: 1.0)
        _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 0.5, end: nil)
        _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: nil, end: 0.5)

        // Negative start
        #expect(throws: LuttyError.self) {
            _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: -0.5, end: 1.0)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: -0.01, end: nil)
        }
        // end <= start (including implicit start = 0 when start is nil)
        #expect(throws: LuttyError.self) {
            _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 2.0, end: 2.0)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 3.0, end: 1.0)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: nil, end: 0.0)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: nil, end: -1.0)
        }
        // Non-finite start / end
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(throws: LuttyError.self) {
                _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: bad, end: 1.0)
            }
            #expect(throws: LuttyError.self) {
                _ = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 0.0, end: bad)
            }
        }
    }

    @Test func timedSpotIsActiveBoundarySemantics() throws {
        let center = CGPoint(x: 0.4, y: 0.6)
        let offset = CGPoint(x: 0.2, y: -0.25)

        let timed = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 0.25, end: 0.75)
        #expect(timed.isTimed)
        #expect(!timed.isActive(at: 0.1))   // before start
        #expect(timed.isActive(at: 0.25))   // exactly at start (inclusive)
        #expect(timed.isActive(at: 0.5))    // inside
        #expect(!timed.isActive(at: 0.75))  // exactly at end (exclusive)
        #expect(!timed.isActive(at: 1.0))   // after end
        #expect(!timed.isActive(at: nil))   // cursor-0 semantics: 0 < 0.25
        #expect(!timed.isActive(at: .nan))  // non-finite treated as cursor 0

        let startingAtZero = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset, start: 0.0, end: 0.5)
        #expect(startingAtZero.isActive(at: nil))
        #expect(startingAtZero.isActive(at: .infinity))

        let untimed = try RetouchSpot(center: center, radius: 0.04, sourceOffset: offset)
        #expect(!untimed.isTimed)
        #expect(untimed.isActive(at: nil))
        #expect(untimed.isActive(at: 0.0))
        #expect(untimed.isActive(at: 10.0))

        var invisibleUntimed = untimed
        invisibleUntimed.opacity = 0
        #expect(!invisibleUntimed.isActive(at: nil))
        #expect(!invisibleUntimed.isActive(at: 0.5))

        var invisibleTimed = timed
        invisibleTimed.opacity = 0
        #expect(!invisibleTimed.isActive(at: 0.5))
    }

    @Test func timedHealSpotRendersOnlyInsideTimeRangeAndUpdatesBakeCacheKey() throws {
        let source = image(width: 64, height: 64) { x, y in
            Self.gray(x == 18 && y == 36 ? 0.03125 : 0.25 + Float(x + y) / 256)
        }
        let timedSpot = try spot(in: source, mode: .heal, x: 18.5, y: 36.5, radius: 4, dx: 24,
                                 start: 0.25, end: 0.75)

        let before = engine.retouched(source, spots: [timedSpot], at: 0.1)
        let inside = engine.retouched(source, spots: [timedSpot], at: 0.5)
        let atEnd = engine.retouched(source, spots: [timedSpot], at: 0.75)

        let originalDot = pixel(source, x: 18, y: 36)
        #expect(abs(pixel(inside, x: 18, y: 36).x - (0.25 + 54 / 256.0)) < 0.002)
        #expect(pixel(before, x: 18, y: 36) == originalDot)
        #expect(pixel(atEnd, x: 18, y: 36) == originalDot)

        // Bake cache key filters spots by isActive(at:) so inactive spots match an empty spot list at the same time.
        let keyEmptyBefore = RetouchBakeCache.Key(
            sourceFingerprint: "clip", extent: source.extent, spots: [], operations: [], time: 0.1, isOpaque: true
        )
        let keyInactiveBefore = RetouchBakeCache.Key(
            sourceFingerprint: "clip", extent: source.extent, spots: [timedSpot], operations: [], time: 0.1, isOpaque: true
        )
        let keyEmptyInside = RetouchBakeCache.Key(
            sourceFingerprint: "clip", extent: source.extent, spots: [], operations: [], time: 0.5, isOpaque: true
        )
        let keyActiveInside = RetouchBakeCache.Key(
            sourceFingerprint: "clip", extent: source.extent, spots: [timedSpot], operations: [], time: 0.5, isOpaque: true
        )
        #expect(keyEmptyBefore != nil && keyEmptyBefore == keyInactiveBefore)
        #expect(keyEmptyInside != nil && keyActiveInside != nil && keyEmptyInside != keyActiveInside)
    }

    @Test func retouchOperationSpotStartEndRoundTrip() throws {
        let baseSpot = try RetouchSpot(center: CGPoint(x: 0.4, y: 0.6), radius: 0.04,
                                       sourceOffset: CGPoint(x: 0.2, y: -0.25))
        var operation = RetouchOperation.spot(baseSpot)
        #expect(operation.start == nil)
        #expect(operation.end == nil)
        #expect(!operation.isTimed)
        #expect(operation.isActive(at: 0.5))

        operation.start = 0.25
        operation.end = 0.75
        #expect(operation.start == 0.25)
        #expect(operation.end == 0.75)
        #expect(operation.isTimed)
        #expect(!operation.isActive(at: 0.1))
        #expect(operation.isActive(at: 0.25))
        #expect(operation.isActive(at: 0.5))
        #expect(!operation.isActive(at: 0.75))
        if case .spot(let updated) = operation {
            #expect(updated.start == 0.25)
            #expect(updated.end == 0.75)
        } else {
            Issue.record("Expected RetouchOperation.spot after setting start/end.")
        }

        operation.start = nil
        operation.end = nil
        #expect(operation.start == nil)
        #expect(operation.end == nil)
        #expect(!operation.isTimed)
    }

    private func spot(in image: CIImage, mode: RetouchSpot.Mode = .clone, x: CGFloat, y: CGFloat, radius: Double,
                      dx: CGFloat, dy: CGFloat = 0, feather: Double = 0, opacity: Double = 1,
                      start: Double? = nil, end: Double? = nil) throws -> RetouchSpot {
        let extent = image.extent
        return try RetouchSpot(mode: mode, center: CGPoint(x: x / extent.width, y: y / extent.height),
                               radius: radius / max(extent.width, extent.height), feather: feather, opacity: opacity,
                               sourceOffset: CGPoint(x: dx / extent.width, y: dy / extent.height),
                               start: start, end: end)
    }

    private static func gray(_ value: Float) -> SIMD4<Float> {
        SIMD4(value, value, value, 1)
    }

    private func image(width: Int, height: Int, origin: CGPoint = .zero,
                       color: (Int, Int) -> SIMD4<Float>) -> CIImage {
        let pixels = (0..<height).reversed().flatMap { y in (0..<width).map { x in color(x, y) } }
        return CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: Self.colorSpace)
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    private func pixel(_ image: CIImage, x: Int, y: Int) -> SIMD4<Float> {
        values(image, in: CGRect(x: image.extent.minX + CGFloat(x), y: image.extent.minY + CGFloat(y),
                                 width: 1, height: 1))[0]
    }

    private func values(_ image: CIImage, in bounds: CGRect) -> [SIMD4<Float>] {
        let width = Int(bounds.width), height = Int(bounds.height)
        var output = [SIMD4<Float>](repeating: .zero, count: width * height)
        output.withUnsafeMutableBytes { buffer in
            engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 16, bounds: bounds,
                                  format: .RGBAf, colorSpace: nil)
        }
        return output
    }
}
