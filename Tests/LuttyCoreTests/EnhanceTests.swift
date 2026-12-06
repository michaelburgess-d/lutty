import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceTests {
    private static let still = URL(fileURLWithPath: "/photo.jpg")
    private static let clip = URL(fileURLWithPath: "/clip.mov")
    private static let crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

    private static func level(_ grade: Grade) -> FrameAdvice {
        var geometry = grade.geometry
        geometry.straighten = -1.8
        let suggestion = FrameSuggestion(geometry: geometry, rectangle: crop, reason: "Levelled 1.8°", steps: [.level])
        return FrameAdvice(suggestion: suggestion, summary: suggestion.reason, sourceSize: CGSize(width: 64, height: 36))
    }

    private static let unused = Enhance.Analyzers(
        frameAdvice: { _, _, _ in
            Issue.record("Frame analysis should have been skipped")
            return FrameAdvice(suggestion: nil, summary: "")
        },
        measureLoudness: { _, _, _ in
            Issue.record("Audio analysis should have been skipped")
            return .noAudio
        }
    )

    @Test func combinesSelectedStepsInOrderAndPreservesOtherEdits() async throws {
        var grade = Grade()
        grade.crop = .custom
        grade.customCropRatio = 16.0 / 9
        grade.cropVariants = ["1:1": Self.crop]
        grade.geometry.flipHorizontal = true
        grade.picture.sharpness = 0.2
        grade.audio.bassDB = 2
        try #require(grade.timeline.split(at: 1, sourceDuration: 3) != nil)
        let timeline = grade.timeline
        let analyzers = Enhance.Analyzers(
            frameAdvice: { source, input, mode in
                #expect(source == Self.clip)
                #expect(mode == .level)
                #expect(input.crop == .custom)
                return Self.level(input)
            },
            measureLoudness: { source, input, edits in
                #expect(source == Self.clip)
                #expect(input == timeline)
                #expect(edits.resolvedLoudnessTarget == .social)
                #expect(edits.normalizeLoudness)
                #expect(edits.bassDB == 2)
                return .measured(-24)
            }
        )
        let options = Enhance.Options(steps: [.audio, .frame, .colour, .frame], automaticLoudnessTarget: .social)
        let result = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: analyzers)

        #expect(result.outcomes.map(\.step) == [.colour, .frame, .audio])
        #expect(result.outcomes.map(\.state) == [.applied, .applied, .applied])
        #expect(result.outcomes.map(\.changed) == [["autoMode"], ["geometry.straighten", "cropRectangle"],
                                                   ["audio.normalizeLoudness"]])
        #expect(result.outcomes[1].frameMode == .level)
        #expect(result.before.autoMode == .folderDefault)
        #expect(result.before.cropRectangle == nil)
        #expect(!result.before.audio.normalizeLoudness)
        #expect(result.after.autoMode == .auto)
        #expect(result.after.cropRectangle == Self.crop)
        #expect(result.after.geometry.straighten == -1.8)
        #expect(result.after.geometry.flipHorizontal)
        #expect(result.after.crop == grade.crop)
        #expect(result.after.customCropRatio == grade.customCropRatio)
        #expect(result.after.cropVariants == grade.cropVariants)
        #expect(result.after.timeline == timeline)
        #expect(result.after.picture == grade.picture)
        var expectedAudio = grade.audio
        expectedAudio.normalizeLoudness = true
        #expect(result.after.audio == expectedAudio)

        let captured = try AutomationStep.capture(before: grade, after: result.after, title: "Enhance")
        let step = try #require(captured)
        let workflow = AutomationWorkflow(name: "Enhance clip", steps: [step])
        let replayed = try workflow.prepared(availableStyles: [:]).apply(to: grade, isVideo: true)
        #expect(workflow.version == 1)
        #expect(replayed.autoMode == result.after.autoMode)
        #expect(replayed.geometry == result.after.geometry)
        #expect(replayed.cropRectangle == result.after.cropRectangle)
        #expect(replayed.audio == result.after.audio)
    }

    @Test func passesThroughNoSuggestionAndUsesExplicitTargetWithInclusiveDeadband() async throws {
        var grade = Grade()
        grade.audio.loudnessTarget = .broadcast
        let analyzers = Enhance.Analyzers(
            frameAdvice: { _, _, _ in FrameAdvice(suggestion: nil, summary: "Already level.") },
            measureLoudness: { _, _, edits in
                #expect(edits.resolvedLoudnessTarget == .broadcast)
                return .measured(-24)
            }
        )
        let options = Enhance.Options(steps: [.frame, .audio], automaticLoudnessTarget: .social)
        let result = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: analyzers)
        #expect(result.outcomes.map(\.state) == [.ok, .ok])
        #expect(result.outcomes.allSatisfy { $0.changed.isEmpty })
        #expect(result.outcomes.first?.summary == "Already level.")
        #expect(result.after.cropRectangle == nil)
        #expect(result.after.audio == grade.audio)
    }

    @Test func preservesExplicitOffAndHandCropAndHonorsDeclines() async throws {
        var grade = Grade()
        grade.autoMode = .off
        grade.cropRectangle = Self.crop
        let options = Enhance.Options(declined: [.audio])
        let result = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: Self.unused)
        #expect(result.outcomes.map(\.state) == [.off, .ok, .off])
        #expect(result.after.autoMode == .off)
        #expect(result.after.cropRectangle == Self.crop)
        #expect(!result.after.audio.normalizeLoudness)
        #expect(Enhance.status(for: grade, source: Self.clip, options: options).map(\.state) == [.off, .ok, .off])
    }

    /// Level & Frame straightens and crops, so it runs only when the user ticks it.
    @Test func framingIsOptIn() {
        #expect(EnhanceStep.defaultSteps == [.colour, .audio])
    }

    @Test func savedDeclinesDoNotOverrideManualEdits() throws {
        let legacy = Data(#"{"off":["audio","frame","future-step"]}"#.utf8)
        var record = try JSONDecoder().decode(EnhanceRecord.self, from: legacy)
        let options = Enhance.Options(steps: [.frame, .audio], declined: record.declined)
        #expect(Enhance.status(for: Grade(), source: Self.clip, options: options).map(\.state) == [.off, .off])

        var grade = Grade()
        grade.geometry.straighten = 2
        grade.audio.normalizeLoudness = true
        #expect(Enhance.status(for: grade, source: Self.clip, options: options).map(\.state) == [.ok, .ok])

        record.setDeclined([.audio, .frame, .colour], to: false)
        #expect(record.declined.isEmpty)
        let encoded = try JSONEncoder().encode(record)
        #expect(String(decoding: encoded, as: UTF8.self) == #"{"off":["future-step"]}"#)
        #expect(try JSONDecoder().decode(EnhanceRecord.self, from: Data("{}".utf8)).isEmpty)
    }

    @Test func preservesFolderAutoAndExplicitOnModes() async throws {
        let options = Enhance.Options(steps: [.colour])
        let raw = URL(fileURLWithPath: "/photo.ARW")
        let inheritedRaw = try await Enhance.run(Grade(), source: raw, options: options, analyzers: Self.unused)
        #expect(inheritedRaw.after.autoMode == .folderDefault)
        #expect(inheritedRaw.outcomes.first?.state == .ok)

        var grade = Grade()
        grade.input = .slog3Cine
        let inheritedLog = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: Self.unused)
        #expect(inheritedLog.after.autoMode == .folderDefault)
        #expect(inheritedLog.outcomes.first?.state == .ok)
        for mode in [AutoMode.color, .tone, .auto] {
            grade.autoMode = mode
            let result = try await Enhance.run(grade, source: Self.still, options: options, analyzers: Self.unused)
            #expect(result.after.autoMode == mode)
            #expect(result.outcomes.first?.state == .ok)
        }
    }

    @Test(arguments: [StyleAutoControl.exposure, .contrast, .warmth, .tint])
    func preservesManualToneAndTemperature(control: StyleAutoControl) async throws {
        var grade = Grade()
        grade.picture[keyPath: control.keyPath] = 0.2
        let options = Enhance.Options(steps: [.colour])
        let result = try await Enhance.run(grade, source: Self.still, options: options, analyzers: Self.unused)
        #expect(result.after.autoMode == .folderDefault)
        #expect(result.after.picture == grade.picture)
        #expect(result.outcomes.first?.state == .ok)
    }

    @Test func stillUsesAutoAndSkipsAudio() async throws {
        var analyzers = Self.unused
        analyzers.frameAdvice = { _, grade, mode in
            #expect(mode == .auto)
            return Self.level(grade)
        }
        let result = try await Enhance.run(Grade(), source: Self.still, analyzers: analyzers)
        #expect(result.outcomes.map(\.state) == [.applied, .applied, .unavailable])
        #expect(result.outcomes[1].frameMode == .auto)
        #expect(result.after.crop == .original)
    }

    @Test func preservesManualStraightenAndPerspective() async throws {
        var edits = Grade()
        edits.geometry.straighten = 0.1
        let options = Enhance.Options(steps: [.frame])
        let levelled = try await Enhance.run(edits, source: Self.still, options: options, analyzers: Self.unused)
        #expect(levelled.after.geometry == edits.geometry)
        #expect(levelled.outcomes.first?.state == .ok)
        edits.geometry.straighten = 0
        edits.geometry.vertical = 2
        let squared = try await Enhance.run(edits, source: Self.still, options: options, analyzers: Self.unused)
        #expect(squared.after.geometry == edits.geometry)
        #expect(squared.outcomes.first?.state == .ok)
    }

    @Test func preservesAudioOverridesAndGuardsRetime() async throws {
        let options = Enhance.Options(steps: [.audio])
        let keyPaths: [WritableKeyPath<AudioEdits, Bool>] = [\.muted, \.removed, \.normalizeLoudness]
        for keyPath in keyPaths {
            var grade = Grade()
            grade.audio[keyPath: keyPath] = true
            let result = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: Self.unused)
            #expect(result.after.audio == grade.audio)
            let expected: EnhanceOutcome.State = keyPath == \.normalizeLoudness ? .ok : .off
            #expect(result.outcomes.first?.state == expected)
        }
        var grade = Grade()
        grade.audio.gainDB = 3
        let manual = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: Self.unused)
        #expect(manual.after.audio == grade.audio)
        #expect(manual.outcomes.first?.state == .ok)

        grade.audio = AudioEdits()
        let retimed = """
        {"rippleDelete":true,"sections":[{"id":"00000000-0000-0000-0000-000000000000","start":0,
        "disposition":"keep","rateNumerator":2,"rateDenominator":1}]}
        """
        grade.timeline = try JSONDecoder().decode(TimelineEdits.self, from: Data(retimed.utf8))
        let guarded = try await Enhance.run(grade, source: Self.clip, options: options, analyzers: Self.unused)
        #expect(guarded.outcomes.first?.state == .unavailable)
        #expect(guarded.outcomes.first?.summary.contains("speed changes") == true)
        #expect(guarded.after.audio == grade.audio)
    }

    @Test func reportsSilentAndAbsentAudio() async throws {
        let options = Enhance.Options(steps: [.audio])
        let measurements: [Enhance.LoudnessMeasurement] = [.silent, .noAudio, .measured(-.infinity)]
        for measurement in measurements {
            var analyzers = Self.unused
            analyzers.measureLoudness = { _, _, _ in measurement }
            let result = try await Enhance.run(Grade(), source: Self.clip, options: options, analyzers: analyzers)
            #expect(result.outcomes.first?.state == .unavailable)
            #expect(result.outcomes.first?.changed == [])
            #expect(!result.after.audio.normalizeLoudness)
        }
    }

    @Test func letsOtherStepsSucceedAfterAnAnalyzerError() async throws {
        let analyzers = Enhance.Analyzers(
            frameAdvice: { _, _, _ in throw LuttyError.message("Frame reader failed.") },
            measureLoudness: { _, _, _ in .measured(-22) }
        )
        let result = try await Enhance.run(Grade(), source: Self.clip, analyzers: analyzers)
        #expect(result.outcomes.map(\.state) == [.applied, .unavailable, .applied])
        #expect(result.outcomes[1].summary == "Frame reader failed.")
        #expect(result.after.cropRectangle == nil)
        #expect(result.after.audio.normalizeLoudness)
    }

    @Test func cancellationThrowsInsteadOfReturningPartialChanges() async {
        let analyzers = Enhance.Analyzers(
            frameAdvice: { _, grade, _ in Self.level(grade) },
            measureLoudness: { _, _, _ in throw CancellationError() }
        )
        await #expect(throws: CancellationError.self) {
            try await Enhance.run(Grade(), source: Self.clip, analyzers: analyzers)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Enhance.run(Grade(), source: Self.clip, analyzers: Self.unused)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func dropsStaleStepsAndKeepsUnrelatedEdits() async throws {
        let analyzers = Enhance.Analyzers(
            frameAdvice: { _, grade, _ in Self.level(grade) },
            measureLoudness: { _, _, _ in .measured(-25) }
        )
        let result = try await Enhance.run(Grade(), source: Self.clip, analyzers: analyzers)
        var newer = Grade()
        newer.picture.vignette = 0.2
        newer.crop = .square
        newer.audio.gainDB = 4
        let rebased = result.applying(to: newer)
        #expect(rebased.outcomes.map(\.step) == [.colour])
        #expect(rebased.grade.autoMode == .auto)
        #expect(rebased.grade.crop == .square)
        #expect(rebased.grade.cropRectangle == nil)
        #expect(rebased.grade.audio == newer.audio)
        #expect(rebased.grade.picture == newer.picture)

        newer = Grade()
        newer.timeline.rippleDelete = false
        let preferenceOnly = result.applying(to: newer)
        #expect(preferenceOnly.outcomes.map(\.state) == [.applied, .applied, .applied])
        #expect(!preferenceOnly.grade.timeline.rippleDelete)

        newer.picture.warmth = 0.3
        try #require(newer.timeline.split(at: 1, sourceDuration: 3) != nil)
        let stale = result.applying(to: newer)
        #expect(stale.outcomes.isEmpty)
        #expect(stale.grade.autoMode == .folderDefault)

        // A preference or target change excludes its pending proposal and leaves the live field intact.
        var optedOut = Grade()
        optedOut.audio.normalizeLoudness = true
        let excluded = result.applying(to: optedOut, excluding: [.frame, .audio])
        #expect(excluded.outcomes.map(\.step) == [.colour])
        #expect(excluded.grade.cropRectangle == nil)
        #expect(excluded.grade.audio.normalizeLoudness)
    }

    @Test func revertsOnlyAReceiptsChangedFieldsAndRejectsAnEditedField() async throws {
        let analyzers = Enhance.Analyzers(
            frameAdvice: { _, grade, _ in Self.level(grade) },
            measureLoudness: { _, _, _ in .measured(-24) }
        )
        let result = try await Enhance.run(Grade(), source: Self.clip, analyzers: analyzers)
        var current = result.after
        current.audio.gainDB = 2
        let withoutAudio = try #require(result.reverting(.audio, in: current))
        #expect(!withoutAudio.audio.normalizeLoudness)
        #expect(withoutAudio.audio.gainDB == 2)
        #expect(withoutAudio.cropRectangle == Self.crop)
        #expect(withoutAudio.autoMode == .auto)

        #expect(result.matchesChangedFields(for: .frame, in: current))
        current.geometry.straighten = -3
        #expect(!result.matchesChangedFields(for: .frame, in: current))
        #expect(result.reverting(.frame, in: current) == nil)
    }

    @Test func statusPlansPlainLanguageStatesForPhotoAndVideoFrontDoor() {
        let stillStatus = Enhance.status(for: Grade(), source: Self.still)
        #expect(stillStatus.map(\.step) == [.audio])
        #expect(stillStatus.map(\.state) == [.unavailable])

        let videoStatus = Enhance.status(for: Grade(), source: Self.clip)
        #expect(videoStatus.isEmpty)

        var skipped = Enhance.Options()
        skipped.declined = [.frame]
        let videoWithDeclined = Enhance.status(for: Grade(), source: Self.clip, options: skipped)
        #expect(videoWithDeclined.map(\.step) == [.frame])
        #expect(videoWithDeclined.map(\.state) == [.off])
    }
}
