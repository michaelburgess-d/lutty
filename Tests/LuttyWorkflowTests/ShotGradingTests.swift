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

        // Render parity: passing pictureOwner matches baking effectivePicture into clip Picture.
        let engine = GradeEngine()
        let swatch = CIImage(color: CIColor(red: 0.45, green: 0.50, blue: 0.55))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        var baked = grade
        baked.picture = effective
        baked.shotGrades.resetAll()
        let viaOwner = Self.sampleRGB(engine.render(swatch, with: grade, pictureOwner: shotID), context: engine.context)
        let viaBaked = Self.sampleRGB(engine.render(swatch, with: baked), context: engine.context)
        #expect(abs(viaOwner.r - viaBaked.r) <= 1)
        #expect(abs(viaOwner.g - viaBaked.g) <= 1)
        #expect(abs(viaOwner.b - viaBaked.b) <= 1)
    }

    @Test func personalAutoBiasIsPreservedAndAppliedBeforeShotDelta() throws {
        var grade = Grade()
        grade.autoMode = .auto
        grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1)
        let bias = try AutoBias(offsets: [.exposure: 0.75, .warmth: 0.4])
        grade.autoBias = bias
        grade.picture.exposure = 0.5
        grade.picture.warmth = 0.8

        let shotID = try #require(grade.timeline.keptSectionIDs.first)
        // Warmth: base 0.8 + bias 0.4 -> clamps to 1.0, then shot delta -0.5 -> 0.5 (distinct from (0.8 - 0.5) + 0.4 = 0.7!)
        let delta = try ShotPictureDelta(offsets: [.exposure: -0.25, .warmth: -0.5])
        try grade.shotGrades.setPictureDelta(delta, for: shotID)

        let effectiveWithBias = grade.effectivePicture(for: shotID, includeAutoBias: true)
        #expect(abs(effectiveWithBias.exposure - 1.0) < 1e-12)
        #expect(abs(effectiveWithBias.warmth - 0.5) < 1e-12)
        #expect(grade.autoBias == bias)

        // resolvingShotPicture bakes the exact same order and preserves original grade.autoBias untouched.
        let resolved = grade.resolvingShotPicture(for: shotID)
        #expect(abs(resolved.picture.exposure - 1.0) < 1e-12)
        #expect(abs(resolved.picture.warmth - 0.5) < 1e-12)
        #expect(resolved.autoBias == nil)
        #expect(resolved.shotGrades.isEmpty)
        #expect(grade.autoBias == bias)

        // Render parity between GradeEngine.render(pictureOwner:) and resolvingShotPicture.
        let engine = GradeEngine()
        let swatch = CIImage(color: CIColor(red: 0.42, green: 0.48, blue: 0.52))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let direct = Self.sampleRGB(engine.render(swatch, with: grade, pictureOwner: shotID), context: engine.context)
        let baked = Self.sampleRGB(engine.render(swatch, with: resolved), context: engine.context)
        #expect(abs(direct.r - baked.r) <= 1)
        #expect(abs(direct.g - baked.g) <= 1)
        #expect(abs(direct.b - baked.b) <= 1)
    }

    // MARK: - Split, batch split, freeze inheritance, delete & reset

    @Test func handAndBatchSplitsInheritOverridesWithoutVisualJump() throws {
        var grade = Grade()
        let firstID = try #require(grade.timeline.keptSectionIDs.first)
        let firstDelta = try ShotPictureDelta(offsets: [.exposure: 0.65, .warmth: -0.35])
        try grade.shotGrades.setPictureDelta(firstDelta, for: firstID)

        // Hand split at 2.0s of a 6.0s clip -> child inherits parent's delta cleanly.
        let handSplit = grade.splitTimeline(at: 2.0, sourceDuration: 6.0)
        let secondID = try #require(handSplit)
        #expect(secondID != firstID)
        #expect(grade.shotGrades.pictureDelta(for: firstID) == firstDelta)
        #expect(grade.shotGrades.pictureDelta(for: secondID) == firstDelta)

        // Mutating the second shot does not alter the first shot.
        let secondDelta = try ShotPictureDelta(offsets: [.exposure: -0.8, .saturation: 0.4])
        try grade.shotGrades.setPictureDelta(secondDelta, for: secondID)
        #expect(grade.shotGrades.pictureDelta(for: firstID) == firstDelta)
        #expect(grade.shotGrades.pictureDelta(for: secondID) == secondDelta)

        // Batch-style multiple splits synced atomically via TimelineEdits.syncShotGrades:
        // split inside first section (1.0s) and inside second section (4.0s).
        let beforeBatch = grade.timeline
        var afterBatch = beforeBatch
        let firstBatchSplit = afterBatch.split(at: CMTime(value: 1, timescale: 1),
                                               sourceDuration: CMTime(value: 6, timescale: 1))
        let firstChild = try #require(firstBatchSplit)
        let secondBatchSplit = afterBatch.split(at: CMTime(value: 4, timescale: 1),
                                                sourceDuration: CMTime(value: 6, timescale: 1))
        let secondChild = try #require(secondBatchSplit)
        grade.timeline = afterBatch
        TimelineEdits.syncShotGrades(&grade.shotGrades, from: beforeBatch, to: afterBatch)

        #expect(grade.shotGrades.pictureDelta(for: firstID) == firstDelta)
        #expect(grade.shotGrades.pictureDelta(for: firstChild) == firstDelta)
        #expect(grade.shotGrades.pictureDelta(for: secondID) == secondDelta)
        #expect(grade.shotGrades.pictureDelta(for: secondChild) == secondDelta)
    }

    @Test func freezeInducedSplitInheritsOverrideAndHoldUsesOwningSectionID() throws {
        var grade = Grade()
        let firstID = try #require(grade.timeline.keptSectionIDs.first)
        let delta = try ShotPictureDelta(offsets: [.exposure: 0.9, .contrast: 0.25])
        try grade.shotGrades.setPictureDelta(delta, for: firstID)

        let sourceDuration = CMTime(value: 4, timescale: 1)
        let insertedHoldID = grade.insertTimelineFreezeFrame(
            at: CMTime(value: 1, timescale: 1),
            duration: CMTime(value: 2, timescale: 1),
            sourceDuration: sourceDuration
        )
        let holdID = try #require(insertedHoldID)

        let segments = grade.timeline.segments(sourceDuration: sourceDuration)
        #expect(segments.count == 3)
        let lead = segments[0]
        let freeze = segments[1]
        let tail = segments[2]

        // An interior freeze split attaches the hold to the newly created trailing section (owner + 1).
        #expect(!lead.isFreeze && !lead.isGap)
        #expect(freeze.isFreeze)
        #expect(!tail.isFreeze && !tail.isGap)
        #expect(freeze.id == holdID)
        #expect(freeze.sectionID == tail.sectionID)
        #expect(freeze.id != freeze.sectionID)
        #expect(tail.sectionID != lead.sectionID)

        // Before changing either section, both lead and trailing sections inherit the pre-split override.
        #expect(grade.shotGrades.pictureDelta(for: lead.sectionID) == delta)
        #expect(grade.shotGrades.pictureDelta(for: tail.sectionID) == delta)
        #expect(grade.shotGrades[holdID] == nil)

        // Assign distinct lead and trailing overrides; the hold follows the trailing section, never holdID.
        let leadDelta = try ShotPictureDelta(offsets: [.exposure: -0.6, .warmth: -0.4])
        let tailDelta = try ShotPictureDelta(offsets: [.exposure: 1.4, .contrast: 0.5])
        try grade.shotGrades.setPictureDelta(leadDelta, for: lead.sectionID)
        try grade.shotGrades.setPictureDelta(tailDelta, for: tail.sectionID)

        #expect(grade.shotGrades.pictureDelta(for: lead.sectionID) == leadDelta)
        #expect(grade.shotGrades.pictureDelta(for: tail.sectionID) == tailDelta)
        #expect(grade.shotGrades[holdID] == nil)

        // Frame owner resolution during the hold returns the trailing sectionID (NOT lead.sectionID or holdID).
        let midLead = CMTime(value: 1, timescale: 2)
        let holdStart = CMTime(value: 1, timescale: 1)
        let midHold = CMTime(value: 2, timescale: 1)
        let streamHoldOwner = ShotFrameOwner.sectionID(at: midHold, in: segments, mode: .stream)
        let pointHoldOwner = ShotFrameOwner.sectionID(at: midHold, in: segments, mode: .point)
        #expect(ShotFrameOwner.sectionID(at: midLead, in: segments, mode: .stream) == lead.sectionID)
        #expect(ShotFrameOwner.sectionID(at: holdStart, in: segments, mode: .stream) == tail.sectionID)
        #expect(streamHoldOwner == tail.sectionID)
        #expect(pointHoldOwner == tail.sectionID)
        #expect(streamHoldOwner != holdID)
        #expect(pointHoldOwner != holdID)

        // The hold resolves to the trailing section's override, not lead's and never its display hold ID.
        #expect(grade.shotGrades.pictureDelta(for: streamHoldOwner) == tailDelta)
        #expect(grade.shotGrades.pictureDelta(for: holdID) == nil)
        let holdPicture = grade.effectivePicture(for: streamHoldOwner)
        let tailPicture = grade.effectivePicture(for: tail.sectionID)
        let leadPicture = grade.effectivePicture(for: lead.sectionID)
        #expect(holdPicture == tailPicture)
        #expect(holdPicture != leadPicture)
        #expect(abs(holdPicture.exposure - 1.4) < 1e-12)
        #expect(abs(holdPicture.contrast - 0.5) < 1e-12)
        #expect(grade.effectivePicture(for: holdID) == grade.picture)

        // At exact start of trailing section (1s + 2s = 3s), incoming tail section owns the cut.
        let tailStart = CMTime(value: 3, timescale: 1)
        #expect(ShotFrameOwner.sectionID(at: tailStart, in: segments, mode: .stream) == tail.sectionID)
    }

    @Test func deletePrunesOverridesAndResetClearsAll() throws {
        var grade = Grade()
        let firstID = try #require(grade.timeline.keptSectionIDs.first)
        let secondSplit = grade.splitTimeline(at: 2.0, sourceDuration: 6.0)
        let secondID = try #require(secondSplit)
        let thirdSplit = grade.splitTimeline(at: 4.0, sourceDuration: 6.0)
        let thirdID = try #require(thirdSplit)

        let delta1 = try ShotPictureDelta(offsets: [.exposure: 0.4])
        let delta2 = try ShotPictureDelta(offsets: [.warmth: 0.5])
        let delta3 = try ShotPictureDelta(offsets: [.contrast: -0.3])
        try grade.shotGrades.setPictureDelta(delta1, for: firstID)
        try grade.shotGrades.setPictureDelta(delta2, for: secondID)
        try grade.shotGrades.setPictureDelta(delta3, for: thirdID)

        // Delete middle shot (leaving gap): prunes secondID, preserves firstID and thirdID.
        grade.timeline.rippleDelete = false
        let deletedMiddle = grade.deleteTimelineSegment(id: secondID, sourceDuration: 6.0)
        #expect(deletedMiddle)
        #expect(grade.shotGrades.pictureDelta(for: firstID) == delta1)
        #expect(grade.shotGrades.pictureDelta(for: secondID) == nil)
        #expect(grade.shotGrades.pictureDelta(for: thirdID) == delta3)

        // Explicit single-shot reset clears only firstID.
        grade.shotGrades.reset(sectionID: firstID)
        #expect(grade.shotGrades.pictureDelta(for: firstID) == nil)
        #expect(grade.shotGrades.pictureDelta(for: thirdID) == delta3)

        // Resetting the timeline clears all per-shot overrides atomically.
        grade.resetTimeline()
        #expect(!grade.timeline.hasEdits)
        #expect(grade.shotGrades.isEmpty)
    }

    // MARK: - Boundary ownership: interior cuts, gaps, exact end

    @Test func exactEndInteriorCutAndGapBoundaryOwnership() throws {
        let duration = CMTime(value: 6, timescale: 1)
        var timeline = TimelineEdits()
        timeline.rippleDelete = false
        let secondSplit = timeline.split(at: CMTime(value: 2, timescale: 1), sourceDuration: duration)
        let secondID = try #require(secondSplit)
        let thirdSplit = timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: duration)
        let thirdID = try #require(thirdSplit)
        let firstID = try #require(timeline.keptSectionIDs.subtracting([secondID, thirdID]).first)

        // Split-only first: [0, 2) -> firstID, [2, 4) -> secondID, [4, 6) -> thirdID.
        let splitOnly = timeline.segments(sourceDuration: duration)
        #expect(ShotFrameOwner.sectionID(at: CMTime.zero, in: splitOnly, mode: .stream) == firstID)
        // Incoming section owns interior cuts.
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: 2, timescale: 1), in: splitOnly, mode: .stream) == secondID)
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: 4, timescale: 1), in: splitOnly, mode: .point) == thirdID)
        // Exact end: stream excludes exact end, point pins to the final displayed frame.
        #expect(ShotFrameOwner.sectionID(at: duration, in: splitOnly, mode: .stream) == nil)
        #expect(ShotFrameOwner.sectionID(at: duration, in: splitOnly, mode: .point) == thirdID)
        #expect(ShotFrameOwner.sectionID(at: duration.seconds, in: splitOnly, mode: .stream) == nil)
        #expect(ShotFrameOwner.sectionID(at: duration.seconds, in: splitOnly, mode: .point) == thirdID)
        // Negative / beyond end return nil in both modes.
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: -1, timescale: 30), in: splitOnly, mode: .point) == nil)
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: 7, timescale: 1), in: splitOnly, mode: .point) == nil)

        // Delete middle shot as gap: [2, 4) has no owner.
        var withMiddleGap = timeline
        let deletedMiddle = withMiddleGap.delete(segmentID: secondID, sourceDuration: duration.seconds)
        #expect(deletedMiddle)
        let middleGapSegments = withMiddleGap.segments(sourceDuration: duration)
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: 2, timescale: 1), in: middleGapSegments, mode: .stream) == nil)
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: 3, timescale: 1), in: middleGapSegments, mode: .point) == nil)
        #expect(ShotFrameOwner.sectionID(at: CMTime(value: 4, timescale: 1), in: middleGapSegments, mode: .stream) == thirdID)

        // Delete final shot as gap: exact end returns nil even in .point mode.
        var withTrailingGap = timeline
        let deletedTrailing = withTrailingGap.delete(segmentID: thirdID, sourceDuration: duration.seconds)
        #expect(deletedTrailing)
        let trailingGapSegments = withTrailingGap.segments(sourceDuration: duration)
        #expect(ShotFrameOwner.sectionID(at: duration, in: trailingGapSegments, mode: .point) == nil)
        #expect(ShotFrameOwner.sectionID(at: duration.seconds, in: trailingGapSegments, mode: .point) == nil)
    }

    // MARK: - Optional coding, validation & AutomationWorkflow v8/v9 replay

    @Test func automationWorkflowExactReplayAndLegacyCompatibility() throws {
        // Record a split at 2.0s + manual shot delta on the second shot -> version 9 workflow.
        var split = Grade()
        let splitID = split.splitTimeline(at: 2.0, sourceDuration: 6.0)
        let secondID = try #require(splitID)
        let splitStep = try #require(try AutomationStep.capture(before: Grade(), after: split, title: "Split"))

        var graded = split
        let secondDelta = try ShotPictureDelta(offsets: [.exposure: 0.7, .warmth: -0.3])
        try graded.shotGrades.setPictureDelta(secondDelta, for: secondID)
        let shotStep = try #require(try AutomationStep.capture(before: split, after: graded, title: "Grade Shot 2"))

        let workflow = AutomationWorkflow(name: "Split & Shot Grade", steps: [splitStep, shotStep])
        #expect(workflow.version == 9)
        let encoded = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        #expect(decoded.id == workflow.id)
        #expect(decoded.version == 9)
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

        // Legacy split workflow (v1) replayed on a clip with an existing shot grade carries the override across the split.
        let legacySplitWorkflow = AutomationWorkflow(name: "Legacy Split", steps: [splitStep])
        #expect(legacySplitWorkflow.version == 1)
        var targetWithOverride = Grade()
        let baseID = try #require(targetWithOverride.timeline.keptSectionIDs.first)
        let existingDelta = try ShotPictureDelta(offsets: [.contrast: 0.45])
        try targetWithOverride.shotGrades.setPictureDelta(existingDelta, for: baseID)
        let carried = try legacySplitWorkflow.prepared(availableStyles: [:])
            .apply(to: targetWithOverride, isVideo: true, sourceDuration: 6.0)
        let carriedSegments = carried.timeline.segments(sourceDuration: CMTime(value: 6, timescale: 1))
        #expect(carriedSegments.count == 2)
        #expect(carried.shotGrades.pictureDelta(for: carriedSegments[0].sectionID) == existingDelta)
        #expect(carried.shotGrades.pictureDelta(for: carriedSegments[1].sectionID) == existingDelta)

        // A mislabelled v8 workflow carrying shotGrades is rejected on validate().
        var forgedObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        forgedObject["version"] = 8
        let forgedData = try JSONSerialization.data(withJSONObject: forgedObject)
        let forgedWorkflow = try JSONDecoder().decode(AutomationWorkflow.self, from: forgedData)
        #expect(throws: Error.self) { try forgedWorkflow.validate() }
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
    }

    // MARK: - Coalescing keys, gesture boundaries, unipolar deltas, carrier gap & MultiPreviewCell parity

    @Test func unipolarControlsAcceptNegativeDeltasAndRoundTrip() throws {
        let unipolar: [ShotPictureDelta.Control] = [.definition, .noiseReduction, .sharpness, .vignette]
        for control in unipolar {
            #expect(control.range == 0...1)
            #expect(control.deltaRange == -1...1)
            #expect(control.accepts(-1.0))
            #expect(control.accepts(1.0))
            #expect(!control.accepts(-1.01))
            #expect(!control.accepts(1.01))
            #expect(throws: Error.self) { _ = try ShotPictureDelta(offsets: [control: -1.01]) }
            #expect(throws: Error.self) { _ = try ShotPictureDelta(offsets: [control: 1.01]) }
        }

        var clip = PictureAdjustments()
        clip.definition = 0.4
        clip.noiseReduction = 0.6
        clip.sharpness = 0.2
        clip.vignette = 0.5

        let delta = try ShotPictureDelta(offsets: [
            .definition: -0.7,      // 0.4 - 0.7 -> clamps to 0.0
            .noiseReduction: -0.25, // 0.6 - 0.25 -> 0.35
            .sharpness: -1.0,       // 0.2 - 1.0 -> clamps to 0.0
            .vignette: -0.15,       // 0.5 - 0.15 -> 0.35
        ])
        let applied = delta.applying(to: clip)
        #expect(applied.definition == 0.0)
        #expect(abs(applied.noiseReduction - 0.35) < 1e-12)
        #expect(applied.sharpness == 0.0)
        #expect(abs(applied.vignette - 0.35) < 1e-12)

        // JSON round-trip preserves negative deltas on all unipolar controls.
        let encoded = try JSONEncoder().encode(delta)
        let decoded = try JSONDecoder().decode(ShotPictureDelta.self, from: encoded)
        #expect(decoded == delta)
    }

    @Test func multiPreviewCellShotAndGapParity() throws {
        // MultiPreviewCell shot parity vs ViewerSurface.legacy.output(ViewerRenderFrame(...)).
        let engine = GradeEngine()
        let size = CGSize(width: 32, height: 18)
        let bounds = CGRect(origin: .zero, size: size)
        let swatch = CIImage(color: CIColor(red: 0.48, green: 0.50, blue: 0.52)).cropped(to: bounds)

        var grade = Grade()
        grade.picture.exposure = 0.25
        grade.picture.sharpness = 0.5
        grade.autoMode = .auto
        grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1)
        grade.autoBias = try AutoBias(offsets: [.warmth: 0.3])
        let overriddenID = try #require(grade.timeline.keptSectionIDs.first)
        let untouchedRaw = grade.splitTimeline(at: 1.0, sourceDuration: 2.0)
        let untouchedID = try #require(untouchedRaw)
        try grade.shotGrades.setPictureDelta(
            try ShotPictureDelta(offsets: [.exposure: 0.65, .warmth: -0.45, .sharpness: -0.4]),
            for: overriddenID
        )

        for owner in [overriddenID, untouchedID] {
            let cellImage = MultiPreviewCell.image(
                for: .init(source: swatch, grade: grade.resolvingShotPicture(for: owner),
                           time: 0.5, size: size, highQuality: true, viewing: .standard),
                using: engine
            )
            let viewerFrame = ViewerRenderFrame(
                source: swatch, grade: grade, time: 0.5, bounds: bounds,
                zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil, pictureOwner: owner
            ).image(using: engine)
            let viewerImage = ViewerSurface.legacy.output(
                viewerFrame, sourceIsHDR: false, exportPlan: nil, headroom: 1, viewing: .standard
            ).image
            let cellRGB = Self.sampleRGB(cellImage, context: engine.context)
            let viewerRGB = Self.sampleRGB(viewerImage, context: engine.context)
            #expect(abs(cellRGB.r - viewerRGB.r) <= 1)
            #expect(abs(cellRGB.g - viewerRGB.g) <= 1)
            #expect(abs(cellRGB.b - viewerRGB.b) <= 1)
        }

        // Gap parity: black pixels on both MultiPreviewCell and ViewerSurface.
        let black = CIImage(color: .black).cropped(to: bounds)
        let multiGap = MultiPreviewCell.image(
            for: .init(source: black, grade: grade, time: 0.5, size: size, isGap: true,
                       highQuality: true, viewing: .standard),
            using: engine
        )
        let viewerGapFrame = ViewerRenderFrame(
            source: black, grade: MultiPreviewCell.gapGrade(grade), time: 0.5, bounds: bounds,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil, pictureOwner: nil
        ).image(using: engine)
        let viewerGap = ViewerSurface.legacy.output(
            viewerGapFrame, sourceIsHDR: false, exportPlan: nil, headroom: 1, viewing: .standard
        ).image
        let multiGapRGB = Self.sampleRGB(multiGap, context: engine.context)
        let viewerGapRGB = Self.sampleRGB(viewerGap, context: engine.context)
        #expect(multiGapRGB == (0, 0, 0))
        #expect(viewerGapRGB == (0, 0, 0))
    }

    @Test func automationV9CoalescedDragAndResetRoundTripReplay() throws {
        var split = Grade()
        let secondRaw = split.splitTimeline(at: 2.0, sourceDuration: 6.0)
        let secondID = try #require(secondRaw)
        let splitStep = try #require(try AutomationStep.capture(before: Grade(), after: split, title: "Split"))

        // Multi-step slider drag collapsed into one v9 AutomationStep (before: split -> after: finalDrag).
        var finalDrag = split
        let finalDelta = try ShotPictureDelta(offsets: [.exposure: 0.85, .definition: -0.35])
        try finalDrag.shotGrades.setPictureDelta(finalDelta, for: secondID)
        let dragStep = try #require(try AutomationStep.capture(
            before: split,
            after: finalDrag,
            title: "Adjust Shot Picture"
        ))

        // Discrete reset step clears the shot override back to nil.
        var afterReset = finalDrag
        afterReset.shotGrades.reset(sectionID: secondID)
        let resetStep = try #require(try AutomationStep.capture(
            before: finalDrag,
            after: afterReset,
            title: "Reset Shot Picture"
        ))

        let dragOnlyWorkflow = AutomationWorkflow(name: "Shot Drag", steps: [splitStep, dragStep])
        let dragAndResetWorkflow = AutomationWorkflow(name: "Shot Drag & Reset", steps: [splitStep, dragStep, resetStep])
        #expect(dragOnlyWorkflow.version == 9)
        #expect(dragAndResetWorkflow.version == 9)

        let decodedDrag = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(dragOnlyWorkflow))
        let decodedFull = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(dragAndResetWorkflow))
        try decodedDrag.validate()
        try decodedFull.validate()

        let replayedDrag = try decodedDrag.prepared(availableStyles: [:])
            .apply(to: Grade(), isVideo: true, sourceDuration: 6.0)
        let dragSegments = replayedDrag.timeline.segments(sourceDuration: CMTime(value: 6, timescale: 1))
        #expect(dragSegments.count == 2)
        #expect(replayedDrag.shotGrades.pictureDelta(for: dragSegments[0].sectionID) == nil)
        #expect(replayedDrag.shotGrades.pictureDelta(for: dragSegments[1].sectionID) == finalDelta)

        let replayedFull = try decodedFull.prepared(availableStyles: [:])
            .apply(to: Grade(), isVideo: true, sourceDuration: 6.0)
        #expect(replayedFull.shotGrades.isEmpty)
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

    private static func sampleRGB(_ image: CIImage, context: CIContext) -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let rect = CGRect(x: floor(image.extent.midX), y: floor(image.extent.midY), width: 1, height: 1)
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: rect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }
}
