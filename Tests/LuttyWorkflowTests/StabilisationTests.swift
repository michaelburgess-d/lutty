import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import simd
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.timeLimit(.minutes(2)))
struct StabilisationTests {

    // MARK: - Helpers

    private static func makeTrack(
        size: CGSize = CGSize(width: 1280, height: 720),
        fps: Int32 = 30,
        frameCount: Int,
        poseAt: (Int) -> (tx: Double, ty: Double, angle: Double, logScale: Double),
        shearAt: ((Int) -> Double)? = nil,
        sceneCuts: [Int] = []
    ) -> StabilisationMotionTrack {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var timestamps: [StabilisationMotionTrack.RationalTime] = []
        var deltas: [StabilisationMotionTrack.FrameMotionDelta] = []
        var shears: [Float]? = shearAt != nil ? [] : nil
        timestamps.reserveCapacity(frameCount)
        deltas.reserveCapacity(frameCount)

        let cutSet = Set(sceneCuts)
        var prevPose = matrix_identity_double3x3
        var prevShear = 0.0

        for i in 0..<frameCount {
            timestamps.append(.init(value: Int64(i), timescale: fps))
            let p = poseAt(i)
            let currPose = StabilisationMath.similarityMatrix(
                .init(tx: p.tx, ty: p.ty, angle: p.angle, logScale: p.logScale),
                around: center
            )
            let currShear = shearAt?(i) ?? 0
            if i == 0 {
                deltas.append(.identity)
                shears?.append(0)
            } else if cutSet.contains(i) {
                deltas.append(.init(
                    matrix: matrix_identity_double3x3,
                    dx: 0, dy: 0, dAngle: 0, dLogScale: 0,
                    confidence: 0, isTranslationalFallback: false, isSceneCut: true
                ))
                shears?.append(0)
            } else {
                let deltaMat = StabilisationMath.normalizedHomography(currPose * prevPose.inverse)
                deltas.append(.fromHomography(deltaMat, sourceDimensions: size, confidence: 1.0))
                shears?.append(Float(currShear - prevShear))
            }
            prevPose = currPose
            prevShear = currShear
        }

        return StabilisationMotionTrack(
            sourceDimensions: size,
            sourceDuration: .init(value: Int64(frameCount), timescale: fps),
            frameTimestamps: timestamps,
            deltas: deltas,
            shearSlopes: shears,
            sceneCuts: sceneCuts.sorted(),
            reliableFrameRatio: 1.0
        )
    }

    private static func makeTexturedBuffer(
        width: Int,
        height: Int,
        tx: Double = 0,
        ty: Double = 0,
        angleRadians: Double = 0,
        shearPixels: Double = 0
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attrs as CFDictionary, &buffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer = buffer else {
            throw LuttyError.message("Could not allocate test pixel buffer.")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw LuttyError.message("Missing pixel buffer base address.")
        }
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let cx = Double(width) * 0.5
        let cy = Double(height) * 0.5
        let cosA = cos(-angleRadians)
        let sinA = sin(-angleRadians)

        // Render pattern in y-up coordinates: a point (x, y_up) in the current frame comes from
        // inverting the forward warp (shear, rotation, translation) applied to the reference scene.
        for row in 0..<height {
            let yUp = Double(height - 1 - row) + 0.5
            let ptr = base.advanced(by: row * bpr).assumingMemoryBound(to: UInt8.self)
            for col in 0..<width {
                let x = Double(col) + 0.5
                // Invert forward skew: x_curr = x_rot + shear * (y_up - cy) / height
                let xUnskew = x - shearPixels * (yUp - cy) / Double(height)
                // Invert forward translation & rotation around center.
                let dx = xUnskew - tx - cx
                let dy = yUp - ty - cy
                let sx = cx + cosA * dx - sinA * dy
                let sy = cy + sinA * dx + cosA * dy

                // Non-periodic multi-scale textured scene with crisp, unique geometric landmarks
                // (so Vision's homographic keypoint matcher locks unambiguously without periodic
                // aliasing, while keeping smooth tone transitions for clean ProRes encoding).
                let nx = sx / Double(width)
                let ny = sy / Double(height)
                let waveLuma = 16.0 * sin(sx * 0.19 + sy * 0.11) + 12.0 * cos(sx * 0.23 - sy * 0.17)
                var r = 92.0 + 38.0 * nx + 18.0 * ny + waveLuma
                var g = 88.0 + 28.0 * ny - 14.0 * nx + waveLuma
                var b = 102.0 - 22.0 * nx + 24.0 * ny + waveLuma

                // Soft-edged distinct landmark rectangles & crosses at non-periodic positions.
                func box(_ lx: Double, _ ly: Double, _ hw: Double, _ hh: Double) -> Double {
                    let dx = max(0.0, abs(sx - lx) - hw)
                    let dy = max(0.0, abs(sy - ly) - hh)
                    let d = hypot(dx, dy)
                    return max(0.0, 1.0 - d / 1.5)
                }
                let l1 = box(cx * 0.42, cy * 0.48, 7.0, 5.0)
                let l2 = box(cx * 1.48, cy * 0.44, 6.0, 8.0)
                let l3 = box(cx * 0.56, cy * 1.46, 9.0, 5.0)
                let l4 = box(cx * 1.36, cy * 1.52, 5.0, 7.0)
                let l5 = box(cx * 0.94, cy * 0.88, 6.0, 6.0)
                let l6 = box(cx * 1.62, cy * 1.02, 5.0, 4.0)
                let l7 = box(cx * 0.28, cy * 1.05, 4.0, 6.0)
                let l8 = box(cx * 1.05, cy * 1.32, 4.0, 4.0)
                let l9 = box(cx * 0.72, cy * 0.62, 3.5, 5.5)
                let l10 = box(cx * 1.22, cy * 0.76, 5.5, 3.5)

                // Smooth chroma tint + crisp luminance landmarks so Vision locks cleanly while
                // 4:2:2 ProRes encoding preserves high RGB PSNR (matching natural footage).
                let lumaDelta = 72.0 * l1 - 54.0 * l2 + 66.0 * l3 - 48.0 * l4 + 62.0 * l5
                    + 68.0 * l6 - 52.0 * l7 + 58.0 * l8 - 44.0 * l9 + 64.0 * l10
                r += lumaDelta
                g += lumaDelta
                b += lumaDelta

                let rVal = UInt8(clamping: Int(r.rounded()))
                let gVal = UInt8(clamping: Int(g.rounded()))
                let bVal = UInt8(clamping: Int(b.rounded()))
                let off = col * 4
                ptr[off] = bVal
                ptr[off + 1] = gVal
                ptr[off + 2] = rVal
                ptr[off + 3] = 255
            }
        }
        return pixelBuffer
    }

    /// Generates a tiny synthetic vertical-bar buffer skewed horizontally by `shearPixels` (px per full height).
    private static func makeVerticalBarSkewBuffer(
        width: Int,
        height: Int,
        shearPixels: Double
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer = buffer else {
            throw LuttyError.message("Could not allocate skew buffer.")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw LuttyError.message("Missing skew base address.")
        }
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let cy = Double(height) * 0.5

        for row in 0..<height {
            let yUp = Double(height - 1 - row) + 0.5
            let ptr = base.advanced(by: row * bpr).assumingMemoryBound(to: UInt8.self)
            for col in 0..<width {
                let x = Double(col) + 0.5
                // Forward skew: vertical line x0 moves to x = x0 + shearPixels * (yUp - cy) / height.
                let xScene = x - shearPixels * (yUp - cy) / Double(height)
                // Crisp vertical bars with smooth 1.5 px edges plus subtle vertical texture so optical flow locks cleanly.
                let stripePhase = sin(xScene * (2.0 * .pi / 24.0))
                let bar = 128.0 + 100.0 * tanh(stripePhase * 4.0)
                let fine = 18.0 * sin(xScene * 0.75) * cos(yUp * 0.25)
                let v = UInt8(clamping: Int((bar + fine).rounded()))
                let off = col * 4
                ptr[off] = v
                ptr[off + 1] = v
                ptr[off + 2] = v
                ptr[off + 3] = 255
            }
        }
        return pixelBuffer
    }

