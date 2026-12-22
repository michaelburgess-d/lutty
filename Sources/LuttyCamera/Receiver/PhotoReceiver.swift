import CryptoKit
import Foundation
import LuttyFoundation
import Network

/// Receives the photos a camera sends over the network, into one folder.
///
/// It listens only between `start()` and `stop()`, on one address, for one login, and takes connections only from the
/// same local network. The camera can add files and nothing else: it cannot read, replace, rename or delete any.
/// The connection is not encrypted, because the camera offers nothing better that works without a certificate on it.
public actor PhotoReceiver {
    public enum Event: Equatable, Sendable {
        case listening(address: String, port: UInt16)
        /// False when this Mac cannot even reach its own port, most likely because the macOS firewall
        /// keeps connections out. True follows once that has changed. Not sent when all is well from the start.
        case reachable(Bool)
        /// True when the camera has logged in, false when its last connection ended. It connects again by itself.
        case connected(Bool)
        case receiving(name: String)
        /// A new, complete file. `RollItem(received:)` describes it.
        case received(URL)
        /// The camera sent a file again that is already in the folder.
        case alreadyHere(URL)
        /// The camera keeps the file on its card and usually sends it again.
        case failed(name: String, reason: String)
        /// The last event. The error is nil after `stop()`.
        case stopped(ReceiverError?)
    }

    public struct Limits: Sendable {
        public var fileSize: UInt64 = 16 << 30
        /// Free space that is never used.
        public var freeSpace: UInt64 = 1 << 30
        public var connections = 6
        public var wrongPasswords = 3
        public var login: TimeInterval = 20
        /// The camera stays connected between photos and logs in again by itself after a longer pause.
        public var idle: TimeInterval = 600
        /// How long a transfer may stand still.
        public var stall: TimeInterval = 30
        /// How often to check that this Mac still has the address.
        public var addressCheck = Duration.seconds(2)
        /// How long the receiver's own test connection may take, and how long to wait before the next one.
        public var selfCheck: TimeInterval = 3

        public init() {}
    }

    private let setup: ReceiverSetup
    private let folder: URL
    private let limits: Limits
    private let findAddress: @Sendable () throws -> LocalAddress

    private var port: Port?
    private var events: AsyncStream<Event>.Continuation?
    private var watch: Task<Void, Never>?
    private var selfCheck: Task<Void, Never>?
    private struct Session {
        /// Counts connections, so the oldest is known.
        var number: Int
        var task: Task<Void, Never>
        var isLeaving = false
    }
    private var sessions: [UUID: Session] = [:]
    private var connections = 0
    private var loggedIn: Set<UUID> = []

    public init(_ setup: ReceiverSetup, into folder: URL, limits: Limits = Limits()) {
        self.init(setup, into: folder, limits: limits) { try setup.currentAddress() }
    }

    init(_ setup: ReceiverSetup, into folder: URL, limits: Limits, findAddress: @escaping @Sendable () throws -> LocalAddress) {
        self.setup = setup
        self.folder = folder
        self.limits = limits
        self.findAddress = findAddress
    }

    public var isListening: Bool { port != nil }

    /// Starts listening. Throws when this Mac no longer has the address the camera was given.
    public func start() async throws -> AsyncStream<Event> {
        guard port == nil else { throw ReceiverError.portInUse(setup.port) }
        let address = try findAddress()
        try prepareFolder()
        let port: Port, number: UInt16
        do {
            port = try Port(on: address, port: setup.port)
            self.port = port
            number = try await port.open { [weak self] reason in
                Task { await self?.end(.network("Receiving stopped: \(reason)")) }
            } accept: { [weak self] connection in
                Task {
                    guard let self else { return connection.cancel() }
                    await self.accept(connection, on: address)
                }
            }
        } catch {
            self.port = nil
            throw Self.reason(error, port: setup.port, address: address.address)
        }
        guard self.port === port else { throw CancellationError() }
        // Unbounded on purpose: a dropped event would be a photo nobody hears about.
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        events = continuation
        continuation.yield(.listening(address: address.address, port: number))
        watch = Task { [weak self, findAddress, limits] in
            while (try? await Task.sleep(for: limits.addressCheck)) != nil {
                do { _ = try findAddress() } catch {
                    await self?.end(error as? ReceiverError ?? .noNetwork)
                    return
                }
            }
        }
        // The firewall never blocks a Mac's loopback address, so only tests listen there.
        if !address.isLoopback { selfCheck = Task { [weak self] in await self?.checkReach(address.address, number) } }
        return stream
    }

    /// The firewall accepts connections and then holds them, so nothing but silence shows that it is in the way.
    private func checkReach(_ host: String, _ port: UInt16) async {
        var isBlocked = false
        while !Task.isCancelled, loggedIn.isEmpty {
            if await Self.answers(host, port, within: limits.selfCheck) { break }
            guard !Task.isCancelled else { return }
            if !isBlocked { events?.yield(.reachable(false)) }
            isBlocked = true
            try? await Task.sleep(for: .seconds(limits.selfCheck))
        }
        if isBlocked, !Task.isCancelled { events?.yield(.reachable(true)) }
    }

    static func answers(_ host: String, _ port: UInt16, within timeout: TimeInterval) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: port) else { return false }
        let wire = Wire(NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp), label: "check")
        defer { wire.close() }
        guard let greeting = try? await wire.receive(timeout: timeout), greeting.starts(with: Data("220".utf8)) else { return false }
        try? await wire.send(Data("QUIT\r\n".utf8), timeout: timeout)
        return true
    }

    /// Stops listening and ends every connection. An unfinished file is removed. The camera sends it again later.
    public func stop() async { await end(nil) }

    private func end(_ error: ReceiverError?) async {
        guard let port else { return }
        self.port = nil
        port.close()
        watch?.cancel()
        selfCheck?.cancel()
        let running = sessions.values.map(\.task)
        running.forEach { $0.cancel() }
        for session in running { await session.value }
        events?.yield(.stopped(error))
        events?.finish()
        events = nil
    }

    private static func reason(_ error: any Error, port: UInt16, address: String) -> any Error {
        guard let error = error as? NWError else { return error }
        return switch error {
        case .posix(.EADDRINUSE): ReceiverError.portInUse(port)
        case .posix(.EADDRNOTAVAIL): ReceiverError.addressChanged(old: address, new: LocalAddress.all().first?.address)
        default: ReceiverError.network("Lutty cannot listen on this network: \(error.localizedDescription)")
        }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection, on address: LocalAddress) {
        guard port != nil, let peer = Wire.peer(of: connection), address.reaches(peer), makeRoom() else {
            return connection.cancel()
        }
        let id = UUID()
        connections += 1
        sessions[id] = Session(number: connections, task: Task { [login = setup.login, limits] in
            var session = FTPSession(id: id, control: Wire(connection, label: "control"), peer: peer, address: address,
                                     login: login, limits: limits, receiver: self)
            await session.run()
            left(id)
        })
    }

    /// Another device that only opens connections must not keep the camera out, so the oldest one without a login goes.
    private func makeRoom() -> Bool {
        let open = sessions.filter { !$0.value.isLeaving }
        guard open.count >= limits.connections else { return true }
        guard let (id, idle) = open.filter({ !loggedIn.contains($0.key) }).min(by: { $0.value.number < $1.value.number }) else { return false }
        sessions[id]?.isLeaving = true
        idle.task.cancel()
        return true
    }

    func didLogIn(_ id: UUID) {
        if loggedIn.insert(id).inserted, loggedIn.count == 1 { events?.yield(.connected(true)) }
    }

    private func left(_ id: UUID) {
        sessions[id] = nil
        if loggedIn.remove(id) != nil, loggedIn.isEmpty { events?.yield(.connected(false)) }
    }

    // MARK: Files

    private func prepareFolder() throws {
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw ReceiverError.folder("\(folder.lastPathComponent) cannot be used: \(error.localizedDescription)")
        }
        guard access(folder.path, W_OK) == 0 else { throw ReceiverError.folder("\(folder.lastPathComponent) cannot be written.") }
        // What a crash left behind. A fresh one may belong to another copy of Lutty.
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix(".") && file.pathExtension == IncomingFile.suffix {
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, modified.timeIntervalSinceNow < -3600 { try? FileManager.default.removeItem(at: file) }
        }
    }

    func begin(_ name: String, _ kind: CardFile.Kind) throws -> IncomingFile {
        let file = try IncomingFile(name, kind, in: folder, limit: limits.fileSize, freeSpace: limits.freeSpace)
        events?.yield(.receiving(name: name))
        return file
    }

    /// Gives a file its name if it is complete. One at a time, so two identical files sent at once are noticed.
    func finish(_ file: IncomingFile) throws {
        let digest = try file.close()
        guard WholeFile.isWhole(file.url, file.kind) else { throw IncomingFile.Failure.incomplete }
        for candidate in VerifiedCopy.names(for: file.name) {
            let url = folder.appending(path: candidate)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { break }
            guard info.st_mode & S_IFMT == S_IFREG, UInt64(info.st_size) == file.count, Self.digest(url) == digest else { continue }
            file.discard()
            events?.yield(.alreadyHere(url))
            return
        }
        events?.yield(.received(try VerifiedCopy.publish(file.url, as: file.name, in: folder)))
    }

    func failed(_ name: String, _ reason: String) { events?.yield(.failed(name: name, reason: reason)) }

    private static func digest(_ url: URL) -> SHA256Digest? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try? handle.read(upToCount: 4 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize()
    }
}

