import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LuttyCore
import LuttyFoundation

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
    func setPointerLogFileName(_ fileName: String?) async throws
    func interruptStream(
        _ kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        at time: CMTime?,
        detail: String?
    ) async throws
    func interruptEmbeddedAudio(
        on stream: RecordStreamKind,
        reason: RecordInterruptionReason,
        at hostTime: CMTime?,
        detail: String?
    ) async throws
    func recordClockDrift(
        for stream: RecordStreamKind,
        driftPPM: Double,
        rateRatio: Double
    ) async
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

    func setPointerLogFileName(_ fileName: String?) async throws {}

    func interruptStream(
        _ kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        at time: CMTime? = nil,
        detail: String? = nil
    ) async throws {
        try await interruptStream(kind, reason: reason, at: time, detail: detail)
    }

    func interruptEmbeddedAudio(
        on stream: RecordStreamKind,
        reason: RecordInterruptionReason,
        at hostTime: CMTime?,
        detail: String?
    ) async throws {}

    func recordClockDrift(
        for stream: RecordStreamKind,
        driftPPM: Double,
        rateRatio: Double
    ) async {}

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
    var resolvedRotationDegrees: Int? { get }
    var resolvedPixelSize: RecordScreenPixelSize? { get }
    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws
    func start() async throws
    func stop() async
}

