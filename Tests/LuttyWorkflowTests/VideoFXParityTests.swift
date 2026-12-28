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
    private static let plan = ViewerParityFixtures.plan(width: width, height: height, normalizedCrop: CropGeometry.full)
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

    @Test func coversFollowSourceFramesAcrossCutsAndAutomation() throws {
        let engine = GradeEngine()
        let image = Self.makeSyntheticFrame()
        let point = VideoCover.Point(seconds: 1, x: 0, y: 0, width: 0.5, height: 0.5)
        let solid = VideoCover(id: "notice", start: 1, end: 1.5, style: .solid, enabled: true, points: [point])
        let blur = VideoCover(id: "chat", start: 1.25, end: 1.75, style: .blur, enabled: true, points: [point])
        var edited = Grade()
        edited.timeline.covers = [solid, blur]
        let step = try #require(try AutomationStep.capture(before: Grade(), after: edited, title: "Remove Regions"))
        let recipe = try AutomationWorkflow(name: "Covers", steps: [step]).prepared(availableStyles: [:])
        var target = Grade()
        var disabled = solid
        disabled.id = "bypassed"
        disabled.enabled = false
        disabled.end = 2
        target.timeline.covers = [disabled]
        var grade = try recipe.apply(to: target, isVideo: true, sourceDuration: 2)
        #expect(grade.timeline.covers == [disabled, solid, blur])
        _ = grade.timeline.split(at: 0.5, sourceDuration: 2)
        let first = try #require(grade.timeline.segments(sourceDuration: 2).first)
        try #require(grade.timeline.delete(segmentID: first.id, sourceDuration: 2) == true)
        let original = Self.renderRGBAf(engine.render(image, with: Grade()), using: engine)
        for tick in [23, 24, 30, 35, 36, 41, 42] {
            let time = Double(tick) / 24 - 0.5
            let seconds = try #require(grade.timeline.sourceTime(at: time, sourceDuration: 2))
            let sample = CMTime(seconds: seconds, preferredTimescale: 24)
            let preview = engine.render(image, with: grade, at: time, sourceTime: sample)
            let export = ProductionExport.render(image, plan: Self.plan, grade: grade, engine: engine,
                                                 opaque: true, time: time, sourceTime: sample)
            let pixels = Self.renderRGBAf(preview, using: engine)
            #expect(Self.maxChannelDiff(pixels, Self.renderRGBAf(export, using: engine)) <= Self.maxAllowedChannelDiff)
            // CIContext writes the top scanline first in this bitmap.
            let inside = (8 * Self.width + 8) * 4
            let outside = (28 * Self.width + 8) * 4
            #expect(abs(pixels[outside] - original[outside]) < 0.001)
            if (24..<36).contains(tick) {
                #expect(pixels[inside] < 0.01)
            } else if (36..<42).contains(tick) {
                #expect(pixels[inside] > 0.1)
                #expect(Self.maxChannelDiff(pixels, original) > 0.02)
            } else {
                #expect(Self.maxChannelDiff(pixels, original) < 0.001)
            }
        }
    }

    // MARK: - 1. Transition Preview == Export Parity (All 9 Kinds)

    @Test func allNineTransitionsMatchBetweenPreviewAndExport() throws {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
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
                plan: Self.plan,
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

    @Test func clipMotionPresetsAndSubjectFollowMatchPreviewAndExportWithZeroBlackEdges() throws {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
        let source = Self.makeSyntheticFrame(variant: 0)
        let clipDuration = 4.0
        func previewPixels(_ motion: ClipMotion, at time: Double) -> [Float] {
            var grade = Grade()
            grade.clipMotion = motion
            return Self.renderRGBAf(previewEngine.render(source, with: grade, at: time, clipDuration: clipDuration),
                                    using: previewEngine)
        }

        // Someone walking from the left of the picture to the right, tracked 20 times a second.
        let walk = ObjectTrackRef(name: "Runner", label: "Person", keyframes: (0...80).map { index in
            let time = Double(index) * 0.05
            return ObjectKeyframe(sourceTime: time, seed: .detectedBox,
                                  bounds: ObjectBox(x: 0.15 + 0.125 * time, y: 0.30, width: 0.20, height: 0.35))
        })
        let follow = SubjectFollowSolver.solve(track: walk)
        #expect(follow.panX.keyframes.count < 40, "The path is thinned out, so it can be edited")
        // The picture moves right for a subject on the left, and left for one on the right, so each comes closer to the middle.
        #expect(follow.sample(at: 0).panX > 0.05)
        #expect(follow.sample(at: 4).panX < -0.05)
        for (time, subject) in [(0.0, 0.25), (4.0, 0.75)] {
            let stack = FrameTransformStack(sourceExtent: Self.bounds, cropBounds: Self.bounds, clipMotion: follow.sample(at: time))
            let shown = stack.sourceToOutput(CGPoint(x: subject * Double(Self.width), y: Double(Self.height) / 2))
            #expect(abs(shown.x / Double(Self.width) - 0.5) < 0.24, "Subject at \(subject) shown at \(shown)")
        }

        var turned = ClipMotion()
        turned.rotationDegrees.setKeyframe(at: 0, value: 12, easing: .linear)
        turned.panX.setKeyframe(at: 0, value: 0.08, easing: .linear)
        turned.panY.setKeyframe(at: 0, value: -0.05, easing: .linear)

        let cases: [(name: String, motion: ClipMotion, times: [Double])] = [
            ("kenBurnsIn", ClipMotion.makePreset(.kenBurnsIn, duration: clipDuration), [0.0, 1.5, 3.2, 4.0]),
            ("punchIn", ClipMotion.makePreset(.punchIn, duration: clipDuration, playhead: 1.0), [0.5, 1.07, 1.5, 3.0]),
            ("followSubject", follow, [0.0, 1.2, 2.4, 3.8]),
            ("turned and moved", turned, [1.0]),
        ]

        for testCase in cases {
            var grade = Grade()
            grade.clipMotion = testCase.motion
            #expect(grade.clipMotion.autoEdgeClamp)

            for t in testCase.times {
                let exportImage = ProductionExport.render(
                    source,
                    plan: Self.plan,
                    grade: grade,
                    engine: exportEngine,
                    opaque: true,
                    time: t,
                    clipDuration: clipDuration
                )
                let preview = previewPixels(testCase.motion, at: t)
                let diff = Self.maxChannelDiff(preview, Self.renderRGBAf(exportImage, using: exportEngine))
                #expect(
                    diff <= Self.maxAllowedChannelDiff,
                    "ClipMotion \(testCase.name) at t=\(t) preview/export diff \(diff) exceeded 2/255"
                )

                // Synthetic source has min channel >= 0.20 everywhere, so border luminance must never leak black.
                let minBorder = Self.minBorderChannel(preview)
                #expect(
                    minBorder > 0.15,
                    "ClipMotion \(testCase.name) at t=\(t) leaked dark edge pixel (min border luma \(minBorder))"
                )
            }
        }

        var faded = ClipMotion()
        faded.opacity.setKeyframe(at: 0, value: 0.5, easing: .linear)
        #expect(previewPixels(faded, at: 1)[1] < previewPixels(ClipMotion(), at: 1)[1] * 0.8)
    }

    // MARK: - 3. Creative Video FX Preview == Export Parity (All 9 Kinds, Inside & Outside Span)

    @Test func allNineVideoFXMatchPreviewAndExportInsideAndLeaveOutsideUnchanged() {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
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
                plan: Self.plan,
                grade: neutralGrade,
                engine: exportEngine,
                opaque: true,
                time: 0.5,
                clipDuration: clipDuration
            ),
            using: exportEngine
        )

        var cases: [(name: String, grade: Grade)] = VideoFXKind.allCases.map { kind in
            var grade = Grade()
            grade.videoFX = [VideoFXSpan(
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
            )]
            return (kind.rawValue, grade)
        }
        // A style that is on for part of the clip keeps to its span in the same way.
        var brighter = PictureAdjustments()
        brighter.exposure = 1.2
        var styled = Grade()
        styled.styleLayers = [StyleLayerDecision(name: "Brighten", strength: 0.9, adjustments: brighter, startTime: 1.0,
                                                 endTime: 3.0, fadeIn: 0.25, fadeOut: 0.25, blendMode: .screen)]
        cases.append(("timed style", styled))

        for (name, grade) in cases {

            // Inside active span [1.0, 3.0): preview == export within 2/255 and visibly alters pixels.
            let insideTime = 1.65
            let previewInside = Self.renderRGBAf(
                previewEngine.render(source, with: grade, at: insideTime, clipDuration: clipDuration),
                using: previewEngine
            )
            let exportInside = Self.renderRGBAf(
                ProductionExport.render(
                    source,
                    plan: Self.plan,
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
                "\(name) inside span preview/export diff \(insideDiff) exceeded 2/255"
            )
            #expect(
                Self.maxChannelDiff(neutralPreviewPixels, previewInside) > 0.01,
                "\(name) should visibly affect pixels inside [1.0, 3.0)"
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
                        plan: Self.plan,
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
                    "\(name) altered preview pixels outside active span at t=\(outsideTime)"
                )
                #expect(
                    Self.maxChannelDiff(exportOutside, neutralExportPixels) <= 1e-5,
                    "\(name) altered export pixels outside active span at t=\(outsideTime)"
                )
            }
        }

        // Fades and keyframes set how strong an effect is at each moment.
        var leak = VideoFXSpan(kind: .lightLeak, intensity: 0.8, startTime: 1.0, endTime: 3.0, fadeIn: 0.5, fadeOut: 0.5)
        for (time, expected) in [(1.0, 0.0), (1.25, 0.4), (2.0, 0.8), (2.75, 0.4), (3.0, 0.0)] {
            #expect(abs(leak.effectiveIntensity(at: time) - expected) < 1e-6, "Intensity at \(time)")
        }
        leak = VideoFXSpan(kind: .glowPulse, intensity: 0.2)
        leak.intensityTrack.setKeyframe(at: 0, value: 0.1, easing: .linear)
        leak.intensityTrack.setKeyframe(at: 2, value: 0.9, easing: .linear)
        #expect(abs(leak.effectiveIntensity(at: 1) - 0.5) < 1e-6)
    }

    // MARK: - 4. Animated Text Backing & Animation Preview == Export Parity

    @Test func animatedTextBackingsAndAnimationsMatchPreviewAndExport() {
        let previewEngine = GradeEngine()
        let exportEngine = GradeEngine()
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
                    plan: Self.plan,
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
                if t == 1.75 {
                    var plain = grade
                    plain.textOverlays[0].backingStyle = .none
                    let unbacked = previewEngine.render(source, with: plain, at: t, clipDuration: clipDuration)
                    #expect(Self.maxChannelDiff(previewPixels, Self.renderRGBAf(unbacked, using: previewEngine)) > 0.05,
                            "The \(backing.rawValue) behind the title is not drawn")
                }
            }
        }
    }

    enum RecordedEdit: CaseIterable {
        case videoEffects, spots, timedSpots, smartMask, stabilisation, frameEffects, adjustmentsMovedToABrush

        var refusesPhotos: Bool {
            switch self {
            case .videoEffects, .timedSpots, .stabilisation, .frameEffects: true
            case .spots, .smartMask, .adjustmentsMovedToABrush: false
            }
        }
    }

    @Test(arguments: RecordedEdit.allCases)
    func aRecordedEditReplaysFromItsFile(edit: RecordedEdit) async throws {
        var before = Grade()
        var target: Grade?
        var after: Grade
        let clone = try RetouchSpot(mode: .clone, center: CGPoint(x: 0.35, y: 0.5), radius: 0.05, sourceOffset: CGPoint(x: 0.35, y: 0))
        switch edit {
        case .videoEffects:
            _ = before.timeline.split(at: 2.0, sourceDuration: 5.0)
            after = before
            let incomingID = try #require(after.timeline.segments(sourceDuration: 5.0).dropFirst().first?.sectionID)
            after.timeline.setTransition(TimelineTransition(
                incomingSectionID: incomingID, kind: .filmBurn, duration: 0.5, direction: .left, feather: 0.2,
                audioCrossfadeDuration: 0.4, audioSplitOffset: -0.35
            ))
            after.clipMotion = ClipMotion.makePreset(.punchIn, duration: 5.0, playhead: 1.2)
            after.videoFX = [VideoFXSpan(kind: .prismSplit, intensity: 0.65, rate: 1.2, seed: 5, startTime: 0.5, endTime: 3.0)]
            var title = TextOverlay(kind: .text)
            title.content = "Chapter 1"
            title.start = 0.2
            title.end = 2.5
            title.backingStyle = .pill
            title.enterAnimation = .pop
            title.exitAnimation = .blurReveal
            after.textOverlays = [title]
        case .spots:
            after = before
            after.retouch = [clone]
        case .timedSpots:
            after = before
            after.retouch = [try RetouchSpot(mode: .heal, center: CGPoint(x: 0.4, y: 0.5), radius: 0.04,
                                             sourceOffset: CGPoint(x: 0.2, y: 0), start: 0.25, end: 1.5)]
        case .smartMask:
            before.styleLayers = [StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.8)]
            after = before
            SmartMaskEditing.apply(SmartMaskConfig(kind: .person, instances: [1], sourceTime: 2.5,
                                                   refinement: SmartMaskRefinement(invert: true, feather: 0.2, expand: 0.1)),
                                   to: &after.styleLayers[0])
        case .stabilisation:
            after = before
            after.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.8, maxZoom: 1.25)
        case .frameEffects:
            after = before
            after.picture.temporalNoiseReduction = true
            after.picture.motionBlur = 0.5
        case .adjustmentsMovedToABrush:
            before.look = Cube(stock: .warm)
            before.strength = 0.75
            before.picture.exposure = 0.45
            before.picture.rgb.shadows.red = 0.35
            after = try AdjustmentBrushTransfer.move([.exposure, .rgb], in: before, fillMask: true, layerName: "Moved Brush").grade
            var other = Grade()
            other.look = Cube(stock: .cool)
            other.picture.exposure = 0.8
            other.picture.saturation = 0.15
            target = other
        }

        let step = try #require(try AutomationStep.capture(before: before, after: after, title: "Recorded"))
        let encoded = try JSONEncoder().encode(AutomationWorkflow(name: "Recorded", steps: [step]))
        let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try workflow.validate()
        #expect(workflow.steps == [step])
        #expect(workflow.requiresVideo == edit.refusesPhotos)
        let prepared = try workflow.prepared(availableStyles: [:])
        let replayed = try prepared.apply(to: target ?? before, isVideo: true, sourceDuration: 5.0)
        if edit.refusesPhotos {
            #expect(throws: LuttyError.self) { try prepared.apply(to: target ?? before, isVideo: false) }
        }

        switch edit {
        case .videoEffects:
            let transition = try #require(after.timeline.segments(sourceDuration: 5.0).dropFirst().first.flatMap {
                replayed.timeline.transition(forIncomingSectionID: $0.sectionID)
            })
            #expect(transition.kind == .filmBurn)
            #expect(abs(transition.duration - 0.5) < 1e-6)
            #expect(abs(transition.audioSplitOffset + 0.35) < 1e-6)
            #expect(replayed.clipMotion == after.clipMotion)
            #expect(replayed.videoFX == after.videoFX)
            #expect(replayed.textOverlays.count == 1)
            #expect(replayed.textOverlays.first?.backingStyle == .pill)
            #expect(replayed.textOverlays.first?.enterAnimation == .pop)
            #expect(replayed.textOverlays.first?.exitAnimation == .blurReveal)
        case .spots:
            #expect(replayed.retouch == after.retouch)
            #expect(try prepared.apply(to: after, isVideo: false).retouch == after.retouch, "Replaying twice adds nothing")
            // The file already has a spot of its own in that place.
            var taken = before
            taken.retouch = [try RetouchSpot(mode: .clone, center: clone.center, radius: clone.radius, sourceOffset: clone.sourceOffset)]
            #expect(throws: LuttyError.self) { try prepared.apply(to: taken, isVideo: false) }
        case .timedSpots:
            #expect(replayed.retouch == after.retouch)
            // Only a photo is opened to check that the spot's source is inside it.
            let clip = try await prepared.apply(to: before, source: URL(fileURLWithPath: "/videos/missing.mov"), shotMatchCache: nil)
            #expect(clip.retouch == after.retouch)
        case .smartMask:
            // Which person it was, and when, belongs to the first file.
            let mask = try #require(replayed.styleLayers.first?.smartMask)
            #expect(replayed.styleLayers.first?.mask == .smart)
            #expect(mask.kind == .person)
            #expect(mask.instances == nil)
            #expect(mask.sourceTime == nil)
            #expect(mask.refinement == after.styleLayers[0].smartMask?.refinement)
            var broken = after
            SmartMaskEditing.apply(SmartMaskConfig(kind: .subject, refinement: SmartMaskRefinement(feather: 2)), to: &broken.styleLayers[0])
            #expect(throws: LuttyError.self) { try AutomationStep.capture(before: before, after: broken, title: "Too soft") }
        case .stabilisation:
            #expect(replayed.stabilisation == after.stabilisation)
            #expect(replayed.stabilisationSolution == nil)
        case .frameEffects:
            #expect(replayed.picture.temporalNoiseReduction)
            #expect(replayed.picture.motionBlur == 0.5)
            let off = try #require(try AutomationStep.capture(before: after, after: before, title: "Off"))
            let restored = try AutomationWorkflow(name: "Off", steps: [off]).prepared(availableStyles: [:]).apply(to: after, isVideo: true)
            #expect(!restored.picture.temporalNoiseReduction)
            #expect(restored.picture.motionBlur == 0)
        case .adjustmentsMovedToABrush:
            #expect(replayed.look == nil)
            #expect(replayed.picture.exposure == 0 && replayed.picture.rgb.isIdentity)
            #expect(replayed.picture.saturation == 0.15, "Adjustments that were not moved stay as they are")
            #expect(replayed.styleLayers.map(\.id) == after.styleLayers.map(\.id))
            #expect(replayed.styleLayers.first?.adjustments?.exposure == 0.45)
            #expect(replayed.styleLayers.last?.styleKey == StockLook.warm.rawValue)
            #expect(replayed.styleLayers.last?.strength == 0.75)
        }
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

        var person = StyleLayerDecision(name: "Portrait", styleKey: StockLook.warm.rawValue, strength: 0.9)
        SmartMaskEditing.apply(SmartMaskConfig(
            kind: .person, instances: [1, 2], sourceTime: 1.25,
            refinement: SmartMaskRefinement(invert: true, feather: 0.25, expand: -0.1)
        ), to: &person)
        var clicked = StyleLayerDecision(name: "Clicked", styleKey: StockLook.warm.rawValue, strength: 0.8, startTime: 0.5,
                                         endTime: 2.5, fadeIn: 0.2, fadeOut: 0.3, blendMode: .screen)
        SmartMaskEditing.apply(SmartMaskConfig(
            kind: .click,
            refinement: SmartMaskRefinement(invert: false, feather: 0.1, expand: 0.05, fineEdges: true),
            prompts: [
                SmartMaskPrompt(kind: .point(x: 0.5, y: 0.4, positive: true)),
                SmartMaskPrompt(kind: .box(x: 0.2, y: 0.2, width: 0.5, height: 0.5)),
            ],
            trackedSegments: [UUID()],
            modelVersion: "2.1-apple-883f578"
        ), to: &clicked)

        let stroke = try RetouchStroke(tool: .burn, points: [RetouchPoint(x: 0.3, y: 0.5)], radius: 0.04, strength: 0.5,
                                       start: 0.5, end: 1.5)

        let edit = LibrarySnapshot.Edit(
            retouchOperations: [.stroke(stroke)],
            styleLayers: [person, clicked],
            textOverlays: [overlay],
            timeline: timeline,
            stabilisation: StabilisationSettings(enabled: true, mode: .tripod, strength: 0.8, maxZoom: 1.25),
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
        #expect(decoded.styleLayers?.first?.smartMask?.instances == [1, 2])
        #expect(decoded.styleLayers?.last?.smartMask?.prompts.count == 2)
    }

    /// Recipes carry edits to other files. Edits tied to a moment only make sense on a video.
    @Test func aRecipeReplacesOnlyItsOwnEditsAndLeavesTimedOnesOffPhotos() throws {
        func spot(_ x: Double, timed: Bool = false) throws -> RetouchSpot {
            try RetouchSpot(mode: .clone, center: CGPoint(x: x, y: 0.4), radius: 0.03, sourceOffset: CGPoint(x: 0.15, y: 0),
                            start: timed ? 0.5 : nil, end: timed ? 1.5 : nil)
        }
        func stroke(_ x: Double, timed: Bool = false) throws -> RetouchOperation {
            .stroke(try RetouchStroke(tool: .burn, points: [RetouchPoint(x: x, y: 0.5)], radius: 0.04, strength: 0.5,
                                      start: timed ? 0.5 : nil, end: timed ? 1.5 : nil))
        }
        func apply(_ source: Grade, _ groups: Set<RecipeGroup>, to target: Grade, isVideo: Bool) throws -> Grade {
            let recipe = try PortableEditRecipe(name: "Shared", grade: source, groups: groups)
            let read = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(recipe))
            return try read.prepared(groups: groups, availableStyles: [:]).applying(to: target, isVideo: isVideo)
        }

        var source = Grade()
        source.picture.exposure = 0.35
        source.clipMotion = ClipMotion.makePreset(.kenBurnsIn, duration: 5)
        source.videoFX = [VideoFXSpan(kind: .lightLeak, intensity: 0.72, rate: 1.4, seed: 12, startTime: 0.5, endTime: 2.5,
                                      fadeIn: 0.2, fadeOut: 0.3)]
        source.stabilisation = StabilisationSettings(enabled: true, mode: .smooth, strength: 0.8, maxZoom: 1.25)
        var title = TextOverlay(kind: .text)
        title.content = "Lower Third"
        title.backingStyle = .lowerThirdBar
        title.enterAnimation = .slideUp
        title.exitAnimation = .fade
        source.textOverlays = [title]
        source.retouch = [try spot(0.2), try spot(0.3, timed: true)]
        source.retouchOperations = [try stroke(0.2), try stroke(0.3, timed: true)]

        let everything: Set<RecipeGroup> = [.styles, .picture, .text, .retouch]
        let video = try apply(source, everything, to: Grade(), isVideo: true)
        #expect(video.clipMotion == source.clipMotion)
        #expect(video.videoFX == source.videoFX)
        #expect(video.stabilisation == source.stabilisation)
        #expect(video.retouch == source.retouch)
        #expect(video.retouchOperations == source.retouchOperations)
        #expect(video.textOverlays.first?.backingStyle == .lowerThirdBar)
        #expect(video.textOverlays.first?.enterAnimation == .slideUp)
        #expect(video.textOverlays.first?.exitAnimation == .fade)

        let photo = try apply(source, everything, to: Grade(), isVideo: false)
        #expect(photo.clipMotion.isNeutral)
        #expect(photo.videoFX.isEmpty)
        #expect(photo.stabilisation == StabilisationSettings())
        #expect(photo.retouch == [source.retouch[0]])
        #expect(photo.retouchOperations == [source.retouchOperations[0]])
        #expect(photo.picture.exposure == 0.35)
        #expect(photo.textOverlays.count == 1)

        // Spots and brush strokes are one group: either kind in the recipe replaces both kinds in the file.
        var target = Grade()
        target.retouch = [try spot(0.6)]
        target.retouchOperations = [try stroke(0.6)]
        var strokesOnly = Grade()
        strokesOnly.retouchOperations = [try stroke(0.2)]
        var spotsOnly = Grade()
        spotsOnly.retouch = [try spot(0.2)]
        for from in [strokesOnly, spotsOnly] {
            for isVideo in [false, true] {
                let applied = try apply(from, [.retouch], to: target, isVideo: isVideo)
                #expect(applied.retouch == from.retouch)
                #expect(applied.retouchOperations == from.retouchOperations)
            }
        }
        // A recipe without the retouching leaves the file's own spots alone.
        let pictureOnly = try apply(source, [.picture], to: target, isVideo: false)
        #expect(pictureOnly.retouch == target.retouch)
        #expect(pictureOnly.picture == source.picture)
    }
}
