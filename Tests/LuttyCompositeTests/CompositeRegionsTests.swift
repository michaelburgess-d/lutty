@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreText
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

/// Renders an RGBA slide frame: black outer border, bright green shared-screen panel on the left
/// containing several crisp lines of readable slide text (for Vision OCR).
private func renderSlideRGBABytes(width: Int, height: Int, lines: [String]) throws -> [UInt8] {
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: GradeEngine.sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
        throw LuttyError.message("Could not allocate slide CGContext.")
    }
    // Black background
    ctx.setFillColor(CGColor(colorSpace: GradeEngine.sRGB, components: [0, 0, 0, 1])!)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    // Left shared-screen panel (68% width x 90% height = 61% area, bright green)
    let panelX = 12
    let panelY = 12
    let panelW = Int(Double(width) * 0.68)
    let panelH = height - 24
    ctx.setFillColor(CGColor(colorSpace: GradeEngine.sRGB, components: [25.0 / 255.0, 220.0 / 255.0, 45.0 / 255.0, 1])!)
    ctx.fill(CGRect(x: panelX, y: panelY, width: panelW, height: panelH))

    // Draw crisp dark slide text lines inside the green panel (CGContext origin is bottom-left).
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 14, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.04, alpha: 1),
    ]
    ctx.textMatrix = .identity
    for (idx, text) in lines.enumerated() {
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let baselineY = CGFloat(height - 54 - idx * 42)
        ctx.textPosition = CGPoint(x: CGFloat(panelX + 14), y: baselineY)
        CTLineDraw(ctLine, ctx)
    }
    return Array(UnsafeBufferPointer(start: ptr, count: width * height * 4))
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
            ]
        )
        let stretch2 = CompositeRegionStretch(
            id: "stretch-2",
            startSeconds: 5,
            endSeconds: 10,
            regions: [
                CompositeDetectedRegion(id: "r-cam2", role: .camera, rect: CompositeRect(x: 0.10, y: 0.10, width: 0.80, height: 0.80), label: "Camera · Sam", isPresenter: true),
            ]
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

        // Privacy issues are reported because the Toolbar ignore region is visible while hideIgnoredRegions is false
        #expect(!CompositeRegions.privacyIssues(in: base).isEmpty)

        // Planner selects stretch-scoped sources and deduplicates audio to exactly 1 voice
        let basePlan = try CompositePlanner.plan(base)
        #expect(basePlan.audioVoices.count == 1)
        let t2 = try #require(basePlan.frameState(at: CMTime(seconds: 2.0, preferredTimescale: 600)))
        #expect(t2.slotSamples[.focus]?.sourceID == "s1-screen-1")
        #expect(t2.slotSamples[.camera]?.sourceID == "s1-camera-1")
        let t7 = try #require(basePlan.frameState(at: CMTime(seconds: 7.0, preferredTimescale: 600)))
        #expect(t7.slotSamples[.camera]?.sourceID == "s2-camera-1")

        // 1. Tidy preset: enables Hide Participants, applies silence trim, cleans voice.
        // Without saved checkedRanges, the honest privacy check still reports the recording as unchecked even with Hide Participants on.
        let tidy = CompositeRegions.applyCleanupPreset(.tidy, to: base, silenceTrim: (start: 1.0, end: 9.0))
        try tidy.validate()
        #expect(tidy.hideIgnoredRegions == true)
        let uncheckedIssues = CompositeRegions.privacyIssues(in: tidy)
        #expect(uncheckedIssues.contains(where: { $0.kind == .uncheckedRange }))

        // When the whole recording was checked, no issues remain; a partial check still flags the unchecked tail.
        var checkedTidy = tidy
        checkedTidy.checkedRanges = [
            CompositeRecordingCheckedRanges(
                sourcePath: "/tmp/demo.mp4",
                ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 10.0)]
            ),
        ]
        #expect(CompositeRegions.privacyIssues(in: checkedTidy).isEmpty)

        var partiallyChecked = tidy
        partiallyChecked.checkedRanges = [
            CompositeRecordingCheckedRanges(
                sourcePath: "/tmp/demo.mp4",
                ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 5.0)]
            ),
        ]
        let partialIssues = CompositeRegions.privacyIssues(in: partiallyChecked)
        #expect(partialIssues.contains(where: { $0.kind == .uncheckedRange && abs($0.startSeconds - 5.0) < 0.1 }))

        // Unknown duration (durationSeconds == nil and no probed duration) refuses export even with checkedRanges.
        var unknownDur = checkedTidy
        for idx in unknownDur.sources.indices { unknownDur.sources[idx].durationSeconds = nil }
        let unknownDurIssues = CompositeRegions.privacyIssues(in: unknownDur)
        #expect(unknownDurIssues.contains(where: { $0.kind == .uncheckedRange }))
        #expect(CompositeRegions.exportPrivacyBlocker(for: unknownDur) != nil)

        // Stale short durationSeconds (10s) with probed duration (60s) refuses export for the unchecked 10..60s tail.
        var staleDur = checkedTidy
        for idx in staleDur.sources.indices { staleDur.sources[idx].trimEndSeconds = nil }
        let staleBlocker = CompositeRegions.exportPrivacyBlocker(for: staleDur, sourceDurations: ["/tmp/demo.mp4": 60.0])
        #expect(staleBlocker != nil)
        #expect(staleBlocker?.issues.contains(where: { $0.kind == .uncheckedRange && abs($0.startSeconds - 10.0) < 0.2 }) == true)

        // Replacing a file resets privacy checks and blocks export again.
        let resetReplaced = CompositeRegions.resettingPrivacyChecks(
            in: checkedTidy,
            forSourcePaths: ["/tmp/demo.mp4", "/tmp/replaced-demo.mp4"]
        )
        #expect(resetReplaced.checkedRanges == nil)
        #expect(resetReplaced.regionStretches.allSatisfy { $0.review == .notChecked && $0.confirmedCameraID == nil && $0.shownScreenID == nil })
        #expect(CompositeRegions.exportPrivacyBlocker(for: resetReplaced) != nil)
        #expect(CompositeRegions.shownRects(in: resetReplaced, sourcePath: "/tmp/demo.mp4", atNativeSeconds: 2.0).isEmpty)
        let tidyPlan = try CompositePlanner.plan(tidy)
        #expect(abs(tidyPlan.duration.seconds - 8.0) < 0.05)
        #expect(tidyPlan.audioVoices.count == 1)
        #expect(tidyPlan.audioVoices[0].audioEdits.voiceMode == .isolate)
        #expect(tidyPlan.audioVoices[0].audioEdits.normalizeLoudness == true)

        // A note fixed to the output moves with the scenes, and one in the trimmed start goes.
        let noted = [(0.2, 0.6), (5.0, 7.0)].reduce(base) { project, span in
            project.addingAnnotation(.makeDefault(id: "note-\(span.0)", kind: .highlight, anchor: .canvas,
                                                  startSeconds: span.0, durationSeconds: span.1 - span.0))
        }
        let tidyNotes = CompositeRegions.applyCleanupPreset(.tidy, to: noted, silenceTrim: (start: 1.0, end: 9.0)).annotations
        #expect(tidyNotes.map(\.id) == ["note-5.0"])
        #expect(tidyNotes.first.map { abs($0.startSeconds - 4) < 1e-6 && abs($0.endSeconds - 6) < 1e-6 } == true)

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

        // 6. Tidying after Presenter keeps the title card. Nobody shows until the sections are checked; once they are,
        //    the picture and speaker stay in time with no black gap.
        let unchecked = CompositeRegions.applyCleanupPreset(.tidy, to: presenter, silenceTrim: (start: 1.0, end: 9.0))
        #expect(unchecked.scenes.allSatisfy { $0.focusSourceID == nil && $0.cameraSourceID == nil })
        var checkedPresenter = presenter
        checkedPresenter.checkedRanges = checkedTidy.checkedRanges
        for (index, screen) in ["s1-screen-1", nil].enumerated() {
            checkedPresenter.regionStretches[index].review = .shownAsFound
            checkedPresenter.regionStretches[index].shownScreenID = screen
            checkedPresenter.regionStretches[index].confirmedCameraID = "s\(index + 1)-camera-1"
        }
        let tidied = CompositeRegions.applyCleanupPreset(.tidy, to: checkedPresenter, silenceTrim: (start: 1.0, end: 9.0))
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
        let deepTrim = CompositeRegions.applyCleanupPreset(.tidy, to: checkedPresenter, silenceTrim: (start: 5.5, end: 9.5))
        try deepTrim.validate()
        #expect(deepTrim.scenes.map(\.layoutID) == ["title-card", "camera"])
        #expect(abs(deepTrim.scenes[1].startSeconds - 3.0) < 1e-6)
        #expect(deepTrim.scenes[1].cameraSourceID == "s2-camera-1")

        // 8. A full-screen learner seen in a single sample is kept (not dropped as a glitch), marked unsure,
        //    widened by one sample interval on both sides, and fully covered via shownRects (empty).
        let screenRect = CompositeRect(x: 0.02, y: 0.05, width: 0.70, height: 0.90)
        let camRect = CompositeRect(x: 0.74, y: 0.08, width: 0.24, height: 0.36)
        func layoutASample(at t: Double, name: String? = "Alex", thumb: [UInt8]? = nil) -> CompositeRegionSampleObservation {
            var texts: [CompositeRegionOCRText] = [
                CompositeRegionOCRText(text: "Lesson 4: Optics and Refraction", rect: CompositeRect(x: 0.06, y: 0.12, width: 0.45, height: 0.06)),
                CompositeRegionOCRText(text: "Snell's Law connects angles of light", rect: CompositeRect(x: 0.06, y: 0.24, width: 0.48, height: 0.06)),
            ]
            if let name {
                texts.append(CompositeRegionOCRText(text: name, rect: CompositeRect(x: 0.76, y: 0.38, width: 0.18, height: 0.04)))
            }
            return CompositeRegionSampleObservation(
                timeSeconds: t,
                faces: [CompositeRegionFaceObservation(rect: CompositeRect(x: 0.80, y: 0.16, width: 0.10, height: 0.16), confidence: 0.95)],
                ocrTexts: texts,
                panelMetrics: [
                    CompositeRegionPanelMetrics(rect: screenRect, flatness: 0.85, edgeSharpness: 0.45, textureEnergy: 0.05),
                    CompositeRegionPanelMetrics(rect: camRect, flatness: 0.20, edgeSharpness: 0.10, textureEnergy: 0.60),
                ],
                predetectedPanels: [screenRect, camRect],
                tileThumbnails: thumb.map { [CompositeRegionTileThumbnail(rect: camRect, colours: $0)] } ?? []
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
            checkedRanges: singleSampleResult.checkedRanges
        )
        // Default-deny shownRects covers the single-sample learner AND the 2s padded boundaries on both sides.
        #expect(CompositeRegions.shownRects(in: singleSampleProject, sourcePath: "/tmp/class.mp4", atNativeSeconds: 3.0).isEmpty)
        #expect(CompositeRegions.shownRects(in: singleSampleProject, sourcePath: "/tmp/class.mp4", atNativeSeconds: 6.0).isEmpty)
        #expect(CompositeRegions.shownRects(in: singleSampleProject, sourcePath: "/tmp/class.mp4", atNativeSeconds: 9.0).isEmpty)
        #expect(CompositeRegions.privacyIssues(in: singleSampleProject).contains(where: { $0.kind == .needsReview }))

        // 8b. A camera whose name was read once stays the same stretch when the name pill hides during ordinary
        //     movement, but splits if a different name appears or the picture changes abruptly (a cut).
        let steadyA = [UInt8](repeating: 100, count: 64)
        let slightMove = [UInt8](repeating: 112, count: 64)
        let abruptCut = [UInt8](repeating: 220, count: 64)
        let steadyResult = CompositeRegions.analyze(
            samples: [
                layoutASample(at: 0, name: "Alex", thumb: steadyA),
                layoutASample(at: 2, name: nil, thumb: slightMove),
                layoutASample(at: 4, name: nil, thumb: steadyA),
            ],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 6.0,
            recordingPath: "/tmp/steady.mp4"
        )
        #expect(steadyResult.stretches.count == 1)

        let swappedNameResult = CompositeRegions.analyze(
            samples: [
                layoutASample(at: 0, name: "Alex", thumb: steadyA),
                layoutASample(at: 2, name: nil, thumb: slightMove),
                layoutASample(at: 4, name: "Sam", thumb: slightMove),
            ],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 6.0,
            recordingPath: "/tmp/swapped.mp4"
        )
        #expect(swappedNameResult.stretches.count >= 2)

        let abruptCutResult = CompositeRegions.analyze(
            samples: [
                layoutASample(at: 0, name: "Alex", thumb: steadyA),
                layoutASample(at: 2, name: nil, thumb: abruptCut),
                layoutASample(at: 4, name: nil, thumb: abruptCut),
            ],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 6.0,
            recordingPath: "/tmp/cut.mp4"
        )
        #expect(abruptCutResult.stretches.count >= 2)

        // 9. An unsure transition gap between two multi-sample layouts is widened by that gap on both sides.
        let layoutBScreen = CompositeRect(x: 0.28, y: 0.05, width: 0.70, height: 0.90)
        func layoutBSample(at t: Double) -> CompositeRegionSampleObservation {
            CompositeRegionSampleObservation(
                timeSeconds: t,
                ocrTexts: [
                    CompositeRegionOCRText(text: "Slide Deck Title Heading Here", rect: CompositeRect(x: 0.34, y: 0.14, width: 0.45, height: 0.06)),
                    CompositeRegionOCRText(text: "Second bullet with real slide content", rect: CompositeRect(x: 0.34, y: 0.26, width: 0.45, height: 0.06)),
                ],
                panelMetrics: [CompositeRegionPanelMetrics(rect: layoutBScreen, flatness: 0.90, edgeSharpness: 0.40, textureEnergy: 0.02)],
                predetectedPanels: [layoutBScreen]
            )
        }
        let gapResult = CompositeRegions.analyze(
            samples: [0, 2, 4, 6, 8].map { layoutASample(at: $0) } + [12, 14, 16, 18, 20].map { layoutBSample(at: $0) },
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 22.0,
            recordingPath: "/tmp/gap.mp4",
            boundaryPadSeconds: 2.0
        )
        #expect(gapResult.stretches.count == 3)
        #expect(gapResult.stretches[1].isUnsure == true)
        #expect(abs(gapResult.stretches[1].startSeconds - 4.0) < 1e-6)
        #expect(abs(gapResult.stretches[1].endSeconds - 16.0) < 1e-6)

        // 10. Undecodable frame creates an unsure stretch, leaves a gap in checkedRanges, and blocks export.
        let failedResult = CompositeRegions.analyze(
            samples: [layoutASample(at: 0), layoutASample(at: 2), layoutASample(at: 8), layoutASample(at: 10)],
            frameSize: CGSize(width: 640, height: 360),
            durationSeconds: 10.0,
            recordingPath: "/tmp/corrupt.mp4",
            failedSampleTimes: [5.0],
            boundaryPadSeconds: 2.0
        )
        #expect(failedResult.stretches.contains(where: { $0.isUnsure && $0.startSeconds <= 5.0 && $0.endSeconds >= 5.0 }))
        let failedProject = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/corrupt.mp4",
            stretches: failedResult.stretches,
            durationSeconds: 10.0,
            hideIgnoredRegions: true,
            checkedRanges: failedResult.checkedRanges
        )
        let failedIssues = CompositeRegions.privacyIssues(in: failedProject)
        #expect(failedIssues.contains(where: { $0.kind == .uncheckedRange }))
        #expect(CompositeRegions.exportPrivacyBlocker(for: failedProject) != nil)
        #expect(CompositeRegions.shownRects(in: failedProject, sourcePath: "/tmp/corrupt.mp4", atNativeSeconds: 5.0).isEmpty)

        // 11. Chat sidebars (exact & non-exact headers), 2-line name+status tiles, small screens, and floating
        //     faces are never accepted as a confident screen; Zoom 50/50 Side-by-Side with slide text IS `.screen`.
        let chatRect = CompositeRect(x: 0.72, y: 0.0, width: 0.28, height: 1.0)
        let chatClass = CompositeRegions.classifyPanel(
            rect: chatRect,
            faces: [],
            ocrTexts: [CompositeRegionOCRText(text: "Zoom Group Chat", rect: CompositeRect(x: 0.74, y: 0.02, width: 0.22, height: 0.04))],
            allPanels: [screenRect, chatRect]
        )
        #expect(chatClass.role == .ignore)

        let twoLineNameRect = CompositeRect(x: 0.05, y: 0.05, width: 0.65, height: 0.85)
        let twoLineNameClass = CompositeRegions.classifyPanel(
            rect: twoLineNameRect,
            faces: [],
            ocrTexts: [
                CompositeRegionOCRText(text: "Priya Raman", rect: CompositeRect(x: 0.20, y: 0.45, width: 0.20, height: 0.05)),
                CompositeRegionOCRText(text: "Muted", rect: CompositeRect(x: 0.20, y: 0.52, width: 0.12, height: 0.04)),
            ],
            allPanels: [twoLineNameRect]
        )
        #expect(twoLineNameClass.role == .ignore)

        let sideBySideScreen = CompositeRect(x: 0.0, y: 0.0, width: 0.50, height: 1.0)
        let sideBySideCam = CompositeRect(x: 0.50, y: 0.0, width: 0.50, height: 1.0)
        let sideBySideClass = CompositeRegions.classifyPanel(
            rect: sideBySideScreen,
            faces: [CompositeRegionFaceObservation(rect: CompositeRect(x: 0.65, y: 0.20, width: 0.18, height: 0.30), confidence: 0.95)],
            ocrTexts: [
                CompositeRegionOCRText(text: "Chapter 5: Thermodynamics Overview", rect: CompositeRect(x: 0.04, y: 0.15, width: 0.42, height: 0.06)),
                CompositeRegionOCRText(text: "Energy is conserved in closed systems", rect: CompositeRect(x: 0.04, y: 0.28, width: 0.42, height: 0.06)),
            ],
            allPanels: [sideBySideScreen, sideBySideCam]
        )
        #expect(sideBySideClass.role == .screen && sideBySideClass.confidence >= CompositeRegions.minimumConfidentScreenConfidence)

        let tinyScreenRect = CompositeRect(x: 0.05, y: 0.05, width: 0.40, height: 0.40) // 16% < 25%
        let tinyScreenClass = CompositeRegions.classifyPanel(
            rect: tinyScreenRect,
            faces: [],
            ocrTexts: [CompositeRegionOCRText(text: "let x = 1 + 2 + 3 + 4 + 5", rect: CompositeRect(x: 0.06, y: 0.10, width: 0.35, height: 0.05))],
            allPanels: [tinyScreenRect]
        )
        #expect(tinyScreenClass.role != .screen)

        // 12. This Is Me answers for its own part only, and never overwrites Keep Covered.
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
            hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 15.0)]
        )
        let confirmed = multiNameProject.settingPresenter(sourceID: "s1-camera-1")
        #expect(CompositeRegions.stretchState(in: confirmed, sourcePath: "/tmp/names.mp4", atNativeSeconds: 2.0)?.confirmedCameraID == "s1-camera-1")
        #expect(CompositeRegions.stretchState(in: confirmed, sourcePath: "/tmp/names.mp4", atNativeSeconds: 7.0)?.confirmedCameraID == nil)
        #expect(CompositeRegions.stretchState(in: confirmed, sourcePath: "/tmp/names.mp4", atNativeSeconds: 12.0)?.confirmedCameraID == nil)
        #expect(CompositeRegions.shownRects(in: confirmed, sourcePath: "/tmp/names.mp4", atNativeSeconds: 12.0).isEmpty)

        // Keep Covered on stretch 2 MUST survive clicking This Is Me on Alex in stretch 1.
        let keptS2 = CompositeRegions.applyingPrivacyReview(.keepCovered, to: multiNameProject, regionID: "s2-camera-1")
        let confirmedAfterKeep = keptS2.settingPresenter(sourceID: "s1-camera-1")
        let s2StateAfter = CompositeRegions.stretchState(in: confirmedAfterKeep, sourcePath: "/tmp/names.mp4", atNativeSeconds: 7.0)
        #expect(s2StateAfter?.review == .keptCovered)
        #expect(s2StateAfter?.confirmedCameraID == nil)
        #expect(CompositeRegions.shownRects(in: confirmedAfterKeep, sourcePath: "/tmp/names.mp4", atNativeSeconds: 7.0).isEmpty)

        // 13. Adding a missed section splits the recording, starts covered, can be reviewed by sectionID,
        //     an unknown regionID is a no-op, and editing timing requires checking again.
        let withMissed = CompositeRegions.addingMissedSection(
            to: checkedTidy,
            recordingPath: "/tmp/demo.mp4",
            startSeconds: 2.0,
            endSeconds: 4.0,
            sectionID: "missed-1"
        )
        try withMissed.project.validate()
        let missedState = CompositeRegions.stretchState(in: withMissed.project, sourcePath: "/tmp/demo.mp4", atNativeSeconds: 3.0)
        #expect(missedState?.isUnsure == true && missedState?.review == .notChecked && missedState?.sectionID == "missed-1")
        #expect(CompositeRegions.shownRects(in: withMissed.project, sourcePath: "/tmp/demo.mp4", atNativeSeconds: 3.0).isEmpty)
        #expect(CompositeRegions.privacyIssues(in: withMissed.project).contains(where: { $0.kind == .needsReview && $0.regionID == "missed-1" }))
        #expect(CompositeRegions.exportPrivacyBlocker(for: withMissed.project) != nil)

        // Unknown regionID with no explicit range must be a no-op (never blank the whole recording).
        let noopUnknown = CompositeRegions.applyingPrivacyReview(.keepCovered, to: withMissed.project, regionID: "does-not-exist")
        #expect(noopUnknown == withMissed.project)

        // Reviewing the missed section by its sectionID marks ONLY [2, 4] keptCovered; answering all rows clears blocker.
        let reviewedOnlyMissed = CompositeRegions.applyingPrivacyReview(.keepCovered, to: withMissed.project, regionID: "missed-1")
        #expect(CompositeRegions.stretchState(in: reviewedOnlyMissed, sourcePath: "/tmp/demo.mp4", atNativeSeconds: 3.0)?.review == .keptCovered)
        #expect(CompositeRegions.stretchState(in: reviewedOnlyMissed, sourcePath: "/tmp/demo.mp4", atNativeSeconds: 1.0)?.review == .notChecked)
        let reviewedAll = CompositeRegions.applyingPrivacyReview(.keepAllCovered, to: reviewedOnlyMissed)
        #expect(CompositeRegions.exportPrivacyBlocker(for: reviewedAll) == nil)

        // Editing a region's timing resets its stretch back to unchecked and blocks export again.
        let timingTarget = try #require(reviewedAll.sources.first(where: { $0.region != nil }))
        let retimed = try #require(reviewedAll.convertingRegionRole(
            sourceID: timingTarget.id,
            to: CompositeProject.regionRole(for: timingTarget.role),
            startSeconds: .some(0.5),
            endSeconds: .some(2.0)
        ))
        #expect(CompositeRegions.exportPrivacyBlocker(for: retimed.project) != nil)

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

        // With Hide Participants off, exportPrivacyBlocker returns nil (exports as before).
        var hideOff = withMissed.project
        hideOff.hideIgnoredRegions = false
        #expect(CompositeRegions.exportPrivacyBlocker(for: hideOff) == nil)
    }

    @Test func fastStillRenderCropsVirtualRegionsAndAppliesHideOthersCovers() async throws {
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
                    region: CompositeSourceRegion(rect: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5))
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

        let fullOnlyLayout = CompositeLayout(
            id: "full-only",
            name: "Full",
            number: 0,
            slots: [CompositeSlot(id: "focus", role: .focus, frame: .full, shape: .rectangle, fit: .fill, zOrder: 0)]
        )

        // Hide Participants covers the bottom-right yellow quadrant solidly when showing full recording
        var coverProject = CompositeProject(
            id: "fast-cover",
            name: "Cover Ignore",
            sources: [
                CompositeSource(id: "full", path: quadURL.path, role: .screen, isStillImage: true,
                                region: CompositeSourceRegion(rect: .full, confidence: 0.95)),
            ],
            customLayouts: [fullOnlyLayout],
            scenes: [
                CompositeScene(id: "s1", startSeconds: 0, layoutID: "full-only", focusSourceID: "full"),
            ],
            output: CompositeOutputSettings(width: 64, height: 36),
            ignoreRegions: [
                CompositeIgnoreRegion(
                    id: "ign-yellow",
                    sourcePath: quadURL.path,
                    rect: CompositeRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
                ),
            ],
            hideIgnoredRegions: false,
            checkedRanges: [
                CompositeRecordingCheckedRanges(
                    sourcePath: quadURL.path,
                    ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 5.0, fileRevision: CompositeRegions.fileRevision(at: quadURL.path))]
                ),
            ],
            regionStretches: [
                CompositeRegionStretchState(
                    sourcePath: quadURL.path,
                    startSeconds: 0,
                    endSeconds: 5.0,
                    review: .shownAsFound,
                    shownScreenID: "full"
                ),
            ]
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
        let greenStillIntact = hiddenPx[0.25, 0.25]
        #expect(greenStillIntact.g > 150 && greenStillIntact.r < 80)

        // A replaced screen is drawn over the covers and nobody has checked it, so neither a picture nor a movie is made.
        var replacedGrade = Grade()
        replacedGrade.pictureReplacements = [PictureReplacement(start: 0, end: 5, sourcePath: "/tmp/another-class.mp4")]
        let replaced = ["full": CompositeSourceEditOverrides(grade: replacedGrade)]
        let pictureError = await #expect(throws: LuttyError.self) {
            _ = try await CompositeRender.renderFrame(plan: hiddenPlan, at: .zero, sourceEdits: replaced, engine: engine)
        }
        #expect(pictureError?.localizedDescription.contains("replaced screen, which Hide Participants can’t check") == true)
        let movieURL = dir.appendingPathComponent("replaced.mp4")
        let movieError = await #expect(throws: LuttyError.self) {
            _ = try await CompositeRender.export(plan: hiddenPlan, to: movieURL, sourceEdits: replaced)
        }
        #expect(movieError?.localizedDescription.contains("replaced screen, which Hide Participants can’t check") == true)
        #expect(!FileManager.default.fileExists(atPath: movieURL.path))

        // Finding 2: A learner's camera floating OVER the shown full-bleed screen stays solidly covered in rendered pixels.
        var floatingLearner = coverProject
        floatingLearner.ignoreRegions = []
        floatingLearner.sources.append(CompositeSource(
            id: "learner-float",
            path: quadURL.path,
            role: .camera,
            label: "Camera · Learner",
            isStillImage: true,
            region: CompositeSourceRegion(rect: CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5), confidence: 0.92)
        ))
        let floatRedaction = CompositeRegions.frameRedaction(in: floatingLearner, sourcePath: quadURL.path, atNativeSeconds: 0.0)
        #expect(floatRedaction.shown == [.full])
        #expect(floatRedaction.covers == [CompositeRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5)])
        let floatPlan = try CompositePlanner.plan(floatingLearner)
        let floatImg = try await CompositeRender.renderFrame(plan: floatPlan, at: .zero, engine: engine)
        let floatPx = RenderedPixels(floatImg, canvas: canvas, engine: engine)
        let floatRedCount = floatPx.all.count { $0.r > 150 && $0.g < 90 && $0.b < 90 }
        let floatGreenCount = floatPx.all.count { $0.g > 150 && $0.r < 90 && $0.b < 90 }
        #expect(floatRedCount == 0, "Floating unconfirmed learner camera over shown screen leaked \(floatRedCount) red pixels")
        #expect(floatGreenCount > 100, "Shown screen outside floating learner should still render")

        // Finding 4: Changing an unconfirmed learner camera's role to Screen does NOT uncover it (resets stretch & clears confidence).
        let converted = try #require(floatingLearner.convertingRegionRole(sourceID: "learner-float", to: .screen))
        #expect(converted.project.source(forID: "learner-float")?.region?.confidence == 0)
        #expect(CompositeRegions.exportPrivacyBlocker(for: converted.project) != nil)
        let convPlan = try CompositePlanner.plan(converted.project)
        let convImg = try await CompositeRender.renderFrame(plan: convPlan, at: .zero, engine: engine)
        let convPx = RenderedPixels(convImg, canvas: canvas, engine: engine)
        let convRedCount = convPx.all.count { $0.r > 150 && $0.g < 90 && $0.b < 90 }
        #expect(convRedCount == 0, "Changing learner camera role to Screen leaked \(convRedCount) red pixels")

        // A lone camera with no shared screen is NOT shown until confirmed across ALL four clean-up presets.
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
            output: CompositeOutputSettings(width: 64, height: 36),
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 5.0, fileRevision: CompositeRegions.fileRevision(at: quadURL.path))]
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
        let covered = CompositeRenderer.applyRedaction(
            CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: canvas),
            shownRects: [.full],
            coverRects: [rect],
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

    /// In a part Lutty is unsure of, the screen and the teacher can both be shown, in one answer or in two, in either order.
    /// "This Is Me" alone never shows the screen, and the learner stays covered throughout.
    @Test(arguments: [["both"], ["me", "screen"], ["screen", "me"], ["me"]])
    func anUnsurePartCanShowTheScreenAndTheTeacher(answers: [String]) throws {
        let screenRect = CompositeRect(x: 0, y: 0.1, width: 0.7, height: 0.8)
        let teacherRect = CompositeRect(x: 0.72, y: 0.1, width: 0.25, height: 0.35)
        let learnerRect = CompositeRect(x: 0.72, y: 0.5, width: 0.25, height: 0.35)
        var project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4",
            stretches: [CompositeRegionStretch(
                id: "stretch-1", startSeconds: 0, endSeconds: 10,
                regions: [
                    CompositeDetectedRegion(id: "screen", role: .screen, rect: screenRect, confidence: 0.6),
                    CompositeDetectedRegion(id: "teacher", role: .camera, rect: teacherRect),
                    CompositeDetectedRegion(id: "learner", role: .camera, rect: learnerRect),
                ],
                isUnsure: true
            )],
            durationSeconds: 10, hasAudio: false, hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 10)]
        )
        func shown() -> (shown: [CompositeRect], covers: [CompositeRect]) {
            CompositeRegions.frameRedaction(in: project, sourcePath: "/tmp/class.mp4", atNativeSeconds: 5)
        }
        #expect(shown().shown.isEmpty)
        let issue = try #require(CompositeRegions.privacyIssues(in: project).first { $0.kind == .needsReview })
        let screen = try #require(issue.screenSourceID)
        let teacher = try #require(project.sources.first { $0.region?.rect == teacherRect }?.id)
        for answer in answers {
            switch answer {
            case "both": project = project.answeringPrivacyIssue(issue, with: .showScreenAndCamera(sourceID: teacher))
            case "me": project = project.answeringPrivacyIssue(issue, with: .confirmCamera(sourceID: teacher))
            default: project = project.answeringPrivacyIssue(issue, with: .showScreen)
            }
        }
        #expect(CompositeRegions.exportPrivacyBlocker(for: project) == nil)
        let showsScreen = answers != ["me"]
        #expect(shown().shown == (showsScreen ? [screenRect, teacherRect] : [teacherRect]))
        #expect(shown().covers.contains(learnerRect))
        #expect(project.scenes.first?.cameraSourceID == teacher)
        if showsScreen {
            #expect(project.scenes.first?.focusSourceID == screen)
            #expect(project.scenes.first?.layoutID == "presenter")
        }
    }

    /// A look at a class: a shared screen of real text beside the teacher, or something else in the same two boxes.
    private func classLook(_ time: Double, showsPersonInScreen: Bool = false, tileInCamera: Bool = false) -> CompositeRegionSampleObservation {
        let screen = CompositeRect(x: 0.02, y: 0.05, width: 0.70, height: 0.90)
        let camera = CompositeRect(x: 0.74, y: 0.05, width: 0.24, height: 0.45)
        return CompositeRegionSampleObservation(
            timeSeconds: time,
            faces: [CompositeRegionFaceObservation(rect: CompositeRect(x: 0.80, y: 0.12, width: 0.12, height: 0.25), confidence: 0.95)],
            ocrTexts: showsPersonInScreen ? [] : [
                CompositeRegionOCRText(text: "Lesson 4: Optics and Refraction", rect: CompositeRect(x: 0.08, y: 0.14, width: 0.45, height: 0.06)),
                CompositeRegionOCRText(text: "Measure the index in glass and water", rect: CompositeRect(x: 0.08, y: 0.26, width: 0.45, height: 0.06)),
            ],
            panelMetrics: [
                showsPersonInScreen ? CompositeRegionPanelMetrics(rect: screen, flatness: 0.2, edgeSharpness: 0.1, textureEnergy: 0.6)
                    : CompositeRegionPanelMetrics(rect: screen, flatness: 0.85, edgeSharpness: 0.45, textureEnergy: 0.05),
                CompositeRegionPanelMetrics(rect: camera, flatness: 0.20, edgeSharpness: 0.10, textureEnergy: 0.60),
            ],
            predetectedPanels: [screen, camera],
            changedAreas: tileInCamera
                ? [CompositeRegionChangedArea(rect: CompositeRect(x: 0.78, y: 0.30, width: 0.10, height: 0.18), share: 0.018, isTile: true)] : []
        )
    }

    /// Someone who takes the screen's box, or a tile that appears over the teacher, starts a part of its own. Answering
    /// the parts before and after never shows it.
    @Test(arguments: [true, false])
    func someoneInTheSameBoxIsAskedAboutSeparately(inScreen: Bool) throws {
        let looks = (0...15).map { index in
            let isThere = (6...9).contains(index)
            return classLook(Double(index) * 2, showsPersonInScreen: inScreen && isThere,
                             tileInCamera: !inScreen && (index == 6 || index == 10))
        }
        let found = CompositeRegions.analyze(samples: looks, frameSize: CGSize(width: 640, height: 360),
                                             durationSeconds: 30, recordingPath: "/tmp/class.mp4")
        var project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4", stretches: found.stretches, durationSeconds: 30, hasAudio: false,
            hideIgnoredRegions: true, checkedRanges: found.checkedRanges)
        for issue in CompositeRegions.privacyIssues(in: project) {
            // Rows also take in the covered moments around a change.
            let hasPerson = issue.startSeconds < 15 && (issue.endSeconds ?? 30) > 15
            if let camera = issue.cameraOptions.first, !hasPerson {
                #expect(issue.canShowScreen)
                project = project.answeringPrivacyIssue(issue, with: .showScreenAndCamera(sourceID: camera.id))
            }
        }
        func shown(_ time: Double) -> Int {
            CompositeRegions.shownRects(in: project, sourcePath: "/tmp/class.mp4", atNativeSeconds: time).count
        }
        #expect(shown(4) == 2)
        #expect(shown(27) == 2)
        for time in stride(from: 12.0, through: 18, by: 0.5) { #expect(shown(time) == 0, "At \(time) s") }
    }

    /// A layout that only one look found is not shown up to its neighbours, which found something else.
    @Test func aLayoutSeenOnceStaysCovered() {
        let person = CompositeRegionSampleObservation(
            timeSeconds: 14, faces: [CompositeRegionFaceObservation(rect: CompositeRect(x: 0.35, y: 0.2, width: 0.3, height: 0.45), confidence: 0.96)],
            predetectedPanels: [.full])
        let looks = [0, 2, 4, 6, 8].map { person.at($0) } + [classLook(12)] + [16, 18, 20, 22].map { person.at($0) }
        let found = CompositeRegions.analyze(samples: looks, frameSize: CGSize(width: 640, height: 360),
                                             durationSeconds: 24, recordingPath: "/tmp/class.mp4")
        #expect(found.stretches.filter { $0.startSeconds < 16 && $0.endSeconds > 8 }.allSatisfy { $0.regions.isEmpty })
    }

    /// A cut whose length rounds must not leave the next part of the recording blank.
    @Test func aCutBeforeAnsweringKeepsTheTeacher() throws {
        let teacher = CompositeRect(x: 0.02, y: 0.03, width: 0.96, height: 0.94)
        var project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4",
            stretches: [
                CompositeRegionStretch(id: "a", startSeconds: 0, endSeconds: 14, regions: [
                    CompositeDetectedRegion(id: "screen", role: .screen, rect: teacher, confidence: 0.98)]),
                CompositeRegionStretch(id: "b", startSeconds: 14, endSeconds: 30, regions: [
                    CompositeDetectedRegion(id: "teacher", role: .camera, rect: teacher)], isUnsure: true),
            ],
            durationSeconds: 30, hasAudio: false, hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 30)])
        project = try CompositePlanner.removing([5..<12.337127], from: project)
        let issue = try #require(CompositeRegions.privacyIssues(in: project).first)
        let camera = try #require(issue.cameraOptions.first?.id)
        project = project.answeringPrivacyIssue(issue, with: .confirmCamera(sourceID: camera))
        #expect(project.scenes.last?.cameraSourceID == camera)
    }

    /// "This Is Me" on a row of two parts with the same name shows the teacher in both, and never the screen.
    @Test(arguments: [true, false])
    func oneAnswerCoversTheWholeRow(withScreen: Bool) throws {
        let screen = CompositeRect(x: 0.02, y: 0.05, width: 0.70, height: 0.90)
        let teacher = CompositeRect(x: 0.74, y: 0.05, width: 0.24, height: 0.45)
        func part(_ id: String, _ start: Double, _ end: Double) -> CompositeRegionStretch {
            var regions = [CompositeDetectedRegion(id: id + "-camera", role: .camera, rect: teacher, label: "Camera · Maya Ross")]
            if withScreen { regions.append(CompositeDetectedRegion(id: id + "-screen", role: .screen, rect: screen, confidence: 0.98)) }
            return CompositeRegionStretch(id: id, startSeconds: start, endSeconds: end, regions: regions)
        }
        var project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4",
            stretches: [part("a", 0, 8),
                        CompositeRegionStretch(id: "gap", startSeconds: 8, endSeconds: 10, regions: [], isUnsure: true),
                        part("b", 10, 30)],
            durationSeconds: 30, hasAudio: false, hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 30)])
        let issues = CompositeRegions.privacyIssues(in: project)
        #expect(issues.count == 1)
        let issue = try #require(issues.first)
        project = project.answeringPrivacyIssue(issue, with: .confirmCamera(sourceID: try #require(issue.cameraOptions.first?.id)))
        #expect(CompositeRegions.exportPrivacyBlocker(for: project) == nil)
        for (time, shown) in [(4.0, [teacher]), (9, []), (20, [teacher])] {
            #expect(CompositeRegions.shownRects(in: project, sourcePath: "/tmp/class.mp4", atNativeSeconds: time) == shown)
        }
    }

    /// A box found in a frame stored on its side is where the person sees it, so a small tile stays small.
    @Test func aTurnedRecordingKeepsItsBoxesInPlace() {
        let turned = CompositeAnalysis.upright(
            CompositeRect(x: 0, y: 0, width: 0.25, height: 0.5), frame: CGSize(width: 640, height: 360),
            orientation: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 360, ty: 0))
        #expect(CompositeRegions.iou(turned, CompositeRect(x: 0.5, y: 0, width: 0.5, height: 0.25)) > 0.999)
    }

    /// A shown box with nothing inside the frame shows nothing, not the whole frame.
    @Test func aShownBoxOutsideTheFrameShowsNothing() {
        let canvas = CGRect(x: 0, y: 0, width: 64, height: 36)
        let covered = CompositeRenderer.applyRedaction(
            CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: canvas),
            shownRects: [CompositeRect(x: 1, y: 0, width: 1e-9, height: 0.5)], coverRects: [], hideIgnoredRegions: true)
        #expect(RenderedPixels(covered, canvas: canvas, engine: GradeEngine()).all.allSatisfy { $0.r < 60 })
    }

    /// One Show Screen never answers for a part whose screen is somewhere else, or isn't clearly a screen.
    @Test(arguments: [(0.98, 0.02, 1), (0.98, 0.28, 2), (0.6, 0.02, 2)])
    func screensThatDifferAreAskedAboutSeparately(confidence: Double, secondX: Double, rows: Int) {
        func part(_ id: String, _ start: Double, x: Double) -> CompositeRegionStretch {
            CompositeRegionStretch(id: id, startSeconds: start, endSeconds: start + 10, regions: [
                CompositeDetectedRegion(id: id, role: .screen, rect: CompositeRect(x: x, y: 0.05, width: 0.7, height: 0.9), confidence: confidence),
            ], isUnsure: true, note: CompositeRegions.busyNote)
        }
        let project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4", stretches: [part("a", 0, x: 0.02), part("b", 10, x: secondX)],
            durationSeconds: 20, hasAudio: false, hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 20)])
        #expect(CompositeRegions.privacyIssues(in: project).count == rows)
    }

    /// The line over a black preview: only where nothing shows because nobody has answered.
    @Test func theCoveredLineShowsOnlyOverAnUnansweredBlackPicture() throws {
        func part(_ id: String, _ start: Double, unsure: Bool) -> CompositeRegionStretch {
            CompositeRegionStretch(id: id, startSeconds: start, endSeconds: start + 10, regions: [
                CompositeDetectedRegion(id: id, role: .screen, rect: CompositeRect(x: 0.02, y: 0.05, width: 0.7, height: 0.9),
                                        confidence: 0.98),
            ], isUnsure: unsure, note: unsure ? CompositeRegions.busyNote : nil)
        }
        var project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.mp4", stretches: [part("a", 0, unsure: false), part("b", 10, unsure: true)],
            durationSeconds: 20, hasAudio: false, hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 20)])
        func covering(_ seconds: Double) throws -> CompositePrivacyIssue? {
            CompositeRegions.issueCoveringPicture(
                of: try CompositePlanner.plan(project), atMasterSeconds: seconds,
                issues: CompositeRegions.privacyIssues(in: project))
        }
        #expect(try covering(5) == nil)
        // A question about this moment, but the screen shows.
        let wholeClass = CompositePrivacyIssue(id: "all", kind: .uncheckedRange, startSeconds: 0, endSeconds: 20,
                                               message: "", sourcePath: "/tmp/class.mp4")
        #expect(CompositeRegions.issueCoveringPicture(
            of: try CompositePlanner.plan(project), atMasterSeconds: 5, issues: [wholeClass]) == nil)
        #expect(try covering(15)?.kind == .needsReview)
        // The first part is covered by choice, and the question is about the second.
        let answered = project
        project.regionStretches[0].review = .keptCovered
        #expect(try covering(5) == nil)
        #expect(try covering(15) != nil)
        project = answered
        // Covered by choice: still black, but there is nothing to check.
        for index in project.regionStretches.indices where project.regionStretches[index].startSeconds >= 10 {
            project.regionStretches[index].review = .keptCovered
        }
        #expect(CompositeRegions.privacyIssues(in: project).isEmpty)
        #expect(try covering(15) == nil)
    }

    /// A screenshot of a class is as private as a movie of one. Other photos in the project stay usable.
    @Test(arguments: [("/tmp/class.png", true), ("/tmp/holiday.png", false), ("/tmp/other.mp4", true)])
    func onlyPicturesWithRegionsAreKeptBack(file: String, covered: Bool) {
        var project = CompositeProject.fromSingleRecording(
            recordingPath: "/tmp/class.png", stretches: [
                CompositeRegionStretch(id: "a", startSeconds: 0, endSeconds: 5, regions: [
                    CompositeDetectedRegion(id: "s", role: .screen, rect: CompositeRect(x: 0.02, y: 0.05, width: 0.7, height: 0.9),
                                            confidence: 0.98),
                ]),
            ], durationSeconds: 5, hasAudio: false, hideIgnoredRegions: true)
        project.sources.append(CompositeSource(id: "photo", path: "/tmp/holiday.png", role: .content))
        #expect(CompositeRegions.coversRawFile(URL(fileURLWithPath: file), in: project) == covered)
        project.hideIgnoredRegions = false
        #expect(!CompositeRegions.coversRawFile(URL(fileURLWithPath: file), in: project))
    }

    /// Rebuilding a recording's regions, as Add Section and a replayed workflow do, shows nothing that wasn't shown before.
    @Test func rebuildingRegionsShowsNothingNew() throws {
        let screen = CompositeRect(x: 0.02, y: 0.05, width: 0.70, height: 0.90)
        let teacher = CompositeRect(x: 0.74, y: 0.05, width: 0.24, height: 0.45)
        let path = "/tmp/class.mp4"
        var project = CompositeProject.fromSingleRecording(
            recordingPath: path,
            stretches: [
                CompositeRegionStretch(id: "a", startSeconds: 0, endSeconds: 8, regions: [
                    CompositeDetectedRegion(id: "a-camera", role: .camera, rect: teacher),
                    CompositeDetectedRegion(id: "a-screen", role: .screen, rect: screen, confidence: 0.98)]),
                CompositeRegionStretch(id: "b", startSeconds: 8, endSeconds: 8.04, regions: [
                    CompositeDetectedRegion(id: "b-screen", role: .screen, rect: screen, confidence: 0.98)]),
                CompositeRegionStretch(id: "c", startSeconds: 8.04, endSeconds: 20, regions: [], isUnsure: true),
            ],
            durationSeconds: 20, hasAudio: false, hideIgnoredRegions: true,
            checkedRanges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 20)])
        let me = try #require(project.sources.first { $0.role == .camera }?.id)
        project = project.settingPresenter(sourceID: me)
        project = project.addingSource(CompositeSource(id: "again", path: path, role: .screen, durationSeconds: 20, hasAudio: false))
        let rebuilt = CompositeRegions.mergingSingleRecordingStretches(
            into: project, recordingPath: path, stretches: project.reconstructingStretches(for: path).stretches,
            durationSeconds: 20, hasAudio: false)
        for (time, shown) in [(4.0, [teacher]), (8.02, [screen]), (8.06, []), (15, [])] {
            #expect(CompositeRegions.shownRects(in: project, sourcePath: path, atNativeSeconds: time) == shown)
            #expect(CompositeRegions.shownRects(in: rebuilt, sourcePath: path, atNativeSeconds: time) == shown, "At \(time) s")
        }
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
            ]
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

    enum Arrival: CaseIterable, Sendable { case fading, small, faint, besideMovement }

    /// Someone who appears over a film that plays, or over anything else that keeps moving, can't be told from the
    /// movement. The part is one question that says so, with its times, and nothing exports until it is answered.
    @Test func constantMovementIsAskedAboutOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("film-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let slide = try renderSlideRGBABytes(width: 480, height: 270, lines: [
            "Lesson 4: Optics and Refraction", "Snell's Law connects angles of light", "Measure the index in glass and water"])
        let url = dir.appendingPathComponent("film.mp4")
        try await writeTestVideo(to: url, width: 480, height: 270, frameRate: FrameRate(numerator: 12), frameCount: 120, colorForPixel: { frame, x, y in
            if (30..<320).contains(x), (150..<245).contains(y) {
                if (72..<84).contains(frame), (150..<250).contains(x), (165..<225).contains(y) { return (235, 30, 225) }
                return (x + y + frame * 20) / 50 % 2 == 0 ? (30, 60, 120) : (190, 210, 120)
            }
            let offset = (y * 480 + x) * 4
            return (slide[offset], slide[offset + 1], slide[offset + 2])
        })
        let found = try await CompositeAnalysis.detectRegions(at: url)
        let project = CompositeProject.fromSingleRecording(
            recordingPath: url.path, stretches: found.stretches, durationSeconds: 10, hasAudio: false,
            hideIgnoredRegions: true, checkedRanges: found.checkedRanges)
        let issues = CompositeRegions.privacyIssues(in: project)
        #expect(issues.count <= 3)
        #expect(issues.contains { $0.startSeconds < 6 && ($0.endSeconds ?? 0) > 6.9 && $0.message.contains("unnoticed: watch all of it, from 0:0") })
        #expect(CompositeRegions.shownRects(in: project, sourcePath: url.path, atNativeSeconds: 6.5).isEmpty)
        #expect(CompositeRegions.exportPrivacyBlocker(for: project) != nil)
    }

    /// Someone's tile over the shared screen, between two regular looks, starts a part of its own however it arrives, so
    /// nobody approves the screen without it being listed.
    @Test(arguments: Arrival.allCases)
    func aTileOverTheScreenStartsAPartOfItsOwn(arrival: Arrival) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let slide = try renderSlideRGBABytes(width: 480, height: 270, lines: [
            "Lesson 4: Optics and Refraction", "Snell's Law connects angles of light", "Measure the index in glass and water"])
        let url = dir.appendingPathComponent("class.mp4")
        let isSmall = arrival == .small
        let columns = isSmall ? 270..<318 : 200..<320, rows = isSmall ? 190..<217 : 160..<230
        // There from 2.5 s to 3.5 s, between the looks at 2 s and 4 s.
        try await writeTestVideo(to: url, width: 480, height: 270, frameRate: FrameRate(numerator: 12), frameCount: 84, colorForPixel: { frame, x, y in
            let offset = (y * 480 + x) * 4
            let under = (slide[offset], slide[offset + 1], slide[offset + 2])
            if arrival == .besideMovement, (360..<400).contains(x), (20 + frame % 12 * 12..<80 + frame % 12 * 12).contains(y) {
                return (200, 200, 200)
            }
            guard (30..<42).contains(frame), columns.contains(x), rows.contains(y) else { return under }
            let tile: (UInt8, UInt8, UInt8) = arrival == .faint ? (57, 188, 77) : (235, 30, 225)
            let share = arrival == .fading ? min(1, Double(frame - 29) / 8) : 1
            func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8(Double(a) * (1 - share) + Double(b) * share) }
            return (mix(under.0, tile.0), mix(under.1, tile.1), mix(under.2, tile.2))
        })
        let found = try await CompositeAnalysis.detectRegions(at: url)
        let shown = found.stretches.filter { !$0.regions.isEmpty }
        #expect(shown.contains { $0.startSeconds < 1 && $0.regions.contains { $0.role == .screen } })
        // No part with something to show runs from before the tile into it.
        #expect(!shown.contains { $0.startSeconds < 2.45 && $0.endSeconds > 2.9 })
        #expect(shown.contains { $0.note == CompositeRegions.suddenChangeNote })
    }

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
            ]
        )

        let checkedWhole = CompositeCheckedTimeRange(
            startSeconds: 0, endSeconds: 1, fileRevision: CompositeRegions.fileRevision(at: recordingURL.path))
        let project = CompositeProject.fromSingleRecording(
            name: "Single File Test",
            recordingPath: recordingURL.path,
            stretches: [stretch],
            durationSeconds: 1.0,
            hasAudio: false,
            hideIgnoredRegions: true,
            output: CompositeOutputSettings(
                width: 64,
                height: 36,
                frameRate: .rate30,
                container: .mp4,
                codec: .h264,
                videoBitrate: 2_000_000
            ),
            checkedRanges: [checkedWhole]
        )
        try project.validate()

        // Deduplicated metadata probe returns identical naturalSize & duration for both virtual sources
        let probes = try await CompositeRender.probeSourceMetadata(for: project)
        #expect(probes.count == 2)
        #expect(project.ignoreRegions.count == 1)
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
            let fullStretch = CompositeRegionStretch(
                id: "stretch-1",
                startSeconds: 0,
                endSeconds: 1.0,
                regions: [
                    CompositeDetectedRegion(id: "screen-1", role: .screen, rect: .full, confidence: 0.95, label: "Screen"),
                    CompositeDetectedRegion(id: "ignore-1", role: .ignore, rect: CompositeRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), label: "Ignore 1"),
                ],
                review: .shownAsFound,
                shownScreenID: "screen-1"
            )
            var whole = CompositeProject.fromSingleRecording(
                recordingPath: recordingURL.path, stretches: [fullStretch], durationSeconds: 1.0, hasAudio: false,
                hideIgnoredRegions: hidden, output: project.output,
                checkedRanges: [checkedWhole]
            )
            whole.customLayouts = [CompositeLayout(id: "whole", name: "Whole", number: 0, slots: [
                CompositeSlot(id: "focus", role: .focus, frame: .full, shape: .rectangle, fit: .fill, zOrder: 0),
            ])]
            whole.scenes[0].layoutID = "whole"
            whole.scenes[0].focusSourceID = "screen-1"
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

        // 3b. A part that starts between two frames doesn't show the frame left on screen from the covered part before it.
        func greenScreen(at time: CMTime) async throws -> Int {
            func part(_ id: String, _ start: Double, _ end: Double, _ review: CompositeRegionStretchState.Review) -> CompositeRegionStretch {
                CompositeRegionStretch(id: id, startSeconds: start, endSeconds: end, regions: [
                    CompositeDetectedRegion(id: id, role: .screen, rect: .full, confidence: 0.95)],
                    review: review, shownScreenID: review == .shownAsFound ? id : nil)
            }
            let split = CompositeProject.fromSingleRecording(
                recordingPath: recordingURL.path,
                stretches: [part("hidden", 0, 0.51, .keptCovered), part("shown", 0.51, 1, .shownAsFound)],
                durationSeconds: 1, hasAudio: false, hideIgnoredRegions: true, output: project.output, checkedRanges: [checkedWhole])
            let splitPlan = try CompositePlanner.plan(
                split, sourceDurations: Dictionary(uniqueKeysWithValues: split.sources.map { ($0.id, CMTime(value: 1, timescale: 1)) }))
            let still = try await CompositeRender.renderFrame(plan: splitPlan, at: time, engine: engine)
            return RenderedPixels(still, canvas: canvas, engine: engine).all.count { $0.g > 150 && $0.r < 90 }
        }
        #expect(try await greenScreen(at: CMTime(value: 52, timescale: 100)) == 0)
        #expect(try await greenScreen(at: CMTime(value: 60, timescale: 100)) > 100)

        // 4. Verify CompositeAnalysis.detectRegions executes end-to-end on the generated clip without error
        let detected = try await CompositeAnalysis.detectRegions(at: recordingURL, sampleCount: 3)
        #expect(detected.frameWidth == 64 && detected.frameHeight == 36)
        #expect(detected.sampleCount >= 3)
        #expect(!detected.stretches.isEmpty)
        #expect(!detected.checkedRanges.isEmpty)
        #expect(detected.silenceTrimStart == nil && detected.silenceTrimEnd == nil)

        // 4b. A 12-second class clip with a clear shared screen (real slide text) and a learner who appears
        //     for 2 seconds (t = 6.0..8.0) and again for a third of a second between two looks (9.5 s) is caught, refused while unchecked,
        //     covered on single-frame inspection, and exports with ZERO learner pixels while keeping the slide.
        let slideW = 480
        let slideH = 270
        let slideBytes = try renderSlideRGBABytes(
            width: slideW,
            height: slideH,
            lines: [
                "Lesson 4: Optics and Refraction",
                "Snell's Law connects angles of light",
                "Measure the index in glass and water",
            ]
        )
        let extraLayoutURL = dir.appendingPathComponent("two-second-learner.mp4")
        let extraFPS = FrameRate(numerator: 6)
        try await writeTestVideo(
            to: extraLayoutURL,
            width: slideW,
            height: slideH,
            frameRate: extraFPS,
            frameCount: 72, // 12.0 seconds at 6 fps
            colorForPixel: { frameIndex, x, y in
                if (36..<48).contains(frameIndex) || (57..<59).contains(frameIndex) {
                    // Learner appearances: two bright magenta tiles.
                    let inLeftTile = (24..<220).contains(x) && (24..<150).contains(y)
                    let inRightTile = (260..<456).contains(x) && (24..<150).contains(y)
                    return (inLeftTile || inRightTile) ? (235, 30, 225) : (0, 0, 0)
                }
                let off = (y * slideW + x) * 4
                return (slideBytes[off], slideBytes[off + 1], slideBytes[off + 2])
            }
        )
        let extraDetected = try await CompositeAnalysis.detectRegions(at: extraLayoutURL)
        #expect(extraDetected.stretches.count >= 2, "2-second learner must not be dropped")
        #expect(extraDetected.stretches.contains { $0.isUnsure }, "2-second learner and boundaries must be marked unsure")

        let extraOutput = CompositeOutputSettings(
            width: 160,
            height: 90,
            frameRate: extraFPS,
            container: .mp4,
            codec: .h264,
            videoBitrate: 2_000_000
        )
        let extraProject = CompositeProject.fromSingleRecording(
            name: "Two Second Learner",
            recordingPath: extraLayoutURL.path,
            stretches: extraDetected.stretches,
            durationSeconds: 12.0,
            hasAudio: false,
            preset: .tidy,
            hideIgnoredRegions: true,
            output: extraOutput,
            checkedRanges: extraDetected.checkedRanges
        )
        let extraDurations = Dictionary(uniqueKeysWithValues: extraProject.sources.map { ($0.id, CMTime(value: 12, timescale: 1)) })
        let unreviewedPlan = try CompositePlanner.plan(extraProject, sourceDurations: extraDurations)
        let refusedExportURL = dir.appendingPathComponent("two-second-learner-refused.mp4")

        // Export MUST be refused while unsure parts remain unchecked, while single-frame rendering still works and covers the learner.
        await #expect(throws: CompositeExportPrivacyRefusedError.self) {
            _ = try await CompositeRender.export(plan: unreviewedPlan, to: refusedExportURL)
        }
        #expect(!FileManager.default.fileExists(atPath: refusedExportURL.path))
        let extraCanvas = CGRect(x: 0, y: 0, width: 160, height: 90)
        let previewFrame = try await CompositeRender.renderFrame(plan: unreviewedPlan, at: CMTime(seconds: 7.0, preferredTimescale: 6), engine: engine)
        let previewPx = RenderedPixels(previewFrame, canvas: extraCanvas, engine: engine)
        let previewMagenta = previewPx.all.count { $0.r > 150 && $0.b > 140 && $0.g < 110 }
        #expect(previewMagenta == 0, "Preview during 2-second learner leaked \(previewMagenta) magenta pixels")

        // Answer every listed privacy row via shared CompositeProjectMutator (`answeringPrivacyIssue`); export now succeeds.
        var reviewedExtra = extraProject
        for issue in CompositeRegions.privacyIssues(in: reviewedExtra) {
            reviewedExtra = reviewedExtra.answeringPrivacyIssue(issue, with: .keepCovered)
        }
        #expect(CompositeRegions.exportPrivacyBlocker(for: reviewedExtra) == nil)
        let extraPlan = try CompositePlanner.plan(reviewedExtra, sourceDurations: extraDurations)
        let extraExportURL = dir.appendingPathComponent("two-second-learner-export.mp4")
        let extraExport = try await CompositeRender.export(plan: extraPlan, to: extraExportURL)
        #expect(extraExport.videoFramesWritten == 72)

        let extraPool = try await CompositionSourceReaderPool.open(
            sources: [CompositionSourceDescriptor(slotID: "extra", url: extraExportURL)],
            engine: engine
        )
        defer { extraPool.close() }
        var sawGreenInMainLayout = false
        for frameIdx in 0..<extraExport.videoFramesWritten {
            let exported = try #require(try extraPool.frame(for: "extra", at: CMTime(value: CMTimeValue(frameIdx), timescale: 6)))
            let px = RenderedPixels(exported, canvas: extraCanvas, engine: engine)
            let magentaCount = px.all.count { $0.r > 150 && $0.b > 140 && $0.g < 110 }
            #expect(magentaCount == 0, "2-second learner leaked \(magentaCount) magenta pixels at exported frame \(frameIdx)")
            if frameIdx == 0 {
                let greenCount = px.all.count { $0.g > 150 && $0.r < 90 && $0.b < 90 }
                sawGreenInMainLayout = greenCount > 300
            }
        }
        #expect(sawGreenInMainLayout, "Main layout green screen with real slide text should still render outside the covered 2-second learner")

        // Another file put at the same path is nobody's checked recording: it is covered and refused.
        let extraDate = try #require(try FileManager.default.attributesOfItem(atPath: extraLayoutURL.path)[.modificationDate] as? Date)
        #expect(!CompositeRegions.shownRects(in: reviewedExtra, sourcePath: extraLayoutURL.path, atNativeSeconds: 1).isEmpty)
        try FileManager.default.setAttributes([.modificationDate: extraDate.addingTimeInterval(5)], ofItemAtPath: extraLayoutURL.path)
        #expect(CompositeRegions.shownRects(in: reviewedExtra, sourcePath: extraLayoutURL.path, atNativeSeconds: 1).isEmpty)
        #expect(CompositeRegions.exportPrivacyBlocker(for: reviewedExtra) != nil)
        try FileManager.default.setAttributes([.modificationDate: extraDate], ofItemAtPath: extraLayoutURL.path)

        // Stale short durationSeconds on a reviewed project MUST still refuse export when plan probes a longer file.
        var staleReviewed = reviewedExtra
        for idx in staleReviewed.sources.indices {
            staleReviewed.sources[idx].durationSeconds = 2.0
            staleReviewed.sources[idx].trimEndSeconds = nil
        }
        staleReviewed.checkedRanges = [
            CompositeRecordingCheckedRanges(
                sourcePath: extraLayoutURL.path,
                ranges: [CompositeCheckedTimeRange(
                    startSeconds: 0, endSeconds: 2.0, fileRevision: extraDetected.checkedRanges.first?.fileRevision)]
            ),
        ]
        staleReviewed.regionStretches = staleReviewed.regionStretches.filter { $0.endSeconds <= 2.05 }
        let stalePlan = try CompositePlanner.plan(staleReviewed, sourceDurations: extraDurations)
        let staleExportURL = dir.appendingPathComponent("stale-refused.mp4")
        await #expect(throws: CompositeExportPrivacyRefusedError.self) {
            _ = try await CompositeRender.export(plan: stalePlan, to: staleExportURL)
        }
        #expect(!FileManager.default.fileExists(atPath: staleExportURL.path))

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

