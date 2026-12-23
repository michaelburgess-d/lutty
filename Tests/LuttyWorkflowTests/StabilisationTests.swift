import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import simd
import LuttyTestSupport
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

    /// A still scene of soft landmarks, seen after the camera has moved it. Offsets are in pixels, y up.
    private static func scenePixel(
        _ column: Int, _ row: Int, width: Int, height: Int,
        tx: Double = 0, ty: Double = 0, angleRadians: Double = 0
    ) -> (UInt8, UInt8, UInt8) {
        let cx = Double(width) * 0.5
        let cy = Double(height) * 0.5
        let cosA = cos(-angleRadians)
        let sinA = sin(-angleRadians)
        let x = Double(column) + 0.5
        let yUp = Double(height - 1 - row) + 0.5
        // Undo the movement to find the point of the still scene that lands here.
        let dx = x - tx - cx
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
        return (UInt8(clamping: Int(r.rounded())), UInt8(clamping: Int(g.rounded())), UInt8(clamping: Int(b.rounded())))
    }

    private static func makeBuffer(
        width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &buffer
        )
        #expect(status == kCVReturnSuccess)
        let result = try #require(buffer)
        CVPixelBufferLockBaseAddress(result, [])
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(result)).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(result))
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                row[x * 4] = b
                row[x * 4 + 1] = g
                row[x * 4 + 2] = r
                row[x * 4 + 3] = 255
            }
        }
        return result
    }

    /// Upright bars leaning by `shearPixels` from the bottom of the picture to the top.
    private static func barPixel(_ column: Int, _ row: Int, height: Int, shearPixels: Double) -> (UInt8, UInt8, UInt8) {
        let yUp = Double(height - 1 - row) + 0.5
        let x = Double(column) + 0.5 - shearPixels * (yUp - Double(height) * 0.5) / Double(height)
        let bar = 128.0 + 100.0 * tanh(sin(x * (2.0 * .pi / 24.0)) * 4.0)
        let fine = 18.0 * sin(x * 0.75) * cos(yUp * 0.25)
        let value = UInt8(clamping: Int((bar + fine).rounded()))
        return (value, value, value)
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

    @Test(.tags(.media), .mediaTest) func visionRegistrationAndOpticalFlowSignsMatchCoordinateConvention() async throws {
        // Big enough for Vision to line the frames up.
        let width = 320, height = 180
        let size = CGSize(width: width, height: height)
        let base = try Self.makeBuffer(width: width, height: height) { Self.scenePixel($0, $1, width: width, height: height) }

        // Right 3 px and up 2 px.
        let shifted = try Self.makeBuffer(width: width, height: height) {
            Self.scenePixel($0, $1, width: width, height: height, tx: 3, ty: 2)
        }
        let shift = StabilisationAnalyzer.registerPair(previous: base, current: shifted, sourceDimensions: size)
        #expect(shift.confidence > 0)
        #expect(abs(shift.dx - 3.0) < 0.75)
        #expect(abs(shift.dy - 2.0) < 0.75)

        // A hard shake moves further than Vision's own search reaches, with or without a turn.
        for (tx, ty, degrees) in [(25.0, 0.0, 0.0), (-24, 14, 1)] {
            let radians = degrees * .pi / 180
            let large = try Self.makeBuffer(width: 640, height: 360) {
                Self.scenePixel($0, $1, width: 640, height: 360)
            }
            let shaken = try Self.makeBuffer(width: 640, height: 360) {
                Self.scenePixel($0, $1, width: 640, height: 360, tx: tx, ty: ty, angleRadians: radians)
            }
            let shake = StabilisationAnalyzer.registerPair(
                previous: large, current: shaken, sourceDimensions: CGSize(width: 1920, height: 1080)
            )
            #expect(shake.confidence > 0)
            #expect(abs(shake.dx - tx * 3) < 2 && abs(shake.dy - ty * 3) < 2, "Read \(shake.dx), \(shake.dy)")
            #expect(abs(shake.dAngle - radians) < 0.005)
        }

        // Three degrees anticlockwise.
        let angle = 3.0 * Double.pi / 180.0
        let rotated = try Self.makeBuffer(width: width, height: height) {
            Self.scenePixel($0, $1, width: width, height: height, angleRadians: angle)
        }
        let turn = StabilisationAnalyzer.registerPair(previous: base, current: rotated, sourceDimensions: size)
        #expect(turn.confidence > 0)
        #expect(abs(turn.dAngle - angle) < 0.025)

        // Rolling shutter: the top leans right by 8 px over the height.
        let barWidth = 128, barHeight = 72
        let upright = try Self.makeBuffer(width: barWidth, height: barHeight) {
            Self.barPixel($0, $1, height: barHeight, shearPixels: 0)
        }
        let leaning = try Self.makeBuffer(width: barWidth, height: barHeight) {
            Self.barPixel($0, $1, height: barHeight, shearPixels: 8)
        }
        let shear = Double(StabilisationAnalyzer.measureRollingShutterShear(
            previous: upright, current: leaning, sourceDimensions: CGSize(width: barWidth, height: barHeight)
        ))
        #expect(shear > 4.0 && shear < 13.0)

        // Noise can't be followed, so it is refused rather than stored as movement.
        let directory = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-noise-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let noise = directory.appending(path: "noise.mp4")
        try await writeTestVideo(to: noise, width: 128, height: 72, frameRate: .rate24, frameCount: 10, colorForPixel: { frame, x, y in
            var hash = UInt64(frame + 1) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(y * 128 + x) &* 0xBF58_476D_1CE4_E5B9
            hash = (hash ^ (hash >> 30)) &* 0x94D0_49BB_1331_11EB
            let value = UInt8(72 + Int(hash >> 56) * 110 / 255)
            return (value, value, value)
        })
        let analyzer = StabilisationAnalyzer(cache: AnalysisCache(directory: directory.appending(path: "cache")))
        do {
            _ = try await analyzer.analyze(source: noise)
            Issue.record("Noise was accepted as camera movement.")
        } catch StabilisationError.unreliableMotion(let ratio) {
            #expect(ratio < 0.40)
        }
        #expect(await analyzer.cachedTrack(for: noise) == nil)
    }

    @Test(.fastTest) func smoothModeAttenuatesHighFreqShakeAndPreservesPan() {
        let size = CGSize(width: 1280, height: 720)
        let center = CGPoint(x: 640, y: 360)
        let frameCount = 90
        let fps: Int32 = 30

        /// How much of the shake is left over a steady pan, and how far the end of the pan has moved.
        func remaining(
            strength: Double, shake: (Double) -> (x: Double, y: Double, angle: Double)
        ) -> (movement: Double, rotation: Double, panError: Double) {
            let pan = (0..<frameCount).map { (x: 2.0 * Double($0), y: -0.5 * Double($0)) }
            let shakes = (0..<frameCount).map { shake(Double($0) / Double(fps)) }
            let track = Self.makeTrack(size: size, fps: fps, frameCount: frameCount, poseAt: { i in
                (pan[i].x + shakes[i].x, pan[i].y + shakes[i].y, shakes[i].angle, 0)
            })
            var grade = Grade()
            grade.stabilisation = StabilisationSettings(
                enabled: true, mode: .smooth, strength: strength, maxZoom: 1.50, framing: .keepFullFrame
            )
            let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)
            let toOrigin = StabilisationMath.translation(-Double(center.x), -Double(center.y))
            var before = SIMD2<Double>.zero, after = SIMD2<Double>.zero, endError = 0.0
            for i in 0..<frameCount {
                let pose = StabilisationMath.similarityMatrix(
                    .init(tx: pan[i].x + shakes[i].x, ty: pan[i].y + shakes[i].y, angle: shakes[i].angle, logScale: 0),
                    around: center
                )
                let warp = solution.warp(atSourceTime: CMTime(value: Int64(i), timescale: fps))
                let steadied = StabilisationMath.normalizedHomography(warp.homography * pose)
                let result = StabilisationMath.decomposeSimilarity(toOrigin * steadied * toOrigin.inverse)
                let error = SIMD2(result.tx - pan[i].x, result.ty - pan[i].y)
                before += SIMD2(shakes[i].x * shakes[i].x + shakes[i].y * shakes[i].y, shakes[i].angle * shakes[i].angle)
                after += SIMD2(simd_length_squared(error), result.angle * result.angle)
                endError = abs(error.x)
            }
            return (sqrt(after.x / before.x), sqrt(after.y / before.y), endError / pan[frameCount - 1].x)
        }

        let quick = remaining(strength: 0.7) { t in
            (18.0 * sin(2.0 * .pi * 3.5 * t), 12.0 * cos(2.0 * .pi * 4.2 * t), (1.8 * .pi / 180.0) * sin(2.0 * .pi * 2.8 * t))
        }
        #expect(quick.movement <= 0.25)
        #expect(quick.rotation <= 0.30)
        #expect(quick.panError <= 0.05)

        // On a slower sway, each step up in strength leaves clearly less movement.
        let sway = [0.3, 0.7, 1.0].map { strength in
            remaining(strength: strength) { t in
                (18.0 * sin(2.0 * .pi * t), 12.0 * cos(2.0 * .pi * t), (1.8 * .pi / 180.0) * sin(2.0 * .pi * t))
            }
        }
        for (weaker, stronger) in zip(sway, sway.dropFirst()) {
            #expect(stronger.movement < weaker.movement * 0.85)
            #expect(stronger.rotation < weaker.rotation * 0.85)
        }

        // A steady pan stays straight where a clip goes from 30 to 60 fps.
        let times = (0..<45).map { Double($0) / 30.0 } + (0..<90).map { 1.5 + Double($0) / 60.0 }
        let straight = times.map { 120.0 * $0 + 5.0 }
        let smoothed = StabilisationSolver.threePassBoxFilterVFR(straight, times: times, halfWindowSeconds: 0.35)
        #expect(smoothed.count == straight.count)
        #expect(zip(smoothed, straight).allSatisfy { abs($0 - $1) < 0.25 })
        // Repeated and almost equal frame times give usable numbers.
        let uneven: [Double] = [0.0, 0.0, 1e-5, 0.033, 0.066, 0.066, 0.10, 0.15, 0.20, 0.20001, 0.25, 0.30]
        let wobble = StabilisationSolver.threePassBoxFilterVFR(
            uneven.map { 50.0 * $0 + 2.0 * sin($0 * 20.0) }, times: uneven, halfWindowSeconds: 0.4
        )
        #expect(wobble.count == uneven.count && wobble.allSatisfy(\.isFinite))
    }

    @Test(.fastTest) func tripodLockReducesCornerJitterAndHonoursReferenceTime() throws {
        let size = CGSize(width: 1280, height: 720)
        let center = CGPoint(x: 640, y: 360)
        let fps: Int32 = 30
        func pose(_ i: Int) -> (tx: Double, ty: Double, angle: Double, logScale: Double) {
            let t = Double(i) / Double(fps)
            return (15.0 * sin(2.0 * .pi * 2.5 * t), 10.0 * cos(2.0 * .pi * 3.1 * t),
                    (1.5 * .pi / 180.0) * sin(2.0 * .pi * 1.9 * t), 0)
        }
        func matrix(_ i: Int) -> simd_double3x3 {
            let p = pose(i)
            return StabilisationMath.similarityMatrix(.init(tx: p.tx, ty: p.ty, angle: p.angle, logScale: 0), around: center)
        }
        let track = Self.makeTrack(size: size, fps: fps, frameCount: 90, poseAt: pose)
        let corners = [CGPoint(x: 100, y: 100), CGPoint(x: 1180, y: 100), CGPoint(x: 1180, y: 620), CGPoint(x: 100, y: 620)]

        // The picture is held where it was at one second. With no zoom limit in the way it is held exactly.
        let allowed: [(StabilisationSettings.Framing, Double)] = [(.cropToFill, 1.5), (.keepFullFrame, 1e-3)]
        for (framing, limit) in allowed {
            var grade = Grade()
            grade.stabilisation = StabilisationSettings(
                enabled: true, mode: .tripod, maxZoom: 1.40, framing: framing, tripodReferenceSourceTime: 1.0
            )
            let solution = StabilisationSolver.solve(track: track, settings: grade.stabilisation, grade: grade)
            var squared = 0.0
            for i in 0..<90 {
                let warp = solution.warp(atSourceTime: CMTime(value: Int64(i), timescale: fps))
                for corner in corners {
                    let moved = try #require(StabilisationMath.project(matrix(i), corner))
                    let held = try #require(StabilisationMath.project(warp.homography, moved))
                    let wanted = try #require(StabilisationMath.project(matrix(30), corner))
                    let distance = hypot(held.x - wanted.x, held.y - wanted.y)
                    if i == 30 { #expect(distance < 1e-6) }
                    squared += distance * distance
                }
            }
            #expect(sqrt(squared / Double(90 * corners.count)) <= limit, "\(framing)")
        }
    }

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

        // One jolt past the zoom limit: the correction gives way instead of showing a border.
        let jolt = Self.makeTrack(size: size, fps: 30, frameCount: 30, poseAt: { i in
            (tx: (12...16).contains(i) ? 22.0 : 2.0 * sin(Double(i)), ty: 0, angle: 0, logScale: 0)
        })
        var limited = Grade()
        limited.stabilisation = StabilisationSettings(enabled: true, mode: .tripod, maxZoom: 1.15, framing: .cropToFill)
        let limitedSolution = StabilisationSolver.solve(track: jolt, settings: limited.stabilisation, grade: limited)
        limited.stabilisationSolution = limitedSolution
        #expect(limitedSolution.minimumZoom <= 1.15 + 1e-6)
        #expect(limitedSolution.clampedFrameCount > 0)
        #expect(!limitedSolution.clampedRanges.isEmpty)
        for frame in [0, 12, 14, 16, 25] {
            let time = CMTime(value: Int64(frame), timescale: 30)
            let rendered = engine.render(brightSource, with: limited, at: time.seconds, sourceTime: time)
            let bitmap = Self.renderRGBA8(rendered, context: engine.context)
            #expect(Self.countBlackBorderPixels(bitmap.pixels, width: bitmap.width, height: bitmap.height) == 0,
                    "Past the zoom limit, frame \(frame)")
        }

        // A square crop of a wide picture has room at the sides, so sideways shake needs no zoom.
        let sideways = Self.makeTrack(frameCount: 60, poseAt: { i in
            (tx: 20.0 * sin(2.0 * .pi * 3.0 * Double(i) / 30.0), ty: 0, angle: 0, logScale: 0)
        })
        var wide = Grade()
        wide.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.7, maxZoom: 1.35)
        #expect(StabilisationSolver.solve(track: sideways, settings: wide.stabilisation, grade: wide).minimumZoom > 1.02)
        var square = wide
        square.crop = .square
        let squareSolution = StabilisationSolver.solve(track: sideways, settings: square.stabilisation, grade: square)
        #expect(squareSolution.minimumZoom <= 1.02)
        #expect(squareSolution.usesCropMargin)
    }

    @Test(.tags(.media), .mediaTest)
    func endToEndVisionAnalysisCacheHitAndPreviewExportParity() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = tempDir.appending(path: "shaky.mp4")
        let fps: Int32 = 24
        let frameCount = 16
        try await writeTestVideo(
            to: clipURL, width: 128, height: 72, frameRate: .rate24, frameCount: frameCount,
            colorForPixel: { frame, x, y in
                let t = Double(frame) / 24.0
                return Self.scenePixel(x, y, width: 128, height: 72,
                                       tx: 2.0 * sin(2.0 * .pi * 3.0 * t), ty: 1.2 * cos(2.0 * .pi * 4.0 * t))
            }
        )

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)

        let first = try await analyzer.analyze(source: clipURL)
        #expect(!first.cached)
        #expect(first.track.frameCount == frameCount)
        #expect(first.track.reliableFrameRatio >= 0.8)

        // The analysis is remembered, also by an analyser that starts afresh.
        let second = try await analyzer.analyze(source: clipURL)
        #expect(second.cached)

        let freshAnalyzer = StabilisationAnalyzer(cache: cache)
        let diskHit = try await freshAnalyzer.analyze(source: clipURL)
        #expect(diskHit.cached)
        #expect(diskHit.track == first.track)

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

        // The same decoded frame through the export renderer.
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
        #expect(inMemoryPSNR >= 60.0)
        #expect(qualityPSNR >= 42.0, "Preview vs export PSNR \(qualityPSNR) dB < 42 dB")

        // The exported file really shakes less than the clip it came from.
        func shake(_ track: StabilisationMotionTrack) -> Double {
            track.deltas.map { hypot(Double($0.dx), Double($0.dy)) }.reduce(0, +) / Double(track.deltas.count)
        }
        let steadied = try await freshAnalyzer.analyze(source: exportURL).track
        #expect(shake(steadied) < shake(first.track) * 0.3, "\(shake(first.track)) before, \(shake(steadied)) after")

        // An export with its own crop is steadied for that crop, not with the zoom worked out for the whole picture.
        let stale = StabilisationSolution.Segment(
            sourceStart: .zero,
            sourceEnd: first.track.sourceDuration.cmTime,
            frameTimes: [.zero],
            warps: [StabilisationFrameWarp(zoom: 1.35, zoomCenter: CGPoint(x: 64, y: 36))],
            minimumZoom: 1.35,
            clampedFrameCount: 0
        )
        var cropped = grade
        cropped.stabilisationSolution = StabilisationSolution(
            settings: grade.stabilisation,
            sourceExtent: CGRect(x: 0, y: 0, width: 128, height: 72),
            segments: [stale],
            frameCount: frameCount,
            segmentCount: 1,
            minimumZoom: 1.35,
            effectiveSize: CGSize(width: 128 / 1.35, height: 72 / 1.35),
            clampedFrameCount: 0,
            clampedRanges: [],
            safeAreaNormalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            usesCropMargin: false
        )
        cropped.cropVariants["4:5"] = CGRect(x: 24.0 / 128, y: 6.0 / 72, width: 48.0 / 128, height: 60.0 / 72)
        let croppedURL = tempDir.appending(path: "cropped.mp4")
        let published = try await StabilisationAnalyzer.$override.withValue(freshAnalyzer) {
            try await ProductionExport.runVerified(
                source: clipURL, grade: cropped, destination: croppedURL,
                preset: "instagram-feed", aspect: "set", includeLocation: false, settings: [:]
            )
        }
        #expect(!published.warnings.contains { $0.contains("Stabilisation zooms to 135%") })
        for index in [0, 5, 10] {
            let time = CMTime(value: Int64(index), timescale: fps)
            let frame = try await engine.captureVideoFrame(from: croppedURL, at: time, with: Grade())
            let bitmap = Self.renderRGBA8(frame.image, context: engine.context)
            #expect(bitmap.height > bitmap.width)
            #expect(Self.countBlackBorderPixels(bitmap.pixels, width: bitmap.width, height: bitmap.height) == 0)
        }
    }

    @Test(.tags(.media), .mediaTest)
    func rollingShutterMediumReducesVerticalEdgeSlantByAtLeast50Percent() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "lutty-stab-rs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipURL = tempDir.appending(path: "skew.mp4")
        let width = 160, height = 90
        let fps: Int32 = 24
        // Bars that lean one way and then the other, up to 14 px over the height, with a wave across them.
        try await writeTestVideo(
            to: clipURL, width: width, height: height, frameRate: .rate24, frameCount: 24,
            colorForPixel: { frame, column, row in
                let shear = 14.0 * sin(2.0 * .pi * 3.0 * Double(frame) / 24.0)
                let yUp = Double(90 - 1 - row) + 0.5
                let x = Double(column) + 0.5 - shear * (yUp - 45.0) / 90.0
                let bar = 128.0 + 90.0 * tanh(sin(x * (2.0 * .pi / 28.0)) * 4.0)
                let wave = 22.0 * sin(yUp * (2.0 * .pi / 26.0)) * cos(x * (2.0 * .pi / 56.0))
                let value = UInt8(clamping: Int((bar + wave).rounded()))
                return (value, value, value)
            }
        )

        let cache = AnalysisCache(directory: tempDir.appending(path: "cache"))
        let analyzer = StabilisationAnalyzer(cache: cache)
        let analysis = try await analyzer.analyze(source: clipURL, includeRollingShutter: true)
        #expect(analysis.track.includesRollingShutter)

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

        // The bars lean furthest at frame 10.
        let peakPTS = CMTime(value: 10, timescale: fps)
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
        #expect(offSlant > 5.0)
        #expect(reduction >= 0.50, "Rolling shutter slant reduction \(reduction) < 0.50 (off=\(offSlant), medium=\(mediumSlant))")
    }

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

        // 4. Halfway between two analysed frames the correction is halfway too, and doesn't shrink the picture.
        let solution = try #require(grade.stabilisationSolution)
        let middle = solution.warp(atSourceTime: CMTime(value: 1, timescale: 60))
        let toOrigin = StabilisationMath.translation(-Double(center.x), -Double(center.y))
        let halfway = StabilisationMath.decomposeSimilarity(toOrigin * middle.homography * toOrigin.inverse)
        #expect(abs(middle.homography.determinant - 1.0) < 1e-6)
        #expect(abs(halfway.angle - 0.005) < 1e-5)
        #expect(abs(halfway.tx - 0.5) < 1e-5)
        #expect(abs(middle.rollingShutterShear - 0.25) < 1e-5)

        // 5. A frame that comes from a gap has no source time, so it is left where it is.
        var steadied = Grade()
        steadied.stabilisation = grade.stabilisation
        steadied.stabilisationSolution = solution
        let dot = CIImage(color: .white).cropped(to: CGRect(x: 30, y: 30, width: 10, height: 10))
            .composited(over: CIImage(color: .black).cropped(to: extent))
        func likeness(sourceTime: CMTime) -> Double {
            let rendered = engine.render(dot, with: steadied, at: 1.0 / 30.0, sourceTime: sourceTime)
            return Self.psnr(Self.renderRGBA8(dot, context: engine.context).pixels,
                             Self.renderRGBA8(rendered, context: engine.context).pixels)
        }
        #expect(likeness(sourceTime: .invalid) >= 60)
        #expect(likeness(sourceTime: CMTime(value: 1, timescale: 30)) < 30)
    }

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

        // The frame at the cut belongs to the new shot.
        let atCut = smoothSol.warp(atSourceTime: CMTime(value: 30, timescale: fps))
        #expect(abs(atCut.zoom - smoothSol.segments[1].minimumZoom) < 1e-9)

        // Deleting the shaky shot from the timeline lets the calm one keep more of its picture.
        let duration = track.sourceDuration.cmTime
        var timeline = TimelineEdits()
        _ = timeline.split(at: CMTime(value: 30, timescale: fps), sourceDuration: duration)
        let shaky = try #require(timeline.segments(sourceDuration: duration).first)
        let deleted = timeline.delete(segmentID: shaky.id, sourceDuration: duration.seconds)
        #expect(deleted)
        let calm = StabilisationSolver.solve(track: track, settings: smoothGrade.stabilisation, grade: smoothGrade,
                                             timeMap: timeline.timeMap(sourceDuration: duration))
        #expect(calm.minimumZoom <= smoothSol.minimumZoom - 0.05)

        // A freeze frame counts once and is zoomed like the picture around it.
        var frozen = TimelineEdits()
        _ = frozen.insertFreezeFrame(at: CMTime(value: 15, timescale: fps), duration: CMTime(value: 1, timescale: 1),
                                     sourceDuration: duration)
        #expect(frozen.segments(sourceDuration: duration).contains { $0.kind == .freeze })
        let held = StabilisationSolver.solve(track: track, settings: smoothGrade.stabilisation, grade: smoothGrade,
                                             timeMap: frozen.timeMap(sourceDuration: duration))
        #expect(held.frameCount == frameCount)
        let freeze = held.warp(atSourceTime: CMTime(value: 15, timescale: fps))
        #expect(freeze.zoom > 1.02)
        #expect(abs(freeze.zoom - held.warp(atSourceTime: CMTime(value: 16, timescale: fps)).zoom) < 1e-6)
    }
}
