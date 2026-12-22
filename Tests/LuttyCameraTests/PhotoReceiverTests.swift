import Foundation
@testable import LuttyCamera
import LuttyFoundationTestSupport
import os
import Testing

/// A small FTP client that sends what the A7C II sends, over plain sockets, so it shares no code with the receiver.
private final class FakeCamera: Sendable {
    enum Failure: Error { case connect, closed }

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
                guard read(control, &byte, 1) == 1 else { throw Failure.closed }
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

    @Test("A photo arrives whole, under its own name, and is announced once")
    func normal() async throws {
        try await withFolder { folder in
            try await withReceiver(folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port), photo = bytes(3 << 20)
                try await camera.logIn(login)
                #expect(await events.wait { $0 == .connected(true) })
                // The camera first opens a port it never uses.
                _ = try await camera.say("PASV")
                _ = try await camera.say("TYPE A")
                #expect(try await camera.store("DSC00001.JPG", photo).hasPrefix("226"))
                #expect(try Data(contentsOf: folder.appending(path: "DSC00001.JPG")) == photo)
                let clip = box("ftyp", 16) + box("mdat", 5_000, isLong: true) + box("moov", 100)
                #expect(try await camera.store("C0001.MP4", clip, extended: true).hasPrefix("226"))
                #expect(try await camera.say("QUIT").hasPrefix("221"))
                #expect(await events.wait { $0 == .connected(false) })
                #expect(await events.files == ["DSC00001.JPG", "C0001.MP4"])
                #expect(try names(folder) == ["C0001.MP4", "DSC00001.JPG"])
            }
        }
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

    @Test("A transfer that breaks off, stalls or ends with its connection leaves nothing behind")
    func broken() async throws {
        try await withFolder { folder in
            var limits = PhotoReceiver.Limits()
            limits.stall = 0.3
            try await withReceiver(limits, folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                try await camera.logIn(login)
                func begin(_ name: String) async throws -> Int32 {
                    let port = try await camera.openData()
                    #expect(try await camera.say("STOR \(name)").hasPrefix("150"))
                    try await FakeCamera.write(bytes(100_000), to: port)
                    return port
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
                // Both connections end together: the file may be cut short, so it does not count.
                let last = try await begin("DSC00004.JPG")
                camera.close()
                try await Task.sleep(for: .milliseconds(100))
                Darwin.close(last)
                #expect(await events.wait(4) { if case .failed = $0 { true } else { false } })
                #expect(await events.files == ["DSC00001.JPG"])
                #expect(try names(folder) == ["DSC00001.JPG"])
            }
        }
    }

    @Test("A cut-off file that ends like a finished one is refused, and sent again it gets its own name")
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
                // Whole, but the camera has already said that it gives up.
                let port = try await camera.openData()
                #expect(try await camera.say("STOR DSC00003.JPG").hasPrefix("150"))
                try await FakeCamera.write(photo, to: port)
                camera.send("ABOR")
                try await Task.sleep(for: .milliseconds(100))
                Darwin.close(port)
                #expect(try await camera.answer().hasPrefix("426"))
                #expect(try await camera.answer().hasPrefix("226"))
                #expect(try await camera.store("DSC00003.JPG", photo + Data(count: 100_000)).hasPrefix("226"))
                #expect(await events.files.count == 5)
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
                await #expect(throws: FakeCamera.Failure.self) { try await camera.say("USER \(login.user)") }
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

    @Test("A receiver that comes back takes the same camera again, and only one uses a port")
    func restart() async throws {
        try await withFolder { folder in
            let login = ReceiverLogin.make()
            var port: UInt16 = 0
            try await withReceiver(login: login, folder: folder) { receiver, events, _ in
                port = await events.port
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                let half = try await camera.openData()
                #expect(try await camera.say("STOR DSC00001.JPG").hasPrefix("150"))
                try await FakeCamera.write(bytes(1000), to: half)
                let second = PhotoReceiver(ReceiverSetup(at: Self.loopback, port: port, login: login), into: folder, limits: .init()) { Self.loopback }
                await #expect(throws: ReceiverError.portInUse(port)) { _ = try await second.start() }
                // Turned off in the middle of a file.
                await receiver.stop()
                await #expect(throws: (any Error).self) { while true { _ = try await camera.answer() } }
                Darwin.close(half)
                #expect(try names(folder).isEmpty)
            }
            await #expect(throws: FakeCamera.Failure.self) { _ = try await FakeCamera(port: port) }
            let old = folder.appending(path: ".left.\(IncomingFile.suffix)")
            try bytes(5).write(to: old)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)
            try await withReceiver(port: port, login: login, folder: folder) { _, _, _ in
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                #expect(try await camera.store("DSC00001.JPG", bytes(1000)).hasPrefix("226"))
                #expect(try names(folder) == ["DSC00001.JPG"])
            }
        }
    }

