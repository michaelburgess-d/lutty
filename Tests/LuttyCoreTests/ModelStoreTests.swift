import CryptoKit
import Foundation
import Testing
@testable import LuttyCore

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
                requiresAppleSilicon: false,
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
        extraModels: [ModelDescriptor] = []
    ) -> ModelStore {
        ModelStore(
            rootDirectory: fixture.root,
            manifest: [fixture.descriptor] + extraModels,
            transport: transport,
            compiler: TestFixture.stubCompiler,
            freeDiskSpace: { _ in freeSpace },
            isOffline: { offline }
        )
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

        let receiptURL = fixture.root.appending(path: "tiny-model/1.0-test/receipt.json")
        let receipt = try JSONDecoder().decode(ModelReceipt.self, from: Data(contentsOf: receiptURL))
        #expect(receipt.modelID == "tiny-model")
        #expect(receipt.version == "1.0-test")
        #expect(receipt.licenseSPDX == "Apache-2.0")
        #expect(receipt.fileDigests.count == 2)
        #expect(receipt.treeDigest.count == 64)

        let noticeURL = fixture.root.appending(path: "tiny-model/1.0-test/NOTICE.txt")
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
}
