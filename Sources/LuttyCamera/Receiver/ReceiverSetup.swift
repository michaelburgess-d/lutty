import Foundation

/// The user name and password the camera logs in with. The password is made by Lutty, is new for each setup and is
/// never shown.
public struct ReceiverLogin: Equatable, Sendable {
    public var user: String
    var password: Secret

    /// 24 characters from 32 are 120 bits. Letters and digits only, so the camera cannot stumble over one.
    public static func make() -> ReceiverLogin {
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        var random = SystemRandomNumberGenerator()
        return ReceiverLogin(user: "lutty", password: Secret(String((0..<24).map { _ in letters.randomElement(using: &random) ?? "x" })))
    }
}

public enum ReceiverError: LocalizedError, Equatable, Sendable {
    case notSetUp
    case noNetwork
    /// The camera still sends to `old`.
    case addressChanged(old: String, new: String?)
    case portInUse(UInt16)
    /// Nothing reaches the open port, most likely because of the macOS firewall.
    case blocked
    case folder(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notSetUp: "Receiving is not set up. Connect the camera by USB and set it up once."
        case .noNetwork: "This Mac is on no local network the camera could join. Connect both to the same Wi-Fi or hotspot."
        case .addressChanged(let old, let new):
            "This Mac's network address changed\(new.map { " from \(old) to \($0)" } ?? ", it is no longer \(old)"). The camera still "
                + "sends to the old one. Connect it by USB and set receiving up again."
        case .portInUse(let port): "Port \(port) is in use. Another copy of Lutty may be receiving already."
        case .blocked:
            "Nothing can reach Lutty's port on this Mac. The macOS firewall is the likely cause: check that Lutty is allowed "
                + "in System Settings, Network, Firewall, Options."
        case .folder(let reason), .network(let reason): reason
        }
    }
}

/// What the camera was told about this Mac.
public struct ReceiverSetup: Equatable, Sendable {
    public static let defaultPort: UInt16 = 2121

    public var interface: String
    public var address: String
    public var port: UInt16
    public var login: ReceiverLogin
    /// What the camera sent, and where, before Lutty was set up. Put back when receiving is turned off.
    public var before: SendingChoices?

    public init(at address: LocalAddress, port: UInt16 = ReceiverSetup.defaultPort, login: ReceiverLogin = .make()) {
        interface = address.interface
        self.address = address.address
        self.port = port
        self.login = login
    }

    /// The address to listen on, or an error when this Mac no longer has it.
    public func currentAddress() throws -> LocalAddress {
        if let same = LocalAddress.named(address) { return same }
        throw ReceiverError.addressChanged(old: address, new: LocalAddress.all().first?.address)
    }
}

/// Keeps the setup in one private file. Not in the Keychain: Lutty has no Apple signing identity, so macOS would ask
/// the person again for the app, for the command line and after every update. The password only lets someone on the
/// same network add photos to one folder, and only while Lutty receives.
public struct ReceiverSetupStore: Sendable {
    private struct Contents: Codable {
        var version = 1
        var interface, address, user, password: String
        var port: UInt16
        var before: SendingChoices?
    }

    let file: URL

    public init(file: URL) { self.file = file }

    /// `LUTTY_STATE_DIR` moves it, which tests and the command-line suite use.
    public static let standard: ReceiverSetupStore = {
        ReceiverSetupStore(file: CameraFolders.base("LUTTY_STATE_DIR", or: .applicationSupportDirectory).appending(path: "camera-receiver.json"))
    }()

    /// Nil when receiving was never set up. A damaged file counts as that too, since setting up again repairs it.
    public func load() -> ReceiverSetup? {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Contents.self, from: data),
              saved.version == 1, let address = LocalAddress(interface: saved.interface, address: saved.address, mask: "255.255.255.255")
        else { return nil }
        var setup = ReceiverSetup(at: address, port: saved.port, login: ReceiverLogin(user: saved.user, password: Secret(saved.password)))
        setup.before = saved.before
        return setup
    }

    public func remove() throws {
        guard unlink(file.path) != 0, errno != ENOENT else { return }
        throw ReceiverError.folder("The receiver's login could not be removed: \(String(cString: strerror(errno))).")
    }

    public func save(_ setup: ReceiverSetup) throws {
        let contents = Contents(interface: setup.interface, address: setup.address, user: setup.login.user,
                                password: setup.login.password.text, port: setup.port, before: setup.before)
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Private from the first byte: written to a new file only this person can open, then moved into place.
            let new = folder.appending(path: ".camera-receiver-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: new.path, contents: try JSONEncoder().encode(contents),
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard rename(new.path, file.path) == 0 else {
                let reason = String(cString: strerror(errno))
                try? FileManager.default.removeItem(at: new)
                throw ReceiverError.folder(reason)
            }
        } catch {
            throw ReceiverError.folder("The receiver's login could not be saved: \(error.localizedDescription)")
        }
    }
}
