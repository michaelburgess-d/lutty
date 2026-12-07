import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EnhanceFrontDoorTests {
    private static let still = URL(fileURLWithPath: "/photo.jpg")
    private static let clip = URL(fileURLWithPath: "/clip.mov")

    @Test func displayNamesUseBritishEnglish() {
        #expect(EnhanceStep.colour.displayName == "Colour")
        #expect(EnhanceStep.frame.displayName == "Level & Frame")
        #expect(EnhanceStep.audio.displayName == "Loudness")
    }

    @Test func stillPlanExcludesLoudnessAndKeepsStableOrder() {
        let lines = Enhance.planLines(
            offered: EnhanceStep.allCases,
            chosen: EnhanceStep.defaultSteps,
            video: false,
            loudnessTarget: .social
        )

        #expect(lines.map(\.step) == [.colour, .frame])
        #expect(lines.map(\.title) == ["Colour", "Level & Frame"])
        #expect(lines[0] == Enhance.PlanLine(
            step: .colour,
            title: "Colour",
            summary: "Auto Adjust sets exposure and white balance",
            isEnabled: true
        ))
        #expect(lines[1] == Enhance.PlanLine(
            step: .frame,
            title: "Level & Frame",
            summary: "off: straightens and crops. Turn on in Settings ›",
            isEnabled: false
        ))
        #expect(lines[1].summary.contains("Settings"))

        let withFrameOn = Enhance.planLines(
            chosen: [.frame, .colour],
            video: false
        )
        #expect(withFrameOn.map(\.step) == [.colour, .frame])
        #expect(withFrameOn[1].isEnabled)
        #expect(withFrameOn[1].summary == "straightens tilted horizons and refines framing")
    }

    @Test func videoPlanIncludesLoudnessWithPassedTargetAndStableOrdering() {
        let lines = Enhance.planLines(
            offered: [.frame, .audio, .colour],
            chosen: [.audio, .colour],
            video: true,
            loudnessTarget: .social
        )

        #expect(lines.map(\.step) == [.colour, .audio, .frame])
        #expect(lines.map(\.title) == ["Colour", "Loudness", "Level & Frame"])
        #expect(lines[0].isEnabled)
        #expect(lines[0].summary == "Auto Adjust sets exposure and white balance")
        #expect(lines[1].isEnabled)
        #expect(lines[1].summary == "normalise to Social -14 LUFS (follows the export preset)")
        #expect(!lines[2].isEnabled)
        #expect(lines[2].summary == "off: straightens and crops. Turn on in Settings ›")
        #expect(lines[2].summary.contains("Settings"))

        let podcastLines = Enhance.planLines(
            chosen: [.colour, .audio, .frame],
            video: true,
            loudnessTarget: .podcast
        )
        #expect(podcastLines[1].summary == "normalise to Podcast -16 LUFS (follows the export preset)")
        #expect(podcastLines[2].isEnabled)
        #expect(podcastLines[2].summary == "straightens tilted horizons, cropping the edges")

        let broadcastLines = Enhance.planLines(
            chosen: [.audio],
            video: true,
            loudnessTarget: .broadcast
        )
        #expect(broadcastLines[1].summary == "normalise to Broadcast -23 LUFS (follows the export preset)")
    }

    @Test func offStepCopyMentionsSettingsForEveryStep() {
        let lines = Enhance.planLines(chosen: [], video: true, loudnessTarget: .podcast)

        #expect(lines.map(\.step) == [.colour, .audio, .frame])
        #expect(lines.allSatisfy { !$0.isEnabled })
        #expect(lines.allSatisfy { $0.summary.contains("Settings") })
        #expect(lines[0].summary == "off: Auto Adjust sets exposure and white balance. Turn on in Settings ›")
        #expect(lines[1].summary == "off: normalises loudness to the export target. Turn on in Settings ›")
        #expect(lines[2].summary == "off: straightens and crops. Turn on in Settings ›")
    }

    @Test func knownStatusSummariesPassThroughWithNormalisationSpelling() {
        var grade = Grade()
        grade.autoMode = .off
        grade.audio.normalizeLoudness = true
        let options = Enhance.Options(steps: [.colour, .audio], automaticLoudnessTarget: .social)
        let known = Enhance.status(for: grade, source: Self.clip, options: options)

        let lines = Enhance.planLines(
            chosen: [.colour, .audio],
            video: true,
            loudnessTarget: .social,
            known: known
        )

        #expect(lines.map(\.step) == [.colour, .audio, .frame])
        #expect(lines[0].isEnabled)
        #expect(lines[0].summary == "Auto is explicitly off.")
        #expect(lines[1].isEnabled)
        #expect(lines[1].summary == "Loudness normalisation is already on.")
        #expect(!lines[1].summary.contains("normalization"))
        #expect(!lines[2].isEnabled)
        #expect(lines[2].summary.contains("Settings"))

        let capitalised = Enhance.planLines(
            chosen: [.audio],
            video: true,
            known: [EnhanceOutcome(.audio, .ok, "Normalization is already active.")]
        )
        #expect(capitalised[1].summary == "Normalisation is already active.")
        #expect(!capitalised[1].summary.contains("Normalization"))

        let ignoredWhenOff = Enhance.planLines(
            chosen: [],
            video: true,
            known: known
        )
        #expect(!ignoredWhenOff[1].isEnabled)
        #expect(ignoredWhenOff[1].summary == "off: normalises loudness to the export target. Turn on in Settings ›")
    }
}
