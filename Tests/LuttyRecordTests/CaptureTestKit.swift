import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

/// Stand-ins for the camera, microphone, screen, clock and permissions, so no test opens a real device.
enum CaptureTestKit {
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

        var startCount: Int { lock.withLock { _startCount } }
        var stopCount: Int { lock.withLock { _stopCount } }

        func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
            lock.withLock {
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
        private var _audioPeaks: [Float] = []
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
        var audioCount: Int { lock.withLock { _audioPeaks.count } }
        /// The loudest sample of each buffer that reached the microphone file.
        var audioPeaks: [Float] { lock.withLock { _audioPeaks } }

        func currentSession() async -> RecordSession {
            lock.withLock { session }
        }

        func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {}

        func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
            let peak = RecordAudioLevelMeter.measure(sample.buffer, at: 0).peakLinear
            lock.withLock { _audioPeaks.append(peak) }
        }

        func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {}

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

    static func makeTempDirectory(prefix: String = "LuttyCapture") throws -> URL {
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

    // MARK: - A take from stand-in devices

    static func ms(_ milliseconds: Int64) -> CMTime {
        CMTime(value: milliseconds, timescale: 1000)
    }

    static let microphoneConfig = RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
    static let systemAudioConfig = RecordCaptureEmbeddedAudioConfig(content: .systemAudio)
    static let embeddedVoiceConfig = RecordCaptureEmbeddedAudioConfig(content: .microphone, channels: 1)

    static func cameraConfig(embeddedAudio: RecordCaptureEmbeddedAudioConfig? = nil) -> RecordCaptureVideoConfig {
        RecordCaptureVideoConfig(
            width: frameWidth,
            height: frameHeight,
            nominalFrameRate: 30,
            fragmentInterval: CMTime(value: 1, timescale: 10),
            embeddedAudio: embeddedAudio
        )
    }

    static func screenConfig(embeddedAudio: RecordCaptureEmbeddedAudioConfig? = nil) -> RecordCaptureVideoConfig {
        RecordCaptureVideoConfig(
            width: frameWidth,
            height: frameHeight,
            colorSpace: .sRGB,
            isVariableFrameRate: true,
            fragmentInterval: CMTime(value: 1, timescale: 10),
            embeddedAudio: embeddedAudio
        )
    }

    static func takeConfiguration(
        in directory: URL,
        name: String = "Take",
        clockKind: RecordClock.Kind = .syntheticMonotonic,
        camera: RecordCaptureVideoConfig? = nil,
        microphone: RecordCaptureAudioConfig? = nil,
        screen: RecordCaptureVideoConfig? = nil,
        capturesSystemAudio: Bool = true,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(15),
        maxAudioGapDuration: Duration = .seconds(5),
        staticScreenHeartbeatInterval: Duration? = nil
    ) -> RecordLiveCaptureConfiguration {
        RecordLiveCaptureConfiguration(
            sessionDirectory: directory,
            name: name,
            clockKind: clockKind,
            camera: camera,
            microphone: microphone,
            screen: screen,
            screenOptions: screen.map { _ in
                RecordScreenCaptureOptions(target: .display(displayID: 1), capturesSystemAudio: capturesSystemAudio)
            },
            permissionPolicy: permissionPolicy,
            operationTimeout: operationTimeout,
            maxAudioGapDuration: maxAudioGapDuration,
            staticScreenHeartbeatInterval: staticScreenHeartbeatInterval
        )
    }

    /// Passes everything on to another sink, counting what it has finished writing.
    /// `beforeVideo` can hold a frame up.
    final class WatchedSink: RecordCaptureSampleSink, @unchecked Sendable {
        let inner: any RecordCaptureSampleSink
        private let beforeVideo: (@Sendable (RecordStreamKind) async -> Void)?
        private let lock = NSLock()
        private var _videoWritten = 0
        private var _embeddedAudioWritten = 0

        init(
            _ inner: any RecordCaptureSampleSink,
            beforeVideo: (@Sendable (RecordStreamKind) async -> Void)? = nil
        ) {
            self.inner = inner
            self.beforeVideo = beforeVideo
        }

        var videoWritten: Int { lock.withLock { _videoWritten } }
        var embeddedAudioWritten: Int { lock.withLock { _embeddedAudioWritten } }

        var takeDirectory: URL { inner.takeDirectory }
        var takeNumber: Int { inner.takeNumber }
        var clock: RecordClock { inner.clock }
        func currentSession() async -> RecordSession { await inner.currentSession() }

        func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {
            await beforeVideo?(kind)
            try await inner.appendVideo(sample, to: kind)
            lock.withLock { _videoWritten += 1 }
        }

        func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
            try await inner.appendAudio(sample)
        }

        func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {
            try await inner.appendEmbeddedAudio(sample, to: kind)
            lock.withLock { _embeddedAudioWritten += 1 }
        }

        func enableStandaloneMicrophone(_ config: RecordCaptureAudioConfig) async throws {
            try await inner.enableStandaloneMicrophone(config)
        }

        func appendCue(_ cue: RecordCue) async throws { try await inner.appendCue(cue) }

        func updateAttachments(_ attachments: [RecordSessionAttachment]) async throws {
            try await inner.updateAttachments(attachments)
        }

        func setPointerLogFileName(_ fileName: String?) async throws {
            try await inner.setPointerLogFileName(fileName)
        }

        func interruptStream(
            _ kind: RecordStreamKind, reason: RecordInterruptionReason, at time: CMTime?, detail: String?
        ) async throws {
            try await inner.interruptStream(kind, reason: reason, at: time, detail: detail)
        }

        func interruptEmbeddedAudio(
            on stream: RecordStreamKind, reason: RecordInterruptionReason, at hostTime: CMTime?, detail: String?
        ) async throws {
            try await inner.interruptEmbeddedAudio(on: stream, reason: reason, at: hostTime, detail: detail)
        }

        func recordClockDrift(for stream: RecordStreamKind, driftPPM: Double, rateRatio: Double) async {
            await inner.recordClockDrift(for: stream, driftPPM: driftPPM, rateRatio: rateRatio)
        }

        func finish(at stopTime: CMTime?, interruption: RecordInterruption?) async throws -> RecordSession {
            try await inner.finish(at: stopTime, interruption: interruption)
        }

        func abandon() async { await inner.abandon() }
    }

