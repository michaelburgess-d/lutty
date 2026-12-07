import Darwin
import Foundation
import Security
import LuttyCore
import LuttyFoundation

public struct GenerationHTTPResponse: Sendable {
    public let status: Int
    public let retryAfter: Double?
    public let body: Data

    public init(status: Int, retryAfter: Double? = nil, body: Data = Data()) {
        self.status = status
        self.retryAfter = retryAfter
        self.body = body
    }
}

public protocol GenerationTransport: Sendable {
    func send(_ request: URLRequest, maximumBytes: Int, allowRedirects: Bool) async throws -> GenerationHTTPResponse
    func download(_ request: URLRequest, to destination: URL, maximumBytes: Int,
                  allowRedirects: Bool) async throws -> GenerationHTTPResponse
}

public extension GenerationTransport {
    func download(_ request: URLRequest, to destination: URL, maximumBytes: Int,
                  allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        let response = try await send(request, maximumBytes: maximumBytes, allowRedirects: allowRedirects)
        if (200 ..< 300).contains(response.status) {
            guard response.body.count <= maximumBytes else { throw GenerationError.invalidMedia }
            try response.body.write(to: destination, options: .withoutOverwriting)
        }
        return response
    }
}

public struct OpenRouterTransport: GenerationTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 360
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest, maximumBytes: Int,
                     allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        try await transfer(request, maximumBytes: maximumBytes, allowRedirects: allowRedirects) { file in
            try Data(contentsOf: file)
        }
    }

    public func download(_ request: URLRequest, to destination: URL, maximumBytes: Int,
                         allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        try await transfer(request, maximumBytes: maximumBytes, allowRedirects: allowRedirects) { file in
            try Self.publishDownloadedFile(file, to: destination)
            return Data()
        }
    }

    static func publishDownloadedFile(_ file: URL, to destination: URL) throws {
        let renamed = file.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { targetPath in
                renamex_np(sourcePath, targetPath, UInt32(RENAME_EXCL))
            }
        }
        if renamed == 0 { return }
        let initialError = errno
        guard initialError == EXDEV else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(initialError),
                          userInfo: [NSFilePathErrorKey: destination.path])
        }

        // Cross-volume transfer: verify destination is absent, stage beside it with O_EXCL, then publish atomically.
        var existing = stat()
        if destination.withUnsafeFileSystemRepresentation({ lstat($0, &existing) }) == 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST),
                          userInfo: [NSFilePathErrorKey: destination.path])
        } else if errno != ENOENT {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSFilePathErrorKey: destination.path])
        }

        let sourceFD = file.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard sourceFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: file.path])
        }
        defer { close(sourceFD) }
        var sourceInfo = stat()
        guard fstat(sourceFD, &sourceInfo) == 0, (sourceInfo.st_mode & S_IFMT) == S_IFREG else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM), userInfo: [NSFilePathErrorKey: file.path])
        }

        let staging = destination.deletingLastPathComponent()
            .appending(path: ".lutty-download-\(UUID().uuidString)")
        let targetFD = staging.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard targetFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: staging.path])
        }
        var targetClosed = false
        defer {
            if !targetClosed { close(targetFD) }
            try? FileManager.default.removeItem(at: staging)
        }

        var buffer = [UInt8](repeating: 0, count: 65_536)
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while true {
                let count = Darwin.read(sourceFD, base, raw.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                                  userInfo: [NSFilePathErrorKey: file.path])
                }
                if count == 0 { break }
                var offset = 0
                while offset < count {
                    let written = Darwin.write(targetFD, base.advanced(by: offset), count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                                      userInfo: [NSFilePathErrorKey: staging.path])
                    }
                    offset += written
                }
            }
        }
        if close(targetFD) != 0 {
            targetClosed = true
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: staging.path])
        }
        targetClosed = true

        let published = staging.withUnsafeFileSystemRepresentation { stagedPath in
            destination.withUnsafeFileSystemRepresentation { targetPath in
                renamex_np(stagedPath, targetPath, UInt32(RENAME_EXCL))
            }
        }
        if published != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    private func transfer(_ request: URLRequest, maximumBytes: Int, allowRedirects: Bool,
                          consume: (URL) throws -> Data) async throws -> GenerationHTTPResponse {
        if allowRedirects {
            guard let url = request.url, await GenerationURL.resolvesPublicly(url) else {
                throw GenerationError.connection
            }
            try Task.checkCancellation()
        }
        let policy = TransferPolicy(maximumBytes: maximumBytes, allowRedirects: allowRedirects)
        let file: URL
        let response: URLResponse
        do { (file, response) = try await session.download(for: request, delegate: policy) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if policy.exceededLimit { throw GenerationError.invalidMedia }
            throw GenerationError.connection
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw GenerationError.invalidResponse }
        let header = http.value(forHTTPHeaderField: "Retry-After")
        let retry = header.flatMap(Double.init) ?? header.flatMap(Self.retryDelay)
        guard (200 ..< 300).contains(http.statusCode) else {
            return .init(status: http.statusCode, retryAfter: retry)
        }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= maximumBytes else { throw GenerationError.invalidMedia }
        return try .init(status: http.statusCode, retryAfter: retry, body: consume(file))
    }

    private static func retryDelay(_ value: String) -> Double? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSinceNow) }
    }

    private final class TransferPolicy: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let maximumBytes: Int
        let allowRedirects: Bool
        private let lock = NSLock()
        private var exceeded = false
        var exceededLimit: Bool { lock.withLock { exceeded } }

        init(maximumBytes: Int, allowRedirects: Bool) {
            self.maximumBytes = maximumBytes
            self.allowRedirects = allowRedirects
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if max(totalBytesWritten, totalBytesExpectedToWrite) > maximumBytes {
                lock.withLock { exceeded = true }
                downloadTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard allowRedirects, let url = request.url, await GenerationURL.resolvesPublicly(url) else { return nil }
            return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        }
    }
}

