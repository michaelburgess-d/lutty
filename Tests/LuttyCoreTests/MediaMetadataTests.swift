import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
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
    }

    @Test func exifDateDistinguishesOffsetFromLocalTime() throws {
        let raw = "2026:01:23 12:09:00"
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-01-23T06:39:00Z"))
        let capture = try #require(MediaMetadataReader.exifCaptureDate(raw, offset: "+05:30"))
        #expect(capture.date == utc)
        #expect(capture.offset == 19_800)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let local = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 23,
                                                                     hour: 12, minute: 9)))
        let assumed = try #require(MediaMetadataReader.exifCaptureDate(raw, offset: nil))
        #expect(assumed.date == local)
        #expect(assumed.offset == nil)
        #expect(MediaMetadataReader.exifCaptureDate("0000:00:00 00:00:00", offset: nil) == nil)
        #expect(MediaMetadataReader.exifCaptureDate(raw, offset: "+99:00") == nil)
    }

    @Test func iso6709RequiresCompleteInRangeCoordinatePair() throws {
        let location = try #require(MediaMetadataReader.iso6709Location("+32.6600-117.3300+002.0/"))
        #expect(location.latitude == 32.66)
        #expect(location.longitude == -117.33)
        let pole = try #require(MediaMetadataReader.iso6709Location("-90+180/"))
        #expect(pole.latitude == -90)
        #expect(pole.longitude == 180)
        for invalid in ["+91.0-117.33/", "+32.66-181.0/", "+32.66/", "+NaN-117.33/", "+32.66-117.33/junk"] {
            #expect(MediaMetadataReader.iso6709Location(invalid) == nil)
        }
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
    }

    @Test func sonyClipNamesItsCameraAndSettings() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "C0001.mp4")
        try await writeTestVideo(to: file)
        #expect(try await MediaMetadataReader.read(file).make == nil)
        // The clip's own header, then the parts that hold Sony's metadata.
        let handler = SonyFixture.box("hdlr", SonyFixture.be(0, 8), Array("nrtm".utf8))
        let meta = SonyFixture.box("meta", SonyFixture.be(0, 4), handler, SonyFixture.box("xml ", SonyFixture.be(0, 4), SonyFixture.xml()))
        try (Data(contentsOf: file) + Data(meta)).write(to: file)
        let metadata = try await MediaMetadataReader.read(file)
        #expect(metadata.make == "SONY", "spelled as in Sony stills, so both group as one camera")
        #expect(metadata.model == "ILCE-7CM2")
        #expect(metadata.lens == "FE 35mm F1.8")
        #expect(metadata.pictureProfile == "S-Log3 / S-Gamut3.Cine")
        #expect(metadata.duration != nil)
    }

    @Test func untaggedStillKeepsFileCreationDateSeparate() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "untagged.jpg")
        try writeStill(file)
        let facts = try file.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        let metadata = try await MediaMetadataReader.read(file)
        #expect(metadata.captureDate == nil)
        #expect(metadata.utcOffsetSeconds == nil)
        #expect(metadata.latitude == nil)
        #expect(metadata.longitude == nil)
        #expect(metadata.make == nil)
        #expect(metadata.model == nil)
        let creationDate = try #require(facts.creationDate)
        let fileSize = try #require(facts.fileSize)
        #expect(metadata.fileCreationDate == creationDate)
        #expect(metadata.fileSize == Int64(fileSize))
        #expect(metadata.pixelSize?.width == 64)
        #expect(metadata.pixelSize?.height == 36)
        #expect(metadata.orientation == .landscape)
    }

    @Test func quickTimeReadsTagsAndTracks() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let picture = directory.appending(path: "picture.mp4")
        try await writeTestVideo(to: picture)
        let silent = try await MediaMetadataReader.read(picture)
        #expect(silent.audioTracks?.isEmpty == true)

        let sound = directory.appending(path: "sound.wav")
        try writeMonoSilence(sound)
        let movie = directory.appending(path: "tagged.mov")
        let composition = AVMutableComposition()
        let video = try await insertTrack(.video, from: picture, into: composition)
        video.preferredTransform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0)
        _ = try await insertTrack(.audio, from: sound, into: composition)

        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        session.metadata = [
            item(.quickTimeMetadataCreationDate, "2026-01-23T23:59:59-08:30"),
            item(.quickTimeMetadataLocationISO6709, "+32.6600-117.3300/"),
            item(.quickTimeMetadataMake, "Example Camera"),
            item(.quickTimeMetadataModel, "Example Model"),
        ]
        if #available(macOS 15.0, *) {
            try await session.export(to: movie, as: .mov)
        } else {
            session.outputURL = movie
            session.outputFileType = .mov
            await session.export()
            if let error = session.error { throw error }
            try #require(session.status == .completed)
        }

        let metadata = try await MediaMetadataReader.read(movie)
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-01-24T08:29:59Z"))
        #expect(metadata.captureDate == utc)
        #expect(metadata.utcOffsetSeconds == -30_600)
        #expect(metadata.captureTimeAssumesLocalZone == false)
        #expect(metadata.latitude == 32.66)
        #expect(metadata.longitude == -117.33)
        #expect(metadata.make == "Example Camera")
        #expect(metadata.model == "Example Model")
        #expect(metadata.pixelSize?.width == 36)
        #expect(metadata.pixelSize?.height == 64)
        #expect(metadata.orientation == .portrait)
        let duration = try #require(metadata.duration)
        let fps = try #require(metadata.frameRate)
        #expect(abs(duration - 1) < 0.05)
        #expect(abs(fps - 30) < 0.05)
        #expect(metadata.transfer == .sdr)
        let tracks = try #require(metadata.audioTracks)
        #expect(tracks.count == 1)
        #expect(tracks.first?.channels == 1)
        #expect((metadata.fileSize ?? 0) > 0)
    }

    @Test func expiredAndCancelledReadsThrow() async {
        let file = URL(fileURLWithPath: "/unused.jpg")
        await #expect(throws: LuttyError.self) {
            _ = try await MediaMetadataReader.read(file, timeout: .zero)
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MediaMetadataReader.read(file)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func catalogReusesCompleteMetadataAndRereadsChangedFiles() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appending(path: "first.jpg")
        let second = directory.appending(path: "second.jpg")
        try writeStill(first)
        try writeStill(second)
        let cache = AnalysisCache(directory: directory.appending(path: "cache"))
        let count = CatalogReadCount()
        let reader: @Sendable (URL) async throws -> MediaMetadata = { url in
            await count.record()
            return try await MediaMetadataReader.read(url)
        }

        let cold = try await MediaMetadataReader.readCatalog([first, second], cache: cache, reader: reader)
        #expect(await count.total == 2)
        #expect(cold.count == 2)
        let warm = try await MediaMetadataReader.readCatalog([first, second], cache: cache, reader: reader)
        #expect(warm == cold)
        #expect(await count.total == 2)

        let replacement = directory.appending(path: "replacement.jpg")
        try writeStill(replacement, properties: [kCGImagePropertyOrientation: 6])
        try FileManager.default.removeItem(at: second)
        try FileManager.default.moveItem(at: replacement, to: second)
        let refreshed = try await MediaMetadataReader.readCatalog([first, second], cache: cache, reader: reader)
        #expect(await count.total == 3)
        #expect(refreshed[first] == cold[first])
        #expect(refreshed[second]?.orientation == .portrait)
    }

    @Test func aReadOnlyCatalogUsesTheCacheWithoutCreatingOrFillingIt() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appending(path: "first.jpg")
        let second = directory.appending(path: "second.jpg")
        try writeStill(first)
        try writeStill(second)
        let cacheDirectory = directory.appending(path: "cache")
        let cache = AnalysisCache(directory: cacheDirectory)

        let cold = try await MediaMetadataReader.readCatalog([first, second], cache: cache, readOnly: true)
        #expect(cold.count == 2)
        #expect(!FileManager.default.fileExists(atPath: cacheDirectory.path))

        _ = try await MediaMetadataReader.readCatalog([first], cache: cache)
        let mixed = try await MediaMetadataReader.readCatalog([first, second], cache: cache, readOnly: true)
        #expect(mixed == cold)
        #expect(try cache.stats(feature: "media.metadata").entries == 1)
    }

    @Test func captureDatesInDifferentZonesDoNotShareAFormatter() throws {
        let raw = "2026:01:24 13:59:59"
        let east = try #require(MediaMetadataReader.exifCaptureDate(raw, offset: "+05:30"))
        let west = try #require(MediaMetadataReader.exifCaptureDate(raw, offset: "-08:00"))
        #expect(west.date.timeIntervalSince(east.date) == 13.5 * 3_600)
        #expect(MediaMetadataReader.exifCaptureDate(raw, offset: "+05:30")?.date == east.date)
    }

    @Test func catalogSkipsIncompleteAndSupersededReads() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "original.jpg")
        try writeStill(file)
        let cache = AnalysisCache(directory: directory.appending(path: "cache"))

        _ = try await MediaMetadataReader.readCatalog([file], cache: cache) { _ in MediaMetadata() }
        #expect(try cache.stats(feature: "media.metadata").entries == 0)

        _ = try await MediaMetadataReader.readCatalog([file], cache: cache) { url in
            let metadata = try await MediaMetadataReader.read(url)
            try Data([0]).write(to: url, options: .atomic)
            return metadata
        }
        #expect(try cache.stats(feature: "media.metadata").entries == 0)
    }

    @Test func catalogTreatsAnUnavailableCacheAsAMiss() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "original.jpg")
        try writeStill(file)
        let unusableDirectory = directory.appending(path: "cache")
        try Data([0]).write(to: unusableDirectory)
        let result = try await MediaMetadataReader.readCatalog([file], cache: AnalysisCache(directory: unusableDirectory))
        #expect(result[file]?.orientation == .landscape)
    }

    @Test func cancelledCatalogReadDoesNotWriteAnEntry() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "original.jpg")
        try writeStill(file)
        let cache = AnalysisCache(directory: directory.appending(path: "cache"))
        let (started, signal) = AsyncStream<Void>.makeStream()
        defer { signal.finish() }
        let task = Task {
            try await MediaMetadataReader.readCatalog([file], cache: cache) { url in
                let metadata = try await MediaMetadataReader.read(url)
                signal.yield(())
                try await Task.sleep(for: .seconds(2))
                return metadata
            }
        }
        defer { task.cancel() }
        var events = started.makeAsyncIterator()
        _ = await events.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try cache.stats(feature: "media.metadata").entries == 0)
    }

    @Test func aPartialCacheChunkCommitsWhileAnotherFileIsStillReading() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let finished = directory.appending(path: "finished.jpg")
        let slow = directory.appending(path: "slow.jpg")
        try writeStill(finished)
        try writeStill(slow)
        let cache = AnalysisCache(directory: directory.appending(path: "cache"))
        let (slowStarted, started) = AsyncStream<Void>.makeStream()
        let (slowRelease, release) = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { started.finish() }
            return try await MediaMetadataReader.readCatalog([finished, slow], cache: cache) { url in
                let metadata = try await MediaMetadataReader.read(url)
                if url == slow {
                    started.yield(())
                    var gate = slowRelease.makeAsyncIterator()
                    _ = await gate.next()
                }
                return metadata
            }
        }
        defer {
            task.cancel()
            release.finish()
        }
        var events = slowStarted.makeAsyncIterator()
        _ = await events.next()

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while try cache.stats(feature: "media.metadata").entries == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try cache.stats(feature: "media.metadata").entries == 1)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try cache.stats(feature: "media.metadata").entries == 1)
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

    private func writeMonoSilence(_ file: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(buffer.frameLength) { samples[index] = 0 }
        let writer = try AVAudioFile(forWriting: file, settings: format.settings)
        try writer.write(from: buffer)
    }

    private func insertTrack(_ mediaType: AVMediaType, from file: URL,
                             into composition: AVMutableComposition) async throws -> AVMutableCompositionTrack {
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: mediaType).first)
        let output = try #require(composition.addMutableTrack(withMediaType: mediaType,
                                                               preferredTrackID: kCMPersistentTrackID_Invalid))
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
        try output.insertTimeRange(range, of: track, at: .zero)
        return output
    }

    private func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }
}
