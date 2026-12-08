import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MomentAutomationTests {
    private let empty = ClipMoments()

    private func seconds(_ value: Int64) -> CMTime {
        CMTime(value: value, timescale: 1)
    }

    private func stored(id: UUID = UUID(), at time: CMTime, start: CMTime = .zero,
                        end: CMTime, label: String? = "Take") throws -> Moment {
        try Moment(id: id, sourceTime: time, sourceStart: start, sourceEnd: end, origin: .trim,
                   score: 0.75, reasons: [.trim], state: .kept, label: label)
    }

    private func clip(_ moments: Moment...) throws -> ClipMoments {
        var clip = ClipMoments()
        for moment in moments { try clip.upsert(moment) }
        return clip
    }

    private func step(_ before: ClipMoments, _ after: ClipMoments,
                      beforeGrade: Grade = Grade(), afterGrade: Grade = Grade()) throws -> AutomationStep {
        let step = try AutomationStep.capture(before: beforeGrade, after: afterGrade, title: "Edit moments",
                                              moments: (before, after))
        return try #require(step)
    }

    private func prepare(_ steps: AutomationStep...) throws -> AutomationWorkflow.Prepared {
        try AutomationWorkflow(name: "Moments", steps: steps).prepared(availableStyles: [:])
    }

    @Test func replaysOrderedStepsAndConvergesOnRecordedIdentifiers() async throws {
        let point = try stored(at: seconds(2), end: seconds(4))
        let unrelated = try stored(at: seconds(1), end: seconds(2))
        var dismissed = point
        dismissed.state = .dismissed
        dismissed.label = nil
        var brighter = Grade()
        brighter.picture.exposure = 1
        let add = try step(empty, clip(point), afterGrade: brighter)
        let set = try step(clip(point), clip(dismissed))
        let remove = try step(clip(unrelated), empty)
        let prepared = try prepare(add, set, remove)
        #expect(prepared.hasMomentSteps && prepared.requiresVideo && prepared.requiresSourceDuration)
        #expect(prepared.requiresExactSourceDuration)

        var target = Grade()
        target.picture.saturation = -0.25
        let original = try clip(unrelated)
        let source = URL(fileURLWithPath: "/unused.mov")
        let first = try await prepared.apply(to: target, moments: original, source: source, sourceDuration: seconds(8))
        #expect(first.moments.moments == [dismissed])
        #expect(first.skippedMomentOperations == 0)
        #expect(first.grade.picture.exposure == 1 && first.grade.picture.saturation == -0.25)
        #expect(!first.grade.timeline.hasEdits)

        let repeated = try prepared.apply(to: first.grade, moments: first.moments, isVideo: true)
        #expect(repeated.moments == first.moments)
        #expect(repeated.skippedMomentOperations == 2)
        let reordered = try prepare(set, add).apply(to: target, moments: empty, isVideo: true,
                                                    sourceDuration: seconds(8))
        #expect(reordered.moments.moments == [point] && reordered.skippedMomentOperations == 1)

        let existing = try stored(id: point.id, at: seconds(6), start: seconds(5), end: seconds(7), label: "Target")
        let skipped = try prepare(add).apply(to: target, moments: clip(existing), isVideo: true)
        #expect(skipped.moments.moments == [existing] && skipped.skippedMomentOperations == 1)
        #expect(throws: LuttyError.self) { try prepared.apply(to: target, isVideo: true, sourceDuration: 8) }
        await #expect(throws: LuttyError.self) { try await prepared.apply(to: target, source: source, sourceDuration: 8) }
        #expect(throws: LuttyError.self) {
            try prepared.apply(to: target, moments: original, isVideo: false, sourceDuration: seconds(8))
        }
    }

    @Test func clipsRecordedRangesAfterGradeEditsAndKeepsTheExactSourcePoint() throws {
        let duration = CMTime(value: 241_001, timescale: 30_000)
        let exactPoint = CMTime(value: 211_001, timescale: 30_000)
        let moment = try stored(at: exactPoint, start: seconds(1), end: seconds(11))
        var cut = Grade()
        let middleSplit = cut.timeline.split(at: seconds(3), sourceDuration: seconds(12))
        let middle = try #require(middleSplit)
        let tail = cut.timeline.split(at: seconds(6), sourceDuration: seconds(12))
        try #require(tail != nil)
        let removedMiddle = cut.timeline.delete(segmentID: middle, sourceDuration: 12)
        try #require(removedMiddle)
        let add = try step(empty, clip(moment), afterGrade: cut)
        let result = try prepare(add).apply(to: Grade(), moments: empty, isVideo: true, sourceDuration: duration)
        let clipped = try #require(result.moments.moments.first)
        #expect(clipped.id == moment.id && clipped.sourceStart == seconds(6) && clipped.sourceEnd == duration)
        #expect(clipped.sourceTime.value == exactPoint.value && clipped.sourceTime.timescale == exactPoint.timescale)
        #expect(clipped.origin == moment.origin && clipped.score == moment.score && clipped.reasons == moment.reasons)

        let initiallyShort = try stored(id: moment.id, at: exactPoint, start: seconds(7), end: seconds(8), label: "Local")
        let set = try step(clip(initiallyShort), clip(try stored(id: moment.id, at: exactPoint,
                                                               start: seconds(1), end: seconds(11), label: "Local")))
        var local = initiallyShort
        local.label = "Keep this label"
        let updated = try prepare(set).apply(to: result.grade, moments: clip(local), isVideo: true,
                                            sourceDuration: duration)
        let adjusted = try #require(updated.moments.moments.first)
        #expect(adjusted.sourceStart == seconds(6) && adjusted.sourceEnd == duration)
        #expect(adjusted.sourceTime.value == exactPoint.value && adjusted.sourceTime.timescale == exactPoint.timescale)
        #expect(adjusted.label == local.label)
        #expect(throws: LuttyError.self) { try prepare(set).apply(to: cut, moments: clip(local), isVideo: true) }
        #expect(try prepare(set).apply(to: cut, moments: empty, isVideo: true).skippedMomentOperations == 1)

        let hidden = try stored(at: seconds(4), end: seconds(8))
        let hiddenStep = try step(empty, clip(hidden), afterGrade: cut)
        #expect(throws: LuttyError.self) {
            try prepare(hiddenStep).apply(to: Grade(), moments: empty, isVideo: true, sourceDuration: duration)
        }
        var gapped = Grade()
        let gapSplit = gapped.timeline.split(at: seconds(3), sourceDuration: seconds(12))
        let gap = try #require(gapSplit)
        let afterGap = gapped.timeline.split(at: seconds(6), sourceDuration: seconds(12))
        try #require(afterGap != nil)
        gapped.timeline.rippleDelete = false
        let gappedMiddle = gapped.timeline.delete(segmentID: gap, sourceDuration: 12)
        try #require(gappedMiddle)
        #expect(throws: LuttyError.self) {
            try prepare(step(empty, clip(hidden))).apply(to: gapped, moments: empty, isVideo: true,
                                                        sourceDuration: duration)
        }
        let atEnd = try stored(at: duration, end: seconds(9))
        #expect(throws: LuttyError.self) {
            try prepare(step(empty, clip(atEnd))).apply(to: Grade(), moments: empty, isVideo: true, sourceDuration: duration)
        }
    }

    @Test func stateAndLabelEditsOnlyTouchChangedFieldsEvenOnRetimedVideo() throws {
        var target = Grade()
        target.timeline = try JSONDecoder().decode(TimelineEdits.self, from: Data("""
        {"rippleDelete":true,"sections":[{"id":"00000000-0000-0000-0000-000000000000","start":0,
        "disposition":"keep","rateNumerator":2,"rateDenominator":1}]}
        """.utf8))
        #expect(target.timeline.changesPlayback)
        let point = try stored(at: seconds(2), end: seconds(3))
        var dismissed = point
        dismissed.state = .dismissed
        let state = try step(clip(point), clip(dismissed))
        var unlabelled = dismissed
        unlabelled.label = nil
        let label = try step(clip(dismissed), clip(unlabelled))
        let prepared = try prepare(state, label)
        #expect(prepared.hasMomentSteps && prepared.requiresVideo && !prepared.requiresSourceDuration)
        #expect(!prepared.requiresExactSourceDuration)

        var local = try stored(id: point.id, at: seconds(5), start: seconds(4), end: seconds(6), label: "Local")
        let first = try prepare(state).apply(to: target, moments: clip(local), isVideo: true)
        local.state = .dismissed
        #expect(first.moments.moments == [local])
        let updated = try prepared.apply(to: target, moments: clip(local), isVideo: true)
        local.label = nil
        #expect(updated.moments.moments == [local] && updated.grade.timeline == target.timeline)

        let remove = try step(clip(point), empty)
        #expect(try prepare(remove).apply(to: target, moments: updated.moments, isVideo: true).moments == empty)
        let add = try step(empty, clip(point))
        let expanded = try stored(id: point.id, at: seconds(2), end: seconds(4))
        let range = try step(clip(point), clip(expanded))
        let replayed = try prepare(add, range).apply(to: target, moments: empty, isVideo: true, sourceDuration: seconds(10))
        #expect(replayed.moments == (try clip(expanded)))
        let projection = try expanded.projection(timeline: replayed.grade.timeline, sourceDuration: seconds(10))
        #expect(projection.time == seconds(1))
        #expect(projection.fragments.last?.upperBound == seconds(2))
    }

    @Test func versionFourIsOnlyWrittenForMomentsAndShapesAreStrict() throws {
        let point = try stored(at: seconds(2), end: seconds(3))
        var dismissed = point
        dismissed.state = .dismissed
        let add = try step(empty, clip(point))
        let set = try step(clip(point), clip(dismissed))
        let remove = try step(clip(point), empty)
        let workflow = AutomationWorkflow(name: "Moments", steps: [add, set, remove])
        let data = try JSONEncoder().encode(workflow)
        let roundTripped = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try roundTripped.validate()
        #expect(roundTripped.version == 4 && roundTripped.hasMomentSteps && roundTripped.momentStepCount == 3)
        #expect(roundTripped.gradeStepCount == 0)

        var root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let steps = try #require(root["steps"] as? [[String: Any]])
        let operations = try steps.map { step in
            let envelope = try #require(step["moments"] as? [String: Any])
            return try #require((envelope["operations"] as? [[String: Any]])?.first)
        }
        #expect(operations.map { $0["kind"] as? String } == ["add", "set", "remove"])
        #expect(operations.allSatisfy { $0["id"] as? String == point.id.uuidString })
        #expect(operations[1]["fields"] as? [String] == ["state"])
        #expect(Set(operations[0].keys) == ["kind", "id", "moment"])
        #expect(Set(operations[2].keys) == ["kind", "id"])

        func decode(_ object: [String: Any]) throws -> AutomationWorkflow {
            try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: object))
        }
        for version in [1, 2, 3, AutomationWorkflow.currentVersion + 1] {
            root["version"] = version
            let mislabelled = try decode(root)
            #expect(throws: LuttyError.self) { try mislabelled.validate() }
        }
        root["version"] = 4
        var suggested = try #require(operations[0]["moment"] as? [String: Any])
        suggested["state"] = "suggested"
        func changing(_ operation: Int, _ key: String, _ value: Any?) -> [String: Any] {
            var changed = operations[operation]
            changed[key] = value
            return changed
        }
        let invalid: [[String: Any]] = [
            ["operations": [[String: Any]]()], ["operations": [operations[0]], "extra": true],
            ["operations": [operations[0], operations[2]]],
            ["operations": [changing(0, "kind", "upsert")]],
            ["operations": [changing(0, "moment", nil)]],
            ["operations": [changing(0, "moment", suggested)]],
            ["operations": [changing(0, "id", UUID().uuidString)]],
            ["operations": [changing(0, "fields", NSNull())]],
            ["operations": [changing(1, "fields", [String]())]],
            ["operations": [changing(1, "fields", ["state", "state"])]],
            ["operations": [changing(1, "fields", ["score"])]],
            ["operations": [changing(2, "moment", NSNull())]],
        ]
        for payload in [NSNull() as Any] + invalid {
            var invalidStep = steps[0]
            invalidStep["moments"] = payload
            root["steps"] = [invalidStep]
            #expect(throws: DecodingError.self) { try decode(root) }
        }
        root["steps"] = [["id": add.id.uuidString, "title": "Lift", "dependencyNames": [String: String](),
                          "picture": ["exposure": 1]] as [String: Any]]
        var unknownStep = try #require((root["steps"] as? [[String: Any]])?.first)
        unknownStep["moment"] = ["operations": [operations[0]]]
        var unknown = root
        unknown["steps"] = [unknownStep, steps[1]]
        #expect(throws: DecodingError.self) { try decode(unknown) }

        unknown["version"] = 3
        unknown["steps"] = [unknownStep]
        let permissiveLegacy = try decode(unknown)
        try permissiveLegacy.validate()
        #expect(permissiveLegacy.gradeStepCount == 1 && permissiveLegacy.momentStepCount == 0)

        let gradeOnly = try decode(root)
        try gradeOnly.validate()
        #expect(gradeOnly.version == 1 && !gradeOnly.hasMomentSteps)
        let legacyData = try JSONEncoder().encode(gradeOnly)
        let legacy = try #require(try JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        #expect(legacy["version"] as? Int == 1)
        #expect((legacy["steps"] as? [[String: Any]])?.first?["moments"] == nil)
    }

    @Test func versionThirteenMomentsActionEncodesValidatesAndReplaysGracefullyOnStills() async throws {
        let findStep = try AutomationStep.findMomentsStep(force: true)
        let keepStep = try AutomationStep.keepOnlyMomentsStep(scope: .kept)
        let workflow = AutomationWorkflow(name: "Auto Moments", steps: [findStep, keepStep])
        #expect(AutomationWorkflow.currentVersion >= 13)
        #expect(workflow.version == 13)
        #expect(workflow.hasMomentSteps)
        #expect(!workflow.requiresVideo)
        #expect(workflow.requiresSourceDuration && workflow.requiresExactSourceDuration)

        let data = try JSONEncoder().encode(workflow)
        let roundTripped = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try roundTripped.validate()
        #expect(roundTripped.version == 13)
        #expect(roundTripped.steps[0].momentsAction == .findMoments(force: true))
        #expect(roundTripped.steps[1].momentsAction == .keepOnlyMoments(scope: .kept))

        // R4: Version guard rejects v12 and v11 payloads carrying momentsAction.
        for badVersion in [11, 12] {
            var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            object["version"] = badVersion
            let mislabelled = try JSONDecoder().decode(
                AutomationWorkflow.self,
                from: JSONSerialization.data(withJSONObject: object)
            )
            #expect(throws: LuttyError.self) { try mislabelled.validate() }
        }

        // R13: Reject any step mixing momentsAction with grade operations or manual moment edits.
        var mixedGrade = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var mixedSteps = try #require(mixedGrade["steps"] as? [[String: Any]])
        mixedSteps[0]["picture"] = ["exposure": 0.5]
        mixedGrade["steps"] = [mixedSteps[0]]
        let decodedMixedGrade = try JSONDecoder().decode(
            AutomationWorkflow.self,
            from: JSONSerialization.data(withJSONObject: mixedGrade)
        )
        #expect(throws: LuttyError.self) { try decodedMixedGrade.validate() }

        let manualPoint = try stored(at: seconds(2), end: seconds(4))
        let manualAdd = try step(empty, clip(manualPoint))
        let manualData = try JSONEncoder().encode(AutomationWorkflow(name: "Manual", steps: [manualAdd]))
        let manualRoot = try #require(try JSONSerialization.jsonObject(with: manualData) as? [String: Any])
        let manualMomentsField = try #require((manualRoot["steps"] as? [[String: Any]])?.first?["moments"])
        var mixedMoments = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var mixedMomentSteps = try #require(mixedMoments["steps"] as? [[String: Any]])
        mixedMomentSteps[0]["moments"] = manualMomentsField
        mixedMoments["steps"] = [mixedMomentSteps[0]]
        let decodedMixedMoments = try JSONDecoder().decode(
            AutomationWorkflow.self,
            from: JSONSerialization.data(withJSONObject: mixedMoments)
        )
        #expect(throws: LuttyError.self) { try decodedMixedMoments.validate() }

        // Replay keepOnlyMoments synchronously on video with kept moments trims the timeline.
        let keepOnlyWorkflow = AutomationWorkflow(name: "Trim to Moments", steps: [keepStep])
        let prepared = try keepOnlyWorkflow.prepared(availableStyles: [:])
        let kept = try stored(at: seconds(3), start: seconds(2), end: seconds(5))
        let videoResult = try prepared.apply(to: Grade(), moments: clip(kept), isVideo: true, sourceDuration: seconds(10))
        let segments = videoResult.grade.timeline.segments(sourceDuration: seconds(10))
        #expect(segments.count == 1)
        #expect(segments[0].sourceStart == 2 && segments[0].sourceEnd == 5)
        #expect(videoResult.skippedMomentOperations == 0)

        // Replay on a still skips gracefully without failing.
        let stillResult = try prepared.apply(to: Grade(), moments: empty, isVideo: false, sourceDuration: nil)
        #expect(!stillResult.grade.timeline.hasEdits)
        #expect(stillResult.skippedMomentOperations == 1)

        // R4: Async replay of findMoments + keepOnlyMoments(scope: .auto) in one workflow
        // passes discovered suggestions from Step 1 into Step 2 and trims the timeline.
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-moment-auto-replay-\(UUID().uuidString)",
                                                                 directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dummyClip = dir.appending(path: "synthetic-replay.mov")
        try Data("lutty-synthetic-clip-marker".utf8).write(to: dummyClip)
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))

        let binCount = 36 // 18 s at 0.5 s/bin
        var laughter = [Float](repeating: 0, count: binCount)
        var novelty = [Float](repeating: 0, count: binCount)
        laughter[18] = 0.92 // peak at 9.25 s -> ~[7.25..12.25]
        novelty[18] = 0.85
        let audioSignals = MomentAudioSignals(
            duration: 18, binDuration: 0.5,
            loudnessNovelty: novelty,
            speech: [Float](repeating: 0, count: binCount),
            laughter: laughter,
            shout: [Float](repeating: 0, count: binCount),
            noisePenalty: [Float](repeating: 0, count: binCount),
            speechGapTimes: []
        )
        let visualSignals = MomentVisualSignals(
            duration: 18, binDuration: 0.5,
            cameraInstability: [Float](repeating: 0, count: binCount),
            subjectMotion: [Float](repeating: 0, count: binCount),
            facePresence: [Float](repeating: 0, count: binCount),
            saliency: [Float](repeating: 0, count: binCount)
        )
        try MomentAnalyzer.seedCache(for: dummyClip, audio: audioSignals, visual: visualSignals,
                                     inputProfile: .display, into: cache)

        let combinedWorkflow = AutomationWorkflow(
            name: "Find and Keep Auto",
            steps: [
                try AutomationStep.findMomentsStep(force: false),
                try AutomationStep.keepOnlyMomentsStep(scope: .auto),
            ]
        )
        let preparedCombined = try combinedWorkflow.prepared(availableStyles: [:])
        let asyncResult = try await preparedCombined.apply(
            to: Grade(),
            moments: empty,
            source: dummyClip,
            sourceDuration: seconds(18),
            shotMatchCache: cache
        )
        #expect(asyncResult.skippedMomentOperations == 0)
        #expect(asyncResult.grade.timeline.hasEdits)
        let trimmed = asyncResult.grade.timeline.segments(sourceDuration: seconds(18))
        #expect(trimmed.count == 1)
        #expect(trimmed[0].sourceStart > 5.0 && trimmed[0].sourceEnd < 15.0)
        #expect(asyncResult.grade.timeline.duration(sourceDuration: 18) < 10.0)
    }
}
