import CoreLocation
import Foundation
#if canImport(MapKit)
import MapKit
#endif
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaPlacesTests {

    // MARK: - Coordinate Rounding, Validation & Fallbacks

    @Test func roundingValidatesBoundsAndUsesCanonicalThreeDecimalKeys() throws {
        #expect(MediaPlaces.Coordinate(latitude: 90.001, longitude: 0) == nil)
        #expect(MediaPlaces.Coordinate(latitude: -90.001, longitude: 0) == nil)
        #expect(MediaPlaces.Coordinate(latitude: 0, longitude: 180.001) == nil)
        #expect(MediaPlaces.Coordinate(latitude: 0, longitude: -180.001) == nil)
        #expect(MediaPlaces.Coordinate(latitude: .nan, longitude: 0) == nil)
        #expect(MediaPlaces.Coordinate(latitude: 0, longitude: .infinity) == nil)

        let sanDiego = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.6616, longitude: -117.3316))
        #expect(sanDiego.latitudeMilliDegrees == 32_662)
        #expect(sanDiego.longitudeMilliDegrees == -117_332)
        #expect(sanDiego.latitude == 32.662)
        #expect(sanDiego.longitude == -117.332)
        #expect(sanDiego.storageKey == "32.662,-117.332")

        let roundTripped = try #require(MediaPlaces.RoundedCoordinate(storageKey: sanDiego.storageKey))
        #expect(roundTripped == sanDiego)

        let exactHalfway = try #require(MediaPlaces.RoundedCoordinate(latitude: 1.0625, longitude: -1.0625))
        #expect(exactHalfway.storageKey == "1.063,-1.063")

        let zero = try #require(MediaPlaces.RoundedCoordinate(latitude: -0.0004, longitude: -0.0))
        #expect(zero.storageKey == "0.000,0.000")

        let smallNegative = try #require(MediaPlaces.RoundedCoordinate(latitude: -0.005, longitude: 0.05))
        #expect(smallNegative.storageKey == "-0.005,0.050")

        #expect(MediaPlaces.RoundedCoordinate(storageKey: "bad") == nil)
        #expect(MediaPlaces.RoundedCoordinate(storageKey: "91.000,0.000") == nil)
        #expect(MediaPlaces.RoundedCoordinate(storageKey: "nan,0.000") == nil)
        #expect(MediaPlaces.RoundedCoordinate(storageKey: "1.0,2.0,3.0") == nil)
    }

    @Test func coordinateFallbackFormatsHemispheresAndZeroCleanly() throws {
        let sanDiego = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        #expect(MediaPlaces.coordinateFallback(sanDiego) == "32.66° N, 117.33° W")

        let sydney = try #require(MediaPlaces.RoundedCoordinate(latitude: -33.868, longitude: 151.209))
        #expect(MediaPlaces.coordinateFallback(sydney) == "33.87° S, 151.21° E")

        let nearZero = try #require(MediaPlaces.Coordinate(latitude: -0.001, longitude: -0.001))
        #expect(MediaPlaces.coordinateFallback(nearZero) == "0.00° N, 0.00° E")
    }

    // MARK: - Deterministic 2 km Clustering

    @Test(arguments: [1.999, 2.0, 2.001])
    func clusteringAppliesExactTwoKilometerBoundary(distance: Double) throws {
        let longitude = distance / MediaPlaces.earthRadiusKilometers / (Double.pi / 180.0)
        let first = try #require(MediaPlaces.Coordinate(latitude: 0, longitude: 0))
        let second = try #require(MediaPlaces.Coordinate(latitude: 0, longitude: longitude))

        let clusters = MediaPlaces.cluster([first, second])
        #expect(clusters.map(\.count) == (distance > 2.0 ? [1, 1] : [2]))
    }

    @Test func clusteringIsOrderIndependentAndHandlesAntimeridian() throws {
        let a1 = try #require(MediaPlaces.Coordinate(latitude: 32.7151, longitude: -117.1611))
        let a2 = try #require(MediaPlaces.Coordinate(latitude: 32.7204, longitude: -117.1652))
        let b1 = try #require(MediaPlaces.Coordinate(latitude: 34.0522, longitude: -118.2437))
        let west = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: 179.995))
        let east = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: -179.995))

        let forward = MediaPlaces.cluster([a1, west, b1, a2, east])
        let reversed = MediaPlaces.cluster([east, a2, b1, west, a1])
        let shuffled = MediaPlaces.cluster([b1, a2, east, a1, west])

        #expect(forward.count == 3)
        #expect(forward.map(\.center) == reversed.map(\.center))
        #expect(forward.map(\.center) == shuffled.map(\.center))
        #expect(forward.map(\.count) == reversed.map(\.count))
        #expect(forward.map(\.count) == shuffled.map(\.count))

        // Antimeridian pair clusters together with center at 180.000°, never 0.000°.
        let antimeridianCenter = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: 180.0))
        #expect(forward.contains { $0.center == antimeridianCenter && $0.count == 2 })
    }

    @Test func clusteringRetainsDistinctClustersWithCoincidingRoundedCentroids() async throws {
        let zeroCenter = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: 0.0))
        let centerCoord = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: 0.0))

        // Default 2 km radius: 12-point ring at 3.0 km radius around (0, 0) forms one component
        // whose spherical centroid rounds to (0.000, 0.000), while (0, 0) itself is > 2 km away.
        let ringRadiusDegrees = 3.0 / MediaPlaces.earthRadiusKilometers * (180.0 / Double.pi)
        var ringCoords: [MediaPlaces.Coordinate] = []
        for step in 0..<12 {
            let theta = Double(step) * (Double.pi / 6.0)
            let coord = try #require(
                MediaPlaces.Coordinate(
                    latitude: ringRadiusDegrees * sin(theta),
                    longitude: ringRadiusDegrees * cos(theta)
                )
            )
            ringCoords.append(coord)
        }

        let input = [centerCoord] + ringCoords
        let clusters = MediaPlaces.cluster(input)
        let reversed = MediaPlaces.cluster(Array(input.reversed()))

        #expect(clusters.count == 2)
        #expect(clusters.map(\.center) == [zeroCenter, zeroCenter])
        #expect(clusters[0].anchor != clusters[1].anchor)
        #expect(clusters.map(\.count) == [12, 1])
        #expect(reversed.map(\.center) == clusters.map(\.center))
        #expect(reversed.map(\.anchor) == clusters.map(\.anchor))
        #expect(reversed.map(\.count) == clusters.map(\.count))

        let items = input.enumerated().map { index, coord in
            locatedItem("/clip-\(index).mov", latitude: coord.latitude, longitude: coord.longitude)
        }
        let summaries = MediaPlaces.places(for: items)
        #expect(summaries.count == 2)
        #expect(summaries.map(\.center) == [zeroCenter, zeroCenter])
        #expect(summaries.map(\.count) == [12, 1])

        // LookupService still issues only one rounded-coordinate request for the shared centroid.
        let resolver = StubPlaceNameResolver(responses: [
            zeroCenter: [.success(MediaPlaces.Placemark(locality: "Null Island"))],
        ])
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .zero),
            resolver: resolver,
            sleep: { _ in }
        )
        let report = try await service.resolve(clusters)
        #expect(report.requestsAttempted == 1)
        #expect(await resolver.requestedCoordinates() == [zeroCenter])

        // Custom 50 m radius: two points ~54.5 m apart both round to (0.000, 0.000) but stay distinct.
        let nearbyCoord = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: 0.00049))
        let closeClusters = MediaPlaces.cluster([centerCoord, nearbyCoord], radiusKilometers: 0.05)
        #expect(closeClusters.count == 2)
        #expect(closeClusters.map(\.center) == [zeroCenter, zeroCenter])
        #expect(closeClusters.map(\.anchor) == [centerCoord, nearbyCoord])
    }

    // MARK: - Placemark Name Selection

    @Test func placemarkNameSelectionFollowsTownCountyWaterOceanAndNearForm() {
        let town = MediaPlaces.Placemark(
            locality: "San Diego",
            subAdministrativeArea: "San Diego County",
            inlandWater: "San Diego Bay",
            ocean: "Pacific Ocean"
        )
        #expect(MediaPlaces.chooseName(from: town) == "San Diego")
        #expect(MediaPlaces.chooseName(from: town, nearbyTown: "La Jolla") == "San Diego")

        let countyOnly = MediaPlaces.Placemark(
            locality: "   ",
            subAdministrativeArea: "San Diego County",
            ocean: "Pacific Ocean"
        )
        #expect(MediaPlaces.chooseName(from: countyOnly) == "San Diego County")

        let lakeOnly = MediaPlaces.Placemark(
            inlandWater: "Lake Tahoe",
            ocean: "Pacific Ocean"
        )
        #expect(MediaPlaces.chooseName(from: lakeOnly) == "Lake Tahoe")

        let seaOnly = MediaPlaces.Placemark(ocean: "Pacific Ocean")
        #expect(MediaPlaces.chooseName(from: seaOnly) == "Pacific Ocean")
        #expect(MediaPlaces.chooseName(from: seaOnly, nearbyTown: "San Diego") == "Pacific Ocean, near San Diego")
        #expect(MediaPlaces.chooseName(from: seaOnly, nearbyTown: "  ") == "Pacific Ocean")
        #expect(MediaPlaces.chooseName(from: seaOnly, nearbyTown: "pacific ocean") == "Pacific Ocean")

        let mapKitFallback = MediaPlaces.Placemark(fallbackName: "Yosemite Valley")
        #expect(MediaPlaces.chooseName(from: mapKitFallback) == "Yosemite Valley")

        let empty = MediaPlaces.Placemark(locality: " ", ocean: "\n")
        #expect(MediaPlaces.chooseName(from: empty) == nil)
    }

    // MARK: - Persistent Saved-Name Representation

    @Test func savedNamesRoundTripsWithOptionalLibraryAndWorkspaceDictionaryFields() throws {
        struct LegacySnapshot: Codable {
            var version: Int = 1
        }
        struct ModernLibrarySnapshot: Codable, Equatable {
            var version: Int = 1
            var placeNames: [String: String]? = nil
        }
        struct TypedWorkspaceSnapshot: Codable, Equatable {
            var version: Int = 1
            var placeNames: MediaPlaces.SavedNames? = nil
        }

        // Older snapshot without placeNames decodes cleanly with nil.
        let legacyData = try JSONEncoder().encode(LegacySnapshot())
        let decodedLegacy = try JSONDecoder().decode(TypedWorkspaceSnapshot.self, from: legacyData)
        #expect(decodedLegacy.placeNames == nil)
        let decodedLegacyLibrary = try JSONDecoder().decode(ModernLibrarySnapshot.self, from: legacyData)
        #expect(decodedLegacyLibrary.placeNames == nil)

        // Empty dictionary decodes and normalizes to nil persistedDictionary.
        let emptyDictData = try JSONEncoder().encode(ModernLibrarySnapshot(placeNames: [:]))
        let decodedEmptyLibrary = try JSONDecoder().decode(ModernLibrarySnapshot.self, from: emptyDictData)
        #expect(MediaPlaces.SavedNames(decodedEmptyLibrary.placeNames).isEmpty)
        #expect(MediaPlaces.SavedNames(decodedEmptyLibrary.placeNames).persistedDictionary == nil)

        // SavedNames sanitizes persisted dictionaries and matches raw [String: String] wire format.
        let coord = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.66, longitude: -117.33))
        var saved = MediaPlaces.SavedNames([
            "32.66,-117.33": "  San Diego  ",
            "bad-key": "Ignored",
            "0.000,0.000": "   ",
        ])
        #expect(saved.count == 1)
        #expect(saved.name(for: coord) == "San Diego")
        #expect(saved.persistedDictionary == ["32.660,-117.330": "San Diego"])

        let dictSnapshotData = try JSONEncoder().encode(
            ModernLibrarySnapshot(placeNames: saved.persistedDictionary)
        )
        let decodedTyped = try JSONDecoder().decode(TypedWorkspaceSnapshot.self, from: dictSnapshotData)
        #expect(decodedTyped.placeNames == saved)

        let typedSnapshotData = try JSONEncoder().encode(
            TypedWorkspaceSnapshot(placeNames: saved)
        )
        let decodedDict = try JSONDecoder().decode(ModernLibrarySnapshot.self, from: typedSnapshotData)
        #expect(decodedDict.placeNames == ["32.660,-117.330": "San Diego"])

        // Clearing returns nil persistedDictionary so optional fields omit empty state.
        saved.clear()
        #expect(saved.isEmpty)
        #expect(saved.persistedDictionary == nil)
    }

    // MARK: - Nearest Saved Name & Group Place Labels

    @Test func nearestSavedNamePrefersExactHitRespectsRadiusAndBreaksTiesCanonically() throws {
        let origin = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: 0.0))
        let originRounded = origin.rounded

        // Empty saved names always returns nil.
        let empty = MediaPlaces.SavedNames()
        #expect(empty.nearestName(for: origin) == nil)
        #expect(empty.nearestName(for: originRounded) == nil)

        // Exact rounded hit takes priority over nearby entries.
        let neighborRounded = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: 0.001))
        var exactAndNeighbor = MediaPlaces.SavedNames()
        exactAndNeighbor.setName("Origin", for: originRounded)
        exactAndNeighbor.setName("Neighbor", for: neighborRounded)

        let roundsToOrigin = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: 0.0004))
        #expect(exactAndNeighbor.nearestName(for: roundsToOrigin) == "Origin")
        #expect(exactAndNeighbor.nearestName(for: originRounded) == "Origin")
        #expect(exactAndNeighbor.nearestName(for: neighborRounded) == "Neighbor")

        // Nearby match within 2 km succeeds; just outside 2 km returns nil.
        var originOnly = MediaPlaces.SavedNames()
        originOnly.setName("Origin", for: originRounded)

        let justInsideLon = 1.999 / MediaPlaces.earthRadiusKilometers / (Double.pi / 180.0)
        let justOutsideLon = 2.001 / MediaPlaces.earthRadiusKilometers / (Double.pi / 180.0)
        let justInside = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: justInsideLon))
        let justOutside = try #require(MediaPlaces.Coordinate(latitude: 0.0, longitude: justOutsideLon))
        #expect(originOnly.nearestName(for: justInside) == "Origin")
        #expect(originOnly.nearestName(for: justOutside) == nil)

        // RoundedCoordinate overload checks exact match then proximity radius (~1.89 km vs ~2.0015 km).
        let roundedInside = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: 0.017))
        let roundedOutside = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: 0.018))
        #expect(originOnly.nearestName(for: roundedInside) == "Origin")
        #expect(originOnly.nearestName(for: roundedOutside) == nil)

        // Equidistant tie-break picks smaller RoundedCoordinate canonically (latitude then longitude).
        let west = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: -0.010))
        let east = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.0, longitude: 0.010))
        var eastWest = MediaPlaces.SavedNames()
        eastWest.setName("East", for: east)
        eastWest.setName("West", for: west)
        #expect(eastWest.nearestName(for: origin) == "West")
        #expect(eastWest.nearestName(for: originRounded) == "West")

        let south = try #require(MediaPlaces.RoundedCoordinate(latitude: -0.010, longitude: 0.0))
        let north = try #require(MediaPlaces.RoundedCoordinate(latitude: 0.010, longitude: 0.0))
        var northSouth = MediaPlaces.SavedNames()
        northSouth.setName("North", for: north)
        northSouth.setName("South", for: south)
        #expect(northSouth.nearestName(for: origin) == "South")
        #expect(northSouth.nearestName(for: originRounded) == "South")

        // Invalid, negative, NaN and infinite radii always return nil.
        for badRadius in [-0.001, -2.0, Double.nan, .infinity, -.infinity] {
            #expect(originOnly.nearestName(for: origin, withinKilometers: badRadius) == nil)
            #expect(originOnly.nearestName(for: justInside, withinKilometers: badRadius) == nil)
            #expect(originOnly.nearestName(for: originRounded, withinKilometers: badRadius) == nil)
            #expect(originOnly.nearestName(for: roundedInside, withinKilometers: badRadius) == nil)
        }
    }

    @Test func groupPlaceLabelSummarizesSavedPlacesWithoutReturningRawCoordinates() throws {
        let sd = try #require(MediaPlaces.Coordinate(latitude: 32.715, longitude: -117.161))
        let sdNearby = try #require(MediaPlaces.Coordinate(latitude: 32.716, longitude: -117.162))
        let sdLower = try #require(MediaPlaces.Coordinate(latitude: 32.900, longitude: -117.100))
        let laJolla = try #require(MediaPlaces.Coordinate(latitude: 32.832, longitude: -117.271))
        let coronado = try #require(MediaPlaces.Coordinate(latitude: 32.685, longitude: -117.183))
        let pacific = try #require(MediaPlaces.Coordinate(latitude: 32.600, longitude: -117.500))
        let northSea = try #require(MediaPlaces.Coordinate(latitude: 56.000, longitude: 3.000))
        let atlantic = try #require(MediaPlaces.Coordinate(latitude: 35.000, longitude: -40.000))
        let alreadyQualified = try #require(MediaPlaces.Coordinate(latitude: 32.500, longitude: -117.600))
        let unnamed = try #require(MediaPlaces.Coordinate(latitude: 34.052, longitude: -118.244))

        var saved = MediaPlaces.SavedNames()
        saved.setName("San Diego", for: sd.rounded)
        saved.setName("san diego", for: sdLower.rounded)
        saved.setName("La Jolla", for: laJolla.rounded)
        saved.setName("Coronado", for: coronado.rounded)
        saved.setName("Pacific Ocean", for: pacific.rounded)
        saved.setName("North Sea", for: northSea.rounded)
        saved.setName("Atlantic Ocean", for: atlantic.rounded)
        saved.setName("Pacific Ocean, near San Diego", for: alreadyQualified.rounded)

        // Empty and unnamed inputs never return raw coordinates.
        #expect(MediaPlaces.groupPlaceLabel(for: [MediaPlaces.Coordinate](), savedNames: saved) == nil)
        #expect(MediaPlaces.groupPlaceLabel(for: [unnamed], savedNames: saved) == nil)
        #expect(
            MediaPlaces.groupPlaceLabel(
                for: [
                    MediaGrouping.Item(url: URL(fileURLWithPath: "/no-gps.mov")),
                    locatedItem("/unnamed.mov", latitude: unnamed.latitude, longitude: unnamed.longitude),
                ],
                savedNames: saved
            ) == nil
        )

        // Single place (including proximity match within 2 km and mixed with unnamed/unlocated items).
        #expect(MediaPlaces.groupPlaceLabel(for: [sdNearby], savedNames: saved) == "San Diego")
        #expect(
            MediaPlaces.groupPlaceLabel(
                for: [
                    MediaGrouping.Item(url: URL(fileURLWithPath: "/no-gps.mov")),
                    locatedItem("/unnamed.mov", latitude: unnamed.latitude, longitude: unnamed.longitude),
                    locatedItem("/sd.mov", latitude: sdNearby.latitude, longitude: sdNearby.longitude),
                ],
                savedNames: saved
            ) == "San Diego"
        )

        // Ocean + town in either order uses ", near ".
        #expect(MediaPlaces.groupPlaceLabel(for: [pacific, sd], savedNames: saved) == "Pacific Ocean, near San Diego")
        #expect(MediaPlaces.groupPlaceLabel(for: [sd, pacific], savedNames: saved) == "Pacific Ocean, near San Diego")
        #expect(MediaPlaces.groupPlaceLabel(for: [northSea, sd], savedNames: saved) == "North Sea, near San Diego")
        #expect(MediaPlaces.groupPlaceLabel(for: [sd, northSea], savedNames: saved) == "North Sea, near San Diego")

        // Already-qualified ", near " name is never double-qualified.
        #expect(MediaPlaces.groupPlaceLabel(for: [alreadyQualified], savedNames: saved) == "Pacific Ocean, near San Diego")
        #expect(
            MediaPlaces.groupPlaceLabel(for: [alreadyQualified, laJolla], savedNames: saved)
                == "Pacific Ocean, near San Diego, La Jolla"
        )
        #expect(
            MediaPlaces.groupPlaceLabel(for: [laJolla, alreadyQualified], savedNames: saved)
                == "La Jolla, Pacific Ocean, near San Diego"
        )
        #expect(
            MediaPlaces.groupPlaceLabel(for: [pacific, alreadyQualified], savedNames: saved)
                == "Pacific Ocean, Pacific Ocean, near San Diego"
        )
        #expect(
            MediaPlaces.groupPlaceLabel(for: [alreadyQualified, pacific], savedNames: saved)
                == "Pacific Ocean, near San Diego, Pacific Ocean"
        )
        #expect(
            MediaPlaces.groupPlaceLabel(for: [pacific, alreadyQualified, northSea], savedNames: saved)
                == "Pacific Ocean +2"
        )
        #expect(
            MediaPlaces.groupPlaceLabel(for: [pacific, alreadyQualified, laJolla], savedNames: saved)
                == "Pacific Ocean, near La Jolla +1"
        )

        // Two towns or two oceans join with comma.
        #expect(MediaPlaces.groupPlaceLabel(for: [sd, laJolla], savedNames: saved) == "San Diego, La Jolla")
        #expect(MediaPlaces.groupPlaceLabel(for: [pacific, northSea], savedNames: saved) == "Pacific Ocean, North Sea")

        // Three or more places summarize concisely.
        #expect(MediaPlaces.groupPlaceLabel(for: [sd, laJolla, coronado], savedNames: saved) == "San Diego +2")
        #expect(
            MediaPlaces.groupPlaceLabel(for: [pacific, sd, laJolla], savedNames: saved)
                == "Pacific Ocean, near San Diego +1"
        )
        #expect(MediaPlaces.groupPlaceLabel(for: [pacific, northSea, atlantic], savedNames: saved) == "Pacific Ocean +2")

        // Case-insensitive duplicates collapse while preserving first-appearance casing.
        #expect(MediaPlaces.groupPlaceLabel(for: [sd, sdLower], savedNames: saved) == "San Diego")
        #expect(MediaPlaces.groupPlaceLabel(for: [sdLower, sd], savedNames: saved) == "san diego")
        #expect(MediaPlaces.groupPlaceLabel(for: [sdLower, sd, laJolla], savedNames: saved) == "san diego, La Jolla")
    }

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

    @Test func retriesThrottledRequestsWithCappedExponentialBackoff() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))

        let resolver = StubPlaceNameResolver(responses: [
            coordA: [
                .failure(PlaceLookupError.throttled),
                .failure(PlaceLookupError.throttled),
                .failure(PlaceLookupError.throttled),
                .success(MediaPlaces.Placemark(locality: "San Diego")),
            ],
            coordB: [
                .success(MediaPlaces.Placemark(locality: "Los Angeles")),
            ],
        ])
        let sleeps = SleepRecorder()

        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .seconds(1),
                initialRetryDelay: .seconds(2),
                maxRetryDelay: .seconds(5),
                backoffMultiplier: 2,
                maxRetries: 3
            ),
            resolver: resolver,
            sleep: { await sleeps.record($0) }
        )

        let report = try await service.resolve([coordA, coordB])
        #expect(report.requestsAttempted == 5)
        #expect(report.entries.map(\.status) == [.resolved("San Diego"), .resolved("Los Angeles")])
        // Backoffs for coordA: 2s, 4s, 5s (capped); then 1s pacing before coordB.
        #expect(await sleeps.durations() == [.seconds(2), .seconds(4), .seconds(5), .seconds(1)])
    }

    @Test func exhaustedThrottleStopsBatchAndFailedLookupsAreNeverCached() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let coordC = try #require(MediaPlaces.RoundedCoordinate(latitude: 37.775, longitude: -122.419))

        var preSaved = MediaPlaces.SavedNames()
        preSaved.setName("San Francisco", for: coordC)

        let resolver = StubPlaceNameResolver(responses: [
            coordA: [
                .failure(PlaceLookupError.throttled),
                .failure(PlaceLookupError.throttled),
            ],
            coordB: [
                .success(MediaPlaces.Placemark(locality: "Los Angeles")),
            ],
        ])
        let sleeps = SleepRecorder()

        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .seconds(1),
                initialRetryDelay: .seconds(2),
                maxRetryDelay: .seconds(10),
                backoffMultiplier: 2,
                maxRetries: 1,
                stopBatchOnThrottleExhaustion: true
            ),
            savedNames: preSaved,
            resolver: resolver,
            sleep: { await sleeps.record($0) }
        )

        let report = try await service.resolve([coordA, coordB, coordC])
        #expect(report.requestsAttempted == 2)
        #expect(await resolver.requestedCoordinates() == [coordA, coordA])
        #expect(report.entries == [
            MediaPlaces.ResolutionEntry(coordinate: coordA, status: .throttled, displayName: "32.66° N, 117.33° W"),
            MediaPlaces.ResolutionEntry(coordinate: coordB, status: .throttled, displayName: "34.05° N, 118.24° W"),
            MediaPlaces.ResolutionEntry(coordinate: coordC, status: .cached("San Francisco"), displayName: "San Francisco"),
        ])
        // Failed coordinates are not cached, so a subsequent run retries them cleanly.
        #expect(await service.savedName(for: coordA) == nil)
        #expect(await service.savedName(for: coordB) == nil)
        #expect(await service.savedName(for: coordC) == "San Francisco")

        await resolver.enqueue(coordA, .success(MediaPlaces.Placemark(locality: "San Diego")))
        let retryReport = try await service.resolve([coordA, coordB])
        #expect(retryReport.entries.map(\.status) == [.resolved("San Diego"), .resolved("Los Angeles")])
    }

    @Test func notFoundAndNonRetryableFailureDoNotRetryOrAbortSubsequentPlaces() async throws {
        let oceanVoid = try #require(MediaPlaces.RoundedCoordinate(latitude: 10.000, longitude: -140.000))
        let broken = try #require(MediaPlaces.RoundedCoordinate(latitude: 20.000, longitude: -140.000))
        let valid = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))

        let resolver = StubPlaceNameResolver(responses: [
            oceanVoid: [.success(nil)],
            broken: [.failure(PlaceLookupError.failed("unsupported"))],
            valid: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
        ])
        let sleeps = SleepRecorder()

        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .milliseconds(250),
                initialRetryDelay: .seconds(2),
                maxRetryDelay: .seconds(10),
                backoffMultiplier: 2,
                maxRetries: 2
            ),
            resolver: resolver,
            sleep: { await sleeps.record($0) }
        )

        let report = try await service.resolve([oceanVoid, broken, valid])
        #expect(report.requestsAttempted == 3)
        #expect(await sleeps.durations() == [.milliseconds(250), .milliseconds(250)])
        #expect(report.entries == [
            MediaPlaces.ResolutionEntry(coordinate: oceanVoid, status: .notFound, displayName: "10.00° N, 140.00° W"),
            MediaPlaces.ResolutionEntry(coordinate: broken, status: .failed("unsupported"), displayName: "20.00° N, 140.00° W"),
            MediaPlaces.ResolutionEntry(coordinate: valid, status: .resolved("San Diego"), displayName: "San Diego"),
        ])
        #expect(await service.savedName(for: oceanVoid) == nil)
        #expect(await service.savedName(for: broken) == nil)
        #expect(await service.savedName(for: valid) == "San Diego")
    }

    @Test func concurrentResolveCallsExecuteStrictlySerially() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let coordC = try #require(MediaPlaces.RoundedCoordinate(latitude: 37.775, longitude: -122.419))

        let resolver = StubPlaceNameResolver(
            responses: [
                coordA: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
                coordB: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
                coordC: [.success(MediaPlaces.Placemark(locality: "San Francisco"))],
            ],
            yieldBeforeReturning: true
        )
        let sleeps = SleepRecorder()

        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .milliseconds(500)
            ),
            resolver: resolver,
            sleep: { await sleeps.record($0) }
        )

        async let first = service.resolve([coordA, coordB])
        async let second = service.resolve([coordB, coordC])
        let (report1, report2) = try await (first, second)

        #expect(await resolver.maxInFlightCount() == 1)
        #expect(report1.requestsAttempted + report2.requestsAttempted == 3)
        #expect(await service.savedName(for: coordA) == "San Diego")
        #expect(await service.savedName(for: coordB) == "Los Angeles")
        #expect(await service.savedName(for: coordC) == "San Francisco")
    }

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

    @Test func retriesPreserveMinimumRequestIntervalWhenBackoffIsShorter() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))

        let resolverA = StubPlaceNameResolver(responses: [
            coordA: [
                .failure(PlaceLookupError.throttled),
                .failure(PlaceLookupError.transient("offline")),
                .failure(PlaceLookupError.throttled),
                .success(MediaPlaces.Placemark(locality: "San Diego")),
            ],
        ])
        let sleepsA = SleepRecorder()
        let serviceA = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .seconds(1),
                initialRetryDelay: .milliseconds(200),
                maxRetryDelay: .seconds(2),
                backoffMultiplier: 2,
                maxRetries: 3
            ),
            resolver: resolverA,
            sleep: { await sleepsA.record($0) }
        )

        let reportA = try await serviceA.resolve([coordA])
        #expect(reportA.requestsAttempted == 4)
        #expect(reportA.entries.map(\.status) == [.resolved("San Diego")])
        // Raw backoffs (200 ms, 400 ms, 800 ms) are all below requestInterval (1 s).
        #expect(await sleepsA.durations() == [.seconds(1), .seconds(1), .seconds(1)])

        // Even zero retry backoff must preserve a positive requestInterval on retries.
        let resolverB = StubPlaceNameResolver(responses: [
            coordB: [
                .failure(PlaceLookupError.transient("timeout")),
                .success(MediaPlaces.Placemark(locality: "Los Angeles")),
            ],
        ])
        let sleepsB = SleepRecorder()
        let serviceB = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(
                isEnabled: true,
                requestInterval: .milliseconds(500),
                initialRetryDelay: .zero,
                maxRetryDelay: .zero,
                backoffMultiplier: 2,
                maxRetries: 1
            ),
            resolver: resolverB,
            sleep: { await sleepsB.record($0) }
        )

        let reportB = try await serviceB.resolve([coordB])
        #expect(reportB.requestsAttempted == 2)
        #expect(reportB.entries.map(\.status) == [.resolved("Los Angeles")])
        #expect(await sleepsB.durations() == [.milliseconds(500)])
    }

    @Test func lookupConfigurationValidatesAndClampsInvalidRetryAndPacingSettings() async throws {
        let defaults = MediaPlaces.LookupConfiguration()
        #expect(defaults.isEnabled == false)

        let invalid = MediaPlaces.LookupConfiguration(
            isEnabled: true,
            requestInterval: .seconds(-5),
            initialRetryDelay: .seconds(-2),
            maxRetryDelay: .seconds(-10),
            backoffMultiplier: .nan,
            maxRetries: -3
        )
        #expect(invalid.isEnabled == true)
        #expect(invalid.requestInterval == .zero)
        #expect(invalid.initialRetryDelay == .zero)
        #expect(invalid.maxRetryDelay == .zero)
        #expect(invalid.backoffMultiplier == 1.0)
        #expect(invalid.maxRetries == 0)

        for badMultiplier in [Double.nan, .infinity, -.infinity, -2.0, 0.0, 0.5] {
            let config = MediaPlaces.LookupConfiguration(
                initialRetryDelay: .seconds(5),
                maxRetryDelay: .seconds(2),
                backoffMultiplier: badMultiplier
            )
            #expect(config.maxRetryDelay == .seconds(5))
            #expect(config.backoffMultiplier == 1.0)
        }

        let toggled = defaults.withEnabled(true)
        #expect(defaults.isEnabled == false)
        #expect(toggled.isEnabled == true)
        #expect(toggled.requestInterval == defaults.requestInterval)
        #expect(toggled.maxRetries == defaults.maxRetries)

        // Clamped configuration executes safely with zero retries instead of trapping on negative ranges.
        let coord = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let resolver = StubPlaceNameResolver(responses: [coord: [.failure(PlaceLookupError.throttled)]])
        let service = MediaPlaces.LookupService(
            configuration: invalid,
            resolver: resolver,
            sleep: { _ in }
        )
        let report = try await service.resolve([coord])
        #expect(report.requestsAttempted == 1)
        #expect(report.entries.map(\.status) == [.throttled])
    }

    @Test func cancellationDuringPacingSleepStopsRemainingLookupsAndPreservesEarlierSavedName() async throws {
        let coordA = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let coordB = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let resolver = StubPlaceNameResolver(responses: [
            coordA: [.success(MediaPlaces.Placemark(locality: "San Diego"))],
            coordB: [.success(MediaPlaces.Placemark(locality: "Los Angeles"))],
        ])
        let service = MediaPlaces.LookupService(
            configuration: MediaPlaces.LookupConfiguration(isEnabled: true, requestInterval: .seconds(1)),
            resolver: resolver,
            sleep: { _ in throw CancellationError() }
        )

        await #expect(throws: CancellationError.self) {
            try await service.resolve([coordA, coordB])
        }
        #expect(await resolver.requestedCoordinates() == [coordA])
        #expect(await service.savedName(for: coordA) == "San Diego")
        #expect(await service.savedName(for: coordB) == nil)
    }

    // MARK: - System Resolver Cancellation Races & Error Classification (Pure Stubs, No Apple Calls)

    @Test func pendingRequestCancellationBeforeStartPreventsRequestLaunch() async {
        let stub = StubSystemRequest()
        let pending = ApplePlaceNameResolver.PendingRequest(stub) { $0.record("cancel") }
        pending.cancel()

        await #expect(throws: CancellationError.self) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>) in
                pending.start(continuation: continuation) { request in
                    request.record("start")
                }
            }
        }
        #expect(stub.events().isEmpty)
    }

    @Test func pendingRequestCancellationDuringStartDefersCancelUntilAfterLaunch() async {
        let stub = StubSystemRequest()
        let pending = ApplePlaceNameResolver.PendingRequest(stub) { $0.record("cancel") }

        await #expect(throws: CancellationError.self) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>) in
                pending.start(continuation: continuation) { request in
                    // Simulate task cancellation arriving after start() entered but before launch finished.
                    pending.cancel()
                    if request.events().contains("cancel") {
                        request.record("cancel-before-start")
                    }
                    request.record("start")
                }
            }
        }

        // Late completion after cancellation must be ignored without double-resuming.
        pending.finish(with: .success(MediaPlaces.Placemark(locality: "San Diego")))
        #expect(stub.events() == ["start", "cancel"])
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

    @Test func pendingRequestSynchronousFinishDuringStartPreventsLaterCancel() async throws {
        let stub = StubSystemRequest()
        let pending = ApplePlaceNameResolver.PendingRequest(stub) { $0.record("cancel") }
        let expected = MediaPlaces.Placemark(locality: "San Diego")

        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MediaPlaces.Placemark?, any Error>) in
            pending.start(continuation: continuation) { request in
                request.record("start")
                pending.finish(with: .success(expected))
            }
        }
        pending.cancel()

        #expect(result == expected)
        #expect(stub.events() == ["start"])
    }

    @Test func appleResolverErrorClassificationMapsKnownSystemErrorsWithoutNetwork() {
        if case .success(let placemark) = ApplePlaceNameResolver.classifyError(CLError(.geocodeFoundNoResult)) {
            #expect(placemark == nil)
        } else {
            Issue.record("Expected CLError.geocodeFoundNoResult to map to .success(nil)")
        }

        if case .failure(let error) = ApplePlaceNameResolver.classifyError(CLError(.geocodeCanceled)) {
            #expect(error is CancellationError)
        } else {
            Issue.record("Expected CLError.geocodeCanceled to map to CancellationError")
        }

        if case .failure(let error) = ApplePlaceNameResolver.classifyError(CLError(.network)) {
            if case PlaceLookupError.transient = error { } else {
                Issue.record("Expected CLError.network to map to PlaceLookupError.transient")
            }
        } else {
            Issue.record("Expected CLError.network to map to failure")
        }

        #if canImport(MapKit)
        if case .success(let placemark) = ApplePlaceNameResolver.classifyError(MKError(.placemarkNotFound)) {
            #expect(placemark == nil)
        } else {
            Issue.record("Expected MKError.placemarkNotFound to map to .success(nil)")
        }

        if case .failure(let error) = ApplePlaceNameResolver.classifyError(MKError(.loadingThrottled)) {
            #expect(error as? PlaceLookupError == .throttled)
        } else {
            Issue.record("Expected MKError.loadingThrottled to map to PlaceLookupError.throttled")
        }
        #endif

        if case .failure(let error) = ApplePlaceNameResolver.classifyError(URLError(.notConnectedToInternet)) {
            if case PlaceLookupError.transient = error { } else {
                Issue.record("Expected URLError.notConnectedToInternet to map to PlaceLookupError.transient")
            }
        } else {
            Issue.record("Expected URLError.notConnectedToInternet to map to failure")
        }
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
