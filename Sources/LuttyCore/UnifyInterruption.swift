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
        // A publication step failed before it created anything; its message names the attempted location.
        if let failure = error as? UnifyPublicationFailure { return .failed(failure.localizedDescription) }
        if error is CancellationError { return .cancelled }
        if ExportFailure.isDiskFull(error) {
            let location = ExportFailure.path(forDiskFull: error) ?? destination
            let subject = location.map { "Could not write to \($0.path)" } ?? "Could not save the video"
            return .failed("\(subject): \(fileSystemReason(error) ?? error.localizedDescription)")
        }
        if let reason = fileSystemReason(error) {
            let subject = destination.map { "Could not save \($0.lastPathComponent)" } ?? "Could not save the video"
            return .failed("\(subject): \(reason).")
        }
        return cancelRequested ? .cancelled : .failed(FailureText.plainReason(for: error))
    }

    /// The operating system's reason for a POSIX or Cocoa file error, looking through underlying errors.
    /// `ECANCELED` is a cancellation, not a file-system reason.
    package static func fileSystemReason(_ error: Error) -> String? {
        var current: NSError? = error as NSError
        var depth = 0
        while let error = current, depth < 4 {
            if error.domain == NSPOSIXErrorDomain, error.code > 0 {
                return error.code == Int(ECANCELED) ? nil : String(cString: strerror(Int32(error.code)))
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

/// A publication step failed before it created a file at `url`, or the file it created was confirmed
/// removed, so nothing from this attempt is left there. Carries the operating system's error, so the cause
/// is reported even when a cancellation was pending.
public struct UnifyPublicationFailure: LocalizedError, CustomNSError, Equatable, Sendable {
    /// The location that was attempted.
    public let url: URL
    public let errnoCode: Int32
    let context: String

    package init(_ context: String, url: URL, code: Int32) {
        self.context = context
        self.url = url
        errnoCode = code
    }

    public var errorDescription: String? {
        "\(context): \(String(cString: strerror(errnoCode))). Lutty did not leave a file at \(url.path)."
    }

    public static var errorDomain: String { "LuttyCore.UnifyPublicationFailure" }
    public var errorCode: Int { Int(errnoCode) }
    public var errorUserInfo: [String: Any] {
        [NSFilePathErrorKey: url.path,
         NSLocalizedDescriptionKey: errorDescription ?? "",
         NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errnoCode),
                                       userInfo: [NSFilePathErrorKey: url.path])]
    }
}

/// How one ordinary (non-Unify) export job ended, for its queue row, its background job and the quit
/// prompt. It uses the same classification as Unify rows: anything that may remain on disk keeps its
/// reason and location even when the job was cancelled, a file-system failure keeps its reason, and only a
/// clean cancellation is reported as cancelled. An export that returned is a success, even when a
/// cancellation arrived after it published.
public struct ExportJobOutcome: Equatable, Sendable {
    public enum State: Equatable, Sendable { case done, failed, cancelled }

    public let state: State
    /// The row's message. Nil for a success or a clean cancellation.
    public let detail: String?
    /// Something from this attempt may remain here, and the user should check it before quitting.
    public let remaining: URL?
    /// The scratch or destination volume that ran out of space.
    package let diskFullVolume: String?
    public var diskFull: Bool { diskFullVolume != nil }
    /// The system's own words for Activity, when `detail` couldn't use them.
    package var technicalDetail: String?

    public static let done = ExportJobOutcome(state: .done, detail: nil, remaining: nil, diskFullVolume: nil)
    public static let cancelled = ExportJobOutcome(state: .cancelled, detail: nil, remaining: nil, diskFullVolume: nil)

    public static func interrupted(by error: Error, cancelRequested: Bool, destination: URL) -> ExportJobOutcome {
        interrupted(by: error, cancelRequested: cancelRequested, destination: destination, scratch: destination)
    }

    private static func interrupted(by error: Error, cancelRequested: Bool, destination: URL,
                                    scratch: URL) -> ExportJobOutcome {
        let diskFullVolume = ExportFailure.diskFullVolume(error, writing: scratch)
        let location = diskFullVolume == nil ? destination : scratch
        switch UnifyInterruption.classify(error, cancelRequested: cancelRequested, destination: location) {
        case .cancelled:
            return .cancelled
        case let .failed(message):
            var outcome = ExportJobOutcome(state: .failed, detail: message, remaining: nil, diskFullVolume: diskFullVolume)
            if message == FailureText.plainReason(for: error) {
                outcome.technicalDetail = FailureText(doing: "export", error: error).details
            }
            return outcome
        case let .needsAttention(message, url):
            return ExportJobOutcome(state: .failed, detail: message, remaining: url.standardizedFileURL,
                                    diskFullVolume: diskFullVolume)
        }
    }

    /// Run one export job and report how it ended. Cancellation is read from the current task, which is
    /// the task the queue or the quit prompt cancels.
    public static func run(destination: URL, _ export: () async throws -> Void) async -> ExportJobOutcome {
        await run(destination: destination, scratch: destination, export)
    }

    package static func run(destination: URL, scratch: URL,
                            _ export: () async throws -> Void) async -> ExportJobOutcome {
        do {
            try await export()
            return .done
        } catch {
            return interrupted(by: error, cancelRequested: Task.isCancelled, destination: destination, scratch: scratch)
        }
    }
}
