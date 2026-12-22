import Foundation

/// Whether the camera sends new photos over the network by itself, and how that goes.
public struct CameraSending: Equatable, Sendable {
    public enum Connection: Equatable, Sendable {
        case off, connecting, connected
        /// The camera's own error number.
        case failed(Int)
        case unknown
    }

    public var isOn: Bool
    public var connection: Connection
    /// The entry the camera uses, without its password. Nil when it was never filled in.
    public var server: CameraServer?

    /// Whether it sends to the server Lutty set up.
    public var goesToLutty: Bool { isOn && server?.name == ServerList.ownName && server?.host != ServerList.nowhere }
}

/// What the camera was set to send, and where, before Lutty changed it. The numbers are the camera's own.
public struct SendingChoices: Codable, Equatable, Sendable {
    /// The selected server entry, from 1 to 9.
    public var server: Int
    var newFiles: UInt64
    var photos: UInt64
    var clips: UInt64

    /// Lutty's own: every photo, and clips with a Shot Mark.
    static func own(server: Int) -> SendingChoices { SendingChoices(server: server, newFiles: 2, photos: 1, clips: 2) }

    fileprivate var writes: [(code: UInt16, value: UInt64)] {
        [(PropertyCode.selectedServer, UInt64(server)), (PropertyCode.sentPhotos, photos), (PropertyCode.sentClips, clips),
         (PropertyCode.sendsNewFiles, newFiles)]
    }
}

/// The camera can send each photo to a server as it is taken. These changes are what the person asked for, so they
/// stay on the camera and `close()` does not undo them.
extension CameraSession {
    /// Points Lutty's entry at `host`, selects it and switches sending on. Every photo is sent, and clips with a Shot
    /// Mark. The camera connects within a few seconds, see `sending()`.
    ///
    /// Returns what was chosen before, for `stopSending`, or nil if Lutty had already changed it. If a step fails, the
    /// earlier choices are put back.
    @discardableResult
    public func startSending(to host: String, port: UInt16, login: ReceiverLogin) async throws -> SendingChoices? {
        try await exclusively {
            let servers = try await readServers()
            // Never someone else's entry: its password cannot be read, so it could not be put back.
            guard var server = servers.first(where: { $0.name == ServerList.ownName }) ?? servers.first(where: \.isEmpty) else {
                throw CameraError.unsupported("All nine server entries in the camera are in use. Clear one on the camera: "
                    + "Network, FTP Transfer, Server Setting.")
            }
            let isInUse = server.name == ServerList.ownName && server.host != ServerList.nowhere
            let before = isInUse ? nil : currentChoices
            server.point(to: host, port: port, user: login.user, password: login.password)
            do {
                // While it sends, the camera holds on to the old connection and the old login.
                if raw(PropertyCode.sending) == 2 { try await write(PropertyCode.sending, 1, remember: false) }
                try await store(server)
                for (code, value) in SendingChoices.own(server: Int(server.id)).writes { try await write(code, value, remember: false) }
                try await write(PropertyCode.sending, 2, remember: false)
            } catch {
                // In a task of its own, so it also runs after Ctrl-C.
                if let before { await Task { try? await undoSending(before) }.value }
                throw error
            }
            return before
        }
    }

    /// Switches sending off, which also makes the card readable by USB again, takes the login off the camera and puts
    /// back what `startSending` returned.
    public func stopSending(restoring before: SendingChoices? = nil) async throws {
        try await exclusively { try await undoSending(before) }
    }

    private var currentChoices: SendingChoices {
        SendingChoices(server: Int(raw(PropertyCode.selectedServer) ?? 1), newFiles: raw(PropertyCode.sendsNewFiles) ?? 1,
                       photos: raw(PropertyCode.sentPhotos) ?? 1, clips: raw(PropertyCode.sentClips) ?? 1)
    }

