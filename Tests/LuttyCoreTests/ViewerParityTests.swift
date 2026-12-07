import AVFoundation
import CoreImage
import CoreMedia
import CryptoKit
import CoreVideo
import Foundation
import Testing
import simd
@testable import LuttyCore
@testable import LuttyGeneration

// Viewer and export must render the same pixels. These tests render one frame through the viewer
// recipe (`ViewerRenderFrame`, `VideoFrameGeometry`) and the export recipe (`ProductionExport.render`,
// `ExportVideoSource`) and diff them. Every fixture here is generated in code, so nothing needs
// licence clearance. Real-camera references are opt-in; see `referenceFixturesMatchViewerAndExport`.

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

        for (label, grade) in [("neutral", Grade()), ("picture", picture), ("crop", cropped)] {
            let canvas = grade.cropBounds(in: source.extent)
            let plan = Self.plan(width: Int(canvas.width), height: Int(canvas.height),
                                 normalizedCrop: grade.normalizedCrop(for: source.extent.size))
            let bounds = CGRect(origin: .zero, size: canvas.size)
            let viewer = ViewerRenderFrame(source: source, grade: grade, time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                           usesLanczos: true, exportPlan: nil).image(using: engine)
            let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
            #expect(export.extent == bounds, "\(label)")
            let difference = Self.maximumDifference(viewer, export, in: bounds, engine: engine)
            #expect(difference <= 0.002, "\(label): viewer and export differ by \(difference)")
        }
    }

    @Test(.fastTest) func viewerAndExportDownscaleAStillAlike() {
        let engine = GradeEngine()
        let source = Self.chart()
        var grade = Grade()
        grade.picture.contrast = 0.2
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 18)
        let plan = Self.plan(width: 32, height: 18, normalizedCrop: CropGeometry.full)
        let viewer = ViewerRenderFrame(source: source, grade: grade, time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                       usesLanczos: true, exportPlan: nil).image(using: engine)
        let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
        let difference = Self.maximumDifference(viewer, export, in: bounds, engine: engine)
        #expect(difference <= 0.004, "downscaled viewer and export differ by \(difference)")
    }

    // MARK: Picture placement (plan 57)

    /// A letterboxed viewer frame puts the picture where the anchor says, with the same pixels as export inside it
    /// and the black letterbox outside it, at both tray states: bottom while the tray shows a region, centred when not.
    @Test(.fastTest) func letterboxedViewerPlacesThePictureByItsAnchor() throws {
        let engine = GradeEngine()
        let source = Self.chart()
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 72)
        let plan = Self.plan(width: 64, height: 36, normalizedCrop: CropGeometry.full)
        let export = ProductionExport.render(source, plan: plan, grade: Grade(), engine: engine, opaque: true)
        let placements: [(PictureAnchor, CGFloat)] = [(.bottom, 0), (.center, 18)]
        for (anchor, minY) in placements {
            let viewer = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                           usesLanczos: true, exportPlan: nil, pictureAnchor: anchor).image(using: engine)
            let fit = try #require(PictureFit(extent: source.extent, in: bounds.size, zoom: 1, pan: .zero, anchor: anchor))
            #expect(fit.frame == CGRect(x: 0, y: minY, width: 64, height: 36), "\(anchor)")
            let placed = export.transformed(by: CGAffineTransform(translationX: fit.frame.minX, y: fit.frame.minY))
            let difference = Self.maximumDifference(viewer, placed, in: fit.frame, engine: engine)
            #expect(difference <= 0.002, "\(anchor): viewer and export differ by \(difference)")
            // Above the picture, and below it when centred, is the black letterbox.
            let above = CGRect(x: 0, y: fit.frame.maxY, width: 64, height: bounds.height - fit.frame.maxY)
            #expect(Self.pixels(viewer, in: above, engine: engine).allSatisfy { $0.x + $0.y + $0.z < 0.01 }, "\(anchor)")
            if anchor == .center {
                let below = CGRect(x: 0, y: 0, width: 64, height: fit.frame.minY)
                #expect(Self.pixels(viewer, in: below, engine: engine).allSatisfy { $0.x + $0.y + $0.z < 0.01 })
            }
        }
    }

    /// The Export frame keeps its delivery size (the plan's aspect at its largest, zoom 1, no pan) and moves with the
    /// anchor. Inside it is the export preview, around it a 2-point outline, and beyond that the workspace fill. The
    /// overlay frame in the app's top-left coordinates is the same extent flipped.
    @Test(.fastTest) func letterboxedExportFrameFollowsTheAnchorAndKeepsItsDeliverySize() throws {
        let engine = GradeEngine()
        let source = Self.chart()
        // A 16:9 delivery in a square canvas, so the frame is letterboxed; its pixel size differs from the canvas.
        let plan = Self.plan(width: 32, height: 18, normalizedCrop: CropGeometry.full)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        // The backing colours as `ViewerRenderFrame` makes them, read back the same way as the frame.
        func colour(_ red: Double, _ blue: Double) -> SIMD4<Float> {
            Self.pixels(CIImage(color: CIColor(red: red, green: red, blue: blue)), in: CGRect(x: 0, y: 0, width: 1, height: 1),
                        engine: engine)[0]
        }
        let fill = colour(0.11, 0.12), outline = colour(0.46, 0.48)
        #expect(outline.x > fill.x + 0.1)
        func matches(_ value: SIMD4<Float>, _ expected: SIMD4<Float>) -> Bool {
            simd_reduce_max(simd_abs(SIMD3(value.x, value.y, value.z) - SIMD3(expected.x, expected.y, expected.z))) < 0.01
        }
        let placements: [(PictureAnchor, CGFloat)] = [(.bottom, 0), (.center, 14)]
        for (anchor, minY) in placements {
            let frame = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                          usesLanczos: true, exportPlan: plan, pictureAnchor: anchor)
            let exportFrame = try #require(frame.exportFrame)
            #expect(exportFrame == CGRect(x: 0, y: minY, width: 64, height: 36), "\(anchor)")
            #expect(PictureFit.flipped(exportFrame, height: bounds.height)
                        == CGRect(x: 0, y: anchor == .bottom ? 28 : 14, width: 64, height: 36), "\(anchor)")
            let viewer = frame.image(using: engine)
            // Interior: the export preview at the frame's size, moved to the frame.
            let preview = ProductionExport.renderPreview(source, plan: plan, grade: Grade(), engine: engine,
                                                         size: exportFrame.size)
                .transformed(by: CGAffineTransform(translationX: exportFrame.minX, y: exportFrame.minY))
            let difference = Self.maximumDifference(viewer, preview, in: exportFrame, engine: engine)
            #expect(difference <= 0.002, "\(anchor): export preview differs by \(difference)")
            // Outline: the two rows above the frame; then the workspace fill.
            func sample(_ y: CGFloat) -> SIMD4<Float> {
                Self.pixels(viewer, in: CGRect(x: 32, y: y, width: 1, height: 1), engine: engine)[0]
            }
            #expect(matches(sample(exportFrame.maxY + 1), outline), "\(anchor): outline \(sample(exportFrame.maxY + 1))")
            #expect(matches(sample(exportFrame.maxY + 4), fill), "\(anchor): fill \(sample(exportFrame.maxY + 4))")
            if anchor == .center {
                #expect(matches(sample(exportFrame.minY - 1), outline), "outline below \(sample(exportFrame.minY - 1))")
                #expect(matches(sample(exportFrame.minY - 4), fill), "fill below \(sample(exportFrame.minY - 4))")
            }
        }
        // Without an anchor the frame keeps the bottom placement Multi cells render with, and no plan has no frame.
        let unanchored = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                           usesLanczos: true, exportPlan: plan)
        #expect(unanchored.exportFrame?.minY == 0)
        #expect(ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                  usesLanczos: true, exportPlan: nil).exportFrame == nil)
        // A tall delivery in a wide canvas is pillarboxed, centred across, with no vertical slack to place.
        let tall = Self.plan(width: 18, height: 32, normalizedCrop: CropGeometry.full)
        for anchor in PictureAnchor.allCases {
            let frame = PictureFit.deliveryFrame(width: tall.width, height: tall.height,
                                                 in: CGSize(width: 64, height: 32), anchor: anchor)
            #expect(frame == CGRect(x: 23, y: 0, width: 18, height: 32), "\(anchor)")
        }
        #expect(PictureFit.deliveryFrame(width: 0, height: 18, in: bounds.size, anchor: .center) == nil)
        #expect(PictureFit.deliveryFrame(width: 32, height: 18, in: .zero, anchor: .bottom) == nil)
    }

    /// An explicit Export plan whose delivery aspect differs from the 16:9 source sizes the frame to the delivery
    /// aspect at unit zoom and zero pan, places interior, outline and backing pixels around it, and matches the helper's
    /// flipped app-coordinate rect.
    @Test(.fastTest) func letterboxedExportFrameWithDistinctDeliveryAspectMatchesPixelsAndFlippedExtent() throws {
        let engine = GradeEngine()
        // 64x36 (16:9) source.
        let source = Self.chart()
        func colour(_ red: Double, _ blue: Double) -> SIMD4<Float> {
            Self.pixels(CIImage(color: CIColor(red: red, green: red, blue: blue)),
                        in: CGRect(x: 0, y: 0, width: 1, height: 1), engine: engine)[0]
        }
        let fill = colour(0.11, 0.12), outline = colour(0.46, 0.48)
        func matches(_ value: SIMD4<Float>, _ expected: SIMD4<Float>) -> Bool {
            simd_reduce_max(simd_abs(SIMD3(value.x, value.y, value.z) - SIMD3(expected.x, expected.y, expected.z))) < 0.01
        }

        // 1) Wider delivery aspect (64x24 = 8:3, distinct from 16:9 source) in a 64x64 letterboxed canvas.
        let widePlan = Self.plan(width: 64, height: 24, normalizedCrop: CropGeometry.full)
        let wideBounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        for (anchor, expectedMinY, expectedFlippedMinY) in [(PictureAnchor.bottom, CGFloat(0), CGFloat(40)),
                                                            (.center, 20, 20)] {
            // Non-unit zoom and non-zero pan on the frame must not move the Export delivery box.
            let frame = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: wideBounds, zoom: 2,
                                          pan: CGSize(width: 15, height: -10), usesLanczos: true, exportPlan: widePlan,
                                          pictureAnchor: anchor)
            let exportFrame = try #require(frame.exportFrame)
            #expect(exportFrame == CGRect(x: 0, y: expectedMinY, width: 64, height: 24), "\(anchor)")
            let flipped = PictureFit.flipped(exportFrame, height: wideBounds.height)
            #expect(flipped == CGRect(x: 0, y: expectedFlippedMinY, width: 64, height: 24), "\(anchor)")
            let viewer = frame.image(using: engine)
            let preview = ProductionExport.renderPreview(source, plan: widePlan, grade: Grade(), engine: engine,
                                                         size: exportFrame.size)
                .transformed(by: CGAffineTransform(translationX: exportFrame.minX, y: exportFrame.minY))
            #expect(Self.maximumDifference(viewer, preview, in: exportFrame, engine: engine) <= 0.002, "\(anchor)")
            // Probe interior, outline and backing directly via the flipped app-coordinate rect.
            func sampleYUp(_ y: CGFloat) -> SIMD4<Float> {
                Self.pixels(viewer, in: CGRect(x: 32, y: y, width: 1, height: 1), engine: engine)[0]
            }
            let topInteriorY = wideBounds.height - 1 - flipped.minY
            let bottomInteriorY = wideBounds.height - flipped.maxY
            #expect(!matches(sampleYUp(topInteriorY), outline) && !matches(sampleYUp(topInteriorY), fill), "\(anchor)")
            #expect(!matches(sampleYUp(bottomInteriorY), outline) && !matches(sampleYUp(bottomInteriorY), fill), "\(anchor)")
            #expect(matches(sampleYUp(wideBounds.height - flipped.minY + 1), outline), "\(anchor): top outline")
            #expect(matches(sampleYUp(wideBounds.height - flipped.minY + 4), fill), "\(anchor): top fill")
            if anchor == .center {
                #expect(matches(sampleYUp(wideBounds.height - flipped.maxY - 1), outline), "bottom outline")
                #expect(matches(sampleYUp(wideBounds.height - flipped.maxY - 4), fill), "bottom fill")
            }
        }

        // 2) Portrait delivery aspect (24x32 = 3:4, distinct from 16:9 source) in a 64x48 pillarboxed canvas.
        let portraitPlan = Self.plan(width: 24, height: 32, normalizedCrop: CropGeometry.full)
        let portraitBounds = CGRect(x: 0, y: 0, width: 64, height: 48)
        for anchor in PictureAnchor.allCases {
            let frame = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: portraitBounds, zoom: 1,
                                          pan: .zero, usesLanczos: true, exportPlan: portraitPlan,
                                          pictureAnchor: anchor)
            let exportFrame = try #require(frame.exportFrame)
            #expect(exportFrame == CGRect(x: 14, y: 0, width: 36, height: 48), "\(anchor)")
            #expect(PictureFit.flipped(exportFrame, height: portraitBounds.height) == exportFrame, "\(anchor)")
            let viewer = frame.image(using: engine)
            let preview = ProductionExport.renderPreview(source, plan: portraitPlan, grade: Grade(), engine: engine,
                                                         size: exportFrame.size)
                .transformed(by: CGAffineTransform(translationX: exportFrame.minX, y: exportFrame.minY))
            #expect(Self.maximumDifference(viewer, preview, in: exportFrame, engine: engine) <= 0.002, "\(anchor)")
            func sampleX(_ x: CGFloat) -> SIMD4<Float> {
                Self.pixels(viewer, in: CGRect(x: x, y: 24, width: 1, height: 1), engine: engine)[0]
            }
            #expect(matches(sampleX(exportFrame.minX - 1), outline), "\(anchor): left outline")
            #expect(matches(sampleX(exportFrame.minX - 4), fill), "\(anchor): left fill")
            #expect(matches(sampleX(exportFrame.maxX + 1), outline), "\(anchor): right outline")
            #expect(matches(sampleX(exportFrame.maxX + 4), fill), "\(anchor): right fill")
        }
    }

    /// Lanczos downscaling via `ViewerRenderFrame.placeDownscaled` places a translated `CIImage` extent onto
    /// `fit.frame` rather than double-applying `fit.transform.tx/ty` after `PreviewMedia.downscale` re-aligns to zero.
    @Test(.fastTest) func lanczosDownscaledViewerPlacesTranslatedExtentLikeZeroOriginCopy() throws {
        let engine = GradeEngine()
        func swatch(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, in rect: CGRect) -> CIImage {
            CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: GradeEngine.rec709)!).cropped(to: rect)
        }
        // 64×36 four-quadrant image at (0, 0), and the same pixels translated to (13, -7).
        let zero = swatch(0.85, 0.15, 0.15, in: CGRect(x: 0, y: 0, width: 32, height: 18))
            .composited(over: swatch(0.15, 0.80, 0.20, in: CGRect(x: 32, y: 0, width: 32, height: 18)))
            .composited(over: swatch(0.15, 0.25, 0.85, in: CGRect(x: 0, y: 18, width: 32, height: 18)))
            .composited(over: swatch(0.90, 0.85, 0.15, in: CGRect(x: 32, y: 18, width: 32, height: 18)))
        let translated = zero.transformed(by: CGAffineTransform(translationX: 13, y: -7))
        #expect(translated.extent == CGRect(x: 13, y: -7, width: 64, height: 36))
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 36)
        let black = CIImage(color: .black).cropped(to: bounds)
        for (anchor, expectedMinY) in [(PictureAnchor.bottom, CGFloat(0)), (.center, 9)] {
            let fit = try #require(PictureFit(extent: translated.extent, in: bounds.size, zoom: 1, pan: .zero,
                                              anchor: anchor))
            let expectedFrame = CGRect(x: 0, y: expectedMinY, width: 32, height: 18)
            #expect(fit.scale == 0.5 && fit.frame == expectedFrame, "\(anchor)")
            // Precondition: `transform.tx/ty` differs from `frame.minX/minY` because `translated` has non-zero origin.
            #expect(fit.transform.tx == -6.5 && fit.transform.ty == expectedMinY + 3.5, "\(anchor)")

            let placed = ViewerRenderFrame.placeDownscaled(translated, fit: fit)
            #expect(placed.extent == expectedFrame, "\(anchor): got \(placed.extent)")
            let composited = placed.composited(over: black).cropped(to: bounds)

            let zeroFit = try #require(PictureFit(extent: zero.extent, in: bounds.size, zoom: 1, pan: .zero,
                                                  anchor: anchor))
            let zeroComposited = ViewerRenderFrame.placeDownscaled(zero, fit: zeroFit)
                .composited(over: black).cropped(to: bounds)
            #expect(Self.maximumDifference(composited, zeroComposited, in: bounds, engine: engine) <= 0.002,
                    "\(anchor)")

            // Compare outer corners, quadrant interiors and letterbox against `engine.viewport`.
            let viewport = engine.viewport(translated, size: bounds.size, zoom: 1, pan: .zero, anchor: anchor)
            let probes = [
                CGPoint(x: 0, y: expectedMinY), CGPoint(x: 31, y: expectedMinY),
                CGPoint(x: 0, y: expectedMinY + 17), CGPoint(x: 31, y: expectedMinY + 17),
                CGPoint(x: 7, y: expectedMinY + 4), CGPoint(x: 24, y: expectedMinY + 4),
                CGPoint(x: 7, y: expectedMinY + 13), CGPoint(x: 24, y: expectedMinY + 13),
            ]
            for point in probes {
                let sample = CGRect(origin: point, size: CGSize(width: 1, height: 1))
                let diff = Self.maximumDifference(composited, viewport, in: sample, engine: engine)
                #expect(diff <= 0.002, "\(anchor) probe \(point): diff \(diff)")
            }
            let above = CGRect(x: 0, y: expectedFrame.maxY, width: 32, height: bounds.height - expectedFrame.maxY)
            #expect(Self.pixels(composited, in: above, engine: engine).allSatisfy { $0.x + $0.y + $0.z < 0.01 },
                    "\(anchor): non-black above frame")
            if anchor == .center {
                let below = CGRect(x: 0, y: 0, width: 32, height: expectedFrame.minY)
                #expect(Self.pixels(composited, in: below, engine: engine).allSatisfy { $0.x + $0.y + $0.z < 0.01 },
                        "non-black below frame")
            }
        }
    }

    /// Odd-viewport Lanczos downscale lands on exact whole device pixels with zero edge-alpha bleed and matches
    /// both its zero-origin copy and `GradeEngine.viewport`.
    @Test(.fastTest) func oddViewportLanczosDownscaleHasZeroEdgeBleedAndMatchesViewport() throws {
        let engine = GradeEngine()
        let red = SIMD3<Float>(0.9, 0.05, 0.05)
        let zero = CIImage(color: CIColor(red: CGFloat(red.x), green: CGFloat(red.y), blue: CGFloat(red.z),
                                          colorSpace: GradeEngine.rec709)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let translated = zero.transformed(by: CGAffineTransform(translationX: 13, y: -7))
        let bounds = CGRect(x: 0, y: 0, width: 53, height: 49)
        let black = CIImage(color: .black).cropped(to: bounds)
        for (anchor, expectedMinY) in [(PictureAnchor.bottom, CGFloat(0)), (.center, 9)] {
            let fit = try #require(PictureFit(extent: translated.extent, in: bounds.size, zoom: 1, pan: .zero,
                                              anchor: anchor))
            let expectedFrame = CGRect(x: 0, y: expectedMinY, width: 53, height: 30)
            #expect(fit.frame == expectedFrame && fit.frame == fit.frame.integral, "\(anchor): \(fit.frame)")

            let placed = ViewerRenderFrame.placeDownscaled(translated, fit: fit)
            #expect(placed.extent == expectedFrame, "\(anchor): \(placed.extent)")
            let composited = placed.composited(over: black).cropped(to: bounds)

            let zeroFit = try #require(PictureFit(extent: zero.extent, in: bounds.size, zoom: 1, pan: .zero,
                                                  anchor: anchor))
            let zeroComposited = ViewerRenderFrame.placeDownscaled(zero, fit: zeroFit)
                .composited(over: black).cropped(to: bounds)
            #expect(Self.maximumDifference(composited, zeroComposited, in: bounds, engine: engine) <= 0.002,
                    "\(anchor)")

            let viewport = engine.viewport(translated, size: bounds.size, zoom: 1, pan: .zero, anchor: anchor)
            #expect(Self.maximumDifference(composited, viewport, in: bounds, engine: engine) <= 0.002,
                    "\(anchor)")

            // Outermost picture rows and columns carry pure red with zero dark edge-alpha seam.
            let edgeRows = [expectedFrame.minY, expectedFrame.maxY - 1]
            for y in edgeRows {
                let row = Self.pixels(composited, in: CGRect(x: 0, y: y, width: bounds.width, height: 1), engine: engine)
                #expect(row.allSatisfy { simd_reduce_max(simd_abs(SIMD3($0.x, $0.y, $0.z) - red)) <= 0.004 },
                        "\(anchor) edge row \(y)")
            }
            for x in [CGFloat(0), bounds.width - 1] {
                let column = Self.pixels(composited, in: CGRect(x: x, y: expectedFrame.minY, width: 1,
                                                                height: expectedFrame.height), engine: engine)
                #expect(column.allSatisfy { simd_reduce_max(simd_abs(SIMD3($0.x, $0.y, $0.z) - red)) <= 0.004 },
                        "\(anchor) edge col \(x)")
            }

            // Adjacent letterbox rows are pure black.
            let aboveRow = Self.pixels(composited, in: CGRect(x: 0, y: expectedFrame.maxY, width: bounds.width, height: 1),
                                       engine: engine)
            #expect(aboveRow.allSatisfy { $0.x + $0.y + $0.z < 0.01 }, "\(anchor) row above frame")
            if anchor == .center {
                let belowRow = Self.pixels(composited, in: CGRect(x: 0, y: expectedFrame.minY - 1, width: bounds.width,
                                                                  height: 1), engine: engine)
                #expect(belowRow.allSatisfy { $0.x + $0.y + $0.z < 0.01 }, "row below frame")
            }
        }
    }

    /// Odd-viewport Export Preview keeps whole-pixel parity with `ProductionExport.fittedRect`, eliminates outline
    /// bleed on interior edges, and scales the 2 pt outline and 12 pt transparency checkerboard by `backingScale`.
    @Test(.fastTest) func oddViewportExportPreviewMatchesWholePixelsAndScalesOutlineAndCheckerboard() throws {
        let engine = GradeEngine()
        let red = SIMD3<Float>(0.9, 0.05, 0.05)
        let source = CIImage(color: CIColor(red: CGFloat(red.x), green: CGFloat(red.y), blue: CGFloat(red.z),
                                            colorSpace: GradeEngine.rec709)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let plan = Self.plan(width: 32, height: 18, normalizedCrop: CropGeometry.full)
        let bounds = CGRect(x: 0, y: 0, width: 63, height: 66)

        func colour(_ red: Double, _ blue: Double) -> SIMD4<Float> {
            Self.pixels(CIImage(color: CIColor(red: red, green: red, blue: blue)),
                        in: CGRect(x: 0, y: 0, width: 1, height: 1), engine: engine)[0]
        }
        let fill = colour(0.11, 0.12), outline = colour(0.46, 0.48)
        func matches(_ value: SIMD4<Float>, _ expected: SIMD4<Float>, tolerance: Float = 0.01) -> Bool {
            simd_reduce_max(simd_abs(SIMD3(value.x, value.y, value.z) - SIMD3(expected.x, expected.y, expected.z)))
                <= tolerance
        }

        // Large odd viewport sanity check: 977×801 produces whole-pixel delivery & fittedRect.
        let retinaDelivery = try #require(PictureFit.deliveryFrame(width: 1920, height: 1080,
                                                                   in: CGSize(width: 977, height: 801),
                                                                   anchor: .center))
        #expect(retinaDelivery == CGRect(x: 0, y: 125, width: 977, height: 550))
        #expect(ProductionExport.fittedRect(for: CGSize(width: 1920, height: 1080),
                                            in: CGRect(origin: .zero, size: retinaDelivery.size))
                == CGRect(x: 0, y: 0, width: 977, height: 550))

        for (anchor, expectedMinY) in [(PictureAnchor.bottom, CGFloat(0)), (.center, 15)] {
            let frame1x = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1,
                                            pan: .zero, usesLanczos: true, exportPlan: plan, pictureAnchor: anchor,
                                            backingScale: 1)
            let exportFrame = try #require(frame1x.exportFrame)
            let expected = CGRect(x: 0, y: expectedMinY, width: 63, height: 35)
            #expect(exportFrame == expected && exportFrame == exportFrame.integral, "\(anchor): \(exportFrame)")
            #expect(ProductionExport.fittedRect(for: source.extent.size,
                                                in: CGRect(origin: .zero, size: exportFrame.size))
                    == CGRect(origin: .zero, size: expected.size), "\(anchor)")

            let viewer1x = frame1x.image(using: engine)
            for y in [exportFrame.minY, exportFrame.maxY - 1] {
                let row = Self.pixels(viewer1x, in: CGRect(x: 0, y: y, width: bounds.width, height: 1), engine: engine)
                #expect(row.allSatisfy { simd_reduce_max(simd_abs(SIMD3($0.x, $0.y, $0.z) - red)) <= 0.004 },
                        "\(anchor) interior row \(y) bled outline")
            }
            for x in [CGFloat(0), bounds.width - 1] {
                let col = Self.pixels(viewer1x, in: CGRect(x: x, y: exportFrame.minY, width: 1,
                                                           height: exportFrame.height), engine: engine)
                #expect(col.allSatisfy { simd_reduce_max(simd_abs(SIMD3($0.x, $0.y, $0.z) - red)) <= 0.004 },
                        "\(anchor) interior col \(x) bled outline")
            }
        }

        // Backing scale 1× (2 px outline) vs 2× (4 px outline) on `.center` (`exportFrame = (0, 15, 63, 35)`).
        func sampleRow(_ image: CIImage, _ y: CGFloat) -> SIMD4<Float> {
            Self.pixels(image, in: CGRect(x: 31, y: y, width: 1, height: 1), engine: engine)[0]
        }
        let viewer1x = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1,
                                         pan: .zero, usesLanczos: true, exportPlan: plan, pictureAnchor: .center,
                                         backingScale: 1).image(using: engine)
        for y in [CGFloat(13), 14, 50, 51] { #expect(matches(sampleRow(viewer1x, y), outline), "1x outline y=\(y)") }
        for y in [CGFloat(12), 52] { #expect(matches(sampleRow(viewer1x, y), fill), "1x fill y=\(y)") }

        let viewer2x = ViewerRenderFrame(source: source, grade: Grade(), time: nil, bounds: bounds, zoom: 1,
                                         pan: .zero, usesLanczos: true, exportPlan: plan, pictureAnchor: .center,
                                         backingScale: 2).image(using: engine)
        for y in [CGFloat(11), 12, 13, 14, 50, 51, 52, 53] {
            #expect(matches(sampleRow(viewer2x, y), outline), "2x outline y=\(y)")
        }
        for y in [CGFloat(10), 54] { #expect(matches(sampleRow(viewer2x, y), fill), "2x fill y=\(y)") }

        // Transparency checkerboard pitch scales from 12 px (1×) to 24 px (2×) and aligns to `frame.origin` on both axes.
        let clearSource = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let alphaPlan = ProductionExport.Plan(
            width: 32, height: 18, crop: CGRect(x: 0, y: 0, width: 32, height: 18),
            normalizedCrop: CropGeometry.full, codec: "png", container: "png", backend: "coreimage",
            preservesAlpha: true, jpegBackground: nil, framesPerSecond: nil, frameRate: nil,
            regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
            jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
        )
        let alpha1x = ViewerRenderFrame(source: clearSource, grade: Grade(), time: nil, bounds: bounds, zoom: 1,
                                        pan: .zero, usesLanczos: true, exportPlan: alphaPlan, pictureAnchor: .center,
                                        backingScale: 1).image(using: engine)
        let alpha2x = ViewerRenderFrame(source: clearSource, grade: Grade(), time: nil, bounds: bounds, zoom: 1,
                                        pan: .zero, usesLanczos: true, exportPlan: alphaPlan, pictureAnchor: .center,
                                        backingScale: 2).image(using: engine)
        func sampleAt(_ image: CIImage, _ x: CGFloat, _ y: CGFloat) -> SIMD4<Float> {
            Self.pixels(image, in: CGRect(x: x, y: y, width: 1, height: 1), engine: engine)[0]
        }
        // Letterboxed `.center` has `frame.origin == (0, 15)` (not a multiple of 12 or 24 on Y).
        #expect(matches(sampleAt(alpha1x, 0, 15), sampleAt(alpha1x, 11, 15)), "1x same checker cell along X")
        #expect(!matches(sampleAt(alpha1x, 0, 15), sampleAt(alpha1x, 12, 15)), "1x checker flips at 12 px along X")
        #expect(matches(sampleAt(alpha1x, 0, 15), sampleAt(alpha1x, 0, 26)), "1x same checker cell along Y from minY=15")
        #expect(!matches(sampleAt(alpha1x, 0, 15), sampleAt(alpha1x, 0, 27)), "1x checker flips at minY+12 along Y")
        #expect(matches(sampleAt(alpha2x, 0, 15), sampleAt(alpha2x, 23, 15)), "2x same checker cell along X")
        #expect(!matches(sampleAt(alpha2x, 0, 15), sampleAt(alpha2x, 24, 15)), "2x checker flips at 24 px along X")
        #expect(matches(sampleAt(alpha2x, 0, 15), sampleAt(alpha2x, 0, 38)), "2x same checker cell along Y from minY=15")
        #expect(!matches(sampleAt(alpha2x, 0, 15), sampleAt(alpha2x, 0, 39)), "2x checker flips at minY+24 along Y")

        // Pillarboxed Export Preview has `frame.minX == 22 > 0` (not a multiple of 12 or 24 on X).
        let pillarBounds = CGRect(x: 0, y: 0, width: 90, height: 60)
        let pillarPlan = ProductionExport.Plan(
            width: 30, height: 40, crop: CGRect(x: 0, y: 0, width: 30, height: 40),
            normalizedCrop: CropGeometry.full, codec: "png", container: "png", backend: "coreimage",
            preservesAlpha: true, jpegBackground: nil, framesPerSecond: nil, frameRate: nil,
            regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
            jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
        )
        let pillarFrame1x = ViewerRenderFrame(source: clearSource, grade: Grade(), time: nil, bounds: pillarBounds,
                                              zoom: 1, pan: .zero, usesLanczos: true, exportPlan: pillarPlan,
                                              pictureAnchor: .center, backingScale: 1)
        let pillarExport = try #require(pillarFrame1x.exportFrame)
        #expect(pillarExport == CGRect(x: 22, y: 0, width: 45, height: 60))
        let pillar1x = pillarFrame1x.image(using: engine)
        let pillar2x = ViewerRenderFrame(source: clearSource, grade: Grade(), time: nil, bounds: pillarBounds,
                                         zoom: 1, pan: .zero, usesLanczos: true, exportPlan: pillarPlan,
                                         pictureAnchor: .center, backingScale: 2).image(using: engine)
        #expect(matches(sampleAt(pillar1x, 22, 0), sampleAt(pillar1x, 33, 0)), "1x pillar same cell along X from minX=22")
        #expect(!matches(sampleAt(pillar1x, 22, 0), sampleAt(pillar1x, 34, 0)), "1x pillar flips at minX+12")
        #expect(matches(sampleAt(pillar1x, 22, 0), sampleAt(pillar1x, 22, 11)), "1x pillar same cell along Y")
        #expect(!matches(sampleAt(pillar1x, 22, 0), sampleAt(pillar1x, 22, 12)), "1x pillar flips at minY+12")
        #expect(matches(sampleAt(pillar2x, 22, 0), sampleAt(pillar2x, 45, 0)), "2x pillar same cell along X from minX=22")
        #expect(!matches(sampleAt(pillar2x, 22, 0), sampleAt(pillar2x, 46, 0)), "2x pillar flips at minX+24")
        #expect(matches(sampleAt(pillar2x, 22, 0), sampleAt(pillar2x, 22, 23)), "2x pillar same cell along Y")
        #expect(!matches(sampleAt(pillar2x, 22, 0), sampleAt(pillar2x, 22, 24)), "2x pillar flips at minY+24")
    }

    // MARK: Video geometry

    @Test(.fastTest) func viewerPlacesCleanApertureAndNaturalSizeLikeExport() {
        // A 64x36 decoded buffer with a centred 60x32 clean aperture and a red 2-pixel border outside it.
        let decoded = CGRect(x: 0, y: 0, width: 64, height: 36)
        let aperture = CGRect(x: 2, y: 2, width: 60, height: 32)
        let picture = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: aperture)
            .composited(over: CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: decoded))
        let engine = GradeEngine()

        // Landscape at natural size.
        let landscape = VideoFrameGeometry(naturalSize: CGSize(width: 60, height: 32), orientation: .identity)
        let placed = landscape.present(picture, cleanRect: aperture)
        #expect(placed.extent == CGRect(x: 0, y: 0, width: 60, height: 32))
        #expect(Self.reddest(placed, engine: engine) < 0.05, "the clean aperture border is visible")

        // Rotated a quarter turn, as a portrait phone clip's preferred transform does.
        let quarterTurn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0)
        let portrait = VideoFrameGeometry(naturalSize: CGSize(width: 60, height: 32), orientation: quarterTurn)
        #expect(portrait.bounds == CGRect(x: 0, y: 0, width: 32, height: 60))
        let turned = portrait.present(picture, cleanRect: aperture)
        #expect(turned.extent == portrait.bounds)
        #expect(Self.reddest(turned, engine: engine) < 0.05)

        // Anamorphic: natural size wider than the aperture, so the picture is stretched, not letterboxed.
        let anamorphic = VideoFrameGeometry(naturalSize: CGSize(width: 80, height: 32), orientation: .identity)
        let stretched = anamorphic.present(picture, cleanRect: aperture)
        #expect(stretched.extent == CGRect(x: 0, y: 0, width: 80, height: 32))
        #expect(Self.reddest(stretched, engine: engine) < 0.05)

        // The previous viewer path oriented the whole buffer and showed the border.
        let previous = picture.transformed(by: .identity)
        #expect(previous.extent.size != placed.extent.size)
    }

    @Test(.fastTest) func viewerGeometryReadsTheBufferCleanAperture() throws {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        #expect(CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        let aperture: [CFString: Any] = [
            kCVImageBufferCleanApertureWidthKey: 60, kCVImageBufferCleanApertureHeightKey: 32,
            kCVImageBufferCleanApertureHorizontalOffsetKey: 0, kCVImageBufferCleanApertureVerticalOffsetKey: 0,
        ]
        CVBufferSetAttachment(pixels, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        #expect(CVImageBufferGetCleanRect(pixels) == CGRect(x: 2, y: 2, width: 60, height: 32))
        let geometry = VideoFrameGeometry(naturalSize: CGSize(width: 60, height: 32), orientation: .identity)
        let placed = geometry.present(pixels, using: GradeEngine(), input: .display)
        #expect(placed.extent == geometry.bounds)
    }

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
        let (exportNatural, exportTransform, exportPixels) = try await Self.decodedFrame(output, at: 0.5)
        #expect(exportNatural == Self.aperture.size)
        let exported = VideoFrameGeometry(naturalSize: exportNatural, orientation: exportTransform)
            .present(exportPixels, using: engine, input: .display)
        #expect(exported.extent == canvas)
        Self.expectApertureOnly(exported, label: "export", engine: engine)
        let mean = Self.meanDifference(viewer, exported, in: canvas, engine: engine)
        #expect(mean <= 0.01, "viewer and exported file differ by \(mean) on average")
    }

    @Test(.tags(.media), .mediaTest) func frameReadersCaptureAndReferencesShowOnlyTheCleanAperture() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyFrameAperture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appending(path: "aperture.mov")
        try await Self.writeApertureClip(to: clip)
        let engine = GradeEngine()
        let canvas = CGRect(origin: .zero, size: Self.aperture.size)

        // The export the readers must agree with, decoded and placed as the viewer places it.
        let output = directory.appending(path: "export.mov")
        try await ProductionExport.run(source: clip, grade: Grade(), destination: output, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: [:])
        let (exportNatural, exportTransform, exportPixels) = try await Self.decodedFrame(output, at: 0.5)
        let exported = VideoFrameGeometry(naturalSize: exportNatural, orientation: exportTransform)
            .present(exportPixels, using: engine, input: .display)
        #expect(exported.extent == canvas)

        // Every reader of displayable source pixels: the timeline (scrubbing, edits, capture, references),
        // the URL frame reader (Style Auto, CLI first frames) and frame capture with its grade.
        let timeline = try await VideoFrameTimeline.load(from: clip).frame(at: 0.5, input: .display).image
        let urlFrame = try await engine.videoFrame(from: clip, at: 0.5, input: .display).image
        let first = try await engine.firstVideoFrame(from: clip, input: .display)
        let captured = try await engine.captureVideoFrame(from: clip, at: 0.5, with: Grade()).image
        let reference = try await GenerationMedia.renderedFrame(clip, frame: .init(seconds: 0.5), engine: engine)
        for (label, image) in [("timeline", timeline), ("URL frame", urlFrame), ("first frame", first),
                               ("capture", captured), ("Generation reference", reference)] {
            #expect(image.extent == canvas, "\(label) extent \(image.extent)")
            Self.expectApertureOnly(image, label: label, engine: engine)
        }
        // ProRes decodes as 4:2:2 against the source's 4:2:0, so compare means, as the viewer test does.
        for (label, image) in [("capture", captured), ("Generation reference", reference)] {
            let mean = Self.meanDifference(image, exported, in: canvas, engine: engine)
            #expect(mean <= 0.01, "\(label) and the decoded export differ by \(mean) on average")
        }

        // The CLI's legacy direct export places the aperture the same way.
        let direct = directory.appending(path: "direct.mp4")
        try await engine.exportVideo(from: clip, with: Grade(), to: direct, maximumDuration: 1)
        let (directNatural, directTransform, directPixels) = try await Self.decodedFrame(direct, at: 0.5)
        let decodedDirect = VideoFrameGeometry(naturalSize: directNatural, orientation: directTransform)
            .present(directPixels, using: engine, input: .display)
        #expect(decodedDirect.extent == canvas)
        Self.expectApertureOnly(decodedDirect, label: "direct export", engine: engine)
    }

    // MARK: Display output

    @Test(.fastTest) func edrViewerShowsTheLightAnHLGExportEncodes() {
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
    }

    @Test(.fastTest) func edrViewerClampsToHeadroomAlongTheHueLine() {
        let engine = GradeEngine()
        let edr = ViewerSurface(depth: .float16, extendedDynamicRange: true)
        let working = SIMD3<Float>(1, 0.95, 0.7)
        let unclamped = Self.value(edr.output(Self.patch(working), sourceIsHDR: true, exportPlan: nil, headroom: 16,
                                              viewing: .standard).image, engine: engine)
        #expect(unclamped.max() > 2)
        let clamped = Self.value(edr.output(Self.patch(working), sourceIsHDR: true, exportPlan: nil, headroom: 2,
                                            viewing: .standard).image, engine: engine)
        #expect(abs(clamped.max() - 2) < 0.01)
        let expected = ViewerHeadroom.clamp(unclamped, to: 2)
        #expect(simd_reduce_max(simd_abs(clamped - expected)) < 0.01, "\(clamped) vs \(expected)")
        // Ratios between channels survive, so the hue does not shift as it would with a per-channel clip.
        #expect(abs(clamped.z / clamped.x - unclamped.z / unclamped.x) < 0.01)
        // A display without headroom still shows SDR white at 1.0.
        let sdrScreen = Self.value(edr.output(Self.patch(working), sourceIsHDR: true, exportPlan: nil, headroom: 0.5,
                                              viewing: .standard).image, engine: engine)
        #expect(abs(sdrScreen.max() - 1) < 0.01)
        #expect(ViewerSurface.quantizedHeadroom(3.337) == 3.3 && ViewerSurface.quantizedHeadroom(.nan) == 1)
    }

    @Test(.fastTest) func mixedHDRAndSDRCompositePreservesBothHalvesOnEDRSurface() {
        let engine = GradeEngine()
        let edr = ViewerSurface(depth: .float16, extendedDynamicRange: true)
        let leftRect = CGRect(x: 0, y: 0, width: 4, height: 4)
        let rightRect = CGRect(x: 4, y: 0, width: 4, height: 4)
        let combinedBounds = CGRect(x: 0, y: 0, width: 8, height: 4)

        func swatch(_ rgb: SIMD3<Float>, in rect: CGRect) -> CIImage {
            CIImage(color: CIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z),
                                   colorSpace: GradeEngine.rec709)!).cropped(to: rect)
        }
        func sample(_ image: CIImage, x: CGFloat, colorSpace: CGColorSpace) -> SIMD3<Float> {
            var pixel = [Float](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { buffer in
                engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                                      bounds: CGRect(x: x, y: 1, width: 1, height: 1), format: .RGBAf,
                                      colorSpace: colorSpace)
            }
            return SIMD3(pixel[0], pixel[1], pixel[2])
        }

        let sdrColor = SIMD3<Float>(0.6, 0.45, 0.3)
        let sdrPatch = swatch(sdrColor, in: leftRect)
        let hdrPeakPatch = swatch(.one, in: rightRect)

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
            let compositeSDR = sample(output.image, x: 1, colorSpace: output.colorSpace)
            let soloSDR = sample(solo.image, x: 1, colorSpace: solo.colorSpace)
            #expect(simd_reduce_max(simd_abs(compositeSDR - soloSDR)) <= 0.003,
                    "\(viewing): composite SDR \(compositeSDR) vs solo \(soloSDR)")

            // Adjacent HDR half restores peak white (~4.93× SDR white) at headroom 16.
            let compositeHDR = sample(output.image, x: 5, colorSpace: output.colorSpace)
            let expectedPeak = HDRToneMapping.peakNits / HDRToneMapping.referenceWhiteNits
            #expect(abs(compositeHDR.x - expectedPeak) < 0.03, "\(viewing): HDR peak \(compositeHDR)")
        }

        // Headroom clamping applies to the HDR half without pushing SDR white past 1.0.
        let sdrWhite = edr.preparedForComposite(swatch(.one, in: leftRect), sourceIsHDR: false, headroom: 2,
                                                viewing: .standard, compositeIsHDR: true)
        let hdrClamped = edr.preparedForComposite(swatch(SIMD3<Float>(1, 0.95, 0.7), in: rightRect),
                                                  sourceIsHDR: true, headroom: 2, viewing: .standard,
                                                  compositeIsHDR: true)
        let clampedOutput = edr.compositeOutput(hdrClamped.composited(over: sdrWhite).cropped(to: combinedBounds),
                                                compositeIsHDR: true)
        let sdrWhitePixel = sample(clampedOutput.image, x: 1, colorSpace: clampedOutput.colorSpace)
        let hdrClampedPixel = sample(clampedOutput.image, x: 5, colorSpace: clampedOutput.colorSpace)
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
                let guardedPixel = sample(guardedOutput.image, x: 1, colorSpace: guardedOutput.colorSpace)
                let soloPixel = sample(solo.image, x: 1, colorSpace: solo.colorSpace)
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
            var pixel = SIMD4<Float>.zero
            withUnsafeMutableBytes(of: &pixel) { buffer in
                engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                                      bounds: CGRect(x: x, y: 1, width: 1, height: 1), format: .RGBAf,
                                      colorSpace: colorSpace)
            }
            return pixel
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

    @Test(.fastTest) func sdrDeliveriesAndStillsPreviewAsSDROnAnEDRSurface() throws {
        let engine = GradeEngine()
        let edr = ViewerSurface(depth: .float16, extendedDynamicRange: true)
        let hlg = try Self.videoPlan(["dynamicRange": "hlg"])
        let sdr = try Self.videoPlan([:])
        #expect(hlg.dynamicRange == .hlg && sdr.dynamicRange == .sdr)
        #expect(edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: hlg))
        #expect(!edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: sdr))
        // A still taken from an HDR clip is an SDR file.
        let still = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/synthetic.png"),
                                                       preset: "high-def-image", settings: [:])
            .resolve(bounds: CGRect(x: 0, y: 0, width: 64, height: 36), grade: Grade(), aspect: "keep", ext: "tiff")
        #expect(!edr.showsHighDynamicRange(sourceIsHDR: true, exportPlan: still))
        // The SDR delivery preview is the working picture matched to the layer and clamped, like the SDR file.
        let working = SIMD3<Float>(0.6, 0.5, 0.4)
        let output = edr.output(Self.patch(working), sourceIsHDR: true, exportPlan: sdr, headroom: 16, viewing: .standard)
        #expect(!output.isHighDynamicRange && output.isClamped)
        #expect(output.colorSpace.name == CGColorSpace.extendedLinearSRGB)
        let shown = Self.value(output.image, engine: engine, colorSpace: GradeEngine.rec709)
        #expect(simd_reduce_max(simd_abs(shown - working)) < 0.002)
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

    @Test(.fastTest) func taggedAppleLogBecomesTheDefaultUnlessAnInputIsInherited() {
        let clip = URL(fileURLWithPath: "/Volumes/Card/IMG_\(UUID().uuidString).mov")
        let still = URL(fileURLWithPath: "/Volumes/Card/IMG_0001.heic")
        // Before the clip has been opened nothing is known, so the name-based default applies.
        #expect(PreviewMedia.defaultInput(for: clip, inherited: nil) == .display)
        #expect(PreviewMedia.defaultInput(for: clip, inherited: nil, detected: .some(.appleLog)) == .appleLog)
        #expect(PreviewMedia.defaultInput(for: clip, inherited: .slog3Cine, detected: .some(.appleLog)) == .slog3Cine)
        #expect(PreviewMedia.defaultInput(for: clip, inherited: .display, detected: .some(.appleLog)) == .display,
                "an explicit inherited input wins over the camera tag")
        #expect(PreviewMedia.defaultInput(for: still, inherited: nil, detected: .some(.appleLog)) == .display)

        let tags = PreviewMedia.CameraLogTags.shared
        #expect(tags.profile(for: clip) == nil)
        #expect(tags.record(.appleLog, for: clip))
        #expect(!tags.record(.appleLog, for: clip))
        #expect(tags.profile(for: clip) == .some(.appleLog))
        // Once recorded, library defaults (which do not pass `detected`) agree with the viewer.
        #expect(PreviewMedia.defaultInput(for: clip, inherited: nil) == .appleLog)
        #expect(PreviewMedia.defaultInput(for: clip, inherited: .display) == .display)
        #expect(tags.record(nil, for: clip))
        #expect(PreviewMedia.defaultInput(for: clip, inherited: nil) == .display)
    }

    @Test(.fastTest) func appleLogTagIsReadFromFormatDescriptions() throws {
        func description(log: String?) throws -> CMFormatDescription {
            var extensions: [CFString: Any] = [:]
            if #available(macOS 14.2, *), let log {
                extensions[kCMFormatDescriptionExtension_LogTransferFunction] = log
            }
            var format: CMFormatDescription?
            let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_AppleProRes422,
                                                        width: 64, height: 36, extensions: extensions as CFDictionary,
                                                        formatDescriptionOut: &format)
            #expect(status == noErr)
            return try #require(format)
        }
        guard #available(macOS 14.2, *) else { return }
        let tagged = try description(log: kCMFormatDescriptionLogTransferFunction_AppleLog as String)
        #expect(GradeEngine.detectedLogProfile(in: [tagged]) == .appleLog)
        #expect(GradeEngine.detectedLogProfile(in: [try description(log: nil)]) == nil)
        let clip = URL(fileURLWithPath: "/Volumes/Card/IMG_\(UUID().uuidString).mov")
        #expect(PreviewMedia.CameraLogTags.shared.record([tagged], for: clip) == .appleLog)
        #expect(PreviewMedia.defaultInput(for: clip, inherited: nil) == .appleLog)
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
        let color = CIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), colorSpace: GradeEngine.rec709)!
        return CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
    }

    /// One pixel rendered with `colorSpace` (default: the working space, so no colour matching).
    static func value(_ image: CIImage, engine: GradeEngine, colorSpace: CGColorSpace = GradeEngine.rec709) -> SIMD3<Float> {
        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                                  bounds: CGRect(x: 1, y: 1, width: 1, height: 1), format: .RGBAf, colorSpace: colorSpace)
        }
        return SIMD3(pixel[0], pixel[1], pixel[2])
    }

    // MARK: Real-camera references (opt-in)

    /// Set `LUTTY_REFERENCE_FIXTURES` to a manifest file, or to a folder holding `manifest.json`. The repo's
    /// manifest is `Samples/reference-fixtures.json`; run `Scripts/fetch-samples.sh` first for the a7 IV RAW.
    /// `{"fixtures": [{"file": "Media/a.ARW", "licence": "…", "source": "…", "origin": "camera-original",
    ///   "sha256": "…", "time": 0.5}]}`. Files resolve relative to the manifest. Entries without a licence are
    /// refused, and a listed SHA-256 must match, so a substituted or damaged file fails instead of measuring.
    ///
    /// RAW stills compare the viewer's cached preview with the full-resolution export at preview size. The plain
    /// mean bounds fine detail, where two valid downsamplers of one full development already differ by about
    /// 0.020 on the a7 IV foliage, so both sides here use Lanczos. The mean after a 2-pixel blur bounds tone and
    /// colour drift; its floor between those downsamplers is 0.0016. `Scripts/raw-preview-parity.swift` measures both.
    @Test(.tags(.media), .mediaTest,
          .enabled(if: ProcessInfo.processInfo.environment["LUTTY_REFERENCE_FIXTURES"] != nil))
    func referenceFixturesMatchViewerAndExport() async throws {
        let location = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LUTTY_REFERENCE_FIXTURES"]))
        let manifestURL = location.pathExtension.lowercased() == "json" ? location : location.appending(path: "manifest.json")
        let folder = manifestURL.deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(ReferenceManifest.self, from: Data(contentsOf: manifestURL))
        #expect(!manifest.fixtures.isEmpty)
        let engine = GradeEngine()
        for fixture in manifest.fixtures {
            let licence = fixture.licence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(!licence.isEmpty, "\(fixture.file) has no licence and is not used")
            guard !licence.isEmpty else { continue }
            let url = folder.appending(path: fixture.file).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                Issue.record("\(fixture.file) is missing. \(fixture.fetch ?? "")")
                continue
            }
            if let expected = fixture.sha256?.lowercased() {
                let actual = SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
                    .map { String(format: "%02x", $0) }.joined()
                #expect(actual == expected, "\(fixture.file) is not the documented file")
                guard actual == expected else { continue }
            }
            var grade = Grade()
            grade.input = PreviewMedia.defaultInput(for: url, inherited: nil)
            grade.picture.contrast = 0.2
            let source: CIImage
            if GradeEngine.isVideo(url) {
                let export = try await ExportVideoSource(url)
                let asset = AVURLAsset(url: url)
                let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
                let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track,
                                                      outputSettings: try await GradeEngine.videoPixelSettings(for: track))
                reader.add(output)
                reader.timeRange = CMTimeRange(start: CMTime(seconds: fixture.time ?? 0, preferredTimescale: 600),
                                               duration: .positiveInfinity)
                #expect(reader.startReading())
                let pixels = try #require(output.copyNextSampleBuffer()?.imageBuffer)
                reader.cancelReading()
                source = VideoFrameGeometry(naturalSize: natural, orientation: transform)
                    .present(pixels, using: engine, input: grade.input)
                #expect(source.extent == export.bounds, "\(fixture.file)")
            } else {
                // Stills: the viewer's reduced preview against the full-resolution export, at preview size.
                let preview = try PreviewMedia.RawPreviewCache().openStill(url, using: engine)
                let full = try engine.openStill(url)
                let viewer = ViewerRenderFrame(source: preview, grade: grade, time: nil,
                                               bounds: CGRect(origin: .zero, size: preview.extent.size),
                                               zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil).image(using: engine)
                let plan = Self.plan(width: Int(preview.extent.width), height: Int(preview.extent.height),
                                     normalizedCrop: CropGeometry.full)
                let export = ProductionExport.render(full, plan: plan, grade: grade, engine: engine, opaque: true)
                let bounds = CGRect(origin: .zero, size: preview.extent.size)
                let mean = Self.meanDifference(viewer, export, in: bounds, engine: engine)
                let toneMean = Self.meanDifference(Self.blurred(viewer, radius: 2, in: bounds),
                                                   Self.blurred(export, radius: 2, in: bounds), in: bounds, engine: engine)
                print("viewer-parity \(fixture.file) origin=\(fixture.origin ?? "unstated") mean=\(mean) blurred-mean=\(toneMean)")
                #expect(mean <= 0.02, "\(fixture.file): preview and export differ by \(mean) on average")
                #expect(toneMean <= 0.005, "\(fixture.file): preview tone and colour differ by \(toneMean) on average")
                continue
            }
            let canvas = CGRect(origin: .zero, size: source.extent.size)
            let plan = Self.plan(width: Int(canvas.width), height: Int(canvas.height), normalizedCrop: CropGeometry.full)
            let viewer = ViewerRenderFrame(source: source, grade: grade, time: fixture.time, bounds: canvas, zoom: 1,
                                           pan: .zero, usesLanczos: true, exportPlan: nil).image(using: engine)
            let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true,
                                                 time: fixture.time)
            let difference = Self.maximumDifference(viewer, export, in: canvas, engine: engine)
            print("viewer-parity \(fixture.file) origin=\(fixture.origin ?? "unstated") max=\(difference)")
            #expect(difference <= 0.002, "\(fixture.file): viewer and export differ by \(difference)")
        }
    }

    private struct ReferenceManifest: Decodable {
        struct Fixture: Decodable {
            let file: String
            let licence: String?
            let source: String?
            /// "camera-original", "derivative" or "generated". Only camera originals stand for camera behaviour.
            let origin: String?
            let sha256: String?
            /// How to obtain a file that is not checked in.
            let fetch: String?
            let time: Double?
        }
        let fixtures: [Fixture]
    }

    static func blurred(_ image: CIImage, radius: Double, in rect: CGRect) -> CIImage {
        image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius]).cropped(to: rect)
    }

    // MARK: Fixtures

    /// Six colour patches over a horizontal ramp, with one-pixel stripes on the right.
    static func chart(width: Int = 64, height: Int = 36) -> CIImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<width {
            let level = CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(red: level, green: level, blue: level, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height / 2))
        }
        let patches: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.2, 0.2), (0.2, 0.7, 0.3), (0.2, 0.3, 0.8),
                                                      (0.9, 0.8, 0.2), (0.6, 0.3, 0.7), (0.45, 0.45, 0.45)]
        let patchWidth = (width - 8) / patches.count
        for (index, patch) in patches.enumerated() {
            context.setFillColor(red: patch.0, green: patch.1, blue: patch.2, alpha: 1)
            context.fill(CGRect(x: index * patchWidth, y: height / 2, width: patchWidth, height: height - height / 2))
        }
        for x in stride(from: width - 8, to: width, by: 2) {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: x, y: height / 2, width: 1, height: height - height / 2))
        }
        return CIImage(cgImage: context.makeImage()!)
    }

    static func plan(width: Int, height: Int, normalizedCrop: CGRect) -> ProductionExport.Plan {
        ProductionExport.Plan(
            width: width, height: height, crop: CGRect(x: 0, y: 0, width: width, height: height),
            normalizedCrop: normalizedCrop, codec: "jpeg", container: "jpg", backend: "coreimage",
            preservesAlpha: false, jpegBackground: nil, framesPerSecond: nil, frameRate: nil,
            regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
            jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
        )
    }

    static func pixels(_ image: CIImage, in rect: CGRect, engine: GradeEngine) -> [SIMD4<Float>] {
        let width = max(1, Int(rect.width))
        let height = max(1, Int(rect.height))
        var output = [SIMD4<Float>](repeating: .zero, count: width * height)
        engine.context.render(image, toBitmap: &output, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                              bounds: rect, format: .RGBAf, colorSpace: GradeEngine.rec709)
        return output
    }

    static func maximumDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        zip(pixels(a, in: rect, engine: engine), pixels(b, in: rect, engine: engine)).reduce(0) { result, pair in
            let delta = abs(pair.0 - pair.1)
            return max(result, max(delta.x, max(delta.y, delta.z)))
        }
    }

    static func meanDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        let pairs = zip(pixels(a, in: rect, engine: engine), pixels(b, in: rect, engine: engine))
        var total: Float = 0
        var count: Float = 0
        for (x, y) in pairs {
            let delta = abs(x - y)
            total += (delta.x + delta.y + delta.z) / 3
            count += 1
        }
        return count > 0 ? total / count : 0
    }

    /// The largest amount by which red exceeds green anywhere in the image.
    static func reddest(_ image: CIImage, engine: GradeEngine) -> Float {
        pixels(image, in: image.extent, engine: engine).reduce(0) { max($0, $1.x - $1.y) }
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
