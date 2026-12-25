import Foundation

/// Resolves a rounded coordinate to a structured placemark.
///
/// Implementations receive only `MediaPlaces.RoundedCoordinate` (3 decimal places, ~100 m),
/// never filenames, capture dates, media bytes or raw unrounded coordinates.
public protocol PlaceNameResolver: Sendable {
    /// Returns `nil` when the service reports no place name for the coordinate.
    /// Throws `PlaceLookupError` for throttling or service failures, or `CancellationError` if cancelled.
    func resolve(_ coordinate: MediaPlaces.RoundedCoordinate) async throws -> MediaPlaces.Placemark?
}

/// Typed failures from a `PlaceNameResolver` used to drive bounded backoff and retry behavior.
public enum PlaceLookupError: Error, Equatable, Sendable {
    /// The geocoding service throttled requests; back off and retry within configured bounds.
    case throttled
    /// A transient network or service error (for example offline or timeout).
    case transient(String)
    /// A non-retryable failure for this lookup.
    case failed(String)
}

/// Pure coordinate rounding, deterministic 2 km place clustering, placemark name selection,
/// persistent saved-name storage and serial opt-in lookup coordination shared by app and CLI.
public enum MediaPlaces {
    public static let clusterRadiusKilometers = 2.0
    /// How far a town may be from a sea for a group's label to say "Sea, near Town".
    static let nearbyTownKilometers = 25.0
    public static let earthRadiusKilometers = 6_371.0
    public static let noLocationTitle = "No location"

    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public static let defaultSleep: Sleep = { duration in
        guard duration > .zero else { return }
        try await Task.sleep(for: duration)
    }

    /// A validated WGS-84 latitude/longitude pair.
    public struct Coordinate: Hashable, Sendable {
        public let latitude: Double
        public let longitude: Double

        public init?(latitude: Double, longitude: Double) {
            guard latitude.isFinite, longitude.isFinite,
                  (-90.0...90.0).contains(latitude),
                  (-180.0...180.0).contains(longitude) else { return nil }
            self.latitude = latitude == 0 ? 0 : latitude
            self.longitude = longitude == 0 ? 0 : longitude
        }

        public init?(_ metadata: MediaMetadata?) {
            guard let latitude = metadata?.latitude, let longitude = metadata?.longitude else { return nil }
            self.init(latitude: latitude, longitude: longitude)
        }

        fileprivate init(uncheckedLatitude latitude: Double, longitude: Double) {
            self.latitude = latitude == 0 ? 0 : latitude
            self.longitude = longitude == 0 ? 0 : longitude
        }

        public var rounded: RoundedCoordinate {
            RoundedCoordinate(self)
        }
    }

    /// A coordinate rounded to three decimal places (integer milli-degrees, ~111 m at the equator).
    ///
    /// This is the sole coordinate representation accepted by `PlaceNameResolver` and used as the
    /// key for saved place names.
    public struct RoundedCoordinate: Hashable, Comparable, Codable, Sendable {
        public let latitudeMilliDegrees: Int
        public let longitudeMilliDegrees: Int

        public var latitude: Double { Double(latitudeMilliDegrees) / 1_000.0 }
        public var longitude: Double { Double(longitudeMilliDegrees) / 1_000.0 }

        public var coordinate: Coordinate {
            Coordinate(uncheckedLatitude: latitude, longitude: longitude)
        }

        /// Canonical POSIX storage key such as `"32.660,-117.330"`.
        public var storageKey: String {
            "\(Self.formatMilliDegrees(latitudeMilliDegrees)),\(Self.formatMilliDegrees(longitudeMilliDegrees))"
        }

        public init(_ coordinate: Coordinate) {
            let lat = Int((coordinate.latitude * 1_000.0).rounded(.toNearestOrAwayFromZero))
            let lon = Int((coordinate.longitude * 1_000.0).rounded(.toNearestOrAwayFromZero))
            self.latitudeMilliDegrees = min(90_000, max(-90_000, lat))
            self.longitudeMilliDegrees = min(180_000, max(-180_000, lon))
        }

        public init?(latitude: Double, longitude: Double) {
            guard let coordinate = Coordinate(latitude: latitude, longitude: longitude) else { return nil }
            self.init(coordinate)
        }

        public init?(storageKey: String) {
            let parts = storageKey.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let latText = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let lonText = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !latText.isEmpty, !lonText.isEmpty,
                  let latitude = Double(latText), let longitude = Double(lonText),
                  let coordinate = Coordinate(latitude: latitude, longitude: longitude) else { return nil }
            self.init(coordinate)
        }

        public static func < (lhs: RoundedCoordinate, rhs: RoundedCoordinate) -> Bool {
            if lhs.latitudeMilliDegrees != rhs.latitudeMilliDegrees {
                return lhs.latitudeMilliDegrees < rhs.latitudeMilliDegrees
            }
            return lhs.longitudeMilliDegrees < rhs.longitudeMilliDegrees
        }

