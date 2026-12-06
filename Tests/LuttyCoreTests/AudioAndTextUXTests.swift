import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioAndTextUXTests {
    // MARK: - UX-072: Equaliser task presets, Less Boomy curve, and eqPresetID provenance

    @Test func eqTaskPresetsAndMoreCurvesPartitionAllCasesWithDistinctTooltips() {
        let task = AudioEQPreset.taskPresets
        let more = AudioEQPreset.moreCurves
        #expect(task == [.flat, .podcast, .lessBoomy, .treble])
        #expect(Set(task).isDisjoint(with: Set(more)))
        #expect(Set(task + more) == Set(AudioEQPreset.allCases))

        // Task titles avoid "Preset" and resolve Voice collision with Cleanup Voice.
        #expect(AudioEQPreset.podcast.taskTitle == "Speech Clearer")
        #expect(AudioEQPreset.lessBoomy.taskTitle == "Less Boomy")
        #expect(AudioEQPreset.treble.taskTitle == "Brighter")
        #expect(AudioEQPreset.voice.taskTitle == "Speech Boost")
        #expect(AudioEQPreset.bass.taskTitle == "Bass Boost")

        let tooltips = AudioEQPreset.allCases.map(\.tooltipDetail)
        #expect(Set(tooltips).count == AudioEQPreset.allCases.count)
        for preset in AudioEQPreset.allCases {
            #expect(!preset.tooltipDetail.isEmpty)
            #expect(!preset.taskTitle.localizedCaseInsensitiveContains("preset"))
        }
    }

    @Test func lessBoomyCurveCutsLowEndAndParsesCaseInsensitively() {
        #expect(AudioEQPreset.lessBoomy.gains == [-6, -3, 0, 0, 0])
        #expect(AudioEQPreset.parse("lessBoomy") == .lessBoomy)
        #expect(AudioEQPreset.parse("lessboomy") == .lessBoomy)
        #expect(AudioEQPreset.parse("less-boomy") == .lessBoomy)
        #expect(AudioEQPreset.parse("less_boomy") == .lessBoomy)
        #expect(AudioEQPreset.parse("PODCAST") == .podcast)
    }

    @Test func eqPresetProvenancePersistsAcrossBandTweaksAndRoundTrips() throws {
        var edits = AudioEdits()
        #expect(AudioEQPreset.provenance(for: edits) == .flat)

        AudioEQPreset.podcast.apply(to: &edits, channel: .both)
        #expect(edits.eqPresetID == AudioEQPreset.podcast.rawValue)
        #expect(AudioEQPreset.provenance(for: edits) == .exact(.podcast))

        // Nudging a band away from Speech Clearer keeps provenance as .modified(origin: .podcast).
        edits.setEQGain(-2, for: .bass, channel: .both)
        #expect(edits.eqPresetID == AudioEQPreset.podcast.rawValue)
        #expect(AudioEQPreset.provenance(for: edits) == .modified(origin: .podcast))

        // JSON round-trip preserves eqPresetID.
        let encoded = try JSONEncoder().encode(edits)
        let decoded = try JSONDecoder().decode(AudioEdits.self, from: encoded)
        #expect(decoded == edits)
        #expect(decoded.eqPresetID == AudioEQPreset.podcast.rawValue)
        #expect(AudioEQPreset.provenance(for: decoded) == .modified(origin: .podcast))

        // PortableEditRecipe round-trip preserves eqPresetID.
        var grade = Grade()
        grade.audio = edits
        let recipe = try PortableEditRecipe(name: "Speech Tweak", grade: grade, groups: [.audio])
        let recipeData = try JSONEncoder().encode(recipe)
        let restoredRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: recipeData)
        let applied = try restoredRecipe.applying(to: Grade(), groups: [.audio], availableStyles: [:])
        #expect(applied.audio == edits)
        #expect(AudioEQPreset.provenance(for: applied.audio) == .modified(origin: .podcast))

        // Applying Flat clears eqPresetID and returns to neutral.
        AudioEQPreset.flat.apply(to: &edits, channel: .both)
        #expect(edits.eqPresetID == nil)
        #expect(edits.isNeutral)
        #expect(AudioEQPreset.provenance(for: edits) == .flat)

        // Reset Equaliser also clears eqPresetID.
        AudioEQPreset.lessBoomy.apply(to: &edits, channel: .both)
        #expect(edits.eqPresetID == AudioEQPreset.lessBoomy.rawValue)
        edits.resetEqualizer()
        #expect(edits.eqPresetID == nil)
        #expect(edits.isNeutral)
    }

    @Test func eqProvenanceFallsBackForOlderRecipesWithoutPresetID() throws {
        // Legacy recipe with no eqPresetID key: 1 dB away from Podcast still infers .modified(origin: .podcast).
        let legacyJSON = Data("""
        {"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":false,
         "gainDB":0,"bassDB":-4,"lowMidDB":-2,"midDB":2,"highMidDB":3,"trebleDB":-1,
         "noiseReduction":0,"voiceMode":"off"}
        """.utf8)
        let legacy = try JSONDecoder().decode(AudioEdits.self, from: legacyJSON)
        #expect(legacy.eqPresetID == nil)
        #expect(AudioEQPreset.provenance(for: legacy) == .modified(origin: .podcast))

        // Far from any preset without eqPresetID reads as .custom.
        var custom = AudioEdits()
        custom.setEQGain(9, for: .mid, channel: .both)
        custom.setEQGain(-8, for: .treble, channel: .both)
        #expect(AudioEQPreset.provenance(for: custom) == .custom)
    }

    @Test func eqProvenanceReportsFlatForFlattenedSingleChannelAndAllFlatOverrides() {
        var edits = AudioEdits()
        AudioEQPreset.podcast.apply(to: &edits, channel: .both)
        #expect(edits.eqPresetID == AudioEQPreset.podcast.rawValue)

        // Flattening Left keeps Right on Podcast and Both as modified, while Left itself reports .flat.
        AudioEQPreset.flat.apply(to: &edits, channel: .left)
        #expect(AudioEQPreset.provenance(for: edits, channel: .left) == .flat)
        #expect(AudioEQPreset.provenance(for: edits, channel: .right) == .exact(.podcast))
        #expect(AudioEQPreset.provenance(for: edits, channel: .both) == .modified(origin: .podcast))

        // Explicit 0 dB overrides on both channels report .flat for .both as well as single channels.
        var zeroChannel = AudioEdits.ChannelEQ()
        zeroChannel.bassDB = 0
        zeroChannel.lowMidDB = 0
        zeroChannel.midDB = 0
        zeroChannel.highMidDB = 0
        zeroChannel.trebleDB = 0
        edits.leftEQ = zeroChannel
        edits.rightEQ = zeroChannel
        #expect(edits.hasEQAdjustments)
        #expect(AudioEQPreset.provenance(for: edits, channel: .left) == .flat)
        #expect(AudioEQPreset.provenance(for: edits, channel: .right) == .flat)
        #expect(AudioEQPreset.provenance(for: edits, channel: .both) == .flat)

        // Applying Flat to Right after flattening Left also resolves to .flat across all channels.
        var splitFlattened = AudioEdits()
        AudioEQPreset.podcast.apply(to: &splitFlattened, channel: .both)
        AudioEQPreset.flat.apply(to: &splitFlattened, channel: .left)
        AudioEQPreset.flat.apply(to: &splitFlattened, channel: .right)
        #expect(AudioEQPreset.provenance(for: splitFlattened, channel: .left) == .flat)
        #expect(AudioEQPreset.provenance(for: splitFlattened, channel: .right) == .flat)
        #expect(AudioEQPreset.provenance(for: splitFlattened, channel: .both) == .flat)
    }

    // MARK: - UX-074: Reduce Rumble default & reset

    @Test func reduceRumbleDefaultIsValidAndResettable() {
        #expect(AudioEdits.defaultHighPassHz == 80.0)
        #expect(AudioEdits.highPassRangeHz.contains(AudioEdits.defaultHighPassHz))

        var edits = AudioEdits()
        #expect(!edits.hasCleanupAdjustments)
        edits.highPassHz = AudioEdits.defaultHighPassHz
        #expect(edits.isValid)
        #expect(edits.hasCleanupAdjustments)

        edits.resetCleanup()
        #expect(edits.highPassHz == nil)
        #expect(!edits.hasCleanupAdjustments)
    }

    // MARK: - UX-077 & UX-078: Text preset en-GB titles & Placeholder detection

    @Test func textPresetsUseBritishTitlesAndDetectPlaceholderAcrossAllPresets() {
        #expect(TextPreset.colorCard.title == "Colour Card")
        #expect(TextPreset.stamp.title == "Centre Stamp")

        for preset in TextPreset.allCases {
            var overlay = preset.overlay()
            #expect(overlay.isPlaceholderText, "Fresh \(preset.rawValue) preset should read as placeholder")

            overlay.content = "Custom headline for \(preset.rawValue)"
            #expect(!overlay.isPlaceholderText, "Edited \(preset.rawValue) overlay should clear placeholder")

            // Restoring the preset's default words (as via Undo) restores placeholder detection.
            overlay.content = preset.overlay().content
            #expect(overlay.isPlaceholderText, "Restored \(preset.rawValue) default should read as placeholder again")
        }

        // Non-preset layers and empty layers are never flagged as placeholder.
        let manual = TextOverlay(kind: .title)
        #expect(!manual.isPlaceholderText)

        var emptied = TextPreset.openingTitle.overlay()
        emptied.content = "   "
        #expect(!emptied.isPlaceholderText)
    }
}
