import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

/// Deterministic stub provider returning two fixed vertically asymmetric ellipses in normalized coordinates
/// (upper half `ny = 0.25`, instance 1 on the left, instance 2 on the right), counting calls.
private final class StubMatteProvider: SmartMatteProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _returnEmpty = false

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    var returnEmpty: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _returnEmpty
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _returnEmpty = newValue
        }
    }

    init(returnEmpty: Bool = false) {
        self._returnEmpty = returnEmpty
    }

    func modelID(kind: SmartMaskKind, instances: [Int]?) -> String {
        switch kind {
        case .subject: "stub.foreground-instance-mask"
        case .person: (instances?.isEmpty == false) ? "stub.person-instance-mask" : "stub.person-segmentation"
        default: "stub.unsupported"
        }
    }

    func modelVersion(kind: SmartMaskKind, instances: [Int]? = nil) -> String {
        (kind == .person && instances?.isEmpty == false) ? "stub-instance-v1" : "stub-v1"
    }

    func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage) throws -> SmartMatteResult {
        lock.lock()
        _callCount += 1
        let empty = _returnEmpty
        lock.unlock()

        let width = image.width
        let height = image.height
        if empty {
            return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
        }
        let chosen: Set<Int>
        if let instances, !instances.isEmpty {
            chosen = Set(instances)
        } else {
            chosen = [1, 2]
        }
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let ny = (Double(y) + 0.5) / Double(height)
            for x in 0..<width {
                let nx = (Double(x) + 0.5) / Double(width)
                let inLeft = pow((nx - 0.28) / 0.16, 2) + pow((ny - 0.25) / 0.18, 2) <= 1.0
                let inRight = pow((nx - 0.72) / 0.16, 2) + pow((ny - 0.25) / 0.18, 2) <= 1.0
                if (chosen.contains(1) && inLeft) || (chosen.contains(2) && inRight) {
                    pixels[y * width + x] = 255
                }
            }
        }
        let stats = SmartMatteResult.measure(gray8: pixels)
        let cg = try #require(SmartMatteResult.makeGray8Image(pixels: pixels, width: width, height: height))
        return SmartMatteResult(image: cg, instanceCount: 2, coverage: stats.coverage, isEmpty: stats.isEmpty)
    }
}

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writeChartPNG(to url: URL, width: Int = 64, height: Int = 36) throws {
    let engine = GradeEngine()
    let chart = ViewerParityFixtures.chart(width: width, height: height)
    try engine.context.writePNGRepresentation(of: chart, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB)
}

private func syntheticMatte(width: Int = 64, height: Int = 36, rect: CGRect = CGRect(x: 16, y: 2, width: 32, height: 14),
                            key: String = "synthetic-matte") throws -> SmartMatte {
    var pixels = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            if rect.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                pixels[y * width + x] = 255
            }
        }
    }
    let stats = SmartMatteResult.measure(gray8: pixels)
    let cg = try #require(SmartMatteResult.makeGray8Image(pixels: pixels, width: width, height: height))
    return SmartMatte(key: key, image: cg, instanceCount: 1, coverage: stats.coverage, isEmpty: stats.isEmpty)
}

