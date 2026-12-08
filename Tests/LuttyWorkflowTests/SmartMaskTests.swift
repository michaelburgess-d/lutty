import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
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
    // MARK: 1. Codable

    @Test func codableLegacyAndSmartMaskRoundTrip() throws {
        // Legacy layer JSON without `smartMask` and with `"inverseBrush"`.
        let legacyJSON = Data("""
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "Warm Brush Out",
          "styleKey": "warm",
          "strength": 0.8,
          "enabled": true,
          "mask": "inverseBrush",
          "strokes": []
        }
        """.utf8)
        let legacy = try JSONDecoder().decode(StyleLayerDecision.self, from: legacyJSON)
        #expect(legacy.mask == .inverseBrush)
        #expect(legacy.smartMask == nil)
        #expect(legacy.maskChoice == .brush)
        #expect(legacy.maskInverted == true)

        // Sparse smartMask config gets default values.
        let sparse = try JSONDecoder().decode(SmartMaskConfig.self, from: Data(#"{"kind":"subject"}"#.utf8))
        #expect(sparse.kind == .subject)
        #expect(sparse.instances == nil)
        #expect(sparse.sourceTime == nil)
        #expect(sparse.refinement == SmartMaskRefinement(invert: false, feather: 0, expand: 0))

        // Full round-trip.
        let config = SmartMaskConfig(
            kind: .person,
            instances: [1, 2],
            sourceTime: 1.25,
            refinement: SmartMaskRefinement(invert: true, feather: 0.25, expand: -0.1)
        )
        var layer = StyleLayerDecision(name: "Portrait", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(config, to: &layer)
        let encoded = try JSONEncoder().encode(layer)
        let decoded = try JSONDecoder().decode(StyleLayerDecision.self, from: encoded)
        #expect(decoded == layer)
        #expect(decoded.maskChoice == .person)
        #expect(decoded.maskInverted == true)

        // Unknown kind decodes cleanly, is unsupported, and renders as skipped.
        let unknown = try JSONDecoder().decode(SmartMaskConfig.self, from: Data(#"{"kind":"vehicles"}"#.utf8))
        #expect(unknown.kind.rawValue == "vehicles")
        #expect(!unknown.kind.isSupported)
        let engine = GradeEngine()
        let source = ViewerParityFixtures.chart()
        var grade = Grade()
        var unknownLayer = StyleLayerDecision(name: "Vehicles", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(unknown, to: &unknownLayer)
        grade.styleLayers = [unknownLayer]
        let base = engine.render(source, with: Grade())
        let rendered = engine.render(source, with: grade)
        #expect(ViewerParityFixtures.maximumDifference(base, rendered, in: source.extent, engine: engine) < 0.0001)

        // Stage 2–3 click prompts, fineEdges, and camera kinds round-trip cleanly.
        let clickConfig = SmartMaskConfig(
            kind: .click,
            refinement: SmartMaskRefinement(invert: false, feather: 0.1, expand: 0.05, fineEdges: true),
            prompts: [
                SmartMaskPrompt(kind: .point(x: 0.5, y: 0.4, positive: true)),
                SmartMaskPrompt(kind: .box(x: 0.2, y: 0.2, width: 0.5, height: 0.5)),
            ],
            trackedSegments: [UUID()],
            modelVersion: "2.1-apple-883f578"
        )
        var clickLayer = StyleLayerDecision(name: "Click Layer", styleKey: "warm", strength: 0.8)
        SmartMaskEditing.apply(clickConfig, to: &clickLayer)
        try SmartMaskEditing.validate(clickLayer)
        let decodedClick = try JSONDecoder().decode(StyleLayerDecision.self, from: JSONEncoder().encode(clickLayer))
        #expect(decodedClick == clickLayer)
        #expect(decodedClick.maskChoice == .click)
        #expect(decodedClick.smartMask?.refinement.fineEdges == true)
        #expect(decodedClick.smartMask?.promptTokenCount == 3)

        // Portable form strips trackedSegments and per-prompt sourceTime/segmentID while keeping click prompts.
        let portableClick = SmartMaskEditing.portable(clickLayer)
        #expect(portableClick.smartMask?.trackedSegments.isEmpty == true)
        #expect(portableClick.smartMask?.prompts.count == 2)

        // Camera semantic kinds are supported.
        for camKind in [SmartMaskKind.cameraHair, .cameraSkin, .cameraSky] {
            #expect(camKind.isSupported && camKind.isCameraAuxiliary)
        }
    }

    // MARK: 2. Enum semantics

    @Test func smartModeSemanticsAndStackHelpers() {
        #expect(StyleMaskMode.smart.usesBrush == false)
        #expect(StyleMaskMode.smart.isSmart == true)
        #expect(StyleMaskMode.brush.usesBrush == true)
        #expect(StyleMaskMode.inverseBrush.usesBrush == true)
        #expect(StyleMaskMode.whole.usesBrush == false)

        var smartLayer = StyleLayerDecision(name: "Subject Warm", styleKey: "warm", strength: 0.75)
        SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &smartLayer)

        // StyleTileMembership ignores smart layers for both whole and brush.
        let membership = StyleTileMembership(key: "warm", layers: [smartLayer])
        #expect(membership.whole == .absent)
        #expect(membership.brush == .absent)

        // StyleTileSelection.toggle does not mistake a smart layer for a whole-frame layer.
        var stack = [smartLayer]
        let added = StyleTileSelection.toggle.apply(key: "warm", name: "Warm", to: &stack)
        #expect(stack.count == 2)
        #expect(added != smartLayer.id)

        // StyleStackEditing.audition targets a smart-masked LUT layer when refining with brush.
        let previewID = UUID()
        let auditioned = StyleStackEditing.audition(key: "cool", name: "Cool", previewID: previewID,
                                                    brushTarget: smartLayer.id, in: [smartLayer])
        #expect(auditioned.count == 1)
        #expect(auditioned[0].id == smartLayer.id && auditioned[0].styleKey == "cool")

        // Summary formatting.
        #expect(StyleStackEditing.summary(smartLayer) == "75%, Subject")
        var invertedPerson = StyleLayerDecision(name: "Person", styleKey: "cool", strength: 1.0)
        SmartMaskEditing.apply(SmartMaskConfig(kind: .person, refinement: SmartMaskRefinement(invert: true)), to: &invertedPerson)
        #expect(StyleStackEditing.summary(invertedPerson) == "100%, Person, inverted")
    }

    // MARK: 3. Choice and invert mapping

    @Test func choiceAndInvertMapping() {
        var layer = StyleLayerDecision(name: "Layer 1", styleKey: "warm")
        SmartMaskEditing.setChoice(.brush, on: &layer)
        #expect(layer.mask == .brush && !layer.maskInverted)

        SmartMaskEditing.setInverted(true, on: &layer)
        #expect(layer.mask == .inverseBrush && layer.maskInverted)
        SmartMaskEditing.setInverted(false, on: &layer)
        #expect(layer.mask == .brush && !layer.maskInverted)

        SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &layer)
        #expect(layer.mask == .smart && !layer.maskInverted)
        SmartMaskEditing.setInverted(true, on: &layer)
        #expect(layer.mask == .smart && layer.maskInverted)
        #expect(layer.smartMask?.refinement.invert == true)

        // Choosing Brush from an inverted smart layer preserves invert as .inverseBrush and clears smartMask.
        SmartMaskEditing.setChoice(.brush, on: &layer)
        #expect(layer.mask == .inverseBrush)
        #expect(layer.smartMask == nil)
        #expect(layer.maskChoice == .brush && layer.maskInverted)

        // Refinement edit keys.
        var smartA = StyleLayerDecision(name: "Layer 1", styleKey: "warm")
        SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &smartA)
        var smartFeather = smartA
        smartFeather.smartMask?.refinement.feather = 0.3
        #expect(SmartMaskEditing.refinementEditKey(from: smartA, to: smartFeather) == "mask-feather.\(smartA.id.uuidString)")
        var smartExpand = smartA
        smartExpand.smartMask?.refinement.expand = 0.1
        #expect(SmartMaskEditing.refinementEditKey(from: smartA, to: smartExpand) == "mask-expand.\(smartA.id.uuidString)")
        var smartBoth = smartFeather
        smartBoth.smartMask?.refinement.expand = 0.1
        #expect(SmartMaskEditing.refinementEditKey(from: smartA, to: smartBoth) == nil)
    }

    // MARK: 4. Refinery math

    @Test func refineryIdentityInvertExpandAndFeather() throws {
        let matte = try syntheticMatte(width: 64, height: 36, rect: CGRect(x: 16, y: 8, width: 32, height: 20),
                                       key: "refinery-test")
        let basePixels = try grayPixels(matte.image)
        let baseArea = basePixels.filter { $0 > 127 }.count
        #expect(baseArea == 32 * 20)

        // Identity is byte-identical.
        let idImage = try #require(SmartMatteRefinement.refined(matte, SmartMaskRefinement()))
        #expect(try grayPixels(idImage) == basePixels)

        // Invert flips 0 <-> 255 within ±1/255.
        let invImage = try #require(SmartMatteRefinement.refined(matte, SmartMaskRefinement(invert: true)))
        let invPixels = try grayPixels(invImage)
        for (a, b) in zip(basePixels, invPixels) {
            #expect(abs(Int(a) + Int(b) - 255) <= 1)
        }

        // Expand > 0 strictly grows area; expand < 0 strictly shrinks area.
        let grown = try #require(SmartMatteRefinement.refined(matte, SmartMaskRefinement(expand: 0.25)))
        let shrunk = try #require(SmartMatteRefinement.refined(matte, SmartMaskRefinement(expand: -0.25)))
        let grownArea = try grayPixels(grown).filter { $0 > 127 }.count
        let shrunkArea = try grayPixels(shrunk).filter { $0 > 127 }.count
        #expect(grownArea > baseArea)
        #expect(shrunkArea < baseArea)

        // Feather > 0 produces strictly intermediate values (0 < v < 255) along edges.
        let feathered = try #require(SmartMatteRefinement.refined(matte, SmartMaskRefinement(feather: 0.5)))
        let featheredPixels = try grayPixels(feathered)
        let intermediateCount = featheredPixels.filter { $0 > 0 && $0 < 255 }.count
        #expect(intermediateCount > 20)
    }

    // MARK: 5. Resolver and cache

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

    // MARK: 6. Render, invert, empty/missing, scene bloom & overlay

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

    // MARK: 7. Viewer vs Export parity with crop + quarter turn

    @Test func viewerAndExportParityWithSmartMaskCropAndQuarterTurn() throws {
        let engine = GradeEngine()
        let source = ViewerParityFixtures.chart(width: 64, height: 36)
        let matte = try syntheticMatte(width: 64, height: 36, rect: CGRect(x: 12, y: 6, width: 30, height: 22),
                                       key: "parity-matte")
        let config = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(invert: false, feather: 0.25, expand: 0.05))
        var layer = StyleLayerDecision(name: "Warm Subject", styleKey: "warm", strength: 0.85)
        SmartMaskEditing.apply(config, to: &layer)

        var grade = Grade()
        grade.styleLayers = [layer]
        grade.smartMattes.insert(matte, for: config.identity)
        grade.geometry.quarterTurns = 1
        grade.cropRectangle = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

        let canvas = grade.cropBounds(in: source.extent)
        let plan = ViewerParityFixtures.plan(
            width: Int(canvas.width), height: Int(canvas.height),
            normalizedCrop: grade.normalizedCrop(for: source.extent.size)
        )
        let bounds = CGRect(origin: .zero, size: canvas.size)
        let viewer = ViewerRenderFrame(
            source: source, grade: grade, time: nil, bounds: bounds,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
        ).image(using: engine)
        let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
        let diff = ViewerParityFixtures.maximumDifference(viewer, export, in: bounds, engine: engine)
        #expect(diff <= 0.002, "Smart mask viewer vs export diff \(diff)")
    }

    // MARK: 8. preparedGrade fills smartMattes

    @Test func preparedGradeFillsSmartMattesWithOverride() async throws {
        let dir = try makeTempDir("lutty-smart-mask-prepared")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "still.png")
        try writeChartPNG(to: file)

        let stub = StubMatteProvider()
        let resolver = SmartMaskResolver(provider: stub, cache: AnalysisCache(directory: dir.appending(path: "cache")))
        let config = SmartMaskConfig(kind: .subject)
        var layer = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(config, to: &layer)

        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]
        #expect(grade.smartMattes.isEmpty)

        let prepared = try await SmartMaskResolver.$override.withValue(resolver) {
            try await GradeEngine().preparedGrade(for: file, with: grade)
        }
        let matte = try #require(prepared.smartMattes.matte(for: config))
        #expect(!matte.isEmpty)
        #expect(stub.callCount == 1)
    }

    // MARK: 9. EditHistory labels and conflict-free matte patching

    @Test func editHistoryLabelsAndMattePatchHasNoConflict() throws {
        let media = URL(fileURLWithPath: "/tmp/smart-mask-history.png")
        let baseLayer = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 1.0)
        var before = Grade()
        before.styleLayers = [baseLayer]

        var afterSubject = before
        let subjectConfig = SmartMaskConfig(kind: .subject)
        SmartMaskEditing.apply(subjectConfig, to: &afterSubject.styleLayers[0])

        let changeSubject = EditHistoryChange(media: media, before: before, after: afterSubject)
        #expect(changeSubject.inferredScope == .styles)
        #expect(changeSubject.inferredLabel == "Mask Subject")

        var afterPerson = before
        SmartMaskEditing.apply(SmartMaskConfig(kind: .person), to: &afterPerson.styleLayers[0])
        #expect(EditHistoryChange(media: media, before: before, after: afterPerson).inferredLabel == "Mask Person")

        var afterInvert = afterSubject
        SmartMaskEditing.setInverted(true, on: &afterInvert.styleLayers[0])
        #expect(EditHistoryChange(media: media, before: afterSubject, after: afterInvert).inferredLabel == "Invert Mask")

        var afterFeather = afterSubject
        afterFeather.styleLayers[0].smartMask?.refinement.feather = 0.25
        #expect(EditHistoryChange(media: media, before: afterSubject, after: afterFeather).inferredLabel == "Refine Mask")

        // Prompt edits and tracking labels.
        var clickBase = before
        SmartMaskEditing.apply(SmartMaskConfig(kind: .click), to: &clickBase.styleLayers[0])
        var clickAdded = clickBase
        clickAdded.styleLayers[0].smartMask?.prompts = [SmartMaskPrompt(kind: .point(x: 0.5, y: 0.5, positive: true))]
        #expect(EditHistoryChange(media: media, before: clickBase, after: clickAdded).inferredLabel == "Add Mask Point")
        #expect(EditHistoryChange(media: media, before: clickAdded, after: clickBase).inferredLabel == "Clear Mask Points")

        var trackedAfter = afterSubject
        trackedAfter.styleLayers[0].smartMask?.trackedSegments = [UUID()]
        #expect(EditHistoryChange(media: media, before: afterSubject, after: trackedAfter).inferredLabel == "Track Mask")

        // Mask shortcuts are conflict-free.
        let profile = ShortcutProfile()
        #expect(profile.validationProblems().isEmpty)
        for action in [ShortcutAction.toggleMaskOverlay, .invertMask] {
            #expect(action.scope == .styles && action.group == .styles)
            for chord in action.defaults {
                #expect(chord.isValid && !chord.isReserved)
                #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
            }
        }

        // Record transition, patch runtime `smartMattes`, and verify undo succeeds without conflict.
        var history = EditHistory()
        let recorded = history.record([changeSubject], label: changeSubject.inferredLabel, scope: .styles)
        #expect(recorded)

        var liveGrade = afterSubject
        liveGrade.smartMattes.insert(try syntheticMatte(), for: subjectConfig.identity)

        let performed = history.perform(
            .undo, scope: .styles,
            current: { $0 == media ? liveGrade : nil },
            currentMark: { _ in .unmarked }
        )
        let undone = try #require(performed)
        let restored = try #require(undone.grades[media])
        #expect(restored.styleLayers[0].mask == .whole)
        #expect(restored.styleLayers[0].smartMask == nil)
    }

    // MARK: 10. Automation

    @Test func automationCaptureReplayValidationAndVersionChecks() throws {
        let baseLayer = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.8)
        var before = Grade()
        before.styleLayers = [baseLayer]

        var after = before
        let config = SmartMaskConfig(
            kind: .person,
            instances: [1],
            sourceTime: 2.5,
            refinement: SmartMaskRefinement(invert: true, feather: 0.2, expand: 0.1)
        )
        SmartMaskEditing.apply(config, to: &after.styleLayers[0])

        let capturedStep = try AutomationStep.capture(before: before, after: after, title: "Mask Person")
        let step = try #require(capturedStep)
        let workflow = AutomationWorkflow(name: "Smart Mask Flow", steps: [step])
        #expect(workflow.version == 11)
        try workflow.validate()

        // Round-trip JSON and replay on another grade.
        let data = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        #expect(decoded.version == 11)
        try decoded.validate()

        var target = Grade()
        target.styleLayers = [baseLayer]
        let replayed = try decoded.prepared(availableStyles: [:]).apply(to: target, isVideo: false)
        #expect(replayed.styleLayers[0].mask == .smart)
        let replayedConfig = try #require(replayed.styleLayers[0].smartMask)
        #expect(replayedConfig.kind == .person)
        #expect(replayedConfig.instances == nil)
        #expect(replayedConfig.sourceTime == nil)
        #expect(replayedConfig.refinement == config.refinement)

        // Reject out-of-range feather (2.0).
        var badAfter = before
        SmartMaskEditing.apply(
            SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(feather: 2.0)),
            to: &badAfter.styleLayers[0]
        )
        #expect(throws: Error.self) {
            _ = try AutomationStep.capture(before: before, after: badAfter, title: "Bad Feather")
        }

        // File declaring version 10 with a smart mask is rejected cleanly.
        var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        raw["version"] = 10
        let mislabelledData = try JSONSerialization.data(withJSONObject: raw)
        let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self, from: mislabelledData)
        do {
            try mislabelled.validate()
            Issue.record("Expected version 10 workflow with smart mask to fail validation.")
        } catch {
            #expect(error.localizedDescription.contains("version 11"))
        }

        // Plain workflow without smart masks keeps its legacy version.
        var plainAfter = before
        plainAfter.styleLayers[0].strength = 0.5
        let capturedPlain = try AutomationStep.capture(before: before, after: plainAfter, title: "Strength")
        let plainStep = try #require(capturedPlain)
        let plainWorkflow = AutomationWorkflow(name: "Plain", steps: [plainStep])
        #expect(plainWorkflow.version == 1)

        // Reject partial smart-mask merge where changedFields includes "mask" without "smartMask".
        var partialRaw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if var stepsArr = partialRaw["steps"] as? [[String: Any]],
           var stylesObj = stepsArr[0]["styles"] as? [String: Any],
           var changedFields = stylesObj["changedFields"] as? [String: [String]] {
            changedFields[baseLayer.id.uuidString] = ["mask"]
            stylesObj["changedFields"] = changedFields
            stepsArr[0]["styles"] = stylesObj
            partialRaw["steps"] = stepsArr
        }
        let partialWorkflow = try JSONDecoder().decode(
            AutomationWorkflow.self,
            from: try JSONSerialization.data(withJSONObject: partialRaw)
        )
        #expect(throws: Error.self) {
            try partialWorkflow.validate()
        }
    }

    // MARK: 11. PortableEditRecipe

    @Test func portableRecipeVersion5AndCopyEditsSemantics() throws {
        var source = Grade()
        var smartLayer = StyleLayerDecision(name: "Warm Subject", styleKey: "warm", strength: 0.7)
        SmartMaskEditing.apply(
            SmartMaskConfig(kind: .person, instances: [1, 2], sourceTime: 3.0,
                            refinement: SmartMaskRefinement(invert: false, feather: 0.15, expand: 0.05)),
            to: &smartLayer
        )
        let brushLayer = StyleLayerDecision(
            name: "Cool Brush",
            styleKey: "cool",
            strength: 0.5,
            mask: .brush,
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.1)]
        )
        source.styleLayers = [smartLayer, brushLayer]

        // Saved recipe: version 5, strips instances, sourceTime, and clip-specific brush strokes.
        let saved = try PortableEditRecipe(name: "Portrait Look", grade: source, groups: [.styles])
        #expect(saved.version == 5)
        let roundTripped = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(saved))
        #expect(roundTripped.version == 5)
        let appliedSaved = try roundTripped.applying(to: Grade(), groups: [.styles], availableStyles: [:])
        #expect(appliedSaved.styleLayers.count == 2)
        #expect(appliedSaved.styleLayers[0].mask == .smart)
        #expect(appliedSaved.styleLayers[0].smartMask?.instances == nil)
        #expect(appliedSaved.styleLayers[0].smartMask?.sourceTime == nil)
        #expect(appliedSaved.styleLayers[0].smartMask?.refinement.feather == 0.15)
        #expect(appliedSaved.styleLayers[1].mask == .brush)
        #expect(appliedSaved.styleLayers[1].strokes.isEmpty)

        // Mislabelled version 4 recipe with smart mask is rejected.
        var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        raw["version"] = 4
        let mislabelled = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: raw))
        #expect(throws: Error.self) {
            _ = try mislabelled.prepared(groups: [.styles], availableStyles: [:])
        }

        // Copy-edits keeps smart masks in portable form, strips hidden brush strokes on smart layers,
        // and omits static brush layers instead of promoting them to whole-frame grades.
        var sourceWithHiddenStrokes = source
        sourceWithHiddenStrokes.styleLayers[0].strokes = [
            StyleBrushStroke(points: [StyleMaskPoint(x: 0.2, y: 0.2)], radius: 0.1)
        ]
        let copied = try PortableEditRecipe(copyingEditsFrom: sourceWithHiddenStrokes, groups: [.styles])
        #expect(copied.version == 5)
        let appliedCopy = try copied.applying(to: Grade(), groups: [.styles], availableStyles: [:])
        #expect(appliedCopy.styleLayers.count == 1)
        #expect(appliedCopy.styleLayers[0].mask == .smart)
        #expect(appliedCopy.styleLayers[0].smartMask?.kind == .person)
        #expect(appliedCopy.styleLayers[0].smartMask?.instances == nil)
        #expect(appliedCopy.styleLayers[0].strokes.isEmpty)

        // Non-smart layer carrying stray smartMask is rejected by PortableEditRecipe.
        var strayGrade = Grade()
        var strayLayer = StyleLayerDecision(name: "Stray", styleKey: "warm", mask: .whole)
        strayLayer.smartMask = SmartMaskConfig(kind: .subject)
        strayGrade.styleLayers = [strayLayer]
        #expect(throws: Error.self) {
            _ = try PortableEditRecipe(name: "Bad", grade: strayGrade, groups: [.styles])
        }
        #expect(throws: Error.self) {
            _ = try PortableEditRecipe(copyingEditsFrom: strayGrade, groups: [.styles])
        }
    }

    // MARK: 14. Workstream B Hardening Tests (Pre-Invert, Circular EDT, GPU Fine Edges, Cut Suppression, Overlay, Tracking Brush)

    @Test func refinementAndConfigBackwardCompatibleCodableAndPruning() throws {
        // Legacy SmartMaskRefinement JSON without new fields decodes with zero defaults.
        let legacyRefJSON = Data(#"{"invert":true,"feather":0.2,"expand":-0.1}"#.utf8)
        let decodedRef = try JSONDecoder().decode(SmartMaskRefinement.self, from: legacyRefJSON)
        #expect(decodedRef.invert == true)
        #expect(decodedRef.feather == 0.2)
        #expect(decodedRef.expand == -0.1)
        #expect(decodedRef.fineEdges == false)
        #expect(decodedRef.cleanBlack == 0)
        #expect(decodedRef.cleanWhite == 0)
        #expect(decodedRef.temporalSmoothing == 0)
        #expect(decodedRef.cutFadeFrames == 0)
        #expect(decodedRef.isValid)

        // Full SmartMaskRefinement + excludedSegments round-trip.
        let fullRef = SmartMaskRefinement(
            invert: false, feather: 0.15, expand: 0.1, fineEdges: true,
            cleanBlack: 0.08, cleanWhite: 0.05, temporalSmoothing: 0.4, cutFadeFrames: 6
        )
        let segA = UUID()
        let fullConfig = SmartMaskConfig(
            kind: .subject, refinement: fullRef, excludedSegments: [segA]
        )
        let roundConfig = try JSONDecoder().decode(SmartMaskConfig.self, from: JSONEncoder().encode(fullConfig))
        #expect(roundConfig == fullConfig)
        #expect(roundConfig.excludedSegments == [segA])

        // SmartMatteSet.prune drops superseded identities while retaining active ones.
        var set = SmartMatteSet()
        let id1 = SmartMaskConfig(kind: .subject).identity
        let id2 = SmartMaskConfig(kind: .person).identity
        let id3 = SmartMaskConfig(kind: .click, prompts: [SmartMaskPrompt(kind: .point(x: 0.5, y: 0.5, positive: true))]).identity
        let m = try syntheticMatte(key: "prune-test")
        set.insert(m, for: id1)
        set.insert(m, for: id2)
        set.insert(m, for: id3)
        #expect(set.count == 3)
        set.prune(keeping: [id1, id3])
        #expect(set.count == 2)
        #expect(set.matte(for: id1) != nil)
        #expect(set.matte(for: id2) == nil)
        #expect(set.matte(for: id3) != nil)
    }

    @Test func preInvertDuplicateComplementarityAndPairedParallelBlending() throws {
        let width = 64
        let height = 36
        let matte = try syntheticMatte(
            width: width, height: height,
            rect: CGRect(x: 12, y: 6, width: 30, height: 22),
            key: "complement-matte"
        )
        let paintStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.80, y: 0.50)], radius: 0.14, hardness: 0.7, erases: false)
        let eraseStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.35, y: 0.50)], radius: 0.12, hardness: 0.7, erases: true)

        let baseRef = SmartMaskRefinement(
            invert: false, feather: 0.25, expand: 0.08, fineEdges: false, cleanBlack: 0.05, cleanWhite: 0.05
        )
        var invRef = baseRef
        invRef.invert = true

        let cfg1 = SmartMaskConfig(kind: .subject, refinement: baseRef)
        let cfg2 = SmartMaskConfig(kind: .subject, refinement: invRef)

        var layer1 = StyleLayerDecision(name: "Subject", styleKey: "warm", strength: 1.0, strokes: [paintStroke, eraseStroke])
        SmartMaskEditing.apply(cfg1, to: &layer1)
        var layer2 = StyleLayerDecision(name: "Background", styleKey: "cool", strength: 1.0, strokes: [paintStroke, eraseStroke])
        SmartMaskEditing.apply(cfg2, to: &layer2)

        var mattes = SmartMatteSet()
        mattes.insert(matte, for: cfg1.identity)

        // CPU SmartMaskEvaluator: Mask1 + Mask2 == 1.0 everywhere (including painted & erased brush strokes!).
        let eval1 = try #require(SmartMaskEvaluator.evaluateCGImage(layer: layer1, mattes: mattes))
        let eval2 = try #require(SmartMaskEvaluator.evaluateCGImage(layer: layer2, mattes: mattes))
        #expect(eval1.image.bitsPerComponent == 16, "Brush-composited smart mask should preserve 16-bit precision")
        let p1 = try #require(SmartMatteRefinement.extractGrayFloat(from: eval1.image))
        let p2 = try #require(SmartMatteRefinement.extractGrayFloat(from: eval2.image))
        var maxSumErr: Float = 0
        for (a, b) in zip(p1, p2) {
            maxSumErr = max(maxSumErr, abs((a + b) - 1.0))
        }
        #expect(maxSumErr < 0.002, "Expected Mask1 + Mask2 == 1 identically, max error \(maxSumErr)")

        // GPU GradeEngine.coverage: Mask1 + Mask2 == 1.0 everywhere even with fineEdges == true!
        let engine = GradeEngine()
        let guide = ViewerParityFixtures.chart(width: width, height: height)
        var fineLayer1 = layer1
        var fineLayer2 = layer2
        fineLayer1.smartMask?.refinement.fineEdges = true
        fineLayer2.smartMask?.refinement.fineEdges = true
        guard case .mask(let m1CI) = GradeEngine.coverage(of: fineLayer1, extent: guide.extent, mattes: mattes, guideSource: guide),
              case .mask(let m2CI) = GradeEngine.coverage(of: fineLayer2, extent: guide.extent, mattes: mattes, guideSource: guide) else {
            Issue.record("Expected .mask coverage for both complementary fine-edges layers")
            return
        }
        let m1Pixels = ViewerParityFixtures.pixels(m1CI, in: guide.extent, engine: engine)
        let m2Pixels = ViewerParityFixtures.pixels(m2CI, in: guide.extent, engine: engine)
        var maxGpuErr: Float = 0
        for (a, b) in zip(m1Pixels, m2Pixels) {
            maxGpuErr = max(maxGpuErr, abs((a.x + b.x) - 1.0))
        }
        #expect(maxGpuErr < 0.01, "Expected GPU Mask1 + Mask2 == 1 with fineEdges + strokes, max error \(maxGpuErr)")

        // Paired parallel blending: adjacent complementary layers with a feathered mask blend `m*L1(I0) + (1-m)*L2(I0)`
        // rather than serial `L2(mix(I0, L1(I0), m))`.
        let uniform = CIImage(color: CIColor(red: 0.45, green: 0.45, blue: 0.45))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let midMaskPixels = [UInt8](repeating: 128, count: width * height)
        let midMaskCG = try #require(SmartMatteResult.makeGray8Image(pixels: midMaskPixels, width: width, height: height))
        let midMatte = SmartMatte(key: "mid-50", image: midMaskCG, instanceCount: 1, coverage: 0.5, isEmpty: false)
        let pairCfg1 = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(invert: false))
        let pairCfg2 = SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(invert: true))
        var adj1 = PictureAdjustments()
        adj1.exposure = 1.5
        var adj2 = PictureAdjustments()
        adj2.exposure = -1.5
        var pLayer1 = StyleLayerDecision(name: "Bright", strength: 1.0, adjustments: adj1)
        SmartMaskEditing.apply(pairCfg1, to: &pLayer1)
        var pLayer2 = StyleLayerDecision(name: "Dark", strength: 1.0, adjustments: adj2)
        SmartMaskEditing.apply(pairCfg2, to: &pLayer2)
        var pairMattes = SmartMatteSet()
        pairMattes.insert(midMatte, for: pairCfg1.identity)

        let combined = engine.applyStyleLayers(uniform, layers: [pLayer1, pLayer2], mattes: pairMattes, resolve: { _ in nil })
        let l1Only = engine.adjustPicture(uniform, with: adj1, includeVignette: false)
        let l2Only = engine.adjustPicture(uniform, with: adj2, includeVignette: false)
        let sampleRect = CGRect(x: 30, y: 16, width: 2, height: 2)
        let cPx = try #require(ViewerParityFixtures.pixels(combined, in: sampleRect, engine: engine).first)
        let l1Px = try #require(ViewerParityFixtures.pixels(l1Only, in: sampleRect, engine: engine).first)
        let l2Px = try #require(ViewerParityFixtures.pixels(l2Only, in: sampleRect, engine: engine).first)
        let mWeight = Float(128.0 / 255.0)
        let expectedParallel = mWeight * l1Px.x + (1.0 - mWeight) * l2Px.x
        #expect(abs(cPx.x - expectedParallel) < 0.015,
                "Paired complementary layers should blend parallel m*L1(I0)+(1-m)*L2(I0): got \(cPx.x) vs \(expectedParallel)")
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

    @Test func circularExpandContractAvoidsDiagonalOverExpansionAndCleanLevelsWork() throws {
        // 64x64 matte with a single 1x1 foreground dot at center (32, 32).
        let size = 64
        var dot = [UInt8](repeating: 0, count: size * size)
        dot[32 * size + 32] = 255
        let dotCG = try #require(SmartMatteResult.makeGray8Image(pixels: dot, width: size, height: size))
        let dotMatte = SmartMatte(key: "circular-dot", image: dotCG, instanceCount: 1, coverage: 0.001, isEmpty: false)

        // expand = 0.5 -> radius = 0.5 * 0.2 * 64 = 6.4 px.
        let expanded = try #require(SmartMatteRefinement.refined(dotMatte, SmartMaskRefinement(expand: 0.5)))
        let px = try grayPixels(expanded)
        // Cardinal pixel at distance 6.0 (32 + 6, 32) is inside circle radius 6.4.
        #expect(px[32 * size + 38] > 180, "Cardinal distance 6.0 should be foreground")
        // Diagonal pixel at (32 + 5, 32 + 5) has Euclidean distance sqrt(50) ≈ 7.07 > 6.4 -> outside circle!
        // (Old square vImageMax_Planar8 would have made even (32 + 6, 32 + 6) at d=8.48 full 255!)
        #expect(px[37 * size + 37] < 60, "Diagonal distance 7.07 must stay outside circular radius 6.4")
        #expect(px[38 * size + 38] == 0, "Diagonal corner at distance 8.48 must be 0")

        // Clean Black / Clean White matte choke: clips faint 8% background veil to 0 and 92% hole to 255.
        var noisy = [UInt8](repeating: 20, count: size * size) // ~7.8% gray veil
        for y in 20..<44 {
            for x in 20..<44 { noisy[y * size + x] = 235 } // ~92.2% near-white foreground
        }
        let noisyCG = try #require(SmartMatteResult.makeGray8Image(pixels: noisy, width: size, height: size))
        let noisyMatte = SmartMatte(key: "noisy-veil", image: noisyCG, instanceCount: 1, coverage: 0.3, isEmpty: false)
        let cleaned = try #require(SmartMatteRefinement.refined(
            noisyMatte, SmartMaskRefinement(cleanBlack: 0.12, cleanWhite: 0.12)
        ))
        let cleanedPx = try grayPixels(cleaned)
        #expect(cleanedPx[2 * size + 2] == 0, "cleanBlack should eliminate 8% background veil")
        #expect(cleanedPx[32 * size + 32] == 255, "cleanWhite should solidify 92% foreground")
    }

    @Test func gpuAndCpuColorGuidedFilterSnapIsoluminantEdgesWithParity() throws {
        let width = 64
        let height = 36
        // Isoluminant red vs green boundary at x = 32 (both have Rec.709 luminance ~0.35, huge RGB contrast!).
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                if x < 32 {
                    rgba[off] = 220; rgba[off + 1] = 48; rgba[off + 2] = 48
                } else {
                    rgba[off] = 48; rgba[off + 1] = 112; rgba[off + 2] = 48
                }
            }
        }
        let guideCG = try #require(rgba.withUnsafeBytes { raw -> CGImage? in
            guard let provider = CGDataProvider(data: Data(raw) as CFData) else { return nil }
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: GradeEngine.sRGB,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        })

        // Soft ramp matte spanning x = 26...38.
        var soft = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let ramp = min(1.0, max(0.0, Double(38 - x) / 12.0))
                soft[y * width + x] = UInt8((ramp * 255.0).rounded())
            }
        }
        let softCG = try #require(SmartMatteResult.makeGray8Image(pixels: soft, width: width, height: height))

        // CPU 3-channel RGB guided filter snaps the isoluminant edge sharply.
        let cpuCG = try #require(MaskEdgeRefinement.applyGuidedFilter(to: softCG, guide: guideCG, radius: 4, epsilon: 1e-3))
        let cpuPx = try grayPixels(cpuCG)
        let softContrast = Int(soft[18 * width + 30]) - Int(soft[18 * width + 34])
        let cpuContrast = Int(cpuPx[18 * width + 30]) - Int(cpuPx[18 * width + 34])
        #expect(cpuContrast > softContrast + 30, "3-channel CPU guided filter should sharpen isoluminant RGB edge")

        // GPU MPSImageGuidedFilter produces matching sharp isoluminant edge with zero readback inside CIImage graph.
        let engine = GradeEngine()
        let softCI = CIImage(cgImage: softCG, options: [.colorSpace: NSNull()])
        let guideCI = CIImage(cgImage: guideCG)
        let gpuCI = MaskEdgeRefinement.applyGPUGuidedFilter(matte: softCI, guide: guideCI, radius: 4, epsilon: 1e-3)
        let gpuLeft = try #require(ViewerParityFixtures.pixels(gpuCI, in: CGRect(x: 30, y: 18, width: 1, height: 1), engine: engine).first).x
        let gpuRight = try #require(ViewerParityFixtures.pixels(gpuCI, in: CGRect(x: 34, y: 18, width: 1, height: 1), engine: engine).first).x
        let gpuContrast = Int(((gpuLeft - gpuRight) * 255.0).rounded())
        #expect(gpuContrast > softContrast + 30, "GPU MPSImageGuidedFilter should sharpen isoluminant RGB edge")
        #expect(abs(gpuContrast - cpuContrast) < 35, "GPU and CPU 3-channel guided filter should agree closely")
    }

    @Test func emptyMaskRubyAndAlphaOverlaysRenderBeforeFirstStroke() throws {
        let engine = GradeEngine()
        let source = CIImage(color: CIColor(red: 0.25, green: 0.55, blue: 0.30))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let emptyBrush = StyleLayerDecision(name: "Empty Brush", styleKey: "warm", strength: 1.0, mask: .brush, strokes: [])
        var grade = Grade()
        grade.styleLayers = [emptyBrush]

        let base = engine.render(source, with: grade)
        let ruby = engine.render(source, with: grade, maskOverlay: StyleMaskOverlay(layerID: emptyBrush.id, mode: .ruby))
        let alpha = engine.render(source, with: grade, maskOverlay: StyleMaskOverlay(layerID: emptyBrush.id, mode: .alpha))

        let rect = CGRect(x: 12, y: 12, width: 4, height: 4)
        let basePx = try #require(ViewerParityFixtures.pixels(base, in: rect, engine: engine).first)
        let rubyPx = try #require(ViewerParityFixtures.pixels(ruby, in: rect, engine: engine).first)
        let alphaPx = try #require(ViewerParityFixtures.pixels(alpha, in: rect, engine: engine).first)

        #expect(rubyPx.x > basePx.x + 0.20, "Ruby overlay on empty brush mask must tint unmasked frame red")
        #expect(alphaPx.x < 0.02 && alphaPx.y < 0.02 && alphaPx.z < 0.02,
                "Alpha overlay on empty brush mask must render solid black (0), got \(alphaPx)")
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

    // MARK: 13. Real Vision probe (opt-in)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LUTTY_VISION_MASK_PROBE"] == "1"))
    func realVisionPersonOnPortraitFixture() async throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let portrait = repoRoot.appending(path: "Samples/Fixtures/Portrait-PD-Gardner-1863.jpg")
        #expect(FileManager.default.fileExists(atPath: portrait.path))

        let cacheDir = try makeTempDir("lutty-vision-probe-cache")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let resolver = SmartMaskResolver(provider: VisionMatteProvider(), cache: AnalysisCache(directory: cacheDir))
        let matte = try await resolver.matte(for: SmartMaskConfig(kind: .person), source: portrait, grade: Grade())
        #expect(!matte.isEmpty)
        #expect((0.05...0.80).contains(matte.coverage), "Expected coverage in 5%..80%, got \(matte.coverage)")
        #expect(max(matte.image.width, matte.image.height) <= 1024)
    }
}

