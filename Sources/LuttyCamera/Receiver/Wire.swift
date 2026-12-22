import Foundation
import Network
import os

/// One TCP connection with waits that always end: on data, on a time limit, or when the task is cancelled.
final class Wire: Sendable {
    enum Failure: Error { case timedOut, closed }

    /// Why nothing more will come. Network.framework reports a connection that this side cancelled exactly like one
    /// that the other side finished, so this side must remember. Otherwise half a photo would count as a whole one.
    private enum End { case finished, broken, closedHere, timedOut }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let timer: any DispatchSourceTimer
    private let end = OSAllocatedUnfairLock<End?>(initialState: nil)

    init(_ connection: NWConnection, label: String) {
        self.connection = connection
        queue = DispatchQueue(label: "lutty.receiver.\(label)")
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [connection, end] in Self.close(connection, end, .timedOut) }
        timer.schedule(deadline: .distantFuture)
        timer.activate()
        connection.start(queue: queue)
    }

    deinit { timer.cancel() }

    /// The other side's address, or nil if it is not IPv4.
    static func peer(of connection: NWConnection) -> String? {
        guard case .hostPort(.ipv4(let host), _) = connection.endpoint else { return nil }
        return host.rawValue.map { String($0) }.joined(separator: ".")
    }

    /// Ends the connection. What was already sent still arrives.
    func close() { Self.close(connection, end, .closedHere) }

    private static func close(_ connection: NWConnection, _ end: OSAllocatedUnfairLock<End?>, _ reason: End) {
        end.withLock { $0 = $0 ?? reason }
        connection.cancel()
    }

    func send(_ data: Data, timeout: TimeInterval = 20) async throws {
        try await limited(timeout) { [connection] (result: @escaping @Sendable (Result<Void, any Error>) -> Void) in
            connection.send(content: data, completion: .contentProcessed { error in
                result(error.map { .failure($0) } ?? .success(()))
            })
        }
    }

    /// The next bytes, or nil when the other side has properly finished. Without a timeout it waits for ever.
    func receive(timeout: TimeInterval?, limit: Int = 1 << 20) async throws -> Data? {
        let known = end.withLock { $0 }
        if let known {
            guard known == .finished else { throw Failure.closed }
            return nil
        }
        return try await limited(timeout) { [connection, end] (result: @escaping @Sendable (Result<Data?, any Error>) -> Void) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, isComplete, error in
                let reason = end.withLock { end -> End? in
                    if error != nil || isComplete { end = end ?? (error == nil ? .finished : .broken) }
                    return end
                }
                switch reason {
                case nil: result(.success(data ?? Data()))
                case .finished: result(.success(data?.isEmpty == false ? data : nil))
                case .timedOut: result(.failure(Failure.timedOut))
                case .broken, .closedHere: result(.failure(error ?? Failure.closed))
                }
            }
        }
    }

    /// Ending the connection is what ends a wait: Network.framework then answers with an error. One wait with a
    /// timeout runs at a time.
    private func limited<T: Sendable>(_ timeout: TimeInterval?,
                                      _ start: @escaping @Sendable (@escaping @Sendable (Result<T, any Error>) -> Void) -> Void) async throws -> T {
        try Task.checkCancellation()
        if let timeout { timer.schedule(deadline: .now() + timeout) }
        defer { if timeout != nil { timer.schedule(deadline: .distantFuture) } }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in start { continuation.resume(with: $0) } }
            } onCancel: { close() }
        } catch {
            if end.withLock({ $0 }) == .timedOut { throw Failure.timedOut }
            throw error
        }
    }
}

/// A listening port on one address of this Mac.
final class Port: Sendable {
    private struct State {
        var ready: CheckedContinuation<UInt16, any Error>?
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "lutty.receiver.port")
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Port 0 lets macOS choose a free one.
    init(on address: LocalAddress, port: UInt16) throws {
        guard let host = IPv4Address(address.address), let port = NWEndpoint.Port(rawValue: port) else { throw ReceiverError.noNetwork }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        let parameters = NWParameters(tls: nil, tcp: tcp)
        // This address only. A port open on all of them would also face networks the person did not choose.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(host), port: port)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
    }

    /// Starts listening and returns the port. `lost` is called if macOS ends it later.
    func open(lost: @escaping @Sendable (String) -> Void = { _ in },
              accept: @escaping @Sendable (NWConnection) -> Void) async throws -> UInt16 {
        listener.newConnectionHandler = accept
        listener.stateUpdateHandler = { [state, weak listener] new in
            switch new {
            case .ready: state.withLock { Self.take(&$0) }?.resume(returning: listener?.port?.rawValue ?? 0)
            case .failed(let error), .waiting(let error):
                listener?.cancel()
                if let ready = state.withLock({ Self.take(&$0) }) { ready.resume(throwing: error) } else { lost(error.localizedDescription) }
            case .cancelled: state.withLock { Self.take(&$0) }?.resume(throwing: CancellationError())
            default: break
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.ready = continuation }
                listener.start(queue: queue)
            }
        } onCancel: { listener.cancel() }
    }

    private static func take(_ state: inout State) -> CheckedContinuation<UInt16, any Error>? {
        defer { state.ready = nil }
        return state.ready
    }

    func close() { listener.cancel() }
}

/// The second connection FTP uses for each file. It takes exactly one connection, from the camera itself.
final class DataPort: Sendable {
    private struct State {
        var wire: Wire?
        var waiting: CheckedContinuation<Wire, any Error>?
        var isOver = false
    }

    private let port: Port
    private let state = OSAllocatedUnfairLock(initialState: State())
    private(set) nonisolated(unsafe) var number: UInt16 = 0

    init(on address: LocalAddress, for peer: String) async throws {
        port = try Port(on: address, port: 0)
        number = try await port.open { [state, weak port] connection in
            guard Wire.peer(of: connection) == peer else { return connection.cancel() }
            let wire = Wire(connection, label: "data")
            let (isWanted, waiting) = state.withLock { state -> (Bool, CheckedContinuation<Wire, any Error>?) in
                guard !state.isOver, state.wire == nil else { return (false, nil) }
                state.wire = wire
                defer { state.waiting = nil }
                return (true, state.waiting)
            }
            guard isWanted else { return wire.close() }
            port?.close()
            waiting?.resume(returning: wire)
        }
    }

    /// The camera may connect before or after it names the file.
    func wire(timeout: TimeInterval) async throws -> Wire {
        let timer = Task { [self] in
            try await Task.sleep(for: .seconds(timeout))
            close()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer = state.withLock { state -> Result<Wire, any Error>? in
                    if let wire = state.wire { return .success(wire) }
                    if state.isOver { return .failure(Wire.Failure.closed) }
                    state.waiting = continuation
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: { close() }
    }

    func close() {
        port.close()
        let (wire, waiting) = state.withLock { state in
            state.isOver = true
            defer { state.waiting = nil }
            return (state.wire, state.waiting)
        }
        wire?.close()
        waiting?.resume(throwing: Wire.Failure.closed)
    }
}
