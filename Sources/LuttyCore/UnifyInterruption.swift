import Darwin
import Foundation

/// How an unfinished Unify render or export should be reported.
///
/// Something that may remain on disk is reported first, even when the user cancelled, so its location and
/// reason are never hidden behind "Cancelled". A file-system failure is reported with its reason even when a
/// cancellation was pending: cancellation did not cause it. Only a cancellation, or another failure while a
/// cancellation was pending, counts as cancelled.
public enum UnifyInterruption: Equatable, Sendable {
    /// Stopped before the movie was saved. Core removed only its own files and did not change the destination.
    case cancelled
    /// Failed before the movie was saved.
    case failed(String)
    /// An item may remain at `url`, or something moved aside is kept there, and the user should check it.
    case needsAttention(String, url: URL)

    public static func classify(_ error: Error, cancelRequested: Bool, destination: URL? = nil) -> UnifyInterruption {
        if let partial = error as? UnifyPartialPublication {
            return .needsAttention(partial.localizedDescription, url: partial.url)
        }
        if let recovery = error as? UnifyPublicationRecovery {
            return .needsAttention(recovery.localizedDescription, url: recovery.folder)
        }
        if let unconfirmed = error as? UnifyUnconfirmedPublication {
            return .needsAttention(unconfirmed.localizedDescription, url: unconfirmed.url)
        }
        if error is CancellationError { return .cancelled }
        if let reason = fileSystemReason(error) {
            let subject = destination.map { "Could not save \($0.lastPathComponent)" } ?? "Could not save the video"
            return .failed("\(subject): \(reason).")
        }
        return cancelRequested ? .cancelled : .failed(error.localizedDescription)
    }

    /// The operating system's reason for a POSIX or Cocoa file error, looking through underlying errors.
    static func fileSystemReason(_ error: Error) -> String? {
        var current: NSError? = error as NSError
        var depth = 0
        while let error = current, depth < 4 {
            if error.domain == NSPOSIXErrorDomain, error.code > 0 {
                return String(cString: strerror(Int32(error.code)))
            }
            if error.domain == NSCocoaErrorDomain, (NSFileErrorMinimum...NSFileErrorMaximum).contains(error.code),
               !(error.userInfo[NSUnderlyingErrorKey] is NSError) {
                return error.localizedFailureReason ?? error.localizedDescription
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return nil
    }
}