    private func undoSending(_ before: SendingChoices?) async throws {
        if raw(PropertyCode.sending) == 2 { try await write(PropertyCode.sending, 1, remember: false) }
        guard var server = try await readServers().first(where: { $0.name == ServerList.ownName }) else { return }
        if server.host != ServerList.nowhere || server.hasPassword {
            server.point(to: ServerList.nowhere, port: server.port, user: server.user, password: Secret(""))
            try await store(server)
        }
        // Only what is still as Lutty left it. Anything else the person has changed on the camera since.
        let own = SendingChoices.own(server: Int(server.id))
        var wanted = own
        wanted.newFiles = 1
        for (mine, earlier) in zip(own.writes, (before ?? wanted).writes) where raw(mine.code) == mine.value {
            try await write(earlier.code, earlier.value, remember: false)
        }
    }

    public func sending() async throws -> CameraSending {
        try await exclusively {
            let servers = try await readServers()
            try await refresh(full: true)
            let isOn = raw(PropertyCode.sending) == 2, status = properties[PropertyCode.serverConnection]
            // While sending is off, the camera still reports the last failure and marks it as not available.
            let connection: CameraSending.Connection = if !isOn { .off } else if status?.availability == .unavailable { .connecting } else {
                switch status?.current.raw {
                case 1: .connecting
                case 2, 3: .connected
                case 4: .failed(Int(raw(PropertyCode.serverError) ?? 0))
                default: .unknown
                }
            }
            let selected = raw(PropertyCode.selectedServer) ?? 1
            return CameraSending(isOn: isOn, connection: connection, server: servers.first { UInt64($0.id) == selected && !$0.isEmpty })
        }
    }

    // MARK: Both ends

    /// Makes a new login, gives it to the camera and remembers it for `PhotoReceiver`. A receiver that is running
    /// keeps the old login, so start a new one afterwards.
    public func setUpReceiver(at address: LocalAddress, port: UInt16 = ReceiverSetup.defaultPort,
                              store: ReceiverSetupStore = .standard) async throws -> ReceiverSetup {
        var setup = ReceiverSetup(at: address, port: port)
        let before = try await startSending(to: setup.address, port: port, login: setup.login)
        // The second time the camera only shows Lutty's own choices, so the first ones are kept.
        setup.before = before ?? store.load()?.before
        do { try store.save(setup) } catch {
            if let before { try? await stopSending(restoring: before) }
            throw error
        }
        return setup
    }

    /// Undoes `setUpReceiver` on the camera and on this Mac.
    public func removeReceiver(store: ReceiverSetupStore = .standard) async throws {
        try await stopSending(restoring: store.load()?.before)
        try store.remove()
    }

    // MARK: The list

    /// While pictures wait to be fetched, the camera refuses to show the list, and accepts a new entry without storing
    /// it. A shot can come at any moment, so both are tried again.
    private func readServers() async throws -> [CameraServer] {
        guard device?.operations.contains(PTPOperation.setServer.rawValue) == true else {
            throw CameraError.unsupported("This camera cannot be set up for sending by USB.")
        }
        guard capture == nil else { throw CameraError.unsupported("Lutty is taking photos with the camera. Finish that first.") }
        let deadline = clock.now.advanced(by: timing.cardPause)
        while true {
            try await refresh()
            try await discardPendingImages()
            if raw(PropertyCode.pendingImages) ?? 0 == 0 {
                let reply = try await send(.servers)
                if reply.isOK {
                    do { return try ServerList.decode(reply.data) } catch { throw CameraError.badReply("Its server list is damaged.") }
                }
                guard PTPResponse.notNow.contains(reply.code) else { throw CameraError.refused("its server list", reply.code) }
            }
            guard clock.now < deadline else {
                throw CameraError.unavailable("its server list", "Wait until it has finished saving, close its menus and try again.")
            }
            try await Task.sleep(for: timing.retry)
        }
    }

    /// Writes one entry and reads the list back, because the camera's OK proves nothing.
    private func store(_ server: CameraServer) async throws {
        let deadline = clock.now.advanced(by: timing.settle)
        var stored: CameraServer?
        repeat {
            try await require(.setServer, data: ServerList.encode([server]), step: "the server entry")
            stored = try await readServers().first { $0.id == server.id }
            if let stored, server.leadsTo(stored) { return }
            try await Task.sleep(for: timing.retry)
        } while clock.now < deadline
        throw CameraError.ignored(setting: "Server entry \(server.id)", wanted: "\(server.host):\(server.port)",
                                  actual: stored.map { $0.isEmpty ? "empty" : "\($0.host):\($0.port)" } ?? "unknown")
    }
}
