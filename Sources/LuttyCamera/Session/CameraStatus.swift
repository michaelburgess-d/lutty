import Foundation

public struct ShootingMode: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case photo, movie }
    public enum Program: String, CaseIterable, Sendable { case automatic, p, a, s, m }

    public var kind: Kind
    public var program: Program

    public init(_ kind: Kind, _ program: Program) {
        self.kind = kind
        self.program = program
    }

    /// 0x500E values. Slow-motion and interval modes are left as nil: Lutty reports them but does not enter them.
    private static let table: [(UInt64, Kind, Program)] = [
        (0x48000, .photo, .automatic), (0x10002, .photo, .p), (0x20003, .photo, .a), (0x30004, .photo, .s),
        (0x1, .photo, .m), (0x78054, .movie, .automatic), (0x78050, .movie, .p), (0x78051, .movie, .a),
        (0x78052, .movie, .s), (0x78053, .movie, .m),
    ]

    init?(raw: UInt64) {
        guard let row = Self.table.first(where: { $0.0 == raw }) else { return nil }
        self.init(row.1, row.2)
    }

    var raw: UInt64 { Self.table.first { $0.1 == kind && $0.2 == program }?.0 ?? 0x1 }
}

public enum FocusResult: String, Equatable, Sendable {
    case focused, failed, tracking
    /// The camera reported no result in time, as it does in manual focus.
    case none

    /// 0xD213 and the 0xC223 event share these values.
    init(raw: UInt64) {
        self = switch raw {
        case 2, 6: .focused
        case 3, 7: .failed
        case 5: .tracking
        default: .none
        }
    }
}

/// A snapshot of the camera, safe to show and log: it holds no serial number, card ID or location.
public struct CameraStatus: Equatable, Sendable {
    public enum Heat: String, Sendable { case normal, warm, hot }

    public var model = ""
    public var firmware = ""
    public var lens: String?
    public var batteryPercent: Int?
    public var hasCard = false
    public var isCardBusy = false
    public var shotsRemaining: Int?
    public var movieSecondsRemaining: Int?
    public var mode: ShootingMode?
    public var isRecording = false
    public var recordedSeconds: Int?
    public var isLogOn = false
    public var heat = Heat.normal
    public var focus = FocusResult.none
    /// The camera sends new photos over the network. Its card cannot be read by USB meanwhile.
    public var isSending = false
    public var settings: [CameraSettingState] = []

    public subscript(_ setting: CameraSetting) -> CameraSettingState? { settings.first { $0.setting == setting } }

    init(device: CameraDeviceInfo?, properties: [UInt16: PTPProperty]) {
        func number(_ code: UInt16) -> Int? {
            guard let property = properties[code], property.availability != .unavailable else { return nil }
            return property.number.map { Int(clamping: $0) }
        }
        model = device?.model ?? ""
        firmware = device?.firmware ?? ""
        lens = properties[PropertyCode.lens]?.current.text.flatMap { $0.isEmpty ? nil : $0 }
        batteryPercent = number(PropertyCode.battery).flatMap { (0...100).contains($0) ? $0 : nil }
        hasCard = number(PropertyCode.cardStatus) == 1
        isCardBusy = number(PropertyCode.cardWriting) == 2
        shotsRemaining = number(PropertyCode.shotsRemaining)
        movieSecondsRemaining = number(PropertyCode.movieSecondsRemaining)
        mode = properties[PropertyCode.programMode]?.current.raw.flatMap(ShootingMode.init(raw:))
        isRecording = number(PropertyCode.recordingState) == 1
        recordedSeconds = isRecording ? number(PropertyCode.recordedSeconds) : nil
        isLogOn = properties[PropertyCode.logMode]?.current.raw == 0x501
        heat = switch number(PropertyCode.overheating) {
        case 1: .warm
        case 2: .hot
        default: .normal
        }
        focus = FocusResult(raw: properties[PropertyCode.focusStatus]?.current.raw ?? 0)
        isSending = number(PropertyCode.sending) == 2
        settings = CameraSetting.allCases.compactMap { CameraSettingState($0, properties[$0.code]) }
    }
}

