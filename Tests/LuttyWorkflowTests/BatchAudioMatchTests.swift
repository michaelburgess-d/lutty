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

    // MARK: - Changes since measuring

    /// The reference clip counts as much as the others, even when the match leaves it alone.
    @Test(arguments: [false, true]) func aClipChangedSinceItWasMeasuredStopsTheWholeMatch(keepsReference: Bool) throws {
        let fileA = try Self.makeTempFile(named: "a.mov", contents: "initial-a")
        let fileB = try Self.makeTempFile(named: "b.mov", contents: "initial-b")
        defer {
            try? FileManager.default.removeItem(at: fileA.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: fileB.deletingLastPathComponent())
        }
        typealias Identity = BatchAudioMatch.ClipIdentity
        var timeline = TimelineEdits()
        timeline.rippleDelete = true
        let fingerprintA = try #require(UnifyFileFingerprint.resolved(fileA))
        let fingerprintB = try #require(UnifyFileFingerprint.resolved(fileB))
        let identityA = Identity(sourceRevision: fingerprintA, timeline: timeline, snapshotToken: "track:2")
        let identityB = Identity(sourceRevision: fingerprintB, timeline: timeline, snapshotToken: "track:2")
        var ownB = AudioEdits()
        ownB.normalizeLoudness = true
        ownB.gainDB = 3
        let edits: [URL: AudioEdits] = [fileA: AudioEdits(), fileB: ownB, Self.unrelatedClip: Self.richPreExistingEdits()]
        func current(scope: [URL]? = nil, edits current: [URL: AudioEdits]? = nil, a: Identity? = nil, b: Identity? = nil,
                     token: String = "scope-1") -> BatchAudioMatch.CurrentState {
            BatchAudioMatch.CurrentState(orderedScope: scope ?? [fileA, fileB], audioEdits: current ?? edits,
                                         identities: [fileA: a ?? identityA, fileB: b ?? identityB], scopeSnapshotToken: token)
        }
        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: [fileA, fileB], audioEdits: edits,
            profiles: [fileA: Self.speechProfile(loudness: -22), fileB: Self.speechProfile(loudness: -14)],
            identities: [fileA: identityA, fileB: identityB], scopeSnapshotToken: "scope-1")
        let options = keepsReference
            ? BatchAudioMatch.Options(mode: .tone, reference: .clip(fileB), keepReferenceUnchanged: true)
            : BatchAudioMatch.Options(mode: .levels)
        let outcome = BatchAudioMatch.preview(captured, options: options)
        let preview = try #require(outcome.value)
        #expect(outcome.stage == .previewReady)
        func failure(_ state: BatchAudioMatch.CurrentState) -> BatchAudioMatch.Failure? {
            BatchAudioMatch.prepareTransaction(from: preview, current: state).failure
        }

        // How the timeline deletes is a preference, so changing it does no harm.
        var keepsGaps = timeline
        keepsGaps.rippleDelete = false
        let ready = BatchAudioMatch.prepareTransaction(
            from: preview, current: current(a: Identity(sourceRevision: fingerprintA, timeline: keepsGaps, snapshotToken: "track:2")))
        let transaction = try #require(ready.value)
        #expect(ready.stage == .transactionReady)

        // The clips themselves: another order or another state of the library.
        #expect(failure(current(scope: [fileB, fileA])) == .scopeChanged)
        #expect(BatchAudioMatch.prepareTransaction(from: captured, current: current(scope: [fileB, fileA]), options: options)
            .failure == .scopeChanged)
        #expect(failure(current(token: "scope-2")) == .staleScopeSnapshot)

        // One clip: cut, using another audio track, or replaced on disk.
        var cut = timeline
        let shot = cut.split(at: 2, sourceDuration: 10)
        #expect(shot != nil)
        #expect(failure(current(b: Identity(sourceRevision: fingerprintB, timeline: cut, snapshotToken: "track:2"))) == .staleTimeline(fileB))
        #expect(failure(current(b: Identity(sourceRevision: fingerprintB, timeline: timeline, snapshotToken: "track:3")))
            == .staleSourceIdentity(fileB))
        for (file, fingerprint) in [(fileA, fingerprintA), (fileB, fingerprintB)] {
            try Data("other contents of another size".utf8).write(to: file)
            let replaced = Identity(sourceRevision: try #require(UnifyFileFingerprint.resolved(file)), timeline: timeline,
                                    snapshotToken: "track:2")
            #expect(replaced.sourceRevision != fingerprint)
            #expect(failure(file == fileA ? current(a: replaced) : current(b: replaced)) == .staleSourceIdentity(file))
        }

        // Its sound edited, at every later step too.
        var drifted = edits
        drifted[fileB]?.gainDB = 1.25
        #expect(failure(current(edits: drifted)) == .staleAudioEdits(fileB))
        #expect(transaction.apply(to: drifted).failure == .staleAudioEdits(fileB))
        var applied = try #require(transaction.apply(to: edits).value)
        applied[fileB]?.gainDB = 1.25
        #expect(transaction.undo(in: applied).failure == .staleAudioEdits(fileB))
        func grades(_ audio: AudioEdits, _ timelineB: TimelineEdits) -> [URL: Grade] {
            var (a, b) = (Grade(), Grade())
            a.timeline = timeline
            b.audio = audio
            b.timeline = timelineB
            return [fileA: a, fileB: b]
        }
        #expect(transaction.prepareGradeCommit(for: grades(ownB, cut)).failure == .staleTimeline(fileB))
        let driftedB = try #require(drifted[fileB])
        #expect(transaction.prepareGradeCommit(for: grades(driftedB, timeline)).failure == .staleAudioEdits(fileB))
    }

    // MARK: - Applying, undoing and replaying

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
        // Both are clean, so the set needs no shared rumble filter or noise reduction.
        let profiles: [URL: AudioMatchProfile] = [
            Self.clipA: Self.speechProfile(
                loudness: -20.0,
                noiseFloor: -62.0,
                rumbleRatio: 0.05,
                bands: AudioMatchBandValues(bass: -16, lowMid: -20, mid: -22, highMid: -24, treble: -26)
            ),
            Self.clipB: Self.speechProfile(
                loudness: -16.0,
                noiseFloor: -60.0,
                rumbleRatio: 0.02,
                bands: AudioMatchBandValues(bass: -20, lowMid: -20, mid: -20, highMid: -20, treble: -20)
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

        // Replaying writes the matched values again without adding to them, and keeps other edits made since.
        // That goes for the reference too, whose match is no change at all.
        #expect(decodedTx.entry(for: Self.clipA)?.adjustment.eqDeltasDB.isNeutral == false)
        #expect(decodedTx.entry(for: Self.clipB)?.adjustment.isNeutral == true)
        #expect(decodedTx.replay(onto: audioMap).value == applied)
        #expect(decodedTx.replay(onto: applied).value == applied)
        var later = applied
        var expected = applied
        for clip in [Self.clipA, Self.clipB] {
            later[clip]?.normalizeLoudness = true
            later[clip]?.gainDB = 3.5
            later[clip]?.voiceMode = .reduce
            later[clip]?.muted = true
            later[clip]?.loudnessTarget = .social
            expected[clip]?.voiceMode = .reduce
            expected[clip]?.muted = true
            expected[clip]?.loudnessTarget = .social
        }
        #expect(applied[Self.clipA]?.normalizeLoudness == false && applied[Self.clipB]?.normalizeLoudness == false)
        #expect(decodedTx.replay(onto: later).value == expected)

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
}
