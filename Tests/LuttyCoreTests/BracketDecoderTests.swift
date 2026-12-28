import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)))
struct BracketDecoderTests {
    @Test(.fastTest)
    func linearRampKeepsStopsAndReadsFromTopLeft() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let levels: [CGFloat] = [0.125, 0.5, 2]
        var ramp = CIImage.empty()
        for (x, level) in levels.enumerated() {
            let colour = try #require(CGColor(colorSpace: space, components: [level, 0.25, 0.75, 1]))
            let patch = CIImage(color: CIColor(cgColor: colour))
                .cropped(to: CGRect(x: x + 7, y: 12, width: 1, height: 1))
            ramp = patch.composited(over: ramp)
        }
        let bottom = CIImage(color: .black).cropped(to: CGRect(x: 7, y: 11, width: 3, height: 1))
        let result = try BracketDecoder.Renderer().render(ramp.composited(over: bottom), limit: 3)
        try #require(result.width == 3 && result.height == 2 && result.pixels.count == 6)
        for (x, level) in levels.enumerated() {
            let pixel = result.pixels[x]
            #expect(abs(pixel.x - Float(level)) < 0.001)
            #expect(abs(pixel.y - 0.25) < 0.001)
            #expect(abs(pixel.z - 0.75) < 0.001)
            #expect(result.pixels[x + 3] == .zero)
        }
    }

    @Test(.tags(.media), .mediaTest)
    func sameSonyRAWDevelopsConsistentlyInAllSlots() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Samples/Media/Sony-a7IV.ARW")
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try #require(bytes > 1_000_000, "Fetch the Sony RAW sample with Git LFS.")
        let result = try BracketDecoder.decode(short: url, reference: url, long: url, maxDimension: 256)
        #expect((1...256).contains(max(result.width, result.height)))
        #expect(result.reference.count == result.width * result.height)
        #expect(result.reference.contains { $0.y > 0.01 })
        for frame in [result.short, result.long] {
            try #require(frame.count == result.reference.count)
            #expect(zip(frame, result.reference).allSatisfy { a, b in
                abs(a.x - b.x) < 0.001 && abs(a.y - b.y) < 0.001 && abs(a.z - b.z) < 0.001
            })
        }
    }
}
