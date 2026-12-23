import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibrarySelectionTests {
    @Test func commandAndShiftClicksChangeTheSelection() {
        // (clicked, selected before, file on screen, selected after)
        for (clicked, selection, current, expected): (String, Set<String>, String?, Set<String>) in [
            // The first ⌘-click brings the file on screen with it, unless that is the file clicked.
            ("b", [], "a", ["a", "b"]),
            ("a", [], "a", ["a"]),
            ("b", [], nil, ["b"]),
            // Later clicks add or remove just the clicked file.
            ("c", ["a", "b"], "a", ["a", "b", "c"]),
            ("b", ["a", "b"], "a", ["a"]),
            ("c", ["b"], "a", ["b", "c"]),
        ] {
            #expect(LibrarySelection.commandClicking(clicked, in: selection, current: current) == expected,
                    "\(clicked) in \(selection.sorted()) with \(current ?? "nothing") on screen")
        }
        // (clicked, selected before, anchor, selected after)
        for (clicked, selection, anchor, expected): (String, Set<String>, String?, Set<String>) in [
            // ⇧ adds the files from the anchor in either direction, and never removes any.
            ("d", ["x"], "b", ["x", "b", "c", "d"]),
            ("a", ["c"], "c", ["a", "b", "c"]),
            ("c", ["c"], "c", ["c"]),
            // An anchor the filter hides, or none, adds just the clicked file.
            ("c", [], "hidden", ["c"]),
            ("c", ["c"], nil, ["c"]),
        ] {
            #expect(LibrarySelection.toggling(clicked, in: selection, shown: ["a", "b", "c", "d", "e"], anchor: anchor,
                                              extends: true) == expected,
                    "\(clicked) in \(selection.sorted()) from \(anchor ?? "nothing")")
        }
    }

    @Test func commandsAndMarksActOnTheRightFiles() {
        // A command from the menu acts on the selection, or on the file on screen when nothing is selected.
        #expect(LibrarySelection.targets(current: nil as String?, selection: []).isEmpty)
        #expect(LibrarySelection.targets(current: nil, selection: ["a"]) == ["a"])
        #expect(LibrarySelection.targets(current: "c", selection: ["a", "b"]) == ["a", "b"])
        #expect(LibrarySelection.targets(current: "c", selection: []) == ["c"])
        // One from a file's own menu acts on the selection only when the file is part of it.
        #expect(LibrarySelection.targets(clicked: "a", selection: ["a", "b"]) == ["a", "b"])
        #expect(LibrarySelection.targets(clicked: "c", selection: ["a", "b"]) == ["c"])

        // While culling at full size, a mark goes only to the file that can be seen.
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
