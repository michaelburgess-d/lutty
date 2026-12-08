import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite("Shot Match Persistence, History, Recipe & Automation", .fastTest, .timeLimit(.minutes(2)))
struct AutomationShotMatchTests {
    private let clipA = URL(fileURLWithPath: "/clips/shot-a.mov")
    private let clipB = URL(fileURLWithPath: "/clips/shot-b.mov")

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

    // MARK: - EditHistory (Clip & Per-Shot)

    @Test func editHistoryUndoRedoClipLevelShotMatchInStylesScope() throws {
        let initial = Grade()
        let layer = sampleLayer()
        var matched = initial
        matched.shotMatch = layer

        let applyChange = EditHistoryChange(media: clipA, before: initial, after: matched)
        #expect(applyChange.inferredScope == .styles)
        #expect(applyChange.inferredLabel == "Match to hero.arw")

        var adjusted = matched
        adjusted.shotMatch?.options.strength = 0.60
        let strengthChange = EditHistoryChange(media: clipA, before: matched, after: adjusted)
        #expect(strengthChange.inferredScope == .styles)
        #expect(strengthChange.inferredLabel == "Match Strength")
        #expect(adjusted.shotMatchContinuousEditKey(from: matched) == "shotMatch.strength")

        var cropped = adjusted
        cropped.crop = .square

        var removed = cropped
        removed.shotMatch = nil
        let removeChange = EditHistoryChange(media: clipA, before: cropped, after: removed)
        #expect(removeChange.inferredScope == .styles)
        #expect(removeChange.inferredLabel == "Remove Shot Match")

        var history = EditHistory()
        let r1 = history.record([applyChange], label: applyChange.inferredLabel, scope: .styles)
        let r2 = history.record([strengthChange], label: strengthChange.inferredLabel, scope: .styles)
        let r3 = history.record([EditHistoryChange(media: clipA, before: adjusted, after: cropped)],
                                label: "Square Crop", scope: .picture)
        let r4 = history.record([removeChange], label: removeChange.inferredLabel, scope: .styles)
        #expect(r1 && r2 && r3 && r4)

        // Selective Styles undo restores adjusted match while preserving Square crop.
        let undoRemove = try #require(history.perform(.undo, scope: .styles, current: { _ in removed }) { _ in .unmarked })
        let afterUndoRemove = try #require(undoRemove.grades[clipA])
        #expect(afterUndoRemove.shotMatch == adjusted.shotMatch)
        #expect(afterUndoRemove.crop == .square)

        let undoStrength = try #require(history.perform(.undo, scope: .styles, current: { _ in afterUndoRemove }) { _ in .unmarked })
        let afterUndoStrength = try #require(undoStrength.grades[clipA])
        #expect(afterUndoStrength.shotMatch == matched.shotMatch)
        #expect(afterUndoStrength.crop == .square)

        let undoApply = try #require(history.perform(.undo, scope: .styles, current: { _ in afterUndoStrength }) { _ in .unmarked })
        let afterUndoApply = try #require(undoApply.grades[clipA])
        #expect(afterUndoApply.shotMatch == nil)
        #expect(afterUndoApply.crop == .square)

        // Redo restores the exact match layer.
        let redoApply = try #require(history.perform(.redo, scope: .styles, current: { _ in afterUndoApply }) { _ in .unmarked })
        #expect(redoApply.grades[clipA]?.shotMatch == matched.shotMatch)
    }

