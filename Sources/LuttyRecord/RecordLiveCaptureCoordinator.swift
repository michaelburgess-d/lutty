import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os
import LuttyCore
import LuttyFoundation

// MARK: - Live Multi-Stream Capture Configuration & Telemetry Types

/// Audio source identifier for live multi-stream meter readings.
public enum RecordAudioMeterSource: String, Codable, CaseIterable, Hashable, Sendable {
    case microphone
    case systemAudio = "system-audio"
    /// The microphone's own level while the recording leaves it out, so Lutty can say "you're muted". Only the
    /// level is passed on; the sound itself is replaced with silence before anything is written.
    case mutedMicrophone = "muted-microphone"
}

/// Sendable box carrying an accepted live video frame from `RecordLiveCaptureCoordinator`
/// to external frame taps (such as Stream's `LiveCompositor` during "Record while on air").
public struct RecordVideoFrameTapBox: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let hostNanoseconds: Int64

    public init(pixelBuffer: CVPixelBuffer, hostNanoseconds: Int64) {
        self.pixelBuffer = pixelBuffer
        self.hostNanoseconds = hostNanoseconds
    }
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
    /// Small live video queue capacity keeping ScreenCaptureKit's IOSurface pool and AVFoundation's
    /// camera buffer pool from ever starving under encoder or disk backpressure.
    public static let liveVideoBufferCapacity = 3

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
    /// Optional 0-based hardware input channel index to isolate (`Input 1` = `0`, `Input 2` = `1`) when
    /// microphone audio is embedded into `camera.mov` without a standalone `voice.wav` (UX-290).
    public let microphoneSelectedInputChannel: Int?
    public let screen: RecordCaptureVideoConfig?
    public let screenOptions: RecordScreenCaptureOptions?
    public let permissionPolicy: RecordCapturePermissionPolicy
    public let operationTimeout: Duration
    public let maxAudioGapDuration: Duration
    public let videoBufferCapacity: Int
    public let audioBufferCapacity: Int
    /// When `true`, camera and screen video streams use `.bufferingNewest(videoBufferCapacity)`
    /// so live IOSurface pools never starve; defaults to `false` for deterministic synthetic burst tests.
    public let dropOldestVideoFramesWhenFull: Bool
    /// Optional override for the static-screen VFR fragment-flush heartbeat interval (defaults to
    /// `screen.fragmentInterval` when screen recording runs without embedded system audio).
    public let staticScreenHeartbeatInterval: Duration?
    public let layoutID: String?
    public let attachments: [RecordPlannedAttachment]
    public let copyAttachments: Bool
    /// Optional Stage 4 pointer-telemetry sampling configuration (samples pointer positions only, no click tap).
    public let pointerLogConfiguration: RecordPointerSamplingConfiguration?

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
        microphoneSelectedInputChannel: Int? = nil,
        screen: RecordCaptureVideoConfig? = nil,
        screenOptions: RecordScreenCaptureOptions? = nil,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(15),
        maxAudioGapDuration: Duration = .seconds(5),
        videoBufferCapacity: Int = 128,
        audioBufferCapacity: Int = 256,
        dropOldestVideoFramesWhenFull: Bool = false,
        staticScreenHeartbeatInterval: Duration? = nil,
        layoutID: String? = nil,
        attachments: [RecordPlannedAttachment] = [],
        copyAttachments: Bool = false,
        pointerLogConfiguration: RecordPointerSamplingConfiguration? = nil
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
        self.microphoneSelectedInputChannel = microphoneSelectedInputChannel
        self.screen = screen
        self.screenOptions = screenOptions
        self.permissionPolicy = permissionPolicy
        self.operationTimeout = operationTimeout
        self.maxAudioGapDuration = maxAudioGapDuration
        self.videoBufferCapacity = videoBufferCapacity
        self.audioBufferCapacity = audioBufferCapacity
        self.dropOldestVideoFramesWhenFull = dropOldestVideoFramesWhenFull
        self.staticScreenHeartbeatInterval = staticScreenHeartbeatInterval
        self.layoutID = layoutID
        self.attachments = attachments
        self.copyAttachments = copyAttachments
        self.pointerLogConfiguration = pointerLogConfiguration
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
        let eventGate: RecordStreamEventGate
        let trimTracker: CoordinatorCameraAudioTrimTracker
    }

    private struct StreamPipeline {
        let kind: RecordStreamKind
        let backend: any RecordCaptureStreamBackend
        let gate: any CoordinatorEventGate
        let consumerTasks: [Task<Void, Never>]
        let heartbeatTask: Task<Void, Never>?
        let releaseResources: (@Sendable () -> Void)?

        init(
            kind: RecordStreamKind,
            backend: any RecordCaptureStreamBackend,
            gate: any CoordinatorEventGate,
            consumerTasks: [Task<Void, Never>],
            heartbeatTask: Task<Void, Never>? = nil,
            releaseResources: (@Sendable () -> Void)? = nil
        ) {
            self.kind = kind
            self.backend = backend
            self.gate = gate
            self.consumerTasks = consumerTasks
            self.heartbeatTask = heartbeatTask
            self.releaseResources = releaseResources
        }
    }

    private struct ActiveRecording {
        let sink: any RecordCaptureSampleSink
        let operationTimeout: Duration
        let pipelines: [StreamPipeline]
        let meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?
        let meterTask: Task<Void, Never>?
        let maxObservedSampleNS: RecordAtomicMaxInt64
        let driftStore: CoordinatorDriftStore
        let initialAttachments: [RecordSessionAttachment]
        let copyAttachments: Bool
        var lastCueNS: Int64?
        let pointerLogWriter: RecordPointerLogWriter?
        let pointerSamplingTask: Task<Void, Never>?
    }

    private let authorizer: any RecordCapturePermissionAuthorizer
    private let avBackendFactory: any RecordCaptureBackendFactory
    private let screenBackendFactory: any RecordScreenCaptureBackendFactory
    private let hostClock: any RecordCaptureHostClock
    private let pointerSampler: (any RecordPointerSampler)?
    private let sinkFactory: @Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink
    private let gate = RecordAsyncSerialGate()
    private let microphoneMuteFlag = LockedMicrophoneMuteFlag()

    private var lifecycle: State = .idle
    private var activeRecording: ActiveRecording?
    private var cachedFinalSession: RecordSession?
    private var cachedDriftSnapshot = RecordLiveCaptureDriftSnapshot()

    public init(
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        avBackendFactory: any RecordCaptureBackendFactory = SystemRecordCaptureBackendFactory(),
        screenBackendFactory: any RecordScreenCaptureBackendFactory = SystemRecordScreenCaptureBackendFactory(),
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock(),
        pointerSampler: (any RecordPointerSampler)? = nil,
        sinkFactory: (@Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink)? = nil
    ) {
        self.authorizer = authorizer
        self.avBackendFactory = avBackendFactory
        self.screenBackendFactory = screenBackendFactory
        self.hostClock = hostClock
        self.pointerSampler = pointerSampler
        self.sinkFactory = sinkFactory ?? { config in
            try RecordCaptureWriter.start(configuration: config)
        }
    }

    deinit {
        let recording = activeRecording
        activeRecording = nil
        guard let recording else { return }

        recording.pointerSamplingTask?.cancel()
        recording.pointerLogWriter?.close()

        var backendsToStop: [(RecordStreamKind, any RecordCaptureStreamBackend)] = []
        for pipeline in recording.pipelines {
            pipeline.heartbeatTask?.cancel()
            pipeline.releaseResources?()
            pipeline.gate.closeNormally()
            for task in pipeline.consumerTasks {
                task.cancel()
            }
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
                _ = await RecordBoundedOperation.runBoundedCleanup(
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

    public var isMicrophoneMuted: Bool {
        microphoneMuteFlag.isMuted
    }

    public func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuteFlag.setMuted(muted)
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
        try await gate.withLockCancellable {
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
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)? = nil,
        onVideoFrame: (@Sendable (RecordStreamKind, RecordVideoFrameTapBox) -> Void)? = nil
    ) async throws {
        try await gate.withLockCancellable {
            guard self.lifecycle == .idle else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot start live capture while coordinator is in state '\(self.lifecycle)'."
                )
            }

            let validated = try Self.validateConfiguration(configuration)

            var requiredStreams: [RecordStreamKind] = []
            if validated.effectiveCameraConfig != nil { requiredStreams.append(.camera) }
            if validated.microphoneBackendConfig != nil { requiredStreams.append(.microphone) }
            if validated.effectiveScreenConfig != nil, configuration.screenOptions?.prebuiltFilter == nil {
                requiredStreams.append(.screen)
            }

            // Two-pass pre-setup permission gate across ALL configured streams BEFORE any backend factory,
            // SCShareableContent lookup, or take directory creation.
            // (Skipped for `.screen` when a picker-supplied `prebuiltFilter` is provided.)
            try await self.ensurePermissions(for: requiredStreams, policy: configuration.permissionPolicy)

            var cameraBackend: (any RecordCaptureStreamBackend)?
            var micBackend: (any RecordCaptureStreamBackend)?
            var screenBackend: (any RecordCaptureStreamBackend)?
            var cameraGate: RecordStreamEventGate?
            var cameraStream: AsyncStream<RecordCaptureStreamEvent>?
            var micGate: RecordStreamEventGate?
            var micStream: AsyncStream<RecordCaptureStreamEvent>?
            var screenGate: SplitScreenEventGate?
            var screenVideoStream: AsyncStream<RecordCaptureStreamEvent>?
            var screenAudioStream: AsyncStream<RecordCaptureStreamEvent>?
            var createdBackends: [(RecordStreamKind, any RecordCaptureStreamBackend)] = []
            var createdSink: (any RecordCaptureSampleSink)?
            var createdPointerWriter: RecordPointerLogWriter?
            var createdPointerTask: Task<Void, Never>?

            let videoBufferingPolicy: AsyncStream<RecordCaptureStreamEvent>.Continuation.BufferingPolicy =
                configuration.dropOldestVideoFramesWhenFull
                    ? .bufferingNewest(configuration.videoBufferCapacity)
                    : .bufferingOldest(configuration.videoBufferCapacity)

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
                        bufferingPolicy: videoBufferingPolicy
                    )
                    let eventGate = RecordStreamEventGate(continuation: continuation)
                    cameraStream = stream
                    cameraGate = eventGate
                    try await RecordBoundedOperation.runBoundedOperation(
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
                    let eventGate = RecordStreamEventGate(continuation: continuation)
                    micStream = stream
                    micGate = eventGate
                    try await RecordBoundedOperation.runBoundedOperation(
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
                    let (videoStream, videoContinuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: videoBufferingPolicy
                    )
                    let screenAudioCapacity = max(4096, configuration.audioBufferCapacity)
                    let (audioStream, audioContinuation) = AsyncStream<RecordCaptureStreamEvent>.makeStream(
                        bufferingPolicy: .bufferingOldest(screenAudioCapacity)
                    )
                    let eventGate = SplitScreenEventGate(
                        videoContinuation: videoContinuation,
                        audioContinuation: audioContinuation
                    )
                    screenVideoStream = videoStream
                    screenAudioStream = audioStream
                    screenGate = eventGate
                    try await RecordBoundedOperation.runBoundedOperation(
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
                    let rotation = config.rotationDegrees ?? cameraBackend?.resolvedRotationDegrees
                    return RecordCaptureVideoConfig(
                        width: config.width,
                        height: config.height,
                        codec: config.codec,
                        nominalFrameRate: config.nominalFrameRate,
                        colorSpace: config.colorSpace,
                        isVariableFrameRate: config.isVariableFrameRate,
                        rotationDegrees: rotation,
                        fileName: config.fileName,
                        fragmentInterval: config.fragmentInterval,
                        sourceDevice: metadata,
                        embeddedAudio: config.embeddedAudio,
                        averageBitRate: config.averageBitRate,
                        maxKeyFrameIntervalSeconds: config.maxKeyFrameIntervalSeconds,
                        backpressurePolicy: config.backpressurePolicy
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
                        ?? configuration.screenOptions?.prebuiltFilter?.deviceMetadata
                        ?? configuration.screenOptions?.target.fallbackDeviceMetadata
                    let resolvedSize = screenBackend?.resolvedPixelSize
                    return RecordCaptureVideoConfig(
                        width: resolvedSize?.width ?? config.width,
                        height: resolvedSize?.height ?? config.height,
                        codec: config.codec,
                        nominalFrameRate: config.nominalFrameRate,
                        colorSpace: config.colorSpace,
                        isVariableFrameRate: config.isVariableFrameRate,
                        rotationDegrees: config.rotationDegrees,
                        fileName: config.fileName,
                        fragmentInterval: config.fragmentInterval,
                        sourceDevice: metadata,
                        embeddedAudio: config.embeddedAudio,
                        averageBitRate: config.averageBitRate,
                        maxKeyFrameIntervalSeconds: config.maxKeyFrameIntervalSeconds,
                        backpressurePolicy: config.backpressurePolicy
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
                if let pointerConfig = configuration.pointerLogConfiguration {
                    try pointerConfig.validate()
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
                    screen: resolvedScreenConfig,
                    microphone: resolvedMicConfig,
                    operationTimeout: configuration.operationTimeout,
                    layoutID: configuration.layoutID,
                    attachments: initialAttachments,
                    cues: [],
                    pointerLogFileName: configuration.pointerLogConfiguration?.fileName
                )

                let sink = try self.sinkFactory(writerConfig)
                createdSink = sink

                if let pointerConfig = configuration.pointerLogConfiguration {
                    let writer = try RecordPointerLogWriter(
                        inTakeDirectory: sink.takeDirectory,
                        configuration: pointerConfig
                    )
                    createdPointerWriter = writer
                    if writerConfig.pointerLogFileName != pointerConfig.fileName {
                        try? await sink.setPointerLogFileName(pointerConfig.fileName)
                    }
                }

                // Start all prepared backends concurrently so streams align tightly on the shared clock.
                let backendsToStart = createdBackends
                let startTimeout = configuration.operationTimeout
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (kind, backend) in backendsToStart {
                        group.addTask {
                            try await RecordBoundedOperation.runBoundedOperation(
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
                let maxObservedSampleNS = RecordAtomicMaxInt64()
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
                        onStreamFault: onStreamFault,
                        onVideoFrame: onVideoFrame
                    )
                    pipelines.append(StreamPipeline(
                        kind: .camera,
                        backend: backend,
                        gate: eventGate,
                        consumerTasks: [consumer]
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
                        microphoneMuteFlag: self.microphoneMuteFlag,
                        onStreamFault: onStreamFault
                    )
                    pipelines.append(StreamPipeline(
                        kind: .microphone,
                        backend: backend,
                        gate: eventGate,
                        consumerTasks: [consumer]
                    ))
                }

                if let backend = screenBackend,
                   let videoStream = screenVideoStream,
                   let audioStream = screenAudioStream,
                   let eventGate = screenGate,
                   let screenConfig = resolvedScreenConfig {
                    let screenTrimTracker: CoordinatorCameraAudioTrimTracker? =
                        (screenConfig.embeddedAudio != nil) ? CoordinatorCameraAudioTrimTracker() : nil

                    let audioConsumer: Task<Void, Never>?
                    if let embeddedAudio = screenConfig.embeddedAudio {
                        audioConsumer = Self.launchScreenAudioConsumer(
                            stream: audioStream,
                            eventGate: eventGate,
                            embeddedAudioConfig: embeddedAudio,
                            sink: sink,
                            maxObservedSampleNS: maxObservedSampleNS,
                            trimTracker: screenTrimTracker,
                            audioDriftTracker: driftStore.systemAudio,
                            meterContinuation: meterContinuation
                        )
                    } else {
                        eventGate.closeAudioOnly()
                        audioConsumer = nil
                    }

                    let heartbeatInterval: Duration?
                    if screenConfig.embeddedAudio == nil,
                       let fragmentInterval = screenConfig.fragmentInterval,
                       TimelineTimeMath.isTimelineTime(fragmentInterval),
                       fragmentInterval > .zero {
                        if let customInterval = configuration.staticScreenHeartbeatInterval {
                            heartbeatInterval = customInterval
                        } else {
                            let fragSeconds = fragmentInterval.seconds
                            heartbeatInterval = (fragSeconds.isFinite && fragSeconds > 0)
                                ? .seconds(fragSeconds)
                                : nil
                        }
                    } else {
                        heartbeatInterval = nil
                    }

                    let staticFrameState: ScreenStaticFrameState? = heartbeatInterval != nil ? ScreenStaticFrameState() : nil
                    let screenAppendGate: RecordAsyncSerialGate? = heartbeatInterval != nil ? RecordAsyncSerialGate() : nil

                    let heartbeatTask: Task<Void, Never>?
                    if let heartbeatInterval,
                       let staticFrameState,
                       let screenAppendGate {
                        heartbeatTask = Self.launchStaticScreenHeartbeat(
                            interval: heartbeatInterval,
                            staticFrameState: staticFrameState,
                            appendGate: screenAppendGate,
                            eventGate: eventGate,
                            backend: backend,
                            sink: sink,
                            hostClock: self.hostClock,
                            operationTimeout: configuration.operationTimeout,
                            maxObservedSampleNS: maxObservedSampleNS,
                            videoDriftTracker: driftStore.screenVideo,
                            onStreamFault: onStreamFault
                        )
                    } else {
                        heartbeatTask = nil
                    }

                    let videoConsumer = Self.launchScreenVideoConsumer(
                        stream: videoStream,
                        eventGate: eventGate,
                        backend: backend,
                        audioConsumerTask: audioConsumer,
                        heartbeatTask: heartbeatTask,
                        staticFrameState: staticFrameState,
                        appendGate: screenAppendGate,
                        sink: sink,
                        operationTimeout: configuration.operationTimeout,
                        maxObservedSampleNS: maxObservedSampleNS,
                        trimTracker: screenTrimTracker,
                        videoDriftTracker: driftStore.screenVideo,
                        onStreamFault: onStreamFault,
                        onVideoFrame: onVideoFrame
                    )
                    var screenConsumers: [Task<Void, Never>] = [videoConsumer]
                    if let audioConsumer {
                        screenConsumers.append(audioConsumer)
                    }
                    pipelines.append(StreamPipeline(
                        kind: .screen,
                        backend: backend,
                        gate: eventGate,
                        consumerTasks: screenConsumers,
                        heartbeatTask: heartbeatTask,
                        releaseResources: staticFrameState.map { state in
                            { @Sendable in state.clear() }
                        }
                    ))
                }

                if let pointerConfig = configuration.pointerLogConfiguration,
                   let pointerWriter = createdPointerWriter {
                    let sampler = self.pointerSampler ?? SystemRecordPointerSampler()
                    let clock = self.hostClock
                    let originNS = sink.clock.originNanoseconds
                    let interval = Duration.nanoseconds(pointerConfig.intervalNanoseconds)
                    createdPointerTask = Task<Void, Never> {
                        while !Task.isCancelled {
                            let now = clock.now()
                            if let nowNS = try? RecordClock.normalizeHostTimestamp(now),
                               nowNS >= originNS,
                               let sample = sampler.samplePointer(at: nowNS) {
                                _ = try? pointerWriter.append(sample)
                            }
                            try? await Task.sleep(for: interval)
                        }
                    }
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
                    lastCueNS: nil,
                    pointerLogWriter: createdPointerWriter,
                    pointerSamplingTask: createdPointerTask
                )
                self.lifecycle = .recording
            } catch {
                // Full rollback on any prepare, sink, or concurrent start failure/timeout.
                createdPointerTask?.cancel()
                createdPointerWriter?.close()
                cameraGate?.closeNormally()
                micGate?.closeNormally()
                screenGate?.closeNormally()
                for (kind, backend) in createdBackends.reversed() {
                    _ = await RecordBoundedOperation.runBoundedCleanup(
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
                        let completed = await RecordBoundedOperation.runBoundedCleanup(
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

            // 2. Cancel static-screen heartbeats, release retained pixel buffers, and close event gates
            // so consumer loops drain pre-stop samples and exit.
            for pipeline in recording.pipelines {
                pipeline.heartbeatTask?.cancel()
                pipeline.releaseResources?()
                pipeline.gate.closeNormally()
            }

            // 3. Await heartbeat and consumer tasks bounded by operationTimeout.
            for pipeline in recording.pipelines {
                if let heartbeatTask = pipeline.heartbeatTask {
                    _ = await RecordBoundedOperation.runBoundedCleanup(
                        recording.operationTimeout,
                        operationName: "drainHeartbeatTask",
                        stream: pipeline.kind
                    ) {
                        await heartbeatTask.value
                    }
                }
                for consumerTask in pipeline.consumerTasks {
                    let drained = await RecordBoundedOperation.runBoundedCleanup(
                        recording.operationTimeout,
                        operationName: "drainStreamConsumer",
                        stream: pipeline.kind
                    ) {
                        await consumerTask.value
                    }
                    if !drained {
                        consumerTask.cancel()
                        if !pipeline.gate.isFaultedOrStopInitiated, firstTimeout == nil {
                            firstTimeout = .backendTimedOut(operation: "drainStreamConsumer", stream: pipeline.kind)
                        }
                    }
                }
            }

            // 4. Finish pointer sampler, meter stream, and drain tasks bounded by operationTimeout.
            recording.pointerSamplingTask?.cancel()
            if let pointerTask = recording.pointerSamplingTask {
                _ = await RecordBoundedOperation.runBoundedCleanup(
                    recording.operationTimeout,
                    operationName: "drainPointerSampler",
                    stream: nil
                ) {
                    await pointerTask.value
                }
            }
            recording.pointerLogWriter?.close()

            recording.meterContinuation?.finish()
            if let meterTask = recording.meterTask {
                let meterDrained = await RecordBoundedOperation.runBoundedCleanup(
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

            let finalDriftSnapshot = recording.driftStore.snapshot()
            self.cachedDriftSnapshot = finalDriftSnapshot

            // 5. On any backend stop or consumer drain timeout, ALWAYS abandon sink to release take ownership.
            if let timeoutError = firstTimeout {
                await Task { await recording.sink.abandon() }.value
                self.lifecycle = .cancelled
                throw timeoutError
            }

            // 5b. Persist measured source-to-host clock drift telemetry into the sink before finishing.
            await Self.persistDriftSnapshot(finalDriftSnapshot, to: recording.sink)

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
                pipeline.heartbeatTask?.cancel()
                pipeline.releaseResources?()
                pipeline.gate.closeNormally()
                for task in pipeline.consumerTasks {
                    task.cancel()
                }
            }
            recording.pointerSamplingTask?.cancel()
            recording.pointerLogWriter?.close()
            recording.meterContinuation?.finish()
            recording.meterTask?.cancel()

            for pipeline in recording.pipelines {
                if pipeline.gate.hasFaultStopInitiated {
                    continue
                }
                _ = await RecordBoundedOperation.runBoundedCleanup(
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
        eventGate: RecordStreamEventGate,
        backend: any RecordCaptureStreamBackend,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxObservedSampleNS: RecordAtomicMaxInt64,
        trimTracker: CoordinatorCameraAudioTrimTracker?,
        driftTracker: LockedDriftTracker?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?,
        onVideoFrame: (@Sendable (RecordStreamKind, RecordVideoFrameTapBox) -> Void)? = nil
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
                onVideoFrame?(
                    .camera,
                    RecordVideoFrameTapBox(pixelBuffer: pixelBuffer, hostNanoseconds: hostNS)
                )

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
                            driftTracker: driftTracker,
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
                        driftTracker: driftTracker,
                        operationTimeout: operationTimeout,
                        onStreamFault: onStreamFault
                    )
                }
            }
        }
    }

    private static func launchMicrophoneConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: RecordStreamEventGate,
        backend: any RecordCaptureStreamBackend,
        standaloneAudioConfig: RecordCaptureAudioConfig?,
        fallbackAudioConfig: RecordCaptureAudioConfig?,
        cameraEmbeddedContext: CameraEmbeddedAudioContext?,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxAudioGapNanoseconds: Int64,
        maxObservedSampleNS: RecordAtomicMaxInt64,
        driftTracker: LockedDriftTracker?,
        meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?,
        microphoneMuteFlag: LockedMicrophoneMuteFlag,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            let maxSilenceChunkFrames: Int64 = 16_384
            var lastIncomingHostNS: Int64?
            var lastIncomingHostTime: CMTime?
            var activeStandaloneAudioConfig = standaloneAudioConfig
            var wavFirstHostNS: Int64?
            var wavLastHostNS: Int64?
            var wavPreviousHostEndNS: Int64?
            var wavWrittenFrames: Int64 = 0
            var wavProcessingFormat: AVAudioFormat?
            var cameraEmbeddedActive = cameraEmbeddedContext != nil

            let targetAudioConfig = standaloneAudioConfig ?? fallbackAudioConfig
            let normalizer: RecordAudioFormatNormalizer?
            if let targetAudioConfig {
                normalizer = RecordAudioFormatNormalizer(
                    sampleRate: targetAudioConfig.sampleRate,
                    channels: targetAudioConfig.channels
                )
            } else {
                normalizer = nil
            }

            for await event in stream {
                if Task.isCancelled { break }
                guard case let .audioBuffer(rawBuffer, presentationTime, clockMapper) = event else {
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

                let effectiveRawBuffer: AVAudioPCMBuffer
                if microphoneMuteFlag.isMuted,
                   rawBuffer.frameLength > 0,
                   let silence = makeSilenceBuffer(format: rawBuffer.format, frameCount: rawBuffer.frameLength) {
                    effectiveRawBuffer = silence
                } else {
                    effectiveRawBuffer = rawBuffer
                }

                if let meterContinuation {
                    let reading = RecordAudioLevelMeter.measure(effectiveRawBuffer, at: hostNS)
                    meterContinuation.yield((.microphone, reading))
                    if microphoneMuteFlag.isMuted {
                        meterContinuation.yield((.mutedMicrophone, RecordAudioLevelMeter.measure(rawBuffer, at: hostNS)))
                    }
                }

                guard effectiveRawBuffer.frameLength > 0 else { continue }

                if let prevNS = lastIncomingHostNS, let prevTime = lastIncomingHostTime {
                    if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                        continue
                    }
                }

                driftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

                let buffer: AVAudioPCMBuffer
                if let normalizer {
                    do {
                        buffer = try normalizer.normalize(effectiveRawBuffer)
                    } catch {
                        eventGate.closeNormally()
                        if eventGate.tryClaimFaultStop() {
                            if cameraEmbeddedActive {
                                cameraEmbeddedActive = false
                                try? await sink.interruptEmbeddedAudio(
                                    on: .camera,
                                    reason: .writerFailed,
                                    at: hostTime,
                                    detail: error.localizedDescription
                                )
                            }
                            await handleStreamFault(
                                kind: .microphone,
                                reason: .writerFailed,
                                hostTime: hostTime,
                                detail: error.localizedDescription,
                                backend: backend,
                                sink: sink,
                                shouldInterruptSink: activeStandaloneAudioConfig != nil,
                                driftTracker: driftTracker,
                                operationTimeout: operationTimeout,
                                onStreamFault: onStreamFault
                            )
                        }
                        return
                    }
                } else {
                    buffer = effectiveRawBuffer
                }

                guard buffer.frameLength > 0 else { continue }
                let incomingFrames = Int64(buffer.frameLength)

                if let audioConfig = activeStandaloneAudioConfig {
                    if let startNS = wavFirstHostNS,
                       let prevNS = wavLastHostNS,
                       let prevEndNS = wavPreviousHostEndNS,
                       let format = wavProcessingFormat {
                        do {
                            let observedSpan = try RecordClock.offsetNanoseconds(from: startNS, to: hostNS)
                            let incomingDurationNS = try exactAudioDurationNanoseconds(
                                frameCount: incomingFrames,
                                sampleRate: audioConfig.sampleRate
                            )
                            let writtenDurationNS = try exactAudioDurationNanoseconds(
                                frameCount: wavWrittenFrames,
                                sampleRate: audioConfig.sampleRate
                            )
                            let nextDurationNS = try exactAudioDurationNanoseconds(
                                frameCount: wavWrittenFrames + incomingFrames,
                                sampleRate: audioConfig.sampleRate
                            )

                            let perBufferGapNS: Int64 = hostNS > prevEndNS ? (hostNS - prevEndNS) : 0
                            let trueDropThresholdNS = max(
                                Int64(50_000_000),
                                Int64(Double(incomingDurationNS) * 1.5)
                            )
                            let isTruePacketDrop = perBufferGapNS > trueDropThresholdNS
                                && observedSpan > writtenDurationNS
                            let exceedsWriterDriftCeiling = observedSpan > nextDurationNS
                                && (observedSpan - nextDurationNS) > RecordCaptureWriter.maxUnfilledAudioDriftToleranceNanoseconds

                            var wavBufferToWrite = buffer
                            if isTruePacketDrop || exceedsWriterDriftCeiling {
                                let gapDurationNS = try RecordClock.offsetNanoseconds(
                                    from: writtenDurationNS,
                                    to: observedSpan
                                )
                                let availableSpanNS = try RecordClock.offsetNanoseconds(from: prevNS, to: hostNS)

                                guard gapDurationNS <= maxAudioGapNanoseconds, availableSpanNS >= 2 else {
                                    eventGate.closeNormally()
                                    if eventGate.tryClaimFaultStop() {
                                        let detail = "Audio gap (\(gapDurationNS) ns) exceeded maximum allowed gap (\(maxAudioGapNanoseconds) ns)."
                                        if cameraEmbeddedActive {
                                            cameraEmbeddedActive = false
                                            try? await sink.interruptEmbeddedAudio(
                                                on: .camera,
                                                reason: .captureError,
                                                at: hostTime,
                                                detail: detail
                                            )
                                        }
                                        await handleStreamFault(
                                            kind: .microphone,
                                            reason: .captureError,
                                            hostTime: hostTime,
                                            detail: detail,
                                            backend: backend,
                                            sink: sink,
                                            driftTracker: driftTracker,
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

                                wavBufferToWrite = applyingLeadingFadeInRamp(to: buffer)
                            }

                            try await sink.appendAudio(
                                RecordCaptureAudioSample(buffer: wavBufferToWrite, presentationTime: hostTime)
                            )
                            wavWrittenFrames += incomingFrames
                            wavLastHostNS = hostNS
                            wavPreviousHostEndNS = try RecordClock.addNanoseconds(hostNS, incomingDurationNS)
                            maxObservedSampleNS.record(hostNS)
                        } catch {
                            eventGate.closeNormally()
                            if eventGate.tryClaimFaultStop() {
                                if cameraEmbeddedActive {
                                    cameraEmbeddedActive = false
                                    try? await sink.interruptEmbeddedAudio(
                                        on: .camera,
                                        reason: .writerFailed,
                                        at: hostTime,
                                        detail: error.localizedDescription
                                    )
                                }
                                await handleStreamFault(
                                    kind: .microphone,
                                    reason: .writerFailed,
                                    hostTime: hostTime,
                                    detail: error.localizedDescription,
                                    backend: backend,
                                    sink: sink,
                                    driftTracker: driftTracker,
                                    operationTimeout: operationTimeout,
                                    onStreamFault: onStreamFault
                                )
                            }
                            return
                        }
                    } else {
                        do {
                            let incomingDurationNS = try exactAudioDurationNanoseconds(
                                frameCount: incomingFrames,
                                sampleRate: audioConfig.sampleRate
                            )
                            try await sink.appendAudio(
                                RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                            )
                            wavFirstHostNS = hostNS
                            wavLastHostNS = hostNS
                            wavPreviousHostEndNS = try RecordClock.addNanoseconds(hostNS, incomingDurationNS)
                            wavWrittenFrames = incomingFrames
                            wavProcessingFormat = buffer.format
                            maxObservedSampleNS.record(hostNS)
                        } catch {
                            eventGate.closeNormally()
                            if eventGate.tryClaimFaultStop() {
                                if cameraEmbeddedActive {
                                    cameraEmbeddedActive = false
                                    try? await sink.interruptEmbeddedAudio(
                                        on: .camera,
                                        reason: .writerFailed,
                                        at: hostTime,
                                        detail: error.localizedDescription
                                    )
                                }
                                await handleStreamFault(
                                    kind: .microphone,
                                    reason: .writerFailed,
                                    hostTime: hostTime,
                                    detail: error.localizedDescription,
                                    backend: backend,
                                    sink: sink,
                                    driftTracker: driftTracker,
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
                                let incomingDurationNS = try exactAudioDurationNanoseconds(
                                    frameCount: incomingFrames,
                                    sampleRate: fallbackConfig.sampleRate
                                )
                                try await sink.enableStandaloneMicrophone(fallbackConfig)
                                fallbackRegistered = true
                                try await sink.appendAudio(
                                    RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime)
                                )
                                activeStandaloneAudioConfig = fallbackConfig
                                wavFirstHostNS = hostNS
                                wavLastHostNS = hostNS
                                wavPreviousHostEndNS = try RecordClock.addNanoseconds(hostNS, incomingDurationNS)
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
                                        driftTracker: driftTracker,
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
                    if cameraEmbeddedActive {
                        cameraEmbeddedActive = false
                        let validHostTime: CMTime?
                        if let ht = fault.hostTime, (try? RecordClock.normalizeHostTimestamp(ht)) != nil {
                            validHostTime = ht
                        } else {
                            validHostTime = nil
                        }
                        try? await sink.interruptEmbeddedAudio(
                            on: .camera,
                            reason: fault.reason,
                            at: validHostTime,
                            detail: fault.detail
                        )
                    }
                    await handleStreamFault(
                        kind: .microphone,
                        reason: fault.reason,
                        hostTime: fault.hostTime,
                        detail: fault.detail,
                        backend: backend,
                        sink: sink,
                        shouldInterruptSink: activeStandaloneAudioConfig != nil,
                        driftTracker: driftTracker,
                        operationTimeout: operationTimeout,
                        onStreamFault: onStreamFault
                    )
                }
            }
        }
    }

    private static func launchScreenVideoConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: SplitScreenEventGate,
        backend: any RecordCaptureStreamBackend,
        audioConsumerTask: Task<Void, Never>?,
        heartbeatTask: Task<Void, Never>?,
        staticFrameState: ScreenStaticFrameState?,
        appendGate: RecordAsyncSerialGate?,
        sink: any RecordCaptureSampleSink,
        operationTimeout: Duration,
        maxObservedSampleNS: RecordAtomicMaxInt64,
        trimTracker: CoordinatorCameraAudioTrimTracker?,
        videoDriftTracker: LockedDriftTracker?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?,
        onVideoFrame: (@Sendable (RecordStreamKind, RecordVideoFrameTapBox) -> Void)? = nil
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            defer {
                staticFrameState?.clear()
            }
            var recordedFirstVideo = false
            var lastVideoHostNS: Int64?
            var lastVideoHostTime: CMTime?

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

                let validDuration: CMTime?
                if let duration, TimelineTimeMath.isTimelineTime(duration), duration > .zero {
                    validDuration = duration
                } else {
                    validDuration = nil
                }

                let currentLastNS = lastVideoHostNS
                let currentLastTime = lastVideoHostTime
                func appendFrame() async throws -> Bool {
                    let prevNS = staticFrameState?.lastTimestamp?.hostNS ?? currentLastNS
                    let prevTime = staticFrameState?.lastTimestamp?.hostTime ?? currentLastTime
                    if let prevNS, let prevTime {
                        if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                            return false
                        }
                    }

                    videoDriftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

                    try await sink.appendVideo(
                        RecordCaptureVideoSample(
                            pixelBuffer: pixelBuffer,
                            presentationTime: hostTime,
                            duration: validDuration
                        ),
                        to: .screen
                    )
                    staticFrameState?.recordFrame(
                        pixelBuffer: pixelBuffer,
                        hostNS: hostNS,
                        hostTime: hostTime
                    )
                    return true
                }

                do {
                    let appended: Bool
                    if let appendGate {
                        appended = try await appendGate.withLock {
                            try await appendFrame()
                        }
                    } else {
                        appended = try await appendFrame()
                    }
                    guard appended else { continue }
                    onVideoFrame?(
                        .screen,
                        RecordVideoFrameTapBox(pixelBuffer: pixelBuffer, hostNanoseconds: hostNS)
                    )

                    if !recordedFirstVideo {
                        recordedFirstVideo = true
                        if let trimBound = trimTracker?.recordCameraFirstVideo(originNS: hostNS) {
                            maxObservedSampleNS.record(trimBound)
                        }
                    }
                    lastVideoHostNS = hostNS
                    lastVideoHostTime = hostTime
                    maxObservedSampleNS.record(hostNS)
                } catch {
                    heartbeatTask?.cancel()
                    staticFrameState?.clear()
                    eventGate.closeNormally()
                    if let audioConsumerTask {
                        _ = await RecordBoundedOperation.runBoundedCleanup(
                            operationTimeout,
                            operationName: "drainScreenAudioOnVideoFault",
                            stream: .screen
                        ) {
                            await audioConsumerTask.value
                        }
                    }
                    if eventGate.tryClaimFaultStop() {
                        await handleStreamFault(
                            kind: .screen,
                            reason: .writerFailed,
                            hostTime: hostTime,
                            detail: error.localizedDescription,
                            backend: backend,
                            sink: sink,
                            driftTracker: videoDriftTracker,
                            operationTimeout: operationTimeout,
                            onStreamFault: onStreamFault
                        )
                    }
                    return
                }
            }

            if !Task.isCancelled, let fault = eventGate.takePendingFault() {
                heartbeatTask?.cancel()
                staticFrameState?.clear()
                if let audioConsumerTask {
                    _ = await RecordBoundedOperation.runBoundedCleanup(
                        operationTimeout,
                        operationName: "drainScreenAudioOnBackendFault",
                        stream: .screen
                    ) {
                        await audioConsumerTask.value
                    }
                }
                if eventGate.tryClaimFaultStop() {
                    await handleStreamFault(
                        kind: .screen,
                        reason: fault.reason,
                        hostTime: fault.hostTime,
                        detail: fault.detail,
                        backend: backend,
                        sink: sink,
                        driftTracker: videoDriftTracker,
                        operationTimeout: operationTimeout,
                        onStreamFault: onStreamFault
                    )
                }
            }
        }
    }

    private static func launchScreenAudioConsumer(
        stream: AsyncStream<RecordCaptureStreamEvent>,
        eventGate: SplitScreenEventGate,
        embeddedAudioConfig: RecordCaptureEmbeddedAudioConfig,
        sink: any RecordCaptureSampleSink,
        maxObservedSampleNS: RecordAtomicMaxInt64,
        trimTracker: CoordinatorCameraAudioTrimTracker?,
        audioDriftTracker: LockedDriftTracker?,
        meterContinuation: AsyncStream<(RecordAudioMeterSource, RecordAudioMeterReading)>.Continuation?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            var lastAudioHostNS: Int64?
            var lastAudioHostTime: CMTime?
            let normalizer = RecordAudioFormatNormalizer(
                sampleRate: embeddedAudioConfig.sampleRate,
                channels: embeddedAudioConfig.channels
            )

            for await event in stream {
                if Task.isCancelled { break }
                guard case let .audioBuffer(rawBuffer, presentationTime, clockMapper) = event else {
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
                    let reading = RecordAudioLevelMeter.measure(rawBuffer, at: hostNS)
                    meterContinuation.yield((.systemAudio, reading))
                }

                guard rawBuffer.frameLength > 0 else { continue }

                if let prevNS = lastAudioHostNS, let prevTime = lastAudioHostTime {
                    if hostNS <= prevNS || CMTimeCompare(hostTime, prevTime) <= 0 {
                        continue
                    }
                }

                audioDriftTracker?.record(sourceTime: presentationTime, hostTime: hostTime)

                let buffer: AVAudioPCMBuffer
                if let normalizer {
                    do {
                        buffer = try normalizer.normalize(rawBuffer)
                    } catch {
                        // System audio conversion failure MUST NOT kill screen.mov video:
                        // disable embedded audio ingestion and record an embedded-audio interruption.
                        eventGate.closeAudioOnly()
                        try? await sink.interruptEmbeddedAudio(
                            on: .screen,
                            reason: .writerFailed,
                            at: hostTime,
                            detail: error.localizedDescription
                        )
                        return
                    }
                } else {
                    buffer = rawBuffer
                }
                guard buffer.frameLength > 0 else { continue }

                do {
                    try await sink.appendEmbeddedAudio(
                        RecordCaptureAudioSample(buffer: buffer, presentationTime: hostTime),
                        to: .screen
                    )
                    lastAudioHostNS = hostNS
                    lastAudioHostTime = hostTime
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
                           let trimBound = trimTracker?.recordMicEmbeddedAudio(
                               hostNS: hostNS,
                               bufferEndNS: bufferEndNS,
                               oneFrameNS: oneFrameNS
                           ) {
                            maxObservedSampleNS.record(trimBound)
                        }
                    }
                } catch {
                    // System audio writer fault MUST NOT kill screen.mov video:
                    // disable embedded audio ingestion and record an embedded-audio interruption.
                    eventGate.closeAudioOnly()
                    try? await sink.interruptEmbeddedAudio(
                        on: .screen,
                        reason: .writerFailed,
                        at: hostTime,
                        detail: error.localizedDescription
                    )
                    return
                }
            }
        }
    }

    private static func launchStaticScreenHeartbeat(
        interval: Duration,
        staticFrameState: ScreenStaticFrameState,
        appendGate: RecordAsyncSerialGate,
        eventGate: SplitScreenEventGate,
        backend: any RecordCaptureStreamBackend,
        sink: any RecordCaptureSampleSink,
        hostClock: any RecordCaptureHostClock,
        operationTimeout: Duration,
        maxObservedSampleNS: RecordAtomicMaxInt64,
        videoDriftTracker: LockedDriftTracker?,
        onStreamFault: (@Sendable (RecordStreamKind, RecordInterruption) -> Void)?
    ) -> Task<Void, Never> {
        Task<Void, Never> {
            defer {
                staticFrameState.clear()
            }
            var observedGeneration: UInt64 = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                if Task.isCancelled || eventGate.isFaultedOrStopInitiated {
                    break
                }

                let shouldStopLoop = await appendGate.withLock { () async -> Bool in
                    guard !Task.isCancelled, !eventGate.isFaultedOrStopInitiated else {
                        return true
                    }
                    guard let snapshot = staticFrameState.snapshotIfIdle(since: observedGeneration) else {
                        observedGeneration = staticFrameState.currentGeneration
                        return false
                    }
                    observedGeneration = snapshot.generation

                    let candidateTime = hostClock.now()
                    guard let candidateNS = try? RecordClock.normalizeHostTimestamp(candidateTime),
                          candidateNS > snapshot.lastHostNS,
                          CMTimeCompare(candidateTime, snapshot.lastHostTime) > 0 else {
                        return false
                    }

                    do {
                        try await sink.appendVideo(
                            RecordCaptureVideoSample(
                                pixelBuffer: snapshot.pixelBuffer,
                                presentationTime: candidateTime,
                                duration: nil
                            ),
                            to: .screen
                        )
                        staticFrameState.updateTimestamp(hostNS: candidateNS, hostTime: candidateTime)
                        maxObservedSampleNS.record(candidateNS)
                        return false
                    } catch {
                        staticFrameState.clear()
                        if case RecordCaptureWriterError.takeAlreadyClosed = error {
                            return true
                        }
                        if case RecordCaptureWriterError.streamNotAcceptingSamples(stream: .screen, status: _) = error {
                            return true
                        }
                        eventGate.closeNormally()
                        if eventGate.tryClaimFaultStop() {
                            await handleStreamFault(
                                kind: .screen,
                                reason: .writerFailed,
                                hostTime: candidateTime,
                                detail: error.localizedDescription,
                                backend: backend,
                                sink: sink,
                                driftTracker: videoDriftTracker,
                                operationTimeout: operationTimeout,
                                onStreamFault: onStreamFault
                            )
                        }
                        return true
                    }
                }
                if shouldStopLoop {
                    break
                }
            }
        }
    }

    private static func persistDriftSnapshot(
        _ snapshot: RecordLiveCaptureDriftSnapshot,
        to sink: any RecordCaptureSampleSink
    ) async {
        if let obs = snapshot.camera?.latestObservation {
            await sink.recordClockDrift(for: .camera, driftPPM: obs.driftPPM, rateRatio: obs.rateRatio)
        }
        if let obs = snapshot.microphone?.latestObservation {
            await sink.recordClockDrift(for: .microphone, driftPPM: obs.driftPPM, rateRatio: obs.rateRatio)
        }
        if let obs = snapshot.screenVideo?.latestObservation ?? snapshot.systemAudio?.latestObservation {
            await sink.recordClockDrift(for: .screen, driftPPM: obs.driftPPM, rateRatio: obs.rateRatio)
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
        driftTracker: LockedDriftTracker? = nil,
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

        if let obs = driftTracker?.snapshot().latestObservation {
            await sink.recordClockDrift(for: kind, driftPPM: obs.driftPPM, rateRatio: obs.rateRatio)
        }

        // Interrupt and checkpoint the faulted stream immediately while surviving streams continue.
        if shouldInterruptSink {
            try? await sink.interruptStream(kind, reason: reason, at: validHostTime, detail: detail)
        }

        _ = await RecordBoundedOperation.runBoundedCleanup(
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

    struct ValidatedLiveConfig {
        let maxAudioGapNS: Int64
        let effectiveCameraConfig: RecordCaptureVideoConfig?
        let microphoneBackendConfig: RecordCaptureAudioConfig?
        let effectiveScreenConfig: RecordCaptureVideoConfig?
    }

    static func validateConfiguration(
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
                        maxEarlyBufferSamples: embedded.maxEarlyBufferSamples,
                        maxEarlyBufferDurationSeconds: embedded.maxEarlyBufferDurationSeconds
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
                        embeddedAudio: normalizedEmbedded,
                        averageBitRate: camera.averageBitRate,
                        maxKeyFrameIntervalSeconds: camera.maxKeyFrameIntervalSeconds,
                        backpressurePolicy: camera.backpressurePolicy,
                        preferHDR: camera.preferHDR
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
                channels: cameraEmbedded.channels,
                selectedInputChannel: configuration.microphoneSelectedInputChannel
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
                embeddedAudio: resolvedEmbedded,
                averageBitRate: screen.averageBitRate,
                maxKeyFrameIntervalSeconds: screen.maxKeyFrameIntervalSeconds,
                backpressurePolicy: screen.backpressurePolicy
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
        if let heartbeatInterval = configuration.staticScreenHeartbeatInterval, heartbeatInterval <= .zero {
            throw RecordCaptureAdapterError.invalidConfiguration("Static screen heartbeat interval must be positive.")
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

    /// Returns a copy of `buffer` with a smooth 2 ms raised-cosine fade-in ramp (~96 frames at 48 kHz,
    /// capped at half the buffer length) on its leading edge to eliminate hard zero-step clicks after
    /// a silence-filled true packet drop.
    internal static func applyingLeadingFadeInRamp(
        to buffer: AVAudioPCMBuffer,
        fadeDurationSeconds: Double = 0.002
    ) -> AVAudioPCMBuffer {
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameLength > 1, channelCount > 0 else { return buffer }

        let sampleRate = buffer.format.sampleRate
        let requestedRamp = (sampleRate.isFinite && sampleRate > 0)
            ? max(1, Int((sampleRate * fadeDurationSeconds).rounded()))
            : 1
        let rampFrames = min(frameLength / 2, requestedRamp)
        guard rampFrames > 0 else { return buffer }

        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return buffer
        }
        copy.frameLength = buffer.frameLength

        let srcList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return buffer }
        for idx in 0..<srcList.count {
            guard let srcData = srcList[idx].mData,
                  let dstData = dstList[idx].mData else {
                return buffer
            }
            let bytes = Int(min(srcList[idx].mDataByteSize, dstList[idx].mDataByteSize))
            if bytes > 0 {
                memcpy(dstData, srcData, bytes)
            }
        }

        let rampDenom = Double(rampFrames)
        if !copy.format.isInterleaved {
            switch copy.format.commonFormat {
            case .pcmFormatFloat32:
                if let channels = copy.floatChannelData {
                    for frame in 0..<rampFrames {
                        let gain = Float(0.5 * (1.0 - cos(.pi * Double(frame) / rampDenom)))
                        for ch in 0..<channelCount {
                            channels[ch][frame] *= gain
                        }
                    }
                }
            case .pcmFormatInt16:
                if let channels = copy.int16ChannelData {
                    for frame in 0..<rampFrames {
                        let gain = 0.5 * (1.0 - cos(.pi * Double(frame) / rampDenom))
                        for ch in 0..<channelCount {
                            channels[ch][frame] = Int16((Double(channels[ch][frame]) * gain).rounded())
                        }
                    }
                }
            case .pcmFormatInt32:
                if let channels = copy.int32ChannelData {
                    for frame in 0..<rampFrames {
                        let gain = 0.5 * (1.0 - cos(.pi * Double(frame) / rampDenom))
                        for ch in 0..<channelCount {
                            channels[ch][frame] = Int32((Double(channels[ch][frame]) * gain).rounded())
                        }
                    }
                }
            default:
                break
            }
        } else if let data = dstList[0].mData {
            switch copy.format.commonFormat {
            case .pcmFormatFloat32:
                let samples = data.assumingMemoryBound(to: Float.self)
                for frame in 0..<rampFrames {
                    let gain = Float(0.5 * (1.0 - cos(.pi * Double(frame) / rampDenom)))
                    let base = frame * channelCount
                    for ch in 0..<channelCount {
                        samples[base + ch] *= gain
                    }
                }
            case .pcmFormatInt16:
                let samples = data.assumingMemoryBound(to: Int16.self)
                for frame in 0..<rampFrames {
                    let gain = 0.5 * (1.0 - cos(.pi * Double(frame) / rampDenom))
                    let base = frame * channelCount
                    for ch in 0..<channelCount {
                        samples[base + ch] = Int16((Double(samples[base + ch]) * gain).rounded())
                    }
                }
            case .pcmFormatInt32:
                let samples = data.assumingMemoryBound(to: Int32.self)
                for frame in 0..<rampFrames {
                    let gain = 0.5 * (1.0 - cos(.pi * Double(frame) / rampDenom))
                    let base = frame * channelCount
                    for ch in 0..<channelCount {
                        samples[base + ch] = Int32((Double(samples[base + ch]) * gain).rounded())
                    }
                }
            default:
                break
            }
        }

        return copy
    }
}

// MARK: - Stateful AVAudioConverter Normalization

/// Zero-copy passthrough when the incoming `AVAudioPCMBuffer.format` already matches the target format;
/// lazily creates/rebuilds an `AVAudioConverter` on any mid-take sample-rate, channel-count, common-format,
/// or interleaving change (e.g., AirPods HFP 48 kHz <-> 16 kHz or stereo <-> mono switch).
internal final class RecordAudioFormatNormalizer {
    let targetFormat: AVAudioFormat

    private var cachedInputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?

    init?(sampleRate: Double, channels: Int) {
        guard sampleRate.isFinite, sampleRate > 0, channels > 0, channels <= Int(UInt16.max) else {
            return nil
        }
        let format: AVAudioFormat?
        if channels > 2,
           let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) {
            format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                interleaved: false,
                channelLayout: layout
            )
        } else {
            format = AVAudioFormat(
                standardFormatWithSampleRate: sampleRate,
                channels: AVAudioChannelCount(channels)
            )
        }
        guard let format else { return nil }
        self.targetFormat = format
    }

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    func normalize(_ inputBuffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        let inputFormat = inputBuffer.format
        if Self.formatsMatch(inputFormat, targetFormat) {
            if converter != nil {
                converter = nil
                cachedInputFormat = nil
            }
            return inputBuffer
        }

        guard inputBuffer.frameLength > 0 else {
            guard let empty = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 0) else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "Failed to allocate empty target PCM buffer."
                )
            }
            empty.frameLength = 0
            return empty
        }

        let activeConverter: AVAudioConverter
        if let existing = converter, let cached = cachedInputFormat, Self.formatsMatch(cached, inputFormat) {
            activeConverter = existing
        } else {
            guard let created = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "Failed to create AVAudioConverter from \(inputFormat.sampleRate) Hz/\(inputFormat.channelCount) ch to \(targetFormat.sampleRate) Hz/\(targetFormat.channelCount) ch."
                )
            }
            if inputFormat.channelCount > 2 && inputFormat.channelCount != targetFormat.channelCount {
                let targetCh = Int(targetFormat.channelCount)
                let inputCh = Int(inputFormat.channelCount)
                created.channelMap = (0..<targetCh).map { NSNumber(value: min($0, inputCh - 1)) }
            }
            converter = created
            cachedInputFormat = inputFormat
            activeConverter = created
        }

        let ratio = targetFormat.sampleRate / max(1.0, inputFormat.sampleRate)
        let headroom = max(64, Int(ceil(ratio * 64.0)))
        let estimatedFrames = max(1, Int(ceil(Double(inputBuffer.frameLength) * ratio)) + headroom)
        guard let chunkCapacity = AVAudioFrameCount(exactly: estimatedFrames) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Failed to allocate converted PCM buffer (\(estimatedFrames) frames)."
            )
        }

        var chunks: [AVAudioPCMBuffer] = []
        var totalFrames: Int = 0
        var suppliedInput = false
        let maxDrainIterations = 64

        for _ in 0..<maxDrainIterations {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkCapacity) else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "Failed to allocate converted PCM buffer (\(chunkCapacity) frames)."
                )
            }
            var conversionError: NSError?
            let status = activeConverter.convert(to: chunk, error: &conversionError) { _, outStatus in
                if suppliedInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true
                outStatus.pointee = .haveData
                return inputBuffer
            }
            if status == .error {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: conversionError?.localizedDescription ?? "AVAudioConverter failed to convert audio buffer."
                )
            }
            if chunk.frameLength > 0 {
                chunks.append(chunk)
                totalFrames += Int(chunk.frameLength)
            }
            if status != .haveData || chunk.frameLength == 0 {
                break
            }
        }

        if chunks.isEmpty {
            guard let empty = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 0) else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "Failed to allocate empty target PCM buffer."
                )
            }
            empty.frameLength = 0
            return empty
        }
        if chunks.count == 1 {
            return chunks[0]
        }

        guard let combinedCapacity = AVAudioFrameCount(exactly: totalFrames),
              let combined = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: combinedCapacity) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .microphone,
                detail: "Failed to allocate combined converted PCM buffer (\(totalFrames) frames)."
            )
        }
        combined.frameLength = combinedCapacity
        let bytesPerFrame = Int(targetFormat.streamDescription.pointee.mBytesPerFrame)
        let dstList = UnsafeMutableAudioBufferListPointer(combined.mutableAudioBufferList)
        var frameOffset = 0
        for chunk in chunks {
            let frames = Int(chunk.frameLength)
            let byteCount = frames * bytesPerFrame
            let byteOffset = frameOffset * bytesPerFrame
            let srcList = UnsafeMutableAudioBufferListPointer(chunk.mutableAudioBufferList)
            guard srcList.count == dstList.count else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "Converted PCM buffer plane count mismatch (\(srcList.count) vs \(dstList.count))."
                )
            }
            for plane in 0..<dstList.count {
                guard let srcData = srcList[plane].mData,
                      let dstData = dstList[plane].mData else { continue }
                memcpy(dstData.advanced(by: byteOffset), srcData, byteCount)
            }
            frameOffset += frames
        }
        return combined
    }

    private static func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }
}

