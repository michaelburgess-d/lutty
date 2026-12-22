import Foundation
import LuttyCamera
import SystemConfiguration

/// A network this Mac is on, as the person knows it.
struct DeskNetwork: Identifiable, Equatable, Sendable {
    var name: String
    var address: LocalAddress
    var id: String { name }
}

/// What the desk needs to receive photos over the network. The real one opens a port. The pretend one opens none and
/// keeps its setup and its photos in a temporary folder.
struct DeskReceiving: Sendable {
    struct Running: Sendable {
        var events: AsyncStream<PhotoReceiver.Event>
        var stop: @Sendable () async -> Void
    }

    var setup: @Sendable () -> ReceiverSetup?
    var networks: @Sendable () -> [DeskNetwork]
    var folder: @Sendable () -> URL
    var start: @Sendable (ReceiverSetup, URL) async throws -> Running
    var setUp: @Sendable (CameraSession, LocalAddress) async throws -> Void
    var remove: @Sendable (CameraSession) async throws -> Void

    static let live = DeskReceiving(
        setup: { ReceiverSetupStore.standard.load() },
        networks: { LocalAddress.all().map { DeskNetwork(name: "\(name(of: $0.interface)) · \($0.address)", address: $0) } },
        // Received photos go where imported ones go.
        folder: { DeskDelivery.importFolder(for: nil) },
        start: { setup, folder in
            let receiver = PhotoReceiver(setup, into: folder)
            return Running(events: try await receiver.start(), stop: { await receiver.stop() })
        },
        setUp: { session, address in _ = try await session.setUpReceiver(at: address) },
        remove: { try await $0.removeReceiver() })

    /// "Wi-Fi" rather than "en0".
    private static func name(of interface: String) -> String {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return all.first { SCNetworkInterfaceGetBSDName($0) as String? == interface }
            .flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? } ?? interface
    }
}

// MARK: - Pretending

extension DeskReceiving {
    /// `LUTTY_CAMERA_RECEIVER`: `ready` receives the pictures of `LUTTY_CAMERA_FILES`, `failed` loses the first one, and
    /// `address`, `port`, `network`, `lost` and `firewall` show those errors. Without it, receiving is not set up yet.
    static func pretend(_ environment: [String: String], networks: [String] = ["Wi-Fi"]) -> DeskReceiving {
        let folder = CameraDeskServices.pretendFolder ?? .temporaryDirectory
        let store = ReceiverSetupStore(file: folder.appending(path: "receiver.json"))
        let scene = environment["LUTTY_CAMERA_RECEIVER"]
        let files = environment["LUTTY_CAMERA_FILES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        // The Mac's own loopback address, so no real one is read or shown.
        let address = LocalAddress.named("127.0.0.1")
        if scene != nil, let address { try? store.save(ReceiverSetup(at: address)) }
        return DeskReceiving(
            setup: { store.load() },
            networks: { scene == "network" ? [] : address.map { address in networks.map { DeskNetwork(name: $0, address: address) } } ?? [] },
            folder: { DeskDelivery.importFolder(for: nil) },
            start: { setup, folder in
                switch scene {
                case "address": throw ReceiverError.addressChanged(old: "192.168.1.20", new: "172.20.10.2")
                case "port": throw ReceiverError.portInUse(setup.port)
                case "network": throw ReceiverError.noNetwork
                default: break
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let (events, send) = AsyncStream<PhotoReceiver.Event>.makeStream()
                let sending = Task { await pretendToSend(files, into: folder, scene: scene, send) }
                return Running(events: events, stop: {
                    sending.cancel()
                    await sending.value
                    send.yield(.stopped(nil))
                    send.finish()
                })
            },
            setUp: { session, address in _ = try await session.setUpReceiver(at: address, store: store) },
            remove: { try await $0.removeReceiver(store: store) })
    }

    private static func pretendToSend(_ files: URL?, into folder: URL, scene: String?,
                                      _ send: AsyncStream<PhotoReceiver.Event>.Continuation) async {
        func pause(_ seconds: Double) async -> Bool { (try? await Task.sleep(for: .seconds(seconds))) != nil }
        send.yield(.listening(address: "127.0.0.1", port: 0))
        if scene == "firewall" {
            send.yield(.reachable(false))
            return
        }
        guard await pause(5) else { return }
        send.yield(.connected(true))
        guard await pause(5) else { return }
        let photos = files.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        for (index, photo) in photos.filter({ $0.pathExtension == "JPG" }).sorted(by: { $0.path < $1.path }).suffix(4).enumerated() {
            send.yield(.receiving(name: photo.lastPathComponent))
            guard await pause(3) else { return }
            if scene == "failed", index == 0 {
                send.yield(.failed(name: photo.lastPathComponent, reason: "The connection was lost."))
            } else {
                let copy = folder.appending(path: photo.lastPathComponent)
                try? FileManager.default.copyItem(at: photo, to: copy)
                send.yield(.received(copy))
            }
            guard await pause(5) else { return }
            if scene == "lost", index == 1 {
                send.yield(.stopped(.addressChanged(old: "192.168.1.20", new: "172.20.10.2")))
                return send.finish()
            }
        }
    }
}
