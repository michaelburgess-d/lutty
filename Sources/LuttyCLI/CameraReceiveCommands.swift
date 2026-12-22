import Foundation
import LuttyCamera

/// `camera receive`: the camera sends its photos to this Mac over the local network.
extension CameraCommands {
    static let receiveCommands: [Command] = [
        .init("camera receive DIR --seconds S", 1...1, values: ["seconds"]),
        .init("camera receive setup [--interface NAME] [--port N]", values: common + ["interface", "port"], nameWords: 3),
        .init("camera receive off", values: common, nameWords: 3),
        .init("camera receive status", values: common, nameWords: 3),
    ]

    static func receive(_ c: Invocation) async throws -> Any {
        guard let raw = c["seconds"] else { throw CLIError.usage("--seconds S is required.") }
        let length = try c.number(raw, in: 0.5...86_400, label: "seconds"), folder = url(c.arguments[0])
        guard let setup = ReceiverSetupStore.standard.load() else { throw receiverFailure(.notSetUp) }
        let receiver = PhotoReceiver(setup, into: folder), stop = StopRequest()
        let events: AsyncStream<PhotoReceiver.Event>
        do { events = try await receiver.start() } catch {
            throw (error as? ReceiverError).map(receiverFailure) ?? failure(error)
        }
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { stop.request() }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        let start = ContinuousClock.now
        let timer = Task {
            try await stop.sleep(.seconds(length))
            await receiver.stop()
        }
        var files: [[String: Any]] = [], repeated: [String] = [], failures: [String] = []
        var connected = false, isBlocked = false, problem: ReceiverError?
        for await event in events {
            switch event {
            case .listening, .receiving: break
            case .reachable(let isReachable): isBlocked = !isReachable
            case .connected(let isConnected): connected = connected || isConnected
            case .received(let file):
                let item = RollItem(received: file)
                var row: [String: Any] = ["file": file.path, "name": item?.name ?? file.lastPathComponent,
                                          "bytes": item?.bytes ?? 0, "arrivedSeconds": round(seconds(.now - start), 2)]
                row["taken"] = item?.taken.description
                files.append(row)
            case .alreadyHere(let file): repeated.append(file.path)
            case .failed(let name, let reason): failures.append("\(name): \(reason)")
            case .stopped(let error): problem = error
            }
        }
        timer.cancel()
        if isBlocked, !connected { problem = problem ?? .blocked }
        // Photos that arrived are safe, so losing the network later is reported beside them.
        if let problem, files.isEmpty { throw receiverFailure(problem) }
        var result: [String: Any] = ["files": files, "count": files.count, "address": setup.address, "port": Int(setup.port),
                                     "cameraConnected": connected, "stoppedEarly": stop.isRequested || (problem != nil && problem != .blocked)]
        if !repeated.isEmpty { result["alreadyThere"] = repeated }
        if !failures.isEmpty { result["failures"] = failures }
        if let problem { result["problem"] = problem.localizedDescription }
        return result
    }

    static func setUpReceiving(_ c: Invocation) async throws -> Any {
        let port = UInt16(try c.integer(c["port"] ?? String(ReceiverSetup.defaultPort), in: 1024...65_535, label: "port"))
        let address: LocalAddress
        if let name = c["interface"] {
            guard let named = LocalAddress.named(name) else {
                let known = LocalAddress.all().map { "\($0.interface) (\($0.address))" }.joined(separator: ", ")
                throw CLIError.usage("\(name) has no local network address. " + (known.isEmpty ? "None has one now." : "Use one of: \(known)."))
            }
            address = named
        } else {
            guard let first = LocalAddress.all().first else { throw receiverFailure(.noNetwork) }
            address = first
        }
        return try await withCamera(c) { session, _ in
            let setup = try await session.setUpReceiver(at: address, port: port)
            var result: [String: Any] = ["address": setup.address, "port": Int(setup.port), "interface": setup.interface,
                                         "sending": true, "kept": true,
                                         "next": "Join the camera and this Mac to the same Wi-Fi or hotspot, then run camera receive DIR."]
            result["previousServer"] = setup.before?.server
            return Report(result)
        }
    }

    static func stopReceiving(_ c: Invocation) async throws -> Any {
        try await withCamera(c) { session, _ in
            try await session.removeReceiver()
            return Report(["sending": false, "kept": true])
        }
    }

    static func receiveStatus(_ c: Invocation) async throws -> Any {
        var result: [String: Any] = ["setUp": false]
        if let setup = ReceiverSetupStore.standard.load() {
            result = ["setUp": true, "address": setup.address, "port": Int(setup.port), "addressIsCurrent": true]
            do { _ = try setup.currentAddress() } catch {
                result["addressIsCurrent"] = false
                result["next"] = error.localizedDescription
            }
        }
        // Without a cable this Mac's own part is still worth knowing.
        let found = await CameraHardware.current.watcher.found(within: .seconds(min(3, try timeout(c))), grace: .milliseconds(200))
        guard found.contains(where: { $0.link == .remote }) else {
            result["camera"] = "not connected by USB"
            return result
        }
        let camera = try await withCamera(c) { session, _ in
            let sending = try await session.sending()
            var row: [String: Any] = ["sending": sending.isOn, "goesToLutty": sending.goesToLutty]
            switch sending.connection {
            case .off: row["connection"] = "off"
            case .connecting: row["connection"] = "connecting"
            case .connected: row["connection"] = "connected"
            case .failed(let code):
                row["connection"] = "failed"
                row["cameraError"] = code
            case .unknown: row["connection"] = "unknown"
            }
            return Report(row)
        }
        result["camera"] = camera
        return result
    }

    private static func receiverFailure(_ error: ReceiverError) -> CLIError {
        let code = switch error {
        case .notSetUp: "E_NOT_SET_UP"
        case .noNetwork, .addressChanged, .network, .blocked: "E_NETWORK"
        case .portInUse: "E_PORT"
        case .folder: "E_IO"
        }
        return .failed(code, error.localizedDescription + (error == .notSetUp ? " Run camera receive setup." : ""))
    }
}
