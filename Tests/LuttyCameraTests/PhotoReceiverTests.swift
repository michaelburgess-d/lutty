import Foundation
@testable import LuttyCamera
import LuttyFoundationTestSupport
import os
import Testing

/// A small FTP client that sends what the A7C II sends, over plain sockets, so it shares no code with the receiver.
private final class FakeCamera: Sendable {
    enum Failure: Error {
        /// Nobody listens, the receiver ended the connection, or it said nothing for ten seconds.
        case connect, closed, silent
    }

    let port: UInt16
    private let control: Int32
    private let isOpen = OSAllocatedUnfairLock(initialState: true)

    init(port: UInt16) async throws {
        self.port = port
        control = try await offThread { try Self.connect(port) }
        #expect(try await answer().hasPrefix("220"))
    }

    deinit { close() }

    func close() {
        guard isOpen.withLock({ open in defer { open = false }; return open }) else { return }
        Darwin.close(control)
    }

    static func connect(_ port: UInt16) throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var one: Int32 = 1, wait = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else {
            Darwin.close(descriptor)
            throw Failure.connect
        }
        return descriptor
    }

    /// One line, or the last line of a longer answer.
    func answer() async throws -> String {
        try await offThread { [control] in
            var line = [UInt8](), last = ""
            while true {
                var byte: UInt8 = 0
                let count = read(control, &byte, 1)
                guard count == 1 else { throw count < 0 && errno == EAGAIN ? Failure.silent : .closed }
                guard byte == 10 else { line.append(byte); continue }
                last = String(decoding: line.filter { $0 != 13 }, as: UTF8.self)
                line = []
                if last.count > 3, last.prefix(3).allSatisfy(\.isNumber), last.dropFirst(3).first == " " { return last }
            }
        }
    }

    @discardableResult
    func say(_ line: String) async throws -> String {
        send(line)
        return try await answer()
    }

    func send(_ line: String) { _ = Array("\(line)\r\n".utf8).withUnsafeBytes { Darwin.write(control, $0.baseAddress, $0.count) } }

    func logIn(_ login: ReceiverLogin) async throws {
        #expect(try await say("USER \(login.user)").hasPrefix("331"))
        #expect(try await say("PASS \(login.password.text)").hasPrefix("230"))
        #expect(try await say("PWD") == "257 \"/\"")
    }

    func openData(extended: Bool = false) async throws -> Int32 {
        let port: UInt16
        if extended {
            port = try #require(UInt16(try await say("EPSV").split(separator: "|").dropLast().last ?? ""))
        } else {
            let answer = try await say("PASV")
            #expect(answer.contains("(127,0,0,1,"))
            let numbers = answer.split { !$0.isNumber }.compactMap { UInt16($0) }
            port = numbers[numbers.count - 2] << 8 | numbers[numbers.count - 1]
        }
        return try await offThread { try Self.connect(port) }
    }

    /// Sends a file as the camera does and returns the final answer.
    @discardableResult
    func store(_ name: String, _ data: Data, extended: Bool = false) async throws -> String {
        let port = try await openData(extended: extended)
        _ = try await say("TYPE I")
        let first = try await say("STOR \(name)")
        guard first.hasPrefix("150") else {
            Darwin.close(port)
            return first
        }
        try await Self.write(data, to: port)
        Darwin.close(port)
        return try await answer()
    }

    static func write(_ data: Data, to port: Int32) async throws {
        try await offThread {
            try data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let count = Darwin.write(port, bytes.baseAddress! + sent, bytes.count - sent)
                    guard count > 0 else { throw Failure.closed }
                    sent += count
                }
            }
        }
    }

    /// Ends a connection the way a lost one ends, without the proper finish.
    static func breakOff(_ port: Int32) {
        var linger = linger(l_onoff: 1, l_linger: 0)
        setsockopt(port, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<Darwin.linger>.size))
        Darwin.close(port)
    }
}

