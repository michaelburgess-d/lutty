import Foundation
import LuttyCore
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

    @Test func dismissingShowsTheOneBefore() throws {
        var board = FailureBoard()
        board.post(notice("save the project"))
        board.post(notice("add the files"))
        board.dismiss(try #require(board.current?.id))
        #expect(board.current?.failure.doing == "save the project")
    }

    @Test func theOldestGoWhenThereAreTooMany() {
        var board = FailureBoard()
        for index in 0...FailureBoard.limit { board.post(notice("open file \(index)")) }
        #expect(board.notices.count == FailureBoard.limit)
        #expect(!board.notices.contains { $0.failure.doing == "open file 0" })
    }

    // MARK: - Which status messages are results

    @Test func onlyFinishedSentencesAreResults() {
        #expect(StatusLine.result("Matched 3 items to Pier. Undo restores them all.") != nil)
        #expect(StatusLine.result("Queued 4 exports") != nil)
        #expect(StatusLine.result("Rendering…") == nil)
        #expect(StatusLine.result("Lavender.mp4") == nil)
        #expect(StatusLine.result(StatusLine.idle) == nil)
        #expect(StatusLine.result("Click the subject.", isToolHint: true) == nil)
    }
}
