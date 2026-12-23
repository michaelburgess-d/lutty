import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

// MARK: - Deterministic Test Helpers & Stub Backend

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeSyntheticStillImage(width: Int, height: Int) throws -> CGImage {
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let off = (y * width + x) * 4
            rgba[off + 0] = UInt8((x * 255) / max(1, width - 1))
            rgba[off + 1] = UInt8((y * 255) / max(1, height - 1))
            rgba[off + 2] = 128
            rgba[off + 3] = 255
        }
    }
    let data = Data(rgba)
    let provider = try #require(CGDataProvider(data: data as CFData))
    return try #require(CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: GradeEngine.sRGB,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    ))
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
}

private func writePhotoWithAuxiliaryDepth(
    to url: URL,
    rawWidth: Int,
    rawHeight: Int,
    exifOrientation: Int = 1,
    auxType: CFString,
    pixelFormat: OSType,
    depthWidth: Int,
    depthHeight: Int,
    values: [Float]
) throws {
    let primary = try makeSyntheticStillImage(width: rawWidth, height: rawHeight)
    let uti = (url.pathExtension.lowercased() == "heic" ? UTType.heic : UTType.jpeg).identifier as CFString
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil))
    CGImageDestinationAddImage(dest, primary, [kCGImagePropertyOrientation: exifOrientation] as CFDictionary)

    let data: Data
    let bytesPerRow: Int
    switch pixelFormat {
    case kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DepthFloat16:
        let f16 = values.map { Float16($0) }
        data = f16.withUnsafeBytes { Data($0) }
        bytesPerRow = depthWidth * MemoryLayout<Float16>.stride
    default:
        data = values.withUnsafeBytes { Data($0) }
        bytesPerRow = depthWidth * MemoryLayout<Float>.stride
    }
    let auxInfo: [CFString: Any] = [
        kCGImageAuxiliaryDataInfoData: data,
        kCGImageAuxiliaryDataInfoDataDescription: [
            kCGImagePropertyWidth: depthWidth,
            kCGImagePropertyHeight: depthHeight,
            kCGImagePropertyBytesPerRow: bytesPerRow,
            kCGImagePropertyPixelFormat: pixelFormat,
        ] as [CFString: Any],
    ]
    CGImageDestinationAddAuxiliaryDataInfo(dest, auxType, auxInfo as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

/// Deterministic stub backend returning a left=near (0.1), right=far (0.9) depth ramp and counting calls.
private final class CountingStubDepthBackend: DepthInferenceBackend, @unchecked Sendable {
    let modelID = "stub.depth-anything-v2-small"
    private let countLock = OSAllocatedUnfairLock(initialState: 0)

    var calls: Int {
        countLock.withLock { $0 }
    }

    func currentModelVersion() async -> String { "stub-v1" }

    func estimateDepth(_ image: CGImage) async throws -> DepthInferenceResult {
        countLock.withLock { $0 += 1 }
        let w = 64
        let h = 36
        var pixels = [UInt16](repeating: 0, count: w * h)
        var inv = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let d: Double = x < w / 2 ? 0.1 : 0.9
                pixels[y * w + x] = UInt16((d * 65535.0).rounded())
                inv[y * w + x] = Float(1.0 - d)
            }
        }
        return DepthInferenceResult(
            pixels: pixels,
            rawInverseDepth: inv,
            width: w,
            height: h,
            origin: .model,
            modelID: modelID
        )
    }
}

private func makeRGBAfImage(width: Int, height: Int, pixel: (Int, Int) -> SIMD4<Float>) -> CIImage {
    var floats = [Float](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        // CIImage bitmapData row 0 is top (y = height - 1 in y-up CI coordinates).
        let ciY = height - 1 - y
        for x in 0..<width {
            let v = pixel(x, ciY)
            let off = (y * width + x) * 4
            floats[off + 0] = v.x
            floats[off + 1] = v.y
            floats[off + 2] = v.z
            floats[off + 3] = v.w
        }
    }
    let data = floats.withUnsafeBytes { Data($0) }
    return CIImage(
        bitmapData: data,
        bytesPerRow: width * 4 * MemoryLayout<Float>.stride,
        size: CGSize(width: width, height: height),
        format: .RGBAf,
        colorSpace: nil
    )
}

private func renderRGBAf(_ image: CIImage, context: CIContext, width: Int, height: Int) -> [Float] {
    var out = [Float](repeating: 0, count: width * height * 4)
    out.withUnsafeMutableBytes { dst in
        context.render(
            image,
            toBitmap: dst.baseAddress!,
            rowBytes: width * 4 * MemoryLayout<Float>.stride,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: nil
        )
    }
    return out
}

/// Computes Laplacian variance (sharpness metric) over a sub-rect in top-left pixel coordinates of an `RGBAf` buffer.
private func laplacianVariance(
    rgba: [Float],
    width: Int,
    height: Int,
    xRange: Range<Int>,
    yRange: Range<Int>
) -> Double {
    func luma(_ x: Int, _ y: Int) -> Double {
        let off = (y * width + x) * 4
        return 0.2126 * Double(rgba[off]) + 0.7152 * Double(rgba[off + 1]) + 0.0722 * Double(rgba[off + 2])
    }
    var vals: [Double] = []
    for y in max(1, yRange.lowerBound)..<min(height - 1, yRange.upperBound) {
        for x in max(1, xRange.lowerBound)..<min(width - 1, xRange.upperBound) {
            let lap = luma(x - 1, y) + luma(x + 1, y) + luma(x, y - 1) + luma(x, y + 1) - 4.0 * luma(x, y)
            vals.append(lap)
        }
    }
    guard !vals.isEmpty else { return 0 }
    let mean = vals.reduce(0, +) / Double(vals.count)
    return vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(vals.count)
}