    /// The coordinator the app and the command line record with, fed by stand-in devices.
    /// Times are in milliseconds on the clock all the devices share.
    final class Studio: Sendable {
        let av: SyntheticAVFactory
        let screenFactory: SyntheticScreenFactory
        let clock: StubHostClock
        let coordinator: RecordLiveCaptureCoordinator
        let faults = ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        /// The sinks made for takes kept in memory.
        let memorySinks = ThreadSafeRecorder<RecordingStubSink>()

        var cameraDevice: SyntheticStreamBackend { av.cameraBackend }
        var micDevice: SyntheticStreamBackend { av.micBackend }
        var screenDevice: SyntheticStreamBackend { screenFactory.screenBackend }

        /// With no `sinkFactory`, takes are written to disk by the real writer, unless `inMemory`.
        init(
            at milliseconds: Int64,
            authorizer: StubAuthorizer = StubAuthorizer(),
            camera: SyntheticStreamBackend? = nil,
            mic: SyntheticStreamBackend? = nil,
            screen: SyntheticStreamBackend? = nil,
            inMemory: Bool = false,
            sinkFactory: (@Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink)? = nil
        ) {
            let defaults = SyntheticAVFactory()
            av = SyntheticAVFactory(
                cameraBackend: camera ?? defaults.cameraBackend,
                micBackend: mic ?? defaults.micBackend
            )
            screenFactory = screen.map { SyntheticScreenFactory(screenBackend: $0) } ?? SyntheticScreenFactory()
            clock = StubHostClock(ms(milliseconds))
            let memorySinks = memorySinks
            let makeMemorySink: @Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink = { config in
                let sink = try RecordingStubSink(config: config)
                memorySinks.append(sink)
                return sink
            }
            coordinator = RecordLiveCaptureCoordinator(
                authorizer: authorizer,
                avBackendFactory: av,
                screenBackendFactory: screenFactory,
                hostClock: clock,
                sinkFactory: inMemory ? makeMemorySink : sinkFactory
            )
        }

