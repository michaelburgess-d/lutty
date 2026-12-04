import Darwin
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StoragePublicationTests {
    @Test(arguments: [ENOSPC, EDQUOT])
    func stagingFailureKeepsErrnoAndPathWhenCancellationIsPending(code: Int32) throws {
        let parent = FileManager.default.temporaryDirectory
        let error = try #require(throws: UnifyPublicationFailure.self) {
            try UnifyPrivateFolder(in: parent, prefix: ".lutty-test-") { _, _ in
                errno = code
                return -1
            }
        }
        #expect(error.errnoCode == code)
        #expect(error.url.deletingLastPathComponent().path == parent.path)
        #expect(error.url.lastPathComponent.hasPrefix(".lutty-test-"))
        #expect(error.localizedDescription.contains(String(cString: strerror(code))))
        #expect(error.localizedDescription.contains(error.url.path))
        let outcome = ExportJobOutcome.interrupted(
            by: error, cancelRequested: true, destination: parent.appending(path: "out.mp4")
        )
        #expect(outcome.state == .failed && outcome.diskFull)
        #expect(outcome.detail == error.localizedDescription)
        #expect(outcome.remaining == nil)
    }
}
