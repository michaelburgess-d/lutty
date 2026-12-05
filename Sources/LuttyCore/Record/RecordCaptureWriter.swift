import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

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

    public init(
        width: Int,
        height: Int,
        codec: RecordVideoCodec = .h264,
        nominalFrameRate: Double? = nil,
        colorSpace: RecordColorSpace = .deviceNative,
        isVariableFrameRate: Bool = false,
        rotationDegrees: Int? = nil,
        fileName: String? = nil,
        fragmentInterval: CMTime? = CMTime(value: 1, timescale: 1),
        sourceDevice: RecordDeviceMetadata? = nil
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
    }
}

/// Configuration for the standalone linear-PCM microphone stream (`voice.wav`).
public struct RecordCaptureAudioConfig: Equatable, Sendable {
    public let sampleRate: Double
    public let channels: Int
    public let fileName: String?
    public let sourceDevice: RecordDeviceMetadata?

    public init(
        sampleRate: Double = 48_000,
        channels: Int = 1,
        fileName: String? = nil,
        sourceDevice: RecordDeviceMetadata? = nil
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.fileName = fileName
        self.sourceDevice = sourceDevice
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
        operationTimeout: Duration = .seconds(15)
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

/// Serialized sample-fed Core Capture writer for optional separate camera/screen MOVs and standalone
/// microphone WAV anchored to a claimed `RecordTakeOwner`.
public final class RecordCaptureWriter: @unchecked Sendable {
    private enum Lifecycle {
        case active
        case closed
    }

    private struct VideoStreamState {
        let kind: RecordStreamKind
        let config: RecordCaptureVideoConfig
        let targetFileName: String
        var status: RecordStreamStatus = .pending
        var writerOutcome: RecordWriterOutcome = .absent
        var declaredFileName: String?
        var firstSampleNanoseconds: Int64?
        var firstHostTime: CMTime?
        var lastSampleNanoseconds: Int64?
        var lastLocalPTS: CMTime?
        var previousLocalDelta: CMTime?
        var lastSampleDuration: CMTime?
        var durationNanoseconds: Int64?
        var interruption: RecordInterruption?
        var writer: VideoStreamWriter?
    }

    private struct AudioStreamState {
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
        var audioFile: AVAudioFile?
        var processingFormat: AVAudioFormat?
    }

    public let takeDirectory: URL
    public let takeNumber: Int
    public let sessionID: UUID
    public let clock: RecordClock

    private let name: String
    private let createdAt: Date?
    private let operationTimeout: Duration
    private let owner: RecordTakeOwner
    private let gate = AsyncSerialGate()

    private var lifecycle: Lifecycle = .active
    private var cameraState: VideoStreamState?
    private var screenState: VideoStreamState?
    private var microphoneState: AudioStreamState?
    private var latestSession: RecordSession

    private init(
        owner: RecordTakeOwner,
        takeNumber: Int,
        sessionID: UUID,
        name: String,
        createdAt: Date?,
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
        self.clock = clock
        self.operationTimeout = operationTimeout
        self.cameraState = cameraState
        self.screenState = screenState
        self.microphoneState = microphoneState
        self.latestSession = initialSession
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
                streams: initialStreams
            )
            try owner.publishInitial(initialSession)
            return RecordCaptureWriter(
                owner: owner,
                takeNumber: takeNumber,
                sessionID: configuration.id,
                name: configuration.name,
                createdAt: configuration.createdAt,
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
        await gate.withLock {
            self.latestSession
        }
    }

    /// Appends one host-clock-timestamped video frame to `.camera` or `.screen`.
    public func appendVideo(_ sample: RecordCaptureVideoSample, to kind: RecordStreamKind) async throws {
        guard kind == .camera || kind == .screen else {
            throw RecordCaptureWriterError.invalidSample(
                stream: kind,
                detail: "Video frames can only be appended to camera or screen streams."
            )
        }
        try await gate.withLock {
            try self.requireActiveTake()
            guard var state = self.videoState(for: kind) else {
                throw RecordCaptureWriterError.streamNotConfigured(kind)
            }
            guard state.status == .pending || state.status == .recording else {
                throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: kind, status: state.status)
            }

            let pixelWidth = CVPixelBufferGetWidth(sample.pixelBuffer)
            let pixelHeight = CVPixelBufferGetHeight(sample.pixelBuffer)
            guard pixelWidth == state.config.width, pixelHeight == state.config.height else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: kind,
                    detail: "Pixel buffer size \(pixelWidth)x\(pixelHeight) does not match configured \(state.config.width)x\(state.config.height)."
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

            let isFirstSample = state.firstSampleNanoseconds == nil
            let localPTS: CMTime
            if isFirstSample {
                localPTS = .zero
            } else {
                guard let firstHost = state.firstHostTime,
                      let firstNS = state.firstSampleNanoseconds,
                      let lastNS = state.lastSampleNanoseconds,
                      let lastLocal = state.lastLocalPTS else {
                    throw RecordCaptureWriterError.writerFailed(stream: kind, detail: "Internal stream timing state missing.")
                }
                guard sampleNanoseconds > lastNS else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: kind,
                        detail: "Video presentation timestamp \(sampleNanoseconds) ns must strictly increase after \(lastNS) ns."
                    )
                }
                let computed = TimelineTimeMath.offset(.zero, from: firstHost, to: sample.presentationTime)
                let candidate: CMTime
                if TimelineTimeMath.isTimelineTime(computed), computed > .zero {
                    candidate = computed
                } else {
                    let deltaNS = try RecordClock.offsetNanoseconds(from: firstNS, to: sampleNanoseconds)
                    candidate = CMTime(value: deltaNS, timescale: CMTimeScale(RecordClock.nanosecondsPerSecond))
                }
                guard CMTimeCompare(candidate, lastLocal) > 0 else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: kind,
                        detail: "Video local presentation time did not advance past the previous frame."
                    )
                }
                localPTS = candidate
            }

            if isFirstSample {
                let outputURL: URL
                do {
                    outputURL = try self.owner.prepareMediaFileURL(named: state.targetFileName)
                } catch {
                    try self.markVideoStreamFailed(&state, beforeFirstSample: true, detail: error.localizedDescription)
                    throw RecordCaptureWriterError.writerFailed(stream: kind, detail: error.localizedDescription)
                }

                let writer: VideoStreamWriter
                do {
                    writer = try VideoStreamWriter(
                        kind: kind,
                        outputURL: outputURL,
                        config: state.config,
                        sourcePixelFormat: CVPixelBufferGetPixelFormatType(sample.pixelBuffer)
                    )
                } catch {
                    try self.markVideoStreamFailed(&state, beforeFirstSample: true, detail: error.localizedDescription)
                    throw error
                }

                do {
                    try await writer.append(
                        pixelBuffer: sample.pixelBuffer,
                        at: localPTS,
                        timeout: self.operationTimeout
                    )
                } catch {
                    writer.cancelBeforeFirstAcceptedSample()
                    try self.markVideoStreamFailed(&state, beforeFirstSample: true, detail: error.localizedDescription)
                    throw error
                }

                state.writer = writer
                state.status = .recording
                state.writerOutcome = .unfinalized
                state.declaredFileName = state.targetFileName
                state.firstSampleNanoseconds = sampleNanoseconds
                state.firstHostTime = sample.presentationTime
                state.lastSampleNanoseconds = sampleNanoseconds
                state.lastLocalPTS = localPTS
                state.lastSampleDuration = sample.duration
                self.setVideoState(state, for: kind)
                try self.checkpointInProgressIfPossible()
            } else {
                guard let writer = state.writer else {
                    throw RecordCaptureWriterError.writerFailed(stream: kind, detail: "Video writer is unavailable.")
                }
                do {
                    try await writer.append(
                        pixelBuffer: sample.pixelBuffer,
                        at: localPTS,
                        timeout: self.operationTimeout
                    )
                } catch {
                    // Never cancelWriting after samples were accepted so flushed fragments survive on disk.
                    state.writer = nil
                    try self.markVideoStreamFailed(&state, beforeFirstSample: false, detail: error.localizedDescription)
                    throw error
                }

                if let previousLocal = state.lastLocalPTS {
                    let delta = localPTS - previousLocal
                    if TimelineTimeMath.isTimelineTime(delta), delta > .zero {
                        state.previousLocalDelta = delta
                    }
                }
                state.lastSampleNanoseconds = sampleNanoseconds
                state.lastLocalPTS = localPTS
                state.lastSampleDuration = sample.duration
                self.setVideoState(state, for: kind)
            }
        }
    }

    /// Appends one host-clock-timestamped linear PCM audio buffer to the standalone `.microphone` WAV stream.
    public func appendAudio(_ sample: RecordCaptureAudioSample) async throws {
        try await gate.withLock {
            try self.requireActiveTake()
            guard var state = self.microphoneState else {
                throw RecordCaptureWriterError.streamNotConfigured(.microphone)
            }
            guard state.status == .pending || state.status == .recording else {
                throw RecordCaptureWriterError.streamNotAcceptingSamples(stream: .microphone, status: state.status)
            }

            let buffer = sample.buffer
            guard buffer.frameLength > 0 else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: .microphone,
                    detail: "Audio PCM buffer must contain at least one frame."
                )
            }
            guard buffer.format.sampleRate == state.config.sampleRate,
                  Int(buffer.format.channelCount) == state.config.channels else {
                throw RecordCaptureWriterError.invalidSample(
                    stream: .microphone,
                    detail: "Audio buffer format (\(buffer.format.sampleRate) Hz, \(buffer.format.channelCount) ch) does not match configured \(state.config.sampleRate) Hz, \(state.config.channels) ch."
                )
            }

            let sampleNanoseconds: Int64
            do {
                sampleNanoseconds = try RecordClock.normalizeHostTimestamp(sample.presentationTime)
                _ = try RecordClock.offsetNanoseconds(from: self.clock.originNanoseconds, to: sampleNanoseconds)
            } catch {
                throw RecordCaptureWriterError.invalidSample(stream: .microphone, detail: error.localizedDescription)
            }

            let isFirstSample = state.firstSampleNanoseconds == nil
            let nextWrittenFrames = state.writtenFrames + Int64(buffer.frameLength)
            let nextDurationNS = try Self.exactAudioDurationNanoseconds(
                frameCount: nextWrittenFrames,
                sampleRate: state.config.sampleRate
            )

            if !isFirstSample {
                guard let firstNS = state.firstSampleNanoseconds,
                      let lastNS = state.lastSampleNanoseconds else {
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: "Internal audio timing state missing.")
                }
                guard sampleNanoseconds > lastNS else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio presentation timestamp \(sampleNanoseconds) ns must strictly increase after \(lastNS) ns."
                    )
                }
                let observedSpan = try RecordClock.offsetNanoseconds(from: firstNS, to: sampleNanoseconds)
                guard nextDurationNS >= observedSpan else {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio timestamp span (\(observedSpan) ns) exceeds written PCM WAV duration (\(nextDurationNS) ns)."
                    )
                }
                if let expectedFormat = state.processingFormat,
                   buffer.format.commonFormat != expectedFormat.commonFormat || buffer.format.isInterleaved != expectedFormat.isInterleaved {
                    throw RecordCaptureWriterError.invalidSample(
                        stream: .microphone,
                        detail: "Audio buffer PCM layout changed mid-stream."
                    )
                }
            }

            if isFirstSample {
                let outputURL: URL
                do {
                    outputURL = try self.owner.prepareMediaFileURL(named: state.targetFileName)
                } catch {
                    try self.markAudioStreamFailed(&state, beforeFirstSample: true, detail: error.localizedDescription)
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: error.localizedDescription)
                }

                guard let standardFormat = AVAudioFormat(
                    standardFormatWithSampleRate: state.config.sampleRate,
                    channels: AVAudioChannelCount(state.config.channels)
                ) else {
                    let detail = "Could not construct standard PCM format for \(state.config.sampleRate) Hz / \(state.config.channels) ch."
                    try self.markAudioStreamFailed(&state, beforeFirstSample: true, detail: detail)
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: detail)
                }

                var openedAudioFile: AVAudioFile?
                do {
                    let file = try AVAudioFile(
                        forWriting: outputURL,
                        settings: standardFormat.settings,
                        commonFormat: buffer.format.commonFormat,
                        interleaved: buffer.format.isInterleaved
                    )
                    openedAudioFile = file
                    try file.write(from: buffer)
                } catch {
                    Self.closeAudioFile(openedAudioFile)
                    openedAudioFile = nil
                    try? FileManager.default.removeItem(at: outputURL)
                    try self.markAudioStreamFailed(&state, beforeFirstSample: true, detail: error.localizedDescription)
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: error.localizedDescription)
                }

                guard let audioFile = openedAudioFile else {
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: "Audio WAV writer did not initialize.")
                }

                state.audioFile = audioFile
                state.processingFormat = buffer.format
                state.status = .recording
                state.writerOutcome = .unfinalized
                state.declaredFileName = state.targetFileName
                state.firstSampleNanoseconds = sampleNanoseconds
                state.lastSampleNanoseconds = sampleNanoseconds
                state.writtenFrames = nextWrittenFrames
                self.microphoneState = state
                try self.checkpointInProgressIfPossible()
            } else {
                guard let audioFile = state.audioFile else {
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: "Audio WAV writer is unavailable.")
                }
                do {
                    try audioFile.write(from: buffer)
                } catch {
                    Self.closeAudioFile(state.audioFile)
                    state.audioFile = nil
                    try self.markAudioStreamFailed(&state, beforeFirstSample: false, detail: error.localizedDescription)
                    throw RecordCaptureWriterError.writerFailed(stream: .microphone, detail: error.localizedDescription)
                }
                state.lastSampleNanoseconds = sampleNanoseconds
                state.writtenFrames = nextWrittenFrames
                self.microphoneState = state
            }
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
        try await gate.withLock {
            try self.requireActiveTake()
            let interruption = try self.makeInterruption(reason: reason, at: time, detail: detail)

            switch kind {
            case .camera, .screen:
                guard var state = self.videoState(for: kind) else {
                    throw RecordCaptureWriterError.streamNotConfigured(kind)
                }
                guard state.status == .pending || state.status == .recording else {
                    return
                }
                if state.status == .pending {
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
                self.setVideoState(state, for: kind)
                try self.checkpointInProgressIfPossible()

            case .microphone:
                guard var state = self.microphoneState else {
                    throw RecordCaptureWriterError.streamNotConfigured(.microphone)
                }
                guard state.status == .pending || state.status == .recording else {
                    return
                }
                if state.status == .pending {
                    state.status = .interrupted
                    state.writerOutcome = .absent
                    state.declaredFileName = nil
                    state.interruption = interruption
                } else {
                    let finalized = self.finalizeAudioStream(&state)
                    state.status = .interrupted
                    state.interruption = interruption
                    if finalized {
                        state.writerOutcome = .finalized
                    } else {
                        self.assignSurvivingUnfinalizedOrAbsentAudio(&state)
                    }
                }
                self.microphoneState = state
                try self.checkpointInProgressIfPossible()
            }
        }
    }

    /// Finalizes all active stream writers, publishes the terminal manifest checkpoint, and releases
    /// exclusive take ownership. Surviving streams are preserved even if another stream failed or never started.
    @discardableResult
    public func finish(
        at stopTime: CMTime? = nil,
        interruption takeInterruption: RecordInterruption? = nil
    ) async throws -> RecordSession {
        try await gate.withLock {
            try self.requireActiveTake()

            let maxAcceptedNS = self.maximumAcceptedSampleNanoseconds()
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

            if var camera = self.cameraState {
                await self.finishVideoStream(&camera, stopHostTime: stopTime)
                self.cameraState = camera
            }
            if var screen = self.screenState {
                await self.finishVideoStream(&screen, stopHostTime: stopTime)
                self.screenState = screen
            }
            if var mic = self.microphoneState {
                self.finishAudioStream(&mic)
                self.microphoneState = mic
            }

            let finishedClock = try RecordClock(
                kind: self.clock.kind,
                originNanoseconds: self.clock.originNanoseconds,
                endNanoseconds: endNanoseconds
            )
            let streams = try self.buildRecordStreams()
            let allStreams = streams.all

            let allCompleted = allStreams.allSatisfy { $0.status == .completed }
            let anyCompletedOrFinalized = allStreams.contains {
                $0.status == .completed || $0.writerOutcome == .finalized
            }
            let allFailed = allStreams.allSatisfy { $0.status == .failed }

            let finalStatus: RecordTakeStatus
            let finalInterruption: RecordInterruption?
            if allCompleted && takeInterruption == nil {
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
                interruption: finalInterruption
            )

            defer {
                self.lifecycle = .closed
                self.owner.close()
            }
            try self.owner.replaceCheckpoint(finalSession)
            self.latestSession = finalSession
            return finalSession
        }
    }

    /// Releases writer handles and the exclusive take owner lock without finalizing `session.json`
    /// and without deleting already-written media files. Intended for abrupt-exit/recovery paths.
    public func abandon() async {
        await gate.withLock {
            self.closeHandlesWithoutDeletingMedia()
            self.lifecycle = .closed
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
            let result = await verifyMediaFile(at: fileURL, kind: entry.stream.kind, timeout: timeout)
            verified[entry.stream.kind] = result.playability
        }

        return try RecordSession.inspect(takeDirectory: takeDirectory) { stream, _ in
            verified[stream.kind] ?? .unverified
        }
    }

    /// Claims exclusive ownership of an unfinished (`.inProgress`) take directory, independently
    /// verifies codec-level playability of any surviving regular files on disk, transitions the
    /// manifest to `.partiallyRecovered` (or `.failed` when zero playable media survived), and
    /// persists the recovered checkpoint atomically via `RecordTakeOwner`.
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
            mediaResults[entry.stream.kind] = await verifyMediaFile(
                at: fileURL,
                kind: entry.stream.kind,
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
            interruption: recoveredInterruption
        )
        try owner.replaceCheckpoint(recoveredSession)

        return try owner.inspect { stream, _ in
            mediaResults[stream.kind]?.playability ?? .unverified
        }
    }

    // MARK: - Internal Helpers

    private func requireActiveTake() throws {
        guard lifecycle == .active else {
            throw RecordCaptureWriterError.takeAlreadyClosed
        }
    }

    private func videoState(for kind: RecordStreamKind) -> VideoStreamState? {
        switch kind {
        case .camera: cameraState
        case .screen: screenState
        case .microphone: nil
        }
    }

    private func setVideoState(_ state: VideoStreamState, for kind: RecordStreamKind) {
        switch kind {
        case .camera: cameraState = state
        case .screen: screenState = state
        case .microphone: break
        }
    }

    private func maximumAcceptedSampleNanoseconds() -> Int64? {
        let candidates = [
            cameraState?.lastSampleNanoseconds ?? cameraState?.firstSampleNanoseconds,
            screenState?.lastSampleNanoseconds ?? screenState?.firstSampleNanoseconds,
            microphoneState?.lastSampleNanoseconds ?? microphoneState?.firstSampleNanoseconds,
        ].compactMap { $0 }
        return candidates.max()
    }

    private func hasAnyActiveStream() -> Bool {
        let statuses = [cameraState?.status, screenState?.status, microphoneState?.status].compactMap { $0 }
        return statuses.contains { $0 == .pending || $0 == .recording }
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

    private func markVideoStreamFailed(
        _ state: inout VideoStreamState,
        beforeFirstSample: Bool,
        detail: String
    ) throws {
        state.status = .failed
        state.interruption = RecordInterruption(reason: .writerFailed, detail: detail)
        if beforeFirstSample {
            state.writerOutcome = .absent
            state.declaredFileName = nil
        } else {
            assignSurvivingUnfinalizedOrAbsentVideo(&state)
        }
        setVideoState(state, for: state.kind)
        try checkpointInProgressIfPossible()
    }

    private func markAudioStreamFailed(
        _ state: inout AudioStreamState,
        beforeFirstSample: Bool,
        detail: String
    ) throws {
        state.status = .failed
        state.interruption = RecordInterruption(reason: .writerFailed, detail: detail)
        if beforeFirstSample {
            state.writerOutcome = .absent
            state.declaredFileName = nil
        } else {
            assignSurvivingUnfinalizedOrAbsentAudio(&state)
        }
        microphoneState = state
        try checkpointInProgressIfPossible()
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
        let endLocalTime = Self.computeVideoSessionEndTime(state: state, stopHostTime: stopHostTime)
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

    private func finishAudioStream(_ state: inout AudioStreamState) {
        switch state.status {
        case .pending:
            state.status = .missingFirstSample
            state.writerOutcome = .absent
            state.declaredFileName = nil
        case .recording:
            if finalizeAudioStream(&state) {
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
            break
        }
    }

    private func finalizeAudioStream(_ state: inout AudioStreamState) -> Bool {
        guard let audioFile = state.audioFile else {
            return false
        }
        Self.closeAudioFile(audioFile)
        state.audioFile = nil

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

    private func checkpointInProgressIfPossible() throws {
        guard hasAnyActiveStream() else { return }
        let session = try RecordSession(
            id: sessionID,
            name: name,
            takeNumber: takeNumber,
            createdAt: createdAt,
            status: .inProgress,
            clock: clock,
            streams: try buildRecordStreams()
        )
        try owner.replaceCheckpoint(session)
        latestSession = session
    }

    private func buildRecordStreams() throws -> RecordStreams {
        RecordStreams(
            camera: try cameraState.map { try Self.makeVideoRecordStream($0, originNanoseconds: clock.originNanoseconds) },
            microphone: try microphoneState.map { try Self.makeAudioRecordStream($0, originNanoseconds: clock.originNanoseconds) },
            screen: try screenState.map { try Self.makeVideoRecordStream($0, originNanoseconds: clock.originNanoseconds) }
        )
    }

    private func closeHandlesWithoutDeletingMedia() {
        cameraState?.writer = nil
        screenState?.writer = nil
        if let audioFile = microphoneState?.audioFile {
            Self.closeAudioFile(audioFile)
            microphoneState?.audioFile = nil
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
        let lastLocal = state.lastLocalPTS ?? .zero
        if let explicitDuration = state.lastSampleDuration,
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
        } else if let delta = state.previousLocalDelta,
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

    private static func makeVideoRecordStream(
        _ state: VideoStreamState,
        originNanoseconds: Int64
    ) throws -> RecordStream {
        let timing: RecordStreamTiming
        if let firstNS = state.firstSampleNanoseconds {
            timing = try RecordStreamTiming(
                firstSampleNanoseconds: firstNS,
                lastSampleNanoseconds: state.lastSampleNanoseconds,
                relativeTo: originNanoseconds,
                durationNanoseconds: state.durationNanoseconds,
                isVariableFrameRate: state.config.isVariableFrameRate
            )
        } else {
            timing = .missingFirstSample(isVariableFrameRate: state.config.isVariableFrameRate)
        }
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
                rotationDegrees: state.config.rotationDegrees
            ),
            audio: nil,
            sourceDevice: state.config.sourceDevice,
            interruption: state.interruption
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
                isVariableFrameRate: false
            )
        } else {
            timing = .missingFirstSample(isVariableFrameRate: false)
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
        let camera = try configuration.camera.map {
            try validateVideoConfig($0, kind: .camera, usedFileNames: &usedFileNames)
        }
        let screen = try configuration.screen.map {
            try validateVideoConfig($0, kind: .screen, usedFileNames: &usedFileNames)
        }
        let microphone = try configuration.microphone.map {
            try validateAudioConfig($0, usedFileNames: &usedFileNames)
        }
        return ValidatedConfiguration(clock: clock, camera: camera, screen: screen, microphone: microphone)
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
        if kind != .screen, config.sourceDevice?.screenTargetKind != nil {
            throw RecordCaptureWriterError.invalidConfiguration("Only the screen stream may specify screenTargetKind.")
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
                isVariableFrameRate: stream.timing.isVariableFrameRate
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
                interruption: recoveredStatus == .interrupted ? stream.interruption : nil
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
            interruption: stream.interruption ?? RecordInterruption(reason: .writerFailed, detail: failureReason)
        )
    }

    private static func verifyMediaFile(
        at url: URL,
        kind: RecordStreamKind,
        timeout: Duration
    ) async -> MediaVerificationResult {
        switch kind {
        case .camera, .screen:
            return await verifyVideoMediaFile(at: url, kind: kind, timeout: timeout)
        case .microphone:
            return await verifyAudioMediaFile(at: url, timeout: timeout)
        }
    }

    private static func verifyVideoMediaFile(
        at url: URL,
        kind: RecordStreamKind,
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
                guard reader.startReading() else {
                    let detail = reader.error?.localizedDescription ?? "AVAssetReader failed to start."
                    return MediaVerificationResult(playability: .unplayable(detail), durationNanoseconds: nil)
                }

                let cancelGuard = ReaderCancelGuard(reader: reader)
                return try await withTaskCancellationHandler {
                    defer { cancelGuard.cancelOnce() }
                    try Task.checkCancellation()
                    guard let sample = output.copyNextSampleBuffer(), sample.imageBuffer != nil else {
                        let detail = cancelGuard.errorDescription ?? "Video track yielded no decodable frame."
                        return MediaVerificationResult(playability: .unplayable(detail), durationNanoseconds: nil)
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
    internal final class VideoReadinessWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var nextToken: UInt64 = 0
        private var pendingToken: UInt64?
        private var pendingCallback: (@Sendable () -> Void)?

        init() {}

        var hasPendingCallback: Bool {
            lock.lock()
            defer { lock.unlock() }
            return pendingCallback != nil
        }

        func notifyReady() {
            let callback = takePendingCallback()
            callback?()
        }

        func waitUntilReady(
            stream: RecordStreamKind,
            timeout: Duration,
            isReadyOrStopped: @escaping @Sendable () -> Bool
        ) async throws {
            try Task.checkCancellation()
            let token = allocateToken()
            defer { clearPendingCallback(matching: token) }

            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                timeout,
                operationName: "waitForReadyForMoreMediaData",
                stream: stream
            ) { [self] completion in
                self.installPendingCallback(completion, token: token)
                if isReadyOrStopped() {
                    self.notifyReady(matching: token)
                }
            }
        }

        private func allocateToken() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            nextToken &+= 1
            return nextToken
        }

        private func installPendingCallback(_ callback: @escaping @Sendable () -> Void, token: UInt64) {
            lock.lock()
            pendingToken = token
            pendingCallback = callback
            lock.unlock()
        }

        private func clearPendingCallback(matching token: UInt64) {
            lock.lock()
            if pendingToken == token {
                pendingToken = nil
                pendingCallback = nil
            }
            lock.unlock()
        }

        private func takePendingCallback() -> (@Sendable () -> Void)? {
            lock.lock()
            let callback = pendingCallback
            pendingToken = nil
            pendingCallback = nil
            lock.unlock()
            return callback
        }

        private func notifyReady(matching token: UInt64) {
            let callback = takePendingCallback(matching: token)
            callback?()
        }

        private func takePendingCallback(matching token: UInt64) -> (@Sendable () -> Void)? {
            lock.lock()
            defer { lock.unlock() }
            guard pendingToken == token else { return nil }
            let callback = pendingCallback
            pendingToken = nil
            pendingCallback = nil
            return callback
        }
    }
}

// MARK: - Video Stream Writer

private final class VideoStreamWriter: @unchecked Sendable {
    let kind: RecordStreamKind
    let outputURL: URL

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let readyQueue: DispatchQueue
    private let readinessWaiter = RecordCaptureWriter.VideoReadinessWaiter()

    init(
        kind: RecordStreamKind,
        outputURL: URL,
        config: RecordCaptureVideoConfig,
        sourcePixelFormat: OSType
    ) throws {
        self.kind = kind
        self.outputURL = outputURL
        self.readyQueue = DispatchQueue(label: "lutty.record.video.\(kind.rawValue).ready", qos: .userInitiated)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = false
        writer.movieTimeScale = 120_000
        if let fragmentInterval = config.fragmentInterval {
            writer.movieFragmentInterval = fragmentInterval
        }

        let outputSettings = Self.resolvedVideoSettings(for: config, writer: writer)
        guard writer.canApply(outputSettings: outputSettings, forMediaType: .video) else {
            throw RecordCaptureWriterError.writerFailed(
                stream: kind,
                detail: "AVAssetWriter cannot apply configured video output settings."
            )
        }

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 120_000
        if let rotation = config.rotationDegrees, rotation != 0 {
            input.transform = CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180)
        }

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

        guard writer.startWriting() else {
            let detail = writer.error?.localizedDescription ?? "AVAssetWriter failed to start writing."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor

        input.requestMediaDataWhenReady(on: readyQueue) { [weak self] in
            self?.readinessWaiter.notifyReady()
        }
    }

    func append(pixelBuffer: CVPixelBuffer, at localPTS: CMTime, timeout: Duration) async throws {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else {
                let detail = writer.error?.localizedDescription
                    ?? "AVAssetWriter stopped writing (status \(writer.status.rawValue))."
                throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
            }
            try await waitUntilReady(timeout: timeout)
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
    }

    func finish(endSourceTime: CMTime, timeout: Duration) async throws {
        guard writer.status == .writing else {
            let detail = writer.error?.localizedDescription
                ?? "AVAssetWriter cannot finish from status \(writer.status.rawValue)."
            throw RecordCaptureWriterError.writerFailed(stream: kind, detail: detail)
        }
        writer.endSession(atSourceTime: endSourceTime)
        input.markAsFinished()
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

    /// Cancels writing only when zero samples have been accepted so no empty stub remains on disk.
    func cancelBeforeFirstAcceptedSample() {
        readinessWaiter.notifyReady()
        if writer.status == .writing {
            writer.cancelWriting()
        }
    }

    private func waitUntilReady(timeout: Duration) async throws {
        let inputBox = UncheckedBox(input)
        let writerBox = UncheckedBox(writer)
        try await readinessWaiter.waitUntilReady(
            stream: kind,
            timeout: timeout
        ) {
            inputBox.value.isReadyForMoreMediaData || writerBox.value.status != .writing
        }
    }

    private static func resolvedVideoSettings(
        for config: RecordCaptureVideoConfig,
        writer: AVAssetWriter
    ) -> [String: Any] {
        let avCodec: AVVideoCodecType
        switch config.codec {
        case .h264: avCodec = .h264
        case .hevc: avCodec = .hevc
        case .proRes: avCodec = .proRes422
        }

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
            if let interval = config.fragmentInterval, interval.seconds > 0 {
                var withKeyframeDuration = compression
                withKeyframeDuration[AVVideoMaxKeyFrameIntervalDurationKey] = interval.seconds
                var candidate = settings
                candidate[AVVideoCompressionPropertiesKey] = withKeyframeDuration
                if writer.canApply(outputSettings: candidate, forMediaType: .video) {
                    compression = withKeyframeDuration
                }
            }
            settings[AVVideoCompressionPropertiesKey] = compression
        }

        if config.colorSpace == .sRGB {
            if #available(macOS 15.0, *) {
                var sRGBSettings = settings
                sRGBSettings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ]
                if writer.canApply(outputSettings: sRGBSettings, forMediaType: .video) {
                    return sRGBSettings
                }
            }
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }

        return settings
    }
}

// MARK: - Concurrency & Cancellation Helpers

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

/// Ensures `AVAssetReader.cancelReading()` is called at most once across normal exit and task cancellation.
private final class ReaderCancelGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let reader: AVAssetReader
    private var cancelled = false

    init(reader: AVAssetReader) {
        self.reader = reader
    }

    var errorDescription: String? {
        reader.error?.localizedDescription
    }

    func cancelOnce() {
        let shouldCancel = markCancelled()
        if shouldCancel {
            reader.cancelReading()
        }
    }

    private func markCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        cancelled = true
        return true
    }
}

/// Tracks once-only completion of a callback wait using synchronous NSLock helpers (Swift 6 safe).
private final class CallbackCompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    var isCompleted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }

    func markCompleted() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        return true
    }
}
