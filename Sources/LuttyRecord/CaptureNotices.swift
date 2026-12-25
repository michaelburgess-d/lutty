import Foundation
import LuttyCore

/// How serious a notice is. Failures come first and are always shown; information can be folded away.
public enum CaptureNoticeSeverity: Int, Comparable, Equatable, Sendable {
    case info
    case warning
    case error

    public static func < (lhs: CaptureNoticeSeverity, rhs: CaptureNoticeSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum CaptureNoticeOrder {
    /// Most serious first, keeping the given order within each severity.
    public static func sorted<Notice>(_ notices: [Notice], severity: (Notice) -> CaptureNoticeSeverity) -> [Notice] {
        notices.enumerated()
            .sorted { lhs, rhs in
                let left = severity(lhs.element), right = severity(rhs.element)
                return left == right ? lhs.offset < rhs.offset : left > right
            }
            .map(\.element)
    }
}

extension RecordStreamKind {
    /// The source as people know it.
    public var sourceTitle: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .screen: "Screen"
        }
    }
}

// MARK: - A start that failed

/// Why a recording didn't start, in plain words, with the one thing to do next.
public struct CaptureStartFailure: Equatable, Sendable {
    public enum NextStep: Equatable, Sendable {
        case openSystemSettings(RecordStreamKind)
        case chooseSources
        case chooseSaveFolder
        case tryAgain

        /// The button's title.
        public var title: String {
            switch self {
            case .openSystemSettings: "Open System Settings"
            case .chooseSources: "Choose Sources"
            case .chooseSaveFolder: "Choose Folder"
            case .tryAgain: "Try Again"
            }
        }
    }

    public static let title = "Not recording"
    public static let consequence = "Nothing was recorded."

    public let message: String
    public let nextStep: NextStep

    public init(message: String, nextStep: NextStep) {
        self.message = message
        self.nextStep = nextStep
    }

    /// The reason followed by what it means.
    public var fullMessage: String { "\(CaptureText.sentence(message)) \(Self.consequence)" }

    /// The same for a notification, which has no button of its own, with where to find the next step.
    public var notificationMessage: String {
        let step = switch nextStep {
        case .openSystemSettings: "open System Settings"
        case .chooseSources: "choose sources"
        case .chooseSaveFolder: "choose a folder"
        case .tryAgain: "try again"
        }
        return "\(fullMessage) Click the Lutty icon in the menu bar to \(step)."
    }

    public static func permission(_ stream: RecordStreamKind) -> CaptureStartFailure {
        let message = switch stream {
        case .camera: "Lutty isn’t allowed to use the camera."
        case .microphone: "Lutty isn’t allowed to use the microphone."
        case .screen: "Lutty isn’t allowed to record the screen. After you allow it, quit and reopen Lutty."
        }
        return CaptureStartFailure(message: message, nextStep: .openSystemSettings(stream))
    }

    public static func quickCapture(
        _ failure: QuickCaptureFailure,
        mode: QuickCaptureMode,
        permissions: QuickCapturePermissions,
        names: [String: String] = [:]
    ) -> CaptureStartFailure {
        switch failure {
        case .permissionRequired:
            return permission(blockedStream(mode: mode, permissions: permissions))
        case .noSourcesAvailable:
            let message = switch mode {
            case .last: "The camera, microphone or screen you used last time isn’t available."
            case .desktop: "Lutty found no display to record."
            case .frontmostWindow: "Lutty found no window to record. Bring a window to the front and try again."
            case .all: "Lutty found no camera, screen or microphone."
            }
            return CaptureStartFailure(message: message,
                                       nextStep: mode == .frontmostWindow ? .tryAgain : .chooseSources)
        case .sourceMissing(let gaps):
            let messages = gaps.map { gap in
                MissingSourceText.message(gap.stream, requestedID: gap.requestedID, name: gap.requestedID.flatMap { names[$0] })
            }
            return CaptureStartFailure(message: messages.joined(separator: " "), nextStep: .chooseSources)
        case .invalidPlan(let reason):
            return CaptureStartFailure(message: reason, nextStep: .chooseSources)
        }
    }

    /// The screen comes first for a mode that can't work without it.
    private static func blockedStream(mode: QuickCaptureMode, permissions: QuickCapturePermissions) -> RecordStreamKind {
        func isBlocked(_ status: RecordCaptureAuthorizationStatus) -> Bool { status == .denied || status == .restricted }
        if mode == .desktop || mode == .frontmostWindow { return .screen }
        if isBlocked(permissions.camera) { return .camera }
        if isBlocked(permissions.microphone) { return .microphone }
        return .screen
    }
}