    @Test("Limits hold for size, space, connections and idle time")
    func limits() async throws {
        try await withFolder { folder in
            var limits = PhotoReceiver.Limits()
            (limits.fileSize, limits.connections, limits.idle, limits.login) = (1000, 2, 0.5, 0.3)
            try await withReceiver(limits, folder: folder) { _, events, login in
                let port = await events.port
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                #expect(try await camera.store("DSC00001.JPG", bytes(1001)).hasPrefix("452"))
                #expect(try await camera.store("DSC00001.JPG", bytes(1000)).hasPrefix("226"))
                // One that never logs in is sent away, and so is one too many.
                let silent = try await FakeCamera(port: port)
                await #expect(throws: FakeCamera.Failure.self) { try await silent.answer() }
                let second = try await FakeCamera(port: port)
                try await second.logIn(login)
                await #expect(throws: FakeCamera.Failure.self) { _ = try await FakeCamera(port: port) }
                await #expect(throws: FakeCamera.Failure.self) { try await camera.answer() }
            }
            limits.freeSpace = .max
            try await withReceiver(limits, folder: folder) { _, events, login in
                let camera = try await FakeCamera(port: await events.port)
                try await camera.logIn(login)
                #expect(try await camera.store("DSC00002.JPG", bytes(10)).hasPrefix("452"))
                #expect(try names(folder) == ["DSC00001.JPG"])
            }
        }
    }

    @Test("Idle connections of another device do not keep the camera out")
    func crowd() async throws {
        try await withFolder { folder in
            var limits = PhotoReceiver.Limits()
            limits.connections = 3
            try await withReceiver(limits, folder: folder) { _, events, login in
                let port = await events.port
                let camera = try await FakeCamera(port: port)
                try await camera.logIn(login)
                var idle: [FakeCamera] = []
                for _ in 1...6 { idle.append(try await FakeCamera(port: port)) }
                // The oldest idle ones went. The camera's first connection stayed, and its second gets in.
                await #expect(throws: FakeCamera.Failure.self) { try await idle[3].answer() }
                let second = try await FakeCamera(port: port)
                try await second.logIn(login)
                #expect(try await second.store("DSC00001.JPG", bytes(100)).hasPrefix("226"))
                #expect(try await camera.store("DSC00002.JPG", bytes(100)).hasPrefix("226"))
                #expect(try await idle[5].say("NOOP").hasPrefix("200"))
            }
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

    @Test("A port that takes connections and stays silent, as behind the firewall, is told from one that answers")
    func reach() async throws {
        try await withFolder { folder in
            try await withReceiver(folder: folder) { _, events, _ in
                #expect(await PhotoReceiver.answers("127.0.0.1", await events.port, within: 5))
                #expect(await !events.all.contains(.connected(true)))
            }
        }
        // The kernel accepts these connections and nobody ever answers them.
        let silent = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(silent) }
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(silent, $0, length)
                _ = getsockname(silent, $0, &length)
            }
        }
        #expect(listen(silent, 4) == 0)
        #expect(await !PhotoReceiver.answers("127.0.0.1", UInt16(bigEndian: address.sin_port), within: 0.3))
    }

    @Test("The login is kept in a private file, and a damaged one means setting up again")
    func store() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-receiver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReceiverSetupStore(file: folder.appending(path: "receiver.json"))
        #expect(store.load() == nil)
        var setup = ReceiverSetup(at: Self.loopback)
        setup.before = SendingChoices(server: 3, newFiles: 2, photos: 2, clips: 3)
        try store.save(setup)
        try store.save(setup)
        #expect(store.load() == setup)
        #expect(try names(folder) == ["receiver.json"])
        #expect(try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int == 0o600)
        try Data("{".utf8).write(to: store.file)
        #expect(store.load() == nil)
        try store.remove()
        try store.remove()
        #expect(try names(folder).isEmpty)
    }

    @Test("A received photo has the ID it has on the card")
    func item() throws {
        let card = try CardFixture()
        defer { card.remove() }
        let photo = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00", stars: .element(5))
        let copy = card.root.appending(path: "DSC00001 (2).JPG")
        try FileManager.default.copyItem(at: photo, to: copy)
        let item = try #require(RollItem(received: photo))
        #expect(item.id == RollItem.id(name: "DSC00001", taken: try #require(CameraClock(wallTime: "2026:12:22 10:00:00"))) && item.rating == 5)
        #expect(RollItem(received: copy)?.id == item.id && RollItem(received: card.root) == nil)
    }
}
