import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MomentDetectorTests {
    private func seconds(_ value: Double) -> CMTime {
        TimelineEdits.roundedTime(value)
    }

    private func audioBundle(
        duration: Double,
        binDuration: Double = 0.5,
        speech: [Int: Float] = [:],
        laughter: [Int: Float] = [:],
        shout: [Int: Float] = [:],
        novelty: [Int: Float] = [:],
        noise: [Int: Float] = [:],
        gaps: [Double] = []
    ) -> MomentSignalBundle {
        let count = Int(ceil(duration / binDuration))
        func fill(_ map: [Int: Float]) -> [Float] {
            var arr = [Float](repeating: 0, count: count)
            for (i, v) in map where arr.indices.contains(i) { arr[i] = v }
            return arr
        }
        let audio = MomentAudioSignals(
            duration: duration,
            binDuration: binDuration,
            loudnessNovelty: fill(novelty),
            speech: fill(speech),
            laughter: fill(laughter),
            shout: fill(shout),
            noisePenalty: fill(noise),
            speechGapTimes: gaps
        )
        return MomentSignalBundle(duration: duration, binDuration: binDuration, audio: audio, visual: nil)
    }

    @Test func singleSoundPeakProducesAsymmetricDefaultRange() throws {
        // 30 s clip, single laughter peak at bin 20 (10.0–10.5 s, center 10.25 s).
        let bundle = audioBundle(duration: 30, laughter: [20: 0.9], novelty: [20: 0.8])
        let result = MomentDetector.detect(signals: bundle)
        #expect(result.suggested.count == 1)
        let moment = try #require(result.suggested.first)
        #expect(moment.origin == .auto && moment.state == .suggested)
        #expect(moment.reasons.contains(.laughter))
        // Asymmetric sound bias: ~2 s before peak (8.25 s) to ~3 s after peak (13.25 s).
        #expect(abs(moment.sourceTime.seconds - 10.25) < 0.01)
        #expect(abs(moment.sourceStart.seconds - 8.25) < 0.01)
        #expect(abs(moment.sourceEnd.seconds - 13.25) < 0.01)
        #expect(result.interest.momentCount == 1)
        #expect(result.interest.interest > 0.7)
        #expect(!result.interest.heatBins.isEmpty)
    }

    @Test func twoClosePeaksMergeWithCombinedReasons() throws {
        // 40 s clip, speech peak at bin 20 (10.25 s) and shout peak at bin 27 (13.75 s).
        // Default ranges [8.25..13.25] and [11.75..16.75] overlap (< 1.5 s gap) -> merge into one moment.
        let bundle = audioBundle(
            duration: 40,
            speech: [20: 0.85],
            shout: [27: 0.95],
            novelty: [20: 0.6, 27: 0.8]
        )
        let result = MomentDetector.detect(signals: bundle)
        #expect(result.suggested.count == 1)
        let merged = try #require(result.suggested.first)
        #expect(merged.reasons.contains(.speech))
        #expect(merged.reasons.contains(.shout))
        #expect(merged.sourceStart.seconds <= 8.5)
        #expect(merged.sourceEnd.seconds >= 16.0)
        // Winning peak is the higher-scoring shout at 13.75 s.
        #expect(abs(merged.sourceTime.seconds - 13.75) < 0.01)
    }

    @Test func longPlateauClampsAtTwelveSecondsAndTinyVisualSpikeExpandsToTwoSeconds() throws {
        // Long plateau: 20 s of continuous high speech (bins 10...50 = 5.0...25.5 s) in a 40 s clip.
        var plateauSpeech: [Int: Float] = [:]
        var plateauNovelty: [Int: Float] = [:]
        for bin in 10...50 {
            plateauSpeech[bin] = 0.9
            plateauNovelty[bin] = 0.7
        }
        let plateauBundle = audioBundle(duration: 40, speech: plateauSpeech, novelty: plateauNovelty)
        let plateauResult = MomentDetector.detect(signals: plateauBundle)
        #expect(!plateauResult.suggested.isEmpty)
        for moment in plateauResult.suggested {
            let span = (moment.sourceEnd - moment.sourceStart).seconds
            #expect(span <= 12.0 + 1e-6)
            #expect(span >= 2.0 - 1e-6)
        }

        // Tiny single-bin visual spike (0.5 s) in a 30 s visual-only clip -> expands to at least 2.0 s.
        let count = 60
        var motion = [Float](repeating: 0, count: count)
        var faces = [Float](repeating: 0, count: count)
        motion[24] = 0.95
        faces[24] = 0.8
        let visual = MomentVisualSignals(
            duration: 30,
            binDuration: 0.5,
            cameraInstability: [Float](repeating: 0, count: count),
            subjectMotion: motion,
            facePresence: faces,
            saliency: [Float](repeating: 0, count: count)
        )
        let visualResult = MomentDetector.detect(signals: MomentSignalBundle(duration: 30, visual: visual))
        #expect(visualResult.suggested.count == 1)
        let spike = try #require(visualResult.suggested.first)
        let span = (spike.sourceEnd - spike.sourceStart).seconds
        #expect(span >= 2.0 - 1e-6)
        #expect(spike.reasons.contains(.motion))
        #expect(spike.reasons.contains(.faces))
    }

    @Test func endsSnapToNearestSpeechGapWithinWindow() throws {
        // Peak at bin 20 (10.25 s) -> unsnapped [8.25..13.25].
        // Speech gaps at 7.90 (within 0.75 s of 8.25) and 13.60 (within 0.75 s of 13.25).
        let bundle = audioBundle(
            duration: 30,
            speech: [20: 0.9],
            novelty: [20: 0.7],
            gaps: [5.0, 7.90, 13.60, 18.0]
        )
        let result = MomentDetector.detect(signals: bundle)
        let moment = try #require(result.suggested.first)
        #expect(abs(moment.sourceStart.seconds - 7.90) < 0.01)
        #expect(abs(moment.sourceEnd.seconds - 13.60) < 0.01)
    }

    @Test func shortClipEmitsWholeClipWhenPassingThresholdAndNoneWhenBelow() throws {
        // 10 s clip (<= 15 s) with a strong peak -> whole-clip moment 0..<10.
        let passing = audioBundle(duration: 10, laughter: [8: 0.9], novelty: [8: 0.7])
        let passResult = MomentDetector.detect(signals: passing)
        #expect(passResult.suggested.count == 1)
        let whole = try #require(passResult.suggested.first)
        #expect(whole.sourceStart == .zero)
        #expect(abs(whole.sourceEnd.seconds - 10.0) < 0.01)

        // 10 s clip below threshold -> no suggestions.
        let quiet = audioBundle(duration: 10, speech: [8: 0.1], novelty: [8: 0.1])
        let quietResult = MomentDetector.detect(signals: quiet)
        #expect(quietResult.suggested.isEmpty)
        #expect(quietResult.interest.momentCount == 0 && quietResult.interest.interest == 0)
    }

    @Test func dismissedRangeOverFiftyPercentSuppressesSuggestionAndIDsAreDeterministic() throws {
        let bundle = audioBundle(duration: 30, laughter: [20: 0.9], novelty: [20: 0.8])
        let first = MomentDetector.detect(signals: bundle)
        let second = MomentDetector.detect(signals: bundle)
        let m1 = try #require(first.suggested.first)
        let m2 = try #require(second.suggested.first)
        #expect(m1.id == m2.id)

        // Dismiss a range covering > 50% of [8.25..13.25] (e.g., [9.0..12.5] = 3.5 s / 5.0 s = 70%).
        var committed = ClipMoments()
        let dismissed = try Moment(
            sourceTime: seconds(10.5),
            sourceStart: seconds(9.0),
            sourceEnd: seconds(12.5),
            origin: .auto,
            score: 0.8,
            reasons: [.laughter],
            state: .dismissed
        )
        try committed.upsert(dismissed)

        let suppressed = MomentDetector.detect(signals: bundle, committed: committed)
        #expect(suppressed.suggested.isEmpty)
        #expect(ClipMoments.resolve(committed: committed, suggested: first.suggested).isEmpty)

        // A kept moment also suppresses an overlapping suggestion in ClipMoments.resolve.
        var keptCommitted = ClipMoments()
        try keptCommitted.upsert(dismissed.withState(.kept))
        let resolved = ClipMoments.resolve(committed: keptCommitted, suggested: first.suggested)
        #expect(resolved.count == 1 && resolved[0].id == dismissed.id && resolved[0].state == .kept)
    }

    @Test func suggestedMomentProjectsThroughTimelineTimeMapAcrossCutsSpeedAndFreezes() throws {
        let duration = CMTime(value: 20, timescale: 1)
        var timeline = TimelineEdits()
        // Cut out [2..4], set remaining second section to 2x speed, and insert 1 s freeze at source 10.
        let cut1ID = timeline.split(at: seconds(2), sourceDuration: duration)
        let cut1 = try #require(cut1ID)
        let cut2ID = timeline.split(at: seconds(4), sourceDuration: duration)
        _ = try #require(cut2ID)
        let deleted = timeline.delete(segmentID: cut1, sourceDuration: duration.seconds)
        #expect(deleted)
        let segmentsAfterCut = timeline.segments(sourceDuration: duration)
        let secondClip = try #require(segmentsAfterCut.last)
        let doubleSpeed = try #require(RationalRate(numerator: 2, denominator: 1))
        let spedUp = timeline.setSpeed(segmentID: secondClip.id, rate: doubleSpeed, sourceDuration: duration)
        #expect(spedUp)
        let freezeID = timeline.insertFreezeFrame(at: seconds(10), duration: seconds(1), sourceDuration: duration)
        #expect(freezeID != nil)

        // Suggested moment spanning [8..12] crosses the 1 s freeze at source 10.
        // Source [4..10] at 2x -> edited [2..5], freeze at 10 -> edited [5..6], source [10..20] at 2x -> edited [6..11].
        // So source [8..10] -> edited [4..5] and source [10..12] -> edited [6..7].
        let suggested = try Moment(
            id: MomentDetector.deterministicID(sourceStart: seconds(8), sourceEnd: seconds(12), sourceTime: seconds(9)),
            sourceTime: seconds(9),
            sourceStart: seconds(8),
            sourceEnd: seconds(12),
            origin: .auto,
            score: 0.82,
            reasons: [.speech],
            state: .suggested
        )

        let projection = try suggested.projection(timeline: timeline, sourceDuration: duration)
        #expect(projection.time == CMTime(value: 9, timescale: 2)) // 4.5 s
        #expect(projection.fragments == [
            CMTime(value: 4, timescale: 1)..<CMTime(value: 5, timescale: 1),
            CMTime(value: 6, timescale: 1)..<CMTime(value: 7, timescale: 1),
        ])

        // Direct TimelineTimeMap check: includeFreezes: true includes the hold; includeFreezes: false splits across it.
        let timeMap = timeline.timeMap(sourceDuration: duration)
        let span = CMTimeRange(start: seconds(8), duration: seconds(4))
        let withFreeze = timeMap.visibleEditedRanges(forSourceRange: span)
        let withoutFreeze = timeMap.visibleEditedRanges(forSourceRange: span, includeFreezes: false)
        #expect(withFreeze.count == 1)
        #expect(withoutFreeze.count == 2)
    }

    @Test func timelineKeepOnlyMomentsHandlesScopesPreservesSpeedAndGuardsNoOp() throws {
        let duration = CMTime(value: 20, timescale: 1)
        let keptMoment = try Moment(
            sourceTime: seconds(3),
            sourceStart: seconds(2),
            sourceEnd: seconds(5),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept
        )
        let suggestedMoment = try Moment(
            sourceTime: seconds(12),
            sourceStart: seconds(10),
            sourceEnd: seconds(14),
            origin: .auto,
            score: 0.75,
            reasons: [.speech],
            state: .suggested
        )

        // Scope selection rules:
        #expect(TimelineEdits.sourceRanges(for: [keptMoment, suggestedMoment], scope: .kept).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [keptMoment, suggestedMoment], scope: .all).count == 2)
        #expect(TimelineEdits.sourceRanges(for: [keptMoment, suggestedMoment], scope: .auto).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [suggestedMoment], scope: .auto).count == 1)

        // Preserve speed rate inside retained spans!
        var retimed = TimelineEdits()
        let initialID = try #require(retimed.segments(sourceDuration: duration).first?.id)
        let twoX = try #require(RationalRate(numerator: 2, denominator: 1))
        let speedApplied = retimed.setSpeed(segmentID: initialID, rate: twoX, sourceDuration: duration)
        #expect(speedApplied)

        let changed = retimed.keepOnlyMoments([keptMoment, suggestedMoment], scope: .all, sourceDuration: duration)
        #expect(changed)
        let segs = retimed.segments(sourceDuration: duration)
        #expect(segs.count == 2)
        #expect(segs[0].sourceStart == 2 && segs[0].sourceEnd == 5 && segs[0].rationalRate == twoX)
        #expect(segs[1].sourceStart == 10 && segs[1].sourceEnd == 14 && segs[1].rationalRate == twoX)
        // Edited duration: (3 s + 4 s) / 2x = 3.5 s.
        #expect(abs((segs.last?.end ?? 0) - 3.5) < 1e-6)

        // Calling keepOnly again with the exact same ranges is a no-op.
        let changedAgain = retimed.keepOnlyMoments([keptMoment, suggestedMoment], scope: .all, sourceDuration: duration)
        #expect(!changedAgain)

        // Empty moments is a no-op.
        var fresh = TimelineEdits()
        let emptyChanged = fresh.keepOnly(sourceRanges: [], sourceDuration: duration)
        #expect(!emptyChanged)
        #expect(!fresh.hasEdits)
    }

    @Test func heatStripDownsamplingAndNaNResilience() {
        let noisy: [Float] = [.nan, .infinity, -0.5, 0.2, 0.9, 0.1, 1.5, 0.4]
        let strip = MomentHeatStrip.downsample(noisy, to: 4)
        #expect(strip.count == 4)
        #expect(strip.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(strip[0] == 0)
        #expect(strip[1] == 0.2)
        #expect(strip[2] == 0.9)
        #expect(strip[3] == 1.0)
    }

    @Test func peakCapSelectsTopScoringMomentsAndSanitizesNonFiniteAudio() throws {
        // 100 s clip -> peak cap is Int(100 / 20) + 3 = 8.
        // Place 12 well-separated peaks spaced 8 s apart (16 bins -> 3 s gap between 5 s sound windows > 1.5 s merge gap).
        var speech: [Int: Float] = [:]
        var novelty: [Int: Float] = [:]
        for idx in 0..<12 {
            let bin = 6 + idx * 16
            speech[bin] = Float(0.42 + Double(idx) * 0.045)
            novelty[bin] = Float(0.42 + Double(idx) * 0.045)
        }
        let capped = MomentDetector.detect(signals: audioBundle(duration: 100, speech: speech, novelty: novelty))
        #expect(capped.suggested.count == 8)
        // Highest-scoring 8 peaks (indices 4..11, bins 70..182 => times >= 35 s) should win.
        #expect(capped.suggested.allSatisfy { $0.sourceTime.seconds >= 34.0 })

        // R13: NaN / +Inf / -Inf in audio arrays passed to detect must never produce non-finite outputs
        // or falsely trigger asymmetric sound bias on a visual-only peak.
        let count = 60 // 30 s
        var badSpeech = [Float](repeating: 0, count: count)
        var badNovelty = [Float](repeating: 0, count: count)
        badSpeech[24] = .infinity
        badNovelty[24] = .nan
        badSpeech[10] = -.infinity
        let audio = MomentAudioSignals(
            duration: 30, binDuration: 0.5,
            loudnessNovelty: badNovelty, speech: badSpeech,
            laughter: [Float](repeating: .nan, count: count),
            shout: [Float](repeating: .infinity, count: count),
            noisePenalty: [Float](repeating: .nan, count: count),
            speechGapTimes: []
        )
        var motion = [Float](repeating: 0, count: count)
        var faces = [Float](repeating: 0, count: count)
        motion[24] = 0.95
        faces[24] = 0.85
        let visual = MomentVisualSignals(
            duration: 30, binDuration: 0.5,
            cameraInstability: [Float](repeating: 0, count: count),
            subjectMotion: motion, facePresence: faces,
            saliency: [Float](repeating: 0, count: count)
        )
        let detected = MomentDetector.detect(signals: MomentSignalBundle(duration: 30, audio: audio, visual: visual))
        #expect(detected.suggested.count == 1)
        let visualMoment = try #require(detected.suggested.first)
        #expect(visualMoment.score.isFinite && visualMoment.score >= 0 && visualMoment.score <= 1)
        #expect(detected.interest.interest.isFinite)
        #expect(detected.interest.heatBins.allSatisfy { $0.isFinite })
        // Because non-finite audio was sanitized to 0, this peak is visual-only (symmetric 2 s span around 12.25 s,
        // NOT the asymmetric 5 s sound-triggered [-2 s, +3 s] window).
        let span = (visualMoment.sourceEnd - visualMoment.sourceStart).seconds
        #expect(span < 2.5)
    }

    @Test func shortAndLongClipVisibleTimelineClippingRespectsRemovedSections() throws {
        // Short clip (10 s) with [0..3] removed -> whole-clip suggestion clips to [3..10].
        let shortDur = CMTime(value: 10, timescale: 1)
        var shortTL = TimelineEdits()
        let shortSplit = shortTL.split(at: seconds(3), sourceDuration: shortDur)
        _ = try #require(shortSplit)
        let firstShortID = try #require(shortTL.segments(sourceDuration: shortDur).first?.id)
        let deletedShort = shortTL.delete(segmentID: firstShortID, sourceDuration: shortDur.seconds)
        #expect(deletedShort)

        let shortBundle = audioBundle(duration: 10, laughter: [12: 0.9], novelty: [12: 0.8])
        let shortDetected = MomentDetector.detect(signals: shortBundle, timeline: shortTL)
        let shortMoment = try #require(shortDetected.suggested.first)
        #expect(shortMoment.sourceStart == seconds(3))
        #expect(shortMoment.sourceEnd == seconds(10))

        // Long clip (30 s) with [0..9] and [12..15] removed:
        // Peak 1 at bin 20 (10.25 s, default [8.25..13.25]) clips to visible [9..12].
        // Peak 2 at bin 26 (13.25 s, inside removed [12..15]) is skipped completely.
        let longDur = CMTime(value: 30, timescale: 1)
        var longTL = TimelineEdits()
        let ls1 = longTL.split(at: seconds(9), sourceDuration: longDur)
        let ls2 = longTL.split(at: seconds(12), sourceDuration: longDur)
        let ls3 = longTL.split(at: seconds(15), sourceDuration: longDur)
        _ = try #require(ls1)
        _ = try #require(ls2)
        _ = try #require(ls3)
        let longSegs = longTL.segments(sourceDuration: longDur)
        let deletedLong0 = longTL.delete(segmentID: longSegs[0].id, sourceDuration: longDur.seconds) // remove [0..9]
        let deletedLong2 = longTL.delete(segmentID: longSegs[2].id, sourceDuration: longDur.seconds) // remove [12..15]
        #expect(deletedLong0 && deletedLong2)

        let longBundle = audioBundle(duration: 30, laughter: [20: 0.9, 26: 0.95], novelty: [20: 0.8, 26: 0.9])
        let longDetected = MomentDetector.detect(signals: longBundle, timeline: longTL)
        #expect(longDetected.suggested.count == 1)
        let clipped = try #require(longDetected.suggested.first)
        #expect(clipped.sourceStart == seconds(9))
        #expect(clipped.sourceEnd == seconds(12))
    }

    @Test func keepOnlyHandlesUnsortedOverlappingOOBFreezesAndPreCutAutomationReplay() throws {
        struct SegmentShape: Equatable {
            let kind: TimelineSegment.Kind
            let sourceStart: Double
            let sourceEnd: Double
        }
        func shapes(_ timeline: TimelineEdits, duration: CMTime) -> [SegmentShape] {
            timeline.segments(sourceDuration: duration).map {
                SegmentShape(kind: $0.kind, sourceStart: $0.sourceStart, sourceEnd: $0.sourceEnd)
            }
        }

        let duration = CMTime(value: 20, timescale: 1)

        // 1. Unsorted, overlapping, and out-of-bounds ranges are clamped, sorted, and merged.
        var unsortedTL = TimelineEdits()
        let changed = unsortedTL.keepOnly(sourceRanges: [
            seconds(14)..<seconds(25),
            seconds(-2)..<seconds(1),
            seconds(6)..<seconds(9),
            seconds(4)..<seconds(7),
        ], sourceDuration: duration)
        #expect(changed)
        let mergedSegs = unsortedTL.segments(sourceDuration: duration)
        #expect(mergedSegs.count == 3)
        #expect(mergedSegs[0].sourceStart == 0 && mergedSegs[0].sourceEnd == 1)
        #expect(mergedSegs[1].sourceStart == 4 && mergedSegs[1].sourceEnd == 9)
        #expect(mergedSegs[2].sourceStart == 14 && mergedSegs[2].sourceEnd == 20)

        // 2. Freeze frame at the start of a retained span is preserved; freeze outside retained span is dropped.
        var freezeTL = TimelineEdits()
        let f1 = freezeTL.insertFreezeFrame(at: seconds(2), duration: seconds(1), sourceDuration: duration)
        let f2 = freezeTL.insertFreezeFrame(at: seconds(5), duration: seconds(1), sourceDuration: duration)
        #expect(f1 != nil && f2 != nil)
        let keptFreeze = freezeTL.keepOnly(sourceRanges: [seconds(5)..<seconds(10)], sourceDuration: duration)
        #expect(keptFreeze)
        let freezeSegs = freezeTL.segments(sourceDuration: duration)
        #expect(freezeSegs.count == 2)
        #expect(freezeSegs[0].kind == .freeze && freezeSegs[0].sourceStart == 5)
        #expect(freezeSegs[1].kind == .clip && freezeSegs[1].sourceStart == 5 && freezeSegs[1].sourceEnd == 10)

        // 3. R7: keepOnly + automationChange + applyAutomationChange round-trip on pre-cut timelines
        // (both leading .remove -> .keep and middle .keep -> .remove -> .keep).
        var leadingRemoved = TimelineEdits()
        let leadSplit = leadingRemoved.split(at: seconds(4), sourceDuration: duration)
        _ = try #require(leadSplit)
        let leadID = try #require(leadingRemoved.segments(sourceDuration: duration).first?.id)
        let deletedLead = leadingRemoved.delete(segmentID: leadID, sourceDuration: duration.seconds)
        #expect(deletedLead)
        var afterLeading = leadingRemoved
        let keptLeading = afterLeading.keepOnly(sourceRanges: [seconds(10)..<seconds(14)], sourceDuration: duration)
        #expect(keptLeading)
        let leadChange = try #require(afterLeading.automationChange(from: leadingRemoved, resetCuts: false))
        var replayedLeading = leadingRemoved
        try replayedLeading.applyAutomationChange(leadChange, sourceDuration: duration.seconds)
        #expect(shapes(replayedLeading, duration: duration) == shapes(afterLeading, duration: duration))

        var middleRemoved = TimelineEdits()
        let midCutOpt = middleRemoved.split(at: seconds(4), sourceDuration: duration)
        let midCut = try #require(midCutOpt)
        let midCut2 = middleRemoved.split(at: seconds(8), sourceDuration: duration)
        _ = try #require(midCut2)
        let deletedMid = middleRemoved.delete(segmentID: midCut, sourceDuration: duration.seconds)
        #expect(deletedMid)
        var afterMiddle = middleRemoved
        let keptMiddle = afterMiddle.keepOnly(sourceRanges: [seconds(10)..<seconds(14)], sourceDuration: duration)
        #expect(keptMiddle)
        let midChange = try #require(afterMiddle.automationChange(from: middleRemoved, resetCuts: false))
        var replayedMiddle = middleRemoved
        try replayedMiddle.applyAutomationChange(midChange, sourceDuration: duration.seconds)
        #expect(shapes(replayedMiddle, duration: duration) == shapes(afterMiddle, duration: duration))
    }
}
