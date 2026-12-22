import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
import simd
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

    @Test(.fastTest) func cloneRoundsTheDonorAndFeathersWithoutChangingAlphaOrOutsidePixels() throws {
        let source = makeImage(width: 64, height: 36, origin: CGPoint(x: 11, y: -7)) { x, y in
            let alpha: Float = x < 26 ? 0.5 : 1
            return SIMD4(Float(x) / 64 * alpha, Float(y) / 64 * alpha, 0.25 * alpha, alpha)
        }
        let spot = try spot(x: 18.5, y: 9.5, radius: 4,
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

        // The same spot on a picture of twice the size copies the same part of it.
        var readings: [[Float]] = []
        for scale in [1, 2] {
            let ramp = makeImage(width: 64 * scale, height: 36 * scale, origin: CGPoint(x: -5, y: 13)) { x, y in
                Self.gray(Float(x / scale + y / scale) / 128)
            }
            let copy = try self.spot(x: 18.5, y: 21.5, radius: 4, dx: 20, dy: -5)
            try engine.validateRetouchDonor(copy, in: ramp)
            let copied = engine.retouched(ramp, spots: [copy])
            readings.append([16, 18, 24].map { pixel(copied, x: $0 * scale, y: 21 * scale).x })
        }
        let copiedLevels: [Float] = [52 / 128, 54 / 128, 45 / 128]
        #expect(readings == [copiedLevels, copiedLevels])

        // Where spots overlap the later one wins, and each copies the picture as it was before any of them.
        let holes = makeImage(width: 64, height: 36) { x, y in
            x == 32 && y == 18 || x == 46 && y == 22 ? .zero : Self.gray(Float(x) / 64)
        }
        let overlapping = engine.retouched(holes, spots: [try self.spot(x: 18.5, y: 9.5, radius: 4, dx: 20),
                                                          try self.spot(x: 24.5, y: 9.5, radius: 4, dx: -6)])
        let overlappingLevels: [Float] = [38 / 64, 15 / 64, 18 / 64]
        #expect([18, 21, 24].map { pixel(overlapping, x: $0, y: 9).x } == overlappingLevels)

        // A spot whose source is see-through, off the picture or too small to copy is refused and changes nothing.
        // Pixels in the corners of the square around the source do not count.
        let safe = try self.spot(x: 0.5, y: 18.5, radius: 4, dx: 42)
        try engine.validateRetouchDonor(safe, in: holes)
        #expect(pixel(engine.retouched(holes, spots: [safe]), x: 0, y: 18).x == Float(42) / 64)
        var broken = safe
        broken.feather = .infinity
        let refused = [("see-through", try self.spot(x: 0.5, y: 18.5, radius: 4, dx: 32)),
                       ("outside", try self.spot(x: 0.5, y: 18.5, radius: 4, dx: 62)),
                       ("too small", try self.spot(x: 0.5, y: 18.5, radius: 0.3, dx: 42)), ("broken", broken)]
        for (name, spot) in refused {
            #expect(throws: LuttyError.self, "\(name)") { try engine.validateRetouchDonor(spot, in: holes) }
            #expect(values(engine.retouched(holes, spots: [spot]), in: holes.extent) == values(holes, in: holes.extent), "\(name)")
        }
    }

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

        // Heal spots do the same: on a slope they give back the slope, and the source stays as it was.
        let slope = makeImage(width: 64, height: 64) { x, y in Self.gray(x == 18 && y == 36 ? 0.03125 : 0.25 + Float(x + y) / 256) }
        let slopeHealed = engine.retouched(slope, spots: [try spot(mode: .heal, x: 18.5, y: 36.5, radius: 4, dx: 24, height: 64)])
        #expect(abs(pixel(slopeHealed, x: 18, y: 36).x - (0.25 + 54 / 256)) < 0.002)
        #expect(pixel(slopeHealed, x: 42, y: 36) == pixel(slope, x: 42, y: 36))
        // Tone and detail add up, also above white.
        let bright = makeImage(width: 64, height: 36) { x, y in
            x == 45 && y == 19 ? SIMD4(1.125, 1, 0.75, 1) : x >= 32 ? SIMD4(0.5, 0.5, 0.5, 1) : SIMD4(1.5, 1.25, 0.75, 1)
        }
        let brightHealed = engine.retouched(bright, spots: [try spot(mode: .heal, x: 18.5, y: 19.5, radius: 4, dx: 27)])
        #expect(pixel(brightHealed, x: 18, y: 19) == SIMD4(2.125, 1.75, 1, 1))
        #expect(pixel(brightHealed, x: 19, y: 19) == SIMD4(1.5, 1.25, 0.75, 1))

        // Heal at a low opacity removes that share of the blemish. The blemish never leaks into the repair.
        let blemish = makeImage(width: 64, height: 64) { x, y in
            Self.gray(hypot(Double(x - 20), Double(y - 32)) <= 2.5 ? 0.05 : 0.70)
        }
        for opacity in [0.03, 0.10, 0.50, 1.0] {
            let stroke = try RetouchStroke(tool: .heal, points: [RetouchPoint(x: 20.5 / 64, y: 32.5 / 64)], radius: 5.0 / 64,
                                           hardness: 0.9, opacity: opacity, sourceOffset: CGPoint(x: 26.0 / 64, y: 0))
            let value = pixel(engine.retouched(blemish, spots: [], operations: [.stroke(stroke)]), x: 20, y: 32).x
            #expect(abs(value - Float(0.05 + opacity * 0.65)) < 0.03, "Opacity \(opacity): \(value)")
        }

        // The source of a clone can be enlarged, turned and mirrored.
        for (name, transform, destination, donor) in [
            ("twice the size", RetouchSourceTransform(scale: 2), CGPoint(x: 30, y: 20), CGPoint(x: 55, y: 20)),
            ("turned", RetouchSourceTransform(rotationDegrees: 90), CGPoint(x: 20, y: 30), CGPoint(x: 60, y: 20)),
            ("mirrored", RetouchSourceTransform(flipHorizontal: true), CGPoint(x: 24, y: 20), CGPoint(x: 46, y: 20)),
        ] {
            let point = transform.donorPixel(for: destination, destinationOrigin: CGPoint(x: 20, y: 20), donorOrigin: CGPoint(x: 50, y: 20))
            #expect(hypot(point.x - donor.x, point.y - donor.y) < 1e-6, "\(name): \(point)")
        }
        let edge = makeImage(width: 64, height: 36) { x, _ in Self.gray(x >= 48 ? 0.85 : 0.25) }
        let mirrored = engine.retouched(edge, spots: [], operations: [.stroke(try RetouchStroke(
            tool: .clone, points: [RetouchPoint(x: 16.5 / 64, y: 18.5 / 36)], radius: 6.0 / 64, hardness: 1,
            sourceOffset: CGPoint(x: 0.5, y: 0), flipHorizontal: true
        ))])
        #expect(pixel(mirrored, x: 13, y: 18).x > 0.75 && pixel(mirrored, x: 19, y: 18).x < 0.35)

        // A patch repairs the damage whether it is drawn around the damage or around the clean part.
        let damaged = makeImage(width: 64, height: 64) { x, y in
            Self.gray((12...22).contains(x) && (24...34).contains(y) ? 0.05 : 0.50)
        }
        let outline = [(11.0, 23.0), (23, 23), (23, 35), (11, 35)].map { CGPoint(x: $0.0 / 64, y: $0.1 / 64) }
        for patch in [
            try RetouchPatch(contour: outline, sourceOffset: CGPoint(x: 0.4, y: 0), mode: .sourceToDestination, feather: 0.1),
            try RetouchPatch(contour: outline.map { CGPoint(x: $0.x + 0.4, y: $0.y) }, sourceOffset: CGPoint(x: -0.4, y: 0),
                             mode: .destinationToSource, feather: 0.1),
        ] {
            let patched = engine.retouched(damaged, spots: [], operations: [.patch(patch)])
            #expect(abs(pixel(patched, x: 17, y: 29).x - 0.50) < 0.04, "\(patch.mode)")
        }
    }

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

        // Dodge and burn change the tones they are set to and leave the others alone.
        let bands = makeImage(width: 64, height: 64) { _, y in Self.gray(y < 20 ? 0.10 : y < 44 ? 0.50 : 0.85) }
        for (tool, range, changes) in [
            (RetouchToolKind.dodge, RetouchToneRange.shadows, { $0.dark > 0.25 && abs($0.light - 0.85) < 0.01 }),
            (.dodge, .highlights, { abs($0.dark - 0.10) < 0.01 && $0.light > 0.88 && $0.light <= 1 }),
            (.burn, .shadows, { $0.dark >= 0 && $0.dark < 0.08 }),
            (.burn, .highlights, { abs($0.dark - 0.10) < 0.01 && $0.light < 0.65 }),
        ] as [(RetouchToolKind, RetouchToneRange, ((dark: Float, light: Float)) -> Bool)] {
            let stroke = try RetouchStroke(tool: tool, points: [0.15, 0.5, 0.85].map { RetouchPoint(x: 0.5, y: $0) }, radius: 0.12,
                                           hardness: 1, toneRange: range, strength: 0.9)
            let result = engine.retouched(bands, spots: [], operations: [.stroke(stroke)])
            let read = (dark: pixel(result, x: 32, y: 10).x, light: pixel(result, x: 32, y: 54).x)
            #expect(changes(read), "\(tool) \(range): \(read)")
        }
    }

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

        try await ProductionExport.run(source: sourceURL, grade: grade, destination: exportURL, preset: "custom", aspect: "keep",
                                       includeLocation: false, settings: ["format": "png"])
        let exportedReloaded = try standardEngine.openStill(exportURL)

        let viewerBytes = renderRGBA8(viewerRendered, context: standardEngine.context)
        let exportBytes = renderRGBA8(exportedReloaded, context: standardEngine.context)
        #expect(viewerBytes.count == exportBytes.count)
        var maxDiff = 0
        for (a, b) in zip(viewerBytes, exportBytes) {
            maxDiff = max(maxDiff, abs(Int(a) - Int(b)))
        }
        #expect(maxDiff <= 2, "Still viewer and exported PNG diverged by \(maxDiff)/255")
        let blemish = ((63 - 32) * 64 + 16) * 4
        #expect(exportBytes[blemish] > 60, "The blemish is still there")
    }

    @Test(.tags(.media), .mediaTest) func stabilisedVideoTimedRetouchPreviewAndExportParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lutty-retouch-vid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clipURL = dir.appendingPathComponent("clip.mp4")
        let exportURL = dir.appendingPathComponent("out.mp4")
        try await writeTestVideo(to: clipURL, width: 64, height: 36, frameRate: FrameRate(numerator: 10, denominator: 1), frameCount: 8,
                                 colorForFrame: { _ in (110, 110, 110) })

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

        // Strokes and spots show from their first moment until just before their last. The saved picture for a moment
        // is a different one only while they show.
        let dotted = makeImage(width: 64, height: 36) { x, y in Self.gray(x == 12 && y == 18 ? 0.03 : 0.35) }
        var dot = try spot(mode: .heal, x: 12.5, y: 18.5, radius: 4, dx: 40)
        dot.start = 0.2
        dot.end = 0.6
        for (time, shows) in [(nil, false), (0.1, false), (0.2, true), (0.4, true), (0.6, false), (0.7, false)] as [(Double?, Bool)] {
            let result = engine.retouched(dotted, spots: [dot], operations: grade.retouchOperations, at: time)
            #expect((pixel(result, x: 12, y: 18).x > 0.3) == shows, "Spot at \(String(describing: time))")
            #expect((pixel(result, x: 32, y: 18).x > 0.45) == shows, "Stroke at \(String(describing: time))")
            let keys = [[], [dot]].map {
                RetouchBakeCache.Key(sourceFingerprint: "clip", extent: dotted.extent, spots: $0, operations: [], time: time, isOpaque: true)
            }
            #expect((try #require(keys[0]) != #require(keys[1])) == shows, "Key at \(String(describing: time))")
        }
    }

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

        // A see-through source never paints black onto an opaque picture.
        let halfEmpty = makeImage(width: 64, height: 64) { x, _ in x < 32 ? SIMD4(0.5, 0.6, 0.7, 1) : .zero }
        for op in ops where op.tool == .clone || op.tool == .heal || op.tool == .patch {
            let p = pixel(engine.retouched(halfEmpty, spots: [], operations: [op]), x: 20, y: 32)
            #expect(simd_reduce_max(simd_abs(p - SIMD4(0.5, 0.6, 0.7, 1))) < 0.01, "\(op.tool.title) painted \(p)")
        }

        // Dodge and burn keep highlights above white and colours outside sRGB, which have a channel below zero.
        let extended = makeImage(width: 64, height: 36) { x, _ in x < 32 ? SIMD4(2.5, 2.5, 2.5, 1) : SIMD4(0.40, -0.12, 0.15, 1) }
        for protect in [false, true] {
            func brushed(_ tool: RetouchToolKind, x: Double, _ range: RetouchToneRange, _ strength: Double) throws -> SIMD4<Float> {
                let stroke = try RetouchStroke(tool: tool, points: [RetouchPoint(x: (x + 0.5) / 64, y: 18.5 / 36)], radius: 0.12,
                                               hardness: 1, toneRange: range, strength: strength, protectTones: protect)
                return pixel(engine.retouched(extended, spots: [], operations: [.stroke(stroke)]), x: Int(x), y: 18)
            }
            let burned = try brushed(.burn, x: 16, .highlights, 0.8).x
            #expect(burned > 0.2 && burned < 2.3, "Burned to \(burned), protecting tones: \(protect)")
            #expect(try brushed(.dodge, x: 16, .highlights, 0.8).x > 2.6, "Protecting tones: \(protect)")
            #expect(try brushed(.burn, x: 48, .midtones, 0.7).y < -0.02, "Protecting tones: \(protect)")
            #expect(try brushed(.dodge, x: 48, .midtones, 0.25).y < -0.02, "Protecting tones: \(protect)")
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

        // Drawing around an area and then dragging it makes one patch.
        #expect(RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.2, y: 0.2), button: .left)) == .updatedDraft)
        _ = RetouchPointerReducer.reduce(state: &state, event: .mouseDragged(point: CGPoint(x: 0.35, y: 0.2)))
        _ = RetouchPointerReducer.reduce(state: &state, event: .mouseDragged(point: CGPoint(x: 0.35, y: 0.35)))
        _ = RetouchPointerReducer.reduce(state: &state, event: .mouseUp(point: CGPoint(x: 0.2, y: 0.35)))
        #expect(state.activePatchContour?.count == 4)
        _ = RetouchPointerReducer.reduce(state: &state, event: .mouseDown(point: CGPoint(x: 0.28, y: 0.28), button: .left))
        _ = RetouchPointerReducer.reduce(state: &state, event: .mouseDragged(point: CGPoint(x: 0.58, y: 0.28)))
        guard case .committed(.patch(let patch)) = RetouchPointerReducer.reduce(
            state: &state, event: .mouseUp(point: CGPoint(x: 0.58, y: 0.28))
        ) else {
            Issue.record("The patch was not kept")
            return
        }
        #expect(patch.contour.count == 4)
        #expect(abs(patch.sourceOffset.x - 0.30) < 1e-6)

        // Without a source there is a prompt. A right-click sets one, and a drag then makes a single stroke.
        var heal = RetouchPointerState(config: RetouchBrushConfiguration(tool: .heal, radius: 0.03))
        #expect(RetouchPointerReducer.reduce(state: &heal, event: .mouseDown(point: CGPoint(x: 0.5, y: 0.5), button: .left)) == .missingDonorPrompt)
        #expect(heal.needsDonorPrompt && heal.activeStroke == nil)
        #expect(RetouchPointerReducer.reduce(state: &heal, event: .mouseDown(point: CGPoint(x: 0.25, y: 0.35), button: .right))
                == .pickedDonor(CGPoint(x: 0.25, y: 0.35)))
        #expect(RetouchPointerReducer.reduce(state: &heal, event: .mouseDown(point: CGPoint(x: 0.5, y: 0.5), button: .left)) == .updatedDraft)
        #expect(RetouchPointerReducer.reduce(state: &heal, event: .mouseDragged(point: CGPoint(x: 0.55, y: 0.52))) == .updatedDraft)
        let donor = try #require(heal.synchronizedDonorPoint())
        #expect(hypot(donor.x - 0.30, donor.y - 0.37) < 1e-6)
        guard case .committed(.stroke(let drawn)) = RetouchPointerReducer.reduce(
            state: &heal, event: .mouseUp(point: CGPoint(x: 0.60, y: 0.54))
        ) else {
            Issue.record("The stroke was not kept")
            return
        }
        #expect(drawn.tool == .heal && drawn.points.count == 3)

        // Aligned strokes keep their distance to the source. Others start from the source again each time.
        for (isAligned, secondOrigin) in [(true, CGPoint(x: 0.2, y: 0.4)), (false, CGPoint(x: 0.2, y: 0.2))] {
            var sampling = RetouchAlignedSampling(aligned: isAligned)
            sampling.pickDonor(CGPoint(x: 0.2, y: 0.2))
            let first = sampling.beginStroke(at: CGPoint(x: 0.5, y: 0.5))
            let second = sampling.beginStroke(at: CGPoint(x: 0.5, y: 0.7))
            let origins = [try #require(first).sourceOrigin, try #require(second).sourceOrigin]
            #expect(hypot(origins[0].x - 0.2, origins[0].y - 0.2) < 1e-9, "Aligned: \(isAligned)")
            #expect(hypot(origins[1].x - secondOrigin.x, origins[1].y - secondOrigin.y) < 1e-9, "Aligned: \(isAligned)")
        }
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

        // The same picture again is not drawn twice, until its file changes.
        _ = cache.bakedImage(source: sourceA, sourceFingerprint: "clip#1#display", spots: [],
                             operations: [untimedOp], at: 0.10, engine: engine)
        #expect(cache.missCount == 2 && cache.hitCount == 1)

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
        cache.invalidate(sourceFingerprint: "semi#1")
        cache.invalidate(sourceFingerprint: "clip#1#display")
        cache.invalidate(sourceFingerprint: "clip#1#slog3")
        #expect(cache.entryCount == 0)

        // A heal stroke repairs the speck from the first frame that is drawn under the pointer, and stays the same after it.
        let speck = makeImage(width: 64, height: 64) { x, y in
            Self.gray(hypot(Double(x - 18), Double(y - 32)) <= 1.5 ? 0.05 : 0.5)
        }
        let heal = RetouchOperation.stroke(try RetouchStroke(tool: .spotHeal, points: [RetouchPoint(x: 18.5 / 64, y: 32.5 / 64)],
                                                             radius: 4.0 / 64, hardness: 0.7))
        let row = CGRect(x: 12, y: 32, width: 13, height: 1)
        let frames = (0..<2).map { _ in
            values(cache.renderWithActiveOperation(source: speck, sourceFingerprint: "speck", spots: [], completedOperations: [],
                                                   activeOperation: heal, engine: engine), in: row)
        }
        let committed = values(engine.retouched(speck, spots: [], operations: [heal]), in: row)
        #expect(frames[0] == frames[1])
        #expect(zip(frames[0], committed).allSatisfy { abs($0.x - $1.x) < 0.01 })
        #expect(abs(frames[0][6].x - 0.5) < 0.06)

        // The shape of a stroke is drawn again only when something it depends on changes.
        let masks = RetouchMaskCache(byteLimit: 1 << 20)
        var builds = 0
        func look(flow: Double = 1, radius: Double = 0.1, extent: CGRect = CGRect(x: 0, y: 0, width: 64, height: 64)) {
            _ = masks.mask(for: .stroke(points: [RetouchPoint(x: 0.5, y: 0.5)], radius: radius, spacing: 0.15, hardness: 0.6,
                                        flow: flow, extent: .init(extent))) {
                builds += 1
                return RetouchMask(image: CIImage(color: .white), dirtyRect: extent, bytes: 64)
            }
        }
        look()
        look()
        #expect(builds == 1)
        look(flow: 0.5)
        look(radius: 0.2)
        look(extent: CGRect(x: 1, y: 0, width: 64, height: 64))
        look()
        #expect(builds == 4)
    }

    @Test(.fastTest) func historyKeepsIndependentPictureAdjustmentsAndInvalidatesAuto() throws {
        let asset = URL(fileURLWithPath: "/photos/example.png")
        var before = Grade()
        before.autoMode = .auto
        before.autoAdjustment = .init(mode: .auto, scope: .still, sampleCount: 1)
        var after = before
        after.retouch = [try spot(x: 22.4, y: 18, radius: 3.2, dx: 22.4)]
        #expect(after.autoAdjustment == nil)
        let change = EditHistoryChange(media: asset, before: before, after: after)
        #expect(change.inferredScope == .picture)
        #expect(change.inferredLabel == "Add Retouch Spot")
        var history = EditHistory()
        history.record([change], label: change.inferredLabel, scope: .picture)
        var adjusted = after
        adjusted.picture.warmth = 0.25
        let undo = try #require(history.perform(.undo, current: { _ in adjusted }) { _ in .unmarked })
        let restored = try #require(undo.grades[asset])
        #expect(restored.retouch.isEmpty)
        #expect(restored.picture == adjusted.picture)
        let redo = try #require(history.perform(.redo, current: { _ in restored }) { _ in .unmarked })
        #expect(redo.grades[asset]?.retouch == after.retouch)

        // Moving a spot, resizing it and moving a stroke are each one step back.
        let stroke = try RetouchStroke(tool: .spotHeal, points: [RetouchPoint(x: 0.3, y: 0.4)], radius: 0.02,
                                       sourceOrigin: CGPoint(x: 0.45, y: 0.4))
        var steps = [after]
        steps[0].retouchOperations = [.stroke(stroke)]
        var movedStroke = stroke
        movedStroke.points = [RetouchPoint(x: 0.55, y: 0.6)]
        for change in [{ $0.retouch[0].center = CGPoint(x: 0.52, y: 0.58) }, { $0.retouch[0].radius = 0.06 },
                       { $0.retouchOperations = [.stroke(movedStroke)] }] as [(inout Grade) -> Void] {
            var next = steps[steps.count - 1]
            change(&next)
            history.record([EditHistoryChange(media: asset, before: steps[steps.count - 1], after: next)], label: "Edit", scope: .picture)
            steps.append(next)
        }
        for index in steps.indices.dropLast().reversed() {
            let undone = try #require(history.perform(.undo, current: { _ in steps[index + 1] }) { _ in .unmarked }?.grades[asset])
            #expect(undone.retouch == steps[index].retouch, "Step \(index)")
            #expect(undone.retouchOperations == steps[index].retouchOperations, "Step \(index)")
        }

        // A mask that has been worked out since the edit is not an edit, so it does not stand in the way of undoing.
        var plain = Grade()
        plain.styleLayers = [StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 1)]
        var masked = plain
        let subject = SmartMaskConfig(kind: .subject)
        SmartMaskEditing.apply(subject, to: &masked.styleLayers[0])
        history.record([EditHistoryChange(media: asset, before: plain, after: masked)], label: "Mask Subject", scope: .styles)
        var live = masked
        let found = try SmartMatteResult.empty(width: 8, height: 8)
        live.smartMattes.insert(SmartMatte(key: "found", image: found.image, instanceCount: 1, coverage: 0.5), for: subject.identity)
        let unmasked = try #require(history.perform(.undo, scope: .styles, current: { _ in live }) { _ in .unmarked }?.grades[asset])
        #expect(unmasked.styleLayers[0].mask == .whole)
        #expect(unmasked.styleLayers[0].smartMask == nil)
    }

    // MARK: - Helpers

    private func spot(mode: RetouchSpot.Mode = .clone, x: Double, y: Double, radius: Double, dx: Double, dy: Double = 0,
                      feather: Double = 0, opacity: Double = 1, height: Double = 36) throws -> RetouchSpot {
        try RetouchSpot(mode: mode, center: CGPoint(x: x / 64, y: y / height), radius: radius / 64, feather: feather,
                        opacity: opacity, sourceOffset: CGPoint(x: dx / 64, y: dy / height))
    }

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
        values(image, in: CGRect(x: image.extent.minX + CGFloat(x), y: image.extent.minY + CGFloat(y), width: 1, height: 1))[0]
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
}
