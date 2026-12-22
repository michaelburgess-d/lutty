import CryptoKit
import Foundation
import LuttyFoundation
import os

/// One control connection of the camera: it logs in, opens a data port for each file and sends it.
///
/// Only what a camera needs is offered. Folders are pretended, because a camera may ask for the ones on its card, and
/// every file goes into the one receive folder. Listings are empty, so nothing on this Mac can be seen.
struct FTPSession {
    let id: UUID
    let control: Wire
    let peer: String
    let address: LocalAddress
    let login: ReceiverLogin
    let limits: PhotoReceiver.Limits
    let receiver: PhotoReceiver

    private var user = ""
    private var isLoggedIn = false
    private var wrongPasswords = 0
    private var directory = "/"
    private var data: DataPort?
    /// The camera ended this connection, or it broke.
    private let isOver = OSAllocatedUnfairLock(initialState: false)
    /// The camera asked to stop, and the answer has not been given yet.
    private let wantsStop = OSAllocatedUnfairLock(initialState: false)

    init(id: UUID, control: Wire, peer: String, address: LocalAddress, login: ReceiverLogin, limits: PhotoReceiver.Limits,
         receiver: PhotoReceiver) {
        self.id = id
        self.control = control
        self.peer = peer
        self.address = address
        self.login = login
        self.limits = limits
        self.receiver = receiver
    }

    private struct Goodbye: Error {}

