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

    /// The grid of Style & Send, whose choices change what is selected, or all of it.
    private func finishingChangesWhatIsSelected() {
        let photos = Array(1...10)
        var selection = FinishSelection<Int>()
        #expect(selection.targets(in: photos) == photos)
        selection.move(1, in: photos)
        #expect(selection.targets(in: photos) == [1])
        // Four in a row: down twice reaches the last, short row, and no further.
        for expected in [5, 9, 9] {
            selection.move(4, in: photos)
            #expect(selection.current == expected)
        }
        selection.select(7)
        selection.move(4, in: photos)
        #expect(selection.current == 10)
        selection.move(-4, extending: true, in: photos)
        #expect(selection.targets(in: photos) == [6, 7, 8, 9, 10])
        selection.toggle(8)
        #expect(selection.targets(in: photos) == [6, 7, 9, 10])
        // Leaving one out goes on to the next one, and never widens a choice to all of them.
        selection.select(3)
        selection.settle(in: photos.filter { $0 != 3 }, before: photos)
        #expect(selection.current == 4 && selection.targets(in: photos) == [4])
        selection.select(10)
        selection.settle(in: photos.filter { $0 != 10 }, before: photos)
        #expect(selection.targets(in: photos) == [9])

        // The first one selected leads, however the others are added, until it is left out.
        selection.select(2)
        selection.toggle(5)
        #expect(selection.lead == 2)
        selection.extend(to: 7, in: photos)
        #expect(selection.lead == 5)
        selection.toggle(5)
        selection.toggle(5)
        #expect(selection.lead == nil && selection.selected == [5, 6, 7])

        // Match Light leaves other light alone, and guesses nothing.
        let noon = Date(timeIntervalSinceReferenceDate: 0), sunset = FinishScene(date: noon, brightness: 10, camera: "A")
        for (hours, brightness, camera, isSame): (Double?, Double?, String?, Bool) in [
            (1, 11.5, "A", true), (1, 5, "A", false), (3, 10, "A", false), (nil, 9, "A", true),
            // Another camera's clock can be hours out.
            (3, 10, "B", true), (24, 10, "B", false),
            (1, nil, "A", true), (1, nil, "B", false), (nil, nil, "A", false),
        ] {
            let other = FinishScene(date: hours.map { noon.addingTimeInterval($0 * 3600) }, brightness: brightness, camera: camera)
            #expect(sunset.isSameLight(as: other) == isSame && other.isSameLight(as: sunset) == isSame,
                    "\(hours ?? -1) h, \(brightness ?? -1) stops, \(camera ?? "no camera")")
        }
        // Two files that say neither are not from one camera.
        #expect(!FinishScene(date: noon).isSameLight(as: FinishScene(date: noon)))

        // Moving keeps the files together and in their own order, and stops at the ends.
        for (step, moving, expected): (FinishReorder, Set<Int>, [Int]) in [
            (.earlier, [3], [1, 3, 2, 4, 5]), (.earlier, [1, 2], [1, 2, 3, 4, 5]), (.earlier, [3, 5], [1, 3, 5, 2, 4]),
            (.later, [2, 3], [1, 4, 2, 3, 5]), (.later, [5], [1, 2, 3, 4, 5]), (.later, [1, 3], [2, 4, 1, 3, 5]),
            (.first, [2, 4], [2, 4, 1, 3, 5]),
        ] {
            #expect(step.applied(to: Array(1...5), moving: moving) == expected, "\(step) \(moving.sorted())")
        }
        // Dropped files take the place of the one they are dropped on, from either side.
        for (moving, target, expected): (Set<Int>, Int, [Int]) in [
            ([1], 5, [2, 3, 4, 5, 1]), ([5], 1, [5, 1, 2, 3, 4]), ([1, 2], 4, [3, 4, 1, 2, 5]), ([2, 3], 3, [1, 2, 3, 4, 5]),
        ] {
            #expect(FinishReorder.dropping(moving, on: target, in: Array(1...5)) == expected, "\(moving.sorted()) on \(target)")
        }

        // What is on screen comes first, then crops that wait, and slow work never fills every slot.
        let needs: [FinishQueue.Need<Int>] = [.init(1, .check), .init(2, .exact), .init(3, .redraw), .init(9, .quick, isAwaited: true), .init(5, .quick)]
        func next(_ visible: Set<Int>, heavy: Bool = true) -> Int? {
            FinishQueue.next(needs, visible: visible, near: FinishQueue.near(visible, in: photos), heavy: heavy)?.id
        }
        #expect(next([1, 2, 3]) == 3 && next([1, 2]) == 9 && next([5, 3]) == 3)
        // An empty tile is developed before the ones after it have been looked at.
        let blank: [FinishQueue.Need<Int>] = [.init(1, .exact, isBlank: true), .init(2, .quick)]
        #expect(FinishQueue.next(blank, visible: [1, 2], near: [], heavy: true)?.id == 1)
        #expect(FinishQueue.next(Array(needs.prefix(2)), visible: [2], near: [], heavy: false) == nil)
        #expect(FinishQueue.next(Array(needs.prefix(2)), visible: [1, 2], near: [], heavy: true)?.id == 2)
    }

    /// Files and a Reel sent together are told about once, when both have ended.
    @Test func oneNoticeTellsWhatWasExported() {
        let made = FinishReport.Count(asked: 3, done: 3), none = FinishReport.Count(asked: 3)
        let full = ExportRunReport.Failure(file: "a.jpg", reason: "The disk is full")
        for (report, outcome): (FinishReport, ExportRunReport.Outcome?) in [
            (.init(files: made, reel: .running), nil),
            (.init(files: .init(asked: 3, done: 2, running: 1), reel: .made), nil),
            (.init(files: made, slides: made, reel: .made), .done),
            (.init(files: made, reel: .stopped), .partly),
            (.init(files: none, reel: .made), .partly),
            (.init(files: none, reel: .failed("It can’t be read.")), .failed),
            (.init(files: none, reel: .stopped), .cancelled),
        ] {
            #expect(report.outcome == outcome, "\(report)")
        }
        // It names what was made and what was not.
        let mixed = FinishReport(files: .init(asked: 3, done: 1), slides: made, failures: [full], reel: .failed("No shots"))
        #expect(mixed.title(.photos) == "Exported 1 of 3 photos and a carousel")
        #expect(mixed.detail == "a.jpg failed: The disk is full. 1 file was stopped. The Reel failed: No shots.")
    }

    @Test func commandsAndMarksActOnTheRightFiles() {
        finishingChangesWhatIsSelected()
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
        #expect(LibrarySelection.markStatus(.reject, changed: 20) == "Rejected 20 files. Press ⌘Z to undo.")
        #expect(LibrarySelection.markStatus(.unmarked, changed: 2)
                == "Cleared the stars on 2 files. Press ⌘Z to undo.")
        #expect(LibrarySelection.markStatus(.pick, changed: 1) == "Five stars")
    }
}
