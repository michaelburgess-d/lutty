import AVFoundation
import DiskArbitration
import Foundation
import IOKit
import os

/// Finds Sony camera cards among mounted volumes: the camera in Mass Storage mode, or a card in a reader.
///
/// Disk Arbitration describes a volume without touching it, so network, internal and backup disks are left out before
/// any file access, and macOS never asks a person without a camera whether Lutty may read removable volumes. The one look at a candidate happens on its own queue, so a slow disk delays nothing else.
final class CardVolumeSource: PresenceSource, @unchecked Sendable {
    private struct Volume {
        /// Counts mounts, so a card that is taken out and put back is a new connection.
        var mount: Int
        var url: URL
        var name: String
        var isCard = false
    }

    /// Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "lutty.camera.volumes", qos: .utility)
    private var session: DASession?
    private var report: (@Sendable ([FoundCamera]) -> Void)?
    private var volumes: [String: Volume] = [:]
    private var mounts = 0

    func start(_ report: @escaping @Sendable ([FoundCamera]) -> Void) {
        queue.async { [self] in
            guard session == nil, let session = DASessionCreate(nil) else { return }
            self.session = session
            self.report = report
            // Watching lasts as long as the process, and `self` is kept for it.
            let context = Unmanaged.passRetained(self).toOpaque()
            let changed: DADiskAppearedCallback = { disk, context in
                guard let context else { return }
                Unmanaged<CardVolumeSource>.fromOpaque(context).takeUnretainedValue().update(disk)
            }
            DARegisterDiskAppearedCallback(session, nil, changed, context)
            // Mounting and ejecting change the path. The disk itself may stay.
            DARegisterDiskDescriptionChangedCallback(session, nil, [kDADiskDescriptionVolumePathKey] as CFArray, { disk, _, context in
                guard let context else { return }
                Unmanaged<CardVolumeSource>.fromOpaque(context).takeUnretainedValue().update(disk)
            }, context)
            DARegisterDiskDisappearedCallback(session, nil, { disk, context in
                guard let context else { return }
                Unmanaged<CardVolumeSource>.fromOpaque(context).takeUnretainedValue().remove(disk)
            }, context)
            DASessionSetDispatchQueue(session, queue)
        }
    }

    private func update(_ disk: DADisk) {
        guard let key = Self.key(disk) else { return }
        let description = DADiskCopyDescription(disk) as? [String: Any] ?? [:]
        guard let url = Self.candidate(description) else { return remove(disk) }
        guard volumes[key]?.url != url else { return }
        mounts += 1
        let mount = mounts, device = Self.usbDevice(disk), camera = Self.camera(vendor: device.vendor, product: device.product)
        volumes[key] = Volume(mount: mount, url: url, name: camera ?? "Camera card")
        DispatchQueue.global(qos: .utility).async { [self] in
            // Right after mounting, or while Finder reads the card too, a look can fail for a moment.
            guard (0..<3).contains(where: { attempt in
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
                return Self.looksLikeCard(url, isCamera: camera != nil)
            }) else { return }
            queue.async { [self] in
                guard volumes[key]?.mount == mount else { return }
                volumes[key]?.isCard = true
                publish()
            }
        }
    }

    private func remove(_ disk: DADisk) {
        guard let key = Self.key(disk), let old = volumes.removeValue(forKey: key), old.isCard else { return }
        publish()
    }

    private func publish() {
        report?(volumes.values.filter(\.isCard).sorted { $0.mount < $1.mount }.map {
            FoundCamera(key: "\($0.mount)", name: $0.name, link: .storage($0.url))
        })
    }

    private static func key(_ disk: DADisk) -> String? { DADiskGetBSDName(disk).map { String(cString: $0) } }

    /// Cards are formatted as exFAT, or as FAT32 up to 32 GB.
    private static let cardFormats: Set<String> = ["exfat", "msdos"]

