import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Sample Sink & Stream Backend Seams

/// Abstract sink receiving host-clock-mapped video/audio samples and lifecycle transitions.
public protocol RecordCaptureSampleSink: AnyObject, Sendable {
    var takeDirectory: URL { get }
    var takeNumber: Int { get }
    var clock: RecordClock { get }
    func currentSession() async -> RecordSession
    func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws
    func appendAudio(_ sample: RecordCaptureAudioSample) async throws
    func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws
    func enableStandaloneMicrophone(_ config: RecordCaptureAudioConfig) async throws
    func appendCue(_ cue: RecordCue) async throws
    func updateAttachments(_ attachments: [RecordSessionAttachment]) async throws
    func interruptStream(
        _ kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        at time: CMTime?,
        detail: String?
    ) async throws
    @discardableResult
    func finish(
        at stopTime: CMTime?,
        interruption takeInterruption: RecordInterruption?
    ) async throws -> RecordSession
    func abandon() async
}

public extension RecordCaptureSampleSink {
    func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {
        throw RecordCaptureWriterError.invalidSample(
            stream: kind,
            detail: "Embedded audio is not supported by this capture sample sink."
        )
    }

    func enableStandaloneMicrophone(_ config: RecordCaptureAudioConfig) async throws {
        throw RecordCaptureWriterError.streamNotConfigured(.microphone)
    }

    func appendCue(_ cue: RecordCue) async throws {}

    func updateAttachments(_ attachments: [RecordSessionAttachment]) async throws {}

    func interruptStream(
        _ kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        at time: CMTime? = nil,
        detail: String? = nil
    ) async throws {
        try await interruptStream(kind, reason: reason, at: time, detail: detail)
    }

    @discardableResult
    func finish(
        at stopTime: CMTime? = nil,
        interruption takeInterruption: RecordInterruption? = nil
    ) async throws -> RecordSession {
        try await finish(at: stopTime, interruption: takeInterruption)
    }
}

extension RecordCaptureWriter: RecordCaptureSampleSink {}

/// Events emitted by a camera or microphone capture stream backend.
public enum RecordCaptureStreamEvent: @unchecked Sendable {
    case videoFrame(
        pixelBuffer: CVPixelBuffer,
        presentationTime: CMTime,
        duration: CMTime? = nil,
        clockMapper: (any RecordCaptureClockMapping)? = nil
    )
    case audioBuffer(
        buffer: AVAudioPCMBuffer,
        presentationTime: CMTime,
        clockMapper: (any RecordCaptureClockMapping)? = nil
    )
    case fault(
        reason: RecordInterruptionReason,
        hostTime: CMTime? = nil,
        detail: String? = nil
    )
}

/// Lifecycle seam for a single camera or microphone capture stream backend.
public protocol RecordCaptureStreamBackend: AnyObject, Sendable {
    var streamKind: RecordStreamKind { get }
    var resolvedDeviceMetadata: RecordDeviceMetadata? { get }
    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws
    func start() async throws
    func stop() async
}

/// Factory creating camera and microphone capture stream backends.
public protocol RecordCaptureBackendFactory: Sendable {
    func makeCameraBackend(
        deviceID: String?,
        config: RecordCaptureVideoConfig
    ) throws -> any RecordCaptureStreamBackend

    func makeMicrophoneBackend(
        deviceID: String?,
        config: RecordCaptureAudioConfig
    ) throws -> any RecordCaptureStreamBackend
}

/// Live AVFoundation backend factory producing isolated per-stream `AVCaptureSession` backends.
public struct SystemRecordCaptureBackendFactory: RecordCaptureBackendFactory {
    private let hostClock: any RecordCaptureHostClock

    public init(hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock()) {
        self.hostClock = hostClock
    }

    public func makeCameraBackend(
        deviceID: String?,
        config: RecordCaptureVideoConfig
    ) throws -> any RecordCaptureStreamBackend {
        AVFoundationCameraCaptureBackend(deviceID: deviceID, config: config, hostClock: hostClock)
    }

    public func makeMicrophoneBackend(
        deviceID: String?,
        config: RecordCaptureAudioConfig
    ) throws -> any RecordCaptureStreamBackend {
        AVFoundationMicrophoneCaptureBackend(deviceID: deviceID, config: config, hostClock: hostClock)
    }
}

// MARK: - Adapter Configuration

/// Configuration for an active camera and/or microphone capture take.
public struct RecordAVCaptureConfiguration: Equatable, Sendable {
    public let sessionDirectory: URL
    public let name: String
    public let id: UUID
    public let createdAt: Date?
    public let clockKind: RecordClock.Kind
    public let createSessionDirectory: Bool
    public let camera: RecordCaptureVideoConfig?
    public let cameraDeviceID: String?
    public let microphone: RecordCaptureAudioConfig?
    public let microphoneDeviceID: String?
    public let permissionPolicy: RecordCapturePermissionPolicy
    public let operationTimeout: Duration
    public let maxAudioGapDuration: Duration
    public let videoBufferCapacity: Int
    public let audioBufferCapacity: Int

    public init(
        sessionDirectory: URL,
        name: String,
        id: UUID = UUID(),
        createdAt: Date? = nil,
        clockKind: RecordClock.Kind = .hostMonotonic,
        createSessionDirectory: Bool = true,
        camera: RecordCaptureVideoConfig? = nil,
        cameraDeviceID: String? = nil,
        microphone: RecordCaptureAudioConfig? = nil,
        microphoneDeviceID: String? = nil,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(15),
        maxAudioGapDuration: Duration = .seconds(5),
        videoBufferCapacity: Int = 128,
        audioBufferCapacity: Int = 256
    ) {
        self.sessionDirectory = sessionDirectory
        self.name = name
        self.id = id
        self.createdAt = createdAt
        self.clockKind = clockKind
        self.createSessionDirectory = createSessionDirectory
        self.camera = camera
        self.cameraDeviceID = cameraDeviceID
        self.microphone = microphone
        self.microphoneDeviceID = microphoneDeviceID
        self.permissionPolicy = permissionPolicy
        self.operationTimeout = operationTimeout
        self.maxAudioGapDuration = maxAudioGapDuration
        self.videoBufferCapacity = videoBufferCapacity
        self.audioBufferCapacity = audioBufferCapacity
    }
}

/// Configuration for file-free microphone audio level monitoring.
public struct RecordAVMonitorConfiguration: Equatable, Sendable {
    public let microphone: RecordCaptureAudioConfig
    public let microphoneDeviceID: String?
    public let permissionPolicy: RecordCapturePermissionPolicy
    public let operationTimeout: Duration
    public let audioBufferCapacity: Int

    public init(
        microphone: RecordCaptureAudioConfig,
        microphoneDeviceID: String? = nil,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(15),
        audioBufferCapacity: Int = 256
    ) {
        self.microphone = microphone
        self.microphoneDeviceID = microphoneDeviceID
        self.permissionPolicy = permissionPolicy
        self.operationTimeout = operationTimeout
        self.audioBufferCapacity = audioBufferCapacity
    }
}

// MARK: - Capture Controller

