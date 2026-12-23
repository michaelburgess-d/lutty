import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

/// One setting of another editor, and the colours its published equations give. A baked 33-point table is within 0.004.
struct PresetCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let settings: String
    /// Nil when the preset holds nothing Lutty can apply and must be refused.
    let applied: [String]?
    var skipped: [String] = []
    var colours: [SIMD3<Float>] = []
    var expected: [SIMD3<Float>] = []
    var tolerance: Float = 0.002
    /// For settings whose original equations aren't public: what must hold for the rendered colours.
    var holds: @Sendable ([SIMD3<Float>]) -> Bool = { _ in true }

    fileprivate func verify(_ load: (String) throws -> Cube) throws {
        guard let applied else {
            #expect(throws: LuttyError.self) { try load(settings) }
            return
        }
        let style = try load(settings)
        #expect(style.applied == applied)
        #expect(style.skipped == skipped)
        let rendered = styledRow(style, colours)
        for (actual, value) in zip(rendered, expected) { #expect(largestDifference(actual, value) < tolerance) }
        #expect(holds(rendered), "\(rendered)")
    }
}

/// Encoded greys of the given linear light.
private func light(_ values: Float...) -> [SIMD3<Float>] { values.map { ColourReference.display(grey($0)) } }

private func greys(_ values: Float...) -> [SIMD3<Float>] { values.map(grey) }

