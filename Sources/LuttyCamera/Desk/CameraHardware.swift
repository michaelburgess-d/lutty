import CoreGraphics
import Foundation
import ImageIO
import IOKit
import UniformTypeIdentifiers

/// The one watcher and the one connector a process uses, real or simulated.
///
/// `LUTTY_CAMERA` replaces the hardware, for tests and screenshots. Any value keeps Lutty off a real camera:
///
///     simulated                 a camera in Remote Shoot mode with two photos and a clip
///     simulated:/folder         the same with the photos and clips from that folder
///     simulated-storage:/path   that folder as a mounted card
///     simulated-streaming       a webcam
///     simulated-transfer        a camera in MTP mode
///     simulated-blocked         a camera on USB that macOS does not let Lutty use
///     simulated-none            nothing connected
///
/// Any value also puts made-up pictures in place of Apple Photos and of an iPhone, those from the same folder if there is
/// one. `LUTTY_PHOTOS=refused` then stands for Photos that Lutty may not read, and for a locked iPhone.
public struct CameraHardware: Sendable {
    public let watcher: any CameraWatching
    public let connector: any CameraConnector
    /// The name of a Sony camera on the USB bus, whether or not macOS lets Lutty use it.
    ///
    /// Before macOS hands over a camera it asks once whether Lutty may use removable volumes. Until the person
    /// answers, and after a refusal, it lists no camera and gives no reason. The bus still shows it.
    public let cameraOnUSB: @Sendable () -> String?
    /// The display name of a Sony camera on the USB bus, or nil if none is connected.
    public let sonyOnUSB: @Sendable () -> String?
    /// Apple Photos and an iPhone on a cable.
    public let photos: PhotoSources

    public static let current = CameraHardware(environment: ProcessInfo.processInfo.environment)

    init(environment: [String: String]) {
        guard let value = environment["LUTTY_CAMERA"], !value.isEmpty else {
            connector = ImageCaptureConnector.shared
            watcher = CameraWatcher(connector: .shared)
            cameraOnUSB = { Self.findOnUSB(onlySony: false) }
            sonyOnUSB = { Self.findOnUSB(onlySony: true) }
            photos = .real
            return
        }
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        let folders: [URL] = parts.count == 2
            ? parts[1].split(separator: ":").map { URL(filePath: String($0), directoryHint: .isDirectory) }
            : []
        let folder = folders.first
        let link: CameraLink? = switch parts[0] {
        case "simulated": .remote
        case "simulated-storage", "simulated-drone": folders.isEmpty ? nil : .storage(folders)
        case "simulated-streaming": .streaming(deviceID: "simulated")
        case "simulated-transfer": .transferOnly
        default: nil
        }
        if case .storage(let urls) = link {
            if parts[0] == "simulated-drone" {
                let device = CardMaker.usbDevice(vendor: CardMaker.djiVendor, productID: CardMaker.djiAvata2Product,
                                                 sonyProductName: environment["LUTTY_CAMERA_USB_PRODUCT"])
                watcher = SimulatedWatcher(link, name: device?.name ?? "DJI Avata 2", capabilities: device?.maker.capabilities ?? .dji)
            } else if let maker = CardMaker.recognise(urls), maker == .dji {
                watcher = SimulatedWatcher(link, name: maker.readerName, capabilities: maker.capabilities)
            } else {
                watcher = SimulatedWatcher(link, name: urls.first?.lastPathComponent ?? "Camera card")
            }
        } else if parts[0] == "simulated-cards" {
            let list = folders.enumerated().map { index, url in
                let maker = CardMaker.recognise(url)
                return FoundCamera(key: "simulated-\(index)", name: maker?.readerName ?? url.lastPathComponent,
                                   link: .storage([url]), capabilities: maker?.capabilities ?? .sony)
            }
            watcher = SimulatedWatcher(found: list)
        } else {
            watcher = SimulatedWatcher(link)
        }
        cameraOnUSB = { value == "simulated-blocked" ? "Sony A7C II" : nil }
        sonyOnUSB = { value == "simulated-blocked" ? "Sony A7C II" : nil }
        let photosAccess: PhotosAccess = switch environment["LUTTY_PHOTOS"] {
        case "refused": .refused
        case "limited": .limited
        case "not-asked": .notAsked
        default: .allowed
        }
        photos = .pretend(access: photosAccess) {
            folder.map(SimulatedCamera.stock) ?? SimulatedCamera.phoneStock()
        }
        connector = SimulatedConnector(SimulatedCamera(isPlugged: link == .remote) {
            folder.map(SimulatedCamera.stock) ?? SimulatedCamera.demoStock()
        })
    }

    private static func findOnUSB(onlySony: Bool = false) -> String? {
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &devices) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(devices) }
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            func property(_ name: String) -> Any? { IORegistryEntryCreateCFProperty(device, name as CFString, nil, 0)?.takeRetainedValue() }
            guard let vendor = property("idVendor") as? Int else { continue }
            if onlySony, vendor != CardMaker.sonyVendor { continue }
            let productID = property("idProduct") as? Int
            let sonyProductName = vendor == CardMaker.sonyVendor ? property("USB Product Name") as? String : nil
            if let found = CardMaker.usbDevice(vendor: vendor, productID: productID, sonyProductName: sonyProductName) {
                return found.name
            }
        }
        return nil
    }
}

