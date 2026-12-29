import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)))
struct BracketDecoderTests {
    private static let bursts = repositoryRoot.appending(path: ".build/burst-fixtures")

    // An independent handheld exposure is a noisy comparison, not ground truth.
    // Align it once to the same reference and compare both on identical support.
    @Test(.tags(.media), .mediaTest,
          .enabled(if: FileManager.default.fileExists(atPath: bursts.appending(path: "0006_20160727_200154_366").path),
                   "Run Scripts/samples/fetch-reference-fixtures.py --bursts for the HDR+ trial"),
          arguments: ["0006_20160727_200154_366", "33TJ_20150606_224837_294"])
    func cleanPredictsHeldOutExposure(id: String) throws {
        let files = (0..<4).map { Self.bursts.appending(path: "\(id)/payload_N00\($0).dng") }
        let (frames, width, height) = try BracketDecoder.decode(files, maxDimension: 512)
        let merged = try CleanBurst.merge(Array(frames.prefix(3)), width: width, height: height)
        let single = frames[merged.referenceIndex]
        let held = try #require(try BracketAlignment.alignBurst(frames[3], to: single,
            width: width, height: height, exposureRatio: 1))
        var before = 0.0, after = 0.0, samples = 0
        for i in single.indices where held.pixels[i].x.isFinite {
            let a = single[i] - held.pixels[i]
            let b = merged.pixels[i] - held.pixels[i]
            before += Double((a * a).sum())
            after += Double((b * b).sum())
            samples += 1
        }
        print("HDR+ \(id) reference \(merged.referenceIndex), motion \(merged.motionPixels), MSE ratio \(after / before)")
        #expect(samples > single.count * 3 / 4)
        #expect(after < before)
    }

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

    @Test(.fastTest, arguments: [Float(-0.018), Float(0.014)])
    func handheldWindowWithForegroundParallax(angle: Float) throws {
        typealias Burst = RawBurstDevelopment
        let w = 160, h = 112
        // Analytic scene, sampled independently at each camera pose. The
        // foreground moves across a strip boundary, outside the fitted plane.
        func frame(_ ratio: Float, roll: Float) -> [Burst.Pixel] {
            var pixels: [Burst.Pixel] = []
            for y in 0..<h {
                for x in 0..<w {
                    let u = Float(x) - 79.5, v = Float(y) - 55.5
                    let a = cos(roll) * u + sin(roll) * v
                    let b = cos(roll) * v - sin(roll) * u
                    var light = 0.13 + 0.04 * sin(0.19 * a + 0.002 * b * b)
                    light += 0.045 * cos(0.26 * b - 0.001 * a * a)
                    if b < -32 { light = 2 + 0.6 * sin(0.25 * a) }
                    if abs(a - (roll == 0 ? 10 : 17)) < 5 && abs(b) < 14 { light = 0.7 }
                    let value = Float16(min(1, light * ratio))
                    pixels.append(Burst.Pixel(value, value, value, 1))
                }
            }
            return pixels
        }
        let frames = [frame(1, roll: 0), frame(0.25, roll: angle), frame(4, roll: 0)]
        let decoded = frames.map { $0.map(Burst.rgb) }
        let proof = try BracketProof.compare(short: decoded[1], reference: decoded[0], long: decoded[2],
                                             width: w, height: h, shortRatio: 0.25, longRatio: 4)
        #expect(abs(proof.short.angle - angle) < 0.002)
        let plan = Burst.Plan(reference: 0, ratios: [1, 0.25, 4], offsets: [.zero, .zero, .zero],
                              width: w, height: h, angles: [0, proof.short.angle, 0])
        let (master, _, angles) = try Burst.render(frames, width: w, height: h, plan: plan, stripRows: 8)
        #expect(abs(angles[1] - angle) < 0.002)
        let renderer = try BracketDecoder.Renderer()
        let result = try renderer.native(master, width: w, height: h)
        let display = try renderer.native(proof.comparison, width: 2 * w, height: h)
        for x in [87, 99] {
            #expect(result[56 * w + x] == frames[0][56 * w + x])
        }
        for x in stride(from: 8, to: w - 8, by: 7) {
            let expected = 2 + 0.6 * sin(0.25 * (Float(x) - 79.5))
            let value = Float(result[10 * w + x].x)
            #expect(abs(value - expected) < 0.05)
            #expect(abs(Float(display[21 * w + x].x) - (1 - 0.25 / value)) < 0.005)
        }
    }

    @Test(.fastTest)
    func fractionalShiftRecoversWindowDetailAcrossStrips() throws {
        typealias Burst = RawBurstDevelopment
        let w = 64, h = 36
        // Only the short exposure resolves the bright stripes. Vary the
        // spacing below them so the surrounding wall identifies the shift.
        func scene(_ x: Float, _ y: Float) -> Float {
            if y < 7 { return 2 + 0.6 * sin(0.8 * x) }
            let horizontal = sin(0.009 * x * x + 0.13 * y)
            let vertical = cos(0.021 * y * y - 0.23 * x)
            return 0.13 + 0.05 * horizontal + 0.05 * vertical
        }
        func frame(_ ratio: Float, dx: Float = 0, dy: Float = 0) -> [Burst.Pixel] {
            (0..<(w * h)).map { i in
                let level = scene(Float(i % w) - dx, Float(i / w) - dy)
                let v = Float16(min(1, level * ratio))
                return Burst.Pixel(v, v, v, 1)
            }
        }
        let frames = [frame(1), frame(0.25, dx: 1.5, dy: -0.25), frame(4)]
        let decoded = frames.map { $0.map(Burst.rgb) }
        let proof = try BracketProof.compare(short: decoded[1], reference: decoded[0], long: decoded[2],
                                             width: w, height: h, shortRatio: 0.25, longRatio: 4)
        #expect(abs(proof.short.dx - 1.5) <= 0.0625)
        #expect(abs(proof.short.dy + 0.25) <= 0.0625)
        let plan = Burst.Plan(reference: 0, ratios: [1, 0.25, 4], offsets: [.zero, SIMD2(0.75, -0.125), .zero],
                              width: w / 2, height: h / 2)
        let (master, offsets, _) = try Burst.render(frames, width: w, height: h, plan: plan, stripRows: 3)
        let renderer = try BracketDecoder.Renderer()
        let pixels = try renderer.native(master, width: w, height: h)
        let comparison = try renderer.native(proof.comparison, width: w * 2, height: h)
        #expect(abs(offsets[1].x - 1.5) <= 0.0625)
        #expect(abs(offsets[1].y + 0.25) <= 0.0625)
        #expect(pixels[0] == frames[0][0])
        #expect(pixels[3 * w + w - 2] == frames[0][3 * w + w - 2])
        for y in 2...4 {
            for x in 2..<(w - 2) {
                let value = Float(pixels[y * w + x].x)
                #expect(abs(value - scene(Float(x), Float(y))) < 0.09)
                let mapped = 1 - 0.25 / value
                #expect(abs(Float(comparison[y * 2 * w + w + x].x) - mapped) < 0.005)
            }
        }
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
        let (master, _, _) = try Burst.render(native, width: w, height: h, plan: plan, stripRows: 6)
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
