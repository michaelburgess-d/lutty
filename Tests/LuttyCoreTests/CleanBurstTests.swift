import Foundation
import LuttyFoundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CleanBurstTests {
    private typealias RGB = SIMD3<Float>
    private let width = 64, height = 36

    private func scene(_ x: Int, _ y: Int) -> RGB {
        if x < 24 { return RGB(repeating: 0.04) }
        let pattern = (x * 73 + y * 47 + x * y * 13) % 251
        let level = 0.06 + Float(pattern) / 800
        return RGB(level, level * 0.8, level * 0.6)
    }

    private func frame(_ seed: Int, dx: Int = 0, dy: Int = 0) -> [RGB] {
        var state = UInt32(seed + 1)
        return (0..<(width * height)).map { i in
            let x = (i % width - dx + width) % width
            let y = (i / width - dy + height) % height
            state = state &* 1664525 &+ 1013904223
            let noise = Float(Int(state >> 24) - 128) / 32000
            return scene(x, y) + RGB(repeating: noise)
        }
    }

    @Test(arguments: [3, 8])
    func translatedBurstReducesShadowNoiseAndPreservesTexture(count: Int) throws {
        let frames = (0..<count).map { frame($0, dx: $0, dy: -($0 % 3)) }
        let result = try CleanBurst.merge(frames, width: width, height: height)
        let r = result.referenceIndex
        var before: Float = 0, after: Float = 0
        var worstError: Float = 0
        for y in 3..<height - 3 {
            for x in 8..<width - 8 {
                let i = y * width + x
                let truth = scene(x - r, y + r % 3)
                if x - r < 24 {
                    let a = frames[r][i].x - truth.x
                    let b = result.pixels[i].x - truth.x
                    before += a * a
                    after += b * b
                } else {
                    worstError = max(worstError, abs(result.pixels[i].x - truth.x))
                }
            }
        }
        #expect(after < before * (1.5 / Float(count)))
        #expect(worstError <= 0.0041)
        #expect(result.motionPixels == 0)
        let uncovered = r == 0 ? width - 1 : 0
        #expect(result.pixels[uncovered] == frames[r][uncovered])
    }

    @Test func replayRelinksOnlyCompleteUnchangedSources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let card = root.appendingPathComponent("card")
        let moved = root.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func frames(_ folder: URL) -> [SonyExposureBracket.Frame] {
            [0, 1, 2].map { i in
                .init(url: folder.appendingPathComponent("DSC0100\(i).ARW"), shutterSeconds: i == 2 ? 0.04 : 0.01)
            }
        }
        let originals = frames(card)
        for (i, frame) in originals.enumerated() {
            try Data([UInt8(i)]).write(to: frame.url)
        }
        let selection = try RawBurstRecipe.resolve(originals, recipe: nil, reference: originals[1].url, portrait: true)
        let url = root.appendingPathComponent("local.json")
        try selection.recipe(reference: try #require(selection.index)).save(to: url)
        #expect(throws: (any Error).self) { try selection.recipe(reference: 0).save(to: url) }
        try FileManager.default.moveItem(at: card, to: moved)
        let recipe = try RawBurstRecipe.load(from: url)
        let files = frames(moved)
        let links = files.map(\.url)
        try recipe.verifyDraftSources(Array(links.reversed()))
        #expect(throws: LuttyError.self) { try recipe.verifyDraftSources(Array(links.dropLast())) }
        #expect(throws: LuttyError.self) { try recipe.verifyDraftSources(links + [url]) }
        #expect(throws: LuttyError.self) { try recipe.verifyDraftSources([links[0], links[1], links[1]]) }
        let replay = try RawBurstRecipe.resolve(files, recipe: recipe, reference: nil, portrait: nil)
        #expect(replay.index == 1 && replay.portrait)
        let edited = try RawBurstRecipe.resolve(files, recipe: recipe, reference: files[0].url, portrait: false)
        #expect(edited.index == 0 && !edited.portrait)
        #expect(throws: LuttyError.self) {
            try RawBurstRecipe.resolve(files, recipe: recipe, reference: files[2].url, portrait: nil)
        }
        try Data([9]).write(to: files[0].url)
        #expect(throws: LuttyError.self) { try recipe.verifyDraftSources(links) }
        #expect(throws: LuttyError.self) {
            try RawBurstRecipe.resolve(files, recipe: recipe, reference: nil, portrait: nil)
        }
    }

    @Test(arguments: [1, 2])
    func outerHDRReferenceKeepsMotionAndMiddleBrightness(index: Int) throws {
        let times: [Float] = [1, 0.25, 4]
        let ratios = times.map { $0 / times[index] }
        var frames = times.map { Array(repeating: RGB(repeating: 0.125 * $0), count: width * height) }
        let p = width * 5 + 8
        frames[index][p] = RGB(repeating: 0.0625 * times[index])
        frames[0][0] = RGB(repeating: .nan)
        let result = try RawBurstHDR.merge(frames, index: index, ratios: ratios, width: width, height: height)
        #expect(result.pixels[0] == RGB(repeating: 0.125))
        #expect(result.pixels[p] == RGB(repeating: 0.0625))
        #expect(result.pixels.last == RGB(repeating: 0.125))
        #expect(result.motion == 9)
    }

    @Test func nightNeedsRepeatedShortFramesAndAnUnbrokenSequence() {
        func capture(_ number: Int, _ seconds: Double) -> MediaGrouping.Item {
            var facts = MediaMetadata()
            facts.captureDate = Date(timeIntervalSinceReferenceDate: 100)
            facts.make = "SONY"
            facts.model = "ILCE-7CM2"
            facts.lens = "35mm"
            facts.pixelSize = .init(width: 64, height: 36)
            facts.iso = 800
            facts.aperture = 4
            facts.focalLength = 35
            facts.shutterSeconds = seconds
            return MediaGrouping.Item(url: URL(fileURLWithPath: "/card/DSC0\(number).ARW"), metadata: facts)
        }
        let a = capture(1001, 1 / 125), b = capture(1002, 1 / 125), c = capture(1003, 1 / 30)
        let groups = SonyExposureBracket.nightBursts(in: [c, a, b])
        #expect(groups.map { $0.map(\.url) } == [[a.url, b.url, c.url]])
        #expect(SonyExposureBracket.nightBursts(in: [b, c]).isEmpty)
        #expect(SonyExposureBracket.nightBursts(in: [a, b, capture(1004, 1 / 30)]).isEmpty)
        #expect(SonyExposureBracket.nightBursts(in: [a, b, c, capture(1004, 1 / 500)]).isEmpty)
    }

    @Test(arguments: [Float(1), Float(4)])
    func nativeCleanAndNightRefineShiftAndProtectMovement(ratio: Float) throws {
        typealias Burst = RawBurstDevelopment
        let ratios: [Float] = [1, 1, ratio]
        var frames = ratios.indices.map { i in
            frame(i, dx: i, dy: i).map { sample -> Burst.Pixel in
                let v = sample * ratios[i]
                return Burst.Pixel(Float16(min(1, v.x)), Float16(min(1, v.y)), Float16(min(1, v.z)), 1)
            }
        }
        let proof = try CleanBurst.merge(frames.map { $0.map(Burst.rgb) }, width: width, height: height,
                                         times: ratios.map { Double($0) })
        if ratio > 1 { #expect(proof.referenceIndex != 2) }
        frames[1][13 * width + 11] = Burst.Pixel(0.5, 0.2, 0.1, 1)
        if ratio > 1 {
            let decoded = frames.map { $0.map(Burst.rgb) }
            let times = ratios.map { Double($0) }
            let portrait = try CleanBurst.merge(decoded, width: width, height: height, times: times,
                                                referenceIndex: 0, portrait: true)
            #expect(portrait.referenceIndex == 0)
            #expect(portrait.pixels[9 * width + 10] == decoded[0][9 * width + 10])
            #expect(throws: LuttyError.self) {
                try CleanBurst.merge(decoded, width: width, height: height, times: times,
                                     referenceIndex: 2, portrait: true)
            }
            let protected = Burst.Plan(reference: 0, ratios: ratios, offsets: [.zero, .zero, SIMD2(1, 1)],
                                       width: width / 2, height: height / 2, portrait: true)
            let (master, _, _) = try Burst.render(frames, width: width, height: height, plan: protected, stripRows: 6)
            let samples = try BracketDecoder.Renderer().native(master, width: width, height: height)
            #expect(samples[9 * width + 10] == frames[0][9 * width + 10])
        }
        let plan = Burst.Plan(reference: 0, ratios: ratios, offsets: [.zero, .zero, SIMD2(1, 1)],
                              width: width / 2, height: height / 2)
        let (image, offsets, _) = try Burst.render(frames, width: width, height: height, plan: plan, stripRows: 6)
        #expect(offsets == [.zero, SIMD2(1, 1), SIMD2(2, 2)])
        let pixels = try BracketDecoder.Renderer().native(image, width: width, height: height)
        #expect(pixels[11 * width + 10] == frames[0][11 * width + 10])
        #expect(pixels[12 * width + 10] == frames[0][12 * width + 10])
        #expect(pixels.last == frames[0].last)
        func error(_ samples: [Burst.Pixel]) -> Float {
            var total: Float = 0
            for y in 1..<30 {
                for x in 1..<20 {
                    let noise = Float(samples[y * width + x].x) - 0.04
                    total += noise * noise
                }
            }
            return total
        }
        #expect(error(pixels) < 0.6 * error(frames[0]))
        #expect(throws: (any Error).self) {
            try Burst.render(Array(repeating: frames[0], count: 3), width: width, height: height,
                             plan: Burst.Plan(reference: 0, ratios: ratios, offsets: [.zero, .zero, .zero],
                                              width: width, height: height))
        }
    }

    @Test func coherentForegroundShiftBelowNoiseLimitKeepsReference() throws {
        let reference = Array(repeating: RGB(repeating: 0.08), count: width * height)
        var source = reference
        for y in 10...18 {
            for x in 12...20 { source[y * width + x].x += 0.016 }
        }
        source[5 * width + 5].x += 0.016
        var delta = Array(repeating: RGB.zero, count: source.count)
        var moving = Array(repeating: false, count: source.count)
        try CleanBurst.accumulate(source, reference: reference, width: width, height: height,
                                  rows: 0..<height, columns: 0..<width, limit: 0.025,
                                  delta: &delta, moving: &moving)
        #expect(moving[14 * width + 16])
        #expect(!moving[5 * width + 5])
    }

    @Test func keepsSharpReferenceAtBothPositionsOfAColourEdge() throws {
        var frames = (0..<3).map { frame($0) }
        for f in frames.indices {
            if f != 1 {
                // Soften the textured half without changing the flat shadows.
                for i in frames[f].indices where i % width > 24 {
                    frames[f][i] = frames[f][i] * 0.88 + scene(i % width - 1, i / width) * 0.12
                }
            }
            for y in 10..<22 {
                for x in 5..<17 {
                    // Equal luminance, different chroma.
                    let subject = f == 1 ? x < 11 : x >= 11
                    frames[f][y * width + x] = subject ? RGB(0.14, 0.04, 0.02) : RGB(0.02, 0.04, 0.14)
                }
            }
        }
        let result = try CleanBurst.merge(frames, width: width, height: height)
        #expect(result.referenceIndex == 1)
        let manual = try CleanBurst.merge(frames, width: width, height: height, referenceIndex: 0)
        #expect(manual.referenceIndex == 0)
        #expect(manual.pixels[12 * width + 7] == frames[0][12 * width + 7])
        #expect(result.motionPixels >= 14 * 14)
        for y in 9...22 {
            let row = (y * width + 4)...(y * width + 17)
            #expect(result.pixels[row] == frames[1][row])
        }
    }

    @Test func rejectsIncompleteUnregistrableAndUnhelpfulBursts() throws {
        let a = frame(0), b = frame(1)
        var invalid = frame(2)
        invalid[0].z = .nan
        // Tied sharpness, with noise added only inside the first frame's
        // perfectly clean shadow. A changed output would be worse here.
        let clean = a.indices.map { scene($0 % width, $0 / width) }
        var noisy = clean
        for i in noisy.indices where i % width < 20 { noisy[i] = a[i] }
        // A textured target with no quiet patches offers no evidence that
        // averaging is removing noise rather than softening detail.
        let texture = [a, b, frame(2)].map { pixels in
            pixels.enumerated().map { i, pixel in
                pixel + RGB(repeating: (i % width + i / width).isMultiple(of: 2) ? 0.4 : 0)
            }
        }
        let failures: [[[RGB]]] = [
            texture,
            [a, b], Array(repeating: a, count: 9), [a, b, []],
            [a, b, invalid], [a, b, Array(a.reversed())], [a, a, a], [clean, noisy, noisy]
        ]
        for frames in failures {
            #expect(throws: LuttyError.self) {
                _ = try CleanBurst.merge(frames, width: width, height: height)
            }
        }
    }
}
