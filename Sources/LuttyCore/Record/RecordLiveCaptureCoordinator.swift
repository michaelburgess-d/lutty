import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Live Multi-Stream Capture Configuration & Telemetry Types

/// Audio source identifier for live multi-stream meter readings.
public enum RecordAudioMeterSource: String, Codable, CaseIterable, Hashable, Sendable {
    case microphone
    case systemAudio = "system-audio"
}

/// Snapshot of cumulative source-vs-host clock drift tracked for one live stream.
public struct RecordStreamDriftSnapshot: Equatable, Sendable {
    public let stream: RecordStreamKind
    public let initialAnchor: RecordCaptureClockAnchor?
    public let latestAnchor: RecordCaptureClockAnchor?
    public let latestObservation: RecordCaptureClockDriftObservation?
    public let sampleCount: Int

    public init(
        stream: RecordStreamKind,
        initialAnchor: RecordCaptureClockAnchor? = nil,
        latestAnchor: RecordCaptureClockAnchor? = nil,
        latestObservation: RecordCaptureClockDriftObservation? = nil,
        sampleCount: Int = 0
    ) {
        self.stream = stream
        self.initialAnchor = initialAnchor
        self.latestAnchor = latestAnchor
        self.latestObservation = latestObservation
        self.sampleCount = sampleCount
    }
}

/// Combined live or final clock-drift snapshot across all configured capture tracks.
public struct RecordLiveCaptureDriftSnapshot: Equatable, Sendable {
    public let camera: RecordStreamDriftSnapshot?
    public let microphone: RecordStreamDriftSnapshot?
    public let screenVideo: RecordStreamDriftSnapshot?
    public let systemAudio: RecordStreamDriftSnapshot?

    public init(
        camera: RecordStreamDriftSnapshot? = nil,
        microphone: RecordStreamDriftSnapshot? = nil,
        screenVideo: RecordStreamDriftSnapshot? = nil,
        systemAudio: RecordStreamDriftSnapshot? = nil
    ) {
        self.camera = camera
        self.microphone = microphone
        self.screenVideo = screenVideo
        self.systemAudio = systemAudio
    }
}

/// Configuration for a synchronized live multi-stream capture take (any non-empty subset of
/// camera with optional embedded microphone audio, standalone microphone, and screen video
/// with optional embedded system audio on one `RecordClock`).
public struct RecordLiveCaptureConfiguration: Equatable, Sendable {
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
    public let screen: RecordCaptureVideoConfig?
    public let screenOptions: RecordScreenCaptureOptions?
    public let permissionPolicy: RecordCapturePermissionPolicy
    public let operationTimeout: Duration
    public let maxAudioGapDuration: Duration
    public let videoBufferCapacity: Int
    public let audioBufferCapacity: Int
    public let layoutID: String?
    public let attachments: [RecordPlannedAttachment]
    public let copyAttachments: Bool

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
        screen: RecordCaptureVideoConfig? = nil,
        screenOptions: RecordScreenCaptureOptions? = nil,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(15),
        maxAudioGapDuration: Duration = .seconds(5),
        videoBufferCapacity: Int = 128,
        audioBufferCapacity: Int = 256,
        layoutID: String? = nil,
        attachments: [RecordPlannedAttachment] = [],
        copyAttachments: Bool = false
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
        self.screen = screen
        self.screenOptions = screenOptions
        self.permissionPolicy = permissionPolicy
        self.operationTimeout = operationTimeout
        self.maxAudioGapDuration = maxAudioGapDuration
        self.videoBufferCapacity = videoBufferCapacity
        self.audioBufferCapacity = audioBufferCapacity
        self.layoutID = layoutID
        self.attachments = attachments
        self.copyAttachments = copyAttachments
    }
}

// MARK: - Live Multi-Stream Capture Coordinator