@Suite("Preset fidelity", .fastTest, .timeLimit(.minutes(1))) struct PresetFidelityTests {
    static let lightroom: [PresetCase] = [
        .init(testDescription: "parametric curve, darks and lights",
              settings: #"crs:ParametricDarks="-50" crs:ParametricLights="+50""#, applied: ["Parametric tone curve"],
              colours: greys(0.25, 0.5, 0.75), expected: greys(0.171875, 0.5, 0.828125)),
        .init(testDescription: "parametric curve, all four regions",
              settings: #"crs:ParametricHighlights="-40" crs:ParametricLights="20" crs:ParametricDarks="-20" crs:ParametricShadows="40""#,
              applied: ["Parametric tone curve"], colours: greys(0.125, 0.25, 0.5, 0.75, 0.875),
              expected: greys(0.136758, 0.255482, 0.5, 0.744518, 0.863242)),
        .init(testDescription: "point curve, a natural cubic spline", settings: """
            <crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>64, 48</rdf:li><rdf:li>192, 208</rdf:li>
            <rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>
            """, applied: ["ToneCurvePV2012"], colours: greys(32.0 / 255, 64.0 / 255, 128.0 / 255, 192.0 / 255, 224.0 / 255),
              expected: greys(0.082306, 0.188235, 0.502334, 0.815686, 0.920777)),
        .init(testDescription: "point curve, by name", settings: #"crs:ToneCurveName2012="Medium Contrast""#,
              applied: ["ToneCurveName2012 (Medium Contrast)"], colours: greys(64.0 / 255, 128.0 / 255),
              expected: greys(56.0 / 255, 128.0 / 255), tolerance: 0.003),
        // Without a tone mapper after it, doubled light rolls off above 0.6 and white stays white.
        .init(testDescription: "exposure and blacks", settings: #"crs:Exposure2012="+1.00" crs:Blacks2012="-50""#,
              applied: ["Blacks2012", "Exposure2012"], colours: light(0.005, 0.18, 0.5, 1), expected: light(0, 0.353535, 0.816093, 1)),
        .init(testDescription: "split toning", settings: """
            crs:SplitToningShadowHue="240" crs:SplitToningShadowSaturation="50" crs:SplitToningHighlightHue="60"
            crs:SplitToningHighlightSaturation="50" crs:SplitToningBalance="0"
            """, applied: ["Split Toning"], colours: greys(0.2, 0.5, 0.8),
              expected: [SIMD3(0.178503, 0.178503, 0.221497), SIMD3(0.551256, 0.551256, 0.448744), SIMD3(0.862503, 0.862503, 0.737497)]),
        .init(testDescription: "colour grading, a blue midtone wheel",
              settings: #"crs:ColorGradeMidtoneHue="220" crs:ColorGradeMidtoneSat="60" crs:ColorGradeBlending="50""#,
              applied: ["Color Grading"], colours: greys(0, 1, 0.45), expected: greys(0, 1)) { $0[2].z > $0[2].x + 0.03 },
    ]

    @Test(arguments: lightroom) func lightroomSettingsGiveTheirReferenceColours(_ preset: PresetCase) throws {
        try preset.verify { try $0.hasPrefix("<") ? lightroomStyle("", elements: $0) : lightroomStyle($0) }
    }

    static let red = SIMD3<Float>(0.85, 0.15, 0.15)

    private static func monochrome(_ settings: String) -> String { "[Black & White]\nEnabled=true\nMethod=ChannelMixer\n\(settings)\n" }

    private static func mixer(red: String) -> String {
        "[Exposure]\nCompensation=1\n[Channel Mixer]\nEnabled=true\nRed=\(red)\nGreen=0;1000;0\nBlue=0;0;1000;\n"
    }

    static let rawTherapee: [PresetCase] = [
        .init(testDescription: "exposure with highlight compression",
              settings: "[Exposure]\nCompensation=1\nHighlightCompr=50\nHighlightComprThreshold=0\n",
              applied: ["Exposure.Compensation", "Exposure.HighlightCompr"], colours: light(0.18, 0.5, 0.8),
              expected: light(0.307486, 0.693150, 0.955517)),
        // The curve takes linear white to ln 2 even at 0 EV.
        .init(testDescription: "highlight compression alone",
              settings: "[Exposure]\nHighlightCompr=100\nHighlightComprThreshold=0\nBlack=0\n",
              applied: ["Exposure.HighlightCompr"], colours: light(1), expected: light(0.693147), tolerance: 0.003),
        .init(testDescription: "highlight compression beside saturation",
              settings: "[Exposure]\nHighlightCompr=100\nHighlightComprThreshold=0\nSaturation=30\n",
              applied: ["Exposure.HighlightCompr", "Exposure.Saturation"], colours: light(1), expected: light(0.693147), tolerance: 0.003),
        .init(testDescription: "more saturation", settings: "[Exposure]\nSaturation=50\n", applied: ["Exposure.Saturation"],
              colours: [ColourReference.display(SIMD3(1, 0.7, 0.7))], expected: [ColourReference.display(SIMD3(1, 0.47005, 0.47005))],
              tolerance: 0.004),
        .init(testDescription: "less saturation", settings: "[Exposure]\nSaturation=-40\n", applied: ["Exposure.Saturation"],
              colours: [ColourReference.display(SIMD3(1, 0.7, 0.7))], expected: [ColourReference.display(SIMD3(1, 0.82, 0.82))],
              tolerance: 0.004),
        .init(testDescription: "brightness lifts the midtones and keeps black and white", settings: "[Exposure]\nBrightness=50\n",
              applied: ["Exposure.Brightness"], colours: greys(0, 1, 0.25, 0.5, 0.75), expected: greys(0, 1)) {
                  $0[3].x > 0.55 && $0[0].x < $0[2].x && $0[2].x < $0[3].x && $0[3].x < $0[4].x && $0[4].x < $0[1].x
              },
        // The same formula as Lightroom's, on sRGB values.
        .init(testDescription: "parametric curve", settings: "[Exposure]\nCurve=2;0.25;0.5;0.75;0;50;-50;0;\n",
              applied: ["Exposure.Curve"], colours: light(PresetMath.fromSRGB(0.25)), expected: light(PresetMath.fromSRGB(0.171875)),
              tolerance: 0.003),
        .init(testDescription: "channel mixer",
              settings: "[Channel Mixer]\nEnabled=true\nRed=1100;-50;-50\nGreen=0;1000;0\nBlue=-100;100;1000\n",
              applied: ["Channel Mixer"], colours: [SIMD3(0.70552, 0.5403, 0.43367)], expected: [SIMD3(0.72337, 0.5403, 0.40901)],
              tolerance: 0.004),
        // A broken row leaves out the mixer, not the rest of the preset.
        .init(testDescription: "channel mixer with a word for a number", settings: mixer(red: "1000;bad;-200;0;"),
              applied: ["Exposure.Compensation"], skipped: ["Channel Mixer (invalid rows)"], colours: light(0.18), expected: light(0.36)),
        .init(testDescription: "channel mixer with an empty number", settings: mixer(red: "1000;;-200;0;"),
              applied: ["Exposure.Compensation"], skipped: ["Channel Mixer (invalid rows)"], colours: light(0.18), expected: light(0.36)),
        // Lutty balances an already balanced picture, so 5000 K cools it from daylight.
        .init(testDescription: "custom white balance", settings: "[White Balance]\nEnabled=true\nSetting=Custom\nTemperature=5000\nGreen=1\n",
              applied: ["White Balance"], colours: greys(0.5), expected: [SIMD3(0.45431, 0.50295, 0.59056)]),
        .init(testDescription: "white balance as shot", settings: "[White Balance]\nEnabled=true\nSetting=Camera\nTemperature=5000\nGreen=1\n",
              applied: nil),
        .init(testDescription: "monochrome by luminance", settings: monochrome("Setting=Luminance"), applied: ["Black & White"],
              colours: [red], expected: greys(0.481765), tolerance: 0.003),
        .init(testDescription: "monochrome with an unknown mix", settings: monochrome("Setting=Panchromatic"), applied: ["Black & White"],
              skipped: ["Black & White (Panchromatic mix)"], colours: [red], expected: greys(0.412172), tolerance: 0.003),
        // An absolute mix applies its percentages as they are, also when they add up to nothing.
        .init(testDescription: "monochrome absolute mix", settings: monochrome("Setting=RGB-Abs\nMixerRed=25\nMixerGreen=15\nMixerBlue=10"),
              applied: ["Black & White"], colours: light(1), expected: light(0.5), tolerance: 0.003),
        .init(testDescription: "monochrome absolute mix of zero", settings: monochrome("Setting=RGB-Abs\nMixerRed=100\nMixerGreen=-100\nMixerBlue=0"),
              applied: ["Black & White"], colours: [SIMD3(1, 0, 0), grey(0.5)], expected: greys(1, 0), tolerance: 0.003),
        .init(testDescription: "monochrome relative mix of zero", settings: monochrome("Setting=RGB-Rel\nMixerRed=100\nMixerGreen=-100\nMixerBlue=0"),
              applied: ["Black & White"], skipped: ["Black & White (RGB-Rel relative mix sums to zero; luminance used)"],
              colours: [SIMD3(1, 0, 0)], expected: light(0.2126), tolerance: 0.003),
        .init(testDescription: "Lab without chromaticity keeps lightness",
              settings: "[Luminance Curve]\nEnabled=true\nChromaticity=-100\nLCredsk=true\n", applied: ["Luminance Curve.Chromaticity"],
              colours: [red], expected: greys(0.412172), tolerance: 0.004),
    ]

    @Test(arguments: rawTherapee) func rawTherapeeSettingsGiveTheirReferenceColours(_ preset: PresetCase) throws {
        try preset.verify { try StylePresets.pp3($0, name: "Preset") }
    }
}
