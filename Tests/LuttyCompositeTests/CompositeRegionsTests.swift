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
    @Test func cleanupPresetsKeepEachStretchInTimeAndHideOthers() throws {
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

        // 1. Tidy preset: enables Hide Others, applies silence trim, cleans voice.
        // Without saved checkedRanges, the honest privacy check still reports the recording as unchecked even with Hide Others on.
        let tidy = CompositeRegions.applyCleanupPreset(.tidy, to: base, silenceTrim: (start: 1.0, end: 9.0))
        try tidy.validate()
        #expect(tidy.hideIgnoredRegions == true)
        let uncheckedIssues = CompositeRegions.privacyIssues(in: tidy)
        #expect(uncheckedIssues.contains(where: { $0.kind == .uncheckedRange }))
        #expect(CompositeRegions.privacySuggestionActive(in: tidy) == true)

        // When the whole recording was checked, no issues remain; a partial check still flags the unchecked tail.
        var checkedTidy = tidy
        checkedTidy.checkedRanges = [
            CompositeRecordingCheckedRanges(
                sourcePath: "/tmp/demo.mp4",
                ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 10.0)]
            ),
        ]
        #expect(CompositeRegions.privacyIssues(in: checkedTidy).isEmpty)
        #expect(CompositeRegions.privacySuggestionActive(in: checkedTidy) == false)

        var partiallyChecked = tidy
        partiallyChecked.checkedRanges = [
            CompositeRecordingCheckedRanges(
                sourcePath: "/tmp/demo.mp4",
                ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 5.0)]
            ),
        ]
        let partialIssues = CompositeRegions.privacyIssues(in: partiallyChecked)
        #expect(partialIssues.contains(where: { $0.kind == .uncheckedRange && abs($0.startSeconds - 5.0) < 0.1 }))
        #expect(CompositeRegions.privacySuggestionActive(in: partiallyChecked) == true)
        let tidyPlan = try CompositePlanner.plan(tidy)
        #expect(abs(tidyPlan.duration.seconds - 8.0) < 0.05)
        #expect(tidyPlan.audioVoices.count == 1)
        #expect(tidyPlan.audioVoices[0].audioEdits.voiceMode == .isolate)
        #expect(tidyPlan.audioVoices[0].audioEdits.normalizeLoudness == true)

        // 2. Presenter preset: inserts opening title card, uses presenter layout on screen+camera stretches,
        //    and falls back to camera layout (without duplicating camera into focus) on camera-only stretches.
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

        // 5. Tidying twice changes nothing more.
        #expect(CompositeRegions.applyCleanupPreset(.tidy, to: tidy, silenceTrim: (start: 1.0, end: 9.0)) == tidy)
        #expect(tidy.scenes.count == 2 && abs(tidy.scenes[0].startSeconds) < 1e-6)
        #expect(abs(tidy.scenes[1].startSeconds - 4.0) < 1e-6)

        // 6. Tidying after Presenter keeps the title card, and the picture and speaker stay in time with no black gap.
        let tidied = CompositeRegions.applyCleanupPreset(.tidy, to: presenter, silenceTrim: (start: 1.0, end: 9.0))
        try tidied.validate()
        #expect(CompositeRegions.applyCleanupPreset(.tidy, to: tidied, silenceTrim: (start: 1.0, end: 9.0)) == tidied)
        #expect(tidied.scenes.map(\.layoutID) == ["title-card", "presenter", "camera"])
        #expect(zip(tidied.scenes.map(\.startSeconds), [0, 3, 7]).allSatisfy { abs($0 - $1) < 1e-6 })
        #expect(abs((tidied.scenes[0].durationSeconds ?? 0) - 3.0) < 1e-6)
        let tidiedPlan = try CompositePlanner.plan(tidied)
        #expect(abs(tidiedPlan.duration.seconds - 11.0) < 0.05)
        for (time, focus, camera) in [(1.5, nil, nil), (3.1, "s1-screen-1", "s1-camera-1"), (6.9, "s1-screen-1", "s1-camera-1"),
                                      (7.1, nil, "s2-camera-1"), (10.9, nil, "s2-camera-1")] as [(Double, String?, String?)] {
            let state = try #require(tidiedPlan.frameState(at: CMTime(seconds: time, preferredTimescale: 600)))
            #expect(state.slotSamples[.focus]?.sourceID == focus, "At \(time) s")
            #expect(state.slotSamples[.camera]?.sourceID == camera, "At \(time) s")
        }

        // 7. Silence that covers all of the first stretch drops its scene.
        let deepTrim = CompositeRegions.applyCleanupPreset(.tidy, to: presenter, silenceTrim: (start: 5.5, end: 9.5))
        try deepTrim.validate()
        #expect(deepTrim.scenes.map(\.layoutID) == ["title-card", "camera"])
        #expect(abs(deepTrim.scenes[1].startSeconds - 3.0) < 1e-6)
        #expect(deepTrim.scenes[1].cameraSourceID == "s2-camera-1")

        // 8. A full-screen learner seen in a single sample is kept (not dropped as a glitch), marked unsure,
        //    widened by one sample interval on both sides, and covered with .cover even when ignoreStyle is .blur.
        let screenRect = CompositeRect(x: 0.02, y: 0.05, width: 0.70, height: 0.90)
        let camRect = CompositeRect(x: 0.74, y: 0.08, width: 0.24, height: 0.36)
        func layoutASample(at t: Double, name: String = "Alex") -> CompositeRegionSampleObservation {
            CompositeRegionSampleObservation(
                timeSeconds: t,
                faces: [CompositeRegionFaceObservation(rect: CompositeRect(x: 0.80, y: 0.16, width: 0.10, height: 0.16), confidence: 0.95)],
                ocrTexts: [
                    CompositeRegionOCRText(text: "func main() { print(42) }", rect: CompositeRect(x: 0.06, y: 0.12, width: 0.45, height: 0.06)),
                    CompositeRegionOCRText(text: name, rect: CompositeRect(x: 0.76, y: 0.38, width: 0.18, height: 0.04)),
                ],
                panelMetrics: [
                    CompositeRegionPanelMetrics(rect: screenRect, flatness: 0.85, edgeSharpness: 0.45, textureEnergy: 0.05),
                    CompositeRegionPanelMetrics(rect: camRect, flatness: 0.20, edgeSharpness: 0.10, textureEnergy: 0.60),
                ],
                predetectedPanels: [screenRect, camRect]
            )
        }
        let learnerSample = CompositeRegionSampleObservation(
            timeSeconds: 6.0,
            faces: [CompositeRegionFaceObservation(rect: CompositeRect(x: 0.35, y: 0.20, width: 0.30, height: 0.45), confidence: 0.96)],
            ocrTexts: [CompositeRegionOCRText(text: "Priya Raman", rect: CompositeRect(x: 0.38, y: 0.85, width: 0.24, height: 0.06))],
            panelMetrics: [CompositeRegionPanelMetrics(rect: .full, flatness: 0.20, edgeSharpness: 0.10, textureEnergy: 0.65)],
            predetectedPanels: [.full]
        )
        let singleSampleResult = CompositeRegions.analyze(
            samples: [layoutASample(at: 0), layoutASample(at: 2), layoutASample(at: 4), learnerSample,
                      layoutASample(at: 8), layoutASample(at: 10), layoutASample(at: 12)],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 14.0,
            recordingPath: "/tmp/class.mp4",
            boundaryPadSeconds: 2.0
        )
        #expect(singleSampleResult.stretches.count == 3)
        let learnerStretch = singleSampleResult.stretches[1]
        #expect(learnerStretch.isUnsure == true)
        #expect(abs(learnerStretch.startSeconds - 2.0) < 1e-6)
        #expect(abs(learnerStretch.endSeconds - 10.0) < 1e-6)
        #expect(learnerStretch.regions.allSatisfy { !$0.isPresenter })

        let singleSampleProject = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4",
            stretches: singleSampleResult.stretches,
            durationSeconds: 14.0,
            hideIgnoredRegions: true,
            ignoreStyle: .blur,
            checkedRanges: singleSampleResult.checkedRanges
        )
        // Full-frame .cover ignore covers the single-sample learner AND the 2s padded boundaries on both sides.
        let coverAtLearner = singleSampleProject.ignoreRegions.first {
            $0.kind == .unsure && $0.style == .cover && $0.rect == .full && $0.covers(timeSeconds: 6.0)
        }
        #expect(coverAtLearner != nil)
        #expect(coverAtLearner?.covers(timeSeconds: 3.0) == true)
        #expect(coverAtLearner?.covers(timeSeconds: 9.0) == true)
        #expect(CompositeRegions.privacyIssues(in: singleSampleProject).contains(where: { $0.kind == .needsReview }))

        // 9. An unsure transition gap between two multi-sample layouts is widened by one sample interval on both sides.
        let layoutBScreen = CompositeRect(x: 0.28, y: 0.05, width: 0.70, height: 0.90)
        func layoutBSample(at t: Double) -> CompositeRegionSampleObservation {
            CompositeRegionSampleObservation(
                timeSeconds: t,
                ocrTexts: [CompositeRegionOCRText(text: "Slide Deck Title Heading", rect: CompositeRect(x: 0.34, y: 0.14, width: 0.45, height: 0.06))],
                panelMetrics: [CompositeRegionPanelMetrics(rect: layoutBScreen, flatness: 0.90, edgeSharpness: 0.40, textureEnergy: 0.02)],
                predetectedPanels: [layoutBScreen]
            )
        }
        let gapResult = CompositeRegions.analyze(
            samples: [layoutASample(at: 0), layoutASample(at: 2), layoutASample(at: 4),
                      layoutBSample(at: 8), layoutBSample(at: 10), layoutBSample(at: 12)],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 14.0,
            recordingPath: "/tmp/gap.mp4",
            boundaryPadSeconds: 2.0
        )
        #expect(gapResult.stretches.count == 3)
        #expect(gapResult.stretches[1].isUnsure == true)
        #expect(abs(gapResult.stretches[1].startSeconds - 2.0) < 1e-6)
        #expect(abs(gapResult.stretches[1].endSeconds - 10.0) < 1e-6)

        // 10. Undecodable frame creates an unsure stretch and an unchecked-range privacy issue.
        let failedResult = CompositeRegions.analyze(
            samples: [layoutASample(at: 0), layoutASample(at: 2), layoutASample(at: 8), layoutASample(at: 10)],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 10.0,
            recordingPath: "/tmp/corrupt.mp4",
            failedSampleTimes: [5.0],
            boundaryPadSeconds: 2.0
        )
        #expect(failedResult.stretches.contains(where: { $0.isUnsure && $0.startSeconds <= 5.0 && $0.endSeconds >= 5.0 }))

        // 11. Chat sidebar, name tiles, and a small screen (< 25% of frame) are never accepted as a confident screen.
        let chatRect = CompositeRect(x: 0.72, y: 0.0, width: 0.28, height: 1.0)
        let chatClass = CompositeRegions.classifyPanel(
            rect: chatRect,
            faces: [],
            ocrTexts: [CompositeRegionOCRText(text: "Meeting chat", rect: CompositeRect(x: 0.74, y: 0.02, width: 0.20, height: 0.04))],
            allPanels: [screenRect, chatRect]
        )
        #expect(chatClass.role == .ignore)

        let tile1 = CompositeRect(x: 0.75, y: 0.05, width: 0.22, height: 0.25)
        let tile2 = CompositeRect(x: 0.75, y: 0.35, width: 0.22, height: 0.25)
        let tile3 = CompositeRect(x: 0.75, y: 0.65, width: 0.22, height: 0.25)
        let tileClass = CompositeRegions.classifyPanel(
            rect: tile1,
            faces: [],
            ocrTexts: [CompositeRegionOCRText(text: "Sam Lee", rect: CompositeRect(x: 0.77, y: 0.22, width: 0.16, height: 0.04))],
            allPanels: [tile1, tile2, tile3]
        )
        #expect(tileClass.role == .ignore)

        let tinyScreenRect = CompositeRect(x: 0.05, y: 0.05, width: 0.40, height: 0.40) // 16% < 25%
        let tinyScreenClass = CompositeRegions.classifyPanel(
            rect: tinyScreenRect,
            faces: [],
            ocrTexts: [CompositeRegionOCRText(text: "let x = 1 + 2 + 3 + 4 + 5", rect: CompositeRect(x: 0.06, y: 0.10, width: 0.35, height: 0.05))],
            allPanels: [tinyScreenRect]
        )
        #expect(tinyScreenClass.role != .screen)

        // 12. This Is Me carries across stretches only when the same name label is read there, never by position.
        let s1Alex = CompositeRegionStretch(
            id: "stretch-1", startSeconds: 0, endSeconds: 5,
            regions: [
                CompositeDetectedRegion(id: "s1-scr", role: .screen, rect: screenRect),
                CompositeDetectedRegion(id: "s1-cam", role: .camera, rect: camRect, label: "Camera · Alex"),
            ]
        )
        let s2AlexMoved = CompositeRegionStretch(
            id: "stretch-2", startSeconds: 5, endSeconds: 10,
            regions: [
                CompositeDetectedRegion(id: "s2-scr", role: .screen, rect: screenRect),
                CompositeDetectedRegion(id: "s2-cam", role: .camera, rect: CompositeRect(x: 0.74, y: 0.55, width: 0.24, height: 0.36), label: "Camera · Alex"),
            ]
        )
        let s3PriyaSamePos = CompositeRegionStretch(
            id: "stretch-3", startSeconds: 10, endSeconds: 15,
            regions: [
                CompositeDetectedRegion(id: "s3-scr", role: .screen, rect: screenRect),
                CompositeDetectedRegion(id: "s3-cam", role: .camera, rect: camRect, label: "Camera · Priya"),
            ]
        )
        let multiNameProject = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/names.mp4",
            stretches: [s1Alex, s2AlexMoved, s3PriyaSamePos],
            durationSeconds: 15.0,
            hideIgnoredRegions: true
        )
        let confirmed = multiNameProject.settingPresenter(sourceID: "s1-camera-1")
        #expect(confirmed.source(forID: "s1-camera-1")?.region?.isPresenter == true)
        #expect(confirmed.source(forID: "s2-camera-1")?.region?.isPresenter == true)
        #expect(confirmed.source(forID: "s3-camera-1")?.region?.isPresenter == false)
        #expect(confirmed.ignoreRegions.contains(where: { $0.linkedSourceID == "s3-camera-1" }))

        // 13. Adding a missed section splits the recording and starts fully covered with .cover.
        let withMissed = CompositeRegions.addingMissedSection(
            to: checkedTidy,
            recordingPath: "/tmp/demo.mp4",
            startSeconds: 2.0,
            endSeconds: 4.0,
            sectionID: "missed-1"
        )
        try withMissed.project.validate()
        let missedIgnore = withMissed.project.ignoreRegions.first(where: { $0.id == "missed-1" })
        #expect(missedIgnore?.kind == .unsure)
        #expect(missedIgnore?.style == .cover)
        #expect(missedIgnore?.rect == .full)
        #expect(CompositeRegions.privacyIssues(in: withMissed.project).contains(where: { $0.kind == .needsReview }))
        #expect(CompositeRegions.exportPrivacyBlocker(for: withMissed.project) != nil)

        // Keeping the missed section covered clears the blocker; editing its timing requires checking again.
        let reviewedMissed = CompositeRegions.applyingPrivacyReview(.keepCovered, to: withMissed.project, regionID: "missed-1")
        #expect(CompositeRegions.exportPrivacyBlocker(for: reviewedMissed) == nil)
        #expect(reviewedMissed.ignoreRegions.first(where: { $0.id == "missed-1" })?.isReviewed == true)

        // A single-layout recording with one clear shared screen and nobody else asks for nothing.
        let cleanSingleStretch = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 10.0,
            regions: [CompositeDetectedRegion(id: "screen-1", role: .screen, rect: screenRect, confidence: 0.92, label: "Screen")]
        )
        let cleanSingleProject = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/clean-screen.mp4",
            stretches: [cleanSingleStretch],
            durationSeconds: 10.0,
            hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 10.0)]
        )
        #expect(CompositeRegions.privacyIssues(in: cleanSingleProject).isEmpty)
        #expect(CompositeRegions.exportPrivacyBlocker(for: cleanSingleProject) == nil)

        // With Hide Others off, exportPrivacyBlocker returns nil (exports as before).
        var hideOff = withMissed.project
        hideOff.hideIgnoredRegions = false
        #expect(CompositeRegions.exportPrivacyBlocker(for: hideOff) == nil)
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
        let pixels = RenderedPixels(rendered, canvas: canvas, engine: engine)

        // Presenter focus center (~0.54, 0.50) -> green; camera circle (~0.13, 0.215) -> red
        let focusPx = pixels[0.54, 0.50]
        let camPx = pixels[0.13, 0.215]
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
        let unhiddenPx = RenderedPixels(unhiddenImg, canvas: canvas, engine: engine)
        let yellowVisible = unhiddenPx[0.75, 0.75]
        #expect(yellowVisible.r > 170 && yellowVisible.g > 160 && yellowVisible.b < 80)

        coverProject.hideIgnoredRegions = true
        let hiddenPlan = try CompositePlanner.plan(coverProject)
        let hiddenImg = try await CompositeRender.renderFrame(plan: hiddenPlan, at: .zero, engine: engine)
        let hiddenPx = RenderedPixels(hiddenImg, canvas: canvas, engine: engine)
        let yellowCovered = hiddenPx[0.75, 0.75]
        #expect(yellowCovered.r < 60 && yellowCovered.g < 60 && yellowCovered.b < 70, "Covered ignore region should be dark matte")
        // Top-left green quadrant remains untouched!
        let greenStillIntact = hiddenPx[0.25, 0.25]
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
        let blurredPx = RenderedPixels(blurred, canvas: canvas, engine: engine)
        // Center seam (x = 32, nx = 0.5) was sharp 255->0 step; blur softens it into mid-grey!
        let seamPx = blurredPx[0.50, 0.50]
        #expect(seamPx.r > 40 && seamPx.r < 215, "Blurred seam should average white and black into mid-grey, got \(seamPx.r)")

        // A lone camera with no shared screen is NOT shown until confirmed across ALL four clean-up presets,
        // and uses solid .cover even when ignoreStyle is .blur.
        let loneStretch = CompositeRegionStretch(
            id: "stretch-1",
            startSeconds: 0,
            endSeconds: 5.0,
            regions: [
                CompositeDetectedRegion(
                    id: "cam-1",
                    role: .camera,
                    rect: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5),
                    label: "Camera · Learner",
                    isPresenter: false
                ),
            ]
        )
        var loneProject = CompositeProject.fromSingleRecording(
            recordingPath: quadURL.path,
            stretches: [loneStretch],
            durationSeconds: 5.0,
            hasAudio: false,
            hideIgnoredRegions: true,
            ignoreStyle: .blur,
            output: CompositeOutputSettings(width: 64, height: 36)
        )
        for idx in loneProject.sources.indices { loneProject.sources[idx].isStillImage = true }
        for preset in CompositeCleanupPreset.allCases {
            let styled = CompositeRegions.applyCleanupPreset(preset, to: loneProject)
            let styledPlan = try CompositePlanner.plan(styled)
            let sampleT = preset == .presenter ? CMTime(seconds: 3.5, preferredTimescale: 600) : .zero
            let renderedLone = try await CompositeRender.renderFrame(plan: styledPlan, at: sampleT, engine: engine)
            let lonePixels = RenderedPixels(renderedLone, canvas: canvas, engine: engine)
            let redCount = lonePixels.all.count { $0.r > 150 && $0.g < 90 && $0.b < 90 }
            #expect(redCount == 0, "Lone unconfirmed camera leaked red pixels under preset \(preset.rawValue)")
        }

        // Once the user confirms "This Is Me", the lone camera renders its red pixels.
        let confirmedLone = loneProject.settingPresenter(sourceID: "camera-1")
        let confirmedPlan = try CompositePlanner.plan(confirmedLone)
        let renderedConfirmed = try await CompositeRender.renderFrame(plan: confirmedPlan, at: .zero, engine: engine)
        let confirmedPixels = RenderedPixels(renderedConfirmed, canvas: canvas, engine: engine)
        let confirmedRedCount = confirmedPixels.all.count { $0.r > 150 && $0.g < 90 && $0.b < 90 }
        #expect(confirmedRedCount > 100, "Confirmed presenter camera should render red pixels")
    }

    /// The first region has corners large enough to round, the second has edges that fall inside pixels.
    @Test(arguments: [
        CompositeRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
        CompositeRect(x: 0.1012, y: 0.2034, width: 0.4021, height: 0.3057),
    ])
    func aCoveredRegionHidesEveryPixelOfItself(rect: CompositeRect) {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 640, height: 360)
        let covered = CompositeRenderer.applyIgnoredRegions(
            CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: canvas),
            sourcePath: "/tmp/call.mp4",
            at: 0,
            ignoreRegions: [CompositeIgnoreRegion(id: "chat", sourcePath: "/tmp/call.mp4", rect: rect, style: .cover)],
            hideIgnoredRegions: true
        )
        let columns = Int((rect.x * 640).rounded(.down))..<Int(((rect.x + rect.width) * 640).rounded(.up))
        let rows = Int((rect.y * 360).rounded(.down))..<Int(((rect.y + rect.height) * 360).rounded(.up))
        var showing = 0, coveredOutside = 0
        for (index, pixel) in RenderedPixels(covered, canvas: canvas, engine: engine).all.enumerated() {
            let inside = columns.contains(index % 640) && rows.contains(index / 640)
            if inside, pixel.r > 60 { showing += 1 }
            if !inside, pixel.r < 250 { coveredOutside += 1 }
        }
        #expect(showing == 0)
        #expect(coveredOutside == 0)
    }

    @Test func audioCarrierRebalanceAndUniqueIgnoreIDs() throws {
        // Removing the source that carries the recording's sound hands its audio edits and level to another one.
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
    @Test func regionsOfOneRecordingAreExactAndHiddenOnesNeverReachTheMovie() async throws {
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
            ),
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 1.0)]
        )
        try project.validate()

        // Deduplicated metadata probe returns identical naturalSize & duration for both virtual sources
        let probes = try await CompositeRender.probeSourceMetadata(for: project)
        #expect(probes.count == 2)
        #expect(project.ignoreRegions.count == 1 && project.ignoreRegions[0].style == .cover)
        #expect(probes["screen-1"]?.naturalSize == CGSize(width: 64, height: 36))
        #expect(probes["camera-1"]?.naturalSize == CGSize(width: 64, height: 36))

        let durations = probes.compactMapValues(\.duration)
        let plan = try CompositePlanner.plan(project, sourceDurations: durations)
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 64, height: 36)
        let sampleTime = CMTime(value: 5, timescale: 30)

        // 1. Single-frame render via shared decode + prepareSourceImage
        let frame = try await CompositeRender.renderFrame(plan: plan, at: sampleTime, engine: engine)
        let framePixels = RenderedPixels(frame, canvas: canvas, engine: engine)
        let focusPx = framePixels[0.54, 0.50]
        let camPx = framePixels[0.13, 0.215]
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
        let outPixels = RenderedPixels(exportedFrame, canvas: canvas, engine: engine)
        let outFocus = outPixels[0.54, 0.50]
        let outCam = outPixels[0.13, 0.215]
        #expect(outFocus.g > outFocus.r + 50 && outFocus.g > outFocus.b + 50, "Exported focus slot should be green, got \(outFocus)")
        #expect(outCam.r > outCam.g + 50 && outCam.r > outCam.b + 50, "Exported camera slot should be red, got \(outCam)")

        // 3. What the user hides is gone from every frame of the movie. The whole recording is on screen, so the
        //    yellow quarter shows unless it is covered.
        func yellowPixels(hidden: Bool) async throws -> [Int] {
            var whole = CompositeProject.fromSingleRecording(
                recordingPath: recordingURL.path, stretches: [], durationSeconds: 1.0, hasAudio: false,
                hideIgnoredRegions: hidden, output: project.output,
                checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 1.0)]
            )
            whole.customLayouts = [CompositeLayout(id: "whole", name: "Whole", number: 0, slots: [
                CompositeSlot(id: "focus", role: .focus, frame: .full, shape: .rectangle, fit: .fill, zOrder: 0),
            ])]
            whole.scenes[0].layoutID = "whole"
            whole.ignoreRegions = project.ignoreRegions
            let url = dir.appendingPathComponent("hidden-\(hidden).mp4")
            let wholePlan = try CompositePlanner.plan(whole, sourceDurations: ["screen-1": CMTime(value: 1, timescale: 1)])
            let frames = try await CompositeRender.export(plan: wholePlan, to: url).videoFramesWritten
            #expect(frames == 30)
            let movie = try await CompositionSourceReaderPool.open(
                sources: [CompositionSourceDescriptor(slotID: "movie", url: url)], engine: engine
            )
            defer { movie.close() }
            return try (0..<frames).map { index in
                let frame = try #require(try movie.frame(for: "movie", at: CMTime(value: CMTimeValue(index), timescale: 30)))
                let pixels = RenderedPixels(frame, canvas: canvas, engine: engine)
                #expect(pixels[0.25, 0.25].g > pixels[0.25, 0.25].r + 60, "The rest of frame \(index) must stay")
                return pixels.all.count { $0.r > 150 && $0.g > 140 && $0.b < 110 }
            }
        }
        let shown = try await yellowPixels(hidden: false)
        #expect(shown.allSatisfy { $0 > 400 }, "\(shown)")
        let hidden = try await yellowPixels(hidden: true)
        #expect(hidden.allSatisfy { $0 == 0 }, "\(hidden)")

        // 4. Verify CompositeAnalysis.detectRegions executes end-to-end on the generated clip without error
        let detected = try await CompositeAnalysis.detectRegions(at: recordingURL, sampleCount: 3)
        #expect(detected.frameWidth == 64 && detected.frameHeight == 36)
        #expect(detected.sampleCount == 3)
        #expect(!detected.stretches.isEmpty)
        #expect(!detected.checkedRanges.isEmpty)
        #expect(detected.silenceTrimStart == nil && detected.silenceTrimEnd == nil)

        // 4b. A short extra layout in the middle of a clip is refused while unchecked, allows single-frame
        //     inspection, then exports once kept covered with zero extra-layout pixels reaching the movie.
        let extraLayoutURL = dir.appendingPathComponent("short-extra-layout.mp4")
        try await writeTestVideo(
            to: extraLayoutURL,
            width: 64,
            height: 36,
            frameRate: .rate30,
            frameCount: 60,
            colorForPixel: { frameIndex, x, y in
                // 2px uniform black border so margin detection stays deterministic.
                guard x >= 2 && x < 62 && y >= 2 && y < 34 else { return (0, 0, 0) }
                if (27..<33).contains(frameIndex) {
                    // Short extra layout (0.90s..1.10s): two bright magenta tiles on the top half.
                    let inLeftTile = (4..<28).contains(x) && (4..<16).contains(y)
                    let inRightTile = (36..<60).contains(x) && (4..<16).contains(y)
                    return (inLeftTile || inRightTile) ? (235, 30, 225) : (0, 0, 0)
                }
                // Main layout: left green screen panel (65% width x 89% height = 58% area).
                return x < 44 ? (25, 220, 45) : (0, 0, 0)
            }
        )
        let extraDetected = try await CompositeAnalysis.detectRegions(at: extraLayoutURL, sampleCount: 7)
        #expect(extraDetected.stretches.count >= 2, "Short extra layout must not be dropped")
        #expect(extraDetected.stretches.contains(where: \.isUnsure), "Short extra layout and boundaries must be marked unsure")

        let extraProject = CompositeProject.fromSingleRecording(
            name: "Short Extra Layout",
            recordingPath: extraLayoutURL.path,
            stretches: extraDetected.stretches,
            durationSeconds: 2.0,
            hasAudio: false,
            preset: .tidy,
            hideIgnoredRegions: true,
            ignoreStyle: .cover,
            output: project.output,
            checkedRanges: extraDetected.checkedRanges
        )
        let extraDurations = Dictionary(uniqueKeysWithValues: extraProject.sources.map { ($0.id, CMTime(value: 2, timescale: 1)) })
        let unreviewedPlan = try CompositePlanner.plan(extraProject, sourceDurations: extraDurations)
        let refusedExportURL = dir.appendingPathComponent("short-extra-refused.mp4")

        // Export MUST be refused while unsure parts remain unchecked, while single-frame rendering still works.
        await #expect(throws: CompositeExportPrivacyRefusedError.self) {
            _ = try await CompositeRender.export(plan: unreviewedPlan, to: refusedExportURL)
        }
        #expect(!FileManager.default.fileExists(atPath: refusedExportURL.path))
        let previewFrame = try await CompositeRender.renderFrame(plan: unreviewedPlan, at: CMTime(seconds: 1.0, preferredTimescale: 30), engine: engine)
        #expect(!previewFrame.extent.isEmpty)

        // Check each issue by keeping it covered; export now succeeds and zero magenta pixels reach any frame.
        var reviewedExtra = extraProject
        for issue in CompositeRegions.privacyIssues(in: reviewedExtra) {
            reviewedExtra = CompositeRegions.applyingPrivacyReview(
                .keepCovered,
                to: reviewedExtra,
                regionID: issue.regionID,
                startSeconds: issue.startSeconds,
                endSeconds: issue.endSeconds,
                sourcePath: issue.sourcePath
            )
        }
        #expect(CompositeRegions.exportPrivacyBlocker(for: reviewedExtra) == nil)
        let extraPlan = try CompositePlanner.plan(reviewedExtra, sourceDurations: extraDurations)
        let extraExportURL = dir.appendingPathComponent("short-extra-export.mp4")
        let extraExport = try await CompositeRender.export(plan: extraPlan, to: extraExportURL)
        #expect(extraExport.videoFramesWritten == 60)

        let extraPool = try await CompositionSourceReaderPool.open(
            sources: [CompositionSourceDescriptor(slotID: "extra", url: extraExportURL)],
            engine: engine
        )
        defer { extraPool.close() }
        var sawGreenInMainLayout = false
        for frameIdx in 0..<extraExport.videoFramesWritten {
            let exported = try #require(try extraPool.frame(for: "extra", at: CMTime(value: CMTimeValue(frameIdx), timescale: 30)))
            let px = RenderedPixels(exported, canvas: canvas, engine: engine)
            let magentaCount = px.all.count { $0.r > 150 && $0.b > 140 && $0.g < 110 }
            #expect(magentaCount == 0, "Short extra layout leaked \(magentaCount) magenta pixels at exported frame \(frameIdx)")
            if frameIdx == 0 {
                let greenCount = px.all.count { $0.g > 150 && $0.r < 90 && $0.b < 90 }
                sawGreenInMainLayout = greenCount > 100
            }
        }
        #expect(sawGreenInMainLayout, "Main layout green screen should still render outside the covered extra layout")

        // 5. Same video referenced by two sources with distinct trimStartSeconds/offsetSeconds renders cleanly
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
        let splitPixels = RenderedPixels(splitFrame, canvas: canvas, engine: engine)
        let splitFocus = splitPixels[0.54, 0.50]
        let splitCam = splitPixels[0.13, 0.215]
        #expect(splitFocus.g > splitFocus.r + 50 && splitFocus.g > splitFocus.b + 50)
        #expect(splitCam.r > splitCam.g + 50 && splitCam.r > splitCam.b + 50)
    }
}
