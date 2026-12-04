import CoreImage
import Foundation
import LuttyCore
import Testing

@Test(.fastTest, .timeLimit(.minutes(1))) func creativeLooksRenderAndHonorZeroStrength() throws {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.45, green: 0.30, blue: 0.23))
        .cropped(to: CGRect(x: 0, y: 0, width: 24, height: 24))
    let original = try renderBytes(source, using: engine)
    let looks: [StockLook] = [.dramatic, .ethereal, .luminous, .cyanotype, .orangeBlue, .violetGold, .neonDusk]
    var outputs: Set<Data> = []
    for look in looks {
        var grade = Grade()
        grade.look = Cube(stock: look)
        grade.strength = 0
        #expect(try renderBytes(engine.render(source, with: grade), using: engine) == original)
        grade.strength = 1
        let rendered = try renderBytes(engine.render(source, with: grade), using: engine)
        #expect(rendered != original, "\(look) must change the pixels")
        outputs.insert(rendered)
    }
    #expect(outputs.count == looks.count)
    #expect(StockLook(name: "Orange & Blue") == .orangeBlue)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func layerGrainIsDeterministicAndOptional() throws {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.45, green: 0.45, blue: 0.45))
        .cropped(to: CGRect(x: 0, y: 0, width: 48, height: 48))
    var grade = Grade()
    grade.styleLayers = [.init(styleKey: "natural", texture: StyleTexture(grain: 0.8))]
    let first = try renderBytes(engine.render(source, with: grade), using: engine)
    let second = try renderBytes(engine.render(source, with: grade), using: engine)
    #expect(first == second)
    #expect(first != (try renderBytes(source, using: engine)))
    grade.styleLayers[0].enabled = false
    #expect(try renderBytes(engine.render(source, with: grade), using: engine) == renderBytes(source, using: engine))
}

private func renderBytes(_ image: CIImage, using engine: GradeEngine) throws -> Data {
    try #require(engine.context.pngRepresentation(of: image, format: .RGBA8, colorSpace: GradeEngine.sRGB))
}