// MARK: - Internal Drift & Concurrency Primitives

private final class LockedMicrophoneMuteFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isMuted: Bool {
        state.withLock { $0 }
    }

    func setMuted(_ muted: Bool) {
        state.withLock { $0 = muted }
    }
}

private protocol CoordinatorEventGate: Sendable {
    var isFaulted: Bool { get }
    var hasFaultStopInitiated: Bool { get }
    var isFaultedOrStopInitiated: Bool { get }
    func closeNormally()
}

extension RecordStreamEventGate: CoordinatorEventGate {}

/// Split screen event gate routing `.videoFrame` and `.audioBuffer` into independent `AsyncStream`s
/// so small live video queue capacity / video backpressure NEVER drops system audio packets.
private final class SplitScreenEventGate: CoordinatorEventGate, Sendable {
    private struct State: Sendable {
        var acceptingVideo = true
        var acceptingAudio = true
        var pendingFault: RecordPendingFault?
        var faulted = false
        var faultStopInitiated = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let videoContinuation: AsyncStream<RecordCaptureStreamEvent>.Continuation
    private let audioContinuation: AsyncStream<RecordCaptureStreamEvent>.Continuation

    init(
        videoContinuation: AsyncStream<RecordCaptureStreamEvent>.Continuation,
        audioContinuation: AsyncStream<RecordCaptureStreamEvent>.Continuation
    ) {
        self.videoContinuation = videoContinuation
        self.audioContinuation = audioContinuation
    }