// MARK: - A chosen device that isn't there

/// The chosen camera or microphone isn't connected, so another is used until it comes back.
public struct DeviceSubstitution: Equatable, Sendable {
    public let stream: RecordStreamKind
    public let wantedID: String
    public let wantedName: String?
    /// `nil` when no other device is connected.
    public let usingID: String?
    public let usingName: String?

    public init(stream: RecordStreamKind, wantedID: String, wantedName: String?, usingID: String?, usingName: String?) {
        self.stream = stream
        self.wantedID = wantedID
        self.wantedName = wantedName
        self.usingID = usingID
        self.usingName = usingName
    }

    /// For example "Shure MV7 isn't connected. Using MacBook Air Microphone."
    public var message: String {
        let device = stream.sourceTitle.lowercased()
        let wanted = wantedName ?? "The \(device) you chose"
        if let usingName {
            return "\(wanted) isn’t connected. Using \(usingName)."
        }
        return "\(wanted) isn’t connected, and there is no other \(device). Recording without one."
    }

    public var actionTitle: String { "Choose \(stream.sourceTitle)" }
}

extension CaptureText {
    /// What a take is recording without. `nil` when every wanted source is there.
    static func skipped(_ streams: [RecordStreamKind]) -> String? {
        let names = RecordStreamKind.allCases.filter(streams.contains).enumerated().map { index, kind in
            index == 0 ? kind.sourceTitle : kind.sourceTitle.lowercased()
        }
        guard !names.isEmpty else { return nil }
        return "\(list(names)) \(names.count == 1 ? "isn’t" : "aren’t") being recorded: not available or not allowed."
    }
}

/// What to say when a take started with other sources than the person expects.
public enum ChangedSourcesText {
    public static let title = "Recording with other sources"

    public static func message(substitutions: [DeviceSubstitution], skipped: [RecordStreamKind]) -> String? {
        let substituted = Set(substitutions.map(\.stream))
        let parts = substitutions.map(\.message)
            + [CaptureText.skipped(skipped.filter { !substituted.contains($0) })].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

public enum CaptureDeviceResolver {
    public struct Resolution: Equatable, Sendable {
        public let deviceID: String?
        public let substitution: DeviceSubstitution?
    }

    /// The device to use now. A chosen device that is connected always wins. When it isn't, the default is used and
    /// the substitution says so; the choice itself is kept, so the device is used again when it returns.
    ///
    /// - Parameters:
    ///   - wantedID: The person's choice. `nil` when they never made one, so the default needs no explaining.
    ///   - wantsNone: They chose to record without this device.
    public static func resolve(
        _ stream: RecordStreamKind,
        wantedID: String?,
        wantsNone: Bool,
        connected: [RecordCaptureDeviceDescriptor],
        knownNames: [String: String] = [:]
    ) -> Resolution {
        if wantsNone { return Resolution(deviceID: nil, substitution: nil) }
        if let wantedID, connected.contains(where: { $0.id == wantedID }) {
            return Resolution(deviceID: wantedID, substitution: nil)
        }
        let fallback = connected.first(where: \.isDefault) ?? connected.first
        guard let wantedID else { return Resolution(deviceID: fallback?.id, substitution: nil) }
        return Resolution(
            deviceID: fallback?.id,
            substitution: DeviceSubstitution(stream: stream, wantedID: wantedID, wantedName: knownNames[wantedID],
                                             usingID: fallback?.id, usingName: fallback?.name))
    }
}

// MARK: - A source lost during a take

public enum LostSourceText {
    /// For example "Camera disconnected at 02:14. Screen and microphone are still recording."
    public static func message(
        lost stream: RecordStreamKind,
        reason: RecordInterruptionReason?,
        elapsed: String,
        stillRecording: [RecordStreamKind]?
    ) -> String {
        let source = stream.sourceTitle
        let what = switch reason {
        case .deviceDisconnected: "\(source) disconnected at \(elapsed)."
        case .permissionRevoked: "\(source) stopped at \(elapsed): permission was turned off."
        case .diskSpaceLow: "\(source) stopped at \(elapsed): the disk was nearly full."
        case .writerFailed: "\(source) stopped at \(elapsed): the file couldn’t be written."
        case .targetClosed: "\(source) stopped at \(elapsed): the window or app closed."
        case .systemSleep: "\(source) stopped at \(elapsed): the Mac went to sleep."
        default: "\(source) stopped at \(elapsed)."
        }
        guard let stillRecording else { return what }
        guard !stillRecording.isEmpty else {
            return "\(what) Nothing else was recording, so Lutty ended the take."
        }
        // The first word starts the sentence, so only the rest are lower case.
        let names = stillRecording.enumerated().map { index, kind in
            index == 0 ? kind.sourceTitle : kind.sourceTitle.lowercased()
        }
        return "\(what) \(CaptureText.list(names)) \(names.count == 1 ? "is" : "are") still recording."
    }
}

// MARK: - Recovering an interrupted take

/// What happened when Lutty tried to recover an interrupted take.
public struct TakeRecoveryNotice: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case recovered
        case nothingToPlay
        case failed(String)
    }

