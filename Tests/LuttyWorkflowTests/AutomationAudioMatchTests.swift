import Foundation
import LuttyTestSupport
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

    // MARK: - Finding the clips again

    private static func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    /// Exact paths win, then the folder structure, then the file name. Anything that could be two clips is refused.
    @Test func recordedClipsAreFoundAfterTheirFoldersMoveOrRefused() throws {
        typealias Key = AutomationAudioMatchStep.TargetKey
        for (files, root, relative) in [
            (["/recorded/shoot/clip-a.mov"], "/recorded/shoot", ["clip-a.mov"]),
            (["/a/b/sub/c.mov", "/a/b/d.mov"], "/a/b", ["sub/c.mov", "d.mov"]),
            // Folder names that start alike are still different folders.
            (["/a/day1/clip.mov", "/a/day10/clip.mov"], "/a", ["day1/clip.mov", "day10/clip.mov"]),
            (["/dir1/a.mov", "/dir2/b.mov"], "/", ["dir1/a.mov", "dir2/b.mov"]),
            (["/a/b/../b/./sub/c.mov", "/a/b/d.mov"], "/a/b", ["sub/c.mov", "d.mov"]),
            (["/solo.mov"], "/", ["solo.mov"]),
        ] {
            let common = Key.commonRoot(for: files.map(Self.url))
            #expect(common.standardizedFileURL.path == root)
            #expect(files.map { Key.relativePath(of: Self.url($0), under: common) } == relative)
        }

        /// Matches the recorded clips, then replays that on `targets`.
        func replay(_ recorded: [String], onto targets: [String], missing: AutomationAudioMatchStep.MissingTargetPolicy = .skipMissing)
            throws -> (step: AutomationAudioMatchStep, outcome: AutomationAudioMatchStep.ReplayOutcome) {
            let scope = recorded.map(Self.url)
            let profiles = Dictionary(uniqueKeysWithValues: scope.enumerated().map { index, clip in
                (clip, Self.speechProfile(loudness: -24 + 5 * Double(index)))
            })
            let step = try AutomationAudioMatchStep.capture(from: Self.makeTransaction(scope: scope, profiles: profiles),
                                                            missingTargetPolicy: missing)
            let clips = targets.map(Self.url)
            return (step, try step.replay(onto: Dictionary(uniqueKeysWithValues: clips.map { ($0, AudioEdits()) }), orderedTargets: clips))
        }
        // Targets are listed in recorded order. Any after those are other clips.
        let found: [(recorded: [String], targets: [String])] = [
            // The same path, although another clip has the same name.
            (["/recorded/a/clip.mov", "/recorded/b/other.mov"], ["/recorded/a/clip.mov", "/recorded/b/other.mov", "/recorded/c/clip.mov"]),
            // The same folders somewhere else, although both clips have the same name.
            (["/recorded/day1/clip.mov", "/recorded/day2/clip.mov"], ["/moved/day1/clip.mov", "/moved/day2/clip.mov"]),
            // Only the names are left.
            (["/recorded/a/alpha.mov", "/recorded/b/beta.mov"], ["/moved/flat/alpha.mov", "/moved/nested/deep/beta.mov"]),
        ]
        for (recorded, targets) in found {
            // `.fail` also refuses clips that were never recorded.
            let (step, outcome) = try replay(recorded, onto: targets, missing: targets.count > recorded.count ? .skipMissing : .fail)
            let clips = targets.map(Self.url)
            #expect(step.entries[0].after != step.entries[1].after)
            #expect(outcome.matchedTargets == Array(clips.prefix(2)))
            #expect(outcome.unmatchedTargets == Array(clips.dropFirst(2)))
            #expect(outcome.skippedMissingEntries.isEmpty)
            #expect(clips.map { outcome.updatedAudioEdits[$0] } == step.entries.map(\.after) + clips.dropFirst(2).map { _ in AudioEdits() })
        }

        // Two recorded clips or two targets with one name can't be told apart, even when missing clips may be skipped.
        for (recorded, targets) in [(["/recorded/a/take.mov", "/recorded/b/take.mov"], ["/moved/other/take.mov"]),
                                    (["/recorded/only/take.mov"], ["/moved/a/take.mov", "/moved/b/take.mov"])] {
            let error = #expect(throws: LuttyError.self) { _ = try replay(recorded, onto: targets) }
            #expect(error?.localizedDescription.contains("take.mov") == true)
        }
        // The same goes for two clips recorded at one place in different volumes.
        let step = AutomationAudioMatchStep(mode: .levels, missingTargetPolicy: .skipMissing, entries: ["vol1", "vol2"].map { volume in
            var after = AudioEdits()
            after.gainDB = volume == "vol1" ? 2 : -2
            return .init(target: .init(sourcePath: "/\(volume)/day1/scene.mov", relativePath: "day1/scene.mov", fileName: "scene.mov"),
                         clipClass: .speech, disposition: .matched, isReference: false, before: AudioEdits(), after: after)
        })
        try step.validate()
        let clips = ["/replay/day1/scene.mov", "/replay/day2/other.mov"].map(Self.url)
        let error = #expect(throws: LuttyError.self) {
            _ = try step.replay(onto: Dictionary(uniqueKeysWithValues: clips.map { ($0, AudioEdits()) }), orderedTargets: clips)
        }
        #expect(error?.localizedDescription.contains("day1/scene.mov") == true)
    }

    // MARK: - Replaying what was stored

    @Test func storedValueReplayPreservesUnrelatedFieldsAndIsStrictlyIdempotent() throws {
        // None of these files exist, so nothing can be read or measured again.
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
}
