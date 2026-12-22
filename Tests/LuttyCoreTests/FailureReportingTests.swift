import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

/// How the app tells someone that an action failed: the words, the notices that stay up and what is spoken.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FailureReportingTests {
    @Test func aFailureSaysWhatFailedWhatIsSafeAndWhy() throws {
        func cocoa(_ code: Int, _ info: [String: Any] = [:]) -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: code, userInfo: info)
        }
        let system = "The operation couldn’t be completed. (OSStatus error -50.)"
        let unhelpful = NSError(domain: "NSOSStatusErrorDomain", code: -50, userInfo: [NSLocalizedDescriptionKey: system])
        let underlying = cocoa(NSFileWriteUnknownError, [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))])
        // The reason someone reads, and the technical text kept in the details.
        let rows: [(name: String, error: any Error, reason: String, details: String?)] = [
            ("full disk", NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
             "The disk is full. Free some space, then try again.", "\(ENOSPC)"),
            ("missing file", cocoa(NSFileReadNoSuchFileError, [NSFilePathErrorKey: "/Volumes/Card/Clip.mov"]),
             "“Clip.mov” can’t be found. It may have been moved, renamed or deleted.", "/Volumes/Card/Clip.mov"),
            ("read-only disk", cocoa(NSFileWriteVolumeReadOnlyError),
             "The disk is read-only. Choose another place.", "\(NSFileWriteVolumeReadOnlyError)"),
            ("vague error with a clear cause", underlying,
             "The disk couldn’t read or write the file. Check that it is connected and working.", "\(EIO)"),
            ("system text", unhelpful, FailureText.unexplained, "-50"),
            ("Lutty’s own words", LuttyError.message("The writer stopped"), "The writer stopped.", nil),
            ("Lutty quoting the system", LuttyError.message("Could not write it: \(system)"), FailureText.unexplained, "-50"),
        ]
        for row in rows {
            let failure = FailureText(doing: "save the project", unaffected: "Your edits are still open", error: row.error)
            #expect(failure.title == "Couldn’t save the project.", "\(row.name)")
            #expect(failure.message == "Your edits are still open. \(row.reason)", "\(row.name)")
            #expect(failure.text == "\(failure.title) \(failure.message)", "\(row.name)")
            if let details = row.details {
                #expect(failure.details?.contains(details) == true, "\(row.name)")
            } else {
                #expect(failure.details == nil, "\(row.name)")
            }
        }

        // An export keeps the system text out of its row too.
        let outcome = ExportJobOutcome.interrupted(by: unhelpful, cancelRequested: false,
                                                   destination: URL(filePath: "/Volumes/Card/Out.mp4"))
        #expect(outcome.state == .failed)
        #expect(outcome.detail == FailureText.unexplained)
        #expect(outcome.technicalDetail?.contains("-50") == true)
    }

    @Test func successClearsOnlyItsOwnFailure() {
        func notice(_ doing: String, _ reason: String = "The disk is full.") -> FailureNotice {
            FailureNotice(failure: FailureText(doing: doing, reason: reason))
        }
        var board = FailureBoard()
        let first = board.post(notice("save the project"))
        board.post(notice("add the files"))
        // The same failure again counts up and comes back to the front.
        let repeated = board.post(notice("save the project"))
        #expect(repeated.id == first.id && repeated.count == 2)
        #expect(board.current?.id == first.id)
        // A new reason replaces the old one.
        board.post(notice("save the project", "The disk is read-only."))
        #expect(board.current?.failure.message == "The disk is read-only.")
        #expect(board.current?.count == 1)
        #expect(board.notices.count == 2)

        let cleared = board.resolve("add the files")
        let again = board.resolve("add the files")
        #expect(cleared && !again)
        #expect(board.notices.map(\.failure.doing) == ["save the project"])
    }

    @Test func aBurstKeepsTheNewestMessagesAndNeverDropsAFailureForNews() {
        var queue = AnnouncementQueue()
        queue.add("Export failed", urgent: true)
        for index in 1...5 { queue.add("Step \(index)") }
        #expect(queue.take()?.text == "Export failed. Step 4. Step 5.")
    }
}
