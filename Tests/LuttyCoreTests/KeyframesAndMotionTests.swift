import CoreGraphics
import CoreImage
import Foundation
import simd
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct KeyframesAndMotionTests {
    @Test func easingCurvesEvaluateDeterministicallyAndRespectEndpoints() {
        for easing in KeyframeEasing.allCases {
            var track = KeyframedTrack()
            track.setKeyframe(at: 1.0, value: 10.0, easing: easing)
            track.setKeyframe(at: 3.0, value: 20.0, easing: easing)

            #expect(track.evaluate(at: 0.0, defaultValue: -1) == 10.0)
            #expect(track.evaluate(at: 1.0, defaultValue: -1) == 10.0)
            #expect(track.evaluate(at: 3.0, defaultValue: -1) == 20.0)
            #expect(track.evaluate(at: 5.0, defaultValue: -1) == 20.0)

            let mid = track.evaluate(at: 2.0, defaultValue: -1)
            switch easing {
            case .hold:
                #expect(mid == 10.0)
            case .linear, .easeInOut, .smooth:
                #expect(abs(mid - 15.0) < 1e-6)
            case .easeIn:
                #expect(mid < 12.0 && mid > 10.0)
            case .easeOut:
                #expect(mid > 18.0 && mid < 20.0)
            }
        }

        let empty = KeyframedTrack()
        #expect(empty.isEmpty)
        #expect(empty.evaluate(at: 1.5, defaultValue: 42.0) == 42.0)
    }

    @Test func smoothHermiteIsMonotonicWithZeroOvershoot() {
        // Step-plateau (0 -> 1 -> 1) is the classic case where Catmull-Rom overshoots above 1.0;
        // Fritsch-Carlson monotonic cubic Hermite must stay strictly within [0, 1].
        var plateau = KeyframedTrack()
        plateau.setKeyframe(at: 0.0, value: 0.0, easing: .smooth)
        plateau.setKeyframe(at: 1.0, value: 1.0, easing: .smooth)
        plateau.setKeyframe(at: 2.0, value: 1.0, easing: .smooth)
        plateau.setKeyframe(at: 3.0, value: 0.0, easing: .smooth)

        var previous = 0.0
        for step in 0...100 {
            let t = Double(step) / 100.0
            let v = plateau.evaluate(at: t, defaultValue: 0)
            #expect(v >= -1e-9 && v <= 1.0 + 1e-9)
            #expect(v >= previous - 1e-9)
            previous = v
        }
        for step in 0...100 {
            let t = 1.0 + Double(step) / 100.0
            let v = plateau.evaluate(at: t, defaultValue: 0)
            #expect(abs(v - 1.0) < 1e-9, "Plateau must stay flat at 1.0 without overshoot")
        }
        previous = 1.0
        for step in 0...100 {
            let t = 2.0 + Double(step) / 100.0
            let v = plateau.evaluate(at: t, defaultValue: 0)
            #expect(v >= -1e-9 && v <= 1.0 + 1e-9)
            #expect(v <= previous + 1e-9)
            previous = v
        }
    }

    @Test func keyframeMutationToleranceAndRetimeWorkCleanly() throws {
        var track = KeyframedTrack()
        track.setKeyframe(at: 1.0, value: 1.0, easing: .linear)
        let originalID = try #require(track.keyframes.first?.id)

        // Setting within tolerance updates in-place and preserves UUID.
        track.setKeyframe(at: 1.01, value: 1.5, easing: .easeOut, tolerance: 0.02)
        #expect(track.keyframes.count == 1)
        #expect(track.keyframes[0].id == originalID)
        #expect(track.keyframes[0].value == 1.5)
        #expect(track.keyframes[0].easing == .easeOut)

        track.setKeyframe(at: 2.0, value: 2.0, easing: .smooth)
        track.setKeyframe(at: 4.0, value: 3.0, easing: .smooth)
        #expect(track.keyframes.count == 3)

        // Retime: drop keyframes below 1.5s, scale remaining by 0.5x.
        track.retime { t in t < 1.5 ? nil : (t - 1.5) * 0.5 }
        #expect(track.keyframes.count == 2)
        #expect(abs(track.keyframes[0].time - 0.25) < 1e-9)
        #expect(abs(track.keyframes[1].time - 1.25) < 1e-9)

        track.removeKeyframe(near: 0.26, tolerance: 0.02)
        #expect(track.keyframes.count == 1)
        track.removeKeyframe(id: track.keyframes[0].id)
        #expect(track.isEmpty)
    }

    @Test func clipMotionPresetsAndCompactCodableRoundTrip() throws {
        let neutral = ClipMotion()
        #expect(neutral.isNeutral)
        #expect(!neutral.hasKeyframes)
        #expect(neutral.sample(at: 1.0).isIdentity)
        let neutralData = try JSONEncoder().encode(neutral)
        #expect(String(data: neutralData, encoding: .utf8) == "{}")

        let kbIn = ClipMotion.makePreset(.kenBurnsIn, duration: 4.0)
        #expect(!kbIn.isNeutral)
        #expect(kbIn.hasKeyframes)
        #expect(abs(kbIn.sample(at: 0.0).scale - 1.0) < 1e-6)
        #expect(abs(kbIn.sample(at: 4.0).scale - 1.15) < 1e-6)
        #expect(kbIn.sample(at: 2.0).scale > 1.05 && kbIn.sample(at: 2.0).scale < 1.10)

        let kbOut = ClipMotion.makePreset(.kenBurnsOut, duration: 4.0)
        #expect(abs(kbOut.sample(at: 0.0).scale - 1.15) < 1e-6)
        #expect(abs(kbOut.sample(at: 4.0).scale - 1.0) < 1e-6)

        let driftL = ClipMotion.makePreset(.driftLeft, duration: 3.0)
        #expect(driftL.sample(at: 0.0).panX > 0 && driftL.sample(at: 3.0).panX < 0)

        let driftR = ClipMotion.makePreset(.driftRight, duration: 3.0)
        #expect(driftR.sample(at: 0.0).panX < 0 && driftR.sample(at: 3.0).panX > 0)

        let punch = ClipMotion.makePreset(.punchIn, duration: 5.0, playhead: 2.0)
        #expect(abs(punch.sample(at: 1.9).scale - 1.0) < 1e-6)
        #expect(abs(punch.sample(at: 2.2).scale - 1.24) < 1e-6)

        let dyn = ClipMotion.makeDynamicZoom(
            startRect: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0),
            endRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
            duration: 2.0
        )
        #expect(abs(dyn.sample(at: 0.0).scale - 1.0) < 1e-6)
        #expect(abs(dyn.sample(at: 2.0).scale - 2.0) < 1e-6)

        let encoded = try JSONEncoder().encode(dyn)
        let decoded = try JSONDecoder().decode(ClipMotion.self, from: encoded)
        #expect(decoded == dyn)
        #expect(decoded.allKeyframeTimes.count == 2)
    }

    @Test func subjectFollowSolverProducesSmoothDecimatedTrackingFromObjectTrack() {
        // Synthetic subject moving smoothly from left (x=0.15) to right (x=0.75) over 4 seconds.
        var keyframes: [ObjectKeyframe] = []
        for i in 0...80 {
            let t = Double(i) * 0.05
            let u = t / 4.0
            let box = ObjectBox(x: 0.15 + 0.50 * u, y: 0.30, width: 0.20, height: 0.35)
            keyframes.append(ObjectKeyframe(sourceTime: t, seed: .detectedBox, bounds: box))
        }
        let track = ObjectTrackRef(name: "Runner", label: "Person", keyframes: keyframes)

        let motion = SubjectFollowSolver.solve(
            track: track,
            options: .init(
                sourceAspectRatio: 16.0 / 9.0,
                targetAspectRatio: 9.0 / 16.0,
                baseScale: 1.35,
                dampingTime: 0.35,
                decimationTolerance: 0.005,
                autoEdgeClamp: true
            )
        )

        #expect(motion.preset == .followSubject)
        #expect(motion.autoEdgeClamp)
        #expect(motion.hasKeyframes)
        // Decimation should produce far fewer keyframes than the 121 solver samples.
        #expect(motion.panX.keyframes.count >= 2 && motion.panX.keyframes.count < 40)

        let startSample = motion.sample(at: 0.0)
        let midSample = motion.sample(at: 2.0)
        let endSample = motion.sample(at: 4.0)
        // Subject starts on left -> panX positive (shifts image right to centre subject).
        // Subject ends on right -> panX negative (shifts image left to centre subject).
        #expect(startSample.panX > 0.05)
        #expect(endSample.panX < -0.05)
        #expect(startSample.panX > midSample.panX && midSample.panX > endSample.panX)
        #expect(startSample.scale >= 1.35 && endSample.scale >= 1.35)
    }

    @Test func frameTransformStackConcatenatesClipMotionAndAutoEdgeClampsCorners() throws {
        let width = 64
        let height = 36
        let sourceExtent = CGRect(x: 0, y: 0, width: width, height: height)

        // Solid opaque green image to verify zero transparent/black corners under rotation + pan.
        let green = CIImage(color: CIColor(red: 0.2, green: 0.8, blue: 0.3, alpha: 1.0)).cropped(to: sourceExtent)

        let motion = ClipMotionSample(
            scale: 1.0,
            panX: 0.08,
            panY: -0.05,
            rotationDegrees: 12.0,
            opacity: 1.0,
            autoEdgeClamp: true
        )
        let stack = FrameTransformStack(
            sourceExtent: sourceExtent,
            cropBounds: sourceExtent,
            clipMotion: motion
        )

        #expect(stack.effectiveClipMotionScale > 1.35)
        // All 4 output corners must map back strictly inside the valid source frame!
        let corners = [
            CGPoint(x: 0.5, y: 0.5),
            CGPoint(x: Double(width) - 0.5, y: 0.5),
            CGPoint(x: Double(width) - 0.5, y: Double(height) - 0.5),
            CGPoint(x: 0.5, y: Double(height) - 0.5),
        ]
        for corner in corners {
            let src = try #require(stack.outputToSource(corner))
            let roundTrip = stack.sourceToOutput(src)
            #expect(hypot(roundTrip.x - corner.x, roundTrip.y - corner.y) < 1e-4)
        }

        // Render warped image and verify every corner pixel is fully opaque green (no black edges).
        let warped = stack.warpSourceImage(green, cropToOutput: true)
        #expect(warped.extent == stack.outputExtent)
        let engine = GradeEngine()
        var pixels = [Float](repeating: 0, count: width * height * 4)
        engine.context.render(
            warped,
            toBitmap: &pixels,
            rowBytes: width * 16,
            bounds: stack.outputExtent,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        let cornerIndices = [
            0,
            width - 1,
            (height - 1) * width,
            (height - 1) * width + (width - 1),
        ]
        for idx in cornerIndices {
            let g = pixels[idx * 4 + 1]
            let a = pixels[idx * 4 + 3]
            #expect(a > 0.98, "Corner alpha must remain opaque under autoEdgeClamp")
            #expect(g > 0.65, "Corner green pixel must not bleed black under autoEdgeClamp")
        }

        // Verify opacity helper scales luminance cleanly.
        let halfOpaqueStack = FrameTransformStack(
            sourceExtent: sourceExtent,
            cropBounds: sourceExtent,
            clipMotion: ClipMotionSample(scale: 1.1, opacity: 0.5, autoEdgeClamp: true)
        )
        let dimmed = halfOpaqueStack.warpSourceImage(green, cropToOutput: true, applyOpacity: true)
        var dimmedPixels = [Float](repeating: 0, count: width * height * 4)
        engine.context.render(
            dimmed,
            toBitmap: &dimmedPixels,
            rowBytes: width * 16,
            bounds: halfOpaqueStack.outputExtent,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        let centreIdx = (height / 2) * width + (width / 2)
        #expect(dimmedPixels[centreIdx * 4 + 1] < pixels[centreIdx * 4 + 1] * 0.6)
    }

    @Test func frameTransformStackSinglePassAlignsMarkerSubPixelWithClipMotion() throws {
        let width = 64
        let height = 36
        let sourceExtent = CGRect(x: 0, y: 0, width: width, height: height)
        let markerX = 30.5
        let markerY = 19.5
        let sigma = 1.6

        var rgba = [Float](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let py = Double(height - 1 - row) + 0.5
            for col in 0..<width {
                let px = Double(col) + 0.5
                let d2 = (px - markerX) * (px - markerX) + (py - markerY) * (py - markerY)
                let v = Float(exp(-d2 / (2 * sigma * sigma)))
                let idx = (row * width + col) * 4
                rgba[idx] = v
                rgba[idx + 1] = v
                rgba[idx + 2] = v
                rgba[idx + 3] = 1
            }
        }
        let image = CIImage(
            bitmapData: Data(bytes: rgba, count: rgba.count * MemoryLayout<Float>.size),
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )

        var geometry = PictureGeometry()
        geometry.straighten = 5.0
        let motion = ClipMotionSample(scale: 1.3, panX: 0.06, panY: -0.04, rotationDegrees: -8.0, autoEdgeClamp: true)
        let stack = FrameTransformStack(
            sourceExtent: sourceExtent,
            geometry: geometry,
            clipMotion: motion
        )

        let warped = stack.warpSourceImage(image, cropToOutput: true)
        let outW = Int(stack.outputExtent.width)
        let outH = Int(stack.outputExtent.height)
        var outPixels = [Float](repeating: 0, count: outW * outH * 4)
        GradeEngine().context.render(
            warped,
            toBitmap: &outPixels,
            rowBytes: outW * 16,
            bounds: stack.outputExtent,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )

        var bestVal: Float = -1
        var peakCol = 0, peakRow = 0
        for row in 0..<outH {
            for col in 0..<outW {
                let v = outPixels[(row * outW + col) * 4]
                if v > bestVal {
                    bestVal = v
                    peakCol = col
                    peakRow = row
                }
            }
        }
        #expect(bestVal > 0.6)

        var sumW = 0.0, sumX = 0.0, sumY = 0.0
        for row in max(0, peakRow - 3)...min(outH - 1, peakRow + 3) {
            let py = Double(outH - 1 - row) + 0.5
            for col in max(0, peakCol - 3)...min(outW - 1, peakCol + 3) {
                let px = Double(col) + 0.5
                let w = max(0.0, Double(outPixels[(row * outW + col) * 4]))
                sumW += w
                sumX += px * w
                sumY += py * w
            }
        }
        let centroid = CGPoint(x: sumX / sumW, y: sumY / sumW)
        let expected = stack.sourceToOutput(CGPoint(x: markerX, y: markerY))
        #expect(hypot(centroid.x - expected.x, centroid.y - expected.y) < 0.35)
    }
}
