import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.timeLimit(.minutes(2)))
struct CarouselExportTests {
    private static let stillURL = URL(fileURLWithPath: "/tmp/carousel-still.jpg")
    private static let videoURL = URL(fileURLWithPath: "/tmp/carousel-video.mp4")

    // MARK: - Fast-tier tests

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

    // MARK: - Media-tier pixel-parity & export tests

    @Test(.mediaTest) func nonDivisibleDimensionsHaveZeroLetterboxOrPillarboxInPreviewAndExport() async throws {
        // Gap 1 / Finding #2: non-divisible source dimensions must fill edge-to-edge with zero black bars.
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselBleed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let cases: [(name: String, w: Int, h: Int, preset: String, slides: Int, expectedW: Int, expectedH: Int)] = [
            ("192x90-portrait3", 192, 90, "instagram-portrait", 3, 1080, 1440),
            ("193x89-feed3", 193, 89, "instagram-feed", 3, 1080, 1350),
            ("300x200-portrait3", 300, 200, "instagram-portrait", 3, 1080, 1440),
        ]
        let engine = GradeEngine()
        for item in cases {
            let sourceURL = scratch.appending(path: "\(item.name).png")
            // Solid bright teal so any black letterbox/pillarbox border pixel is immediately caught.
            try writeSolidPNG(to: sourceURL, width: item.w, height: item.h, rgb: (60, 180, 210))
            let ciSource = try engine.openStill(sourceURL, lensCorrection: false)

            let outDir = scratch.appending(path: item.name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let dests = (1...item.slides).map { outDir.appending(path: String(format: "%02d_bleed.jpg", $0)) }
            let settings = ["carouselSlides": String(item.slides), "carouselAlign": "0"]

            let plan = try await ProductionExport.plan(
                source: sourceURL, grade: Grade(), destination: dests[0],
                preset: item.preset, aspect: "keep", settings: settings
            )
            // Preview check via ViewerRenderFrame at delivery bounds.
            let deliveryBounds = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
            let viewerFrame = ViewerRenderFrame(
                source: ciSource, grade: Grade(), time: nil, bounds: deliveryBounds,
                zoom: 1, pan: .zero, usesLanczos: true, exportPlan: plan, pictureAnchor: .center
            )
            let previewCG = try #require(engine.context.createCGImage(
                viewerFrame.image(using: engine), from: deliveryBounds, format: .RGBA8, colorSpace: GradeEngine.sRGB
            ))
            try expectNonBlackBorders(previewCG, label: "preview \(item.name)")

            // Exported JPEG check on every tile.
            _ = try await ProductionExport.runCarouselSplitVerified(
                source: sourceURL, grade: Grade(), destinations: dests,
                preset: item.preset, aspect: "keep", includeLocation: false, settings: settings
            )
            for (idx, url) in dests.enumerated() {
                let cg = try loadCGImage(at: url)
                #expect(cg.width == item.expectedW && cg.height == item.expectedH)
                try expectNonBlackBorders(cg, label: "export \(item.name) slide \(idx + 1)")
            }
        }
    }

    @Test(.mediaTest) func renderedAlignmentPixelsAndUserCropRotationWithAspectSet() async throws {
        // Gap 2 / Finding #3: color-coded horizontal and vertical overflow alignment pixel checks at -1, 0, +1.
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselAlign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Horizontal overflow: 200×60 (aspect 3.33 > 2-slide 4:5 = 1.6). Left half red, right half blue.
        let horizURL = scratch.appending(path: "horiz.png")
        try writeSplitColorPNG(to: horizURL, width: 200, height: 60, verticalSplit: false,
                               firstRGB: (220, 40, 40), secondRGB: (40, 80, 220))
        for (align, expectSlide1Red, expectSlide2Red) in [(-1.0, true, true), (0.0, true, false), (1.0, false, false)] {
            let dir = scratch.appending(path: "horiz-\(Int(align))", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dests = (1...2).map { dir.appending(path: "0\($0).jpg") }
            _ = try await ProductionExport.runCarouselSplitVerified(
                source: horizURL, grade: Grade(), destinations: dests,
                preset: "instagram-feed", aspect: "keep", includeLocation: false,
                settings: ["carouselSlides": "2", "carouselAlign": String(align)]
            )
            let c1 = try centerRGB(of: loadCGImage(at: dests[0]))
            let c2 = try centerRGB(of: loadCGImage(at: dests[1]))
            if expectSlide1Red {
                #expect(c1.r > 160 && c1.b < 90, "horiz align \(align) slide 1 expected red, got \(c1)")
            } else {
                #expect(c1.b > 160 && c1.r < 90, "horiz align \(align) slide 1 expected blue, got \(c1)")
            }
            if expectSlide2Red {
                #expect(c2.r > 160 && c2.b < 90, "horiz align \(align) slide 2 expected red, got \(c2)")
            } else {
                #expect(c2.b > 160 && c2.r < 90, "horiz align \(align) slide 2 expected blue, got \(c2)")
            }
        }

        // Vertical overflow: 120×200 (aspect 0.6 < 2-slide 4:5 = 1.6).
        // Top half (CI y >= H/2) yellow (230, 210, 40), bottom half (CI y < H/2) green (40, 200, 60).
        let vertURL = scratch.appending(path: "vert.png")
        try writeSplitColorPNG(to: vertURL, width: 120, height: 200, verticalSplit: true,
                               firstRGB: (230, 210, 40), secondRGB: (40, 200, 60))
        // align = -1 selects bottom (green); align = +1 selects top (yellow).
        for (align, expectYellow) in [(-1.0, false), (1.0, true)] {
            let dir = scratch.appending(path: "vert-\(Int(align))", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dests = (1...2).map { dir.appending(path: "0\($0).jpg") }
            _ = try await ProductionExport.runCarouselSplitVerified(
                source: vertURL, grade: Grade(), destinations: dests,
                preset: "instagram-feed", aspect: "keep", includeLocation: false,
                settings: ["carouselSlides": "2", "carouselAlign": String(align)]
            )
            let c1 = try centerRGB(of: loadCGImage(at: dests[0]))
            if expectYellow {
                #expect(c1.r > 170 && c1.g > 160 && c1.b < 90, "vert align \(align) expected yellow, got \(c1)")
            } else {
                #expect(c1.g > 150 && c1.r < 90 && c1.b < 100, "vert align \(align) expected green, got \(c1)")
            }
        }

        // Gap 3 (media): user cropRectangle + 90° quarter-turn rotation + aspect == "set".
        // Take the vertical image (top yellow, bottom green), rotate 90° clockwise so yellow is on the right
        // and green is on the left, crop to the right half (yellow only), and split with aspect == "set".
        var cropRotGrade = Grade()
        cropRotGrade.geometry.quarterTurns = 1
        cropRotGrade.cropRectangle = CGRect(x: 0.55, y: 0.1, width: 0.4, height: 0.8)
        let rotDir = scratch.appending(path: "rot-crop-set", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rotDir, withIntermediateDirectories: true)
        let rotDests = (1...2).map { rotDir.appending(path: "0\($0).jpg") }
        _ = try await ProductionExport.runCarouselSplitVerified(
            source: vertURL, grade: cropRotGrade, destinations: rotDests,
            preset: "instagram-feed", aspect: "set", includeLocation: false,
            settings: ["carouselSlides": "2", "carouselAlign": "0"]
        )
        for url in rotDests {
            let cg = try loadCGImage(at: url)
            #expect(cg.width == 1080 && cg.height == 1350)
            let c = try centerRGB(of: cg)
            #expect(c.r > 170 && c.g > 160 && c.b < 90, "rotated cropped slide expected yellow, got \(c)")
        }
    }

    @Test(.mediaTest) func splitTargetBytesRetryRollbackAndRunVerifiedRejection() async throws {
        // Gap 4 / Findings #5, #8, #10, #16:
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselBudget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // High-frequency deterministic pattern so JPEG size drops substantially between q=0.85 and q=0.35.
        let noisyURL = scratch.appending(path: "noisy.png")
        try writePatternPNG(to: noisyURL, width: 320, height: 150)

        // Finding #8: single-file runVerified must reject carouselSlides.
        let rejectedDest = scratch.appending(path: "single-rejected.jpg")
        await #expect(throws: LuttyError.self) {
            _ = try await ProductionExport.runVerified(
                source: noisyURL, grade: Grade(), destination: rejectedDest,
                preset: "instagram-feed", aspect: "keep", includeLocation: false,
                settings: ["carouselSlides": "2"]
            )
        }
        #expect(!FileManager.default.fileExists(atPath: rejectedDest.path))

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

    private func writeSolidPNG(to url: URL, width: Int, height: Int, rgb: (UInt8, UInt8, UInt8)) throws {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for idx in 0..<(width * height) {
            data[idx * 4] = rgb.0
            data[idx * 4 + 1] = rgb.1
            data[idx * 4 + 2] = rgb.2
            data[idx * 4 + 3] = 255
        }
        try writeRGBA8PNG(bytes: data, width: width, height: height, to: url)
    }

    private func writeRGBA8PNG(bytes: [UInt8], width: Int, height: Int, to url: URL) throws {
        let cfData = Data(bytes) as CFData
        let provider = try #require(CGDataProvider(data: cfData))
        let cg = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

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

    private func writeSplitColorPNG(to url: URL, width: Int, height: Int, verticalSplit: Bool,
                                    firstRGB: (UInt8, UInt8, UInt8), secondRGB: (UInt8, UInt8, UInt8)) throws {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isFirst = verticalSplit ? (y < height / 2) : (x < width / 2)
                let rgb = isFirst ? firstRGB : secondRGB
                let i = (y * width + x) * 4
                data[i] = rgb.0
                data[i + 1] = rgb.1
                data[i + 2] = rgb.2
                data[i + 3] = 255
            }
        }
        try writeRGBA8PNG(bytes: data, width: width, height: height, to: url)
    }

    private func writePatternPNG(to url: URL, width: Int, height: Int) throws {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let h1 = (x &* 73856093) ^ (y &* 19349663)
                let h2 = (x &* 83492791) ^ (y &* 2971215073)
                let i = (y * width + x) * 4
                data[i] = UInt8(truncatingIfNeeded: (h1 ^ (h1 >> 8)) & 0xFF)
                data[i + 1] = UInt8(truncatingIfNeeded: (h2 ^ (h2 >> 11)) & 0xFF)
                data[i + 2] = UInt8(truncatingIfNeeded: ((h1 &+ h2) >> 4) & 0xFF)
                data[i + 3] = 255
            }
        }
        try writeRGBA8PNG(bytes: data, width: width, height: height, to: url)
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