private extension CompositeRegionSampleObservation {
    func at(_ time: Double) -> Self {
        var copy = self
        copy.timeSeconds = time
        return copy
    }
}

extension CompositeRegionsTests {
    @Test func movingCoverFollowsOriginalFramesAcrossCutWithoutChangingSoundOrReview() throws {
        let source = CompositeSource(id: "screen", path: "/lesson.mov", role: .screen, durationSeconds: 12,
                                     hasAudio: true, removedRanges: [.init(startSeconds: 2, endSeconds: 5)])
        var project = CompositeProject(sources: [source])
        let before = try CompositePlanner.plan(project)
        var cover = CompositeCover(sourceID: source.id, start: 6, end: 9,
                                   rect: .init(x: 0, y: 0, width: 0.25, height: 0.5))
        cover.place(.init(x: 0.5, y: 0, width: 0.25, height: 0.5), at: 8)
        project.covers = [cover]
        let reopened = try CompositeProject.decodeJSON(project.encodeJSON())
        let plan = try CompositePlanner.plan(reopened)
        #expect(plan.audioVoices == before.audioVoices)
        #expect(!plan.project.hideIgnoredRegions)
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 64, height: 36)
        let white = CIImage(color: CIColor.white).cropped(to: canvas)
        func pixels(at seconds: Double) throws -> RenderedPixels {
            let sample = try #require(plan.clock.sampleTime(for: "screen", at: TimelineEdits.roundedTime(seconds)))
            let image = CompositeRenderer.prepareSourceImage(white, source: source, in: plan.project, at: sample.sourceTime.seconds)
            return RenderedPixels(image, canvas: canvas, engine: engine)
        }
        #expect(try pixels(at: 2.99)[0.1, 0.2].r > 240)
        #expect(try pixels(at: 3)[0.1, 0.2].r < 10)
        let middle = try pixels(at: 4)
        #expect(middle[0.35, 0.2].r < 10)
        #expect(middle[0.1, 0.2].r > 240)
        #expect(middle[0.35, 0.8].r > 240)
        #expect(try pixels(at: 5.99)[0.6, 0.2].r < 10)
        #expect(try pixels(at: 6)[0.6, 0.2].r > 240)
    }
}
