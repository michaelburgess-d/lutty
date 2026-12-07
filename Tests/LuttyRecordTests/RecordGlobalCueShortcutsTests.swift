import Foundation
import LuttyCore
import Testing
@testable import LuttyRecord

@Suite("Record Global Cue Shortcuts", .fastTest)
struct RecordGlobalCueShortcutsTests {
    @Test(.timeLimit(.minutes(1)))
    func defaultsMatchPlan82AndHaveValidCarbonMappings() throws {
        let profile = RecordGlobalCueProfile()
        #expect(profile.enabled)
        #expect(profile.validationProblems().isEmpty)

        let ctrlOpt: ShortcutModifiers = [.control, .option]
        let expected: [(RecordCueAction, String)] = [
            (.layout1, "1"), (.layout2, "2"), (.layout3, "3"),
            (.layout4, "4"), (.layout5, "5"), (.layout6, "6"),
            (.layout7, "7"), (.layout8, "8"), (.layout9, "9"),
            (.nextFocus, "tab"),
            (.startContent1, "["), (.startContent2, "]"),
            (.mark, "m"), (.redoFromHere, "delete"), (.stop, "."),
        ]

        #expect(RecordCueAction.allCases.count == expected.count)
        for (action, expectedKey) in expected {
            let chord = try #require(profile.binding(for: action))
            #expect(chord == RecordGlobalCueChord(expectedKey, ctrlOpt))
            #expect(chord.isValid)
            #expect(chord.carbonKeyCode != nil)
            #expect(chord.carbonModifiers == ((1 << 11) | (1 << 12)))
            #expect(profile.conflicts(for: chord, assigning: action).isEmpty)
        }

        // Verify cueKind mapping (every cue maps to RecordCueKind except .stop).
        #expect(RecordCueAction.layout1.cueKind == .layout(number: 1))
        #expect(RecordCueAction.layout9.cueKind == .layout(number: 9))
        #expect(RecordCueAction.nextFocus.cueKind == .focusNext)
        #expect(RecordCueAction.startContent1.cueKind == .contentStart(index: 0))
        #expect(RecordCueAction.startContent2.cueKind == .contentStart(index: 1))
        #expect(RecordCueAction.mark.cueKind == .mark)
        #expect(RecordCueAction.redoFromHere.cueKind == .redoFromHere)
        #expect(RecordCueAction.stop.cueKind == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func profileRoundTripsSupportsDisableResetAndDetectsConflicts() throws {
        var profile = RecordGlobalCueProfile()
        profile.set(nil, for: .redoFromHere)
        let customMark = RecordGlobalCueChord("k", [.control, .option, .shift])
        profile.set(customMark, for: .mark)
        #expect(profile.validationProblems().isEmpty)
        #expect(profile.binding(for: .redoFromHere) == nil)
        #expect(profile.binding(for: .mark) == customMark)

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(RecordGlobalCueProfile.self, from: data)
        #expect(decoded == profile)

        // Turning off enabled yields empty activeBindings while preserving customizations.
        var disabledProfile = decoded
        disabledProfile.enabled = false
        #expect(disabledProfile.activeBindings().isEmpty)
        #expect(disabledProfile.binding(for: .mark) == customMark)

        // Conflicts detected when two actions share one chord.
        var conflicting = RecordGlobalCueProfile()
        let layout1Chord = RecordCueAction.layout1.defaultChord
        #expect(conflicting.conflicts(for: layout1Chord, assigning: .mark) == [.layout1])
        conflicting.set(layout1Chord, for: .mark)
        #expect(!conflicting.validationProblems().isEmpty)

        // Plain unmodified or shift-only chords are rejected for global hotkeys.
        #expect(!RecordGlobalCueChord("m", []).isValid)
        #expect(!RecordGlobalCueChord("m", .shift).isValid)
        #expect(!RecordGlobalCueChord("escape", [.command, .option]).isValid)
        // Plain Command+Q/H/M/W system-critical chords are rejected.
        for key in ["q", "h", "m", "w"] {
            #expect(!RecordGlobalCueChord(key, .command).isValid)
        }
        #expect(RecordGlobalCueChord("m", [.control, .option]).isValid)

        // Reset restores defaults.
        conflicting.reset(.mark)
        #expect(conflicting.binding(for: .mark) == RecordCueAction.mark.defaultChord)
        #expect(conflicting.validationProblems().isEmpty)

        profile.resetAllBindings()
        #expect(profile.overrides.isEmpty)
        #expect(profile.binding(for: .redoFromHere) == RecordCueAction.redoFromHere.defaultChord)
    }
}