private func grayPixels(_ image: CGImage) throws -> [UInt8] {
    try #require(SmartMatteRefinement.extractGray8(from: image))
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SmartMaskTests {

    @Test func resolverCachesKeyInvalidationAndPayloadRoundTrip() async throws {
        let dir = try makeTempDir("lutty-smart-mask-cache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let imageA = dir.appending(path: "a.png")
        let imageB = dir.appending(path: "b.png")
        try writeChartPNG(to: imageA)
        try writeChartPNG(to: imageB)

        let cacheDir = dir.appending(path: "analysis-cache", directoryHint: .isDirectory)
        let cache = AnalysisCache(directory: cacheDir)
        let stub = StubMatteProvider()
        let resolver = SmartMaskResolver(provider: stub, cache: cache)

        let config = SmartMaskConfig(kind: .person)
        var grade = Grade()

        // First call computes; second hits memory cache; fresh resolver hits disk cache.
        let first = try await resolver.matteStatus(for: config, source: imageA, grade: grade)
        #expect(first.cacheHit == false)
        #expect(stub.callCount == 1)
        #expect(first.matte.instanceCount == 2)
        #expect(!first.matte.isEmpty)

        let second = try await resolver.matteStatus(for: config, source: imageA, grade: grade)
        #expect(second.cacheHit == true)
        #expect(stub.callCount == 1)

        // Disk cache hit on a brand-new resolver instance, with byte-identical PNG round-trip.
        let freshResolver = SmartMaskResolver(provider: stub, cache: cache)
        let diskHit = try await freshResolver.matteStatus(for: config, source: imageA, grade: grade)
        #expect(diskHit.cacheHit == true)
        #expect(stub.callCount == 1)
        #expect(try grayPixels(diskHit.matte.image) == grayPixels(first.matte.image))

        // Payload size under 2 MiB.
        let stats = try cache.stats(feature: "masks.person")
        #expect(stats.entries == 1)
        #expect(stats.bytes > 0 && stats.bytes < (2 << 20))

        // Key unchanged by refinement.
        var refinedConfig = config
        refinedConfig.refinement = SmartMaskRefinement(invert: true, feather: 0.4, expand: 0.2)
        let refinedHit = try await resolver.matteStatus(for: refinedConfig, source: imageA, grade: grade)
        #expect(refinedHit.cacheHit == true)
        #expect(refinedHit.matte.key == first.matte.key)
        #expect(stub.callCount == 1)

        // Key changes with instances.
        let inst1 = SmartMaskConfig(kind: .person, instances: [1])
        let inst1Matte = try await resolver.matteStatus(for: inst1, source: imageA, grade: grade)
        #expect(inst1Matte.cacheHit == false)
        #expect(inst1Matte.matte.key != first.matte.key)
        #expect(stub.callCount == 2)

        // Key changes with rawLensCorrection.
        var noLensGrade = grade
        noLensGrade.geometry.rawLensCorrection = false
        let noLensMatte = try await resolver.matteStatus(for: config, source: imageA, grade: noLensGrade)
        #expect(noLensMatte.cacheHit == false)
        #expect(noLensMatte.matte.key != first.matte.key)
        #expect(stub.callCount == 3)

        // cacheKeyDigest honors SmartMaskResolver.$override.
        let overrideDigest = try await SmartMaskResolver.$override.withValue(resolver) {
            try await SmartMaskResolver.cacheKeyDigest(for: config, source: imageA, grade: grade)
        }
        let liveDigest = try await SmartMaskResolver.cacheKeyDigest(for: config, source: imageA, grade: grade)
        #expect(overrideDigest == first.matte.key)
        #expect(overrideDigest != liveDigest)

        // Key changes with video time and video input profile.
        let videoURL = dir.appending(path: "clip.mp4")
        try await writeTestVideo(to: videoURL, width: 64, height: 36, frameRate: .rate30, frameCount: 15)
        let keyT0 = try await SmartMaskResolver.cacheKeyDigest(
            for: SmartMaskConfig(kind: .subject, sourceTime: 0.0), source: videoURL, grade: grade
        )
        let keyT1 = try await SmartMaskResolver.cacheKeyDigest(
            for: SmartMaskConfig(kind: .subject, sourceTime: 0.2), source: videoURL, grade: grade
        )
        #expect(keyT0 != keyT1)

        var logGrade = Grade()
        logGrade.input = .slog3Cine
        let keyLog = try await SmartMaskResolver.cacheKeyDigest(
            for: SmartMaskConfig(kind: .subject, sourceTime: 0.0), source: videoURL, grade: logGrade
        )
        #expect(keyLog != keyT0)

        // Touching source mtime forces recompute.
        let bumpedDate = Date().addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: bumpedDate], ofItemAtPath: imageA.path)
        let afterTouch = try await resolver.matteStatus(for: config, source: imageA, grade: grade)
        #expect(afterTouch.cacheHit == false)
        #expect(afterTouch.matte.key != first.matte.key)
        #expect(stub.callCount == 4)

        // Entry with a key from another source is replaced by resolve(_:source:).
        var layer = StyleLayerDecision(name: "Person", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(config, to: &layer)
        grade.styleLayers = [layer]
        grade.smartMattes.insert(afterTouch.matte, for: config.identity) // key from imageA
        let resolvedForB = try await resolver.resolve(grade, source: imageB)
        let bMatte = try #require(resolvedForB.smartMattes.matte(for: config))
        #expect(bMatte.key != afterTouch.matte.key)
        #expect(stub.callCount == 5)
    }

    @Test func renderMaskInsideOutsideInvertEmptyMissingSceneBloomAndOverlay() throws {
        let engine = GradeEngine()
        let source = ViewerParityFixtures.chart(width: 64, height: 36)
        // Left half masked (x 0..<32), right half unmasked (x 32..<64).
        let matte = try syntheticMatte(width: 64, height: 36, rect: CGRect(x: 0, y: 0, width: 32, height: 36),
                                       key: "half-matte")
        let config = SmartMaskConfig(kind: .subject)

        var layer = StyleLayerDecision(name: "Mono", styleKey: "mono", strength: 1.0)
        SmartMaskEditing.apply(config, to: &layer)

        var grade = Grade()
        grade.styleLayers = [layer]
        grade.smartMattes.insert(matte, for: config.identity)

        let base = engine.render(source, with: Grade())
        let masked = engine.render(source, with: grade)

        // Compare top half (color patches: y 18..<36 in CIImage coords).
        let leftRect = CGRect(x: 2, y: 20, width: 26, height: 14)
        let rightRect = CGRect(x: 36, y: 20, width: 20, height: 14)
        #expect(ViewerParityFixtures.maximumDifference(base, masked, in: leftRect, engine: engine) > 0.1)
        #expect(ViewerParityFixtures.maximumDifference(base, masked, in: rightRect, engine: engine) < 0.002)

        // Invert swaps inside and outside.
        var invertedGrade = grade
        SmartMaskEditing.setInverted(true, on: &invertedGrade.styleLayers[0])
        let inverted = engine.render(source, with: invertedGrade)
        #expect(ViewerParityFixtures.maximumDifference(base, inverted, in: leftRect, engine: engine) < 0.002)
        #expect(ViewerParityFixtures.maximumDifference(base, inverted, in: rightRect, engine: engine) > 0.1)

        // The edge, at x = 32, can be moved either way or softened, by up to a tenth of the picture's height at 0.5.
        func change(at x: Double, _ refinement: SmartMaskRefinement) -> Float {
            var refined = grade
            refined.styleLayers[0].smartMask?.refinement = refinement
            return ViewerParityFixtures.maximumDifference(base, engine.render(source, with: refined),
                                                          in: CGRect(x: x, y: 24, width: 1, height: 2), engine: engine)
        }
        #expect(change(at: 30, SmartMaskRefinement()) > 0.1 && change(at: 33, SmartMaskRefinement()) < 0.002)
        #expect(change(at: 33, SmartMaskRefinement(expand: 0.5)) > 0.1)
        #expect(change(at: 30, SmartMaskRefinement(expand: -0.5)) < 0.002)
        let softened = change(at: 32, SmartMaskRefinement(feather: 0.5))
        #expect(softened > 0.02 && softened < 0.5 * change(at: 32, SmartMaskRefinement(expand: 0.5)))
        #expect(change(at: 32, SmartMaskRefinement()) < 0.002)
        // It moves the same distance in every direction, so a single dot grows into a disc and not a square.
        func refined(_ side: Int, _ refinement: SmartMaskRefinement, _ level: (Int, Int) -> UInt8) throws -> [UInt8] {
            let pixels = (0..<side * side).map { level($0 % side, $0 / side) }
            let image = try #require(SmartMatteResult.makeGray8Image(pixels: pixels, width: side, height: side))
            let matte = SmartMatte(key: "refined-\(refinement)", image: image, instanceCount: 1, coverage: 0.3, isEmpty: false)
            return try grayPixels(#require(SmartMatteRefinement.refined(matte, refinement)))
        }
        let disc = try refined(64, SmartMaskRefinement(expand: 0.5)) { $0 == 32 && $1 == 32 ? 255 : 0 }
        #expect(disc[32 * 64 + 38] > 180 && disc[37 * 64 + 37] < 60 && disc[38 * 64 + 38] == 0)
        // A faint veil and small gaps can be cleaned away.
        let cleaned = try refined(64, SmartMaskRefinement(cleanBlack: 0.12, cleanWhite: 0.12)) {
            (20..<44).contains($0) && (20..<44).contains($1) ? 235 : 20
        }
        #expect(cleaned[2 * 64 + 2] == 0 && cleaned[32 * 64 + 32] == 255)

        // An adjustment layer keeps to the mask as a style does.
        var lift = PictureAdjustments()
        lift.exposure = 0.7
        var adjusted = grade
        adjusted.styleLayers = [.adjustmentBrush(name: "Subject Lift", adjustments: lift, mask: .smart, strength: 1)]
        adjusted.styleLayers[0].smartMask = config
        let lifted = engine.render(source, with: adjusted)
        #expect(ViewerParityFixtures.maximumDifference(base, lifted, in: leftRect, engine: engine) > 0.1)
        #expect(ViewerParityFixtures.maximumDifference(base, lifted, in: rightRect, engine: engine) < 0.002)

        // Missing matte leaves picture unchanged.
        var missingGrade = grade
        missingGrade.smartMattes.removeAll()
        let missing = engine.render(source, with: missingGrade)
        #expect(ViewerParityFixtures.maximumDifference(base, missing, in: source.extent, engine: engine) < 0.0001)

        // Empty matte leaves picture unchanged, even when invert is true.
        let emptyResult = try SmartMatteResult.empty(width: 64, height: 36)
        let emptyMatte = SmartMatte(key: "empty", image: emptyResult.image, instanceCount: 0, coverage: 0, isEmpty: true)
        var emptyGrade = grade
        emptyGrade.smartMattes.removeAll()
        emptyGrade.smartMattes.insert(emptyMatte, for: config.identity)
        let emptyRender = engine.render(source, with: emptyGrade)
        #expect(ViewerParityFixtures.maximumDifference(base, emptyRender, in: source.extent, engine: engine) < 0.0001)

        var emptyInvertedGrade = emptyGrade
        SmartMaskEditing.setInverted(true, on: &emptyInvertedGrade.styleLayers[0])
        if case .none = GradeEngine.coverage(of: emptyInvertedGrade.styleLayers[0], extent: source.extent,
                                             mattes: emptyInvertedGrade.smartMattes) {
            // Expected: empty inverted smart matte resolves to .none (never whole-frame).
        } else {
            Issue.record("Expected GradeEngine.coverage to return .none for empty inverted smart matte.")
        }
        let emptyInvertedRender = engine.render(source, with: emptyInvertedGrade)
        #expect(ViewerParityFixtures.maximumDifference(base, emptyInvertedRender, in: source.extent, engine: engine) < 0.0001)

        // Vertically asymmetric matte (top half only in CGImage y: 0..<18): top of CIImage (high y) changes, bottom (low y) stays untouched.
        let uniformColor = CIImage(color: CIColor(red: 0.15, green: 0.35, blue: 0.90))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let topHalfMatte = try syntheticMatte(width: 64, height: 36, rect: CGRect(x: 0, y: 0, width: 64, height: 18),
                                              key: "top-half-matte")
        var verticalGrade = Grade()
        verticalGrade.styleLayers = [layer]
        verticalGrade.smartMattes.insert(topHalfMatte, for: config.identity)
        let verticalBase = engine.render(uniformColor, with: Grade())
        let verticalRendered = engine.render(uniformColor, with: verticalGrade)
        let topRect = CGRect(x: 4, y: 22, width: 56, height: 10)
        let bottomRect = CGRect(x: 4, y: 4, width: 56, height: 10)
        #expect(ViewerParityFixtures.maximumDifference(verticalBase, verticalRendered, in: topRect, engine: engine) > 0.1)
        #expect(ViewerParityFixtures.maximumDifference(verticalBase, verticalRendered, in: bottomRect, engine: engine) < 0.002)

        // Scene-rendered grade with Glow blooms only inside the matte.
        // Build an S-Log3 image with bright highlights on both left and right sides.
        let bright = CIImage(color: CIColor(red: 0.92, green: 0.92, blue: 0.92)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let midDark = CIImage(color: CIColor(red: 0.35, green: 0.35, blue: 0.35)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let leftSpot = bright.cropped(to: CGRect(x: 8, y: 12, width: 8, height: 12))
        let rightSpot = bright.cropped(to: CGRect(x: 48, y: 12, width: 8, height: 12))
        let sceneImage = leftSpot.composited(over: rightSpot.composited(over: midDark)).cropped(to: midDark.extent)

        var sceneBaseGrade = Grade()
        sceneBaseGrade.input = .slog3Cine
        var sceneGlowGrade = sceneBaseGrade
        var glowLayer = StyleLayerDecision(name: "Glow", styleKey: "warm", strength: 1.0, texture: StyleTexture(glow: 1.0))
        SmartMaskEditing.apply(config, to: &glowLayer)
        sceneGlowGrade.styleLayers = [glowLayer]
        sceneGlowGrade.smartMattes.insert(matte, for: config.identity)

        let sceneBloomOutput = engine.sceneBloom(
            sceneImage, with: sceneGlowGrade, auto: nil, at: nil, referenceBounds: sceneImage.extent,
            resolve: { StockLook(rawValue: $0).map(Cube.init(stock:)) }
        )
        let bloomCI = try #require(sceneBloomOutput)
        let leftHalo = ViewerParityFixtures.pixels(bloomCI, in: CGRect(x: 18, y: 14, width: 6, height: 8), engine: engine)
        let rightHalo = ViewerParityFixtures.pixels(bloomCI, in: CGRect(x: 40, y: 14, width: 6, height: 8), engine: engine)
        let leftMax = leftHalo.map(\.x).max() ?? 0
        let rightMax = rightHalo.map(\.x).max() ?? 0
        #expect(leftMax > 0.01)
        #expect(rightMax < 0.0005)

        // Overlay appears in ViewerRenderFrame (non-export), never in export preview.
        let overlay = StyleMaskOverlay(layerID: layer.id, mode: .ruby)
        let viewerWithOverlay = ViewerRenderFrame(
            source: source, grade: grade, time: nil, bounds: source.extent,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil, maskOverlay: overlay
        ).image(using: engine)
        #expect(ViewerParityFixtures.maximumDifference(masked, viewerWithOverlay, in: rightRect, engine: engine) > 0.1)
        let exportPlan = ViewerParityFixtures.plan(width: 64, height: 36, normalizedCrop: CropGeometry.full)
        let exportPreview = ViewerRenderFrame(
            source: source, grade: grade, time: nil, bounds: source.extent,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: exportPlan, maskOverlay: overlay
        ).image(using: engine)
        #expect(ViewerParityFixtures.maximumDifference(masked, exportPreview, in: source.extent, engine: engine) <= 0.002)
    }

    @Test func cutBoundaryStrokeSuppressionExactSourceTimeAndEmptyTrackedInvertParity() throws {
        let dir = try makeTempDir("lutty-cut-suppression")
        defer { try? FileManager.default.removeItem(at: dir) }

        let width = 64
        let height = 36
        var frames: [MaskTrackFrameInput] = []
        // Frames 0..4 (0.0 .. 4/30s): active foreground; Frame 5 (5/30s): covered all-zero frame (subject left frame).
        for idx in 0..<6 {
            var pixels = [UInt8](repeating: 0, count: width * height)
            if idx < 5 {
                for y in 8..<28 {
                    for x in 16..<48 { pixels[y * width + x] = 255 }
                }
            }
            frames.append(MaskTrackFrameInput(pts: CMTime(value: CMTimeValue(idx), timescale: 30), shotIndex: 0, pixels: pixels))
        }

        let sourceURL = dir.appending(path: "clip.mp4")
        try Data("clip".utf8).write(to: sourceURL)
        let fp = try #require(SourceFingerprint(sourceURL))
        let cacheKey = try AnalysisCacheKey(
            source: fp, featureID: "masks.foreground.track", modelID: "stub", modelVersion: "v1",
            parameters: ["scope": "segment"], schemaVersion: 1
        )
        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let frameCache = MaskTrackFrameCache(maxFramesPerTrack: 16, maxTotalBytes: 8 * 1024 * 1024)
        let handle = try MaskTrackStore.save(
            width: width, height: height, frames: frames, cuts: [0.2],
            coverage: [MaskTrackRange(start: 0.0, end: 5.0 / 30.0)],
            for: cacheKey, cache: cache, frameCache: frameCache
        )
        let anchorCG = try #require(handle.decodeFrame(at: 0))
        let trackedMatte = SmartMatte(
            key: "tracked-cut-test", image: anchorCG, instanceCount: 1, coverage: 0.3,
            isEmpty: false, track: handle, sourceDuration: CMTime(seconds: 2.0, preferredTimescale: 600)
        )

        let config = SmartMaskConfig(kind: .subject)
        var layer = StyleLayerDecision(
            name: "Subject", styleKey: "warm", strength: 1.0,
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.2, hardness: 1.0)]
        )
        SmartMaskEditing.apply(config, to: &layer)
        var mattes = SmartMatteSet()
        mattes.insert(trackedMatte, for: config.identity)
        let extent = CGRect(x: 0, y: 0, width: width, height: height)

        // Covered frame (t = 2/30s): produces .mask.
        let coveredTime = CMTime(value: 2, timescale: 30)
        if case .mask = GradeEngine.coverage(of: layer, extent: extent, mattes: mattes, sourceTime: coveredTime) {
            // Expected.
        } else {
            Issue.record("Expected .mask coverage on covered tracked frame.")
        }

        // Uncovered frame past cut (t = 1.0s): returns .none WITHOUT leaking static layer.strokes!
        let pastCutTime = CMTime(seconds: 1.0, preferredTimescale: 600)
        if case .none = GradeEngine.coverage(of: layer, extent: extent, mattes: mattes, sourceTime: pastCutTime) {
            // Expected: static strokes suppressed past cut!
        } else {
            Issue.record("Static refinement brush strokes must NOT render past a tracked cut boundary.")
        }

        // Explicit `.invalid` sourceTime (timeline gap): returns nil / .none!
        #expect(trackedMatte.resolvedImage(atEditedTime: 0.0, sourceTime: .invalid, timeline: TimelineEdits()) == nil)
        if case .none = GradeEngine.coverage(of: layer, extent: extent, mattes: mattes, at: 0.0, sourceTime: .invalid) {
            // Expected.
        } else {
            Issue.record("Explicit .invalid sourceTime on a gap must return .none.")
        }

        // Covered all-zero frame (frame 5 = 5/30s) with `invert == true` and NO strokes:
        // both GradeEngine.coverage and SmartMaskEvaluator.evaluateCGImage return .none / nil (render <-> CLI parity).
        var invertedNoStrokes = layer
        invertedNoStrokes.strokes = []
        invertedNoStrokes.smartMask?.refinement.invert = true
        let emptyFrameTime = CMTime(value: 5, timescale: 30)
        if case .none = GradeEngine.coverage(of: invertedNoStrokes, extent: extent, mattes: mattes, sourceTime: emptyFrameTime) {
            // Expected.
        } else {
            Issue.record("All-zero tracked frame with invert == true and no strokes must return .none.")
        }
        #expect(SmartMaskEvaluator.evaluateCGImage(layer: invertedNoStrokes, mattes: mattes, sourceTime: emptyFrameTime) == nil)
    }

    @Test func brushMotionTrackInterpolationTrackerAndSmartBrushPromptExtractor() throws {
        // 1. BrushMotionTrack Codable, Hashable, interpolation (including shortest-arc rotation), and coverage.
        let track = BrushMotionTrack(
            anchorTime: 0.0,
            anchorBounds: CGRect(x: 0.20, y: 0.30, width: 0.10, height: 0.10),
            keyframes: [
                BrushTrackKeyframe(sourceTime: 0.0, tx: 0.0, ty: 0.0, scale: 1.0, rotation: 3.0, confidence: 1.0, visible: true),
                BrushTrackKeyframe(sourceTime: 1.0, tx: 0.4, ty: 0.2, scale: 1.5, rotation: -3.0, confidence: 0.8, visible: true),
            ],
            trackedRanges: [SmartMaskTimeRange(start: 0.0, end: 1.0)]
        )
        let roundTrack = try JSONDecoder().decode(BrushMotionTrack.self, from: JSONEncoder().encode(track))
        #expect(roundTrack == track)
        #expect(roundTrack.hashValue == track.hashValue)

        let mid = try #require(track.transform(atSourceTime: 0.5))
        #expect(abs(mid.tx - 0.2) < 1e-6)
        #expect(abs(mid.ty - 0.1) < 1e-6)
        #expect(abs(mid.scale - 1.25) < 1e-6)
        // Shortest arc from +3.0 rad to -3.0 rad passes through +pi (not 0!).
        #expect(abs(abs(mid.rotation) - .pi) < 0.05, "Expected shortest-arc angle near ±pi, got \(mid.rotation)")
        // Outside trackedRanges returns nil.
        #expect(track.transform(atSourceTime: 2.0) == nil)

        // 2. BrushMotionTracker tracks a moving textured target across frames and stops cleanly at a hard cut.
        let w = 128
        let h = 72
        func makeFrame(targetCenterX: Int, targetCenterY: Int, isCutScene: Bool = false) throws -> CGImage {
            var rgba = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let off = (y * w + x) * 4
                    if isCutScene {
                        rgba[off] = 240; rgba[off + 1] = 230; rgba[off + 2] = 40
                    } else {
                        // Subtle dark background gradient.
                        let bg = UInt8(30 + ((x + y) & 15))
                        rgba[off] = bg; rgba[off + 1] = bg; rgba[off + 2] = bg
                        // High-contrast 16x16 textured target (checker + bright core).
                        let dx = x - targetCenterX
                        let dy = y - targetCenterY
                        if abs(dx) <= 7 && abs(dy) <= 7 {
                            let stripe = ((dx + dy) & 2) == 0
                            rgba[off] = stripe ? 245 : 70
                            rgba[off + 1] = stripe ? 210 : 40
                            rgba[off + 2] = stripe ? 30 : 20
                        }
                    }
                }
            }
            return try #require(rgba.withUnsafeBytes { raw -> CGImage? in
                guard let provider = CGDataProvider(data: Data(raw) as CFData) else { return nil }
                return CGImage(
                    width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: w * 4, space: GradeEngine.sRGB,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                )
            })
        }

        // Target starts at (32, 36) top-left (normalized bottom-left: x=0.25, y=0.50), moves +6 px/frame right for 6 frames, then hard cut!
        var seq: [(pts: Double, image: CGImage)] = []
        for idx in 0..<8 {
            let isCut = idx >= 6
            let img = try makeFrame(targetCenterX: 32 + idx * 6, targetCenterY: 36, isCutScene: isCut)
            seq.append((pts: Double(idx) / 30.0, image: img))
        }
        let anchorStroke = StyleBrushStroke(
            points: [StyleMaskPoint(x: 32.0 / Double(w), y: 0.5)],
            radius: 0.08, hardness: 0.9
        )
        let tracked = try BrushMotionTracker.trackBrush(strokes: [anchorStroke], anchorTime: 0.0, frames: seq)
        // Should track up to frame 5 (t = 5/30s, dx = +30 px = +30/128 ≈ +0.234) and stop before the hard cut at frame 6.
        let kf5 = try #require(tracked.transform(atSourceTime: 5.0 / 30.0))
        #expect(kf5.visible == true)
        #expect(abs(kf5.tx - (30.0 / Double(w))) < 0.05, "Expected tracked tx near 0.234, got \(kf5.tx)")
        #expect(abs(kf5.ty) < 0.05, "Expected tracked ty near 0, got \(kf5.ty)")
        #expect(tracked.transform(atSourceTime: 7.0 / 30.0) == nil, "Brush tracker must stop cleanly at hard scene cut")

        // 3. SmartBrushPromptExtractor: interior positive points + tight box, negative points-only, and native-res ROI crop.
        let scribble: [CGPoint] = (0...10).map { i in
            CGPoint(x: 0.40 + Double(i) * 0.01, y: 0.50 + sin(Double(i) * 0.5) * 0.02)
        }
        let posPrompts = SmartBrushPromptExtractor.extractPrompts(
            fromNormalizedPoints: scribble, positive: true, sourceTime: 1.5, segmentID: nil, maxPoints: 5
        )
        #expect(!posPrompts.isEmpty && posPrompts.count <= 5)
        #expect(posPrompts.contains { if case .box = $0.kind { return true }; return false })
        #expect(posPrompts.allSatisfy { $0.isValid && $0.sourceTime == 1.5 })
        #expect(posPrompts.reduce(0) { $0 + $1.tokenCount } <= SmartMaskPrompt.maximumTokens)

        let negPrompts = SmartBrushPromptExtractor.extractPrompts(
            fromNormalizedPoints: scribble, positive: false, maxPoints: 4
        )
        #expect(!negPrompts.isEmpty && negPrompts.count <= 4)
        #expect(negPrompts.allSatisfy {
            if case .point(_, _, let positive) = $0.kind { return !positive }
            return false
        })

        // Tiny 20x16 px bee at (1000, 500) on 3840x2160 4K frame -> min 256x256 ROI crop centered on bee!
        let beePrompts = [
            SmartMaskPrompt(kind: .box(x: 1000.0 / 3840.0, y: 500.0 / 2160.0, width: 20.0 / 3840.0, height: 16.0 / 2160.0))
        ]
        let beeROI = try #require(SmartBrushPromptExtractor.roiCropRect(for: beePrompts, imageSize: CGSize(width: 3840, height: 2160)))
        #expect(beeROI.width == 256 && beeROI.height == 256)
        #expect(abs(beeROI.midX - 1010) <= 2 && abs(beeROI.midY - 508) <= 2)

        // Full-frame subject needs no ROI crop (returns nil).
        let hugePrompts = [SmartMaskPrompt(kind: .box(x: 0.05, y: 0.05, width: 0.90, height: 0.90))]
        #expect(SmartBrushPromptExtractor.roiCropRect(for: hugePrompts, imageSize: CGSize(width: 3840, height: 2160)) == nil)
    }
}

