import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(2)))
struct CarouselExportTests {
    @Test(.fastTest) func exportNamesNumberedAndDirectoryAllocationAreCollisionSafe() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselNames-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        #expect(ExportNames.numberedPrefix(index: 1, total: 5) == "01_")
        #expect(ExportNames.numberedPrefix(index: 20, total: 20) == "20_")
        #expect(ExportNames.numberedPrefix(index: 1, total: 100) == "001_")
        #expect(ExportNames.numberedPrefix(index: 99, total: 120) == "099_")

        // Create an existing 01_shot.jpg on disk to verify collision avoidance.
        let existing = scratch.appending(path: "01_shot.jpg")
        try Data("x".utf8).write(to: existing)

        var names = ExportNames()
        let first = names.allocateNumbered(in: scratch, index: 1, total: 20, stem: "shot", ext: "jpg")
        let second = names.allocateNumbered(in: scratch, index: 2, total: 20, stem: "shot", ext: "jpg")
        let dupSecond = names.allocateNumbered(in: scratch, index: 2, total: 20, stem: "shot", ext: "jpg")
        #expect(first.lastPathComponent == "01_shot-1.jpg")
        #expect(second.lastPathComponent == "02_shot.jpg")
        #expect(dupSecond.lastPathComponent == "02_shot-1.jpg")

        // Directory collision safety against disk and in-memory reservation.
        let baseDir = scratch.appending(path: "carousel", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let dir1 = names.allocateDirectory(baseDir)
        let dir2 = names.allocateDirectory(baseDir)
        #expect(dir1.lastPathComponent == "carousel-1")
        #expect(dir2.lastPathComponent == "carousel-2")
    }

    /// A picture of two colours split into slides. Each slide's centre must be the colour named for it.
    struct Split: Sendable, CustomTestStringConvertible {
        enum Colour: Sendable { case red, blue, yellow, green, teal }

        let name: String
        let size: (width: Int, height: Int)
        /// Left and right halves, or top and bottom ones when `stacked`.
        let halves: (Colour, Colour)
        var stacked = false
        var preset = "instagram-feed"
        var align = 0
        var aspect = "keep"
        /// Turned a quarter clockwise, then cropped to this.
        var turnedCrop: CGRect?
        let slides: [Colour]

        var testDescription: String { name }

        static let wide = (width: 200, height: 60), tall = (width: 120, height: 200)
        static let all = [
            Split(name: "wide, aligned left", size: wide, halves: (.red, .blue), align: -1, slides: [.red, .red]),
            Split(name: "wide, centred", size: wide, halves: (.red, .blue), slides: [.red, .blue]),
            Split(name: "wide, aligned right", size: wide, halves: (.red, .blue), align: 1, slides: [.blue, .blue]),
            Split(name: "tall, aligned to the bottom", size: tall, halves: (.yellow, .green), stacked: true, align: -1,
                  slides: [.green, .green]),
            Split(name: "tall, aligned to the top", size: tall, halves: (.yellow, .green), stacked: true, align: 1,
                  slides: [.yellow, .yellow]),
            // The turn puts yellow on the right, and the crop keeps only that side.
            Split(name: "turned and cropped", size: tall, halves: (.yellow, .green), stacked: true, aspect: "set",
                  turnedCrop: CGRect(x: 0.55, y: 0.1, width: 0.4, height: 0.8), slides: [.yellow, .yellow]),
            // Sizes that don't divide evenly into slides once left dark lines at the edges.
            Split(name: "192 by 90 in three", size: (192, 90), halves: (.teal, .teal), preset: "instagram-portrait",
                  slides: [.teal, .teal, .teal]),
            Split(name: "193 by 89 in three", size: (193, 89), halves: (.teal, .teal), slides: [.teal, .teal, .teal]),
            Split(name: "300 by 200 in three", size: (300, 200), halves: (.teal, .teal), preset: "instagram-portrait",
                  slides: [.teal, .teal, .teal]),
        ]
    }

