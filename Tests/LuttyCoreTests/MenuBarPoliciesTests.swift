import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MenuBarPoliciesTests {
    @Test("Share offers only what this press exported, once all of it is done")
    func sharesWhatThisPressExportedOnceAllOfItIsDone() {
        let old = URL(filePath: "/exports/old.jpg")
        let new = URL(filePath: "/exports/new.jpg")
        let cover = URL(filePath: "/exports/new-cover.jpg")
        let earlier = UUID(), first = UUID(), second = UUID()
        let watch = QuickShareWatch(earlier: [earlier])
        let before = QuickShareWatch.Job(id: earlier, state: .finished, outputs: [old])

        // An older export is never shared, whether it is done or still running.
        #expect(watch.answer(for: [before]) == .notStarted)
        #expect(watch.answer(for: [.init(id: earlier, state: .running)]) == .notStarted)

        #expect(watch.answer(for: [before, .init(id: first, state: .finished, outputs: [new]),
                                   .init(id: second, state: .running)]) == .running)
        #expect(watch.answer(for: [before, .init(id: first, state: .finished, outputs: [new, cover]),
                                   .init(id: second, state: .finished, outputs: [new])]) == .share([new, cover]))

        // A stopped export, or one with no files, shares nothing.
        #expect(watch.answer(for: [before, .init(id: first, state: .stopped)]) == .unfinished)
        #expect(watch.answer(for: [before, .init(id: first, state: .finished)]) == .unfinished)

        // Once this press's exports are known, one started later is left alone.
        var settled = QuickShareWatch(earlier: [])
        settled.settle(on: [])
        settled.settle(on: [.init(id: first, state: .running)])
        settled.settle(on: [.init(id: first, state: .running), .init(id: second, state: .running)])
        #expect(settled.answer(for: [.init(id: first, state: .finished, outputs: [new]),
                                     .init(id: second, state: .running)]) == .share([new]))
        // Dismissed from Activity before it finished.
        #expect(settled.answer(for: [.init(id: second, state: .running)]) == .unfinished)
    }
}
