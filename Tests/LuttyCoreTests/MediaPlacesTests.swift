import CoreLocation
import Foundation
#if canImport(MapKit)
import MapKit
#endif
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaPlacesTests {
    // MARK: - Nearest Saved Name & Group Place Labels

    @Test func lookupServiceReplaceClearAndDisablePreservePersistenceInvariants() async throws {
        let sanDiego = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let la = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let resolver = StubPlaceNameResolver(responses: [
            sanDiego: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
            la: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
        ])
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: false, requestInterval: .zero),
            resolver: resolver,
            sleep: { _ in }
        )

        // Replacing saved names populates persisted storage while disabled lookup still issues zero requests.
        let loaded = MediaPlaces.SavedNames(["32.66,-117.33": "San Diego"])
        await service.replaceSavedNames(loaded)
        #expect(await service.persistedSavedNames() == ["32.660,-117.330": "San Diego"])

        let disabledReport = try await service.resolve([sanDiego, la])
        #expect(disabledReport.requestsAttempted == 0)
        #expect(await resolver.requestedCoordinates().isEmpty)
        #expect(disabledReport.entries.map(\.status) == [.cached("San Diego"), .skippedDisabled])

        // Enabling resolves only uncached coordinates, then clearing yields nil persisted dictionary.
        await service.setEnabled(true)
        let enabledReport = try await service.resolve([sanDiego, la])
        #expect(enabledReport.requestsAttempted == 1)
        #expect(await resolver.requestedCoordinates() == [la])
        #expect(await service.persistedSavedNames() == [
            "32.660,-117.330": "San Diego",
            "34.052,-118.244": "Los Angeles",
        ])

        await service.clearSavedNames()
        #expect(await service.persistedSavedNames() == nil)
        await service.setEnabled(false)
        let afterDisableAndClear = try await service.resolve([sanDiego, la])
        #expect(afterDisableAndClear.requestsAttempted == 0)
        #expect(afterDisableAndClear.entries.map(\.status) == [.skippedDisabled, .skippedDisabled])
    }

    // MARK: - Opt-In Default Disabled, One Request Per Cluster, Cache Reuse & Clear

    @Test func lookupIsDisabledByDefaultAndNeverCallsResolver() async throws {
        let resolver = StubPlaceNameResolver()
        let sleeps = SleepRecorder()
        let sanDiego = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let la = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))

        var initialSaved = MediaPlaces.SavedNames()
        initialSaved.setName("San Diego", for: sanDiego)

        // Default configuration is disabled even when a resolver is passed.
        let service = MediaPlaces.LookupService(
            savedNames: initialSaved,
            resolver: resolver,
            sleep: { await sleeps.record($0) }
        )
        #expect(await service.configuration.isEnabled == false)

        let report = try await service.resolve([sanDiego, la])
        #expect(report.requestsAttempted == 0)
        #expect(await resolver.requestedCoordinates().isEmpty)
        #expect(await sleeps.durations().isEmpty)
        #expect(report.entries == [
            MediaPlaces.ResolutionEntry(coordinate: sanDiego, status: .cached("San Diego"), displayName: "San Diego"),
            MediaPlaces.ResolutionEntry(coordinate: la, status: .skippedDisabled, displayName: "34.05° N, 118.24° W"),
        ])
    }

    @Test func resolvesOneRoundedRequestPerClusterReusesSavedNamesAndSupportsClear() async throws {
        let sanDiegoItems = [
            locatedItem("/sd1.mov", latitude: 32.71512, longitude: -117.16114),
            locatedItem("/sd2.mov", latitude: 32.71588, longitude: -117.16186),
            locatedItem("/sd3.mov", latitude: 32.71601, longitude: -117.16201),
        ]
        let laItems = [
            locatedItem("/la1.mov", latitude: 34.05223, longitude: -118.24368),
            locatedItem("/la2.mov", latitude: 34.05291, longitude: -118.24312),
        ]
        let unlocated = MediaGrouping.Item(url: URL(fileURLWithPath: "/no-gps.mov"))
        let allItems = sanDiegoItems + [unlocated] + laItems

        let expectedClusters = MediaPlaces.cluster(allItems) { MediaPlaces.Coordinate($0.metadata) }
        #expect(expectedClusters.count == 2)
        let firstCenter = expectedClusters[0].center
        let secondCenter = expectedClusters[1].center

        let resolver = StubPlaceNameResolver(responses: [
            firstCenter: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
            secondCenter: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
        ])
        let sleeps = SleepRecorder()
        let updates = UpdateRecorder()

        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .seconds(1),
                initialRetryDelay: .seconds(2),
                maxRetryDelay: .seconds(8),
                backoffMultiplier: 2,
                maxRetries: 2
            ),
            resolver: resolver,
            sleep: { await sleeps.record($0) }
        )

        let firstRun = try await service.resolve(allItems) { coord, name in
            await updates.record(coord, name)
        }
        #expect(firstRun.requestsAttempted == 2)
        #expect(await resolver.requestedCoordinates() == [firstCenter, secondCenter])
        // No sleep before the first request; one pacing interval before the second.
        #expect(await sleeps.durations() == [.seconds(1)])
        #expect(await updates.entries() == [
            RecordedUpdate(coordinate: firstCenter, name: "San Diego"),
            RecordedUpdate(coordinate: secondCenter, name: "Los Angeles"),
        ])
        #expect(firstRun.savedNames.name(for: firstCenter) == "San Diego")
        #expect(firstRun.savedNames.name(for: secondCenter) == "Los Angeles")

        // Local summary helper reuses saved names and exposes clip counts without network calls.
        let summaries = MediaPlaces.places(for: allItems, savedNames: firstRun.savedNames)
        #expect(summaries.map(\.center) == [firstCenter, secondCenter])
        #expect(summaries.map(\.savedName) == ["San Diego", "Los Angeles"])
        #expect(summaries.map(\.displayName) == ["San Diego", "Los Angeles"])
        #expect(summaries.map(\.count) == [3, 2])

        // Second run reuses saved names with zero resolver calls and zero sleeps.
        let secondRun = try await service.resolve(allItems)
        #expect(secondRun.requestsAttempted == 0)
        #expect(await resolver.requestedCoordinates().count == 2)
        #expect(await sleeps.durations() == [.seconds(1)])
        #expect(secondRun.entries.map(\.status) == [.cached("San Diego"), .cached("Los Angeles")])

        // Clearing saved names removes persisted values and forces re-resolution on the next run.
        await service.clearSavedNames()
        #expect(await service.persistedSavedNames() == nil)
        await resolver.enqueue(firstCenter, .success(MediaPlaces.Placemark(locality: "San Diego")))
        await resolver.enqueue(secondCenter, .success(MediaPlaces.Placemark(locality: "Los Angeles")))

        let afterClear = try await service.resolve([firstCenter, secondCenter])
        #expect(afterClear.requestsAttempted == 2)
        #expect(afterClear.entries.map(\.status) == [.resolved("San Diego"), .resolved("Los Angeles")])
    }

    // MARK: - Serial Pacing, Retry & Exponential Backoff

    @Test func clearingSavedNamesDuringInFlightLookupDoesNotRepopulateCache() async throws {
        let coord = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let gate = AsyncGate()
        let resolver = StubPlaceNameResolver(
            responses: [coord: [.success(MediaPlaces.Placemark(locality: "San Diego"))]],
            gate: gate
        )
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .zero),
            resolver: resolver,
            sleep: { _ in }
        )

        let lookupTask = Task {
            try await service.resolve([coord])
        }

        await gate.waitUntilEntered()
        await service.clearSavedNames()
        await gate.release()

        let report = try await lookupTask.value
        #expect(report.entries == [
            MediaPlaces.ResolutionEntry(
                coordinate: coord,
                status: .invalidated,
                displayName: MediaPlaces.coordinateFallback(coord)
            ),
        ])
        #expect(await service.persistedSavedNames() == nil)
    }

    @Test func clearingSavedNamesInvalidatesRemainingActiveBatchAndQueuedBatches() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let coordC = try #require(MediaPlaces.RoundedCoordinate(latitude: 37.775, longitude: -122.419))
        let gate = AsyncGate()
        let updates = UpdateRecorder()
        let resolver = StubPlaceNameResolver(
            responses: [
                coordA: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
                coordB: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
                coordC: [.success(MediaPlaces.Placemark(locality: "San Francisco"))],
            ],
            gate: gate
        )
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .zero),
            resolver: resolver,
            sleep: { _ in }
        )

        let activeTask = Task {
            try await service.resolve([coordA, coordB]) { coord, name in
                await updates.record(coord, name)
            }
        }
        await gate.waitUntilEntered()

        let queuedTask = Task {
            try await service.resolve([coordC]) { coord, name in
                await updates.record(coord, name)
            }
        }
        while await service.pendingWaiterCount == 0 {
            await Task.yield()
        }

        await service.clearSavedNames()

        // Queued batch must be invalidated immediately without waiting for the active request.
        let queuedReport = try await queuedTask.value
        #expect(queuedReport.requestsAttempted == 0)
        #expect(queuedReport.entries == [
            MediaPlaces.ResolutionEntry(
                coordinate: coordC,
                status: .invalidated,
                displayName: MediaPlaces.coordinateFallback(coordC)
            ),
        ])

        await gate.release()

        let activeReport = try await activeTask.value
        #expect(activeReport.requestsAttempted == 1)
        #expect(activeReport.entries == [
            MediaPlaces.ResolutionEntry(
                coordinate: coordA,
                status: .invalidated,
                displayName: MediaPlaces.coordinateFallback(coordA)
            ),
            MediaPlaces.ResolutionEntry(
                coordinate: coordB,
                status: .invalidated,
                displayName: MediaPlaces.coordinateFallback(coordB)
            ),
        ])
        #expect(await resolver.requestedCoordinates() == [coordA])
        #expect(await service.persistedSavedNames() == nil)
        #expect(await updates.entries().isEmpty)

        // A fresh batch started after clearSavedNames() runs normally.
        let freshReport = try await service.resolve([coordB])
        #expect(freshReport.requestsAttempted == 1)
        #expect(freshReport.entries == [
            MediaPlaces.ResolutionEntry(coordinate: coordB, status: .resolved("Los Angeles"), displayName: "Los Angeles"),
        ])
        #expect(await service.savedName(for: coordB) == "Los Angeles")
    }

    @Test func disablingAndReenablingInvalidatesActiveAndQueuedBatches() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let coordC = try #require(MediaPlaces.RoundedCoordinate(latitude: 37.775, longitude: -122.419))
        let gate = AsyncGate()
        let updates = UpdateRecorder()
        let resolver = StubPlaceNameResolver(
            responses: [
                coordA: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
                coordB: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
                coordC: [.success(MediaPlaces.Placemark(locality: "San Francisco"))],
            ],
            gate: gate
        )
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .zero),
            resolver: resolver,
            sleep: { _ in }
        )

        let activeTask = Task {
            try await service.resolve([coordA, coordB]) { coord, name in
                await updates.record(coord, name)
            }
        }
        await gate.waitUntilEntered()

        let queuedTask = Task {
            try await service.resolve([coordC]) { coord, name in
                await updates.record(coord, name)
            }
        }
        while await service.pendingWaiterCount == 0 {
            await Task.yield()
        }

        // Disable then immediately re-enable: previously active and queued batches must stay invalidated.
        await service.setEnabled(false)
        await service.setEnabled(true)

        let queuedReport = try await queuedTask.value
        #expect(queuedReport.requestsAttempted == 0)
        #expect(queuedReport.entries == [
            MediaPlaces.ResolutionEntry(
                coordinate: coordC,
                status: .skippedDisabled,
                displayName: MediaPlaces.coordinateFallback(coordC)
            ),
        ])

        await gate.release()

        let activeReport = try await activeTask.value
        #expect(activeReport.requestsAttempted == 1)
        #expect(activeReport.entries == [
            MediaPlaces.ResolutionEntry(
                coordinate: coordA,
                status: .skippedDisabled,
                displayName: MediaPlaces.coordinateFallback(coordA)
            ),
            MediaPlaces.ResolutionEntry(
                coordinate: coordB,
                status: .skippedDisabled,
                displayName: MediaPlaces.coordinateFallback(coordB)
            ),
        ])
        #expect(await resolver.requestedCoordinates() == [coordA])
        #expect(await service.persistedSavedNames() == nil)
        #expect(await updates.entries().isEmpty)

        // A new batch started after re-enabling resolves normally.
        let freshReport = try await service.resolve([coordB])
        #expect(freshReport.requestsAttempted == 1)
        #expect(freshReport.entries.map(\.status) == [.resolved("Los Angeles")])
    }

    @Test func disablingViaUpdateConfigurationInterruptsActivePacingSleep() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let sleepGate = CancellableAsyncGate()
        let resolver = StubPlaceNameResolver(responses: [
            coordA: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
            coordB: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
        ])
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .seconds(30)),
            resolver: resolver,
            sleep: { _ in try await sleepGate.enterAndWaitUntilCancelled() }
        )

        let activeTask = Task {
            try await service.resolve([coordA, coordB])
        }
        await sleepGate.waitUntilEntered()
        await service.updateConfiguration(.disabled)

        let report = try await activeTask.value
        #expect(report.requestsAttempted == 1)
        #expect(await resolver.requestedCoordinates() == [coordA])
        #expect(report.entries == [
            MediaPlaces.ResolutionEntry(coordinate: coordA, status: .resolved("San Diego"), displayName: "San Diego"),
            MediaPlaces.ResolutionEntry(
                coordinate: coordB,
                status: .skippedDisabled,
                displayName: MediaPlaces.coordinateFallback(coordB)
            ),
        ])
        #expect(await service.savedName(for: coordA) == "San Diego")
        #expect(await service.savedName(for: coordB) == nil)
    }

    @Test func cancelledLookupDoesNotSaveOrPublishLateResolverResult() async throws {
        let coord = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let gate = AsyncGate()
        let updates = UpdateRecorder()
        let resolver = StubPlaceNameResolver(
            responses: [coord: [.success(MediaPlaces.Placemark(locality: "San Diego"))]],
            gate: gate
        )
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .zero),
            resolver: resolver,
            sleep: { _ in }
        )

        let lookupTask = Task {
            try await service.resolve([coord]) { resolvedCoord, name in
                await updates.record(resolvedCoord, name)
            }
        }
        await gate.waitUntilEntered()
        lookupTask.cancel()
        await gate.release()

        await #expect(throws: CancellationError.self) {
            _ = try await lookupTask.value
        }
        #expect(await service.persistedSavedNames() == nil)
        #expect(await updates.entries().isEmpty)
    }

    // MARK: - System Resolver Cancellation Races & Error Classification (Pure Stubs, No Apple Calls)

    @Test func pendingRequestCancellationWhileRunningCancelsOnceAndIgnoresLateFinish() async {
        let stub = StubSystemRequest()
        let pending = ApplePlaceNameResolver.PendingRequest(stub) { $0.record("cancel") }

        let task = Task<MediaPlaces.Placemark?, any Error> {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>) in
                    pending.start(continuation: continuation) { request in
                        request.record("start")
                    }
                }
            } onCancel: {
                pending.cancel()
            }
        }

        while !pending.isRunning {
            await Task.yield()
        }

        task.cancel()
        pending.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        pending.finish(with: .success(MediaPlaces.Placemark(locality: "San Diego")))
        #expect(stub.events() == ["start", "cancel"])
    }

    // MARK: - Test Helpers

    private func locatedItem(_ path: String, latitude: Double, longitude: Double) -> MediaGrouping.Item {
        var facts = MediaMetadata()
        facts.latitude = latitude
        facts.longitude = longitude
        return MediaGrouping.Item(url: URL(fileURLWithPath: path, isDirectory: false), metadata: facts)
    }
}

