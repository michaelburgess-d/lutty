import CoreImage
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceTests {
    private static let still = URL(fileURLWithPath: "/photo.jpg")
    private static let clip = URL(fileURLWithPath: "/clip.mov")
    private static let crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

    private static func sampleEstimate(method: StyleAutoMethod = .standard) -> StyleAutoEstimate {
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.35
        adjustments.contrast = 0.12
        adjustments.shadows = 0.18
        adjustments.warmth = -0.14
        adjustments.tint = 0.05
        adjustments.vibrance = 0.16
        var measurement = StyleAutoEstimate.Measurement()
        measurement.sampleCount = 4096
        measurement.darkest = 0.12
        measurement.shadows = 0.22
        measurement.midtones = 0.44
        measurement.brightest = 0.72
        measurement.clipped = 0.01
        return StyleAutoEstimate(
            method: method,
            controls: method.controls,
            adjustments: adjustments,
            notes: [],
            measurement: measurement
        )
    }

    private static func level(_ grade: Grade) -> FrameAdvice {
        var geometry = grade.geometry
        geometry.straighten = -1.8
        let suggestion = FrameSuggestion(geometry: geometry, rectangle: crop, reason: "Levelled 1.8°", steps: [.level])
        return FrameAdvice(suggestion: suggestion, summary: suggestion.reason, sourceSize: CGSize(width: 64, height: 36))
    }

    private static func analyzers() -> Enhance.Analyzers {
        Enhance.Analyzers(
            estimateStyleControls: { _, _, method in sampleEstimate(method: method) },
            frameAdvice: { _, grade, _ in level(grade) },
            measureLoudness: { _, _, _ in .measured(-25) },
            hasAudioTrack: { _, _ in true }
        )
    }

    private static let unused = Enhance.Analyzers(
        estimateStyleControls: { _, _, method in
            Issue.record("Style control analysis should have been skipped")
            return StyleAutoEstimate(method: method, controls: method.controls, adjustments: PictureAdjustments(),
                                     notes: [], measurement: .init())
        },
        frameAdvice: { _, _, _ in
            Issue.record("Horizon level analysis should have been skipped")
            return FrameAdvice(suggestion: nil, summary: "")
        },
        measureLoudness: { _, _, _ in
            Issue.record("Audio loudness analysis should have been skipped")
            return .noAudio
        },
        hasAudioTrack: { _, _ in
            Issue.record("Audio track probe should have been skipped")
            return false
        }
    )

    @Test func verticalPerspectiveRequiresAgreementAndPreservesFraming() async throws {
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 160)
        func facade(left: CGFloat, right: CGFloat) -> CIImage {
            CIImage(color: .white).cropped(to: bounds)
                .applyingFilter("CIPerspectiveTransform", parameters: [
                    "inputBottomLeft": CIVector(x: 40, y: 0), "inputBottomRight": CIVector(x: 200, y: 0),
                    "inputTopLeft": CIVector(x: 40 + left, y: 160), "inputTopRight": CIVector(x: 200 + right, y: 160),
                ])
                .composited(over: CIImage(color: .black).cropped(to: bounds)).cropped(to: bounds)
        }
        for (left, right) in [(0, 0), (8, 8), (0, -8), (8, -2)] {
            let result = try engine.enhancePerspective(in: facade(left: CGFloat(left), right: CGFloat(right)),
                                                       focalLength35: nil)
            #expect(result == nil)
        }
        let suggestion = try engine.enhancePerspective(in: facade(left: 8, right: -8), focalLength35: 35)
        let geometry = try #require(suggestion)
        let framing = PictureFraming(source: bounds, geometry: geometry)
        let bottom = framing.normalizedPoint(forSource: CGPoint(x: 40.0 / 240, y: 0))
        let top = framing.normalizedPoint(forSource: CGPoint(x: 48.0 / 240, y: 1))
        #expect(abs(top.x - bottom.x) < 0.005)
        var analyzers = Self.analyzers()
        analyzers.perspective = { _, _ in geometry }
        let options = Enhance.Options(steps: [.perspective])
        let result = try await Enhance.run(Grade(), source: Self.still, options: options, analyzers: analyzers)
        #expect(result.after.geometry == geometry)
        #expect(result.after.cropRectangle == nil)
        var current = result.after
        current.picture.exposure = 0.25
        let restored = try #require(result.reverting(.perspective, in: current))
        #expect(restored.geometry == PictureGeometry() && restored.picture.exposure == 0.25)
        current.geometry.vertical += 1
        #expect(result.reverting(.perspective, in: current) == nil)
        var cropped = Grade()
        cropped.crop = .square
        #expect(result.applying(to: cropped).outcomes.isEmpty)
        let step = try AutomationStep.enhanceStep(steps: [.perspective])
        let replay = try AutomationWorkflow(name: "Verticals", steps: [step])
            .prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        let fresh = try await replay.apply(to: Grade(), source: Self.still)
        let kept = try await replay.apply(to: cropped, source: Self.still)
        #expect(fresh.geometry == geometry && kept.geometry == cropped.geometry)
    }

    @Test func rawNoiseAndExposureRemainIndependent() async throws {
        let ramp = (0..<256).map { 60 + $0 % 16 }
        #expect(GradeEngine.enhanceNoiseSigma(ramp) == 0)
        let edge = (0..<256).map { $0 % 16 < 8 ? 20 : 180 }
        #expect(GradeEngine.enhanceNoiseSigma(edge) == nil)
        var seed: UInt32 = 42
        let noisy = ramp.map { value in
            seed = seed &* 1664525 &+ 1013904223
            return value + Int(seed >> 28) - 8
        }
        let sigma = try #require(GradeEngine.enhanceNoiseSigma(noisy))
        #expect(sigma >= 3)

        let raw = URL(fileURLWithPath: "/window.ARW")
        var analyzers = Self.analyzers()
        analyzers.estimateStyleControls = { _, _, method in
            let base = Self.sampleEstimate(method: method)
            var light = base.measurement
            light.brightest = 0.95
            light.median = 0.15
            let estimate = StyleAutoEstimate(method: method, controls: base.controls, adjustments: base.adjustments,
                                             notes: [], measurement: light)
            #expect(estimate.enhancingBacklitFace(median: 0.15) == estimate)
            #expect(estimate.enhancingBacklitFace(median: 0) == estimate)
            return estimate
        }
        analyzers.faceMedian = { _, _ in 0.015 }
        analyzers.photoNoiseReduction = { _, _ in 0.24 }
        analyzers.rawExposureCheck = { _, grade in
            #expect(grade.picture.noiseReduction == 0.24)
            #expect(grade.picture.shadows > 0.18 && grade.picture.exposure == 0.35)
            var check = ExposureCheck()
            check.side = .bright
            check.lostBeforeEdit = true
            check.brightArea = 0.12
            check.noFixReason = "The sliders can’t bring it back."
            return check
        }
        let result = try await Enhance.run(Grade(), source: raw, options: .init(steps: [.tone, .denoise, .clarity]),
                                           analyzers: analyzers)
        let tone = try #require(result.outcomes.first { $0.step == .tone })
        #expect(tone.summary.contains("12%"))
        #expect(tone.summary.contains("can’t bring it back"))
        var manual = try #require(result.reverting(.denoise, in: result.after))
        #expect(manual.picture.noiseReduction == 0)
        #expect(manual.picture.shadows > 0.18 && manual.picture.sharpness > 0)
        manual.picture.noiseReduction = 0.6
        #expect(result.reverting(.denoise, in: manual) == nil)
        #expect(result.applying(to: manual).grade.picture.noiseReduction == 0.6)
        let rerun = try await Enhance.run(manual, source: raw, options: .init(steps: [.denoise]), analyzers: analyzers)
        #expect(rerun.after.picture.noiseReduction == 0.6)
    }

    @Test func measuredRAWHighlightFixTravelsWithReversibleTone() async throws {
        var analyzers = Self.analyzers()
        analyzers.rawExposureCheck = { _, _ in
            var check = ExposureCheck()
            check.side = .bright
            check.fix = .init(control: .highlights, value: -0.5)
            return check
        }
        let result = try await Enhance.run(Grade(), source: URL(fileURLWithPath: "/sky.ARW"),
                                           options: .init(steps: [.tone]), analyzers: analyzers)
        #expect(result.after.picture.highlights == -0.5)
        #expect(result.unbiasedPicture?.highlights == -0.5)
        #expect(result.applying(to: Grade()).grade.picture.highlights == -0.5)
        #expect(result.reverting(.tone, in: result.after)?.picture == Grade().picture)
    }

    @Test func combinesAllDisjointStepsInOrderWithSingleStyleEstimatePass() async throws {
        var grade = Grade()
        grade.crop = .custom
        grade.customCropRatio = 16.0 / 9
        grade.cropVariants = ["1:1": Self.crop]
        grade.geometry.flipHorizontal = true
        grade.picture.vignette = 0.25
        grade.audio.bassDB = 2
        try #require(grade.timeline.split(at: 1, sourceDuration: 3) != nil)
        let timeline = grade.timeline
        let styleCalls = OSAllocatedUnfairLock(initialState: 0)
        let analyzers = Enhance.Analyzers(
            estimateStyleControls: { source, _, method in
                styleCalls.withLock { $0 += 1 }
                #expect(source == Self.clip)
                #expect(method == .balanced)
                return Self.sampleEstimate(method: method)
            },
            frameAdvice: { source, input, mode in
                #expect(source == Self.clip)
                #expect(mode == .level)
                #expect(input.crop == .custom)
                return Self.level(input)
            },
            measureLoudness: { source, input, edits in
                #expect(source == Self.clip)
                #expect(input == timeline)
                #expect(edits.resolvedLoudnessTarget == .social)
                #expect(edits.normalizeLoudness)
                #expect(edits.bassDB == 2)
                return .measured(-24)
            },
            hasAudioTrack: { source, input in
                #expect(source == Self.clip)
                #expect(input == timeline)
                return true
            }
        )
        let options = Enhance.Options(
            steps: [.stabilise, .audio, .level, .tone, .clarity, .vibrance, .whiteBalance, .audioClean, .level],
            automaticLoudnessTarget: .social
        )
        let result = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: analyzers)

        // StyleControlsAuto must run ONCE across tone, whiteBalance, vibrance and clarity.
        #expect(styleCalls.withLock { $0 } == 1)
        #expect(result.outcomes.map(\.step) == EnhanceStep.offered(forVideo: true))
        #expect(result.outcomes.map(\.state) == Array(repeating: EnhanceOutcome.State.applied, count: EnhanceStep.offered(forVideo: true).count))
        #expect(result.outcomes.first(where: { $0.step == .level })?.frameMode == .level)

        // Verify every step's disjoint changed fields and preserved unrelated edits.
        #expect(result.after.picture.exposure == 0.35)
        #expect(result.after.picture.contrast == 0.12)
        #expect(result.after.picture.shadows == 0.18)
        #expect(result.after.picture.warmth == -0.14)
        #expect(result.after.picture.tint == 0.05)
        #expect(result.after.picture.vibrance == 0.16)
        #expect(result.after.picture.definition > 0 && result.after.picture.definition <= 0.22)
        #expect(result.after.picture.sharpness > 0 && result.after.picture.sharpness <= 0.16)
        #expect(result.after.picture.vignette == 0.25)
        #expect(result.after.geometry.straighten == -1.8)
        #expect(result.after.geometry.flipHorizontal)
        #expect(result.after.cropRectangle == Self.crop)
        #expect(result.after.crop == grade.crop)
        #expect(result.after.customCropRatio == grade.customCropRatio)
        #expect(result.after.cropVariants == grade.cropVariants)
        #expect(result.after.timeline == timeline)
        #expect(result.after.audio.normalizeLoudness)
        #expect(result.after.audio.noiseReduction == Enhance.defaultAudioCleanNoiseReduction)
        #expect(result.after.audio.highPassHz == AudioEdits.defaultHighPassHz)
        #expect(result.after.audio.bassDB == 2)
        #expect(result.after.stabilisation.enabled)
        #expect(result.after.stabilisation.mode == .smooth)
        #expect(result.after.stabilisation.strength == StabilisationSettings.defaultStrength)

        let captured = try AutomationStep.capture(before: grade, after: result.after, title: "Enhance")
        let step = try #require(captured)
        let workflow = AutomationWorkflow(name: "Enhance clip", steps: [step])
        let replayed = try workflow.prepared(availableStyles: [:]).apply(to: grade, isVideo: true)
        #expect(replayed.picture == result.after.picture)
        #expect(replayed.geometry == result.after.geometry)
        #expect(replayed.cropRectangle == result.after.cropRectangle)
        #expect(replayed.audio == result.after.audio)
        #expect(replayed.stabilisation == result.after.stabilisation)

        // No two steps change the same field, so their order can't matter.
        let owned = EnhanceStep.allCases.flatMap(\.ownedFieldNames)
        #expect(EnhanceStep.allCases.allSatisfy { !$0.ownedFieldNames.isEmpty } && Set(owned).count == owned.count)

        // A step that fails is reported and doesn't stop the others.
        var failing = Self.analyzers()
        failing.frameAdvice = { _, _, _ in throw LuttyError.message("Frame reader failed.") }
        let partial = try await Enhance.run(Grade(), source: Self.clip, options: .init(steps: [.tone, .level, .audio]),
                                            analyzers: failing)
        #expect(partial.outcomes.map(\.state) == [.applied, .unavailable, .applied])
        #expect(partial.outcomes[1].summary == "Frame reader failed.")
        #expect(partial.after.cropRectangle == nil)
        #expect(partial.after.picture.exposure == 0.35 && partial.after.audio.normalizeLoudness)

        try await verifyRememberedTweaksCountOnce()
    }

    private func verifyRememberedTweaksCountOnce() async throws {
        let saved = try AutoBias(offsets: [.exposure: 0.2, .warmth: 0.3])
        let steps: [EnhanceStep] = [.tone, .whiteBalance]
        func run(_ grade: Grade, bias: AutoBias?) async throws -> EnhanceResult {
            try await Enhance.run(grade, source: Self.still, options: .init(steps: steps, autoBias: bias),
                                  analyzers: Self.analyzers())
        }
        let plain = try await run(Grade(), bias: nil).after.picture

        // Normalise Source off: the tweaks are on the sliders and nowhere else.
        let off = try await run(Grade(), bias: saved)
        let shifted = off.after.picture
        #expect(abs(shifted.exposure - 0.55) < 1e-9 && abs(shifted.warmth - 0.16) < 1e-9)
        #expect(off.after.autoBias == nil && off.unbiasedPicture?.warmth == plain.warmth)

        // Normalise Source on: the tweaks are in the file's offset and on the sliders, so they stay when it is turned
        // off, and still count once while it is on.
        var normalised = Grade()
        normalised.autoMode = .auto
        let on = try await run(normalised, bias: saved)
        #expect(on.after.picture == shifted && on.after.autoBias == saved)
        let rendered = saved.applying(to: on.after.picture)
        #expect(abs(rendered.exposure - 0.55) < 1e-9 && abs(rendered.warmth - 0.16) < 1e-9)
        normalised.autoBias = try AutoBias(offsets: [.warmth: 0.1])
        let kept = try await run(normalised, bias: saved)
        #expect(kept.after.autoBias?.offsets == [.warmth: 0.1, .exposure: 0.2])
        #expect(abs(kept.after.picture.warmth - (plain.warmth + 0.1)) < 1e-9)

        // Update Remembered Tweaks replaces the tweak on the sliders too, and keeps a change made by hand.
        var nudged = shifted
        nudged.warmth += 0.05
        let replaced = nudged.replacingAutoTweaks(with: try AutoBias(offsets: [.warmth: 0.1]))
        #expect(abs(replaced.warmth - (plain.warmth + 0.15)) < 1e-9 && abs(replaced.exposure - plain.exposure) < 1e-9)
        #expect(nudged.replacingAutoTweaks(with: nil).autoTweaks.isEmpty)

        // Tweaks turned off while Enhance ran stay off.
        var turnedOff = on.before
        turnedOff.autoBias = try AutoBias(offsets: [.warmth: 0.1])
        let late = on.applying(to: turnedOff)
        #expect(late.outcomes.isEmpty && late.grade.picture == turnedOff.picture && late.grade.autoBias == turnedOff.autoBias)
        #expect(GradeEngine.styleControlMeasurementGrade(normalised).autoBias == nil)

        // Whatever brings the two together (Normalise Source, paste, Undo, an update), each tweak counts once.
        let saves = try JSONDecoder().decode(PictureAdjustments.self, from: JSONEncoder().encode(shifted))
        #expect(saves == shifted)
        let together = saved.applying(to: saves)
        #expect(abs(together.exposure - 0.55) < 1e-9 && abs(together.warmth - 0.16) < 1e-9)
        let updated = try AutoBias(offsets: [.warmth: 0.5]).applying(to: shifted)
        #expect(abs(updated.warmth - 0.36) < 1e-9 && updated.exposure == shifted.exposure)
        var byHand = shifted
        byHand.warmth = 0.2
        #expect(abs(saved.applying(to: byHand).warmth - 0.2) < 1e-9)
        byHand.resetColor()
        #expect(abs(saved.applying(to: byHand).warmth - 0.3) < 1e-9)

        // Turning tweaks off moves only the sliders still where Auto left them.
        #expect(shifted.autoTweaks.activeBias(in: shifted).map { Set($0.offsets.keys) } == [.exposure, .warmth])
        var moved = shifted
        moved.exposure = 1
        #expect(moved.autoTweaks.activeBias(in: moved).map { Set($0.offsets.keys) } == [.warmth])
        let cleared = moved.turningOffAutoTweaks()
        #expect(cleared.exposure == 1 && cleared.warmth == plain.warmth)

        // Switching a step off takes its record with it.
        let reverted = try #require(off.reverting(.whiteBalance, in: off.after))
        #expect(reverted.picture.warmth == 0 && Set(reverted.picture.autoTweaks.entries.keys) == [.exposure])
    }

    @Test func manualEditsSkipOnlyTheirOwningDisjointStep() async throws {
        // Editing exposure skips only .tone; .whiteBalance and .vibrance still run.
        var grade = Grade()
        grade.picture.exposure = 0.25
        let analyzers = Enhance.Analyzers(
            estimateStyleControls: { _, _, method in Self.sampleEstimate(method: method) },
            frameAdvice: { _, _, _ in FrameAdvice(suggestion: nil, summary: "") },
            measureLoudness: { _, _, _ in .noAudio }
        )
        let result = try await Enhance.run(
            grade,
            source: Self.still,
            options: .init(steps: [.tone, .whiteBalance, .vibrance]),
            analyzers: analyzers
        )
        #expect(result.outcomes.map(\.state) == [.ok, .applied, .applied])
        #expect(result.after.picture.exposure == 0.25)
        #expect(result.after.picture.contrast == 0)
        #expect(result.after.picture.warmth == -0.14)
        #expect(result.after.picture.vibrance == 0.16)

        // Editing warmth skips only .whiteBalance.
        var wbEdited = Grade()
        wbEdited.picture.warmth = 0.15
        let wbResult = try await Enhance.run(
            wbEdited,
            source: Self.still,
            options: .init(steps: [.tone, .whiteBalance, .vibrance]),
            analyzers: analyzers
        )
        #expect(wbResult.outcomes.map(\.state) == [.applied, .ok, .applied])
        #expect(wbResult.after.picture.warmth == 0.15)
        #expect(wbResult.after.picture.exposure == 0.35)

        // Editing saturation skips .vibrance.
        var satEdited = Grade()
        satEdited.picture.saturation = 0.2
        let satStatus = Enhance.status(for: satEdited, source: Self.still, options: .init(steps: [.vibrance]))
        #expect(satStatus.map(\.state) == [.ok])

        // Editing sharpness skips .clarity.
        var clarityEdited = Grade()
        clarityEdited.picture.sharpness = 0.15
        let clarityStatus = Enhance.status(for: clarityEdited, source: Self.still, options: .init(steps: [.clarity]))
        #expect(clarityStatus.map(\.state) == [.ok])

        // A frame levelled or squared by hand is left alone, without measuring it.
        for (path, value) in [(\PictureGeometry.straighten, 0.1), (\.vertical, 2)] {
            var framed = Grade()
            framed.geometry[keyPath: path] = value
            let result = try await Enhance.run(framed, source: Self.still, options: .init(steps: [.level]), analyzers: Self.unused)
            #expect(result.after.geometry == framed.geometry && result.outcomes.map(\.state) == [.ok])
        }

        // So is sound that was muted, removed, levelled or turned up by hand.
        let audioOnly = Enhance.Options(steps: [.audio])
        let keyPaths: [WritableKeyPath<AudioEdits, Bool>] = [\.muted, \.removed, \.normalizeLoudness]
        for keyPath in keyPaths {
            var grade = Grade()
            grade.audio[keyPath: keyPath] = true
            let result = try await Enhance.run(grade, source: Self.clip, options: audioOnly, analyzers: Self.unused)
            #expect(result.after.audio == grade.audio)
            let expected: EnhanceOutcome.State = keyPath == \.normalizeLoudness ? .ok : .off
            #expect(result.outcomes.first?.state == expected)
        }
        var loud = Grade()
        loud.audio.gainDB = 3
        let manual = try await Enhance.run(loud, source: Self.clip, options: audioOnly, analyzers: Self.unused)
        #expect(manual.after.audio == loud.audio)
        #expect(manual.outcomes.first?.state == .ok)

        // Audio Clean-Up skips when noiseReduction or highPassHz is already set, or clip has no audio.
        var cleanEdited = Grade()
        cleanEdited.audio.noiseReduction = 0.2
        let cleanSkipped = try await Enhance.run(cleanEdited, source: Self.clip, options: .init(steps: [.audioClean]),
                                                 analyzers: Self.unused)
        #expect(cleanSkipped.outcomes.first?.state == .ok)

        var noAudioAnalyzer = Self.unused
        noAudioAnalyzer.hasAudioTrack = { _, _ in false }
        let cleanNoAudio = try await Enhance.run(Grade(), source: Self.clip, options: .init(steps: [.audioClean]),
                                                 analyzers: noAudioAnalyzer)
        #expect(cleanNoAudio.outcomes.first?.state == .unavailable)

        // Stabilise skips when already enabled.
        var stabEnabled = Grade()
        stabEnabled.stabilisation.enabled = true
        let stabSkipped = try await Enhance.run(stabEnabled, source: Self.clip, options: .init(steps: [.stabilise]),
                                                analyzers: Self.unused)
        #expect(stabSkipped.outcomes.first?.state == .ok)

        try await verifyDroneEISStabilisationGuard()

        // Retime guard on loudness analysis.
        loud.audio = AudioEdits()
        let retimed = """
        {"rippleDelete":true,"sections":[{"id":"00000000-0000-0000-0000-000000000000","start":0,
        "disposition":"keep","rateNumerator":2,"rateDenominator":1}]}
        """
        loud.timeline = try JSONDecoder().decode(TimelineEdits.self, from: Data(retimed.utf8))
        let guarded = try await Enhance.run(loud, source: Self.clip, options: audioOnly, analyzers: Self.unused)
        #expect(guarded.outcomes.first?.state == .unavailable)
        #expect(guarded.outcomes.first?.summary.contains("speed changes") == true)
        #expect(guarded.after.audio == loud.audio)
    }

    @Test func cancellationThrowsInsteadOfReturningPartialChanges() async {
        let analyzers = Enhance.Analyzers(
            estimateStyleControls: { _, _, method in Self.sampleEstimate(method: method) },
            frameAdvice: { _, grade, _ in Self.level(grade) },
            measureLoudness: { _, _, _ in throw CancellationError() },
            hasAudioTrack: { _, _ in true }
        )
        await #expect(throws: CancellationError.self) {
            try await Enhance.run(Grade(), source: Self.clip, analyzers: analyzers)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Enhance.run(Grade(), source: Self.clip, analyzers: Self.unused)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func dropsOnlyStaleDisjointStepsAndKeepsUnrelatedEdits() async throws {
        let analyzers = Self.analyzers()
        let result = try await Enhance.run(Grade(), source: Self.clip,
                                           options: .init(steps: [.tone, .whiteBalance, .level, .audio]),
                                           analyzers: analyzers)
        var newer = Grade()
        newer.picture.warmth = 0.25 // invalidates only .whiteBalance
        newer.crop = .square        // invalidates only .level
        newer.audio.gainDB = 4      // invalidates only .audio
        let rebased = result.applying(to: newer)
        #expect(rebased.outcomes.map(\.step) == [.tone])
        #expect(rebased.grade.picture.exposure == 0.35)
        #expect(rebased.grade.picture.warmth == 0.25)
        #expect(rebased.grade.crop == .square)
        #expect(rebased.grade.cropRectangle == nil)
        #expect(rebased.grade.audio == newer.audio)

        newer = Grade()
        newer.timeline.rippleDelete = false
        let preferenceOnly = result.applying(to: newer)
        #expect(preferenceOnly.outcomes.map(\.state) == [.applied, .applied, .applied, .applied])
        #expect(!preferenceOnly.grade.timeline.rippleDelete)

        // A preference or target change excludes its pending proposal and leaves the live field intact.
        var optedOut = Grade()
        optedOut.audio.normalizeLoudness = true
        let excluded = result.applying(to: optedOut, excluding: [.level, .audio])
        #expect(excluded.outcomes.map(\.step) == [.tone, .whiteBalance])
        #expect(excluded.grade.cropRectangle == nil)
        #expect(excluded.grade.audio.normalizeLoudness)

        // Undoing one step later leaves the other steps and newer edits, and refuses once its own field was edited.
        var current = result.after
        current.audio.gainDB = 2
        let withoutAudio = try #require(result.reverting(.audio, in: current))
        #expect(!withoutAudio.audio.normalizeLoudness)
        #expect(withoutAudio.audio.gainDB == 2)
        #expect(withoutAudio.cropRectangle == Self.crop)
        #expect(withoutAudio.picture.exposure == 0.35)
        #expect(withoutAudio.picture.warmth == -0.14)

        let withoutWB = try #require(result.reverting(.whiteBalance, in: current))
        #expect(withoutWB.picture.warmth == 0)
        #expect(withoutWB.picture.tint == 0)
        #expect(withoutWB.picture.exposure == 0.35)

        #expect(result.matchesChangedFields(for: .level, in: current))
        current.geometry.straighten = -3
        #expect(!result.matchesChangedFields(for: .level, in: current))
        #expect(result.reverting(.level, in: current) == nil)
    }

    private func verifyDroneEISStabilisationGuard() async throws {
        func be(_ value: Int, _ bytes: Int) -> [UInt8] {
            (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * (bytes - 1 - $0))) }
        }
        func box(_ type: String, _ payload: [UInt8]...) -> [UInt8] {
            let body = payload.flatMap { $0 }
            let fourcc = Array(type.data(using: .isoLatin1)!)
            return be(body.count + 8, 4) + fourcc + body
        }
        func mp4WithITunesComment(_ comment: String?) -> Data {
            let ftyp = box("ftyp", Array("isom".utf8), be(0, 4), Array("mp42".utf8))
            var moovChildren = box("mvhd", [UInt8](repeating: 0, count: 32))
            if let comment {
                let dataBox = box("data", be(1, 4), be(0, 4), Array(comment.utf8))
                let cmt = box("\u{A9}cmt", dataBox)
                let ilst = box("ilst", cmt)
                let meta = box("meta", be(0, 4), ilst)
                moovChildren += box("udta", meta)
            }
            return Data(ftyp + box("moov", moovChildren))
        }
        func mp4WithQuickTimeComment(_ comment: String) -> Data {
            let ftyp = box("ftyp", Array("isom".utf8), be(0, 4), Array("mp42".utf8))
            let utf8 = Array(comment.utf8)
            let cmt = box("\u{A9}cmt", be(utf8.count, 2), be(0x55C4, 2), utf8)
            let moov = box("moov", box("mvhd", [UInt8](repeating: 0, count: 32)), box("udta", cmt))
            return Data(ftyp + moov)
        }
        func mp4WithMdtaComment(_ comment: String, largeMdatPrefix: Bool = false) -> Data {
            let ftyp = box("ftyp", Array("isom".utf8), be(0, 4), Array("mp42".utf8))
            let mdatBody = [UInt8](repeating: 0, count: 16)
            let mdat: [UInt8] = largeMdatPrefix
                ? be(1, 4) + Array("mdat".utf8) + be(mdatBody.count + 16, 8) + mdatBody
                : []
            let keyEntry = box("mdta", Array("com.apple.quicktime.comment".utf8))
            let keys = box("keys", be(0, 4), be(1, 4), keyEntry)
            let dataBox = box("data", be(1, 4), be(0, 4), Array(comment.utf8))
            let indexType = String(bytes: [0, 0, 0, 1], encoding: .isoLatin1)!
            let ilst = box("ilst", box(indexType, dataBox))
            let meta = box("meta", be(0, 4), keys, ilst)
            let moov = box("moov", box("mvhd", [UInt8](repeating: 0, count: 32)), meta)
            return Data(ftyp + mdat + moov)
        }

        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyDroneEIS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rsFile = dir.appending(path: "rs.mp4")
        let hsFile = dir.appending(path: "hs.mp4")
        let mdtaFile = dir.appending(path: "mdta.mp4")
        let longQTFile = dir.appending(path: "long_qt.mp4")
        let longITunesFile = dir.appending(path: "long_itunes.mp4")
        let symlinkFile = dir.appending(path: "link_rs.mp4")
        let offFile = dir.appending(path: "off.mp4")
        let plainFile = dir.appending(path: "plain.mp4")
        let damagedFile = dir.appending(path: "damaged.mp4")

        try mp4WithITunesComment("EIS:RS;FOV:Linear;").write(to: rsFile)
        try mp4WithQuickTimeComment("EIS:HS;FOV:Linear;").write(to: hsFile)
        try mp4WithMdtaComment("EIS:RS;FOV:Linear;", largeMdatPrefix: true).write(to: mdtaFile)
        try mp4WithQuickTimeComment("EIS:RS;FOV:Linear;" + String(repeating: "x", count: 1100)).write(to: longQTFile)
        // Multi-byte UTF-8 padding crosses the 1024-byte comment read limit.
        try mp4WithITunesComment("EIS:HS;FOV:Linear;" + String(repeating: "é", count: 600)).write(to: longITunesFile)
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: rsFile)
        try mp4WithITunesComment("EIS:Off;FOV:Wide;").write(to: offFile)
        try mp4WithITunesComment(nil).write(to: plainFile)
        try Data([0x00, 0x00, 0x00, 0x10, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D,
                  0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x6D, 0x6F, 0x6F, 0x76]).write(to: damagedFile)

        #expect(await CameraStabilisation.read(rsFile) == .rockSteady)
        #expect(CameraStabilisation.cached(for: rsFile) == .some(.rockSteady))
        #expect(await CameraStabilisation.read(hsFile) == .horizonSteady)
        #expect(await CameraStabilisation.read(mdtaFile) == .rockSteady)
        #expect(await CameraStabilisation.read(longQTFile) == .rockSteady)
        #expect(await CameraStabilisation.read(longITunesFile) == .horizonSteady)
        #expect(await CameraStabilisation.read(symlinkFile) == .rockSteady)
        #expect(CameraStabilisation.cached(for: symlinkFile) == .some(.rockSteady))
        #expect(await CameraStabilisation.read(offFile) == nil)
        #expect(await CameraStabilisation.read(plainFile) == nil)
        #expect(await CameraStabilisation.read(damagedFile) == nil)

        // EIS:RS and EIS:HS stop Enhance from turning stabilisation on, and warn in planned lines even when unchecked.
        for (file, expected) in [(rsFile, CameraStabilisation.rockSteady), (hsFile, CameraStabilisation.horizonSteady)] {
            let enhanced = try await Enhance.run(Grade(), source: file, options: .init(steps: [.stabilise]), analyzers: Self.unused)
            #expect(!enhanced.after.stabilisation.enabled)
            #expect(enhanced.outcomes.first?.state == .unavailable)
            #expect(enhanced.outcomes.first?.summary == CameraStabilisation.alreadyStabilisedNotice)

            let known = Enhance.status(for: Grade(), source: file,
                                       options: .init(steps: [.stabilise], cameraStabilisation: expected))
            let plan = Enhance.planLines(chosen: [], video: true, known: known)
            let line = try #require(plan.first { $0.step == .stabilise })
            #expect(!line.isEnabled && line.summary == CameraStabilisation.alreadyStabilisedNotice)
        }

        // If the person turned stabilisation on themselves, Enhance leaves it on.
        var manualOn = Grade()
        manualOn.stabilisation.enabled = true
        let kept = try await Enhance.run(manualOn, source: rsFile, options: .init(steps: [.stabilise]), analyzers: Self.unused)
        #expect(kept.after.stabilisation.enabled)
        #expect(kept.outcomes.first?.state == .ok)

        // Replacing a file in place invalidates the cache, and deleting it evicts the stale entry.
        try mp4WithITunesComment("EIS:Off;FOV:Wide;").write(to: rsFile)
        #expect(await CameraStabilisation.read(rsFile) == nil)
        #expect(CameraStabilisation.cached(for: rsFile) == .some(nil))
        try FileManager.default.removeItem(at: rsFile)
        #expect(await CameraStabilisation.read(rsFile) == nil)
        #expect(CameraStabilisation.cached(for: rsFile) == nil)

        // Unsteadied, no comment, and damaged MP4 change nothing for Enhance.
        for file in [offFile, plainFile, damagedFile] {
            let enhanced = try await Enhance.run(Grade(), source: file, options: .init(steps: [.stabilise]), analyzers: Self.unused)
            #expect(enhanced.after.stabilisation.enabled)
            #expect(enhanced.outcomes.first?.state == .applied)
        }
    }
}
