import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutomationAudioMatchTests {
    // MARK: - Helpers

    private static func speechProfile(
        loudness: Double = -22.0,
        noiseFloor: Double = -50.0,
        rumbleRatio: Double = 0.50,
        bands: AudioMatchBandValues = AudioMatchBandValues(bass: -18, lowMid: -20, mid: -22, highMid: -21, treble: -19)
    ) -> AudioMatchProfile {
        AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .speech,
            integratedLUFS: loudness,
            speechLUFS: loudness,
            noiseFloorLUFS: noiseFloor,
            speechFraction: 0.65,
            rumbleRatio: rumbleRatio,
            bandLevelsDB: bands,
            truePeakDBTP: -6.0
        )
    }

    private static func ambienceProfile(
        loudness: Double = -30.0,
        noiseFloor: Double = -48.0,
        rumbleRatio: Double = 0.10,
        bands: AudioMatchBandValues = AudioMatchBandValues(bass: -24, lowMid: -20, mid: -18, highMid: -20, treble: -23)
    ) -> AudioMatchProfile {
        AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .ambience,
            integratedLUFS: loudness,
            speechLUFS: nil,
            noiseFloorLUFS: noiseFloor,
            speechFraction: 0.02,
            rumbleRatio: rumbleRatio,
            bandLevelsDB: bands,
            truePeakDBTP: -12.0
        )
    }

    private static func silentProfile() -> AudioMatchProfile {
        AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .silent,
            integratedLUFS: nil,
            speechLUFS: nil,
            noiseFloorLUFS: nil,
            speechFraction: 0,
            rumbleRatio: 0,
            bandLevelsDB: nil,
            truePeakDBTP: nil
        )
    }

    private static func makeTransaction(
        scope: [URL],
        profiles: [URL: AudioMatchProfile],
        edits: [URL: AudioEdits]? = nil,
        options: BatchAudioMatch.Options = BatchAudioMatch.Options()
    ) throws -> BatchAudioMatch.Transaction {
        let initialEdits = edits ?? Dictionary(uniqueKeysWithValues: scope.map { ($0, AudioEdits()) })
        let identities = Dictionary(uniqueKeysWithValues: scope.enumerated().map { index, url in
            (url, BatchAudioMatch.ClipIdentity(snapshotToken: "snap-\(index)"))
        })
        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: scope,
            audioEdits: initialEdits,
            profiles: profiles,
            identities: identities,
            scopeSnapshotToken: "scope-v1"
        )
        let current = BatchAudioMatch.CurrentState(
            orderedScope: scope,
            audioEdits: initialEdits,
            identities: identities,
            scopeSnapshotToken: "scope-v1"
        )
        let outcome = BatchAudioMatch.prepareTransaction(from: captured, current: current, options: options)
        return try #require(outcome.value)
    }

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - TargetKey Path Helpers

    @Test func targetKeyCommonRootAndRelativePaths() {
        let single = URL(fileURLWithPath: "/recorded/shoot/clip-a.mov")
        let singleRoot = AutomationAudioMatchStep.TargetKey.commonRoot(for: [single])
        #expect(singleRoot.standardizedFileURL.path == "/recorded/shoot")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: single, under: singleRoot) == "clip-a.mov")

        let nestedA = URL(fileURLWithPath: "/a/b/sub/c.mov")
        let nestedB = URL(fileURLWithPath: "/a/b/d.mov")
        let nestedRoot = AutomationAudioMatchStep.TargetKey.commonRoot(for: [nestedA, nestedB])
        #expect(nestedRoot.standardizedFileURL.path == "/a/b")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: nestedA, under: nestedRoot) == "sub/c.mov")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: nestedB, under: nestedRoot) == "d.mov")

        // Sibling folders sharing a string prefix must split on path components, not raw strings.
        let day1 = URL(fileURLWithPath: "/a/day1/clip.mov")
        let day10 = URL(fileURLWithPath: "/a/day10/clip.mov")
        let siblingRoot = AutomationAudioMatchStep.TargetKey.commonRoot(for: [day1, day10])
        #expect(siblingRoot.standardizedFileURL.path == "/a")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: day1, under: siblingRoot) == "day1/clip.mov")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: day10, under: siblingRoot) == "day10/clip.mov")

        // Disjoint top-level roots fall back to "/".
        let dir1 = URL(fileURLWithPath: "/dir1/a.mov")
        let dir2 = URL(fileURLWithPath: "/dir2/b.mov")
        let rootFallback = AutomationAudioMatchStep.TargetKey.commonRoot(for: [dir1, dir2])
        #expect(rootFallback.standardizedFileURL.path == "/")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: dir1, under: rootFallback) == "dir1/a.mov")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: dir2, under: rootFallback) == "dir2/b.mov")

        // Non-standardized paths and root-level files produce non-empty relative paths.
        let unstandardized = URL(fileURLWithPath: "/a/b/../b/./sub/c.mov")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: unstandardized, under: nestedRoot) == "sub/c.mov")
        let rootFile = URL(fileURLWithPath: "/solo.mov")
        let slashRoot = AutomationAudioMatchStep.TargetKey.commonRoot(for: [rootFile])
        #expect(slashRoot.standardizedFileURL.path == "/")
        #expect(AutomationAudioMatchStep.TargetKey.relativePath(of: rootFile, under: slashRoot) == "solo.mov")
    }

    // MARK: - Versioning, Serialization & Workflow Validation

    @Test func versionTenRoundTripAndMetadata() throws {
        let clipA = URL(fileURLWithPath: "/nonexistent-v10/day1/a.mov")
        let clipB = URL(fileURLWithPath: "/nonexistent-v10/day2/b.mov")
        let transaction = try Self.makeTransaction(
            scope: [clipA, clipB],
            profiles: [clipA: Self.speechProfile(), clipB: Self.ambienceProfile()]
        )
        let matchStep = try AutomationAudioMatchStep.capture(from: transaction, title: "Match Dialogue")

        var lifted = Grade()
        lifted.picture.exposure = 0.75
        let gradeStep = try #require(try AutomationStep.capture(before: Grade(), after: lifted, title: "Lift"))
        let unifyStep = AutomationUnifyStep(title: "Choose Noir", change: .style(.noir))

        let matchOnly = AutomationWorkflow(name: "Audio Match Only", audioMatch: [matchStep])
        try matchOnly.validate()
        #expect(matchOnly.version == 10)
        #expect(matchOnly.requiresVideo)
        #expect(matchOnly.hasAudioMatchSteps)
        #expect(matchOnly.stepCount == 1)

        let combined = AutomationWorkflow(name: "Combined", steps: [gradeStep], unify: [unifyStep], audioMatch: [matchStep])
        try combined.validate()
        #expect(combined.version == 10)
        #expect(combined.requiresVideo)
        #expect(combined.hasAudioMatchSteps)
        #expect(combined.stepCount == 3)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(combined)
        let root = try Self.jsonObject(encoded)
        #expect(root["version"] as? Int == 10)
        #expect(root["audioMatch"] != nil)

        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try decoded.validate()
        #expect(decoded.version == 10)
        #expect(decoded.audioMatch == [matchStep])
        #expect(decoded.stepCount == 3)
        #expect(try encoder.encode(decoded) == encoded)
    }

    @Test func legacyVersionsOneThroughNineOmitAudioMatchKey() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        // Version 1 (picture step)
        var exposed = Grade()
        exposed.picture.exposure = 1.0
        let v1Step = try #require(try AutomationStep.capture(before: Grade(), after: exposed, title: "Expose"))
        let v1 = AutomationWorkflow(name: "V1", steps: [v1Step])
        try v1.validate()
        #expect(v1.version == 1 && !v1.hasAudioMatchSteps)
        let v1Object = try Self.jsonObject(encoder.encode(v1))
        #expect(v1Object["version"] as? Int == 1)
        #expect(v1Object["audioMatch"] == nil)
        #expect(Set(v1Object.keys) == ["id", "version", "name", "steps"])

        // Version 2 (unify step)
        let v2 = AutomationWorkflow(name: "V2", unify: [AutomationUnifyStep(title: "Noir", change: .style(.noir))])
        try v2.validate()
        #expect(v2.version == 2 && !v2.hasAudioMatchSteps)
        let v2Object = try Self.jsonObject(encoder.encode(v2))
        #expect(v2Object["version"] as? Int == 2)
        #expect(v2Object["audioMatch"] == nil)

        // Version 9 (shot-grade step)
        var beforeShot = Grade()
        let rawSplitID = beforeShot.splitTimeline(at: 2.0, sourceDuration: 8.0)
        let splitID = try #require(rawSplitID)
        var afterShot = beforeShot
        let shotDelta = try ShotPictureDelta(offsets: [.exposure: 0.5])
        try afterShot.shotGrades.setPictureDelta(shotDelta, for: splitID)
        let v9Step = try #require(try AutomationStep.capture(before: beforeShot, after: afterShot, title: "Shot Exposure"))
        let v9 = AutomationWorkflow(name: "V9", steps: [v9Step])
        try v9.validate()
        #expect(v9.version == 9 && !v9.hasAudioMatchSteps)
        let v9Object = try Self.jsonObject(encoder.encode(v9))
        #expect(v9Object["version"] as? Int == 9)
        #expect(v9Object["audioMatch"] == nil)
    }

    @Test func rejectsMislabelledVersionsAndFutureVersions() throws {
        let clip = URL(fileURLWithPath: "/nonexistent-version/a.mov")
        let transaction = try Self.makeTransaction(scope: [clip], profiles: [clip: Self.speechProfile()])
        let step = try AutomationAudioMatchStep.capture(from: transaction)
        let workflow = AutomationWorkflow(name: "Match", audioMatch: [step])
        var root = try Self.jsonObject(JSONEncoder().encode(workflow))

        for declared in [1, 2, 5, 6, 9] {
            root["version"] = declared
            let data = try JSONSerialization.data(withJSONObject: root)
            let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
            #expect(throws: LuttyError.self) { try decoded.validate() }
            do {
                try decoded.validate()
            } catch {
                #expect(error.localizedDescription.contains("version 10"))
            }
        }

        root["version"] = AutomationWorkflow.currentVersion + 1
        let futureData = try JSONSerialization.data(withJSONObject: root)
        let future = try JSONDecoder().decode(AutomationWorkflow.self, from: futureData)
        #expect(throws: LuttyError.self) { try future.validate() }
        do {
            try future.validate()
        } catch {
            #expect(error.localizedDescription.contains("newer version"))
        }
    }

    @Test func enforcesStepLimitAndDistinctIdentifiers() throws {
        let clip = URL(fileURLWithPath: "/nonexistent-limits/a.mov")
        let transaction = try Self.makeTransaction(scope: [clip], profiles: [clip: Self.speechProfile()])
        let sharedID = UUID()
        let matchStep = try AutomationAudioMatchStep.capture(from: transaction, id: sharedID)

        var exposed = Grade()
        exposed.picture.exposure = 0.5
        let collidingGrade = try #require(try AutomationStep.capture(id: sharedID, before: Grade(), after: exposed, title: "Expose"))
        let dupWithGrade = AutomationWorkflow(name: "Dup Grade", steps: [collidingGrade], audioMatch: [matchStep])
        #expect(throws: LuttyError.self) { try dupWithGrade.validate() }

        let collidingUnify = AutomationUnifyStep(id: sharedID, title: "Noir", change: .style(.noir))
        let dupWithUnify = AutomationWorkflow(name: "Dup Unify", unify: [collidingUnify], audioMatch: [matchStep])
        #expect(throws: LuttyError.self) { try dupWithUnify.validate() }

        let dupMatch = AutomationWorkflow(name: "Dup Match", audioMatch: [matchStep, matchStep])
        #expect(throws: LuttyError.self) { try dupMatch.validate() }

        let manyMatchSteps = (0...AutomationWorkflow.stepLimit).map { index in
            AutomationAudioMatchStep(
                id: UUID(),
                title: "Step \(index)",
                mode: matchStep.mode,
                entries: matchStep.entries
            )
        }
        let tooMany = AutomationWorkflow(name: "Too Many", audioMatch: manyMatchSteps)
        #expect(throws: LuttyError.self) { try tooMany.validate() }
    }

    @Test func validatesStepInvariantsAndCaptureIntegrity() throws {
        let keyA = AutomationAudioMatchStep.TargetKey(sourcePath: "/a/clip-a.mov", relativePath: "clip-a.mov", fileName: "clip-a.mov")
        let keyB = AutomationAudioMatchStep.TargetKey(sourcePath: "/a/clip-b.mov", relativePath: "clip-b.mov", fileName: "clip-b.mov")
        var matchedAfter = AudioEdits()
        matchedAfter.gainDB = 2.0
        let validEntry = AutomationAudioMatchStep.Entry(
            target: keyA,
            clipClass: .speech,
            disposition: .matched,
            isReference: false,
            before: AudioEdits(),
            after: matchedAfter
        )

        // Blank title and empty entries fail.
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(title: "   ", mode: .tone, entries: [validEntry]).validate()
        }
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(title: "Empty", mode: .tone, entries: []).validate()
        }

        // Relative sourcePath or duplicate sourcePath fail.
        let badPathEntry = AutomationAudioMatchStep.Entry(
            target: .init(sourcePath: "relative/clip.mov", relativePath: "clip.mov", fileName: "clip.mov"),
            clipClass: .speech,
            disposition: .matched,
            isReference: false,
            before: AudioEdits(),
            after: matchedAfter
        )
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(mode: .tone, entries: [badPathEntry]).validate()
        }
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(mode: .tone, entries: [validEntry, validEntry]).validate()
        }

        // Multiple references fail.
        let refA = AutomationAudioMatchStep.Entry(
            target: keyA,
            clipClass: .speech,
            disposition: .referenceUnchanged,
            isReference: true,
            before: AudioEdits(),
            after: AudioEdits()
        )
        let refB = AutomationAudioMatchStep.Entry(
            target: keyB,
            clipClass: .speech,
            disposition: .referenceUnchanged,
            isReference: true,
            before: AudioEdits(),
            after: AudioEdits()
        )
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(mode: .tone, entries: [refA, refB]).validate()
        }

        // Off mode requires skippedOff and before == after.
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(mode: .off, entries: [validEntry]).validate()
        }

        // Silent clip requires skippedSilent, !isReference, before == after.
        let badSilent = AutomationAudioMatchStep.Entry(
            target: keyA,
            clipClass: .silent,
            disposition: .matched,
            isReference: false,
            before: AudioEdits(),
            after: AudioEdits()
        )
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(mode: .tone, entries: [badSilent]).validate()
        }

        // referenceUnchanged requires isReference == true and before == after.
        let badRefUnchanged = AutomationAudioMatchStep.Entry(
            target: keyA,
            clipClass: .speech,
            disposition: .referenceUnchanged,
            isReference: false,
            before: AudioEdits(),
            after: AudioEdits()
        )
        #expect(throws: LuttyError.self) {
            try AutomationAudioMatchStep(mode: .tone, entries: [badRefUnchanged]).validate()
        }

        // Invalid transaction is rejected by capture(from:).
        let brokenTransaction = BatchAudioMatch.Transaction(
            orderedScope: [],
            options: BatchAudioMatch.Options(),
            resolvedReferenceClip: nil,
            resolvedReferenceIndex: nil,
            scopeSnapshotToken: nil,
            entries: []
        )
        #expect(throws: BatchAudioMatch.Failure.self) {
            _ = try AutomationAudioMatchStep.capture(from: brokenTransaction)
        }
    }

    // MARK: - 3-Tier Deterministic Target Mapping

    @Test func tier1ExactPathWinsEvenWithDuplicateBasenameElsewhere() throws {
        let recA = URL(fileURLWithPath: "/nonexistent-tier1/dirA/clip.mov")
        let recB = URL(fileURLWithPath: "/nonexistent-tier1/dirB/other.mov")
        let transaction = try Self.makeTransaction(
            scope: [recA, recB],
            profiles: [recA: Self.speechProfile(loudness: -24), recB: Self.ambienceProfile(loudness: -30)]
        )
        let step = try AutomationAudioMatchStep.capture(from: transaction, missingTargetPolicy: .skipMissing)

        let extraSameName = URL(fileURLWithPath: "/nonexistent-tier1/dirC/clip.mov")
        let targets = [recA, extraSameName, recB]
        let edits: [URL: AudioEdits] = [
            recA: AudioEdits(),
            extraSameName: AudioEdits(),
            recB: AudioEdits(),
        ]

        let outcome = try step.replay(onto: edits, orderedTargets: targets)
        #expect(outcome.matchedTargets == [recA, recB])
        #expect(outcome.unmatchedTargets == [extraSameName])
        #expect(outcome.skippedMissingEntries.isEmpty)
        #expect(outcome.updatedAudioEdits[recA] == step.entries[0].after)
        #expect(outcome.updatedAudioEdits[recB] == step.entries[1].after)
        #expect(outcome.updatedAudioEdits[extraSameName] == AudioEdits())
    }

    @Test func tier2UniqueRelativePathMatchesMovedParentDirectory() throws {
        // Notice both files share the same basename "clip.mov", distinguished by relative path.
        let recA = URL(fileURLWithPath: "/nonexistent-recorded/day1/clip.mov")
        let recB = URL(fileURLWithPath: "/nonexistent-recorded/day2/clip.mov")
        let transaction = try Self.makeTransaction(
            scope: [recA, recB],
            profiles: [recA: Self.speechProfile(loudness: -22), recB: Self.speechProfile(loudness: -14)]
        )
        let step = try AutomationAudioMatchStep.capture(from: transaction, missingTargetPolicy: .fail)

        let replayA = URL(fileURLWithPath: "/nonexistent-replay/day1/clip.mov")
        let replayB = URL(fileURLWithPath: "/nonexistent-replay/day2/clip.mov")
        let outcome = try step.replay(
            onto: [replayA: AudioEdits(), replayB: AudioEdits()],
            orderedTargets: [replayA, replayB]
        )
        #expect(outcome.matchedTargets == [replayA, replayB])
        #expect(outcome.unmatchedTargets.isEmpty)
        #expect(outcome.skippedMissingEntries.isEmpty)
        #expect(outcome.updatedAudioEdits[replayA] == step.entries[0].after)
        #expect(outcome.updatedAudioEdits[replayB] == step.entries[1].after)
        #expect(outcome.updatedAudioEdits[replayA] != outcome.updatedAudioEdits[replayB])
    }

    @Test func tier3UniqueBasenameMatchesReorganizedDirectories() throws {
        let recA = URL(fileURLWithPath: "/nonexistent-recorded/shootA/alpha.mov")
        let recB = URL(fileURLWithPath: "/nonexistent-recorded/shootB/beta.mov")
        let transaction = try Self.makeTransaction(
            scope: [recA, recB],
            profiles: [recA: Self.speechProfile(loudness: -24), recB: Self.ambienceProfile(loudness: -28)]
        )
        let step = try AutomationAudioMatchStep.capture(from: transaction, missingTargetPolicy: .fail)

        let replayA = URL(fileURLWithPath: "/nonexistent-replay/flat/alpha.mov")
        let replayB = URL(fileURLWithPath: "/nonexistent-replay/nested/deep/beta.mov")
        let outcome = try step.replay(
            onto: [replayA: AudioEdits(), replayB: AudioEdits()],
            orderedTargets: [replayA, replayB]
        )
        #expect(outcome.matchedTargets == [replayA, replayB])
        #expect(outcome.unmatchedTargets.isEmpty)
        #expect(outcome.skippedMissingEntries.isEmpty)
        #expect(outcome.updatedAudioEdits[replayA] == step.entries[0].after)
        #expect(outcome.updatedAudioEdits[replayB] == step.entries[1].after)
    }

    // MARK: - Ambiguity / Collision Refusal

    @Test func refusesDuplicateBasenameCollisionEvenWithSkipMissing() throws {
        // Duplicate basename in recorded entries, reorganized so Tier 1 and Tier 2 cannot resolve.
        let recA = URL(fileURLWithPath: "/nonexistent-recorded/camA/take.mov")
        let recB = URL(fileURLWithPath: "/nonexistent-recorded/camB/take.mov")
        let transaction = try Self.makeTransaction(
            scope: [recA, recB],
            profiles: [recA: Self.speechProfile(loudness: -22), recB: Self.speechProfile(loudness: -18)]
        )
        let step = try AutomationAudioMatchStep.capture(from: transaction, missingTargetPolicy: .skipMissing)

        let replayOnly = URL(fileURLWithPath: "/nonexistent-replay/other/take.mov")
        #expect(throws: LuttyError.self) {
            _ = try step.replay(onto: [replayOnly: AudioEdits()], orderedTargets: [replayOnly])
        }
        do {
            _ = try step.replay(onto: [replayOnly: AudioEdits()], orderedTargets: [replayOnly])
        } catch {
            #expect(error.localizedDescription.contains("take.mov"))
        }

        // Duplicate basename in replay targets also fails closed even under .skipMissing.
        let recSingle = URL(fileURLWithPath: "/nonexistent-recorded/only/take.mov")
        let singleTx = try Self.makeTransaction(scope: [recSingle], profiles: [recSingle: Self.speechProfile(loudness: -22)])
        let singleStep = try AutomationAudioMatchStep.capture(from: singleTx, missingTargetPolicy: .skipMissing)

        let dupTarget1 = URL(fileURLWithPath: "/nonexistent-replay/a/take.mov")
        let dupTarget2 = URL(fileURLWithPath: "/nonexistent-replay/b/take.mov")
        #expect(throws: LuttyError.self) {
            _ = try singleStep.replay(
                onto: [dupTarget1: AudioEdits(), dupTarget2: AudioEdits()],
                orderedTargets: [dupTarget1, dupTarget2]
            )
        }
        do {
            _ = try singleStep.replay(
                onto: [dupTarget1: AudioEdits(), dupTarget2: AudioEdits()],
                orderedTargets: [dupTarget1, dupTarget2]
            )
        } catch {
            #expect(error.localizedDescription.contains("take.mov"))
        }
    }

    @Test func refusesDuplicateRelativePathCollision() throws {
        var afterA = AudioEdits()
        afterA.gainDB = 2.0
        var afterB = AudioEdits()
        afterB.gainDB = -2.0

        // Two entries with distinct sourcePath but colliding relativePath.
        let step = AutomationAudioMatchStep(
            mode: .levels,
            missingTargetPolicy: .skipMissing,
            entries: [
                .init(
                    target: .init(sourcePath: "/vol1/day1/scene.mov", relativePath: "day1/scene.mov", fileName: "scene.mov"),
                    clipClass: .speech,
                    disposition: .matched,
                    isReference: false,
                    before: AudioEdits(),
                    after: afterA
                ),
                .init(
                    target: .init(sourcePath: "/vol2/day1/scene.mov", relativePath: "day1/scene.mov", fileName: "scene.mov"),
                    clipClass: .speech,
                    disposition: .matched,
                    isReference: false,
                    before: AudioEdits(),
                    after: afterB
                ),
            ]
        )
        try step.validate()

        let replayA = URL(fileURLWithPath: "/replay/day1/scene.mov")
        let replayB = URL(fileURLWithPath: "/replay/day2/other.mov")
        #expect(throws: LuttyError.self) {
            _ = try step.replay(
                onto: [replayA: AudioEdits(), replayB: AudioEdits()],
                orderedTargets: [replayA, replayB]
            )
        }
        do {
            _ = try step.replay(
                onto: [replayA: AudioEdits(), replayB: AudioEdits()],
                orderedTargets: [replayA, replayB]
            )
        } catch {
            #expect(error.localizedDescription.contains("day1/scene.mov"))
        }
    }

    // MARK: - Policy Enforcement (.fail vs .skipMissing)

    @Test func failPolicyRefusesMissingAndExtraTargetsWhileSkipMissingContinues() throws {
        let recA = URL(fileURLWithPath: "/nonexistent-policy/a.mov")
        let recB = URL(fileURLWithPath: "/nonexistent-policy/b.mov")
        let extra = URL(fileURLWithPath: "/nonexistent-policy/extra.mov")
        let unrelated = URL(fileURLWithPath: "/nonexistent-policy/unrelated.mov")

        let transaction = try Self.makeTransaction(
            scope: [recA, recB],
            profiles: [recA: Self.speechProfile(loudness: -22), recB: Self.ambienceProfile(loudness: -30)]
        )
        let failStep = try AutomationAudioMatchStep.capture(from: transaction, missingTargetPolicy: .fail)

        // Missing recorded clip fails atomically.
        #expect(throws: LuttyError.self) {
            _ = try failStep.replay(onto: [recA: AudioEdits()], orderedTargets: [recA])
        }

        // Extra unmatched replay clip fails atomically.
        #expect(throws: LuttyError.self) {
            _ = try failStep.replay(
                onto: [recA: AudioEdits(), recB: AudioEdits(), extra: AudioEdits()],
                orderedTargets: [recA, recB, extra]
            )
        }

        // .skipMissing skips missing recorded clips and leaves unmatched & unrelated clips untouched.
        var skipStep = failStep
        skipStep.missingTargetPolicy = .skipMissing
        var extraInitial = AudioEdits()
        extraInitial.gainDB = 3.5
        var unrelatedInitial = AudioEdits()
        unrelatedInitial.muted = true

        let outcome = try skipStep.replay(
            onto: [recA: AudioEdits(), extra: extraInitial, unrelated: unrelatedInitial],
            orderedTargets: [recA, extra]
        )
        #expect(outcome.matchedTargets == [recA])
        #expect(outcome.changedTargets == [recA])
        #expect(outcome.skippedMissingEntries.map(\.target.fileName) == ["b.mov"])
        #expect(outcome.unmatchedTargets == [extra])
        #expect(outcome.updatedAudioEdits[recA] == skipStep.entries[0].after)
        #expect(outcome.updatedAudioEdits[extra] == extraInitial)
        #expect(outcome.updatedAudioEdits[unrelated] == unrelatedInitial)
    }

    // MARK: - Stored-Value Replay, Unrelated Field Preservation & Idempotency

    @Test func storedValueReplayPreservesUnrelatedFieldsAndIsStrictlyIdempotent() throws {
        // Nonexistent local file URLs prove zero disk/PCM reads and zero profiling.
        let refClip = URL(fileURLWithPath: "/nonexistent-replay/ref.mov")
        let speechClip = URL(fileURLWithPath: "/nonexistent-replay/speech.mov")
        let silentClip = URL(fileURLWithPath: "/nonexistent-replay/silent.mov")

        let options = BatchAudioMatch.Options(
            mode: .tone,
            reference: .clip(refClip),
            keepReferenceUnchanged: true
        )
        let transaction = try Self.makeTransaction(
            scope: [refClip, speechClip, silentClip],
            profiles: [
                refClip: Self.speechProfile(
                    loudness: -16.0,
                    noiseFloor: -54.0,
                    rumbleRatio: 0.45,
                    bands: AudioMatchBandValues(bass: -20, lowMid: -20, mid: -20, highMid: -20, treble: -20)
                ),
                speechClip: Self.speechProfile(
                    loudness: -24.0,
                    noiseFloor: -44.0,
                    rumbleRatio: 0.55,
                    bands: AudioMatchBandValues(bass: -14, lowMid: -20, mid: -24, highMid: -20, treble: -22)
                ),
                silentClip: Self.silentProfile(),
            ],
            options: options
        )
        let step = try AutomationAudioMatchStep.capture(from: transaction)
        #expect(step.entries[0].disposition == .referenceUnchanged)
        #expect(step.entries[1].disposition == .matched)
        #expect(step.entries[2].disposition == .skippedSilent)

        var refInitial = AudioEdits()
        refInitial.normalizeLoudness = true
        refInitial.gainDB = 1.5
        refInitial.voiceMode = .isolate

        var speechInitial = AudioEdits()
        speechInitial.normalizeLoudness = true
        speechInitial.loudnessTarget = .broadcast
        speechInitial.muted = true
        speechInitial.leftMuted = true
        speechInitial.voiceMode = .reduce
        speechInitial.gainDB = 4.0

        var silentInitial = AudioEdits()
        silentInitial.normalizeLoudness = true
        silentInitial.gainDB = -3.0

        let workflow = AutomationWorkflow(name: "Stored Replay", audioMatch: [step])
        let first = try workflow.applyingAudioMatch(
            to: [refClip: refInitial, speechClip: speechInitial, silentClip: silentInitial],
            orderedTargets: [refClip, speechClip, silentClip]
        )

        // Reference unchanged and silent clips are completely untouched.
        #expect(first.updatedAudioEdits[refClip] == refInitial)
        #expect(first.updatedAudioEdits[silentClip] == silentInitial)

        // Matched speech clip receives exact saved adjustments while preserving unrelated fields.
        let replayedSpeech = try #require(first.updatedAudioEdits[speechClip])
        let savedSpeechAfter = step.entries[1].after
        #expect(replayedSpeech.normalizeLoudness == false)
        #expect(replayedSpeech.gainDB == savedSpeechAfter.gainDB)
        #expect(replayedSpeech.highPassHz == savedSpeechAfter.highPassHz)
        #expect(replayedSpeech.noiseReduction == savedSpeechAfter.noiseReduction)
        #expect(replayedSpeech.bassDB == savedSpeechAfter.bassDB)
        #expect(replayedSpeech.midDB == savedSpeechAfter.midDB)
        #expect(replayedSpeech.voiceMode == .reduce)
        #expect(replayedSpeech.muted == true)
        #expect(replayedSpeech.leftMuted == true)
        #expect(replayedSpeech.loudnessTarget == .broadcast)
        #expect(first.changedTargets == [speechClip])

        // Replaying a second time is strictly idempotent (EQ deltas are NOT added twice).
        let second = try workflow.applyingAudioMatch(
            to: first.updatedAudioEdits,
            orderedTargets: [refClip, speechClip, silentClip]
        )
        #expect(second.updatedAudioEdits == first.updatedAudioEdits)
        #expect(second.changedTargets.isEmpty)

        // Off-mode step leaves all clips untouched.
        let offTx = try Self.makeTransaction(
            scope: [speechClip],
            profiles: [speechClip: Self.speechProfile()],
            options: BatchAudioMatch.Options(mode: .off)
        )
        let offStep = try AutomationAudioMatchStep.capture(from: offTx)
        #expect(offStep.entries[0].disposition == .skippedOff)
        let offOutcome = try offStep.replay(onto: [speechClip: speechInitial], orderedTargets: [speechClip])
        #expect(offOutcome.updatedAudioEdits[speechClip] == speechInitial)
        #expect(offOutcome.changedTargets.isEmpty)
    }

    @Test func workflowApplyingMultipleAudioMatchStepsThreadsUpdates() throws {
        let clipA = URL(fileURLWithPath: "/nonexistent-multi/a.mov")
        let clipB = URL(fileURLWithPath: "/nonexistent-multi/b.mov")

        let tx1 = try Self.makeTransaction(
            scope: [clipA],
            profiles: [clipA: Self.speechProfile(loudness: -22)]
        )
        let tx2 = try Self.makeTransaction(
            scope: [clipB],
            profiles: [clipB: Self.ambienceProfile(loudness: -30)]
        )
        let step1 = try AutomationAudioMatchStep.capture(from: tx1, title: "Match A", missingTargetPolicy: .skipMissing)
        let step2 = try AutomationAudioMatchStep.capture(from: tx2, title: "Match B", missingTargetPolicy: .skipMissing)
        let workflow = AutomationWorkflow(name: "Two Step Match", audioMatch: [step1, step2])

        let outcome = try workflow.applyingAudioMatch(
            to: [clipA: AudioEdits(), clipB: AudioEdits()],
            orderedTargets: [clipA, clipB]
        )
        #expect(outcome.matchedTargets == [clipA, clipB])
        #expect(outcome.changedTargets == [clipA, clipB])
        #expect(outcome.unmatchedTargets.isEmpty)
        #expect(outcome.updatedAudioEdits[clipA] == step1.entries[0].after)
        #expect(outcome.updatedAudioEdits[clipB] == step2.entries[0].after)
    }
}
