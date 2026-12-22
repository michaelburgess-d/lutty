import CoreImage
import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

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
