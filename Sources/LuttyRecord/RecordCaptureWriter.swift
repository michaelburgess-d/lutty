import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import os
import VideoToolbox
import LuttyCore
import LuttyFoundation

/// Errors thrown by the bounded Capture sample writer and unfinished-take verifier/recovery path.
public enum RecordCaptureWriterError: LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case invalidSample(stream: RecordStreamKind, detail: String)
    case streamNotConfigured(RecordStreamKind)
    case streamNotAcceptingSamples(stream: RecordStreamKind, status: RecordStreamStatus)
    case takeAlreadyClosed
    case invalidStopTime(String)
    case writerTimedOut(operation: String, stream: RecordStreamKind?)
    case writerFailed(stream: RecordStreamKind, detail: String)
    case recoveryRejected(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(detail):
            return "Invalid capture writer configuration: \(detail)"
        case let .invalidSample(stream, detail):
            return "Invalid sample for \(stream.rawValue) stream: \(detail)"
        case let .streamNotConfigured(stream):
            return "Stream '\(stream.rawValue)' is not configured in this capture take."
        case let .streamNotAcceptingSamples(stream, status):
            return "Stream '\(stream.rawValue)' is no longer accepting samples (status: \(status.rawValue))."
        case .takeAlreadyClosed:
            return "Capture take writer is already closed."
        case let .invalidStopTime(detail):
            return "Invalid capture stop timestamp: \(detail)"
        case let .writerTimedOut(operation, stream):
            if let stream {
                return "Capture writer timed out during \(operation) for \(stream.rawValue) stream."
            }
            return "Capture writer timed out during \(operation)."
        case let .writerFailed(stream, detail):
            return "Capture writer failed for \(stream.rawValue) stream: \(detail)"
        case let .recoveryRejected(detail):
            return "Capture take recovery rejected: \(detail)"
        }
    }
}

/// Policy controlling how `RecordCaptureWriter` responds when a video `AVAssetWriterInput` reports
/// `!isReadyForMoreMediaData` under encoder or disk backpressure.
public enum RecordVideoBackpressurePolicy: Equatable, Sendable {
    /// Drop the incoming video frame immediately without blocking and increment `droppedVideoFrameCount`.
    /// Used for live capture so slow encoders never stall IOSurface pools or sibling streams.
    case dropWhenNotReady
    /// Suspend until `isReadyForMoreMediaData` becomes `true` (bounded by `operationTimeout`).
    /// Default for synthetic burst tests requiring deterministic lossless ingestion.
    case waitForReady
}

/// Configuration for an embedded audio track muxed inside a camera or screen QuickTime MOV container.
public struct RecordCaptureEmbeddedAudioConfig: Equatable, Sendable {
    public let content: RecordAudioContent
    public let codec: RecordAudioCodec
    public let sampleRate: Double
    public let channels: Int
    public let bitRate: Int?
    public let duplicateOf: RecordStreamKind?
    /// Legacy buffer-count hint retained for API compatibility.
    public let maxEarlyBufferSamples: Int
    /// Maximum cumulative duration (in seconds) of early audio buffered before the first video frame arrives.
    public let maxEarlyBufferDurationSeconds: Double

    public init(
        content: RecordAudioContent = .systemAudio,
        codec: RecordAudioCodec = .aac,
        sampleRate: Double = 48_000,
        channels: Int = 2,
        bitRate: Int? = 192_000,
        duplicateOf: RecordStreamKind? = nil,
        maxEarlyBufferSamples: Int = 128,
        maxEarlyBufferDurationSeconds: Double = 8.0
    ) {
        self.content = content
        self.codec = codec
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitRate = bitRate
        self.duplicateOf = duplicateOf
        self.maxEarlyBufferSamples = maxEarlyBufferSamples
        self.maxEarlyBufferDurationSeconds = maxEarlyBufferDurationSeconds
    }
}

/// Configuration for a separate video stream (`camera.mov` or `screen.mov`).
public struct RecordCaptureVideoConfig: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let codec: RecordVideoCodec
    public let nominalFrameRate: Double?
    public let colorSpace: RecordColorSpace
    public let isVariableFrameRate: Bool
    public let rotationDegrees: Int?
    public let fileName: String?
    /// Positive finite fragment interval for fragmented QuickTime MOV, or `nil` for non-fragmented MOV.
    public let fragmentInterval: CMTime?
    public let sourceDevice: RecordDeviceMetadata?
    public let embeddedAudio: RecordCaptureEmbeddedAudioConfig?
    /// Optional target average video bitrate in bits per second (applied to `.h264`/`.hevc`, ignored for `.proRes`).
    public let averageBitRate: Int?
    /// Maximum keyframe interval in seconds (decoupled from `fragmentInterval`; defaults to `2.0`).
    public let maxKeyFrameIntervalSeconds: Double?
    /// Backpressure behavior when `AVAssetWriterInput.isReadyForMoreMediaData` is `false`.
    public let backpressurePolicy: RecordVideoBackpressurePolicy
    /// When `true`, requests a 10-bit HDR (HLG) camera pixel format if supported by the device (UX-290).
    public let preferHDR: Bool

    public init(
        width: Int,
        height: Int,
        codec: RecordVideoCodec = .h264,
        nominalFrameRate: Double? = nil,
        colorSpace: RecordColorSpace = .deviceNative,
        isVariableFrameRate: Bool = false,
        rotationDegrees: Int? = nil,
        fileName: String? = nil,
        fragmentInterval: CMTime? = CMTime(value: 6, timescale: 1),
        sourceDevice: RecordDeviceMetadata? = nil,
        embeddedAudio: RecordCaptureEmbeddedAudioConfig? = nil,
        averageBitRate: Int? = nil,
        maxKeyFrameIntervalSeconds: Double? = 2.0,
        backpressurePolicy: RecordVideoBackpressurePolicy = .waitForReady,
        preferHDR: Bool = false
    ) {
        self.width = width
        self.height = height
        self.codec = codec
        self.nominalFrameRate = nominalFrameRate
        self.colorSpace = colorSpace
        self.isVariableFrameRate = isVariableFrameRate
        self.rotationDegrees = rotationDegrees
        self.fileName = fileName
        self.fragmentInterval = fragmentInterval
        self.sourceDevice = sourceDevice
        self.embeddedAudio = embeddedAudio
        self.averageBitRate = averageBitRate
        self.maxKeyFrameIntervalSeconds = maxKeyFrameIntervalSeconds
        self.backpressurePolicy = backpressurePolicy
        self.preferHDR = preferHDR
    }
}

/// Configuration for the standalone linear-PCM microphone stream (`voice.wav`).
public struct RecordCaptureAudioConfig: Equatable, Sendable {
    public let sampleRate: Double
    public let channels: Int
    public let fileName: String?
    public let sourceDevice: RecordDeviceMetadata?
    /// Optional 0-based hardware input channel index to isolate (`Input 1` = `0`, `Input 2` = `1`) on multi-input interfaces (UX-290).
    public let selectedInputChannel: Int?

    public init(
        sampleRate: Double = 48_000,
        channels: Int = 1,
        fileName: String? = nil,
        sourceDevice: RecordDeviceMetadata? = nil,
        selectedInputChannel: Int? = nil
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.fileName = fileName
        self.sourceDevice = sourceDevice
        self.selectedInputChannel = selectedInputChannel
    }
}

/// Configuration for a single Capture take writer.
public struct RecordCaptureConfiguration: Equatable, Sendable {
    public let sessionDirectory: URL
    public let name: String
    public let id: UUID
    public let createdAt: Date?
    public let clockKind: RecordClock.Kind
    public let originTime: CMTime
    public let createSessionDirectory: Bool
    public let camera: RecordCaptureVideoConfig?
    public let screen: RecordCaptureVideoConfig?
    public let microphone: RecordCaptureAudioConfig?
    public let operationTimeout: Duration
    public let layoutID: String?
    public let attachments: [RecordSessionAttachment]
    public let cues: [RecordCue]
    public let pointerLogFileName: String?

    public init(
        sessionDirectory: URL,
        name: String,
        id: UUID = UUID(),
        createdAt: Date? = nil,
        clockKind: RecordClock.Kind = .hostMonotonic,
        originTime: CMTime,
        createSessionDirectory: Bool = true,
        camera: RecordCaptureVideoConfig? = nil,
        screen: RecordCaptureVideoConfig? = nil,
        microphone: RecordCaptureAudioConfig? = nil,
        operationTimeout: Duration = .seconds(15),
        layoutID: String? = nil,
        attachments: [RecordSessionAttachment] = [],
        cues: [RecordCue] = [],
        pointerLogFileName: String? = nil
    ) {
        self.sessionDirectory = sessionDirectory
        self.name = name
        self.id = id
        self.createdAt = createdAt
        self.clockKind = clockKind
        self.originTime = originTime
        self.createSessionDirectory = createSessionDirectory
        self.camera = camera
        self.screen = screen
        self.microphone = microphone
        self.operationTimeout = operationTimeout
        self.layoutID = layoutID
        self.attachments = attachments
        self.cues = cues
        self.pointerLogFileName = pointerLogFileName
    }
}

/// Video frame paired with its host-clock-mapped presentation timestamp.
public struct RecordCaptureVideoSample: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let presentationTime: CMTime
    public let duration: CMTime?

    public init(pixelBuffer: CVPixelBuffer, presentationTime: CMTime, duration: CMTime? = nil) {
        self.pixelBuffer = pixelBuffer
        self.presentationTime = presentationTime
        self.duration = duration
    }
}

/// Linear PCM audio buffer paired with its host-clock-mapped presentation timestamp.
public struct RecordCaptureAudioSample: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer
    public let presentationTime: CMTime

    public init(buffer: AVAudioPCMBuffer, presentationTime: CMTime) {
        self.buffer = buffer
        self.presentationTime = presentationTime
    }
}

/// Per-stream concurrent sample-fed Core Capture writer for optional separate camera/screen MOVs
/// and standalone microphone WAV anchored to a claimed `RecordTakeOwner`.
public final class RecordCaptureWriter: @unchecked Sendable {
    /// Archival WAV drift tolerance (500 ms) permitting continuous slow crystal drift without throwing `.invalidSample`.
    internal static let maxUnfilledAudioDriftToleranceNanoseconds: Int64 = 500_000_000

    internal struct ResolvedVideoColorProperties: Equatable, Sendable {
        let colorPrimaries: String
        let transferFunction: String
        let yCbCrMatrix: String
        let bitDepth: Int
        let avColorProperties: [String: String]
    }

    private enum Lifecycle {
        case active
        case closed
    }

