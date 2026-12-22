import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct BatchAudioMatchTests {
    // MARK: - Fixtures

    private static let clipA = URL(fileURLWithPath: "/tmp/lutty-batch-match/clip-a.mov").standardizedFileURL
    private static let clipB = URL(fileURLWithPath: "/tmp/lutty-batch-match/clip-b.mov").standardizedFileURL
    private static let clipC = URL(fileURLWithPath: "/tmp/lutty-batch-match/clip-c.mov").standardizedFileURL
    private static let unrelatedClip = URL(fileURLWithPath: "/tmp/lutty-batch-match/unrelated.mov").standardizedFileURL

    private static func speechProfile(
        loudness: Double = -16.0,
        noiseFloor: Double = -56.0,
        rumbleRatio: Double = 0.05,
        bands: AudioMatchBandValues = AudioMatchBandValues(bass: -20, lowMid: -20, mid: -20, highMid: -20, treble: -20)
    ) -> AudioMatchProfile {
        AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .speech,
            integratedLUFS: loudness,
            speechLUFS: loudness,
            noiseFloorLUFS: noiseFloor,
            speechFraction: 0.60,
            rumbleRatio: rumbleRatio,
            bandLevelsDB: bands,
            truePeakDBTP: -6.0
        )
    }

    private static func ambienceProfile(
        loudness: Double = -28.0,
        noiseFloor: Double = -48.0,
        rumbleRatio: Double = 0.08,
        bands: AudioMatchBandValues = AudioMatchBandValues(bass: -22, lowMid: -20, mid: -19, highMid: -20, treble: -21)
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
            truePeakDBTP: -10.0
        )
    }

    private static func richPreExistingEdits() -> AudioEdits {
        var edits = AudioEdits()
        edits.normalizeLoudness = true
        edits.loudnessTarget = .broadcast
        edits.gainDB = 5.0
        edits.highPassHz = 90.0
        edits.noiseReduction = 0.25
        edits.voiceMode = .isolate
        edits.leftMuted = true
        edits.setEQGain(1.5, for: .bass, channel: .both)
        edits.setEQGain(-2.0, for: .lowMid, channel: .both)
        edits.setEQGain(3.0, for: .bass, channel: .left)
        edits.setEQGain(-1.0, for: .treble, channel: .right)
        return edits
    }

    private static func tokenIdentity(
        _ token: String,
        timeline: TimelineEdits = TimelineEdits()
    ) -> BatchAudioMatch.ClipIdentity {
        BatchAudioMatch.ClipIdentity(timeline: timeline, snapshotToken: token)
    }

    private static func makeTempFile(named name: String, contents: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-batch-audio-match-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name).standardizedFileURL
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: - Scope, Dependency Validation & Staleness

    @Test func stalenessChecksFailClosedWithNoPartialCommits() throws {
        let fileA = try Self.makeTempFile(named: "a.mov", contents: "initial-a")
        let fileB = try Self.makeTempFile(named: "b.mov", contents: "initial-b")
        defer {
            try? FileManager.default.removeItem(at: fileA.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: fileB.deletingLastPathComponent())
        }

        let fpA = try #require(UnifyFileFingerprint.resolved(fileA))
        let fpB = try #require(UnifyFileFingerprint.resolved(fileB))

        var initialTimeline = TimelineEdits()
        initialTimeline.rippleDelete = true
        let idA = BatchAudioMatch.ClipIdentity(sourceRevision: fpA, timeline: initialTimeline)
        let idB = BatchAudioMatch.ClipIdentity(sourceRevision: fpB, timeline: initialTimeline)

        let unrelatedEdits = Self.richPreExistingEdits()
        let baseEdits: [URL: AudioEdits] = [
            fileA: AudioEdits(),
            fileB: AudioEdits(),
            Self.unrelatedClip: unrelatedEdits,
        ]
        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: [fileA, fileB],
            audioEdits: baseEdits,
            profiles: [
                fileA: Self.speechProfile(loudness: -22.0),
                fileB: Self.speechProfile(loudness: -14.0),
            ],
            identities: [fileA: idA, fileB: idB],
            scopeSnapshotToken: "snap-1"
        )

        let previewOutcome = BatchAudioMatch.preview(captured, options: BatchAudioMatch.Options(mode: .levels))
        let preview = try #require(previewOutcome.value)
        #expect(previewOutcome.stage == .previewReady)

        // Scope order change -> rejected.
        let reorderedCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileB, fileA],
            audioEdits: baseEdits,
            identities: [fileA: idA, fileB: idB],
            scopeSnapshotToken: "snap-1"
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: reorderedCurrent).failure == .scopeChanged)
        #expect(BatchAudioMatch.prepareTransaction(from: captured, current: reorderedCurrent, options: BatchAudioMatch.Options(mode: .levels)).failure == .scopeChanged)

        // Scope snapshot token change -> rejected.
        let staleSnap = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileB],
            audioEdits: baseEdits,
            identities: [fileA: idA, fileB: idB],
            scopeSnapshotToken: "snap-2"
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleSnap).failure == .staleScopeSnapshot)

        // Timeline rippleDelete-only toggle is UI preference only -> still valid.
        var rippleToggled = initialTimeline
        rippleToggled.rippleDelete = false
        let rippleCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileB],
            audioEdits: baseEdits,
            identities: [
                fileA: BatchAudioMatch.ClipIdentity(sourceRevision: fpA, timeline: rippleToggled),
                fileB: idB,
            ],
            scopeSnapshotToken: "snap-1"
        )
        let validTxOutcome = BatchAudioMatch.prepareTransaction(from: preview, current: rippleCurrent)
        let validTx = try #require(validTxOutcome.value)
        #expect(validTxOutcome.stage == .transactionReady)

        // Real timeline split -> staleTimeline.
        var splitTimeline = initialTimeline
        let splitResult = splitTimeline.split(at: 2.0, sourceDuration: 10.0)
        #expect(splitResult != nil)
        let staleTimelineCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileB],
            audioEdits: baseEdits,
            identities: [
                fileA: idA,
                fileB: BatchAudioMatch.ClipIdentity(sourceRevision: fpB, timeline: splitTimeline),
            ],
            scopeSnapshotToken: "snap-1"
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleTimelineCurrent).failure == .staleTimeline(fileB))

        // Source file revision change on disk -> staleSourceIdentity.
        try Data("mutated-source-file-content-with-new-size".utf8).write(to: fileA)
        let updatedFpA = try #require(UnifyFileFingerprint.resolved(fileA))
        #expect(updatedFpA != fpA)
        let staleFileCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileB],
            audioEdits: baseEdits,
            identities: [
                fileA: BatchAudioMatch.ClipIdentity(sourceRevision: updatedFpA, timeline: initialTimeline),
                fileB: idB,
            ],
            scopeSnapshotToken: "snap-1"
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleFileCurrent).failure == .staleSourceIdentity(fileA))

        // Second clip AudioEdits drift -> atomic rejection, zero partial commits, unrelated preserved.
        var driftedEdits = baseEdits
        driftedEdits[fileB]?.gainDB = 1.25
        let staleAudioCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileB],
            audioEdits: driftedEdits,
            identities: [fileA: idA, fileB: idB],
            scopeSnapshotToken: "snap-1"
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleAudioCurrent).failure == .staleAudioEdits(fileB))

        let failedApply = validTx.apply(to: driftedEdits)
        #expect(failedApply.failure == .staleAudioEdits(fileB))
        #expect(driftedEdits[fileA] == AudioEdits())
        #expect(driftedEdits[Self.unrelatedClip] == unrelatedEdits)
    }

    // MARK: - Codable, Single-Step History Undo/Redo & Idempotent Replay

    @Test func codableRoundTripAndSingleStepHistoryCommitUndoRedoPreservePreExistingEdits() throws {
        let preA = Self.richPreExistingEdits()
        var preB = AudioEdits()
        preB.gainDB = -2.0
        preB.normalizeLoudness = true
        preB.loudnessTarget = .social
        let preC = Self.richPreExistingEdits()

        let unrelatedAudio = Self.richPreExistingEdits()
        let audioMap: [URL: AudioEdits] = [
            Self.clipA: preA,
            Self.clipB: preB,
            Self.clipC: preC,
            Self.unrelatedClip: unrelatedAudio,
        ]
        let profiles: [URL: AudioMatchProfile] = [
            Self.clipA: Self.speechProfile(
                loudness: -22.0,
                noiseFloor: -54.0,
                rumbleRatio: 0.50,
                bands: AudioMatchBandValues(bass: -16, lowMid: -20, mid: -22, highMid: -24, treble: -26)
            ),
            Self.clipB: Self.speechProfile(
                loudness: -16.0,
                noiseFloor: -58.0,
                rumbleRatio: 0.05,
                bands: AudioMatchBandValues(bass: -22, lowMid: -20, mid: -19, highMid: -19, treble: -20)
            ),
            Self.clipC: .silent,
        ]
        let identities: [URL: BatchAudioMatch.ClipIdentity] = [
            Self.clipA: Self.tokenIdentity("a"),
            Self.clipB: Self.tokenIdentity("b"),
            Self.clipC: Self.tokenIdentity("c"),
        ]
        let scope = [Self.clipA, Self.clipB, Self.clipC]
        let options = BatchAudioMatch.Options(mode: .tone, reference: .clip(Self.clipB))

        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: scope,
            audioEdits: audioMap,
            profiles: profiles,
            identities: identities,
            scopeSnapshotToken: "lib-v7"
        )
        let current = BatchAudioMatch.CurrentState(
            orderedScope: scope,
            audioEdits: audioMap,
            identities: identities,
            scopeSnapshotToken: "lib-v7"
        )

        let preview = try #require(BatchAudioMatch.preview(captured, options: options).value)
        let tx = try #require(BatchAudioMatch.prepareTransaction(from: preview, current: current).value)

        // Codable round-trip preserves exact Preview and Transaction.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decodedPreview = try decoder.decode(BatchAudioMatch.Preview.self, from: encoder.encode(preview))
        let decodedTx = try decoder.decode(BatchAudioMatch.Transaction.self, from: encoder.encode(tx))
        #expect(decodedPreview == preview)
        #expect(decodedTx == tx)
        #expect(decodedTx.validate() == nil)

        // Apply -> Undo -> Redo on [URL: AudioEdits].
        let applied = try #require(decodedTx.apply(to: audioMap).value)
        #expect(applied[Self.clipA] == decodedTx.entry(for: Self.clipA)?.after)
        #expect(applied[Self.clipB] == decodedTx.entry(for: Self.clipB)?.after)
        #expect(applied[Self.clipC] == preC)
        #expect(applied[Self.unrelatedClip] == unrelatedAudio)

        let undone = try #require(decodedTx.undo(in: applied).value)
        #expect(undone == audioMap)

        let redone = try #require(decodedTx.redo(in: undone).value)
        #expect(redone == applied)

        // Stale undo fails closed with no partial revert.
        var mutatedAfterApply = applied
        mutatedAfterApply[Self.clipA]?.voiceMode = .reduce
        #expect(decodedTx.undo(in: mutatedAfterApply).failure == .staleAudioEdits(Self.clipA))

        // Single-step GradeCommit + EditHistory undo/redo preserving non-audio Grade fields and unrelated clips.
        func makeGrade(audio: AudioEdits, strength: Double) -> Grade {
            var grade = Grade()
            grade.audio = audio
            grade.strength = strength
            grade.rendering = .punchy
            grade.crop = .square
            return grade
        }
        var grades: [URL: Grade] = [
            Self.clipA: makeGrade(audio: preA, strength: 0.42),
            Self.clipB: makeGrade(audio: preB, strength: 0.65),
            Self.clipC: makeGrade(audio: preC, strength: 0.80),
            Self.unrelatedClip: makeGrade(audio: unrelatedAudio, strength: 0.25),
        ]

        let commit = try #require(decodedTx.prepareGradeCommit(for: grades).value)
        #expect(commit.label == BatchAudioMatch.historyLabel)
        #expect(commit.scope == .batch)
        #expect(commit.historyChanges.count == 2) // clipA and clipB changed; silent clipC skipped
        #expect(commit.changedGrades[Self.clipC] == nil)
        #expect(commit.changedGrades[Self.unrelatedClip] == nil)
        #expect(commit.updatedGrades[Self.clipA]?.strength == 0.42)
        #expect(commit.updatedGrades[Self.clipA]?.rendering == .punchy)
        #expect(commit.updatedGrades[Self.clipA]?.crop == .square)
        #expect(commit.updatedGrades[Self.unrelatedClip]?.audio == unrelatedAudio)

        grades = commit.updatedGrades
        var history = EditHistory()
        let recorded = history.record(commit.historyChanges, label: commit.label, scope: commit.scope)
        #expect(recorded)
        #expect(history.entries.count == 1)
        #expect(history.entries[0].label == "Match Audio")
        #expect(history.entries[0].scope == .batch)

        let historyUndoResult = history.perform(.undo, current: { grades[$0] }, currentMark: { _ in .unmarked })
        let historyUndo = try #require(historyUndoResult)
        for (url, grade) in historyUndo.grades { grades[url] = grade }
        #expect(grades[Self.clipA]?.audio == preA)
        #expect(grades[Self.clipB]?.audio == preB)
        #expect(grades[Self.clipC]?.audio == preC)
        #expect(grades[Self.unrelatedClip]?.audio == unrelatedAudio)
        #expect(grades[Self.clipA]?.strength == 0.42)

        let historyRedoResult = history.perform(.redo, current: { grades[$0] }, currentMark: { _ in .unmarked })
        let historyRedo = try #require(historyRedoResult)
        for (url, grade) in historyRedo.grades { grades[url] = grade }
        #expect(grades[Self.clipA]?.audio == applied[Self.clipA])
        #expect(grades[Self.clipB]?.audio == applied[Self.clipB])
        #expect(grades[Self.clipC]?.audio == preC)
    }

    @Test func replayIsExactIdempotentWithoutReAddingEQAndPreservesUnrelatedEdits() throws {
        let preA = Self.richPreExistingEdits()
        var preZero = AudioEdits()
        preZero.normalizeLoudness = false
        preZero.gainDB = 0.0
        let preSilent = Self.richPreExistingEdits()

        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: [Self.clipA, Self.clipB, Self.clipC],
            audioEdits: [Self.clipA: preA, Self.clipB: preZero, Self.clipC: preSilent],
            profiles: [
                Self.clipA: Self.speechProfile(
                    loudness: -20.0,
                    noiseFloor: -62.0,
                    rumbleRatio: 0.05,
                    bands: AudioMatchBandValues(bass: -16, lowMid: -20, mid: -22, highMid: -24, treble: -26)
                ),
                // Chosen reference clip: solves to exact 0 dB, nil HPF, 0 denoise, and zero EQ delta.
                Self.clipB: Self.speechProfile(
                    loudness: -16.0,
                    noiseFloor: -60.0,
                    rumbleRatio: 0.02,
                    bands: AudioMatchBandValues(bass: -20, lowMid: -20, mid: -20, highMid: -20, treble: -20)
                ),
                Self.clipC: .silent,
            ],
            identities: [
                Self.clipA: Self.tokenIdentity("a"),
                Self.clipB: Self.tokenIdentity("b"),
                Self.clipC: Self.tokenIdentity("c"),
            ]
        )
        let current = BatchAudioMatch.CurrentState(
            orderedScope: captured.orderedScope,
            audioEdits: captured.audioEdits,
            identities: captured.identities
        )
        let tx = try #require(BatchAudioMatch.prepareTransaction(
            from: captured,
            current: current,
            options: BatchAudioMatch.Options(mode: .tone, reference: .clip(Self.clipB))
        ).value)

        // Sanity checks: clipA received non-zero EQ deltas; clipB is an all-zero deliberate match.
        let entryA = try #require(tx.entry(for: Self.clipA))
        let entryB = try #require(tx.entry(for: Self.clipB))
        #expect(!entryA.adjustment.eqDeltasDB.isNeutral)
        #expect(entryB.disposition == .matched)
        #expect(entryB.adjustment.isNeutral)
        #expect(entryB.before == entryB.after)

        let decodedTx = try JSONDecoder().decode(BatchAudioMatch.Transaction.self, from: JSONEncoder().encode(tx))

        // Replay once and twice: must be strictly idempotent (no EQ double-addition).
        let baseMap: [URL: AudioEdits] = [
            Self.clipA: preA,
            Self.clipB: preZero,
            Self.clipC: preSilent,
            Self.unrelatedClip: preA,
        ]
        let replayOnce = try #require(decodedTx.replay(onto: baseMap).value)
        let replayTwice = try #require(decodedTx.replay(onto: replayOnce).value)
        #expect(replayOnce[Self.clipA] == entryA.after)
        #expect(replayTwice == replayOnce)

        // Replay onto clips carrying separate unrelated edits and re-enabled normalization on zero-delta clip.
        var target = baseMap
        target[Self.clipA]?.voiceMode = .reduce
        target[Self.clipA]?.muted = true
        target[Self.clipA]?.loudnessTarget = .social
        target[Self.clipB]?.normalizeLoudness = true
        target[Self.clipB]?.gainDB = 3.5
        target[Self.clipB]?.voiceMode = .isolate

        let replayed = try #require(decodedTx.replay(onto: target).value)
        // Clip A gets exact saved match parameters while preserving later unrelated edits.
        #expect(replayed[Self.clipA]?.gainDB == entryA.after.gainDB)
        #expect(replayed[Self.clipA]?.normalizeLoudness == false)
        #expect(replayed[Self.clipA]?.highPassHz == entryA.after.highPassHz)
        #expect(replayed[Self.clipA]?.bassDB == entryA.after.bassDB)
        #expect(replayed[Self.clipA]?.leftEQ == entryA.after.leftEQ)
        #expect(replayed[Self.clipA]?.voiceMode == .reduce)
        #expect(replayed[Self.clipA]?.muted == true)
        #expect(replayed[Self.clipA]?.loudnessTarget == .social)
        // Clip B (all-zero matched entry) clears normalization and lands on +0 dB while keeping voiceMode.
        #expect(replayed[Self.clipB]?.normalizeLoudness == false)
        #expect(replayed[Self.clipB]?.gainDB == 0.0)
        #expect(replayed[Self.clipB]?.voiceMode == .isolate)
        // Silent clip and unrelated clip stay untouched.
        #expect(replayed[Self.clipC] == preSilent)
        #expect(replayed[Self.unrelatedClip] == preA)
    }

    // MARK: - keepReferenceUnchanged

    @Test func keepReferenceUnchangedStillFailsClosedOnReferenceStaleness() throws {
        let fileA = try Self.makeTempFile(named: "ref-stale-a.mov", contents: "initial-a")
        let fileRef = try Self.makeTempFile(named: "ref-stale-ref.mov", contents: "initial-ref")
        defer {
            try? FileManager.default.removeItem(at: fileA.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: fileRef.deletingLastPathComponent())
        }

        let fpA = try #require(UnifyFileFingerprint.resolved(fileA))
        let fpRef = try #require(UnifyFileFingerprint.resolved(fileRef))
        let baseTimeline = TimelineEdits()
        let idA = BatchAudioMatch.ClipIdentity(sourceRevision: fpA, timeline: baseTimeline, snapshotToken: "track:2")
        let idRef = BatchAudioMatch.ClipIdentity(sourceRevision: fpRef, timeline: baseTimeline, snapshotToken: "track:2")

        var refEdits = AudioEdits()
        refEdits.normalizeLoudness = true
        refEdits.gainDB = 3.0

        let baseEdits: [URL: AudioEdits] = [fileA: AudioEdits(), fileRef: refEdits]
        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: [fileA, fileRef],
            audioEdits: baseEdits,
            profiles: [
                fileA: Self.speechProfile(loudness: -22.0),
                fileRef: Self.speechProfile(loudness: -16.0),
            ],
            identities: [fileA: idA, fileRef: idRef]
        )
        let options = BatchAudioMatch.Options(
            mode: .tone,
            reference: .clip(fileRef),
            keepReferenceUnchanged: true
        )
        let preview = try #require(BatchAudioMatch.preview(captured, options: options).value)
        let validCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileRef],
            audioEdits: baseEdits,
            identities: [fileA: idA, fileRef: idRef]
        )
        let tx = try #require(BatchAudioMatch.prepareTransaction(from: preview, current: validCurrent).value)

        // 1. Reference source file revision drift -> staleSourceIdentity(fileRef).
        try Data("mutated-reference-file-contents".utf8).write(to: fileRef)
        let updatedFpRef = try #require(UnifyFileFingerprint.resolved(fileRef))
        #expect(updatedFpRef != fpRef)
        let staleSourceCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileRef],
            audioEdits: baseEdits,
            identities: [
                fileA: idA,
                fileRef: BatchAudioMatch.ClipIdentity(sourceRevision: updatedFpRef, timeline: baseTimeline, snapshotToken: "track:2"),
            ]
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleSourceCurrent).failure == .staleSourceIdentity(fileRef))

        // 2. Reference snapshotToken drift -> staleSourceIdentity(fileRef).
        let staleTrackCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileRef],
            audioEdits: baseEdits,
            identities: [
                fileA: idA,
                fileRef: BatchAudioMatch.ClipIdentity(sourceRevision: fpRef, timeline: baseTimeline, snapshotToken: "track:3"),
            ]
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleTrackCurrent).failure == .staleSourceIdentity(fileRef))

        // 3. Reference timeline drift -> staleTimeline(fileRef).
        var splitTimeline = baseTimeline
        #expect(splitTimeline.split(at: 1.0, sourceDuration: 5.0) != nil)
        let staleTimelineCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileRef],
            audioEdits: baseEdits,
            identities: [
                fileA: idA,
                fileRef: BatchAudioMatch.ClipIdentity(sourceRevision: fpRef, timeline: splitTimeline, snapshotToken: "track:2"),
            ]
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleTimelineCurrent).failure == .staleTimeline(fileRef))

        func makeGrade(_ audio: AudioEdits, timeline: TimelineEdits = baseTimeline) -> Grade {
            var grade = Grade()
            grade.audio = audio
            grade.timeline = timeline
            return grade
        }
        let staleTimelineGrades: [URL: Grade] = [
            fileA: makeGrade(AudioEdits()),
            fileRef: makeGrade(refEdits, timeline: splitTimeline),
        ]
        #expect(tx.prepareGradeCommit(for: staleTimelineGrades).failure == .staleTimeline(fileRef))

        // 4. Reference audio edits drift -> staleAudioEdits(fileRef) in prepareTransaction, apply, undo, and prepareGradeCommit.
        var driftedEdits = baseEdits
        driftedEdits[fileRef]?.gainDB = 1.0
        let staleAudioCurrent = BatchAudioMatch.CurrentState(
            orderedScope: [fileA, fileRef],
            audioEdits: driftedEdits,
            identities: [fileA: idA, fileRef: idRef]
        )
        #expect(BatchAudioMatch.prepareTransaction(from: preview, current: staleAudioCurrent).failure == .staleAudioEdits(fileRef))
        #expect(tx.apply(to: driftedEdits).failure == .staleAudioEdits(fileRef))

        let applied = try #require(tx.apply(to: baseEdits).value)
        var mutatedApplied = applied
        mutatedApplied[fileRef]?.gainDB = 1.0
        #expect(tx.undo(in: mutatedApplied).failure == .staleAudioEdits(fileRef))

        let staleAudioGrades: [URL: Grade] = [
            fileA: makeGrade(AudioEdits()),
            fileRef: makeGrade(driftedEdits[fileRef]!),
        ]
        #expect(tx.prepareGradeCommit(for: staleAudioGrades).failure == .staleAudioEdits(fileRef))
    }
}
