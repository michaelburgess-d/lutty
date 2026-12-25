import CoreMedia
import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineEditsTests {
    @Test func timelineSplitsMapToSourceAfterRippleDeletion() throws {
        let sourceDuration = 12.0
        var edits = TimelineEdits()
        #expect(edits.rippleDelete)
        let splitAtThree = edits.split(at: 3, sourceDuration: sourceDuration)
        let middle = try #require(splitAtThree)
        let splitAtSeven = edits.split(at: 7, sourceDuration: sourceDuration)
        let last = try #require(splitAtSeven)

        // With closing off, the middle shot leaves a gap that can't be cut or deleted again.
        var gapped = edits
        gapped.rippleDelete = false
        let gapCreated = gapped.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(gapCreated)
        #expect(gapped.duration(sourceDuration: sourceDuration) == 12)
        #expect(gapped.isGap(at: 3, sourceDuration: sourceDuration))
        #expect(gapped.sourceTime(at: 5, sourceDuration: sourceDuration) == nil)
        #expect(gapped.sourceTime(at: 7, sourceDuration: sourceDuration) == 7)
        let splitInGap = gapped.split(at: 5, sourceDuration: sourceDuration)
        #expect(splitInGap == nil)
        let deletedAgain = gapped.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(!deletedAgain)
        gapped.rippleDelete = true
        let gapClosed = gapped.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(gapClosed)

        let deleted = edits.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(deleted)
        for closed in [edits, gapped] {
            #expect(closed.segments(sourceDuration: sourceDuration).last?.id == last)
            #expect(closed.duration(sourceDuration: sourceDuration) == 8)
            #expect(closed.sourceTime(at: 3, sourceDuration: sourceDuration) == 7)
            #expect(closed.sourceTime(at: 8, sourceDuration: sourceDuration) == 12)
            #expect(closed.editedTime(forSourceTime: 8, sourceDuration: sourceDuration) == 4)
            #expect(closed.editedTime(forSourceTime: 4, sourceDuration: sourceDuration) == nil)
        }
        let existingCut = edits.split(at: 3, sourceDuration: sourceDuration)
        #expect(existingCut == nil)

        let splitAfterRipple = edits.split(at: 4, sourceDuration: sourceDuration)
        let next = try #require(splitAfterRipple)
        #expect(edits.segments(sourceDuration: sourceDuration).last?.sourceStart == 8)
        #expect(edits.segments(sourceDuration: sourceDuration).last?.id == next)
        let encoded = try JSONEncoder().encode(edits)
        #expect(try JSONDecoder().decode(TimelineEdits.self, from: encoded) == edits)

        // Legacy JSON without `gainDB` decodes as 0 and re-encodes byte-identically.
        let sortedEncoder = JSONEncoder()
        sortedEncoder.outputFormatting = [.sortedKeys]
        let baselineBytes = try sortedEncoder.encode(edits)
        #expect(!String(decoding: baselineBytes, as: UTF8.self).contains("\"gainDB\""))
        let redecoded = try JSONDecoder().decode(TimelineEdits.self, from: baselineBytes)
        #expect(try sortedEncoder.encode(redecoded) == baselineBytes)

        // Malformed, out-of-range, and removed-section gainDB values decode safely.
        let malformedJSON = Data(#"""
        {
          "rippleDelete": true,
          "sections": [
            {"id":"00000000-0000-0000-0000-000000000000","start":0,"disposition":"keep","gainDB":"loud"},
            {"id":"00000000-0000-0000-0000-000000000001","start":2,"disposition":"keep","gainDB":40.0},
            {"id":"00000000-0000-0000-0000-000000000002","start":4,"disposition":"keep","gainDB":-50.0},
            {"id":"00000000-0000-0000-0000-000000000003","start":6,"disposition":"remove","gainDB":6.0}
          ]
        }
        """#.utf8)
        let decodedMalformed = try JSONDecoder().decode(TimelineEdits.self, from: malformedJSON)
        let decodedSegs = decodedMalformed.segments(sourceDuration: 10.0)
        #expect(decodedSegs.map(\.gainDB) == [0.0, 12.0, -24.0])
        #expect(decodedMalformed.canonicalCacheProjection.map(\.gainDB) == [nil, 12.0, -24.0, nil])

        // Per-shot volume: range, flags, summary, inheritance, Silent/freeze/gap guards, and reset.
        let cmDuration = CMTime(value: 12, timescale: 1)
        var vol = TimelineEdits()
        let firstID = try #require(vol.segments(sourceDuration: cmDuration).first?.id)
        #expect(TimelineEdits.shotVolumeRange == -24...12)
        #expect(!vol.hasShotVolumes && !vol.changesShotLevels && !vol.hasEdits)
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: .nan, sourceDuration: cmDuration) == false)
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: .infinity, sourceDuration: cmDuration) == false)
        #expect(vol.setShotVolume(segmentID: UUID(), gainDB: 3.0, sourceDuration: cmDuration) == false)
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: 4.5, sourceDuration: cmDuration) == true)
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: 4.5, sourceDuration: cmDuration) == true)
        #expect(vol.shotVolume(segmentID: firstID) == 4.5)
        #expect(vol.hasShotVolumes && vol.hasEdits && vol.changesShotLevels)
        #expect(!vol.changesPlayback && !vol.hasRetimeEdits)
        #expect(vol.canonicalCacheProjection.first?.gainDB == 4.5)

        var volGrade = Grade()
        volGrade.timeline = vol
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: EditSummaryInput(grade: volGrade, sourceDuration: 12.0)) == "Shot volume")
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: EditSummaryInput(grade: volGrade, sourceDuration: nil)) == "Shot volume")

        // Out-of-range clamps on direct API; split and freeze preserve volume.
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: 20.0, sourceDuration: cmDuration) == true)
        #expect(vol.shotVolume(segmentID: firstID) == 12.0)
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: 4.5, sourceDuration: cmDuration) == true)
        let secondIDAdded = vol.split(at: CMTime(value: 4, timescale: 1), sourceDuration: cmDuration)
        let secondID = try #require(secondIDAdded)
        #expect(vol.segments(sourceDuration: cmDuration).map(\.gainDB) == [4.5, 4.5])
        volGrade.timeline = vol
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: EditSummaryInput(grade: volGrade, sourceDuration: 12.0)) == "Cuts · Shot volume")
        #expect(EditSummaryGenerator.sectionSummary(for: .timeline, in: EditSummaryInput(grade: volGrade, sourceDuration: nil)) == "Cuts · Shot volume")

        let freezeIDAdded = vol.insertFreezeFrame(at: CMTime(value: 2, timescale: 1), duration: CMTime(value: 1, timescale: 1), sourceDuration: cmDuration)
        let freezeID = try #require(freezeIDAdded)
        let withFreeze = vol.segments(sourceDuration: cmDuration)
        let freezeSeg = try #require(withFreeze.first { $0.id == freezeID })
        #expect(freezeSeg.gainDB == 0 && vol.shotVolume(segmentID: freezeID) == nil)
        #expect(vol.setShotVolume(segmentID: freezeID, gainDB: 2.0, sourceDuration: cmDuration) == false)
        #expect(withFreeze.filter { $0.kind == .clip }.allSatisfy { $0.gainDB == 4.5 })
        #expect(vol.removeFreezeFrame(segmentID: freezeID) == true)

        // Speed change and Reset Speed leave volume intact; Silent rejects volume edits but preserves stored value.
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        #expect(vol.setSpeed(segmentID: secondID, rate: doubleRate, sourceDuration: cmDuration) == true)
        #expect(vol.shotVolume(segmentID: secondID) == 4.5)
        #expect(vol.resetSpeed(segmentID: secondID, sourceDuration: cmDuration) == true)
        #expect(vol.shotVolume(segmentID: secondID) == 4.5)

        let unitRate = try #require(RationalRate(numerator: 1, denominator: 1))
        #expect(vol.setSpeed(segmentID: secondID, rate: unitRate, audioMode: .mute, sourceDuration: cmDuration) == true)
        #expect(vol.segments(sourceDuration: cmDuration).first { $0.id == secondID }?.gainDB == 4.5)
        #expect(vol.setShotVolume(segmentID: secondID, gainDB: -2.0, sourceDuration: cmDuration) == false)
        #expect(vol.shotVolume(segmentID: secondID) == 4.5)

        // setAllShotVolumes sets audible clips only; 0 resets all including Silent shots' stored values.
        #expect(vol.setAllShotVolumes(gainDB: -3.0, sourceDuration: cmDuration) == true)
        #expect(vol.shotVolume(segmentID: firstID) == -3.0 && vol.shotVolume(segmentID: secondID) == 4.5)
        #expect(vol.setAllShotVolumes(gainDB: 0, sourceDuration: cmDuration) == true)
        #expect(!vol.hasShotVolumes && vol.shotVolume(segmentID: firstID) == 0 && vol.shotVolume(segmentID: secondID) == 0)

        // A deleted shot's volume goes with it, whether or not a gap is left; reset drops it too.
        #expect(vol.setShotVolume(segmentID: firstID, gainDB: 3.0, sourceDuration: cmDuration) == true)
        var gapVol = vol
        gapVol.rippleDelete = false
        #expect(gapVol.delete(segmentID: firstID, sourceDuration: sourceDuration) == true)
        let gapSeg = try #require(gapVol.segments(sourceDuration: cmDuration).first { $0.isGap })
        #expect(gapSeg.gainDB == 0 && gapVol.shotVolume(segmentID: gapSeg.id) == nil)
        #expect(gapVol.setShotVolume(segmentID: gapSeg.id, gainDB: 1.0, sourceDuration: cmDuration) == false)
        #expect(!gapVol.hasShotVolumes && !gapVol.changesShotLevels)
        #expect(gapVol.canonicalCacheProjection.allSatisfy { ($0.gainDB ?? 0) == 0 })
        let gapChange = try #require(gapVol.automationChange(from: vol, resetCuts: false))
        #expect(!gapChange.usesShotVolumes)
        var replayedGap = vol
        try replayedGap.applyAutomationChange(gapChange, sourceDuration: sourceDuration)
        #expect(!replayedGap.hasShotVolumes)

        var rippleVol = vol
        rippleVol.rippleDelete = true
        #expect(rippleVol.delete(segmentID: firstID, sourceDuration: sourceDuration) == true)
        #expect(!rippleVol.hasShotVolumes && !rippleVol.changesShotLevels)

        vol.reset()
        #expect(!vol.hasShotVolumes && !vol.hasEdits)
    }

    @Test(arguments: [TimelineEdits.TrimSide.start, .end], [true, false])
    func trimToPlayheadDropsOneSideAndKeepsTheTransitionIntoTheShot(side: TimelineEdits.TrimSide, ripple: Bool) throws {
        var timeline = TimelineEdits()
        timeline.rippleDelete = ripple
        for time in [2.0, 4.0] {
            let cut = timeline.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        let shots = timeline.segments(sourceDuration: 6.0)
        timeline.setTransition(TimelineTransition(incomingSectionID: shots[1].id, kind: .wipe, duration: 0.3,
                                                  audioSplitOffset: -0.2))
        timeline.setTransition(TimelineTransition(incomingSectionID: shots[2].id, kind: .dipBlack, duration: 0.4))
        let split = timeline.split(at: 3.0, sourceDuration: 6.0)
        let cut = try #require(split)
        let trimmed = timeline.dropShotPart(side, atCut: cut, sourceDuration: 6.0)
        let kept = try #require(trimmed)

        let segments = timeline.segments(sourceDuration: 6.0)
        #expect(segments.filter { $0.isGap }.count == (ripple ? 0 : 1))
        #expect(abs(timeline.duration(sourceDuration: 6.0) - (ripple ? 5 : 6)) < 0.01)
        let shot = try #require(segments.first { $0.id == kept })
        let start = side == .start && !ripple ? 3.0 : 2.0
        #expect(abs(shot.start - start) < 0.01 && abs(shot.end - start - 1) < 0.01)
        #expect(abs(shot.sourceStart - (side == .start ? 3 : 2)) < 0.01)

        // A gap has no cut for a transition to play on.
        let into = timeline.transition(forIncomingSectionID: kept)
        if side == .end || ripple {
            #expect(into?.kind == .wipe && into?.duration == 0.3 && into?.audioSplitOffset == -0.2)
        } else {
            #expect(into == nil)
        }
        let next = timeline.transition(forIncomingSectionID: shots[2].id)
        if side == .start || ripple {
            #expect(next?.kind == .dipBlack)
        } else {
            #expect(next == nil)
        }
    }

    @Test func keepOnlyMomentsCutsExactlyTheRest() throws {
        func seconds(_ value: Double) -> CMTime { TimelineEdits.roundedTime(value) }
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

        // Unsorted, overlapping, and out-of-bounds ranges are clamped, sorted, and merged.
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

        // Freeze frame at the start of a retained span is preserved; freeze outside retained span is dropped.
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

        // Automation replays it on a timeline that already has a shot removed, at the start or in the middle.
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

        // The kept parts keep their speed, and the scope chooses which moments count.
        func moment(_ start: Double, _ end: Double, _ state: Moment.State) throws -> Moment {
            try Moment(sourceTime: seconds(start + 1), sourceStart: seconds(start), sourceEnd: seconds(end),
                       origin: state == .kept ? .user : .auto, score: 1, reasons: [.manual], state: state)
        }
        let kept = try moment(2, 5, .kept), suggested = try moment(10, 14, .suggested)
        #expect(TimelineEdits.sourceRanges(for: [kept, suggested], scope: .kept).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [kept, suggested], scope: .all).count == 2)
        #expect(TimelineEdits.sourceRanges(for: [kept, suggested], scope: .auto).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [suggested], scope: .auto).count == 1)
        var retimed = TimelineEdits()
        let whole = try #require(retimed.segments(sourceDuration: duration).first).id
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let hurried = retimed.setSpeed(segmentID: whole, rate: double, sourceDuration: duration)
        let volumed = retimed.setShotVolume(segmentID: whole, gainDB: 3.5, sourceDuration: duration)
        let cut = retimed.keepOnlyMoments([kept, suggested], scope: .all, sourceDuration: duration)
        #expect(hurried && volumed && cut)
        #expect(shapes(retimed, duration: duration) == [
            SegmentShape(kind: .clip, sourceStart: 2, sourceEnd: 5), SegmentShape(kind: .clip, sourceStart: 10, sourceEnd: 14),
        ])
        let retimedShots = retimed.segments(sourceDuration: duration)
        #expect(retimedShots.allSatisfy { $0.rationalRate == double && $0.gainDB == 3.5 } && abs((retimedShots.last?.end ?? 0) - 3.5) < 1e-6)
        let cutAgain = retimed.keepOnlyMoments([kept, suggested], scope: .all, sourceDuration: duration)
        var untouched = TimelineEdits()
        let cutToNothing = untouched.keepOnly(sourceRanges: [], sourceDuration: duration)
        #expect(!cutAgain && !cutToNothing && !untouched.hasEdits)

        // Multi-range removal preserves unaffected gaps, speeds, shot volumes and rippleDelete preference,
        // and rejects removing the last playable frame.
        var transcriptTimeline = TimelineEdits()
        let middleSplit = transcriptTimeline.split(at: seconds(4), sourceDuration: duration)
        let tMid = try #require(middleSplit)
        let lastSplit = transcriptTimeline.split(at: seconds(6), sourceDuration: duration)
        #expect(lastSplit != nil)
        transcriptTimeline.rippleDelete = false
        let deletedMiddle = transcriptTimeline.delete(segmentID: tMid, sourceDuration: duration.seconds)
        #expect(deletedMiddle)
        let firstClipID = try #require(transcriptTimeline.segments(sourceDuration: duration).first?.id)
        let volumeSet = transcriptTimeline.setShotVolume(segmentID: firstClipID, gainDB: 2.5, sourceDuration: duration)
        #expect(volumeSet)
        let removedTwo = transcriptTimeline.remove(sourceRanges: [seconds(1)..<seconds(2), seconds(8)..<seconds(9)], sourceDuration: duration)
        #expect(removedTwo)
        #expect(transcriptTimeline.rippleDelete == false)
        let afterRemove = transcriptTimeline.segments(sourceDuration: duration)
        #expect(afterRemove.contains(where: { $0.isGap && abs($0.sourceStart - 4) < 1e-6 && abs($0.sourceEnd - 6) < 1e-6 }))
        #expect(afterRemove.filter { $0.kind == .clip && $0.sourceEnd <= 4 }.allSatisfy { $0.gainDB == 2.5 })
        #expect(abs((afterRemove.last?.end ?? 0) - 18.0) < 1e-6)
        var allRemoved = TimelineEdits()
        let removedAll = allRemoved.remove(sourceRanges: [seconds(0)..<duration], sourceDuration: duration)
        #expect(!removedAll)

        // Transcript review & apply: fillers, pauses with activity evidence, selection snapping,
        // transition blocking, estimated-boundary guard, and stale-basis rejection.
        let clipDuration = seconds(8)
        let snapper = TranscriptFrameSnapper.constantFrameRate(fps: 24, sourceDuration: clipDuration)
        // 800 x 10ms bins: voiced (-15 dBFS) everywhere except quiet pause at 2.0..4.0s and loud-burst pause at 5.0..6.5s.
        var bins = [Int16](repeating: -150, count: 800)
        for i in 200..<400 { bins[i] = -600 }
        for i in 500..<650 { bins[i] = -600 }
        for i in 560..<566 { bins[i] = -200 } // 60 ms loud burst disqualifies the second pause.
        let activity = TranscriptAudioActivity(binDurationMilliseconds: 10, startOffsetSeconds: 0, rmsDeciDBFS: bins)
        func tok(_ id: String, _ text: String, _ s: Double, _ e: Double, _ conf: Double = 0.95) -> TranscriptToken {
            TranscriptToken(
                id: id,
                text: text,
                sourceRange: TranscriptTimeRange(start: RationalTimestamp(seconds(s)), end: RationalTimestamp(seconds(e))),
                confidence: conf,
                precision: .word
            )
        }
        let doc = TranscriptDocument(
            sourceFingerprintDigest: "abc",
            audioTrackID: 1,
            sourceDuration: RationalTimestamp(clipDuration),
            language: "en-GB",
            languageProvenance: "selected",
            engine: "apple",
            modelVersion: "test",
            hasAudio: true,
            tokens: [
                tok("t0001", "We", 0.20, 0.55),
                tok("t0002", "Um,", 0.70, 1.05),
                tok("t0003", "left", 1.25, 1.90),
                tok("t0004", "before", 4.10, 4.90),
                tok("t0005", "sunrise.", 6.60, 7.20, 0.50),
            ],
            audioActivity: activity
        )

        let fillerReview = try TranscriptEditor.buildReview(
            kind: .fillers, document: doc, timeline: TimelineEdits(), sourceDuration: clipDuration, snapper: snapper
        )
        #expect(fillerReview.fillerSuggestionsAvailable)
        #expect(fillerReview.proposals.count == 1)
        let fillerProposal = try #require(fillerReview.proposals.first)
        #expect(fillerProposal.tokenIDs == ["t0002"] && fillerProposal.enabled && !fillerProposal.checked)
        #expect(fillerProposal.sourceRange.start.seconds <= 0.70 + 1e-6 && fillerProposal.sourceRange.end.seconds >= 1.05 - 1e-6)

        let frenchDoc = TranscriptDocument(
            sourceFingerprintDigest: "abc", audioTrackID: 1, sourceDuration: RationalTimestamp(clipDuration),
            language: "fr-FR", languageProvenance: "selected", engine: "apple", modelVersion: "test",
            hasAudio: true, tokens: doc.tokens, audioActivity: activity
        )
        let frenchFillers = try TranscriptEditor.buildReview(
            kind: .fillers, document: frenchDoc, timeline: TimelineEdits(), sourceDuration: clipDuration, snapper: snapper
        )
        #expect(!frenchFillers.fillerSuggestionsAvailable && frenchFillers.proposals.isEmpty)

        let pauseReview = try TranscriptEditor.buildReview(
            kind: .pauses, document: doc, timeline: TimelineEdits(), sourceDuration: clipDuration, snapper: snapper, minPause: 1.0
        )
        #expect(pauseReview.proposals.count == 1)
        let pauseProposal = try #require(pauseReview.proposals.first)
        #expect(pauseProposal.enabled && pauseProposal.checked)
        // Retained 0.15 s at both ends of [1.90, 4.10) -> snapped inward within [2.05, 3.95).
        #expect(pauseProposal.sourceRange.start.seconds >= 2.05 - 1e-6 && pauseProposal.sourceRange.end.seconds <= 3.95 + 1e-6)

        // Low-confidence selection requires explicit estimated-boundary acknowledgement.
        let lowConfReview = try TranscriptEditor.buildReview(
            kind: .selection, document: doc, timeline: TimelineEdits(), sourceDuration: clipDuration, snapper: snapper,
            fromTokenID: "t0005", throughTokenID: "t0005"
        )
        let lowConfProposal = try #require(lowConfReview.proposals.first)
        #expect(lowConfProposal.requiresEstimatedAcknowledgement)
        #expect(throws: LuttyError.self) {
            _ = try TranscriptEditor.apply(
                review: lowConfReview, proposalIDs: [lowConfProposal.id], acceptEstimated: false,
                document: doc, timeline: TimelineEdits(), sourceDuration: clipDuration
            )
        }

        // Apply filler cut and confirm surviving tokens reproject while stale review is rejected.
        let applied = try TranscriptEditor.apply(
            review: fillerReview, proposalIDs: [fillerProposal.id], acceptEstimated: false,
            document: doc, timeline: TimelineEdits(), sourceDuration: clipDuration
        )
        #expect(applied.historyLabel == "Remove Filler Words")
        #expect(applied.editedDuration < 8.0)
        let projectedAfter = TranscriptEditor.projectTokens(
            document: doc, segments: applied.timeline.segments(sourceDuration: clipDuration)
        )
        #expect(projectedAfter.first(where: { $0.id == "t0002" })?.isVisible == false)
        let shiftedLeft = try #require(projectedAfter.first(where: { $0.id == "t0003" })?.editedRange)
        #expect(shiftedLeft.start.seconds < 1.25)
        #expect(throws: LuttyError.self) {
            _ = try TranscriptEditor.apply(
                review: pauseReview, proposalIDs: [pauseProposal.id], acceptEstimated: false,
                document: doc, timeline: applied.timeline, sourceDuration: clipDuration
            )
        }

        // A transition overlapping a proposed cut disables that proposal.
        var withTransition = TimelineEdits()
        let joinSplit = withTransition.split(at: seconds(1.0), sourceDuration: clipDuration)
        let joinID = try #require(joinSplit)
        withTransition.transitions = [TimelineTransition(incomingSectionID: joinID, kind: .dissolve, duration: 0.5)]
        let blockedFillers = try TranscriptEditor.buildReview(
            kind: .fillers, document: doc, timeline: withTransition, sourceDuration: clipDuration, snapper: snapper
        )
        #expect(blockedFillers.proposals.first?.enabled == false)
        #expect(blockedFillers.proposals.first?.blockedReason == "Touches a transition.")

        // Exact frame snapping, retimed pause detection, split-straddling cuts, nil confidence,
        // audio-only J-cut blocking, and exact multi-range removal shapes (all mutating calls bound before #expect).
        var exactRemove = TimelineEdits()
        let exactMidOpt = exactRemove.split(at: seconds(4), sourceDuration: duration)
        let exactMid = try #require(exactMidOpt)
        let exactTailOpt = exactRemove.split(at: seconds(6), sourceDuration: duration)
        let exactTail = try #require(exactTailOpt)
        exactRemove.rippleDelete = false
        let exactGapped = exactRemove.delete(segmentID: exactMid, sourceDuration: duration.seconds)
        #expect(exactGapped)
        let exactFirstID = try #require(exactRemove.segments(sourceDuration: duration).first?.id)
        let exactVolSet = exactRemove.setShotVolume(segmentID: exactFirstID, gainDB: 2.5, sourceDuration: duration)
        let exactSpeedSet = exactRemove.setSpeed(segmentID: exactTail, rate: double, sourceDuration: duration)
        let exactDidRemove = exactRemove.remove(sourceRanges: [seconds(1)..<seconds(2), seconds(8)..<seconds(9)], sourceDuration: duration)
        #expect(exactVolSet && exactSpeedSet && exactDidRemove && !exactRemove.rippleDelete)
        #expect(shapes(exactRemove, duration: duration) == [
            SegmentShape(kind: .clip, sourceStart: 0, sourceEnd: 1),
            SegmentShape(kind: .clip, sourceStart: 2, sourceEnd: 4),
            SegmentShape(kind: .gap, sourceStart: 4, sourceEnd: 6),
            SegmentShape(kind: .clip, sourceStart: 6, sourceEnd: 8),
            SegmentShape(kind: .clip, sourceStart: 9, sourceEnd: 20),
        ])
        let exactSegs = exactRemove.segments(sourceDuration: duration)
        let exactVolClips = exactSegs.filter { $0.kind == .clip && $0.sourceEnd <= 4 }
        let exactFastClips = exactSegs.filter { $0.kind == .clip && $0.sourceStart >= 6 }
        #expect(exactVolClips.count == 2 && exactVolClips.allSatisfy { $0.gainDB == 2.5 })
        #expect(exactFastClips.count == 2 && exactFastClips.allSatisfy { $0.rationalRate == double })
        #expect(abs((exactSegs.last?.end ?? 0) - 11.5) < 1e-6)

        // Exact 24 fps snapping: [0.70, 1.05) -> [16/24, 26/24) (10 frames), pause [2.05, 3.95) -> [50/24, 94/24) (44 frames).
        #expect(abs(fillerProposal.sourceRange.start.seconds - 16.0 / 24.0) < 1e-6)
        #expect(abs(fillerProposal.sourceRange.end.seconds - 26.0 / 24.0) < 1e-6)
        #expect(fillerProposal.frames == 10)
        #expect(abs(applied.editedDuration - (8.0 - 10.0 / 24.0)) < 1e-6)
        #expect(abs(shiftedLeft.start.seconds - (1.25 - 10.0 / 24.0)) < 1e-6)
        #expect(abs(pauseProposal.sourceRange.start.seconds - 50.0 / 24.0) < 1e-6)
        #expect(abs(pauseProposal.sourceRange.end.seconds - 94.0 / 24.0) < 1e-6)
        #expect(pauseProposal.frames == 44)

        // Pause detection on a 2x speed clip evaluates minPause and 0.15 s edge padding in edited time.
        var fastForPause = TimelineEdits()
        let fastWholeID = try #require(fastForPause.segments(sourceDuration: clipDuration).first?.id)
        let fastWasSped = fastForPause.setSpeed(segmentID: fastWholeID, rate: double, sourceDuration: clipDuration)
        #expect(fastWasSped)
        let fastPauseSkipped = try TranscriptEditor.buildReview(
            kind: .pauses, document: doc, timeline: fastForPause, sourceDuration: clipDuration, snapper: snapper, minPause: 1.5
        )
        #expect(fastPauseSkipped.proposals.isEmpty)
        let fastPauseHit = try TranscriptEditor.buildReview(
            kind: .pauses, document: doc, timeline: fastForPause, sourceDuration: clipDuration, snapper: snapper, minPause: 1.0
        )
        let fastPauseProp = try #require(fastPauseHit.proposals.first)
        #expect(fastPauseHit.proposals.count == 1 && fastPauseProp.frames == 38)
        #expect(abs(fastPauseProp.sourceRange.start.seconds - 53.0 / 24.0) < 1e-6)
        #expect(abs(fastPauseProp.sourceRange.end.seconds - 91.0 / 24.0) < 1e-6)

        // Missing confidence (nil) is treated as uncertain and requires explicit acknowledgement.
        let nilConfDoc = TranscriptDocument(
            sourceFingerprintDigest: "abc", audioTrackID: 1, sourceDuration: RationalTimestamp(clipDuration),
            language: "en-GB", languageProvenance: "selected", engine: "apple", modelVersion: "test",
            hasAudio: true,
            tokens: [TranscriptToken(
                id: "t0001", text: "Maybe",
                sourceRange: TranscriptTimeRange(start: RationalTimestamp(seconds(1.0)), end: RationalTimestamp(seconds(1.5))),
                confidence: nil, precision: .word
            )],
            audioActivity: activity
        )
        let nilConfReview = try TranscriptEditor.buildReview(
            kind: .selection, document: nilConfDoc, timeline: TimelineEdits(), sourceDuration: clipDuration, snapper: snapper,
            fromTokenID: "t0001", throughTokenID: "t0001"
        )
        let nilConfProp = try #require(nilConfReview.proposals.first)
        #expect(nilConfProp.requiresEstimatedAcknowledgement)
        #expect(throws: LuttyError.self) {
            _ = try TranscriptEditor.apply(
                review: nilConfReview, proposalIDs: [nilConfProp.id], acceptEstimated: false,
                document: nilConfDoc, timeline: TimelineEdits(), sourceDuration: clipDuration
            )
        }

        // A word straddling an existing split generates cuts on both sides and deletes the whole word.
        var splitThroughWord = TimelineEdits()
        let splitInWordOpt = splitThroughWord.split(at: seconds(0.875), sourceDuration: clipDuration)
        _ = try #require(splitInWordOpt)
        let splitSelection = try TranscriptEditor.buildReview(
            kind: .selection, document: doc, timeline: splitThroughWord, sourceDuration: clipDuration, snapper: snapper,
            fromTokenID: "t0002", throughTokenID: "t0002"
        )
        #expect(splitSelection.proposals.count == 2)
        let appliedBothSides = try TranscriptEditor.apply(
            review: splitSelection, proposalIDs: splitSelection.proposals.map(\.id), acceptEstimated: false,
            document: doc, timeline: splitThroughWord, sourceDuration: clipDuration
        )
        let afterBothSides = TranscriptEditor.projectTokens(
            document: doc, segments: appliedBothSides.timeline.segments(sourceDuration: clipDuration)
        )
        #expect(afterBothSides.first(where: { $0.id == "t0002" })?.isVisible == false)

        // Audio-only J-cut transition blocks cuts intersecting its sound span with a specific reason.
        var withJCut = TimelineEdits()
        let jJoinOpt = withJCut.split(at: seconds(1.2), sourceDuration: clipDuration)
        let jJoinID = try #require(jJoinOpt)
        withJCut.transitions = [TimelineTransition(
            incomingSectionID: jJoinID, kind: .dissolve, duration: 0, audioCrossfadeDuration: 0.2, audioSplitOffset: -0.4
        )]
        let blockedByAudioSplit = try TranscriptEditor.buildReview(
            kind: .fillers, document: doc, timeline: withJCut, sourceDuration: clipDuration, snapper: snapper
        )
        #expect(blockedByAudioSplit.proposals.first?.enabled == false)
        #expect(blockedByAudioSplit.proposals.first?.blockedReason == "Touches a transition’s sound.")

        // Saved captions and Markdown escape their own formatting, break lines evenly and keep a word that a split
        // runs through at its full length.
        func fileDoc(_ tokens: [TranscriptToken]) -> TranscriptDocument {
            TranscriptDocument(
                sourceFingerprintDigest: "abc", audioTrackID: 1, sourceDuration: RationalTimestamp(clipDuration),
                language: "en-GB", languageProvenance: "selected", engine: "apple", modelVersion: "test",
                hasAudio: true, tokens: tokens, audioActivity: nil
            )
        }
        let marked = "Press <b>R&D</b> then type *my_file* in the [box], wait for it, and save.".split(separator: " ")
        let markedDoc = fileDoc(marked.enumerated().map { index, word in
            tok("m\(index)", String(word), 0.2 + 0.25 * Double(index), 0.4 + 0.25 * Double(index))
        } + [tok("done", "Done!", 5, 5.4)])
        var splitInSave = TimelineEdits()
        let saveSplit = splitInSave.split(at: seconds(3.3), sourceDuration: clipDuration)
        #expect(saveSplit != nil)
        let markedSegments = splitInSave.segments(sourceDuration: clipDuration)
        let captions = try TranscriptFile.vtt.text(title: "my_file", document: markedDoc, segments: markedSegments)
        #expect(captions == """
            WEBVTT

            00:00:00.200 --> 00:00:03.400
            Press &lt;b&gt;R&amp;D&lt;/b&gt; then type *my_file*
            in the [box], wait for it, and save.

            00:00:05.000 --> 00:00:06.000
            Done!

            """)
        let transcript = try TranscriptFile.markdown.text(title: "my_file", document: markedDoc, segments: markedSegments)
        #expect(transcript == #"""
            # my\_file

            **00:00:00** Press \<b\>R\&D\</b\> then type \*my\_file\* in the \[box\], wait for it, and save.

            **00:00:05** Done!

            """#)

        // Speech without a sentence end or pause still stops within 7 seconds, and the rest gets its second.
        let steadyDoc = fileDoc((0..<16).map { tok("s\($0)", "word", 0.5 * Double($0), 0.5 * Double($0) + 0.4) })
        let wholeClip = TimelineEdits().segments(sourceDuration: clipDuration)
        let steady = FrameSearch.parse(try TranscriptFile.vtt.text(title: "", document: steadyDoc, segments: wholeClip))
        #expect(steady.warnings.isEmpty && steady.cues.map(\.start) == [0, 7] && steady.cues.map(\.end) == [6.9, 8])
        let sevenWords = Array(repeating: "word", count: 7).joined(separator: " ")
        #expect(steady.cues.map(\.text) == ["\(sevenWords)\n\(sevenWords)", "word word"])

        // Reordered and repeated sections give their words in the order they are heard.
        func shot(at edited: Double, from source: Double, _ length: Double) -> TimelineSegment {
            TimelineSegment(kind: .clip, startTime: seconds(edited), endTime: seconds(edited + length),
                            sourceStartTime: seconds(source), sourceEndTime: seconds(source + length))
        }
        let sectionDoc = fileDoc([tok("first", "First.", 1.2, 2.2), tok("last", "Last.", 5.2, 6.2)])
        let repeated = try TranscriptFile.vtt.text(title: "", document: sectionDoc, segments: [
            shot(at: 0, from: 5, 1.5), shot(at: 1.5, from: 1, 1.5), shot(at: 3, from: 1, 1.5),
        ])
        #expect(repeated == """
            WEBVTT

            00:00:00.200 --> 00:00:01.200
            Last.

            00:00:01.700 --> 00:00:02.700
            First.

            00:00:03.200 --> 00:00:04.200
            First.

            """)

        // Cutting one word out of a group with a single time leaves the others. A title that is empty has no heading.
        let groupDoc = fileDoc([tok("group", "save all files now", 1, 4)])
        let ungrouped = try TranscriptFile.markdown.text(title: " ", document: groupDoc, segments: [
            shot(at: 0, from: 0, 1.8), shot(at: 1.8, from: 2.4, 5.6),
        ])
        #expect(ungrouped == "**00:00:01** save files now\n")

        // Words that start together all keep a caption. The next one waits, or at the end of the video shows early.
        let eightWords = Array(repeating: "word", count: 8).joined(separator: " ")
        for (start, firstCue, secondCue) in [
            (2.0, "00:00:02.000 --> 00:00:03.000", "00:00:03.000 --> 00:00:04.000"),
            (7.8, "00:00:06.000 --> 00:00:07.000", "00:00:07.000 --> 00:00:08.000"),
        ] {
            let together = fileDoc((0..<17).map { tok("w\($0)", "word", start, start + 0.2) })
            let saved = try TranscriptFile.vtt.text(title: "", document: together, segments: wholeClip)
            #expect(saved == "WEBVTT\n\n\(firstCue)\n\(eightWords)\n\(eightWords)\n\n\(secondCue)\nword\n")
        }

        // A last word waits for the words before it to finish.
        let nearEnd = fileDoc((0..<15).map { tok("w\($0)", "word", 5 + Double($0) * 0.06, 5.06 + Double($0) * 0.06) }
            + [tok("w15", "word", 5.9, 7.4), tok("bye", "Bye!", 7.6, 7.9)])
        let goodbye = try TranscriptFile.vtt.text(title: "", document: nearEnd, segments: wholeClip)
        #expect(goodbye == """
        WEBVTT

        00:00:05.000 --> 00:00:07.400
        \(eightWords)
        \(eightWords)

        00:00:07.400 --> 00:00:08.000
        Bye!

        """)

        // Japanese has no spaces added. Its full stop, and the Arabic question mark, end a caption.
        for (texts, expected) in [
            (["今日は", "いい", "天気です。", "明日は", "雨"], ["今日はいい天気です。", "明日は雨"]),
            (["هل", "أنت", "بخير؟", "نعم", "شكرا"], ["هل أنت بخير؟", "نعم شكرا"]),
        ] {
            let tokens = texts.enumerated().map { tok("l\($0)", $1, 0.5 * Double($0), 0.5 * Double($0) + 0.5) }
            let saved = FrameSearch.parse(try TranscriptFile.vtt.text(title: "", document: fileDoc(tokens), segments: wholeClip))
            #expect(saved.cues.map(\.text) == expected)
        }
        // Text without spaces, and a word longer than a line, still wrap. Japanese characters are twice as wide.
        for (long, limit) in [(String(repeating: "東京の空はとても青い", count: 6), 21), (String(repeating: "a", count: 100), 42)] {
            let saved = FrameSearch.parse(try TranscriptFile.vtt.text(title: "", document: fileDoc([tok("long", long, 1, 7)]),
                                                                      segments: wholeClip))
            let lines = saved.cues.flatMap { $0.text.split(separator: "\n") }
            #expect(lines.joined() == long && lines.allSatisfy { $0.count <= limit } && lines.count <= 2 * saved.cues.count)
        }
    }

    @Test func deleteActsOnWhateverIsSelected() {
        func segment(_ kind: TimelineSegment.Kind, from start: Double) -> TimelineSegment {
            let start = CMTime(seconds: start, preferredTimescale: 600)
            let end = start + CMTime(value: 1, timescale: 1)
            return TimelineSegment(kind: kind, startTime: start, endTime: end, sourceStartTime: start, sourceEndTime: end)
        }
        let first = segment(.clip, from: 0), second = segment(.clip, from: 1)
        let freeze = segment(.freeze, from: 2), gap = segment(.gap, from: 3)
        let title = UUID(), effect = UUID()
        func target(_ selection: TimelineSelection) -> TimelineDeleteTarget? {
            TimelineDeleteTarget.resolve(selection, segments: [first, second, freeze, gap], titles: [title], effects: [effect])
        }
        #expect(target(TimelineSelection(shot: second.id)) == .shot(second.id))
        #expect(target(TimelineSelection(shot: freeze.id)) == .freeze(freeze.id))
        #expect(target(TimelineSelection(shot: gap.id)) == .gap(gap.id))
        #expect(target(TimelineSelection(title: title)) == .title(title))
        #expect(target(TimelineSelection(effect: effect)) == .effect(effect))
        #expect(target(TimelineSelection(cut: second.sectionID)) == .cut(second.sectionID))
    }
}
