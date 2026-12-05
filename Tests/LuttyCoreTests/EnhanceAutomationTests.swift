import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceAutomationTests {
    private static let still = URL(fileURLWithPath: "/photo.jpg")
    private static let quiet = URL(fileURLWithPath: "/quiet.mov")
    private static let loud = URL(fileURLWithPath: "/loud.mov")
    private static let crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

    private static func frame(_ grade: Grade, angle: Double) -> FrameAdvice {
        var geometry = grade.geometry
        geometry.straighten = angle
        let suggestion = FrameSuggestion(geometry: geometry, rectangle: crop, reason: "Levelled")
        return FrameAdvice(suggestion: suggestion, summary: suggestion.reason, sourceSize: CGSize(width: 64, height: 36))
    }

    private static let unused = Enhance.Analyzers(
        frameAdvice: { _, _, _ in
            Issue.record("Framing should have been skipped")
            return FrameAdvice(suggestion: nil, summary: "")
        },
        measureLoudness: { _, _, _ in
            Issue.record("Loudness analysis should have been skipped")
            return .noAudio
        }
    )

    private func workflow(_ steps: AutomationStep...) -> AutomationWorkflow {
        AutomationWorkflow(name: "Enhance targets", steps: steps)
    }

    private func object(_ workflow: AutomationWorkflow) throws -> [String: Any] {
        let data = try JSONEncoder().encode(workflow)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decode(_ object: [String: Any]) throws -> AutomationWorkflow {
        try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func recordsOnlyTheOrderedRequestAndRoundTripsVersionSix() throws {
        let id = UUID()
        let step = try AutomationStep.enhanceStep(id: id, title: "Enhance media",
                                                  steps: [.audio, .colour, .audio, .frame],
                                                  automaticLoudnessTarget: .social)
        let automatic = try AutomationStep.enhanceStep(steps: [.audio])
        let recording = workflow(step, automatic)
        let root = try object(recording)
        let steps = try #require(root["steps"] as? [[String: Any]])
        #expect(root["version"] as? Int == 6)
        #expect(steps.allSatisfy { Set($0.keys) == ["id", "title", "dependencyNames", "enhance"] })
        let request = try #require(steps.first?["enhance"] as? [String: Any])
        #expect(request["steps"] as? [String] == ["colour", "frame", "audio"])
        #expect(request["automaticLoudnessTarget"] as? String == "social")
        let defaultRequest = try #require(steps.last?["enhance"] as? [String: Any])
        #expect(Set(defaultRequest.keys) == ["steps"])

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(recording)
        let restored = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try restored.validate()
        #expect(try encoder.encode(restored) == data)
        #expect(restored.gradeStepCount == 2 && restored.momentStepCount == 0)
        #expect(!restored.requiresVideo && !restored.requiresSourceDuration)
        let first = try #require(restored.steps.first)
        #expect(first.id == id && first.title == "Enhance media")
        #expect(first.enhance?.steps == [.colour, .frame, .audio])
        #expect(first.enhance?.automaticLoudnessTarget == .social)
    }

    @Test func rejectsWrongVersionsAndUpgradesAnExistingWorkflow() throws {
        let step = try AutomationStep.enhanceStep(steps: [.colour])
        var root = try object(workflow(step))
        for version in 1...5 {
            root["version"] = version
            let mislabelled = try decode(root)
            #expect(throws: LuttyError.self) { try mislabelled.prepared(availableStyles: [:]) }
        }
        root["version"] = AutomationWorkflow.currentVersion + 1
        root["steps"] = [["futureField": true]]
        let future = try decode(root)
        #expect(throws: LuttyError.self) { try future.validate() }
        do { try future.validate() } catch { #expect(error.localizedDescription.contains("newer version")) }

        var frozen = Grade()
        frozen.autoMode = .auto
        let capture = try #require(try AutomationStep.capture(before: Grade(), after: frozen, title: "Enhance"))
        var legacy = try decode(object(workflow(capture)))
        #expect(legacy.version == 1 && legacy.steps.first?.enhance == nil)
        let legacyReplay = try legacy.prepared(availableStyles: [:]).apply(to: Grade(), isVideo: false)
        #expect(legacyReplay.autoMode == .auto)
        legacy.steps.append(step)
        try legacy.validate()
        #expect(legacy.version == 6)
        let upgraded = try decode(object(legacy))
        try upgraded.validate()
        #expect(upgraded.steps.map(\.title) == ["Enhance", "Enhance"])
        #expect(upgraded.steps[0].enhance == nil && upgraded.steps[1].enhance?.steps == [.colour])
    }

    @Test func rejectsMalformedRequestsAndCompositeSteps() throws {
        #expect(throws: LuttyError.self) { try AutomationStep.enhanceStep(steps: []) }
        let step = try AutomationStep.enhanceStep(steps: [.frame])
        var root = try object(workflow(step))
        let original = try #require((root["steps"] as? [[String: Any]])?.first)
        let invalidRequests: [Any] = [
            NSNull(), [:] as [String: Any], ["steps": [String]()], ["steps": ["frame", "frame"]],
            ["steps": ["future"]], ["steps": ["frame"], "extra": true],
            ["steps": ["audio"], "automaticLoudnessTarget": "automatic"],
            ["steps": ["audio"], "automaticLoudnessTarget": NSNull()],
        ]
        for request in invalidRequests {
            var fields = original
            fields["enhance"] = request
            root["steps"] = [fields]
            #expect(throws: (any Error).self) { try decode(root).validate() }
        }

        for (key, value) in ["picture": ["exposure": 0.5] as Any, "autoBias": NSNull(), "extra": true] {
            var fields = original
            fields[key] = value
            root["steps"] = [fields]
            #expect(throws: DecodingError.self) { try decode(root) }
        }
        root["steps"] = [original]
        root["extra"] = true
        #expect(throws: DecodingError.self) { try decode(root) }
    }

    @Test func analyzesEachTargetAndSkipsAudioOnStills() async throws {
        let step = try AutomationStep.enhanceStep(steps: [.frame, .audio], automaticLoudnessTarget: .social)
        let recorded = try decode(object(workflow(step)))
        let analyzers = Enhance.Analyzers(
            frameAdvice: { source, grade, mode in
                switch source {
                case Self.still:
                    #expect(mode == .auto)
                    return Self.frame(grade, angle: 2)
                case Self.quiet:
                    #expect(mode == .level)
                    return Self.frame(grade, angle: -1)
                default:
                    #expect(source == Self.loud && mode == .level)
                    return FrameAdvice(suggestion: nil, summary: "")
                }
            },
            measureLoudness: { source, _, edits in
                #expect(source == Self.quiet || source == Self.loud)
                #expect(edits.resolvedLoudnessTarget == .social)
                return .measured(source == Self.quiet ? -24 : -14)
            }
        )
        let prepared = try recorded.prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        #expect(!prepared.requiresVideo)
        let still = try await prepared.apply(to: Grade(), source: Self.still)
        #expect(still.geometry.straighten == 2 && !still.audio.normalizeLoudness)
        let quiet = try await prepared.apply(to: Grade(), source: Self.quiet)
        #expect(quiet.geometry.straighten == -1 && quiet.audio.normalizeLoudness && quiet.audio.loudnessTarget == nil)
        let loud = try await prepared.apply(to: Grade(), source: Self.loud)
        #expect(loud.geometry.straighten == 0 && !loud.audio.normalizeLoudness)
    }

    @Test func usesPodcastWhenTargetIsOmittedAndPreservesAnExplicitTarget() async throws {
        let step = try AutomationStep.enhanceStep(steps: [.audio])
        var analyzers = Self.unused
        analyzers.measureLoudness = { source, _, edits in
            if source == Self.quiet {
                #expect(edits.resolvedLoudnessTarget == .podcast)
                return .measured(-14)
            }
            #expect(edits.resolvedLoudnessTarget == .broadcast)
            return .measured(-23)
        }
        let recorded = try decode(object(workflow(step)))
        let prepared = try recorded.prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        let automatic = try await prepared.apply(to: Grade(), source: Self.quiet)
        #expect(automatic.audio.normalizeLoudness && automatic.audio.loudnessTarget == nil)

        var explicit = Grade()
        explicit.audio.loudnessTarget = .broadcast
        let checked = try await prepared.apply(to: explicit, source: Self.loud)
        #expect(checked.audio == explicit.audio)
    }

    @Test func respectsPerTargetDeclinesExplicitOffAndManualEdits() async throws {
        let step = try AutomationStep.enhanceStep(steps: EnhanceStep.allCases)
        let eligible = URL(fileURLWithPath: "/eligible.mov")
        let analyzers = Enhance.Analyzers(
            frameAdvice: { source, grade, _ in
                #expect(source == eligible)
                return Self.frame(grade, angle: -1)
            },
            measureLoudness: { source, _, _ in
                #expect(source == eligible)
                return .measured(-24)
            }
        )
        let prepared = try workflow(step).prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        var target = Grade()
        target.autoMode = .off
        target.picture.saturation = 0.3
        let declined = try await prepared.apply(to: target, source: Self.quiet, enhanceDeclined: [.frame, .audio])
        #expect(declined.autoMode == .off && declined.picture == target.picture)
        #expect(declined.geometry == target.geometry && declined.audio == target.audio)

        target.cropRectangle = Self.crop
        target.audio.gainDB = 3
        let manual = try await prepared.apply(to: target, source: Self.loud)
        #expect(manual.autoMode == .off && manual.cropRectangle == Self.crop && manual.audio == target.audio)

        let independent = try await prepared.apply(to: Grade(), source: eligible)
        #expect(independent.geometry.straighten == -1 && independent.audio.normalizeLoudness)
    }

    @Test func analyzesAfterTimelineAndGradeEditsAndReplaysLaterMomentsAndGradeEdits() async throws {
        let duration = CMTime(value: 8, timescale: 1)
        let empty = ClipMoments()
        var edited = Grade()
        edited.picture.sharpness = 0.2
        let split = edited.timeline.split(at: 4, sourceDuration: 8)
        let tail = try #require(split)
        let deleted = edited.timeline.delete(segmentID: tail, sourceDuration: 8)
        try #require(deleted)
        let before = try #require(try AutomationStep.capture(before: Grade(), after: edited, title: "Cut tail"))

        let enhance = try AutomationStep.enhanceStep(steps: [.colour, .frame, .audio])
        let point = try Moment(sourceTime: CMTime(value: 2, timescale: 1), sourceStart: .zero,
                               sourceEnd: duration, origin: .user, score: 1, reasons: [.manual], state: .kept)
        var marked = empty
        try marked.upsert(point)
        var off = Grade()
        off.autoMode = .off
        let afterCapture = try AutomationStep.capture(before: Grade(), after: off, title: "Mark and turn Auto off",
                                                      moments: (empty, marked))
        let after = try #require(afterCapture)

        let analyzers = Enhance.Analyzers(
            frameAdvice: { _, grade, _ in
                #expect(grade.picture.sharpness == 0.2)
                #expect(grade.timeline.segments(sourceDuration: 8).map(\.sourceEnd) == [4])
                return Self.frame(grade, angle: 1)
            },
            measureLoudness: { _, timeline, edits in
                #expect(timeline.segments(sourceDuration: 8).map(\.sourceEnd) == [4])
                #expect(edits.bassDB == 2)
                return .measured(-24)
            }
        )
        let prepared = try workflow(before, enhance, after).prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        var target = Grade()
        target.audio.bassDB = 2
        target.geometry.flipHorizontal = true
        target.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        let result = try await prepared.apply(to: target, moments: empty, source: Self.quiet, sourceDuration: duration)
        #expect(result.grade.autoMode == .off && result.grade.autoBias == target.autoBias)
        #expect(result.grade.picture.sharpness == 0.2)
        #expect(result.grade.audio.normalizeLoudness && result.grade.audio.bassDB == 2)
        #expect(result.grade.geometry.straighten == 1 && result.grade.geometry.flipHorizontal)
        #expect(result.skippedMomentOperations == 0)
        let moment = try #require(result.moments.moments.first)
        #expect(moment.id == point.id && moment.sourceEnd == CMTime(value: 4, timescale: 1))
    }

    @Test func analyzerFailureAllowsOtherChangesButCancellationThrows() async throws {
        let step = try AutomationStep.enhanceStep(steps: EnhanceStep.allCases)
        let recorded = workflow(step)
        var analyzers = Enhance.Analyzers(
            frameAdvice: { _, _, _ in throw LuttyError.message("Unable to read the frame") },
            measureLoudness: { _, _, _ in .measured(-24) }
        )
        let prepared = try recorded.prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        let partial = try await prepared.apply(to: Grade(), source: Self.quiet)
        #expect(partial.autoMode == .auto && partial.audio.normalizeLoudness)
        #expect(partial.geometry.straighten == 0 && partial.cropRectangle == nil)

        analyzers.measureLoudness = { _, _, _ in throw CancellationError() }
        let cancelled = try recorded.prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
        await #expect(throws: CancellationError.self) { try await cancelled.apply(to: Grade(), source: Self.quiet) }
    }

    @Test func synchronousReplayRequiresSourceMediaEvenForColourOnly() throws {
        let step = try AutomationStep.enhanceStep(steps: [.colour])
        let prepared = try workflow(step).prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) { try prepared.apply(to: Grade(), isVideo: false) }
        #expect(throws: LuttyError.self) { try prepared.apply(to: Grade(), moments: ClipMoments(), isVideo: false) }
    }
}
