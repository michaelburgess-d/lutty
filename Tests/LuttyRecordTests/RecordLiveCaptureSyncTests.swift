import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyRecord

// MARK: - Shared Synthetic Test Doubles & Helpers

private enum LiveSyncTestSupport {
    static let frameWidth = 64
    static let frameHeight = 36

    final class StubAuthorizer: RecordCapturePermissionAuthorizer, @unchecked Sendable {
        private let lock = NSLock()
        private var statuses: [RecordStreamKind: RecordCaptureAuthorizationStatus]
        private var requestResults: [RecordStreamKind: (granted: Bool, newStatus: RecordCaptureAuthorizationStatus)]
        private var _statusChecks: [RecordStreamKind] = []
        private var _requestCalls: [RecordStreamKind] = []

        init(
            camera: RecordCaptureAuthorizationStatus = .authorized,
            microphone: RecordCaptureAuthorizationStatus = .authorized,
            screen: RecordCaptureAuthorizationStatus = .authorized,
            requestResults: [RecordStreamKind: (granted: Bool, newStatus: RecordCaptureAuthorizationStatus)] = [:]
        ) {
            self.statuses = [.camera: camera, .microphone: microphone, .screen: screen]
            self.requestResults = requestResults
        }

        var statusChecks: [RecordStreamKind] {
            lock.withLock { _statusChecks }
        }

        var requestCalls: [RecordStreamKind] {
            lock.withLock { _requestCalls }
        }

        func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
            lock.withLock {
                _statusChecks.append(stream)
                return statuses[stream] ?? .denied
            }
        }

        func requestAccess(for stream: RecordStreamKind) async -> Bool {
            lock.withLock {
                _requestCalls.append(stream)
                let outcome = requestResults[stream] ?? (granted: false, newStatus: .denied)
                statuses[stream] = outcome.newStatus
                return outcome.granted
            }
        }
    }

    final class StubHostClock: RecordCaptureHostClock, @unchecked Sendable {
        private let lock = NSLock()
        private var currentTime: CMTime

        init(_ initial: CMTime) {
            self.currentTime = initial
        }

        func set(_ time: CMTime) {
            lock.withLock { currentTime = time }
        }

        func now() -> CMTime {
            lock.withLock { currentTime }
        }
    }

    final class SyntheticStreamBackend: RecordCaptureStreamBackend, @unchecked Sendable {
        let streamKind: RecordStreamKind
        let resolvedDeviceMetadata: RecordDeviceMetadata?
        let resolvedRotationDegrees: Int?
        let resolvedPixelSize: RecordScreenPixelSize?

        private let lock = NSLock()
        private var handler: (@Sendable (RecordCaptureStreamEvent) -> Void)?
        private var _prepareCount = 0
        private var _startCount = 0
        private var _stopCount = 0
        private let prepareBehavior: (@Sendable () async throws -> Void)?
        private let startBehavior: (@Sendable () async throws -> Void)?
        private let stopBehavior: (@Sendable () async -> Void)?

        init(
            streamKind: RecordStreamKind,
            metadata: RecordDeviceMetadata? = nil,
            rotationDegrees: Int? = nil,
            pixelSize: RecordScreenPixelSize? = nil,
            prepareBehavior: (@Sendable () async throws -> Void)? = nil,
            startBehavior: (@Sendable () async throws -> Void)? = nil,
            stopBehavior: (@Sendable () async -> Void)? = nil
        ) {
            self.streamKind = streamKind
            self.resolvedDeviceMetadata = metadata
            self.resolvedRotationDegrees = rotationDegrees
            self.resolvedPixelSize = pixelSize
            self.prepareBehavior = prepareBehavior
            self.startBehavior = startBehavior
            self.stopBehavior = stopBehavior
        }

        var prepareCount: Int { lock.withLock { _prepareCount } }
        var startCount: Int { lock.withLock { _startCount } }
        var stopCount: Int { lock.withLock { _stopCount } }

        func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
            lock.withLock {
                _prepareCount += 1
                handler = onEvent
            }
            if let prepareBehavior {
                try await prepareBehavior()
            }
        }

        func start() async throws {
            lock.withLock { _startCount += 1 }
            if let startBehavior {
                try await startBehavior()
            }
        }

        func stop() async {
            lock.withLock { _stopCount += 1 }
            if let stopBehavior {
                await stopBehavior()
            }
        }

        func emit(_ event: RecordCaptureStreamEvent) {
            let currentHandler = lock.withLock { handler }
            currentHandler?(event)
        }
    }

    final class SyntheticAVFactory: RecordCaptureBackendFactory, @unchecked Sendable {
        private let lock = NSLock()
        private var _cameraMakeCount = 0
        private var _micMakeCount = 0
        private var _lastCameraDeviceID: String?
        private var _lastMicDeviceID: String?
        let cameraBackend: SyntheticStreamBackend
        let micBackend: SyntheticStreamBackend

        init(
            cameraBackend: SyntheticStreamBackend = SyntheticStreamBackend(
                streamKind: .camera,
                metadata: RecordDeviceMetadata(deviceID: "cam-1", displayName: "Synthetic Camera")
            ),
            micBackend: SyntheticStreamBackend = SyntheticStreamBackend(
                streamKind: .microphone,
                metadata: RecordDeviceMetadata(deviceID: "mic-1", displayName: "Synthetic Mic")
            )
        ) {
            self.cameraBackend = cameraBackend
            self.micBackend = micBackend
        }

        var totalMakeCount: Int { lock.withLock { _cameraMakeCount + _micMakeCount } }
        var micMakeCount: Int { lock.withLock { _micMakeCount } }
        var lastCameraDeviceID: String? { lock.withLock { _lastCameraDeviceID } }
        var lastMicDeviceID: String? { lock.withLock { _lastMicDeviceID } }

        func makeCameraBackend(deviceID: String?, config: RecordCaptureVideoConfig) throws -> any RecordCaptureStreamBackend {
            lock.withLock {
                _cameraMakeCount += 1
                _lastCameraDeviceID = deviceID
            }
            return cameraBackend
        }

        func makeMicrophoneBackend(deviceID: String?, config: RecordCaptureAudioConfig) throws -> any RecordCaptureStreamBackend {
            lock.withLock {
                _micMakeCount += 1
                _lastMicDeviceID = deviceID
            }
            return micBackend
        }
    }

    final class SyntheticScreenFactory: RecordScreenCaptureBackendFactory, @unchecked Sendable {
        private let lock = NSLock()
        private var _makeCount = 0
        let screenBackend: SyntheticStreamBackend

        init(
            screenBackend: SyntheticStreamBackend = SyntheticStreamBackend(
                streamKind: .screen,
                metadata: RecordDeviceMetadata(
                    deviceID: "display:1",
                    displayName: "Synthetic Display",
                    screenTargetKind: .display
                )
            )
        ) {
            self.screenBackend = screenBackend
        }

        var makeCount: Int { lock.withLock { _makeCount } }

        func makeScreenBackend(
            options: RecordScreenCaptureOptions,
            config: RecordCaptureVideoConfig
        ) throws -> any RecordCaptureStreamBackend {
            lock.withLock { _makeCount += 1 }
            return screenBackend
        }
    }

    final class ThreadSafeRecorder<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Value] = []

        func append(_ value: Value) {
            lock.withLock { items.append(value) }
        }

        var values: [Value] {
            lock.withLock { items }
        }
    }

    final class UncooperativeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func waitIgnoringCancellation() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldResume = lock.withLock { () -> Bool in
                    if released { return true }
                    continuations.append(continuation)
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func releaseAll() {
            let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                released = true
                let list = continuations
                continuations = []
                return list
            }
            for cont in pending {
                cont.resume()
            }
        }
    }

    /// Lightweight in-memory sample sink for fast unit tests (zero AVAssetWriter encoding overhead).
    final class RecordingStubSink: RecordCaptureSampleSink, @unchecked Sendable {
        let takeDirectory: URL
        let takeNumber: Int
        let clock: RecordClock

        private let lock = NSLock()
        private let owner: RecordTakeOwner?
        private var _videoCounts: [RecordStreamKind: Int] = [:]
        private var _audioCount = 0
        private var _embeddedAudioCounts: [RecordStreamKind: Int] = [:]
        private var _abandonCount = 0
        private var _finishCount = 0
        private var session: RecordSession

        init(config: RecordCaptureConfiguration, claimLock: Bool = true) throws {
            let clock = try RecordClock(kind: config.clockKind, origin: config.originTime)
            self.clock = clock
            if claimLock {
                let claimed = try RecordTakeOwner.claimNextTake(
                    in: config.sessionDirectory,
                    createSessionDirectory: config.createSessionDirectory
                )
                self.owner = claimed
                self.takeDirectory = claimed.directoryURL
                self.takeNumber = claimed.takeNumber ?? 1
            } else {
                self.owner = nil
                self.takeDirectory = config.sessionDirectory.appendingPathComponent("Take 1", isDirectory: true)
                self.takeNumber = 1
            }

            let cam = config.camera.map { cfg in
                RecordStream(
                    kind: .camera,
                    status: .pending,
                    writerOutcome: .absent,
                    container: .mov,
                    isFragmented: cfg.fragmentInterval != nil,
                    timing: .missingFirstSample(isVariableFrameRate: cfg.isVariableFrameRate),
                    video: RecordVideoMetadata(width: cfg.width, height: cfg.height, codec: cfg.codec),
                    audio: cfg.embeddedAudio.map { emb in
                        RecordAudioMetadata(
                            content: emb.content,
                            codec: emb.codec,
                            sampleRate: emb.sampleRate,
                            channels: emb.channels,
                            duplicateOf: emb.duplicateOf
                        )
                    }
                )
            }
            let mic = config.microphone.map { cfg in
                RecordStream(
                    kind: .microphone,
                    status: .pending,
                    writerOutcome: .absent,
                    container: .wav,
                    timing: .missingFirstSample(),
                    audio: RecordAudioMetadata(content: .microphone, codec: .pcm, sampleRate: cfg.sampleRate, channels: cfg.channels)
                )
            }
            let scr = config.screen.map { cfg in
                RecordStream(
                    kind: .screen,
                    status: .pending,
                    writerOutcome: .absent,
                    container: .mov,
                    isFragmented: cfg.fragmentInterval != nil,
                    timing: .missingFirstSample(isVariableFrameRate: cfg.isVariableFrameRate),
                    video: RecordVideoMetadata(width: cfg.width, height: cfg.height, codec: cfg.codec),
                    audio: cfg.embeddedAudio.map { emb in
                        RecordAudioMetadata(
                            content: emb.content,
                            codec: emb.codec,
                            sampleRate: emb.sampleRate,
                            channels: emb.channels,
                            duplicateOf: emb.duplicateOf
                        )
                    }
                )
            }
            let initial = try RecordSession(
                id: config.id,
                name: config.name,
                takeNumber: self.takeNumber,
                status: .inProgress,
                clock: clock,
                streams: RecordStreams(camera: cam, microphone: mic, screen: scr)
            )
            self.session = initial
            if let owner {
                try owner.publishInitial(initial)
            }
        }

        var abandonCount: Int { lock.withLock { _abandonCount } }
        var finishCount: Int { lock.withLock { _finishCount } }
        var audioCount: Int { lock.withLock { _audioCount } }
        func videoCount(for kind: RecordStreamKind) -> Int { lock.withLock { _videoCounts[kind] ?? 0 } }
        func embeddedAudioCount(for kind: RecordStreamKind) -> Int { lock.withLock { _embeddedAudioCounts[kind] ?? 0 } }

        func currentSession() async -> RecordSession {
            lock.withLock { session }
        }

        func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {
            lock.withLock { _videoCounts[kind, default: 0] += 1 }
        }

        func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
            lock.withLock { _audioCount += 1 }
        }

        func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {
            lock.withLock { _embeddedAudioCounts[kind, default: 0] += 1 }
        }

        func interruptStream(
            _ kind: RecordStreamKind,
            reason: RecordInterruptionReason,
            at time: CMTime?,
            detail: String?
        ) async throws {}

        func finish(at stopTime: CMTime?, interruption takeInterruption: RecordInterruption?) async throws -> RecordSession {
            let result = try lock.withLock { () -> RecordSession in
                _finishCount += 1
                let endNS = stopTime.flatMap { try? RecordClock.normalizeHostTimestamp($0) } ?? clock.originNanoseconds
                let finishedClock = try RecordClock(
                    kind: clock.kind,
                    originNanoseconds: clock.originNanoseconds,
                    endNanoseconds: max(clock.originNanoseconds, endNS)
                )
                var streams = RecordStreams()
                for s in session.streams.all {
                    streams[s.kind] = RecordStream(
                        kind: s.kind,
                        status: .missingFirstSample,
                        writerOutcome: .absent,
                        container: s.container,
                        isFragmented: s.isFragmented,
                        timing: .missingFirstSample(isVariableFrameRate: s.timing.isVariableFrameRate),
                        video: s.video,
                        audio: s.audio
                    )
                }
                let final = try RecordSession(
                    id: session.id,
                    name: session.name,
                    takeNumber: session.takeNumber,
                    status: .interrupted,
                    clock: finishedClock,
                    streams: streams,
                    interruption: takeInterruption
                )
                session = final
                return final
            }
            if let owner {
                try owner.replaceCheckpoint(result)
                owner.close()
            }
            return result
        }

        func abandon() async {
            lock.withLock { _abandonCount += 1 }
            owner?.close()
        }
    }

    static func makeTempDirectory(prefix: String = "LuttyLiveSync") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makePixelBuffer(
        width: Int = frameWidth,
        height: Int = frameHeight,
        rgb: (UInt8, UInt8, UInt8) = (180, 90, 60)
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = ptr.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                row[x * 4 + 0] = rgb.2
                row[x * 4 + 1] = rgb.1
                row[x * 4 + 2] = rgb.0
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }

    static func makeToneBuffer(
        sampleRate: Double = 48_000,
        channels: Int = 2,
        frameCount: Int,
        startSampleIndex: Int = 0,
        frequencyHz: Double = 440,
        amplitude: Float = 0.25,
        interleaved: Bool = false
    ) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: interleaved
        ))
        let buffer = try #require(AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(max(1, frameCount))
        ))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        if !interleaved {
            let data = try #require(buffer.floatChannelData)
            for ch in 0..<channels {
                for frame in 0..<frameCount {
                    let phase = 2.0 * Double.pi * frequencyHz * Double(startSampleIndex + frame) / sampleRate
                    data[ch][frame] = amplitude * Float(sin(phase))
                }
            }
        } else {
            let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let ptr = try #require(list[0].mData).assumingMemoryBound(to: Float.self)
            for frame in 0..<frameCount {
                let phase = 2.0 * Double.pi * frequencyHz * Double(startSampleIndex + frame) / sampleRate
                let sample = amplitude * Float(sin(phase))
                for ch in 0..<channels {
                    ptr[frame * channels + ch] = sample
                }
            }
        }
        return buffer
    }

    static func waitUntil(
        timeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(10),
        condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: pollInterval)
        }
        return await condition()
    }
}

