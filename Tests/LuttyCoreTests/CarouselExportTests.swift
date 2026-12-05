import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.timeLimit(.minutes(2)))
struct CarouselExportTests {
    private static let stillURL = URL(fileURLWithPath: "/tmp/carousel-still.jpg")
    private static let videoURL = URL(fileURLWithPath: "/tmp/carousel-video.mp4")

    // MARK: - Fast-tier tests

    @Test(.fastTest) func splitPlanGeometryAcrossSlideCountsInputsAndAlignments() throws {
        let inputs: [(label: String, size: CGSize)] = [
            ("wide-3x1", CGSize(width: 6000, height: 2000)),
            ("standard-3x2", CGSize(width: 4500, height: 3000)),
            ("square-1x1", CGSize(width: 3000, height: 3000)),
            ("tall-4x5", CGSize(width: 2400, height: 3000)),
        ]
        let frames: [(width: Int, height: Int)] = [
            (1080, 1350),
            (1080, 1440),
        ]

        for frame in frames {
            for slides in CarouselSplitPlan.slideRange {
                for input in inputs {
                    let center = try CarouselSplitPlan.resolve(
                        croppedSize: input.size,
                        slideCount: slides,
                        slideWidth: frame.width,
                        slideHeight: frame.height,
                        alignment: 0
                    )
                    #expect(center.slideCount == slides)
                    #expect(center.slideWidth == frame.width)
                    #expect(center.slideHeight == frame.height)
                    #expect(center.stripWidth == slides * frame.width)
                    #expect(center.stripHeight == frame.height)
                    #expect(center.tileRects.count == slides)

                    // Contiguous, gap-free, non-overlapping tiles covering 0..<stripWidth.
                    for i in 0..<slides {
                        let rect = center.tileRects[i]
                        #expect(rect == CGRect(x: i * frame.width, y: 0, width: frame.width, height: frame.height))
                        if i > 0 {
                            #expect(center.tileRects[i - 1].maxX == rect.minX)
                        }
                    }
                    #expect(center.tileRects.first?.minX == 0)
                    #expect(center.tileRects.last?.maxX == CGFloat(center.stripWidth))

                    // Normalized strip rect sits inside [0, 1]^2.
                    #expect(center.normalizedStripRect.minX >= -1e-9)
                    #expect(center.normalizedStripRect.minY >= -1e-9)
                    #expect(center.normalizedStripRect.maxX <= 1 + 1e-9)
                    #expect(center.normalizedStripRect.maxY <= 1 + 1e-9)

                    // Strip aspect matches (slides * width) / height.
                    let expectedAspect = Double(slides * frame.width) / Double(frame.height)
                    let actualAspect = Double(center.stripRect.width / center.stripRect.height)
                    #expect(abs(actualAspect - expectedAspect) < 1e-5)

                    // Alignment bounds (-1, 0, +1) along overflow axis.
                    let neg = try CarouselSplitPlan.resolve(
                        croppedSize: input.size,
                        slideCount: slides,
                        slideWidth: frame.width,
                        slideHeight: frame.height,
                        alignment: -1
                    )
                    let pos = try CarouselSplitPlan.resolve(
                        croppedSize: input.size,
                        slideCount: slides,
                        slideWidth: frame.width,
                        slideHeight: frame.height,
                        alignment: 1
                    )
                    switch center.overflowAxis {
                    case .horizontal:
                        #expect(abs(neg.stripRect.minX) < 1e-6)
                        #expect(abs(pos.stripRect.maxX - input.size.width) < 1e-5)
                        #expect(center.stripRect.minX > neg.stripRect.minX)
                        #expect(pos.stripRect.minX > center.stripRect.minX)
                    case .vertical:
                        #expect(abs(neg.stripRect.minY) < 1e-6)
                        #expect(abs(pos.stripRect.maxY - input.size.height) < 1e-5)
                        #expect(center.stripRect.minY > neg.stripRect.minY)
                        #expect(pos.stripRect.minY > center.stripRect.minY)
                    case .none:
                        #expect(abs(neg.stripRect.minX) < 1e-6 && abs(neg.stripRect.minY) < 1e-6)
                        #expect(abs(pos.stripRect.minX) < 1e-6 && abs(pos.stripRect.minY) < 1e-6)
                    }
                }
            }
        }
    }

