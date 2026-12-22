import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyTimeline

/// Plan 15 Workstream C: copy/paste and recipe portability, export auto-track default,
/// brush history labels and shortcuts, hover audition parity, and NLE badge folding.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MaskPortabilityAndExportTests {
    private static let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.3, y: 0.4)], radius: 0.1)

    private static func smartPersonLayer() -> StyleLayerDecision {
        var config = SmartMaskConfig(
            kind: .person,
            instances: [1],
            sourceTime: 3.0,
            refinement: SmartMaskRefinement(feather: 0.15),
            trackedSegments: [UUID()]
        )
        config.excludedSegments = [UUID()]
        var layer = StyleLayerDecision(name: "Person Warm", styleKey: StockLook.warm.rawValue, strength: 0.7)
        SmartMaskEditing.apply(config, to: &layer)
        layer.strokes = [stroke]
        return layer
    }

    private static func sourceGrade() -> Grade {
        var grade = Grade()
        grade.styleLayers = [
            StyleLayerDecision(name: "Exit Sign", styleKey: StockLook.cool.rawValue, strength: 0.8,
                               mask: .brush, strokes: [stroke]),
            StyleLayerDecision(name: "Brush Out", styleKey: StockLook.warm.rawValue, strength: 0.5,
                               mask: .inverseBrush, strokes: [stroke]),
            StyleLayerDecision(name: "Global", styleKey: StockLook.warm.rawValue),
            smartPersonLayer(),
        ]
        return grade
    }

    @Test func savedRecipeStripsClipSpecificMaskDataAndStrokes() throws {
        let saved = try PortableEditRecipe(name: "Portrait Look", grade: Self.sourceGrade(), groups: [.styles])
        let roundTripped = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(saved))
        let applied = try roundTripped.applying(to: Grade(), groups: [.styles], availableStyles: [:])

        #expect(applied.styleLayers.count == 4)
        #expect(applied.styleLayers[0].mask == .brush && applied.styleLayers[0].strokes.isEmpty)
        #expect(applied.styleLayers[1].mask == .inverseBrush && applied.styleLayers[1].strokes.isEmpty)
        #expect(applied.styleLayers.allSatisfy { $0.brushTrack == nil })
        let smart = try #require(applied.styleLayers.last)
        #expect(smart.smartMask?.instances == nil)
        #expect(smart.smartMask?.sourceTime == nil)
        #expect(smart.smartMask?.trackedSegments.isEmpty == true)
        #expect(smart.smartMask?.excludedSegments.isEmpty == true)
        #expect(smart.strokes.isEmpty)
    }
}
