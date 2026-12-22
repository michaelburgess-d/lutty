import Foundation

/// Property codes the session reads or writes.
enum PropertyCode {
    static let programMode: UInt16 = 0x500E
    static let hostPriority: UInt16 = 0xD25A
    static let logMode: UInt16 = 0xE000
    static let lookSlotToEdit: UInt16 = 0xD0C8
    static let lookSlotInput: UInt16 = 0xD0C9
    static let removeLook: UInt16 = 0xD0C7
    static let lookImportAllowed: UInt16 = 0xD08B
    static let transferSize: UInt16 = 0xD268
    static let transferContents: UInt16 = 0xD269
    static let monitorLook: UInt16 = 0xD03C

    static let lens: UInt16 = 0xD07B
    static let battery: UInt16 = 0xD218
    static let cardStatus: UInt16 = 0xD248
    static let shotsRemaining: UInt16 = 0xD249
    static let movieSecondsRemaining: UInt16 = 0xD24A
    static let recordedSeconds: UInt16 = 0xD261
    static let recordingState: UInt16 = 0xD21D
    static let overheating: UInt16 = 0xD251
    static let cardWriting: UInt16 = 0xD197
    static let pendingImages: UInt16 = 0xD215
    static let focusStatus: UInt16 = 0xD213
    static let cardListReady: UInt16 = 0xD1D4
    static let cardListTime: UInt16 = 0xE0D9
    static let touchAllowed: UInt16 = 0xD284
    static let cancelTouchAllowed: UInt16 = 0xD285

    /// Sending files over the network. Each is 1 for off and 2 for on, unless noted.
    static let sending: UInt16 = 0xD041
    static let sendsNewFiles: UInt16 = 0xD04E
    /// 1 all photos, 2 protected ones only.
    static let sentPhotos: UInt16 = 0xD216
    /// 1 all clips. 2 only those with a Shot Mark.
    static let sentClips: UInt16 = 0xD199
    /// Which of the nine servers is used.
    static let selectedServer: UInt16 = 0xD27C
    /// 1 connecting, 2 connected, 3 connected with a doubtful certificate, 4 failed.
    static let serverConnection: UInt16 = 0xD27F
    static let serverError: UInt16 = 0xD280
}

/// The camera settings Lutty reads and changes. Raw values are the names the CLI uses.
public enum CameraSetting: String, CaseIterable, Sendable {
    case iso, shutter, aperture
    case exposureCompensation = "exposure-compensation"
    case whiteBalance = "white-balance"
    case colourTemperature = "colour-temperature"
    case focusMode = "focus-mode"
    case focusArea = "focus-area"
    case drive
    case fileFormat = "file-format"
    case rawType = "raw-type"
    case pictureProfile = "picture-profile"
    case creativeLook = "creative-look"
    case log
    case logGamut = "log-gamut"
    case monitorLook = "monitor-look"
    case movieFormat = "movie-format"
    case movieQuality = "movie-quality"
    case frameRate = "frame-rate"

    public var code: UInt16 {
        switch self {
        case .iso: 0xD21E
        case .shutter: 0xD20D
        case .aperture: 0x5007
        case .exposureCompensation: 0x5010
        case .whiteBalance: 0x5005
        case .colourTemperature: 0xD20F
        case .focusMode: 0x500A
        case .focusArea: 0xD22C
        case .drive: 0x5013
        case .fileFormat: 0xD253
        case .rawType: 0xD288
        case .pictureProfile: 0xD23F
        case .creativeLook: 0xD0FA
        case .log: PropertyCode.logMode
        case .logGamut: 0xE001
        case .monitorLook: PropertyCode.monitorLook
        case .movieFormat: 0xD241
        case .movieQuality: 0xD242
        case .frameRate: 0xD286
        }
    }

    public var title: String {
        switch self {
        case .iso: "ISO"
        case .shutter: "Shutter speed"
        case .aperture: "Aperture"
        case .exposureCompensation: "Exposure compensation"
        case .whiteBalance: "White balance"
        case .colourTemperature: "Colour temperature"
        case .focusMode: "Focus mode"
        case .focusArea: "Focus area"
        case .drive: "Drive"
        case .fileFormat: "File format"
        case .rawType: "RAW type"
        case .pictureProfile: "Picture profile"
        case .creativeLook: "Creative Look"
        case .log: "Log Shooting"
        case .logGamut: "Log gamut"
        case .monitorLook: "Monitor look"
        case .movieFormat: "Movie format"
        case .movieQuality: "Movie quality"
        case .frameRate: "Frame rate"
        }
    }

    /// Settings the camera only takes in movie mode. Setting one switches to it.
    public var needsMovieMode: Bool {
        [.log, .logGamut, .monitorLook, .movieFormat, .movieQuality, .frameRate].contains(self)
    }

