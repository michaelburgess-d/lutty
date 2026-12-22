import AVFoundation
import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FailureTextTests {
    private func cocoa(_ code: Int, _ info: [String: Any] = [:]) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: code, userInfo: info)
    }

    // MARK: - What the person reads

    @Test func aFailureSaysWhatFailedWhatIsSafeAndWhy() {
        let failure = FailureText(doing: "save the project", unaffected: "Your edits are still open",
                                  error: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))
        #expect(failure.title == "Couldn’t save the project.")
        #expect(failure.message == "Your edits are still open. The disk is full. Free some space, then try again.")
        #expect(failure.text == "\(failure.title) \(failure.message)")
    }

    @Test func systemTextStaysInTheDetails() throws {
        let error = NSError(domain: "NSOSStatusErrorDomain", code: -50,
                            userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed. (OSStatus error -50.)"])
        let failure = FailureText(doing: "play the clip", error: error)
        #expect(failure.message == FailureText.unexplained)
        let details = try #require(failure.details)
        #expect(details.contains("-50"))
    }

    @Test func aKnownFileErrorNamesTheFile() {
        let missing = cocoa(NSFileReadNoSuchFileError, [NSFilePathErrorKey: "/Volumes/Card/Clip.mov"])
        #expect(FailureText.reason(for: missing)
            == "“Clip.mov” can’t be found. It may have been moved, renamed or deleted.")
        #expect(FailureText.reason(for: cocoa(NSFileWriteVolumeReadOnlyError)) == "The disk is read-only. Choose another place.")
    }

    @Test func theUnderlyingErrorExplainsAVagueOne() {
        let wrapped = cocoa(NSFileWriteUnknownError, [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)),
        ])
        #expect(FailureText.reason(for: wrapped)?.hasPrefix("The disk couldn’t read or write the file.") == true)
    }

    @Test func luttysOwnWordsAreKeptUnlessTheyQuoteTheSystem() {
        let own = LuttyError.message("The writer stopped")
        #expect(FailureText.reason(for: own) == "The writer stopped.")
        #expect(FailureText(doing: "export", error: own).details == nil)
        let quoting = LuttyError.message("Could not write it: The operation couldn’t be completed. (x error 5.)")
        #expect(FailureText.reason(for: quoting) == nil)
        #expect(FailureText.plainReason(for: quoting) == FailureText.unexplained)
    }

    @Test func onlySystemWordingReadsAsTechnical() {
        for text in ["Error Domain=X Code=3", "(OSStatus error -50.)", "Unexpectedly found nil.", "Bad address 0x1F"] {
            #expect(FailureText.readsAsTechnical(text), "\(text)")
        }
        for text in ["The disk is full.", "Export at 1080x1920.", "Vanilla is damaged.", "Shot 3 is too short."] {
            #expect(!FailureText.readsAsTechnical(text), "\(text)")
            #expect(FailureText.plain(text) == text)
        }
    }

    @Test func stoppingIsNotAFailure() {
        #expect(FailureText.isCancellation(CancellationError()))
        #expect(FailureText.isCancellation(cocoa(NSUserCancelledError)))
        #expect(!FailureText.isCancellation(cocoa(NSFileReadNoSuchFileError)))
    }

    // MARK: - Export outcomes

    @Test func anExportKeepsSystemTextOutOfItsRow() {
        let error = NSError(domain: "Encoder", code: 7,
                            userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed. (Encoder error 7.)"])
        let outcome = ExportJobOutcome.interrupted(by: error, cancelRequested: false,
                                                   destination: URL(filePath: "/Volumes/Card/Out.mp4"))
        #expect(outcome.state == .failed)
        #expect(outcome.detail == FailureText.unexplained)
        #expect(outcome.technicalDetail?.contains("Encoder 7") == true)
    }
}
