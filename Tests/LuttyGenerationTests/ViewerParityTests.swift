import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyGeneration

// Viewer and export must render the same pixels. These tests render one frame through the viewer
// recipe (`ViewerRenderFrame`, `VideoFrameGeometry`) and the export recipe (`ProductionExport.render`,
// `ExportVideoSource`) and diff them. Every fixture here is generated in code, so nothing needs
// licence clearance.

@Suite(.timeLimit(.minutes(2)))
struct ViewerParityTests {
    // MARK: Stills

    @Test(.fastTest) func viewerAndExportRenderTheSameStillAtOutputSize() {
        let engine = GradeEngine()
        let source = Self.chart()
        var picture = Grade()
        picture.picture.exposure = 0.4
        picture.picture.contrast = 0.3
        picture.picture.saturation = 0.25
        picture.picture.sharpness = 0.5
        picture.picture.vignette = 0.3
        var cropped = picture
        cropped.cropRectangle = CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        var contrast = Grade()
        contrast.picture.contrast = 0.2

        let cases: [(label: String, grade: Grade, scaledTo: CGSize?, tolerance: Float)] = [
            ("neutral", Grade(), nil, 0.002), ("picture", picture, nil, 0.002), ("crop", cropped, nil, 0.002),
            ("scaled down", contrast, CGSize(width: 32, height: 18), 0.004),
        ]
        for (label, grade, scaledTo, tolerance) in cases {
            let size = scaledTo ?? grade.cropBounds(in: source.extent).size
            let plan = Self.plan(width: Int(size.width), height: Int(size.height),
                                 normalizedCrop: grade.normalizedCrop(for: source.extent.size))
            let bounds = CGRect(origin: .zero, size: size)
            let viewer = ViewerRenderFrame(source: source, grade: grade, time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                           usesLanczos: true, exportPlan: nil).image(using: engine)
            let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
            #expect(export.extent == bounds, "\(label)")
            let difference = Self.maximumDifference(viewer, export, in: bounds, engine: engine)
            #expect(difference <= tolerance, "\(label): viewer and export differ by \(difference)")
        }
    }

    // MARK: Picture placement

    /// The Export frame keeps the delivery's shape at its largest, whatever the zoom and pan, and moves with the anchor.
    /// Inside it is the export preview, around it a 2-point outline, and beyond that the workspace fill. The overlay
    /// frame in the app's top-left coordinates is the same extent flipped.
    @Test(.fastTest) func letterboxedExportFrameWithDistinctDeliveryAspectMatchesPixelsAndFlippedExtent() throws {
        let engine = GradeEngine()
        // Both 64×36.
        let chart = Self.chart()
        let red = flatPicture(SIMD3(0.9, 0.05, 0.05), in: chart.extent)
        // The backing colours as `ViewerRenderFrame` makes them, read back the same way as the frame.
        func colour(_ red: Double, _ blue: Double) -> SIMD3<Float> {
            engine.readPixel(CIImage(color: CIColor(red: red, green: red, blue: blue)))
        }
        let fill = colour(0.11, 0.12), outline = colour(0.46, 0.48)
        #expect(outline.x > fill.x + 0.1)

        typealias Case = (delivery: (width: Int, height: Int), bounds: CGSize, anchor: PictureAnchor, frame: CGRect, top: CGFloat)
        let square = CGSize(width: 64, height: 64), odd = CGSize(width: 63, height: 66)
        var cases: [Case] = [
            // The source's own shape.
            ((32, 18), square, .bottom, CGRect(x: 0, y: 0, width: 64, height: 36), 28),
            ((32, 18), square, .center, CGRect(x: 0, y: 14, width: 64, height: 36), 14),
            // An odd window: whole pixels all the same.
            ((32, 18), odd, .bottom, CGRect(x: 0, y: 0, width: 63, height: 35), 31),
            ((32, 18), odd, .center, CGRect(x: 0, y: 15, width: 63, height: 35), 16),
            // Wider than the source.
            ((64, 24), square, .bottom, CGRect(x: 0, y: 0, width: 64, height: 24), 40),
            ((64, 24), square, .center, CGRect(x: 0, y: 20, width: 64, height: 24), 20),
        ]
        // Taller than the source: centred across, with nothing to place up or down.
        for anchor in PictureAnchor.allCases {
            cases.append(((24, 32), CGSize(width: 64, height: 48), anchor, CGRect(x: 14, y: 0, width: 36, height: 48), 0))
            cases.append(((18, 32), CGSize(width: 64, height: 32), anchor, CGRect(x: 23, y: 0, width: 18, height: 32), 0))
        }
        for (delivery, size, anchor, expected, top) in cases {
            let label = "\(delivery) in \(size), \(anchor)"
            let plan = Self.plan(width: delivery.width, height: delivery.height, normalizedCrop: CropGeometry.full)
            func frame(_ source: CIImage, exportPlan: ProductionExport.Plan?) -> ViewerRenderFrame {
                ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: CGRect(origin: .zero, size: size),
                                  zoom: 2, pan: CGSize(width: 15, height: -10), usesLanczos: true, exportPlan: exportPlan,
                                  pictureAnchor: anchor)
            }
            #expect(frame(chart, exportPlan: nil).exportFrame == nil, "\(label)")
            let exportFrame = try #require(frame(chart, exportPlan: plan).exportFrame)
            #expect(exportFrame == expected, "\(label)")
            #expect(PictureFit.flipped(exportFrame, height: size.height)
                        == CGRect(x: expected.minX, y: top, width: expected.width, height: expected.height), "\(label)")

