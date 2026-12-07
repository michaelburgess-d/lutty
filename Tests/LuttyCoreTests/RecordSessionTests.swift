import CoreMedia
import Darwin
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordSessionTests {
    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LuttyRecordSession-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeCompletedCamera(
        originNanoseconds: Int64,
        firstSampleNanoseconds: Int64,
        lastSampleNanoseconds: Int64? = nil,
        durationNanoseconds: Int64? = nil,
        audio: RecordAudioMetadata? = nil,
        fileName: String = "camera.mov"
    ) throws -> RecordStream {
        RecordStream(
            kind: .camera,
            status: .completed,
            writerOutcome: .finalized,
            fileName: fileName,
            container: .mov,
            isFragmented: true,
            timing: try RecordStreamTiming(
                firstSampleNanoseconds: firstSampleNanoseconds,
                lastSampleNanoseconds: lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: durationNanoseconds,
                isVariableFrameRate: false
            ),
            video: RecordVideoMetadata(
                width: 1920,
                height: 1080,
                nominalFrameRate: 30,
                codec: .hevc,
                colorSpace: .deviceNative,
                rotationDegrees: 0
            ),
            audio: audio,
            sourceDevice: RecordDeviceMetadata(deviceID: "cam-1", displayName: "FaceTime HD")
        )
    }

    private func makeCompletedScreen(
        originNanoseconds: Int64,
        firstSampleNanoseconds: Int64,
        lastSampleNanoseconds: Int64? = nil,
        durationNanoseconds: Int64? = nil,
        audio: RecordAudioMetadata? = nil,
        fileName: String = "screen.mov"
    ) throws -> RecordStream {
        RecordStream(
            kind: .screen,
            status: .completed,
            writerOutcome: .finalized,
            fileName: fileName,
            container: .mov,
            isFragmented: true,
            timing: try RecordStreamTiming(
                firstSampleNanoseconds: firstSampleNanoseconds,
                lastSampleNanoseconds: lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: durationNanoseconds,
                isVariableFrameRate: true
            ),
            video: RecordVideoMetadata(
                width: 3840,
                height: 2160,
                nominalFrameRate: 30,
                codec: .hevc,
                colorSpace: .sRGB
            ),
            audio: audio,
            sourceDevice: RecordDeviceMetadata(
                deviceID: "display-1",
                displayName: "Built-in Retina Display",
                screenTargetKind: .display
            )
        )
    }

    private func makeCompletedMicrophone(
        originNanoseconds: Int64,
        firstSampleNanoseconds: Int64,
        lastSampleNanoseconds: Int64? = nil,
        durationNanoseconds: Int64? = nil,
        fileName: String = "voice.wav"
    ) throws -> RecordStream {
        RecordStream(
            kind: .microphone,
            status: .completed,
            writerOutcome: .finalized,
            fileName: fileName,
            container: .wav,
            isFragmented: false,
            timing: try RecordStreamTiming(
                firstSampleNanoseconds: firstSampleNanoseconds,
                lastSampleNanoseconds: lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: durationNanoseconds,
                isVariableFrameRate: false
            ),
            video: nil,
            audio: RecordAudioMetadata(
                content: .microphone,
                codec: .pcm,
                sampleRate: 48_000,
                channels: 1
            ),
            sourceDevice: RecordDeviceMetadata(deviceID: "mic-1", displayName: "MacBook Pro Microphone")
        )
    }

    private func makeInProgressMicrophone(
        originNanoseconds: Int64,
        firstSampleNanoseconds: Int64,
        fileName: String = "voice.wav"
    ) throws -> RecordStream {
        RecordStream(
            kind: .microphone,
            status: .recording,
            writerOutcome: .unfinalized,
            fileName: fileName,
            container: .wav,
            isFragmented: false,
            timing: try RecordStreamTiming(
                firstSampleNanoseconds: firstSampleNanoseconds,
                relativeTo: originNanoseconds
            ),
            audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1)
        )
    }

    private func lstatMode(at url: URL) -> mode_t? {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &info)
        }
        return result == 0 ? (info.st_mode & S_IFMT) : nil
    }

    @Test func roundTripLeanMultiStreamManifestDuplicateAudioMetadataAndCanonicalDateEncoding() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("Talk 2026-12-04", isDirectory: true)

        let owner = try RecordTakeOwner.claimNextTake(in: sessionDir)
        defer { owner.close() }
        #expect(owner.takeNumber == 1)
        #expect(owner.directoryURL.lastPathComponent == "Take 1")

        let origin: Int64 = 100_000_000_000
        let end: Int64 = 130_500_000_000
        let clock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: end)

        let camera = try makeCompletedCamera(
            originNanoseconds: origin,
            firstSampleNanoseconds: 100_016_666_667,
            lastSampleNanoseconds: 130_483_333_333,
            durationNanoseconds: 30_500_000_000,
            audio: RecordAudioMetadata(
                content: .microphone,
                codec: .aac,
                sampleRate: 48_000,
                channels: 1,
                duplicateOf: .microphone
            )
        )
        let screen = try makeCompletedScreen(
            originNanoseconds: origin,
            firstSampleNanoseconds: 100_040_000_000,
            lastSampleNanoseconds: 130_400_000_000,
            durationNanoseconds: 30_460_000_000,
            audio: RecordAudioMetadata(
                content: .systemAudio,
                codec: .aac,
                sampleRate: 48_000,
                channels: 2
            )
        )
        let microphone = try makeCompletedMicrophone(
            originNanoseconds: origin,
            firstSampleNanoseconds: 100_002_000_000,
            lastSampleNanoseconds: 130_498_000_000,
            durationNanoseconds: 30_498_000_000
        )

        // Fractional seconds in createdAt normalize to whole-second UTC ISO-8601.
        let session = try RecordSession(
            name: "Talk",
            takeNumber: 1,
            createdAt: Date(timeIntervalSince1970: 1_796_398_200.75),
            status: .completed,
            clock: clock,
            streams: RecordStreams(camera: camera, microphone: microphone, screen: screen)
        )

        try owner.publishInitial(session)
        let entries = try FileManager.default.contentsOfDirectory(atPath: owner.directoryURL.path)
        #expect(entries == [RecordSession.manifestFileName])

        let loadedViaOwner = try owner.loadManifest()
        let loadedReadOnly = try RecordSession.load(fromTakeDirectory: owner.directoryURL)
        #expect(loadedViaOwner == session)
        #expect(loadedReadOnly == session)
        #expect(loadedReadOnly.version == RecordSession.currentVersion)
        #expect(loadedReadOnly.clock.durationNanoseconds == 30_500_000_000)
        // Duplicate-audio metadata is preserved as declarative metadata without automatic suppression.
        #expect(loadedReadOnly.streams.camera?.audio?.duplicateOf == .microphone)
        #expect(loadedReadOnly.streams.microphone?.audio?.duplicateOf == nil)

        // One canonical UTC date encoding completely independent of caller encoder/decoder strategies.
        let strategies: [(JSONEncoder.DateEncodingStrategy, JSONDecoder.DateDecodingStrategy)] = [
            (.deferredToDate, .deferredToDate),
            (.secondsSince1970, .secondsSince1970),
            (.millisecondsSince1970, .millisecondsSince1970),
            (.iso8601, .iso8601),
        ]
        var encodedOutputs: [String] = []
        for (encodeStrategy, decodeStrategy) in strategies {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = encodeStrategy
            let encoded = try encoder.encode(session)
            let jsonText = try #require(String(data: encoded, encoding: .utf8))
            #expect(jsonText.contains(#""createdAt":"2026-12-04T15:30:00Z""#))
            encodedOutputs.append(jsonText)

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = decodeStrategy
            let decoded = try decoder.decode(RecordSession.self, from: encoded)
            #expect(decoded == session)
        }
        #expect(Set(encodedOutputs).count == 1)

        // Rejects non-canonical date formats (fractional seconds, non-UTC offset, numeric date).
        let canonicalJSON = try #require(encodedOutputs.first)
        for badDateReplacement in [
            #""createdAt":"2026-12-04T15:30:00.500Z""#,
            #""createdAt":"2026-12-04T16:30:00+01:00""#,
            #""createdAt":1796398200"#,
        ] {
            let mutated = canonicalJSON.replacingOccurrences(
                of: #""createdAt":"2026-12-04T15:30:00Z""#,
                with: badDateReplacement
            )
            #expect(mutated != canonicalJSON)
            #expect(throws: RecordSessionError.self) {
                _ = try RecordSession.decode(from: Data(mutated.utf8))
            }
        }

        // Optional source subsets and duplicate-audio referential validation.
        let micOnly = try RecordSession(
            name: "Voice Memo",
            takeNumber: 1,
            status: .completed,
            clock: clock,
            streams: RecordStreams(microphone: microphone)
        )
        #expect(micOnly.streams.all.map(\.kind) == [.microphone])

        let screenOnly = try RecordSession(
            name: "Screen Only",
            takeNumber: 1,
            status: .completed,
            clock: clock,
            streams: RecordStreams(screen: screen)
        )
        #expect(screenOnly.streams.all.map(\.kind) == [.screen])

        // Rejects empty streams, dangling duplicateOf, mismatched audio duplicateOf, and circular duplicateOf.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Empty", takeNumber: 1, status: .completed, clock: clock, streams: RecordStreams())
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "MissingDup",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(camera: camera)
            )
        }
        let mismatchedDupCamera = try makeCompletedCamera(
            originNanoseconds: origin,
            firstSampleNanoseconds: origin,
            audio: RecordAudioMetadata(content: .microphone, codec: .aac, sampleRate: 48_000, channels: 1, duplicateOf: .screen)
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "MismatchedDup",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(camera: mismatchedDupCamera, screen: screen)
            )
        }
        let circularMic = RecordStream(
            kind: .microphone,
            status: .completed,
            writerOutcome: .finalized,
            fileName: "voice.wav",
            container: .wav,
            timing: try RecordStreamTiming(firstSampleNanoseconds: origin, relativeTo: origin),
            audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1, duplicateOf: .camera)
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "CircularDup",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(camera: camera, microphone: circularMic)
            )
        }
    }

    @Test func monotonicNanosecondsNormalization48kHzSubNanosecondBoundariesAndOverflow() throws {
        // 48 kHz mapped timestamps against a host origin with a nonzero fractional-second nanosecond component.
        let originNanoseconds: Int64 = 42_123_456_789
        let endNanoseconds: Int64 = 52_987_654_321
        let clock = try RecordClock(
            kind: .syntheticMonotonic,
            originNanoseconds: originNanoseconds,
            endNanoseconds: endNanoseconds
        )

        // Exact 48 kHz sample (42.125 s = 42_125_000_000 ns) -> +1_543_211 ns.
        let exactTiming = try RecordStreamTiming(
            firstSampleTime: CMTime(value: 2_022_000, timescale: 48_000),
            relativeTo: originNanoseconds
        )
        #expect(exactTiming.firstSampleNanoseconds == 42_125_000_000)
        #expect(exactTiming.startOffsetNanoseconds == 1_543_211)

        // Repeating 1/3 ns (42_123_458_333.333... ns -> 42_123_458_333 ns) -> +1_544 ns.
        let thirdBelowTiming = try RecordStreamTiming(
            firstSampleTime: CMTime(value: 2_021_926, timescale: 48_000),
            relativeTo: originNanoseconds
        )
        #expect(thirdBelowTiming.firstSampleNanoseconds == 42_123_458_333)
        #expect(thirdBelowTiming.startOffsetNanoseconds == 1_544)

        // Repeating 2/3 ns (42_123_479_166.666... ns -> 42_123_479_167 ns) -> +22_378 ns.
        let twoThirdsAboveTiming = try RecordStreamTiming(
            firstSampleTime: CMTime(value: 2_021_927, timescale: 48_000),
            relativeTo: originNanoseconds
        )
        #expect(twoThirdsAboveTiming.firstSampleNanoseconds == 42_123_479_167)
        #expect(twoThirdsAboveTiming.startOffsetNanoseconds == 22_378)

        // Pre-buffered 48 kHz sample slightly before fractional origin -> exact negative offset -19_289 ns.
        let preBufferedTiming = try RecordStreamTiming(
            firstSampleTime: CMTime(value: 2_021_925, timescale: 48_000),
            relativeTo: originNanoseconds
        )
        #expect(preBufferedTiming.firstSampleNanoseconds == 42_123_437_500)
        #expect(preBufferedTiming.startOffsetNanoseconds == -19_289)

        // Monotonic offsets are independent of wall-clock createdAt dates.
        let mic = RecordStream(
            kind: .microphone,
            status: .completed,
            writerOutcome: .finalized,
            fileName: "voice.wav",
            container: .wav,
            timing: preBufferedTiming,
            audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1)
        )
        let earlyWall = try RecordSession(
            name: "ClockCheck",
            takeNumber: 1,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            status: .completed,
            clock: clock,
            streams: RecordStreams(microphone: mic)
        )
        let laterWall = try RecordSession(
            name: "ClockCheck",
            takeNumber: 1,
            createdAt: Date(timeIntervalSince1970: 1_900_000_000),
            status: .completed,
            clock: clock,
            streams: RecordStreams(microphone: mic)
        )
        #expect(earlyWall.streams.microphone?.timing.startOffsetNanoseconds == laterWall.streams.microphone?.timing.startOffsetNanoseconds)
        #expect(earlyWall.streams.microphone?.timing.startOffsetNanoseconds == -19_289)

        // Sub-nanosecond rounding boundaries: below 0.5 ns, exact 0.5 ns ties (half-to-even), above 0.5 ns.
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 1, timescale: 2_000_000_001)) == 0)
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 3, timescale: 2_000_000_001)) == 1)

        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 1, timescale: 2_000_000_000)) == 0)
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 3, timescale: 2_000_000_000)) == 2)
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 5, timescale: 2_000_000_000)) == 2)
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 7, timescale: 2_000_000_000)) == 4)

        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 1, timescale: 1_999_999_999)) == 1)
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 3, timescale: 1_999_999_999)) == 2)

        // Signed half-to-even ties via normalizeToNanoseconds.
        #expect(try RecordClock.normalizeToNanoseconds(CMTime(value: -1, timescale: 2_000_000_000)) == 0)
        #expect(try RecordClock.normalizeToNanoseconds(CMTime(value: -3, timescale: 2_000_000_000)) == -2)
        #expect(try RecordClock.normalizeToNanoseconds(CMTime(value: -5, timescale: 2_000_000_000)) == -2)

        // Negative sub-nanosecond input is rejected BEFORE rounding on absolute host timestamps.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.normalizeHostTimestamp(CMTime(value: -1, timescale: 2_000_000_001))
        }

        // Invalid CMTime inputs and non-positive timescales are rejected.
        let foreignEpoch = CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1)
        let zeroTimescale = CMTime(value: 10, timescale: 0, flags: .valid, epoch: 0)
        let negativeTimescale = CMTime(value: 10, timescale: -600, flags: .valid, epoch: 0)
        for badTime in [CMTime.invalid, .indefinite, .positiveInfinity, .negativeInfinity, foreignEpoch, zeroTimescale, negativeTimescale] {
            #expect(throws: RecordSessionError.self) {
                _ = try RecordClock.normalizeToNanoseconds(badTime)
            }
            #expect(throws: RecordSessionError.self) {
                _ = try RecordClock.normalizeHostTimestamp(badTime)
            }
        }

        // Overflow boundaries during normalization and checked post-normalization integer arithmetic.
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: Int64.max, timescale: 1_000_000_000)) == Int64.max)
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 9_223_372_036, timescale: 1)) == 9_223_372_036_000_000_000)
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.normalizeHostTimestamp(CMTime(value: 9_223_372_037, timescale: 1))
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.normalizeHostTimestamp(CMTime(value: Int64.max, timescale: 1))
        }
        // Exact Int64.max - 0.75 ns rounds to Int64.max - 1 (valid); Int64.max + 0.5 ns rounds up to Int64.max + 1 (overflow).
        #expect(try RecordClock.normalizeHostTimestamp(CMTime(value: 7_378_697_629_483_820_645, timescale: 800_000_000)) == Int64.max - 1)
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.normalizeHostTimestamp(CMTime(value: 7_378_697_629_483_820_646, timescale: 800_000_000))
        }

        // Checked integer arithmetic rejects signed 64-bit overflow/underflow.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.offsetNanoseconds(from: -1, to: Int64.max)
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.offsetNanoseconds(from: 1, to: Int64.min)
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.addNanoseconds(Int64.max, 1)
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordClock.addNanoseconds(Int64.min, -1)
        }

        // Drifted offset (off by 1 ns) fails validation.
        let driftedMic = RecordStream(
            kind: .microphone,
            status: .completed,
            writerOutcome: .finalized,
            fileName: "voice.wav",
            container: .wav,
            timing: RecordStreamTiming(
                firstSampleNanoseconds: originNanoseconds + 10_000_000,
                startOffsetNanoseconds: 10_000_001
            ),
            audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1)
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Drifted",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: driftedMic)
            )
        }
    }

    @Test func concurrentNumberedClaimsAreUniqueMonotonicAndRetryOnlyOnCollision() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Take naming helpers.
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 4
        components.hour = 12
        components.timeZone = utc
        let date = try #require(Calendar(identifier: .gregorian).date(from: components))
        #expect(RecordTakeNaming.sessionFolderName(name: "Talk", date: date, timeZone: utc) == "Talk 2026-12-04")
        #expect(RecordTakeNaming.sanitizedSessionName("  ..Demo / Part: 1\n ") == "Demo Part 1")
        #expect(RecordTakeNaming.sanitizedSessionName("   ...  ") == RecordTakeNaming.defaultSessionName)
        #expect(try RecordTakeNaming.takeFolderName(for: 1) == "Take 1")
        #expect(throws: RecordSessionError.self) { _ = try RecordTakeNaming.takeFolderName(for: 0) }
        #expect(RecordTakeNaming.takeNumber(from: "take 42") == 42)
        #expect(RecordTakeNaming.takeNumber(from: "Take 0") == nil)
        #expect(RecordTakeNaming.takeNumber(from: "Take 01") == nil)
        #expect(RecordTakeNaming.takeNumber(from: "Take 2 copy") == nil)

        // Pre-seed Take 1 and Take 3 (simulating Take 2 discarded) + unrelated file.
        let sessionDir = scratch.appendingPathComponent("Talk 2026-12-04", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir.appendingPathComponent("Take 1"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionDir.appendingPathComponent("Take 3"), withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: sessionDir.appendingPathComponent("README.txt"))

        // Launch 12 concurrent atomic take claims; all must receive unique monotonic numbers 4...15.
        let claimCount = 12
        let claimed: [(Int, URL)] = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for _ in 0..<claimCount {
                group.addTask {
                    let owner = try RecordTakeOwner.claimNextTake(in: sessionDir)
                    defer { owner.close() }
                    let number = try #require(owner.takeNumber)
                    return (number, owner.directoryURL)
                }
            }
            var results: [(Int, URL)] = []
            for try await item in group {
                results.append(item)
            }
            return results
        }
        #expect(claimed.count == claimCount)
        #expect(Set(claimed.map(\.0)) == Set(4...(3 + claimCount)))
        for (number, url) in claimed {
            #expect(url.lastPathComponent == "Take \(number)")
            #expect(lstatMode(at: url) == S_IFDIR)
        }

        // Single serialized take owner contract: second owner is rejected while active, accepted after close.
        let exclusiveOwner = try RecordTakeOwner.claimNextTake(in: sessionDir)
        let takeURL = exclusiveOwner.directoryURL
        let busyError = try #require(throws: RecordSessionError.self) {
            _ = try RecordTakeOwner.openExisting(at: takeURL)
        }
        #expect(busyError == .takeAlreadyOwned(path: takeURL.standardizedFileURL.path))

        exclusiveOwner.close()
        let closedError = try #require(throws: RecordSessionError.self) {
            _ = try exclusiveOwner.prepareMediaFileURL(named: "camera.mov")
        }
        #expect(closedError == .ownerClosed(path: takeURL.standardizedFileURL.path))

        let reopenedOwner = try RecordTakeOwner.openExisting(at: takeURL)
        reopenedOwner.close()

        // Retry only on EEXIST collision; immediately fail without retrying on non-collision errors.
        let retryDir = scratch.appendingPathComponent("RetrySemantics", isDirectory: true)
        try FileManager.default.createDirectory(at: retryDir, withIntermediateDirectories: true)

        var nonCollisionAttempts = 0
        let accessError = try #require(throws: RecordSessionError.self) {
            _ = try RecordTakeOwner.claimNextTake(in: retryDir) { _, _, _ in
                nonCollisionAttempts += 1
                return EACCES
            }
        }
        #expect(nonCollisionAttempts == 1)
        if case let .ioFailed(_, _, code) = accessError {
            #expect(code == EACCES)
        } else {
            Issue.record("Expected ioFailed(EACCES), got \(accessError)")
        }

        var collisionAttempts = 0
        let collidedOwner = try RecordTakeOwner.claimNextTake(in: retryDir) { dirFD, name, mode in
            collisionAttempts += 1
            if collisionAttempts <= 2 {
                return EEXIST
            }
            return name.withCString { cName in
                Darwin.mkdirat(dirFD, cName, mode) == 0 ? 0 : errno
            }
        }
        defer { collidedOwner.close() }
        #expect(collisionAttempts == 3)
        #expect(collidedOwner.takeNumber == 3)
        #expect(collidedOwner.directoryURL.lastPathComponent == "Take 3")
    }

    @Test func anchoredSymlinkDanglingSymlinkAndNonRegularFileRefusal() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Safe single-component local filename validation.
        #expect(try RecordSessionPath.validateLocalFileName("camera.mov") == "camera.mov")
        #expect(try RecordSessionPath.validateLocalFileName("voice.wav") == "voice.wav")
        for unsafe in [
            "",
            "   ",
            " camera.mov",
            "camera.mov ",
            "/etc/passwd",
            "sub/camera.mov",
            "../camera.mov",
            ".",
            "..",
            ".hidden.mov",
            "sub\\camera.mov",
            "cam:era.mov",
            "cam\0.mov",
            "cam\n.mov",
            "session.json",
            "SESSION.JSON",
        ] {
            #expect(throws: RecordSessionError.self) {
                _ = try RecordSessionPath.validateLocalFileName(unsafe)
            }
        }

        // Case-insensitive local filename collision across streams is rejected.
        let origin: Int64 = 1_000_000_000
        let clock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: 5_000_000_000)
        let camCollision = try makeCompletedCamera(originNanoseconds: origin, firstSampleNanoseconds: origin, fileName: "media.mov")
        let scrCollision = try makeCompletedScreen(originNanoseconds: origin, firstSampleNanoseconds: origin, fileName: "Media.MOV")
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Collision",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(camera: camCollision, screen: scrCollision)
            )
        }

        // Real take directory + symlink, dangling symlink, and regular file impersonating directories.
        let realTakeDir = scratch.appendingPathComponent("Take 1", isDirectory: true)
        try FileManager.default.createDirectory(at: realTakeDir, withIntermediateDirectories: true)
        let liveDirSymlink = scratch.appendingPathComponent("LiveDirLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: liveDirSymlink, withDestinationURL: realTakeDir)
        let danglingDirSymlink = scratch.appendingPathComponent("DanglingDirLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: danglingDirSymlink,
            withDestinationURL: scratch.appendingPathComponent("DoesNotExist", isDirectory: true)
        )
        let regularNotDir = scratch.appendingPathComponent("NotADir", isDirectory: false)
        try Data("file".utf8).write(to: regularNotDir)

        for badDir in [liveDirSymlink, danglingDirSymlink, regularNotDir] {
            #expect(throws: RecordSessionError.self) {
                _ = try RecordSession.load(fromTakeDirectory: badDir)
            }
            #expect(throws: RecordSessionError.self) {
                _ = try RecordTakeOwner.openExisting(at: badDir)
            }
            #expect(throws: RecordSessionError.self) {
                _ = try RecordTakeOwner.claimNextTake(in: badDir)
            }
        }

        // Manifest file target refusal: live symlink, dangling symlink, directory, and non-blocking FIFO.
        let outsideValidManifest = scratch.appendingPathComponent("outside.json", isDirectory: false)
        let sampleSession = try RecordSession(
            name: "Sample",
            takeNumber: 1,
            status: .completed,
            clock: clock,
            streams: RecordStreams(microphone: try makeCompletedMicrophone(originNanoseconds: origin, firstSampleNanoseconds: origin))
        )
        try sampleSession.encode().write(to: outsideValidManifest)

        let symlinkManifestDir = scratch.appendingPathComponent("ManifestLiveLink", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkManifestDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkManifestDir.appendingPathComponent(RecordSession.manifestFileName),
            withDestinationURL: outsideValidManifest
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession.load(fromTakeDirectory: symlinkManifestDir)
        }

        let danglingManifestDir = scratch.appendingPathComponent("ManifestDanglingLink", isDirectory: true)
        try FileManager.default.createDirectory(at: danglingManifestDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: danglingManifestDir.appendingPathComponent(RecordSession.manifestFileName),
            withDestinationURL: scratch.appendingPathComponent("missing.json")
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession.load(fromTakeDirectory: danglingManifestDir)
        }

        let dirManifestDir = scratch.appendingPathComponent("ManifestIsDir", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dirManifestDir.appendingPathComponent(RecordSession.manifestFileName, isDirectory: true),
            withIntermediateDirectories: true
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession.load(fromTakeDirectory: dirManifestDir)
        }

        let fifoManifestDir = scratch.appendingPathComponent("ManifestIsFIFO", isDirectory: true)
        try FileManager.default.createDirectory(at: fifoManifestDir, withIntermediateDirectories: true)
        let manifestFIFO = fifoManifestDir.appendingPathComponent(RecordSession.manifestFileName)
        #expect(Darwin.mkfifo(manifestFIFO.path, mode_t(0o644)) == 0)
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession.load(fromTakeDirectory: fifoManifestDir)
        }

        // Anchored media observation and prepareMediaFileURL behavior for regular, missing, symlink, dangling, dir, FIFO.
        let owner = try RecordTakeOwner.openExisting(at: realTakeDir)
        defer { owner.close() }

        let outsideMedia = scratch.appendingPathComponent("secret.mov", isDirectory: false)
        try Data("secret".utf8).write(to: outsideMedia)

        let regularMedia = realTakeDir.appendingPathComponent("regular.mov", isDirectory: false)
        try Data("hello-media".utf8).write(to: regularMedia)
        let liveLinkMedia = realTakeDir.appendingPathComponent("livelink.mov", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: liveLinkMedia, withDestinationURL: outsideMedia)
        let danglingLinkMedia = realTakeDir.appendingPathComponent("dangling.mov", isDirectory: false)
        try FileManager.default.createSymbolicLink(
            at: danglingLinkMedia,
            withDestinationURL: scratch.appendingPathComponent("nowhere.mov")
        )
        let dirMedia = realTakeDir.appendingPathComponent("dir.mov", isDirectory: true)
        try FileManager.default.createDirectory(at: dirMedia, withIntermediateDirectories: true)
        let fifoMedia = realTakeDir.appendingPathComponent("pipe.wav", isDirectory: false)
        #expect(Darwin.mkfifo(fifoMedia.path, mode_t(0o644)) == 0)

        #expect(try owner.observeStreamFile("regular.mov") == .regularReadable(RecordObservedRegularFile(fileName: "regular.mov", byteCount: 11)))
        #expect(try owner.observeStreamFile("absent.mov") == .missing)
        #expect(try owner.observeStreamFile("livelink.mov") == .rejectedTarget(.symlink))
        #expect(try owner.observeStreamFile("dangling.mov") == .rejectedTarget(.symlink))
        #expect(try owner.observeStreamFile("dir.mov") == .rejectedTarget(.nonRegularFile))
        #expect(try owner.observeStreamFile("pipe.wav") == .rejectedTarget(.nonRegularFile))
        #expect(try owner.observeStreamFile("../escape.mov") == .rejectedTarget(.invalidFileName))

        let preparedURL = try owner.prepareMediaFileURL(named: "camera.mov")
        #expect(preparedURL.lastPathComponent == "camera.mov")
        for occupied in ["regular.mov", "livelink.mov", "dangling.mov", "dir.mov", "pipe.wav"] {
            #expect(throws: RecordSessionError.self) {
                _ = try owner.prepareMediaFileURL(named: occupied)
            }
        }
    }

    @Test func distinguishesSafeCheckpointReplacementFromDestructivePublicationToInvalidTargets() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("AtomicChecks", isDirectory: true)

        let origin: Int64 = 10_000_000_000
        let initialSession = try RecordSession(
            name: "Atomic",
            takeNumber: 1,
            status: .inProgress,
            clock: try RecordClock(kind: .hostMonotonic, originNanoseconds: origin),
            streams: RecordStreams(microphone: try makeInProgressMicrophone(originNanoseconds: origin, firstSampleNanoseconds: origin))
        )
        let completedSession = try RecordSession(
            id: initialSession.id,
            name: "Atomic",
            takeNumber: 1,
            status: .completed,
            clock: try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: 25_000_000_000),
            streams: RecordStreams(
                microphone: try makeCompletedMicrophone(
                    originNanoseconds: origin,
                    firstSampleNanoseconds: origin,
                    durationNanoseconds: 15_000_000_000
                )
            )
        )

        // 1. Safe lifecycle: publishInitial -> replaceCheckpoint -> clean atomic state.
        let owner = try RecordTakeOwner.claimNextTake(in: sessionDir)
        defer { owner.close() }

        // replaceCheckpoint refuses when no manifest exists yet.
        #expect(throws: RecordSessionError.self) {
            try owner.replaceCheckpoint(initialSession)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: owner.directoryURL.path).isEmpty)

        // publishInitial succeeds once; a second publishInitial refuses non-destructively.
        try owner.publishInitial(initialSession)
        #expect(try RecordSession.load(fromTakeDirectory: owner.directoryURL) == initialSession)
        #expect(throws: RecordSessionError.self) {
            try owner.publishInitial(completedSession)
        }
        #expect(try RecordSession.load(fromTakeDirectory: owner.directoryURL) == initialSession)

        // Intentional checkpoint replacement succeeds for matching session id + takeNumber.
        try owner.replaceCheckpoint(completedSession)
        #expect(try RecordSession.load(fromTakeDirectory: owner.directoryURL) == completedSession)
        #expect(try FileManager.default.contentsOfDirectory(atPath: owner.directoryURL.path) == [RecordSession.manifestFileName])

        // Refuses overwriting with a different session ID or mismatched takeNumber.
        let foreignSession = try RecordSession(
            id: UUID(),
            name: "Foreign",
            takeNumber: 1,
            status: .completed,
            clock: completedSession.clock,
            streams: completedSession.streams
        )
        #expect(throws: RecordSessionError.self) {
            try owner.replaceCheckpoint(foreignSession)
        }
        #expect(try RecordSession.load(fromTakeDirectory: owner.directoryURL) == completedSession)

        let wrongTakeNumber = try RecordSession(
            id: completedSession.id,
            name: "WrongTake",
            takeNumber: 2,
            status: .completed,
            clock: completedSession.clock,
            streams: completedSession.streams
        )
        #expect(throws: RecordSessionError.self) {
            try owner.replaceCheckpoint(wrongTakeNumber)
        }
        #expect(try RecordSession.load(fromTakeDirectory: owner.directoryURL) == completedSession)

        // 2. Both publishInitial and replaceCheckpoint refuse live symlinks, dangling symlinks, dirs, FIFOs, and corrupt files without modifying them.
        let protectedFile = scratch.appendingPathComponent("protected.json", isDirectory: false)
        let sentinel = Data("do-not-overwrite".utf8)
        try sentinel.write(to: protectedFile)

        // Live symlink target.
        let liveLinkTake = scratch.appendingPathComponent("TakeLiveLink", isDirectory: true)
        try FileManager.default.createDirectory(at: liveLinkTake, withIntermediateDirectories: true)
        let liveManifestLink = liveLinkTake.appendingPathComponent(RecordSession.manifestFileName)
        try FileManager.default.createSymbolicLink(at: liveManifestLink, withDestinationURL: protectedFile)
        let liveLinkOwner = try RecordTakeOwner.openExisting(at: liveLinkTake)
        defer { liveLinkOwner.close() }
        #expect(throws: RecordSessionError.self) { try liveLinkOwner.publishInitial(initialSession) }
        #expect(throws: RecordSessionError.self) { try liveLinkOwner.replaceCheckpoint(completedSession) }
        #expect(lstatMode(at: liveManifestLink) == S_IFLNK)
        #expect(try Data(contentsOf: protectedFile) == sentinel)

        // Dangling symlink target.
        let danglingLinkTake = scratch.appendingPathComponent("TakeDanglingLink", isDirectory: true)
        try FileManager.default.createDirectory(at: danglingLinkTake, withIntermediateDirectories: true)
        let danglingManifestLink = danglingLinkTake.appendingPathComponent(RecordSession.manifestFileName)
        try FileManager.default.createSymbolicLink(
            at: danglingManifestLink,
            withDestinationURL: scratch.appendingPathComponent("nonexistent-target.json")
        )
        let danglingOwner = try RecordTakeOwner.openExisting(at: danglingLinkTake)
        defer { danglingOwner.close() }
        #expect(throws: RecordSessionError.self) { try danglingOwner.publishInitial(initialSession) }
        #expect(throws: RecordSessionError.self) { try danglingOwner.replaceCheckpoint(completedSession) }
        #expect(lstatMode(at: danglingManifestLink) == S_IFLNK)

        // Directory target.
        let dirTargetTake = scratch.appendingPathComponent("TakeDirTarget", isDirectory: true)
        let manifestDir = dirTargetTake.appendingPathComponent(RecordSession.manifestFileName, isDirectory: true)
        try FileManager.default.createDirectory(at: manifestDir, withIntermediateDirectories: true)
        let dirOwner = try RecordTakeOwner.openExisting(at: dirTargetTake)
        defer { dirOwner.close() }
        #expect(throws: RecordSessionError.self) { try dirOwner.publishInitial(initialSession) }
        #expect(throws: RecordSessionError.self) { try dirOwner.replaceCheckpoint(completedSession) }
        #expect(lstatMode(at: manifestDir) == S_IFDIR)

        // FIFO target (must fail immediately without blocking).
        let fifoTargetTake = scratch.appendingPathComponent("TakeFIFOTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: fifoTargetTake, withIntermediateDirectories: true)
        let manifestFIFO = fifoTargetTake.appendingPathComponent(RecordSession.manifestFileName)
        #expect(Darwin.mkfifo(manifestFIFO.path, mode_t(0o644)) == 0)
        let fifoOwner = try RecordTakeOwner.openExisting(at: fifoTargetTake)
        defer { fifoOwner.close() }
        #expect(throws: RecordSessionError.self) { try fifoOwner.publishInitial(initialSession) }
        #expect(throws: RecordSessionError.self) { try fifoOwner.replaceCheckpoint(completedSession) }
        #expect(lstatMode(at: manifestFIFO) == S_IFIFO)

        // Corrupt / unrelated regular file target.
        let corruptTake = scratch.appendingPathComponent("TakeCorruptTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptTake, withIntermediateDirectories: true)
        let corruptManifest = corruptTake.appendingPathComponent(RecordSession.manifestFileName)
        let corruptBytes = Data("unrelated user data".utf8)
        try corruptBytes.write(to: corruptManifest)
        let corruptOwner = try RecordTakeOwner.openExisting(at: corruptTake)
        defer { corruptOwner.close() }
        #expect(throws: RecordSessionError.self) { try corruptOwner.publishInitial(initialSession) }
        #expect(throws: RecordSessionError.self) { try corruptOwner.replaceCheckpoint(completedSession) }
        #expect(try Data(contentsOf: corruptManifest) == corruptBytes)
    }

    @Test func distinguishesDeclaredWriterOutcomeObservedFileAndCodecPlayability() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("InspectionCheck", isDirectory: true)

        let owner = try RecordTakeOwner.claimNextTake(in: sessionDir)
        defer { owner.close() }

        let origin: Int64 = 5_000_000_000
        let clock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: 15_000_000_000)
        let session = try RecordSession(
            name: "Inspect",
            takeNumber: 1,
            status: .completed,
            clock: clock,
            streams: RecordStreams(
                camera: try makeCompletedCamera(originNanoseconds: origin, firstSampleNanoseconds: origin),
                microphone: try makeCompletedMicrophone(originNanoseconds: origin, firstSampleNanoseconds: origin),
                screen: try makeCompletedScreen(originNanoseconds: origin, firstSampleNanoseconds: origin)
            )
        )
        try owner.publishInitial(session)

        // Disk reality diverges from declared finalized outcomes:
        // - camera.mov: non-empty regular file (arbitrary bytes, not verified playable)
        // - screen.mov: missing on disk
        // - voice.wav: empty 0-byte regular file
        try Data("not-decoded-yet!!".utf8).write(to: owner.directoryURL.appendingPathComponent("camera.mov"))
        try Data().write(to: owner.directoryURL.appendingPathComponent("voice.wav"))

        // Disk-only inspection never infers playable from the manifest or from a readable regular file alone.
        let diskOnly = try RecordSession.inspect(takeDirectory: owner.directoryURL)
        #expect(diskOnly[.camera]?.stream.writerOutcome == .finalized)
        #expect(diskOnly[.camera]?.fileObservation == .regularReadable(RecordObservedRegularFile(fileName: "camera.mov", byteCount: 17)))
        #expect(diskOnly[.camera]?.hasReadableRegularFile == true)
        #expect(diskOnly[.camera]?.codecPlayability == .unverified)
        #expect(diskOnly[.camera]?.isVerifiedPlayable == false)

        #expect(diskOnly[.screen]?.stream.writerOutcome == .finalized)
        #expect(diskOnly[.screen]?.fileObservation == .missing)
        #expect(diskOnly[.screen]?.hasReadableRegularFile == false)
        #expect(diskOnly[.screen]?.codecPlayability == .unverified)
        #expect(diskOnly[.screen]?.isVerifiedPlayable == false)

        #expect(diskOnly[.microphone]?.stream.writerOutcome == .finalized)
        #expect(diskOnly[.microphone]?.fileObservation == .regularReadable(RecordObservedRegularFile(fileName: "voice.wav", byteCount: 0)))
        #expect(diskOnly[.microphone]?.codecPlayability == .unverified)
        #expect(diskOnly[.microphone]?.isVerifiedPlayable == false)

        // Independent codec verifier runs ONLY on observed non-empty regular files.
        var verifiedKinds: [RecordStreamKind] = []
        let failedCodecCheck = try owner.inspect { stream, _ in
            verifiedKinds.append(stream.kind)
            return .unplayable("missing moov atom")
        }
        #expect(verifiedKinds == [.camera])
        #expect(failedCodecCheck[.camera]?.codecPlayability == .unplayable("missing moov atom"))
        #expect(failedCodecCheck[.camera]?.isVerifiedPlayable == false)
        #expect(failedCodecCheck[.screen]?.codecPlayability == .unverified)
        if case .unplayable = failedCodecCheck[.microphone]?.codecPlayability {
            // Empty 0-byte file is explicitly unplayable when codec verification runs.
        } else {
            Issue.record("Expected 0-byte voice.wav to be unplayable when codec verifier is active.")
        }

        let passedCodecCheck = try owner.inspect { _, _ in .playable }
        #expect(passedCodecCheck[.camera]?.isVerifiedPlayable == true)
        #expect(passedCodecCheck[.screen]?.isVerifiedPlayable == false)
        #expect(passedCodecCheck[.microphone]?.isVerifiedPlayable == false)
    }

    @Test func validatesTakeStreamAndRecoveryStatesAndPersistsPartialRecovery() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("RecoveryChecks", isDirectory: true)

        let origin: Int64 = 50_000_000_000
        let end: Int64 = 80_000_000_000
        let finishedClock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: end)
        let unfinishedClock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: nil)

        // End-to-end crash and partial recovery without fabricating missing files.
        let takeOwner = try RecordTakeOwner.claimNextTake(in: sessionDir)
        let takeDir = takeOwner.directoryURL
        let inProgressCamera = RecordStream(
            kind: .camera,
            status: .recording,
            writerOutcome: .unfinalized,
            fileName: "camera.mov",
            container: .mov,
            isFragmented: true,
            timing: try RecordStreamTiming(firstSampleNanoseconds: origin + 10_000_000, relativeTo: origin),
            video: RecordVideoMetadata(width: 1920, height: 1080, nominalFrameRate: 30, codec: .hevc),
            audio: RecordAudioMetadata(content: .microphone, codec: .aac, sampleRate: 48_000, channels: 1, duplicateOf: .microphone)
        )
        let pendingMic = RecordStream(
            kind: .microphone,
            status: .pending,
            writerOutcome: .absent,
            fileName: nil,
            container: .wav,
            timing: .missingFirstSample(),
            audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1)
        )
        let crashedTake = try RecordSession(
            name: "Crashed Talk",
            takeNumber: 1,
            status: .inProgress,
            clock: unfinishedClock,
            streams: RecordStreams(camera: inProgressCamera, microphone: pendingMic)
        )
        try takeOwner.publishInitial(crashedTake)
        try Data("fragmented-moof-mdat".utf8).write(to: takeDir.appendingPathComponent("camera.mov"))
        takeOwner.close() // Simulates previous owner terminating before finalization.

        let recoveryOwner = try RecordTakeOwner.openExisting(at: takeDir)
        defer { recoveryOwner.close() }
        let beforeRecovery = try recoveryOwner.inspect()
        #expect(beforeRecovery.session.status == .inProgress)
        #expect(beforeRecovery[.camera]?.hasReadableRegularFile == true)
        #expect(beforeRecovery[.camera]?.codecPlayability == .unverified)
        #expect(beforeRecovery[.microphone]?.fileObservation == .noDeclaredFile)

        let recoveredCamera = RecordStream(
            kind: .camera,
            status: .partiallyRecovered,
            writerOutcome: .unfinalized,
            fileName: "camera.mov",
            container: .mov,
            isFragmented: true,
            timing: try RecordStreamTiming(
                firstSampleNanoseconds: origin + 10_000_000,
                lastSampleNanoseconds: origin + 10_010_000_000,
                relativeTo: origin,
                durationNanoseconds: 10_000_000_000
            ),
            video: RecordVideoMetadata(width: 1920, height: 1080, nominalFrameRate: 30, codec: .hevc),
            audio: RecordAudioMetadata(content: .microphone, codec: .aac, sampleRate: 48_000, channels: 1, duplicateOf: .microphone)
        )
        let missingMic = RecordStream(
            kind: .microphone,
            status: .missingFirstSample,
            writerOutcome: .absent,
            fileName: nil,
            container: .wav,
            timing: .missingFirstSample(),
            audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: 48_000, channels: 1)
        )
        let recoveredSession = try RecordSession(
            id: crashedTake.id,
            name: crashedTake.name,
            takeNumber: crashedTake.takeNumber,
            status: .partiallyRecovered,
            clock: unfinishedClock,
            streams: RecordStreams(camera: recoveredCamera, microphone: missingMic),
            interruption: RecordInterruption(reason: .processTerminated, detail: "Recovered after abrupt exit.")
        )
        try recoveryOwner.replaceCheckpoint(recoveredSession)
        #expect(try RecordSession.load(fromTakeDirectory: takeDir) == recoveredSession)

        // Valid interrupted take with mid-take device disconnect + missingFirstSample stream.
        let lostCamera = RecordStream(
            kind: .camera,
            status: .interrupted,
            writerOutcome: .finalized,
            fileName: "camera.mov",
            container: .mov,
            isFragmented: true,
            timing: try RecordStreamTiming(firstSampleNanoseconds: origin + 10_000_000, relativeTo: origin),
            video: RecordVideoMetadata(width: 1920, height: 1080, nominalFrameRate: 30, codec: .hevc),
            interruption: try RecordInterruption(
                reason: .deviceDisconnected,
                at: origin + 15_000_000_000,
                relativeTo: origin,
                detail: "USB camera unplugged."
            )
        )
        let missingScreen = RecordStream(
            kind: .screen,
            status: .missingFirstSample,
            writerOutcome: .absent,
            fileName: nil,
            container: .mov,
            isFragmented: true,
            timing: .missingFirstSample(isVariableFrameRate: true)
        )
        let interruptedTake = try RecordSession(
            name: "Interrupted",
            takeNumber: 2,
            status: .interrupted,
            clock: finishedClock,
            streams: RecordStreams(camera: lostCamera, screen: missingScreen)
        )
        #expect(try RecordSession.decode(from: interruptedTake.encode()) == interruptedTake)

        // Inconsistent take and stream states MUST be rejected:
        let completedMic = try makeCompletedMicrophone(originNanoseconds: origin, firstSampleNanoseconds: origin)
        let failedMic = RecordStream(
            kind: .microphone,
            status: .failed,
            writerOutcome: .absent,
            fileName: nil,
            timing: .missingFirstSample(),
            interruption: RecordInterruption(reason: .writerFailed, detail: "Failed to initialize.")
        )

        // 1. Completed take missing clock.endNanoseconds.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .completed, clock: unfinishedClock, streams: RecordStreams(microphone: completedMic))
        }
        // 2. Completed take containing interrupted stream.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .completed, clock: finishedClock, streams: RecordStreams(camera: lostCamera))
        }
        // 3. In-progress take carrying clock.endNanoseconds.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .inProgress, clock: finishedClock, streams: RecordStreams(microphone: pendingMic))
        }
        // 4. In-progress take with zero active (pending/recording) streams.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .inProgress, clock: unfinishedClock, streams: RecordStreams(microphone: failedMic))
        }
        // 5. Interrupted take missing clock.endNanoseconds or containing an active recording stream.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .interrupted, clock: unfinishedClock, streams: RecordStreams(camera: lostCamera))
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .interrupted,
                clock: finishedClock,
                streams: RecordStreams(camera: inProgressCamera),
                interruption: RecordInterruption(reason: .userCancelled)
            )
        }
        // 6. Partially recovered take without take-level interruption, with zero retained files, or with all streams completed.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .partiallyRecovered,
                clock: unfinishedClock,
                streams: RecordStreams(camera: recoveredCamera, microphone: missingMic),
                interruption: nil
            )
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .partiallyRecovered,
                clock: unfinishedClock,
                streams: RecordStreams(microphone: failedMic),
                interruption: RecordInterruption(reason: .processTerminated)
            )
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .partiallyRecovered,
                clock: finishedClock,
                streams: RecordStreams(microphone: completedMic),
                interruption: RecordInterruption(reason: .processTerminated)
            )
        }
        // 7. Partially recovered stream with absent file (must use failed or missingFirstSample instead).
        let absentRecoveredMic = RecordStream(
            kind: .microphone,
            status: .partiallyRecovered,
            writerOutcome: .absent,
            fileName: nil,
            timing: .missingFirstSample()
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .partiallyRecovered,
                clock: unfinishedClock,
                streams: RecordStreams(camera: recoveredCamera, microphone: absentRecoveredMic),
                interruption: RecordInterruption(reason: .processTerminated)
            )
        }
        // 8. Partially recovered stream inside an interrupted take.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .interrupted,
                clock: finishedClock,
                streams: RecordStreams(camera: recoveredCamera),
                interruption: RecordInterruption(reason: .processTerminated)
            )
        }
        // 9. Failed take containing a completed or finalized stream.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "Bad",
                takeNumber: 1,
                status: .failed,
                clock: finishedClock,
                streams: RecordStreams(camera: lostCamera)
            )
        }
        // 10. Fabricating a finalized file on missingFirstSample or a fileName on absent writerOutcome.
        let fabricatedMissing = RecordStream(
            kind: .screen,
            status: .missingFirstSample,
            writerOutcome: .finalized,
            fileName: "screen.mov",
            container: .mov,
            timing: .missingFirstSample(isVariableFrameRate: true),
            video: RecordVideoMetadata(width: 1920, height: 1080)
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .interrupted, clock: finishedClock, streams: RecordStreams(screen: fabricatedMissing))
        }
        let fabricatedPathOnAbsent = RecordStream(
            kind: .microphone,
            status: .failed,
            writerOutcome: .absent,
            fileName: "voice.wav",
            timing: .missingFirstSample(),
            interruption: RecordInterruption(reason: .writerFailed)
        )
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(name: "Bad", takeNumber: 1, status: .failed, clock: unfinishedClock, streams: RecordStreams(microphone: fabricatedPathOnAbsent))
        }
    }

    @Test func singlePassBoundedDecodeUnsupportedVersionsAndMalformedManifests() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Older unsupported version (0).
        let legacyError = try #require(throws: RecordSessionError.self) {
            _ = try RecordSession.decode(from: Data(#"{"version": 0}"#.utf8))
        }
        #expect(legacyError == .unsupportedVersion(found: 0, supported: RecordSession.supportedVersions))

        // Newer unsupported version (currentVersion + 1) with unfamiliar schema yields unsupportedVersion in a single pass.
        let futureVersion = RecordSession.currentVersion + 1
        let futureError = try #require(throws: RecordSessionError.self) {
            _ = try RecordSession.decode(from: Data(#"{"version": \#(futureVersion), "futureSchema": {"enabled": true}}"#.utf8))
        }
        #expect(futureError == .unsupportedVersion(found: futureVersion, supported: RecordSession.supportedVersions))

        // Empty and corrupt manifests yield malformedManifest.
        for badPayload in [Data(), Data("{not json".utf8), Data(#"{"id":"not-a-uuid"}"#.utf8)] {
            let error = try #require(throws: RecordSessionError.self) {
                _ = try RecordSession.decode(from: badPayload)
            }
            guard case .malformedManifest = error else {
                Issue.record("Expected malformedManifest, got \(error)")
                return
            }
        }

        // Enforced byte size bound on both in-memory decode and anchored disk load.
        let oversizedInMemory = Data(repeating: 0x20, count: RecordSession.maxManifestBytes + 1)
        let memoryLimitError = try #require(throws: RecordSessionError.self) {
            _ = try RecordSession.decode(from: oversizedInMemory)
        }
        #expect(memoryLimitError == .payloadTooLarge(
            byteCount: RecordSession.maxManifestBytes + 1,
            limit: RecordSession.maxManifestBytes
        ))

        let takeDir = scratch.appendingPathComponent("OversizedTake", isDirectory: true)
        try FileManager.default.createDirectory(at: takeDir, withIntermediateDirectories: true)
        let customLimit = 256
        try Data(repeating: 0x20, count: customLimit + 1)
            .write(to: takeDir.appendingPathComponent(RecordSession.manifestFileName))
        let diskLimitError = try #require(throws: RecordSessionError.self) {
            _ = try RecordSession.load(fromTakeDirectory: takeDir, maxBytes: customLimit)
        }
        #expect(diskLimitError == .payloadTooLarge(byteCount: customLimit + 1, limit: customLimit))
    }

    @Test func layoutAttachmentsAndCuesRoundTripAndValidate() throws {
        let origin: Int64 = 50_000_000_000
        let end: Int64 = 60_000_000_000
        let clock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: end)
        let mic = try makeCompletedMicrophone(
            originNanoseconds: origin,
            firstSampleNanoseconds: origin + 1_000_000,
            lastSampleNanoseconds: end - 1_000_000,
            durationNanoseconds: end - origin
        )

        let attachments = [
            RecordSessionAttachment(
                role: .background,
                index: 0,
                originalPath: "/Users/test/Movies/beach.mp4",
                copiedFileName: "attachments/beach.mp4",
                copyError: nil
            ),
            RecordSessionAttachment(
                role: .content,
                index: 0,
                originalPath: "/Users/test/Slides/deck.mp4",
                copiedFileName: "attachments/deck.mp4",
                copyError: nil
            ),
            RecordSessionAttachment(
                role: .content,
                index: 1,
                originalPath: "/Users/test/Missing/demo.mov",
                copiedFileName: nil,
                copyError: "Attachment file not found"
            ),
        ]
        let cues = [
            RecordCue(kind: .mark, clockNanoseconds: origin),
            RecordCue(kind: .layout(number: 3), clockNanoseconds: origin + 2_000_000_000),
            RecordCue(kind: .focusNext, clockNanoseconds: origin + 2_000_000_000),
            RecordCue(kind: .contentStart(index: 0), clockNanoseconds: origin + 5_000_000_000),
            RecordCue(kind: .redoFromHere, clockNanoseconds: end),
        ]

        let session = try RecordSession(
            name: "V2 Manifest",
            takeNumber: 1,
            createdAt: Date(timeIntervalSince1970: 1_796_398_200),
            status: .completed,
            clock: clock,
            streams: RecordStreams(microphone: mic),
            layoutID: "presenter",
            attachments: attachments,
            cues: cues
        )
        #expect(session.version == RecordSession.currentVersion)
        #expect(RecordSession.currentVersion == 2)

        let encoded = try session.encode()
        let decoded = try RecordSession.decode(from: encoded)
        #expect(decoded == session)
        #expect(decoded.layoutID == "presenter")
        #expect(decoded.attachments == attachments)
        #expect(decoded.cues == cues)

        // Reject unsorted cues.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "UnsortedCues",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                cues: [
                    RecordCue(kind: .mark, clockNanoseconds: origin + 3_000_000_000),
                    RecordCue(kind: .focusNext, clockNanoseconds: origin + 1_000_000_000),
                ]
            )
        }
        // Reject cue before clock origin.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "EarlyCue",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                cues: [RecordCue(kind: .mark, clockNanoseconds: origin - 1)]
            )
        }
        // Reject cue after clock end.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "LateCue",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                cues: [RecordCue(kind: .mark, clockNanoseconds: end + 1)]
            )
        }
        // Reject invalid layout cue number and contentStart index.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "BadLayoutCue",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                cues: [RecordCue(kind: .layout(number: 0), clockNanoseconds: origin)]
            )
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "BadContentCue",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                cues: [RecordCue(kind: .contentStart(index: -1), clockNanoseconds: origin)]
            )
        }
        // Reject unsafe or duplicate copiedFileName on attachments.
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "BadAttachmentPath",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                attachments: [
                    RecordSessionAttachment(
                        role: .background,
                        index: 0,
                        originalPath: "/tmp/a.mp4",
                        copiedFileName: "../escape.mp4"
                    ),
                ]
            )
        }
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "DupAttachmentPath",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(microphone: mic),
                attachments: [
                    RecordSessionAttachment(role: .content, index: 0, originalPath: "/tmp/a.mp4", copiedFileName: "attachments/same.mp4"),
                    RecordSessionAttachment(role: .content, index: 1, originalPath: "/tmp/b.mp4", copiedFileName: "attachments/SAME.mp4"),
                ]
            )
        }
    }

    @Test func decodesOlderVersion1ManifestWithoutNewFields() throws {
        let v1JSON = """
        {
          "version": 1,
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "Legacy Take",
          "takeNumber": 2,
          "createdAt": "2026-12-04T15:30:00Z",
          "status": "completed",
          "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 4000000000
          },
          "streams": {
            "microphone": {
              "kind": "microphone",
              "status": "completed",
              "writerOutcome": "finalized",
              "fileName": "voice.wav",
              "container": "wav",
              "isFragmented": false,
              "timing": {
                "firstSampleNanoseconds": 1005000000,
                "lastSampleNanoseconds": 3995000000,
                "startOffsetNanoseconds": 5000000,
                "durationNanoseconds": 2990000000,
                "isVariableFrameRate": false
              },
              "audio": {
                "content": "microphone",
                "codec": "pcm",
                "sampleRate": 48000,
                "channels": 1
              }
            }
          }
        }
        """

        let decoded = try RecordSession.decode(from: Data(v1JSON.utf8))
        #expect(decoded.version == 1)
        #expect(decoded.name == "Legacy Take")
        #expect(decoded.takeNumber == 2)
        #expect(decoded.layoutID == nil)
        #expect(decoded.attachments.isEmpty)
        #expect(decoded.cues.isEmpty)
        #expect(decoded.streams.microphone?.fileName == "voice.wav")
    }

    @Test func asyncSerialGateCancelsQueuedWaiterPromptlyWithoutDeadlockingNextWaiter() async throws {
        let gate = RecordAsyncSerialGate()
        let (holderEntered, holderEnteredCont) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (releaseHolder, releaseHolderCont) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

        let holder = Task {
            await gate.withLock {
                holderEnteredCont.yield(())
                holderEnteredCont.finish()
                var iter = releaseHolder.makeAsyncIterator()
                _ = await iter.next()
            }
        }
        var enteredIter = holderEntered.makeAsyncIterator()
        _ = await enteredIter.next()

        let cancelledWaiter = Task {
            try await gate.withLockCancellable {
                Issue.record("Cancelled waiter must not enter critical section.")
                return 1
            }
        }
        // Yield briefly so cancelledWaiter parks in the queue behind holder.
        try await Task.sleep(for: .milliseconds(20))

        let secondWaiter = Task {
            try await gate.withLockCancellable {
                return 42
            }
        }
        try await Task.sleep(for: .milliseconds(20))

        let clock = ContinuousClock()
        let cancelStart = clock.now
        cancelledWaiter.cancel()
        do {
            _ = try await cancelledWaiter.value
            Issue.record("Expected cancelled queued waiter to throw CancellationError.")
        } catch is CancellationError {
            // Expected.
        }
        #expect(cancelStart.duration(to: clock.now) < .seconds(1))

        // Release holder: secondWaiter must acquire cleanly without deadlock.
        releaseHolderCont.yield(())
        releaseHolderCont.finish()
        await holder.value
        let secondResult = try await secondWaiter.value
        #expect(secondResult == 42)
    }

    @Test func exFATPublishExclusivelyFallbackAndPostRenameFileIdentity() throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("ExFATFallback", isDirectory: true)
        let owner = try RecordTakeOwner.claimNextTake(in: sessionDir)
        defer { owner.close() }

        let origin: Int64 = 10_000_000_000
        let initialClock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin)
        let pendingCam = RecordStream(
            kind: .camera,
            status: .pending,
            writerOutcome: .absent,
            container: .mov,
            isFragmented: true,
            timing: .missingFirstSample(),
            video: RecordVideoMetadata(width: 1920, height: 1080, nominalFrameRate: 30, codec: .hevc)
        )
        let initialSession = try RecordSession(
            name: "ExFAT Take",
            takeNumber: 1,
            status: .inProgress,
            clock: initialClock,
            streams: RecordStreams(camera: pendingCam)
        )

        // Inject ENOTSUP for both RENAME_EXCL and linkat -> forces O_CREAT | O_EXCL fallback.
        try owner.publishInitial(
            initialSession,
            renameExclusive: { _, _, _ in ENOTSUP },
            linkEntry: { _, _, _ in ENOTSUP }
        )

        let loadedInitial = try RecordSession.load(fromTakeDirectory: owner.directoryURL)
        #expect(loadedInitial == initialSession)

        // Subsequent replaceCheckpoint MUST succeed even though O_CREAT | O_EXCL created a new inode
        // distinct from the staged temp file (verifies post-publish FileIdentity re-stat!).
        let finishedClock = try RecordClock(
            kind: .hostMonotonic,
            originNanoseconds: origin,
            endNanoseconds: origin + 2_000_000_000
        )
        let completedCam = try makeCompletedCamera(
            originNanoseconds: origin,
            firstSampleNanoseconds: origin + 50_000_000,
            lastSampleNanoseconds: origin + 1_900_000_000,
            durationNanoseconds: 1_900_000_000
        )
        let finalSession = try RecordSession(
            id: initialSession.id,
            name: initialSession.name,
            takeNumber: 1,
            status: .completed,
            clock: finishedClock,
            streams: RecordStreams(camera: completedCam)
        )
        try owner.replaceCheckpoint(finalSession)
        let loadedFinal = try RecordSession.load(fromTakeDirectory: owner.directoryURL)
        #expect(loadedFinal == finalSession)

        // Direct publishExclusively with ENOTSUP/ENOTSUP must reject EEXIST as .invalidTarget.
        let takePath = owner.directoryURL.path
        let dirFD = try RecordTakeStorage.openAnchoredDirectory(atPath: takePath)
        defer { _ = Darwin.close(dirFD) }
        let payload = try finalSession.encode()
        let staged = try RecordTakeStorage.stageTemporaryManifest(
            data: payload,
            in: dirFD,
            directoryPath: takePath
        )
        defer { _ = RecordTakeStorage.unlinkEntry(named: staged.tempName, in: dirFD) }

        do {
            try RecordTakeStorage.publishExclusively(
                tempName: staged.tempName,
                to: RecordSession.manifestFileName,
                data: payload,
                in: dirFD,
                directoryPath: takePath,
                targetPath: RecordTakeStorage.join(takePath, RecordSession.manifestFileName),
                renameExclusive: { _, _, _ in ENOTSUP },
                linkEntry: { _, _, _ in EPERM }
            )
            Issue.record("Expected EEXIST on O_CREAT | O_EXCL fallback to throw invalidTarget.")
        } catch let error as RecordSessionError {
            if case .invalidTarget = error {
                // Expected.
            } else {
                Issue.record("Expected RecordSessionError.invalidTarget, got \(error).")
            }
        }
    }

    @Test func additiveNCLCDriftDroppedFramesEmbeddedAudioInterruptionAndPointerLogRoundTrip() throws {
        let origin: Int64 = 100_000_000_000
        let end: Int64 = 105_000_000_000
        let clock = try RecordClock(kind: .hostMonotonic, originNanoseconds: origin, endNanoseconds: end)

        let embeddedAudioFault = try RecordInterruption(
            reason: .deviceDisconnected,
            at: origin + 2_000_000_000,
            relativeTo: origin,
            detail: "USB mic unplugged mid-take"
        )
        let cameraStream = RecordStream(
            kind: .camera,
            status: .completed,
            writerOutcome: .finalized,
            fileName: "camera.mov",
            container: .mov,
            isFragmented: true,
            timing: try RecordStreamTiming(
                firstSampleNanoseconds: origin + 10_000_000,
                lastSampleNanoseconds: end - 10_000_000,
                relativeTo: origin,
                durationNanoseconds: end - origin,
                isVariableFrameRate: false,
                clockDriftPPM: -42.5,
                clockRateRatio: 0.9999575,
                droppedVideoFrameCount: 3
            ),
            video: RecordVideoMetadata(
                width: 1920,
                height: 1080,
                nominalFrameRate: 30,
                codec: .hevc,
                colorSpace: .deviceNative,
                rotationDegrees: 0,
                colorPrimaries: "ITU_R_709_2",
                transferFunction: "ITU_R_709_2",
                yCbCrMatrix: "ITU_R_709_2",
                bitDepth: 10
            ),
            audio: RecordAudioMetadata(
                content: .microphone,
                codec: .aac,
                sampleRate: 48_000,
                channels: 1
            ),
            embeddedAudioInterruption: embeddedAudioFault
        )

        // Take with embeddedAudioInterruption must be .interrupted (not .completed).
        #expect(throws: RecordSessionError.self) {
            _ = try RecordSession(
                name: "BadCompletedWithEmbeddedFault",
                takeNumber: 1,
                status: .completed,
                clock: clock,
                streams: RecordStreams(camera: cameraStream)
            )
        }

        let session = try RecordSession(
            name: "V2 Additive Fields",
            takeNumber: 1,
            createdAt: Date(timeIntervalSince1970: 1_796_398_200),
            status: .interrupted,
            clock: clock,
            streams: RecordStreams(camera: cameraStream),
            pointerLogFileName: "pointer.jsonl"
        )
        let encoded = try session.encode()
        let decoded = try RecordSession.decode(from: encoded)
        #expect(decoded == session)
        #expect(decoded.pointerLogFileName == "pointer.jsonl")
        #expect(decoded.streams.camera?.video?.colorPrimaries == "ITU_R_709_2")
        #expect(decoded.streams.camera?.video?.transferFunction == "ITU_R_709_2")
        #expect(decoded.streams.camera?.video?.yCbCrMatrix == "ITU_R_709_2")
        #expect(decoded.streams.camera?.video?.bitDepth == 10)
        #expect(decoded.streams.camera?.timing.clockDriftPPM == -42.5)
        #expect(decoded.streams.camera?.timing.clockRateRatio == 0.9999575)
        #expect(decoded.streams.camera?.timing.droppedVideoFrameCount == 3)
        #expect(decoded.streams.camera?.embeddedAudioInterruption == embeddedAudioFault)

        // Reject path traversal and colliding filenames in pointerLogFileName.
        for badPointerName in ["../escape.jsonl", "sub/pointer.jsonl", ".hidden.jsonl", "session.json", "camera.mov"] {
            #expect(throws: RecordSessionError.self) {
                _ = try RecordSession(
                    name: "BadPointerLog",
                    takeNumber: 1,
                    status: .interrupted,
                    clock: clock,
                    streams: RecordStreams(camera: cameraStream),
                    pointerLogFileName: badPointerName
                )
            }
        }
    }
}
