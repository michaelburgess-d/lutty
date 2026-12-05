import CoreLocation
import Foundation
#if canImport(MapKit)
import MapKit
#endif

/// Apple reverse-geocoding resolver shared by `LuttyApp` and `LuttyCLI`.
///
/// This resolver never runs automatically: callers must explicitly construct it and either call
/// `resolve(_:)` directly or pass it into `MediaPlaces.LookupService` with lookup enabled.
/// Inputs are constrained by type to `MediaPlaces.RoundedCoordinate` (3 decimal places, ~100 m).
///
/// Uses MapKit's `MKReverseGeocodingRequest` on macOS 26 and later (when built with a macOS 26+ SDK)
/// and falls back to Core Location's `CLGeocoder` on macOS 14 and 15.
public struct ApplePlaceNameResolver: PlaceNameResolver, Sendable {
    public let preferredLocale: Locale?

    public init(preferredLocale: Locale? = nil) {
        self.preferredLocale = preferredLocale
    }

    public func resolve(_ coordinate: MediaPlaces.RoundedCoordinate) async throws -> MediaPlaces.Placemark? {
        try Task.checkCancellation()
        #if canImport(MapKit) && compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return try await Self.resolveWithMapKit(coordinate: coordinate, preferredLocale: preferredLocale)
        }
        #endif
        return try await Self.resolveWithCoreLocation(coordinate: coordinate, preferredLocale: preferredLocale)
    }

    #if canImport(MapKit) && compiler(>=6.2)
    @available(macOS 26.0, *)
    private static func resolveWithMapKit(
        coordinate: MediaPlaces.RoundedCoordinate,
        preferredLocale: Locale?
    ) async throws -> MediaPlaces.Placemark? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
        if let preferredLocale {
            request.preferredLocale = preferredLocale
        }
        let pending = PendingRequest(request) { $0.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>) in
                pending.start(continuation: continuation) { activeRequest in
                    activeRequest.getMapItems { mapItems, error in
                        if let error {
                            pending.finish(with: Self.classifyError(error))
                            return
                        }
                        let placemark = mapItems?.first.map(Self.placemark(from:))
                        pending.finish(with: .success(placemark))
                    }
                }
            }
        } onCancel: {
            pending.cancel()
        }
    }

    @available(macOS 26.0, *)
    private static func placemark(from mapItem: MKMapItem) -> MediaPlaces.Placemark {
        let representations = mapItem.addressRepresentations
        let fallback = [mapItem.name, mapItem.address?.shortAddress, representations?.regionName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return MediaPlaces.Placemark(
            locality: representations?.cityName,
            fallbackName: fallback
        )
    }
    #endif

    private static func resolveWithCoreLocation(
        coordinate: MediaPlaces.RoundedCoordinate,
        preferredLocale: Locale?
    ) async throws -> MediaPlaces.Placemark? {
        let geocoder = CLGeocoder()
        let pending = PendingRequest(geocoder) { $0.cancelGeocode() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>) in
                pending.start(continuation: continuation) { activeGeocoder in
                    let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                    activeGeocoder.reverseGeocodeLocation(location, preferredLocale: preferredLocale) { placemarks, error in
                        if let error {
                            pending.finish(with: Self.classifyError(error))
                            return
                        }
                        let placemark = placemarks?.first.map(Self.placemark(from:))
                        pending.finish(with: .success(placemark))
                    }
                }
            }
        } onCancel: {
            pending.cancel()
        }
    }

    private static func placemark(from placemark: CLPlacemark) -> MediaPlaces.Placemark {
        MediaPlaces.Placemark(
            locality: placemark.locality,
            subAdministrativeArea: placemark.subAdministrativeArea,
            inlandWater: placemark.inlandWater,
            ocean: placemark.ocean
        )
    }

    /// Classifies MapKit, Core Location and Foundation network errors into `MediaPlaces` outcomes.
    /// Kept internal so tests can verify error mapping without making network calls.
    static func classifyError(_ error: any Error) -> Result<MediaPlaces.Placemark?, any Error> {
        if error is CancellationError {
            return .failure(CancellationError())
        }

        #if canImport(MapKit)
        if let mkError = error as? MKError {
            switch mkError.code {
            case .placemarkNotFound:
                return .success(nil)
            case .loadingThrottled:
                return .failure(PlaceLookupError.throttled)
            case .serverFailure, .unknown:
                return .failure(PlaceLookupError.transient(error.localizedDescription))
            default:
                return .failure(PlaceLookupError.failed(error.localizedDescription))
            }
        }
        #endif

        if let clError = error as? CLError {
            switch clError.code {
            case .geocodeFoundNoResult:
                return .success(nil)
            case .geocodeCanceled:
                return .failure(CancellationError())
            case .network:
                return .failure(PlaceLookupError.transient(error.localizedDescription))
            default:
                return .failure(PlaceLookupError.failed(error.localizedDescription))
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return .failure(CancellationError())
            case .timedOut, .notConnectedToInternet, .networkConnectionLost,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .dataNotAllowed, .internationalRoamingOff:
                return .failure(PlaceLookupError.transient(error.localizedDescription))
            default:
                return .failure(PlaceLookupError.failed(error.localizedDescription))
            }
        }

        if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
            return .failure(CancellationError())
        }

        return .failure(PlaceLookupError.failed(error.localizedDescription))
    }

    /// Synchronizes a single non-Sendable system geocoding request with Swift task cancellation
    /// so the continuation is resumed exactly once and cancellation never races ahead of request start.
    final class PendingRequest<Request>: @unchecked Sendable {
        private enum State {
            case idle
            case starting
            case running
            case completed
        }

        private let lock = NSLock()
        private var request: Request?
        private var state: State = .idle
        private var cancelled = false
        private var continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>?
        private let cancelAction: @Sendable (Request) -> Void

        init(_ request: Request, cancel: @escaping @Sendable (Request) -> Void) {
            self.request = request
            self.cancelAction = cancel
        }

        var isRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            return state == .running
        }

        func start(
            continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>,
            run: (Request) -> Void
        ) {
            let activeRequest: Request?
            lock.lock()
            if state == .idle, !cancelled, !Task.isCancelled, let request {
                self.continuation = continuation
                self.state = .starting
                activeRequest = request
            } else {
                self.cancelled = true
                self.state = .completed
                self.request = nil
                activeRequest = nil
            }
            lock.unlock()

            guard let activeRequest else {
                continuation.resume(throwing: CancellationError())
                return
            }

            run(activeRequest)

            let deferredCancel: Request?
            let deferredContinuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>?
            lock.lock()
            if state == .starting {
                if cancelled || Task.isCancelled {
                    cancelled = true
                    deferredCancel = request
                    request = nil
                    deferredContinuation = self.continuation
                    self.continuation = nil
                    state = .completed
                } else {
                    deferredCancel = nil
                    deferredContinuation = nil
                    state = .running
                }
            } else {
                deferredCancel = nil
                deferredContinuation = nil
            }
            lock.unlock()

            if let deferredCancel {
                cancelAction(deferredCancel)
            }
            deferredContinuation?.resume(throwing: CancellationError())
        }

        func finish(with result: Result<MediaPlaces.Placemark?, any Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            request = nil
            state = .completed
            lock.unlock()
            pending?.resume(with: result)
        }

        func cancel() {
            lock.lock()
            guard !cancelled, state != .completed else {
                lock.unlock()
                return
            }
            cancelled = true
            let pending = continuation
            continuation = nil

            let immediateCancel: Request?
            switch state {
            case .idle:
                // Request has not started yet; prevent start() from launching it.
                request = nil
                state = .completed
                immediateCancel = nil
            case .starting:
                // Defer cancelAction until start()'s run(_:) returns so cancel never precedes start.
                immediateCancel = nil
            case .running:
                immediateCancel = request
                request = nil
                state = .completed
            case .completed:
                immediateCancel = nil
            }
            lock.unlock()

            if let immediateCancel {
                cancelAction(immediateCancel)
            }
            pending?.resume(throwing: CancellationError())
        }
    }
}
