import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite("Shot Match automation", .fastTest, .timeLimit(.minutes(2)))
struct AutomationShotMatchTests {
    private func sampleLayer(
        path: String? = "/refs/hero.arw",
        summary: String? = "hero.arw",
        exposureEV: Double = 0.45,
        warmth: Double = 0.12,
        tint: Double = -0.05,
        strength: Double = 0.85
    ) -> ShotMatchLayer {
        ShotMatchLayer(
            reference: ShotMatchReference(
                path: path,
                frameTime: nil,
                referenceMode: .graded,
                sourceSummary: summary,
                facesDetected: 1,
                referenceGradeHash: "abc123"
            ),
            parameters: ShotMatchParameters(
                exposureEV: exposureEV,
                warmth: warmth,
                tint: tint,
                contrast: 0.04,
                toneCurveL: [0.02, 0.16, 0.34, 0.52, 0.70, 0.86, 0.98],
                mklMatrix: [1.05, -0.02, -0.02, 0.96],
                meanSrcAB: [0.01, -0.02],
                meanRefAB: [0.03, 0.01],
                skinCenterLab: [0.64, 0.07, 0.06],
                skinWeight: 0.75,
                exposureEVDelta: 0.1,
                warmthDelta: -0.02,
                tintDelta: 0.01,
                contrastDelta: 0.03
            ),
            options: ShotMatchOptions(
                strength: strength,
                toneStrength: 0.9,
                colorStrength: 0.8,
                skinAware: true,
                skinProtection: 0.65,
                enabled: true
            )
        )
    }

    @Test func automationReplaysClipAndPerShotMatchesAndCanMatchAgain() async throws {
        let initial = Grade()
        let layer = sampleLayer(path: "/missing/ref-moved.arw", summary: "ref-moved.arw")
        var withMatch = initial
        withMatch.shotMatch = layer

        var updated = withMatch
        updated.shotMatch?.options.strength = 0.7
        updated.shotMatch?.parameters.effectiveExposureEV = 0.6

        var cleared = updated
        cleared.shotMatch = nil

        let applyStep = try #require(try AutomationStep.capture(before: initial, after: withMatch, title: "Match"))
        let updateStep = try #require(try AutomationStep.capture(before: withMatch, after: updated, title: "Tune Match"))
        let removeStep = try #require(try AutomationStep.capture(before: updated, after: cleared, title: "Remove Match"))

        let workflow = AutomationWorkflow(name: "Match Pipeline", steps: [applyStep, updateStep])
        let data = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        try decoded.validate()

        // Synchronous replay works without needing any reference file on disk.
        let prepared = try decoded.prepared(availableStyles: [:])
        let replayed = try prepared.apply(to: Grade(), isVideo: false)
        #expect(replayed.shotMatch == updated.shotMatch)

        // Removing a match in a workflow clears an existing match on the target.
        let clearWorkflow = AutomationWorkflow(name: "Clear Match", steps: [removeStep])
        let clearDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(clearWorkflow))
        try clearDecoded.validate()
        let afterClear = try clearDecoded.prepared(availableStyles: [:]).apply(to: replayed, isVideo: false)
        #expect(afterClear.shotMatch == nil)

        // Per-shot Shot Match step preserves existing per-shot Picture delta on the same shot.
        var splitBase = Grade()
        let rawShot2ID = splitBase.splitTimeline(at: 1.0, sourceDuration: 3.0)
        let shot2ID = try #require(rawShot2ID)
        var picDelta = ShotPictureDelta()
        try picDelta.set(0.35, for: .exposure)
        try splitBase.shotGrades.setPictureDelta(picDelta, for: shot2ID)

        var splitWithShotMatch = splitBase
        let shotLayer = sampleLayer(summary: "shot-hero.png", exposureEV: -0.3)
        splitWithShotMatch.shotGrades.setShotMatch(shotLayer, for: shot2ID)