/// Orchestrates permission-gated camera and microphone capture backends, clock normalization,
/// audio level metering, bounded silence-fill for PCM gaps/drift, fault isolation, and clean teardown.
public final class RecordAVCaptureController: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case recording
        case monitoring
        case finished
        case cancelled
    }

    private struct StreamPipeline {
        let kind: RecordStreamKind
        let backend: any RecordCaptureStreamBackend
        let gate: StreamEventGate
        let consumerTask: Task<Void, Never>
    }

    private struct ActiveRecording {
        let sink: any RecordCaptureSampleSink
        let operationTimeout: Duration
        let pipelines: [StreamPipeline]
        let meterContinuation: AsyncStream<RecordAudioMeterReading>.Continuation?
        let meterTask: Task<Void, Never>?
        let maxObservedSampleNS: AtomicMaxInt64
    }

    private struct ActiveMonitoring {
        let operationTimeout: Duration
        let pipeline: StreamPipeline
        let meterContinuation: AsyncStream<RecordAudioMeterReading>.Continuation?
        let meterTask: Task<Void, Never>?
    }

    private let authorizer: any RecordCapturePermissionAuthorizer
    private let backendFactory: any RecordCaptureBackendFactory
    private let hostClock: any RecordCaptureHostClock
    private let sinkFactory: @Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink
    private let gate = AsyncSerialGate()

    private var lifecycle: State = .idle
    private var activeRecording: ActiveRecording?
    private var activeMonitoring: ActiveMonitoring?
    private var cachedFinalSession: RecordSession?

    public init(
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        backendFactory: any RecordCaptureBackendFactory = SystemRecordCaptureBackendFactory(),
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock(),
        sinkFactory: (@Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink)? = nil
    ) {
        self.authorizer = authorizer
        self.backendFactory = backendFactory
        self.hostClock = hostClock
        self.sinkFactory = sinkFactory ?? { config in
            try RecordCaptureWriter.start(configuration: config)
        }
    }

    deinit {
        let recording = activeRecording
        let monitoring = activeMonitoring
        activeRecording = nil
        activeMonitoring = nil

        if let recording {
            var backendsToStop: [(RecordStreamKind, any RecordCaptureStreamBackend)] = []
            for pipeline in recording.pipelines {
                pipeline.gate.closeNormally()
                pipeline.consumerTask.cancel()
                if !pipeline.gate.hasFaultStopInitiated {
                    backendsToStop.append((pipeline.kind, pipeline.backend))
                }
            }
            recording.meterContinuation?.finish()
            recording.meterTask?.cancel()

            let sink = recording.sink
            let timeout = recording.operationTimeout
            let backends = backendsToStop
            Task.detached {
                for (kind, backend) in backends {
                    _ = await RecordAVCaptureController.runBoundedCleanup(
                        timeout,
                        operationName: "deinitStopBackend",
                        stream: kind
                    ) {
                        await backend.stop()
                    }
                }
                await sink.abandon()
            }
        }

        if let monitoring {
            monitoring.pipeline.gate.closeNormally()
            monitoring.pipeline.consumerTask.cancel()
            monitoring.meterContinuation?.finish()
            monitoring.meterTask?.cancel()

            if !monitoring.pipeline.gate.hasFaultStopInitiated {
                let backend = monitoring.pipeline.backend
                let timeout = monitoring.operationTimeout
                Task.detached {
                    _ = await RecordAVCaptureController.runBoundedCleanup(
                        timeout,
                        operationName: "deinitStopMonitorBackend",
                        stream: .microphone
                    ) {
                        await backend.stop()
                    }
                }
            }
        }
    }

    public func currentState() async -> State {
        await gate.withLock {
            self.lifecycle
        }
    }

    public func currentSession() async -> RecordSession? {
        await gate.withLock {
            if let recording = self.activeRecording {
                return await recording.sink.currentSession()
            }
            return self.cachedFinalSession
        }
    }

    public func activeTakeDirectory() async -> URL? {
        await gate.withLock {
            self.activeRecording?.sink.takeDirectory
        }
    }

    /// Gates permissions, prepares and starts camera/microphone backends, opens the capture sink,
    /// and begins serialized per-stream ingestion.
    public func start(
        configuration: RecordAVCaptureConfiguration,
        onAudioLevel: (@Sendable (RecordAudioMeterReading) -> Void)? = nil,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)? = nil
    ) async throws {
        try await gate.withLock {
            guard self.lifecycle == .idle else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot start capture while controller is in state '\(self.lifecycle)'."
                )
            }
            let maxAudioGapNS = try Self.validateCaptureConfiguration(configuration)

            var requiredStreams: [RecordStreamKind] = []
            if configuration.camera != nil { requiredStreams.append(.camera) }
            if configuration.microphone != nil { requiredStreams.append(.microphone) }

            // Strict permission gating BEFORE backend creation, prepare, or sink/take creation.
            try await self.ensurePermissions(for: requiredStreams, policy: configuration.permissionPolicy)

            var cameraBackend: (any RecordCaptureStreamBackend)?
            var micBackend: (any RecordCaptureStreamBackend)?
            var cameraGate: StreamEventGate?
            var cameraStream: AsyncStream<RecordCaptureStreamEvent>?
            var micGate: StreamEventGate?
            var micStream: AsyncStream<RecordCaptureStreamEvent>?
            var preparedBackends: [any RecordCaptureStreamBackend] = []
            var createdSink: (any RecordCaptureSampleSink)?

            do {
                if let cameraConfig = configuration.camera {
                    cameraBackend = try self.backendFactory.makeCameraBackend(
                        deviceID: configuration.cameraDeviceID,
                        config: cameraConfig
                    )
                }
                if let micConfig = configuration.microphone {
                    micBackend = try self.backendFactory.makeMicrophoneBackend(
                        deviceID: configuration.microphoneDeviceID,
                        config: micConfig
                    )
                }

                if let backend = cameraBackend {
                    let (stream, continuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: .bufferingOldest(configuration.videoBufferCapacity)
                    )
                    let eventGate = StreamEventGate(continuation: continuation)
                    cameraStream = stream
                    cameraGate = eventGate
                    try await Self.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "prepareBackend",
                        stream: .camera
                    ) {
                        try await backend.prepare { event in
                            eventGate.handle(event)
                        }
                    }
                    preparedBackends.append(backend)
                }

                if let backend = micBackend {
                    let (stream, continuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: .bufferingOldest(configuration.audioBufferCapacity)
                    )
                    let eventGate = StreamEventGate(continuation: continuation)
                    micStream = stream
                    micGate = eventGate
                    try await Self.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "prepareBackend",
                        stream: .microphone
                    ) {
                        try await backend.prepare { event in
                            eventGate.handle(event)
                        }
                    }
                    preparedBackends.append(backend)
                }

                let resolvedCameraConfig = configuration.camera.map { config -> RecordCaptureVideoConfig in
                    let metadata = cameraBackend?.resolvedDeviceMetadata ?? config.sourceDevice
                    return RecordCaptureVideoConfig(
                        width: config.width,
                        height: config.height,
                        codec: config.codec,
                        nominalFrameRate: config.nominalFrameRate,
                        colorSpace: config.colorSpace,
                        isVariableFrameRate: config.isVariableFrameRate,
                        rotationDegrees: config.rotationDegrees,
                        fileName: config.fileName,
                        fragmentInterval: config.fragmentInterval,
                        sourceDevice: metadata
                    )
                }
                let resolvedMicConfig = configuration.microphone.map { config -> RecordCaptureAudioConfig in
                    let metadata = micBackend?.resolvedDeviceMetadata ?? config.sourceDevice
                    return RecordCaptureAudioConfig(
                        sampleRate: config.sampleRate,
                        channels: config.channels,
                        fileName: config.fileName,
                        sourceDevice: metadata
                    )
                }

                let originTime = self.hostClock.now()
                do {
                    _ = try RecordClock.normalizeHostTimestamp(originTime)
                } catch {
                    throw RecordCaptureAdapterError.invalidTimestamp(
                        "Host clock returned an invalid origin timestamp: \(error.localizedDescription)"
                    )
                }

                let writerConfig = RecordCaptureConfiguration(
                    sessionDirectory: configuration.sessionDirectory,
                    name: configuration.name,
                    id: configuration.id,
                    createdAt: configuration.createdAt,
                    clockKind: configuration.clockKind,
                    originTime: originTime,
                    createSessionDirectory: configuration.createSessionDirectory,
                    camera: resolvedCameraConfig,
                    screen: nil,
                    microphone: resolvedMicConfig,
                    operationTimeout: configuration.operationTimeout
                )

                let sink = try self.sinkFactory(writerConfig)
                createdSink = sink

                if let backend = cameraBackend {
                    try await Self.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "startBackend",
                        stream: .camera
                    ) {
                        try await backend.start()
                    }
                }
                if let backend = micBackend {
                    try await Self.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "startBackend",
                        stream: .microphone
                    ) {
                        try await backend.start()
                    }
                }

                // Set up dedicated bounded meter dispatch task so callbacks never block audio writes.
                let meterContinuation: AsyncStream<RecordAudioMeterReading>.Continuation?
                let meterTask: Task<Void, Never>?
                if let onAudioLevel, micBackend != nil {
                    let (meterStream, continuation) = AsyncStream<RecordAudioMeterReading>.makeStream(
                        bufferingPolicy: .bufferingNewest(64)
                    )
                    meterContinuation = continuation
                    meterTask = Task {
                        for await reading in meterStream {
                            onAudioLevel(reading)
                        }
                    }
                } else {
                    meterContinuation = nil
                    meterTask = nil
                }

                let maxObservedSampleNS = AtomicMaxInt64()
                var pipelines: [StreamPipeline] = []

                if let backend = cameraBackend, let stream = cameraStream, let eventGate = cameraGate {
                    let consumer = Self.launchVideoConsumer(
                        stream: stream,
                        eventGate: eventGate,
                        backend: backend,
                        sink: sink,
                        operationTimeout: configuration.operationTimeout,
                        maxObservedSampleNS: maxObservedSampleNS,
                        onStreamFault: onStreamFault
                    )
                    pipelines.append(StreamPipeline(
                        kind: .camera,
                        backend: backend,
                        gate: eventGate,
                        consumerTask: consumer
                    ))
                }

                if let backend = micBackend,
                   let stream = micStream,
                   let eventGate = micGate,
                   let micConfig = resolvedMicConfig {
                    let consumer = Self.launchAudioConsumer(
                        stream: stream,
                        eventGate: eventGate,
                        backend: backend,
                        audioConfig: micConfig,
                        sink: sink,
                        operationTimeout: configuration.operationTimeout,
                        maxAudioGapNanoseconds: maxAudioGapNS,
                        maxObservedSampleNS: maxObservedSampleNS,
                        meterContinuation: meterContinuation,
                        onStreamFault: onStreamFault
                    )
                    pipelines.append(StreamPipeline(
                        kind: .microphone,
                        backend: backend,
                        gate: eventGate,
                        consumerTask: consumer
                    ))
                }

                self.activeRecording = ActiveRecording(
                    sink: sink,
                    operationTimeout: configuration.operationTimeout,
                    pipelines: pipelines,
                    meterContinuation: meterContinuation,
                    meterTask: meterTask,
                    maxObservedSampleNS: maxObservedSampleNS
                )
                self.lifecycle = .recording
            } catch {
                // Roll back cleanly even if parent task was cancelled mid-start.
                cameraGate?.closeNormally()
                micGate?.closeNormally()
                for backend in preparedBackends.reversed() {
                    _ = await Self.runBoundedCleanup(
                        configuration.operationTimeout,
                        operationName: "rollbackStopBackend",
                        stream: backend.streamKind
                    ) {
                        await backend.stop()
                    }
                }
                if let createdSink {
                    await Task { await createdSink.abandon() }.value
                }
                self.activeRecording = nil
                self.lifecycle = .idle
                throw error
            }
        }
    }

    /// Starts file-free microphone monitoring delivering meter readings via `onAudioLevel`.
    public func startMonitoring(
        configuration: RecordAVMonitorConfiguration,
        onAudioLevel: (@Sendable (RecordAudioMeterReading) -> Void)? = nil,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)? = nil
    ) async throws {
        try await gate.withLock {
            guard self.lifecycle == .idle else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot start monitoring while controller is in state '\(self.lifecycle)'."
                )
            }
            try Self.validateMonitorConfiguration(configuration)
            try await self.ensurePermissions(for: [.microphone], policy: configuration.permissionPolicy)

            let backend = try self.backendFactory.makeMicrophoneBackend(
                deviceID: configuration.microphoneDeviceID,
                config: configuration.microphone
            )
            let (stream, continuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                bufferingPolicy: .bufferingOldest(configuration.audioBufferCapacity)
            )
            let eventGate = StreamEventGate(continuation: continuation)
            var prepared = false

            do {
                try await Self.runBoundedOperation(
                    configuration.operationTimeout,
                    operationName: "prepareMonitorBackend",
                    stream: .microphone
                ) {
                    try await backend.prepare { event in
                        eventGate.handle(event)
                    }
                }
                prepared = true

                try await Self.runBoundedOperation(
                    configuration.operationTimeout,
                    operationName: "startMonitorBackend",
                    stream: .microphone
                ) {
                    try await backend.start()
                }

                let meterContinuation: AsyncStream<RecordAudioMeterReading>.Continuation?
                let meterTask: Task<Void, Never>?
                if let onAudioLevel {
                    let (meterStream, meterCont) = AsyncStream<RecordAudioMeterReading>.makeStream(
                        bufferingPolicy: .bufferingNewest(64)
                    )
                    meterContinuation = meterCont
                    meterTask = Task {
                        for await reading in meterStream {
                            onAudioLevel(reading)
                        }
                    }
                } else {
                    meterContinuation = nil
                    meterTask = nil
                }

                let timeout = configuration.operationTimeout
                let consumerTask = Task<Void, Never> {
                    for await event in stream {
                        if Task.isCancelled { break }
                        guard case let .audioBuffer(buffer, presentationTime, clockMapper) = event else {
                            continue
                        }
                        let hostNS: Int64
                        do {
                            let hostTime = try clockMapper?.convertToHostTime(presentationTime) ?? presentationTime
                            hostNS = try RecordClock.normalizeHostTimestamp(hostTime)
                        } catch {
                            continue
                        }
                        let reading = RecordAudioLevelMeter.measure(buffer, at: hostNS)
                        meterContinuation?.yield(reading)
                    }

                    if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                        eventGate.markFaultStopInitiated()
                        _ = await Self.runBoundedCleanup(
                            timeout,
                            operationName: "stopFaultedMonitorBackend",
                            stream: .microphone
                        ) {
                            await backend.stop()
                        }
                        let clockNS = fault.hostTime.flatMap { try? RecordClock.normalizeHostTimestamp($0) }
                        let interruption = RecordInterruption(
                            reason: fault.reason,
                            clockNanoseconds: clockNS,
                            offsetNanoseconds: nil,
                            detail: fault.detail
                        )
                        onStreamFault?(.microphone, interruption)
                    }
                }

                self.activeMonitoring = ActiveMonitoring(
                    operationTimeout: configuration.operationTimeout,
                    pipeline: StreamPipeline(
                        kind: .microphone,
                        backend: backend,
                        gate: eventGate,
                        consumerTask: consumerTask
                    ),
                    meterContinuation: meterContinuation,
                    meterTask: meterTask
                )
                self.lifecycle = .monitoring
            } catch {
                eventGate.closeNormally()
                if prepared {
                    _ = await Self.runBoundedCleanup(
                        configuration.operationTimeout,
                        operationName: "rollbackStopMonitorBackend",
                        stream: .microphone
                    ) {
                        await backend.stop()
                    }
                }
                self.activeMonitoring = nil
                self.lifecycle = .idle
                throw error
            }
        }
    }

    /// Stops active microphone monitoring cleanly and returns the controller to `.idle`. Idempotent.
    public func stopMonitoring() async {
        await gate.withLock {
            guard self.lifecycle == .monitoring, let monitoring = self.activeMonitoring else {
                return
            }
            self.activeMonitoring = nil
            self.lifecycle = .idle

            if !monitoring.pipeline.gate.isFaultedOrStopInitiated {
                _ = await Self.runBoundedCleanup(
                    monitoring.operationTimeout,
                    operationName: "stopMonitorBackend",
                    stream: .microphone
                ) {
                    await monitoring.pipeline.backend.stop()
                }
            }
            monitoring.pipeline.gate.closeNormally()
            let drained = await Self.runBoundedCleanup(
                monitoring.operationTimeout,
                operationName: "drainMonitorConsumer",
                stream: .microphone
            ) {
                await monitoring.pipeline.consumerTask.value
            }
            if !drained {
                monitoring.pipeline.consumerTask.cancel()
            }
            monitoring.meterContinuation?.finish()
            if let meterTask = monitoring.meterTask {
                let meterDrained = await Self.runBoundedCleanup(
                    monitoring.operationTimeout,
                    operationName: "drainMonitorMeter",
                    stream: .microphone
                ) {
                    await meterTask.value
                }
                if !meterDrained {
                    meterTask.cancel()
                }
            }
        }
    }

    /// Stops all active capture streams, drains queued samples, finalizes the capture sink, and
    /// releases exclusive take ownership. Idempotent once finished.
    @discardableResult
    public func stop(interruption: RecordInterruption? = nil) async throws -> RecordSession {
        try await gate.withLock {
            if self.lifecycle == .finished, let cached = self.cachedFinalSession {
                return cached
            }
            guard self.lifecycle == .recording, let recording = self.activeRecording else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot stop capture while controller is in state '\(self.lifecycle)'."
                )
            }

            self.activeRecording = nil
            var firstTimeout: RecordCaptureAdapterError?

            // 1. Stop every healthy (non-faulted) backend bounded by operationTimeout.
            for pipeline in recording.pipelines {
                if pipeline.gate.isFaultedOrStopInitiated {
                    continue
                }
                let completed = await Self.runBoundedCleanup(
                    recording.operationTimeout,
                    operationName: "stopBackend",
                    stream: pipeline.kind
                ) {
                    await pipeline.backend.stop()
                }
                if !completed, firstTimeout == nil {
                    firstTimeout = .backendTimedOut(operation: "stopBackend", stream: pipeline.kind)
                }
            }

            // 2. Close event gates so consumer loops drain pre-stop samples and exit.
            for pipeline in recording.pipelines {
                pipeline.gate.closeNormally()
            }

            // 3. Await consumer tasks bounded by operationTimeout.
            for pipeline in recording.pipelines {
                let drained = await Self.runBoundedCleanup(
                    recording.operationTimeout,
                    operationName: "drainStreamConsumer",
                    stream: pipeline.kind
                ) {
                    await pipeline.consumerTask.value
                }
                if !drained {
                    pipeline.consumerTask.cancel()
                    if !pipeline.gate.isFaultedOrStopInitiated, firstTimeout == nil {
                        firstTimeout = .backendTimedOut(operation: "drainStreamConsumer", stream: pipeline.kind)
                    }
                }
            }

            // 4. Finish meter stream and await meter task bounded by operationTimeout.
            recording.meterContinuation?.finish()
            if let meterTask = recording.meterTask {
                let meterDrained = await Self.runBoundedCleanup(
                    recording.operationTimeout,
                    operationName: "drainAudioMeter",
                    stream: .microphone
                ) {
                    await meterTask.value
                }
                if !meterDrained {
                    meterTask.cancel()
                }
            }

            // 5. If any backend stop or consumer drain timed out, ALWAYS abandon sink to release take ownership.
            if let timeoutError = firstTimeout {
                await Task { await recording.sink.abandon() }.value
                self.lifecycle = .cancelled
                throw timeoutError
            }

            // 6. Guard stopTime so it never precedes origin or the highest observed sample timestamp.
            let candidateStop = self.hostClock.now()
            let minStopNS = max(
                recording.sink.clock.originNanoseconds,
                recording.maxObservedSampleNS.value ?? recording.sink.clock.originNanoseconds
            )
            let safeStopTime: CMTime?
            if let stopNS = try? RecordClock.normalizeHostTimestamp(candidateStop), stopNS >= minStopNS {
                safeStopTime = candidateStop
            } else {
                safeStopTime = nil
            }

            // 7. Finalize sink; abandon on error so exclusive take ownership is always released.
            do {
                let session = try await recording.sink.finish(at: safeStopTime, interruption: interruption)
                self.cachedFinalSession = session
                self.lifecycle = .finished
                return session
            } catch {
                await Task { await recording.sink.abandon() }.value
                self.lifecycle = .cancelled
                throw error
            }
        }
    }

    /// Immediately cancels active capture or monitoring, stops backends within `operationTimeout`,
    /// abandons any open take sink to release `RecordTakeOwner`, and remains idempotent.
    public func cancel() async {
        await gate.withLock {
            if let monitoring = self.activeMonitoring {
                self.activeMonitoring = nil
                self.lifecycle = .cancelled
                monitoring.pipeline.gate.closeNormally()
                monitoring.pipeline.consumerTask.cancel()
                if !monitoring.pipeline.gate.hasFaultStopInitiated {
                    _ = await Self.runBoundedCleanup(
                        monitoring.operationTimeout,
                        operationName: "cancelMonitorBackend",
                        stream: .microphone
                    ) {
                        await monitoring.pipeline.backend.stop()
                    }
                }
                monitoring.meterContinuation?.finish()
                monitoring.meterTask?.cancel()
                return
            }

            guard let recording = self.activeRecording else {
                if self.lifecycle == .idle {
                    self.lifecycle = .cancelled
                }
                return
            }

            self.activeRecording = nil
            self.lifecycle = .cancelled

            for pipeline in recording.pipelines {
                pipeline.gate.closeNormally()
                pipeline.consumerTask.cancel()
            }
            recording.meterContinuation?.finish()
            recording.meterTask?.cancel()

            for pipeline in recording.pipelines {
                if pipeline.gate.hasFaultStopInitiated {
                    continue
                }
                _ = await Self.runBoundedCleanup(
                    recording.operationTimeout,
                    operationName: "cancelBackend",
                    stream: pipeline.kind
                ) {
                    await pipeline.backend.stop()
                }
            }

            await Task { await recording.sink.abandon() }.value
        }
    }

    // MARK: - Consumers

    private static func launchVideoConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: StreamEventGate,
        backend: any RecordCaptureStreamBackend,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxObservedSampleNS: AtomicMaxInt64,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            var lastHostNS: Int64?
            var lastHostTime: CMTime?

            for await event in stream {
                if Task.isCancelled { break }
                guard case let .videoFrame(pixelBuffer, presentationTime, duration, clockMapper) = event else {
                    continue
                }

                let hostTime: CMTime
                let hostNS: Int64
                do {
                    hostTime = try clockMapper?.convertToHostTime(presentationTime) ?? presentationTime
                    hostNS = try RecordClock.normalizeHostTimestamp(hostTime)
                } catch {
                    continue
                }

                if let prevNS = lastHostNS, let prevTime = lastHostTime {
                    if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                        continue
                    }
                }

                let validDuration: CMTime?
                if let duration, TimelineTimeMath.isTimelineTime(duration), duration > .zero {
                    validDuration = duration
                } else {
                    validDuration = nil
                }

                do {
                    try await sink.appendVideo(
                        RecordCaptureVideoSample(
                            pixelBuffer: pixelBuffer,
                            presentationTime: hostTime,
                            duration: validDuration
                        ),
                        to: .camera
                    )
                    lastHostNS = hostNS
                    lastHostTime = hostTime
                    maxObservedSampleNS.record(hostNS)
                } catch {
                    eventGate.closeNormally()
                    eventGate.markFaultStopInitiated()
                    await handleStreamFault(
                        kind: .camera,
                        reason: .writerFailed,
                        hostTime: hostTime,
                        detail: error.localizedDescription,
                        backend: backend,
                        sink: sink,
                        operationTimeout: operationTimeout,
                        onStreamFault: onStreamFault
                    )
                    return
                }
            }

            if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                eventGate.markFaultStopInitiated()
                await handleStreamFault(
                    kind: .camera,
                    reason: fault.reason,
                    hostTime: fault.hostTime,
                    detail: fault.detail,
                    backend: backend,
                    sink: sink,
                    operationTimeout: operationTimeout,
                    onStreamFault: onStreamFault
                )
            }
        }
    }

    private static func launchAudioConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: StreamEventGate,
        backend: any RecordCaptureStreamBackend,
        audioConfig: RecordCaptureAudioConfig,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxAudioGapNanoseconds: Int64,
        maxObservedSampleNS: AtomicMaxInt64,
        meterContinuation: AsyncStream<RecordAudioMeterReading>.Continuation?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            let maxSilenceChunkFrames: Int64 = 16_384
            var firstHostNS: Int64?
            var lastHostNS: Int64?
            var writtenFrames: Int64 = 0
            var processingFormat: AVAudioFormat?

            for await event in stream {
                if Task.isCancelled { break }
                guard case let .audioBuffer(buffer, presentationTime, clockMapper) = event else {
                    continue
                }

                let hostTime: CMTime
                let hostNS: Int64
                do {
                    hostTime = try clockMapper?.convertToHostTime(presentationTime) ?? presentationTime
                    hostNS = try RecordClock.normalizeHostTimestamp(hostTime)
                } catch {
                    continue
                }

                if let meterContinuation {
                    let reading = RecordAudioLevelMeter.measure(buffer, at: hostNS)
                    meterContinuation.yield(reading)
                }

                guard buffer.frameLength > 0 else { continue }
                let incomingFrames = Int64(buffer.frameLength)

                if let prevNS = lastHostNS, hostNS <= prevNS {
                    continue
                }

                if let startNS = firstHostNS, let prevNS = lastHostNS, let format = processingFormat {
                    do {
                        let observedSpan = try RecordClock.offsetNanoseconds(from: startNS, to: hostNS)
                        let nextDurationNS = try exactAudioDurationNanoseconds(
                            frameCount: writtenFrames + incomingFrames,
                            sampleRate: audioConfig.sampleRate
                        )

                        if observedSpan > nextDurationNS {
                            let writtenDurationNS = try exactAudioDurationNanoseconds(
                                frameCount: writtenFrames,
                                sampleRate: audioConfig.sampleRate
                            )
                            let gapDurationNS = try RecordClock.offsetNanoseconds(
                                from: writtenDurationNS,
                                to: observedSpan
                            )
                            let availableSpanNS = try RecordClock.offsetNanoseconds(from: prevNS, to: hostNS)

                            guard gapDurationNS <= maxAudioGapNanoseconds, availableSpanNS >= 2 else {
                                eventGate.closeNormally()
                                eventGate.markFaultStopInitiated()
                                let detail = "Audio gap (\(gapDurationNS) ns) exceeded maximum allowed gap (\(maxAudioGapNanoseconds) ns)."
                                await handleStreamFault(
                                    kind: .microphone,
                                    reason: .captureError,
                                    hostTime: hostTime,
                                    detail: detail,
                                    backend: backend,
                                    sink: sink,
                                    operationTimeout: operationTimeout,
                                    onStreamFault: onStreamFault
                                )
                                return
                            }

                            var targetFramesBeforeIncoming = try ceilFrameCount(
                                forNanoseconds: observedSpan,
                                sampleRate: audioConfig.sampleRate
                            )
                            while (try exactAudioDurationNanoseconds(
                                frameCount: targetFramesBeforeIncoming + incomingFrames,
                                sampleRate: audioConfig.sampleRate
                            )) < observedSpan {
                                targetFramesBeforeIncoming += 1
                            }

                            var remainingSilenceFrames = max(1, targetFramesBeforeIncoming - writtenFrames)
                            var chunkSizeLimit = maxSilenceChunkFrames
                            let maxChunkCount = Int64(max(1, availableSpanNS - 1))
                            let requiredChunks = (remainingSilenceFrames + chunkSizeLimit - 1) / chunkSizeLimit
                            if requiredChunks > maxChunkCount {
                                chunkSizeLimit = (remainingSilenceFrames + maxChunkCount - 1) / maxChunkCount
                            }

                            var currentLastNS = prevNS
                            var remainingChunks = (remainingSilenceFrames + chunkSizeLimit - 1) / chunkSizeLimit
                            while remainingSilenceFrames > 0 {
                                let chunkFrames = min(remainingSilenceFrames, chunkSizeLimit)
                                guard let frameCount = AVAudioFrameCount(exactly: chunkFrames),
                                      let silenceBuffer = makeSilenceBuffer(format: format, frameCount: frameCount) else {
                                    throw RecordCaptureAdapterError.invalidState(
                                        "Failed to allocate PCM silence buffer (\(chunkFrames) frames)."
                                    )
                                }
                                let prevDurationNS = try exactAudioDurationNanoseconds(
                                    frameCount: writtenFrames,
                                    sampleRate: audioConfig.sampleRate
                                )
                                let idealSilenceNS = try RecordClock.addNanoseconds(startNS, prevDurationNS)
                                let minSilenceNS = try RecordClock.addNanoseconds(currentLastNS, 1)
                                let maxSilenceNS = try RecordClock.offsetNanoseconds(from: remainingChunks, to: hostNS)
                                let silenceNS = min(maxSilenceNS, max(minSilenceNS, idealSilenceNS))
                                let silenceSpan = try RecordClock.offsetNanoseconds(from: startNS, to: silenceNS)
                                let chunkEndDurationNS = try exactAudioDurationNanoseconds(
                                    frameCount: writtenFrames + chunkFrames,
                                    sampleRate: audioConfig.sampleRate
                                )
                                guard silenceNS > currentLastNS,
                                      silenceNS < hostNS,
                                      chunkEndDurationNS >= silenceSpan else {
                                    throw RecordCaptureAdapterError.invalidTimestamp(
                                        "Unable to align silence fill timestamp for audio gap."
                                    )
                                }
                                let silencePTS = CMTime(
                                    value: silenceNS,
                                    timescale: CMTimeScale(RecordClock.nanosecondsPerSecond)
                                )
                                try await sink.appendAudio(
                                    RecordCaptureAudioSample(buffer: silenceBuffer, presentationTime: silencePTS)
                                )
                                writtenFrames += chunkFrames
                                currentLastNS = silenceNS
                                lastHostNS = silenceNS
                                maxObservedSampleNS.record(silenceNS)
                                remainingSilenceFrames -= chunkFrames
                                remainingChunks -= 1
                            }
                        }

                        try await sink.appendAudio(
                            RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                        )
                        writtenFrames += incomingFrames
                        lastHostNS = hostNS
                        maxObservedSampleNS.record(hostNS)
                    } catch {
                        eventGate.closeNormally()
                        eventGate.markFaultStopInitiated()
                        await handleStreamFault(
                            kind: .microphone,
                            reason: .writerFailed,
                            hostTime: hostTime,
                            detail: error.localizedDescription,
                            backend: backend,
                            sink: sink,
                            operationTimeout: operationTimeout,
                            onStreamFault: onStreamFault
                        )
                        return
                    }
                } else {
                    do {
                        try await sink.appendAudio(
                            RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                        )
                        firstHostNS = hostNS
                        lastHostNS = hostNS
                        writtenFrames = incomingFrames
                        processingFormat = buffer.format
                        maxObservedSampleNS.record(hostNS)
                    } catch {
                        eventGate.closeNormally()
                        eventGate.markFaultStopInitiated()
                        await handleStreamFault(
                            kind: .microphone,
                            reason: .writerFailed,
                            hostTime: hostTime,
                            detail: error.localizedDescription,
                            backend: backend,
                            sink: sink,
                            operationTimeout: operationTimeout,
                            onStreamFault: onStreamFault
                        )
                        return
                    }
                }
            }

            if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                eventGate.markFaultStopInitiated()
                await handleStreamFault(
                    kind: .microphone,
                    reason: fault.reason,
                    hostTime: fault.hostTime,
                    detail: fault.detail,
                    backend: backend,
                    sink: sink,
                    operationTimeout: operationTimeout,
                    onStreamFault: onStreamFault
                )
            }
        }
    }

    private static func handleStreamFault(
        kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        hostTime: CMTime?,
        detail: String?,
        backend: any RecordCaptureStreamBackend,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) async {
        let validHostTime: CMTime?
        let validHostNS: Int64?
        if let hostTime, let normalized = try? RecordClock.normalizeHostTimestamp(hostTime) {
            validHostTime = hostTime
            validHostNS = normalized
        } else {
            validHostTime = nil
            validHostNS = nil
        }

        // Mark and finalize the faulted stream in the sink immediately so a stalled backend.stop()
        // never delays checkpointing or races with a concurrent controller.stop().
        try? await sink.interruptStream(kind, reason: reason, at: validHostTime, detail: detail)

        _ = await runBoundedCleanup(
            operationTimeout,
            operationName: "stopFaultedBackend",
            stream: kind
        ) {
            await backend.stop()
        }

        let session = await sink.currentSession()
        let reportedInterruption: RecordInterruption
        if let stored = session.streams[kind]?.interruption {
            reportedInterruption = stored
        } else if let validHostNS,
                  let built = try? RecordInterruption(
                      reason: reason,
                      at: validHostNS,
                      relativeTo: sink.clock.originNanoseconds,
                      detail: detail
                  ) {
            reportedInterruption = built
        } else {
            reportedInterruption = RecordInterruption(reason: reason, detail: detail)
        }
        onStreamFault?(kind, reportedInterruption)
    }

    // MARK: - Permission & Config Validation

    private func ensurePermissions(
        for streams: [RecordStreamKind],
        policy: RecordCapturePermissionPolicy
    ) async throws {
        var undeterminedStreams: [RecordStreamKind] = []

        // Pass 1: inspect all configured streams before triggering any permission prompt.
        for stream in streams {
            let status = authorizer.authorizationStatus(for: stream)
            switch status {
            case .authorized:
                continue
            case .denied, .restricted:
                throw RecordCaptureAdapterError.permissionDenied(stream: stream, status: status)
            case .notDetermined:
                undeterminedStreams.append(stream)
            }
        }

        guard !undeterminedStreams.isEmpty else { return }

        switch policy {
        case .checkOnly:
            throw RecordCaptureAdapterError.permissionDenied(
                stream: undeterminedStreams[0],
                status: .notDetermined
            )
        case .requestIfNeeded:
            // Pass 2: prompt undetermined streams only when no configured stream is denied/restricted.
            for stream in undeterminedStreams {
                let granted = await authorizer.requestAccess(for: stream)
                if !granted {
                    let refreshed = authorizer.authorizationStatus(for: stream)
                    let reported: RecordCaptureAuthorizationStatus =
                        (refreshed == .denied || refreshed == .restricted) ? refreshed : .notDetermined
                    throw RecordCaptureAdapterError.permissionDenied(stream: stream, status: reported)
                }
            }
        }
    }

    private static func validateCaptureConfiguration(_ configuration: RecordAVCaptureConfiguration) throws -> Int64 {
        guard !configuration.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !configuration.name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Session name must be non-empty without control characters."
            )
        }
        guard configuration.camera != nil || configuration.microphone != nil else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "At least one of camera or microphone must be configured."
            )
        }
        if let camera = configuration.camera {
            guard camera.width > 0, camera.height > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Camera video dimensions must be positive."
                )
            }
            if let fps = camera.nominalFrameRate {
                guard fps.isFinite, fps > 0 else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Camera nominalFrameRate must be finite and positive."
                    )
                }
            }
            if let rotation = camera.rotationDegrees {
                guard [0, 90, 180, 270].contains(rotation) else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Camera rotationDegrees must be 0, 90, 180, or 270."
                    )
                }
            }
            if let interval = camera.fragmentInterval {
                guard TimelineTimeMath.isTimelineTime(interval), interval > .zero else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Camera fragmentInterval must be a positive finite timeline CMTime."
                    )
                }
            }
        }
        if let microphone = configuration.microphone {
            guard microphone.sampleRate.isFinite, microphone.sampleRate > 0, microphone.channels > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Microphone sampleRate and channels must be positive."
                )
            }
        }
        guard configuration.operationTimeout > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Operation timeout must be positive.")
        }
        guard configuration.maxAudioGapDuration > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Maximum audio gap duration must be positive.")
        }
        guard configuration.videoBufferCapacity > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration("Video buffer capacity must be positive.")
        }
        guard configuration.audioBufferCapacity > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration("Audio buffer capacity must be positive.")
        }
        return durationToNanoseconds(configuration.maxAudioGapDuration)
    }

    private static func validateMonitorConfiguration(_ configuration: RecordAVMonitorConfiguration) throws {
        guard configuration.microphone.sampleRate.isFinite,
              configuration.microphone.sampleRate > 0,
              configuration.microphone.channels > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Monitor microphone sampleRate and channels must be positive."
            )
        }
        guard configuration.operationTimeout > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Operation timeout must be positive.")
        }
        guard configuration.audioBufferCapacity > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration("Audio buffer capacity must be positive.")
        }
    }

    // MARK: - Audio Timing & Silence Helpers

    private static func durationToNanoseconds(_ duration: Duration) -> Int64 {
        let components = duration.components
        let (secondsNS, mulOverflow) = components.seconds.multipliedReportingOverflow(
            by: RecordClock.nanosecondsPerSecond
        )
        if mulOverflow {
            return Int64.max
        }
        let subsecondNS = components.attoseconds / 1_000_000_000
        let (total, addOverflow) = secondsNS.addingReportingOverflow(subsecondNS)
        return addOverflow ? Int64.max : max(1, total)
    }

    private static func exactAudioDurationNanoseconds(frameCount: Int64, sampleRate: Double) throws -> Int64 {
        guard frameCount >= 0 else {
            throw RecordCaptureAdapterError.invalidTimestamp("Audio frame count must be non-negative.")
        }
        if sampleRate.rounded() == sampleRate,
           let wholeRate = Int64(exactly: sampleRate),
           let rateScale = Int32(exactly: wholeRate),
           rateScale > 0 {
            return try RecordClock.normalizeHostTimestamp(CMTime(value: frameCount, timescale: rateScale))
        }
        let seconds = Double(frameCount) / sampleRate
        return try RecordClock.normalizeHostTimestamp(
            CMTime(seconds: seconds, preferredTimescale: CMTimeScale(RecordClock.nanosecondsPerSecond))
        )
    }

    private static func ceilFrameCount(forNanoseconds nanoseconds: Int64, sampleRate: Double) throws -> Int64 {
        guard nanoseconds >= 0, sampleRate.isFinite, sampleRate > 0 else {
            throw RecordCaptureAdapterError.invalidTimestamp("Invalid audio gap duration or sample rate.")
        }
        if sampleRate.rounded() == sampleRate,
           let wholeRate = UInt64(exactly: sampleRate),
           wholeRate > 0 {
            let nsPerSec = UInt64(RecordClock.nanosecondsPerSecond)
            let product = UInt64(nanoseconds).multipliedFullWidth(by: wholeRate)
            let (low, carry) = product.low.addingReportingOverflow(nsPerSec - 1)
            let high = product.high &+ (carry ? 1 : 0)
            guard high < nsPerSec else {
                throw RecordCaptureAdapterError.invalidTimestamp("Silence frame count overflows Int64.")
            }
            let (quotient, _) = nsPerSec.dividingFullWidth((high, low))
            guard quotient <= UInt64(Int64.max) else {
                throw RecordCaptureAdapterError.invalidTimestamp("Silence frame count overflows Int64.")
            }
            return Int64(quotient)
        }
        let frames = ceil(Double(nanoseconds) * sampleRate / Double(RecordClock.nanosecondsPerSecond))
        guard frames.isFinite, frames >= 0, frames <= Double(Int64.max) else {
            throw RecordCaptureAdapterError.invalidTimestamp("Silence frame count overflows Int64.")
        }
        return Int64(frames)
    }

    private static func makeSilenceBuffer(format: AVAudioFormat, frameCount: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return nil
        }
        buffer.frameLength = frameCount
        let bufferList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for audioBuffer in bufferList {
            if let data = audioBuffer.mData, audioBuffer.mDataByteSize > 0 {
                memset(data, 0, Int(audioBuffer.mDataByteSize))
            }
        }
        return buffer
    }

    // MARK: - Bounded Async Execution Helpers

    /// Runs `operation` in an unstructured `Task` bounded by `RecordCaptureWriter.awaitCallbackWithTimeout`,
    /// guaranteeing prompt `.backendTimedOut` even if the backend ignores Swift task cancellation.
    internal static func runBoundedOperation<T: Sendable>(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let resultBox = LockedResultBox<T>()
        let taskBox = LockedTaskBox()
        do {
            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                timeout,
                operationName: operationName,
                stream: stream
            ) { completion in
                let task = Task {
                    do {
                        let value = try await operation()
                        resultBox.set(.success(value))
                    } catch {
                        resultBox.set(.failure(error))
                    }
                    completion()
                }
                taskBox.store(task)
            }
        } catch let error as RecordCaptureWriterError {
            taskBox.cancel()
            if case let .writerTimedOut(op, st) = error {
                throw RecordCaptureAdapterError.backendTimedOut(operation: op, stream: st)
            }
            throw error
        } catch {
            taskBox.cancel()
            throw error
        }

        guard let outcome = resultBox.get() else {
            throw RecordCaptureAdapterError.backendTimedOut(operation: operationName, stream: stream)
        }
        return try outcome.get()
    }

    /// Runs cleanup in a non-cancelled unstructured `Task` bounded by `timeout` so teardown still
    /// executes when the caller's task was cancelled.
    internal static func runBoundedCleanup(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async -> Void
    ) async -> Bool {
        let cleanupTask = Task<Bool, Never> {
            do {
                try await runBoundedOperation(timeout, operationName: operationName, stream: stream) {
                    await operation()
                }
                return true
            } catch {
                return false
            }
        }
        return await cleanupTask.value
    }
}

