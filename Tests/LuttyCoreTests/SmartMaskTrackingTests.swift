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

    var modelID: String { "mock.sam2.1-small" }
    var encodeCount: Int { lock.withLock { _encodeCount } }
    var decodeCount: Int { lock.withLock { _decodeCount } }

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
        lock.withLock { _decodeCount += 1 }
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

    @Test func aCutIsToldApartFromMovementAndASingleFlash() throws {
        func signature(_ draw: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> MaskCutDetector.Signature {
            try #require(MaskCutDetector.signature(for: makeSyntheticRGBImage(width: 64, height: 36, draw: draw)))
        }
        let dark = try signature { _, _ in (20, 35, 80) }
        let warm = try signature { _, _ in (240, 210, 150) }
        let flash = try signature { _, _ in (250, 250, 250) }
        let red = try signature { _, _ in (255, 0, 0) }
        let blue = try signature { _, _ in (0, 0, 255) }
        #expect(MaskCutDetector.isCut(dark, warm))
        #expect(MaskCutDetector.isCut(red, blue), "A cut between colours of similar brightness")

        // One white frame in a shot is not a cut. A new picture that stays is.
        #expect(MaskCutDetector.isCut(dark, flash))
        #expect(!MaskCutDetector.isConfirmedCut(before: dark, spike: flash, after: dark))
        #expect(MaskCutDetector.isConfirmedCut(before: dark, spike: warm, after: warm))

        // A picture that moves by 2 pixels a frame never counts as a cut.
        let panned = try (0..<10).map { frame in
            try signature { x, y in (UInt8(60 + ((x + frame * 2) % 64) * 120 / 64), UInt8(80 + y * 100 / 36), 120) }
        }
        for (frame, pair) in zip(panned, panned.dropFirst()).enumerated() {
            #expect(!MaskCutDetector.isCut(pair.0, pair.1), "Between frames \(frame) and \(frame + 1)")
        }
    }

    @Test func timelineTimeMapAlignsTrackedFramesAcrossCutsFreezesAndSpeedChanges() throws {
        let dir = try makeTempDir("lutty-lmask-timemap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let width = 32
        let height = 18
        // Encode the source frame index directly into pixel[0] of a 2 s clip @ 30fps. The object is lost after frame 39
        // and found again at frame 48. The camera then slows down to one frame in four.
        let tracked = Array(0...39) + [48, 49, 50, 54, 58]
        var frames: [MaskTrackFrameInput] = []
        for idx in tracked {
            let val = UInt8(min(255, idx * 4))
            frames.append(MaskTrackFrameInput(
                pts: CMTime(value: CMTimeValue(idx), timescale: 30),
                pixels: [UInt8](repeating: val, count: width * height)
            ))
        }
        let packURL = dir.appending(path: "timemap.lmask")
        try MaskTrackStore.writePack(
            to: packURL, width: width, height: height,
            frames: frames, cuts: [], coverage: [MaskTrackRange(start: 0, end: 39.0 / 30.0), MaskTrackRange(start: 48.0 / 30.0, end: 58.0 / 30.0)]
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

        // 6. While the object is lost there is no mask. The length of the gap must not widen the search for the nearest
        //    frame, or the last mask stays on screen. One and a half frames on either side are still bridged.
        func shows(_ frame: Int) -> Bool { handle.frame(atSourceTime: CMTime(value: CMTimeValue(frame), timescale: 30)) != nil }
        for frame in tracked { #expect(shows(frame), "Frame \(frame) is tracked") }
        for frame in 41...46 { #expect(!shows(frame), "The object is lost at frame \(frame)") }
        // Where frames are further apart, so is the reach of each.
        #expect(shows(56))
        #expect(matte.resolvedImage(atEditedTime: 43.0 / 30, timeline: TimelineEdits()) == nil)

        // 7. Rewriting a mask track pack with the same key must not serve stale frames from MaskTrackFrameCache.
        let sharedCache = MaskTrackFrameCache(maxFramesPerTrack: 8, maxTotalBytes: 1024 * 1024)
        let rewriteURL = dir.appending(path: "rewrite.lmask")
        try MaskTrackStore.writePack(
            to: rewriteURL, width: width, height: height,
            frames: [MaskTrackFrameInput(pts: .zero, pixels: [UInt8](repeating: 40, count: width * height))],
            cuts: [], coverage: [MaskTrackRange(start: 0, end: 1)]
        )
        let firstHandle = try MaskTrackStore.open(fileURL: rewriteURL, key: "same-key", frameCache: sharedCache)
        let firstImg = try #require(firstHandle.decodeFrame(at: 0))
        #expect(try #require(SmartMatteRefinement.extractGray8(from: firstImg)).first == 40)

        try MaskTrackStore.writePack(
            to: rewriteURL, width: width, height: height,
            frames: [MaskTrackFrameInput(pts: .zero, pixels: [UInt8](repeating: 200, count: width * height))],
            cuts: [], coverage: [MaskTrackRange(start: 0, end: 1)]
        )
        let secondHandle = try MaskTrackStore.open(fileURL: rewriteURL, key: "same-key", frameCache: sharedCache)
        let secondImg = try #require(secondHandle.decodeFrame(at: 0))
        #expect(try #require(SmartMatteRefinement.extractGray8(from: secondImg)).first == 200)
        // The older handle still reads its own pack's frame without cross-poisoning.
        let firstAgain = try #require(firstHandle.decodeFrame(at: 0))
        #expect(try #require(SmartMatteRefinement.extractGray8(from: firstAgain)).first == 40)
        #expect(sharedCache.frameCount(forTrack: "same-key") == 2)
        sharedCache.removeAll(forTrack: "same-key")
        #expect(sharedCache.frameCount(forTrack: "same-key") == 0)
    }

    @Test func guidedFilterAndBrushOverSmartMaskOrderAndParity() throws {
        let width = 64
        let height = 36

        // A red and a green half of the same brightness: only the colour shows where the edge is.
        func halves(edge: Int, _ left: (UInt8, UInt8, UInt8), _ right: (UInt8, UInt8, UInt8)) throws -> CGImage {
            try makeSyntheticRGBImage(width: width, height: height) { x, _ in x < edge ? left : right }
        }
        let guide = try halves(edge: 32, (220, 48, 48), (48, 112, 48))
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

        // The mask snaps to the edge, by the same amount on the GPU and the CPU.
        let engine = GradeEngine()
        let gpu = MaskEdgeRefinement.applyGPUGuidedFilter(
            matte: CIImage(cgImage: softCG, options: [.colorSpace: NSNull()]), guide: CIImage(cgImage: guide), radius: 4, epsilon: 1e-3
        )
        let gpuRow = ViewerParityFixtures.pixels(gpu, in: CGRect(x: 0, y: 18, width: width, height: 1), engine: engine)
        let softStep = Int(softPixels[18 * width + 30]) - Int(softPixels[18 * width + 34])
        let cpuStep = Int(guidedPixels[18 * width + 30]) - Int(guidedPixels[18 * width + 34])
        let gpuStep = Int(((gpuRow[30].x - gpuRow[34].x) * 255).rounded())
        #expect(cpuStep > softStep + 30)
        #expect(gpuStep > softStep + 30)
        #expect(abs(gpuStep - cpuStep) < 35)

        // A saved result is not reused for a picture whose edge is somewhere else, nor are strokes painted over it.
        let sharedKey = "shared-guided-key-\(UUID().uuidString)"
        let dab = StyleBrushStroke(points: [StyleMaskPoint(x: 0.1, y: 0.5)], radius: 0.08, hardness: 1.0, erases: false)
        let refined = try [28, 36].map { edge in
            let result = try #require(MaskEdgeRefinement.refinedWithTag(
                softCG, cacheKey: sharedKey, refinement: SmartMaskRefinement(fineEdges: true),
                guide: halves(edge: edge, (245, 245, 245), (15, 15, 15))
            ))
            let painted = try #require(MaskEdgeRefinement.compositeBrushStrokes([dab], over: result.image, cacheKey: "layer|\(result.cacheTag)"))
            return try [result.image, painted].map { try #require(SmartMatteRefinement.extractGray8(from: $0)) }
        }
        #expect(refined[0][0] != refined[1][0])
        #expect(refined[0][1] != refined[1][1])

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

        // In a log clip the picture that guides the edge changes with the exposure. The viewer, which has already
        // refined this mask at another exposure, still matches an export that starts afresh.
        let logSource = CIImage(cgImage: try halves(edge: 28, (245, 245, 245), (15, 15, 15)))
        var glow = StyleLayerDecision(name: "Warm Glow", styleKey: "warm", strength: 1.0, texture: StyleTexture(glow: 0.8))
        SmartMaskEditing.apply(config, to: &glow)
        func logGrade(exposure: Double, matteKey: String) -> Grade {
            var grade = Grade()
            grade.input = .slog3Cine
            grade.autoMode = .off
            grade.picture.exposure = exposure
            grade.styleLayers = [glow]
            grade.smartMattes.insert(
                SmartMatte(key: matteKey, image: softCG, instanceCount: 1, coverage: 0.5, isEmpty: false), for: config.identity
            )
            return grade
        }
        let warmKey = "log-warm-\(UUID().uuidString)"
        let views = [0, 1.5].map { exposure in
            ViewerRenderFrame(
                source: logSource, grade: logGrade(exposure: exposure, matteKey: warmKey), time: nil, bounds: logSource.extent,
                zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
            ).image(using: engine)
        }
        #expect(ViewerParityFixtures.maximumDifference(views[0], views[1], in: logSource.extent, engine: engine) > 0.05)
        let cold = ProductionExport.render(
            logSource, plan: plan, grade: logGrade(exposure: 1.5, matteKey: "log-cold-\(UUID().uuidString)"), engine: engine, opaque: true
        )
        #expect(ViewerParityFixtures.maximumDifference(views[1], cold, in: logSource.extent, engine: engine) <= 0.002)

        // Strokes painted where the model found nothing make a mask of their own.
        var painted = StyleLayerDecision(name: "Brushed Over Empty", styleKey: "warm", strength: 1.0, strokes: [paintStroke])
        let plainConfig = SmartMaskConfig(kind: .subject)
        SmartMaskEditing.apply(plainConfig, to: &painted)
        var emptySet = SmartMatteSet()
        emptySet.insert(SmartMatte(key: "empty-base", image: try SmartMatteResult.empty(width: width, height: height).image,
                                   instanceCount: 0, coverage: 0, isEmpty: true), for: plainConfig.identity)
        guard case .mask = GradeEngine.coverage(of: painted, extent: logSource.extent, mattes: emptySet) else {
            Issue.record("Strokes over an empty mask are not drawn")
            return
        }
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

    /// Tracking backwards reads the clip in windows of up to 64 frames, which are too few for a window of 120 frames a second.
    @Test func trackingBackwardsNarrowsAWindowUntilItReachesTheTop() {
        let frame = 1.0 / 120
        #expect(!SmartMaskTracker.backwardChunkNeedsNarrowing(decodedCount: 10, maxFrames: 64, lastDecodedPTS: 2, chunkEnd: 2))
        var start = 0.0
        for _ in 0..<12 {
            let last = start + 63 * frame
            guard SmartMaskTracker.backwardChunkNeedsNarrowing(decodedCount: 64, maxFrames: 64, lastDecodedPTS: last, chunkEnd: 2) else { break }
            let narrowed = SmartMaskTracker.narrowedChunkStart(chunkStart: start, chunkEnd: 2, lastDecodedPTS: last)
            #expect(narrowed > start && narrowed <= last + 1e-9, "The next window starts at \(narrowed), after \(start)...\(last)")
            start = narrowed
        }
        #expect(start + 64 * frame >= 1.99)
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

@Suite(.mediaTest, .tags(.media), .timeLimit(.minutes(2)))
struct SmartMaskTrackingMediaTests {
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
                        // No repeats, so there is only one way the pattern can have moved.
                        let c = ((x - sqX) * (y - sqY) / 7 + (x - sqX) / 5) % 2 == 0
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

        // The mask moves with the square, on the frames in between too.
        for frame in 0..<7 {
            let image = try #require(shot1.handle.frame(atSourceTime: CMTime(value: CMTimeValue(frame), timescale: 16)), "Frame \(frame)")
            let mask = try #require(SmartMatteRefinement.extractGray8(from: image))
            let inside = mask.indices.filter { mask[$0] > 127 }
            let x = Double(inside.map { $0 % 64 }.reduce(0, +)) / Double(max(1, inside.count))
            let y = Double(inside.map { $0 / 64 }.reduce(0, +)) / Double(max(1, inside.count))
            #expect(abs(x - Double(17 + frame * 2)) < 3.5 && abs(y - Double(13 + frame)) < 3.5, "Frame \(frame): \(x), \(y)")
        }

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

        // Until it is tracked, the export says so.
        let exportURL = dir.appending(path: "out-tracked.mp4")
        func planned() async throws -> [String] {
            try await SmartMaskResolver.$override.withValue(resolver) {
                try await ProductionExport.plan(source: clipURL, grade: grade, destination: exportURL,
                                                preset: "custom", aspect: "keep", settings: ["format": "mp4"]).warnings
            }
        }
        #expect(try await planned().contains { $0.contains("untracked segments") })

        // Track full clip: frames 3..11 are non-empty.
        let tracked = try await resolver.track(
            config: config, source: clipURL, grade: grade, scope: .clip, anchorSourceTime: 0.0
        )
        #expect(tracked.framesTracked == 12)
        #expect(tracked.cutsDetected.contains { abs($0 - 0.25) <= 0.09 }, "\(tracked.cutsDetected)")
        #expect(tracked.cacheBytes > 0)
        #expect(try await !planned().contains { $0.contains("untracked segments") })

        // The track belongs to the file, so cutting the clip up afterwards keeps it.
        var split = grade
        _ = split.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: CMTime(value: 1, timescale: 1))
        #expect(try await resolver.matte(for: config, source: clipURL, grade: split).track?.frameCount == 12)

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
        let published = try await SmartMaskResolver.$override.withValue(resolver) {
            try await ProductionExport.runVerified(
                source: clipURL, grade: grade, destination: exportURL,
                preset: "custom", aspect: "keep", includeLocation: false, settings: ["format": "mp4"]
            )
        }
        #expect(!published.warnings.contains(where: { $0.contains("found no subject") }))
        // The subject isn't there for the first quarter of a second, and both the plan and the export say when.
        let away = "Layer 1 Subject mask finds no subject from 0:00.0 to 0:00.3; the layer is not applied there."
        #expect(published.warnings == [away])
        #expect(try await planned() == [away])
        func warnings(_ change: (inout Grade) throws -> Void) async throws -> [String] {
            var changed = grade
            try change(&changed)
            let planned = changed
            return try await SmartMaskResolver.$override.withValue(resolver) {
                try await ProductionExport.plan(source: clipURL, grade: planned, destination: exportURL,
                                                preset: "custom", aspect: "keep", settings: ["format": "mp4"]).warnings
            }
        }
        // Erasing adds nothing to an empty mask, but painting does. A layer that starts later has no gap.
        let point = StyleMaskPoint(x: 0.5, y: 0.5)
        #expect(try await warnings { $0.styleLayers[0].strokes = [StyleBrushStroke(points: [point], radius: 0.2, erases: true)] } == [away])
        #expect(try await warnings { $0.styleLayers[0].strokes = [StyleBrushStroke(points: [point], radius: 0.2)] } == [])
        #expect(try await warnings { $0.styleLayers[0].startTime = 0.25 } == [])
        // A crossfade shows frames beyond both sides of its cut, so those need tracking too.
        var crossfade = TimelineEdits()
        let secondShot = crossfade.split(at: 0.5, sourceDuration: 1)
        let second = try #require(secondShot)
        crossfade.setTransition(TimelineTransition(incomingSectionID: second, duration: 0.2))
        let shown = crossfade.timeMap(sourceDuration: CMTime(value: 1, timescale: 1)).shownSourceRanges(excluding: [])
        #expect(shown.map(\.end).first.map { abs($0 - 0.6) < 0.01 } == true, "\(shown)")
        #expect(shown.map(\.start).last.map { abs($0 - 0.4) < 0.01 } == true, "\(shown)")

        // A late-starting picture track (frames only on 0.4...1.0) is neither untracked nor falsely blank before 0.4.
        let lateShown = TimelineEdits().timeMap(sourceDuration: CMTime(value: 1, timescale: 1))
            .shownSourceRanges(excluding: [], within: MaskTrackRange(start: 0.4, end: 1.0))
        #expect(lateShown.count == 1 && abs(lateShown[0].start - 0.4) < 1e-6 && abs(lateShown[0].end - 1.0) < 1e-6)
        let lateFrames = (4...9).map { idx in
            MaskTrackStore.compressFrame(
                pts: CMTime(value: CMTimeValue(idx), timescale: 10),
                shotIndex: 0,
                pixels: [UInt8](repeating: 255, count: 16 * 16)
            )
        }
        let lateKey = try AnalysisCacheKey(
            source: try #require(SourceFingerprint(clipURL)),
            featureID: "smartMask.lateStartTest",
            modelID: "test",
            modelVersion: "1",
            parameters: "late",
            schemaVersion: 1
        )
        let lateTrack = try MaskTrackStore.saveCompressed(
            width: 16, height: 16, frames: lateFrames, cuts: [],
            coverage: [MaskTrackRange(start: 0.0, end: 1.0)],
            for: lateKey, cache: cache
        )
        #expect(lateTrack.covers(rangeStart: 0.0, rangeEnd: 1.0))
        let lateCoverage = MaskCoverage(track: lateTrack, excluded: [], timeline: TimelineEdits(), duration: 1.0)
        #expect(lateCoverage.missing.isEmpty && !lateCoverage.isEmpty)

        // Cut down to the three dark frames, the same track finds nothing that the export shows, as in a photo without
        // a subject.
        var dark = grade
        let bright = dark.timeline.split(at: 0.25, sourceDuration: 1)
        try #require(dark.timeline.delete(segmentID: try #require(bright), sourceDuration: 1) == true)
        let darkGrade = dark
        #expect(try await warnings { $0 = darkGrade } == ["Layer 1 Subject mask found no subject; the layer is not applied."])
        let empty = try await SmartMaskResolver.$override.withValue(resolver) {
            try await ProductionExport.runVerified(
                source: clipURL, grade: darkGrade, destination: dir.appending(path: "out-dark.mp4"),
                preset: "custom", aspect: "keep", includeLocation: false, settings: ["format": "mp4"]
            )
        }
        #expect(empty.warnings.contains("Layer 1 Subject mask found no subject; the layer is not applied."), "\(empty.warnings)")

        // The file itself is black and white inside the mask and red outside it.
        let exported = try await VideoFrameTimeline.load(from: exportURL).frame(at: 0.6, input: .display).image
        let pixels = RenderedPixels(exported, canvas: CGRect(x: 0, y: 0, width: 64, height: 36), engine: engine)
        #expect(abs(pixels[0.5, 0.5].r - pixels[0.5, 0.5].g) < 25, "Inside: \(pixels[0.5, 0.5])")
        #expect(pixels[0.05, 0.05].r - pixels[0.05, 0.05].g > 80, "Outside: \(pixels[0.05, 0.05])")
    }
}