private actor SleepRecorder {
    private var recorded: [Duration] = []

    func record(_ duration: Duration) {
        recorded.append(duration)
    }

    func durations() -> [Duration] {
        recorded
    }
}

private struct RecordedUpdate: Equatable, Sendable {
    let coordinate: MediaPlaces.RoundedCoordinate
    let name: String
}

private actor UpdateRecorder {
    private var recorded: [RecordedUpdate] = []

    func record(_ coordinate: MediaPlaces.RoundedCoordinate, _ name: String) {
        recorded.append(RecordedUpdate(coordinate: coordinate, name: name))
    }

    func entries() -> [RecordedUpdate] {
        recorded
    }
}

private actor AsyncGate {
    private var entered = false
    private var released = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        guard !released else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            releaseWaiter = continuation
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enteredWaiter = continuation
        }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private actor CancellableAsyncGate {
    private var entered = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var sleepWaiter: CheckedContinuation<Void, any Error>?

    func enterAndWaitUntilCancelled() async throws {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                sleepWaiter = continuation
            }
        } onCancel: {
            Task { await self.cancelWaiter() }
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enteredWaiter = continuation
        }
    }

    private func cancelWaiter() {
        sleepWaiter?.resume(throwing: CancellationError())
        sleepWaiter = nil
    }
}