// MARK: 12. Media tier: video held matte + export parity + empty-matte warning

@Suite(.mediaTest, .tags(.media), .timeLimit(.minutes(2)))
struct SmartMaskMediaTests {
    @Test func videoHeldMatteAndExportParity() async throws {
        let dir = try makeTempDir("lutty-smart-mask-media")
        defer { try? FileManager.default.removeItem(at: dir) }

        let clipURL = dir.appending(path: "clip.mp4")
        try await writeTestVideo(to: clipURL, width: 64, height: 36, frameRate: .rate30, frameCount: 30,
                                 colorForPixel: { _, x, _ in
                                     // Distinct saturated colours across the frame so the stock Warm/Mono style makes a clear delta.
                                     x < 32 ? (40, 180, 220) : (210, 70, 90)
                                 })

        let stub = StubMatteProvider()
        let resolver = SmartMaskResolver(provider: stub, cache: AnalysisCache(directory: dir.appending(path: "cache")))
        let config = SmartMaskConfig(kind: .subject, sourceTime: 0.0)
        var layer = StyleLayerDecision(name: "Mono Subject", styleKey: "mono", strength: 1.0)
        SmartMaskEditing.apply(config, to: &layer)

        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]

        let engine = GradeEngine()
        let prepared = try await SmartMaskResolver.$override.withValue(resolver) {
            try await engine.preparedGrade(for: clipURL, with: grade)
        }
        #expect(stub.callCount == 1)