    var isFaulted: Bool {
        state.withLock { $0.faulted }
    }

    var hasFaultStopInitiated: Bool {
        state.withLock { $0.faultStopInitiated }
    }

    var isFaultedOrStopInitiated: Bool {
        state.withLock { $0.faulted || $0.faultStopInitiated }
    }

    func tryClaimFaultStop() -> Bool {
        state.withLock { s in
            if s.faultStopInitiated {
                return false
            }
            s.faultStopInitiated = true
            return true
        }
    }

    func handle(_ event: RecordCaptureStreamEvent) {
        enum Action {
            case ignore
            case finishBoth(video: Bool, audio: Bool)
            case yieldVideo(RecordCaptureStreamEvent)
            case yieldAudio(RecordCaptureStreamEvent)
        }

        let action = state.withLock { s -> Action in
            switch event {
            case let .fault(reason, hostTime, detail):
                let finishVideo = s.acceptingVideo
                let finishAudio = s.acceptingAudio
                guard finishVideo || finishAudio else { return .ignore }
                s.acceptingVideo = false
                s.acceptingAudio = false
                s.faulted = true
                s.pendingFault = RecordPendingFault(reason: reason, hostTime: hostTime, detail: detail)
                return .finishBoth(video: finishVideo, audio: finishAudio)
            case .videoFrame:
                guard s.acceptingVideo else { return .ignore }
                return .yieldVideo(event)
            case .audioBuffer:
                guard s.acceptingAudio else { return .ignore }
                return .yieldAudio(event)
            }
        }

        switch action {
        case .ignore:
            break
        case let .finishBoth(finishVideo, finishAudio):
            if finishVideo { videoContinuation.finish() }
            if finishAudio { audioContinuation.finish() }
        case let .yieldVideo(event):
            _ = videoContinuation.yield(event)
        case let .yieldAudio(event):
            _ = audioContinuation.yield(event)
        }
    }

