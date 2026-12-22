import CoreML
import CryptoKit
import Darwin
import Foundation
import os
import LuttyFoundationTestSupport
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
        let registry = ModelLeaseRegistry()
        let store: ModelStore

        init(specs: [Spec]) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-runtime-harness-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = try Self.makeStore(specs: specs, root: root, registry: registry)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func makeUpgradedStore(specs: [Spec]) throws -> ModelStore {
            try Self.makeStore(specs: specs, root: root, registry: registry)
        }

        func makeRuntime(
            memoryGB: UInt64 = 16,
            osVersion: @escaping @Sendable () -> String = { "Version 15.1 (Build 24B83)" },
            environment: @escaping @Sendable () -> [String: String] = { [:] },
            loader: @escaping @Sendable (URL, MLModelConfiguration) async throws -> MLModel = {
                try await MLModel.load(contentsOf: $0, configuration: $1)
            }
        ) -> ModelRuntime {
            ModelRuntime(store: store, physicalMemoryBytes: memoryGB << 30, osVersionProvider: osVersion,
                         modelLoader: loader, leaseRegistry: registry, installSystemMemoryPressureSource: false,
                         environmentProvider: environment)
        }

        private static func makeStore(specs: [Spec], root: URL, registry: ModelLeaseRegistry) throws -> ModelStore {
            let compiledSource = try CompiledModelFixture.compiledURL()
            let (descriptors, payloads) = buildManifest(specs: specs)
            return ModelStore(
                rootDirectory: root,
                manifest: descriptors,
                transport: StubTransport(payloads: payloads),
                compiler: { _ in
                    let copy = root.appendingPathComponent(".compiled-\(UUID().uuidString).mlmodelc", isDirectory: true)
                    try FileManager.default.copyItem(at: compiledSource, to: copy)
                    return copy
                },
                freeDiskSpace: { _ in 8 << 30 },
                isOffline: { false },
                isAppleSilicon: { true },
                activeLeaseChecker: { registry.hasActiveLease(id: $0, version: $1, directoryName: $2) }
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

    private func waitUntilIdle(_ runtime: ModelRuntime) async throws {
        try await waitUntil { await runtime.residentSummary().allSatisfy { $0.leaseCount == 0 } }
    }

    // MARK: - Tests

    @Test func ramTierEvictionCompact8GBAndActiveLeaseProtection() async throws {
        let ids = ["heavy1", "heavy2", "medium1", "medium2", "medium3"]
        let harness = try Harness(specs: ids.map { Spec(id: $0, weightClass: $0.hasPrefix("heavy") ? .heavy : .medium) })
        for id in ids { _ = try await harness.store.install(id) }

        // Which models stay loaded as each is used in turn.
        let steps: [(memoryGB: UInt64, uses: [(id: String, resident: Set<String>)])] = [
            // Heavy or medium, not both.
            (8, [("heavy1", ["heavy1"]), ("medium1", ["medium1"])]),
            // One of each.
            (16, [("heavy1", ["heavy1"]), ("medium1", ["heavy1", "medium1"]), ("medium2", ["heavy1", "medium2"]),
                  ("heavy2", ["heavy2", "medium2"])]),
            // One heavy and two medium. The medium one not used for longest goes.
            (32, [("heavy1", ["heavy1"]), ("medium1", ["heavy1", "medium1"]), ("medium2", ["heavy1", "medium1", "medium2"]),
                  ("medium1", ["heavy1", "medium1", "medium2"]), ("medium3", ["heavy1", "medium1", "medium3"])]),
        ]
        for (memoryGB, uses) in steps {
            let runtime = harness.makeRuntime(memoryGB: memoryGB)
            for (index, use) in uses.enumerated() {
                try await runtime.acquire(id: use.id).release()
                try await waitUntilIdle(runtime)
                #expect(Set(await runtime.residentSummary().map(\.modelID)) == use.resident, "\(memoryGB) GB, use \(index)")
            }
        }

        // A model in use is never pushed out, even where both don't fit.
        let runtime = harness.makeRuntime(memoryGB: 8)
        let medium = try await runtime.acquire(id: "medium1")
        let heavy = try await runtime.acquire(id: "heavy2")
        #expect(Set(await runtime.residentSummary().map(\.modelID)) == ["medium1", "heavy2"])
        medium.release()
        heavy.release()
        try await waitUntilIdle(runtime)
        try await runtime.acquire(id: "heavy1").release()
        #expect(await runtime.residentSummary().map(\.modelID) == ["heavy1"])
    }

    @Test func computeUnitFallbackCachingAndOSVersionInvalidation() async throws {
        let harness = try Harness(specs: [Spec(id: "fb-model", weightClass: .light)])
        _ = try await harness.store.install("fb-model")

        let osVersion = OSAllocatedUnfairLock(initialState: "Version 15.1 (Build 24B83)")
        let failsOnAll = OSAllocatedUnfairLock(initialState: true)
        let tried = OSAllocatedUnfairLock<[MLComputeUnits]>(initialState: [])
        let runtime = harness.makeRuntime(osVersion: { osVersion.withLock { $0 } }, loader: { url, configuration in
            let units = configuration.computeUnits
            tried.withLock { $0.append(units) }
            if units == .all && failsOnAll.withLock({ $0 }) {
                throw NSError(domain: "TestCoreML", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated ANE compile error"])
            }
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        })

        // First load: tries .all (fails) -> falls back to .cpuAndGPU (succeeds) and caches it.
        let lease1 = try await runtime.acquire(id: "fb-model", preference: .automatic)
        #expect(lease1.computeUnits == .cpuAndGPU)
        #expect(tried.withLock { $0 } == [.all, .cpuAndGPU])
        lease1.release()
        try await waitUntilIdle(runtime)
        await runtime.evictUnused()

        // Second load on same OS version: skips .all and directly loads .cpuAndGPU.
        let lease2 = try await runtime.acquire(id: "fb-model", preference: .automatic)
        #expect(lease2.computeUnits == .cpuAndGPU)
        #expect(tried.withLock { $0 } == [.all, .cpuAndGPU, .cpuAndGPU])
        lease2.release()
        try await waitUntilIdle(runtime)
        await runtime.evictUnused()

        // OS upgrade invalidates cached compute units: tries .all again (now succeeds).
        osVersion.withLock { $0 = "Version 15.2 (Build 24C101)" }
        failsOnAll.withLock { $0 = false }
        let lease3 = try await runtime.acquire(id: "fb-model", preference: .automatic)
        #expect(lease3.computeUnits == .all)
        #expect(tried.withLock { $0 } == [.all, .cpuAndGPU, .cpuAndGPU, .all])
        lease3.release()
        try await waitUntilIdle(runtime)

        // setDefaultComputePreference evicts unused models and applies new preference.
        await runtime.setDefaultComputePreference(.cpuOnly)
        #expect(await runtime.residentSummary().isEmpty)
        let lease4 = try await runtime.acquire(id: "fb-model")
        #expect(lease4.computeUnits == .cpuOnly)
        lease4.release()
    }

    @Test func modelStoreLeaseCoordinationUpgradeRemoveAndGC() async throws {
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        let harness = try Harness(specs: [Spec(id: "coord-model", version: "1.0.0", weightClass: .heavy)])
        let oldInstall = try await harness.store.install("coord-model").path
        let runtime = harness.makeRuntime()
        let lease = try await runtime.acquire(id: "coord-model")
        #expect(lease.version == "1.0.0")

        // A model in use can't be removed.
        let removeError = await #expect(throws: ModelStoreError.self) { try await harness.store.remove("coord-model") }
        #expect(removeError == .modelInUse("coord-model"))
        #expect(removeError?.cliErrorCode == "E_MODEL_IN_USE")

        // An upgrade leaves the version in use on disk, also when a later clean-up finds it old.
        let upgradedStore = try harness.makeUpgradedStore(specs: [Spec(id: "coord-model", version: "2.0.0", weightClass: .heavy)])
        let upgrade = try await upgradedStore.install("coord-model")
        #expect(upgrade.action == .upgraded)
        #expect(exists(oldInstall))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)],
                                              ofItemAtPath: oldInstall.path)
        _ = try await upgradedStore.install("coord-model")
        #expect(exists(oldInstall))

        // Released, the old version goes, and the new one can be removed.
        lease.release()
        try await waitUntil { !exists(oldInstall) }
        #expect(exists(upgrade.path))
        #expect(try await upgradedStore.remove("coord-model").didRemove)
        #expect(await upgradedStore.status(for: "coord-model") == .notInstalled)
    }

    @Test func coalescedLoadCancellationAndImmediateReacquire() async throws {
        let harness = try Harness(specs: [Spec(id: "shared", weightClass: .heavy)])
        _ = try await harness.store.install("shared")
        let loads = OSAllocatedUnfairLock(initialState: 0)
        // Each caller asks for the environment just before it joins a load.
        let callers = OSAllocatedUnfairLock(initialState: 0)
        let countCaller: @Sendable () -> [String: String] = {
            callers.withLock { $0 += 1 }
            return [:]
        }

        // Callers that ask while a model loads share that load, and one that gives up doesn't stop it.
        let loadStarted = Gate(), finishLoad = Gate()
        let runtime = harness.makeRuntime(environment: countCaller, loader: { url, configuration in
            loads.withLock { $0 += 1 }
            loadStarted.open()
            await finishLoad.wait()
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        })
        let first = Task { try await runtime.acquire(id: "shared") }
        await loadStarted.wait()
        let others = (0..<2).map { _ in Task { try await runtime.acquire(id: "shared") } }
        try await waitUntil { callers.withLock { $0 } == 3 }
        #expect(await runtime.residentSummary().isEmpty)
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        finishLoad.open()
        let leases = try await [others[0].value, others[1].value]
        #expect(leases[0].models["Main"] != nil)
        #expect(await runtime.residentSummary().map(\.leaseCount) == [2])

        // Once loaded it is reused. Releasing a lease twice counts once.
        let reused = try await runtime.acquire(id: "shared")
        #expect(loads.withLock { $0 } == 1)
        #expect(await runtime.residentSummary().map(\.leaseCount) == [3])
        leases[0].release()
        leases[0].release()
        leases[1].release()
        #expect(runtime.hasActiveLease(id: "shared", version: "1.0.0"))
        reused.release()
        #expect(!runtime.hasActiveLease(id: "shared"))
        try await waitUntilIdle(runtime)
        #expect(await runtime.residentSummary().map(\.componentNames) == [["Main"]])

        // When everyone gives up, the next caller gets a load of its own, not the cancelled one.
        loads.withLock { $0 = 0 }
        let abandonedStarted = Gate(), abandonedCancelled = Gate(), finishAbandoned = Gate()
        let other = harness.makeRuntime(loader: { url, configuration in
            let isFirst = loads.withLock { count in
                count += 1
                return count == 1
            }
            if isFirst {
                await withTaskCancellationHandler {
                    abandonedStarted.open()
                    await finishAbandoned.wait()
                } onCancel: {
                    abandonedCancelled.open()
                }
                throw CancellationError()
            }
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        })
        let abandoned = Task { try await other.acquire(id: "shared") }
        await abandonedStarted.wait()
        abandoned.cancel()
        await #expect(throws: CancellationError.self) { _ = try await abandoned.value }
        await abandonedCancelled.wait()
        let fresh = try await other.acquire(id: "shared")
        #expect(loads.withLock { $0 } == 2)

        // The cancelled load ends without taking the new one with it.
        #expect(harness.registry.activeLeaseCount(id: "shared") == 2)
        finishAbandoned.open()
        try await waitUntil { harness.registry.activeLeaseCount(id: "shared") == 1 }
        #expect(await other.residentSummary().map(\.leaseCount) == [1])
        fresh.release()
        #expect(!other.hasActiveLease(id: "shared"))
    }
}
