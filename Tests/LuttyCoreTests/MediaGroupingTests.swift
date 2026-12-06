import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaGroupingTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test func tooShortFlagRequiresAKnownPositiveSubsecondDuration() throws {
        let filter = try MediaGrouping.Filter(flag: .tooShort)
        let subsecond = metadata { $0.duration = 0.999 }
        let seconds: [Double?] = [nil, .infinity, .nan, -0.1, 0, 1, 1.001]
        #expect(!filter.isEmpty)
        #expect(subsecond.flags == [.tooShort])
        #expect(filter.matches(item("/short.mov", metadata: subsecond)))
        #expect(!filter.matches(item("/missing.mov")))
        for duration in seconds {
            let facts = metadata { $0.duration = duration }
            #expect(facts.flags.isEmpty)
            #expect(!filter.matches(item("/clip.mov", metadata: facts)))
        }
    }

    @Test func equalKeysUseNaturalNameThenFullPath() {
        let facts = metadata {
            $0.captureDate = start
            $0.duration = 4
            $0.fileSize = 64
        }
        let items = [
            item("/a/clip10.mov", modified: start, metadata: facts),
            item("/z/clip2.mov", modified: start, metadata: facts),
            item("/a/clip2.mov", modified: start, metadata: facts),
        ]
        let expected = ["/a/clip2.mov", "/z/clip2.mov", "/a/clip10.mov"]

        for order in MediaGrouping.Sort.allCases {
            #expect(paths(MediaGrouping.sort(items, by: order)) == expected)
            #expect(paths(MediaGrouping.sort(Array(items.reversed()), by: order)) == expected)
        }
    }

    @Test func modifiedDurationAndSizeUseDescendingValuesWithMissingLast() {
        let items = [
            item("/a-missing.mov"),
            item("/b-invalid.mov", metadata: metadata {
                $0.duration = .nan
                $0.fileSize = -1
            }),
            item("/c-older.mov", modified: .distantPast, metadata: metadata {
                $0.duration = 8
                $0.fileSize = 0
            }),
            item("/d-newer.mov", modified: start, metadata: metadata {
                $0.duration = 0
                $0.fileSize = 1_024
            }),
        ]

        #expect(paths(MediaGrouping.sort(items, by: .modified)) ==
                ["/d-newer.mov", "/c-older.mov", "/a-missing.mov", "/b-invalid.mov"])
        #expect(paths(MediaGrouping.sort(items, by: .duration)) ==
                ["/c-older.mov", "/d-newer.mov", "/a-missing.mov", "/b-invalid.mov"])
        #expect(paths(MediaGrouping.sort(items, by: .size)) ==
                ["/d-newer.mov", "/c-older.mov", "/a-missing.mov", "/b-invalid.mov"])
    }

    @Test func capturedSortSeparatesUndatedAndUsesFileCreationAsFallback() {
        let items = [
            item("/a-no-date.mov"),
            item("/b-created-later.mov", metadata: metadata { $0.fileCreationDate = start }),
            captured("/c-captured-later.mov", at: start.addingTimeInterval(1)),
            captured("/d-captured-first.mov", at: start),
            item("/e-created-first.mov", metadata: metadata { $0.fileCreationDate = .distantPast }),
        ]
        let dated = ["/d-captured-first.mov", "/c-captured-later.mov"]
        let undated = ["/e-created-first.mov", "/b-created-later.mov", "/a-no-date.mov"]
        #expect(paths(MediaGrouping.sort(items, by: .captured)) == dated + undated)

        let groups = MediaGrouping.group(items, by: nil, sortedBy: .captured, fallbackTimeZone: utc)
        #expect(groups.map(\.key) == [.all, .undated])
        #expect(groups.map { paths($0.items) } == [dated, undated])

        for mode in [MediaGrouping.Mode.day, .event] {
            let groups = MediaGrouping.group(items, by: mode, sortedBy: .name, fallbackTimeZone: utc)
            #expect(groups.last?.key == .undated)
            #expect(groups.last.map { paths($0.items) } == undated)
        }
    }

    @Test func daysUseSourceOffsetAndExplicitFallback() throws {
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-01-23T23:30:00Z"))
        let fallback = try #require(TimeZone(secondsFromGMT: 3 * 3_600))
        let items = [
            captured("/a-west.mov", at: instant, offset: -2 * 3_600),
            captured("/b-east.mov", at: instant, offset: 2 * 3_600),
            captured("/c-utc.mov", at: instant, offset: 0),
            captured("/d-no-offset.mov", at: instant),
        ]

        let groups = MediaGrouping.group(items, by: .day, sortedBy: .captured, fallbackTimeZone: fallback)
        #expect(groups.map(\.key) == [
            .day(.init(era: 1, year: 2026, month: 1, day: 23)),
            .day(.init(era: 1, year: 2026, month: 1, day: 24)),
        ])
        #expect(groups.map { paths($0.items) } == [["/a-west.mov", "/c-utc.mov"], ["/b-east.mov", "/d-no-offset.mov"]])
    }

    @Test func eventsSplitOnlyAfterThreeHoursAndKeepRequestedMemberOrder() {
        let first = captured("/z-first.mov", at: start, offset: -8 * 3_600)
        let edge = captured("/a-edge.mov", at: start.addingTimeInterval(10_800), offset: 8 * 3_600)
        let later = captured("/b-later.mov", at: start.addingTimeInterval(21_600.001))
        let groups = MediaGrouping.group([later, edge, first], by: .event, sortedBy: .name, fallbackTimeZone: utc)

        #expect(groups.map(\.key) == [.event(first: first.url), .event(first: later.url)])
        #expect(groups.map { paths($0.items) } == [["/a-edge.mov", "/z-first.mov"], ["/b-later.mov"]])
    }

    @Test(arguments: [24.999, 25.0, 25.001])
    func eventsSplitOnlyBeyondTwentyFiveKilometers(distance: Double) {
        let longitude = distance / 6_371 / (Double.pi / 180)
        let items = [
            captured("/first.mov", at: start, location: (0, 0)),
            captured("/second.mov", at: start, location: (0, longitude)),
        ]

        let groups = MediaGrouping.group(items, by: .event, sortedBy: .captured, fallbackTimeZone: utc)
        #expect(groups.map(\.count) == (distance > 25 ? [1, 1] : [2]))
    }

    @Test func eventsRequireTwoValidAdjacentLocationsAndHandleTheAntimeridian() {
        let items = [
            captured("/a.mov", at: start, location: (0, 179.99)),
            captured("/b.mov", at: start, location: (0, -179.99)),
            captured("/c.mov", at: start, location: (0, nil)),
            captured("/d.mov", at: start, location: (0, 0)),
            captured("/e.mov", at: start, location: (91, 0)),
            captured("/f.mov", at: start, location: (.nan, 0)),
            captured("/g.mov", at: start, location: (45, 0)),
        ]

        let groups = MediaGrouping.group(items, by: .event, sortedBy: .captured, fallbackTimeZone: utc)
        #expect(groups.map { paths($0.items) } == [paths(items)])
    }

    @Test func cameraAndOrientationUseMetadataWithMissingGroupsLast() {
        let items = [
            item("/a-unknown.mov"),
            item("/b-camera.mov", metadata: metadata {
                $0.make = "Example"
                $0.model = "A"
                $0.pixelSize = .init(width: 36, height: 64)
                $0.duration = 4
            }),
            item("/c-same-camera.mov", metadata: metadata {
                $0.make = "Example"
                $0.model = "A"
                $0.pixelSize = .init(width: 64, height: 36)
                $0.duration = 2
            }),
            item("/d-model-only.mov", metadata: metadata {
                $0.model = "A"
                $0.pixelSize = .init(width: 36, height: 64)
            }),
        ]

        let cameras = MediaGrouping.group(items, by: .camera, sortedBy: .name, fallbackTimeZone: utc)
        #expect(cameras.map(\.key) == [
            .camera(make: "Example", model: "A"), .camera(make: nil, model: "A"), .camera(make: nil, model: nil),
        ])
        #expect(cameras.map(\.count) == [2, 1, 1])
        #expect(cameras.map(\.seconds) == [6, 0, 0])

        let orientations = MediaGrouping.group(items, by: .orientation, sortedBy: .name, fallbackTimeZone: utc)
        #expect(orientations.map(\.key) == [.orientation(.portrait), .orientation(.landscape), .orientation(nil)])
        #expect(orientations.map { paths($0.items) } == [
            ["/b-camera.mov", "/d-model-only.mov"], ["/c-same-camera.mov"], ["/a-unknown.mov"],
        ])
    }

    @Test func emptyFilterKeepsAllItemsAndOrientationRequiresValidDimensions() throws {
        let items = [
            item("/unknown.mov"),
            item("/invalid.mov", metadata: metadata { $0.pixelSize = .init(width: 0, height: 0) }),
            item("/square.jpg", metadata: metadata { $0.pixelSize = .init(width: 36, height: 36) }),
            item("/portrait.jpg", metadata: metadata { $0.pixelSize = .init(width: 36, height: 64) }),
            item("/landscape.mov", metadata: metadata { $0.pixelSize = .init(width: 64, height: 36) }),
        ]

        let empty = try MediaGrouping.Filter()
        let square = try MediaGrouping.Filter(orientation: .square)
        let portrait = try MediaGrouping.Filter(orientation: .portrait)
        let landscape = try MediaGrouping.Filter(orientation: .landscape)
        #expect(empty.isEmpty)
        #expect(!square.isEmpty)
        #expect(paths(items.filter(empty.matches)) == paths(items))
        #expect(paths(items.filter(square.matches)) == ["/square.jpg"])
        #expect(paths(items.filter(portrait.matches)) == ["/portrait.jpg"])
        #expect(paths(items.filter(landscape.matches)) == ["/landscape.mov"])
    }

    @Test func durationFiltersIncludeBothEdgesAndRequireKnownDuration() throws {
        let items = [
            item("/unknown.mov"),
            item("/nan.mov", metadata: metadata { $0.duration = .nan }),
            item("/infinite.mov", metadata: metadata { $0.duration = .infinity }),
            item("/negative.mov", metadata: metadata { $0.duration = -1 }),
            item("/zero.mov", metadata: metadata { $0.duration = 0 }),
            item("/below.mov", metadata: metadata { $0.duration = 1.49 }),
            item("/minimum.mov", metadata: metadata { $0.duration = 1.5 }),
            item("/maximum.mov", metadata: metadata { $0.duration = 3.25 }),
            item("/above.mov", metadata: metadata { $0.duration = 3.26 }),
        ]

        let bounded = try MediaGrouping.Filter(minSeconds: 1.5, maxSeconds: 3.25)
        let minimum = try MediaGrouping.Filter(minSeconds: 1.5)
        let maximum = try MediaGrouping.Filter(maxSeconds: 3.25)
        let zero = try MediaGrouping.Filter(minSeconds: 0, maxSeconds: 0)
        #expect(paths(items.filter(bounded.matches)) == ["/minimum.mov", "/maximum.mov"])
        #expect(paths(items.filter(minimum.matches)) == ["/minimum.mov", "/maximum.mov", "/above.mov"])
        #expect(paths(items.filter(maximum.matches)) == ["/zero.mov", "/below.mov", "/minimum.mov", "/maximum.mov"])
        #expect(paths(items.filter(zero.matches)) == ["/zero.mov"])
    }

    @Test func durationFiltersRejectInvalidBounds() {
        for bound in [-1, Double.nan, .infinity, -.infinity] {
            #expect(throws: LuttyError.self) { try MediaGrouping.Filter(minSeconds: bound) }
            #expect(throws: LuttyError.self) { try MediaGrouping.Filter(maxSeconds: bound) }
        }
        #expect(throws: LuttyError.self) { try MediaGrouping.Filter(minSeconds: 2, maxSeconds: 1) }
    }

    @Test func positiveMetadataFiltersRequireEveryActiveFact() throws {
        let known = metadata {
            $0.duration = 2
            $0.pixelSize = .init(width: 36, height: 64)
            $0.audioTracks = [.init(id: 1, channels: nil, channelLabels: nil)]
            $0.transfer = .hlg
            $0.latitude = 0
            $0.longitude = 0
        }
        func clip(_ path: String, changing facts: (inout MediaMetadata) -> Void) -> MediaGrouping.Item {
            var changed = known
            facts(&changed)
            return item(path, metadata: changed)
        }
        let items = [
            item("/hlg.mov", metadata: known),
            clip("/pq.mov") { $0.transfer = .pq },
            clip("/landscape.mov") { $0.pixelSize = .init(width: 64, height: 36) },
            clip("/short.mov") { $0.duration = 1 },
            clip("/audio-unknown.mov") { $0.audioTracks = nil },
            clip("/silent.mov") { $0.audioTracks = [] },
            clip("/transfer-unknown.mov") { $0.transfer = nil },
            clip("/sdr.mov") { $0.transfer = .sdr },
            clip("/partial-location.mov") { $0.longitude = nil },
            clip("/nonfinite-location.mov") { $0.longitude = .infinity },
            clip("/out-of-range-location.mov") { $0.latitude = 91 },
            item("/unknown.mov"),
        ]

        let filter = try MediaGrouping.Filter(orientation: .portrait, minSeconds: 2, hasAudio: true, hdr: true,
                                              hasLocation: true)
        #expect(paths(items.filter(filter.matches)) == ["/hlg.mov", "/pq.mov"])
    }

    @Test func placeGroupsClusterDeterministicallyWithTrailingUnlocatedAndTitles() throws {
        let items = [
            item("/a-no-location.mov", metadata: metadata { $0.duration = 5 }),
            item("/b-invalid-location.mov", metadata: metadata {
                $0.latitude = 95
                $0.longitude = 0
                $0.duration = 1
            }),
            item("/c-sd-day2.mov", metadata: metadata {
                $0.captureDate = start.addingTimeInterval(86_400)
                $0.latitude = 32.660
                $0.longitude = -117.330
                $0.duration = 4
            }),
            item("/d-la.mov", metadata: metadata {
                $0.captureDate = start
                $0.latitude = 34.052
                $0.longitude = -118.244
                $0.duration = 3
            }),
            item("/e-sd-day1.mov", metadata: metadata {
                $0.captureDate = start.addingTimeInterval(10)
                $0.latitude = 32.660
                $0.longitude = -117.330
                $0.duration = 6
            }),
        ]

        let byName = MediaGrouping.placeGroups(items, sortedBy: .name)
        let sdCenter = try #require(MediaPlaces.RoundedCoordinate(latitude: 32.660, longitude: -117.330))
        let laCenter = try #require(MediaPlaces.RoundedCoordinate(latitude: 34.052, longitude: -118.244))
        let sdAnchor = try #require(MediaPlaces.Coordinate(latitude: 32.660, longitude: -117.330))
        let laAnchor = try #require(MediaPlaces.Coordinate(latitude: 34.052, longitude: -118.244))

        #expect(byName.map(\.center) == [sdCenter, laCenter, nil])
        #expect(byName.map(\.key) == [
            .place(center: sdCenter, anchor: sdAnchor),
            .place(center: laCenter, anchor: laAnchor),
            .unlocated,
        ])
        #expect(byName.map { paths($0.items) } == [
            ["/c-sd-day2.mov", "/e-sd-day1.mov"],
            ["/d-la.mov"],
            ["/a-no-location.mov", "/b-invalid-location.mov"],
        ])
        #expect(byName.map(\.count) == [2, 1, 2])
        #expect(byName.map(\.seconds) == [10, 3, 6])

        // Without saved names, located groups fall back to coordinates and unlocated shows "No location".
        #expect(byName.map { $0.title() } == ["32.66° N, 117.33° W", "34.05° N, 118.24° W", "No location"])

        var saved = MediaPlaces.SavedNames()
        saved.setName("San Diego", for: sdCenter)
        #expect(byName.map { $0.title(savedNames: saved) } == ["San Diego", "34.05° N, 118.24° W", "No location"])

        // Different sort order and reversed input preserve cluster centers and keys while following requested order.
        let byCaptured = MediaGrouping.placeGroups(Array(items.reversed()), sortedBy: .captured)
        #expect(byCaptured.map(\.center) == [laCenter, sdCenter, nil])
        #expect(byCaptured.map(\.key) == [
            .place(center: laCenter, anchor: laAnchor),
            .place(center: sdCenter, anchor: sdAnchor),
            .unlocated,
        ])
        #expect(byCaptured.map { paths($0.items) } == [
            ["/d-la.mov"],
            ["/e-sd-day1.mov", "/c-sd-day2.mov"],
            ["/a-no-location.mov", "/b-invalid-location.mov"],
        ])
    }

    @Test(arguments: [1.999, 2.0, 2.001])
    func placeGroupsSplitOnlyBeyondTwoKilometers(distance: Double) {
        let longitude = distance / MediaPlaces.earthRadiusKilometers / (Double.pi / 180)
        let items = [
            captured("/first.mov", at: start, location: (0, 0)),
            captured("/second.mov", at: start, location: (0, longitude)),
        ]

        let groups = MediaGrouping.placeGroups(items, sortedBy: .name)
        #expect(groups.map(\.count) == (distance > 2.0 ? [1, 1] : [2]))
    }

    @Test func placeGroupsHandleAntimeridianCrossings() throws {
        let items = [
            captured("/west.mov", at: start, location: (0, 179.995)),
            captured("/east.mov", at: start, location: (0, -179.995)),
        ]

        let groups = MediaGrouping.placeGroups(items, sortedBy: .name)
        let expectedCenter = try #require(MediaPlaces.RoundedCoordinate(latitude: 0, longitude: 180))
        let expectedAnchor = try #require(MediaPlaces.Coordinate(latitude: 0, longitude: -179.995))
        #expect(groups.count == 1)
        #expect(groups.first?.center == expectedCenter)
        #expect(groups.first?.key == .place(center: expectedCenter, anchor: expectedAnchor))
        #expect(groups.first.map { paths($0.items) } == ["/east.mov", "/west.mov"])
    }

    @Test func placeGroupsRetainDistinctClustersWithCoincidingRoundedCentroids() throws {
        let zeroCenter = try #require(MediaPlaces.RoundedCoordinate(latitude: 0, longitude: 0))

        // Default 2 km radius: a symmetric 12-point ring 3 km from (0, 0) forms one cluster
        // whose centroid rounds to (0, 0), while an isolated clip at (0, 0) is > 2 km away.
        let ringRadiusDegrees = 3.0 / MediaPlaces.earthRadiusKilometers * (180.0 / Double.pi)
        var ringAndCenter: [MediaGrouping.Item] = [
            captured("/a-center.mov", at: start.addingTimeInterval(100), location: (0, 0)),
        ]
        for step in 0..<12 {
            let theta = Double(step) * (Double.pi / 6.0)
            let lat = ringRadiusDegrees * sin(theta)
            let lon = ringRadiusDegrees * cos(theta)
            let tag = step < 10 ? "0\(step)" : "\(step)"
            ringAndCenter.append(
                captured("/b-ring-\(tag).mov", at: start.addingTimeInterval(Double(step)), location: (lat, lon))
            )
        }

        let byName = MediaGrouping.placeGroups(ringAndCenter, sortedBy: .name)
        #expect(byName.count == 2)
        #expect(byName.map(\.count) == [1, 12])
        #expect(byName.map(\.center) == [zeroCenter, zeroCenter])
        #expect(byName[0].key != byName[1].key)

        let byCaptured = MediaGrouping.placeGroups(Array(ringAndCenter.reversed()), sortedBy: .captured)
        #expect(byCaptured.count == 2)
        #expect(byCaptured.map(\.count) == [12, 1])
        #expect(byCaptured.map(\.center) == [zeroCenter, zeroCenter])
        #expect(byCaptured.map(\.key) == Array(byName.map(\.key).reversed()))

        var saved = MediaPlaces.SavedNames()
        saved.setName("Null Island", for: zeroCenter)
        #expect(byName.map { $0.title(savedNames: saved) } == ["Null Island", "Null Island"])

        // Custom 50 m radius: two clips ~54.5 m apart both round to (0.000, 0.000) but stay distinct.
        let closeItems = [
            captured("/first.mov", at: start, location: (0.0, 0.0)),
            captured("/second.mov", at: start.addingTimeInterval(1), location: (0.0, 0.00049)),
        ]
        let closeGroups = MediaGrouping.placeGroups(closeItems, sortedBy: .name, radiusKilometers: 0.05)
        #expect(closeGroups.count == 2)
        #expect(closeGroups.map(\.count) == [1, 1])
        #expect(closeGroups.map(\.center) == [zeroCenter, zeroCenter])
        #expect(closeGroups[0].key != closeGroups[1].key)
    }

    @Test func interestAndMomentsSortsOrderDescendingWithMissingAndZeroLast() throws {
        let highInterest = MediaGrouping.Item(
            url: URL(fileURLWithPath: "/a-high-interest.mov"),
            interest: ClipInterest(interest: 0.92, momentCount: 1, interestingSeconds: 5, reasons: [.laughter])
        )
        let manyMoments = MediaGrouping.Item(
            url: URL(fileURLWithPath: "/b-many-moments.mov"),
            interest: ClipInterest(interest: 0.78, momentCount: 4, interestingSeconds: 18, reasons: [.speech])
        )
        let zeroMoments = MediaGrouping.Item(
            url: URL(fileURLWithPath: "/c-zero.mov"),
            interest: ClipInterest(interest: 0, momentCount: 0, interestingSeconds: 0, reasons: [])
        )
        let unanalyzed = MediaGrouping.Item(url: URL(fileURLWithPath: "/d-unanalyzed.mov"))
        let still = MediaGrouping.Item(url: URL(fileURLWithPath: "/e-photo.jpg"))

        let all = [still, unanalyzed, zeroMoments, manyMoments, highInterest]
        #expect(paths(MediaGrouping.sort(all, by: .interest)) == [
            "/a-high-interest.mov", "/b-many-moments.mov", "/c-zero.mov", "/d-unanalyzed.mov", "/e-photo.jpg",
        ])
        #expect(paths(MediaGrouping.sort(all, by: .moments)) == [
            "/b-many-moments.mov", "/a-high-interest.mov", "/c-zero.mov", "/d-unanalyzed.mov", "/e-photo.jpg",
        ])

        let hasMoments = try MediaGrouping.Filter(moments: .hasMoments)
        #expect(paths(all.filter(hasMoments.matches)) == ["/b-many-moments.mov", "/a-high-interest.mov"])
        let noMoments = try MediaGrouping.Filter(moments: .noMoments)
        #expect(paths(all.filter(noMoments.matches)) == ["/c-zero.mov"])
        let notAnalyzed = try MediaGrouping.Filter(moments: .notAnalyzed)
        #expect(paths(all.filter(notAnalyzed.matches)) == ["/d-unanalyzed.mov"])
    }

    @Test func folderOpenDefaultsUseCapturedAndDayWhenDatedElseNameAndNone() {
        let dated = [
            item("/undated.jpg"),
            captured("/dated.jpg", at: start),
        ]
        #expect(MediaGrouping.defaultOrder(for: dated) == .init(sort: .captured, mode: .day))

        let undated = [
            item("/a.jpg"),
            item("/b.mov", modified: start),
        ]
        #expect(MediaGrouping.defaultOrder(for: undated) == .init(sort: .name, mode: nil))
    }

    @Test func sortDirectionReversesKnownValuesWhileKeepingMissingLast() {
        let items = [
            item("/a-missing.mov"),
            captured("/b-early.mov", at: start),
            captured("/c-late.mov", at: start.addingTimeInterval(60)),
        ]
        #expect(paths(MediaGrouping.sort(items, by: .captured, direction: .ascending)) == [
            "/b-early.mov", "/c-late.mov", "/a-missing.mov",
        ])
        #expect(paths(MediaGrouping.sort(items, by: .captured, direction: .descending)) == [
            "/c-late.mov", "/b-early.mov", "/a-missing.mov",
        ])
        #expect(paths(MediaGrouping.sort(items, by: .name, direction: .descending)) == [
            "/c-late.mov", "/b-early.mov", "/a-missing.mov",
        ])
    }

    @Test func scoreAndBurstSortsAndStacksGrouping() {
        let u1 = URL(fileURLWithPath: "/burst-a-best.jpg")
        let u2 = URL(fileURLWithPath: "/burst-a-second.jpg")
        let u3 = URL(fileURLWithPath: "/single-high.jpg")
        let u4 = URL(fileURLWithPath: "/unanalysed.jpg")

        let items = [
            MediaGrouping.Item(url: u4),
            MediaGrouping.Item(url: u2, cullScore: 0.65, burstGroupID: "g1", burstRank: 1),
            MediaGrouping.Item(url: u3, cullScore: 0.95),
            MediaGrouping.Item(url: u1, cullScore: 0.85, burstGroupID: "g1", burstRank: 0),
        ]

        #expect(paths(MediaGrouping.sort(items, by: .score)) == [
            "/single-high.jpg", "/burst-a-best.jpg", "/burst-a-second.jpg", "/unanalysed.jpg",
        ])
        #expect(paths(MediaGrouping.sort(items, by: .score, direction: .ascending)) == [
            "/burst-a-second.jpg", "/burst-a-best.jpg", "/single-high.jpg", "/unanalysed.jpg",
        ])
        #expect(paths(MediaGrouping.sort(items, by: .burst)) == [
            "/burst-a-best.jpg", "/burst-a-second.jpg", "/single-high.jpg", "/unanalysed.jpg",
        ])

        let group = CullGroup(id: "group-1", members: [u1, u2], bestURL: u1, memberScores: [u1: 0.85, u2: 0.70])
        let stacks = MediaGrouping.stackGroups(items, groups: [group], sortedBy: .burst)
        #expect(stacks.count == 2)
        if case .burst(_, let best) = stacks[0].key {
            #expect(best == u1)
        } else {
            Issue.record("Expected leading burst stack group")
        }
        #expect(paths(stacks[0].items) == ["/burst-a-best.jpg", "/burst-a-second.jpg"])
        #expect(stacks[1].key == MediaGrouping.StackGroup.Key.singles)
        #expect(paths(stacks[1].items) == ["/single-high.jpg", "/unanalysed.jpg"])
    }

    @Test func partitionPendingInfoSeparatesOnlyUnreadFilesWhileReading() {
        let readyURL = URL(fileURLWithPath: "/ready.mov")
        let unreadableURL = URL(fileURLWithPath: "/broken.mov")
        let pendingURL = URL(fileURLWithPath: "/pending.mov")
        let items = [
            item(readyURL.path, metadata: metadata { $0.captureDate = start }),
            item(unreadableURL.path),
            item(pendingURL.path),
        ]

        let duringRead = MediaGrouping.partitionPendingInfo(items, isReading: true, unreadable: [unreadableURL])
        #expect(paths(duringRead.ready) == ["/ready.mov", "/broken.mov"])
        #expect(paths(duringRead.pending) == ["/pending.mov"])

        let afterRead = MediaGrouping.partitionPendingInfo(items, isReading: false, unreadable: [unreadableURL])
        #expect(paths(afterRead.ready) == ["/ready.mov", "/broken.mov", "/pending.mov"])
        #expect(afterRead.pending.isEmpty)
    }

    private func metadata(_ set: (inout MediaMetadata) -> Void) -> MediaMetadata {
        var facts = MediaMetadata()
        set(&facts)
        return facts
    }

    private func item(_ path: String, modified: Date? = nil, metadata: MediaMetadata? = nil) -> MediaGrouping.Item {
        MediaGrouping.Item(url: URL(fileURLWithPath: path, isDirectory: false),
                           modificationDate: modified, metadata: metadata)
    }

    private func captured(_ path: String, at date: Date, offset: Int? = nil,
                          location: (Double?, Double?) = (nil, nil)) -> MediaGrouping.Item {
        item(path, metadata: metadata {
            $0.captureDate = date
            $0.utcOffsetSeconds = offset
            $0.latitude = location.0
            $0.longitude = location.1
        })
    }

    private func paths(_ items: [MediaGrouping.Item]) -> [String] {
        items.map { $0.url.path }
    }
}
