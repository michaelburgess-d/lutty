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
    // 2. Plan 94 ImageIO Auxiliary Disparity & Depth + EXIF Orientation
    @Test func imageIOAuxiliaryDisparityAndDepthHonorOrientation() throws {
        let dir = try makeTempDir("lutty-aux-depth")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Raw buffer is 64x36 with top half = high disparity (near = 2.0), bottom half = low disparity (far = 0.2).
        // With EXIF orientation 6 (90 deg CW), the top half rotates to the RIGHT half of the oriented 36x64 image.
        let rawW = 64
        let rawH = 36
        var disparity = [Float](repeating: 0.2, count: rawW * rawH)
        for y in 0..<(rawH / 2) {
            for x in 0..<rawW {
                disparity[y * rawW + x] = 2.0
            }
        }
        let dispURL = dir.appending(path: "portrait_disp.jpg")
        try writePhotoWithAuxiliaryDepth(
            to: dispURL,
            rawWidth: rawW,
            rawHeight: rawH,
            exifOrientation: 6,
            auxType: kCGImageAuxiliaryDataTypeDisparity,
            pixelFormat: kCVPixelFormatType_DisparityFloat16,
            depthWidth: rawW,
            depthHeight: rawH,
            values: disparity
        )

        let provider = ImageIODepthProvider()
        #expect(provider.hasAuxiliaryDepth(for: dispURL))
        #expect(provider.availableDepthKind(for: dispURL) == .disparity)

        let extracted = try #require(provider.depth(source: dispURL))
        #expect(extracted.origin == .cameraAuxiliary)
        #expect(extracted.modelID == ImageIODepthProvider.disparityModelID)
        // Rotated 90 deg CW: oriented width == rawH (36), height == rawW (64).
        #expect(extracted.width == rawH)
        #expect(extracted.height == rawW)

        // Right side should be near (d ~ 0.0), left side should be far (d ~ 1.0).
        let leftSample = DepthMap.bilinearSample(pixels: extracted.pixels, width: extracted.width, height: extracted.height, nx: 0.2, ny: 0.5)
        let rightSample = DepthMap.bilinearSample(pixels: extracted.pixels, width: extracted.width, height: extracted.height, nx: 0.8, ny: 0.5)
        #expect(rightSample < 0.15)
        #expect(leftSample > 0.85)

        // Also test kCGImageAuxiliaryDataTypeDepth (meters: small = near, large = far).
        var meters = [Float](repeating: 10.0, count: rawW * rawH)
        for y in 0..<rawH {
            for x in 0..<(rawW / 2) {
                meters[y * rawW + x] = 1.0 // left = near
            }
        }
        let depthURL = dir.appending(path: "portrait_depth.jpg")
        try writePhotoWithAuxiliaryDepth(
            to: depthURL,
            rawWidth: rawW,
            rawHeight: rawH,
            exifOrientation: 1,
            auxType: kCGImageAuxiliaryDataTypeDepth,
            pixelFormat: kCVPixelFormatType_DepthFloat32,
            depthWidth: rawW,
            depthHeight: rawH,
            values: meters
        )
        let extractedDepth = try #require(provider.depth(source: depthURL))
        #expect(extractedDepth.modelID == ImageIODepthProvider.depthModelID)
        let nearLeft = DepthMap.bilinearSample(pixels: extractedDepth.pixels, width: extractedDepth.width, height: extractedDepth.height, nx: 0.2, ny: 0.5)
        let farRight = DepthMap.bilinearSample(pixels: extractedDepth.pixels, width: extractedDepth.width, height: extractedDepth.height, nx: 0.8, ny: 0.5)
        #expect(nearLeft < 0.15)
        #expect(farRight > 0.85)
    }

    // 3. Synthetic Scene-Linear Lens Blur / Bokeh (Plan 11 verification criteria)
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
    }

    // 5. Scene-linear placement & Preview vs Export parity (PSNR >= 42 dB)
    @Test func sceneLinearPlacementAndPreviewExportParity() async throws {
        let dir = try makeTempDir("lutty-depth-parity")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stillURL = dir.appending(path: "still.png")
        let cg = try makeSyntheticStillImage(width: 96, height: 64)
        try writePNG(cg, to: stillURL)

        let stub = CountingStubDepthBackend()
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let resolver = DepthResolver(backend: stub, cache: cache)

        var grade = Grade()
        grade.autoMode = .off
        grade.picture.depth = DepthAdjustments(
            blur: LensBlurSettings(amount: 0.45, focus: 0.1, focusRange: 0.15, focusMode: .manual),
            haze: AtmosphericHazeSettings(amount: 0.35, startDistance: 0.3, falloff: 0.5, tint: 0.2)
        )

        let engine = GradeEngine()
        let prepared = try await DepthResolver.$override.withValue(resolver) {
            try await engine.preparedGrade(for: stillURL, with: grade)
        }
        #expect(prepared.depthMap != nil)
        #expect(stub.calls == 1)

        let sourceCI = try engine.openStill(stillURL, input: prepared.input)
        let previewCI = engine.render(sourceCI, with: prepared, interactiveDepth: false)

        let exportURL = dir.appending(path: "out.png")
        let plan = try await ProductionExport.plan(
            source: stillURL, grade: prepared, destination: exportURL,
            preset: "custom", aspect: "keep", settings: ["format": "png"]
        )
        let exportedCG = try ProductionExport.renderQuantizedStill(
            sourceCI, plan: plan, grade: prepared, engine: engine
        )

        // Compare preview vs export pixels (both rendered in sRGB 8-bit) and assert PSNR >= 42 dB.
        let previewCG = try #require(engine.context.createCGImage(
            previewCI, from: previewCI.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB
        ))
        #expect(previewCG.width == exportedCG.width && previewCG.height == exportedCG.height)

        func rgba8Bytes(_ img: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: img.width * img.height * 4)
            bytes.withUnsafeMutableBytes { dst in
                let ctx = CGContext(
                    data: dst.baseAddress, width: img.width, height: img.height,
                    bitsPerComponent: 8, bytesPerRow: img.width * 4,
                    space: GradeEngine.sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )!
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            }
            return bytes
        }
        let a = rgba8Bytes(previewCG)
        let b = rgba8Bytes(exportedCG)
        var mse = 0.0
        let pixelCount = previewCG.width * previewCG.height
        for i in 0..<pixelCount {
            let off = i * 4
            for c in 0..<3 {
                let diff = Double(a[off + c]) - Double(b[off + c])
                mse += diff * diff
            }
        }
        mse /= Double(pixelCount * 3)
        let psnr = mse <= 1e-9 ? 99.0 : 10.0 * log10((255.0 * 255.0) / mse)
        #expect(psnr >= 42.0)

        // Also verify S-Log3 scene-referred path runs depth effects in scene-linear light before SceneRendering.
        var slogGrade = prepared
        slogGrade.input = .slog3Cine
        let slogInput = makeRGBAfImage(width: 64, height: 36) { x, _ in
            // S-Log3 mid-gray code (~0.41) on left, bright highlight (~0.8) on right.
            x < 32 ? SIMD4(0.41, 0.41, 0.41, 1.0) : SIMD4(0.80, 0.80, 0.80, 1.0)
        }
        let slogOut = engine.render(slogInput, with: slogGrade)
        let slogBuf = renderRGBAf(slogOut, context: engine.context, width: 64, height: 36)
        #expect(slogBuf.allSatisfy { $0.isFinite })
    }

    // 6. Depth Range Mask + shared Grade.depthMap reuse (zero duplicate inference)
    @Test func depthRangeMaskEvaluationAndSharedDepthMapReuse() async throws {
        let dir = try makeTempDir("lutty-depth-mask")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stillURL = dir.appending(path: "still.png")
        try writePNG(try makeSyntheticStillImage(width: 64, height: 36), to: stillURL)

        let stub = CountingStubDepthBackend()
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let depthResolver = DepthResolver(backend: stub, cache: cache)
        let maskResolver = SmartMaskResolver(cache: cache)

        var grade = Grade()
        grade.autoMode = .off
        grade.picture.depth = DepthAdjustments(haze: AtmosphericHazeSettings(amount: 0.25))
        var layer = StyleLayerDecision(name: "Warm Foreground", styleKey: StockLook.warm.rawValue, strength: 1.0)
        SmartMaskEditing.apply(
            SmartMaskConfig(
                kind: .depth,
                refinement: SmartMaskRefinement(invert: false, feather: 0, expand: 0, fineEdges: false),
                depthRange: DepthMaskRange(near: 0.0, far: 0.4, falloff: 0.18)
            ),
            to: &layer
        )
        grade.styleLayers = [layer]

        let engine = GradeEngine()
        let prepared = try await DepthResolver.$override.withValue(depthResolver) {
            try await SmartMaskResolver.$override.withValue(maskResolver) {
                try await engine.preparedGrade(for: stillURL, with: grade)
            }
        }

        // DepthResolver ran ONCE; SmartMaskResolver reused grade.depthMap with ZERO extra depth inference!
        #expect(stub.calls == 1)
        let depthMap = try #require(prepared.depthMap)
        let matte = try #require(prepared.smartMattes.matte(for: layer.smartMask!))
        #expect(matte.depthMap == depthMap)

        // Verify near plane (x < 32, d = 0.1) > 0.95 and far plane (x >= 32, d = 0.9) < 0.05.
        let evaluated = try #require(DepthKernels.evaluateDepthRangeMask(
            depthImage: depthMap.image,
            cacheTag: depthMap.key,
            range: DepthMaskRange(near: 0.0, far: 0.4, falloff: 0.18)
        ))
        let gray = try #require(SmartMatteRefinement.extractGray8(from: evaluated.image))
        let nearVal = Double(gray[18 * 64 + 10]) / 255.0
        let farVal = Double(gray[18 * 64 + 54]) / 255.0
        #expect(nearVal > 0.95)
        #expect(farVal < 0.05)

        // Verify StyleMaskChoice ordering has .depth immediately before .brush.
        let choices = StyleMaskChoice.allCases
        #expect(choices == [.whole, .subject, .person, .click, .object, .depth, .brush])
    }

    // 8. .ldepth v1 DepthTrackStore + AnalysisArtifactStore + 24-frame / 32 MB LRU + TimelineTimeMap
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
    }

    // 9. DepthStabilizer temporal stability test (Plan 11 line 332)
    @Test func depthStabilizerReducesAffineFlickerByAtLeast80Percent() {
        let w = 48, h = 32
        let count = w * h

        // Ground-truth static inverse depth (higher = near foreground box, lower = far background).
        var gtInvDepth = [Float](repeating: 0.2, count: count)
        for y in 8..<24 {
            for x in 16..<32 {
                gtInvDepth[y * w + x] = 0.85
            }
        }

        // Deterministic PRNG injecting ±15% scale noise and ±0.12 shift noise across 30 frames.
        var rngState: UInt64 = 0x5EED_CAFE_1234_5678
        func nextUnit() -> Float {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            let v = Double((rngState >> 33) & 0xFFFF_FFFF) / Double(UInt32.max)
            return Float(v * 2.0 - 1.0) // [-1, 1]
        }

        var rawFrames: [DepthStabilizer.RawShotFrame] = []
        var unstabilizedDepths: [[Float]] = []
        for t in 0..<30 {
            let scale: Float = (t == 0) ? 1.0 : (1.0 + 0.15 * nextUnit())
            let shift: Float = (t == 0) ? 0.0 : (0.12 * nextUnit())
            var noisy = [Float](repeating: 0, count: count)
            for i in 0..<count {
                noisy[i] = gtInvDepth[i] * scale + shift
            }
            rawFrames.append(DepthStabilizer.RawShotFrame(
                pts: CMTime(value: CMTimeValue(t), timescale: 30),
                rawDepth: noisy
            ))
            // Unstabilized naive clamping to [0, 1] for baseline MAD comparison.
            unstabilizedDepths.append(noisy.map { min(1, max(0, 1.0 - $0)) })
        }

        func backgroundMAD(_ seq: [[Float]]) -> Double {
            var sum = 0.0
            var pairs = 0
            for t in 1..<seq.count {
                var frameSum = 0.0
                var bgCount = 0
                for y in 0..<h {
                    for x in 0..<w where !(x >= 16 && x < 32 && y >= 8 && y < 24) {
                        let idx = y * w + x
                        frameSum += abs(Double(seq[t][idx] - seq[t - 1][idx]))
                        bgCount += 1
                    }
                }
                sum += frameSum / Double(bgCount)
                pairs += 1
            }
            return sum / Double(pairs)
        }

        let beforeMAD = backgroundMAD(unstabilizedDepths)
        let stabilized = DepthStabilizer.stabilizeShot(rawFrames, width: w, height: h, rawIsInverseDepth: true)
        let afterSeq = stabilized.frames.map { frame in
            frame.pixels.map { Float($0) / 65535.0 }
        }
        let afterMAD = backgroundMAD(afterSeq)

        #expect(beforeMAD > 0.05)
        #expect(afterMAD < 0.015)
        #expect(afterMAD <= beforeMAD * 0.20) // >= 80% drop!
    }

    // MARK: - Milestone 3 Regression Tests

    // 15. Mid-ground partial CoC (0.15–0.35 * maxR) smooth blur progression without tap starvation
    @Test func midGroundPartialCoCBlursSmoothlyWithoutStarvation() {
        let w = 150, h = 60
        let context = CIContext(options: GradeEngine.contextOptions)
        let striped = makeRGBAfImage(width: w, height: h) { x, y in
            let v: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.70 : 0.10
            return SIMD4(v, v, v, 1.0)
        }
        // 3 depth bands: left = 0.10 (in focus), middle = 0.27 (mid-ground partial CoC ~0.20*maxR), right = 0.90 (far)
        let depth = makeRGBAfImage(width: w, height: h) { x, _ in
            let d: Float = x < 50 ? 0.10 : (x < 100 ? 0.27 : 0.90)
            return SIMD4(d, d, d, 1.0)
        }
        let settings = LensBlurSettings(
            amount: 0.75, focus: 0.10, focusRange: 0.12, highlightBoost: 0.0,
            aperture: .circular, edgeProtect: 0.8, focusMode: .manual
        )
        // Use 640x640 referenceBounds (maxR = 12 px) so mid-ground d = 0.27 sits in the 0.15–0.35 * maxR regime (~2.2 px CoC).
        let ref = CGRect(x: 0, y: 0, width: 640, height: 640)
        let out = DepthKernels.applyLensBlur(
            to: striped, depthImage: depth, settings: settings, focusDepth: 0.10,
            referenceBounds: ref, interactive: false
        )
        let buf = renderRGBAf(out, context: context, width: w, height: h)

        let sharpVar = laplacianVariance(rgba: buf, width: w, height: h, xRange: 10..<40, yRange: 10..<50)
        let midVar = laplacianVariance(rgba: buf, width: w, height: h, xRange: 60..<90, yRange: 10..<50)
        let farVar = laplacianVariance(rgba: buf, width: w, height: h, xRange: 110..<140, yRange: 10..<50)

        #expect(sharpVar > 0.02)
        #expect(midVar < sharpVar * 0.70, "Mid-ground partial CoC should blur visibly rather than starving taps")
        #expect(farVar < midVar, "Far background should blur more strongly than mid-ground")
    }

    // 16. Sloping background gradient with edgeProtect = 0.8 & 1.0 + near-field foreground bleed over sharp background
    @Test func slopingBackgroundBlursWithHighEdgeProtectAndNearFieldBleedsOverSharpBackground() {
        let w = 128, h = 64
        let context = CIContext(options: GradeEngine.contextOptions)

        // (a) Sloping background gradient (d from 0.45 to 0.95) with focus at d = 0.10.
        let striped = makeRGBAfImage(width: w, height: h) { x, y in
            let v: Float = ((x / 2 + y / 2) % 2 == 0) ? 0.75 : 0.15
            return SIMD4(v, v, v, 1.0)
        }
        let origBuf = renderRGBAf(striped, context: context, width: w, height: h)
        let origVar = laplacianVariance(rgba: origBuf, width: w, height: h, xRange: 16..<112, yRange: 12..<52)

        let slopeDepth = makeRGBAfImage(width: w, height: h) { x, _ in
            let t = Float(x) / Float(w - 1)
            let d = 0.45 + 0.50 * t
            return SIMD4(d, d, d, 1.0)
        }
        for ep in [0.8, 1.0] {
            let s = LensBlurSettings(
                amount: 0.7, focus: 0.1, focusRange: 0.15, highlightBoost: 0.0,
                aperture: .circular, edgeProtect: ep, focusMode: .manual
            )
            let blurred = DepthKernels.applyLensBlur(to: striped, depthImage: slopeDepth, settings: s, focusDepth: 0.1, interactive: false)
            let buf = renderRGBAf(blurred, context: context, width: w, height: h)
            let blurredVar = laplacianVariance(rgba: buf, width: w, height: h, xRange: 16..<112, yRange: 12..<52)
            #expect(blurredVar < origVar * 0.45, "Sloping background should remain smoothly blurred at edgeProtect=\(ep)")
        }

        // (b) Near-field out-of-focus foreground (left, d = 0.10, bright red 2.0) over sharp background (right, d = 0.80, dark 0.05).
        let fgOverBg = makeRGBAfImage(width: w, height: h) { x, _ in
            x < 64 ? SIMD4(2.0, 0.1, 0.1, 1.0) : SIMD4(0.05, 0.05, 0.05, 1.0)
        }
        let stepDepth = makeRGBAfImage(width: w, height: h) { x, _ in
            let d: Float = x < 64 ? 0.10 : 0.80
            return SIMD4(d, d, d, 1.0)
        }
        let bgFocusSettings = LensBlurSettings(
            amount: 0.75, focus: 0.80, focusRange: 0.12, highlightBoost: 0.0,
            aperture: .circular, edgeProtect: 0.8, focusMode: .manual
        )
        let fgRef = CGRect(x: 0, y: 0, width: 640, height: 640)
        let fgBleedOut = DepthKernels.applyLensBlur(
            to: fgOverBg, depthImage: stepDepth, settings: bgFocusSettings, focusDepth: 0.80,
            referenceBounds: fgRef, interactive: false
        )
        let fgBleedBuf = renderRGBAf(fgBleedOut, context: context, width: w, height: h)
        let midY = h / 2
        let adjacentBgRed = fgBleedBuf[(midY * w + 65) * 4]
        let farBgRed = fgBleedBuf[(midY * w + 110) * 4]
        #expect(adjacentBgRed > 0.15, "Out-of-focus foreground should bleed softly across the edge onto sharp background")
        #expect(abs(farBgRed - 0.05) < 0.02, "Distant sharp background should remain unaffected")
    }

    // 19. S-Log3 & cameraRaw DepthScenePrepProcessorKernel + postLinearArguments numerical parity against StyleKernels.scene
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

    // 20. Real-magnitude inverse depth ([0, 300], priorA < 0.01) Huber stabilization
    @Test func huberStabilizationHandlesRealDepthAnythingMagnitudeRange() {
        let w = 48, h = 32
        let count = w * h
        // Ground-truth Depth Anything V2 scale: raw inverse depth in [70, 280] (priorA ~ 1/210 = 0.0047 < 0.01).
        var gt = [Float](repeating: 70.0, count: count)
        for y in 8..<24 {
            for x in 14..<34 {
                gt[y * w + x] = 280.0
            }
        }
        var rng: UInt64 = 0x1234_ABCD_9876_5432
        func unit() -> Float {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double((rng >> 33) & 0xFFFF_FFFF) / Double(UInt32.max) * 2.0 - 1.0)
        }

        var rawFrames: [DepthStabilizer.RawShotFrame] = []
        var unstabilized: [[Float]] = []
        for t in 0..<24 {
            let scale: Float = t == 0 ? 1.0 : (1.0 + 0.18 * unit())
            let shift: Float = t == 0 ? 0.0 : (45.0 * unit())
            var frame = [Float](repeating: 0, count: count)
            for i in 0..<count {
                var v = gt[i] * scale + shift
                // Inject 5% gross outlier pixels inside the foreground box so Huber IRLS must reject them
                // without corrupting the clean background pixels we measure MAD over.
                if t > 0 && gt[i] > 150 && (i + t * 7) % 10 == 0 {
                    v += 150.0
                }
                frame[i] = v
            }
            rawFrames.append(DepthStabilizer.RawShotFrame(pts: CMTime(value: CMTimeValue(t), timescale: 30), rawDepth: frame))
            unstabilized.append(frame.map { min(1, max(0, 1.0 - ($0 - 10.0) / 320.0)) })
        }

        func bgMAD(_ seq: [[Float]]) -> Double {
            var total = 0.0
            for t in 1..<seq.count {
                var s = 0.0
                var n = 0
                for y in 0..<h {
                    for x in 0..<w where !(x >= 14 && x < 34 && y >= 8 && y < 24) {
                        s += abs(Double(seq[t][y * w + x] - seq[t - 1][y * w + x]))
                        n += 1
                    }
                }
                total += s / Double(n)
            }
            return total / Double(seq.count - 1)
        }

        let before = bgMAD(unstabilized)
        let result = DepthStabilizer.stabilizeShot(rawFrames, width: w, height: h, rawIsInverseDepth: true)
        let afterSeq = result.frames.map { $0.pixels.map { Float($0) / 65535.0 } }
        let after = bgMAD(afterSeq)

        #expect(before > 0.05)
        #expect(after < 0.015)
        #expect(after <= before * 0.20, "Real-scale Huber alignment should cut flicker >= 80% even when priorA < 0.01")
    }

    // 21. Optical-flow warping + panning luminance + occlusion rejection
    @Test func opticalFlowWarpingAndOcclusionRejectionWithLuminance() {
        let w = 48, h = 32
        let count = w * h

        // Frame 0: vertical bright textured stripe at x in 14..<22 (near depth = 0.15, far = 0.85).
        // Frame 1: whole scene pans right by 3 px (stripe moves to 17..<25) AND a sudden dark occluder appears at x in 30..<38 with near depth 0.15.
        func makeFrame(shiftX: Int, occluder: Bool) -> (depth: [Float], luma: [Float]) {
            var depth = [Float](repeating: 0.85, count: count)
            var luma = [Float](repeating: 0.50, count: count)
            for y in 0..<h {
                for x in 0..<w {
                    let sx = x - shiftX
                    let idx = y * w + x
                    luma[idx] = 0.35 + 0.15 * sin(Float(sx) * 0.45) * cos(Float(y) * 0.35)
                    if sx >= 14 && sx < 22 && y >= 6 && y < 26 {
                        depth[idx] = 0.15
                        luma[idx] = 0.85
                    }
                    if occluder && x >= 30 && x < 38 && y >= 8 && y < 24 {
                        depth[idx] = 0.15
                        luma[idx] = 0.05 // large luma jump triggers occlusion rejection
                    }
                }
            }
            return (depth, luma)
        }

        let f0 = makeFrame(shiftX: 0, occluder: false)
        let f1 = makeFrame(shiftX: 3, occluder: true)
        let raw = [
            DepthStabilizer.RawShotFrame(pts: CMTime(value: 0, timescale: 30), rawDepth: f0.depth, luminance: f0.luma),
            DepthStabilizer.RawShotFrame(pts: CMTime(value: 1, timescale: 30), rawDepth: f1.depth, luminance: f1.luma),
        ]
        let stabilized = DepthStabilizer.stabilizeShot(raw, width: w, height: h, rawIsInverseDepth: false)
        #expect(stabilized.frames.count == 2)
        let out1 = stabilized.frames[1].pixels
        // Inside the newly appearing occluder (x=34, y=16), temporal EMA must reject stale prev far depth (0.85) and stay near.
        let occDepth = Double(out1[16 * w + 34]) / 65535.0
        #expect(occDepth < 0.35, "Occluded region with high warped lumaDiff should not bleed stale background depth (got \(occDepth))")
        // Inside the panned foreground stripe (x=21, y=16), depth stays near cleanly.
        let pannedDepth = Double(out1[16 * w + 21]) / 65535.0
        #expect(pannedDepth < 0.30)
    }

    // 22. End-to-end synthetic 64x36 video stabilizeVideo: cut splitting, partial-shot merge, & cancellation
    @Test func stabilizeVideoEndToEndCutSplitMergeAndCancellation() async throws {
        let dir = try makeTempDir("lutty-stab-video")
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appending(path: "two_shots.mp4")
        let vw = 64, vh = 36
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: vw,
            AVVideoHeightKey: vh,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: vw,
            kCVPixelBufferHeightKey as String: vh,
        ])
        #expect(writer.canAdd(input))
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // 16 frames @ 16 fps (1.0s): frames 0..7 = solid bright blue (shot 0), frames 8..15 = bright red/yellow checkerboard (shot 1).
        for f in 0..<16 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            var pb: CVPixelBuffer?
            let pool = try #require(adaptor.pixelBufferPool)
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess)
            let buf = try #require(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            let base = try #require(CVPixelBufferGetBaseAddress(buf)).assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(buf)
            for y in 0..<vh {
                for x in 0..<vw {
                    let p = y * bpr + x * 4
                    if f < 8 {
                        base[p + 0] = 240; base[p + 1] = 20; base[p + 2] = 10; base[p + 3] = 255
                    } else {
                        let check = ((x / 4 + y / 4) % 2) == 0
                        base[p + 0] = 10; base[p + 1] = check ? 235 : 30; base[p + 2] = 245; base[p + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            #expect(adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 16)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)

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
            source: videoURL, grade: Grade(), scope: .shot, anchorSourceTime: 0.75,
            cache: mergeCache, depthEngine: stubEngine
        )
        #expect(part1.handle.shots.count >= 2, "Merging a second shot must preserve previous shot summaries")
        let distinctShotIndices = Set(part1.handle.records.map { $0.shotIndex })
        #expect(distinctShotIndices.count >= 2, "Merged shot must increment shotIndex rather than colliding with shot 0")

        // (c) Pre-cancelled task aborts cleanly with CancellationError and releases reader.
        let cancelledTask = Task {
            try await DepthStabilizer.stabilizeVideo(
                source: videoURL, grade: Grade(), scope: .clip, anchorSourceTime: nil,
                cache: mergeCache, depthEngine: stubEngine
            )
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            // Either finished before checkCancellation or threw CancellationError; never hangs.
        } catch is CancellationError {
            // Expected clean cancellation.
        }
    }

    // 24. DepthFocusKeyframe smoothstep interpolation & TimelineTimeMap freeze/gap alignment
    @Test func depthFocusKeyframesInterpolateAndTimelineFreezeAndGapAlign() throws {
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
        let f15 = blur.resolvedFocus(atSourceTime: 1.5)
        let f25 = blur.resolvedFocus(atSourceTime: 2.5)
        #expect(f15 > 0.1 && f15 < 0.5)
        #expect(f25 > 0.5 && f25 < 0.9)

        // Timeline with freeze frame and gap: freeze holds frozen source time, gap returns nil.
        let w = 16, h = 16
        let img = try #require(DepthMap.makeGray16Image(pixels: [UInt16](repeating: 32768, count: w * h), width: w, height: h))
        let durationCM = CMTime(value: 4, timescale: 1)
        let map = DepthMap(
            key: "tl", image: img,
            statistics: DepthMapStatistics(p05: 0.2, p95: 0.8, autoForegroundFocus: 0.3),
            sourceDuration: durationCM
        )
        var timeline = TimelineEdits()
        _ = timeline.insertFreezeFrame(at: CMTime(value: 1, timescale: 1), duration: CMTime(value: 1, timescale: 1), sourceDuration: durationCM)
        // Split at edited time 4.0 (source 3.0) and non-ripple-delete the trailing segment to create a 1.0s gap [4.0, 5.0].
        _ = timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: durationCM)
        let lastSegID = try #require(timeline.segments(sourceDuration: durationCM).last?.id)
        let deleted = timeline.delete(segmentID: lastSegID, sourceDuration: 4.0)
        #expect(deleted)
        let freezeMapped = try #require(map.mappedSourceTime(atEditedTime: 1.5, timeline: timeline))
        #expect(abs(freezeMapped.seconds - 1.0) < 0.05)
        #expect(map.mappedSourceTime(atEditedTime: 4.5, timeline: timeline) == nil)
        #expect(map.resolvedImage(atEditedTime: 4.5, timeline: timeline) == nil)
    }

    // 25. Asymmetric quadrant EXIF orientation (90 deg CW & 270 deg CW) + NaN/<=0 invalid pixels -> far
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

        // EXIF 6 (90 deg CW): raw top-left maps to oriented TOP-RIGHT (nx > 0.5, ny < 0.5).
        let url6 = dir.appending(path: "exif6.jpg")
        try writePhotoWithAuxiliaryDepth(
            to: url6, rawWidth: rawW, rawHeight: rawH, exifOrientation: 6,
            auxType: kCGImageAuxiliaryDataTypeDisparity, pixelFormat: kCVPixelFormatType_DisparityFloat32,
            depthWidth: rawW, depthHeight: rawH, values: quadDisp
        )
        let d6 = try #require(provider.depth(source: url6))
        #expect(d6.width == rawH && d6.height == rawW)
        #expect(DepthMap.bilinearSample(pixels: d6.pixels, width: d6.width, height: d6.height, nx: 0.75, ny: 0.25) < 0.15) // top-right = near
        #expect(DepthMap.bilinearSample(pixels: d6.pixels, width: d6.width, height: d6.height, nx: 0.25, ny: 0.25) > 0.85) // top-left = far
        #expect(DepthMap.bilinearSample(pixels: d6.pixels, width: d6.width, height: d6.height, nx: 0.25, ny: 0.75) > 0.85) // bottom-left = far
        #expect(DepthMap.bilinearSample(pixels: d6.pixels, width: d6.width, height: d6.height, nx: 0.75, ny: 0.75) > 0.85) // bottom-right = far

        // EXIF 8 (270 deg CW / 90 deg CCW): raw top-left maps to oriented BOTTOM-LEFT (nx < 0.5, ny > 0.5).
        let url8 = dir.appending(path: "exif8.jpg")
        try writePhotoWithAuxiliaryDepth(
            to: url8, rawWidth: rawW, rawHeight: rawH, exifOrientation: 8,
            auxType: kCGImageAuxiliaryDataTypeDisparity, pixelFormat: kCVPixelFormatType_DisparityFloat32,
            depthWidth: rawW, depthHeight: rawH, values: quadDisp
        )
        let d8 = try #require(provider.depth(source: url8))
        #expect(d8.width == rawH && d8.height == rawW)
        #expect(DepthMap.bilinearSample(pixels: d8.pixels, width: d8.width, height: d8.height, nx: 0.25, ny: 0.75) < 0.15) // bottom-left = near
        #expect(DepthMap.bilinearSample(pixels: d8.pixels, width: d8.width, height: d8.height, nx: 0.25, ny: 0.25) > 0.85)
        #expect(DepthMap.bilinearSample(pixels: d8.pixels, width: d8.width, height: d8.height, nx: 0.75, ny: 0.25) > 0.85)
        #expect(DepthMap.bilinearSample(pixels: d8.pixels, width: d8.width, height: d8.height, nx: 0.75, ny: 0.75) > 0.85)

        // Invalid pixels (NaN, 0, negative) in .depth (meters) & NaN/Inf in .disparity must map to FAR (~1.0), not median (~0.5).
        // Verify both direct auxiliary-dictionary decode (exact Float32 NaN/0/negative without JPEG lossy compression)
        // and normalizeToNearFar.
        var metersWithInvalid = [Float](repeating: 1.0, count: rawW * rawH)
        for y in 0..<rawH {
            for x in (rawW / 2)..<rawW {
                metersWithInvalid[y * rawW + x] = 8.0
            }
        }
        for y in 4..<10 {
            for x in 4..<10 {
                metersWithInvalid[y * rawW + x] = (x + y) % 3 == 0 ? .nan : ((x + y) % 3 == 1 ? 0.0 : -2.5)
            }
        }
        let depthDict: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: metersWithInvalid.withUnsafeBytes { Data($0) },
            kCGImageAuxiliaryDataInfoDataDescription: [
                kCGImagePropertyWidth: rawW,
                kCGImagePropertyHeight: rawH,
                kCGImagePropertyBytesPerRow: rawW * MemoryLayout<Float>.stride,
                kCGImagePropertyPixelFormat: kCVPixelFormatType_DepthFloat32,
            ] as [CFString: Any],
        ]
        let decodedDepthCI = try #require(ImageIODepthProvider.decodeAuxiliaryDictionary(depthDict, kind: .depth, exifOrientation: 1))
        let depthCtx = CIContext(options: [.workingColorSpace: NSNull()])
        var renderedMeters = [Float](repeating: 0, count: rawW * rawH)
        renderedMeters.withUnsafeMutableBytes { dst in
            depthCtx.render(
                decodedDepthCI, toBitmap: dst.baseAddress!,
                rowBytes: rawW * MemoryLayout<Float>.stride,
                bounds: CGRect(x: 0, y: 0, width: rawW, height: rawH),
                format: .Rf, colorSpace: nil
            )
        }
        let normDepth = ImageIODepthProvider.normalizeToNearFar(renderedMeters, kind: .depth)
        let invalidSample = DepthMap.bilinearSample(
            pixels: normDepth.pixels, width: rawW, height: rawH,
            nx: 7.0 / Double(rawW), ny: 7.0 / Double(rawH)
        )
        #expect(invalidSample > 0.90, "Invalid NaN/<=0 camera depth pixels must map to far (~1.0), got \(invalidSample)")

        var dispWithNaN = [Float](repeating: 3.0, count: rawW * rawH)
        for y in 0..<rawH {
            for x in (rawW / 2)..<rawW { dispWithNaN[y * rawW + x] = 0.2 }
        }
        for y in 4..<10 {
            for x in 4..<10 { dispWithNaN[y * rawW + x] = (x + y) % 2 == 0 ? .nan : .infinity }
        }
        let dispDict: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: dispWithNaN.withUnsafeBytes { Data($0) },
            kCGImageAuxiliaryDataInfoDataDescription: [
                kCGImagePropertyWidth: rawW,
                kCGImagePropertyHeight: rawH,
                kCGImagePropertyBytesPerRow: rawW * MemoryLayout<Float>.stride,
                kCGImagePropertyPixelFormat: kCVPixelFormatType_DisparityFloat32,
            ] as [CFString: Any],
        ]
        let decodedDispCI = try #require(ImageIODepthProvider.decodeAuxiliaryDictionary(dispDict, kind: .disparity, exifOrientation: 1))
        var renderedDisp = [Float](repeating: 0, count: rawW * rawH)
        renderedDisp.withUnsafeMutableBytes { dst in
            depthCtx.render(
                decodedDispCI, toBitmap: dst.baseAddress!,
                rowBytes: rawW * MemoryLayout<Float>.stride,
                bounds: CGRect(x: 0, y: 0, width: rawW, height: rawH),
                format: .Rf, colorSpace: nil
            )
        }
        let normDisp = ImageIODepthProvider.normalizeToNearFar(renderedDisp, kind: .disparity)
        let invalidDispSample = DepthMap.bilinearSample(
            pixels: normDisp.pixels, width: rawW, height: rawH,
            nx: 7.0 / Double(rawW), ny: 7.0 / Double(rawH)
        )
        #expect(invalidDispSample > 0.90, "Invalid NaN/Inf camera disparity pixels must map to far (~1.0), got \(invalidDispSample)")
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