// MARK: - Depth Effects Test Suite

@Suite("DepthEffectsTests", .fastTest, .timeLimit(.minutes(2)))
struct DepthEffectsTests {
    @Test func syntheticSceneLinearLensBlurPreservesSharpForegroundAndSpecularBokeh() throws {
        let w = 160
        let h = 160
        let context = CIContext(options: GradeEngine.contextOptions)

        // Left half (x < 80): foreground at d = 0.1 with crisp alternating stripes (high Laplacian variance).
        // Right half (x >= 80): background at d = 0.9 with dark base (0.05) + 10.0 linear specular highlight at (120, 80).
        let linearColor = makeRGBAfImage(width: w, height: h) { x, y in
            if x < 80 {
                let v: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.55 : 0.15
                return SIMD4(v, v, v, 1.0)
            } else {
                let isSpecular = abs(x - 120) <= 1 && abs(y - 80) <= 1
                let v: Float = isSpecular ? 10.0 : 0.05
                return SIMD4(v, v, v, 1.0)
            }
        }
        // Equivalent sRGB-clamped control where specular is clipped to 1.0 before blur.
        let clampedControl = makeRGBAfImage(width: w, height: h) { x, y in
            if x < 80 {
                let v: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.55 : 0.15
                return SIMD4(v, v, v, 1.0)
            } else {
                let isSpecular = abs(x - 120) <= 1 && abs(y - 80) <= 1
                let v: Float = isSpecular ? 1.0 : 0.05
                return SIMD4(v, v, v, 1.0)
            }
        }
        let depthImage = makeRGBAfImage(width: w, height: h) { x, _ in
            let d: Float = x < 80 ? 0.1 : 0.9
            return SIMD4(d, d, d, 1.0)
        }

        let settings = LensBlurSettings(
            amount: 0.6,
            focus: 0.1,
            focusRange: 0.15,
            highlightBoost: 0.35,
            aperture: .circular,
            edgeProtect: 0.8,
            focusMode: .manual
        )

        let blurredHDR = DepthKernels.applyLensBlur(
            to: linearColor,
            depthImage: depthImage,
            settings: settings,
            focusDepth: 0.1,
            interactive: false
        )
        let blurredClamped = DepthKernels.applyLensBlur(
            to: clampedControl,
            depthImage: depthImage,
            settings: settings,
            focusDepth: 0.1,
            interactive: false
        )

        let origBuf = renderRGBAf(linearColor, context: context, width: w, height: h)
        let hdrBuf = renderRGBAf(blurredHDR, context: context, width: w, height: h)
        let ctrlBuf = renderRGBAf(blurredClamped, context: context, width: w, height: h)

        // (a) Foreground sharpness >= 98% (Laplacian variance).
        let origVar = laplacianVariance(rgba: origBuf, width: w, height: h, xRange: 10..<70, yRange: 10..<150)
        let blurredVar = laplacianVariance(rgba: hdrBuf, width: w, height: h, xRange: 10..<70, yRange: 10..<150)
        #expect(origVar > 0.01)
        #expect(blurredVar >= origVar * 0.98)

        // (b) Bright circular bokeh disc in background has peak linear radiance > 1.5x sRGB-clamped control.
        // Check a ring 2-4 pixels away from the specular center so we measure expanded bokeh disc radiance.
        var hdrRingPeak: Float = 0
        var ctrlRingPeak: Float = 0
        for dy in -4...4 {
            for dx in -4...4 {
                let r = hypot(Double(dx), Double(dy))
                guard r >= 2.0 && r <= 4.0 else { continue }
                let px = 120 + dx
                let py = (h - 1 - 80) + dy
                let off = (py * w + px) * 4
                hdrRingPeak = max(hdrRingPeak, hdrBuf[off])
                ctrlRingPeak = max(ctrlRingPeak, ctrlBuf[off])
            }
        }
        #expect(hdrRingPeak > 1.5 * max(0.05, ctrlRingPeak))

        // (c) Foreground-edge halo bleed < 2% of bright background intensity (`edgeProtect = 0.8`).
        let edgeColor = makeRGBAfImage(width: w, height: h) { x, _ in
            x < 80 ? SIMD4(0.0, 0.0, 0.0, 1.0) : SIMD4(5.0, 5.0, 5.0, 1.0)
        }
        let edgeOut = DepthKernels.applyLensBlur(
            to: edgeColor, depthImage: depthImage, settings: settings, focusDepth: 0.1, interactive: false
        )
        let edgeBuf = renderRGBAf(edgeOut, context: context, width: w, height: h)
        // Check foreground column immediately adjacent to boundary (x = 79).
        var maxFgBleed: Float = 0
        for y in 20..<140 {
            maxFgBleed = max(maxFgBleed, edgeBuf[(y * w + 79) * 4])
        }
        #expect(maxFgBleed < 5.0 * 0.02)

        // (d) All aperture shapes & interactive mode run cleanly with finite non-negative output.
        for shape in ApertureShape.allCases {
            var s = settings
            s.aperture = shape
            let out = DepthKernels.applyLensBlur(
                to: linearColor, depthImage: depthImage, settings: s, focusDepth: 0.1, interactive: shape == .oval
            )
            let buf = renderRGBAf(out, context: context, width: w, height: h)
            #expect(buf.allSatisfy { $0.isFinite && $0 >= -1e-4 })
        }

        // (e) Blur grows with distance from the focus plane, and a slightly soft middle distance isn't left sharp.
        let stripes = makeRGBAfImage(width: 150, height: 60) { x, y in
            let v: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.70 : 0.10
            return SIMD4(v, v, v, 1.0)
        }
        // The blur of a 640-pixel picture, so the small test picture gets a visible one.
        let reference = CGRect(x: 0, y: 0, width: 640, height: 640)
        func sharpness(_ settings: LensBlurSettings, xRange: Range<Int>, depth: (Int) -> Float) -> Double {
            let depths = makeRGBAfImage(width: 150, height: 60) { x, _ in SIMD4(depth(x), depth(x), depth(x), 1.0) }
            let out = DepthKernels.applyLensBlur(
                to: stripes, depthImage: depths, settings: settings, focusDepth: 0.10,
                referenceBounds: reference, interactive: false
            )
            return laplacianVariance(rgba: renderRGBAf(out, context: context, width: 150, height: 60),
                                     width: 150, height: 60, xRange: xRange, yRange: 10..<50)
        }
        let steps = LensBlurSettings(
            amount: 0.75, focus: 0.10, focusRange: 0.12, highlightBoost: 0.0,
            aperture: .circular, edgeProtect: 0.8, focusMode: .manual
        )
        let bands: (Int) -> Float = { $0 < 50 ? 0.10 : ($0 < 100 ? 0.27 : 0.90) }
        let near = sharpness(steps, xRange: 10..<40, depth: bands)
        let middle = sharpness(steps, xRange: 60..<90, depth: bands)
        let far = sharpness(steps, xRange: 110..<140, depth: bands)
        #expect(near > 0.02)
        #expect(middle < near * 0.70)
        #expect(far < middle)

        // (f) Ground that slopes away is blurred all along, however strongly edges are protected.
        for edgeProtect in [0.8, 1.0] {
            var slope = steps
            slope.edgeProtect = edgeProtect
            #expect(sharpness(slope, xRange: 16..<134) { 0.45 + 0.50 * Float($0) / 149 } < near * 0.45,
                    "Edge protection \(edgeProtect)")
        }

