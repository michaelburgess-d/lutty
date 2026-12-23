import CoreGraphics
import CoreImage
import Foundation
import simd
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FrameTransformStackTests {
    private static func makeHomography(
        tx: Double = 0,
        ty: Double = 0,
        angleDegrees: Double = 0,
        scale: Double = 1,
        px: Double = 0,
        py: Double = 0,
        around center: CGPoint
    ) -> simd_double3x3 {
        let toOrigin = simd_double3x3(rows: [
            SIMD3(1, 0, -Double(center.x)),
            SIMD3(0, 1, -Double(center.y)),
            SIMD3(0, 0, 1),
        ])
        let fromOrigin = simd_double3x3(rows: [
            SIMD3(1, 0, Double(center.x)),
            SIMD3(0, 1, Double(center.y)),
            SIMD3(0, 0, 1),
        ])
        let rad = angleDegrees * .pi / 180
        let c = cos(rad) * scale
        let s = sin(rad) * scale
        let core = simd_double3x3(rows: [
            SIMD3(c, -s, tx),
            SIMD3(s, c, ty),
            SIMD3(px, py, 1),
        ])
        return fromOrigin * core * toOrigin
    }

    @Test func combinedTransformStackRoundTripsSubPixelAcrossAllStages() throws {
        let sourceExtent = CGRect(x: 16, y: 24, width: 1280, height: 720)
        let sourceCenter = CGPoint(x: sourceExtent.midX, y: sourceExtent.midY)
        let homography = Self.makeHomography(
            tx: 14.5,
            ty: -9.25,
            angleDegrees: 3.4,
            scale: 1.02,
            px: 4.5e-5,
            py: -3.2e-5,
            around: sourceCenter
        )
        let stabilisation = StabilisationFrameWarp(
            homography: homography,
            rollingShutterShear: 18.0,
            zoom: 1.14,
            zoomCenter: CGPoint(x: sourceExtent.minX + 610, y: sourceExtent.minY + 340)
        )
        #expect(!stabilisation.isIdentity)

        let distortionValues = [-0.45, 0.0, 0.45]
        let stretchValues = [0.85, 1.0, 1.25]
        let anchors: [PictureAnchor] = [.center, .bottom]

        for quarterTurns in 0..<4 {
            for flipIndex in 0..<4 {
                let flipH = (flipIndex & 1) != 0
                let flipV = (flipIndex & 2) != 0
                var geometry = PictureGeometry()
                geometry.quarterTurns = quarterTurns
                geometry.flipHorizontal = flipH
                geometry.flipVertical = flipV
                geometry.stretch = stretchValues[(quarterTurns + flipIndex) % stretchValues.count]
                geometry.distortion = distortionValues[(quarterTurns + flipIndex) % distortionValues.count]
                geometry.vertical = 9.0
                geometry.horizontal = -7.5
                geometry.focalLength35 = 35.0
                geometry.straighten = 8.5

                let framing = PictureTransform(source: sourceExtent, geometry: geometry)
                let normalizedCrop = framing.largest(aspect: framing.baseAspect)
                let insetCrop = CGRect(
                    x: normalizedCrop.minX + normalizedCrop.width * 0.08,
                    y: normalizedCrop.minY + normalizedCrop.height * 0.06,
                    width: normalizedCrop.width * 0.84,
                    height: normalizedCrop.height * 0.88
                )
                let cropBounds = framing.pixels(insetCrop)
                let outputRect = CGRect(origin: .zero, size: cropBounds.size)

                let anchor = anchors[(quarterTurns + flipIndex) % anchors.count]
                let fit = try #require(PictureFit(
                    extent: outputRect,
                    in: CGSize(width: 900, height: 640),
                    zoom: 1.6,
                    pan: CGSize(width: 45, height: -30),
                    anchor: anchor
                ))

                let stack = FrameTransformStack(
                    sourceExtent: sourceExtent,
                    stabilisation: stabilisation,
                    pictureTransform: framing,
                    cropBounds: cropBounds,
                    viewportFit: fit
                )

                // Sample a 5x5 grid in the visible cropped output so every sample lies strictly
                // inside the valid warped source and tests every stage simultaneously.
                for gx in 1...5 {
                    for gy in 1...5 {
                        let outUV = CGPoint(x: Double(gx) / 6.0, y: Double(gy) / 6.0)
                        let outPx = CGPoint(x: outUV.x * cropBounds.width, y: outUV.y * cropBounds.height)
                        let srcPx = try #require(stack.outputToSource(outPx))
                        let reprojectedOutPx = stack.sourceToOutput(srcPx)
                        let forwardErr = hypot(reprojectedOutPx.x - outPx.x, reprojectedOutPx.y - outPx.y)
                        #expect(forwardErr < 1e-4)

                        let roundTrippedSrcPx = try #require(stack.outputToSource(reprojectedOutPx))
                        let inverseErr = hypot(roundTrippedSrcPx.x - srcPx.x, roundTrippedSrcPx.y - srcPx.y)
                        #expect(inverseErr < 1e-4)

                        let srcUV = try #require(stack.normalizedOutputToSource(outUV))
                        let reprojectedOutUV = stack.normalizedSourceToOutput(srcUV)
                        #expect(abs(reprojectedOutUV.x - outUV.x) * cropBounds.width < 1e-4)
                        #expect(abs(reprojectedOutUV.y - outUV.y) * cropBounds.height < 1e-4)

                        // Viewport round-trip in both bottom-left and top-left origins.
                        let vpBottomLeft = try #require(stack.normalizedSourceToViewport(srcUV, topLeftOrigin: false))
                        let vpTopLeft = try #require(stack.normalizedSourceToViewport(srcUV, topLeftOrigin: true))
                        #expect(abs(vpTopLeft.x - vpBottomLeft.x) < 1e-9)
                        #expect(abs(vpTopLeft.y - (fit.viewSize.height - vpBottomLeft.y)) < 1e-9)

                        let fromBottomLeft = try #require(stack.viewportToNormalizedSource(vpBottomLeft, topLeftOrigin: false))
                        let fromTopLeft = try #require(stack.viewportToNormalizedSource(vpTopLeft, topLeftOrigin: true))
                        #expect(abs(fromBottomLeft.x - srcUV.x) * sourceExtent.width < 1e-4)
                        #expect(abs(fromBottomLeft.y - srcUV.y) * sourceExtent.height < 1e-4)
                        #expect(abs(fromTopLeft.x - srcUV.x) * sourceExtent.width < 1e-4)
                        #expect(abs(fromTopLeft.y - srcUV.y) * sourceExtent.height < 1e-4)
                    }
                }
            }
        }

        // A point with no source pixel under it has no answer: beside the picture in the viewer, ...
        let wide = CGRect(x: 0, y: 0, width: 1600, height: 900)
        for anchor in anchors {
            let fit = try #require(PictureFit(extent: wide, in: CGSize(width: 800, height: 800), zoom: 1, pan: .zero, anchor: anchor))
            let stack = FrameTransformStack(sourceExtent: wide, cropBounds: wide, viewportFit: fit)
            let corner = try #require(stack.normalizedSourceToViewport(.zero, topLeftOrigin: false))
            #expect(abs(corner.y - fit.frame.minY) < 1e-9)
            #expect(stack.viewportToNormalizedSource(CGPoint(x: 400, y: 5), topLeftOrigin: true) == nil)
        }
        // ... where stabilising moved the frame away, ...
        let small = CGRect(x: 0, y: 0, width: 200, height: 100)
        let shifted = FrameTransformStack(sourceExtent: small, stabilisation: StabilisationFrameWarp(
            homography: StabilisationMath.translation(40, 0), rollingShutterShear: 0, zoom: 1, zoomCenter: CGPoint(x: 100, y: 50)
        ))
        #expect(shifted.outputToSource(CGPoint(x: 10, y: 50)) == nil)
        #expect(shifted.outputToSource(CGPoint(x: 50, y: 50)) != nil)
        #expect(shifted.outputToSource(CGPoint(x: Double.nan, y: 50)) == nil)
        // ... and in the corners of a straightened picture that is not cropped.
        var tilted = PictureGeometry()
        tilted.straighten = 20
        let rotated = FrameTransformStack(sourceExtent: small, geometry: tilted)
        #expect(rotated.outputToSource(CGPoint(x: 1, y: 1)) == nil)
        #expect(rotated.outputToSource(CGPoint(x: rotated.outputExtent.midX, y: rotated.outputExtent.midY)) != nil)
    }

    enum Setup: CaseIterable { case stabilised, moving }

    /// The picture is warped by one kernel and masks are placed by the maths, so both must agree to a fraction of a pixel.
    @Test(arguments: Setup.allCases)
    func theRenderedPictureLandsWhereTheStackSays(setup: Setup) {
        let size = CGSize(width: 64, height: 36)
        let extent = CGRect(origin: .zero, size: size)
        let marker = CGPoint(x: 33.5, y: 20.5)
        let stack: FrameTransformStack
        switch setup {
        case .stabilised:
            var grade = Grade()
            grade.geometry.straighten = 7
            grade.geometry.horizontal = 6
            grade.geometry.distortion = 0.25
            grade.geometry.flipHorizontal = true
            grade.cropRectangle = CGRect(x: 0.12, y: 0.12, width: 0.74, height: 0.74)
            stack = FrameTransformStack(sourceExtent: extent, grade: grade, stabilisation: StabilisationFrameWarp(
                homography: Self.makeHomography(tx: 2.2, ty: -1.4, angleDegrees: 4, px: 0.0005, py: -0.0004,
                                                around: CGPoint(x: 32, y: 18)),
                rollingShutterShear: 2.5, zoom: 1.15, zoomCenter: CGPoint(x: 30, y: 18)
            ))
        case .moving:
            var geometry = PictureGeometry()
            geometry.straighten = 5
            stack = FrameTransformStack(sourceExtent: extent, geometry: geometry, clipMotion: ClipMotionSample(
                scale: 1.3, panX: 0.06, panY: -0.04, rotationDegrees: -8, autoEdgeClamp: true
            ))
        }

        // A soft dot, so that its centre can be measured between pixels.
        var dot: [SIMD4<Float>] = []
        for row in 0..<36 {
            for column in 0..<64 {
                let dx = Double(column) + 0.5 - marker.x, dy = 35.5 - Double(row) - marker.y
                let level = Float(exp(-(dx * dx + dy * dy) / (2 * 1.6 * 1.6)))
                dot.append(SIMD4(level, level, level, 1))
            }
        }
        let source = CIImage(bitmapData: dot.withUnsafeBytes { Data($0) }, bytesPerRow: 64 * 16, size: size,
                             format: .RGBAf, colorSpace: GradeEngine.rec709)
        let warped = stack.warpSourceImage(source, cropToOutput: true)
        #expect(warped.extent == stack.outputExtent)
        #expect(stack.warpSourceImage(source, cropToOutput: false).extent == stack.pictureTransform.canvas)

        let width = Int(stack.outputExtent.width), height = Int(stack.outputExtent.height)
        let pixels = ViewerParityFixtures.pixels(warped, in: stack.outputExtent, engine: GradeEngine())
        var weight = 0.0, sumX = 0.0, sumY = 0.0
        for (index, pixel) in pixels.enumerated() where pixel.x > 0.05 {
            weight += Double(pixel.x)
            sumX += Double(pixel.x) * (Double(index % width) + 0.5)
            sumY += Double(pixel.x) * (Double(height - 1 - index / width) + 0.5)
        }
        #expect((pixels.map(\.x).max() ?? 0) > 0.6)
        let expected = stack.sourceToOutput(marker)
        #expect(hypot(sumX / weight - expected.x, sumY / weight - expected.y) < 0.35)
    }
}
