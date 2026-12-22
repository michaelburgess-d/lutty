import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)), .fastTest)
struct BatchCullingTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let ciContext = CIContext(options: [.workingColorSpace: sRGB])

    /// Draws a crisp 256×256 synthetic textured scene (midtone contrast, fine lines, checkerboard details).
    private static func makeTexturedCGImage(width: Int = 256, height: Int = 256) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Midtone background gradient
        ctx.setFillColor(red: 0.42, green: 0.46, blue: 0.50, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // High-frequency crisp tile texture across the frame
        let cell = 8
        for row in 0..<(height / cell) {
            for col in 0..<(width / cell) {
                let isLight = ((row + col) % 2 == 0)
                let base: CGFloat = isLight ? 0.74 : 0.24
                let tint: CGFloat = CGFloat((row * 7 + col * 13) % 10) * 0.015
                ctx.setFillColor(
                    red: base + tint,
                    green: base,
                    blue: base - tint * 0.5,
                    alpha: 1
                )
                ctx.fill(CGRect(x: col * cell, y: row * cell, width: cell, height: cell))
            }
        }

        // Crisp high-contrast geometric lines
        ctx.setStrokeColor(red: 0.92, green: 0.90, blue: 0.86, alpha: 1)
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

    // MARK: - Marks

    @Test func bulkCullingKeepsMarksThePersonMade() {
        func url(_ name: String) -> URL { URL(fileURLWithPath: "/shoot/\(name).jpg") }
        let best = url("best"), picked = url("picked"), extra = url("extra")
        let blurry = url("blurry"), utility = url("utility"), blinked = url("blinked")
        let group = CullGroup(id: "group-1", members: [best, picked, extra], bestURL: best,
                              memberScores: [best: 0.9, picked: 0.7, extra: 0.5])
        var marks: [URL: MediaMark] = [picked: .pick]
        let existing: (URL) -> MediaMark = { marks[$0] ?? .unmarked }

        /// The changes for the whole shoot, and the count shown before they are made.
        func autoPick(overwrite: Bool) -> [URL: MediaMark] {
            let changes = CullActions.autoPickChanges(groups: [group], existingMarks: existing, overwrite: overwrite)
            let preview = CullActions.autoPickPreview(groups: [group], existingMarks: existing, overwrite: overwrite)
            #expect(preview.picks == changes.values.count { $0 == .pick })
            #expect(preview.rejects == changes.values.count { $0 == .reject })
            return changes
        }
        #expect(autoPick(overwrite: false) == [best: .pick, extra: .reject])
        #expect(autoPick(overwrite: true) == [best: .pick, picked: .reject, extra: .reject])

        let analyses: [URL: CullAnalysis] = [
            best: Self.makeSyntheticAnalysis(tag: "1", score: 0.9, captureDate: nil),
            blurry: Self.makeSyntheticAnalysis(tag: "2", score: 0.2, captureDate: nil,
                                               issues: (blurry: true, utility: false, eyesClosed: false)),
            utility: Self.makeSyntheticAnalysis(tag: "3", score: 0.3, captureDate: nil,
                                                issues: (blurry: false, utility: true, eyesClosed: false)),
            blinked: Self.makeSyntheticAnalysis(tag: "4", score: 0.4, captureDate: nil,
                                                issues: (blurry: false, utility: false, eyesClosed: true)),
        ]
        let files = [best, blurry, utility, blinked]
        func reject(_ issues: Set<CullIssue> = CullActions.defaultRejectIssues, overwrite: Bool = false) -> [URL: MediaMark] {
            let changes = CullActions.rejectFlaggedChanges(urls: files, analyses: analyses, issues: issues,
                                                           existingMarks: existing, overwrite: overwrite)
            let count = CullActions.rejectFlaggedCount(urls: files, analyses: analyses, issues: issues,
                                                       existingMarks: existing, overwrite: overwrite)
            #expect(count == changes.count)
            return changes
        }
        // Closed eyes are only rejected when asked for.
        #expect(reject() == [blurry: .reject, utility: .reject])
        #expect(reject([.eyesClosed]) == [blinked: .reject])
        marks[blurry] = .pick
        #expect(reject() == [utility: .reject])
        #expect(reject(overwrite: true) == [blurry: .reject, utility: .reject])
        marks[blurry] = .reject
        #expect(reject([.blurry]).isEmpty)

        // One group at a time: picking its best changes nothing else, and nothing that is already so.
        #expect(CullBrowsing.pickBestChanges(group: group, existingMarks: existing) == [best: .pick])
        marks = [best: .pick, extra: .reject]
        #expect(CullBrowsing.pickBestChanges(group: group, existingMarks: existing).isEmpty)
        #expect(CullBrowsing.rejectOthersChanges(group: group, keeping: best, existingMarks: existing) == [picked: .reject])
    }
}
