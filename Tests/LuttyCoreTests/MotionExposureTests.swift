import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MotionExposureTests {
    @Test func cameraShiftLeavesTextureSharpAndMovingLightLeavesATrail() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var files: [URL] = []
        let context = SharedCIContexts.working
        let space = GradeEngine.sRGB
        for shift in 0...2 {
            var bytes = Data()
            for y in 0..<36 {
                for column in 0..<64 {
                    let x = (column + 64 - shift) % 64
                    var value = UInt8(60 + (x * 73 + y * 47 + x * y * 13) % 150)
                    if x < 16 { value = x == 5 + shift ? 255 : 0 }
                    bytes.append(contentsOf: [value, value, value, 255])
                }
            }
            let image = CIImage(bitmapData: bytes, bytesPerRow: 256, size: CGSize(width: 64, height: 36),
                                format: .RGBA8, colorSpace: space)
            let url = folder.appending(path: "\(shift).png")
            try context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: space)
            files.append(url)
        }
        let result = try await MotionExposure.burst(files, key: 1)
        let output = try #require(CIImage(data: result.png))
        let renderer = try BracketDecoder.Renderer()
        let decoded = try renderer.render(output, limit: 64)
        let original = try renderer.render(try #require(CIImage(contentsOf: files[0])), limit: 64)
        try #require(decoded.width == 62 && decoded.height == 36)
        for x in 5...7 { #expect(abs(decoded.pixels[x].x - 1.0 / 3) < 0.01) }
        for x in 17..<62 { #expect(abs(decoded.pixels[x].x - original.pixels[x].x) < 0.01) }
    }
}