public extension RecordCaptureStreamBackend {
    var resolvedRotationDegrees: Int? { nil }
    var resolvedPixelSize: RecordScreenPixelSize? { nil }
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

/// Orchestrates permission-gated camera and microphone capture (delegating recording lifecycle to
/// `RecordLiveCaptureCoordinator`) and file-free microphone audio level monitoring.
public final class RecordAVCaptureController: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case recording
        case monitoring
        case finished
        case cancelled
    }

    private struct MonitorPipeline {
        let backend: any RecordCaptureStreamBackend
        let gate: RecordStreamEventGate
        let consumerTask: Task<Void, Never>
    }

    private struct ActiveMonitoring {
        let operationTimeout: Duration
        let pipeline: MonitorPipeline
        let meterContinuation: AsyncStream<RecordAudioMeterReading>.Continuation?
        let meterTask: Task<Void, Never>?
    }

    private let authorizer: any RecordCapturePermissionAuthorizer
    private let backendFactory: any RecordCaptureBackendFactory
    private let hostClock: any RecordCaptureHostClock
    private let sinkFactory: @Sendable (RecordCaptureConfiguration) throws -> any RecordCaptureSampleSink
    private let gate = RecordAsyncSerialGate()

    private var lifecycle: State = .idle
    private var activeCoordinator: RecordLiveCaptureCoordinator?
    private var activeMonitoring: ActiveMonitoring?
    private var cachedFinalSession: RecordSession?
    private var cachedDriftSnapshot = RecordLiveCaptureDriftSnapshot()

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
        activeCoordinator = nil
        let monitoring = activeMonitoring
        activeMonitoring = nil

        if let monitoring {
            monitoring.pipeline.gate.closeNormally()
            monitoring.pipeline.consumerTask.cancel()
            monitoring.meterContinuation?.finish()
            monitoring.meterTask?.cancel()

            if !monitoring.pipeline.gate.hasFaultStopInitiated {
                let backend = monitoring.pipeline.backend
                let timeout = monitoring.operationTimeout
                Task.detached {
                    _ = await RecordBoundedOperation.runBoundedCleanup(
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
            if let coordinator = self.activeCoordinator {
                return await coordinator.currentSession()
            }
            return self.cachedFinalSession
        }
    }

    public func activeTakeDirectory() async -> URL? {
        await gate.withLock {
            if let coordinator = self.activeCoordinator {
                return await coordinator.activeTakeDirectory()
            }
            return nil
        }
    }

    internal func clockDriftSnapshot() async -> RecordLiveCaptureDriftSnapshot {
        await gate.withLock {
            if let coordinator = self.activeCoordinator {
                return await coordinator.clockDriftSnapshot()
            }
            return self.cachedDriftSnapshot
        }
    }

    /// Gates permissions, prepares and starts camera/microphone backends, opens the capture sink,
    /// and begins serialized per-stream ingestion via `RecordLiveCaptureCoordinator`.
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

            let coordinator = RecordLiveCaptureCoordinator(
                authorizer: self.authorizer,
                avBackendFactory: self.backendFactory,
                screenBackendFactory: SystemRecordScreenCaptureBackendFactory(
                    authorizer: self.authorizer,
                    hostClock: self.hostClock
                ),
                hostClock: self.hostClock,
                sinkFactory: self.sinkFactory
            )
            let liveConfiguration = RecordLiveCaptureConfiguration(
                sessionDirectory: configuration.sessionDirectory,
                name: configuration.name,
                id: configuration.id,
                createdAt: configuration.createdAt,
                clockKind: configuration.clockKind,
                createSessionDirectory: configuration.createSessionDirectory,
                camera: configuration.camera,
                cameraDeviceID: configuration.cameraDeviceID,
                microphone: configuration.microphone,
                microphoneDeviceID: configuration.microphoneDeviceID,
                screen: nil,
                screenOptions: nil,
                permissionPolicy: configuration.permissionPolicy,
                operationTimeout: configuration.operationTimeout,
                maxAudioGapDuration: configuration.maxAudioGapDuration,
                videoBufferCapacity: configuration.videoBufferCapacity,
                audioBufferCapacity: configuration.audioBufferCapacity
            )
            let adaptedAudioLevel: (@Sendable (RecordAudioMeterSource, RecordAudioMeterReading) -> Void)?
            if let onAudioLevel {
                adaptedAudioLevel = { @Sendable source, reading in
                    if source == .microphone {
                        onAudioLevel(reading)
                    }
                }
            } else {
                adaptedAudioLevel = nil
            }

            try await coordinator.start(
                configuration: liveConfiguration,
                onAudioLevel: adaptedAudioLevel,
                onStreamFault: onStreamFault
            )
            self.activeCoordinator = coordinator
            self.lifecycle = .recording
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
            let eventGate = RecordStreamEventGate(continuation: continuation)
            var prepared = false

            do {
                try await RecordBoundedOperation.runBoundedOperation(
                    configuration.operationTimeout,
                    operationName: "prepareMonitorBackend",
                    stream: .microphone
                ) {
                    try await backend.prepare { event in
                        eventGate.handle(event)
                    }
                }
                prepared = true

                try await RecordBoundedOperation.runBoundedOperation(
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
                        _ = await RecordBoundedOperation.runBoundedCleanup(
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
                    pipeline: MonitorPipeline(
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
                    _ = await RecordBoundedOperation.runBoundedCleanup(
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
                _ = await RecordBoundedOperation.runBoundedCleanup(
                    monitoring.operationTimeout,
                    operationName: "stopMonitorBackend",
                    stream: .microphone
                ) {
                    await monitoring.pipeline.backend.stop()
                }
            }
            monitoring.pipeline.gate.closeNormally()
            let drained = await RecordBoundedOperation.runBoundedCleanup(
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
                let meterDrained = await RecordBoundedOperation.runBoundedCleanup(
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
            guard self.lifecycle == .recording, let coordinator = self.activeCoordinator else {
                throw RecordCaptureAdapterError.invalidState(
                    "Cannot stop capture while controller is in state '\(self.lifecycle)'."
                )
            }

            self.activeCoordinator = nil
            do {
                let session = try await coordinator.stop(interruption: interruption)
                self.cachedFinalSession = session
                self.cachedDriftSnapshot = await coordinator.clockDriftSnapshot()
                self.lifecycle = .finished
                return session
            } catch {
                self.cachedDriftSnapshot = await coordinator.clockDriftSnapshot()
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
                    _ = await RecordBoundedOperation.runBoundedCleanup(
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

            guard let coordinator = self.activeCoordinator else {
                if self.lifecycle == .idle {
                    self.lifecycle = .cancelled
                }
                return
            }

            self.activeCoordinator = nil
            self.lifecycle = .cancelled
            await coordinator.cancel()
            self.cachedDriftSnapshot = await coordinator.clockDriftSnapshot()
        }
    }

    // MARK: - Permission & Monitor Config Validation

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

    // MARK: - Bounded Async Execution Forwarders

    /// Forwards to `RecordBoundedOperation.runBoundedOperation` for source compatibility.
    internal static func runBoundedOperation<T: Sendable>(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await RecordBoundedOperation.runBoundedOperation(
            timeout,
            operationName: operationName,
            stream: stream,
            operation: operation
        )
    }

    /// Forwards to `RecordBoundedOperation.runBoundedCleanup` for source compatibility.
    internal static func runBoundedCleanup(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async -> Void
    ) async -> Bool {
        await RecordBoundedOperation.runBoundedCleanup(
            timeout,
            operationName: operationName,
            stream: stream,
            operation: operation
        )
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
    private var _resolvedRotationDegrees: Int?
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

    var resolvedRotationDegrees: Int? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _resolvedRotationDegrees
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
            // On macOS (`AVCaptureSession.Preset.inputPriority` is iOS-only), locking `device.activeFormat`
            // and frame durations inside `beginConfiguration()`/`commitConfiguration()` without changing
            // `sessionPreset` afterwards applies the chosen format and frame rates atomically.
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

            // Deterministically score device.formats (preferring native YCbCr 420v/420f/2vuy & target fps)
            // and lock activeFormat + activeVideoMin/MaxFrameDuration before commitConfiguration().
            let candidates = SystemRecordCaptureDeviceDiscovery.formatCandidates(for: device)
            if let bestIndex = RecordCameraFormatScorer.selectBestMatchingFormat(
                from: candidates,
                targetWidth: self.config.width,
                targetHeight: self.config.height,
                targetFrameRate: self.config.nominalFrameRate,
                preferHDR: self.config.preferHDR
            ), device.formats.indices.contains(bestIndex) {
                let chosenFormat = device.formats[bestIndex]
                if (try? device.lockForConfiguration()) != nil {
                    defer { device.unlockForConfiguration() }
                    device.activeFormat = chosenFormat
                    let desiredFPS = self.config.nominalFrameRate ?? 30.0
                    let validRanges = chosenFormat.videoSupportedFrameRateRanges.filter {
                        $0.minFrameRate.isFinite && $0.maxFrameRate.isFinite && $0.maxFrameRate > 0
                    }
                    if let matchingRange = validRanges.first(where: {
                        $0.minFrameRate <= (desiredFPS + 0.5) && $0.maxFrameRate >= (desiredFPS - 0.5)
                    }) {
                        let clampedFPS = min(max(desiredFPS, matchingRange.minFrameRate), matchingRange.maxFrameRate)
                        let timescale: CMTimeScale = 600
                        let value = max(Int64(1), Int64((Double(timescale) / clampedFPS).rounded()))
                        var frameDuration = CMTime(value: value, timescale: timescale)
                        if CMTimeCompare(frameDuration, matchingRange.minFrameDuration) < 0 {
                            frameDuration = matchingRange.minFrameDuration
                        } else if CMTimeCompare(frameDuration, matchingRange.maxFrameDuration) > 0 {
                            frameDuration = matchingRange.maxFrameDuration
                        }
                        device.activeVideoMinFrameDuration = frameDuration
                        device.activeVideoMaxFrameDuration = frameDuration
                    } else if let fastestRange = validRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
                        device.activeVideoMinFrameDuration = fastestRange.minFrameDuration
                        device.activeVideoMaxFrameDuration = fastestRange.minFrameDuration
                    }
                }
            }

            let activeDims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let activeSubType = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
            let use10BitHDR = self.config.preferHDR && RecordCameraFormatScorer.isHDRPixelFormat(activeSubType)
            output.videoSettings = AVFoundationCaptureHelpers.cameraVideoSettings(
                configWidth: self.config.width,
                configHeight: self.config.height,
                activeFormatWidth: activeDims.width > 0 ? Int(activeDims.width) : nil,
                activeFormatHeight: activeDims.height > 0 ? Int(activeDims.height) : nil,
                preferHDR: use10BitHDR
            )

            // AVCaptureVideoDataOutput physically rotates CVPixelBuffers by connection.videoRotationAngle.
            // Request unrotated buffers (0°) and express orientation solely via AVAssetWriterInput.transform
            // using RotationCoordinator so dimensions match (config.width, config.height) and never double-rotate.
            // If 0° is unsupported (hardware/driver forces physical rotation), leave writer transform identity (0°).
            let resolvedRotation: Int?
            if let connection = output.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(0) {
                    connection.videoRotationAngle = 0
                    let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
                    resolvedRotation = AVFoundationCaptureHelpers.normalizedRotationDegrees(
                        from: coordinator.videoRotationAngleForHorizonLevelCapture
                    )
                } else {
                    resolvedRotation = 0
                }
            } else {
                resolvedRotation = nil
            }
            captureSession.commitConfiguration()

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
            self._resolvedRotationDegrees = resolvedRotation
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
        guard let timing = AVFoundationCaptureHelpers.makeTimestampMapping(
            rawPTS: rawPTS,
            sourceClock: sourceClock
        ) else {
            return
        }

        let rawDuration = CMSampleBufferGetDuration(sampleBuffer)
        let validDuration: CMTime? =
            (TimelineTimeMath.isTimelineTime(rawDuration) && rawDuration > .zero) ? rawDuration : nil

        callback(.videoFrame(
            pixelBuffer: pixelBuffer,
            presentationTime: timing.rawPresentationTime,
            duration: validDuration,
            clockMapper: timing.clockMapper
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
    private var _resolvedRotationDegrees: Int?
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

    var resolvedRotationDegrees: Int? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _resolvedRotationDegrees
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
            let requestedCaptureChannels = self.config.selectedInputChannel != nil
                ? max(2, self.config.channels)
                : self.config.channels
            output.audioSettings = AVFoundationCaptureHelpers.microphoneAudioSettings(
                sampleRate: self.config.sampleRate,
                channels: requestedCaptureChannels
            )
            guard captureSession.canAddOutput(output) else {
                captureSession.commitConfiguration()
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .microphone,
                    detail: "AVCaptureSession rejected AVCaptureAudioDataOutput."
                )
            }
            captureSession.addOutput(output)
            captureSession.commitConfiguration()

            let bridge = AudioSampleDelegateBridge(
                session: captureSession,
                selectedInputChannel: self.config.selectedInputChannel,
                onEvent: onEvent
            )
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
        try RecordAudioBufferExtractor.copyAudioPCMBuffer(from: sampleBuffer, stream: .microphone)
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
    private let selectedInputChannel: Int?
    private var onEvent: (@Sendable (RecordCaptureStreamEvent) -> Void)?
    private var active = false

    init(
        session: AVCaptureSession,
        selectedInputChannel: Int? = nil,
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void
    ) {
        self.session = session
        self.selectedInputChannel = selectedInputChannel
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
        guard let timing = AVFoundationCaptureHelpers.makeTimestampMapping(
            rawPTS: rawPTS,
            sourceClock: sourceClock
        ) else {
            return
        }
        guard let rawBuffer = try? AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: sampleBuffer) else {
            return
        }
        let pcmBuffer: AVAudioPCMBuffer
        if let channelIndex = selectedInputChannel,
           let isolated = AVFoundationCaptureHelpers.extractSingleChannel(rawBuffer, channelIndex: channelIndex) {
            pcmBuffer = isolated
        } else {
            pcmBuffer = rawBuffer
        }

        callback(.audioBuffer(
            buffer: pcmBuffer,
            presentationTime: timing.rawPresentationTime,
            clockMapper: timing.clockMapper
        ))
    }
}

// MARK: - Internal AVFoundation Helpers

internal enum AVFoundationCaptureHelpers {
    internal struct TimestampMapping: Equatable, Sendable {
        let rawPresentationTime: CMTime
        let hostTime: CMTime
        let clockMapper: RecordPreconvertedClockMapper

        init(rawPresentationTime: CMTime, hostTime: CMTime) {
            self.rawPresentationTime = rawPresentationTime
            self.hostTime = hostTime
            self.clockMapper = RecordPreconvertedClockMapper(hostTime: hostTime)
        }
    }

    /// Builds `AVCaptureVideoDataOutput.videoSettings` for camera capture using native YCbCr `420v`.
    /// When the camera's active format already matches `(configWidth, configHeight)`, omits width and height keys
    /// so AVFoundation delivers native-size buffers with zero rescaling or aspect-ratio stretching.
    /// When a different size is requested, uses `AVVideoScalingModeResizeAspectFill` to prevent stretching.
    static func cameraVideoSettings(
        configWidth: Int,
        configHeight: Int,
        activeFormatWidth: Int?,
        activeFormatHeight: Int?,
        preferHDR: Bool = false
    ) -> [String: Any] {
        let pixelFormat = preferHDR
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        if activeFormatWidth == configWidth && activeFormatHeight == configHeight {
            return [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            ]
        }
        return [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: configWidth,
            kCVPixelBufferHeightKey as String: configHeight,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
        ]
    }

    /// Normalizes a CoreGraphics / `AVCaptureConnection.videoRotationAngle` angle in degrees to `0`, `90`, `180`, or `270`.
    internal static func normalizedRotationDegrees(from angle: CGFloat) -> Int {
        guard angle.isFinite else { return 0 }
        let remainder = angle.truncatingRemainder(dividingBy: 360.0)
        let positive = remainder < 0 ? remainder + 360.0 : remainder
        let quadrant = Int((positive / 90.0).rounded()) % 4
        return quadrant * 90
    }

    /// Builds `AVCaptureAudioDataOutput.audioSettings` for microphone capture, including an explicit
    /// `AVChannelLayoutKey` so multi-channel interfaces have unambiguous channel-layout metadata.
    static func microphoneAudioSettings(
        sampleRate: Double,
        channels: Int
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ]
        if let layoutData = RecordAudioBufferExtractor.channelLayoutData(channelCount: channels) {
            settings[AVChannelLayoutKey] = layoutData
        }
        return settings
    }

    /// Isolates one 0-based channel (`Input 1` = `0`, `Input 2` = `1`) from a multi-channel Float32 PCM buffer
    /// into a mono `AVAudioPCMBuffer` (UX-290). Falls back cleanly to channel 0 when out of bounds.
    static func extractSingleChannel(_ buffer: AVAudioPCMBuffer, channelIndex: Int) -> AVAudioPCMBuffer? {
        let count = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        guard count >= 2, frames > 0,
              buffer.format.commonFormat == .pcmFormatFloat32,
              !buffer.format.isInterleaved,
              let srcData = buffer.floatChannelData,
              let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: buffer.format.sampleRate,
                channels: 1,
                interleaved: false
              ),
              let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dstData = monoBuffer.floatChannelData else {
            return nil
        }
        let clampedChannel = min(max(0, channelIndex), count - 1)
        monoBuffer.frameLength = buffer.frameLength
        dstData[0].update(from: srcData[clampedChannel], count: frames)
        return monoBuffer
    }

    /// Preserves the source-clock `rawPTS` alongside its host-clock conversion inside a
    /// `RecordPreconvertedClockMapper` so live drift telemetry observes true source-vs-host divergence.
    static func makeTimestampMapping(
        rawPTS: CMTime,
        sourceClock: CMClock?,
        clockMapper: (any RecordCaptureClockMapping)? = nil
    ) -> TimestampMapping? {
        guard TimelineTimeMath.isTimelineTime(rawPTS), rawPTS.value >= 0 else {
            return nil
        }
        let hostTime: CMTime?
        if let clockMapper {
            hostTime = try? clockMapper.convertToHostTime(rawPTS)
        } else {
            hostTime = convertToHostTime(rawPTS, sourceClock: sourceClock)
        }
        guard let hostTime else {
            return nil
        }
        return TimestampMapping(rawPresentationTime: rawPTS, hostTime: hostTime)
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
