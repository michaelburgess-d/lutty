import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

private func clf(_ nodes: String, name: String = "Test", id: String = "test") -> Data {
    Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ProcessList id="\(id)" name="\(name)" compCLFversion="3.0" xmlns="urn:AMPAS:CLF:v3.0">\(nodes)</ProcessList>
        """.utf8)
}

private func node(_ kind: String, _ body: String, _ attributes: String = "", in input: String = "32f",
                  out output: String = "32f") -> String {
    #"<\#(kind) inBitDepth="\#(input)" outBitDepth="\#(output)" \#(attributes)>\#(body)</\#(kind)>"#
}

private func evaluate(_ data: Data, _ colour: SIMD3<Double>) throws -> SIMD3<Double> { try StyleCLF.parse(data).evaluate(colour) }

private func evaluate(_ data: Data, _ value: Double) throws -> Double { try evaluate(data, SIMD3(repeating: value)).x }

private func largestError(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { simd_reduce_max(simd_abs(a - b)) }

private let unmanaged = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf.rawValue])

/// Renders without colour management, which keeps negative values and light above 1.
private func render(_ style: Cube, _ colours: [SIMD3<Float>]) -> [SIMD3<Float>] {
    let input: [Float] = colours.flatMap { [$0.x, $0.y, $0.z, 1] }
    let image = CIImage(bitmapData: input.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: input.count * 4,
                        size: CGSize(width: colours.count, height: 1), format: .RGBAf, colorSpace: nil)
    var output = [SIMD4<Float>](repeating: .zero, count: colours.count)
    unmanaged.render(style.apply(to: image), toBitmap: &output, rowBytes: colours.count * 16, bounds: image.extent,
                   format: .RGBAf, colorSpace: nil)
    return output.map { SIMD3($0.x, $0.y, $0.z) }
}

@Suite("Common LUT Format", .fastTest, .timeLimit(.minutes(1))) struct CLFTests {
    @Test func matrixAndLUT1DChainMatchesHandComputedValues() throws {
        // Red is squared, green its square root and blue halved plus 0.25, each on five knots.
        let chain = clf(
            node("Matrix", #"<Array dim="3 4">0.6 0.2 0.0 0.10  0.1 0.7 0.1 0.05  0.0 0.1 0.8 0.00</Array>"#)
                + node("LUT1D", """
                    <Array dim="5 3">0.0000 0.00000000 0.250  0.0625 0.50000000 0.375  0.2500 0.70710678 0.500
                    0.5625 0.86602540 0.625  1.0000 1.00000000 0.750</Array>
                    """))
        // (0.5, 0.25, 0.5) leaves the matrix as (0.45, 0.325, 0.425), which is 80%, 30% and 70% of the way between knots.
        let inputs = [SIMD3<Float>(0.5, 0.25, 0.5), SIMD3(0, 1, 0.25)]
        let expected = [SIMD3<Float>(0.2125, 0.562132034, 0.4625), SIMD3(0.1, 0.87942286, 0.4)]
        for (input, output) in zip(inputs, expected) {
            #expect(largestError(try evaluate(chain, SIMD3<Double>(input)), SIMD3<Double>(output)) < 1e-6)
        }
        #expect(largestDifference(render(try StyleCLF.cube(chain, name: "Chain"), inputs), expected) < 0.0002)

        // An identity file imports with its descriptions and changes nothing. So does one without any steps.
        let identity = clf("""
            <Description>Pass-through identity transform</Description>
            <InputDescriptor>ACES2065-1</InputDescriptor><OutputDescriptor>ACES2065-1</OutputDescriptor>
            <Info><AppRelease>Lutty Tests</AppRelease></Info>
            """ + node("Matrix", #"<Array dim="3 3">1 0 0 0 1 0 0 0 1</Array>"#), name: "ACES Identity", id: "urn:test:identity")
        let parsed = try StyleCLF.parse(identity)
        #expect(parsed.id == "urn:test:identity" && parsed.name == "ACES Identity" && parsed.compCLFVersion == "3.0")
        #expect(parsed.inputDescriptor == "ACES2065-1" && parsed.outputDescriptor == "ACES2065-1")
        #expect(parsed.descriptions == ["Pass-through identity transform"] && parsed.nodes.count == 1)
        let imported = try TempDirectory.withTemporaryDirectory { folder in
            let file = folder.appending(path: "identity.clf")
            try identity.write(to: file)
            return try Cube(file: file, cache: nil)
        }
        #expect(imported.kind == .clf && imported.title == "ACES Identity" && imported.canBeTechnical)
        let comments = try #require(imported.metadata?.comments)
        #expect(comments.contains("InputDescriptor: ACES2065-1") && comments.contains("OutputDescriptor: ACES2065-1"))
        let colours: [SIMD3<Float>] = [.zero, SIMD3(0.25, 0.5, 0.75), SIMD3(0.9, 0.1, 0.4), .one]
        for style in [imported, try StyleCLF.cube(clf(""), name: "Empty")] {
            #expect(largestDifference(render(style, colours), colours) < 0.0001)
        }

        // Integer steps are scaled by their bit depths, also where the depths of neighbours differ. The matrix is x / 2 + 0.1.
        let gain = 0.5 * 4095 / 1023
        let depths = clf(
            node("Matrix", #"<Array dim="3 4">\#(gain) 0 0 409.5  0 \#(gain) 0 409.5  0 0 \#(gain) 409.5</Array>"#, in: "10i", out: "12i")
                + node("LUT1D", #"<Array dim="2 1">0 1023</Array>"#, in: "12i", out: "10i")
                + node("Range", """
                    <minInValue>0</minInValue><maxInValue>1023</maxInValue><minOutValue>0</minOutValue><maxOutValue>1</maxOutValue>
                    """, #"style="noClamp""#, in: "10i")
                + node("Matrix", #"<Array dim="3 3">257 0 0 0 257 0 0 0 257</Array>"#, in: "8i", out: "16i"))
        for colour in [SIMD3(0, 0.2, 0.4), SIMD3(0.5, 0.8, 1)] {
            #expect(largestError(try evaluate(depths, colour), colour * 0.5 + 0.1) < 1e-5)
        }
        let integerTable = clf(node("LUT3D", """
            <Array dim="2 2 2 3">0 0 0  0 0 4095  0 4095 0  0 4095 4095  4095 0 0  4095 0 4095  4095 4095 0  4095 4095 4095</Array>
            """, in: "10i", out: "12i"))
        #expect(largestError(try evaluate(integerTable, SIMD3(0.25, 0.5, 0.75)), SIMD3(0.25, 0.5, 0.75)) < 1e-6)

        // Half floats survive as bits, and a table indexed by them (here x / 2 + 0.1) interpolates between neighbours.
        let patterns = UInt16.min...UInt16.max
        #expect(patterns.allSatisfy { bits in
            let value = StyleCLF.halfBitsToFloat(bits)
            return value.isNaN || StyleCLF.floatToHalfBits(value) == bits
        })
        let entries = patterns.map { bits in
            let value = StyleCLF.halfBitsToFloat(bits)
            return String(value.isFinite ? StyleCLF.floatToHalfBits(0.5 * value + 0.1) : bits)
        }.joined(separator: " ")
        let half = clf(node("LUT1D", #"<Array dim="65536 1">\#(entries)</Array>"#, #"halfDomain="true" rawHalfs="true""#,
                            in: "16f", out: "16f"))
        let table = try StyleCLF.parse(half)
        let output = table.evaluate(SIMD3(0, 0.5, 1))
        #expect(largestError(output, SIMD3(0.1, 0.35, 0.6)) < 0.001)
        let (low, middle, high) = (table.evaluate(grey(0.5)).x, table.evaluate(grey(0.5 + 1 / 4096)).x, table.evaluate(grey(0.5 + 1 / 2048)).x)
        #expect(high > low && abs(middle - (low + high) / 2) < 1e-9)
        #expect(largestDifference(render(try StyleCLF.cube(half, name: "Half"), [SIMD3(0, 0.5, 1)]), [SIMD3(0.1, 0.35, 0.6)]) < 0.001)
        // Autodesk's CTF files carry the same table with a different version and depth.
        let ctf = String(decoding: half, as: UTF8.self).replacingOccurrences(of: #"compCLFversion="3.0""#, with: #"version="1.7""#)
            .replacingOccurrences(of: "16f", with: "32f")
        #expect(try evaluate(Data(ctf.utf8), SIMD3(0, 0.5, 1)) == output)

        // `hueAdjust` keeps the middle channel's place between the other two, so the table isn't three separate curves.
        func curve(_ attribute: String) -> Data { clf(node("LUT1D", #"<Array dim="3 1">0 0.25 1</Array>"#, attribute)) }
        let adjusted = curve(#"hueAdjust="dw3""#)
        let colour = SIMD3(0.75, 0.5, 0.25)
        #expect(largestError(try evaluate(curve(""), colour), SIMD3(0.625, 0.25, 0.125)) < 1e-6)
        #expect(largestError(try evaluate(adjusted, colour), SIMD3(0.625, 0.375, 0.125)) < 1e-6)
        #expect(largestDifference(render(try StyleCLF.cube(adjusted, name: "Hue"), [SIMD3(0.75, 0.5, 0.25), SIMD3(0.25, 0.75, 0.5), grey(0.5)]),
                                  [SIMD3(0.625, 0.375, 0.125), SIMD3(0.125, 0.625, 0.375), grey(0.25)]) < 0.001)
        #expect(throws: LuttyError.self) { try StyleCLF.parse(curve(#"hueAdjust="dw4""#)) }
    }

    @Test func rangesClampOnlyWhereTheFileSaysAndKeepLightAboveWhite() throws {
        func range(_ input: (Double, Double), _ output: (Double, Double), style: String = "Clamp", depth: String = "32f") -> String {
            node("Range", """
                <minInValue>\(input.0)</minInValue><maxInValue>\(input.1)</maxInValue>
                <minOutValue>\(output.0)</minOutValue><maxOutValue>\(output.1)</maxOutValue>
                """, #"style="\#(style)""#, in: depth, out: depth)
        }
        let clamped = clf(range((64, 940), (0, 1023), depth: "10i"))
        let open = clf(range((64, 940), (0, 1023), style: "noClamp", depth: "10i"))
        #expect(try evaluate(clamped, 32 / 1023) == 0 && evaluate(open, 32 / 1023) < -0.03)
        #expect(try evaluate(clamped, 1000 / 1023) == 1 && evaluate(open, 1000 / 1023) > 1.05)
        for file in [clamped, open] { #expect(abs(try evaluate(file, 502 / 1023) - 0.5) < 1e-6) }

        // Scene light up to 16 reaches the table through its input range.
        let scene = clf(range((0, 16), (0, 1)) + node("Matrix", #"<Array dim="3 3">1 0 0 0 1 0 0 0 1</Array>"#))
        let domain = try StyleCLF.parse(scene).inputDomain
        #expect(domain.low == 0 && domain.high == 16)
        let shaped = try StyleCLF.cube(scene, name: "Scene")
        #expect(shaped.metadata?.domainMax == SIMD3(repeating: 16) && shaped.metadata?.shaperSize != nil)
        #expect(largestDifference(render(shaped, [SIMD3(0, 2, 4), SIMD3(8, 12, 16)]), [SIMD3(0, 0.125, 0.25), SIMD3(0.5, 0.75, 1)]) < 0.0005)

        // With one bound a Range only clamps, so its two values must be the same once the bit depths are taken out.
        func bound(_ side: String, _ input: Double, _ output: Double, in inputDepth: String = "32f", out outputDepth: String = "32f") -> Data {
            clf(node("Range", "<\(side)InValue>\(input)</\(side)InValue><\(side)OutValue>\(output)</\(side)OutValue>",
                     in: inputDepth, out: outputDepth))
        }
        #expect(throws: LuttyError.self) { try StyleCLF.parse(bound("min", 0.25, 0.5)) }
        #expect(throws: LuttyError.self) { try StyleCLF.parse(bound("max", 0.75, 0.5)) }
        let floor = try StyleCLF.cube(bound("min", 511.5, 127.5, in: "10i", out: "8i"), name: "Floor")
        let ceiling = try StyleCLF.cube(bound("max", 4, 4), name: "Ceiling")
        #expect(largestDifference(render(floor, [SIMD3(0.25, 0.75, 0.5)]), [SIMD3(0.5, 0.75, 0.5)]) < 0.001)
        #expect(largestDifference(render(ceiling, [SIMD3(0.5, 2, 5)]), [SIMD3(0.5, 2, 4)]) < 0.0005)

        // A channel that is constant, here at 2²⁵, leaves the next step's table no width of its own.
        let constant = try StyleCLF.parse(clf(
            node("Matrix", #"<Array dim="3 4">0 0 0 33554432  0 1 0 0  0 0 1 0</Array>"#)
                + node("Exponent", """
                    <ExponentParams exponent="1" channel="R"/><ExponentParams exponent="2" channel="G"/>
                    <ExponentParams exponent="1" channel="B"/>
                    """, #"style="basicPassThruFwd""#)))
        let tables = try StyleCLF.bake(constant, cubeSize: 2)
        #expect(tables.count == 2)
        for table in tables {
            let width = table.high - table.low
            #expect((0..<3).allSatisfy { width[$0].isFinite && width[$0] > 0 })
        }
        let baked = StyleTable.evaluate(tables, SIMD3(0.1, 0.25, 0.75))
        #expect(abs(baked.x - 33_554_432) <= 4 && abs(baked.y - 0.0625) < 0.0001 && abs(baked.z - 0.75) < 0.0001)
    }

    @Test func lut3DMatchesEquivalentCubeFile() throws {
        // Every channel mixes the others differently, so swapping any two shows. `.cube` files list red fastest, CLF blue.
        let size = 5
        func entry(_ r: Int, _ g: Int, _ b: Int) -> String {
            let c = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(size - 1)
            return String(format: "%.6f %.6f %.6f", 0.75 * c.x + 0.15 * c.y + 0.1 * c.z * c.z,
                          0.1 * c.x * c.x + 0.8 * c.y + 0.1 * c.z, 0.05 * c.x + 0.2 * c.y + 0.75 * sqrt(c.z))
        }
        let steps = 0..<size
        let redFastest = steps.flatMap { b in steps.flatMap { g in steps.map { r in entry(r, g, b) } } }
        let blueFastest = steps.flatMap { r in steps.flatMap { g in steps.map { b in entry(r, g, b) } } }
        let cube = try Cube(text: "LUT_3D_SIZE \(size)\n" + redFastest.joined(separator: "\n"), name: "Cube")
        let file = clf(node("LUT3D", #"<Array dim="5 5 5 3">\#(blueFastest.joined(separator: " "))</Array>"#, #"interpolation="tetrahedral""#))
        let colours: [SIMD3<Float>] = [.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(0.13, 0.47, 0.89),
                                       SIMD3(0.82, 0.21, 0.37), SIMD3(0.35, 0.77, 0.12), grey(0.5), .one]
        let rendered = render(try StyleCLF.cube(file, name: "CLF"), colours)
        #expect(largestDifference(rendered, render(cube, colours)) < 0.00001)
        let parsed = try StyleCLF.parse(file)
        #expect(largestDifference(rendered, colours.map { SIMD3<Float>(parsed.evaluate(SIMD3<Double>($0))) }) < 0.00005)

        // Interpolation is trilinear unless the file asks for tetrahedral. Red is red × green on the corners.
        let product = clf(node("LUT3D", #"<Array dim="2 2 2 3">0 0 0  0 0 1  0 1 0  0 1 1  0 0 0  0 0 1  1 1 0  1 1 1</Array>"#))
        let colour = SIMD3<Float>(0.371, 0.613, 0.82)
        #expect(largestDifference(render(try StyleCLF.cube(product, name: "Product"), [colour]),
                                  [SIMD3(colour.x * colour.y, colour.y, colour.z)]) < 0.00025)
    }

    @Test func logExponentAndColourDecisionStylesMatchTheirFormulasAndInvert() throws {
        func log(_ style: String, _ parameters: String = "") -> String {
            node("Log", parameters.isEmpty ? "" : "<LogParams \(parameters)/>", #"style="\#(style)""#)
        }
        // S-Log3: code 95 is black and 420 is middle grey.
        let slog3 = #"base="10" logSideSlope="0.25562072336265884" logSideOffset="0.41055718475073316" "#
            + #"linSideSlope="5.263157894736842" linSideOffset="0.05263157894736842" linSideBreak="0.01125" linearSlope="6.621943711775822""#
        let decode = clf(log("cameraLogToLin", slog3))
        #expect(abs(try evaluate(decode, 95 / 1023)) < 1e-6)
        #expect(abs(try evaluate(decode, 420 / 1023) - 0.18) < 1e-6)

        // Each style with its opposite, on both sides of its break. The second leaves out the linear slope.
        let acescct = #"base="2" logSideSlope="0.05707762557" logSideOffset="0.55479452055" linSideBreak="0.0078125""#
        let plainLog = #"base="2" logSideSlope="0.1" logSideOffset="0.5" linSideSlope="1.0" linSideOffset="0.01""#
        func exponent(_ style: String, _ parameters: String) -> String {
            node("Exponent", "<ExponentParams \(parameters)/>", #"style="\#(style)""#)
        }
        let sRGB = #"exponent="2.4" offset="0.055""#
        for (pair, values) in [
            (log("cameraLinToLog", slog3) + log("cameraLogToLin", slog3), [0, 0.005, 0.01125, 0.18, 1, 5]),
            (log("cameraLinToLog", acescct) + log("cameraLogToLin", acescct), [0.002, 0.0078125, 0.18, 0.9]),
            (log("log2") + log("antiLog2") + log("log10") + log("antiLog10"), [0.002, 0.18, 0.9]),
            (log("linToLog", plainLog) + log("logToLin", plainLog), [0.002, 0.18, 0.9]),
            (exponent("monCurveFwd", sRGB) + exponent("monCurveRev", sRGB), [-0.05, 0, 0.02, 0.0392857, 0.18, 1]),
        ] {
            for value in values { #expect(abs(try evaluate(clf(pair), value) - value) < 1e-6) }
        }
        for (style, value, expected) in [("log2", 0.25, -2.0), ("log10", 0.01, -2)] {
            #expect(abs(try evaluate(clf(log(style)), value) - expected) < 1e-6)
        }
        // The sRGB curve starts with a straight line.
        #expect(abs(try evaluate(clf(exponent("monCurveFwd", sRGB)), 0.02) - 0.02 / 12.92) < 1e-5)

        // A mirrored exponent keeps negative input through import and rendering, and a plain one clamps it.
        func channels(_ style: String) -> Data {
            clf(node("Exponent", """
                <ExponentParams exponent="2.0" channel="R"/><ExponentParams exponent="1.0" channel="G"/>
                <ExponentParams exponent="0.5" channel="B"/>
                """, #"style="\#(style)""#))
        }
        let colour = SIMD3<Float>(-0.5, 0.4, 0.25)
        #expect(largestError(try evaluate(channels("basicMirrorFwd"), SIMD3<Double>(colour)), SIMD3(-0.25, 0.4, 0.5)) < 1e-6)
        let mirror = try StyleCLF.cube(channels("basicMirrorFwd"), name: "Mirror")
        #expect(mirror.metadata?.domainMin == SIMD3(repeating: -1) && mirror.metadata?.domainMax == .one)
        let rendered = render(mirror, [colour, SIMD3(-2, 0, 0)])
        #expect(largestDifference(rendered[0], SIMD3(-0.25, 0.4, 0.5)) < 0.001)
        #expect(abs(rendered[1].x + 1) < 0.001, "input past the table's domain stops at its edge")
        let plain = try StyleCLF.cube(channels("basicFwd"), name: "Plain")
        #expect(plain.metadata?.domainMin == .zero)
        #expect(largestDifference(render(plain, [colour])[0], SIMD3(0, 0.4, 0.5)) < 0.001)

        // Slope, offset, power and then saturation, about Rec.709 luminance.
        func decision(_ style: String, saturation: Double) -> String {
            node("ASC_CDL", """
                <SOPNode><Slope>1.2 1.0 0.8</Slope><Offset>0.05 -0.05 0.10</Offset><Power>1.1 1.0 0.9</Power></SOPNode>
                <SatNode><Saturation>\(saturation)</Saturation></SatNode>
                """, #"style="\#(style)""#)
        }
        let powered = SIMD3(pow(0.65, 1.1), 0.45, pow(0.5, 0.9))
        let luma = SIMD3(repeating: simd_dot(powered, SIMD3(0.2126, 0.7152, 0.0722)))
        #expect(largestError(try evaluate(clf(decision("Fwd", saturation: 0.5)), SIMD3(repeating: 0.5)), luma + (powered - luma) * 0.5) < 1e-6)
        let extended = SIMD3(-0.2, 0.4, 1.5)
        let undone = clf(decision("FwdNoClamp", saturation: 0.75) + decision("RevNoClamp", saturation: 0.75))
        #expect(largestError(try evaluate(undone, extended), extended) < 1e-6)
    }

    @Test func unsupportedNodesAndMalformedXMLFailClearly() {
        func message(_ data: Data) -> String {
            do {
                _ = try StyleCLF.parse(data)
                return "no error"
            } catch { return error.localizedDescription }
        }
        #expect(message(clf(node("FixedFunction", "", #"style="ACES_Glow_03""#))).contains("FixedFunction"))
        for malformed in [#"<ProcessList id="broken"><Matrix><Array dim="3 3">1 0 0"#, "<ProcessList/> <ProcessList/>"] {
            #expect(message(Data(malformed.utf8)).contains("Malformed"))
        }
        for invalid in [
            Data("<NotAProcessList/>".utf8),
            clf(node("Matrix", #"<Array dim="3 3">1 0 0 0 1</Array>"#)),
            clf(node("LUT1D", #"<Array dim="2 1">0 1</Array>"#, #"halfDomain="true""#)),
        ] {
            #expect(throws: LuttyError.self) { try StyleCLF.parse(invalid) }
        }
    }
}

private func grey(_ value: Double) -> SIMD3<Double> { SIMD3(repeating: value) }