// MARK: - Live AVFoundation Camera Backend

internal final class AVFoundationCameraCaptureBackend: RecordCaptureStreamBackend, @unchecked Sendable {
    let streamKind: RecordStreamKind = .camera

    private let deviceID: String?
    private let config: RecordCaptureVideoConfig
    private let hostClock: any RecordCaptureHostClock
    private let sessionQueue = DispatchQueue(label: "lutty.record.av.session.camera", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "lutty.record.av.video.output", qos: .userInitiated)
    private let stateLock = NSLock()

    private var _resolvedDeviceMetadata: RecordDeviceMetadata?
    private var session: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var delegateBridge: VideoSampleDelegateBridge?
    private var notificationTokens: [UncheckedBox<NSObjectProtocol>] = []
    private var faultEmitted = false
    private var stopped = false

    init(
        deviceID: String?,
        config: RecordCaptureVideoConfig,
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock()
    ) {
        self.deviceID = deviceID
        self.config = config
        self.hostClock = hostClock
    }

    deinit {
        removeObserversLocked()
    }

    var resolvedDeviceMetadata: RecordDeviceMetadata? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _resolvedDeviceMetadata
    }

    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
        try await runOnSessionQueueThrowing { [self] in
            guard let device = SystemRecordCaptureDeviceDiscovery.resolveAVCaptureDevice(
                for: .camera,
                deviceID: self.deviceID
            ) else {
                throw RecordCaptureAdapterError.deviceNotFound(stream: .camera, deviceID: self.deviceID)
            }

            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .camera,
                    detail: error.localizedDescription
                )
            }

            let captureSession = AVCaptureSession()
            captureSession.beginConfiguration()
            guard captureSession.canAddInput(input) else {
                captureSession.commitConfiguration()
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .camera,
                    detail: "AVCaptureSession rejected camera device input."
                )
            }
            captureSession.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            guard captureSession.canAddOutput(output) else {
                captureSession.commitConfiguration()
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .camera,
                    detail: "AVCaptureSession rejected AVCaptureVideoDataOutput."
                )
            }
            captureSession.addOutput(output)
            captureSession.commitConfiguration()

            // Prefer the device's native format matching the planned size without rescaling or stretching.
            var activeDims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            if Int(activeDims.width) != self.config.width || Int(activeDims.height) != self.config.height,
               let matchingFormat = device.formats.first(where: { format in
                   let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                   return Int(dims.width) == self.config.width && Int(dims.height) == self.config.height
               }) {
                if (try? device.lockForConfiguration()) != nil {
                    device.activeFormat = matchingFormat
                    device.unlockForConfiguration()
                    activeDims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
                }
            }
            output.videoSettings = AVFoundationCaptureHelpers.cameraVideoSettings(
                configWidth: self.config.width,
                configHeight: self.config.height,
                activeFormatWidth: activeDims.width > 0 ? Int(activeDims.width) : nil,
                activeFormatHeight: activeDims.height > 0 ? Int(activeDims.height) : nil
            )

            let bridge = VideoSampleDelegateBridge(session: captureSession, onEvent: onEvent)
            output.setSampleBufferDelegate(bridge, queue: self.outputQueue)

            let metadata = RecordDeviceMetadata(deviceID: device.uniqueID, displayName: device.localizedName)

            self.stateLock.lock()
            if self.stopped {
                self.stateLock.unlock()
                output.setSampleBufferDelegate(nil, queue: nil)
                bridge.deactivate()
                throw RecordCaptureAdapterError.invalidState("Camera capture backend was stopped before prepare completed.")
            }
            self._resolvedDeviceMetadata = metadata
            self.session = captureSession
            self.videoOutput = output
            self.delegateBridge = bridge
            self.faultEmitted = false
            self.stateLock.unlock()

            let tokens = self.makeObservers(device: device, session: captureSession, onEvent: onEvent)

            self.stateLock.lock()
            if self.stopped {
                self.session = nil
                self.videoOutput = nil
                self.delegateBridge = nil
                self.stateLock.unlock()
                for token in tokens {
                    NotificationCenter.default.removeObserver(token.value)
                }
                output.setSampleBufferDelegate(nil, queue: nil)
                bridge.deactivate()
                if captureSession.isRunning {
                    captureSession.stopRunning()
                }
                throw RecordCaptureAdapterError.invalidState("Camera capture backend was stopped during prepare.")
            }
            self.notificationTokens = tokens
            self.stateLock.unlock()
        }
    }

    func start() async throws {
        try await runOnSessionQueueThrowing { [self] in
            self.stateLock.lock()
            let captureSession = self.session
            let bridge = self.delegateBridge
            let isStopped = self.stopped
            let hasFaulted = self.faultEmitted
            self.stateLock.unlock()

            guard let captureSession, let bridge, !isStopped, !hasFaulted else {
                throw RecordCaptureAdapterError.invalidState("Camera capture backend is not prepared.")
            }

            bridge.setActive(true)
            captureSession.startRunning()
            guard captureSession.isRunning else {
                bridge.setActive(false)
                throw RecordCaptureAdapterError.sessionStartFailed(
                    stream: .camera,
                    detail: "AVCaptureSession did not enter running state."
                )
            }
        }
    }

    func stop() async {
        let (bridge, tokens) = beginStopLocked()
        bridge?.deactivate()
        for token in tokens {
            NotificationCenter.default.removeObserver(token.value)
        }

        await runOnSessionQueue { [self] in
            self.stateLock.lock()
            let captureSession = self.session
            let output = self.videoOutput
            self.session = nil
            self.videoOutput = nil
            self.delegateBridge = nil
            self.stateLock.unlock()

            output?.setSampleBufferDelegate(nil, queue: nil)
            if let captureSession, captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    private func beginStopLocked() -> (VideoSampleDelegateBridge?, [UncheckedBox<NSObjectProtocol>]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        stopped = true
        let bridge = delegateBridge
        let tokens = notificationTokens
        notificationTokens = []
        return (bridge, tokens)
    }

    private func makeObservers(
        device: AVCaptureDevice,
        session: AVCaptureSession,
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void
    ) -> [UncheckedBox<NSObjectProtocol>] {
        let center = NotificationCenter.default
        let disconnectToken = center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: device,
            queue: nil
        ) { [weak self] _ in
            self?.emitFaultOnce(
                reason: .deviceDisconnected,
                detail: "Camera device was disconnected.",
                onEvent: onEvent
            )
        }
        let runtimeErrorToken = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let (reason, detail) = AVFoundationCaptureHelpers.mapRuntimeError(
                notification,
                streamName: "Camera"
            )
            self?.emitFaultOnce(reason: reason, detail: detail, onEvent: onEvent)
        }
        return [UncheckedBox(disconnectToken), UncheckedBox(runtimeErrorToken)]
    }

    private func emitFaultOnce(
        reason: RecordInterruptionReason,
        detail: String,
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void
    ) {
        let shouldEmit: Bool
        let bridge: VideoSampleDelegateBridge?
        stateLock.lock()
        if !faultEmitted && !stopped {
            faultEmitted = true
            shouldEmit = true
            bridge = delegateBridge
        } else {
            shouldEmit = false
            bridge = nil
        }
        stateLock.unlock()

        guard shouldEmit else { return }
        bridge?.deactivate()
        onEvent(.fault(reason: reason, hostTime: hostClock.now(), detail: detail))
    }

    private func removeObserversLocked() {
        stateLock.lock()
        let tokens = notificationTokens
        notificationTokens = []
        stateLock.unlock()
        for token in tokens {
            NotificationCenter.default.removeObserver(token.value)
        }
    }

    private func runOnSessionQueueThrowing(_ body: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    try body()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runOnSessionQueue(_ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                body()
                continuation.resume()
            }
        }
    }
}

