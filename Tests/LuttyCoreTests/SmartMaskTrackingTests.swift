import CoreGraphics
import CoreImage
import CoreMedia
import CoreML
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeSyntheticRGBImage(width: Int, height: Int, draw: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let (r, g, b) = draw(x, y)
            let off = (y * width + x) * 4
            rgba[off + 0] = r
            rgba[off + 1] = g
            rgba[off + 2] = b
            rgba[off + 3] = 255
        }
    }
    let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
    return try #require(CGImage(
        width: width, height: height,
        bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: GradeEngine.sRGB,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
    ))
}

private final class MockSAM2Backend: SAM2InferenceBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _encodeCount = 0
    private var _decodeCount = 0
    private var _lastTokens: [SAM2PromptToken] = []

    var modelID: String { "mock.sam2.1-small" }
    var encodeCount: Int { lock.withLock { _encodeCount } }
    var decodeCount: Int { lock.withLock { _decodeCount } }
    var lastTokens: [SAM2PromptToken] { lock.withLock { _lastTokens } }

    func currentModelVersion() async -> String { "mock-v1" }

    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        lock.withLock { _encodeCount += 1 }
        return SAM2EncodedImage(
            imageWidth: image.width,
            imageHeight: image.height,
            modelVersion: "mock-v1",
            customTag: "enc-\(encodeCount)"
        )
    }

    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        lock.withLock {
            _decodeCount += 1
            _lastTokens = tokens
        }
        // Build a deterministic 3-candidate low-res MLMultiArray where candidate 2 has highest score (0.95)
        // and centers a bright circle on the first positive point (or box center).
        let side = 256
        let masks = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float16)
        let scores = try MLMultiArray(shape: [1, 3], dataType: .float16)
        scores[[0, 0]] = NSNumber(value: Float(0.25))
        scores[[0, 1]] = NSNumber(value: Float(0.60))
        scores[[0, 2]] = NSNumber(value: Float(0.95))

        let centerToken = tokens.first(where: { $0.label == 1.0 }) ?? tokens[0]
        let cx = (Double(centerToken.x) / 1024.0) * Double(side)
        let cy = (Double(centerToken.y) / 1024.0) * Double(side)
        let radiusSq = 28.0 * 28.0

        let ptr = masks.dataPointer.assumingMemoryBound(to: Float16.self)
        let stride0 = masks.strides[1].intValue
        let strideY = masks.strides[2].intValue
        for c in 0..<3 {
            let base = c * stride0
            for y in 0..<side {
                let row = base + y * strideY
                for x in 0..<side {
                    if c == 2 {
                        let dx = Double(x) - cx
                        let dy = Double(y) - cy
                        ptr[row + x] = Float16((dx * dx + dy * dy <= radiusSq) ? 8.0 : -8.0)
                    } else {
                        ptr[row + x] = Float16(-8.0)
                    }
                }
            }
        }
        return try CoreMLSAM2Backend.decodeLowResResult(
            lowResMasks: masks,
            scores: scores,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SmartMaskTrackingTests {
    // MARK: 3. Visual cut detector (triggers on hard cut, quiet on smooth pan)

    @Test func visualCutDetectorTriggersOnHardCutAndNotOnSmoothPan() throws {
        let darkBlue = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (20, 35, 80) }
        let brightWarm = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (240, 210, 150) }
        let sigA = try #require(MaskCutDetector.signature(for: darkBlue))
        let sigB = try #require(MaskCutDetector.signature(for: brightWarm))
        #expect(MaskCutDetector.isCut(sigA, sigB))

        // Smooth horizontal pan of a gradient pattern by 2 px/frame should never false-trigger.
        var previous: MaskCutDetector.Signature?
        for frame in 0..<10 {
            let shift = frame * 2
            let img = try makeSyntheticRGBImage(width: 64, height: 36) { x, y in
                let gx = (x + shift) % 64
                let r = UInt8(60 + (gx * 120) / 64)
                let g = UInt8(80 + (y * 100) / 36)
                let b = UInt8(120)
                return (r, g, b)
            }
            let sig = try #require(MaskCutDetector.signature(for: img))
            if let previous {
                #expect(!MaskCutDetector.isCut(previous, sig), "False cut trigger on smooth pan at frame \(frame)")
            }
            previous = sig
        }
    }

    // MARK: 4. TimelineTimeMap alignment across trims, cuts, freezes, and 2×/0.5× speed

    @Test func timelineTimeMapAlignsTrackedFramesAcrossCutsFreezesAndSpeedChanges() throws {
        let dir = try makeTempDir("lutty-lmask-timemap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let width = 32
        let height = 18
        // Encode the source frame index directly into pixel[0] for 60 frames (2.0 seconds @ 30fps).
        var frames: [MaskTrackFrameInput] = []
        for idx in 0..<60 {
            let val = UInt8(min(255, idx * 4))
            frames.append(MaskTrackFrameInput(
                pts: CMTime(value: CMTimeValue(idx), timescale: 30),
                pixels: [UInt8](repeating: val, count: width * height)
            ))
        }
        let packURL = dir.appending(path: "timemap.lmask")
        try MaskTrackStore.writePack(
            to: packURL, width: width, height: height,
            frames: frames, cuts: [], coverage: [MaskTrackRange(start: 0, end: 59.0 / 30.0)]
        )
        let handle = try MaskTrackStore.open(fileURL: packURL, key: "tm-track")
        let anchor = try #require(handle.decodeFrame(at: 0))
        let sourceDuration = CMTime(value: 2, timescale: 1)
        let matte = SmartMatte(
            key: "tm-matte",
            image: anchor,
            instanceCount: 1,
            coverage: 0.5,
            frameTime: 0,
            isEmpty: false,
            modelID: "stub",
            origin: .model,
            track: handle,
            sourceDuration: sourceDuration
        )

        // 1. Cut/trim start by 0.5 s (split at 0.5 s + ripple-delete first segment):
        //    edited t = 0.0 maps to source t = 0.5 s (frame 15 -> pixel value 60).
        var trimmed = TimelineEdits()
        trimmed.rippleDelete = true
        _ = trimmed.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let firstSegID = try #require(trimmed.segments(sourceDuration: sourceDuration).first?.id)
        let trimmedDeleted = trimmed.delete(segmentID: firstSegID, sourceDuration: sourceDuration.seconds)
        #expect(trimmedDeleted)
        let trimResolved = try #require(matte.resolvedImage(atEditedTime: 0.0, timeline: trimmed))
        let trimPixel = try #require(SmartMatteRefinement.extractGray8(from: trimResolved.image)).first
        #expect(trimPixel == 60)

        // 2. 2× speed on clip: edited t = 0.25 s maps to source t = 0.5 s (frame 15 -> value 60).
        var fastTimeline = TimelineEdits()
        let fastSegID = try #require(fastTimeline.segments(sourceDuration: sourceDuration).first?.id)
        let fastRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let fastSet = fastTimeline.setSpeed(segmentID: fastSegID, rate: fastRate, sourceDuration: sourceDuration)
        #expect(fastSet)
        let fastResolved = try #require(matte.resolvedImage(atEditedTime: 0.25, timeline: fastTimeline))
        let fastPixel = try #require(SmartMatteRefinement.extractGray8(from: fastResolved.image)).first
        #expect(fastPixel == 60)

        // 3. 0.5× speed on clip: edited t = 1.0 s maps to source t = 0.5 s (frame 15 -> value 60).
        var slowTimeline = TimelineEdits()
        let slowSegID = try #require(slowTimeline.segments(sourceDuration: sourceDuration).first?.id)
        let slowRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let slowSet = slowTimeline.setSpeed(segmentID: slowSegID, rate: slowRate, sourceDuration: sourceDuration)
        #expect(slowSet)
        let slowResolved = try #require(matte.resolvedImage(atEditedTime: 1.0, timeline: slowTimeline))
        let slowPixel = try #require(SmartMatteRefinement.extractGray8(from: slowResolved.image)).first
        #expect(slowPixel == 60)

        // 4. Freeze frame holding source t = 1.0 s (frame 30 -> value 120) for 1.0 s at edited 1.0..2.0 s.
        var freezeTimeline = TimelineEdits()
        let freezeID = freezeTimeline.insertFreezeFrame(
            at: CMTime(value: 1, timescale: 1),
            duration: CMTime(value: 1, timescale: 1),
            sourceDuration: sourceDuration
        )
        #expect(freezeID != nil)
        let freezeResolved = try #require(matte.resolvedImage(atEditedTime: 1.5, timeline: freezeTimeline))
        let freezePixel = try #require(SmartMatteRefinement.extractGray8(from: freezeResolved.image)).first
        #expect(freezePixel == 120)

        // 5. Gap (delete without ripple): returns nil so masked layer does not bleed across empty timeline gaps.
        var gapTimeline = TimelineEdits()
        gapTimeline.rippleDelete = false
        _ = gapTimeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        let gapSegID = try #require(gapTimeline.segments(sourceDuration: sourceDuration).first?.id)
        let gapDeleted = gapTimeline.delete(segmentID: gapSegID, sourceDuration: sourceDuration.seconds)
        #expect(gapDeleted)
        #expect(matte.resolvedImage(atEditedTime: 0.5, timeline: gapTimeline) == nil)
    }

    // MARK: 6. Guided filter (fineEdges) + brush-over-smart-mask compositing + preview/export parity

    @Test func guidedFilterAndBrushOverSmartMaskOrderAndParity() throws {
        let width = 64
        let height = 36

        // Sharp guide image: bright left half (x < 32), dark right half (x >= 32).
        let guide = try makeSyntheticRGBImage(width: width, height: height) { x, _ in
            x < 32 ? (240, 240, 240) : (15, 15, 15)
        }
        // Soft blurred matte centered across x = 32.
        var softPixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let ramp = min(1.0, max(0.0, Double(38 - x) / 12.0))
                softPixels[y * width + x] = UInt8((ramp * 255.0).rounded())
            }
        }
        let softCG = try #require(SmartMatteResult.makeGray8Image(pixels: softPixels, width: width, height: height))
        let guidedCG = try #require(MaskEdgeRefinement.applyGuidedFilter(to: softCG, guide: guide, radius: 4, epsilon: 1e-3))
        let guidedPixels = try #require(SmartMatteRefinement.extractGray8(from: guidedCG))

        // Guided filter should snap pixels immediately left of the edge higher and right of the edge lower than the soft ramp.
        let leftSoft = Int(softPixels[18 * width + 30])
        let rightSoft = Int(softPixels[18 * width + 34])
        let leftGuided = Int(guidedPixels[18 * width + 30])
        let rightGuided = Int(guidedPixels[18 * width + 34])
        #expect((leftGuided - rightGuided) > (leftSoft - rightSoft), "Guided filter should sharpen transition along guide edge")

        // Brush-over-smart-mask compositing: authoring order matters (erase then paint != paint then erase)
        // and untouched pixels remain byte-identical.
        var basePixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<32 {
                basePixels[y * width + x] = 200
            }
        }
        let baseCG = try #require(SmartMatteResult.makeGray8Image(pixels: basePixels, width: width, height: height))
        let eraseStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.5)], radius: 0.15, hardness: 1.0, erases: true)
        let paintStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.25, y: 0.5)], radius: 0.15, hardness: 1.0, erases: false)

        let eraseThenPaint = try #require(MaskEdgeRefinement.compositeBrushStrokes(
            [eraseStroke, paintStroke], over: baseCG, cacheKey: "order-ep"
        ))
        let paintThenErase = try #require(MaskEdgeRefinement.compositeBrushStrokes(
            [paintStroke, eraseStroke], over: baseCG, cacheKey: "order-pe"
        ))
        let epBytes = try #require(SmartMatteRefinement.extractGray8(from: eraseThenPaint))
        let peBytes = try #require(SmartMatteRefinement.extractGray8(from: paintThenErase))

        // At stroke center (x = 16, y = 18): erase-then-paint -> ~255; paint-then-erase -> ~0!
        #expect(epBytes[18 * width + 16] > 240)
        #expect(peBytes[18 * width + 16] < 15)
        // Untouched pixel at (x = 2, y = 2) and (x = 58, y = 2) preserved verbatim.
        #expect(abs(Int(epBytes[2 * width + 2]) - 200) <= 1)
        #expect(abs(Int(peBytes[2 * width + 2]) - 200) <= 1)
        #expect(epBytes[2 * width + 58] == 0)
        #expect(peBytes[2 * width + 58] == 0)

        // Preview vs Export parity with fineEdges + brush refinement on top of a smart mask.
        let engine = GradeEngine()
        let source = ViewerParityFixtures.chart(width: width, height: height)
        let config = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(fineEdges: true))
        var layer = StyleLayerDecision(name: "Warm Refined", styleKey: "warm", strength: 0.9, strokes: [eraseStroke])
        SmartMaskEditing.apply(config, to: &layer)
        var grade = Grade()
        grade.styleLayers = [layer]
        grade.smartMattes.insert(
            SmartMatte(key: "fine-brush-parity", image: baseCG, instanceCount: 1, coverage: 0.4, isEmpty: false),
            for: config.identity
        )
        let plan = ViewerParityFixtures.plan(width: width, height: height, normalizedCrop: CropGeometry.full)
        let viewer = ViewerRenderFrame(
            source: source, grade: grade, time: nil, bounds: source.extent,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
        ).image(using: engine)
        let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
        let diff = ViewerParityFixtures.maximumDifference(viewer, export, in: source.extent, engine: engine)
        #expect(diff <= 0.002, "Guided-filter + brush-over-smart-mask preview vs export diff \(diff)")
    }

    // MARK: 9. Guided-filter cache invalidation across exposure/guide changes & sceneBloom parity

    @Test func guidedFilterCacheInvalidatesOnGuideChangeAndMatchesColdExport() throws {
        let width = 64
        let height = 36
        let engine = GradeEngine()

        // Soft matte ramp across the frame center.
        var softPixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let ramp = min(1.0, max(0.0, Double(38 - x) / 14.0))
                softPixels[y * width + x] = UInt8((ramp * 255.0).rounded())
            }
        }
        let softCG = try #require(SmartMatteResult.makeGray8Image(pixels: softPixels, width: width, height: height))

        // Two distinct guides with the SAME cacheKey & dimensions: edge at x=28 vs edge at x=36.
        let guideA = try makeSyntheticRGBImage(width: width, height: height) { x, _ in
            x < 28 ? (245, 245, 245) : (15, 15, 15)
        }
        let guideB = try makeSyntheticRGBImage(width: width, height: height) { x, _ in
            x < 36 ? (245, 245, 245) : (15, 15, 15)
        }
        let fine = SmartMaskRefinement(fineEdges: true)
        let sharedKey = "shared-guided-key-\(UUID().uuidString)"
        let outA = try #require(MaskEdgeRefinement.refinedWithTag(softCG, cacheKey: sharedKey, refinement: fine, guide: guideA))
        let outB = try #require(MaskEdgeRefinement.refinedWithTag(softCG, cacheKey: sharedKey, refinement: fine, guide: guideB))
        #expect(outA.cacheTag != outB.cacheTag, "Distinct guide pixels must produce distinct refinement cache tags")
        let bytesA = try #require(SmartMatteRefinement.extractGray8(from: outA.image))
        let bytesB = try #require(SmartMatteRefinement.extractGray8(from: outB.image))
        #expect(bytesA != bytesB, "Guided filter must not return stale cached matte for different guide pixels")

        // Downstream brush-stroke composite over guided matte must also invalidate when guide changes.
        let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.1, y: 0.5)], radius: 0.08, hardness: 1.0, erases: false)
        let compA = try #require(MaskEdgeRefinement.compositeBrushStrokes([stroke], over: outA.image, cacheKey: "layer|\(outA.cacheTag)"))
        let compB = try #require(MaskEdgeRefinement.compositeBrushStrokes([stroke], over: outB.image, cacheKey: "layer|\(outB.cacheTag)"))
        #expect(SmartMatteRefinement.extractGray8(from: compA) != SmartMatteRefinement.extractGray8(from: compB))

        // Log clip with sceneBloom + fineEdges: rendering under Exposure = 0 vs Exposure = +1.5 must differ
        // and each must match a cold-cache export render.
        let sourceCI = CIImage(cgImage: guideA)
        let config = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(fineEdges: true))
        var layer = StyleLayerDecision(
            name: "Warm Glow", styleKey: "warm", strength: 1.0,
            texture: StyleTexture(glow: 0.8)
        )
        SmartMaskEditing.apply(config, to: &layer)

        var grade1 = Grade()
        grade1.input = .slog3Cine
        grade1.autoMode = .off
        grade1.styleLayers = [layer]
        grade1.smartMattes.insert(
            SmartMatte(key: "log-guided-parity-\(UUID().uuidString)", image: softCG, instanceCount: 1, coverage: 0.5, isEmpty: false),
            for: config.identity
        )

        var grade2 = grade1
        grade2.picture.exposure = 1.5

        let plan = ViewerParityFixtures.plan(width: width, height: height, normalizedCrop: CropGeometry.full)
        let viewer1 = ViewerRenderFrame(
            source: sourceCI, grade: grade1, time: nil, bounds: sourceCI.extent,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
        ).image(using: engine)
        let export1 = ProductionExport.render(sourceCI, plan: plan, grade: grade1, engine: engine, opaque: true)
        #expect(ViewerParityFixtures.maximumDifference(viewer1, export1, in: sourceCI.extent, engine: engine) <= 0.002)

        let viewer2 = ViewerRenderFrame(
            source: sourceCI, grade: grade2, time: nil, bounds: sourceCI.extent,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
        ).image(using: engine)
        // Cold-cache matte key for grade2 export verification.
        var coldGrade2 = grade2
        coldGrade2.smartMattes.insert(
            SmartMatte(key: "log-guided-cold-\(UUID().uuidString)", image: softCG, instanceCount: 1, coverage: 0.5, isEmpty: false),
            for: config.identity
        )
        let coldExport2 = ProductionExport.render(sourceCI, plan: plan, grade: coldGrade2, engine: engine, opaque: true)
        #expect(ViewerParityFixtures.maximumDifference(viewer2, coldExport2, in: sourceCI.extent, engine: engine) <= 0.002)
        #expect(ViewerParityFixtures.maximumDifference(viewer1, viewer2, in: sourceCI.extent, engine: engine) > 0.05)

        // Brush strokes painted over an empty smart matte composite cleanly (starting from all-zero base).
        let emptyMatte = try SmartMatteResult.empty(width: width, height: height)
        var brushedEmptyLayer = StyleLayerDecision(
            name: "Brushed Over Empty", styleKey: "warm", strength: 1.0,
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.2, hardness: 1.0, erases: false)]
        )
        let emptyConfig = SmartMaskConfig(kind: .subject)
        SmartMaskEditing.apply(emptyConfig, to: &brushedEmptyLayer)
        var emptySet = SmartMatteSet()
        emptySet.insert(
            SmartMatte(key: "empty-base", image: emptyMatte.image, instanceCount: 0, coverage: 0, isEmpty: true),
            for: emptyConfig.identity
        )
        let cov = GradeEngine.coverage(of: brushedEmptyLayer, extent: sourceCI.extent, mattes: emptySet)
        if case .mask = cov {
            // Expected: non-nil mask from brush strokes over empty base.
        } else {
            Issue.record("Expected brush strokes over empty smart matte to produce a .mask coverage")
        }
    }

    // MARK: 9. Workstream A hardening (Plan 15)

    @Test func sameLuminanceCutAndSingleFrameFlash() throws {
        let red = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (255, 0, 0) }
        let blue = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (0, 0, 255) }
        let sigRed = try #require(MaskCutDetector.signature(for: red))
        let sigBlue = try #require(MaskCutDetector.signature(for: blue))
        let diff = MaskCutDetector.difference(sigRed, sigBlue)
        #expect(diff.lumaJump < 0.25, "Red→blue luma jump should be small, got \(diff.lumaJump)")
        #expect(MaskCutDetector.isCut(sigRed, sigBlue), "Same-luminance color cut must still fire")

        let dark = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (20, 30, 40) }
        let flash = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (250, 250, 250) }
        let warm = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (240, 210, 150) }
        let sigDark = try #require(MaskCutDetector.signature(for: dark))
        let sigFlash = try #require(MaskCutDetector.signature(for: flash))
        let sigWarm = try #require(MaskCutDetector.signature(for: warm))
        #expect(MaskCutDetector.isCut(sigDark, sigFlash))
        #expect(MaskCutDetector.isSingleFrameFlash(before: sigDark, spike: sigFlash, after: sigDark))
        #expect(!MaskCutDetector.isConfirmedCut(before: sigDark, spike: sigFlash, after: sigDark))
        #expect(!MaskCutDetector.isSingleFrameFlash(before: sigDark, spike: sigWarm, after: sigWarm))
        #expect(MaskCutDetector.isConfirmedCut(before: sigDark, spike: sigWarm, after: sigWarm))
    }

    @Test func personInstanceSwapAssociatesByWarpedIoU() throws {
        let w = 64
        let h = 36
        func boxMask(xRange: Range<Int>, yRange: Range<Int>) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: w * h)
            for y in yRange {
                for x in xRange { px[y * w + x] = 255 }
            }
            return px
        }
        // Previous (warped) person sits left; Vision swapped indices this frame:
        // index 1 is now the right-hand person, index 2 is our left-hand person.
        let warpedPrev = boxMask(xRange: 4..<24, yRange: 6..<30)
        let candidates = [
            PersonInstanceMask(index: 1, pixels: boxMask(xRange: 40..<60, yRange: 6..<30), width: w, height: h),
            PersonInstanceMask(index: 2, pixels: boxMask(xRange: 6..<26, yRange: 6..<30), width: w, height: h),
        ]
        #expect(VisionMatteProvider.bestMatchingPersonInstance(
            previousWarped: warpedPrev, candidates: candidates
        ) == 2)
        let ranked = VisionMatteProvider.rankedPersonInstances(
            previousWarped: warpedPrev, candidates: candidates
        )
        #expect(ranked.first?.index == 2)
        // No overlap at all → no forced match.
        let disjoint = [PersonInstanceMask(index: 3, pixels: boxMask(xRange: 44..<60, yRange: 6..<30), width: w, height: h)]
        #expect(VisionMatteProvider.bestMatchingPersonInstance(
            previousWarped: warpedPrev, candidates: disjoint
        ) == nil)
    }

    @Test func vfrLocalToleranceAndBackwardChunkNarrowing() throws {
        let dir = try makeTempDir("lutty-vfr-tolerance")
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = 8
        let h = 6
        var frames: [MaskTrackFrameInput] = []
        // 32 dense frames @ 60 fps (10/600 apart), then sparse @ 15 fps (40/600 apart).
        var value: CMTimeValue = 0
        for i in 0..<32 {
            frames.append(MaskTrackFrameInput(
                pts: CMTime(value: value, timescale: 600),
                pixels: [UInt8](repeating: UInt8(100 + i), count: w * h)
            ))
            value += 10
        }
        var sparsePTS: [CMTimeValue] = []
        for _ in 0..<8 {
            value += 40
            sparsePTS.append(value)
            frames.append(MaskTrackFrameInput(
                pts: CMTime(value: value, timescale: 600),
                pixels: [UInt8](repeating: 220, count: w * h)
            ))
        }
        let lastSeconds = Double(value) / 600.0
        let url = dir.appending(path: "vfr.lmask")
        try MaskTrackStore.writePack(
            to: url, width: w, height: h, frames: frames,
            cuts: [], coverage: [MaskTrackRange(start: 0, end: lastSeconds)]
        )
        let handle = try MaskTrackStore.open(fileURL: url, key: "vfr")
        // 40 ms past a sparse frame: inside local (1.5 × 66 ms) tolerance, outside the
        // dense-prefix global tolerance (1.5 × 16.7 ms ≈ 25 ms).
        let sparseSeconds = Double(sparsePTS[2]) / 600.0
        #expect(handle.frameWithTag(
            atSourceTime: CMTime(seconds: sparseSeconds + 0.04, preferredTimescale: 600_000)
        ) != nil)

        // Chunk narrowing always makes progress and lands contiguous with the window top.
        #expect(SmartMaskTracker.backwardChunkNeedsNarrowing(
            decodedCount: 64, maxFrames: 64, lastDecodedPTS: 1.0, chunkEnd: 2.0
        ))
        #expect(!SmartMaskTracker.backwardChunkNeedsNarrowing(
            decodedCount: 10, maxFrames: 64, lastDecodedPTS: 2.0, chunkEnd: 2.0
        ))
        var start = 0.0
        let dt = 1.0 / 120.0
        for _ in 0..<12 {
            let lastPTS = start + 63 * dt
            guard SmartMaskTracker.backwardChunkNeedsNarrowing(
                decodedCount: 64, maxFrames: 64, lastDecodedPTS: lastPTS, chunkEnd: 2.0
            ) else { break }
            let narrowed = SmartMaskTracker.narrowedChunkStart(
                chunkStart: start, chunkEnd: 2.0, lastDecodedPTS: lastPTS
            )
            #expect(narrowed > start)
            #expect(narrowed <= lastPTS + 1e-9)
            start = narrowed
        }
        #expect(start + 64 * dt >= 2.0 - 0.01, "Narrowed window must reach the top contiguously")
    }

    /// A Lost span leaves a hole between two coverage ranges of one shot. Its length must not widen the
    /// lookup, or the mask from before the hole stays on screen while the object is gone.
    @Test func lookupShowsNoMaskInsideALostSpan() throws {
        let dir = try makeTempDir("lutty-lost-span")
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = 8
        let h = 6
        // 20 fps: frames 0...4 tracked, 5...18 lost, then one tracked frame at 19.
        let tracked = Array(0...4) + [19]
        let frames = tracked.map {
            MaskTrackFrameInput(pts: CMTime(value: CMTimeValue($0), timescale: 20),
                                pixels: [UInt8](repeating: 220, count: w * h))
        }
        let url = dir.appending(path: "lost.lmask")
        try MaskTrackStore.writePack(
            to: url, width: w, height: h, frames: frames, cuts: [],
            coverage: [MaskTrackRange(start: 0, end: 4.0 / 20), MaskTrackRange(start: 19.0 / 20, end: 19.0 / 20)]
        )
        let handle = try MaskTrackStore.open(fileURL: url, key: "lost")
        for frame in tracked {
            #expect(handle.frame(atSourceTime: CMTime(value: CMTimeValue(frame), timescale: 20)) != nil, "frame \(frame)")
        }
        // The usual tolerance of one and a half frames still bridges the frames next to the hole.
        for frame in Array(6...17) + [21, 25] {
            #expect(handle.frame(atSourceTime: CMTime(value: CMTimeValue(frame), timescale: 20)) == nil, "frame \(frame)")
        }
    }

    @Test func clickROIAppearanceReacquiresMovedSmallTargetAndStylelessClickResolves() throws {
        // 1. Style-less prompted Click layer still resolves in SmartMatteSet.activeIdentities
        //    so "Select Object → click bee → pick B&W style" works cleanly.
        var unstyledClick = StyleLayerDecision(name: "Object", styleKey: nil, strength: 1.0, mask: .smart)
        unstyledClick.smartMask = SmartMaskConfig(
            kind: .click,
            prompts: [SmartMaskPrompt(kind: .point(x: 0.5, y: 0.5, positive: true), sourceTime: 0.0)]
        )
        #expect(SmartMatteSet.activeIdentities(in: [unstyledClick]).count == 1)

        // 2. ClickROIVideoTracker.AppearanceModel locates a dark fuzzy "bee" moved across green/lavender clutter.
        let w = 256
        let h = 144
        func makeFrame(beeX: Int?, beeY: Int?) -> [UInt8] {
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let off = (y * w + x) * 4
                    // Bright green bokeh + pale lavender vertical stalks
                    let stalk = ((x / 16) % 2 == 0)
                    rgba[off]     = stalk ? 190 : 85
                    rgba[off + 1] = stalk ? 185 : 135
                    rgba[off + 2] = stalk ? 210 : 60
                    rgba[off + 3] = 255
                }
            }
            if let beeX, let beeY {
                for y in max(0, beeY - 10)..<min(h, beeY + 10) {
                    for x in max(0, beeX - 8)..<min(w, beeX + 8) {
                        let off = (y * w + x) * 4
                        let stripe = ((y - beeY) & 3) == 0
                        rgba[off]     = stripe ? 140 : 18
                        rgba[off + 1] = stripe ? 100 : 15
                        rgba[off + 2] = stripe ? 20 : 12
                        rgba[off + 3] = 255
                    }
                }
            }
            return rgba
        }

        let frame0 = makeFrame(beeX: 120, beeY: 90)
        var mask0 = [UInt8](repeating: 0, count: w * h)
        for y in 80..<100 {
            for x in 112..<128 { mask0[y * w + x] = 255 }
        }
        let appearance = try #require(ClickROIVideoTracker.AppearanceModel.extract(from: frame0, width: w, height: h, mask: mask0))

        // Move bee by (+32, -24) px across cluttered background and verify O(1) integral search finds it.
        let frame1 = makeFrame(beeX: 152, beeY: 66)
        let found = try #require(appearance.searchLocal(
            in: frame1,
            width: w,
            height: h,
            predictedCenter: CGPoint(x: 120.0 / Double(w), y: 90.0 / Double(h)),
            referenceBox: appearance.anchorBox,
            searchRadiusNorm: 0.25
        ))
        #expect(abs(found.box.midX - 152.0 / Double(w)) < 0.04)
        #expect(abs(found.box.midY - 66.0 / Double(h)) < 0.06)
        #expect(found.score > 0.45)

        // 3. Box-to-box silhouette warp shifts mask cleanly onto the new box.
        let warped = ClickROIVideoTracker.warpMaskByBox(mask0, width: w, height: h, from: appearance.anchorBox, to: found.box)
        let warpedBounds = try #require(ClickROIVideoTracker.tightBoundsAndArea(of: warped, width: w, height: h))
        #expect(abs(warpedBounds.box.midX - found.box.midX) < 0.02)
        #expect(abs(warpedBounds.box.midY - found.box.midY) < 0.02)

        // 4. When the target leaves the frame, background scores well below the occlusion gate
        //    so DirectionalPass drops the stale Vision box and emits an empty mask (no ghost blob).
        let emptyBgFrame = makeFrame(beeX: nil, beeY: nil)
        let bgScore = appearance.scoreBox(appearance.anchorBox, in: emptyBgFrame, width: w, height: h)
        #expect(bgScore < 0.24)
        let bgSearch = appearance.searchLocal(
            in: emptyBgFrame,
            width: w,
            height: h,
            predictedCenter: CGPoint(x: 120.0 / Double(w), y: 90.0 / Double(h)),
            referenceBox: appearance.anchorBox,
            searchRadiusNorm: 0.25
        )
        #expect(bgSearch == nil || bgSearch!.score < 0.32)
    }
}

