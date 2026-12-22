import Foundation

/// A PTP data type code: integers of 8 to 128 bits, arrays of them (0x4000 set) and strings.
public struct PTPDataType: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let i8 = PTPDataType(rawValue: 1), u8 = PTPDataType(rawValue: 2)
    public static let i16 = PTPDataType(rawValue: 3), u16 = PTPDataType(rawValue: 4)
    public static let i32 = PTPDataType(rawValue: 5), u32 = PTPDataType(rawValue: 6)
    public static let i64 = PTPDataType(rawValue: 7), u64 = PTPDataType(rawValue: 8)
    public static let string = PTPDataType(rawValue: 0xFFFF)

    var isArray: Bool { self != .string && rawValue & 0x4000 != 0 }
    public var isSigned: Bool { self != .string && rawValue & 1 == 1 }

    /// Bytes per integer or array element, or nil for a type this reader does not know.
    var width: Int? {
        guard self != .string, rawValue & 0xBF00 == 0 else { return nil }
        return switch rawValue & 0xFF {
        case 1, 2: 1
        case 3, 4: 2
        case 5, 6: 4
        case 7, 8: 8
        case 9, 10: 16
        default: nil
        }
    }
}

public enum PTPValue: Hashable, Sendable {
    /// The value's bit pattern, zero-extended. `PTPDataType.isSigned` says how to read it.
    case integer(UInt64)
    case wide(low: UInt64, high: UInt64)
    case array([UInt64])
    case string(String)

    public var raw: UInt64? { if case .integer(let value) = self { value } else { nil } }
    public var text: String? { if case .string(let value) = self { value } else { nil } }

    static func decode(_ type: PTPDataType, from reader: inout PTPReader) throws -> PTPValue {
        if type == .string { return .string(try reader.string()) }
        guard let width = type.width else {
            throw PTPDecodingError.malformed(String(format: "Unknown data type %04x.", Int(type.rawValue)))
        }
        if type.isArray {
            let count = try reader.count(try reader.u32(), minimumSize: width)
            guard width <= 8 else {
                try reader.skip(count * width)
                return .array([])
            }
            var values: [UInt64] = []
            values.reserveCapacity(count)
            for _ in 0..<count { values.append(try bits(width, from: &reader)) }
            return .array(values)
        }
        if width == 16 { return .wide(low: try reader.u64(), high: try reader.u64()) }
        return .integer(try bits(width, from: &reader))
    }

    private static func bits(_ width: Int, from reader: inout PTPReader) throws -> UInt64 {
        switch width {
        case 1: UInt64(try reader.u8())
        case 2: UInt64(try reader.u16())
        case 4: UInt64(try reader.u32())
        default: try reader.u64()
        }
    }

    func encode(as type: PTPDataType, into writer: inout PTPWriter) {
        switch self {
        case .string(let text): writer.string(text)
        case .wide(let low, let high):
            writer.put(low)
            writer.put(high)
        case .integer(let value): Self.put(value, width: type.width ?? 8, into: &writer)
        case .array(let values):
            writer.put(UInt32(values.count))
            values.forEach { Self.put($0, width: type.width ?? 8, into: &writer) }
        }
    }

    private static func put(_ value: UInt64, width: Int, into writer: inout PTPWriter) {
        switch width {
        case 1: writer.put(UInt8(truncatingIfNeeded: value))
        case 2: writer.put(UInt16(truncatingIfNeeded: value))
        case 4: writer.put(UInt32(truncatingIfNeeded: value))
        default: writer.put(value)
        }
    }
}

/// One entry of the camera's 0x9209 property list.
public struct PTPProperty: Equatable, Sendable {
    public enum Availability: UInt8, Sendable {
        case unavailable = 0, writable = 1, displayOnly = 2
    }

    public enum Form: Equatable, Sendable {
        case none
        case range(min: PTPValue, max: PTPValue, step: PTPValue)
        /// `settable` shrinks and grows with the camera's mode. `reportable` also covers values the camera
        /// can show but not accept.
        case choices(settable: [PTPValue], reportable: [PTPValue])
    }

    public var code: UInt16
    public var type: PTPDataType
    public var acceptsWrites: Bool
    public var availability: Availability
    public var factory: PTPValue
    public var current: PTPValue
    public var form: Form

    public init(code: UInt16, type: PTPDataType, acceptsWrites: Bool = true, availability: Availability = .writable,
                factory: PTPValue? = nil, current: PTPValue, form: Form = .none) {
        self.code = code
        self.type = type
        self.acceptsWrites = acceptsWrites
        self.availability = availability
        self.factory = factory ?? current
        self.current = current
        self.form = form
    }