private final class VideoSampleDelegateBridge: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private weak var session: AVCaptureSession?
    private var onEvent: (@Sendable (RecordCaptureStreamEvent) -> Void)?
    private var active = false

    init(session: AVCaptureSession, onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) {
        self.session = session
        self.onEvent = onEvent
    }

    func setActive(_ isActive: Bool) {
        lock.lock()
        active = isActive
        lock.unlock()
    }

    func deactivate() {
        lock.lock()
        active = false
        onEvent = nil
        lock.unlock()
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        lock.lock()
        let isActive = active
        let callback = onEvent
        let captureSession = session
        lock.unlock()

        guard isActive, let callback else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sourceClock = captureSession?.synchronizationClock ?? connection.inputPorts.first?.clock
        guard let hostTime = AVFoundationCaptureHelpers.convertToHostTime(rawPTS, sourceClock: sourceClock) else {
            return
        }

        let rawDuration = CMSampleBufferGetDuration(sampleBuffer)
        let validDuration: CMTime? =
            (TimelineTimeMath.isTimelineTime(rawDuration) && rawDuration > .zero) ? rawDuration : nil

        callback(.videoFrame(
            pixelBuffer: pixelBuffer,
            presentationTime: hostTime,
            duration: validDuration,
            clockMapper: nil
        ))
    }
}

