import CoreGraphics
import CoreImage
import CoreMedia
import CoreML
import Foundation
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

/// Encode-slow backend proving cancelled hover waiters still retain finished embeddings.
private final class SlowMockSAM2Backend: SAM2InferenceBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _encodeCount = 0

    var modelID: String { "mock.slow-sam2" }
    var encodeCount: Int { lock.withLock { _encodeCount } }

    func currentModelVersion() async -> String { "mock-slow-v1" }

    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        lock.withLock { _encodeCount += 1 }
        try await Task.sleep(for: .milliseconds(50))
        return SAM2EncodedImage(
            imageWidth: image.width, imageHeight: image.height,
            modelVersion: "mock-slow-v1", customTag: "slow-enc"
        )
    }

    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        let pixels = [UInt8](repeating: 200, count: targetWidth * targetHeight)
        guard let image = SmartMatteResult.makeGray8Image(
            pixels: pixels, width: targetWidth, height: targetHeight
        ) else {
            throw LuttyError.message("Slow mock could not build matte.")
        }
        return SmartMatteResult(image: image, instanceCount: 1, coverage: 0.78, isEmpty: false)
    }
}

private func makeFlowField(
    width: Int,
    height: Int,
    vectorAt: (Int, Int) -> (Float, Float)
) -> MaskOpticalFlow.FlowField {
    var vectors = [Float](repeating: 0, count: width * height * 2)
    for y in 0..<height {
        for x in 0..<width {
            let (dx, dy) = vectorAt(x, y)
            vectors[(y * width + x) * 2] = dx
            vectors[(y * width + x) * 2 + 1] = dy
        }
    }
    return MaskOpticalFlow.FlowField(width: width, height: height, vectors: vectors)
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SmartMaskTrackingTests {
    // MARK: 1. .lmask LZ4 round-trip & AnalysisArtifactStore lease persistence

    @Test func lmaskLZ4RoundTripAndArtifactStorePersistence() throws {
        let dir = try makeTempDir("lutty-lmask-roundtrip")
        defer { try? FileManager.default.removeItem(at: dir) }

        let width = 64
        let height = 36
        var frames: [MaskTrackFrameInput] = []
        var expectedPixels: [[UInt8]] = []
        for idx in 0..<12 {
            var pixels = [UInt8](repeating: 0, count: width * height)
            let xStart = 4 + idx * 3
            for y in 6..<28 {
                for x in xStart..<min(width, xStart + 18) {
                    pixels[y * width + x] = UInt8(min(255, 180 + (x + y + idx) % 75))
                }
            }
            expectedPixels.append(pixels)
            frames.append(MaskTrackFrameInput(
                pts: CMTime(value: CMTimeValue(idx), timescale: 30),
                shotIndex: idx < 6 ? 0 : 1,
                pixels: pixels
            ))
        }

        let sourceURL = dir.appending(path: "dummy.mp4")
        try Data("video-placeholder".utf8).write(to: sourceURL)
        let fp = try #require(SourceFingerprint(sourceURL))
        let cacheKey = try AnalysisCacheKey(
            source: fp,
            featureID: "masks.foreground.track",
            modelID: "stub.track",
            modelVersion: "v1",
            parameters: ["scope": "clip"],
            schemaVersion: 1
        )
        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let localFrameCache = MaskTrackFrameCache(maxFramesPerTrack: 32, maxTotalBytes: 64 * 1024 * 1024)
        let cuts = [0.2]
        let coverage = [MaskTrackRange(start: 0.0, end: 11.0 / 30.0)]

        let saved = try MaskTrackStore.save(
            width: width, height: height,
            frames: frames, cuts: cuts, coverage: coverage,
            for: cacheKey, cache: cache, frameCache: localFrameCache
        )
        #expect(saved.frameCount == 12)
        #expect(saved.cutsDetected == cuts)
        #expect(saved.coverageRanges == coverage)

        // Reopen from AnalysisArtifactStore under a fresh ArtifactLease and verify byte-identical L8 decode.
        let reopened = try #require(try MaskTrackStore.open(for: cacheKey, cache: cache, frameCache: localFrameCache))
        #expect(reopened.frameCount == 12)
        for idx in 0..<12 {
            let decoded = try #require(reopened.decodePixels(at: idx))
            #expect(decoded == expectedPixels[idx], "Frame \(idx) bytes differed after LZ4 round-trip")
        }

        // Frame lookup inside range succeeds; far outside coverage returns nil.
        #expect(reopened.frame(atSourceTime: CMTime(value: 5, timescale: 30)) != nil)
        #expect(reopened.frame(atSourceTime: CMTime(value: 100, timescale: 30)) == nil)
    }

    // MARK: 2. Bounded LRU ring cache stays <= 64 MB and <= 32 frames/track

    @Test func lruFrameCacheEnforcesPerTrackAndGlobal64MBCap() throws {
        let dir = try makeTempDir("lutty-lmask-lru")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 512x288 = 147,456 bytes/frame. Streaming 250 frames through a single track must cap at 32 frames (~4.7 MB),
        // and streaming across multiple tracks must stay strictly <= 64 MB (and <= custom smaller cap too!).
        let width = 512
        let height = 288
        var frames: [MaskTrackFrameInput] = []
        let basePixels = [UInt8](repeating: 200, count: width * height)
        for idx in 0..<100 {
            var p = basePixels
            p[idx % p.count] = UInt8(idx & 0xFF)
            frames.append(MaskTrackFrameInput(pts: CMTime(value: CMTimeValue(idx), timescale: 30), pixels: p))
        }

        let packURL = dir.appending(path: "stream.lmask")
        try MaskTrackStore.writePack(
            to: packURL, width: width, height: height,
            frames: frames, cuts: [], coverage: [MaskTrackRange(start: 0, end: 99.0 / 30.0)]
        )

        let globalCache = MaskTrackFrameCache(maxFramesPerTrack: 32, maxTotalBytes: 64 * 1024 * 1024)
        let handle = try MaskTrackStore.open(fileURL: packURL, key: "track-A", frameCache: globalCache)
        for idx in 0..<100 {
            _ = try #require(handle.decodeFrame(at: idx))
        }
        #expect(globalCache.frameCount(forTrack: "track-A") <= 32)
        #expect(globalCache.totalBytes <= 64 * 1024 * 1024)

        // Verify global cap across many tracks (using a 4 MB cap for fast test execution).
        let tightCap = 4 * 1024 * 1024
        let tightCache = MaskTrackFrameCache(maxFramesPerTrack: 32, maxTotalBytes: tightCap)
        for t in 0..<6 {
            let h = try MaskTrackStore.open(fileURL: packURL, key: "track-\(t)", frameCache: tightCache)
            for idx in 0..<40 {
                _ = try #require(h.decodeFrame(at: idx))
            }
        }
        #expect(tightCache.totalBytes <= tightCap)
    }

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

    // MARK: 5. SAM2MatteProvider prompt encoding, 14-token cap, 4-frame LRU cache, argmax IoU

    @Test func sam2ProviderEncodingTokenCapLRUCacheAndHoverPreview() async throws {
        let backend = MockSAM2Backend()
        let provider = SAM2MatteProvider(backend: backend)
        let image = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (120, 120, 120) }

        // Token conversion: point = 1 token, box = 2 tokens (labels 2.0 and 3.0).
        let prompts: [SmartMaskPrompt] = [
            SmartMaskPrompt(kind: .point(x: 0.75, y: 0.25, positive: true)),
            SmartMaskPrompt(kind: .point(x: 0.1, y: 0.9, positive: false)),
            SmartMaskPrompt(kind: .box(x: 0.2, y: 0.1, width: 0.6, height: 0.7)),
        ]
        let tokens = try SAM2MatteProvider.encodeTokens(from: prompts)
        #expect(tokens.count == 4)
        #expect(tokens[0] == SAM2PromptToken(x: 768, y: 256, label: 1.0))
        #expect(tokens[1] == SAM2PromptToken(x: 102.4, y: 921.6, label: 0.0))
        #expect(tokens[2].label == 2.0 && tokens[3].label == 3.0)

        // Enforce 14-token limit (15 points rejected; 8 boxes = 16 tokens rejected; 0 prompts rejected).
        #expect(throws: Error.self) {
            _ = try SAM2MatteProvider.encodeTokens(from: [])
        }
        let fifteenPoints = (0..<15).map { i in
            SmartMaskPrompt(kind: .point(x: Double(i) / 20.0, y: 0.5, positive: true))
        }
        #expect(throws: Error.self) {
            _ = try SAM2MatteProvider.encodeTokens(from: fifteenPoints)
        }
        let eightBoxes = (0..<8).map { _ in
            SmartMaskPrompt(kind: .box(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        }
        #expect(throws: Error.self) {
            _ = try SAM2MatteProvider.encodeTokens(from: eightBoxes)
        }

        // First call encodes frame; hover preview on same frame reuses cached embedding (0 extra encodes!).
        let result = try await provider.matte(prompts: [prompts[0]], image: image, imageCacheKey: "frame-0")
        #expect(backend.encodeCount == 1)
        #expect(backend.decodeCount == 1)
        #expect(result.image.width == 64 && result.image.height == 36)
        #expect(!result.isEmpty)
        // Verify argmax picked candidate 2 centered at (0.75, 0.25) -> pixel (48, 9).
        let pixels = try #require(SmartMatteRefinement.extractGray8(from: result.image))
        #expect(pixels[9 * 64 + 48] > 200)
        #expect(pixels[30 * 64 + 8] < 50)

        _ = try await provider.previewMatte(
            hoverPoint: CGPoint(x: 0.3, y: 0.7),
            existingPrompts: [prompts[0]],
            image: image,
            imageCacheKey: "frame-0"
        )
        #expect(backend.encodeCount == 1)
        #expect(backend.decodeCount == 2)

        // 4-frame LRU eviction: caching 5 distinct frames evicts the oldest ("frame-0"), keeping count == 4.
        for i in 1...4 {
            _ = try await provider.matte(prompts: [prompts[0]], image: image, imageCacheKey: "frame-\(i)")
        }
        #expect(await provider.cachedEmbeddingCount() == 4)
        #expect(backend.encodeCount == 5)
        // Requesting "frame-0" again re-encodes because it was evicted.
        _ = try await provider.matte(prompts: [prompts[0]], image: image, imageCacheKey: "frame-0")
        #expect(backend.encodeCount == 6)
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

    // MARK: 7. Malformed .lmask binary parser/decoder bounds & overflow tests

    @Test func malformedLmaskPacksThrowCleanlyWithoutTrapping() throws {
        let dir = try makeTempDir("lutty-lmask-malformed")
        defer { try? FileManager.default.removeItem(at: dir) }

        func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        func makeHeader(
            width: UInt32,
            height: UInt32,
            frameCount: UInt32,
            cutCount: UInt32,
            rangeCount: UInt32,
            indexOffset: UInt64
        ) -> Data {
            var d = Data(MaskTrackStore.magic)
            appendLE(MaskTrackStore.formatVersion, to: &d)
            appendLE(width, to: &d)
            appendLE(height, to: &d)
            appendLE(frameCount, to: &d)
            appendLE(cutCount, to: &d)
            appendLE(rangeCount, to: &d)
            appendLE(UInt32(0), to: &d)
            appendLE(indexOffset, to: &d)
            return d
        }

        func writeAndExpectThrow(_ name: String, data: Data) throws {
            let url = dir.appending(path: "\(name).lmask")
            try data.write(to: url)
            #expect(throws: Error.self, "Expected malformed pack '\(name)' to throw cleanly") {
                _ = try MaskTrackStore.open(fileURL: url)
            }
        }

        // 1. indexOffset > Int.max
        try writeAndExpectThrow(
            "huge-index-offset",
            data: makeHeader(width: 16, height: 16, frameCount: 0, cutCount: 0, rangeCount: 0, indexOffset: UInt64.max)
        )

        // 2. Overflowing width * height (both > maxDimension and > maxFrameBytes)
        try writeAndExpectThrow(
            "overflow-dims",
            data: makeHeader(width: 0xFFFF_FFFF, height: 0xFFFF_FFFF, frameCount: 0, cutCount: 0, rangeCount: 0, indexOffset: 40)
        )
        try writeAndExpectThrow(
            "exceeds-64mb",
            data: makeHeader(width: 16_384, height: 16_384, frameCount: 0, cutCount: 0, rangeCount: 0, indexOffset: 40)
        )

        // 3. chunkOffset > Int.max
        var hugeChunk = makeHeader(width: 4, height: 4, frameCount: 1, cutCount: 0, rangeCount: 0, indexOffset: 40)
        appendLE(Int64(0), to: &hugeChunk)
        appendLE(Int32(30), to: &hugeChunk)
        appendLE(Int32(0), to: &hugeChunk)
        appendLE(UInt64.max, to: &hugeChunk)
        appendLE(UInt32(16), to: &hugeChunk)
        appendLE(MaskTrackStore.flagUncompressed, to: &hugeChunk)
        try writeAndExpectThrow("huge-chunk-offset", data: hugeChunk)

        // 4. chunkOffset + compressedSize overflow
        var overflowChunk = makeHeader(width: 4, height: 4, frameCount: 1, cutCount: 0, rangeCount: 0, indexOffset: 40)
        appendLE(Int64(0), to: &overflowChunk)
        appendLE(Int32(30), to: &overflowChunk)
        appendLE(Int32(0), to: &overflowChunk)
        appendLE(UInt64(Int.max) - 4, to: &overflowChunk)
        appendLE(UInt32(100), to: &overflowChunk)
        appendLE(MaskTrackStore.flagUncompressed, to: &overflowChunk)
        try writeAndExpectThrow("overflow-chunk-end", data: overflowChunk)

        // 5. Unsorted pts
        var unsorted = makeHeader(width: 2, height: 2, frameCount: 2, cutCount: 0, rangeCount: 0, indexOffset: 48)
        unsorted.append(Data(repeating: 255, count: 8)) // two 4-byte uncompressed frames at offsets 40 and 44
        // Record 0: pts = 1.0s
        appendLE(Int64(30), to: &unsorted)
        appendLE(Int32(30), to: &unsorted)
        appendLE(Int32(0), to: &unsorted)
        appendLE(UInt64(40), to: &unsorted)
        appendLE(UInt32(4), to: &unsorted)
        appendLE(MaskTrackStore.flagUncompressed, to: &unsorted)
        // Record 1: pts = 0.5s (out of order!)
        appendLE(Int64(15), to: &unsorted)
        appendLE(Int32(30), to: &unsorted)
        appendLE(Int32(0), to: &unsorted)
        appendLE(UInt64(44), to: &unsorted)
        appendLE(UInt32(4), to: &unsorted)
        appendLE(MaskTrackStore.flagUncompressed, to: &unsorted)
        try writeAndExpectThrow("unsorted-pts", data: unsorted)

        // 6. NaN cut timestamp
        var nanCut = makeHeader(width: 2, height: 2, frameCount: 0, cutCount: 1, rangeCount: 0, indexOffset: 40)
        appendLE(Double.nan.bitPattern, to: &nanCut)
        try writeAndExpectThrow("nan-cut", data: nanCut)

        // 7. NaN / reversed coverage ranges
        var nanRange = makeHeader(width: 2, height: 2, frameCount: 0, cutCount: 0, rangeCount: 1, indexOffset: 40)
        appendLE(Double.nan.bitPattern, to: &nanRange)
        appendLE(Double(1.0).bitPattern, to: &nanRange)
        try writeAndExpectThrow("nan-range", data: nanRange)

        var reversedRange = makeHeader(width: 2, height: 2, frameCount: 0, cutCount: 0, rangeCount: 1, indexOffset: 40)
        appendLE(Double(2.0).bitPattern, to: &reversedRange)
        appendLE(Double(1.0).bitPattern, to: &reversedRange)
        try writeAndExpectThrow("reversed-range", data: reversedRange)

        // 8. Verify covers(rangeStart:rangeEnd:) detects uncovered middle gaps
        let validURL = dir.appending(path: "gapped.lmask")
        let p = [UInt8](repeating: 200, count: 4)
        try MaskTrackStore.writePack(
            to: validURL, width: 2, height: 2,
            frames: [
                MaskTrackFrameInput(pts: CMTime(value: 0, timescale: 10), pixels: p),
                MaskTrackFrameInput(pts: CMTime(value: 1, timescale: 10), pixels: p),
                MaskTrackFrameInput(pts: CMTime(value: 9, timescale: 10), pixels: p),
                MaskTrackFrameInput(pts: CMTime(value: 10, timescale: 10), pixels: p),
            ],
            cuts: [],
            coverage: [MaskTrackRange(start: 0.0, end: 0.1), MaskTrackRange(start: 0.9, end: 1.0)]
        )
        let gapped = try MaskTrackStore.open(fileURL: validURL)
        #expect(gapped.covers(sourceSeconds: 0.0) && gapped.covers(sourceSeconds: 1.0))
        #expect(!gapped.covers(rangeStart: 0.0, rangeEnd: 1.0))
        #expect(gapped.covers(rangeStart: 0.0, rangeEnd: 0.1))
        #expect(gapped.covers(rangeStart: 0.9, rangeEnd: 1.0))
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

    @Test func clickSamplingFindsSmallCircleAndTinyObjects() throws {
        let w = 64
        let h = 36
        // Small filled circle (r = 3) — the old 18 px grid at analysis res missed these.
        var circle = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let dx = x - 44
                let dy = y - 10
                if dx * dx + dy * dy <= 9 { circle[y * w + x] = 255 }
            }
        }
        let sampled = try #require(MaskOpticalFlow.samplePrompts(from: circle, width: w, height: h))
        let positives = sampled.prompts.filter {
            if case .point(_, _, true) = $0.kind { return true }
            return false
        }
        #expect(!positives.isEmpty)
        for prompt in positives {
            guard case let .point(nx, ny, _) = prompt.kind else { continue }
            let px = min(w - 1, max(0, Int(nx * Double(w))))
            let py = min(h - 1, max(0, Int(ny * Double(h))))
            #expect(circle[py * w + px] >= 180, "Positive prompt must sit on foreground")
        }
        #expect(abs(sampled.box.minX - 41.0 / 64.0) < 0.03)
        #expect(abs(sampled.box.minY - 7.0 / 36.0) < 0.06)

        // 2×2 object still yields prompts (single/tiny spans are valid).
        var tiny = [UInt8](repeating: 0, count: w * h)
        tiny[20 * w + 10] = 255
        tiny[20 * w + 11] = 255
        tiny[21 * w + 10] = 255
        tiny[21 * w + 11] = 255
        #expect(MaskOpticalFlow.samplePrompts(from: tiny, width: w, height: h) != nil)
        // Moving-circle warp: interior points follow foreground flow, box is not pinned.
        #expect(MaskOpticalFlow.foregroundArea(circle) > 20)
    }

    @Test func clickWarpUsesForegroundMotionAndNegativeOnlyGuard() throws {
        let w = 64
        let h = 36
        let forward = makeFlowField(width: w, height: h) { x, y in
            (x >= 10 && x < 30 && y >= 8 && y < 22) ? (6, 3) : (0, 0)
        }
        let backward = makeFlowField(width: w, height: h) { x, y in
            (x >= 16 && x < 36 && y >= 11 && y < 25) ? (-6, -3) : (0, 0)
        }
        func normPoint(_ px: Int, _ py: Int, positive: Bool) -> SmartMaskPrompt {
            SmartMaskPrompt(kind: .point(
                x: (Double(px) + 0.5) / Double(w),
                y: (Double(py) + 0.5) / Double(h),
                positive: positive
            ))
        }
        let prompts: [SmartMaskPrompt] = [
            normPoint(15, 12, positive: true),
            normPoint(24, 18, positive: true),
            normPoint(2, 2, positive: false),
            SmartMaskPrompt(kind: .box(x: 10.0 / 64.0, y: 8.0 / 36.0, width: 20.0 / 64.0, height: 14.0 / 36.0)),
        ]
        let warped = MaskOpticalFlow.warpPrompts(prompts, forward: forward, backward: backward, width: w, height: h)
        #expect(warped.survivalFraction == 1.0)
        let warpedPositives = warped.prompts.compactMap { prompt -> (Double, Double)? in
            guard case let .point(x, y, true) = prompt.kind else { return nil }
            return (x, y)
        }
        #expect(warpedPositives.count == 2)
        // Stale negatives are dropped (regenerated by the caller), never background-warped.
        #expect(!warped.prompts.contains {
            if case .point(_, _, false) = $0.kind { return true }
            return false
        })
        let warpedBox = warped.prompts.compactMap { prompt -> CGRect? in
            guard case let .box(x, y, bw, bh) = prompt.kind else { return nil }
            return CGRect(x: x, y: y, width: bw, height: bh)
        }.first
        let box = try #require(warpedBox)
        #expect(abs(box.minX * Double(w) - 16.0) < 1.5, "Box must follow foreground (+6), got \(box.minX * Double(w))")
        #expect(abs(box.minY * Double(h) - 11.0) < 1.5)

        // Regenerated negatives land on background outside the predicted mask.
        var predicted = [UInt8](repeating: 0, count: w * h)
        for y in 11..<25 {
            for x in 16..<36 { predicted[y * w + x] = 255 }
        }
        let negatives = MaskOpticalFlow.negativePrompts(outside: predicted, width: w, height: h, box: box)
        #expect(!negatives.isEmpty)
        for prompt in negatives {
            guard case let .point(nx, ny, false) = prompt.kind else {
                Issue.record("Expected negative point prompt")
                continue
            }
            let px = min(w - 1, max(0, Int(nx * Double(w))))
            let py = min(h - 1, max(0, Int(ny * Double(h))))
            #expect(predicted[py * w + px] <= 30)
        }

        // Negative-only guard: SAM must never run without a positive point or box.
        #expect(!SmartMaskTracker.hasUsableClickPrompt([normPoint(2, 2, positive: false)]))
        #expect(!SmartMaskTracker.hasUsableClickPrompt([]))
        #expect(SmartMaskTracker.hasUsableClickPrompt([normPoint(15, 12, positive: true)]))
        #expect(SmartMaskTracker.hasUsableClickPrompt([
            SmartMaskPrompt(kind: .box(x: 0.2, y: 0.2, width: 0.3, height: 0.3))
        ]))
    }

    @Test func clickPromptPartitioningByKeyframeTime() throws {
        let early = SmartMaskPrompt(kind: .point(x: 0.2, y: 0.5, positive: true), sourceTime: 0.0)
        let late = SmartMaskPrompt(kind: .point(x: 0.8, y: 0.5, positive: true), sourceTime: 5.0)
        let untimed = SmartMaskPrompt(kind: .point(x: 0.5, y: 0.9, positive: false))
        let all = [early, late, untimed]
        let atLate = SmartMaskResolver.partitionedPrompts(all, forFrameTime: 5.02)
        #expect(atLate.contains(late))
        #expect(atLate.contains(untimed))
        #expect(!atLate.contains(early))
        // No timestamps anywhere → unchanged (stills / legacy configs).
        #expect(SmartMaskResolver.partitionedPrompts([untimed], forFrameTime: 3.0) == [untimed])
        #expect(SmartMaskResolver.keyframePrompts(all, atFrameTime: 2.5, tolerance: 0.1) == nil)
        #expect(SmartMaskResolver.keyframePrompts(all, atFrameTime: 5.0, tolerance: 0.1) != nil)
    }

    @Test func lmaskContentTagSurvivesMergeIndexShift() throws {
        let dir = try makeTempDir("lutty-lmask-tag")
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = 8
        let h = 6
        func frame(_ value: CMTimeValue, fill: UInt8) -> MaskTrackFrameInput {
            MaskTrackFrameInput(
                pts: CMTime(value: value, timescale: 10),
                pixels: [UInt8](repeating: fill, count: w * h)
            )
        }
        let urlA = dir.appending(path: "a.lmask")
        try MaskTrackStore.writePack(
            to: urlA, width: w, height: h,
            frames: [frame(50, fill: 200), frame(51, fill: 200)],
            cuts: [], coverage: [MaskTrackRange(start: 5.0, end: 5.1)]
        )
        let handleA = try MaskTrackStore.open(fileURL: urlA, key: "merge-key")
        let taggedA = try #require(handleA.frameWithTag(atSourceTime: CMTime(value: 50, timescale: 10)))

        // Merged pack prepends an earlier segment: index 0 changes identity entirely.
        let urlB = dir.appending(path: "b.lmask")
        try MaskTrackStore.writePack(
            to: urlB, width: w, height: h,
            frames: [frame(0, fill: 40), frame(1, fill: 40), frame(50, fill: 90), frame(51, fill: 90)],
            cuts: [], coverage: [MaskTrackRange(start: 0.0, end: 5.1)]
        )
        let handleB = try MaskTrackStore.open(fileURL: urlB, key: "merge-key")
        let taggedB = try #require(handleB.frameWithTag(atSourceTime: CMTime(value: 50, timescale: 10)))
        #expect(taggedA.cacheTag != taggedB.cacheTag, "Re-track/merge must invalidate downstream cache tags")
        #expect(taggedB.cacheTag.contains("@"))
        #expect(taggedB.cacheTag.hasSuffix("#50/10"), "Tag carries rational PTS, got \(taggedB.cacheTag)")
        #expect(handleA.contentDigest != handleB.contentDigest)
        let decodedB = try #require(handleB.decodePixels(at: 2))
        #expect(decodedB.allSatisfy { $0 == 90 })
    }

    @Test func logitUpsamplingEmptinessAndFlatScores() throws {
        // Realistic background logits leave exactly zero alpha and report empty.
        let empty = try CoreMLSAM2Backend.upsampleLogitsToGray8(
            [Float](repeating: -5.0, count: 16 * 16),
            srcWidth: 16, srcHeight: 16, targetWidth: 64, targetHeight: 36
        )
        #expect(empty.allSatisfy { $0 == 0 })
        #expect(SmartMatteResult.measure(gray8: empty).isEmpty)
        #expect(SmartMatteResult.measure(gray8: [UInt8](repeating: 12, count: 64)).isEmpty)

        // Diagonal/vertical logit edge upsamples smoothly (monotonic, with intermediates).
        var edgeLogits = [Float](repeating: 0, count: 4 * 2)
        for y in 0..<2 {
            edgeLogits[y * 4 + 0] = -8
            edgeLogits[y * 4 + 1] = -2
            edgeLogits[y * 4 + 2] = 2
            edgeLogits[y * 4 + 3] = 8
        }
        let edge = try CoreMLSAM2Backend.upsampleLogitsToGray8(
            edgeLogits, srcWidth: 4, srcHeight: 2, targetWidth: 64, targetHeight: 36
        )
        let midRow = Array(edge[(18 * 64)..<(19 * 64)])
        #expect(midRow.first == 0)
        #expect(midRow.last == 255)
        #expect(midRow.contains(where: { $0 > 0 && $0 < 255 }))
        for i in 1..<midRow.count {
            #expect(midRow[i] >= midRow[i - 1], "Bilinear logit ramp must stay monotonic (no Lanczos ringing)")
        }

        // Flat `[3]` scores tensor must not trap; candidate 1 (score 0.9) wins.
        let side = 16
        let masks = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let flatScores = try MLMultiArray(shape: [3], dataType: .float32)
        flatScores[[0]] = NSNumber(value: Float(0.1))
        flatScores[[1]] = NSNumber(value: Float(0.9))
        flatScores[[2]] = NSNumber(value: Float(0.2))
        let ptr = masks.dataPointer.assumingMemoryBound(to: Float.self)
        let stride0 = masks.strides[1].intValue
        let strideY = masks.strides[2].intValue
        for c in 0..<3 {
            for y in 0..<side {
                for x in 0..<side {
                    ptr[c * stride0 + y * strideY + x] = (c == 1 && x < side / 2) ? 8.0 : -8.0
                }
            }
        }
        let decoded = try CoreMLSAM2Backend.decodeLowResResult(
            lowResMasks: masks, scores: flatScores, targetWidth: 64, targetHeight: 36
        )
        #expect(!decoded.isEmpty)
        let pixels = try #require(SmartMatteRefinement.extractGray8(from: decoded.image))
        #expect(pixels[18 * 64 + 8] > 200)
        #expect(pixels[18 * 64 + 56] == 0)
    }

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

    @Test func hoverCancellationRetainsEmbeddingAndNegativePreview() async throws {
        let slow = SlowMockSAM2Backend()
        let provider = SAM2MatteProvider(backend: slow)
        let image = try makeSyntheticRGBImage(width: 64, height: 36) { _, _ in (120, 120, 120) }
        let prompt = SmartMaskPrompt(kind: .point(x: 0.5, y: 0.5, positive: true))

        #expect(await provider.cachedEncoding(forKey: "slow-frame") == nil)
        let task = Task {
            try await provider.matte(prompts: [prompt], image: image, imageCacheKey: "slow-frame")
        }
        try await Task.sleep(for: .milliseconds(10))
        task.cancel()
        let outcome = await task.result
        if case .success = outcome {
            Issue.record("Cancelled hover waiter should surface cancellation")
        }
        // The finished encode is retained even though its only waiter cancelled.
        var retained = false
        for _ in 0..<50 {
            if await provider.cachedEncoding(forKey: "slow-frame") != nil {
                retained = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(retained, "Cancelled encode must still populate the embedding LRU")
        _ = try await provider.matte(prompts: [prompt], image: image, imageCacheKey: "slow-frame")
        #expect(slow.encodeCount == 1, "Second hover must reuse the retained embedding")

        // Exclude (⌥) hover previews encode label 0.0.
        let backend = MockSAM2Backend()
        let fastProvider = SAM2MatteProvider(backend: backend)
        _ = try await fastProvider.previewMatte(
            hoverPoint: CGPoint(x: 0.25, y: 0.75),
            existingPrompts: [],
            positive: false,
            image: image,
            imageCacheKey: "neg-frame"
        )
        #expect(backend.lastTokens.contains(where: { $0.label == 0.0 }))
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LUTTY_LIVE_SAM2_TEST"] == "1"))
    func liveCompiledSAM2CoordinateAlignmentWhenPresent() async throws {
        let compiledBase = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/Lutty/BuildModels/compiled/sam2.1-small/2.1-apple-883f578")
        guard let subdirs = try? FileManager.default.contentsOfDirectory(
            at: compiledBase, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ), let modelDir = subdirs.first(where: {
            FileManager.default.fileExists(atPath: $0.appending(path: "ImageEncoder.mlmodelc").path)
        }) else {
            // Skip cleanly on machines without precompiled BuildModels (CI stays offline-safe).
            return
        }

        // Synthetic 160x90 image (16:9 aspect) with a distinct red circle centered at normalized (0.75, 0.30).
        let w = 160
        let h = 90
        let cx = 0.75 * Double(w)
        let cy = 0.30 * Double(h)
        let radius = 16.0
        let image = try makeSyntheticRGBImage(width: w, height: h) { x, y in
            let dx = Double(x) - cx
            let dy = Double(y) - cy
            return (dx * dx + dy * dy <= radius * radius) ? (220, 30, 30) : (240, 240, 240)
        }

        let backend = CoreMLSAM2Backend(compiledDirectory: modelDir)
        let provider = SAM2MatteProvider(backend: backend)
        let prompt = SmartMaskPrompt(kind: .point(x: 0.75, y: 0.30, positive: true))
        let result = try await provider.matte(prompts: [prompt], image: image, imageCacheKey: "live-circle-16x9")
        #expect(result.image.width == w && result.image.height == h)
        #expect(!result.isEmpty)

        let pixels = try #require(SmartMatteRefinement.extractGray8(from: result.image))
        let centerAlpha = Double(pixels[Int(cy) * w + Int(cx)]) / 255.0
        let bgAlpha = Double(pixels[Int(0.75 * Double(h)) * w + Int(0.20 * Double(w))]) / 255.0
        #expect(centerAlpha >= 0.85, "Expected clicked object center alpha >= 0.85, got \(centerAlpha)")
        #expect(bgAlpha <= 0.15, "Expected background alpha <= 0.15, got \(bgAlpha)")
    }
}
