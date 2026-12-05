import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Vision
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

    // MARK: - Eye Aspect Ratio (EAR) & Blink Gates

    @Test func eyeAspectRatioAndBlinkDetectionRespectThresholdsAndGates() {
        let normalBox = CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.25)
        let openEye = Self.makeEyePoints(targetEAR: 0.30)
        let closedEye = Self.makeEyePoints(targetEAR: 0.10)
        let squintedEye = Self.makeEyePoints(targetEAR: 0.175)

        // Open eyes (EAR ≈ 0.30) -> not closed
        let open = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 5,
            leftEyePoints: openEye,
            rightEyePoints: openEye,
            leftEyePrecisions: [0.8, 0.8, 0.8, 0.8, 0.8, 0.8],
            rightEyePrecisions: [0.8, 0.8, 0.8, 0.8, 0.8, 0.8]
        )
        #expect(abs((open.leftEAR ?? 0) - 0.30) < 0.005)
        #expect(abs((open.rightEAR ?? 0) - 0.30) < 0.005)
        #expect(!open.eyesClosed)

        // Closed eyes (EAR ≈ 0.10) -> closed
        let closed = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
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
            leftEyePoints: squintedEye,
            rightEyePoints: squintedEye
        )
        #expect(bothSquinted.eyesClosed)

        let oneSquinted = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            leftEyePoints: squintedEye,
            rightEyePoints: openEye
        )
        #expect(!oneSquinted.eyesClosed)

        // Extreme yaw (|yaw| = 50° > 35°) -> ignored even when EAR is 0.10
        let profileFace = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 50,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!profileFace.eyesClosed)
        #expect(profileFace.leftEAR == nil && profileFace.rightEAR == nil)

        // Tiny background face (height = 0.02 < 0.04) -> ignored even when EAR is 0.10
        let tinyBox = CGRect(x: 0.1, y: 0.1, width: 0.02, height: 0.02)
        let tinyFace = CullScoring.evaluateEyesClosed(
            boundingBox: tinyBox,
            yawDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye
        )
        #expect(!tinyFace.eyesClosed)
        #expect(tinyFace.leftEAR == nil && tinyFace.rightEAR == nil)

        // Low landmark precision (mean 0.2 < 0.4) -> ignored even when EAR is 0.10
        let lowPrecision = CullScoring.evaluateEyesClosed(
            boundingBox: normalBox,
            yawDegrees: 0,
            leftEyePoints: closedEye,
            rightEyePoints: closedEye,
            leftEyePrecisions: [0.2, 0.2, 0.2, 0.2, 0.2, 0.2],
            rightEyePrecisions: [0.2, 0.2, 0.2, 0.2, 0.2, 0.2]
        )
        #expect(!lowPrecision.eyesClosed)
        #expect(lowPrecision.leftEAR == nil && lowPrecision.rightEAR == nil)
    }

    // MARK: - Composite Score Formulas

    @Test func compositeScoreFormulasMatchPlanSpecification() {
        let goodFace = CullFace(
            boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
            captureQuality: 0.80,
            eyesClosed: false,
            yawDegrees: 0
        )
        let blinkedFace = CullFace(
            boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
            captureQuality: 0.80,
            eyesClosed: true,
            yawDegrees: 0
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
    }

    // MARK: - Burst Grouper (Synthetic Distances)

    private static func makeSyntheticAnalysis(
        tag: String,
        score: Float,
        captureDate: Date?,
        issues: (blurry: Bool, utility: Bool, eyesClosed: Bool) = (false, false, false)
    ) -> CullAnalysis {
        let faces: [CullFace] = issues.eyesClosed
            ? [CullFace(boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2), captureQuality: 0.7, eyesClosed: true, yawDegrees: 0)]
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

        // Only valid non-failed analyses are stored in AnalysisCache
        let stats = try workspace.cache.stats(feature: CullAnalyzer.featureID)
        #expect(stats.entries == 1)

        // Second call loads identical result from cache
        let goodCached = try await analyzer.analyze(goodURL, force: false)
        #expect(goodCached == goodFirst)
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
}
