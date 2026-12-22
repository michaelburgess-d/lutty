import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
import Vision
import simd
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)), .fastTest)
struct BatchCullingTests {
    // MARK: - Synthetic Image Fixture Helpers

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

    // MARK: - Sharpness & Blur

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
}