    private struct EarlyEmbeddedAudioSample: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
        let presentationTime: CMTime
        let hostNanoseconds: Int64
    }

    private struct VideoStreamState {
        let kind: RecordStreamKind
        let config: RecordCaptureVideoConfig
        let targetFileName: String
        var status: RecordStreamStatus = .pending
        var writerOutcome: RecordWriterOutcome = .absent
        var declaredFileName: String?
        /// Combined MOV session origin (`min(firstVideo, earliestBufferedEarlyAudio)`), corresponding to `localPTS == .zero`.
        var firstSampleNanoseconds: Int64?
        var firstHostTime: CMTime?
        /// Latest accepted sample timestamp across both video and embedded audio.
        var lastSampleNanoseconds: Int64?
        /// Independent video monotonicity tracking.
        var lastVideoSampleNanoseconds: Int64?
        var lastVideoLocalPTS: CMTime?
        var previousVideoLocalDelta: CMTime?
        var lastVideoSampleDuration: CMTime?
        /// Independent embedded audio monotonicity tracking.
        var lastAudioSampleNanoseconds: Int64?
        var lastAudioLocalPTS: CMTime?
        var lastAudioEndLocalPTS: CMTime?
        var earlyAudioBuffer: [EarlyEmbeddedAudioSample] = []
        var earlyAudioBufferedFrames: Int64 = 0
        var durationNanoseconds: Int64?
        var interruption: RecordInterruption?
        var embeddedAudioInterruption: RecordInterruption?
        var resolvedColorProperties: ResolvedVideoColorProperties?
        var clockDriftPPM: Double?
        var clockRateRatio: Double?
        var droppedVideoFrameCount: Int = 0
        var writer: VideoStreamWriter?
    }

    private struct AudioStreamState: @unchecked Sendable {
        let config: RecordCaptureAudioConfig
        let targetFileName: String
        var status: RecordStreamStatus = .pending
        var writerOutcome: RecordWriterOutcome = .absent
        var declaredFileName: String?
        var firstSampleNanoseconds: Int64?
        var lastSampleNanoseconds: Int64?
        var writtenFrames: Int64 = 0
        var durationNanoseconds: Int64?
        var interruption: RecordInterruption?
        var clockDriftPPM: Double?
        var clockRateRatio: Double?
        var audioFile: UncheckedBox<AVAudioFile>?
        var processingFormat: UncheckedBox<AVAudioFormat>?
    }

    private struct MutableState: @unchecked Sendable {
        var lifecycle: Lifecycle = .active
        var cameraState: VideoStreamState?
        var screenState: VideoStreamState?
        var microphoneState: AudioStreamState?
        var attachments: [RecordSessionAttachment]
        var cues: [RecordCue]
        var pointerLogFileName: String?
        var latestSession: RecordSession
        var videoReadinessOverrideForTesting: (@Sendable (RecordStreamKind) -> Bool)?
        var embeddedAudioReadinessOverrideForTesting: (@Sendable (RecordStreamKind) -> Bool)?
        var videoAppendHookForTesting: (@Sendable (RecordStreamKind) async -> Void)?

        func videoState(for kind: RecordStreamKind) -> VideoStreamState? {
            switch kind {
            case .camera: cameraState
            case .screen: screenState
            case .microphone: nil
            }
        }

        mutating func setVideoState(_ state: VideoStreamState, for kind: RecordStreamKind) {
            switch kind {
            case .camera: cameraState = state
            case .screen: screenState = state
            case .microphone: break
            }
        }

        func maximumAcceptedSampleNanoseconds() -> Int64? {
            let candidates = [
                cameraState?.lastSampleNanoseconds ?? cameraState?.firstSampleNanoseconds,
                screenState?.lastSampleNanoseconds ?? screenState?.firstSampleNanoseconds,
                microphoneState?.lastSampleNanoseconds ?? microphoneState?.firstSampleNanoseconds,
                cues.last?.clockNanoseconds,
            ].compactMap { $0 }
            return candidates.max()
        }

        func hasAnyActiveStream() -> Bool {
            let statuses = [cameraState?.status, screenState?.status, microphoneState?.status].compactMap { $0 }
            return statuses.contains { $0 == .pending || $0 == .recording }
        }
    }

    public let takeDirectory: URL
    public let takeNumber: Int
    public let sessionID: UUID
    public let clock: RecordClock

    private let name: String
    private let createdAt: Date?
    private let layoutID: String?
    private let operationTimeout: Duration
    private let owner: RecordTakeOwner

    // Strict lock hierarchy (never invert):
    // lifecycleGate -> cameraVideoGate -> cameraEmbeddedAudioGate -> screenVideoGate
    // -> screenEmbeddedAudioGate -> microphoneGate -> manifestGate -> stateLock (leaf, sync only)
    private let lifecycleGate = RecordAsyncSerialGate()
    private let cameraVideoGate = RecordAsyncSerialGate()
    private let cameraEmbeddedAudioGate = RecordAsyncSerialGate()
    private let screenVideoGate = RecordAsyncSerialGate()
    private let screenEmbeddedAudioGate = RecordAsyncSerialGate()
    private let microphoneGate = RecordAsyncSerialGate()
    private let manifestGate = RecordAsyncSerialGate()
    private let stateLock: OSAllocatedUnfairLock<MutableState>

    private init(
        owner: RecordTakeOwner,
        takeNumber: Int,
        sessionID: UUID,
        name: String,
        createdAt: Date?,
        layoutID: String?,
        attachments: [RecordSessionAttachment],
        cues: [RecordCue],
        pointerLogFileName: String?,
        clock: RecordClock,
        operationTimeout: Duration,
        cameraState: VideoStreamState?,
        screenState: VideoStreamState?,
        microphoneState: AudioStreamState?,
        initialSession: RecordSession
    ) {
        self.owner = owner
        self.takeDirectory = owner.directoryURL
        self.takeNumber = takeNumber
        self.sessionID = sessionID
        self.name = name
        self.createdAt = createdAt
        self.layoutID = layoutID
        self.clock = clock
        self.operationTimeout = operationTimeout
        self.stateLock = OSAllocatedUnfairLock(
            initialState: MutableState(
                lifecycle: .active,
                cameraState: cameraState,
                screenState: screenState,
                microphoneState: microphoneState,
                attachments: attachments,
                cues: cues,
                pointerLogFileName: pointerLogFileName,
                latestSession: initialSession
            )
        )
    }

    deinit {
        closeHandlesWithoutDeletingMedia()
    }

    /// Validates configuration, claims the next monotonic take directory via `RecordTakeOwner`,
    /// and publishes the initial `.inProgress` checkpoint before opening any media writer.
    public static func start(configuration: RecordCaptureConfiguration) throws -> RecordCaptureWriter {
        let validated = try validateConfiguration(configuration)
        let owner = try RecordTakeOwner.claimNextTake(
            in: configuration.sessionDirectory,
            createSessionDirectory: configuration.createSessionDirectory
        )
        do {
            let takeNumber = owner.takeNumber ?? 1
            let cameraState = validated.camera.map {
                VideoStreamState(kind: .camera, config: $0.config, targetFileName: $0.fileName)
            }
            let screenState = validated.screen.map {
                VideoStreamState(kind: .screen, config: $0.config, targetFileName: $0.fileName)
            }
            let microphoneState = validated.microphone.map {
                AudioStreamState(config: $0.config, targetFileName: $0.fileName)
            }

            let initialStreams = RecordStreams(
                camera: try cameraState.map { try makeVideoRecordStream($0, originNanoseconds: validated.clock.originNanoseconds) },
                microphone: try microphoneState.map { try makeAudioRecordStream($0, originNanoseconds: validated.clock.originNanoseconds) },
                screen: try screenState.map { try makeVideoRecordStream($0, originNanoseconds: validated.clock.originNanoseconds) }
            )
            let initialSession = try RecordSession(
                id: configuration.id,
                name: configuration.name,
                takeNumber: takeNumber,
                createdAt: configuration.createdAt,
                status: .inProgress,
                clock: validated.clock,
                streams: initialStreams,
                layoutID: configuration.layoutID,
                attachments: configuration.attachments,
                cues: configuration.cues,
                pointerLogFileName: validated.pointerLogFileName
            )
            try owner.publishInitial(initialSession)
            return RecordCaptureWriter(
                owner: owner,
                takeNumber: takeNumber,
                sessionID: configuration.id,
                name: configuration.name,
                createdAt: configuration.createdAt,
                layoutID: configuration.layoutID,
                attachments: configuration.attachments,
                cues: configuration.cues,
                pointerLogFileName: validated.pointerLogFileName,
                clock: validated.clock,
                operationTimeout: configuration.operationTimeout,
                cameraState: cameraState,
                screenState: screenState,
                microphoneState: microphoneState,
                initialSession: initialSession
            )
        } catch {
            owner.close()
            throw error
        }
    }

    /// Returns the most recently constructed manifest snapshot for this take.
    public func currentSession() async -> RecordSession {
        stateLock.withLock { $0.latestSession }
    }

    /// Number of video frames dropped on `kind` due to `.dropWhenNotReady` backpressure.
    public func droppedVideoFrameCount(for kind: RecordStreamKind) -> Int {
        stateLock.withLock { $0.videoState(for: kind)?.droppedVideoFrameCount ?? 0 }
    }

    /// Internal test seam for deterministic backpressure testing.
    internal func setVideoReadinessOverrideForTesting(_ override: (@Sendable (RecordStreamKind) -> Bool)?) {
        stateLock.withLock { $0.videoReadinessOverrideForTesting = override }
    }

    /// Internal test seam for deterministic embedded-audio readiness/timeout testing.
    internal func setEmbeddedAudioReadinessOverrideForTesting(_ override: (@Sendable (RecordStreamKind) -> Bool)?) {
        stateLock.withLock { $0.embeddedAudioReadinessOverrideForTesting = override }
    }

    /// Internal test seam for deterministic cross-stream concurrency testing.
    internal func setVideoAppendHookForTesting(_ hook: (@Sendable (RecordStreamKind) async -> Void)?) {
        stateLock.withLock { $0.videoAppendHookForTesting = hook }
    }

    /// Appends one host-clock-timestamped video frame to `.camera` or `.screen`.
    public func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {
        guard kind == .camera || kind == .screen else {
            throw RecordCaptureWriterError.invalidSample(
                stream: kind,
                detail: "Video frames can only be appended to camera or screen streams."
            )
        }

        let vGate = videoGate(for: kind)
        let outcome: (needsCheckpoint: Bool, deferredFailure: Error?) = try await vGate.withLock {
            let (config, isFirstSample) = try self.stateLock.withLock { s -> (RecordCaptureVideoConfig, Bool) in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard let state = s.videoState(for: kind) else {
                    throw RecordCaptureWriterError.streamNotConfigured(kind)
                }
                guard state.status == .pending || state.status == .recording else {
                    throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: kind, status: state.status)
                }
                return (state.config, state.status == .pending)
            }

            let pixelWidth = CVPixelBufferGetWidth(sample.pixelBuffer)
            let pixelHeight = CVPixelBufferGetHeight(sample.pixelBuffer)
            guard pixelWidth == config.width, pixelHeight == config.height else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: kind,
                    detail: "Pixel buffer size \(pixelWidth)x\(pixelHeight) does not match configured \(config.width)x\(config.height)."
                )
            }

            let sampleNanoseconds: Int64
            do {
                sampleNanoseconds = try RecordClock.normalizeHostTimestamp(sample.presentationTime)
                _ = try RecordClock.offsetNanoseconds(from: self.clock.originNanoseconds, to: sampleNanoseconds)
            } catch {
                throw RecordCaptureWriterError.invalidSample(stream: kind, detail: error.localizedDescription)
            }

            if let explicitDuration = sample.duration {
                guard TimelineTimeMath.isTimelineTime(explicitDuration), explicitDuration > .zero else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: kind,
                        detail: "Optional sample duration must be a positive finite CMTime."
                    )
                }
            }

            if isFirstSample {
                return try await self.appendFirstVideoSample(
                    sample,
                    sampleNanoseconds: sampleNanoseconds,
                    to: kind
                )
            } else {
                return try await self.appendSubsequentVideoSample(
                    sample,
                    sampleNanoseconds: sampleNanoseconds,
                    to: kind
                )
            }
        }

        if outcome.needsCheckpoint {
            try await checkpointInProgressIfPossible()
        }
        if let deferredFailure = outcome.deferredFailure {
            throw deferredFailure
        }
    }

    private func appendFirstVideoSample(
        _ sample: RecordCaptureVideoSample,
        sampleNanoseconds: Int64,
        to kind: RecordStreamKind
    ) async throws -> (needsCheckpoint: Bool, deferredFailure: Error?) {
        struct VideoStartupSnapshot: Sendable {
            let config: RecordCaptureVideoConfig
            let targetFileName: String
            let earlyAudio: [EarlyEmbeddedAudioSample]
            let embeddedAudioInterrupted: Bool
        }

        // Coordinate first-sample startup with embedded audio gate (lock order: videoGate -> embeddedAudioGate).
        let aGate = embeddedAudioGate(for: kind)
        return try await aGate.withLock {
            let startupSnapshot = try self.stateLock.withLock { s -> VideoStartupSnapshot in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard let state = s.videoState(for: kind) else {
                    throw RecordCaptureWriterError.streamNotConfigured(kind)
                }
                guard state.status == .pending else {
                    throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: kind, status: state.status)
                }
                return VideoStartupSnapshot(
                    config: state.config,
                    targetFileName: state.targetFileName,
                    earlyAudio: state.earlyAudioBuffer,
                    embeddedAudioInterrupted: state.embeddedAudioInterruption != nil
                )
            }

            let earlyAudio = startupSnapshot.earlyAudio
            let sessionOriginHostTime: CMTime
            let sessionOriginNS: Int64
            if let firstEarly = earlyAudio.first,
               (firstEarly.hostNanoseconds < sampleNanoseconds
                || (firstEarly.hostNanoseconds == sampleNanoseconds
                    && CMTimeCompare(firstEarly.presentationTime, sample.presentationTime) < 0)) {
                sessionOriginHostTime = firstEarly.presentationTime
                sessionOriginNS = firstEarly.hostNanoseconds
            } else {
                sessionOriginHostTime = sample.presentationTime
                sessionOriginNS = sampleNanoseconds
            }

            let videoLocalPTS = try Self.computeLocalPTS(
                hostTime: sample.presentationTime,
                hostNS: sampleNanoseconds,
                originHostTime: sessionOriginHostTime,
                originNS: sessionOriginNS
            )

            var preparedEarlyAudio: [(entry: EarlyEmbeddedAudioSample, localPTS: CMTime)] = []
            preparedEarlyAudio.reserveCapacity(earlyAudio.count)
            var previousEarlyLocalPTS: CMTime?
            for entry in earlyAudio {
                let audioLocalPTS = try Self.computeLocalPTS(
                    hostTime: entry.presentationTime,
                    hostNS: entry.hostNanoseconds,
                    originHostTime: sessionOriginHostTime,
                    originNS: sessionOriginNS
                )
                if let prevLocal = previousEarlyLocalPTS, CMTimeCompare(audioLocalPTS, prevLocal) <= 0 {
                    continue
                }
                previousEarlyLocalPTS = audioLocalPTS
                preparedEarlyAudio.append((entry: entry, localPTS: audioLocalPTS))
            }

            let outputURL: URL
            do {
                outputURL = try self.owner.prepareMediaFileURL(named: startupSnapshot.targetFileName)
            } catch {
                self.markVideoStreamFailedInState(
                    kind: kind,
                    beforeFirstSample: true,
                    detail: error.localizedDescription
                )
                return (true, RecordCaptureWriterError.writerFailed(stream: kind, detail: error.localizedDescription))
            }

            let writer: VideoStreamWriter
            do {
                writer = try VideoStreamWriter(
                    kind: kind,
                    outputURL: outputURL,
                    config: startupSnapshot.config,
                    sourcePixelBuffer: sample.pixelBuffer
                )
            } catch {
                self.markVideoStreamFailedInState(
                    kind: kind,
                    beforeFirstSample: true,
                    detail: error.localizedDescription
                )
                return (true, error)
            }

            do {
                for item in preparedEarlyAudio where CMTimeCompare(item.localPTS, videoLocalPTS) <= 0 {
                    try await writer.appendAudio(
                        buffer: item.entry.buffer,
                        at: item.localPTS,
                        timeout: self.operationTimeout
                    )
                }
                _ = try await writer.append(
                    pixelBuffer: sample.pixelBuffer,
                    at: videoLocalPTS,
                    backpressurePolicy: .waitForReady,
                    timeout: self.operationTimeout,
                    isReadyOverride: nil
                )
                for item in preparedEarlyAudio where CMTimeCompare(item.localPTS, videoLocalPTS) > 0 {
                    try await writer.appendAudio(
                        buffer: item.entry.buffer,
                        at: item.localPTS,
                        timeout: self.operationTimeout
                    )
                }
                if startupSnapshot.embeddedAudioInterrupted {
                    writer.finishEmbeddedAudioInput()
                }
            } catch {
                writer.cancelBeforeFirstAcceptedSample()
                self.markVideoStreamFailedInState(
                    kind: kind,
                    beforeFirstSample: true,
                    detail: error.localizedDescription
                )
                return (true, error)
            }

            let flushedLastAudioNS = preparedEarlyAudio.last?.entry.hostNanoseconds
            let flushedLastAudioLocalPTS = preparedEarlyAudio.last?.localPTS
            let flushedMaxEndPTS: CMTime?
            if let embeddedConfig = startupSnapshot.config.embeddedAudio, !preparedEarlyAudio.isEmpty {
                var maxEndPTS: CMTime?
                for item in preparedEarlyAudio {
                    let endPTS = Self.computeAudioEndLocalPTS(
                        localPTS: item.localPTS,
                        frameCount: Int64(item.entry.buffer.frameLength),
                        sampleRate: embeddedConfig.sampleRate
                    )
                    if let existing = maxEndPTS {
                        if CMTimeCompare(endPTS, existing) > 0 {
                            maxEndPTS = endPTS
                        }
                    } else {
                        maxEndPTS = endPTS
                    }
                }
                flushedMaxEndPTS = maxEndPTS
            } else {
                flushedMaxEndPTS = nil
            }
            let sampleDuration = sample.duration

            let previousWriter: VideoStreamWriter? = self.stateLock.withLock { s in
                guard var state = s.videoState(for: kind) else { return nil }
                let existing = state.writer
                state.writer = writer
                state.resolvedColorProperties = writer.resolvedColorProperties
                state.status = .recording
                state.writerOutcome = .unfinalized
                state.declaredFileName = state.targetFileName
                state.firstSampleNanoseconds = sessionOriginNS
                state.firstHostTime = sessionOriginHostTime
                state.lastVideoSampleNanoseconds = sampleNanoseconds
                state.lastVideoLocalPTS = videoLocalPTS
                state.lastVideoSampleDuration = sampleDuration
                var combinedLastNS = sampleNanoseconds
                if let lastAudioNS = flushedLastAudioNS, let lastAudioLocal = flushedLastAudioLocalPTS {
                    state.lastAudioSampleNanoseconds = lastAudioNS
                    state.lastAudioLocalPTS = lastAudioLocal
                    state.lastAudioEndLocalPTS = flushedMaxEndPTS
                    combinedLastNS = max(combinedLastNS, lastAudioNS)
                }
                state.lastSampleNanoseconds = combinedLastNS
                state.earlyAudioBuffer.removeAll()
                state.earlyAudioBufferedFrames = 0
                s.setVideoState(state, for: kind)
                return existing
            }
            withExtendedLifetime(previousWriter) {}
            return (true, nil)
        }
    }

    private func appendSubsequentVideoSample(
        _ sample: RecordCaptureVideoSample,
        sampleNanoseconds: Int64,
        to kind: RecordStreamKind
    ) async throws -> (needsCheckpoint: Bool, deferredFailure: Error?) {
        struct VideoSteadySnapshot: Sendable {
            let writer: VideoStreamWriter
            let firstHost: CMTime
            let firstNS: Int64
            let lastVideoNS: Int64
            let lastVideoLocal: CMTime
            let backpressurePolicy: RecordVideoBackpressurePolicy
            let readinessOverride: (@Sendable (RecordStreamKind) -> Bool)?
            let appendHook: (@Sendable (RecordStreamKind) async -> Void)?
        }

        let snapshot = try stateLock.withLock { s -> VideoSteadySnapshot in
            guard s.lifecycle == .active else {
                throw RecordCaptureWriterError.takeAlreadyClosed
            }
            guard let state = s.videoState(for: kind) else {
                throw RecordCaptureWriterError.streamNotConfigured(kind)
            }
            guard state.status == .recording else {
                throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: kind, status: state.status)
            }
            guard let firstHost = state.firstHostTime,
                  let firstNS = state.firstSampleNanoseconds,
                  let lastVideoNS = state.lastVideoSampleNanoseconds,
                  let lastVideoLocal = state.lastVideoLocalPTS else {
                throw RecordCaptureWriterError.writerFailed(stream: kind, detail: "Internal stream timing state missing.")
            }
            guard let writer = state.writer else {
                throw RecordCaptureWriterError.writerFailed(stream: kind, detail: "Video writer is unavailable.")
            }
            return VideoSteadySnapshot(
                writer: writer,
                firstHost: firstHost,
                firstNS: firstNS,
                lastVideoNS: lastVideoNS,
                lastVideoLocal: lastVideoLocal,
                backpressurePolicy: state.config.backpressurePolicy,
                readinessOverride: s.videoReadinessOverrideForTesting,
                appendHook: s.videoAppendHookForTesting
            )
        }

        guard sampleNanoseconds > snapshot.lastVideoNS else {
            throw RecordCaptureWriterError.invalidSample(
                stream: kind,
                detail: "Video presentation timestamp \(sampleNanoseconds) ns must strictly increase after \(snapshot.lastVideoNS) ns."
            )
        }
        let localPTS = try Self.computeLocalPTS(
            hostTime: sample.presentationTime,
            hostNS: sampleNanoseconds,
            originHostTime: snapshot.firstHost,
            originNS: snapshot.firstNS
        )
        guard CMTimeCompare(localPTS, snapshot.lastVideoLocal) > 0 else {
            throw RecordCaptureWriterError.invalidSample(
                stream: kind,
                detail: "Video local presentation time did not advance past the previous frame."
            )
        }

        if let appendHook = snapshot.appendHook {
            await appendHook(kind)
        }

        let isReadyClosure: (@Sendable () -> Bool)?
        if let overrideFn = snapshot.readinessOverride {
            isReadyClosure = { @Sendable in overrideFn(kind) }
        } else {
            isReadyClosure = nil
        }

        let appended: Bool
        do {
            appended = try await snapshot.writer.append(
                pixelBuffer: sample.pixelBuffer,
                at: localPTS,
                backpressurePolicy: snapshot.backpressurePolicy,
                timeout: operationTimeout,
                isReadyOverride: isReadyClosure
            )
        } catch RecordCaptureWriterError.takeAlreadyClosed {
            return (false, RecordCaptureWriterError.takeAlreadyClosed)
        } catch {
            // Never cancelWriting after samples were accepted so flushed fragments survive on disk.
            markVideoStreamFailedInState(
                kind: kind,
                beforeFirstSample: false,
                detail: error.localizedDescription
            )
            return (true, error)
        }

        if !appended {
            stateLock.withLock { s in
                guard var state = s.videoState(for: kind) else { return }
                state.droppedVideoFrameCount += 1
                s.setVideoState(state, for: kind)
            }
            return (false, nil)
        }

        let delta = localPTS - snapshot.lastVideoLocal
        let sampleDuration = sample.duration
        stateLock.withLock { s in
            guard var state = s.videoState(for: kind) else { return }
            if TimelineTimeMath.isTimelineTime(delta), delta > .zero {
                state.previousVideoLocalDelta = delta
            }
            state.lastVideoSampleNanoseconds = sampleNanoseconds
            state.lastVideoLocalPTS = localPTS
            state.lastVideoSampleDuration = sampleDuration
            state.lastSampleNanoseconds = max(state.lastSampleNanoseconds ?? sampleNanoseconds, sampleNanoseconds)
            s.setVideoState(state, for: kind)
        }
        return (false, nil)
    }

    /// Appends one host-clock-timestamped linear PCM audio buffer to the embedded audio track of a
    /// `.camera` or `.screen` video stream.
    public func appendEmbeddedAudio(_ sample: RecordCaptureAudioSample, to kind: RecordStreamKind) async throws {
        guard kind == .camera || kind == .screen else {
            throw RecordCaptureWriterError.invalidSample(
                stream: kind,
                detail: "Embedded audio can only be appended to camera or screen streams."
            )
        }

        let aGate = embeddedAudioGate(for: kind)
        var needsCheckpoint = false
        var deferredFailure: Error?

        try await aGate.withLock {
            let buffer = sample.buffer
            let bufferFrameLength = Int64(buffer.frameLength)
            guard bufferFrameLength > 0 else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: kind,
                    detail: "Embedded audio PCM buffer must contain at least one frame."
                )
            }
            let bufferSampleRate = buffer.format.sampleRate
            let bufferChannelCount = Int(buffer.format.channelCount)
            let samplePresentationTime = sample.presentationTime
            let earlySample = EarlyEmbeddedAudioSample(
                buffer: buffer,
                presentationTime: samplePresentationTime,
                hostNanoseconds: 0
            )

            let sampleNanoseconds: Int64
            do {
                sampleNanoseconds = try RecordClock.normalizeHostTimestamp(samplePresentationTime)
                _ = try RecordClock.offsetNanoseconds(from: self.clock.originNanoseconds, to: sampleNanoseconds)
            } catch {
                throw RecordCaptureWriterError.invalidSample(stream: kind, detail: error.localizedDescription)
            }
            let earlyEntry = EarlyEmbeddedAudioSample(
                buffer: earlySample.buffer,
                presentationTime: samplePresentationTime,
                hostNanoseconds: sampleNanoseconds
            )

            enum Action: Sendable {
                case bufferedEarly
                case appendLive(
                    writer: VideoStreamWriter,
                    embeddedConfig: RecordCaptureEmbeddedAudioConfig,
                    originHost: CMTime,
                    originNS: Int64,
                    lastAudioNS: Int64?,
                    lastAudioLocal: CMTime?,
                    readinessOverride: (@Sendable (RecordStreamKind) -> Bool)?
                )
            }

            let action: Action = try self.stateLock.withLock { s in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard var state = s.videoState(for: kind) else {
                    throw RecordCaptureWriterError.streamNotConfigured(kind)
                }
                guard let embeddedConfig = state.config.embeddedAudio else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: kind,
                        detail: "Stream '\(kind.rawValue)' is not configured for embedded audio."
                    )
                }
                guard state.status == .pending || state.status == .recording else {
                    throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: kind, status: state.status)
                }
                if state.embeddedAudioInterruption != nil {
                    throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: kind, status: .interrupted)
                }
                guard bufferSampleRate == embeddedConfig.sampleRate,
                      bufferChannelCount == embeddedConfig.channels else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: kind,
                        detail: "Embedded audio buffer format (\(bufferSampleRate) Hz, \(bufferChannelCount) ch) does not match configured \(embeddedConfig.sampleRate) Hz, \(embeddedConfig.channels) ch."
                    )
                }

                if state.status == .pending {
                    if let prev = state.earlyAudioBuffer.last,
                       sampleNanoseconds <= prev.hostNanoseconds
                        || CMTimeCompare(samplePresentationTime, prev.presentationTime) <= 0 {
                        return .bufferedEarly
                    }
                    state.earlyAudioBuffer.append(earlyEntry)
                    state.earlyAudioBufferedFrames += bufferFrameLength
                    let maxFrames = max(
                        Int64(1),
                        Int64((embeddedConfig.maxEarlyBufferDurationSeconds * embeddedConfig.sampleRate).rounded(.up))
                    )
                    while state.earlyAudioBuffer.count > 1 && state.earlyAudioBufferedFrames > maxFrames {
                        let dropped = state.earlyAudioBuffer.removeFirst()
                        state.earlyAudioBufferedFrames -= Int64(dropped.buffer.frameLength)
                    }
                    s.setVideoState(state, for: kind)
                    return .bufferedEarly
                }

                guard let writer = state.writer,
                      let originHost = state.firstHostTime,
                      let originNS = state.firstSampleNanoseconds else {
                    throw RecordCaptureWriterError.writerFailed(
                        stream: kind,
                        detail: "Video writer is unavailable for embedded audio."
                    )
                }
                return .appendLive(
                    writer: writer,
                    embeddedConfig: embeddedConfig,
                    originHost: originHost,
                    originNS: originNS,
                    lastAudioNS: state.lastAudioSampleNanoseconds,
                    lastAudioLocal: state.lastAudioLocalPTS,
                    readinessOverride: s.embeddedAudioReadinessOverrideForTesting
                )
            }

            guard case let .appendLive(
                writer,
                embeddedConfig,
                originHost,
                originNS,
                lastAudioNS,
                lastAudioLocal,
                readinessOverride
            ) = action else {
                return
            }

            let bufferToWrite: AVAudioPCMBuffer
            let effectiveHostNS: Int64
            let localPTS: CMTime

            if sampleNanoseconds < originNS || CMTimeCompare(sample.presentationTime, originHost) < 0 {
                let preOriginNS: Int64
                if sampleNanoseconds < originNS {
                    preOriginNS = try RecordClock.offsetNanoseconds(from: sampleNanoseconds, to: originNS)
                } else {
                    preOriginNS = 1
                }
                let skipFrames = try Self.ceilFrameCount(
                    forNanoseconds: preOriginNS,
                    sampleRate: embeddedConfig.sampleRate,
                    stream: kind
                )
                if skipFrames >= Int64(buffer.frameLength) {
                    return
                }
                if skipFrames > 0 {
                    bufferToWrite = try Self.trimLeadingFrames(
                        from: buffer,
                        skipFrames: Int(skipFrames),
                        stream: kind
                    )
                    let skipDuration = Self.audioBufferDuration(
                        frameCount: skipFrames,
                        sampleRate: embeddedConfig.sampleRate
                    )
                    var trimmedHostTime = TimelineTimeMath.add(sample.presentationTime, skipDuration)
                    if !TimelineTimeMath.isTimelineTime(trimmedHostTime)
                        || CMTimeCompare(trimmedHostTime, originHost) < 0 {
                        trimmedHostTime = originHost
                    }
                    let trimmedHostNS = max(
                        originNS,
                        (try? RecordClock.normalizeHostTimestamp(trimmedHostTime)) ?? originNS
                    )
                    let trimmedLocalPTS = try Self.computeLocalPTS(
                        hostTime: trimmedHostTime,
                        hostNS: trimmedHostNS,
                        originHostTime: originHost,
                        originNS: originNS
                    )
                    if let lastAudioLocal, CMTimeCompare(trimmedLocalPTS, lastAudioLocal) <= 0 {
                        return
                    }
                    if let lastAudioNS, trimmedHostNS <= lastAudioNS {
                        return
                    }
                    effectiveHostNS = trimmedHostNS
                    localPTS = trimmedLocalPTS
                } else {
                    if let lastAudioLocal, CMTimeCompare(.zero, lastAudioLocal) <= 0 {
                        return
                    }
                    if let lastAudioNS, originNS <= lastAudioNS {
                        return
                    }
                    bufferToWrite = buffer
                    effectiveHostNS = originNS
                    localPTS = .zero
                }
            } else {
                let candidateLocalPTS = try Self.computeLocalPTS(
                    hostTime: sample.presentationTime,
                    hostNS: sampleNanoseconds,
                    originHostTime: originHost,
                    originNS: originNS
                )
                if let lastAudioNS, let lastAudioLocal {
                    guard sampleNanoseconds > lastAudioNS else {
                        throw RecordCaptureWriterError.invalidSample(
                            stream: kind,
                            detail: "Embedded audio presentation timestamp \(sampleNanoseconds) ns must strictly increase after \(lastAudioNS) ns."
                        )
                    }
                    guard CMTimeCompare(candidateLocalPTS, lastAudioLocal) > 0 else {
                        throw RecordCaptureWriterError.invalidSample(
                            stream: kind,
                            detail: "Embedded audio local presentation time did not advance past the previous buffer."
                        )
                    }
                }
                bufferToWrite = buffer
                effectiveHostNS = sampleNanoseconds
                localPTS = candidateLocalPTS
            }

            let isAudioReadyClosure: (@Sendable () -> Bool)?
            if let overrideFn = readinessOverride {
                isAudioReadyClosure = { @Sendable in overrideFn(kind) }
            } else {
                isAudioReadyClosure = nil
            }

            do {
                try await writer.appendAudio(
                    buffer: bufferToWrite,
                    at: localPTS,
                    timeout: self.operationTimeout,
                    isReadyOverride: isAudioReadyClosure
                )
            } catch RecordCaptureWriterError.takeAlreadyClosed {
                deferredFailure = RecordCaptureWriterError.takeAlreadyClosed
                return
            } catch {
                // Only mark the parent video stream failed when AVAssetWriter itself stopped writing.
                // When AVAssetWriter is still .writing, leave the parent video stream .recording so the
                // coordinator can cleanly isolate the embedded audio fault while video keeps recording.
                if !writer.isWriting {
                    // Never cancelWriting after samples were accepted so flushed fragments survive on disk.
                    self.markVideoStreamFailedInState(
                        kind: kind,
                        beforeFirstSample: false,
                        detail: error.localizedDescription
                    )
                    needsCheckpoint = true
                }
                deferredFailure = error
                return
            }

            let endPTS = Self.computeAudioEndLocalPTS(
                localPTS: localPTS,
                frameCount: Int64(bufferToWrite.frameLength),
                sampleRate: embeddedConfig.sampleRate
            )
            self.stateLock.withLock { s in
                guard var state = s.videoState(for: kind) else { return }
                state.lastAudioSampleNanoseconds = effectiveHostNS
                state.lastAudioLocalPTS = localPTS
                if let existingEnd = state.lastAudioEndLocalPTS {
                    if CMTimeCompare(endPTS, existingEnd) > 0 {
                        state.lastAudioEndLocalPTS = endPTS
                    }
                } else {
                    state.lastAudioEndLocalPTS = endPTS
                }
                state.lastSampleNanoseconds = max(state.lastSampleNanoseconds ?? effectiveHostNS, effectiveHostNS)
                s.setVideoState(state, for: kind)
            }
        }

        if needsCheckpoint {
            try await checkpointInProgressIfPossible()
        }
        if let deferredFailure {
            throw deferredFailure
        }
    }

    /// Appends one host-clock-timestamped linear PCM audio buffer to the standalone `.microphone` WAV stream.
    public func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
        var needsCheckpoint = false
        var deferredFailure: Error?

        try await microphoneGate.withLock {
            let buffer = sample.buffer
            let bufferFrameLength = Int64(buffer.frameLength)
            guard bufferFrameLength > 0 else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: .microphone,
                    detail: "Audio PCM buffer must contain at least one frame."
                )
            }
            let bufferSampleRate = buffer.format.sampleRate
            let bufferChannelCount = Int(buffer.format.channelCount)
            let bufferFormatBox = UncheckedBox(buffer.format)

            let sampleNanoseconds: Int64
            do {
                sampleNanoseconds = try RecordClock.normalizeHostTimestamp(sample.presentationTime)
                _ = try RecordClock.offsetNanoseconds(from: self.clock.originNanoseconds, to: sampleNanoseconds)
            } catch {
                throw RecordCaptureWriterError.invalidSample(stream: .microphone, detail: error.localizedDescription)
            }

            let snapshot = try self.stateLock.withLock { s -> (
                config: RecordCaptureAudioConfig,
                targetFileName: String,
                isFirstSample: Bool,
                firstNS: Int64?,
                lastNS: Int64?,
                writtenFrames: Int64,
                processingFormat: UncheckedBox<AVAudioFormat>?,
                audioFile: UncheckedBox<AVAudioFile>?
            ) in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard let state = s.microphoneState else {
                    throw RecordCaptureWriterError.streamNotConfigured(.microphone)
                }
                guard state.status == .pending || state.status == .recording else {
                    throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: .microphone, status: state.status)
                }
                guard bufferSampleRate == state.config.sampleRate,
                      bufferChannelCount == state.config.channels else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio buffer format (\(bufferSampleRate) Hz, \(bufferChannelCount) ch) does not match configured \(state.config.sampleRate) Hz, \(state.config.channels) ch."
                    )
                }
                return (
                    state.config,
                    state.targetFileName,
                    state.firstSampleNanoseconds == nil,
                    state.firstSampleNanoseconds,
                    state.lastSampleNanoseconds,
                    state.writtenFrames,
                    state.processingFormat,
                    state.audioFile
                )
            }

            let nextWrittenFrames = snapshot.writtenFrames + bufferFrameLength
            let nextDurationNS = try Self.exactAudioDurationNanoseconds(
                frameCount: nextWrittenFrames,
                sampleRate: snapshot.config.sampleRate
            )

            if !snapshot.isFirstSample {
                guard let firstNS = snapshot.firstNS,
                      let lastNS = snapshot.lastNS else {
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: "Internal audio timing state missing.")
                }
                guard sampleNanoseconds > lastNS else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio presentation timestamp \(sampleNanoseconds) ns must strictly increase after \(lastNS) ns."
                    )
                }
                let observedSpan = try RecordClock.offsetNanoseconds(from: firstNS, to: sampleNanoseconds)
                let allowedSpan = try RecordClock.addNanoseconds(
                    nextDurationNS,
                    Self.maxUnfilledAudioDriftToleranceNanoseconds
                )
                guard observedSpan <= allowedSpan else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio timestamp span (\(observedSpan) ns) exceeds written PCM WAV duration (\(nextDurationNS) ns) by more than \(Self.maxUnfilledAudioDriftToleranceNanoseconds) ns."
                    )
                }
                if let expectedFormat = snapshot.processingFormat?.value,
                   buffer.format.commonFormat != expectedFormat.commonFormat || buffer.format.isInterleaved != expectedFormat.isInterleaved {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio buffer PCM layout changed mid-stream."
                    )
                }
            }

            if snapshot.isFirstSample {
                let outputURL: URL
                do {
                    outputURL = try self.owner.prepareMediaFileURL(named: snapshot.targetFileName)
                } catch {
                    self.markAudioStreamFailedInState(beforeFirstSample: true, detail: error.localizedDescription)
                    needsCheckpoint = true
                    deferredFailure = RecordCaptureWriterError.writerFailed(stream: .microphone, detail: error.localizedDescription)
                    return
                }

                let standardFormat: AVAudioFormat?
                if snapshot.config.channels > 2 {
                    if snapshot.config.channels <= Int(UInt16.max),
                       let discreteLayout = AVAudioChannelLayout(
                           layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(snapshot.config.channels)
                       ) {
                        standardFormat = AVAudioFormat(
                            commonFormat: .pcmFormatFloat32,
                            sampleRate: snapshot.config.sampleRate,
                            interleaved: false,
                            channelLayout: discreteLayout
                        )
                    } else {
                        standardFormat = nil
                    }
                } else {
                    standardFormat = AVAudioFormat(
                        standardFormatWithSampleRate: snapshot.config.sampleRate,
                        channels: AVAudioChannelCount(snapshot.config.channels)
                    )
                }
                guard let standardFormat else {
                    let detail = "Could not construct standard PCM format for \(snapshot.config.sampleRate) Hz / \(snapshot.config.channels) ch."
                    self.markAudioStreamFailedInState(beforeFirstSample: true, detail: detail)
                    needsCheckpoint = true
                    deferredFailure = RecordCaptureWriterError.writerFailed(stream: .microphone, detail: detail)
                    return
                }

                let audioFileBox: UncheckedBox<AVAudioFile>
                do {
                    let file = try AVAudioFile(
                        forWriting: outputURL,
                        settings: standardFormat.settings,
                        commonFormat: buffer.format.commonFormat,
                        interleaved: buffer.format.isInterleaved
                    )
                    do {
                        try file.write(from: buffer)
                    } catch {
                        autoreleasepool {
                            Self.closeAudioFile(file)
                        }
                        throw error
                    }
                    audioFileBox = UncheckedBox(file)
                } catch {
                    try? FileManager.default.removeItem(at: outputURL)
                    self.markAudioStreamFailedInState(beforeFirstSample: true, detail: error.localizedDescription)
                    needsCheckpoint = true
                    deferredFailure = RecordCaptureWriterError.writerFailed(stream: .microphone, detail: error.localizedDescription)
                    return
                }

                self.stateLock.withLock { s in
                    guard var state = s.microphoneState else { return }
                    state.audioFile = audioFileBox
                    state.processingFormat = bufferFormatBox
                    state.status = .recording
                    state.writerOutcome = .unfinalized
                    state.declaredFileName = state.targetFileName
                    state.firstSampleNanoseconds = sampleNanoseconds
                    state.lastSampleNanoseconds = sampleNanoseconds
                    state.writtenFrames = nextWrittenFrames
                    s.microphoneState = state
                }
                needsCheckpoint = true
            } else {
                guard let audioFile = snapshot.audioFile?.value else {
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: "Audio WAV writer is unavailable.")
                }
                do {
                    try audioFile.write(from: buffer)
                } catch {
                    autoreleasepool {
                        let detached = self.stateLock.withLock { s -> UncheckedBox<AVAudioFile>? in
                            let existing = s.microphoneState?.audioFile
                            s.microphoneState?.audioFile = nil
                            return existing
                        }
                        Self.closeAudioFile(detached?.value)
                    }
                    self.markAudioStreamFailedInState(beforeFirstSample: false, detail: error.localizedDescription)
                    needsCheckpoint = true
                    deferredFailure = RecordCaptureWriterError.writerFailed(stream: .microphone, detail: error.localizedDescription)
                    return
                }
                self.stateLock.withLock { s in
                    guard var state = s.microphoneState else { return }
                    state.lastSampleNanoseconds = sampleNanoseconds
                    state.writtenFrames = nextWrittenFrames
                    s.microphoneState = state
                }
            }
        }

        if needsCheckpoint {
            try await checkpointInProgressIfPossible()
        }
        if let deferredFailure {
            throw deferredFailure
        }
    }

    /// Enables the standalone linear-PCM `.microphone` (`voice.wav`) stream mid-take when it was not
    /// initially configured (for example, as a fallback when `camera.mov` carrying embedded mic audio faults).
    public func enableStandaloneMicrophone(_ config: RecordCaptureAudioConfig) async throws {
        try await microphoneGate.withLock {
            try self.stateLock.withLock { s in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard s.microphoneState == nil else {
                    throw RecordCaptureWriterError.invalidConfiguration(
                        "Standalone microphone stream is already configured in this capture take."
                    )
                }
                var usedFileNames: Set<String> = []
                if let cameraName = s.cameraState?.targetFileName {
                    usedFileNames.insert(cameraName.lowercased())
                }
                if let screenName = s.screenState?.targetFileName {
                    usedFileNames.insert(screenName.lowercased())
                }
                let validated = try Self.validateAudioConfig(config, usedFileNames: &usedFileNames)
                s.microphoneState = AudioStreamState(config: validated.config, targetFileName: validated.fileName)
            }
        }
        try await checkpointInProgressIfPossible()
    }

    /// Records a monotonic live cue on the active take and persists it in the checkpoint and final manifest.
    public func appendCue(_ cue: RecordCue) async throws {
        try await manifestGate.withLock {
            try self.stateLock.withLock { s in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard cue.clockNanoseconds >= 0, cue.clockNanoseconds >= self.clock.originNanoseconds else {
                    throw RecordSessionError.validationFailed(
                        "Cue clockNanoseconds (\(cue.clockNanoseconds)) precedes clock.originNanoseconds (\(self.clock.originNanoseconds))."
                    )
                }
                _ = try RecordClock.offsetNanoseconds(from: self.clock.originNanoseconds, to: cue.clockNanoseconds)
                if let last = s.cues.last, cue.clockNanoseconds < last.clockNanoseconds {
                    throw RecordSessionError.validationFailed(
                        "Cue clockNanoseconds (\(cue.clockNanoseconds)) precedes previous cue (\(last.clockNanoseconds))."
                    )
                }
                switch cue.kind {
                case .mark, .focusNext, .redoFromHere:
                    break
                case let .layout(number):
                    guard number >= 1 else {
                        throw RecordSessionError.validationFailed("Layout cue number must be at least 1, got \(number).")
                    }
                case let .contentStart(index):
                    guard index >= 0 else {
                        throw RecordSessionError.validationFailed("Content start cue index must be non-negative, got \(index).")
                    }
                }
                s.cues.append(cue)
            }
            try self.checkpointInProgressUnderManifestGate()
        }
    }

    /// Updates the take's manifest attachments (for example after copying attachments during finalisation).
    public func updateAttachments(_ attachments: [RecordSessionAttachment]) async throws {
        try await manifestGate.withLock {
            try self.stateLock.withLock { s in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                s.attachments = attachments
            }
            try self.checkpointInProgressUnderManifestGate()
        }
    }

    /// Attaches or clears the Stage 4 pointer telemetry sidecar filename and checkpoints the manifest.
    public func setPointerLogFileName(_ fileName: String?) async throws {
        let validated: String?
        if let fileName {
            validated = try RecordSessionPath.validateLocalFileName(fileName)
        } else {
            validated = nil
        }
        try await manifestGate.withLock {
            try self.stateLock.withLock { s in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                if let validated {
                    let existingNames = [
                        s.cameraState?.targetFileName,
                        s.screenState?.targetFileName,
                        s.microphoneState?.targetFileName,
                    ].compactMap { $0?.lowercased() }
                    guard !existingNames.contains(validated.lowercased()) else {
                        throw RecordSessionError.invalidPath(
                            "Pointer log filename '\(validated)' collides with a configured stream file."
                        )
                    }
                }
                s.pointerLogFileName = validated
            }
            try self.checkpointInProgressUnderManifestGate()
        }
    }

    /// Records the latest measured source-to-host clock drift telemetry for a stream without blocking I/O.
    public func recordClockDrift(
        for stream: RecordStreamKind,
        driftPPM: Double,
        rateRatio: Double
    ) async {
        guard driftPPM.isFinite, rateRatio.isFinite, rateRatio > 0 else {
            return
        }
        stateLock.withLock { s in
            switch stream {
            case .camera, .screen:
                guard var state = s.videoState(for: stream) else { return }
                state.clockDriftPPM = driftPPM
                state.clockRateRatio = rateRatio
                s.setVideoState(state, for: stream)
            case .microphone:
                guard var state = s.microphoneState else { return }
                state.clockDriftPPM = driftPPM
                state.clockRateRatio = rateRatio
                s.microphoneState = state
            }
        }
    }

    /// Marks the embedded audio track of `.camera` or `.screen` as interrupted while allowing the
    /// parent video stream to continue recording and finalize as `.completed` & `.playable`.
    public func interruptEmbeddedAudio(
        on stream: RecordStreamKind,
        reason: RecordInterruptionReason,
        at hostTime: CMTime? = nil,
        detail: String? = nil
    ) async throws {
        guard stream == .camera || stream == .screen else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Embedded audio interruption is only valid for camera or screen streams."
            )
        }
        let interruption = try makeInterruption(reason: reason, at: hostTime, detail: detail)
        let aGate = embeddedAudioGate(for: stream)
        var didUpdate = false

        try await aGate.withLock {
            let (activeWriter, updated) = try self.stateLock.withLock { s -> (VideoStreamWriter?, Bool) in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard var state = s.videoState(for: stream) else {
                    throw RecordCaptureWriterError.streamNotConfigured(stream)
                }
                guard state.config.embeddedAudio != nil else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: stream,
                        detail: "Stream '\(stream.rawValue)' is not configured for embedded audio."
                    )
                }
                guard state.status == .pending || state.status == .recording else {
                    return (nil, false)
                }
                guard state.embeddedAudioInterruption == nil else {
                    return (nil, false)
                }
                state.embeddedAudioInterruption = interruption
                s.setVideoState(state, for: stream)
                return (state.writer, true)
            }
            didUpdate = updated
            activeWriter?.finishEmbeddedAudioInput()
        }

        if didUpdate {
            try await checkpointInProgressIfPossible()
        }
    }

    /// Marks one configured stream as interrupted mid-take without discarding surviving streams or media.
    /// If the stream already accepted samples, attempts to finalize its surviving file cleanly.
    public func interruptStream(
        _ kind: RecordStreamKind,
        reason: RecordInterruptionReason,
        at time: CMTime? = nil,
        detail: String? = nil
    ) async throws {
        let interruption = try makeInterruption(reason: reason, at: time, detail: detail)
        var didUpdate = false

        switch kind {
        case .camera, .screen:
            let vGate = videoGate(for: kind)
            let aGate = embeddedAudioGate(for: kind)
            try await vGate.withLock {
                try await aGate.withLock {
                    let snapshot = try self.stateLock.withLock { s -> VideoStreamState? in
                        guard s.lifecycle == .active else {
                            throw RecordCaptureWriterError.takeAlreadyClosed
                        }
                        guard let state = s.videoState(for: kind) else {
                            throw RecordCaptureWriterError.streamNotConfigured(kind)
                        }
                        guard state.status == .pending || state.status == .recording else {
                            return nil
                        }
                        return state
                    }
                    guard var state = snapshot else { return }

                    if state.status == .pending {
                        state.earlyAudioBuffer.removeAll()
                        state.earlyAudioBufferedFrames = 0
                        state.status = .interrupted
                        state.writerOutcome = .absent
                        state.declaredFileName = nil
                        state.interruption = interruption
                    } else {
                        let finalized = await self.finalizeVideoStream(&state, stopHostTime: time)
                        state.status = .interrupted
                        state.interruption = interruption
                        if finalized {
                            state.writerOutcome = .finalized
                        } else {
                            self.assignSurvivingUnfinalizedOrAbsentVideo(&state)
                        }
                    }
                    let updatedVideoState = state
                    let releasedWriter: VideoStreamWriter? = self.stateLock.withLock { s in
                        guard var current = s.videoState(for: kind) else { return nil }
                        let existingWriter = current.writer
                        current.writer = nil
                        current.earlyAudioBuffer.removeAll()
                        current.earlyAudioBufferedFrames = 0
                        current.status = updatedVideoState.status
                        current.writerOutcome = updatedVideoState.writerOutcome
                        current.declaredFileName = updatedVideoState.declaredFileName
                        current.durationNanoseconds = updatedVideoState.durationNanoseconds
                        current.interruption = updatedVideoState.interruption
                        s.setVideoState(current, for: kind)
                        return existingWriter
                    }
                    withExtendedLifetime(releasedWriter) {}
                    didUpdate = true
                }
            }

        case .microphone:
            try await microphoneGate.withLock {
                var (maybeState, audioFileToClose) = try self.stateLock.withLock { s -> (AudioStreamState?, UncheckedBox<AVAudioFile>?) in
                    guard s.lifecycle == .active else {
                        throw RecordCaptureWriterError.takeAlreadyClosed
                    }
                    guard var state = s.microphoneState else {
                        throw RecordCaptureWriterError.streamNotConfigured(.microphone)
                    }
                    guard state.status == .pending || state.status == .recording else {
                        return (nil, nil)
                    }
                    let detachedFile = state.audioFile
                    state.audioFile = nil
                    s.microphoneState = state
                    return (state, detachedFile)
                }
                guard var state = maybeState else { return }
                maybeState = nil

                if state.status == .pending {
                    state.status = .interrupted
                    state.writerOutcome = .absent
                    state.declaredFileName = nil
                    state.interruption = interruption
                } else {
                    let finalized = self.finalizeAudioStream(&state, audioFileToClose: &audioFileToClose)
                    state.status = .interrupted
                    state.interruption = interruption
                    if finalized {
                        state.writerOutcome = .finalized
                    } else {
                        self.assignSurvivingUnfinalizedOrAbsentAudio(&state)
                    }
                }
                let updatedAudioState = state
                self.stateLock.withLock { s in
                    guard var current = s.microphoneState else { return }
                    current.audioFile = nil
                    current.status = updatedAudioState.status
                    current.writerOutcome = updatedAudioState.writerOutcome
                    current.declaredFileName = updatedAudioState.declaredFileName
                    current.durationNanoseconds = updatedAudioState.durationNanoseconds
                    current.interruption = updatedAudioState.interruption
                    s.microphoneState = current
                }
                didUpdate = true
            }
        }

        if didUpdate {
            try await checkpointInProgressIfPossible()
        }
    }

    /// Finalizes all active stream writers, publishes the terminal manifest checkpoint, and releases
    /// exclusive take ownership. Surviving streams are preserved even if another stream failed or never started.
    @discardableResult
    public func finish(
        at stopTime: CMTime? = nil,
        interruption takeInterruption: RecordInterruption? = nil
    ) async throws -> RecordSession {
        try await withAllGatesLocked {
            let maxAcceptedNS = try self.stateLock.withLock { s -> Int64? in
                guard s.lifecycle == .active else {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                return s.maximumAcceptedSampleNanoseconds()
            }

            let endNanoseconds: Int64
            if let stopTime {
                let normalized: Int64
                do {
                    normalized = try RecordClock.normalizeHostTimestamp(stopTime)
                } catch {
                    throw RecordCaptureWriterError.invalidStopTime(error.localizedDescription)
                }
                guard normalized >= self.clock.originNanoseconds else {
                    throw RecordCaptureWriterError.invalidStopTime(
                        "Stop timestamp (\(normalized) ns) precedes take origin (\(self.clock.originNanoseconds) ns)."
                    )
                }
                if let maxAcceptedNS, normalized < maxAcceptedNS {
                    throw RecordCaptureWriterError.invalidStopTime(
                        "Stop timestamp (\(normalized) ns) precedes last accepted sample (\(maxAcceptedNS) ns)."
                    )
                }
                endNanoseconds = normalized
            } else {
                endNanoseconds = max(self.clock.originNanoseconds, maxAcceptedNS ?? self.clock.originNanoseconds)
            }

            // Detach microphone audioFile under stateLock BEFORE copying AudioStreamState out so no
            // duplicate state copy retains AVAudioFile across autoreleasepool teardown on macOS 14.
            var (camera, screen, mic, micAudioFileToClose) = self.stateLock.withLock { s -> (
                VideoStreamState?,
                VideoStreamState?,
                AudioStreamState?,
                UncheckedBox<AVAudioFile>?
            ) in
                let detachedMicFile = s.microphoneState?.audioFile
                s.microphoneState?.audioFile = nil
                return (s.cameraState, s.screenState, s.microphoneState, detachedMicFile)
            }

            if camera != nil {
                await self.finishVideoStream(&camera!, stopHostTime: stopTime)
            }
            if screen != nil {
                await self.finishVideoStream(&screen!, stopHostTime: stopTime)
            }
            if mic != nil {
                self.finishAudioStream(&mic!, audioFileToClose: &micAudioFileToClose)
            }

            let finalCamera = camera
            let finalScreen = screen
            let finalMic = mic
            let (mergedCamera, mergedScreen, mergedMic, attachmentsSnapshot, cuesSnapshot, pointerLogSnapshot, releasedWriters) = self.stateLock.withLock { s -> (
                VideoStreamState?,
                VideoStreamState?,
                AudioStreamState?,
                [RecordSessionAttachment],
                [RecordCue],
                String?,
                [VideoStreamWriter]
            ) in
                var writersToRelease: [VideoStreamWriter] = []
                if let finalCamera, var current = s.cameraState {
                    if let existingWriter = current.writer {
                        writersToRelease.append(existingWriter)
                    }
                    current.writer = nil
                    current.earlyAudioBuffer.removeAll()
                    current.earlyAudioBufferedFrames = 0
                    current.status = finalCamera.status
                    current.writerOutcome = finalCamera.writerOutcome
                    current.declaredFileName = finalCamera.declaredFileName
                    current.durationNanoseconds = finalCamera.durationNanoseconds
                    current.interruption = finalCamera.interruption
                    s.cameraState = current
                }
                if let finalScreen, var current = s.screenState {
                    if let existingWriter = current.writer {
                        writersToRelease.append(existingWriter)
                    }
                    current.writer = nil
                    current.earlyAudioBuffer.removeAll()
                    current.earlyAudioBufferedFrames = 0
                    current.status = finalScreen.status
                    current.writerOutcome = finalScreen.writerOutcome
                    current.declaredFileName = finalScreen.declaredFileName
                    current.durationNanoseconds = finalScreen.durationNanoseconds
                    current.interruption = finalScreen.interruption
                    s.screenState = current
                }
                if let finalMic, var current = s.microphoneState {
                    current.audioFile = nil
                    current.status = finalMic.status
                    current.writerOutcome = finalMic.writerOutcome
                    current.declaredFileName = finalMic.declaredFileName
                    current.durationNanoseconds = finalMic.durationNanoseconds
                    current.interruption = finalMic.interruption
                    s.microphoneState = current
                }
                return (s.cameraState, s.screenState, s.microphoneState, s.attachments, s.cues, s.pointerLogFileName, writersToRelease)
            }
            withExtendedLifetime(releasedWriters) {}

            let finishedClock = try RecordClock(
                kind: self.clock.kind,
                originNanoseconds: self.clock.originNanoseconds,
                endNanoseconds: endNanoseconds
            )
            let streams = try Self.buildRecordStreams(
                cameraState: mergedCamera,
                screenState: mergedScreen,
                microphoneState: mergedMic,
                originNanoseconds: self.clock.originNanoseconds
            )
            let allStreams = streams.all

            let allCompletedCleanly = allStreams.allSatisfy {
                $0.status == .completed && $0.embeddedAudioInterruption == nil
            }
            let anyCompletedOrFinalized = allStreams.contains {
                $0.status == .completed || $0.writerOutcome == .finalized
            }
            let allFailed = allStreams.allSatisfy { $0.status == .failed }

            let finalStatus: RecordTakeStatus
            let finalInterruption: RecordInterruption?
            if allCompletedCleanly && takeInterruption == nil {
                finalStatus = .completed
                finalInterruption = nil
            } else if anyCompletedOrFinalized || !allFailed {
                finalStatus = .interrupted
                finalInterruption = takeInterruption
            } else {
                finalStatus = .failed
                finalInterruption = takeInterruption ?? RecordInterruption(
                    reason: .writerFailed,
                    detail: "All configured capture streams failed."
                )
            }

            let finalSession = try RecordSession(
                id: self.sessionID,
                name: self.name,
                takeNumber: self.takeNumber,
                createdAt: self.createdAt,
                status: finalStatus,
                clock: finishedClock,
                streams: streams,
                interruption: finalInterruption,
                layoutID: self.layoutID,
                attachments: attachmentsSnapshot,
                cues: cuesSnapshot,
                pointerLogFileName: pointerLogSnapshot
            )

            defer {
                self.stateLock.withLock { s in
                    s.lifecycle = .closed
                }
                self.owner.close()
            }
            try self.owner.replaceCheckpoint(finalSession)
            self.stateLock.withLock { s in
                s.latestSession = finalSession
            }
            return finalSession
        }
    }

    /// Releases writer handles and the exclusive take owner lock without finalizing `session.json`
    /// and without deleting already-written media files. Intended for abrupt-exit/recovery paths.
    public func abandon() async {
        // Mark closed immediately and wake any blocked readiness waiters so abandon never stalls.
        let activeWriters = stateLock.withLock { s -> [VideoStreamWriter] in
            s.lifecycle = .closed
            return [s.cameraState?.writer, s.screenState?.writer].compactMap { $0 }
        }
        for writer in activeWriters {
            writer.wakeWaitersForAbandon()
        }
        await withAllGatesLocked {
            self.closeHandlesWithoutDeletingMedia()
            self.stateLock.withLock { s in
                s.lifecycle = .closed
            }
        }
    }

    // MARK: - Independent Playability Verification & Unfinished Take Recovery

    /// Independently observes each declared stream file in `takeDirectory` and verifies codec-level
    /// decodability (decoding at least one video frame or PCM audio buffer) with timeout guards.
    public static func verifyTakePlayability(
        at takeDirectory: URL,
        timeout: Duration = .seconds(15)
    ) async throws -> RecordTakeInspection {
        guard timeout > .zero else {
            throw RecordCaptureWriterError.invalidConfiguration("Operation timeout must be positive.")
        }
        let diskInspection = try RecordSession.inspect(takeDirectory: takeDirectory)
        var verified: [RecordStreamKind: RecordCodecPlayability] = [:]

        for entry in diskInspection.streams {
            guard case let .regularReadable(observed) = entry.fileObservation,
                  observed.byteCount > 0 else {
                continue
            }
            let fileURL = takeDirectory.appendingPathComponent(observed.fileName, isDirectory: false)
            let result = await verifyMediaFile(at: fileURL, stream: entry.stream, timeout: timeout)
            verified[entry.stream.kind] = result.playability
        }

        return try RecordSession.inspect(takeDirectory: takeDirectory) { stream, _ in
            verified[stream.kind] ?? .unverified
        }
    }

    /// Claims exclusive ownership of an unfinished (`.inProgress`) take directory, repairs any
    /// unfinalized RIFF WAV headers on disk, independently verifies codec-level playability of surviving
    /// regular files, transitions the manifest to `.partiallyRecovered` (or `.failed` when zero playable
    /// media survived), and persists the recovered checkpoint atomically via `RecordTakeOwner`.
    public static func recoverUnfinishedTake(
        at takeDirectory: URL,
        reason: RecordInterruptionReason = .processTerminated,
        detail: String? = nil,
        timeout: Duration = .seconds(15)
    ) async throws -> RecordTakeInspection {
        guard timeout > .zero else {
            throw RecordCaptureWriterError.invalidConfiguration("Operation timeout must be positive.")
        }
        let owner = try RecordTakeOwner.openExisting(at: takeDirectory)
        defer { owner.close() }

        let initial = try owner.inspect()
        guard initial.session.status == .inProgress else {
            throw RecordCaptureWriterError.recoveryRejected(
                "Take at '\(takeDirectory.path)' is not in-progress (status: \(initial.session.status.rawValue))."
            )
        }

        var mediaResults: [RecordStreamKind: MediaVerificationResult] = [:]
        for entry in initial.streams {
            guard case let .regularReadable(observed) = entry.fileObservation,
                  observed.byteCount > 0 else {
                continue
            }
            let fileURL = owner.directoryURL.appendingPathComponent(observed.fileName, isDirectory: false)
            if entry.stream.kind == .microphone || entry.stream.container == .wav {
                _ = try? repairRIFFWaveHeaderIfNeeded(at: fileURL)
            }
            mediaResults[entry.stream.kind] = await verifyMediaFile(
                at: fileURL,
                stream: entry.stream,
                timeout: timeout
            )
        }

        var recoveredStreams = RecordStreams()
        for entry in initial.streams {
            let stream = entry.stream
            let recovered = try buildRecoveredStream(
                from: entry,
                mediaResult: mediaResults[stream.kind],
                originNanoseconds: initial.session.clock.originNanoseconds
            )
            recoveredStreams[stream.kind] = recovered
        }

        let hasSurvivingPlayable = recoveredStreams.all.contains { stream in
            stream.status == .partiallyRecovered
                || (stream.status == .interrupted && stream.writerOutcome == .finalized)
        }

        let recoveredStatus: RecordTakeStatus = hasSurvivingPlayable ? .partiallyRecovered : .failed
        let recoveredInterruption = RecordInterruption(
            reason: reason,
            detail: detail ?? (hasSurvivingPlayable
                ? "Recovered unfinished take after independent media verification."
                : "Unfinished take had no independently playable media.")
        )

        let recoveredSession = try RecordSession(
            id: initial.session.id,
            name: initial.session.name,
            takeNumber: initial.session.takeNumber,
            createdAt: initial.session.createdAt,
            status: recoveredStatus,
            clock: initial.session.clock,
            streams: recoveredStreams,
            interruption: recoveredInterruption,
            layoutID: initial.session.layoutID,
            attachments: initial.session.attachments,
            cues: initial.session.cues,
            pointerLogFileName: initial.session.pointerLogFileName
        )
        try owner.replaceCheckpoint(recoveredSession)

        return try owner.inspect { stream, _ in
            mediaResults[stream.kind]?.playability ?? .unverified
        }
    }

    // MARK: - RIFF WAV Crash Repair

    /// Repairs zero, stale, or inconsistent RIFF and `data` chunk byte sizes in a WAV file left
    /// unfinalized after an abrupt process termination (`SIGKILL`), truncating any trailing partial
    /// sample frame so the payload aligns cleanly to `blockAlign` and `fsync`ing the repaired header.
    @discardableResult
    internal static func repairRIFFWaveHeaderIfNeeded(at url: URL) throws -> Bool {
        guard url.isFileURL else { return false }
        let path = url.standardizedFileURL.path
        let fd = path.withCString { cPath in
            Darwin.open(cPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        let fileSize = Int64(info.st_size)
        guard fileSize >= 44, fileSize <= Int64(UInt32.max) + 8 else {
            return false
        }

        func readExact(offset: Int64, count: Int) -> [UInt8]? {
            var buffer = [UInt8](repeating: 0, count: count)
            var total = 0
            while total < count {
                let n = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.pread(fd, base.advanced(by: total), count - total, off_t(offset + Int64(total)))
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { return nil }
                total += n
            }
            return buffer
        }

        func readLE32(_ bytes: [UInt8], at idx: Int) -> UInt32 {
            UInt32(bytes[idx])
                | (UInt32(bytes[idx + 1]) << 8)
                | (UInt32(bytes[idx + 2]) << 16)
                | (UInt32(bytes[idx + 3]) << 24)
        }

        func readLE16(_ bytes: [UInt8], at idx: Int) -> UInt16 {
            UInt16(bytes[idx]) | (UInt16(bytes[idx + 1]) << 8)
        }

        func writeLE32(_ value: UInt32, at offset: Int64) -> Bool {
            var le = value.littleEndian
            return withUnsafeBytes(of: &le) { raw in
                guard let base = raw.baseAddress else { return false }
                var written = 0
                while written < 4 {
                    let n = Darwin.pwrite(fd, base.advanced(by: written), 4 - written, off_t(offset + Int64(written)))
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    if n == 0 { return false }
                    written += n
                }
                return true
            }
        }

        guard let header = readExact(offset: 0, count: 12) else { return false }
        let riffTag: [UInt8] = [0x52, 0x49, 0x46, 0x46] // "RIFF"
        let waveTag: [UInt8] = [0x57, 0x41, 0x56, 0x45] // "WAVE"
        guard Array(header[0..<4]) == riffTag, Array(header[8..<12]) == waveTag else {
            return false
        }
        let declaredRiffSize = readLE32(header, at: 4)

        let fmtTag: [UInt8] = [0x66, 0x6D, 0x74, 0x20]  // "fmt "
        let dataTag: [UInt8] = [0x64, 0x61, 0x74, 0x61] // "data"

        var blockAlign: UInt16 = 0
        var dataSizeOffset: Int64?
        var declaredDataSize: UInt32 = 0
        var dataPayloadOffset: Int64?

        var offset: Int64 = 12
        while offset + 8 <= fileSize {
            guard let chunkHeader = readExact(offset: offset, count: 8) else { break }
            let chunkID = Array(chunkHeader[0..<4])
            let chunkSize = readLE32(chunkHeader, at: 4)
            let bodyOffset = offset + 8

            if chunkID == fmtTag {
                guard chunkSize >= 16, bodyOffset + 16 <= fileSize,
                      let fmtBytes = readExact(offset: bodyOffset, count: 16) else {
                    return false
                }
                blockAlign = readLE16(fmtBytes, at: 12)
            } else if chunkID == dataTag {
                dataSizeOffset = offset + 4
                declaredDataSize = chunkSize
                dataPayloadOffset = bodyOffset
                break
            }

            let step = Int64(chunkSize) + (Int64(chunkSize) & 1)
            let (nextOffset, overflow) = bodyOffset.addingReportingOverflow(step)
            if overflow || nextOffset <= offset {
                break
            }
            offset = nextOffset
        }

        guard blockAlign > 0,
              let dataSizeOffset,
              let dataPayloadOffset,
              dataPayloadOffset <= fileSize else {
            return false
        }

        let blockAlign64 = Int64(blockAlign)
        // If RIFF size and data size are already valid and consistent (including files with trailing metadata chunks),
        // leave the WAV untouched.
        if declaredDataSize > 0,
           Int64(declaredDataSize) % blockAlign64 == 0,
           dataPayloadOffset + Int64(declaredDataSize) <= fileSize,
           Int64(declaredRiffSize) == fileSize - 8 {
            return false
        }

        let rawPayloadBytes = fileSize - dataPayloadOffset
        let alignedPayloadBytes = (rawPayloadBytes / blockAlign64) * blockAlign64
        guard alignedPayloadBytes > 0, alignedPayloadBytes <= Int64(UInt32.max) else {
            return false
        }
        let alignedFileSize = dataPayloadOffset + alignedPayloadBytes
        let expectedRiffSize = alignedFileSize - 8
        guard expectedRiffSize > 0, expectedRiffSize <= Int64(UInt32.max) else {
            return false
        }

        if alignedFileSize < fileSize {
            while Darwin.ftruncate(fd, off_t(alignedFileSize)) != 0 {
                if errno == EINTR { continue }
                return false
            }
        }
        guard writeLE32(UInt32(expectedRiffSize), at: 4),
              writeLE32(UInt32(alignedPayloadBytes), at: dataSizeOffset) else {
            return false
        }
        while Darwin.fsync(fd) != 0 {
            if errno == EINTR { continue }
            break
        }
        return true
    }

    // MARK: - Internal Helpers

    private func videoGate(for kind: RecordStreamKind) -> RecordAsyncSerialGate {
        switch kind {
        case .camera: cameraVideoGate
        case .screen: screenVideoGate
        case .microphone: microphoneGate
        }
    }

    private func embeddedAudioGate(for kind: RecordStreamKind) -> RecordAsyncSerialGate {
        switch kind {
        case .camera: cameraEmbeddedAudioGate
        case .screen: screenEmbeddedAudioGate
        case .microphone: microphoneGate
        }
    }

    private func withAllGatesLocked<T>(_ operation: () async throws -> T) async rethrows -> T {
        try await lifecycleGate.withLock {
            try await self.cameraVideoGate.withLock {
                try await self.cameraEmbeddedAudioGate.withLock {
                    try await self.screenVideoGate.withLock {
                        try await self.screenEmbeddedAudioGate.withLock {
                            try await self.microphoneGate.withLock {
                                try await self.manifestGate.withLock {
                                    try await operation()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func makeInterruption(
        reason: RecordInterruptionReason,
        at time: CMTime?,
        detail: String?
    ) throws -> RecordInterruption {
        guard let time else {
            return RecordInterruption(reason: reason, detail: detail)
        }
        let clockNS = try RecordClock.normalizeHostTimestamp(time)
        return try RecordInterruption(
            reason: reason,
            at: clockNS,
            relativeTo: clock.originNanoseconds,
            detail: detail
        )
    }

    private func markVideoStreamFailedInState(
        kind: RecordStreamKind,
        beforeFirstSample: Bool,
        detail: String
    ) {
        let (survivingFileName, releasedWriter): (String?, VideoStreamWriter?) = stateLock.withLock { s in
            guard var state = s.videoState(for: kind) else { return (nil, nil) }
            let existingWriter = state.writer
            state.writer = nil
            state.earlyAudioBuffer.removeAll()
            state.earlyAudioBufferedFrames = 0
            state.status = .failed
            state.interruption = RecordInterruption(reason: .writerFailed, detail: detail)
            if beforeFirstSample {
                state.writerOutcome = .absent
                state.declaredFileName = nil
                s.setVideoState(state, for: kind)
                return (nil, existingWriter)
            }
            s.setVideoState(state, for: kind)
            return (state.declaredFileName, existingWriter)
        }
        withExtendedLifetime(releasedWriter) {}
        if !beforeFirstSample {
            let readable = survivingFileName.flatMap { name -> Bool in
                if case .regularReadable = (try? owner.observeStreamFile(name)) {
                    return true
                }
                return false
            } ?? false
            stateLock.withLock { s in
                guard var state = s.videoState(for: kind) else { return }
                if readable {
                    state.writerOutcome = .unfinalized
                } else {
                    state.writerOutcome = .absent
                    state.declaredFileName = nil
                }
                s.setVideoState(state, for: kind)
            }
        }
    }

    private func markAudioStreamFailedInState(
        beforeFirstSample: Bool,
        detail: String
    ) {
        let survivingFileName: String? = stateLock.withLock { s in
            guard var state = s.microphoneState else { return nil }
            state.status = .failed
            state.interruption = RecordInterruption(reason: .writerFailed, detail: detail)
            if beforeFirstSample {
                state.writerOutcome = .absent
                state.declaredFileName = nil
                s.microphoneState = state
                return nil
            }
            s.microphoneState = state
            return state.declaredFileName
        }
        if !beforeFirstSample {
            let readable = survivingFileName.flatMap { name -> Bool in
                if case .regularReadable = (try? owner.observeStreamFile(name)) {
                    return true
                }
                return false
            } ?? false
            stateLock.withLock { s in
                guard var state = s.microphoneState else { return }
                if readable {
                    state.writerOutcome = .unfinalized
                } else {
                    state.writerOutcome = .absent
                    state.declaredFileName = nil
                }
                s.microphoneState = state
            }
        }
    }

    private func assignSurvivingUnfinalizedOrAbsentVideo(_ state: inout VideoStreamState) {
        if let fileName = state.declaredFileName,
           case .regularReadable = (try? owner.observeStreamFile(fileName)) {
            state.writerOutcome = .unfinalized
        } else {
            state.writerOutcome = .absent
            state.declaredFileName = nil
        }
    }

    private func assignSurvivingUnfinalizedOrAbsentAudio(_ state: inout AudioStreamState) {
        if let fileName = state.declaredFileName,
           case .regularReadable = (try? owner.observeStreamFile(fileName)) {
            state.writerOutcome = .unfinalized
        } else {
            state.writerOutcome = .absent
            state.declaredFileName = nil
        }
    }

    private func finishVideoStream(_ state: inout VideoStreamState, stopHostTime: CMTime?) async {
        switch state.status {
        case .pending:
            state.earlyAudioBuffer.removeAll()
            state.earlyAudioBufferedFrames = 0
            state.status = .missingFirstSample
            state.writerOutcome = .absent
            state.declaredFileName = nil
        case .recording:
            let finalized = await finalizeVideoStream(&state, stopHostTime: stopHostTime)
            if finalized {
                state.status = .completed
                state.writerOutcome = .finalized
                state.interruption = nil
            } else {
                state.status = .failed
                state.interruption = state.interruption ?? RecordInterruption(
                    reason: .writerFailed,
                    detail: "Video writer failed to finalize."
                )
                assignSurvivingUnfinalizedOrAbsentVideo(&state)
            }
        case .completed, .missingFirstSample, .interrupted, .partiallyRecovered, .failed:
            break
        }
    }

    private func finalizeVideoStream(_ state: inout VideoStreamState, stopHostTime: CMTime?) async -> Bool {
        guard let writer = state.writer else {
            return false
        }
        let videoEndLocalTime = Self.computeVideoSessionEndTime(state: state, stopHostTime: stopHostTime)
        let endLocalTime: CMTime
        if let audioEnd = state.lastAudioEndLocalPTS, CMTimeCompare(audioEnd, videoEndLocalTime) > 0 {
            endLocalTime = audioEnd
        } else {
            endLocalTime = videoEndLocalTime
        }
        state.writer = nil
        do {
            try await writer.finish(endSourceTime: endLocalTime, timeout: operationTimeout)
        } catch {
            state.interruption = RecordInterruption(reason: .writerFailed, detail: error.localizedDescription)
            return false
        }

        let observedSpan: Int64
        if let first = state.firstSampleNanoseconds, let last = state.lastSampleNanoseconds {
            observedSpan = (try? RecordClock.offsetNanoseconds(from: first, to: last)) ?? 0
        } else {
            observedSpan = 0
        }

        let measuredDuration = await Self.measureVideoDurationNanoseconds(
            at: writer.outputURL,
            kind: state.kind,
            timeout: operationTimeout
        )
        let fallbackDuration = (try? RecordClock.normalizeHostTimestamp(endLocalTime)) ?? observedSpan
        state.durationNanoseconds = max(observedSpan, measuredDuration ?? fallbackDuration)
        return true
    }

    private func finishAudioStream(
        _ state: inout AudioStreamState,
        audioFileToClose: inout UncheckedBox<AVAudioFile>?
    ) {
        switch state.status {
        case .pending:
            audioFileToClose = nil
            state.audioFile = nil
            state.status = .missingFirstSample
            state.writerOutcome = .absent
            state.declaredFileName = nil
        case .recording:
            if finalizeAudioStream(&state, audioFileToClose: &audioFileToClose) {
                state.status = .completed
                state.writerOutcome = .finalized
                state.interruption = nil
            } else {
                state.status = .failed
                state.interruption = state.interruption ?? RecordInterruption(
                    reason: .writerFailed,
                    detail: "Audio WAV writer failed to finalize."
                )
                assignSurvivingUnfinalizedOrAbsentAudio(&state)
            }
        case .completed, .missingFirstSample, .interrupted, .partiallyRecovered, .failed:
            audioFileToClose = nil
            state.audioFile = nil
        }
    }

    private func finalizeAudioStream(
        _ state: inout AudioStreamState,
        audioFileToClose: inout UncheckedBox<AVAudioFile>?
    ) -> Bool {
        // Release AVAudioFile strictly inside autoreleasepool BEFORE observing or re-opening the WAV,
        // preventing the macOS 14 close race where ExtAudioFileDispose only runs on dealloc.
        let hadFile: Bool = autoreleasepool {
            let detached = audioFileToClose ?? state.audioFile
            audioFileToClose = nil
            state.audioFile = nil
            guard let fileBox = detached else {
                return false
            }
            Self.closeAudioFile(fileBox.value)
            return true
        }
        guard hadFile else {
            return false
        }

        guard let fileName = state.declaredFileName,
              case let .regularReadable(observed) = (try? owner.observeStreamFile(fileName)),
              observed.byteCount > 0 else {
            state.interruption = RecordInterruption(
                reason: .writerFailed,
                detail: "Finalized WAV file is missing or empty."
            )
            return false
        }

        let fileURL = owner.directoryURL.appendingPathComponent(fileName, isDirectory: false)
        let frameCount: Int64
        let sampleRate: Double
        if let readBack = try? AVAudioFile(forReading: fileURL), readBack.length > 0 {
            frameCount = readBack.length
            sampleRate = readBack.fileFormat.sampleRate
        } else {
            frameCount = state.writtenFrames
            sampleRate = state.config.sampleRate
        }

        guard let writtenDurationNS = try? Self.exactAudioDurationNanoseconds(
            frameCount: frameCount,
            sampleRate: sampleRate
        ) else {
            return false
        }
        let observedSpan: Int64
        if let first = state.firstSampleNanoseconds, let last = state.lastSampleNanoseconds {
            observedSpan = (try? RecordClock.offsetNanoseconds(from: first, to: last)) ?? 0
        } else {
            observedSpan = 0
        }
        state.durationNanoseconds = max(observedSpan, writtenDurationNS)
        return true
    }

    private func checkpointInProgressIfPossible() async throws {
        try await manifestGate.withLock {
            try self.checkpointInProgressUnderManifestGate()
        }
    }

    private func checkpointInProgressUnderManifestGate() throws {
        let candidateSession: RecordSession? = try stateLock.withLock { s in
            guard s.lifecycle == .active, s.hasAnyActiveStream() else {
                return nil
            }
            let streams = try Self.buildRecordStreams(
                cameraState: s.cameraState,
                screenState: s.screenState,
                microphoneState: s.microphoneState,
                originNanoseconds: clock.originNanoseconds
            )
            return try RecordSession(
                id: sessionID,
                name: name,
                takeNumber: takeNumber,
                createdAt: createdAt,
                status: .inProgress,
                clock: clock,
                streams: streams,
                layoutID: layoutID,
                attachments: s.attachments,
                cues: s.cues,
                pointerLogFileName: s.pointerLogFileName
            )
        }
        guard let session = candidateSession else { return }
        try owner.replaceCheckpoint(session)
        stateLock.withLock { s in
            if s.lifecycle == .active {
                s.latestSession = session
            }
        }
    }

    private static func buildRecordStreams(
        cameraState: VideoStreamState?,
        screenState: VideoStreamState?,
        microphoneState: AudioStreamState?,
        originNanoseconds: Int64
    ) throws -> RecordStreams {
        RecordStreams(
            camera: try cameraState.map { try makeVideoRecordStream($0, originNanoseconds: originNanoseconds) },
            microphone: try microphoneState.map { try makeAudioRecordStream($0, originNanoseconds: originNanoseconds) },
            screen: try screenState.map { try makeVideoRecordStream($0, originNanoseconds: originNanoseconds) }
        )
    }

    private func closeHandlesWithoutDeletingMedia() {
        autoreleasepool {
            let (releasedWriters, audioFileBox): ([VideoStreamWriter], UncheckedBox<AVAudioFile>?) = stateLock.withLock { s in
                s.cameraState?.earlyAudioBuffer.removeAll()
                s.cameraState?.earlyAudioBufferedFrames = 0
                s.screenState?.earlyAudioBuffer.removeAll()
                s.screenState?.earlyAudioBufferedFrames = 0
                let writers = [s.cameraState?.writer, s.screenState?.writer].compactMap { $0 }
                s.cameraState?.writer = nil
                s.screenState?.writer = nil
                let file = s.microphoneState?.audioFile
                s.microphoneState?.audioFile = nil
                return (writers, file)
            }
            withExtendedLifetime(releasedWriters) {}
            if let audioFile = audioFileBox?.value {
                Self.closeAudioFile(audioFile)
            }
        }
        owner.close()
    }

    private static func closeAudioFile(_ file: AVAudioFile?) {
        guard let file else { return }
        if #available(macOS 15.0, *) {
            file.close()
        }
    }

    private static func computeVideoSessionEndTime(state: VideoStreamState, stopHostTime: CMTime?) -> CMTime {
        let lastLocal = state.lastVideoLocalPTS ?? .zero
        if let explicitDuration = state.lastVideoSampleDuration,
           TimelineTimeMath.isTimelineTime(explicitDuration),
           explicitDuration > .zero {
            let end = TimelineTimeMath.add(lastLocal, explicitDuration)
            if TimelineTimeMath.isTimelineTime(end), CMTimeCompare(end, lastLocal) > 0 {
                return end
            }
        }
        if let stopHostTime, let firstHost = state.firstHostTime {
            let stopLocal = TimelineTimeMath.offset(.zero, from: firstHost, to: stopHostTime)
            if TimelineTimeMath.isTimelineTime(stopLocal), CMTimeCompare(stopLocal, lastLocal) > 0 {
                return stopLocal
            }
        }
        let tail: CMTime
        if let fps = state.config.nominalFrameRate, fps.isFinite, fps > 0 {
            let ticks = max(1, Int64((120_000.0 / fps).rounded()))
            tail = CMTime(value: ticks, timescale: 120_000)
        } else if let delta = state.previousVideoLocalDelta,
                  TimelineTimeMath.isTimelineTime(delta),
                  delta > .zero {
            tail = delta
        } else {
            tail = CMTime(value: 1, timescale: 30)
        }
        let end = TimelineTimeMath.add(lastLocal, tail)
        return TimelineTimeMath.isTimelineTime(end) && CMTimeCompare(end, lastLocal) > 0
            ? end
            : lastLocal + CMTime(value: 1, timescale: 30)
    }

    private static func computeLocalPTS(
        hostTime: CMTime,
        hostNS: Int64,
        originHostTime: CMTime,
        originNS: Int64
    ) throws -> CMTime {
        if CMTimeCompare(hostTime, originHostTime) <= 0 && hostNS <= originNS {
            return .zero
        }
        let computed = TimelineTimeMath.offset(.zero, from: originHostTime, to: hostTime)
        if TimelineTimeMath.isTimelineTime(computed), computed >= .zero {
            return computed
        }
        let deltaNS = try RecordClock.offsetNanoseconds(from: originNS, to: hostNS)
        return CMTime(value: max(0, deltaNS), timescale: CMTimeScale(RecordClock.nanosecondsPerSecond))
    }

    private static func audioBufferDuration(frameCount: Int64, sampleRate: Double) -> CMTime {
        if sampleRate.rounded() == sampleRate,
           let wholeRate = Int64(exactly: sampleRate),
           let rateScale = Int32(exactly: wholeRate),
           rateScale > 0 {
            return CMTime(value: frameCount, timescale: rateScale)
        }
        return CMTime(
            seconds: Double(frameCount) / sampleRate,
            preferredTimescale: CMTimeScale(RecordClock.nanosecondsPerSecond)
        )
    }

    private static func computeAudioEndLocalPTS(
        localPTS: CMTime,
        frameCount: Int64,
        sampleRate: Double
    ) -> CMTime {
        let duration = audioBufferDuration(frameCount: frameCount, sampleRate: sampleRate)
        let sum = TimelineTimeMath.add(localPTS, duration)
        if TimelineTimeMath.isTimelineTime(sum), CMTimeCompare(sum, localPTS) > 0 {
            return sum
        }
        return localPTS + duration
    }

    private static func ceilFrameCount(
        forNanoseconds nanoseconds: Int64,
        sampleRate: Double,
        stream: RecordStreamKind
    ) throws -> Int64 {
        guard nanoseconds >= 0, sampleRate.isFinite, sampleRate > 0 else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Invalid pre-origin audio duration or sample rate."
            )
        }
        if sampleRate.rounded() == sampleRate,
           let wholeRate = UInt64(exactly: sampleRate),
           wholeRate > 0 {
            let nsPerSec = UInt64(RecordClock.nanosecondsPerSecond)
            let product = UInt64(nanoseconds).multipliedFullWidth(by: wholeRate)
            let (low, carry) = product.low.addingReportingOverflow(nsPerSec - 1)
            let high = product.high &+ (carry ? 1 : 0)
            guard high < nsPerSec else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: stream,
                    detail: "Trimmed audio frame count overflows Int64."
                )
            }
            let (quotient, _) = nsPerSec.dividingFullWidth((high, low))
            guard quotient <= UInt64(Int64.max) else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: stream,
                    detail: "Trimmed audio frame count overflows Int64."
                )
            }
            return Int64(quotient)
        }
        let frames = ceil(Double(nanoseconds) * sampleRate / Double(RecordClock.nanosecondsPerSecond))
        guard frames.isFinite, frames >= 0, frames <= Double(Int64.max) else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Trimmed audio frame count overflows Int64."
            )
        }
        return Int64(frames)
    }

    private static func trimLeadingFrames(
        from buffer: AVAudioPCMBuffer,
        skipFrames: Int,
        stream: RecordStreamKind
    ) throws -> AVAudioPCMBuffer {
        let totalFrames = Int(buffer.frameLength)
        let remainingFrames = totalFrames - skipFrames
        guard skipFrames > 0, remainingFrames > 0,
              let remainingFrameCount = AVAudioFrameCount(exactly: remainingFrames) else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Cannot trim \(skipFrames) leading frames from \(totalFrames)-frame audio buffer."
            )
        }
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Audio buffer format has invalid mBytesPerFrame (\(bytesPerFrame))."
            )
        }
        guard let trimmed = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: remainingFrameCount) else {
            throw RecordCaptureWriterError.writerFailed(
                stream: stream,
                detail: "Failed to allocate trimmed audio PCM buffer for \(remainingFrames) frames."
            )
        }
        trimmed.frameLength = remainingFrameCount

        let sourceList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destinationList = UnsafeMutableAudioBufferListPointer(trimmed.mutableAudioBufferList)
        guard sourceList.count == destinationList.count else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Audio buffer plane count mismatch while trimming (\(sourceList.count) vs \(destinationList.count))."
            )
        }

        let byteOffset = skipFrames * bytesPerFrame
        let copyBytes = remainingFrames * bytesPerFrame
        for index in 0..<sourceList.count {
            let src = sourceList[index]
            let dst = destinationList[index]
            guard let srcData = src.mData,
                  let dstData = dst.mData,
                  byteOffset + copyBytes <= Int(src.mDataByteSize),
                  copyBytes <= Int(dst.mDataByteSize) else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: stream,
                    detail: "Audio buffer plane \(index) byte bounds exceeded during pre-origin trim."
                )
            }
            memcpy(dstData, srcData.advanced(by: byteOffset), copyBytes)
        }
        return trimmed
    }

    private static func makeVideoRecordStream(
        _ state: VideoStreamState,
        originNanoseconds: Int64
    ) throws -> RecordStream {
        let droppedCount = state.droppedVideoFrameCount > 0 ? state.droppedVideoFrameCount : nil
        let timing: RecordStreamTiming
        if let firstNS = state.firstSampleNanoseconds {
            timing = try RecordStreamTiming(
                firstSampleNanoseconds: firstNS,
                lastSampleNanoseconds: state.lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: state.durationNanoseconds,
                isVariableFrameRate: state.config.isVariableFrameRate,
                clockDriftPPM: state.clockDriftPPM,
                clockRateRatio: state.clockRateRatio,
                droppedVideoFrameCount: droppedCount
            )
        } else {
            timing = .missingFirstSample(
                isVariableFrameRate: state.config.isVariableFrameRate,
                clockDriftPPM: state.clockDriftPPM,
                clockRateRatio: state.clockRateRatio,
                droppedVideoFrameCount: droppedCount
            )
        }
        let includeAudioMetadata: Bool
        if state.config.embeddedAudio == nil {
            includeAudioMetadata = false
        } else if state.status == .completed && state.lastAudioSampleNanoseconds == nil && state.embeddedAudioInterruption == nil {
            // Finalized video stream received zero embedded audio samples (e.g. silent desktop),
            // so no audio track was written into the MOV container.
            includeAudioMetadata = false
        } else {
            includeAudioMetadata = true
        }
        let resolvedColor = state.resolvedColorProperties
        return RecordStream(
            kind: state.kind,
            status: state.status,
            writerOutcome: state.writerOutcome,
            fileName: state.declaredFileName,
            container: .mov,
            isFragmented: state.config.fragmentInterval != nil,
            timing: timing,
            video: RecordVideoMetadata(
                width: state.config.width,
                height: state.config.height,
                nominalFrameRate: state.config.nominalFrameRate,
                codec: state.config.codec,
                colorSpace: state.config.colorSpace,
                rotationDegrees: state.config.rotationDegrees,
                colorPrimaries: resolvedColor?.colorPrimaries,
                transferFunction: resolvedColor?.transferFunction,
                yCbCrMatrix: resolvedColor?.yCbCrMatrix,
                bitDepth: resolvedColor?.bitDepth
            ),
            audio: includeAudioMetadata ? state.config.embeddedAudio.map { embedded in
                RecordAudioMetadata(
                    content: embedded.content,
                    codec: embedded.codec,
                    sampleRate: embedded.sampleRate,
                    channels: embedded.channels,
                    duplicateOf: embedded.duplicateOf
                )
            } : nil,
            sourceDevice: state.config.sourceDevice,
            interruption: state.interruption,
            embeddedAudioInterruption: state.embeddedAudioInterruption
        )
    }

    private static func makeAudioRecordStream(
        _ state: AudioStreamState,
        originNanoseconds: Int64
    ) throws -> RecordStream {
        let timing: RecordStreamTiming
        if let firstNS = state.firstSampleNanoseconds {
            timing = try RecordStreamTiming(
                firstSampleNanoseconds: firstNS,
                lastSampleNanoseconds: state.lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: state.durationNanoseconds,
                isVariableFrameRate: false,
                clockDriftPPM: state.clockDriftPPM,
                clockRateRatio: state.clockRateRatio
            )
        } else {
            timing = .missingFirstSample(
                isVariableFrameRate: false,
                clockDriftPPM: state.clockDriftPPM,
                clockRateRatio: state.clockRateRatio
            )
        }
        return RecordStream(
            kind: .microphone,
            status: state.status,
            writerOutcome: state.writerOutcome,
            fileName: state.declaredFileName,
            container: .wav,
            isFragmented: false,
            timing: timing,
            video: nil,
            audio: RecordAudioMetadata(
                content: .microphone,
                codec: .pcm,
                sampleRate: state.config.sampleRate,
                channels: state.config.channels
            ),
            sourceDevice: state.config.sourceDevice,
            interruption: state.interruption
        )
    }

    // MARK: - Configuration Validation

    private struct ValidatedVideoConfig {
        let config: RecordCaptureVideoConfig
        let fileName: String
    }

    private struct ValidatedAudioConfig {
        let config: RecordCaptureAudioConfig
        let fileName: String
    }

    private struct ValidatedConfiguration {
        let clock: RecordClock
        let camera: ValidatedVideoConfig?
        let screen: ValidatedVideoConfig?
        let microphone: ValidatedAudioConfig?
        let pointerLogFileName: String?
    }

    private static func validateConfiguration(_ configuration: RecordCaptureConfiguration) throws -> ValidatedConfiguration {
        guard !configuration.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !configuration.name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw RecordCaptureWriterError.invalidConfiguration(
                "Session name must be non-empty without control characters."
            )
        }
        guard configuration.camera != nil || configuration.screen != nil || configuration.microphone != nil else {
            throw RecordCaptureWriterError.invalidConfiguration(
                "At least one capture stream (camera, screen, or microphone) must be configured."
            )
        }
        guard configuration.operationTimeout > .zero else {
            throw RecordCaptureWriterError.invalidConfiguration("Operation timeout must be positive.")
        }

        let clock: RecordClock
        do {
            clock = try RecordClock(kind: configuration.clockKind, origin: configuration.originTime)
        } catch {
            throw RecordCaptureWriterError.invalidConfiguration(error.localizedDescription)
        }

        var usedFileNames: Set<String> = []
        let pointerLogFileName: String?
        if let rawPointerName = configuration.pointerLogFileName {
            do {
                let validatedName = try RecordSessionPath.validateLocalFileName(rawPointerName)
                usedFileNames.insert(validatedName.lowercased())
                pointerLogFileName = validatedName
            } catch {
                throw RecordCaptureWriterError.invalidConfiguration(error.localizedDescription)
            }
        } else {
            pointerLogFileName = nil
        }
        let camera = try configuration.camera.map {
            try validateVideoConfig($0, kind: .camera, usedFileNames: &usedFileNames)
        }
        let screen = try configuration.screen.map {
            try validateVideoConfig($0, kind: .screen, usedFileNames: &usedFileNames)
        }
        let microphone = try configuration.microphone.map {
            try validateAudioConfig($0, usedFileNames: &usedFileNames)
        }
        return ValidatedConfiguration(
            clock: clock,
            camera: camera,
            screen: screen,
            microphone: microphone,
            pointerLogFileName: pointerLogFileName
        )
    }

    private static func validateVideoConfig(
        _ config: RecordCaptureVideoConfig,
        kind: RecordStreamKind,
        usedFileNames: inout Set<String>
    ) throws -> ValidatedVideoConfig {
        guard config.width > 0, config.height > 0 else {
            throw RecordCaptureWriterError.invalidConfiguration(
                "\(kind.rawValue) video dimensions must be positive."
            )
        }
        if let fps = config.nominalFrameRate {
            guard fps.isFinite, fps > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) nominalFrameRate must be finite and positive."
                )
            }
        }
        if let rotation = config.rotationDegrees {
            guard [0, 90, 180, 270].contains(rotation) else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) rotationDegrees must be 0, 90, 180, or 270."
                )
            }
        }
        if let interval = config.fragmentInterval {
            guard TimelineTimeMath.isTimelineTime(interval), interval > .zero else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) fragmentInterval must be a positive finite CMTime."
                )
            }
        }
        if let averageBitRate = config.averageBitRate {
            guard averageBitRate > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) averageBitRate must be positive."
                )
            }
        }
        if let maxKeyFrameIntervalSeconds = config.maxKeyFrameIntervalSeconds {
            guard maxKeyFrameIntervalSeconds.isFinite, maxKeyFrameIntervalSeconds > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) maxKeyFrameIntervalSeconds must be finite and positive."
                )
            }
        }
        if kind != .screen, config.sourceDevice?.screenTargetKind != nil {
            throw RecordCaptureWriterError.invalidConfiguration("Only the screen stream may specify screenTargetKind.")
        }
        if let embeddedAudio = config.embeddedAudio {
            switch kind {
            case .screen:
                guard embeddedAudio.content == .systemAudio else {
                    throw RecordCaptureWriterError.invalidConfiguration(
                        "Screen embedded audio content must be 'system-audio', got '\(embeddedAudio.content.rawValue)'."
                    )
                }
            case .camera:
                guard embeddedAudio.content == .microphone else {
                    throw RecordCaptureWriterError.invalidConfiguration(
                        "Camera embedded audio content must be 'microphone', got '\(embeddedAudio.content.rawValue)'."
                    )
                }
            case .microphone:
                throw RecordCaptureWriterError.invalidConfiguration("Standalone microphone stream cannot configure embedded audio.")
            }
            guard embeddedAudio.sampleRate.isFinite, embeddedAudio.sampleRate > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio sampleRate must be finite and positive."
                )
            }
            guard embeddedAudio.channels > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio channels must be positive."
                )
            }
            guard embeddedAudio.maxEarlyBufferSamples > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio maxEarlyBufferSamples must be positive."
                )
            }
            guard embeddedAudio.maxEarlyBufferDurationSeconds.isFinite,
                  embeddedAudio.maxEarlyBufferDurationSeconds > 0 else {
                throw RecordCaptureWriterError.invalidConfiguration(
                    "\(kind.rawValue) embedded audio maxEarlyBufferDurationSeconds must be finite and positive."
                )
            }
            if let bitRate = embeddedAudio.bitRate {
                guard bitRate > 0 else {
                    throw RecordCaptureWriterError.invalidConfiguration(
                        "\(kind.rawValue) embedded audio bitRate must be positive."
                    )
                }
            }
            if let duplicateOf = embeddedAudio.duplicateOf {
                guard duplicateOf != kind else {
                    throw RecordCaptureWriterError.invalidConfiguration(
                        "\(kind.rawValue) embedded audio cannot mark itself as duplicateOf."
                    )
                }
            }
        }
        let rawName = config.fileName ?? kind.defaultFileName
        let validatedName: String
        do {
            validatedName = try RecordSessionPath.validateLocalFileName(rawName)
        } catch {
            throw RecordCaptureWriterError.invalidConfiguration(error.localizedDescription)
        }
        guard usedFileNames.insert(validatedName.lowercased()).inserted else {
            throw RecordCaptureWriterError.invalidConfiguration("Duplicate local filename '\(validatedName)'.")
        }
        return ValidatedVideoConfig(config: config, fileName: validatedName)
    }

    private static func validateAudioConfig(
        _ config: RecordCaptureAudioConfig,
        usedFileNames: inout Set<String>
    ) throws -> ValidatedAudioConfig {
        guard config.sampleRate.isFinite, config.sampleRate > 0 else {
            throw RecordCaptureWriterError.invalidConfiguration("Microphone sampleRate must be finite and positive.")
        }
        guard config.channels > 0 else {
            throw RecordCaptureWriterError.invalidConfiguration("Microphone channel count must be positive.")
        }
        if config.sourceDevice?.screenTargetKind != nil {
            throw RecordCaptureWriterError.invalidConfiguration("Microphone stream must not specify screenTargetKind.")
        }
        let rawName = config.fileName ?? RecordStreamKind.microphone.defaultFileName
        let validatedName: String
        do {
            validatedName = try RecordSessionPath.validateLocalFileName(rawName)
        } catch {
            throw RecordCaptureWriterError.invalidConfiguration(error.localizedDescription)
        }
        guard usedFileNames.insert(validatedName.lowercased()).inserted else {
            throw RecordCaptureWriterError.invalidConfiguration("Duplicate local filename '\(validatedName)'.")
        }
        return ValidatedAudioConfig(config: config, fileName: validatedName)
    }

    private static func exactAudioDurationNanoseconds(frameCount: Int64, sampleRate: Double) throws -> Int64 {
        guard frameCount >= 0 else {
            throw RecordCaptureWriterError.invalidSample(stream: .microphone, detail: "Frame count must be non-negative.")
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

    // MARK: - Media Inspection & Timeout Guards

    private struct MediaVerificationResult: Sendable {
        let playability: RecordCodecPlayability
        let durationNanoseconds: Int64?
    }

    private static func buildRecoveredStream(
        from entry: RecordStreamInspection,
        mediaResult: MediaVerificationResult?,
        originNanoseconds: Int64
    ) throws -> RecordStream {
        let stream = entry.stream
        if stream.status == .pending {
            return RecordStream(
                kind: stream.kind,
                status: .missingFirstSample,
                writerOutcome: .absent,
                fileName: nil,
                container: stream.container,
                isFragmented: stream.isFragmented,
                timing: .missingFirstSample(isVariableFrameRate: stream.timing.isVariableFrameRate),
                video: stream.video,
                audio: stream.audio,
                sourceDevice: stream.sourceDevice,
                interruption: nil
            )
        }

        if let firstNS = stream.timing.firstSampleNanoseconds,
           stream.fileName != nil,
           let mediaResult,
           mediaResult.playability == .playable {
            let recoveredDuration = mediaResult.durationNanoseconds ?? stream.timing.durationNanoseconds
            let recoveredLast: Int64?
            if let existingLast = stream.timing.lastSampleNanoseconds,
               let recoveredDuration,
               let span = try? RecordClock.offsetNanoseconds(from: firstNS, to: existingLast),
               recoveredDuration >= span {
                recoveredLast = existingLast
            } else if recoveredDuration != nil {
                recoveredLast = nil
            } else {
                recoveredLast = stream.timing.lastSampleNanoseconds
            }

            let recoveredTiming = try RecordStreamTiming(
                firstSampleNanoseconds: firstNS,
                lastSampleNanoseconds: recoveredLast,
                relativeTo: originNanoseconds,
                durationNanoseconds: recoveredDuration,
                isVariableFrameRate: stream.timing.isVariableFrameRate,
                clockDriftPPM: stream.timing.clockDriftPPM,
                clockRateRatio: stream.timing.clockRateRatio,
                droppedVideoFrameCount: stream.timing.droppedVideoFrameCount
            )

            // Preserve an already finalized mid-take interruption; otherwise mark as partiallyRecovered.
            let recoveredStatus: RecordStreamStatus = (stream.status == .interrupted && stream.writerOutcome == .finalized)
                ? .interrupted
                : .partiallyRecovered
            let recoveredOutcome: RecordWriterOutcome = stream.writerOutcome == .finalized ? .finalized : .unfinalized

            return RecordStream(
                kind: stream.kind,
                status: recoveredStatus,
                writerOutcome: recoveredOutcome,
                fileName: stream.fileName,
                container: stream.container,
                isFragmented: stream.isFragmented,
                timing: recoveredTiming,
                video: stream.video,
                audio: stream.audio,
                sourceDevice: stream.sourceDevice,
                interruption: recoveredStatus == .interrupted ? stream.interruption : nil,
                embeddedAudioInterruption: stream.embeddedAudioInterruption
            )
        }

        if stream.status == .missingFirstSample {
            return stream
        }

        let failureReason: String
        if let mediaResult, case let .unplayable(detail) = mediaResult.playability {
            failureReason = detail
        } else {
            switch entry.fileObservation {
            case .missing, .noDeclaredFile:
                failureReason = "Declared media file is missing on disk."
            case let .regularReadable(observed) where observed.byteCount == 0:
                failureReason = "Observed media file '\(observed.fileName)' is empty."
            case let .rejectedTarget(target):
                failureReason = "Observed media file target was rejected (\(target))."
            case let .unreadable(code):
                failureReason = "Observed media file could not be read (errno \(code))."
            case .regularReadable:
                failureReason = "Observed media file failed independent playability verification."
            }
        }

        let retainedFileName: String?
        let outcome: RecordWriterOutcome
        if case let .regularReadable(observed) = entry.fileObservation {
            retainedFileName = observed.fileName
            outcome = .unfinalized
        } else {
            retainedFileName = nil
            outcome = .absent
        }

        let failedTiming: RecordStreamTiming
        if let firstNS = stream.timing.firstSampleNanoseconds {
            failedTiming = try RecordStreamTiming(
                firstSampleNanoseconds: firstNS,
                lastSampleNanoseconds: stream.timing.lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: nil,
                isVariableFrameRate: stream.timing.isVariableFrameRate
            )
        } else {
            failedTiming = .missingFirstSample(isVariableFrameRate: stream.timing.isVariableFrameRate)
        }

        return RecordStream(
            kind: stream.kind,
            status: .failed,
            writerOutcome: outcome,
            fileName: retainedFileName,
            container: stream.container,
            isFragmented: stream.isFragmented,
            timing: failedTiming,
            video: stream.video,
            audio: stream.audio,
            sourceDevice: stream.sourceDevice,
            interruption: stream.interruption ?? RecordInterruption(reason: .writerFailed, detail: failureReason),
            embeddedAudioInterruption: stream.embeddedAudioInterruption
        )
    }

    private static func verifyMediaFile(
        at url: URL,
        stream: RecordStream,
        timeout: Duration
    ) async -> MediaVerificationResult {
        switch stream.kind {
        case .camera, .screen:
            return await verifyVideoMediaFile(
                at: url,
                kind: stream.kind,
                expectsEmbeddedAudio: stream.audio != nil,
                allowMissingEmbeddedAudio: stream.embeddedAudioInterruption != nil || stream.writerOutcome != .finalized,
                timeout: timeout
            )
        case .microphone:
            return await verifyAudioMediaFile(at: url, timeout: timeout)
        }
    }

    private static func verifyVideoMediaFile(
        at url: URL,
        kind: RecordStreamKind,
        expectsEmbeddedAudio: Bool,
        allowMissingEmbeddedAudio: Bool,
        timeout: Duration
    ) async -> MediaVerificationResult {
        do {
            return try await withOperationTimeout(timeout, operationName: "verifyVideoPlayability", stream: kind) {
                let asset = AVURLAsset(url: url)
                let (isReadable, duration) = try await asset.load(.isReadable, .duration)
                guard isReadable else {
                    return MediaVerificationResult(playability: .unplayable("AVURLAsset reported movie is not readable."), durationNanoseconds: nil)
                }
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard let track = tracks.first else {
                    return MediaVerificationResult(playability: .unplayable("Movie contains no video track."), durationNanoseconds: nil)
                }
                let trackRange = try await track.load(.timeRange)
                let effectiveDuration = TimelineTimeMath.isTimelineTime(duration) && duration > .zero
                    ? duration
                    : trackRange.duration
                guard TimelineTimeMath.isTimelineTime(effectiveDuration), effectiveDuration > .zero else {
                    return MediaVerificationResult(playability: .unplayable("Movie duration is zero or invalid."), durationNanoseconds: nil)
                }

                // Determine embedded audio verification requirements when the stream declares embedded audio.
                var audioTrackToVerify: AVAssetTrack?
                if expectsEmbeddedAudio {
                    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                    if let firstAudio = audioTracks.first {
                        let audioRange = try await firstAudio.load(.timeRange)
                        if allowMissingEmbeddedAudio {
                            if TimelineTimeMath.isTimelineTime(audioRange.duration), audioRange.duration > .zero {
                                audioTrackToVerify = firstAudio
                            }
                        } else {
                            audioTrackToVerify = firstAudio
                        }
                    } else if !allowMissingEmbeddedAudio {
                        return MediaVerificationResult(
                            playability: .unplayable("Movie is missing expected embedded audio track."),
                            durationNanoseconds: nil
                        )
                    }
                }

                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(
                    track: track,
                    outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                )
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else {
                    return MediaVerificationResult(playability: .unplayable("AVAssetReader could not add video track output."), durationNanoseconds: nil)
                }
                reader.add(output)

                var audioOutput: AVAssetReaderTrackOutput?
                if let audioTrack = audioTrackToVerify {
                    let candidateAudioOutput = AVAssetReaderTrackOutput(
                        track: audioTrack,
                        outputSettings: [
                            AVFormatIDKey: kAudioFormatLinearPCM,
                            AVLinearPCMBitDepthKey: 32,
                            AVLinearPCMIsFloatKey: true,
                            AVLinearPCMIsBigEndianKey: false,
                            AVLinearPCMIsNonInterleaved: false,
                        ]
                    )
                    candidateAudioOutput.alwaysCopiesSampleData = false
                    guard reader.canAdd(candidateAudioOutput) else {
                        return MediaVerificationResult(
                            playability: .unplayable("AVAssetReader could not add embedded audio track output."),
                            durationNanoseconds: nil
                        )
                    }
                    reader.add(candidateAudioOutput)
                    audioOutput = candidateAudioOutput
                }

                guard reader.startReading() else {
                    let detail = reader.error?.localizedDescription ?? "AVAssetReader failed to start."
                    return MediaVerificationResult(playability: .unplayable(detail), durationNanoseconds: nil)
                }

                let cancelGuard = ReaderCancelGuard(reader: reader)
                return try await withTaskCancellationHandler {
                    defer { cancelGuard.cancelOnce() }
                    try Task.checkCancellation()
                    var decodedFrame = false
                    while let sample = output.copyNextSampleBuffer() {
                        try Task.checkCancellation()
                        if sample.imageBuffer != nil {
                            decodedFrame = true
                            break
                        }
                    }
                    guard decodedFrame else {
                        let detail = cancelGuard.errorDescription ?? "Video track yielded no decodable frame."
                        return MediaVerificationResult(playability: .unplayable(detail), durationNanoseconds: nil)
                    }

                    if let audioOutput {
                        var decodedAudio = false
                        while let sample = audioOutput.copyNextSampleBuffer() {
                            try Task.checkCancellation()
                            if CMSampleBufferGetNumSamples(sample) > 0, CMSampleBufferGetDataBuffer(sample) != nil {
                                decodedAudio = true
                                break
                            }
                        }
                        guard decodedAudio else {
                            let detail = cancelGuard.errorDescription ?? "Embedded audio track yielded no decodable audio samples."
                            return MediaVerificationResult(playability: .unplayable(detail), durationNanoseconds: nil)
                        }
                    }

                    let durationNS = try? RecordClock.normalizeHostTimestamp(effectiveDuration)
                    return MediaVerificationResult(playability: .playable, durationNanoseconds: durationNS)
                } onCancel: {
                    cancelGuard.cancelOnce()
                }
            }
        } catch {
            return MediaVerificationResult(playability: .unplayable(error.localizedDescription), durationNanoseconds: nil)
        }
    }

    private static func verifyAudioMediaFile(at url: URL, timeout: Duration) async -> MediaVerificationResult {
        do {
            return try await withOperationTimeout(timeout, operationName: "verifyAudioPlayability", stream: .microphone) {
                let file = try AVAudioFile(forReading: url)
                let sampleRate = file.fileFormat.sampleRate
                let channels = Int(file.fileFormat.channelCount)
                let totalFrames = file.length
                guard sampleRate.isFinite, sampleRate > 0, channels > 0, totalFrames > 0 else {
                    return MediaVerificationResult(playability: .unplayable("Audio WAV has invalid format or zero frames."), durationNanoseconds: nil)
                }
                let frameCount = AVAudioFrameCount(min(totalFrames, 4096))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
                    return MediaVerificationResult(playability: .unplayable("Could not allocate PCM verification buffer."), durationNanoseconds: nil)
                }
                try file.read(into: buffer, frameCount: frameCount)
                guard buffer.frameLength > 0 else {
                    return MediaVerificationResult(playability: .unplayable("Audio WAV yielded no decodable PCM frames."), durationNanoseconds: nil)
                }
                let durationNS = try exactAudioDurationNanoseconds(frameCount: totalFrames, sampleRate: sampleRate)
                return MediaVerificationResult(playability: .playable, durationNanoseconds: durationNS)
            }
        } catch {
            return MediaVerificationResult(playability: .unplayable(error.localizedDescription), durationNanoseconds: nil)
        }
    }

    private static func measureVideoDurationNanoseconds(
        at url: URL,
        kind: RecordStreamKind,
        timeout: Duration
    ) async -> Int64? {
        try? await withOperationTimeout(timeout, operationName: "loadVideoDuration", stream: kind) {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            if TimelineTimeMath.isTimelineTime(duration), duration > .zero {
                return try? RecordClock.normalizeHostTimestamp(duration)
            }
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let trackDuration = try await track.load(.timeRange).duration
                if TimelineTimeMath.isTimelineTime(trackDuration), trackDuration > .zero {
                    return try? RecordClock.normalizeHostTimestamp(trackDuration)
                }
            }
            return nil
        }
    }

    /// Runs an async closure with a bounded deadline so stalled AVFoundation calls cannot hang.
    internal static func withOperationTimeout<T: Sendable>(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw RecordCaptureWriterError.writerTimedOut(operation: operationName, stream: stream)
            }
            do {
                guard let result = try await group.next() else {
                    throw RecordCaptureWriterError.writerTimedOut(operation: operationName, stream: stream)
                }
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    /// Awaits a completion-handler callback with a bounded deadline, releasing immediately on timeout
    /// or cancellation even if AVFoundation never invokes the callback.
    internal static func awaitCallbackWithTimeout(
        _ timeout: Duration,
        operationName: String,
        stream: RecordStreamKind? = nil,
        start: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) async throws {
        try Task.checkCancellation()
        let (signal, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let completedFlag = CallbackCompletionFlag()
        start {
            if completedFlag.markCompleted() {
                continuation.yield(true)
                continuation.finish()
            }
        }
        if completedFlag.isCompleted {
            try Task.checkCancellation()
            return
        }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try Task.checkCancellation()
                var iterator = signal.makeAsyncIterator()
                guard await iterator.next() == true else {
                    throw CancellationError()
                }
                try Task.checkCancellation()
                return true
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw RecordCaptureWriterError.writerTimedOut(operation: operationName, stream: stream)
            }
            do {
                guard try await group.next() == true else {
                    throw RecordCaptureWriterError.writerTimedOut(operation: operationName, stream: stream)
                }
                group.cancelAll()
                continuation.finish()
            } catch {
                group.cancelAll()
                continuation.finish()
                throw error
            }
        }
    }

    /// Coordinates `AVAssetWriterInput` readiness notifications on top of `awaitCallbackWithTimeout`,
    /// ensuring stalled waits throw `writerTimedOut` before sibling cancellation/cleanup can wake
    /// the waiter and never missing notifications between callback installation and state recheck.
    internal final class VideoReadinessWaiter: Sendable {
        private struct State: Sendable {
            var nextToken: UInt64 = 0
            var pendingToken: UInt64?
            var pendingCallback: (@Sendable () -> Void)?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        init() {}

        var hasPendingCallback: Bool {
            state.withLock { $0.pendingCallback != nil }
        }

        func notifyReady() {
            let callback = state.withLock { s -> (@Sendable () -> Void)? in
                let cb = s.pendingCallback
                s.pendingToken = nil
                s.pendingCallback = nil
                return cb
            }
            callback?()
        }

        func waitUntilReady(
            stream: RecordStreamKind,
            timeout: Duration,
            isReadyOrStopped: @escaping @Sendable () -> Bool
        ) async throws {
            try Task.checkCancellation()
            let token = state.withLock { s -> UInt64 in
                s.nextToken &+= 1
                return s.nextToken
            }
            defer {
                state.withLock { s in
                    if s.pendingToken == token {
                        s.pendingToken = nil
                        s.pendingCallback = nil
                    }
                }
            }

            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                timeout,
                operationName: "waitForReadyForMoreMediaData",
                stream: stream
            ) { [self] completion in
                self.state.withLock { s in
                    s.pendingToken = token
                    s.pendingCallback = completion
                }
                if isReadyOrStopped() {
                    let callback = self.state.withLock { s -> (@Sendable () -> Void)? in
                        guard s.pendingToken == token else { return nil }
                        let cb = s.pendingCallback
                        s.pendingToken = nil
                        s.pendingCallback = nil
                        return cb
                    }
                    callback?()
                }
            }
        }
    }

    // MARK: - Video & Audio Output Settings Resolution

    /// Returns whether `pixelBuffer` uses a 10-bit (or higher) pixel format.
    internal static func isTenBitPixelBuffer(_ pixelBuffer: CVPixelBuffer?) -> Bool {
        guard let pixelBuffer else { return false }
        switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10,
             kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_444YpCbCr10,
             kCVPixelFormatType_ARGB2101010LEPacked,
             kCVPixelFormatType_64RGBAHalf:
            return true
        default:
            return false
        }
    }

    /// Resolves `AVAssetWriter` video output settings for `config` and optional first-frame `sourcePixelBuffer`,
    /// validating optional compression and color keys via `writer.canApply(outputSettings:forMediaType:)`.
    internal static func resolvedVideoSettings(
        for config: RecordCaptureVideoConfig,
        writer: AVAssetWriter,
        sourcePixelBuffer: CVPixelBuffer? = nil
    ) -> [String: Any] {
        resolvedVideoSettingsAndColorProperties(
            for: config,
            writer: writer,
            sourcePixelBuffer: sourcePixelBuffer
        ).settings
    }

    internal static func resolvedVideoSettingsAndColorProperties(
        for config: RecordCaptureVideoConfig,
        writer: AVAssetWriter,
        sourcePixelBuffer: CVPixelBuffer? = nil
    ) -> (settings: [String: Any], colorProperties: ResolvedVideoColorProperties) {
        let avCodec: AVVideoCodecType
        switch config.codec {
        case .h264: avCodec = .h264
        case .hevc: avCodec = .hevc
        case .proRes: avCodec = .proRes422
        }

        let sourceIs10Bit = isTenBitPixelBuffer(sourcePixelBuffer)
        var resolvedBitDepth: Int = (config.codec != .h264 && sourceIs10Bit) ? 10 : 8

        var settings: [String: Any] = [
            AVVideoCodecKey: avCodec,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height,
        ]

        if config.codec != .proRes {
            var compression: [String: Any] = [
                AVVideoAllowFrameReorderingKey: false,
            ]
            if let fps = config.nominalFrameRate {
                compression[AVVideoExpectedSourceFrameRateKey] = fps
            }

            func tryAddCompressionKey(_ key: String, value: Any) -> Bool {
                var candidateCompression = compression
                candidateCompression[key] = value
                var candidateSettings = settings
                candidateSettings[AVVideoCompressionPropertiesKey] = candidateCompression
                if writer.canApply(outputSettings: candidateSettings, forMediaType: .video) {
                    compression = candidateCompression
                    return true
                }
                return false
            }

            // Profile level: H.264 High AutoLevel, HEVC Main10 (10-bit) or Main (8-bit) AutoLevel.
            switch config.codec {
            case .h264:
                _ = tryAddCompressionKey(AVVideoProfileLevelKey, value: AVVideoProfileLevelH264HighAutoLevel)
            case .hevc:
                if sourceIs10Bit {
                    if !tryAddCompressionKey(AVVideoProfileLevelKey, value: kVTProfileLevel_HEVC_Main10_AutoLevel as String) {
                        resolvedBitDepth = 8
                        _ = tryAddCompressionKey(AVVideoProfileLevelKey, value: kVTProfileLevel_HEVC_Main_AutoLevel as String)
                    }
                } else {
                    _ = tryAddCompressionKey(AVVideoProfileLevelKey, value: kVTProfileLevel_HEVC_Main_AutoLevel as String)
                }
            case .proRes:
                break
            }

            // Target average bitrate (when provided by planner or caller).
            if let averageBitRate = config.averageBitRate, averageBitRate > 0 {
                _ = tryAddCompressionKey(AVVideoAverageBitRateKey, value: averageBitRate)
            }

            // Decoupled GOP max keyframe interval (defaults to 2.0 s, independent of larger fragmentInterval such as 6 s).
            // If a caller requests a fragmentInterval shorter than the GOP (e.g., 0.1 s in short crash tests),
            // clamp keyframe interval so AVAssetWriter can actually flush sync-sample fragments at that cadence.
            var keyFrameSeconds = config.maxKeyFrameIntervalSeconds ?? 2.0
            if let fragmentInterval = config.fragmentInterval,
               fragmentInterval.seconds.isFinite,
               fragmentInterval.seconds > 0 {
                keyFrameSeconds = min(keyFrameSeconds, fragmentInterval.seconds)
            }
            if keyFrameSeconds.isFinite, keyFrameSeconds > 0 {
                _ = tryAddCompressionKey(AVVideoMaxKeyFrameIntervalDurationKey, value: keyFrameSeconds)
            }

            // VideoToolbox real-time encoding hint for live capture.
            _ = tryAddCompressionKey(kVTCompressionPropertyKey_RealTime as String, value: true)

            settings[AVVideoCompressionPropertiesKey] = compression
        }

        // Always emit explicit NCLC AVVideoColorPropertiesKey (never omit on .deviceNative!).
        let rec709Dict: [String: String] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        let rec709Props = ResolvedVideoColorProperties(
            colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2,
            transferFunction: AVVideoTransferFunction_ITU_R_709_2,
            yCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2,
            bitDepth: resolvedBitDepth,
            avColorProperties: rec709Dict
        )

        let chosenColor: ResolvedVideoColorProperties
        switch config.colorSpace {
        case .sRGB:
            if #available(macOS 15.0, *) {
                let sRGBDict: [String: String] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ]
                var candidate = settings
                candidate[AVVideoColorPropertiesKey] = sRGBDict
                if writer.canApply(outputSettings: candidate, forMediaType: .video) {
                    chosenColor = ResolvedVideoColorProperties(
                        colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2,
                        transferFunction: AVVideoTransferFunction_IEC_sRGB,
                        yCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2,
                        bitDepth: resolvedBitDepth,
                        avColorProperties: sRGBDict
                    )
                } else {
                    chosenColor = rec709Props
                }
            } else {
                // macOS 14 alignment: pair AVVideoTransferFunction_ITU_R_709_2 with CGColorSpace.itur_709.
                chosenColor = rec709Props
            }

        case .deviceNative:
            let mapped = mapSourceColorProperties(from: sourcePixelBuffer, bitDepth: resolvedBitDepth)
            var candidate = settings
            candidate[AVVideoColorPropertiesKey] = mapped.avColorProperties
            if writer.canApply(outputSettings: candidate, forMediaType: .video) {
                chosenColor = mapped
            } else {
                chosenColor = rec709Props
            }
        }

        settings[AVVideoColorPropertiesKey] = chosenColor.avColorProperties
        return (settings, chosenColor)
    }

    private static func mapSourceColorProperties(
        from pixelBuffer: CVPixelBuffer?,
        bitDepth: Int
    ) -> ResolvedVideoColorProperties {
        let rawPrimaries = pixelBuffer.flatMap {
            CVBufferCopyAttachment($0, kCVImageBufferColorPrimariesKey, nil) as? String
        }
        let rawTransfer = pixelBuffer.flatMap {
            CVBufferCopyAttachment($0, kCVImageBufferTransferFunctionKey, nil) as? String
        }
        let rawMatrix = pixelBuffer.flatMap {
            CVBufferCopyAttachment($0, kCVImageBufferYCbCrMatrixKey, nil) as? String
        }

        let primaries: String
        if rawPrimaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String) {
            primaries = AVVideoColorPrimaries_ITU_R_709_2
        } else if rawPrimaries == (kCVImageBufferColorPrimaries_P3_D65 as String) {
            primaries = AVVideoColorPrimaries_P3_D65
        } else if rawPrimaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
            primaries = AVVideoColorPrimaries_ITU_R_2020
        } else if rawPrimaries == (kCVImageBufferColorPrimaries_SMPTE_C as String) {
            primaries = AVVideoColorPrimaries_SMPTE_C
        } else if rawPrimaries == (kCVImageBufferColorPrimaries_EBU_3213 as String) {
            primaries = AVVideoColorPrimaries_EBU_3213
        } else {
            primaries = AVVideoColorPrimaries_ITU_R_709_2
        }

        let transfer: String
        if rawTransfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String) {
            transfer = AVVideoTransferFunction_ITU_R_709_2
        } else if rawTransfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
            transfer = AVVideoTransferFunction_ITU_R_2100_HLG
        } else if rawTransfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
            transfer = AVVideoTransferFunction_SMPTE_ST_2084_PQ
        } else if rawTransfer == (kCVImageBufferTransferFunction_SMPTE_240M_1995 as String) {
            transfer = AVVideoTransferFunction_SMPTE_240M_1995
        } else if rawTransfer == (kCVImageBufferTransferFunction_sRGB as String) {
            if #available(macOS 15.0, *) {
                transfer = AVVideoTransferFunction_IEC_sRGB
            } else {
                transfer = AVVideoTransferFunction_ITU_R_709_2
            }
        } else if rawTransfer == (kCVImageBufferTransferFunction_Linear as String) {
            transfer = AVVideoTransferFunction_Linear
        } else {
            transfer = AVVideoTransferFunction_ITU_R_709_2
        }

        let matrix: String
        if rawMatrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) {
            matrix = AVVideoYCbCrMatrix_ITU_R_709_2
        } else if rawMatrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) {
            matrix = AVVideoYCbCrMatrix_ITU_R_601_4
        } else if rawMatrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) {
            matrix = AVVideoYCbCrMatrix_ITU_R_2020
        } else if rawMatrix == (kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String) {
            matrix = AVVideoYCbCrMatrix_SMPTE_240M_1995
        } else {
            matrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }

        return ResolvedVideoColorProperties(
            colorPrimaries: primaries,
            transferFunction: transfer,
            yCbCrMatrix: matrix,
            bitDepth: bitDepth,
            avColorProperties: [
                AVVideoColorPrimariesKey: primaries,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: matrix,
            ]
        )
    }

    internal static func resolvedAudioSettings(for config: RecordCaptureEmbeddedAudioConfig) -> [String: Any] {
        var settings: [String: Any]
        switch config.codec {
        case .aac:
            settings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: config.sampleRate,
                AVNumberOfChannelsKey: config.channels,
            ]
            if let bitRate = config.bitRate {
                settings[AVEncoderBitRateKey] = bitRate
            }
        case .pcm:
            settings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: config.sampleRate,
                AVNumberOfChannelsKey: config.channels,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }
        if let layoutData = RecordAudioBufferExtractor.channelLayoutData(channelCount: config.channels) {
            settings[AVChannelLayoutKey] = layoutData
        }
        return settings
    }
}

