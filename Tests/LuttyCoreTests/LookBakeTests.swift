import Foundation
import simd
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct LookBakeTests {
    /// Tolerances in 8-bit steps over scene colours from three stops under to three over, set from the measured errors
    /// with room for another GPU.
    @Test func aBakedLookMatchesTheRenderer() throws {
        let engine = GradeEngine()
        // The larger table is slow to make, so it's checked with the grades that are hardest to hold.
        let hardest = ["Punchy", "Teal Amber", "Adjusted"]
        for sample in Self.grades {
            for size in hardest.contains(sample.name) ? LookBake.Size.allCases : [.points17] {
                let options = LookBake.Options(input: sample.input, size: size)
                let look = try LookBake.bake(sample.grade, name: sample.name, options: options, engine: engine)
                let errors = try Self.errors(of: look, against: sample.grade, options: options, engine: engine,
                                             codes: Self.sceneCodes(sample.input))
                // Measured at worst: mean 1.71 and 99% 7.9 with 33 points, 4.94 and 21.7 with 17.
                let limit: (mean: Float, high: Float) = size == .points33 ? (2.2, 10) : (6.5, 28)
                #expect(errors.mean < limit.mean, "\(sample.name) \(size): \(errors)")
                #expect(errors.p99 < limit.high, "\(sample.name) \(size): \(errors)")
                // Greys, where an error shows as a colour cast: 2.1 at worst with 33 points, 3.8 with 17.
                let greys = try Self.errors(of: look, against: sample.grade, options: options, engine: engine,
                                            codes: Self.greyCodes)
                #expect(greys.high < (size == .points33 ? 3 : 5), "\(sample.name) \(size) greys: \(greys)")
            }
        }

        // On the grid itself there's nothing to interpolate, so an entry in the wrong place shows.
        var warm = Grade()
        warm.picture.warmth = 0.3
        let look = try LookBake.bake(warm, name: "Order", options: .init(size: .points17), engine: engine)
        #expect(look.omissions == [])
        let points = [SIMD3<Float>(8, 3, 12), .zero, SIMD3(16, 0, 0), SIMD3(5, 6, 4)].map { $0 / 16 }
        let exact = try LookBake.render(points, with: LookBake.bakeable(warm, options: .init()).grade, engine: engine)
        #expect(largestDifference(try points.map { try #require(look.cube.evaluate($0)) }, exact.map { simd_clamp($0, .zero, .one) }) < 0.0001)

        // An effect that reads nearby pixels would mix the grid's colours, so their order must not matter.
        let grade = LookBake.bakeable(Self.everything, options: .init()).grade
        let codes = Self.sceneCodes(.slog3Cine)
        let order = codes.indices.map { ($0 * 701 + 13) % codes.count }
        #expect(Set(order).count == codes.count)
        let straight = try LookBake.render(codes, with: grade, engine: engine)
        let shuffled = try LookBake.render(order.map { codes[$0] }, with: grade, engine: engine)
        #expect(largestDifference(order.map { straight[$0] }, shuffled) < 0.00001)
    }

    /// Every part of a grade a table cannot hold, over a base it can.
    static var everything: Grade {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        grade.look = Cube(stock: .warm)
        grade.picture.exposure = 0.2
        grade.picture.shadows = 0.2
        grade.picture.definition = 0.5
        grade.picture.noiseReduction = 0.5
        grade.picture.sharpness = 0.5
        grade.picture.vignette = 0.5
        grade.picture.motionBlur = 0.5
        grade.styleLayers = [
            StyleLayerDecision(styleKey: "cool", strength: 0.5, texture: StyleTexture(glow: 0.5, grain: 0.5, halation: 0.5)),
            StyleLayerDecision(styleKey: "mono", mask: .smart),
            StyleLayerDecision(styleKey: "mono", startTime: 1, endTime: 2),
            StyleLayerDecision(styleKey: "mono", enabled: false, mask: .smart),
        ]
        grade.geometry.straighten = 2
        grade.stabilisation.enabled = true
        return grade
    }

    @Test func omissionsAreListedAndLeaveTheColour() throws {
        let look = try LookBake.bake(Self.everything, name: "Everything", options: .init(size: .points17))
        #expect(look.omissions == [.noiseReduction, .definition, .sharpness, .vignette, .motionBlur, .glow, .halation, .grain,
                                   .maskedLayers, .timedLayers, .framing, .stabilisation])
        #expect(look.omissions.allSatisfy { !$0.title.isEmpty })

        var colourOnly = Grade()
        colourOnly.input = .slog3Cine
        colourOnly.autoMode = .off
        colourOnly.look = Cube(stock: .warm)
        colourOnly.picture.exposure = 0.2
        colourOnly.picture.shadows = 0.2
        colourOnly.styleLayers = [StyleLayerDecision(styleKey: "cool", strength: 0.5)]
        let plain = try LookBake.bake(colourOnly, name: "Everything", options: .init(size: .points17))
        #expect(plain.omissions == [])
        #expect(plain.fileData == look.fileData)

        // Corrections made for one clip stay out of a look for others, unless they are frozen into it.
        var grade = Grade()
        grade.input = .slog3Cine
        let uncorrected = try LookBake.bake(grade, name: "Look", options: .init(size: .points17))
        #expect(uncorrected.omissions == [.clipCorrection], "the folder default corrects log clips")
        grade.autoMode = .auto
        grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 1)
        var match = ShotMatchParameters()
        match.exposureEV = 0.5
        grade.shotMatch = ShotMatchLayer(parameters: match)

        let shared = try LookBake.bake(grade, name: "Look", options: .init(size: .points17))
        #expect(shared.omissions == [.clipCorrection, .shotMatch])
        #expect(shared.fileData == uncorrected.fileData)

        let options = LookBake.Options(size: .points17, freezesClipCorrection: true)
        let frozen = try LookBake.bake(grade, name: "Look", options: options)
        #expect(frozen.omissions == [])
        let grey = SIMD3<Float>(repeating: 7.0 / 16)
        #expect(try #require(frozen.cube.evaluate(grey)).x > #require(uncorrected.cube.evaluate(grey)).x + 0.1)
        // The same picture the clip shows.
        let direct = try LookBake.render([grey], with: grade, engine: GradeEngine())
        #expect(simd_abs(try #require(frozen.cube.evaluate(grey)) - direct[0]).max() < 0.0001)

        // A correction measured on another profile means nothing for this input.
        let other = try LookBake.bake(grade, name: "Look", options: .init(input: .slog3Gamut3, size: .points17,
                                                                        freezesClipCorrection: true))
        #expect(other.omissions == [.clipCorrection, .shotMatch])

        // A conversion LUT only fits the input it was made for.
        var converted = Grade()
        converted.input = .slog3Cine
        converted.autoMode = .off
        let sony = try #require(SonyEmbeddedLook(item: SonyFixture.look(size: 2)))
        converted.technicalLook = sony.cube
        let inverse = try LookBake.bake(converted, name: "Inverse", options: .init(size: .points17))
        #expect(inverse.omissions == [])
        #expect(simd_abs(try #require(inverse.cube.evaluate(SIMD3(0.25, 0.5, 0.75))) - SIMD3(0.75, 0.5, 0.25)).max() < 0.001)
        #expect(try LookBake.bake(converted, name: "Inverse", options: .init(input: .slog3Gamut3, size: .points17)).omissions
            == [.conversionLUT])
        // A Rec.709 clip's look can be used: Lutty develops the log signal first.
        converted.input = .display
        #expect(try LookBake.bake(converted, name: "Inverse", options: .init(size: .points17)).omissions == [])
        #expect(throws: LuttyError.self) { try LookBake.bake(converted, name: "x", options: .init(input: .appleLog)) }
    }

    @Test(arguments: LookBake.Size.allCases) func theFileIsOneTheCameraAccepts(size: LookBake.Size) throws {
        var grade = Grade()
        grade.look = Cube(stock: .vibrant)
        let look = try LookBake.bake(grade, name: "Été “2026”: sunset & café.cube", options: .init(size: size))
        #expect(look.fileName == "Ete _2026_ sunset and cafe.cube")
        #expect(look.fileData.count < 1_900_000)
        let text = String(decoding: look.fileData, as: UTF8.self)
        #expect(look.fileData.allSatisfy { $0 < 0x80 })
        #expect(text.unicodeScalars.count { $0 == "\n" } == text.unicodeScalars.count { $0 == "\r" })
        let lines = text.components(separatedBy: "\r\n")
        #expect(Array(lines[0..<4]) == [
            "TITLE \"Ete _2026_ sunset and cafe\"", "LUT_3D_SIZE \(size.rawValue)", "DOMAIN_MIN 0.000000 0.000000 0.000000",
            "DOMAIN_MAX 1.000000 1.000000 1.000000",
        ])
        let rows = lines[4...].dropLast()
        #expect(lines.last == "" && rows.count == size.rawValue * size.rawValue * size.rawValue)
        #expect(rows.allSatisfy { row in
            let values = row.split(separator: " ")
            return values.count == 3 && values.allSatisfy { value in
                value.count == 8 && Double(value).map { (0...1).contains($0) } == true
            }
        })

        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-look-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try look.write(to: folder)
        #expect(try Cube(file: url).contentFingerprint == look.cube.contentFingerprint)
        #expect(throws: LuttyError.self) { try look.write(to: folder) }
        try look.write(to: folder, replacing: true)

        for (name, expected) in [
            ("", "Lutty Look"), ("..", "Lutty Look"), ("Закат", "Zakat"), ("a/b\\c:d", "a_b_c_d"), (".hidden", "hidden"),
            (String(repeating: "x", count: 90), String(repeating: "x", count: 58)), ("My Look.CUBE", "My Look"),
        ] {
            #expect(LookBake.cameraName(name) == expected && expected.utf8.count + 5 <= LookBake.maximumNameLength)
        }
    }

    struct Sample {
        let name: String
        let input: InputProfile
        let grade: Grade
    }

    static var grades: [Sample] {
        func grade(_ change: (inout Grade) -> Void) -> Grade {
            var grade = Grade()
            grade.input = .slog3Cine
            grade.autoMode = .off
            change(&grade)
            return grade
        }
        return [
            Sample(name: "Standard", input: .slog3Cine, grade: grade { _ in }),
            Sample(name: "Standard wide", input: .slog3Gamut3, grade: grade { $0.input = .slog3Gamut3 }),
            Sample(name: "Punchy", input: .slog3Cine, grade: grade { $0.rendering = .punchy }),
            Sample(name: "Rich Contrast", input: .slog3Cine, grade: grade { $0.look = Cube(stock: .richContrast) }),
            Sample(name: "Teal Amber", input: .slog3Cine, grade: grade { $0.look = Cube(stock: .tealAmber) }),
            Sample(name: "Muted Mono", input: .slog3Cine, grade: grade { $0.look = Cube(stock: .mutedMono) }),
            Sample(name: "Adjusted", input: .slog3Cine, grade: grade {
                $0.picture.exposure = 0.3
                $0.picture.contrast = 0.4
                $0.picture.highlights = -0.5
                $0.picture.shadows = 0.4
                $0.picture.vibrance = 0.4
                $0.picture.warmth = 0.2
                $0.look = Cube(stock: .orangeBlue)
                $0.strength = 0.6
                $0.styleLayers = [StyleLayerDecision(styleKey: "bleach-bypass", strength: 0.3)]
            }),
        ]
    }

    struct Errors: CustomStringConvertible {
        let mean: Float, p99: Float, high: Float
        var description: String { String(format: "mean %.3f, 99%% %.2f, max %.2f of 255", mean, p99, high) }
    }

    /// The largest channel error of each colour, in 8-bit steps.
    static func errors(of look: BakedLook, against grade: Grade, options: LookBake.Options, engine: GradeEngine,
                       codes: [SIMD3<Float>]) throws -> Errors {
        let direct = try LookBake.render(codes, with: LookBake.bakeable(grade, options: options).grade, engine: engine)
        let errors = try zip(codes, direct).map { code, value in
            let baked = try #require(look.cube.evaluate(code))
            return simd_abs(baked - simd_clamp(value, .zero, .one)).max() * 255
        }.sorted()
        return Errors(mean: errors.reduce(0, +) / Float(errors.count), p99: errors[errors.count * 99 / 100], high: errors.last!)
    }

    /// Rec.709 scene colours, 0.02 to 0.9 in each channel, at five exposures, as the camera would record them.
    static func sceneCodes(_ input: InputProfile) -> [SIMD3<Float>] {
        let levels: [Double] = [0.02, 0.06, 0.18, 0.45, 0.9]
        let gamut = input == .slog3Cine
            ? [(0.766, 0.275), (0.225, 0.800), (0.089, -0.087)] : [(0.730, 0.280), (0.140, 0.855), (0.100, -0.050)]
        let matrix = toXYZ(gamut).inverse * toXYZ([(0.640, 0.330), (0.300, 0.600), (0.150, 0.060)])
        var codes: [SIMD3<Float>] = []
        for stops in [-3.0, -1, 0, 1, 3] {
            for red in levels { for green in levels { for blue in levels {
                let light = matrix * (SIMD3(red, green, blue) * exp2(stops))
                codes.append(SIMD3((0..<3).map { slog3Code(Float(light[$0])) }))
            } } }
        }
        return codes
    }

    static var greyCodes: [SIMD3<Float>] { (0...512).map { SIMD3(repeating: Float($0) / 512) } }

    private static func toXYZ(_ primaries: [(x: Double, y: Double)]) -> simd_double3x3 {
        func column(_ x: Double, _ y: Double) -> SIMD3<Double> { SIMD3(x / y, 1, (1 - x - y) / y) }
        let matrix = simd_double3x3(primaries.map { column($0.x, $0.y) })
        let scale = matrix.inverse * column(0.3127, 0.3290)
        return matrix * simd_double3x3(diagonal: scale)
    }
}
