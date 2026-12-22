import AVFoundation
import Darwin
import Foundation
import LuttyFoundation
import os

/// Turns an error into words for the person: "Couldn’t save the project. Your edits are still open. The disk is full."
///
/// `title` says what failed, `message` what is unaffected and why, and `details` keeps the technical text for the
/// Details disclosure in Activity. System text never reaches `title` or `message`.
package struct FailureText: Equatable, Sendable {
    /// What Lutty was doing, as in "save the project". It names the action, so a repeat replaces the earlier failure
    /// and a success clears it.
    package let doing: String
    package let title: String
    package let message: String
    /// The technical reason, or nil when `message` already says everything there is to say.
    package let details: String?

    /// `unaffected` says what is safe, as in "Nothing was changed." Give it only when the code shows it is true.
    package init(doing: String, unaffected: String? = nil, error: any Error) {
        let reason = Self.reason(for: error)
        self.init(doing: doing, unaffected: unaffected, reason: reason ?? Self.unexplained,
                  details: Self.technicalDetails(for: error, explained: reason != nil))
    }

    /// For a failure without an error. `reason` is a whole sentence in plain words.
    package init(doing: String, unaffected: String? = nil, reason: String, details: String? = nil) {
        self.doing = doing
        title = "Couldn’t \(doing)."
        message = [unaffected, reason]
            .compactMap { $0.flatMap(Self.sentence) }
            .joined(separator: " ")
        self.details = details
    }

    /// Everything in one line, for places that show only text.
    package var text: String { message.isEmpty ? title : "\(title) \(message)" }

    package static let unexplained = "Something unexpected went wrong. Try again."

    // MARK: Cancelling

    /// Stopping work isn’t a failure, so nothing should be reported for it.
    package static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        let error = error as NSError
        return (error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError)
            || (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ECANCELED))
    }

    // MARK: Reasons

    /// Why it failed, as a sentence in plain words, or nil when only technical text is known.
    package static func reason(for error: any Error) -> String? {
        if let own = ownWords(error) { return own }
        if ExportFailure.isDiskFull(error) { return "The disk is full. Free some space, then try again." }
        if error is DecodingError { return damaged("The saved data") }
        var current = error as NSError
        for _ in 0..<6 {
            if let known = knownReason(current) { return known }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { return nil }
            current = underlying
        }
        return nil
    }

    /// `reason(for:)`, or a plain sentence when only technical text is known. For lists of files and sheets, where
    /// the failure is one part of a longer message.
    package static func plainReason(for error: any Error) -> String { reason(for: error) ?? unexplained }

    /// `plainReason(for:)`, for a reason that is stored without its error. The technical text goes to the log.
    /// `doing` names the action, without names of files or people.
    package static func loggedReason(for error: any Error, doing: String) -> String {
        let reason = Self.reason(for: error)
        if let details = technicalDetails(for: error, explained: reason != nil) {
            LuttyLog.app.error("Couldn’t \(doing, privacy: .public): \(LuttyLog.redactPaths(in: details), privacy: .public)")
        }
        return reason ?? unexplained
    }

    /// `words` from a saved result or a lower layer, or the plain sentence when they quote the system.
    package static func plain(_ words: String) -> String { readsAsTechnical(words) ? unexplained : words }

    /// Lutty's own errors are written for people. One that quotes the system isn't, so it counts as technical.
    private static func ownWords(_ error: any Error) -> String? {
        guard String(reflecting: type(of: error)).hasPrefix("Lutty"),
              let words = (error as? any LocalizedError)?.errorDescription.flatMap(sentence),
              !readsAsTechnical(words) else { return nil }
        return words
    }

    /// True for text that quotes the system: error domains, codes and Cocoa's stock sentences.
    package static func readsAsTechnical(_ text: String) -> Bool {
        let marks = ["couldn’t be completed", "couldn't be completed", "could not be completed", "Error Domain", "ErrorDomain", "OSStatus",
                     "NSError", "Code=", "(null)", "errno", "Swift.", "Optional("]
        if marks.contains(where: { text.contains($0) }) { return true }
        // Whole words only: "1080x1920" isn't an address.
        if text.range(of: #"\b(?:nil|0x[0-9A-Fa-f]+)\b"#, options: .regularExpression) != nil { return true }
        return text.range(of: #"\b(?:[Ee]rror|[Cc]ode|[Ss]tatus) -?\d+"#, options: .regularExpression) != nil
            || text.range(of: #"\(-\d+\)"#, options: .regularExpression) != nil
    }

    private static func knownReason(_ error: NSError) -> String? {
        let name = fileName(error)
        let file = name.map { "“\($0)”" }
        switch error.domain {
        case NSCocoaErrorDomain:
            switch error.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return missing(file)
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return noPermission(file)
            case NSFileWriteFileExistsError: return exists(file)
            case NSFileWriteVolumeReadOnlyError: return readOnly
            case NSFileLockingError: return "\(file ?? "The file") is in use by another app."
            case NSFileReadCorruptFileError, NSPropertyListReadCorruptError, NSCoderReadCorruptError:
                return damaged(file ?? "The file")
            case NSFileReadTooLargeError: return "\(file ?? "The file") is too large."
            case NSFileWriteInvalidFileNameError, NSFileReadInvalidFileNameError:
                return "The name isn’t allowed on this disk. Try a shorter name without special characters."
            default: return nil
            }
        case NSPOSIXErrorDomain:
            switch Int32(error.code) {
            case ENOENT: return missing(file)
            case EACCES, EPERM: return noPermission(file)
            case EEXIST: return exists(file)
            case EROFS: return readOnly
            case EBUSY, ETXTBSY: return "\(file ?? "The file") is in use by another app."
            case EIO: return "The disk couldn’t read or write the file. Check that it is connected and working."
            case ENXIO, ENODEV, ETIMEDOUT, ENOTCONN, ESTALE, EHOSTDOWN, EHOSTUNREACH:
                return "The disk or network drive isn’t responding. Check that it is connected."
            case ENAMETOOLONG: return "The name is too long for this disk."
            default: return nil
            }
        case AVFoundationErrorDomain:
            return mediaReason(AVError.Code(rawValue: error.code), file: file)
        case NSURLErrorDomain:
            switch error.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed: return "This Mac isn’t connected to the internet."
            case NSURLErrorTimedOut: return "The server took too long to answer. Try again."
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
                 NSURLErrorNetworkConnectionLost, NSURLErrorSecureConnectionFailed:
                return "The server couldn’t be reached. Check your internet connection, then try again."
            case NSURLErrorFileDoesNotExist: return missing(file)
            case NSURLErrorNoPermissionsToReadFile: return noPermission(file)
            default: return nil
            }
        case "PHPhotosErrorDomain":
            // 3310 restricted, 3311 denied.
            return error.code == 3310 || error.code == 3311
                ? "Lutty isn’t allowed to use your Photos library. Allow it in System Settings › Privacy & Security › Photos."
                : nil
        case "com.apple.ScreenCaptureKit.SCStreamErrorDomain":
            // -3801 is "the user declined".
            return error.code == -3801
                ? "Lutty isn’t allowed to record the screen. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording."
                : nil
        default: return nil
        }
    }

    private static func mediaReason(_ code: AVError.Code?, file: String?) -> String? {
        let subject = file ?? "The file"
        switch code {
        case .fileFormatNotRecognized: return "\(subject) isn’t in a format this Mac can open."
        case .fileFailedToParse, .invalidSourceMedia, .decodeFailed: return damaged(subject)
        case .decoderNotFound, .decoderTemporarilyUnavailable:
            return "This Mac can’t decode \(file ?? "the file") right now. Close other video apps, then try again."
        case .encoderNotFound, .encoderTemporarilyUnavailable, .encodeFailed:
            return "This Mac couldn’t encode the video with these settings. Close other video apps or choose another format."
        case .contentIsProtected, .contentIsNotAuthorized: return "\(subject) is copy-protected."
        case .fileAlreadyExists: return exists(file)
        case .outOfMemory: return "This Mac ran out of memory. Close other apps, then try again."
        case .noCompatibleAlternatesForExternalDisplay: return "The external display can’t play this video."
        case .deviceNotConnected, .deviceWasDisconnected: return "The device was disconnected."
        case .deviceAlreadyUsedByAnotherSession, .deviceInUseByAnotherApplication: return "Another app is using the device."
        case .applicationIsNotAuthorizedToUseDevice:
            return "Lutty isn’t allowed to use the device. Allow it in System Settings › Privacy & Security."
        default: return nil
        }
    }

    private static func missing(_ file: String?) -> String {
        "\(file ?? "The file") can’t be found. It may have been moved, renamed or deleted."
    }

    private static func noPermission(_ file: String?) -> String {
        "Lutty doesn’t have permission to use \(file ?? "the file or folder")."
    }

    private static func exists(_ file: String?) -> String { "\(file ?? "A file with that name") already exists." }
    private static let readOnly = "The disk is read-only. Choose another place."
    private static func damaged(_ subject: String) -> String { "\(subject) is damaged or isn’t in a form Lutty can read." }

    private static func fileName(_ error: NSError) -> String? {
        let url = error.userInfo[NSURLErrorKey] as? URL
        let path = error.userInfo[NSFilePathErrorKey] as? String ?? (url?.isFileURL == true ? url?.path : nil)
        return path.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
    }

    // MARK: Details

    /// The technical text for Activity: domain, code and description, down through the underlying errors.
    static func technicalDetails(for error: any Error, explained: Bool) -> String? {
        let isOwn = String(reflecting: type(of: error)).hasPrefix("Lutty")
        if explained, isOwn { return nil }
        if isOwn || error is DecodingError { return "\(String(reflecting: type(of: error))): \(error)" }
        var lines: [String] = []
        var current: NSError? = error as NSError
        while let error = current, lines.count < 6 {
            var line = "\(error.domain) \(error.code): \(error.localizedDescription)"
            if let reason = error.localizedFailureReason, !line.contains(reason) { line += " \(reason)" }
            if let path = error.userInfo[NSFilePathErrorKey] as? String { line += " [\(path)]" }
            lines.append(line)
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return lines.joined(separator: "\n")
    }

    /// Trimmed, with a full stop, or nil when there is nothing.
    private static func sentence(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last else { return nil }
        return ".!?…".contains(last) ? text : text + "."
    }
}
