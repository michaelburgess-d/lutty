import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd
@testable import LuttyCore

private func makeRow(_ pixels: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                   format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func renderRow(_ image: CIImage, engine: GradeEngine = GradeEngine()) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "LuttyLUTTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeXMP(_ body: String, attributes: String = "") -> Data {
    let xml = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" \(attributes)>
          \(body)
        </rdf:Description>
      </rdf:RDF>
    </x:xmpmeta>
    """
    return Data(xml.utf8)
}

private func dtHex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

private func dtLE(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
}

private func dtPlugin(num: Int, op: String, version: Int, params: Data, enabled: Int = 1,
                      blend: String = "") -> String {
    """
    <plugin>
      <num>\(num)</num>
      <module>\(version)</module>
      <operation>\(op)</operation>
      <op_params>\(dtHex(params))</op_params>
      <enabled>\(enabled)</enabled>
      <blendop_params>\(blend)</blendop_params>
      <blendop_version>11</blendop_version>
      <multi_priority>0</multi_priority>
      <multi_name></multi_name>
    </plugin>
    """
}

private func dtStyle(_ plugins: [String], name: String = "test") -> Data {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <darktable_style version="1.0">
      <info><name>\(name)</name><description></description></info>
      <style>\(plugins.joined())</style>
    </darktable_style>
    """
    return Data(xml.utf8)
}

private func cpuTetrahedral(_ table: [SIMD3<Double>], size: Int, rgb: SIMD3<Double>) -> SIMD3<Double> {
    let x = simd_clamp(rgb, .zero, .one) * Double(size - 1)
    let lo = SIMD3<Int>(min(Int(floor(x.x)), size - 2),
                        min(Int(floor(x.y)), size - 2),
                        min(Int(floor(x.z)), size - 2))
    let d = x - SIMD3<Double>(Double(lo.x), Double(lo.y), Double(lo.z))
    func at(_ ix: Int, _ iy: Int, _ iz: Int) -> SIMD3<Double> {
        table[ix + size * (iy + size * iz)]
    }
    let first: SIMD3<Int>, second: SIMD3<Int>, w: SIMD3<Double>
    if d.x >= d.y && d.y >= d.z {
        first = SIMD3(1, 0, 0); second = SIMD3(1, 1, 0); w = SIMD3(d.x, d.y, d.z)
    } else if d.x >= d.z && d.z >= d.y {
        first = SIMD3(1, 0, 0); second = SIMD3(1, 0, 1); w = SIMD3(d.x, d.z, d.y)
    } else if d.y >= d.x && d.x >= d.z {
        first = SIMD3(0, 1, 0); second = SIMD3(1, 1, 0); w = SIMD3(d.y, d.x, d.z)
    } else if d.y >= d.z && d.z >= d.x {
        first = SIMD3(0, 1, 0); second = SIMD3(0, 1, 1); w = SIMD3(d.y, d.z, d.x)
    } else if d.z >= d.x && d.x >= d.y {
        first = SIMD3(0, 0, 1); second = SIMD3(1, 0, 1); w = SIMD3(d.z, d.x, d.y)
    } else {
        first = SIMD3(0, 0, 1); second = SIMD3(0, 1, 1); w = SIMD3(d.z, d.y, d.x)
    }
    let a = at(lo.x, lo.y, lo.z)
    let b = at(lo.x + first.x, lo.y + first.y, lo.z + first.z)
    let c = at(lo.x + second.x, lo.y + second.y, lo.z + second.z)
    let d111 = at(lo.x + 1, lo.y + 1, lo.z + 1)
    return a + w.x * (b - a) + w.y * (c - b) + w.z * (d111 - c)
}