        // Held matte produces identical rendered output at t = 0 and t = 0.9 on constant-pattern video.
        let timeline = try await VideoFrameTimeline.load(from: clipURL)
        let frame0 = try await timeline.frame(at: 0.0, input: .display).image
        let frame9 = try await timeline.frame(at: 0.9, input: .display).image
        let render0 = engine.render(frame0, with: prepared, at: 0.0)
        let render9 = engine.render(frame9, with: prepared, at: 0.9)
        let temporalDiff = ViewerParityFixtures.maximumDifference(render0, render9, in: frame0.extent, engine: engine)
        #expect(temporalDiff <= 0.015, "Held matte at t=0 vs t=0.9 differed by \(temporalDiff)")

        // ProductionExport.run on a 64x36 PNG matches renderPreview (allowing for 8-bit dither/quantization).
        let stillURL = dir.appending(path: "still.png")
        try writeChartPNG(to: stillURL, width: 64, height: 36)
        let exportedURL = dir.appending(path: "exported.png")

        var stillGrade = Grade()
        stillGrade.autoMode = .off
        var stillLayer = StyleLayerDecision(name: "Warm Subject", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &stillLayer)
        stillGrade.styleLayers = [stillLayer]

        let settings: [String: String] = ["format": "png"]
        let plan = try await ProductionExport.plan(
            source: stillURL, grade: stillGrade, destination: exportedURL,
            preset: "custom", aspect: "keep", settings: settings
        )
        try await SmartMaskResolver.$override.withValue(resolver) {
            try await ProductionExport.run(
                source: stillURL, grade: stillGrade, destination: exportedURL,
                preset: "custom", aspect: "keep", includeLocation: false, settings: settings
            )
        }
        let preparedStill = try await SmartMaskResolver.$override.withValue(resolver) {
            try await engine.preparedGrade(for: stillURL, with: stillGrade)
        }
        let sourceImage = try engine.openStill(stillURL)
        let preview = ProductionExport.renderPreview(sourceImage, plan: plan, grade: preparedStill, engine: engine)
        let exportedImage = try #require(CIImage(contentsOf: exportedURL))
        let exportDiff = ViewerParityFixtures.maximumDifference(preview, exportedImage, in: preview.extent, engine: engine)
        #expect(exportDiff <= 0.02, "Exported PNG vs renderPreview differed by \(exportDiff)")

