import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

/// Env-gated numerical probe printing calibrated measurement tables for Batch Culling (Plan 51).
///
/// Run via `Scripts/cull-metrics-probe.sh` (sets `LUTTY_CULL_METRICS_PROBE=1`).
/// Organized into 5 sections matching the imaging-colour expert review:
/// - Section 1: Sharpness (Noise-Compensated, Shallow-DOF, 1:1 Native ROI)
/// - Section 2: Video Decode (Stage 3)
/// - Section 3: Exposure (Per-Channel Clipping & Subject/Face-ROI)
/// - Section 4: Grouping (Stage 4)
/// - Section 5: Face / EAR / Composite & macOS 14 Fallback
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["LUTTY_CULL_METRICS_PROBE"] == "1"),
    .fastTest,
    .timeLimit(.minutes(2))
)
struct CullMetricsProbeTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let ciContext = CIContext(options: [.workingColorSpace: sRGB])

    // MARK: - Synthetic Fixture Helpers

    private static func makeCheckerboard(width: Int = 256, height: Int = 256) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let cell = 8
        for row in 0..<(height / cell) {
            for col in 0..<(width / cell) {
                let isLight = ((row + col) % 2 == 0)
                let base: CGFloat = isLight ? 0.74 : 0.24
                let tint: CGFloat = CGFloat((row * 7 + col * 13) % 10) * 0.015
                ctx.setFillColor(red: base + tint, green: base, blue: base - tint * 0.5, alpha: 1)
                ctx.fill(CGRect(x: col * cell, y: row * cell, width: cell, height: cell))
            }
        }
        ctx.setStrokeColor(red: 0.92, green: 0.90, blue: 0.86, alpha: 1)
        ctx.setLineWidth(1.5)
        for offset in stride(from: 16, to: width, by: 24) {
            ctx.move(to: CGPoint(x: offset, y: 8))
            ctx.addLine(to: CGPoint(x: offset, y: height - 8))
            ctx.strokePath()
        }
        return ctx.makeImage()!
    }

    private static func makeSlantedEdge(width: Int = 256, height: Int = 256) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.20, green: 0.22, blue: 0.24, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        ctx.setFillColor(red: 0.84, green: 0.82, blue: 0.78, alpha: 1)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: CGFloat(width) * 0.44, y: 0))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: 0))
        ctx.addLine(to: CGPoint(x: CGFloat(width), y: CGFloat(height)))
        ctx.addLine(to: CGPoint(x: CGFloat(width) * 0.56, y: CGFloat(height)))
        ctx.closePath()
        ctx.fillPath()
        return ctx.makeImage()!
    }

    private static func makeBlurred(_ source: CGImage, radius: Double) -> CGImage {
        let input = CIImage(cgImage: source)
        let blurred = input
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: input.extent)
        return ciContext.createCGImage(blurred, from: input.extent, format: .RGBA8, colorSpace: sRGB)!
    }

    private static func makeNoisy(_ source: CGImage, sigma: Double, seed: UInt64) -> CGImage {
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
            return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * nextUniform())
        }
        let pixelCount = width * height
        for p in 0..<pixelCount {
            let base = p * 4
            let n = nextGaussian() * sigma
            for c in 1...3 {
                bytes[base + c] = UInt8(max(0, min(255, Int((Double(bytes[base + c]) + n).rounded()))))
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

    private static func makeShallowDOF(width: Int = 256, height: Int = 256) -> CGImage {
        let sharp = makeCheckerboard(width: width, height: height)
        let bokeh = makeBlurred(sharp, radius: 14.0)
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
        let sideW = Int((Double(width) * sqrt(0.12)).rounded())
        let sideH = Int((Double(height) * sqrt(0.12)).rounded())
        let rect = CGRect(x: (width - sideW) / 2, y: (height - sideH) / 2, width: sideW, height: sideH)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.draw(sharp, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.restoreGState()
        return ctx.makeImage()!
    }

    private static func make4KTarget(width: Int = 3840, height: Int = 2160) -> CGImage {
        let base = makeSlantedEdge(width: width, height: height)
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        let cx = width / 2
        let cy = height / 2
        ctx.setFillColor(red: 0.14, green: 0.15, blue: 0.16, alpha: 1)
        for i in stride(from: -180, to: 180, by: 16) {
            ctx.fill(CGRect(x: cx + i, y: cy - 180, width: 8, height: 360))
        }
        return ctx.makeImage()!
    }

    private static func makeColorPatch(patchFraction: Double, r: UInt8, g: UInt8, b: UInt8) -> CGImage {
        let width = 256
        let height = 256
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

    private static func makeReceipt() -> CGImage {
        let width = 320
        let height = 440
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

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to create PNG destination.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Failed to finalize PNG.")
        }
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        if s.count >= width { return s }
        return s + String(repeating: " ", count: width - s.count)
    }

    // MARK: - Section 1: Sharpness (Noise-Compensated, Shallow-DOF, 1:1 Native ROI)

    @Test func section1SharpnessProbe() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-cull-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let checker = Self.makeCheckerboard()
        let slanted = Self.makeSlantedEdge()
        let shallowDOF = Self.makeShallowDOF()
        let softBusy = Self.makeBlurred(checker, radius: 4.0)

        var lines: [String] = []
        lines.append("\n=== Cull Metrics Probe — Section 1: Sharpness ===")
        lines.append("\(Self.pad("Case", 34)) | \(Self.pad("Sharpness", 9)) | \(Self.pad("isBlurry", 8))")
        lines.append(String(repeating: "-", count: 58))

        func record(_ label: String, _ image: CGImage) throws -> CullAnalysis {
            let res = try CullAnalyzer.analyzeImage(image)
            lines.append("\(Self.pad(label, 34)) | \(String(format: "%9.4f", res.sharpnessScore)) | \(Self.pad(String(res.isBlurry), 8))")
            return res
        }

        let sharpCheck = try record("Clean sharp checkerboard", checker)
        let sharpSlant = try record("Clean sharp slanted-edge", slanted)
        #expect(sharpCheck.sharpnessScore >= 0.65 && !sharpCheck.isBlurry)
        #expect(sharpSlant.sharpnessScore >= 0.65 && !sharpSlant.isBlurry)

        for radius in [4.0, 6.0] {
            let blurred = Self.makeBlurred(checker, radius: radius)
            for sigma in [0.0, 4.0, 8.0, 12.0] {
                let candidate = sigma > 0
                    ? Self.makeNoisy(blurred, sigma: sigma, seed: UInt64(radius * 100 + sigma * 10))
                    : blurred
                let res = try record(String(format: "Blur r=%.0f + noise sigma=%2.0f", radius, sigma), candidate)
                #expect(res.isBlurry && res.sharpnessScore <= CullScoring.blurThreshold)
            }
        }

        let dofRes = try record("Shallow-DOF 12% center target", shallowDOF)
        let softRes = try record("Uniformly soft busy texture (r=4)", softBusy)
        #expect(dofRes.sharpnessScore >= 0.65 && dofRes.sharpnessScore > softRes.sharpnessScore)

        // 4K 0px vs 4px: 1024px proxy vs 1:1 native ROI tie-break.
        let target4K = Self.make4KTarget()
        let blur4K = Self.makeBlurred(target4K, radius: 4.0)
        let sharp4KURL = dir.appendingPathComponent("4k-sharp.png")
        let blur4KURL = dir.appendingPathComponent("4k-blur4.png")
        try Self.writePNG(target4K, to: sharp4KURL)
        try Self.writePNG(blur4K, to: blur4KURL)

        let downSharp = PreviewMedia.scaled(CIImage(cgImage: target4K), longEdge: CullAnalyzer.analysisLongEdge)
        let downBlur = PreviewMedia.scaled(CIImage(cgImage: blur4K), longEdge: CullAnalyzer.analysisLongEdge)
        let proxySharpCG = Self.ciContext.createCGImage(downSharp, from: downSharp.extent, format: .RGBA8, colorSpace: Self.sRGB)!
        let proxyBlurCG = Self.ciContext.createCGImage(downBlur, from: downBlur.extent, format: .RGBA8, colorSpace: Self.sRGB)!

        let proxySharp = try CullAnalyzer.analyzeImage(proxySharpCG).sharpnessScore
        let proxyBlur = try CullAnalyzer.analyzeImage(proxyBlurCG).sharpnessScore
        let nativeSharp = try #require(CullAnalyzer.nativeROISharpness(for: sharp4KURL))
        let nativeBlur = try #require(CullAnalyzer.nativeROISharpness(for: blur4KURL))

        lines.append("")
        lines.append("4K Tie-Break (0px vs 4px blur):")
        lines.append(String(format: "  1024px proxy : sharp=%.4f  blur4=%.4f  delta=%.4f", proxySharp, proxyBlur, proxySharp - proxyBlur))
        lines.append(String(format: "  1:1 nativeROI: sharp=%.4f  blur4=%.4f  delta=%.4f", nativeSharp, nativeBlur, nativeSharp - nativeBlur))
        #expect(nativeSharp >= 0.65 && nativeBlur <= CullScoring.blurThreshold)
        #expect((nativeSharp - nativeBlur) > (proxySharp - proxyBlur))

        print(lines.joined(separator: "\n"))
    }

    // MARK: - Section 2: Video Decode (Stage 3 — to be implemented in Stage 3)

    // MARK: - Section 3: Exposure (Per-Channel Clipping & Subject/Face-ROI)

    @Test func section3ExposureProbe() throws {
        var lines: [String] = []
        lines.append("\n=== Cull Metrics Probe — Section 3: Exposure ===")
        lines.append("\(Self.pad("Case", 30)) | \(Self.pad("clipped", 7)) | \(Self.pad("anyCh", 7)) | \(Self.pad("achrom", 7)) | \(Self.pad("faceLum", 7)) | \(Self.pad("over", 5)) | \(Self.pad("under", 5)) | \(Self.pad("expNorm", 7))")
        lines.append(String(repeating: "-", count: 100))

        let colorCases: [(String, UInt8, UInt8, UInt8)] = [
            ("20% sat red (255,40,20)", 255, 40, 20),
            ("20% sat yellow (255,255,0)", 255, 255, 0),
            ("20% sat blue (0,20,255)", 0, 20, 255),
        ]
        for (label, r, g, b) in colorCases {
            let img = Self.makeColorPatch(patchFraction: 0.20, r: r, g: g, b: b)
            let a = try CullAnalyzer.analyzeImage(img)
            let exp = CullScoring.evaluateExposure(
                clippedHighlights: a.clippedHighlights,
                crushedShadows: a.crushedShadows,
                meanLuminance: a.meanLuminance,
                anyChannelClippedHighlights: a.anyChannelClippedHighlights,
                achromaticClippedHighlights: a.achromaticClippedHighlights
            )
            lines.append(String(
                format: "%@ | %7.4f | %7.4f | %7.4f | %7@ | %5@ | %5@ | %7.4f",
                Self.pad(label, 30),
                a.clippedHighlights,
                a.anyChannelClippedHighlights ?? 0,
                a.achromaticClippedHighlights ?? 0,
                "—",
                String(exp.isOverexposed),
                String(exp.isUnderexposed),
                exp.exposureNorm
            ))
            #expect(exp.isOverexposed)
        }

        let portraitCases: [(String, Float, Float, Float, Float, Float)] = [
            ("Backlit portrait (good face)", 0.35, 0.02, 0.78, 0.56, 0.002),
            ("Backlit clipped-face control", 0.35, 0.01, 0.80, 0.86, 0.12),
            ("Low-key portrait (good face)", 0.00, 0.65, 0.15, 0.48, 0.00),
            ("Low-key crushed-face control", 0.00, 0.70, 0.12, 0.14, 0.00),
        ]
        for (label, clipped, crushed, mean, faceLuma, faceClip) in portraitCases {
            let exp = CullScoring.evaluateExposure(
                clippedHighlights: clipped,
                crushedShadows: crushed,
                meanLuminance: mean,
                anyChannelClippedHighlights: clipped,
                achromaticClippedHighlights: clipped,
                primaryFaceHeight: 0.22,
                faceMedianLuminance: faceLuma,
                faceClippedHighlights: faceClip
            )
            lines.append(String(
                format: "%@ | %7.4f | %7.4f | %7.4f | %7.4f | %5@ | %5@ | %7.4f",
                Self.pad(label, 30),
                clipped,
                clipped,
                clipped,
                faceLuma,
                String(exp.isOverexposed),
                String(exp.isUnderexposed),
                exp.exposureNorm
            ))
        }

        print(lines.joined(separator: "\n"))
    }

    // MARK: - Section 4: Grouping (Stage 4 — to be implemented in Stage 4)

    // MARK: - Section 5: Face / EAR / Composite & macOS 14 Fallback

    @Test func section5FaceEARAndCompositeProbe() throws {
        var lines: [String] = []
        lines.append("\n=== Cull Metrics Probe — Section 5: Face / EAR / Composite ===")
        lines.append("\(Self.pad("Case", 38)) | \(Self.pad("eyesClosed", 10)) | \(Self.pad("faceNorm", 8)) | \(Self.pad("composite", 9))")
        lines.append(String(repeating: "-", count: 76))

        let primaryBox = CGRect(x: 0.30, y: 0.25, width: 0.24, height: 0.30)
        let bystanderBox = CGRect(x: 0.05, y: 0.40, width: 0.08, height: 0.10)

        let primaryOpen = CullFace(boundingBox: primaryBox, captureQuality: 0.85, eyesClosed: false, yawDegrees: 0, pitchDegrees: 0)
        let primaryClosed = CullFace(boundingBox: primaryBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 0, pitchDegrees: 0)
        let nilYaw = CullFace(boundingBox: primaryBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: nil, pitchDegrees: 0)
        let nilPitch = CullFace(boundingBox: primaryBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 0, pitchDegrees: nil)
        let yaw45 = CullFace(boundingBox: primaryBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 45, pitchDegrees: 0)
        let pitch35 = CullFace(boundingBox: primaryBox, captureQuality: 0.85, eyesClosed: true, yawDegrees: 0, pitchDegrees: 35)
        let bystanderClosed = CullFace(boundingBox: bystanderBox, captureQuality: 0.50, eyesClosed: true, yawDegrees: 0, pitchDegrees: 0)

        func recordFaceCase(_ label: String, faces: [CullFace]) {
            let fNorm = CullScoring.faceNorm(for: faces)
            let comp = CullScoring.compositeScore(
                aestheticsScore: 0.4,
                isUtility: false,
                sharpnessNorm: 0.85,
                exposureNorm: 0.90,
                faces: faces
            )
            let analysis = CullAnalysis(
                sharpnessScore: 0.85,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                faces: faces,
                compositeScore: comp
            )
            let faceStr = fNorm.map { String(format: "%8.4f", $0) } ?? "       —"
            lines.append("\(Self.pad(label, 38)) | \(Self.pad(String(analysis.eyesClosed), 10)) | \(faceStr) | \(String(format: "%9.4f", comp))")
        }

        recordFaceCase("yaw == nil (eyesClosed flag set)", faces: [nilYaw])
        recordFaceCase("pitch == nil (eyesClosed flag set)", faces: [nilPitch])
        recordFaceCase("|yaw| = 45 deg (eyesClosed flag set)", faces: [yaw45])
        recordFaceCase("|pitch| = 35 deg (eyesClosed flag set)", faces: [pitch35])
        recordFaceCase("Primary open + bystander blink", faces: [primaryOpen, bystanderClosed])
        recordFaceCase("Primary frontal blink", faces: [primaryClosed])

        let blurryHighAes = CullScoring.compositeScore(
            aestheticsScore: 0.8,
            isUtility: false,
            sharpnessNorm: 0.18,
            exposureNorm: 0.90,
            faces: [],
            isBlurry: true
        )
        let sharpModAes = CullScoring.compositeScore(
            aestheticsScore: 0.1,
            isUtility: false,
            sharpnessNorm: 0.82,
            exposureNorm: 0.90,
            faces: [],
            isBlurry: false
        )
        lines.append("\(Self.pad("Blurry + high aesthetics (0.8)", 38)) | \(Self.pad("false", 10)) |        — | \(String(format: "%9.4f", blurryHighAes))")
        lines.append("\(Self.pad("Sharp + moderate aesthetics (0.1)", 38)) | \(Self.pad("false", 10)) |        — | \(String(format: "%9.4f", sharpModAes))")
        #expect(sharpModAes > blurryHighAes)

        let receipt = try CullAnalyzer.analyzeImage(Self.makeReceipt(), useAesthetics: false)
        let natural = try CullAnalyzer.analyzeImage(Self.makeCheckerboard(), useAesthetics: false)
        lines.append("\(Self.pad("macOS 14 fallback: text receipt", 38)) | \(Self.pad("util=\(receipt.isUtility ?? false)", 10)) |        — | \(String(format: "%9.4f", receipt.compositeScore))")
        lines.append("\(Self.pad("macOS 14 fallback: textured sharp", 38)) | \(Self.pad("util=\(natural.isUtility ?? false)", 10)) |        — | \(String(format: "%9.4f", natural.compositeScore))")
        #expect(receipt.isUtility == true && natural.compositeScore > receipt.compositeScore)

        print(lines.joined(separator: "\n"))
    }
}