    /// What usually makes the camera withhold this setting.
    var hint: String {
        switch self {
        case .shutter, .aperture: "The exposure mode may control it, or the lens ring may be off A."
        case .exposureCompensation: "In manual exposure it needs automatic ISO."
        case .colourTemperature: "Set white-balance to temperature first."
        case .movieQuality, .frameRate: "The movie format allows only one value."
        case .log, .logGamut, .movieFormat, .monitorLook:
            "Some values need Log Shooting. Check that no recording is running."
        case .pictureProfile, .creativeLook: "Log Shooting switches it off."
        default: "Close menus and playback on the camera and try again."
        }
    }

    static let byCode = Dictionary(uniqueKeysWithValues: allCases.map { ($0.code, $0) })

    // MARK: Names

    /// Fixed names. Settings with numeric values are handled by `name(for:)` and `raw(from:)`.
    private var names: [(UInt64, String)] {
        switch self {
        case .whiteBalance:
            [(2, "auto"), (4, "daylight"), (0x8011, "shade"), (0x8010, "cloudy"), (6, "tungsten"),
             (0x8001, "fluorescent-warm"), (0x8002, "fluorescent-cool"), (0x8003, "fluorescent-day"),
             (0x8004, "fluorescent-daylight"), (7, "flash"), (0x8030, "underwater"), (0x8012, "temperature"),
             (0x8020, "custom-1"), (0x8021, "custom-2"), (0x8022, "custom-3")]
        case .focusMode: [(1, "mf"), (2, "af-s"), (0x8004, "af-c"), (0x8005, "af-a"), (0x8006, "dmf")]
        case .focusArea:
            [(1, "wide"), (2, "zone"), (3, "centre"), (0x101, "spot-s"), (0x102, "spot-m"), (0x103, "spot-l"),
             (0x104, "expand-spot"), (0x201, "tracking-wide"), (0x202, "tracking-zone"), (0x203, "tracking-centre"),
             (0x204, "tracking-spot-s"), (0x205, "tracking-spot-m"), (0x206, "tracking-spot-l"),
             (0x207, "tracking-expand-spot")]
        case .drive:
            [(1, "single"), (0x18010, "continuous-hi-plus"), (0x10002, "continuous-hi"), (0x18015, "continuous-mid"),
             (0x18012, "continuous-lo"), (0x38005, "timer-2s"), (0x38003, "timer-5s"), (0x38004, "timer-10s"),
             (0xA8040, "focus-bracket")]
        case .fileFormat: [(1, "raw"), (2, "raw+jpeg"), (3, "jpeg"), (4, "raw+heif"), (5, "heif")]
        case .rawType: [(1, "compressed"), (2, "lossless-l"), (3, "lossless-m"), (4, "lossless-s"), (5, "uncompressed")]
        case .pictureProfile:
            [(0, "off")] + (1...11).map { (UInt64($0), "pp\($0)") } + (1...4).map { (UInt64(0x40 + $0), "lut\($0)") }
        case .creativeLook:
            zip(1..., ["st", "pt", "nt", "vv", "vv2", "fl", "in", "sh", "bw", "se"]).map { (UInt64($0), $1) }
                + (1...6).map { (UInt64(0x100 + $0), "custom-\($0)") }
        case .log: [(1, "off"), (0x501, "on")]
        case .logGamut: [(1, "s-gamut3.cine"), (2, "s-gamut3")]
        case .monitorLook: [(1, "s-log3"), (2, "s709"), (3, "709")] + LookSlot.all.map { ($0.baseLookValue, "user\($0.number)") }
        case .movieFormat: [(8, "xavc-s-4k"), (9, "xavc-s-hd"), (0xB, "xavc-hs-4k"), (0xE, "xavc-s-i-4k"), (0xF, "xavc-s-i-hd")]
        case .movieQuality:
            [(0x27, "500m-422-10"), (0x2B, "250m-422-10"), (0x2E, "200m-422-10"), (0x31, "185m-422-10"),
             (0x32, "150m-420-10"), (0x33, "150m-420-8"), (0x34, "140m-422-10"), (0x35, "111m-422-10"),
             (0x36, "100m-422-10"), (0x37, "100m-420-10"), (0x38, "100m-420-8"), (0x39, "93m-422-10"),
             (0x3A, "89m-422-10"), (0x3B, "75m-420-10"), (0x3C, "60m-420-8"), (0x3D, "50m-422-10"),
             (0x3E, "50m-420-10"), (0x3F, "50m-420-8"), (0x40, "45m-420-10"), (0x41, "30m-420-10"),
             (0x42, "25m-420-8"), (0x43, "16m-420-8")]
        case .frameRate:
            [(1, "120p"), (2, "100p"), (3, "60p"), (4, "50p"), (5, "30p"), (6, "25p"), (7, "24p")]
        case .iso, .shutter, .aperture, .exposureCompensation, .colourTemperature: []
        }
    }