    mutating func run() async {
        let (lines, feed) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(64))
        // Read all the time, also during a transfer, so a broken connection is noticed at once.
        let reader = Task { [control, isOver, wantsStop] in
            await Self.read(control, into: feed, wantsStop)
            isOver.withLock { $0 = true }
            feed.finish()
        }
        do {
            try await reply(220, "Lutty")
            var iterator = lines.makeAsyncIterator()
            var commandsBeforeLogin = 0
            while let line = await next(&iterator) {
                if !isLoggedIn {
                    commandsBeforeLogin += 1
                    guard commandsBeforeLogin <= 20 else { break }
                }
                try await answer(line)
            }
        } catch {}
        data?.close()
        control.close()
        reader.cancel()
        await reader.value
    }

    /// Waits for the next command, but not for ever.
    private func next(_ lines: inout AsyncStream<String>.Iterator) async -> String? {
        let timer = Task { [control, seconds = isLoggedIn ? limits.idle : limits.login] in
            try await Task.sleep(for: .seconds(seconds))
            control.close()
        }
        defer { timer.cancel() }
        return await lines.next()
    }

    private static func read(_ control: Wire, into feed: AsyncStream<String>.Continuation, _ wantsStop: OSAllocatedUnfairLock<Bool>) async {
        var buffer = Data()
        while let bytes = try? await control.receive(timeout: nil, limit: 4096) {
            buffer += bytes
            while let end = buffer.firstIndex(of: 10) {
                // Some programs put Telnet's interrupt signs, all above F0, before ABOR.
                let line = String(decoding: buffer[buffer.startIndex..<end].filter { $0 != 13 && $0 <= 0xF0 }, as: UTF8.self)
                if line.uppercased() == "ABOR" { wantsStop.withLock { $0 = true } }
                feed.yield(line)
                buffer = Data(buffer[(end + 1)...])
            }
            // No command is this long.
            guard buffer.count < 2048 else { return control.close() }
        }
    }

    private func reply(_ code: Int, _ text: String) async throws {
        try await control.send(Data("\(code) \(text)\r\n".utf8))
    }

    // MARK: Commands

    private mutating func answer(_ line: String) async throws {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let verb = (parts.first ?? "").uppercased(), argument = parts.count > 1 ? parts[1] : ""
        // The verb only. What follows it may be the password.
        LuttyLog.library.debug("Receiver command \(verb.count <= 4 ? verb : "?", privacy: .public)")
        if verb == "ABOR" { wantsStop.withLock { $0 = false } }
        switch verb {
        case "USER":
            guard !isLoggedIn else { return try await reply(530, "Already logged in.") }
            user = argument
            return try await reply(331, "Password, please.")
        case "PASS": return try await checkPassword(argument)
        case "QUIT":
            try await reply(221, "Goodbye.")
            throw Goodbye()
        case "NOOP": return try await reply(200, "OK.")
        case "SYST": return try await reply(215, "UNIX Type: L8")
        case "FEAT": return try await control.send(Data("211-Features:\r\n EPSV\r\n PASV\r\n UTF8\r\n211 End\r\n".utf8))
        case "AUTH", "PBSZ", "PROT": return try await reply(502, "No encryption.")
        default: break
        }
        guard isLoggedIn else { return try await reply(530, "Log in first.") }
        switch verb {
        case "PWD", "XPWD": try await reply(257, "\"\(quoted(directory))\"")
        case "CWD":
            directory = path(argument)
            try await reply(250, "OK.")
        case "CDUP":
            directory = path("..")
            try await reply(250, "OK.")
        case "MKD", "XMKD": try await reply(257, "\"\(quoted(path(argument)))\"")
        case "TYPE":
            let isKnown = ["A", "A N", "I", "L 8"].contains(argument.uppercased())
            try await reply(isKnown ? 200 : 504, isKnown ? "OK." : "Not this type.")
        case "MODE", "STRU":
            let isKnown = argument.uppercased() == (verb == "MODE" ? "S" : "F")
            try await reply(isKnown ? 200 : 504, isKnown ? "OK." : "Not supported.")
        case "OPTS": try await reply(argument.uppercased().hasPrefix("UTF8") ? 200 : 501, "Names are UTF-8.")
        case "ALLO": try await reply(202, "Not needed.")
        case "PASV", "EPSV": try await openData(verb, argument)
        case "PORT", "EPRT": try await reply(502, "Use passive mode.")
        case "STOR": try await store(argument)
        case "LIST", "NLST", "MLSD": try await listNothing()
        case "SIZE", "MDTM", "MLST": try await reply(550, "No such file.")
        case "ABOR": try await reply(226, "Nothing to stop.")
        case "RETR", "DELE", "RMD", "XRMD", "RNFR", "RNTO", "APPE", "STOU", "REST", "SITE":
            try await reply(550, "Not allowed. Files can only be added.")
        default: try await reply(502, "Not supported.")
        }
    }

    private mutating func checkPassword(_ password: String) async throws {
        guard !isLoggedIn else { return try await reply(230, "Already logged in.") }
        // Digests take the same time to compare whatever the difference.
        let isRight = SHA256.hash(data: Data(password.utf8)) == SHA256.hash(data: Data(login.password.text.utf8))
        guard isRight, user == login.user, !login.password.isEmpty else {
            wrongPasswords += 1
            try await Task.sleep(for: .milliseconds(300))
            try await reply(530, "Wrong user or password.")
            if wrongPasswords >= limits.wrongPasswords { throw Goodbye() }
            return
        }
        isLoggedIn = true
        await receiver.didLogIn(id)
        try await reply(230, "Welcome.")
    }

    /// The folder a path would lead to. Nothing is made and nothing is looked up.
    private func path(_ text: String) -> String {
        var parts = text.hasPrefix("/") ? [] : directory.split(separator: "/").map(String.init)
        for part in text.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
        }
        let path = "/" + parts.joined(separator: "/")
        return path.utf8.count <= 512 ? path : "/"
    }

    private func quoted(_ path: String) -> String { path.replacingOccurrences(of: "\"", with: "\"\"") }

    // MARK: Files

    private mutating func openData(_ verb: String, _ argument: String) async throws {
        if verb == "EPSV", argument.uppercased() == "ALL" { return try await reply(200, "OK.") }
        if verb == "EPSV", !["", "1"].contains(argument) { return try await reply(522, "Use (1).") }
        // The camera sometimes asks for a port and never uses it.
        data?.close()
        data = nil
        let port: DataPort
        do { port = try await DataPort(on: address, for: peer) } catch { return try await reply(425, "No port is free.") }
        data = port
        if verb == "EPSV" { return try await reply(229, "Entering Extended Passive Mode (|||\(port.number)|)") }
        let host = address.address.replacingOccurrences(of: ".", with: ",")
        try await reply(227, "Entering Passive Mode (\(host),\(port.number >> 8),\(port.number & 0xFF))")
    }

    private mutating func takeData() -> DataPort? {
        defer { data = nil }
        return data
    }

    private mutating func listNothing() async throws {
        guard let port = takeData() else { return try await reply(425, "Use PASV first.") }
        defer { port.close() }
        try await reply(150, "Here it comes.")
        do { try await port.wire(timeout: limits.stall).close() } catch { return try await reply(425, "No data connection.") }
        try await reply(226, "Done.")
    }

    private mutating func store(_ argument: String) async throws {
        guard let port = takeData() else { return try await reply(425, "Use PASV first.") }
        defer { port.close() }
        // A plain name of a photo or clip. Anything that could lead elsewhere or be opened as something else is refused.
        guard let name = CardFile.safeName(argument), !name.contains("\\"),
              let kind = CardFile.Kind(fileExtension: (name as NSString).pathExtension),
              WholeFile.canCheck(kind, extension: (name as NSString).pathExtension) else {
            return try await reply(553, "Only plain names of photos and clips.")
        }
        let file: IncomingFile
        do { file = try await receiver.begin(name, kind) } catch {
            await receiver.failed(name, error.localizedDescription)
            return try await reply(452, "No room.")
        }
        do {
            try await reply(150, "Go ahead.")
            let wire = try await port.wire(timeout: limits.stall)
            while let bytes = try await wire.receive(timeout: limits.stall) { try file.append(bytes) }
            // The file itself is checked too, because these signs may come a moment later.
            guard !isOver.withLock({ $0 }), !wantsStop.withLock({ $0 }) else { throw Wire.Failure.closed }
            try await receiver.finish(file)
        } catch {
            file.discard()
            let reason = (error as? LocalizedError)?.errorDescription ?? "The connection broke off."
            await receiver.failed(name, reason)
            // 426 for a broken transfer, 452 for a problem on this Mac.
            return try await reply((error as? IncomingFile.Failure).map { $0.code } ?? 426, "Not stored.")
        }
        try await reply(226, "Stored.")
    }
}
