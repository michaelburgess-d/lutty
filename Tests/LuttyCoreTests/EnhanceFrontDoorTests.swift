import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceFrontDoorTests {
    private static let clip = URL(fileURLWithPath: "/clip.mov")

    @Test func displayNamesAreNonEmptyUniqueAndUseBritishEnglish() {
        let names = EnhanceStep.allCases.map(\.displayName)
        #expect(names.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { !$0.localizedCaseInsensitiveContains("stabilize") && !$0.localizedCaseInsensitiveContains("color") })
    }

    @Test func stillPlanExcludesVideoStepsAndKeepsStableOrder() {
        let lines = Enhance.planLines(
            offered: EnhanceStep.allCases,
            chosen: EnhanceStep.defaultStillSteps,
            video: false,
            loudnessTarget: .social
        )

        #expect(lines.map(\.step) == [.tone, .whiteBalance, .vibrance, .clarity, .level])
        #expect(lines[0].isEnabled)
        #expect(!lines[4].isEnabled)
        #expect(lines[4].summary.contains("horizons"))

        let withLevelOn = Enhance.planLines(chosen: [.level, .tone], video: false)
        #expect(withLevelOn.map(\.step) == [.tone, .whiteBalance, .vibrance, .clarity, .level])
        #expect(withLevelOn[4].isEnabled)
        #expect(!withLevelOn[4].summary.lowercased().contains("auto-frame"))
    }

    @Test func videoPlanIncludesVideoStepsReflectsLoudnessTargetAndPreservesOrder() {
        let lines = Enhance.planLines(
            offered: [.level, .audio, .tone, .stabilise],
            chosen: [.audio, .tone],
            video: true,
            loudnessTarget: .social
        )
        #expect(lines.map(\.step) == [.tone, .level, .audio, .stabilise])
        #expect(lines[0].isEnabled && !lines[1].isEnabled && lines[2].isEnabled && !lines[3].isEnabled)
        #expect(lines[1].summary.contains("horizons") && lines[3].summary.contains("shake"))
        #expect(lines[2].summary.contains("-14 LUFS"))

        let podcastAudio = Enhance.planLines(chosen: [.audio], video: true, loudnessTarget: .podcast)
            .first { $0.step == .audio }
        #expect(podcastAudio?.summary.contains("-16 LUFS") == true)

        let broadcastAudio = Enhance.planLines(chosen: [.audio], video: true, loudnessTarget: .broadcast)
            .first { $0.step == .audio }
        #expect(broadcastAudio?.summary.contains("-23 LUFS") == true)
    }

    @Test func offStepsSayWhatTheyDoAndKnownStatusUsesBritishNormalisationSpelling() {
        let allOff = Enhance.planLines(chosen: [], video: true, loudnessTarget: .podcast)
        #expect(allOff.map(\.step) == EnhanceStep.allCases)
        #expect(allOff.allSatisfy { !$0.isEnabled && !$0.summary.isEmpty && !$0.summary.contains("Settings") })

        var grade = Grade()
        grade.picture.exposure = 0.5
        grade.audio.normalizeLoudness = true
        let options = Enhance.Options(steps: [.tone, .audio], automaticLoudnessTarget: .social)
        let known = Enhance.status(for: grade, source: Self.clip, options: options)

        let lines = Enhance.planLines(chosen: [.tone, .audio], video: true, loudnessTarget: .social, known: known)
        let toneLine = lines.first { $0.step == .tone }
        let audioLine = lines.first { $0.step == .audio }
        let levelLine = lines.first { $0.step == .level }
        #expect(toneLine?.isEnabled == true && !(toneLine?.summary.isEmpty ?? true))
        #expect(audioLine?.isEnabled == true)
        #expect(audioLine?.summary.localizedCaseInsensitiveContains("normalisation") == true)
        #expect(audioLine?.summary.localizedCaseInsensitiveContains("normalization") == false)
        #expect(levelLine?.isEnabled == false && levelLine?.summary.contains("horizons") == true)

        // Capitalised US spelling in known outcome is normalised to en-GB.
        let capitalised = Enhance.planLines(
            chosen: [.audio],
            video: true,
            known: [EnhanceOutcome(.audio, .ok, "Normalization is already active.")]
        )
        let capAudio = capitalised.first { $0.step == .audio }
        #expect(capAudio?.summary == "Normalisation is already active.")

        // Known status is ignored when the step is turned off.
        let offAudio = Enhance.planLines(chosen: [], video: true, known: known).first { $0.step == .audio }
        #expect(offAudio?.isEnabled == false && offAudio?.summary.contains("normalises loudness") == true)
    }
}