    func closeAudioOnly() {
        let shouldFinish = state.withLock { s -> Bool in
            guard s.acceptingAudio else { return false }
            s.acceptingAudio = false
            return true
        }
        if shouldFinish {
            audioContinuation.finish()
        }
    }

    func closeNormally() {
        let (finishVideo, finishAudio) = state.withLock { s -> (Bool, Bool) in
            let v = s.acceptingVideo
            let a = s.acceptingAudio
            s.acceptingVideo = false
            s.acceptingAudio = false
            return (v, a)
        }
        if finishVideo { videoContinuation.finish() }
        if finishAudio { audioContinuation.finish() }
    }

    func takePendingFault() -> RecordPendingFault? {
        state.withLock { s in
            let fault = s.pendingFault
            s.pendingFault = nil
            return fault
        }
    }
}

/// Retains the single most recent screen `CVPixelBuffer` for static-screen VFR fragment flushing,
/// releasing it immediately on `clear()` (stop / cancel / fault / deinit).
private final class ScreenStaticFrameState: Sendable {
    struct Snapshot: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
        let lastHostNS: Int64
        let lastHostTime: CMTime
        let generation: UInt64
    }

    private struct State: Sendable {
        var lastPixelBuffer: UncheckedBox<CVPixelBuffer>?
        var lastHostNS: Int64?
        var lastHostTime: CMTime?
        var generation: UInt64 = 0
        var cleared = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var currentGeneration: UInt64 {
        state.withLock { $0.generation }
    }

