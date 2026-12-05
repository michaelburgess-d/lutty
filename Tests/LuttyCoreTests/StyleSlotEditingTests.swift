import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

// A legacy look shown as the bottom Style Layers row: a strength drag keeps the look's slot, so its darktable
// exposure stays on scene light, and is one Undo entry; other changes promote it. Tiny generated rows only.

private func slotRow(_ codes: [Float]) -> CIImage {
    let values: [Float] = codes.flatMap { [$0, $0, $0, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: codes.count, height: 1),
                   format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func slotRender(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func largestDifference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
    zip(a, b).map { simd_reduce_max(simd_abs($0 - $1)) }.max() ?? .infinity
}

/// An exposure-only darktable style, +1 stop with no black offset, which Lutty runs on scene light.
private func plusOneStop() throws -> Cube {
    var params = Data()
    for word in [UInt32(0), Float(0).bitPattern, Float(1).bitPattern, Float(50).bitPattern, Float(-4).bitPattern, 0] {
        withUnsafeBytes(of: word.littleEndian) { params.append(contentsOf: $0) }
    }
    let hex = params.map { String(format: "%02x", $0) }.joined()
    let xml = """
    <darktable_style version="1.0"><info><name>Plus one</name></info><style>
    <plugin><num>0</num><module>6</module><operation>exposure</operation><op_params>\(hex)</op_params>
    <enabled>1</enabled><blendop_params></blendop_params><multi_priority>0</multi_priority></plugin>
    </style></darktable_style>
    """
    return try StylePresets.darktable(Data(xml.utf8), name: "Plus one", library: [])
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StyleSlotEditingTests {
    private let asset = URL(fileURLWithPath: "/clips/log.mov")
    private let key = "/styles/plus.dtstyle"
    private let slotID = UUID()

    /// A grade saved before style layers: S-Log3 scene rendering with the look in its slot.
    private func legacyGrade(_ style: Cube) -> Grade {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        grade.look = style
        grade.strength = 1
        grade.layerStyles[key] = style
        grade.styleLayers = [StyleLayerDecision(name: "Warm", styleKey: StockLook.warm.rawValue, strength: 0.3)]
        return grade
    }

    private func slot(of grade: Grade) -> StyleLayerDecision {
        StyleLayerDecision(id: slotID, name: grade.look?.title ?? "", styleKey: key, strength: grade.strength)
    }

    @Test func strengthDragKeepsTheSlotsSceneExposureAsOneUndoEntry() throws {
        let style = try plusOneStop()
        #expect(style.sceneExposureGain == 2)
        let original = legacyGrade(style)
        var grade = original
        var history = EditHistory()
        let start = ContinuousClock.now
        // One held drag over 900 ms, through the displayed list as the slider binding writes it.
        for (step, value) in [0.8, 0.6, 0.5].enumerated() {
            let legacy = slot(of: grade)
            var row = legacy
            row.strength = value
            let next = try #require(StyleStackEditing.committing([row] + grade.styleLayers, slot: legacy,
                                                                 promotedID: UUID(), to: grade))
            #expect(next.look?.id == style.id && next.strength == value && next.styleLayers == original.styleLayers)
            let mergeKey = try #require(StyleStackEditing.slotStrengthEditKey(from: grade, to: next))
            history.record([.init(media: asset, before: grade, after: next)], label: "Edit Style Layers",
                           scope: .styles, coalescingKey: mergeKey, gesture: 7,
                           at: start.advanced(by: .milliseconds(450 * step)))
            grade = next
        }
        #expect(history.entries.count == 1)

        // The kept slot renders as the old grade at the new strength; the promoted layer is a different picture.
        let engine = GradeEngine()
        let ramp = slotRow([0.3, 0.41, 0.5, 0.6, 0.7])
        var expected = original
        expected.strength = 0.5
        let kept = slotRender(engine.render(ramp, with: grade), engine: engine)
        #expect(largestDifference(kept, slotRender(engine.render(ramp, with: expected), engine: engine)) < 1e-5)
        var promoted = original
        promoted.look = nil
        promoted.styleLayers.insert(StyleLayerDecision(name: style.title, styleKey: key, strength: 0.5), at: 0)
        #expect(largestDifference(kept, slotRender(engine.render(ramp, with: promoted), engine: engine)) > 0.002)

        // Undo restores the look at full strength in one step; Redo brings the drag back.
        let undo = try #require(history.perform(.undo, current: { _ in grade }) { _ in .unmarked })
        let restored = try #require(undo.grades[asset])
        #expect(restored.look?.id == style.id && restored.strength == 1 && restored.styleLayers == original.styleLayers)
        #expect(history.perform(.undo, current: { _ in restored }, currentMark: { _ in .unmarked }) == nil)
        let redo = try #require(history.perform(.redo, current: { _ in restored }) { _ in .unmarked })
        let redone = try #require(redo.grades[asset])
        #expect(redone.look?.id == style.id && redone.strength == 0.5)
    }

    @Test func otherSlotChangesPromoteAndOrdinaryLayersAreUnaffected() throws {
        let style = try plusOneStop()
        let original = legacyGrade(style)
        let legacy = slot(of: original)
        // Nothing changed.
        #expect(StyleStackEditing.committing([legacy] + original.styleLayers, slot: legacy, promotedID: UUID(),
                                             to: original) == nil)
        // Hiding the row, or strength with another change, needs a layer: one grade change promotes the look.
        var hidden = legacy
        hidden.enabled = false
        hidden.strength = 0.4
        let promotedID = UUID()
        let promoted = try #require(StyleStackEditing.committing([hidden] + original.styleLayers, slot: legacy,
                                                                 promotedID: promotedID, to: original))
        #expect(promoted.look == nil && promoted.styleLayers.count == 2)
        #expect(promoted.styleLayers[0].id == promotedID && !promoted.styleLayers[0].enabled
                    && promoted.styleLayers[0].strength == 0.4 && promoted.styleLayers[1] == original.styleLayers[0])
        // Reordering promotes and keeps the displayed order.
        let reordered = try #require(StyleStackEditing.committing(original.styleLayers + [legacy], slot: legacy,
                                                                  promotedID: promotedID, to: original))
        #expect(reordered.look == nil && reordered.styleLayers.map(\.id) == [original.styleLayers[0].id, promotedID])
        // Out-of-range strength is clamped.
        var loud = legacy
        loud.strength = 3
        #expect(StyleStackEditing.committing([loud] + original.styleLayers, slot: legacy, promotedID: UUID(),
                                             to: original)?.strength == 1)

        // The slot's merge key is only for its strength; layer edits keep their own keys, and a new look is a new edit.
        var layerStrength = original
        layerStrength.styleLayers[0].strength = 0.9
        #expect(StyleStackEditing.slotStrengthEditKey(from: original, to: layerStrength) == nil)
        var noLook = Grade()
        noLook.strength = 0.5
        #expect(StyleStackEditing.slotStrengthEditKey(from: Grade(), to: noLook) == nil)
        var otherLook = original
        otherLook.look = Cube(stock: .warm)
        otherLook.strength = 0.5
        #expect(StyleStackEditing.slotStrengthEditKey(from: original, to: otherLook) == nil)
        var both = original
        both.strength = 0.5
        both.picture.exposure = 0.2
        #expect(StyleStackEditing.slotStrengthEditKey(from: original, to: both) == nil)
        var withShotMatch = original
        withShotMatch.strength = 0.5
        withShotMatch.shotMatch = ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 0.2))
        #expect(StyleStackEditing.slotStrengthEditKey(from: original, to: withShotMatch) == nil)
    }
}
