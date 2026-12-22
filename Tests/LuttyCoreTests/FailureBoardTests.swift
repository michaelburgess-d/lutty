import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FailureBoardTests {
    private func notice(_ doing: String, _ reason: String = "The disk is full.") -> FailureNotice {
        FailureNotice(failure: FailureText(doing: doing, reason: reason))
    }

    @Test func theSameFailureCountsUpAndComesBackToTheFront() {
        var board = FailureBoard()
        let first = board.post(notice("save the project"))
        board.post(notice("add the files"))
        let repeated = board.post(notice("save the project"))
        #expect(repeated.id == first.id)
        #expect(repeated.count == 2)
        #expect(board.current?.id == first.id)
        #expect(board.notices.count == 2)
    }

    @Test func anActionThatFailsDifferentlyReplacesItsEntry() {
        var board = FailureBoard()
        board.post(notice("save the project"))
        board.post(notice("save the project", "The disk is read-only."))
        #expect(board.notices.count == 1)
        #expect(board.current?.count == 1)
        #expect(board.current?.failure.message == "The disk is read-only.")
    }

    @Test func successClearsOnlyItsOwnFailure() {
        var board = FailureBoard()
        board.post(notice("save the project"))
        board.post(notice("add the files"))
        let cleared = board.resolve("add the files")
        let again = board.resolve("add the files")
        #expect(cleared)
        #expect(!again)
        #expect(board.notices.map(\.failure.doing) == ["save the project"])
    }

    // MARK: - Activity

    private struct Row: RecordedFailure, Equatable {
        var id: Int
        var failedAction: String?
        var isProblem = false
        var isSettled = false
    }
}
