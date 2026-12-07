import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceFrontDoorTests {
    private static let still = URL(fileURLWithPath: "/photo.jpg")
    private static let clip = URL(fileURLWithPath: "/clip.mov")

    @Test func displayNamesUseBritishEnglish() {
        #expect(EnhanceStep.tone.displayName == "Tone & Exposure")
        #expect(EnhanceStep.whiteBalance.displayName == "White Balance")
        #expect(EnhanceStep.vibrance.displayName == "Vibrance")
        #expect(EnhanceStep.clarity.displayName == "Clarity & Detail")
        #expect(EnhanceStep.level.displayName == "Level Horizon")
        #expect(EnhanceStep.audio.displayName == "Loudness")
        #expect(EnhanceStep.audioClean.displayName == "Audio Clean-Up")
        #expect(EnhanceStep.stabilise.displayName == "Stabilise Video")
    }

    @Test func stillPlanExcludesVideoStepsAndKeepsStableOrder() {
        let lines = Enhance.planLines(
            offered: EnhanceStep.allCases,
            chosen: EnhanceStep.defaultStillSteps,
            video: false,
            loudnessTarget: .social
        )

        #expect(lines.map(\.step) == [.tone, .whiteBalance, .vibrance, .clarity, .level])
        #expect(lines.map(\.title) == ["Tone & Exposure", "White Balance", "Vibrance", "Clarity & Detail", "Level Horizon"])
        #expect(lines[0] == Enhance.PlanLine(
            step: .tone,
            title: "Tone & Exposure",
            summary: "balances exposure, contrast, highlights and shadows",
            isEnabled: true
        ))
        #expect(lines[4] == Enhance.PlanLine(
            step: .level,
            title: "Level Horizon",
            summary: "off: straightens tilted horizons without auto-framing. Turn on in Settings ›",
            isEnabled: false
        ))
        #expect(lines[4].summary.contains("Settings"))

        let withLevelOn = Enhance.planLines(
            chosen: [.level, .tone],
            video: false
        )
        #expect(withLevelOn.map(\.step) == [.tone, .whiteBalance, .vibrance, .clarity, .level])
        #expect(withLevelOn[4].isEnabled)
        #expect(withLevelOn[4].summary == "straightens tilted horizons with minimal edge crop")
        #expect(!withLevelOn[4].summary.lowercased().contains("auto-frame"))
    }

    @Test func videoPlanIncludesVideoStepsWithPassedTargetAndStableOrdering() {
        let lines = Enhance.planLines(
            offered: [.level, .audio, .tone, .stabilise],
            chosen: [.audio, .tone],
            video: true,
            loudnessTarget: .social
        )

        #expect(lines.map(\.step) == [.tone, .level, .audio, .stabilise])
        #expect(lines.map(\.title) == ["Tone & Exposure", "Level Horizon", "Loudness", "Stabilise Video"])
        #expect(lines[0].isEnabled)
        #expect(!lines[1].isEnabled)
        #expect(lines[1].summary.contains("Settings"))
        #expect(lines[2].isEnabled)
        #expect(lines[2].summary == "normalise to Social -14 LUFS (follows the export preset)")
        #expect(!lines[3].isEnabled)
        #expect(lines[3].summary.contains("Settings"))

        let podcastLines = Enhance.planLines(
            chosen: [.tone, .audio, .level],
            video: true,
            loudnessTarget: .podcast
        )
        let podcastAudio = podcastLines.first { $0.step == .audio }
        let podcastLevel = podcastLines.first { $0.step == .level }
        #expect(podcastAudio?.summary == "normalise to Podcast -16 LUFS (follows the export preset)")
        #expect(podcastLevel?.isEnabled == true)
        #expect(podcastLevel?.summary == "straightens tilted horizons with minimal edge crop")

        let broadcastLines = Enhance.planLines(
            chosen: [.audio],
            video: true,
            loudnessTarget: .broadcast
        )
        let broadcastAudio = broadcastLines.first { $0.step == .audio }
        #expect(broadcastAudio?.summary == "normalise to Broadcast -23 LUFS (follows the export preset)")
    }

    @Test func offStepCopyMentionsSettingsForEveryStep() {
        let lines = Enhance.planLines(chosen: [], video: true, loudnessTarget: .podcast)

        #expect(lines.map(\.step) == EnhanceStep.allCases)
        #expect(lines.allSatisfy { !$0.isEnabled })
        #expect(lines.allSatisfy { $0.summary.contains("Settings") })
    }

    @Test func knownStatusSummariesPassThroughWithNormalisationSpelling() {
        var grade = Grade()
        grade.picture.exposure = 0.5
        grade.audio.normalizeLoudness = true
        let options = Enhance.Options(steps: [.tone, .audio], automaticLoudnessTarget: .social)
        let known = Enhance.status(for: grade, source: Self.clip, options: options)

        let lines = Enhance.planLines(
            chosen: [.tone, .audio],
            video: true,
            loudnessTarget: .social,
            known: known
        )

        #expect(lines.map(\.step) == EnhanceStep.allCases)
        let toneLine = lines.first { $0.step == .tone }
        let audioLine = lines.first { $0.step == .audio }
        let levelLine = lines.first { $0.step == .level }
        #expect(toneLine?.isEnabled == true)
        #expect(toneLine?.summary == "Kept your tone and exposure edits.")
        #expect(audioLine?.isEnabled == true)
        #expect(audioLine?.summary == "Loudness normalisation is already on.")
        #expect(audioLine?.summary.contains("normalization") == false)
        #expect(levelLine?.isEnabled == false)
        #expect(levelLine?.summary.contains("Settings") == true)

        let capitalised = Enhance.planLines(
            chosen: [.audio],
            video: true,
            known: [EnhanceOutcome(.audio, .ok, "Normalization is already active.")]
        )
        let capAudio = capitalised.first { $0.step == .audio }
        #expect(capAudio?.summary == "Normalisation is already active.")
        #expect(capAudio?.summary.contains("Normalization") == false)

        let ignoredWhenOff = Enhance.planLines(
            chosen: [],
            video: true,
            known: known
        )
        let offAudio = ignoredWhenOff.first { $0.step == .audio }
        #expect(offAudio?.isEnabled == false)
        #expect(offAudio?.summary == "off: normalises loudness to the export target. Turn on in Settings ›")
    }
}
