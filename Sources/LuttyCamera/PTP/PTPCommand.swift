import Foundation

/// Every operation Lutty can send. Commands that delete, format, update firmware, reset or restore settings
/// are left out on purpose: code that cannot name them cannot send them.
public enum PTPOperation: UInt16, CaseIterable, Sendable {
    case deviceInfo = 0x1001
    case objectInfo = 0x1008
    case object = 0x1009
    case connect = 0x9201
    case extensionInfo = 0x9202
    case setProperty = 0x9205
    case control = 0x9207
    case properties = 0x9209
    case displayStrings = 0x9215
    case uploadLook = 0x921A
    case installLook = 0x921B
    case servers = 0x921F
    case setServer = 0x9220
    case captureDates = 0x923B
    case contents = 0x923C
    case readFile = 0x923D
    case previewImage = 0x923E
}

/// The buttons Lutty can press.
public enum CameraControl: UInt16, CaseIterable, Sendable {
    case halfPress = 0xD2C1
    case release = 0xD2C2
    case movieButton = 0xD2C8
    case touch = 0xD2E4
    case cancelTouch = 0xD2E5
    /// Moves a spot focus area. The touch commands do nothing in movie mode while its Touch Function is off.
    case focusSpot = 0xD2DC
}

enum PTPResponse {
    static let ok: UInt16 = 0x2001
    static let accessDenied: UInt16 = 0x200F
    /// Answers that mean "ask again shortly": operation not supported now, device busy, and Sony's own "not now".
    static let notNow: Set<UInt16> = [0x2005, 0x2019, 0xA106]
}

public enum PTPEventCode {
    public static let objectAdded: UInt16 = 0xC201
    public static let objectRemoved: UInt16 = 0xC202
    public static let propertyChanged: UInt16 = 0xC203
    public static let captured: UInt16 = 0xC206
    public static let uploadResult: UInt16 = 0xC214
    public static let focusStatus: UInt16 = 0xC223
    public static let movieResult: UInt16 = 0xC224
    public static let contentsChanged: UInt16 = 0xC234
}

/// Pseudo handles the camera serves in remote mode.
enum CameraObject {
    static let pendingImage: UInt32 = 0xFFFF_C001
    static let liveView: UInt32 = 0xFFFF_C002
}

public struct PTPCommand: Equatable, Sendable {
    public let operation: PTPOperation
    public let parameters: [UInt32]

    public init(_ operation: PTPOperation, _ parameters: [UInt32] = []) {
        self.operation = operation
        self.parameters = parameters
    }

    /// The request container ImageCaptureCore expects: length, type 1, code, transaction, parameters.
    public func container(transaction: UInt32) -> Data {
        PTPContainer(kind: .command, code: operation.rawValue, transaction: transaction, parameters: parameters).encoded
    }
}

public struct PTPReply: Equatable, Sendable {
    public let code: UInt16
    public let parameters: [UInt32]
    public let data: Data

    public init(code: UInt16 = 0x2001, parameters: [UInt32] = [], data: Data = Data()) {
        self.code = code
        self.parameters = parameters
        self.data = data
    }

    public var isOK: Bool { code == PTPResponse.ok }
}

public struct PTPEvent: Equatable, Sendable {
    public let code: UInt16
    public let parameters: [UInt32]

    public init(_ code: UInt16, _ parameters: [UInt32] = []) {
        self.code = code
        self.parameters = parameters
    }

    public init(container data: Data) throws {
        let container = try PTPContainer(data)
        guard container.kind == .event else { throw PTPDecodingError.malformed("Not an event container.") }
        self.init(container.code, container.parameters)
    }
}

struct PTPContainer: Equatable {
    enum Kind: UInt16 { case command = 1, data = 2, response = 3, event = 4 }

    let kind: Kind
    let code: UInt16
    let transaction: UInt32
    let parameters: [UInt32]

    init(kind: Kind, code: UInt16, transaction: UInt32, parameters: [UInt32] = []) {
        self.kind = kind
        self.code = code
        self.transaction = transaction
        self.parameters = parameters
    }

    init(_ data: Data) throws {
        var reader = PTPReader(data)
        let length = Int(try reader.u32())
        guard length >= 12, length <= data.count else {
            throw PTPDecodingError.malformed("A container states \(length) bytes but holds \(data.count).")
        }
        guard let kind = Kind(rawValue: try reader.u16()) else {
            throw PTPDecodingError.malformed("Unknown container type.")
        }
        self.kind = kind
        code = try reader.u16()
        transaction = try reader.u32()
        var parameters: [UInt32] = []
        while reader.offset + 4 <= length { parameters.append(try reader.u32()) }
        self.parameters = parameters
    }

    var encoded: Data {
        var writer = PTPWriter()
        writer.put(UInt32(12 + parameters.count * 4))
        writer.put(kind.rawValue)
        writer.put(code)
        writer.put(transaction)
        parameters.forEach { writer.put($0) }
        return writer.data
    }
}
