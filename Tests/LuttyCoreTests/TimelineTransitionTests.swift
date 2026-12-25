import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineTransitionTests {
    private static func seconds(_ value: Int64, scale: CMTimeScale = 600) -> CMTime {
        CMTime(value: value * Int64(scale), timescale: scale)
    }

    private static func makeCIContext() -> CIContext {
        CIContext(options: GradeEngine.contextOptions)
    }

    private static func renderRGBAf(_ image: CIImage, extent: CGRect, context: CIContext) -> [Float] {
        let width = Int(extent.width)
        let height = Int(extent.height)
        var pixels = [Float](repeating: .nan, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        pixels.withUnsafeMutableBytes { raw in
            context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: width * 4 * MemoryLayout<Float>.stride,
                bounds: extent,
                format: .RGBAf,
                colorSpace: colorSpace
            )
        }
        return pixels
    }

    private static func pixel(atX x: Int, y: Int, width: Int, in rgba: [Float]) -> (r: Float, g: Float, b: Float, a: Float) {
        let i = (y * width + x) * 4
        return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3])
    }

    // MARK: - Handle Clamping

    @Test func handleClampingDistinguishesInteriorSplitShortSectionsAndClipEdges() throws {
        // 1. Interior split at t = 5.0 s inside a 10.0 s clip has 5 s tail handle on outgoing and 5 s head handle on incoming.
        var interior = TimelineEdits()
        let split5 = interior.split(at: 5.0, sourceDuration: 10.0)
        let secondID = try #require(split5)
        interior.setTransition(TimelineTransition(incomingSectionID: secondID, kind: .dissolve, duration: 1.0))

        let interiorResolved = interior.resolvedTransitions(sourceDuration: 10.0)
        #expect(interiorResolved.count == 1)
        let span = try #require(interiorResolved.first)
        #expect(span.incomingSectionID == secondID)
        #expect(abs(span.joinEditedTime - 5.0) < 1e-6)
        #expect(abs(span.effectiveDuration - 1.0) < 1e-6)
        #expect(abs(span.effectiveAudioCrossfade - 1.0) < 1e-6)
        #expect(!span.wasClampedByHandles)

        // 2. Short section clamps effective duration to 0.45 * min(out, in).
        var shortEdits = TimelineEdits()
        let splitShort = shortEdits.split(at: 0.40, sourceDuration: 10.0)
        let shortSecond = try #require(splitShort)
        shortEdits.setTransition(TimelineTransition(incomingSectionID: shortSecond, kind: .dissolve, duration: 1.0))
        let shortSpan = try #require(shortEdits.resolvedTransitions(sourceDuration: 10.0).first)
        #expect(abs(shortSpan.effectiveDuration - 0.18) < 1e-6)
        #expect(shortSpan.wasClampedByHandles)

        // 3. Zero-handle clip boundary (outgoing ends right at sourceDuration) clamps to 0.
        let outEdge = TimelineSegment(
            id: UUID(),
            kind: .clip,
            startTime: .zero,
            endTime: Self.seconds(5),
            sourceStartTime: Self.seconds(5),
            sourceEndTime: Self.seconds(10)
        )
        let inNormal = TimelineSegment(
            id: UUID(),
            kind: .clip,
            startTime: Self.seconds(5),
            endTime: Self.seconds(10),
            sourceStartTime: Self.seconds(2),
            sourceEndTime: Self.seconds(7)
        )
        let edgeSpan = ResolvedTransitionSpan.resolve(
            transition: TimelineTransition(incomingSectionID: inNormal.id, kind: .dissolve, duration: 0.5),
            outgoing: outEdge,
            incoming: inNormal,
            sourceDuration: 10.0
        )
        #expect(edgeSpan.effectiveDuration == 0.0)
        #expect(edgeSpan.wasClampedByHandles)
        #expect(edgeSpan.maximumDuration == 0)

        // 4. Retimed outgoing (2x speed) halves its edited tail handle.
        let fastRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let fastOut = TimelineSegment(
            id: UUID(),
            kind: .clip,
            rationalRate: fastRate,
            startTime: .zero,
            endTime: Self.seconds(4),
            sourceStartTime: Self.seconds(1),
            sourceEndTime: Self.seconds(9) // 1.0 s source tail -> 0.5 s edited tail handle -> max 1.0 s full duration
        )
        let normalIn = TimelineSegment(
            id: UUID(),
            kind: .clip,
            startTime: Self.seconds(4),
            endTime: Self.seconds(8),
            sourceStartTime: Self.seconds(4),
            sourceEndTime: Self.seconds(8)
        )
        let retimedSpan = ResolvedTransitionSpan.resolve(
            transition: TimelineTransition(incomingSectionID: normalIn.id, kind: .dissolve, duration: 1.5),
            outgoing: fastOut,
            incoming: normalIn,
            sourceDuration: 10.0
        )
        #expect(abs(retimedSpan.effectiveDuration - 1.0) < 1e-6)
        #expect(abs(retimedSpan.maximumDuration - 1.0) < 1e-6)
        #expect(retimedSpan.wasClampedByHandles)

        // 5. An explicit independent audio crossfade shortened by handles flags `wasClampedByHandles` even when the video transition fits.
        let independentAudioSpan = ResolvedTransitionSpan.resolve(
            transition: TimelineTransition(
                incomingSectionID: normalIn.id,
                kind: .dissolve,
                duration: 0.4,
                audioCrossfadeDuration: 1.5
            ),
            outgoing: fastOut,
            incoming: normalIn,
            sourceDuration: 10.0
        )
        #expect(abs(independentAudioSpan.effectiveDuration - 0.4) < 1e-6)
        #expect(abs(independentAudioSpan.effectiveAudioCrossfade - 1.0) < 1e-6)
        #expect(independentAudioSpan.wasClampedByHandles)
    }

    // MARK: - Pruning & AutomationChange

    @Test func pruningOnDeleteGapResetAndAutomationReplay() throws {
        let sourceDuration = 12.0
        var edits = TimelineEdits()
        let splitMid = edits.split(at: 4.0, sourceDuration: sourceDuration)
        let midID = try #require(splitMid)
        let splitTail = edits.split(at: 8.0, sourceDuration: sourceDuration)
        let tailID = try #require(splitTail)
        let firstID = try #require(edits.segments(sourceDuration: sourceDuration).first?.id)

        // First visible section cannot host an incoming cut transition.
        edits.setTransition(TimelineTransition(incomingSectionID: firstID, kind: .dissolve, duration: 0.5))
        #expect(!edits.hasTransitions)

        edits.setTransition(TimelineTransition(incomingSectionID: midID, kind: .slide, duration: 0.5))
        edits.setTransition(TimelineTransition(incomingSectionID: tailID, kind: .wipe, duration: 0.6))
        #expect(edits.transitions.count == 2)

        // Turning `midID` into a gap prunes transitions touching the gap (`midID` and `tailID`).
        var gapped = edits
        gapped.rippleDelete = false
        let gapDeleted = gapped.delete(segmentID: midID, sourceDuration: sourceDuration)
        #expect(gapDeleted)
        #expect(gapped.transitions.isEmpty)

        // Ripple-deleting `midID` prunes `midID`'s transition while keeping `tailID`'s transition alive.
        var rippled = edits
        let rippleDeleted = rippled.delete(segmentID: midID, sourceDuration: sourceDuration)
        #expect(rippleDeleted)
        #expect(rippled.transition(forIncomingSectionID: midID) == nil)
        #expect(rippled.transition(forIncomingSectionID: tailID)?.kind == .wipe)

        // Audio-only split offset creates an active entry with duration 0, and clearing to 0 removes it.
        var splitOnly = TimelineEdits()
        let splitAtFive = splitOnly.split(at: 5.0, sourceDuration: 10.0)
        let second = try #require(splitAtFive)
        splitOnly.setAudioSplitOffset(-0.6, forIncomingSectionID: second)
        #expect(splitOnly.hasTransitions)
        #expect(splitOnly.transition(forIncomingSectionID: second)?.duration == 0.0)
        #expect(splitOnly.transition(forIncomingSectionID: second)?.audioSplitOffset == -0.6)
        splitOnly.setAudioSplitOffset(0.0, forIncomingSectionID: second)
        #expect(!splitOnly.hasTransitions)

        // AutomationChange captures and replays setTransition, setAudioSplitOffset, and clearTransition.
        var base = TimelineEdits()
        let baseSplit = base.split(at: 4.0, sourceDuration: sourceDuration)
        let baseSecond = try #require(baseSplit)
        var withTransition = base
        withTransition.setTransition(TimelineTransition(incomingSectionID: baseSecond, kind: .zoomCut, duration: 0.55))
        let setPatch = try #require(withTransition.automationChange(from: base, resetCuts: false))

        var replayed = TimelineEdits()
        let replayedSplit = replayed.split(at: 4.0, sourceDuration: sourceDuration)
        let replayedSecond = try #require(replayedSplit)
        try replayed.applyAutomationChange(setPatch, sourceDuration: sourceDuration)
        #expect(replayed.transition(forIncomingSectionID: replayedSecond)?.kind == .zoomCut)
        #expect(replayed.transition(forIncomingSectionID: replayedSecond)?.duration == 0.55)

        var withSplit = withTransition
        withSplit.setAudioSplitOffset(0.45, forIncomingSectionID: baseSecond)
        let splitPatch = try #require(withSplit.automationChange(from: withTransition, resetCuts: false))
        try replayed.applyAutomationChange(splitPatch, sourceDuration: sourceDuration)
        #expect(replayed.transition(forIncomingSectionID: replayedSecond)?.audioSplitOffset == 0.45)

        var cleared = withSplit
        cleared.clearTransition(forIncomingSectionID: baseSecond)
        let clearPatch = try #require(cleared.automationChange(from: withSplit, resetCuts: false))
        try replayed.applyAutomationChange(clearPatch, sourceDuration: sourceDuration)
        #expect(!replayed.hasTransitions)

        // Reset clears transitions too.
        edits.reset()
        #expect(edits.transitions.isEmpty)
        #expect(!edits.hasTransitions)
    }

    // MARK: - TimelineTimeMap 2-Branch Sampling

    @Test func timeMapEmitsWeightedDualBranchSamplesAndHandlePullsAcrossTransitionWindow() throws {
        let sourceDuration = Self.seconds(10)
        var edits = TimelineEdits()
        let split3 = edits.split(at: Self.seconds(3), sourceDuration: sourceDuration)
        let midID = try #require(split3)
        let split7 = edits.split(at: Self.seconds(7), sourceDuration: sourceDuration)
        let tailID = try #require(split7)
        let firstID = try #require(edits.segments(sourceDuration: sourceDuration).first?.id)
        let removedMid = edits.delete(segmentID: midID, sourceDuration: 10.0)
        #expect(removedMid)

        // Edited timeline: first [0, 3) from source [0, 3), tail [3, 6) from source [7, 10).
        // 1.0 s transition centred on join 3.0 s -> window [2.5, 3.5).
        edits.setTransition(TimelineTransition(incomingSectionID: tailID, kind: .dissolve, duration: 1.0))
        let map = edits.timeMap(sourceDuration: sourceDuration)
        #expect(map.editedDuration == Self.seconds(6))

        // Before transition window: single branch.
        #expect(map.activeTransition(atEditedTime: 2.0) == nil)
        let before = map.samples(atEditedTime: Self.seconds(2))
        #expect(before.count == 1)
        #expect(before[0].segmentID == firstID)
        #expect(before[0].weight == 1.0)

        // Inside first half (2.75 s -> progress 0.25): incoming pulls head handle 7.0 - 0.25 = 6.75 s.
        let tEarly = CMTime(value: 2_750, timescale: 1_000)
        let activeEarly = try #require(map.activeTransition(atEditedTime: tEarly))
        #expect(abs(activeEarly.progress - 0.25) < 1e-6)
        let earlySamples = map.samples(atEditedTime: tEarly)
        #expect(earlySamples.count == 2)
        #expect(earlySamples[0].segmentID == firstID)
        #expect(earlySamples[1].segmentID == tailID)
        #expect(abs(earlySamples[0].weight - 0.75) < 1e-6)
        #expect(abs(earlySamples[1].weight - 0.25) < 1e-6)
        #expect(abs(earlySamples[0].sourceTime.seconds - 2.75) < 1e-6)
        #expect(abs(earlySamples[1].sourceTime.seconds - 6.75) < 1e-6)
        #expect(map.primarySample(atEditedTime: tEarly)?.segmentID == firstID)

        // At exact midpoint (3.0 s -> progress 0.5): incoming wins ties.
        let midSamples = map.samples(atEditedTime: Self.seconds(3))
        #expect(midSamples.count == 2)
        #expect(abs(midSamples[0].weight - 0.5) < 1e-6)
        #expect(abs(midSamples[1].weight - 0.5) < 1e-6)
        #expect(map.primarySample(atEditedTime: Self.seconds(3))?.segmentID == tailID)

        // Inside second half (3.25 s -> progress 0.75): outgoing pulls tail handle 3.0 + 0.25 = 3.25 s.
        let tLate = CMTime(value: 3_250, timescale: 1_000)
        let lateSamples = map.samples(atEditedTime: tLate)
        #expect(lateSamples.count == 2)
        #expect(abs(lateSamples[0].weight - 0.25) < 1e-6)
        #expect(abs(lateSamples[1].weight - 0.75) < 1e-6)
        #expect(abs(lateSamples[0].sourceTime.seconds - 3.25) < 1e-6)
        #expect(abs(lateSamples[1].sourceTime.seconds - 7.25) < 1e-6)
        #expect(map.primarySample(atEditedTime: tLate)?.segmentID == tailID)

        // At/after window end (3.5 s): back to single branch on incoming.
        let tEnd = CMTime(value: 3_500, timescale: 1_000)
        #expect(map.activeTransition(atEditedTime: tEnd) == nil)
        let after = map.samples(atEditedTime: tEnd)
        #expect(after.count == 1)
        #expect(after[0].segmentID == tailID)
        #expect(after[0].weight == 1.0)
    }

    // MARK: - TransitionCompositor (All 9 Kinds)

    @Test func transitionCompositorRendersAllNineKindsWithinCanvasExtent() {
        let context = Self.makeCIContext()
        let extent = CGRect(x: 0, y: 0, width: 64, height: 36)
        let outgoing = CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1.0)).cropped(to: extent)
        let incoming = CIImage(color: CIColor(red: 0.9, green: 0.7, blue: 0.15, alpha: 1.0)).cropped(to: extent)

        let outPixels = Self.renderRGBAf(outgoing, extent: extent, context: context)
        let inPixels = Self.renderRGBAf(incoming, extent: extent, context: context)
        let sectionID = UUID()

        for kind in TimelineTransitionKind.allCases {
            let transition = TimelineTransition(
                incomingSectionID: sectionID,
                kind: kind,
                duration: 0.5,
                direction: .right,
                feather: 0.15
            )

            // progress = 0.0 matches outgoing exactly.
            let atZero = TransitionCompositor.composite(
                outgoing: outgoing,
                incoming: incoming,
                transition: transition,
                progress: 0.0,
                canvasExtent: extent
            )
            #expect(atZero.extent == extent)
            let zeroPixels = Self.renderRGBAf(atZero, extent: extent, context: context)
            #expect(abs(zeroPixels[0] - outPixels[0]) < 1e-4)
            #expect(abs(zeroPixels[2] - outPixels[2]) < 1e-4)

            // progress = 1.0 matches incoming exactly.
            let atOne = TransitionCompositor.composite(
                outgoing: outgoing,
                incoming: incoming,
                transition: transition,
                progress: 1.0,
                canvasExtent: extent
            )
            #expect(atOne.extent == extent)
            let onePixels = Self.renderRGBAf(atOne, extent: extent, context: context)
            #expect(abs(onePixels[0] - inPixels[0]) < 1e-4)
            #expect(abs(onePixels[2] - inPixels[2]) < 1e-4)

            // progress = 0.5 produces finite, distinct RGBA pixels bounded strictly to canvasExtent.
            let atMid = TransitionCompositor.composite(
                outgoing: outgoing,
                incoming: incoming,
                transition: transition,
                progress: 0.5,
                canvasExtent: extent
            )
            #expect(atMid.extent == extent)
            let midPixels = Self.renderRGBAf(atMid, extent: extent, context: context)
            let allFinite = midPixels.allSatisfy(\.isFinite)
            #expect(allFinite)

            let center = Self.pixel(atX: 32, y: 18, width: 64, in: midPixels)
            let leftEdge = Self.pixel(atX: 4, y: 18, width: 64, in: midPixels)
            let rightEdge = Self.pixel(atX: 60, y: 18, width: 64, in: midPixels)

            switch kind {
            case .dissolve:
                // Linear-light midpoint equals 0.5 * (out + in).
                let expectedR = 0.5 * (outPixels[0] + inPixels[0])
                let expectedB = 0.5 * (outPixels[2] + inPixels[2])
                #expect(abs(center.r - expectedR) < 0.02)
                #expect(abs(center.b - expectedB) < 0.02)

            case .dipBlack:
                #expect(center.r < 0.02 && center.g < 0.02 && center.b < 0.02)

            case .dipWhite:
                #expect(center.r > 0.98 && center.g > 0.98 && center.b > 0.98)

            case .slide:
                // Direction `.right`: incoming slides in from left, outgoing pushed right.
                #expect(abs(leftEdge.r - inPixels[0]) < 0.03)
                #expect(abs(rightEdge.b - outPixels[2]) < 0.03)

            case .wipe:
                // Direction `.right`: incoming reveals left-to-right.
                #expect(abs(leftEdge.r - inPixels[0]) < 0.03)
                #expect(abs(rightEdge.b - outPixels[2]) < 0.03)

            case .whipBlur, .zoomCut:
                // Blended midpoint distinct from both pure outgoing and pure incoming.
                #expect(abs(center.r - outPixels[0]) > 0.05)
                #expect(abs(center.b - inPixels[2]) > 0.05)

            case .flash:
                // Warm/white bloom lifts linear luminance significantly above the base average.
                let avgR = 0.5 * (outPixels[0] + inPixels[0])
                #expect(center.r > avgR + 0.5)

            case .filmBurn:
                // Warm amber/red halation boosts red channel above average and warmer than blue.
                let avgR = 0.5 * (outPixels[0] + inPixels[0])
                #expect(center.r > avgR + 0.05)
                #expect(center.r > center.b)
            }
        }
    }
}
