import Foundation
import LuttyFoundation
import os
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FoundationPrimitivesTests {
    @Test("LuttyPluginRegistry registers, queries capabilities, and topologically validates dependencies")
    func pluginRegistryTopologicalValidation() throws {
        let registry = LuttyPluginRegistry()
        let base = LuttyPluginDescriptor(
            id: "lutty.plugin.test.base",
            displayName: "Base",
            summary: "Base test plugin.",
            capabilities: [.settingsGroup]
        )
        let dependent = LuttyPluginDescriptor(
            id: "lutty.plugin.test.dependent",
            displayName: "Dependent",
            summary: "Depends on base.",
            capabilities: [.cliCommands, .stageCanvas],
            dependsOn: [base.id]
        )

        // Register dependent first to verify topological sort puts dependencies before dependents.
        try registry.register(dependent)
        try registry.register(base)

        let ordered = try registry.validateDependencies()
        #expect(ordered.map(\.id) == [base.id, dependent.id])
        #expect(registry.plugins(with: .cliCommands).map(\.id) == [dependent.id])
        #expect(registry.descriptor(for: base.id) == base)

        // Duplicate registration fails loudly.
        #expect(throws: LuttyPluginRegistryError.duplicatePluginID(base.id)) {
            try registry.register(base)
        }
    }

    @Test("LuttyPluginRegistry rejects missing dependencies and cycles")
    func pluginRegistryDetectsMissingAndCycles() throws {
        let missingRegistry = LuttyPluginRegistry()
        let orphan = LuttyPluginDescriptor(
            id: "lutty.plugin.test.orphan",
            displayName: "Orphan",
            summary: "Missing dependency.",
            capabilities: [],
            dependsOn: ["lutty.plugin.test.absent"]
        )
        try missingRegistry.register(orphan)
        #expect(throws: LuttyPluginRegistryError.missingDependency(
            plugin: orphan.id,
            dependency: "lutty.plugin.test.absent"
        )) {
            try missingRegistry.validateDependencies()
        }

        let cycleRegistry = LuttyPluginRegistry()
        let a = LuttyPluginDescriptor(
            id: "lutty.plugin.test.a",
            displayName: "A",
            summary: "A",
            capabilities: [],
            dependsOn: ["lutty.plugin.test.b"]
        )
        let b = LuttyPluginDescriptor(
            id: "lutty.plugin.test.b",
            displayName: "B",
            summary: "B",
            capabilities: [],
            dependsOn: ["lutty.plugin.test.a"]
        )
        try cycleRegistry.register(a)
        try cycleRegistry.register(b)
        #expect(throws: LuttyPluginRegistryError.self) {
            try cycleRegistry.validateDependencies()
        }
    }

    @Test("SingleFlightGroup coalesces concurrent callers and cancels only the cancelled waiter")
    func singleFlightPerWaiterCancellation() async throws {
        let group = SingleFlightGroup<String, Int>()
        let invocations = OSAllocatedUnfairLock(initialState: 0)
        let joinedCount = OSAllocatedUnfairLock(initialState: 0)
        let callerAEntered = CancellableContinuationGate<Void>()
        let callerBJoined = CancellableContinuationGate<Void>()
        let releaseGate = CancellableContinuationGate<Void>()

        let callerA = Task<Int, any Error> {
            try await group.run(
                key: "shared",
                makeContext: { () },
                onJoin: { _, _ in
                    let count = joinedCount.withLock { c -> Int in c += 1; return c }
                    if count == 1 { callerAEntered.resolve(.success(())) }
                },
                onLeave: { _, _ in },
                operation: { _ in
                    invocations.withLock { $0 += 1 }
                    try await releaseGate.wait()
                    return 42
                }
            )
        }
        try await callerAEntered.wait()

        let callerB = Task<Int, any Error> {
            try await group.run(
                key: "shared",
                makeContext: { () },
                onJoin: { _, _ in
                    let count = joinedCount.withLock { c -> Int in c += 1; return c }
                    if count == 2 { callerBJoined.resolve(.success(())) }
                },
                onLeave: { _, _ in },
                operation: { _ in
                    invocations.withLock { $0 += 1 }
                    return 99
                }
            )
        }
        try await callerBJoined.wait()

        // Cancel Caller A while Caller B is still waiting; Caller A must fail immediately
        // without cancelling the shared underlying flight for Caller B.
        callerA.cancel()
        do {
            _ = try await callerA.value
            Issue.record("Expected Caller A to throw CancellationError")
        } catch is CancellationError {
            // expected
        }

        releaseGate.resolve(.success(()))
        let resultB = try await callerB.value
        #expect(resultB == 42)
        #expect(invocations.withLock { $0 } == 1)
    }

    @Test("SingleFlightGroup startOrJoin(coalesce: false) atomically supersedes prior flights")
    func singleFlightSupersedeCancelsPrior() async throws {
        let group = SingleFlightGroup<String, String>()
        let gate1 = CancellableContinuationGate<Void>()

        let flight1 = try group.startOrJoin(
            key: "k",
            coalesce: false,
            makeContext: { () },
            onJoin: { _, _ in },
            onLeave: { _, _ in },
            operation: { _ in
                try await gate1.wait()
                return "first"
            }
        )
        let flight2 = try group.startOrJoin(
            key: "k",
            coalesce: false,
            makeContext: { () },
            onJoin: { _, _ in },
            onLeave: { _, _ in },
            operation: { _ in
                return "second"
            }
        )

        do {
            _ = try await group.awaitFlight(flight1)
            Issue.record("Expected superseded flight1 to throw CancellationError")
        } catch is CancellationError {
            // expected
        }
        let value2 = try await group.awaitFlight(flight2)
        #expect(value2 == "second")
    }

    @Test("POSIXFileLock, FileStatIdentity, SHA256Hex, and DeterministicFNV1a work cleanly")
    func posixLockAndHashingPrimitives() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-foundation") { dir in
            let lockURL = dir.appendingPathComponent(".store.lock")
            let lockedValue = try POSIXFileLock.withExclusiveLock(at: lockURL, timeout: .seconds(2)) {
                "ok"
            }
            #expect(lockedValue == "ok")

            let fileURL = dir.appendingPathComponent("sample.txt")
            try Data("hello".utf8).write(to: fileURL)
            let id1 = FileStatIdentity.stat(at: fileURL)
            #expect(id1 != nil)
            #expect(id1?.size == 5)

            let hex = SHA256Hex.encode(Data([0x00, 0x0a, 0xff]))
            #expect(hex == "000aff")

            let uuidA = DeterministicFNV1a.uuid(for: "lutty-test", seed2: 0x517cc1b727220a95, salt2: 0x3b)
            let uuidB = DeterministicFNV1a.uuid(for: "lutty-test", seed2: 0x517cc1b727220a95, salt2: 0x3b)
            #expect(uuidA == uuidB)
        }
    }
}
