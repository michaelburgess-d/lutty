import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioAndTextUXTests {
    // MARK: - UX-072: Equaliser task presets, Less Boomy curve, and eqPresetID provenance

    @Test func eqTaskPresetsAndMoreCurvesPartitionAllCasesWithDistinctTooltips() {
        let task = AudioEQPreset.taskPresets
        let more = AudioEQPreset.moreCurves
        #expect(Set(task).isDisjoint(with: Set(more)))
        #expect(Set(task + more) == Set(AudioEQPreset.allCases))

        let titles = AudioEQPreset.allCases.map(\.taskTitle)
        let tooltips = AudioEQPreset.allCases.map(\.tooltipDetail)
        #expect(Set(titles).count == AudioEQPreset.allCases.count)
        #expect(Set(tooltips).count == AudioEQPreset.allCases.count)
        for preset in AudioEQPreset.allCases {
            #expect(!preset.taskTitle.isEmpty)
            #expect(!preset.tooltipDetail.isEmpty)
            #expect(!preset.taskTitle.localizedCaseInsensitiveContains("preset"))
        }
    }

    @Test func lessBoomyCurveCutsLowEndAndParsesCaseInsensitively() {
        let gains = AudioEQPreset.lessBoomy.gains
        #expect(gains.count == 5)
        #expect(gains[0] < 0 && gains[1] < 0 && gains[2] == 0 && gains[3] == 0 && gains[4] == 0)
        for alias in ["lessBoomy", "lessboomy", "less-boomy", "less_boomy"] {
            #expect(AudioEQPreset.parse(alias) == .lessBoomy)
        }
        #expect(AudioEQPreset.parse("PODCAST") == .podcast)
    }

    @Test func eqPresetProvenancePersistsAcrossBandTweaksAndRoundTrips() throws {
        var edits = AudioEdits()
        #expect(AudioEQPreset.provenance(for: edits) == .flat)

        AudioEQPreset.podcast.apply(to: &edits, channel: .both)
        #expect(edits.eqPresetID == AudioEQPreset.podcast.rawValue)
        #expect(AudioEQPreset.provenance(for: edits) == .exact(.podcast))

        // Nudging a band away from Speech keeps provenance as .modified(origin: .podcast).
        edits.setEQGain(-2, for: .bass, channel: .both)
        #expect(edits.eqPresetID == AudioEQPreset.podcast.rawValue)
        #expect(AudioEQPreset.provenance(for: edits) == .modified(origin: .podcast))

        // JSON round-trip preserves eqPresetID.
        let decoded = try JSONDecoder().decode(AudioEdits.self, from: JSONEncoder().encode(edits))
        #expect(decoded == edits)
        #expect(decoded.eqPresetID == AudioEQPreset.podcast.rawValue)
        #expect(AudioEQPreset.provenance(for: decoded) == .modified(origin: .podcast))

        // PortableEditRecipe round-trip preserves eqPresetID.
        var grade = Grade()
        grade.audio = edits
        let recipe = try PortableEditRecipe(name: "Speech Tweak", grade: grade, groups: [.audio])
        let restoredRecipe = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(recipe))
        let applied = try restoredRecipe.applying(to: Grade(), groups: [.audio], availableStyles: [:])
        #expect(applied.audio == edits)
        #expect(AudioEQPreset.provenance(for: applied.audio) == .modified(origin: .podcast))

        // Applying Flat or resetting Equaliser clears eqPresetID and returns to neutral.
        AudioEQPreset.flat.apply(to: &edits, channel: .both)
        #expect(edits.eqPresetID == nil && edits.isNeutral)
        #expect(AudioEQPreset.provenance(for: edits) == .flat)

        AudioEQPreset.lessBoomy.apply(to: &edits, channel: .both)
        edits.resetEqualizer()
        #expect(edits.eqPresetID == nil && edits.isNeutral)
    }

    @Test func eqProvenanceFallsBackForOlderRecipesWithoutPresetID() throws {
        let legacyJSON = Data("""
        {"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":false,
         "gainDB":0,"bassDB":-4,"lowMidDB":-2,"midDB":2,"highMidDB":3,"trebleDB":-1,
         "noiseReduction":0,"voiceMode":"off"}
        """.utf8)
        let legacy = try JSONDecoder().decode(AudioEdits.self, from: legacyJSON)
        #expect(legacy.eqPresetID == nil)
        #expect(AudioEQPreset.provenance(for: legacy) == .modified(origin: .podcast))

        var custom = AudioEdits()
        custom.setEQGain(9, for: .mid, channel: .both)
        custom.setEQGain(-8, for: .treble, channel: .both)
        #expect(AudioEQPreset.provenance(for: custom) == .custom)
    }

    @Test func eqProvenanceReportsFlatForFlattenedSingleChannelAndAllFlatOverrides() {
        var edits = AudioEdits()
        AudioEQPreset.podcast.apply(to: &edits, channel: .both)

        AudioEQPreset.flat.apply(to: &edits, channel: .left)
        #expect(AudioEQPreset.provenance(for: edits, channel: .left) == .flat)
        #expect(AudioEQPreset.provenance(for: edits, channel: .right) == .exact(.podcast))
        #expect(AudioEQPreset.provenance(for: edits, channel: .both) == .modified(origin: .podcast))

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

        var splitFlattened = AudioEdits()
        AudioEQPreset.podcast.apply(to: &splitFlattened, channel: .both)
        AudioEQPreset.flat.apply(to: &splitFlattened, channel: .left)
        AudioEQPreset.flat.apply(to: &splitFlattened, channel: .right)
        #expect(AudioEQPreset.provenance(for: splitFlattened, channel: .both) == .flat)
    }

    // MARK: - UX-074: Reduce Rumble default & reset

    @Test func reduceRumbleDefaultIsValidAndResettable() {
        #expect(AudioEdits.highPassRangeHz.contains(AudioEdits.defaultHighPassHz))

        var edits = AudioEdits()
        #expect(!edits.hasCleanupAdjustments)
        edits.highPassHz = AudioEdits.defaultHighPassHz
        #expect(edits.isValid && edits.hasCleanupAdjustments)

        edits.resetCleanup()
        #expect(edits.highPassHz == nil && !edits.hasCleanupAdjustments)
    }

    // MARK: - UX-077 & UX-078: Text preset en-GB titles & Placeholder detection

    @Test func textPresetsUseBritishSpellingAndDetectPlaceholderAcrossAllPresets() {
        for preset in TextPreset.allCases {
            #expect(!preset.title.isEmpty)
            #expect(!preset.title.localizedCaseInsensitiveContains("color"))
            #expect(!preset.title.localizedCaseInsensitiveContains("center"))

            var overlay = preset.overlay()
            #expect(overlay.isPlaceholderText, "Fresh \(preset.rawValue) preset should read as placeholder")

            overlay.content = "Custom headline for \(preset.rawValue)"
            #expect(!overlay.isPlaceholderText, "Edited \(preset.rawValue) overlay should clear placeholder")

            // Restoring the preset's default words (as via Undo) restores placeholder detection.
            overlay.content = preset.overlay().content
            #expect(overlay.isPlaceholderText, "Restored \(preset.rawValue) default should read as placeholder again")
        }

        // Non-preset layers and empty layers are never flagged as placeholder.
        #expect(!TextOverlay(kind: .title).isPlaceholderText)
        var emptied = TextPreset.openingTitle.overlay()
        emptied.content = "   "
        #expect(!emptied.isPlaceholderText)
    }

    // MARK: - Watermarks that start in the same corner

    private func watermark(x: Double = 0.82, y: Double = 0.93) -> TextOverlay {
        var overlay = TextOverlay(kind: .watermark)
        overlay.fontScale = 0.04
        overlay.position = CGPoint(x: x, y: y)
        return overlay
    }

    @Test func secondWatermarkIsPlacedClearOfTheFirst() {
        let first = watermark()
        let second = watermark().placed(clearOf: [first])
        let third = watermark().placed(clearOf: [first, second])

        #expect(second.position.x == first.position.x)
        #expect(second.position.y < first.position.y)
        #expect(first.position.y - second.position.y >= 0.047)
        #expect(second.position.y - third.position.y >= 0.047)

        // At the top of the picture the next one goes down instead.
        let top = watermark(y: 0.07)
        #expect(watermark(y: 0.07).placed(clearOf: [top]).position.y > top.position.y)
    }

    @Test func textStaysWhereItIsWhenNothingIsInTheWay() {
        let first = watermark()
        #expect(watermark(x: 0.18).placed(clearOf: [first]).position == CGPoint(x: 0.18, y: 0.93))

        var hidden = first
        hidden.enabled = false
        #expect(watermark().placed(clearOf: [hidden]).position == first.position)

        var title = watermark()
        title.kind = .title
        #expect(title.placed(clearOf: [first]).position == first.position)

        // A full column leaves it where the preset puts it.
        let column = stride(from: 0.02, through: 0.98, by: 0.02).map { watermark(y: $0) }
        #expect(watermark().placed(clearOf: column).position == first.position)
    }
}
