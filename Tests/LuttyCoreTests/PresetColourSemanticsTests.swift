import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

// Rendered colour and format semantics of imported presets and LUTs (v0.3.0 quality review P02, P03,
// P04, P07, P08, P09, P13, P14). Every case loads through the public import path (`Cube(file:)` or the
// preset parsers that path calls) and renders through `Cube.apply`, so preview and export see the result.

/// Display-referred Rec.709 rendering, as the preset tests use.
private func displayRender(_ look: Cube, _ pixels: [SIMD3<Float>]) -> [SIMD3<Float>] {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    let input = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                        bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                        format: .RGBAf, colorSpace: GradeEngine.rec709)
    let image = look.apply(to: input)
    var output = [Float](repeating: 0, count: pixels.count * 4)
    GradeEngine().context.render(image, toBitmap: &output, rowBytes: pixels.count * 16, bounds: image.extent,
                                 format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<pixels.count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

/// Unmanaged float rendering, which keeps negative and above-one values for CLF transforms.
private func rawRender(_ look: Cube, _ pixels: [SIMD3<Float>]) -> [SIMD3<Float>] {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    let input = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                        bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                        format: .RGBAf, colorSpace: nil)
    let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf.rawValue])
    var output = [Float](repeating: 0, count: pixels.count * 4)
    context.render(look.apply(to: input), toBitmap: &output, rowBytes: pixels.count * 16, bounds: input.extent,
                   format: .RGBAf, colorSpace: nil)
    return (0..<pixels.count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func within(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float) -> Bool {
    simd_reduce_max(simd_abs(a - b)) < tolerance
}

private func grey(_ value: Float) -> SIMD3<Float> { SIMD3(repeating: value) }

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "LuttyColourSemantics-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Writes a look file and loads it through the same entry point the app and CLI use.
private func importLook(_ contents: String, name: String, in folder: URL, library: [URL] = []) throws -> Cube {
    let url = folder.appending(path: name)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return try Cube(file: url, library: library, cache: nil)
}

private func lightroomPreset(_ attributes: String) throws -> Cube {
    let xml = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:ProcessVersion="15.4" \(attributes)>
        </rdf:Description>
      </rdf:RDF>
    </x:xmpmeta>
    """
    return try StylePresets.xmp(Data(xml.utf8), name: "Preset")
}

private func littleEndian(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
}

/// A darktable style holding one lut3d module: v1 filepath[512], colorspace and interpolation.
private func darktableLUTStyle(path: String, colorspace: UInt32, interpolation: UInt32) -> Data {
    var params = Data(path.utf8)
    params.append(Data(count: 512 - params.count))
    params.append(littleEndian(colorspace) + littleEndian(interpolation))
    let hex = params.map { String(format: "%02x", $0) }.joined()
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <darktable_style version="1.0"><info><name>LUT</name><description></description></info><style>
    <plugin><num>0</num><module>1</module><operation>lut3d</operation><op_params>\(hex)</op_params>
    <enabled>1</enabled><blendop_params></blendop_params><multi_priority>0</multi_priority></plugin>
    </style></darktable_style>
    """
    return Data(xml.utf8)
}

@Suite(.fastTest, .timeLimit(.minutes(1))) struct PresetColourSemanticsTests {
    // MARK: - RawTherapee

    /// P02: `hltonecurve` compresses linear white at 0 EV, so compression alone is an exposure edit.
    @Test func pp3HighlightCompressionAppliesAtZeroEV() throws {
        let gain = PresetMath.rawTherapeeExposureGain(1, compensation: 0, highlightCompression: 100, threshold: 0)
        #expect(abs(gain - Float(log(2.0))) < 1e-4)
        let expected = grey(PresetMath.to709(gain))

        let alone = try StylePresets.pp3("[Exposure]\nHighlightCompr=100\nHighlightComprThreshold=0\nBlack=0\n",
                                         name: "Compression")
        #expect(alone.applied == ["Exposure.HighlightCompr"])
        #expect(within(displayRender(alone, [grey(1)])[0], expected, 0.003))

        // An unrelated active control no longer admits the preset while dropping the compression.
        let withSaturation = try StylePresets.pp3(
            "[Exposure]\nHighlightCompr=100\nHighlightComprThreshold=0\nSaturation=30\n", name: "Compression + sat")
        #expect(withSaturation.applied == ["Exposure.HighlightCompr", "Exposure.Saturation"])
        #expect(within(displayRender(withSaturation, [grey(1)])[0], expected, 0.003))
    }

    /// P07: an absolute mix applies its percentages directly, including a zero-sum mix.
    @Test func pp3AbsoluteMonochromeMixKeepsZeroSumWeights() throws {
        let absolute = try StylePresets.pp3("""
            [Black & White]
            Enabled=true
            Method=ChannelMixer
            Setting=RGB-Abs
            MixerRed=100
            MixerGreen=-100
            MixerBlue=0
            """, name: "Zero-sum absolute")
        #expect(absolute.applied == ["Black & White"])
        #expect(absolute.skipped.isEmpty)
        let out = displayRender(absolute, [SIMD3(1, 0, 0), grey(0.5)])
        #expect(within(out[0], grey(1), 0.003))
        #expect(within(out[1], grey(0), 0.003))

        // A relative mix has no normalisation at a zero sum: it says so and falls back to luminance.
        let relative = try StylePresets.pp3("""
            [Black & White]
            Enabled=true
            Method=ChannelMixer
            Setting=RGB-Rel
            MixerRed=100
            MixerGreen=-100
            MixerBlue=0
            """, name: "Zero-sum relative")
        #expect(relative.skipped == ["Black & White (RGB-Rel relative mix sums to zero; luminance used)"])
        #expect(within(displayRender(relative, [SIMD3(1, 0, 0)])[0], grey(PresetMath.to709(0.2126)), 0.003))

        // A non-zero absolute sum scales as before: 50/30/20 percent of linear white is white.
        let scaled = try StylePresets.pp3("""
            [Black & White]
            Enabled=true
            Method=ChannelMixer
            Setting=RGB-Abs
            MixerRed=25
            MixerGreen=15
            MixerBlue=10
            """, name: "Half absolute")
        #expect(within(displayRender(scaled, [grey(1)])[0], grey(PresetMath.to709(0.5)), 0.003))
    }

    // MARK: - Lightroom

    /// P09: a stored hue on a wheel with no saturation or luminance does not switch to Colour Grading.
    @Test func inactiveLightroomWheelHueKeepsLegacySplitToning() throws {
        let base = #"crs:SplitToningShadowHue="240" crs:SplitToningShadowSaturation="50" crs:ColorGradeBlending="100""#
        let legacy = try lightroomPreset(base)
        let withInactiveHue = try lightroomPreset(base + #" crs:ColorGradeMidtoneHue="30" crs:ColorGradeGlobalHue="90""#)
        #expect(legacy.applied == ["Split Toning"])
        #expect(withInactiveHue.applied == ["Split Toning"])
        let expected = SIMD3<Float>(0.178503, 0.178503, 0.221497)
        let a = displayRender(legacy, [grey(0.2)])[0]
        let b = displayRender(withInactiveHue, [grey(0.2)])[0]
        #expect(within(a, expected, 0.002))
        #expect(within(b, a, 1e-4))

        // An effective midtone wheel still selects Colour Grading.
        let active = try lightroomPreset(base + #" crs:ColorGradeMidtoneHue="30" crs:ColorGradeMidtoneSat="40""#)
        #expect(active.applied == ["Color Grading"])
    }

    // MARK: - darktable

    /// P08: lut3d's interpolation word selects trilinear or tetrahedral; pyramid and unknown modes are reported.
    @Test func darktableLUTHonoursInterpolationSelector() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Red output is R*G on the vertices; green and blue pass through.
        let product = folder.appending(path: "product.cube")
        try "LUT_3D_SIZE 2\n0 0 0\n0 0 0\n0 1 0\n1 1 0\n0 0 1\n0 0 1\n0 1 1\n1 1 1\n"
            .write(to: product, atomically: true, encoding: .utf8)
        func style(_ interpolation: UInt32) throws -> Cube {
            try StylePresets.darktable(darktableLUTStyle(path: "product.cube", colorspace: 2,
                                                         interpolation: interpolation),
                                       name: "LUT", library: [product])
        }

        let trilinear = try style(1)
        #expect(trilinear.applied == ["lut3d"])
        #expect(trilinear.approximated.contains { $0.hasPrefix("lut3d (trilinear") })
        let tetrahedral = try style(0)
        #expect(tetrahedral.approximated.isEmpty)
        let probes = [grey(0.5), SIMD3(1, 1, 0.5), SIMD3(0, 0, 0)]
        let trilinearOut = displayRender(trilinear, probes)
        let tetrahedralOut = displayRender(tetrahedral, probes)
        #expect(within(trilinearOut[0], SIMD3(0.25, 0.5, 0.5), 0.002))
        #expect(within(tetrahedralOut[0], SIMD3(0.5, 0.5, 0.5), 0.002))
        // The knots are the table's own entries in both modes.
        #expect(within(trilinearOut[1], SIMD3(1, 1, 0.5), 0.002))
        #expect(within(trilinearOut[2], .zero, 0.002))

        let pyramid = try style(2)
        #expect(pyramid.approximated == ["lut3d (pyramid interpolation rendered as tetrahedral)"])
        #expect(within(displayRender(pyramid, [grey(0.5)])[0], tetrahedralOut[0], 0.002))

        #expect(throws: LuttyError.self) { _ = try style(7) }
    }

    // MARK: - CLF

    /// P03: a leading mirror Exponent keeps negative input through import and rendering.
    @Test func clfMirrorExponentKeepsNegativeInputWhenImported() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func exponent(_ style: String) -> String {
            """
            <ProcessList id="\(style)" compCLFversion="3.0">
              <Exponent inBitDepth="32f" outBitDepth="32f" style="\(style)">
                <ExponentParams exponent="2.0" channel="R"/>
                <ExponentParams exponent="1.0" channel="G"/>
                <ExponentParams exponent="0.5" channel="B"/>
              </Exponent>
            </ProcessList>
            """
        }
        let mirror = try importLook(exponent("basicMirrorFwd"), name: "mirror.clf", in: folder)
        #expect(mirror.metadata?.domainMin == SIMD3(repeating: -1))
        #expect(mirror.metadata?.domainMax == SIMD3(repeating: 1))
        let patch = SIMD3<Float>(-0.5, 0.4, 0.25)
        let direct = try StyleCLF.parse(Data(exponent("basicMirrorFwd").utf8)).evaluate(SIMD3<Double>(patch))
        #expect(within(SIMD3<Float>(direct), SIMD3(-0.25, 0.4, 0.5), 1e-6))
        let cpu = try #require(mirror.evaluate(patch))
        #expect(within(cpu, SIMD3(-0.25, 0.4, 0.5), 1e-4))
        let rendered = rawRender(mirror, [patch, SIMD3(-2, 0, 0)])
        #expect(within(rendered[0], SIMD3(-0.25, 0.4, 0.5), 0.001))
        // Beyond the reported domain the input is clamped to it.
        #expect(abs(rendered[1].x + 1) < 0.001)

        // A clamping style keeps the [0, 1] domain.
        let basic = try importLook(exponent("basicFwd"), name: "basic.clf", in: folder)
        #expect(basic.metadata?.domainMin == .zero)
        #expect(within(rawRender(basic, [patch])[0], SIMD3(0, 0.4, 0.5), 0.001))
    }

    /// P04: a one-sided Range is a clamp, so its input and output bound must agree after bit-depth scaling.
    @Test func clfOneSidedRangeRequiresMatchingNormalizedBounds() throws {
        func range(_ bounds: String, depths: String = #"inBitDepth="32f" outBitDepth="32f""#) -> Data {
            Data("""
            <ProcessList id="range" compCLFversion="3.0">
              <Range \(depths)>\(bounds)</Range>
            </ProcessList>
            """.utf8)
        }
        #expect(throws: LuttyError.self) {
            _ = try StyleCLF.parse(range("<minInValue>0.25</minInValue><minOutValue>0.5</minOutValue>"))
        }
        #expect(throws: LuttyError.self) {
            _ = try StyleCLF.parse(range("<maxInValue>0.75</maxInValue><maxOutValue>0.5</maxOutValue>"))
        }

        // The same normalized bound at different integer depths is a valid clamp.
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let depths = #"inBitDepth="10i" outBitDepth="8i""#
        let minimum = String(decoding: range("<minInValue>511.5</minInValue><minOutValue>127.5</minOutValue>",
                                             depths: depths), as: UTF8.self)
        let clampLow = try importLook(minimum, name: "min.clf", in: folder)
        let low = rawRender(clampLow, [SIMD3(0.25, 0.75, 0.5)])[0]
        #expect(within(low, SIMD3(0.5, 0.75, 0.5), 0.001))
        let maximum = String(decoding: range("<maxInValue>511.5</maxInValue><maxOutValue>127.5</maxOutValue>",
                                             depths: depths), as: UTF8.self)
        let clampHigh = try importLook(maximum, name: "max.clf", in: folder)
        let high = rawRender(clampHigh, [SIMD3(0.25, 0.75, 0.5)])[0]
        #expect(within(high, SIMD3(0.25, 0.5, 0.5), 0.001))
    }

    /// P13: `hueAdjust="dw3"` restores the middle channel's relative position, so it is not three curves.
    @Test func clfHueAdjustedLUT1DKeepsMiddleChannelPosition() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func lut(_ attribute: String) -> String {
            """
            <ProcessList id="hue" compCLFversion="3.0">
              <LUT1D inBitDepth="32f" outBitDepth="32f"\(attribute)>
                <Array dim="3 1">
                  0.0
                  0.25
                  1.0
                </Array>
              </LUT1D>
            </ProcessList>
            """
        }
        let patches: [SIMD3<Float>] = [SIMD3(0.75, 0.5, 0.25), SIMD3(0.25, 0.75, 0.5), grey(0.5)]
        let plain = try importLook(lut(""), name: "plain.clf", in: folder)
        let adjusted = try importLook(lut(#" hueAdjust="dw3""#), name: "dw3.clf", in: folder)

        let plainExpected: [SIMD3<Float>] = [SIMD3(0.625, 0.25, 0.125), SIMD3(0.125, 0.625, 0.25), grey(0.25)]
        let adjustedExpected: [SIMD3<Float>] = [SIMD3(0.625, 0.375, 0.125), SIMD3(0.125, 0.625, 0.375), grey(0.25)]
        let direct = try StyleCLF.parse(Data(lut(#" hueAdjust="dw3""#).utf8))
        for (patch, expected) in zip(patches, adjustedExpected) {
            #expect(within(SIMD3<Float>(direct.evaluate(SIMD3<Double>(patch))), expected, 1e-6))
            let cpu = try #require(adjusted.evaluate(patch))
            #expect(within(cpu, expected, 1e-4))
        }
        for (actual, expected) in zip(rawRender(plain, patches), plainExpected) {
            #expect(within(actual, expected, 0.001))
        }
        for (actual, expected) in zip(rawRender(adjusted, patches), adjustedExpected) {
            #expect(within(actual, expected, 0.001))
        }

        #expect(throws: LuttyError.self) { _ = try StyleCLF.parse(Data(lut(#" hueAdjust="dw4""#).utf8)) }
    }

    // MARK: - .3dl

    /// P14: a nonuniform input mesh is rendered on its declared knots.
    @Test func threeDLNonuniformMeshUsesDeclaredKnots() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Mesh 1 8: three knots and 8-bit output. The output encodes each lattice coordinate as 0, 128, 255.
        let codes = [0, 128, 255]
        var lines = ["Mesh 1 8", "0 1 4"]
        for r in 0..<3 {
            for g in 0..<3 {
                for b in 0..<3 { lines.append("\(codes[r]) \(codes[g]) \(codes[b])") }
            }
        }
        #expect(lines.count == 29)
        let look = try importLook(lines.joined(separator: "\n"), name: "knots.3dl", in: folder)
        #expect(look.metadata?.outputBitDepth == 8)
        #expect(look.metadata?.shaperSize == 5)

        // Input code 1 of 4 is the declared middle knot.
        let mid: Float = 128.0 / 255.0
        let probes: [SIMD3<Float>] = [grey(0.25), grey(0), grey(1), SIMD3(0.25, 0, 1)]
        let expected: [SIMD3<Float>] = [grey(mid), grey(0), grey(1), SIMD3(mid, 0, 1)]
        for (probe, value) in zip(probes, expected) {
            let cpu = try #require(look.evaluate(probe))
            #expect(within(cpu, value, 1e-4))
        }
        for (actual, value) in zip(displayRender(look, probes), expected) {
            #expect(within(actual, value, 0.002))
        }
    }
}
