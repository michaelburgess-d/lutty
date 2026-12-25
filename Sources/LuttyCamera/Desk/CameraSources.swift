import AVFoundation
import DiskArbitration
import Foundation
import IOKit
import os

/// Finds recognised camera and drone cards among mounted volumes: by cable in Mass Storage mode, or in a reader.
///
/// Disk Arbitration describes a volume without touching it, so network, internal and backup disks are left out before
/// any file access, and macOS never asks a person without a camera whether Lutty may read removable volumes. The one look at a candidate happens on its own queue, so a slow disk delays nothing else.
final class CardVolumeSource: PresenceSource, @unchecked Sendable {
    struct VolumeEntry: Sendable {
        /// Counts mounts, so a card that is taken out and put back is a new connection.
        var mount: Int
        /// Volumes mounted on the same physical USB device share a group key so they appear as one list.
        var groupKey: String
        var url: URL
        var name: String
        var maker: CardMaker?
        var locationID: Int?
        var isCard = false
        var isChecking = false
    }

    /// Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "lutty.camera.volumes", qos: .utility)
    private let checking = OSAllocatedUnfairLock(initialState: false)
    private var session: DASession?
    private var report: (@Sendable ([FoundCamera]) -> Void)?
    private var volumes: [String: VolumeEntry] = [:]
    private var mounts = 0
    /// Drone storage that has appeared and not mounted yet, by disk.
    private var mounting: Set<String> = []

