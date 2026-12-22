import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceAutomationTests {
    private static let still = URL(fileURLWithPath: "/photo.jpg")
    private static let quiet = URL(fileURLWithPath: "/quiet.mov")
    private static let loud = URL(fileURLWithPath: "/loud.mov")
    private static let crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

    private static func sampleEstimate(method: StyleAutoMethod = .standard) -> StyleAutoEstimate {
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.3
        adjustments.warmth = -0.1
        adjustments.vibrance = 0.15
        var measurement = StyleAutoEstimate.Measurement()
        measurement.sampleCount = 1024
        measurement.darkest = 0.1
        measurement.brightest = 0.75
        return StyleAutoEstimate(method: method, controls: method.controls, adjustments: adjustments,
                                 notes: [], measurement: measurement)
    }

    private static func frame(_ grade: Grade, angle: Double) -> FrameAdvice {
        var geometry = grade.geometry
        geometry.straighten = angle
        let suggestion = FrameSuggestion(geometry: geometry, rectangle: crop, reason: "Levelled")
        return FrameAdvice(suggestion: suggestion, summary: suggestion.reason, sourceSize: CGSize(width: 64, height: 36))
    }

    private static let unused = Enhance.Analyzers(
        estimateStyleControls: { _, _, method in
            Issue.record("Style analysis should have been skipped")
            return StyleAutoEstimate(method: method, controls: method.controls, adjustments: PictureAdjustments(),
                                     notes: [], measurement: .init())
        },
        frameAdvice: { _, _, _ in
            Issue.record("Horizon level should have been skipped")
            return FrameAdvice(suggestion: nil, summary: "")
        },
        measureLoudness: { _, _, _ in
            Issue.record("Loudness analysis should have been skipped")
            return .noAudio
        },
        hasAudioTrack: { _, _ in
            Issue.record("Audio track probe should have been skipped")
            return false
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

    @Test func analyzesEachTargetWithHorizonLevelAndSkipsAudioOnStills() async throws {
        let step = try AutomationStep.enhanceStep(steps: [.level, .audio], automaticLoudnessTarget: .social)
        let recorded = try decode(object(workflow(step)))
        let analyzers = Enhance.Analyzers(
            frameAdvice: { source, grade, mode in
                #expect(mode == .level)
                switch source {
                case Self.still:
                    return Self.frame(grade, angle: 2)
                case Self.quiet:
                    return Self.frame(grade, angle: -1)
                default:
                    #expect(source == Self.loud)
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

        let enhance = try AutomationStep.enhanceStep(steps: [.tone, .level, .audio])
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
            estimateStyleControls: { _, _, method in Self.sampleEstimate(method: method) },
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
        #expect(result.grade.picture.exposure == 0.3)
        #expect(result.grade.picture.sharpness == 0.2)
        #expect(result.grade.audio.normalizeLoudness && result.grade.audio.bassDB == 2)
        #expect(result.grade.geometry.straighten == 1 && result.grade.geometry.flipHorizontal)
        #expect(result.skippedMomentOperations == 0)
        let moment = try #require(result.moments.moments.first)
        #expect(moment.id == point.id && moment.sourceEnd == CMTime(value: 4, timescale: 1))
    }
}