@Suite(.mediaTest, .tags(.media), .timeLimit(.minutes(2)))
struct SmartMaskMediaTests {
    enum MaskedFile: CaseIterable { case rotatedVideo, turnedAndCroppedPhoto }

    /// The mask is found on the upright source, so it has to follow every turn and crop on its way to the file.
    @Test(arguments: MaskedFile.allCases)
    func aSmartMaskIsInTheSamePlaceInThePreviewAndTheExportedFile(file: MaskedFile) async throws {
        let dir = try makeTempDir("lutty-smart-mask-export")
        defer { try? FileManager.default.removeItem(at: dir) }
        let isVideo = file == .rotatedVideo
        let source = dir.appending(path: isVideo ? "rotated.mov" : "photo.png")
        if isVideo {
            // A phone clip: 64x36 frames that are turned by 90 degrees when shown. A different colour in each quarter
            // shows any flip.
            try await writeTestVideo(
                to: source, width: 64, height: 36, frameRate: .rate30, frameCount: 15,
                transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0),
                colorForPixel: { _, x, y in
                    switch (x < 32, y < 18) {
                    case (true, true): (40, 180, 220)
                    case (false, true): (220, 70, 90)
                    case (true, false): (60, 200, 90)
                    case (false, false): (210, 170, 40)
                    }
                }
            )
        } else {
            try writeChartPNG(to: source)
        }

