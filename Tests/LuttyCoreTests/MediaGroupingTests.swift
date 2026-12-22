import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaGroupingTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test func daysFollowTheClockWhereEachFileWasShot() throws {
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

    @Test func eventsSplitAfterThreeHoursOrTwentyFiveKilometres() {
        // The offsets differ, but only the time between the pictures counts.
        let first = captured("/z-first.mov", at: start, offset: -8 * 3_600)
        let edge = captured("/a-edge.mov", at: start.addingTimeInterval(10_800), offset: 8 * 3_600)
        let later = captured("/b-later.mov", at: start.addingTimeInterval(21_600.001))
        let byTime = MediaGrouping.group([later, edge, first], by: .event, sortedBy: .name, fallbackTimeZone: utc)
        #expect(byTime.map(\.key) == [.event(first: first.url), .event(first: later.url)])
        #expect(byTime.map { paths($0.items) } == [["/a-edge.mov", "/z-first.mov"], ["/b-later.mov"]])

        // One degree along the equator is 111.19 km. Without two valid places next to each other, only time splits.
        let places: [(String, first: (Double?, Double?), second: (Double?, Double?), groups: Int)] = [
            ("24.999 km", (0, 0), (0, 24.999 / 111.19493), 1),
            ("25.001 km", (0, 0), (0, 25.001 / 111.19493), 2),
            ("2.2 km across the antimeridian", (0, 179.99), (0, -179.99), 1),
            ("no longitude", (0, 0), (50, nil), 1),
            ("latitude out of range", (0, 0), (91, 0), 1),
            ("latitude not a number", (.nan, 0), (45, 0), 1),
        ]
        for place in places {
            let items = [captured("/first.mov", at: start, location: place.first),
                         captured("/second.mov", at: start, location: place.second)]
            let groups = MediaGrouping.group(items, by: .event, sortedBy: .captured, fallbackTimeZone: utc)
            #expect(groups.count == place.groups, "\(place.0)")
        }
    }

    @Test func filtersMatchOnlyFilesKnownToFit() throws {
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
            clip("/longest.mov") { $0.duration = 3.25 },
            clip("/too-long.mov") { $0.duration = 3.26 },
            clip("/too-short.mov") { $0.duration = 1.99 },
            clip("/duration-unknown.mov") { $0.duration = nil },
            clip("/duration-nan.mov") { $0.duration = .nan },
            clip("/landscape.mov") { $0.pixelSize = .init(width: 64, height: 36) },
            clip("/square.mov") { $0.pixelSize = .init(width: 36, height: 36) },
            clip("/no-size.mov") { $0.pixelSize = .init(width: 0, height: 0) },
            clip("/audio-unknown.mov") { $0.audioTracks = nil },
            clip("/silent.mov") { $0.audioTracks = [] },
            clip("/transfer-unknown.mov") { $0.transfer = nil },
            clip("/sdr.mov") { $0.transfer = .sdr },
            clip("/partial-location.mov") { $0.longitude = nil },
            clip("/nonfinite-location.mov") { $0.longitude = .infinity },
            clip("/out-of-range-location.mov") { $0.latitude = 91 },
            item("/unknown.mov"),
        ]
        func matches(_ filter: MediaGrouping.Filter) -> [String] { paths(items.filter(filter.matches)) }

        #expect(try matches(.init(orientation: .portrait, minSeconds: 2, maxSeconds: 3.25, hasAudio: true, hdr: true,
                                  hasLocation: true)) == ["/hlg.mov", "/pq.mov", "/longest.mov"])
        #expect(try matches(.init(orientation: .square)) == ["/square.mov"])
        #expect(try matches(.init(orientation: .landscape)) == ["/landscape.mov"])
        #expect(try matches(.init(maxSeconds: 1.99)) == ["/too-short.mov"])
        #expect(try matches(.init()) == paths(items))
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
