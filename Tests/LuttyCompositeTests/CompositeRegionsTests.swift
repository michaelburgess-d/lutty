@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyComposite

private func makeRegionsTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func renderRegionsRGBA8(of image: CIImage, canvas: CGRect, engine: GradeEngine) -> [UInt8] {
    let width = Int(canvas.width)
    let height = Int(canvas.height)
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    engine.context.render(
        image,
        toBitmap: &rgba,
        rowBytes: width * 4,
        bounds: canvas,
        format: .RGBA8,
        colorSpace: GradeEngine.rec709
    )
    return rgba
}

private func sampleRegionsTopLeftPixel(
    in rgba: [UInt8],
    width: Int,
    height: Int,
    nx: Double,
    ny: Double
) -> (r: UInt8, g: UInt8, b: UInt8) {
    let x = min(width - 1, max(0, Int((nx * Double(width)).rounded(.down))))
    let y = min(height - 1, max(0, Int((ny * Double(height)).rounded(.down))))
    let offset = (y * width + x) * 4
    return (rgba[offset], rgba[offset + 1], rgba[offset + 2])
}

/// Builds a synthetic 1D edge profile of `bins` elements where every interval in `activeRanges` has `activeValue`
/// and gaps have `0.0`.
private func makeProfile(bins: Int = 100, activeRanges: [Range<Int>], activeValue: Double = 0.6) -> [Double] {
    var profile = [Double](repeating: 0.0, count: bins)
    for range in activeRanges {
        for i in max(0, range.lowerBound)..<min(bins, range.upperBound) {
            profile[i] = activeValue
        }
    }
    return profile
}

private func writeQuadrantPNG(to url: URL, width: Int = 64, height: Int = 36) throws {
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: GradeEngine.sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
        throw LuttyError.message("Could not allocate quadrant PNG context.")
    }
    // Top-left: green (screen), Top-right: red (camera), Bottom-left: blue (content), Bottom-right: yellow (ignore)
    // CGContext memory row 0 is top of image.
    for y in 0..<height {
        for x in 0..<width {
            let isRight = x >= width / 2
            let isBottom = y >= height / 2
            let (r, g, b): (UInt8, UInt8, UInt8)
            switch (isRight, isBottom) {
            case (false, false): (r, g, b) = (25, 220, 45) // top-left green
            case (true, false):  (r, g, b) = (230, 30, 30) // top-right red
            case (false, true):  (r, g, b) = (30, 55, 230) // bottom-left blue
            case (true, true):   (r, g, b) = (235, 220, 25) // bottom-right yellow
            }
            let offset = (y * width + x) * 4
            ptr[offset + 0] = r
            ptr[offset + 1] = g
            ptr[offset + 2] = b
            ptr[offset + 3] = 255
        }
    }
    guard let cgImage = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw LuttyError.message("Could not create PNG destination.")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw LuttyError.message("Could not finalize quadrant PNG.")
    }
}

