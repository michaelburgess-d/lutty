import Combine
import Foundation
import LuttyCore
import LuttyDesignSystem

/// Lazily constructs the underlying `PlaceNameResolver` only on the first actual network lookup,
/// so disabled settings, capture sessions, tests and fully cached libraries never touch system geocoders.
private final class LazyPlaceNameResolver: PlaceNameResolver, @unchecked Sendable {
    private let lock = NSLock()
    private let factory: @Sendable () -> any PlaceNameResolver
    private var cachedResolver: (any PlaceNameResolver)?

    init(_ factory: @escaping @Sendable () -> any PlaceNameResolver) {
        self.factory = factory
    }

    func resolve(_ coordinate: MediaPlaces.RoundedCoordinate) async throws -> MediaPlaces.Placemark? {
        let resolver = instance()
        return try await resolver.resolve(coordinate)
    }

    private func instance() -> any PlaceNameResolver {
        lock.lock()
        defer { lock.unlock() }
        if let cachedResolver { return cachedResolver }
        let created = factory()
        cachedResolver = created
        return created
    }
}

/// Main-actor store for persisted place names and opt-in serial reverse-geocoding (plan 53).
///
/// Read helpers never trigger network lookups; lookups run only while `isLookupEnabled` is true
/// and serialize through `MediaPlaces.LookupService` with FIFO control-mutation ordering.
@MainActor
package final class PlaceNameStore: ObservableObject {
    package private(set) var savedNames = MediaPlaces.SavedNames()
    @Published package private(set) var revision = 0
    @Published package private(set) var isResolving = false

    package var onPersist: (([String: String]?) -> Void)?

    private let service: MediaPlaces.LookupService
    package private(set) var isLookupEnabled = false
    private var stateEpoch: UInt64 = 0
    private var activeTask: Task<Void, Never>?
    private var controlTask: Task<Void, Never>?
    private var pendingCoordinates: [MediaPlaces.RoundedCoordinate] = []
    private var inFlightCoordinates: Set<MediaPlaces.RoundedCoordinate> = []
    private var attemptedInSession: Set<MediaPlaces.RoundedCoordinate> = []

    package init(
        configuration: MediaPlaces.LookupConfiguration = .init(isEnabled: false),
        resolverFactory: @escaping @Sendable () -> any PlaceNameResolver = { ApplePlaceNameResolver() },
        sleep: @escaping MediaPlaces.Sleep = MediaPlaces.defaultSleep
    ) {
        self.service = MediaPlaces.LookupService(
            configuration: configuration.withEnabled(false),
            savedNames: MediaPlaces.SavedNames(),
            resolver: LazyPlaceNameResolver(resolverFactory),
            sleep: sleep
        )
    }

    // MARK: - Lifecycle & Control

    package func load(from dictionary: [String: String]?) {
        let loaded = MediaPlaces.SavedNames(dictionary)
        stateEpoch &+= 1
        activeTask?.cancel()
        activeTask = nil
        pendingCoordinates.removeAll()
        inFlightCoordinates.removeAll()
        attemptedInSession.removeAll()
        if isResolving { isResolving = false }
        savedNames = loaded
        revision += 1
        enqueueControl { service in
            await service.replaceSavedNames(loaded)
        }
    }

    package func setLookupEnabled(_ enabled: Bool) {
        isLookupEnabled = enabled
        attemptedInSession.removeAll()
        if !enabled {
            stateEpoch &+= 1
            activeTask?.cancel()
            activeTask = nil
            pendingCoordinates.removeAll()
            inFlightCoordinates.removeAll()
            if isResolving { isResolving = false }
        }
        enqueueControl { service in
            await service.setEnabled(enabled)
        }
    }

    package func resetSessionAttempts() {
        attemptedInSession.removeAll()
    }

    package func clearSavedNames() async {
        stateEpoch &+= 1
        activeTask?.cancel()
        activeTask = nil
        pendingCoordinates.removeAll()
        inFlightCoordinates.removeAll()
        attemptedInSession.removeAll()
        if isResolving { isResolving = false }
        savedNames.clear()
        revision += 1
        onPersist?(nil)
        let task = enqueueControl { service in
            await service.clearSavedNames()
        }
        await task.value
    }

    // MARK: - Opt-In Resolution

    package func resolveIfNeeded(for items: [MediaGrouping.Item]) {
        guard isLookupEnabled else { return }
        let clusters = MediaPlaces.cluster(items) { MediaPlaces.Coordinate($0.metadata) }
        enqueueCoordinates(clusters.map(\.center))
    }

    package func resolveIfNeeded(for coordinate: MediaPlaces.Coordinate) {
        guard isLookupEnabled else { return }
        guard savedNames.nearestName(for: coordinate) == nil else { return }
        enqueueCoordinates([coordinate.rounded])
    }

    private func enqueueCoordinates(_ coordinates: [MediaPlaces.RoundedCoordinate]) {
        guard isLookupEnabled, !coordinates.isEmpty else { return }
        var pendingSet = Set(pendingCoordinates)
        for coord in coordinates {
            guard savedNames.nearestName(for: coord) == nil,
                  !pendingSet.contains(coord),
                  !inFlightCoordinates.contains(coord),
                  !attemptedInSession.contains(coord) else {
                continue
            }
            pendingCoordinates.append(coord)
            pendingSet.insert(coord)
        }
        if !pendingCoordinates.isEmpty, activeTask == nil {
            startDrainLoop()
        }
    }

    private func startDrainLoop() {
        let epoch = stateEpoch
        let service = self.service
        if !isResolving { isResolving = true }
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.stateEpoch == epoch {
                    self.inFlightCoordinates.removeAll()
                    self.activeTask = nil
                    if self.isResolving { self.isResolving = false }
                }
            }
            if let pendingControl = self.controlTask {
                await pendingControl.value
            }
            while !Task.isCancelled, self.isLookupEnabled, self.stateEpoch == epoch, !self.pendingCoordinates.isEmpty {
                let batch = self.pendingCoordinates
                self.pendingCoordinates.removeAll()
                self.inFlightCoordinates = Set(batch)

                let report = try? await service.resolve(batch) { [weak self] resolvedCoord, name in
                    await MainActor.run {
                        self?.applyResolved(resolvedCoord, name: name, epoch: epoch)
                    }
                }

                guard self.stateEpoch == epoch else { return }
                if !Task.isCancelled, self.isLookupEnabled, let report {
                    for entry in report.entries {
                        switch entry.status {
                        case .cached(let name), .resolved(let name):
                            if self.savedNames.name(for: entry.coordinate) == nil {
                                self.applyResolved(entry.coordinate, name: name, epoch: epoch)
                            }
                        case .notFound, .throttled, .failed:
                            self.attemptedInSession.insert(entry.coordinate)
                        case .skippedDisabled, .invalidated:
                            break
                        }
                    }
                }
                self.inFlightCoordinates.removeAll()
            }
        }
    }

    private func applyResolved(_ coordinate: MediaPlaces.RoundedCoordinate, name: String, epoch: UInt64) {
        guard stateEpoch == epoch, isLookupEnabled else { return }
        savedNames.setName(name, for: coordinate)
        attemptedInSession.remove(coordinate)
        revision += 1
        onPersist?(savedNames.persistedDictionary)
    }

    @discardableResult
    private func enqueueControl(
        _ operation: @escaping @Sendable (MediaPlaces.LookupService) async -> Void
    ) -> Task<Void, Never> {
        let previous = controlTask
        let service = self.service
        let task = Task {
            await previous?.value
            await operation(service)
        }
        controlTask = task
        return task
    }

    // MARK: - Zero-Network Read Helpers

    package var savedCount: Int { savedNames.count }

    package func savedName(for coordinate: MediaPlaces.Coordinate) -> String? {
        savedNames.nearestName(for: coordinate)
    }

    package func savedName(for coordinate: MediaPlaces.RoundedCoordinate) -> String? {
        savedNames.nearestName(for: coordinate)
    }

    package func savedName(for metadata: MediaMetadata?) -> String? {
        MediaPlaces.Coordinate(metadata).flatMap { savedName(for: $0) }
    }

    package func displayName(for coordinate: MediaPlaces.RoundedCoordinate) -> String {
        savedName(for: coordinate) ?? MediaPlaces.coordinateFallback(coordinate)
    }

    package func groupPlaceLabel(for items: [MediaGrouping.Item]) -> String? {
        MediaPlaces.groupPlaceLabel(for: items, savedNames: savedNames)
    }
}
