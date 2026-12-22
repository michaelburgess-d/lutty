import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Test(.fastTest, .timeLimit(.minutes(1))) func textDragAndResizeUseTheCroppedCanvasAndKeepTheOppositeCorner() throws {
    let canvas = CGRect(x: 30, y: -15, width: 900, height: 500)
    var overlay = TextPreset.editorialTitle.overlay()
    overlay.content = "Chapter"
    let layout = try #require(overlay.layout(in: canvas))

    let moved = layout.moved(overlay, by: CGVector(dx: -2000, dy: 2000))
    let movedLayout = try #require(moved.layout(in: canvas))
    #expect(abs(movedLayout.rect.minX - canvas.minX) < 0.001)
    #expect(abs(movedLayout.rect.maxY - canvas.maxY) < 0.001)

    let delta = CGVector(dx: 30, dy: 0)
    let locked = layout.resized(overlay, by: delta, at: .topRight)
    let lockedRect = try #require(locked.layout(in: canvas)).rect
    #expect(lockedRect.width > layout.rect.width)
    #expect(abs(lockedRect.width / lockedRect.height - layout.rect.width / layout.rect.height) < 0.001)
    #expect(abs(lockedRect.minX - layout.rect.minX) < 0.001)
    #expect(abs(lockedRect.minY - layout.rect.minY) < 0.001)

    let unlocked = layout.resized(overlay, by: delta, at: .topRight, locked: false)
    let unlockedRect = try #require(unlocked.layout(in: canvas)).rect
    #expect(abs(unlockedRect.width - layout.rect.width - delta.dx) < 0.001)
    #expect(abs(unlockedRect.height - layout.rect.height) < 0.001)
    #expect(abs(unlockedRect.minX - layout.rect.minX) < 0.001)
    #expect(abs(unlockedRect.minY - layout.rect.minY) < 0.001)

    // On a narrow canvas a title grows to the edge and no further.
    let narrow = CGRect(x: 0, y: 0, width: 70, height: 400)
    let original = try #require(overlay.layout(in: narrow))
    let resized = original.resized(overlay, by: CGVector(dx: 500, dy: 500), at: .topRight, locked: false)
    let result = try #require(resized.layout(in: narrow)).rect
    #expect(result.maxX <= narrow.maxX + 0.001 && result.maxY <= narrow.maxY + 0.001)
    #expect(abs(result.minX - original.rect.minX) < 0.001 && abs(result.minY - original.rect.minY) < 0.001)

    // On a small title every handle is within reach, and the nearest one is taken.
    let small = CGRect(x: 12, y: 34, width: 6, height: 6)
    for corner in TextOverlayLayout.Corner.allCases {
        #expect(TextOverlayLayout.Corner.nearest(to: corner.point(in: small), in: small, tolerance: 7) == corner)
    }
    #expect(TextOverlayLayout.Corner.nearest(to: .zero, in: small, tolerance: 7) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func exportPreviewAtViewerSizeKeepsTheExportTextLayout() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let input = folder.appendingPathComponent("in.png")
    let output = folder.appendingPathComponent("out.png")
    let canvas = CGRect(x: 0, y: 0, width: 320, height: 180)
    let engine = GradeEngine()
    let black = CIImage(color: .black).cropped(to: canvas)
    try engine.context.writePNGRepresentation(of: black, to: input, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    var overlay = TextOverlay()
    overlay.fontScale = 0.035
    overlay.content = Array(repeating: "word", count: 73).joined(separator: " ")
    var grade = Grade()
    grade.textOverlays = [overlay]
    let plan = try await ProductionExport.plan(source: input, grade: grade, destination: output,
                                               preset: "custom", aspect: "keep",
                                               settings: ["format": "png", "longEdge": "1920"])
    let target = ProductionExport.renderPreview(black, plan: plan, grade: grade, engine: engine)
    let expected = target.transformed(by: CGAffineTransform(scaleX: 1 / 6, y: 1 / 6))
    let preview = ProductionExport.renderPreview(black, plan: plan, grade: grade, engine: engine, size: canvas.size)
    let previewed = glyphExtent(of: preview, engine: engine)
    #expect(!previewed.isNull)
    #expect(previewed == glyphExtent(of: expected, engine: engine))

    // A title stretched to twice its width is that wide in the viewer and in the exported file.
    var word = TextPreset.editorialTitle.overlay()
    word.content = "TYPE"
    grade.textOverlays = [word]
    let regular = glyphExtent(of: engine.render(black, with: grade), engine: engine)
    word.scaleX = 2
    grade.textOverlays = [word]
    let viewed = glyphExtent(of: engine.render(black, with: grade), engine: engine)
    try await ProductionExport.run(source: input, grade: grade, destination: output, preset: "custom",
                                   aspect: "keep", includeLocation: false, settings: ["format": "png"])
    let exported = glyphExtent(of: try engine.openStill(output), engine: engine)
    #expect(regular.width > 0)
    #expect(exported.width > regular.width * 1.75)
    #expect(abs(exported.height - regular.height) <= 2)
    #expect(exported == viewed)
}

private func glyphExtent(of image: CIImage, engine: GradeEngine) -> CGRect {
    let width = Int(image.extent.width)
    let height = Int(image.extent.height)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        engine.context.render(image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                              bounds: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    var bounds = CGRect.null
    for y in 0..<height {
        for x in 0..<width where pixels[(y * width + x) * 4] > 40 {
            bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return bounds
}
