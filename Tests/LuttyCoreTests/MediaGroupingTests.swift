import Foundation
import LuttyFoundation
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

        // Two cameras: Sony clock is 1 hour behind iPhone; library order is non-alphabetical for equal times
        // and for two undated files (which both go last).
        let ten = try #require(ISO8601DateFormatter().date(from: "2026-05-02T10:00:00Z"))
        let tenThirty = try #require(ISO8601DateFormatter().date(from: "2026-05-02T10:30:00Z"))
        let eleven = try #require(ISO8601DateFormatter().date(from: "2026-05-02T11:00:00Z"))
        let elevenThirty = try #require(ISO8601DateFormatter().date(from: "2026-05-02T11:30:00Z"))
        let thirteen = try #require(ISO8601DateFormatter().date(from: "2026-05-02T13:00:00Z"))
        let metadataByURL: [URL: MediaMetadata] = [
            URL(fileURLWithPath: "/z-undated.jpg", isDirectory: false): MediaMetadata(),
            URL(fileURLWithPath: "/a-undated.jpg", isDirectory: false): MediaMetadata(),
            URL(fileURLWithPath: "/b-iphone-mid.jpg", isDirectory: false): metadata {
                $0.captureDate = elevenThirty; $0.utcOffsetSeconds = 0; $0.make = "Apple"; $0.model = "iPhone 16 Pro"
            },
            URL(fileURLWithPath: "/c-sony-late.jpg", isDirectory: false): metadata {
                $0.captureDate = eleven; $0.utcOffsetSeconds = 0; $0.make = "SONY"; $0.model = "ILCE-7CM2"
            },
            URL(fileURLWithPath: "/e-sony-moment.jpg", isDirectory: false): metadata {
                $0.captureDate = ten; $0.utcOffsetSeconds = 0; $0.make = "SONY"; $0.model = "ILCE-7CM2"
            },
            URL(fileURLWithPath: "/d-iphone-moment.jpg", isDirectory: false): metadata {
                $0.captureDate = eleven; $0.utcOffsetSeconds = 0; $0.make = "Apple"; $0.model = "iPhone 16 Pro"
            },
        ]
        let libraryOrder = [
            "/z-undated.jpg", "/a-undated.jpg", "/b-iphone-mid.jpg", "/c-sony-late.jpg",
            "/e-sony-moment.jpg", "/d-iphone-moment.jpg",
        ].map { URL(fileURLWithPath: $0, isDirectory: false) }

        let beforeClocks = CameraClocks()
        #expect(beforeClocks.orderedPicks(libraryOrder) { metadataByURL[$0] }.map(\.path) == [
            "/e-sony-moment.jpg", "/c-sony-late.jpg", "/d-iphone-moment.jpg", "/b-iphone-mid.jpg",
            "/z-undated.jpg", "/a-undated.jpg",
        ])

        let refMeta = try #require(metadataByURL[URL(fileURLWithPath: "/d-iphone-moment.jpg", isDirectory: false)])
        let otherMeta = try #require(metadataByURL[URL(fileURLWithPath: "/e-sony-moment.jpg", isDirectory: false)])
        let matched = try beforeClocks.matching(reference: .init(refMeta), other: .init(otherMeta))
        #expect(matched.offsetSeconds == 3_600)
        #expect(matched.message == "ILCE-7CM2 pictures moved 1 hour later.")

        // Matching twice from original times replaces the offset and never adds to it.
        let matchedAgain = try matched.clocks.matching(reference: .init(refMeta), other: .init(otherMeta))
        #expect(matchedAgain.offsetSeconds == 3_600)
        #expect(matchedAgain.clocks == matched.clocks)

        // Matching a third camera through an already-corrected camera uses the reference's corrected time.
        let fujiMeta = metadata {
            $0.captureDate = thirteen; $0.utcOffsetSeconds = 0; $0.make = "FUJIFILM"; $0.model = "X100VI"
        }
        let matchedFuji = try matched.clocks.matching(reference: .init(otherMeta), other: .init(fujiMeta))
        #expect(matchedFuji.offsetSeconds == -7_200)
        #expect(matchedFuji.clocks.offset(make: "SONY", model: "ILCE-7CM2") == 3_600)
        #expect(matchedFuji.clocks.correctedCaptureDate(for: fujiMeta) == eleven)

        // Replacing one offset with another overwrites only that camera's offset without accumulating.
        let replacedSony = try matchedFuji.clocks.matching(
            reference: .init(date: tenThirty, make: "Apple", model: "iPhone 16 Pro"),
            other: .init(otherMeta)
        )
        #expect(replacedSony.offsetSeconds == 1_800)
        #expect(replacedSony.clocks.offset(make: "SONY", model: "ILCE-7CM2") == 1_800)
        #expect(replacedSony.clocks.offset(make: "FUJIFILM", model: "X100VI") == -7_200)

        // Matching errors explain why when cameras match, dates are missing, or camera is unknown.
        let midMeta = try #require(metadataByURL[URL(fileURLWithPath: "/b-iphone-mid.jpg", isDirectory: false)])
        #expect(throws: CameraClocks.MatchError.sameCamera("iPhone 16 Pro")) {
            _ = try beforeClocks.matching(reference: .init(refMeta), other: .init(midMeta))
        }
        #expect(throws: CameraClocks.MatchError.missingDate(isReference: false)) {
            _ = try beforeClocks.matching(reference: .init(refMeta), other: .init(MediaMetadata()))
        }
        #expect(throws: CameraClocks.MatchError.missingCamera(isReference: false)) {
            _ = try beforeClocks.matching(reference: .init(refMeta), other: .init(date: ten))
        }

        // Corrected capture order: equal corrected times and undated files keep non-alphabetical library order.
        let afterOrder = matched.clocks.orderedPicks(libraryOrder) { metadataByURL[$0] }
        #expect(afterOrder.map(\.path) == [
            "/e-sony-moment.jpg", "/d-iphone-moment.jpg", "/b-iphone-mid.jpg", "/c-sony-late.jpg",
            "/z-undated.jpg", "/a-undated.jpg",
        ])
        // Saved order wins; newly added files go to the end in corrected time order, undated last in library order.
        let withSaved = matched.clocks.orderedPicks(libraryOrder, savedOrder: ["/c-sony-late.jpg"]) { metadataByURL[$0] }
        #expect(withSaved.map(\.path) == [
            "/c-sony-late.jpg", "/e-sony-moment.jpg", "/d-iphone-moment.jpg", "/b-iphone-mid.jpg",
            "/z-undated.jpg", "/a-undated.jpg",
        ])

        // MediaGrouping sort and Day grouping both follow the corrected capture time (breaking ties by name).
        let shiftedItems = libraryOrder.map {
            MediaGrouping.Item(url: $0, metadata: metadataByURL[$0], cameraClocks: matched.clocks)
        }
        #expect(MediaGrouping.sort(shiftedItems, by: .captured).map(\.url.path) == [
            "/d-iphone-moment.jpg", "/e-sony-moment.jpg", "/b-iphone-mid.jpg", "/c-sony-late.jpg",
            "/a-undated.jpg", "/z-undated.jpg",
        ])
        let lateSony = MediaGrouping.Item(
            url: URL(fileURLWithPath: "/sony-night.jpg"),
            metadata: metadata { $0.captureDate = instant; $0.utcOffsetSeconds = 0; $0.make = "SONY"; $0.model = "ILCE-7CM2" },
            cameraClocks: matched.clocks
        )
        let shiftedDays = MediaGrouping.group([lateSony], by: .day, sortedBy: .captured, fallbackTimeZone: utc)
        #expect(shiftedDays.map(\.key) == [.day(.init(era: 1, year: 2026, month: 1, day: 24))])

        // One undo step for Match Camera Clocks and one for Reset Camera Clocks; selective undo works across a
        // grade edit made in between, while a later clock step blocks it.
        var history = EditHistory()
        let recorded1 = history.record(EditHistoryClockChange(before: beforeClocks, after: matched.clocks), label: "Match Camera Clocks")
        #expect(recorded1)
        let matchStepID = try #require(history.entries.last?.id)
        let sonyURL = URL(fileURLWithPath: "/e-sony-moment.jpg", isDirectory: false)
        var graded = Grade()
        graded.picture.exposure = 0.5
        let recorded2 = history.record([EditHistoryChange(media: sonyURL, before: Grade(), after: graded)],
                               label: "Change Adjustments", scope: .picture)
        #expect(recorded2)
        #expect(history.availability(.undo, scope: .media, target: matchStepID).canApply)
        let undoneAcrossGradeStep = history.perform(
            .undo, scope: .media, through: matchStepID,
            current: { $0 == sonyURL ? graded : Grade() },
            currentMark: { _ in .unmarked }
        )
        let undoneAcrossGrade = try #require(undoneAcrossGradeStep)
        #expect(undoneAcrossGrade.clocks == beforeClocks)
        #expect(undoneAcrossGrade.grades.isEmpty)
        let redoneAcrossGradeStep = history.perform(
            .redo, scope: .media, through: matchStepID,
            current: { $0 == sonyURL ? graded : Grade() },
            currentMark: { _ in .unmarked }
        )
        let redoneAcrossGrade = try #require(redoneAcrossGradeStep)
        #expect(redoneAcrossGrade.clocks == matched.clocks)

        let recorded3 = history.record(EditHistoryClockChange(before: matched.clocks, after: CameraClocks()), label: "Reset Camera Clocks")
        #expect(recorded3)
        #expect(!history.availability(.undo, scope: .media, target: matchStepID).canApply)
        let undoneResetStep = history.perform(.undo, current: { $0 == sonyURL ? graded : Grade() }, currentMark: { _ in .unmarked })
        let undoneReset = try #require(undoneResetStep)
        #expect(undoneReset.clocks == matched.clocks)
        let undoneGradeStep = history.perform(.undo, current: { $0 == sonyURL ? graded : Grade() }, currentMark: { _ in .unmarked })
        let undoneGrade = try #require(undoneGradeStep)
        #expect(undoneGrade.clocks == nil && undoneGrade.grades[sonyURL]?.picture.exposure == 0)
        let undoneMatchStep = history.perform(.undo, current: { _ in Grade() }, currentMark: { _ in .unmarked })
        let undoneMatch = try #require(undoneMatchStep)
        #expect(undoneMatch.clocks == CameraClocks())
        let redoneMatchStep = history.perform(.redo, current: { _ in Grade() }, currentMark: { _ in .unmarked })
        let redoneMatch = try #require(redoneMatchStep)
        #expect(redoneMatch.clocks == matched.clocks)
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

    private func sony(_ number: Int, _ shutter: Double, at seconds: Double = 0,
                      change: (inout MediaMetadata) -> Void = { _ in }) -> MediaGrouping.Item {
        item("/card/DSC0\(number).ARW", metadata: metadata {
            $0.captureDate = start.addingTimeInterval(seconds)
            $0.make = "SONY"
            $0.model = "ILCE-7CM2"
            $0.lens = "FE 35mm"
            $0.pixelSize = .init(width: 64, height: 36)
            $0.iso = 100
            $0.aperture = 4
            $0.focalLength = 35
            $0.shutterSeconds = shutter
            change(&$0)
        })
    }

    @Test func importedBracketsKeepOriginalsAndChooseReferenceByExposure() throws {
        let normal = sony(1001, 1 / 125)
        let dark = sony(1002, 1 / 500)
        let bright = sony(1003, 1 / 30, at: 1)
        let jpeg = item("/card/DSC01002.JPG", metadata: dark.metadata)
        let later = [sony(1004, 1 / 15, at: 7), sony(1005, 1 / 60, at: 7), sony(1006, 1 / 250, at: 7)]
        let groups = SonyExposureBracket.suggestions(in: later + [bright, jpeg, normal, dark])
        try #require(groups.count == 2)
        #expect(groups[0].short.url == dark.url)
        #expect(groups[0].reference.url == normal.url)
        #expect(groups[0].long.url == bright.url)
        #expect(groups[0].long.shutterSeconds == 1.0 / 30)
        #expect(groups[1].reference.url == later[1].url)
    }

    @Test func cleanBurstsKeepCaptureOrderAndCountOnlyOriginals() {
        let eight = (1001...1008).map { sony($0, 1 / 125, at: $0 < 1005 ? 0 : 1) }
        let later = (1101...1103).map { sony($0, 1 / 60, at: 4) }
        let jpeg = item("/card/DSC01002.JPG", metadata: eight[1].metadata)
        let copy = item(VirtualCopyKey.path(copying: eight[1].url.path, id: UUID()), metadata: eight[1].metadata)
        let earlier = (1201...1203).map { sony($0, 1 / 60, at: -5) }
        let imported = later + [copy, jpeg] + Array(eight.reversed()) + earlier
        let bursts = SonyExposureBracket.cleanBursts(in: imported)
        #expect(bursts.map { $0.map(\.url) } == [earlier.map(\.url), eight.map(\.url), later.map(\.url)])
        #expect(SonyExposureBracket.suggestions(in: imported).isEmpty)
    }

    @Test func spacedFramesNeedAnExplicitTetheredSequence() {
        let frames = (0..<3).map { sony(1200 + $0, 0.01, at: Double($0) * 4) }
        #expect(SonyExposureBracket.cleanBursts(in: frames).isEmpty)
        #expect(SonyExposureBracket.cleanBursts(in: frames, verifiedCapture: true).first?.count == 3)
    }

    @Test func neverExtractACleanBurstFromAnAmbiguousRun() {
        let trio = (1001...1003).map { sony($0, 1 / 125) }
        let runs: [[MediaGrouping.Item]] = [
            Array(trio.prefix(2)), trio + [trio[2]],
            trio + [sony(1005, 1 / 125)],
            trio + [sony(1004, 1 / 126)],
            trio + [sony(1004, 1 / 125) { $0.iso = 200 }],
            trio + [sony(1004, 1 / 125) { $0.lens = nil }],
            trio + [item("/card/DSC01004.ARW")],
            trio + [sony(1004, 1 / 125, at: -1)],
            trio + [sony(1004, 1 / 125, at: 2), sony(1005, 1 / 125, at: 3)],
            (1001...1009).map { sony($0, 1 / 125) },
        ]
        for run in runs {
            #expect(SonyExposureBracket.cleanBursts(in: run).isEmpty)
        }
    }

    @Test func neverExtractABracketFromAnAmbiguousRun() {
        let pair = [sony(1001, 1 / 500), sony(1002, 1 / 125)]
        let trio = pair + [sony(1003, 1 / 30)]
        let runs: [[MediaGrouping.Item]] = [
            pair, pair + [sony(1004, 1 / 30)], trio + [sony(1004, 1 / 30)],
            trio + [item("/card/DSC01004.ARW")], trio + trio,
            pair + [sony(1003, 1 / 30, at: 3)],
            pair + [sony(1003, 1 / 125)], pair + [sony(1003, 1 / 60)],
            pair + [item("/other/DSC01003.ARW", metadata: trio[2].metadata)],
        ]
        for run in runs {
            #expect(SonyExposureBracket.suggestions(in: run).isEmpty)
        }
        let changes: [(inout MediaMetadata) -> Void] = [
            { $0.make = "Other" }, { $0.model = "Other" }, { $0.lens = nil },
            { $0.focalLength = 50 }, { $0.iso = 200 }, { $0.aperture = 5.6 },
            { $0.pixelSize = .init(width: 36, height: 64) }, { $0.shutterSeconds = .nan },
            { $0.captureDate = nil }, { $0.shutterSeconds = nil },
        ]
        for change in changes {
            let run = pair + [sony(1003, 1 / 30, change: change)]
            #expect(SonyExposureBracket.suggestions(in: run).isEmpty)
        }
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
