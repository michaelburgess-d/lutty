import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaGroupingTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let utc = TimeZone(secondsFromGMT: 0)!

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