        // Empty matte produces a warning during ProductionExport.runVerified.
        let emptyStub = StubMatteProvider(returnEmpty: true)
        let emptyResolver = SmartMaskResolver(provider: emptyStub, cache: AnalysisCache(directory: dir.appending(path: "empty-cache")))
        let emptyExportURL = dir.appending(path: "exported-empty.png")
        let published = try await SmartMaskResolver.$override.withValue(emptyResolver) {
            try await ProductionExport.runVerified(
                source: stillURL, grade: stillGrade, destination: emptyExportURL,
                preset: "custom", aspect: "keep", includeLocation: false, settings: settings
            )
        }
        #expect(published.warnings.contains("Layer 1 Subject mask found no subject; the layer is not applied."))

        // Unsupported smart mask kind emits a dedicated unsupported warning during ProductionExport.runVerified.
        var unsupportedGrade = Grade()
        unsupportedGrade.autoMode = .off
        var unsupportedLayer = StyleLayerDecision(name: "Vehicles", styleKey: "warm", strength: 1.0)
        SmartMaskEditing.apply(SmartMaskConfig(kind: SmartMaskKind(rawValue: "vehicles")), to: &unsupportedLayer)
        unsupportedGrade.styleLayers = [unsupportedLayer]
        let unsupportedExportURL = dir.appending(path: "exported-unsupported.png")
        let unsupportedPublished = try await ProductionExport.runVerified(
            source: stillURL, grade: unsupportedGrade, destination: unsupportedExportURL,
            preset: "custom", aspect: "keep", includeLocation: false, settings: settings
        )
        #expect(unsupportedPublished.warnings.contains(
            "Layer 1 Vehicles mask is not supported by this version of Lutty; the layer is not applied."
        ))
    }

    @Test func rotatedVideoPreviewAndExportParity() async throws {
        let dir = try makeTempDir("lutty-smart-mask-rotated-video")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rotatedURL = dir.appending(path: "rotated.mov")
        // 90° clockwise rotation of 64x36 encoded frames -> 36x64 oriented portrait display.
        let quarterTurn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0)
        try await writeTestVideo(
            to: rotatedURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 15,
            transform: quarterTurn,
            colorForPixel: { _, x, y in
                // Distinct saturated colors in all four quadrants so X or Y flips produce a large delta.
                switch (x < 32, y < 18) {
                case (true, true): (40, 180, 220)
                case (false, true): (220, 70, 90)
                case (true, false): (60, 200, 90)
                case (false, false): (210, 170, 40)
                }
            }
        )

        let stub = StubMatteProvider()
        let resolver = SmartMaskResolver(provider: stub, cache: AnalysisCache(directory: dir.appending(path: "cache")))
        let config = SmartMaskConfig(kind: .subject, sourceTime: 0.0)
        var layer = StyleLayerDecision(name: "Mono Subject", styleKey: "mono", strength: 1.0)
        SmartMaskEditing.apply(config, to: &layer)

        var grade = Grade()
        grade.autoMode = .off
        grade.styleLayers = [layer]

        let engine = GradeEngine()
        let prepared = try await SmartMaskResolver.$override.withValue(resolver) {
            try await engine.preparedGrade(for: rotatedURL, with: grade)
        }
        let matte = try #require(prepared.smartMattes.matte(for: config))
        #expect(matte.image.width == 36 && matte.image.height == 64)

        let timeline = try await VideoFrameTimeline.load(from: rotatedURL)
        let frame = try await timeline.frame(at: 0.0, input: .display).image
        let exportVideo = try await ExportVideoSource(rotatedURL)
        #expect(frame.extent == exportVideo.bounds)
        #expect(frame.extent == CGRect(x: 0, y: 0, width: 36, height: 64))

        let canvas = CGRect(origin: .zero, size: frame.extent.size)
        let plan = ViewerParityFixtures.plan(width: Int(canvas.width), height: Int(canvas.height),
                                          normalizedCrop: CropGeometry.full)
        let viewer = ViewerRenderFrame(
            source: frame, grade: prepared, time: 0.0, bounds: canvas,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
        ).image(using: engine)
        let export = ProductionExport.render(frame, plan: plan, grade: prepared, engine: engine, opaque: true, time: 0.0)
        let diff = ViewerParityFixtures.maximumDifference(viewer, export, in: canvas, engine: engine)
        #expect(diff <= 0.002, "Rotated video viewer vs export diff \(diff)")

        // Verify asymmetric upper-half matte (centered at ny=0.25 in CGImage -> high y in CIImage) affects top, not bottom.
        let unmasked = engine.render(frame, with: Grade(), at: 0.0)
        let topRegion = CGRect(x: 4, y: 40, width: 28, height: 18)
        let bottomRegion = CGRect(x: 4, y: 4, width: 28, height: 18)
        #expect(ViewerParityFixtures.maximumDifference(unmasked, viewer, in: topRegion, engine: engine) > 0.1)
        #expect(ViewerParityFixtures.maximumDifference(unmasked, viewer, in: bottomRegion, engine: engine) < 0.002)
    }
}
