import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private actor StubObjectSAM2Backend: SAM2InferenceBackend {
    nonisolated let modelID: String
    private let shouldThrow: Bool
    private var decodeCount = 0
    private var lastTokens: [SAM2PromptToken] = []

    init(modelID: String = "stub.sam2.1", shouldThrow: Bool = false) {
        self.modelID = modelID
        self.shouldThrow = shouldThrow
    }

    func currentModelVersion() async -> String {
        "stub-v1"
    }

    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        if shouldThrow {
            throw LuttyError.message("Stub SAM 2.1 model unavailable.")
        }
        return SAM2EncodedImage(
            imageWidth: image.width,
            imageHeight: image.height,
            modelVersion: "stub-v1"
        )
    }

    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        if shouldThrow {
            throw LuttyError.message("Stub SAM 2.1 model unavailable.")
        }
        decodeCount += 1
        lastTokens = tokens
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        for y in (targetHeight / 4)..<(targetHeight * 3 / 4) {
            for x in (targetWidth / 4)..<(targetWidth * 3 / 4) {
                pixels[y * targetWidth + x] = 255
            }
        }
        let stats = SmartMatteResult.measure(gray8: pixels)
        guard let image = SmartMatteResult.makeGray8Image(pixels: pixels, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build stub SAM matte.")
        }
        return SmartMatteResult(
            image: image,
            instanceCount: 1,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty
        )
    }

    func stats() -> (decodes: Int, lastTokens: [SAM2PromptToken]) {
        (decodeCount, lastTokens)
    }
}

/// Deterministic SAM 2.1 stub that draws a crisp binary matte matching the prompted `.box`
/// (or a small square around the first positive point) with zero Core ML / model dependency.
private actor BoxGuidedObjectSAM2Backend: SAM2InferenceBackend {
    nonisolated let modelID: String

    init(modelID: String = "stub.object-sam2.1") {
        self.modelID = modelID
    }

    func currentModelVersion() async -> String {
        "stub-box-v1"
    }

    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        return SAM2EncodedImage(
            imageWidth: image.width,
            imageHeight: image.height,
            modelVersion: "stub-box-v1"
        )
    }

    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        let side = Double(CoreMLSAM2Backend.encoderSide)

        if let tl = tokens.first(where: { $0.label == 2.0 }),
           let br = tokens.first(where: { $0.label == 3.0 }) {
            let x0 = max(0, min(targetWidth - 1, Int((Double(tl.x) / side * Double(targetWidth)).rounded(.down))))
            let y0 = max(0, min(targetHeight - 1, Int((Double(tl.y) / side * Double(targetHeight)).rounded(.down))))
            let x1 = max(x0 + 1, min(targetWidth, Int((Double(br.x) / side * Double(targetWidth)).rounded(.up))))
            let y1 = max(y0 + 1, min(targetHeight, Int((Double(br.y) / side * Double(targetHeight)).rounded(.up))))
            for y in y0..<y1 {
                for x in x0..<x1 {
                    pixels[y * targetWidth + x] = 255
                }
            }
        } else if let pt = tokens.first(where: { $0.label == 1.0 }) ?? tokens.first {
            let cx = Int((Double(pt.x) / side * Double(targetWidth)).rounded())
            let cy = Int((Double(pt.y) / side * Double(targetHeight)).rounded())
            let r = max(2, min(targetWidth, targetHeight) / 8)
            for y in max(0, cy - r)..<min(targetHeight, cy + r) {
                for x in max(0, cx - r)..<min(targetWidth, cx + r) {
                    pixels[y * targetWidth + x] = 255
                }
            }
        }

        let stats = SmartMatteResult.measure(gray8: pixels)
        guard let image = SmartMatteResult.makeGray8Image(pixels: pixels, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build box-guided stub SAM matte.")
        }
        return SmartMatteResult(
            image: image,
            instanceCount: stats.isEmpty ? 0 : 1,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty
        )
    }

}

private final class LockedFrameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []

    func record(_ time: Double) {
        lock.withLock { times.append(time) }
    }

    func snapshot() -> [Double] {
        lock.withLock { times }
    }
}

