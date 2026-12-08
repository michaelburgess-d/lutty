import CoreMedia
import CoreVideo
import Foundation
import os
import Testing
@testable import LuttyCore
@testable import LuttyRecord
@testable import LuttyComposite

private func makePointerTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private final class StubPointerSampler: RecordPointerSampler, @unchecked Sendable {
    private let counter = OSAllocatedUnfairLock(initialState: 0)

    func samplePointer(at clockNanoseconds: Int64) -> RecordPointerSample? {
        let index = counter.withLock { current -> Int in
            current += 1
            return current
        }
        return RecordPointerSample(
            clockNanoseconds: clockNanoseconds,
            x: Double(index) * 12.5,
            y: Double(index) * 7.25,
            displayID: 1
        )
    }
}

private final class PointerTestAuthorizer: RecordCapturePermissionAuthorizer, @unchecked Sendable {
    func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus { .authorized }
    func requestAccess(for stream: RecordStreamKind) async -> Bool { true }
}

private final class PointerTestClock: RecordCaptureHostClock, @unchecked Sendable {
    private let baseNS: Int64
    private let stepCounter = OSAllocatedUnfairLock(initialState: Int64(0))

    init(baseNS: Int64 = 1_000_000_000) {
        self.baseNS = baseNS
    }

    func now() -> CMTime {
        let step = stepCounter.withLock { current -> Int64 in
            let v = current
            current += 10_000_000 // +10 ms per read
            return v
        }
        return CMTime(value: baseNS + step, timescale: 1_000_000_000)
    }
}

private final class PointerStubBackend: RecordCaptureStreamBackend, @unchecked Sendable {
    let streamKind: RecordStreamKind
    let resolvedDeviceMetadata: RecordDeviceMetadata? = RecordDeviceMetadata(deviceID: "stub:screen", displayName: "Stub Screen", screenTargetKind: .display)
    let resolvedRotationDegrees: Int? = nil
    let resolvedPixelSize: RecordScreenPixelSize? = RecordScreenPixelSize(width: 64, height: 36)

    private let handlerLock = OSAllocatedUnfairLock<(@Sendable (RecordCaptureStreamEvent) -> Void)?>(initialState: nil)

    init(streamKind: RecordStreamKind) {
        self.streamKind = streamKind
    }

    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
        handlerLock.withLock { $0 = onEvent }
    }

    func start() async throws {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_32BGRA, nil, &pb)
        if let buffer = pb, let handler = handlerLock.withLock({ $0 }) {
            handler(.videoFrame(pixelBuffer: buffer, presentationTime: CMTime(value: 1_010_000_000, timescale: 1_000_000_000)))
        }
    }

    func stop() async {
        handlerLock.withLock { $0 = nil }
    }
}

