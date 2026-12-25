import Foundation

/// What Stream should do when the live screen preview stops or fails.
public enum ScreenFeedFailureAction: Equatable, Sendable {
    /// Ignore stale callbacks, deliberate stops, or off-air failures.
    case ignore
    /// Restart the screen feed automatically once.
    case restartOnce
    /// Stop retrying, clear the frozen frame, mark Screen not ready, and alert the presenter.
    case reportFailure(String)
}

/// Live problem shown when the screen feed stops while on air and cannot recover on its own.
public struct ScreenFeedNotice: Equatable, Sendable {
    public static let title = "Screen feed stopped"

    public let sourceName: String
    public let reason: String

    public init(sourceName: String, reason: String) {
        self.sourceName = sourceName
        self.reason = reason
    }

    public var message: String {
        let detail = CaptureText.sentence(reason)
        if detail.isEmpty {
            return "\(sourceName) stopped showing. People can’t see it now."
        }
        return "\(sourceName) stopped showing. \(detail)"
    }
}

/// Live problem shown when the chosen camera disconnects or stops while on air.
public struct CameraFeedNotice: Equatable, Sendable {
    public static let title = "Camera stopped"

    public let sourceName: String
    public let reason: String

    public init(sourceName: String, reason: String = "") {
        self.sourceName = sourceName
        self.reason = reason
    }

    public var message: String {
        let detail = CaptureText.sentence(reason)
        if detail.isEmpty {
            return "\(sourceName) isn’t connected. People can’t see it now."
        }
        return "\(sourceName) stopped showing. \(detail)"
    }
}

/// Decides whether a stopped screen feed while on air should restart once or alert the presenter.
///
/// Acts only on stream start/running/stop/failure events, never on frame age (a still screen sends few or no new
/// frames). Ignores callbacks from earlier feed generations and deliberate stops. After the feed recovers for
/// `recoveryGraceSeconds` or the presenter chooses again, a fresh single retry is allowed.
public struct ScreenFeedRecovery: Equatable, Sendable {
    public static let defaultRecoveryGraceSeconds: Double = 10

    public let recoveryGraceSeconds: Double
    public private(set) var activeFeedID: UInt64?
    public private(set) var isActive = false
    public private(set) var retryUsed = false
    public private(set) var awaitingRetryStart = false
    public private(set) var runningSinceSeconds: Double?
    public private(set) var failedReason: String?

    public init(recoveryGraceSeconds: Double = ScreenFeedRecovery.defaultRecoveryGraceSeconds) {
        self.recoveryGraceSeconds = recoveryGraceSeconds
    }

    /// Records a newly started screen feed generation.
    public mutating func startFeed(id: UInt64) {
        activeFeedID = id
        isActive = true
        runningSinceSeconds = nil
        if awaitingRetryStart {
            awaitingRetryStart = false
            retryUsed = true
        } else {
            retryUsed = false
            failedReason = nil
        }
    }

    /// Records that the current feed generation started running (stream started or delivered a frame).
    public mutating func feedRunning(id: UInt64, at nowSeconds: Double) {
        guard isActive, activeFeedID == id else { return }
        if runningSinceSeconds == nil {
            runningSinceSeconds = nowSeconds
        }
        failedReason = nil
    }

    /// Evaluates a stop or error callback for `id`.
    public mutating func feedFailed(
        id: UInt64,
        reason: String,
        isOnAir: Bool,
        at nowSeconds: Double
    ) -> ScreenFeedFailureAction {
        guard isActive, activeFeedID == id else { return .ignore }
        guard isOnAir else {
            isActive = false
            awaitingRetryStart = false
            runningSinceSeconds = nil
            failedReason = reason
            return .ignore
        }
        let recoveredSinceRetry = retryUsed
            && (runningSinceSeconds.map { nowSeconds - $0 >= recoveryGraceSeconds } ?? false)
        if !retryUsed || recoveredSinceRetry {
            retryUsed = true
            runningSinceSeconds = nil
            awaitingRetryStart = true
            return .restartOnce
        }
        isActive = false
        awaitingRetryStart = false
        runningSinceSeconds = nil
        failedReason = reason
        return .reportFailure(reason)
    }

    /// Called when an automatic retry could not even start (for example, permission was revoked).
    public mutating func markRestartCouldNotStart(reason: String) {
        isActive = false
        awaitingRetryStart = false
        runningSinceSeconds = nil
        failedReason = reason
    }

    /// Clears monitoring state after an intentional stop (off air, paused, recording handoff, or None).
    public mutating func deliberateStop() {
        activeFeedID = nil
        isActive = false
        retryUsed = false
        awaitingRetryStart = false
        runningSinceSeconds = nil
        failedReason = nil
    }

    /// Resets retry state when the presenter chooses a screen again or asks to restart manually.
    public mutating func resetForSourceChange() {
        activeFeedID = nil
        isActive = false
        retryUsed = false
        awaitingRetryStart = false
        runningSinceSeconds = nil
        failedReason = nil
    }

    /// Allows a fresh single retry on the next broadcast while keeping the currently running feed ID intact.
    public mutating func resetRetryBudget() {
        retryUsed = false
        awaitingRetryStart = false
        runningSinceSeconds = nil
        failedReason = nil
    }
}
