import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StyleStackUXTests {
    @Test func contentBasedBrushNamePicksLargestNormalizedChange() {
        #expect(StyleStackEditing.contentBasedBrushName(for: PictureAdjustments()) == "Adjustment Brush")

        var exposureOnly = PictureAdjustments()
        exposureOnly.exposure = 1.2
        #expect(StyleStackEditing.contentBasedBrushName(for: exposureOnly) == "Exposure Brush")

        var exposureAndContrast = PictureAdjustments()
        exposureAndContrast.exposure = 0.4 // 0.4 / 4.0 = 0.10
        exposureAndContrast.contrast = 0.45 // 0.45 > 0.10
        #expect(StyleStackEditing.contentBasedBrushName(for: exposureAndContrast) == "Contrast Brush")

        // Filtered control subset ignores unmoved controls.
        #expect(
            StyleStackEditing.contentBasedBrushName(
                for: exposureAndContrast,
                controls: [.exposure]
            ) == "Exposure Brush"
        )

        // Vignette is never eligible for an adjustment brush.
        var vignetteOnly = PictureAdjustments()
        vignetteOnly.vignette = 0.8
        #expect(StyleStackEditing.contentBasedBrushName(for: vignetteOnly) == "Adjustment Brush")

        // Tonal RGB changes pick "RGB Brush".
        var rgbOnly = PictureAdjustments()
        rgbOnly.rgb[.shadows, .blue] = 0.35
        #expect(StyleStackEditing.contentBasedBrushName(for: rgbOnly) == "RGB Brush")
    }

    @Test func uniqueLayerNameAppendsIncrementingNumbers() {
        let existing = [
            StyleLayerDecision(name: "Exposure Brush"),
            StyleLayerDecision(name: "Exposure Brush 2"),
        ]
        #expect(StyleStackEditing.uniqueLayerName(base: "Warmth Brush", in: existing) == "Warmth Brush")
        #expect(StyleStackEditing.uniqueLayerName(base: "Exposure Brush", in: existing) == "Exposure Brush 3")
        #expect(StyleStackEditing.uniqueLayerName(base: "   ", in: existing) == "Adjustment Brush")
    }

    @Test func topFirstNumberMatchesTopDownLayerOrder() {
        let bottom = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.75)
        let middle = StyleLayerDecision(name: "Cool", styleKey: "cool", strength: 1.0, enabled: false)
        let top = StyleLayerDecision(name: "Mono Brush", styleKey: "mono", mask: .brush)
        let stack = [bottom, middle, top]

        #expect(StyleStackEditing.topFirstNumber(of: top.id, in: stack) == 1)
        #expect(StyleStackEditing.topFirstNumber(of: middle.id, in: stack) == 2)
        #expect(StyleStackEditing.topFirstNumber(of: bottom.id, in: stack) == 3)
        #expect(StyleStackEditing.topFirstNumber(of: UUID(), in: stack) == nil)

        #expect(StyleStackEditing.tilePill(for: "warm", layers: stack) == "75% · Layer 3")
        #expect(StyleStackEditing.tilePill(for: "cool", layers: stack) == "Hidden · Layer 2")
        #expect(StyleStackEditing.tilePill(for: "mono", layers: stack) == "Brush · Layer 1")
        #expect(StyleStackEditing.tilePill(for: "absent", layers: stack) == nil)
    }

    @Test func brushInStyleCreatesContentBasedNameAndPreservesExistingNames() {
        var stack = [StyleLayerDecision(name: "Custom Saved Name", styleKey: "warm")]
        let brushID = StyleStackEditing.brushIn(key: "cool", name: "Cool", to: &stack)

        #expect(stack[0].name == "Custom Saved Name")
        #expect(stack.first(where: { $0.id == brushID })?.name == "Cool Brush")
    }
}
