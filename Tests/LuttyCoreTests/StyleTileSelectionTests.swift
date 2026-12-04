import LuttyCore
import Testing

@Test(.fastTest, .timeLimit(.minutes(1))) func choosingOneStyleReplacesTheStackAndKeepsItsSettings() {
    var warm = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.35, enabled: false)
    let cool = StyleLayerDecision(name: "Cool", styleKey: "cool")
    let mask = StyleLayerDecision(name: "Warm Mask", styleKey: "warm", mask: .brush)
    var layers = [warm, cool, mask]

    #expect(StyleTileSelection.only.apply(key: "warm", name: warm.name, to: &layers) == warm.id)
    warm.enabled = true
    #expect(layers == [warm])

    StyleTileSelection.toggle.apply(key: "cool", name: cool.name, to: &layers)
    #expect(layers.map(\.enabled) == [true, true])
    StyleTileSelection.toggle.apply(key: "warm", name: warm.name, to: &layers)
    #expect(layers.map(\.enabled) == [false, true])

    StyleTileSelection.only.apply(key: nil, name: "Original", to: &layers)
    #expect(layers.isEmpty)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func togglingAnUnusedStyleAddsItWithoutTurningOthersOff() {
    var layers = [StyleLayerDecision(styleKey: "ethereal")]

    let appended = StyleTileSelection.toggle.apply(key: "dramatic", name: "Dramatic", to: &layers)
    #expect(layers.map(\.enabled) == [true, true])
    #expect(layers.last?.id == appended)

    let chosen = StyleTileSelection.only.apply(key: "cyanotype", name: "Cyanotype", to: &layers)
    #expect(layers.map(\.enabled) == [true])
    #expect(layers.last?.id == chosen)
}
