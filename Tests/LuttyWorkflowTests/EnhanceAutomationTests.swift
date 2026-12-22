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

    private static func frame(_ grade: Grade, angle: Double) -> FrameAdvice {
        var geometry = grade.geometry
        geometry.straighten = angle
        let suggestion = FrameSuggestion(geometry: geometry, rectangle: crop, reason: "Levelled")
        return FrameAdvice(suggestion: suggestion, summary: suggestion.reason, sourceSize: CGSize(width: 64, height: 36))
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
            estimateStyleControls: { _, _, method in
                var adjustments = PictureAdjustments()
                adjustments.exposure = 0.3
                return StyleAutoEstimate(method: method, controls: method.controls, adjustments: adjustments, notes: [],
                                         measurement: .init())
            },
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
        let prepared = try AutomationWorkflow(name: "Enhance", steps: [before, enhance, after])
            .prepared(availableStyles: [:], enhanceAnalyzers: analyzers)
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

        // Saved and played on other files, it measures each of them, and skips sound on a still.
        let step = try AutomationStep.enhanceStep(steps: [.level, .audio], automaticLoudnessTarget: .social)
        let saved = try JSONEncoder().encode(AutomationWorkflow(name: "Enhance", steps: [step]))
        let recorded = try JSONDecoder().decode(AutomationWorkflow.self, from: saved)
        let perTarget = Enhance.Analyzers(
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
        let replay = try recorded.prepared(availableStyles: [:], enhanceAnalyzers: perTarget)
        #expect(!replay.requiresVideo)
        let still = try await replay.apply(to: Grade(), source: Self.still)
        #expect(still.geometry.straighten == 2 && !still.audio.normalizeLoudness)
        let quiet = try await replay.apply(to: Grade(), source: Self.quiet)
        #expect(quiet.geometry.straighten == -1 && quiet.audio.normalizeLoudness && quiet.audio.loudnessTarget == nil)
        let loud = try await replay.apply(to: Grade(), source: Self.loud)
        #expect(loud.geometry.straighten == 0 && !loud.audio.normalizeLoudness)
    }
}
