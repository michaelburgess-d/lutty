import Foundation
import Network
import SystemConfiguration

/// One IPv4 address of this Mac on a local network, and who else is on that network.
public struct LocalAddress: Equatable, Sendable, Identifiable {
    /// Such as `en0`.
    public var interface: String
    public var address: String
    private var number: UInt32
    private var mask: UInt32

    public var id: String { "\(interface) \(address)" }
    var isLoopback: Bool { number >> 24 == 127 }

    init?(interface: String, address: String, mask: String) {
        guard let number = Self.number(address), let mask = Self.number(mask) else { return nil }
        self.interface = interface
        self.address = address
        self.number = number
        self.mask = mask
    }

    /// Only the network's own members may connect. Traffic from elsewhere never gets as far as a password.
    func reaches(_ peer: String) -> Bool {
        guard let peer = Self.number(peer) else { return false }
        return peer & mask == number & mask
    }

    /// Plain FTP must stay inside a home, a studio or a phone's hotspot, so public addresses are never offered.
    private var isPrivate: Bool {
        number >> 24 == 10 || number >> 20 == 0xAC1 || number >> 16 == 0xC0A8
    }

    private static func number(_ text: String) -> UInt32? {
        IPv4Address(text).map { $0.rawValue.reduce(0) { $0 << 8 | UInt32($1) } }
    }

    // MARK: This Mac

    /// Every address a camera could reach, the one that carries this Mac's traffic first.
    public static func all() -> [LocalAddress] {
        let primary = primaryInterface()
        return system().filter { $0.isPrivate && !$0.isLoopback }
            .sorted { ($0.interface == primary ? 0 : 1, $0.interface) < ($1.interface == primary ? 0 : 1, $1.interface) }
    }

    /// An interface or address the person named. Loopback counts too, for tests.
    public static func named(_ name: String) -> LocalAddress? {
        system().first { ($0.isPrivate || $0.isLoopback) && ($0.interface == name || $0.address == name) }
    }

    private static func system() -> [LocalAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { entry -> LocalAddress? in
            // Tunnels are point to point: nobody but the far end is on them.
            guard let entry = entry?.pointee, entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_POINTOPOINT) == 0,
                  let address = text(entry.ifa_addr), let mask = text(entry.ifa_netmask) else { return nil }
            return LocalAddress(interface: String(cString: entry.ifa_name), address: address, mask: mask)
        }
    }

    private static func text(_ address: UnsafeMutablePointer<sockaddr>?) -> String? {
        guard let address, address.pointee.sa_family == UInt8(AF_INET) else { return nil }
        let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr.bigEndian }
        return (0..<4).map { String(bytes >> (24 - 8 * UInt32($0)) & 0xFF) }.joined(separator: ".")
    }

    private static func primaryInterface() -> String? {
        let store = SCDynamicStoreCreate(nil, "Lutty" as CFString, nil, nil)
        let state = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return state?["PrimaryInterface"] as? String
    }
}