/// Coordinates synchronized multi-stream live capture across camera (with optional embedded
/// microphone audio), standalone microphone, screen video, and embedded system audio on a single
/// monotonic `RecordClock`.
public final class RecordLiveCaptureCoordinator: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case recording
        case finished
        case cancelled
    }

    private struct CameraEmbeddedAudioContext: Sendable {
        let backend: any RecordCaptureStreamBackend
        let eventGate: CoordinatorEventGate
        let trimTracker: CoordinatorCameraAudioTrimTracker
    }

    private struct StreamPipeline {
        let kind: RecordStreamKind
        let backend: any RecordCaptureStreamBackend
        let gate: CoordinatorEventGate
        let consumerTask: Task<Void, Never>
    }

    private struct ActiveRecording {
        let sink: any RecordCaptureSampleSink
        let operationTimeout: Duration
        let pipelines: [StreamPipeline]
        let meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?
        let meterTask: Task<Void, Never>?
        let maxObservedSampleNS: CoordinatorAtomicMaxInt64
        let driftStore: CoordinatorDriftStore
        let initialAttachments: [RecordSessionAttachment]
        let copyAttachments: Bool
        var lastCueNS: Int64?
    }

    private let authorizer: any RecordCapturePermissionAuthorizer
    private let avBackendFactory: any RecordCaptureBackendFactory
    private let screenBackendFactory: any RecordScreenCaptureBackendFactory
    private let hostClock: any RecordCaptureHostClock
    private let sinkFactory: @Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink
    private let gate = CoordinatorAsyncSerialGate()

    private var lifecycle: State = .idle
    private var activeRecording: ActiveRecording?
    private var cachedFinalSession: RecordSession?
    private var cachedDriftSnapshot = RecordLiveCaptureDriftSnapshot()

    public init(
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        avBackendFactory: any RecordCaptureBackendFactory = SystemRecordCaptureBackendFactory(),
        screenBackendFactory: any RecordScreenCaptureBackendFactory = SystemRecordScreenCaptureBackendFactory(),
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock(),
        sinkFactory: (@Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink)? = nil
    ) {
        self.authorizer = authorizer
        self.avBackendFactory = avBackendFactory
        self.screenBackendFactory = screenBackendFactory
        self.hostClock = hostClock
        self.sinkFactory = sinkFactory ?? { config in
            try RecordCaptureWriter.start(configuration: config)
        }
    }

    deinit {
        let recording = activeRecording
        activeRecording = nil
        guard let recording else { return }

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
                    operationName: "deinitStopLiveBackend",
                    stream: kind
                ) {
                    await backend.stop()
                }
            }
            await sink.abandon()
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

    /// Returns live cumulative clock-drift observations while recording, or the final snapshot after `stop()`.
    public func clockDriftSnapshot() async -> RecordLiveCaptureDriftSnapshot {
        await gate.withLock {
            if let recording = self.activeRecording {
                return recording.driftStore.snapshot()
            }
            return self.cachedDriftSnapshot
        }
    }

    /// Returns the set of configured streams that are still actively capturing (neither faulted nor stopped).
    /// Empty when the coordinator is not recording or when every configured stream has faulted.
    public func liveStreams() async -> Set<RecordStreamKind> {
        await gate.withLock {
            guard self.lifecycle == .recording, let recording = self.activeRecording else {
                return []
            }
            var live: Set<RecordStreamKind> = []
            for pipeline in recording.pipelines where !pipeline.gate.isFaultedOrStopInitiated {
                live.insert(pipeline.kind)
            }
            return live
        }
    }

    /// Stamps a live cue on the active take's shared monotonic host clock and persists it into the
    /// manifest checkpoint and final `session.json`. Throws if the coordinator is not currently recording.
    @discardableResult
    public func addCue(_ kind: RecordCueKind) async throws -> RecordCue {
        try await gate.withLock {
            guard self.lifecycle == .recording, var recording = self.activeRecording else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot add cue while coordinator is in state '\(self.lifecycle)'."
                )
            }
            switch kind {
            case .mark, .focusNext, .redoFromHere:
                break
            case let .layout(number):
                guard number >= 1 else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Layout cue number must be at least 1, got \(number)."
                    )
                }
            case let .contentStart(index):
                guard index >= 0 else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Content start cue index must be non-negative, got \(index)."
                    )
                }
            }

            let nowTime = self.hostClock.now()
            let nowNS: Int64
            do {
                nowNS = try RecordClock.normalizeHostTimestamp(nowTime)
            } catch {
                throw RecordCaptureAdapterError.invalidTimestamp(
                    "Host clock returned an invalid cue timestamp: \(error.localizedDescription)"
                )
            }
            let originNS = recording.sink.clock.originNanoseconds
            guard nowNS >= originNS else {
                throw RecordCaptureAdapterError.invalidTimestamp(
                    "Cue timestamp (\(nowNS) ns) precedes take origin (\(originNS) ns)."
                )
            }
            if let lastCue = recording.lastCueNS, nowNS < lastCue {
                throw RecordCaptureAdapterError.invalidTimestamp(
                    "Cue timestamp (\(nowNS) ns) precedes previous cue (\(lastCue) ns)."
                )
            }

            let cue = RecordCue(kind: kind, clockNanoseconds: nowNS)
            try await recording.sink.appendCue(cue)
            recording.lastCueNS = nowNS
            recording.maxObservedSampleNS.record(nowNS)
            self.activeRecording = recording
            return cue
        }
    }

    /// Runs the two-pass pre-setup permission gate across all configured streams, prepares backends,
    /// creates the capture sink on one shared host clock origin, starts all backends concurrently,
    /// and begins isolated per-stream ingestion.
    public func start(
        configuration: RecordLiveCaptureConfiguration,
        onAudioLevel: (@Sendable (RecordAudioMeterSource, RecordAudioMeterReading) -> Void)? = nil,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)? = nil
    ) async throws {
        try await gate.withLock {
            guard self.lifecycle == .idle else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot start live capture while coordinator is in state '\(self.lifecycle)'."
                )
            }

            let validated = try Self.validateConfiguration(configuration)

            var requiredStreams: [RecordStreamKind] = []
            if validated.effectiveCameraConfig != nil { requiredStreams.append(.camera) }
            if validated.microphoneBackendConfig != nil { requiredStreams.append(.microphone) }
            if validated.effectiveScreenConfig != nil { requiredStreams.append(.screen) }

            // Two-pass pre-setup permission gate across ALL configured streams BEFORE any backend factory,
            // SCShareableContent lookup, or take directory creation.
            try await self.ensurePermissions(for: requiredStreams, policy: configuration.permissionPolicy)

            var cameraBackend: (any RecordCaptureStreamBackend)?
            var micBackend: (any RecordCaptureStreamBackend)?
            var screenBackend: (any RecordCaptureStreamBackend)?
            var cameraGate: CoordinatorEventGate?
            var cameraStream: AsyncStream<RecordCaptureStreamEvent>?
            var micGate: CoordinatorEventGate?
            var micStream: AsyncStream<RecordCaptureStreamEvent>?
            var screenGate: CoordinatorEventGate?
            var screenStream: AsyncStream<RecordCaptureStreamEvent>?
            var createdBackends: [(RecordStreamKind, any RecordCaptureStreamBackend)] = []
            var createdSink: (any RecordCaptureSampleSink)?

            do {
                if let cameraConfig = validated.effectiveCameraConfig {
                    let backend = try self.avBackendFactory.makeCameraBackend(
                        deviceID: configuration.cameraDeviceID,
                        config: cameraConfig
                    )
                    cameraBackend = backend
                    createdBackends.append((.camera, backend))
                }
                if let micConfig = validated.microphoneBackendConfig {
                    let backend = try self.avBackendFactory.makeMicrophoneBackend(
                        deviceID: configuration.microphoneDeviceID,
                        config: micConfig
                    )
                    micBackend = backend
                    createdBackends.append((.microphone, backend))
                }
                if let screenConfig = validated.effectiveScreenConfig,
                   let screenOptions = configuration.screenOptions {
                    let backend = try self.screenBackendFactory.makeScreenBackend(
                        options: screenOptions,
                        config: screenConfig
                    )
                    screenBackend = backend
                    createdBackends.append((.screen, backend))
                }

                // Prepare all configured backends bounded by operationTimeout.
                if let backend = cameraBackend {
                    let (stream, continuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: .bufferingOldest(configuration.videoBufferCapacity)
                    )
                    let eventGate = CoordinatorEventGate(continuation: continuation)
                    cameraStream = stream
                    cameraGate = eventGate
                    try await RecordAVCaptureController.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "prepareBackend",
                        stream: .camera
                    ) {
                        try await backend.prepare { event in
                            eventGate.handle(event)
                        }
                    }
                }

                if let backend = micBackend {
                    let (stream, continuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: .bufferingOldest(configuration.audioBufferCapacity)
                    )
                    let eventGate = CoordinatorEventGate(continuation: continuation)
                    micStream = stream
                    micGate = eventGate
                    try await RecordAVCaptureController.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "prepareBackend",
                        stream: .microphone
                    ) {
                        try await backend.prepare { event in
                            eventGate.handle(event)
                        }
                    }
                }

                if let backend = screenBackend {
                    let capacity = configuration.videoBufferCapacity + configuration.audioBufferCapacity
                    let (stream, continuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: .bufferingOldest(capacity)
                    )
                    let eventGate = CoordinatorEventGate(continuation: continuation)
                    screenStream = stream
                    screenGate = eventGate
                    try await RecordAVCaptureController.runBoundedOperation(
                        configuration.operationTimeout,
                        operationName: "prepareBackend",
                        stream: .screen
                    ) {
                        try await backend.prepare { event in
                            eventGate.handle(event)
                        }
                    }
                }

                let resolvedCameraConfig = validated.effectiveCameraConfig.map { config -> RecordCaptureVideoConfig in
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
                        sourceDevice: metadata,
                        embeddedAudio: config.embeddedAudio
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
                let resolvedScreenConfig = validated.effectiveScreenConfig.map { config -> RecordCaptureVideoConfig in
                    let metadata = screenBackend?.resolvedDeviceMetadata
                        ?? config.sourceDevice
                        ?? configuration.screenOptions?.target.fallbackDeviceMetadata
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
                        sourceDevice: metadata,
                        embeddedAudio: config.embeddedAudio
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

                let initialAttachments = Self.makeInitialSessionAttachments(from: configuration.attachments)

                let writerConfig = RecordCaptureConfiguration(
                    sessionDirectory: configuration.sessionDirectory,
                    name: configuration.name,
                    id: configuration.id,
                    createdAt: configuration.createdAt,
                    clockKind: configuration.clockKind,
                    originTime: originTime,
                    createSessionDirectory: configuration.createSessionDirectory,
                    camera: resolvedCameraConfig,
                    screen: resolvedScreenConfig,
                    microphone: resolvedMicConfig,
                    operationTimeout: configuration.operationTimeout,
                    layoutID: configuration.layoutID,
                    attachments: initialAttachments,
                    cues: []
                )

                let sink = try self.sinkFactory(writerConfig)
                createdSink = sink

                // Start all prepared backends concurrently so streams align tightly on the shared clock.
                let backendsToStart = createdBackends
                let startTimeout = configuration.operationTimeout
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (kind, backend) in backendsToStart {
                        group.addTask {
                            try await RecordAVCaptureController.runBoundedOperation(
                                startTimeout,
                                operationName: "startBackend",
                                stream: kind
                            ) {
                                try await backend.start()
                            }
                        }
                    }
                    do {
                        try await group.waitForAll()
                    } catch {
                        group.cancelAll()
                        throw error
                    }
                }

                let hasAnyAudioSource = micBackend != nil
                    || (screenBackend != nil && resolvedScreenConfig?.embeddedAudio != nil)
                let meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?
                let meterTask: Task<Void, Never>?
                if let onAudioLevel, hasAnyAudioSource {
                    let (meterStream, continuation) = AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.makeStream(
                        bufferingPolicy: .bufferingNewest(64)
                    )
                    meterContinuation = continuation
                    meterTask = Task {
                        for await (source, reading) in meterStream {
                            onAudioLevel(source, reading)
                        }
                    }
                } else {
                    meterContinuation = nil
                    meterTask = nil
                }

                let driftStore = CoordinatorDriftStore(
                    trackCamera: cameraBackend != nil,
                    trackMicrophone: micBackend != nil,
                    trackScreenVideo: screenBackend != nil,
                    trackSystemAudio: screenBackend != nil && resolvedScreenConfig?.embeddedAudio != nil
                )
                let maxObservedSampleNS = CoordinatorAtomicMaxInt64()
                let cameraTrimTracker: CoordinatorCameraAudioTrimTracker? =
                    (resolvedCameraConfig?.embeddedAudio != nil) ? CoordinatorCameraAudioTrimTracker() : nil
                var pipelines: [StreamPipeline] = []

                if let backend = cameraBackend,
                   let stream = cameraStream,
                   let eventGate = cameraGate {
                    let consumer = Self.launchCameraConsumer(
                        stream: stream,
                        eventGate: eventGate,
                        backend: backend,
                        sink: sink,
                        operationTimeout: configuration.operationTimeout,
                        maxObservedSampleNS: maxObservedSampleNS,
                        trimTracker: cameraTrimTracker,
                        driftTracker: driftStore.camera,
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
                   let eventGate = micGate {
                    let cameraEmbeddedContext: CameraEmbeddedAudioContext?
                    if resolvedCameraConfig?.embeddedAudio != nil,
                       let camBackend = cameraBackend,
                       let camGate = cameraGate,
                       let camTrimTracker = cameraTrimTracker {
                        cameraEmbeddedContext = CameraEmbeddedAudioContext(
                            backend: camBackend,
                            eventGate: camGate,
                            trimTracker: camTrimTracker
                        )
                    } else {
                        cameraEmbeddedContext = nil
                    }
                    let fallbackMicConfig: RecordCaptureAudioConfig?
                    if resolvedMicConfig == nil, let backendMicConfig = validated.microphoneBackendConfig {
                        fallbackMicConfig = RecordCaptureAudioConfig(
                            sampleRate: backendMicConfig.sampleRate,
                            channels: backendMicConfig.channels,
                            fileName: backendMicConfig.fileName,
                            sourceDevice: backend.resolvedDeviceMetadata ?? backendMicConfig.sourceDevice
                        )
                    } else {
                        fallbackMicConfig = nil
                    }
                    let consumer = Self.launchMicrophoneConsumer(
                        stream: stream,
                        eventGate: eventGate,
                        backend: backend,
                        standaloneAudioConfig: resolvedMicConfig,
                        fallbackAudioConfig: fallbackMicConfig,
                        cameraEmbeddedContext: cameraEmbeddedContext,
                        sink: sink,
                        operationTimeout: configuration.operationTimeout,
                        maxAudioGapNanoseconds: validated.maxAudioGapNS,
                        maxObservedSampleNS: maxObservedSampleNS,
                        driftTracker: driftStore.microphone,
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

                if let backend = screenBackend,
                   let stream = screenStream,
                   let eventGate = screenGate,
                   let screenConfig = resolvedScreenConfig {
                    let consumer = Self.launchScreenConsumer(
                        stream: stream,
                        eventGate: eventGate,
                        backend: backend,
                        hasEmbeddedAudio: screenConfig.embeddedAudio != nil,
                        sink: sink,
                        operationTimeout: configuration.operationTimeout,
                        maxObservedSampleNS: maxObservedSampleNS,
                        videoDriftTracker: driftStore.screenVideo,
                        audioDriftTracker: driftStore.systemAudio,
                        meterContinuation: meterContinuation,
                        onStreamFault: onStreamFault
                    )
                    pipelines.append(StreamPipeline(
                        kind: .screen,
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
                    maxObservedSampleNS: maxObservedSampleNS,
                    driftStore: driftStore,
                    initialAttachments: initialAttachments,
                    copyAttachments: configuration.copyAttachments,
                    lastCueNS: nil
                )
                self.lifecycle = .recording
            } catch {
                // Full rollback on any prepare, sink, or concurrent start failure/timeout.
                cameraGate?.closeNormally()
                micGate?.closeNormally()
                screenGate?.closeNormally()
                for (kind, backend) in createdBackends.reversed() {
                    _ = await RecordAVCaptureController.runBoundedCleanup(
                        configuration.operationTimeout,
                        operationName: "rollbackStopBackend",
                        stream: kind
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

    /// Stops all healthy capture backends, drains queued samples, finalizes the capture sink,
    /// caches the final drift snapshot, and releases exclusive take ownership. Idempotent once finished.
    @discardableResult
    public func stop(interruption: RecordInterruption? = nil) async throws -> RecordSession {
        try await gate.withLock {
            if self.lifecycle == .finished, let cached = self.cachedFinalSession {
                return cached
            }
            guard self.lifecycle == .recording, let recording = self.activeRecording else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot stop live capture while coordinator is in state '\(self.lifecycle)'."
                )
            }

            self.activeRecording = nil
            var firstTimeout: RecordCaptureAdapterError?

            // 1. Stop every healthy (non-faulted) backend concurrently bounded by operationTimeout.
            let stopTimeouts = await withTaskGroup(
                of: (RecordStreamKind, Bool).self,
                returning: [RecordStreamKind].self
            ) { group in
                for pipeline in recording.pipelines {
                    if pipeline.gate.isFaultedOrStopInitiated {
                        continue
                    }
                    let kind = pipeline.kind
                    let backend = pipeline.backend
                    let timeout = recording.operationTimeout
                    group.addTask {
                        let completed = await RecordAVCaptureController.runBoundedCleanup(
                            timeout,
                            operationName: "stopBackend",
                            stream: kind
                        ) {
                            await backend.stop()
                        }
                        return (kind, completed)
                    }
                }
                var timedOut: [RecordStreamKind] = []
                for await (kind, completed) in group where !completed {
                    timedOut.append(kind)
                }
                return timedOut
            }
            if let timedOutKind = stopTimeouts.first {
                firstTimeout = .backendTimedOut(operation: "stopBackend", stream: timedOutKind)
            }

            // 2. Close event gates so consumer loops drain pre-stop samples and exit.
            for pipeline in recording.pipelines {
                pipeline.gate.closeNormally()
            }

            // 3. Await consumer tasks bounded by operationTimeout.
            for pipeline in recording.pipelines {
                let drained = await RecordAVCaptureController.runBoundedCleanup(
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

            // 4. Finish meter stream and drain meter task bounded by operationTimeout.
            recording.meterContinuation?.finish()
            if let meterTask = recording.meterTask {
                let meterDrained = await RecordAVCaptureController.runBoundedCleanup(
                    recording.operationTimeout,
                    operationName: "drainAudioMeter",
                    stream: nil
                ) {
                    await meterTask.value
                }
                if !meterDrained {
                    meterTask.cancel()
                }
            }

            self.cachedDriftSnapshot = recording.driftStore.snapshot()

            // 5. On any backend stop or consumer drain timeout, ALWAYS abandon sink to release take ownership.
            if let timeoutError = firstTimeout {
                await Task { await recording.sink.abandon() }.value
                self.lifecycle = .cancelled
                throw timeoutError
            }

            // 6. Copy attachments into <take>/attachments/ during finalise when requested,
            // recording per-file copyError without failing the take.
            if recording.copyAttachments, !recording.initialAttachments.isEmpty {
                let copied = Self.copyAttachmentsIntoTake(
                    recording.initialAttachments,
                    takeDirectory: recording.sink.takeDirectory
                )
                try? await recording.sink.updateAttachments(copied)
            }

            // 7. Guard stopTime so it never precedes origin or the highest observed sample/cue timestamp.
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

            // 8. Finalize sink; abandon on error so exclusive take ownership is always released.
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

    /// Immediately cancels active capture, stops backends within `operationTimeout`, abandons the open
    /// take sink to release `RecordTakeOwner`, and remains idempotent.
    public func cancel() async {
        await gate.withLock {
            guard let recording = self.activeRecording else {
                if self.lifecycle == .idle {
                    self.lifecycle = .cancelled
                }
                return
            }

            self.activeRecording = nil
            self.lifecycle = .cancelled
            self.cachedDriftSnapshot = recording.driftStore.snapshot()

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
                _ = await RecordAVCaptureController.runBoundedCleanup(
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

    // MARK: - Per-Stream Consumers

    private static func launchCameraConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: CoordinatorEventGate,
        backend: any RecordCaptureStreamBackend,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxObservedSampleNS: CoordinatorAtomicMaxInt64,
        trimTracker: CoordinatorCameraAudioTrimTracker?,
        driftTracker: LockedDriftTracker?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            var recordedFirstVideo = false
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

                driftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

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
                    if !recordedFirstVideo {
                        recordedFirstVideo = true
                        if let trimBound = trimTracker?.recordCameraFirstVideo(originNS: hostNS) {
                            maxObservedSampleNS.record(trimBound)
                        }
                    }
                    lastHostNS = hostNS
                    lastHostTime = hostTime
                    maxObservedSampleNS.record(hostNS)
                } catch {
                    eventGate.closeNormally()
                    if eventGate.tryClaimFaultStop() {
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
                    }
                    return
                }
            }

            if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                if eventGate.tryClaimFaultStop() {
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
    }

    private static func launchMicrophoneConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: CoordinatorEventGate,
        backend: any RecordCaptureStreamBackend,
        standaloneAudioConfig: RecordCaptureAudioConfig?,
        fallbackAudioConfig: RecordCaptureAudioConfig?,
        cameraEmbeddedContext: CameraEmbeddedAudioContext?,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxAudioGapNanoseconds: Int64,
        maxObservedSampleNS: CoordinatorAtomicMaxInt64,
        driftTracker: LockedDriftTracker?,
        meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            let maxSilenceChunkFrames: Int64 = 16_384
            var lastIncomingHostNS: Int64?
            var lastIncomingHostTime: CMTime?
            var activeStandaloneAudioConfig = standaloneAudioConfig
            var wavFirstHostNS: Int64?
            var wavLastHostNS: Int64?
            var wavWrittenFrames: Int64 = 0
            var wavProcessingFormat: AVAudioFormat?
            var cameraEmbeddedActive = cameraEmbeddedContext != nil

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
                    meterContinuation.yield((.microphone, reading))
                }

                guard buffer.frameLength > 0 else { continue }
                let incomingFrames = Int64(buffer.frameLength)

                if let prevNS = lastIncomingHostNS, let prevTime = lastIncomingHostTime {
                    if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                        continue
                    }
                }

                driftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

                if let audioConfig = activeStandaloneAudioConfig {
                    if let startNS = wavFirstHostNS, let prevNS = wavLastHostNS, let format = wavProcessingFormat {
                        do {
                            let observedSpan = try RecordClock.offsetNanoseconds(from: startNS, to: hostNS)
                            let nextDurationNS = try exactAudioDurationNanoseconds(
                                frameCount: wavWrittenFrames + incomingFrames,
                                sampleRate: audioConfig.sampleRate
                            )

                            if observedSpan > nextDurationNS {
                                let writtenDurationNS = try exactAudioDurationNanoseconds(
                                    frameCount: wavWrittenFrames,
                                    sampleRate: audioConfig.sampleRate
                                )
                                let gapDurationNS = try RecordClock.offsetNanoseconds(
                                    from: writtenDurationNS,
                                    to: observedSpan
                                )
                                let availableSpanNS = try RecordClock.offsetNanoseconds(from: prevNS, to: hostNS)

                                guard gapDurationNS <= maxAudioGapNanoseconds, availableSpanNS >= 2 else {
                                    eventGate.closeNormally()
                                    if eventGate.tryClaimFaultStop() {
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
                                    }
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

                                var remainingSilenceFrames = max(1, targetFramesBeforeIncoming - wavWrittenFrames)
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
                                        frameCount: wavWrittenFrames,
                                        sampleRate: audioConfig.sampleRate
                                    )
                                    let idealSilenceNS = try RecordClock.addNanoseconds(startNS, prevDurationNS)
                                    let minSilenceNS = try RecordClock.addNanoseconds(currentLastNS, 1)
                                    let maxSilenceNS = try RecordClock.offsetNanoseconds(from: remainingChunks, to: hostNS)
                                    let silenceNS = min(maxSilenceNS, max(minSilenceNS, idealSilenceNS))
                                    let silenceSpan = try RecordClock.offsetNanoseconds(from: startNS, to: silenceNS)
                                    let chunkEndDurationNS = try exactAudioDurationNanoseconds(
                                        frameCount: wavWrittenFrames + chunkFrames,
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
                                    wavWrittenFrames += chunkFrames
                                    currentLastNS = silenceNS
                                    wavLastHostNS = silenceNS
                                    maxObservedSampleNS.record(silenceNS)
                                    remainingSilenceFrames -= chunkFrames
                                    remainingChunks -= 1
                                }
                            }

                            try await sink.appendAudio(
                                RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                            )
                            wavWrittenFrames += incomingFrames
                            wavLastHostNS = hostNS
                            maxObservedSampleNS.record(hostNS)
                        } catch {
                            eventGate.closeNormally()
                            if eventGate.tryClaimFaultStop() {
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
                            }
                            return
                        }
                    } else {
                        do {
                            try await sink.appendAudio(
                                RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                            )
                            wavFirstHostNS = hostNS
                            wavLastHostNS = hostNS
                            wavWrittenFrames = incomingFrames
                            wavProcessingFormat = buffer.format
                            maxObservedSampleNS.record(hostNS)
                        } catch {
                            eventGate.closeNormally()
                            if eventGate.tryClaimFaultStop() {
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
                            }
                            return
                        }
                    }
                }

                if cameraEmbeddedActive, let cameraCtx = cameraEmbeddedContext {
                    do {
                        try await sink.appendEmbeddedAudio(
                            RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime),
                            to: .camera
                        )
                        maxObservedSampleNS.record(hostNS)
                        let sampleRate = buffer.format.sampleRate
                        if sampleRate.isFinite, sampleRate > 0 {
                            let oneFrameNS = max(
                                Int64(1),
                                Int64(ceil(Double(RecordClock.nanosecondsPerSecond) / sampleRate))
                            )
                            let bufferDurationNS = Int64(
                                ceil(Double(buffer.frameLength) * Double(RecordClock.nanosecondsPerSecond) / sampleRate)
                            )
                            if let bufferEndNS = try? RecordClock.addNanoseconds(hostNS, bufferDurationNS),
                               let trimBound = cameraCtx.trimTracker.recordMicEmbeddedAudio(
                                   hostNS: hostNS,
                                   bufferEndNS: bufferEndNS,
                                   oneFrameNS: oneFrameNS
                               ) {
                                maxObservedSampleNS.record(trimBound)
                            }
                        }
                    } catch {
                        cameraEmbeddedActive = false
                        let takeAlreadyClosed: Bool
                        let cameraAlreadyStopped: Bool
                        switch error {
                        case RecordCaptureWriterError.takeAlreadyClosed:
                            takeAlreadyClosed = true
                            cameraAlreadyStopped = true
                        case RecordCaptureWriterError.streamNotAcceptingSamples(stream: .camera, status: _):
                            takeAlreadyClosed = false
                            cameraAlreadyStopped = true
                        default:
                            takeAlreadyClosed = false
                            cameraAlreadyStopped = false
                        }
                        if !cameraAlreadyStopped {
                            cameraCtx.eventGate.closeNormally()
                            if cameraCtx.eventGate.tryClaimFaultStop() {
                                await handleStreamFault(
                                    kind: .camera,
                                    reason: .writerFailed,
                                    hostTime: hostTime,
                                    detail: error.localizedDescription,
                                    backend: cameraCtx.backend,
                                    sink: sink,
                                    operationTimeout: operationTimeout,
                                    onStreamFault: onStreamFault
                                )
                            }
                        }

                        // If no standalone voice.wav is active yet and camera.mov can no longer carry
                        // microphone audio, fall back to a standalone voice.wav started at this buffer's
                        // host timestamp. If fallback fails, fault and stop the microphone backend so
                        // audio is never silently discarded.
                        if activeStandaloneAudioConfig == nil {
                            if takeAlreadyClosed {
                                return
                            }
                            var fallbackRegistered = false
                            do {
                                guard let fallbackConfig = fallbackAudioConfig else {
                                    throw RecordCaptureWriterError.streamNotConfigured(.microphone)
                                }
                                try await sink.enableStandaloneMicrophone(fallbackConfig)
                                fallbackRegistered = true
                                try await sink.appendAudio(
                                    RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                                )
                                activeStandaloneAudioConfig = fallbackConfig
                                wavFirstHostNS = hostNS
                                wavLastHostNS = hostNS
                                wavWrittenFrames = incomingFrames
                                wavProcessingFormat = buffer.format
                                maxObservedSampleNS.record(hostNS)
                            } catch let fallbackError {
                                eventGate.closeNormally()
                                if eventGate.tryClaimFaultStop() {
                                    let detail = "Camera audio sink ended and voice.wav fallback failed: \(fallbackError.localizedDescription)"
                                    await handleStreamFault(
                                        kind: .microphone,
                                        reason: .writerFailed,
                                        hostTime: hostTime,
                                        detail: detail,
                                        backend: backend,
                                        sink: sink,
                                        shouldInterruptSink: fallbackRegistered,
                                        operationTimeout: operationTimeout,
                                        onStreamFault: onStreamFault
                                    )
                                }
                                return
                            }
                        }
                    }
                }

                lastIncomingHostNS = hostNS
                lastIncomingHostTime = hostTime
            }

            if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                if eventGate.tryClaimFaultStop() {
                    await handleStreamFault(
                        kind: .microphone,
                        reason: fault.reason,
                        hostTime: fault.hostTime,
                        detail: fault.detail,
                        backend: backend,
                        sink: sink,
                        shouldInterruptSink: activeStandaloneAudioConfig != nil,
                        operationTimeout: operationTimeout,
                        onStreamFault: onStreamFault
                    )
                }
            }
        }
    }

    private static func launchScreenConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: CoordinatorEventGate,
        backend: any RecordCaptureStreamBackend,
        hasEmbeddedAudio: Bool,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxObservedSampleNS: CoordinatorAtomicMaxInt64,
        videoDriftTracker: LockedDriftTracker?,
        audioDriftTracker: LockedDriftTracker?,
        meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            var firstVideoHostNS: Int64?
            var firstVideoHostTime: CMTime?
            var hadEarlyAudioBeforeVideo = false
            var lastVideoHostNS: Int64?
            var lastVideoHostTime: CMTime?
            var lastAudioHostNS: Int64?
            var lastAudioHostTime: CMTime?

            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case let .videoFrame(pixelBuffer, presentationTime, duration, clockMapper):
                    let hostTime: CMTime
                    let hostNS: Int64
                    do {
                        hostTime = try clockMapper?.convertToHostTime(presentationTime) ?? presentationTime
                        hostNS = try RecordClock.normalizeHostTimestamp(hostTime)
                    } catch {
                        continue
                    }

                    if let prevNS = lastVideoHostNS, let prevTime = lastVideoHostTime {
                        if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                            continue
                        }
                    }

                    videoDriftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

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
                            to: .screen
                        )
                        if firstVideoHostNS == nil {
                            firstVideoHostNS = hostNS
                            firstVideoHostTime = hostTime
                        }
                        lastVideoHostNS = hostNS
                        lastVideoHostTime = hostTime
                        maxObservedSampleNS.record(hostNS)
                    } catch {
                        eventGate.closeNormally()
                        eventGate.markFaultStopInitiated()
                        await handleStreamFault(
                            kind: .screen,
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

                case let .audioBuffer(buffer, presentationTime, clockMapper):
                    guard hasEmbeddedAudio else { continue }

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
                        meterContinuation.yield((.systemAudio, reading))
                    }

                    guard buffer.frameLength > 0 else { continue }

                    if let prevNS = lastAudioHostNS, let prevTime = lastAudioHostTime {
                        if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                            continue
                        }
                    }

                    audioDriftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

                    do {
                        try await sink.appendEmbeddedAudio(
                            RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime),
                            to: .screen
                        )
                        if firstVideoHostNS == nil {
                            hadEarlyAudioBeforeVideo = true
                        }
                        lastAudioHostNS = hostNS
                        lastAudioHostTime = hostTime
                        maxObservedSampleNS.record(hostNS)
                        if !hadEarlyAudioBeforeVideo,
                           let videoOriginNS = firstVideoHostNS,
                           let videoOriginTime = firstVideoHostTime,
                           (hostNS < videoOriginNS || CMTimeCompare(hostTime, videoOriginTime) < 0) {
                            let sampleRate = buffer.format.sampleRate
                            if sampleRate.isFinite, sampleRate > 0 {
                                let oneFrameNS = max(
                                    Int64(1),
                                    Int64(ceil(Double(RecordClock.nanosecondsPerSecond) / sampleRate))
                                )
                                let bufferDurationNS = Int64(
                                    ceil(Double(buffer.frameLength) * Double(RecordClock.nanosecondsPerSecond) / sampleRate)
                                )
                                if let bufferEndNS = try? RecordClock.addNanoseconds(hostNS, bufferDurationNS),
                                   bufferEndNS > videoOriginNS,
                                   let roundedTrimBound = try? RecordClock.addNanoseconds(videoOriginNS, oneFrameNS) {
                                    maxObservedSampleNS.record(min(bufferEndNS, roundedTrimBound))
                                }
                            }
                        }
                    } catch {
                        eventGate.closeNormally()
                        eventGate.markFaultStopInitiated()
                        await handleStreamFault(
                            kind: .screen,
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

                case .fault:
                    break
                }
            }

            if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                eventGate.markFaultStopInitiated()
                await handleStreamFault(
                    kind: .screen,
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
        shouldInterruptSink: Bool = true,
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

        // Interrupt and checkpoint the faulted stream immediately while surviving streams continue.
        if shouldInterruptSink {
            try? await sink.interruptStream(kind, reason: reason, at: validHostTime, detail: detail)
        }

        _ = await RecordAVCaptureController.runBoundedCleanup(
            operationTimeout,
            operationName: "stopFaultedBackend",
            stream: kind
        ) {
            await backend.stop()
        }

        let session = await sink.currentSession()
        let reportedInterruption: RecordInterruption
        if shouldInterruptSink, let stored = session.streams[kind]?.interruption {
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

    // MARK: - Two-Pass Permission Gate & Validation

    private func ensurePermissions(
        for streams: [RecordStreamKind],
        policy: RecordCapturePermissionPolicy
    ) async throws {
        var undeterminedStreams: [RecordStreamKind] = []

        // Pass 1: inspect ALL configured streams before prompting any stream.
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

        // Pass 2: fail immediately under .checkOnly, or prompt undetermined streams under .requestIfNeeded.
        switch policy {
        case .checkOnly:
            throw RecordCaptureAdapterError.permissionDenied(
                stream: undeterminedStreams[0],
                status: .notDetermined
            )
        case .requestIfNeeded:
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

    private struct ValidatedLiveConfig {
        let maxAudioGapNS: Int64
        let effectiveCameraConfig: RecordCaptureVideoConfig?
        let microphoneBackendConfig: RecordCaptureAudioConfig?
        let effectiveScreenConfig: RecordCaptureVideoConfig?
    }

    private static func validateConfiguration(
        _ configuration: RecordLiveCaptureConfiguration
    ) throws -> ValidatedLiveConfig {
        guard !configuration.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !configuration.name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Session name must be non-empty without control characters."
            )
        }
        guard configuration.camera != nil || configuration.microphone != nil || configuration.screen != nil else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "At least one stream (camera, microphone, or screen) must be configured."
            )
        }

        if let microphone = configuration.microphone {
            guard microphone.sampleRate.isFinite, microphone.sampleRate > 0, microphone.channels > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Microphone sampleRate and channels must be positive."
                )
            }
        }

        var effectiveCameraConfig: RecordCaptureVideoConfig?
        if let camera = configuration.camera {
            try validateVideoConfig(camera, kind: .camera)
            if let embedded = camera.embeddedAudio {
                if let microphone = configuration.microphone {
                    guard embedded.sampleRate == microphone.sampleRate,
                          embedded.channels == microphone.channels else {
                        throw RecordCaptureAdapterError.invalidConfiguration(
                            "Camera embedded audio format (\(embedded.sampleRate) Hz, \(embedded.channels) ch) must match microphone format (\(microphone.sampleRate) Hz, \(microphone.channels) ch)."
                        )
                    }
                    if let duplicateOf = embedded.duplicateOf, duplicateOf != .microphone {
                        throw RecordCaptureAdapterError.invalidConfiguration(
                            "Camera embedded microphone audio can only mark duplicateOf 'microphone', got '\(duplicateOf.rawValue)'."
                        )
                    }
                    let normalizedEmbedded = RecordCaptureEmbeddedAudioConfig(
                        content: embedded.content,
                        codec: embedded.codec,
                        sampleRate: embedded.sampleRate,
                        channels: embedded.channels,
                        bitRate: embedded.bitRate,
                        duplicateOf: embedded.duplicateOf ?? .microphone,
                        maxEarlyBufferSamples: embedded.maxEarlyBufferSamples
                    )
                    effectiveCameraConfig = RecordCaptureVideoConfig(
                        width: camera.width,
                        height: camera.height,
                        codec: camera.codec,
                        nominalFrameRate: camera.nominalFrameRate,
                        colorSpace: camera.colorSpace,
                        isVariableFrameRate: camera.isVariableFrameRate,
                        rotationDegrees: camera.rotationDegrees,
                        fileName: camera.fileName,
                        fragmentInterval: camera.fragmentInterval,
                        sourceDevice: camera.sourceDevice,
                        embeddedAudio: normalizedEmbedded
                    )
                } else {
                    if let duplicateOf = embedded.duplicateOf {
                        throw RecordCaptureAdapterError.invalidConfiguration(
                            "Camera embedded audio marks duplicateOf '\(duplicateOf.rawValue)', which is not configured in this capture."
                        )
                    }
                    effectiveCameraConfig = camera
                }
            } else {
                effectiveCameraConfig = camera
            }
        }

        let microphoneBackendConfig: RecordCaptureAudioConfig?
        if let microphone = configuration.microphone {
            microphoneBackendConfig = microphone
        } else if let cameraEmbedded = effectiveCameraConfig?.embeddedAudio {
            microphoneBackendConfig = RecordCaptureAudioConfig(
                sampleRate: cameraEmbedded.sampleRate,
                channels: cameraEmbedded.channels
            )
        } else {
            microphoneBackendConfig = nil
        }

        var effectiveScreenConfig: RecordCaptureVideoConfig?
        if let screen = configuration.screen {
            guard let screenOptions = configuration.screenOptions else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Screen capture configuration requires screenOptions."
                )
            }
            try RecordScreenCaptureHelpers.validateOptions(screenOptions, videoConfig: screen)
            let resolvedEmbedded: RecordCaptureEmbeddedAudioConfig?
            if let explicitEmbedded = screen.embeddedAudio {
                guard screenOptions.capturesSystemAudio else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Screen embedded audio requires screenOptions.capturesSystemAudio to be true."
                    )
                }
                guard explicitEmbedded.sampleRate == screenOptions.audioSampleRate,
                      explicitEmbedded.channels == screenOptions.audioChannels else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Screen embedded audio format (\(explicitEmbedded.sampleRate) Hz, \(explicitEmbedded.channels) ch) must match screenOptions (\(screenOptions.audioSampleRate) Hz, \(screenOptions.audioChannels) ch)."
                    )
                }
                resolvedEmbedded = explicitEmbedded
            } else if screenOptions.capturesSystemAudio {
                resolvedEmbedded = RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: screenOptions.audioSampleRate,
                    channels: screenOptions.audioChannels
                )
            } else {
                resolvedEmbedded = nil
            }
            let combinedScreen = RecordCaptureVideoConfig(
                width: screen.width,
                height: screen.height,
                codec: screen.codec,
                nominalFrameRate: screen.nominalFrameRate,
                colorSpace: screen.colorSpace,
                isVariableFrameRate: screen.isVariableFrameRate,
                rotationDegrees: screen.rotationDegrees,
                fileName: screen.fileName,
                fragmentInterval: screen.fragmentInterval,
                sourceDevice: screen.sourceDevice,
                embeddedAudio: resolvedEmbedded
            )
            try validateVideoConfig(combinedScreen, kind: .screen)
            effectiveScreenConfig = combinedScreen
        } else if configuration.screenOptions != nil {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "screenOptions cannot be provided when screen video config is nil."
            )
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

        return ValidatedLiveConfig(
            maxAudioGapNS: durationToNanoseconds(configuration.maxAudioGapDuration),
            effectiveCameraConfig: effectiveCameraConfig,
            microphoneBackendConfig: microphoneBackendConfig,
            effectiveScreenConfig: effectiveScreenConfig
        )
    }

    private static func validateVideoConfig(
        _ config: RecordCaptureVideoConfig,
        kind: RecordStreamKind
    ) throws {
        guard config.width > 0, config.height > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "\(kind.rawValue) video dimensions must be positive."
            )
        }
        if let fps = config.nominalFrameRate {
            guard fps.isFinite, fps > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) nominalFrameRate must be finite and positive."
                )
            }
        }
        if let rotation = config.rotationDegrees {
            guard [0, 90, 180, 270].contains(rotation) else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) rotationDegrees must be 0, 90, 180, or 270."
                )
            }
        }
        if let interval = config.fragmentInterval {
            guard TimelineTimeMath.isTimelineTime(interval), interval > .zero else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) fragmentInterval must be a positive finite timeline CMTime."
                )
            }
        }
        if let embedded = config.embeddedAudio {
            switch kind {
            case .screen:
                guard embedded.content == .systemAudio else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Screen embedded audio content must be 'system-audio'."
                    )
                }
            case .camera:
                guard embedded.content == .microphone else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Camera embedded audio content must be 'microphone'."
                    )
                }
            case .microphone:
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Microphone stream cannot configure embedded audio."
                )
            }
            guard embedded.sampleRate.isFinite, embedded.sampleRate > 0, embedded.channels > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio sampleRate and channels must be positive."
                )
            }
            guard embedded.maxEarlyBufferSamples > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio maxEarlyBufferSamples must be positive."
                )
            }
            if let bitRate = embedded.bitRate, bitRate <= 0 {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio bitRate must be positive."
                )
            }
            if let duplicateOf = embedded.duplicateOf, duplicateOf == kind {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio cannot mark itself as duplicateOf."
                )
            }
        }
    }

    // MARK: - Attachment Reference & Finalise-Time Copy Helpers

    private static func makeInitialSessionAttachments(
        from planned: [RecordPlannedAttachment]
    ) -> [RecordSessionAttachment] {
        var backgroundIndex = 0
        var contentIndex = 0
        var result: [RecordSessionAttachment] = []
        result.reserveCapacity(planned.count)
        for item in planned {
            let trimmed = item.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                continue
            }
            let idx: Int
            switch item.role {
            case .background:
                idx = backgroundIndex
                backgroundIndex += 1
            case .content:
                idx = contentIndex
                contentIndex += 1
            }
            result.append(
                RecordSessionAttachment(
                    role: item.role,
                    index: idx,
                    originalPath: trimmed,
                    copiedFileName: nil,
                    copyError: nil
                )
            )
        }
        return result
    }

    private static func copyAttachmentsIntoTake(
        _ attachments: [RecordSessionAttachment],
        takeDirectory: URL
    ) -> [RecordSessionAttachment] {
        let manager = FileManager.default
        let attachmentsDir = takeDirectory.appendingPathComponent("attachments", isDirectory: true)
        do {
            try manager.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        } catch {
            let message = "Failed to create attachments directory: \(error.localizedDescription)"
            return attachments.map { item in
                RecordSessionAttachment(
                    role: item.role,
                    index: item.index,
                    originalPath: item.originalPath,
                    copiedFileName: nil,
                    copyError: message
                )
            }
        }

        var usedNames: Set<String> = []
        return attachments.map { item in
            let sourceURL = URL(fileURLWithPath: item.originalPath)
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory) else {
                return RecordSessionAttachment(
                    role: item.role,
                    index: item.index,
                    originalPath: item.originalPath,
                    copiedFileName: nil,
                    copyError: "Attachment file not found: \(item.originalPath)"
                )
            }
            guard !isDirectory.boolValue else {
                return RecordSessionAttachment(
                    role: item.role,
                    index: item.index,
                    originalPath: item.originalPath,
                    copiedFileName: nil,
                    copyError: "Attachment path is a directory, not a file: \(item.originalPath)"
                )
            }

            let leaf = uniqueAttachmentFileName(
                for: sourceURL,
                in: attachmentsDir,
                usedLowercasedNames: &usedNames
            )
            let destURL = attachmentsDir.appendingPathComponent(leaf, isDirectory: false)
            do {
                try manager.copyItem(at: sourceURL, to: destURL)
                return RecordSessionAttachment(
                    role: item.role,
                    index: item.index,
                    originalPath: item.originalPath,
                    copiedFileName: "attachments/\(leaf)",
                    copyError: nil
                )
            } catch {
                return RecordSessionAttachment(
                    role: item.role,
                    index: item.index,
                    originalPath: item.originalPath,
                    copiedFileName: nil,
                    copyError: error.localizedDescription
                )
            }
        }
    }

    private static func uniqueAttachmentFileName(
        for sourceURL: URL,
        in attachmentsDir: URL,
        usedLowercasedNames: inout Set<String>
    ) -> String {
        let rawName = sourceURL.lastPathComponent
        let sanitized = String(rawName.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F
                || scalar == "/" || scalar == "\\" || scalar == ":" {
                return "_"
            }
            return Character(scalar)
        })
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
        let baseSafe = sanitized.isEmpty ? "attachment" : String(sanitized)
        let safeURL = URL(fileURLWithPath: baseSafe)
        let rawExt = safeURL.pathExtension
        let rawStem = rawExt.isEmpty ? baseSafe : safeURL.deletingPathExtension().lastPathComponent
        let stem = rawStem.isEmpty ? "attachment" : rawStem

        var counter = 1
        while true {
            let candidateStem = counter == 1 ? stem : "\(stem)-\(counter)"
            let candidate = rawExt.isEmpty ? candidateStem : "\(candidateStem).\(rawExt)"
            let lower = candidate.lowercased()
            let destPath = attachmentsDir.appendingPathComponent(candidate, isDirectory: false).path
            let isValidName = (try? RecordSessionPath.validateLocalFileName(candidate)) != nil
            if isValidName,
               !usedLowercasedNames.contains(lower),
               !FileManager.default.fileExists(atPath: destPath) {
                usedLowercasedNames.insert(lower)
                return candidate
            }
            counter += 1
        }
    }

    // MARK: - Audio Timing & Silence-Fill Helpers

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
}

