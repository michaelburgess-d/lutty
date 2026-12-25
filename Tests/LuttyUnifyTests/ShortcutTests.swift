import Foundation
import LuttyCamera
@testable import LuttyCore
import LuttyTestSupport
import Testing
import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ShortcutTests {
    /// Every default key does one thing, also under the camera desk, and a clash the user makes is reported.
    @Test func allDefaultShortcutsHaveZeroUnintendedCollisions() throws {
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
                // The finishing screen covers it in the same way.
                let finish = FinishKey(code: .max, character: chord.key, command: key.command, shift: key.shift, option: key.option,
                                       control: key.control)
                #expect(!finish.isForSystem, "\(action.title) would run under Style & Send with \(chord.display)")
            }
        }
        // Every key of the finishing screen does what its table says, and none is there twice.
        let finishChords = FinishKey.list.flatMap(\.chords)
        #expect(Set(finishChords).count == finishChords.count && Set(FinishKey.list.map(\.id)).count == FinishKey.list.count)
        for (key, action): (FinishKey, FinishCommand) in [
            (.init(code: 36, character: "\r"), .main), (.init(code: 76, character: "\u{3}"), .main),
            (.init(code: 49, character: " "), .large), (.init(code: 53), .back),
            (.init(code: 124, shift: true), .move(.right, extending: true)), (.init(code: 0, character: "a"), .auto),
            (.init(code: 0, character: "a", command: true), .selectAll), (.init(code: 6, character: "z", command: true, shift: true), .redo),
            (.init(code: 7, character: "x"), .remove), (.init(code: 14, character: "e"), .openInEditor),
            (.init(code: 18, character: "1"), .make(.files)), (.init(code: 19, character: "2"), .make(.carousel)),
            (.init(code: 20, character: "3"), .make(.reel)), (.init(code: 36, character: "\r", shift: true), .exportSelected),
            (.init(code: 15, character: "r"), .openReel), (.init(code: 46, character: "m"), .matchLight),
            (.init(code: 123, option: true), .reorder(.earlier)), (.init(code: 124, option: true), .reorder(.later)),
            (.init(code: 123, shift: true, option: true), .reorder(.first)),
        ] {
            #expect(key.action == action)
        }
        #expect(FinishKey(code: 36, character: "\r", command: true).action == nil && FinishKey(code: 7, character: "x", command: true).action == nil)

        // `?` opens the guide on both, so neither has another use for it.
        for shift in [false, true] {
            #expect(FinishKey(code: 44, character: "?", shift: shift).action == nil)
            for screen: DeskScreen in [.connect, .pick, .shoot, .needsRemote, .webcam(deviceID: "1"), .transferOnly] {
                #expect(DeskKey(code: 44, character: "?", shift: shift).command(on: screen) == nil)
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

        // Only the guide has `?`, wherever the person is.
        let question = ShortcutChord("?")
        #expect(ShortcutAction.allCases.filter { profile.bindings(for: $0).contains(question) } == [.showShortcuts])
        #expect(FixedKey.allCases.allSatisfy { !$0.chords.contains(question) })

        // The current mode wins, then the tab, then the whole app.
        let arrow = ShortcutChord("left")
        #expect(profile.matching(arrow, in: [.playback, .media, .picture, .crop]) == .cropLeft)
        #expect(profile.matching(arrow, in: [.playback, .media]) == .previousMedia)
        #expect(profile.matching(arrow, in: [.playback]) == .previousFrame)

        // So a tab may hide a wider key, and only commands as narrow as each other clash.
        #expect(profile.conflicts(for: arrow, assigning: .resetPicture).isEmpty)
        #expect(profile.hidden(by: .resetPicture, using: arrow) == [.previousFrame])
        #expect(profile.hiding(.resetPicture, using: arrow) == [.cropLeft])
        #expect(profile.conflicts(for: arrow, assigning: .quickExport) == [.previousFrame])

        // A key someone chose survives a default that clashes with it, and comes back from disk as it was.
        profile.set(arrow, for: .quickExport)
        profile.set(.init("z"), for: .enhance)
        let loaded = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(profile))
        #expect(loaded == profile && loaded.validationProblems().isEmpty)
        #expect(loaded.bindings(for: .quickExport) == [arrow] && loaded.bindings(for: .previousFrame) == [.init(",")])
        #expect(loaded.bindings(for: .enhance) == [.init("z")] && loaded.bindings(for: .toggleZoom).isEmpty)

        // Two chosen keys that clash are a problem for each, and only Close Project may use ⌘W.
        profile.set(arrow, for: .previousFrame)
        profile.set(.init("w", .command), for: .showHistory)
        #expect(profile.validationProblems().count == 3)
        #expect(ShortcutChord("w", .command).isReserved(for: .showHistory))
        #expect(!ShortcutChord("w", .command).isReserved(for: .closeProject))
    }
}