// MARK: - Pure Fast Single-Recording Composite Tests

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeRegionsTests {
    @Test func candidatePanelsHandleCommonMeetingLayoutsAndDarkThemeFallback() {
        let hd = CGSize(width: 1920, height: 1080)

        // 1. Screen on left (0.02..0.72) + right strip (0.76..0.98) with 3 stacked face tiles
        let col3Tile = makeProfile(bins: 100, activeRanges: [2..<72, 76..<98])
        let row3Tile = makeProfile(bins: 100, activeRanges: [4..<96])
        let threeFaces: [CompositeRect] = [
            CompositeRect(x: 0.82, y: 0.10, width: 0.10, height: 0.14),
            CompositeRect(x: 0.82, y: 0.43, width: 0.10, height: 0.14),
            CompositeRect(x: 0.82, y: 0.76, width: 0.10, height: 0.14),
        ]
        let stripPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: row3Tile,
            colEdgeProfile: col3Tile,
            frameSize: hd,
            faceRects: threeFaces
        )
        #expect(stripPanels.count == 4, "Expected 1 screen panel + 3 right-strip camera tiles, got \(stripPanels.count)")
        #expect(stripPanels.contains(where: { $0.width > 0.60 && $0.height > 0.80 }))
        let rightTiles = stripPanels.filter { $0.x >= 0.72 }
        #expect(rightTiles.count == 3)

        // 2. Two-by-two gallery (2 cols × 2 rows)
        let col2x2 = makeProfile(bins: 100, activeRanges: [4..<48, 52..<96])
        let row2x2 = makeProfile(bins: 100, activeRanges: [4..<48, 52..<96])
        let galleryPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: row2x2,
            colEdgeProfile: col2x2,
            frameSize: hd
        )
        #expect(galleryPanels.count == 4)

        // 3. Single full-frame speaker (no gaps, one large centered face)
        let fullCol = makeProfile(bins: 100, activeRanges: [0..<100])
        let fullRow = makeProfile(bins: 100, activeRanges: [0..<100])
        let speakerPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: fullRow,
            colEdgeProfile: fullCol,
            frameSize: hd,
            faceRects: [CompositeRect(x: 0.36, y: 0.20, width: 0.28, height: 0.42)]
        )
        #expect(speakerPanels.count == 1)
        #expect(speakerPanels[0].width > 0.95 && speakerPanels[0].height > 0.95)

        // 4. Letterboxed share (top/bottom black bars 0..14% and 86..100%)
        let lbCol = makeProfile(bins: 100, activeRanges: [5..<95])
        let lbRow = makeProfile(bins: 100, activeRanges: [14..<86])
        let lbPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: lbRow,
            colEdgeProfile: lbCol,
            frameSize: hd
        )
        #expect(lbPanels.count == 1)
        #expect(abs(lbPanels[0].y - 0.14) < 0.02)
        #expect(abs(lbPanels[0].height - 0.72) < 0.02)

        // 5. Dark-theme / full-bleed share with no gap profiles + small right-edge faces -> face fallback!
        let darkFallback = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: fullRow,
            colEdgeProfile: fullCol,
            frameSize: hd,
            faceRects: [
                CompositeRect(x: 0.84, y: 0.12, width: 0.08, height: 0.10),
                CompositeRect(x: 0.84, y: 0.44, width: 0.08, height: 0.10),
            ]
        )
        #expect(darkFallback.count == 3, "Expected 1 complementary screen + 2 face tiles in dark-theme fallback")
        #expect(darkFallback.contains(where: { $0.width >= 0.65 && $0.height >= 0.90 }))
    }

    @Test func classificationOCRLabelsMultiStretchSplittingAndActiveSpeaker() throws {
        let hd = CGSize(width: 1920, height: 1080)
        let screenRect = CompositeRect(x: 0.02, y: 0.06, width: 0.70, height: 0.82)
        let cam1Rect = CompositeRect(x: 0.75, y: 0.06, width: 0.22, height: 0.38)
        let cam2Rect = CompositeRect(x: 0.75, y: 0.48, width: 0.22, height: 0.38)
        let toolbarRect = CompositeRect(x: 0.10, y: 0.91, width: 0.80, height: 0.07)

        let screenMetrics = CompositeRegionPanelMetrics(rect: screenRect, flatness: 0.75, edgeSharpness: 0.60, textureEnergy: 0.10, borderHighlightScore: 0.0)
        let cam1MetricsHighlight = CompositeRegionPanelMetrics(rect: cam1Rect, flatness: 0.20, edgeSharpness: 0.15, textureEnergy: 0.55, borderHighlightScore: 0.78)
        let cam2MetricsQuiet = CompositeRegionPanelMetrics(rect: cam2Rect, flatness: 0.20, edgeSharpness: 0.15, textureEnergy: 0.50, borderHighlightScore: 0.04)

        let facesStretch1 = [
            CompositeRegionFaceObservation(rect: CompositeRect(x: 0.81, y: 0.14, width: 0.10, height: 0.16), mouthOpenRatio: 0.08, confidence: 0.96),
            CompositeRegionFaceObservation(rect: CompositeRect(x: 0.81, y: 0.56, width: 0.10, height: 0.16), mouthOpenRatio: 0.02, confidence: 0.95),
        ]
        let ocrStretch1 = [
            CompositeRegionOCRText(text: "Architecture Overview", rect: CompositeRect(x: 0.08, y: 0.12, width: 0.40, height: 0.06)),
            CompositeRegionOCRText(text: "Latency budget and pipeline", rect: CompositeRect(x: 0.08, y: 0.22, width: 0.45, height: 0.05)),
            CompositeRegionOCRText(text: "Priya", rect: CompositeRect(x: 0.77, y: 0.39, width: 0.10, height: 0.04)),
            CompositeRegionOCRText(text: "Sam", rect: CompositeRect(x: 0.77, y: 0.81, width: 0.08, height: 0.04)),
            CompositeRegionOCRText(text: "Mute", rect: CompositeRect(x: 0.20, y: 0.93, width: 0.08, height: 0.04)),
        ]

        // Stretch 1 at t = 0, 2, 4 (screen + 2 cameras + toolbar), with transient popup glitch at t = 2.0 (ignored by stability)
        let s0 = CompositeRegionSampleObservation(
            timeSeconds: 0.0,
            faces: facesStretch1,
            ocrTexts: ocrStretch1,
            panelMetrics: [screenMetrics, cam1MetricsHighlight, cam2MetricsQuiet],
            predetectedPanels: [screenRect, cam1Rect, cam2Rect, toolbarRect]
        )
        let s1 = CompositeRegionSampleObservation(
            timeSeconds: 2.0,
            faces: facesStretch1,
            ocrTexts: ocrStretch1,
            panelMetrics: [screenMetrics, cam1MetricsHighlight, cam2MetricsQuiet],
            predetectedPanels: [screenRect, cam1Rect, cam2Rect, toolbarRect]
        )
        let s2 = CompositeRegionSampleObservation(
            timeSeconds: 4.0,
            faces: facesStretch1,
            ocrTexts: ocrStretch1,
            panelMetrics: [screenMetrics, cam1MetricsHighlight, cam2MetricsQuiet],
            predetectedPanels: [screenRect, cam1Rect, cam2Rect, toolbarRect]
        )

        // Stretch 2 at t = 6, 8, 10: screen share stops -> 2 side-by-side cameras; mouth movement identifies Cam 2 ("Sam")
        let leftCam = CompositeRect(x: 0.04, y: 0.12, width: 0.44, height: 0.74)
        let rightCam = CompositeRect(x: 0.52, y: 0.12, width: 0.44, height: 0.74)
        let ocrStretch2 = [
            CompositeRegionOCRText(text: "Priya", rect: CompositeRect(x: 0.06, y: 0.80, width: 0.12, height: 0.04)),
            CompositeRegionOCRText(text: "Sam", rect: CompositeRect(x: 0.54, y: 0.80, width: 0.12, height: 0.04)),
        ]
        func makeStretch2Sample(t: Double, mouthA: Double, mouthB: Double) -> CompositeRegionSampleObservation {
            CompositeRegionSampleObservation(
                timeSeconds: t,
                faces: [
                    CompositeRegionFaceObservation(rect: CompositeRect(x: 0.18, y: 0.25, width: 0.16, height: 0.28), mouthOpenRatio: mouthA, confidence: 0.95),
                    CompositeRegionFaceObservation(rect: CompositeRect(x: 0.66, y: 0.25, width: 0.16, height: 0.28), mouthOpenRatio: mouthB, confidence: 0.95),
                ],
                ocrTexts: ocrStretch2,
                panelMetrics: [
                    CompositeRegionPanelMetrics(rect: leftCam, flatness: 0.15, edgeSharpness: 0.10, textureEnergy: 0.60, borderHighlightScore: 0.05),
                    CompositeRegionPanelMetrics(rect: rightCam, flatness: 0.15, edgeSharpness: 0.10, textureEnergy: 0.60, borderHighlightScore: 0.05),
                ],
                predetectedPanels: [leftCam, rightCam]
            )
        }
        let s3 = makeStretch2Sample(t: 6.0, mouthA: 0.02, mouthB: 0.02)
        let s4 = makeStretch2Sample(t: 8.0, mouthA: 0.02, mouthB: 0.11)
        let s5 = makeStretch2Sample(t: 10.0, mouthA: 0.02, mouthB: 0.03)

        let result = CompositeRegions.analyze(
            samples: [s0, s1, s2, s3, s4, s5],
            frameSize: hd,
            durationSeconds: 12.0,
            recordingPath: "/tmp/call.mp4"
        )

        #expect(result.stretches.count == 2)
        #expect(abs(result.stretches[0].startSeconds - 0.0) < 1e-6)
        #expect(abs(result.stretches[0].endSeconds - 6.0) < 1e-6)
        #expect(abs(result.stretches[1].startSeconds - 6.0) < 1e-6)
        #expect(abs(result.stretches[1].endSeconds - 12.0) < 1e-6)

        // Stretch 1 assertions: Screen, 2 named Cameras, 1 Ignore toolbar; Priya wins by highlight border!
        let st1 = result.stretches[0]
        #expect(st1.regions.contains(where: { $0.role == .screen }))
        #expect(st1.regions.contains(where: { $0.role == .ignore }))
        let priya1 = try #require(st1.regions.first(where: { $0.role == .camera && $0.label == "Camera · Priya" }))
        let sam1 = try #require(st1.regions.first(where: { $0.role == .camera && $0.label == "Camera · Sam" }))
        #expect(priya1.isPresenter == true)
        #expect(sam1.isPresenter == false)
        #expect(st1.activeSpeakerRegionID == priya1.id)

        // Stretch 2 assertions: Sam wins by secondary mouth activity variance!
        let st2 = result.stretches[1]
        let sam2 = try #require(st2.regions.first(where: { $0.role == .camera && $0.label == "Camera · Sam" }))
        #expect(sam2.isPresenter == true)
        #expect(st2.activeSpeakerRegionID == sam2.id)
    }

    @Test func resolutionWarningsFlagUpscalingWithAndWithoutFocusRegion() throws {
        let project = CompositeProject(
            id: "warn-1",
            name: "Resolution Flags",
            sources: [
                CompositeSource(
                    id: "cam",
                    path: "/tmp/call.mp4",
                    role: .camera,
                    label: "Camera · Priya",
                    durationSeconds: 10,
                    region: CompositeSourceRegion(
                        rect: CompositeRect(x: 0.78, y: 0.05, width: 0.1667, height: 0.1667), // ~320×180 in 1080p
                        isPresenter: true
                    )
                ),
                CompositeSource(
                    id: "scr",
                    path: "/tmp/call.mp4",
                    role: .screen,
                    label: "Screen",
                    durationSeconds: 10,
                    region: CompositeSourceRegion(
                        rect: CompositeRect(x: 0.0, y: 0.0, width: 0.78, height: 0.85) // ~1498×918 in 1080p
                    )
                ),
            ],
            scenes: [
                // Scene 1: Presenter layout -> camera in small circle (~378px) = ~2.1× (warns), screen in panel (~1536×907) = ~1.0× (no warn)
                CompositeScene(id: "s1", startSeconds: 0, durationSeconds: 4, layoutID: "presenter", focusSourceID: "scr", cameraSourceID: "cam"),
                // Scene 2: Talking head full-frame 1920×1080 -> 320×180 enlarged 6.0×!
                CompositeScene(id: "s2", startSeconds: 4, durationSeconds: 3, layoutID: "camera", cameraSourceID: "cam"),
                // Scene 3: Screen with tight 0.4×0.4 focusRegion zoom (~599×367 into ~1536×907 -> ~2.5× warn!)
                CompositeScene(
                    id: "s3",
                    startSeconds: 7,
                    layoutID: "presenter",
                    focusSourceID: "scr",
                    cameraSourceID: "cam",
                    focusRegion: CompositeRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4)
                ),
            ]
        )

        let plan = try CompositePlanner.plan(project)
        let warnings = CompositeRegions.resolutionWarnings(
            for: plan,
            sourceNaturalSizes: ["/tmp/call.mp4": CGSize(width: 1920, height: 1080)],
            threshold: 1.5
        )

        // Talking head scene warns loudly (> 5.5x)
        let talkingHeadWarn = try #require(warnings.first(where: { $0.sceneID == "s2" && $0.sourceID == "cam" }))
        #expect(talkingHeadWarn.scaleFactor > 5.5)
        #expect(talkingHeadWarn.message.localizedCaseInsensitiveContains("soft"))

        // Unzoomed screen in Scene 1 does NOT warn (~1.0x)
        #expect(!warnings.contains(where: { $0.sceneID == "s1" && $0.sourceID == "scr" }))

        // Zoomed screen in Scene 3 DOES warn (~2.5x)
        let zoomedScreenWarn = try #require(warnings.first(where: { $0.sceneID == "s3" && $0.sourceID == "scr" }))
        #expect(zoomedScreenWarn.scaleFactor > 2.0)
    }

    @Test func cleanupPresetsPrivacySuggestionAndPlannerStretchBehavior() throws {
        let stretch1 = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 5,
            regions: [
                CompositeDetectedRegion(id: "r-scr", role: .screen, rect: CompositeRect(x: 0.0, y: 0.0, width: 0.75, height: 1.0), label: "Screen"),
                CompositeDetectedRegion(id: "r-cam1", role: .camera, rect: CompositeRect(x: 0.76, y: 0.05, width: 0.22, height: 0.35), label: "Camera · Priya", isPresenter: true),
                CompositeDetectedRegion(id: "r-ign", role: .ignore, rect: CompositeRect(x: 0.05, y: 0.90, width: 0.65, height: 0.08), label: "Toolbar"),
            ],
            activeSpeakerRegionID: "r-cam1"
        )
        let stretch2 = CompositeRegionStretch(
            id: "stretch-2",
            startSeconds: 5,
            endSeconds: 10,
            regions: [
                CompositeDetectedRegion(id: "r-cam2", role: .camera, rect: CompositeRect(x: 0.10, y: 0.10, width: 0.80, height: 0.80), label: "Camera · Sam", isPresenter: true),
            ],
            activeSpeakerRegionID: "r-cam2"
        )

        let base = CompositeProject.fromSingleRecording(
            name: "Product Demo",
            recordingPath: "/tmp/demo.mp4",
            stretches: [stretch1, stretch2],
            durationSeconds: 10.0,
            hasAudio: true
        )
        try base.validate()

        // Zero clock offset & single non-duplicate audio carrier
        #expect(base.sources.allSatisfy { $0.offsetSeconds == 0 })
        #expect(!CompositeAnalysis.requiresAudioSync(between: base.sources[0], and: base.sources[1]))

        // Privacy suggestion is active because the Toolbar ignore region overlaps the Screen region and hideIgnoredRegions is false
        #expect(CompositeRegions.privacySuggestionActive(in: base) == true)

        // Planner selects stretch-scoped sources and deduplicates audio to exactly 1 voice
        let basePlan = try CompositePlanner.plan(base)
        #expect(basePlan.audioVoices.count == 1)
        let t2 = try #require(basePlan.frameState(at: CMTime(seconds: 2.0, preferredTimescale: 600)))
        #expect(t2.slotSamples[.focus]?.sourceID == "s1-screen-1")
        #expect(t2.slotSamples[.camera]?.sourceID == "s1-camera-1")
        let t7 = try #require(basePlan.frameState(at: CMTime(seconds: 7.0, preferredTimescale: 600)))
        #expect(t7.slotSamples[.camera]?.sourceID == "s2-camera-1")

        // 1. Tidy preset: enables Hide Others, applies silence trim, cleans voice
        let tidy = CompositeRegions.applyCleanupPreset(.tidy, to: base, silenceTrim: (start: 1.0, end: 9.0))
        try tidy.validate()
        #expect(tidy.hideIgnoredRegions == true)
        #expect(CompositeRegions.privacySuggestionActive(in: tidy) == false)
        let tidyPlan = try CompositePlanner.plan(tidy)
        #expect(abs(tidyPlan.duration.seconds - 8.0) < 0.05)
        #expect(tidyPlan.audioVoices.count == 1)
        #expect(tidyPlan.audioVoices[0].audioEdits.voiceMode == .isolate)
        #expect(tidyPlan.audioVoices[0].audioEdits.normalizeLoudness == true)

        // 2. Presenter preset: inserts opening title card, uses presenter layout on screen+camera stretches,
        //    and falls back to camera layout (without duplicating camera into focus) on camera-only stretches (R11).
        let presenter = CompositeRegions.applyCleanupPreset(.presenter, to: base)
        try presenter.validate()
        #expect(presenter.scenes.first?.layoutID == "title-card")
        #expect(presenter.scenes.first?.titleCard?.title == "Product Demo")
        #expect(presenter.scenes.first?.titleCard?.speaker == "Priya")
        #expect(presenter.scenes.count == 3)
        #expect(presenter.scenes[1].layoutID == "presenter")
        #expect(presenter.scenes[1].focusSourceID == "s1-screen-1")
        #expect(presenter.scenes[1].cameraSourceID == "s1-camera-1")
        #expect(presenter.scenes[2].layoutID == "camera")
        #expect(presenter.scenes[2].focusSourceID == nil)
        #expect(presenter.scenes[2].cameraSourceID == "s2-camera-1")

        // 3. Screen-only preset: full-frame focus-only layout with no camera slot
        let screenOnly = CompositeRegions.applyCleanupPreset(.screenOnly, to: base)
        try screenOnly.validate()
        #expect(screenOnly.scenes.allSatisfy { $0.layoutID == "screen-only" })
        let screenOnlyLayout = try #require(screenOnly.layout(forID: "screen-only"))
        #expect(screenOnlyLayout.slots.count == 1 && screenOnlyLayout.slots[0].role == .focus)

        // 4. Talking-head preset: full-frame camera layout
        let talkingHead = CompositeRegions.applyCleanupPreset(.talkingHead, to: base)
        try talkingHead.validate()
        #expect(talkingHead.scenes.allSatisfy { $0.layoutID == "camera" })

        // 5. Backward compatibility: JSON without ignoreRegions / hideIgnoredRegions / region / cameraSourceID decodes cleanly
        let legacyProject = CompositeProject(
            id: "legacy-1",
            name: "Legacy Project",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "camera"),
            ]
        )
        let encodedLegacy = try legacyProject.encodeJSON()
        var legacyDict = try #require(JSONSerialization.jsonObject(with: encodedLegacy) as? [String: Any])
        legacyDict.removeValue(forKey: "ignoreRegions")
        legacyDict.removeValue(forKey: "hideIgnoredRegions")
        if var rawSources = legacyDict["sources"] as? [[String: Any]], !rawSources.isEmpty {
            rawSources[0].removeValue(forKey: "region")
            rawSources[0].removeValue(forKey: "trimStartSeconds")
            rawSources[0].removeValue(forKey: "trimEndSeconds")
            rawSources[0].removeValue(forKey: "audioEdits")
            legacyDict["sources"] = rawSources
        }
        if var rawScenes = legacyDict["scenes"] as? [[String: Any]], !rawScenes.isEmpty {
            rawScenes[0].removeValue(forKey: "cameraSourceID")
            legacyDict["scenes"] = rawScenes
        }
        let strippedLegacyData = try JSONSerialization.data(withJSONObject: legacyDict)
        let decodedLegacy = try CompositeProject.decodeJSON(strippedLegacyData)
        #expect(decodedLegacy.ignoreRegions.isEmpty)
        #expect(decodedLegacy.hideIgnoredRegions == false)
        #expect(decodedLegacy.sources[0].region == nil)
        #expect(decodedLegacy.sources[0].trimStartSeconds == nil)
        #expect(decodedLegacy.sources[0].audioEdits == nil)
        #expect(decodedLegacy.scenes[0].cameraSourceID == nil)
    }

    @Test func fastStillRenderCropsVirtualRegionsAndAppliesHideOthersBlurAndCover() async throws {
        let dir = try makeRegionsTempDir("LuttyCompositeRegionsFastRender")
        defer { try? FileManager.default.removeItem(at: dir) }

        let quadURL = dir.appendingPathComponent("quad.png")
        try writeQuadrantPNG(to: quadURL, width: 64, height: 36)

        // 2 virtual regions carved from ONE quadrant PNG:
        // - screen = top-left green quadrant (0..0.5, 0..0.5)
        // - camera = top-right red quadrant (0.5..1.0, 0..0.5)
        let project = CompositeProject(
            id: "fast-quad",
            name: "Quadrant Regions",
            sources: [
                CompositeSource(
                    id: "scr",
                    path: quadURL.path,
                    role: .screen,
                    isStillImage: true,
                    region: CompositeSourceRegion(rect: CompositeRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5))
                ),
                CompositeSource(
                    id: "cam",
                    path: quadURL.path,
                    role: .camera,
                    isStillImage: true,
                    region: CompositeSourceRegion(rect: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5), isPresenter: true)
                ),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr", cameraSourceID: "cam"),
            ],
            output: CompositeOutputSettings(width: 64, height: 36)
        )

        let engine = GradeEngine()
        let plan = try CompositePlanner.plan(project)
        let rendered = try await CompositeRender.renderFrame(plan: plan, at: .zero, engine: engine)
        let canvas = CGRect(x: 0, y: 0, width: 64, height: 36)
        let pixels = renderRegionsRGBA8(of: rendered, canvas: canvas, engine: engine)

        // Presenter focus center (~0.54, 0.50) -> green; camera circle (~0.13, 0.215) -> red
        let focusPx = sampleRegionsTopLeftPixel(in: pixels, width: 64, height: 36, nx: 0.54, ny: 0.50)
        let camPx = sampleRegionsTopLeftPixel(in: pixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
        #expect(focusPx.g > 150 && focusPx.r < 80 && focusPx.b < 90)
        #expect(camPx.r > 150 && camPx.g < 80 && camPx.b < 80)

        // Now test Hide Others (.cover) over the bottom-right yellow quadrant when showing full recording
        var coverProject = CompositeProject(
            id: "fast-cover",
            name: "Cover Ignore",
            sources: [
                CompositeSource(id: "full", path: quadURL.path, role: .screen, isStillImage: true),
            ],
            customLayouts: [
                CompositeLayout(
                    id: "full-only",
                    name: "Full",
                    number: 0,
                    slots: [CompositeSlot(id: "focus", role: .focus, frame: .full, shape: .rectangle, fit: .fill, zOrder: 0)]
                ),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "full-only", focusSourceID: "full"),
            ],
            output: CompositeOutputSettings(width: 64, height: 36),
            ignoreRegions: [
                CompositeIgnoreRegion(
                    id: "ign-yellow",
                    sourcePath: quadURL.path,
                    rect: CompositeRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                    style: .cover
                ),
            ],
            hideIgnoredRegions: false
        )

        let unhiddenPlan = try CompositePlanner.plan(coverProject)
        let unhiddenImg = try await CompositeRender.renderFrame(plan: unhiddenPlan, at: .zero, engine: engine)
        let unhiddenPx = renderRegionsRGBA8(of: unhiddenImg, canvas: canvas, engine: engine)
        let yellowVisible = sampleRegionsTopLeftPixel(in: unhiddenPx, width: 64, height: 36, nx: 0.75, ny: 0.75)
        #expect(yellowVisible.r > 170 && yellowVisible.g > 160 && yellowVisible.b < 80)

        coverProject.hideIgnoredRegions = true
        let hiddenPlan = try CompositePlanner.plan(coverProject)
        let hiddenImg = try await CompositeRender.renderFrame(plan: hiddenPlan, at: .zero, engine: engine)
        let hiddenPx = renderRegionsRGBA8(of: hiddenImg, canvas: canvas, engine: engine)
        let yellowCovered = sampleRegionsTopLeftPixel(in: hiddenPx, width: 64, height: 36, nx: 0.75, ny: 0.75)
        #expect(yellowCovered.r < 60 && yellowCovered.g < 60 && yellowCovered.b < 70, "Covered ignore region should be dark matte")
        // Top-left green quadrant remains untouched!
        let greenStillIntact = sampleRegionsTopLeftPixel(in: hiddenPx, width: 64, height: 36, nx: 0.25, ny: 0.25)
        #expect(greenStillIntact.g > 150 && greenStillIntact.r < 80)

        // Verify .blur style mixes high-contrast stripes inside an ignored quadrant
        let rawStripes = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 36))
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 32, y: 0, width: 32, height: 36)))
            .cropped(to: canvas)
        let blurred = CompositeRenderer.applyIgnoredRegions(
            rawStripes,
            sourcePath: "/tmp/stripes.mp4",
            at: 0,
            ignoreRegions: [
                CompositeIgnoreRegion(
                    id: "ign-blur",
                    sourcePath: "/tmp/stripes.mp4",
                    rect: CompositeRect(x: 0.25, y: 0.0, width: 0.5, height: 1.0),
                    style: .blur
                ),
            ],
            hideIgnoredRegions: true
        )
        let blurredPx = renderRegionsRGBA8(of: blurred, canvas: canvas, engine: engine)
        // Center seam (x = 32, nx = 0.5) was sharp 255->0 step; blur softens it into mid-grey!
        let seamPx = sampleRegionsTopLeftPixel(in: blurredPx, width: 64, height: 36, nx: 0.50, ny: 0.50)
        #expect(seamPx.r > 40 && seamPx.r < 215, "Blurred seam should average white and black into mid-grey, got \(seamPx.r)")
    }

    @Test func tidyIdempotenceAndPresenterToTidyAlignmentWithNativeTime() throws {
        // R1 & R2: Multi-stretch recording with Presenter (+3s title card) and Tidy (leading silence trim).
        let stretch1 = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 5,
            regions: [
                CompositeDetectedRegion(id: "scr1", role: .screen, rect: CompositeRect(x: 0.0, y: 0.0, width: 0.75, height: 1.0), label: "Screen"),
                CompositeDetectedRegion(id: "cam1", role: .camera, rect: CompositeRect(x: 0.76, y: 0.05, width: 0.22, height: 0.35), label: "Camera · Priya", isPresenter: true),
                CompositeDetectedRegion(id: "ign1", role: .ignore, rect: CompositeRect(x: 0.05, y: 0.90, width: 0.65, height: 0.08), label: "Toolbar"),
            ],
            activeSpeakerRegionID: "cam1"
        )
        let stretch2 = CompositeRegionStretch(
            id: "stretch-2",
            startSeconds: 5,
            endSeconds: 10,
            regions: [
                CompositeDetectedRegion(id: "cam2", role: .camera, rect: CompositeRect(x: 0.10, y: 0.10, width: 0.80, height: 0.80), label: "Camera · Sam", isPresenter: true),
            ],
            activeSpeakerRegionID: "cam2"
        )

        let base = CompositeProject.fromSingleRecording(
            name: "Multi Stretch Demo",
            recordingPath: "/tmp/multi.mp4",
            stretches: [stretch1, stretch2],
            durationSeconds: 10.0,
            hasAudio: true
        )

        // 1. Tidy applied twice with the same silence trim is strictly idempotent.
        let tidyOnce = CompositeRegions.applyCleanupPreset(.tidy, to: base, silenceTrim: (start: 1.0, end: 9.0))
        let tidyTwice = CompositeRegions.applyCleanupPreset(.tidy, to: tidyOnce, silenceTrim: (start: 1.0, end: 9.0))
        try tidyOnce.validate()
        try tidyTwice.validate()
        #expect(tidyTwice == tidyOnce)
        #expect(abs(tidyOnce.scenes[0].startSeconds - 0.0) < 1e-6)
        #expect(abs(tidyOnce.scenes[1].startSeconds - 4.0) < 1e-6)

        // 2. Presenter -> Tidy preserves the 3s opening title card, aligns stretches cleanly, and produces no black gaps.
        let presenter = CompositeRegions.applyCleanupPreset(.presenter, to: base)
        let presenterThenTidy = CompositeRegions.applyCleanupPreset(.tidy, to: presenter, silenceTrim: (start: 1.0, end: 9.0))
        try presenterThenTidy.validate()
        #expect(presenterThenTidy.scenes.count == 3)
        #expect(presenterThenTidy.scenes[0].layoutID == "title-card")
        #expect(abs(presenterThenTidy.scenes[0].startSeconds - 0.0) < 1e-6)
        #expect(abs((presenterThenTidy.scenes[0].durationSeconds ?? 0) - 3.0) < 1e-6)
        #expect(abs(presenterThenTidy.scenes[1].startSeconds - 3.0) < 1e-6)
        #expect(abs(presenterThenTidy.scenes[2].startSeconds - 7.0) < 1e-6)
        #expect(presenterThenTidy.scenes[1].focusSourceID == "s1-screen-1")
        #expect(presenterThenTidy.scenes[1].cameraSourceID == "s1-camera-1")
        #expect(presenterThenTidy.scenes[2].layoutID == "camera")
        #expect(presenterThenTidy.scenes[2].focusSourceID == nil)
        #expect(presenterThenTidy.scenes[2].cameraSourceID == "s2-camera-1")

        // Re-applying Tidy after Presenter -> Tidy is also strictly idempotent.
        let presenterThenTidyTwice = CompositeRegions.applyCleanupPreset(.tidy, to: presenterThenTidy, silenceTrim: (start: 1.0, end: 9.0))
        #expect(presenterThenTidyTwice == presenterThenTidy)

        // Verify planned frames across the entire master timeline after the title card resolve active sources with zero black frames.
        let plan = try CompositePlanner.plan(presenterThenTidy)
        #expect(abs(plan.duration.seconds - 11.0) < 0.05)
        let cardFrame = try #require(plan.frameState(at: CMTime(seconds: 1.5, preferredTimescale: 600)))
        #expect(cardFrame.scene.layout.id == "title-card")
        let s1StartFrame = try #require(plan.frameState(at: CMTime(seconds: 3.1, preferredTimescale: 600)))
        #expect(s1StartFrame.slotSamples[.focus]?.sourceID == "s1-screen-1")
        #expect(s1StartFrame.slotSamples[.camera]?.sourceID == "s1-camera-1")
        let s1EndFrame = try #require(plan.frameState(at: CMTime(seconds: 6.9, preferredTimescale: 600)))
        #expect(s1EndFrame.slotSamples[.focus]?.sourceID == "s1-screen-1")
        let s2StartFrame = try #require(plan.frameState(at: CMTime(seconds: 7.1, preferredTimescale: 600)))
        #expect(s2StartFrame.slotSamples[.camera]?.sourceID == "s2-camera-1")
        let s2EndFrame = try #require(plan.frameState(at: CMTime(seconds: 10.9, preferredTimescale: 600)))
        #expect(s2EndFrame.slotSamples[.camera]?.sourceID == "s2-camera-1")

        // 3. Leading silence trim longer than Stretch 1 drops the collapsed Stretch 1 cleanly.
        let deepTrim = CompositeRegions.applyCleanupPreset(.tidy, to: presenter, silenceTrim: (start: 5.5, end: 9.5))
        try deepTrim.validate()
        #expect(deepTrim.scenes.count == 2)
        #expect(deepTrim.scenes[0].layoutID == "title-card")
        #expect(abs(deepTrim.scenes[1].startSeconds - 3.0) < 1e-6)
        #expect(deepTrim.scenes[1].cameraSourceID == "s2-camera-1")
        #expect(deepTrim.scenes[1].layoutID == "camera")
    }

    @Test func audioCarrierRebalanceAndUniqueIgnoreIDs() throws {
        // R5: Converting or removing the sole audio carrier transfers audioEdits/audioGain/audioMuted
        // to a promoted sibling source and never collides on ignoreID after deleting an earlier ignore.
        let stretch = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 10,
            regions: [
                CompositeDetectedRegion(id: "scr", role: .screen, rect: CompositeRect(x: 0, y: 0, width: 0.7, height: 1.0)),
                CompositeDetectedRegion(id: "cam", role: .camera, rect: CompositeRect(x: 0.72, y: 0.05, width: 0.25, height: 0.35), isPresenter: true),
                CompositeDetectedRegion(id: "cam2", role: .camera, rect: CompositeRect(x: 0.72, y: 0.45, width: 0.25, height: 0.35)),
                CompositeDetectedRegion(id: "ign1", role: .ignore, rect: CompositeRect(x: 0.0, y: 0.90, width: 0.5, height: 0.08)),
                CompositeDetectedRegion(id: "ign2", role: .ignore, rect: CompositeRect(x: 0.5, y: 0.90, width: 0.5, height: 0.08)),
            ],
            activeSpeakerRegionID: "cam"
        )
        var project = CompositeProject.fromSingleRecording(
            name: "Rebalance Test",
            recordingPath: "/tmp/rebalance.mp4",
            stretches: [stretch],
            durationSeconds: 10.0,
            hasAudio: true
        )
        // Configure custom audioEdits, audioGain, and level on the initial audio carrier ("screen-1").
        let carrierID = try #require(project.sources.first(where: { $0.audioDuplicateOfSourceID == nil })?.id)
        let carrierIdx = try #require(project.sources.firstIndex(where: { $0.id == carrierID }))
        var customEdits = AudioEdits()
        customEdits.voiceMode = .isolate
        customEdits.noiseReduction = 0.65
        customEdits.normalizeLoudness = true
        project.sources[carrierIdx].audioEdits = customEdits
        project.sources[carrierIdx].audioGain = 1.25
        project.audio.primaryVoiceSourceID = carrierID
        project.audio.sourceLevels[carrierID] = 1.25

        // Delete ignore-1, leaving ignore-2; nextIgnoreRegionID must never collide with ignore-2.
        project.ignoreRegions.removeAll { $0.id == "ignore-1" }
        let nextID1 = project.nextIgnoreRegionID()
        #expect(nextID1 == "ignore-1")
        project.ignoreRegions.append(CompositeIgnoreRegion(
            id: nextID1,
            sourcePath: "/tmp/rebalance.mp4",
            rect: CompositeRect(x: 0, y: 0, width: 0.2, height: 0.2)
        ))
        let nextID2 = project.nextIgnoreRegionID()
        #expect(nextID2 == "ignore-3")

        // Remove the carrier source using shared rebalance helper.
        let rebalanced = project.removingSourceRebalancingSingleRecordingAudio(id: carrierID)
        try rebalanced.validate()

        let promoted = try #require(rebalanced.sources.first(where: { $0.audioDuplicateOfSourceID == nil }))
        #expect(promoted.id != carrierID)
        #expect(promoted.audioEdits == customEdits)
        #expect(abs(promoted.audioGain - 1.25) < 1e-9)
        #expect(rebalanced.audio.primaryVoiceSourceID == promoted.id)
        #expect(abs((rebalanced.audio.sourceLevels[promoted.id] ?? 0) - 1.25) < 1e-9)
        let otherSiblings = rebalanced.sources.filter { $0.id != promoted.id }
        #expect(otherSiblings.allSatisfy { $0.audioDuplicateOfSourceID == promoted.id })
    }

    @Test func hiddenSlotsIgnoredByResolutionWarningsAndOpeningGlitchAbsorbed() throws {
        // R11: Hidden or zero-opacity slots must not produce resolutionWarnings.
        let customLayout = CompositeLayout(
            id: "hidden-cam-layout",
            name: "Hidden Cam",
            number: 0,
            slots: [
                CompositeSlot(id: "focus", role: .focus, frame: .full, shape: .rectangle, fit: .fit, zOrder: 0),
                CompositeSlot(id: "cam-hidden", role: .camera, frame: .full, shape: .rectangle, fit: .fill, zOrder: 1, isHidden: true),
                CompositeSlot(id: "cam-zero", role: .secondary, frame: .full, shape: .rectangle, fit: .fill, zOrder: 2, opacity: 0.0),
            ]
        )
        let project = CompositeProject(
            id: "hidden-warn",
            name: "Hidden Slots",
            sources: [
                CompositeSource(id: "scr", path: "/tmp/a.mp4", role: .screen, durationSeconds: 5, region: CompositeSourceRegion(rect: .full)),
                CompositeSource(id: "cam", path: "/tmp/a.mp4", role: .camera, durationSeconds: 5, region: CompositeSourceRegion(rect: CompositeRect(x: 0.8, y: 0.8, width: 0.1, height: 0.1))),
                CompositeSource(id: "sec", path: "/tmp/a.mp4", role: .content, durationSeconds: 5, region: CompositeSourceRegion(rect: CompositeRect(x: 0.8, y: 0.6, width: 0.1, height: 0.1))),
            ],
            customLayouts: [customLayout],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "hidden-cam-layout", focusSourceID: "scr", secondarySourceID: "sec", cameraSourceID: "cam"),
            ]
        )
        let plan = try CompositePlanner.plan(project)
        let warnings = CompositeRegions.resolutionWarnings(
            for: plan,
            sourceNaturalSizes: ["/tmp/a.mp4": CGSize(width: 1920, height: 1080)],
            threshold: 1.5
        )
        #expect(warnings.isEmpty, "Hidden and zero-opacity slots must be skipped by resolutionWarnings, got \(warnings)")

        // R15: Opening single-sample transient glitch must be absorbed into the first persistent stretch.
        let glitchRect = CompositeRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        let steadyScreen = CompositeRect(x: 0.0, y: 0.0, width: 0.72, height: 1.0)
        let steadyCam = CompositeRect(x: 0.75, y: 0.10, width: 0.22, height: 0.32)
        let steadyFace = CompositeRegionFaceObservation(rect: CompositeRect(x: 0.80, y: 0.16, width: 0.10, height: 0.14))

        let glitchSample = CompositeRegionSampleObservation(
            timeSeconds: 0.0,
            predetectedPanels: [glitchRect]
        )
        let steadySamples = [2.0, 4.0, 6.0].map { t in
            CompositeRegionSampleObservation(
                timeSeconds: t,
                faces: [steadyFace],
                predetectedPanels: [steadyScreen, steadyCam]
            )
        }
        let analyzed = CompositeRegions.analyze(
            samples: [glitchSample] + steadySamples,
            frameSize: CGSize(width: 1920, height: 1080),
            durationSeconds: 8.0,
            recordingPath: "/tmp/glitch.mp4",
            minStableSamples: 2
        )
        #expect(analyzed.stretches.count == 1, "Transient opening glitch should be absorbed into Stretch 1, got \(analyzed.stretches.count) stretches")
        #expect(abs(analyzed.stretches[0].startSeconds - 0.0) < 1e-6)
        #expect(abs(analyzed.stretches[0].endSeconds - 8.0) < 1e-6)
        #expect(analyzed.stretches[0].regions.contains(where: { $0.role == .screen }))
        #expect(analyzed.stretches[0].regions.contains(where: { $0.role == .camera }))

        // R15: Solid-color flat panels separated by flat bars split cleanly via flatness profile even when edge gradient is 0.
        var colFlat = [Double](repeating: 1.0, count: 100)
        var rowFlat = [Double](repeating: 1.0, count: 100)
        for i in 5..<65 { colFlat[i] = 0.5 }
        for i in 70..<95 { colFlat[i] = 0.5 }
        for i in 8..<92 { rowFlat[i] = 0.5 }
        let zeroEdges = [Double](repeating: 0.0, count: 100)
        let flatPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: zeroEdges,
            colEdgeProfile: zeroEdges,
            frameSize: CGSize(width: 320, height: 180),
            rowFlatnessProfile: rowFlat,
            colFlatnessProfile: colFlat
        )
        #expect(flatPanels.count == 2, "Flat-color panels separated by uniform gutters should split cleanly, got \(flatPanels.count)")
    }
}