            let viewer = frame(chart, exportPlan: plan).image(using: engine)
            let preview = ProductionExport.renderPreview(chart, plan: plan, grade: Grade(), engine: engine, size: exportFrame.size)
                .transformed(by: CGAffineTransform(translationX: exportFrame.minX, y: exportFrame.minY))
            let difference = Self.maximumDifference(viewer, preview, in: exportFrame, engine: engine)
            #expect(difference <= 0.002, "\(label): export preview differs by \(difference)")

            // The outline is just outside each side that has room for it, then comes the fill.
            let x = exportFrame.midX.rounded(.down), y = exportFrame.midY.rounded(.down)
            let sides = [
                (outline: CGPoint(x: x, y: exportFrame.maxY + 1), fill: CGPoint(x: x, y: exportFrame.maxY + 4)),
                (outline: CGPoint(x: x, y: exportFrame.minY - 1), fill: CGPoint(x: x, y: exportFrame.minY - 4)),
                (outline: CGPoint(x: exportFrame.maxX + 1, y: y), fill: CGPoint(x: exportFrame.maxX + 4, y: y)),
                (outline: CGPoint(x: exportFrame.minX - 1, y: y), fill: CGPoint(x: exportFrame.minX - 4, y: y)),
            ].filter { CGRect(origin: .zero, size: size).contains($0.fill) }
            #expect(!sides.isEmpty, "\(label)")
            for side in sides {
                for (name, point, wanted) in [("outline", side.outline, outline), ("fill", side.fill, fill)] {
                    let value = engine.readPixel(viewer, x: point.x, y: point.y)
                    #expect(largestDifference(value, wanted) < 0.01, "\(label): \(name) at \(point) is \(value)")
                }
            }