@Suite(.serialized, .timeLimit(.minutes(2)))
struct ObjectTrackTests {
    /// A mask found on one frame, from the strokes drawn over an object.
    @Test(.tags(.media), .mediaTest) func anObjectMaskFollowsItsStrokesAndIsRememberedUntilTheyChange() async throws {
        let dir = try Self.makeTempDir("lutty-sticky-resolver")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appending(path: "still.png")
        try SmartMaskResolver.encodePNG(Self.makeSyntheticImage(width: 64, height: 36)).write(to: fileURL)

        func stroke(_ middle: StyleMaskPoint) -> StyleBrushStroke {
            StyleBrushStroke(points: [StyleMaskPoint(x: 0.3, y: 0.4), middle, StyleMaskPoint(x: 0.7, y: 0.6)], radius: 0.04)
        }
        let drawn = stroke(StyleMaskPoint(x: 0.5, y: 0.5))
        let erased = StyleBrushStroke(points: [StyleMaskPoint(x: 0.1, y: 0.1)], radius: 0.03, erases: true)
        let trackID = UUID()
        func config(name: String = "Sticky Object", strokes: [StyleBrushStroke], x: Double = 0.2,
                    refinement: SmartMaskRefinement = SmartMaskRefinement()) -> SmartMaskConfig {
            // The point stored with the keyframe is a decoy: the prompts come from the strokes.
            let keyframe = ObjectKeyframe(
                sourceTime: 1.2, seed: .stickyStroke, prompts: [SmartMaskPrompt(kind: .point(x: 0.05, y: 0.05, positive: true))],
                stickyStrokes: strokes, bounds: ObjectBox(x: x, y: 0.35, width: 0.6, height: 0.3)
            )
            return SmartMaskConfig(kind: .object, refinement: refinement, objectTrack: ObjectTrackRef(
                trackID: trackID, name: name, label: "Object 1", keyframes: [keyframe], scope: .segment
            ))
        }
        let sticky = config(strokes: [drawn, erased])

        let backend = StubObjectSAM2Backend()
        let resolver = SmartMaskResolver(samProvider: SAM2MatteProvider(backend: backend), cache: nil)
        let expected = try #require(ObjectDetectionEngine.stickyPrompts(strokes: [drawn], eraseStrokes: [erased]))
        let first = try await resolver.matteStatus(for: sticky, source: fileURL, grade: Grade())
        #expect(!first.cacheHit)
        #expect(!first.matte.isEmpty)
        #expect(first.matte.modelID == "stub.sam2.1")
        var stats = await backend.stats()
        #expect(stats.decodes == 1)
        #expect(stats.lastTokens.count == expected.prompts.reduce(0) { $0 + $1.tokenCount })
        #expect(stats.lastTokens.first?.label == 2, "The box around the strokes comes first")

        // Asking again costs nothing.
        let second = try await resolver.matteStatus(for: sticky, source: fileURL, grade: Grade())
        #expect(second.cacheHit)
        #expect(second.matte.key == first.matte.key)
        stats = await backend.stats()
        #expect(stats.decodes == 1)

        // Any change to what is masked needs a new mask, even when the strokes keep their outer box.
        // A name or an edge setting does not.
        let changed: [(String, SmartMaskConfig)] = [
            ("another path in the same box", config(strokes: [stroke(StyleMaskPoint(x: 0.4, y: 0.58)), erased])),
            ("another box", config(strokes: [drawn, erased], x: 0.3)),
            ("another kind", SmartMaskConfig(kind: .subject)),
        ]
        let renamed = config(name: "Red Car", strokes: [drawn, erased], refinement: SmartMaskRefinement(invert: true, feather: 0.2, expand: 0.05))
        try await SmartMaskResolver.$override.withValue(resolver) {
            for (name, other) in changed {
                let key = try await SmartMaskResolver.cacheKeyDigest(for: other, source: fileURL, grade: Grade())
                #expect(key != first.matte.key, "\(name)")
            }
            #expect(try await SmartMaskResolver.cacheKeyDigest(for: renamed, source: fileURL, grade: Grade()) == first.matte.key)
        }

        // Without the model the mask comes from the system's own detection.
        let failing = SmartMaskResolver(samProvider: SAM2MatteProvider(backend: StubObjectSAM2Backend(shouldThrow: true)), cache: nil)
        let fallback = try await failing.matteStatus(for: sticky, source: fileURL, grade: Grade())
        #expect(fallback.matte.modelID == ObjectDetectionEngine.fallbackModelID)
        #expect(fallback.matte.image.width == 64 && fallback.matte.image.height == 36)

        // A layer that lost its object is skipped instead of masking something else.
        let missing = SmartMaskConfig(kind: .object, objectTrack: nil)
        await #expect(throws: LuttyError.self) { try await resolver.matteStatus(for: missing, source: fileURL, grade: Grade()) }
        var grade = Grade()
        var layer = StyleLayerDecision(name: "Unbound Object", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(missing, to: &layer)
        grade.styleLayers = [layer]
        #expect(try await resolver.resolve(grade, source: fileURL).smartMattes.isEmpty)
    }
    private static func makeSyntheticImage(width: Int = 64, height: Int = 36) throws -> CGImage {
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                let inRect = x >= 16 && x < 48 && y >= 8 && y < 28
                rgba[offset] = inRect ? 220 : UInt8((x * 255) / max(1, width - 1))
                rgba[offset + 1] = inRect ? 90 : UInt8((y * 255) / max(1, height - 1))
                rgba[offset + 2] = inRect ? 60 : 128
                rgba[offset + 3] = 255
            }
        }
        let cgImage = rgba.withUnsafeMutableBytes { ptr -> CGImage? in
            guard let context = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return context.makeImage()
        }
        return try #require(cgImage)
    }

    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func rectPixels(
        width: Int,
        height: Int,
        box: ObjectBox
    ) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let x0 = max(0, min(width - 1, Int((box.x * Double(width)).rounded(.down))))
        let y0 = max(0, min(height - 1, Int((box.y * Double(height)).rounded(.down))))
        let x1 = max(x0 + 1, min(width, Int(((box.x + box.width) * Double(width)).rounded(.up))))
        let y1 = max(y0 + 1, min(height, Int(((box.y + box.height) * Double(height)).rounded(.up))))
        for y in y0..<y1 {
            for x in x0..<x1 {
                pixels[y * width + x] = 255
            }
        }
        return pixels
    }

    // MARK: (a) Translating square + 10 occluded frames + reappear + distractor rejection

    @Test(.tags(.media), .mediaTest) func translatingSquareOcclusionMarksLostGapRejectsDistractorAndResumes() async throws {
        let dir = try Self.makeTempDir("lutty-obj-track-occlusion")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 32 frames @ 20fps (1.6 s), 64x36:
        // - Target square: 12x10 px moving smoothly +1 px/frame in X along y = 6..16.
        // - Distractor square: stationary 12x10 px in bottom-right corner (x = 46..58, y = 22..32).
        // - Frames 5..14 (10 frames): opaque dark bar occludes the target square.
        // - Frames 15..24: target square reappears continuing its trajectory; default 15-frame redetect fires at frame 19.
        // - Frames 25..31: another scene, so tracking has to stop at 1.25 s.
        let w = 64
        let h = 36
        let fps = 20
        let frameCount = 32
        let cutTime = 1.25
        let clipURL = dir.appending(path: "occlusion.mp4")

        @Sendable func targetBox(atFrame idx: Int) -> ObjectBox {
            let x0 = min(w - 14, 6 + idx)
            return ObjectBox(
                x: Double(x0) / Double(w),
                y: 6.0 / Double(h),
                width: 12.0 / Double(w),
                height: 10.0 / Double(h)
            )
        }
        let distractorBox = ObjectBox(
            x: 46.0 / Double(w),
            y: 22.0 / Double(h),
            width: 12.0 / Double(w),
            height: 10.0 / Double(h)
        )

        try await writeTestVideo(
            to: clipURL,
            width: w,
            height: h,
            frameRate: FrameRate(numerator: fps, denominator: 1),
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                if frameIndex >= 25 { return (245, 225, 145) }
                // Distractor in bottom-right on all frames.
                if x >= 46 && x < 58 && y >= 22 && y < 32 {
                    return (220, 120, 240)
                }
                // Occluding vertical bar on frames 5..14.
                if frameIndex >= 5 && frameIndex <= 14 && x >= 8 && x < 28 {
                    return (10, 10, 14)
                }
                let sqX = min(w - 14, 6 + frameIndex)
                if x >= sqX && x < sqX + 12 && y >= 6 && y < 16 {
                    let checker = ((x - sqX) / 2 + (y - 6) / 2) % 2 == 0
                    return checker ? (245, 230, 80) : (235, 160, 60)
                }
                return (24, 28, 34)
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let samProvider = SAM2MatteProvider(backend: BoxGuidedObjectSAM2Backend())

        let seedBox = targetBox(atFrame: 0)
        let trackRef = ObjectTrackRef(
            name: "Yellow Square",
            label: "Object 1",
            keyframes: [ObjectKeyframe(sourceTime: 0.0, seed: .detectedBox, bounds: seedBox)],
            scope: .clip
        )
        let config = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: trackRef)
        var grade = Grade()
        grade.autoMode = .off

        let distractorPixels = Self.rectPixels(width: w, height: h, box: distractorBox)

        // 1. Seam drives low confidence on occluded frames 5..14 and provides [distractor, realTarget] on redetect.
        let resumeHooks = ObjectTrackHooks(
            trackBox: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                if idx >= 5 && idx <= 14 {
                    return (targetBox(atFrame: idx), 0.10) // occluded -> triggers Lost after 5 consecutive frames
                }
                return (targetBox(atFrame: idx), 0.92)
            },
            computeFlow: { _, _, _ in nil }, // exercise deterministic pixel-shift fallback cleanly
            redetect: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                let distractor = ObjectTrackStateMachine.RedetectCandidate(
                    box: distractorBox,
                    confidence: 0.96,
                    pixels: distractorPixels
                )
                if idx >= 15 {
                    let realBox = targetBox(atFrame: idx)
                    let realPixels = Self.rectPixels(width: w, height: h, box: realBox)
                    let real = ObjectTrackStateMachine.RedetectCandidate(
                        box: realBox,
                        confidence: 0.90,
                        pixels: realPixels
                    )
                    return [distractor, real]
                }
                return [distractor]
            }
        )

        let result = try await ObjectTracker.track(
            config: config,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            forceRetrack: true,
            hooks: resumeHooks
        )

        // Sidecar marks occluded span (frames 5..14) as Lost.
        #expect(!result.lostRanges.isEmpty)
        let occludedSidecar = result.sidecar.frames.filter { $0.time >= 5.0 / 20.0 - 0.01 && $0.time <= 14.0 / 20.0 + 0.01 }
        #expect(occludedSidecar.count == 10)
        #expect(occludedSidecar.allSatisfy { $0.state == .lost })

        // .lmask pack has ZERO frame records in the occluded span (true gap in coverage).
        let recordsInOccluded = result.handle.records.filter {
            $0.seconds >= 5.0 / 20.0 - 0.01 && $0.seconds <= 14.0 / 20.0 + 0.01
        }
        #expect(recordsInOccluded.isEmpty)
        #expect(!result.handle.covers(rangeStart: 0.0, rangeEnd: 1.20))

        // SmartMatte.resolvedImage returns nil inside the Lost span (layer inactive).
        let resolver = SmartMaskResolver(samProvider: samProvider, cache: cache, scheduler: scheduler)
        let resolvedMatte = try await resolver.matte(for: config, source: clipURL, grade: grade)
        #expect(resolvedMatte.track != nil)
        #expect(resolvedMatte.resolvedImage(atEditedTime: 0.50, timeline: TimelineEdits()) == nil)

        // Track resumed at frame 19 (15th Lost frame) onto the real square, NEVER the distractor!
        let resumedTime = 20.0 / 20.0
        let resumedResolved = try #require(resolvedMatte.resolvedImage(atEditedTime: resumedTime, timeline: TimelineEdits()))
        let resumedBytes = try #require(SmartMatteRefinement.extractGray8(from: resumedResolved.image))
        let realAt20 = targetBox(atFrame: 20)
        let realCX = Int(((realAt20.x + realAt20.width * 0.5) * Double(w)).rounded())
        let realCY = Int(((realAt20.y + realAt20.height * 0.5) * Double(h)).rounded())
        #expect(resumedBytes[realCY * w + realCX] > 200)
        // Distractor center at (52, 27) MUST remain 0.
        #expect(resumedBytes[27 * w + 52] == 0)

        // Nothing is tracked, and no mask is shown, after the cut.
        #expect(result.cutsDetected.contains { abs($0 - cutTime) <= 0.08 }, "\(result.cutsDetected)")
        #expect(result.coverage.allSatisfy { $0.end < cutTime + 1e-4 })
        #expect(result.sidecar.frames.contains { $0.state == .cut && abs($0.time - cutTime) <= 0.08 })
        #expect(result.sidecar.frames.filter { $0.time > cutTime + 0.02 }.allSatisfy { $0.state != .tracked })
        #expect(resolvedMatte.resolvedImage(atEditedTime: 1.5, timeline: TimelineEdits()) == nil)

        // The app asks the resolver, which finds the same saved track.
        let cached = try #require(await resolver.cachedMatte(for: config, source: clipURL, grade: grade))
        #expect(cached.track?.frameCount == result.handle.frameCount)

        // Sidecar lookup from AnalysisCache round-trips identically.
        let reloadedSidecar = try #require(await ObjectTracker.sidecar(
            for: config, source: clipURL, grade: grade, cache: cache, samProvider: samProvider
        ))
        #expect(reloadedSidecar == result.sidecar)

        // Tracking from the app goes the same way, and also stops at the cut.
        let again = try await resolver.track(config: config, source: clipURL, grade: grade, scope: .clip, anchorSourceTime: 0.0)
        #expect(again.cutsDetected.contains { abs($0 - cutTime) <= 0.08 })

        // 2. When ONLY the distractor is present on re-detect, the track stays Lost and NEVER binds the distractor.
        let distractorOnlyHooks = ObjectTrackHooks(
            trackBox: resumeHooks.trackBox,
            computeFlow: resumeHooks.computeFlow,
            redetect: { _, _, _ in
                [ObjectTrackStateMachine.RedetectCandidate(
                    box: distractorBox,
                    confidence: 0.98,
                    pixels: distractorPixels
                )]
            }
        )
        let stayedLost = try await ObjectTracker.track(
            config: config,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            forceRetrack: true,
            hooks: distractorOnlyHooks
        )
        #expect(stayedLost.framesTracked == 5) // only frames 0..4 before Lost
        let recordsAfterLost = stayedLost.handle.records.filter { $0.seconds >= 5.0 / 20.0 - 0.01 }
        #expect(recordsAfterLost.isEmpty)
        let tailSidecar = stayedLost.sidecar.frames.filter { $0.time >= 5.0 / 20.0 - 0.01 }
        #expect(!tailSidecar.isEmpty)
        #expect(tailSidecar.allSatisfy { $0.state != .tracked && $0.state != .occluded })
    }

    // MARK: (b) Correction at t inside interval re-propagates ONLY neighbour interval

    @Test(.tags(.media), .mediaTest) func correctionKeyframeRepropagatesOnlyNeighborIntervalBoundedByFrameCounter() async throws {
        let dir = try Self.makeTempDir("lutty-obj-track-correction")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 20 frames @ 20fps (1.0 s), 64x36: moving bright square.
        let w = 64
        let h = 36
        let fps = 20
        let frameCount = 20
        let clipURL = dir.appending(path: "correction.mp4")

        @Sendable func boxAt(frame idx: Int, yOffset: Int = 0) -> ObjectBox {
            let x0 = min(w - 14, 4 + idx * 2)
            let y0 = max(0, min(h - 12, 10 + yOffset))
            return ObjectBox(
                x: Double(x0) / Double(w),
                y: Double(y0) / Double(h),
                width: 12.0 / Double(w),
                height: 10.0 / Double(h)
            )
        }

        try await writeTestVideo(
            to: clipURL,
            width: w,
            height: h,
            frameRate: FrameRate(numerator: fps, denominator: 1),
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                let sqX = min(w - 14, 4 + frameIndex * 2)
                if x >= sqX && x < sqX + 12 && y >= 10 && y < 20 {
                    return (240, 210, 70)
                }
                return (20, 25, 35)
            }
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let scheduler = AnalysisScheduler(cache: cache, observeSystemNotifications: false)
        let samProvider = SAM2MatteProvider(backend: BoxGuidedObjectSAM2Backend())

        let trackID = UUID()
        let initialTrackRef = ObjectTrackRef(
            trackID: trackID,
            name: "Square",
            label: "Object 1",
            keyframes: [
                ObjectKeyframe(sourceTime: 0.00, seed: .detectedBox, bounds: boxAt(frame: 0)),
                ObjectKeyframe(sourceTime: 0.35, seed: .correction, bounds: boxAt(frame: 7)),
                ObjectKeyframe(sourceTime: 0.70, seed: .correction, bounds: boxAt(frame: 14)),
            ],
            scope: .clip
        )
        let initialConfig = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: initialTrackRef)
        var grade = Grade()
        grade.autoMode = .off

        let initialRecorder = LockedFrameRecorder()
        let initialHooks = ObjectTrackHooks(
            onFrameProcessed: { initialRecorder.record($0) },
            trackBox: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                return (boxAt(frame: idx), 0.95)
            },
            computeFlow: { _, _, _ in nil }
        )

        let fullResult = try await ObjectTracker.track(
            config: initialConfig,
            source: clipURL,
            grade: grade,
            scope: .clip,
            anchorSourceTime: 0.0,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            forceRetrack: true,
            hooks: initialHooks
        )
        #expect(fullResult.framesTracked == frameCount)
        #expect(initialRecorder.snapshot().count == frameCount)

        // Now modify the middle keyframe at t = 0.35s (shifted down by +6px) and re-track ONLY its interval [0.35, 0.70).
        let correctedTrackRef = ObjectTrackRef(
            trackID: trackID,
            name: "Square",
            label: "Object 1",
            keyframes: [
                ObjectKeyframe(sourceTime: 0.00, seed: .detectedBox, bounds: boxAt(frame: 0)),
                ObjectKeyframe(sourceTime: 0.35, seed: .correction, bounds: boxAt(frame: 7, yOffset: 6)),
                ObjectKeyframe(sourceTime: 0.70, seed: .correction, bounds: boxAt(frame: 14)),
            ],
            scope: .clip
        )
        let correctedConfig = SmartMaskConfig(kind: .object, sourceTime: 0.0, objectTrack: correctedTrackRef)

        // A saved track belongs to one set of object boxes.
        var keys: Set<String> = []
        for config in [initialConfig, correctedConfig] {
            keys.insert(try await SmartMaskTracker.buildTrackCacheKey(
                config: config, source: clipURL, grade: grade, scope: .clip, anchorSourceTime: 0.0,
                visionProvider: VisionMatteProvider(), samProvider: samProvider
            ).cacheKey.digest)
        }
        #expect(keys.count == 2)

        let correctionRecorder = LockedFrameRecorder()
        let correctionHooks = ObjectTrackHooks(
            onFrameProcessed: { correctionRecorder.record($0) },
            trackBox: { time, _, _ in
                let idx = max(0, min(frameCount - 1, Int((time * Double(fps)).rounded())))
                return (boxAt(frame: idx, yOffset: 6), 0.95)
            },
            computeFlow: { _, _, _ in nil }
        )

        let correctedResult = try await ObjectTracker.trackCorrection(
            config: correctedConfig,
            source: clipURL,
            grade: grade,
            correctionSourceTime: 0.35,
            scope: .clip,
            cache: cache,
            scheduler: scheduler,
            samProvider: samProvider,
            existingTrack: fullResult.handle,
            existingSidecar: fullResult.sidecar,
            hooks: correctionHooks
        )

        // Assert strictly bounded work: ONLY frames in [0.35, 0.70) were processed (7 frames out of 20).
        let processedTimes = correctionRecorder.snapshot()
        #expect(processedTimes.count == 7)
        #expect(processedTimes.allSatisfy { $0 >= 0.35 - 0.015 && $0 < 0.70 - 0.015 })

        // Merged pack and sidecar still cover all 20 frames (untouched [0.00, 0.35) and [0.70, 0.95] preserved!).
        #expect(correctedResult.framesTracked == frameCount)
        #expect(correctedResult.sidecar.frames.count == frameCount)
        #expect(correctedResult.handle.covers(rangeStart: 0.0, rangeEnd: 0.95))
    }

    @Test(.fastTest) func stateMachineEnforcesFiveFrameLostRuleRedetectContinuityDistractorRejectionAndCuts() throws {
        let w = 64
        let h = 36
        func rectMask(x0: Int, y0: Int, rw: Int, rh: Int) -> ([UInt8], ObjectBox) {
            var pixels = [UInt8](repeating: 0, count: w * h)
            for y in max(0, y0)..<min(h, y0 + rh) {
                for x in max(0, x0)..<min(w, x0 + rw) {
                    pixels[y * w + x] = 255
                }
            }
            let box = ObjectBox(
                x: Double(x0) / Double(w),
                y: Double(y0) / Double(h),
                width: Double(rw) / Double(w),
                height: Double(rh) / Double(h)
            )
            return (pixels, box)
        }

        let (seedMask, seedBox) = rectMask(x0: 8, y0: 10, rw: 12, rh: 12)
        var sm = ObjectTrackStateMachine(seedBox: seedBox, seedMatte: seedMask, width: w, height: h)

        var history: [ObjectTrackFrameConfidence] = []

        // 1. Four consecutive bad frames (< 5) followed by a good frame recover as `.occluded`, never `.lost`.
        for i in 1...4 {
            let step = sm.stepActive(
                time: Double(i) * 0.05,
                pts: CMTime(value: CMTimeValue(i), timescale: 20),
                boxConfidence: 0.15,
                flowValidFraction: 0.8,
                matteIoU: 0.8,
                box: seedBox,
                pixels: seedMask,
                usedSAMKeyframe: false
            )
            #expect(!sm.isLost)
            #expect(step.committedFrames.isEmpty)
            #expect(step.sidecarRecords.isEmpty)
        }
        let recovered = sm.stepActive(
            time: 0.25,
            pts: CMTime(value: 5, timescale: 20),
            boxConfidence: 0.92,
            flowValidFraction: 0.85,
            matteIoU: 0.95,
            box: seedBox,
            pixels: seedMask,
            usedSAMKeyframe: false
        )
        #expect(!sm.isLost)
        #expect(recovered.committedFrames.count == 5)
        #expect(recovered.sidecarRecords.count == 5)
        history += recovered.sidecarRecords
        #expect(recovered.sidecarRecords.prefix(4).allSatisfy { $0.state == .occluded })
        #expect(recovered.sidecarRecords.last?.state == .tracked)

        // 2. Five consecutive bad frames via low flow validity (< 20%) enter Lost starting at the FIRST bad frame
        //    and commit ZERO frames (no smearing).
        for i in 6...9 {
            let step = sm.stepActive(
                time: Double(i) * 0.05,
                pts: CMTime(value: CMTimeValue(i), timescale: 20),
                boxConfidence: 0.90,
                flowValidFraction: 0.10,
                matteIoU: 0.50,
                box: seedBox,
                pixels: seedMask,
                usedSAMKeyframe: false
            )
            #expect(!sm.isLost)
            #expect(step.committedFrames.isEmpty)
        }
        let enterLost = sm.stepActive(
            time: 0.50,
            pts: CMTime(value: 10, timescale: 20),
            boxConfidence: 0.90,
            flowValidFraction: 0.10,
            matteIoU: 0.40,
            box: seedBox,
            pixels: seedMask,
            usedSAMKeyframe: false
        )
        #expect(sm.isLost)
        #expect(sm.lostFrameCount == 5)
        #expect(enterLost.committedFrames.isEmpty)
        #expect(enterLost.sidecarRecords.count == 5)
        history += enterLost.sidecarRecords
        #expect(enterLost.sidecarRecords.allSatisfy { $0.state == .lost && $0.matteIoU == nil })
        #expect(abs((enterLost.sidecarRecords.first?.time ?? -1) - 0.30) < 1e-9)

        // 3. Lost frames 6..14 write no frames and do NOT trigger redetect before the 15-frame interval.
        for i in 11...19 {
            let lostStep = sm.stepWhileLost(time: Double(i) * 0.05)
            history += lostStep.sidecarRecords
            #expect(lostStep.committedFrames.isEmpty)
            #expect(!lostStep.shouldAttemptRedetect)
            #expect(lostStep.sidecarRecords.count == 1 && lostStep.sidecarRecords[0].state == .lost)
        }
        // Frame 20 -> lostFrameCount == 15 -> triggers re-detect!
        let checkpoint1 = sm.stepWhileLost(time: 1.00)
        #expect(checkpoint1.shouldAttemptRedetect)

        // 3a. Distractor square far away (box IoU = 0 < 0.3) is REJECTED -> stays Lost.
        let (distractorMask, distractorBox) = rectMask(x0: 46, y0: 20, rw: 12, rh: 12)
        let distractorCandidate = ObjectTrackStateMachine.RedetectCandidate(
            box: distractorBox,
            confidence: 0.95,
            pixels: distractorMask
        )
        let rejectedDistractor = sm.resolveRedetect(
            time: 1.00,
            pts: CMTime(value: 20, timescale: 20),
            candidates: [distractorCandidate]
        )
        #expect(sm.isLost)
        history += rejectedDistractor.sidecarRecords
        #expect(rejectedDistractor.committedFrames.isEmpty)
        #expect(rejectedDistractor.sidecarRecords.allSatisfy { $0.state == .lost })

        // 3b. Advance to lostFrameCount == 30: candidate matches box IoU >= 0.3,
        //     but matte has totally wrong shape (tiny 2x2 dot -> continuity IoU < 0.3) -> stays Lost.
        for i in 21...34 {
            history += sm.stepWhileLost(time: Double(i) * 0.05).sidecarRecords
        }
        let checkpoint2 = sm.stepWhileLost(time: 1.75)
        #expect(checkpoint2.shouldAttemptRedetect)
        let (tinyDotMask, _) = rectMask(x0: 12, y0: 14, rw: 2, rh: 2)
        let badShapeCandidate = ObjectTrackStateMachine.RedetectCandidate(
            box: seedBox,
            confidence: 0.90,
            pixels: tinyDotMask
        )
        let rejectedShape = sm.resolveRedetect(
            time: 1.75,
            pts: CMTime(value: 35, timescale: 20),
            candidates: [badShapeCandidate]
        )
        #expect(sm.isLost)
        history += rejectedShape.sidecarRecords
        #expect(rejectedShape.committedFrames.isEmpty)
        #expect(rejectedShape.sidecarRecords.allSatisfy { $0.state == .lost })

        // 3c. Advance to lostFrameCount == 45: both distractor AND real reappearing square present ->
        //     ignores distractor, accepts real square (box IoU >= 0.3 & continuity IoU >= 0.3) -> RESUMES!
        for i in 36...49 {
            history += sm.stepWhileLost(time: Double(i) * 0.05).sidecarRecords
        }
        let checkpoint3 = sm.stepWhileLost(time: 2.50)
        #expect(checkpoint3.shouldAttemptRedetect)
        let (realMask, realBox) = rectMask(x0: 10, y0: 10, rw: 12, rh: 12)
        let realCandidate = ObjectTrackStateMachine.RedetectCandidate(
            box: realBox,
            confidence: 0.88,
            pixels: realMask
        )
        let resumed = sm.resolveRedetect(
            time: 2.50,
            pts: CMTime(value: 50, timescale: 20),
            candidates: [distractorCandidate, realCandidate]
        )
        #expect(!sm.isLost)
        history += resumed.sidecarRecords
        #expect(resumed.committedFrames.count == 1)
        #expect(resumed.committedFrames[0].pixels == realMask)
        #expect(resumed.sidecarRecords.count == 1 && resumed.sidecarRecords[0].state == .tracked)

        // 4. Cut emits `.cut` and signals stop immediately.
        let cutResult = sm.recordCut(at: 2.55)
        #expect(cutResult.shouldStop)
        #expect(cutResult.sidecarRecords.last?.state == .cut)

        // 5. The saved record of all that says where the mask is missing, where it is good and where the shot ends.
        history += cutResult.sidecarRecords
        let saved = ObjectTrackSidecar(version: ObjectTrackSidecar.currentVersion, frames: history)
        let read = try JSONDecoder().decode(ObjectTrackSidecar.self, from: JSONEncoder().encode(saved))
        #expect(read == saved)
        func matches(_ ranges: [MaskTrackRange], _ expected: [(Double, Double)]) -> Bool {
            ranges.count == expected.count && zip(ranges, expected).allSatisfy {
                abs($0.start - $1.0) < 1e-9 && abs($0.end - $1.1) < 1e-9
            }
        }
        #expect(matches(read.lostRanges, [(0.30, 2.45)]), "\(read.lostRanges)")
        #expect(matches(read.coverageRanges, [(0.05, 0.25), (2.50, 2.50)]), "\(read.coverageRanges)")
        #expect(read.cutTimes == [2.55])

        // Vision, which measures from the bottom of the picture, is asked to follow the same box.
        let vision = ObjectTracker.visionBoundingBox(from: ObjectBox(x: 0.15, y: 0.25, width: 0.30, height: 0.40))
        #expect(abs(vision.minX - 0.15) < 1e-9 && abs(vision.minY - 0.35) < 1e-9)
        #expect(abs(vision.width - 0.30) < 1e-9 && abs(vision.height - 0.40) < 1e-9)
    }
}