@Suite(.fastTest, .timeLimit(.minutes(1))) struct LUTImportTests {
    // MARK: - Interpolation & Core LUT Accuracy

    @Test func tetrahedralInterpolationMatchesCPUReference() throws {
        let size = 17
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        func nextDouble() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        }

        var table: [SIMD3<Double>] = []
        table.reserveCapacity(size * size * size)
        var lines = ["TITLE \"Random17\"", "LUT_3D_SIZE \(size)"]
        lines.reserveCapacity(size * size * size + 2)
        for _ in 0..<(size * size * size) {
            let rgb = SIMD3(nextDouble(), nextDouble(), nextDouble())
            table.append(rgb)
            lines.append(String(format: "%.6f %.6f %.6f", rgb.x, rgb.y, rgb.z))
        }
        let cube = try Cube(text: lines.joined(separator: "\n"), name: "Random17")
        let samples: [SIMD3<Float>] = (0..<64).map { _ in
            SIMD3(Float(nextDouble()), Float(nextDouble()), Float(nextDouble()))
        }
        let rendered = renderRow(cube.apply(to: makeRow(samples)))
        for (input, actual) in zip(samples, rendered) {
            let expected = cpuTetrahedral(table, size: size, rgb: SIMD3(Double(input.x), Double(input.y), Double(input.z)))
            let diff = simd_reduce_max(simd_abs(actual - SIMD3(Float(expected.x), Float(expected.y), Float(expected.z))))
            #expect(diff < 0.0002)
        }
    }

    // MARK: - Finding #2: Lightroom Temperature

    @Test func xmpDaylightTemperatureGivesNoBlueCastAndIncrementalShifts() throws {
        // 5500 K daylight preset with Tint=+10 + Contrast2012=+15 must NOT produce a blue cast on neutral grey.
        let daylightData = writeXMP("", attributes: """
            crs:ProcessVersion="15.4" crs:WhiteBalance="Custom"
            crs:Temperature="5500" crs:Tint="+10" crs:Contrast2012="+15"
            """)
        let daylight = try StylePresets.xmp(daylightData, name: "Daylight")
        let grey = renderRow(daylight.apply(to: makeRow([SIMD3(repeating: 0.5)])))[0]
        #expect(abs(grey.x - grey.y) < 0.001)
        #expect(abs(grey.y - grey.z) < 0.001)
        #expect(!daylight.applied.contains("Temperature"))
        #expect(daylight.skipped.contains(where: { $0.localizedCaseInsensitiveContains("White balance") }))

        // Absolute 2850 K tungsten preset also must NOT saturate blue on rendered grey.
        let tungstenData = writeXMP("", attributes: """
            crs:ProcessVersion="15.4" crs:Temperature="2850" crs:Contrast2012="+10"
            """)
        let tungsten = try StylePresets.xmp(tungstenData, name: "Tungsten")
        let tungstenGrey = renderRow(tungsten.apply(to: makeRow([SIMD3(repeating: 0.5)])))[0]
        #expect(abs(tungstenGrey.x - tungstenGrey.z) < 0.001)

        // Preset with ONLY absolute Temperature/Tint has no relative effect and is rejected.
        let tempOnly = writeXMP("", attributes: #"crs:ProcessVersion="15.4" crs:Temperature="5500" crs:Tint="+10""#)
        do {
            _ = try StylePresets.xmp(tempOnly, name: "TempOnly")
            Issue.record("An absolute white-balance-only preset was accepted.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription.contains("Absolute white balance"))
        }

        // IncrementalTemperature and IncrementalTint ARE relative shifts.
        let warmData = writeXMP("", attributes: #"crs:ProcessVersion="15.4" crs:IncrementalTemperature="+60""#)
        let warm = try StylePresets.xmp(warmData, name: "Warm")
        let warmGrey = renderRow(warm.apply(to: makeRow([SIMD3(repeating: 0.5)])))[0]
        #expect(warmGrey.x > warmGrey.y && warmGrey.y > warmGrey.z)
        #expect(warm.applied.contains("IncrementalTemperature"))

        let coolData = writeXMP("", attributes: #"crs:ProcessVersion="15.4" crs:IncrementalTemperature="-60""#)
        let cool = try StylePresets.xmp(coolData, name: "Cool")
        let coolGrey = renderRow(cool.apply(to: makeRow([SIMD3(repeating: 0.5)])))[0]
        #expect(coolGrey.z > coolGrey.y && coolGrey.y > coolGrey.x)

        let tintData = writeXMP("", attributes: #"crs:IncrementalTint="+50""#)
        let tinted = try StylePresets.xmp(tintData, name: "Tint")
        let tintedGrey = renderRow(tinted.apply(to: makeRow([SIMD3(repeating: 0.5)])))[0]
        #expect(tinted.applied == ["IncrementalTint"])
        #expect(tintedGrey.x > tintedGrey.y && tintedGrey.z > tintedGrey.y)
    }

    // MARK: - Finding #3: .3dl depth inference & <3DLUT> header

    @Test func threeDLInfersBitDepthAndSkipsAngleBracketHeaders() throws {
        func build3DL(size: Int, maxOut: Int, header: String = "") -> String {
            var lines: [String] = []
            if !header.isEmpty { lines.append(header) }
            let mesh = (0..<size).map { Int(round(Double($0) / Double(size - 1) * 1023.0)) }
            lines.append(mesh.map(String.init).joined(separator: " "))
            for r in 0..<size {
                for g in 0..<size {
                    for b in 0..<size {
                        let ro = Int(round(Double(r) / Double(size - 1) * Double(maxOut)))
                        let go = Int(round(Double(g) / Double(size - 1) * Double(maxOut)))
                        let bo = Int(round(Double(b) / Double(size - 1) * Double(maxOut)))
                        lines.append("\(ro) \(go) \(bo)")
                    }
                }
            }
            return lines.joined(separator: "\n")
        }

        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sample = [SIMD3<Float>(0.45, 0.45, 0.45), SIMD3<Float>(0.2, 0.7, 0.9)]

        for (label, maxOut, header) in [
            ("8bit", 255, ""),
            ("10bit", 1023, "<3DLUT>"),
            ("12bit", 4095, ""),
            ("16bit", 65535, "<3DLUT>"),
        ] {
            let url = tmp.appending(path: "\(label).3dl")
            try build3DL(size: 5, maxOut: maxOut, header: header).write(to: url, atomically: true, encoding: .utf8)
            let cube = try Cube(file: url)
            #expect(cube.kind == .threeDL)
            let out = renderRow(cube.apply(to: makeRow(sample)))
            #expect(simd_reduce_max(simd_abs(out[0] - sample[0])) < 0.005)
            #expect(simd_reduce_max(simd_abs(out[1] - sample[1])) < 0.005)
        }
    }

    // MARK: - Finding #4: .cube fast byte-level parser & async load

    @Test func cube65PointLoadsAsynchronously() async throws {
        let n = 65
        var bytes: [UInt8] = []
        bytes.reserveCapacity(n * n * n * 28)
        bytes.append(contentsOf: "TITLE \"Bench65\"\nLUT_3D_SIZE 65\n".utf8)
        let stepStrings = (0..<n).map { String(format: "%.6f", Float($0) / Float(n - 1)) }
        let stepBytes = stepStrings.map { Array($0.utf8) }
        let space: UInt8 = 0x20
        let newline: UInt8 = 0x0A
        for b in 0..<n {
            let bs = stepBytes[b]
            for g in 0..<n {
                let gs = stepBytes[g]
                for r in 0..<n {
                    bytes.append(contentsOf: stepBytes[r])
                    bytes.append(space)
                    bytes.append(contentsOf: gs)
                    bytes.append(space)
                    bytes.append(contentsOf: bs)
                    bytes.append(newline)
                }
            }
        }
        let data = Data(bytes)

        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appending(path: "bench65.cube")
        try data.write(to: file)
        let loaded = try await Cube.load(file: file)
        #expect(loaded.title == "Bench65")
        #expect(loaded.metadata?.cubeSize == n)
        let probe = SIMD3<Float>(0.23, 0.57, 0.89)
        let out = renderRow(loaded.apply(to: makeRow([probe])))[0]
        #expect(simd_reduce_max(simd_abs(out - probe)) < 0.0005)
    }

    // MARK: - Finding #5: .cube variants

    @Test func cubeSupportsShaperPlus3DVideoRangeUnknownKeywordsAndNonUTF8() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Resolve 1D shaper (x -> x^2 on 17 entries) + 3D cube (swaps R and G).
        var shaperLines = [
            "# Resolve shaper + 3D LUT",
            "TITLE \"ShaperSwap\" # \"description\"",
            "LUT_1D_SIZE 17",
            "LUT_1D_INPUT_RANGE 0.25 0.75",
            "LUT_3D_SIZE 2",
            "LUT_3D_INPUT_RANGE 0.0 0.625",
            "CREATED_BY \"DaVinci Resolve\"",
            "LUT_3D_OUTPUT_RANGE 0.0 1.0",
        ]
        for i in 0..<17 {
            let x = Float(i) / 16.0
            let y = x * x
            shaperLines.append(String(format: "%.6f %.6f %.6f", y, y, y))
        }
        // 2x2x2 3D table swapping R and G (red-fastest):
        for b in 0...1 {
            for g in 0...1 {
                for r in 0...1 {
                    shaperLines.append("\(g) \(r) \(b)")
                }
            }
        }
        let shaperCube = try Cube(text: shaperLines.joined(separator: "\n"), name: "fallback")
        #expect(shaperCube.title == "ShaperSwap")
        #expect(shaperCube.kind == .cube)
        #expect(shaperCube.canBeTechnical)
        #expect(shaperCube.metadata?.shaperSize == 17)
        #expect(shaperCube.metadata?.cubeSize == 2)
        #expect(shaperCube.metadata?.comments == ["Resolve shaper + 3D LUT"])
        let input = SIMD3<Float>(0.5, 0.625, 0.375)
        let shaperOut = renderRow(shaperCube.apply(to: makeRow([input])))[0]
        // The first range normalizes to (0.5, 0.75, 0.25) before squaring.
        // The second range divides by 0.625 before the 3D table swaps red and green.
        #expect(simd_reduce_max(simd_abs(shaperOut - SIMD3(0.9, 0.4, 0.1))) < 0.002)

        // 2. LUT_IN_VIDEO_RANGE + LUT_OUT_VIDEO_RANGE on an identity cube must round-trip to identity.
        let videoIdentityText = """
        TITLE "VideoIdentity"
        LUT_IN_VIDEO_RANGE
        LUT_OUT_VIDEO_RANGE
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let videoIdentity = try Cube(text: videoIdentityText, name: "VI")
        #expect(videoIdentity.metadata?.inVideoRange == true)
        #expect(videoIdentity.metadata?.outVideoRange == true)
        let ramp = [SIMD3<Float>(0, 0, 0), SIMD3(0.25, 0.5, 0.75), SIMD3(1, 1, 1)]
        let videoOut = renderRow(videoIdentity.apply(to: makeRow(ramp)))
        for (expected, actual) in zip(ramp, videoOut) {
            #expect(simd_reduce_max(simd_abs(actual - expected)) < 0.001)
        }

        // 3. LUT_OUT_VIDEO_RANGE alone expands legal [64/1023, 940/1023] back to full [0, 1].
        let lo = 64.0 / 1023.0
        let hi = 940.0 / 1023.0
        let outVideoText = """
        LUT_OUT_VIDEO_RANGE
        LUT_1D_SIZE 2
        \(lo) \(lo) \(lo)
        \(hi) \(hi) \(hi)
        """
        let outVideoCube = try Cube(text: outVideoText, name: "OutVideo")
        let outVideoRendered = renderRow(outVideoCube.apply(to: makeRow([SIMD3(0, 0, 0), SIMD3(0.5, 0.5, 0.5), SIMD3(1, 1, 1)])))
        #expect(simd_reduce_max(simd_abs(outVideoRendered[0] - SIMD3<Float>.zero)) < 0.001)
        #expect(simd_reduce_max(simd_abs(outVideoRendered[1] - SIMD3(repeating: 0.5))) < 0.001)
        #expect(simd_reduce_max(simd_abs(outVideoRendered[2] - .one)) < 0.001)

        // 4. Non-UTF-8 Latin-1 comment (0xA9 copyright) + UTF-16 LE BOM .cube file.
        var latin1 = Data("# ".utf8)
        latin1.append(0xA9) // Latin-1 ©
        latin1.append(Data(" 2026 Studio\nTITLE \"Caf".utf8))
        latin1.append(0xE9) // Latin-1 é
        latin1.append(Data("\"\nDOMAIN_MIN 0.1 0.1 0.1\nDOMAIN_MAX 0.9 0.9 0.9\nLUT_1D_SIZE 2\n0 0 0\n1 1 1\n".utf8))
        let latin1URL = tmp.appending(path: "latin1.cube")
        try latin1.write(to: latin1URL)
        let latin1Cube = try Cube(file: latin1URL)
        #expect(latin1Cube.title == "Café")
        #expect(latin1Cube.metadata?.comments == ["© 2026 Studio"])
        #expect(latin1Cube.metadata?.domainMin == SIMD3(0.1, 0.1, 0.1))
        #expect(latin1Cube.metadata?.domainMax == SIMD3(0.9, 0.9, 0.9))
        let domainProbe = SIMD3<Float>(0.1, 0.3, 0.9)
        let domainOut = renderRow(latin1Cube.apply(to: makeRow([domainProbe])))[0]
        #expect(simd_reduce_max(simd_abs(domainOut - SIMD3(0, 0.25, 1))) < 0.002)

        let utf16Body = "TITLE \"UTF16\"\nLUT_1D_SIZE 2\n0 0 0\n1 1 1\n"
        var utf16Data = Data([0xFF, 0xFE])
        for unit in utf16Body.utf16 {
            var le = unit.littleEndian
            withUnsafeBytes(of: &le) { utf16Data.append(contentsOf: $0) }
        }
        let utf16URL = tmp.appending(path: "utf16.cube")
        try utf16Data.write(to: utf16URL)
        let utf16Cube = try Cube(file: utf16URL)
        #expect(utf16Cube.title == "UTF16")
        #expect(utf16Cube.kind == .cube1D)

        let numbers = try Cube(text: "LUT_1D_SIZE +2\r\n+.0\t-0.0 0e-5\r1e0 +1E+0 1.000000000000000000\n",
                               name: "Decimal spellings")
        let probe = SIMD3<Float>(0.25, 0.5, 0.75)
        let numberOut = renderRow(numbers.apply(to: makeRow([probe])))[0]
        #expect(simd_reduce_max(simd_abs(numberOut - probe)) < 0.002)
    }

    // MARK: - Finding #6: Legacy PV2003 / PV2010 keys

    @Test func xmpLegacyProcessVersionUsesLegacyDefaultsAndMeanings() throws {
        // PV2010 default values (Contrast=+25, Shadows=5, Brightness=+50) are neutral and rejected as no-op.
        let pv2010Defaults = writeXMP("", attributes: """
            crs:ProcessVersion="5.7" crs:Exposure="0.00" crs:Contrast="+25" crs:Shadows="5" crs:Brightness="+50"
            """)
        #expect(throws: LuttyError.self) {
            _ = try StylePresets.xmp(pv2010Defaults, name: "PV2010Defaults")
        }

        // PV2010 defaults + Exposure=+0.5 must match Exposure=+0.5 alone (no stray contrast/shadow shift).
        let pv2010PlusExp = writeXMP("", attributes: """
            crs:ProcessVersion="5.7" crs:Exposure="+0.5" crs:Contrast="+25" crs:Shadows="5" crs:Brightness="+50"
            """)
        let pv2010ExpOnly = writeXMP("", attributes: #"crs:ProcessVersion="5.7" crs:Exposure="+0.5""#)
        let c1 = try StylePresets.xmp(pv2010PlusExp, name: "WithDefaults")
        let c2 = try StylePresets.xmp(pv2010ExpOnly, name: "ExpOnly")
        let probe = [SIMD3<Float>(0.1, 0.1, 0.1), SIMD3(0.5, 0.5, 0.5)]
        let out1 = renderRow(c1.apply(to: makeRow(probe)))
        let out2 = renderRow(c2.apply(to: makeRow(probe)))
        #expect(simd_reduce_max(simd_abs(out1[0] - out2[0])) < 0.0005)
        #expect(simd_reduce_max(simd_abs(out1[1] - out2[1])) < 0.0005)

        // Legacy Shadows > 5 clips/darkens blacks (opposite of PV2012 Shadows2012 which lifts shadows).
        let legacyBlackClip = try StylePresets.xmp(
            writeXMP("", attributes: #"crs:ProcessVersion="5.0" crs:Shadows="35""#),
            name: "LegacyClip"
        )
        let dark = renderRow(legacyBlackClip.apply(to: makeRow([SIMD3(repeating: 0.15)])))[0]
        #expect(abs(dark.x) < 0.001)

        let mixedVersion = try StylePresets.xmp(writeXMP("""
            <crs:ToneCurve>
              <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>128, 200</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
            </crs:ToneCurve>
            """, attributes: #"crs:Exposure2012="+0.5" crs:Exposure="-2" crs:Shadows="35""#), name: "Mixed")
        #expect(mixedVersion.applied == ["Exposure2012"])
        let mixedOut = renderRow(mixedVersion.apply(to: makeRow(probe)))
        for (actual, expected) in zip(mixedOut, out2) {
            #expect(simd_reduce_max(simd_abs(actual - expected)) < 0.0005)
        }
    }

    // MARK: - Finding #7: Honest partial presets, B&W + Mix, and HSL

    @Test func presetsSupportBlackAndWhiteHSLAndRejectNoOpFiles() throws {
        let patches: [SIMD3<Float>] = [
            SIMD3(0.85, 0.15, 0.15), // red
            SIMD3(0.15, 0.25, 0.85), // blue
            SIMD3(0.50, 0.50, 0.50), // neutral grey
        ]

        // 1. XMP ConvertToGrayscale renders monochrome.
        let bw = try StylePresets.xmp(
            writeXMP("", attributes: #"crs:ProcessVersion="15.4" crs:ConvertToGrayscale="True""#),
            name: "BW"
        )
        let bwOut = renderRow(bw.apply(to: makeRow(patches)))
        for px in bwOut {
            #expect(abs(px.x - px.y) < 0.002)
            #expect(abs(px.y - px.z) < 0.002)
        }
        #expect(bw.applied.contains("Black & White"))

        // 2. XMP B&W Mix brightens red and darkens blue while keeping neutral grey untouched.
        let bwMix = try StylePresets.xmp(
            writeXMP("", attributes: """
                crs:ProcessVersion="15.4" crs:ConvertToGrayscale="True"
                crs:GrayMixerRed="+100" crs:GrayMixerBlue="-80"
                """),
            name: "BWMix"
        )
        let bwMixOut = renderRow(bwMix.apply(to: makeRow(patches)))
        #expect(abs(bwMixOut[0].x - bwMixOut[0].y) < 0.002)
        #expect(bwMixOut[0].x > bwOut[0].x + 0.15) // red brightened
        #expect(bwMixOut[1].x < bwOut[1].x - 0.10) // blue darkened
        #expect(abs(bwMixOut[2].x - 0.50) < 0.005) // neutral untouched

        // 3. XMP 8-band HSL-only preset with default linear ToneCurvePV2012 applies HSL and drops identity curve.
        let hslData = writeXMP("""
            <crs:ToneCurvePV2012>
              <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
            </crs:ToneCurvePV2012>
            """, attributes: """
            crs:Version="15.4" crs:ProcessVersion="15.4" crs:HasSettings="True"
            crs:SaturationAdjustmentRed="-100" crs:LuminanceAdjustmentBlue="-80"
            """)
        let hsl = try StylePresets.xmp(hslData, name: "HSL")
        #expect(hsl.applied.contains("HSL"))
        #expect(!hsl.applied.contains("ToneCurvePV2012"))
        #expect(!hsl.skipped.contains("Version"))
        #expect(!hsl.skipped.contains("ProcessVersion"))
        let hslOut = renderRow(hsl.apply(to: makeRow(patches)))
        // Red is desaturated to near-grey.
        #expect(abs(hslOut[0].x - hslOut[0].y) < 0.02 && abs(hslOut[0].y - hslOut[0].z) < 0.02)
        // Blue remains blue and is darkened.
        #expect(hslOut[1].z > hslOut[1].x + 0.25 && hslOut[1].z < patches[1].z - 0.10)
        // Neutral grey is untouched.
        #expect(simd_reduce_max(simd_abs(hslOut[2] - patches[2])) < 0.005)

        // 4. Unsupported-only XMP (Presence only + identity curve) is rejected with clear feature name.
        let presenceOnly = writeXMP("""
            <crs:ToneCurvePV2012>
              <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
            </crs:ToneCurvePV2012>
            """, attributes: #"crs:ProcessVersion="15.4" crs:Clarity2012="+40""#)
        do {
            _ = try StylePresets.xmp(presenceOnly, name: "PresenceOnly")
            Issue.record("A preset containing only Clarity was accepted.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription.contains("Presence"))
        }

        // 5. Default PP3 (zero sliders, Curve=0;, disabled Lab) is rejected.
        let defaultPP3 = """
        [Version]
        AppVersion=5.10
        [Exposure]
        Compensation=0
        Contrast=0
        Saturation=0
        Curve=0;
        [Lab]
        Enabled=false
        Lightness=10
        """
        #expect(throws: LuttyError.self) {
            _ = try StylePresets.pp3(defaultPP3, name: "DefaultPP3")
        }

        // 6. PP3 [Black & White] Enabled=true renders monochrome.
        let bwPP3 = try StylePresets.pp3("""
        [Black & White]
        Enabled=true
        Method=Desaturation
        MixerRed=100
        MixerGreen=0
        MixerBlue=0
        """, name: "PP3BW")
        let bwPP3Out = renderRow(bwPP3.apply(to: makeRow(patches)))
        #expect(abs(bwPP3Out[0].x - bwPP3Out[0].y) < 0.002 && abs(bwPP3Out[0].y - bwPP3Out[0].z) < 0.002)
        #expect(bwPP3.applied.contains("Black & White"))
        // RawTherapee Desaturation keeps CIELAB L, that is linear Rec.709 luminance.
        #expect(simd_reduce_max(simd_abs(bwPP3Out[0] - SIMD3(repeating: 0.412172))) < 0.003)
        #expect(simd_reduce_max(simd_abs(bwPP3Out[2] - patches[2])) < 0.002)
        let bwWithCurves = try StylePresets.pp3("""
        [Black & White]
        Enabled=true
        [RGB Curves]
        Enabled=true
        rcurve=1;0;0;0.5;0.8;1;1;
        """, name: "Monochrome after RGB curves")
        let bwMid = renderRow(bwWithCurves.apply(to: makeRow([patches[2]])))[0]
        #expect(bwWithCurves.applied == ["Black & White", "RGB Curves"])
        #expect(simd_reduce_max(simd_abs(bwMid - SIMD3(repeating: 0.577741))) < 0.003)


        do {
            _ = try StylePresets.pp3("[HSV Equalizer]\nEnabled=true\nSCurve=1;0;0.75;0.5;0.5;\n",
                                     name: "HSV")
            Issue.record("A preset containing only an unsupported HSV Equalizer was accepted.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription.contains("HSV Equalizer"))
        }
        #expect(throws: LuttyError.self) {
            _ = try StylePresets.pp3("[Exposure]\nCurve=nan;0;0;1;1;\n", name: "Malformed")
        }
    }

    @Test(arguments: ["1e20", "1.5"])
    func pp3ReportsUnsupportedCurveTags(tag: String) throws {
        let folder = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "curve.pp3")
        let contents = "[Exposure]\nCurve=\(tag);0;0;1;1;\n"
        let diagnostic = "Exposure.Curve (unsupported curve type \(tag))"

        try contents.write(to: file, atomically: true, encoding: .utf8)
        do {
            _ = try Cube(file: file)
            Issue.record("An unsupported curve without a usable adjustment imported.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription.contains(diagnostic))
        }

        try (contents + "Compensation=1\n").write(to: file, atomically: true, encoding: .utf8)
        let partial = try Cube(file: file)
        #expect(partial.applied == ["Exposure.Compensation"])
        #expect(partial.skipped.contains(diagnostic))
    }

    @Test func pp3MixerRequiresThreeFieldsAndRendersSignedWeightsInPreviewAndExport() throws {
        let folder = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "mixer.pp3")
        let exposure = "[Exposure]\nCompensation=1\n"
        let baseline = try StylePresets.pp3(exposure, name: "Exposure")
        func loadMixer(red: String) throws -> Cube {
            let mixer = """
            [Channel Mixer]
            Enabled=true
            Red=\(red)
            Green=0;1000;0
            Blue=0;0;1000;
            """
            try (exposure + mixer).write(to: file, atomically: true, encoding: .utf8)
            return try Cube(file: file)
        }

        let engine = GradeEngine()
        let pixel = makeRow([SIMD3(0.25, 0.5, 0.4)])
        let expected = renderRow(baseline.apply(to: pixel), engine: engine)[0]
        for red in ["1000;bad;-200;0;", "1000;;-200;0;"] {
            let partial = try loadMixer(red: red)
            #expect(partial.applied == ["Exposure.Compensation"])
            #expect(partial.skipped.contains("Channel Mixer (invalid rows)"))
            let rendered = renderRow(partial.apply(to: pixel), engine: engine)[0]
            #expect(simd_reduce_max(simd_abs(rendered - expected)) < 0.001)
        }

        let valid = try loadMixer(red: "1000;-200;0;")
        #expect(valid.applied == ["Channel Mixer", "Exposure.Compensation"])
        #expect(valid.skipped.isEmpty)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 36)
        let source = pixel.clampedToExtent().cropped(to: bounds)
        let plan = ProductionExport.Plan(
            width: 64, height: 36, crop: bounds, normalizedCrop: CropGeometry.full, codec: "h264", container: "mp4",
            backend: "avfoundation", preservesAlpha: false, jpegBackground: nil, framesPerSecond: 24, frameRate: nil,
            regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
            jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
        )
        var grade = Grade()
        grade.autoMode = .off
        grade.look = valid
        let preview = ProductionExport.renderPreview(source, plan: plan, grade: grade, engine: engine)
        let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
        grade.look = baseline
        let unmixed = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
        let sample = CGRect(x: 0, y: 0, width: 1, height: 1)
        let previewPixel = renderRow(preview.cropped(to: sample), engine: engine)[0]
        let exportPixel = renderRow(export.cropped(to: sample), engine: engine)[0]
        let unmixedPixel = renderRow(unmixed.cropped(to: sample), engine: engine)[0]
        #expect(simd_reduce_max(simd_abs(previewPixel - exportPixel)) < 0.001)
        #expect(exportPixel.x < unmixedPixel.x - 0.02)
    }

    @Test func cubeRejectsFiniteRowsOutsideRendererRange() throws {
        let folder = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "curve.cube")
        let endpoint = "3e38"
        let magnitude = try #require(Float(endpoint))
        #expect(magnitude.isFinite)
        for size in ["LUT_1D_SIZE 2", "LUT_3D_SIZE 2"] {
            let low = "-\(endpoint) -\(endpoint) -\(endpoint)"
            let high = "\(endpoint) \(endpoint) \(endpoint)"
            let rows = Array(repeating: [low, high], count: size.hasPrefix("LUT_1D") ? 1 : 4).flatMap { $0 }
            try ([size] + rows).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            do {
                _ = try Cube(file: file, cache: nil)
                Issue.record("A table whose finite rows exceed the supported numeric range imported.")
            } catch let error as LuttyError {
                #expect(error.localizedDescription.contains("RGB values exceed the LUT renderer's supported numeric range"))
            }
        }

        try "LUT_1D_SIZE 2\n0.25 0.25 0.25\n0.75 0.75 0.75\n".write(to: file, atomically: true, encoding: .utf8)
        let curve = try Cube(file: file, cache: nil)
        let samples = renderRow(curve.apply(to: makeRow([.zero, SIMD3(repeating: 0.5), .one])))
        for (output, expected) in zip(samples, [Float(0.25), 0.5, 0.75]) {
            #expect(simd_reduce_max(simd_abs(output - SIMD3(repeating: expected))) < 0.001)
        }
    }

    // MARK: - Finding #8: Natural cubic spline, per-channel R/G/B, and PP3 control cage

    @Test func toneCurvesUseNaturalCubicSplinesAndSupportPerChannelRGB() throws {
        // 1. Adobe and RawTherapee type 1 curves are natural cubic splines (preset-spec TV-2).
        let sPoints: [SIMD2<Float>] = [
            SIMD2(0, 0),
            SIMD2(64.0 / 255.0, 38.0 / 255.0),
            SIMD2(191.0 / 255.0, 217.0 / 255.0),
            SIMD2(1, 1),
        ]
        let samples = try #require(StyleTable.sampleCurve(sPoints, count: 4096))
        // Passes through interior knots.
        let knot1Idx = Int(round((64.0 / 255.0) * 4095.0))
        let knot2Idx = Int(round((191.0 / 255.0) * 4095.0))
        #expect(abs(samples[knot1Idx] - 38.0 / 255.0) < 0.001)
        #expect(abs(samples[knot2Idx] - 217.0 / 255.0) < 0.001)
        // Smooth C1 derivative across knot 1 (no jump from 0.59 to 1.41!).
        let dx = 1.0 / 4095.0
        let leftSlope = Double(samples[knot1Idx] - samples[knot1Idx - 1]) / dx
        let rightSlope = Double(samples[knot1Idx + 1] - samples[knot1Idx]) / dx
        #expect(abs(leftSlope - rightSlope) < 0.05)
        let tv2 = try #require(StyleTable.sampleCurve(
            ([SIMD2(0, 0), SIMD2(64, 48), SIMD2(192, 208), SIMD2(255, 255)] as [SIMD2<Float>]).map { $0 / 255 },
            count: 256))
        #expect(abs(tv2[32] - 0.082306) < 1e-5)
        #expect(abs(tv2[224] - 0.920777) < 1e-5)

        // 2. XMP per-channel R/G/B curves.
        let rgbCurveXMP = writeXMP("""
            <crs:ToneCurvePV2012Red>
              <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>128, 170</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
            </crs:ToneCurvePV2012Red>
            <crs:ToneCurvePV2012Green>
              <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
            </crs:ToneCurvePV2012Green>
            <crs:ToneCurvePV2012Blue>
              <rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>128, 90</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq>
            </crs:ToneCurvePV2012Blue>
            """, attributes: #"crs:ProcessVersion="15.4""#)
        let rgbCurve = try StylePresets.xmp(rgbCurveXMP, name: "RGBCurves")
        #expect(rgbCurve.applied.contains("ToneCurvePV2012Red"))
        #expect(rgbCurve.applied.contains("ToneCurvePV2012Blue"))
        #expect(!rgbCurve.applied.contains("ToneCurvePV2012Green")) // identity dropped
        let mid = renderRow(rgbCurve.apply(to: makeRow([SIMD3(repeating: 128.0 / 255.0)])))[0]
        #expect(abs(mid.x - 170.0 / 255.0) < 0.003)
        #expect(abs(mid.y - 128.0 / 255.0) < 0.003)
        #expect(abs(mid.z - 90.0 / 255.0) < 0.003)

        // RawTherapee tone curves run in sRGB gamma: sRGB 0.25 is Rec.709 0.188693, and sRGB 0.15 is 0.088318.
        let pp3Spline = try StylePresets.pp3("[Exposure]\nCurve=1;0;0;0.25;0.15;0.75;0.85;1;1;\n", name: "Spline")
        let spline = renderRow(pp3Spline.apply(to: makeRow([SIMD3(repeating: 0.188693)])))[0]
        #expect(abs(spline.x - 0.088318) < 0.003)

        // Type 3 is a control cage: it does not pass through (0.25, 0.15) but reaches 0.2 there
        // (sRGB 0.2 is Rec.709 0.138109).
        let pp3ControlCage = try StylePresets.pp3(
            "[Exposure]\nCurve=3;0;0;0.25;0.15;0.75;0.85;1;1;\n", name: "Control cage")
        #expect(pp3ControlCage.applied == ["Exposure.Curve"])
        #expect(pp3ControlCage.skipped.isEmpty)
        let cage = renderRow(pp3ControlCage.apply(to: makeRow([SIMD3(repeating: 0.188693)])))[0]
        #expect(abs(cage.x - 0.138109) < 0.003)
        let withContrast = try StylePresets.pp3(
            "[Exposure]\nCurve=3;0;0;0.25;0.15;0.75;0.85;1;1;\nContrast=10\n", name: "Cage and contrast")
        #expect(withContrast.applied == ["Exposure.Contrast", "Exposure.Curve"])
        #expect(withContrast.approximated.contains { $0.hasPrefix("Exposure.Contrast") })
    }

    // MARK: - Finding #9: darktable pipeline order, exposure v3, black clamp, lut3d colorspace/formats

    @Test func darktableAppliesPipelineOrderExposureV3BlackClampAndLut3dSafeguards() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Inverting cube so exposure -> lut3d differs clearly from lut3d -> exposure.
        let invertURL = tmp.appending(path: "invert.cube")
        try "LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n"
            .write(to: invertURL, atomically: true, encoding: .utf8)

        // exposure v6: mode=0, black=0, exposure=+1.0
        let expV6 = dtLE(0) + dtLE(Float(0).bitPattern) + dtLE(Float(1).bitPattern)
            + dtLE(Float(50).bitPattern) + dtLE(Float(-4).bitPattern) + dtLE(0)
        // lut3d v3 with an external LUT, so the keypoint and name fields are empty.
        var lut709 = Data("invert.cube".utf8)
        lut709.append(Data(count: 512 - lut709.count))
        lut709.append(dtLE(2) + dtLE(0) + dtLE(0))
        lut709.append(Data(count: 12_288 + 128))
        // colorspace=0 (sRGB): the table is indexed with sRGB-encoded values.
        var lutSRGB = Data("invert.cube".utf8)
        lutSRGB.append(Data(count: 512 - lutSRGB.count))
        lutSRGB.append(dtLE(0) + dtLE(0) + dtLE(0))
        lutSRGB.append(Data(count: 12_288 + 128))

        // 1. Pipeline order: history [exposure, lut3d] == history [lut3d, exposure].
        let styleA = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "exposure", version: 6, params: expV6),
                     dtPlugin(num: 1, op: "lut3d", version: 3, params: lut709)]),
            name: "OrderA", library: [invertURL]
        )
        let styleB = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "lut3d", version: 3, params: lut709),
                     dtPlugin(num: 1, op: "exposure", version: 6, params: expV6)]),
            name: "OrderB", library: [invertURL]
        )
        func encode709(_ linear: Float) -> Float {
            linear < 0.018 ? 4.5 * linear : 1.099 * pow(linear, 0.45) - 0.099
        }
        let orderProbe = makeRow([SIMD3(repeating: encode709(0.18))])
        let outA = renderRow(styleA.apply(to: orderProbe))[0]
        let outB = renderRow(styleB.apply(to: orderProbe))[0]
        let expected = SIMD3<Float>(repeating: 1 - encode709(0.36))
        #expect(simd_reduce_max(simd_abs(outA - expected)) < 0.001)
        #expect(simd_reduce_max(simd_abs(outB - expected)) < 0.001)
        let styleSRGB = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "exposure", version: 6, params: expV6),
                     dtPlugin(num: 1, op: "lut3d", version: 3, params: lutSRGB)]),
            name: "SRGB", library: [invertURL]
        )
        let outSRGB = renderRow(styleSRGB.apply(to: orderProbe))[0]
        #expect(simd_reduce_max(simd_abs(outSRGB - SIMD3(repeating: 0.308219))) < 0.002)

        // 2. Exposure v3 has black and exposure before the deflicker fields.
        let expV3 = [Float(0.02).bitPattern, Float(1).bitPattern, 0,
                     Float(50).bitPattern, Float(-4).bitPattern].reduce(into: Data()) { $0.append(dtLE($1)) }
        let styleV3 = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "exposure", version: 3, params: expV3)]),
            name: "ExpV3", library: []
        )
        let probes = makeRow([Float(0.02), 0.18, 0.5].map { SIMD3(repeating: encode709($0)) })
        let v3Out = renderRow(styleV3.apply(to: probes))
        let expectLinear: [Float] = [0, 1.0 / 3.0, 1]
        for (actual, expected) in zip(v3Out, expectLinear) {
            #expect(simd_reduce_max(simd_abs(actual - SIMD3(repeating: encode709(expected)))) < 0.001)
        }

        let compressedV7 = """
        <plugin><operation>exposure</operation><module>7</module><enabled>1</enabled>
        <op_params>gz01eJxjYGBg4Lq+2IaBocGegcHDCUgfYIACAEeEBEo=</op_params></plugin>
        """
        let styleV7 = try StylePresets.darktable(dtStyle([compressedV7]), name: "ExpV7", library: [])
        let v7Out = renderRow(styleV7.apply(to: probes))
        for (actual, expected) in zip(v7Out, v3Out) {
            #expect(simd_reduce_max(simd_abs(actual - expected)) < 0.001)
        }
        var deflickerV3 = expV3
        deflickerV3.replaceSubrange(8..<12, with: dtLE(1))
        #expect(throws: LuttyError.self) {
            _ = try StylePresets.darktable(
                dtStyle([dtPlugin(num: 0, op: "exposure", version: 3, params: deflickerV3)]),
                name: "DeflickerV3", library: []
            )
        }

        // 3. Exposure black <= white clamping: exposure=+1 (white=0.5) with black=0.8 must not turn frame black.
        var expOverBlack = expV6
        expOverBlack.replaceSubrange(4..<8, with: dtLE(Float(0.8).bitPattern))
        let styleClamped = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "exposure", version: 6, params: expOverBlack)]),
            name: "ClampedBlack", library: []
        )
        var expBelowWhite = expV6
        expBelowWhite.replaceSubrange(4..<8, with: dtLE(Float(0.49).bitPattern))
        let styleBelowWhite = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "exposure", version: 6, params: expBelowWhite)]),
            name: "BelowWhite", library: []
        )
        let midpoint = makeRow([SIMD3(repeating: encode709(0.495))])
        let clampedOut = renderRow(styleClamped.apply(to: midpoint))[0]
        let belowWhite = renderRow(styleBelowWhite.apply(to: midpoint))[0]
        #expect(abs(clampedOut.x - encode709(0.5)) < 0.001)
        #expect(simd_reduce_max(simd_abs(clampedOut - belowWhite)) < 0.001)

        // 4. Disabled unsupported module does NOT reject the style.
        let disabledUnsupported = try StylePresets.darktable(
            dtStyle([
                dtPlugin(num: 0, op: "exposure", version: 6, params: expV6),
                dtPlugin(num: 1, op: "sharpen", version: 1, params: Data(count: 12), enabled: 0),
            ]),
            name: "DisabledSharpen", library: []
        )
        #expect(disabledUnsupported.applied.contains("exposure"))

        // Enabled unsupported module still rejects.
        #expect(throws: LuttyError.self) {
            _ = try StylePresets.darktable(
                dtStyle([
                    dtPlugin(num: 0, op: "exposure", version: 6, params: expV6),
                    dtPlugin(num: 1, op: "sharpen", version: 1, params: Data(count: 12), enabled: 1),
                ]),
                name: "EnabledSharpen", library: []
            )
        }

        // 5. lut3d with linear Rec.2020 colorspace (4 at byte 512) is skipped.
        var lutLin2020 = Data("invert.cube".utf8)
        lutLin2020.append(Data(count: 512 - lutLin2020.count))
        lutLin2020.append(dtLE(4) + dtLE(0) + dtLE(0))
        lutLin2020.append(Data(count: 12_288 + 128))
        #expect(throws: LuttyError.self) {
            _ = try StylePresets.darktable(
                dtStyle([dtPlugin(num: 0, op: "lut3d", version: 3, params: lutLin2020)]),
                name: "Lin2020Only", library: [invertURL]
            )
        }

        // 6. lut3d resolves .3dl references too.
        let threeDLURL = tmp.appending(path: "inv.3dl")
        try "0 1023\n1023 1023 1023\n1023 1023 0\n1023 0 1023\n1023 0 0\n0 1023 1023\n0 1023 0\n0 0 1023\n0 0 0\n"
            .write(to: threeDLURL, atomically: true, encoding: .utf8)
        var lut3dl = Data("inv.3dl".utf8)
        lut3dl.append(Data(count: 512 - lut3dl.count))
        lut3dl.append(dtLE(2) + dtLE(0) + dtLE(0))
        lut3dl.append(Data(count: 12_288 + 128))
        let style3dl = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "lut3d", version: 3, params: lut3dl)]),
            name: "LUT3DL", library: [threeDLURL]
        )
        let inv3dlOut = renderRow(style3dl.apply(to: makeRow([SIMD3(0.2, 0.4, 0.8)])))[0]
        #expect(simd_reduce_max(simd_abs(inv3dlOut - SIMD3(0.8, 0.6, 0.2))) < 0.005)
    }

    @Test func darktableColorBalanceMigratesVersionOneSaturation() throws {
        let pixel = makeRow([SIMD3(0.3, 0.45, 0.55)])
        var v1 = Data(count: 96)
        v1.replaceSubrange(76..<80, with: dtLE(Float(25).bitPattern))
        var v2 = v1 + Data(count: 16)
        v2.replaceSubrange(76..<80, with: dtLE(Float(0.25).bitPattern))
        let styleV1 = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "colorbalancergb", version: 1, params: v1)]),
            name: "Version 1", library: []
        )
        let styleV2 = try StylePresets.darktable(
            dtStyle([dtPlugin(num: 0, op: "colorbalancergb", version: 2, params: v2)]),
            name: "Version 2", library: []
        )
        let outputV1 = renderRow(styleV1.apply(to: pixel))[0]
        let outputV2 = renderRow(styleV2.apply(to: pixel))[0]
        #expect(simd_reduce_max(simd_abs(outputV1 - outputV2)) < 0.001)
        #expect(outputV1.z - outputV1.x > 0.27)
    }

    @Test func darktableSkipsIncompatibleParameterRecordsAndRetainsValidModules() throws {
        let folder = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "partial.dtstyle")
        let exposure = dtLE(0) + dtLE(Float(1).bitPattern) + dtLE(0)
        let valid = dtPlugin(num: 0, op: "exposure", version: 2, params: exposure)
        var v1 = Data(count: 96)
        v1.replaceSubrange(76..<80, with: dtLE(Float(25).bitPattern))
        var v4 = v1 + Data(count: 32)
        v4.replaceSubrange(76..<80, with: dtLE(Float(0.25).bitPattern))
        let toning = [Float(0.7), 0.5, 0.2, 0.3, 0.5, 33].reduce(into: Data()) {
            $0.append(dtLE($1.bitPattern))
        }
        let lut = Data(count: 512) + dtLE(2) + dtLE(0)
        let incompletePlugins = [
            dtPlugin(num: 1, op: "colorbalancergb", version: 4, params: v1),
            dtPlugin(num: 2, op: "splittoning", version: 99, params: toning),
            dtPlugin(num: 3, op: "lut3d", version: 3, params: lut),
        ]
        let truncatedColor = "colorbalancergb (truncated v4 parameters: expected at least 128 bytes, found 96)"
        let unknownToning = "splittoning (unsupported parameter version 99)"
        let truncatedLUT = "lut3d (truncated v3 parameters: expected at least 12940 bytes, found 520)"
        try dtStyle(incompletePlugins).write(to: file)
        do {
            _ = try Cube(file: file)
            Issue.record("A style with only incompatible parameter records imported.")
        } catch let error as LuttyError {
            for reason in [truncatedColor, unknownToning, truncatedLUT] {
                #expect(error.localizedDescription.contains(reason))
            }
        }

        try dtStyle([valid] + incompletePlugins).write(to: file)
        let partial = try Cube(file: file)
        #expect(partial.applied == ["exposure"])
        #expect(partial.skipped == [truncatedColor, truncatedLUT, unknownToning])

        try dtStyle([dtPlugin(num: 0, op: "colorbalancergb", version: 4, params: v4)]).write(to: file)
        let complete = try Cube(file: file)
        #expect(complete.applied == ["colorbalancergb (global sliders)"])
        for word in [24, 29, 31] {
            var nonFiniteV4 = v4
            nonFiniteV4.replaceSubrange((word * 4)..<(word * 4 + 4), with: dtLE(Float.nan.bitPattern))
            let color = dtPlugin(num: 1, op: "colorbalancergb", version: 4, params: nonFiniteV4)
            try dtStyle([valid, color]).write(to: file)
            let partial = try Cube(file: file)
            #expect(partial.applied == ["exposure"])
            #expect(partial.skipped == ["colorbalancergb (non-finite global parameters)"])
        }
    }

    // MARK: - Finding #10: Hald level 12 & PP3 Film Simulation

    @Test func haldLevel12IsAcceptedAndAccurate() throws {
        let level = 12
        let size = level * level // 144
        let width = level * level * level // 1728
        var rgba = [UInt8](repeating: 255, count: width * width * 4)

        // Asymmetric Hald-12 transform: swap R/B and apply sqrt to G.
        let inv = 1.0 / Double(size - 1)
        for b in 0..<size {
            let bf = Double(b) * inv
            for g in 0..<size {
                let gf = sqrt(Double(g) * inv)
                let gByte = UInt8(round(gf * 255.0))
                let bByte = UInt8(round(bf * 255.0))
                let baseIdx = size * (g + size * b)
                for r in 0..<size {
                    let rf = Double(r) * inv
                    let rByte = UInt8(round(rf * 255.0))
                    let offset = (baseIdx + r) * 4
                    rgba[offset] = bByte     // output R = input B
                    rgba[offset + 1] = gByte // output G = sqrt(input G)
                    rgba[offset + 2] = rByte // output B = input R
                    rgba[offset + 3] = 255
                }
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = Data(rgba)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let cgImage = try #require(CGImage(
            width: width, height: width, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let haldURL = tmp.appending(path: "hald12.png")
        try (pngData as Data).write(to: haldURL)

        let cube = try Cube(file: haldURL)
        #expect(cube.kind == .hald)
        #expect(cube.metadata?.cubeSize == 144)

        // Probe corners, interior, and row-wrap boundaries.
        let probes: [SIMD3<Float>] = [
            SIMD3(0, 0, 0),
            SIMD3(1, 0, 0),
            SIMD3(0, 1, 0),
            SIMD3(0, 0, 1),
            SIMD3(0.25, 0.49, 0.81),
            SIMD3(Float(12) / 143.0, Float(12) / 143.0, Float(12) / 143.0),
        ]
        let rendered = renderRow(cube.apply(to: makeRow(probes)))
        for (p, actual) in zip(probes, rendered) {
            let expected = SIMD3<Float>(p.z, sqrt(p.y), p.x)
            #expect(simd_reduce_max(simd_abs(actual - expected)) < 0.006)
        }

        // Verify PP3 [Film Simulation] resolves the Hald-12 PNG from library.
        let pp3 = try StylePresets.pp3("""
        [Film Simulation]
        Enabled=true
        ClutFilename=hald12.png
        """, name: "FilmSim", library: [haldURL])
        #expect(pp3.applied.contains("Film Simulation"))
        // RawTherapee indexes the CLUT with sRGB-encoded values: R/B swap exactly, and green becomes
        // sRGB^-1(sqrt(sRGB(0.49))) = 0.702824 in Rec.709.
        let filmOut = renderRow(pp3.apply(to: makeRow([SIMD3(0.25, 0.49, 0.81)])))[0]
        #expect(simd_reduce_max(simd_abs(filmOut - SIMD3(0.81, 0.702824, 0.25))) < 0.006)
    }
}
