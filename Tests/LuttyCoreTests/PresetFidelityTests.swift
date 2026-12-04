import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

// Test vectors TV-1 to TV-6 come from preset-spec.md (R1), which verified them against the
// upstream equations. CPU references are checked exactly; rendered tables within 0.002-0.004,
// the interpolation error of a baked 33-point table.

private func fidelityRow(_ pixels: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                   format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func fidelityRender(_ look: Cube, _ pixels: [SIMD3<Float>]) -> [SIMD3<Float>] {
    let image = look.apply(to: fidelityRow(pixels))
    let count = pixels.count
    var output = [Float](repeating: 0, count: count * 4)
    GradeEngine().context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent,
                                 format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func xmpPreset(_ attributes: String, body: String = "") throws -> Cube {
    let xml = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:ProcessVersion="15.4" \(attributes)>
          \(body)
        </rdf:Description>
      </rdf:RDF>
    </x:xmpmeta>
    """
    return try StylePresets.xmp(Data(xml.utf8), name: "Preset")
}

private func grey(_ value: Float) -> SIMD3<Float> { SIMD3(repeating: value) }

private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float) -> Bool {
    simd_reduce_max(simd_abs(a - b)) < tolerance
}

@Suite(.fastTest, .timeLimit(.minutes(1))) struct PresetFidelityTests {
    // MARK: - Lightroom

    @Test func parametricCurveMatchesTV1() throws {
        let splits = SIMD3<Double>(0.25, 0.5, 0.75)
        for (t, expected) in [(0.25, 0.171875), (0.5, 0.5), (0.75, 0.828125)] {
            let y = PresetMath.parametric(t, splits: splits, highlights: 0, lights: 50, darks: -50, shadows: 0)
            #expect(abs(y - expected) < 1e-5)
        }
        for (t, expected) in [(0.125, 0.136758), (0.25, 0.255482), (0.5, 0.5), (0.75, 0.744518), (0.875, 0.863242)] {
            let y = PresetMath.parametric(t, splits: splits, highlights: -40, lights: 20, darks: -20, shadows: 40)
            #expect(abs(y - expected) < 1e-5)
        }
        #expect(PresetMath.parametricSamples(splits: splits, highlights: 0, lights: 0, darks: 0, shadows: 0) == nil)

        let preset = try xmpPreset(#"crs:ParametricDarks="-50" crs:ParametricLights="+50""#)
        #expect(preset.applied.contains("Parametric tone curve"))
        let out = fidelityRender(preset, [grey(0.25), grey(0.75)])
        #expect(near(out[0], grey(0.171875), 0.002))
        #expect(near(out[1], grey(0.828125), 0.002))
    }

    @Test func pointCurvesAreNaturalCubicSplinesTV2() throws {
        let knots: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(64, 48), SIMD2(192, 208), SIMD2(255, 255)].map { $0 / 255 }
        let samples = try #require(PresetMath.naturalSpline(knots, count: 256))
        for (index, expected) in [(32, 0.082306), (64, 0.188235), (128, 0.502334), (192, 0.815686), (224, 0.920777)] {
            #expect(abs(samples[index] - Float(expected)) < 1e-5)
        }

        // Without stored points, a named PV2012 curve stands in.
        let named = try xmpPreset(#"crs:ToneCurveName2012="Medium Contrast""#)
        #expect(named.applied.contains("ToneCurveName2012 (Medium Contrast)"))
        let out = fidelityRender(named, [grey(64.0 / 255), grey(128.0 / 255)])
        #expect(near(out[0], grey(56.0 / 255), 0.003))
        #expect(near(out[1], grey(128.0 / 255), 0.003))
    }

    @Test func exposureAndBlacksFollowTV3BelowTheHighlightKnee() throws {
        #expect(abs(StylePresets.lightroomBlack(-50) - 0.005) < 1e-7)
        #expect(abs(StylePresets.lightroomBlack(100) + 0.010) < 1e-7)
        let sliders = StyleSliders(exposure: 1, blackPoint: StylePresets.lightroomBlack(-50))
        #expect(abs(sliders.linearStage(grey(PresetMath.to709(0.005))).x) < 1e-5)
        #expect(abs(sliders.linearStage(grey(PresetMath.to709(0.18))).x - 0.353535) < 1e-4)
        // Decision: spec TV-3 maps 0.5 to 1.0 (darktable then relies on filmic). Lutty has no downstream
        // tone mapper, so values above the 0.6 knee roll off and input white lands on display white.
        #expect(abs(sliders.linearStage(grey(PresetMath.to709(0.5))).x - 0.816093) < 1e-4)
        #expect(abs(sliders.linearStage(grey(1)).x - 1) < 1e-4)

        let preset = try xmpPreset(#"crs:Exposure2012="+1.00" crs:Blacks2012="-50""#)
        #expect(preset.approximated.contains { $0.hasPrefix("Blacks2012") })
        let out = fidelityRender(preset, [grey(PresetMath.to709(0.18)), grey(1)])
        #expect(near(out[0], grey(PresetMath.to709(0.353535)), 0.002))
        #expect(near(out[1], grey(1), 0.002))
    }

    @Test func splitToningAndColourGradingTV4() throws {
        let lightroom = PresetMath.SplitToning.lightroom(shadowHue: 240, shadowSaturation: 50, highlightHue: 60,
                                                          highlightSaturation: 50, balance: 0)
        #expect(abs(lightroom.balance - 0.353553) < 1e-6)
        let expectedA: [(Float, SIMD3<Float>)] = [
            (0.2, SIMD3(0.178503, 0.178503, 0.221497)),
            (0.5, SIMD3(0.551256, 0.551256, 0.448744)),
            (0.8, SIMD3(0.862503, 0.862503, 0.737497)),
        ]
        for (value, expected) in expectedA {
            #expect(near(lightroom.apply(grey(value)), expected, 1e-5))
        }
        let native = PresetMath.SplitToning(shadowHue: 240.0 / 360, shadowSaturation: 0.5, highlightHue: 60.0 / 360,
                                            highlightSaturation: 0.5, balance: 0.5, compress: 33)
        #expect(near(native.apply(grey(0.2)), SIMD3(0.17, 0.17, 0.23), 1e-5))
        #expect(near(native.apply(grey(0.5)), grey(0.5), 1e-6))
        #expect(near(native.apply(grey(0.8)), SIMD3(0.83, 0.83, 0.77), 1e-5))

        let split = try xmpPreset("""
            crs:SplitToningShadowHue="240" crs:SplitToningShadowSaturation="50"
            crs:SplitToningHighlightHue="60" crs:SplitToningHighlightSaturation="50" crs:SplitToningBalance="0"
            """)
        #expect(split.applied == ["Split Toning"])
        let rendered = fidelityRender(split, expectedA.map { grey($0.0) })
        for (actual, expected) in zip(rendered, expectedA) {
            #expect(near(actual, expected.1, 0.002))
        }

        // Colour Grading (inferred): a blue midtone wheel tints mid grey and leaves black and white neutral.
        let graded = try xmpPreset(#"crs:ColorGradeMidtoneHue="220" crs:ColorGradeMidtoneSat="60" crs:ColorGradeBlending="50""#)
        #expect(graded.applied == ["Color Grading"])
        #expect(graded.approximated.contains { $0.hasPrefix("Color Grading") })
        let gradedOut = fidelityRender(graded, [grey(0), grey(0.45), grey(1)])
        #expect(near(gradedOut[0], grey(0), 0.002))
        #expect(gradedOut[1].z > gradedOut[1].x + 0.03)
        #expect(near(gradedOut[2], grey(1), 0.002))
    }

    // MARK: - RawTherapee

    @Test func rawTherapeeExposureSaturationAndMixerTV5TV6() throws {
        for (x, gain, output) in [(Float(0.18), Float(1.708254), Float(0.307486)), (0.5, 1.386301, 0.693150),
                                  (0.8, 1.194396, 0.955517)] {
            let g = PresetMath.rawTherapeeExposureGain(x, compensation: 1, highlightCompression: 50, threshold: 0)
            #expect(abs(g - gain) < 1e-5)
            #expect(abs(x * g - output) < 1e-5)
        }
        let exposure = try StylePresets.pp3("[Exposure]\nCompensation=1\nHighlightCompr=50\nHighlightComprThreshold=0\n",
                                            name: "Exposure")
        #expect(exposure.applied == ["Exposure.Compensation", "Exposure.HighlightCompr"])
        let exposureOut = fidelityRender(exposure, [grey(0.409008), grey(0.705515), grey(0.895004)])
        for (actual, expected) in zip(exposureOut, [Float(0.547426), 0.832902, 0.977725]) {
            #expect(near(actual, grey(expected), 0.002))
        }

        #expect(abs(PresetMath.rawTherapeeSaturation(0.3, amount: 50) - 0.529950) < 1e-5)
        #expect(abs(PresetMath.rawTherapeeSaturation(0.3, amount: -40) - 0.18) < 1e-6)
        #expect(abs(PresetMath.rawTherapeeSaturation(0.7, amount: 50) - 0.845950) < 1e-5)

        let mixer = try StylePresets.pp3("""
            [Channel Mixer]
            Enabled=true
            Red=1100;-50;-50
            Green=0;1000;0
            Blue=-100;100;1000
            """, name: "Mixer")
        #expect(mixer.applied == ["Channel Mixer"])
        let mixed = fidelityRender(mixer, [SIMD3(0.70552, 0.5403, 0.43367)])[0]
        #expect(near(mixed, SIMD3(0.72337, 0.5403, 0.40901), 0.004))
    }

    @Test func rawTherapeeWhiteBalanceTV6() throws {
        let daylight = try #require(PresetMath.rawTherapeeMultipliers(temperature: 6504))
        #expect(simd_reduce_max(simd_abs(daylight - SIMD3(0.998981, 1, 0.999097))) < 1e-5)
        let warm = try #require(PresetMath.rawTherapeeMultipliers(temperature: 5000))
        #expect(simd_reduce_max(simd_abs(warm - SIMD3(1, 0.830093, 0.613194))) < 1e-5)

        let camera = "[White Balance]\nEnabled=true\nSetting=Camera\nTemperature=5000\nGreen=1\n"
        #expect(throws: LuttyError.self) { _ = try StylePresets.pp3(camera, name: "As shot") }

        // A 5000 K custom balance on an already balanced image cools it relative to 6504 K.
        let custom = try StylePresets.pp3("[White Balance]\nEnabled=true\nSetting=Custom\nTemperature=5000\nGreen=1\n",
                                          name: "Custom")
        #expect(custom.applied == ["White Balance"])
        let out = fidelityRender(custom, [grey(0.5)])[0]
        #expect(near(out, SIMD3(0.45431, 0.50295, 0.59056), 0.002))
    }

    @Test func rawTherapeeMonochromeLabAndCurves() throws {
        let red = SIMD3<Float>(0.85, 0.15, 0.15)
        let luminance = try StylePresets.pp3("""
            [Black & White]
            Enabled=true
            Method=ChannelMixer
            Setting=Luminance
            """, name: "Luminance mix")
        #expect(near(fidelityRender(luminance, [red])[0], grey(0.481765), 0.003))

        let unknownSetting = try StylePresets.pp3("""
            [Black & White]
            Enabled=true
            Method=ChannelMixer
            Setting=Panchromatic
            """, name: "Panchromatic")
        #expect(unknownSetting.skipped == ["Black & White (Panchromatic mix)"])
        #expect(near(fidelityRender(unknownSetting, [red])[0], grey(0.412172), 0.003))

        // Lab Chromaticity -100 zeroes a* and b* and keeps L*, which is linear luminance.
        let lab = try StylePresets.pp3("[Luminance Curve]\nEnabled=true\nChromaticity=-100\nLCredsk=true\n",
                                       name: "Lab")
        #expect(lab.applied == ["Luminance Curve.Chromaticity"])
        #expect(lab.skipped.isEmpty)
        #expect(near(fidelityRender(lab, [red])[0], grey(0.412172), 0.004))

        // Brightness lifts midtones monotonically and keeps black and white.
        let bright = try StylePresets.pp3("[Exposure]\nBrightness=50\n", name: "Bright")
        let ramp = fidelityRender(bright, [grey(0), grey(0.25), grey(0.5), grey(0.75), grey(1)])
        #expect(ramp[0].x < 0.002 && ramp[4].x > 0.998)
        #expect(ramp[2].x > 0.55)
        for (lower, upper) in zip(ramp, ramp.dropFirst()) { #expect(upper.x > lower.x) }

        // Parametric (type 2) curves use the same formula as Lightroom's (TV-1), in sRGB gamma.
        let parametric = try StylePresets.pp3("[Exposure]\nCurve=2;0.25;0.5;0.75;0;50;-50;0;\n", name: "Parametric")
        let sRGBQuarter = PresetMath.to709(PresetMath.fromSRGB(0.25))
        let curved = fidelityRender(parametric, [grey(sRGBQuarter)])[0]
        #expect(near(curved, grey(PresetMath.to709(PresetMath.fromSRGB(0.171875))), 0.003))

        // Film Simulation blends by Strength.
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyFilm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let invert = folder.appending(path: "invert.cube")
        try "LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n"
            .write(to: invert, atomically: true, encoding: .utf8)
        let half = try StylePresets.pp3("[Film Simulation]\nEnabled=true\nClutFilename=invert.cube\nStrength=50\n",
                                        name: "Half", library: [invert])
        let mid = fidelityRender(half, [grey(0.3)])[0]
        let full = PresetMath.to709(PresetMath.fromSRGB(1 - PresetMath.toSRGB(PresetMath.from709(0.3))))
        #expect(near(mid, grey((0.3 + full) / 2), 0.003))
    }

    // MARK: - darktable

    @Test func darktableSplitToningRunsOnLinearValues() throws {
        var params = Data()
        for value in [Float(240.0 / 360), 0.5, Float(60.0 / 360), 0.5, 0.5, 33] {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { params.append(contentsOf: $0) }
        }
        let hex = params.map { String(format: "%02x", $0) }.joined()
        let xml = """
        <darktable_style version="1.0"><info><name>Split</name></info><style>
        <plugin><num>0</num><module>1</module><operation>splittoning</operation><op_params>\(hex)</op_params>
        <enabled>1</enabled><blendop_params></blendop_params><multi_priority>0</multi_priority></plugin>
        </style></darktable_style>
        """
        let style = try StylePresets.darktable(Data(xml.utf8), name: "Split", library: [])
        #expect(style.applied == ["splittoning"])
        let probes = [Float(0.2), 0.5, 0.8].map { grey(PresetMath.to709($0)) }
        let out = fidelityRender(style, probes)
        let expected: [SIMD3<Float>] = [SIMD3(0.39611, 0.39611, 0.46825), grey(0.70552), SIMD3(0.91161, 0.91161, 0.87805)]
        for (actual, value) in zip(out, expected) {
            #expect(near(actual, value, 0.002))
        }
    }
}
