import CryptoKit
import Foundation
@testable import LuttyCamera
import LuttyFoundationTestSupport
import Testing

private extension CameraTiming {
    static let quick: CameraTiming = {
        var timing = CameraTiming()
        timing.settle = .milliseconds(300)
        timing.poll = .milliseconds(20)
        timing.focus = .milliseconds(300)
        timing.touchPause = .milliseconds(30)
        timing.shutter = .milliseconds(200)
        timing.shutterPause = .milliseconds(30)
        timing.movie = .milliseconds(500)
        timing.lookInstall = .milliseconds(500)
        timing.retry = .milliseconds(10)
        timing.recovery = .milliseconds(20)
        timing.debounce = .milliseconds(2)
        timing.cardPause = .milliseconds(300)
        timing.cardWrite = .milliseconds(1500)
        timing.modePicture = .milliseconds(120)
        timing.lookPicture = .milliseconds(80)
        return timing
    }()
}

private func withSession<T: Sendable>(reconnects: Bool = true, camera: SimulatedCamera = SimulatedCamera(),
                                      _ body: (CameraSession, SimulatedCamera) async throws -> T) async throws -> T {
    let session = CameraSession(connector: SimulatedConnector(camera), reconnects: reconnects, timing: .quick)
    do {
        try await session.open(timeout: .milliseconds(500))
        let result = try await body(session, camera)
        await session.close()
        return result
    } catch {
        await session.close()
        throw error
    }
}

