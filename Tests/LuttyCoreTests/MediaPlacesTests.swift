import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaPlacesTests {
    private let sanDiego = MediaPlaces.RoundedCoordinate(latitude: 32.715, longitude: -117.161)!
    private let losAngeles = MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244)!
    private let sanFrancisco = MediaPlaces.RoundedCoordinate(latitude: 37.775, longitude: -122.419)!
    private var names: [MediaPlaces.RoundedCoordinate: String] {
        [sanDiego: "San Diego", losAngeles: "Los Angeles", sanFrancisco: "San Francisco"]
    }

    /// Looking up a name sends the place to Apple, so it happens only when turned on, and once for each place.
    @Test func lookupIsDisabledByDefaultAndThenAsksOncePerPlace() async throws {
        let resolver = StubPlaceNameResolver(names)
        let sleeps = SleepRecorder()
        let service = MediaPlaces.LookupService(resolver: resolver, sleep: { await sleeps.record($0) })
        #expect(await service.configuration.isEnabled == false)
        await service.replaceSavedNames(MediaPlaces.SavedNames(["32.715,-117.161": "Home"]))
        let off = try await service.resolve([sanDiego, losAngeles])
        #expect(off.requestsAttempted == 0)
        #expect(off.entries == [
            .init(coordinate: sanDiego, status: .cached("Home"), displayName: "Home"),
            .init(coordinate: losAngeles, status: .skippedDisabled, displayName: "34.05° N, 118.24° W"),
        ])
        #expect(await resolver.requested.isEmpty)

        // Turned on, it asks only for the place without a saved name.
        await service.updateConfiguration(.init(isEnabled: true, requestInterval: .seconds(1)))
        #expect(try await service.resolve([sanDiego, losAngeles]).requestsAttempted == 1)
        #expect(await resolver.requested == [losAngeles])
        #expect(await service.persistedSavedNames() == ["32.715,-117.161": "Home", "34.052,-118.244": "Los Angeles"])

        // Forgetting the names asks again: once per group of nearby files, a second apart.
        await service.clearSavedNames()
        #expect(await service.persistedSavedNames() == nil)
        let items = [
            item("/sd1.mov", 32.71412, -117.16014), item("/sd2.mov", 32.71588, -117.16186),
            item("/no-gps.mov", nil, nil), item("/sd3.mov", 32.715, -117.161),
            item("/la1.mov", 34.05141, -118.24368), item("/la2.mov", 34.05259, -118.24432),
        ]
        let updates = UpdateRecorder()
        let found = try await service.resolve(items) { await updates.record($0, $1) }
        #expect(found.requestsAttempted == 2)
        #expect(await resolver.requested == [losAngeles, sanDiego, losAngeles])
        #expect(await updates.entries() == [
            RecordedUpdate(coordinate: sanDiego, name: "San Diego"), RecordedUpdate(coordinate: losAngeles, name: "Los Angeles"),
        ])
        let places = MediaPlaces.places(for: items, savedNames: found.savedNames)
        #expect(places.map(\.displayName) == ["San Diego", "Los Angeles"])
        #expect(places.map(\.count) == [3, 2])
        let again = try await service.resolve(items)
        #expect(again.requestsAttempted == 0)
        #expect(again.entries.map(\.status) == [.cached("San Diego"), .cached("Los Angeles")])

        // A sea is "near" a town only when the group has places in both that are close together.
        let coast = MediaPlaces.SavedNames([
            "32.660,-117.330": "Pacific Ocean", "32.715,-117.161": "San Diego",
            "34.052,-118.244": "Los Angeles", "37.775,-122.419": "San Francisco",
        ])
        let sea = (32.66, -117.33), diego = (32.715, -117.161), angeles = (34.052, -118.244), francisco = (37.775, -122.419)
        for (group, expected) in [
            ([diego, sea], "Pacific Ocean, near San Diego"),
            ([sea, francisco], "Pacific Ocean, San Francisco"),
            ([sea, francisco, diego], "Pacific Ocean, near San Diego +1"),
            ([sea, francisco, angeles], "Pacific Ocean +2"),
        ] {
            let coordinates = group.compactMap { MediaPlaces.Coordinate(latitude: $0.0, longitude: $0.1) }
            #expect(MediaPlaces.groupPlaceLabel(for: coordinates, savedNames: coast) == expected)
        }

        // Nothing waits before the very first request, and nothing waits when no request is made.
        #expect(await sleeps.durations() == [.seconds(1), .seconds(1)])

        await service.clearSavedNames()
        await service.setEnabled(false)
        #expect(try await service.resolve(items).entries.map(\.status) == [.skippedDisabled, .skippedDisabled])
        #expect(await resolver.requested.count == 3)

        // Original-location privacy notices: single, all, partial count, and zero.
        let exportTail = "Exported copies leave it out unless you choose to include it."
        #expect(MediaPlaces.originalLocationNotice(located: 0, total: 1) == nil)
        #expect(MediaPlaces.originalLocationNotice(located: 0, total: 3) == nil)
        #expect(MediaPlaces.originalLocationNotice(located: 1, total: 1)
            == "This original includes where it was taken. \(exportTail)")
        #expect(MediaPlaces.originalLocationNotice(located: 3, total: 3)
            == "These 3 originals include where they were taken. \(exportTail)")
        #expect(MediaPlaces.originalLocationNotice(located: 1, total: 4)
            == "1 of these 4 originals includes where it was taken. \(exportTail)")
        #expect(MediaPlaces.originalLocationNotice(located: 2, total: 4)
            == "2 of these 4 originals include where they were taken. \(exportTail)")
    }

    /// A drone clip's position and serial number are in a data track, so the notice must not depend on finding a place.
    @Test(arguments: [("djmd", true), ("tmcd", false)])
    func droneClipsAreKnownByTheirDataTrack(_ track: String, _ expected: Bool) async throws {
        func box(_ type: String, _ payload: Data) -> Data {
            var size = UInt32(8 + payload.count).bigEndian
            return Data(bytes: &size, count: 4) + Data(type.utf8) + payload
        }
        let entry = Data([0, 0, 0, 0, 0, 0, 0, 1]) + box(track, Data(count: 8))
        let media = box("mdia", box("minf", box("stbl", box("stsd", entry))))
        let film = FileManager.default.temporaryDirectory.appending(path: "lutty-drone-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: film) }
        try (box("ftyp", Data("isom0000".utf8)) + box("moov", box("trak", media))).write(to: film)

        #expect(MP4Location.hasDroneTrack(film) == expected)
        let notice = try #require(MediaPlaces.originalLocationNotice(located: 0, total: 1, drone: 1))
        #expect(notice.contains("serial number") && notice.contains("exported copy"))
    }

    enum Interruption: CaseIterable { case clearingNames, turningOffAndOn }

    @Test(arguments: Interruption.allCases)
    func interruptingALookupStopsEverythingAskedForBefore(_ interruption: Interruption) async throws {
        let gate = AsyncGate()
        let updates = UpdateRecorder()
        let resolver = StubPlaceNameResolver(names, gate: gate)
        let service = MediaPlaces.LookupService(configuration: .init(isEnabled: true, requestInterval: .zero),
                                                resolver: resolver, sleep: { _ in })
        let active = Task {
            try await service.resolve([sanDiego, losAngeles]) { await updates.record($0, $1) }
        }
        await gate.waitUntilEntered()
        let queued = Task {
            try await service.resolve([sanFrancisco]) { await updates.record($0, $1) }
        }
        while await service.pendingWaiterCount == 0 { await Task.yield() }

        let status: MediaPlaces.ResolutionStatus
        switch interruption {
        case .clearingNames:
            await service.clearSavedNames()
            status = .invalidated
        case .turningOffAndOn:
            await service.setEnabled(false)
            await service.setEnabled(true)
            status = .skippedDisabled
        }
        func unnamed(_ coordinate: MediaPlaces.RoundedCoordinate) -> MediaPlaces.ResolutionEntry {
            .init(coordinate: coordinate, status: status, displayName: MediaPlaces.coordinateFallback(coordinate))
        }
        // The queued lookup ends at once, without waiting for the request under way.
        let queuedReport = try await queued.value
        #expect(queuedReport.requestsAttempted == 0)
        #expect(queuedReport.entries == [unnamed(sanFrancisco)])

        // The answer to the request under way arrives late and is dropped.
        await gate.release()
        let activeReport = try await active.value
        #expect(activeReport.requestsAttempted == 1)
        #expect(activeReport.entries == [unnamed(sanDiego), unnamed(losAngeles)])
        #expect(await resolver.requested == [sanDiego])
        #expect(await service.persistedSavedNames() == nil)
        #expect(await updates.entries().isEmpty)

        // One started afterwards runs as usual.
        #expect(try await service.resolve([losAngeles]).entries.map(\.status) == [.resolved("Los Angeles")])
        #expect(await service.savedName(for: losAngeles) == "Los Angeles")
    }

    @Test func turningLookupOffOrCancellingItEndsItsWait() async throws {
        // Turned off between two requests: the first name stays, the second is never asked for.
        let pause = AsyncGate()
        let resolver = StubPlaceNameResolver(names)
        let service = MediaPlaces.LookupService(
            configuration: .init(isEnabled: true, requestInterval: .seconds(30)), resolver: resolver,
            sleep: { _ in
                await pause.enter()
                try await Task.sleep(for: .seconds(3_600))
            })
        let paced = Task { try await service.resolve([sanDiego, losAngeles]) }
        await pause.waitUntilEntered()
        await service.updateConfiguration(.disabled)
        #expect(try await paced.value.entries.map(\.status) == [.resolved("San Diego"), .skippedDisabled])
        #expect(await resolver.requested == [sanDiego])
        #expect(await service.persistedSavedNames() == ["32.715,-117.161": "San Diego"])

        // Cancelled during a request: its late answer is neither saved nor shown.
        let gate = AsyncGate()
        let updates = UpdateRecorder()
        let slow = MediaPlaces.LookupService(configuration: .init(isEnabled: true, requestInterval: .zero),
                                             resolver: StubPlaceNameResolver(names, gate: gate), sleep: { _ in })
        let cancelled = Task { try await slow.resolve([sanDiego]) { await updates.record($0, $1) } }
        await gate.waitUntilEntered()
        cancelled.cancel()
        await gate.release()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(await slow.persistedSavedNames() == nil)
        #expect(await updates.entries().isEmpty)
    }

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

    private func item(_ path: String, _ latitude: Double?, _ longitude: Double?) -> MediaGrouping.Item {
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

    func enter() {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
    }

    func enterAndWait() async {
        enter()
        guard !released else { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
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

/// Answers with a town for each place, once `gate` lets it.
private actor StubPlaceNameResolver: PlaceNameResolver {
    private let names: [MediaPlaces.RoundedCoordinate: String]
    private let gate: AsyncGate?
    private(set) var requested: [MediaPlaces.RoundedCoordinate] = []

    init(_ names: [MediaPlaces.RoundedCoordinate: String], gate: AsyncGate? = nil) {
        self.names = names
        self.gate = gate
    }

    func resolve(_ coordinate: MediaPlaces.RoundedCoordinate) async throws -> MediaPlaces.Placemark? {
        requested.append(coordinate)
        await gate?.enterAndWait()
        return names[coordinate].map { MediaPlaces.Placemark(locality: $0) }
    }
}
