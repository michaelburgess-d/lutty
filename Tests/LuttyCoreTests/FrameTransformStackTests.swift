import CoreGraphics
import CoreImage
import Foundation
import simd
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

    @Test func identityWarpAndIdentityStackPreserveCoordinates() throws {
        let extent = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(StabilisationFrameWarp.identity.isIdentity)
        let movedZoomCenter = StabilisationFrameWarp(
            homography: matrix_identity_double3x3,
            rollingShutterShear: 0,
            zoom: 1,
            zoomCenter: CGPoint(x: 400, y: 300)
        )
        #expect(movedZoomCenter.isIdentity)

        let stack = FrameTransformStack(sourceExtent: extent)
        #expect(stack.outputExtent == extent)
        #expect(stack.viewportToNormalizedSource(CGPoint(x: 100, y: 100)) == nil)
        #expect(stack.normalizedSourceToViewport(CGPoint(x: 0.5, y: 0.5)) == nil)

        let point = CGPoint(x: 734.25, y: 412.75)
        #expect(stack.sourceToStabilised(point) == point)
        #expect(stack.stabilisedToSource(point) == point)
        #expect(stack.sourceToOutput(point) == point)
        let inverted = try #require(stack.outputToSource(point))
        #expect(hypot(inverted.x - point.x, inverted.y - point.y) < 1e-10)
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
    }

    @Test func topLeftOriginFlipParityAcrossAnchorsAndLetterboxRejection() throws {
        let sourceExtent = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let viewSize = CGSize(width: 800, height: 800)

        for anchor in [PictureAnchor.bottom, PictureAnchor.center] {
            let fit = try #require(PictureFit(
                extent: sourceExtent,
                in: viewSize,
                zoom: 1.0,
                pan: .zero,
                anchor: anchor
            ))
            let stack = FrameTransformStack(
                sourceExtent: sourceExtent,
                cropBounds: sourceExtent,
                viewportFit: fit
            )

            // Bottom-left of source (0, 0) lands at bottom of fit.frame in y-up,
            // and at y = viewSize.height - fit.frame.minY in top-left origin.
            let blYUp = try #require(stack.normalizedSourceToViewport(CGPoint(x: 0, y: 0), topLeftOrigin: false))
            let blTopLeft = try #require(stack.normalizedSourceToViewport(CGPoint(x: 0, y: 0), topLeftOrigin: true))
            #expect(abs(blYUp.y - fit.frame.minY) < 1e-9)
            #expect(abs(blTopLeft.y - (viewSize.height - fit.frame.minY)) < 1e-9)

            // Top-right of source (1, 1) lands at top of fit.frame in y-up.
            let trYUp = try #require(stack.normalizedSourceToViewport(CGPoint(x: 1, y: 1), topLeftOrigin: false))
            let trTopLeft = try #require(stack.normalizedSourceToViewport(CGPoint(x: 1, y: 1), topLeftOrigin: true))
            #expect(abs(trYUp.y - fit.frame.maxY) < 1e-9)
            #expect(abs(trTopLeft.y - (viewSize.height - fit.frame.maxY)) < 1e-9)

            // Click in the top letterbox margin (outside fit.frame) must return nil.
            let letterboxPointTopLeft = CGPoint(x: viewSize.width / 2, y: 5)
            #expect(stack.viewportToNormalizedSource(letterboxPointTopLeft, topLeftOrigin: true) == nil)
        }
    }

    @Test func invalidAndOutOfBoundsWarpPointsReturnNil() throws {
        let sourceExtent = CGRect(x: 0, y: 0, width: 200, height: 100)
        // Shift source right by +40 px with no zoom: x in [0, 40) of stabilised frame has no source pixels.
        let shifted = StabilisationFrameWarp(
            homography: simd_double3x3(rows: [
                SIMD3(1, 0, 40),
                SIMD3(0, 1, 0),
                SIMD3(0, 0, 1),
            ]),
            rollingShutterShear: 0,
            zoom: 1,
            zoomCenter: CGPoint(x: 100, y: 50)
        )
        let stack = FrameTransformStack(sourceExtent: sourceExtent, stabilisation: shifted)
        #expect(stack.outputToSource(CGPoint(x: 10, y: 50)) == nil)
        #expect(stack.outputToSource(CGPoint(x: 50, y: 50)) != nil)
        #expect(stack.outputToSource(CGPoint(x: Double.nan, y: 50)) == nil)

        // Straightened uncropped canvas: corner (0, 0) is outside the rotated source quad.
        var geometry = PictureGeometry()
        geometry.straighten = 20
        let rotatedStack = FrameTransformStack(sourceExtent: sourceExtent, geometry: geometry)
        #expect(rotatedStack.outputToSource(CGPoint(x: 1, y: 1)) == nil)
        #expect(rotatedStack.outputToSource(CGPoint(x: rotatedStack.outputExtent.midX,
                                                    y: rotatedStack.outputExtent.midY)) != nil)
    }

    @Test func warpSourceImageAlignsPictureAndMaskSubPixelOn64x36Frame() throws {
        let width = 64
        let height = 36
        let sourceExtent = CGRect(x: 0, y: 0, width: width, height: height)
        let center = CGPoint(x: sourceExtent.midX, y: sourceExtent.midY)

        // Put a smooth Gaussian marker centered at source pixel center (markerX, markerY).
        let markerX = 35.5
        let markerY = 20.5
        let sigma = 1.6
        var rgba = [Float](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            // Bitmap row 0 is the top row (y = height - 1 - row).
            let py = Double(height - 1 - row) + 0.5
            for col in 0..<width {
                let px = Double(col) + 0.5
                let d2 = (px - markerX) * (px - markerX) + (py - markerY) * (py - markerY)
                let intensity = Float(exp(-d2 / (2 * sigma * sigma)))
                let idx = (row * width + col) * 4
                rgba[idx] = intensity
                rgba[idx + 1] = intensity
                rgba[idx + 2] = intensity
                rgba[idx + 3] = 1
            }
        }
        let sourceImage = CIImage(
            bitmapData: Data(bytes: rgba, count: rgba.count * MemoryLayout<Float>.size),
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )

        let homography = Self.makeHomography(
            tx: 2.2,
            ty: -1.4,
            angleDegrees: 4.0,
            scale: 1.0,
            px: 0.0005,
            py: -0.0004,
            around: center
        )
        let stabilisation = StabilisationFrameWarp(
            homography: homography,
            rollingShutterShear: 2.5,
            zoom: 1.15,
            zoomCenter: CGPoint(x: 30, y: 18)
        )
        var grade = Grade()
        grade.geometry.straighten = 7.0
        grade.geometry.horizontal = 6.0
        grade.geometry.distortion = 0.25
        grade.geometry.flipHorizontal = true
        grade.cropRectangle = CGRect(x: 0.12, y: 0.12, width: 0.74, height: 0.74)

        let stack = FrameTransformStack(
            sourceExtent: sourceExtent,
            grade: grade,
            stabilisation: stabilisation
        )

        let warpedPicture = stack.warpSourceImage(sourceImage, cropToOutput: true)
        let warpedMask = stack.warpSourceImage(sourceImage, cropToOutput: true)
        let warpedFullCanvas = stack.warpSourceImage(sourceImage, cropToOutput: false)

        #expect(warpedPicture.extent == stack.outputExtent)
        #expect(warpedFullCanvas.extent == stack.pictureTransform.canvas)

        let engine = GradeEngine()
        let outW = Int(stack.outputExtent.width)
        let outH = Int(stack.outputExtent.height)
        var picPixels = [Float](repeating: 0, count: outW * outH * 4)
        var maskPixels = [Float](repeating: 0, count: outW * outH * 4)
        engine.context.render(
            warpedPicture,
            toBitmap: &picPixels,
            rowBytes: outW * 16,
            bounds: stack.outputExtent,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        engine.context.render(
            warpedMask,
            toBitmap: &maskPixels,
            rowBytes: outW * 16,
            bounds: stack.outputExtent,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )

        // Picture and mask warped with the same stack must be bit-identical.
        #expect(picPixels == maskPixels)

        // Compute intensity-weighted centroid around the peak and compare against `sourceToOutput`.
        let expected = stack.sourceToOutput(CGPoint(x: markerX, y: markerY))
        var maxVal: Float = -1
        var peakCol = 0
        var peakRow = 0
        for row in 0..<outH {
            for col in 0..<outW {
                let v = picPixels[(row * outW + col) * 4]
                if v > maxVal {
                    maxVal = v
                    peakCol = col
                    peakRow = row
                }
            }
        }
        #expect(maxVal > 0.6)

        var sumW = 0.0
        var sumX = 0.0
        var sumY = 0.0
        for row in max(0, peakRow - 3)...min(outH - 1, peakRow + 3) {
            let py = Double(outH - 1 - row) + 0.5
            for col in max(0, peakCol - 3)...min(outW - 1, peakCol + 3) {
                let px = Double(col) + 0.5
                let w = max(0.0, Double(picPixels[(row * outW + col) * 4]))
                sumW += w
                sumX += px * w
                sumY += py * w
            }
        }
        let centroid = CGPoint(x: sumX / sumW, y: sumY / sumW)
        let alignmentError = hypot(centroid.x - expected.x, centroid.y - expected.y)
        #expect(alignmentError < 0.35)
    }
}
