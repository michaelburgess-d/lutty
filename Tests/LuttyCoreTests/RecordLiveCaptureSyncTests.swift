import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore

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
            prepareBehavior: (@Sendable () async throws -> Void)? = nil,
            startBehavior: (@Sendable () async throws -> Void)? = nil,
            stopBehavior: (@Sendable () async -> Void)? = nil
        ) {
            self.streamKind = streamKind
            self.resolvedDeviceMetadata = metadata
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

        func makeCameraBackend(deviceID: String?, config: RecordCaptureVideoConfig) throws -> any RecordCaptureStreamBackend {
            lock.withLock { _cameraMakeCount += 1 }
            return cameraBackend
        }

        func makeMicrophoneBackend(deviceID: String?, config: RecordCaptureAudioConfig) throws -> any RecordCaptureStreamBackend {
            lock.withLock { _micMakeCount += 1 }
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
                    video: RecordVideoMetadata(width: cfg.width, height: cfg.height, codec: cfg.codec)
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
                        RecordAudioMetadata(content: emb.content, codec: emb.codec, sampleRate: emb.sampleRate, channels: emb.channels)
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
            if let audioTrack {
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
            if let audioOutput {
                while let sample = audioOutput.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    let numSamples = CMSampleBufferGetNumSamples(sample)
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
                                if v.isFinite, v > audioPeak {
                                    audioPeak = v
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

        // Wait until all 3 streams have checkpointed as .recording and media files have non-zero bytes on disk.
        let readyForCrash = await LiveSyncTestSupport.waitUntil(timeout: .seconds(5)) {
            guard let session = try? RecordSession.load(fromTakeDirectory: takeDir),
                  session.streams.camera?.status == .recording,
                  session.streams.screen?.status == .recording,
                  session.streams.microphone?.status == .recording else {
                return false
            }
            let camSize = (try? FileManager.default.attributesOfItem(atPath: takeDir.appendingPathComponent("camera.mov").path)[.size] as? Int64) ?? 0
            let scrSize = (try? FileManager.default.attributesOfItem(atPath: takeDir.appendingPathComponent("screen.mov").path)[.size] as? Int64) ?? 0
            let wavSize = (try? FileManager.default.attributesOfItem(atPath: takeDir.appendingPathComponent("voice.wav").path)[.size] as? Int64) ?? 0
            return camSize > 0 && scrSize > 0 && wavSize > 0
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
}