        let stub = StubMatteProvider()
        let resolver = SmartMaskResolver(provider: stub, cache: AnalysisCache(directory: dir.appending(path: "cache")))
        let config = SmartMaskConfig(
            kind: .subject, sourceTime: isVideo ? 0 : nil,
            refinement: isVideo ? SmartMaskRefinement() : SmartMaskRefinement(feather: 0.25, expand: 0.05)
        )
        var layer = StyleLayerDecision(name: "Mono Subject", styleKey: "mono", strength: 1.0)
        SmartMaskEditing.apply(config, to: &layer)
        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]
        if !isVideo {
            grade.geometry.quarterTurns = 1
            grade.cropRectangle = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        }

        let engine = GradeEngine()
        let prepared = try await SmartMaskResolver.$override.withValue(resolver) {
            try await engine.preparedGrade(for: source, with: grade)
        }
        #expect(stub.callCount == 1)
        // The later of two moments: the mask found at the start is held.
        let time = 0.3
        let original = isVideo ? try await VideoFrameTimeline.load(from: source).frame(at: time, input: .display).image
            : try engine.openStill(source)
        if isVideo {
            let matte = try #require(prepared.smartMattes.matte(for: config))
            #expect(matte.image.width == 36 && matte.image.height == 64)
            #expect(original.extent == CGRect(x: 0, y: 0, width: 36, height: 64))
        }

        let canvas = CGRect(origin: .zero, size: prepared.cropBounds(in: original.extent).size)
        func view(_ grade: Grade) -> CIImage {
            ViewerRenderFrame(source: original, grade: grade, time: isVideo ? time : nil, bounds: canvas,
                              zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil).image(using: engine)
        }
        let viewer = view(prepared)
        var plain = prepared
        plain.styleLayers = []
        let unmasked = view(plain)
        let plan = ViewerParityFixtures.plan(width: Int(canvas.width), height: Int(canvas.height),
                                             normalizedCrop: prepared.normalizedCrop(for: original.extent.size))
        let rendered = ProductionExport.render(original, plan: plan, grade: prepared, engine: engine, opaque: true, time: isVideo ? time : nil)
        #expect(ViewerParityFixtures.maximumDifference(viewer, rendered, in: canvas, engine: engine) <= 0.002)

        // One of the two people is in the upper left of the source. Nobody is below.
        let stack = FrameTransformStack(sourceExtent: original.extent, grade: prepared)
        func area(_ x: Double, fromBottom y: Double) -> CGRect {
            let centre = stack.sourceToOutput(CGPoint(x: x * original.extent.width, y: y * original.extent.height))
            return CGRect(x: centre.x.rounded(.down) - 1, y: centre.y.rounded(.down) - 1, width: 3, height: 3)
        }
        let person = area(0.28, fromBottom: 0.75), background = area(0.28, fromBottom: 0.25)
        #expect(ViewerParityFixtures.maximumDifference(unmasked, viewer, in: person, engine: engine) > 0.1)
        #expect(ViewerParityFixtures.maximumDifference(unmasked, viewer, in: background, engine: engine) < 0.002)

        func export(as name: String, with resolver: SmartMaskResolver) async throws -> (image: CIImage, warnings: [String]) {
            let url = dir.appending(path: name).appendingPathExtension(isVideo ? "mov" : "png")
            let published = try await SmartMaskResolver.$override.withValue(resolver) {
                try await ProductionExport.runVerified(
                    source: source, grade: grade, destination: url, preset: isVideo ? "high-def-video" : "custom",
                    aspect: "keep", includeLocation: false, settings: isVideo ? ["autoTrackMasks": "false"] : ["format": "png"]
                )
            }
            let image = isVideo ? try await VideoFrameTimeline.load(from: url).frame(at: time, input: .display).image
                : try engine.openStill(url)
            return (image, published.warnings)
        }
        let exported = try await export(as: "masked", with: resolver)
        #expect(exported.image.extent.size == canvas.size)
        #expect(ViewerParityFixtures.maximumDifference(viewer, exported.image, in: person, engine: engine) < 0.06)
        #expect(ViewerParityFixtures.maximumDifference(unmasked, exported.image, in: person, engine: engine) > 0.1)
        #expect(ViewerParityFixtures.maximumDifference(unmasked, exported.image, in: background, engine: engine) < 0.06)
        #expect(!exported.warnings.contains { $0.contains("found no subject") })

        // Where nothing is found the export says so and leaves the picture alone.
        let nobody = SmartMaskResolver(provider: StubMatteProvider(returnEmpty: true),
                                       cache: AnalysisCache(directory: dir.appending(path: "empty-cache")))
        let skipped = try await export(as: "skipped", with: nobody)
        #expect(skipped.warnings.contains("Layer 1 Subject mask found no subject; the layer is not applied."))
        #expect(ViewerParityFixtures.maximumDifference(unmasked, skipped.image, in: person, engine: engine) < 0.06)
    }
}