    public let takeTitle: String
    public let outcome: Outcome
    public let takeDirectory: URL

    public init(takeTitle: String, outcome: Outcome, takeDirectory: URL) {
        self.takeTitle = takeTitle
        self.outcome = outcome
        self.takeDirectory = takeDirectory
    }

    /// Only a take that can be played counts as a success.
    public var severity: CaptureNoticeSeverity {
        switch outcome {
        case .recovered: .info
        case .nothingToPlay: .warning
        case .failed: .error
        }
    }

    public var title: String {
        switch outcome {
        case .recovered: "Recovered “\(takeTitle)”"
        case .nothingToPlay: "Nothing to recover in “\(takeTitle)”"
        case .failed: "Couldn’t recover “\(takeTitle)”"
        }
    }

    public var message: String {
        switch outcome {
        case .recovered: "The recording is ready to review."
        case .nothingToPlay: "None of its files can be played. They are still in the take’s folder."
        case .failed(let reason): "\(CaptureText.sentence(reason)) Its files are still in the take’s folder."
        }
    }

    public var canOpen: Bool { outcome == .recovered }
}

public enum UnfinishedTakeText {
    /// For example "2 recordings were interrupted."
    public static func title(count: Int) -> String {
        count == 1 ? "A recording was interrupted" : "\(count) recordings were interrupted"
    }

    public static func message(name: String, takeNumber: Int, count: Int) -> String {
        count == 1
            ? "“\(name)”, take \(takeNumber), may be recoverable."
            : "The latest is “\(name)”, take \(takeNumber). They may be recoverable."
    }
}

// MARK: - Speaking while muted

/// Notices when someone keeps talking while the recording leaves their voice out.
public struct MutedSpeechDetector: Equatable, Sendable {
    /// Conversational speech into a built-in microphone sits well above this; a quiet room sits below it.
    public static let speechLevelDBFS: Float = -45
    public static let secondsOfSpeech: Double = 5
    /// A pause this long starts the count again.
    public static let forgetAfterSeconds: Double = 10

    private var spokenSeconds: Double = 0
    private var quietSeconds: Double = 0
    private var lastHostNanoseconds: Int64?
    private var hasReported = false

    public init() {}

    /// Returns `true` once, when enough speech has been heard since the last reset.
    public mutating func hear(levelDBFS: Float, at hostNanoseconds: Int64) -> Bool {
        defer { lastHostNanoseconds = hostNanoseconds }
        guard let last = lastHostNanoseconds, hostNanoseconds > last else { return false }
        // A gap in the readings, such as a sleeping Mac, isn't speech.
        let step = min(0.5, Double(hostNanoseconds - last) / 1_000_000_000)
        if levelDBFS >= Self.speechLevelDBFS {
            spokenSeconds += step
            quietSeconds = 0
        } else {
            quietSeconds += step
            if quietSeconds >= Self.forgetAfterSeconds { spokenSeconds = 0 }
        }
        guard !hasReported, spokenSeconds >= Self.secondsOfSpeech else { return false }
        hasReported = true
        return true
    }
}

// MARK: - Words

enum CaptureText {
    static func list(_ items: [String]) -> String {
        guard items.count > 1, let last = items.last else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    /// One sentence with a capital and a full stop, whatever the source wrote.
    static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "" }
        let capitalised = first.uppercased() + trimmed.dropFirst()
        return ".!?…".contains(capitalised.last ?? ".") ? capitalised : capitalised + "."
    }
}