// MARK: - Bounded Media Tests (Vision EXIF detection + 64x36 1-second synthetic H.264 single recording)

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct CompositeRegionsTestsMedia {
    @Test func detectRegionsRespectsEXIFOrientationOnStills() async throws {
        // R16: EXIF-rotated 64x36 JPEG with orientation 6 (90° CW) must report oriented 36x64 naturalSize.
        let dir = try makeRegionsTempDir("LuttyCompositeRegionsEXIF")
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpegURL = dir.appendingPathComponent("rotated.jpg")
        guard let ctx = CGContext(
            data: nil,
            width: 64,
            height: 36,
            bitsPerComponent: 8,
            bytesPerRow: 64 * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = ctx.makeImage(),
           let dest = CGImageDestinationCreateWithURL(jpegURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create EXIF JPEG test fixture.")
        }
        let props: [CFString: Any] = [kCGImagePropertyOrientation: 6]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let detected = try await CompositeAnalysis.detectRegions(at: jpegURL, sampleCount: 1)
        #expect(detected.frameWidth == 36 && detected.frameHeight == 64, "Expected EXIF-oriented 36x64, got \(detected.frameWidth)x\(detected.frameHeight)")
        #expect(detected.hasAudio == false)
    }

    @Test func singleFileVirtualRegionsRenderAndExportExactQuadrantColorsWithSharedDecode() async throws {
        let dir = try makeRegionsTempDir("LuttyCompositeRegionsMedia")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recordingURL = dir.appendingPathComponent("meeting.mp4")

        // Generate one 64x36 1-second (30 frames) multi-block H.264 clip:
        // Top-left (0..32, 0..18): green (screen)
        // Top-right (32..64, 0..18): red (camera)
        // Bottom-left (0..32, 18..36): blue
        // Bottom-right (32..64, 18..36): yellow (ignore)
        try await writeTestVideo(
            to: recordingURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 30,
            colorForPixel: { _, x, y in
                let isRight = x >= 32
                let isBottom = y >= 18
                switch (isRight, isBottom) {
                case (false, false): return (25, 220, 45)
                case (true, false):  return (230, 30, 30)
                case (false, true):  return (30, 55, 230)
                case (true, true):   return (235, 220, 25)
                }
            }
        )

        let stretch = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 1.0,
            regions: [
                CompositeDetectedRegion(
                    id: "screen-1",
                    role: .screen,
                    rect: CompositeRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5),
                    pixelSize: CompositePixelSize(width: 32, height: 18),
                    confidence: 0.95,
                    label: "Screen"
                ),
                CompositeDetectedRegion(
                    id: "camera-1",
                    role: .camera,
                    rect: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5),
                    pixelSize: CompositePixelSize(width: 32, height: 18),
                    confidence: 0.92,
                    label: "Camera 1",
                    isPresenter: true
                ),
                CompositeDetectedRegion(
                    id: "ignore-1",
                    role: .ignore,
                    rect: CompositeRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                    pixelSize: CompositePixelSize(width: 32, height: 18),
                    confidence: 0.85,
                    label: "Ignore 1"
                ),
            ],
            activeSpeakerRegionID: "camera-1"
        )

        let project = CompositeProject.fromSingleRecording(
            name: "Single File Test",
            recordingPath: recordingURL.path,
            stretches: [stretch],
            durationSeconds: 1.0,
            hasAudio: false,
            hideIgnoredRegions: true,
            ignoreStyle: .cover,
            output: CompositeOutputSettings(
                width: 64,
                height: 36,
                frameRate: .rate30,
                container: .mp4,
                codec: .h264,
                videoBitrate: 2_000_000
            )
        )
        try project.validate()

        // Deduplicated metadata probe returns identical naturalSize & duration for both virtual sources
        let probes = try await CompositeRender.probeSourceMetadata(for: project)
        #expect(probes.count == 2)
        #expect(probes["screen-1"]?.naturalSize == CGSize(width: 64, height: 36))
        #expect(probes["camera-1"]?.naturalSize == CGSize(width: 64, height: 36))

        let durations = probes.compactMapValues(\.duration)
        let plan = try CompositePlanner.plan(project, sourceDurations: durations)
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 64, height: 36)
        let sampleTime = CMTime(value: 5, timescale: 30)

        // 1. Single-frame render via shared decode + prepareSourceImage
        let frame = try await CompositeRender.renderFrame(plan: plan, at: sampleTime, engine: engine)
        let framePixels = renderRegionsRGBA8(of: frame, canvas: canvas, engine: engine)
        let focusPx = sampleRegionsTopLeftPixel(in: framePixels, width: 64, height: 36, nx: 0.54, ny: 0.50)
        let camPx = sampleRegionsTopLeftPixel(in: framePixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
        #expect(focusPx.g > focusPx.r + 60 && focusPx.g > focusPx.b + 60, "Focus slot center should be green, got \(focusPx)")
        #expect(camPx.r > camPx.g + 60 && camPx.r > camPx.b + 60, "Camera slot center should be red, got \(camPx)")

        // 2. Full export via shared single-file decoder pool + decode verification
        let exportURL = dir.appendingPathComponent("single-rec-export.mp4")
        let exportResult = try await CompositeRender.export(plan: plan, to: exportURL)
        #expect(FileManager.default.fileExists(atPath: exportURL.path))
        #expect(exportResult.videoFramesWritten == 30)

        let outPool = try await CompositionSourceReaderPool.open(
            sources: [CompositionSourceDescriptor(slotID: "out", url: exportURL)],
            engine: engine
        )
        defer { outPool.close() }
        let exportedFrame = try #require(try outPool.frame(for: "out", at: sampleTime))
        let outPixels = renderRegionsRGBA8(of: exportedFrame, canvas: canvas, engine: engine)
        let outFocus = sampleRegionsTopLeftPixel(in: outPixels, width: 64, height: 36, nx: 0.54, ny: 0.50)
        let outCam = sampleRegionsTopLeftPixel(in: outPixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
        #expect(outFocus.g > outFocus.r + 50 && outFocus.g > outFocus.b + 50, "Exported focus slot should be green, got \(outFocus)")
        #expect(outCam.r > outCam.g + 50 && outCam.r > outCam.b + 50, "Exported camera slot should be red, got \(outCam)")

        // 3. Verify CompositeAnalysis.detectRegions executes end-to-end on the generated clip without error
        let detected = try await CompositeAnalysis.detectRegions(at: recordingURL, sampleCount: 3)
        #expect(detected.frameWidth == 64 && detected.frameHeight == 36)
        #expect(detected.sampleCount == 3)
        #expect(!detected.stretches.isEmpty)
        #expect(detected.silenceTrimStart == nil && detected.silenceTrimEnd == nil)

        // 4. R14: Same video referenced by two sources with distinct trimStartSeconds/offsetSeconds renders cleanly
        let splitTimingProject = CompositeProject(
            id: "r14-timing",
            name: "Distinct Timing Same File",
            sources: [
                CompositeSource(
                    id: "scr-a",
                    path: recordingURL.path,
                    role: .screen,
                    offsetSeconds: 0,
                    durationSeconds: 1.0,
                    region: CompositeSourceRegion(rect: CompositeRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5)),
                    trimStartSeconds: 0.0
                ),
                CompositeSource(
                    id: "cam-b",
                    path: recordingURL.path,
                    role: .camera,
                    offsetSeconds: 0.2,
                    durationSeconds: 1.0,
                    region: CompositeSourceRegion(rect: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5)),
                    trimStartSeconds: 0.3
                ),
            ],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr-a", cameraSourceID: "cam-b"),
            ],
            output: CompositeOutputSettings(width: 64, height: 36, frameRate: .rate30)
        )
        let splitPlan = try CompositePlanner.plan(splitTimingProject, sourceDurations: ["scr-a": CMTime(value: 30, timescale: 30), "cam-b": CMTime(value: 30, timescale: 30)])
        let splitFrame = try await CompositeRender.renderFrame(plan: splitPlan, at: CMTime(value: 15, timescale: 30), engine: engine)
        let splitPixels = renderRegionsRGBA8(of: splitFrame, canvas: canvas, engine: engine)
        let splitFocus = sampleRegionsTopLeftPixel(in: splitPixels, width: 64, height: 36, nx: 0.54, ny: 0.50)
        let splitCam = sampleRegionsTopLeftPixel(in: splitPixels, width: 64, height: 36, nx: 0.13, ny: 0.215)
        #expect(splitFocus.g > splitFocus.r + 50 && splitFocus.g > splitFocus.b + 50)
        #expect(splitCam.r > splitCam.g + 50 && splitCam.r > splitCam.b + 50)
    }
}