// MARK: - Live AVFoundation Microphone Backend

internal final class AVFoundationMicrophoneCaptureBackend: RecordCaptureStreamBackend, @unchecked Sendable {
    let streamKind: RecordStreamKind = .microphone

    private let deviceID: String?
    private let config: RecordCaptureAudioConfig
    private let hostClock: any RecordCaptureHostClock
    private let sessionQueue = DispatchQueue(label: "lutty.record.av.session.microphone", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "lutty.record.av.audio.output", qos: .userInitiated)
    private let stateLock = NSLock()

    private var _resolvedDeviceMetadata: RecordDeviceMetadata?
    private var session: AVCaptureSession?
    private var audioOutput: AVCaptureAudioDataOutput?
    private var delegateBridge: AudioSampleDelegateBridge?
    private var notificationTokens: [UncheckedBox<NSObjectProtocol>] = []
    private var faultEmitted = false
    private var stopped = false

    init(
        deviceID: String?,
        config: RecordCaptureAudioConfig,
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock()
    ) {
        self.deviceID = deviceID
        self.config = config
        self.hostClock = hostClock
    }

    deinit {
        removeObserversLocked()
    }

    var resolvedDeviceMetadata: RecordDeviceMetadata? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _resolvedDeviceMetadata
    }

    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
        try await runOnSessionQueueThrowing { [self] in
            guard let device = SystemRecordCaptureDeviceDiscovery.resolveAVCaptureDevice(
                for: .microphone,
                deviceID: self.deviceID
            ) else {
                throw RecordCaptureAdapterError.deviceNotFound(stream: .microphone, deviceID: self.deviceID)
            }

            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: error.localizedDescription
                )
            }

            let captureSession = AVCaptureSession()
            captureSession.beginConfiguration()
            guard captureSession.canAddInput(input) else {
                captureSession.commitConfiguration()
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "AVCaptureSession rejected microphone device input."
                )
            }
            captureSession.addInput(input)

            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: self.config.sampleRate,
                AVNumberOfChannelsKey: self.config.channels,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: true,
                AVLinearPCMIsBigEndianKey: false,
            ]
            guard captureSession.canAddOutput(output) else {
                captureSession.commitConfiguration()
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "AVCaptureSession rejected AVCaptureAudioDataOutput."
                )
            }
            captureSession.addOutput(output)
            captureSession.commitConfiguration()

            let bridge = AudioSampleDelegateBridge(session: captureSession, onEvent: onEvent)
            output.setSampleBufferDelegate(bridge, queue: self.outputQueue)

            let metadata = RecordDeviceMetadata(deviceID: device.uniqueID, displayName: device.localizedName)

            self.stateLock.lock()
            if self.stopped {
                self.stateLock.unlock()
                output.setSampleBufferDelegate(nil, queue: nil)
                bridge.deactivate()
                throw RecordCaptureAdapterError.invalidState("Microphone capture backend was stopped before prepare completed.")
            }
            self._resolvedDeviceMetadata = metadata
            self.session = captureSession
            self.audioOutput = output
            self.delegateBridge = bridge
            self.faultEmitted = false
            self.stateLock.unlock()

            let tokens = self.makeObservers(device: device, session: captureSession, onEvent: onEvent)

            self.stateLock.lock()
            if self.stopped {
                self.session = nil
                self.audioOutput = nil
                self.delegateBridge = nil
                self.stateLock.unlock()
                for token in tokens {
                    NotificationCenter.default.removeObserver(token.value)
                }
                output.setSampleBufferDelegate(nil, queue: nil)
                bridge.deactivate()
                if captureSession.isRunning {
                    captureSession.stopRunning()
                }
                throw RecordCaptureAdapterError.invalidState("Microphone capture backend was stopped during prepare.")
            }
            self.notificationTokens = tokens
            self.stateLock.unlock()
        }
    }

    func start() async throws {
        try await runOnSessionQueueThrowing { [self] in
            self.stateLock.lock()
            let captureSession = self.session
            let bridge = self.delegateBridge
            let isStopped = self.stopped
            let hasFaulted = self.faultEmitted
            self.stateLock.unlock()

            guard let captureSession, let bridge, !isStopped, !hasFaulted else {
                throw RecordCaptureAdapterError.invalidState("Microphone capture backend is not prepared.")
            }

            bridge.setActive(true)
            captureSession.startRunning()
            guard captureSession.isRunning else {
                bridge.setActive(false)
                throw RecordCaptureAdapterError.sessionStartFailed(
                    stream: .microphone,
                    detail: "AVCaptureSession did not enter running state."
                )
            }
        }
    }

    func stop() async {
        let (bridge, tokens) = beginStopLocked()
        bridge?.deactivate()
        for token in tokens {
            NotificationCenter.default.removeObserver(token.value)
        }

        await runOnSessionQueue { [self] in
            self.stateLock.lock()
            let captureSession = self.session
            let output = self.audioOutput
            self.session = nil
            self.audioOutput = nil
            self.delegateBridge = nil
            self.stateLock.unlock()

            output?.setSampleBufferDelegate(nil, queue: nil)
            if let captureSession, captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    private func beginStopLocked() -> (AudioSampleDelegateBridge?, [UncheckedBox<NSObjectProtocol>]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        stopped = true
        let bridge = delegateBridge
        let tokens = notificationTokens
        notificationTokens = []
        return (bridge, tokens)
    }

    /// Extracts an owned `AVAudioPCMBuffer` synchronously inside `captureOutput` so `CMSampleBuffer`
    /// is never retained across asynchronous boundaries.
    internal static func copyAudioPCMBuffer(from sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Audio sample buffer is missing an audio format description."
            )
        }
        var asbd = asbdPointer.pointee
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Could not construct AVAudioFormat from audio sample buffer."
            )
        }
        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0, let frameCount = AVAudioFrameCount(exactly: sampleCount) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Audio sample buffer contains zero frames."
            )
        }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Could not allocate AVAudioPCMBuffer for \(frameCount) frames."
            )
        }
        pcmBuffer.frameLength = frameCount

        var bufferListSizeNeeded = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, bufferListSizeNeeded > 0 else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Failed to query audio buffer list size (OSStatus \(sizeStatus))."
            )
        }

        let rawMemory = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawMemory.deallocate() }
        let audioBufferListPointer = rawMemory.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let copyStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPointer,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard copyStatus == noErr else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Failed to extract audio buffer list (OSStatus \(copyStatus))."
            )
        }

        let sourceList = UnsafeMutableAudioBufferListPointer(audioBufferListPointer)
        let destinationList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        guard sourceList.count == destinationList.count else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Audio buffer list count mismatch (\(sourceList.count) vs \(destinationList.count))."
            )
        }

        for index in 0..<sourceList.count {
            let src = sourceList[index]
            let dst = destinationList[index]
            guard let srcData = src.mData,
                  let dstData = dst.mData,
                  src.mDataByteSize > 0,
                  src.mDataByteSize == dst.mDataByteSize else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "Audio buffer plane \(index) has invalid byte size (\(src.mDataByteSize) vs \(dst.mDataByteSize))."
                )
            }
            memcpy(dstData, srcData, Int(src.mDataByteSize))
        }
        _ = blockBuffer
        return pcmBuffer
    }

    private func makeObservers(
        device: AVCaptureDevice,
        session: AVCaptureSession,
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void
    ) -> [UncheckedBox<NSObjectProtocol>] {
        let center = NotificationCenter.default
        let disconnectToken = center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: device,
            queue: nil
        ) { [weak self] _ in
            self?.emitFaultOnce(
                reason: .deviceDisconnected,
                detail: "Microphone device was disconnected.",
                onEvent: onEvent
            )
        }
        let runtimeErrorToken = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let (reason, detail) = AVFoundationCaptureHelpers.mapRuntimeError(
                notification,
                streamName: "Microphone"
            )
            self?.emitFaultOnce(reason: reason, detail: detail, onEvent: onEvent)
        }
        return [UncheckedBox(disconnectToken), UncheckedBox(runtimeErrorToken)]
    }

    private func emitFaultOnce(
        reason: RecordInterruptionReason,
        detail: String,
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void
    ) {
        let shouldEmit: Bool
        let bridge: AudioSampleDelegateBridge?
        stateLock.lock()
        if !faultEmitted && !stopped {
            faultEmitted = true
            shouldEmit = true
            bridge = delegateBridge
        } else {
            shouldEmit = false
            bridge = nil
        }
        stateLock.unlock()

        guard shouldEmit else { return }
        bridge?.deactivate()
        onEvent(.fault(reason: reason, hostTime: hostClock.now(), detail: detail))
    }

    private func removeObserversLocked() {
        stateLock.lock()
        let tokens = notificationTokens
        notificationTokens = []
        stateLock.unlock()
        for token in tokens {
            NotificationCenter.default.removeObserver(token.value)
        }
    }

    private func runOnSessionQueueThrowing(_ body: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do {
                    try body()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runOnSessionQueue(_ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                body()
                continuation.resume()
            }
        }
    }
}