// MARK: - Internal Drift & Concurrency Primitives

private final class LockedDriftTracker: @unchecked Sendable {
    private let stream: RecordStreamKind
    private let lock = NSLock()
    private var tracker = RecordCaptureClockDriftTracker()
    private var latestObservation: RecordCaptureClockDriftObservation?
    private var sampleCount: Int = 0

    init(stream: RecordStreamKind) {
        self.stream = stream
    }

    func record(sourceTime: CMTime, hostTime: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        do {
            let observation = try tracker.observe(sourceTime: sourceTime, hostTime: hostTime)
            sampleCount += 1
            if let observation {
                latestObservation = observation
            }
        } catch {
            // Non-advancing or invalid pairs are ignored by drift tracking.
        }
    }

    func snapshot() -> RecordStreamDriftSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return RecordStreamDriftSnapshot(
            stream: stream,
            initialAnchor: tracker.initialAnchor,
            latestAnchor: tracker.latestAnchor,
            latestObservation: latestObservation,
            sampleCount: sampleCount
        )
    }
}

private final class CoordinatorDriftStore: Sendable {
    let camera: LockedDriftTracker?
    let microphone: LockedDriftTracker?
    let screenVideo: LockedDriftTracker?
    let systemAudio: LockedDriftTracker?

    init(
        trackCamera: Bool,
        trackMicrophone: Bool,
        trackScreenVideo: Bool,
        trackSystemAudio: Bool
    ) {
        self.camera = trackCamera ? LockedDriftTracker(stream: .camera) : nil
        self.microphone = trackMicrophone ? LockedDriftTracker(stream: .microphone) : nil
        self.screenVideo = trackScreenVideo ? LockedDriftTracker(stream: .screen) : nil
        self.systemAudio = trackSystemAudio ? LockedDriftTracker(stream: .screen) : nil
    }