    @Test(.fastTest) func recommendedSlideCountMatchesAspectRatios() {
        // 3:2 (1.5) on 4:5 (0.8 per slide -> 2 slides = 1.6) => 2
        #expect(CarouselSplitPlan.recommendedSlideCount(for: CGSize(width: 3000, height: 2000), slideWidth: 1080, slideHeight: 1350) == 2)
        // 2.4:1 on 4:5 (3 slides = 2.4) => 3
        #expect(CarouselSplitPlan.recommendedSlideCount(for: CGSize(width: 2400, height: 1000), slideWidth: 1080, slideHeight: 1350) == 3)
        // 3:1 on 3:4 (0.75 per slide -> 4 slides = 3.0) => 4
        #expect(CarouselSplitPlan.recommendedSlideCount(for: CGSize(width: 3000, height: 1000), slideWidth: 1080, slideHeight: 1440) == 4)
        // Ultra-wide 6:1 clamps to 5
        #expect(CarouselSplitPlan.recommendedSlideCount(for: CGSize(width: 6000, height: 1000), slideWidth: 1080, slideHeight: 1350) == 5)
    }

    @Test(.fastTest) func upscalingWarningThresholdAndValidationRejections() throws {
        // 3 slides of 1080 = 3240 px; 85% = 2754 px.
        let clean = try CarouselSplitPlan.resolve(
            croppedSize: CGSize(width: 2760, height: 1200),
            slideCount: 3,
            slideWidth: 1080,
            slideHeight: 1350
        )
        #expect(clean.warnings.isEmpty)

        let lowRes = try CarouselSplitPlan.resolve(
            croppedSize: CGSize(width: 2400, height: 1000),
            slideCount: 3,
            slideWidth: 1080,
            slideHeight: 1350
        )
        #expect(lowRes.warnings.count == 1)
        #expect(lowRes.warnings[0].contains("2400"))

        // Invalid slide counts and alignments throw.
        for badSlides in [0, 1, 6, -2] {
            #expect(throws: LuttyError.self) {
                _ = try CarouselSplitPlan.resolve(
                    croppedSize: CGSize(width: 3000, height: 1500),
                    slideCount: badSlides,
                    slideWidth: 1080,
                    slideHeight: 1350
                )
            }
        }
        for badAlign in [-1.1, 1.01, Double.nan, Double.infinity] {
            #expect(throws: LuttyError.self) {
                _ = try CarouselSplitPlan.resolve(
                    croppedSize: CGSize(width: 3000, height: 1500),
                    slideCount: 2,
                    slideWidth: 1080,
                    slideHeight: 1350,
                    alignment: badAlign
                )
            }
        }

        // Video + carouselSlides rejected in ProductionExport.Configuration.
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.videoURL,
                preset: "instagram-feed",
                settings: ["carouselSlides": "3"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.stillURL,
                preset: "instagram-feed",
                settings: ["carouselSlides": "6"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.stillURL,
                preset: "instagram-portrait",
                settings: ["carouselSlides": "2", "carouselAlign": "1.5"]
            )
        }
    }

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

    @Test(.fastTest) func carouselBatchPlanGuidanceFramesFillAndSkipping() {
        let dir = URL(fileURLWithPath: "/tmp/carousel-batch-test", isDirectory: true)
        let stillA = URL(fileURLWithPath: "/tmp/a.jpg")
        let stillB = URL(fileURLWithPath: "/tmp/b.png")
        let clipC = URL(fileURLWithPath: "/tmp/c.mp4")

        // 1 item triggers carousel-too-few warning.
        let single = CarouselBatchPlan.resolve(
            sources: [stillA],
            directory: dir,
            options: CarouselBatchOptions(frame: .feed4x5, aspect: "keep", fill: .matte, matteWidth: 0.06, matteColor: "ffffff")
        )
        #expect(single.slides.count == 1)
        #expect(single.preflight.contains { $0.code == "carousel-too-few" && $0.severity == .warning })
        #expect(single.slides[0].destination.lastPathComponent == "01_a.jpg")
        #expect(single.slides[0].settings["fill"] == "matte")
        #expect(single.slides[0].settings["matteWidth"] == "0.060")
        #expect(single.slides[0].settings["matteColor"] == "ffffff")

        // 24 items triggers carousel-too-many warning and exports all 24.
        let manySources = (1...24).map { URL(fileURLWithPath: "/tmp/photo-\($0).jpg") }
        let tooMany = CarouselBatchPlan.resolve(sources: manySources, directory: dir, options: CarouselBatchOptions())
        #expect(tooMany.slides.count == 24)
        #expect(tooMany.preflight.contains { $0.code == "carousel-too-many" && $0.severity == .warning })
        #expect(tooMany.slides.first?.destination.lastPathComponent == "01_photo-1.jpg")
        #expect(tooMany.slides.last?.destination.lastPathComponent == "24_photo-24.jpg")

        // 3:4 Portrait skips video cleanly.
        let portrait = CarouselBatchPlan.resolve(
            sources: [stillA, clipC, stillB],
            directory: dir,
            options: CarouselBatchOptions(frame: .portrait3x4, fill: .blur)
        )
        #expect(portrait.slides.count == 2)
        #expect(portrait.skipped.count == 1)
        #expect(portrait.skipped[0].source == clipC)
        #expect(portrait.slides[0].preset == "instagram-portrait")
        #expect(portrait.slides[0].settings["fill"] == "blur")
        #expect(portrait.slides[1].destination.lastPathComponent == "02_b.jpg")

        // 1:1 Square forwards custom 1080×1080 settings for still and video, and supports numberPrefix = false.
        let square = CarouselBatchPlan.resolve(
            sources: [stillA, clipC],
            directory: dir,
            options: CarouselBatchOptions(frame: .square1x1, aspect: "keep", fill: .color, fillColor: "112233", numberPrefix: false)
        )
        #expect(square.slides.count == 2)
        #expect(square.skipped.isEmpty)
        #expect(square.slides[0].preset == "custom")
        #expect(square.slides[0].settings["aspect"] == "1:1")
        #expect(square.slides[0].settings["longEdge"] == "1080")
        #expect(square.slides[0].settings["fillColor"] == "112233")
        #expect(square.slides[0].destination.lastPathComponent == "a.jpg")
        #expect(square.slides[1].destination.lastPathComponent == "c.mp4")
        #expect(square.slides[1].settings["codec"] == "h264")

        // 1:1 Square + autoFit8MB translates to targetBytes without leaking autoFit8MB into custom validation,
        // and enforces 1:1 / 1080 invariants even if extraSettings tries to override aspect/longEdge/autoFit8MB.
        let squareAutoFit = CarouselBatchPlan.resolve(
            sources: [stillA, clipC],
            directory: dir,
            options: CarouselBatchOptions(frame: .square1x1, aspect: "keep", fill: .matte, autoFit8MB: true),
            extraSettings: ["aspect": "16:9", "longEdge": "4000", "autoFit8MB": "on", "fill": "color"]
        )
        #expect(squareAutoFit.slides.count == 2)
        #expect(squareAutoFit.skipped.isEmpty)
        #expect(squareAutoFit.slides[0].settings["aspect"] == "1:1")
        #expect(squareAutoFit.slides[0].settings["longEdge"] == "1080")
        #expect(squareAutoFit.slides[0].settings["fill"] == "matte")
        #expect(squareAutoFit.slides[0].settings["autoFit8MB"] == nil)
        #expect(squareAutoFit.slides[0].settings["targetBytes"] == String(InstagramPreflight.stillAutoFitTargetBytes))
        #expect(squareAutoFit.slides[1].settings["targetBytes"] == nil)
    }

    @Test(.fastTest) func alignmentPlusOneULPClampingAndCropGeometryWithAspectSet() throws {
        // Finding #3: IEEE-754 overshoot at alignment == +1 must still satisfy CropGeometry.isValid (zero tolerance).
        let trickyCases: [(size: CGSize, crop: CGRect?)] = [
            (CGSize(width: 4032, height: 3024), nil),
            (CGSize(width: 4032, height: 3024), CGRect(x: 0.05, y: 0.1, width: 0.87, height: 0.77)),
            (CGSize(width: 100, height: 2323), nil),
            (CGSize(width: 193, height: 89), CGRect(x: 0.03, y: 0.07, width: 0.91, height: 0.83)),
        ]
        for preset in ["instagram-feed", "instagram-portrait"] {
            for slides in CarouselSplitPlan.slideRange {
                for entry in trickyCases {
                    var grade = Grade()
                    grade.cropRectangle = entry.crop
                    let config = try ProductionExport.Configuration(
                        source: Self.stillURL,
                        preset: preset,
                        settings: ["carouselSlides": String(slides), "carouselAlign": "1"]
                    )
                    let plan = try config.resolve(
                        bounds: CGRect(origin: .zero, size: entry.size),
                        grade: grade,
                        aspect: "keep",
                        ext: "jpg"
                    )
                    let split = try #require(plan.carouselSplit)
                    #expect(CropGeometry.isValid(split.normalizedStripRect))
                    #expect(CropGeometry.isValid(plan.normalizedCrop))
                    #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(split.normalizedStripRect))
                    #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(plan.normalizedCrop))
                }
            }
        }

        // Gap 3 (fast): user cropRectangle + PictureGeometry (90° rotation + straighten) + aspect == "set"
        // honours the user's crop & rotated canvas rather than trimming to single-slide aspect.
        var rotatedGrade = Grade()
        rotatedGrade.geometry.quarterTurns = 1
        rotatedGrade.geometry.straighten = 3.5
        rotatedGrade.cropRectangle = CGRect(x: 0.1, y: 0.15, width: 0.8, height: 0.6)
        let config = try ProductionExport.Configuration(
            source: Self.stillURL,
            preset: "instagram-feed",
            settings: ["carouselSlides": "2", "carouselAlign": "0"]
        )
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 2400)
        let planSet = try config.resolve(bounds: bounds, grade: rotatedGrade, aspect: "set", ext: "jpg")
        let planKeep = try config.resolve(bounds: bounds, grade: rotatedGrade, aspect: "keep", ext: "jpg")
        #expect(planSet.width == 2160 && planSet.height == 1350)
        #expect(planSet.carouselSplit == planKeep.carouselSplit)
        #expect(planSet.crop == planKeep.crop)
        #expect(CropGeometry.isValid(planSet.normalizedCrop))
        // User crop is nested inside the rotated canvas (2400 wide × 1200 tall before straighten).
        let userBounds = rotatedGrade.cropBounds(in: bounds)
        #expect(planSet.crop.minX >= userBounds.minX - 1e-4)
        #expect(planSet.crop.maxX <= userBounds.maxX + 1e-4)
        #expect(planSet.crop.minY >= userBounds.minY - 1e-4)
        #expect(planSet.crop.maxY <= userBounds.maxY + 1e-4)
    }

    @Test(.fastTest) func tightTargetBytesSplitPlanSuppressesResizeWarning() throws {
        // Finding #10: split strips never resize away from (stripWidth, stripHeight), so no resize warning.
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttySplitTightPlan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sourceURL = scratch.appending(path: "source.png")
        try writeGradientPNG(to: sourceURL, width: 192, height: 80)

        let config = try ProductionExport.Configuration(
            source: sourceURL,
            preset: "instagram-feed",
            settings: ["carouselSlides": "3", "targetBytes": "30000"]
        )
        let plan = try config.resolve(
            bounds: CGRect(x: 0, y: 0, width: 192, height: 80),
            grade: Grade(),
            aspect: "keep",
            ext: "jpg"
        )
        #expect(plan.width == 3240 && plan.height == 1350)
        #expect(!plan.warnings.contains("The image may be resized to fit the target."))
    }

    @Test(.fastTest) func planCodableRoundTripAndBackwardsCompatibility() throws {
        let config = try ProductionExport.Configuration(
            source: Self.stillURL,
            preset: "instagram-feed",
            settings: ["carouselSlides": "3", "carouselAlign": "-0.5"]
        )
        let plan = try config.resolve(
            bounds: CGRect(x: 0, y: 0, width: 4000, height: 1500),
            grade: Grade(),
            aspect: "keep",
            ext: "jpg"
        )
        #expect(plan.width == 3240 && plan.height == 1350)
        #expect(plan.fill == nil)
        #expect(plan.carouselSplit?.slideCount == 3)
        #expect(plan.carouselSplit?.alignment == -0.5)

        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: data)
        #expect(decoded.carouselSplit == plan.carouselSplit)
        #expect(decoded.width == 3240 && decoded.height == 1350)

        // Backwards-compatible decode when carouselSplit key is absent.
        var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        raw.removeValue(forKey: "carouselSplit")
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        let legacyDecoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: legacyData)
        #expect(legacyDecoded.carouselSplit == nil)
    }

    // MARK: - Media-tier pixel-parity & export tests

    @Test(.mediaTest) func splitPanoramaSeamlessnessAndPreviewExportParity() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselSplit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let sourceURL = scratch.appending(path: "pano-gradient.png")
        try writeGradientPNG(to: sourceURL, width: 192, height: 90)

        var grade = Grade()
        grade.picture.vignette = 0.6
        grade.styleLayers = [
            StyleLayerDecision(
                name: "Film Texture",
                styleKey: StockLook.natural.rawValue,
                strength: 1.0,
                texture: StyleTexture(glow: 0.35, grain: 0.45)
            ),
        ]
        var overlay = TextOverlay(kind: .title)
        overlay.content = "PANORAMA SPAN"
        overlay.position = CGPoint(x: 0.5, y: 0.5)
        overlay.fontScale = 0.14
        grade.textOverlays = [overlay]

        let engine = GradeEngine()
        let ciSource = try engine.openStill(sourceURL, lensCorrection: false)

        // 1. 3-slide instagram-feed (4:5 -> 1080 × 1350 per tile, 3240 × 1350 strip)
        let feedDir = scratch.appending(path: "feed-3", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: feedDir, withIntermediateDirectories: true)
        let feedDests = (1...3).map { feedDir.appending(path: String(format: "%02d_pano.jpg", $0)) }
        let feedPublished = try await ProductionExport.runCarouselSplitVerified(
            source: sourceURL,
            grade: grade,
            destinations: feedDests,
            preset: "instagram-feed",
            aspect: "keep",
            includeLocation: false,
            settings: ["carouselSlides": "3", "carouselAlign": "0"]
        )
        #expect(feedPublished.slides.count == 3)
        #expect(feedPublished.split.slideCount == 3)
        #expect(feedPublished.split.stripWidth == 3240 && feedPublished.split.stripHeight == 1350)

        // Verify bit-for-bit tile slice parity against the unified rendered strip.
        let feedPlan = try await ProductionExport.plan(
            source: sourceURL,
            grade: grade,
            destination: feedDests[0],
            preset: "instagram-feed",
            aspect: "keep",
            settings: ["carouselSlides": "3", "carouselAlign": "0"]
        )
        let feedSplit = try #require(feedPlan.carouselSplit)
        let unifiedStrip = try ProductionExport.renderQuantizedStill(ciSource, plan: feedPlan, grade: grade, engine: engine)
        let stripBytes = try rgbaBytes(of: unifiedStrip)
        #expect(unifiedStrip.width == 3240 && unifiedStrip.height == 1350)

        for (index, tileRect) in feedSplit.tileRects.enumerated() {
            let tile = try #require(unifiedStrip.cropping(to: tileRect))
            #expect(tile.width == 1080 && tile.height == 1350)
            let tileBytes = try rgbaBytes(of: tile)
            let xOffset = index * 1080
            // Bit-for-bit check across every pixel in every row of the tile.
            for row in 0..<1350 {
                let stripRowStart = (row * 3240 + xOffset) * 4
                let tileRowStart = row * 1080 * 4
                let rowLength = 1080 * 4
                #expect(stripBytes[stripRowStart..<(stripRowStart + rowLength)] == tileBytes[tileRowStart..<(tileRowStart + rowLength)])
            }
        }

        // Verify exported JPEG files on disk have exact 1080 × 1350 dimensions and smooth seam continuity
        // (checking top & bottom rows away from the centered text band).
        let decodedTiles = try feedDests.map { url -> (cg: CGImage, rgba: [UInt8]) in
            let cg = try loadCGImage(at: url)
            #expect(cg.width == 1080 && cg.height == 1350)
            return (cg, try rgbaBytes(of: cg))
        }
        for seam in 0..<2 {
            let leftRGBA = decodedTiles[seam].rgba
            let rightRGBA = decodedTiles[seam + 1].rgba
            var totalDiff = 0.0
            var sampleCount = 0
            // Sample upper and lower 25% bands (vignette + grain + glow + gradient, away from centered text).
            for row in Array(0..<300) + Array(1050..<1350) {
                let leftIdx = (row * 1080 + 1079) * 4
                let rightIdx = (row * 1080 + 0) * 4
                let leftLuma = 0.2126 * Double(leftRGBA[leftIdx]) + 0.7152 * Double(leftRGBA[leftIdx + 1]) + 0.0722 * Double(leftRGBA[leftIdx + 2])
                let rightLuma = 0.2126 * Double(rightRGBA[rightIdx]) + 0.7152 * Double(rightRGBA[rightIdx + 1]) + 0.0722 * Double(rightRGBA[rightIdx + 2])
                totalDiff += abs(leftLuma - rightLuma)
                sampleCount += 1
            }
            let meanDiff = totalDiff / Double(sampleCount)
            #expect(meanDiff < 12.0, "Seam \(seam) luminance jump was too large: \(meanDiff)")
        }

        // Verify ViewerRenderFrame preview/export parity at delivery dimensions.
        let deliveryBounds = CGRect(x: 0, y: 0, width: feedPlan.width, height: feedPlan.height)
        let viewerFrame = ViewerRenderFrame(
            source: ciSource,
            grade: grade,
            time: nil,
            bounds: deliveryBounds,
            zoom: 1,
            pan: .zero,
            usesLanczos: true,
            exportPlan: feedPlan,
            pictureAnchor: .center
        )
        let viewerImage = viewerFrame.image(using: engine)
        let exportPreview = ProductionExport.renderPreview(ciSource, plan: feedPlan, grade: grade, engine: engine)
        let viewerCG = try #require(engine.context.createCGImage(viewerImage, from: deliveryBounds, format: .RGBA8, colorSpace: GradeEngine.sRGB))
        let exportCG = try #require(engine.context.createCGImage(exportPreview, from: deliveryBounds, format: .RGBA8, colorSpace: GradeEngine.sRGB))
        #expect(try rgbaBytes(of: viewerCG) == rgbaBytes(of: exportCG))

        // 2. 2-slide instagram-portrait (3:4 -> 1080 × 1440 per tile)
        let portraitDir = scratch.appending(path: "portrait-2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: portraitDir, withIntermediateDirectories: true)
        let portraitDests = (1...2).map { portraitDir.appending(path: String(format: "%02d_pano_3x4.jpg", $0)) }
        let portraitPublished = try await ProductionExport.runCarouselSplitVerified(
            source: sourceURL,
            grade: grade,
            destinations: portraitDests,
            preset: "instagram-portrait",
            aspect: "keep",
            includeLocation: false,
            settings: ["carouselSlides": "2", "carouselAlign": "0"]
        )
        #expect(portraitPublished.slides.count == 2)
        for url in portraitDests {
            let cg = try loadCGImage(at: url)
            #expect(cg.width == 1080 && cg.height == 1440)
        }
    }

    @Test(.mediaTest) func mixedBatchCarouselExportsUnifiedMatte4x5And1x1() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCarouselBatch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let stillURL = scratch.appending(path: "landscape.png")
        try writeSolidPNG(to: stillURL, width: 64, height: 36, rgb: (40, 90, 180))
        let clipURL = scratch.appending(path: "portrait.mp4")
        try await writeSolidMP4(to: clipURL, width: 36, height: 64, rgb: (180, 70, 50))

        // 1. 4:5 Feed with white matte (0.06)
        let dir4x5 = scratch.appending(path: "out-4x5", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir4x5, withIntermediateDirectories: true)
        let plan4x5 = CarouselBatchPlan.resolve(
            sources: [stillURL, clipURL],
            directory: dir4x5,
            options: CarouselBatchOptions(
                frame: .feed4x5,
                aspect: "keep",
                fill: .matte,
                matteWidth: 0.06,
                matteColor: "ffffff",
                numberPrefix: true
            )
        )
        #expect(plan4x5.slides.count == 2)
        #expect(plan4x5.slides[0].destination.lastPathComponent == "01_landscape.jpg")
        #expect(plan4x5.slides[1].destination.lastPathComponent == "02_portrait.mp4")

        for slide in plan4x5.slides {
            _ = try await ProductionExport.runVerified(
                source: slide.source,
                grade: Grade(),
                destination: slide.destination,
                preset: slide.preset,
                aspect: slide.aspect,
                includeLocation: false,
                settings: slide.settings
            )
        }

        let still4x5 = try loadCGImage(at: plan4x5.slides[0].destination)
        #expect(still4x5.width == 1080 && still4x5.height == 1350)
        // Corner pixel (2, 2) must be bright white matte.
        let still4x5Bytes = try rgbaBytes(of: still4x5)
        let cornerOffset = (2 * 1080 + 2) * 4
        #expect(still4x5Bytes[cornerOffset] > 240 && still4x5Bytes[cornerOffset + 1] > 240 && still4x5Bytes[cornerOffset + 2] > 240)

        let video4x5Size = try await videoNaturalSize(at: plan4x5.slides[1].destination)
        #expect(Int(video4x5Size.width.rounded()) == 1080 && Int(video4x5Size.height.rounded()) == 1350)

        // 2. 1:1 Square (1080 × 1080) with white matte
        let dir1x1 = scratch.appending(path: "out-1x1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir1x1, withIntermediateDirectories: true)
        let plan1x1 = CarouselBatchPlan.resolve(
            sources: [stillURL, clipURL],
            directory: dir1x1,
            options: CarouselBatchOptions(
                frame: .square1x1,
                aspect: "keep",
                fill: .matte,
                matteWidth: 0.06,
                matteColor: "ffffff",
                numberPrefix: true
            )
        )
        #expect(plan1x1.slides.count == 2)
        for slide in plan1x1.slides {
            _ = try await ProductionExport.runVerified(
                source: slide.source,
                grade: Grade(),
                destination: slide.destination,
                preset: slide.preset,
                aspect: slide.aspect,
                includeLocation: false,
                settings: slide.settings
            )
        }
        let still1x1 = try loadCGImage(at: plan1x1.slides[0].destination)
        #expect(still1x1.width == 1080 && still1x1.height == 1080)
        let video1x1Size = try await videoNaturalSize(at: plan1x1.slides[1].destination)
        #expect(Int(video1x1Size.width.rounded()) == 1080 && Int(video1x1Size.height.rounded()) == 1080)
    }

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

    private func writeGradientPNG(to url: URL, width: Int, height: Int) throws {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let u = Double(x) / Double(max(1, width - 1))
                let v = Double(y) / Double(max(1, height - 1))
                data[i] = UInt8((40 + 180 * u).rounded())
                data[i + 1] = UInt8((60 + 140 * (1 - v)).rounded())
                data[i + 2] = UInt8((90 + 120 * (0.5 * u + 0.5 * v)).rounded())
                data[i + 3] = 255
            }
        }
        try writeRGBA8PNG(bytes: data, width: width, height: height, to: url)
    }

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

    private func writeSolidMP4(to url: URL, width: Int, height: Int, rgb: (UInt8, UInt8, UInt8)) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<15 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
            let buffer = try #require(pixelBuffer)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        let off = y * bytesPerRow + x * 4
                        ptr[off] = rgb.2
                        ptr[off + 1] = rgb.1
                        ptr[off + 2] = rgb.0
                        ptr[off + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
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

    private func videoNaturalSize(at url: URL) async throws -> CGSize {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        return CGRect(origin: .zero, size: size).applying(transform).standardized.size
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
