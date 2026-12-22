import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MenuBarPoliciesTests {
    private let old = URL(filePath: "/exports/old.jpg")
    private let new = URL(filePath: "/exports/new.jpg")
    private let cover = URL(filePath: "/exports/new-cover.jpg")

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
