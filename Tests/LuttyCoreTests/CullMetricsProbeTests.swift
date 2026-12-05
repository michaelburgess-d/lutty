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

    // MARK: - Section 2: Video Decode & Cache Key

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

    private static func groundTruthVideoMetrics(url: URL, input: InputProfile) async throws -> CullAnalysis {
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

    @Test func section2VideoDecodeAndCacheKeyProbe() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-cull-video-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appendingPathComponent("cache", isDirectory: true))
        let analyzer = CullAnalyzer(cache: cache, maxConcurrency: 2)

        // 1. Untagged 10-bit S-Log3 clip (18% mid-grey + 90% white + 150% highlight pattern)
        let slogURL = dir.appendingPathComponent("untagged-slog3.mov")
        let slogMid = UInt16((HDRMath.slog3Encode(0.18) * 1023.0).rounded())
        let slogWhite = UInt16((HDRMath.slog3Encode(0.90) * 1023.0).rounded())
        let slogHigh = UInt16((HDRMath.slog3Encode(1.50) * 1023.0).rounded())
        try await Self.write10BitProResClip(to: slogURL, tag: .untagged) { x, y in
            switch ((x / 16) + (y / 16)) % 3 {
            case 0: return slogMid
            case 1: return slogWhite
            default: return slogHigh
            }
        }

        // 2. Container-tagged 10-bit Apple Log clip
        let appleLogURL = dir.appendingPathComponent("tagged-apple-log.mov")
        let alogDark = UInt16((64.0 + 876.0 * Double(HDRMath.appleLogEncode(0.04))).rounded())
        let alogMid = UInt16((64.0 + 876.0 * Double(HDRMath.appleLogEncode(0.18))).rounded())
        let alogBright = UInt16((64.0 + 876.0 * Double(HDRMath.appleLogEncode(0.72))).rounded())
        try await Self.write10BitProResClip(to: appleLogURL, tag: .appleLog) { x, y in
            switch ((x / 16) + (y / 16)) % 3 {
            case 0: return alogDark
            case 1: return alogMid
            default: return alogBright
            }
        }

        // 3. 10-bit HLG clip with crisp 203-nit pattern + 20% 900-nit HDR specular patch
        let hlgURL = dir.appendingPathComponent("hlg-203nit-900nit.mov")
        let width = 256
        let height = 144
        let specularRows = Int((Double(height) * 0.20).rounded())
        let greyCode = UInt16((64.0 + 876.0 * Double(HDRMath.hlgSignal(displayNits: SIMD3(repeating: 26.1)).x)).rounded())
        let refWhiteCode = UInt16((64.0 + 876.0 * Double(HDRMath.hlgSignal(displayNits: SIMD3(repeating: 203.0)).x)).rounded())
        let specularCode = UInt16((64.0 + 876.0 * Double(HDRMath.hlgSignal(displayNits: SIMD3(repeating: 900.0)).x)).rounded())
        try await Self.write10BitProResClip(to: hlgURL, width: width, height: height, tag: .hlg) { x, y in
            if y < specularRows { return specularCode }
            return ((x / 16) + (y / 16)) % 2 == 0 ? refWhiteCode : greyCode
        }

        var lines: [String] = []
        lines.append("\n=== Cull Metrics Probe — Section 2: Video Decode & Cache Key ===")
        lines.append("\(Self.pad("Case", 34)) | \(Self.pad("meanLum", 7)) | \(Self.pad("clipped", 7)) | \(Self.pad("sharp", 7)) | \(Self.pad("over", 5)) | \(Self.pad("lumMAE", 7)) | \(Self.pad("shpMAE", 7))")
        lines.append(String(repeating: "-", count: 96))

        func recordRow(
            _ label: String,
            measured: CullAnalysis,
            truth: CullAnalysis
        ) {
            let lumMAE = abs(measured.meanLuminance - truth.meanLuminance)
            let shpMAE = abs(measured.sharpnessScore - truth.sharpnessScore)
            lines.append(String(
                format: "%@ | %7.4f | %7.4f | %7.4f | %5@ | %7.4f | %7.4f",
                Self.pad(label, 34),
                measured.meanLuminance,
                measured.clippedHighlights,
                measured.sharpnessScore,
                String(measured.isOverexposed),
                lumMAE,
                shpMAE
            ))
        }

        let slogAsSLog3 = try await analyzer.analyze(slogURL, force: false, inputProfile: .slog3Cine)
        let slogTruth = try await Self.groundTruthVideoMetrics(url: slogURL, input: .slog3Cine)
        recordRow("Untagged S-Log3 (.slog3Cine)", measured: slogAsSLog3, truth: slogTruth)
        #expect(abs(slogAsSLog3.meanLuminance - slogTruth.meanLuminance) < 0.02)
        #expect(abs(slogAsSLog3.sharpnessScore - slogTruth.sharpnessScore) < 0.03)

        let slogAsDisplay = try await analyzer.analyze(slogURL, force: false, inputProfile: .display)
        let slogDisplayTruth = try await Self.groundTruthVideoMetrics(url: slogURL, input: .display)
        recordRow("Untagged S-Log3 (.display)", measured: slogAsDisplay, truth: slogDisplayTruth)
        #expect(abs(slogAsSLog3.meanLuminance - slogAsDisplay.meanLuminance) > 0.05)

        let cacheEntriesAfterSwitch = try cache.stats(feature: CullAnalyzer.featureID).entries
        #expect(cacheEntriesAfterSwitch == 2)

        if #available(macOS 14.2, *) {
            let resolvedAppleLog = await CullAnalyzer.resolvedInputProfile(for: appleLogURL, inherited: nil)
            #expect(resolvedAppleLog == .appleLog)
            let appleLogAuto = try await analyzer.analyze(appleLogURL, force: false, inputProfile: nil)
            let appleLogTruth = try await Self.groundTruthVideoMetrics(url: appleLogURL, input: .appleLog)
            recordRow("Tagged Apple Log (auto -> .appleLog)", measured: appleLogAuto, truth: appleLogTruth)
            #expect(abs(appleLogAuto.meanLuminance - appleLogTruth.meanLuminance) < 0.02)
            #expect(abs(appleLogAuto.sharpnessScore - appleLogTruth.sharpnessScore) < 0.03)
        }

        let hlgAuto = try await analyzer.analyze(hlgURL, force: false, inputProfile: nil)
        let hlgTruth = try await Self.groundTruthVideoMetrics(url: hlgURL, input: .display)
        recordRow("10-bit HLG + 20% 900-nit (auto)", measured: hlgAuto, truth: hlgTruth)
        #expect(!hlgAuto.isOverexposed)
        #expect(abs(hlgAuto.meanLuminance - hlgTruth.meanLuminance) < 0.02)
        #expect(abs(hlgAuto.sharpnessScore - hlgTruth.sharpnessScore) < 0.03)

        let hlgExplicit = try await analyzer.analyze(hlgURL, force: false, inputProfile: .hlg)
        let hlgExplicitTruth = try await Self.groundTruthVideoMetrics(url: hlgURL, input: .hlg)
        recordRow("10-bit HLG + 20% 900-nit (.hlg)", measured: hlgExplicit, truth: hlgExplicitTruth)
        #expect(!hlgExplicit.isOverexposed)

        lines.append("")
        lines.append("Cache key switch verification (untagged S-Log3 .slog3Cine -> .display): \(cacheEntriesAfterSwitch) distinct entries (miss verified)")
        print(lines.joined(separator: "\n"))
    }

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

        let portraitCases: [(label: String, clipped: Float, crushed: Float, mean: Float, faceLuma: Float, faceClip: Float, expectedOver: Bool, expectedUnder: Bool)] = [
            ("Backlit portrait (good face)", 0.35, 0.02, 0.78, 0.56, 0.002, false, false),
            ("Backlit clipped-face control", 0.35, 0.01, 0.80, 0.86, 0.12, true, false),
            ("Low-key portrait (good face)", 0.00, 0.65, 0.15, 0.48, 0.00, false, false),
            ("Low-key crushed-face control", 0.00, 0.70, 0.12, 0.14, 0.00, false, true),
        ]
        for (label, clipped, crushed, mean, faceLuma, faceClip, expectedOver, expectedUnder) in portraitCases {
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
            #expect(exp.isOverexposed == expectedOver)
            #expect(exp.isUnderexposed == expectedUnder)
            if !expectedOver && !expectedUnder {
                #expect(exp.exposureNorm >= 0.70)
            }
        }

        print(lines.joined(separator: "\n"))
    }

    // MARK: - Section 4: Burst Grouping & Performance

    private static func makeBurstPatternImage(
        motif: Int,
        width: Int = 64,
        height: Int = 64,
        brightnessShift: CGFloat = 0
    ) -> CGImage {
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

        var state = UInt64(bitPattern: Int64(motif)) &* 0x9E37_79B9_7F4A_7C15 &+ 0xD1B5_4A32_D192_ED03
        func nextUnit() -> CGFloat {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return CGFloat(Double(z >> 11) / Double(1 << 53))
        }

        let bgR = clamp(0.15 + 0.70 * nextUnit())
        let bgG = clamp(0.15 + 0.70 * nextUnit())
        let bgB = clamp(0.15 + 0.70 * nextUnit())
        ctx.setFillColor(red: bgR, green: bgG, blue: bgB, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for _ in 0..<5 {
            let r = clamp(0.10 + 0.85 * nextUnit())
            let g = clamp(0.10 + 0.85 * nextUnit())
            let b = clamp(0.10 + 0.85 * nextUnit())
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
            let x = nextUnit() * CGFloat(width - 16)
            let y = nextUnit() * CGFloat(height - 16)
            let w = 10 + nextUnit() * CGFloat(width / 2)
            let h = 10 + nextUnit() * CGFloat(height / 2)
            if nextUnit() < 0.5 {
                ctx.fill(CGRect(x: x, y: y, width: w, height: h))
            } else {
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: w, height: h))
            }
        }
        return ctx.makeImage()!
    }

    @Test func section4BurstGroupingAndPerformanceProbe() async throws {
        var lines: [String] = []
        lines.append("\n=== Cull Metrics Probe — Section 4: Burst Grouping & Performance ===")

        // (a) 200 undated PNGs on disk with identical mtime, containing 10 3-frame bursts interleaved > 32 apart.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-cull-group-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixedMtime = Date(timeIntervalSince1970: 1_700_000_000)
        let totalPNGs = 200
        let burstCountA = 10
        var burstIndexMap: [Int: (burst: Int, frame: Int)] = [:]
        for b in 0..<burstCountA {
            burstIndexMap[b] = (b, 0)
            burstIndexMap[b + 65] = (b, 1)
            burstIndexMap[b + 130] = (b, 2)
        }

        var pngURLs: [URL] = []
        pngURLs.reserveCapacity(totalPNGs)
        for idx in 0..<totalPNGs {
            let url = dir.appendingPathComponent(String(format: "undated_%03d.png", idx))
            let img: CGImage
            if let slot = burstIndexMap[idx] {
                let shift = CGFloat(slot.frame) * 0.012
                img = Self.makeBurstPatternImage(motif: 10_000 + slot.burst, brightnessShift: shift)
            } else {
                img = Self.makeBurstPatternImage(motif: 20_000 + idx)
            }
            try Self.writePNG(img, to: url)
            try FileManager.default.setAttributes([.modificationDate: fixedMtime], ofItemAtPath: url.path)
            pngURLs.append(url)
        }

        let cache = AnalysisCache(directory: dir.appendingPathComponent("cache", isDirectory: true))
        let analyzer = CullAnalyzer(cache: cache, maxConcurrency: 4)
        let pngAnalyses = try await analyzer.analyzeBatch(pngURLs, force: true)
        #expect(pngAnalyses.count == totalPNGs)
        #expect(pngAnalyses.values.allSatisfy { !$0.analysisFailed && $0.captureDate == nil && $0.featurePrintData != nil })

        let pngGroups = CullGrouper.group(urls: pngURLs, analyses: pngAnalyses, sensitivity: .normal)
        var recoveredBursts = 0
        for b in 0..<burstCountA {
            let expectedMembers = [pngURLs[b], pngURLs[b + 65], pngURLs[b + 130]]
            if pngGroups.contains(where: { group in
                let set = Set(group.members)
                return expectedMembers.allSatisfy { set.contains($0) }
            }) {
                recoveredBursts += 1
            }
        }
        let clusterRecall = Double(recoveredBursts) / Double(burstCountA)
        lines.append(String(
            format: "(a) 200 undated PNGs (same mtime, 10x3 bursts >32 apart): clusterRecall=%.4f (%d/%d), totalGroups=%d",
            clusterRecall, recoveredBursts, burstCountA, pngGroups.count
        ))
        #expect(clusterRecall == 1.0)

        // (b) 2,000 synthetic 768-D "LFP1" embeddings (100 5-frame bursts + 1,500 distractors with ±1 EV luminance).
        let synthTotal = 2_000
        let dim = 768
        let burstCountB = 100
        let burstSizeB = 5
        var rngState: UInt64 = 0x51C0_FFEE_2026_0004
        func nextUniform() -> Double {
            rngState &+= 0x9E37_79B9_7F4A_7C15
            var z = rngState
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(1 << 53)
        }
        func nextUnitVector() -> [Float] {
            var v = [Float](repeating: 0, count: dim)
            var i = 0
            var sumSq: Float = 0
            while i < dim {
                let u1 = max(1e-12, nextUniform())
                let u2 = nextUniform()
                let r = sqrt(-2.0 * log(u1))
                let theta = 2.0 * Double.pi * u2
                let a = Float(r * cos(theta))
                let b = Float(r * sin(theta))
                v[i] = a
                sumSq += a * a
                if i + 1 < dim {
                    v[i + 1] = b
                    sumSq += b * b
                }
                i += 2
            }
            let inv = 1.0 / sqrt(max(1e-12, sumSq))
            for k in 0..<dim { v[k] *= inv }
            return v
        }

        var anchors: [[Float]] = []
        anchors.reserveCapacity(burstCountB)
        for _ in 0..<burstCountB { anchors.append(nextUnitVector()) }

        var synthURLs: [URL] = []
        synthURLs.reserveCapacity(synthTotal)
        var synthAnalyses: [URL: CullAnalysis] = [:]
        synthAnalyses.reserveCapacity(synthTotal)
        var truthBurstOf: [URL: Int] = [:]

        // Interleave the 100 5-frame bursts across indices [0, 400, 800, 1200, 1600] + b.
        var slotMap: [Int: (burst: Int, frame: Int)] = [:]
        for b in 0..<burstCountB {
            for f in 0..<burstSizeB {
                slotMap[f * 400 + b] = (b, f)
            }
        }
        let lumaBracket: [Float] = [0.20, 0.35, 0.50, 0.65, 0.80]

        for idx in 0..<synthTotal {
            let url = URL(fileURLWithPath: String(format: "/probe/emb_%04d.jpg", idx))
            synthURLs.append(url)
            let vec: [Float]
            let luma: Float
            if let slot = slotMap[idx] {
                let noise = nextUnitVector()
                var combined = [Float](repeating: 0, count: dim)
                var sumSq: Float = 0
                for k in 0..<dim {
                    let val = anchors[slot.burst][k] + 0.14 * noise[k]
                    combined[k] = val
                    sumSq += val * val
                }
                let inv = 1.0 / sqrt(max(1e-12, sumSq))
                for k in 0..<dim { combined[k] *= inv }
                vec = combined
                luma = lumaBracket[slot.frame]
                truthBurstOf[url] = slot.burst
            } else {
                vec = nextUnitVector()
                luma = 0.20 + Float(nextUniform()) * 0.60
            }
            synthAnalyses[url] = CullAnalysis(
                sharpnessScore: 0.8,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: luma,
                isOverexposed: false,
                isUnderexposed: false,
                compositeScore: Float((idx * 17) % 100) / 100.0,
                featurePrintData: CullGrouper.encodeFeaturePrint(floats: vec),
                captureDate: nil
            )
        }

        // Warm feature-print cache once (matching CullController sensitivity slider regroup).
        let fpCache = CullFeaturePrintCache()
        _ = CullGrouper.group(urls: synthURLs, analyses: synthAnalyses, sensitivity: .normal, featurePrints: fpCache)

        let clock = ContinuousClock()
        var regroupMs: [Double] = []
        var finalGroups: [CullGroup] = []
        for _ in 0..<5 {
            let start = clock.now
            finalGroups = CullGrouper.group(
                urls: synthURLs,
                analyses: synthAnalyses,
                sensitivity: .normal,
                featurePrints: fpCache
            )
            let elapsed = start.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1e15
            regroupMs.append(ms)
        }
        let sortedMs = regroupMs.sorted()
        let medianMs = sortedMs[sortedMs.count / 2]

        // Pairwise F1 over predicted groups vs ground-truth 100x5 bursts.
        let totalTruePairs = burstCountB * (burstSizeB * (burstSizeB - 1) / 2)
        var tp = 0
        var fp = 0
        for group in finalGroups {
            let members = group.members
            for i in 0..<members.count {
                let bi = truthBurstOf[members[i]]
                for j in (i + 1)..<members.count {
                    let bj = truthBurstOf[members[j]]
                    if let bi, let bj, bi == bj {
                        tp += 1
                    } else {
                        fp += 1
                    }
                }
            }
        }
        let fn = totalTruePairs - tp
        let precision = (tp + fp) > 0 ? Double(tp) / Double(tp + fp) : 0
        let recall = totalTruePairs > 0 ? Double(tp) / Double(totalTruePairs) : 0
        let f1 = (precision + recall) > 0 ? (2.0 * precision * recall) / (precision + recall) : 0

        lines.append(String(
            format: "(b) 2,000x768 LFP1 regroup (100x5 ±1 EV bursts): F1=%.4f (P=%.4f R=%.4f TP=%d FP=%d FN=%d) | median=%.2f ms (runs: %@)",
            f1, precision, recall, tp, fp, fn, medianMs,
            regroupMs.map { String(format: "%.2f", $0) }.joined(separator: ", ")
        ))
        #expect(f1 >= 0.98)
        #expect(medianMs < 15.0)

        // (c) Compare cblas_sgemm distances vs VNFeaturePrintObservation.computeDistance across real Vision Rev 2 prints.
        let realImages: [CGImage] = [
            Self.makeCheckerboard(width: 128, height: 128),
            Self.makeCheckerboard(width: 128, height: 128),
            Self.makeSlantedEdge(width: 128, height: 128),
            Self.makeShallowDOF(width: 128, height: 128),
            Self.makeReceipt(),
            Self.makeBurstPatternImage(motif: 42, width: 128, height: 128),
            Self.makeBurstPatternImage(motif: 42, width: 128, height: 128, brightnessShift: 0.03),
            Self.makeBurstPatternImage(motif: 99, width: 128, height: 128),
        ]
        var realObs: [VNFeaturePrintObservation] = []
        var realVecs: [[Float]] = []
        for img in realImages {
            let req = VNGenerateImageFeaturePrintRequest()
            req.revision = VNGenerateImageFeaturePrintRequestRevision2
            try VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
            let obs = try #require(req.results?.first as? VNFeaturePrintObservation)
            let lfp = try #require(CullGrouper.encodeFeaturePrint(observation: obs))
            let vec = try #require(CullGrouper.decodeFeaturePrintVector(lfp))
            realObs.append(obs)
            realVecs.append(vec)
        }
        let sgemmDistances = CullGrouper.sgemmPairwiseDistances(vectors: realVecs)
        var maxAbsErr: Float = 0
        var pairCount = 0
        for i in 0..<realObs.count {
            for j in (i + 1)..<realObs.count {
                var vd: Float = 0
                try realObs[i].computeDistance(&vd, to: realObs[j])
                let sd = sgemmDistances[i * realObs.count + j]
                maxAbsErr = max(maxAbsErr, abs(vd - sd))
                pairCount += 1
            }
        }
        lines.append(String(
            format: "(c) cblas_sgemm vs Vision Rev 2 computeDistance (%d pairs, %d-D): maxAbsError=%.3e",
            pairCount, realVecs[0].count, maxAbsErr
        ))
        #expect(maxAbsErr < 1e-5)

        print(lines.joined(separator: "\n"))
    }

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

        @discardableResult
        func recordFaceCase(_ label: String, faces: [CullFace]) -> (eyesClosed: Bool, faceNorm: Float?, composite: Float) {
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
            return (analysis.eyesClosed, fNorm, comp)
        }

        let nilYawRes = recordFaceCase("yaw == nil (eyesClosed flag set)", faces: [nilYaw])
        let nilPitchRes = recordFaceCase("pitch == nil (eyesClosed flag set)", faces: [nilPitch])
        let yaw45Res = recordFaceCase("|yaw| = 45 deg (eyesClosed flag set)", faces: [yaw45])
        let pitch35Res = recordFaceCase("|pitch| = 35 deg (eyesClosed flag set)", faces: [pitch35])
        let bystanderRes = recordFaceCase("Primary open + bystander blink", faces: [primaryOpen, bystanderClosed])
        let primaryBlinkRes = recordFaceCase("Primary frontal blink", faces: [primaryClosed])

        #expect(!nilYawRes.eyesClosed && abs((nilYawRes.faceNorm ?? 0) - 0.85) < 1e-4)
        #expect(!nilPitchRes.eyesClosed && abs((nilPitchRes.faceNorm ?? 0) - 0.85) < 1e-4)
        #expect(!yaw45Res.eyesClosed && abs((yaw45Res.faceNorm ?? 0) - 0.85) < 1e-4)
        #expect(!pitch35Res.eyesClosed && abs((pitch35Res.faceNorm ?? 0) - 0.85) < 1e-4)
        #expect(!bystanderRes.eyesClosed && (bystanderRes.faceNorm ?? 0) > (primaryBlinkRes.faceNorm ?? 1))
        #expect(primaryBlinkRes.eyesClosed && abs((primaryBlinkRes.faceNorm ?? 0) - 0.40) < 1e-4)
        #expect(primaryBlinkRes.composite < nilYawRes.composite && primaryBlinkRes.composite < bystanderRes.composite)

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