// MARK: - Video Stream Writer

private final class VideoStreamWriter: @unchecked Sendable {
    let kind: RecordStreamKind
    let outputURL: URL
    let resolvedColorProperties: RecordCaptureWriter.ResolvedVideoColorProperties

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput?
    private let readinessWaiter = RecordCaptureWriter.VideoReadinessWaiter()
    private let audioReadinessWaiter: RecordCaptureWriter.VideoReadinessWaiter?
    private let audioInputFinished = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let abandoned = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let observations = OSAllocatedUnfairLock<[UncheckedBox<NSKeyValueObservation>]>(initialState: [])

    var isWriting: Bool {
        writer.status == .writing
    }

    init(
        kind: RecordStreamKind,
        outputURL: URL,
        config: RecordCaptureVideoConfig,
        sourcePixelBuffer: CVPixelBuffer
    ) throws {
        self.kind = kind
        self.outputURL = outputURL

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: error.localizedDescription)
        }
        writer.directoryForTemporaryFiles = outputURL.deletingLastPathComponent()
        writer.shouldOptimizeForNetworkUse = false
        writer.movieTimeScale = 120_000
        if let fragmentInterval = config.fragmentInterval {
            writer.movieFragmentInterval = fragmentInterval
        }

        let resolved = RecordCaptureWriter.resolvedVideoSettingsAndColorProperties(
            for: config,
            writer: writer,
            sourcePixelBuffer: sourcePixelBuffer
        )
        let outputSettings = resolved.settings
        self.resolvedColorProperties = resolved.colorProperties

        guard writer.canApply(outputSettings: outputSettings, forMediaType: .video) else {
            throw RecordCaptureWriterError.writerFailed(
                stream: kind,
                detail: "AVAssetWriter cannot apply configured video output settings."
            )
        }

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        // Always set expectsMediaDataInRealTime = true for live capture inputs (video-only and muxed MOVs).
        input.expectsMediaDataInRealTime = true
        input.mediaTimeScale = 120_000
        if let rotation = config.rotationDegrees, rotation != 0 {
            input.transform = CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180)
        }

        let sourcePixelFormat = CVPixelBufferGetPixelFormatType(sourcePixelBuffer)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: sourcePixelFormat,
                kCVPixelBufferWidthKey as String: config.width,
                kCVPixelBufferHeightKey as String: config.height,
            ]
        )

        guard writer.canAdd(input) else {
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: "AVAssetWriter cannot add video input.")
        }
        writer.add(input)

        let configuredAudioInput: AVAssetWriterInput?
        let configuredAudioWaiter: RecordCaptureWriter.VideoReadinessWaiter?
        if let embeddedAudio = config.embeddedAudio {
            let audioSettings = RecordCaptureWriter.resolvedAudioSettings(for: embeddedAudio)
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw RecordCaptureWriterError.writerFailed(
                    stream: kind,
                    detail: "AVAssetWriter cannot apply configured embedded audio output settings."
                )
            }
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            // Do NOT set aInput.mediaTimeScale — AVFoundation throws NSInvalidArgumentException for audio inputs.
            guard writer.canAdd(aInput) else {
                throw RecordCaptureWriterError.writerFailed(
                    stream: kind,
                    detail: "AVAssetWriter cannot add embedded audio input."
                )
            }
            writer.add(aInput)
            configuredAudioInput = aInput
            configuredAudioWaiter = RecordCaptureWriter.VideoReadinessWaiter()
        } else {
            configuredAudioInput = nil
            configuredAudioWaiter = nil
        }

        guard writer.startWriting() else {
            let detail = writer.error?.localizedDescription ?? "AVAssetWriter failed to start writing."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.audioInput = configuredAudioInput
        self.audioReadinessWaiter = configuredAudioWaiter

        // Use KVO observations instead of requestMediaDataWhenReady to avoid 100% CPU spin loops
        // when expectsMediaDataInRealTime == true and inputs remain ready without immediate pull.
        let videoWaiter = self.readinessWaiter
        var tokens: [UncheckedBox<NSKeyValueObservation>] = [
            UncheckedBox(input.observe(\.isReadyForMoreMediaData, options: [.new]) { observedInput, _ in
                if observedInput.isReadyForMoreMediaData {
                    videoWaiter.notifyReady()
                }
            }),
            UncheckedBox(writer.observe(\.status, options: [.new]) { observedWriter, _ in
                if observedWriter.status != .writing {
                    videoWaiter.notifyReady()
                    configuredAudioWaiter?.notifyReady()
                }
            }),
        ]
        if let configuredAudioInput, let configuredAudioWaiter {
            tokens.append(
                UncheckedBox(configuredAudioInput.observe(\.isReadyForMoreMediaData, options: [.new]) { observedInput, _ in
                    if observedInput.isReadyForMoreMediaData {
                        configuredAudioWaiter.notifyReady()
                    }
                })
            )
        }
        let finalTokens = tokens
        observations.withLock { $0 = finalTokens }
    }

    deinit {
        invalidateObservers()
    }

    /// Appends one video pixel buffer. Returns `true` if appended, or `false` if dropped under `.dropWhenNotReady`.
    func append(
        pixelBuffer: CVPixelBuffer,
        at localPTS: CMTime,
        backpressurePolicy: RecordVideoBackpressurePolicy,
        timeout: Duration,
        isReadyOverride: (@Sendable () -> Bool)?
    ) async throws -> Bool {
        let isInputReady: () -> Bool = { [input] in
            if let isReadyOverride {
                return isReadyOverride() && input.isReadyForMoreMediaData
            }
            return input.isReadyForMoreMediaData
        }

        switch backpressurePolicy {
        case .dropWhenNotReady:
            guard writer.status == .writing else {
                let detail = writer.error?.localizedDescription
                    ?? "AVAssetWriter is not writing (status \(writer.status.rawValue))."
                throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
            }
            if !isInputReady() {
                return false
            }
        case .waitForReady:
            while !isInputReady() {
                if abandoned.withLock({ $0 }) {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
                guard writer.status == .writing else {
                    let detail = writer.error?.localizedDescription
                        ?? "AVAssetWriter stopped writing (status \(writer.status.rawValue))."
                    throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
                }
                try await waitUntilReady(timeout: timeout, isReadyOverride: isReadyOverride)
                if abandoned.withLock({ $0 }) {
                    throw RecordCaptureWriterError.takeAlreadyClosed
                }
            }
        }

        if abandoned.withLock({ $0 }) {
            throw RecordCaptureWriterError.takeAlreadyClosed
        }

        guard writer.status == .writing else {
            let detail = writer.error?.localizedDescription
                ?? "AVAssetWriter is not writing (status \(writer.status.rawValue))."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        guard adaptor.append(pixelBuffer, withPresentationTime: localPTS) else {
            let detail = writer.error?.localizedDescription ?? "Failed to append video pixel buffer."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        return true
    }

    func appendAudio(
        buffer: AVAudioPCMBuffer,
        at localPTS: CMTime,
        timeout: Duration,
        isReadyOverride: (@Sendable () -> Bool)? = nil
    ) async throws {
        guard let audioInput, let audioReadinessWaiter else {
            throw RecordCaptureWriterError.writerFailed(
                stream: kind,
                detail: "Embedded audio input is not configured on video writer."
            )
        }
        let sampleBuffer = try Self.makeAudioCMSampleBuffer(
            from: buffer,
            presentationTime: localPTS,
            stream: kind
        )
        let isAudioReady: () -> Bool = { [audioInput] in
            if let isReadyOverride {
                return isReadyOverride() && audioInput.isReadyForMoreMediaData
            }
            return audioInput.isReadyForMoreMediaData
        }
        while !isAudioReady() {
            if abandoned.withLock({ $0 }) {
                throw RecordCaptureWriterError.takeAlreadyClosed
            }
            guard writer.status == .writing else {
                let detail = writer.error?.localizedDescription
                    ?? "AVAssetWriter stopped writing (status \(writer.status.rawValue))."
                throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
            }
            try await waitUntilAudioReady(
                audioInput: audioInput,
                waiter: audioReadinessWaiter,
                timeout: timeout,
                isReadyOverride: isReadyOverride
            )
            if abandoned.withLock({ $0 }) {
                throw RecordCaptureWriterError.takeAlreadyClosed
            }
        }
        if abandoned.withLock({ $0 }) {
            throw RecordCaptureWriterError.takeAlreadyClosed
        }
        guard writer.status == .writing else {
            let detail = writer.error?.localizedDescription
                ?? "AVAssetWriter is not writing (status \(writer.status.rawValue))."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        guard audioInput.append(sampleBuffer) else {
            let detail = writer.error?.localizedDescription ?? "Failed to append embedded audio sample buffer."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
    }

    /// Marks the embedded audio input finished (idempotent), allowing the video track to keep recording.
    func finishEmbeddedAudioInput() {
        guard let audioInput else { return }
        let shouldMark = audioInputFinished.withLock { finished -> Bool in
            guard !finished else { return false }
            finished = true
            return true
        }
        if shouldMark, writer.status == .writing {
            audioInput.markAsFinished()
        }
    }

    func finish(endSourceTime: CMTime, timeout: Duration) async throws {
        defer { invalidateObservers() }
        guard writer.status == .writing else {
            let detail = writer.error?.localizedDescription
                ?? "AVAssetWriter cannot finish from status \(writer.status.rawValue)."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        writer.endSession(atSourceTime: endSourceTime)
        input.markAsFinished()
        finishEmbeddedAudioInput()
        let writerBox = UncheckedBox(writer)
        try await RecordCaptureWriter.awaitCallbackWithTimeout(
            timeout,
            operationName: "finishWriting",
            stream: kind
        ) { completion in
            writerBox.value.finishWriting(completionHandler: completion)
        }
        guard writer.status == .completed else {
            let detail = writer.error?.localizedDescription
                ?? "AVAssetWriter did not complete (status \(writer.status.rawValue))."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
    }

    func wakeWaitersForAbandon() {
        abandoned.withLock { $0 = true }
        readinessWaiter.notifyReady()
        audioReadinessWaiter?.notifyReady()
    }

    /// Cancels writing only when zero samples have been accepted so no empty stub remains on disk.
    func cancelBeforeFirstAcceptedSample() {
        invalidateObservers()
        readinessWaiter.notifyReady()
        audioReadinessWaiter?.notifyReady()
        if writer.status == .writing {
            writer.cancelWriting()
        }
    }

    private func invalidateObservers() {
        let current = observations.withLock { tokens -> [UncheckedBox<NSKeyValueObservation>] in
            let existing = tokens
            tokens = []
            return existing
        }
        for token in current {
            token.value.invalidate()
        }
    }

    private func waitUntilReady(timeout: Duration, isReadyOverride: (@Sendable () -> Bool)?) async throws {
        let inputBox = UncheckedBox(input)
        let writerBox = UncheckedBox(writer)
        let abandonedFlag = abandoned
        try await readinessWaiter.waitUntilReady(
            stream: kind,
            timeout: timeout
        ) {
            if abandonedFlag.withLock({ $0 }) {
                return true
            }
            let ready = (isReadyOverride?() ?? true) && inputBox.value.isReadyForMoreMediaData
            return ready || writerBox.value.status != .writing
        }
    }

    private func waitUntilAudioReady(
        audioInput: AVAssetWriterInput,
        waiter: RecordCaptureWriter.VideoReadinessWaiter,
        timeout: Duration,
        isReadyOverride: (@Sendable () -> Bool)?
    ) async throws {
        let inputBox = UncheckedBox(audioInput)
        let writerBox = UncheckedBox(writer)
        let abandonedFlag = abandoned
        try await waiter.waitUntilReady(
            stream: kind,
            timeout: timeout
        ) {
            if abandonedFlag.withLock({ $0 }) {
                return true
            }
            let ready = (isReadyOverride?() ?? true) && inputBox.value.isReadyForMoreMediaData
            return ready || writerBox.value.status != .writing
        }
    }

    private static func makeAudioCMSampleBuffer(
        from buffer: AVAudioPCMBuffer,
        presentationTime: CMTime,
        stream: RecordStreamKind
    ) throws -> CMSampleBuffer {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else {
            throw RecordCaptureWriterError.invalidSample(
                stream: stream,
                detail: "Embedded audio PCM buffer must contain at least one frame."
            )
        }
        var asbd = buffer.format.streamDescription.pointee
        var formatDescription: CMAudioFormatDescription?
        let formatStatus: OSStatus
        if let channelLayout = buffer.format.channelLayout {
            let layoutPointer = channelLayout.layout
            let layoutSize = MemoryLayout<AudioChannelLayout>.size
                + max(0, Int(layoutPointer.pointee.mNumberChannelDescriptions) - 1)
                * MemoryLayout<AudioChannelDescription>.size
            formatStatus = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: layoutSize,
                layout: layoutPointer,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDescription
            )
        } else {
            formatStatus = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDescription
            )
        }
        guard formatStatus == noErr, let formatDescription else {
            throw RecordCaptureWriterError.writerFailed(
                stream: stream,
                detail: "Failed to create CMAudioFormatDescription (OSStatus \(formatStatus))."
            )
        }

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            presentationTimeStamp: presentationTime,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else {
            throw RecordCaptureWriterError.writerFailed(
                stream: stream,
                detail: "Failed to create embedded audio CMSampleBuffer (OSStatus \(createStatus))."
            )
        }

        let setDataStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            bufferList: buffer.audioBufferList
        )
        guard setDataStatus == noErr else {
            throw RecordCaptureWriterError.writerFailed(
                stream: stream,
                detail: "Failed to copy AudioBufferList into CMSampleBuffer (OSStatus \(setDataStatus))."
            )
        }
        return sampleBuffer
    }
}

// MARK: - Concurrency & Cancellation Helpers

/// Ensures `AVAssetReader.cancelReading()` is called at most once across normal exit and task cancellation.
private final class ReaderCancelGuard: Sendable {
    private let reader: UncheckedBox<AVAssetReader>
    private let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(reader: AVAssetReader) {
        self.reader = UncheckedBox(reader)
    }

    var errorDescription: String? {
        reader.value.error?.localizedDescription
    }

    func cancelOnce() {
        let shouldCancel = cancelled.withLock { isCancelled -> Bool in
            guard !isCancelled else { return false }
            isCancelled = true
            return true
        }
        if shouldCancel {
            reader.value.cancelReading()
        }
    }
}

/// Tracks once-only completion of a callback wait using `OSAllocatedUnfairLock`.
private final class CallbackCompletionFlag: Sendable {
    private let completed = OSAllocatedUnfairLock<Bool>(initialState: false)

    var isCompleted: Bool {
        completed.withLock { $0 }
    }

    func markCompleted() -> Bool {
        completed.withLock { isDone -> Bool in
            guard !isDone else { return false }
            isDone = true
            return true
        }
    }
}