private final class StubSystemRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedEvents: [String] = []

    func record(_ event: String) {
        lock.lock()
        recordedEvents.append(event)
        lock.unlock()
    }

    func events() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedEvents
    }
}

private actor StubPlaceNameResolver: PlaceNameResolver {
    private var queues: [MediaPlaces.RoundedCoordinate: [Result<MediaPlaces.Placemark?, any Error>]]
    private var requested: [MediaPlaces.RoundedCoordinate] = []
    private var inFlight = 0
    private var maxInFlight = 0
    private let yieldBeforeReturning: Bool
    private let gate: AsyncGate?

    init(
        responses: [MediaPlaces.RoundedCoordinate: [Result<MediaPlaces.Placemark?, any Error>]] = [:],
        yieldBeforeReturning: Bool = false,
        gate: AsyncGate? = nil
    ) {
        self.queues = responses
        self.yieldBeforeReturning = yieldBeforeReturning
        self.gate = gate
    }

    func enqueue(_ coordinate: MediaPlaces.RoundedCoordinate, _ outcome: Result<MediaPlaces.Placemark?, any Error>) {
        queues[coordinate, default: []].append(outcome)
    }

    func requestedCoordinates() -> [MediaPlaces.RoundedCoordinate] {
        requested
    }

    func maxInFlightCount() -> Int {
        maxInFlight
    }

    func resolve(_ coordinate: MediaPlaces.RoundedCoordinate) async throws -> MediaPlaces.Placemark? {
        requested.append(coordinate)
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }

        if let gate {
            await gate.enterAndWait()
        } else if yieldBeforeReturning {
            await Task.yield()
        }

        guard var queue = queues[coordinate], !queue.isEmpty else {
            return nil
        }
        let next = queue.removeFirst()
        queues[coordinate] = queue
        return try next.get()
    }
}
