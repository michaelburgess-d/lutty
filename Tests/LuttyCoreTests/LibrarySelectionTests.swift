import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibrarySelectionTests {
    @Test func everyTabButUnifyChoosesInTheTray() {
        #expect(TraySelectorRole.allCases == [.choose, .storyboardMembership, .compositeSources, .recordAttachments])
        for page in ["media", "looks", "picture", "audio", "text", "export", "batch", "generation", "automation",
                     "workflows", "settings", "help", "updates"] {
            #expect(TraySelectorRole(page: page) == .choose, "\(page)")
        }
        #expect(TraySelectorRole(page: "unify") == .storyboardMembership)
        #expect(TraySelectorRole(page: "record") == .recordAttachments)
        #expect(TraySelectorRole(page: "record", recordSection: .capture) == .recordAttachments)
        #expect(TraySelectorRole(page: "record", recordSection: .stream) == .recordAttachments)
        #expect(TraySelectorRole(page: "record", recordSection: .composite) == .compositeSources)
    }

    @Test func filterMatchesSearchKindAndMark() {
        let none = LibraryFilter()
        #expect(!none.isActive)
        #expect(none.matches(name: "Beach.MOV", isVideo: true, mark: .reject))

        let videos = LibraryFilter(kind: .video)
        #expect(videos.isActive)
        #expect(videos.matches(name: "Beach.MOV", isVideo: true, mark: .unmarked))
        #expect(!videos.matches(name: "Beach.JPG", isVideo: false, mark: .unmarked))
        #expect(LibraryFilter(kind: .still).matches(name: "Beach.JPG", isVideo: false, mark: .unmarked))

        let search = LibraryFilter(search: "beach")
        #expect(search.isActive)
        #expect(search.matches(name: "Big-BEACH-2.jpg", isVideo: false, mark: .unmarked))
        #expect(!search.matches(name: "Forest.jpg", isVideo: false, mark: .unmarked))

        let picks = LibraryFilter(mark: .pick)
        #expect(picks.isActive)
        #expect(picks.matches(name: "a.jpg", isVideo: false, mark: .pick))
        #expect(!picks.matches(name: "a.jpg", isVideo: false, mark: .unmarked))
        #expect(LibraryFilter(mark: .unmarked).matches(name: "a.jpg", isVideo: false, mark: .unmarked))

        let all = LibraryFilter(search: "a", kind: .video, mark: .reject)
        #expect(all.matches(name: "a.mov", isVideo: true, mark: .reject))
        #expect(!all.matches(name: "a.mov", isVideo: true, mark: .pick))
    }

    @Test func filterSummaryNamesWhatIsOn() {
        #expect(LibraryFilter.summary(kind: "Photos", mark: "Pick", searching: false, others: 0, shown: 12, total: 240)
                == "Photos · Pick · 12 of 240")
        #expect(LibraryFilter.summary(kind: nil, mark: nil, searching: true, others: 2, shown: 3, total: 9)
                == "Search · 2 more · 3 of 9")
    }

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

    @Test func titlesNameTheSourceAndTheCount() {
        #expect(LibrarySelection.title("Reject", count: 1) == "Reject")
        #expect(LibrarySelection.title("Reject", count: 20) == "Reject 20 Files")
        #expect(LibrarySelection.title("Reject", count: 1, includesCurrent: false) == "Reject 1 Selected File")
        #expect(LibrarySelection.pasteTitle(source: "Lavender", count: 3)
                == "Paste Edits from Lavender onto 3 Files")
        #expect(LibrarySelection.pasteTitle(source: "Lavender", count: 1) == "Paste Edits from Lavender")
        #expect(LibrarySelection.pasteTitle(source: nil, count: 3) == "Paste Edits onto 3 Files")
        #expect(LibrarySelection.pasteTitle(source: nil, count: 1, includesCurrent: false)
                == "Paste Edits onto 1 Selected File")
        let long = LibrarySelection.shortened("Lavender fields at sunrise near Valensole 0412")
        #expect(long.count == 28 && long.hasPrefix("Lavender") && long.hasSuffix("0412"))
    }

    @Test func orderAndCountsIncludeItemsTheFilterHides() {
        let library = ["a", "b", "c", "d", "e"]
        let shown = ["d", "b", "a"]
        let selection: Set = ["a", "c", "d", "e"]
        #expect(LibrarySelection.ordered(selection, shown: shown, library: library) == ["d", "a", "c", "e"])
        #expect(LibrarySelection.hiddenCount(selection, shown: shown) == 2)
        #expect(LibrarySelection.hiddenCount(selection, shown: library) == 0)
        #expect(LibrarySelection.summary(selected: 0, hidden: 0) == "None selected")
        #expect(LibrarySelection.summary(selected: 12, hidden: 0) == "12 selected")
        #expect(LibrarySelection.summary(selected: 12, hidden: 3) == "12 selected (3 hidden by filters)")
    }
}
