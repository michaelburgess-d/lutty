import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MenuBarPoliciesTests {
    private let old = URL(filePath: "/exports/old.jpg")
    private let new = URL(filePath: "/exports/new.jpg")
    private let cover = URL(filePath: "/exports/new-cover.jpg")

    // MARK: Dropped files

    @Test func onlyDroppedFilesThatLoadedAreUsed() {
        let open = URL(filePath: "/photos/open.jpg")
        let dropped = URL(filePath: "/photos/sub/../dropped.jpg")
        let library = [open, URL(filePath: "/photos/dropped.jpg")]
        #expect(DroppedMedia.loaded([dropped, dropped], in: library) == [library[1]])
    }

    @Test func aFailedOrFolderDropGivesNoFiles() {
        let open = URL(filePath: "/photos/open.jpg")
        #expect(DroppedMedia.loaded([URL(filePath: "/photos/broken.jpg")], in: [open]).isEmpty)
        #expect(DroppedMedia.loaded([URL(filePath: "/photos", directoryHint: .isDirectory)], in: [open]).isEmpty)
        #expect(DroppedMedia.nothingLoadedMessage(folder: "Trip", action: "Quick Export").contains("Trip"))
        #expect(!DroppedMedia.nothingLoadedMessage(folder: nil, action: "Enhance").contains("folder"))
    }

    @Test func filesThatDidNotLoadAreNamed() {
        let open = URL(filePath: "/photos/open.jpg")
        let broken = URL(filePath: "/photos/broken.jpg"), other = URL(filePath: "/photos/other.mov")
        #expect(DroppedMedia.missing([open, broken, broken], in: [open]) == [broken])
        #expect(DroppedMedia.missingMessage([], action: "Enhance") == nil)
        #expect(DroppedMedia.missingMessage([broken], action: "Enhance")
            == "Enhance left out broken.jpg, because Lutty couldn’t open it.")
        #expect(DroppedMedia.missingMessage([broken, other], action: "Enhance")
            == "Enhance left out broken.jpg and 1 other file, because Lutty couldn’t open them.")
    }

    // MARK: Share

    @Test func anOlderExportIsNeverShared() {
        let earlier = UUID()
        let watch = QuickShareWatch(earlier: [earlier])
        #expect(watch.answer(for: [.init(id: earlier, state: .finished, outputs: [old])]) == .notStarted)
        // An older export still running isn't this one either.
        #expect(watch.answer(for: [.init(id: earlier, state: .running)]) == .notStarted)
    }

    @Test func sharesWhatThisPressExportedOnceAllOfItIsDone() {
        let earlier = UUID(), first = UUID(), second = UUID()
        let watch = QuickShareWatch(earlier: [earlier])
        let before = QuickShareWatch.Job(id: earlier, state: .finished, outputs: [old])
        #expect(watch.answer(for: [before, .init(id: first, state: .finished, outputs: [new]),
                                   .init(id: second, state: .running)]) == .running)
        #expect(watch.answer(for: [before, .init(id: first, state: .finished, outputs: [new, cover]),
                                   .init(id: second, state: .finished, outputs: [new])]) == .share([new, cover]))
    }

    @Test func aFailedExportSharesNothing() {
        let watch = QuickShareWatch(earlier: [])
        #expect(watch.answer(for: [.init(id: UUID(), state: .stopped)]) == .unfinished)
        #expect(watch.answer(for: [.init(id: UUID(), state: .finished)]) == .unfinished)
    }

    @Test func anExportStartedLaterIsLeftAlone() {
        let mine = UUID(), later = UUID()
        var watch = QuickShareWatch(earlier: [])
        watch.settle(on: [])
        watch.settle(on: [.init(id: mine, state: .running)])
        watch.settle(on: [.init(id: mine, state: .running), .init(id: later, state: .running)])
        let done = QuickShareWatch.Job(id: mine, state: .finished, outputs: [new])
        let answer = watch.answer(for: [done, .init(id: later, state: .running)])
        #expect(answer == .share([new]))
        // Dismissed from Activity before it finished.
        #expect(watch.answer(for: [.init(id: later, state: .running)]) == .unfinished)
    }
}
