import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

private func render(_ text: String, _ colours: [SIMD3<Float>]) throws -> [SIMD3<Float>] {
    styledRow(try Cube(text: text, name: "Test"), colours)
}

@Suite("LUT import", .fastTest, .timeLimit(.minutes(1))) struct LUTImportTests {
    @Test func tetrahedralInterpolationMatchesCPUReference() throws {
        let size = 17
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        func random() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 33) & 0x7FFF_FFFF) / Float(0x7FFF_FFFF)
        }
        let table = (0..<size * size * size).map { _ in SIMD3(random(), random(), random()) }
        // Walks from the cell's lowest corner to its highest, one axis at a time from the largest fraction down.
        func reference(_ colour: SIMD3<Float>) -> SIMD3<Float> {
            let position = colour * Float(size - 1)
            var corner = (0..<3).map { min(Int(position[$0]), size - 2) }
            let part = (0..<3).map { position[$0] - Float(corner[$0]) }
            func value() -> SIMD3<Float> { table[corner[0] + size * (corner[1] + size * corner[2])] }
            var last = value()
            var result = last
            for axis in [0, 1, 2].sorted(by: { part[$0] > part[$1] }) {
                corner[axis] += 1
                let next = value()
                result += part[axis] * (next - last)
                last = next
            }
            return result
        }
        let rows = table.map { String(format: "%.6f %.6f %.6f", $0.x, $0.y, $0.z) }
        let colours = (0..<64).map { _ in SIMD3(random(), random(), random()) }
        #expect(largestDifference(try render("LUT_3D_SIZE \(size)\n" + rows.joined(separator: "\n"), colours), colours.map(reference)) < 0.0002)
    }

    @Test func xmpDaylightTemperatureGivesNoBlueCastAndIncrementalShifts() throws {
        func middleGrey(_ style: Cube) -> SIMD3<Float> { styledRow(style, [grey(0.5)])[0] }
        // An absolute temperature belongs to the photo it was set on, so it mustn't tint others.
        let daylight = try lightroomStyle(#"crs:WhiteBalance="Custom" crs:Temperature="5500" crs:Tint="+10" crs:Contrast2012="+15""#)
        let tungsten = try lightroomStyle(#"crs:Temperature="2850" crs:Contrast2012="+10""#)
        for style in [daylight, tungsten] {
            let neutral = middleGrey(style)
            #expect(neutral.max() - neutral.min() < 0.001)
        }
        #expect(!daylight.applied.contains("Temperature"))
        #expect(daylight.skipped.contains { $0.localizedCaseInsensitiveContains("White balance") })
        let error = #expect(throws: LuttyError.self) { try lightroomStyle(#"crs:Temperature="5500" crs:Tint="+10""#) }
        #expect(error?.localizedDescription.contains("Absolute white balance") == true)

        let warm = try lightroomStyle(#"crs:IncrementalTemperature="+60""#)
        #expect(warm.applied.contains("IncrementalTemperature"))
        let warmed = middleGrey(warm)
        #expect(warmed.x > warmed.y && warmed.y > warmed.z)
        let cooled = middleGrey(try lightroomStyle(#"crs:IncrementalTemperature="-60""#))
        #expect(cooled.z > cooled.y && cooled.y > cooled.x)
        let magenta = try lightroomStyle(#"crs:IncrementalTint="+50""#, processVersion: nil)
        #expect(magenta.applied == ["IncrementalTint"])
        let tinted = middleGrey(magenta)
        #expect(tinted.x > tinted.y && tinted.z > tinted.y)
    }

    @Test func threeDLInfersBitDepthAndPlacesUnevenKnots() throws {
        /// An identity table. Blue runs fastest in `.3dl` files.
        func table(mesh: [Int], codes: [Int], header: String...) -> String {
            let rows = codes.flatMap { r in codes.flatMap { g in codes.map { b in "\(r) \(g) \(b)" } } }
            return (header + [mesh.map(String.init).joined(separator: " ")] + rows).joined(separator: "\n")
        }
        try TempDirectory.withTemporaryDirectory { folder in
            func load(_ text: String) throws -> Cube {
                let file = folder.appending(path: "table.3dl")
                try text.write(to: file, atomically: true, encoding: .utf8)
                return try Cube(file: file, cache: nil)
            }
            let colours = [grey(0.45), SIMD3(0.2, 0.7, 0.9)]
            for (highest, header) in [(255, ""), (1023, "<3DLUT>"), (4095, ""), (65_535, "<3DLUT>")] {
                let codes = (0..<5).map { Int((Double($0 * highest) / 4).rounded()) }
                let style = try load(table(mesh: [0, 256, 512, 767, 1023], codes: codes, header: header))
                #expect(style.kind == .threeDL)
                #expect(largestDifference(styledRow(style, colours), colours) < 0.005)
            }

            // `Mesh 1 8` declares three knots and 8-bit output. Input code 1 of 4 is the middle knot.
            let uneven = try load(table(mesh: [0, 1, 4], codes: [0, 128, 255], header: "Mesh 1 8"))
            #expect(uneven.metadata?.outputBitDepth == 8 && uneven.metadata?.shaperSize == 5)
            let middle: Float = 128.0 / 255
            #expect(largestDifference(styledRow(uneven, [grey(0.25), grey(0), grey(1), SIMD3(0.25, 0, 1)]),
                                      [grey(middle), grey(0), grey(1), SIMD3(middle, 0, 1)]) < 0.002)
        }
    }

    @Test func cubeSupportsShapersRangesAndEncodingsAndRejectsBadTables() throws {
        // As Resolve writes them: a squaring shaper, then a table that swaps red and green. The first input range takes
        // (0.5, 0.625, 0.375) to (0.5, 0.75, 0.25) and the second divides the squares by 0.625.
        let squares = (0..<17).map { String(repeating: "\(pow(Double($0) / 16, 2)) ", count: 3) }
        let swapped = (0..<8).map { "\($0 >> 1 & 1) \($0 & 1) \($0 >> 2)" }
        let resolve = try Cube(text: ([
            "# Resolve shaper + 3D LUT", "TITLE \"ShaperSwap\" # \"description\"", "LUT_1D_SIZE 17", "LUT_1D_INPUT_RANGE 0.25 0.75",
            "LUT_3D_SIZE 2", "LUT_3D_INPUT_RANGE 0.0 0.625", "CREATED_BY \"DaVinci Resolve\"", "LUT_3D_OUTPUT_RANGE 0.0 1.0",
        ] + squares + swapped).joined(separator: "\n"), name: "fallback")
        #expect(resolve.title == "ShaperSwap" && resolve.kind == .cube && resolve.canBeTechnical)
        #expect(resolve.metadata?.shaperSize == 17 && resolve.metadata?.cubeSize == 2)
        #expect(resolve.metadata?.comments == ["Resolve shaper + 3D LUT"])
        #expect(largestDifference(styledRow(resolve, [SIMD3(0.5, 0.625, 0.375)]), [SIMD3(0.9, 0.4, 0.1)]) < 0.002)

        // Video range on both sides of an identity cancels out. On the output alone it expands 64–940 to the full range.
        let ramp = [grey(0), SIMD3(0.25, 0.5, 0.75), grey(1)]
        let identity = (0..<8).map { "\($0 & 1) \($0 >> 1 & 1) \($0 >> 2)" }.joined(separator: "\n")
        let video = try Cube(text: "LUT_IN_VIDEO_RANGE\nLUT_OUT_VIDEO_RANGE\nLUT_3D_SIZE 2\n" + identity, name: "Video")
        #expect(video.metadata?.inVideoRange == true && video.metadata?.outVideoRange == true)
        #expect(largestDifference(styledRow(video, ramp), ramp) < 0.001)
        let (low, high) = (64.0 / 1023, 940.0 / 1023)
        #expect(largestDifference(try render("LUT_OUT_VIDEO_RANGE\nLUT_1D_SIZE 2\n\(low) \(low) \(low)\n\(high) \(high) \(high)\n", ramp), ramp) < 0.001)
        // Numbers may be written in any decimal form.
        #expect(largestDifference(try render("LUT_1D_SIZE +2\r\n+.0\t-0.0 0e-5\r1e0 +1E+0 1.000000000000000000\n", ramp), ramp) < 0.002)

        try TempDirectory.withTemporaryDirectory { folder in
            let file = folder.appending(path: "table.cube")
            func load(_ data: Data?) throws -> Cube {
                try #require(data).write(to: file)
                return try Cube(file: file, cache: nil)
            }
            let latin = try load("""
                # © 2026 Studio
                TITLE "Café"
                DOMAIN_MIN 0.1 0.1 0.1
                DOMAIN_MAX 0.9 0.9 0.9
                LUT_1D_SIZE 2
                0 0 0
                1 1 1
                """.data(using: .isoLatin1))
            #expect(latin.title == "Café" && latin.metadata?.comments == ["© 2026 Studio"])
            #expect(latin.metadata?.domainMin == grey(0.1) && latin.metadata?.domainMax == grey(0.9))
            #expect(largestDifference(styledRow(latin, [SIMD3(0.1, 0.3, 0.9)]), [SIMD3(0, 0.25, 1)]) < 0.002)
            let text = "TITLE \"UTF16\"\nLUT_1D_SIZE 2\n0 0 0\n1 1 1\n"
            let wide = try load(Data([0xFF, 0xFE]) + #require(text.data(using: .utf16LittleEndian)))
            #expect(wide.title == "UTF16" && wide.kind == .cube1D)
        }

        // Too few rows, and values that are finite but past what the renderer can hold.
        #expect(throws: LuttyError.self) { try Cube(text: "LUT_3D_SIZE 2\n0 0 0\n", name: "Incomplete") }
        for (size, rows) in [("LUT_1D_SIZE 2", 1), ("LUT_3D_SIZE 2", 4)] {
            let huge = Array(repeating: "-3e38 -3e38 -3e38\n3e38 3e38 3e38", count: rows).joined(separator: "\n")
            let error = #expect(throws: LuttyError.self) { try Cube(text: size + "\n" + huge, name: "Huge") }
            #expect(error?.localizedDescription.contains("RGB values exceed the LUT renderer's supported numeric range") == true)
        }
    }

    @Test func darktableAppliesItsPipelineOrderAndSkipsWhatItCannotRead() throws {
        typealias DT = DarktableFixture
        func light(_ values: Float...) -> [SIMD3<Float>] { values.map { ColourReference.display(grey($0)) } }
        func skipped(_ modules: String...) -> String? {
            let error = #expect(throws: LuttyError.self) {
                try StylePresets.darktable(DT.file(modules.joined()), name: "Style", library: [])
            }
            return error?.localizedDescription
        }
        try TempDirectory.withTemporaryDirectory { folder in
            func write(_ text: String, to name: String) throws -> URL {
                let file = folder.appending(path: name)
                try text.write(to: file, atomically: true, encoding: .utf8)
                return file
            }
            let library = [
                try write("LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n", to: "invert.cube"),
                try write("0 1023\n1023 1023 1023\n1023 1023 0\n1023 0 1023\n1023 0 0\n0 1023 1023\n0 1023 0\n0 0 1023\n0 0 0\n", to: "invert.3dl"),
                // Red is red × green on the corners.
                try write("LUT_3D_SIZE 2\n0 0 0\n0 0 0\n0 1 0\n1 1 0\n0 0 1\n0 0 1\n0 1 1\n1 1 1\n", to: "product.cube"),
            ]
            func style(_ modules: String...) throws -> Cube {
                try StylePresets.darktable(DT.file(modules.joined()), name: "Style", library: library)
            }
            func table(_ path: String, colorSpace: UInt32 = 2, interpolation: UInt32 = 0, version: Int = 3) -> String {
                DT.module("lut3d", version: version, DT.lut3D(path, colorSpace: colorSpace, interpolation: interpolation, version: version))
            }
            let brighter = DT.module("exposure", version: 6, DT.exposure(stops: 1))

            // Exposure comes before the table, whatever order the file lists them in.
            let inverted = grey(1 - ColourReference.display(grey(0.36)).x)
            for style in [try style(brighter, table("invert.cube")), try style(table("invert.cube"), brighter)] {
                #expect(largestDifference(styledRow(style, light(0.18)), [inverted]) < 0.001)
            }
            #expect(largestDifference(styledRow(try style(brighter, table("invert.cube", colorSpace: 0)), light(0.18)), [grey(0.308219)]) < 0.002,
                    "colour space 0 looks sRGB values up")
            #expect(largestDifference(styledRow(try style(table("invert.3dl")), [SIMD3(0.2, 0.4, 0.8)]), [SIMD3(0.8, 0.6, 0.2)]) < 0.005)

            // The table's interpolation is a setting too. The version 1 layout has the same first fields.
            let product = SIMD3<Float>(0.25, 0.5, 0.5)
            for (mode, expected, note) in [(UInt32(0), grey(0.5), nil), (1, product, "lut3d (trilinear"),
                                           (2, grey(0.5), "lut3d (pyramid interpolation rendered as tetrahedral)")] {
                let look = try style(table("product.cube", interpolation: mode, version: 1))
                #expect(look.applied == ["lut3d"] && look.approximated.count == (note == nil ? 0 : 1))
                if let note { #expect(look.approximated[0].hasPrefix(note)) }
                #expect(largestDifference(styledRow(look, [grey(0.5), SIMD3(1, 1, 0.5), grey(0)]), [expected, SIMD3(1, 1, 0.5), grey(0)]) < 0.002)
            }
            #expect(throws: LuttyError.self) { try style(table("product.cube", interpolation: 7)) }
            #expect(throws: LuttyError.self, "linear Rec.2020 tables aren't supported") { try style(table("invert.cube", colorSpace: 4)) }

            // Older and compressed exposure records: black 0.02 and one stop.
            let version3 = DT.floats(0.02, 1) + DT.words(0) + DT.floats(50, -4)
            let compressed = """
                <plugin><operation>exposure</operation><module>7</module><enabled>1</enabled>
                <op_params>gz01eJxjYGBg4Lq+2IaBocGegcHDCUgfYIACAEeEBEo=</op_params></plugin>
                """
            for record in [DT.module("exposure", version: 3, version3), compressed] {
                #expect(largestDifference(styledRow(try style(record), light(0.02, 0.18, 0.5)), light(0, 1.0 / 3, 1)) < 0.001)
            }
            // Black at or past white would divide by nothing. It stops just short.
            for black: Float in [0.8, 0.49] {
                let clamped = try style(DT.module("exposure", version: 6, DT.exposure(stops: 1, black: black)))
                #expect(largestDifference(styledRow(clamped, light(0.495)), light(0.5)) < 0.001)
            }

            // Split toning works on linear light.
            let toned = try style(DT.module("splittoning", version: 1, DT.floats(240.0 / 360, 0.5, 60.0 / 360, 0.5, 0.5, 33)))
            #expect(toned.applied == ["splittoning"])
            #expect(largestDifference(styledRow(toned, light(0.2, 0.5, 0.8)),
                                      [SIMD3(0.39611, 0.39611, 0.46825), grey(0.70552), SIMD3(0.91161, 0.91161, 0.87805)]) < 0.002)

            // A module that is switched off doesn't matter. One that is on and unknown can't be left out silently.
            let sharpen = Data(count: 12)
            #expect(try style(brighter, DT.module("sharpen", version: 1, sharpen, enabled: false)).applied == ["exposure"])
            #expect(throws: LuttyError.self) { try style(brighter, DT.module("sharpen", version: 1, sharpen)) }

            // Records that are too short, too new or not numbers are left out with their reason, and the rest applies.
            var global = Data(count: 128)
            global.replaceSubrange(76..<80, with: DT.floats(0.25))
            #expect(try style(DT.module("colorbalancergb", version: 4, global)).applied == ["colorbalancergb (global sliders)"])
            for word in [24, 29, 31] {
                var damaged = global
                damaged.replaceSubrange(word * 4..<word * 4 + 4, with: DT.floats(.nan))
                let partial = try style(brighter, DT.module("colorbalancergb", version: 4, damaged))
                #expect(partial.applied == ["exposure"] && partial.skipped == ["colorbalancergb (non-finite global parameters)"])
            }
            let unreadable = DT.module("colorbalancergb", version: 4, global.prefix(96))
                + DT.module("splittoning", version: 99, DT.floats(0.7, 0.5, 0.2, 0.3, 0.5, 33))
                + DT.module("lut3d", version: 3, DT.lut3D("", version: 1))
                + DT.module("exposure", version: 3, version3.prefix(8) + DT.words(1) + DT.floats(50, -4))
            let reasons = ["colorbalancergb (truncated v4 parameters: expected at least 128 bytes, found 96)",
                           "splittoning (unsupported parameter version 99)",
                           "lut3d (truncated v3 parameters: expected at least 12940 bytes, found 520)"]
            let message = try #require(skipped(unreadable))
            for reason in reasons { #expect(message.contains(reason)) }
            let partial = try style(brighter, unreadable)
            #expect(partial.applied == ["exposure"] && Set(reasons).isSubset(of: partial.skipped))
        }

        // Exposure from a style acts on scene light, like the Exposure slider, before the log picture is rendered.
        let plusOne = try DT.plusOneStop()
        #expect(plusOne.sceneExposureGain == 2)
        let engine = GradeEngine()
        let log = pixelRow([grey(0.41), SIMD3(0.5, 0.45, 0.4), grey(0.6)])
        var styled = Grade()
        styled.input = .slog3Cine
        styled.autoMode = .off
        var exposed = styled
        styled.look = plusOne
        exposed.picture.exposure = 1
        #expect(largestDifference(engine.readRow(engine.render(log, with: styled)), engine.readRow(engine.render(log, with: exposed))) < 0.0005)
    }

    @Test func haldImagesLoadUpToLevel12AndServeFilmSimulations() throws {
        try TempDirectory.withTemporaryDirectory { folder in
            // Level 4: 16 steps a channel, red fastest. The table swaps red and blue and takes the root of green.
            let size = 16, side = 64
            var bytes: [UInt8] = []
            for index in 0..<side * side {
                let code = SIMD3(Double(index % size), Double(index / size % size), Double(index / size / size)) / Double(size - 1)
                bytes += [code.z, code.y.squareRoot(), code.x, 1].map { UInt8(($0 * 255).rounded()) }
            }
            let space = CGColorSpaceCreateDeviceRGB()
            let image = CIImage(bitmapData: Data(bytes), bytesPerRow: side * 4, size: CGSize(width: side, height: side),
                                format: .RGBA8, colorSpace: space)
            let context = CIContext(options: [.workingColorSpace: NSNull()])
            let file = folder.appending(path: "hald.png")
            try context.writePNGRepresentation(of: image, to: file, format: .RGBA8, colorSpace: space)
            let hald = try Cube(file: file, cache: nil)
            #expect(hald.kind == .hald && hald.metadata?.cubeSize == size)
            // Knots of the table, where interpolation adds nothing: corners, the step where a row of the image wraps, and one inside.
            let colours = [grey(0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), grey(4.0 / 15), SIMD3(0.2, 0.6, 0.8)]
            #expect(largestDifference(styledRow(hald, colours), colours.map { SIMD3($0.z, $0.y.squareRoot(), $0.x) }) < 0.003)

            // Level 12, the largest, is 1728 pixels square.
            let largest = folder.appending(path: "largest.png")
            let flat = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 1728, height: 1728))
            try context.writePNGRepresentation(of: flat, to: largest, format: .RGBA8, colorSpace: space)
            #expect(try Cube(file: largest, cache: nil).metadata?.cubeSize == 144)

            // RawTherapee looks film simulations up with sRGB values and blends them by Strength.
            let swap = folder.appending(path: "swap.cube")
            try "LUT_3D_SIZE 2\n0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n".write(to: swap, atomically: true, encoding: .utf8)
            func film(_ name: String, strength: Int) throws -> [SIMD3<Float>] {
                let preset = try StylePresets.pp3("[Film Simulation]\nEnabled=true\nClutFilename=\(name)\nStrength=\(strength)\n",
                                                  name: "Film", library: [file, swap])
                #expect(preset.applied == ["Film Simulation"])
                return styledRow(preset, [SIMD3(0.25, 0.49, 0.81)])
            }
            #expect(largestDifference(try film("swap.cube", strength: 100), [SIMD3(0.81, 0.49, 0.25)]) < 0.003)
            #expect(largestDifference(try film("swap.cube", strength: 50), [SIMD3(0.53, 0.49, 0.53)]) < 0.003)
            // The root of the sRGB value of green 0.49 is 0.702824 again in Rec.709.
            #expect(largestDifference(try film("hald.png", strength: 100), [SIMD3(0.81, 0.702824, 0.25)]) < 0.01)
        }
    }
}