private func eventually(_ timeout: Duration = .seconds(5), _ isDone: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < end {
        if await isDone() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await isDone()
}

private let today = CameraClock(milliseconds: 1_797_900_000_000)

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraSessionTests {
    @Test("Opening reads the camera, and no camera is an error")
    func open() async throws {
        try await withSession { session, _ in
            let status = await session.status
            #expect(status.model == "ILCE-7CM2" && status.lens == "FE 85mm F1.8" && status.batteryPercent == 80)
            #expect(status.mode == ShootingMode(.photo, .m) && !status.isLogOn && status.hasCard)
            #expect(status[.iso]?.value == "auto")
            #expect(status[.iso]?.allowed.contains("400") == true)
        }
        let absent = SimulatedCamera()
        await absent.unplug()
        let session = CameraSession(connector: SimulatedConnector(absent), timing: .quick)
        await #expect(throws: CameraError.notFound) { try await session.open(timeout: .milliseconds(20)) }
        await session.close()
    }

    @Test("Closing puts back the first value of everything that changed")
    func restore() async throws {
        let camera = SimulatedCamera()
        try await withSession(camera: camera) { session, camera in
            #expect(try await session.set(.iso, to: "400") == "400")
            try await session.set(.iso, to: "800")
            try await session.set(.shutter, to: "1/50")
            try await session.set(.whiteBalance, to: "daylight")
            #expect(await camera.value(.iso) == 800)
        }
        #expect(await camera.value(.iso) == 0xFF_FFFF)
        #expect(await camera.value(.shutter) == 0x1_0064)
        #expect(await camera.value(.whiteBalance) == 2)
    }

    @Test("Log mode, which outlives a session, is put back with the settings changed inside it")
    func restoreLog() async throws {
        let camera = SimulatedCamera()
        try await withSession(camera: camera) { session, camera in
            try await session.set(.iso, to: "200")
            try await session.set(.log, to: "on")
            #expect(await session.status.mode == ShootingMode(.movie, .m))
            #expect(await session.status.isLogOn)
            try await session.monitor(.log)
            try await session.setMode(.photo)
            #expect(await camera.value(.log) == 0x501)
        }
        #expect(await camera.value(.log) == 1)
        #expect(await camera.value(.monitorLook) == 2)
        #expect(await camera.value(.iso) == 0xFF_FFFF)
        #expect(await camera.value(code: PropertyCode.hostPriority) == 0)
        #expect(await camera.value(code: PropertyCode.programMode) == 1)
    }

    @Test("Frame rate and quality come back for every movie format, since the camera keeps them per format")
    func restoreMovieFormats() async throws {
        let camera = SimulatedCamera()
        try await withSession(camera: camera) { session, _ in
            try await session.set(.frameRate, to: "100p")
            try await session.set(.movieQuality, to: "50m-422-10")
            try await session.set(.movieFormat, to: "xavc-s-4k")
            try await session.set(.frameRate, to: "50p")
            try await session.set(.frameRate, to: "100p")
            try await session.set(.movieFormat, to: "xavc-s-hd")
            try await session.set(.movieQuality, to: "25m-420-8")
            #expect(try await session.set(.movieQuality, to: "25m-420-8") == "25m-420-8")
        }
        #expect(await camera.value(.movieFormat) == 9)
        #expect(await camera.value(.frameRate) == 4)
        #expect(await camera.value(.movieQuality) == 0x3F)
        #expect(await camera.value(code: PropertyCode.programMode) == 1)
    }

    @Test("Closing restores even when the caller's task was cancelled")
    func restoreAfterCancel() async throws {
        let camera = SimulatedCamera()
        let task = Task {
            try await withSession(camera: camera) { session, _ in
                try await session.set(.iso, to: "400")
                try await Task.sleep(for: .seconds(30))
            }
        }
        #expect(await eventually { await camera.value(.iso) == 400 })
        task.cancel()
        _ = await task.result
        #expect(await camera.value(.iso) == 0xFF_FFFF)
    }

    @Test("Kept changes stay on the camera")
    func keep() async throws {
        let camera = SimulatedCamera()
        try await withSession(camera: camera) { session, _ in
            try await session.set(.log, to: "on")
            await session.keepChanges()
        }
        #expect(await camera.value(.log) == 0x501)
        #expect(await camera.value(code: PropertyCode.programMode) == 1)
    }

    @Test("An accepted but ignored write is reported, not believed")
    func ignored() async throws {
        try await withSession { session, camera in
            await camera.inject { $0.ignoredWrites = [CameraSetting.iso.code] }
            await #expect(throws: CameraError.ignored(setting: "ISO", wanted: "400", actual: "auto")) {
                try await session.set(.iso, to: "400")
            }
        }
    }

    @Test("Values the camera does not offer are refused before they are sent")
    func notAllowed() async throws {
        try await withSession { session, camera in
            await #expect(throws: CameraError.self) { try await session.set(.iso, to: "123456") }
            await #expect(throws: CameraError.self) { try await session.set(.drive, to: "sideways") }
            await #expect(throws: CameraError.self) { try await session.set(.colourTemperature, to: "5600") }
            #expect(await !camera.log.contains { $0.operation == .setProperty })
        }
    }

    @Test("Busy answers are waited out, but not for ever")
    func busy() async throws {
        try await withSession { session, camera in
            await camera.inject { $0.busyReplies[.setProperty] = 3 }
            try await session.set(.iso, to: "400")
            await camera.inject { $0.busyReplies[.setProperty] = 1000 }
            await #expect(throws: CameraError.refused("ISO change", 0x2019)) { try await session.set(.iso, to: "800") }
            await camera.inject { $0.busyReplies = [:] }
        }
    }

    @Test("Turning a dial on the body updates the status")
    func dial() async throws {
        try await withSession { session, camera in
            let updates = await session.updates()
            await camera.turnDial(.iso, to: 1600)
            var seen = false
            for await update in updates {
                if case .status(let status) = update, status[.iso]?.value == "1600" { seen = true; break }
            }
            #expect(seen)
        }
    }

    @Test("An unplugged session reconnects and still restores on close")
    func reconnect() async throws {
        let camera = SimulatedCamera()
        try await withSession(camera: camera) { session, camera in
            try await session.set(.iso, to: "400")
            await camera.unplug()
            #expect(await eventually { await session.connection == .reconnecting })
            await #expect(throws: CameraError.disconnected) { try await session.set(.iso, to: "800") }
            await camera.plugIn()
            #expect(await eventually { await session.connection == .connected })
            try await session.set(.iso, to: "800")
        }
        #expect(await camera.value(.iso) == 0xFF_FFFF)
    }

    @Test("Without reconnecting, an unplug ends the session and names what was not restored")
    func unplugged() async throws {
        let camera = SimulatedCamera()
        let session = CameraSession(connector: SimulatedConnector(camera), reconnects: false, timing: .quick)
        try await session.open()
        try await session.set(.iso, to: "400")
        await camera.unplug()
        #expect(await eventually { await session.connection == .failed(.disconnected) })
        #expect(await session.close().notRestored == ["ISO: auto"])
        #expect(await session.close().notRestored == ["ISO: auto"])
        await #expect(throws: CameraError.closed) { try await session.open() }
    }

    /// A session whose camera is pulled out after some changes, and what it could not put back.
    private func leftover(_ camera: SimulatedCamera, _ earlier: UnrestoredSettings = .init(),
                          _ change: (CameraSession) async throws -> Void) async throws -> UnrestoredSettings {
        let session = CameraSession(connector: SimulatedConnector(camera), reconnects: false, timing: .quick)
        await session.adopt(earlier)
        try await session.open()
        try await change(session)
        await camera.unplug()
        #expect(await eventually { await session.connection == .failed(.disconnected) })
        let left = await session.close()
        #expect(left.notRestored == left.unrestored.descriptions)
        await camera.plugIn()
        return left.unrestored
    }

    @Test("What a lost session could not put back, the next one does when it closes, with the oldest values")
    func adopt() async throws {
        let camera = SimulatedCamera()
        let first = try await leftover(camera) { session in
            try await session.set(.iso, to: "400")
            try await session.set(.whiteBalance, to: "daylight")
            try await session.set(.log, to: "on")
            try await session.monitor(.log)
        }
        #expect(first.descriptions.count == 4 && first.descriptions.contains("ISO: auto") && !first.isEmpty)
        let second = try await leftover(camera, first) { session in
            // The person still works with these.
            #expect(await camera.value(.iso) == 400)
            try await session.set(.iso, to: "800")
            try await session.set(.shutter, to: "1/50")
        }
        #expect(second.descriptions.count == 5 && second.descriptions.contains("ISO: auto"))
        // One that never opens passes them on.
        let unopened = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        await unopened.adopt(second)
        #expect(await unopened.close().unrestored == second)

        let last = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        await last.adopt(second)
        try await last.open()
        #expect(await camera.value(.iso) == 800)
        #expect(await last.close().unrestored.isEmpty)
        #expect(await camera.value(.iso) == 0xFF_FFFF)
        #expect(await camera.value(.shutter) == 0x1_0064)
        #expect(await camera.value(.whiteBalance) == 2)
        #expect(await camera.value(.log) == 1)
        #expect(await camera.value(.monitorLook) == 2)
        #expect(await camera.value(code: PropertyCode.hostPriority) == 0)
    }

    @Test("Another camera never gets them, and nothing says which camera they belong to")
    func adoptOther() async throws {
        let mine = SimulatedCamera(), other = SimulatedCamera()
        let left = try await leftover(mine) { try await $0.set(.iso, to: "400") }
        let both = try await leftover(other, left) { session in
            #expect(await other.value(.iso) == 0xFF_FFFF)
            try await session.set(.iso, to: "200")
        }
        #expect(both.descriptions == ["ISO: auto", "ISO: auto"] && both != left)
        #expect("\(left)" == "ISO: auto" && String(reflecting: left) == "ISO: auto")
        var dumped = ""
        dump(left, to: &dumped)
        #expect(!dumped.lowercased().contains("digest") && !dumped.contains("bytes"))

        // The same when the cameras are swapped while one session waits.
        await mine.unplug()
        let swap = SwappingConnector(first: other, second: mine)
        let session = CameraSession(connector: swap, timing: .quick)
        try await session.open()
        try await session.set(.shutter, to: "1/50")
        await mine.assume(CameraSetting.shutter.code, 0x1_0032)
        let known = await mine.log.count
        await mine.plugIn()
        await other.unplug()
        #expect(await eventually { await mine.log.count > known })
        #expect(await eventually { await session.connection == .connected })
        #expect(await session.close().notRestored == ["Shutter speed: 1/100"])
        #expect(await mine.value(.shutter) == 0x1_0032)
    }

    private struct SwappingConnector: CameraConnector {
        let first: SimulatedCamera, second: SimulatedCamera
        func connect(timeout: Duration?) async throws -> any CameraTransport {
            try await SimulatedConnector(await first.isPlugged ? first : second).connect(timeout: timeout)
        }
    }

    @Test("A setting that is refused when closing is reported and can be put back later")
    func adoptRefused() async throws {
        let camera = SimulatedCamera()
        let session = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        try await session.open()
        try await session.set(.iso, to: "400")
        try await session.set(.shutter, to: "1/50")
        await camera.inject { $0.ignoredWrites = [CameraSetting.iso.code] }
        let left = await session.close().unrestored
        #expect(left.descriptions == ["ISO: auto"])
        var hidden = SettingsJournal()
        hidden.record(PropertyCode.transferSize, original: 1, in: .init(program: 1, log: 1))
        #expect(!hidden.isEmpty && hidden.descriptions.isEmpty, "Put back, but not worth a warning")
        #expect(await camera.value(.shutter) == 0x1_0064)
        await camera.inject { $0 = .init() }
        let next = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        await next.adopt(left)
        try await next.open()
        #expect(await next.close().unrestored.isEmpty)
        #expect(await camera.value(.iso) == 0xFF_FFFF)
    }

    @Test("Closing while the camera is just coming back still puts settings back, and one that is away does not hold it up")
    func closeDuringReconnect() async throws {
        let camera = SimulatedCamera()
        let session = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        try await session.open()
        try await session.set(.iso, to: "400")
        await camera.unplug()
        #expect(await eventually { await session.connection == .reconnecting })
        let before = await camera.log.count
        await camera.inject { $0.busyReplies = [.extensionInfo: 10] }
        await camera.plugIn()
        #expect(await eventually { await camera.log.dropFirst(before).contains { $0.operation == .extensionInfo } })
        #expect(await session.connection == .reconnecting)
        #expect(await session.close().unrestored.isEmpty)
        #expect(await camera.value(.iso) == 0xFF_FFFF)

        let waiting = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        try await waiting.open()
        await camera.unplug()
        #expect(await eventually { await waiting.connection == .reconnecting })
        #expect(try await ContinuousClock().measure { await waiting.close() } < .seconds(1))
    }

    @Test("A camera that goes silent is retried once and then reported")
    func silent() async throws {
        let camera = SimulatedCamera()
        let session = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        try await session.open()
        await camera.inject { $0.isSilent = true }
        await #expect(throws: CameraError.self) { try await session.set(.iso, to: "400") }
        #expect(await eventually { if case .failed = await session.connection { true } else { false } })
        await session.close()
    }

    @Test("Live view hands a slow reader the newest frame")
    func liveView() async throws {
        try await withSession { session, _ in
            var numbers: [Int] = []
            for await frame in await session.liveView() {
                #expect(frame.jpeg.starts(with: [0xFF, 0xD8]))
                numbers.append(frame.number)
                if numbers.count == 3 { break }
                try await Task.sleep(for: .milliseconds(120))
            }
            #expect(numbers == numbers.sorted())
            #expect((numbers.last ?? 0) > 5)
            #expect(await eventually { await session.liveSubscribers.isEmpty })
        }
    }

    @Test("After a mode, log or look change no reader gets a frame from before it")
    func liveViewAfterChange() async throws {
        try await withSession { session, camera in
            await camera.inject { $0.pictureLag = .milliseconds(60) }
            // One reader stays, so a frame from before each change waits in its buffer. A new one joins after each.
            var staying = await session.liveView().makeAsyncIterator()
            func newest() async throws -> [Int?] {
                var joining = await session.liveView().makeAsyncIterator()
                return [try #require(await staying.next()).level?.x, try #require(await joining.next()).level?.x]
            }
            #expect(try await newest() == [0, 0])
            try await Task.sleep(for: .milliseconds(40))
            try await session.setMode(.movie)
            #expect(try await newest() == [1, 1])
            try await Task.sleep(for: .milliseconds(40))
            try await session.set(.log, to: "on")
            #expect(try await newest() == [3, 3])
            try await Task.sleep(for: .milliseconds(40))
            try await session.monitor(.log)
            #expect(try await newest() == [2, 2])
            try await Task.sleep(for: .milliseconds(40))
            try await session.setMode(.photo)
            #expect(try await newest() == [0, 0])
        }
    }

    // MARK: Sending over the network

    @Test("Setting up sending fills Lutty's entry only, selects it, and turning it off undoes that")
    func sending() async throws {
        let store = ReceiverSetupStore(file: FileManager.default.temporaryDirectory.appending(path: "lutty-setup-\(UUID().uuidString)/r.json"))
        defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
        let address = try #require(LocalAddress(interface: "en0", address: "192.168.1.2", mask: "255.255.255.0"))
        let studio = CameraServer(id: 1, name: "Studio", host: "10.0.0.5", user: "me", password: Secret("theirs"))
        let camera = SimulatedCamera()
        await camera.fill(server: studio)
        await camera.addPhoto(named: "DSC00001")
        try await withSession(camera: camera) { session, camera in
            #expect(try await session.sending() == CameraSending(isOn: false, connection: .off, server: {
                var known = studio
                known.password = Secret("")
                return known
            }()))
            // A shot whose preview still waits would make the camera ignore the new entry.
            await camera.pressShutterButton()
            let setup = try await session.setUpReceiver(at: address, store: store)
            #expect(setup.before?.server == 1 && store.load() == setup)
            let servers = await camera.servers
            #expect(servers[0] == studio && servers[1].name == "Lutty" && servers[1].host == "192.168.1.2" && servers[1].port == 2121)
            #expect(servers[1].password == setup.login.password && servers[1].isPassive && servers[1].folder.isEmpty && servers[2...].allSatisfy(\.isEmpty))
            for (code, value) in [(0xD27C, 2), (0xD04E, 2), (0xD216, 1), (0xD199, 2), (0xD041, 2)] as [(UInt16, UInt64)] {
                #expect(await camera.value(code: code) == value)
            }
            #expect(try await session.sending().connection == .connecting)
            await camera.connectToServer(2)
            let sending = try await session.sending()
            #expect(sending.connection == .connected && sending.goesToLutty && sending.server?.password.isEmpty == true)
            await camera.connectToServer(4, error: 24)
            #expect(try await session.sending().connection == .failed(24))
            await #expect { _ = try await session.cardDays() } throws: { $0.localizedDescription.contains("over the network") }

            // Again, as after a change of network: the same entry, a new login, and the first selection is still known.
            let again = try await session.setUpReceiver(at: address, port: 2200, store: store)
            #expect(again.before == setup.before && again.login != setup.login)
            let after = await camera.servers
            #expect(after[1].port == 2200 && after[2...].allSatisfy(\.isEmpty))
        }
        // The session's end undoes none of it.
        #expect(await camera.value(code: PropertyCode.sending) == 2)
        try await withSession(camera: camera) { session, camera in
            try await session.removeReceiver(store: store)
            let servers = await camera.servers
            #expect(servers[0] == studio && servers[1].host == "192.0.2.1" && servers[1].password.isEmpty)
            #expect(await camera.value(code: PropertyCode.selectedServer) == 1)
            #expect(await camera.value(code: PropertyCode.sending) == 1)
            #expect(try await session.sending().connection == .off && store.load() == nil)
            #expect(try await session.cardDays().count == 1)
        }
    }

    @Test("Turning sending off gives back every choice the camera had, also after two setups or a failed one")
    func sendingChoicesReturn() async throws {
        let store = ReceiverSetupStore(file: FileManager.default.temporaryDirectory.appending(path: "lutty-setup-\(UUID().uuidString)/r.json"))
        defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
        let address = try #require(LocalAddress(interface: "en0", address: "192.168.1.2", mask: "255.255.255.0"))
        let codes = [PropertyCode.selectedServer, PropertyCode.sendsNewFiles, PropertyCode.sentPhotos, PropertyCode.sentClips]
        func values(_ camera: SimulatedCamera) async -> [UInt64?] {
            var all: [UInt64?] = []
            for code in codes { all.append(await camera.value(code: code)) }
            return all
        }
        // The camera as it comes, and one whose owner chose something else throughout.
        for chosen in [[1, 1, 1, 1], [4, 2, 2, 3]] as [[UInt64]] {
            let camera = SimulatedCamera()
            for (code, value) in zip(codes, chosen) { await camera.assume(code, value) }
            try await withSession(camera: camera) { session, camera in
                // Turned on and off twice, because Lutty's entry stays in its place the first time.
                for _ in 1...2 {
                    _ = try await session.setUpReceiver(at: address, store: store)
                    #expect(await values(camera) == [1, 2, 1, 2])
                    let second = try await session.setUpReceiver(at: address, store: store)
                    #expect(second.before?.server == Int(chosen[0]))
                    try await session.removeReceiver(store: store)
                    #expect(await values(camera) == chosen)
                    #expect(await camera.value(code: PropertyCode.sending) == 1)
                }
                // Stuck on the last step.
                await camera.inject { $0.ignoredWrites = [PropertyCode.sending] }
                await #expect(throws: CameraError.self) { _ = try await session.setUpReceiver(at: address, store: store) }
                #expect(await values(camera) == chosen && store.load() == nil)
                await camera.inject { $0 = .init() }
                // What the owner changed on the camera meanwhile is theirs.
                _ = try await session.setUpReceiver(at: address, store: store)
                await camera.assume(PropertyCode.sentClips, 3)
                try await session.refresh()
                try await session.removeReceiver(store: store)
                #expect(await camera.value(code: PropertyCode.sentClips) == 3)
            }
        }
    }

    @Test("Sending is not set up over someone else's entry, during a capture, or on a camera's bare word")
    func sendingRefusals() async throws {
        let login = ReceiverLogin.make()
        try await withSession { session, camera in
            await camera.inject { $0.ignoredWrites = [PropertyCode.sending] }
            await #expect(throws: CameraError.self) { try await session.startSending(to: "192.168.1.2", port: 2121, login: login) }
            await camera.inject { $0.ignoresServers = true }
            await #expect { try await session.startSending(to: "192.168.1.3", port: 2121, login: login) } throws: {
                if case CameraError.ignored(_, "192.168.1.3:2121", "192.0.2.1:2121") = $0 { true } else { false }
            }
            // Busy, as while the camera saves a burst.
            await camera.inject { faults in
                faults = .init()
                faults.busyReplies = [.servers: 3, .setServer: 2]
            }
            #expect(try await session.startSending(to: "192.168.1.4", port: 2121, login: login)?.server == 1)
            // A capture needs the card, which cannot be read while the camera sends.
            await #expect { _ = try await session.startCapture(CaptureOptions(folder: nil)) } throws: {
                $0.localizedDescription.contains("over the network")
            }
            try await session.stopSending()
            _ = try await session.startCapture(CaptureOptions(folder: nil))
            await #expect(throws: CameraError.self) { try await session.startSending(to: "192.168.1.2", port: 2121, login: login) }
        }
        let full = SimulatedCamera()
        for id in 1...9 { await full.fill(server: CameraServer(id: UInt16(id), name: "Other", host: "10.0.0.\(id)")) }
        try await withSession(camera: full) { session, camera in
            await #expect(throws: CameraError.self) { try await session.startSending(to: "192.168.1.2", port: 2121, login: login) }
            #expect(await camera.servers.allSatisfy { $0.name == "Other" })
        }
    }

    @Test("Commands that wait take turns, with buttons first")
    func laneOrder() async {
        let lock = AsyncLock()
        let order = Order()
        await lock.acquire()
        await withTaskGroup(of: Void.self) { group in
            for (index, priority) in [AsyncLock.Priority.bulk, .bulk, .live, .live, .control].enumerated() {
                group.addTask {
                    await lock.acquire(priority)
                    await order.add("\(priority)")
                    lock.release()
                }
                while lock.waitingCount <= index { await Task.yield() }
            }
            lock.release()
        }
        #expect(await order.names == ["control", "live", "bulk", "live", "bulk"])
    }

    private actor Order {
        var names: [String] = []
        func add(_ name: String) { names.append(name) }
    }

    @Test("Movies start and stop once, and closing stops a recording Lutty started")
    func recording() async throws {
        let camera = SimulatedCamera()
        try await withSession(camera: camera) { session, camera in
            await #expect(throws: CameraError.self) { try await session.stopRecording() }
            try await session.startRecording()
            #expect(await session.status.isRecording)
            await #expect(throws: CameraError.self) { try await session.startRecording() }
            try await session.stopRecording()
            #expect(await camera.contents.count == 1)
            try await session.startRecording()
        }
        #expect(await camera.value(code: PropertyCode.recordingState) == 0)
    }

    @Test("Closing leaves alone a recording the person started, whatever Lutty recorded before")
    func recordingOfThePerson() async throws {
        // Lutty's recording ended on the camera, or never began, or ended while the cable was out.
        for lutty in 0..<3 {
            let camera = SimulatedCamera()
            try await withSession(camera: camera) { session, camera in
                if lutty == 1 {
                    await camera.inject { $0.movieIsStuck = true }
                    await #expect(throws: CameraError.self) { try await session.startRecording() }
                    await camera.inject { $0 = .init() }
                } else { try await session.startRecording() }
                if lutty == 2 {
                    await camera.unplug()
                    #expect(await eventually { await session.connection == .reconnecting })
                    await camera.pressMovieButton()
                    await camera.plugIn()
                    #expect(await eventually { await session.connection == .connected })
                } else if lutty == 0 {
                    await camera.pressMovieButton()
                }
                #expect(await eventually { await !session.status.isRecording })
                await camera.pressMovieButton()
                #expect(await eventually { await session.status.isRecording })
            }
            #expect(await camera.value(code: PropertyCode.recordingState) == 1, "\(lutty)")
        }
    }

    @Test("Touch and half-press focus report their result and leave no button down")
    func focus() async throws {
        try await withSession { session, camera in
            #expect(try await session.focus() == .focused)
            // The simulated camera ignores a touch right after the button is let go, as the real one does.
            #expect(try await session.touch(x: 0.25, y: 1) == .none)
            #expect(abs(try await box(session).centreX - 0.25) < 0.01)
            await #expect(throws: CameraError.self) { try await session.touch(x: 1.2, y: 0) }
            try await session.cancelTouch()
            await camera.inject { $0.shutterIsStuck = true }
            #expect(try await session.focus() == .failed)
            #expect(await camera.value(code: PropertyCode.focusStatus) == 1)
        }
    }

    @Test("In movie mode a touch moves a spot area and the old area comes back")
    func movieFocusPoint() async throws {
        try await withSession { session, camera in
            try await session.setMode(.movie)
            try await session.touch(x: 0.75, y: 0.25)
            #expect(await camera.value(.focusArea) == 0x102)
            #expect(abs(try await box(session).centreX - 0.75) < 0.01)
            try await session.touch(x: 0.5, y: 0.25)
            try await session.cancelTouch()
            #expect(await camera.value(.focusArea) == 1)
        }
    }

    private func box(_ session: CameraSession) async throws -> LiveViewBox {
        for await frame in await session.liveView() { return try #require(frame.focusBoxes.first) }
        throw CameraError.disconnected
    }

    @Test("Looks go to the first empty slot, never replace one by surprise, and come off singly")
    func looks() async throws {
        let cube = try CameraCube(text: CameraCubeTests.cube(17), name: "Lutty.cube")
        try await withSession { session, camera in
            #expect(try await session.lookSlots().count == 16)
            #expect(try await session.sendLook(cube).slot.number == 1)
            #expect(try await session.sendLook(cube).slot.number == 2)
            let first = try #require(LookSlot(1))
            await #expect(throws: CameraError.slotOccupied(1, "Lutty.cube")) { try await session.sendLook(cube, to: first) }
            _ = try await session.sendLook(cube, to: first, input: .sgamut3, replacing: true)
            #expect(await camera.value(code: PropertyCode.lookSlotInput) == 1)
            await #expect(throws: CameraError.self) { try await session.monitor(.user(first)) }
            try await session.set(.log, to: "on")
            try await session.monitor(.user(first))
            try await session.removeLook(first)
            #expect(await camera.looks == [2: "Lutty.cube"])
            await #expect(throws: CameraError.self) { try await session.removeLook(first) }
        }
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraCaptureTests {
    private struct Collected {
        var proofs: [String] = [], listed: [String] = [], originals: [URL] = [], failures: [CameraError] = []
    }

    private static func collect(_ stream: AsyncStream<CaptureEvent>) async -> Collected {
        var result = Collected()
        for await event in stream {
            switch event {
            case .proof(let shot, let jpeg):
                if jpeg.starts(with: [0xFF, 0xD8]) { result.proofs.append(shot.name) }
            case .listed(let shot): result.listed.append(shot.name)
            case .original(_, _, let file): result.originals.append(file.url)
            case .failed(_, _, let error): result.failures.append(error)
            }
        }
        return result
    }

    @Test("A shot gives a proof, a card entry and both files")
    func single() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession { session, camera in
                await camera.addPhoto(named: "DSC09999")
                let stream = try await session.startCapture(CaptureOptions(folder: folder))
                async let collected = Self.collect(stream)
                #expect(try await session.takePhoto() == .focused)
                let summary = try await session.finishCapture()
                let result = await collected
                #expect(summary.shots.count == 1 && summary.originals == 2 && summary.missing.isEmpty)
                #expect(result.proofs == ["DSC00001"] && result.listed == ["DSC00001"])
                #expect(Set(result.originals.map(\.lastPathComponent)) == ["DSC00001.JPG", "DSC00001.ARW"])
            }
        }
    }

    @Test("A capture given up while it was starting does not stay behind")
    func givenUp() async throws {
        try await withSession { session, _ in
            let start = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try await session.startCapture(CaptureOptions(folder: nil))
            }
            await #expect(throws: CancellationError.self) { try await start.value }
            _ = try await session.startCapture(CaptureOptions(folder: nil))
        }
    }

    @Test("A burst, and shots from the camera's own button, are each delivered once")
    func burst() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession { session, camera in
                try await session.set(.drive, to: "continuous-hi")
                let stream = try await session.startCapture(CaptureOptions(folder: folder, originals: .raw))
                async let collected = Self.collect(stream)
                try await session.takePhoto(hold: .milliseconds(300))
                await camera.pressShutterButton()
                await camera.pressShutterButton()
                let summary = try await session.finishCapture()
                let result = await collected
                let expected = await camera.contents.map(\.stem)
                #expect(expected.count >= 5)
                #expect(result.proofs == expected && result.listed.sorted() == expected)
                #expect(result.originals.map(\.lastPathComponent).sorted() == expected.map { $0 + ".ARW" })
                #expect(summary.missing.isEmpty && summary.failures == 0)
            }
        }
    }

    @Test("A shot whose proof is lost still arrives from the card")
    func lostProof() async throws {
        try await withSession { session, camera in
            await camera.inject { $0.losesProofs = true }
            let stream = try await session.startCapture(CaptureOptions(folder: nil))
            async let collected = Self.collect(stream)
            try await session.takePhoto()
            let summary = try await session.finishCapture()
            let result = await collected
            #expect(result.proofs.isEmpty && result.listed == ["DSC00001"] && summary.shots.count == 1)
        }
    }

    @Test("A shutter that does not fire is an error and leaves the buttons up")
    func stuck() async throws {
        try await withSession { session, camera in
            await camera.inject { $0.shutterIsStuck = true }
            await #expect(throws: CameraError.shutterDidNotFire("It could not focus.")) { try await session.takePhoto() }
            #expect(await session.shutterIsDown == false)
        }
    }

    @Test("Photos in quick succession are all taken, in manual focus too", arguments: [true, false])
    func quickSuccession(focusFirst: Bool) async throws {
        try await withSession { session, camera in
            try await session.set(.focusMode, to: "mf")
            for _ in 0..<4 { try await session.takePhoto(hold: .milliseconds(1), focusFirst: focusFirst) }
            #expect(await camera.contents.count == 4)
        }
    }

    @Test("What is left of the photo before does not count as a photo")
    func leftovers() async throws {
        try await withSession { session, camera in
            // Nobody fetches the first photo's picture, so it stays on offer.
            try await session.takePhoto()
            #expect(await eventually { await session.pendingImageIsReady })
            await camera.inject { $0.shutterIsStuck = true }
            await #expect(throws: CameraError.self) { try await session.takePhoto() }
            #expect(await camera.contents.count == 1)
        }
    }

    @Test("The self-timer is waited for")
    func selfTimer() async throws {
        #expect(["timer-10s", "timer-2s", "single"].map(CameraSetting.selfTimer) == [10, 2, nil])
        try await withSession { session, camera in
            try await session.set(.drive, to: "timer-2s")
            try await session.takePhoto()
            #expect(await camera.contents.count == 1)
        }
    }

    @Test("Without focus, a photo in autofocus is refused and one in manual focus is taken")
    func unfocused() async throws {
        try await withSession { session, camera in
            await camera.inject { $0.cannotFocus = true }
            await #expect(throws: CameraError.self) { try await session.takePhoto(focusFirst: false) }
            try await session.set(.focusMode, to: "mf")
            try await session.takePhoto(focusFirst: false)
            #expect(await camera.contents.count == 1)
        }
    }

    @Test("Unplugging during a transfer loses nothing: the copy resumes and missed shots are found")
    func unplugMidTransfer() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let camera = SimulatedCamera(fileSize: 8 << 20)
            try await withSession(camera: camera) { session, camera in
                let stream = try await session.startCapture(CaptureOptions(folder: folder, originals: .raw))
                async let collected = Self.collect(stream)
                await camera.inject { $0.unplugAfterReads = 1 }
                try await session.takePhoto()
                #expect(await eventually { await !camera.isPlugged })
                await camera.pressShutterButton()
                await camera.plugIn()
                #expect(await eventually { await session.connection == .connected })
                let summary = try await session.finishCapture()
                let result = await collected
                #expect(summary.shots.count == 2 && summary.originals == 2 && summary.failures == 0)
                #expect(result.originals.map(\.lastPathComponent).sorted() == ["DSC00001.ARW", "DSC00002.ARW"])
                let content = try #require(await camera.contents.first), raw = try #require(content.files.last)
                #expect(try Data(contentsOf: folder.appendingPathComponent("DSC00001.ARW")) == SimulatedCamera.bytes(of: content, raw))
            }
        }
    }

    @Test("A clip recorded during a capture is listed and copied")
    func clip() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession { session, _ in
                try await session.set(.log, to: "on")
                let stream = try await session.startCapture(CaptureOptions(folder: folder, includesClips: true))
                async let collected = Self.collect(stream)
                try await session.startRecording()
                try await session.stopRecording()
                let summary = try await session.finishCapture()
                let result = await collected
                #expect(summary.shots.first?.content?.files.first?.video?.isSLog3 == true)
                #expect(result.originals.map(\.lastPathComponent) == ["C0001.MP4"])
            }
        }
    }

    @Test("Joining proofs to card entries copes with repeated names and late files")
    func ledger() {
        func content(_ id: UInt32, _ stem: String, files: Int = 1) -> CardContent {
            CardContent(id: id, kind: .still, createdUTC: .init(milliseconds: UInt64(id)), created: .init(milliseconds: UInt64(id)),
                        files: (1...files).map { CardFile(id: UInt16($0), path: "B:/\(stem).\($0 == 1 ? "JPG" : "ARW")", kind: .jpeg, size: 1) })
        }
        var ledger = ShotLedger()
        ledger.ignore([content(1, "DSC00001")])
        #expect(ledger.addProof(named: "DSC00001.JPG").id == 1)
        #expect(ledger.addProof(named: "DSC00001.JPG").id == 2)
        #expect(ledger.awaitingFiles.count == 2)
        #expect(ledger.add([content(1, "DSC00001"), content(3, "DSC00001"), content(2, "DSC00001")]).map(\.shot.id) == [1, 2])
        #expect(ledger.add([content(3, "DSC00001")]).isEmpty)
        let late = ledger.add([content(3, "DSC00001", files: 2)])
        #expect(late.count == 1 && late[0].shot.id == 2 && late[0].files.map(\.id) == [2])
        #expect(ledger.add([content(9, "DSC00009")]).first?.shot.id == 3)
        #expect(ledger.addProof(named: "DSC00009.JPG").id == 3)
        #expect(ledger.shots.count == 3)
    }

    @Test("A shot without the wanted format is copied in the format it has")
    func wantedFiles() {
        let jpeg = CardFile(id: 1, path: "B:/a.JPG", kind: .jpeg, size: 1), raw = CardFile(id: 2, path: "B:/a.ARW", kind: .raw, size: 1)
        func content(_ files: [CardFile], _ kind: CardContent.Kind = .still) -> CardContent {
            CardContent(id: 1, kind: kind, createdUTC: today, created: today, files: files)
        }
        let options = CaptureOptions(folder: URL(fileURLWithPath: "/"), originals: .raw)
        #expect(options.wanted([jpeg, raw], of: content([jpeg, raw])) == [raw])
        #expect(options.wanted([jpeg], of: content([jpeg, raw])).isEmpty)
        #expect(options.wanted([jpeg], of: content([jpeg])) == [jpeg])
        #expect(options.wanted([jpeg], of: content([jpeg], .clip)).isEmpty)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CardPullTests {
    private static func first(_ session: CameraSession) async throws -> (CardContent, CardFile) {
        let content = try #require(try await session.cardContents(from: today, through: today).first)
        return (content, try #require(content.files.last))
    }

    @Test("Listing pages past 100 entries without repeats")
    func paging() async throws {
        try await withSession { session, camera in
            #expect(try await session.cardContents(from: today, through: today).isEmpty)
            for index in 1...230 { await camera.addPhoto(named: "DSC\(index)", rating: index % 6) }
            let contents = try await session.cardContents(from: today, through: today)
            #expect(contents.count == 230 && Set(contents.map(\.id)).count == 230)
            #expect(contents[4].rating == 5)
            #expect(try await session.cardDays() == [today.startOfDay])
            #expect(try await session.cardContents(from: today.nextDay, through: today.nextDay).isEmpty)
        }
    }

    @Test("A copy has the exact bytes and checksum, and leaves no hidden file")
    func copy() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession(camera: SimulatedCamera(fileSize: 7 << 20)) { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                let pulled = try await session.pull(file, of: content, into: folder)
                let expected = SimulatedCamera.bytes(of: content, file)
                #expect(try Data(contentsOf: pulled.url) == expected)
                #expect(pulled.sha256 == SHA256.hash(data: expected).map { String(format: "%02x", $0) }.joined())
                #expect(pulled.outcome == .copied)
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["DSC1.ARW"])
                #expect(try await session.pull(file, of: content, into: folder).outcome == .alreadyThere)
            }
        }
    }

    @Test("A different file with the same name and size is never overwritten")
    func collision() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                let taken = folder.appendingPathComponent("DSC1.ARW"), old = Data(count: Int(file.size))
                try old.write(to: taken)
                let pulled = try await session.pull(file, of: content, into: folder)
                #expect(pulled.url.lastPathComponent == "DSC1 (2).ARW")
                #expect(try Data(contentsOf: taken) == old)
                #expect(try await session.pull(file, of: content, into: folder).url.lastPathComponent == "DSC1 (2).ARW")
            }
        }
    }

    @Test("A short read fails the copy and removes the damaged part")
    func shortRead() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                await camera.inject { $0.shortReads = 1 }
                await #expect(throws: CameraError.self) { try await session.pull(file, of: content, into: folder) }
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            }
        }
    }

    @Test("An interrupted copy resumes, and a stale part is started again")
    func resume() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let camera = SimulatedCamera(fileSize: 8 << 20)
            try await withSession(camera: camera) { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                await camera.inject { $0.unplugAfterReads = 2 }
                await #expect(throws: CameraError.disconnected) { try await session.pull(file, of: content, into: folder) }
                let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                #expect(left.count == 1 && left[0].hasPrefix(".DSC1.ARW."))
                await camera.plugIn()
                #expect(await eventually { await session.connection == .connected })
                #expect(try await session.pull(file, of: content, into: folder).outcome == .resumed)
                let expected = SimulatedCamera.bytes(of: content, file)
                #expect(try Data(contentsOf: folder.appendingPathComponent("DSC1.ARW")) == expected)

                try FileManager.default.removeItem(at: folder.appendingPathComponent("DSC1.ARW"))
                try Data(count: 5_000_000).write(to: folder.appendingPathComponent(left[0]))
                let restarted = try await session.pull(file, of: content, into: folder)
                #expect(restarted.outcome == .copied)
                #expect(try Data(contentsOf: restarted.url) == expected)
            }
        }
    }

    @Test("Continuing a copy needs room only for what is missing")
    func spaceToResume() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let source = Data(repeating: 5, count: 3_000_000), reserve: Int64 = 64 << 20
            var copy = VerifiedCopy(name: "a.ARW", size: 3_000_000, key: "k", modified: .now, piece: { 1 << 20 },
                                    read: { offset, count in source[Int(offset)..<(Int(offset) + count)] })
            copy.freeSpace = { _ in reserve + 1_000_000 }
            await #expect(throws: CameraError.card("There is not enough space for a.ARW.")) { _ = try await copy.run(into: folder) }
            try source.prefix(2_000_000).write(to: folder.appending(path: ".a.ARW.k.lutty-part"))
            #expect(try await copy.run(into: folder).outcome == .resumed)
            #expect(try Data(contentsOf: folder.appending(path: "a.ARW")) == source)
        }
    }

    @Test("Cancelling stops between pieces and leaves nothing behind")
    func cancel() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession(camera: SimulatedCamera(fileSize: 30 << 20)) { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                let (progress, continuation) = AsyncStream<PullProgress>.makeStream()
                let task = Task { try await session.pull(file, of: content, into: folder) { continuation.yield($0) } }
                for await step in progress {
                    #expect(step.bytes < step.total)
                    break
                }
                task.cancel()
                await #expect(throws: CancellationError.self) { try await task.value }
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            }
        }
    }
}
