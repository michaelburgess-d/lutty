import Combine
import Foundation
import LuttyCamera
import LuttyCore

/// Receiving photos over the network. It runs only after the person starts it, and only while the desk is open.
@MainActor
final class DeskReceiver: ObservableObject {
    enum State: Equatable {
        case off, starting, waiting, connected
        /// macOS keeps the camera out.
        case blocked
        case receiving(String)
        /// It ended by itself, and why.
        case stopped(String)
    }

    /// The pages about setting it up, over the rest of the desk.
    enum Page: Equatable {
        /// It is set up: start it, set it up again or turn it off.
        case overview
        /// What setting up does, before anything on the camera changes.
        case setUp
        case working(String)
        case ready
        case failed(String)
    }

    weak var desk: CameraDesk?
    private let services: DeskReceiving

    @Published private(set) var state = State.off { didSet { if state != oldValue { desk?.receivingChanged() } } }
    @Published private(set) var page: Page?
    @Published private(set) var isSetUp = false
    @Published private(set) var networks: [DeskNetwork] = []
    @Published var networkID: DeskNetwork.ID?

    private var task: Task<Void, Never>?
    private var running: DeskReceiving.Running?
    private var stopping: Task<Void, Never>?

    init(_ services: DeskReceiving) { self.services = services }

    var isOn: Bool {
        switch state {
        case .off, .stopped: false
        default: true
        }
    }

    /// True while the port may still be open.
    var isBusy: Bool { isOn || stopping != nil }

    func refresh() { isSetUp = services.setup() != nil }

    // MARK: Receiving

    func start() {
        guard !isOn else { return }
        refresh()
        guard let setup = services.setup() else { return }
        page = nil
        state = .starting
        let services = services, folder = services.folder(), before = stopping
        task = Task { [weak self] in
            await before?.value
            do {
                try Task.checkCancellation()
                let running = try await services.start(setup, folder)
                guard let self, !Task.isCancelled else { return await running.stop() }
                self.running = running
                let roll = ReceivedRoll(folder: folder)
                // What came earlier today belongs in the filmstrip as well.
                var earlier: [RollItem] = []
                do { for try await items in roll.items() { earlier = items } } catch { /* No folder yet: nothing came today. */ }
                desk?.insert(earlier, from: roll)
                for await event in running.events { await handle(event, roll) }
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .stopped(FailureText.cameraReason(for: error, doing: "start receiving photos"))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if let running {
            self.running = nil
            stopping = Task { [weak self] in
                await running.stop()
                self?.stopping = nil
            }
        }
        state = .off
    }

    private static func receiving(_ name: String) -> String { "receive \(name)" }

    private func handle(_ event: PhotoReceiver.Event, _ roll: ReceivedRoll) async {
        switch event {
        case .listening, .connected(false), .reachable(true): state = .waiting
        case .reachable(false): state = .blocked
        case .connected(true): state = .connected
        case .receiving(let name): state = .receiving((name as NSString).deletingPathExtension)
        case .received(let file), .alreadyHere(let file):
            state = .connected
            desk?.workspace.succeeded(doing: Self.receiving(file.lastPathComponent))
            do {
                if let item = try await roll.add(file), !Task.isCancelled { desk?.insert([item], from: roll) }
                desk?.workspace.succeeded(doing: "read \(file.lastPathComponent)")
            } catch {
                guard !FailureText.isCancellation(error) else { return }
                desk?.say(.camera(error, doing: "read \(file.lastPathComponent)", unaffected: "The file is on this Mac."))
            }
        case .failed(let name, let reason):
            state = .connected
            desk?.say(FailureText(doing: Self.receiving(name), reason: "\(FailureText.plain(reason)) The camera usually sends it again."))
        case .stopped(let error):
            running = nil
            state = error.map { .stopped(FailureText.cameraReason(for: $0, doing: "keep receiving photos")) } ?? .off
        }
    }

    // MARK: Setting up, over USB

    func show(_ new: Page) {
        networks = services.networks()
        if !networks.contains(where: { $0.id == networkID }) { networkID = networks.first?.id }
        refresh()
        page = new
    }

    func closePage() {
        if case .working = page { return }
        page = nil
    }

    var noNetworkText: String { FailureText.plainReason(for: ReceiverError.noNetwork) }

    func setUp() {
        guard let network = networks.first(where: { $0.id == networkID }) else { return show(.setUp) }
        let services = services
        change("Setting up the camera…", then: .ready) { try await services.setUp($0, network.address) }
    }

    func turnOff() {
        let services = services
        change("Turning it off…", then: nil) { try await services.remove($0) }
    }

    private func change(_ text: String, then next: Page?, _ work: @escaping @Sendable (CameraSession) async throws -> Void) {
        guard let desk, let session = desk.session else {
            page = .failed("Connect the camera by USB in Remote Shoot first.")
            return
        }
        // The login changes, so one that is running would turn the camera away.
        stop()
        page = .working(text)
        Task { [weak self, weak desk] in
            // The camera changes its server list only while no photos are being taken from it.
            await desk?.shoot.pauseCapture()
            do {
                try await work(session)
                self?.page = next
            } catch { self?.page = .failed(FailureText.cameraReason(for: error, doing: "set up receiving")) }
            self?.refresh()
            guard let desk, desk.session === session else { return }
            desk.shoot.resumeCapture()
            desk.readAgain()
        }
    }
}