/// The hidden file a photo is written to until it is complete. One connection uses it at a time.
final class IncomingFile: @unchecked Sendable {
    static let suffix = "lutty-receiving"

    enum Failure: LocalizedError {
        case tooLarge, noSpace, incomplete
        case disk(String)

        /// FTP's number: a transfer that broke off, or a problem on this Mac.
        var code: Int { if case .incomplete = self { 426 } else { 452 } }

        var errorDescription: String? {
            switch self {
            case .tooLarge: "The file is larger than Lutty accepts."
            case .noSpace: "There is not enough free space."
            case .incomplete: "The camera sent only part of the file."
            case .disk(let reason): "The file could not be written: \(reason)"
            }
        }
    }

    let name: String
    let kind: CardFile.Kind
    let url: URL
    private(set) var count: UInt64 = 0
    private let handle: FileHandle
    private let limit: UInt64
    private let freeSpace: UInt64
    private var hash = SHA256()
    private var nextSpaceCheck: UInt64 = 0

    init(_ name: String, _ kind: CardFile.Kind, in folder: URL, limit: UInt64, freeSpace: UInt64) throws {
        self.name = name
        self.kind = kind
        self.limit = limit
        self.freeSpace = freeSpace
        url = folder.appending(path: ".\(UUID().uuidString).\(Self.suffix)")
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Failure.disk(String(cString: strerror(errno))) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { try checkSpace() } catch {
            discard()
            throw error
        }
    }