            // The outline doesn't bleed into a picture that fills the frame.
            if delivery == (32, 18) {
                let flat = frame(red, exportPlan: plan).image(using: engine)
                let bleed = Self.maximumDifference(flat, red.clampedToExtent(), in: exportFrame, engine: engine)
                #expect(bleed <= 0.004, "\(label): the frame's edge is off by \(bleed)")
            }
        }

        // Without an anchor the frame keeps the bottom placement Multi cells render with.
        let unanchored = ViewerRenderFrame(source: chart, grade: Grade(), time: nil, bounds: CGRect(origin: .zero, size: square),
                                           zoom: 1, pan: .zero, usesLanczos: true,
                                           exportPlan: Self.plan(width: 32, height: 18, normalizedCrop: CropGeometry.full))
        #expect(unanchored.exportFrame?.minY == 0)

        // The size of a real window and delivery.
        let large = try #require(PictureFit.deliveryFrame(width: 1920, height: 1080, in: CGSize(width: 977, height: 801),
                                                          anchor: .center))
        #expect(large == CGRect(x: 0, y: 125, width: 977, height: 550))
        #expect(ProductionExport.fittedRect(for: CGSize(width: 1920, height: 1080), in: CGRect(origin: .zero, size: large.size))
                    == CGRect(x: 0, y: 0, width: 977, height: 550))
        #expect(PictureFit.deliveryFrame(width: 0, height: 18, in: square, anchor: .center) == nil)
        #expect(PictureFit.deliveryFrame(width: 32, height: 18, in: .zero, anchor: .bottom) == nil)
    }

    /// A picture scaled down to fit lands on whole pixels where the anchor says, with no seam at its edge and black
    /// around it, wherever its own extent starts.
    @Test(.fastTest) func oddViewportLanczosDownscaleHasZeroEdgeBleedAndMatchesViewport() throws {
        let engine = GradeEngine()
        func expectBlack(_ image: CIImage, above frame: CGRect, andBelowIn size: CGSize, _ label: String) {
            let above = CGRect(x: 0, y: frame.maxY, width: size.width, height: size.height - frame.maxY)
            let below = CGRect(x: 0, y: 0, width: size.width, height: frame.minY)
            for rect in [above, below] where !rect.isEmpty {
                #expect(engine.readPixels(image, in: rect).allSatisfy { $0.x + $0.y + $0.z < 0.01 }, "\(label): \(rect) isn't black")
            }
        }
        let red = SIMD3(0.9, 0.05, 0.05)
        let flat = flatPicture(red, in: CGRect(x: 0, y: 0, width: 64, height: 36))
        let quarters = flatPicture(SIMD3(0.85, 0.15, 0.15), in: CGRect(x: 0, y: 0, width: 32, height: 18))
            .composited(over: flatPicture(SIMD3(0.15, 0.80, 0.20), in: CGRect(x: 32, y: 0, width: 32, height: 18)))
            .composited(over: flatPicture(SIMD3(0.15, 0.25, 0.85), in: CGRect(x: 0, y: 18, width: 32, height: 18)))
            .composited(over: flatPicture(SIMD3(0.90, 0.85, 0.15), in: CGRect(x: 32, y: 18, width: 32, height: 18)))
        let placements: [(size: CGSize, anchor: PictureAnchor, frame: CGRect)] = [
            (CGSize(width: 32, height: 36), .bottom, CGRect(x: 0, y: 0, width: 32, height: 18)),
            (CGSize(width: 32, height: 36), .center, CGRect(x: 0, y: 9, width: 32, height: 18)),
            (CGSize(width: 53, height: 49), .bottom, CGRect(x: 0, y: 0, width: 53, height: 30)),
            (CGSize(width: 53, height: 49), .center, CGRect(x: 0, y: 9, width: 53, height: 30)),
        ]
        for (size, anchor, frame) in placements {
            let bounds = CGRect(origin: .zero, size: size)
            let label = "\(size), \(anchor)"
            func place(_ picture: CIImage) throws -> CIImage {
                let fit = try #require(PictureFit(extent: picture.extent, in: size, zoom: 1, pan: .zero, anchor: anchor))
                #expect(fit.frame == frame, "\(label)")
                let placed = ViewerRenderFrame.placeDownscaled(picture, fit: fit)
                #expect(placed.extent == frame, "\(label)")
                return placed.composited(over: CIImage(color: .black)).cropped(to: bounds)
            }
            for picture in [flat, quarters] {
                let moved = picture.transformed(by: CGAffineTransform(translationX: 13, y: -7))
                #expect(moved.extent == CGRect(x: 13, y: -7, width: 64, height: 36))
                let placed = try place(moved)
                #expect(try Self.maximumDifference(placed, place(picture), in: bounds, engine: engine) <= 0.002, "\(label)")
                expectBlack(placed, above: frame, andBelowIn: size, label)

                let viewport = engine.viewport(moved, size: size, zoom: 1, pan: .zero, anchor: anchor)
                if picture === flat {
                    #expect(Self.maximumDifference(placed, viewport, in: bounds, engine: engine) <= 0.002, "\(label)")
                    let seam = Self.maximumDifference(placed, flat.clampedToExtent(), in: frame, engine: engine)
                    #expect(seam <= 0.004, "\(label): the picture's edge is off by \(seam)")
                } else {
                    // The corners and the middle of each quarter. Between the quarters the two filters differ.
                    let across = [0, (frame.width / 4).rounded(.down), (frame.width * 3 / 4).rounded(.down), frame.width - 1]
                    let up = [0, (frame.height / 4).rounded(.down), (frame.height * 3 / 4).rounded(.down), frame.height - 1]
                    for x in across {
                        for y in up {
                            let point = CGPoint(x: frame.minX + x, y: frame.minY + y)
                            let difference = largestDifference(engine.readPixel(placed, x: point.x, y: point.y),
                                                               engine.readPixel(viewport, x: point.x, y: point.y))
                            #expect(difference <= 0.002, "\(label): \(point) differs by \(difference)")
                        }
                    }
                }
            }
        }

        // The whole viewer frame places the export's pixels the same way.
        let chart = Self.chart(), size = CGSize(width: 64, height: 72)
        let export = ProductionExport.render(chart, plan: Self.plan(width: 64, height: 36, normalizedCrop: CropGeometry.full),
                                             grade: Grade(), engine: engine, opaque: true)
        for (anchor, minY) in [(PictureAnchor.bottom, CGFloat(0)), (.center, 18)] {
            let frame = CGRect(x: 0, y: minY, width: 64, height: 36)
            let viewer = ViewerRenderFrame(source: chart, grade: Grade(), time: nil, bounds: CGRect(origin: .zero, size: size),
                                           zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil,
                                           pictureAnchor: anchor).image(using: engine)
            let placed = export.transformed(by: CGAffineTransform(translationX: 0, y: minY))
            let difference = Self.maximumDifference(viewer, placed, in: frame, engine: engine)
            #expect(difference <= 0.002, "\(anchor): viewer and export differ by \(difference)")
            expectBlack(viewer, above: frame, andBelowIn: size, "\(anchor)")
        }
    }

    // MARK: Video geometry

    @Test(.tags(.media), .mediaTest) func viewerAndExportAgreeOnAGeneratedCleanApertureClip() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyViewerParity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appending(path: "aperture.mov")
        try await Self.writeApertureClip(to: clip)
        let engine = GradeEngine()

        // Decode the source the way the viewer does and check what the decoder delivered.
        let (natural, transform, pixels) = try await Self.decodedFrame(clip, at: 0.5)
        #expect(natural == Self.aperture.size)
        #expect(CVPixelBufferGetWidth(pixels) == Self.encoded.width && CVPixelBufferGetHeight(pixels) == Self.encoded.height)
        // CoreVideo reports the clean rect with a lower-left origin, like Core Image: the raster rows
        // 6..<34 of the 36-row buffer are y 2..<30. The aperture is off centre so a flipped axis shows.
        #expect(CVImageBufferGetCleanRect(pixels) == Self.apertureInImage,
                "the decoder dropped or moved the clean aperture; the fixture no longer exercises it")
        // Every corner of the decoded buffer lies outside the aperture and carries the bright border.
        let decoded = engine.videoFrame(pixels, orientation: .identity, input: .display)
        let full = Self.pixels(decoded, in: decoded.extent, engine: engine)
        let width = Self.encoded.width
        for (index, corner) in [0, width - 1, full.count - width, full.count - 1].enumerated() {
            #expect(full[corner].y > 0.8, "decoded corner \(index) is \(full[corner]), not the border")
        }

        // The viewer shows exactly the clean aperture at natural size, the right way up.
        let geometry = VideoFrameGeometry(naturalSize: natural, orientation: transform)
        let viewerSource = geometry.present(pixels, using: engine, input: .display)
        let export = try await ExportVideoSource(clip)
        #expect(viewerSource.extent == export.bounds)
        #expect(viewerSource.extent == CGRect(origin: .zero, size: Self.aperture.size))
        let canvas = viewerSource.extent
        let viewer = ViewerRenderFrame(source: viewerSource, grade: Grade(), time: 0.5, bounds: canvas, zoom: 1, pan: .zero,
                                       usesLanczos: true, exportPlan: nil).image(using: engine)
        Self.expectApertureOnly(viewer, label: "viewer", engine: engine)

        // The export recipe renders the same decoded frame to the same pixels.
        let plan = Self.plan(width: Int(canvas.width), height: Int(canvas.height), normalizedCrop: CropGeometry.full)
        let rendered = ProductionExport.render(viewerSource, plan: plan, grade: Grade(), engine: engine, opaque: true, time: 0.5)
        let recipe = Self.maximumDifference(viewer, rendered, in: canvas, engine: engine)
        #expect(recipe <= 0.002, "viewer and export recipes differ by \(recipe)")

        // A real export writes the aperture only. Its file is decoded and compared with the viewer.
        // ProRes decodes the source as 4:2:2 and the viewer as 4:2:0, so single pixels at the marker's
        // colour edges differ by up to about 0.15; the mean stays near 0.002.
        let output = directory.appending(path: "export.mov")
        try await ProductionExport.run(source: clip, grade: Grade(), destination: output, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: [:])
        // The CLI's direct export.
        let direct = directory.appending(path: "direct.mp4")
        try await engine.exportVideo(from: clip, with: Grade(), to: direct, maximumDuration: 1)
        func written(_ url: URL) async throws -> CIImage {
            let (natural, transform, pixels) = try await Self.decodedFrame(url, at: 0.5)
            return VideoFrameGeometry(naturalSize: natural, orientation: transform).present(pixels, using: engine, input: .display)
        }
        let exported = try await written(output)

        // Everything that reads a frame shows the aperture only: the timeline (scrubbing, edits, capture,
        // references), the URL frame reader (Style Auto, CLI first frames) and frame capture with its grade.
        let captured = try await engine.captureVideoFrame(from: clip, at: 0.5, with: Grade()).image
        let reference = try await GenerationMedia.renderedFrame(clip, frame: .init(seconds: 0.5), engine: engine)
        let frames: [(label: String, image: CIImage)] = [
            ("export", exported), ("direct export", try await written(direct)),
            ("timeline", try await VideoFrameTimeline.load(from: clip).frame(at: 0.5, input: .display).image),
            ("URL frame", try await engine.videoFrame(from: clip, at: 0.5, input: .display).image),
            ("first frame", try await engine.firstVideoFrame(from: clip, input: .display)),
            ("capture", captured), ("Generation reference", reference),
        ]
        for (label, image) in frames {
            #expect(image.extent == canvas, "\(label) extent \(image.extent)")
            Self.expectApertureOnly(image, label: label, engine: engine)
        }
        for (label, image) in [("viewer", viewer), ("capture", captured), ("Generation reference", reference)] {
            let mean = Self.meanDifference(image, exported, in: canvas, engine: engine)
            #expect(mean <= 0.01, "\(label) and the exported file differ by \(mean) on average")
        }

        // Turned a quarter, as a portrait phone clip is, and stretched to a natural size wider than the aperture.
        let raster = CGRect(x: 0, y: 0, width: 64, height: 36), clean = CGRect(x: 2, y: 2, width: 60, height: 32)
        let bordered = flatPicture(SIMD3(repeating: 0.5), in: clean).composited(over: flatPicture(SIMD3(1, 0, 0), in: raster))
        let quarterTurn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0)
        for (label, natural, orientation, size) in [
            ("turned", CGSize(width: 60, height: 32), quarterTurn, CGSize(width: 32, height: 60)),
            ("stretched", CGSize(width: 80, height: 32), .identity, CGSize(width: 80, height: 32)),
        ] {
            let geometry = VideoFrameGeometry(naturalSize: natural, orientation: orientation)
            #expect(geometry.bounds == CGRect(origin: .zero, size: size), "\(label)")
            let placed = geometry.present(bordered, cleanRect: clean)
            #expect(placed.extent == geometry.bounds, "\(label)")
            let border = engine.readPixels(placed, in: placed.extent).map { $0.x - $0.y }.max() ?? 1
            #expect(border < 0.05, "\(label): the border outside the clean aperture is visible")
        }
    }

    // MARK: Display output

    @Test(.fastTest) func edrViewerShowsTheLightAnHLGExportEncodes() throws {
        let engine = GradeEngine()
        let edr = ViewerSurface(depth: .float16, extendedDynamicRange: true)
        #expect(edr.layerColorSpace.name == CGColorSpace.extendedLinearSRGB)
        #expect(ViewerSurface(depth: .float16, extendedDynamicRange: false).layerColorSpace.name == CGColorSpace.extendedSRGB)
        #expect(edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: nil))
        #expect(!edr.showsHighDynamicRange(sourceIsHDR: false, exportPlan: nil))
        #expect(!ViewerSurface(depth: .float16, extendedDynamicRange: false).showsHighDynamicRange(sourceIsHDR: true, exportPlan: nil))

        // Working values that an HDR source fills, including a highlight above the knee.
        for working in [SIMD3<Float>(0.5, 0.4, 0.3), SIMD3<Float>(0.93, 0.9, 0.85), SIMD3<Float>(repeating: 1)] {
            let output = edr.output(Self.patch(working), sourceIsHDR: true, exportPlan: nil, headroom: 16, viewing: .bt1886)
            #expect(output.isHighDynamicRange && !output.isClamped)
            #expect(output.colorSpace === GradeEngine.rec709, "HDR light must reach the layer without colour matching")
            let shown = Self.value(output.image, engine: engine)
            // The light HDRTransform.hlgSignal encodes for the same working value, read back from the HLG signal.
            let signal = HDRToneMapping.hlgSignal(working: working, sourceIsHDR: true)
            let encoded = HDRMath.multiply(HDRMath.rec2020ToRec709, HDRMath.hlgDisplayNits(signal) / HDRToneMapping.referenceWhiteNits)
            #expect(simd_reduce_max(simd_abs(shown - encoded)) <= 0.01 * max(1, encoded.max()),
                    "\(working): viewer \(shown), HLG export \(encoded)")
        }
        // Peak white reaches 1000 cd/m² (4.93× SDR white) only when the display has that headroom.
        let peak = Self.value(edr.output(Self.patch(.one), sourceIsHDR: true, exportPlan: nil, headroom: 16,
                                         viewing: .standard).image, engine: engine)
        #expect(abs(peak.x - HDRToneMapping.peakNits / HDRToneMapping.referenceWhiteNits) < 0.03)

        // A dimmer display clamps to its headroom. The ratios between channels survive, so the hue doesn't shift.
        func bright(headroom: CGFloat) -> SIMD3<Float> {
            Self.value(edr.output(Self.patch(SIMD3<Float>(1, 0.95, 0.7)), sourceIsHDR: true, exportPlan: nil,
                                  headroom: headroom, viewing: .standard).image, engine: engine)
        }
        let unclamped = bright(headroom: 16), clamped = bright(headroom: 2)
        #expect(unclamped.max() > 2)
        #expect(abs(clamped.max() - 2) < 0.01)
        #expect(largestDifference(clamped, ViewerHeadroom.clamp(unclamped, to: 2)) < 0.01)
        #expect(abs(clamped.z / clamped.x - unclamped.z / unclamped.x) < 0.01)
        // A display without headroom still shows SDR white at 1.0.
        #expect(abs(bright(headroom: 0.5).max() - 1) < 0.01)
        #expect(ViewerSurface.quantizedHeadroom(3.337) == 3.3 && ViewerSurface.quantizedHeadroom(.nan) == 1)

        // Only an HDR delivery previews as HDR. A still taken from an HDR clip is an SDR file.
        let hlg = try Self.videoPlan(["dynamicRange": "hlg"]), sdr = try Self.videoPlan([:])
        #expect(hlg.dynamicRange == .hlg && sdr.dynamicRange == .sdr)
        let still = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/synthetic.png"),
                                                       preset: "high-def-image", settings: [:])
            .resolve(bounds: CGRect(x: 0, y: 0, width: 64, height: 36), grade: Grade(), aspect: "keep", ext: "tiff")
        #expect(edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: hlg))
        #expect(!edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: sdr))
        #expect(!edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: still))
        // The SDR delivery preview is the working picture matched to the layer and clamped, like the SDR file.
        let working = SIMD3<Float>(0.6, 0.5, 0.4)
        let preview = edr.output(Self.patch(working), sourceIsHDR: true, exportPlan: sdr, headroom: 16, viewing: .standard)
        #expect(!preview.isHighDynamicRange && preview.isClamped)
        #expect(preview.colorSpace.name == CGColorSpace.extendedLinearSRGB)
        #expect(largestDifference(Self.value(preview.image, engine: engine), working) < 0.002)
    }

    @Test(.fastTest) func mixedHDRAndSDRCompositePreservesBothHalvesOnEDRSurface() {
        let engine = GradeEngine()
        let edr = ViewerSurface(depth: .float16, extendedDynamicRange: true)
        let leftRect = CGRect(x: 0, y: 0, width: 4, height: 4)
        let rightRect = CGRect(x: 4, y: 0, width: 4, height: 4)
        let combinedBounds = CGRect(x: 0, y: 0, width: 8, height: 4)

        let sdrPatch = flatPicture(SIMD3(0.6, 0.45, 0.3), in: leftRect)
        let hdrPeakPatch = flatPicture(.one, in: rightRect)

        for viewing in [ViewingTransform.standard, .bt1886] {
            let sdrHalf = edr.preparedForComposite(sdrPatch, sourceIsHDR: false, headroom: 16,
                                                   viewing: viewing, compositeIsHDR: true)
            let hdrHalf = edr.preparedForComposite(hdrPeakPatch, sourceIsHDR: true, headroom: 16,
                                                   viewing: viewing, compositeIsHDR: true)
            let composite = hdrHalf.composited(over: sdrHalf).cropped(to: combinedBounds)
            let output = edr.compositeOutput(composite, compositeIsHDR: true)
            #expect(output.isHighDynamicRange && !output.isClamped)
            #expect(output.colorSpace === GradeEngine.rec709)

            // SDR half matches solo `edr.output(..., sourceIsHDR: false, ...)` rendered to extendedLinearSRGB.
            let solo = edr.output(sdrPatch, sourceIsHDR: false, exportPlan: nil, headroom: 16, viewing: viewing)
            let compositeSDR = engine.readPixel(output.image, x: 1, colorSpace: output.colorSpace)
            let soloSDR = engine.readPixel(solo.image, x: 1, colorSpace: solo.colorSpace)
            #expect(simd_reduce_max(simd_abs(compositeSDR - soloSDR)) <= 0.003,
                    "\(viewing): composite SDR \(compositeSDR) vs solo \(soloSDR)")

            // Adjacent HDR half restores peak white (~4.93× SDR white) at headroom 16.
            let compositeHDR = engine.readPixel(output.image, x: 5, colorSpace: output.colorSpace)
            let expectedPeak = HDRToneMapping.peakNits / HDRToneMapping.referenceWhiteNits
            #expect(abs(compositeHDR.x - expectedPeak) < 0.03, "\(viewing): HDR peak \(compositeHDR)")
        }

        // Headroom clamping applies to the HDR half without pushing SDR white past 1.0.
        let sdrWhite = edr.preparedForComposite(flatPicture(.one, in: leftRect), sourceIsHDR: false, headroom: 2,
                                                viewing: .standard, compositeIsHDR: true)
        let hdrClamped = edr.preparedForComposite(flatPicture(SIMD3(1, 0.95, 0.7), in: rightRect),
                                                  sourceIsHDR: true, headroom: 2, viewing: .standard,
                                                  compositeIsHDR: true)
        let clampedOutput = edr.compositeOutput(hdrClamped.composited(over: sdrWhite).cropped(to: combinedBounds),
                                                compositeIsHDR: true)
        let sdrWhitePixel = engine.readPixel(clampedOutput.image, x: 1, colorSpace: clampedOutput.colorSpace)
        let hdrClampedPixel = engine.readPixel(clampedOutput.image, x: 5, colorSpace: clampedOutput.colorSpace)
        #expect(abs(sdrWhitePixel.max() - 1.0) <= 0.003, "SDR white stayed at 1.0: \(sdrWhitePixel)")
        #expect(abs(hdrClampedPixel.max() - 2.0) < 0.01, "HDR clamped to headroom 2.0: \(hdrClampedPixel)")

        // Non-EDR composite keeps SDR colour-matching destination contract, including when `compositeIsHDR` is true.
        let sdrSurface = ViewerSurface(depth: .float16, extendedDynamicRange: false)
        let sdrPrepared = sdrSurface.preparedForComposite(sdrPatch, sourceIsHDR: false, headroom: 1,
                                                          viewing: .bt1886, compositeIsHDR: false)
        let sdrOutput = sdrSurface.compositeOutput(sdrPrepared, compositeIsHDR: false)
        #expect(!sdrOutput.isHighDynamicRange && sdrOutput.isClamped)
        #expect(sdrOutput.colorSpace === sdrSurface.layerColorSpace)
        let expectedSolo = sdrSurface.output(sdrPatch, sourceIsHDR: false, exportPlan: nil, headroom: 1, viewing: .bt1886)
        #expect(Self.maximumDifference(sdrOutput.image, expectedSolo.image, in: leftRect, engine: engine) <= 0.001)

        for surface in [sdrSurface, ViewerSurface.legacy] {
            for sourceIsHDR in [false, true] {
                let guardedPrepared = surface.preparedForComposite(sdrPatch, sourceIsHDR: sourceIsHDR, headroom: 16,
                                                                   viewing: .bt1886, compositeIsHDR: true)
                let guardedOutput = surface.compositeOutput(guardedPrepared, compositeIsHDR: true)
                #expect(!guardedOutput.isHighDynamicRange && guardedOutput.isClamped)
                #expect(guardedOutput.isDithered == surface.isDithered)
                #expect(guardedOutput.colorSpace === surface.layerColorSpace)
                let solo = surface.output(sdrPatch, sourceIsHDR: sourceIsHDR, exportPlan: nil, headroom: 16,
                                          viewing: .bt1886)
                let guardedPixel = engine.readPixel(guardedOutput.image, x: 1, colorSpace: guardedOutput.colorSpace)
                let soloPixel = engine.readPixel(solo.image, x: 1, colorSpace: solo.colorSpace)
                #expect(simd_reduce_max(simd_abs(guardedPixel - soloPixel)) <= 0.003,
                        "\(surface.depth) sourceIsHDR=\(sourceIsHDR): guarded \(guardedPixel) vs solo \(soloPixel)")
            }
        }

        // Over-range opaque and translucent SDR halves on an EDR surface clamp in unpremultiplied space before
        // converting to extended linear sRGB, preventing EDR brightness bleed > 1.0 (or > alpha when premultiplied).
        func floatSwatch(_ rgba: SIMD4<Float>, in rect: CGRect) -> CIImage {
            let w = Int(rect.width), h = Int(rect.height)
            let pixels = [SIMD4<Float>](repeating: rgba, count: w * h)
            let data = pixels.withUnsafeBytes { Data($0) }
            let base = CIImage(bitmapData: data, bytesPerRow: w * MemoryLayout<SIMD4<Float>>.stride,
                               size: rect.size, format: .RGBAf, colorSpace: GradeEngine.rec709)
            return base.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        }
        func sampleRGBA(_ image: CIImage, x: CGFloat, colorSpace: CGColorSpace) -> SIMD4<Float> {
            engine.readPixels(image, in: CGRect(x: x, y: 1, width: 1, height: 1), colorSpace: colorSpace)[0]
        }

        let opaqueOver = floatSwatch(SIMD4<Float>(1.6, 0.5, 0.2, 1.0), in: leftRect)
        // Unpremultiplied (1.6, 0.5, 0.2) at alpha = 0.5 -> premultiplied (0.8, 0.25, 0.1, 0.5).
        let translucentOver = floatSwatch(SIMD4<Float>(0.8, 0.25, 0.1, 0.5), in: rightRect)
        let opaquePre = sampleRGBA(opaqueOver, x: 1, colorSpace: GradeEngine.rec709)
        let translucentPre = sampleRGBA(translucentOver, x: 5, colorSpace: GradeEngine.rec709)
        #expect(opaquePre.x > 1.55 && abs(opaquePre.w - 1.0) < 0.005, "opaque input precondition: \(opaquePre)")
        #expect(abs(translucentPre.x - 0.8) < 0.005 && abs(translucentPre.w - 0.5) < 0.005,
                "translucent premultiplied input precondition: \(translucentPre)")

        for viewing in [ViewingTransform.standard, .bt1886] {
            let opaquePrepared = edr.preparedForComposite(opaqueOver, sourceIsHDR: false, headroom: 16,
                                                          viewing: viewing, compositeIsHDR: true)
            let translucentPrepared = edr.preparedForComposite(translucentOver, sourceIsHDR: false, headroom: 16,
                                                               viewing: viewing, compositeIsHDR: true)
            let opaqueOut = edr.compositeOutput(opaquePrepared, compositeIsHDR: true)
            let translucentOut = edr.compositeOutput(translucentPrepared, compositeIsHDR: true)

            let opaqueLinear = sampleRGBA(opaqueOut.image, x: 1, colorSpace: opaqueOut.colorSpace)
            let translucentLinear = sampleRGBA(translucentOut.image, x: 5, colorSpace: translucentOut.colorSpace)
            #expect(opaqueLinear.x <= 1.0 && opaqueLinear.x >= 0.99,
                    "\(viewing): opaque over-range SDR leaked past 1.0: \(opaqueLinear)")
            #expect(translucentLinear.x <= 0.505 && translucentLinear.x >= 0.49,
                    "\(viewing): translucent over-range SDR leaked past premultiplied 0.5: \(translucentLinear)")
            #expect(abs(translucentLinear.y - opaqueLinear.y * 0.5) <= 0.005,
                    "\(viewing): translucent in-range green distorted: \(translucentLinear) vs opaque \(opaqueLinear)")
            #expect(abs(translucentLinear.w - 0.5) <= 0.005,
                    "\(viewing): translucent alpha drifted: \(translucentLinear)")
        }
    }

    @Test(.fastTest) func bt1886ViewerMatchesAStillExportAndFollowsTheSetting() throws {
        let engine = GradeEngine()
        let surface = ViewerSurface(depth: .float16, extendedDynamicRange: false)
        let chart = Self.chart()
        let still = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/synthetic.png"), preset: "custom",
                                                       settings: ["format": "png", "viewing": "bt1886"])
            .resolve(bounds: chart.extent, grade: Grade(), aspect: "keep", ext: "png")
        #expect(still.viewingTransform == .bt1886)
        let rendered = ProductionExport.renderPreview(chart, plan: still, grade: Grade(), engine: engine)
        // What the still file holds (before quantizing) and what the viewer shows for its export preview.
        let file = StillGamutMapping.apply(still.viewingTransform.apply(to: rendered), to: .sRGB)
        let preview = surface.output(rendered, sourceIsHDR: false, exportPlan: still, headroom: 1, viewing: .standard)
        let bounds = CGRect(origin: .zero, size: rendered.extent.size)
        let difference = Self.maximumDifference(preview.image, file, in: bounds, engine: engine)
        // Half-float working values pass through linear light in the still's gamut mapping.
        #expect(difference <= 0.003, "BT.1886 still preview and file differ by \(difference)")
        // Without an export plan the viewer setting chooses; video plans keep the setting too.
        #expect(ViewingTransform.forViewer(.bt1886, exportPlan: nil) == .bt1886)
        #expect(ViewingTransform.forViewer(.standard, exportPlan: still) == .bt1886)
        let video = try Self.videoPlan([:])
        #expect(ViewingTransform.forViewer(.bt1886, exportPlan: video) == .bt1886)
        let grey = Self.patch(SIMD3(repeating: 0.5))
        let standard = Self.value(surface.output(grey, sourceIsHDR: false, exportPlan: nil, headroom: 1, viewing: .standard).image,
                                  engine: engine)
        let reference = Self.value(surface.output(grey, sourceIsHDR: false, exportPlan: nil, headroom: 1, viewing: .bt1886).image,
                                   engine: engine)
        #expect(reference.x < standard.x - 0.03, "BT.1886 shows mid grey darker than the standard transform")

        let suite = "LuttyViewerParity-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ViewingTransform.viewerSetting(defaults) == .standard)
        defaults.set("BT1886", forKey: ViewerSurface.viewingTransformKey)
        #expect(ViewingTransform.viewerSetting(defaults) == .bt1886)
        defaults.set("bogus", forKey: ViewerSurface.viewingTransformKey)
        #expect(ViewingTransform.viewerSetting(defaults) == .standard)
    }

    /// A `high-def-video` plan for a one-second 64x36 clip.
    static func videoPlan(_ settings: [String: String]) throws -> ProductionExport.Plan {
        try ProductionExport.Configuration(source: URL(fileURLWithPath: "/synthetic.mov"), preset: "high-def-video",
                                           settings: settings)
            .resolve(bounds: CGRect(x: 0, y: 0, width: 64, height: 36), grade: Grade(), aspect: "keep", ext: "mov",
                     duration: 1, fps: 30)
    }
    /// A 4x4 patch of working values.
    static func patch(_ rgb: SIMD3<Float>) -> CIImage {
        flatPicture(SIMD3<Double>(rgb), in: CGRect(x: 0, y: 0, width: 4, height: 4))
    }

    /// One pixel in the working space, so there is no colour matching.
    static func value(_ image: CIImage, engine: GradeEngine) -> SIMD3<Float> { engine.readPixel(image) }

    // MARK: Fixtures

    /// Six colour patches over a horizontal ramp, with one-pixel stripes on the right.
    static func chart(width: Int = 64, height: Int = 36) -> CIImage {
        ViewerParityFixtures.chart(width: width, height: height)
    }

    static func plan(width: Int, height: Int, normalizedCrop: CGRect) -> ProductionExport.Plan {
        ViewerParityFixtures.plan(width: width, height: height, normalizedCrop: normalizedCrop)
    }

    static func pixels(_ image: CIImage, in rect: CGRect, engine: GradeEngine) -> [SIMD4<Float>] {
        ViewerParityFixtures.pixels(image, in: rect, engine: engine)
    }

    static func maximumDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        ViewerParityFixtures.maximumDifference(a, b, in: rect, engine: engine)
    }

    static func meanDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        ViewerParityFixtures.meanDifference(a, b, in: rect, engine: engine)
    }

    /// The generated clip: a 64x36 encoded picture whose 56x28 clean aperture sits 2 pixels right of
    /// and below centre (raster x 6..<62, y 6..<34). Outside the aperture is a bright neutral border.
    /// A neutral border differs from the picture in luma only, so 4:2:0 chroma reconstruction cannot
    /// smear it across the aperture edge (a saturated border bleeds one pixel of colour into the
    /// aperture in every decoder). Inside is mid grey with a blue marker in the aperture's top-left
    /// corner, so a flipped or shifted crop shows.
    static let encoded = (width: 64, height: 36)
    static let aperture = CGRect(x: 6, y: 6, width: 56, height: 28)
    /// The aperture in Core Image coordinates (lower-left origin).
    static let apertureInImage = CGRect(x: 6, y: 2, width: 56, height: 28)
    static let marker = 8

    /// Checks a picture of the aperture: nothing of the border on any edge, the marker top left only.
    static func expectApertureOnly(_ image: CIImage, label: String, engine: GradeEngine) {
        let values = pixels(image, in: image.extent, engine: engine)
        let width = Int(image.extent.width)
        let height = Int(image.extent.height)
        guard values.count == width * height, width > marker, height > marker else {
            Issue.record("\(label): unexpected size \(image.extent)")
            return
        }
        // Rendered rows run top-down. Grey renders near 0.43, the border near 0.92.
        func at(_ x: Int, _ y: Int) -> SIMD4<Float> { values[y * width + x] }
        var edge: Float = 0
        for x in 0..<width { for y in [0, height - 1] { edge = max(edge, at(x, y).y) } }
        for y in 0..<height { for x in [0, width - 1] { edge = max(edge, at(x, y).y) } }
        #expect(edge < 0.6, "\(label) shows the border outside the clean aperture (\(edge))")
        let topLeft = at(2, 2)
        #expect(topLeft.z - topLeft.x > 0.4, "\(label): the marker is not top left (\(topLeft))")
        for (x, y) in [(width - 3, 2), (2, height - 3), (width - 3, height - 3)] {
            let corner = at(x, y)
            #expect(abs(corner.z - corner.x) < 0.05 && abs(corner.y - 0.43) < 0.08,
                    "\(label): corner (\(x), \(y)) is \(corner), not grey")
        }
    }

    /// The natural size, preferred transform and decoded frame at `seconds`, read as the viewer reads it.
    static func decodedFrame(_ url: URL, at seconds: Double) async throws
        -> (natural: CGSize, transform: CGAffineTransform, pixels: CVPixelBuffer) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track,
                                              outputSettings: try await GradeEngine.videoPixelSettings(for: track))
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 600), duration: .positiveInfinity)
        #expect(reader.startReading())
        defer { reader.cancelReading() }
        let pixels = try #require(output.copyNextSampleBuffer()?.imageBuffer)
        return (natural, transform, pixels)
    }

    static func writeApertureClip(to url: URL) async throws {
        let (width, height) = encoded
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCleanApertureKey: [
                AVVideoCleanApertureWidthKey: Int(aperture.width), AVVideoCleanApertureHeightKey: Int(aperture.height),
                // Offsets of the aperture centre from the picture centre, x right and y down.
                AVVideoCleanApertureHorizontalOffsetKey: Int(aperture.midX) - width / 2,
                AVVideoCleanApertureVerticalOffsetKey: Int(aperture.midY) - height / 2,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LuttyError.message("Writer did not start.") }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<30 {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < deadline else { throw LuttyError.message("Writer stalled.") }
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw LuttyError.message("Could not allocate a frame.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let inside = aperture.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                    let marked = inside && x < Int(aperture.minX) + marker && y < Int(aperture.minY) + marker
                    let (red, green, blue): (UInt8, UInt8, UInt8) = !inside ? (235, 235, 235)
                        : marked ? (40, 60, 200) : (110, 110, 110)
                    let pixel = base.advanced(by: y * rowBytes + x * 4)
                    pixel[0] = blue
                    pixel[1] = green
                    pixel[2] = red
                    pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)) else {
                throw writer.error ?? LuttyError.message("Could not append a frame.")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? LuttyError.message("Writer did not finish.") }
    }
}
