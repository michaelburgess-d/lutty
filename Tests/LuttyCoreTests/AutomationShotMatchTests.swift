import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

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
        let undoRemove = try #require(history.perform(.undo, scope: .styles) { _ in removed })
        let afterUndoRemove = try #require(undoRemove.grades[clipA])
        #expect(afterUndoRemove.shotMatch == adjusted.shotMatch)
        #expect(afterUndoRemove.crop == .square)

        let undoStrength = try #require(history.perform(.undo, scope: .styles) { _ in afterUndoRemove })
        let afterUndoStrength = try #require(undoStrength.grades[clipA])
        #expect(afterUndoStrength.shotMatch == matched.shotMatch)
        #expect(afterUndoStrength.crop == .square)

        let undoApply = try #require(history.perform(.undo, scope: .styles) { _ in afterUndoStrength })
        let afterUndoApply = try #require(undoApply.grades[clipA])
        #expect(afterUndoApply.shotMatch == nil)
        #expect(afterUndoApply.crop == .square)

        // Redo restores the exact match layer.
        let redoApply = try #require(history.perform(.redo, scope: .styles) { _ in afterUndoApply })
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

        let undone = try #require(history.perform(.undo, scope: .styles) { _ in shotMatched })
        let restored = try #require(undone.grades[clipA])
        #expect(restored.shotGrades.shotMatch(for: splitID) == nil)
        #expect(restored.shotMatch == clipLayer)

        let redone = try #require(history.perform(.redo, scope: .styles) { _ in restored })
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

        let refURL = dir.appending(path: "ref-bright.png")
        let tgtURL = dir.appending(path: "tgt-dark.png")
        try writeSolidPNG(r: 0.72, g: 0.64, b: 0.52, to: refURL)
        try writeSolidPNG(r: 0.24, g: 0.24, b: 0.26, to: tgtURL)

        // 1. Reference exists on disk: resolveWhenAvailable re-solves and preserves user fine-tune deltas.
        var recorded = sampleLayer(path: refURL.path, summary: refURL.lastPathComponent, exposureEV: -1.5, warmth: -0.5)
        recorded.parameters.exposureEVDelta = 0.15
        recorded.parameters.warmthDelta = -0.05
        let step = try AutomationStep.shotMatchStep(
            title: "Resolve Match",
            layer: recorded,
            replayMode: .resolveWhenAvailable
        )
        let wf = AutomationWorkflow(name: "Resolve Match", steps: [step])
        #expect(wf.version == 11)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: try JSONEncoder().encode(wf))
        try decoded.validate()

        let prepared = try decoded.prepared(availableStyles: [:])
        let resolvedGrade = try await prepared.apply(to: Grade(), source: tgtURL)
        let resolvedLayer = try #require(resolvedGrade.shotMatch)
        // Bright ref vs dark target -> freshly solved exposureEV must be positive (not the stale -1.5).
        #expect(resolvedLayer.parameters.exposureEV > 0.5)
        // Recorded fine-tune deltas must be preserved.
        #expect(abs(resolvedLayer.parameters.exposureEVDelta - 0.15) < 1e-6)
        #expect(abs(resolvedLayer.parameters.warmthDelta - (-0.05)) < 1e-6)

        // 2. Reference removed from disk: falls back cleanly to the stored recorded layer.
        try FileManager.default.removeItem(at: refURL)
        let fallbackGrade = try await prepared.apply(to: Grade(), source: tgtURL)
        #expect(fallbackGrade.shotMatch == recorded)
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

    private func writeSolidPNG(r: CGFloat, g: CGFloat, b: CGFloat, to url: URL) throws {
        let engine = GradeEngine()
        let color = CIColor(red: r, green: g, blue: b, alpha: 1.0, colorSpace: GradeEngine.sRGB)!
        let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        try engine.context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
}