    func append(_ data: Data) throws {
        guard count + UInt64(data.count) <= limit else { throw Failure.tooLarge }
        if count >= nextSpaceCheck { try checkSpace() }
        do { try handle.write(contentsOf: data) } catch { throw Failure.disk(error.localizedDescription) }
        hash.update(data: data)
        count += UInt64(data.count)
    }

    private func checkSpace() throws {
        nextSpaceCheck = count + (32 << 20)
        let free = VolumeSpace.availableBytes(for: url.deletingLastPathComponent()).map { UInt64(clamping: $0) }
        guard free ?? .max > freeSpace else { throw Failure.noSpace }
    }

    func close() throws -> SHA256Digest {
        guard count > 0 else { throw Failure.incomplete }
        do {
            try handle.synchronize()
            try handle.close()
        } catch { throw Failure.disk(error.localizedDescription) }
        return hash.finalize()
    }

    func discard() {
        try? handle.close()
        unlink(url.path)
    }
}

extension RollItem {
    /// Describes a file on this Mac as the camera's own list would, with the same ID, or nil for other kinds of file.
    public init?(received url: URL) {
        guard let kind = CardFile.Kind(fileExtension: url.pathExtension),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        // "DSC00001 (2)" is Lutty's name for a second file with the camera's name DSC00001.
        let stem = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression)
        let file = VolumeRoll.File(url: url, kind: kind, size: UInt64(values.fileSize ?? 0),
                                   modified: values.contentModificationDate ?? .distantPast, isLocked: false)
        guard let item = VolumeRoll.read(.init(stem: stem, files: [file])).first?.0 else { return nil }
        self = item
    }
}
