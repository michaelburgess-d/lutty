import AVFoundation
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineRetimeAuthoringTests {
    private let duration = CMTime(value: 1, timescale: 1)
    private let sample = CMTime(value: 1, timescale: 29)
    private let holdDuration = CMTime(value: 1, timescale: 7)

    private func capture(_ before: Grade, _ after: Grade) throws -> AutomationStep {
        try #require(try AutomationStep.capture(before: before, after: after, title: "Timeline"))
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
    }

    @Test func freezeRejectsGapAndRemovedSourceRanges() throws {
        for ripple in [true, false] {
            var edits = TimelineEdits()
            edits.rippleDelete = ripple
            let splitResult = edits.split(at: sample, sourceDuration: duration)
            let split = try #require(splitResult)
            try #require(edits.delete(segmentID: split, sourceDuration: duration.seconds) == true)
            let before = edits
            let speed = try #require(RationalRate(numerator: 1, denominator: 2))
            #expect(edits.setSpeed(segmentID: split, rate: speed, sourceDuration: duration) == false)
            #expect(edits.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) == nil)
            #expect(edits == before)
        }
    }

    @Test func workflowReplaysExactSplitThenRetimeAndRejectsMislabelledFiles() throws {
        let before = Grade()
        var after = before
        let owner = try #require(after.timeline.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        try #require(after.timeline.setSpeed(segmentID: owner, rate: slow, sourceDuration: duration) == true)
        try #require(after.timeline.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) != nil)
        let flow = AutomationWorkflow(name: "Freeze and slow down", steps: [try capture(before, after)])
        #expect(flow.version == 8 && flow.requiresVideo && flow.requiresSourceDuration)
        let data = try JSONEncoder().encode(flow)
        let loaded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        let prepared = try loaded.prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) { try prepared.apply(to: before, isVideo: true) }
        #expect(throws: LuttyError.self) { try prepared.apply(to: before, isVideo: false, sourceDuration: duration.seconds) }
        let replay = try prepared.apply(to: before, isVideo: true, sourceDuration: duration.seconds)
        let original = after.timeline.segments(sourceDuration: duration)
        let replayed = replay.timeline.segments(sourceDuration: duration)
        #expect(replayed.map(\.sourceStartTime) == original.map(\.sourceStartTime))
        #expect(replayed.map(\.startTime) == original.map(\.startTime))
        #expect(replayed.map(\.endTime) == original.map(\.endTime))
        #expect(replayed.map(\.rationalRate) == original.map(\.rationalRate))
        let repeated = try prepared.apply(to: replay, isVideo: true, sourceDuration: duration.seconds)
        #expect(repeated.timeline == replay.timeline)
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for version in 1...7 {
            root["version"] = version
            let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self,
                                                       from: JSONSerialization.data(withJSONObject: root))
            #expect(throws: LuttyError.self) { try mislabelled.validate() }
        }
    }

    @Test func workflowsApplyAndClearRetimeOnMatroska() async throws {
        let before = Grade()
        var after = before
        let owner = try #require(before.timeline.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        try #require(after.timeline.setSpeed(segmentID: owner, rate: slow, sourceDuration: duration) == true)
        let add = AutomationWorkflow(name: "Slow down", steps: [try capture(before, after)])
        let reset = AutomationWorkflow(name: "Restore speed", steps: [try capture(after, before)])
        let target = URL(fileURLWithPath: "/example.mkv")
        let prepared = try add.prepared(availableStyles: [:])
        let slowed = try await prepared.apply(to: before, source: target, sourceDuration: duration.seconds)
        #expect(slowed.timeline.hasRetimeEdits)
        let cleared = try await reset.prepared(availableStyles: [:])
            .apply(to: slowed, source: target, sourceDuration: duration.seconds)
        #expect(!cleared.timeline.hasRetimeEdits)
    }

    @Test func keepGapPreservesTheSpeedAndHoldDurationThroughAutomation() throws {
        var base = Grade()
        let second = base.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: duration)
        try #require(second != nil)
        let owner = try #require(base.timeline.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 4))
        var retimed = base
        try #require(retimed.timeline.setSpeed(segmentID: owner, rate: slow, sourceDuration: duration) == true)
        try #require(retimed.timeline.insertFreezeFrame(at: .zero, duration: holdDuration, sourceDuration: duration) != nil)
        let secondStart = try #require(retimed.timeline.segments(sourceDuration: duration).last).startTime
        var gapped = retimed
        gapped.timeline.rippleDelete = false
        try #require(gapped.timeline.delete(segmentID: owner, sourceDuration: duration.seconds) == true)
        let segments = gapped.timeline.segments(sourceDuration: duration)
        #expect(segments.map(\.kind) == [.gap, .clip])
        #expect(segments[0].endTime == secondStart && segments[1].startTime == secondStart)
        let stored = try JSONEncoder().encode(gapped.timeline)
        #expect(try JSONDecoder().decode(TimelineEdits.self, from: stored) == gapped.timeline)

        let workflow = AutomationWorkflow(name: "Keep retimed gap", steps: [try capture(retimed, gapped)])
        #expect(workflow.version == 8)
        let replay = try workflow.prepared(availableStyles: [:])
            .apply(to: base, isVideo: true, sourceDuration: duration.seconds)
        #expect(replay.timeline.segments(sourceDuration: duration) == segments)
    }

    @Test func splitInheritsTheTargetRateUntilAPatchOverridesIt() throws {
        var before = Grade()
        let owner = try #require(before.timeline.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        let fast = try #require(RationalRate(numerator: 2, denominator: 1))
        let unit = try #require(RationalRate(numerator: 1, denominator: 1))
        try #require(before.timeline.setSpeed(segmentID: owner, rate: slow, sourceDuration: duration) == true)

        var split = before
        let rightResult = split.timeline.split(at: CMTime(value: 2, timescale: 29), sourceDuration: duration)
        let right = try #require(rightResult)
        let pureCut = AutomationWorkflow(name: "Split", steps: [try capture(before, split)])
        #expect(pureCut.version == 8)
        let inherited = try pureCut.prepared(availableStyles: [:])
            .apply(to: before, isVideo: true, sourceDuration: duration.seconds)
        #expect(inherited.timeline.segments(sourceDuration: duration).map(\.sourceStartTime) == [.zero, sample])
        try #require(split.timeline.setSpeed(segmentID: right, rate: unit, sourceDuration: duration) == true)
        let retime = AutomationWorkflow(name: "Split and reset right", steps: [try capture(before, split)])

        var target = before
        try #require(target.timeline.setSpeed(segmentID: owner, rate: fast, sourceDuration: duration) == true)
        let result = try retime.prepared(availableStyles: [:])
            .apply(to: target, isVideo: true, sourceDuration: duration.seconds)
        let sections = result.timeline.segments(sourceDuration: duration)
        #expect(sections.map(\.sourceStartTime) == [.zero, sample])
        #expect(sections.map(\.rationalRate) == [fast, nil])
    }

    @Test func exactSourceCutsReplayWithoutRoundingAndRejectShortTargets() throws {
        let before = Grade()
        var after = before
        let sourceTime = CMTime(value: 100, timescale: 2_999)
        try #require(after.timeline.split(at: sourceTime, sourceDuration: duration) != nil)
        let workflow = AutomationWorkflow(name: "Exact cut", steps: [try capture(before, after)])
        #expect(workflow.version == 8)
        let data = try JSONEncoder().encode(workflow)
        let restored = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        let prepared = try restored.prepared(availableStyles: [:])
        let replay = try prepared.apply(to: before, isVideo: true, sourceDuration: duration.seconds)
        #expect(replay.timeline.segments(sourceDuration: duration).map(\.sourceStartTime) == [.zero, sourceTime])
        #expect(throws: LuttyError.self) {
            try prepared.apply(to: before, isVideo: true, sourceDuration: 0.02)
        }
    }

    @Test func resettingOneFieldPreservesOtherTargetEdits() throws {
        let before = Grade()
        var slowed = before
        let id = try #require(before.timeline.segments(sourceDuration: duration).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        try #require(slowed.timeline.setSpeed(segmentID: id, rate: slow, sourceDuration: duration) == true)
        var target = slowed
        let holdIDResult = target.timeline.insertFreezeFrame(at: .zero, duration: holdDuration,
                                                                    sourceDuration: duration)
        let holdID = try #require(holdIDResult)
        target.timeline.rippleDelete = false
        let resetRate = AutomationWorkflow(name: "Reset speed", steps: [try capture(slowed, before)])
        let rateResult = try resetRate.prepared(availableStyles: [:])
            .apply(to: target, isVideo: true, sourceDuration: duration.seconds)
        let afterRateReset = rateResult.timeline.segments(sourceDuration: duration)
        #expect(afterRateReset.map(\.id) == [holdID, id])
        #expect(afterRateReset.last?.rationalRate == nil)
        #expect(!rateResult.timeline.rippleDelete)

        var held = before
        try #require(held.timeline.insertFreezeFrame(at: .zero, duration: holdDuration, sourceDuration: duration) != nil)
        let removeHold = AutomationWorkflow(name: "Remove freeze", steps: [try capture(held, before)])
        let holdResult = try removeHold.prepared(availableStyles: [:])
            .apply(to: target, isVideo: true, sourceDuration: duration.seconds)
        #expect(holdResult.timeline.segments(sourceDuration: duration).map(\.id) == [id])
        #expect(holdResult.timeline.segments(sourceDuration: duration).first?.rationalRate == slow)
        #expect(!holdResult.timeline.rippleDelete)
    }

    @Test func undoingFreezeInsertionMergesOnlyMatchingSourceState() throws {
        let before = Grade()
        var frozen = before
        try #require(frozen.timeline.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) != nil)
        let undo = try #require(before.timeline.automationChange(from: frozen.timeline, resetCuts: false))
        var reverted = frozen.timeline
        try reverted.applyAutomationChange(undo, sourceDuration: duration.seconds)
        #expect(reverted == before.timeline)

        var conflicting = frozen.timeline
        let other = CMTime(value: 1, timescale: 2)
        let end = try #require(conflicting.segments(sourceDuration: duration).last).id
        let fast = try #require(RationalRate(numerator: 2, denominator: 1))
        try #require(conflicting.setSpeed(segmentID: end, rate: fast, sourceDuration: duration) == true)
        let snapshot = conflicting
        #expect(throws: LuttyError.self) { try conflicting.applyAutomationChange(undo, sourceDuration: duration.seconds) }
        #expect(conflicting == snapshot)

        var nested = frozen.timeline
        try #require(nested.insertFreezeFrame(at: other, duration: holdDuration, sourceDuration: duration) != nil)
        let nestedSnapshot = nested
        #expect(throws: LuttyError.self) { try nested.applyAutomationChange(undo, sourceDuration: duration.seconds) }
        #expect(nested == nestedSnapshot)
    }

    @Test func malformedPatchAndMismatchedIntervalFailAtomically() throws {
        let data = Data("""
            {"reset":false,"rippleDelete":false,"addedBoundaries":[],"removedBoundaries":[],"dispositions":[],
             "retime":{"boundaryTimes":[],"merges":[],"sections":[
               {"start":{"value":0,"timescale":1},"rate":{"numerator":2,"denominator":1}},
               {"start":{"value":1,"timescale":29},"hold":{"set":{"duration":{"value":1,"timescale":7}}}}
             ]}}
            """.utf8)
        let decoder = JSONDecoder()
        let incompatible = try decoder.decode(TimelineEdits.AutomationChange.self, from: data)
        let original = TimelineEdits()
        var edits = original
        #expect(throws: LuttyError.self) { try edits.applyAutomationChange(incompatible, sourceDuration: duration.seconds) }
        #expect(edits == original)

        let patch = String(decoding: data, as: UTF8.self)
        for malformed in [
            patch.replacingOccurrences(of: "\"denominator\":1", with: "\"denominator\":0"),
            patch.replacingOccurrences(of: "\"value\":1,\"timescale\":7", with: "\"value\":0,\"timescale\":7"),
            patch.replacingOccurrences(of: "\"value\":1,\"timescale\":29", with: "\"value\":0,\"timescale\":29"),
        ] {
            let change = try decoder.decode(TimelineEdits.AutomationChange.self, from: Data(malformed.utf8))
            #expect(throws: LuttyError.self) { try change.validate() }
        }
    }

    @Test func legacyTimelineWorkflowWritesTheSameKeysAndValues() throws {
        let legacy = """
            {"id":"00000000-0000-0000-0000-000000000001","name":"Cuts","steps":[{"dependencyNames":{},"id":\
            "00000000-0000-0000-0000-000000000002","timeline":{"addedBoundaries":[0.5],"dispositions":[],\
            "removedBoundaries":[],"reset":false},"title":"Split"}],"version":1}
            """
        let data = Data(legacy.utf8)
        let loaded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(loaded) == data)
        let grade = try loaded.prepared(availableStyles: [:])
            .apply(to: Grade(), isVideo: true, sourceDuration: duration.seconds)
        #expect(grade.timeline.segments(sourceDuration: duration).map(\.sourceStart) == [0, 0.5])
    }

    @Test func outputSteppingPinsToTheWritersHalfOpenGrid() throws {
        var edits = TimelineEdits()
        try #require(edits.insertFreezeFrame(at: sample, duration: holdDuration, sourceDuration: duration) != nil)
        let segments = edits.segments(sourceDuration: duration)
        let cursor = try RetimedPictureCursor(segments: segments, frameDuration: FrameRate.ntsc29_97.frameDuration,
                                               readSample: { nil })
        var ticks: [CMTime] = []
        while let frame = try cursor.next() { ticks.append(frame.editedTime) }
        let end = try #require(segments.last).endTime
        let step = FrameRate.ntsc29_97.frameDuration
        for (index, tick) in ticks.enumerated() {
            #expect(TimelineTimeMath.steppedOutputTime(from: .zero, by: index, end: end, step: step) == tick)
        }
        #expect(TimelineTimeMath.steppedOutputTime(from: end, by: Int.max, end: end, step: step) == ticks.last)
        #expect(TimelineTimeMath.steppedOutputTime(from: end, by: Int.min, end: end, step: step) == .zero)
        #expect(TimelineTimeMath.steppedOutputTime(from: step, by: 1, end: step, step: step) == .zero)
    }
}
