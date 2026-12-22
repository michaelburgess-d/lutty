import Foundation

/// One of the camera's 16 user look slots. Nothing outside 1 to 16 can be built, because the camera reads
/// 0xFFFF as "delete every look".
public struct LookSlot: Hashable, Comparable, Sendable {
    public static let all = (1...16).compactMap(LookSlot.init)
    public let number: Int

    public init?(_ number: Int) {
        guard (1...16).contains(number) else { return nil }
        self.number = number
    }

    public static func < (a: Self, b: Self) -> Bool { a.number < b.number }
    var baseLookValue: UInt64 { 0x100 + UInt64(number) }
}

public struct CameraLookSlot: Equatable, Sendable {
    public var slot: LookSlot
    /// The file name the camera shows, or nil for an empty slot.
    public var name: String?

    static let emptyLabel = "(No Import)"

    init(slot: LookSlot, name: String?) {
        self.slot = slot
        self.name = name
    }

    init?(_ label: CameraLabelList.Label) {
        guard label.value > 0x100, let slot = LookSlot(Int(label.value) - 0x100) else { return nil }
        self.slot = slot
        let text = label.text.split(separator: ":", maxSplits: 1).last.map(String.init) ?? label.text
        name = text == Self.emptyLabel ? nil : text
    }
}

/// The signal a look expects, set per slot on the camera.
public enum LookInput: String, CaseIterable, Sendable {
    case cine, sgamut3

    /// 0xD0C9. The order is the reverse of the log gamut setting, 0xE001.
    var raw: UInt64 { self == .cine ? 2 : 1 }
}

/// What the camera shows while it records S-Log3.
public enum MonitorLook: Equatable, Sendable {
    case log, s709, rec709, user(LookSlot)

    var raw: UInt64 {
        switch self {
        case .log: 1
        case .s709: 2
        case .rec709: 3
        case .user(let slot): slot.baseLookValue
        }
    }
}

/// A `.cube` checked against the camera's rules and rewritten in the exact form it is known to accept:
/// CRLF lines, TITLE, size, domain and six decimals.
public struct CameraCube: Equatable, Sendable {
    public static let sizes = [17, 33]
    public static let maximumNameLength = 63
    static let maximumInputBytes = 16 << 20

    public let name: String
    public let size: Int
    /// Values outside 0 to 1 that were limited, because the camera's display range ends there.
    public let limitedValues: Int
    public let file: Data

    public init(contentsOf url: URL, name: String? = nil) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let bytes = values.fileSize, bytes <= Self.maximumInputBytes else {
            throw CameraError.look("\(url.lastPathComponent) is not a look file of 16 MB or less.")
        }
        try self.init(text: String(decoding: try Data(contentsOf: url), as: UTF8.self),
                      name: name ?? url.lastPathComponent)
    }

    public init(text: String, name: String) throws {
        self.name = try Self.checked(name: name)
        var size: Int?
        var values: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let first = fields.first, !first.hasPrefix("#") else { continue }
            switch first.uppercased() {
            case "TITLE": continue
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE":
                throw CameraError.look("The camera only takes plain 3D looks, without a 1D table or input range.")
            case "LUT_3D_SIZE":
                guard size == nil, fields.count == 2, let points = Int(fields[1]) else {
                    throw CameraError.look("LUT_3D_SIZE is not valid.")
                }
                guard Self.sizes.contains(points) else {
                    throw CameraError.look("The look has \(points) points. The camera takes 17 or 33.")
                }
                size = points
                values.reserveCapacity(points * points * points * 3)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let expected: Float = first.uppercased() == "DOMAIN_MIN" ? 0 : 1
                guard fields.count == 4, fields.dropFirst().allSatisfy({ Float($0) == expected }) else {
                    throw CameraError.look("The look's input range must be 0 to 1.")
                }
            default:
                let row = fields.compactMap { Float($0) }
                guard fields.count == 3, row.count == 3, row.allSatisfy(\.isFinite) else {
                    throw CameraError.look("The look has a line that is not three numbers.")
                }
                guard let size, values.count < size * size * size * 3 else {
                    throw CameraError.look("The look has more values than its size allows.")
                }
                values += row
            }
        }
        guard let size else { throw CameraError.look("The look has no LUT_3D_SIZE.") }
        guard values.count == size * size * size * 3 else {
            throw CameraError.look("The look has \(values.count / 3) of \(size * size * size) entries.")
        }
        self.size = size
        limitedValues = values.count { !(0...1).contains($0) }
        file = Self.render(size: size, values: values, title: (self.name as NSString).deletingPathExtension)
        guard LookUpload(name: self.name, file: file).encoded.count <= LookUpload.maximumBytes else {
            throw CameraError.look("The look is larger than the camera accepts.")
        }
    }

    private static func render(size: Int, values: [Float], title: String) -> Data {
        var text = "TITLE \"\(title)\"\r\nLUT_3D_SIZE \(size)\r\nDOMAIN_MIN 0.0 0.0 0.0\r\nDOMAIN_MAX 1.0 1.0 1.0\r\n"
        text.reserveCapacity(values.count * 9 + 128)
        for index in stride(from: 0, to: values.count, by: 3) {
            text += sixDecimals(values[index]) + " " + sixDecimals(values[index + 1]) + " "
                + sixDecimals(values[index + 2]) + "\r\n"
        }
        return Data(text.utf8)
    }

    private static func sixDecimals(_ value: Float) -> String {
        let millionths = Int((Double(min(max(value, 0), 1)) * 1_000_000).rounded())
        let fraction = String(millionths % 1_000_000)
        return "\(millionths / 1_000_000)." + String(repeating: "0", count: 6 - fraction.count) + fraction
    }

    private static func checked(name: String) throws -> String {
        guard name.lowercased().hasSuffix(".cube"), name.count > 5, !name.hasPrefix(".") else {
            throw CameraError.look("A look's name must end in .cube and not start with a dot.")
        }
        guard name.utf8.count <= maximumNameLength,
              name.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F && !#"/\:*?"<>|"#.utf8.contains($0) }) else {
            throw CameraError.look("A look's name can have up to \(maximumNameLength) plain letters, digits and spaces.")
        }
        return name
    }
}
