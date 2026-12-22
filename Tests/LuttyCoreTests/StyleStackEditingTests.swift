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

        // Colour balance changes pick "Colour Balance Brush", the name the panel uses for the control.
        var rgbOnly = PictureAdjustments()
        rgbOnly.rgb[.shadows, .blue] = 0.35
        #expect(StyleStackEditing.contentBasedBrushName(for: rgbOnly) == "Colour Balance Brush")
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
        // The only layer needs no number.
        #expect(StyleStackEditing.tilePill(for: "warm", layers: stack.filter { $0.styleKey == "warm" }) == "75%")
    }

    @Test func brushInStyleCreatesContentBasedNameAndPreservesExistingNames() {
        var stack = [StyleLayerDecision(name: "Custom Saved Name", styleKey: "warm")]
        let brushID = StyleStackEditing.brushIn(key: "cool", name: "Cool", to: &stack)

        #expect(stack[0].name == "Custom Saved Name")
        #expect(stack.first(where: { $0.id == brushID })?.name == "Cool Brush")
    }

    @Test func baseLookAndLocalMaskHelpersClearStyleAndHybridSummary() {
        var adj = PictureAdjustments()
        adj.exposure = 0.4
        let base1 = StyleLayerDecision(name: "Warm", styleKey: "warm")
        var smart = StyleLayerDecision(
            name: "Subject Hybrid",
            styleKey: "cool",
            strength: 0.8,
            mask: .smart,
            texture: StyleTexture(glow: 0.3),
            smartMask: SmartMaskConfig(kind: .subject),
            adjustments: adj
        )
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.1)
        let brush = StyleLayerDecision(
            name: "Dodge Mask",
            styleKey: nil,
            mask: .brush,
            strokes: [stroke],
            adjustments: adj
        )
        var stack = [base1, smart, brush]

        #expect(StyleStackEditing.baseLookLayers(in: stack).map(\.id) == [base1.id])
        #expect(StyleStackEditing.localMaskLayers(in: stack).map(\.id) == [smart.id, brush.id])
        #expect(StyleStackEditing.summary(smart) == "80%, Style + Adjustments, Subject")

        // Assigning a style to an adjustment brush makes it hybrid while preserving adjustments & strokes.
        #expect(StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: brush.id, in: &stack))
        #expect(stack[2].isHybrid && stack[2].styleKey == "warm" && stack[2].adjustments == adj && stack[2].strokes == [stroke])

        // clearStyle removes styleKey and texture while keeping mask, smartMask, strokes, and adjustments.
        #expect(StyleStackEditing.clearStyle(onLayer: smart.id, in: &stack))
        smart = stack[1]
        #expect(smart.styleKey == nil && smart.texture == nil)
        #expect(smart.mask == .smart && smart.smartMask?.kind == .subject && smart.adjustments == adj)
        #expect(!StyleStackEditing.clearStyle(onLayer: UUID(), in: &stack))
    }

    /// A custom style's tile finds its layers whatever their strength, and shows nothing once one of them is gone.
    @Test func appliedFindsACustomStylesLayersOnlyWhileAllArePresent() {
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.3
        let look = StyleLayerDecision(name: "Mine", styleKey: "warm")
        let sliders = StyleLayerDecision(name: "Mine", styleKey: nil, adjustments: adjustments)
        var softened = StyleLayerDecision(name: "Mine", styleKey: "warm")
        softened.strength = 0.4
        let sameSliders = StyleLayerDecision(name: "Mine", styleKey: nil, adjustments: adjustments)
        let other = StyleLayerDecision(name: "Cool", styleKey: "cool")

        let found = StyleStackEditing.applied([look, sliders], in: [other, softened, sameSliders])
        #expect(found.map(\.id) == [softened.id, sameSliders.id])
        #expect(StyleStackEditing.applied([look, sliders], in: [other, softened]).isEmpty)

        var masked = softened
        masked.mask = .brush
        #expect(StyleStackEditing.applied([look], in: [masked]).isEmpty)
    }
}