    @Test func editHistoryUndoRedoPerShotMatchAndTimelineDependency() throws {
        var base = Grade()
        let rawSplitID = base.splitTimeline(at: 1.0, sourceDuration: 3.0)
        let splitID = try #require(rawSplitID)
        let clipLayer = sampleLayer(summary: "clip-ref.arw", exposureEV: 0.2)
        base.shotMatch = clipLayer

        var shotMatched = base
        let shotLayer = sampleLayer(summary: "shot-ref.arw", exposureEV: -0.5)
        shotMatched.shotGrades.setShotMatch(shotLayer, for: splitID)

        let change = EditHistoryChange(media: clipA, before: base, after: shotMatched)
        #expect(change.inferredScope == .styles)
        #expect(change.inferredLabel == "Match to shot-ref.arw")

        var tuned = shotMatched
        var updatedShot = shotLayer
        updatedShot.parameters.effectiveExposureEV = -0.25
        tuned.shotGrades.setShotMatch(updatedShot, for: splitID)
        #expect(tuned.shotMatchContinuousEditKey(from: shotMatched) == "shotMatch.\(splitID.uuidString).exposure")

        var history = EditHistory()
        let rBase = history.record([EditHistoryChange(media: clipA, before: Grade(), after: base)],
                                   label: "Split & Base", scope: .timeline)
        let rShot = history.record([change], label: change.inferredLabel, scope: .styles)
        #expect(rBase && rShot)

        // Timeline undo is blocked by the later per-shot override.
        #expect(history.availability(.undo, scope: .timeline).canApply == false)

        let undone = try #require(history.perform(.undo, scope: .styles, current: { _ in shotMatched }) { _ in .unmarked })
        let restored = try #require(undone.grades[clipA])
        #expect(restored.shotGrades.shotMatch(for: splitID) == nil)
        #expect(restored.shotMatch == clipLayer)

        let redone = try #require(history.perform(.redo, scope: .styles, current: { _ in restored }) { _ in .unmarked })
        #expect(redone.grades[clipA]?.shotGrades.shotMatch(for: splitID) == shotLayer)
    }

    // MARK: - PortableEditRecipe

