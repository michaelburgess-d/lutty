import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.timeLimit(.minutes(2)))
struct RetouchBrushesTests {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private let engine = GradeEngine(context: CIContext(options: [
        .workingColorSpace: colorSpace,
        .workingFormat: CIFormat.RGBAf.rawValue,
        .cacheIntermediates: false,
    ]))

    // MARK: - 1. Data Model Validation & Codable Round-Trip

    @Test(.fastTest) func dataModelValidationAndCodableRoundTrip() throws {
        // Tool metadata
        #expect(RetouchToolKind.allCases.count == 12)
        #expect(RetouchToolKind.heal.usesDonor && RetouchToolKind.heal.requiresManualDonor)
        #expect(RetouchToolKind.clone.usesDonor && RetouchToolKind.clone.requiresManualDonor)
        #expect(RetouchToolKind.spotHeal.usesDonor && !RetouchToolKind.spotHeal.requiresManualDonor)
        #expect(RetouchToolKind.patch.usesDonor && !RetouchToolKind.patch.requiresManualDonor)
        #expect(!RetouchToolKind.dodge.usesDonor && RetouchToolKind.dodge.isDirectBrush)
        #expect(RetouchToolKind(cliName: "spot-heal") == .spotHeal)
        #expect(RetouchToolKind(cliName: "red-eye") == .redEye)

        // RetouchPoint defaults pressure to 1.0 when omitted from JSON
        let decodedPoint = try JSONDecoder().decode(RetouchPoint.self, from: Data(#"{"x":0.25,"y":0.75}"#.utf8))
        #expect(decodedPoint == RetouchPoint(x: 0.25, y: 0.75, pressure: 1.0))

        // Valid operations round-trip
        let spot = try RetouchSpot(mode: .heal, center: CGPoint(x: 0.3, y: 0.5), radius: 0.03,
                                   sourceOffset: CGPoint(x: 0.2, y: 0))
        let stroke = try RetouchStroke(
            tool: .heal,
            points: [RetouchPoint(x: 0.3, y: 0.4), RetouchPoint(x: 0.35, y: 0.45, pressure: 1.2)],
            radius: 0.03,
            hardness: 0.65,
            spacing: 0.15,
            opacity: 0.85,
            flow: 0.9,
            aligned: true,
            blendMode: .normal,
            sourceOrigin: CGPoint(x: 0.6, y: 0.4),
            sourceScale: 1.1,
            sourceRotation: 15,
            flipHorizontal: true,
            start: 0.5,
            end: 2.0
        )
        let patch = try RetouchPatch(
            contour: [
                CGPoint(x: 0.2, y: 0.2),
                CGPoint(x: 0.35, y: 0.2),
                CGPoint(x: 0.35, y: 0.35),
                CGPoint(x: 0.2, y: 0.35),
            ],
            sourceOffset: CGPoint(x: 0.3, y: 0.1),
            mode: .sourceToDestination,
            feather: 0.2,
            opacity: 0.9
        )
        let ops: [RetouchOperation] = [.spot(spot), .stroke(stroke), .patch(patch)]
        let encoded = try JSONEncoder().encode(ops)
        let decoded = try JSONDecoder().decode([RetouchOperation].self, from: encoded)
        #expect(decoded == ops)
        try RetouchOperation.validateList(decoded)

        // Invalid rejections
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .patch, points: [RetouchPoint(x: 0.5, y: 0.5)])
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .dodge, points: [])
        }
        #expect(throws: LuttyError.self) {
            let tooMany = Array(repeating: RetouchPoint(x: 0.5, y: 0.5), count: RetouchStroke.maximumPointCount + 1)
            _ = try RetouchStroke(tool: .dodge, points: tooMany)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: .nan, y: 0.5)])
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 1.2, y: 0.5)])
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .heal, points: [RetouchPoint(x: 0.5, y: 0.5)], sourceOffset: nil)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.5)], start: 2.0, end: 2.0)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.5)], start: 3.0, end: 1.0)
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.5)], start: -0.5, end: 1.0)
        }
        // Patch rejections: < 3 vertices, degenerate collinear area, > 512 vertices
        #expect(throws: LuttyError.self) {
            _ = try RetouchPatch(contour: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.4, y: 0.4)],
                                 sourceOffset: CGPoint(x: 0.1, y: 0))
        }
        #expect(throws: LuttyError.self) {
            _ = try RetouchPatch(
                contour: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.4, y: 0.4)],
                sourceOffset: CGPoint(x: 0.1, y: 0)
            )
        }
        #expect(throws: LuttyError.self) {
            let huge = (0..<(RetouchPatch.maximumVertexCount + 1)).map { i -> CGPoint in
                let a = Double(i) * 2 * .pi / Double(RetouchPatch.maximumVertexCount + 1)
                return CGPoint(x: 0.3 + 0.1 * cos(a), y: 0.3 + 0.1 * sin(a))
            }
            _ = try RetouchPatch(contour: huge, sourceOffset: CGPoint(x: 0.2, y: 0))
        }
        // Exceeding maximumCount = 128
        let overLimit = try (0...RetouchOperation.maximumCount).map { _ in
            RetouchOperation.stroke(try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.5)]))
        }
        #expect(throws: LuttyError.self) {
            try RetouchOperation.validateList(overLimit)
        }
    }

    // MARK: - 2. Dab Spacing & Gap-Free Diagonal Coverage

    @Test(.fastTest) func dabInterpolatorProducesGapFreeDiagonalCoverage() throws {
        let extent = CGRect(x: 0, y: 0, width: 64, height: 64)
        let stroke = try RetouchStroke(
            tool: .dodge,
            points: [
                RetouchPoint(x: 0.15, y: 0.15, pressure: 1.0),
                RetouchPoint(x: 0.50, y: 0.50, pressure: 1.2),
                RetouchPoint(x: 0.85, y: 0.85, pressure: 1.0),
            ],
            radius: 0.08,
            hardness: 1.0,
            spacing: 0.15
        )
        let dabs = RetouchDabInterpolator.dabs(for: stroke, in: extent)
        #expect(dabs.count >= 40)
        let expectedStep = max(0.75, CGFloat(stroke.radius) * 64 * CGFloat(stroke.spacing))
        for i in 1..<dabs.count {
            let gap = hypot(dabs[i].center.x - dabs[i - 1].center.x, dabs[i].center.y - dabs[i - 1].center.y)
            #expect(gap <= expectedStep * 1.15)
            #expect(gap < min(dabs[i].radius, dabs[i - 1].radius))
        }
        // Verify rendered pixel coverage has zero untouched gaps along the diagonal.
        let source = makeImage(width: 64, height: 64) { _, _ in Self.gray(0.35) }
        let dodged = engine.retouched(source, spots: [], operations: [.stroke(stroke)])
        for p in 12...52 {
            let val = pixel(dodged, x: p, y: p).x
            #expect(val > 0.42, "Expected continuous diagonal lift at (\(p),\(p)), got \(val)")
        }
    }

    // MARK: - 3. Heal vs Clone on Smooth Gradient + Spot Heal

    @Test(.fastTest) func healVsCloneOnSmoothGradientWithDonorDetail() throws {
        // Left half: darker smooth gradient with a black blemish at (18, 32).
        // Right half: brighter smooth gradient (+0.30 higher) with a bright high-frequency texture dot at (44, 32).
        let source = makeImage(width: 64, height: 64) { x, y in
            let base = 0.25 + Float(x) * 0.002 + Float(y) * 0.002
            if x >= 32 {
                let tone = base + 0.30
                if x == 44 && y == 32 { return Self.gray(tone + 0.20) }
                return Self.gray(tone)
            }
            if abs(x - 18) <= 1 && abs(y - 32) <= 1 { return Self.gray(0.02) }
            return Self.gray(base)
        }

        let offset = CGPoint(x: 26.0 / 64.0, y: 0)
        let pts = [RetouchPoint(x: 17.5 / 64.0, y: 32.5 / 64.0), RetouchPoint(x: 19.5 / 64.0, y: 32.5 / 64.0)]

        let cloneStroke = try RetouchStroke(tool: .clone, points: pts, radius: 5.0 / 64.0, hardness: 0.9, sourceOffset: offset)
        let healStroke = try RetouchStroke(tool: .heal, points: pts, radius: 5.0 / 64.0, hardness: 0.9, sourceOffset: offset)

        let cloned = engine.retouched(source, spots: [], operations: [.stroke(cloneStroke)])
        let healed = engine.retouched(source, spots: [], operations: [.stroke(healStroke)])

        let destGradientAt18: Float = 0.25 + 18 * 0.002 + 32 * 0.002 // ~0.350
        let donorBaseAt44: Float = 0.25 + 44 * 0.002 + 32 * 0.002 + 0.30 // ~0.702

        // Clone preserves exact donor patch tone (both base and texture dot).
        let cloneBase = pixel(cloned, x: 19, y: 32).x
        let cloneDetail = pixel(cloned, x: 18, y: 32).x
        #expect(abs(cloneBase - donorBaseAt44) < 0.02, "Clone base \(cloneBase) should match donor \(donorBaseAt44)")
        #expect(cloneDetail - cloneBase > 0.15, "Clone should copy donor detail dot")

        // Heal adapts base tone to destination smooth gradient (~0.35) while preserving donor's +0.20 detail dot!
        let healBase = pixel(healed, x: 19, y: 32).x
        let healDetail = pixel(healed, x: 18, y: 32).x
        #expect(abs(healBase - destGradientAt18) < 0.04, "Heal base \(healBase) should adapt to destination \(destGradientAt18)")
        #expect(healDetail - healBase > 0.14, "Heal should preserve donor high-frequency detail (\(healDetail) vs \(healBase))")

        // Spot Heal with nil sourceOffset auto-picks clean nearby pixels and removes the blemish.
        let spotHeal = try RetouchStroke(tool: .spotHeal, points: [RetouchPoint(x: 18.5 / 64.0, y: 32.5 / 64.0)],
                                         radius: 4.0 / 64.0, hardness: 0.7)
        let spotHealed = engine.retouched(source, spots: [], operations: [.stroke(spotHeal)])
        let fixed = pixel(spotHealed, x: 18, y: 32).x
        #expect(abs(fixed - destGradientAt18) < 0.06, "Spot heal should repair blemish to \(destGradientAt18), got \(fixed)")
    }

    // MARK: - 4. Clone Source Transform (Scale, Rotation, Flip)

    @Test(.fastTest) func cloneSourceTransformScaleRotationAndFlip() throws {
        let destOrigin = CGPoint(x: 20, y: 20)
        let donorOrigin = CGPoint(x: 50, y: 20)

        let scaled = RetouchSourceTransform(scale: 2.0)
        let pScaled = scaled.donorPixel(for: CGPoint(x: 30, y: 20), destinationOrigin: destOrigin, donorOrigin: donorOrigin)
        #expect(abs(pScaled.x - 55) < 1e-6 && abs(pScaled.y - 20) < 1e-6)

        let rotated = RetouchSourceTransform(rotationDegrees: 90)
        let pRot = rotated.donorPixel(for: CGPoint(x: 20, y: 30), destinationOrigin: destOrigin, donorOrigin: donorOrigin)
        #expect(abs(pRot.x - 60) < 1e-6 && abs(pRot.y - 20) < 1e-6)

        let flipped = RetouchSourceTransform(flipHorizontal: true)
        let pFlip = flipped.donorPixel(for: CGPoint(x: 24, y: 20), destinationOrigin: destOrigin, donorOrigin: donorOrigin)
        #expect(abs(pFlip.x - 46) < 1e-6 && abs(pFlip.y - 20) < 1e-6)

        // Pixel test: asymmetric horizontal ramp around donor x = 48 mirrored onto x = 16.
        let source = makeImage(width: 64, height: 36) { x, _ in
            Self.gray(x >= 48 ? 0.85 : 0.25)
        }
        let stroke = try RetouchStroke(
            tool: .clone,
            points: [RetouchPoint(x: 16.5 / 64.0, y: 18.5 / 36.0)],
            radius: 6.0 / 64.0,
            hardness: 1.0,
            sourceOffset: CGPoint(x: 32.0 / 64.0, y: 0),
            flipHorizontal: true
        )
        let result = engine.retouched(source, spots: [], operations: [.stroke(stroke)])
        // With flipHorizontal, x=13 (dx=-3) reads donor x=48+3=51 (bright 0.85), while x=19 (dx=+3) reads x=45 (dark 0.25).
        #expect(pixel(result, x: 13, y: 18).x > 0.75)
        #expect(pixel(result, x: 19, y: 18).x < 0.35)
    }

    // MARK: - 5. Patch Tool (Source→Dest and Dest→Source)

    @Test(.fastTest) func patchToolSourceToDestAndDestToSource() throws {
        // Uniform background 0.5 with a black box at x=12..22, y=24..34.
        let source = makeImage(width: 64, height: 64) { x, y in
            if (12...22).contains(x) && (24...34).contains(y) { return Self.gray(0.05) }
            return Self.gray(0.50)
        }
        let damagedContour = [
            CGPoint(x: 11.0 / 64, y: 23.0 / 64),
            CGPoint(x: 23.0 / 64, y: 23.0 / 64),
            CGPoint(x: 23.0 / 64, y: 35.0 / 64),
            CGPoint(x: 11.0 / 64, y: 35.0 / 64),
        ]
        let s2d = try RetouchPatch(contour: damagedContour, sourceOffset: CGPoint(x: 0.4, y: 0),
                                   mode: .sourceToDestination, feather: 0.1)
        let patchedS2D = engine.retouched(source, spots: [], operations: [.patch(s2d)])
        #expect(abs(pixel(patchedS2D, x: 17, y: 29).x - 0.50) < 0.04)

        // Destination→Source: draw clean contour on right, shift left onto damaged box.
        let cleanContour = damagedContour.map { CGPoint(x: $0.x + 0.4, y: $0.y) }
        let d2s = try RetouchPatch(contour: cleanContour, sourceOffset: CGPoint(x: -0.4, y: 0),
                                   mode: .destinationToSource, feather: 0.1)
        let patchedD2S = engine.retouched(source, spots: [], operations: [.patch(d2s)])
        #expect(abs(pixel(patchedD2S, x: 17, y: 29).x - 0.50) < 0.04)
    }

    // MARK: - 6. Dodge & Burn Tone Range Asymmetry Without Clipping

    @Test(.fastTest) func dodgeAndBurnToneRangeAsymmetryWithoutClipping() throws {
        // Three horizontal bands: shadows (y<20, luma 0.10), midtones (20..<44, luma 0.50), highlights (y>=44, luma 0.85).
        let source = makeImage(width: 64, height: 64) { _, y in
            if y < 20 { return Self.gray(0.10) }
            if y < 44 { return Self.gray(0.50) }
            return Self.gray(0.85)
        }
        let verticalStrokePoints = [RetouchPoint(x: 0.5, y: 0.15), RetouchPoint(x: 0.5, y: 0.5), RetouchPoint(x: 0.5, y: 0.85)]

        let dodgeShadows = try RetouchStroke(tool: .dodge, points: verticalStrokePoints, radius: 0.12, hardness: 1.0,
                                             toneRange: .shadows, strength: 0.8)
        let dodgedS = engine.retouched(source, spots: [], operations: [.stroke(dodgeShadows)])
        let shadowLift = pixel(dodgedS, x: 32, y: 10).x - 0.10
        let highlightLiftFromShadows = pixel(dodgedS, x: 32, y: 54).x - 0.85
        #expect(shadowLift > 0.15)
        #expect(abs(highlightLiftFromShadows) < 0.01)

        let dodgeHighlights = try RetouchStroke(tool: .dodge, points: verticalStrokePoints, radius: 0.12, hardness: 1.0,
                                                toneRange: .highlights, strength: 0.8)
        let dodgedH = engine.retouched(source, spots: [], operations: [.stroke(dodgeHighlights)])
        let hiVal = pixel(dodgedH, x: 32, y: 54).x
        #expect(hiVal > 0.88 && hiVal <= 1.0 && hiVal.isFinite)
        #expect(abs(pixel(dodgedH, x: 32, y: 10).x - 0.10) < 0.01)

        let burnHighlights = try RetouchStroke(tool: .burn, points: verticalStrokePoints, radius: 0.12, hardness: 1.0,
                                               toneRange: .highlights, strength: 0.8)
        let burnedH = engine.retouched(source, spots: [], operations: [.stroke(burnHighlights)])
        #expect(pixel(burnedH, x: 32, y: 54).x < 0.65)
        #expect(abs(pixel(burnedH, x: 32, y: 10).x - 0.10) < 0.01)

        let burnShadows = try RetouchStroke(tool: .burn, points: verticalStrokePoints, radius: 0.12, hardness: 1.0,
                                            toneRange: .shadows, strength: 1.0)
        let burnedS = engine.retouched(source, spots: [], operations: [.stroke(burnShadows)])
        let darkVal = pixel(burnedS, x: 32, y: 10).x
        #expect(darkVal >= 0 && darkVal < 0.08 && darkVal.isFinite)
    }

    // MARK: - 7. Sponge, Detail (Smooth/Sharpen/Blur/Clarity) & Red-Eye

    @Test(.fastTest) func spongeDetailBrushesAndRedEye() throws {
        // Sponge saturate & desaturate on a muted teal pixel.
        let teal = makeImage(width: 64, height: 64) { _, _ in SIMD4(0.35, 0.55, 0.60, 1) }
        let satStroke = try RetouchStroke(tool: .sponge, points: [RetouchPoint(x: 0.5, y: 0.5)],
                                          radius: 0.15, hardness: 1.0, polarity: .saturate, strength: 0.8)
        let desatStroke = try RetouchStroke(tool: .sponge, points: [RetouchPoint(x: 0.5, y: 0.5)],
                                            radius: 0.15, hardness: 1.0, polarity: .desaturate, strength: 0.8)
        let satPixel = pixel(engine.retouched(teal, spots: [], operations: [.stroke(satStroke)]), x: 32, y: 32)
        let desatPixel = pixel(engine.retouched(teal, spots: [], operations: [.stroke(desatStroke)]), x: 32, y: 32)
        let origSpread = Float(0.60 - 0.35)
        #expect((satPixel.z - satPixel.x) > origSpread + 0.05)
        #expect((desatPixel.z - desatPixel.x) < origSpread * 0.35)

        // Detail brushes on checkerboard + step edge.
        let pattern = makeImage(width: 64, height: 64) { x, y in
            if x >= 40 { return Self.gray(0.85) }
            let checker: Float = ((x + y) % 2 == 0) ? 0.55 : 0.45
            return Self.gray(checker)
        }
        let blurStroke = try RetouchStroke(tool: .blur, points: [RetouchPoint(x: 0.3, y: 0.5)], radius: 0.15, hardness: 1.0, strength: 0.8)
        let sharpStroke = try RetouchStroke(tool: .sharpen, points: [RetouchPoint(x: 0.3, y: 0.5)], radius: 0.15, hardness: 1.0, strength: 0.8)
        let clarityStroke = try RetouchStroke(tool: .clarity, points: [RetouchPoint(x: 0.3, y: 0.5)], radius: 0.15, hardness: 1.0, strength: 0.8)
        let smoothStroke = try RetouchStroke(tool: .smooth, points: [RetouchPoint(x: 0.3, y: 0.5)], radius: 0.15, hardness: 1.0, strength: 0.9)

        let blurred = engine.retouched(pattern, spots: [], operations: [.stroke(blurStroke)])
        let sharpened = engine.retouched(pattern, spots: [], operations: [.stroke(sharpStroke)])
        let clarified = engine.retouched(pattern, spots: [], operations: [.stroke(clarityStroke)])
        let smoothed = engine.retouched(pattern, spots: [], operations: [.stroke(smoothStroke)])

        #expect(abs(pixel(blurred, x: 19, y: 32).x - pixel(blurred, x: 20, y: 32).x) < 0.03)
        #expect(abs(pixel(sharpened, x: 19, y: 32).x - pixel(sharpened, x: 20, y: 32).x) > 0.12)
        #expect(abs(pixel(clarified, x: 19, y: 32).x - pixel(clarified, x: 20, y: 32).x) > 0.12)
        #expect(abs(pixel(smoothed, x: 19, y: 32).x - pixel(smoothed, x: 20, y: 32).x) < 0.04)

        // Red-Eye: crimson pupil at center (32, 32), natural skin surrounding it.
        let eyeImage = makeImage(width: 64, height: 64) { x, y in
            if hypot(Double(x - 32), Double(y - 32)) <= 4.0 {
                return SIMD4(0.85, 0.12, 0.15, 1.0) // crimson flash pupil
            }
            return SIMD4(0.76, 0.57, 0.45, 1.0) // natural skin tone
        }
        let redEyeStroke = try RetouchStroke(tool: .redEye, points: [RetouchPoint(x: 0.5, y: 0.5)],
                                             radius: 0.20, hardness: 1.0, strength: 0.75)
        let fixedEye = engine.retouched(eyeImage, spots: [], operations: [.stroke(redEyeStroke)])
        let pupilAfter = pixel(fixedEye, x: 32, y: 32)
        let skinAfter = pixel(fixedEye, x: 24, y: 32)
        // Crimson pupil neutralized & darkened
        #expect(pupilAfter.x < 0.15 && abs(pupilAfter.x - pupilAfter.y) < 0.05)
        // Skin tone untouched
        #expect(abs(skinAfter.x - 0.76) < 0.005 && abs(skinAfter.y - 0.57) < 0.005 && abs(skinAfter.z - 0.45) < 0.005)
    }

    // MARK: - 8. Aligned vs Unaligned Sampling & Pointer Reducer

    @Test(.fastTest) func alignedVsUnalignedSamplingAndPointerReducer() throws {
        // Aligned mode: locks offset across consecutive strokes
        var aligned = RetouchAlignedSampling(aligned: true)
        aligned.pickDonor(CGPoint(x: 0.2, y: 0.2))
        let rawS1 = aligned.beginStroke(at: CGPoint(x: 0.5, y: 0.5))
        let s1 = try #require(rawS1)
        #expect(abs(s1.sourceOffset.x - (-0.3)) < 1e-9 && abs(s1.sourceOffset.y - (-0.3)) < 1e-9)
        let rawS2 = aligned.beginStroke(at: CGPoint(x: 0.5, y: 0.7))
        let s2 = try #require(rawS2)
        #expect(abs(s2.sourceOffset.x - (-0.3)) < 1e-9 && abs(s2.sourceOffset.y - (-0.3)) < 1e-9)
        #expect(abs(s2.sourceOrigin.x - 0.2) < 1e-9 && abs(s2.sourceOrigin.y - 0.4) < 1e-9)

        // Unaligned mode: resets to picked donor on every new stroke
        var unaligned = RetouchAlignedSampling(aligned: false)
        unaligned.pickDonor(CGPoint(x: 0.2, y: 0.2))
        let rawU1 = unaligned.beginStroke(at: CGPoint(x: 0.5, y: 0.5))
        let u1 = try #require(rawU1)
        #expect(abs(u1.sourceOrigin.x - 0.2) < 1e-9 && abs(u1.sourceOrigin.y - 0.2) < 1e-9)
        let rawU2 = unaligned.beginStroke(at: CGPoint(x: 0.5, y: 0.7))
        let u2 = try #require(rawU2)
        #expect(abs(u2.sourceOrigin.x - 0.2) < 1e-9 && abs(u2.sourceOrigin.y - 0.2) < 1e-9)
        #expect(abs(u2.sourceOffset.y - (-0.5)) < 1e-9)

        // Pointer reducer: Right-click & Option+Left-click pick donor without emitting a stroke
        var state = RetouchPointerState(config: RetouchBrushConfiguration(tool: .heal, radius: 0.03))
        let missing = RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.5, y: 0.5), button: .left))
        #expect(missing == .missingDonorPrompt && state.needsDonorPrompt && state.activeStroke == nil)

        let rightPick = RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.2, y: 0.3), button: .right))
        #expect(rightPick == .pickedDonor(CGPoint(x: 0.2, y: 0.3)))
        #expect(state.activeDonorSource == CGPoint(x: 0.2, y: 0.3) && state.activeStroke == nil)

        let optPick = RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.25, y: 0.35), button: .left, modifiers: .option))
        #expect(optPick == .pickedDonor(CGPoint(x: 0.25, y: 0.35)))
        #expect(state.activeDonorSource == CGPoint(x: 0.25, y: 0.35) && state.activeStroke == nil)

        // Left-click-drag accumulates points and commits ONE RetouchStroke on mouseUp
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.5, y: 0.5), button: .left)) == .updatedDraft)
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDragged(point: CGPoint(x: 0.55, y: 0.52))) == .updatedDraft)
        let syncDonor = try #require(state.synchronizedDonorPoint())
        #expect(abs(syncDonor.x - 0.30) < 1e-6 && abs(syncDonor.y - 0.37) < 1e-6)
        let commit = RetouchPointerReducer.reduce(state: &state, event: .mouseUp(point: CGPoint(x: 0.60, y: 0.54)))
        if case .committed(.stroke(let committed)) = commit {
            #expect(committed.tool == .heal)
            #expect(committed.points.count == 3)
        } else {
            Issue.record("Expected committed stroke, got \(commit)")
        }

        // Patch two-step lasso + drag commits ONE RetouchPatch
        var patchState = RetouchPointerState(config: RetouchBrushConfiguration(tool: .patch))
        _ = RetouchPointerReducer.reduce(state: &patchState, event: .mouseDown(point: CGPoint(x: 0.2, y: 0.2), button: .left))
        _ = RetouchPointerReducer.reduce(state: &patchState, event: .mouseDragged(point: CGPoint(x: 0.35, y: 0.2)))
        _ = RetouchPointerReducer.reduce(state: &patchState, event: .mouseDragged(point: CGPoint(x: 0.35, y: 0.35)))
        _ = RetouchPointerReducer.reduce(state: &patchState, event: .mouseUp(point: CGPoint(x: 0.2, y: 0.35)))
        #expect(patchState.activePatchContour?.count == 4)
        _ = RetouchPointerReducer.reduce(state: &patchState, event: .mouseDown(point: CGPoint(x: 0.28, y: 0.28), button: .left))
        _ = RetouchPointerReducer.reduce(state: &patchState, event: .mouseDragged(point: CGPoint(x: 0.58, y: 0.28)))
        let patchCommit = RetouchPointerReducer.reduce(state: &patchState, event: .mouseUp(point: CGPoint(x: 0.58, y: 0.28)))
        if case .committed(.patch(let committedPatch)) = patchCommit {
            #expect(committedPatch.contour.count == 4)
            #expect(abs(committedPatch.sourceOffset.x - 0.30) < 1e-6)
        } else {
            Issue.record("Expected committed patch, got \(patchCommit)")
        }
    }

    // MARK: - 9. Bake Cache Hit/Miss & Active Stroke Parity

    @Test(.fastTest) func bakeCacheReusesCompletedOperationsAndInvalidates() throws {
        let source = makeImage(width: 64, height: 64) { _, _ in Self.gray(0.40) }
        let completed = [
            RetouchOperation.stroke(try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.25, y: 0.5)],
                                                      radius: 0.12, hardness: 1.0, strength: 0.6))
        ]
        let active = RetouchOperation.stroke(try RetouchStroke(tool: .burn, points: [RetouchPoint(x: 0.75, y: 0.5)],
                                                               radius: 0.12, hardness: 1.0, strength: 0.6))
        let cache = RetouchBakeCache(capacity: 4)
        #expect(cache.entryCount == 0 && cache.hitCount == 0 && cache.missCount == 0)

        let first = cache.renderWithActiveOperation(
            source: source, sourceFingerprint: "img-1", spots: [],
            completedOperations: completed, activeOperation: active, engine: engine
        )
        #expect(cache.missCount == 1 && cache.hitCount == 0 && cache.entryCount == 1)

        let second = cache.renderWithActiveOperation(
            source: source, sourceFingerprint: "img-1", spots: [],
            completedOperations: completed, activeOperation: active, engine: engine
        )
        #expect(cache.missCount == 1 && cache.hitCount == 1)

        let direct = engine.retouched(source, spots: [], operations: completed + [active])
        #expect(abs(pixel(first, x: 16, y: 32).x - pixel(direct, x: 16, y: 32).x) < 0.01)
        #expect(abs(pixel(second, x: 48, y: 32).x - pixel(direct, x: 48, y: 32).x) < 0.01)

        cache.invalidate(sourceFingerprint: "img-1")
        #expect(cache.entryCount == 0)
    }

    @Test(.fastTest) func bakeCacheKeepsTheNewestImagesWithinItsByteLimit() throws {
        let source = makeImage(width: 64, height: 64) { _, _ in Self.gray(0.40) }
        let completed = [
            RetouchOperation.stroke(try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.25, y: 0.5)], radius: 0.12)),
        ]
        func bake(_ fingerprint: String, in cache: RetouchBakeCache) {
            _ = cache.renderWithActiveOperation(source: source, sourceFingerprint: fingerprint, spots: [],
                                                completedOperations: completed, activeOperation: nil, engine: engine)
        }
        let imageBytes = 64 * 64 * 8
        let cache = RetouchBakeCache(byteLimit: imageBytes * 2)
        for name in ["a", "b", "a", "c"] { bake(name, in: cache) }
        #expect(cache.entryCount == 2 && cache.missCount == 3 && cache.hitCount == 1)
        bake("a", in: cache)
        bake("c", in: cache)
        #expect(cache.missCount == 3 && cache.hitCount == 3)

        // One image larger than the limit still stays, or every brush movement would bake it again.
        let small = RetouchBakeCache(byteLimit: 1)
        for name in ["a", "a", "b"] { bake(name, in: small) }
        #expect(small.entryCount == 1 && small.missCount == 2 && small.hitCount == 1)
    }

    @Test(.fastTest) func liveSpotHealRepairsTheFirstFrameAndRepeatsIt() throws {
        let source = makeImage(width: 64, height: 64) { x, y in
            Self.gray(hypot(Double(x - 18), Double(y - 32)) <= 1.5 ? 0.05 : 0.5)
        }
        let stroke = try RetouchStroke(tool: .spotHeal, points: [RetouchPoint(x: 18.5 / 64, y: 32.5 / 64)],
                                       radius: 4.0 / 64, hardness: 0.7)
        let cache = RetouchBakeCache()
        func draw() -> CIImage {
            cache.renderWithActiveOperation(source: source, sourceFingerprint: "speck", spots: [], completedOperations: [],
                                            activeOperation: .stroke(stroke), engine: engine)
        }
        let first = draw()
        let second = draw()
        let direct = engine.retouched(source, spots: [], operations: [.stroke(stroke)])
        for x in 12...24 {
            #expect(pixel(first, x: x, y: 32) == pixel(second, x: x, y: 32))
            #expect(abs(pixel(first, x: x, y: 32).x - pixel(direct, x: x, y: 32).x) < 0.01)
        }
        #expect(abs(pixel(first, x: 18, y: 32).x - 0.5) < 0.06)
    }

    // MARK: - Stroke Masks

    /// The one-pixel-at-a-time version that `strokeCoverage` replaced.
    private static func referenceCoverage(dabs: [RetouchDab], hardness: Double, flow: Double, dirtyRect: CGRect,
                                          width: Int, height: Int) -> [Float] {
        let sx = Double(width) / Double(dirtyRect.width)
        let sy = Double(height) / Double(dirtyRect.height)
        var accum = [Float](repeating: 0, count: width * height)
        let hard = min(1.0, max(0.0, hardness))
        let flowF = Float(min(1.0, max(0.0, flow)))
        for dab in dabs {
            let cx = Double(dab.center.x - dirtyRect.minX) * sx
            let cy = Double(dab.center.y - dirtyRect.minY) * sy
            let rx = Double(dab.radius) * sx
            let ry = Double(dab.radius) * sy
            let r = max(0.5, 0.5 * (rx + ry))
            let inner = r * hard
            let span = max(1e-5, r - inner)
            let x0 = max(0, Int(floor(cx - rx - 1)))
            let x1 = min(width - 1, Int(ceil(cx + rx + 1)))
            let y0 = max(0, Int(floor(cy - ry - 1)))
            let y1 = min(height - 1, Int(ceil(cy + ry + 1)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for py in y0...y1 {
                let dy = (Double(py) + 0.5) - cy
                let rowBase = (height - 1 - py) * width
                for px in x0...x1 {
                    let dx = (Double(px) + 0.5) - cx
                    let d = hypot(dx, dy)
                    if d >= r { continue }
                    let falloff: Float
                    if hard >= 0.999 || d <= inner {
                        falloff = 1.0
                    } else {
                        let t = Float((d - inner) / span)
                        let smooth = t * t * (3.0 - 2.0 * t)
                        falloff = 1.0 - smooth
                    }
                    let dabAlpha = falloff * flowF
                    let index = rowBase + px
                    accum[index] = 1.0 - (1.0 - accum[index]) * (1.0 - dabAlpha)
                }
            }
        }
        return accum
    }

    @Test(.fastTest) func strokeCoverageMatchesTheScalarVersionBitForBit() {
        let dirtyRect = CGRect(x: 10, y: -7, width: 121, height: 83)
        var dabs = (0..<40).map { (index: Int) -> RetouchDab in
            let x: Double = 8 + Double(index) * 3.1
            let y: Double = 30 + 25 * sin(Double(index) * 0.7)
            let radius: Double = 3 + Double(index % 7) * 1.9
            return RetouchDab(center: CGPoint(x: x, y: y), radius: CGFloat(radius), pressure: 1)
        }
        // Whole-pixel radii put pixel centres exactly on the edge; the last dabs are tiny and outside the picture.
        dabs += [
            RetouchDab(center: CGPoint(x: 40.5, y: 20.5), radius: 5, pressure: 1),
            RetouchDab(center: CGPoint(x: 60.5, y: 20.5), radius: 0.1, pressure: 1),
            RetouchDab(center: CGPoint(x: 500, y: 500), radius: 6, pressure: 1),
        ]
        for (width, height) in [(121, 83), (60, 41), (1, 1)] {
            for hardness in [0, 0.5, 0.65, 0.9995, 1] {
                for flow in [0.2, 0.9, 1] {
                    let expected = Self.referenceCoverage(dabs: dabs, hardness: hardness, flow: flow, dirtyRect: dirtyRect,
                                                          width: width, height: height)
                    let coverage = RetouchBrushEngine.strokeCoverage(dabs: dabs, hardness: hardness, flow: flow,
                                                                     dirtyRect: dirtyRect, width: width, height: height)
                    #expect(coverage.map(\.bitPattern) == expected.map(\.bitPattern),
                            "\(width)×\(height), hardness \(hardness), flow \(flow)")
                }
            }
        }
    }

    @Test(.fastTest) func maskCacheRebuildsOnlyWhenAnInputToTheMaskChanges() {
        let cache = RetouchMaskCache(byteLimit: 1 << 20)
        var builds = 0
        func look(flow: Double = 1, radius: Double = 0.1, extent: CGRect = CGRect(x: 0, y: 0, width: 64, height: 64)) {
            let key = RetouchMaskCache.Key.stroke(points: [RetouchPoint(x: 0.5, y: 0.5)], radius: radius, spacing: 0.15,
                                                  hardness: 0.6, flow: flow, extent: .init(extent))
            let mask = cache.mask(for: key) {
                builds += 1
                return RetouchMask(image: CIImage(color: .white), dirtyRect: extent, bytes: 64)
            }
            #expect(mask?.dirtyRect == extent)
        }
        look()
        look()
        #expect(builds == 1)
        look(flow: 0.5)
        look(radius: 0.2)
        look(extent: CGRect(x: 1, y: 0, width: 64, height: 64))
        #expect(builds == 4)
        look()
        #expect(builds == 4)
    }

    // MARK: - 10. Automated Sensor Dust Detector

    @Test(.fastTest) func dustDetectorFindsSpecksOnFlatSkyAndIgnoresBusyTexture() throws {
        // Flat sky with two dark circular dust spots at (20, 32) and (46, 20).
        let skyWithDust = makeImage(width: 64, height: 64) { x, y in
            let d1 = hypot(Double(x - 20), Double(y - 32))
            let d2 = hypot(Double(x - 46), Double(y - 20))
            if d1 <= 1.8 || d2 <= 1.8 { return SIMD4(0.32, 0.40, 0.50, 1.0) }
            return SIMD4(0.68, 0.78, 0.90, 1.0)
        }
        let detected = try RetouchDustDetector.detect(in: skyWithDust, sensitivity: 0.6, maxResults: 10, engine: engine)
        #expect(detected.count == 2, "Expected 2 dust spots, found \(detected.count)")
        for candidate in detected {
            #expect(candidate.confidence > 0.3)
            #expect(candidate.sourceOffset != nil)
        }

        // High-contrast checkerboard should produce 0 false dust candidates.
        let busy = makeImage(width: 64, height: 64) { x, y in
            Self.gray(((x / 2 + y / 2) % 2 == 0) ? 0.85 : 0.20)
        }
        let falsePositives = try RetouchDustDetector.detect(in: busy, sensitivity: 0.5, maxResults: 10, engine: engine)
        #expect(falsePositives.isEmpty)
    }

    @Test(.fastTest) func dustDetectorSkipsAlreadyRetouchedSpecks() throws {
        // Same 64x64 flat-sky fixture with two dark circular dust spots at (20, 32) and (46, 20).
        let skyWithDust = makeImage(width: 64, height: 64) { x, y in
            let d1 = hypot(Double(x - 20), Double(y - 32))
            let d2 = hypot(Double(x - 46), Double(y - 20))
            if d1 <= 1.8 || d2 <= 1.8 { return SIMD4(0.32, 0.40, 0.50, 1.0) }
            return SIMD4(0.68, 0.78, 0.90, 1.0)
        }
        let speck1 = CGPoint(x: 20.5 / 64.0, y: 32.5 / 64.0)
        let speck2 = CGPoint(x: 46.5 / 64.0, y: 20.5 / 64.0)

        func expectOnlySpeck2(_ candidates: [RetouchDustCandidate], context: String) throws {
            #expect(candidates.count == 1, "\(context): expected 1 uncovered dust spot, found \(candidates.count)")
            let surviving = try #require(candidates.first)
            let distToSpeck2 = hypot(Double(surviving.center.x - speck2.x), Double(surviving.center.y - speck2.y))
            #expect(distToSpeck2 < 0.05, "\(context): expected survivor near speck2, got \(surviving.center)")
            #expect(surviving.confidence > 0.3)
            #expect(surviving.sourceOffset != nil)
        }

        // (a) Legacy RetouchSpot covering speck 1 leaves only speck 2.
        let legacySpot = try RetouchSpot(
            mode: .heal,
            center: speck1,
            radius: 3.0 / 64.0,
            sourceOffset: CGPoint(x: 0.15, y: 0.15)
        )
        let afterLegacySpot = try RetouchDustDetector.detect(
            in: skyWithDust,
            sensitivity: 0.6,
            maxResults: 10,
            avoiding: [legacySpot],
            engine: engine
        )
        try expectOnlySpeck2(afterLegacySpot, context: "legacy RetouchSpot")

        // (b) Visible .spotHeal stroke operation over speck 1 leaves only speck 2.
        let visibleStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .spotHeal,
            points: [RetouchPoint(point: speck1)],
            radius: 3.0 / 64.0,
            hardness: 0.6
        ))
        let afterVisibleStroke = try RetouchDustDetector.detect(
            in: skyWithDust,
            sensitivity: 0.6,
            maxResults: 10,
            avoidingOperations: [visibleStroke],
            engine: engine
        )
        try expectOnlySpeck2(afterVisibleStroke, context: "visible spotHeal stroke")

        // (c) Hidden or zero-opacity stroke does not suppress either speck.
        let hiddenStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .spotHeal,
            points: [RetouchPoint(point: speck1)],
            radius: 3.0 / 64.0,
            hardness: 0.6,
            visible: false
        ))
        let afterHiddenStroke = try RetouchDustDetector.detect(
            in: skyWithDust,
            sensitivity: 0.6,
            maxResults: 10,
            avoidingOperations: [hiddenStroke],
            engine: engine
        )
        #expect(afterHiddenStroke.count == 2, "Hidden stroke should not suppress specks, found \(afterHiddenStroke.count)")

        let zeroOpacityStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .spotHeal,
            points: [RetouchPoint(point: speck1)],
            radius: 3.0 / 64.0,
            hardness: 0.6,
            opacity: 0.0
        ))
        let afterZeroOpacityStroke = try RetouchDustDetector.detect(
            in: skyWithDust,
            sensitivity: 0.6,
            maxResults: 10,
            avoidingOperations: [zeroOpacityStroke],
            engine: engine
        )
        #expect(afterZeroOpacityStroke.count == 2, "Zero-opacity stroke should not suppress specks, found \(afterZeroOpacityStroke.count)")

        // (d) Patch whose contour covers speck 1 suppresses it and leaves only speck 2.
        let patch = RetouchOperation.patch(try RetouchPatch(
            contour: [
                CGPoint(x: 17.0 / 64.0, y: 29.0 / 64.0),
                CGPoint(x: 24.0 / 64.0, y: 29.0 / 64.0),
                CGPoint(x: 24.0 / 64.0, y: 36.0 / 64.0),
                CGPoint(x: 17.0 / 64.0, y: 36.0 / 64.0),
            ],
            sourceOffset: CGPoint(x: 0.0, y: 0.25),
            feather: 0.15
        ))
        let afterPatch = try RetouchDustDetector.detect(
            in: skyWithDust,
            sensitivity: 0.6,
            maxResults: 10,
            avoidingOperations: [patch],
            engine: engine
        )
        try expectOnlySpeck2(afterPatch, context: "covering patch")
    }

    // MARK: - 11. Timed Video Retouch Activation

    @Test(.fastTest) func timedVideoRetouchRangeActivation() throws {
        let source = makeImage(width: 64, height: 36) { _, _ in Self.gray(0.35) }
        let timed = RetouchOperation.stroke(try RetouchStroke(
            tool: .dodge,
            points: [RetouchPoint(x: 0.5, y: 0.5)],
            radius: 0.15,
            hardness: 1.0,
            strength: 0.8,
            start: 0.25,
            end: 0.75
        ))
        let atStart = engine.retouched(source, spots: [], operations: [timed], at: 0.25)
        let inside = engine.retouched(source, spots: [], operations: [timed], at: 0.50)
        let before = engine.retouched(source, spots: [], operations: [timed], at: 0.10)
        let atEnd = engine.retouched(source, spots: [], operations: [timed], at: 0.75)

        #expect(pixel(atStart, x: 32, y: 18).x > 0.45)
        #expect(pixel(inside, x: 32, y: 18).x > 0.45)
        #expect(abs(pixel(before, x: 32, y: 18).x - 0.35) < 1e-4)
        #expect(abs(pixel(atEnd, x: 32, y: 18).x - 0.35) < 1e-4)
    }

    // MARK: - 12. EditHistory, PortableEditRecipe v8, AutomationWorkflow v15 & Shortcuts

    @Test(.fastTest) func historyRecipeV8WorkflowV15AndShortcuts() throws {
        let url = URL(fileURLWithPath: "/photos/portrait.png")
        let stroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.5)], radius: 0.04, strength: 0.5
        ))
        let patch = RetouchOperation.patch(try RetouchPatch(
            contour: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.3, y: 0.2), CGPoint(x: 0.25, y: 0.3)],
            sourceOffset: CGPoint(x: 0.2, y: 0)
        ))

        // EditHistory labels, Auto invalidation & selective undo/redo
        var base = Grade()
        base.autoMode = .auto
        base.autoAdjustment = .init(mode: .auto, scope: .still, sampleCount: 1)
        var afterStroke = base
        afterStroke.retouchOperations = [stroke]
        #expect(afterStroke.autoAdjustment == nil)
        let strokeChange = EditHistoryChange(media: url, before: base, after: afterStroke)
        #expect(strokeChange.inferredScope == .picture)
        #expect(strokeChange.inferredLabel == "Retouch Stroke")

        var afterPatch = afterStroke
        afterPatch.retouchOperations.append(patch)
        let patchChange = EditHistoryChange(media: url, before: afterStroke, after: afterPatch)
        #expect(patchChange.inferredLabel == "Patch Retouch")

        var cleared = afterPatch
        cleared.retouchOperations = []
        #expect(EditHistoryChange(media: url, before: afterPatch, after: cleared).inferredLabel == "Clear Retouch")

        var history = EditHistory()
        let recorded = history.record([strokeChange], label: strokeChange.inferredLabel, scope: .picture)
        #expect(recorded)
        var withWarmth = afterStroke
        withWarmth.picture.warmth = 0.2
        let undoResult = history.perform(.undo, scope: .picture, current: { _ in withWarmth }) { _ in .unmarked }
        let undone = try #require(undoResult)
        #expect(undone.grades[url]?.retouchOperations.isEmpty == true)
        #expect(undone.grades[url]?.picture.warmth == 0.2)

        // PortableEditRecipe v9 retouch recipes (currentVersion >= 9, now v10) & defaultCopyGroups exclusion
        #expect(!PortableEditRecipe.defaultCopyGroups.contains(.retouch))
        #expect(PortableEditRecipe.currentVersion == 10)

        let spot = try RetouchSpot(mode: .clone, center: CGPoint(x: 0.3, y: 0.5), radius: 0.04,
                                   sourceOffset: CGPoint(x: 0.2, y: 0))
        var sourceGrade = Grade()
        sourceGrade.picture.warmth = 0.25
        sourceGrade.retouch = [spot]
        sourceGrade.retouchOperations = [stroke]

        // Picture-only recipe omits retouch
        let picOnly = try PortableEditRecipe(name: "PicOnly", grade: sourceGrade, groups: [.picture])
        #expect(picOnly.version == 1 && !picOnly.groups.contains(.retouch))

        // Retouch recipe is v9 and round-trips cleanly
        let retouchRecipe = try PortableEditRecipe(name: "Retouch", grade: sourceGrade, groups: [.retouch])
        #expect(retouchRecipe.version == 9 && retouchRecipe.groups == [.retouch])
        let encodedRecipe = try JSONEncoder().encode(retouchRecipe)
        let decodedRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: encodedRecipe)
        #expect(decodedRecipe.version == 9)

        let preparedRecipe = try decodedRecipe.prepared(groups: [.retouch], availableStyles: [:])
        let onStill = preparedRecipe.applying(to: Grade(), isVideo: false)
        #expect(onStill.retouch == [spot] && onStill.retouchOperations == [stroke])
        let onVideo = preparedRecipe.applying(to: Grade(), isVideo: true)
        #expect(onVideo.retouch == [spot] && onVideo.retouchOperations == [stroke])

        // Mislabelled v8 recipe with retouch is rejected
        var badRecipeObj = try #require(try JSONSerialization.jsonObject(with: encodedRecipe) as? [String: Any])
        badRecipeObj["version"] = 8
        let badRecipe = try JSONDecoder().decode(PortableEditRecipe.self,
                                                 from: JSONSerialization.data(withJSONObject: badRecipeObj))
        #expect(throws: LuttyError.self) {
            _ = try badRecipe.prepared(groups: [.retouch], availableStyles: [:])
        }

        // v9 envelope without retouch downgrades to v1
        let plainV9: [String: Any] = ["id": UUID().uuidString, "name": "Plain", "version": 9, "picture": ["exposure": 0.2]]
        let downgraded = try JSONDecoder().decode(PortableEditRecipe.self,
                                                  from: JSONSerialization.data(withJSONObject: plainV9))
        #expect(downgraded.version == 1)

        // AutomationWorkflow v17+
        #expect(AutomationWorkflow.currentVersion >= 17)
        let timedStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.5)], radius: 0.04, start: 0.1, end: 0.5
        ))
        var timedAfter = Grade()
        timedAfter.retouchOperations = [timedStroke]
        let untimedStep = try #require(try AutomationStep.capture(before: Grade(), after: afterStroke, title: "Dodge"))
        #expect(!untimedStep.requiresVideo)
        let untimedWF = AutomationWorkflow(name: "Retouch Ops", steps: [untimedStep])
        #expect(untimedWF.version == 17)
        try untimedWF.validate()
        let wfEncoded = try JSONEncoder().encode(untimedWF)
        let wfDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: wfEncoded)
        let wfPrepared = try wfDecoded.prepared(availableStyles: [:])
        #expect(try wfPrepared.apply(to: Grade(), isVideo: false).retouchOperations == [stroke])
        #expect(try wfPrepared.apply(to: Grade(), isVideo: true).retouchOperations == [stroke])

        // Timed retouch step requires video
        let timedStep = try #require(try AutomationStep.capture(before: Grade(), after: timedAfter, title: "Timed Dodge"))
        #expect(timedStep.requiresVideo)
        let timedWF = try AutomationWorkflow(name: "Timed", steps: [timedStep]).prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) { _ = try timedWF.apply(to: Grade(), isVideo: false) }
        #expect(try timedWF.apply(to: Grade(), isVideo: true).retouchOperations == [timedStroke])

        // Mislabelled v16 workflow with retouchOperations rejected
        var badWFObj = try #require(try JSONSerialization.jsonObject(with: wfEncoded) as? [String: Any])
        badWFObj["version"] = 16
        let badWF = try JSONDecoder().decode(AutomationWorkflow.self,
                                             from: JSONSerialization.data(withJSONObject: badWFObj))
        #expect(throws: LuttyError.self) { try badWF.validate() }

        // Shortcuts: ⇧[ and ⇧] are conflict-free and yield on migration
        let profile = ShortcutProfile()
        #expect(profile.validationProblems().isEmpty)
        for action in [ShortcutAction.retouchSofterBrush, .retouchHarderBrush] {
            #expect(action.scope == .retouch && action.group == .picture)
            for chord in action.defaults {
                #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            }
        }
        var customProfile = ShortcutProfile()
        customProfile.set(ShortcutChord("[", .shift), for: .resetGeometry)
        let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(customProfile))
        #expect(migrated.validationProblems().isEmpty)
        #expect(migrated.bindings(for: .resetGeometry) == [ShortcutChord("[", .shift)])
        #expect(migrated.bindings(for: .retouchSofterBrush).isEmpty)

        // PaletteDestination.retouch
        #expect(PaletteDestination.retouch.pageName == "touchup")
        #expect(PaletteDestination.retouch.unavailableReason(hasSelection: true, isVideo: false) == nil)
        #expect(PaletteDestination.retouch.unavailableReason(hasSelection: true, isVideo: true) == nil)
    }

    // MARK: - 13. Still Viewer vs Export Pixel Parity (Media Test)

    @Test(.tags(.media), .mediaTest) func stillViewerAndExportPixelParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lutty-retouch-still-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("input.png")
        let exportURL = dir.appendingPathComponent("export.png")

        // Generate 64x64 synthetic gradient PNG with a dark blemish.
        let srgb = GradeEngine.sRGB
        let baseCI = makeImage(width: 64, height: 64, colorSpace: srgb) { x, y in
            if abs(x - 16) <= 1 && abs(y - 32) <= 1 { return SIMD4(0.05, 0.05, 0.05, 1) }
            return SIMD4(0.25 + Float(x) / 160, 0.30 + Float(y) / 160, 0.45, 1)
        }
        let standardEngine = GradeEngine()
        try standardEngine.context.writePNGRepresentation(of: baseCI, to: sourceURL, format: .RGBA8, colorSpace: srgb)

        var grade = Grade()
        grade.autoMode = .off
        grade.retouchOperations = [
            .stroke(try RetouchStroke(tool: .heal, points: [RetouchPoint(x: 16.5 / 64, y: 32.5 / 64)],
                                      radius: 4.0 / 64, hardness: 0.7, sourceOffset: CGPoint(x: 20.0 / 64, y: 0))),
            .stroke(try RetouchStroke(tool: .clone, points: [RetouchPoint(x: 44.5 / 64, y: 16.5 / 64)],
                                      radius: 4.0 / 64, hardness: 0.9, sourceOffset: CGPoint(x: -20.0 / 64, y: 0))),
            .stroke(try RetouchStroke(tool: .dodge, points: [RetouchPoint(x: 0.5, y: 0.75)],
                                      radius: 0.08, hardness: 0.6, toneRange: .midtones, strength: 0.5)),
            .patch(try RetouchPatch(
                contour: [CGPoint(x: 0.65, y: 0.65), CGPoint(x: 0.80, y: 0.65), CGPoint(x: 0.80, y: 0.80), CGPoint(x: 0.65, y: 0.80)],
                sourceOffset: CGPoint(x: -0.35, y: 0), feather: 0.15
            )),
        ]

        let opened = try standardEngine.openStill(sourceURL)
        let viewerRendered = standardEngine.render(opened, with: grade, includeText: false)

        let plan = try await ProductionExport.plan(
            source: sourceURL,
            grade: grade,
            destination: exportURL,
            preset: "custom",
            aspect: "keep",
            settings: ["format": "png"]
        )
        let exportRendered = ProductionExport.render(
            opened, plan: plan, grade: grade, engine: standardEngine, opaque: false
        )
        try standardEngine.context.writePNGRepresentation(of: exportRendered, to: exportURL, format: .RGBA8, colorSpace: srgb)
        let exportedReloaded = try standardEngine.openStill(exportURL)

        let viewerBytes = renderRGBA8(viewerRendered, context: standardEngine.context)
        let exportBytes = renderRGBA8(exportedReloaded, context: standardEngine.context)
        #expect(viewerBytes.count == exportBytes.count)
        var maxDiff = 0
        for (a, b) in zip(viewerBytes, exportBytes) {
            maxDiff = max(maxDiff, abs(Int(a) - Int(b)))
        }
        #expect(maxDiff <= 2, "Still viewer and exported PNG diverged by \(maxDiff)/255")
    }

    // MARK: - 14. Stabilised Video Timed Retouch Preview vs Export Parity (Media Test)

    @Test(.tags(.media), .mediaTest) func stabilisedVideoTimedRetouchPreviewAndExportParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lutty-retouch-vid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clipURL = dir.appendingPathComponent("clip.mp4")
        let exportURL = dir.appendingPathComponent("out.mp4")
        try await writeSyntheticVideo(to: clipURL, width: 64, height: 36, fps: 10, frameCount: 8)

        let standardEngine = GradeEngine()
        var grade = Grade()
        grade.autoMode = .off
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.6, maxZoom: 1.2)
        // Solve a deterministic motion track so FrameTransformStack runs identically in viewer and export.
        let size = CGSize(width: 64, height: 36)
        let timestamps = (0..<8).map { StabilisationMotionTrack.RationalTime(value: Int64($0), timescale: 10) }
        let deltas: [StabilisationMotionTrack.FrameMotionDelta] = (0..<8).map { i in
            if i == 0 { return .identity }
            let dx = (i % 2 == 0) ? 1.5 : -1.5
            let dy = (i % 2 == 0) ? -1.0 : 1.0
            let h = StabilisationMath.translation(dx, dy)
            return .fromHomography(h, sourceDimensions: size)
        }
        let track = StabilisationMotionTrack(
            sourceDimensions: size,
            sourceDuration: StabilisationMotionTrack.RationalTime(value: 8, timescale: 10),
            frameTimestamps: timestamps,
            deltas: deltas,
            shearSlopes: Array(repeating: 0, count: 8),
            sceneCuts: [],
            reliableFrameRatio: 1.0
        )
        grade.stabilisationSolution = StabilisationSolver.solve(
            track: track,
            settings: grade.stabilisation,
            grade: grade,
            timeMap: nil
        )
        grade.retouchOperations = [
            .stroke(try RetouchStroke(
                tool: .dodge,
                points: [RetouchPoint(x: 0.5, y: 0.5)],
                radius: 0.18,
                hardness: 1.0,
                toneRange: .midtones,
                strength: 0.85,
                start: 0.2,
                end: 0.6
            ))
        ]

        let asset = try await MediaFormats.prepareVideoAsset(clipURL)
        let activeFrame = try await standardEngine.videoFrame(from: asset, at: 0.4, input: .display)
        let inactiveFrame = try await standardEngine.videoFrame(from: asset, at: 0.7, input: .display)

        let activeTime = CMTime(seconds: 0.4, preferredTimescale: TimelineEdits.timeScale)
        let inactiveTime = CMTime(seconds: 0.7, preferredTimescale: TimelineEdits.timeScale)

        let viewerActive = standardEngine.render(activeFrame.image, with: grade, at: 0.4, includeText: false, sourceTime: activeTime)
        let viewerInactive = standardEngine.render(inactiveFrame.image, with: grade, at: 0.7, includeText: false, sourceTime: inactiveTime)

        let plan = try await ProductionExport.plan(
            source: clipURL,
            grade: grade,
            destination: exportURL,
            preset: "custom",
            aspect: "keep"
        )
        let exportActive = ProductionExport.render(
            activeFrame.image, plan: plan, grade: grade, engine: standardEngine,
            opaque: true, time: 0.4, sourceTime: activeTime
        )

        let activeViewerBytes = renderRGBA8(viewerActive, context: standardEngine.context)
        let activeExportBytes = renderRGBA8(exportActive, context: standardEngine.context)
        let inactiveViewerBytes = renderRGBA8(viewerInactive, context: standardEngine.context)

        // Viewer vs export match pixel-for-pixel on stabilized frame with timed retouch!
        var maxDiff = 0
        for (a, b) in zip(activeViewerBytes, activeExportBytes) {
            maxDiff = max(maxDiff, abs(Int(a) - Int(b)))
        }
        #expect(maxDiff <= 1, "Stabilised video viewer and export diverged by \(maxDiff)/255")

        // Timed stroke brightened center at t=0.4 compared to inactive frame at t=0.7.
        let centerIdx = (18 * 64 + 32) * 4
        #expect(Int(activeViewerBytes[centerIdx]) > Int(inactiveViewerBytes[centerIdx]) + 20)
    }

    // MARK: - 15. Regression Suite: Semi-Transparent PNG, HDR/P3 Dodge-Burn, Transparent Donors, Low-Opacity Heal

    @Test(.fastTest) func semiTransparentPNGPreservesAlphaAndUnmaskedDirtyRectWithoutDoubleCompositing() throws {
        // Uniform 50% alpha image (premultiplied RGBAf).
        let alpha: Float = 0.5
        let baseRGB = SIMD3<Float>(0.40, 0.50, 0.60)
        let source = makeImage(width: 64, height: 64) { x, _ in
            let rgb = x >= 40 ? SIMD3<Float>(0.70, 0.50, 0.30) : baseRGB
            return SIMD4(rgb.x * alpha, rgb.y * alpha, rgb.z * alpha, alpha)
        }

        let centerPt = [RetouchPoint(x: 20.5 / 64.0, y: 32.5 / 64.0)]
        let ops: [RetouchOperation] = [
            .stroke(try RetouchStroke(tool: .clone, points: centerPt, radius: 6.0 / 64.0, hardness: 1.0,
                                      sourceOffset: CGPoint(x: 28.0 / 64.0, y: 0))),
            .stroke(try RetouchStroke(tool: .heal, points: centerPt, radius: 6.0 / 64.0, hardness: 0.7,
                                      sourceOffset: CGPoint(x: 28.0 / 64.0, y: 0))),
            .stroke(try RetouchStroke(tool: .dodge, points: centerPt, radius: 6.0 / 64.0, hardness: 0.8,
                                      toneRange: .midtones, strength: 0.6)),
            .stroke(try RetouchStroke(tool: .burn, points: centerPt, radius: 6.0 / 64.0, hardness: 0.8,
                                      toneRange: .midtones, strength: 0.6)),
            .stroke(try RetouchStroke(tool: .smooth, points: centerPt, radius: 6.0 / 64.0, hardness: 0.8,
                                      strength: 0.6)),
            .patch(try RetouchPatch(
                contour: [
                    CGPoint(x: 16.0 / 64.0, y: 28.0 / 64.0),
                    CGPoint(x: 24.0 / 64.0, y: 28.0 / 64.0),
                    CGPoint(x: 24.0 / 64.0, y: 36.0 / 64.0),
                    CGPoint(x: 16.0 / 64.0, y: 36.0 / 64.0),
                ],
                sourceOffset: CGPoint(x: 28.0 / 64.0, y: 0),
                feather: 0.15
            )),
        ]

        for op in ops {
            let out = engine.retouched(source, spots: [], operations: [op])
            // Masked center pixel preserves exact alpha = 0.5 (never brightened to 0.75 via SourceOver).
            let inside = pixel(out, x: 20, y: 32)
            #expect(abs(inside.w - alpha) < 1e-3, "\(op.tool.title) inside alpha drifted to \(inside.w)")
            // Unmasked corner pixel inside dirtyRect (radius 6 -> box 13..27, corner (14, 26) is distance ~8.5 > 6).
            let corner = pixel(out, x: 14, y: 26)
            #expect(abs(corner.w - alpha) < 1e-3, "\(op.tool.title) dirtyRect corner alpha drifted to \(corner.w)")
            #expect(abs(corner.x - baseRGB.x * alpha) < 1e-3, "\(op.tool.title) dirtyRect corner RGB double-composited: \(corner)")
        }
    }

    @Test(.fastTest) func dodgeAndBurnPreserveExtendedLinearHDRAndNegativeWideGamutP3() throws {
        // Left half: extended-linear HDR highlight (2.5, 2.5, 2.5); right half: negative wide-gamut P3 channel (0.40, -0.12, 0.15).
        let source = makeImage(width: 64, height: 36) { x, _ in
            x < 32 ? SIMD4(2.5, 2.5, 2.5, 1.0) : SIMD4(0.40, -0.12, 0.15, 1.0)
        }
        let hdrPt = [RetouchPoint(x: 16.5 / 64.0, y: 18.5 / 36.0)]
        let p3Pt = [RetouchPoint(x: 48.5 / 64.0, y: 18.5 / 36.0)]

        // Burn (protectTones: false & true) on HDR highlight > 1.0 must darken monotonically, never amplify.
        for protect in [false, true] {
            let burnHDR = try RetouchStroke(tool: .burn, points: hdrPt, radius: 0.12, hardness: 1.0,
                                            toneRange: .highlights, strength: 0.8, protectTones: protect)
            let burned = engine.retouched(source, spots: [], operations: [.stroke(burnHDR)])
            let p = pixel(burned, x: 16, y: 18)
            #expect(p.x < 2.3 && p.x > 0.2, "Burn(protect=\(protect)) must darken HDR 2.5, got \(p.x)")

            let dodgeHDR = try RetouchStroke(tool: .dodge, points: hdrPt, radius: 0.12, hardness: 1.0,
                                             toneRange: .highlights, strength: 0.8, protectTones: protect)
            let dodged = engine.retouched(source, spots: [], operations: [.stroke(dodgeHDR)])
            let d = pixel(dodged, x: 16, y: 18)
            #expect(d.x > 2.6, "Dodge(protect=\(protect)) must lift HDR 2.5, got \(d.x)")

            let burnP3 = try RetouchStroke(tool: .burn, points: p3Pt, radius: 0.12, hardness: 1.0,
                                           toneRange: .midtones, strength: 0.7, protectTones: protect)
            let burnedP3 = engine.retouched(source, spots: [], operations: [.stroke(burnP3)])
            #expect(pixel(burnedP3, x: 48, y: 18).y < -0.02,
                    "Burn(protect=\(protect)) must preserve negative P3 channel, got \(pixel(burnedP3, x: 48, y: 18))")

            let dodgeP3 = try RetouchStroke(tool: .dodge, points: p3Pt, radius: 0.12, hardness: 1.0,
                                            toneRange: .midtones, strength: 0.25, protectTones: protect)
            let dodgedP3 = engine.retouched(source, spots: [], operations: [.stroke(dodgeP3)])
            #expect(pixel(dodgedP3, x: 48, y: 18).y < -0.02,
                    "Dodge(protect=\(protect)) must preserve negative P3 channel, got \(pixel(dodgedP3, x: 48, y: 18))")
        }
    }

    @Test(.fastTest) func transparentDonorNeverPaintsBlackBlotchesOntoOpaqueDestination() throws {
        // Left half opaque (0.5, 0.6, 0.7, 1.0), right half fully transparent (0, 0, 0, 0).
        let source = makeImage(width: 64, height: 64) { x, _ in
            x < 32 ? SIMD4(0.5, 0.6, 0.7, 1.0) : SIMD4(0, 0, 0, 0)
        }
        let destPt = [RetouchPoint(x: 16.5 / 64.0, y: 32.5 / 64.0)]
        let offset = CGPoint(x: 32.0 / 64.0, y: 0)

        let clone = RetouchOperation.stroke(try RetouchStroke(tool: .clone, points: destPt, radius: 6.0 / 64.0,
                                                              hardness: 1.0, sourceOffset: offset))
        let heal = RetouchOperation.stroke(try RetouchStroke(tool: .heal, points: destPt, radius: 6.0 / 64.0,
                                                             hardness: 1.0, sourceOffset: offset))
        let patch = RetouchOperation.patch(try RetouchPatch(
            contour: [
                CGPoint(x: 12.0 / 64.0, y: 28.0 / 64.0),
                CGPoint(x: 20.0 / 64.0, y: 28.0 / 64.0),
                CGPoint(x: 20.0 / 64.0, y: 36.0 / 64.0),
                CGPoint(x: 12.0 / 64.0, y: 36.0 / 64.0),
            ],
            sourceOffset: offset,
            feather: 0.1
        ))

        for op in [clone, heal, patch] {
            let result = engine.retouched(source, spots: [], operations: [op])
            let p = pixel(result, x: 16, y: 32)
            #expect(abs(p.x - 0.5) < 0.01 && abs(p.y - 0.6) < 0.01 && abs(p.z - 0.7) < 0.01 && abs(p.w - 1.0) < 0.01,
                    "\(op.tool.title) sampling transparent donor painted blotch: \(p)")
        }
    }

    @Test(.fastTest) func borderMatchedHealScalesLinearlyAtLowOpacityWithoutBlemishBleed() throws {
        // Uniform 0.70 background with a stark 0.05 blemish at (20, 32) radius 2.5px.
        let source = makeImage(width: 64, height: 64) { x, y in
            hypot(Double(x - 20), Double(y - 32)) <= 2.5 ? Self.gray(0.05) : Self.gray(0.70)
        }
        let opacities: [Double] = [0.03, 0.10, 0.50, 1.0]
        var values: [Float] = []
        for opacity in opacities {
            let stroke = try RetouchStroke(
                tool: .heal,
                points: [RetouchPoint(x: 20.5 / 64.0, y: 32.5 / 64.0)],
                radius: 5.0 / 64.0,
                hardness: 0.9,
                opacity: opacity,
                sourceOffset: CGPoint(x: 26.0 / 64.0, y: 0)
            )
            let out = engine.retouched(source, spots: [], operations: [.stroke(stroke)])
            let v = pixel(out, x: 20, y: 32).x
            let expected = Float(0.05 + opacity * (0.70 - 0.05))
            #expect(abs(v - expected) < 0.03,
                    "Low-opacity heal (\(opacity)) expected ~\(expected) without blemish bleed, got \(v)")
            values.append(v)
        }
        // Strictly monotonically increasing with opacity.
        for i in 1..<values.count {
            #expect(values[i] > values[i - 1])
        }
    }

    @Test(.fastTest) func pointerReducerTransitionsAlignedOutOfFrameAndExactDonorClick() throws {
        // 1. Clone picks donor -> switch to Spot Heal: stale donor must NOT hijack Spot Heal.
        var state = RetouchPointerState(config: RetouchBrushConfiguration(tool: .clone))
        let pick = RetouchPointerReducer.reduce(
            state: &state,
            event: .mouseDown(point: CGPoint(x: 0.8, y: 0.5), button: .left, modifiers: .option)
        )
        #expect(pick == .pickedDonor(CGPoint(x: 0.8, y: 0.5)))

        // Exact donor coordinate click yields .sameAsDonorPrompt (not .missingDonorPrompt).
        let sameClick = RetouchPointerReducer.reduce(
            state: &state,
            event: .mouseDown(point: CGPoint(x: 0.8, y: 0.5), button: .left)
        )
        #expect(sameClick == .sameAsDonorPrompt)
        #expect(!state.needsDonorPrompt)

        // Aligned stroke 1 locks offset = (+0.3, 0).
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.5, y: 0.5), button: .left)) == .updatedDraft)
        let commit1 = RetouchPointerReducer.reduce(state: &state, event: .mouseUp(point: CGPoint(x: 0.52, y: 0.5)))
        guard case .committed(.stroke) = commit1 else {
            Issue.record("Expected stroke 1 to commit, got \(commit1)")
            return
        }

        // Aligned stroke 2 starts near right edge (0.85, 0.5) so effective sourceOrigin = (1.15, 0.5) is out of frame;
        // must still commit cleanly and render via .clampedToExtent() without vanishing!
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.85, y: 0.5), button: .left)) == .updatedDraft)
        let commit2 = RetouchPointerReducer.reduce(state: &state, event: .mouseUp(point: CGPoint(x: 0.87, y: 0.5)))
        if case .committed(.stroke(let edgeStroke)) = commit2 {
            #expect(edgeStroke.sourceOrigin?.x ?? 0 > 1.0)
            let img = makeImage(width: 64, height: 64) { x, _ in Self.gray(x > 50 ? 0.85 : 0.25) }
            let rendered = engine.retouched(img, spots: [], operations: [.stroke(edgeStroke)])
            #expect(pixel(rendered, x: 54, y: 32).x > 0.75)
        } else {
            Issue.record("Expected aligned edge stroke to commit, got \(commit2)")
        }

        // Switch to Spot Heal: synchronizedDonorPoint is nil, Option-click / Right-click return .none,
        // and painting commits with sourceOffset == nil (never hijacked by Clone's stale donorOrigin).
        state.config.tool = .spotHeal
        #expect(state.synchronizedDonorPoint() == nil)
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.2, y: 0.2), button: .right)) == .none)
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.3, y: 0.3), button: .left)) == .updatedDraft)
        let spotCommit = RetouchPointerReducer.reduce(state: &state, event: .mouseUp(point: CGPoint(x: 0.32, y: 0.3)))
        if case .committed(.stroke(let spotStroke)) = spotCommit {
            #expect(spotStroke.tool == .spotHeal && spotStroke.sourceOffset == nil && spotStroke.sourceOrigin == nil)
        } else {
            Issue.record("Expected spot heal stroke to commit, got \(spotCommit)")
        }

        // Patch also ignores manual donor picks.
        state.config.tool = .patch
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.2, y: 0.2), button: .right)) == .none)
    }

    @Test(.fastTest) func bakeCacheInvalidatesOnInputProfileAndVideoTimestampAndAvoidsDoubleSpots() throws {
        let sourceA = makeImage(width: 64, height: 64) { _, _ in Self.gray(0.30) }
        let sourceB = makeImage(width: 64, height: 64) { _, _ in Self.gray(0.60) }
        let untimedOp = RetouchOperation.stroke(try RetouchStroke(
            tool: .dodge, points: [RetouchPoint(x: 0.25, y: 0.5)], radius: 0.10, hardness: 1.0, strength: 0.5
        ))
        let cache = RetouchBakeCache(capacity: 8)

        // Different timestamps with non-timed ops must NOT collide in cache.
        let t1 = cache.bakedImage(source: sourceA, sourceFingerprint: "clip#1#display", spots: [],
                                  operations: [untimedOp], at: 0.10, engine: engine)
        let t2 = cache.bakedImage(source: sourceB, sourceFingerprint: "clip#1#display", spots: [],
                                  operations: [untimedOp], at: 0.50, engine: engine)
        #expect(cache.missCount == 2 && cache.hitCount == 0)
        #expect(pixel(t2, x: 48, y: 32).x > pixel(t1, x: 48, y: 32).x + 0.20)

        // Different input profile in fingerprint must NOT collide.
        _ = cache.bakedImage(source: sourceA, sourceFingerprint: "clip#1#slog3", spots: [],
                             operations: [untimedOp], at: 0.10, engine: engine)
        #expect(cache.missCount == 3)

        // renderWithActiveOperation passes spots for avoiding without double-applying them.
        let semi = makeImage(width: 64, height: 64) { x, _ in
            let v: Float = x >= 40 ? 0.8 : 0.3
            return SIMD4(v * 0.5, v * 0.5, v * 0.5, 0.5)
        }
        let spot = try RetouchSpot(mode: .clone, center: CGPoint(x: 0.25, y: 0.5), radius: 0.06,
                                   sourceOffset: CGPoint(x: 0.5, y: 0))
        let active = RetouchOperation.stroke(try RetouchStroke(
            tool: .burn, points: [RetouchPoint(x: 0.75, y: 0.25)], radius: 0.06, hardness: 1.0, strength: 0.4
        ))
        let viaCache = cache.renderWithActiveOperation(
            source: semi, sourceFingerprint: "semi#1", spots: [spot],
            completedOperations: [], activeOperation: active, engine: engine
        )
        let viaDirect = engine.retouched(semi, spots: [spot], operations: [active])
        #expect(abs(pixel(viaCache, x: 16, y: 32).w - 0.5) < 1e-3)
        #expect(abs(pixel(viaCache, x: 16, y: 32).x - pixel(viaDirect, x: 16, y: 32).x) < 0.02)
    }

    @Test(.fastTest) func portableRecipeRetouchReplacesBothFieldsAppliesPubliclyOnStillsAndDropsTimedOpsOnStills() throws {
        let oldSpot = try RetouchSpot(mode: .clone, center: CGPoint(x: 0.3, y: 0.3), radius: 0.04,
                                      sourceOffset: CGPoint(x: 0.2, y: 0))
        let newSpot = try RetouchSpot(mode: .heal, center: CGPoint(x: 0.6, y: 0.6), radius: 0.04,
                                      sourceOffset: CGPoint(x: -0.2, y: 0))
        let oldStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .dodge, points: [RetouchPoint(x: 0.2, y: 0.2)], radius: 0.04, strength: 0.4
        ))
        let newStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .burn, points: [RetouchPoint(x: 0.5, y: 0.5)], radius: 0.04, strength: 0.5
        ))
        let timedStroke = RetouchOperation.stroke(try RetouchStroke(
            tool: .dodge, points: [RetouchPoint(x: 0.7, y: 0.7)], radius: 0.04, strength: 0.5, start: 0.5, end: 1.5
        ))

        var target = Grade()
        target.retouch = [oldSpot]
        target.retouchOperations = [oldStroke]

        // 1. Ops-only recipe replaces target's existing legacy spots with [] and updates operations.
        var opsSource = Grade()
        opsSource.retouchOperations = [newStroke]
        let opsRecipe = try PortableEditRecipe(name: "Ops Only", grade: opsSource, groups: [.retouch])
        let appliedOps = try opsRecipe.prepared(groups: [.retouch], availableStyles: [:]).applying(to: target, isVideo: false)
        #expect(appliedOps.retouch.isEmpty)
        #expect(appliedOps.retouchOperations == [newStroke])

        // 2. Spots-only recipe replaces target's existing operations with [] and updates spots on both stills and video.
        var spotsSource = Grade()
        spotsSource.retouch = [newSpot]
        let spotsRecipe = try PortableEditRecipe(name: "Spots Only", grade: spotsSource, groups: [.retouch])
        let preparedSpots = try spotsRecipe.prepared(groups: [.retouch], availableStyles: [:])
        #expect(preparedSpots.applicableGroups(isVideo: false) == [.retouch])
        #expect(preparedSpots.applicableGroups(isVideo: true) == [.retouch])
        let appliedSpots = preparedSpots.applying(to: target, isVideo: false)
        #expect(appliedSpots.retouch == [newSpot])
        #expect(appliedSpots.retouchOperations.isEmpty)
        let appliedSpotsVideo = preparedSpots.applying(to: target, isVideo: true)
        #expect(appliedSpotsVideo.retouch == [newSpot])
        #expect(appliedSpotsVideo.retouchOperations.isEmpty)

        // 3. Public Prepared.applying(to:) (without isVideo:) preserves still spots instead of dropping them.
        let publicApplied = try spotsRecipe.applying(to: Grade(), groups: [.retouch], availableStyles: [:])
        #expect(publicApplied.retouch == [newSpot])

        // 4. Timed video spots and operations are dropped when applying .retouch onto a still (isVideo: false), kept on video.
        let timedSpot = try RetouchSpot(mode: .clone, center: CGPoint(x: 0.45, y: 0.45), radius: 0.03,
                                        sourceOffset: CGPoint(x: 0.15, y: 0), start: 0.5, end: 1.5)
        var mixedSource = Grade()
        mixedSource.retouch = [newSpot, timedSpot]
        mixedSource.retouchOperations = [newStroke, timedStroke]
        let mixedRecipe = try PortableEditRecipe(name: "Timed", grade: mixedSource, groups: [.retouch])
        #expect(mixedRecipe.version == 9)
        let roundTrippedMixed = try JSONDecoder().decode(PortableEditRecipe.self,
                                                         from: JSONEncoder().encode(mixedRecipe))
        let preparedMixed = try roundTrippedMixed.prepared(groups: [.retouch], availableStyles: [:])
        #expect(preparedMixed.applicableGroups(isVideo: false) == [.retouch])
        #expect(preparedMixed.applicableGroups(isVideo: true) == [.retouch])
        let onStill = preparedMixed.applying(to: Grade(), isVideo: false)
        let onVideo = preparedMixed.applying(to: Grade(), isVideo: true)
        #expect(onStill.retouch == [newSpot])
        #expect(onVideo.retouch == [newSpot, timedSpot])
        #expect(onStill.retouchOperations == [newStroke])
        #expect(onVideo.retouchOperations == [newStroke, timedStroke])

        // 5. Newly added Retouch shortcuts migrate cleanly when existing custom profiles conflict.
        for action in [ShortcutAction.toggleRetouchAligned, .retouchFindDust, .nextRetouchTool] {
            guard let chord = action.defaults.first else { continue }
            var profile = ShortcutProfile()
            profile.set(chord, for: .resetGeometry)
            let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(profile))
            #expect(migrated.validationProblems().isEmpty)
            #expect(migrated.bindings(for: .resetGeometry) == [chord])
            #expect(migrated.bindings(for: action).isEmpty)
        }
    }

    // MARK: - Helpers

    private static func gray(_ value: Float) -> SIMD4<Float> {
        SIMD4(value, value, value, 1)
    }

    private func makeImage(width: Int, height: Int, origin: CGPoint = .zero,
                           colorSpace: CGColorSpace = RetouchBrushesTests.colorSpace,
                           color: (Int, Int) -> SIMD4<Float>) -> CIImage {
        let pixels = (0..<height).reversed().flatMap { y in (0..<width).map { x in color(x, y) } }
        return CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: colorSpace)
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    private func pixel(_ image: CIImage, x: Int, y: Int) -> SIMD4<Float> {
        var out = SIMD4<Float>.zero
        let bounds = CGRect(x: image.extent.minX + CGFloat(x), y: image.extent.minY + CGFloat(y), width: 1, height: 1)
        withUnsafeMutableBytes(of: &out) { buf in
            engine.context.render(image, toBitmap: buf.baseAddress!, rowBytes: 16, bounds: bounds,
                                  format: .RGBAf, colorSpace: nil)
        }
        return out
    }

    private func renderRGBA8(_ image: CIImage, context: CIContext) -> [UInt8] {
        let w = Int(image.extent.width)
        let h = Int(image.extent.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buf in
            context.render(image, toBitmap: buf.baseAddress!, rowBytes: w * 4,
                           bounds: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        return bytes
    }

    private func writeSyntheticVideo(to url: URL, width: Int, height: Int, fps: Int32, frameCount: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
            let buffer = try #require(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        let off = y * rowBytes + x * 4
                        ptr[off] = 110     // B
                        ptr[off + 1] = 110 // G
                        ptr[off + 2] = 110 // R
                        ptr[off + 3] = 255 // A
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }

        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