    var lastTimestamp: (hostNS: Int64, hostTime: CMTime)? {
        state.withLock { s in
            guard let ns = s.lastHostNS, let time = s.lastHostTime else { return nil }
            return (ns, time)
        }
    }

    func recordFrame(pixelBuffer: CVPixelBuffer, hostNS: Int64, hostTime: CMTime) {
        let box = UncheckedBox(pixelBuffer)
        state.withLock { s in
            guard !s.cleared else { return }
            s.lastPixelBuffer = box
            s.lastHostNS = hostNS
            s.lastHostTime = hostTime
            s.generation &+= 1
        }
    }

    func updateTimestamp(hostNS: Int64, hostTime: CMTime) {
        state.withLock { s in
            guard !s.cleared else { return }
            s.lastHostNS = hostNS
            s.lastHostTime = hostTime
        }
    }

    func snapshotIfIdle(since observedGeneration: UInt64) -> Snapshot? {
        state.withLock { s in
            guard !s.cleared,
                  s.generation > 0,
                  s.generation == observedGeneration,
                  let pixelBufferBox = s.lastPixelBuffer,
                  let lastHostNS = s.lastHostNS,
                  let lastHostTime = s.lastHostTime else {
                return nil
            }
            return Snapshot(
                pixelBuffer: pixelBufferBox.value,
                lastHostNS: lastHostNS,
                lastHostTime: lastHostTime,
                generation: s.generation
            )
        }
    }