    @Test func portableRecipeCarriesShotMatchAndPreservesLegacyFormatWhenNil() throws {
        // Without shotMatch, recipe stays v1 and omits "shotMatch".
        var plain = Grade()
        plain.picture.exposure = 0.25
        let plainRecipe = try PortableEditRecipe(name: "Plain", grade: plain, groups: [.picture])
        #expect(plainRecipe.version == 1)
        #expect(plainRecipe.groups == [.picture])
        let plainData = try JSONEncoder().encode(plainRecipe)
        let plainJSON = try #require(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        #expect(plainJSON["shotMatch"] == nil)

        // With shotMatch, recipe uses v5, carries RecipeGroup.match, and applies without needing reference file.
        var matched = plain
        let layer = sampleLayer(path: "/nonexistent/moved-reference.arw", summary: "moved-reference.arw")
        matched.shotMatch = layer
        let matchRecipe = try PortableEditRecipe(name: "Hero Match", grade: matched, groups: [.picture, .match])
        #expect(matchRecipe.version == 5)
        #expect(matchRecipe.groups == [.picture, .match])

        let encoded = try JSONEncoder().encode(matchRecipe)
        let decoded = try JSONDecoder().decode(PortableEditRecipe.self, from: encoded)
        #expect(decoded.version == 5)
        #expect(decoded.groups == [.picture, .match])

        var target = Grade()
        target.crop = .square
        let applied = try decoded.applying(to: target, groups: [.match], availableStyles: [:])
        #expect(applied.shotMatch == layer)
        #expect(applied.picture == target.picture)
        #expect(applied.crop == .square)

        // Copy-edits round-trip includes `.match` when present and applies via defaultCopyGroups.
        let copy = try PortableEditRecipe(copyingEditsFrom: matched)
        #expect(copy.groups.contains(.match))
        let pasted = try copy.prepared(groups: PortableEditRecipe.defaultCopyGroups, availableStyles: [:])
            .applying(to: Grade(), isVideo: true)
        #expect(pasted.shotMatch == layer)

        // Requesting only `.match` on an item without a Shot Match throws clearly.
        #expect(throws: LuttyError.self) {
            _ = try PortableEditRecipe(name: "Empty Match", grade: plain, groups: [.match])
        }
    }

    @Test func portableRecipeRejectsVersionMismatchAndOutOfRangeShotMatch() throws {
        var grade = Grade()
        grade.shotMatch = sampleLayer()
        let recipe = try PortableEditRecipe(name: "Match", grade: grade, groups: [.match])
        let data = try JSONEncoder().encode(recipe)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // Version 4 claiming to contain shotMatch is rejected.
        object["version"] = 4
        let badVersion = try JSONDecoder().decode(
            PortableEditRecipe.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        #expect(throws: LuttyError.self) {
            _ = try badVersion.prepared(groups: [.match], availableStyles: [:])
        }

        // Version 5 with out-of-range strength is rejected.
        object["version"] = 5
        var matchObj = try #require(object["shotMatch"] as? [String: Any])
        var optionsObj = try #require(matchObj["options"] as? [String: Any])
        optionsObj["strength"] = 2.75
        matchObj["options"] = optionsObj
        object["shotMatch"] = matchObj
        let badStrength = try JSONDecoder().decode(
            PortableEditRecipe.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        #expect(throws: LuttyError.self) {
            _ = try badStrength.prepared(groups: [.match], availableStyles: [:])
        }
    }

    // MARK: - Automation v11

    @Test func automationV10WorkflowsStillLoadAndKeepTheirVersion() throws {
        // Plain v1 grade workflow stays v1.
        var after = Grade()
        after.picture.exposure = 0.5
        let pictureStep = try #require(try AutomationStep.capture(before: Grade(), after: after, title: "Expose"))
        let v1 = AutomationWorkflow(name: "Expose Only", steps: [pictureStep])
        #expect(v1.version == 1)
        try v1.validate()

        // V10 Audio Match workflow still encodes/decodes as v10 and validates cleanly.
        let targetKey = AutomationAudioMatchStep.TargetKey(
            sourcePath: "/clips/a.mov",
            relativePath: "a.mov",
            fileName: "a.mov"
        )
        var afterAudio = AudioEdits()
        afterAudio.gainDB = -2.5
        let audioStep = AutomationAudioMatchStep(
            mode: .levels,
            entries: [
                .init(
                    target: targetKey,
                    clipClass: .speech,
                    disposition: .matched,
                    isReference: false,
                    before: AudioEdits(),
                    after: afterAudio
                )
            ]
        )
        let v10 = AutomationWorkflow(name: "Audio Match", audioMatch: [audioStep])
        #expect(v10.version == 10)
        let data = try JSONEncoder().encode(v10)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        #expect(decoded.version == 10)
        try decoded.validate()
    }

    @Test func automationV11RecordsAndReplaysClipAndPerShotShotMatch() throws {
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
        #expect(workflow.version == 11)
        let data = try JSONEncoder().encode(workflow)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        #expect(decoded.version == 11)
        try decoded.validate()

        // Synchronous replay works without needing any reference file on disk.
        let prepared = try decoded.prepared(availableStyles: [:])
        let replayed = try prepared.apply(to: Grade(), isVideo: false)
        #expect(replayed.shotMatch == updated.shotMatch)

        // Removing a match in a workflow clears an existing match on the target.
        let clearWorkflow = AutomationWorkflow(name: "Clear Match", steps: [removeStep])
        #expect(clearWorkflow.version == 11)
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
        #expect(shotWorkflow.version == 11)
        let shotDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(shotWorkflow))
        try shotDecoded.validate()

        let shotReplayed = try shotDecoded.prepared(availableStyles: [:]).apply(to: splitBase, isVideo: true, sourceDuration: 3.0)
        #expect(shotReplayed.shotGrades.shotMatch(for: shot2ID) == shotLayer)
        #expect(shotReplayed.shotGrades.pictureDelta(for: shot2ID) == picDelta)
    }

    @Test func automationV11ResolveWhenAvailableReSolvesOrFallsBackCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-shotmatch-auto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tempCache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let refURL = dir.appending(path: "ref-bright.png")
        let tgtURL = dir.appending(path: "tgt-dark.png")
        try writeSolidPNG(r: 0.72, g: 0.64, b: 0.52, to: refURL)
        try writeSolidPNG(r: 0.24, g: 0.24, b: 0.26, to: tgtURL)

        // 1. `.source` reference exists on disk: resolveWhenAvailable re-solves and preserves user fine-tune deltas.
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
        #expect(sourceWF.version == 11)
        let decodedSource = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(sourceWF))
        try decodedSource.validate()

        let preparedSource = try decodedSource.prepared(availableStyles: [:])
        let resolvedGrade = try await preparedSource.apply(to: Grade(), source: tgtURL, shotMatchCache: tempCache)
        let resolvedLayer = try #require(resolvedGrade.shotMatch)
        // Bright ref vs dark target -> freshly solved exposureEV must be positive (not the stale -1.5).
        #expect(resolvedLayer.parameters.exposureEV > 0.5)
        // Recorded fine-tune deltas must be preserved.
        #expect(abs(resolvedLayer.parameters.exposureEVDelta - 0.15) < 1e-6)
        #expect(abs(resolvedLayer.parameters.warmthDelta - (-0.05)) < 1e-6)

        // 2. `.graded` reference without a workspace saved-grade lookup falls back cleanly to the recorded layer
        //    rather than silently re-solving against an ungraded `Grade()`.
        var recordedGraded = sampleLayer(path: refURL.path, summary: refURL.lastPathComponent, exposureEV: -1.5, warmth: -0.5)
        recordedGraded.reference.referenceMode = .graded
        let gradedStep = try AutomationStep.shotMatchStep(
            title: "Resolve Graded Match",
            layer: recordedGraded,
            replayMode: .resolveWhenAvailable
        )
        let preparedGraded = try AutomationWorkflow(name: "Resolve Graded", steps: [gradedStep])
            .prepared(availableStyles: [:])
        let gradedWithoutLookup = try await preparedGraded.apply(to: Grade(), source: tgtURL, shotMatchCache: tempCache)
        #expect(gradedWithoutLookup.shotMatch == recordedGraded)

        // 3. `.graded` reference WITH a saved-grade lookup re-solves against the reference's saved grade.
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

        // 4. Corrupt-but-present reference file falls back cleanly to recorded layer without aborting replay.
        try Data("not a valid png".utf8).write(to: refURL)
        let corruptFallback = try await preparedSource.apply(to: Grade(), source: tgtURL, shotMatchCache: tempCache)
        #expect(corruptFallback.shotMatch == recordedSource)

        // 5. Reference removed from disk: falls back cleanly to the stored recorded layer.
        try FileManager.default.removeItem(at: refURL)
        let missingFallback = try await preparedSource.apply(to: Grade(), source: tgtURL, shotMatchCache: tempCache)
        #expect(missingFallback.shotMatch == recordedSource)
    }

    @Test func continuousEditKeyRejectsCompoundChangesAndStrictDecodeAllowsWideFineTuneDeltas() throws {
        var before = Grade()
        before.shotMatch = sampleLayer()

        // Changing strength alongside an unrelated field (`crop` or `picture`) must NOT return a coalescing key.
        var compound = before
        compound.shotMatch?.options.strength = 0.5
        compound.crop = .square
        #expect(compound.shotMatchContinuousEditKey(from: before) == nil)

        var compoundPicture = before
        compoundPicture.shotMatch?.options.strength = 0.5
        compoundPicture.picture.exposure = 0.3
        #expect(compoundPicture.shotMatchContinuousEditKey(from: before) == nil)

        // Wide fine-tune deltas (e.g. warmth -0.8 -> effective 0.5 => delta 1.3) pass strict decode and validation.
        var wideLayer = sampleLayer(warmth: -0.8, tint: 0.9)
        wideLayer.parameters.effectiveWarmth = 0.5
        wideLayer.parameters.effectiveTint = -1.2
        wideLayer.parameters.effectiveExposureEV = 3.5
        let wideStep = try AutomationStep.shotMatchStep(title: "Wide Fine-Tune", layer: wideLayer)
        let wideWF = AutomationWorkflow(name: "Wide Fine-Tune", steps: [wideStep])
        let decodedWide = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(wideWF))
        try decodedWide.validate()
    }

    @Test func automationV11ValidatesVersionAndOutOfRangeValues() throws {
        let step = try AutomationStep.shotMatchStep(title: "Match", layer: sampleLayer())
        let wf = AutomationWorkflow(name: "Validate Match", steps: [step])
        let data = try JSONEncoder().encode(wf)

        func mutated(_ mutate: (inout [String: Any]) throws -> Void) throws -> AutomationWorkflow {
            var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            try mutate(&root)
            let bytes = try JSONSerialization.data(withJSONObject: root)
            return try JSONDecoder().decode(AutomationWorkflow.self, from: bytes)
        }

        // Mislabelled version 10 with a shotMatch step fails validation.
        let wrongVersion = try mutated { $0["version"] = 10 }
        #expect(throws: LuttyError.self) { try wrongVersion.validate() }

        // Out-of-range options.strength (> 1.5).
        let badStrength = try mutated { root in
            var steps = try #require(root["steps"] as? [[String: Any]])
            var sm = try #require(steps[0]["shotMatch"] as? [String: Any])
            var layer = try #require(sm["layer"] as? [String: Any])
            var opts = try #require(layer["options"] as? [String: Any])
            opts["strength"] = 2.0
            layer["options"] = opts
            sm["layer"] = layer
            steps[0]["shotMatch"] = sm
            root["steps"] = steps
        }
        #expect(throws: LuttyError.self) { try badStrength.validate() }

        // Out-of-range parameters.exposureEV (> 3.5).
        let badExposure = try mutated { root in
            var steps = try #require(root["steps"] as? [[String: Any]])
            var sm = try #require(steps[0]["shotMatch"] as? [String: Any])
            var layer = try #require(sm["layer"] as? [String: Any])
            var params = try #require(layer["parameters"] as? [String: Any])
            params["exposureEV"] = 6.0
            layer["parameters"] = params
            sm["layer"] = layer
            steps[0]["shotMatch"] = sm
            root["steps"] = steps
        }
        #expect(throws: LuttyError.self) { try badExposure.validate() }

        // Non-monotonic toneCurveL.
        let badCurve = try mutated { root in
            var steps = try #require(root["steps"] as? [[String: Any]])
            var sm = try #require(steps[0]["shotMatch"] as? [String: Any])
            var layer = try #require(sm["layer"] as? [String: Any])
            var params = try #require(layer["parameters"] as? [String: Any])
            params["toneCurveL"] = [0.0, 0.4, 0.2, 0.5, 0.7, 0.8, 1.0]
            layer["parameters"] = params
            sm["layer"] = layer
            steps[0]["shotMatch"] = sm
            root["steps"] = steps
        }
        #expect(throws: LuttyError.self) { try badCurve.validate() }

        // layer: null with resolveWhenAvailable is invalid.
        #expect(throws: LuttyError.self) {
            _ = try AutomationStep.shotMatchStep(title: "Invalid Clear", layer: nil, replayMode: .resolveWhenAvailable)
        }
    }

    @Test func widenedWBAndSplitToneZonesStrictValidationAcrossRecipeAndAutomation() throws {
        // 1. Widened baseline warmth/tint in -2...2 and deltas up to ±4.0 + non-nil splitToneZones pass cleanly.
        let zones = ShotMatchSplitToneZones(
            shadows: .init(mklMatrix: [1.1, -0.05, -0.05, 0.92], meanSrcAB: [0.01, -0.01], meanRefAB: [-0.04, -0.02]),
            midtones: .init(mklMatrix: [1.0, 0.0, 0.0, 1.0], meanSrcAB: [0.0, 0.0], meanRefAB: [0.0, 0.0]),
            highlights: .init(mklMatrix: [1.05, 0.04, 0.04, 1.08], meanSrcAB: [-0.01, 0.01], meanRefAB: [0.03, 0.05])
        )
        var wideLayer = sampleLayer(warmth: -1.85, tint: 1.65)
        wideLayer.parameters.effectiveWarmth = 1.95 // warmthDelta = +3.80
        wideLayer.parameters.effectiveTint = -1.85  // tintDelta = -3.50
        wideLayer.parameters.splitToneZones = zones

        // PortableEditRecipe stays v5 when only `.match` is included and round-trips splitToneZones + wide WB.
        var grade = Grade()
        grade.shotMatch = wideLayer
        let recipe = try PortableEditRecipe(name: "Wide Split Match", grade: grade, groups: [.match])
        #expect(recipe.version == 5)
        let recipeData = try JSONEncoder().encode(recipe)
        let decodedRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: recipeData)
        let applied = try decodedRecipe.applying(to: Grade(), groups: [.match], availableStyles: [:])
        #expect(applied.shotMatch == wideLayer)

        // AutomationWorkflow stays v11 for Shot Match steps and round-trips splitToneZones + wide WB.
        let step = try AutomationStep.shotMatchStep(title: "Wide Split Match", layer: wideLayer)
        let workflow = AutomationWorkflow(name: "Wide Split Workflow", steps: [step])
        #expect(workflow.version == 11)
        let wfData = try JSONEncoder().encode(workflow)
        let decodedWF = try JSONDecoder().decode(AutomationWorkflow.self, from: wfData)
        try decodedWF.validate()
        let replayed = try decodedWF.prepared(availableStyles: [:]).apply(to: Grade(), isVideo: false)
        #expect(replayed.shotMatch == wideLayer)

        // 2. Out-of-range widened WB (> 2.0 or delta > 4.0) and malformed/out-of-range splitToneZones are rejected.
        func mutatedLayer(_ mutate: (inout [String: Any]) throws -> Void) throws -> Data {
            let encoded = try JSONEncoder().encode(wideLayer)
            var obj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            try mutate(&obj)
            return try JSONSerialization.data(withJSONObject: obj)
        }

        let badWarmth = try mutatedLayer { obj in
            var p = try #require(obj["parameters"] as? [String: Any])
            p["warmth"] = 2.5
            obj["parameters"] = p
        }
        #expect(throws: LuttyError.self) { _ = try ShotMatchAutomation.decodeValidatedLayer(from: badWarmth) }

        let badWarmthDelta = try mutatedLayer { obj in
            var p = try #require(obj["parameters"] as? [String: Any])
            p["warmthDelta"] = 4.5
            obj["parameters"] = p
        }
        #expect(throws: LuttyError.self) { _ = try ShotMatchAutomation.decodeValidatedLayer(from: badWarmthDelta) }

        let badZoneMatrix = try mutatedLayer { obj in
            var p = try #require(obj["parameters"] as? [String: Any])
            var st = try #require(p["splitToneZones"] as? [String: Any])
            var sh = try #require(st["shadows"] as? [String: Any])
            sh["mklMatrix"] = [9.0, 0.0, 0.0, 1.0]
            st["shadows"] = sh
            p["splitToneZones"] = st
            obj["parameters"] = p
        }
        #expect(throws: LuttyError.self) { _ = try ShotMatchAutomation.decodeValidatedLayer(from: badZoneMatrix) }

        let badZoneMean = try mutatedLayer { obj in
            var p = try #require(obj["parameters"] as? [String: Any])
            var st = try #require(p["splitToneZones"] as? [String: Any])
            var hi = try #require(st["highlights"] as? [String: Any])
            hi["meanRefAB"] = [0.8, 0.0]
            st["highlights"] = hi
            p["splitToneZones"] = st
            obj["parameters"] = p
        }
        #expect(throws: LuttyError.self) { _ = try ShotMatchAutomation.decodeValidatedLayer(from: badZoneMean) }

        let unknownZoneKey = try mutatedLayer { obj in
            var p = try #require(obj["parameters"] as? [String: Any])
            var st = try #require(p["splitToneZones"] as? [String: Any])
            st["extraZone"] = ["mklMatrix": [1, 0, 0, 1]]
            p["splitToneZones"] = st
            obj["parameters"] = p
        }
        #expect(throws: DecodingError.self) { _ = try ShotMatchAutomation.decodeValidatedLayer(from: unknownZoneKey) }
    }

    private func writeSolidPNG(r: CGFloat, g: CGFloat, b: CGFloat, to url: URL) throws {
        let engine = GradeEngine()
        let color = CIColor(red: r, green: g, blue: b, alpha: 1.0, colorSpace: GradeEngine.sRGB)!
        let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        try engine.context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
}