private final class AudioSampleDelegateBridge: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private weak var session: AVCaptureSession?
    private var onEvent: (@Sendable (RecordCaptureStreamEvent) -> Void)?
    private var active = false

    init(session: AVCaptureSession, onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) {
        self.session = session
        self.onEvent = onEvent
    }

    func setActive(_ isActive: Bool) {
        lock.lock()
        active = isActive
        lock.unlock()
    }

    func deactivate() {
        lock.lock()
        active = false
        onEvent = nil
        lock.unlock()
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        lock.lock()
        let isActive = active
        let callback = onEvent
        let captureSession = session
        lock.unlock()

        guard isActive, let callback else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sourceClock = captureSession?.synchronizationClock ?? connection.inputPorts.first?.clock
        guard let hostTime = AVFoundationCaptureHelpers.convertToHostTime(rawPTS, sourceClock: sourceClock) else {
            return
        }
        guard let pcmBuffer = try? AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: sampleBuffer) else {
            return
        }

        callback(.audioBuffer(buffer: pcmBuffer, presentationTime: hostTime, clockMapper: nil))
    }
}

// MARK: - Internal AVFoundation Helpers

internal enum AVFoundationCaptureHelpers {
    /// Builds `AVCaptureVideoDataOutput.videoSettings` for camera capture.
    /// When the camera's active format already matches `(configWidth, configHeight)`, omits width and height keys
    /// so AVFoundation delivers native-size buffers with zero rescaling or aspect-ratio stretching.
    /// When a different size is requested, uses `AVVideoScalingModeResizeAspectFill` to prevent stretching.
    static func cameraVideoSettings(
        configWidth: Int,
        configHeight: Int,
        activeFormatWidth: Int?,
        activeFormatHeight: Int?
    ) -> [String: Any] {
        if activeFormatWidth == configWidth && activeFormatHeight == configHeight {
            return [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ]
        }
        return [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: configWidth,
            kCVPixelBufferHeightKey as String: configHeight,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
        ]
    }
    static func convertToHostTime(_ rawPTS: CMTime, sourceClock: CMClock?) -> CMTime? {
        if let sourceClock {
            return try? RecordCaptureCMClockMapper(sourceClock: sourceClock).convertToHostTime(rawPTS)
        }
        return try? RecordCaptureIdentityClockMapper().convertToHostTime(rawPTS)
    }