    var isCheckingVolumes: Bool { checking.withLock { $0 } }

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
        guard let url = Self.candidate(description) else {
            if volumes[key] == nil, Self.isCardFormat(description), Self.usbDevice(disk).identity?.maker == .dji {
                return waitToMount(key)
            }
            return remove(disk)
        }
        guard volumes[key]?.url != url else { return }
        mounting.remove(key)
        mounts += 1
        let mount = mounts, device = Self.usbDevice(disk)
        let groupKey: String
        if let identity = device.identity, identity.maker == .dji, let locationID = device.locationID {
            groupKey = volumes.values.first { $0.locationID == locationID && $0.maker == .dji }?.groupKey
                ?? "usb-\(locationID)-\(mount)"
        } else {
            groupKey = "vol-\(mount)"
        }
        volumes[key] = VolumeEntry(mount: mount, groupKey: groupKey, url: url,
                                   name: device.identity?.name ?? "Camera card",
                                   maker: device.identity?.maker, locationID: device.locationID,
                                   isChecking: true)
        syncChecking()
        DispatchQueue.global(qos: .utility).async { [self] in
            // Right after mounting, or while Finder reads the card too, a look can fail for a moment.
            var recognised: CardMaker?
            for attempt in 0..<3 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
                if let maker = CardMaker.recognise(url, usbMaker: device.identity?.maker) {
                    recognised = maker
                    break
                }
            }
            queue.async { [self] in
                guard volumes[key]?.mount == mount else { return }
                volumes[key]?.isChecking = false
                if let recognised {
                    volumes[key]?.isCard = true
                    volumes[key]?.maker = recognised
                    if device.identity == nil { volumes[key]?.name = recognised.readerName }
                    publish()
                }
                syncChecking()
            }
        }
    }

    private func remove(_ disk: DADisk) {
        guard let key = Self.key(disk) else { return }
        mounting.remove(key)
        let old = volumes.removeValue(forKey: key)
        syncChecking()
        if old?.isCard == true { publish() }
    }

    /// A card takes up to ten seconds to mount. After that it was ejected, or can't be read.
    private func waitToMount(_ key: String) {
        guard mounting.insert(key).inserted else { return }
        syncChecking()
        queue.asyncAfter(deadline: .now() + 12) { [self] in
            mounting.remove(key)
            syncChecking()
        }
    }

    private func syncChecking() {
        let pending = !mounting.isEmpty || volumes.values.contains { $0.isChecking && $0.maker == .dji }
        checking.withLock { $0 = pending }
    }

    private func publish() {
        report?(Self.group(Array(volumes.values)))
    }

    /// Joins recognised volumes belonging to the same USB device into a single presence.
    static func group(_ entries: [VolumeEntry]) -> [FoundCamera] {
        let ready = entries.filter(\.isCard).sorted { $0.mount < $1.mount }
        var order: [String] = []
        var grouped: [String: [VolumeEntry]] = [:]
        for entry in ready {
            if grouped[entry.groupKey] == nil { order.append(entry.groupKey) }
            grouped[entry.groupKey, default: []].append(entry)
        }
        return order.compactMap { key in
            guard let list = grouped[key], let first = list.first else { return nil }
            let maker = first.maker ?? .sony
            return FoundCamera(key: key, name: first.name, link: .storage(list.map(\.url)), capabilities: maker.capabilities)
        }
    }

    private static func key(_ disk: DADisk) -> String? { DADiskGetBSDName(disk).map { String(cString: $0) } }

    /// Cards are formatted as exFAT, or as FAT32 up to 32 GB.
    private static let cardFormats: Set<String> = ["exfat", "msdos"]

    /// The mount point, if this is a removable or ejectable volume on a local disk, formatted as cards are.
    static func candidate(_ description: [String: Any]) -> URL? {
        guard isCardFormat(description) else { return nil }
        return description[kDADiskDescriptionVolumePathKey as String] as? URL
    }

    private static func isCardFormat(_ description: [String: Any]) -> Bool {
        func flag(_ key: CFString) -> Bool { description[key as String] as? Bool ?? false }
        guard !flag(kDADiskDescriptionVolumeNetworkKey),
              flag(kDADiskDescriptionMediaRemovableKey) || flag(kDADiskDescriptionMediaEjectableKey),
              let format = description[kDADiskDescriptionVolumeKindKey as String] as? String else { return false }
        return cardFormats.contains(format)
    }

    /// The USB device a disk belongs to: the camera or drone itself, or a card reader.
    ///
    /// Walks parents once to the nearest `IOUSBHostDevice` and reads all properties from that single entry so values
    /// never come from a parent hub; queries `USB Product Name` solely for Sony.
    private static func usbDevice(_ disk: DADisk) -> (identity: CardMaker.USBIdentity?, locationID: Int?) {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return (nil, nil) }
        defer { IOObjectRelease(media) }
        let device = nearestUSBDevice(for: media)
        guard device != 0 else { return (nil, nil) }
        defer { IOObjectRelease(device) }
        func property(_ name: String) -> Any? {
            IORegistryEntryCreateCFProperty(device, name as CFString, nil, 0)?.takeRetainedValue()
        }
        guard let vendor = property("idVendor") as? Int else { return (nil, nil) }
        let productID = property("idProduct") as? Int
        let locationID = property("locationID") as? Int
        let sonyProductName = vendor == CardMaker.sonyVendor ? property("USB Product Name") as? String : nil
        return (CardMaker.usbDevice(vendor: vendor, productID: productID, sonyProductName: sonyProductName), locationID)
    }

    /// Nearest ancestor `IOUSBHostDevice` for `media`, or 0 if not on USB. Caller releases a non-zero return.
    private static func nearestUSBDevice(for media: io_registry_entry_t) -> io_registry_entry_t {
        var iterator: io_iterator_t = 0
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard IORegistryEntryCreateIterator(media, kIOServicePlane, options, &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 { return entry }
            IOObjectRelease(entry)
        }
        return 0
    }

    /// Looks for folders of a recognised maker. Cards of unknown makers are left alone.
    static func looksLikeCard(_ volume: URL, isCamera: Bool = false) -> Bool {
        CardMaker.recognise(volume, usbMaker: isCamera ? .sony : nil) != nil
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
                report(session.devices.compactMap { device in
                    guard Self.isSony(maker: device.manufacturer, model: device.modelID) else { return nil }
                    return Self.camera(id: device.uniqueID, name: device.localizedName, maker: device.manufacturer, model: device.modelID)
                })
            }
        }
    }

    /// 1356 is Sony's USB vendor number.
    static func isSony(maker: String, model: String) -> Bool {
        maker.localizedCaseInsensitiveContains("sony") || model.contains("VendorID_1356 ")
            || model.hasSuffix("VendorID_1356")
    }

    static func camera(id: String, name: String, maker: String, model: String) -> FoundCamera? {
        guard isSony(maker: maker, model: model) else { return nil }
        return FoundCamera(key: id, name: FoundCamera.displayName(name), link: .streaming(deviceID: id))
    }
}
