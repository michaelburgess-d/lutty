#if os(macOS)
import Darwin
import Foundation
import LuttyFoundation
import Network

/// An immutable snapshot of a Lutty site. Requests never resolve filesystem paths.
public final class SitePreview: Sendable {
    public let url: URL
    private let listener: NWListener

    private let lifetime: AsyncStream<Void>

    public func waitUntilStopped() async {
        for await _ in lifetime {}
    }

    private init(listener: NWListener, url: URL, lifetime: AsyncStream<Void>) {
        self.lifetime = lifetime
        self.listener = listener
        self.url = url
    }

    public func stop() { listener.cancel() }
    deinit { stop() }

    public static func start(_ source: URL, port: UInt16 = 0) async throws -> SitePreview {
        let pages = try readSite(source)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "lutty.site.preview", qos: .userInitiated)
        let prefix = "/\(UUID().uuidString)/"
        let (events, signal) = AsyncThrowingStream<UInt16, Error>.makeStream()
        let (lifetime, stopped) = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                if let port = listener?.port { signal.yield(port.rawValue) }
                signal.finish()
            case .failed(let error), .waiting(let error):
                stopped.finish()
                signal.finish(throwing: error)
                listener?.cancel()
            case .cancelled:
                stopped.finish()
                signal.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak listener] connection in
            guard let port = listener?.port else { return connection.cancel() }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 30) { [weak connection] in connection?.cancel() }
            receive(connection, pages: pages, host: "127.0.0.1:\(port.rawValue)", prefix: prefix)
        }
        listener.start(queue: queue)
        do {
            for try await actual in events {
                try Task.checkCancellation()
                let url = URL(string: "http://127.0.0.1:\(actual)\(prefix)")!
                return SitePreview(listener: listener, url: url, lifetime: lifetime)
            }
            throw CancellationError()
        } catch {
            listener.cancel()
            throw error
        }
    }

    private static let types = ["html": "text/html; charset=utf-8", "js": "text/javascript",
                                "glb": "model/gltf-binary", "json": "application/json"]

    private static func readSite(_ source: URL) throws -> [String: Data] {
        let invalid = LuttyError.message("Choose an exported website folder with index.html or a portable HTML file.")
        guard source.isFileURL else { throw invalid }
        let directory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        guard directory || source.pathExtension.lowercased() == "html" else { throw invalid }
        let root = directory ? source : source.deletingLastPathComponent()
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw invalid }
        defer { close(folder) }
        var names = directory ? ["index.html", "three.js", "model.glb", "physics.js", "viewer.js",
                                 "scene.json", "scene.glb", "room.glb", "collision.glb", "hotspots.json"]
                              : [source.lastPathComponent]
        if directory && faccessat(folder, "gallery.json", F_OK, 0) == 0 {
            names += ["gallery.js", "gallery.json"]
            names += (1...100).map { "model-\($0).glb" }
        }
        var pages = [String: Data]()
        for name in names {
            try Task.checkCancellation()
            let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { continue }
            guard fd >= 0 else { throw invalid }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalid }
            pages[directory ? name : "index.html"] = try handle.readToEnd()
        }
        guard pages["index.html"]?.isEmpty == false else { throw invalid }
        return pages
    }

    private static func receive(_ connection: NWConnection, pages: [String: Data], host: String,
                                prefix: String, previous: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, complete, error in
            guard let data, error == nil else { return connection.cancel() }
            let request = previous + data
            guard request.count <= 16384 else { return connection.cancel() }
            guard let end = request.range(of: Data("\r\n\r\n".utf8)) else {
                if complete { return connection.cancel() }
                return receive(connection, pages: pages, host: host, prefix: prefix, previous: request)
            }
            let lines = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let words = lines[0].split(separator: " ")
            let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
            let allowed = words.count == 3 && ["GET", "HEAD"].contains(words[0]) &&
                hosts.count == 1 && hosts.first?.dropFirst(5).trimmingCharacters(in: .whitespaces) == host &&
                words[1].hasPrefix(prefix)
            let name = allowed ? String(words[1].dropFirst(prefix.count)) : ""
            let key = name.isEmpty ? "index.html" : name
            let body = allowed ? pages[key] : nil
            let type = types[String(key.split(separator: ".").last ?? "")] ?? "application/octet-stream"
            let status = body == nil ? "404 Not Found" : "200 OK"
            let headers = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body?.count ?? 0)\r\n" +
                "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n" +
                "Cross-Origin-Resource-Policy: same-origin\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(headers.utf8), completion: .idempotent)
            connection.send(content: words.first == "HEAD" ? Data() : body ?? Data(),
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
#endif