    func snapshot() -> RecordLiveCaptureDriftSnapshot {
        RecordLiveCaptureDriftSnapshot(
            camera: camera?.snapshot(),
            microphone: microphone?.snapshot(),
            screenVideo: screenVideo?.snapshot(),
            systemAudio: systemAudio?.snapshot()
        )
    }
}

private struct CoordinatorPendingFault: Sendable {
    let reason: RecordInterruptionReason
    let hostTime: CMTime?
    let detail: String?
}

private final class CoordinatorEventGate: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<RecordCaptureStreamEvent>.Continuation
    private var acceptingEvents = true
    private var pendingFault: CoordinatorPendingFault?
    private var faulted = false
    private var faultStopInitiated = false

    init(continuation: AsyncStream<RecordCaptureStreamEvent>.Continuation) {
        self.continuation = continuation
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

    func tryClaimFaultStop() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if faultStopInitiated {
            return false
        }
        faultStopInitiated = true
        return true
    }

    func handle(_ event: RecordCaptureStreamEvent) {
        let action: (() -> Void)?
        lock.lock()
        if !acceptingEvents {
            action = nil
        } else if case let .fault(reason, hostTime, detail) = event {
            acceptingEvents = false
            faulted = true
            pendingFault = CoordinatorPendingFault(reason: reason, hostTime: hostTime, detail: detail)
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

    func takePendingFault() -> CoordinatorPendingFault? {
        lock.lock()
        defer { lock.unlock() }
        let fault = pendingFault
        pendingFault = nil
        return fault
    }
}

private final class CoordinatorCameraAudioTrimTracker: @unchecked Sendable {
    private struct PendingBuffer {
        let hostNS: Int64
        let bufferEndNS: Int64
        let oneFrameNS: Int64
    }

    private let lock = NSLock()
    private var firstVideoOriginNS: Int64?
    private var pendingPreVideoBuffers: [PendingBuffer] = []

    func recordCameraFirstVideo(originNS: Int64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard firstVideoOriginNS == nil else { return nil }
        firstVideoOriginNS = originNS
        var maxTrimBound: Int64?
        for entry in pendingPreVideoBuffers where entry.hostNS < originNS && entry.bufferEndNS > originNS {
            if let rounded = try? RecordClock.addNanoseconds(originNS, entry.oneFrameNS) {
                let bound = min(entry.bufferEndNS, rounded)
                maxTrimBound = maxTrimBound.map { max($0, bound) } ?? bound
            }
        }
        pendingPreVideoBuffers.removeAll()
        return maxTrimBound
    }

    func recordMicEmbeddedAudio(hostNS: Int64, bufferEndNS: Int64, oneFrameNS: Int64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        if let originNS = firstVideoOriginNS {
            guard hostNS < originNS, bufferEndNS > originNS else { return nil }
            guard let rounded = try? RecordClock.addNanoseconds(originNS, oneFrameNS) else { return nil }
            return min(bufferEndNS, rounded)
        }
        if pendingPreVideoBuffers.count >= 128 {
            pendingPreVideoBuffers.removeFirst()
        }
        pendingPreVideoBuffers.append(PendingBuffer(hostNS: hostNS, bufferEndNS: bufferEndNS, oneFrameNS: oneFrameNS))
        return nil
    }
}

private final class CoordinatorAtomicMaxInt64: @unchecked Sendable {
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

private final class CoordinatorAsyncSerialGate: @unchecked Sendable {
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
