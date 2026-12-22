import CoreGraphics
import Foundation
import LuttyCamera
@testable import LuttyCore
import LuttyTestSupport
import Testing
import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ShortcutTests {
    @Test func shortcutValidationChecksOverlappingScopesAndReservedKeys() {
        var profile = ShortcutProfile()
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

    /// One key, one command: Save As and Save Frame, and the Media menu's Open Folder, each keep their own.
    @Test func fileShortcutsHaveOneMeaning() {
        let profile = ShortcutProfile()
        func owners(_ chord: ShortcutChord) -> [ShortcutAction] {
            ShortcutAction.allCases.filter { profile.bindings(for: $0).contains(chord) }
        }
        #expect(owners(.init("s", [.command, .shift])) == [.saveProjectAs])
        #expect(owners(.init("s", [.command, .option])) == [.grabFrame])
        #expect(owners(.init("o", .command)) == [.openFolder])
        #expect(owners(.init("w", .command)) == [.closeProject])
        #expect(profile.matching(.init("s", .command), in: [.video, .asset]) == .saveProject)
    }

    /// The camera desk covers the project and has its own keys. No default of the project's may get past it, or a key
    /// would do one thing in the desk and another underneath, unseen.
    @Test func theCameraDeskLetsNoProjectShortcutThrough() {
        for action in ShortcutAction.allCases {
            for chord in action.defaults {
                let key = DeskKey(code: .max, character: chord.key, command: chord.modifiers.contains(.command),
                                  shift: chord.modifiers.contains(.shift), option: chord.modifiers.contains(.option),
                                  control: chord.modifiers.contains(.control))
                #expect(!key.isForSystem, "\(action.title) would run under the desk with \(chord.display)")
            }
        }
        let owners = ShortcutAction.allCases.filter { $0.defaults.contains(ShortcutChord("k", [.command, .shift])) }
        #expect(owners == [.openCamera])
    }

    /// Data-driven property test: zero unintended collisions via `ShortcutScope.canOverlap` across EVERY
    /// `ShortcutAction.allCases` in both the legacy scheme (v1) and current scheme (v2).
    @Test func allDefaultShortcutsHaveZeroUnintendedCollisions() {
        for scheme in [1, ShortcutProfile.currentSchemeVersion] {
            let profile = ShortcutProfile(schemeVersion: scheme)
            #expect(profile.validationProblems().isEmpty, "Scheme \(scheme) has validation problems")
            for action in ShortcutAction.allCases {
                for chord in profile.bindings(for: action) {
                    #expect(chord.isValid && !chord.isReserved(for: action),
                            "Scheme \(scheme) \(action.rawValue) has invalid/reserved default \(chord.display)")
                    let conflicts = profile.conflicts(for: chord, assigning: action)
                    #expect(conflicts.isEmpty,
                            "Scheme \(scheme) \(action.rawValue) (\(chord.display)) conflicts with \(conflicts.map(\.rawValue))")
                    #expect(profile.matching(chord, in: [action.scope(for: chord)]) == action,
                            "Scheme \(scheme) \(action.rawValue) (\(chord.display)) did not match in its own scope \(action.scope(for: chord))")
                }
            }
        }
    }
}
