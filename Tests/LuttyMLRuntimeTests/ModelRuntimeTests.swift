import CoreML
import CryptoKit
import Darwin
import Foundation
import os
import Testing
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelRuntimeTests {
    // MARK: - Minimal Valid Core ML Fixture (Zero Network / Zero Python)

    /// Compiles one tiny valid Core ML `GLMRegressor` protobuf (~70 bytes) once per test process
    /// so `ModelRuntime` tests exercise real `MLModel` instances loaded via `MLModel.load`.
    private enum CompiledModelFixture {
        private nonisolated(unsafe) static var cleanupPath: UnsafeMutablePointer<CChar>?

        private static let cachedURL: URL? = {
            do {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("lutty-runtime-fixture-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let mlmodelURL = root.appending(path: "Tiny.mlmodel")
                try buildTinyScalerMLModelData().write(to: mlmodelURL, options: .atomic)
                let compiled = try MLModel.compileModel(at: mlmodelURL)
                try? FileManager.default.removeItem(at: mlmodelURL)
                let stable = root.appending(path: "Tiny.mlmodelc", directoryHint: .isDirectory)
                try FileManager.default.moveItem(at: compiled, to: stable)
                cleanupPath = strdup(root.path)
                atexit {
                    guard let path = CompiledModelFixture.cleanupPath else { return }
                    nftw(path, { entryPath, _, _, _ in
                        if let entryPath { _ = Darwin.remove(entryPath) }
                        return 0
                    }, 16, FTW_DEPTH | FTW_PHYS)
                    free(path)
                    CompiledModelFixture.cleanupPath = nil
                }
                return stable
            } catch {
                return nil
            }
        }()

        static func compiledURL() throws -> URL {
            try #require(cachedURL, "Failed to compile tiny Core ML protobuf fixture.")
        }

        /// Builds a valid Core ML specificationVersion=1 Scaler protobuf (`double x -> double y`).
        private static func buildTinyScalerMLModelData() -> Data {
            func encodeVarint(_ value: UInt64) -> [UInt8] {
                var v = value
                var bytes: [UInt8] = []
                repeat {
                    var byte = UInt8(v & 0x7F)
                    v >>= 7
                    if v != 0 { byte |= 0x80 }
                    bytes.append(byte)
                } while v != 0
                return bytes
            }

            func encodeTag(fieldNumber: UInt64, wireType: UInt64) -> [UInt8] {
                encodeVarint((fieldNumber << 3) | wireType)
            }

            func encodeLengthDelimited(fieldNumber: UInt64, payload: [UInt8]) -> [UInt8] {
                encodeTag(fieldNumber: fieldNumber, wireType: 2) + encodeVarint(UInt64(payload.count)) + payload
            }

            func encodeDoubleFeature(name: String) -> [UInt8] {
                let nameBytes = encodeLengthDelimited(fieldNumber: 1, payload: Array(name.utf8))
                // FeatureType { DoubleFeatureType doubleType = 2; }
                let doubleType = encodeLengthDelimited(fieldNumber: 2, payload: [])
                let featureType = encodeLengthDelimited(fieldNumber: 3, payload: doubleType)
                return nameBytes + featureType
            }

            func encodeDouble(_ value: Double) -> [UInt8] {
                withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
            }

            // ModelDescription: input = [x: double], output = [y: double]
            let inputField = encodeLengthDelimited(fieldNumber: 1, payload: encodeDoubleFeature(name: "x"))
            let outputField = encodeLengthDelimited(fieldNumber: 10, payload: encodeDoubleFeature(name: "y"))
            let description = encodeLengthDelimited(fieldNumber: 2, payload: inputField + outputField)

            // Scaler (field 604): shiftValue = [0.0], scaleValue = [1.0]
            let shiftPacked = encodeLengthDelimited(fieldNumber: 1, payload: encodeDouble(0.0))
            let scalePacked = encodeLengthDelimited(fieldNumber: 2, payload: encodeDouble(1.0))
            let scaler = encodeLengthDelimited(fieldNumber: 604, payload: shiftPacked + scalePacked)

            // Model: specificationVersion = 1, description, scaler
            let specVersion = encodeTag(fieldNumber: 1, wireType: 0) + encodeVarint(1)
            return Data(specVersion + description + scaler)
        }
    }

    // MARK: - Test Store Harness

    private final class StubTransport: ModelDownloadTransport, @unchecked Sendable {
        let payloads: [String: Data]
        init(payloads: [String: Data]) { self.payloads = payloads }

        func download(
            url: URL,
            to partialURL: URL,
            expectedBytes: Int64,
            onProgress: @escaping @Sendable (ModelDownloadProgress) -> Void
        ) async throws {
            guard let data = payloads[url.absoluteString] else {
                throw ModelStoreError.downloadFailed(modelID: "", reason: "Unexpected URL \(url)")
            }
            try data.write(to: partialURL, options: .atomic)
            onProgress(ModelDownloadProgress(bytesReceived: Int64(data.count), totalBytesExpected: expectedBytes))
        }
    }

    private struct Spec {
        let id: String
        let version: String
        let weightClass: ModelWeightClass
        let components: [(name: String, computeUnits: ModelComputePreference?)]
        let defaultComputeUnits: ModelComputePreference?

        init(
            id: String,
            version: String = "1.0.0",
            weightClass: ModelWeightClass = .heavy,
            components: [(name: String, computeUnits: ModelComputePreference?)] = [("Main", nil)],
            defaultComputeUnits: ModelComputePreference? = nil
        ) {
            self.id = id
            self.version = version
            self.weightClass = weightClass
            self.components = components
            self.defaultComputeUnits = defaultComputeUnits
        }
    }

    private final class Harness {
        let root: URL
        let registry: ModelLeaseRegistry
        let store: ModelStore

        init(specs: [Spec], analysisCache: AnalysisCache? = nil) throws {
            let compiledSource = try CompiledModelFixture.compiledURL()
            let harnessRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-runtime-harness-\(UUID().uuidString)", isDirectory: true)
            root = harnessRoot
            try FileManager.default.createDirectory(at: harnessRoot, withIntermediateDirectories: true)
            registry = ModelLeaseRegistry()

            let (descriptors, payloads) = Self.buildManifest(specs: specs)
            let reg = registry
            store = ModelStore(
                rootDirectory: harnessRoot,
                manifest: descriptors,
                transport: StubTransport(payloads: payloads),
                compiler: { _ in
                    let dst = harnessRoot
                        .appendingPathComponent(".compiled-\(UUID().uuidString).mlmodelc", isDirectory: true)
                    try FileManager.default.copyItem(at: compiledSource, to: dst)
                    return dst
                },
                freeDiskSpace: { _ in 8 * 1024 * 1024 * 1024 },
                isOffline: { false },
                isAppleSilicon: { true },
                activeLeaseChecker: { id, version, dirName in
                    reg.hasActiveLease(id: id, version: version, directoryName: dirName)
                },
                analysisCache: analysisCache
            )
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func installAll(_ ids: [String]) async throws {
            for id in ids {
                _ = try await store.install(id)
            }
        }

        func makeUpgradedStore(specs: [Spec], analysisCache: AnalysisCache? = nil) throws -> ModelStore {
            let compiledSource = try CompiledModelFixture.compiledURL()
            let (descriptors, payloads) = Self.buildManifest(specs: specs)
            let reg = registry
            let harnessRoot = root
            return ModelStore(
                rootDirectory: harnessRoot,
                manifest: descriptors,
                transport: StubTransport(payloads: payloads),
                compiler: { _ in
                    let dst = harnessRoot
                        .appendingPathComponent(".compiled-\(UUID().uuidString).mlmodelc", isDirectory: true)
                    try FileManager.default.copyItem(at: compiledSource, to: dst)
                    return dst
                },
                freeDiskSpace: { _ in 8 * 1024 * 1024 * 1024 },
                isOffline: { false },
                isAppleSilicon: { true },
                activeLeaseChecker: { id, version, dirName in
                    reg.hasActiveLease(id: id, version: version, directoryName: dirName)
                },
                analysisCache: analysisCache
            )
        }

        private static func buildManifest(specs: [Spec]) -> ([ModelDescriptor], [String: Data]) {
            var descriptors: [ModelDescriptor] = []
            var payloads: [String: Data] = [:]
            let rev = String(repeating: "a", count: 40)

            for spec in specs {
                var components: [ModelDescriptor.DownloadPackage.Component] = []
                for comp in spec.components {
                    let bytes = Data("payload-\(spec.id)-\(spec.version)-\(comp.name)".utf8)
                    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                    let url = "https://huggingface.co/apple/coreml-\(spec.id)/resolve/\(rev)/\(comp.name).mlpackage/Manifest.json"
                    payloads[url] = bytes
                    components.append(.init(
                        name: comp.name,
                        packageName: "\(comp.name).mlpackage",
                        files: [.init(relativePath: "Manifest.json", url: url, byteCount: Int64(bytes.count), sha256: digest)],
                        defaultComputeUnits: comp.computeUnits
                    ))
                }
                let pkg = ModelDescriptor.DownloadPackage(
                    version: spec.version,
                    components: components,
                    license: .init(
                        spdx: "Apache-2.0",
                        upstreamURL: "https://github.com/DepthAnything/Depth-Anything-V2",
                        noticeFile: "NOTICE.txt",
                        noticeID: "depth-anything-v2-small"
                    ),
                    minMacOS: "14.0",
                    requiresAppleSilicon: false,
                    weightClass: spec.weightClass,
                    defaultComputeUnits: spec.defaultComputeUnits
                )
                descriptors.append(ModelDescriptor(
                    id: spec.id,
                    displayName: spec.id,
                    features: ["test"],
                    delivery: .download(pkg)
                ))
            }
            return (descriptors, payloads)
        }
    }

    private final class LoadRecorder: Sendable {
        struct Call: Sendable {
            let componentName: String
            let computeUnits: MLComputeUnits
        }
        private let state = OSAllocatedUnfairLock<[Call]>(initialState: [])

        func record(url: URL, units: MLComputeUnits) {
            let name = url.deletingPathExtension().lastPathComponent
            state.withLock { $0.append(Call(componentName: name, computeUnits: units)) }
        }

        var calls: [Call] { state.withLock { $0 } }
    }

    // MARK: - Tests

    @Test func loadOnDemandReuseAndIdempotentRelease() async throws {
        let harness = try Harness(specs: [Spec(id: "m1", weightClass: .heavy)])
        try await harness.installAll(["m1"])
        let recorder = LoadRecorder()

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            modelLoader: { url, config in
                recorder.record(url: url, units: config.computeUnits)
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        #expect(await runtime.residentSummary().isEmpty)
        #expect(!runtime.hasActiveLease(id: "m1"))

        let lease1 = try await runtime.acquire(id: "m1")
        #expect(lease1.modelID == "m1")
        #expect(lease1.version == "1.0.0")
        #expect(lease1.models["Main"] != nil)
        #expect(recorder.calls.count == 1)
        #expect(runtime.hasActiveLease(id: "m1", version: "1.0.0"))

        let lease2 = try await runtime.acquire(id: "m1")
        #expect(recorder.calls.count == 1) // reused resident model
        let summaryWhileLeased = await runtime.residentSummary()
        #expect(summaryWhileLeased.count == 1)
        #expect(summaryWhileLeased[0].leaseCount == 2)
        #expect(summaryWhileLeased[0].componentNames == ["Main"])

        // Idempotent release
        lease1.release()
        lease1.release()
        #expect(runtime.hasActiveLease(id: "m1"))

        lease2.release()
        #expect(!runtime.hasActiveLease(id: "m1"))

        try await waitUntil { await runtime.residentSummary().first?.leaseCount == 0 }
        let summaryAfterRelease = await runtime.residentSummary()
        #expect(summaryAfterRelease.count == 1)
        #expect(summaryAfterRelease[0].leaseCount == 0)
    }

    @Test func ramTierEvictionCompact8GBAndActiveLeaseProtection() async throws {
        let harness = try Harness(specs: [
            Spec(id: "heavy1", weightClass: .heavy),
            Spec(id: "medium1", weightClass: .medium),
            Spec(id: "heavy2", weightClass: .heavy),
        ])
        try await harness.installAll(["heavy1", "medium1", "heavy2"])

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 8 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        // Load heavy1, release it -> unleased.
        let h1 = try await runtime.acquire(id: "heavy1", weightClass: .heavy)
        h1.release()
        try await waitUntil { await runtime.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        #expect(await runtime.residentSummary().map(\.modelID) == ["heavy1"])

        // Loading medium1 on <=8 GB evicts unleased heavy1 (mutually exclusive).
        let m1 = try await runtime.acquire(id: "medium1", weightClass: .medium)
        #expect(await runtime.residentSummary().map(\.modelID) == ["medium1"])

        // While medium1 is actively LEASED, loading heavy2 MUST NOT evict medium1.
        let h2 = try await runtime.acquire(id: "heavy2", weightClass: .heavy)
        #expect(Set(await runtime.residentSummary().map(\.modelID)) == ["medium1", "heavy2"])

        // Release both; loading heavy1 now evicts both unleased medium1 & heavy2.
        m1.release()
        h2.release()
        try await waitUntil { await runtime.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        let h1Again = try await runtime.acquire(id: "heavy1", weightClass: .heavy)
        #expect(await runtime.residentSummary().map(\.modelID) == ["heavy1"])
        h1Again.release()
    }

    @Test func ramTierEviction16GBAnd32GBBudgets() async throws {
        let harness = try Harness(specs: [
            Spec(id: "heavy1", weightClass: .heavy),
            Spec(id: "heavy2", weightClass: .heavy),
            Spec(id: "med1", weightClass: .medium),
            Spec(id: "med2", weightClass: .medium),
            Spec(id: "med3", weightClass: .medium),
        ])
        try await harness.installAll(["heavy1", "heavy2", "med1", "med2", "med3"])

        // 16 GB tier: 1 heavy + 1 medium coexist; 2nd medium evicts 1st unleased medium.
        let runtime16 = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )
        let h1_16 = try await runtime16.acquire(id: "heavy1", weightClass: .heavy)
        h1_16.release()
        let m1_16 = try await runtime16.acquire(id: "med1", weightClass: .medium)
        m1_16.release()
        try await waitUntil { await runtime16.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        #expect(Set(await runtime16.residentSummary().map(\.modelID)) == ["heavy1", "med1"])

        let m2_16 = try await runtime16.acquire(id: "med2", weightClass: .medium)
        m2_16.release()
        try await waitUntil { await runtime16.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        #expect(Set(await runtime16.residentSummary().map(\.modelID)) == ["heavy1", "med2"])

        let h2_16 = try await runtime16.acquire(id: "heavy2", weightClass: .heavy)
        h2_16.release()
        try await waitUntil { await runtime16.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        #expect(Set(await runtime16.residentSummary().map(\.modelID)) == ["heavy2", "med2"])

        // 32 GB tier: 1 heavy + 2 medium coexist; 3rd medium evicts only LRU medium.
        let runtime32 = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 32 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )
        let h1_32 = try await runtime32.acquire(id: "heavy1", weightClass: .heavy)
        h1_32.release()
        let m1_32 = try await runtime32.acquire(id: "med1", weightClass: .medium)
        m1_32.release()
        try await waitUntil { await runtime32.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        try await Task.sleep(for: .milliseconds(2))
        let m2_32 = try await runtime32.acquire(id: "med2", weightClass: .medium)
        m2_32.release()
        try await waitUntil { await runtime32.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        try await Task.sleep(for: .milliseconds(2))
        // Touch med1 so med2 becomes LRU!
        let m1Touch = try await runtime32.acquire(id: "med1", weightClass: .medium)
        m1Touch.release()
        try await waitUntil { await runtime32.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        #expect(Set(await runtime32.residentSummary().map(\.modelID)) == ["heavy1", "med1", "med2"])

        let m3_32 = try await runtime32.acquire(id: "med3", weightClass: .medium)
        m3_32.release()
        try await waitUntil { await runtime32.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        // med2 (LRU) evicted; heavy1, med1, med3 remain!
        #expect(Set(await runtime32.residentSummary().map(\.modelID)) == ["heavy1", "med1", "med3"])
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(2),
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !(await condition()) {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for runtime condition.")
                throw CancellationError()
            }
            try await Task.sleep(for: pollInterval)
        }
    }

    @Test func idleTimeoutUnloadsAndCancelsOnReacquire() async throws {
        let harness = try Harness(specs: [Spec(id: "idle-model", weightClass: .heavy)])
        try await harness.installAll(["idle-model"])
        let recorder = LoadRecorder()

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            idleTimeouts: ModelRuntimeIdleTimeouts(
                light: .milliseconds(200),
                medium: .milliseconds(200),
                heavy: .milliseconds(200)
            ),
            modelLoader: { url, config in
                recorder.record(url: url, units: config.computeUnits)
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let lease1 = try await runtime.acquire(id: "idle-model")
        #expect(recorder.calls.count == 1)
        lease1.release()
        try await waitUntil { await runtime.residentSummary().first?.leaseCount == 0 }
        // Re-acquire well before 200 ms timeout expires -> cancels timer and reuses resident without reloading.
        try await Task.sleep(for: .milliseconds(25))
        let lease2 = try await runtime.acquire(id: "idle-model")
        #expect(recorder.calls.count == 1)
        // Wait past the original 200 ms window while leased to prove the cancelled timer does not evict.
        try await Task.sleep(for: .milliseconds(230))
        #expect(await runtime.residentSummary().count == 1)
        #expect(recorder.calls.count == 1)

        // Release and wait past timeout -> model unloads automatically.
        lease2.release()
        try await waitUntil { await runtime.residentSummary().isEmpty }
        #expect(await runtime.residentSummary().isEmpty)

        // Re-acquiring after idle eviction reloads from disk.
        let lease3 = try await runtime.acquire(id: "idle-model")
        #expect(recorder.calls.count == 2)
        lease3.release()
    }

    @Test func memoryPressureWarningAndCriticalHandling() async throws {
        let harness = try Harness(specs: [
            Spec(id: "leased-model", weightClass: .heavy),
            Spec(id: "idle-model", weightClass: .medium),
        ])
        try await harness.installAll(["leased-model", "idle-model"])

        let pressureEvents = OSAllocatedUnfairLock<[MemoryPressureLevel]>(initialState: [])
        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            memoryPressureHandler: { level in
                pressureEvents.withLock { $0.append(level) }
            },
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let leased = try await runtime.acquire(id: "leased-model")
        let idle = try await runtime.acquire(id: "idle-model")
        idle.release()
        try await waitUntil {
            await runtime.residentSummary().first(where: { $0.modelID == "idle-model" })?.leaseCount == 0
        }

        await runtime.handleMemoryPressure(.warning)
        #expect(await runtime.residentSummary().map(\.modelID) == ["leased-model"])
        #expect(pressureEvents.withLock { $0 }.isEmpty)

        // Re-load idle-model, release, then trigger .critical
        let idle2 = try await runtime.acquire(id: "idle-model")
        idle2.release()
        try await waitUntil {
            await runtime.residentSummary().first(where: { $0.modelID == "idle-model" })?.leaseCount == 0
        }
        await runtime.handleMemoryPressure(.critical)
        #expect(await runtime.residentSummary().map(\.modelID) == ["leased-model"])
        #expect(pressureEvents.withLock { $0 } == [.critical])

        leased.release()
    }

    @Test func computeUnitFallbackCachingAndOSVersionInvalidation() async throws {
        let harness = try Harness(specs: [Spec(id: "fb-model", weightClass: .light)])
        try await harness.installAll(["fb-model"])

        let osVersionBox = OSAllocatedUnfairLock<String>(initialState: "Version 15.1 (Build 24B83)")
        let recorder = LoadRecorder()
        let failAll = OSAllocatedUnfairLock<Bool>(initialState: true)

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            osVersionProvider: { osVersionBox.withLock { $0 } },
            modelLoader: { url, config in
                recorder.record(url: url, units: config.computeUnits)
                if config.computeUnits == .all && failAll.withLock({ $0 }) {
                    throw NSError(domain: "TestCoreML", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated ANE compile error"])
                }
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        // First load: tries .all (fails) -> falls back to .cpuAndGPU (succeeds) and caches it.
        let lease1 = try await runtime.acquire(id: "fb-model", preference: .automatic)
        #expect(lease1.computeUnits == .cpuAndGPU)
        #expect(recorder.calls.map(\.computeUnits) == [.all, .cpuAndGPU])
        lease1.release()
        try await waitUntil { await runtime.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        await runtime.evictUnused()

        // Second load on same OS version: skips .all and directly loads .cpuAndGPU.
        let lease2 = try await runtime.acquire(id: "fb-model", preference: .automatic)
        #expect(lease2.computeUnits == .cpuAndGPU)
        #expect(recorder.calls.map(\.computeUnits) == [.all, .cpuAndGPU, .cpuAndGPU])
        lease2.release()
        try await waitUntil { await runtime.residentSummary().allSatisfy { $0.leaseCount == 0 } }
        await runtime.evictUnused()

        // OS upgrade invalidates cached compute units: tries .all again (now succeeds).
        osVersionBox.withLock { $0 = "Version 15.2 (Build 24C101)" }
        failAll.withLock { $0 = false }
        let lease3 = try await runtime.acquire(id: "fb-model", preference: .automatic)
        #expect(lease3.computeUnits == .all)
        #expect(recorder.calls.map(\.computeUnits) == [.all, .cpuAndGPU, .cpuAndGPU, .all])
        lease3.release()
        try await waitUntil { await runtime.residentSummary().allSatisfy { $0.leaseCount == 0 } }

        // setDefaultComputePreference evicts unused models and applies new preference.
        await runtime.setDefaultComputePreference(.cpuOnly)
        #expect(await runtime.residentSummary().isEmpty)
        let lease4 = try await runtime.acquire(id: "fb-model")
        #expect(lease4.computeUnits == .cpuOnly)
        lease4.release()
    }

    @Test func perComponentComputeUnitsAndEnvOverride() async throws {
        let harness = try Harness(specs: [
            Spec(
                id: "multi-comp",
                weightClass: .heavy,
                components: [
                    ("Encoder", .cpuAndGPU),
                    ("Decoder", .cpuOnly),
                ]
            ),
        ])
        try await harness.installAll(["multi-comp"])

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let lease = try await runtime.acquire(id: "multi-comp", preference: .automatic)
        #expect(lease.componentComputeUnits["Encoder"] == .cpuAndGPU)
        #expect(lease.componentComputeUnits["Decoder"] == .cpuOnly)
        lease.release()

        // Env override takes precedence over per-component defaults when preference == .automatic
        let envRuntime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { ["LUTTY_ML_COMPUTE_UNITS": "cpu"] }
        )
        let envLease = try await envRuntime.acquire(id: "multi-comp", preference: .automatic)
        #expect(envLease.componentComputeUnits["Encoder"] == .cpuOnly)
        #expect(envLease.componentComputeUnits["Decoder"] == .cpuOnly)
        #expect(envLease.computeUnits == .cpuOnly)
        envLease.release()
    }

    @Test func concurrentAcquireCoalescesSingleLoad() async throws {
        let harness = try Harness(specs: [Spec(id: "coalesce-model", weightClass: .heavy)])
        try await harness.installAll(["coalesce-model"])

        let recorder = LoadRecorder()
        let loadStarted = AsyncStream<Void>.makeStream()
        let releaseLoader = AsyncStream<Void>.makeStream()

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            modelLoader: { url, config in
                recorder.record(url: url, units: config.computeUnits)
                loadStarted.continuation.yield(())
                for await _ in releaseLoader.stream { break }
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let task1 = Task { try await runtime.acquire(id: "coalesce-model") }
        // Wait until first load actually entered modelLoader
        for await _ in loadStarted.stream { break }
        let task2 = Task { try await runtime.acquire(id: "coalesce-model") }
        try await Task.sleep(for: .milliseconds(5))

        releaseLoader.continuation.yield(())
        releaseLoader.continuation.finish()

        let (lease1, lease2) = try await (task1.value, task2.value)
        #expect(recorder.calls.count == 1)
        #expect(await runtime.residentSummary().first?.leaseCount == 2)
        lease1.release()
        lease2.release()
    }

    @Test func modelStoreLeaseCoordinationUpgradeRemoveAndGC() async throws {
        let harness = try Harness(specs: [Spec(id: "coord-model", version: "1.0.0", weightClass: .heavy)])
        let install1 = try await harness.store.install("coord-model")
        let v1Dir = install1.path

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let v1Lease = try await runtime.acquire(id: "coord-model")
        #expect(v1Lease.version == "1.0.0")

        // 1. remove() while leased must throw ModelStoreError.modelInUse
        let removeError = await #expect(throws: ModelStoreError.self) {
            _ = try await harness.store.remove("coord-model")
        }
        #expect(removeError == .modelInUse("coord-model"))
        #expect(removeError?.cliErrorCode == "E_MODEL_IN_USE")

        // 2. Upgrade to 2.0.0 while v1 is leased must preserve v1 directory on disk!
        let upgradedStore = try harness.makeUpgradedStore(specs: [
            Spec(id: "coord-model", version: "2.0.0", weightClass: .heavy),
        ])
        let install2 = try await upgradedStore.install("coord-model")
        #expect(install2.action == .upgraded)
        #expect(FileManager.default.fileExists(atPath: v1Dir.path))
        #expect(FileManager.default.fileExists(atPath: install2.path.path))

        // 3. Even if v1 directory is backdated > 1 hour, GC must NOT sweep it while leased.
        let oldDate = Date(timeIntervalSinceNow: -7200)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: v1Dir.path)
        _ = try await upgradedStore.install("coord-model") // triggers GC inside install
        #expect(FileManager.default.fileExists(atPath: v1Dir.path))

        // 4. Release v1 lease -> automatic deferred prune on ModelRuntime removes v1 dir!
        v1Lease.release()
        try await waitUntil { !FileManager.default.fileExists(atPath: v1Dir.path) }
        #expect(!FileManager.default.fileExists(atPath: v1Dir.path))
        #expect(FileManager.default.fileExists(atPath: install2.path.path))

        // 5. Now unleased, remove() succeeds!
        let removed = try await upgradedStore.remove("coord-model")
        #expect(removed.didRemove)
        #expect(await upgradedStore.status(for: "coord-model") == .notInstalled)
    }

    @Test func coalescedLoadCancellationAndImmediateReacquire() async throws {
        let harness = try Harness(specs: [Spec(id: "cancel-coalesce", weightClass: .heavy)])
        try await harness.installAll(["cancel-coalesce"])

        // Part 1: Cancel 1 of 2 coalesced waiters -> load succeeds for waiter 2.
        let recorder1 = LoadRecorder()
        let started1 = AsyncStream<Void>.makeStream()
        let release1 = AsyncStream<Void>.makeStream()

        let runtime1 = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            modelLoader: { url, config in
                recorder1.record(url: url, units: config.computeUnits)
                started1.continuation.yield(())
                for await _ in release1.stream { break }
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let w1 = Task { try await runtime1.acquire(id: "cancel-coalesce") }
        for await _ in started1.stream { break }
        let w2 = Task { try await runtime1.acquire(id: "cancel-coalesce") }
        try await Task.sleep(for: .milliseconds(5))

        w1.cancel()
        await #expect(throws: CancellationError.self) { _ = try await w1.value }

        release1.continuation.yield(())
        release1.continuation.finish()
        let lease2 = try await w2.value
        #expect(recorder1.calls.count == 1)
        #expect(await runtime1.residentSummary().first?.leaseCount == 1)
        lease2.release()
        try await waitUntil { await runtime1.residentSummary().first?.leaseCount == 0 }
        await runtime1.evictUnused()

        // Part 2: Cancel ALL waiters while loader is blocked, then immediately re-acquire ->
        // new caller starts a fresh load and succeeds without attaching to the cancelled load.
        let callIndex = OSAllocatedUnfairLock<Int>(initialState: 0)
        let firstLoadEntered = AsyncStream<Void>.makeStream()
        let releaseFirstLoad = AsyncStream<Void>.makeStream()

        let runtime2 = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            modelLoader: { url, config in
                let idx = callIndex.withLock { c -> Int in
                    c += 1
                    return c
                }
                if idx == 1 {
                    firstLoadEntered.continuation.yield(())
                    // Stay blocked even after cancellation until test explicitly releases.
                    for await _ in releaseFirstLoad.stream { break }
                    throw CancellationError()
                }
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        let doomed = Task { try await runtime2.acquire(id: "cancel-coalesce") }
        for await _ in firstLoadEntered.stream { break }
        doomed.cancel()
        await #expect(throws: CancellationError.self) { _ = try await doomed.value }
        // Give the actor a turn to run cancelLoadWaiter while the first loader is still blocked.
        try await Task.sleep(for: .milliseconds(5))

        let freshLease = try await runtime2.acquire(id: "cancel-coalesce")
        #expect(callIndex.withLock { $0 } == 2)
        #expect(freshLease.modelID == "cancel-coalesce")

        // Now release the stale cancelled first loader and verify it does not corrupt state or leak leases.
        releaseFirstLoad.continuation.yield(())
        releaseFirstLoad.continuation.finish()
        try await Task.sleep(for: .milliseconds(5))
        #expect(await runtime2.residentSummary().first?.leaseCount == 1)

        freshLease.release()
        try await waitUntil { !runtime2.hasActiveLease(id: "cancel-coalesce") }
        try await waitUntil { await runtime2.residentSummary().first?.leaseCount == 0 }
    }

    @Test func computeUnitCacheIsolationAndMemoryPressureRecovery() async throws {
        let harness = try Harness(specs: [
            Spec(id: "iso-model", weightClass: .light),
            Spec(id: "idle-mem", weightClass: .medium),
        ])
        try await harness.installAll(["iso-model", "idle-mem"])

        let recorder = LoadRecorder()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let runtime = ModelRuntime(
            store: harness.store,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            modelLoader: { url, config in
                recorder.record(url: url, units: config.computeUnits)
                return try await MLModel.load(contentsOf: url, configuration: config)
            },
            leaseRegistry: harness.registry,
            memoryPressureHandler: { level in
                await scheduler.setMemoryPressureCritical(level == .critical)
            },
            installSystemMemoryPressureSource: false,
            environmentProvider: { [:] }
        )

        // 1. Acquire with .cpuOnly must NOT poison subsequent .automatic acquire from trying .all.
        let cpuLease = try await runtime.acquire(id: "iso-model", preference: .cpuOnly)
        #expect(cpuLease.computeUnits == .cpuOnly)
        #expect(await runtime.cachedComputeUnits(modelID: "iso-model", version: "1.0.0", component: "Main", preference: .cpuOnly) == .cpuOnly)
        #expect(await runtime.cachedComputeUnits(modelID: "iso-model", version: "1.0.0", component: "Main", preference: .automatic) == nil)
        cpuLease.release()
        try await waitUntil { await runtime.residentSummary().first?.leaseCount == 0 }
        await runtime.evictUnused()

        let autoLease = try await runtime.acquire(id: "iso-model", preference: .automatic)
        #expect(autoLease.computeUnits == .all)
        #expect(recorder.calls.map(\.computeUnits) == [.cpuOnly, .all])
        #expect(await runtime.cachedComputeUnits(modelID: "iso-model", version: "1.0.0", component: "Main") == .all)
        autoLease.release()

        // 2. Deliver .critical -> pauses background scheduler job; deliver .normal -> resumes job & does NOT evict unleased models.
        let sourceURL = harness.root.appending(path: "clip.mov")
        try Data("clip".utf8).write(to: sourceURL)
        let fp = try #require(SourceFingerprint(sourceURL))
        let key = try AnalysisCacheKey(
            source: fp,
            featureID: "test.mem",
            modelID: "iso-model",
            modelVersion: "1.0.0",
            parameters: ["k": 1],
            schemaVersion: 1
        )
        let bgReq = AnalysisJobRequest(
            cacheKey: key,
            title: "mem-recovery",
            featureID: "test.mem",
            sourceURL: sourceURL,
            modelID: "iso-model",
            weightClass: .light,
            priority: .background
        )

        await runtime.handleMemoryPressure(.critical)
        let bgTask = Task { try await scheduler.submit(bgReq) { _ in "resumed-after-normal" } }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.memoryPressure) }

        // Keep an unleased model resident before delivering .normal to prove .normal does NOT call evictUnused().
        let idleLease = try await runtime.acquire(id: "idle-mem")
        idleLease.release()
        try await waitUntil {
            await runtime.residentSummary().first(where: { $0.modelID == "idle-mem" })?.leaseCount == 0
        }

        await runtime.handleMemoryPressure(.normal)
        #expect(await runtime.residentSummary().contains { $0.modelID == "idle-mem" })
        #expect(try await bgTask.value == "resumed-after-normal")
    }

    @Test func modelStoreUpgradeInvalidatesSupersededCacheEntries() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-model-upgrade-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let cacheDir = cacheRoot.appending(path: "cache", directoryHint: .isDirectory)
        let sourceURL = cacheRoot.appending(path: "source.mov")
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: sourceURL)
        let cache = AnalysisCache(directory: cacheDir)
        let fp = try #require(SourceFingerprint(sourceURL))

        let harness = try Harness(
            specs: [Spec(id: "upgrade-model", version: "1.0.0", weightClass: .heavy)],
            analysisCache: cache
        )
        _ = try await harness.store.install("upgrade-model")

        let keyV1 = try AnalysisCacheKey(
            source: fp, featureID: "depth", modelID: "upgrade-model", modelVersion: "1.0.0",
            parameters: ["p": 1], schemaVersion: 1
        )
        let keyV2 = try AnalysisCacheKey(
            source: fp, featureID: "depth", modelID: "upgrade-model", modelVersion: "2.0.0",
            parameters: ["p": 1], schemaVersion: 1
        )
        let keyOther = try AnalysisCacheKey(
            source: fp, featureID: "masks", modelID: "other-model", modelVersion: "1.0.0",
            parameters: ["p": 1], schemaVersion: 1
        )
        try cache.put(Data(repeating: 0x11, count: 70_000), for: keyV1)
        try cache.put(Data(repeating: 0x22, count: 16), for: keyV2)
        try cache.put(Data(repeating: 0x33, count: 16), for: keyOther)

        let upgradedStore = try harness.makeUpgradedStore(
            specs: [Spec(id: "upgrade-model", version: "2.0.0", weightClass: .heavy)],
            analysisCache: cache
        )
        let result = try await upgradedStore.install("upgrade-model")
        #expect(result.action == .upgraded)

        let hits = try cache.get([keyV1, keyV2, keyOther]).hits
        #expect(hits[keyV1] == nil)
        #expect(hits[keyV2] == Data(repeating: 0x22, count: 16))
        #expect(hits[keyOther] == Data(repeating: 0x33, count: 16))
    }
}
