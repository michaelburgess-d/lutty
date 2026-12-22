import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibrarySelectionTests {
    @Test func commandTogglesAndShiftAddsTheShownRange() {
        let shown = ["a", "b", "c", "d", "e"]
        #expect(LibrarySelection.toggling("b", in: [], shown: shown, anchor: nil, extends: false) == ["b"])
        #expect(LibrarySelection.toggling("b", in: ["b", "x"], shown: shown, anchor: nil, extends: false) == ["x"])
        // Shift adds from the anchor in either direction, keeps other selected items and never removes.
        #expect(LibrarySelection.toggling("d", in: ["x"], shown: shown, anchor: "b", extends: true)
                == ["x", "b", "c", "d"])
        #expect(LibrarySelection.toggling("a", in: ["c"], shown: shown, anchor: "c", extends: true) == ["a", "b", "c"])
        #expect(LibrarySelection.toggling("c", in: ["c"], shown: shown, anchor: "c", extends: true) == ["c"])
        // An anchor the filter hides, or none, adds just the clicked item.
        #expect(LibrarySelection.toggling("c", in: [], shown: shown, anchor: "hidden", extends: true) == ["c"])
        #expect(LibrarySelection.toggling("c", in: ["c"], shown: shown, anchor: nil, extends: true) == ["c"])
    }

    @Test func theFirstCommandClickBringsTheFileOnScreen() {
        #expect(LibrarySelection.commandClicking("b", in: [], current: "a") == ["a", "b"])
        #expect(LibrarySelection.commandClicking("c", in: ["a", "b"], current: "a") == ["a", "b", "c"])
        #expect(LibrarySelection.commandClicking("b", in: ["a", "b"], current: "a") == ["a"])
        // Clicking the file on screen, or having none, selects the clicked file alone.
        #expect(LibrarySelection.commandClicking("a", in: [], current: "a") == ["a"])
        #expect(LibrarySelection.commandClicking("b", in: [], current: nil) == ["b"])
        // A later click never adds the file on screen by itself.
        #expect(LibrarySelection.commandClicking("c", in: ["b"], current: "a") == ["b", "c"])
    }

    @Test func commandsActOnTheSelectionOrTheFileOnScreen() {
        #expect(LibrarySelection.targets(current: nil as String?, selection: []).isEmpty)
        #expect(LibrarySelection.targets(current: nil, selection: ["a"]) == ["a"])
        #expect(LibrarySelection.targets(current: "a", selection: ["a", "b"]) == ["a", "b"])
        #expect(LibrarySelection.targets(current: "c", selection: ["a", "b"]) == ["a", "b"])
        #expect(LibrarySelection.targets(current: "c", selection: []) == ["c"])
        #expect(LibrarySelection.targets(clicked: "a", selection: ["a", "b"]) == ["a", "b"])
        #expect(LibrarySelection.targets(clicked: "c", selection: ["a", "b"]) == ["c"])
    }

    @Test func marksWithTwentySelectedAndAnotherFileOnScreen() {
        let selection = Set((1...20).map { "file\($0)" })
        #expect(LibrarySelection.markTargets(current: "other", selection: selection, cullingFullSize: false)
                == selection)
        #expect(LibrarySelection.markTargets(current: "other", selection: selection, cullingFullSize: true)
                == ["other"])
        #expect(LibrarySelection.markTargets(current: "file1", selection: selection, cullingFullSize: true)
                == ["file1"])
        #expect(LibrarySelection.markTargets(current: nil, selection: selection, cullingFullSize: true).isEmpty)
        #expect(LibrarySelection.markStatus(.reject, changed: 20) == "Marked 20 files Reject. Press ⌘Z to undo.")
        #expect(LibrarySelection.markStatus(.unmarked, changed: 2)
                == "Cleared the marks on 2 files. Press ⌘Z to undo.")
        #expect(LibrarySelection.markStatus(.pick, changed: 1) == "Marked Pick")
    }
}