    private static func writeSyntheticVideo(
        to url: URL,
        width: Int,
        height: Int,
        fps: Int32,
        frameCount: Int,
        makeFrame: (Int) throws -> CVPixelBuffer
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 4_000_000,
                AVVideoMaxKeyFrameIntervalKey: 1,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start synthetic writer.")
        }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            let pb = try makeFrame(i)
            let pts = CMTime(value: Int64(i), timescale: fps)
            guard adaptor.append(pb, withPresentationTime: pts) else {
                throw writer.error ?? LuttyError.message("Could not append synthetic frame \(i).")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Synthetic writer did not complete.")
        }
    }

    private static func renderRGBA8(_ image: CIImage, context: CIContext) -> (width: Int, height: Int, pixels: [UInt8]) {
        let extent = image.extent.integral
        let w = max(1, Int(extent.width))
        let h = max(1, Int(extent.height))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { raw in
            context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: w * 4,
                bounds: extent,
                format: .RGBA8,
                colorSpace: GradeEngine.rec709
            )
        }
        return (w, h, pixels)
    }

    private static func psnr(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var mse = 0.0
        var count = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 {
                let d = Double(a[i + c]) - Double(b[i + c])
                mse += d * d
                count += 1
            }
        }
        mse /= Double(max(1, count))
        if mse < 1e-12 { return 99.0 }
        return 10.0 * log10((255.0 * 255.0) / mse)
    }

    private static func countBlackBorderPixels(_ pixels: [UInt8], width: Int, height: Int) -> Int {
        var blackCount = 0
        func isBorderBlank(x: Int, y: Int) -> Bool {
            let idx = (y * width + x) * 4
            let r = pixels[idx], g = pixels[idx + 1], b = pixels[idx + 2], a = pixels[idx + 3]
            return a < 250 || (r < 3 && g < 3 && b < 3)
        }
        for x in 0..<width {
            if isBorderBlank(x: x, y: 0) { blackCount += 1 }
            if height > 1, isBorderBlank(x: x, y: height - 1) { blackCount += 1 }
        }
        for y in 1..<max(1, height - 1) {
            if isBorderBlank(x: 0, y: y) { blackCount += 1 }
            if width > 1, isBorderBlank(x: width - 1, y: y) { blackCount += 1 }
        }
        return blackCount
    }

    // MARK: - 1. Settings & Validation

    @Test(.fastTest) func settingsDefaultsValidationAndTolerantDecoding() throws {
        let defaults = StabilisationSettings()
        #expect(defaults.isDefault)
        #expect(defaults.isValid)
        #expect(defaults.mode == .smooth)
        #expect(defaults.strength == 0.5)
        #expect(defaults.maxZoom == 1.25)
        #expect(defaults.framing == .cropToFill)
        #expect(defaults.rollingShutter == .off)
        #expect(defaults.tripodReferenceSourceTime == nil)

        // Tolerant decode fills omitted keys.
        let partial = try JSONDecoder().decode(StabilisationSettings.self, from: Data(#"{"enabled":true,"mode":"tripod"}"#.utf8))
        #expect(partial.enabled == true)
        #expect(partial.mode == .tripod)
        #expect(partial.strength == 0.5)
        #expect(partial.maxZoom == 1.25)
        #expect(partial.isValid)

        // Out-of-range numeric values survive decode so strict validation rejects them.
        let badStrength = try JSONDecoder().decode(StabilisationSettings.self, from: Data(#"{"enabled":true,"strength":1.5}"#.utf8))
        #expect(!badStrength.isValid)
        #expect(badStrength.clamped.strength == 1.0)

        let badZoom = try JSONDecoder().decode(StabilisationSettings.self, from: Data(#"{"enabled":true,"maxZoom":1.02}"#.utf8))
        #expect(!badZoom.isValid)
        #expect(badZoom.clamped.maxZoom == 1.05)

        let badRef = try JSONDecoder().decode(StabilisationSettings.self, from: Data(#"{"enabled":true,"tripodReferenceSourceTime":-1.0}"#.utf8))
        #expect(!badRef.isValid)
        #expect(badRef.clamped.tripodReferenceSourceTime == nil)
    }

    // MARK: - 2. Coordinate Closure (Rotation + Translation + Inverse)

    @Test(.fastTest) func rotationTranslationAndInverseClosure() throws {
        let size = CGSize(width: 1280, height: 720)
        let center = CGPoint(x: 640, y: 360)
        let angle = 5.0 * Double.pi / 180.0
        let rot = StabilisationMath.similarityMatrix(.init(tx: 0, ty: 0, angle: angle, logScale: 0), around: center)
        let trans = StabilisationMath.translation(24, -16)
        let forward = trans * rot
        let inverse = forward.inverse

        let track = StabilisationMotionTrack(
            sourceDimensions: size,
            frameTimestamps: [
                .init(value: 0, timescale: 30),
                .init(value: 1, timescale: 30),
                .init(value: 2, timescale: 30),
            ],
            deltas: [
                .identity,
                .fromHomography(forward, sourceDimensions: size),
                .fromHomography(inverse, sourceDimensions: size),
            ]
        )

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .tripod, maxZoom: 1.5, framing: .keepFullFrame)
        let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)

        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 1280, y: 0),
            CGPoint(x: 1280, y: 720),
            CGPoint(x: 0, y: 720),
        ]
        // Frame 1 shifted by `forward`, so corrective warp E[1] = forward^{-1} restores corners back to frame 0.
        let warp1 = solution.warp(atSourceTime: CMTime(value: 1, timescale: 30))
        let warp2 = solution.warp(atSourceTime: CMTime(value: 2, timescale: 30))
        for corner in corners {
            let moved1 = try #require(StabilisationMath.project(forward, corner))
            let restored1 = try #require(StabilisationMath.project(warp1.homography, moved1))
            #expect(hypot(restored1.x - corner.x, restored1.y - corner.y) < 1e-6)

            // Frame 2 returned via inverse, so cumulative pose C[2] == I and E[2] == I (exact closure).
            let restored2 = try #require(StabilisationMath.project(warp2.homography, corner))
            #expect(hypot(restored2.x - corner.x, restored2.y - corner.y) < 1e-6)
        }
    }

    // MARK: - 3. Empirical Vision Registration & Optical Flow Sign Verification

    private actor CachedClipStore {
        static let shared = CachedClipStore()
        private var jitter128URL: URL?

        func jitter128Clip() async throws -> URL {
            if let existing = jitter128URL, FileManager.default.fileExists(atPath: existing.path) {
                return existing
            }
            let dir = FileManager.default.temporaryDirectory
                .appending(path: "lutty-stab-shared-jitter-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appending(path: "jitter-128x72-24f.mp4")
            let width = 128, height = 72
            let fps: Int32 = 24
            let frameCount = 24
            try await StabilisationTests.writeSyntheticVideo(to: url, width: width, height: height, fps: fps, frameCount: frameCount) { i in
                let t = Double(i) / Double(fps)
                let tx = 5.0 * sin(2.0 * .pi * 3.0 * t)
                let ty = 3.0 * cos(2.0 * .pi * 4.0 * t)
                return try StabilisationTests.makeTexturedBuffer(width: width, height: height, tx: tx, ty: ty)
            }
            jitter128URL = url
            return url
        }
    }

    @Test(.tags(.media), .mediaTest) func visionRegistrationAndOpticalFlowSignsMatchCoordinateConvention() throws {
        // Test at 320x180 (within Vision's homographic pyramid resolution range) with a clean
        // translation (+3, +2) and CCW rotation (+3 deg) in y-up coordinates.
        let width = 320
        let height = 180
        let size = CGSize(width: width, height: height)

        // Shift right (+3 px) and up (+2 px in y-up coordinates) with 0 rotation.
        let base = try Self.makeTexturedBuffer(width: width, height: height)
        let shifted = try Self.makeTexturedBuffer(width: width, height: height, tx: 3.0, ty: 2.0)
        let deltaShift = StabilisationAnalyzer.registerPair(previous: base, current: shifted, sourceDimensions: size)
        #expect(deltaShift.confidence > 0)
        #expect(abs(deltaShift.dx - 3.0) < 0.75, "Expected dx ~ +3.0, got \(deltaShift.dx)")
        #expect(abs(deltaShift.dy - 2.0) < 0.75, "Expected dy ~ +2.0, got \(deltaShift.dy)")

        // Counter-clockwise rotation (+3 deg in y-up coordinates).
        let angleRad = 3.0 * Double.pi / 180.0
        let rotated = try Self.makeTexturedBuffer(width: width, height: height, angleRadians: angleRad)
        let deltaRot = StabilisationAnalyzer.registerPair(previous: base, current: rotated, sourceDimensions: size)
        #expect(deltaRot.confidence > 0)
        #expect(abs(deltaRot.dAngle - angleRad) < 0.025, "Expected dAngle ~ \(angleRad), got \(deltaRot.dAngle)")

        // Horizontal rolling-shutter skew (+8 px/height: top shifts right, bottom shifts left).
        let rsW = 128, rsH = 72
        let barsRef = try Self.makeVerticalBarSkewBuffer(width: rsW, height: rsH, shearPixels: 0)
        let barsSkew = try Self.makeVerticalBarSkewBuffer(width: rsW, height: rsH, shearPixels: 8.0)
        let measuredShear = Double(StabilisationAnalyzer.measureRollingShutterShear(
            previous: barsRef, current: barsSkew, sourceDimensions: CGSize(width: rsW, height: rsH)
        ))
        #expect(measuredShear > 4.0 && measuredShear < 13.0, "Expected positive shear ~ +8 px/height, got \(measuredShear)")
    }

    // MARK: - 4. Smooth 70% Shake Attenuation & Pan Preservation

    @Test(.fastTest) func smoothModeAttenuatesHighFreqShakeAndPreservesPan() {
        let size = CGSize(width: 1280, height: 720)
        let frameCount = 90
        let fps: Int32 = 30

        func panPose(_ i: Int) -> (tx: Double, ty: Double) {
            (2.0 * Double(i), -0.5 * Double(i))
        }
        func jitter(_ i: Int) -> (jx: Double, jy: Double, jAngle: Double) {
            let t = Double(i) / Double(fps)
            let jx = 18.0 * sin(2.0 * .pi * 3.5 * t)
            let jy = 12.0 * cos(2.0 * .pi * 4.2 * t)
            let jAngle = (1.8 * .pi / 180.0) * sin(2.0 * .pi * 2.8 * t)
            return (jx, jy, jAngle)
        }

        let track = Self.makeTrack(size: size, fps: fps, frameCount: frameCount, poseAt: { i in
            let pan = panPose(i)
            let j = jitter(i)
            return (pan.tx + j.jx, pan.ty + j.jy, j.jAngle, 0)
        })

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(
            enabled: true, mode: .smooth, strength: 0.7, maxZoom: 1.50, framing: .keepFullFrame
        )
        let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)

        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var rawTransSq = 0.0
        var resTransSq = 0.0
        var rawRotSq = 0.0
        var resRotSq = 0.0
        var endResidualX = 0.0

        for i in 0..<frameCount {
            let pan = panPose(i)
            let j = jitter(i)
            rawTransSq += j.jx * j.jx + j.jy * j.jy
            rawRotSq += j.jAngle * j.jAngle

            let warp = solution.warp(atSourceTime: CMTime(value: Int64(i), timescale: fps))
            let pose = StabilisationMath.similarityMatrix(
                .init(tx: pan.tx + j.jx, ty: pan.ty + j.jy, angle: j.jAngle, logScale: 0),
                around: center
            )
            // Stabilised pose = E[i] * C[i]
            let stabPose = StabilisationMath.normalizedHomography(warp.homography * pose)
            let toOrigin = StabilisationMath.translation(-Double(center.x), -Double(center.y))
            let fromOrigin = StabilisationMath.translation(Double(center.x), Double(center.y))
            let stabSim = StabilisationMath.decomposeSimilarity(toOrigin * stabPose * fromOrigin)

            let errX = stabSim.tx - pan.tx
            let errY = stabSim.ty - pan.ty
            resTransSq += errX * errX + errY * errY
            resRotSq += stabSim.angle * stabSim.angle
            if i == frameCount - 1 {
                endResidualX = abs(errX)
            }
        }

        let transReduction = 1.0 - sqrt(resTransSq / rawTransSq)
        let rotReduction = 1.0 - sqrt(resRotSq / rawRotSq)
        let totalPanX = panPose(frameCount - 1).tx
        let endpointDrift = endResidualX / max(1.0, abs(totalPanX))

        print(String(
            format: "Stabilisation smooth 70%% metrics: transReduction=%.1f%%, rotReduction=%.1f%%, panDrift=%.2f%%",
            transReduction * 100, rotReduction * 100, endpointDrift * 100
        ))
        #expect(transReduction >= 0.75, "Translation RMS reduction \(transReduction) < 0.75")
        #expect(rotReduction >= 0.70, "Rotation RMS reduction \(rotReduction) < 0.70")
        #expect(endpointDrift <= 0.05, "Intentional pan endpoint drift \(endpointDrift) > 0.05")
    }

    // MARK: - 5. Tripod Lock Accuracy & Custom Reference Time

    @Test(.fastTest) func tripodLockReducesCornerJitterAndHonoursReferenceTime() throws {
        let size = CGSize(width: 1280, height: 720)
        let frameCount = 90
        let fps: Int32 = 30
        let center = CGPoint(x: 640, y: 360)

        let track = Self.makeTrack(size: size, fps: fps, frameCount: frameCount, poseAt: { i in
            let t = Double(i) / Double(fps)
            let tx = 15.0 * sin(2.0 * .pi * 2.5 * t)
            let ty = 10.0 * cos(2.0 * .pi * 3.1 * t)
            let ang = (1.5 * .pi / 180.0) * sin(2.0 * .pi * 1.9 * t)
            return (tx, ty, ang, 0)
        })

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(
            enabled: true, mode: .tripod, maxZoom: 1.40, framing: .cropToFill, tripodReferenceSourceTime: 1.0
        )
        let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)

        // Frame 30 (1.0 s) is the reference pose -> homography must be identity.
        let refWarp = solution.warp(atSourceTime: CMTime(value: 30, timescale: fps))
        let refProj = try #require(StabilisationMath.project(refWarp.homography, CGPoint(x: 100, y: 200)))
        #expect(hypot(refProj.x - 100, refProj.y - 200) < 1e-6)

        // Across all 90 frames, corner jitter relative to reference pose must be <= 1.5 px RMS.
        let refPose = StabilisationMath.similarityMatrix(
            .init(
                tx: 15.0 * sin(2.0 * .pi * 2.5 * 1.0),
                ty: 10.0 * cos(2.0 * .pi * 3.1 * 1.0),
                angle: (1.5 * .pi / 180.0) * sin(2.0 * .pi * 1.9 * 1.0),
                logScale: 0
            ),
            around: center
        )
        let corners = [CGPoint(x: 100, y: 100), CGPoint(x: 1180, y: 100), CGPoint(x: 1180, y: 620), CGPoint(x: 100, y: 620)]
        var sumSq = 0.0
        var samples = 0
        for i in 0..<frameCount {
            let t = Double(i) / Double(fps)
            let pose = StabilisationMath.similarityMatrix(
                .init(
                    tx: 15.0 * sin(2.0 * .pi * 2.5 * t),
                    ty: 10.0 * cos(2.0 * .pi * 3.1 * t),
                    angle: (1.5 * .pi / 180.0) * sin(2.0 * .pi * 1.9 * t),
                    logScale: 0
                ),
                around: center
            )
            let warp = solution.warp(atSourceTime: CMTime(value: Int64(i), timescale: fps))
            for c in corners {
                let inFrame = try #require(StabilisationMath.project(pose, c))
                let stabilized = try #require(StabilisationMath.project(warp.homography, inFrame))
                let expected = try #require(StabilisationMath.project(refPose, c))
                let d = hypot(stabilized.x - expected.x, stabilized.y - expected.y)
                sumSq += d * d
                samples += 1
            }
        }
        let rms = sqrt(sumSq / Double(samples))
        #expect(rms <= 1.5, "Tripod corner RMS \(rms) px > 1.5 px")
    }

    // MARK: - 6. Zero Black Border Invariant Across Modes, Geometry, & Crops

    @Test(.fastTest) func zeroBlackBordersAcrossModesRotationsFlipsStraightenAndCrops() {
        let size = CGSize(width: 128, height: 72)
        let extent = CGRect(origin: .zero, size: size)
        let track = Self.makeTrack(size: size, fps: 30, frameCount: 24, poseAt: { i in
            let t = Double(i) / 30.0
            return (
                tx: 5.0 * sin(2.0 * .pi * 3.0 * t),
                ty: 3.5 * cos(2.0 * .pi * 4.0 * t),
                angle: (2.5 * .pi / 180.0) * sin(2.0 * .pi * 2.5 * t),
                logScale: 0
            )
        }, shearAt: { i in
            4.0 * sin(2.0 * .pi * 3.0 * Double(i) / 30.0)
        })

        let engine = GradeEngine()
        let brightSource = CIImage(color: CIColor(red: 0.7, green: 0.5, blue: 0.3, alpha: 1.0)).cropped(to: extent)

        struct Config {
            let label: String
            let mode: StabilisationSettings.Mode
            let quarterTurns: Int
            let flipH: Bool
            let straighten: Double
            let distortion: Double
            let vertical: Double
            let horizontal: Double
            let stretch: Double
            let crop: FrameCrop
            let cropRect: CGRect?
            let rollingShutter: StabilisationSettings.RollingShutterLevel

            init(
                label: String,
                mode: StabilisationSettings.Mode,
                quarterTurns: Int = 0,
                flipH: Bool = false,
                straighten: Double = 0,
                distortion: Double = 0,
                vertical: Double = 0,
                horizontal: Double = 0,
                stretch: Double = 1.0,
                crop: FrameCrop = .original,
                cropRect: CGRect? = nil,
                rollingShutter: StabilisationSettings.RollingShutterLevel = .off
            ) {
                self.label = label
                self.mode = mode
                self.quarterTurns = quarterTurns
                self.flipH = flipH
                self.straighten = straighten
                self.distortion = distortion
                self.vertical = vertical
                self.horizontal = horizontal
                self.stretch = stretch
                self.crop = crop
                self.cropRect = cropRect
                self.rollingShutter = rollingShutter
            }
        }

        let configs: [Config] = [
            .init(label: "Smooth 16:9", mode: .smooth, rollingShutter: .medium),
            .init(label: "Tripod 16:9", mode: .tripod),
            .init(label: "Rotated 90", mode: .smooth, quarterTurns: 1),
            .init(label: "Flipped H", mode: .smooth, flipH: true),
            .init(label: "Straightened", mode: .smooth, straighten: 4.5),
            .init(label: "Barrel distortion > 0", mode: .smooth, distortion: 0.45),
            .init(label: "Pincushion distortion < 0", mode: .smooth, distortion: -0.45),
            .init(label: "Perspective V+H", mode: .smooth, vertical: 12, horizontal: -10),
            .init(label: "Stretch narrow", mode: .smooth, stretch: 0.75),
            .init(label: "Stretch wide", mode: .smooth, stretch: 1.35),
            .init(label: "Square 1:1", mode: .smooth, crop: .square),
            .init(label: "Vertical 9:16", mode: .smooth, crop: .vertical),
            .init(label: "Free custom crop", mode: .smooth, cropRect: CGRect(x: 0.12, y: 0.15, width: 0.65, height: 0.70), rollingShutter: .low),
        ]

        for cfg in configs {
            var grade = Grade()
            grade.geometry.quarterTurns = cfg.quarterTurns
            grade.geometry.flipHorizontal = cfg.flipH
            grade.geometry.straighten = cfg.straighten
            grade.geometry.distortion = cfg.distortion
            grade.geometry.vertical = cfg.vertical
            grade.geometry.horizontal = cfg.horizontal
            grade.geometry.stretch = cfg.stretch
            grade.crop = cfg.crop
            grade.cropRectangle = cfg.cropRect
            grade.stabilisation = StabilisationSettings(
                enabled: true, mode: cfg.mode, strength: 0.75, maxZoom: 1.45,
                framing: .cropToFill, rollingShutter: cfg.rollingShutter
            )
            let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)
            grade.stabilisationSolution = solution

            for frameIdx in [0, 5, 11, 17, 23] {
                let pts = CMTime(value: Int64(frameIdx), timescale: 30)
                let rendered = engine.render(brightSource, with: grade, at: pts.seconds, sourceTime: pts)
                let bitmap = Self.renderRGBA8(rendered, context: engine.context)
                let blacks = Self.countBlackBorderPixels(bitmap.pixels, width: bitmap.width, height: bitmap.height)
                #expect(blacks == 0, "Config '\(cfg.label)' frame \(frameIdx) produced \(blacks) black/transparent border pixels")
            }
        }
    }

    // MARK: - 7. Crop-Margin Reuse (1:1 on 16:9)

    @Test(.fastTest) func squareCropOn16x9ReusesHorizontalMargin() {
        let size = CGSize(width: 1280, height: 720)
        let track = Self.makeTrack(size: size, fps: 30, frameCount: 60, poseAt: { i in
            let t = Double(i) / 30.0
            return (tx: 20.0 * sin(2.0 * .pi * 3.0 * t), ty: 0, angle: 0, logScale: 0)
        })

        var fullGrade = Grade()
        fullGrade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.7, maxZoom: 1.35)
        let fullSolution = StabilisationSolver.solve(track: track, settings: fullGrade.stabilisation, grade: fullGrade)
        #expect(fullSolution.minimumZoom > 1.02)

        var squareGrade = fullGrade
        squareGrade.crop = .square
        let squareSolution = StabilisationSolver.solve(track: track, settings: squareGrade.stabilisation, grade: squareGrade)
        #expect(squareSolution.minimumZoom <= 1.02, "Expected <= 1.02 with crop margin reuse, got \(squareSolution.minimumZoom)")
        #expect(squareSolution.usesCropMargin)
    }

    // MARK: - 8. Soft Border Clamping Under MaxZoom

    @Test(.fastTest) func softBorderClampingRespectsMaxZoomAndKeepsZeroBlackBorders() {
        let size = CGSize(width: 128, height: 72)
        let extent = CGRect(origin: .zero, size: size)
        // Sharp outlier spike in the middle of the clip that would otherwise demand > 1.4x zoom.
        let track = Self.makeTrack(size: size, fps: 30, frameCount: 30, poseAt: { i in
            let spike = (12...16).contains(i) ? 22.0 : 2.0 * sin(Double(i))
            return (tx: spike, ty: 0, angle: 0, logScale: 0)
        })

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .tripod, maxZoom: 1.15, framing: .cropToFill)
        let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)

        #expect(solution.minimumZoom <= 1.15 + 1e-6)
        #expect(solution.clampedFrameCount > 0)
        #expect(!solution.clampedRanges.isEmpty)

        let engine = GradeEngine()
        grade.stabilisationSolution = solution
        let bright = CIImage(color: CIColor(red: 0.4, green: 0.8, blue: 0.6, alpha: 1.0)).cropped(to: extent)
        for i in [0, 12, 14, 16, 25] {
            let pts = CMTime(value: Int64(i), timescale: 30)
            let rendered = engine.render(bright, with: grade, at: pts.seconds, sourceTime: pts)
            let bmp = Self.renderRGBA8(rendered, context: engine.context)
            #expect(Self.countBlackBorderPixels(bmp.pixels, width: bmp.width, height: bmp.height) == 0)
        }
    }

    // MARK: - 9. Timeline Cut Recalculation Drops Zoom Without Re-Analysis

    @Test(.fastTest) func solverTimelineCutDropsMinimumZoom() {
        let size = CGSize(width: 1280, height: 720)
        let fps: Int32 = 24
        let frameCount = 48
        let track = Self.makeTrack(size: size, fps: fps, frameCount: frameCount, poseAt: { i in
            if i < 12 {
                return (tx: i % 2 == 0 ? 45.0 : -45.0, ty: i % 2 == 0 ? 28.0 : -28.0, angle: 0, logScale: 0)
            }
            return (tx: 3.0 * sin(Double(i) * 0.5), ty: 2.0 * cos(Double(i) * 0.5), angle: 0, logScale: 0)
        })
        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.75, maxZoom: 1.50)
        let fullSolution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)

        var timeline = TimelineEdits()
        let duration = track.sourceDuration.cmTime
        _ = timeline.split(at: CMTime(value: 14, timescale: fps), sourceDuration: duration)
        if let firstSeg = timeline.segments(sourceDuration: duration).first {
            _ = timeline.delete(segmentID: firstSeg.id, sourceDuration: duration.seconds)
        }
        let timeMap = timeline.timeMap(sourceDuration: duration)
        let trimmedSolution = StabilisationSolver.solve(
            track: track,
            settings: grade.stabilisation,
            grade: grade,
            timeMap: timeMap
        )
        let zoomDrop = fullSolution.minimumZoom - trimmedSolution.minimumZoom
        #expect(zoomDrop >= 0.05, "Expected pure-CPU solver zoom drop >= 0.05; full=\(fullSolution.minimumZoom), trimmed=\(trimmedSolution.minimumZoom)")
    }

    @Test(.tags(.media), .mediaTest)
    func timelineCutDropsMinimumZoomWithoutReanalysis() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = tempDir.appending(path: "bump.mp4")
        let width = 128, height = 72
        let fps: Int32 = 24
        let frameCount = 24 // 1.0 second
        // Violent bump in first 0.35s (frames 0..8), calm afterwards (frames 9..23).
        try await Self.writeSyntheticVideo(to: clipURL, width: width, height: height, fps: fps, frameCount: frameCount) { i in
            let bumpX: Double = i < 8 ? (i % 2 == 0 ? 11.0 : -11.0) : 0.8 * sin(Double(i) * 0.7)
            let bumpY: Double = i < 8 ? (i % 2 == 0 ? 6.0 : -6.0) : 0.4 * cos(Double(i) * 0.6)
            return try Self.makeTexturedBuffer(width: width, height: height, tx: bumpX, ty: bumpY)
        }

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)

        let first = try await analyzer.analyze(source: clipURL, includeRollingShutter: false)
        #expect(!first.cached)

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.75, maxZoom: 1.50)
        let fullSolution = StabilisationSolver.solve(track: first.track, settings: grade.stabilisation, grade: grade)

        // Delete the violent intro [0s .. 0.4s] on the timeline.
        var timeline = TimelineEdits()
        let duration = first.track.sourceDuration.cmTime
        _ = timeline.split(at: CMTime(value: 10, timescale: fps), sourceDuration: duration)
        if let firstSeg = timeline.segments(sourceDuration: duration).first {
            _ = timeline.delete(segmentID: firstSeg.id, sourceDuration: duration.seconds)
        }
        let timeMap = timeline.timeMap(sourceDuration: duration)

        // Re-fetching from analyzer must hit cache (zero second Vision run).
        let second = try await analyzer.analyze(source: clipURL, includeRollingShutter: false)
        #expect(second.cached)

        let trimmedSolution = StabilisationSolver.solve(
            track: second.track,
            settings: grade.stabilisation,
            grade: grade,
            timeMap: timeMap
        )
        let zoomDrop = fullSolution.minimumZoom - trimmedSolution.minimumZoom
        #expect(zoomDrop >= 0.08, "Expected minimumZoom drop >= 0.08 after trimming bump; full=\(fullSolution.minimumZoom), trimmed=\(trimmedSolution.minimumZoom)")
    }

    // MARK: - 10. 18,000-Frame Solver Performance

    @Test(.fastTest) func solverPerformanceAt18000Frames() {
        let frameCount = 18_000 // 10 minutes @ 30 fps
        let track = Self.makeTrack(size: CGSize(width: 1920, height: 1080), fps: 30, frameCount: frameCount, poseAt: { i in
            let t = Double(i) / 30.0
            return (
                tx: 0.5 * Double(i) + 12.0 * sin(2.0 * .pi * 3.0 * t),
                ty: 8.0 * cos(2.0 * .pi * 2.5 * t),
                angle: 0.015 * sin(2.0 * .pi * 2.2 * t),
                logScale: 0
            )
        })

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.6, maxZoom: 1.25)

        let start = ContinuousClock.now
        let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)
        let elapsed = start.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15

        #expect(solution.frameCount == frameCount)
        #expect(solution.segmentCount == 1)
        #expect(solution.minimumZoom >= 1.0 && solution.minimumZoom <= 1.25 + 1e-6)
        // Debug builds are unoptimized and run in parallel with ~95 other test suites;
        // enforce a tight budget in optimized builds and a non-quadratic ceiling in debug.
        print("StabilisationSolver 18,000-frame solve time: \(String(format: "%.2f", elapsedMs)) ms")
        #if DEBUG
        #expect(elapsedMs < 5000.0, "18k-frame solve took \(elapsedMs) ms in debug")
        #else
        #expect(elapsedMs < 50.0, "18k-frame solve took \(elapsedMs) ms in release")
        #endif
    }

    // MARK: - 11. End-to-End Vision + Cache + Preview/Export Parity

    @Test(.tags(.media), .mediaTest)
    func endToEndVisionAnalysisCacheHitAndPreviewExportParity() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = try await CachedClipStore.shared.jitter128Clip()
        let fps: Int32 = 24
        let frameCount = 24

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)

        let first = try await analyzer.analyze(source: clipURL)
        #expect(!first.cached)
        #expect(first.track.frameCount == frameCount)
        #expect(first.track.reliableFrameRatio >= 0.8)

        // Second call hits memory/disk cache; fresh analyzer instance hits persistent AnalysisArtifactStore!
        let second = try await analyzer.analyze(source: clipURL)
        #expect(second.cached)

        let freshAnalyzer = StabilisationAnalyzer(cache: cache)
        let diskHit = try await freshAnalyzer.analyze(source: clipURL)
        #expect(diskHit.cached)
        #expect(diskHit.track == first.track)

        // Render preview frame & export clip at the same edited time via TaskLocal override.
        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.7, maxZoom: 1.35)
        let exportURL = tempDir.appending(path: "exported.mov")

        let sawAnalysing = OSAllocatedUnfairLock(initialState: false)
        try await StabilisationAnalyzer.$override.withValue(freshAnalyzer) {
            try await ProductionExport.run(
                source: clipURL,
                grade: grade,
                destination: exportURL,
                preset: "high-def-video",
                aspect: "keep",
                includeLocation: false,
                settings: ["codec": "prores-422"],
                progress: { event in
                    if case .analysing = event {
                        sawAnalysing.withLock { $0 = true }
                    }
                }
            )
        }
        #expect(sawAnalysing.withLock { $0 })

        let engine = GradeEngine()
        let checkTime = CMTime(value: 10, timescale: fps)
        let previewFrame = try await StabilisationAnalyzer.$override.withValue(freshAnalyzer) {
            try await engine.captureVideoFrame(from: clipURL, at: checkTime, with: grade)
        }
        let exportedFrame = try await engine.captureVideoFrame(from: exportURL, at: checkTime, with: Grade())

        // Also check direct in-memory ProductionExport.render parity on the exact same decoded frame.
        let prepared = try await StabilisationAnalyzer.$override.withValue(freshAnalyzer) {
            try await engine.preparedGrade(for: clipURL, with: grade)
        }
        let raw = try await engine.editedVideoFrameWithSourceTime(from: clipURL, at: checkTime, with: prepared)
        let plan = try await ProductionExport.plan(
            source: clipURL, grade: prepared, destination: exportURL,
            preset: "high-def-video", aspect: "keep", settings: ["codec": "prores-422"]
        )
        let directExportImage = ProductionExport.render(
            raw.image, plan: plan, grade: prepared, engine: engine, opaque: true,
            time: raw.time, pictureOwner: raw.pictureOwner, sourceTime: raw.sourceTime
        )
        let directExportBMP = Self.renderRGBA8(directExportImage, context: engine.context)

        let previewBMP = Self.renderRGBA8(previewFrame.image, context: engine.context)
        let exportBMP = Self.renderRGBA8(exportedFrame.image, context: engine.context)
        #expect(previewBMP.width == exportBMP.width)
        #expect(previewBMP.height == exportBMP.height)
        #expect(Self.countBlackBorderPixels(exportBMP.pixels, width: exportBMP.width, height: exportBMP.height) == 0)

        let inMemoryPSNR = Self.psnr(previewBMP.pixels, directExportBMP.pixels)
        let qualityPSNR = Self.psnr(previewBMP.pixels, exportBMP.pixels)
        print("Stabilisation preview vs export PSNR: inMemory=\(String(format: "%.2f", inMemoryPSNR)) dB, encoded=\(String(format: "%.2f", qualityPSNR)) dB, warpZoom=\(prepared.stabilisationSolution?.minimumZoom ?? 0), rawSourceTime=\(raw.sourceTime?.seconds ?? -1)")
        #expect(inMemoryPSNR >= 60.0)
        #expect(qualityPSNR >= 42.0, "Preview vs export PSNR \(qualityPSNR) dB < 42 dB")
    }

    // MARK: - 12. Rolling-Shutter Synthetic Skew Reduction

    @Test(.tags(.media), .mediaTest)
    func rollingShutterMediumReducesVerticalEdgeSlantByAtLeast50Percent() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-rs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = tempDir.appending(path: "skew.mp4")
        let width = 160, height = 90
        let fps: Int32 = 24
        let frameCount = 36
        // Stationary 2D grid scene (crisp vertical bars + subtle horizontal wave so every strip has
        // strong horizontal optical-flow contrast while horizontal structure constrains homography).
        // 3 full symmetric cycles over 1.5s (+/-10 px/height) so interior peak has ~0 smoothed baseline.
        let skewSchedule: (Int) -> Double = { i in
            10.0 * sin(2.0 * .pi * 2.0 * Double(i) / Double(fps))
        }
        try await Self.writeSyntheticVideo(to: clipURL, width: width, height: height, fps: fps, frameCount: frameCount) { i in
            let shear = skewSchedule(i)
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary,
                &buffer
            )
            guard status == kCVReturnSuccess, let pixelBuffer = buffer else {
                throw LuttyError.message("Could not allocate skew grid buffer.")
            }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
            let base = CVPixelBufferGetBaseAddress(pixelBuffer)!
            let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let cy = Double(height) * 0.5
            for row in 0..<height {
                let yUp = Double(height - 1 - row) + 0.5
                let ptr = base.advanced(by: row * bpr).assumingMemoryBound(to: UInt8.self)
                // Subtle horizontal wave + textured boxes shear horizontally with xScene so optical flow
                // tracks full shear cleanly while homography sees both horizontal & vertical edges.
                let horizWave = 22.0 * sin(yUp * (2.0 * .pi / 26.0))
                for col in 0..<width {
                    let x = Double(col) + 0.5
                    let xScene = x - shear * (yUp - cy) / Double(height)
                    let stripePhase = sin(xScene * (2.0 * .pi / 28.0))
                    let bar = 128.0 + 90.0 * tanh(stripePhase * 4.0)
                    let luma = bar + horizWave * cos(xScene * (2.0 * .pi / 56.0))
                    let v = UInt8(clamping: Int(luma.rounded()))
                    let off = col * 4
                    ptr[off] = v
                    ptr[off + 1] = v
                    ptr[off + 2] = v
                    ptr[off + 3] = 255
                }
            }
            return pixelBuffer
        }

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)
        let analysis = try await analyzer.analyze(source: clipURL, includeRollingShutter: true)
        #expect(analysis.track.includesRollingShutter)

        // Run in `.smooth` mode comparing `.medium` vs `.off` to isolate strip-shear correction
        // from Tripod mode's full projective homography.
        var gradeOff = Grade()
        gradeOff.stabilisation = StabilisationSettings(
            enabled: true, mode: .smooth, strength: 0.75, maxZoom: 1.45, framing: .cropToFill,
            rollingShutter: .off
        )
        gradeOff.stabilisationSolution = StabilisationSolver.solve(
            track: analysis.track, settings: gradeOff.stabilisation, grade: gradeOff
        )

        var gradeMedium = gradeOff
        gradeMedium.stabilisation.rollingShutter = .medium
        gradeMedium.stabilisationSolution = StabilisationSolver.solve(
            track: analysis.track, settings: gradeMedium.stabilisation, grade: gradeMedium
        )

        // Pick an interior peak-skew frame (i = 15 -> sin(2.5 * pi) = +1.0 -> +10 px/height slant).
        let peakIndex = 15
        let peakPTS = CMTime(value: Int64(peakIndex), timescale: fps)
        let engine = GradeEngine()
        let timeline = try await VideoFrameTimeline.load(from: clipURL)
        let rawDecoded = try await timeline.frameWithTimestamp(at: peakPTS, input: .display)
        let offImage = engine.render(rawDecoded.image, with: gradeOff, at: peakPTS.seconds, sourceTime: rawDecoded.time)
        let mediumImage = engine.render(rawDecoded.image, with: gradeMedium, at: peakPTS.seconds, sourceTime: rawDecoded.time)

        func measureVerticalSlant(_ image: CIImage) -> Double {
            let bmp = Self.renderRGBA8(image, context: engine.context)
            // Measure horizontal shift between an upper band (y = 20% from top) and lower band (y = 80% from top)
            // via 1D cross-correlation of the luminance profiles across the middle 60% of width.
            let yTop = bmp.height / 5
            let yBot = (bmp.height * 4) / 5
            let xStart = bmp.width / 5
            let xEnd = (bmp.width * 4) / 5
            func lumaRow(_ y: Int) -> [Double] {
                (0..<bmp.width).map { x in
                    let idx = (y * bmp.width + x) * 4
                    return 0.299 * Double(bmp.pixels[idx]) + 0.587 * Double(bmp.pixels[idx + 1]) + 0.114 * Double(bmp.pixels[idx + 2])
                }
            }
            let topRow = lumaRow(yTop)
            let botRow = lumaRow(yBot)
            var bestLag = 0.0
            var bestErr = Double.infinity
            for lagSteps in -160...160 {
                let lag = Double(lagSteps) * 0.1
                var err = 0.0
                var n = 0
                for x in xStart..<xEnd {
                    let xf = Double(x) + lag
                    let x0 = Int(floor(xf))
                    let x1 = x0 + 1
                    guard x0 >= 0 && x1 < bmp.width else { continue }
                    let f = xf - Double(x0)
                    let topVal = topRow[x0] * (1 - f) + topRow[x1] * f
                    let d = topVal - botRow[x]
                    err += d * d
                    n += 1
                }
                if n > 0, err / Double(n) < bestErr {
                    bestErr = err / Double(n)
                    bestLag = lag
                }
            }
            // Scale band separation (0.6 * H) to full-height slant in pixels.
            return abs(bestLag) / (Double(yBot - yTop) / Double(bmp.height))
        }

        let offSlant = measureVerticalSlant(offImage)
        let mediumSlant = measureVerticalSlant(mediumImage)
        let reduction = 1.0 - (mediumSlant / max(1e-6, offSlant))
        print("Rolling-shutter smooth slant: off=\(String(format: "%.2f", offSlant)) px, medium=\(String(format: "%.2f", mediumSlant)) px, reduction=\(String(format: "%.1f", reduction * 100))%")
        #expect(offSlant > 5.0)
        #expect(reduction >= 0.50, "Rolling shutter slant reduction \(reduction) < 0.50 (off=\(offSlant), medium=\(mediumSlant))")
    }

    // MARK: - 13. FrameTransformStack Alignment with Brush / Smart Mask / Crop / Geometry / Text

    @Test(.fastTest) func frameTransformStackAlignsMaskCropGeometryAndTextUnderStabilisation() throws {
        let size = CGSize(width: 160, height: 100)
        let extent = CGRect(origin: .zero, size: size)
        let center = CGPoint(x: 80, y: 50)

        let warp0 = StabilisationFrameWarp(
            homography: StabilisationMath.similarityMatrix(
                .init(tx: 7, ty: -5, angle: 0.05, logScale: 0),
                around: center
            ),
            rollingShutterShear: 2.5,
            zoom: 1.22,
            zoomCenter: center
        )
        let warp1 = StabilisationFrameWarp(
            homography: StabilisationMath.similarityMatrix(
                .init(tx: -6, ty: 4, angle: -0.04, logScale: 0),
                around: center
            ),
            rollingShutterShear: -2.0,
            zoom: 1.22,
            zoomCenter: center
        )
        let segment = StabilisationSolution.Segment(
            sourceStart: .zero,
            sourceEnd: CMTime(value: 2, timescale: 30),
            frameTimes: [.zero, CMTime(value: 1, timescale: 30)],
            warps: [warp0, warp1],
            minimumZoom: 1.22,
            clampedFrameCount: 0
        )

        var grade = Grade()
        grade.geometry.straighten = 2.5
        grade.crop = .original
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.6, maxZoom: 1.30)
        grade.stabilisationSolution = StabilisationSolution(
            settings: grade.stabilisation,
            sourceExtent: extent,
            segments: [segment],
            frameCount: 2,
            segmentCount: 1,
            minimumZoom: 1.22,
            effectiveSize: CGSize(width: 131, height: 82),
            clampedFrameCount: 0,
            clampedRanges: [],
            safeAreaNormalizedRect: CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9),
            usesCropMargin: false
        )

        // Off-center source point (0.25, 0.72) in lower-left y-up normalized coords.
        let offCenterUV = CGPoint(x: 0.25, y: 0.72)
        let offCenterSrc = CGPoint(x: offCenterUV.x * size.width, y: offCenterUV.y * size.height)
        let stack0 = FrameTransformStack(sourceExtent: extent, grade: grade, stabilisation: warp0)
        let expectedOut = stack0.sourceToOutput(offCenterSrc)

        let source = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25, alpha: 1.0)).cropped(to: extent)
        let engine = GradeEngine()

        // 1. Localized adjustment brush at off-center (0.25, 0.72).
        var brushAdjustments = PictureAdjustments()
        brushAdjustments.exposure = 2.0
        var brushLayer = StyleLayerDecision.adjustmentBrush(
            name: "OffCenterSpot",
            adjustments: brushAdjustments,
            mask: .brush
        )
        brushLayer.strokes = [
            StyleBrushStroke(
                points: [StyleMaskPoint(x: offCenterUV.x, y: offCenterUV.y)],
                radius: 0.08,
                hardness: 1.0,
                erases: false
            ),
        ]
        var brushGrade = grade
        brushGrade.styleLayers = [brushLayer]
        let brushRendered = engine.render(source, with: brushGrade, at: 0, sourceTime: .zero)
        let brushBMP = Self.renderRGBA8(brushRendered, context: engine.context)
        let px = Int(expectedOut.x.rounded())
        let py = Int(expectedOut.y.rounded())
        #expect(px >= 0 && px < brushBMP.width && py >= 0 && py < brushBMP.height)
        let rowFromTop = brushBMP.height - 1 - py
        let brushLuma = Int(brushBMP.pixels[(rowFromTop * brushBMP.width + px) * 4])
        let cornerLuma = Int(brushBMP.pixels[0])
        #expect(brushLuma > cornerLuma + 40, "Off-center brush stroke misaligned (atExpected=\(brushLuma), corner=\(cornerLuma))")

        // 2. Smart Mask matte localized around off-center (0.25, 0.72) in source space.
        let mW = Int(size.width), mH = Int(size.height)
        var mattePixels = [UInt8](repeating: 0, count: mW * mH)
        for row in 0..<mH {
            let yUp = Double(mH - 1 - row) + 0.5
            for col in 0..<mW {
                let x = Double(col) + 0.5
                if hypot(x - Double(offCenterSrc.x), yUp - Double(offCenterSrc.y)) <= 7.0 {
                    mattePixels[row * mW + col] = 255
                }
            }
        }
        let matteCG = try #require(SmartMatteResult.makeGray8Image(pixels: mattePixels, width: mW, height: mH))
        let maskConfig = SmartMaskConfig(kind: .subject)
        var smartGrade = grade
        smartGrade.smartMattes.insert(
            SmartMatte(key: "off-center-subject", image: matteCG, instanceCount: 1, coverage: 0.05),
            for: maskConfig.identity
        )
        var smartLayer = StyleLayerDecision.adjustmentBrush(
            name: "SmartSubject",
            adjustments: brushAdjustments,
            mask: .smart,
            strength: 1.0
        )
        smartLayer.smartMask = maskConfig
        smartGrade.styleLayers = [smartLayer]
        let smartRendered = engine.render(source, with: smartGrade, at: 0, sourceTime: .zero)
        let smartBMP = Self.renderRGBA8(smartRendered, context: engine.context)
        let smartLuma = Int(smartBMP.pixels[(rowFromTop * smartBMP.width + px) * 4])
        let smartCorner = Int(smartBMP.pixels[0])
        #expect(smartLuma > smartCorner + 40, "Smart mask matte misaligned under stabilisation (atExpected=\(smartLuma), corner=\(smartCorner))")

        // 3. Text overlay stability across two frames with different stabilisation warps.
        var textGrade = grade
        var overlay = TextOverlay(kind: .text)
        overlay.content = "LOCKED"
        overlay.position = CGPoint(x: 0.5, y: 0.5)
        overlay.fontScale = 0.18
        textGrade.textOverlays = [overlay]
        let frame0Text = engine.render(source, with: textGrade, at: 0.0, sourceTime: .zero)
        let frame1Text = engine.render(source, with: textGrade, at: 1.0 / 30.0, sourceTime: CMTime(value: 1, timescale: 30))
        let bmp0 = Self.renderRGBA8(frame0Text, context: engine.context)
        let bmp1 = Self.renderRGBA8(frame1Text, context: engine.context)
        #expect(bmp0.width == bmp1.width && bmp0.height == bmp1.height)
        // Bright text pixels (above flat gray 0.25 background ~128 sRGB) must be identical across frames 0 & 1.
        var brightPixels = 0
        var maxBrightDiff = 0
        for i in stride(from: 0, to: bmp0.pixels.count, by: 4) {
            if bmp0.pixels[i] > 200 || bmp1.pixels[i] > 200 {
                brightPixels += 1
                maxBrightDiff = max(maxBrightDiff, abs(Int(bmp0.pixels[i]) - Int(bmp1.pixels[i])))
            }
        }
        #expect(brightPixels > 20, "Expected rendered text pixels to be visible")
        #expect(maxBrightDiff <= 2, "Text overlay drifted across stabilisation warps (maxDiff=\(maxBrightDiff))")
    }

    // MARK: - 14. EditHistory, PortableEditRecipe v7, AutomationWorkflow v14

    @Test(.fastTest) func editHistoryPortableRecipeV7AndAutomationWorkflowV13() throws {
        let clipURL = URL(fileURLWithPath: "/tmp/stabilise-test.mp4")

        // EditHistory
        var history = EditHistory()
        let before = Grade()
        var enabled = before
        enabled.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.6, maxZoom: 1.25)
        let enableChange = EditHistoryChange(media: clipURL, before: before, after: enabled)
        #expect(enableChange.inferredScope == .timeline)
        #expect(enableChange.inferredLabel == "Enable Stabilisation")
        let recordedEnable = history.record([enableChange], label: enableChange.inferredLabel, scope: .timeline)
        #expect(recordedEnable)

        var adjusted = enabled
        adjusted.stabilisation.strength = 0.8
        let adjustChange = EditHistoryChange(media: clipURL, before: enabled, after: adjusted)
        #expect(adjustChange.inferredScope == .timeline)
        #expect(adjustChange.inferredLabel == "Adjust Stabilisation")
        let recordedAdjust = history.record([adjustChange], label: adjustChange.inferredLabel, scope: .timeline)
        #expect(recordedAdjust)

        var disabled = adjusted
        disabled.stabilisation.enabled = false
        let disableChange = EditHistoryChange(media: clipURL, before: adjusted, after: disabled)
        #expect(disableChange.inferredLabel == "Disable Stabilisation")

        let undoResult = history.perform(
            .undo, scope: .timeline,
            current: { _ in adjusted },
            currentMark: { _ in .unmarked }
        )
        let undone = try #require(undoResult)
        #expect(undone.grades[clipURL]?.stabilisation == enabled.stabilisation)
        #expect(undone.grades[clipURL]?.stabilisationSolution == nil)

        // PortableEditRecipe v7 round-trip, still skipping, downgrade, and v6 mislabelled rejection.
        let recipe = try PortableEditRecipe(name: "Steady", grade: adjusted, groups: [.picture])
        #expect(recipe.version == 7)
        let recipeData = try JSONEncoder().encode(recipe)
        let decodedRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: recipeData)
        #expect(decodedRecipe.version == 7)

        let prepared = try decodedRecipe.prepared(groups: [.picture], availableStyles: [:])
        let onVideo = prepared.applying(to: Grade(), isVideo: true)
        #expect(onVideo.stabilisation == adjusted.stabilisation)
        #expect(onVideo.stabilisationSolution == nil)

        // Stills silently skip stabilisation.
        let onStill = prepared.applying(to: Grade(), isVideo: false)
        #expect(onStill.stabilisation == StabilisationSettings())

        // Downgrade v7 without stabilisation to v1.
        let plainRecipe = try PortableEditRecipe(name: "Plain", grade: Grade(), groups: [.picture])
        #expect(plainRecipe.version == 1)

        // Reject v6 file containing stabilisation.
        var tamperedObj = try #require(try JSONSerialization.jsonObject(with: recipeData) as? [String: Any])
        tamperedObj["version"] = 6
        let v6BadData = try JSONSerialization.data(withJSONObject: tamperedObj)
        let v6Decoded = try JSONDecoder().decode(PortableEditRecipe.self, from: v6BadData)
        #expect(throws: Error.self) {
            _ = try v6Decoded.prepared(groups: [.picture], availableStyles: [:])
        }

        // Reject invalid stabilisation values in recipe.
        var badStabObj = try #require(try JSONSerialization.jsonObject(with: recipeData) as? [String: Any])
        badStabObj["stabilisation"] = ["enabled": true, "mode": "smooth", "strength": 2.5, "maxZoom": 1.25]
        let badStabData = try JSONSerialization.data(withJSONObject: badStabObj)
        let badStabRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: badStabData)
        #expect(throws: Error.self) {
            _ = try badStabRecipe.prepared(groups: [.picture], availableStyles: [:])
        }

        // AutomationWorkflow v14 round-trip, requiresVideo == true, and v13 mislabelled rejection.
        let step = try #require(try AutomationStep.capture(before: before, after: adjusted, title: "Stabilise"))
        #expect(step.requiresVideo)
        let workflow = AutomationWorkflow(name: "Steady Workflow", steps: [step])
        #expect(workflow.version == 14)
        #expect(workflow.requiresVideo)
        try workflow.validate()

        let wfData = try JSONEncoder().encode(workflow)
        let decodedWF = try JSONDecoder().decode(AutomationWorkflow.self, from: wfData)
        #expect(decodedWF.version == 14)
        try decodedWF.validate()

        let preparedWF = try decodedWF.prepared(availableStyles: [:])
        let replayed = try preparedWF.apply(to: Grade(), isVideo: true)
        #expect(replayed.stabilisation == adjusted.stabilisation)
        #expect(replayed.stabilisationSolution == nil)
        #expect(throws: Error.self) {
            _ = try preparedWF.apply(to: Grade(), isVideo: false)
        }

        // Reject v13 file containing stabilisation.
        var tamperedWF = try #require(try JSONSerialization.jsonObject(with: wfData) as? [String: Any])
        tamperedWF["version"] = 13
        let v13BadData = try JSONSerialization.data(withJSONObject: tamperedWF)
        let v13Decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: v13BadData)
        #expect(throws: Error.self) {
            try v13Decoded.validate()
        }
    }

    // MARK: - 15. ProductionExport.plan < 85% Effective-Resolution Warning

    @Test(.tags(.media), .mediaTest)
    func exportPlanWarnsWhenEffectiveResolutionDropsBelow85Percent() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-warn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = try await CachedClipStore.shared.jitter128Clip()

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.8, maxZoom: 1.35)
        let seg = StabilisationSolution.Segment(
            sourceStart: .zero,
            sourceEnd: CMTime(value: 6, timescale: 24),
            frameTimes: [.zero],
            warps: [StabilisationFrameWarp(zoom: 1.30, zoomCenter: CGPoint(x: 64, y: 36))],
            minimumZoom: 1.30,
            clampedFrameCount: 0
        )
        grade.stabilisationSolution = StabilisationSolution(
            settings: grade.stabilisation,
            sourceExtent: CGRect(x: 0, y: 0, width: 128, height: 72),
            segments: [seg],
            frameCount: 6,
            segmentCount: 1,
            minimumZoom: 1.30,
            effectiveSize: CGSize(width: 128.0 / 1.30, height: 72.0 / 1.30),
            clampedFrameCount: 0,
            clampedRanges: [],
            safeAreaNormalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            usesCropMargin: false
        )

        let plan = try await ProductionExport.plan(
            source: clipURL,
            grade: grade,
            destination: tempDir.appending(path: "out.mp4"),
            preset: "custom",
            aspect: "keep",
            settings: [:]
        )
        #expect(plan.warnings.contains { $0.contains("Stabilisation zooms to 130%") && $0.contains("Enhance Resolution") })
    }

    // MARK: - 16. ProductionExport Aspect "set" Re-Solves Stabilisation & Zero Black Borders

    @Test(.tags(.media), .mediaTest)
    func productionExportAspectSetResolvesStabilisationForPlanCrop() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-set-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = tempDir.appending(path: "pan16x9.mp4")
        let width = 160, height = 90
        let fps: Int32 = 24
        let frameCount = 16
        // Strong horizontal shake so uncropped 16:9 needs high zoom, while 4:5 Instagram Feed
        // (`aspect: "set"`) borrows horizontal margin and needs almost no extra zoom.
        try await Self.writeSyntheticVideo(to: clipURL, width: width, height: height, fps: fps, frameCount: frameCount) { i in
            let tx = 8.0 * sin(2.0 * .pi * 3.0 * Double(i) / Double(fps))
            return try Self.makeTexturedBuffer(width: width, height: height, tx: tx, ty: 0)
        }

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)
        let analysis = try await analyzer.analyze(source: clipURL)

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.85, maxZoom: 1.45)
        // Attach a solution solved for uncropped 16:9 (which has significant horizontal zoom).
        let uncroppedSolution = StabilisationSolver.solve(track: analysis.track, settings: grade.stabilisation, grade: grade)
        grade.stabilisationSolution = uncroppedSolution
        #expect(uncroppedSolution.minimumZoom > 1.05)

        let exportURL = tempDir.appending(path: "insta-4x5.mp4")
        // Verify ProductionExport.plan re-solves stabilisation against the 4:5 delivered crop rather than
        // reusing the uncropped 16:9 solution's much larger zoom:
        // compare a synthetic uncropped solution (minimumZoom = 1.35) against the plan-resolved warning.
        var gradeWithHighUncroppedSol = grade
        let dummySeg = StabilisationSolution.Segment(
            sourceStart: .zero,
            sourceEnd: analysis.track.sourceDuration.cmTime,
            frameTimes: [.zero],
            warps: [StabilisationFrameWarp(zoom: 1.35, zoomCenter: CGPoint(x: 80, y: 45))],
            minimumZoom: 1.35,
            clampedFrameCount: 0
        )
        gradeWithHighUncroppedSol.stabilisationSolution = StabilisationSolution(
            settings: grade.stabilisation,
            sourceExtent: CGRect(x: 0, y: 0, width: width, height: height),
            segments: [dummySeg],
            frameCount: frameCount,
            segmentCount: 1,
            minimumZoom: 1.35,
            effectiveSize: CGSize(width: Double(width) / 1.35, height: Double(height) / 1.35),
            clampedFrameCount: 0,
            clampedRanges: [],
            safeAreaNormalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            usesCropMargin: false
        )
        let plan = try await StabilisationAnalyzer.$override.withValue(analyzer) {
            try await ProductionExport.plan(
                source: clipURL,
                grade: gradeWithHighUncroppedSol,
                destination: exportURL,
                preset: "instagram-feed",
                aspect: "set",
                settings: [:]
            )
        }
        // Because ProductionExport.plan re-solved against the 4:5 crop (borrowing horizontal margin),
        // it must NOT report the stale 135% zoom from the uncropped solution!
        #expect(!plan.warnings.contains { $0.contains("Stabilisation zooms to 135%") })

        // Also verify with a saved 4:5 crop variant shifted slightly off-center + aspect: "set" export produces zero black borders.
        var variantGrade = gradeWithHighUncroppedSol
        variantGrade.cropVariants["4:5"] = CGRect(x: 0.20, y: 0.05, width: 0.40, height: 0.90)
        try await StabilisationAnalyzer.$override.withValue(analyzer) {
            try await ProductionExport.run(
                source: clipURL,
                grade: variantGrade,
                destination: exportURL,
                preset: "instagram-feed",
                aspect: "set",
                includeLocation: false,
                settings: [:]
            )
        }

        let engine = GradeEngine()
        for idx in [0, 4, 8, 12] {
            let pts = CMTime(value: Int64(idx), timescale: fps)
            let frame = try await engine.captureVideoFrame(from: exportURL, at: pts, with: Grade())
            let bmp = Self.renderRGBA8(frame.image, context: engine.context)
            #expect(Self.countBlackBorderPixels(bmp.pixels, width: bmp.width, height: bmp.height) == 0)
        }
    }

    // MARK: - 17. VFR Box Filter (30 -> 60 fps Rate Transition + Duplicate/Tiny dt)

    @Test(.fastTest) func threePassBoxFilterVFRHandlesRateTransitionsAndTinyIntervals() {
        // 30 fps for first 1.5s (45 samples), then 60 fps for next 1.5s (90 samples).
        var times: [Double] = []
        for i in 0..<45 { times.append(Double(i) / 30.0) }
        let splitT = 45.0 / 30.0
        for i in 0..<90 { times.append(splitT + Double(i) / 60.0) }

        // Pure linear pan y(t) = 120 * t + 5: Voronoi weighting + time-based linear extrapolation
        // must preserve the linear pan with near-zero density bias across the 30->60 fps transition!
        let values = times.map { 120.0 * $0 + 5.0 }
        let smoothed = StabilisationSolver.threePassBoxFilterVFR(values, times: times, halfWindowSeconds: 0.35)
        #expect(smoothed.count == values.count)
        var maxError = 0.0
        for i in 0..<values.count {
            maxError = max(maxError, abs(smoothed[i] - values[i]))
        }
        #expect(maxError < 0.25, "VFR 30->60 fps linear pan drift too large: maxError=\(maxError)")

        // Duplicate and tiny dt intervals must remain bounded and finite without exploding padding.
        let weirdTimes: [Double] = [0.0, 0.0, 1e-5, 0.033, 0.066, 0.066, 0.10, 0.15, 0.20, 0.20001, 0.25, 0.30]
        let weirdVals = weirdTimes.map { 50.0 * $0 + 2.0 * sin($0 * 20.0) }
        let weirdSmoothed = StabilisationSolver.threePassBoxFilterVFR(weirdVals, times: weirdTimes, halfWindowSeconds: 0.4)
        #expect(weirdSmoothed.count == weirdVals.count)
        let allFinite = weirdSmoothed.allSatisfy(\.isFinite)
        #expect(allFinite)
    }

    // MARK: - 18. Safe Area Normalized Rect Pre-Zoom Inset & Margin Crop Visibility

    @Test(.fastTest) func safeAreaNormalizedRectIsStrictlyInsetAndEnclosesMarginCrop() {
        let size = CGSize(width: 1280, height: 720)
        // Shaky uncropped clip (both horizontal & vertical shake + slight roll).
        let shakyTrack = Self.makeTrack(size: size, fps: 30, frameCount: 60, poseAt: { i in
            let t = Double(i) / 30.0
            return (
                tx: 28.0 * sin(2.0 * .pi * 3.0 * t),
                ty: 18.0 * cos(2.0 * .pi * 3.5 * t),
                angle: (1.5 * .pi / 180.0) * sin(2.0 * .pi * 2.5 * t),
                logScale: 0
            )
        })
        var fullGrade = Grade()
        fullGrade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.75, maxZoom: 1.35)
        let fullSol = StabilisationSolver.solve(track: shakyTrack, settings: fullGrade.stabilisation, grade: fullGrade)
        let safe = fullSol.safeAreaNormalizedRect
        #expect(safe.minX > 0.005 && safe.maxX < 0.995, "Expected strictly inset horizontal safe area, got \(safe)")
        #expect(safe.minY > 0.005 && safe.maxY < 0.995, "Expected strictly inset vertical safe area, got \(safe)")
        #expect(safe.width < 0.99 && safe.height < 0.99)

        // Pure horizontal shake with 1:1 square crop on 16:9 -> safe area visibly encloses the 1:1 crop!
        let horizTrack = Self.makeTrack(size: size, fps: 30, frameCount: 60, poseAt: { i in
            let t = Double(i) / 30.0
            return (tx: 24.0 * sin(2.0 * .pi * 3.0 * t), ty: 0, angle: 0, logScale: 0)
        })
        var squareGrade = fullGrade
        squareGrade.crop = .square
        let squareSol = StabilisationSolver.solve(track: horizTrack, settings: squareGrade.stabilisation, grade: squareGrade)
        let squareCropNorm = squareGrade.normalizedCrop(for: size)
        let squareSafe = squareSol.safeAreaNormalizedRect
        #expect(squareSafe.minX <= squareCropNorm.minX + 1e-4)
        #expect(squareSafe.maxX >= squareCropNorm.maxX - 1e-4)
        #expect(squareSafe.minY <= squareCropNorm.minY + 1e-4)
        #expect(squareSafe.maxY >= squareCropNorm.maxY - 1e-4)
    }

    // MARK: - 19. Scene Cuts Isolation & Tripod Reference Scoped to Containing Segment

    @Test(.fastTest) func sceneCutsIsolateSegmentsAndTripodReference() throws {
        let size = CGSize(width: 1280, height: 720)
        let fps: Int32 = 30
        let frameCount = 60
        // Segment 0 (0..<30): heavy shake; Segment 1 (30..<60): calm with small drift.
        let track = Self.makeTrack(
            size: size,
            fps: fps,
            frameCount: frameCount,
            poseAt: { i in
                if i < 30 {
                    let t = Double(i) / Double(fps)
                    return (tx: 40.0 * sin(2.0 * .pi * 4.0 * t), ty: 24.0 * cos(2.0 * .pi * 3.5 * t), angle: 0, logScale: 0)
                }
                return (tx: Double(i - 30) * 0.4, ty: 0, angle: 0, logScale: 0)
            },
            sceneCuts: [30]
        )

        var smoothGrade = Grade()
        smoothGrade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.75, maxZoom: 1.50)
        let smoothSol = StabilisationSolver.solve(track: track, settings: smoothGrade.stabilisation, grade: smoothGrade)
        #expect(smoothSol.segmentCount == 2)
        #expect(smoothSol.frameCount == frameCount)
        #expect(smoothSol.segments[0].minimumZoom > smoothSol.segments[1].minimumZoom + 0.04)

        // Tripod with reference time at 1.5s (frame 45, inside segment 1) locks segment 1 to frame 45
        // while leaving segment 0 locked to its default start frame (frame 0).
        var tripodGrade = Grade()
        tripodGrade.stabilisation = StabilisationSettings(
            enabled: true, mode: .tripod, maxZoom: 1.50, framing: .keepFullFrame, tripodReferenceSourceTime: 1.5
        )
        let tripodSol = StabilisationSolver.solve(track: track, settings: tripodGrade.stabilisation, grade: tripodGrade)
        #expect(tripodSol.segmentCount == 2)
        let seg0StartWarp = tripodSol.warp(atSourceTime: CMTime(value: 0, timescale: fps))
        let seg1RefWarp = tripodSol.warp(atSourceTime: CMTime(value: 45, timescale: fps))
        let seg1StartWarp = tripodSol.warp(atSourceTime: CMTime(value: 30, timescale: fps))
        #expect(seg0StartWarp.homography == matrix_identity_double3x3)
        #expect(seg1RefWarp.homography == matrix_identity_double3x3)
        #expect(seg1StartWarp.homography != matrix_identity_double3x3)
    }

    // MARK: - 20. Freeze Segment Deterministic Locate & Smooth Zoom

    @Test(.fastTest) func freezeSegmentDeterministicLocateAndSmoothZoom() {
        let size = CGSize(width: 1280, height: 720)
        let fps: Int32 = 30
        let frameCount = 90
        let track = Self.makeTrack(size: size, fps: fps, frameCount: frameCount, poseAt: { i in
            let t = Double(i) / Double(fps)
            return (tx: 25.0 * sin(2.0 * .pi * 3.0 * t), ty: 15.0 * cos(2.0 * .pi * 2.5 * t), angle: 0, logScale: 0)
        })

        // Build timeline: [clip 0..1s, freeze at 1s for 1s, clip 1s..2s, clip 2s..3s]
        let t0 = CMTime.zero
        let t1 = CMTime(value: 30, timescale: fps)
        let t2 = CMTime(value: 60, timescale: fps)
        let t3 = CMTime(value: 90, timescale: fps)
        let t4 = CMTime(value: 120, timescale: fps)
        let segments: [TimelineSegment] = [
            TimelineSegment(id: UUID(), sectionID: UUID(), kind: .clip, startTime: t0, endTime: t1, sourceStartTime: t0, sourceEndTime: t1),
            TimelineSegment(id: UUID(), sectionID: UUID(), kind: .freeze, startTime: t1, endTime: t2, sourceStartTime: t1, sourceEndTime: t1),
            TimelineSegment(id: UUID(), sectionID: UUID(), kind: .clip, startTime: t2, endTime: t3, sourceStartTime: t1, sourceEndTime: t2),
            TimelineSegment(id: UUID(), sectionID: UUID(), kind: .clip, startTime: t3, endTime: t4, sourceStartTime: t2, sourceEndTime: t3),
        ]
        let timeMap = TimelineTimeMap(segments: segments, sourceDuration: t3)

        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.75, maxZoom: 1.40)
        let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade, timeMap: timeMap)

        // Freeze frame at t1 is covered by adjacent clip2: zero frame double-counting, no jump to zoom == 1.0 identity.
        #expect(solution.frameCount == frameCount)
        let warpAtFreeze = solution.warp(atSourceTime: t1)
        let warpJustAfterFreeze = solution.warp(atSourceTime: CMTime(value: 31, timescale: fps))
        #expect(warpAtFreeze.zoom > 1.02, "Freeze frame should inherit adjacent clip zoom, got \(warpAtFreeze.zoom)")
        #expect(abs(warpAtFreeze.zoom - warpJustAfterFreeze.zoom) < 1e-6)

        // Determinism check for locateSegment across varied segment counts (2, 3, 4, 5 segments).
        for segCount in 2...5 {
            var segs: [StabilisationSolution.Segment] = []
            for s in 0..<segCount {
                let sStart = CMTime(value: Int64(s * 10), timescale: fps)
                let sEnd = CMTime(value: Int64((s + 1) * 10), timescale: fps)
                let z = 1.05 + Double(s) * 0.05
                segs.append(.init(
                    sourceStart: sStart,
                    sourceEnd: sEnd,
                    frameTimes: [sStart],
                    warps: [StabilisationFrameWarp(zoom: z, zoomCenter: CGPoint(x: 640, y: 360))],
                    minimumZoom: z,
                    clampedFrameCount: 0
                ))
            }
            let sol = StabilisationSolution(
                settings: grade.stabilisation,
                sourceExtent: CGRect(origin: .zero, size: size),
                segments: segs,
                frameCount: segCount,
                segmentCount: segCount,
                minimumZoom: 1.3,
                effectiveSize: size,
                clampedFrameCount: 0,
                clampedRanges: [],
                safeAreaNormalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                usesCropMargin: false
            )
            // At every internal cut boundary s*10, half-open [start, end) always picks incoming segment `s`.
            for s in 1..<segCount {
                let boundaryTime = CMTime(value: Int64(s * 10), timescale: fps)
                let expectedZoom = 1.05 + Double(s) * 0.05
                #expect(abs(sol.warp(atSourceTime: boundaryTime).zoom - expectedZoom) < 1e-9)
            }
        }
    }

    // MARK: - 21. Similarity Cubic Interpolation & Gap Frame Unstabilised Invariant

    @Test(.fastTest) func similarityCubicInterpolationAndGapFrameInvariant() {
        let size = CGSize(width: 200, height: 100)
        let extent = CGRect(origin: .zero, size: size)
        let center = CGPoint(x: 100, y: 50)
        let fps: Int32 = 30

        // Four in-segment pure-rotation similarity warps: 0, 10, 20, 30 degrees.
        let degs: [Double] = [0, 10, 20, 30]
        let warps = degs.map { d in
            StabilisationFrameWarp(
                homography: StabilisationMath.similarityMatrix(
                    .init(tx: d * 0.5, ty: -d * 0.25, angle: d * .pi / 180.0, logScale: 0),
                    around: center
                ),
                rollingShutterShear: d * 0.1,
                zoom: 1.1,
                zoomCenter: center
            )
        }
        let times = (0..<4).map { CMTime(value: Int64($0), timescale: fps) }
        let seg = StabilisationSolution.Segment(
            sourceStart: times[0],
            sourceEnd: times[3],
            frameTimes: times,
            warps: warps,
            minimumZoom: 1.1,
            clampedFrameCount: 0
        )
        var grade = Grade()
        grade.stabilisation = StabilisationSettings(enabled: true, mode: .smooth)
        let solution = StabilisationSolution(
            settings: grade.stabilisation,
            sourceExtent: extent,
            segments: [seg],
            frameCount: 4,
            segmentCount: 1,
            minimumZoom: 1.1,
            effectiveSize: size,
            clampedFrameCount: 0,
            clampedRanges: [],
            safeAreaNormalizedRect: CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9),
            usesCropMargin: false
        )
        grade.stabilisationSolution = solution

        // Midpoint between frame 1 (10 deg) and frame 2 (20 deg) must be an exact pure similarity at 15 deg
        // (det == 1.0, zero scale shrinkage unlike element-wise matrix lerp).
        let midTime = CMTime(value: 3, timescale: fps * 2) // 1.5 / 30 s
        let midWarp = solution.warp(atSourceTime: midTime)
        let det = midWarp.homography.determinant
        #expect(abs(det - 1.0) < 1e-6, "Expected exact similarity det == 1.0, got \(det)")
        let toOrigin = StabilisationMath.translation(-Double(center.x), -Double(center.y))
        let fromOrigin = StabilisationMath.translation(Double(center.x), Double(center.y))
        let sim = StabilisationMath.decomposeSimilarity(toOrigin * midWarp.homography * fromOrigin)
        #expect(abs(sim.angle - 15.0 * .pi / 180.0) < 1e-5)
        #expect(abs(sim.tx - 7.5) < 1e-5)
        #expect(abs(midWarp.rollingShutterShear - 1.5) < 1e-5)

        // Gap frame with explicit `sourceTime: .invalid` must NOT fall back to `at: time` and must stay unstabilised.
        let engine = GradeEngine()
        var gapSource = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: extent)
        let dot = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1))
            .cropped(to: CGRect(x: 10, y: 10, width: 10, height: 10))
        gapSource = dot.composited(over: gapSource).cropped(to: extent)
        let renderedGap = engine.render(gapSource, with: grade, at: 1.0 / 30.0, sourceTime: .invalid)
        let rawBMP = Self.renderRGBA8(gapSource, context: engine.context)
        let gapBMP = Self.renderRGBA8(renderedGap, context: engine.context)
        #expect(Self.psnr(rawBMP.pixels, gapBMP.pixels) >= 60.0)
    }

    // MARK: - 22. PortableEditRecipe v7 Explicit JSON Downgrade Without Stabilisation

    @Test(.fastTest) func portableRecipeV7DowngradesWithoutStabilisation() throws {
        // Plain v7 JSON without `stabilisation` downgrades to v1.
        let plainV7: [String: Any] = [
            "id": UUID().uuidString,
            "name": "Plain V7",
            "version": 7,
            "picture": ["exposure": 0.4],
        ]
        let plainData = try JSONSerialization.data(withJSONObject: plainV7)
        let decodedPlain = try JSONDecoder().decode(PortableEditRecipe.self, from: plainData)
        #expect(decodedPlain.version == 1)

        // v7 JSON with adjustment layer and without `stabilisation` downgrades to v6.
        var adjGrade = Grade()
        var adj = PictureAdjustments()
        adj.exposure = 0.5
        adjGrade.styleLayers = [StyleLayerDecision.adjustmentBrush(name: "Lift", adjustments: adj, mask: .whole)]
        let v6Recipe = try PortableEditRecipe(name: "Adj", grade: adjGrade, groups: [.styles])
        var v7Obj = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(v6Recipe)) as? [String: Any])
        v7Obj["version"] = 7
        let decodedAdj = try JSONDecoder().decode(PortableEditRecipe.self, from: try JSONSerialization.data(withJSONObject: v7Obj))
        #expect(decodedAdj.version == 6)
    }

    // MARK: - 23. Translational Registration Fallback

    @Test(.tags(.media), .mediaTest) func translationalRegistrationFallbackHandlesUniformGradientWithoutCorners() throws {
        // Two frames with strong large-scale 2D shift + strong non-rigid / local mismatch where
        // VNHomographicImageRegistrationRequest fails or produces an ill-conditioned homography,
        // exercising VNTranslationalImageRegistrationRequest fallback cleanly.
        let w = 160, h = 90
        func makePeriodicWaveBuffer(shiftX: Double, shiftY: Double, flipTopHalf: Bool) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary,
                &pb
            )
            guard status == kCVReturnSuccess, let buf = pb else {
                throw LuttyError.message("Could not create wave buffer")
            }
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let base = CVPixelBufferGetBaseAddress(buf)!
            let bpr = CVPixelBufferGetBytesPerRow(buf)
            for row in 0..<h {
                let y = Double(h - 1 - row) - shiftY
                let ptr = base.advanced(by: row * bpr).assumingMemoryBound(to: UInt8.self)
                for col in 0..<w {
                    let x = Double(col) - shiftX
                    // Pure smooth low-frequency blob with zero sharp corners plus mild opposite-half perturbation
                    // to make homographic fitting fail while phase correlation (translational) locks cleanly.
                    let dx = (x - Double(w) * 0.5) / 28.0
                    let dy = (y - Double(h) * 0.5) / 20.0
                    var v = 100.0 + 110.0 * exp(-(dx * dx + dy * dy))
                    if flipTopHalf && row < h / 4 {
                        v = 128.0 + 40.0 * sin(Double(col) * 0.9 + Double(row) * 0.7)
                    }
                    let u8 = UInt8(clamping: Int(v.rounded()))
                    let off = col * 4
                    ptr[off] = u8
                    ptr[off + 1] = u8
                    ptr[off + 2] = u8
                    ptr[off + 3] = 255
                }
            }
            return buf
        }
        let a = try makePeriodicWaveBuffer(shiftX: 0, shiftY: 0, flipTopHalf: false)
        let b = try makePeriodicWaveBuffer(shiftX: 10.0, shiftY: 4.0, flipTopHalf: true)
        let delta = StabilisationAnalyzer.registerPair(
            previous: a,
            current: b,
            sourceDimensions: CGSize(width: w, height: h)
        )
        print("Translational fallback test: confidence=\(delta.confidence), fallback=\(delta.isTranslationalFallback), dx=\(delta.dx), dy=\(delta.dy)")
        #expect(delta.confidence > 0)
        #expect(delta.isTranslationalFallback, "Expected VNTranslationalImageRegistrationRequest fallback")
        #expect(abs(delta.dx - 10.0) < 3.0, "Expected translational dx ~ 10.0, got \(delta.dx)")
    }

    // MARK: - 24. Unreliable Motion (< 40%) Throws & Stays Uncached

    @Test(.tags(.media), .mediaTest)
    func unreliableMotionThrowsAndDoesNotCache() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-unrel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = tempDir.appending(path: "noise.mp4")
        let width = 128, height = 72
        // Independent deterministic white-noise frames (centered around 128 +/- 55 -> luma MAD ~ 0.14 < 0.22
        // hard-cut threshold, so transitions are non-cut yet untrackable by both homographic and translational Vision).
        try await Self.writeSyntheticVideo(to: clipURL, width: width, height: height, fps: 24, frameCount: 10) { frameIdx in
            var pb: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary,
                &pb
            )
            guard status == kCVReturnSuccess, let buf = pb else {
                throw LuttyError.message("Could not create noise buffer")
            }
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let base = CVPixelBufferGetBaseAddress(buf)!
            let bpr = CVPixelBufferGetBytesPerRow(buf)
            var state: UInt64 = UInt64(frameIdx + 1) &* 0x9E3779B97F4A7C15
            for row in 0..<height {
                let ptr = base.advanced(by: row * bpr).assumingMemoryBound(to: UInt8.self)
                for col in 0..<width {
                    state ^= state >> 12
                    state ^= state << 25
                    state ^= state >> 27
                    let rnd = Int((state &* 0x2545F4914F6CDD1D) >> 56) // 0..255
                    let v = UInt8(clamping: 72 + (rnd * 110) / 255)
                    let off = col * 4
                    ptr[off] = v
                    ptr[off + 1] = v
                    ptr[off + 2] = v
                    ptr[off + 3] = 255
                }
            }
            return buf
        }

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)

        do {
            _ = try await analyzer.analyze(source: clipURL)
            Issue.record("Expected StabilisationError.unreliableMotion for uncorrelated noise video")
        } catch let error as StabilisationError {
            if case .unreliableMotion(let ratio) = error {
                #expect(ratio < 0.40)
            } else {
                Issue.record("Expected unreliableMotion, got \(error)")
            }
        }
        #expect(await analyzer.cachedTrack(for: clipURL) == nil)
    }

    // MARK: - 25. Concurrent Analyze: Caller 1 Cancels, Caller 2 Succeeds & Persists Cache

    @Test(.tags(.media), .mediaTest)
    func concurrentAnalyzeCancellingFirstWaiterStillPersistsCacheForSecond() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-conc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = try await CachedClipStore.shared.jitter128Clip()
        let frameCount = 24

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)

        let startedGate = OSAllocatedUnfairLock(initialState: false)
        let caller1 = Task {
            try await analyzer.analyze(
                source: clipURL,
                checkpoint: {
                    startedGate.withLock { $0 = true }
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(15))
                }
            )
        }
        // Wait until Caller 1 has registered and entered analysis before starting Caller 2.
        for _ in 0..<200 {
            if startedGate.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let caller2 = Task {
            try await analyzer.analyze(source: clipURL)
        }
        // Let Caller 2 join the in-flight entry, then cancel Caller 1 mid-flight.
        try await Task.sleep(for: .milliseconds(25))
        caller1.cancel()

        do {
            _ = try await caller1.value
        } catch is CancellationError {
            // Expected when Caller 1 cancels mid-flight.
        }

        let res2 = try await caller2.value
        #expect(res2.track.frameCount == frameCount)

        // Fresh analyzer instance must hit persistent disk cache even though Caller 1 cancelled!
        let freshAnalyzer = StabilisationAnalyzer(cache: cache)
        let cachedHit = try await freshAnalyzer.analyze(source: clipURL)
        #expect(cachedHit.cached)
        #expect(cachedHit.track == res2.track)
    }

    @Test(.fastTest) func defaultMaxCropInConstantAndSummaryContract() {
        // UX-060 / UX-069: idle feedforward copy derives directly from defaultMaxZoom (1.25 -> 125%).
        #expect(abs(StabilisationSettings.defaultMaxZoom - 1.25) < 1e-9)
        #expect(Int((StabilisationSettings.defaultMaxZoom * 100).rounded()) == 125)

        let neutral = EditSummaryInput(grade: Grade())
        #expect(EditSummaryGenerator.sectionSummary(for: .stabilisation, in: neutral) == nil)

        var active = Grade()
        active.stabilisation.enabled = true
        active.stabilisation.mode = .smooth
        active.stabilisation.strength = 0.5
        #expect(EditSummaryGenerator.sectionSummary(for: .stabilisation, in: EditSummaryInput(grade: active)) == "Smooth · 50%")
    }
}
