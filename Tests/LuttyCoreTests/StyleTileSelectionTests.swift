import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Test(.fastTest, .timeLimit(.minutes(1))) func choosingStackingAndBrushingStylesPreservesLocalMasks() {
    var warm = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.35, enabled: false)
    let cool = StyleLayerDecision(name: "Cool", styleKey: "cool")
    let brushMask = StyleLayerDecision(name: "Warm Mask", styleKey: "warm", mask: .brush)
    let inverseMask = StyleLayerDecision(name: "Inverse Lift", mask: .inverseBrush, adjustments: PictureAdjustments())
    var smartMask = StyleLayerDecision(name: "Subject", styleKey: "cool")
    SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &smartMask)
    var layers = [warm, cool, brushMask, inverseMask, smartMask]

    // `.only` replaces whole-frame base looks and preserves all Local Masks after the base look.
    #expect(StyleTileSelection.only.apply(key: "warm", name: warm.name, to: &layers) == warm.id)
    warm.enabled = true
    #expect(layers == [warm, brushMask, inverseMask, smartMask])

    // `.toggle` inserts new whole-frame LUT at the end of the base-look band, below Local Masks.
    let addedCool = StyleTileSelection.toggle.apply(key: "cool", name: cool.name, to: &layers)
    #expect(layers.count == 5)
    #expect(layers[0].id == warm.id && layers[0].enabled)
    #expect(layers[1].id == addedCool && layers[1].styleKey == "cool" && layers[1].mask == .whole)
    #expect(Array(layers.dropFirst(2)) == [brushMask, inverseMask, smartMask])

    // Toggling an existing whole-frame LUT flips its enabled state without moving masks.
    StyleTileSelection.toggle.apply(key: "warm", name: warm.name, to: &layers)
    #expect(layers[0].enabled == false && layers[1].enabled == true)

    // `Original` (`key: nil`) removes ONLY whole-frame base layers and preserves every Local Mask.
    StyleTileSelection.only.apply(key: nil, name: "Original", to: &layers)
    #expect(layers == [brushMask, inverseMask, smartMask])

    // Stacking adds above the other whole-frame looks, and only turns up a look that is already there.
    layers = [warm, brushMask]
    let stacked = StyleStackEditing.stackBaseLook(key: "vivid", name: "Vivid", strength: 0.65, in: &layers)
    #expect(layers.map(\.id) == [warm.id, stacked, brushMask.id] && layers[1].strength == 0.65 && layers[1].isWholeFrameLook)
    layers[0].enabled = false
    #expect(StyleStackEditing.stackBaseLook(key: "warm", name: "Warm", strength: 0.5, in: &layers) == warm.id)
    #expect(layers.count == 3 && layers[0].enabled && layers[0].strength == 0.5)

    // Brushing a style in goes on top of everything and starts unpainted.
    let brushed = StyleStackEditing.brushIn(key: "mono", name: "Mono", to: &layers)
    #expect(layers.count == 4 && layers[3].id == brushed && layers[3].mask == .brush && layers[3].strokes.isEmpty)
    #expect(layers[3].name == "Mono Brush")
    let inverse = StyleStackEditing.brushIn(key: "warm", name: "Warm", inverse: true, to: &layers)
    #expect(layers.count == 5 && layers[4].id == inverse && layers[4].mask == .inverseBrush)

    // Changing a painted layer's style keeps the painting, the other layers and a name the user chose.
    let strokes = [StyleBrushStroke(points: [.init(x: 0.5, y: 0.5)], radius: 0.1)]
    let painted = StyleLayerDecision(name: "Mono Brush", styleKey: "mono", mask: .brush, strokes: strokes)
    let named = StyleLayerDecision(name: "Sky", styleKey: "cool", mask: .brush)
    layers = [warm, painted, named]
    #expect(StyleStackEditing.assign(key: "vivid", name: "Vivid", toLayer: painted.id, in: &layers))
    #expect(layers[0] == warm && layers[2] == named)
    #expect(layers[1].styleKey == "vivid" && layers[1].strokes == strokes && layers[1].name == "Vivid Brush")
    #expect(StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: named.id, in: &layers) && layers[2].name == "Sky")
    let before = layers
    #expect(!StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: UUID(), in: &layers) && layers == before)
}