enum GenerationURL {
    static let hosts: Set<String> = ["openrouter.ai", "eu.openrouter.ai", "us.openrouter.ai"]

    static func isPublicHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              !host.hasSuffix("."), host.contains("."), host.split(separator: ".").last?.contains(where: \.isLetter) == true,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { return false }
        let denied = [".local", ".internal", ".localhost", ".arpa", ".test"]
        return !denied.contains { host.hasSuffix($0) }
    }

    static func resolvesPublicly(_ url: URL) async -> Bool {
        guard isPublicHTTPS(url), let host = url.host else { return false }
        return await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var addresses: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &addresses) == 0, let addresses else { return false }
            defer { freeaddrinfo(addresses) }
            var item: UnsafeMutablePointer<addrinfo>? = addresses
            while let current = item {
                let record = current.pointee
                guard let address = record.ai_addr else { return false }
                let permitted: Bool
                switch record.ai_family {
                case AF_INET where Int(record.ai_addrlen) >= MemoryLayout<sockaddr_in>.size:
                    let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    permitted = withUnsafeBytes(of: value) { isPublicIPv4($0[0], $0[1], $0[2]) }
                case AF_INET6 where Int(record.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size:
                    let value = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    permitted = withUnsafeBytes(of: value) {
                        isPublicIPv6($0[0], $0[1], $0[2], $0[3], $0[4], $0[5])
                    }
                default: permitted = false
                }
                guard permitted else { return false }
                item = record.ai_next
            }
            return true
        }.value
    }

    static func isPublicIPv4(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> Bool {
        // Reject special-purpose ranges rather than allowing the anycast exceptions within them.
        // https://www.iana.org/assignments/iana-ipv4-special-registry
        switch (a, b, c) {
        case (0, _, _), (10, _, _), (100, 64...127, _), (127, _, _), (169, 254, _), (172, 16...31, _),
             (192, 0, 0), (192, 0, 2), (192, 88, 99), (192, 168, _), (198, 18...19, _),
             (198, 51, 100), (203, 0, 113), (224...255, _, _): false
        default: true
        }
    }

    static func isPublicIPv6(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8,
                             _ e: UInt8 = 0, _ f: UInt8 = 0) -> Bool {
        // Reject special-purpose ranges in 2000::/3 rather than allowing anycast exceptions.
        // https://www.iana.org/assignments/iana-ipv6-special-registry
        guard (0x20...0x3f).contains(a) else { return false }
        return switch (a, b, c, d, e, f) {
        case (0x20, 1, 0...1, _, _, _),          // 2001::/23 (IETF Protocol Assignments)
             (0x20, 1, 0x0d, 0xb8, _, _),        // 2001:db8::/32 (Documentation)
             (0x20, 2, _, _, _, _),              // 2002::/16 (6to4)
             (0x26, 0x20, 0x00, 0x4f, 0x80, 0),  // 2620:4f:8000::/48 (Direct Delegation AS112)
             (0x3f, 0xff, 0...15, _, _, _):      // 3fff::/20 (Documentation)
            false
        default: true
        }
    }

    static func isAPI(_ url: URL, origin: URL) -> Bool {
        isPublicHTTPS(url) && url.host == origin.host && url.path.hasPrefix("/api/v1/")
    }

    static func isJob(_ url: URL, origin: URL, id: String, content: Bool = false) -> Bool {
        guard isAPI(url, origin: origin), url.fragment == nil else { return false }
        let path = "/api/v1/videos/\(id)" + (content ? "/content" : "")
        guard url.path == path else { return false }
        return content ? url.query?.range(of: #"^index=[0-9]+$"#, options: .regularExpression) != nil : url.query == nil
    }
}

public enum GenerationCredential {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.michaelburgess-d.lutty.generation.openrouter",
         kSecAttrAccount as String: "api-key"]
    }

    public static func load() throws -> String? {
        var options = query
        options[kSecMatchLimit as String] = kSecMatchLimitOne
        options[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(options as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw GenerationError.keychain(status)
        }
        return key
    }

    public static func save(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 1024, value.utf8.allSatisfy({ (33 ... 126).contains($0) }) else {
            throw GenerationError.invalidRequest("Enter a valid OpenRouter API key.")
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw GenerationError.keychain(status) }
        var new = query
        new[kSecValueData as String] = data
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else { throw GenerationError.keychain(added) }
    }

    public static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GenerationError.keychain(status) }
    }
}
