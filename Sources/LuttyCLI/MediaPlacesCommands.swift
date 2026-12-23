import Foundation
import LuttyCore

enum MediaPlacesCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let resolve = command["resolve"] != nil
        let clear = command["clear"] != nil
        if resolve && clear {
            throw CLIError.usage("Use either --resolve or --clear, not both.")
        }

        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        // Keep place inspection and lookup free of metadata-cache writes.
        let metadata = try await MediaMetadataReader.readCatalog(urls, readOnly: true)
        let items = urls.map { MediaGrouping.Item(url: $0, metadata: metadata[$0]) }
        let clusters = MediaPlaces.cluster(items) { MediaPlaces.Coordinate($0.metadata) }
        let unlocatedCount = items.count - clusters.reduce(0) { $0 + $1.count }

        if clear {
            let clearedCount = state.savedPlaceNames.count
            var updated = state
            updated.setSavedPlaceNames(.init())
            let placesJSON = placesPayload(for: items, clusters: clusters, savedNames: .init())
            return (
                [
                    "places": placesJSON,
                    "unlocatedCount": unlocatedCount,
                    "savedCount": 0,
                    "clearedCount": clearedCount,
                    "requestsAttempted": 0,
                ],
                state.placeNames == nil ? nil : updated
            )
        }

        if !resolve {
            let savedNames = state.savedPlaceNames
            let placesJSON = placesPayload(for: items, clusters: clusters, savedNames: savedNames)
            return (
                [
                    "places": placesJSON,
                    "unlocatedCount": unlocatedCount,
                    "savedCount": savedNames.count,
                    "requestsAttempted": 0,
                ],
                nil
            )
        }

        let (resolver, configuration) = try makeResolver()
        let service = MediaPlaces.LookupService(
            configuration: configuration,
            savedNames: state.savedPlaceNames,
            resolver: resolver
        )
        let report = try await service.resolve(clusters)
        var updated = state
        updated.setSavedPlaceNames(report.savedNames)
        let placesJSON = placesPayload(for: items, clusters: clusters, savedNames: report.savedNames)
        return (
            [
                "places": placesJSON,
                "unlocatedCount": unlocatedCount,
                "savedCount": report.savedNames.count,
                "requestsAttempted": report.requestsAttempted,
            ],
            updated.placeNames == state.placeNames ? nil : updated
        )
    }

    private static func placesPayload(
        for items: [MediaGrouping.Item],
        clusters: [MediaPlaces.Cluster],
        savedNames: MediaPlaces.SavedNames
    ) -> [[String: Any]] {
        clusters.map { cluster in
            let savedName = savedNames.name(for: cluster.center)
            return [
                "key": cluster.key,
                "latitude": cluster.center.latitude,
                "longitude": cluster.center.longitude,
                "name": savedName ?? MediaPlaces.coordinateFallback(cluster.center),
                "savedName": savedName.map { $0 as Any } ?? NSNull(),
                "count": cluster.count,
                "items": cluster.memberIndices.map { items[$0].url.path },
            ]
        }
    }

    private static func makeResolver() throws -> (any PlaceNameResolver, MediaPlaces.LookupConfiguration) {
        let environment = ProcessInfo.processInfo.environment
        if let fixturePath = environment["LUTTY_PLACES_RESOLVER_FIXTURE"], !fixturePath.isEmpty {
            let requestLogURL = environment["LUTTY_PLACES_REQUEST_LOG"]
                .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: WorkspaceState.path($0)) }
            let resolver = try FixturePlaceNameResolver(
                fixtureURL: URL(fileURLWithPath: WorkspaceState.path(fixturePath)),
                requestLogURL: requestLogURL
            )
            let configuration = MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .zero,
                initialRetryDelay: .zero,
                maxRetryDelay: .zero,
                maxRetries: 0
            )
            return (resolver, configuration)
        }
        return (ApplePlaceNameResolver(), MediaPlaces.LookupConfiguration(isEnabled: true))
    }

    private struct FixturePlaceNameResolver: PlaceNameResolver, Sendable {
        private let entries: [String: MediaPlaces.Placemark]
        private let requestLog: RequestLog?

        init(fixtureURL: URL, requestLogURL: URL?) throws {
            let data: Data
            do {
                data = try Data(contentsOf: fixtureURL)
            } catch {
                throw CLIError.failed("E_PLACES", "Could not read place-name fixture: \(error.localizedDescription)")
            }

            let rawObject: Any
            do {
                rawObject = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw CLIError.failed("E_PLACES", "Could not parse place-name fixture: \(error.localizedDescription)")
            }

            guard let dictionary = rawObject as? [String: Any] else {
                throw CLIError.failed("E_PLACES", "Place-name fixture must be a JSON object.")
            }

            var parsed: [String: MediaPlaces.Placemark] = [:]
            var canonicalKeys: Set<String> = []
            for rawKey in dictionary.keys.sorted() {
                guard let rawValue = dictionary[rawKey] else { continue }
                let canonicalKey = MediaPlaces.RoundedCoordinate(storageKey: rawKey)?.storageKey ?? rawKey
                let isExact = rawKey == canonicalKey

                let placemark: MediaPlaces.Placemark?
                if rawValue is NSNull {
                    placemark = nil
                } else if let name = rawValue as? String {
                    placemark = MediaPlaces.Placemark(locality: name)
                } else if let fields = rawValue as? [String: Any] {
                    placemark = try Self.parsePlacemark(fields)
                } else {
                    throw CLIError.failed(
                        "E_PLACES",
                        "Place-name fixture entry for '\(rawKey)' must be an object, string, or null."
                    )
                }

                if isExact {
                    canonicalKeys.insert(canonicalKey)
                    parsed[canonicalKey] = placemark
                } else if !canonicalKeys.contains(canonicalKey) {
                    parsed[canonicalKey] = placemark
                }
            }

            if let requestLogURL {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: requestLogURL.path, isDirectory: &isDirectory),
                   isDirectory.boolValue {
                    throw CLIError.failed("E_PLACES", "Place-name request log path is a directory.")
                }
                let directory = requestLogURL.deletingLastPathComponent()
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                } catch {
                    throw CLIError.failed(
                        "E_PLACES",
                        "Could not prepare place-name request log directory: \(error.localizedDescription)"
                    )
                }
                self.requestLog = RequestLog(url: requestLogURL)
            } else {
                self.requestLog = nil
            }
            self.entries = parsed
        }

        func resolve(_ coordinate: MediaPlaces.RoundedCoordinate) async throws -> MediaPlaces.Placemark? {
            try Task.checkCancellation()
            try requestLog?.append(coordinate)
            return entries[coordinate.storageKey]
        }

        private static func parsePlacemark(_ fields: [String: Any]) throws -> MediaPlaces.Placemark {
            func optionalString(_ key: String) throws -> String? {
                guard let value = fields[key], !(value is NSNull) else { return nil }
                guard let text = value as? String else {
                    throw CLIError.failed("E_PLACES", "Place-name fixture field '\(key)' must be a string or null.")
                }
                return text
            }

            return MediaPlaces.Placemark(
                locality: try optionalString("locality"),
                subAdministrativeArea: try optionalString("subAdministrativeArea"),
                inlandWater: try optionalString("inlandWater"),
                ocean: try optionalString("ocean"),
                fallbackName: try optionalString("fallbackName")
            )
        }

        private final class RequestLog: @unchecked Sendable {
            private let url: URL
            private let lock = NSLock()

            init(url: URL) {
                self.url = url
            }

            func append(_ coordinate: MediaPlaces.RoundedCoordinate) throws {
                let payload: [String: Any] = [
                    "key": coordinate.storageKey,
                    "latitude": coordinate.latitude,
                    "longitude": coordinate.longitude,
                ]
                var line = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
                line.append(0x0A)

                lock.lock()
                defer { lock.unlock() }
                let directory = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) {
                    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                        throw CLIError.failed("E_PLACES", "Could not create place-name request log.")
                    }
                }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            }
        }
    }
}
