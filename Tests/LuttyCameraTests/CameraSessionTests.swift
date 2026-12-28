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

/// Every setting on the camera, and the two that hand its mode dial to the Mac.
private func everything(on camera: SimulatedCamera) async -> [String: UInt64] {
    var values: [String: UInt64] = [:]
    for setting in CameraSetting.allCases { values[setting.rawValue] = await camera.value(setting) }
    values["host priority"] = await camera.value(code: PropertyCode.hostPriority)
    values["mode dial"] = await camera.value(code: PropertyCode.programMode)
    return values
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CameraSessionTests {
    enum Change: String, CaseIterable {
        case ordinary, log
        case movieFormats = "movie formats"
        case cancelledCaller = "cancelled caller"
        case kept
    }

    @Test("Closing puts back the first value of everything that changed, unless the changes are kept", arguments: Change.allCases)
    func restoreLog(change: Change) async throws {
        let camera = SimulatedCamera(), before = await everything(on: camera)
        switch change {
        case .ordinary:
            try await withSession(camera: camera) { session, camera in
                #expect(try await session.set(.iso, to: "400") == "400")
                try await session.set(.iso, to: "800")
                try await session.set(.shutter, to: "1/50")
                try await session.set(.whiteBalance, to: "daylight")
                #expect(await camera.value(.iso) == 800)
            }
        case .log:
            // The camera stays in log mode after a session, and its other settings differ inside it.
            try await withSession(camera: camera) { session, camera in
                try await session.set(.iso, to: "200")
                try await session.set(.log, to: "on")
                #expect(await session.status.mode == ShootingMode(.movie, .m))
                #expect(await session.status.isLogOn)
                try await session.monitor(.log)
                try await session.setMode(.photo)
                #expect(await camera.value(.log) == 0x501)
            }
        case .movieFormats:
            // The camera keeps a frame rate and a quality for each format.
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
        case .cancelledCaller:
            let task = Task {
                try await withSession(camera: camera) { session, _ in
                    try await session.set(.iso, to: "400")
                    try await Task.sleep(for: .seconds(30))
                }
            }
            #expect(await eventually { await camera.value(.iso) == 400 })
            task.cancel()
            _ = await task.result
        case .kept:
            try await withSession(camera: camera) { session, _ in
                try await session.set(.log, to: "on")
                await session.keepChanges()
            }
            #expect(await camera.value(.log) == 0x501)
            #expect(await camera.value(code: PropertyCode.programMode) == 1)
            return
        }
        #expect(await everything(on: camera) == before)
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
        #expect(await session.close().unrestored == left.unrestored, "Closing twice gives the same answer")
        await #expect(throws: CameraError.closed) { try await session.open() }
        await camera.plugIn()
        return left.unrestored
    }

    @Test("What a lost session could not put back, the next one does when it closes, with the oldest values")
    func adopt() async throws {
        let camera = SimulatedCamera(), before = await everything(on: camera)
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
        #expect(await everything(on: camera) == before)

        // The same for a setting the camera refuses to take back while it is connected.
        let refused = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        try await refused.open()
        try await refused.set(.iso, to: "400")
        try await refused.set(.shutter, to: "1/50")
        await camera.inject { $0.ignoredWrites = [CameraSetting.iso.code] }
        let left = await refused.close().unrestored
        #expect(left.descriptions == ["ISO: auto"])
        #expect(await camera.value(.shutter) == 0x1_0064)
        await camera.inject { $0 = .init() }
        let next = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        await next.adopt(left)
        try await next.open()
        #expect(await next.close().unrestored.isEmpty)
        #expect(await everything(on: camera) == before)

        // What Lutty changes only for itself is put back too, but the person gets no warning about it.
        var hidden = SettingsJournal()
        hidden.record(PropertyCode.transferSize, original: 1, in: .init(program: 1, log: 1))
        #expect(!hidden.isEmpty && hidden.descriptions.isEmpty)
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

    @Test("After an unplug, closing puts settings back once the camera is there, also while it is just coming back, and waits for no camera")
    func closeDuringReconnect() async throws {
        for isBack in [true, false] {
            let camera = SimulatedCamera(), before = await everything(on: camera)
            let session = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
            try await session.open()
            try await session.set(.iso, to: "400")
            await camera.unplug()
            #expect(await eventually { await session.connection == .reconnecting })
            await #expect(throws: CameraError.disconnected) { try await session.set(.iso, to: "800") }
            if isBack {
                await camera.plugIn()
                #expect(await eventually { await session.connection == .connected })
                try await session.set(.iso, to: "800")
            } else {
                let known = await camera.log.count
                await camera.inject { $0.busyReplies = [.extensionInfo: 10] }
                await camera.plugIn()
                #expect(await eventually { await camera.log.dropFirst(known).contains { $0.operation == .extensionInfo } })
                #expect(await session.connection == .reconnecting)
            }
            #expect(await session.close().unrestored.isEmpty)
            #expect(await everything(on: camera) == before, "\(isBack ? "connected again" : "coming back")")
        }

        let camera = SimulatedCamera()
        let waiting = CameraSession(connector: SimulatedConnector(camera), timing: .quick)
        try await waiting.open()
        await camera.unplug()
        #expect(await eventually { await waiting.connection == .reconnecting })
        // Without a camera this would otherwise last until the suite's time limit.
        #expect(await waiting.close().unrestored.isEmpty)
        #expect(await waiting.connection == .closed)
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

    @Test("Closing stops a recording Lutty started, and leaves alone one the person started, whatever Lutty recorded before")
    func recordingOfThePerson() async throws {
        let own = SimulatedCamera()
        try await withSession(camera: own) { session, camera in
            await #expect(throws: CameraError.self) { try await session.stopRecording() }
            try await session.startRecording()
            #expect(await session.status.isRecording)
            await #expect(throws: CameraError.self) { try await session.startRecording() }
            try await session.stopRecording()
            #expect(await camera.contents.count == 1)
            try await session.startRecording()
        }
        #expect(await own.value(code: PropertyCode.recordingState) == 0)

        for lutty in ["ended on the camera", "never began", "ended while unplugged"] {
            let camera = SimulatedCamera()
            try await withSession(camera: camera) { session, camera in
                switch lutty {
                case "never began":
                    await camera.inject { $0.movieIsStuck = true }
                    await #expect(throws: CameraError.self) { try await session.startRecording() }
                    await camera.inject { $0 = .init() }
                case "ended while unplugged":
                    try await session.startRecording()
                    await camera.unplug()
                    #expect(await eventually { await session.connection == .reconnecting })
                    await camera.pressMovieButton()
                    await camera.plugIn()
                    #expect(await eventually { await session.connection == .connected })
                default:
                    try await session.startRecording()
                    await camera.pressMovieButton()
                }
                #expect(await eventually { await !session.status.isRecording })
                await camera.pressMovieButton()
                #expect(await eventually { await session.status.isRecording })
            }
            #expect(await camera.value(code: PropertyCode.recordingState) == 1, "Lutty's recording \(lutty)")
        }
    }

    @Test("Looks go to the first empty slot, never replace one by surprise, and come off singly")
    func looks() async throws {
        let cube = try CameraCube(text: "LUT_3D_SIZE 17\n" + String(repeating: "0.5 0.25 1\n", count: 17 * 17 * 17), name: "Lutty.cube")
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
    @Test("A tethered bracket keeps every companion and restores shutter speed", arguments: [SonySequence.hdr, .hdr5])
    func bracket(_ mode: SonySequence) async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession(camera: SimulatedCamera(fileSize: 4096)) { session, camera in
                try await session.set(.iso, to: "200")
                let group = try await session.photograph(mode, into: folder)
                let stops: [Double] = mode == .hdr ? [-2, 0, 2] : [-2, -1, 0, 1, 2]
                #expect(group.frames.compactMap(\.stops) == stops)
                #expect(Set(group.frames.map(\.id)).count == stops.count)
                #expect(group.originals(in: folder).count == stops.count * 2)
                #expect(group.originals(in: folder).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
                #expect(await camera.value(.shutter) == 0x1_0064)
            }
        }
    }

    @Test("A dial change interrupts HDR and survives cleanup")
    func changedShutter() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession(camera: SimulatedCamera(fileSize: 4096)) { session, camera in
                try await session.set(.iso, to: "200")
                await #expect(throws: CameraError.self) {
                    _ = try await session.photograph(.hdr, into: folder) { text in
                        if text == "Taking 2 of 3…" { await camera.turnDial(.shutter, to: 0x1_0032) }
                    }
                }
                #expect(await camera.value(.shutter) == 0x1_0032)
                #expect(await camera.contents.count == 1)
            }
        }
    }

    @Test("Cancelling between exposures puts the temporary shutter speed back and stops the group")
    func cancelBracket() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession(camera: SimulatedCamera(fileSize: 4096)) { session, camera in
                try await session.set(.iso, to: "200")
                let task = Task {
                    try await session.photograph(.hdr, into: folder) { text in
                        if text == "Taking 2 of 3…" { withUnsafeCurrentTask { $0?.cancel() } }
                    }
                }
                await #expect(throws: CancellationError.self) { _ = try await task.value }
                #expect(await camera.value(.shutter) == 0x1_0064)
                #expect(await session.shutterIsDown == false)
                #expect(await camera.contents.count == 1)
                #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasSuffix(".capture.json") })
            }
        }
    }

    @Test("A burst preserves irregular intervals and gaps, with a fallback for tied clocks")
    func intervals() {
        #expect(MovingPhoto.intervals([1000, 1000, 1100, 3000]) == [0.125, 0.1, 1.9])
    }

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

    @Test("Every shot is delivered once: one photo, a burst, the camera's own button, and one without the wanted format")
    func burst() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession { session, camera in
                func capture(_ originals: CaptureOptions.Originals,
                             _ shoot: () async throws -> Void) async throws -> (summary: CaptureSummary, shots: Collected, taken: [CardContent]) {
                    let before = await camera.contents.count
                    let stream = try await session.startCapture(CaptureOptions(folder: folder, originals: originals))
                    async let collected = Self.collect(stream)
                    try await shoot()
                    let summary = try await session.finishCapture()
                    let result = await collected, taken = Array(await camera.contents.dropFirst(before)), names = taken.map(\.stem)
                    #expect(result.proofs == names && result.listed.sorted() == names && summary.shots.count == names.count)
                    #expect(summary.missing.isEmpty && summary.failures == 0 && summary.originals == result.originals.count)
                    return (summary, result, taken)
                }

                await camera.addPhoto(named: "DSC09999")
                let one = try await capture(.all) { () async throws in #expect(try await session.takePhoto() == .focused) }
                #expect(one.taken.map(\.stem) == ["DSC00001"])
                #expect(Set(one.shots.originals.map(\.lastPathComponent)) == ["DSC00001.JPG", "DSC00001.ARW"])

                try await session.set(.drive, to: "continuous-hi")
                let many = try await capture(.raw) {
                    try await session.takePhoto(hold: .milliseconds(300))
                    await camera.pressShutterButton()
                    await camera.pressShutterButton()
                }
                #expect(many.taken.count >= 5)
                #expect(many.shots.originals.map(\.lastPathComponent).sorted() == many.taken.map { $0.stem + ".ARW" })

                // Asked for RAW, but the camera writes only JPEG.
                try await session.set(.drive, to: "single")
                try await session.set(.fileFormat, to: "jpeg")
                let other = try await capture(.raw) { try await session.takePhoto() }
                #expect(other.shots.originals.map(\.lastPathComponent) == other.taken.map { $0.stem + ".JPG" } && other.taken.count == 1)
            }
        }
        // A JPEG whose RAW is still to come is left alone, and so is a clip.
        let jpeg = CardFile(id: 1, path: "B:/a.JPG", kind: .jpeg, size: 1), raw = CardFile(id: 2, path: "B:/a.ARW", kind: .raw, size: 1)
        let options = CaptureOptions(folder: URL(fileURLWithPath: "/"), originals: .raw)
        #expect(options.wanted([jpeg], of: CardContent(id: 1, kind: .still, createdUTC: today, created: today, files: [jpeg, raw])).isEmpty)
        #expect(options.wanted([jpeg], of: CardContent(id: 1, kind: .clip, createdUTC: today, created: today, files: [jpeg])).isEmpty)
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

    @Test("Photos in quick succession are all taken, in manual focus too", arguments: [true, false])
    func quickSuccession(focusFirst: Bool) async throws {
        try await withSession { session, camera in
            try await session.set(.focusMode, to: "mf")
            for _ in 0..<4 { try await session.takePhoto(hold: .milliseconds(1), focusFirst: focusFirst) }
            #expect(await camera.contents.count == 4)
        }
        // How much longer the camera may take before a photo counts as failed.
        #expect(["timer-10s", "timer-2s", "single"].map(CameraSetting.selfTimer) == [10, 2, nil])
    }

    @Test("A photo that was not taken is an error, and what is left of the photo before does not count as one")
    func leftovers() async throws {
        try await withSession { session, camera in
            // Nobody fetches the first photo's picture, so it stays on offer.
            try await session.takePhoto()
            #expect(await eventually { await session.pendingImageIsReady })
            await camera.inject { $0.shutterIsStuck = true }
            await #expect(throws: CameraError.shutterDidNotFire("It could not focus.")) { try await session.takePhoto() }
            #expect(await session.shutterIsDown == false)
            #expect(await camera.contents.count == 1)

            // Without focus the camera refuses in autofocus and fires in manual focus.
            await camera.inject {
                $0 = .init()
                $0.cannotFocus = true
            }
            await #expect(throws: CameraError.self) { try await session.takePhoto(focusFirst: false) }
            #expect(await camera.contents.count == 1)
            try await session.set(.focusMode, to: "mf")
            try await session.takePhoto(focusFirst: false)
            #expect(await camera.contents.count == 2)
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

    @Test("Joining proofs to card entries copes with repeated names and late files")
    func ledger() throws {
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

        // The camera counts to 9999 and starts again, so an old photo must not pass for the shot just taken.
        let old = content(1_000_000, "DSC00001"), new = content(9_000_000, "DSC00001")
        var shoot = ShotLedger()
        shoot.ignore([old])
        #expect(shoot.addProof(named: "DSC00001.JPG").item == nil)
        let item = try #require(shoot.add([old, new]).first?.shot.item)
        #expect(item.name == "DSC00001" && item.taken == new.created)
        #expect(item.id == RemoteRoll.item(new)?.id && item.id != RemoteRoll.item(old)?.id)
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

    @Test("A short read or a cancel ends the copy and leaves nothing behind")
    func shortRead() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            try await withSession(camera: SimulatedCamera(fileSize: 30 << 20)) { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                await camera.inject { $0.shortReads = 1 }
                await #expect {
                    try await session.pull(file, of: content, into: folder)
                } throws: { if case CameraError.verification = $0 { true } else { false } }
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

                // Cancel the transfer synchronously at its first chunk. A separate
                // stream consumer may be scheduled after the file is published.
                let task = Task {
                    try await session.pull(file, of: content, into: folder) { step in
                        #expect(step.bytes > 0 && step.bytes < step.total)
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                await #expect(throws: CancellationError.self) { try await task.value }
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            }
        }
    }

    @Test("A copy has the exact bytes and checksum, also when it was interrupted or finds a stale part")
    func resume() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let camera = SimulatedCamera(fileSize: 8 << 20)
            try await withSession(camera: camera) { session, camera in
                await camera.addPhoto(named: "DSC1")
                let (content, file) = try await Self.first(session)
                let expected = SimulatedCamera.bytes(of: content, file)
                let checksum = SHA256.hash(data: expected).map { String(format: "%02x", $0) }.joined()
                func check(_ pulled: PulledFile, _ outcome: PulledFile.Outcome) throws {
                    #expect(pulled.outcome == outcome && pulled.sha256 == checksum)
                    #expect(try Data(contentsOf: pulled.url) == expected)
                    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["DSC1.ARW"])
                }

                await camera.inject { $0.unplugAfterReads = 2 }
                await #expect(throws: CameraError.disconnected) { try await session.pull(file, of: content, into: folder) }
                let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                #expect(left.count == 1 && left[0].hasPrefix(".DSC1.ARW."))
                await camera.plugIn()
                #expect(await eventually { await session.connection == .connected })
                try check(try await session.pull(file, of: content, into: folder), .resumed)

                // The hidden file holds something else, so the copy starts again.
                try FileManager.default.removeItem(at: folder.appendingPathComponent("DSC1.ARW"))
                try Data(count: 5_000_000).write(to: folder.appendingPathComponent(left[0]))
                try check(try await session.pull(file, of: content, into: folder), .copied)
                #expect(try await session.pull(file, of: content, into: folder).outcome == .alreadyThere)
            }
        }
        // Continuing needs room only for what is missing.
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
}
