import Foundation
@testable import LuttyCamera
import ImageCaptureCore
import os
import Testing

private final class FakeSource: PresenceSource {
    private let report = OSAllocatedUnfairLock<(@Sendable ([FoundCamera]) -> Void)?>(initialState: nil)
    let starts = OSAllocatedUnfairLock(initialState: 0)
    func start(_ report: @escaping @Sendable ([FoundCamera]) -> Void) {
        starts.withLock { $0 += 1 }
        self.report.withLock { $0 = report }
    }
    func set(_ list: [FoundCamera]) { report.withLock { $0 }?(list) }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraWatcherTests {
    private let camera = FoundCamera(key: "1", name: "Sony A7C II", link: .remote)

    @Test("A connection keeps its ID, and a new one or another mode gets a new ID")
    func identity() async throws {
        let usb = FakeSource(), cards = FakeSource()
        let watcher = CameraWatcher(sources: [usb, cards])
        #expect(usb.starts.withLock { $0 } == 0)
        var reader = watcher.presences().makeAsyncIterator()
        #expect(await reader.next() == [])
        usb.set([camera])
        let first = try #require(await reader.next()?.first)
        #expect(first.name == "Sony A7C II" && first.link == .remote)

        let volume = URL(filePath: "/Volumes/Untitled/")
        cards.set([FoundCamera(key: "1", name: "Camera card", link: .storage(volume))])
        let both = try #require(await reader.next())
        #expect(both.count == 2 && both[0] == first && both[1].id != first.id)
        cards.set([])
        #expect(await reader.next() == [first])

        // Out and in again, as after a mode change or a sleep.
        usb.set([])
        #expect(await reader.next() == [])
        usb.set([FoundCamera(key: "2", name: camera.name, link: .transferOnly)])
        let second = try #require(await reader.next()?.first)
        #expect(second.id != first.id && second.link == .transferOnly)
        usb.set([FoundCamera(key: "2", name: camera.name, link: .remote)])
        #expect(await reader.next()?.first?.id != second.id)
    }

    @Test("Every reader gets the current list at once, sources start once, and an unchanged list is not repeated")
    func readers() async throws {
        let source = FakeSource()
        let watcher = CameraWatcher(sources: [source])
        var one = watcher.presences().makeAsyncIterator()
        #expect(await one.next() == [])
        source.set([camera])
        let list = await one.next()
        var two = watcher.presences().makeAsyncIterator()
        #expect(await two.next() == list)
        source.set([camera])
        source.set([])
        #expect(await one.next() == [])
        #expect(await two.next() == [])
        #expect(source.starts.withLock { $0 } == 1)
    }

    @Test("One answer waits for the first camera and gives up in time")
    func found() async {
        let source = FakeSource(), watcher = CameraWatcher(sources: [source])
        #expect(await watcher.found(within: .milliseconds(50)).isEmpty)
        async let answer = watcher.found(within: .seconds(10), grace: .milliseconds(100))
        try? await Task.sleep(for: .milliseconds(50))
        source.set([camera])
        #expect(await answer.map(\.name) == ["Sony A7C II"])
    }

    @Test("A mounted card that macOS also calls a camera is not a remote camera")
    func devices() {
        let accepts = [ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue]
        let usb = ICDeviceTransport.transportTypeUSB.rawValue, disk = ICDeviceTransport.transportTypeMassStorage.rawValue
        #expect(ImageCaptureConnector.link(vendor: 0x054C, transport: usb, capabilities: accepts) == .remote)
        #expect(ImageCaptureConnector.link(vendor: 0x054C, transport: usb, capabilities: []) == .transferOnly)
        // As seen with the camera in Mass Storage mode: no vendor, and a false claim.
        #expect(ImageCaptureConnector.link(vendor: 0, transport: disk, capabilities: accepts) == nil)
        #expect(ImageCaptureConnector.link(vendor: 0x054C, transport: disk, capabilities: accepts) == nil)
        #expect(ImageCaptureConnector.link(vendor: 0x05AC, transport: usb, capabilities: accepts) == nil)
    }

    @Test("Only removable, local volumes with the format and folders of a Sony card count")
    func volumes() throws {
        let path = URL(filePath: "/Volumes/Untitled/")
        func description(removable: Bool = true, ejectable: Bool = true, network: Bool = false, format: String? = "exfat", path: URL?) -> [String: Any] {
            var all: [String: Any] = ["DAMediaRemovable": removable, "DAMediaEjectable": ejectable, "DAVolumeNetwork": network]
            all["DAVolumePath"] = path
            all["DAVolumeKind"] = format
            return all
        }
        #expect(CardVolumeSource.candidate(description(path: path)) == path)
        #expect(CardVolumeSource.candidate(description(removable: false, path: path)) == path)
        #expect(CardVolumeSource.candidate(description(removable: false, ejectable: false, path: path)) == nil)
        #expect(CardVolumeSource.candidate(description(network: true, path: path)) == nil)
        #expect(CardVolumeSource.candidate(description(path: nil)) == nil)
        // Backup disks are never looked into, so macOS does not ask about them.
        #expect(CardVolumeSource.candidate(description(format: "msdos", path: path)) == path)
        for format in ["apfs", "hfs", "ntfs", nil] { #expect(CardVolumeSource.candidate(description(format: format, path: path)) == nil) }

        let card = try CardFixture()
        defer { card.remove() }
        #expect(CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.removeItem(at: card.root.appending(path: "DCIM"))
        #expect(CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.removeItem(at: card.root.appending(path: "PRIVATE"))
        // What the camera's own small volume looks like.
        try Data().write(to: card.root.appending(path: "LICENSE"))
        #expect(!CardVolumeSource.looksLikeCard(card.root) && !CardVolumeSource.looksLikeCard(card.root, isCamera: true))
        // Other makers' cards, whose RAW files Lutty would leave behind.
        for folder in ["100CANON", "100NIKON", "101_PANA", "MSDCF", "1000MSDCF"] {
            try FileManager.default.createDirectory(at: card.root.appending(path: "DCIM/\(folder)"), withIntermediateDirectories: true)
        }
        #expect(!CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.createDirectory(at: card.root.appending(path: "DCIM/101MSDCF"), withIntermediateDirectories: true)
        #expect(CardVolumeSource.looksLikeCard(card.root))
        // Before the person allowed removable volumes, only the camera itself says what it is.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: card.root.path)
        #expect(!CardVolumeSource.looksLikeCard(card.root) && CardVolumeSource.looksLikeCard(card.root, isCamera: true))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: card.root.path)

        #expect(CardVolumeSource.camera(vendor: 0x054C, product: "ILCE-7CM2") == "Sony A7C II")
        #expect(CardVolumeSource.camera(vendor: 0x054C, product: "ILCE-7M4") == "Sony ILCE-7M4")
        #expect(CardVolumeSource.camera(vendor: 0x054C, product: "MRW-G2") == nil)
        #expect(CardVolumeSource.camera(vendor: 0x05E3, product: "USB3.0 Card Reader") == nil)
        #expect(CardVolumeSource.camera(vendor: nil, product: nil) == nil)
    }

    @Test("Only Sony webcams count as a camera in streaming mode")
    func webcams() {
        let model = "UVC Camera VendorID_1356 ProductID_3721"
        #expect(StreamingCameraSource.camera(id: "a", name: "ILCE-7CM2", maker: "Unknown", model: model)?.link == .streaming(deviceID: "a"))
        #expect(StreamingCameraSource.camera(id: "a", name: "ILCE-7CM2", maker: "Sony", model: "")?.name == "Sony A7C II")
        #expect(StreamingCameraSource.camera(id: "a", name: "C920", maker: "Logitech", model: "UVC Camera VendorID_1133 ProductID_1") == nil)
        #expect(StreamingCameraSource.camera(id: "a", name: "Other", maker: "", model: "UVC Camera VendorID_13561 ProductID_1") == nil)
    }

    @Test("LUTTY_CAMERA chooses the simulated connection, and a mistyped value never reaches a real camera")
    func hardware() async throws {
        let links: [(String, CameraLink?)] = [("simulated", .remote), ("simulated-storage:/tmp/card", .storage(URL(filePath: "/tmp/card/"))),
                                              ("simulated-streaming", .streaming(deviceID: "simulated")), ("simulated-transfer", .transferOnly),
                                              ("simulated-blocked", nil), ("simulated-none", nil), ("simulatd", nil)]
        for (value, link) in links {
            let hardware = CameraHardware(environment: ["LUTTY_CAMERA": value])
            #expect(await hardware.watcher.found(within: .milliseconds(30), grace: .zero).first?.link == link, "\(value)")
            #expect((hardware.cameraOnUSB() != nil) == (value == "simulated-blocked"))
            if link != .remote {
                await #expect(throws: CameraError.notFound) { _ = try await hardware.connector.connect(timeout: .milliseconds(10)) }
            }
        }
    }

    @Test("A simulated camera can change its mode while it is watched")
    func simulated() async {
        let watcher = SimulatedWatcher(.remote)
        var reader = watcher.presences().makeAsyncIterator()
        var list = await reader.next()
        if list == [] { list = await reader.next() }
        #expect(list?.first?.link == .remote)
        watcher.set(.transferOnly)
        #expect(await reader.next()?.first?.link == .transferOnly)
        watcher.set(nil)
        #expect(await reader.next() == [])
    }
}
