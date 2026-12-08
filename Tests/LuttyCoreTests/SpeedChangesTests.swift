import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpeedChangesTests {
    // MARK: - SpeedRamp Math & Spline Invariants

    @Test func fritschCarlsonSplineStaysPositiveAndMonotoneOnSteepTransitions() throws {
        let steep = try #require(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 0.1),
            SpeedRampPoint(sourceFraction: 0.25, rate: 16.0),
            SpeedRampPoint(sourceFraction: 0.5, rate: 0.1),
            SpeedRampPoint(sourceFraction: 0.75, rate: 16.0),
            SpeedRampPoint(sourceFraction: 1.0, rate: 0.25),
        ]))
        var previousEdited = -1.0
        for step in 0...500 {
            let u = Double(step) / 500.0
            let s = steep.slowness(atSourceFraction: u)
            let r = steep.rate(atSourceFraction: u)
            #expect(s > 0 && s.isFinite)
            #expect(r >= SpeedRamp.minRate - 1e-6 && r <= SpeedRamp.maxRate + 1e-6)
            let edited = steep.editedFraction(forSourceFraction: u)
            #expect(edited >= previousEdited - 1e-12)
            previousEdited = edited
        }
        #expect(abs(steep.editedFraction(forSourceFraction: 0)) < 1e-12)
        #expect(abs(steep.editedFraction(forSourceFraction: 1) - 1.0) < 1e-12)
    }

    @Test func closedFormIntegralMatchesSimpsonQuadratureAndNewtonInverseRoundTrips() throws {
        let ramp = try #require(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 1.0),
            SpeedRampPoint(sourceFraction: 0.25, rate: 0.25),
            SpeedRampPoint(sourceFraction: 0.65, rate: 3.5),
            SpeedRampPoint(sourceFraction: 1.0, rate: 0.5),
        ]))

        // Piecewise composite Simpson's rule across each smooth polynomial subinterval [a, b] up to `end`.
        let knots = ramp.points.map(\.sourceFraction)
        func simpsonIntegral(to end: Double) -> Double {
            guard end > 0 else { return 0 }
            var total = 0.0
            for idx in 0..<(knots.count - 1) {
                let a = knots[idx]
                let b = min(end, knots[idx + 1])
                guard b > a else { break }
                let mid = 0.5 * (a + b)
                // Single-panel Simpson's rule is exact for degree <= 3 polynomials on [a, b].
                total += (b - a) / 6.0 * (
                    ramp.slowness(atSourceFraction: a)
                    + 4.0 * ramp.slowness(atSourceFraction: mid)
                    + ramp.slowness(atSourceFraction: b)
                )
            }
            return total
        }

        for i in 0...20 {
            let u = Double(i) / 20.0
            let exact = ramp.cumulativeSlowness(atSourceFraction: u)
            let numeric = simpsonIntegral(to: u)
            #expect(abs(exact - numeric) < 1e-9, "Integral mismatch at u=\(u): exact=\(exact) numeric=\(numeric)")

            let edited = ramp.editedFraction(forSourceFraction: u)
            let recovered = ramp.sourceFraction(forEditedFraction: edited)
            #expect(abs(recovered - u) < 1e-6, "Inverse mismatch at u=\(u): recovered=\(recovered)")
        }
    }

    @Test func timeMapAndSplitPreserveDurationAndRateContinuityOnRamps() throws {
        let sourceDuration = CMTime(value: 4, timescale: 1)
        var edits = TimelineEdits()
        let owner = try #require(edits.segments(sourceDuration: sourceDuration).first).id
        let ramp = SpeedRamp.pulseSlowMo(dipRate: 0.25)
        let applied = edits.setSpeedRamp(segmentID: owner, ramp: ramp, audioMode: .varispeed, slowMotionMethod: .blend, sourceDuration: sourceDuration)
        #expect(applied)

        let segments = edits.segments(sourceDuration: sourceDuration)
        try #require(segments.count == 1)
        let seg = segments[0]
        #expect(seg.ramp == ramp)
        #expect(seg.audioMode == .varispeed)
        #expect(seg.slowMotionMethod == .blend)

        let totalEdited = seg.endTime
        let map = TimelineTimeMap(segments: segments, sourceDuration: sourceDuration)
        for i in 0..<20 {
            let frac = Double(i) / 20.0
            let editedTime = CMTime(seconds: totalEdited.seconds * frac, preferredTimescale: TimelineEdits.timeScale)
            let samples = map.samples(atEditedTime: editedTime)
            let sample = try #require(samples.first)
            #expect(sample.kind == .clip)
            #expect(sample.sourceTime >= .zero && sample.sourceTime <= sourceDuration)
            #expect(sample.instantaneousRate >= 0.24 && sample.instantaneousRate <= 1.01)
            let roundTripped = map.editedTimes(forSourceTime: sample.sourceTime)
            #expect(!roundTripped.isEmpty)
            #expect(abs(roundTripped[0].seconds - editedTime.seconds) < 0.002)
        }

        let visible = map.visibleEditedRanges(forSourceRange: CMTimeRange(start: CMTime(value: 1, timescale: 1), duration: CMTime(value: 2, timescale: 1)))
        #expect(visible.count == 1)
        #expect(visible[0].duration.seconds > 2.0)

        // Split at midpoint in source time (2.0 s) via edited time at source 2.0 s
        let midEdited = try #require(map.editedTimes(forSourceTime: CMTime(value: 2, timescale: 1)).first)
        let rateBeforeCut = ramp.rate(atSourceFraction: 0.5)
        let splitID = edits.split(at: midEdited, sourceDuration: sourceDuration)
        #expect(splitID != nil)

        let splitSegments = edits.segments(sourceDuration: sourceDuration)
        try #require(splitSegments.count == 2)
        let leftRamp = try #require(splitSegments[0].ramp)
        let rightRamp = try #require(splitSegments[1].ramp)
        #expect(splitSegments[0].audioMode == .varispeed)
        #expect(splitSegments[1].audioMode == .varispeed)
        #expect(splitSegments[0].slowMotionMethod == .blend)
        #expect(splitSegments[1].slowMotionMethod == .blend)

        let splitTotal = splitSegments.last!.endTime.seconds
        #expect(abs(splitTotal - totalEdited.seconds) < 0.005)
        #expect(abs(leftRamp.rate(atSourceFraction: 1.0) - rateBeforeCut) < 0.02)
        #expect(abs(rightRamp.rate(atSourceFraction: 0.0) - rateBeforeCut) < 0.02)
    }

    // MARK: - High-FPS Conform

    @Test func highFPSConformComputesExactRationalRatiosAndClearConform() throws {
        let cases: [(Double, FrameRate, Int32, Int32)] = [
            (120.0, .rate30, 1, 4),
            (119.88, .ntsc29_97, 1, 4),
            (120.0, .rate24, 1, 5),
            (120.0, .rate25, 5, 24),
            (60.0, .rate30, 1, 2),
            (60.0, .rate24, 2, 5),
        ]
        for (sourceFPS, target, expectedNum, expectedDen) in cases {
            let ratio = try #require(HighFPSConform.rate(from: sourceFPS, to: target))
            #expect(ratio.numerator == expectedNum && ratio.denominator == expectedDen,
                    "Unexpected conform ratio for \(sourceFPS)->\(target.title): \(ratio)")
        }

        let sourceDuration = CMTime(value: 1, timescale: 2) // 0.5s @ 120fps = 60 frames
        var edits = TimelineEdits()
        let conformedOK = edits.conform(sourceFPS: 120.0, sourceFrameDuration: CMTime(value: 1, timescale: 120),
                                        to: .rate30, sourceDuration: sourceDuration)
        #expect(conformedOK)
        #expect(edits.conformedFrameRate == .rate30)
        let segments = edits.segments(sourceDuration: sourceDuration)
        try #require(segments.count == 1)
        #expect(segments[0].isConformed)
        #expect(segments[0].rationalRate == RationalRate(numerator: 1, denominator: 4))
        #expect(abs(segments[0].end - 2.0) < 1e-6)

        // Frame index mapping at 30fps conformed cadence -> 60 frames total.
        let map = TimelineTimeMap(segments: segments, sourceDuration: sourceDuration, conformedFrameRate: .rate30)
        #expect(map.frameIndex(atEditedTime: CMTime(value: 30, timescale: 30)) == 30)
        #expect(map.editedTime(forFrameIndex: 30) == CMTime(value: 1, timescale: 1))

        // Clear conform
        let clearedOK = edits.conform(sourceFPS: 120.0, sourceFrameDuration: CMTime(value: 1, timescale: 120),
                                      to: nil, sourceDuration: sourceDuration)
        #expect(clearedOK)
        #expect(edits.conformedFrameRate == nil)
        #expect(!edits.hasRetimeEdits)
    }

    // MARK: - Overlay Retiming & Atomic EditHistory Undo

    @Test func timelineRetimingMapRemapsOverlaysAndUndoesAtomicallyInEditHistory() throws {
        let sourceDuration = CMTime(value: 6, timescale: 1)
        let oldTimeline = TimelineEdits()
        let owner = try #require(oldTimeline.segments(sourceDuration: sourceDuration).first).id

        // 1) Slow clip to 0.5x: timed overlay [2.0, 3.0] -> [4.0, 6.0], untimed global overlay unchanged.
        var slowed = oldTimeline
        let slowRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let slowedOK = slowed.setSpeed(segmentID: owner, rate: slowRate, sourceDuration: sourceDuration)
        #expect(slowedOK)
        var timed = TextOverlay()
        timed.content = "Timed"
        timed.start = 2.0
        timed.end = 3.0
        var global = TextOverlay()
        global.content = "Global"
        let mapSlow = TimelineRetimingMap(from: oldTimeline, to: slowed, sourceDuration: sourceDuration)
        let remappedSlow = mapSlow.remap([timed, global])
        #expect(abs((remappedSlow[0].start ?? -1) - 4.0) < 0.01)
        #expect(abs((remappedSlow[0].end ?? -1) - 6.0) < 0.01)
        #expect(remappedSlow[1].start == nil && remappedSlow[1].end == nil)

        // 2) Insert 2.0s freeze at 1.0s: overlay [2.0, 3.0] shifts by +2.0s -> [4.0, 5.0];
        //    overlay [0.5, 2.5] spanning the freeze extends end by +2.0s -> [0.5, 4.5].
        var frozen = oldTimeline
        let holdID = frozen.insertFreezeFrame(at: CMTime(value: 1, timescale: 1),
                                              duration: CMTime(value: 2, timescale: 1),
                                              sourceDuration: sourceDuration)
        #expect(holdID != nil)
        var spanning = TextOverlay()
        spanning.content = "Spanning"
        spanning.start = 0.5
        spanning.end = 2.5
        let mapFreeze = TimelineRetimingMap(from: oldTimeline, to: frozen, sourceDuration: sourceDuration)
        let remappedFreeze = mapFreeze.remap([timed, spanning])
        #expect(abs((remappedFreeze[0].start ?? -1) - 4.0) < 0.01)
        #expect(abs((remappedFreeze[0].end ?? -1) - 5.0) < 0.01)
        #expect(abs((remappedFreeze[1].start ?? -1) - 0.5) < 0.01)
        #expect(abs((remappedFreeze[1].end ?? -1) - 4.5) < 0.01)

        // 3) Deleting [2.0, 4.0] clamps an overlay [1.5, 3.5] cleanly without inverting (start <= end).
        var cutTimeline = oldTimeline
        let cut1Opt = cutTimeline.split(at: CMTime(value: 2, timescale: 1), sourceDuration: sourceDuration)
        let cut1 = try #require(cut1Opt)
        let cut2Opt = cutTimeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: sourceDuration)
        _ = try #require(cut2Opt)
        let deletedOK = cutTimeline.delete(segmentID: cut1, sourceDuration: sourceDuration.seconds)
        #expect(deletedOK)
        var clipped = TextOverlay()
        clipped.content = "Clipped"
        clipped.start = 1.5
        clipped.end = 3.5
        let mapCut = TimelineRetimingMap(from: oldTimeline, to: cutTimeline, sourceDuration: sourceDuration)
        let remappedCut = mapCut.remap([clipped])[0]
        #expect((remappedCut.start ?? 0) <= (remappedCut.end ?? 0))

        // 4) Atomic EditHistory undo restores BOTH timeline and textOverlays in one undo.
        let url = URL(fileURLWithPath: "/tmp/retime-atomic.mov")
        var beforeGrade = Grade()
        beforeGrade.timeline = oldTimeline
        beforeGrade.textOverlays = [timed, global]
        var afterGrade = beforeGrade
        afterGrade.timeline = slowed
        afterGrade.textOverlays = remappedSlow

        var history = EditHistory()
        history.record([EditHistoryChange(media: url, before: beforeGrade, after: afterGrade)],
                       label: "Set Speed (0.5×)", scope: .timeline)
        var currentGrades = [url: afterGrade]
        let undoneOpt = history.perform(
            .undo,
            scope: .timeline,
            current: { currentGrades[$0] },
            currentMark: { _ in .unmarked }
        )
        let undone = try #require(undoneOpt)
        for (mediaURL, restoredGrade) in undone.grades {
            currentGrades[mediaURL] = restoredGrade
        }
        #expect(currentGrades[url]?.timeline == oldTimeline)
        #expect(currentGrades[url]?.textOverlays == beforeGrade.textOverlays)
    }

    // MARK: - Linear-Light Frame Blend Accuracy

    @Test func linearFrameBlendMatchesAnalyticalMidpoint() throws {
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        // Use linear sRGB colors so 0.2 and 0.8 blend analytically to 0.5 at phase = 0.5.
        let linearCS = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let colorA = try #require(CGColor(colorSpace: linearCS, components: [0.2, 0.4, 0.0, 1.0]))
        let colorB = try #require(CGColor(colorSpace: linearCS, components: [0.8, 0.6, 1.0, 1.0]))
        let imgA = CIImage(color: CIColor(cgColor: colorA)).cropped(to: rect)
        let imgB = CIImage(color: CIColor(cgColor: colorB)).cropped(to: rect)

        let blended = SlowMotionSynthesizer.blendLinear(previous: imgA, next: imgB, phase: 0.5)
        let context = CIContext(options: [.workingColorSpace: linearCS])
        var pixel = [Float](repeating: 0, count: 4)
        context.render(blended, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
                       format: .RGBAf, colorSpace: linearCS)
        #expect(abs(pixel[0] - 0.5) < 1e-4, "R=\(pixel[0])")
        #expect(abs(pixel[1] - 0.5) < 1e-4, "G=\(pixel[1])")
        #expect(abs(pixel[2] - 0.5) < 1e-4, "B=\(pixel[2])")
        #expect(abs(pixel[3] - 1.0) < 1e-4, "A=\(pixel[3])")
    }

    // MARK: - RetimedAudioPlan Modes & Ramps

    @Test func retimedAudioPlanHonorsMuteVarispeedAndRamps() throws {
        let sourceDuration = CMTime(value: 3, timescale: 1)
        var edits = TimelineEdits()
        let s1 = try #require(edits.segments(sourceDuration: sourceDuration).first).id
        let s2Opt = edits.split(at: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        let s2 = try #require(s2Opt)
        let s3Opt = edits.split(at: CMTime(value: 2, timescale: 1), sourceDuration: sourceDuration)
        let s3 = try #require(s3Opt)
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let ok1 = edits.setSpeed(segmentID: s1, rate: half, audioMode: .mute, sourceDuration: sourceDuration)
        let ok2 = edits.setSpeed(segmentID: s2, rate: half, audioMode: .varispeed, sourceDuration: sourceDuration)
        let ok3 = edits.setSpeedRamp(segmentID: s3, ramp: .easeIn(), audioMode: .keepPitch, sourceDuration: sourceDuration)
        #expect(ok1 && ok2 && ok3)

        let segments = edits.segments(sourceDuration: sourceDuration)
        let plan = try RetimedAudioPlan(
            segments: segments,
            trackRange: CMTimeRange(start: .zero, duration: sourceDuration),
            sampleRate: 48_000
        )
        try #require(plan.runs.count == 3)
        #expect(plan.runs[0].sourceFrames == nil)
        #expect(plan.runs[0].audioMode == .mute)
        #expect(plan.runs[1].sourceFrames != nil && plan.runs[1].audioMode == .varispeed && plan.runs[1].ramp == nil)
        #expect(plan.runs[2].sourceFrames != nil && plan.runs[2].audioMode == .keepPitch && plan.runs[2].ramp != nil)
        // Verify ramped run source frame mapping stays strictly bounded inside [2s, 3s] = [96000, 144000].
        let run2 = plan.runs[2]
        let srcRange = try #require(run2.sourceFrames)
        let startSrc = try run2.sourceFrame(at: run2.editedFrames.lowerBound, sampleRate: 48_000, in: srcRange)
        let midSrc = try run2.sourceFrame(at: (run2.editedFrames.lowerBound + run2.editedFrames.upperBound) / 2,
                                          sampleRate: 48_000, in: srcRange)
        let endSrc = try run2.sourceFrame(at: run2.editedFrames.upperBound, sampleRate: 48_000, in: srcRange)
        #expect(startSrc >= 95_998 && startSrc <= 96_002)
        #expect(midSrc > startSrc && midSrc < endSrc)
        #expect(endSrc >= 143_998 && endSrc <= 144_002)
    }

    // MARK: - Automation v15 Round-Trip & Version Validation

    @Test func automationV15RoundTripsRampsPitchMethodConformAndRejectsV14AndV13() throws {
        let sourceDuration = CMTime(value: 4, timescale: 1)
        let before = Grade()
        var after = before
        let owner = try #require(after.timeline.segments(sourceDuration: sourceDuration).first).id
        let ramp = SpeedRamp.pulseSlowMo()
        let setRampOK = after.timeline.setSpeedRamp(segmentID: owner, ramp: ramp, audioMode: .varispeed,
                                                    slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        #expect(setRampOK)
        let step = try #require(try AutomationStep.capture(before: before, after: after, title: "Ramp"))
        let workflow = AutomationWorkflow(name: "Speed Ramp v15", steps: [step])
        #expect(AutomationWorkflow.currentVersion >= 15)
        #expect(workflow.version == 15)

        let data = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try decoded.validate()
        let replayed = try decoded.prepared(availableStyles: [:])
            .apply(to: before, isVideo: true, sourceDuration: sourceDuration.seconds)
        let replayedSeg = try #require(replayed.timeline.segments(sourceDuration: sourceDuration).first)
        #expect(replayedSeg.ramp == ramp)
        #expect(replayedSeg.audioMode == .varispeed)
        #expect(replayedSeg.slowMotionMethod == .opticalFlow)

        // Mislabelled v14 and v13 must fail validation.
        for badVersion in [13, 14] {
            var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            root["version"] = badVersion
            let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self,
                                                       from: JSONSerialization.data(withJSONObject: root))
            #expect(throws: LuttyError.self) { try mislabelled.validate() }
        }

        // Plain constant-speed workflow (default pitch/method, no ramp/conform) stays v8.
        var plainSlow = before
        let halfRate = try #require(RationalRate(numerator: 1, denominator: 2))
        let plainOK = plainSlow.timeline.setSpeed(segmentID: owner, rate: halfRate, sourceDuration: sourceDuration)
        #expect(plainOK)
        let v8Flow = AutomationWorkflow(name: "Plain slow",
                                        steps: [try #require(try AutomationStep.capture(before: before, after: plainSlow, title: "Slow"))])
        #expect(v8Flow.version == 8)
    }

    // MARK: - Regression Group 3 (Core): Clipped Speed-Ramp Audio Plan

    @Test func clippedRampAudioPlanRecordsTrimmedEditedFractionRangeAndSourceFrames() throws {
        let sourceDuration = CMTime(value: 2, timescale: 1)
        var edits = TimelineEdits()
        let owner = try #require(edits.segments(sourceDuration: sourceDuration).first).id
        let ramp = SpeedRamp.easeIn(from: 2.0, to: 0.5)
        let setRampOK = edits.setSpeedRamp(segmentID: owner, ramp: ramp, audioMode: .varispeed, sourceDuration: sourceDuration)
        try #require(setRampOK)
        let segments = edits.segments(sourceDuration: sourceDuration)

        // Leading trim: audio track starts at 0.5 s (0.5...2.0 s)
        let leadingPlan = try RetimedAudioPlan(
            segments: segments,
            trackRange: CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 3, timescale: 2)),
            sampleRate: 48_000
        )
        let leadingRun = try #require(leadingPlan.runs.first { $0.sourceFrames != nil })
        #expect(leadingRun.rampEditedFractionRange.lowerBound > 0.05)
        #expect(abs(leadingRun.rampEditedFractionRange.upperBound - 1.0) < 1e-6)
        let leadSrc = try #require(leadingRun.sourceFrames)
        let leadStart = try leadingRun.sourceFrame(at: leadingRun.editedFrames.lowerBound, sampleRate: 48_000, in: leadSrc)
        let leadMid = try leadingRun.sourceFrame(
            at: (leadingRun.editedFrames.lowerBound + leadingRun.editedFrames.upperBound) / 2,
            sampleRate: 48_000, in: leadSrc
        )
        let leadEnd = try leadingRun.sourceFrame(at: leadingRun.editedFrames.upperBound, sampleRate: 48_000, in: leadSrc)
        #expect(leadStart == leadSrc.lowerBound)
        #expect(leadMid > leadStart && leadMid < leadEnd)
        #expect(leadEnd == leadSrc.upperBound)

        // Trailing trim: audio track ends 0.5 s early (0.0...1.5 s)
        let trailingPlan = try RetimedAudioPlan(
            segments: segments,
            trackRange: CMTimeRange(start: .zero, duration: CMTime(value: 3, timescale: 2)),
            sampleRate: 48_000
        )
        let trailingRun = try #require(trailingPlan.runs.first { $0.sourceFrames != nil })
        #expect(abs(trailingRun.rampEditedFractionRange.lowerBound - 0.0) < 1e-6)
        #expect(trailingRun.rampEditedFractionRange.upperBound < 0.95)
        let trailSrc = try #require(trailingRun.sourceFrames)
        let trailMid = try trailingRun.sourceFrame(
            at: (trailingRun.editedFrames.lowerBound + trailingRun.editedFrames.upperBound) / 2,
            sampleRate: 48_000, in: trailSrc
        )
        #expect(trailMid > trailSrc.lowerBound && trailMid < trailSrc.upperBound)

        // Cache keys distinguish clipped vs unclipped edited fraction ranges
        let tmp = FileManager.default.temporaryDirectory.appending(path: "lutty-ramp-key-\(UUID()).bin")
        try Data([1, 2, 3, 4]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let identity = RampAudioRenderer.CacheIdentity(sourceURL: tmp, trackID: 1, sourceStart: 24_000, sourceEnd: 96_000)
        let keyFull = try #require(RampAudioRenderer.cacheKey(
            identity: identity, sampleRate: 48_000, channels: 1, editedFrames: 60_000,
            ramp: ramp, rampEditedFractionRange: 0.0...1.0, audioMode: .varispeed
        ))
        let keyClipped = try #require(RampAudioRenderer.cacheKey(
            identity: identity, sampleRate: 48_000, channels: 1, editedFrames: 60_000,
            ramp: ramp, rampEditedFractionRange: leadingRun.rampEditedFractionRange, audioMode: .varispeed
        ))
        #expect(keyFull != keyClipped)
    }

    // MARK: - Regression Group 4: Conformed Clip Subsequently Retimed & 240 -> 23.976

    @Test func conformedClipSplitAndRetimedTracksPerSectionConformedAndFilters240To23976() throws {
        let sourceDuration = CMTime(value: 1, timescale: 1)
        var edits = TimelineEdits()
        let conformOK = edits.conform(sourceFPS: 120.0, sourceFrameDuration: CMTime(value: 1, timescale: 120),
                                      to: .rate30, sourceDuration: sourceDuration)
        try #require(conformOK)
        let midEdited = CMTime(value: 2, timescale: 1) // 0.5 s source at 1/4 speed = 2.0 s edited
        let secondOpt = edits.split(at: midEdited, sourceDuration: sourceDuration)
        let secondID = try #require(secondOpt)

        // Both halves start conformed
        var segs = edits.segments(sourceDuration: sourceDuration)
        try #require(segs.count == 2)
        #expect(segs[0].isConformed && segs[1].isConformed)

        // Retime section 2 to 2x -> section 1 stays conformed, section 2 is no longer conformed
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let setDoubleOK = edits.setSpeed(segmentID: secondID, rate: doubleRate, sourceDuration: sourceDuration)
        try #require(setDoubleOK)
        segs = edits.segments(sourceDuration: sourceDuration)
        try #require(segs.count == 2)
        #expect(segs[0].isConformed == true)
        #expect(segs[1].isConformed == false)

        // Codable round-trip preserves per-section conformed state
        let roundTripped = try JSONDecoder().decode(TimelineEdits.self, from: JSONEncoder().encode(edits))
        let roundSegs = roundTripped.segments(sourceDuration: sourceDuration)
        try #require(roundSegs.count == 2)
        #expect(roundSegs[0].isConformed == true)
        #expect(roundSegs[1].isConformed == false)

        // Retime section 2 to slow 0.25x with opticalFlow -> section 1 stays nearest (conformed), section 2 uses opticalFlow
        let quarterRate = try #require(RationalRate(numerator: 1, denominator: 4))
        let setQuarterOK = edits.setSpeed(segmentID: secondID, rate: quarterRate,
                                          slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        try #require(setQuarterOK)
        segs = edits.segments(sourceDuration: sourceDuration)
        #expect(SlowMotionSynthesizer.effectiveMethod(for: segs[0], instantaneousRate: 0.25) == .nearest)
        #expect(SlowMotionSynthesizer.effectiveMethod(for: segs[1], instantaneousRate: 0.25) == .opticalFlow)

        // 240 fps -> 23.976 fps ratio (100/1001 < 0.1) is filtered cleanly and rejected without mutating edits
        #expect(HighFPSConform.rate(from: 240.0, to: .ntsc23_976) == nil)
        let targets240 = HighFPSConform.targets(forSourceFPS: 240.0)
        #expect(!targets240.contains(.ntsc23_976))
        #expect(targets240.contains(.rate24))
        #expect(targets240.contains(.rate30))
        let before240 = edits
        let rejected240 = edits.conform(sourceFPS: 240.0, to: .ntsc23_976, sourceDuration: sourceDuration)
        #expect(!rejected240)
        #expect(edits == before240)
    }

    // MARK: - Regression Group 5: TimelineRetimingMap Edge Cases

    @Test func timelineRetimingMapHandlesOneSidedOverlaysAndExistingOrInsertedFreezes() throws {
        let sourceDuration = CMTime(value: 6, timescale: 1)
        let base = TimelineEdits()
        let baseOwner = try #require(base.segments(sourceDuration: sourceDuration).first).id

        // 1) One-sided overlays (start-only and end-only)
        var slowed = base
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let slowedOK = slowed.setSpeed(segmentID: baseOwner, rate: half, sourceDuration: sourceDuration)
        try #require(slowedOK)
        var startOnly = TextOverlay()
        startOnly.content = "StartOnly"
        startOnly.start = 2.0
        startOnly.end = nil
        var endOnly = TextOverlay()
        endOnly.content = "EndOnly"
        endOnly.start = nil
        endOnly.end = 3.0
        let remappedOneSided = TimelineRetimingMap(from: base, to: slowed, sourceDuration: sourceDuration)
            .remap([startOnly, endOnly])
        #expect(abs((remappedOneSided[0].start ?? -1) - 4.0) < 0.01 && remappedOneSided[0].end == nil)
        #expect(remappedOneSided[1].start == nil && abs((remappedOneSided[1].end ?? -1) - 6.0) < 0.01)

        // 2) Overlay ending right before a newly inserted freeze stays before the freeze (half-open [start, end))
        var withFreeze = base
        let insertedFreezeID = withFreeze.insertFreezeFrame(at: CMTime(value: 1, timescale: 1),
                                                            duration: CMTime(value: 2, timescale: 1),
                                                            sourceDuration: sourceDuration)
        try #require(insertedFreezeID != nil)
        var endsAtFreezeStart = TextOverlay()
        endsAtFreezeStart.content = "EndsAtFreezeStart"
        endsAtFreezeStart.start = 0.0
        endsAtFreezeStart.end = 1.0
        let remappedBeforeNewFreeze = TimelineRetimingMap(from: base, to: withFreeze, sourceDuration: sourceDuration)
            .remap([endsAtFreezeStart])[0]
        #expect(abs((remappedBeforeNewFreeze.start ?? -1) - 0.0) < 0.01)
        #expect(abs((remappedBeforeNewFreeze.end ?? -1) - 1.0) < 0.01)

        // 3) Existing freeze [1.0, 3.0]: slowing section 0 ([0, 1.0]) to 0.5x shifts freeze to [2.0, 4.0].
        //    - Overlay ending at freeze start [0.0, 1.0] maps to [0.0, 2.0] (NOT [0.0, 4.0]).
        //    - Overlay ending INSIDE existing freeze [1.0, 2.0] preserves exact 1.0 s offset -> [2.0, 3.0].
        var slowedBeforeFreeze = withFreeze
        let firstSegID = try #require(withFreeze.segments(sourceDuration: sourceDuration).first).id
        let slowedBeforeOK = slowedBeforeFreeze.setSpeed(segmentID: firstSegID, rate: half, sourceDuration: sourceDuration)
        try #require(slowedBeforeOK)

        var insideFreeze = TextOverlay()
        insideFreeze.content = "InsideFreeze"
        insideFreeze.start = 1.0
        insideFreeze.end = 2.0

        let remappedExistingFreeze = TimelineRetimingMap(from: withFreeze, to: slowedBeforeFreeze,
                                                         sourceDuration: sourceDuration)
            .remap([endsAtFreezeStart, insideFreeze])
        #expect(abs((remappedExistingFreeze[0].start ?? -1) - 0.0) < 0.01)
        #expect(abs((remappedExistingFreeze[0].end ?? -1) - 2.0) < 0.01)
        #expect(abs((remappedExistingFreeze[1].start ?? -1) - 2.0) < 0.01)
        #expect(abs((remappedExistingFreeze[1].end ?? -1) - 3.0) < 0.01)
    }

    // MARK: - Regression Group 6: SpeedRamp Codable Validation, keepOnly Preservation, rampSourceTime, Automation Split/Merge & Linear Blend

    @Test func speedRampRejectsInvalidInputsAndKeepOnlyPreservesInteriorKnots() throws {
        // Direct initializer rejections: NaN/Inf, unsorted, bad endpoints, out-of-range rates, > 6 points, < 2 points
        #expect(SpeedRamp(points: [SpeedRampPoint(sourceFraction: 0, rate: 1)]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: .nan),
            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
        ]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: .infinity),
            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
        ]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.1, rate: 1.0),
            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
        ]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 1.0),
            SpeedRampPoint(sourceFraction: 0.9, rate: 1.0),
        ]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 1.0),
            SpeedRampPoint(sourceFraction: 0.6, rate: 0.5),
            SpeedRampPoint(sourceFraction: 0.4, rate: 0.5),
            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
        ]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 0.05),
            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
        ]) == nil)
        #expect(SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 1.0),
            SpeedRampPoint(sourceFraction: 1.0, rate: 17.0),
        ]) == nil)
        #expect(SpeedRamp(points: (0...6).map { SpeedRampPoint(sourceFraction: Double($0) / 6.0, rate: 1.0) }) == nil)

        // Codable JSON rejections
        let badPayloads: [String] = [
            #"{"points":[{"sourceFraction":0,"rate":1}]}"#,
            #"{"points":[{"sourceFraction":0.1,"rate":1},{"sourceFraction":1,"rate":1}]}"#,
            #"{"points":[{"sourceFraction":0,"rate":1},{"sourceFraction":0.6,"rate":0.5},{"sourceFraction":0.4,"rate":0.5},{"sourceFraction":1,"rate":1}]}"#,
            #"{"points":[{"sourceFraction":0,"rate":0.09},{"sourceFraction":1,"rate":1}]}"#,
            #"{"points":[{"sourceFraction":0,"rate":1},{"sourceFraction":1,"rate":16.5}]}"#,
            #"{"points":[{"sourceFraction":0,"rate":1},{"sourceFraction":0.15,"rate":1},{"sourceFraction":0.3,"rate":1},{"sourceFraction":0.45,"rate":1},{"sourceFraction":0.6,"rate":1},{"sourceFraction":0.75,"rate":1},{"sourceFraction":1,"rate":1}]}"#,
        ]
        for json in badPayloads {
            #expect(throws: DecodingError.self) {
                _ = try JSONDecoder().decode(SpeedRamp.self, from: Data(json.utf8))
            }
        }

        // keepOnly preserves interior knots of pulseSlowMo instead of collapsing to 2 points
        let sourceDuration = CMTime(value: 4, timescale: 1)
        var edits = TimelineEdits()
        let owner = try #require(edits.segments(sourceDuration: sourceDuration).first).id
        let pulseOK = edits.setSpeedRamp(segmentID: owner, ramp: .pulseSlowMo(dipRate: 0.25), sourceDuration: sourceDuration)
        try #require(pulseOK)
        let kept = edits.keepOnly(
            sourceRanges: [CMTime(value: 4, timescale: 10)..<CMTime(value: 36, timescale: 10)],
            sourceDuration: sourceDuration
        )
        #expect(kept)
        let keptSeg = try #require(edits.segments(sourceDuration: sourceDuration).first)
        let keptRamp = try #require(keptSeg.ramp)
        #expect(keptRamp.points.count >= 4, "Expected interior knots preserved, got \(keptRamp.points)")
        #expect(abs(keptRamp.rate(atSourceFraction: 0.5) - 0.25) < 0.02, "Midpoint dip rate=\(keptRamp.rate(atSourceFraction: 0.5))")

        // Non-standard timescale rampSourceTime never jumps back to sourceStartTime
        let oddStart = CMTime(value: 0, timescale: 44_100)
        let oddEnd = CMTime(value: 44_100 * 3 + 7, timescale: 44_100)
        let oddRamp = SpeedRamp.easeIn()
        let oddEditedEnd = oddRamp.editedDuration(forSourceDuration: oddEnd - oddStart)
        let oddSeg = TimelineSegment(
            kind: .clip, ramp: oddRamp,
            startTime: .zero, endTime: oddEditedEnd,
            sourceStartTime: oddStart, sourceEndTime: oddEnd
        )
        let nearEnd = oddSeg.rampSourceTime(forFraction: 1.0, strictlyBeforeEnd: true)
        #expect(nearEnd < oddEnd)
        #expect((oddEnd - nearEnd).seconds < 0.001, "Expected tick right before oddEnd, got \(nearEnd.seconds)")
    }

    @Test func automationSplitPreservesModesAndMergeGuardsRampsAndModes() throws {
        let sourceDuration = CMTime(value: 4, timescale: 1)
        let empty = TimelineEdits()
        var cut = empty
        let cutID = cut.split(at: CMTime(value: 2, timescale: 1), sourceDuration: sourceDuration)
        try #require(cutID != nil)
        let splitChange = try #require(cut.automationChange(from: empty, resetCuts: false))
        let plainMergeChange = try #require(empty.automationChange(from: cut, resetCuts: false))

        // Replay split onto a clip with varispeed + opticalFlow -> trailing half keeps BOTH modes
        var target = empty
        let owner = try #require(target.segments(sourceDuration: sourceDuration).first).id
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let targetSpeedOK = target.setSpeed(segmentID: owner, rate: half, audioMode: .varispeed,
                                            slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        try #require(targetSpeedOK)
        try target.applyAutomationChange(splitChange, sourceDuration: sourceDuration.seconds)
        let splitSegs = target.segments(sourceDuration: sourceDuration)
        try #require(splitSegs.count == 2)
        #expect(splitSegs[1].audioMode == .varispeed)
        #expect(splitSegs[1].slowMotionMethod == .opticalFlow)

        // Plain merge must throw if trailing half has differing audioMode, slowMotionMethod, or ramp
        var diffAudio = target
        let diffAudioOK = diffAudio.setSpeed(segmentID: splitSegs[1].id, rate: half, audioMode: .mute,
                                             slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        try #require(diffAudioOK)
        #expect(throws: LuttyError.self) {
            try diffAudio.applyAutomationChange(plainMergeChange, sourceDuration: sourceDuration.seconds)
        }

        var diffMethod = target
        let diffMethodOK = diffMethod.setSpeed(segmentID: splitSegs[1].id, rate: half, audioMode: .varispeed,
                                               slowMotionMethod: .blend, sourceDuration: sourceDuration)
        try #require(diffMethodOK)
        #expect(throws: LuttyError.self) {
            try diffMethod.applyAutomationChange(plainMergeChange, sourceDuration: sourceDuration.seconds)
        }

        var diffRamp = target
        let diffRampOK = diffRamp.setSpeedRamp(segmentID: splitSegs[1].id, ramp: .easeIn(), audioMode: .varispeed,
                                               slowMotionMethod: .opticalFlow, sourceDuration: sourceDuration)
        try #require(diffRampOK)
        #expect(throws: LuttyError.self) {
            try diffRamp.applyAutomationChange(plainMergeChange, sourceDuration: sourceDuration.seconds)
        }
    }

    @Test func linearFrameBlendOperatesInLinearLightOnGradeEngineWorkingSpaceAndPreservesHDR() throws {
        let engine = GradeEngine()
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        // Black (0.0) and White (1.0) in working Rec.709 space:
        // linear midpoint is 0.5 linear light, which encodes to ~0.70-0.74 in Rec.709 (NOT 0.5!).
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1, colorSpace: GradeEngine.rec709)!)
            .cropped(to: rect)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1, colorSpace: GradeEngine.rec709)!)
            .cropped(to: rect)
        let blended = SlowMotionSynthesizer.blendLinear(previous: black, next: white, phase: 0.5)
        var rec709Pixel = [Float](repeating: 0, count: 4)
        engine.context.render(blended, toBitmap: &rec709Pixel, rowBytes: 16,
                              bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
                              format: .RGBAf, colorSpace: GradeEngine.rec709)
        #expect(rec709Pixel[0] > 0.65 && rec709Pixel[0] < 0.78, "Expected Rec.709 encoded 0.5 linear light (~0.71), got \(rec709Pixel[0])")
        #expect(abs(rec709Pixel[3] - 1.0) < 1e-4, "Alpha must remain 1.0, got \(rec709Pixel[3])")

        // Extended HDR values (> 1.0) survive linear blend without clamping in extended linear working space
        let extLinear = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let hdrContext = CIContext(options: [.workingColorSpace: extLinear, .workingFormat: CIFormat.RGBAf.rawValue])
        let hdrA = CIImage(color: CIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0, colorSpace: extLinear)!)
            .cropped(to: rect)
        let hdrB = CIImage(color: CIColor(red: 4.0, green: 2.0, blue: 1.0, alpha: 1.0, colorSpace: extLinear)!)
            .cropped(to: rect)
        let hdrBlended = SlowMotionSynthesizer.blendLinear(previous: hdrA, next: hdrB, phase: 0.5)
        var hdrPixel = [Float](repeating: 0, count: 4)
        hdrContext.render(hdrBlended, toBitmap: &hdrPixel, rowBytes: 16,
                          bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
                          format: .RGBAf, colorSpace: extLinear)
        #expect(abs(hdrPixel[0] - 2.0) < 0.05, "HDR R=\(hdrPixel[0]), expected ~2.0")
        #expect(abs(hdrPixel[1] - 1.0) < 0.05, "HDR G=\(hdrPixel[1]), expected ~1.0")
        #expect(abs(hdrPixel[2] - 0.5) < 0.05, "HDR B=\(hdrPixel[2]), expected ~0.5")
        #expect(abs(hdrPixel[3] - 1.0) < 1e-3, "HDR A=\(hdrPixel[3])")
    }
}
