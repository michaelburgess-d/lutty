import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutoBiasPersistenceTests {
    private let asset = URL(fileURLWithPath: "/clips/one.mov")

    private var measured: Grade {
        var grade = Grade()
        grade.autoMode = .tone
        grade.autoAdjustment = .init(mode: .tone, scope: .clip, sampleCount: 3, exposureStops: 0.5)
        return grade
    }

    @Test func historyUndoesBiasAcrossAModeChangeAndBlocksOverlappingBiasEdits() throws {
        let original = measured
        var biased = original
        biased.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        let set = EditHistoryChange(media: asset, before: original, after: biased)
        #expect(set.inferredScope == .styles && set.inferredLabel == "Change Personal Auto")

        var modeChanged = biased
        modeChanged.autoMode = .auto
        modeChanged.autoAdjustment = .init(mode: .auto, scope: .clip, sampleCount: 4)
        let mode = EditHistoryChange(media: asset, before: biased, after: modeChanged)
        var history = EditHistory()
        history.record([set], label: set.inferredLabel, scope: .styles)
        history.record([mode], label: mode.inferredLabel, scope: .styles)
        let setID = try #require(history.entries.first?.id)
        #expect(history.availability(.undo, scope: .styles, target: setID).canApply)

        let undoSet = try #require(history.perform(.undo, scope: .styles, through: setID, current: { _ in modeChanged }) { _ in .unmarked })
        let unbiased = try #require(undoSet.grades[asset])
        #expect(unbiased.autoBias == nil && unbiased.autoMode == modeChanged.autoMode)
        #expect(unbiased.autoAdjustment == modeChanged.autoAdjustment)

        let redoSet = try #require(history.perform(.redo, scope: .styles, through: setID, current: { _ in unbiased }) { _ in .unmarked })
        #expect(redoSet.grades[asset]?.autoBias == biased.autoBias)
        #expect(redoSet.grades[asset]?.autoAdjustment == modeChanged.autoAdjustment)

        let clear = EditHistoryChange(media: asset, before: modeChanged, after: unbiased)
        #expect(clear.inferredScope == .styles && clear.inferredLabel == set.inferredLabel)
        history.record([clear], label: clear.inferredLabel, scope: .styles)
        #expect(history.availability(.undo, scope: .styles, target: setID).reason != nil)
        #expect(history.perform(.undo, scope: .styles, through: setID, current: { _ in unbiased }, currentMark: { _ in .unmarked }) == nil)
        let undoClear = try #require(history.perform(.undo, current: { _ in unbiased }) { _ in .unmarked })
        #expect(undoClear.grades[asset]?.autoBias == biased.autoBias)
        let redoClear = try #require(history.perform(.redo, current: { undoClear.grades[$0] }) { _ in .unmarked })
        let cleared = try #require(redoClear.grades[asset])
        #expect(cleared.autoBias == nil && cleared.autoAdjustment == modeChanged.autoAdjustment)
    }

    @Test func historyUndoesModeAcrossABiasChange() throws {
        let original = measured
        var off = original
        off.autoMode = .off
        off.autoAdjustment = nil
        var biased = off
        biased.autoBias = try AutoBias(offsets: [.contrast: -0.25])
        var history = EditHistory()
        history.record([.init(media: asset, before: original, after: off)], label: "Change Auto", scope: .styles)
        history.record([.init(media: asset, before: off, after: biased)], label: "Change Personal Auto", scope: .styles)
        let modeID = try #require(history.entries.first?.id)
        let operation = try #require(history.perform(.undo, scope: .styles, through: modeID, current: { _ in biased }) { _ in .unmarked })
        #expect(operation.grades[asset]?.autoMode == original.autoMode)
        #expect(operation.grades[asset]?.autoBias == biased.autoBias)
    }

    @Test func automationRecordsSparseSetAndClearAndReplaysIdempotently() throws {
        var original = measured
        original.picture.saturation = 0.375
        var biased = original
        let newBias = try AutoBias(offsets: [.warmth: 0.25])
        biased.autoBias = newBias
        var target = original
        target.autoBias = try AutoBias(offsets: [.tint: -0.125])

        let setCapture = try AutomationStep.capture(before: original, after: biased, title: "Set offset")
        let set = try #require(setCapture)
        let clearCapture = try AutomationStep.capture(before: biased, after: original, title: "Clear offset")
        let clear = try #require(clearCapture)
        #expect(try AutomationStep.capture(before: biased, after: biased, title: "No change") == nil)

        for (step, expected) in [(set, Optional(newBias)), (clear, nil)] {
            let data = try JSONEncoder().encode(AutomationWorkflow(name: "Personal Auto", steps: [step]))
            let root = try object(data)
            #expect(root["version"] as? Int == 5)
            let fields = try #require((root["steps"] as? [[String: Any]])?.first)
            #expect(Set(fields.keys) == ["id", "title", "dependencyNames", "autoBias"])
            if expected != nil {
                #expect(fields["autoBias"] as? [String: Double] == ["warmth": 0.25])
            } else {
                #expect(fields["autoBias"] is NSNull)
            }

            let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
            #expect(workflow.gradeStepCount == 1 && workflow.momentStepCount == 0)
            let prepared = try workflow.prepared(availableStyles: [:])
            let replayed = try prepared.apply(to: target, isVideo: false)
            let repeated = try prepared.apply(to: replayed, isVideo: false)
            for result in [replayed, repeated] {
                #expect(result.autoBias == expected)
                #expect(result.autoMode == target.autoMode && result.autoAdjustment == target.autoAdjustment)
                #expect(result.picture == target.picture)
            }
        }
    }

    @Test func automationPreservesLegacyEncodingAndUpgradesWhenRecordingBias() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let legacyData = Data("""
        {"id":"942E1BCE-A060-46BA-A9C1-EC026E22DBBA","name":"Legacy","steps":[{"auto":"off","dependencyNames":{},"id":"0B6C6C1E-4B8C-4E31-9E8E-2E6B0C3D9A01","title":"Change Auto"}],"version":1}
        """.utf8)
        var legacy = try JSONDecoder().decode(AutomationWorkflow.self, from: legacyData)
        #expect(try encoder.encode(legacy) == legacyData)
        var biased = measured
        biased.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        let replayed = try legacy.prepared(availableStyles: [:]).apply(to: biased, isVideo: false)
        #expect(replayed.autoMode == .off && replayed.autoAdjustment == nil && replayed.autoBias == biased.autoBias)

        let setCapture = try AutomationStep.capture(before: measured, after: biased, title: "Set offset")
        let set = try #require(setCapture)
        legacy.steps.append(set)
        try legacy.validate()
        #expect(try object(encoder.encode(legacy))["version"] as? Int == 5)
    }

    @Test func automationVersionFiveKeepsMomentAndUnifyReplay() throws {
        var biased = measured
        biased.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        let empty = ClipMoments()
        var bookmarked = empty
        let end = CMTime(value: 1, timescale: 1)
        let moment = try Moment(sourceTime: .zero, sourceStart: .zero, sourceEnd: end,
                                origin: .user, score: 1, reasons: [.manual], state: .kept)
        try bookmarked.upsert(moment)
        let bookmarkCapture = try AutomationStep.capture(before: measured, after: measured, title: "Add Moment",
                                                           moments: (empty, bookmarked))
        let bookmark = try #require(bookmarkCapture)
        let setCapture = try AutomationStep.capture(before: measured, after: biased, title: "Set offset")
        let set = try #require(setCapture)
        let unify = AutomationUnifyStep(title: "Restore defaults", change: .styleDefaults)
        var workflow = AutomationWorkflow(name: "Personal Auto and Moments", steps: [bookmark], unify: [unify])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let versionFour = try encoder.encode(workflow)
        #expect(try object(versionFour)["version"] as? Int == 4)
        workflow.steps.append(set)
        let encoded = try encoder.encode(workflow)
        let restored = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        #expect(restored.version == 5 && restored.unify == [unify])
        #expect(restored.gradeStepCount == 1 && restored.momentStepCount == 1)
        #expect(try encoder.encode(restored) == encoded)

        let prepared = try restored.prepared(availableStyles: [:])
        let applied = try prepared.apply(to: measured, moments: empty, isVideo: true, sourceDuration: end)
        #expect(applied.grade.autoBias == biased.autoBias && applied.moments == bookmarked)
        var options = UnifyOptions()
        options.maxClipSeconds = 5
        let reel = try restored.applyingUnify(to: UnifyCommit(files: [], options: options))
        #expect(reel.options.usesStyleDefaults)
    }

    @Test func automationRejectsMislabelledOrMalformedBiasBeforeReplay() throws {
        var edited = measured
        edited.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        let earlierCapture = try AutomationStep.capture(before: measured, after: edited, title: "Set offset")
        let earlier = try #require(earlierCapture)
        var root = try object(JSONEncoder().encode(AutomationWorkflow(name: "Personal Auto", steps: [earlier])))
        var fields = try #require((root["steps"] as? [[String: Any]])?.first)

        func decode() throws -> AutomationWorkflow {
            try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: root))
        }
        for payload in [NSNull() as Any, ["warmth": 0.25]] {
            fields["autoBias"] = payload
            root["steps"] = [fields]
            for version in 1...4 {
                root["version"] = version
                let workflow = try decode()
                #expect(throws: LuttyError.self) { try workflow.prepared(availableStyles: [:]) }
            }
        }
        root["version"] = 5
        for payload in [true as Any, ["unknown": 1], ["exposure": 9], ["warmth": "0.25"]] {
            fields["autoBias"] = payload
            root["steps"] = [fields]
            #expect(throws: DecodingError.self) { try decode() }
        }
    }

    @Test func recipesRoundTripBiasOnlyWithTheAutoGroup() throws {
        var source = measured
        source.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        source.picture.warmth = -0.5
        let recipe = try PortableEditRecipe(name: "Personal Auto", grade: source, groups: [.auto, .picture])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(recipe)
        let root = try object(data)
        #expect(root["version"] as? Int == 4 && root["auto"] as? String == "tone")
        #expect(root["autoBias"] as? [String: Double] == ["warmth": 0.25])
        let restored = try JSONDecoder().decode(PortableEditRecipe.self, from: data)
        #expect(try encoder.encode(restored) == data)
        #expect(restored.groups == [.auto, .picture])

        var target = measured
        target.autoBias = try AutoBias(offsets: [.tint: 0.25])
        let auto = try restored.applying(to: target, groups: [.auto], availableStyles: [:])
        #expect(auto.autoBias == source.autoBias && auto.autoAdjustment == target.autoAdjustment)
        #expect(auto.picture == target.picture)
        let picture = try restored.applying(to: target, groups: [.picture], availableStyles: [:])
        #expect(picture.autoBias == target.autoBias && picture.picture == source.picture)

        let pictureOnly = try PortableEditRecipe(name: "Picture", grade: source, groups: [.picture])
        #expect(pictureOnly.version == 1)
        #expect(try object(encoder.encode(pictureOnly))["autoBias"] == nil)
        let legacyAuto = try PortableEditRecipe(name: "Auto", grade: measured, groups: [.auto])
        #expect(legacyAuto.version == 1)
        #expect(try object(encoder.encode(legacyAuto))["autoBias"] == nil)
        var withoutBias = try object(encoder.encode(legacyAuto))
        withoutBias["version"] = 4
        let redundantVersion = try JSONDecoder().decode(PortableEditRecipe.self,
                                                        from: JSONSerialization.data(withJSONObject: withoutBias))
        #expect(try encoder.encode(redundantVersion) == encoder.encode(legacyAuto))
        let legacyCopy = try PortableEditRecipe(copyingEditsFrom: measured, groups: [.auto])
        #expect(legacyCopy.version == 3)
        #expect(try legacyAuto.applying(to: target, groups: [.auto], availableStyles: [:]).autoBias == target.autoBias)
        #expect(try legacyCopy.applying(to: target, groups: [.auto], availableStyles: [:]).autoBias == target.autoBias)
        let copy = try PortableEditRecipe(copyingEditsFrom: source, groups: [.auto])
        #expect(copy.version == 4)
        let pasted = try copy.applying(to: target, groups: [.auto], availableStyles: [:])
        #expect(pasted.autoBias == source.autoBias && pasted.autoAdjustment == nil)
    }

    @Test func recipeValidatesBiasVersionPayloadAndAutoGroupAndCanClearExplicitly() throws {
        var target = measured
        target.autoBias = try AutoBias(offsets: [.warmth: 0.25])
        let recipe = try PortableEditRecipe(name: "Personal Auto", grade: target, groups: [.auto, .picture])
        var root = try object(JSONEncoder().encode(recipe))
        func decode() throws -> PortableEditRecipe {
            try JSONDecoder().decode(PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: root))
        }

        root["autoBias"] = NSNull()
        let clear = try decode()
        #expect(try object(JSONEncoder().encode(clear))["autoBias"] is NSNull)
        let cleared = try clear.applying(to: target, groups: [.auto], availableStyles: [:])
        #expect(cleared.autoBias == nil && cleared.autoAdjustment == target.autoAdjustment)
        #expect(try clear.applying(to: target, groups: [.picture], availableStyles: [:]).autoBias == target.autoBias)

        for version in 1...3 {
            root["version"] = version
            let mislabelled = try decode()
            #expect(throws: LuttyError.self) { try mislabelled.prepared(groups: [.picture], availableStyles: [:]) }
        }
        root["version"] = 4
        root["auto"] = nil
        let unowned = try decode()
        #expect(throws: LuttyError.self) { try unowned.prepared(groups: [.picture], availableStyles: [:]) }

        root["auto"] = "tone"
        root["autoBias"] = ["warmth": 2.25]
        #expect(throws: DecodingError.self) { try decode() }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