        private enum CodingKeys: String, CodingKey {
            case latitude, longitude
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let latitude = try container.decode(Double.self, forKey: .latitude)
            let longitude = try container.decode(Double.self, forKey: .longitude)
            guard let coordinate = Coordinate(latitude: latitude, longitude: longitude) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "RoundedCoordinate latitude/longitude must be finite and within WGS-84 bounds."
                    )
                )
            }
            self.init(coordinate)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(latitude, forKey: .latitude)
            try container.encode(longitude, forKey: .longitude)
        }

        private static func formatMilliDegrees(_ value: Int) -> String {
            let sign = value < 0 ? "-" : ""
            let magnitude = abs(value)
            let whole = magnitude / 1_000
            let frac = magnitude % 1_000
            let fracText = frac < 10 ? "00\(frac)" : frac < 100 ? "0\(frac)" : "\(frac)"
            return "\(sign)\(whole).\(fracText)"
        }
    }

    /// Plain-value placemark fields used for deterministic place-name selection without framework types.
    public struct Placemark: Hashable, Codable, Sendable {
        public let locality: String?
        public let subAdministrativeArea: String?
        public let inlandWater: String?
        public let ocean: String?
        /// Optional fallback name supplied by newer MapKit reverse-geocoding responses when finer fields are absent.
        public let fallbackName: String?

        public init(
            locality: String? = nil,
            subAdministrativeArea: String? = nil,
            inlandWater: String? = nil,
            ocean: String? = nil,
            fallbackName: String? = nil
        ) {
            self.locality = Self.cleaned(locality)
            self.subAdministrativeArea = Self.cleaned(subAdministrativeArea)
            self.inlandWater = Self.cleaned(inlandWater)
            self.ocean = Self.cleaned(ocean)
            self.fallbackName = Self.cleaned(fallbackName)
        }

        private static func cleaned(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
    }

    public enum NameKind: String, Hashable, Codable, Sendable {
        case locality
        case subAdministrativeArea
        case inlandWater
        case ocean
        case fallback
    }

    public struct SelectedName: Hashable, Codable, Sendable {
        public let name: String
        public let kind: NameKind

        public init(name: String, kind: NameKind) {
            self.name = name
            self.kind = kind
        }

        public var isWater: Bool {
            kind == .inlandWater || kind == .ocean
        }
    }

    /// Saved place names keyed by canonical `RoundedCoordinate.storageKey`.
    ///
    /// Encodes and decodes directly as a JSON `[String: String]` object so it stays wire-compatible
    /// with optional `[String: String]?` fields in `LibrarySnapshot` and CLI `WorkspaceState`.
    public struct SavedNames: Hashable, Codable, Sendable {
        private var entries: [String: String] = [:]

        public init(_ persisted: [String: String]? = nil) {
            guard let persisted else { return }
            var normalized: [String: String] = [:]
            var canonicalKeys: Set<String> = []
            for rawKey in persisted.keys.sorted() {
                guard let rawValue = persisted[rawKey],
                      let coord = RoundedCoordinate(storageKey: rawKey) else { continue }
                let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let canonical = coord.storageKey
                if rawKey == canonical {
                    normalized[canonical] = trimmed
                    canonicalKeys.insert(canonical)
                } else if !canonicalKeys.contains(canonical) {
                    normalized[canonical] = trimmed
                }
            }
            self.entries = normalized
        }

        public var dictionary: [String: String] { entries }

        /// Nil when empty so optional library/workspace fields preserve older snapshot shapes.
        public var persistedDictionary: [String: String]? {
            entries.isEmpty ? nil : entries
        }

        public var isEmpty: Bool { entries.isEmpty }
        public var count: Int { entries.count }

        public func name(for coordinate: RoundedCoordinate) -> String? {
            entries[coordinate.storageKey]
        }

        public func name(for coordinate: Coordinate) -> String? {
            name(for: coordinate.rounded)
        }

        /// Returns the saved name for `coordinate`, preferring an exact rounded match and otherwise
        /// picking the closest saved entry within `withinKilometers` (breaking ties canonically by
        /// `RoundedCoordinate`).
        public func nearestName(
            for coordinate: Coordinate,
            withinKilometers: Double = MediaPlaces.clusterRadiusKilometers
        ) -> String? {
            guard withinKilometers.isFinite, withinKilometers >= 0 else { return nil }
            if let exact = name(for: coordinate) { return exact }
            guard !entries.isEmpty else { return nil }

            var best: (coordinate: RoundedCoordinate, distance: Double, name: String)?
            for (key, value) in entries {
                guard let candidate = RoundedCoordinate(storageKey: key),
                      MediaPlaces.isWithinDistance(coordinate, candidate.coordinate, kilometers: withinKilometers) else {
                    continue
                }
                let distance = MediaPlaces.distanceKilometers(coordinate, candidate.coordinate)
                if let current = best {
                    if distance < current.distance || (distance == current.distance && candidate < current.coordinate) {
                        best = (candidate, distance, value)
                    }
                } else {
                    best = (candidate, distance, value)
                }
            }
            return best?.name
        }

        /// Returns the saved name for `coordinate`, preferring an exact key match and otherwise
        /// picking the closest saved entry within `withinKilometers`.
        public func nearestName(
            for coordinate: RoundedCoordinate,
            withinKilometers: Double = MediaPlaces.clusterRadiusKilometers
        ) -> String? {
            guard withinKilometers.isFinite, withinKilometers >= 0 else { return nil }
            if let exact = name(for: coordinate) { return exact }
            return nearestName(for: coordinate.coordinate, withinKilometers: withinKilometers)
        }

        public mutating func setName(_ name: String?, for coordinate: RoundedCoordinate) {
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                entries[coordinate.storageKey] = trimmed
            } else {
                entries.removeValue(forKey: coordinate.storageKey)
            }
        }

        public mutating func remove(for coordinate: RoundedCoordinate) {
            entries.removeValue(forKey: coordinate.storageKey)
        }

        public mutating func clear() {
            entries.removeAll()
        }

        public mutating func merge(_ other: SavedNames) {
            for (key, value) in other.entries {
                entries[key] = value
            }
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode([String: String].self)
            self.init(raw)
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(entries)
        }
    }

    /// A deterministic proximity cluster of located inputs.
    public struct Cluster: Hashable, Sendable {
        /// Rounded spherical centroid of the cluster's member coordinates.
        public let center: RoundedCoordinate
        /// Canonical minimum member coordinate in this cluster, distinguishing distinct
        /// clusters even when their rounded centroids coincide.
        public let anchor: Coordinate
        /// Indices into the caller's input sequence, sorted ascending.
        public let memberIndices: [Int]

        public var key: String { center.storageKey }
        public var count: Int { memberIndices.count }

        public init(center: RoundedCoordinate, anchor: Coordinate? = nil, memberIndices: [Int]) {
            self.center = center
            self.anchor = anchor ?? center.coordinate
            self.memberIndices = memberIndices
        }

        public func displayName(savedNames: SavedNames = .init()) -> String {
            MediaPlaces.displayName(for: center, savedNames: savedNames)
        }
    }

    /// Local summary of one place cluster for CLI `media places` and app inspection (no network calls).
    public struct PlaceSummary: Hashable, Sendable {
        public let center: RoundedCoordinate
        public let savedName: String?
        public let displayName: String
        public let count: Int
        public let urls: [URL]

        public var key: String { center.storageKey }

        public init(center: RoundedCoordinate, savedName: String?, displayName: String, urls: [URL]) {
            self.center = center
            self.savedName = savedName
            self.displayName = displayName
            self.count = urls.count
            self.urls = urls
        }
    }

    /// Policy for opt-in reverse-geocoding lookups. Disabled by default.
    ///
    /// All pacing and retry settings are immutable after construction and validated in `init`.
    public struct LookupConfiguration: Equatable, Sendable {
        /// Place-name lookup is opt-in and defaults to disabled.
        public let isEnabled: Bool
        /// Minimum pause between consecutive resolver requests, including retries (default: 1 second).
        public let requestInterval: Duration
        /// Initial backoff delay after a throttled or transient failure (default: 2 seconds).
        public let initialRetryDelay: Duration
        /// Maximum backoff delay cap (default: 30 seconds).
        public let maxRetryDelay: Duration
        /// Exponential multiplier for consecutive retries (default: 2.0).
        public let backoffMultiplier: Double
        /// Maximum retries after an initial retryable failure (default: 2).
        public let maxRetries: Int
        /// Stops remaining uncached lookups in the current batch if throttling persists through all retries.
        public let stopBatchOnThrottleExhaustion: Bool

        public init(
            isEnabled: Bool = false,
            requestInterval: Duration = .seconds(1),
            initialRetryDelay: Duration = .seconds(2),
            maxRetryDelay: Duration = .seconds(30),
            backoffMultiplier: Double = 2.0,
            maxRetries: Int = 2,
            stopBatchOnThrottleExhaustion: Bool = true
        ) {
            self.isEnabled = isEnabled
            self.requestInterval = max(.zero, requestInterval)
            self.initialRetryDelay = max(.zero, initialRetryDelay)
            self.maxRetryDelay = max(self.initialRetryDelay, maxRetryDelay)
            self.backoffMultiplier = backoffMultiplier.isFinite && backoffMultiplier >= 1 ? backoffMultiplier : 1
            self.maxRetries = max(0, maxRetries)
            self.stopBatchOnThrottleExhaustion = stopBatchOnThrottleExhaustion
        }

        public func withEnabled(_ isEnabled: Bool) -> LookupConfiguration {
            LookupConfiguration(
                isEnabled: isEnabled,
                requestInterval: requestInterval,
                initialRetryDelay: initialRetryDelay,
                maxRetryDelay: maxRetryDelay,
                backoffMultiplier: backoffMultiplier,
                maxRetries: maxRetries,
                stopBatchOnThrottleExhaustion: stopBatchOnThrottleExhaustion
            )
        }

        public static let disabled = LookupConfiguration(isEnabled: false)
    }

    public enum ResolutionStatus: Hashable, Sendable {
        case cached(String)
        case resolved(String)
        case notFound
        case skippedDisabled
        case invalidated
        case throttled
        case failed(String)

        public var resolvedName: String? {
            switch self {
            case .cached(let name), .resolved(let name): return name
            case .notFound, .skippedDisabled, .invalidated, .throttled, .failed: return nil
            }
        }
    }

    public struct ResolutionEntry: Hashable, Sendable {
        public let coordinate: RoundedCoordinate
        public let status: ResolutionStatus
        public let displayName: String

        public init(coordinate: RoundedCoordinate, status: ResolutionStatus, displayName: String) {
            self.coordinate = coordinate
            self.status = status
            self.displayName = displayName
        }
    }

    public struct ResolutionReport: Hashable, Sendable {
        public let entries: [ResolutionEntry]
        public let savedNames: SavedNames
        public let requestsAttempted: Int

        public init(entries: [ResolutionEntry], savedNames: SavedNames, requestsAttempted: Int) {
            self.entries = entries
            self.savedNames = savedNames
            self.requestsAttempted = requestsAttempted
        }
    }

    // MARK: - Distance & Formatting

    /// Great-circle distance in kilometers using the haversine formula (antimeridian-safe).
    public static func distanceKilometers(_ from: Coordinate, _ to: Coordinate) -> Double {
        let h = min(1.0, max(0.0, haversineSeparation(from, to)))
        return 2.0 * earthRadiusKilometers * asin(sqrt(h))
    }

    /// Inclusive great-circle proximity check matching `MediaGrouping` event-distance precision.
    public static func isWithinDistance(_ from: Coordinate, _ to: Coordinate, kilometers: Double) -> Bool {
        guard kilometers.isFinite, kilometers >= 0 else { return false }
        if kilometers >= Double.pi * earthRadiusKilometers { return true }
        let limit = sin(kilometers / (2.0 * earthRadiusKilometers))
        return haversineSeparation(from, to) <= limit * limit
    }

    private static func haversineSeparation(_ from: Coordinate, _ to: Coordinate) -> Double {
        let radiansPerDegree = Double.pi / 180.0
        let latitude = sin((to.latitude - from.latitude) * radiansPerDegree / 2.0)
        let longitude = sin((to.longitude - from.longitude) * radiansPerDegree / 2.0)
        return latitude * latitude + longitude * longitude
            * cos(from.latitude * radiansPerDegree) * cos(to.latitude * radiansPerDegree)
    }

    /// Coordinate fallback text such as `"32.66° N, 117.33° W"`.
    public static func coordinateFallback(_ coordinate: RoundedCoordinate) -> String {
        coordinateFallback(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    /// Coordinate fallback text such as `"32.66° N, 117.33° W"`.
    public static func coordinateFallback(_ coordinate: Coordinate) -> String {
        coordinateFallback(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    private static func coordinateFallback(latitude: Double, longitude: Double) -> String {
        let latCenti = Int((latitude * 100.0).rounded(.toNearestOrAwayFromZero))
        let lonCenti = Int((longitude * 100.0).rounded(.toNearestOrAwayFromZero))
        let latHemisphere = latCenti < 0 ? "S" : "N"
        let lonHemisphere = lonCenti < 0 ? "W" : "E"
        return "\(formatCentiDegrees(abs(latCenti)))° \(latHemisphere), \(formatCentiDegrees(abs(lonCenti)))° \(lonHemisphere)"
    }

    private static func formatCentiDegrees(_ magnitude: Int) -> String {
        let whole = magnitude / 100
        let frac = magnitude % 100
        let fracText = frac < 10 ? "0\(frac)" : "\(frac)"
        return "\(whole).\(fracText)"
    }

    // MARK: - Name Selection

    /// Picks the preferred place name in priority order:
    /// town/city (`locality`), district/county (`subAdministrativeArea`), lake (`inlandWater`),
    /// sea (`ocean`), then optional `fallbackName`.
    public static func selectName(from placemark: Placemark) -> SelectedName? {
        if let locality = placemark.locality {
            return SelectedName(name: locality, kind: .locality)
        }
        if let subAdministrativeArea = placemark.subAdministrativeArea {
            return SelectedName(name: subAdministrativeArea, kind: .subAdministrativeArea)
        }
        if let inlandWater = placemark.inlandWater {
            return SelectedName(name: inlandWater, kind: .inlandWater)
        }
        if let ocean = placemark.ocean {
            return SelectedName(name: ocean, kind: .ocean)
        }
        if let fallbackName = placemark.fallbackName {
            return SelectedName(name: fallbackName, kind: .fallback)
        }
        return nil
    }

    /// Chooses the display name for a placemark, optionally qualifying an offshore sea name
    /// with a nearby town (for example `"Pacific Ocean, near San Diego"`).
    public static func chooseName(from placemark: Placemark, nearbyTown: String? = nil) -> String? {
        guard let selected = selectName(from: placemark) else { return nil }
        if selected.kind == .ocean,
           let town = nearbyTown?.trimmingCharacters(in: .whitespacesAndNewlines),
           !town.isEmpty,
           town.caseInsensitiveCompare(selected.name) != .orderedSame {
            return "\(selected.name), near \(town)"
        }
        return selected.name
    }

    /// Returns the saved place name when known, otherwise the coordinate fallback text.
    public static func displayName(for coordinate: RoundedCoordinate, savedNames: SavedNames) -> String {
        savedNames.name(for: coordinate) ?? coordinateFallback(coordinate)
    }

    /// Returns the saved place name when known, otherwise the coordinate fallback text.
    public static func displayName(for coordinate: Coordinate, savedNames: SavedNames) -> String {
        displayName(for: coordinate.rounded, savedNames: savedNames)
    }

    /// Plain-English notice shown when original files holding a location leave Lutty (dragged out of Media
    /// to another app, or revealed in Finder). Never includes coordinates or place names.
    /// `drone` counts the DJI clips, whose data track Lutty doesn't read, so it says only what they can hold.
    public static func originalLocationNotice(located: Int, total: Int, drone: Int = 0) -> String? {
        if drone > 0, total > 0 {
            let count = min(drone, total)
            let tail = "To share a clip, send an exported copy: it leaves out the serial number, and the location unless you choose to include it."
            if total == 1 { return "This original can hold where it was flown and the drone’s serial number. \(tail)" }
            let some = count == total ? "These \(total)" : "\(count) of these \(total)"
            return "\(some) originals can hold where they were flown and the drone’s serial number. \(tail)"
        }
        guard located > 0, total > 0 else { return nil }
        let count = min(located, total)
        let tail = "Exported copies leave it out unless you choose to include it."
        if total == 1 {
            return "This original includes where it was taken. \(tail)"
        }
        if count == total {
            return "These \(total) originals include where they were taken. \(tail)"
        }
        if count == 1 {
            return "1 of these \(total) originals includes where it was taken. \(tail)"
        }
        return "\(count) of these \(total) originals include where they were taken. \(tail)"
    }

    /// Summarizes saved place names across a Day or Event group's items without returning raw coordinates.
    public static func groupPlaceLabel(
        for items: [MediaGrouping.Item],
        savedNames: SavedNames,
        withinKilometers: Double = clusterRadiusKilometers
    ) -> String? {
        groupPlaceLabel(
            for: items.compactMap { Coordinate($0.metadata) },
            savedNames: savedNames,
            withinKilometers: withinKilometers
        )
    }

    /// Summarizes saved place names across a group's coordinates without returning raw coordinates.
    /// A sea is joined to a town only when the group has a place in each that are close together.
    public static func groupPlaceLabel(
        for coordinates: [Coordinate],
        savedNames: SavedNames,
        withinKilometers: Double = clusterRadiusKilometers
    ) -> String? {
        var unique: [String] = []
        var found: [String: [Coordinate]] = [:]
        for coordinate in coordinates {
            guard let raw = savedNames.nearestName(for: coordinate, withinKilometers: withinKilometers) else {
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if found[trimmed.lowercased()] == nil {
                unique.append(trimmed)
            }
            found[trimmed.lowercased(), default: []].append(coordinate)
        }

        func isTown(_ name: String, near ocean: String) -> Bool {
            guard !isSeaOrOceanName(name), !isQualifiedPlaceName(name) else { return false }
            let shore = found[name.lowercased()] ?? []
            return (found[ocean.lowercased()] ?? []).contains { sea in
                shore.contains { isWithinDistance(sea, $0, kilometers: nearbyTownKilometers) }
            }
        }

        switch unique.count {
        case 0:
            return nil
        case 1:
            return unique[0]
        case 2:
            let firstIsOcean = isSeaOrOceanName(unique[0])
            let secondIsOcean = isSeaOrOceanName(unique[1])
            if firstIsOcean != secondIsOcean {
                let ocean = firstIsOcean ? unique[0] : unique[1]
                let town = firstIsOcean ? unique[1] : unique[0]
                if isTown(town, near: ocean) {
                    return "\(ocean), near \(town)"
                }
            }
            return "\(unique[0]), \(unique[1])"
        default:
            if isSeaOrOceanName(unique[0]),
               let town = unique.dropFirst().first(where: { isTown($0, near: unique[0]) }) {
                return "\(unique[0]), near \(town) +\(unique.count - 2)"
            }
            return "\(unique[0]) +\(unique.count - 1)"
        }
    }

    static func isQualifiedPlaceName(_ name: String) -> Bool {
        name.lowercased().contains(", near ")
    }

    static func isSeaOrOceanName(_ name: String) -> Bool {
        guard !isQualifiedPlaceName(name) else { return false }
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.hasSuffix(" ocean") || normalized.hasSuffix(" sea")
    }

    // MARK: - Deterministic 2 km Clustering

    /// Forms deterministic connected-component clusters where any two locations within
    /// `radiusKilometers` (default 2 km) belong to the same cluster.
    ///
    /// Cluster membership and each cluster's rounded spherical centroid are invariant to input order.
    /// Distinct components are always retained even when their rounded centroids coincide.
    /// Returned clusters are sorted canonically by `center`, breaking ties by `anchor`.
    public static func cluster(
        _ coordinates: [Coordinate?],
        radiusKilometers: Double = clusterRadiusKilometers
    ) -> [Cluster] {
        guard radiusKilometers.isFinite, radiusKilometers >= 0 else { return [] }

        var uniqueIndicesByCoordinate: [Coordinate: [Int]] = [:]
        for (index, coordinate) in coordinates.enumerated() {
            guard let coordinate else { continue }
            uniqueIndicesByCoordinate[coordinate, default: []].append(index)
        }
        guard !uniqueIndicesByCoordinate.isEmpty else { return [] }

        // Sort unique coordinates canonically so clustering and centroid summation are bit-deterministic.
        let uniqueCoordinates = uniqueIndicesByCoordinate.keys.sorted(by: coordinatePrecedes)
        var unionFind = UnionFind(count: uniqueCoordinates.count)

        // Exact geodesic bound: on a sphere, |lat1 - lat2| <= centralAngle always (antimeridian- and pole-safe).
        let maxLatitudeDelta = radiusKilometers / earthRadiusKilometers * (180.0 / Double.pi) + 1e-9
        for i in 0..<uniqueCoordinates.count {
            let from = uniqueCoordinates[i]
            var j = i + 1
            while j < uniqueCoordinates.count {
                let to = uniqueCoordinates[j]
                if to.latitude - from.latitude > maxLatitudeDelta { break }
                if isWithinDistance(from, to, kilometers: radiusKilometers) {
                    unionFind.union(i, j)
                }
                j += 1
            }
        }

        var componentUniqueIndices: [Int: [Int]] = [:]
        for uniqueIndex in 0..<uniqueCoordinates.count {
            let root = unionFind.find(uniqueIndex)
            componentUniqueIndices[root, default: []].append(uniqueIndex)
        }

        // Compute deterministic rounded spherical centroids while keeping every distinct component
        // separate even when two distinct components round to the same centroid.
        var clusters: [Cluster] = []
        clusters.reserveCapacity(componentUniqueIndices.count)
        for uniqueIndexes in componentUniqueIndices.values {
            let sortedUniqueIndexes = uniqueIndexes.sorted()
            var weightedCoords: [(coordinate: Coordinate, weight: Int)] = []
            var memberIndices: [Int] = []
            weightedCoords.reserveCapacity(sortedUniqueIndexes.count)
            for uniqueIndex in sortedUniqueIndexes {
                let coordinate = uniqueCoordinates[uniqueIndex]
                let indices = uniqueIndicesByCoordinate[coordinate, default: []]
                weightedCoords.append((coordinate, indices.count))
                memberIndices.append(contentsOf: indices)
            }
            let center = sphericalCenter(of: weightedCoords)
            let anchor = uniqueCoordinates[sortedUniqueIndexes[0]]
            clusters.append(Cluster(center: center, anchor: anchor, memberIndices: memberIndices.sorted()))
        }

        return clusters.sorted { lhs, rhs in
            if lhs.center != rhs.center {
                return lhs.center < rhs.center
            }
            return coordinatePrecedes(lhs.anchor, rhs.anchor)
        }
    }

    public static func cluster(
        _ coordinates: [Coordinate],
        radiusKilometers: Double = clusterRadiusKilometers
    ) -> [Cluster] {
        cluster(coordinates.map { Optional($0) }, radiusKilometers: radiusKilometers)
    }

    public static func cluster<Element>(
        _ elements: [Element],
        radiusKilometers: Double = clusterRadiusKilometers,
        coordinate: (Element) -> Coordinate?
    ) -> [Cluster] {
        cluster(elements.map(coordinate), radiusKilometers: radiusKilometers)
    }

    /// Builds local place summaries for media items without issuing any network requests.
    public static func places(
        for items: [MediaGrouping.Item],
        savedNames: SavedNames = .init(),
        radiusKilometers: Double = clusterRadiusKilometers
    ) -> [PlaceSummary] {
        let clusters = cluster(items, radiusKilometers: radiusKilometers) { Coordinate($0.metadata) }
        return clusters.map { cluster in
            let saved = savedNames.name(for: cluster.center)
            let urls = cluster.memberIndices.map { items[$0].url }
            return PlaceSummary(
                center: cluster.center,
                savedName: saved,
                displayName: saved ?? coordinateFallback(cluster.center),
                urls: urls
            )
        }
    }

    private static func coordinatePrecedes(_ lhs: Coordinate, _ rhs: Coordinate) -> Bool {
        if lhs.latitude != rhs.latitude { return lhs.latitude < rhs.latitude }
        return lhs.longitude < rhs.longitude
    }

    private static func sphericalCenter(of weighted: [(coordinate: Coordinate, weight: Int)]) -> RoundedCoordinate {
        precondition(!weighted.isEmpty)
        if weighted.count == 1 {
            return weighted[0].coordinate.rounded
        }
        let radiansPerDegree = Double.pi / 180.0
        var sumX = 0.0
        var sumY = 0.0
        var sumZ = 0.0
        for entry in weighted {
            let lat = entry.coordinate.latitude * radiansPerDegree
            let lon = entry.coordinate.longitude * radiansPerDegree
            let cosLat = cos(lat)
            let weight = Double(entry.weight)
            sumX += weight * cosLat * cos(lon)
            sumY += weight * cosLat * sin(lon)
            sumZ += weight * sin(lat)
        }
        let horizontal = hypot(sumX, sumY)
        let norm = hypot(horizontal, sumZ)
        guard norm > 1e-12 else {
            return weighted[0].coordinate.rounded
        }
        let normalizedY = abs(sumY) < 1e-12 ? 0.0 : sumY
        let latDegrees = atan2(sumZ, horizontal) / radiansPerDegree
        let lonDegrees = atan2(normalizedY, sumX) / radiansPerDegree
        guard let center = Coordinate(latitude: latDegrees, longitude: lonDegrees) else {
            return weighted[0].coordinate.rounded
        }
        return center.rounded
    }

    private struct UnionFind {
        private var parent: [Int]
        private var rank: [Int]

        init(count: Int) {
            parent = Array(0..<count)
            rank = Array(repeating: 0, count: count)
        }

        mutating func find(_ index: Int) -> Int {
            var root = index
            while parent[root] != root {
                root = parent[root]
            }
            var current = index
            while parent[current] != root {
                let next = parent[current]
                parent[current] = root
                current = next
            }
            return root
        }

        mutating func union(_ a: Int, _ b: Int) {
            let rootA = find(a)
            let rootB = find(b)
            guard rootA != rootB else { return }
            if rank[rootA] < rank[rootB] {
                parent[rootA] = rootB
            } else if rank[rootA] > rank[rootB] {
                parent[rootB] = rootA
            } else {
                parent[rootB] = rootA
                rank[rootA] += 1
            }
        }
    }

    // MARK: - Retry Delay Calculation

    static func retryDelay(
        forRetryIndex attempt: Int,
        initial: Duration,
        max maxDelay: Duration,
        multiplier: Double,
        minimumDelay: Duration = .zero
    ) -> Duration {
        let floor = max(.zero, minimumDelay)
        guard initial > .zero, maxDelay > .zero else { return floor }
        let cap = max(initial, maxDelay)
        var current = min(initial, cap)
        guard attempt > 0, multiplier.isFinite, multiplier > 1 else { return max(floor, current) }
        let capSeconds = seconds(of: cap)
        for _ in 0..<attempt {
            let nextSeconds = seconds(of: current) * multiplier
            if !nextSeconds.isFinite || nextSeconds >= capSeconds {
                return max(floor, cap)
            }
            current = .seconds(nextSeconds)
        }
        return max(floor, min(current, cap))
    }

    private static func seconds(of duration: Duration) -> Double {
        let (wholeSeconds, attoseconds) = duration.components
        return Double(wholeSeconds) + Double(attoseconds) / 1e18
    }

    // MARK: - Opt-In Serial Lookup Service

    /// Coordinates opt-in reverse geocoding, serial pacing, bounded retry/backoff and saved-name caching.
    ///
    /// Lookup is disabled by default (`LookupConfiguration.disabled`) and no system resolver is
    /// constructed implicitly. Callers must explicitly enable lookup and supply a `PlaceNameResolver`
    /// (for example `ApplePlaceNameResolver()` in production or a stub in tests).
    public actor LookupService {
        public private(set) var configuration: LookupConfiguration
        public private(set) var savedNames: SavedNames

        private enum InvalidationReason: Sendable {
            case cleared
            case disabled
        }

        private enum TurnOutcome: Sendable {
            case acquired
            case invalidated(InvalidationReason)
        }

        private let resolver: (any PlaceNameResolver)?
        private let sleep: Sleep
        private var hasIssuedRequest = false
        private var batchGeneration: UInt64 = 0
        private var lastInvalidationReason: InvalidationReason = .cleared
        private var activeSleepTask: Task<Void, any Error>?

        // Explicit FIFO gate prevents Swift actor reentrancy from overlapping resolver calls.
        private var isBusy = false
        private var waiters: [(id: UUID, continuation: CheckedContinuation<TurnOutcome, any Error>)] = []

        /// Exposed internally so tests can wait deterministically for a queued batch to enqueue.
        var pendingWaiterCount: Int { waiters.count }

        public init(
            configuration: LookupConfiguration = .disabled,
            savedNames: SavedNames = .init(),
            resolver: (any PlaceNameResolver)? = nil,
            sleep: @escaping Sleep = MediaPlaces.defaultSleep
        ) {
            self.configuration = configuration
            self.savedNames = savedNames
            self.resolver = resolver
            self.sleep = sleep
        }

        public func setEnabled(_ enabled: Bool) {
            configuration = configuration.withEnabled(enabled)
            if !enabled {
                invalidatePendingBatches(reason: .disabled)
            }
        }

        public func updateConfiguration(_ configuration: LookupConfiguration) {
            self.configuration = configuration
            if !configuration.isEnabled {
                invalidatePendingBatches(reason: .disabled)
            }
        }

        public func savedName(for coordinate: RoundedCoordinate) -> String? {
            savedNames.name(for: coordinate)
        }

        public func displayName(for coordinate: RoundedCoordinate) -> String {
            MediaPlaces.displayName(for: coordinate, savedNames: savedNames)
        }

        public func saveName(_ name: String?, for coordinate: RoundedCoordinate) {
            savedNames.setName(name, for: coordinate)
        }

        public func replaceSavedNames(_ savedNames: SavedNames) {
            self.savedNames = savedNames
            invalidatePendingBatches(reason: .cleared)
        }

        public func clearSavedNames() {
            savedNames.clear()
            invalidatePendingBatches(reason: .cleared)
        }

        public func persistedSavedNames() -> [String: String]? {
            savedNames.persistedDictionary
        }

        public func resolve(
            _ clusters: [Cluster],
            onUpdate: (@Sendable (RoundedCoordinate, String) async -> Void)? = nil
        ) async throws -> ResolutionReport {
            try await resolve(clusters.map(\.center), onUpdate: onUpdate)
        }

        public func resolve(
            _ items: [MediaGrouping.Item],
            radiusKilometers: Double = MediaPlaces.clusterRadiusKilometers,
            onUpdate: (@Sendable (RoundedCoordinate, String) async -> Void)? = nil
        ) async throws -> ResolutionReport {
            let clusters = MediaPlaces.cluster(items, radiusKilometers: radiusKilometers) { Coordinate($0.metadata) }
            return try await resolve(clusters, onUpdate: onUpdate)
        }

        /// Resolves unique rounded coordinates serially.
        ///
        /// - Cached saved names are always returned without invoking `resolver` or `sleep`.
        /// - When lookup is disabled or no resolver was supplied, uncached coordinates return
        ///   `.skippedDisabled` with coordinate fallbacks and zero network calls.
        /// - Clearing/replacing saved names or disabling lookup invalidates active and queued batches.
        /// - Failures and no-result responses are never persisted as saved names, so later opens retry.
        public func resolve(
            _ coordinates: [RoundedCoordinate],
            onUpdate: (@Sendable (RoundedCoordinate, String) async -> Void)? = nil
        ) async throws -> ResolutionReport {
            var unique: [RoundedCoordinate] = []
            var seen: Set<RoundedCoordinate> = []
            unique.reserveCapacity(coordinates.count)
            for coordinate in coordinates where seen.insert(coordinate).inserted {
                unique.append(coordinate)
            }

            guard !unique.isEmpty else {
                return ResolutionReport(entries: [], savedNames: savedNames, requestsAttempted: 0)
            }

            // Fast path when disabled or no resolver: reuse saved names and return fallbacks immediately.
            if !configuration.isEnabled || resolver == nil {
                return disabledReport(for: unique)
            }

            let myGeneration = batchGeneration
            let turn = try await acquireTurn(generation: myGeneration)
            guard case .acquired = turn else {
                if case .invalidated(let reason) = turn {
                    return invalidatedReport(for: unique, reason: reason)
                }
                return invalidatedReport(for: unique, reason: effectiveInvalidationReason)
            }
            defer { releaseTurn() }
            try Task.checkCancellation()

            var entries: [ResolutionEntry] = []
            entries.reserveCapacity(unique.count)
            var requestsAttempted = 0
            var batchThrottled = false

            for coordinate in unique {
                try Task.checkCancellation()

                if myGeneration != batchGeneration {
                    entries.append(
                        invalidatedEntry(
                            for: coordinate,
                            reason: effectiveInvalidationReason,
                            allowCachedWhenDisabled: true
                        )
                    )
                    continue
                }

                if let cached = savedNames.name(for: coordinate) {
                    entries.append(ResolutionEntry(coordinate: coordinate, status: .cached(cached), displayName: cached))
                    continue
                }

                guard configuration.isEnabled, let resolver else {
                    entries.append(
                        ResolutionEntry(
                            coordinate: coordinate,
                            status: .skippedDisabled,
                            displayName: MediaPlaces.coordinateFallback(coordinate)
                        )
                    )
                    continue
                }

                if batchThrottled {
                    entries.append(
                        ResolutionEntry(
                            coordinate: coordinate,
                            status: .throttled,
                            displayName: MediaPlaces.coordinateFallback(coordinate)
                        )
                    )
                    continue
                }

                let outcome = try await lookupSingle(
                    coordinate,
                    using: resolver,
                    generation: myGeneration,
                    onUpdate: onUpdate
                )
                requestsAttempted += outcome.attempts
                entries.append(outcome.entry)
                if case .throttled = outcome.entry.status, configuration.stopBatchOnThrottleExhaustion {
                    batchThrottled = true
                }
            }

            return ResolutionReport(entries: entries, savedNames: savedNames, requestsAttempted: requestsAttempted)
        }

        private var effectiveInvalidationReason: InvalidationReason {
            configuration.isEnabled ? lastInvalidationReason : .disabled
        }

        private func invalidatePendingBatches(reason: InvalidationReason) {
            batchGeneration &+= 1
            lastInvalidationReason = reason
            activeSleepTask?.cancel()
            activeSleepTask = nil
            let pending = waiters
            waiters.removeAll()
            for waiter in pending {
                waiter.continuation.resume(returning: .invalidated(reason))
            }
        }

        private func disabledReport(for coordinates: [RoundedCoordinate]) -> ResolutionReport {
            let entries = coordinates.map { coordinate -> ResolutionEntry in
                if let cached = savedNames.name(for: coordinate) {
                    return ResolutionEntry(coordinate: coordinate, status: .cached(cached), displayName: cached)
                }
                return ResolutionEntry(
                    coordinate: coordinate,
                    status: .skippedDisabled,
                    displayName: MediaPlaces.coordinateFallback(coordinate)
                )
            }
            return ResolutionReport(entries: entries, savedNames: savedNames, requestsAttempted: 0)
        }

        private func invalidatedEntry(
            for coordinate: RoundedCoordinate,
            reason: InvalidationReason,
            allowCachedWhenDisabled: Bool
        ) -> ResolutionEntry {
            switch reason {
            case .disabled:
                if allowCachedWhenDisabled, let cached = savedNames.name(for: coordinate) {
                    return ResolutionEntry(coordinate: coordinate, status: .cached(cached), displayName: cached)
                }
                return ResolutionEntry(
                    coordinate: coordinate,
                    status: .skippedDisabled,
                    displayName: MediaPlaces.coordinateFallback(coordinate)
                )
            case .cleared:
                return ResolutionEntry(
                    coordinate: coordinate,
                    status: .invalidated,
                    displayName: MediaPlaces.coordinateFallback(coordinate)
                )
            }
        }

        private func invalidatedReport(
            for coordinates: [RoundedCoordinate],
            reason: InvalidationReason
        ) -> ResolutionReport {
            if reason == .disabled {
                return disabledReport(for: coordinates)
            }
            let entries = coordinates.map {
                invalidatedEntry(for: $0, reason: .cleared, allowCachedWhenDisabled: false)
            }
            return ResolutionReport(entries: entries, savedNames: savedNames, requestsAttempted: 0)
        }

        private func sleepUnlessInvalidated(_ duration: Duration, generation: UInt64) async throws -> Bool {
            try Task.checkCancellation()
            guard generation == batchGeneration, configuration.isEnabled else { return false }
            guard duration > .zero else { return true }

            let sleepFn = self.sleep
            let task = Task {
                try await sleepFn(duration)
            }
            activeSleepTask = task
            defer {
                if activeSleepTask == task {
                    activeSleepTask = nil
                }
            }

            do {
                try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
            } catch is CancellationError {
                if Task.isCancelled {
                    throw CancellationError()
                }
                if generation != batchGeneration || !configuration.isEnabled {
                    return false
                }
                throw CancellationError()
            }

            try Task.checkCancellation()
            return generation == batchGeneration && configuration.isEnabled
        }

        private func lookupSingle(
            _ coordinate: RoundedCoordinate,
            using resolver: any PlaceNameResolver,
            generation: UInt64,
            onUpdate: (@Sendable (RoundedCoordinate, String) async -> Void)?
        ) async throws -> (entry: ResolutionEntry, attempts: Int) {
            var attempts = 0
            let maxRetries = configuration.maxRetries

            for attempt in 0...maxRetries {
                try Task.checkCancellation()

                guard generation == batchGeneration, configuration.isEnabled else {
                    return (
                        invalidatedEntry(
                            for: coordinate,
                            reason: effectiveInvalidationReason,
                            allowCachedWhenDisabled: false
                        ),
                        attempts
                    )
                }

                // Pace consecutive requests after at least one request has been issued (on the first attempt).
                if attempt == 0, hasIssuedRequest, configuration.requestInterval > .zero {
                    let stillValid = try await sleepUnlessInvalidated(configuration.requestInterval, generation: generation)
                    guard stillValid else {
                        return (
                            invalidatedEntry(
                                for: coordinate,
                                reason: effectiveInvalidationReason,
                                allowCachedWhenDisabled: false
                            ),
                            attempts
                        )
                    }
                    if let cached = savedNames.name(for: coordinate) {
                        return (ResolutionEntry(coordinate: coordinate, status: .cached(cached), displayName: cached), attempts)
                    }
                }

                hasIssuedRequest = true
                attempts += 1

                do {
                    let placemark = try await resolver.resolve(coordinate)
                    // Recheck task cancellation before persisting or notifying so a cancelled task
                    // never saves a late resolver result.
                    try Task.checkCancellation()

                    guard generation == batchGeneration, configuration.isEnabled else {
                        return (
                            invalidatedEntry(
                                for: coordinate,
                                reason: effectiveInvalidationReason,
                                allowCachedWhenDisabled: false
                            ),
                            attempts
                        )
                    }

                    if let placemark, let name = MediaPlaces.chooseName(from: placemark) {
                        savedNames.setName(name, for: coordinate)
                        if let onUpdate {
                            await onUpdate(coordinate, name)
                        }
                        return (ResolutionEntry(coordinate: coordinate, status: .resolved(name), displayName: name), attempts)
                    }
                    return (
                        ResolutionEntry(
                            coordinate: coordinate,
                            status: .notFound,
                            displayName: MediaPlaces.coordinateFallback(coordinate)
                        ),
                        attempts
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as PlaceLookupError {
                    try Task.checkCancellation()
                    guard generation == batchGeneration, configuration.isEnabled else {
                        return (
                            invalidatedEntry(
                                for: coordinate,
                                reason: effectiveInvalidationReason,
                                allowCachedWhenDisabled: false
                            ),
                            attempts
                        )
                    }

                    switch error {
                    case .throttled:
                        if attempt < maxRetries {
                            let delay = MediaPlaces.retryDelay(
                                forRetryIndex: attempt,
                                initial: configuration.initialRetryDelay,
                                max: configuration.maxRetryDelay,
                                multiplier: configuration.backoffMultiplier,
                                minimumDelay: configuration.requestInterval
                            )
                            let stillValid = try await sleepUnlessInvalidated(delay, generation: generation)
                            guard stillValid else {
                                return (
                                    invalidatedEntry(
                                        for: coordinate,
                                        reason: effectiveInvalidationReason,
                                        allowCachedWhenDisabled: false
                                    ),
                                    attempts
                                )
                            }
                            continue
                        }
                        return (
                            ResolutionEntry(
                                coordinate: coordinate,
                                status: .throttled,
                                displayName: MediaPlaces.coordinateFallback(coordinate)
                            ),
                            attempts
                        )
                    case .transient(let message):
                        if attempt < maxRetries {
                            let delay = MediaPlaces.retryDelay(
                                forRetryIndex: attempt,
                                initial: configuration.initialRetryDelay,
                                max: configuration.maxRetryDelay,
                                multiplier: configuration.backoffMultiplier,
                                minimumDelay: configuration.requestInterval
                            )
                            let stillValid = try await sleepUnlessInvalidated(delay, generation: generation)
                            guard stillValid else {
                                return (
                                    invalidatedEntry(
                                        for: coordinate,
                                        reason: effectiveInvalidationReason,
                                        allowCachedWhenDisabled: false
                                    ),
                                    attempts
                                )
                            }
                            continue
                        }
                        return (
                            ResolutionEntry(
                                coordinate: coordinate,
                                status: .failed(message),
                                displayName: MediaPlaces.coordinateFallback(coordinate)
                            ),
                            attempts
                        )
                    case .failed(let message):
                        return (
                            ResolutionEntry(
                                coordinate: coordinate,
                                status: .failed(message),
                                displayName: MediaPlaces.coordinateFallback(coordinate)
                            ),
                            attempts
                        )
                    }
                } catch {
                    try Task.checkCancellation()
                    guard generation == batchGeneration, configuration.isEnabled else {
                        return (
                            invalidatedEntry(
                                for: coordinate,
                                reason: effectiveInvalidationReason,
                                allowCachedWhenDisabled: false
                            ),
                            attempts
                        )
                    }
                    return (
                        ResolutionEntry(
                            coordinate: coordinate,
                            status: .failed(FailureText.loggedReason(for: error, doing: "look up a place name")),
                            displayName: MediaPlaces.coordinateFallback(coordinate)
                        ),
                        attempts
                    )
                }
            }

            return (
                ResolutionEntry(
                    coordinate: coordinate,
                    status: .failed("Place lookup exhausted retries."),
                    displayName: MediaPlaces.coordinateFallback(coordinate)
                ),
                attempts
            )
        }

        private func acquireTurn(generation: UInt64) async throws -> TurnOutcome {
            try Task.checkCancellation()
            guard generation == batchGeneration else {
                return .invalidated(effectiveInvalidationReason)
            }
            if !isBusy {
                isBusy = true
                return .acquired
            }
            let waiterID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TurnOutcome, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if generation != batchGeneration {
                        continuation.resume(returning: .invalidated(effectiveInvalidationReason))
                        return
                    }
                    waiters.append((waiterID, continuation))
                }
            } onCancel: {
                Task { await self.cancelWaiter(waiterID) }
            }
        }

        private func cancelWaiter(_ id: UUID) {
            if let index = waiters.firstIndex(where: { $0.id == id }) {
                let waiter = waiters.remove(at: index)
                waiter.continuation.resume(throwing: CancellationError())
            }
        }

        private func releaseTurn() {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.continuation.resume(returning: .acquired)
                return
            }
            isBusy = false
        }
    }
}
