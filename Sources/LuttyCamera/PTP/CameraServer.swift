import Foundation

/// Text that must not appear in a log, an error or a debugger printout.
public struct Secret: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let text: String

    public init(_ text: String) { self.text = text }
    public var isEmpty: Bool { text.isEmpty }
    public var description: String { text.isEmpty ? "none" : "hidden" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// One of the nine places in the camera where it can send files to over the network.
public struct CameraServer: Equatable, Sendable, Identifiable {
    /// From 1 to 9, as the camera counts them.
    public var id: UInt16
    public var name: String
    public var host: String
    public var port: UInt16
    public var user: String
    public var hasPassword: Bool
    /// Always empty when it comes from the camera, which never gives a password back.
    var password: Secret
    public var isPassive: Bool
    public var folder: String
    /// What Lutty does not choose stays as the camera gave it.
    var kind: UInt8 = 1
    var security: UInt8 = 1
    var hierarchy: UInt8 = 1
    var overwrite: UInt8 = 1
    var certificateError: UInt8 = 2

    /// The camera refuses an entry without a host, so an entry without one was never filled in.
    public var isEmpty: Bool { host.isEmpty }

    init(id: UInt16, name: String = "", host: String = "", port: UInt16 = 21, user: String = "", password: Secret = Secret(""),
         isPassive: Bool = true, folder: String = "") {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        hasPassword = !password.isEmpty
        self.password = password
        self.isPassive = isPassive
        self.folder = folder
    }

    /// Changes where this entry leads. An unused entry's other fields stay as the camera had them.
    mutating func point(to host: String, port: UInt16, user: String, password: Secret) {
        name = ServerList.ownName
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        hasPassword = !password.isEmpty
        isPassive = true
        security = 1
    }

    /// Whether both lead to the same place. The password cannot be compared.
    func leadsTo(_ other: CameraServer) -> Bool {
        id == other.id && name == other.name && host == other.host && port == other.port && user == other.user
            && hasPassword == other.hasPassword && isPassive == other.isPassive && folder == other.folder && security == other.security
    }
}

/// The dataset of operations 0x921F and 0x9220.
enum ServerList {
    static let version: UInt32 = 0x66
    /// Lutty's own entry is known by this name. The camera shows eight characters.
    static let ownName = "Lutty"
    /// An address reserved for examples, which leads nowhere. An entry cannot be cleared, only pointed at it.
    static let nowhere = "192.0.2.1"

    static func decode(_ data: Data) throws -> [CameraServer] {
        var reader = PTPReader(data)
        try reader.seek(Int(try reader.u32()))
        guard try reader.u32() >= version else { throw PTPDecodingError.malformed("Unknown server list version.") }
        // The smallest entry has empty texts.
        let count = try reader.count(try reader.u32(), minimumSize: 21)
        return try (0..<count).map { _ in try entry(from: &reader) }
    }

    private static func entry(from reader: inout PTPReader) throws -> CameraServer {
        func text() throws -> String { String(decoding: try reader.take(Int(try reader.u16())), as: UTF8.self) }
        let id = try reader.u16(), kind = try reader.u8()
        var server = CameraServer(id: id, name: try text(), host: try text(), port: try reader.u16(), user: try text())
        server.kind = kind
        server.hasPassword = try reader.u8() != 0
        server.password = Secret(try text())
        server.isPassive = try reader.u8() == 2
        server.folder = try text()
        server.security = try reader.u8()
        server.hierarchy = try reader.u8()
        server.overwrite = try reader.u8()
        server.certificateError = try reader.u8()
        return server
    }

    static func encode(_ servers: [CameraServer]) -> Data {
        var body = PTPWriter()
        func put(_ text: String) {
            let bytes = Data(text.utf8.prefix(Int(UInt16.max)))
            body.put(UInt16(bytes.count))
            body.put(bytes)
        }
        body.put(version)
        body.put(UInt32(servers.count))
        for server in servers {
            body.put(server.id)
            body.put(server.kind)
            put(server.name)
            put(server.host)
            body.put(server.port)
            put(server.user)
            body.put(UInt8(server.hasPassword ? 1 : 0))
            put(server.password.text)
            body.put(UInt8(server.isPassive ? 2 : 1))
            put(server.folder)
            for value in [server.security, server.hierarchy, server.overwrite, server.certificateError] { body.put(value) }
        }
        var writer = PTPWriter()
        writer.put(UInt32(8))
        writer.put(UInt32(body.data.count))
        writer.put(body.data)
        return writer.data
    }
}
