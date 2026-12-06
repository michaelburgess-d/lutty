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

    @Test func selectedCommandsTargetTheSelectionOnlyWhenTheCurrentItemIsInIt() {
        #expect(LibrarySelection.targets(current: nil as String?, selection: ["a"]).isEmpty)
        #expect(LibrarySelection.targets(current: "a", selection: ["a", "b"]) == ["a", "b"])
        #expect(LibrarySelection.targets(current: "c", selection: ["a", "b"]) == ["c"])
        #expect(LibrarySelection.targets(current: "c", selection: []) == ["c"])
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