private struct MovingBoxStubProvider: SmartMatteProvider {
    func modelID(kind: SmartMaskKind, instances: [Int]?) -> String { "stub.moving-box" }
    func modelVersion(kind: SmartMaskKind, instances: [Int]?) -> String { "v1" }

    func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage) throws -> SmartMatteResult {
        let w = image.width
        let h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 6..<min(h, 30) {
            for x in 10..<min(w, 40) {
                pixels[y * w + x] = 255
            }
        }
        let stats = SmartMatteResult.measure(gray8: pixels)
        guard let cg = SmartMatteResult.makeGray8Image(pixels: pixels, width: w, height: h) else {
            throw LuttyError.message("Could not build stub matte.")
        }
        return SmartMatteResult(image: cg, instanceCount: 1, coverage: stats.coverage, isEmpty: stats.isEmpty)
    }
}

@Suite(.mediaTest, .tags(.media), .timeLimit(.minutes(2)))
struct SmartMaskTrackingMediaTests {
    @Test func videoTrackingDetectsCutPersistsPackAndWarnsInExportPlan() async throws {
        let dir = try makeTempDir("lutty-smart-mask-track-media")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 20 frames @ 20fps (1.0 s): frames 0..9 dark blue, frames 10..19 bright warm yellow -> clean hard cut at t=0.5s.
        let clipURL = dir.appending(path: "two-shot.mp4")
        try await writeTestVideo(
            to: clipURL,
            width: 64,
            height: 36,
            frameRate: FrameRate(numerator: 20, denominator: 1),
            frameCount: 20,
            colorForPixel: { frameIndex, _, _ in
                frameIndex < 10 ? (15, 25, 70) : (240, 220, 140)
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let stub = MovingBoxStubProvider()
        let resolver = SmartMaskResolver(provider: stub, cache: cache)

        let config = SmartMaskConfig(kind: .subject, sourceTime: 0.1)
        var layer = StyleLayerDecision(name: "Warm Subject", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(config, to: &layer)
        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]

        // 1. Export plan warns about untracked video smart mask.
        let exportOut = dir.appending(path: "out.mp4")
        let plan = try await ProductionExport.plan(
            source: clipURL, grade: grade, destination: exportOut,
            preset: "custom", aspect: "keep", settings: ["format": "mp4"]
        )
        #expect(plan.warnings.contains(where: { $0.contains("untracked segments") }))

        // 2. Segment tracking anchored at t=0.1s stops at the hard cut (~0.5s) and records the cut timestamp.
        let segResult = try await SmartMaskTracker.track(
            config: config, source: clipURL, grade: grade, scope: .segment,
            anchorSourceTime: 0.1, cache: cache, scheduler: scheduler, visionProvider: stub
        )
        #expect(segResult.framesTracked >= 8 && segResult.framesTracked <= 12)
        #expect(!segResult.cutsDetected.isEmpty)
        #expect(segResult.cacheBytes > 0)

        // 3. Clip tracking covers the full clip and detects the hard cut around t=0.5s.
        let clipResult = try await SmartMaskTracker.track(
            config: config, source: clipURL, grade: grade, scope: .clip,
            anchorSourceTime: 0.1, cache: cache, scheduler: scheduler, visionProvider: stub
        )
        #expect(clipResult.framesTracked == 20)
        #expect(clipResult.cutsDetected.contains(where: { abs($0 - 0.5) <= 0.12 }))

        // 4. SmartMaskResolver automatically attaches the cached track onto SmartMatte.
        let resolved = try await resolver.matte(for: config, source: clipURL, grade: grade)
        #expect(resolved.track != nil)
        #expect(resolved.track?.frameCount == 20)

        // 5. Splitting the timeline AFTER tracking does NOT invalidate the source-space .lmask cache key.
        var splitGrade = grade
        _ = splitGrade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: CMTime(value: 1, timescale: 1))
        let afterSplit = try await resolver.matte(for: config, source: clipURL, grade: splitGrade)
        #expect(afterSplit.track != nil)
        #expect(afterSplit.track?.frameCount == 20)
    }

    @Test func trackClickEndToEndWithMockSAM2CoversKeyframesFlowWarpCutStopAndSegmentMerge() async throws {
        let dir = try makeTempDir("lutty-click-track-e2e")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 16 frames @ 16fps (1.0 s):
        // Frames 0..7: textured moving bright square shifting (+2, +1) px/frame on static textured background.
        // Frames 8..15: hard cut to bright solid warm scene.
        let clipURL = dir.appending(path: "click-two-shot.mp4")
        try await writeTestVideo(
            to: clipURL,
            width: 64,
            height: 36,
            frameRate: FrameRate(numerator: 16, denominator: 1),
            frameCount: 16,
            colorForPixel: { frameIndex, x, y in
                if frameIndex < 8 {
                    let sqX = 8 + frameIndex * 2
                    let sqY = 6 + frameIndex
                    if x >= sqX && x < sqX + 18 && y >= sqY && y < sqY + 14 {
                        let c = ((x - sqX) / 2 + (y - sqY) / 2) % 2 == 0
                        return c ? (240, 220, 60) : (180, 140, 200)
                    }
                    let bg: UInt8 = ((x / 4 + y / 4) % 2 == 0) ? 20 : 65
                    return (bg, bg, bg)
                } else {
                    return (235, 225, 195)
                }
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let backend = MockSAM2Backend()
        let samProvider = SAM2MatteProvider(backend: backend)

        let prompt = SmartMaskPrompt(kind: .point(x: 17.0 / 64.0, y: 13.0 / 36.0, positive: true), sourceTime: 0.0)
        let config = SmartMaskConfig(kind: .click, sourceTime: 0.0, prompts: [prompt])
        var layer = StyleLayerDecision(name: "Click Object", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(config, to: &layer)
        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]

        // Track shot 1 anchored at t=0: stops at the hard cut (~0.5s), runs SAM keyframes (at least anchor + re-prompt)
        // and flow-warps intermediate frames.
        let shot1 = try await SmartMaskTracker.track(
            config: config, source: clipURL, grade: grade, scope: .segment,
            anchorSourceTime: 0.0, cache: cache, scheduler: scheduler, samProvider: samProvider
        )
        #expect(shot1.framesTracked >= 6 && shot1.framesTracked <= 9, "Expected shot 1 frames, got \(shot1.framesTracked)")
        #expect(!shot1.cutsDetected.isEmpty, "Expected cut detection at t~0.5s")
        #expect(backend.decodeCount >= 2, "Expected anchor + at least one keyframe re-prompt, got \(backend.decodeCount)")
        #expect(backend.decodeCount < shot1.framesTracked, "Expected intermediate frames to be flow-warped without SAM")

        // Re-tracking shot 2 at t=0.75 merges shot 2 into the same pack while preserving shot 1 frames!
        let merged = try await SmartMaskTracker.track(
            config: config, source: clipURL, grade: grade, scope: .segment,
            anchorSourceTime: 0.75, cache: cache, scheduler: scheduler, samProvider: samProvider,
            forceRetrack: true
        )
        #expect(merged.framesTracked > shot1.framesTracked, "Expected merged pack to preserve shot 1 + add shot 2")
        #expect(merged.handle.covers(sourceSeconds: 0.0))
        #expect(merged.handle.covers(sourceSeconds: 0.75))
    }

    @Test func emptyAnchorTrackedVideoRendersNonEmptyFramesAndExportsCleanly() async throws {
        let dir = try makeTempDir("lutty-empty-anchor-track")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 12 frames @ 12fps (1.0 s): frame 0..2 dark, frames 3..11 bright red.
        let clipURL = dir.appending(path: "empty-anchor.mp4")
        try await writeTestVideo(
            to: clipURL,
            width: 64,
            height: 36,
            frameRate: FrameRate(numerator: 12, denominator: 1),
            frameCount: 12,
            colorForPixel: { frameIndex, _, _ in
                frameIndex < 3 ? (10, 10, 10) : (220, 60, 50)
            }
        )

        // Provider returns an EMPTY matte on dark frames (frame 0..2) and a non-empty center box on bright frames (3..11).
        struct BrightnessGatedStub: SmartMatteProvider {
            func modelID(kind: SmartMaskKind, instances: [Int]?) -> String { "stub.brightness-gated" }
            func modelVersion(kind: SmartMaskKind, instances: [Int]?) -> String { "v1" }
            func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage) throws -> SmartMatteResult {
                let w = image.width, h = image.height
                let sig = MaskCutDetector.signature(for: image)
                if (sig?.meanLuma ?? 0) < 0.15 {
                    return try SmartMatteResult.empty(width: w, height: h)
                }
                var pixels = [UInt8](repeating: 0, count: w * h)
                for y in 6..<min(h, 30) {
                    for x in 10..<min(w, 54) {
                        pixels[y * w + x] = 255
                    }
                }
                let stats = SmartMatteResult.measure(gray8: pixels)
                let cg = SmartMatteResult.makeGray8Image(pixels: pixels, width: w, height: h)!
                return SmartMatteResult(image: cg, instanceCount: 1, coverage: stats.coverage, isEmpty: false)
            }
        }

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let provider = BrightnessGatedStub()
        let resolver = SmartMaskResolver(provider: provider, cache: cache, scheduler: scheduler)

        let config = SmartMaskConfig(kind: .subject, sourceTime: 0.0)
        var layer = StyleLayerDecision(name: "Mono Subject", styleKey: "mono", strength: 1.0)
        SmartMaskEditing.apply(config, to: &layer)
        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]

        // Single-frame anchor at t=0 is empty.
        let anchorOnly = try await resolver.matte(for: config, source: clipURL, grade: grade)
        #expect(anchorOnly.isEmpty)

        // Track full clip: frames 3..11 are non-empty.
        let tracked = try await resolver.track(
            config: config, source: clipURL, grade: grade, scope: .clip, anchorSourceTime: 0.0
        )
        #expect(tracked.framesTracked == 12)

        // SmartMaskResolver.resolve attaches the track with isEmpty == false (NOT anchor's isEmpty == true).
        let resolvedGrade = try await resolver.resolve(grade, source: clipURL)
        let attachedMatte = try #require(resolvedGrade.smartMattes.matte(for: config))
        #expect(attachedMatte.track != nil)
        #expect(!attachedMatte.isEmpty)

        // Rendering at t=0.6s applies the Mono style layer inside the tracked mask!
        let engine = GradeEngine()
        let frameTimeline = try await VideoFrameTimeline.load(from: clipURL)
        let frameLater = try await frameTimeline.frame(at: 0.6, input: .display).image
        let unmasked = engine.render(frameLater, with: Grade(), at: 0.6)
        let masked = engine.render(frameLater, with: resolvedGrade, at: 0.6)
        let centerDiff = ViewerParityFixtures.maximumDifference(
            unmasked, masked, in: CGRect(x: 16, y: 10, width: 32, height: 16), engine: engine
        )
        #expect(centerDiff > 0.1, "Expected tracked non-empty frame at t=0.6s to render despite empty anchor, diff=\(centerDiff)")

        // ProductionExport.runVerified succeeds without falsely warning "found no subject".
        let exportURL = dir.appending(path: "out-tracked.mp4")
        let published = try await SmartMaskResolver.$override.withValue(resolver) {
            try await ProductionExport.runVerified(
                source: clipURL, grade: grade, destination: exportURL,
                preset: "custom", aspect: "keep", includeLocation: false, settings: ["format": "mp4"]
            )
        }
        #expect(!published.warnings.contains(where: { $0.contains("found no subject") }))
    }

    @Test func opticalFlowBackwardWarpAndPromptPropagationAlignShiftedSquare() throws {
        let w = 64
        let h = 36
        func makeSquareFrame(sqX: Int, sqY: Int) throws -> CGImage {
            try makeSyntheticRGBImage(width: w, height: h) { x, y in
                let inSq = x >= sqX && x < sqX + 18 && y >= sqY && y < sqY + 14
                if inSq {
                    let c = ((x - sqX) / 2 + (y - sqY) / 2) % 2 == 0
                    return c ? (240, 220, 60) : (180, 140, 200)
                }
                let bg: UInt8 = ((x / 4 + y / 4) % 2 == 0) ? 20 : 70
                return (bg, bg, bg)
            }
        }
        let prevImg = try makeSquareFrame(sqX: 14, sqY: 6)
        let currImg = try makeSquareFrame(sqX: 22, sqY: 10) // shifted (+8, +4)

        let fwdFlow = try #require(MaskOpticalFlow.computeFlow(from: prevImg, to: currImg))
        let bwdFlow = try #require(MaskOpticalFlow.computeFlow(from: currImg, to: prevImg))

        // Verify empirical vector sign & magnitude: forward flow at prev center (~(23,13)) points (+8, +4);
        // backward flow at curr center (~(31,17)) points (-8, -4).
        let (fdx, fdy) = fwdFlow.sampleDisplacement(atPixelX: 23, y: 13, imageWidth: w, imageHeight: h)
        let (bdx, bdy) = bwdFlow.sampleDisplacement(atPixelX: 31, y: 17, imageWidth: w, imageHeight: h)
        #expect(fdx > 6.0 && fdx < 10.0, "Expected forward dx ~ +8, got \(fdx)")
        #expect(fdy > 2.5 && fdy < 5.5, "Expected forward dy ~ +4, got \(fdy)")
        #expect(bdx < -6.0 && bdx > -10.0, "Expected backward dx ~ -8, got \(bdx)")
        #expect(bdy < -2.5 && bdy > -5.5, "Expected backward dy ~ -4, got \(bdy)")

        var prevMask = [UInt8](repeating: 0, count: w * h)
        var expectedCurrMask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                if x >= 14 && x < 32 && y >= 6 && y < 20 { prevMask[y * w + x] = 255 }
                if x >= 22 && x < 40 && y >= 10 && y < 24 { expectedCurrMask[y * w + x] = 255 }
            }
        }