// MARK: - Fast Unit Tests (Zero Hardware, Zero Encoding)

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RecordLiveCaptureSyncFastTests {
    private func makeFullConfig(
        sessionDir: URL,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(5)
    ) -> RecordLiveCaptureConfiguration {
        RecordLiveCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Live Sync Demo",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            permissionPolicy: permissionPolicy,
            operationTimeout: operationTimeout
        )
    }

    @Test func twoPassPreSetupPermissionGateRejectsWithoutCreatingBackendsOrTakes() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncPerms")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. .checkOnly fails immediately on .notDetermined screen without prompting or creating factories/dirs.
        let checkOnlyDir = scratch.appendingPathComponent("CheckOnly", isDirectory: true)
        let checkOnlyAuth = LiveSyncTestSupport.StubAuthorizer(
            camera: .authorized,
            microphone: .authorized,
            screen: .notDetermined
        )
        let avFactory1 = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory1 = LiveSyncTestSupport.SyntheticScreenFactory()
        let coord1 = RecordLiveCaptureCoordinator(
            authorizer: checkOnlyAuth,
            avBackendFactory: avFactory1,
            screenBackendFactory: screenFactory1,
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        do {
            try await coord1.start(configuration: makeFullConfig(sessionDir: checkOnlyDir, permissionPolicy: .checkOnly))
            Issue.record("Expected checkOnly to reject notDetermined screen permission.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .screen, status: .notDetermined))
        }
        #expect(checkOnlyAuth.requestCalls.isEmpty)
        #expect(avFactory1.totalMakeCount == 0)
        #expect(screenFactory1.makeCount == 0)
        #expect(!FileManager.default.fileExists(atPath: checkOnlyDir.path))
        #expect(await coord1.currentState() == .idle)

        // 2. .requestIfNeeded Pass 1 inspects ALL streams before prompting ANY: camera is .notDetermined,
        // screen is .denied -> fails on .screen with ZERO requestAccess calls!
        let pass1Dir = scratch.appendingPathComponent("Pass1Denied", isDirectory: true)
        let pass1Auth = LiveSyncTestSupport.StubAuthorizer(
            camera: .notDetermined,
            microphone: .authorized,
            screen: .denied
        )
        let avFactory2 = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory2 = LiveSyncTestSupport.SyntheticScreenFactory()
        let coord2 = RecordLiveCaptureCoordinator(
            authorizer: pass1Auth,
            avBackendFactory: avFactory2,
            screenBackendFactory: screenFactory2,
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        do {
            try await coord2.start(configuration: makeFullConfig(sessionDir: pass1Dir, permissionPolicy: .requestIfNeeded))
            Issue.record("Expected Pass 1 to reject denied screen before prompting camera.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .screen, status: .denied))
        }
        #expect(pass1Auth.statusChecks == [.camera, .microphone, .screen])
        #expect(pass1Auth.requestCalls.isEmpty)
        #expect(avFactory2.totalMakeCount == 0)
        #expect(screenFactory2.makeCount == 0)
        #expect(!FileManager.default.fileExists(atPath: pass1Dir.path))

        // 3. .requestIfNeeded Pass 2 prompts undetermined streams; screen denial leaves zero factories/dirs.
        let pass2Dir = scratch.appendingPathComponent("Pass2Denied", isDirectory: true)
        let pass2Auth = LiveSyncTestSupport.StubAuthorizer(
            camera: .notDetermined,
            microphone: .authorized,
            screen: .notDetermined,
            requestResults: [
                .camera: (granted: true, newStatus: .authorized),
                .screen: (granted: false, newStatus: .notDetermined),
            ]
        )
        let avFactory3 = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory3 = LiveSyncTestSupport.SyntheticScreenFactory()
        let coord3 = RecordLiveCaptureCoordinator(
            authorizer: pass2Auth,
            avBackendFactory: avFactory3,
            screenBackendFactory: screenFactory3,
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        do {
            try await coord3.start(configuration: makeFullConfig(sessionDir: pass2Dir, permissionPolicy: .requestIfNeeded))
            Issue.record("Expected Pass 2 screen denial to fail start.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .screen, status: .notDetermined))
        }
        #expect(pass2Auth.requestCalls == [.camera, .screen])
        #expect(avFactory3.totalMakeCount == 0)
        #expect(screenFactory3.makeCount == 0)
        #expect(!FileManager.default.fileExists(atPath: pass2Dir.path))
    }

    @Test func concurrentStartFailureAndTimeoutsRollBackAndReleaseTakeOwnerLock() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncRollback")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. Concurrent start error on screen rolls back camera + mic + abandons sink (lock released).
        let startFailDir = scratch.appendingPathComponent("StartFail", isDirectory: true)
        let cam1 = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .camera)
        let mic1 = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .microphone)
        let scr1 = LiveSyncTestSupport.SyntheticStreamBackend(
            streamKind: .screen,
            startBehavior: {
                throw RecordCaptureAdapterError.sessionStartFailed(stream: .screen, detail: "Simulated screen start failure")
            }
        )
        let sinkRecorder1 = LiveSyncTestSupport.ThreadSafeRecorder<LiveSyncTestSupport.RecordingStubSink>()
        let coord1 = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(cameraBackend: cam1, micBackend: mic1),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(screenBackend: scr1),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { config in
                let sink = try LiveSyncTestSupport.RecordingStubSink(config: config)
                sinkRecorder1.append(sink)
                return sink
            }
        )
        do {
            try await coord1.start(configuration: makeFullConfig(sessionDir: startFailDir))
            Issue.record("Expected start failure to throw.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .sessionStartFailed(stream: .screen, detail: "Simulated screen start failure"))
        }
        #expect(await coord1.currentState() == .idle)
        #expect(cam1.stopCount == 1)
        #expect(mic1.stopCount == 1)
        #expect(scr1.stopCount == 1)
        let abandonedSink1 = try #require(sinkRecorder1.values.first)
        #expect(abandonedSink1.abandonCount == 1)
        let reopened1 = try RecordTakeOwner.openExisting(at: abandonedSink1.takeDirectory)
        reopened1.close()

        // 2. Concurrent start timeout on screen rolls back and releases take lock promptly.
        let startTimeoutDir = scratch.appendingPathComponent("StartTimeout", isDirectory: true)
        let startHangGate = LiveSyncTestSupport.UncooperativeGate()
        defer { startHangGate.releaseAll() }
        let cam2 = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .camera)
        let mic2 = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .microphone)
        let scr2 = LiveSyncTestSupport.SyntheticStreamBackend(
            streamKind: .screen,
            startBehavior: { await startHangGate.waitIgnoringCancellation() }
        )
        let sinkRecorder2 = LiveSyncTestSupport.ThreadSafeRecorder<LiveSyncTestSupport.RecordingStubSink>()
        let coord2 = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(cameraBackend: cam2, micBackend: mic2),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(screenBackend: scr2),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { config in
                let sink = try LiveSyncTestSupport.RecordingStubSink(config: config)
                sinkRecorder2.append(sink)
                return sink
            }
        )
        do {
            try await coord2.start(configuration: makeFullConfig(sessionDir: startTimeoutDir, operationTimeout: .milliseconds(80)))
            Issue.record("Expected hanging start to time out.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .backendTimedOut(operation: "startBackend", stream: .screen))
        }
        #expect(await coord2.currentState() == .idle)
        #expect(cam2.stopCount == 1)
        #expect(mic2.stopCount == 1)
        #expect(scr2.stopCount == 1)
        let abandonedSink2 = try #require(sinkRecorder2.values.first)
        #expect(abandonedSink2.abandonCount == 1)
        let reopened2 = try RecordTakeOwner.openExisting(at: abandonedSink2.takeDirectory)
        reopened2.close()

        // 3. Prepare timeout on screen rolls back previously prepared camera & mic with zero take dirs created.
        let prepTimeoutDir = scratch.appendingPathComponent("PrepTimeout", isDirectory: true)
        let prepHangGate = LiveSyncTestSupport.UncooperativeGate()
        defer { prepHangGate.releaseAll() }
        let cam3 = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .camera)
        let mic3 = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .microphone)
        let scr3 = LiveSyncTestSupport.SyntheticStreamBackend(
            streamKind: .screen,
            prepareBehavior: { await prepHangGate.waitIgnoringCancellation() }
        )
        let coord3 = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(cameraBackend: cam3, micBackend: mic3),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(screenBackend: scr3),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        do {
            try await coord3.start(configuration: makeFullConfig(sessionDir: prepTimeoutDir, operationTimeout: .milliseconds(80)))
            Issue.record("Expected hanging prepare to time out.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .backendTimedOut(operation: "prepareBackend", stream: .screen))
        }
        #expect(await coord3.currentState() == .idle)
        #expect(cam3.stopCount == 1)
        #expect(mic3.stopCount == 1)
        #expect(!FileManager.default.fileExists(atPath: prepTimeoutDir.path))
    }

    @Test func stopTimeoutIdempotentStopCancelAndDeinitReleaseTakeOwnerLock() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncLifecycle")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. stop() timeout abandons sink and releases RecordTakeOwner lock.
        let stopHangDir = scratch.appendingPathComponent("StopTimeout", isDirectory: true)
        let stopHangGate = LiveSyncTestSupport.UncooperativeGate()
        defer { stopHangGate.releaseAll() }
        let scrHang = LiveSyncTestSupport.SyntheticStreamBackend(
            streamKind: .screen,
            stopBehavior: { await stopHangGate.waitIgnoringCancellation() }
        )
        let sinkRec1 = LiveSyncTestSupport.ThreadSafeRecorder<LiveSyncTestSupport.RecordingStubSink>()
        let coord1 = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(screenBackend: scrHang),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 20, timescale: 1)),
            sinkFactory: { config in
                let sink = try LiveSyncTestSupport.RecordingStubSink(config: config)
                sinkRec1.append(sink)
                return sink
            }
        )
        try await coord1.start(configuration: makeFullConfig(sessionDir: stopHangDir, operationTimeout: .milliseconds(80)))
        do {
            _ = try await coord1.stop()
            Issue.record("Expected hanging stop to throw backendTimedOut.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .backendTimedOut(operation: "stopBackend", stream: .screen))
        }
        #expect(await coord1.currentState() == .cancelled)
        let timedOutSink = try #require(sinkRec1.values.first)
        #expect(timedOutSink.abandonCount == 1)
        let reopened1 = try RecordTakeOwner.openExisting(at: timedOutSink.takeDirectory)
        reopened1.close()

        // 2. Idempotent stop() returns cached final session.
        let idempotentDir = scratch.appendingPathComponent("IdempotentStop", isDirectory: true)
        let coord2 = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 30, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        try await coord2.start(configuration: makeFullConfig(sessionDir: idempotentDir))
        let firstFinal = try await coord2.stop()
        let secondFinal = try await coord2.stop()
        #expect(firstFinal == secondFinal)
        #expect(await coord2.currentState() == .finished)

        // 3. Idempotent cancel() releases take lock.
        let cancelDir = scratch.appendingPathComponent("IdempotentCancel", isDirectory: true)
        let coord3 = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 40, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        try await coord3.start(configuration: makeFullConfig(sessionDir: cancelDir))
        let cancelTakeDir = try #require(await coord3.activeTakeDirectory())
        await coord3.cancel()
        await coord3.cancel()
        #expect(await coord3.currentState() == .cancelled)
        let reopened3 = try RecordTakeOwner.openExisting(at: cancelTakeDir)
        reopened3.close()

        // 4. Releasing an active coordinator triggers deinit teardown and releases RecordTakeOwner lock.
        let deinitDir = scratch.appendingPathComponent("DeinitLockRelease", isDirectory: true)
        let camDeinit = LiveSyncTestSupport.SyntheticStreamBackend(streamKind: .camera)
        var deinitTakeDir: URL?
        do {
            let ephemeral = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(cameraBackend: camDeinit),
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 50, timescale: 1)),
                sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
            )
            let camOnlyConfig = RecordLiveCaptureConfiguration(
                sessionDirectory: deinitDir,
                name: "Deinit Test",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(
                    width: LiveSyncTestSupport.frameWidth,
                    height: LiveSyncTestSupport.frameHeight
                ),
                operationTimeout: .seconds(5)
            )
            try await ephemeral.start(configuration: camOnlyConfig)
            deinitTakeDir = await ephemeral.activeTakeDirectory()
        }
        let releasedDir = try #require(deinitTakeDir)
        let unlocked = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            if let owner = try? RecordTakeOwner.openExisting(at: releasedDir) {
                owner.close()
                return true
            }
            return false
        }
        #expect(unlocked)
        #expect(camDeinit.stopCount == 1)
    }

    @Test func dualAudioMetersAndLiveClockDriftSnapshotsTrackMicrophoneAndSystemAudio() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncTelemetry")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("Telemetry", isDirectory: true)

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let clock = LiveSyncTestSupport.StubHostClock(CMTime(value: 100, timescale: 1))
        let meterRecorder = LiveSyncTestSupport.ThreadSafeRecorder<(RecordAudioMeterSource, RecordAudioMeterReading)>()

        let coord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: screenFactory,
            hostClock: clock,
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )

        try await coord.start(
            configuration: makeFullConfig(sessionDir: sessionDir),
            onAudioLevel: { source, reading in
                meterRecorder.append((source, reading))
            }
        )

        // Mic affine clock with +400 ppm drift.
        let micMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 100, timescale: 1),
            hostAnchor: CMTime(value: 100, timescale: 1),
            driftPPM: 400
        )
        // Screen affine clock with -250 ppm drift.
        let screenMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 100, timescale: 1),
            hostAnchor: CMTime(value: 100, timescale: 1),
            driftPPM: -250
        )

        let micBuf1 = try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, amplitude: 0.5)
        let micBuf2 = try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, amplitude: 0.5)
        avFactory.micBackend.emit(.audioBuffer(
            buffer: micBuf1,
            presentationTime: CMTime(value: 100_000, timescale: 1000),
            clockMapper: micMapper
        ))
        avFactory.micBackend.emit(.audioBuffer(
            buffer: micBuf2,
            presentationTime: CMTime(value: 101_000, timescale: 1000),
            clockMapper: micMapper
        ))

        let pb = try LiveSyncTestSupport.makePixelBuffer()
        screenFactory.screenBackend.emit(.videoFrame(
            pixelBuffer: pb,
            presentationTime: CMTime(value: 100_000, timescale: 1000),
            duration: nil,
            clockMapper: screenMapper
        ))
        screenFactory.screenBackend.emit(.videoFrame(
            pixelBuffer: pb,
            presentationTime: CMTime(value: 102_000, timescale: 1000),
            duration: nil,
            clockMapper: screenMapper
        ))

        let sysBuf1 = try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, amplitude: 0.25)
        let sysBuf2 = try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, amplitude: 0.25)
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: sysBuf1,
            presentationTime: CMTime(value: 100_000, timescale: 1000),
            clockMapper: screenMapper
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: sysBuf2,
            presentationTime: CMTime(value: 101_000, timescale: 1000),
            clockMapper: screenMapper
        ))

        let liveObserved = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            let snap = await coord.clockDriftSnapshot()
            let meters = meterRecorder.values
            let hasMicMeter = meters.contains { $0.0 == .microphone }
            let hasSysMeter = meters.contains { $0.0 == .systemAudio }
            return snap.microphone?.latestObservation != nil
                && snap.screenVideo?.latestObservation != nil
                && snap.systemAudio?.latestObservation != nil
                && hasMicMeter
                && hasSysMeter
        }
        #expect(liveObserved)

        let liveSnap = await coord.clockDriftSnapshot()
        let micPPM = try #require(liveSnap.microphone?.latestObservation?.driftPPM)
        #expect(abs(micPPM - 400.0) < 0.01)
        let scrVidPPM = try #require(liveSnap.screenVideo?.latestObservation?.driftPPM)
        #expect(abs(scrVidPPM - (-250.0)) < 0.01)
        let sysAudioPPM = try #require(liveSnap.systemAudio?.latestObservation?.driftPPM)
        #expect(abs(sysAudioPPM - (-250.0)) < 0.01)

        clock.set(CMTime(value: 105, timescale: 1))
        _ = try await coord.stop()

        // Cached final snapshot remains available after stop().
        let finalSnap = await coord.clockDriftSnapshot()
        #expect(finalSnap == liveSnap)

        let micReadings = meterRecorder.values.filter { $0.0 == .microphone }.map(\.1)
        let sysReadings = meterRecorder.values.filter { $0.0 == .systemAudio }.map(\.1)
        #expect(!micReadings.isEmpty)
        #expect(!sysReadings.isEmpty)
        #expect(abs((micReadings.first?.peakLinear ?? 0) - 0.5) < 0.02)
        #expect(abs((sysReadings.first?.peakLinear ?? 0) - 0.25) < 0.02)
    }

    @Test func configurationValidationAndSingleStreamSubsets() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncValidation")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let coord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 5, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )

        // Empty stream set rejected.
        do {
            try await coord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("Empty", isDirectory: true),
                name: "Empty"
            ))
            Issue.record("Expected empty stream set to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }

        // Screen without screenOptions rejected.
        do {
            try await coord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("MissingOpts", isDirectory: true),
                name: "MissingOpts",
                screen: RecordCaptureVideoConfig(width: 64, height: 36)
            ))
            Issue.record("Expected screen without screenOptions to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }

        // screenOptions without screen rejected.
        do {
            try await coord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("StrayOpts", isDirectory: true),
                name: "StrayOpts",
                camera: RecordCaptureVideoConfig(width: 64, height: 36),
                screenOptions: RecordScreenCaptureOptions(target: .display(displayID: 1))
            ))
            Issue.record("Expected stray screenOptions to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }

        // Mismatched embedded audio enablement on screen vs screenOptions rejected.
        do {
            try await coord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("DisabledSysAudio", isDirectory: true),
                name: "DisabledSysAudio",
                screen: RecordCaptureVideoConfig(
                    width: 64,
                    height: 36,
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(content: .systemAudio)
                ),
                screenOptions: RecordScreenCaptureOptions(target: .display(displayID: 1), capturesSystemAudio: false)
            ))
            Issue.record("Expected screen.embeddedAudio with capturesSystemAudio == false to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }

        // Mismatched embedded audio content on screen rejected.
        do {
            try await coord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("BadContent", isDirectory: true),
                name: "BadContent",
                screen: RecordCaptureVideoConfig(
                    width: 64,
                    height: 36,
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(content: .microphone)
                ),
                screenOptions: RecordScreenCaptureOptions(target: .display(displayID: 1), capturesSystemAudio: true)
            ))
            Issue.record("Expected microphone content on screen embeddedAudio to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }

        // Single-stream screen-only subset starts and stops cleanly.
        let screenOnlyCoord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 5, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        try await screenOnlyCoord.start(configuration: RecordLiveCaptureConfiguration(
            sessionDirectory: scratch.appendingPathComponent("ScreenOnly", isDirectory: true),
            name: "Screen Only",
            clockKind: .syntheticMonotonic,
            screen: RecordCaptureVideoConfig(width: 64, height: 36, isVariableFrameRate: true),
            screenOptions: RecordScreenCaptureOptions(target: .window(windowID: 77), capturesSystemAudio: false)
        ))
        let screenOnlySession = try await screenOnlyCoord.stop()
        #expect(screenOnlySession.streams.screen != nil)
        #expect(screenOnlySession.streams.camera == nil)
        #expect(screenOnlySession.streams.microphone == nil)
    }

    @Test func cameraEmbeddedMicPermissionValidationAndRecordPlanRoundTrip() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncCamEmbeddedFast")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. Permission gate checks .microphone even when standalone microphone == nil (embedded in camera only).
        let deniedAuth = LiveSyncTestSupport.StubAuthorizer(camera: .authorized, microphone: .denied)
        let deniedAVFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let deniedCoord = RecordLiveCaptureCoordinator(
            authorizer: deniedAuth,
            avBackendFactory: deniedAVFactory,
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        let deniedPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                sessionsFolder: scratch.appendingPathComponent("Denied", isDirectory: true),
                name: "DeniedMic"
            )
        )
        let deniedConfig = try deniedPlan.liveCaptureConfiguration(clockKind: .syntheticMonotonic)
        do {
            try await deniedCoord.start(configuration: deniedConfig)
            Issue.record("Expected denied microphone permission to reject camera+embedded mic capture.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .microphone, status: .denied))
        }
        #expect(deniedAuth.statusChecks == [.camera, .microphone])
        #expect(deniedAVFactory.totalMakeCount == 0)

        // 2. Validation rejects mismatched camera.embeddedAudio vs microphone format and dangling duplicateOf.
        let valCoord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 10, timescale: 1)),
            sinkFactory: { try LiveSyncTestSupport.RecordingStubSink(config: $0) }
        )
        do {
            try await valCoord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("FormatMismatch", isDirectory: true),
                name: "Mismatch",
                camera: RecordCaptureVideoConfig(
                    width: 64,
                    height: 36,
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                        content: .microphone,
                        codec: .aac,
                        sampleRate: 44_100,
                        channels: 1
                    )
                ),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            ))
            Issue.record("Expected sampleRate mismatch between camera.embeddedAudio and microphone to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }
        do {
            try await valCoord.start(configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("DanglingDup", isDirectory: true),
                name: "DanglingDup",
                camera: RecordCaptureVideoConfig(
                    width: 64,
                    height: 36,
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                        content: .microphone,
                        codec: .aac,
                        sampleRate: 48_000,
                        channels: 1,
                        duplicateOf: .microphone
                    )
                ),
                microphone: nil
            ))
            Issue.record("Expected dangling duplicateOf without standalone microphone to fail.")
        } catch let error as RecordCaptureAdapterError {
            if case .invalidConfiguration = error {} else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }

        // 3. RecordPlan -> liveCaptureConfiguration -> coordinator round-trip: camera+mic WITHOUT voice.wav.
        let noWavPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                sessionsFolder: scratch.appendingPathComponent("PlanNoWAV", isDirectory: true),
                name: "PlanCamMicNoWAV"
            )
        )
        let noWavConfig = try noWavPlan.liveCaptureConfiguration(clockKind: .syntheticMonotonic)
        let noWavAVFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let noWavClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 20, timescale: 1))
        let noWavSinks = LiveSyncTestSupport.ThreadSafeRecorder<LiveSyncTestSupport.RecordingStubSink>()
        let noWavMeters = LiveSyncTestSupport.ThreadSafeRecorder<(RecordAudioMeterSource, RecordAudioMeterReading)>()
        let noWavCoord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: noWavAVFactory,
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: noWavClock,
            sinkFactory: { cfg in
                let sink = try LiveSyncTestSupport.RecordingStubSink(config: cfg)
                noWavSinks.append(sink)
                return sink
            }
        )
        try await noWavCoord.start(
            configuration: noWavConfig,
            onAudioLevel: { source, reading in noWavMeters.append((source, reading)) }
        )
        #expect(noWavAVFactory.micMakeCount == 1)
        #expect(noWavAVFactory.lastCameraDeviceID == "cam-1")
        #expect(noWavAVFactory.lastMicDeviceID == "mic-1")

        let pb = try LiveSyncTestSupport.makePixelBuffer()
        noWavAVFactory.cameraBackend.emit(.videoFrame(
            pixelBuffer: pb,
            presentationTime: CMTime(value: 20_050, timescale: 1000)
        ))
        for i in 0..<3 {
            noWavAVFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, amplitude: 0.4),
                presentationTime: CMTime(value: 20_050 + Int64(i * 100), timescale: 1000)
            ))
        }
        noWavClock.set(CMTime(value: 20_500, timescale: 1000))
        let noWavSession = try await noWavCoord.stop()
        let noWavSink = try #require(noWavSinks.values.first)
        #expect(noWavSink.videoCount(for: .camera) == 1)
        #expect(noWavSink.embeddedAudioCount(for: .camera) == 3)
        #expect(noWavSink.audioCount == 0)
        #expect(noWavSession.streams.microphone == nil)
        #expect(noWavSession.streams.camera?.audio?.content == .microphone)
        #expect(noWavSession.streams.camera?.audio?.duplicateOf == nil)
        #expect(noWavMeters.values.contains { $0.0 == .microphone })
        let noWavDrift = await noWavCoord.clockDriftSnapshot()
        #expect(noWavDrift.microphone?.sampleCount == 3)

        // 4. RecordPlan -> liveCaptureConfiguration -> coordinator round-trip: camera+mic WITH voice.wav.
        let withWavPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: true,
                sessionsFolder: scratch.appendingPathComponent("PlanWithWAV", isDirectory: true),
                name: "PlanCamMicWithWAV"
            )
        )
        let withWavConfig = try withWavPlan.liveCaptureConfiguration(clockKind: .syntheticMonotonic)
        let withWavAVFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let withWavClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 30, timescale: 1))
        let withWavSinks = LiveSyncTestSupport.ThreadSafeRecorder<LiveSyncTestSupport.RecordingStubSink>()
        let withWavCoord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: withWavAVFactory,
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: withWavClock,
            sinkFactory: { cfg in
                let sink = try LiveSyncTestSupport.RecordingStubSink(config: cfg)
                withWavSinks.append(sink)
                return sink
            }
        )
        try await withWavCoord.start(configuration: withWavConfig)
        withWavAVFactory.cameraBackend.emit(.videoFrame(
            pixelBuffer: pb,
            presentationTime: CMTime(value: 30_050, timescale: 1000)
        ))
        for i in 0..<3 {
            withWavAVFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, amplitude: 0.4),
                presentationTime: CMTime(value: 30_050 + Int64(i * 100), timescale: 1000)
            ))
        }
        withWavClock.set(CMTime(value: 30_500, timescale: 1000))
        let withWavSession = try await withWavCoord.stop()
        let withWavSink = try #require(withWavSinks.values.first)
        #expect(withWavSink.videoCount(for: .camera) == 1)
        #expect(withWavSink.embeddedAudioCount(for: .camera) == 3)
        #expect(withWavSink.audioCount == 3)
        #expect(withWavSession.streams.microphone != nil)
        #expect(withWavSession.streams.camera?.audio?.duplicateOf == .microphone)

        // 5. Screen + mic (separateVoiceFile: false) and mic-only still route mic to standalone voice.wav.
        let screenMicPlan = try RecordPlanner.plan(
            RecordPlanSettings(
                microphoneDeviceID: "mic-1",
                screen: .display(id: 1),
                separateVoiceFile: false,
                sessionsFolder: scratch.appendingPathComponent("PlanScreenMic", isDirectory: true),
                name: "PlanScreenMic"
            ),
            screenPixelSize: RecordScreenPixelSize(width: 64, height: 36)
        )
        let screenMicAVFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let screenMicSinks = LiveSyncTestSupport.ThreadSafeRecorder<LiveSyncTestSupport.RecordingStubSink>()
        let screenMicCoord = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: screenMicAVFactory,
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: LiveSyncTestSupport.StubHostClock(CMTime(value: 40, timescale: 1)),
            sinkFactory: { cfg in
                let sink = try LiveSyncTestSupport.RecordingStubSink(config: cfg)
                screenMicSinks.append(sink)
                return sink
            }
        )
        try await screenMicCoord.start(configuration: try screenMicPlan.liveCaptureConfiguration(clockKind: .syntheticMonotonic))
        for i in 0..<2 {
            screenMicAVFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800),
                presentationTime: CMTime(value: 40_050 + Int64(i * 100), timescale: 1000)
            ))
        }
        let screenMicSession = try await screenMicCoord.stop()
        let screenMicSink = try #require(screenMicSinks.values.first)
        #expect(screenMicSink.audioCount == 2)
        #expect(screenMicSink.embeddedAudioCount(for: .camera) == 0)
        #expect(screenMicSession.streams.microphone != nil)
        #expect(screenMicSession.streams.screen != nil)
    }

    @Test func coordinatorPreservesWave2ConfigFieldsRotationAndPrebuiltFilterPermissionBypass() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncWave3AConfig")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let capturedConfigBox = LiveSyncTestSupport.ThreadSafeRecorder<RecordCaptureConfiguration>()
        let camBackend = LiveSyncTestSupport.SyntheticStreamBackend(
            streamKind: .camera,
            metadata: RecordDeviceMetadata(deviceID: "cam-rot", displayName: "Rotated Cam"),
            rotationDegrees: 90
        )
        let screenBackend = LiveSyncTestSupport.SyntheticStreamBackend(
            streamKind: .screen,
            metadata: RecordDeviceMetadata(deviceID: "picker:display", displayName: "Picker Display", screenTargetKind: .display),
            pixelSize: RecordScreenPixelSize(width: 1920, height: 1080)
        )
        let avFactory = LiveSyncTestSupport.SyntheticAVFactory(cameraBackend: camBackend)
        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory(screenBackend: screenBackend)
        // Screen permission is .denied, yet prebuiltFilter must bypass screen TCC check completely!
        let authorizer = LiveSyncTestSupport.StubAuthorizer(camera: .authorized, microphone: .authorized, screen: .denied)
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 100, timescale: 1))
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: authorizer,
            avBackendFactory: avFactory,
            screenBackendFactory: screenFactory,
            hostClock: hostClock,
            sinkFactory: { cfg in
                capturedConfigBox.append(cfg)
                return try LiveSyncTestSupport.RecordingStubSink(config: cfg)
            }
        )

        let prebuilt = RecordPrebuiltScreenFilter(
            contentRectOverride: CGRect(x: 0, y: 0, width: 960, height: 540),
            pointPixelScaleOverride: 2.0,
            displayName: "Picker Display",
            targetKind: .display
        )
        let liveConfig = RecordLiveCaptureConfiguration(
            sessionDirectory: scratch.appendingPathComponent("ConfigPreservation", isDirectory: true),
            name: "Wave2 Preservation",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(
                width: 64,
                height: 36,
                codec: .hevc,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 6, timescale: 1),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .microphone,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 1,
                    bitRate: 128_000,
                    maxEarlyBufferDurationSeconds: 10.0
                ),
                averageBitRate: 6_200_000,
                maxKeyFrameIntervalSeconds: 2.0,
                backpressurePolicy: .dropWhenNotReady
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            screen: RecordCaptureVideoConfig(
                width: 64,
                height: 36,
                codec: .h264,
                nominalFrameRate: 60,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 6, timescale: 1),
                averageBitRate: 18_500_000,
                maxKeyFrameIntervalSeconds: 2.0,
                backpressurePolicy: .dropWhenNotReady
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                preferYCbCrPixelFormat: true,
                prebuiltFilter: prebuilt
            )
        )

        try await coordinator.start(configuration: liveConfig)
        _ = try await coordinator.stop()

        #expect(!authorizer.statusChecks.contains(.screen))
        #expect(!authorizer.requestCalls.contains(.screen))

        let sinkConfig = try #require(capturedConfigBox.values.first)
        let cam = try #require(sinkConfig.camera)
        #expect(cam.averageBitRate == 6_200_000)
        #expect(cam.maxKeyFrameIntervalSeconds == 2.0)
        #expect(cam.backpressurePolicy == .dropWhenNotReady)
        #expect(cam.fragmentInterval == CMTime(value: 6, timescale: 1))
        #expect(cam.rotationDegrees == 90)
        #expect(cam.embeddedAudio?.duplicateOf == .microphone)
        #expect(cam.embeddedAudio?.maxEarlyBufferDurationSeconds == 10.0)

        let scr = try #require(sinkConfig.screen)
        #expect(scr.width == 1920)
        #expect(scr.height == 1080)
        #expect(scr.averageBitRate == 18_500_000)
        #expect(scr.maxKeyFrameIntervalSeconds == 2.0)
        #expect(scr.backpressurePolicy == .dropWhenNotReady)
        #expect(scr.fragmentInterval == CMTime(value: 6, timescale: 1))
        #expect(scr.embeddedAudio?.content == .systemAudio)
    }

    @Test func splitScreenVideoAndAudioQueuesPreserveAllSystemAudioUnderSmallVideoCapacityBurst() async throws {
        final class SlowVideoFastAudioSink: RecordCaptureSampleSink, @unchecked Sendable {
            let inner: LiveSyncTestSupport.RecordingStubSink
            let videoGate = LiveSyncTestSupport.UncooperativeGate()
            let firstVideoEntered = LiveSyncTestSupport.ThreadSafeRecorder<Bool>()

            init(config: RecordCaptureConfiguration) throws {
                self.inner = try LiveSyncTestSupport.RecordingStubSink(config: config)
            }

            var takeDirectory: URL { inner.takeDirectory }
            var takeNumber: Int { inner.takeNumber }
            var clock: RecordClock { inner.clock }
            func currentSession() async -> RecordSession { await inner.currentSession() }

            func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {
                if firstVideoEntered.values.isEmpty {
                    firstVideoEntered.append(true)
                    await videoGate.waitIgnoringCancellation()
                }
                try await inner.appendVideo(sample, to: kind)
            }

            func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
                try await inner.appendAudio(sample)
            }

            func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {
                try await inner.appendEmbeddedAudio(sample, to: kind)
            }

            func interruptStream(_ kind: RecordStreamKind, reason: RecordInterruptionReason, at time: CMTime?, detail: String?) async throws {
                try await inner.interruptStream(kind, reason: reason, at: time, detail: detail)
            }

            func finish(at stopTime: CMTime?, interruption takeInterruption: RecordInterruption?) async throws -> RecordSession {
                try await inner.finish(at: stopTime, interruption: takeInterruption)
            }

            func abandon() async {
                await inner.abandon()
            }
        }

        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncSplitScreenQueue")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 50, timescale: 1))
        let sinks = LiveSyncTestSupport.ThreadSafeRecorder<SlowVideoFastAudioSink>()

        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: screenFactory,
            hostClock: hostClock,
            sinkFactory: { cfg in
                let sink = try SlowVideoFastAudioSink(config: cfg)
                sinks.append(sink)
                return sink
            }
        )

        try await coordinator.start(configuration: RecordLiveCaptureConfiguration(
            sessionDirectory: scratch.appendingPathComponent("SplitQueue", isDirectory: true),
            name: "Split Screen Queues",
            clockKind: .syntheticMonotonic,
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                isVariableFrameRate: true
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            videoBufferCapacity: RecordLiveCaptureConfiguration.liveVideoBufferCapacity,
            audioBufferCapacity: 4096,
            dropOldestVideoFramesWhenFull: true
        ))

        let sink = try #require(sinks.values.first)

        // Emit frame 0 so the video consumer blocks inside SlowVideoFastAudioSink.appendVideo.
        screenFactory.screenBackend.emit(.videoFrame(
            pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
            presentationTime: CMTime(value: 50_010, timescale: 1000)
        ))
        let blockedOnVideo = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            !sink.firstVideoEntered.values.isEmpty
        }
        #expect(blockedOnVideo)

        // While screen video is completely stalled, burst 20 video frames (far exceeding capacity 3)
        // AND 10 system audio buffers. System audio MUST ingest immediately with ZERO drops!
        for i in 1...20 {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                presentationTime: CMTime(value: 50_010 + Int64(i * 16), timescale: 1000)
            ))
        }
        for i in 0..<10 {
            screenFactory.screenBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, startSampleIndex: i * 4800),
                presentationTime: CMTime(value: 50_010 + Int64(i * 100), timescale: 1000)
            ))
        }

        // All 10 system audio buffers arrive BEFORE video unblocks!
        let allAudioDelivered = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            sink.inner.embeddedAudioCount(for: .screen) == 10
        }
        #expect(allAudioDelivered)

        // Unblock video and stop cleanly; excess video frames were dropped by .bufferingNewest(3).
        sink.videoGate.releaseAll()
        hostClock.set(CMTime(value: 52, timescale: 1))
        _ = try await coordinator.stop()
        #expect(sink.inner.embeddedAudioCount(for: .screen) == 10)
        #expect(sink.inner.videoCount(for: .screen) <= 4)
    }
}