        let shotStep = try #require(try AutomationStep.capture(before: splitBase, after: splitWithShotMatch, title: "Match Shot 2"))
        let shotWorkflow = AutomationWorkflow(name: "Shot 2 Match", steps: [shotStep])
        let shotDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(shotWorkflow))
        try shotDecoded.validate()

        let shotReplayed = try shotDecoded.prepared(availableStyles: [:]).apply(to: splitBase, isVideo: true, sourceDuration: 3.0)
        #expect(shotReplayed.shotGrades.shotMatch(for: shot2ID) == shotLayer)
        #expect(shotReplayed.shotGrades.pictureDelta(for: shot2ID) == picDelta)

        // Asked to match that shot again without its reference, it keeps the recorded match and says so.
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        let recordedText = String(decoding: try sorted.encode(shotWorkflow), as: UTF8.self)
        let againText = recordedText.replacing(#""shotMatch":{"layer""#, with: #""shotMatch":{"replayMode":"resolveWhenAvailable","layer""#)
        try #require(againText != recordedText)
        let shotAgain = try JSONDecoder().decode(AutomationWorkflow.self, from: Data(againText.utf8))
        let shotFallback = try await shotAgain.prepared(availableStyles: [:]).apply(
            to: splitBase, moments: ClipMoments(), source: URL(filePath: "/missing/clip.mov"),
            sourceDuration: CMTime(value: 3, timescale: 1), shotMatchCache: nil)
        #expect(shotFallback.grade.shotGrades.shotMatch(for: shot2ID) == shotLayer)
        #expect(shotFallback.warnings == ["Shot Match used the recorded match: the reference “hero.arw” is missing or can’t be read."])

        // Asked to match again on replay, a step reads its reference.
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-shotmatch-auto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tempCache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let refURL = dir.appending(path: "ref-bright.png")
        let tgtURL = dir.appending(path: "tgt-dark.png")
        try ImageTestFixture.writeSolidPNG(to: refURL, rgba: (184, 163, 133, 255))
        try ImageTestFixture.writeSolidPNG(to: tgtURL, rgba: (61, 61, 66, 255))

        // The reference is on disk: it is measured again, keeping the user's fine-tuning.
        var recordedSource = sampleLayer(path: refURL.path, summary: refURL.lastPathComponent, exposureEV: -1.5, warmth: -0.5)
        recordedSource.reference.referenceMode = .source
        recordedSource.parameters.exposureEVDelta = 0.15
        recordedSource.parameters.warmthDelta = -0.05
        let sourceStep = try AutomationStep.shotMatchStep(
            title: "Resolve Source Match",
            layer: recordedSource,
            replayMode: .resolveWhenAvailable
        )
        let sourceWF = AutomationWorkflow(name: "Resolve Source Match", steps: [sourceStep])
        let decodedSource = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(sourceWF))
        try decodedSource.validate()

        let preparedSource = try decodedSource.prepared(availableStyles: [:])
        func replay(_ prepared: AutomationWorkflow.Prepared) async throws -> AutomationWorkflow.Prepared.ReplayResult {
            try await prepared.apply(to: Grade(), moments: ClipMoments(), source: tgtURL, shotMatchCache: tempCache)
        }
        let resolved = try await replay(preparedSource)
        #expect(resolved.warnings.isEmpty)
        let resolvedLayer = try #require(resolved.grade.shotMatch)
        // The reference is brighter than the target, against the recorded -1.5.
        #expect(resolvedLayer.parameters.exposureEV > 0.5)
        #expect(abs(resolvedLayer.parameters.exposureEVDelta - 0.15) < 1e-6)
        #expect(abs(resolvedLayer.parameters.warmthDelta - (-0.05)) < 1e-6)

        // A graded reference whose grade isn't known keeps the recorded match instead of matching the ungraded picture,
        // and says so.
        var recordedGraded = sampleLayer(path: refURL.path, summary: refURL.lastPathComponent, exposureEV: -1.5, warmth: -0.5)
        recordedGraded.reference.referenceMode = .graded
        let gradedStep = try AutomationStep.shotMatchStep(
            title: "Resolve Graded Match",
            layer: recordedGraded,
            replayMode: .resolveWhenAvailable
        )
        let preparedGraded = try AutomationWorkflow(name: "Resolve Graded", steps: [gradedStep])
            .prepared(availableStyles: [:])
        let gradedWithoutLookup = try await replay(preparedGraded)
        #expect(gradedWithoutLookup.grade.shotMatch == recordedGraded)
        #expect(gradedWithoutLookup.warnings
            == ["Shot Match used the recorded match: the reference “ref-bright.png” has no saved edits here."])

        // With its grade, it is matched as graded.
        var savedRefGrade = Grade()
        savedRefGrade.autoMode = .off
        savedRefGrade.picture.exposure = 1.0
        let capturedRefGrade = savedRefGrade
        let gradedWithLookup = try await preparedGraded.apply(
            to: Grade(),
            source: tgtURL,
            referenceGrade: { url in url.standardizedFileURL == refURL.standardizedFileURL ? capturedRefGrade : nil },
            shotMatchCache: tempCache
        )
        let reSolvedGraded = try #require(gradedWithLookup.shotMatch)
        #expect(reSolvedGraded.parameters.exposureEV > resolvedLayer.parameters.exposureEV + 0.2)

        // A damaged or missing reference keeps the recorded match, says so, and doesn't stop the replay.
        try Data("not a valid png".utf8).write(to: refURL)
        let corruptFallback = try await replay(preparedSource)
        #expect(corruptFallback.grade.shotMatch == recordedSource)
        #expect(corruptFallback.warnings.count == 1)
        #expect(corruptFallback.warnings.first?
            .hasPrefix("Shot Match used the recorded match: it couldn’t match to “ref-bright.png” again. ") == true)

        try FileManager.default.removeItem(at: refURL)
        let missingFallback = try await replay(preparedSource)
        #expect(missingFallback.grade.shotMatch == recordedSource)
        let missing = ["Shot Match used the recorded match: the reference “ref-bright.png” is missing or can’t be read."]
        #expect(missingFallback.warnings == missing)
        let throughGraph = try await preparedSource.applyGraph(to: WorkflowMediaContext(url: tgtURL), shotMatchCache: tempCache)
        #expect(throughGraph.grade.shotMatch == recordedSource)
        #expect(throughGraph.warnings == missing && throughGraph.trace.warnings == missing)
    }
}
