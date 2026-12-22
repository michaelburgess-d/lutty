import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyProject
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct VideoFXParityTests {
    private static let width = 64
    private static let height = 36
    private static let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    private static let maxAllowedChannelDiff = 2.0 / 255.0

    // MARK: - Synthetic Frame & Pixel Helpers

    /// Generates a bright, high-contrast synthetic 64x36 frame with zero near-black pixels
    /// (every pixel channel >= 0.20), making black-edge leaks immediately detectable.
    private static func makeSyntheticFrame(variant: Int = 0) -> CIImage {
        var rgba = [Float](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let y = Float(row) / Float(max(1, height - 1))
            for col in 0..<width {
                let x = Float(col) / Float(max(1, width - 1))
                let checker: Float = ((row / 4 + col / 4) % 2 == 0) ? 0.30 : 0.10
                let spot: Float = (abs(col - width / 2) < 5 && abs(row - height / 2) < 5) ? 0.35 : 0.0
                let idx = (row * width + col) * 4
                if variant == 0 {
                    rgba[idx] = min(0.95, 0.25 + x * 0.45 + checker + spot)
                    rgba[idx + 1] = min(0.95, 0.22 + y * 0.40 + checker * 0.8 + spot)
                    rgba[idx + 2] = min(0.95, 0.20 + (1.0 - x) * 0.45 + checker * 0.6 + spot)
                } else {
                    rgba[idx] = min(0.95, 0.22 + (1.0 - y) * 0.45 + checker * 0.6 + spot)
                    rgba[idx + 1] = min(0.95, 0.25 + x * 0.45 + checker + spot)
                    rgba[idx + 2] = min(0.95, 0.24 + y * 0.45 + checker * 0.8 + spot)
                }
                rgba[idx + 3] = 1.0
            }
        }
        return CIImage(
            bitmapData: Data(bytes: rgba, count: rgba.count * MemoryLayout<Float>.size),
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
    }

    private static func makePlan(fps: Double = 30) -> ProductionExport.Plan {
        ProductionExport.Plan(
            width: width,
            height: height,
            crop: bounds,
            normalizedCrop: CropGeometry.full,
            codec: "h264",
            container: "mp4",
            backend: "avfoundation",
            preservesAlpha: false,
            jpegBackground: nil,
            framesPerSecond: fps,
            frameRate: nil,
            regridsFrameRate: false,
            duration: nil,
            videoBitrate: nil,
            audioBitrate: nil,
            audioMode: .none,
            jpegQuality: nil,
            estimatedBytes: nil,
            targetBytes: nil,
            compressionRatio: nil,
            qualityLoss: nil,
            warnings: []
        )
    }

    private static func renderRGBAf(_ image: CIImage, using engine: GradeEngine) -> [Float] {
        var buffer = [Float](repeating: 0, count: width * height * 4)
        engine.context.render(
            image.cropped(to: bounds),
            toBitmap: &buffer,
            rowBytes: width * 16,
            bounds: bounds,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        return buffer
    }

    private static func maxChannelDiff(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return .infinity }
        var worst = 0.0
        for i in stride(from: 0, to: lhs.count, by: 4) {
            for c in 0..<3 {
                let d = abs(Double(lhs[i + c]) - Double(rhs[i + c]))
                if d > worst { worst = d }
            }
        }
        return worst
    }

    private static func minBorderChannel(_ pixels: [Float]) -> Double {
        var lowest = Double.infinity
        for row in 0..<height {
            for col in 0..<width where row == 0 || row == height - 1 || col == 0 || col == width - 1 {
                let idx = (row * width + col) * 4
                let luma = 0.2126 * Double(pixels[idx]) + 0.7152 * Double(pixels[idx + 1]) + 0.0722 * Double(pixels[idx + 2])
                if luma < lowest { lowest = luma }
            }
        }
        return lowest
    }

    // MARK: - 1. Transition Preview == Export Parity (All 9 Kinds)

    @Test func allNineTransitionsMatchBetweenPreviewAndExport() throws {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
        let plan = Self.makePlan()
        let outgoing = Self.makeSyntheticFrame(variant: 0)
        let incoming = Self.makeSyntheticFrame(variant: 1)

        let outSectionID = UUID()
        let inSectionID = UUID()
        var grade = Grade()
        grade.picture.contrast = 0.12
        let shotA = ShotGradeOverride(pictureDelta: try ShotPictureDelta(offsets: [.exposure: 0.15]))
        let shotB = ShotGradeOverride(pictureDelta: try ShotPictureDelta(offsets: [.warmth: 0.2]))
        grade.shotGrades = try ShotGrades(overrides: [outSectionID: shotA, inSectionID: shotB])

        let outSourceTime = CMTime(seconds: 2.0, preferredTimescale: 600)
        let inSourceTime = CMTime(seconds: 2.0, preferredTimescale: 600)

        for kind in TimelineTransitionKind.allCases {
            let transition = TimelineTransition(
                incomingSectionID: inSectionID,
                kind: kind,
                duration: 0.6,
                direction: .right,
                feather: 0.25
            )
            let previewImage = previewEngine.renderTransition(
                outgoing: outgoing,
                incoming: incoming,
                outgoingOwner: outSectionID,
                incomingOwner: inSectionID,
                outgoingSourceTime: outSourceTime,
                incomingSourceTime: inSourceTime,
                transition: transition,
                progress: 0.5,
                with: grade,
                at: 2.0,
                clipDuration: 4.0
            )
            let exportImage = ProductionExport.renderTransition(
                outgoing: outgoing,
                incoming: incoming,
                outgoingOwner: outSectionID,
                incomingOwner: inSectionID,
                outgoingSourceTime: outSourceTime,
                incomingSourceTime: inSourceTime,
                transition: transition,
                progress: 0.5,
                plan: plan,
                grade: grade,
                engine: exportEngine,
                opaque: true,
                time: 2.0,
                clipDuration: 4.0
            )

            let previewPixels = Self.renderRGBAf(previewImage, using: previewEngine)
            let exportPixels = Self.renderRGBAf(exportImage, using: exportEngine)
            let diff = Self.maxChannelDiff(previewPixels, exportPixels)
            #expect(
                diff <= Self.maxAllowedChannelDiff,
                "Transition \(kind.rawValue) preview/export max channel diff \(diff) exceeded 2/255"
            )
        }
    }

    // MARK: - 2. ClipMotion Preview == Export Parity & Edge Clamp Safety

    @Test func clipMotionPresetsAndSubjectFollowMatchPreviewAndExportWithZeroBlackEdges() {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
        let plan = Self.makePlan()
        let source = Self.makeSyntheticFrame(variant: 0)
        let clipDuration = 4.0

        let followSamples = [
            SubjectTrackSample(time: 0.0, rect: CGRect(x: 0.15, y: 0.25, width: 0.22, height: 0.30)),
            SubjectTrackSample(time: 1.5, rect: CGRect(x: 0.45, y: 0.35, width: 0.24, height: 0.32)),
            SubjectTrackSample(time: 3.0, rect: CGRect(x: 0.70, y: 0.20, width: 0.20, height: 0.28)),
            SubjectTrackSample(time: 4.0, rect: CGRect(x: 0.60, y: 0.40, width: 0.22, height: 0.30)),
        ]
        let followMotion = SubjectFollowSolver.solve(samples: followSamples)

        let cases: [(name: String, motion: ClipMotion, times: [Double])] = [
            ("kenBurnsIn", ClipMotion.makePreset(.kenBurnsIn, duration: clipDuration), [0.0, 1.5, 3.2, 4.0]),
            ("punchIn", ClipMotion.makePreset(.punchIn, duration: clipDuration, playhead: 1.0), [0.5, 1.07, 1.5, 3.0]),
            ("followSubject", followMotion, [0.0, 1.2, 2.4, 3.8]),
        ]

        for testCase in cases {
            var grade = Grade()
            grade.clipMotion = testCase.motion
            #expect(grade.clipMotion.autoEdgeClamp)

            for t in testCase.times {
                let previewImage = previewEngine.render(source, with: grade, at: t, clipDuration: clipDuration)
                let exportImage = ProductionExport.render(
                    source,
                    plan: plan,
                    grade: grade,
                    engine: exportEngine,
                    opaque: true,
                    time: t,
                    clipDuration: clipDuration
                )
                let previewPixels = Self.renderRGBAf(previewImage, using: previewEngine)
                let exportPixels = Self.renderRGBAf(exportImage, using: exportEngine)
                let diff = Self.maxChannelDiff(previewPixels, exportPixels)
                #expect(
                    diff <= Self.maxAllowedChannelDiff,
                    "ClipMotion \(testCase.name) at t=\(t) preview/export diff \(diff) exceeded 2/255"
                )

                // Synthetic source has min channel >= 0.20 everywhere, so border luminance must never leak black.
                let minBorder = Self.minBorderChannel(previewPixels)
                #expect(
                    minBorder > 0.15,
                    "ClipMotion \(testCase.name) at t=\(t) leaked dark edge pixel (min border luma \(minBorder))"
                )
            }
        }
    }

    // MARK: - 3. Creative Video FX Preview == Export Parity (All 9 Kinds, Inside & Outside Span)

    @Test func allNineVideoFXMatchPreviewAndExportInsideAndLeaveOutsideUnchanged() {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
        let plan = Self.makePlan()
        let source = Self.makeSyntheticFrame(variant: 0)
        let clipDuration = 5.0

        let neutralGrade = Grade()
        let neutralPreviewPixels = Self.renderRGBAf(
            previewEngine.render(source, with: neutralGrade, at: 0.5, clipDuration: clipDuration),
            using: previewEngine
        )
        let neutralExportPixels = Self.renderRGBAf(
            ProductionExport.render(
                source,
                plan: plan,
                grade: neutralGrade,
                engine: exportEngine,
                opaque: true,
                time: 0.5,
                clipDuration: clipDuration
            ),
            using: exportEngine
        )

        for kind in VideoFXKind.allCases {
            let span = VideoFXSpan(
                kind: kind,
                enabled: true,
                intensity: 0.8,
                rate: 1.3,
                seed: 19,
                startTime: 1.0,
                endTime: 3.0,
                fadeIn: 0.1,
                fadeOut: 0.1,
                blurStyle: .radial
            )
            var grade = Grade()
            grade.videoFX = [span]

            // Inside active span [1.0, 3.0): preview == export within 2/255 and visibly alters pixels.
            let insideTime = 1.65
            let previewInside = Self.renderRGBAf(
                previewEngine.render(source, with: grade, at: insideTime, clipDuration: clipDuration),
                using: previewEngine
            )
            let exportInside = Self.renderRGBAf(
                ProductionExport.render(
                    source,
                    plan: plan,
                    grade: grade,
                    engine: exportEngine,
                    opaque: true,
                    time: insideTime,
                    clipDuration: clipDuration
                ),
                using: exportEngine
            )
            let insideDiff = Self.maxChannelDiff(previewInside, exportInside)
            #expect(
                insideDiff <= Self.maxAllowedChannelDiff,
                "VideoFX \(kind.rawValue) inside span preview/export diff \(insideDiff) exceeded 2/255"
            )
            #expect(
                Self.maxChannelDiff(neutralPreviewPixels, previewInside) > 0.01,
                "VideoFX \(kind.rawValue) should visibly affect pixels inside [1.0, 3.0)"
            )

            // Outside active span: zero pixel alteration vs neutral frame in both preview and export.
            for outsideTime in [0.5, 3.5] {
                let previewOutside = Self.renderRGBAf(
                    previewEngine.render(source, with: grade, at: outsideTime, clipDuration: clipDuration),
                    using: previewEngine
                )
                let exportOutside = Self.renderRGBAf(
                    ProductionExport.render(
                        source,
                        plan: plan,
                        grade: grade,
                        engine: exportEngine,
                        opaque: true,
                        time: outsideTime,
                        clipDuration: clipDuration
                    ),
                    using: exportEngine
                )
                #expect(
                    Self.maxChannelDiff(previewOutside, neutralPreviewPixels) <= 1e-5,
                    "VideoFX \(kind.rawValue) altered preview pixels outside active span at t=\(outsideTime)"
                )
                #expect(
                    Self.maxChannelDiff(exportOutside, neutralExportPixels) <= 1e-5,
                    "VideoFX \(kind.rawValue) altered export pixels outside active span at t=\(outsideTime)"
                )
            }
        }
    }

    // MARK: - 4. Animated Text Backing & Animation Preview == Export Parity

    @Test func animatedTextBackingsAndAnimationsMatchPreviewAndExport() {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
        let plan = Self.makePlan()
        let source = Self.makeSyntheticFrame(variant: 0)
        let clipDuration = 4.0

        let backings: [TextBackingStyle] = [.pill, .lowerThirdBar, .frosted]
        let animations: [TextAnimationKind] = [.fade, .slideUp, .pop, .blurReveal, .typewriter]

        for (index, anim) in animations.enumerated() {
            let backing = backings[index % backings.count]
            var overlay = TextOverlay(kind: .text)
            overlay.content = "Lutty Title"
            overlay.fontScale = 0.14
            overlay.position = CGPoint(x: 0.5, y: 0.5)
            overlay.start = 0.5
            overlay.end = 3.0
            overlay.backingStyle = backing
            overlay.backingColor = "#141822"
            overlay.backingOpacity = 0.82
            overlay.accentColor = "#F59E0B"
            overlay.strokeColor = "#000000"
            overlay.strokeWidth = 1.5
            overlay.shadowOpacity = 0.5
            overlay.enterAnimation = anim
            overlay.exitAnimation = anim
            overlay.enterDuration = 0.5
            overlay.exitDuration = 0.5

            var grade = Grade()
            grade.textOverlays = [overlay]

            // Test mid-enter (t = 0.75), hold (t = 1.75), and mid-exit (t = 2.75).
            for t in [0.75, 1.75, 2.75] {
                let previewImage = previewEngine.render(source, with: grade, at: t, clipDuration: clipDuration)
                let exportImage = ProductionExport.render(
                    source,
                    plan: plan,
                    grade: grade,
                    engine: exportEngine,
                    opaque: true,
                    time: t,
                    clipDuration: clipDuration
                )
                let previewPixels = Self.renderRGBAf(previewImage, using: previewEngine)
                let exportPixels = Self.renderRGBAf(exportImage, using: exportEngine)
                let diff = Self.maxChannelDiff(previewPixels, exportPixels)
                #expect(
                    diff <= Self.maxAllowedChannelDiff,
                    "Text backing=\(backing.rawValue) anim=\(anim.rawValue) at t=\(t) preview/export diff \(diff) exceeded 2/255"
                )
            }
        }
    }

    // MARK: - 5. Schema Round-Trips (PortableEditRecipe v10, AutomationWorkflow v19, LibrarySnapshot.Edit)

    @Test func portableEditRecipeV10RoundTripsVideoVsStillAndAutoDowngradesWhenV10Absent() throws {
        var richGrade = Grade()
        richGrade.picture.exposure = 0.35
        richGrade.clipMotion = ClipMotion.makePreset(.kenBurnsIn, duration: 5.0)
        let fxSpan = VideoFXSpan(
            kind: .lightLeak,
            intensity: 0.72,
            rate: 1.4,
            seed: 12,
            startTime: 0.5,
            endTime: 2.5,
            fadeIn: 0.2,
            fadeOut: 0.3
        )
        richGrade.videoFX = [fxSpan]
        var overlay = TextOverlay(kind: .text)
        overlay.content = "Lower Third"
        overlay.backingStyle = .lowerThirdBar
        overlay.backingColor = "#10141C"
        overlay.backingOpacity = 0.8
        overlay.accentColor = "#F59E0B"
        overlay.enterAnimation = .slideUp
        overlay.exitAnimation = .fade
        richGrade.textOverlays = [overlay]

        let allGroups: Set<RecipeGroup> = [.styles, .picture, .text]
        let recipe = try PortableEditRecipe(name: "Video FX Recipe", grade: richGrade, groups: allGroups)
        #expect(recipe.version == PortableEditRecipe.currentVersion)
        #expect(recipe.version == 10)

        let data = try JSONEncoder().encode(recipe)
        let decoded = try JSONDecoder().decode(PortableEditRecipe.self, from: data)
        #expect(decoded.version == 10)

        let prepared = try decoded.prepared(groups: allGroups, availableStyles: [:])
        let appliedVideo = prepared.applying(to: Grade(), isVideo: true)
        #expect(appliedVideo.clipMotion == richGrade.clipMotion)
        #expect(appliedVideo.videoFX == richGrade.videoFX)
        #expect(appliedVideo.textOverlays.count == 1)
        #expect(appliedVideo.textOverlays[0].backingStyle == .lowerThirdBar)
        #expect(appliedVideo.textOverlays[0].enterAnimation == .slideUp)
        #expect(appliedVideo.textOverlays[0].exitAnimation == .fade)

        let appliedStill = prepared.applying(to: Grade(), isVideo: false)
        #expect(appliedStill.clipMotion.isNeutral)
        #expect(appliedStill.videoFX.isEmpty)
        #expect(appliedStill.picture.exposure == 0.35)
        #expect(appliedStill.textOverlays.count == 1)

        // When no v10 features are present, PortableEditRecipe auto-downgrades to <= v9.
        var basicGrade = Grade()
        basicGrade.picture.exposure = 0.25
        let basicRecipe = try PortableEditRecipe(name: "Basic Exposure", grade: basicGrade, groups: [.picture])
        #expect(basicRecipe.version <= 9)
    }

    @Test func automationWorkflowV19RoundTripsTransitionsMotionFXAnimatedTextAndRejectsV18Mislabel() throws {
        var before = Grade()
        var baseTimeline = TimelineEdits()
        _ = baseTimeline.split(at: 2.0, sourceDuration: 5.0)
        before.timeline = baseTimeline

        var after = before
        let incomingID = try #require(after.timeline.segments(sourceDuration: 5.0).dropFirst().first?.sectionID)
        let transition = TimelineTransition(
            incomingSectionID: incomingID,
            kind: .filmBurn,
            duration: 0.5,
            direction: .left,
            feather: 0.2,
            audioCrossfadeDuration: 0.4,
            audioSplitOffset: -0.35
        )
        after.timeline.setTransition(transition)
        after.clipMotion = ClipMotion.makePreset(.punchIn, duration: 5.0, playhead: 1.2)
        after.videoFX = [
            VideoFXSpan(kind: .prismSplit, intensity: 0.65, rate: 1.2, seed: 5, startTime: 0.5, endTime: 3.0)
        ]
        var title = TextOverlay(kind: .text)
        title.content = "Chapter 1"
        title.start = 0.2
        title.end = 2.5
        title.backingStyle = .pill
        title.enterAnimation = .pop
        title.exitAnimation = .blurReveal
        after.textOverlays = [title]

        let step = try #require(
            try AutomationStep.capture(before: before, after: after, title: "Apply Video FX & Transition")
        )
        let workflow = AutomationWorkflow(name: "Video FX Workflow", steps: [step])
        #expect(workflow.version == AutomationWorkflow.currentVersion)
        #expect(workflow.version == 19)
        try workflow.validate()

        let encoded = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        #expect(decoded.version == 19)
        try decoded.validate()

        let prepared = try decoded.prepared(availableStyles: [:])
        let replayed = try prepared.apply(to: before, isVideo: true, sourceDuration: 5.0)
        #expect(replayed.timeline.hasTransitions)
        let replayedTransition = try #require(replayed.timeline.transition(forIncomingSectionID: incomingID))
        #expect(replayedTransition.kind == .filmBurn)
        #expect(abs(replayedTransition.duration - 0.5) < 1e-6)
        #expect(abs(replayedTransition.audioSplitOffset - (-0.35)) < 1e-6)
        #expect(replayed.clipMotion == after.clipMotion)
        #expect(replayed.videoFX == after.videoFX)
        #expect(replayed.textOverlays.count == 1)
        #expect(replayed.textOverlays[0].backingStyle == .pill)
        #expect(replayed.textOverlays[0].enterAnimation == .pop)
        #expect(replayed.textOverlays[0].exitAnimation == .blurReveal)

        // Mislabelled as version 18 must be rejected by decode or validate.
        var jsonObject = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        jsonObject["version"] = 18
        let mislabelledData = try JSONSerialization.data(withJSONObject: jsonObject)
        var rejected = false
        do {
            let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self, from: mislabelledData)
            try mislabelled.validate()
        } catch {
            rejected = true
        }
        #expect(rejected, "AutomationWorkflow using v19 features must be rejected when mislabelled as version 18")
    }

    @Test func librarySnapshotEditRoundTripsClipMotionVideoFXTransitionsAndAnimatedText() throws {
        var timeline = TimelineEdits()
        _ = timeline.split(at: 1.5, sourceDuration: 4.0)
        let incomingID = try #require(timeline.segments(sourceDuration: 4.0).dropFirst().first?.sectionID)
        timeline.setTransition(TimelineTransition(
            incomingSectionID: incomingID,
            kind: .wipe,
            duration: 0.4,
            direction: .up,
            feather: 0.3,
            audioCrossfadeDuration: 0.25,
            audioSplitOffset: 0.2
        ))
        let motion = ClipMotion.makePreset(.driftRight, duration: 4.0)
        let spans = [
            VideoFXSpan(kind: .vhsRetro, intensity: 0.55, rate: 1.1, seed: 42, startTime: 0.0, endTime: 2.0),
            VideoFXSpan(kind: .glowPulse, intensity: 0.7, rate: 2.0, seed: 9, startTime: 2.0, endTime: 4.0),
        ]
        var overlay = TextOverlay(kind: .text)
        overlay.content = "Styled"
        overlay.backingStyle = .frosted
        overlay.backingColor = "#223344"
        overlay.strokeColor = "#FFFFFF"
        overlay.strokeWidth = 2.0
        overlay.shadowOpacity = 0.6
        overlay.enterAnimation = .typewriter
        overlay.exitAnimation = .slideDown

        let edit = LibrarySnapshot.Edit(
            textOverlays: [overlay],
            timeline: timeline,
            clipMotion: motion,
            videoFX: spans
        )
        let data = try JSONEncoder().encode(edit)
        let decoded = try JSONDecoder().decode(LibrarySnapshot.Edit.self, from: data)
        #expect(decoded == edit)
        #expect(decoded.clipMotion == motion)
        #expect(decoded.videoFX == spans)
        #expect(decoded.timeline?.transition(forIncomingSectionID: incomingID)?.kind == .wipe)
        #expect(decoded.textOverlays?.first?.backingStyle == .frosted)
        #expect(decoded.textOverlays?.first?.enterAnimation == .typewriter)
    }
}
