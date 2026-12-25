import AVFoundation
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpeedChangesTests {
    private let duration = CMTime(value: 1, timescale: 1)
    private let sample = CMTime(value: 1, timescale: 29)
    private let holdDuration = CMTime(value: 1, timescale: 7)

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

        // The steepest legal ramp never plays backwards or leaves the legal speeds.
        let steep = try #require(SpeedRamp(points: [(0, 0.1), (0.25, 16), (0.5, 0.1), (0.75, 16), (1, 0.25)].map {
            SpeedRampPoint(sourceFraction: $0.0, rate: $0.1)
        }))
        let fractions = (0...500).map { Double($0) / 500 }
        #expect(fractions.allSatisfy { steep.slowness(atSourceFraction: $0) > 0 && steep.slowness(atSourceFraction: $0).isFinite })
        #expect(fractions.allSatisfy {
            (SpeedRamp.minRate - 1e-6...SpeedRamp.maxRate + 1e-6).contains(steep.rate(atSourceFraction: $0))
        })
        let edited = fractions.map { steep.editedFraction(forSourceFraction: $0) }
        #expect(zip(edited, edited.dropFirst()).allSatisfy { $1 >= $0 - 1e-12 })
        #expect(abs(edited[0]) < 1e-12 && abs(edited[500] - 1) < 1e-12)

        for (name, points) in [
            "one point": [(0, 1)], "not a number": [(0, .nan), (1, 1)], "infinite": [(0, .infinity), (1, 1)],
            "starts late": [(0.1, 1), (1, 1)], "ends early": [(0, 1), (0.9, 1)],
            "out of order": [(0, 1), (0.6, 0.5), (0.4, 0.5), (1, 1)],
            "too slow": [(0, 0.05), (1, 1)], "too fast": [(0, 1), (1, 17)],
            "too many points": (0...6).map { (Double($0) / 6, 1) },
        ] as [String: [(Double, Double)]] {
            #expect(SpeedRamp(points: points.map { SpeedRampPoint(sourceFraction: $0.0, rate: $0.1) }) == nil, "\(name)")
            guard points.allSatisfy({ $0.1.isFinite }) else { continue }
            let stored = try JSONSerialization.data(withJSONObject: [
                "points": points.map { ["sourceFraction": $0.0, "rate": $0.1] },
            ])
            #expect(throws: DecodingError.self, "\(name)") { try JSONDecoder().decode(SpeedRamp.self, from: stored) }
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

        // Keeping only the middle of the shot keeps the points inside it, not just new ends.
        var trimmed = TimelineEdits()
        let whole = try #require(trimmed.segments(sourceDuration: sourceDuration).first).id
        let ramped = trimmed.setSpeedRamp(segmentID: whole, ramp: ramp, sourceDuration: sourceDuration)
        let kept = trimmed.keepOnly(sourceRanges: [CMTime(value: 4, timescale: 10)..<CMTime(value: 36, timescale: 10)],
                                    sourceDuration: sourceDuration)
        try #require(ramped && kept)
        let keptRamp = try #require(trimmed.segments(sourceDuration: sourceDuration).first?.ramp)
        #expect(keptRamp.points.count >= 4)
        #expect(abs(keptRamp.rate(atSourceFraction: 0.5) - 0.25) < 0.02)

        // The last time inside a ramp is just before its end, whatever the source's timescale.
        let oddEnd = CMTime(value: 44_100 * 3 + 7, timescale: 44_100)
        let oddRamp = SpeedRamp.easeIn()
        let odd = TimelineSegment(kind: .clip, ramp: oddRamp, startTime: .zero,
                                  endTime: oddRamp.editedDuration(forSourceDuration: oddEnd),
                                  sourceStartTime: .zero, sourceEndTime: oddEnd)
        let last = odd.rampSourceTime(forFraction: 1, strictlyBeforeEnd: true)
        #expect(last < oddEnd && (oddEnd - last).seconds < 0.001)
    }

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

        // After a split, each half is conformed until its own speed changes.
        var halves = TimelineEdits()
        let long = CMTime(value: 1, timescale: 1)
        let reconformed = halves.conform(sourceFPS: 120.0, sourceFrameDuration: CMTime(value: 1, timescale: 120),
                                         to: .rate30, sourceDuration: long)
        let cut = halves.split(at: CMTime(value: 2, timescale: 1), sourceDuration: long)
        let second = try #require(cut)
        #expect(reconformed && halves.segments(sourceDuration: long).map(\.isConformed) == [true, true])
        let slow = try #require(RationalRate(numerator: 1, denominator: 4))
        let changed = halves.setSpeed(segmentID: second, rate: slow, slowMotionMethod: .opticalFlow, sourceDuration: long)
        #expect(changed)
        let restored = try JSONDecoder().decode(TimelineEdits.self, from: JSONEncoder().encode(halves))
        for edits in [halves, restored] {
            let shots = edits.segments(sourceDuration: long)
            #expect(shots.map(\.isConformed) == [true, false])
            #expect(shots.map { SlowMotionSynthesizer.effectiveMethod(for: $0, instantaneousRate: 0.25) } == [.nearest, .opticalFlow])
        }

        // 240 to 23.976 would play slower than the slowest legal speed.
        #expect(HighFPSConform.rate(from: 240.0, to: .ntsc23_976) == nil)
        let targets = HighFPSConform.targets(forSourceFPS: 240.0)
        #expect(!targets.contains(.ntsc23_976) && targets.contains(.rate24) && targets.contains(.rate30))
        let accepted = halves.conform(sourceFPS: 240.0, to: .ntsc23_976, sourceDuration: long)
        #expect(!accepted && halves == restored)
    }

    @Test func rateAndFreezeUseExactTimesAndDistinctDisplayIDs() throws {
        var edits = TimelineEdits()
        let owner = try #require(edits.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 2, denominator: 4))
        let unit = try #require(RationalRate(numerator: 4, denominator: 4))
        #expect(edits.setSpeed(segmentID: owner, rate: slow, sourceDuration: duration) == true)
        let holdIDResult = edits.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration)
        let holdID = try #require(holdIDResult)
        let segments = edits.segments(sourceDuration: duration)
        try #require(segments.count == 3)
        #expect(Set(segments.map(\.id)).count == 3)
        #expect(segments.map(\.kind) == [.clip, .freeze, .clip])
        #expect(segments[0].id == owner)
        #expect(segments[0].rationalRate == slow && segments[2].rationalRate == slow)
        #expect(segments[1].id == holdID && segments[1].sourceStartTime == sample)
        #expect(segments[1].startTime == CMTime(value: 2, timescale: 29))
        #expect(segments[1].endTime == CMTime(value: 43, timescale: 203))
        #expect(segments[1].sourceStartTime == segments[2].sourceStartTime)

        let frozen = edits
        #expect(edits.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) == nil)
        #expect(edits.insertFreezeFrame(at: duration, duration: holdDuration, sourceDuration: duration) == nil)
        #expect(edits.insertFreezeFrame(at: .zero, duration: .zero, sourceDuration: duration) == nil)
        #expect(edits.setSpeed(segmentID: holdID, rate: unit, sourceDuration: duration) == false)
        #expect(edits.removeFreezeFrame(segmentID: segments[2].id) == false)
        #expect(edits == frozen)

        #expect(edits.delete(segmentID: holdID, sourceDuration: duration.seconds) == true)
        #expect(edits.setSpeed(segmentID: segments[2].id, rate: unit, sourceDuration: duration) == true)
        let clips = edits.segments(sourceDuration: duration)
        #expect(clips.map(\.id) == [owner, segments[2].id])
        #expect(clips[0].rationalRate == slow && clips[1].rationalRate == nil)
        let replacementResult = edits.insertFreezeFrame(at: sample, duration: holdDuration,
                                                               sourceDuration: duration)
        let replacement = try #require(replacementResult)
        #expect(replacement != holdID)
        #expect(edits.segments(sourceDuration: duration).map(\.id) == [owner, replacement, segments[2].id])
        let encoded = try JSONEncoder().encode(edits)
        let root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let stored = try #require(root["sections"] as? [[String: Any]])
        try #require(stored.count == 2)
        #expect(stored[0]["rateNumerator"] as? Int == 1 && stored[0]["holdID"] == nil)
        #expect(stored[1]["holdDurationValue"] as? Int == 1 && stored[1]["holdDurationTimeScale"] as? Int == 7)
        #expect(stored[1]["rateNumerator"] == nil && stored[1]["rateDenominator"] == nil)
        #expect(try JSONDecoder().decode(TimelineEdits.self, from: encoded) == edits)

        // Splitting a held shot leaves the hold on its first half, and both halves keep the speed.
        let long = CMTime(value: 3, timescale: 1), hold = CMTime(value: 2, timescale: 7)
        var held = TimelineEdits()
        let whole = try #require(held.segments(sourceDuration: long).first).id
        let faster = try #require(RationalRate(numerator: 3, denominator: 2))
        let heldFirstFrame = held.insertFreezeFrame(at: .zero, duration: hold, sourceDuration: long)
        try #require(heldFirstFrame != nil)
        let holdOnly = held
        #expect(held.setSpeed(segmentID: whole, rate: faster, sourceDuration: long) == true)
        #expect(held != holdOnly && held.hasEdits && held.changesPlayback)
        #expect(held.delete(segmentID: whole, sourceDuration: long.seconds) == false)
        #expect(held.split(at: .zero, sourceDuration: long) == nil && held.split(at: hold, sourceDuration: long) == nil)
        let cut = hold + CMTime(value: 1001, timescale: 45_000)
        let rightCut = held.split(at: cut, sourceDuration: long)
        let right = try #require(rightCut)
        let halves = held.segments(sourceDuration: long)
        #expect(halves.map(\.kind) == [.freeze, .clip, .clip])
        #expect(halves[0].sectionID == halves[1].id && halves[2].id == right)
        #expect(halves[1].rationalRate == faster && halves[2].rationalRate == faster)
        #expect(halves[2].sourceStartTime == CMTime(value: 1001, timescale: 30_000))
        #expect(halves[2].startTime == cut && halves[2].endTime == hold + CMTime(value: 2, timescale: 1))
        held.reset()
        #expect(held == TimelineEdits())

        // A removed or empty stretch can't be frozen or change speed.
        for ripple in [true, false] {
            var removed = TimelineEdits()
            removed.rippleDelete = ripple
            let second = removed.split(at: sample, sourceDuration: duration)
            let gone = try #require(second)
            try #require(removed.delete(segmentID: gone, sourceDuration: duration.seconds) == true)
            let before = removed
            #expect(removed.setSpeed(segmentID: gone, rate: slow, sourceDuration: duration) == false)
            #expect(removed.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) == nil)
            #expect(removed == before)
        }
    }

    /// Saves the change from `before` to `after` as a workflow, loads it, and applies it to `target`.
    private func replay(from before: Grade, to after: Grade, on target: Grade, version: Int = 8,
                        sourceDuration: CMTime? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws -> TimelineEdits {
        let step = try #require(try AutomationStep.capture(before: before, after: after, title: "Timeline"))
        let flow = AutomationWorkflow(name: "Timeline", steps: [step])
        #expect(flow.version == version && flow.requiresVideo && flow.requiresSourceDuration, sourceLocation: sourceLocation)
        let data = try JSONEncoder().encode(flow)

        // Labelled with an older version, the file is refused.
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for older in 1..<version {
            root["version"] = older
            let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: root))
            #expect(throws: LuttyError.self, "version \(older)", sourceLocation: sourceLocation) { try mislabelled.validate() }
        }

        let loaded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try loaded.validate()
        return try loaded.prepared(availableStyles: [:])
            .apply(to: target, isVideo: true, sourceDuration: (sourceDuration ?? duration).seconds).timeline
    }

    @Test func workflowReplaysExactSplitsAndSpeeds() throws {
        let plain = Grade()
        let owner = try #require(plain.timeline.segments(sourceDuration: duration).first).id
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        func edited(_ grade: Grade, _ edit: (inout TimelineEdits) -> Bool) throws -> Grade {
            var result = grade
            let changed = edit(&result.timeline)
            try #require(changed)
            return result
        }

        // Half speed and a freeze.
        let slowed = try edited(plain) { $0.setSpeed(segmentID: owner, rate: half, sourceDuration: duration) }
        let frozen = try edited(slowed) {
            $0.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) != nil
        }
        let replayed = try replay(from: plain, to: frozen, on: plain)
        for (made, wanted) in zip(replayed.segments(sourceDuration: duration), frozen.timeline.segments(sourceDuration: duration)) {
            #expect(made.kind == wanted.kind && made.rationalRate == wanted.rationalRate)
            #expect(made.startTime == wanted.startTime && made.endTime == wanted.endTime)
            #expect(made.sourceStartTime == wanted.sourceStartTime)
        }
        #expect(replayed.segments(sourceDuration: duration).count == 3)
        var again = plain
        again.timeline = replayed
        #expect(try replay(from: plain, to: frozen, on: again) == replayed)
        let prepared = try AutomationWorkflow(name: "Freeze", steps: [
            try #require(try AutomationStep.capture(before: plain, after: frozen, title: "Freeze")),
        ]).prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) { try prepared.apply(to: plain, isVideo: true) }
        #expect(throws: LuttyError.self) { try prepared.apply(to: plain, isVideo: false, sourceDuration: 1) }

        // A gap keeps the length that the shot had with its speed and freeze.
        var cut = try edited(plain) { $0.split(at: CMTime(value: 1, timescale: 2), sourceDuration: duration) != nil }
        cut.timeline.rippleDelete = false
        let quarter = try #require(RationalRate(numerator: 1, denominator: 4))
        let retimed = try edited(cut) {
            $0.setSpeed(segmentID: owner, rate: quarter, sourceDuration: duration)
                && $0.insertFreezeFrame(at: .zero, duration: holdDuration, sourceDuration: duration) != nil
        }
        let secondStart = try #require(retimed.timeline.segments(sourceDuration: duration).last).startTime
        let gapped = try edited(retimed) { $0.delete(segmentID: owner, sourceDuration: duration.seconds) }
        let gap = gapped.timeline.segments(sourceDuration: duration)
        #expect(gap.map(\.kind) == [.gap, .clip])
        #expect(gap[0].endTime == secondStart && gap[1].startTime == secondStart)
        #expect(try JSONDecoder().decode(TimelineEdits.self, from: JSONEncoder().encode(gapped.timeline)) == gapped.timeline)
        #expect(try replay(from: retimed, to: gapped, on: cut).segments(sourceDuration: duration) == gap)

        // A split takes the speed of the clip it is replayed on, unless the workflow changed that half's speed.
        let split = try edited(slowed) { $0.split(at: CMTime(value: 2, timescale: 29), sourceDuration: duration) != nil }
        #expect(try replay(from: slowed, to: split, on: slowed).segments(sourceDuration: duration).map(\.sourceStartTime)
            == [.zero, sample])
        let right = try #require(split.timeline.segments(sourceDuration: duration).last).id
        let unit = try #require(RationalRate(numerator: 1, denominator: 1))
        let mixed = try edited(split) { $0.setSpeed(segmentID: right, rate: unit, sourceDuration: duration) }
        let fast = try edited(slowed) { $0.setSpeed(segmentID: owner, rate: double, sourceDuration: duration) }
        let inherited = try replay(from: slowed, to: mixed, on: fast).segments(sourceDuration: duration)
        #expect(inherited.map(\.sourceStartTime) == [.zero, sample])
        #expect(inherited.map(\.rationalRate) == [double, nil])

        // A cut lands on the same source time, and is refused on a clip that ends before it.
        let sourceTime = CMTime(value: 100, timescale: 2_999)
        let exact = try edited(plain) { $0.split(at: sourceTime, sourceDuration: duration) != nil }
        #expect(try replay(from: plain, to: exact, on: plain).segments(sourceDuration: duration).map(\.sourceStartTime)
            == [.zero, sourceTime])
        #expect(throws: LuttyError.self) {
            try replay(from: plain, to: exact, on: plain, sourceDuration: CMTime(value: 1, timescale: 50))
        }

        // Resetting the speed leaves the target's freeze, and removing a freeze leaves its speed.
        let held = try edited(plain) { $0.insertFreezeFrame(at: .zero, duration: holdDuration, sourceDuration: duration) != nil }
        var target = try edited(slowed) { $0.insertFreezeFrame(at: .zero, duration: holdDuration, sourceDuration: duration) != nil }
        target.timeline.rippleDelete = false
        let withoutSpeed = try replay(from: slowed, to: plain, on: target)
        #expect(withoutSpeed.segments(sourceDuration: duration).map(\.kind) == [.freeze, .clip])
        #expect(withoutSpeed.segments(sourceDuration: duration).last?.rationalRate == nil && !withoutSpeed.rippleDelete)
        let withoutHold = try replay(from: held, to: plain, on: target)
        #expect(withoutHold.segments(sourceDuration: duration).map(\.id) == [owner])
        #expect(withoutHold.segments(sourceDuration: duration).first?.rationalRate == half && !withoutHold.rippleDelete)

        // A ramp, its sound and its slow-motion method.
        let ramped = try edited(plain) {
            $0.setSpeedRamp(segmentID: owner, ramp: .pulseSlowMo(), audioMode: .varispeed, slowMotionMethod: .opticalFlow,
                            sourceDuration: duration)
        }
        let curve = try replay(from: plain, to: ramped, on: plain, version: 15).segments(sourceDuration: duration)
        #expect(curve.map(\.ramp) == [.pulseSlowMo()])
        #expect(curve.first?.audioMode == .varispeed && curve.first?.slowMotionMethod == .opticalFlow)

        // Per-shot volume changes version at 20, inherit across splits, and replay after a split in one step.
        let louder = try edited(plain) { $0.setShotVolume(segmentID: owner, gainDB: 4.5, sourceDuration: duration) }
        let replayedVolume = try replay(from: plain, to: louder, on: plain, version: 20)
        #expect(replayedVolume.shotVolume(segmentID: owner) == 4.5)
        #expect(replayedVolume.segments(sourceDuration: duration).map(\.gainDB) == [4.5])

        let splitSameVolume = try edited(louder) { $0.split(at: CMTime(value: 1, timescale: 2), sourceDuration: duration) != nil }
        let splitOnlyStep = try #require(try AutomationStep.capture(before: louder, after: splitSameVolume, title: "Split"))
        let splitOnlyFlow = AutomationWorkflow(name: "Split", steps: [splitOnlyStep])
        #expect(splitOnlyFlow.version < 20)
        let targetWithOwnVol = try edited(plain) { $0.setShotVolume(segmentID: owner, gainDB: 2.0, sourceDuration: duration) }
        let inheritedVol = try splitOnlyFlow.prepared(availableStyles: [:])
            .apply(to: targetWithOwnVol, isVideo: true, sourceDuration: duration.seconds).timeline
        #expect(inheritedVol.segments(sourceDuration: duration).map(\.gainDB) == [2.0, 2.0])

        let splitRightID = try #require(splitSameVolume.timeline.segments(sourceDuration: duration).last).id
        let splitAndVol = try edited(splitSameVolume) { $0.setShotVolume(segmentID: splitRightID, gainDB: -3.0, sourceDuration: duration) }
        let replayedSplitVol = try replay(from: louder, to: splitAndVol, on: targetWithOwnVol, version: 20)
        #expect(replayedSplitVol.segments(sourceDuration: duration).map(\.gainDB) == [2.0, -3.0])

        // Old workflow JSON without `levelChanges` still decodes and validates; invalid levelChanges fail validation.
        let legacyCutStep = try #require(try AutomationStep.capture(before: plain, after: cut, title: "Cut"))
        let legacyFlowData = try JSONEncoder().encode(AutomationWorkflow(name: "Legacy", steps: [legacyCutStep]))
        #expect(!String(decoding: legacyFlowData, as: UTF8.self).contains("levelChanges"))
        let decodedLegacy = try JSONDecoder().decode(AutomationWorkflow.self, from: legacyFlowData)
        try decodedLegacy.validate()

        let invalidLevelJSON = Data(#"""
        {
          "reset": false,
          "addedBoundaries": [],
          "removedBoundaries": [],
          "dispositions": [],
          "levelChanges": [{"start":{"value":0,"timescale":120000},"gainDB":25.0}]
        }
        """#.utf8)
        let invalidLevelChange = try JSONDecoder().decode(TimelineEdits.AutomationChange.self, from: invalidLevelJSON)
        #expect(throws: LuttyError.self) { try invalidLevelChange.validate() }
    }

    /// Undoing a split by replay joins two shots, so it is refused when they no longer match.
    @Test func replayedSplitKeepsSpeedsAndRefusesToJoinShotsThatDiffer() throws {
        let sourceDuration = CMTime(value: 4, timescale: 1)
        let middle = CMTime(value: 2, timescale: 1)
        let plain = TimelineEdits()
        let owner = try #require(plain.segments(sourceDuration: sourceDuration).first).id
        var cut = plain
        try #require(cut.split(at: middle, sourceDuration: sourceDuration) != nil)
        let split = try #require(cut.automationChange(from: plain, resetCuts: false))
        let join = try #require(plain.automationChange(from: cut, resetCuts: false))

        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        var original = plain
        try #require(original.setSpeed(segmentID: owner, rate: half, audioMode: .varispeed, slowMotionMethod: .opticalFlow,
                                       sourceDuration: sourceDuration) == true)
        try #require(original.insertFreezeFrame(at: .zero, duration: holdDuration, sourceDuration: sourceDuration) != nil)
        var target = original
        try target.applyAutomationChange(split, sourceDuration: sourceDuration.seconds)
        let shots = target.segments(sourceDuration: sourceDuration)
        #expect(shots.map(\.kind) == [.freeze, .clip, .clip])
        #expect(shots.dropFirst().allSatisfy {
            $0.rationalRate == half && $0.audioMode == .varispeed && $0.slowMotionMethod == .opticalFlow
        })
        var joined = target
        try joined.applyAutomationChange(join, sourceDuration: sourceDuration.seconds)
        #expect(joined == original)

        let second = try #require(shots.last).id
        func setSecond(_ edits: inout TimelineEdits, _ rate: RationalRate, _ audio: SegmentAudioSpeedMode,
                       _ method: SlowMotionMethod) -> Bool {
            edits.setSpeed(segmentID: second, rate: rate, audioMode: audio, slowMotionMethod: method, sourceDuration: sourceDuration)
        }
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let changes: [(name: String, edit: (inout TimelineEdits) -> Bool)] = [
            ("speed", { setSecond(&$0, double, .varispeed, .opticalFlow) }),
            ("sound", { setSecond(&$0, half, .mute, .opticalFlow) }),
            ("slow-motion method", { setSecond(&$0, half, .varispeed, .blend) }),
            ("ramp", {
                $0.setSpeedRamp(segmentID: second, ramp: .easeIn(), audioMode: .varispeed, slowMotionMethod: .opticalFlow,
                                sourceDuration: sourceDuration)
            }),
            ("freeze", { $0.insertFreezeFrame(at: middle, duration: holdDuration, sourceDuration: sourceDuration) != nil }),
        ]
        for change in changes {
            var differing = target
            let changed = change.edit(&differing)
            try #require(changed, "\(change.name)")
            let before = differing
            #expect(throws: LuttyError.self, "A different \(change.name)") {
                try differing.applyAutomationChange(join, sourceDuration: sourceDuration.seconds)
            }
            #expect(differing == before, "A different \(change.name)")
        }

        // The same holds for undoing a freeze, which made its own cut.
        var frozen = plain
        try #require(frozen.insertFreezeFrame(at: middle, duration: holdDuration, sourceDuration: sourceDuration) != nil)
        let thaw = try #require(plain.automationChange(from: frozen, resetCuts: false))
        var reverted = frozen
        try reverted.applyAutomationChange(thaw, sourceDuration: sourceDuration.seconds)
        #expect(reverted == plain)
        for addsFreeze in [false, true] {
            var differing = frozen
            let last = try #require(differing.segments(sourceDuration: sourceDuration).last).id
            let changed = addsFreeze
                ? differing.insertFreezeFrame(at: CMTime(value: 3, timescale: 1), duration: holdDuration,
                                              sourceDuration: sourceDuration) != nil
                : differing.setSpeed(segmentID: last, rate: double, sourceDuration: sourceDuration)
            try #require(changed)
            let before = differing
            #expect(throws: LuttyError.self) { try differing.applyAutomationChange(thaw, sourceDuration: sourceDuration.seconds) }
            #expect(differing == before)
        }

        // Joining two shots with differing volumes succeeds, keeps the left volume, and replays any later change.
        var differingVolumes = target
        try #require(differingVolumes.setShotVolume(segmentID: owner, gainDB: 4.0, sourceDuration: sourceDuration) == true)
        try #require(differingVolumes.setShotVolume(segmentID: second, gainDB: -3.0, sourceDuration: sourceDuration) == true)
        var joinedVolumes = differingVolumes
        try joinedVolumes.applyAutomationChange(join, sourceDuration: sourceDuration.seconds)
        #expect(joinedVolumes.segments(sourceDuration: sourceDuration).filter { $0.kind == .clip }.map(\.gainDB) == [4.0])

        var joinedAndAdjusted = joinedVolumes
        try #require(joinedAndAdjusted.setShotVolume(segmentID: owner, gainDB: 6.0, sourceDuration: sourceDuration) == true)
        let mergeAndBoost = try #require(joinedAndAdjusted.automationChange(from: differingVolumes, resetCuts: false))
        var replayedMergeBoost = differingVolumes
        try replayedMergeBoost.applyAutomationChange(mergeAndBoost, sourceDuration: sourceDuration.seconds)
        #expect(replayedMergeBoost.segments(sourceDuration: sourceDuration).filter { $0.kind == .clip }.map(\.gainDB) == [6.0])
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

        // Halfway between 0.2 and 0.8 in linear light is 0.5.
        let linear = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let ends = try [[0.2, 0.4, 0.0, 1.0], [0.8, 0.6, 1.0, 1.0]].map { (components: [CGFloat]) in
            CIImage(color: CIColor(cgColor: try #require(CGColor(colorSpace: linear, components: components)))).cropped(to: rect)
        }
        var middle = [Float](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: linear]).render(
            SlowMotionSynthesizer.blendLinear(previous: ends[0], next: ends[1], phase: 0.5), toBitmap: &middle, rowBytes: 16,
            bounds: CGRect(x: 4, y: 4, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
        #expect(zip(middle, [0.5, 0.5, 0.5, 1]).allSatisfy { abs($0 - $1) < 1e-4 }, "\(middle)")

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