private extension PhotoReceiver.Event {
    /// Whether this says how the transfer of a file ended.
    func isEnd(of name: String) -> Bool {
        switch self {
        case .received(let url), .alreadyHere(let url): url.lastPathComponent == name
        case .failed(let failed, _): failed == name
        default: false
        }
    }
}

/// Collects events and waits for one.
private actor Events {
    private(set) var all: [PhotoReceiver.Event] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<PhotoReceiver.Event>) async {
        task = Task { [weak self] in for await event in stream { await self?.add(event) } }
    }

    private func add(_ event: PhotoReceiver.Event) { all.append(event) }

    func wait(_ count: Int = 1, _ isWanted: (PhotoReceiver.Event) -> Bool) async -> Bool {
        for _ in 0..<1000 {
            if all.filter(isWanted).count >= count { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    var port: UInt16 { all.compactMap { if case .listening(_, let port) = $0 { port } else { nil } }.first ?? 0 }
    var files: [String] { all.compactMap { if case .received(let url) = $0 { url.lastPathComponent } else { nil } } }
}

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct PhotoReceiverTests {
    private static let loopback = LocalAddress(interface: "lo0", address: "127.0.0.1", mask: "255.0.0.0")!

    private func withReceiver(_ limits: PhotoReceiver.Limits = .init(), port: UInt16 = 0, login: ReceiverLogin = .make(), folder: URL,
                              _ body: (PhotoReceiver, Events, ReceiverLogin) async throws -> Void) async throws {
        let receiver = PhotoReceiver(ReceiverSetup(at: Self.loopback, port: port, login: login), into: folder, limits: limits) { Self.loopback }
        let events = await Events(try await receiver.start())
        #expect(await events.wait { if case .listening = $0 { true } else { false } })
        do { try await body(receiver, events, login) } catch {
            await receiver.stop()
            throw error
        }
        await receiver.stop()
        #expect(await events.wait { if case .stopped = $0 { true } else { false } })
        #expect(await !receiver.isListening)
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-receiver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func names(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
    /// A complete JPEG as far as its start and end show.
    private func bytes(_ count: Int, seed: Int = 1) -> Data {
        Data([0xFF, 0xD8]) + Data((0..<(count - 4)).map { UInt8(truncatingIfNeeded: ($0 &* 31 &+ seed) >> 2) }) + Data([0xFF, 0xD9])
    }

    private func box(_ kind: String, _ count: Int, isLong: Bool = false) -> Data {
        func big(_ value: Int, _ bytes: Int) -> Data { Data(CardFixture.little(value, bytes).reversed()) }
        let size = count + (isLong ? 16 : 8)
        return big(isLong ? 1 : size, 4) + Data(kind.utf8) + (isLong ? big(size, 8) : Data()) + Data(repeating: 7, count: count)
    }

    @Test("Two connections send at the same time")
    func two() async throws {
        try await withFolder { folder in
            try await withReceiver(folder: folder) { _, events, login in
                let port = await events.port
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for number in 1...2 {
                        let data = bytes(2 << 20, seed: number)
                        group.addTask {
                            let camera = try await FakeCamera(port: port)
                            try await camera.logIn(login)
                            for file in 1...3 { #expect(try await camera.store("DSC\(number)000\(file).JPG", data.dropLast(2) + Data([UInt8(file), 0xFF, 0xD9])).hasPrefix("226")) }
                        }
                    }
                    try await group.waitForAll()
                }
                #expect(await events.wait(6) { if case .received = $0 { true } else { false } })
                #expect(try names(folder).count == 6)
                #expect(try Data(contentsOf: folder.appending(path: "DSC20003.JPG")) == bytes(2 << 20, seed: 2).dropLast(2) + Data([3, 0xFF, 0xD9]))
            }
        }
    }

    @Test("A transfer that breaks off, stalls or ends with the receiver leaves nothing behind, and the camera can send it again")
    func broken() async throws {
        try await withFolder { folder in
            let login = ReceiverLogin.make()
            var limits = PhotoReceiver.Limits(), port: UInt16 = 0
            limits.stall = 0.3
            try await withReceiver(limits, login: login, folder: folder) { receiver, events, _ in
                port = await events.port
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                func begin(_ name: String) async throws -> Int32 {
                    let data = try await camera.openData()
                    #expect(try await camera.say("STOR \(name)").hasPrefix("150"))
                    try await FakeCamera.write(bytes(100_000), to: data)
                    return data
                }
                FakeCamera.breakOff(try await begin("DSC00001.JPG"))
                #expect(try await camera.answer().hasPrefix("426"))
                // Silence, as when the camera walks out of range.
                let silent = try await begin("DSC00002.JPG")
                #expect(try await camera.answer().hasPrefix("426"))
                Darwin.close(silent)
                // The same connection still works, and the camera sends the file again.
                #expect(try await camera.store("DSC00001.JPG", bytes(100_001)).hasPrefix("226"))
                #expect(try await camera.store("DSC00003.JPG", Data()).hasPrefix("426"))
                #expect(await events.wait(3) { if case .failed = $0 { true } else { false } })
                #expect(await events.files == ["DSC00001.JPG"])
                #expect(try names(folder) == ["DSC00001.JPG"])

                let second = PhotoReceiver(ReceiverSetup(at: Self.loopback, port: port, login: login), into: folder, limits: .init()) { Self.loopback }
                await #expect(throws: ReceiverError.portInUse(port)) { _ = try await second.start() }
                // Turned off in the middle of a file.
                let half = try await begin("DSC00004.JPG")
                await receiver.stop()
                await #expect(throws: FakeCamera.Failure.closed) { while true { _ = try await camera.answer() } }
                Darwin.close(half)
                #expect(try names(folder) == ["DSC00001.JPG"])
            }
            await #expect(throws: FakeCamera.Failure.connect) { _ = try await FakeCamera(port: port) }

            // A crash leaves its hidden file. The next start clears it, and the camera needs no new setup.
            let old = folder.appending(path: ".left.\(IncomingFile.suffix)")
            try bytes(5).write(to: old)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)
            try await withReceiver(port: port, login: login, folder: folder) { _, _, _ in
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                #expect(try await camera.store("DSC00004.JPG", bytes(1000)).hasPrefix("226"))
                #expect(try names(folder) == ["DSC00001.JPG", "DSC00004.JPG"])
            }
        }
    }

    @Test("A file the camera gave up on is refused, also when it ends like a finished one, and sent again it gets its own name")
    func cutOff() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let photo = try Data(contentsOf: card.jpeg("a.JPG", "2026:12:22 10:00:00")), raw = try card.raw("a.ARW", "2026:12:22 10:00:00")
        let files = [("DSC00001.JPG", photo), ("DSC00001.ARW", try Data(contentsOf: raw).dropLast(5_000)),
                     ("DSC00002.HIF", box("ftyp", 16) + box("meta", 300) + box("mdat", 5_000)),
                     ("C0001.MP4", box("ftyp", 16) + box("mdat", 5_000, isLong: true) + box("moov", 100))]
        try await withFolder { folder in
            try await withReceiver(folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                try await camera.logIn(login)
                for (name, data) in files {
                    // The camera ends the data connection properly and only then says that it gave up, or says nothing.
                    #expect(try await camera.store(name, data.dropLast(20)).hasPrefix("426"), "\(name)")
                    #expect(try await camera.say("ABOR").hasPrefix("226"))
                    #expect(try names(folder).allSatisfy { files.map(\.0).contains($0) && $0 != name })
                    #expect(try await camera.store(name, data).hasPrefix("226"), "\(name)")
                }
                #expect(try names(folder) == files.map(\.0).sorted())
                #expect(await events.files.count == files.count)

                // Whole, but the camera has said that it gives up, or its main connection has gone. The receiver learns that
                // beside the file, and nothing shows when it has, so a slow Mac gets more time and another try.
                for hangsUp in [false, true] {
                    var isRefused = false
                    for (number, pause) in [50, 400, 3000].enumerated() where !isRefused {
                        let name = "DSC1\(hangsUp ? 1 : 0)00\(number).JPG", other = try await FakeCamera(port: await events.port)
                        try await other.logIn(login)
                        let data = try await other.openData()
                        #expect(try await other.say("STOR \(name)").hasPrefix("150"))
                        try await FakeCamera.write(photo, to: data)
                        if hangsUp { other.close() } else { other.send("ABOR") }
                        try await Task.sleep(for: .milliseconds(pause))
                        Darwin.close(data)
                        #expect(await events.wait { $0.isEnd(of: name) })
                        isRefused = await !events.files.contains(name)
                        #expect(try names(folder).contains(name) == !isRefused)
                        guard isRefused, !hangsUp else { continue }
                        #expect(try await other.answer().hasPrefix("426"))
                        #expect(try await other.answer().hasPrefix("226"))
                        #expect(try await other.store(name, photo + Data(count: 100_000)).hasPrefix("226"))
                    }
                    #expect(isRefused, "\(hangsUp ? "hung up" : "gave up")")
                }
            }
        }
    }

    @Test("Every way to cut a file short is noticed, also exactly between two of its parts")
    func wholeFiles() throws {
        let card = try CardFixture()
        defer { card.remove() }
        let photo = try Data(contentsOf: card.jpeg("a.JPG", "2026:12:22 10:00:00")), main = photo.count - CardFixture.picture(width: 48, height: 32).count
        let raw = try Data(contentsOf: card.raw("a.ARW", "2026:12:22 10:00:00", stars: .element(3))).dropLast(5_000)
        let clip = box("ftyp", 16) + box("mdat", 900, isLong: true) + box("moov", 100)
        let still = box("ftyp", 16) + box("meta", 50) + box("mdat", 900)
        func isWhole(_ data: Data, _ kind: CardFile.Kind) throws -> Bool { WholeFile.isWhole(try card.write(Data(data), "x", card.dcim, nil), kind) }
        // The photo without its preview ends with an end marker too.
        #expect(photo[main - 2] == 0xFF && photo[main - 1] == 0xD9)
        for (data, kind) in [(photo, .jpeg), (raw, .raw), (clip, .movie), (still, .heif)] as [(Data, CardFile.Kind)] {
            #expect(try isWhole(data, kind))
            for length in Array(stride(from: 0, to: data.count, by: 37)) + [main, 24, 24 + 58, 24 + 916, data.count - 1] where length < data.count {
                #expect(try !isWhole(data.prefix(length), kind), "\(kind) \(length)")
            }
        }
        #expect(try isWhole(raw + Data(count: 10), .raw) && isWhole(photo + Data(count: 70_000), .jpeg))
        #expect(try !isWhole(clip + Data(count: 10), .movie) && !isWhole(clip, .heif) && !isWhole(Data(count: 5_000), .movie))
        // Raw data in two strips and in two tiles, behind a second directory.
        for (starts, counts) in [(0x111, 0x117), (0x144, 0x145)] {
            func entry(_ tag: Int, _ count: Int, _ value: Int) -> Data {
                CardFixture.little(tag, 2) + CardFixture.little(4, 2) + CardFixture.little(count, 4) + CardFixture.little(value, 4)
            }
            let head = CardFixture.little(0x2A4949, 4) + CardFixture.little(8, 4) + CardFixture.little(1, 2) + entry(0x14A, 1, 26) + CardFixture.little(0, 4)
            let second = CardFixture.little(2, 2) + entry(starts, 2, 56) + entry(counts, 2, 64) + CardFixture.little(0, 4)
            let list = [72, 172, 100, 50].reduce(Data()) { $0 + CardFixture.little($1, 4) }
            let data = head + second + list + Data(count: 150)
            #expect(try isWhole(data, .raw) && !isWhole(data.dropLast(), .raw))
        }
    }

    @Test("Wrong passwords end the connection, and nothing works without the right one")
    func passwords() async throws {
        try await withFolder { folder in
            try await withReceiver(folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                for command in ["PASV", "STOR DSC00001.JPG", "PWD", "LIST"] { #expect(try await camera.say(command).hasPrefix("530")) }
                _ = try await camera.say("USER \(login.user)")
                for wrong in ["", "guess"] { #expect(try await camera.say("PASS \(wrong)").hasPrefix("530")) }
                // The right password for another name is wrong too.
                _ = try await camera.say("USER someone")
                #expect(try await camera.say("PASS \(login.password.text)").hasPrefix("530"))
                await #expect(throws: FakeCamera.Failure.closed) { try await camera.say("USER \(login.user)") }
                #expect(await !events.all.contains(.connected(true)))
                #expect(!"\(login)".contains(login.password.text) && !String(reflecting: login).contains(login.password.text))
                #expect(ReceiverLogin.make() != ReceiverLogin.make() && login.password.text.count == 24)
            }
        }
    }

    @Test("No name leads out of the folder, and nothing can be read, replaced or removed")
    func tricks() async throws {
        try await withFolder { root in
            let folder = root.appending(path: "in")
            try await withReceiver(folder: folder) { _, events, login in
                try bytes(10).write(to: folder.appending(path: "DSC00009.JPG"))
                let camera = try await FakeCamera(port: await events.port)
                try await camera.logIn(login)
                for name in ["../DSC00001.JPG", "/tmp/DSC00001.JPG", "a/DSC00001.JPG", "..", ".hidden.JPG", "", "a:b.JPG", "a\\b.JPG",
                             "run.command", "C0001.MXF", "DSC00001", "a\u{0}.JPG", String(repeating: "x", count: 250) + ".JPG"] {
                    #expect(try await camera.store(name, bytes(10)).hasPrefix("553"), "\(name)")
                }
                // Folders from the card are pretended. The file still lands in the one folder.
                #expect(try await camera.say("MKD DCIM/100MSDCF").hasPrefix("257"))
                #expect(try await camera.say("CWD /DCIM/../../100MSDCF").hasPrefix("250"))
                #expect(try await camera.say("PWD") == "257 \"/100MSDCF\"")
                #expect(try await camera.store("DSC00002.JPG", bytes(20)).hasPrefix("226"))
                for command in ["RETR DSC00009.JPG", "DELE DSC00009.JPG", "RNFR DSC00009.JPG", "RNTO x.JPG", "RMD /", "APPE DSC00009.JPG",
                                "REST 5", "SIZE DSC00009.JPG"] {
                    #expect(try await camera.say(command).hasPrefix("550"), "\(command)")
                }
                for command in ["PORT 127,0,0,1,1,1", "EPRT |1|127.0.0.1|257|", "AUTH TLS", "WHAT"] {
                    #expect(try await camera.say(command).hasPrefix("502"), "\(command)")
                }
                for command in ["SYST", "FEAT", "NOOP", "CDUP", "OPTS UTF8 ON"] { #expect(try await camera.say(command).hasPrefix("2")) }
                #expect(try await camera.say("STOR DSC00003.JPG").hasPrefix("425"))
                for command in ["LIST", "NLST", "MLSD"] {
                    let port = try await camera.openData()
                    #expect(try await camera.say(command).hasPrefix("150"))
                    var byte: UInt8 = 0
                    #expect(read(port, &byte, 1) == 0)
                    Darwin.close(port)
                    #expect(try await camera.answer().hasPrefix("226"))
                }
                #expect(try names(folder) == ["DSC00002.JPG", "DSC00009.JPG"])
                #expect(try names(root) == ["in"])
                #expect(try Data(contentsOf: folder.appending(path: "DSC00009.JPG")) == bytes(10))
            }
        }
    }

    @Test("The same file again is recognised, and another file with that name is kept beside it")
    func sameName() async throws {
        try await withFolder { folder in
            try await withReceiver(folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                try await camera.logIn(login)
                for data in [bytes(500), bytes(500), bytes(500, seed: 9), bytes(500, seed: 9), bytes(501)] {
                    #expect(try await camera.store("DSC00001.JPG", data).hasPrefix("226"))
                }
                #expect(try names(folder) == ["DSC00001 (2).JPG", "DSC00001 (3).JPG", "DSC00001.JPG"])
                #expect(await events.all.filter { if case .alreadyHere = $0 { true } else { false } }.count == 2)
                #expect(try Data(contentsOf: folder.appending(path: "DSC00001.JPG")) == bytes(500))
            }
        }
    }

    @Test("Limits hold for size, space, idle time and connections, and another device's idle ones do not keep the camera out")
    func limits() async throws {
        try await withFolder { folder in
            var limits = PhotoReceiver.Limits()
            (limits.fileSize, limits.connections) = (1000, 3)
            try await withReceiver(limits, folder: folder) { _, events, login in
                let port = await events.port
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                #expect(try await camera.store("DSC00001.JPG", bytes(1001)).hasPrefix("452"))
                #expect(try await camera.store("DSC00001.JPG", bytes(1000)).hasPrefix("226"))
                var idle: [FakeCamera] = []
                for _ in 1...6 { idle.append(try await FakeCamera(port: port)) }
                // The oldest idle ones went. The camera's first connection stayed, and its second gets in.
                await #expect(throws: FakeCamera.Failure.closed) { try await idle[3].answer() }
                let second = try await FakeCamera(port: port)
                try await second.logIn(login)
                #expect(try await second.store("DSC00002.JPG", bytes(100)).hasPrefix("226"))
                #expect(try await camera.store("DSC00003.JPG", bytes(100)).hasPrefix("226"))
                #expect(try await idle[5].say("NOOP").hasPrefix("200"))
                // Nobody has to leave once all have logged in.
                try await idle[5].logIn(login)
                await #expect(throws: FakeCamera.Failure.closed) { _ = try await FakeCamera(port: port) }
            }
            // Each connection has all the time it needs until it has nothing left to say.
            limits = .init()
            limits.login = 0.2
            try await withReceiver(limits, folder: folder) { _, events, _ in
                let silent = try await FakeCamera(port: await events.port)
                await #expect(throws: FakeCamera.Failure.closed) { try await silent.answer() }
            }
            limits = .init()
            limits.idle = 0.2
            try await withReceiver(limits, folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                _ = try await camera.say("USER \(login.user)")
                #expect(try await camera.say("PASS \(login.password.text)").hasPrefix("230"))
                await #expect(throws: FakeCamera.Failure.closed) { try await camera.answer() }
            }
            limits = .init()
            limits.freeSpace = .max
            try await withReceiver(limits, folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                try await camera.logIn(login)
                #expect(try await camera.store("DSC00004.JPG", bytes(10)).hasPrefix("452"))
            }
            #expect(try names(folder) == ["DSC00001.JPG", "DSC00002.JPG", "DSC00003.JPG"])
        }
    }

    @Test("A new network address ends receiving and says what to do")
    func addressChange() async throws {
        try await withFolder { folder in
            let isGone = OSAllocatedUnfairLock(initialState: false)
            var limits = PhotoReceiver.Limits()
            limits.addressCheck = .milliseconds(20)
            let changed = ReceiverError.addressChanged(old: "127.0.0.1", new: nil)
            let receiver = PhotoReceiver(ReceiverSetup(at: Self.loopback, port: 0), into: folder, limits: limits) {
                if isGone.withLock({ $0 }) { throw changed }
                return Self.loopback
            }
            let events = await Events(try await receiver.start())
            isGone.withLock { $0 = true }
            #expect(await events.wait { $0 == .stopped(changed) })
            #expect(changed.localizedDescription.contains("again"))
            await #expect(throws: changed) { _ = try await receiver.start() }
            // An address no interface has.
            let gone = LocalAddress(interface: "en9", address: "192.0.2.7", mask: "255.255.255.0")!
            #expect(throws: ReceiverError.self) { try ReceiverSetup(at: gone).currentAddress() }
            #expect(!gone.reaches("192.0.3.7") && gone.reaches("192.0.2.9") && !gone.reaches("fe80::1"))
            #expect(LocalAddress.all().allSatisfy { !$0.isLoopback } && LocalAddress.named("lo0")?.address == "127.0.0.1")
        }
    }
}