    static func mapRuntimeError(
        _ notification: Notification,
        streamName: String
    ) -> (RecordInterruptionReason, String) {
        guard let nsError = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError else {
            return (.captureError, "\(streamName) capture session reported an unknown runtime error.")
        }
        if nsError.domain == AVFoundationErrorDomain, let code = AVError.Code(rawValue: nsError.code) {
            switch code {
            case .applicationIsNotAuthorizedToUseDevice:
                return (.permissionRevoked, nsError.localizedDescription)
            case .deviceWasDisconnected:
                return (.deviceDisconnected, nsError.localizedDescription)
            case .diskFull:
                return (.diskSpaceLow, nsError.localizedDescription)
            default:
                return (.captureError, nsError.localizedDescription)
            }
        }
        return (.captureError, nsError.localizedDescription)
    }
}

// MARK: - Internal Concurrency Primitives

private struct PendingFault: Sendable {
    let reason: RecordInterruptionReason
    let hostTime: CMTime?
    let detail: String?
}

/// Non-blocking O(1) per-stream event gate dropping duplicate faults and post-fault samples.
private final class StreamEventGate: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<RecordCaptureStreamEvent>.Continuation
    private var acceptingEvents = true
    private var pendingFault: PendingFault?
    private var faulted = false
    private var faultStopInitiated = false

    init(continuation: AsyncStream<RecordCaptureStreamEvent>.Continuation) {
        self.continuation = continuation
    }

    var isFaulted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return faulted
    }

    var hasFaultStopInitiated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return faultStopInitiated
    }

    var isFaultedOrStopInitiated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return faulted || faultStopInitiated
    }

    func markFaultStopInitiated() {
        lock.lock()
        faultStopInitiated = true
        lock.unlock()
    }

    func handle(_ event: RecordCaptureStreamEvent) {
        let action: (() -> Void)?
        lock.lock()
        if !acceptingEvents {
            action = nil
        } else if case let .fault(reason, hostTime, detail) = event {
            acceptingEvents = false
            faulted = true
            pendingFault = PendingFault(reason: reason, hostTime: hostTime, detail: detail)
            let cont = continuation
            action = { cont.finish() }
        } else {
            let cont = continuation
            action = { _ = cont.yield(event) }
        }
        lock.unlock()
        action?()
    }

    func closeNormally() {
        let shouldFinish: Bool
        lock.lock()
        if acceptingEvents {
            acceptingEvents = false
            shouldFinish = true
        } else {
            shouldFinish = false
        }
        lock.unlock()
        if shouldFinish {
            continuation.finish()
        }
    }

    func takePendingFault() -> PendingFault? {
        lock.lock()
        defer { lock.unlock() }
        let fault = pendingFault
        pendingFault = nil
        return fault
    }
}

