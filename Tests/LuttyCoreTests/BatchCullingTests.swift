import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Vision
import simd
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)), .fastTest)
struct BatchCullingTests {
    // MARK: - Synthetic Image Fixture Helpers

    private struct TempWorkspace {
        let directory: URL
        let cache: AnalysisCache

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-cull-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            cache = AnalysisCache(directory: directory.appendingPathComponent("cache", isDirectory: true))
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let ciContext = CIContext(options: [.workingColorSpace: sRGB])

    /// Draws a crisp 256×256 synthetic textured scene (midtone contrast, fine lines, checkerboard details).
    private static func makeTexturedCGImage(width: Int = 256, height: Int = 256, brightnessShift: CGFloat = 0) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        func clamped(_ v: CGFloat) -> CGFloat { min(1, max(0, v + brightnessShift)) }

        // Midtone background gradient
        ctx.setFillColor(red: clamped(0.42), green: clamped(0.46), blue: clamped(0.50), alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // High-frequency crisp tile texture across the frame
        let cell = 8
        for row in 0..<(height / cell) {
            for col in 0..<(width / cell) {
                let isLight = ((row + col) % 2 == 0)
                let base: CGFloat = isLight ? 0.74 : 0.24
                let tint: CGFloat = CGFloat((row * 7 + col * 13) % 10) * 0.015
                ctx.setFillColor(
                    red: clamped(base + tint),
                    green: clamped(base),
                    blue: clamped(base - tint * 0.5),
                    alpha: 1
                )
                ctx.fill(CGRect(x: col * cell, y: row * cell, width: cell, height: cell))
            }
        }

        // Crisp high-contrast geometric lines
        ctx.setStrokeColor(red: clamped(0.92), green: clamped(0.90), blue: clamped(0.86), alpha: 1)
        ctx.setLineWidth(1.5)
        for offset in stride(from: 16, to: width, by: 24) {
            ctx.move(to: CGPoint(x: offset, y: 8))
            ctx.addLine(to: CGPoint(x: offset, y: height - 8))
            ctx.strokePath()
        }
        return ctx.makeImage()!
    }

    private static func makeBlurredCGImage(from source: CGImage, radius: Double = 6.0) -> CGImage {
        let input = CIImage(cgImage: source)
        let blurred = input
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: input.extent)
        return ciContext.createCGImage(blurred, from: input.extent, format: .RGBA8, colorSpace: sRGB)!
    }

