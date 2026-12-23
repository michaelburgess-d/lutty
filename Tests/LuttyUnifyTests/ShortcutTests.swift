import Foundation
import LuttyCamera
@testable import LuttyCore
import LuttyTestSupport
import Testing
import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ShortcutTests {
    /// Every default key does one thing, also under the camera desk, and a clash the user makes is reported.
    @Test func allDefaultShortcutsHaveZeroUnintendedCollisions() {
        var profile = ShortcutProfile()
        #expect(profile.validationProblems().isEmpty)
        for action in ShortcutAction.allCases {
            for chord in profile.bindings(for: action) {
                #expect(chord.isValid && !chord.isReserved(for: action),
                        "\(action.rawValue) has invalid/reserved default \(chord.display)")
                let conflicts = profile.conflicts(for: chord, assigning: action)
                #expect(conflicts.isEmpty,
                        "\(action.rawValue) (\(chord.display)) conflicts with \(conflicts.map(\.rawValue))")
                #expect(profile.matching(chord, in: [action.scope(for: chord)]) == action,
                        "\(action.rawValue) (\(chord.display)) did not match in its own scope \(action.scope(for: chord))")
                // The camera desk covers the project and has its own keys. No default may get past it, or a key
                // would do one thing in the desk and another underneath, unseen.
                let key = DeskKey(code: .max, character: chord.key, command: chord.modifiers.contains(.command),
                                  shift: chord.modifiers.contains(.shift), option: chord.modifiers.contains(.option),
                                  control: chord.modifiers.contains(.control))
                #expect(!key.isForSystem, "\(action.title) would run under the desk with \(chord.display)")
            }
        }

        // The file commands and the camera keep the keys people know.
        let expected: [(ShortcutChord, ShortcutAction)] = [
            (.init("s", .command), .saveProject), (.init("s", [.command, .shift]), .saveProjectAs),
            (.init("s", [.command, .option]), .grabFrame), (.init("o", .command), .openFolder),
            (.init("w", .command), .closeProject), (.init("k", [.command, .shift]), .openCamera),
        ]
        for (chord, action) in expected {
            #expect(ShortcutAction.allCases.filter { profile.bindings(for: $0).contains(chord) } == [action],
                    "\(chord.display)")
        }

        // One key can serve scopes that are never active together. A clash in overlapping scopes is a problem.
        let arrow = ShortcutChord("left")
        #expect(profile.matching(arrow, in: [.picture, .crop, .asset]) == .cropLeft)
        #expect(profile.matching(arrow, in: [.media, .asset]) == .previousMedia)
        #expect(profile.conflicts(for: arrow, assigning: .resetPicture) == [.previousFrame, .cropLeft])
        #expect(profile.conflicts(for: arrow, assigning: .quickExport) == [.previousMedia, .previousFrame, .cropLeft])
        profile.set(arrow, for: .resetPicture)
        profile.set(.init("w", .command), for: .showHistory)
        // The arrow clashes twice, and only Close Project may use ⌘W.
        #expect(profile.validationProblems().count == 3)
        #expect(ShortcutChord("w", .command).isReserved(for: .showHistory))
        #expect(!ShortcutChord("w", .command).isReserved(for: .closeProject))
    }
}