        let warped = MaskOpticalFlow.warpMask(
            prevMask, width: w, height: h, backwardFlow: bwdFlow, forwardFlow: fwdFlow
        )
        let iou = MaskOpticalFlow.maskIoU(warped, expectedCurrMask)
        #expect(iou > 0.85, "Expected backward-warped mask IoU > 0.85, got \(iou)")

        // Prompt warping from prev -> curr aligns with shifted square center (~(31, 17)).
        let centerPrompt = SmartMaskPrompt(kind: .point(x: 23.5 / Double(w), y: 13.5 / Double(h), positive: true))
        let warpedPrompts = MaskOpticalFlow.warpPrompts(
            [centerPrompt], forward: fwdFlow, backward: bwdFlow, width: w, height: h
        )
        #expect(warpedPrompts.survivalFraction == 1.0)
        guard case .point(let wx, let wy, true)? = warpedPrompts.prompts.first?.kind else {
            Issue.record("Expected warped positive point prompt")
            return
        }
        #expect(abs(wx * Double(w) - 31.5) < 1.5, "Expected warped prompt x ~ 31.5, got \(wx * Double(w))")
        #expect(abs(wy * Double(h) - 17.5) < 1.5, "Expected warped prompt y ~ 17.5, got \(wy * Double(h))")
    }
}
