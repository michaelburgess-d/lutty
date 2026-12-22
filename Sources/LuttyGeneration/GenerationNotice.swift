import Foundation

/// A Cloud AI message as the page shows it: what happened in plain words, whether anything was charged, and the one
/// thing to do next. Codes stay under Details.
public struct GenerationNotice: Sendable, Equatable {
    public enum Severity: Sendable, Equatable { case info, warning, error }

    public enum Action: String, Sendable, Equatable {
        case tryAgain, replaceKey, chooseModel, changeLimit, checkOnOpenRouter, addCredit, turnOnCloudAI, reviewAgain

        public var title: String {
            switch self {
            case .tryAgain: "Try Again"
            case .replaceKey: "Replace Key…"
            case .chooseModel: "Choose Another Model"
            case .changeLimit: "Change Limit…"
            case .checkOnOpenRouter: "Check on OpenRouter"
            case .addCredit: "Add Credit on OpenRouter"
            case .turnOnCloudAI: "Turn On Cloud AI"
            case .reviewAgain: "Review Cost Again"
            }
        }
    }

    /// What Lutty was doing when the message came up. It decides what can honestly be said about sending and charging.
    public enum Stage: Sendable, Equatable {
        case loadingModels, connectingKey, checkingPrice, submitting, checkingJob, downloading, readingJobs, readingLimit, savingLimit
    }

    public let severity: Severity
    public let title: String
    public let message: String
    public let action: Action?
    /// The technical reason, for Details. Never the main message.
    public let details: String?

    public init(severity: Severity = .warning, title: String, message: String = "", action: Action? = nil, details: String? = nil) {
        self.severity = severity
        self.title = title
        self.message = message
        self.action = action
        self.details = details
    }

    /// One line, for places that show only text.
    public var text: String { [title, message].filter { !$0.isEmpty }.joined(separator: " ") }

    static let nothingSent = "Nothing was sent or charged."
    static let nothingCharged = "Nothing was charged."
    public static let chargeUnknownTitle = "We couldn’t confirm whether OpenRouter charged for this."
    public static let chargeUnknownMessage = "Check your activity on OpenRouter before you try again."

    /// The message for a failure, or nil when the work was only cancelled.
    public static func describing(_ error: any Error, during stage: Stage) -> GenerationNotice? {
        if error is CancellationError { return nil }
        let charge = chargeText(error, stage)
        if stage == .submitting, charge == nil {
            return .init(severity: .error, title: chargeUnknownTitle, message: chargeUnknownMessage,
                         action: .checkOnOpenRouter, details: details(error))
        }
        func notice(_ title: String, _ message: String = "", _ action: Action? = nil,
                    severity: Severity = .warning) -> GenerationNotice {
            .init(severity: severity, title: title,
                  message: [message, charge ?? ""].filter { !$0.isEmpty }.joined(separator: " "),
                  action: action, details: details(error))
        }
        if let failure = error as? GopassCredential.Failure {
            return notice("Couldn’t read your key from gopass.", failure.localizedDescription,
                          failure != .invalid && retries(stage) ? .tryAgain : .replaceKey)
        }
        guard let error = error as? GenerationError else {
            return notice(failedTitle(stage), "", retries(stage) ? .tryAgain : nil)
        }
        switch error {
        case .missingCredential:
            return notice("Connect OpenRouter first.", "Add your OpenRouter key to continue.", .replaceKey)
        case .keychain:
            return notice("Couldn’t open your saved key.",
                          "Your Mac’s keychain didn’t give Lutty access. Unlock it and try again, or enter the key again.", .replaceKey)
        case let .invalidRequest(reason):
            return notice(reason)
        case .invalidResponse:
            return notice(failedTitle(stage), "OpenRouter didn’t answer as expected.", retries(stage) ? .tryAgain : nil)
        case .connection:
            return notice(failedTitle(stage), "Couldn’t reach OpenRouter. Check your internet connection.",
                          retries(stage) ? .tryAgain : nil)
        case .http(401, _):
            return notice("OpenRouter didn’t accept your key.", "", .replaceKey)
        case .http(402, _):
            return notice("Your OpenRouter account is out of credit.", "", .addCredit)
        case .http(403, _):
            return notice("Your OpenRouter account can’t use this model.", "", .chooseModel)
        case .http(429, _):
            return notice("OpenRouter is busy.", "Wait a minute, then try again.", retries(stage) ? .tryAgain : nil)
        case .http:
            return notice(failedTitle(stage), "OpenRouter had a problem.", retries(stage) ? .tryAgain : nil)
        case .quoteExpired:
            return notice("This price is out of date.", "Prices are held for five minutes.", .reviewAgain)
        case .quoteChanged:
            return notice("The price or options changed since you reviewed them.", "", .reviewAgain)
        case .uncertainCost:
            return notice("This model doesn’t publish a maximum price for these settings, so Lutty won’t send it.", "", .chooseModel)
        case .budgetExceeded:
            return notice("This could cost more than your spending limit allows.", "", .changeLimit)
        case .missingJob:
            return notice("Lutty has no record of this Cloud AI job.")
        case .downloadUnavailable:
            return notice("This result can’t be downloaded.", "OpenRouter no longer offers it.", .checkOnOpenRouter)
        case .invalidMedia:
            return notice(stage == .submitting || stage == .checkingPrice
                          ? "A file you added can’t be used. It may be damaged or too large."
                          : "The file from OpenRouter was damaged or too large to open.")
        case .unsupportedSVG:
            return notice("Lutty can’t open this SVG safely.")
        case let .publicationConflict(folder):
            return notice("There’s already something in the folder for this result.",
                          "Move \(folder) somewhere else, then download again.", .tryAgain)
        case .storage:
            return notice(stage == .savingLimit || stage == .readingLimit ? failedTitle(stage) : "Couldn’t open Lutty’s record of Cloud AI jobs.",
                          "Check that your disk isn’t full, then try again.", retries(stage) ? .tryAgain : nil)
        }
    }