    /// The mount point, if this is a removable or ejectable volume on a local disk, formatted as cards are.
    static func candidate(_ description: [String: Any]) -> URL? {
        func flag(_ key: CFString) -> Bool { description[key as String] as? Bool ?? false }
        guard !flag(kDADiskDescriptionVolumeNetworkKey),
              flag(kDADiskDescriptionMediaRemovableKey) || flag(kDADiskDescriptionMediaEjectableKey),
              let format = description[kDADiskDescriptionVolumeKindKey as String] as? String, cardFormats.contains(format) else { return nil }
        return description[kDADiskDescriptionVolumePathKey as String] as? URL
    }

    private static let sonyVendor = 0x054C

    /// The USB device a disk belongs to: the camera itself, or a card reader.
    private static func usbDevice(_ disk: DADisk) -> (vendor: Int?, product: String?) {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return (nil, nil) }
        defer { IOObjectRelease(media) }
        func property(_ name: String) -> Any? {
            IORegistryEntrySearchCFProperty(media, kIOServicePlane, name as CFString, nil,
                                            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        }
        return (property("idVendor") as? Int, property("USB Product Name") as? String)
    }

    /// The name of the camera that holds the card, since cards are called "Untitled". Nil for a card reader, which
    /// Sony makes too.
    static func camera(vendor: Int?, product: String?) -> String? {
        guard vendor == sonyVendor, let product, ["ILCE", "ILME", "ZV-", "DSC-"].contains(where: product.hasPrefix) else { return nil }
        return FoundCamera.displayName(product)
    }

    /// Looks for folders only Sony cameras make. Cards of other makers are left alone, because Lutty does not know
    /// their RAW files and would leave them behind without a word.
    ///
    /// A camera also mounts a small volume of its own, `PMHOME`, which has none of them. macOS may refuse before the
    /// person allowed removable volumes. The camera itself still counts then, so the desk opens and can say what to allow.
    static func looksLikeCard(_ volume: URL, isCamera: Bool = false) -> Bool {
        for folder in ["PRIVATE/M4ROOT", "PRIVATE/SONY"] {
            var info = stat()
            guard stat(volume.appending(path: folder).path, &info) == 0 else {
                if errno == EPERM || errno == EACCES { return isCamera }
                continue
            }
            if info.st_mode & S_IFMT == S_IFDIR { return true }
        }
        do {
            return try CardFolder.entries(volume.appending(path: "DCIM"), on: volume).contains {
                $0.isFolder && $0.url.lastPathComponent.wholeMatch(of: /[0-9]{3}MSDCF/) != nil
            }
        } catch { return isCamera && error as? CameraError == .card(CardAccess.notAllowed) }
    }
}

/// Finds a Sony camera that is in USB Streaming mode. Listing capture devices asks for no permission: macOS only
/// asks when a program opens one or calls `requestAccess`, and neither happens here.
final class StreamingCameraSource: PresenceSource, @unchecked Sendable {
    private let queue = DispatchQueue(label: "lutty.camera.streaming", qos: .utility)
    private var discovery: AVCaptureDevice.DiscoverySession?
    private var observation: NSKeyValueObservation?

    func start(_ report: @escaping @Sendable ([FoundCamera]) -> Void) {
        // The first listing starts macOS's capture service, which takes up to a second.
        queue.async { [self] in
            guard discovery == nil else { return }
            let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
            self.discovery = discovery
            observation = discovery.observe(\.devices, options: [.initial, .new]) { session, _ in
                report(session.devices.compactMap {
                    Self.camera(id: $0.uniqueID, name: $0.localizedName, maker: $0.manufacturer, model: $0.modelID)
                })
            }
        }
    }

    /// 1356 is Sony's USB vendor number.
    static func camera(id: String, name: String, maker: String, model: String) -> FoundCamera? {
        guard maker.localizedCaseInsensitiveContains("sony") || model.contains("VendorID_1356 ")
                || model.hasSuffix("VendorID_1356") else { return nil }
        return FoundCamera(key: id, name: FoundCamera.displayName(name), link: .streaming(deviceID: id))
    }
}