extension SimulatedCamera {
    /// The photos and clips below `folder`, each with what its own file says about it.
    static func stock(from folder: URL) -> [Stock] {
        var groups: [String: VolumeRoll.Group] = [:]
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        for case let url as URL in files ?? .init() {
            guard let kind = CardFile.Kind(fileExtension: url.pathExtension), let reader = try? CardFileReader(url) else { continue }
            let stem = url.deletingPathExtension().lastPathComponent
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let key = "\(url.deletingLastPathComponent().path)/\(stem)"
            guard groups[key]?.files.contains(where: { $0.kind == kind }) != true else { continue }
            groups[key, default: .init(stem: stem, files: [])].files.append(
                .init(url: url, kind: kind, size: UInt64(reader.size), modified: modified, isLocked: false))
        }
        return groups.values.flatMap(VolumeRoll.read).map { item, files in Stock(item: item, files: files.map { ($0.kind, $0.url) }) }
            .sorted { $0.item.taken < $1.item.taken }
    }

    /// Two photos and a clip. The JPEGs are real pictures. The RAW and the clip have the right size only.
    static func demoStock() -> [Stock] {
        let folder = ProcessTempFolder.folder(prefix: ProcessTempFolder.simulatedCameraPrefix)
        let start: UInt64 = 1_797_900_000_000
        func entry(_ name: String, _ second: UInt64, _ kinds: [CardFile.Kind], _ change: (inout RollItem) -> Void = { _ in }) -> Stock {
            let taken = CameraClock(milliseconds: start + second * 1000)
            var item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: kinds == [.movie] ? .clip : .photo, taken: taken)
            change(&item)
            let files = kinds.map { kind -> (CardFile.Kind, URL) in
                let url = folder.appending(path: "\(name).\(kind == .jpeg ? "JPG" : kind == .raw ? "ARW" : "MP4")")
                if kind == .jpeg { demoPhoto(taken, to: url) } else {
                    try? Data((0..<400_000).map { UInt8(truncatingIfNeeded: ($0 &* 167) >> ($0 & 3)) }).write(to: url)
                }
                return (kind, url)
            }
            return Stock(item: item, files: files.map { (kind: $0.0, url: $0.1) })
        }
        return [entry("DSC90001", 1, [.jpeg, .raw]) { $0.rating = 5; $0.isProtected = true },
                entry("DSC90002", 2, [.jpeg]),
                entry("C9001", 3, [.movie]) { $0.isSLog3 = true; $0.hasShotMarks = true }]
    }

    /// Three photos and a clip, as an iPhone names them. The clip has the right size only.
    static func phoneStock() -> [Stock] {
        let folder = ProcessTempFolder.folder(prefix: ProcessTempFolder.simulatedCameraPrefix).appending(path: "iphone", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (1...4).map { number in
            let name = "IMG_200\(number)", isClip = number == 3
            let taken = CameraClock(milliseconds: 1_797_900_000_000 + UInt64(number) * 60_000)
            let url = folder.appending(path: "\(name).\(isClip ? "MOV" : "JPG")")
            if isClip { try? Data(count: 400_000).write(to: url) } else { demoPhoto(taken, to: url) }
            let item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: isClip ? .clip : .photo, taken: taken, hasJPEG: !isClip)
            return Stock(item: item, files: [(kind: isClip ? .movie : .jpeg, url: url)])
        }
    }

    /// A small landscape of plain shapes, with the tags a camera writes.
    private static func demoPhoto(_ taken: CameraClock, to url: URL) {
        let width = 1920, height = 1280
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        for row in 0..<64 {
            let part = Double(row) / 63
            context.setFillColor(red: 0.85 - 0.45 * part, green: 0.7 - 0.2 * part, blue: 0.55 + 0.3 * part, alpha: 1)
            context.fill(CGRect(x: 0, y: row * height / 64, width: width, height: height / 64 + 1))
        }
        context.setFillColor(red: 0.98, green: 0.86, blue: 0.6, alpha: 1)
        context.fillEllipse(in: CGRect(x: 1240, y: 700, width: 220, height: 220))
        for (shade, peak) in [(0.42, 620.0), (0.24, 420.0)] {
            context.setFillColor(red: shade * 0.8, green: shade, blue: shade * 0.95, alpha: 1)
            context.move(to: .zero)
            context.addCurve(to: CGPoint(x: width, y: Int(peak * 0.6)), control1: CGPoint(x: 500, y: peak * 1.6),
                             control2: CGPoint(x: 1100, y: peak * 0.2))
            context.addLine(to: CGPoint(x: width, y: 0))
            context.fillPath()
        }
        guard let image = context.makeImage() else { return }
        let time = taken.description
        let text = time.prefix(10).replacingOccurrences(of: "-", with: ":") + " " + time.suffix(8)
        CGImageDestinationAddImage(writer, image, [
            kCGImageDestinationLossyCompressionQuality: 0.85,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: text, kCGImagePropertyExifBodySerialNumber: "SIMULATED"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SONY", kCGImagePropertyTIFFModel: model],
        ] as CFDictionary)
        CGImageDestinationFinalize(writer)
    }
}
