import CoreImage
import Foundation
import ImageIO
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
        let url = repositoryRoot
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
        // A single real RAW with simulated shutter changes exercises registration
        // on natural texture. It cannot establish camera exposure response.
        let scene = result.reference
        func scaled(_ scale: Float) -> [SIMD3<Float>] {
            scene.map { p in
                let v = p * scale
                return SIMD3(min(1, v.x), min(1, v.y), min(1, v.z))
            }
        }
        let proof = try BracketProof.compare(short: scaled(0.25), reference: scaled(1), long: scaled(4),
                                              width: result.width, height: result.height, shortRatio: 0.25, longRatio: 4)
        #expect(proof.short.dx == 0 && proof.short.dy == 0)
        #expect(proof.long.dx == 0 && proof.long.dy == 0)
    }

    @Test(.fastTest)
    func proofMapsReferenceAndRecoveredHighlightsWithTheSameShoulder() throws {
        let w = 64, h = 36
        let scene: [SIMD3<Float>] = (0..<(w * h)).map { i in
            let x = i % w, y = i / w
            let level: Float = y < 6 ? 2 : 0.04 + Float((x * 73 + y * 47 + x * y * 13) % 251) / 1600
            return SIMD3(repeating: level)
        }
        func exposure(_ ratio: Float) -> [SIMD3<Float>] {
            scene.map { SIMD3(repeating: min(1, $0.x * ratio)) }
        }
        let reference = exposure(1)
        let proof = try BracketProof.compare(short: exposure(0.25), reference: reference, long: exposure(4),
                                              width: w, height: h, shortRatio: 0.25, longRatio: 4)
        #expect(proof.recovered == 6 * w)
        #expect(proof.clipped == 0)
        // A moving pixel on the first row of the second strip must protect
        // its neighbour in the first. The rest of the sky stays above white.
        typealias Burst = RawBurstDevelopment
        var native = [reference, exposure(0.25), exposure(4)].map { frame in
            frame.map { Burst.Pixel(Float16($0.x), Float16($0.y), Float16($0.z), 1) }
        }
        native[1][6 * w + 10] = Burst.Pixel(0.8, 0.8, 0.8, 1)
        let plan = Burst.Plan(reference: 0, ratios: [1, 0.25, 4], offsets: [.zero, .zero, .zero],
                              width: w, height: h)
        let (master, _) = try Burst.render(native, width: w, height: h, plan: plan, stripRows: 6)
        let renderer = try BracketDecoder.Renderer()
        let pixels = try renderer.native(master, width: w, height: h)
        #expect(pixels[0].x == 2)
        #expect(pixels[5 * w + 10].x == 1)
        #expect(pixels[5 * w + 12].x == 2)
        #expect(pixels.last!.x < 0.25)
        let display = try renderer.render(proof.comparison, limit: 2 * w)
        try #require(display.width == 2 * w && display.height == h)
        #expect(abs(display.pixels[0].x - 0.75) < 0.001)
        #expect(abs(display.pixels[w].x - 0.875) < 0.001)
        #expect(abs(display.pixels[2 * w * h - 1].x - scene[w * h - 1].x) < 0.001)
        // Round-trip through the CLI's 8-bit sRGB delivery format. A single
        // shared curve should still leave the recovered patch visibly brighter.
        let png = try #require(SharedCIContexts.working.pngRepresentation(
            of: proof.comparison, format: .RGBA8, colorSpace: GradeEngine.sRGB))
        let output = try #require(CIImage(data: png))
        let saved = try BracketDecoder.Renderer().render(output, limit: 2 * w)
        try #require(saved.width == display.width && saved.height == display.height)
        #expect(zip(saved.pixels, display.pixels).allSatisfy { abs($0.x - $1.x) < 0.01 })
        #expect(throws: (any Error).self) {
            try BracketProof.measuredRatio(reference, reference: reference, expected: 0.25)
        }
    }

    @Test(arguments: ["tiff", "heic"])
    func deliveryKeepsHighlightsAndChecksSourcesBeforePublish(ext: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("result." + ext)
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let white = try #require(CGColor(colorSpace: space, components: [2, 2, 2, 1]))
        let patch = CIImage(color: CIColor(cgColor: white)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
            .settingProperties([kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFArtist as String: "private"]])
        #expect(throws: CancellationError.self) {
            try BurstDelivery.write(patch, to: url) { throw CancellationError() }
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try BurstDelivery.write(patch, to: url) {}
        let saved = try #require(CIImage(contentsOf: url))
        let result = try BracketDecoder.Renderer().render(saved, limit: 64)
        let level = try #require(result.pixels.first).x
        #expect(abs(level - (ext == "heic" ? 2 : 0.875)) < 0.06)
        #expect(!String(describing: saved.properties).contains("private"))
        let original = try Data(contentsOf: url)
        #expect(throws: (any Error).self) { try BurstDelivery.write(patch, to: url) {} }
        #expect(try Data(contentsOf: url) == original)
    }
}
