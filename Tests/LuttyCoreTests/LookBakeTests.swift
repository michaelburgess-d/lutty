import Foundation
import simd
import Testing
@testable import LuttyCore

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct LookBakeTests {
    // MARK: Accuracy

    /// Tolerances in 8-bit steps over scene colours from three stops under to three over, set from the measured errors
    /// with room for another GPU. Run with LUTTY_LOOKBAKE_REPORT=1 for the full table.
    @Test func aBakedLookMatchesTheRenderer() throws {
        let engine = GradeEngine()
        for sample in Self.grades {
            for size in LookBake.Size.allCases {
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
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LUTTY_LOOKBAKE_REPORT"] != nil))
    func accuracyReport() throws {
        let engine = GradeEngine()
        for sample in Self.grades {
            for size in LookBake.Size.allCases {
                let options = LookBake.Options(input: sample.input, size: size)
                let started = ContinuousClock.now
                let look = try LookBake.bake(sample.grade, name: sample.name, options: options, engine: engine)
                let elapsed = ContinuousClock.now - started
                var line = "LOOKBAKE \(sample.name) \(sample.input) \(size.rawValue) \(look.fileData.count) B \(elapsed)"
                for (name, codes) in [("scene", Self.sceneCodes(sample.input)), ("grey", Self.greyCodes), ("all", Self.allCodes)] {
                    for trilinear in [false, true] {
                        let errors = try Self.errors(of: look, against: sample.grade, options: options, engine: engine,
                                                     codes: codes, trilinear: trilinear)
                        line += "\n  \(name) \(trilinear ? "trilinear" : "tetrahedral"): \(errors)"
                    }
                }
                print(line)
            }
        }
    }

    @Test func gridPointsAreExactAndInOrder() throws {
        let engine = GradeEngine()
        var grade = Grade()
        grade.picture.warmth = 0.3
        let look = try LookBake.bake(grade, name: "Order", options: .init(size: .points17), engine: engine)
        let codes = [SIMD3<Float>(8, 3, 12), SIMD3(0, 0, 0), SIMD3(16, 16, 16), SIMD3(16, 0, 0), SIMD3(5, 6, 4)].map { $0 / 16 }
        let direct = try LookBake.render(codes, with: LookBake.bakeable(grade, options: .init()).grade, engine: engine)
        for (code, value) in zip(codes, direct) {
            let baked = try #require(look.cube.evaluate(code))
            #expect(simd_abs(baked - simd_clamp(value, .zero, .one)).max() < 0.0001)
        }
    }

    @Test func aColourDoesNotDependOnItsNeighbours() throws {
        // Fails if an effect that reads nearby pixels ever reaches the grid.
        let engine = GradeEngine()
        let grade = LookBake.bakeable(Self.everything, options: .init()).grade
        let codes = Array(Self.allCodes.prefix(1500))
        let order = codes.indices.map { ($0 * 701 + 13) % codes.count }
        #expect(Set(order).count == codes.count)
        let straight = try LookBake.render(codes, with: grade, engine: engine)
        let shuffled = try LookBake.render(order.map { codes[$0] }, with: grade, engine: engine)
        for (position, index) in order.enumerated() {
            #expect(simd_abs(straight[index] - shuffled[position]).max() < 0.00001)
        }
    }

    // MARK: What is left out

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
    }

    @Test func clipCorrectionIsLeftOutUnlessFrozen() throws {
        var grade = Grade()
        #expect(try LookBake.bake(grade, name: "Look", options: .init(size: .points17)).omissions == [])
        grade.input = .slog3Cine
        let plain = try LookBake.bake(grade, name: "Look", options: .init(size: .points17))
        #expect(plain.omissions == [.clipCorrection], "the folder default corrects log clips")
        grade.autoMode = .auto
        grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 1)
        var match = ShotMatchParameters()
        match.exposureEV = 0.5
        grade.shotMatch = ShotMatchLayer(parameters: match)

        let shared = try LookBake.bake(grade, name: "Look", options: .init(size: .points17))
        #expect(shared.omissions == [.clipCorrection, .shotMatch])
        #expect(shared.fileData == plain.fileData)

        let options = LookBake.Options(size: .points17, freezesClipCorrection: true)
        let frozen = try LookBake.bake(grade, name: "Look", options: options)
        #expect(frozen.omissions == [])
        let grey = SIMD3<Float>(repeating: 7.0 / 16)
        #expect(try #require(frozen.cube.evaluate(grey)).x > #require(plain.cube.evaluate(grey)).x + 0.1)
        // The same picture the clip shows.
        let direct = try LookBake.render([grey], with: grade, engine: GradeEngine())
        #expect(simd_abs(try #require(frozen.cube.evaluate(grey)) - direct[0]).max() < 0.0001)

        // A correction measured on another profile means nothing for this input.
        let other = try LookBake.bake(grade, name: "Look", options: .init(input: .slog3Gamut3, size: .points17,
                                                                        freezesClipCorrection: true))
        #expect(other.omissions == [.clipCorrection, .shotMatch])
    }

    @Test func conversionLUTsFollowTheirInput() throws {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        let look = try #require(SonyEmbeddedLook(item: SonyFixture.look(size: 2)))
        grade.technicalLook = look.cube
        let baked = try LookBake.bake(grade, name: "Inverse", options: .init(size: .points17))
        #expect(baked.omissions == [])
        #expect(simd_abs(try #require(baked.cube.evaluate(SIMD3(0.25, 0.5, 0.75))) - SIMD3(0.75, 0.5, 0.25)).max() < 0.001)
        #expect(try LookBake.bake(grade, name: "Inverse", options: .init(input: .slog3Gamut3, size: .points17)).omissions
            == [.conversionLUT])
        // A Rec.709 clip's look can be used: Lutty develops the log signal first.
        grade.input = .display
        #expect(try LookBake.bake(grade, name: "Inverse", options: .init(size: .points17)).omissions == [])
        #expect(throws: LuttyError.self) { try LookBake.bake(grade, name: "x", options: .init(input: .appleLog)) }
    }

    // MARK: File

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
    }

    @Test(arguments: [
        ("", "Lutty Look"), ("..", "Lutty Look"), ("Закат", "Zakat"), ("a/b\\c:d", "a_b_c_d"), (".hidden", "hidden"),
        (String(repeating: "x", count: 90), String(repeating: "x", count: 58)), ("My Look.CUBE", "My Look"),
    ])
    func namesAreMadeSafe(name: String, expected: String) {
        let result = LookBake.cameraName(name)
        #expect(result == expected)
        #expect(result.utf8.count + 5 <= LookBake.maximumNameLength)
    }

    // MARK: Colours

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
                       codes: [SIMD3<Float>], trilinear: Bool = false) throws -> Errors {
        let direct = try LookBake.render(codes, with: LookBake.bakeable(grade, options: options).grade, engine: engine)
        let table = trilinear ? try Trilinear(look) : nil
        let errors = try zip(codes, direct).map { code, value in
            let baked = try table?.evaluate(code) ?? #require(look.cube.evaluate(code))
            return simd_abs(baked - simd_clamp(value, .zero, .one)).max() * 255
        }.sorted()
        return Errors(mean: errors.reduce(0, +) / Float(errors.count), p99: errors[errors.count * 99 / 100], high: errors.last!)
    }

    /// The camera's interpolation is not documented, so the plainest one is measured too.
    private struct Trilinear {
        let size: Int
        let values: [SIMD3<Float>]

        init(_ look: BakedLook) throws {
            size = look.size.rawValue
            values = String(decoding: look.fileData, as: UTF8.self).components(separatedBy: "\r\n").dropFirst(4).compactMap {
                let row = $0.split(separator: " ").compactMap { Float($0) }
                return row.count == 3 ? SIMD3(row[0], row[1], row[2]) : nil
            }
        }

        func evaluate(_ code: SIMD3<Float>) -> SIMD3<Float> {
            let position = code * Float(size - 1)
            let low = simd_min(position.rounded(.down), SIMD3(repeating: Float(size - 2)))
            let part = position - low
            var result = SIMD3<Float>.zero
            for corner in 0..<8 {
                let step = SIMD3(corner & 1, corner >> 1 & 1, corner >> 2)
                let weights = SIMD3((0..<3).map { step[$0] == 1 ? part[$0] : 1 - part[$0] })
                let index = (0..<3).map { Int(low[$0]) + step[$0] }
                result += values[index[0] + size * (index[1] + size * index[2])] * (weights.x * weights.y * weights.z)
            }
            return result
        }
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
                codes.append(SIMD3((0..<3).map { Float(slog3(light[$0])) }))
            } } }
        }
        return codes
    }

    static var greyCodes: [SIMD3<Float>] { (0...512).map { SIMD3(repeating: Float($0) / 512) } }

    /// The whole input cube evenly, most of which no lens can deliver.
    static var allCodes: [SIMD3<Float>] {
        func halton(_ index: Int, _ base: Int) -> Float {
            var result: Float = 0, part: Float = 1, index = index
            while index > 0 {
                part /= Float(base)
                result += part * Float(index % base)
                index /= base
            }
            return result
        }
        return (1...4096).map { SIMD3(halton($0, 2), halton($0, 3), halton($0, 5)) }
    }

    private static func toXYZ(_ primaries: [(x: Double, y: Double)]) -> simd_double3x3 {
        func column(_ x: Double, _ y: Double) -> SIMD3<Double> { SIMD3(x / y, 1, (1 - x - y) / y) }
        let matrix = simd_double3x3(primaries.map { column($0.x, $0.y) })
        let scale = matrix.inverse * column(0.3127, 0.3290)
        return matrix * simd_double3x3(diagonal: scale)
    }

    /// Sony's published S-Log3 curve.
    private static func slog3(_ light: Double) -> Double {
        light >= 0.01125 ? (420 + log10((light + 0.01) / 0.19) * 261.5) / 1023
            : (light * (171.2102946929 - 95) / 0.01125 + 95) / 1023
    }
}