private final class AtomicMaxInt64: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64?

    var value: Int64? {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func record(_ sample: Int64) {
        lock.lock()
        if let existing = current {
            if sample > existing { current = sample }
        } else {
            current = sample
        }
        lock.unlock()
    }
}

private final class LockedResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<T, Error>?

    func set(_ result: Result<T, Error>) {
        lock.lock()
        if outcome == nil {
            outcome = result
        }
        lock.unlock()
    }

    func get() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return outcome
    }
}

private final class LockedTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false

    func store(_ task: Task<Void, Never>) {
        let shouldCancel: Bool
        lock.lock()
        self.task = task
        shouldCancel = cancelled
        lock.unlock()
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        let existing: Task<Void, Never>?
        lock.lock()
        cancelled = true
        existing = task
        lock.unlock()
        existing?.cancel()
    }
}

/// FIFO non-reentrant async serializer using synchronous NSLock helpers (Swift 6 safe).
private final class AsyncSerialGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func withLock<T>(_ operation: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        if tryAcquireImmediately() {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if enqueueOrAcquire(continuation) {
                continuation.resume()
            }
        }
    }

    private func tryAcquireImmediately() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !isLocked {
            isLocked = true
            return true
        }
        return false
    }

    private func enqueueOrAcquire(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !isLocked {
            isLocked = true
            return true
        }
        waiters.append(continuation)
        return false
    }

    private func release() {
        let next = dequeueNext()
        next?.resume()
    }

    private func dequeueNext() -> CheckedContinuation<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        if !waiters.isEmpty {
            return waiters.removeFirst()
        }
        isLocked = false
        return nil
    }
}