// MARK: - Media Integration Tests (Real AVAssetWriter / AVAssetReader / AVAudioFile, Tiny 64x36 Synthetic Buffers)

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RecordLiveCaptureSyncMediaTests {
    private struct DecodedMOVSummary: Sendable {
        let videoFrameCount: Int
        let videoWidth: Int
        let videoHeight: Int
        let videoPresentationSeconds: [Double]
        let audioSampleCount: Int
        let audioPeak: Float
        let firstAudioSegmentStartSeconds: Double?
        let firstNonSilentAudioSeconds: Double?
        let assetDurationSeconds: Double
    }

    private func decodeMOV(
        at url: URL,
        expectAudio: Bool,
        timeout: Duration = .seconds(15)
    ) async throws -> DecodedMOVSummary {
        try await RecordCaptureWriter.withOperationTimeout(timeout, operationName: "testDecodeMOV") {
            let asset = AVURLAsset(url: url)
            let (isReadable, duration) = try await asset.load(.isReadable, .duration)
            try #require(isReadable)
            let videoTrack = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
            if expectAudio {
                try #require(audioTrack != nil)
            }

            let reader = try AVAssetReader(asset: asset)
            let videoOutput = AVAssetReaderTrackOutput(
                track: videoTrack,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            )
            videoOutput.alwaysCopiesSampleData = false
            try #require(reader.canAdd(videoOutput))
            reader.add(videoOutput)

            var audioOutput: AVAssetReaderTrackOutput?
            var firstAudioSegmentStart: Double?
            if let audioTrack {
                let segments = try await audioTrack.load(.segments)
                if let nonEmpty = segments.first(where: { !$0.isEmpty }) {
                    let start = nonEmpty.timeMapping.target.start
                    if start.isNumeric {
                        firstAudioSegmentStart = start.seconds
                    }
                }
                let output = AVAssetReaderTrackOutput(
                    track: audioTrack,
                    outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVLinearPCMBitDepthKey: 32,
                        AVLinearPCMIsFloatKey: true,
                        AVLinearPCMIsBigEndianKey: false,
                        AVLinearPCMIsNonInterleaved: false,
                    ]
                )
                output.alwaysCopiesSampleData = false
                try #require(reader.canAdd(output))
                reader.add(output)
                audioOutput = output
            }

            try #require(reader.startReading())
            defer { reader.cancelReading() }

            var videoPTS: [Double] = []
            var width = 0
            var height = 0
            while let sample = videoOutput.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let image = sample.imageBuffer else { continue }
                width = CVPixelBufferGetWidth(image)
                height = CVPixelBufferGetHeight(image)
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                if pts.isNumeric {
                    videoPTS.append(pts.seconds)
                }
            }

            var audioSamples = 0
            var audioPeak: Float = 0
            var firstNonSilentAudioSeconds: Double?
            if let audioOutput {
                while let sample = audioOutput.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    let numSamples = CMSampleBufferGetNumSamples(sample)
                    let bufferPTS = CMSampleBufferGetPresentationTimeStamp(sample)
                    let asbd = CMSampleBufferGetFormatDescription(sample)
                        .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
                    let sampleRate = asbd?.mSampleRate ?? 48_000.0
                    let channels = max(1, Int(asbd?.mChannelsPerFrame ?? 1))
                    audioSamples += numSamples
                    if let block = CMSampleBufferGetDataBuffer(sample) {
                        var totalLength = 0
                        var dataPointer: UnsafeMutablePointer<Int8>?
                        let status = CMBlockBufferGetDataPointer(
                            block,
                            atOffset: 0,
                            lengthAtOffsetOut: nil,
                            totalLengthOut: &totalLength,
                            dataPointerOut: &dataPointer
                        )
                        if status == kCMBlockBufferNoErr, let dataPointer, totalLength >= MemoryLayout<Float>.size {
                            let floatCount = totalLength / MemoryLayout<Float>.size
                            let raw = UnsafeRawBufferPointer(start: dataPointer, count: floatCount * MemoryLayout<Float>.size)
                            for i in 0..<floatCount {
                                let v = abs(raw.loadUnaligned(fromByteOffset: i * MemoryLayout<Float>.size, as: Float.self))
                                if v.isFinite {
                                    if v > audioPeak {
                                        audioPeak = v
                                    }
                                    if firstNonSilentAudioSeconds == nil, v > 0.01, bufferPTS.isNumeric, sampleRate > 0 {
                                        let frameIndex = i / channels
                                        firstNonSilentAudioSeconds = bufferPTS.seconds + Double(frameIndex) / sampleRate
                                    }
                                }
                            }
                        }
                    }
                }
            }

            return DecodedMOVSummary(
                videoFrameCount: videoPTS.count,
                videoWidth: width,
                videoHeight: height,
                videoPresentationSeconds: videoPTS,
                audioSampleCount: audioSamples,
                audioPeak: audioPeak,
                firstAudioSegmentStartSeconds: firstAudioSegmentStart,
                firstNonSilentAudioSeconds: firstNonSilentAudioSeconds,
                assetDurationSeconds: duration.seconds
            )
        }
    }

    @Test func fullFourStreamSyncedTakeWithMicDriftDropoutVFRScreenAndEarlySystemAudio() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncFull4")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("FullTake", isDirectory: true)

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 100, timescale: 1)) // 100.000 s

        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: screenFactory,
            hostClock: hostClock
        )

        let config = RecordLiveCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Full 4-Stream Take",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            operationTimeout: .seconds(15)
        )

        try await coordinator.start(configuration: config)
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // 1. Camera: 10 frames starting at +100 ms (100.100 s) @ 30 fps.
        let camStart = CMTime(value: 100_100, timescale: 1000)
        for i in 0..<10 {
            let pts = camStart + CMTime(value: Int64(i), timescale: 30)
            avFactory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (UInt8(50 + i * 18), 90, 180)),
                presentationTime: pts,
                duration: CMTime(value: 1, timescale: 30)
            ))
        }

        // 2. Microphone: 48 kHz mono with +400 ppm drift AND a 150 ms dropout gap between chunks 1 and 2!
        let micStartSource = CMTime(value: 100_050, timescale: 1000)
        let micMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: micStartSource,
            hostAnchor: micStartSource,
            driftPPM: 400
        )
        // Chunk 0 at +0 ms (100 ms = 4800 frames), Chunk 1 at +100 ms (100 ms),
        // Dropout of 150 ms, Chunk 2 at +350 ms (100 ms).
        let micOffsetsMs: [Int64] = [0, 100, 350]
        for (idx, offsetMs) in micOffsetsMs.enumerated() {
            let srcPTS = CMTime(value: 100_050 + offsetMs, timescale: 1000)
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(
                    channels: 1,
                    frameCount: 4800,
                    startSampleIndex: idx * 4800,
                    frequencyHz: 440,
                    amplitude: 0.3
                ),
                presentationTime: srcPTS,
                clockMapper: micMapper
            ))
        }

        // 3. Screen: EARLY embedded system audio arrives at +80 ms and +180 ms BEFORE first screen video at +220 ms!
        // Then irregular VFR screen frames at +220, +270, +450, +520 ms and post-video system audio at +280, +380, +480 ms.
        let earlySys1 = CMTime(value: 100_080, timescale: 1000)
        let earlySys2 = CMTime(value: 100_180, timescale: 1000)
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, startSampleIndex: 0, frequencyHz: 660, amplitude: 0.25),
            presentationTime: earlySys1
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, startSampleIndex: 4800, frequencyHz: 660, amplitude: 0.25),
            presentationTime: earlySys2
        ))

        let screenFrameOffsetsMs: [Int64] = [220, 270, 450, 520]
        for (idx, offsetMs) in screenFrameOffsetsMs.enumerated() {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (40, UInt8(70 + idx * 40), 210)),
                presentationTime: CMTime(value: 100_000 + offsetMs, timescale: 1000),
                duration: nil
            ))
        }
        for (idx, offsetMs) in [Int64(280), 380, 480].enumerated() {
            screenFactory.screenBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, startSampleIndex: (idx + 2) * 4800, frequencyHz: 660, amplitude: 0.25),
                presentationTime: CMTime(value: 100_000 + offsetMs, timescale: 1000)
            ))
        }

        hostClock.set(CMTime(value: 100_700, timescale: 1000))
        let finished = try await coordinator.stop()
        let reloaded = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(reloaded == finished)
        #expect(finished.status == .completed)
        #expect(finished.interruption == nil)

        // Verify exact manifest offsets on shared clock (origin = 100.000 s).
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 100_000_000)
        #expect(finished.streams.microphone?.timing.startOffsetNanoseconds == 50_000_000)
        // Screen MOV session origin is earliest early system audio (+80 ms)!
        #expect(finished.streams.screen?.timing.startOffsetNanoseconds == 80_000_000)
        #expect(finished.streams.screen?.audio?.content == .systemAudio)
        #expect(finished.streams.screen?.audio?.codec == .aac)
        #expect(finished.streams.screen?.audio?.sampleRate == 48_000)
        #expect(finished.streams.screen?.audio?.channels == 2)
        #expect(finished.streams.screen?.sourceDevice?.screenTargetKind == .display)

        // Drift snapshot captured +400 ppm microphone drift.
        let drift = await coordinator.clockDriftSnapshot()
        let micPPM = try #require(drift.microphone?.latestObservation?.driftPPM)
        #expect(abs(micPPM - 400.0) < 1.0)

        // Independent playability verification across all 3 files.
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)
        #expect(verified[.screen]?.isVerifiedPlayable == true)

        // Independent AVAssetReader decode for camera.mov & screen.mov (video + AAC audio).
        let decodedCamera = try await decodeMOV(at: takeDir.appendingPathComponent("camera.mov"), expectAudio: false)
        #expect(decodedCamera.videoFrameCount == 10)
        #expect(decodedCamera.videoWidth == LiveSyncTestSupport.frameWidth)
        #expect(decodedCamera.videoHeight == LiveSyncTestSupport.frameHeight)

        let decodedScreen = try await decodeMOV(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        // First screen video frame was at +220 ms while screen session origin was early audio at +80 ms -> 0.140 s local PTS.
        // Fragmented QuickTime MOVs with an empty edit before the first video frame may emit an empty-edit lead frame at 0.0 s.
        let expectedScreenLocalSeconds = screenFrameOffsetsMs.map { Double($0 - 80) / 1000.0 }
        let realScreenTimestamps: [Double]
        if decodedScreen.videoFrameCount == screenFrameOffsetsMs.count + 1,
           let leading = decodedScreen.videoPresentationSeconds.first,
           abs(leading) <= 0.005 {
            realScreenTimestamps = Array(decodedScreen.videoPresentationSeconds.dropFirst())
        } else {
            realScreenTimestamps = decodedScreen.videoPresentationSeconds
        }
        #expect(realScreenTimestamps.count == expectedScreenLocalSeconds.count)
        for (actual, expected) in zip(realScreenTimestamps, expectedScreenLocalSeconds) {
            #expect(abs(actual - expected) <= 0.015)
        }
        #expect(decodedScreen.audioSampleCount >= 20_000)
        #expect(decodedScreen.audioPeak > 0.1)

        // Independent AVAudioFile verification for voice.wav (includes silence-filled dropout gap!).
        let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
        #expect(wavFile.fileFormat.sampleRate == 48_000)
        #expect(wavFile.fileFormat.channelCount == 1)
        // 3 chunks (100 ms each) + ~150 ms silence gap = ~450 ms (~21_600+ frames).
        #expect(wavFile.length >= 21_500)
    }

    @Test func latePreOriginEmbeddedAudioCleanlyDropsOrTrimsWithoutFaulting() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncPreOrigin")
        defer { try? FileManager.default.removeItem(at: scratch) }

        for interleaved in [false, true] {
            let label = interleaved ? "Interleaved" : "Planar"
            let sessionDir = scratch.appendingPathComponent("PreOrigin-\(label)", isDirectory: true)
            let origin = CMTime(value: 100, timescale: 1)
            let writer = try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Pre-Origin Audio Trim \(label)",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                screen: RecordCaptureVideoConfig(
                    width: LiveSyncTestSupport.frameWidth,
                    height: LiveSyncTestSupport.frameHeight,
                    codec: .h264,
                    isVariableFrameRate: true,
                    fragmentInterval: CMTime(value: 1, timescale: 10),
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                        content: .systemAudio,
                        codec: .aac,
                        sampleRate: 48_000,
                        channels: 2
                    )
                ),
                operationTimeout: .seconds(15)
            ))
            let takeDir = writer.takeDirectory

            // Open screen MOV with first video frame at 100.500 s (becomes session origin).
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (60, 140, 220)),
                    presentationTime: CMTime(value: 100_500, timescale: 1000)
                ),
                to: .screen
            )

            // 1. Late embedded audio wholly before 100.500 s (100.100 s .. 100.200 s): cleanly dropped, no error!
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 2,
                        frameCount: 4800,
                        frequencyHz: 330,
                        amplitude: 0.25,
                        interleaved: interleaved
                    ),
                    presentationTime: CMTime(value: 100_100, timescale: 1000)
                ),
                to: .screen
            )

            // 2. Late embedded audio straddling 100.500 s (100.450 s .. 100.550 s, 4800 frames -> trim 2400 leading frames).
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 2,
                        frameCount: 4800,
                        frequencyHz: 550,
                        amplitude: 0.25,
                        interleaved: interleaved
                    ),
                    presentationTime: CMTime(value: 100_450, timescale: 1000)
                ),
                to: .screen
            )

            // 3. Normal post-origin embedded audio at 100.550 s and second video frame at 100.650 s.
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 2,
                        frameCount: 4800,
                        frequencyHz: 550,
                        amplitude: 0.25,
                        interleaved: interleaved
                    ),
                    presentationTime: CMTime(value: 100_550, timescale: 1000)
                ),
                to: .screen
            )
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (120, 180, 240)),
                    presentationTime: CMTime(value: 100_650, timescale: 1000)
                ),
                to: .screen
            )

            let finished = try await writer.finish(at: CMTime(value: 100_750, timescale: 1000))
            #expect(finished.status == .completed)
            #expect(finished.streams.screen?.status == .completed)
            #expect(finished.streams.screen?.timing.startOffsetNanoseconds == 500_000_000)

            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.screen]?.isVerifiedPlayable == true)

            let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
            #expect(decoded.videoFrameCount == 2)
            // Trimmed 2400 frames + 4800 frames = ~7200 frames (with AAC padding).
            #expect(decoded.audioSampleCount >= 6_000)
            #expect(decoded.audioPeak > 0.1)
        }
    }

    @Test func staticScreenVFRIdleWithOverFourSecondsContinuousSystemAudioAvoidsDeadlock() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncVFRIdle")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("VFRIdle", isDirectory: true)

        let startWall = ContinuousClock.now
        let origin = CMTime(value: 10, timescale: 1)
        let writer = try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Static Screen Audio",
            clockKind: .syntheticMonotonic,
            originTime: origin,
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 1),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            operationTimeout: .seconds(15)
        ))
        let takeDir = writer.takeDirectory

        // Single static video frame at 10.000 s, ZERO further video frames!
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (30, 80, 140)),
                presentationTime: CMTime(value: 10_000, timescale: 1000)
            ),
            to: .screen
        )

        // 4.5 seconds of continuous 48 kHz stereo system audio (45 chunks x 100 ms).
        for chunk in 0..<45 {
            let pts = CMTime(value: 10_000 + Int64(chunk * 100), timescale: 1000)
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 2,
                        frameCount: 4800,
                        startSampleIndex: chunk * 4800,
                        frequencyHz: 440,
                        amplitude: 0.25
                    ),
                    presentationTime: pts
                ),
                to: .screen
            )
        }

        let finished = try await writer.finish(at: CMTime(value: 14_500, timescale: 1000))
        let elapsed = startWall.duration(to: .now)
        #expect(elapsed < .seconds(15))
        #expect(finished.status == .completed)
        #expect(finished.streams.screen?.status == .completed)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)

        let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(decoded.videoFrameCount == 1)
        #expect(decoded.audioSampleCount >= 200_000)
        #expect(decoded.assetDurationSeconds >= 4.4)
    }

    @Test func screenWithZeroAudioCompletesAndEarlyAudioOnlyWithoutVideoRemainsAbsent() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncZeroCases")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Subcase A: Configured with embeddedAudio, receives video frames and 0 audio buffers -> .completed & .playable.
        let zeroAudioDir = scratch.appendingPathComponent("ZeroAudio", isDirectory: true)
        let writerA = try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
            sessionDirectory: zeroAudioDir,
            name: "Screen Zero Audio",
            clockKind: .syntheticMonotonic,
            originTime: CMTime(value: 1, timescale: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            operationTimeout: .seconds(15)
        ))
        try await writerA.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                presentationTime: CMTime(value: 1_050, timescale: 1000)
            ),
            to: .screen
        )
        try await writerA.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                presentationTime: CMTime(value: 1_200, timescale: 1000)
            ),
            to: .screen
        )
        let sessionA = try await writerA.finish(at: CMTime(value: 1_300, timescale: 1000))
        #expect(sessionA.status == .completed)
        #expect(sessionA.streams.screen?.status == .completed)
        #expect(sessionA.streams.screen?.writerOutcome == .finalized)
        let verifiedA = try await RecordCaptureWriter.verifyTakePlayability(at: writerA.takeDirectory)
        #expect(verifiedA[.screen]?.isVerifiedPlayable == true)

        // Subcase B: Configured with embeddedAudio, receives early audio buffers ONLY (0 video frames)
        // -> .missingFirstSample / .absent with ZERO screen.mov file on disk!
        let audioOnlyDir = scratch.appendingPathComponent("EarlyAudioOnly", isDirectory: true)
        let writerB = try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
            sessionDirectory: audioOnlyDir,
            name: "Early Audio Only",
            clockKind: .syntheticMonotonic,
            originTime: CMTime(value: 2, timescale: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                isVariableFrameRate: true,
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            operationTimeout: .seconds(15)
        ))
        try await writerB.appendEmbeddedAudio(
            RecordCaptureAudioSample(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
                presentationTime: CMTime(value: 2_050, timescale: 1000)
            ),
            to: .screen
        )
        try await writerB.appendEmbeddedAudio(
            RecordCaptureAudioSample(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
                presentationTime: CMTime(value: 2_150, timescale: 1000)
            ),
            to: .screen
        )
        // Must still be pending with no screen.mov created on disk!
        let midSessionB = try RecordSession.load(fromTakeDirectory: writerB.takeDirectory)
        #expect(midSessionB.streams.screen?.status == .pending)
        #expect(!FileManager.default.fileExists(atPath: writerB.takeDirectory.appendingPathComponent("screen.mov").path))

        let sessionB = try await writerB.finish(at: CMTime(value: 2_300, timescale: 1000))
        #expect(sessionB.streams.screen?.status == .missingFirstSample)
        #expect(sessionB.streams.screen?.writerOutcome == .absent)
        #expect(sessionB.streams.screen?.fileName == nil)
        #expect(!FileManager.default.fileExists(atPath: writerB.takeDirectory.appendingPathComponent("screen.mov").path))
    }

    @Test func perStreamFaultIsolationPreservesSurvivingStreamsAndPlayability() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncFaultIsolation")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("FaultIsolation", isDirectory: true)

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 50, timescale: 1))
        let faultRecorder = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()

        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: screenFactory,
            hostClock: hostClock
        )

        let config = RecordLiveCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Fault Isolation",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .window(windowID: 55),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            operationTimeout: .seconds(15)
        )

        try await coordinator.start(
            configuration: config,
            onStreamFault: { kind, interruption in
                faultRecorder.append((kind, interruption))
            }
        )
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // Emit initial samples on all three streams.
        for i in 0..<4 {
            avFactory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (200, 60, 60)),
                presentationTime: CMTime(value: 50_050 + Int64(i * 33), timescale: 1000),
                duration: CMTime(value: 1, timescale: 30)
            ))
        }
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800),
            presentationTime: CMTime(value: 50_050, timescale: 1000)
        ))
        screenFactory.screenBackend.emit(.videoFrame(
            pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (40, 120, 220)),
            presentationTime: CMTime(value: 50_060, timescale: 1000)
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
            presentationTime: CMTime(value: 50_080, timescale: 1000)
        ))

        // Inject .targetClosed fault on screen AND .deviceDisconnected fault on camera mid-take.
        screenFactory.screenBackend.emit(.fault(
            reason: .targetClosed,
            hostTime: CMTime(value: 50_200, timescale: 1000),
            detail: "Shared window was closed."
        ))
        avFactory.cameraBackend.emit(.fault(
            reason: .deviceDisconnected,
            hostTime: CMTime(value: 50_250, timescale: 1000),
            detail: "USB camera unplugged."
        ))

        let faultsDelivered = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            let kinds = Set(faultRecorder.values.map(\.0))
            return kinds.contains(.screen) && kinds.contains(.camera)
        }
        #expect(faultsDelivered)

        // Surviving microphone continues receiving samples undisturbed!
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: 4800),
            presentationTime: CMTime(value: 50_150, timescale: 1000)
        ))
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: 9600),
            presentationTime: CMTime(value: 50_250, timescale: 1000)
        ))

        hostClock.set(CMTime(value: 50_400, timescale: 1000))
        let finished = try await coordinator.stop()
        #expect(finished.status == .interrupted)
        #expect(finished.streams.screen?.status == .interrupted)
        #expect(finished.streams.screen?.interruption?.reason == .targetClosed)
        #expect(finished.streams.screen?.writerOutcome == .finalized)
        #expect(finished.streams.camera?.status == .interrupted)
        #expect(finished.streams.camera?.interruption?.reason == .deviceDisconnected)
        #expect(finished.streams.camera?.writerOutcome == .finalized)
        #expect(finished.streams.microphone?.status == .completed)
        #expect(finished.streams.microphone?.writerOutcome == .finalized)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)
    }

    @Test func abruptCancelRecoversPlayableFragmentedMOVsAndWAV() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncAbruptCancel")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("AbruptCancel", isDirectory: true)

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 70, timescale: 1))

        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: screenFactory,
            hostClock: hostClock
        )

        let config = RecordLiveCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Abrupt Cancel Recovery",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: 48_000,
                    channels: 2
                )
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            operationTimeout: .seconds(15)
        )

        try await coordinator.start(configuration: config)
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // Write ~0.5 s of data across all streams so multiple 0.1 s fragments flush to disk.
        for i in 0..<15 {
            let pts = CMTime(value: 70_000 + Int64(i * 33), timescale: 1000)
            avFactory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (UInt8(40 + i * 12), 100, 180)),
                presentationTime: pts,
                duration: CMTime(value: 1, timescale: 30)
            ))
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (50, UInt8(60 + i * 10), 200)),
                presentationTime: pts
            ))
        }
        for chunk in 0..<5 {
            let pts = CMTime(value: 70_000 + Int64(chunk * 100), timescale: 1000)
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: chunk * 4800),
                presentationTime: pts
            ))
            screenFactory.screenBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800, startSampleIndex: chunk * 4800),
                presentationTime: pts
            ))
        }

        // Wait until all 3 streams have checkpointed as .recording, ingested the full ~0.5 s burst,
        // and flushed their first footage to disk.
        let readyForCrash = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            let drift = await coordinator.clockDriftSnapshot()
            guard (drift.camera?.sampleCount ?? 0) >= 15,
                  (drift.screenVideo?.sampleCount ?? 0) >= 15,
                  (drift.microphone?.sampleCount ?? 0) >= 5 else {
                return false
            }
            guard let session = try? RecordSession.load(fromTakeDirectory: takeDir),
                  session.streams.camera?.status == .recording,
                  session.streams.screen?.status == .recording,
                  session.streams.microphone?.status == .recording else {
                return false
            }
            // A movie's first bytes are only a header. It can be played once its first `moov` is there.
            let moviesHaveFootage = ["camera.mov", "screen.mov"].allSatisfy { name in
                (try? Data(contentsOf: takeDir.appendingPathComponent(name)))?.range(of: Data("moov".utf8)) != nil
            }
            let wavSize = (try? FileManager.default.attributesOfItem(atPath: takeDir.appendingPathComponent("voice.wav").path)[.size] as? Int64) ?? 0
            return moviesHaveFootage && wavSize > 0
        }
        #expect(readyForCrash)

        // Simulate abrupt termination via cancel() (abandons writer without finalizing session.json).
        await coordinator.cancel()
        let unfinished = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(unfinished.status == .inProgress)

        // Recover unfinished take and verify all surviving fragmented MOVs and WAV are playable!
        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: takeDir,
            reason: .processTerminated
        )
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered[.camera]?.isVerifiedPlayable == true)
        #expect(recovered[.screen]?.isVerifiedPlayable == true)
        #expect(recovered[.microphone]?.isVerifiedPlayable == true)
    }

    @Test func coordinatorHandlesPreOriginTrimRoundingWhenStopClockIsPinnedAtOrigin() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncPinnedStop")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("PinnedStop", isDirectory: true)

        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let firstVideoHostTime = CMTime(value: 10_000_000_000, timescale: 1_000_000_000) // 10.000 s
        let hostClock = LiveSyncTestSupport.StubHostClock(firstVideoHostTime)
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: screenFactory,
            hostClock: hostClock
        )

        try await coordinator.start(configuration: RecordLiveCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Pinned Stop Pre-Origin Trim",
            clockKind: .syntheticMonotonic,
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            operationTimeout: .seconds(15)
        ))

        let screenBackend = screenFactory.screenBackend
        // Send first video frame at 10.000 s and wait until the sink checkpoints `.recording`
        // so the origin is anchored at 10.000 s before the late straddling audio buffer arrives.
        screenBackend.emit(.videoFrame(
            pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (50, 120, 210)),
            presentationTime: firstVideoHostTime
        ))

        let takeDir = try #require(await coordinator.activeTakeDirectory())
        let videoRecorded = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            guard let session = try? RecordSession.load(fromTakeDirectory: takeDir) else { return false }
            return session.streams.screen?.status == .recording
        }
        #expect(videoRecorded)

        // Emit a wholly pre-origin audio buffer first (9.500 s .. 9.600 s, dropped cleanly),
        // followed by a late straddling audio buffer with non-integer frame offset before 10.000 s
        // (preOriginNS = 9_990_000 ns -> ceil = 480 frames = 10_000_000 ns -> trimmedHostNS = 10_000_010_000 ns).
        screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
            presentationTime: CMTime(value: 9_500_000_000, timescale: 1_000_000_000)
        ))
        let straddlingAudioPTS = CMTime(value: 9_990_010_000, timescale: 1_000_000_000)
        screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
            presentationTime: straddlingAudioPTS
        ))

        // Stop immediately while hostClock is still pinned at 10.000 s; stop() drains the queued
        // straddling buffer before computing safeStopTime and finalizing.
        let finished = try await coordinator.stop()
        #expect(finished.status == .completed)
        #expect(finished.streams.screen?.status == .completed)
        let lastNS = try #require(finished.streams.screen?.timing.lastSampleNanoseconds)
        #expect(lastNS > 10_000_000_000)
        #expect((finished.clock.endNanoseconds ?? 0) >= lastNS)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
    }

    /// Helper scaling a planned `RecordPlan`'s camera/screen dimensions to tiny 64×36 for fast media tests
    /// while exercising `RecordPlanner.plan` -> `RecordPlan.liveCaptureConfiguration` end-to-end.
    private func tinyMediaPlan(
        from settings: RecordPlanSettings,
        screenPixelSize: RecordScreenPixelSize? = nil
    ) throws -> RecordPlan {
        let planned = try RecordPlanner.plan(
            settings,
            camera: settings.cameraDeviceID != nil
                ? RecordCaptureDeviceDescriptor(id: settings.cameraDeviceID!, name: "Synthetic Camera", kind: .camera, isDefault: true, isConnected: true)
                : nil,
            screenPixelSize: screenPixelSize
        )
        let tinyFiles = planned.files.map { file in
            RecordPlannedFile(
                fileName: file.fileName,
                kind: file.kind,
                codec: file.codec,
                width: file.width != nil ? LiveSyncTestSupport.frameWidth : nil,
                height: file.height != nil ? LiveSyncTestSupport.frameHeight : nil,
                frameRate: file.frameRate,
                audioDescription: file.audioDescription,
                estimatedBytesPerMinute: file.estimatedBytesPerMinute
            )
        }
        return RecordPlan(
            name: planned.name,
            sessionFolder: planned.sessionFolder,
            nextTakeNumber: planned.nextTakeNumber,
            takeFolderName: planned.takeFolderName,
            files: tinyFiles,
            estimatedBytesPerMinute: planned.estimatedBytesPerMinute,
            attachments: planned.attachments,
            layoutID: planned.layoutID,
            warnings: planned.warnings,
            settings: planned.settings
        )
    }

    private func deterministicBurstConfig(
        from plan: RecordPlan,
        clockKind: RecordClock.Kind = .syntheticMonotonic,
        operationTimeout: Duration = .seconds(15)
    ) throws -> RecordLiveCaptureConfiguration {
        let live = try plan.liveCaptureConfiguration(
            clockKind: clockKind,
            operationTimeout: operationTimeout
        )
        func withWaitForReady(_ config: RecordCaptureVideoConfig?) -> RecordCaptureVideoConfig? {
            config.map {
                RecordCaptureVideoConfig(
                    width: $0.width,
                    height: $0.height,
                    codec: $0.codec,
                    nominalFrameRate: $0.nominalFrameRate,
                    colorSpace: $0.colorSpace,
                    isVariableFrameRate: $0.isVariableFrameRate,
                    rotationDegrees: $0.rotationDegrees,
                    fileName: $0.fileName,
                    fragmentInterval: $0.fragmentInterval,
                    sourceDevice: $0.sourceDevice,
                    embeddedAudio: $0.embeddedAudio,
                    averageBitRate: $0.averageBitRate,
                    maxKeyFrameIntervalSeconds: $0.maxKeyFrameIntervalSeconds,
                    backpressurePolicy: .waitForReady
                )
            }
        }
        return RecordLiveCaptureConfiguration(
            sessionDirectory: live.sessionDirectory,
            name: live.name,
            id: live.id,
            createdAt: live.createdAt,
            clockKind: live.clockKind,
            createSessionDirectory: live.createSessionDirectory,
            camera: withWaitForReady(live.camera),
            cameraDeviceID: live.cameraDeviceID,
            microphone: live.microphone,
            microphoneDeviceID: live.microphoneDeviceID,
            screen: withWaitForReady(live.screen),
            screenOptions: live.screenOptions,
            permissionPolicy: live.permissionPolicy,
            operationTimeout: live.operationTimeout,
            maxAudioGapDuration: live.maxAudioGapDuration,
            videoBufferCapacity: 128,
            audioBufferCapacity: live.audioBufferCapacity,
            dropOldestVideoFramesWhenFull: false,
            layoutID: live.layoutID,
            attachments: live.attachments,
            copyAttachments: live.copyAttachments
        )
    }

    @Test func cameraAndMicWithoutVoiceWAVEmbedsSyncedNonSilentAudioInCameraMOV() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncCamMicNoWAV")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let bufferDurationSeconds = 4800.0 / 48_000.0 // 0.100 s

        // Subcase A: Camera video starts at +100 ms, microphone starts at +220 ms (post-video audio).
        do {
            let plan = try tinyMediaPlan(from: RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                cameraCodec: .h264,
                sessionsFolder: scratch.appendingPathComponent("PostVideo", isDirectory: true),
                name: "CamMic PostVideo"
            ))
            let config = try deterministicBurstConfig(
                from: plan,
                clockKind: .syntheticMonotonic,
                operationTimeout: .seconds(15)
            )
            #expect(config.microphone == nil)
            #expect(config.microphoneDeviceID == "mic-1")
            #expect(config.camera?.embeddedAudio?.content == .microphone)
            #expect(config.camera?.embeddedAudio?.duplicateOf == nil)

            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 100, timescale: 1))
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: hostClock
            )

            try await coordinator.start(configuration: config)
            let takeDir = try #require(await coordinator.activeTakeDirectory())

            // Emit 10 camera frames starting at 100.100 s @ 30 fps.
            let camStart = CMTime(value: 100_100, timescale: 1000)
            for i in 0..<10 {
                avFactory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (UInt8(60 + i * 16), 110, 190)),
                    presentationTime: camStart + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ))
            }
            // Emit 3 mono 48 kHz tone buffers starting at 100.220 s (+220 ms from origin).
            let micStartOffsetsMs: [Int64] = [220, 320, 420]
            for (idx, offsetMs) in micStartOffsetsMs.enumerated() {
                avFactory.micBackend.emit(.audioBuffer(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 1,
                        frameCount: 4800,
                        startSampleIndex: idx * 4800,
                        frequencyHz: 440,
                        amplitude: 0.35
                    ),
                    presentationTime: CMTime(value: 100_000 + offsetMs, timescale: 1000)
                ))
            }

            hostClock.set(CMTime(value: 100_600, timescale: 1000))
            let finished = try await coordinator.stop()
            #expect(finished.status == .completed)
            #expect(finished.streams.microphone == nil)
            #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("voice.wav").path))

            let cameraStream = try #require(finished.streams.camera)
            #expect(cameraStream.status == .completed)
            #expect(cameraStream.timing.startOffsetNanoseconds == 100_000_000)
            #expect(cameraStream.audio?.content == .microphone)
            #expect(cameraStream.audio?.codec == .aac)
            #expect(cameraStream.audio?.sampleRate == 48_000)
            #expect(cameraStream.audio?.channels == 1)
            #expect(cameraStream.audio?.duplicateOf == nil)

            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.camera]?.isVerifiedPlayable == true)

            let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("camera.mov"), expectAudio: true)
            #expect(decoded.videoFrameCount == 10)
            #expect(decoded.audioSampleCount >= 12_000)
            #expect(decoded.audioPeak > 0.1)

            let cameraStartOffsetSeconds = Double(try #require(cameraStream.timing.startOffsetNanoseconds)) / 1e9
            let firstSegmentStart = try #require(decoded.firstAudioSegmentStartSeconds)
            let firstNonSilent = try #require(decoded.firstNonSilentAudioSeconds)
            #expect(abs((cameraStartOffsetSeconds + firstSegmentStart) - 0.220) <= bufferDurationSeconds)
            #expect(abs((cameraStartOffsetSeconds + firstNonSilent) - 0.220) <= bufferDurationSeconds)
        }

        // Subcase B: Early mic audio arrives at +50 ms BEFORE first camera video at +170 ms.
        do {
            let plan = try tinyMediaPlan(from: RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                cameraCodec: .h264,
                sessionsFolder: scratch.appendingPathComponent("EarlyAudio", isDirectory: true),
                name: "CamMic EarlyAudio"
            ))
            let config = try deterministicBurstConfig(
                from: plan,
                clockKind: .syntheticMonotonic,
                operationTimeout: .seconds(15)
            )
            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 200, timescale: 1))
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: hostClock
            )

            try await coordinator.start(configuration: config)
            let takeDir = try #require(await coordinator.activeTakeDirectory())

            // Emit early mic audio at +50 ms and wait until mic consumer ingests it before camera video.
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(
                    channels: 1,
                    frameCount: 4800,
                    startSampleIndex: 0,
                    frequencyHz: 520,
                    amplitude: 0.35
                ),
                presentationTime: CMTime(value: 200_050, timescale: 1000)
            ))
            let earlyIngested = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
                (await coordinator.clockDriftSnapshot().microphone?.sampleCount ?? 0) >= 1
            }
            #expect(earlyIngested)
            // Brief yield so sink.appendEmbeddedAudio completes inside writer gate before video arrives.
            try await Task.sleep(for: .milliseconds(25))

            // Emit camera frames starting at +170 ms and subsequent mic buffers at +150 ms, +250 ms.
            let camStart = CMTime(value: 200_170, timescale: 1000)
            for i in 0..<8 {
                avFactory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (90, UInt8(70 + i * 18), 200)),
                    presentationTime: camStart + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ))
            }
            for (idx, offsetMs) in [Int64(150), 250].enumerated() {
                avFactory.micBackend.emit(.audioBuffer(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 1,
                        frameCount: 4800,
                        startSampleIndex: (idx + 1) * 4800,
                        frequencyHz: 520,
                        amplitude: 0.35
                    ),
                    presentationTime: CMTime(value: 200_000 + offsetMs, timescale: 1000)
                ))
            }

            hostClock.set(CMTime(value: 200_500, timescale: 1000))
            let finished = try await coordinator.stop()
            #expect(finished.status == .completed)
            #expect(finished.streams.microphone == nil)
            #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("voice.wav").path))

            let cameraStream = try #require(finished.streams.camera)
            #expect(cameraStream.timing.startOffsetNanoseconds == 50_000_000)

            let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("camera.mov"), expectAudio: true)
            #expect(decoded.audioSampleCount >= 12_000)
            #expect(decoded.audioPeak > 0.1)

            let cameraStartOffsetSeconds = Double(try #require(cameraStream.timing.startOffsetNanoseconds)) / 1e9
            let firstSegmentStart = try #require(decoded.firstAudioSegmentStartSeconds)
            let firstNonSilent = try #require(decoded.firstNonSilentAudioSeconds)
            #expect(abs((cameraStartOffsetSeconds + firstSegmentStart) - 0.050) <= bufferDurationSeconds)
            #expect(abs((cameraStartOffsetSeconds + firstNonSilent) - 0.050) <= bufferDurationSeconds)
        }
    }

    @Test func cameraAndMicWithVoiceWAVWritesBothFilesAndRecordsDuplicateOf() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncCamMicWithWAV")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let plan = try tinyMediaPlan(from: RecordPlanSettings(
            cameraDeviceID: "cam-1",
            microphoneDeviceID: "mic-1",
            separateVoiceFile: true,
            cameraCodec: .h264,
            sessionsFolder: scratch,
            name: "CamMic WithWAV"
        ))
        let config = try deterministicBurstConfig(
            from: plan,
            clockKind: .syntheticMonotonic,
            operationTimeout: .seconds(15)
        )
        #expect(config.camera?.embeddedAudio?.duplicateOf == .microphone)
        #expect(config.microphone?.fileName == "voice.wav")

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 300, timescale: 1))
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: hostClock
        )

        try await coordinator.start(configuration: config)
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // Camera starts at +100 ms, mic starts at +160 ms.
        let camStart = CMTime(value: 300_100, timescale: 1000)
        for i in 0..<10 {
            avFactory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (UInt8(40 + i * 20), 130, 90)),
                presentationTime: camStart + CMTime(value: Int64(i), timescale: 30),
                duration: CMTime(value: 1, timescale: 30)
            ))
        }
        for idx in 0..<3 {
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(
                    channels: 1,
                    frameCount: 4800,
                    startSampleIndex: idx * 4800,
                    frequencyHz: 440,
                    amplitude: 0.35
                ),
                presentationTime: CMTime(value: 300_160 + Int64(idx * 100), timescale: 1000)
            ))
        }

        hostClock.set(CMTime(value: 300_600, timescale: 1000))
        let finished = try await coordinator.stop()
        let reloaded = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(reloaded == finished)
        #expect(finished.status == .completed)

        let cameraStream = try #require(finished.streams.camera)
        let micStream = try #require(finished.streams.microphone)
        #expect(cameraStream.fileName == "camera.mov")
        #expect(cameraStream.audio?.content == .microphone)
        #expect(cameraStream.audio?.codec == .aac)
        #expect(cameraStream.audio?.sampleRate == 48_000)
        #expect(cameraStream.audio?.channels == 1)
        #expect(cameraStream.audio?.duplicateOf == .microphone)
        #expect(micStream.fileName == "voice.wav")
        #expect(micStream.timing.startOffsetNanoseconds == 160_000_000)
        #expect(micStream.audio?.duplicateOf == nil)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)

        // Verify camera.mov has non-silent embedded AAC audio aligned with injected mic timestamp.
        let decodedCamera = try await decodeMOV(at: takeDir.appendingPathComponent("camera.mov"), expectAudio: true)
        #expect(decodedCamera.videoFrameCount == 10)
        #expect(decodedCamera.audioSampleCount >= 12_000)
        #expect(decodedCamera.audioPeak > 0.1)
        let cameraStartOffsetSeconds = Double(try #require(cameraStream.timing.startOffsetNanoseconds)) / 1e9
        let firstSegmentStart = try #require(decodedCamera.firstAudioSegmentStartSeconds)
        let firstNonSilent = try #require(decodedCamera.firstNonSilentAudioSeconds)
        #expect(abs((cameraStartOffsetSeconds + firstSegmentStart) - 0.160) <= 0.100)
        #expect(abs((cameraStartOffsetSeconds + firstNonSilent) - 0.160) <= 0.100)

        // Verify voice.wav has non-silent 48 kHz mono PCM matching the 3 injected buffers.
        let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
        #expect(wavFile.fileFormat.sampleRate == 48_000)
        #expect(wavFile.fileFormat.channelCount == 1)
        #expect(wavFile.length == 14_400)
        let readBuf = try #require(AVAudioPCMBuffer(
            pcmFormat: wavFile.processingFormat,
            frameCapacity: AVAudioFrameCount(wavFile.length)
        ))
        try wavFile.read(into: readBuf)
        let wavReading = RecordAudioLevelMeter.measure(readBuf, at: 0)
        #expect(wavReading.peakLinear > 0.25)
    }

    @Test func cameraEmbeddedMicFaultIsolationPreservesSurvivingStreams() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncCamMicFault")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Subcase A: Camera+mic WITH voice.wav; camera disconnects mid-take -> voice.wav survives and completes.
        do {
            let plan = try tinyMediaPlan(from: RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: true,
                cameraCodec: .h264,
                sessionsFolder: scratch.appendingPathComponent("CameraFaults", isDirectory: true),
                name: "CamFault VoiceSurvives"
            ))
            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 400, timescale: 1))
            let faults = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: hostClock
            )
            try await coordinator.start(
                configuration: try deterministicBurstConfig(from: plan, clockKind: .syntheticMonotonic),
                onStreamFault: { kind, interruption in faults.append((kind, interruption)) }
            )
            let takeDir = try #require(await coordinator.activeTakeDirectory())

            for i in 0..<4 {
                avFactory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                    presentationTime: CMTime(value: 400_050 + Int64(i * 33), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30)
                ))
            }
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800),
                presentationTime: CMTime(value: 400_050, timescale: 1000)
            ))
            avFactory.cameraBackend.emit(.fault(
                reason: .deviceDisconnected,
                hostTime: CMTime(value: 400_180, timescale: 1000),
                detail: "Camera unplugged"
            ))

            let camFaulted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
                faults.values.contains { $0.0 == .camera }
            }
            #expect(camFaulted)

            // Emit additional mic samples after camera died; voice.wav must keep recording cleanly.
            for idx in 1..<3 {
                avFactory.micBackend.emit(.audioBuffer(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: idx * 4800),
                    presentationTime: CMTime(value: 400_050 + Int64(idx * 100), timescale: 1000)
                ))
            }

            hostClock.set(CMTime(value: 400_400, timescale: 1000))
            let finished = try await coordinator.stop()
            #expect(finished.status == .interrupted)
            #expect(finished.streams.camera?.status == .interrupted)
            #expect(finished.streams.camera?.writerOutcome == .finalized)
            #expect(finished.streams.microphone?.status == .completed)
            #expect(finished.streams.microphone?.writerOutcome == .finalized)
            #expect(!faults.values.contains { $0.0 == .microphone })

            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.camera]?.isVerifiedPlayable == true)
            #expect(verified[.microphone]?.isVerifiedPlayable == true)
            let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
            #expect(wavFile.length == 14_400)
        }

        // Subcase B: Camera+mic WITHOUT voice.wav; mic disconnects mid-take -> camera.mov survives and completes.
        do {
            let plan = try tinyMediaPlan(from: RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                cameraCodec: .h264,
                sessionsFolder: scratch.appendingPathComponent("MicFaults", isDirectory: true),
                name: "MicFault CamSurvives"
            ))
            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 500, timescale: 1))
            let faults = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: hostClock
            )
            try await coordinator.start(
                configuration: try deterministicBurstConfig(from: plan, clockKind: .syntheticMonotonic),
                onStreamFault: { kind, interruption in faults.append((kind, interruption)) }
            )
            let takeDir = try #require(await coordinator.activeTakeDirectory())

            for i in 0..<4 {
                avFactory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                    presentationTime: CMTime(value: 500_050 + Int64(i * 33), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30)
                ))
            }
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800),
                presentationTime: CMTime(value: 500_050, timescale: 1000)
            ))
            avFactory.micBackend.emit(.fault(
                reason: .deviceDisconnected,
                hostTime: CMTime(value: 500_180, timescale: 1000),
                detail: "Microphone unplugged"
            ))

            let micFaulted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
                faults.values.contains { $0.0 == .microphone }
            }
            #expect(micFaulted)

            // Camera continues receiving frames after mic disconnected.
            for i in 4..<8 {
                avFactory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                    presentationTime: CMTime(value: 500_050 + Int64(i * 33), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30)
                ))
            }

            hostClock.set(CMTime(value: 500_400, timescale: 1000))
            let finished = try await coordinator.stop()
            // Finding #10A: embedded mic disconnect is persisted on camera.embeddedAudioInterruption
            // and marks session.status == .interrupted while camera.mov stays .completed & .playable!
            #expect(finished.status == .interrupted)
            #expect(finished.streams.camera?.status == .completed)
            #expect(finished.streams.camera?.embeddedAudioInterruption?.reason == .deviceDisconnected)
            #expect(finished.streams.microphone == nil)

            let reloaded = try RecordSession.load(fromTakeDirectory: takeDir)
            #expect(reloaded.status == .interrupted)
            #expect(reloaded.streams.camera?.embeddedAudioInterruption?.reason == .deviceDisconnected)

            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.camera]?.isVerifiedPlayable == true)
            let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("camera.mov"), expectAudio: true)
            #expect(decoded.videoFrameCount == 8)
            #expect(decoded.audioPeak > 0.1)
        }

        // Subcase C: Camera+mic WITHOUT voice.wav; camera disconnects mid-take -> mic falls back to
        // standalone voice.wav started at the first post-fault buffer's exact host clock offset.
        do {
            let plan = try tinyMediaPlan(from: RecordPlanSettings(
                cameraDeviceID: "cam-1",
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                cameraCodec: .h264,
                sessionsFolder: scratch.appendingPathComponent("CameraFaultFallbackWAV", isDirectory: true),
                name: "CamFault FallbackWAV"
            ))
            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 550, timescale: 1))
            let faults = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: hostClock
            )
            try await coordinator.start(
                configuration: try deterministicBurstConfig(from: plan, clockKind: .syntheticMonotonic),
                onStreamFault: { kind, interruption in faults.append((kind, interruption)) }
            )
            let takeDir = try #require(await coordinator.activeTakeDirectory())
            #expect(await coordinator.liveStreams() == [.camera, .microphone])

            for i in 0..<4 {
                avFactory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                    presentationTime: CMTime(value: 550_050 + Int64(i * 33), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30)
                ))
            }
            avFactory.micBackend.emit(.audioBuffer(
                buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: 0),
                presentationTime: CMTime(value: 550_050, timescale: 1000)
            ))
            // Wait until camera has recorded frames and mic has ingested the first embedded buffer.
            let preFaultReady = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
                let drift = await coordinator.clockDriftSnapshot()
                return (drift.camera?.sampleCount ?? 0) >= 4 && (drift.microphone?.sampleCount ?? 0) >= 1
            }
            #expect(preFaultReady)

            // Camera disconnects at +200 ms.
            avFactory.cameraBackend.emit(.fault(
                reason: .deviceDisconnected,
                hostTime: CMTime(value: 550_200, timescale: 1000),
                detail: "Camera unplugged"
            ))
            let camFaulted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
                faults.values.contains { $0.0 == .camera }
            }
            #expect(camFaulted)
            #expect(await coordinator.liveStreams() == [.microphone])

            // Emit post-fault mic audio at +250 ms and +350 ms; must fall back to voice.wav with exact +250 ms offset.
            for (idx, offsetMs) in [Int64(250), 350].enumerated() {
                avFactory.micBackend.emit(.audioBuffer(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(
                        channels: 1,
                        frameCount: 4800,
                        startSampleIndex: (idx + 1) * 4800,
                        frequencyHz: 440,
                        amplitude: 0.35
                    ),
                    presentationTime: CMTime(value: 550_000 + offsetMs, timescale: 1000)
                ))
            }

            hostClock.set(CMTime(value: 550_500, timescale: 1000))
            let finished = try await coordinator.stop()
            #expect(await coordinator.liveStreams().isEmpty)
            #expect(finished.status == .interrupted)
            #expect(finished.streams.camera?.status == .interrupted)
            #expect(finished.streams.camera?.writerOutcome == .finalized)
            let micStream = try #require(finished.streams.microphone)
            #expect(micStream.status == .completed)
            #expect(micStream.writerOutcome == .finalized)
            #expect(micStream.fileName == "voice.wav")
            #expect(micStream.timing.startOffsetNanoseconds == 250_000_000)
            #expect(!faults.values.contains { $0.0 == .microphone })

            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.camera]?.isVerifiedPlayable == true)
            #expect(verified[.microphone]?.isVerifiedPlayable == true)

            let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
            #expect(wavFile.length == 9_600)
            let readBuf = try #require(AVAudioPCMBuffer(
                pcmFormat: wavFile.processingFormat,
                frameCapacity: AVAudioFrameCount(wavFile.length)
            ))
            try wavFile.read(into: readBuf)
            #expect(RecordAudioLevelMeter.measure(readBuf, at: 0).peakLinear > 0.25)
        }
    }

    @Test func cuesAttachmentsCopyCollisionAndLiveStreamsLifecycle() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncCuesAttachments")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Create two distinct source files with the SAME basename ("slides.mp4") and one missing file.
        let dirA = scratch.appendingPathComponent("srcA", isDirectory: true)
        let dirB = scratch.appendingPathComponent("srcB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let bgFile = dirA.appendingPathComponent("slides.mp4")
        let contentFile = dirB.appendingPathComponent("slides.mp4")
        let missingFile = scratch.appendingPathComponent("does-not-exist.mov")
        try Data("background-bytes".utf8).write(to: bgFile)
        try Data("content-bytes".utf8).write(to: contentFile)

        let plan = try tinyMediaPlan(from: RecordPlanSettings(
            cameraDeviceID: "cam-1",
            microphoneDeviceID: "mic-1",
            separateVoiceFile: true,
            cameraCodec: .h264,
            backgroundPath: bgFile.path,
            contentPaths: [contentFile.path, missingFile.path],
            copyAttachments: true,
            layoutID: "side-by-side",
            sessionsFolder: scratch.appendingPathComponent("Sessions", isDirectory: true),
            name: "Cues And Attachments"
        ))
        let config = try plan.liveCaptureConfiguration(clockKind: .syntheticMonotonic)

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 800, timescale: 1))
        let faults = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
            hostClock: hostClock
        )

        // addCue must fail before recording starts, and liveStreams must be empty when idle.
        #expect(await coordinator.liveStreams().isEmpty)
        await #expect(throws: RecordCaptureAdapterError.self) {
            _ = try await coordinator.addCue(.mark)
        }

        try await coordinator.start(
            configuration: config,
            onStreamFault: { kind, interruption in faults.append((kind, interruption)) }
        )
        let takeDir = try #require(await coordinator.activeTakeDirectory())
        #expect(await coordinator.liveStreams() == [.camera, .microphone])

        // At start, attachments are referenced in session.json but NOT copied yet.
        let initialSession = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(initialSession.layoutID == "side-by-side")
        #expect(initialSession.attachments.count == 3)
        #expect(initialSession.attachments.allSatisfy { $0.copiedFileName == nil && $0.copyError == nil })
        #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("attachments").path))

        // Emit minimal media samples.
        for i in 0..<3 {
            avFactory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                presentationTime: CMTime(value: 800_050 + Int64(i * 33), timescale: 1000),
                duration: CMTime(value: 1, timescale: 30)
            ))
        }
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800),
            presentationTime: CMTime(value: 800_050, timescale: 1000)
        ))

        // Stamp cues at distinct host clock timestamps.
        hostClock.set(CMTime(value: 800_120, timescale: 1000))
        let cue1 = try await coordinator.addCue(.mark)
        #expect(cue1 == RecordCue(kind: .mark, clockNanoseconds: 800_120_000_000))

        hostClock.set(CMTime(value: 800_240, timescale: 1000))
        let cue2 = try await coordinator.addCue(.layout(number: 4))
        #expect(cue2 == RecordCue(kind: .layout(number: 4), clockNanoseconds: 800_240_000_000))

        hostClock.set(CMTime(value: 800_300, timescale: 1000))
        let cue3 = try await coordinator.addCue(.contentStart(index: 0))
        #expect(cue3 == RecordCue(kind: .contentStart(index: 0), clockNanoseconds: 800_300_000_000))

        // Verify checkpoint already persisted cues on disk before stop().
        let checkpoint = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(checkpoint.cues == [cue1, cue2, cue3])

        // Fault camera, verify liveStreams shrinks to [.microphone], then fault microphone -> empty.
        avFactory.cameraBackend.emit(.fault(
            reason: .deviceDisconnected,
            hostTime: CMTime(value: 800_310, timescale: 1000),
            detail: "Camera lost"
        ))
        let camFaulted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            await coordinator.liveStreams() == [.microphone]
        }
        #expect(camFaulted)

        avFactory.micBackend.emit(.fault(
            reason: .deviceDisconnected,
            hostTime: CMTime(value: 800_320, timescale: 1000),
            detail: "Mic lost"
        ))
        let allFaulted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            await coordinator.liveStreams().isEmpty
        }
        #expect(allFaulted)

        hostClock.set(CMTime(value: 800_400, timescale: 1000))
        let finished = try await coordinator.stop()

        // addCue must throw after stop().
        await #expect(throws: RecordCaptureAdapterError.self) {
            _ = try await coordinator.addCue(.redoFromHere)
        }

        let reloaded = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(reloaded == finished)
        #expect(finished.layoutID == "side-by-side")
        #expect(finished.cues == [cue1, cue2, cue3])
        #expect(finished.attachments.count == 3)

        // Background and content1 collided on "slides.mp4" -> distinct collision-safe names!
        let att0 = finished.attachments[0]
        let att1 = finished.attachments[1]
        let att2 = finished.attachments[2]
        #expect(att0.role == .background && att0.index == 0)
        #expect(att0.copiedFileName == "attachments/slides.mp4")
        #expect(att0.copyError == nil)

        #expect(att1.role == .content && att1.index == 0)
        #expect(att1.copiedFileName == "attachments/slides-2.mp4")
        #expect(att1.copyError == nil)

        // Missing file records copyError without failing the take.
        #expect(att2.role == .content && att2.index == 1)
        #expect(att2.copiedFileName == nil)
        #expect(att2.copyError != nil)

        // Verify copied file contents on disk match original files.
        let copied0 = try Data(contentsOf: takeDir.appendingPathComponent("attachments/slides.mp4"))
        let copied1 = try Data(contentsOf: takeDir.appendingPathComponent("attachments/slides-2.mp4"))
        #expect(copied0 == Data("background-bytes".utf8))
        #expect(copied1 == Data("content-bytes".utf8))
    }

    @Test func micOnlyAndScreenPlusMicWriteVoiceWAVFromRecordPlan() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncMicScreenWAV")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 1. Mic-only from RecordPlan -> voice.wav.
        do {
            let plan = try tinyMediaPlan(from: RecordPlanSettings(
                microphoneDeviceID: "mic-1",
                separateVoiceFile: false,
                sessionsFolder: scratch.appendingPathComponent("MicOnly", isDirectory: true),
                name: "Mic Only"
            ))
            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 600, timescale: 1))
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: LiveSyncTestSupport.SyntheticScreenFactory(),
                hostClock: hostClock
            )
            try await coordinator.start(configuration: try plan.liveCaptureConfiguration(clockKind: .syntheticMonotonic))
            let takeDir = try #require(await coordinator.activeTakeDirectory())

            for idx in 0..<2 {
                avFactory.micBackend.emit(.audioBuffer(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: idx * 4800),
                    presentationTime: CMTime(value: 600_050 + Int64(idx * 100), timescale: 1000)
                ))
            }
            hostClock.set(CMTime(value: 600_300, timescale: 1000))
            let finished = try await coordinator.stop()
            #expect(finished.status == .completed)
            #expect(finished.streams.camera == nil)
            #expect(finished.streams.screen == nil)
            #expect(finished.streams.microphone?.fileName == "voice.wav")
            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.microphone]?.isVerifiedPlayable == true)
        }

        // 2. Screen + mic (separateVoiceFile: false) from RecordPlan -> screen.mov + voice.wav.
        do {
            let plan = try tinyMediaPlan(
                from: RecordPlanSettings(
                    microphoneDeviceID: "mic-1",
                    screen: .display(id: 1),
                    systemAudio: false,
                    separateVoiceFile: false,
                    screenCodec: .h264,
                    sessionsFolder: scratch.appendingPathComponent("ScreenMic", isDirectory: true),
                    name: "Screen Plus Mic"
                ),
                screenPixelSize: RecordScreenPixelSize(width: 64, height: 36)
            )
            let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
            let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
            let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 700, timescale: 1))
            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: LiveSyncTestSupport.StubAuthorizer(),
                avBackendFactory: avFactory,
                screenBackendFactory: screenFactory,
                hostClock: hostClock
            )
            try await coordinator.start(configuration: try plan.liveCaptureConfiguration(clockKind: .syntheticMonotonic))
            let takeDir = try #require(await coordinator.activeTakeDirectory())

            for i in 0..<4 {
                screenFactory.screenBackend.emit(.videoFrame(
                    pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(),
                    presentationTime: CMTime(value: 700_050 + Int64(i * 50), timescale: 1000)
                ))
            }
            for idx in 0..<2 {
                avFactory.micBackend.emit(.audioBuffer(
                    buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: idx * 4800),
                    presentationTime: CMTime(value: 700_050 + Int64(idx * 100), timescale: 1000)
                ))
            }
            hostClock.set(CMTime(value: 700_300, timescale: 1000))
            let finished = try await coordinator.stop()
            #expect(finished.status == .completed)
            #expect(finished.streams.camera == nil)
            #expect(finished.streams.screen?.fileName == "screen.mov")
            #expect(finished.streams.microphone?.fileName == "voice.wav")
            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
            #expect(verified[.screen]?.isVerifiedPlayable == true)
            #expect(verified[.microphone]?.isVerifiedPlayable == true)
        }
    }

    @Test func midTakeAudioFormatAndSampleRateSwitchConvertsCleanlyForMicAndSystemAudio() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncAudioSwitch")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let avFactory = LiveSyncTestSupport.SyntheticAVFactory()
        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 900, timescale: 1))
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: avFactory,
            screenBackendFactory: screenFactory,
            hostClock: hostClock
        )

        try await coordinator.start(configuration: RecordLiveCaptureConfiguration(
            sessionDirectory: scratch.appendingPathComponent("AudioFormatSwitch", isDirectory: true),
            name: "Mid-Take Audio Switch",
            clockKind: .syntheticMonotonic,
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: true,
                audioSampleRate: 48_000,
                audioChannels: 2
            ),
            operationTimeout: .seconds(15)
        ))
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // Emit 6 screen video frames spanning 500 ms.
        for i in 0..<6 {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (UInt8(40 + i * 30), 130, 210)),
                presentationTime: CMTime(value: 900_050 + Int64(i * 100), timescale: 1000)
            ))
        }

        // Microphone switches mid-take: 48 kHz mono -> 16 kHz mono -> 16 kHz stereo -> 48 kHz mono.
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 48_000, channels: 1, frameCount: 4800, frequencyHz: 440, amplitude: 0.35),
            presentationTime: CMTime(value: 900_050, timescale: 1000)
        ))
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 16_000, channels: 1, frameCount: 1600, frequencyHz: 440, amplitude: 0.35),
            presentationTime: CMTime(value: 900_150, timescale: 1000)
        ))
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 16_000, channels: 2, frameCount: 1600, frequencyHz: 440, amplitude: 0.35),
            presentationTime: CMTime(value: 900_250, timescale: 1000)
        ))
        avFactory.micBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 48_000, channels: 1, frameCount: 4800, frequencyHz: 440, amplitude: 0.35),
            presentationTime: CMTime(value: 900_350, timescale: 1000)
        ))

        // Screen system audio switches mid-take: 48 kHz stereo -> 16 kHz mono -> 44.1 kHz stereo -> 48 kHz stereo.
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 48_000, channels: 2, frameCount: 4800, frequencyHz: 520, amplitude: 0.35),
            presentationTime: CMTime(value: 900_050, timescale: 1000)
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 16_000, channels: 1, frameCount: 1600, frequencyHz: 520, amplitude: 0.35),
            presentationTime: CMTime(value: 900_150, timescale: 1000)
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 44_100, channels: 2, frameCount: 4410, frequencyHz: 520, amplitude: 0.35),
            presentationTime: CMTime(value: 900_250, timescale: 1000)
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 48_000, channels: 2, frameCount: 4800, frequencyHz: 520, amplitude: 0.35),
            presentationTime: CMTime(value: 900_350, timescale: 1000)
        ))

        hostClock.set(CMTime(value: 901, timescale: 1))
        let finished = try await coordinator.stop()
        #expect(finished.status == .completed)
        #expect(finished.streams.microphone?.status == .completed)
        #expect(finished.streams.screen?.status == .completed)
        #expect(finished.streams.screen?.embeddedAudioInterruption == nil)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)
        #expect(verified[.screen]?.isVerifiedPlayable == true)

        let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
        #expect(wavFile.fileFormat.sampleRate == 48_000)
        #expect(wavFile.fileFormat.channelCount == 1)
        #expect(wavFile.length >= 18_000)

        let decodedScreen = try await decodeMOV(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(decodedScreen.videoFrameCount == 6)
        #expect(decodedScreen.audioSampleCount >= 16_000)
        #expect(decodedScreen.audioPeak > 0.1)
    }

    @Test func systemAudioWriterFaultInterruptsEmbeddedAudioOnlyWhileScreenVideoKeepsRecording() async throws {
        final class FailingSystemAudioSink: RecordCaptureSampleSink, @unchecked Sendable {
            private let inner: RecordCaptureWriter
            private let lock = NSLock()
            private var audioCalls = 0

            init(config: RecordCaptureConfiguration) throws {
                self.inner = try RecordCaptureWriter.start(configuration: config)
            }

            var takeDirectory: URL { inner.takeDirectory }
            var takeNumber: Int { inner.takeNumber }
            var clock: RecordClock { inner.clock }
            func currentSession() async -> RecordSession { await inner.currentSession() }
            func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {
                try await inner.appendVideo(sample, to: kind)
            }
            func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
                try await inner.appendAudio(sample)
            }
            func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {
                let count = lock.withLock { () -> Int in
                    audioCalls += 1
                    return audioCalls
                }
                if kind == .screen && count >= 2 {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .screen,
                        detail: "Synthetic system audio encoder fault"
                    )
                }
                try await inner.appendEmbeddedAudio(sample, to: kind)
            }
            func interruptStream(_ kind: RecordStreamKind, reason: RecordInterruptionReason, at time: CMTime?, detail: String?) async throws {
                try await inner.interruptStream(kind, reason: reason, at: time, detail: detail)
            }
            func interruptEmbeddedAudio(on stream: RecordStreamKind, reason: RecordInterruptionReason, at hostTime: CMTime?, detail: String?) async throws {
                try await inner.interruptEmbeddedAudio(on: stream, reason: reason, at: hostTime, detail: detail)
            }
            func recordClockDrift(for stream: RecordStreamKind, driftPPM: Double, rateRatio: Double) async {
                await inner.recordClockDrift(for: stream, driftPPM: driftPPM, rateRatio: rateRatio)
            }
            func finish(at stopTime: CMTime?, interruption takeInterruption: RecordInterruption?) async throws -> RecordSession {
                try await inner.finish(at: stopTime, interruption: takeInterruption)
            }
            func abandon() async {
                await inner.abandon()
            }
        }

        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncSysAudioFault")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 950, timescale: 1))
        let faults = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: screenFactory,
            hostClock: hostClock,
            sinkFactory: { cfg in try FailingSystemAudioSink(config: cfg) }
        )

        try await coordinator.start(
            configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("SysAudioFault", isDirectory: true),
                name: "System Audio Fault Isolation",
                clockKind: .syntheticMonotonic,
                screen: RecordCaptureVideoConfig(
                    width: LiveSyncTestSupport.frameWidth,
                    height: LiveSyncTestSupport.frameHeight,
                    codec: .h264,
                    isVariableFrameRate: true,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                ),
                screenOptions: RecordScreenCaptureOptions(
                    target: .display(displayID: 1),
                    capturesSystemAudio: true,
                    audioSampleRate: 48_000,
                    audioChannels: 2
                )
            ),
            onStreamFault: { kind, interruption in faults.append((kind, interruption)) }
        )
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // Emit 3 video frames + 2 audio buffers (2nd audio buffer triggers synthetic fault).
        for i in 0..<3 {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (60, UInt8(80 + i * 30), 200)),
                presentationTime: CMTime(value: 950_050 + Int64(i * 50), timescale: 1000)
            ))
        }
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
            presentationTime: CMTime(value: 950_050, timescale: 1000)
        ))
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(channels: 2, frameCount: 4800),
            presentationTime: CMTime(value: 950_150, timescale: 1000)
        ))

        let audioInterrupted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            (await coordinator.currentSession())?.streams.screen?.embeddedAudioInterruption != nil
        }
        #expect(audioInterrupted)
        #expect(faults.values.isEmpty) // Screen video MUST NOT fault!
        #expect(await coordinator.liveStreams() == [.screen])

        // Emit 3 more screen video frames AFTER system audio failed; screen.mov keeps recording cleanly!
        for i in 3..<6 {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (60, UInt8(80 + i * 30), 200)),
                presentationTime: CMTime(value: 950_050 + Int64(i * 50), timescale: 1000)
            ))
        }

        hostClock.set(CMTime(value: 950_600, timescale: 1000))
        let finished = try await coordinator.stop()
        #expect(finished.status == .interrupted)
        #expect(finished.streams.screen?.status == .completed)
        #expect(finished.streams.screen?.embeddedAudioInterruption?.reason == .writerFailed)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
        let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(decoded.videoFrameCount == 6)
    }

    @Test func staticScreenVFRHeartbeatFlushesPlayableFragmentedMOVOnAbandon() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncStaticHeartbeat")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = SystemRecordCaptureHostClock()
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: screenFactory,
            hostClock: hostClock
        )

        try await coordinator.start(configuration: RecordLiveCaptureConfiguration(
            sessionDirectory: scratch.appendingPathComponent("StaticSlide", isDirectory: true),
            name: "Static Screen Heartbeat",
            clockKind: .hostMonotonic,
            screen: RecordCaptureVideoConfig(
                width: LiveSyncTestSupport.frameWidth,
                height: LiveSyncTestSupport.frameHeight,
                codec: .h264,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            screenOptions: RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                capturesSystemAudio: false
            ),
            operationTimeout: .seconds(15),
            staticScreenHeartbeatInterval: .milliseconds(150)
        ))
        let takeDir = try #require(await coordinator.activeTakeDirectory())
        let movURL = takeDir.appendingPathComponent("screen.mov")

        // Emit ONLY 1 static screen frame right after origin.
        let frame1Time = CMTimeAdd(hostClock.now(), CMTime(value: 10, timescale: 1000))
        screenFactory.screenBackend.emit(.videoFrame(
            pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (80, 160, 220)),
            presentationTime: frame1Time
        ))

        // Wait until the static-screen heartbeat fires and flushes at least one playable moof+mdat fragment to disk.
        let flushed = await LiveSyncTestSupport.waitUntil(timeout: .seconds(3)) {
            let size = (try? FileManager.default.attributesOfItem(atPath: movURL.path)[.size] as? Int64) ?? 0
            return size > 2048
        }
        #expect(flushed)

        // Simulate abrupt termination via cancel() (abandons writer without finalizing session.json).
        await coordinator.cancel()
        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: takeDir,
            reason: .processTerminated
        )
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered[.screen]?.isVerifiedPlayable == true)
    }

    @Test func realWriterEmbeddedAudioFailureIsolatesAudioWhileScreenVideoKeepsRecording() async throws {
        let scratch = try LiveSyncTestSupport.makeTempDirectory(prefix: "LiveSyncRealWriterSysAudioFault")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let screenFactory = LiveSyncTestSupport.SyntheticScreenFactory()
        let hostClock = LiveSyncTestSupport.StubHostClock(CMTime(value: 960, timescale: 1))
        let faults = LiveSyncTestSupport.ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let writerRef = LiveSyncTestSupport.ThreadSafeRecorder<RecordCaptureWriter>()
        // Use a real RecordCaptureWriter directly (no failing wrapper) with bounded 400 ms operationTimeout
        // so embedded audio readiness timeout triggers INSIDE RecordCaptureWriter.appendEmbeddedAudio -> writer.appendAudio
        // while AVAssetWriter itself remains .writing.
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: LiveSyncTestSupport.StubAuthorizer(),
            avBackendFactory: LiveSyncTestSupport.SyntheticAVFactory(),
            screenBackendFactory: screenFactory,
            hostClock: hostClock,
            sinkFactory: { cfg in
                let realWriter = try RecordCaptureWriter.start(configuration: cfg)
                writerRef.append(realWriter)
                return realWriter
            }
        )

        try await coordinator.start(
            configuration: RecordLiveCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("RealWriterAudioFault", isDirectory: true),
                name: "Real Writer Audio Fault Isolation",
                clockKind: .syntheticMonotonic,
                screen: RecordCaptureVideoConfig(
                    width: LiveSyncTestSupport.frameWidth,
                    height: LiveSyncTestSupport.frameHeight,
                    codec: .h264,
                    isVariableFrameRate: true,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                ),
                screenOptions: RecordScreenCaptureOptions(
                    target: .display(displayID: 1),
                    capturesSystemAudio: true,
                    audioSampleRate: 48_000,
                    audioChannels: 2
                ),
                operationTimeout: .milliseconds(400)
            ),
            onStreamFault: { kind, interruption in faults.append((kind, interruption)) }
        )
        let takeDir = try #require(await coordinator.activeTakeDirectory())
        let realWriter = try #require(writerRef.values.first)

        // Emit 3 video frames and 1 valid 48 kHz stereo audio buffer.
        for i in 0..<3 {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (70, UInt8(90 + i * 25), 210)),
                presentationTime: CMTime(value: 960_050 + Int64(i * 50), timescale: 1000)
            ))
        }
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 48_000, channels: 2, frameCount: 4800),
            presentationTime: CMTime(value: 960_050, timescale: 1000)
        ))

        let preFaultReady = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            let drift = await coordinator.clockDriftSnapshot()
            return (drift.screenVideo?.sampleCount ?? 0) >= 3 && (drift.systemAudio?.sampleCount ?? 0) >= 1
        }
        #expect(preFaultReady)
        // Brief yield so the first video frame and first audio buffer complete inside writer gates.
        try await Task.sleep(for: .milliseconds(50))

        // Force embedded audio readiness false so the next appendEmbeddedAudio throws .writerTimedOut
        // INSIDE RecordCaptureWriter.appendEmbeddedAudio -> writer.appendAudio while AVAssetWriter stays .writing!
        realWriter.setEmbeddedAudioReadinessOverrideForTesting { _ in false }
        screenFactory.screenBackend.emit(.audioBuffer(
            buffer: try LiveSyncTestSupport.makeToneBuffer(sampleRate: 48_000, channels: 2, frameCount: 4800),
            presentationTime: CMTime(value: 960_150, timescale: 1000)
        ))

        let audioInterrupted = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            (await coordinator.currentSession())?.streams.screen?.embeddedAudioInterruption != nil
        }
        #expect(audioInterrupted)
        #expect(faults.values.isEmpty)
        #expect(await coordinator.liveStreams() == [.screen])

        // Emit 3 more screen video frames AFTER the real writer embedded-audio failure.
        for i in 3..<6 {
            screenFactory.screenBackend.emit(.videoFrame(
                pixelBuffer: try LiveSyncTestSupport.makePixelBuffer(rgb: (70, UInt8(90 + i * 25), 210)),
                presentationTime: CMTime(value: 960_050 + Int64(i * 50), timescale: 1000)
            ))
        }

        hostClock.set(CMTime(value: 960_600, timescale: 1000))
        let finished = try await coordinator.stop()
        #expect(finished.status == .interrupted)
        #expect(finished.streams.screen?.status == .completed)
        #expect(finished.streams.screen?.writerOutcome == .finalized)
        #expect(finished.streams.screen?.interruption == nil)
        #expect(finished.streams.screen?.embeddedAudioInterruption?.reason == .writerFailed)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
        let decoded = try await decodeMOV(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(decoded.videoFrameCount == 6)
    }

    @Test func audioFormatNormalizerUpsamples8kHzTo48kHzContinuouslyWithoutTruncation() throws {
        let normalizer = try #require(RecordAudioFormatNormalizer(sampleRate: 48_000, channels: 1))

        // 1. Feed 10 consecutive 100 ms 8 kHz mono sine buffers (800 frames each = 8_000 frames total -> ~48_000 @ 48 kHz).
        var totalOutputFrames = 0
        var maxPeak: Float = 0
        var nonEmptyOutputs = 0
        for idx in 0..<10 {
            let input = try LiveSyncTestSupport.makeToneBuffer(
                sampleRate: 8_000,
                channels: 1,
                frameCount: 800,
                startSampleIndex: idx * 800,
                frequencyHz: 440,
                amplitude: 0.4
            )
            let converted = try normalizer.normalize(input)
            #expect(converted.format.sampleRate == 48_000)
            #expect(converted.format.channelCount == 1)
            #expect(converted.frameLength > 0)
            nonEmptyOutputs += 1
            totalOutputFrames += Int(converted.frameLength)
            let reading = RecordAudioLevelMeter.measure(converted, at: 0)
            maxPeak = max(maxPeak, reading.peakLinear)
        }
        #expect(nonEmptyOutputs == 10)
        // 6x upsampling of 8_000 frames = 48_000 frames (allowing minor SRC priming latency).
        #expect(totalOutputFrames >= 47_000)
        #expect(totalOutputFrames <= 48_500)
        #expect(maxPeak > 0.25)

        // 2. Also verify a large 4096-frame 8 kHz buffer (~24_576 frames @ 48 kHz) drains completely without truncation.
        let largeInput = try LiveSyncTestSupport.makeToneBuffer(
            sampleRate: 8_000,
            channels: 1,
            frameCount: 4096,
            startSampleIndex: 8_000,
            frequencyHz: 440,
            amplitude: 0.4
        )
        let largeConverted = try normalizer.normalize(largeInput)
        #expect(largeConverted.format.sampleRate == 48_000)
        #expect(largeConverted.format.channelCount == 1)
        #expect(Int(largeConverted.frameLength) >= 24_000)
        #expect(Int(largeConverted.frameLength) <= 25_000)
        let largeReading = RecordAudioLevelMeter.measure(largeConverted, at: 0)
        #expect(largeReading.peakLinear > 0.25)
    }
}
