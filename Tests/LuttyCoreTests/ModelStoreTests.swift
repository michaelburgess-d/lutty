import CryptoKit
import Darwin
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelStoreTests {
    // MARK: - Test helpers

    private final class StubTransport: ModelDownloadTransport, @unchecked Sendable {
        enum Mode: Sendable {
            case full
            case failAfterHalfThenResume
            case corruptBit
            case shortByOneByte
            case longByOneByte
            case cancelAfterPartial(Int)
        }

        private let lock = NSLock()
        private let payloads: [String: Data]
        private var mode: Mode
        private(set) var callCount = 0
        private(set) var requestedOffsets: [Int64] = []
        private var failedOnce = false

        init(payloads: [String: Data], mode: Mode = .full) {
            self.payloads = payloads
            self.mode = mode
        }

        func download(
            url: URL,
            to partialURL: URL,
            expectedBytes: Int64,
            onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
        ) async throws {
            try ModelHostPolicy.validateInitialURL(url)
            let existingSize: Int64 = if let attrs = try? FileManager.default.attributesOfItem(atPath: partialURL.path),
                                         let size = attrs[.size] as? NSNumber {
                size.int64Value
            } else {
                0
            }

            let (currentMode, shouldFailThisTime): (Mode, Bool) = lock.withLock {
                callCount += 1
                requestedOffsets.append(existingSize)
                let shouldFail: Bool
                if case .failAfterHalfThenResume = mode, !failedOnce {
                    failedOnce = true
                    shouldFail = true
                } else {
                    shouldFail = false
                }
                return (mode, shouldFail)
            }

            guard var data = payloads[url.absoluteString] else {
                throw ModelStoreError.downloadFailed(modelID: "", reason: "Unexpected URL \(url.absoluteString)")
            }

            switch currentMode {
            case .full:
                try write(data, from: Int(existingSize), to: partialURL)
                onProgress(ModelDownloadProgress(bytesReceived: Int64(data.count), totalBytesExpected: expectedBytes))

            case .failAfterHalfThenResume:
                if shouldFailThisTime {
                    let half = max(1, data.count / 2)
                    try Data(data.prefix(half)).write(to: partialURL, options: .atomic)
                    onProgress(ModelDownloadProgress(bytesReceived: Int64(half), totalBytesExpected: expectedBytes))
                    throw ModelStoreError.downloadFailed(modelID: "", reason: "Simulated network drop at 50%")
                } else {
                    try write(data, from: Int(existingSize), to: partialURL)
                    onProgress(ModelDownloadProgress(bytesReceived: Int64(data.count), totalBytesExpected: expectedBytes))
                }

            case .corruptBit:
                if !data.isEmpty { data[0] ^= 0x01 }
                try data.write(to: partialURL, options: .atomic)
                onProgress(ModelDownloadProgress(bytesReceived: Int64(data.count), totalBytesExpected: expectedBytes))

            case .shortByOneByte:
                let truncated = data.dropLast()
                try Data(truncated).write(to: partialURL, options: .atomic)
                onProgress(ModelDownloadProgress(bytesReceived: Int64(truncated.count), totalBytesExpected: expectedBytes))

            case .longByOneByte:
                var extended = data
                extended.append(0xFF)
                try extended.write(to: partialURL, options: .atomic)
                onProgress(ModelDownloadProgress(bytesReceived: Int64(extended.count), totalBytesExpected: expectedBytes))

            case .cancelAfterPartial(let partialLen):
                let chunk = Data(data.prefix(min(partialLen, data.count)))
                try chunk.write(to: partialURL, options: .atomic)
                onProgress(ModelDownloadProgress(bytesReceived: Int64(chunk.count), totalBytesExpected: expectedBytes))
                throw CancellationError()
            }
        }

        private func write(_ data: Data, from offset: Int, to url: URL) throws {
            if offset > 0, offset <= data.count, FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                try handle.write(contentsOf: data.suffix(from: offset))
            } else {
                try data.write(to: url, options: .atomic)
            }
        }
    }

    private struct TestFixture {
        let root: URL
        let descriptor: ModelDescriptor
        let payloads: [String: Data]

        static func make(
            id: String = "tiny-model",
            version: String = "1.0-test",
            minMacOS: String = "14.0",
            requiresAppleSilicon: Bool = false,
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
                version: version,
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
                minMacOS: minMacOS,
                requiresAppleSilicon: requiresAppleSilicon,
                weightClass: .light
            )

            let descriptor = ModelDescriptor(
                id: id,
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
        transport: StubTransport,
        freeSpace: Int64 = 4 * 1024 * 1024 * 1024,
        offline: Bool = false,
        isAppleSilicon: Bool = true,
        bundledModelsDirectories: [URL] = [],
        activeLeaseChecker: @escaping @Sendable (String, String?, String?) -> Bool = { _, _, _ in false },
        extraModels: [ModelDescriptor] = []
    ) -> ModelStore {
        ModelStore(
            rootDirectory: fixture.root,
            bundledModelsDirectories: bundledModelsDirectories,
            manifest: [fixture.descriptor] + extraModels,
            transport: transport,
            compiler: TestFixture.stubCompiler,
            freeDiskSpace: { _ in freeSpace },
            isOffline: { offline },
            isAppleSilicon: { isAppleSilicon },
            activeLeaseChecker: activeLeaseChecker
        )
    }

    private func stageSyntheticBundledModel(
        for fixture: TestFixture,
        in bundledRoot: URL,
        includeNotice: Bool = true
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

        var noticeBytes: Int64 = 0
        if includeNotice {
            let noticeID = package.license.noticeID ?? fixture.descriptor.id
            let noticeText = ModelNotices.text(for: noticeID) ?? "Apache-2.0 Test Notice"
            let noticeData = Data(noticeText.utf8)
            try noticeData.write(to: installDir.appending(path: "NOTICE.txt"))
            noticeBytes = Int64(noticeData.count)
        }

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
            installedBytes: noticeBytes + 4096,
            licenseSPDX: package.license.spdx
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: installDir.appending(path: "receipt.json"))
        try encoder.encode(ActiveModelPointer(version: package.version, directory: package.version))
            .write(to: modelDir.appending(path: "active.json"))
        return installDir
    }

    // MARK: - Tests

    @Test func installVerifyDiskUsageAndRemove() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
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

        let compiledURL = try await store.compiledModelURL(id: "tiny-model", component: "TinyNet")
        #expect(FileManager.default.fileExists(atPath: compiledURL.path))

        // Verify passes
        let verification = try await store.verify("tiny-model")
        #expect(verification.valid)
        #expect(verification.version == "1.0-test")

        // Disk usage reports installed bytes and zero partial bytes
        let usage = await store.diskUsage()
        #expect(usage.totalInstalledBytes > 0)
        #expect(usage.totalPartialBytes == 0)

        // Second install short-circuits as alreadyInstalled without touching transport
        let callsBefore = transport.callCount
        let second = try await store.install("tiny-model")
        #expect(second.action == .alreadyInstalled)
        #expect(transport.callCount == callsBefore)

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
        let transport = StubTransport(payloads: fixture.payloads, mode: .failAfterHalfThenResume)
        let store = makeStore(fixture: fixture, transport: transport)

        await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }

        // First file failed halfway; partial bytes must be reported.
        let status = await store.status(for: "tiny-model")
        guard case .partial(let partialBytes) = status else {
            Issue.record("Expected partial status after interrupted download, got \(status)")
            return
        }
        #expect(partialBytes > 0)
        #expect(await store.diskUsage().totalPartialBytes == partialBytes)

        // Second attempt must resume from the exact partial offset and succeed.
        let result = try await store.install("tiny-model")
        #expect(result.action == .installed)
        #expect(transport.requestedOffsets.count == 3) // attempt1 file0 (0), attempt2 file0 (partialBytes), attempt2 file1 (0)
        #expect(transport.requestedOffsets[0] == 0)
        #expect(transport.requestedOffsets[1] == partialBytes)
        #expect(transport.requestedOffsets[2] == 0)
        #expect(await store.status(for: "tiny-model") == .installed(version: "1.0-test"))
        #expect(await store.diskUsage().totalPartialBytes == 0)
    }

    @Test func cancellationLeavesPartialForResume() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads, mode: .cancelAfterPartial(12))
        let store = makeStore(fixture: fixture, transport: transport)

        await #expect(throws: CancellationError.self) {
            _ = try await store.install("tiny-model")
        }
        #expect(await store.status(for: "tiny-model") == .partial(downloadedBytes: 12))
    }

    @Test func checksumMismatchDeletesPartialAndThrows() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads, mode: .corruptBit)
        let store = makeStore(fixture: fixture, transport: transport)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .checksumMismatch = error else {
            Issue.record("Expected checksumMismatch, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_CHECKSUM")
        #expect(await store.status(for: "tiny-model") == .notInstalled)
        #expect(await store.diskUsage().totalPartialBytes == 0)
    }

    @Test(arguments: [true, false])
    func sizeMismatchDeletesPartialAndThrows(oversized: Bool) async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(
            payloads: fixture.payloads,
            mode: oversized ? .longByOneByte : .shortByOneByte
        )
        let store = makeStore(fixture: fixture, transport: transport)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .sizeMismatch = error else {
            Issue.record("Expected sizeMismatch, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_CHECKSUM")
        #expect(await store.status(for: "tiny-model") == .notInstalled)
        #expect(await store.diskUsage().totalPartialBytes == 0)
    }

    @Test func hostAllowlistEnforcesHTTPSAndHuggingFaceDomains() throws {
        // Initial URLs must be https://huggingface.co exactly
        #expect(ModelHostPolicy.isAllowedInitialURL(try #require(URL(string: "https://huggingface.co/apple/repo/resolve/abc/file"))))
        #expect(!ModelHostPolicy.isAllowedInitialURL(try #require(URL(string: "http://huggingface.co/apple/repo/resolve/abc/file"))))
        #expect(!ModelHostPolicy.isAllowedInitialURL(try #require(URL(string: "https://cdn-lfs.hf.co/blob"))))
        #expect(!ModelHostPolicy.isAllowedInitialURL(try #require(URL(string: "https://evil.example.com/file"))))
        #expect(!ModelHostPolicy.isAllowedInitialURL(try #require(URL(string: "https://huggingface.co.evil.com/file"))))
        #expect(!ModelHostPolicy.isAllowedInitialURL(try #require(URL(string: "https://user:pass@huggingface.co/file"))))

        // Redirect URLs allow https://huggingface.co and https://*.hf.co
        #expect(ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://huggingface.co/api/resolve-cache/abc"))))
        #expect(ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://us.aws.cdn.hf.co/blob"))))
        #expect(ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://cdn-lfs.hf.co/blob"))))
        #expect(ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://cas-bridge.xethub.hf.co/xet"))))
        #expect(!ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "http://cdn-lfs.hf.co/blob"))))
        #expect(!ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "http://huggingface.co/file"))))
        #expect(!ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://hf.co/blob"))))
        #expect(!ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://evilhf.co/blob"))))
        #expect(!ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://cdn.hf.co.evil.com/blob"))))
        #expect(!ModelHostPolicy.isAllowedRedirectURL(try #require(URL(string: "https://example.com/blob"))))
    }

    @Test func untrustedHostRejectedBeforeTransport() async throws {
        let fixture = try TestFixture.make(urlOverride: "http://huggingface.co/apple/coreml-tiny/resolve/abc/Manifest.json")
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .untrustedHost = error else {
            Issue.record("Expected untrustedHost, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_UNTRUSTED_HOST")
        #expect(transport.callCount == 0)
    }

    @Test func offlineRejectedBeforeTransportIsCalled() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport, offline: true)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .offline = error else {
            Issue.record("Expected offline, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_OFFLINE")
        #expect(transport.callCount == 0)
    }

    @Test func insufficientDiskSpaceRejectedBeforeTransport() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport, freeSpace: 1024)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .insufficientDiskSpace(let required, let available) = error else {
            Issue.record("Expected insufficientDiskSpace, got \(String(describing: error))")
            return
        }
        #expect(available == 1024)
        #expect(required > 256 * 1024 * 1024)
        #expect(error?.cliErrorCode == "E_DISK_SPACE")
        #expect(transport.callCount == 0)
    }

    @Test func unsupportedMacOSVersionRejected() async throws {
        let fixture = try TestFixture.make(minMacOS: "99.0")
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .unsupportedPlatform = error else {
            Issue.record("Expected unsupportedPlatform, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_UNSUPPORTED")
        #expect(transport.callCount == 0)
    }

    @Test func verifyDetectsTamperedCompiledFile() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        _ = try await store.install("tiny-model")
        let compiledURL = try await store.compiledModelURL(id: "tiny-model", component: "TinyNet")
        let weightsURL = compiledURL.appending(path: "Data/com.apple.CoreML/weights/weight.bin")
        var tampered = try Data(contentsOf: weightsURL)
        tampered[0] ^= 0xFF
        try tampered.write(to: weightsURL)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.verify("tiny-model")
        }
        guard case .checksumMismatch = error else {
            Issue.record("Expected checksumMismatch on tampered compiled file, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_CHECKSUM")
    }

    @Test func unsafeRelativePathsAndSymlinksRejected() async throws {
        for badPath in ["", "/etc/passwd", "../escape.txt", "Data/../../escape.txt", "./Manifest.json", "Data//weight.bin", "~/secret", "Data\\weight.bin"] {
            #expect(throws: ModelStoreError.self) {
                try ModelStore.validateRelativePath(badPath)
            }
        }

        let fixture = try TestFixture.make(relativePathOverride: "../escape.txt")
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .unsafePath = error else {
            Issue.record("Expected unsafePath, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_UNSAFE_PATH")
        #expect(transport.callCount == 0)
    }

    @Test func removeBundledOrSystemRefused() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let bundledAndSystem = ModelManifest.models.filter {
            if case .download = $0.delivery { return false }
            return true
        }
        let store = makeStore(fixture: fixture, transport: transport, extraModels: bundledAndSystem)

        for id in ["rnnoise", "apple-vision", "apple-sound"] {
            let error = await #expect(throws: ModelStoreError.self) {
                _ = try await store.remove(id)
            }
            guard case .notRemovable = error else {
                Issue.record("Expected notRemovable for \(id), got \(String(describing: error))")
                return
            }
            #expect(error?.cliErrorCode == "E_MODEL_NOT_REMOVABLE")
        }
    }

    // MARK: - URLSessionModelTransport tests (custom URLProtocol)

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        enum Action: Sendable {
            case redirect(to: URL, statusCode: Int)
            case respond(statusCode: Int, headers: [String: String], chunks: [Data])
            case fail(NSError)
        }

        typealias Handler = @Sendable (URLRequest) -> Action

        private static let lock = NSLock()
        private nonisolated(unsafe) static var handlers: [String: Handler] = [:]

        static func register(prefix: String, handler: @escaping Handler) {
            lock.withLock { handlers[prefix] = handler }
        }

        static func unregister(prefix: String) {
            lock.withLock { _ = handlers.removeValue(forKey: prefix) }
        }

        static func makeTransport() -> URLSessionModelTransport {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubURLProtocol.self]
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            return URLSessionModelTransport(configuration: config)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let handler: Handler? = Self.lock.withLock {
                Self.handlers.first { url.absoluteString.hasPrefix($0.key) }?.value
            }
            guard let handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
                return
            }

            switch handler(request) {
            case .redirect(let target, let statusCode):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target.absoluteString]
                )!
                var nextRequest = URLRequest(url: target)
                if let range = request.value(forHTTPHeaderField: "Range") {
                    nextRequest.setValue(range, forHTTPHeaderField: "Range")
                }
                client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)

            case .respond(let statusCode, let headers, let chunks):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)

            case .fail(let error):
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    @Test func urlSessionTransportRejectsHTTPAndUnlistedHostRedirects() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-redirect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let transport = StubURLProtocol.makeTransport()

        // 1. Redirect downgrade to http://
        let token1 = UUID().uuidString
        let prefix1 = "https://huggingface.co/apple/redirect-http-\(token1)/"
        let url1 = try #require(URL(string: "\(prefix1)weights.bin"))
        StubURLProtocol.register(prefix: prefix1) { _ in
            .redirect(to: URL(string: "http://cdn-lfs.hf.co/blob")!, statusCode: 302)
        }
        defer { StubURLProtocol.unregister(prefix: prefix1) }

        let err1 = await #expect(throws: ModelStoreError.self) {
            try await transport.download(
                url: url1,
                to: scratch.appending(path: "p1.partial"),
                expectedBytes: 16
            ) { _ in }
        }
        guard case .untrustedHost = err1 else {
            Issue.record("Expected untrustedHost for http redirect, got \(String(describing: err1))")
            return
        }

        // 2. Redirect to unlisted host
        let token2 = UUID().uuidString
        let prefix2 = "https://huggingface.co/apple/redirect-evil-\(token2)/"
        let url2 = try #require(URL(string: "\(prefix2)weights.bin"))
        StubURLProtocol.register(prefix: prefix2) { _ in
            .redirect(to: URL(string: "https://evil.example.com/weights.bin")!, statusCode: 302)
        }
        defer { StubURLProtocol.unregister(prefix: prefix2) }

        let err2 = await #expect(throws: ModelStoreError.self) {
            try await transport.download(
                url: url2,
                to: scratch.appending(path: "p2.partial"),
                expectedBytes: 16
            ) { _ in }
        }
        guard case .untrustedHost = err2 else {
            Issue.record("Expected untrustedHost for unlisted host redirect, got \(String(describing: err2))")
            return
        }
    }

    @Test func urlSessionTransportRestartsFromZeroOn200And416AndTracksDownloadedBytes() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let manifestPayload = try #require(fixture.payloads.values.first { $0.count < 100 })
        let weightsPayload = try #require(fixture.payloads.values.first { $0.count == 4096 })

        let token = UUID().uuidString
        let basePrefix = "https://huggingface.co/apple/restart-\(token)/"
        let manifestURL = "\(basePrefix)Manifest.json"
        let weightsURL = "\(basePrefix)weight.bin"

        let manifestDigest = TestFixture.sha256Hex(manifestPayload)
        let weightsDigest = TestFixture.sha256Hex(weightsPayload)
        let descriptor = ModelDescriptor(
            id: "restart-model",
            displayName: "Restart Test Model",
            features: ["test"],
            delivery: .download(.init(
                version: "1.0-test",
                components: [
                    .init(
                        name: "TinyNet",
                        packageName: "Tiny.mlpackage",
                        files: [
                            .init(relativePath: "Manifest.json", url: manifestURL,
                                  byteCount: Int64(manifestPayload.count), sha256: manifestDigest),
                            .init(relativePath: "Data/com.apple.CoreML/weights/weight.bin", url: weightsURL,
                                  byteCount: Int64(weightsPayload.count), sha256: weightsDigest),
                        ]
                    ),
                ],
                license: .init(
                    spdx: "Apache-2.0",
                    upstreamURL: "https://github.com/DepthAnything/Depth-Anything-V2",
                    noticeFile: "NOTICE.txt",
                    noticeID: "depth-anything-v2-small"
                ),
                minMacOS: "14.0",
                requiresAppleSilicon: false,
                weightClass: .light
            ))
        )

        // Pre-seed partials so both files trigger Range requests:
        // - file 0 gets HTTP 200 (server ignores Range, sends full body -> truncate & restart)
        // - file 1 gets HTTP 416 on Range request, then HTTP 200 without Range -> restart
        let downloadsDir = fixture.root.appending(path: ".downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let partial0 = downloadsDir.appending(path: "restart-model-1.0-test-TinyNet-0.partial")
        let partial1 = downloadsDir.appending(path: "restart-model-1.0-test-TinyNet-1.partial")
        try Data(repeating: 0xAA, count: 10).write(to: partial0)
        try Data(repeating: 0xBB, count: 2048).write(to: partial1)

        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var rangesByPath: [String: [String?]] = [:]
        }
        let recorder = Recorder()

        StubURLProtocol.register(prefix: basePrefix) { request in
            let url = request.url!.absoluteString
            let range = request.value(forHTTPHeaderField: "Range")
            recorder.lock.withLock {
                recorder.rangesByPath[url, default: []].append(range)
            }
            if url == manifestURL {
                return .respond(
                    statusCode: 200,
                    headers: ["Content-Length": "\(manifestPayload.count)"],
                    chunks: [manifestPayload]
                )
            } else {
                if range != nil {
                    return .respond(statusCode: 416, headers: [:], chunks: [])
                }
                return .respond(
                    statusCode: 200,
                    headers: ["Content-Length": "\(weightsPayload.count)"],
                    chunks: [Data(weightsPayload.prefix(1024)), Data(weightsPayload.dropFirst(1024))]
                )
            }
        }
        defer { StubURLProtocol.unregister(prefix: basePrefix) }

        let store = ModelStore(
            rootDirectory: fixture.root,
            manifest: [descriptor],
            transport: StubURLProtocol.makeTransport(),
            compiler: TestFixture.stubCompiler,
            freeDiskSpace: { _ in 4 * 1024 * 1024 * 1024 },
            isOffline: { false }
        )

        let result = try await store.install("restart-model")
        #expect(result.action == .installed)
        // Must count ALL bytes actually transferred after 200 and 416 restarts, not (sizeAfter - sizeBefore).
        #expect(result.downloadedBytes == Int64(manifestPayload.count + weightsPayload.count))
        let ranges = recorder.lock.withLock { recorder.rangesByPath }
        #expect(ranges[manifestURL] == ["bytes=10-"])
        #expect(ranges[weightsURL] == ["bytes=2048-", nil])
    }

    @Test func urlSessionTransportRestartsOnMissingOrWrongContentRange206() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-206-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let transport = StubURLProtocol.makeTransport()
        let payload = Data((0..<128).map { UInt8($0) })

        for (label, badHeaders) in [
            ("missing", [String: String]()),
            ("wrong-start", ["Content-Range": "bytes 0-127/128"]),
            ("malformed", ["Content-Range": "items 10-127/128"]),
        ] {
            let token = UUID().uuidString
            let prefix = "https://huggingface.co/apple/bad206-\(label)-\(token)/"
            let url = try #require(URL(string: "\(prefix)file.bin"))
            let partial = scratch.appending(path: "\(label).partial")
            try Data(repeating: 0xFF, count: 32).write(to: partial)

            final class Counter: @unchecked Sendable {
                let lock = NSLock()
                var ranges: [String?] = []
            }
            let counter = Counter()

            StubURLProtocol.register(prefix: prefix) { request in
                let range = request.value(forHTTPHeaderField: "Range")
                counter.lock.withLock { counter.ranges.append(range) }
                if range != nil {
                    return .respond(statusCode: 206, headers: badHeaders, chunks: [Data(payload.dropFirst(32))])
                }
                return .respond(statusCode: 200, headers: ["Content-Length": "\(payload.count)"], chunks: [payload])
            }
            defer { StubURLProtocol.unregister(prefix: prefix) }

            try await transport.download(url: url, to: partial, expectedBytes: Int64(payload.count)) { _ in }
            #expect(try Data(contentsOf: partial) == payload)
            #expect(counter.lock.withLock { counter.ranges } == ["bytes=32-", nil])
        }
    }

    @Test func urlSessionTransportRejectsBadLengthAndAbortsOversizeStream() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-oversize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let transport = StubURLProtocol.makeTransport()

        // 1. 200 with mismatched Content-Length rejected in didReceive response
        let p1 = "https://huggingface.co/apple/badlen200-\(UUID().uuidString)/"
        StubURLProtocol.register(prefix: p1) { _ in
            .respond(statusCode: 200, headers: ["Content-Length": "200"], chunks: [Data(repeating: 1, count: 200)])
        }
        defer { StubURLProtocol.unregister(prefix: p1) }
        let e1 = await #expect(throws: ModelStoreError.self) {
            try await transport.download(url: try #require(URL(string: "\(p1)f.bin")),
                                         to: scratch.appending(path: "1.partial"), expectedBytes: 100) { _ in }
        }
        guard case .sizeMismatch(_, _, 100, 200) = e1 else {
            Issue.record("Expected sizeMismatch(100, 200), got \(String(describing: e1))")
            return
        }

        // 2. 206 with mismatched total in Content-Range rejected in didReceive response
        let p2 = "https://huggingface.co/apple/badlen206-\(UUID().uuidString)/"
        let partial2 = scratch.appending(path: "2.partial")
        try Data(repeating: 2, count: 50).write(to: partial2)
        StubURLProtocol.register(prefix: p2) { _ in
            .respond(statusCode: 206, headers: ["Content-Range": "bytes 50-199/200"], chunks: [Data(repeating: 2, count: 150)])
        }
        defer { StubURLProtocol.unregister(prefix: p2) }
        let e2 = await #expect(throws: ModelStoreError.self) {
            try await transport.download(url: try #require(URL(string: "\(p2)f.bin")),
                                         to: partial2, expectedBytes: 100) { _ in }
        }
        guard case .sizeMismatch(_, _, 100, 200) = e2 else {
            Issue.record("Expected sizeMismatch(100, 200) for 206 total, got \(String(describing: e2))")
            return
        }

        // 3. Unknown Content-Length stream exceeding expectedBytes aborts without writing past expectedBytes
        let p3 = "https://huggingface.co/apple/oversize-stream-\(UUID().uuidString)/"
        let partial3 = scratch.appending(path: "3.partial")
        StubURLProtocol.register(prefix: p3) { _ in
            .respond(statusCode: 200, headers: [:], chunks: [Data(repeating: 3, count: 60), Data(repeating: 4, count: 60)])
        }
        defer { StubURLProtocol.unregister(prefix: p3) }
        let e3 = await #expect(throws: ModelStoreError.self) {
            try await transport.download(url: try #require(URL(string: "\(p3)f.bin")),
                                         to: partial3, expectedBytes: 100) { _ in }
        }
        guard case .sizeMismatch(_, _, 100, 120) = e3 else {
            Issue.record("Expected sizeMismatch(100, 120) on oversize stream, got \(String(describing: e3))")
            return
        }
        let writtenSize = (try? FileManager.default.attributesOfItem(atPath: partial3.path)[.size] as? NSNumber)?.int64Value ?? 0
        #expect(writtenSize <= 100)
    }

    @Test func urlSessionTransportMapsNetworkErrorsToOffline() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-offline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let transport = StubURLProtocol.makeTransport()
        for code in [
            NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorTimedOut,
            NSURLErrorNotConnectedToInternet,
            NSURLErrorDataNotAllowed,
            NSURLErrorInternationalRoamingOff,
        ] {
            let prefix = "https://huggingface.co/apple/offline-\(code)-\(UUID().uuidString)/"
            StubURLProtocol.register(prefix: prefix) { _ in
                .fail(NSError(domain: NSURLErrorDomain, code: code))
            }
            defer { StubURLProtocol.unregister(prefix: prefix) }

            let error = await #expect(throws: ModelStoreError.self) {
                try await transport.download(
                    url: try #require(URL(string: "\(prefix)file.bin")),
                    to: scratch.appending(path: "off-\(code).partial"),
                    expectedBytes: 16
                ) { _ in }
            }
            guard case .offline = error else {
                Issue.record("Expected .offline for NSURLError \(code), got \(String(describing: error))")
                return
            }
        }
    }

    // MARK: - Concurrency, cancellation, GC, integrity, symlink tests

    private actor Gate {
        private var entered = false
        private var released = false
        private var enterWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

        func markEntered() {
            entered = true
            let waiters = enterWaiters
            enterWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }

        func waitUntilEntered() async {
            if entered { return }
            await withCheckedContinuation { enterWaiters.append($0) }
        }

        func release() {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }

        func waitUntilReleased() async {
            if released { return }
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
    }

    @Test func cancelDuringCompileDoesNotInstall() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let gate = Gate()

        let store = ModelStore(
            rootDirectory: fixture.root,
            manifest: [fixture.descriptor],
            transport: transport,
            compiler: { packageURL in
                await gate.markEntered()
                await gate.waitUntilReleased()
                // Simulate a compiler that returns a compiled directory even after cancellation arrived.
                return try await TestFixture.stubCompiler(packageURL)
            },
            freeDiskSpace: { _ in 4 * 1024 * 1024 * 1024 },
            isOffline: { false }
        )

        let installTask = Task {
            try await store.install("tiny-model")
        }

        await gate.waitUntilEntered()
        installTask.cancel()
        await gate.release()

        await #expect(throws: CancellationError.self) {
            _ = try await installTask.value
        }

        // Must NOT be installed, no active.json, and staging cleaned up.
        let status = await store.status(for: "tiny-model")
        if case .installed = status {
            Issue.record("Model should not be installed after cancellation during compile")
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "tiny-model/active.json").path))
        #expect(await store.diskUsage().totalStagingBytes == 0)
    }

    @Test func concurrentInstallsAcrossTwoStoresSerializeViaPerModelLock() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        let gate = Gate()
        let transport1 = StubTransport(payloads: fixture.payloads)
        let transport2 = StubTransport(payloads: fixture.payloads)

        let store1 = ModelStore(
            rootDirectory: fixture.root,
            manifest: [fixture.descriptor],
            transport: transport1,
            compiler: { packageURL in
                await gate.markEntered()
                await gate.waitUntilReleased()
                return try await TestFixture.stubCompiler(packageURL)
            },
            freeDiskSpace: { _ in 4 * 1024 * 1024 * 1024 },
            isOffline: { false }
        )
        let store2 = ModelStore(
            rootDirectory: fixture.root,
            manifest: [fixture.descriptor],
            transport: transport2,
            compiler: TestFixture.stubCompiler,
            freeDiskSpace: { _ in 4 * 1024 * 1024 * 1024 },
            isOffline: { false }
        )

        let task1 = Task { try await store1.install("tiny-model") }
        await gate.waitUntilEntered()

        let task2 = Task { try await store2.install("tiny-model") }
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()

        let result1 = try await task1.value
        let result2 = try await task2.value

        #expect(result1.action == .installed)
        #expect(result2.action == .alreadyInstalled)
        #expect(result2.downloadedBytes == 0)
        #expect(transport1.callCount == 2)
        #expect(transport2.callCount == 0)
        #expect(try await store1.verify("tiny-model").valid)
        #expect(try await store2.verify("tiny-model").valid)
    }

    @Test func removeDuringInstallWaitsAndCleansUpAtomically() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        let gate = Gate()
        let transport = StubTransport(payloads: fixture.payloads)
        let store1 = ModelStore(
            rootDirectory: fixture.root,
            manifest: [fixture.descriptor],
            transport: transport,
            compiler: { packageURL in
                await gate.markEntered()
                await gate.waitUntilReleased()
                return try await TestFixture.stubCompiler(packageURL)
            },
            freeDiskSpace: { _ in 4 * 1024 * 1024 * 1024 },
            isOffline: { false }
        )
        let store2 = makeStore(fixture: fixture, transport: transport)

        let installTask = Task { try await store1.install("tiny-model") }
        await gate.waitUntilEntered()

        let removeTask = Task { try await store2.remove("tiny-model") }
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()

        let installResult = try await installTask.value
        let removeResult = try await removeTask.value

        #expect(installResult.action == .installed)
        #expect(removeResult.didRemove)
        #expect(removeResult.version == "1.0-test")
        #expect(removeResult.freedBytes > 0)
        #expect(await store2.status(for: "tiny-model") == .notInstalled)
        #expect(await store2.diskUsage().totalInstalledBytes == 0)
        #expect(await store2.diskUsage().totalStagingBytes == 0)
    }

    @Test func garbageCollectionSweepsOldStagingAndObsoletePartials() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        let stagingDir = fixture.root.appending(path: ".staging", directoryHint: .isDirectory)
        let downloadsDir = fixture.root.appending(path: ".downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let staleInstall = stagingDir.appending(path: "tiny-model-1.0-test-stale", directoryHint: .isDirectory)
        let staleReplaced = stagingDir.appending(path: "replaced-stale", directoryHint: .isDirectory)
        let staleRemoved = stagingDir.appending(path: "removed-stale", directoryHint: .isDirectory)
        let freshStaging = stagingDir.appending(path: "tiny-model-1.0-test-fresh", directoryHint: .isDirectory)
        for dir in [staleInstall, staleReplaced, staleRemoved, freshStaging] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0x55, count: 256).write(to: dir.appending(path: "payload.bin"))
        }

        let twoHoursAgo = Date().addingTimeInterval(-7200)
        for dir in [staleInstall, staleReplaced, staleRemoved] {
            try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: dir.path)
        }

        let obsoletePartial = downloadsDir.appending(path: "tiny-model-0.9-old-TinyNet-0.partial")
        try Data(repeating: 0x33, count: 128).write(to: obsoletePartial)

        let usageBefore = await store.diskUsage()
        #expect(usageBefore.totalStagingBytes == 4 * 256)

        _ = try await store.install("tiny-model")

        #expect(!FileManager.default.fileExists(atPath: staleInstall.path))
        #expect(!FileManager.default.fileExists(atPath: staleReplaced.path))
        #expect(!FileManager.default.fileExists(atPath: staleRemoved.path))
        #expect(FileManager.default.fileExists(atPath: freshStaging.path))
        #expect(!FileManager.default.fileExists(atPath: obsoletePartial.path))

        let usageAfter = await store.diskUsage()
        #expect(usageAfter.totalStagingBytes == 256)
    }

    @Test func stagedBytesMismatchDetectedAndPartialDeleted() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        // Tamper a partial after step-5 verification and before staging copy.
        await store.setBeforeStageHook { _, partialURL in
            if partialURL.lastPathComponent.hasSuffix("-0.partial") {
                var data = try Data(contentsOf: partialURL)
                data[0] ^= 0xFF
                try data.write(to: partialURL)
            }
        }

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .checksumMismatch = error else {
            Issue.record("Expected checksumMismatch on tampered staged bytes, got \(String(describing: error))")
            return
        }
        let partial0 = fixture.root.appending(path: ".downloads/tiny-model-1.0-test-TinyNet-0.partial")
        #expect(!FileManager.default.fileExists(atPath: partial0.path))
        #expect(await store.status(for: "tiny-model") != .installed(version: "1.0-test"))
    }

    @Test func realSymlinksInPartialAndStagingPathsAreRejected() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        let decoy = fixture.root.appending(path: "decoy.bin")
        try Data("decoy".utf8).write(to: decoy)

        // 1. Symlink at .downloads/<partial>
        let downloadsDir = fixture.root.appending(path: ".downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let symlinkPartial = downloadsDir.appending(path: "tiny-model-1.0-test-TinyNet-0.partial")
        try FileManager.default.createSymbolicLink(at: symlinkPartial, withDestinationURL: decoy)

        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)
        let partialErr = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .unsafePath = partialErr else {
            Issue.record("Expected unsafePath for symlink partial, got \(String(describing: partialErr))")
            return
        }
        #expect(partialErr?.cliErrorCode == "E_MODEL_UNSAFE_PATH")

        // 2. Symlink inside staging directory passed to copyRegularFileAndHash
        let stagingPkg = fixture.root.appending(path: "stage-pkg", directoryHint: .isDirectory)
        let outsideDir = fixture.root.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagingPkg, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: stagingPkg.appending(path: "Data"),
            withDestinationURL: outsideDir
        )

        let stageErr = #expect(throws: ModelStoreError.self) {
            _ = try ModelStore.copyRegularFileAndHash(
                from: decoy,
                into: stagingPkg,
                relativePath: "Data/weight.bin"
            )
        }
        guard case .unsafePath = stageErr else {
            Issue.record("Expected unsafePath for symlink in staging path, got \(String(describing: stageErr))")
            return
        }
        #expect(stageErr?.cliErrorCode == "E_MODEL_UNSAFE_PATH")
    }

    @Test func diskPreflightSubtractsExistingPartialBytes() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        guard case .download(let pkg) = fixture.descriptor.delivery else {
            Issue.record("Expected download package")
            return
        }
        let total = pkg.downloadBytes
        let weightsData = try #require(fixture.payloads.values.first { $0.count == 4096 })

        // Pre-seed the 4096-byte partial file.
        let downloadsDir = fixture.root.appending(path: ".downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try weightsData.write(to: downloadsDir.appending(path: "tiny-model-1.0-test-TinyNet-1.partial"))

        let requiredFull = ModelStore.requiredDiskSpace(for: total)
        let requiredWithPartial = ModelStore.requiredDiskSpace(for: total, alreadyDownloadedBytes: 4096)
        #expect(requiredWithPartial == requiredFull - 4096)

        // Provide free space strictly between requiredWithPartial and requiredFull.
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport, freeSpace: requiredWithPartial)
        let result = try await store.install("tiny-model")
        #expect(result.action == .installed)
    }

    @Test func concurrentForceReinstallNeverExposesCorruptToReader() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let writerStore = makeStore(fixture: fixture, transport: transport)
        let readerStore = makeStore(fixture: fixture, transport: StubTransport(payloads: fixture.payloads))

        let initial = try await writerStore.install("tiny-model")
        #expect(initial.action == .installed)

        let readerTask = Task {
            var observedReads = 0
            while !Task.isCancelled {
                let status = await readerStore.status(for: "tiny-model")
                #expect(status == .installed(version: "1.0-test"))
                let compiled = try await readerStore.compiledModelURL(id: "tiny-model", component: "TinyNet")
                #expect(compiled.lastPathComponent == "TinyNet.mlmodelc")
                do {
                    let verified = try await readerStore.verify("tiny-model")
                    #expect(verified.valid)
                } catch is CancellationError {
                    break
                }
                observedReads += 1
                await Task.yield()
            }
            return observedReads
        }

        var previousPath = initial.path
        for _ in 0..<5 {
            let reinstalled = try await writerStore.install("tiny-model", force: true)
            #expect(reinstalled.action == .installed)
            #expect(reinstalled.path != previousPath)
            previousPath = reinstalled.path
        }

        readerTask.cancel()
        let reads = try await readerTask.value
        #expect(reads > 0)
        #expect(try await readerStore.verify("tiny-model").valid)
    }

    @Test func legacyActivePointerWithoutDirectoryWorksAndUpgradesCleanly() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        let first = try await store.install("tiny-model")
        let modelDir = fixture.root.appending(path: "tiny-model", directoryHint: .isDirectory)
        let legacyDir = modelDir.appending(path: "1.0-test", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: first.path, to: legacyDir)

        // Write a legacy active.json without the "directory" field.
        let legacyPointerData = Data(#"{"version":"1.0-test"}"#.utf8)
        try legacyPointerData.write(to: modelDir.appending(path: "active.json"), options: .atomic)

        #expect(await store.status(for: "tiny-model") == .installed(version: "1.0-test"))
        let compiled = try await store.compiledModelURL(id: "tiny-model", component: "TinyNet")
        #expect(compiled.path.hasPrefix(legacyDir.path))
        let notice = await store.noticeURL(for: "tiny-model")
        #expect(notice == legacyDir.appending(path: "NOTICE.txt"))
        #expect(try await store.verify("tiny-model").valid)

        // Force reinstall transitions cleanly to a generation-suffixed directory and removes legacyDir.
        let upgraded = try await store.install("tiny-model", force: true)
        #expect(upgraded.path != legacyDir)
        #expect(upgraded.path.lastPathComponent.hasPrefix("1.0-test-"))
        #expect(!FileManager.default.fileExists(atPath: legacyDir.path))
        #expect(try await store.verify("tiny-model").valid)
    }

    @Test func garbageCollectionSweepsStaleOrphanedGenerationAndPreservesActive() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport)

        let installed = try await store.install("tiny-model")
        let modelDir = fixture.root.appending(path: "tiny-model", directoryHint: .isDirectory)
        let staleOrphan = modelDir.appending(path: "1.0-test-deadbeef", directoryHint: .isDirectory)
        let freshOrphan = modelDir.appending(path: "1.0-test-cafebabe", directoryHint: .isDirectory)
        for dir in [staleOrphan, freshOrphan] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0x77, count: 64).write(to: dir.appending(path: "junk.bin"))
        }
        let twoHoursAgo = Date().addingTimeInterval(-7200)
        try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: staleOrphan.path)

        // Trigger GC via install (which short-circuits as alreadyInstalled after GC).
        let second = try await store.install("tiny-model")
        #expect(second.action == .alreadyInstalled)
        #expect(!FileManager.default.fileExists(atPath: staleOrphan.path))
        #expect(FileManager.default.fileExists(atPath: freshOrphan.path))
        #expect(FileManager.default.fileExists(atPath: installed.path.path))
        #expect(try await store.verify("tiny-model").valid)
    }

    @Test func cancellingModelLockWaiterThrowsPromptlyWithoutDisturbingHolder() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        let gate = Gate()
        let store1 = ModelStore(
            rootDirectory: fixture.root,
            manifest: [fixture.descriptor],
            transport: StubTransport(payloads: fixture.payloads),
            compiler: { packageURL in
                await gate.markEntered()
                await gate.waitUntilReleased()
                return try await TestFixture.stubCompiler(packageURL)
            },
            freeDiskSpace: { _ in 4 * 1024 * 1024 * 1024 },
            isOffline: { false }
        )
        let store2 = makeStore(fixture: fixture, transport: StubTransport(payloads: fixture.payloads))
        let store3 = makeStore(fixture: fixture, transport: StubTransport(payloads: fixture.payloads))

        let holderTask = Task { try await store1.install("tiny-model") }
        await gate.waitUntilEntered()

        let cancelledWaiter = Task { try await store2.install("tiny-model") }
        try await Task.sleep(for: .milliseconds(30))

        let cancelStart = ContinuousClock.now
        cancelledWaiter.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelledWaiter.value
        }
        let cancelElapsed = cancelStart.duration(to: .now)
        #expect(cancelElapsed < .seconds(1))

        let subsequentWaiter = Task { try await store3.install("tiny-model") }
        try await Task.sleep(for: .milliseconds(30))
        await gate.release()

        let holderResult = try await holderTask.value
        let subsequentResult = try await subsequentWaiter.value
        #expect(holderResult.action == .installed)
        #expect(subsequentResult.action == .alreadyInstalled)
    }

    @Test func syncFileDescriptorThrowsOnInvalidFDAndSucceedsOnRealFileAndDirectory() throws {
        let err = #expect(throws: ModelStoreError.self) {
            try ModelStore.syncFileDescriptor(-1, label: "test")
        }
        guard case .ioFailed(let message) = err else {
            Issue.record("Expected ioFailed for invalid fd, got \(String(describing: err))")
            return
        }
        #expect(message.contains("\(EBADF)"))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-sync-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "sample.bin")
        try Data("hello".utf8).write(to: file)

        let fileFD = file.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC)
        }
        #expect(fileFD >= 0)
        defer { if fileFD >= 0 { close(fileFD) } }
        try ModelStore.syncFileDescriptor(fileFD, label: "sample.bin")

        let dirFD = dir.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        #expect(dirFD >= 0)
        defer { if dirFD >= 0 { close(dirFD) } }
        try ModelStore.syncFileDescriptor(dirFD, label: "sample-dir")
    }

    @Test func urlSessionTransportSendsIdentityAcceptEncodingAcrossInitialResumedAndRedirectedRequests() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let transport = StubURLProtocol.makeTransport()
        let payload = Data((0..<128).map { UInt8($0) })
        let token = UUID().uuidString
        let initialPrefix = "https://huggingface.co/apple/identity-\(token)/"
        let cdnPrefix = "https://cdn-lfs.hf.co/identity-\(token)/"
        let initialURL = try #require(URL(string: "\(initialPrefix)weights.bin"))
        let cdnURL = try #require(URL(string: "\(cdnPrefix)weights.bin"))

        final class HeaderRecorder: @unchecked Sendable {
            let lock = NSLock()
            var seen: [(url: String, acceptEncoding: String?, range: String?)] = []
        }
        let recorder = HeaderRecorder()

        StubURLProtocol.register(prefix: initialPrefix) { request in
            recorder.lock.withLock {
                recorder.seen.append((
                    request.url?.absoluteString ?? "",
                    request.value(forHTTPHeaderField: "Accept-Encoding"),
                    request.value(forHTTPHeaderField: "Range")
                ))
            }
            return .redirect(to: cdnURL, statusCode: 302)
        }
        StubURLProtocol.register(prefix: cdnPrefix) { request in
            let range = request.value(forHTTPHeaderField: "Range")
            recorder.lock.withLock {
                recorder.seen.append((
                    request.url?.absoluteString ?? "",
                    request.value(forHTTPHeaderField: "Accept-Encoding"),
                    range
                ))
            }
            if range == "bytes=32-" {
                return .respond(
                    statusCode: 206,
                    headers: [
                        "Content-Range": "bytes 32-127/128",
                        "Content-Length": "\(128 - 32)",
                    ],
                    chunks: [Data(payload.dropFirst(32))]
                )
            }
            return .respond(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)"],
                chunks: [payload]
            )
        }
        defer {
            StubURLProtocol.unregister(prefix: initialPrefix)
            StubURLProtocol.unregister(prefix: cdnPrefix)
        }

        // 1. Fresh request -> redirects to CDN
        let freshPartial = scratch.appending(path: "fresh.partial")
        try await transport.download(url: initialURL, to: freshPartial, expectedBytes: Int64(payload.count)) { _ in }
        #expect(try Data(contentsOf: freshPartial) == payload)

        // 2. Resumed request (Range: bytes=32-) -> redirects to CDN
        let resumedPartial = scratch.appending(path: "resumed.partial")
        try Data(payload.prefix(32)).write(to: resumedPartial)
        try await transport.download(url: initialURL, to: resumedPartial, expectedBytes: Int64(payload.count)) { _ in }
        #expect(try Data(contentsOf: resumedPartial) == payload)

        let entries = recorder.lock.withLock { recorder.seen }
        #expect(entries.count == 4)
        for entry in entries {
            #expect(entry.acceptEncoding == "identity")
        }
        #expect(entries[0].range == nil)
        #expect(entries[1].range == nil)
        #expect(entries[2].range == "bytes=32-")
        #expect(entries[3].range == "bytes=32-")
    }

    @Test func urlSessionTransportHandlesNonIdentityContentEncodingOn200And206() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-encoding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let transport = StubURLProtocol.makeTransport()
        let payload = Data((0..<128).map { UInt8($0) })

        // 1. 200 with Content-Encoding: gzip and shorter compressed Content-Length succeeds when delivered bytes match expectedBytes.
        let p200 = "https://huggingface.co/apple/gzip200-\(UUID().uuidString)/"
        StubURLProtocol.register(prefix: p200) { _ in
            .respond(
                statusCode: 200,
                headers: ["Content-Encoding": "gzip", "Content-Length": "40"],
                chunks: [payload]
            )
        }
        defer { StubURLProtocol.unregister(prefix: p200) }
        let partial200 = scratch.appending(path: "gzip200.partial")
        try await transport.download(
            url: try #require(URL(string: "\(p200)f.bin")),
            to: partial200,
            expectedBytes: Int64(payload.count)
        ) { _ in }
        #expect(try Data(contentsOf: partial200) == payload)

        // 2. 206 with Content-Encoding: gzip restarts from byte 0.
        let p206 = "https://huggingface.co/apple/gzip206-\(UUID().uuidString)/"
        let partial206 = scratch.appending(path: "gzip206.partial")
        try Data(repeating: 0xAA, count: 32).write(to: partial206)

        final class RangeRecorder: @unchecked Sendable {
            let lock = NSLock()
            var ranges: [String?] = []
        }
        let rangeRecorder = RangeRecorder()

        StubURLProtocol.register(prefix: p206) { request in
            let range = request.value(forHTTPHeaderField: "Range")
            rangeRecorder.lock.withLock { rangeRecorder.ranges.append(range) }
            if range != nil {
                return .respond(
                    statusCode: 206,
                    headers: ["Content-Range": "bytes 32-127/128", "Content-Encoding": "gzip"],
                    chunks: [Data(payload.dropFirst(32))]
                )
            }
            return .respond(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)"],
                chunks: [payload]
            )
        }
        defer { StubURLProtocol.unregister(prefix: p206) }
        try await transport.download(
            url: try #require(URL(string: "\(p206)f.bin")),
            to: partial206,
            expectedBytes: Int64(payload.count)
        ) { _ in }
        #expect(try Data(contentsOf: partial206) == payload)
        #expect(rangeRecorder.lock.withLock { rangeRecorder.ranges } == ["bytes=32-", nil])
    }

    @Test func availableDiskSpaceUsesInjectedClosure() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport, freeSpace: 123_456_789)
        let available = try await store.availableDiskSpace()
        #expect(available == 123_456_789)
    }

    @Test func appleSiliconRequirementRejectedOnNonAppleSilicon() async throws {
        let fixture = try TestFixture.make(requiresAppleSilicon: true)
        defer { fixture.cleanup() }
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(fixture: fixture, transport: transport, isAppleSilicon: false)

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        guard case .unsupportedPlatform = error else {
            Issue.record("Expected unsupportedPlatform on non-Apple Silicon, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_UNSUPPORTED")
        #expect(transport.callCount == 0)
    }

    @Test func errorDescriptionsRedactRawUserAndRootPaths() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }

        let decoy = fixture.root.appending(path: "decoy.bin")
        try Data("decoy".utf8).write(to: decoy)

        let downloadsDir = fixture.root.appending(path: ".downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let symlinkPartial = downloadsDir.appending(path: "tiny-model-1.0-test-TinyNet-0.partial")
        try FileManager.default.createSymbolicLink(at: symlinkPartial, withDestinationURL: decoy)

        let store = makeStore(fixture: fixture, transport: StubTransport(payloads: fixture.payloads))
        let partialErr = await #expect(throws: ModelStoreError.self) {
            _ = try await store.install("tiny-model")
        }
        let partialDesc = try #require(partialErr?.localizedDescription)
        #expect(!partialDesc.contains(fixture.root.path))
        #expect(!partialDesc.contains(FileManager.default.temporaryDirectory.path))
        #expect(!partialDesc.contains(FileManager.default.homeDirectoryForCurrentUser.path))
        #expect(!partialDesc.contains("/Users/"))
        #expect(partialDesc.contains(LuttyLog.redactedPath(symlinkPartial)))
        #expect(partialDesc.contains("tiny-model-1.0-test-TinyNet-0.partial#"))

        let homeFileURL = URL(fileURLWithPath: "/Users/alice/Library/Application Support/Lutty/Models/.downloads/x.partial")
        let redactedHome = ModelStore.redactedPath(homeFileURL)
        #expect(redactedHome == LuttyLog.redactedPath(homeFileURL))
        #expect(!redactedHome.contains("/Users/alice"))
        #expect(!redactedHome.contains("alice"))
        #expect(redactedHome.hasPrefix("~/…/x.partial#"))

        let directHomeChildURL = URL(fileURLWithPath: "/Users/alice/Models")
        let redactedDirectHomeChild = ModelStore.redactedPath(directHomeChildURL)
        #expect(redactedDirectHomeChild == LuttyLog.redactedPath(directHomeChildURL))
        #expect(!redactedDirectHomeChild.contains("/Users/alice"))
        #expect(!redactedDirectHomeChild.contains("alice"))
        #expect(redactedDirectHomeChild.hasPrefix("~/…/Models#"))

        let externalURL = URL(fileURLWithPath: "/Volumes/ExternalDrive/Models/x.partial")
        let redactedExternal = ModelStore.redactedPath(externalURL)
        #expect(redactedExternal == LuttyLog.redactedPath(externalURL))
        #expect(!redactedExternal.contains("ExternalDrive"))
        #expect(redactedExternal.hasPrefix("x.partial#"))
    }

    @Test func defaultAvailableDiskSpaceRejectsUnmountedVolumePath() throws {
        let missingVolume = "LuttyUnmountedVolume-\(UUID().uuidString)"
        let unmounted = URL(fileURLWithPath: "/Volumes/\(missingVolume)/Models", isDirectory: true)

        let error = #expect(throws: ModelStoreError.self) {
            _ = try ModelStore.defaultAvailableDiskSpace(at: unmounted)
        }
        guard case .ioFailed(let message) = error else {
            Issue.record("Expected ioFailed for unmounted volume path, got \(String(describing: error))")
            return
        }
        let description = try #require(error?.localizedDescription)
        #expect(description == message)
        #expect(!description.contains("/Users/"))
        #expect(!description.contains(FileManager.default.homeDirectoryForCurrentUser.path))
        #expect(!description.contains("/Volumes/"))
        #expect(!description.contains(missingVolume))
        #expect(description.contains(LuttyLog.redactedPath(unmounted)))
        #expect(description.contains("Models#"))
    }

    // MARK: - Bundled Core ML Model Policy tests

    @Test func defaultBundledModelsDirectoriesHonorsEnvOverrideAndDisable() {
        #expect(ModelStore.defaultBundledModelsDirectories(environment: ["LUTTY_BUNDLED_MODELS_DIR": "none"]).isEmpty)
        #expect(ModelStore.defaultBundledModelsDirectories(environment: ["LUTTY_BUNDLED_MODELS_DIR": "OFF"]).isEmpty)
        let custom = ModelStore.defaultBundledModelsDirectories(environment: ["LUTTY_BUNDLED_MODELS_DIR": "/tmp/lutty-custom-models"])
        #expect(custom.map(\.path) == ["/tmp/lutty-custom-models"])
    }

    @Test func bundledModelPrecedenceOfflineAndReadOnlyResolution() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        // Remove fixture.root so we can verify bundled resolution never creates or writes into rootDirectory.
        try FileManager.default.removeItem(at: fixture.root)

        let bundledRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-bundled-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundledRoot) }

        let bundledInstallDir = try stageSyntheticBundledModel(for: fixture, in: bundledRoot)
        let transport = StubTransport(payloads: fixture.payloads)
        let store = makeStore(
            fixture: fixture,
            transport: transport,
            offline: true,
            bundledModelsDirectories: [bundledRoot]
        )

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
        #expect(transport.callCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))

        // Disk usage tracks bundledBytes separately from user-installed bytes.
        let usage = await store.diskUsage()
        #expect(usage.totalBundledBytes > 0)
        #expect(usage.totalInstalledBytes == 0)
        let entry = try #require(usage.entries.first { $0.modelID == "tiny-model" })
        #expect(entry.bundledBytes > 0)
        #expect(entry.installedBytes == 0)

        // Bundled copy also takes precedence over an existing user-installed copy in rootDirectory.
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let unbundledStore = makeStore(fixture: fixture, transport: transport, offline: false, bundledModelsDirectories: [])
        _ = try await unbundledStore.install("tiny-model")
        #expect(await unbundledStore.status(for: "tiny-model") == .installed(version: "1.0-test"))

        #expect(await store.status(for: "tiny-model") == .bundled(version: "1.0-test"))
        let activeWithBoth = try await store.activeInstallation(id: "tiny-model")
        #expect(activeWithBoth.installDirectory.standardizedFileURL == bundledInstallDir.standardizedFileURL)
    }

    @Test func bundledModelVerifyDetectsTamperingMissingNoticeAndSymlinks() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let bundledRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-bundled-verify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundledRoot) }

        let installDir = try stageSyntheticBundledModel(for: fixture, in: bundledRoot)
        let store = makeStore(
            fixture: fixture,
            transport: StubTransport(payloads: fixture.payloads),
            offline: true,
            bundledModelsDirectories: [bundledRoot]
        )

        // 1. Intact bundled model passes verification.
        let ok = try await store.verify("tiny-model")
        #expect(ok.valid)
        #expect(ok.version == "1.0-test")

        // 2. Tampering with a compiled file fails with checksumMismatch.
        let weightFile = installDir.appending(path: "compiled/TinyNet.mlmodelc/Data/com.apple.CoreML/weights/weight.bin")
        let original = try Data(contentsOf: weightFile)
        var tampered = original
        tampered[0] ^= 0xFF
        try tampered.write(to: weightFile)

        let tamperError = await #expect(throws: ModelStoreError.self) {
            _ = try await store.verify("tiny-model")
        }
        guard case .checksumMismatch = tamperError else {
            Issue.record("Expected checksumMismatch on tampered bundled file, got \(String(describing: tamperError))")
            return
        }
        #expect(tamperError?.cliErrorCode == "E_MODEL_CHECKSUM")
        try original.write(to: weightFile)

        // 3. Symlink inside compiled/ is rejected with unsafePath.
        let symlinkURL = installDir.appending(path: "compiled/TinyNet.mlmodelc/evil-link")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: weightFile)
        let symlinkError = await #expect(throws: ModelStoreError.self) {
            _ = try await store.verify("tiny-model")
        }
        guard case .unsafePath = symlinkError else {
            Issue.record("Expected unsafePath for symlink in bundled tree, got \(String(describing: symlinkError))")
            return
        }
        try FileManager.default.removeItem(at: symlinkURL)

        // 4. Deleting NOTICE.txt flags status as corrupt and fails verify.
        let noticeURL = installDir.appending(path: "NOTICE.txt")
        try FileManager.default.removeItem(at: noticeURL)
        let statusAfterDelete = await store.status(for: "tiny-model")
        guard case .corrupt = statusAfterDelete else {
            Issue.record("Expected corrupt status when bundled NOTICE.txt is missing, got \(statusAfterDelete)")
            return
        }
        let noticeError = await #expect(throws: ModelStoreError.self) {
            _ = try await store.verify("tiny-model")
        }
        guard case .verificationFailed = noticeError else {
            Issue.record("Expected verificationFailed when bundled NOTICE.txt is missing, got \(String(describing: noticeError))")
            return
        }
        #expect(noticeError?.cliErrorCode == "E_MODEL_CHECKSUM")
    }

    @Test func bundledModelCannotBeRemoved() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let bundledRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-bundled-remove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundledRoot) }

        let installDir = try stageSyntheticBundledModel(for: fixture, in: bundledRoot)
        let store = makeStore(
            fixture: fixture,
            transport: StubTransport(payloads: fixture.payloads),
            offline: true,
            bundledModelsDirectories: [bundledRoot]
        )

        let error = await #expect(throws: ModelStoreError.self) {
            _ = try await store.remove("tiny-model")
        }
        guard case .notRemovable = error else {
            Issue.record("Expected notRemovable for bundled model, got \(String(describing: error))")
            return
        }
        #expect(error?.cliErrorCode == "E_MODEL_NOT_REMOVABLE")
        #expect(FileManager.default.fileExists(atPath: installDir.path))
    }

    @Test func pruneRedundantBundledDownloadsRespectsActiveLeases() async throws {
        let fixture = try TestFixture.make()
        defer { fixture.cleanup() }
        let bundledRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-bundled-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundledRoot) }

        // Install a user copy in rootDirectory and leave a stale partial file.
        let transport = StubTransport(payloads: fixture.payloads)
        let unbundledStore = makeStore(fixture: fixture, transport: transport, bundledModelsDirectories: [])
        _ = try await unbundledStore.install("tiny-model")
        let downloadsDir = fixture.root.appending(path: ".downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let stalePartial = downloadsDir.appending(path: "tiny-model-1.0-test-TinyNet-0.partial")
        try Data(repeating: 0xAA, count: 512).write(to: stalePartial)
        let siblingPrefixPartial = downloadsDir.appending(path: "tiny-model-extra-1.0-test-TinyNet-0.partial")
        try Data(repeating: 0xBB, count: 256).write(to: siblingPrefixPartial)

        // Now stage the same version in bundledRoot.
        _ = try stageSyntheticBundledModel(for: fixture, in: bundledRoot)

        final class LeaseToggle: @unchecked Sendable {
            private let lock = NSLock()
            private var leased = true
            func set(_ value: Bool) { lock.withLock { leased = value } }
            func isLeased() -> Bool { lock.withLock { leased } }
        }
        let leaseToggle = LeaseToggle()

        let bundledStore = makeStore(
            fixture: fixture,
            transport: transport,
            offline: true,
            bundledModelsDirectories: [bundledRoot],
            activeLeaseChecker: { id, _, _ in id == "tiny-model" && leaseToggle.isLeased() }
        )

        // While leased, redundant user copy MUST NOT be pruned.
        let freedWhileLeased = await bundledStore.pruneRedundantBundledDownloads()
        #expect(freedWhileLeased == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "tiny-model").path))
        #expect(FileManager.default.fileExists(atPath: stalePartial.path))

        // Once lease drops, redundant user copy and stale partial are reclaimed cleanly.
        leaseToggle.set(false)
        let freedAfterRelease = await bundledStore.pruneRedundantBundledDownloads()
        #expect(freedAfterRelease > 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "tiny-model").path))
        #expect(!FileManager.default.fileExists(atPath: stalePartial.path))
        #expect(FileManager.default.fileExists(atPath: siblingPrefixPartial.path))
        #expect(await bundledStore.diskUsage().totalInstalledBytes == 0)
        #expect(await bundledStore.status(for: "tiny-model") == .bundled(version: "1.0-test"))
        #expect((try await bundledStore.verify("tiny-model")).valid)
    }

    @Test func fetchModelsScriptEnforcesRedirectHostAllowlistAndSwiftParsing() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appending(path: "Scripts/fetch-models.sh")
        #expect(FileManager.default.fileExists(atPath: scriptURL.path))

        let pythonCheck = """
        import pathlib, urllib.request
        src = pathlib.Path(\(String(reflecting: scriptURL.path))).read_text(encoding="utf-8")
        marker = "<<'PY'\\n"
        py_body = src.split(marker, 1)[1].rsplit("\\nPY", 1)[0]
        ns = {}
        exec(compile(py_body, "fetch-models.sh", "exec"), ns)

        handler = ns["AllowlistedRedirectHandler"](max_redirects=5)

        # 1. Redirect to un-allowlisted HTTPS host MUST raise ValueError.
        req = urllib.request.Request("https://huggingface.co/apple/coreml-sam2.1-small/resolve/main/file.bin")
        req._lutty_redirect_hops = 0
        try:
            handler.redirect_request(req, None, 302, "Found", {}, "https://evil.example.com/payload.bin")
            raise AssertionError("Expected untrusted redirect host to be rejected")
        except ValueError as exc:
            assert "Untrusted host" in str(exc), str(exc)

        # 2. HTTP downgrade redirect MUST raise ValueError.
        try:
            handler.redirect_request(req, None, 302, "Found", {}, "http://cdn-lfs.hf.co/payload.bin")
            raise AssertionError("Expected non-HTTPS redirect to be rejected")
        except ValueError as exc:
            assert "Non-HTTPS" in str(exc), str(exc)

        # 3. Allowlisted redirect hop succeeds and increments hop counter.
        hop1 = handler.redirect_request(req, None, 302, "Found", {}, "https://cdn-lfs.hf.co/objects/abc")
        assert hop1 is not None and hop1.full_url == "https://cdn-lfs.hf.co/objects/abc"
        assert getattr(hop1, "_lutty_redirect_hops", 0) == 1

        # 4. Exceeding max_redirects (5) MUST raise ValueError.
        cur = req
        for i in range(5):
            cur = handler.redirect_request(cur, None, 302, "Found", {}, f"https://cdn-lfs.hf.co/hop/{i}")
        try:
            handler.redirect_request(cur, None, 302, "Found", {}, "https://cdn-lfs.hf.co/hop/too-many")
            raise AssertionError("Expected > 5 redirects to be rejected")
        except ValueError as exc:
            assert "Too many redirects" in str(exc), str(exc)

        # 5. Swift string escapes & multiline literal skipping in split_top_level.
        parse_swift_string = ns["parse_swift_string"]
        split_top_level = ns["split_top_level"]
        assert parse_swift_string(r'"it\\'s \\u{2014} ok"') == "it's \\u2014 ok"
        parts = split_top_level('a: \"\"\"hello, world\"\"\", b: "x, y"')
        assert len(parts) == 2 and parts[1] == 'b: "x, y"', parts
        print("OK")
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-I", "-c", pythonCheck]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0, "fetch-models.sh redirect test failed: \(stderr)")
        #expect(stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "OK")
    }
}