    @Test(.mediaTest, arguments: Split.all)
    func slidesFollowTheChosenCropAndFillTheirFrames(_ split: Split) async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "carousel-align") { scratch in
            func rgb(_ colour: Split.Colour) -> (UInt8, UInt8, UInt8) {
                switch colour {
                case .red: (220, 40, 40)
                case .blue: (40, 80, 220)
                case .yellow: (230, 210, 40)
                case .green: (40, 200, 60)
                case .teal: (60, 180, 210)
                }
            }
            let source = scratch.appending(path: "source.png")
            let (width, height) = split.size
            try writePicture(makePicture(width: width, height: height) { x, y in
                rgb((split.stacked ? y < height / 2 : x < width / 2) ? split.halves.0 : split.halves.1)
            }, to: source)
            var grade = Grade()
            if let crop = split.turnedCrop {
                grade.geometry.quarterTurns = 1
                grade.cropRectangle = crop
            }
            let settings = ["carouselSlides": String(split.slides.count), "carouselAlign": String(split.align)]
            let destinations = split.slides.indices.map { scratch.appending(path: "0\($0 + 1).jpg") }

            // The viewer at the size of the finished strip.
            let engine = GradeEngine()
            let plan = try await ProductionExport.plan(source: source, grade: grade, destination: destinations[0],
                                                       preset: split.preset, aspect: split.aspect, settings: settings)
            let bounds = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
            let viewer = ViewerRenderFrame(source: try engine.openStill(source, lensCorrection: false), grade: grade, time: nil,
                                           bounds: bounds, zoom: 1, pan: .zero, usesLanczos: true, exportPlan: plan,
                                           pictureAnchor: .center)
            try expectNonBlackBorders(#require(engine.context.createCGImage(
                viewer.image(using: engine), from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)), label: "viewer")

            _ = try await ProductionExport.runCarouselSplitVerified(
                source: source, grade: grade, destinations: destinations, preset: split.preset, aspect: split.aspect,
                includeLocation: false, settings: settings)
            for (index, url) in destinations.enumerated() {
                let slide = try loadCGImage(at: url)
                #expect(slide.width == 1080 && slide.height == (split.preset == "instagram-feed" ? 1350 : 1440))
                try expectNonBlackBorders(slide, label: "slide \(index + 1)")
                let centre = try centerRGB(of: slide), expected = rgb(split.slides[index])
                let difference = max(abs(Int(centre.r) - Int(expected.0)), abs(Int(centre.g) - Int(expected.1)),
                                     abs(Int(centre.b) - Int(expected.2)))
                #expect(difference < 45, "slide \(index + 1) is \(centre), not \(split.slides[index])")
            }
        }
    }

    @Test(.mediaTest) func splitTargetBytesRetryRollbackAndRunVerifiedRejection() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselBudget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // High-frequency deterministic pattern so JPEG size drops substantially between q=0.85 and q=0.35.
        let noisyURL = scratch.appending(path: "noisy.png")
        try writePicture(makePicture(width: 320, height: 150) { x, y in
            let h1 = (x &* 73856093) ^ (y &* 19349663)
            let h2 = (x &* 83492791) ^ (y &* 2971215073)
            return (UInt8(truncatingIfNeeded: h1 ^ (h1 >> 8)), UInt8(truncatingIfNeeded: h2 ^ (h2 >> 11)),
                    UInt8(truncatingIfNeeded: (h1 &+ h2) >> 4))
        }, to: noisyURL)

        // A single-file export must reject a split.
        let rejectedDest = scratch.appending(path: "single-rejected.jpg")
        await #expect(throws: LuttyError.self) {
            _ = try await ProductionExport.runVerified(
                source: noisyURL, grade: Grade(), destination: rejectedDest,
                preset: "instagram-feed", aspect: "keep", includeLocation: false,
                settings: ["carouselSlides": "2"]
            )
        }
        #expect(!FileManager.default.fileExists(atPath: rejectedDest.path))

        // A photo moved away before its turn is named as the reason, not its crop.
        for slides in [1, 2] {
            let missing = await #expect(throws: LuttyError.self) {
                let gone = scratch.appending(path: "gone.jpg")
                if slides == 1 {
                    _ = try await ProductionExport.runVerified(
                        source: gone, grade: Grade(), destination: rejectedDest, preset: "instagram-feed", aspect: "keep",
                        includeLocation: false, settings: [:])
                } else {
                    _ = try await ProductionExport.runCarouselSplitVerified(
                        source: gone, grade: Grade(), destinations: [rejectedDest, scratch.appending(path: "02.jpg")],
                        preset: "instagram-feed", aspect: "keep", includeLocation: false, settings: ["carouselSlides": "2"])
                }
            }
            #expect(missing?.localizedDescription == "The original file is missing.")
        }

        // Baseline run at default q=0.85 to measure natural per-slide byte size.
        let baseDir = scratch.appending(path: "base", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let baseDests = (1...2).map { baseDir.appending(path: "0\($0).jpg") }
        let basePublished = try await ProductionExport.runCarouselSplitVerified(
            source: noisyURL, grade: Grade(), destinations: baseDests,
            preset: "instagram-feed", aspect: "keep", includeLocation: false,
            settings: ["carouselSlides": "2"]
        )
        let maxBaseBytes = try #require(basePublished.slides.map(\.bytes).max())

        // Tight targetBytes (~65% of baseline) forces .retrying while staying achievable >= 0.35 quality.
        let tightTarget = max(60_000, Int64(Double(maxBaseBytes) * 0.65))
        let tightDir = scratch.appending(path: "tight", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tightDir, withIntermediateDirectories: true)
        let tightDests = (1...2).map { tightDir.appending(path: "0\($0).jpg") }
        actor RetryCounter {
            var retries = 0
            func increment() { retries += 1 }
        }
        let counter = RetryCounter()
        let tightPublished = try await ProductionExport.runCarouselSplitVerified(
            source: noisyURL, grade: Grade(), destinations: tightDests,
            preset: "instagram-feed", aspect: "keep", includeLocation: false,
            settings: ["carouselSlides": "2", "targetBytes": String(tightTarget)]
        ) { progress in
            if case .retrying = progress { await counter.increment() }
        }
        let retryCount = await counter.retries
        #expect(retryCount >= 1, "Expected .retrying callback to fire for tight targetBytes")
        #expect(!tightPublished.warnings.contains("The image may be resized to fit the target."))
        for (slide, url) in zip(tightPublished.slides, tightDests) {
            let cg = try loadCGImage(at: url)
            #expect(cg.width == 1080 && cg.height == 1350)
            #expect(slide.bytes <= tightTarget)
        }

        // Impossible targetBytes (4096) fails cleanly with zero leftover files in destination directory.
        let impossibleDir = scratch.appending(path: "impossible", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: impossibleDir, withIntermediateDirectories: true)
        let impossibleDests = (1...2).map { impossibleDir.appending(path: "0\($0).jpg") }
        await #expect(throws: LuttyError.self) {
            _ = try await ProductionExport.runCarouselSplitVerified(
                source: noisyURL, grade: Grade(), destinations: impossibleDests,
                preset: "instagram-feed", aspect: "keep", includeLocation: false,
                settings: ["carouselSlides": "2", "targetBytes": "4096"]
            )
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: impossibleDir.path)
        #expect(leftovers.isEmpty, "Impossible targetBytes left files behind: \(leftovers)")

        // Partial-publish rollback: stage cleanly, create a conflicting file at slide 2, then call
        // publishCarouselSplit; slide 1 must be rolled back (unlinked) while slide 2's pre-existing file stays intact.
        let rollbackDir = scratch.appending(path: "rollback", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rollbackDir, withIntermediateDirectories: true)
        let rollbackDests = (1...2).map { rollbackDir.appending(path: "0\($0).jpg") }
        let staging = try ExportStaging(beside: rollbackDests[0])
        defer { staging.finish() }
        let staged = try await ProductionExport.stageCarouselSplit(
            source: noisyURL, grade: Grade(), destinations: rollbackDests, in: staging,
            preset: "instagram-feed", aspect: "keep", includeLocation: false,
            settings: ["carouselSlides": "2"]
        )
        let sentinel = Data("do-not-overwrite".utf8)
        try sentinel.write(to: rollbackDests[1])
        #expect(throws: Error.self) {
            _ = try ProductionExport.publishCarouselSplit(staged: staged, to: rollbackDests)
        }
        #expect(!FileManager.default.fileExists(atPath: rollbackDests[0].path), "Slide 1 was not rolled back")
        #expect(try Data(contentsOf: rollbackDests[1]) == sentinel, "Pre-existing slide 2 file was altered")
    }

    // MARK: - Helpers

    private func loadCGImage(at url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private func centerRGB(of image: CGImage) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let bytes = try rgbaBytes(of: image)
        let x = image.width / 2
        let y = image.height / 2
        let idx = (y * image.width + x) * 4
        return (bytes[idx], bytes[idx + 1], bytes[idx + 2])
    }

    private func expectNonBlackBorders(_ image: CGImage, label: String) throws {
        let bytes = try rgbaBytes(of: image)
        let w = image.width
        let h = image.height
        let samplePoints: [(String, Int, Int)] = [
            ("left-mid", 0, h / 2),
            ("right-mid", w - 1, h / 2),
            ("top-mid", w / 2, 0),
            ("bottom-mid", w / 2, h - 1),
            ("top-left", 0, 0),
            ("bottom-right", w - 1, h - 1),
        ]
        for (edge, x, y) in samplePoints {
            let idx = (y * w + x) * 4
            let sum = Int(bytes[idx]) + Int(bytes[idx + 1]) + Int(bytes[idx + 2])
            #expect(sum > 100, "\(label) had dark border at \(edge) (\(x),\(y)): rgb=(\(bytes[idx]),\(bytes[idx + 1]),\(bytes[idx + 2]))")
        }
    }
}