    func clear() {
        state.withLock { s in
            s.cleared = true
            s.lastPixelBuffer = nil
        }
    }
}

private final class LockedDriftTracker: Sendable {
    private struct State: Sendable {
        var tracker = RecordCaptureClockDriftTracker()
        var latestObservation: RecordCaptureClockDriftObservation?
        var sampleCount: Int = 0
    }

    private let stream: RecordStreamKind
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(stream: RecordStreamKind) {
        self.stream = stream
    }

    func record(sourceTime: CMTime, hostTime: CMTime) {
        state.withLock { s in
            do {
                let observation = try s.tracker.observe(sourceTime: sourceTime, hostTime: hostTime)
                s.sampleCount += 1
                if let observation {
                    s.latestObservation = observation
                }
            } catch {
                // Non-advancing or invalid pairs are ignored by drift tracking.
            }
        }
    }

    func snapshot() -> RecordStreamDriftSnapshot {
        state.withLock { s in
            RecordStreamDriftSnapshot(
                stream: stream,
                initialAnchor: s.tracker.initialAnchor,
                latestAnchor: s.tracker.latestAnchor,
                latestObservation: s.latestObservation,
                sampleCount: s.sampleCount
            )
        }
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

private final class CoordinatorCameraAudioTrimTracker: Sendable {
    private static let maxPreVideoBufferDurationNS: Int64 = 8_000_000_000 // 8.0 seconds

    private struct PendingBuffer: Sendable {
        let hostNS: Int64
        let bufferEndNS: Int64
        let oneFrameNS: Int64
        let durationNS: Int64
    }

    private struct State: Sendable {
        var firstVideoOriginNS: Int64?
        var pendingPreVideoBuffers: [PendingBuffer] = []
        var totalBufferedDurationNS: Int64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func recordCameraFirstVideo(originNS: Int64) -> Int64? {
        state.withLock { s in
            guard s.firstVideoOriginNS == nil else { return nil }
            s.firstVideoOriginNS = originNS
            var maxTrimBound: Int64?
            for entry in s.pendingPreVideoBuffers where entry.hostNS < originNS && entry.bufferEndNS > originNS {
                if let rounded = try? RecordClock.addNanoseconds(originNS, entry.oneFrameNS) {
                    let bound = min(entry.bufferEndNS, rounded)
                    maxTrimBound = maxTrimBound.map { max($0, bound) } ?? bound
                }
            }
            s.pendingPreVideoBuffers.removeAll()
            s.totalBufferedDurationNS = 0
            return maxTrimBound
        }
    }

    func recordMicEmbeddedAudio(hostNS: Int64, bufferEndNS: Int64, oneFrameNS: Int64) -> Int64? {
        state.withLock { s in
            if let originNS = s.firstVideoOriginNS {
                guard hostNS < originNS, bufferEndNS > originNS else { return nil }
                guard let rounded = try? RecordClock.addNanoseconds(originNS, oneFrameNS) else { return nil }
                return min(bufferEndNS, rounded)
            }
            let durationNS = max(Int64(0), bufferEndNS > hostNS ? (bufferEndNS - hostNS) : 0)
            s.pendingPreVideoBuffers.append(
                PendingBuffer(
                    hostNS: hostNS,
                    bufferEndNS: bufferEndNS,
                    oneFrameNS: oneFrameNS,
                    durationNS: durationNS
                )
            )
            s.totalBufferedDurationNS += durationNS
            while s.pendingPreVideoBuffers.count > 1
                && s.totalBufferedDurationNS > Self.maxPreVideoBufferDurationNS {
                let dropped = s.pendingPreVideoBuffers.removeFirst()
                s.totalBufferedDurationNS -= dropped.durationNS
            }
            return nil
        }
    }
}
