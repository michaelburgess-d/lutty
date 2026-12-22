import Foundation

/// What the camera says about itself, without its serial number.
public struct CameraDeviceInfo: Equatable, Sendable {
    public var manufacturer: String
    public var model: String
    public var firmware: String
    public var operations: Set<UInt16>
    public var events: Set<UInt16>

    public init(manufacturer: String, model: String, firmware: String,
                operations: Set<UInt16>, events: Set<UInt16> = []) {
        self.manufacturer = manufacturer
        self.model = model
        self.firmware = firmware
        self.operations = operations
        self.events = events
    }

    public init(_ data: Data) throws {
        var reader = PTPReader(data)
        try self.init(&reader)
    }

    /// Tells this camera from another one. The serial number is used here and nowhere else.
    static func mark(_ data: Data) throws -> CameraMark {
        var reader = PTPReader(data)
        let info = try Self(&reader)
        return CameraMark(model: info.model, serial: (try? reader.string()) ?? "")
    }

    private init(_ reader: inout PTPReader) throws {
        try reader.skip(8)
        _ = try reader.string()
        try reader.skip(2)
        var lists: [[UInt16]] = []
        for _ in 0..<5 {
            let count = try reader.count(try reader.u32(), minimumSize: 2)
            var codes: [UInt16] = []
            codes.reserveCapacity(count)
            for _ in 0..<count { codes.append(try reader.u16()) }
            lists.append(codes)
        }
        self.init(manufacturer: try reader.string(), model: try reader.string(), firmware: try reader.string(),
                  operations: Set(lists[0]), events: Set(lists[1]))
    }

    var encoded: Data { encoded(serial: "") }

    /// A dataset for the simulated camera.
    func encoded(serial: String) -> Data {
        var writer = PTPWriter()
        writer.put(UInt16(100))
        writer.put(UInt32(0x11))
        writer.put(UInt16(100))
        writer.string("Sony PTP Extensions")
        writer.put(UInt16(0))
        for list in [operations.sorted(), events.sorted(), [], [], []] {
            writer.put(UInt32(list.count))
            list.forEach { writer.put($0) }
        }
        for text in [manufacturer, model, firmware, serial] { writer.string(text) }
        return writer.data
    }
}

/// The parts of a PTP ObjectInfo that matter for a pending image.
struct PendingImageInfo: Equatable {
    var format: UInt16
    var size: Int
    var name: String

    init(format: UInt16, size: Int, name: String) {
        self.format = format
        self.size = size
        self.name = name
    }

    init(_ data: Data) throws {
        var reader = PTPReader(data)
        try reader.skip(4)
        format = try reader.u16()
        try reader.skip(2)
        size = Int(try reader.u32())
        try reader.seek(52)
        name = try reader.string()
        guard !name.isEmpty else { throw PTPDecodingError.malformed("A pending image has no name.") }
    }

    var encoded: Data {
        var writer = PTPWriter()
        writer.put(UInt32(0x10001))
        writer.put(format)
        writer.put(UInt16(0))
        writer.put(UInt32(clamping: size))
        writer.zeros(40)
        writer.string(name)
        writer.zeros(3)
        return writer.data
    }
}

/// The camera's own labels, from 0x9215.
struct CameraLabelList: Equatable {
    struct Label: Equatable {
        var value: UInt64
        var text: String
    }

    static let baseLooks: UInt32 = 3

    var kind: UInt32
    var type: PTPDataType
    var labels: [Label]

    static func decode(_ data: Data) throws -> [CameraLabelList] {
        var reader = PTPReader(data)
        try reader.skip(8)
        let count = try reader.count(try reader.u32(), minimumSize: 8)
        var lists: [CameraLabelList] = []
        for _ in 0..<count {
            let kind = try reader.u32()
            let type = PTPDataType(rawValue: try reader.u16())
            let entries = try reader.count(try reader.u16(), minimumSize: 3)
            var labels: [Label] = []
            for _ in 0..<entries {
                guard let value = try PTPValue.decode(type, from: &reader).raw else {
                    throw PTPDecodingError.malformed("A label has no numeric value.")
                }
                labels.append(Label(value: value, text: try reader.text(Int(try reader.u16()))))
            }
            lists.append(CameraLabelList(kind: kind, type: type, labels: labels))
        }
        return lists
    }

    static func encode(_ lists: [CameraLabelList]) -> Data {
        var body = PTPWriter()
        body.put(UInt32(lists.count))
        for list in lists {
            body.put(list.kind)
            body.put(list.type.rawValue)
            body.put(UInt16(list.labels.count))
            for label in list.labels {
                PTPValue.integer(label.value).encode(as: list.type, into: &body)
                let text = Data(label.text.utf8) + [0]
                body.put(UInt16(text.count))
                body.put(text)
            }
        }
        var writer = PTPWriter()
        writer.put(UInt32(8))
        writer.put(UInt32(body.data.count))
        writer.put(body.data)
        return writer.data
    }
}

/// The dataset that carries a `.cube` to the camera with 0x921A.
struct LookUpload: Equatable {
    static let version: UInt32 = 100
    /// Upload parameter: a look file, first and only part.
    static let uploadParameter: UInt32 = 0x0002_0001
    static let installParameter: UInt32 = 0x0002_0000
    /// 0xD0C1, the largest dataset the camera takes.
    static let maximumBytes = 0x1F_FFF4

    var name: String
    var file: Data

    var encoded: Data {
        let nameBytes = Data(name.utf8) + [0]
        var writer = PTPWriter()
        writer.put(Self.version)
        writer.put(UInt32(0x18))
        writer.put(UInt32(nameBytes.count))
        writer.put(UInt32(0x18 + nameBytes.count))
        writer.put(UInt32(file.count))
        writer.put(UInt32(0))
        writer.put(nameBytes)
        writer.put(file)
        return writer.data
    }

    init(name: String, file: Data) {
        self.name = name
        self.file = file
    }

    init(_ data: Data) throws {
        var reader = PTPReader(data)
        guard try reader.u32() == Self.version else { throw PTPDecodingError.malformed("Unknown upload version.") }
        let nameOffset = Int(try reader.u32()), nameSize = Int(try reader.u32())
        let fileOffset = Int(try reader.u32()), fileSize = Int(try reader.u32())
        try reader.seek(nameOffset)
        name = try reader.text(nameSize)
        try reader.seek(fileOffset)
        file = Data(try reader.take(fileSize))
    }

    static func install(slot: LookSlot) -> Data {
        var writer = PTPWriter()
        writer.put(version)
        writer.put(UInt16(slot.number))
        return writer.data
    }
}