    public var isWritable: Bool { acceptsWrites && availability == .writable }

    /// The current value as a number, with its sign.
    public var number: Int64? {
        current.raw.map { type.isSigned ? Self.signed($0, width: type.width ?? 8) : Int64(truncatingIfNeeded: $0) }
    }

    static func signed(_ raw: UInt64, width: Int) -> Int64 {
        switch width {
        case 1: Int64(Int8(truncatingIfNeeded: raw))
        case 2: Int64(Int16(truncatingIfNeeded: raw))
        case 4: Int64(Int32(truncatingIfNeeded: raw))
        default: Int64(bitPattern: raw)
        }
    }

    /// Whether the camera says it would take this value now.
    func allows(_ raw: UInt64) -> Bool {
        switch form {
        case .none: return true
        case .choices(let settable, _): return settable.isEmpty || settable.contains(.integer(raw))
        case .range(let low, let high, _):
            guard let low = low.raw, let high = high.raw else { return true }
            let width = type.width ?? 8
            guard type.isSigned else { return (min(low, high)...max(low, high)).contains(raw) }
            let bounds = (Self.signed(low, width: width), Self.signed(high, width: width))
            return (min(bounds.0, bounds.1)...max(bounds.0, bounds.1)).contains(Self.signed(raw, width: width))
        }
    }

    // MARK: Dataset

    /// u64 count, then per property: code, type, get/set, availability, default, current, form.
    public static func decodeList(_ data: Data) throws -> [PTPProperty] {
        var reader = PTPReader(data)
        let count = try reader.count(try reader.u64(), minimumSize: 7)
        var properties: [PTPProperty] = []
        properties.reserveCapacity(count)
        for _ in 0..<count { properties.append(try decode(from: &reader)) }
        guard reader.remaining == 0 else {
            throw PTPDecodingError.malformed("\(reader.remaining) bytes follow the property list.")
        }
        return properties
    }

    private static func decode(from reader: inout PTPReader) throws -> PTPProperty {
        let code = try reader.u16()
        let type = PTPDataType(rawValue: try reader.u16())
        let acceptsWrites = try reader.u8() != 0
        // An unknown state is treated as display only, so Lutty never writes on a guess.
        let availability = Availability(rawValue: try reader.u8()) ?? .displayOnly
        let factory = try PTPValue.decode(type, from: &reader)
        let current = try PTPValue.decode(type, from: &reader)
        let form: Form
        switch try reader.u8() {
        case 0: form = .none
        case 1:
            form = .range(min: try PTPValue.decode(type, from: &reader), max: try PTPValue.decode(type, from: &reader),
                          step: try PTPValue.decode(type, from: &reader))
        case 2: form = .choices(settable: try values(type, from: &reader), reportable: try values(type, from: &reader))
        case let other: throw PTPDecodingError.malformed("Unknown property form \(other).")
        }
        return PTPProperty(code: code, type: type, acceptsWrites: acceptsWrites, availability: availability,
                           factory: factory, current: current, form: form)
    }

    private static func values(_ type: PTPDataType, from reader: inout PTPReader) throws -> [PTPValue] {
        let count = try reader.count(try reader.u16(), minimumSize: 1)
        var values: [PTPValue] = []
        values.reserveCapacity(count)
        for _ in 0..<count { values.append(try PTPValue.decode(type, from: &reader)) }
        return values
    }

    public static func encodeList(_ properties: [PTPProperty]) -> Data {
        var writer = PTPWriter()
        writer.put(UInt64(properties.count))
        for property in properties {
            writer.put(property.code)
            writer.put(property.type.rawValue)
            writer.put(UInt8(property.acceptsWrites ? 1 : 0))
            writer.put(property.availability.rawValue)
            property.factory.encode(as: property.type, into: &writer)
            property.current.encode(as: property.type, into: &writer)
            switch property.form {
            case .none: writer.put(UInt8(0))
            case .range(let low, let high, let step):
                writer.put(UInt8(1))
                [low, high, step].forEach { $0.encode(as: property.type, into: &writer) }
            case .choices(let settable, let reportable):
                writer.put(UInt8(2))
                for list in [settable, reportable] {
                    writer.put(UInt16(list.count))
                    list.forEach { $0.encode(as: property.type, into: &writer) }
                }
            }
        }
        return writer.data
    }
}