    private static func makeExposureShiftedCGImage(from source: CGImage, ev: Double) -> CGImage {
        let input = CIImage(cgImage: source)
        let shifted = input
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev])
            .cropped(to: input.extent)
        return ciContext.createCGImage(shifted, from: input.extent, format: .RGBA8, colorSpace: sRGB)!
    }

    private static func writeJPEG(_ image: CGImage, to url: URL, quality: CGFloat = 0.92) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to create JPEG destination.")
        }
        let props = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, props)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Failed to finalize JPEG.")
        }
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to create PNG destination.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Failed to finalize PNG.")
        }
    }

    /// Deterministic Gaussian noise injector (Box-Muller over SplitMix64) adding i.i.d. `N(0, sigma^2)` in 0...255 sRGB.
    private static func makeNoisyCGImage(from source: CGImage, sigma: Double, seed: UInt64 = 0x51A7_C0DE) -> CGImage {
        let width = source.width
        let height = source.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress!,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: sRGB,
                bitmapInfo: bitmapInfo
            )!
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var state = seed
        func nextUniform() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(1 << 53)
        }
        func nextGaussian() -> Double {
            let u1 = max(1e-12, nextUniform())
            let u2 = nextUniform()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
        }

        let pixelCount = width * height
        for p in 0..<pixelCount {
            let base = p * 4
            let n = nextGaussian() * sigma
            for c in 1...3 {
                let v = Double(bytes[base + c]) + n
                bytes[base + c] = UInt8(max(0, min(255, Int(v.rounded()))))
            }
        }

        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    /// Draws a shallow-DOF synthetic scene: smooth bokeh surround with a sharp center target covering ~12% of area.
    private static func makeShallowDOFCGImage(width: Int = 256, height: Int = 256) -> CGImage {
        let base = makeTexturedCGImage(width: width, height: height)
        let bokeh = makeBlurredCGImage(from: base, radius: 14.0)

        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(bokeh, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 12% of frame area -> side = sqrt(0.12) ≈ 0.3464 of width/height.
        let targetW = Int((Double(width) * sqrt(0.12)).rounded())
        let targetH = Int((Double(height) * sqrt(0.12)).rounded())
        let x0 = (width - targetW) / 2
        let y0 = (height - targetH) / 2
        let targetRect = CGRect(x: x0, y: y0, width: targetW, height: targetH)
        ctx.saveGState()
        ctx.clip(to: targetRect)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    /// Draws a 4K slanted-edge + fine center target for 1:1 native-ROI vs 1024 px downscale testing.
    private static func make4KSlantedEdgeTarget(width: Int = 3840, height: Int = 2160) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.22, green: 0.24, blue: 0.26, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // High-contrast slanted boundary through the center (~7 degrees off vertical).
        ctx.setFillColor(red: 0.84, green: 0.82, blue: 0.78, alpha: 1)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: CGFloat(width) * 0.46, y: 0))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: 0))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: CGFloat(height)))
        ctx.addLine(to: CGPoint(x: CGFloat(width) * 0.54, y: CGFloat(height)))
        ctx.closePath()
        ctx.fillPath()

        // Fine 8-px crisp stripes around the center (becomes ~2 px at 1024 px downscale).
        let cx = width / 2
        let cy = height / 2
        for i in stride(from: -180, to: 180, by: 16) {
            ctx.setFillColor(red: 0.14, green: 0.15, blue: 0.16, alpha: 1)
            ctx.fill(CGRect(x: cx + i, y: cy - 180, width: 8, height: 360))
        }
        return ctx.makeImage()!
    }

    /// Draws a midtone scene with an exact fraction of pixels filled with a saturated RGB patch `(r, g, b)` (0...255).
    private static func makePatchOverMidtoneCGImage(
        width: Int = 256,
        height: Int = 256,
        patchFraction: Double,
        r: UInt8,
        g: UInt8,
        b: UInt8
    ) -> CGImage {
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let totalPixels = width * height
        let patchPixels = Int((Double(totalPixels) * patchFraction).rounded())

        for p in 0..<totalPixels {
            let base = p * 4
            if p < patchPixels {
                bytes[base + 1] = r
                bytes[base + 2] = g
                bytes[base + 3] = b
            } else {
                // Midtone subtle texture (no clipping, no crushing).
                let v = UInt8(118 + ((p / width + p % width) % 2 == 0 ? 10 : -10))
                bytes[base + 1] = v
                bytes[base + 2] = v
                bytes[base + 3] = v
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    /// Draws a synthetic white-background text receipt / UI document fixture for macOS 14 utility testing.
    private static func makeWhiteTextReceiptCGImage(width: Int = 320, height: Int = 440) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Border and horizontal receipt dividers.
        ctx.setStrokeColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1)
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: 16, y: 16, width: width - 32, height: height - 32))
        for y in stride(from: 64, to: height - 32, by: 48) {
            ctx.move(to: CGPoint(x: 24, y: y))
            ctx.addLine(to: CGPoint(x: width - 24, y: y))
            ctx.strokePath()
        }

        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil)
        let lines = [
            "COFFEE ROASTERS INC.",
            "ORDER #04821  2026-12-05",
            "ESPRESSO          $4.50",
            "OAT LATTE         $5.75",
            "CROISSANT         $4.25",
            "SUBTOTAL         $14.50",
            "TAX               $1.31",
            "TOTAL            $15.81",
        ]
        for (idx, text) in lines.enumerated() {
            let attr = NSAttributedString(
                string: text,
                attributes: [
                    kCTFontAttributeName as NSAttributedString.Key: font,
                    kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 0.08, alpha: 1),
                ]
            )
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: 28, y: CGFloat(height - 52 - idx * 48))
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()!
    }

    /// Generates a synthetic 6-point eye polygon with the exact target Eye Aspect Ratio (`vertical / horizontal`).
    private static func makeEyePoints(targetEAR: CGFloat, width: CGFloat = 40) -> [CGPoint] {
        let h = targetEAR * width
        let halfH = h / 2
        return [
            CGPoint(x: 0, y: 0),                      // p0 outer corner
            CGPoint(x: width * 0.33, y: halfH),       // p1 upper lid left
            CGPoint(x: width * 0.67, y: halfH),       // p2 upper lid right
            CGPoint(x: width, y: 0),                  // p3 inner corner
            CGPoint(x: width * 0.67, y: -halfH),      // p4 lower lid right
            CGPoint(x: width * 0.33, y: -halfH),      // p5 lower lid left
        ]
    }

    // MARK: - Sharpness & Blur

    @Test func sharpnessDistinguishesSharpFromGaussianBlurred() throws {
        let sharp = Self.makeTexturedCGImage()
        let blurred = Self.makeBlurredCGImage(from: sharp, radius: 6.0)

        let sharpAnalysis = try CullAnalyzer.analyzeImage(sharp)
        let blurredAnalysis = try CullAnalyzer.analyzeImage(blurred)

        #expect(!sharpAnalysis.analysisFailed)
        #expect(!blurredAnalysis.analysisFailed)
        #expect(sharpAnalysis.sharpnessScore >= 0.65)
        #expect(!sharpAnalysis.isBlurry)
        #expect(!sharpAnalysis.issues.contains(.blurry))

        #expect(blurredAnalysis.sharpnessScore <= 0.25)
        #expect(blurredAnalysis.isBlurry)
        #expect(blurredAnalysis.issues.contains(.blurry))
        #expect(sharpAnalysis.sharpnessScore > blurredAnalysis.sharpnessScore + 0.4)
    }

    @Test func noiseCompensatedSharpnessRejectsHighISONoiseOnBlurredImages() throws {
        let sharp = Self.makeTexturedCGImage()
        let sharpAnalysis = try CullAnalyzer.analyzeImage(sharp)
        #expect(sharpAnalysis.sharpnessScore >= 0.65)
        #expect(!sharpAnalysis.isBlurry)

        for radius in [4.0, 6.0] {
            let blurred = Self.makeBlurredCGImage(from: sharp, radius: radius)
            for sigma in [0.0, 4.0, 8.0, 12.0] {
                let candidate = sigma > 0
                    ? Self.makeNoisyCGImage(from: blurred, sigma: sigma, seed: UInt64(radius * 100 + sigma * 10))
                    : blurred
                let analysis = try CullAnalyzer.analyzeImage(candidate)
                #expect(analysis.isBlurry, "r=\(radius) sigma=\(sigma) got score=\(analysis.sharpnessScore)")
                #expect(analysis.sharpnessScore <= CullScoring.blurThreshold,
                        "r=\(radius) sigma=\(sigma) got score=\(analysis.sharpnessScore)")
                #expect(sharpAnalysis.sharpnessScore > analysis.sharpnessScore + 0.40)
            }
        }
    }

    @Test func topDecileROIScoresShallowDOFSubjectAboveUniformlySoftBusyTexture() throws {
        let shallowDOF = Self.makeShallowDOFCGImage()
        let softBusy = Self.makeBlurredCGImage(from: Self.makeTexturedCGImage(), radius: 4.0)

        let dofAnalysis = try CullAnalyzer.analyzeImage(shallowDOF)
        let softAnalysis = try CullAnalyzer.analyzeImage(softBusy)

        #expect(dofAnalysis.sharpnessScore >= 0.65)
        #expect(!dofAnalysis.isBlurry)
        #expect(softAnalysis.isBlurry)
        #expect(dofAnalysis.sharpnessScore > softAnalysis.sharpnessScore + 0.35)
    }

    @Test func nativeROISharpnessSeparates4KZeroPxVsFourPxBlur() throws {
        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }

        let sharp4K = Self.make4KSlantedEdgeTarget()
        let blurred4K = Self.makeBlurredCGImage(from: sharp4K, radius: 4.0)
        let sharpURL = workspace.directory.appendingPathComponent("target-4k-sharp.png")
        let blurURL = workspace.directory.appendingPathComponent("target-4k-blur4.png")
        try Self.writePNG(sharp4K, to: sharpURL)
        try Self.writePNG(blurred4K, to: blurURL)

        let nativeSharp = try #require(CullAnalyzer.nativeROISharpness(for: sharpURL))
        let nativeBlur = try #require(CullAnalyzer.nativeROISharpness(for: blurURL))

        #expect(nativeSharp >= 0.65)
        #expect(nativeBlur <= CullScoring.blurThreshold)
        #expect(nativeSharp - nativeBlur >= 0.45)

        // Compare against 1024 px downscale where 4 px blur shrinks to ~1 px.
        let downSharp = PreviewMedia.scaled(CIImage(cgImage: sharp4K), longEdge: CullAnalyzer.analysisLongEdge)
        let downBlur = PreviewMedia.scaled(CIImage(cgImage: blurred4K), longEdge: CullAnalyzer.analysisLongEdge)
        let downSharpCG = Self.ciContext.createCGImage(downSharp, from: downSharp.extent, format: .RGBA8, colorSpace: Self.sRGB)!
        let downBlurCG = Self.ciContext.createCGImage(downBlur, from: downBlur.extent, format: .RGBA8, colorSpace: Self.sRGB)!
        let proxySharp = try CullAnalyzer.analyzeImage(downSharpCG).sharpnessScore
        let proxyBlur = try CullAnalyzer.analyzeImage(downBlurCG).sharpnessScore
        #expect((nativeSharp - nativeBlur) > (proxySharp - proxyBlur))
    }

    // MARK: - Exposure

    @Test func exposureDetectsOverexposedUnderexposedAndNormal() throws {
        let normal = Self.makeTexturedCGImage()
        let bright = Self.makeExposureShiftedCGImage(from: normal, ev: 3.5)
        let dark = Self.makeExposureShiftedCGImage(from: normal, ev: -3.5)

        let normalResult = try CullAnalyzer.analyzeImage(normal)
        let brightResult = try CullAnalyzer.analyzeImage(bright)
        let darkResult = try CullAnalyzer.analyzeImage(dark)

        #expect(!normalResult.isOverexposed)
        #expect(!normalResult.isUnderexposed)
        #expect(normalResult.meanLuminance > 0.2 && normalResult.meanLuminance < 0.8)

        #expect(brightResult.isOverexposed)
        #expect(!brightResult.isUnderexposed)
        #expect(brightResult.issues.contains(.overexposed))

        #expect(darkResult.isUnderexposed)
        #expect(!darkResult.isOverexposed)
        #expect(darkResult.issues.contains(.underexposed))
    }

    @Test func perChannelClippingDetectsSaturatedRedYellowAndBlueHighlights() throws {
        let patches: [(name: String, r: UInt8, g: UInt8, b: UInt8)] = [
            ("red", 255, 40, 20),
            ("yellow", 255, 255, 0),
            ("blue", 0, 20, 255),
        ]
        for patch in patches {
            let img = Self.makePatchOverMidtoneCGImage(patchFraction: 0.20, r: patch.r, g: patch.g, b: patch.b)
            let analysis = try CullAnalyzer.analyzeImage(img)
            let anyClip = try #require(analysis.anyChannelClippedHighlights)
            let achromClip = try #require(analysis.achromaticClippedHighlights)
            #expect(abs(anyClip - 0.20) < 0.015, "\(patch.name) anyChannelClipped=\(anyClip)")
            #expect(achromClip < 0.005, "\(patch.name) achromaticClipped=\(achromClip)")
            #expect(analysis.clippedHighlights >= 0.19)
            #expect(analysis.isOverexposed, "\(patch.name) should flag overexposed via per-channel clip")
            #expect(analysis.issues.contains(.overexposed))
        }
    }

    @Test func subjectAwarePortraitExposureRelaxesBacklitAndLowKeyButFlagsClippedOrCrushedFace() {
        // Backlit portrait: 35% clipped bright sky, mean 0.78, but prominent face is well exposed (0.56, 0.2% clipped).
        let backlit = CullScoring.evaluateExposure(
            clippedHighlights: 0.35,
            crushedShadows: 0.02,
            meanLuminance: 0.78,
            anyChannelClippedHighlights: 0.35,
            achromaticClippedHighlights: 0.35,
            primaryFaceHeight: 0.22,
            faceMedianLuminance: 0.56,
            faceClippedHighlights: 0.002
        )
        // Clipped-face control: same bright sky, but face itself is blown (0.86, 12% clipped).
        let clippedFace = CullScoring.evaluateExposure(
            clippedHighlights: 0.35,
            crushedShadows: 0.01,
            meanLuminance: 0.80,
            anyChannelClippedHighlights: 0.35,
            achromaticClippedHighlights: 0.35,
            primaryFaceHeight: 0.22,
            faceMedianLuminance: 0.86,
            faceClippedHighlights: 0.12
        )
        #expect(!backlit.isOverexposed && !backlit.isUnderexposed)
        #expect(clippedFace.isOverexposed)
        #expect(backlit.exposureNorm > clippedFace.exposureNorm + 0.5)

        // Low-key concert/studio portrait: 65% dark backdrop, mean 0.15, prominent face well exposed (0.48, 0% clipped).
        let lowKey = CullScoring.evaluateExposure(
            clippedHighlights: 0.0,
            crushedShadows: 0.65,
            meanLuminance: 0.15,
            anyChannelClippedHighlights: 0.0,
            achromaticClippedHighlights: 0.0,
            primaryFaceHeight: 0.20,
            faceMedianLuminance: 0.48,
            faceClippedHighlights: 0.0
        )
        // Crushed-face control: same dark backdrop, face buried in shadow (0.14).
        let crushedFace = CullScoring.evaluateExposure(
            clippedHighlights: 0.0,
            crushedShadows: 0.70,
            meanLuminance: 0.12,
            anyChannelClippedHighlights: 0.0,
            achromaticClippedHighlights: 0.0,
            primaryFaceHeight: 0.20,
            faceMedianLuminance: 0.14,
            faceClippedHighlights: 0.0
        )
        #expect(!lowKey.isOverexposed && !lowKey.isUnderexposed)
        #expect(crushedFace.isUnderexposed)
        #expect(lowKey.exposureNorm > crushedFace.exposureNorm + 0.5)
    }

    // MARK: - Eye Aspect Ratio (EAR) & Blink Gates

    @Test func eyeAspectRatioAndBlinkDetectionRespectThresholdsAndGates() {
        let normalBox = CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.25)
        let openEye = Self.makeEyePoints(targetEAR: 0.30)
        let closedEye = Self.makeEyePoints(targetEAR: 0.10)
        let squintedEye = Self.makeEyePoints(targetEAR: 0.175)

        // Open eyes (EAR ≈ 0.30) with frontal yaw & pitch -> not closed
        let open = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 5,
            pitchDegrees: 4,
            leftEyePoints: openEye,
            rightEyePoints: openEye,
            leftEyePrecisions: [0.8, 0.8, 0.8, 0.8, 0.8, 0.8],
            rightEyePrecisions: [0.8, 0.8, 0.8, 0.8, 0.8, 0.8]
        )
        #expect(abs((open.leftEAR ?? 0) - 0.30) < 0.005)
        #expect(abs((open.rightEAR ?? 0) - 0.30) < 0.005)
        #expect(!open.eyesClosed)

        // Closed eyes (EAR ≈ 0.10) with frontal yaw & pitch -> closed
        let closed = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            pitchDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye,
            leftEyePrecisions: [0.9, 0.9, 0.9, 0.9, 0.9, 0.9],
            rightEyePrecisions: [0.9, 0.9, 0.9, 0.9, 0.9, 0.9]
        )
        #expect(abs((closed.leftEAR ?? 0) - 0.10) < 0.005)
        #expect(closed.eyesClosed)

        // Both eyes < 0.19 (squinted) -> closed; only one eye 0.175 with other 0.30 -> not closed
        let bothSquinted = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            pitchDegrees: 0,
            leftEyePoints: squintedEye,
            rightEyePoints: squintedEye
        )
        #expect(bothSquinted.eyesClosed)

        let oneSquinted = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            pitchDegrees: 0,
            leftEyePoints: squintedEye,
            rightEyePoints: openEye
        )
        #expect(!oneSquinted.eyesClosed)

        // Missing yaw == nil or pitch == nil -> must NOT pass as frontal
        let nilYaw = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: nil,
            pitchDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!nilYaw.eyesClosed && nilYaw.leftEAR == nil && nilYaw.rightEAR == nil)

        let nilPitch = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            pitchDegrees: nil,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!nilPitch.eyesClosed && nilPitch.leftEAR == nil && nilPitch.rightEAR == nil)

        // Extreme yaw (|yaw| = 45° > 30°) or pitch (|pitch| = 35° > 20°) -> ignored even when EAR is 0.10
        let profileFace = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 45,
            pitchDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!profileFace.eyesClosed && profileFace.leftEAR == nil && profileFace.rightEAR == nil)

        let pitchedFace = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            pitchDegrees: -35,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!pitchedFace.eyesClosed && pitchedFace.leftEAR == nil && pitchedFace.rightEAR == nil)

        // Small background face (height = 0.045 < 0.08) -> ignored even when EAR is 0.10
        let smallBox = CGRect(x: 0.1, y: 0.1, width: 0.04, height: 0.045)
        let smallFace = CullScoring.evaluateEyesClosed(
            boundingBox: smallBox,
            yawDegrees: 0,
            pitchDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!smallFace.eyesClosed && smallFace.leftEAR == nil && smallFace.rightEAR == nil)

        // Low landmark precision (mean 0.2 < 0.4) -> ignored even when EAR is 0.10
        let lowPrecision = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            pitchDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye,
            leftEyePrecisions: [0.2, 0.2, 0.2, 0.2, 0.2, 0.2],
            rightEyePrecisions: [0.2, 0.2, 0.2, 0.2, 0.2, 0.2]
        )
        #expect(!lowPrecision.eyesClosed && lowPrecision.leftEAR == nil && lowPrecision.rightEAR == nil)
    }

    @Test func primaryFaceBlinkScopingIgnoresNonFrontalAndBackgroundBystanders() {
        let primaryOpen = CullFace(
            boundingBox: CGRect(x: 0.3, y: 0.25, width: 0.24, height: 0.30),
            captureQuality: 0.85,
            eyesClosed: false,
            yawDegrees: 4,
            pitchDegrees: 2
        )
        let primaryClosed = CullFace(
            boundingBox: CGRect(x: 0.3, y: 0.25, width: 0.24, height: 0.30),
            captureQuality: 0.85,
            eyesClosed: true,
            yawDegrees: 4,
            pitchDegrees: 2
        )
        // Bystander with height = 0.10 (>= 0.08) but < 0.5 * 0.30 (0.15)
        let smallBystanderClosed = CullFace(
            boundingBox: CGRect(x: 0.05, y: 0.4, width: 0.08, height: 0.10),
            captureQuality: 0.50,
            eyesClosed: true,
            yawDegrees: 0,
            pitchDegrees: 0
        )
        // Tiny bystander below minFaceHeightForBlink (0.045 < 0.08)
        let tinyBystanderClosed = CullFace(
            boundingBox: CGRect(x: 0.8, y: 0.4, width: 0.04, height: 0.045),
            captureQuality: 0.40,
            eyesClosed: true,
            yawDegrees: 0,
            pitchDegrees: 0
        )
        // Non-frontal / missing-angle faces with eyesClosed flag set directly
        let nilYawFace = CullFace(boundingBox: primaryOpen.boundingBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: nil, pitchDegrees: 0)
        let nilPitchFace = CullFace(boundingBox: primaryOpen.boundingBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 0, pitchDegrees: nil)
        let wideYawFace = CullFace(boundingBox: primaryOpen.boundingBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 45, pitchDegrees: 0)
        let steepPitchFace = CullFace(boundingBox: primaryOpen.boundingBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 0, pitchDegrees: 35)

        #expect(!nilYawFace.isProminentFrontal)
        #expect(!nilPitchFace.isProminentFrontal)
        #expect(!wideYawFace.isProminentFrontal)
        #expect(!steepPitchFace.isProminentFrontal)
        #expect(!tinyBystanderClosed.isProminentFrontal)
        #expect(primaryClosed.isProminentFrontal)

        func makeAnalysis(faces: [CullFace]) -> CullAnalysis {
            CullAnalysis(
                sharpnessScore: 0.85,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                faces: faces,
                compositeScore: CullScoring.compositeScore(
                    aestheticsScore: 0.4,
                    isUtility: false,
                    sharpnessNorm: 0.85,
                    exposureNorm: 0.9,
                    faces: faces
                )
            )
        }

        // Background bystander with closed eyes does NOT trigger eyesClosed or the -0.45 blink penalty.
        let withBystander = makeAnalysis(faces: [primaryOpen, smallBystanderClosed, tinyBystanderClosed])
        #expect(!withBystander.eyesClosed)
        #expect(!withBystander.issues.contains(.eyesClosed))
        let expectedNoPenalty = (0.85 + 0.50) / 2.0
        #expect(abs((CullScoring.faceNorm(for: [primaryOpen, smallBystanderClosed, tinyBystanderClosed]) ?? 0) - Float(expectedNoPenalty)) < 1e-5)

        // Missing yaw/pitch or out-of-range yaw/pitch never trigger eyesClosed or blink penalty.
        for nonFrontal in [nilYawFace, nilPitchFace, wideYawFace, steepPitchFace] {
            let analysis = makeAnalysis(faces: [nonFrontal])
            #expect(!analysis.eyesClosed)
            #expect(abs((CullScoring.faceNorm(for: [nonFrontal]) ?? 0) - 0.85) < 1e-5)
        }

        // Primary frontal face with closed eyes DOES trigger eyesClosed and -0.45 penalty.
        let withPrimaryBlink = makeAnalysis(faces: [primaryClosed])
        #expect(withPrimaryBlink.eyesClosed)
        #expect(withPrimaryBlink.issues.contains(.eyesClosed))
        #expect(abs((CullScoring.faceNorm(for: [primaryClosed]) ?? 0) - 0.40) < 1e-5)
    }

    // MARK: - Composite Score Formulas

    @Test func compositeScoreFormulasMatchPlanSpecification() {
        let goodFace = CullFace(
            boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
            captureQuality: 0.80,
            eyesClosed: false,
            yawDegrees: 0,
            pitchDegrees: 0
        )
        let blinkedFace = CullFace(
            boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
            captureQuality: 0.80,
            eyesClosed: true,
            yawDegrees: 0,
            pitchDegrees: 0
        )

        // macOS 15+ with faces: 0.35 * aestheticsNorm + 0.25 * sharpness + 0.30 * face + 0.10 * exposure
        // aestheticsScore = 0.6 -> aestheticsNorm = (0.6 + 1) / 2 = 0.8
        let v15Faces = CullScoring.compositeScore(
            aestheticsScore: 0.6,
            isUtility: false,
            sharpnessNorm: 0.9,
            exposureNorm: 0.7,
            faces: [goodFace]
        )
        let expectedV15Faces: Float = 0.35 * 0.8 + 0.25 * 0.9 + 0.30 * 0.8 + 0.10 * 0.7 // 0.815
        #expect(abs(v15Faces - expectedV15Faces) < 1e-5)

        // macOS 15+ with blinked face (-0.45 penalty on faceNorm: 0.80 - 0.45 = 0.35)
        let v15Blinked = CullScoring.compositeScore(
            aestheticsScore: 0.6,
            isUtility: false,
            sharpnessNorm: 0.9,
            exposureNorm: 0.7,
            faces: [blinkedFace]
        )
        let expectedV15Blinked: Float = 0.35 * 0.8 + 0.25 * 0.9 + 0.30 * 0.35 + 0.10 * 0.7 // 0.680
        #expect(abs(v15Blinked - expectedV15Blinked) < 1e-5)

        // macOS 15+ without faces: 0.50 * aestheticsNorm + 0.35 * sharpness + 0.15 * exposure
        let v15NoFaces = CullScoring.compositeScore(
            aestheticsScore: 0.6,
            isUtility: false,
            sharpnessNorm: 0.8,
            exposureNorm: 1.0,
            faces: []
        )
        let expectedV15NoFaces: Float = 0.50 * 0.8 + 0.35 * 0.8 + 0.15 * 1.0 // 0.83
        #expect(abs(v15NoFaces - expectedV15NoFaces) < 1e-5)

        // macOS 15+ utility penalty (* 0.35)
        let v15Utility = CullScoring.compositeScore(
            aestheticsScore: 0.6,
            isUtility: true,
            sharpnessNorm: 0.8,
            exposureNorm: 1.0,
            faces: []
        )
        #expect(abs(v15Utility - expectedV15NoFaces * 0.35) < 1e-5)

        // Reliability gates: blurry (* 0.45) and exposure failure (* 0.70)
        let v15Blurry = CullScoring.compositeScore(
            aestheticsScore: 0.8,
            isUtility: false,
            sharpnessNorm: 0.18,
            exposureNorm: 0.9,
            faces: [],
            isBlurry: true
        )
        let v15SharpModerate = CullScoring.compositeScore(
            aestheticsScore: 0.1,
            isUtility: false,
            sharpnessNorm: 0.82,
            exposureNorm: 0.9,
            faces: [],
            isBlurry: false
        )
        #expect(v15SharpModerate > v15Blurry + 0.30)

        let v15Overexposed = CullScoring.compositeScore(
            aestheticsScore: 0.6,
            isUtility: false,
            sharpnessNorm: 0.8,
            exposureNorm: 1.0,
            faces: [],
            isOverexposed: true
        )
        #expect(abs(v15Overexposed - expectedV15NoFaces * CullScoring.exposureFailureScoreMultiplier) < 1e-5)

        // macOS 14 fallback with faces: 0.35 * sharpness + 0.45 * face + 0.20 * exposure
        let v14Faces = CullScoring.compositeScore(
            aestheticsScore: nil,
            isUtility: nil,
            sharpnessNorm: 0.8,
            exposureNorm: 0.9,
            faces: [goodFace]
        )
        let expectedV14Faces: Float = 0.35 * 0.8 + 0.45 * 0.8 + 0.20 * 0.9 // 0.82
        #expect(abs(v14Faces - expectedV14Faces) < 1e-5)

        // macOS 14 fallback without faces: 0.65 * sharpness + 0.35 * exposure
        let v14NoFaces = CullScoring.compositeScore(
            aestheticsScore: nil,
            isUtility: nil,
            sharpnessNorm: 0.8,
            exposureNorm: 0.6,
            faces: []
        )
        let expectedV14NoFaces: Float = 0.65 * 0.8 + 0.35 * 0.6 // 0.73
        #expect(abs(v14NoFaces - expectedV14NoFaces) < 1e-5)

        // Schema version bump to v2
        #expect(CullAnalysis.currentVersion == 2)
    }

    @Test func macOS14FallbackDampensSyntheticWhiteTextReceipt() throws {
        let receipt = Self.makeWhiteTextReceiptCGImage()
        let textured = Self.makeTexturedCGImage()

        let receiptAnalysis = try CullAnalyzer.analyzeImage(receipt, useAesthetics: false)
        let texturedAnalysis = try CullAnalyzer.analyzeImage(textured, useAesthetics: false)

        #expect(receiptAnalysis.aestheticsScore == nil)
        #expect(receiptAnalysis.isUtility == true)
        #expect(receiptAnalysis.issues.contains(.utility))
        #expect(texturedAnalysis.isUtility == false)
        #expect(receiptAnalysis.compositeScore < 0.35)
        #expect(texturedAnalysis.compositeScore > receiptAnalysis.compositeScore + 0.40)
    }

    // MARK: - Burst Grouper (Synthetic Distances)

    private static func makeSyntheticAnalysis(
        tag: String,
        score: Float,
        captureDate: Date?,
        issues: (blurry: Bool, utility: Bool, eyesClosed: Bool) = (false, false, false)
    ) -> CullAnalysis {
        let faces: [CullFace] = issues.eyesClosed
            ? [CullFace(boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2), captureQuality: 0.7, eyesClosed: true, yawDegrees: 0, pitchDegrees: 0)]
            : []
        return CullAnalysis(
            aestheticsScore: nil,
            isUtility: issues.utility ? true : false,
            sharpnessScore: issues.blurry ? 0.15 : 0.85,
            faceSharpnessScore: nil,
            isBlurry: issues.blurry,
            clippedHighlights: 0,
            crushedShadows: 0,
            meanLuminance: 0.5,
            isOverexposed: false,
            isUnderexposed: false,
            faces: faces,
            compositeScore: score,
            featurePrintData: Data(tag.utf8),
            captureDate: captureDate
        )
    }

    @Test func grouperClustersPairsExcludesOutlierAndCapsDiameter() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let a1 = URL(fileURLWithPath: "/shoot/a1.jpg")
        let a2 = URL(fileURLWithPath: "/shoot/a2.jpg")
        let b1 = URL(fileURLWithPath: "/shoot/b1.jpg")
        let b2 = URL(fileURLWithPath: "/shoot/b2.jpg")
        let outlier = URL(fileURLWithPath: "/shoot/outlier.jpg")

        let analyses: [URL: CullAnalysis] = [
            a1: Self.makeSyntheticAnalysis(tag: "A1", score: 0.62, captureDate: baseDate),
            a2: Self.makeSyntheticAnalysis(tag: "A2", score: 0.91, captureDate: baseDate.addingTimeInterval(2)),
            b1: Self.makeSyntheticAnalysis(tag: "B1", score: 0.84, captureDate: baseDate.addingTimeInterval(10)),
            b2: Self.makeSyntheticAnalysis(tag: "B2", score: 0.55, captureDate: baseDate.addingTimeInterval(12)),
            outlier: Self.makeSyntheticAnalysis(tag: "OUT", score: 0.77, captureDate: baseDate.addingTimeInterval(5)),
        ]

        let distanceMatrix: [String: Float] = [
            "A1:A2": 0.20,
            "B1:B2": 0.30,
        ]
        let distance: CullGrouper.FeatureDistance = { lhs, rhs in
            let s1 = String(decoding: lhs, as: UTF8.self)
            let s2 = String(decoding: rhs, as: UTF8.self)
            let key = s1 <= s2 ? "\(s1):\(s2)" : "\(s2):\(s1)"
            return distanceMatrix[key] ?? 0.95
        }

        let groups = CullGrouper.group(
            urls: [a1, a2, outlier, b1, b2],
            analyses: analyses,
            sensitivity: .normal,
            distance: distance
        )

        #expect(groups.count == 2)
        #expect(groups[0].id == "group-1")
        #expect(groups[0].bestURL == a2)
        #expect(groups[0].members == [a2, a1])
        #expect(groups[1].id == "group-2")
        #expect(groups[1].bestURL == b1)
        #expect(groups[1].members == [b1, b2])
        #expect(!groups.flatMap(\.members).contains(outlier))

        // Diameter cap prevents chaining: d(C1,C2)=0.40, d(C2,C3)=0.40, d(C1,C3)=0.70 > 1.25 * 0.45 (0.5625)
        let c1 = URL(fileURLWithPath: "/shoot/c1.jpg")
        let c2 = URL(fileURLWithPath: "/shoot/c2.jpg")
        let c3 = URL(fileURLWithPath: "/shoot/c3.jpg")
        let chainAnalyses: [URL: CullAnalysis] = [
            c1: Self.makeSyntheticAnalysis(tag: "C1", score: 0.70, captureDate: baseDate),
            c2: Self.makeSyntheticAnalysis(tag: "C2", score: 0.80, captureDate: baseDate.addingTimeInterval(1)),
            c3: Self.makeSyntheticAnalysis(tag: "C3", score: 0.90, captureDate: baseDate.addingTimeInterval(2)),
        ]
        let chainDist: CullGrouper.FeatureDistance = { lhs, rhs in
            let s1 = String(decoding: lhs, as: UTF8.self)
            let s2 = String(decoding: rhs, as: UTF8.self)
            let pair = Set([s1, s2])
            if pair == ["C1", "C2"] { return 0.40 }
            if pair == ["C2", "C3"] { return 0.40 }
            if pair == ["C1", "C3"] { return 0.70 }
            return 1.0
        }
        let chainGroups = CullGrouper.group(
            urls: [c1, c2, c3],
            analyses: chainAnalyses,
            sensitivity: .normal,
            distance: chainDist
        )
        #expect(chainGroups.count == 1)
        #expect(chainGroups[0].members.count == 2)

        // Time window separates identical visual frames more than 60s apart
        let t1 = URL(fileURLWithPath: "/shoot/t1.jpg")
        let t2 = URL(fileURLWithPath: "/shoot/t2.jpg")
        let separatedAnalyses: [URL: CullAnalysis] = [
            t1: Self.makeSyntheticAnalysis(tag: "T1", score: 0.8, captureDate: baseDate),
            t2: Self.makeSyntheticAnalysis(tag: "T2", score: 0.7, captureDate: baseDate.addingTimeInterval(120)),
        ]
        let separatedGroups = CullGrouper.group(
            urls: [t1, t2],
            analyses: separatedAnalyses,
            sensitivity: .normal,
            distance: { _, _ in 0.10 }
        )
        #expect(separatedGroups.isEmpty)

        // Undated visual-only pass groups near-duplicates without timestamps
        let u1 = URL(fileURLWithPath: "/shoot/u1.jpg")
        let u2 = URL(fileURLWithPath: "/shoot/u2.jpg")
        let undatedAnalyses: [URL: CullAnalysis] = [
            u1: Self.makeSyntheticAnalysis(tag: "U1", score: 0.5, captureDate: nil),
            u2: Self.makeSyntheticAnalysis(tag: "U2", score: 0.9, captureDate: nil),
        ]
        let undatedGroups = CullGrouper.group(
            urls: [u1, u2],
            analyses: undatedAnalyses,
            sensitivity: .tight,
            distance: { _, _ in 0.25 }
        )
        #expect(undatedGroups.count == 1)
        #expect(undatedGroups[0].bestURL == u2)
    }

    @Test func grouperBoundsDenseIdenticalTimestampWindowFor2000Items() {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let burstCount = 400
        let burstSize = 5
        let total = burstCount * burstSize

        var urls: [URL] = []
        urls.reserveCapacity(total)
        var analyses: [URL: CullAnalysis] = [:]
        analyses.reserveCapacity(total)

        for index in 0..<total {
            let groupID = index / burstSize
            let memberOffset = index % burstSize
            let url = URL(fileURLWithPath: String(format: "/shoot/dense_%04d.jpg", index))
            urls.append(url)
            let score = Float(0.4 + Double(memberOffset) * 0.1)
            let tag = Data([UInt8(groupID >> 8), UInt8(groupID & 0xFF)])
            analyses[url] = CullAnalysis(
                version: CullAnalysis.currentVersion,
                aestheticsScore: nil,
                isUtility: nil,
                sharpnessScore: score,
                faceSharpnessScore: nil,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                faces: [],
                compositeScore: score,
                featurePrintData: tag,
                captureDate: timestamp,
                analysisFailed: false,
                failureReason: nil
            )
        }

        let cheapDistance: CullGrouper.FeatureDistance = { lhs, rhs in
            lhs == rhs ? 0.10 : 0.90
        }

        let clock = ContinuousClock()
        let start = clock.now
        let groups = CullGrouper.group(
            urls: urls,
            analyses: analyses,
            sensitivity: .normal,
            distance: cheapDistance
        )
        let elapsed = start.duration(to: clock.now)

        #expect(elapsed < .seconds(2))
        #expect(groups.count == burstCount)
        #expect(groups.allSatisfy { $0.members.count == burstSize })

        // Reversed input order must yield identical deterministic groups.
        let reversedGroups = CullGrouper.group(
            urls: Array(urls.reversed()),
            analyses: analyses,
            sensitivity: .normal,
            distance: cheapDistance
        )
        #expect(reversedGroups == groups)
    }

    // MARK: - Auto-Pick & Reject-Flagged Helpers

    @Test func bulkCullActionHelpersRespectOverwriteAndIssueSelection() {
        let best = URL(fileURLWithPath: "/shoot/best.jpg")
        let dup = URL(fileURLWithPath: "/shoot/dup.jpg")
        let blurry = URL(fileURLWithPath: "/shoot/blurry.jpg")
        let blinked = URL(fileURLWithPath: "/shoot/blinked.jpg")

        let group = CullGroup(
            id: "group-1",
            members: [best, dup],
            bestURL: best,
            memberScores: [best: 0.9, dup: 0.5]
        )

        var table = MediaMarkTable([dup.path: .pick])

        // Without overwrite: leaves already-marked `dup` untouched, picks unmarked `best`
        let noOverwrite = CullActions.autoPickChanges(groups: [group], markTable: table, overwrite: false)
        #expect(noOverwrite == [best: .pick])

        // With overwrite: overrides `dup` to `.reject` as well
        let withOverwrite = CullActions.autoPickChanges(groups: [group], markTable: table, overwrite: true)
        #expect(withOverwrite == [best: .pick, dup: .reject])

        // Reject-flagged defaults exclude eyesClosed
        let analyses: [URL: CullAnalysis] = [
            best: Self.makeSyntheticAnalysis(tag: "1", score: 0.9, captureDate: nil),
            blurry: Self.makeSyntheticAnalysis(tag: "2", score: 0.2, captureDate: nil, issues: (blurry: true, utility: false, eyesClosed: false)),
            blinked: Self.makeSyntheticAnalysis(tag: "3", score: 0.4, captureDate: nil, issues: (blurry: false, utility: false, eyesClosed: true)),
        ]

        let defaultReject = CullActions.rejectFlaggedChanges(
            urls: [best, blurry, blinked],
            analyses: analyses,
            markTable: MediaMarkTable(),
            overwrite: false
        )
        #expect(defaultReject == [blurry: .reject])

        // Explicitly requesting eyesClosed rejects `blinked`
        let explicitEyes = CullActions.rejectFlaggedChanges(
            urls: [best, blurry, blinked],
            analyses: analyses,
            issues: [.eyesClosed],
            markTable: MediaMarkTable(),
            overwrite: false
        )
        #expect(explicitEyes == [blinked: .reject])

        // Respects overwrite=false when flagged item is already picked
        table.applyMarks([blurry: .pick])
        let skipMarked = CullActions.rejectFlaggedChanges(
            urls: [blurry],
            analyses: analyses,
            issues: [.blurry],
            markTable: table,
            overwrite: false
        )
        #expect(skipMarked.isEmpty)

        let overwriteMarked = CullActions.rejectFlaggedChanges(
            urls: [blurry],
            analyses: analyses,
            issues: [.blurry],
            markTable: table,
            overwrite: true
        )
        #expect(overwriteMarked == [blurry: .reject])
    }

    @Test func featurePrintCacheDecodesOnceAndKeepsGroupsIdentical() throws {
        let base = Self.makeTexturedCGImage(width: 64, height: 64)
        let images = [base, Self.makeTexturedCGImage(width: 64, height: 64, brightnessShift: 0.03),
                      Self.makeBlurredCGImage(from: base, radius: 12)]
        var analyses: [URL: CullAnalysis] = [:]
        var urls: [URL] = []
        for (index, image) in images.enumerated() {
            let request = VNGenerateImageFeaturePrintRequest()
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let observation = try #require(request.results?.first as? VNFeaturePrintObservation)
            let data = try NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true)
            let url = URL(fileURLWithPath: "/cull/prints/\(index).jpg")
            urls.append(url)
            analyses[url] = CullAnalysis(sharpnessScore: 0.8, isBlurry: false, clippedHighlights: 0, crushedShadows: 0,
                                         meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false,
                                         compositeScore: Float(index) / 10, featurePrintData: data)
        }
        let cache = CullFeaturePrintCache()
        for sensitivity in CullSensitivity.allCases {
            let plain = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: sensitivity, includeSingletons: true)
            let cached = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: sensitivity,
                                           includeSingletons: true, featurePrints: cache)
            #expect(plain == cached)
        }
        #expect(cache.count == 3 && cache.decodeCount == 3)
        cache.retain(only: [urls[0]])
        #expect(cache.count == 1)
    }

    // MARK: - Cache Round-Trip & Failure Resilience

    @Test func analyzerRoundTripsThroughAnalysisCacheAndSurvivesCorruptFiles() async throws {
        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }

        let goodURL = workspace.directory.appendingPathComponent("good.jpg")
        let corruptURL = workspace.directory.appendingPathComponent("corrupt.jpg")
        try Self.writeJPEG(Self.makeTexturedCGImage(), to: goodURL)
        try Data("not-a-valid-jpeg".utf8).write(to: corruptURL)

        let analyzer = CullAnalyzer(cache: workspace.cache, maxConcurrency: 2)
        let firstBatch = try await analyzer.analyzeBatch([goodURL, corruptURL], force: false)

        let goodFirst = try #require(firstBatch[goodURL])
        let corruptFirst = try #require(firstBatch[corruptURL])
        #expect(!goodFirst.analysisFailed)
        #expect(goodFirst.featurePrintData != nil)
        #expect(corruptFirst.analysisFailed)

        // Only valid non-failed analyses are stored in AnalysisCache (split across media.cull + media.feature-print)
        let cullStats = try workspace.cache.stats(feature: CullAnalyzer.featureID)
        let fpStats = try workspace.cache.stats(feature: CullAnalyzer.featurePrintFeatureID)
        #expect(cullStats.entries == 1)
        #expect(fpStats.entries == 1)

        // Verify raw LFP1 feature-print header and that media.cull JSON does not duplicate the blob inline.
        let goodFP = try #require(SourceFingerprint(goodURL))
        let cullKey = try #require(CullAnalyzer.cacheKey(for: goodFP, inputProfile: .display))
        let fpKey = try #require(CullAnalyzer.featurePrintCacheKey(for: goodFP, inputProfile: .display))
        let rawSnap = try workspace.cache.get([cullKey, fpKey], touchLRU: false)
        let storedCullJSON = try #require(rawSnap.hits[cullKey])
        let storedCullDecoded = try JSONDecoder().decode(CullAnalysis.self, from: storedCullJSON)
        #expect(storedCullDecoded.featurePrintData == nil)
        let storedFPBytes = try #require(rawSnap.hits[fpKey])
        #expect(Array(storedFPBytes.prefix(4)) == CullGrouper.rawFeaturePrintMagic)
        #expect(storedFPBytes == goodFirst.featurePrintData)

        // Second call loads identical hydrated result from cache
        let goodCached = try await analyzer.analyze(goodURL, force: false)
        #expect(goodCached == goodFirst)
        #expect(goodCached.featurePrintData == storedFPBytes)
    }

    // MARK: - Stage 4: Raw LFP1 Feature Prints, Accelerate sgemm & Undated Clustering (Imaging #9)

    private static func makeDistinctPatternImage(seed: Int, width: Int = 64, height: Int = 64, brightnessShift: CGFloat = 0) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        func clamp(_ v: CGFloat) -> CGFloat { min(1, max(0, v + brightnessShift)) }
        let hue = CGFloat((seed * 53) % 360) / 360.0
        let bgR = clamp(0.25 + 0.55 * abs(sin(hue * .pi * 2)))
        let bgG = clamp(0.25 + 0.55 * abs(sin((hue + 0.33) * .pi * 2)))
        let bgB = clamp(0.25 + 0.55 * abs(sin((hue + 0.66) * .pi * 2)))
        ctx.setFillColor(red: bgR, green: bgG, blue: bgB, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let fgR = clamp(1.0 - bgR * 0.7)
        let fgG = clamp(1.0 - bgG * 0.7)
        let fgB = clamp(1.0 - bgB * 0.7)
        ctx.setFillColor(red: fgR, green: fgG, blue: fgB, alpha: 1)

        switch seed % 6 {
        case 0:
            for x in stride(from: 4, to: width, by: 12) {
                ctx.fill(CGRect(x: x, y: 4, width: 6, height: height - 8))
            }
        case 1:
            for y in stride(from: 4, to: height, by: 12) {
                ctx.fill(CGRect(x: 4, y: y, width: width - 8, height: 6))
            }
        case 2:
            ctx.fillEllipse(in: CGRect(x: width / 6, y: height / 6, width: width * 2 / 3, height: height * 2 / 3))
        case 3:
            ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
            ctx.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
        case 4:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: width / 2, y: 6))
            ctx.addLine(to: CGPoint(x: width - 6, y: height - 6))
            ctx.addLine(to: CGPoint(x: 6, y: height - 6))
            ctx.closePath()
            ctx.fillPath()
        default:
            for row in 0..<4 {
                for col in 0..<4 where (row + col + seed) % 2 == 0 {
                    ctx.fill(CGRect(x: col * (width / 4) + 2, y: row * (height / 4) + 2, width: width / 4 - 4, height: height / 4 - 4))
                }
            }
        }
        return ctx.makeImage()!
    }

    @Test func sgemmFeaturePrintDistancesMatchVisionRev2WithinTolerance() throws {
        let images = [
            Self.makeDistinctPatternImage(seed: 0, width: 128, height: 128),
            Self.makeDistinctPatternImage(seed: 0, width: 128, height: 128), // identical duplicate
            Self.makeDistinctPatternImage(seed: 0, width: 128, height: 128, brightnessShift: 0.03),
            Self.makeDistinctPatternImage(seed: 1, width: 128, height: 128),
            Self.makeDistinctPatternImage(seed: 2, width: 128, height: 128),
            Self.makeDistinctPatternImage(seed: 3, width: 128, height: 128),
        ]

        var observations: [VNFeaturePrintObservation] = []
        var vectors: [[Float]] = []
        var lfpPayloads: [Data] = []
        var legacyPayloads: [Data] = []

        for image in images {
            let req = VNGenerateImageFeaturePrintRequest()
            req.revision = VNGenerateImageFeaturePrintRequestRevision2
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
            let obs = try #require(req.results?.first as? VNFeaturePrintObservation)
            #expect(obs.elementType == .float)
            #expect(obs.elementCount == 768)
            observations.append(obs)

            let lfp = try #require(CullGrouper.encodeFeaturePrint(observation: obs))
            #expect(Array(lfp.prefix(4)) == CullGrouper.rawFeaturePrintMagic)
            #expect(lfp.count == 8 + 768 * MemoryLayout<Float>.stride)
            lfpPayloads.append(lfp)

            let vec = try #require(CullGrouper.decodeFeaturePrintVector(lfp))
            #expect(vec.count == 768)
            vectors.append(vec)

            let legacy = try NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
            legacyPayloads.append(legacy)
        }

        let n = vectors.count
        let sgemmMatrix = CullGrouper.sgemmPairwiseDistances(vectors: vectors)
        #expect(sgemmMatrix.count == n * n)

        var maxErr: Float = 0
        for i in 0..<n {
            for j in (i + 1)..<n {
                var visionDist: Float = 0
                try observations[i].computeDistance(&visionDist, to: observations[j])
                let sgemmDist = sgemmMatrix[i * n + j]
                let err = abs(visionDist - sgemmDist)
                maxErr = max(maxErr, err)
                #expect(err < 1e-5)

                // Verify direct LFP1 and mixed LFP1/legacy pairwise distance helpers match Vision too.
                let directDist = try #require(CullGrouper.visionFeatureDistance(lfpPayloads[i], lfpPayloads[j]))
                let mixedDist = try #require(CullGrouper.visionFeatureDistance(lfpPayloads[i], legacyPayloads[j]))
                #expect(abs(visionDist - directDist) < 1e-5)
                #expect(abs(visionDist - mixedDist) < 1e-5)
            }
        }
        #expect(maxErr < 1e-5)
    }

    @Test func undatedPNGsWithIdenticalMtimeStayUndatedAndClusterBeyond32Positions() async throws {
        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }

        let fixedMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let total = 40
        var urls: [URL] = []
        urls.reserveCapacity(total)

        for idx in 0..<total {
            let url = workspace.directory.appendingPathComponent(String(format: "img_%03d.png", idx))
            let image: CGImage
            if idx == 0 {
                image = Self.makeDistinctPatternImage(seed: 100, brightnessShift: 0.0)
            } else if idx == 39 {
                // Near-duplicate of img_000 placed 39 positions away (> maxDatedNeighborsPerSide = 32).
                image = Self.makeDistinctPatternImage(seed: 100, brightnessShift: 0.02)
            } else {
                image = Self.makeDistinctPatternImage(seed: idx + 1)
            }
            try Self.writePNG(image, to: url)
            try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: url.path)
            urls.append(url)
        }

        let analyzer = CullAnalyzer(cache: workspace.cache, maxConcurrency: 4)
        let analyses = try await analyzer.analyzeBatch(urls, force: false)
        #expect(analyses.count == total)

        // None of the undated PNGs may inherit filesystem mtime as captureDate.
        for url in urls {
            let analysis = try #require(analyses[url])
            #expect(!analysis.analysisFailed)
            #expect(analysis.captureDate == nil)
            #expect(analysis.featurePrintData != nil)
        }

        let groups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: .normal)
        let burstGroup = groups.first { $0.members.contains(urls[0]) && $0.members.contains(urls[39]) }
        #expect(burstGroup != nil)
    }

    @Test func multiProbeLSHHandlesOver5000UndatedEmbeddingsDeterministically() {
        let total = 5_020
        let dim = 64
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        func nextUnitVector() -> [Float] {
            var v = [Float](repeating: 0, count: dim)
            var sumSq: Float = 0
            for k in 0..<dim {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                z = z ^ (z >> 31)
                let f = Float(Int64(bitPattern: z) >> 40) / Float(1 << 23)
                v[k] = f
                sumSq += f * f
            }
            let inv = 1.0 / sqrt(max(1e-12, sumSq))
            for k in 0..<dim { v[k] *= inv }
            return v
        }

        var urls: [URL] = []
        urls.reserveCapacity(total)
        var analyses: [URL: CullAnalysis] = [:]
        analyses.reserveCapacity(total)

        // Embed 4 3-frame bursts with wide ±1 EV luminance variation at far-apart indices.
        var burstAnchors: [[Float]] = []
        for _ in 0..<4 { burstAnchors.append(nextUnitVector()) }
        var burstSlots: [Int: (burst: Int, frame: Int)] = [:]
        for b in 0..<4 {
            burstSlots[b] = (b, 0)
            burstSlots[1_700 + b] = (b, 1)
            burstSlots[3_400 + b] = (b, 2)
        }

        for idx in 0..<total {
            let url = URL(fileURLWithPath: String(format: "/lsh/item_%05d.jpg", idx))
            urls.append(url)
            let vec: [Float]
            let luma: Float
            if let slot = burstSlots[idx] {
                let noise = nextUnitVector()
                var combined = [Float](repeating: 0, count: dim)
                var sumSq: Float = 0
                for k in 0..<dim {
                    let val = burstAnchors[slot.burst][k] + 0.08 * noise[k]
                    combined[k] = val
                    sumSq += val * val
                }
                let inv = 1.0 / sqrt(max(1e-12, sumSq))
                for k in 0..<dim { combined[k] *= inv }
                vec = combined
                luma = [0.20, 0.50, 0.80][slot.frame]
            } else {
                vec = nextUnitVector()
                luma = 0.50
            }
            analyses[url] = CullAnalysis(
                sharpnessScore: 0.8,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: luma,
                isOverexposed: false,
                isUnderexposed: false,
                compositeScore: Float(idx % 10) / 10.0,
                featurePrintData: CullGrouper.encodeFeaturePrint(floats: vec),
                captureDate: nil
            )
        }

        let groups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: .normal)
        for b in 0..<4 {
            let expected: Set<URL> = [urls[b], urls[1_700 + b], urls[3_400 + b]]
            let matched = groups.contains { Set($0.members) == expected }
            #expect(matched)
        }

        // Deterministic across reversed input order.
        let reversedGroups = CullGrouper.group(urls: Array(urls.reversed()), analyses: analyses, sensitivity: .normal)
        #expect(reversedGroups == groups)
    }

    @Test func multiProbeLSHHandlesNonZeroMeanAndOverflowedBucketsOver5000() {
        let total = 5_050
        let dim = 64
        let overflowCount = 100 // > maxBucketNeighbors (64)
        var state: UInt64 = 0xCAFE_BABE_1357_2468
        func nextUnitVector() -> [Float] {
            var v = [Float](repeating: 0, count: dim)
            var sumSq: Float = 0
            for k in 0..<dim {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                z = z ^ (z >> 31)
                let f = Float(Int64(bitPattern: z) >> 40) / Float(1 << 23)
                v[k] = f
                sumSq += f * f
            }
            let inv = 1.0 / sqrt(max(1e-12, sumSq))
            for k in 0..<dim { v[k] *= inv }
            return v
        }

        // Large non-zero mean shift across every embedding: without mean-centering before hyperplane
        // projection, all vectors would collapse into a single hyperplane orthant.
        let meanShift = [Float](repeating: 4.5, count: dim)
        let overflowAxis = nextUnitVector()
        let overflowBurstA = 5
        let overflowBurstB = 95 // Both inside the 100-item overflowed bucket, > 64 slots apart
        let overflowBurstSeed = nextUnitVector()

        // Background 3-frame burst placed far apart in the non-zero-mean population.
        let bgAnchor = nextUnitVector()
        let bgIndices = [250, 2_100, 4_200]

        var urls: [URL] = []
        urls.reserveCapacity(total)
        var analyses: [URL: CullAnalysis] = [:]
        analyses.reserveCapacity(total)

        for idx in 0..<total {
            let url = URL(fileURLWithPath: String(format: "/lsh-overflow/item_%05d.jpg", idx))
            urls.append(url)
            var vec = [Float](repeating: 0, count: dim)
            if idx < overflowCount {
                // Strongly biased along `overflowAxis` so all 100 items collide into the same overflowed
                // LSH bucket (> 64), while their orthogonal noise keeps unrelated pairs > threshold apart.
                let orth = (idx == overflowBurstA || idx == overflowBurstB) ? overflowBurstSeed : nextUnitVector()
                let jitter = (idx == overflowBurstB) ? nextUnitVector() : [Float](repeating: 0, count: dim)
                for k in 0..<dim {
                    vec[k] = meanShift[k] + 6.0 * overflowAxis[k] + 0.70 * orth[k] + 0.06 * jitter[k]
                }
            } else if bgIndices.contains(idx) {
                let jitter = nextUnitVector()
                for k in 0..<dim {
                    vec[k] = meanShift[k] + bgAnchor[k] + 0.07 * jitter[k]
                }
            } else {
                let unit = nextUnitVector()
                for k in 0..<dim {
                    vec[k] = meanShift[k] + unit[k]
                }
            }
            analyses[url] = CullAnalysis(
                sharpnessScore: 0.8,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                compositeScore: Float(idx % 10) / 10.0,
                featurePrintData: CullGrouper.encodeFeaturePrint(floats: vec),
                captureDate: nil
            )
        }

        let groups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: .normal)
        let overflowPairExpected: Set<URL> = [urls[overflowBurstA], urls[overflowBurstB]]
        #expect(groups.contains { Set($0.members) == overflowPairExpected })

        let bgExpected = Set(bgIndices.map { urls[$0] })
        #expect(groups.contains { Set($0.members) == bgExpected })

        // Reversed input order must stay deterministic.
        let reversedGroups = CullGrouper.group(urls: Array(urls.reversed()), analyses: analyses, sensitivity: .normal)
        #expect(reversedGroups == groups)
    }

    // MARK: - Canonical Video Decode & InputProfile Cache Key (Stage 3 / Imaging #7)

    private enum SyntheticVideoTag {
        case untagged
        case appleLog
        case hlg
    }

    private static func write10BitProResClip(
        to url: URL,
        width: Int = 256,
        height: Int = 144,
        frames: Int = 10,
        fps: Int32 = 10,
        tag: SyntheticVideoTag,
        lumaCodeAt: (_ x: Int, _ y: Int) -> UInt16
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        if tag == .hlg {
            outputSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start ProRes writer.")
        }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }

        var lumaTemplate = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            let rowStart = y * width
            for x in 0..<width {
                let code = min(UInt16(1023), lumaCodeAt(x, y))
                lumaTemplate[rowStart + x] = code << 6
            }
        }
        let neutralChroma: UInt16 = 512 << 6

        for index in 0..<frames {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? LuttyError.message("ProRes writer stalled at frame \(index).")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            var created: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                &created
            )
            guard status == kCVReturnSuccess, let buffer = created else {
                throw LuttyError.message("Could not allocate 10-bit YCbCr pixel buffer (\(status)).")
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                lumaTemplate.withUnsafeBufferPointer { src in
                    for y in 0..<height {
                        let dstRow = yBase.advanced(by: y * yRowBytes).assumingMemoryBound(to: UInt16.self)
                        dstRow.update(from: src.baseAddress!.advanced(by: y * width), count: width)
                    }
                }
            }
            if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
                let uvRowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
                let uvWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
                let uvHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
                for y in 0..<uvHeight {
                    let row = uvBase.advanced(by: y * uvRowBytes).assumingMemoryBound(to: UInt16.self)
                    for i in 0..<(uvWidth * 2) {
                        row[i] = neutralChroma
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])

            switch tag {
            case .untagged:
                break
            case .appleLog:
                if #available(macOS 14.2, *) {
                    CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey,
                                          kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
                }
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                      kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                      kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                      kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            case .hlg:
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                      kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                      kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                      kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            }

            let pts = CMTime(value: CMTimeValue(index), timescale: fps)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw writer.error ?? LuttyError.message("Could not append ProRes frame \(index).")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("ProRes writer did not finish.")
        }
    }

    private static func groundTruthVideoAnalysis(
        url: URL,
        input: InputProfile
    ) async throws -> CullAnalysis {
        let engine = GradeEngine()
        let decoded = try await engine.videoFrame(from: url, at: 0.5, input: input).image
        let scaled = PreviewMedia.scaled(decoded, longEdge: CullAnalyzer.analysisLongEdge)
        let rendered: CIImage
        if input.isLog {
            var grade = Grade()
            grade.input = input
            grade.rendering = .standard
            grade.autoMode = .off
            rendered = engine.render(scaled, with: grade, includeText: false)
        } else {
            rendered = scaled
        }
        let extent = rendered.extent.integral
        let cgImage = try #require(
            engine.context.createCGImage(rendered, from: extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        )
        return try CullAnalyzer.analyzeImage(cgImage)
    }

    @Test func videoDecodeMatchesCanonicalSLog3AndInvalidatesCacheOnInputSwitch() async throws {
        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }

        let clipURL = workspace.directory.appendingPathComponent("untagged-slog3.mov")
        // 18% mid-grey + 90% diffuse white + 150% highlight pattern: flat in raw S-Log3 (.display),
        // rich display contrast through canonical S-Log3 (.slog3Cine) rendering.
        let midCode = UInt16((HDRMath.slog3Encode(0.18) * 1023.0).rounded())
        let whiteCode = UInt16((HDRMath.slog3Encode(0.90) * 1023.0).rounded())
        let highCode = UInt16((HDRMath.slog3Encode(1.50) * 1023.0).rounded())

        try await Self.write10BitProResClip(to: clipURL, tag: .untagged) { x, y in
            let cell = ((x / 16) + (y / 16)) % 3
            switch cell {
            case 0: return midCode
            case 1: return whiteCode
            default: return highCode
            }
        }

        // Changing InputProfile must produce distinct cache keys.
        let fp = try #require(SourceFingerprint(clipURL))
        let keys: [AnalysisCacheKey] = try [InputProfile.display, .slog3Cine, .hlg, .pq].map {
            try #require(CullAnalyzer.cacheKey(for: fp, inputProfile: $0))
        }
        #expect(Set(keys).count == 4)

        let analyzer = CullAnalyzer(cache: workspace.cache, maxConcurrency: 2)
        let slogAnalysis = try await analyzer.analyze(clipURL, force: false, inputProfile: .slog3Cine)
        let groundTruth = try await Self.groundTruthVideoAnalysis(url: clipURL, input: .slog3Cine)

        #expect(!slogAnalysis.analysisFailed)
        #expect(abs(slogAnalysis.meanLuminance - groundTruth.meanLuminance) < 0.02)
        #expect(abs(slogAnalysis.sharpnessScore - groundTruth.sharpnessScore) < 0.03)
        #expect(!slogAnalysis.isBlurry)

        // Switching to .display misses the prior cache entry and yields visibly flatter/different metrics.
        let displayAnalysis = try await analyzer.analyze(clipURL, force: false, inputProfile: .display)
        #expect(!displayAnalysis.analysisFailed)
        #expect(abs(slogAnalysis.meanLuminance - displayAnalysis.meanLuminance) > 0.05)

        let stats = try workspace.cache.stats(feature: CullAnalyzer.featureID)
        #expect(stats.entries == 2)

        // Batch API with per-URL InputProfile closure hits the matching cached entry.
        let batchSLog = try await analyzer.analyzeBatch([clipURL], force: false, inputProfileForURL: { _ in .slog3Cine })
        #expect(batchSLog[clipURL] == slogAnalysis)
    }

    @Test func videoDecodeAutoDetectsTaggedAppleLogWithoutDoubleColorMatching() async throws {
        guard #available(macOS 14.2, *) else { return }
        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }

        let clipURL = workspace.directory.appendingPathComponent("tagged-apple-log.mov")
        let darkCode = UInt16((64.0 + 876.0 * Double(HDRMath.appleLogEncode(0.04))).rounded())
        let midCode = UInt16((64.0 + 876.0 * Double(HDRMath.appleLogEncode(0.18))).rounded())
        let brightCode = UInt16((64.0 + 876.0 * Double(HDRMath.appleLogEncode(0.72))).rounded())

        try await Self.write10BitProResClip(to: clipURL, tag: .appleLog) { x, y in
            let cell = ((x / 16) + (y / 16)) % 3
            switch cell {
            case 0: return darkCode
            case 1: return midCode
            default: return brightCode
            }
        }

        let resolved = await CullAnalyzer.resolvedInputProfile(for: clipURL, inherited: nil)
        #expect(resolved == .appleLog)

        let analyzer = CullAnalyzer(cache: workspace.cache, maxConcurrency: 2)
        let autoAnalysis = try await analyzer.analyze(clipURL, force: false, inputProfile: nil)
        let groundTruth = try await Self.groundTruthVideoAnalysis(url: clipURL, input: .appleLog)

        #expect(!autoAnalysis.analysisFailed)
        #expect(abs(autoAnalysis.meanLuminance - groundTruth.meanLuminance) < 0.02)
        #expect(abs(autoAnalysis.sharpnessScore - groundTruth.sharpnessScore) < 0.03)
        #expect(!autoAnalysis.isBlurry)

        // Forcing .display skips Apple Log rendering and produces a distinct cache entry and luminance.
        let displayAnalysis = try await analyzer.analyze(clipURL, force: false, inputProfile: .display)
        #expect(!displayAnalysis.analysisFailed)
        #expect(abs(autoAnalysis.meanLuminance - displayAnalysis.meanLuminance) > 0.03)
    }

    @Test func videoDecodeAppliesHLGShoulderWithoutFalseOverexposure() async throws {
        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }

        let clipURL = workspace.directory.appendingPathComponent("hlg-specular.mov")
        let width = 256
        let height = 144
        let specularRows = Int((Double(height) * 0.20).rounded()) // 20% area HDR specular patch
        let greySignal = HDRMath.hlgSignal(displayNits: SIMD3(repeating: 26.1)).x
        let refWhiteSignal = HDRMath.hlgSignal(displayNits: SIMD3(repeating: 203.0)).x
        let specularSignal = HDRMath.hlgSignal(displayNits: SIMD3(repeating: 900.0)).x

        let greyCode = UInt16((64.0 + 876.0 * Double(greySignal)).rounded())
        let refWhiteCode = UInt16((64.0 + 876.0 * Double(refWhiteSignal)).rounded())
        let specularCode = UInt16((64.0 + 876.0 * Double(specularSignal)).rounded())

        try await Self.write10BitProResClip(to: clipURL, width: width, height: height, tag: .hlg) { x, y in
            if y < specularRows {
                return specularCode
            }
            return ((x / 16) + (y / 16)) % 2 == 0 ? refWhiteCode : greyCode
        }

        let track = try #require(try await AVURLAsset(url: clipURL).loadTracks(withMediaType: .video).first)
        #expect(try await VideoTransfer.of(track) == .hlg)

        let analyzer = CullAnalyzer(cache: workspace.cache, maxConcurrency: 2)
        let hlgAuto = try await analyzer.analyze(clipURL, force: false, inputProfile: nil)
        let groundTruth = try await Self.groundTruthVideoAnalysis(url: clipURL, input: .display)

        #expect(!hlgAuto.analysisFailed)
        #expect(!hlgAuto.isOverexposed)
        #expect(hlgAuto.clippedHighlights <= CullScoring.overexposedClippedThreshold)
        #expect(!hlgAuto.isBlurry)
        #expect(abs(hlgAuto.meanLuminance - groundTruth.meanLuminance) < 0.02)
        #expect(abs(hlgAuto.sharpnessScore - groundTruth.sharpnessScore) < 0.03)

        // Explicit .hlg override also avoids false overexposure and writes its own cache entry.
        let hlgExplicit = try await analyzer.analyze(clipURL, force: false, inputProfile: .hlg)
        #expect(!hlgExplicit.analysisFailed)
        #expect(!hlgExplicit.isOverexposed)
        #expect(try workspace.cache.stats(feature: CullAnalyzer.featureID).entries == 2)
    }

    // MARK: - macOS 15+ Aesthetics

    private static var isAestheticsRuntimeAvailable: Bool {
        guard #available(macOS 15.0, *) else { return false }
        let request = VNCalculateImageAestheticsScoresRequest()
        let handler = VNImageRequestHandler(cgImage: makeTexturedCGImage(), options: [:])
        guard (try? handler.perform([request])) != nil else { return false }
        return request.results?.first is VNImageAestheticsScoresObservation
    }

    @Test(.enabled(if: Self.isAestheticsRuntimeAvailable,
                   "VNCalculateImageAestheticsScoresRequest is unavailable on this host"))
    func aestheticsReturnsFiniteScoreOnMacOS15() throws {
        let image = Self.makeTexturedCGImage()
        let analysis = try CullAnalyzer.analyzeImage(image)
        #expect(!analysis.analysisFailed)
        let score = try #require(analysis.aestheticsScore)
        #expect(score.isFinite)
        #expect(score >= -1.0 && score <= 1.0)
        #expect(analysis.isUtility != nil)
    }

    // MARK: - Optional Env-Gated Real Footage Probe (LUTTY_CULL_PROBE=1)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LUTTY_CULL_PROBE"] == "1"))
    func probeSamplesDirectoryPerformance() async throws {
        let samplesDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Samples/Media", isDirectory: true)
        let urls = try MediaFiles.scan(samplesDir, recursive: false)
        try #require(!urls.isEmpty)

        let workspace = try TempWorkspace()
        defer { workspace.cleanup() }
        let analyzer = CullAnalyzer(cache: workspace.cache, maxConcurrency: 2)

        let clock = ContinuousClock()
        let coldStart = clock.now
        let cold = try await analyzer.analyzeBatch(urls, force: true)
        let coldElapsed = coldStart.duration(to: clock.now)

        let warmStart = clock.now
        let warm = try await analyzer.analyzeBatch(urls, force: false)
        let warmElapsed = warmStart.duration(to: clock.now)

        print("CullProbe: \(urls.count) items | cold=\(coldElapsed) | warm=\(warmElapsed)")
        #expect(cold.count == urls.count)
        #expect(warm.count == urls.count)
    }

    // MARK: - Plan 67 Dry-Run Preview Counts & Signal Summaries (UX-094)

    @Test func dryRunPreviewCountsMatchBulkActionChangesExactly() {
        let a = URL(fileURLWithPath: "/shoot/a.jpg")
        let b = URL(fileURLWithPath: "/shoot/b.jpg")
        let c = URL(fileURLWithPath: "/shoot/c.jpg")
        let d = URL(fileURLWithPath: "/shoot/d.jpg")

        let group = CullGroup(id: "group-1", members: [a, b, c], bestURL: a, memberScores: [a: 0.9, b: 0.7, c: 0.5])
        var marks: [URL: MediaMark] = [b: .pick]

        let preview = CullActions.autoPickPreview(groups: [group], existingMarks: { marks[$0] ?? .unmarked })
        let changes = CullActions.autoPickChanges(groups: [group], existingMarks: { marks[$0] ?? .unmarked })
        let pickChanges = changes.values.filter { $0 == .pick }.count
        let rejectChanges = changes.values.filter { $0 == .reject }.count
        #expect(preview.picks == pickChanges)
        #expect(preview.rejects == rejectChanges)
        #expect(preview.picks == 1)
        #expect(preview.rejects == 1)

        let blurry = CullAnalysis(
            sharpnessScore: 0.1, isBlurry: true, clippedHighlights: 0, crushedShadows: 0,
            meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false, compositeScore: 0.2
        )
        let utility = CullAnalysis(
            isUtility: true, sharpnessScore: 0.8, isBlurry: false, clippedHighlights: 0, crushedShadows: 0,
            meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false, compositeScore: 0.3
        )
        let sharp = CullAnalysis(
            sharpnessScore: 0.9, isBlurry: false, clippedHighlights: 0, crushedShadows: 0,
            meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false, compositeScore: 0.9
        )
        let analyses: [URL: CullAnalysis] = [a: sharp, b: blurry, c: blurry, d: utility]

        let defaultCount = CullActions.rejectFlaggedCount(
            urls: [a, b, c, d],
            analyses: analyses,
            issues: CullActions.defaultRejectIssues,
            existingMarks: { marks[$0] ?? .unmarked }
        )
        let defaultChanges = CullActions.rejectFlaggedChanges(
            urls: [a, b, c, d],
            analyses: analyses,
            issues: CullActions.defaultRejectIssues,
            existingMarks: { marks[$0] ?? .unmarked }
        )
        // `b` is already marked Pick, so only unmarked `c` (blurry) and `d` (utility) are rejected.
        #expect(defaultCount == defaultChanges.count)
        #expect(defaultCount == 2)

        marks[c] = .reject
        let afterRejectCount = CullActions.rejectFlaggedCount(
            urls: [a, b, c, d],
            analyses: analyses,
            issues: [.blurry],
            existingMarks: { marks[$0] ?? .unmarked }
        )
        #expect(afterRejectCount == 0)
    }

    @Test func cullSignalSummaryDescribesFiredSignalsInPlainText() {
        let clean = CullAnalysis(
            sharpnessScore: 0.9, isBlurry: false, clippedHighlights: 0, crushedShadows: 0,
            meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false, faces: [], compositeScore: 0.85
        )
        #expect(CullBrowsing.signalSummary(clean) == "Sharp · Well exposed · No faces")

        let closedEyesFace = CullFace(
            boundingBox: CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3),
            eyesClosed: true, yawDegrees: 0, pitchDegrees: 0
        )
        let blurryBlink = CullAnalysis(
            isUtility: true, sharpnessScore: 0.1, isBlurry: true, clippedHighlights: 0.4, crushedShadows: 0,
            meanLuminance: 0.9, isOverexposed: true, isUnderexposed: false, faces: [closedEyesFace], compositeScore: 0.1
        )
        #expect(CullBrowsing.signalSummary(blurryBlink) == "Blurry · Overexposed · Eyes closed · Utility shot")

        let failed = CullAnalysis.failed(reason: "Unsupported codec")
        #expect(CullBrowsing.signalSummary(failed) == "Unsupported codec")
    }
}
