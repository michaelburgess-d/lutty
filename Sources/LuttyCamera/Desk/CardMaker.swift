import Foundation

/// How Lutty recognises a maker's card or connected storage device, and what it can do.
public struct CardMaker: Hashable, Sendable {
    public enum ID: String, CaseIterable, Hashable, Sendable {
        case sony
        case dji
    }

    /// A camera or drone identified on the USB bus.
    public struct USBIdentity: Hashable, Sendable {
        public var maker: CardMaker
        public var name: String

        public init(maker: CardMaker, name: String) {
            self.maker = maker
            self.name = name
        }
    }

    public static let sonyVendor = 0x054C
    public static let djiVendor = 0x2CA3
    public static let djiAvata2Product = 0x0020

    public var id: ID
    /// Name shown when a card of this maker is mounted through a generic reader.
    public var readerName: String
    public var capabilities: SourceCapabilities

    public init(id: ID, readerName: String, capabilities: SourceCapabilities) {
        self.id = id
        self.readerName = readerName
        self.capabilities = capabilities
    }

    public static let sony = CardMaker(id: .sony, readerName: "Camera card", capabilities: .sony)
    public static let dji = CardMaker(id: .dji, readerName: "DJI drone", capabilities: .dji)
    public static let all: [CardMaker] = [.sony, .dji]

    /// Identifies a directly connected USB device.
    ///
    /// For DJI devices only the vendor and product numbers are ever consulted; the USB product string is never read or
    /// used because it carries the device serial number.
    public static func usbDevice(vendor: Int?, productID: Int?, sonyProductName: String? = nil) -> USBIdentity? {
        switch vendor {
        case djiVendor:
            let name = productID == djiAvata2Product ? "DJI Avata 2" : "DJI drone"
            return USBIdentity(maker: .dji, name: name)
        case sonyVendor:
            guard let sonyProductName, ["ILCE", "ILME", "ZV-", "DSC-"].contains(where: sonyProductName.hasPrefix) else { return nil }
            return USBIdentity(maker: .sony, name: FoundCamera.displayName(sonyProductName))
        default:
            return nil
        }
    }

    /// Whether `volume` has this maker's folder layout.
    ///
    /// When macOS refuses removable-volume access before the person allows it, a directly connected device of this
    /// maker still counts so the Camera page opens and can explain what to allow.
    public func matches(_ volume: URL, isConnectedDevice: Bool = false) -> Bool {
        switch id {
        case .sony:
            for folder in ["PRIVATE/M4ROOT", "PRIVATE/SONY"] {
                var info = stat()
                guard stat(volume.appending(path: folder).path(percentEncoded: false), &info) == 0 else {
                    if errno == EPERM || errno == EACCES { return isConnectedDevice }
                    continue
                }
                if info.st_mode & S_IFMT == S_IFDIR { return true }
            }
            do {
                return try CardFolder.entries(volume.appending(path: "DCIM"), on: volume).contains {
                    $0.isFolder && $0.url.lastPathComponent.wholeMatch(of: /[0-9]{3}MSDCF/) != nil
                }
            } catch {
                return isConnectedDevice && error as? CameraError == .card(CardAccess.notAllowed)
            }
        case .dji:
            do {
                return try CardFolder.entries(volume.appending(path: "DCIM"), on: volume).contains {
                    $0.isFolder && $0.url.lastPathComponent.wholeMatch(of: /DJI_[0-9]{3}/) != nil
                }
            } catch {
                return isConnectedDevice && error as? CameraError == .card(CardAccess.notAllowed)
            }
        }
    }

    /// Recognises a mounted card volume, refusing unknown makers.
    public static func recognise(_ volume: URL, usbMaker: CardMaker? = nil) -> CardMaker? {
        if let usbMaker, usbMaker.matches(volume, isConnectedDevice: true) { return usbMaker }
        for maker in all where maker != usbMaker {
            if maker.matches(volume, isConnectedDevice: false) { return maker }
        }
        return nil
    }

    /// Recognises a set of volumes belonging to one device.
    public static func recognise(_ volumes: [URL], usbMaker: CardMaker? = nil) -> CardMaker? {
        volumes.compactMap { recognise($0, usbMaker: usbMaker) }.first
    }

    /// Folders on `volume` that hold this maker's photos and clips.
    public func mediaFolders(on volume: URL) throws -> [URL] {
        var folders = try CardFolder.entries(volume.appending(path: "DCIM"), on: volume).filter(\.isFolder).map(\.url)
        if id == .sony {
            folders.append(volume.appending(path: "PRIVATE/M4ROOT/CLIP"))
        }
        return folders
    }
}
