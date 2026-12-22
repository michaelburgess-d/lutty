import LuttyCore
import LuttyTestSupport
import Testing

@Test(.fastTest, .timeLimit(.minutes(1))) func choosingOneStyleReplacesOnlyWholeFrameLooksAndPreservesLocalMasks() {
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
}

@Test(.fastTest, .timeLimit(.minutes(1))) func togglingAndStackingBaseLooksStayBelowLocalMasks() {
    let local = StyleLayerDecision.adjustmentBrush(name: "Dodge Mask", adjustments: LocalMaskBrushPreset.dodge.adjustments)
    var layers = [StyleLayerDecision(styleKey: "ethereal"), local]

    let appended = StyleTileSelection.toggle.apply(key: "dramatic", name: "Dramatic", to: &layers)
    #expect(layers.count == 3)
    #expect(layers[0].styleKey == "ethereal" && layers[0].enabled)
    #expect(layers[1].id == appended && layers[1].styleKey == "dramatic" && layers[1].enabled)
    #expect(layers[2].id == local.id)

    let stacked = StyleStackEditing.stackBaseLook(key: "warm", name: "Warm", strength: 0.65, in: &layers)
    #expect(layers.count == 4)
    #expect(layers[2].id == stacked && layers[2].strength == 0.65 && layers[2].isWholeFrameLook)
    #expect(layers[3].id == local.id && layers[3].isLocalMask)

    // Re-stacking an existing disabled whole-frame look re-enables it in place without duplicating it.
    layers[0].enabled = false
    let reenabled = StyleStackEditing.stackBaseLook(key: "ethereal", name: "Ethereal", strength: 0.5, in: &layers)
    #expect(layers.count == 4)
    #expect(reenabled == layers[0].id && layers[0].enabled && layers[0].strength == 0.5)

    let chosen = StyleTileSelection.only.apply(key: "cyanotype", name: "Cyanotype", to: &layers)
    #expect(layers.count == 2)
    #expect(layers[0].id == chosen && layers[0].enabled)
    #expect(layers[1].id == local.id)
}
