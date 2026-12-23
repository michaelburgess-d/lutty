import CryptoKit
import Foundation
import os
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelStoreTests {
    // MARK: - Test helpers

    /// Serves the fixture's files, continuing from what the partial file already holds.
    private final class StubTransport: ModelDownloadTransport {
        /// Ends a download once the partial file has this many bytes.
        struct Stop: Sendable {
            let bytes: Int
            let error: any Error
        }

        private let payloads: [String: Data]
        private let alter: @Sendable (Data) -> Data
        private let state: OSAllocatedUnfairLock<(offsets: [Int], stops: [Stop])>

        /// Where each download began.
        var offsets: [Int] { state.withLock { $0.offsets } }

        init(_ fixture: TestFixture, stops: [Stop] = [], alter: @escaping @Sendable (Data) -> Data = { $0 }) {
            payloads = fixture.payloads
            self.alter = alter
            state = OSAllocatedUnfairLock(initialState: ([], stops))
        }

        func download(
            url: URL,
            to partialURL: URL,
            expectedBytes: Int64,
            onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
        ) async throws {
            let existing = (try? Data(contentsOf: partialURL)) ?? Data()
            let stop: Stop? = state.withLock { state in
                state.offsets.append(existing.count)
                return state.stops.isEmpty ? nil : state.stops.removeFirst()
            }
            guard let payload = payloads[url.absoluteString] else {
                throw ModelStoreError.downloadFailed(modelID: "", reason: "Unexpected URL \(url.absoluteString)")
            }
            let data = existing + alter(payload).prefix(stop?.bytes ?? .max).dropFirst(existing.count)
            try data.write(to: partialURL)
            onProgress(ModelDownloadProgress(bytesReceived: Int64(data.count), totalBytesExpected: expectedBytes))
            if let stop { throw stop.error }
        }
    }

    private struct TestFixture {
        let root: URL
        let descriptor: ModelDescriptor
        let payloads: [String: Data]

        static func make(
            relativePathOverride: String? = nil,
            urlOverride: String? = nil
        ) throws -> TestFixture {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-model-store-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

            let manifestBytes = Data(#"{"fileFormatVersion":"1.0.0"}"#.utf8)
            let weightsBytes = Data((0..<4096).map { UInt8($0 & 0xFF) })

            let rev = String(repeating: "a", count: 40)
            let base = "https://huggingface.co/apple/coreml-tiny/resolve/\(rev)/Tiny.mlpackage"
            let manifestURL = urlOverride ?? "\(base)/Manifest.json"
            let weightsURL = "\(base)/Data/com.apple.CoreML/weights/weight.bin"

            let manifestDigest = sha256Hex(manifestBytes)
            let weightsDigest = sha256Hex(weightsBytes)

            let package = ModelDescriptor.DownloadPackage(
                version: "1.0-test",
                components: [
                    .init(
                        name: "TinyNet",
                        packageName: "Tiny.mlpackage",
                        files: [
                            .init(
                                relativePath: relativePathOverride ?? "Manifest.json",
                                url: manifestURL,
                                byteCount: Int64(manifestBytes.count),
                                sha256: manifestDigest
                            ),
                            .init(
                                relativePath: "Data/com.apple.CoreML/weights/weight.bin",
                                url: weightsURL,
                                byteCount: Int64(weightsBytes.count),
                                sha256: weightsDigest
                            ),
                        ]
                    ),
                ],
                license: .init(
                    spdx: "Apache-2.0",
                    upstreamURL: "https://github.com/DepthAnything/Depth-Anything-V2",
                    noticeFile: "NOTICE.txt",
                    copyright: "Test authors",
                    noticeID: "depth-anything-v2-small"
                ),
                minMacOS: "14.0",
                requiresAppleSilicon: false,
                weightClass: .light
            )

            let descriptor = ModelDescriptor(
                id: "tiny-model",
                displayName: "Tiny Test Model",
                features: ["test-feature"],
                delivery: .download(package)
            )
            return TestFixture(
                root: root,
                descriptor: descriptor,
                payloads: [manifestURL: manifestBytes, weightsURL: weightsBytes]
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }

        /// The partial file of one of the model's files.
        func partial(_ index: Int) -> URL {
            root.appending(path: ".downloads/tiny-model-1.0-test-TinyNet-\(index).partial")
        }

        static func sha256Hex(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        static func stubCompiler(_ packageURL: URL) async throws -> URL {
            let compiled = FileManager.default.temporaryDirectory
                .appendingPathComponent("compiled-\(UUID().uuidString).mlmodelc", isDirectory: true)
            try FileManager.default.copyItem(at: packageURL, to: compiled)
            return compiled
        }
    }

    private func makeStore(
        fixture: TestFixture,
        transport: any ModelDownloadTransport,
        compiler: @escaping @Sendable (URL) async throws -> URL = TestFixture.stubCompiler,
        offline: Bool = false,
        bundledModelsDirectories: [URL] = [],
        activeLeaseChecker: @escaping @Sendable (String, String?, String?) -> Bool = { _, _, _ in false }
    ) -> ModelStore {
        ModelStore(
            rootDirectory: fixture.root,
            bundledModelsDirectories: bundledModelsDirectories,
            manifest: [fixture.descriptor],
            transport: transport,
            compiler: compiler,
            freeDiskSpace: { _ in 4 << 30 },
            isOffline: { offline },
            isAppleSilicon: { true },
            activeLeaseChecker: activeLeaseChecker
        )
    }

    private func stageSyntheticBundledModel(
        for fixture: TestFixture,
        in bundledRoot: URL
    ) throws -> URL {
        guard case .download(let package) = fixture.descriptor.delivery else {
            throw ModelStoreError.missingModel("Fixture is not downloadable")
        }
        let modelDir = bundledRoot.appending(path: fixture.descriptor.id, directoryHint: .isDirectory)
        let installDir = modelDir.appending(path: package.version, directoryHint: .isDirectory)
        let compiledDir = installDir.appending(path: "compiled", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: compiledDir, withIntermediateDirectories: true)

        var fileDigests: [String: String] = [:]
        for component in package.components {
            let compDir = compiledDir.appending(path: "\(component.name).mlmodelc", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)
            for file in component.files {
                fileDigests["\(component.packageName)/\(file.relativePath)"] = file.sha256
                let dest = compDir.appending(path: file.relativePath)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = fixture.payloads[file.url] ?? Data("synthetic".utf8)
                try data.write(to: dest)
            }
        }

        let noticeID = try #require(package.license.noticeID)
        let notice = Data(try #require(ModelNotices.text(for: noticeID)).utf8)
        try notice.write(to: installDir.appending(path: "NOTICE.txt"))

        let treeDigest = try ModelStore.computeInstallationTreeDigest(at: installDir)
        let receipt = ModelReceipt(
            schemaVersion: 1,
            modelID: fixture.descriptor.id,
            version: package.version,
            fileDigests: fileDigests,
            treeDigest: treeDigest,
            macOSVersion: "15.0.0",
            architecture: "arm64",
            installedAt: "2026-12-05T00:00:00.000Z",
            installedBytes: Int64(notice.count) + 4096,
            licenseSPDX: package.license.spdx
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: installDir.appending(path: "receipt.json"))
        try encoder.encode(ActiveModelPointer(version: package.version, directory: package.version))
            .write(to: modelDir.appending(path: "active.json"))
        return installDir
    }
    /// The error's case, such as "checksumMismatch".
    private func kind(_ error: ModelStoreError?) -> String? {
        error.flatMap { Mirror(reflecting: $0).children.first?.label }
    }

    private func makeScratchFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-model-store-scratch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Tests

    @Test func installVerifyDiskUsageAndRemove() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(fixture)
        let store = makeStore(fixture: fixture, transport: transport)

        #expect(await store.status(for: "tiny-model") == .notInstalled)

        let result = try await store.install("tiny-model")
        #expect(result.action == .installed)
        #expect(result.version == "1.0-test")
        #expect(result.downloadedBytes == 4096 + Int64(#"{"fileFormatVersion":"1.0.0"}"#.utf8.count))
        #expect(result.installedBytes > 0)
        #expect(await store.status(for: "tiny-model") == .installed(version: "1.0-test"))

        // Verify on-disk layout: active.json, receipt.json, NOTICE.txt, compiled/TinyNet.mlmodelc
        let activeURL = fixture.root.appending(path: "tiny-model/active.json")
        let active = try JSONDecoder().decode(ActiveModelPointer.self, from: Data(contentsOf: activeURL))
        #expect(active.version == "1.0-test")
        #expect(active.directory == result.path.lastPathComponent)
        #expect(active.directoryName.hasPrefix("1.0-test-"))

        let receiptURL = result.path.appending(path: "receipt.json")
        let receipt = try JSONDecoder().decode(ModelReceipt.self, from: Data(contentsOf: receiptURL))
        #expect(receipt.modelID == "tiny-model")
        #expect(receipt.version == "1.0-test")
        #expect(receipt.licenseSPDX == "Apache-2.0")
        #expect(receipt.fileDigests.count == 2)
        #expect(receipt.treeDigest.count == 64)

        let noticeURL = result.path.appending(path: "NOTICE.txt")
        let noticeText = try String(contentsOf: noticeURL, encoding: .utf8)
        #expect(noticeText.contains("Apache License"))
        #expect(noticeText.contains("Depth Anything"))

        // Verify passes, and fails while a compiled file isn't what was installed.
        let compiledURL = try await store.compiledModelURL(id: "tiny-model", component: "TinyNet")
        let weightsURL = compiledURL.appending(path: "Data/com.apple.CoreML/weights/weight.bin")
        let weights = try Data(contentsOf: weightsURL)
        var tampered = weights
        tampered[0] ^= 0xFF
        try tampered.write(to: weightsURL)
        let error = await #expect(throws: ModelStoreError.self) { try await store.verify("tiny-model") }
        #expect(kind(error) == "checksumMismatch")
        #expect(error?.cliErrorCode == "E_MODEL_CHECKSUM")
        try weights.write(to: weightsURL)
        let verification = try await store.verify("tiny-model")
        #expect(verification.valid)
        #expect(verification.version == "1.0-test")

        // Disk usage reports installed bytes and zero partial bytes
        let usage = await store.diskUsage()
        #expect(usage.totalInstalledBytes > 0)
        #expect(usage.totalPartialBytes == 0)

        // Second install short-circuits as alreadyInstalled without touching transport
        #expect(transport.offsets == [0, 0])
        #expect(try await store.install("tiny-model").action == .alreadyInstalled)
        #expect(transport.offsets == [0, 0])

        // Remove frees all files and resets status
        let removed = try await store.remove("tiny-model")
        #expect(removed.freedBytes > 0)
        #expect(removed.version == "1.0-test")
        #expect(await store.status(for: "tiny-model") == .notInstalled)
        #expect(await store.diskUsage().totalInstalledBytes == 0)
    }

    @Test func resumeAfterHalfwayFailureRequestsCorrectRangeOffset() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        // The connection drops, then the user cancels. Each install goes on where the last one stopped.
        let transport = StubTransport(fixture, stops: [
            .init(bytes: 14, error: ModelStoreError.downloadFailed(modelID: "", reason: "Simulated network drop")),
            .init(bytes: 20, error: CancellationError()),
        ])
        let store = makeStore(fixture: fixture, transport: transport)
        await #expect(throws: ModelStoreError.self) { try await store.install("tiny-model") }
        #expect(await store.status(for: "tiny-model") == .partial(downloadedBytes: 14))
        #expect(await store.diskUsage().totalPartialBytes == 14)
        await #expect(throws: CancellationError.self) { try await store.install("tiny-model") }
        #expect(await store.status(for: "tiny-model") == .partial(downloadedBytes: 20))
        #expect(try await store.install("tiny-model").action == .installed)
        #expect(transport.offsets == [0, 14, 20, 0])
        #expect(await store.status(for: "tiny-model") == .installed(version: "1.0-test"))
        #expect(await store.diskUsage().totalPartialBytes == 0)

        // A paused download is remembered, and goes on after a relaunch.
        let scratch = try makeScratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let partial = scratch.appending(path: "weights.bin.partial")
        let payload = Data(0..<128)
        let server = StubServer { request in
            request.value(forHTTPHeaderField: "Range") == "bytes=64-"
                ? .respond(statusCode: 206, headers: ["Content-Range": "bytes 64-127/128", "Content-Length": "64"],
                           chunks: [payload.suffix(64)])
                : .hold(headers: ["Content-Type": "application/octet-stream", "Content-Length": "128"], chunk: payload.prefix(64))
        }
        defer { server.stop() }
        let halfWritten = Gate()
        let paused = StubURLProtocol.makeTransport(resumeFolder: scratch)
        let download = Task {
            defer { halfWritten.open() }
            try await paused.download(url: server.url, to: partial, expectedBytes: 128) { progress in
                if progress.bytesReceived >= 64 { halfWritten.open() }
            }
        }
        await halfWritten.wait()
        let record = await paused.pauseDownload(partialURL: partial)
        #expect(record?.bytesReceived == 64)
        #expect(record?.expectedBytes == 128)
        #expect(record?.fraction == 0.5)
        #expect(record?.hasSavedProgress == true)
        await #expect(throws: CancellationError.self) { try await download.value }

        let relaunched = StubURLProtocol.makeTransport(resumeFolder: scratch)
        #expect(relaunched.savedResumes().map(\.bytesReceived) == [64])
        try await relaunched.download(url: server.url, to: partial, expectedBytes: 128) { _ in }
        #expect(try Data(contentsOf: partial) == payload)
        #expect(server.ranges == [nil, "bytes=64-"])
        #expect(relaunched.savedResumes().isEmpty)

        // When the system can't use its own resume data any more, the partial file still counts.
        try payload.prefix(64).write(to: partial)
        let key = ModelDownloadResumeStore.key(for: server.url, partialURL: partial)
        let staleData = Data("corrupt-or-purged-resume-data".utf8)
        try ModelDownloadResumeStore(baseDirectory: StubURLProtocol.resumeFolder(in: scratch)).save(
            PersistedDownloadResume(key: key, url: server.url, partialPath: partial.standardizedFileURL.path,
                                    expectedBytes: 128, bytesReceived: 64, modelID: "depth-v2",
                                    displayTitle: "Depth Anything V2 Small"),
            resumeData: staleData)
        let resumed = StubURLProtocol.makeTransport(resumeFolder: scratch)
        #expect(resumed.savedResumes().map(\.modelID) == ["depth-v2"])
        #expect(resumed.savedResumes().map(\.displayTitle) == ["Depth Anything V2 Small"])
        #expect(resumed.resumeStore.load(forKey: key)?.resumeData == staleData)
        try await resumed.downloadResumable(key: key, url: server.url, to: partial, expectedBytes: 128) { _ in }
        #expect(try Data(contentsOf: partial) == payload)
        #expect(server.ranges.last == "bytes=64-")
        #expect(resumed.savedResumes().isEmpty)
    }

    enum Damage: CaseIterable {
        case flippedBit, byteShort, byteLong, changedAfterTheCheck
    }

    @Test(arguments: Damage.allCases)
    func checksumMismatchDeletesPartialAndThrows(damage: Damage) async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(fixture) { data in
            switch damage {
            case .flippedBit: Data([data[0] ^ 0x01]) + data.dropFirst()
            case .byteShort: data.dropLast()
            case .byteLong: data + [0xFF]
            case .changedAfterTheCheck: data
            }
        }
        let store = makeStore(fixture: fixture, transport: transport)
        if damage == .changedAfterTheCheck {
            await store.setBeforeStageHook { _, partial in
                guard partial.lastPathComponent == fixture.partial(0).lastPathComponent else { return }
                var data = try Data(contentsOf: partial)
                data[0] ^= 0xFF
                try data.write(to: partial)
            }
        }

        let error = await #expect(throws: ModelStoreError.self) { try await store.install("tiny-model") }
        let isWrongSize = damage == .byteShort || damage == .byteLong
        #expect(kind(error) == (isWrongSize ? "sizeMismatch" : "checksumMismatch"))
        #expect(error?.cliErrorCode == "E_MODEL_CHECKSUM")
        #expect(!FileManager.default.fileExists(atPath: fixture.partial(0).path))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "tiny-model/active.json").path))
        if damage != .changedAfterTheCheck {
            #expect(await store.status(for: "tiny-model") == .notInstalled)
            #expect(await store.diskUsage().totalPartialBytes == 0)
        }
    }

    // MARK: - URLSessionModelTransport tests (custom URLProtocol)

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        enum Action: Sendable {
            case redirect(to: URL)
            case respond(statusCode: Int, headers: [String: String], chunks: [Data])
            /// Sends the chunk and then nothing more. Without a `Content-Type`, the system waits for more data first.
            case hold(headers: [String: String], chunk: Data)
        }

        typealias Handler = @Sendable (URLRequest) -> Action

        static let handlers = OSAllocatedUnfairLock<[String: Handler]>(initialState: [:])

        static func resumeFolder(in folder: URL) -> URL {
            folder.appending(path: "resume", directoryHint: .isDirectory)
        }

        static func makeTransport(resumeFolder folder: URL) -> URLSessionModelTransport {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubURLProtocol.self]
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            return URLSessionModelTransport(
                configuration: config,
                resumeStore: ModelDownloadResumeStore(baseDirectory: resumeFolder(in: folder))
            )
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  let handler = Self.handlers.withLock({ table in
                      table.first { url.absoluteString.hasPrefix($0.key) }?.value
                  }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
                return
            }
            func response(_ statusCode: Int, _ headers: [String: String]) -> HTTPURLResponse {
                HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
            }

            switch handler(request) {
            case .redirect(let target):
                var nextRequest = URLRequest(url: target)
                nextRequest.setValue(request.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
                client?.urlProtocol(self, wasRedirectedTo: nextRequest,
                                    redirectResponse: response(302, ["Location": target.absoluteString]))
            case .respond(let statusCode, let headers, let chunks):
                client?.urlProtocol(self, didReceive: response(statusCode, headers), cacheStoragePolicy: .notAllowed)
                for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
                client?.urlProtocolDidFinishLoading(self)
            case .hold(let headers, let chunk):
                client?.urlProtocol(self, didReceive: response(200, headers), cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: chunk)
            }
        }

        override func stopLoading() {}
    }

    /// Answers the requests below an address of its own, until it is stopped.
    private final class StubServer: Sendable {
        private let prefix: String
        private let seen = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

        var url: URL { URL(string: prefix + "weights.bin")! }
        var requests: [URLRequest] { seen.withLock { $0 } }
        var ranges: [String?] { requests.map { $0.value(forHTTPHeaderField: "Range") } }

        init(host: String = "huggingface.co", folder: String = UUID().uuidString,
             answer: @escaping StubURLProtocol.Handler) {
            prefix = "https://\(host)/\(folder)/"
            let seen = seen
            StubURLProtocol.handlers.withLock {
                $0[prefix] = { request in
                    seen.withLock { $0.append(request) }
                    return answer(request)
                }
            }
        }

        func stop() { StubURLProtocol.handlers.withLock { _ = $0.removeValue(forKey: prefix) } }
    }

    @Test func urlSessionTransportRejectsHTTPAndUnlistedHostRedirects() async throws {
        // A download starts at https://huggingface.co, and may be sent on to https://*.hf.co.
        let hosts: [(url: String, starts: Bool, redirects: Bool)] = [
            ("https://huggingface.co/apple/repo/resolve/abc/file", true, true),
            ("https://us.aws.cdn.hf.co/blob", false, true),
            ("https://cdn-lfs.hf.co/blob", false, true),
            ("https://cas-bridge.xethub.hf.co/xet", false, true),
            ("http://huggingface.co/apple/repo/resolve/abc/file", false, false),
            ("http://cdn-lfs.hf.co/blob", false, false),
            ("https://hf.co/blob", false, false),
            ("https://evilhf.co/blob", false, false),
            ("https://cdn.hf.co.evil.com/blob", false, false),
            ("https://huggingface.co.evil.com/file", false, false),
            ("https://evil.example.com/file", false, false),
            ("https://user:pass@huggingface.co/file", false, false),
        ]
        for host in hosts {
            let url = try #require(URL(string: host.url))
            #expect(ModelHostPolicy.isAllowedInitialURL(url) == host.starts, "\(host.url)")
            #expect(ModelHostPolicy.isAllowedRedirectURL(url) == host.redirects, "\(host.url)")
        }

        // The store refuses a bad address before it asks for anything.
        let fixture = try TestFixture.make(urlOverride: "http://huggingface.co/apple/coreml-tiny/resolve/abc/Manifest.json")
        defer { fixture.cleanup() }
        let unused = StubTransport(fixture)
        let error = await #expect(throws: ModelStoreError.self) {
            try await makeStore(fixture: fixture, transport: unused).install("tiny-model")
        }
        #expect(kind(error) == "untrustedHost")
        #expect(error?.cliErrorCode == "E_MODEL_UNTRUSTED_HOST")
        #expect(unused.offsets.isEmpty)

        // The transport doesn't follow a redirect to one.
        let transport = StubURLProtocol.makeTransport(resumeFolder: fixture.root)
        let partial = fixture.root.appending(path: "weights.partial")
        for (host, redirects) in [("http://cdn-lfs.hf.co", false), ("https://evil.example.com", false), ("https://cdn-lfs.hf.co", true)] {
            let folder = UUID().uuidString
            let target = try #require(URL(string: "\(host)/\(folder)/weights.bin"))
            let targetServer = StubServer(host: String(host.split(separator: "/")[1]), folder: folder) { _ in
                .respond(statusCode: 200, headers: [:], chunks: [Data(0..<16)])
            }
            let server = StubServer { _ in .redirect(to: target) }
            defer {
                server.stop()
                targetServer.stop()
            }
            if redirects {
                try await transport.download(url: server.url, to: partial, expectedBytes: 16) { _ in }
                #expect(try Data(contentsOf: partial) == Data(0..<16))
            } else {
                let error = await #expect(throws: ModelStoreError.self, "\(host)") {
                    try await transport.download(url: server.url, to: partial, expectedBytes: 16) { _ in }
                }
                #expect(kind(error) == "untrustedHost", "\(host)")
                #expect(targetServer.requests.isEmpty, "\(host)")
                #expect(((try? Data(contentsOf: partial)) ?? Data()).isEmpty, "\(host)")
            }
        }
    }

    @Test func urlSessionTransportRestartsFromZeroOn200And416AndTracksDownloadedBytes() async throws {
        let scratch = try makeScratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let transport = StubURLProtocol.makeTransport(resumeFolder: scratch)
        let payload = Data(0..<128)
        let whole = StubURLProtocol.Action.respond(statusCode: 200, headers: ["Content-Length": "128"], chunks: [payload])
        @Sendable func rest(_ headers: [String: String]) -> StubURLProtocol.Action {
            .respond(statusCode: 206, headers: headers, chunks: [payload.dropFirst(32)])
        }
        enum Outcome {
            case downloads(ranges: [String?])
            case refuses(size: Int64)
        }

        // The partial file holds 32 wrong bytes, so the file is only right if the download began again.
        let answers: [(name: String, hasPartial: Bool, first: StubURLProtocol.Action, outcome: Outcome)] = [
            ("the whole file instead of the range", true, whole, .downloads(ranges: ["bytes=32-"])),
            ("416", true, .respond(statusCode: 416, headers: [:], chunks: []), .downloads(ranges: ["bytes=32-", nil])),
            ("206 without a range", true, rest([:]), .downloads(ranges: ["bytes=32-", nil])),
            ("206 with another range", true, rest(["Content-Range": "bytes 0-127/128"]), .downloads(ranges: ["bytes=32-", nil])),
            ("206 with an unreadable range", true, rest(["Content-Range": "items 32-127/128"]),
             .downloads(ranges: ["bytes=32-", nil])),
            ("206, compressed", true, rest(["Content-Range": "bytes 32-127/128", "Content-Encoding": "gzip"]),
             .downloads(ranges: ["bytes=32-", nil])),
            // The length is that of the compressed file.
            ("200, compressed", false,
             .respond(statusCode: 200, headers: ["Content-Encoding": "gzip", "Content-Length": "40"], chunks: [payload]),
             .downloads(ranges: [nil])),
            ("200 with another length", false,
             .respond(statusCode: 200, headers: ["Content-Length": "200"], chunks: [Data(count: 200)]), .refuses(size: 200)),
            ("206 with another total", true,
             .respond(statusCode: 206, headers: ["Content-Range": "bytes 32-199/200"], chunks: [Data(count: 168)]),
             .refuses(size: 200)),
            ("more than expected", false,
             .respond(statusCode: 200, headers: [:], chunks: [Data(count: 70), Data(count: 70)]), .refuses(size: 140)),
        ]
        for (index, answer) in answers.enumerated() {
            let partial = scratch.appending(path: "\(index).partial")
            if answer.hasPartial { try Data(repeating: 0xFF, count: 32).write(to: partial) }
            let isFirst = OSAllocatedUnfairLock(initialState: true)
            let server = StubServer { _ in
                isFirst.withLock { isFirst in
                    defer { isFirst = false }
                    return isFirst ? answer.first : whole
                }
            }
            defer { server.stop() }
            switch answer.outcome {
            case .downloads(let ranges):
                try await transport.download(url: server.url, to: partial, expectedBytes: 128) { _ in }
                #expect(try Data(contentsOf: partial) == payload, "\(answer.name)")
                #expect(server.ranges == ranges, "\(answer.name)")
            case .refuses(let size):
                let error = await #expect(throws: ModelStoreError.self, "\(answer.name)") {
                    try await transport.download(url: server.url, to: partial, expectedBytes: 128) { _ in }
                }
                guard case .sizeMismatch(_, _, 128, size)? = error else {
                    Issue.record("\(answer.name): \(String(describing: error))")
                    continue
                }
                #expect(((try? Data(contentsOf: partial)) ?? Data()).count <= 128, "\(answer.name)")
            }
        }

        // A server that keeps the range gets asked for the rest only, and never for a compressed file.
        let cdn = StubServer(host: "cdn-lfs.hf.co") { request in
            request.value(forHTTPHeaderField: "Range") == nil ? whole : rest(["Content-Range": "bytes 32-127/128"])
        }
        let server = StubServer { _ in .redirect(to: cdn.url) }
        defer {
            server.stop()
            cdn.stop()
        }
        for (index, prefix) in [0, 32].enumerated() {
            let partial = scratch.appending(path: "redirected-\(index).partial")
            if prefix > 0 { try payload.prefix(prefix).write(to: partial) }
            try await transport.download(url: server.url, to: partial, expectedBytes: 128) { _ in }
            #expect(try Data(contentsOf: partial) == payload)
        }
        #expect(server.ranges == [nil, "bytes=32-"])
        #expect(cdn.ranges == [nil, "bytes=32-"])
        for request in server.requests + cdn.requests {
            #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
        }

        // An install that had to begin again counts every byte it received.
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.partial(0).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 10).write(to: fixture.partial(0))
        try Data(repeating: 0xBB, count: 2048).write(to: fixture.partial(1))
        let payloads = fixture.payloads
        let origin = StubServer(folder: "apple/coreml-tiny") { request in
            guard let data = payloads[request.url!.absoluteString] else {
                return .respond(statusCode: 404, headers: [:], chunks: [])
            }
            if data.count == 4096, request.value(forHTTPHeaderField: "Range") != nil {
                return .respond(statusCode: 416, headers: [:], chunks: [])
            }
            return .respond(statusCode: 200, headers: ["Content-Length": "\(data.count)"], chunks: [data])
        }
        defer { origin.stop() }
        let result = try await makeStore(fixture: fixture, transport: transport).install("tiny-model")
        #expect(result.action == .installed)
        #expect(result.downloadedBytes == Int64(payloads.values.reduce(0) { $0 + $1.count }))
        #expect(origin.ranges == ["bytes=10-", "bytes=2048-", nil])
    }

    // MARK: - Concurrency, cancellation, symlink tests

    /// A compiler that says when it has begun, and waits before it finishes.
    private func heldCompiler(started: Gate, finish: Gate) -> @Sendable (URL) async throws -> URL {
        { package in
            started.open()
            await finish.wait()
            return try await TestFixture.stubCompiler(package)
        }
    }

    @Test func cancelDuringCompileDoesNotInstall() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let started = Gate(), finish = Gate()
        // The compiler returns a compiled model even though it was cancelled.
        let store = makeStore(fixture: fixture, transport: StubTransport(fixture),
                              compiler: heldCompiler(started: started, finish: finish))
        let install = Task { try await store.install("tiny-model") }
        await started.wait()
        install.cancel()
        finish.open()
        await #expect(throws: CancellationError.self) { _ = try await install.value }

        // Must NOT be installed, no active.json, and staging cleaned up.
        let status = await store.status(for: "tiny-model")
        #expect(status != .installed(version: "1.0-test"))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "tiny-model/active.json").path))
        #expect(await store.diskUsage().totalStagingBytes == 0)
    }

    @Test func concurrentInstallsAcrossTwoStoresSerializeViaPerModelLock() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        // While one store installs, another waits its turn. One that gives up needn't wait.
        let started = Gate(), finish = Gate()
        let first = makeStore(fixture: fixture, transport: StubTransport(fixture),
                              compiler: heldCompiler(started: started, finish: finish))
        let otherTransport = StubTransport(fixture)
        let other = makeStore(fixture: fixture, transport: otherTransport)
        let firstInstall = Task { try await first.install("tiny-model") }
        await started.wait()
        let otherInstall = Task { try await other.install("tiny-model") }
        let cancelled = Task { try await makeStore(fixture: fixture, transport: otherTransport).install("tiny-model") }
        // Time to start waiting, so that cancelling has to wake it. The outcome is the same without.
        try await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        finish.open()
        #expect(try await firstInstall.value.action == .installed)
        let result = try await otherInstall.value
        #expect(result.action == .alreadyInstalled)
        #expect(result.downloadedBytes == 0)
        #expect(otherTransport.offsets.isEmpty)
        #expect(try await first.verify("tiny-model").valid)
        #expect(try await other.verify("tiny-model").valid)

        // Removing a model that is being installed waits for the install too.
        _ = try await other.remove("tiny-model")
        let startedAgain = Gate(), finishAgain = Gate()
        let lookedTooEarly = OSAllocatedUnfairLock(initialState: false)
        let installer = makeStore(fixture: fixture, transport: StubTransport(fixture),
                                  compiler: heldCompiler(started: startedAgain, finish: finishAgain))
        let remover = makeStore(fixture: fixture, transport: otherTransport, activeLeaseChecker: { _, _, _ in
            if !finishAgain.isOpen { lookedTooEarly.withLock { $0 = true } }
            return false
        })
        let install = Task { try await installer.install("tiny-model") }
        await startedAgain.wait()
        let removal = Task { try await remover.remove("tiny-model") }
        try await Task.sleep(for: .milliseconds(20))
        finishAgain.open()
        #expect(try await install.value.action == .installed)
        let removed = try await removal.value
        #expect(!lookedTooEarly.withLock { $0 })
        #expect(removed.didRemove)
        #expect(removed.version == "1.0-test")
        #expect(removed.freedBytes > 0)
        #expect(await remover.status(for: "tiny-model") == .notInstalled)
        let usage = await remover.diskUsage()
        #expect(usage.totalInstalledBytes == 0)
        #expect(usage.totalStagingBytes == 0)
    }

    @Test func realSymlinksInPartialAndStagingPathsAreRejected() async throws {
        // Paths that lead out of the model's folder, on their own and in a manifest.
        for path in ["", "/etc/passwd", "../escape.txt", "Data/../../escape.txt", "./Manifest.json", "Data//weight.bin",
                     "~/secret", "Data\\weight.bin"] {
            #expect(throws: ModelStoreError.self, "\(path)") { try ModelStore.validateRelativePath(path) }
        }
        let escaping = try TestFixture.make(relativePathOverride: "../escape.txt")
        defer { escaping.cleanup() }
        let unused = StubTransport(escaping)
        let pathError = await #expect(throws: ModelStoreError.self) {
            try await makeStore(fixture: escaping, transport: unused).install("tiny-model")
        }
        #expect(kind(pathError) == "unsafePath")
        #expect(pathError?.cliErrorCode == "E_MODEL_UNSAFE_PATH")
        #expect(unused.offsets.isEmpty)

        // A link in place of a partial file.
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let decoy = fixture.root.appending(path: "decoy.bin")
        try Data("decoy".utf8).write(to: decoy)
        try FileManager.default.createDirectory(at: fixture.partial(0).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.partial(0), withDestinationURL: decoy)
        let partialError = await #expect(throws: ModelStoreError.self) {
            try await makeStore(fixture: fixture, transport: StubTransport(fixture)).install("tiny-model")
        }
        #expect(kind(partialError) == "unsafePath")
        #expect(try Data(contentsOf: decoy) == Data("decoy".utf8))

        // A link in the folder a file is copied to.
        let package = fixture.root.appending(path: "stage-pkg", directoryHint: .isDirectory)
        let outside = fixture.root.appending(path: "outside", directoryHint: .isDirectory)
        for folder in [package, outside] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: package.appending(path: "Data"), withDestinationURL: outside)
        let stageError = #expect(throws: ModelStoreError.self) {
            _ = try ModelStore.copyRegularFileAndHash(from: decoy, into: package, relativePath: "Data/weight.bin")
        }
        #expect(kind(stageError) == "unsafePath")
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    // MARK: - Bundled Core ML Model Policy tests

    @Test func bundledModelPrecedenceOfflineAndReadOnlyResolution() async throws {
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        // Remove fixture.root so we can verify bundled resolution never creates or writes into rootDirectory.
        try FileManager.default.removeItem(at: fixture.root)

        let bundledRoot = try makeScratchFolder()
        defer { try? FileManager.default.removeItem(at: bundledRoot) }
        let bundledInstallDir = try stageSyntheticBundledModel(for: fixture, in: bundledRoot)
        let isLeased = OSAllocatedUnfairLock(initialState: true)
        let transport = StubTransport(fixture)
        let store = makeStore(fixture: fixture, transport: transport, offline: true, bundledModelsDirectories: [bundledRoot],
                              activeLeaseChecker: { id, _, _ in id == "tiny-model" && isLeased.withLock { $0 } })

        #expect(await store.status(for: "tiny-model") == .bundled(version: "1.0-test"))
        #expect(await store.installedVersion(for: "tiny-model") == "1.0-test")
        let compiledURL = try await store.compiledModelURL(id: "tiny-model", component: "TinyNet")
        #expect(compiledURL.standardizedFileURL.path.hasPrefix(bundledInstallDir.standardizedFileURL.path))
        let active = try await store.activeInstallation(id: "tiny-model")
        #expect(active.installDirectory.standardizedFileURL == bundledInstallDir.standardizedFileURL)
        #expect(active.version == "1.0-test")
        let noticeURL = await store.noticeURL(for: "tiny-model")
        #expect(noticeURL?.standardizedFileURL.path.hasPrefix(bundledInstallDir.standardizedFileURL.path) == true)

        // Works 100% offline with zero transport calls and zero writes to rootDirectory.
        let installResult = try await store.install("tiny-model")
        #expect(installResult.action == .alreadyInstalled)
        #expect(installResult.downloadedBytes == 0)
        #expect(installResult.path.standardizedFileURL == bundledInstallDir.standardizedFileURL)
        #expect(transport.offsets.isEmpty)
        #expect(!exists(fixture.root))

        // Disk usage tracks bundledBytes separately from user-installed bytes.
        let usage = await store.diskUsage()
        #expect(usage.totalBundledBytes > 0)
        #expect(usage.totalInstalledBytes == 0)
        let entry = try #require(usage.entries.first { $0.modelID == "tiny-model" })
        #expect(entry.bundledBytes > 0)
        #expect(entry.installedBytes == 0)

        // Bundled copy also takes precedence over an existing user-installed copy in rootDirectory.
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let unbundledStore = makeStore(fixture: fixture, transport: transport)
        _ = try await unbundledStore.install("tiny-model")
        #expect(await unbundledStore.status(for: "tiny-model") == .installed(version: "1.0-test"))
        #expect(await store.status(for: "tiny-model") == .bundled(version: "1.0-test"))
        let activeWithBoth = try await store.activeInstallation(id: "tiny-model")
        #expect(activeWithBoth.installDirectory.standardizedFileURL == bundledInstallDir.standardizedFileURL)

        // The user's copy is then in the way, and goes with its partial files once nothing uses it.
        let userCopy = fixture.root.appending(path: "tiny-model")
        let otherModelPartial = fixture.root.appending(path: ".downloads/tiny-model-extra-1.0-test-TinyNet-0.partial")
        try Data(repeating: 0xAA, count: 512).write(to: fixture.partial(0))
        try Data(repeating: 0xBB, count: 256).write(to: otherModelPartial)
        #expect(await store.pruneRedundantBundledDownloads() == 0)
        #expect(exists(userCopy))
        #expect(exists(fixture.partial(0)))
        isLeased.withLock { $0 = false }
        #expect(await store.pruneRedundantBundledDownloads() > 0)
        #expect(!exists(userCopy))
        #expect(!exists(fixture.partial(0)))
        #expect(exists(otherModelPartial))
        #expect(await store.diskUsage().totalInstalledBytes == 0)
        #expect(await store.status(for: "tiny-model") == .bundled(version: "1.0-test"))

        // Verify finds a changed file, a link and a missing notice in the bundled copy.
        #expect(try await store.verify("tiny-model").valid)
        func verifyError() async -> ModelStoreError? {
            await #expect(throws: ModelStoreError.self) { try await store.verify("tiny-model") }
        }
        let weightFile = bundledInstallDir
            .appending(path: "compiled/TinyNet.mlmodelc/Data/com.apple.CoreML/weights/weight.bin")
        let original = try Data(contentsOf: weightFile)
        var tampered = original
        tampered[0] ^= 0xFF
        try tampered.write(to: weightFile)
        #expect(kind(await verifyError()) == "checksumMismatch")
        try original.write(to: weightFile)
        let link = bundledInstallDir.appending(path: "compiled/TinyNet.mlmodelc/evil-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: weightFile)
        #expect(kind(await verifyError()) == "unsafePath")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.removeItem(at: bundledInstallDir.appending(path: "NOTICE.txt"))
        let noticeError = await verifyError()
        #expect(kind(noticeError) == "verificationFailed")
        #expect(noticeError?.cliErrorCode == "E_MODEL_CHECKSUM")
        guard case .corrupt = await store.status(for: "tiny-model") else {
            Issue.record("A bundled model without its notice isn't reported as damaged.")
            return
        }
    }
}