    public func name(for raw: UInt64) -> String {
        switch self {
        case .iso:
            // The top nibble marks the extended range. The number below it is still the ISO.
            return raw & 0xFF_FFFF == 0xFF_FFFF ? "auto" : String(raw & 0xFF_FFFF)
        case .shutter:
            let top = raw >> 16 & 0xFFFF, bottom = raw & 0xFFFF
            if raw == 0 { return "bulb" }
            guard bottom > 0 else { break }
            if top == 1 { return "1/\(bottom)" }
            return Self.short(Double(top) / Double(bottom)) + "s"
        case .aperture: return "f/" + Self.short(Double(raw) / 100)
        case .exposureCompensation:
            let stops = Double(Int16(truncatingIfNeeded: raw)) / 1000
            return stops == 0 ? "0" : (stops > 0 ? "+" : "-") + Self.short(abs(stops))
        case .colourTemperature: return "\(raw)K"
        default:
            if let name = names.first(where: { $0.0 == raw }) { return name.1 }
        }
        return String(format: "0x%llx", raw)
    }

    /// The raw value for a name a person typed, chosen from what the camera offers now.
    func raw(from text: String, among allowed: [UInt64]) -> UInt64? {
        let wanted = text.lowercased().trimmingCharacters(in: .whitespaces)
        if let exact = allowed.first(where: { name(for: $0) == wanted }) { return exact }
        switch self {
        case .iso:
            if let number = UInt64(wanted) { return allowed.first { $0 & 0xFF_FFFF == number } ?? number }
        case .aperture:
            let digits = ["f/", "f"].first(where: wanted.hasPrefix).map { wanted.dropFirst($0.count) } ?? wanted[...]
            return Double(digits).flatMap { UInt64(exactly: ($0 * 100).rounded()) }
        case .exposureCompensation:
            guard let stops = Double(wanted), abs(stops) <= 10 else { return nil }
            let raw = UInt64(UInt16(bitPattern: Int16((stops * 1000).rounded())))
            return allowed.first { name(for: $0) == name(for: raw) } ?? raw
        case .colourTemperature:
            return UInt64(wanted.replacingOccurrences(of: "k", with: ""))
        case .shutter:
            return Self.shutterSeconds(wanted).flatMap { seconds in
                allowed.first { raw in
                    let value = Self.shutterSeconds(name(for: raw)) ?? 0
                    return value > 0 && abs(value / seconds - 1) < 0.01
                }
            }
        default:
            if let name = names.first(where: { $0.1 == wanted }) { return name.0 }
        }
        guard wanted.hasPrefix("0x"), let raw = UInt64(wanted.dropFirst(2), radix: 16) else { return nil }
        return allowed.contains(raw) ? raw : nil
    }

    static func shutterSeconds(_ text: String) -> Double? {
        let trimmed = text.hasSuffix("s") ? String(text.dropLast()) : text
        let parts = trimmed.split(separator: "/").compactMap { Double($0) }
        let seconds: Double? = switch parts.count {
        case 1 where !trimmed.contains("/"): parts[0]
        case 2 where parts[1] > 0: parts[0] / parts[1]
        default: nil
        }
        return seconds.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }

    /// The seconds a drive mode such as `timer-5s` waits before it takes the photo.
    static func selfTimer(_ drive: String) -> Double? {
        guard drive.hasPrefix("timer-"), drive.hasSuffix("s") else { return nil }
        return Double(drive.dropFirst("timer-".count).dropLast())
    }

    private static func short(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths)
    }
}

/// A setting as the camera reports it now.
public struct CameraSettingState: Equatable, Sendable {
    public var setting: CameraSetting
    public var value: String
    /// Names of the values the camera accepts now. Empty for a numeric range.
    public var allowed: [String]
    /// The accepted range and step for settings without a list, such as colour temperature.
    public var range: ClosedRange<Int64>?
    /// False while the camera decides the value or is busy. It flickers for up to a second around a shot,
    /// so wait before greying a control out.
    public var isWritable: Bool

    init?(_ setting: CameraSetting, _ property: PTPProperty?) {
        guard let property, let raw = property.current.raw else { return nil }
        self.setting = setting
        value = property.availability == .unavailable && raw == 0 ? "" : setting.name(for: raw)
        isWritable = property.isWritable
        switch property.form {
        case .choices(let settable, _): allowed = settable.compactMap { $0.raw.map(setting.name(for:)) }
        case .range(let low, let high, _):
            allowed = []
            if let low = low.raw, let high = high.raw, low <= high { range = Int64(clamping: low)...Int64(clamping: high) }
        case .none: allowed = []
        }
    }
}
