import LuttyCore
import Testing

@Test func choosingOneStyleKeepsTheOtherLayersAvailable() {
    let warm = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.35)
    let cool = StyleLayerDecision(name: "Cool", styleKey: "cool")
    let mask = StyleLayerDecision(name: "Warm Mask", styleKey: "warm", mask: .brush)
    var layers = [warm, cool, mask]

    #expect(StyleTileSelection.only.apply(key: "warm", name: warm.name, to: &layers) == warm.id)
    #expect(layers.map(\.enabled) == [true, false, false])
    #expect(layers.map(\.id) == [warm.id, cool.id, mask.id])
    #expect(layers[0].strength == warm.strength)

    StyleTileSelection.toggle.apply(key: "cool", name: cool.name, to: &layers)
    #expect(layers.map(\.enabled) == [true, true, false])
    StyleTileSelection.toggle.apply(key: "warm", name: warm.name, to: &layers)
    #expect(layers.map(\.enabled) == [false, true, false])

    StyleTileSelection.only.apply(key: nil, name: "Original", to: &layers)
    #expect(layers.map(\.enabled) == [false, false, false])
    #expect(layers.map(\.id) == [warm.id, cool.id, mask.id])
}

@Test func togglingAnUnusedStyleAddsItWithoutTurningOthersOff() {
    var layers = [StyleLayerDecision(styleKey: "ethereal")]

    let appended = StyleTileSelection.toggle.apply(key: "dramatic", name: "Dramatic", to: &layers)
    #expect(layers.map(\.enabled) == [true, true])
    #expect(layers.last?.id == appended)

    let chosen = StyleTileSelection.only.apply(key: "cyanotype", name: "Cyanotype", to: &layers)
    #expect(layers.map(\.enabled) == [false, false, true])
    #expect(layers.last?.id == chosen)
}