/// Remembers what each setting was before Lutty first changed it.
///
/// The camera keeps separate values per mode (ISO in movie mode is not ISO in photo mode), so originals are kept
/// per mode and Lutty goes back to that mode to restore them.
struct SettingsJournal: Equatable, Sendable {
    struct Context: Hashable, Sendable {
        var program: UInt64
        var log: UInt64
    }

    struct Entry: Equatable, Sendable {
        var code: UInt16
        var original: UInt64
        var context: Context
    }

    static let modeCodes: Set<UInt16> = [PropertyCode.hostPriority, PropertyCode.programMode, PropertyCode.logMode]

    private(set) var modes: [UInt16: UInt64] = [:]
    /// The movie mode in which Log Shooting was first switched, since it can only be written there.
    private(set) var logProgram: UInt64?
    private(set) var entries: [Entry] = []
    /// The camera keeps a frame rate for each movie format and a quality for each rate. These changes are therefore
    /// all kept, and undone one by one in reverse.
    private(set) var movieSteps: [Entry] = []
    static let movieCodes = Set([CameraSetting.movieFormat, .frameRate, .movieQuality].map(\.code))

    var isEmpty: Bool { modes.isEmpty && entries.isEmpty && movieSteps.isEmpty }

    /// The first original wins. Later changes to the same setting in the same mode are not recorded.
    mutating func record(_ code: UInt16, original: UInt64, in context: Context) {
        if Self.modeCodes.contains(code) {
            guard modes[code] == nil else { return }
            modes[code] = original
            if code == PropertyCode.logMode { logProgram = context.program }
        } else if Self.movieCodes.contains(code) {
            // Two changes in a row to one setting undo in a single step.
            if movieSteps.last?.code != code {
                movieSteps.append(Entry(code: code, original: original, context: context))
            }
        } else if !entries.contains(where: { $0.code == code && $0.context == context }) {
            entries.append(Entry(code: code, original: original, context: context))
        }
    }

    /// Modes that hold originals, the current one first to save a switch.
    func contexts(startingAt current: Context) -> [Context] {
        var seen: [Context] = []
        for entry in entries.reversed() where !seen.contains(entry.context) { seen.append(entry.context) }
        return seen.filter { $0 == current } + seen.filter { $0 != current }
    }

    mutating func forget(_ code: UInt16, in context: Context) {
        entries.removeAll { $0.code == code && $0.context == context }
    }

    mutating func forget(_ code: UInt16) {
        modes[code] = nil
        entries.removeAll { $0.code == code }
    }

    /// The mode dial takes over by itself when a session or the link ends, so there is nothing left to put back.
    mutating func forgetDial() {
        modes[PropertyCode.hostPriority] = nil
        modes[PropertyCode.programMode] = nil
    }

    /// Adds later changes. What is known already stays.
    mutating func append(_ later: SettingsJournal) {
        for (code, original) in later.modes {
            record(code, original: original, in: Context(program: later.logProgram ?? 0, log: 0))
        }
        for entry in later.entries + later.movieSteps { record(entry.code, original: entry.original, in: entry.context) }
    }

    /// Only what could not be put back.
    mutating func keep(_ failed: [Entry], modes failedModes: Set<UInt16>) {
        entries.removeAll { !failed.contains($0) }
        movieSteps.removeAll { !failed.contains($0) }
        modes = modes.filter { failedModes.contains($0.key) }
    }

    /// Lutty's own needs, which nobody can see on the camera. They are put back like the rest, but not worth a warning.
    private static let internalCodes: Set<UInt16> = [PropertyCode.transferSize, PropertyCode.lookSlotToEdit, PropertyCode.lookSlotInput]

    var descriptions: [String] {
        (entries + movieSteps).filter { !Self.internalCodes.contains($0.code) }.map { CameraSession.describe($0.code, $0.original) }
            + modes.sorted { $0.key < $1.key }.map { CameraSession.describe($0.key, $0.value) }
    }
}
