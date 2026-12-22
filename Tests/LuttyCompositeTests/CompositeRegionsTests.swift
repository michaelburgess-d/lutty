@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyTestSupport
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
}

// MARK: - Bounded Media Tests (Vision EXIF detection + 64x36 1-second synthetic H.264 single recording)

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct CompositeRegionsTestsMedia {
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
