import CoreGraphics
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(2)))
struct LocalMaskBrushPresetsTests {
    /// Generates a 64×36 textured colour test image with local edges and midtone chromatic variation
    /// so tone, saturation, clarity, sharpening, and softening presets all produce measurable changes.
    private static func makeTexturedColourImage(width: Int = 64, height: Int = 36) -> CIImage {
        var floats: [Float] = []
        floats.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let checker: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.14 : -0.14
                let r = min(0.95, max(0.05, 0.52 + checker))
                let g = min(0.95, max(0.05, 0.40 - checker * 0.6))
                let b = min(0.95, max(0.05, 0.30 + checker * 0.5))
                floats.append(contentsOf: [r, g, b, 1.0])
            }
        }
        return CIImage(
            bitmapData: floats.withUnsafeBufferPointer { Data(buffer: $0) },
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
    }

    private static func readRegion(
        _ image: CIImage,
        rect: CGRect,
        engine: GradeEngine
    ) -> [SIMD3<Float>] {
        let width = Int(rect.width)
        let height = Int(rect.height)
        var floats = [Float](repeating: 0, count: width * height * 4)
        engine.context.render(
            image,
            toBitmap: &floats,
            rowBytes: width * 16,
            bounds: rect,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        return (0..<(width * height)).map {
            SIMD3(floats[$0 * 4], floats[$0 * 4 + 1], floats[$0 * 4 + 2])
        }
    }

    @Test func allPresetsValidateHaveUniqueNamesAndRenderInsideMaskOnly() throws {
        #expect(LocalMaskBrushPreset.allCases.count == 7)

        let engine = GradeEngine()
        let source = Self.makeTexturedColourImage()
        let insideRect = CGRect(x: 8, y: 4, width: 16, height: 12)
        let outsideRect = CGRect(x: 44, y: 20, width: 16, height: 12)
        let sourceInside = Self.readRegion(source, rect: insideRect, engine: engine)
        let sourceOutside = Self.readRegion(source, rect: outsideRect, engine: engine)
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.25)], radius: 0.28, hardness: 1.0)

        for preset in LocalMaskBrushPreset.allCases {
            #expect(!preset.title.isEmpty)
            #expect(!preset.accessibilityTitle.isEmpty)
            #expect(!preset.detail.isEmpty)
            #expect(!preset.systemImage.isEmpty)
            #expect(preset.defaultBrushSize > 0 && preset.defaultBrushSize <= 0.5)
            #expect((0...1).contains(preset.defaultBrushFeather))
            #expect((0...1).contains(preset.defaultBrushHardness))

            let adjustments = preset.adjustments
            #expect(!adjustments.isIdentity, "\(preset.rawValue) must have non-identity adjustments")
            #expect(adjustments.hasValidBounds, "\(preset.rawValue) adjustments must be within bounds")
            #expect(adjustments.vignette == 0)
            #expect(!adjustments.hasDepthEffects)

            var layer = preset.makeLayer()
            #expect(layer.name == "\(preset.title) Mask")
            #expect(layer.mask == .brush)
            #expect(layer.strength == 1.0)
            #expect(layer.isAdjustmentLayer && layer.isLocalMask && !layer.isHybrid)
            try layer.validateAdjustmentLayer()

            // Deduplicating against an existing layer increments the suffix.
            let second = preset.makeLayer(existingLayers: [layer], mask: .inverseBrush, strength: 0.75)
            #expect(second.name == "\(preset.title) Mask 2")
            #expect(second.mask == .inverseBrush && second.strength == 0.75)

            // Painting inside the lower-left corner changes pixels inside the mask and leaves outside untouched.
            layer.strokes = [stroke]
            let rendered = engine.applyStyleLayers(source, layers: [layer], resolve: { _ in nil })
            let renderedInside = Self.readRegion(rendered, rect: insideRect, engine: engine)
            let renderedOutside = Self.readRegion(rendered, rect: outsideRect, engine: engine)

            let insideDiff = zip(sourceInside, renderedInside)
                .map { simd_reduce_max(simd_abs($0 - $1)) }
                .max() ?? 0
            let outsideDiff = zip(sourceOutside, renderedOutside)
                .map { simd_reduce_max(simd_abs($0 - $1)) }
                .max() ?? .infinity
            #expect(insideDiff > 0.005, "\(preset.rawValue) should visibly alter painted pixels (diff=\(insideDiff))")
            #expect(outsideDiff == 0, "\(preset.rawValue) must not alter unpainted pixels (diff=\(outsideDiff))")
        }
    }

    @Test func retouchToolKindPreservesLegacyCasesAndMarksMigratedTonalBrushes() throws {
        let migrated: Set<RetouchToolKind> = [.dodge, .burn, .sponge, .clarity, .sharpen, .blur]
        let nonMigrated: Set<RetouchToolKind> = [.spotHeal, .heal, .clone, .patch, .smooth, .redEye]

        #expect(Set(RetouchToolKind.allCases) == migrated.union(nonMigrated))
        for tool in migrated {
            #expect(tool.isMigratedTonalBrush, "\(tool.rawValue) should be marked migrated")
        }
        for tool in nonMigrated {
            #expect(!tool.isMigratedTonalBrush, "\(tool.rawValue) should remain a primary TouchUp tool")
        }

        // Legacy saved tonal RetouchStroke still decodes and validates cleanly.
        let stroke = try RetouchStroke(
            tool: .dodge,
            points: [RetouchPoint(x: 0.5, y: 0.5)],
            radius: 0.05
        )
        let roundTripped = try JSONDecoder().decode(RetouchStroke.self, from: JSONEncoder().encode(stroke))
        #expect(roundTripped.tool == .dodge)
        try roundTripped.validate()
    }
}