        /// Starts the take and returns its folder.
        @discardableResult
        func start(_ configuration: RecordLiveCaptureConfiguration) async throws -> URL {
            let faults = faults
            try await coordinator.start(
                configuration: configuration,
                onStreamFault: { faults.append(($0, $1)) }
            )
            return try #require(await coordinator.activeTakeDirectory())
        }

        func stop(at milliseconds: Int64) async throws -> RecordSession {
            clock.set(ms(milliseconds))
            return try await coordinator.stop()
        }

        /// Sends camera frames at 30 fps.
        func sendCamera(
            at milliseconds: Int64, frames: Int = 1, clockMapper: (any RecordCaptureClockMapping)? = nil
        ) throws {
            for frame in 0..<frames {
                cameraDevice.emit(.videoFrame(
                    pixelBuffer: try makePixelBuffer(rgb: (UInt8(50 + frame * 16 % 200), 120, 180)),
                    presentationTime: ms(milliseconds) + CMTime(value: Int64(frame), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30),
                    clockMapper: clockMapper
                ))
            }
        }

        /// Sends one screen frame at each time.
        func sendScreen(at milliseconds: [Int64]) throws {
            for (index, time) in milliseconds.enumerated() {
                screenDevice.emit(.videoFrame(
                    pixelBuffer: try makePixelBuffer(rgb: (40, UInt8(60 + index * 10 % 190), 210)),
                    presentationTime: ms(time)
                ))
            }
        }

        /// Sends 100 ms of tone at each time.
        func sendVoice(at milliseconds: [Int64], clockMapper: (any RecordCaptureClockMapping)? = nil) throws {
            for (index, time) in milliseconds.enumerated() {
                micDevice.emit(.audioBuffer(
                    buffer: try makeToneBuffer(
                        channels: 1, frameCount: 4800, startSampleIndex: index * 4800, amplitude: 0.4
                    ),
                    presentationTime: ms(time),
                    clockMapper: clockMapper
                ))
            }
        }

        /// Sends 100 ms of tone at each time.
        func sendSystemAudio(at milliseconds: [Int64]) throws {
            for (index, time) in milliseconds.enumerated() {
                screenDevice.emit(.audioBuffer(
                    buffer: try makeToneBuffer(
                        channels: 2, frameCount: 4800, startSampleIndex: index * 4800, frequencyHz: 660
                    ),
                    presentationTime: ms(time)
                ))
            }
        }

        func waitForFault(_ kind: RecordStreamKind) async -> Bool {
            let faults = faults
            return await waitUntil { faults.values.contains { $0.0 == kind } }
        }
    }

    /// Reads the first channel of a sound file.
    static func readSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let capacity = AVAudioFrameCount(file.length)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity))
        var samples: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: capacity)
            try #require(buffer.frameLength > 0, "Stopped at \(file.framePosition) of \(file.length) frames")
            let data = try #require(buffer.floatChannelData?[0])
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        }
        return samples
    }

    /// True once nothing holds the take's lock, so another process could open it.
    static func isUnlocked(_ takeDirectory: URL) -> Bool {
        guard let owner = try? RecordTakeOwner.openExisting(at: takeDirectory) else { return false }
        owner.close()
        return true
    }

    /// Wraps sound in a sample buffer, as the capture frameworks deliver it.
    static func makeSampleBuffer(
        from buffer: AVAudioPCMBuffer,
        at time: CMTime,
        formatDescription: CMAudioFormatDescription? = nil
    ) throws -> CMSampleBuffer {
        var description = formatDescription
        if description == nil {
            var asbd = buffer.format.streamDescription.pointee
            try #require(CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
            ) == noErr)
        }
        var sampleBuffer: CMSampleBuffer?
        try #require(CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: try #require(description), sampleCount: Int(buffer.frameLength),
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sampleBuffer
        ) == noErr)
        let sample = try #require(sampleBuffer)
        try #require(CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, bufferList: buffer.audioBufferList
        ) == noErr)
        return sample
    }

    struct DecodedMovie: Sendable {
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

    /// Reads a movie back with the system's own reader, frame by frame.
    static func decodeMovie(
        at url: URL,
        expectAudio: Bool = false,
        timeout: Duration = .seconds(15)
    ) async throws -> DecodedMovie {
        try await RecordCaptureWriter.withOperationTimeout(timeout, operationName: "testDecodeMovie") {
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

            return DecodedMovie(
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
}
