import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct MediaMetadataTests {
    @Test func quickTimeDateKeepsSourceOffsetAndFraction() throws {
        let raw = "2026-01-23T23:59:59.250-08:30"
        let capture = try #require(MediaMetadataReader.quickTimeCaptureDate(raw))
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-01-24T08:29:59Z"))
        #expect(capture.offset == -8 * 3600 - 30 * 60)
        #expect(capture.date == utc.addingTimeInterval(0.25))
        #expect(MediaMetadataReader.quickTimeCaptureDate("2026-01-24T08:29:59Z")?.offset == 0)
        #expect(MediaMetadataReader.quickTimeCaptureDate("2026-01-24T13:59:59+0530")?.date == utc)
        #expect(MediaMetadataReader.quickTimeCaptureDate("2026-01-24 08:29:59 +0000")?.date == utc)
        #expect(MediaMetadataReader.quickTimeCaptureDate("2026-02-30T12:00:00Z") == nil)
        #expect(MediaMetadataReader.quickTimeCaptureDate("2026-01-24T08:29:59+05:60") == nil)
        #expect(MediaMetadataReader.quickTimeCaptureDate("2026-01-24T08:29:59Z junk") == nil)

        // A photo keeps its offset in a tag of its own. Dates in two zones share nothing, in any order.
        let photo = "2026:01:24 13:59:59"
        for (offset, seconds) in [("+05:30", 19_800), ("-08:00", -28_800), ("+05:30", 19_800)] {
            let capture = try #require(MediaMetadataReader.exifCaptureDate(photo, offset: offset))
            #expect(capture.date == utc.addingTimeInterval(TimeInterval(19_800 - seconds)) && capture.offset == seconds, "\(offset)")
        }
        // Without one it is this Mac's local time, and says so.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let local = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 24, hour: 13, minute: 59, second: 59)))
        let assumed = try #require(MediaMetadataReader.exifCaptureDate(photo, offset: nil))
        #expect(assumed.date == local && assumed.offset == nil)
        #expect(MediaMetadataReader.exifCaptureDate("0000:00:00 00:00:00", offset: nil) == nil)
        #expect(MediaMetadataReader.exifCaptureDate(photo, offset: "+99:00") == nil)
    }

    @Test func taggedStillReadsEXIFGPSAndOrientedSize() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "tagged.jpg")
        try writeStill(file, properties: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:01:23 12:09:00",
                kCGImagePropertyExifOffsetTimeOriginal: "+05:30",
                kCGImagePropertyExifLensModel: "Example 85mm", kCGImagePropertyExifISOSpeedRatings: [800],
                kCGImagePropertyExifExposureTime: 0.01, kCGImagePropertyExifFNumber: 1.8,
                kCGImagePropertyExifFocalLength: 85,
            ] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Example Camera",
                kCGImagePropertyTIFFModel: "Example Model",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 32.5, kCGImagePropertyGPSLatitudeRef: "S",
                kCGImagePropertyGPSLongitude: 117.25, kCGImagePropertyGPSLongitudeRef: "W",
            ] as [CFString: Any],
        ])
        let (metadata, format) = try await MediaMetadataReader.readWithFormat(file)
        #expect(format.container == "jpeg")
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-01-23T06:39:00Z"))
        #expect(metadata.captureDate == utc)
        #expect(metadata.utcOffsetSeconds == 19_800)
        #expect(metadata.captureTimeAssumesLocalZone == false)
        #expect(metadata.latitude == -32.5)
        #expect(metadata.longitude == -117.25)
        #expect(metadata.make == "Example Camera")
        #expect(metadata.model == "Example Model")
        #expect(metadata.lens == "Example 85mm")
        #expect(metadata.iso == 800)
        #expect(metadata.shutterSeconds == 0.01)
        #expect(metadata.aperture == 1.8)
        #expect(metadata.focalLength == 85)
        #expect(metadata.pictureProfile == nil)
        #expect(metadata.pixelSize?.width == 36)
        #expect(metadata.pixelSize?.height == 64)
        #expect(metadata.orientation == .portrait)
        #expect(metadata.audioTracks == nil)
        #expect(metadata.duration == nil)
        #expect(metadata.frameRate == nil)
        #expect(metadata.transfer == nil)

        let encoded = try JSONEncoder().encode(metadata)
        #expect(try JSONDecoder().decode(MediaMetadata.self, from: encoded) == metadata)

        // A clip writes its place as one text, which counts only when it is whole and on the globe.
        for (text, latitude, longitude) in [("+32.6600-117.3300+002.0/", 32.66, -117.33), ("-90+180/", -90, 180)] {
            let place = try #require(MediaMetadataReader.iso6709Location(text))
            #expect(place.latitude == latitude && place.longitude == longitude)
        }
        for invalid in ["+91.0-117.33/", "+32.66-181.0/", "+32.66/", "+NaN-117.33/", "+32.66-117.33/junk"] {
            #expect(MediaMetadataReader.iso6709Location(invalid) == nil, "\(invalid)")
        }
    }

    @Test func catalogReusesCompleteMetadataAndRereadsChangedFiles() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appending(path: "first.jpg")
        let second = directory.appending(path: "second.jpg")
        try writeStill(first)
        try writeStill(second)
        let folder = directory.appending(path: "cache"), cache = AnalysisCache(directory: folder)
        func entries() throws -> Int { try cache.stats(feature: "media.metadata").entries }
        let count = CatalogReadCount()
        let reader: @Sendable (URL) async throws -> MediaMetadata = { url in
            await count.record()
            return try await MediaMetadataReader.read(url)
        }

        // Read only, it makes no cache, and later adds nothing to one.
        let cold = try await MediaMetadataReader.readCatalog([first, second], cache: cache, readOnly: true)
        #expect(cold.count == 2 && !FileManager.default.fileExists(atPath: folder.path))

        // An empty answer, a file that changed while it was read, and a cancelled read are not saved.
        _ = try await MediaMetadataReader.readCatalog([first], cache: cache) { _ in MediaMetadata() }
        #expect(try entries() == 0)
        let changing = directory.appending(path: "changing.jpg")
        try writeStill(changing)
        _ = try await MediaMetadataReader.readCatalog([changing], cache: cache) { url in
            let metadata = try await MediaMetadataReader.read(url)
            try Data([0]).write(to: url, options: .atomic)
            return metadata
        }
        #expect(try entries() == 0)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { signal.finish() }
            return try await MediaMetadataReader.readCatalog([first], cache: cache) { url in
                let metadata = try await MediaMetadataReader.read(url)
                signal.yield(())
                try await Task.sleep(for: .seconds(20))
                return metadata
            }
        }
        var events = started.makeAsyncIterator()
        _ = await events.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try entries() == 0)

        #expect(try await MediaMetadataReader.readCatalog([first], cache: cache, reader: reader)[first] == cold[first])
        #expect(try await MediaMetadataReader.readCatalog([first, second], cache: cache, readOnly: true, reader: reader) == cold)
        #expect(await count.total == 2)
        #expect(try entries() == 1)
        #expect(try await MediaMetadataReader.readCatalog([first, second], cache: cache, reader: reader) == cold)
        #expect(await count.total == 3)
        let warm = try await MediaMetadataReader.readCatalog([first, second], cache: cache, reader: reader)
        #expect(warm == cold)
        #expect(await count.total == 3)

        let replacement = directory.appending(path: "replacement.jpg")
        try writeStill(replacement, properties: [kCGImagePropertyOrientation: 6])
        try FileManager.default.removeItem(at: second)
        try FileManager.default.moveItem(at: replacement, to: second)
        let refreshed = try await MediaMetadataReader.readCatalog([first, second], cache: cache, reader: reader)
        #expect(await count.total == 4)
        #expect(refreshed[first] == cold[first])
        #expect(refreshed[second]?.orientation == .portrait)
    }

    private actor CatalogReadCount {
        private(set) var total = 0

        func record() { total += 1 }
    }

    private func scratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyMediaMetadata-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func writeStill(_ file: URL, properties: [CFString: Any] = [:]) throws {
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL,
                                                                        UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