        // (g) A close object out of focus spreads softly over the sharp background, but only next to its edge.
        let closeObject = makeRGBAfImage(width: 128, height: 64) { x, _ in
            x < 64 ? SIMD4(2.0, 0.1, 0.1, 1.0) : SIMD4(0.05, 0.05, 0.05, 1.0)
        }
        let step = makeRGBAfImage(width: 128, height: 64) { x, _ in
            let d: Float = x < 64 ? 0.10 : 0.80
            return SIMD4(d, d, d, 1.0)
        }
        var backgroundFocus = steps
        backgroundFocus.focus = 0.80
        let spread = renderRGBAf(DepthKernels.applyLensBlur(
            to: closeObject, depthImage: step, settings: backgroundFocus, focusDepth: 0.80,
            referenceBounds: reference, interactive: false
        ), context: context, width: 128, height: 64)
        #expect(spread[(32 * 128 + 65) * 4] > 0.15)
        #expect(abs(spread[(32 * 128 + 110) * 4] - 0.05) < 0.02)
    }

    @Test func sceneLinearPlacementAndPreviewExportParity() async throws {
        let dir = try makeTempDir("lutty-depth-parity")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = GradeEngine()
        let width = 96, height = 64

        // Fine stripes everywhere. The stub says the left half is near and the right half far.
        let stripes = makeRGBAfImage(width: width, height: height) { x, y in
            let v: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.35 : 0.10
            return SIMD4(v, v, v, 1.0)
        }
        let source = dir.appending(path: "still.png")
        try writePNG(try #require(engine.context.createCGImage(
            stripes, from: stripes.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB
        )), to: source)

        var grade = Grade()
        grade.autoMode = .off
        grade.picture.depth = DepthAdjustments(
            blur: LensBlurSettings(amount: 0.45, focus: 0.1, focusRange: 0.15, focusMode: .manual),
            haze: AtmosphericHazeSettings(amount: 0.35, startDistance: 0.3, falloff: 0.5, tint: 0.2)
        )
        var brighter = PictureAdjustments()
        brighter.exposure = 1
        var layer = StyleLayerDecision.adjustmentBrush(name: "Near", adjustments: brighter, mask: .smart, strength: 1)
        let mask = SmartMaskConfig(
            kind: .depth,
            refinement: SmartMaskRefinement(invert: false, feather: 0, expand: 0, fineEdges: false),
            depthRange: DepthMaskRange(near: 0.0, far: 0.4, falloff: 0.18)
        )
        layer.smartMask = mask
        grade.styleLayers = [layer]

        let stub = CountingStubDepthBackend()
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let destination = dir.appending(path: "out.png")
        let prepared = try await DepthResolver.$override.withValue(DepthResolver(backend: stub, cache: cache)) {
            try await SmartMaskResolver.$override.withValue(SmartMaskResolver(cache: cache)) {
                let prepared = try await engine.preparedGrade(for: source, with: grade)
                try await ProductionExport.run(
                    source: source, grade: grade, destination: destination,
                    preset: "custom", aspect: "keep", includeLocation: false, settings: ["format": "png"]
                )
                return prepared
            }
        }
        // The blur, the haze, the mask and the export all use one depth estimate.
        #expect(stub.calls == 1)
        let depthMap = try #require(prepared.depthMap)
        #expect(prepared.smartMattes.matte(for: mask)?.depthMap == depthMap)

        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let picture = try engine.openStill(source, input: prepared.input)
        func floats(_ image: CIImage) -> [Float] {
            ViewerParityFixtures.pixels(image, in: canvas, engine: engine).flatMap { [$0.x, $0.y, $0.z, $0.w] }
        }
        let preview = floats(engine.render(picture, with: prepared, interactiveDepth: false))
        let exported = floats(try engine.openStill(destination, input: .display))
        let squares = zip(preview, exported).map { Double(($0 - $1) * ($0 - $1)) }
        #expect(squares.reduce(0, +) / Double(squares.count) < pow(10, -4.2))

        // The exported file shows all three: the far half soft and hazy, the near half sharp and brighter.
        let untouched = floats(picture)
        func sharpness(_ pixels: [Float], _ columns: Range<Int>) -> Double {
            laplacianVariance(rgba: pixels, width: width, height: height, xRange: columns, yRange: 8..<56)
        }
        func brightness(_ pixels: [Float], _ columns: Range<Int>) -> Float {
            let values = (8..<56).flatMap { y in columns.map { pixels[(y * width + $0) * 4] } }
            return values.reduce(0, +) / Float(values.count)
        }
        let nearHalf = 6..<40, farHalf = 56..<90
        #expect(sharpness(exported, nearHalf) > sharpness(untouched, nearHalf) * 0.9)
        #expect(sharpness(exported, farHalf) < sharpness(untouched, farHalf) * 0.3)
        #expect(brightness(exported, nearHalf) > brightness(untouched, nearHalf) + 0.08)
        var unmasked = prepared
        unmasked.styleLayers = []
        let withoutLayer = floats(engine.render(picture, with: unmasked, interactiveDepth: false))
        #expect(abs(brightness(preview, farHalf) - brightness(withoutLayer, farHalf)) < 0.01)
        var clear = unmasked
        clear.picture.depth?.haze.amount = 0
        #expect(abs(brightness(withoutLayer, farHalf)
            - brightness(floats(engine.render(picture, with: clear, interactiveDepth: false)), farHalf)) > 0.03)

        // Log footage gets the same haze in its far half only.
        var log = unmasked
        log.input = .slog3Cine
        var clearLog = log
        clearLog.picture.depth?.haze.amount = 0
        let flat = CIImage(color: CIColor(red: 0.41, green: 0.41, blue: 0.41)).cropped(to: canvas)
        let hazyLog = floats(engine.render(flat, with: log))
        let plainLog = floats(engine.render(flat, with: clearLog))
        #expect(!hazyLog.contains { !$0.isFinite })
        #expect(abs(brightness(hazyLog, nearHalf) - brightness(plainLog, nearHalf)) < 0.01)
        #expect(abs(brightness(hazyLog, farHalf) - brightness(plainLog, farHalf)) > 0.03)
    }

    @Test func depthTrackStorePersistenceLRUBoundsAndTimelineAlignment() throws {
        let dir = try makeTempDir("lutty-ldepth")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dummySource = dir.appending(path: "clip.mp4")
        try Data("video".utf8).write(to: dummySource)
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let fp = try #require(SourceFingerprint(dummySource))
        let key = try DepthStabilizer.trackCacheKey(
            fingerprint: fp, input: .display, modelID: "stub", modelVersion: "v1"
        )

        let w = 32, h = 18
        var frames: [DepthTrackFrameInput] = []
        for i in 0..<30 {
            let val = UInt16(min(65535, i * 2000))
            frames.append(DepthTrackFrameInput(
                pts: CMTime(value: CMTimeValue(i), timescale: 30),
                shotIndex: 0,
                pixels: [UInt16](repeating: val, count: w * h)
            ))
        }
        let shots = [DepthShotSummary(start: 0.0, end: 29.0 / 30.0, temporalJitter: 0.004)]
        let coverage = [DepthTrackRange(start: 0.0, end: 29.0 / 30.0)]

        // Small custom LRU testing both 24-frame cap and byte cap.
        let lru = DepthTrackFrameCache(maxFramesPerTrack: 24, maxTotalBytes: 32 * 1024 * 1024)
        let saved = try DepthTrackStore.save(
            width: w, height: h, frames: frames, shots: shots, coverage: coverage,
            for: key, cache: cache, frameCache: lru
        )
        #expect(saved.frameCount == 30)
        #expect(saved.shots == shots)

        let reopened = try #require(try DepthTrackStore.open(for: key, cache: cache, frameCache: lru))
        #expect(reopened.frameCount == 30)

        // Decode all 30 frames and verify LRU never exceeds 24 frames per track.
        for i in 0..<30 {
            #expect(reopened.decodeFrame(at: i) != nil)
        }
        #expect(lru.frameCount(forTrack: reopened.key) <= 24)
        #expect(lru.totalBytes <= 32 * 1024 * 1024)

        // TimelineTimeMap alignment: 2x speed maps editedTime = 0.25s -> sourceTime = 0.50s (frame 15 -> 30000).
        let anchorImg = try #require(reopened.decodeFrame(at: 0))
        let map = DepthMap(
            key: key.digest,
            image: anchorImg,
            modelID: "stub",
            statistics: DepthMapStatistics(p05: 0, p95: 1, autoForegroundFocus: 0.25),
            track: reopened,
            sourceDuration: CMTime(value: 1, timescale: 1)
        )
        let durationCM = CMTime(value: 1, timescale: 1)
        var timeline = TimelineEdits()
        let segments = timeline.segments(sourceDuration: durationCM)
        let rate = try #require(RationalRate(numerator: 2, denominator: 1))
        if let firstID = segments.first?.id {
            _ = timeline.setSpeed(segmentID: firstID, rate: rate, sourceDuration: durationCM)
        }
        let sampled = try #require(map.sampleDepth(
            atNormalizedSourcePoint: CGPoint(x: 0.5, y: 0.5),
            atEditedTime: 0.25,
            timeline: timeline
        ))
        let expected = Double(15 * 2000) / 65535.0
        #expect(abs(sampled - expected) < 0.05)

        // The focus moves smoothly between its keyframes and holds outside them.
        let blur = LensBlurSettings(
            amount: 0.5, focus: 0.25, focusRange: 0.15, focusMode: .manual,
            keyframes: [
                DepthFocusKeyframe(sourceTime: 1.0, focusDepth: 0.1),
                DepthFocusKeyframe(sourceTime: 3.0, focusDepth: 0.9),
            ]
        )
        #expect(abs(blur.resolvedFocus(atSourceTime: 0.0) - 0.1) < 1e-6)
        #expect(abs(blur.resolvedFocus(atSourceTime: 1.0) - 0.1) < 1e-6)
        #expect(abs(blur.resolvedFocus(atSourceTime: 2.0) - 0.5) < 1e-6)
        #expect(abs(blur.resolvedFocus(atSourceTime: 3.0) - 0.9) < 1e-6)
        #expect(abs(blur.resolvedFocus(atSourceTime: 5.0) - 0.9) < 1e-6)

        // A freeze frame keeps the depth of the frame it holds, and a gap has none.
        let gray = try #require(DepthMap.makeGray16Image(pixels: [UInt16](repeating: 32768, count: 256), width: 16, height: 16))
        let fourSeconds = CMTime(value: 4, timescale: 1)
        let held = DepthMap(
            key: "tl", image: gray,
            statistics: DepthMapStatistics(p05: 0.2, p95: 0.8, autoForegroundFocus: 0.3),
            sourceDuration: fourSeconds
        )
        var edits = TimelineEdits()
        _ = edits.insertFreezeFrame(at: CMTime(value: 1, timescale: 1), duration: CMTime(value: 1, timescale: 1), sourceDuration: fourSeconds)
        // Deleting the last second leaves a gap from 4 to 5 seconds.
        _ = edits.split(at: CMTime(value: 4, timescale: 1), sourceDuration: fourSeconds)
        let lastSegID = try #require(edits.segments(sourceDuration: fourSeconds).last?.id)
        let deleted = edits.delete(segmentID: lastSegID, sourceDuration: 4.0)
        #expect(deleted)
        let freezeMapped = try #require(held.mappedSourceTime(atEditedTime: 1.5, timeline: edits))
        #expect(abs(freezeMapped.seconds - 1.0) < 0.05)
        #expect(held.mappedSourceTime(atEditedTime: 4.5, timeline: edits) == nil)
        #expect(held.resolvedImage(atEditedTime: 4.5, timeline: edits) == nil)
    }

    @Test func scenePrepAndPostLinearMatchStyleKernelsSceneForSLog3AndCameraRaw() {
        let w = 48, h = 32
        let engine = GradeEngine()
        let context = engine.context

        let inputs: [(InputProfile, CIImage)] = [
            (.slog3Cine, makeRGBAfImage(width: w, height: h) { x, y in
                let r = 0.15 + 0.65 * Float(x) / Float(w - 1)
                let g = 0.20 + 0.55 * Float(y) / Float(h - 1)
                let b = 0.35 + 0.35 * Float(x + y) / Float(w + h - 2)
                return SIMD4(r, g, b, 1.0)
            }),
            (.cameraRaw, makeRGBAfImage(width: w, height: h) { x, y in
                let r = 0.02 + 2.5 * Float(x) / Float(w - 1)
                let g = 0.05 + 1.8 * Float(y) / Float(h - 1)
                let b = 0.03 + 1.2 * Float(x + y) / Float(w + h - 2)
                return SIMD4(r, g, b, 1.0)
            }),
        ]

        for (profile, img) in inputs {
            var grade = Grade()
            grade.input = profile
            grade.autoMode = .off
            grade.picture.exposure = 0.35
            grade.picture.warmth = 0.15
            grade.picture.tint = -0.10
            grade.picture.contrast = 0.20
            grade.picture.highlights = -0.25
            grade.picture.shadows = 0.30
            grade.picture.vibrance = 0.20

            let development = SceneDevelopment(grade: grade, auto: nil, shotMatch: nil)
            let sceneInput = engine.sceneInput(img, input: profile)
            let direct = StyleKernels.apply(StyleKernels.scene, to: sceneInput, arguments: development.arguments(bloom: nil))
            let prepared = DepthKernels.prepareSceneLinear(sceneInput, development: development)
            let viaPrep = StyleKernels.apply(StyleKernels.scene, to: prepared, arguments: development.postLinearArguments(bloom: nil))

            let directBuf = renderRGBAf(direct, context: context, width: w, height: h)
            let prepBuf = renderRGBAf(viaPrep, context: context, width: w, height: h)
            var maxDiff: Float = 0
            for i in 0..<directBuf.count where i % 4 != 3 {
                maxDiff = max(maxDiff, abs(directBuf[i] - prepBuf[i]))
            }
            #expect(maxDiff < 0.005, "Scene prep + postLinearArguments must match StyleKernels.scene for \(profile.rawValue) (diff=\(maxDiff))")
        }
    }

    @Test func huberStabilizationHandlesRealDepthAnythingMagnitudeRange() {
        let w = 48, h = 32
        func isObject(_ i: Int) -> Bool { (14..<34).contains(i % w) && (8..<24).contains(i / w) }
        struct Flicker { let label: String; let far, near, scale, shift, outlier: Float }
        // The second case has the numbers the depth model really returns, with a tenth of the object's pixels badly wrong.
        let cases = [
            Flicker(label: "0 to 1", far: 0.2, near: 0.85, scale: 0.15, shift: 0.12, outlier: 0),
            Flicker(label: "model range", far: 70, near: 280, scale: 0.18, shift: 45, outlier: 150),
        ]
        for flicker in cases {
            var random = TestNoise(seed: 0x1234_ABCD_9876_5432)
            let frames = (0..<24).map { t -> DepthStabilizer.RawShotFrame in
                let scale = t == 0 ? 1 : 1 + flicker.scale * Float(random.next())
                let shift = t == 0 ? 0 : flicker.shift * Float(random.next())
                let depth = (0..<(w * h)).map { i -> Float in
                    let wrong = t > 0 && isObject(i) && (i + t * 7) % 10 == 0
                    return (isObject(i) ? flicker.near : flicker.far) * scale + shift + (wrong ? flicker.outlier : 0)
                }
                return DepthStabilizer.RawShotFrame(pts: CMTime(value: CMTimeValue(t), timescale: 30), rawDepth: depth)
            }
            /// How much the still background changes from frame to frame.
            func backgroundFlicker(_ sequence: [[Float]]) -> Double {
                let background = (0..<(w * h)).filter { !isObject($0) }
                let changes = zip(sequence, sequence.dropFirst()).map { a, b in
                    background.reduce(0.0) { $0 + Double(abs(a[$1] - b[$1])) } / Double(background.count)
                }
                return changes.reduce(0, +) / Double(changes.count)
            }
            let range = flicker.near - flicker.far
            let before = backgroundFlicker(frames.map { $0.rawDepth.map { min(1, max(0, 1 - ($0 - flicker.far) / range)) } })
            let result = DepthStabilizer.stabilizeShot(frames, width: w, height: h, rawIsInverseDepth: true)
            let after = backgroundFlicker(result.frames.map { $0.pixels.map { Float($0) / 65535 } })
            #expect(before > 0.03, "\(flicker.label)")
            #expect(after < 0.015, "\(flicker.label)")
            #expect(after <= before * 0.20, "\(flicker.label)")
            // The object is still in front of the background.
            let last = result.frames[23].pixels
            #expect(Int(last[16 * w + 24]) + 20_000 < Int(last[2 * w + 2]), "\(flicker.label)")
        }

        // The whole scene moves 3 px to the right, and something close appears in front of it.
        func scene(shift: Int, occluder: Bool) -> (depth: [Float], luma: [Float]) {
            var depth = [Float](repeating: 0.85, count: w * h)
            var luma = [Float](repeating: 0.50, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let sx = x - shift, i = y * w + x
                    luma[i] = 0.35 + 0.15 * sin(Float(sx) * 0.45) * cos(Float(y) * 0.35)
                    if (14..<22).contains(sx) && (6..<26).contains(y) { depth[i] = 0.15; luma[i] = 0.85 }
                    if occluder && (30..<38).contains(x) && (8..<24).contains(y) { depth[i] = 0.15; luma[i] = 0.05 }
                }
            }
            return (depth, luma)
        }
        let moving = [scene(shift: 0, occluder: false), scene(shift: 3, occluder: true)].enumerated().map { index, frame in
            DepthStabilizer.RawShotFrame(pts: CMTime(value: CMTimeValue(index), timescale: 30),
                                         rawDepth: frame.depth, luminance: frame.luma)
        }
        let settled = DepthStabilizer.stabilizeShot(moving, width: w, height: h, rawIsInverseDepth: false).frames
        #expect(settled.count == 2)
        // Neither the newcomer nor the moved object takes on the depth of what was there before.
        #expect(Double(settled[1].pixels[16 * w + 34]) / 65535 < 0.35)
        #expect(Double(settled[1].pixels[16 * w + 21]) / 65535 < 0.30)
    }

    @Test func stabilizeVideoEndToEndCutSplitMergeAndCancellation() async throws {
        let dir = try makeTempDir("lutty-stab-video")
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appending(path: "two_shots.mp4")
        // Plain blue for eight frames, then a red and yellow check.
        try await writeTestVideo(to: videoURL, frameRate: .rate25, frameCount: 16, colorForPixel: { frame, x, y in
            frame < 8 ? (10, 20, 240) : (245, (x / 4 + y / 4) % 2 == 0 ? 235 : 30, 10)
        })

        let stub = CountingStubDepthBackend()
        let stubEngine = DepthEngine(backend: stub)
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))

        // (a) Full clip stabilization splits into >= 2 shots across the visual cut.
        let full = try await DepthStabilizer.stabilizeVideo(
            source: videoURL, grade: Grade(), scope: .clip, anchorSourceTime: nil,
            cache: cache, depthEngine: stubEngine
        )
        #expect(full.handle.frameCount >= 14)
        #expect(full.shots.count >= 2, "Visual cut between frame 7 and 8 should split into >= 2 shots")

        // (b) Partial shot merge: stabilize shot 0, then merge shot 1 into a fresh cache; verify both shots & incrementing shotIndex.
        let mergeCache = AnalysisCache(directory: dir.appending(path: "merge-cache", directoryHint: .isDirectory))
        let part0 = try await DepthStabilizer.stabilizeVideo(
            source: videoURL, grade: Grade(), scope: .shot, anchorSourceTime: 0.1,
            cache: mergeCache, depthEngine: stubEngine
        )
        #expect(part0.handle.shots.count >= 1)
        let part1 = try await DepthStabilizer.stabilizeVideo(
            source: videoURL, grade: Grade(), scope: .shot, anchorSourceTime: 0.5,
            cache: mergeCache, depthEngine: stubEngine
        )
        #expect(part1.handle.shots.count >= 2, "Merging a second shot must preserve previous shot summaries")
        let distinctShotIndices = Set(part1.handle.records.map { $0.shotIndex })
        #expect(distinctShotIndices.count >= 2, "Merged shot must increment shotIndex rather than colliding with shot 0")

        // (c) A cancelled analysis stops with a cancellation and stores nothing.
        let cancelledCache = AnalysisCache(directory: dir.appending(path: "cancelled-cache", directoryHint: .isDirectory))
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            _ = try await DepthStabilizer.stabilizeVideo(
                source: videoURL, grade: Grade(), scope: .clip, anchorSourceTime: nil,
                cache: cancelledCache, depthEngine: stubEngine
            )
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func imageIODepthAsymmetricQuadrantOrientationAndInvalidPixelsMapToFar() throws {
        let dir = try makeTempDir("lutty-aux-orient")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawW = 64, rawH = 36
        // Unique near marker ONLY in raw top-left quadrant (x < 32, y < 18 -> disparity = 4.0; other 3 quadrants = 0.2).
        var quadDisp = [Float](repeating: 0.2, count: rawW * rawH)
        for y in 0..<(rawH / 2) {
            for x in 0..<(rawW / 2) {
                quadDisp[y * rawW + x] = 4.0
            }
        }
        let provider = ImageIODepthProvider()

        // The near corner, top left as stored, ends up top right after a quarter turn clockwise (6), bottom left the other way (8).
        for (orientation, format, nearCorner) in [
            (6, kCVPixelFormatType_DisparityFloat16, CGPoint(x: 0.75, y: 0.25)),
            (8, kCVPixelFormatType_DisparityFloat32, CGPoint(x: 0.25, y: 0.75)),
        ] {
            let url = dir.appending(path: "exif\(orientation).jpg")
            try writePhotoWithAuxiliaryDepth(
                to: url, rawWidth: rawW, rawHeight: rawH, exifOrientation: orientation,
                auxType: kCGImageAuxiliaryDataTypeDisparity, pixelFormat: format,
                depthWidth: rawW, depthHeight: rawH, values: quadDisp
            )
            #expect(provider.availableDepthKind(for: url) == .disparity)
            let depth = try #require(provider.depth(source: url))
            #expect(depth.origin == .cameraAuxiliary)
            #expect(depth.width == rawH && depth.height == rawW)
            for corner in [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.25), CGPoint(x: 0.25, y: 0.75), CGPoint(x: 0.75, y: 0.75)] {
                let sample = DepthMap.bilinearSample(
                    pixels: depth.pixels, width: depth.width, height: depth.height, nx: corner.x, ny: corner.y
                )
                #expect(corner == nearCorner ? sample < 0.15 : sample > 0.85, "Orientation \(orientation), \(corner)")
            }
        }

        // Depth in metres runs the other way: the small numbers are near.
        let metres = (0..<(rawW * rawH)).map { Float($0 % rawW < rawW / 2 ? 1 : 10) }
        let metresURL = dir.appending(path: "metres.jpg")
        try writePhotoWithAuxiliaryDepth(
            to: metresURL, rawWidth: rawW, rawHeight: rawH,
            auxType: kCGImageAuxiliaryDataTypeDepth, pixelFormat: kCVPixelFormatType_DepthFloat32,
            depthWidth: rawW, depthHeight: rawH, values: metres
        )
        let fromMetres = try #require(provider.depth(source: metresURL))
        func sample(_ pixels: [UInt16], _ nx: Double, _ ny: Double) -> Double {
            DepthMap.bilinearSample(pixels: pixels, width: rawW, height: rawH, nx: nx, ny: ny)
        }
        #expect(sample(fromMetres.pixels, 0.2, 0.5) < 0.15)
        #expect(sample(fromMetres.pixels, 0.8, 0.5) > 0.85)

        // A patch the camera couldn't measure counts as far away, although everything around it is near.
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let unmeasured: [(ImageIODepthProvider.AuxiliaryKind, OSType, near: Float, far: Float, holes: [Float])] = [
            (.depth, kCVPixelFormatType_DepthFloat32, 1, 8, [.nan, 0, -2.5]),
            (.disparity, kCVPixelFormatType_DisparityFloat32, 3, 0.2, [.nan, .infinity]),
        ]
        for (kind, format, near, far, holes) in unmeasured {
            let values = (0..<(rawW * rawH)).map { i -> Float in
                let x = i % rawW, y = i / rawW
                if (4..<10).contains(x) && (4..<10).contains(y) { return holes[(x + y) % holes.count] }
                return x < rawW / 2 ? near : far
            }
            let dictionary: [CFString: Any] = [
                kCGImageAuxiliaryDataInfoData: values.withUnsafeBytes { Data($0) },
                kCGImageAuxiliaryDataInfoDataDescription: [
                    kCGImagePropertyWidth: rawW,
                    kCGImagePropertyHeight: rawH,
                    kCGImagePropertyBytesPerRow: rawW * MemoryLayout<Float>.stride,
                    kCGImagePropertyPixelFormat: format,
                ] as [CFString: Any],
            ]
            let decoded = try #require(ImageIODepthProvider.decodeAuxiliaryDictionary(dictionary, kind: kind, exifOrientation: 1))
            var read = [Float](repeating: 0, count: rawW * rawH)
            read.withUnsafeMutableBytes { bytes in
                context.render(decoded, toBitmap: bytes.baseAddress!, rowBytes: rawW * MemoryLayout<Float>.stride,
                               bounds: CGRect(x: 0, y: 0, width: rawW, height: rawH), format: .Rf, colorSpace: nil)
            }
            let depth = ImageIODepthProvider.normalizeToNearFar(read, kind: kind)
            #expect(sample(depth.pixels, 7.0 / Double(rawW), 7.0 / Double(rawH)) > 0.90, "\(kind)")
            #expect(sample(depth.pixels, 0.3, 0.7) < 0.15, "\(kind)")
        }
    }

    // Regression: sky-heavy coastal/landscape frames (>55% clamped far u16 = 65535, foreground in bottom 30%)
    // must focus on foreground rather than collapsing onto bin 63 (d = 0.9922) and inverting background blur.
    @Test func skyHeavyLandscapeAutoForegroundFocusStaysOnForegroundWithAndWithoutGuideLuma() throws {
        let w = 128
        let h = 96
        let count = w * h
        var pixels = [UInt16](repeating: 65535, count: count)
        var guide = [UInt8](repeating: 180, count: count)
        let skyEndRow = Int(Double(h) * 0.60) // 60% clamped far sky & distant ocean (u16 = 65535)
        let fgStartRow = Int(Double(h) * 0.70) // bottom 30% foreground beach/surf subject
        for y in skyEndRow..<fgStartRow {
            let t = Double(y - skyEndRow) / Double(max(1, fgStartRow - skyEndRow))
            let midDepth = 0.78 - 0.30 * t
            let u16 = UInt16((midDepth * 65535.0).rounded())
            for x in 0..<w {
                pixels[y * w + x] = u16
                guide[y * w + x] = 120
            }
        }
        for y in fgStartRow..<h {
            let t = Double(y - fgStartRow) / Double(max(1, h - fgStartRow))
            let fgDepth = 0.28 - 0.16 * t // 0.28 -> 0.12 near foreground
            let u16 = UInt16((fgDepth * 65535.0).rounded())
            for x in 0..<w {
                pixels[y * w + x] = u16
                // Textured foreground surf/rocks vs smooth sky
                guide[y * w + x] = ((x + y) % 2 == 0) ? 210 : 70
            }
        }

        let statsWithGuide = DepthMap.computeStatistics(pixels: pixels, width: w, height: h, guideLuma: guide)
        let statsWithoutGuide = DepthMap.computeStatistics(pixels: pixels, width: w, height: h, guideLuma: nil)
        #expect(statsWithGuide.autoForegroundFocus < 0.45, "Expected foreground focus < 0.45 with guideLuma, got \(statsWithGuide.autoForegroundFocus)")
        #expect(statsWithoutGuide.autoForegroundFocus < 0.45, "Expected foreground focus < 0.45 without guideLuma, got \(statsWithoutGuide.autoForegroundFocus)")
        #expect(statsWithGuide.autoForegroundFocus <= 0.32)
        #expect(statsWithoutGuide.autoForegroundFocus <= 0.32)

        // Verify LensBlurSettings.resolvedFocus keeps foreground sharp (low CoC) and far sky blurred (high CoC).
        let img = try #require(DepthMap.makeGray16Image(pixels: pixels, width: w, height: h))
        let map = DepthMap(key: "sky-heavy", image: img, statistics: statsWithGuide, pixels: pixels)
        let settings = LensBlurSettings(amount: 0.6, focus: 0.25, focusRange: 0.15, focusMode: .autoForeground)
        let resolved = settings.resolvedFocus(depthMap: map)
        #expect(resolved < 0.45)

        let halfRange = settings.focusRange * 0.5
        let fgCoC = max(0.0, abs(0.20 - resolved) - halfRange)
        let skyCoC = max(0.0, abs(1.0 - resolved) - halfRange)
        #expect(fgCoC < 0.08, "Foreground subject should sit inside/near sharp focus band (CoC \(fgCoC))")
        #expect(skyCoC > 0.50, "Far sky/ocean should be strongly defocused (CoC \(skyCoC))")

        // Render through DepthKernels.applyLensBlur and confirm foreground retains sharpness while far band blurs.
        let context = CIContext(options: GradeEngine.contextOptions)
        let scene = makeRGBAfImage(width: w, height: h) { x, _ in
            let v: Float = ((x / 2) % 2 == 0) ? 0.6 : 0.15
            return SIMD4(v, v, v, 1.0)
        }
        let depthCI = makeRGBAfImage(width: w, height: h) { x, ciY in
            let topLeftY = h - 1 - ciY
            let d = Float(pixels[topLeftY * w + x]) / 65535.0
            return SIMD4(d, d, d, 1.0)
        }
        let blurred = DepthKernels.applyLensBlur(
            to: scene, depthImage: depthCI, settings: settings, focusDepth: resolved, interactive: false
        )
        let origBuf = renderRGBAf(scene, context: context, width: w, height: h)
        let blurBuf = renderRGBAf(blurred, context: context, width: w, height: h)
        let origFgVar = laplacianVariance(rgba: origBuf, width: w, height: h, xRange: 10..<(w - 10), yRange: (fgStartRow + 4)..<(h - 4))
        let blurFgVar = laplacianVariance(rgba: blurBuf, width: w, height: h, xRange: 10..<(w - 10), yRange: (fgStartRow + 4)..<(h - 4))
        let origSkyVar = laplacianVariance(rgba: origBuf, width: w, height: h, xRange: 10..<(w - 10), yRange: 4..<(skyEndRow - 4))
        let blurSkyVar = laplacianVariance(rgba: blurBuf, width: w, height: h, xRange: 10..<(w - 10), yRange: 4..<(skyEndRow - 4))
        #expect(blurFgVar >= origFgVar * 0.85, "Foreground should remain sharp under Auto Foreground focus")
        #expect(blurSkyVar < origSkyVar * 0.35, "Distant sky/ocean should be blurred under Auto Foreground focus")

        // All-clamped-far fallback must never collapse to 0.9922.
        let allFar = [UInt16](repeating: 65535, count: 64 * 36)
        let allFarStats = DepthMap.computeStatistics(pixels: allFar, width: 64, height: 36)
        #expect(allFarStats.autoForegroundFocus <= 0.45)
    }
}