    /// Every stage's own words for "it didn't work".
    private static func failedTitle(_ stage: Stage) -> String {
        switch stage {
        case .loadingModels: "Couldn’t load models."
        case .connectingKey: "Couldn’t check your key."
        case .checkingPrice: "Couldn’t get a price."
        case .submitting: "Couldn’t send this request."
        case .checkingJob: "Couldn’t check this job."
        case .downloading: "Couldn’t download the result."
        case .readingJobs: "Couldn’t open Lutty’s record of Cloud AI jobs."
        case .readingLimit: "Couldn’t read your spending limits."
        case .savingLimit: "Couldn’t save your spending limit."
        }
    }

    /// Submitting never offers Try Again: that would send a paid request a second time without a new review.
    private static func retries(_ stage: Stage) -> Bool {
        switch stage {
        case .loadingModels, .connectingKey, .checkingPrice, .checkingJob, .downloading, .readingJobs: true
        case .submitting, .readingLimit, .savingLimit: false
        }
    }

    /// What can be said for certain about money. Nil while submitting means the charge is unknown; elsewhere it means
    /// charging doesn't come into it.
    private static func chargeText(_ error: any Error, _ stage: Stage) -> String? {
        switch stage {
        case .loadingModels, .checkingPrice: return nothingSent
        case .connectingKey: return nothingCharged
        case .checkingJob, .downloading: return "You won’t be charged again."
        case .readingJobs, .readingLimit, .savingLimit: return nil
        case .submitting:
            // The service stores a job for anything that goes wrong once the request has left this Mac, so these errors
            // come from the checks before it. Storage can fail on either side of sending; so could an unknown error.
            if error is GopassCredential.Failure { return nothingSent }
            guard let error = error as? GenerationError else { return nil }
            return switch error {
            case .storage: nil
            default: nothingSent
            }
        }
    }

    private static func details(_ error: any Error) -> String? {
        guard let error = error as? GenerationError else {
            if error is GopassCredential.Failure { return nil }
            let failure = error as NSError
            return "\(failure.domain) \(failure.code)"
        }
        return switch error {
        case let .http(code, _): "OpenRouter answered HTTP \(code)."
        case let .keychain(code): "Keychain status \(code)."
        case .invalidResponse: "The answer wasn’t in the expected format."
        default: nil
        }
    }
}

extension GenerationJob {
    /// Why a finished job has no file, with what it cost, or nil when nothing went wrong.
    public func problem(locale: Locale = .autoupdatingCurrent) -> GenerationNotice? {
        let charged: String = if let actualUSD {
            actualUSD > 0 ? "OpenRouter charged \(GenerationMoney.text(actualUSD, locale: locale))." : GenerationNotice.nothingCharged
        } else {
            "The final cost isn’t known yet."
        }
        switch state {
        case .unresolved:
            return .init(severity: .warning, title: GenerationNotice.chargeUnknownTitle,
                         message: GenerationNotice.chargeUnknownMessage, action: .checkOnOpenRouter, details: message)
        case .failed:
            return .init(severity: .error, title: "This didn’t work.",
                         message: [message ?? "", charged].filter { !$0.isEmpty }.joined(separator: " "))
        case .expired:
            return .init(severity: .warning, title: "This result has expired.",
                         message: "OpenRouter keeps results for a limited time. " + charged)
        case .submitting, .pending, .running, .ready, .completed, .cancelled:
            return nil
        }
    }

    /// A job OpenRouter accepted that hadn't finished when Lutty last looked. Checking it is free.
    public var needsStatusCheck: Bool { [.pending, .running].contains(state) && remoteID != nil }
}

extension GenerationNotice {
    /// "Checking 2 cloud jobs"
    public static func checkingTitle(_ count: Int) -> String {
        count == 1 ? "Checking 1 cloud job" : "Checking \(count) cloud jobs"
    }
}
