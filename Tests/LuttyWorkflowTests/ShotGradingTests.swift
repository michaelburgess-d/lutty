import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ShotGradingTests {
    private let asset = URL(fileURLWithPath: "/clips/shot-grading-test.mov")

    // MARK: - Clip Picture inheritance & single-clamp additive delta

    @Test func clipPictureInheritanceAndSingleClampAcrossAll14Controls() throws {
        var clip = PictureAdjustments()
        clip.exposure = 1.5
        clip.contrast = 0.6
        clip.brilliance = -0.7
        clip.blackPoint = 0.4
        clip.saturation = -0.5
        clip.vibrance = 0.3
        clip.highlights = 0.8
        clip.shadows = -0.6
        clip.warmth = 0.5
        clip.tint = -0.4
        clip.definition = 0.7
        clip.noiseReduction = 0.2
        clip.sharpness = 0.6
        clip.vignette = 0.3

        let delta = try ShotPictureDelta(offsets: [
            .exposure: 3.5,          // 1.5 + 3.5 = 5.0 -> clamps to 4.0
            .contrast: -0.2,         // 0.6 - 0.2 = 0.4
            .brilliance: -0.6,       // -0.7 - 0.6 = -1.3 -> clamps to -1.0
            .blackPoint: 0.0,        // zero omitted on normalization
            .saturation: 0.75,       // -0.5 + 0.75 = 0.25
            .vibrance: -0.5,         // 0.3 - 0.5 = -0.2
            .highlights: 0.5,        // 0.8 + 0.5 = 1.3 -> clamps to 1.0
            .shadows: 0.35,          // -0.6 + 0.35 = -0.25
            .warmth: -0.8,           // 0.5 - 0.8 = -0.3
            .tint: 0.6,              // -0.4 + 0.6 = 0.2
            .definition: 0.5,        // 0.7 + 0.5 = 1.2 -> clamps to 1.0
            .noiseReduction: -0.5,   // 0.2 - 0.5 = -0.3 -> clamps to 0.0
            .sharpness: 0.25,        // 0.6 + 0.25 = 0.85
            .vignette: -0.1,         // 0.3 - 0.1 = 0.2
        ])

        #expect(delta[.blackPoint] == nil)
        #expect(delta.offsets.count == 13)

        var grade = Grade()
        grade.picture = clip
        let shotID = try #require(grade.timeline.keptSectionIDs.first)
        try grade.shotGrades.setPictureDelta(delta, for: shotID)

        // Unowned / unknown sections inherit clip Picture untouched.
        #expect(grade.effectivePicture(for: nil) == clip)
        #expect(grade.effectivePicture(for: UUID()) == clip)

        let effective = grade.effectivePicture(for: shotID)
        #expect(effective.exposure == 4.0)
        #expect(abs(effective.contrast - 0.4) < 1e-12)
        #expect(effective.brilliance == -1.0)
        #expect(abs(effective.blackPoint - 0.4) < 1e-12)
        #expect(abs(effective.saturation - 0.25) < 1e-12)
        #expect(abs(effective.vibrance - (-0.2)) < 1e-12)
        #expect(effective.highlights == 1.0)
        #expect(abs(effective.shadows - (-0.25)) < 1e-12)
        #expect(abs(effective.warmth - (-0.3)) < 1e-12)
        #expect(abs(effective.tint - 0.2) < 1e-12)
        #expect(effective.definition == 1.0)
        #expect(effective.noiseReduction == 0.0)
        #expect(abs(effective.sharpness - 0.85) < 1e-12)
        #expect(abs(effective.vignette - 0.2) < 1e-12)

        // Controls that only go up from 0 still take a shot offset below it, within one full range either way.
        for control in [ShotPictureDelta.Control.definition, .noiseReduction, .sharpness, .vignette] {
            #expect(control.range == 0...1 && control.accepts(-1) && control.accepts(1))
            for outside in [-1.01, 1.01] {
                #expect(!control.accepts(outside))
                #expect(throws: Error.self) { _ = try ShotPictureDelta(offsets: [control: outside]) }
            }
        }

        // The user's Auto preference joins the clip's Picture first and is limited there; the shot's offset comes after.
        // Warmth is 0.8 + 0.4, limited to 1, then - 0.5. The other order would give 0.7.
        var preferred = Grade()
        preferred.input = .slog3Cine
        preferred.autoMode = .auto
        preferred.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 0.1)
        preferred.picture.exposure = 0.5
        preferred.picture.warmth = 0.8
        let bias = try AutoBias(offsets: [.exposure: 0.75, .warmth: 0.4])
        preferred.autoBias = bias
        let first = try #require(preferred.timeline.keptSectionIDs.first)
        try preferred.shotGrades.setPictureDelta(ShotPictureDelta(offsets: [.exposure: -0.25, .warmth: -0.5]), for: first)
        let combined = preferred.effectivePicture(for: first, includeAutoBias: true)
        #expect(abs(combined.exposure - 1) < 1e-12 && abs(combined.warmth - 0.5) < 1e-12)
        let resolved = preferred.resolvingShotPicture(for: first)
        #expect(resolved.picture == combined && resolved.autoBias == nil && resolved.shotGrades.isEmpty)
        #expect(preferred.autoBias == bias)

        // Each renders like the same amounts set on the sliders, for display and log pictures.
        let engine = GradeEngine()
        let colours = pixelRow([SIMD3(0.46, 0.48, 0.53), SIMD3(0.6, 0.35, 0.2)])
        func rendered(_ grade: Grade, shot: UUID? = nil) -> [SIMD3<Float>] {
            engine.readRow(engine.render(colours, with: grade, pictureOwner: shot))
        }
        var baked = grade
        baked.picture = effective
        baked.shotGrades.resetAll()
        #expect(largestDifference(rendered(grade, shot: shotID), rendered(baked)) < 0.002)
        #expect(largestDifference(rendered(grade, shot: shotID), rendered(grade)) > 0.02)
        for input in [InputProfile.display, .slog3Cine] {
            preferred.input = input
            #expect(largestDifference(rendered(preferred, shot: first), rendered(preferred.resolvingShotPicture(for: first))) < 0.002)
            var biased = preferred
            biased.shotGrades.resetAll()
            biased.picture = PictureAdjustments()
            var sliders = biased
            sliders.autoBias = nil
            let unbiased = rendered(sliders)
            sliders.picture.exposure = 0.75
            sliders.picture.warmth = 0.4
            #expect(largestDifference(rendered(biased), rendered(sliders)) < 0.002)
            #expect(largestDifference(rendered(biased), unbiased) > 0.02)
            // With Auto off the preference does nothing.
            biased.autoMode = .off
            var plain = biased
            plain.autoBias = nil
            #expect(largestDifference(rendered(biased), rendered(plain)) < 1e-6)
        }
    }

    // MARK: - Automation

    @Test func automationReplaysShotGradesOntoTheShotTheyWereMadeOn() throws {
        // Record a split at 2.0s + manual shot delta on the second shot.
        var split = Grade()
        let splitID = split.splitTimeline(at: 2.0, sourceDuration: 6.0)
        let secondID = try #require(splitID)
        let splitStep = try #require(try AutomationStep.capture(before: Grade(), after: split, title: "Split"))

        var graded = split
        let secondDelta = try ShotPictureDelta(offsets: [.exposure: 0.7, .definition: -0.35])
        try graded.shotGrades.setPictureDelta(secondDelta, for: secondID)
        let shotStep = try #require(try AutomationStep.capture(before: split, after: graded, title: "Grade Shot 2"))

        let workflow = AutomationWorkflow(name: "Split & Shot Grade", steps: [splitStep, shotStep])
        let encoded = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        #expect(decoded.id == workflow.id)
        #expect(decoded.steps.count == 2)
        try decoded.validate()

        // Exact replay on a matching 6.0s video lands delta on the second shot only.
        let prepared = try decoded.prepared(availableStyles: [:])
        let applied = try prepared.apply(to: Grade(), isVideo: true, sourceDuration: 6.0)
        let appliedSegments = applied.timeline.segments(sourceDuration: CMTime(value: 6, timescale: 1))
        #expect(appliedSegments.count == 2)
        #expect(applied.shotGrades.pictureDelta(for: appliedSegments[0].sectionID) == nil)
        #expect(applied.shotGrades.pictureDelta(for: appliedSegments[1].sectionID) == secondDelta)

        // Replaying the shot-grade step onto a clip that lacks the matching split interval fails cleanly.
        let shotOnlyWorkflow = try AutomationWorkflow(name: "Shot Only", steps: [shotStep]).prepared(availableStyles: [:])
        #expect(throws: Error.self) {
            _ = try shotOnlyWorkflow.apply(to: Grade(), isVideo: true, sourceDuration: 6.0)
        }
        // Shorter clip than recorded split interval also fails cleanly.
        #expect(throws: Error.self) {
            _ = try prepared.apply(to: Grade(), isVideo: true, sourceDuration: 1.5)
        }

        // A step that only cuts gives both halves the grade the shot already had.
        let cutOnly = try AutomationWorkflow(name: "Cut", steps: [splitStep]).prepared(availableStyles: [:])
        var gradedTarget = Grade()
        let baseID = try #require(gradedTarget.timeline.keptSectionIDs.first)
        let existing = try ShotPictureDelta(offsets: [.contrast: 0.45])
        try gradedTarget.shotGrades.setPictureDelta(existing, for: baseID)
        let carried = try cutOnly.apply(to: gradedTarget, isVideo: true, sourceDuration: 6)
        let halves = carried.timeline.segments(sourceDuration: CMTime(value: 6, timescale: 1))
        #expect(halves.map { carried.shotGrades.pictureDelta(for: $0.sectionID) } == [existing, existing])

        // Resetting the shot is a step too.
        var reset = graded
        reset.shotGrades.reset(sectionID: secondID)
        let resetStep = try #require(try AutomationStep.capture(before: graded, after: reset, title: "Reset Shot Picture"))
        let savedReset = try JSONEncoder().encode(AutomationWorkflow(name: "Reset", steps: [splitStep, shotStep, resetStep]))
        let replayedReset = try JSONDecoder().decode(AutomationWorkflow.self, from: savedReset)
            .prepared(availableStyles: [:]).apply(to: Grade(), isVideo: true, sourceDuration: 6)
        #expect(replayedReset.timeline.hasEdits && replayedReset.shotGrades.isEmpty)
    }

    // MARK: - EditHistory undo/redo & timeline conflict enforcement

    @Test func editHistoryHandlesAtomicSplitUndoRedoAndTimelineConflicts() throws {
        var history = EditHistory()
        var initial = Grade()
        let firstID = try #require(initial.timeline.keptSectionIDs.first)
        let baseDelta = try ShotPictureDelta(offsets: [.exposure: 0.5])
        try initial.shotGrades.setPictureDelta(baseDelta, for: firstID)

        // 1. Atomic split + inherited shot grade records both fields under .timeline scope.
        var split = initial
        let splitID = split.splitTimeline(at: 2.0, sourceDuration: 6.0)
        let secondID = try #require(splitID)
        let splitChange = EditHistoryChange(media: asset, before: initial, after: split)
        #expect(splitChange.inferredScope == .timeline)
        #expect(splitChange.inferredLabel == "Edit Timeline")
        let recordedSplit = history.record([splitChange], label: "Split", scope: .timeline)
        #expect(recordedSplit)

        // 2. Standalone shot Picture edit records under .styles scope.
        var graded = split
        let secondDelta = try ShotPictureDelta(offsets: [.exposure: -0.6, .warmth: 0.3])
        try graded.shotGrades.setPictureDelta(secondDelta, for: secondID)
        let shotChange = EditHistoryChange(media: asset, before: split, after: graded)
        #expect(shotChange.inferredScope == .styles)
        #expect(shotChange.inferredLabel == "Adjust Shot Picture")
        let recordedShot = history.record([shotChange], label: "Adjust Shot Picture", scope: .styles)
        #expect(recordedShot)

        // 3. Independent clip Picture edit can undo/redo without conflicting with shotGrades.
        var clipPicture = graded
        clipPicture.picture.contrast = 0.25
        let recordedContrast = history.record([EditHistoryChange(media: asset, before: graded, after: clipPicture)],
                                              label: "Contrast", scope: .styles)
        #expect(recordedContrast)

        // Selective timeline undo is blocked by the later shot-grade edit.
        #expect(history.availability(.undo, scope: .timeline).reason?.contains("Adjust Shot Picture") == true)
        let blockedTimelineUndo = history.perform(.undo, scope: .timeline, current: { _ in clipPicture }, currentMark: { _ in .unmarked })
        #expect(blockedTimelineUndo == nil)

        // Full undo steps back cleanly: Contrast -> Adjust Shot Picture -> Split (atomic timeline + shotGrades).
        let undoContrastResult = history.perform(.undo, current: { _ in clipPicture }, currentMark: { _ in .unmarked })
        let undoContrast = try #require(undoContrastResult)
        let afterContrastUndo = try #require(undoContrast.grades[asset])
        #expect(afterContrastUndo.picture.contrast == 0)
        #expect(afterContrastUndo.shotGrades.pictureDelta(for: secondID) == secondDelta)

        let undoShotResult = history.perform(.undo, current: { _ in afterContrastUndo }, currentMark: { _ in .unmarked })
        let undoShot = try #require(undoShotResult)
        let afterShotUndo = try #require(undoShot.grades[asset])
        #expect(afterShotUndo.shotGrades.pictureDelta(for: secondID) == baseDelta)

        let undoSplitResult = history.perform(.undo, current: { _ in afterShotUndo }, currentMark: { _ in .unmarked })
        let undoSplit = try #require(undoSplitResult)
        let afterSplitUndo = try #require(undoSplit.grades[asset])
        #expect(!afterSplitUndo.timeline.hasEdits)
        #expect(afterSplitUndo.shotGrades.pictureDelta(for: firstID) == baseDelta)
        #expect(afterSplitUndo.shotGrades.pictureDelta(for: secondID) == nil)

        // Selective redo of shot-grade edit is blocked until the earlier Split is redone.
        #expect(history.availability(.redo, scope: .styles).reason?.contains("Split") == true)

        // Full redo restores Split + Adjust Shot Picture cleanly.
        let redoSplitResult = history.perform(.redo, current: { _ in afterSplitUndo }, currentMark: { _ in .unmarked })
        let redoSplit = try #require(redoSplitResult)
        let restoredSplit = try #require(redoSplit.grades[asset])
        #expect(restoredSplit.shotGrades.pictureDelta(for: secondID) == baseDelta)
        let redoShotResult = history.perform(.redo, current: { _ in restoredSplit }, currentMark: { _ in .unmarked })
        let redoShot = try #require(redoShotResult)
        let restoredShot = try #require(redoShot.grades[asset])
        #expect(restoredShot.shotGrades.pictureDelta(for: secondID) == secondDelta)

        // Several cuts at once, as scene detection makes them, give every new shot its parent's grade.
        let previous = restoredShot.timeline
        var cut = previous
        let insideFirst = cut.split(at: CMTime(value: 1, timescale: 1), sourceDuration: CMTime(value: 6, timescale: 1))
        let insideSecond = cut.split(at: CMTime(value: 4, timescale: 1), sourceDuration: CMTime(value: 6, timescale: 1))
        let firstChild = try #require(insideFirst), secondChild = try #require(insideSecond)
        var batch = restoredShot
        batch.timeline = cut
        TimelineEdits.syncShotGrades(&batch.shotGrades, from: previous, to: cut)
        for (id, delta) in [(firstID, baseDelta), (firstChild, baseDelta), (secondID, secondDelta), (secondChild, secondDelta)] {
            #expect(batch.shotGrades.pictureDelta(for: id) == delta)
        }
        // Deleting a shot drops only its own grade, resetting one only that one, and resetting the timeline all of them.
        batch.timeline.rippleDelete = false
        let deleted = batch.deleteTimelineSegment(id: secondID, sourceDuration: 6)
        #expect(deleted && batch.shotGrades.pictureDelta(for: secondID) == nil)
        #expect(batch.shotGrades.pictureDelta(for: secondChild) == secondDelta)
        batch.shotGrades.reset(sectionID: firstID)
        #expect(batch.shotGrades.pictureDelta(for: firstID) == nil && batch.shotGrades.pictureDelta(for: firstChild) == baseDelta)
        batch.resetTimeline()
        #expect(!batch.timeline.hasEdits && batch.shotGrades.isEmpty)
    }

    @Test func resettingShotPictureDeltasPreservesPerShotMatchesAndCountsOnlyPictureDeltas() throws {
        var shotGrades = ShotGrades()
        let shot1 = UUID()
        let shot2 = UUID()
        let shot3 = UUID()
        let match1 = ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: 0.4))
        let match2 = ShotMatchLayer(parameters: ShotMatchParameters(exposureEV: -0.6))
        let delta1 = try ShotPictureDelta(offsets: [.exposure: 0.5])
        let delta3 = try ShotPictureDelta(offsets: [.warmth: -0.3])

        // Shot 1: both Picture delta and Shot Match.
        try shotGrades.setPictureDelta(delta1, for: shot1)
        shotGrades.setShotMatch(match1, for: shot1)
        // Shot 2: Shot Match only (must NOT count as a Picture override).
        shotGrades.setShotMatch(match2, for: shot2)
        // Shot 3: Picture delta only.
        try shotGrades.setPictureDelta(delta3, for: shot3)

        #expect(shotGrades.count == 3)
        #expect(shotGrades.hasAnyPictureDelta == true)
        #expect(shotGrades.pictureDeltaCount == 2)

        // Resetting Shot 1's Picture delta leaves Shot 1's Shot Match intact.
        shotGrades.resetPictureDelta(for: shot1)
        #expect(shotGrades.pictureDelta(for: shot1) == nil)
        #expect(shotGrades.shotMatch(for: shot1) == match1)
        #expect(shotGrades.pictureDeltaCount == 1)

        // Resetting all Picture deltas clears Shot 3's entry while keeping Shot 1 and Shot 2 matches intact.
        shotGrades.resetAllPictureDeltas()
        #expect(shotGrades.hasAnyPictureDelta == false)
        #expect(shotGrades.pictureDeltaCount == 0)
        #expect(shotGrades.shotMatch(for: shot1) == match1)
        #expect(shotGrades.shotMatch(for: shot2) == match2)
        #expect(shotGrades[shot3] == nil)
    }

    // MARK: - Helpers
}