private struct PointerStubScreenFactory: RecordScreenCaptureBackendFactory {
    func makeScreenBackend(
        options: RecordScreenCaptureOptions,
        config: RecordCaptureVideoConfig
    ) throws -> any RecordCaptureStreamBackend {
        PointerStubBackend(streamKind: .screen)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordPointerLogTests {
    @Test func writerAndReaderRoundTripAndEnforceBoundedFileSize() throws {
        let dir = try makePointerTempDir("LuttyPointerLog")
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = RecordPointerSamplingConfiguration(
            intervalNanoseconds: 33_333_333,
            fileName: "pointer.ndjson",
            flushIntervalSamples: 2,
            maxFileBytes: 400
        )
        let writer = try RecordPointerLogWriter(inTakeDirectory: dir, configuration: config)
        var appended: [RecordPointerSample] = []

        for i in 0..<20 {
            let sample = RecordPointerSample(
                clockNanoseconds: 1_000_000_000 + Int64(i) * 33_333_333,
                x: Double(i * 10),
                y: Double(i * 5),
                displayID: 42
            )
            if try writer.append(sample) {
                appended.append(sample)
            } else {
                break
            }
        }
        try writer.flush()
        writer.close()

        #expect(writer.didReachSizeLimit == true)
        #expect(writer.writtenByteCount <= 400)
        #expect(!appended.isEmpty)
        #expect(writer.writtenSampleCount == appended.count)

        let readResult = try RecordPointerLogReader.read(from: writer.url)
        #expect(readResult.skippedTruncatedLines == 0)
        #expect(readResult.samples == appended)
    }

    @Test func readerGracefullySkipsTruncatedTrailingLineAfterCrash() throws {
        let dir = try makePointerTempDir("LuttyPointerCrash")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("pointer.ndjson")
        let s1 = RecordPointerSample(clockNanoseconds: 100, x: 10.5, y: 20.5, displayID: 1)
        let s2 = RecordPointerSample(clockNanoseconds: 200, x: 30.5, y: 40.5, displayID: 1)

        let encoder = JSONEncoder()
        var raw = try encoder.encode(s1)
        raw.append(0x0A)
        raw.append(try encoder.encode(s2))
        raw.append(0x0A)
        // Simulate abrupt SIGKILL mid-write of a third sample without newline
        raw.append(Data("{\"clockNanoseconds\":300,\"x\":55.".utf8))
        try raw.write(to: fileURL)

        let result = try RecordPointerLogReader.read(from: fileURL)
        #expect(result.samples == [s1, s2])
        #expect(result.skippedTruncatedLines == 1)

        // A corrupted non-trailing line must still fail validation rather than silently dropping middle data
        let corruptURL = dir.appendingPathComponent("corrupt.ndjson")
        var corrupt = Data("{bad json\n".utf8)
        corrupt.append(try encoder.encode(s1))
        corrupt.append(0x0A)
        try corrupt.write(to: corruptURL)
        #expect(throws: RecordPointerLogError.self) {
            _ = try RecordPointerLogReader.read(from: corruptURL)
        }
    }

    @Test func recordPlanExposesShowsCursorAndPointerLogSettings() throws {
        let dir = try makePointerTempDir("LuttyPlanCursor")
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = RecordPlanSettings(
            screen: .display(id: 1),
            showsCursor: false,
            recordPointerLog: true,
            sessionsFolder: dir,
            name: "CursorTest"
        )
        let plan = try RecordPlanner.plan(settings)
        let liveConfig = try plan.liveCaptureConfiguration()
        #expect(liveConfig.screenOptions?.showsCursor == false)
        #expect(liveConfig.pointerLogConfiguration?.fileName == "pointer.ndjson")

        // Default showsCursor is true and pointerLog off
        settings.showsCursor = true
        settings.recordPointerLog = false
        let defaultPlan = try RecordPlanner.plan(settings)
        let defaultLive = try defaultPlan.liveCaptureConfiguration()
        #expect(defaultLive.screenOptions?.showsCursor == true)
        #expect(defaultLive.pointerLogConfiguration == nil)
    }

    @Test func coordinatorSamplesPointerLogPersistsManifestAndHandsOffToComposite() async throws {
        let dir = try makePointerTempDir("LuttyCoordinatorPointer")
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = PointerTestClock()
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: PointerTestAuthorizer(),
            screenBackendFactory: PointerStubScreenFactory(),
            hostClock: clock,
            pointerSampler: StubPointerSampler()
        )

        let screenConfig = RecordCaptureVideoConfig(width: 64, height: 36, codec: .h264, nominalFrameRate: 30, colorSpace: .sRGB, isVariableFrameRate: true)
        let screenOptions = RecordScreenCaptureOptions(target: .display(displayID: 1), showsCursor: false)
        let pointerConfig = RecordPointerSamplingConfiguration(
            intervalNanoseconds: 5_000_000, // 5 ms for fast deterministic test sampling
            fileName: "pointer.ndjson",
            flushIntervalSamples: 2
        )

        let config = RecordLiveCaptureConfiguration(
            sessionDirectory: dir,
            name: "PointerTake",
            clockKind: .syntheticMonotonic,
            screen: screenConfig,
            screenOptions: screenOptions,
            layoutID: "presenter",
            pointerLogConfiguration: pointerConfig
        )

        try await coordinator.start(configuration: config)
        let takeDir = try #require(await coordinator.activeTakeDirectory())
        try await Task.sleep(for: .milliseconds(40))
        let session = try await coordinator.stop()

        #expect(session.pointerLogFileName == "pointer.ndjson")
        let pointerURL = takeDir.appendingPathComponent("pointer.ndjson")
        #expect(FileManager.default.fileExists(atPath: pointerURL.path))

        let samples = try RecordPointerLogReader.readSamples(from: pointerURL)
        #expect(!samples.isEmpty)
        #expect(samples.allSatisfy { $0.clockNanoseconds >= session.clock.originNanoseconds && $0.displayID == 1 })

        // Verify handover into CompositeProject attaches pointerLogPath to screen source
        let project = try CompositeProject(session: session, takeDirectory: takeDir)
        let screenSource = try #require(project.source(forID: "screen"))
        #expect(screenSource.pointerLogPath == pointerURL.standardizedFileURL.path)
    }
}
